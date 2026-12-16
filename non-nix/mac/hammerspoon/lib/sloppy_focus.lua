-- lib/sloppy_focus.lua
-- Near-instant focus-follows-mouse for PaperWM tiled windows (~1ms using
-- PaperWM's cached windowList instead of slow hs.window.orderedWindows()).
-- Safely ignores popovers/dialogs, 1px off-screen slivers, recently minimized
-- or hidden windows, drags, modifier chords, and active Space moves.

local M = {}

local function pointInFrame(pos, f)
    return f and pos.x >= f.x and pos.x <= f.x2 and pos.y >= f.y and pos.y <= f.y2
end

function M.start(opts)
    local PaperWM = opts.paperwm
    local cfg = (opts.config and opts.config.sloppy_focus) or {}
    local isSpaceMoveActive = opts.isSpaceMoveActive or function() return false end

    local throttleSec       = 1 / (cfg.throttle_hz or 60)
    local staleSec          = cfg.stale_sec or 0.25
    local edgeMargin        = cfg.edge_margin or 4
    local minVisibleWidth   = cfg.min_visible_width or 40
    local minimizeSuppress  = cfg.minimize_suppress_sec or 1.0

    local sloppyTimer = nil
    local sloppyScheduledAt = 0
    local lastCheckTime = 0
    local slideGuardUntil = 0
    local lastFocusedId = nil
    local lastFocusedFrame = nil
    local suppressUntil = {}

    local function isWindowFocusable(win, now)
        if not win then return false end
        local id = win:id()
        if not id then return false end
        local untilSec = suppressUntil[id]
        if untilSec then
            if now < untilSec then
                return false
            end
            suppressUntil[id] = nil
        end
        if win:isMinimized() or not win:isVisible() then
            return false
        end
        local app = win:application()
        if app and app:isHidden() then
            return false
        end
        return true
    end

    if PaperWM.window_filter then
        PaperWM.window_filter:subscribe({
            hs.window.filter.windowMinimized,
            hs.window.filter.windowHidden,
        }, function(win)
            local id = win and win:id()
            if not id then return end
            suppressUntil[id] = hs.timer.secondsSinceEpoch() + minimizeSuppress
            if lastFocusedId == id then
                lastFocusedId = nil
                lastFocusedFrame = nil
            end
        end)
        PaperWM.window_filter:subscribe({
            hs.window.filter.windowUnminimized,
            hs.window.filter.windowUnhidden,
            hs.window.filter.windowDestroyed,
        }, function(win)
            local id = win and win:id()
            if id then
                suppressUntil[id] = nil
            end
        end)
    end

    local function focusWindowUnderCursor()
        local now = hs.timer.secondsSinceEpoch()
        lastCheckTime = now
        if now < slideGuardUntil then return end
        if isSpaceMoveActive() or (PaperWM.space and PaperWM.space.MissionControl and PaperWM.space.MissionControl.moving) then
            return
        end
        if next(hs.mouse.getButtons()) ~= nil then return end

        local mods = hs.eventtap.checkKeyboardModifiers()
        if mods.alt or mods.cmd or mods.ctrl then return end

        local pos = hs.mouse.absolutePosition()
        local screen = hs.mouse.getCurrentScreen()
        if not screen then return end
        local sf = screen:frame()
        if pos.y < sf.y or pos.y >= sf.y2 or pos.x <= sf.x + edgeMargin or pos.x >= sf.x2 - edgeMargin then
            return
        end

        local focused = hs.window.focusedWindow()
        local focusedId = focused and focused:id()
        if focused then
            -- Never steal focus while a transient popover, Chrome bubble, chooser, or sheet is active.
            if not focused:isStandard() or focused:subrole() ~= "AXStandardWindow" then
                return
            end
        end
        if focusedId then
            if focusedId ~= lastFocusedId or not lastFocusedFrame then
                lastFocusedId = focusedId
                lastFocusedFrame = focused:frame()
            end
            if pointInFrame(pos, lastFocusedFrame) then
                local fresh = focused:frame()
                lastFocusedFrame = fresh
                if pointInFrame(pos, fresh) then
                    return
                end
            end
        else
            lastFocusedId = nil
            lastFocusedFrame = nil
        end

        local space = hs.spaces.activeSpaceOnScreen(screen)
        if not space then return end
        local cols = PaperWM.state.windowList(space)
        if not cols then return end

        local targetWin, targetFrame = nil, nil
        for colIdx, col in ipairs(cols) do
            local isStacked = PaperWM.state.isStacked and PaperWM.state.isStacked(space, colIdx)
            if isStacked and PaperWM.state.activeRow then
                local aw = col[PaperWM.state.activeRow(space, colIdx)]
                if aw then
                    local f = aw:frame()
                    if pointInFrame(pos, f) and isWindowFocusable(aw, now) then
                        targetWin, targetFrame = aw, f
                        break
                    end
                end
            end
            for _, win in ipairs(col) do
                local f = win:frame()
                if pointInFrame(pos, f) and isWindowFocusable(win, now) then
                    targetWin, targetFrame = win, f
                    break
                end
            end
            if targetWin then break end
        end

        if not targetWin or not targetFrame then return end
        if focusedId and targetWin:id() == focusedId then
            lastFocusedFrame = targetFrame
            return
        end

        local visibleW = math.min(targetFrame.x2, sf.x2) - math.max(targetFrame.x, sf.x)
        if visibleW < minVisibleWidth then return end

        if targetFrame.x < sf.x or targetFrame.x2 > sf.x2 then
            slideGuardUntil = now + (hs.window.animationDuration or 0.2) + 0.04
        end

        lastFocusedId = targetWin:id()
        lastFocusedFrame = targetFrame
        targetWin:focus()
    end

    local watcher = hs.eventtap.new({ hs.eventtap.event.types.mouseMoved }, function()
        local now = hs.timer.secondsSinceEpoch()
        if sloppyTimer and sloppyTimer:running() and (now - sloppyScheduledAt) < staleSec then
            return false
        end
        if sloppyTimer then
            sloppyTimer:stop()
            sloppyTimer = nil
        end
        local elapsed = now - lastCheckTime
        local delay = (elapsed >= throttleSec) and 0 or math.max(0, throttleSec - elapsed)
        sloppyScheduledAt = now
        sloppyTimer = hs.timer.doAfter(delay, function()
            sloppyTimer = nil
            local ok, err = pcall(focusWindowUnderCursor)
            if not ok then
                hs.printf("SloppyFocusWatcher error: %s", tostring(err))
            end
        end)
        return false
    end):start()

    return {
        watcher = watcher,
        setSlideGuard = function(untilSec)
            if untilSec and untilSec > slideGuardUntil then
                slideGuardUntil = untilSec
            end
        end,
        pause = function()
            if watcher:isEnabled() then
                watcher:stop()
                return true
            end
            return false
        end,
        resume = function()
            watcher:start()
        end,
        isEnabled = function()
            return watcher:isEnabled()
        end,
        ensureAlive = function()
            lastFocusedId = nil
            lastFocusedFrame = nil
            if sloppyTimer then
                sloppyTimer:stop()
                sloppyTimer = nil
            end
            sloppyScheduledAt = 0
            if not watcher:isEnabled() then
                watcher:start()
            end
        end,
    }
end

return M
