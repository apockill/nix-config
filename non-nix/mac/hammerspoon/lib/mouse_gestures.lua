-- lib/mouse_gestures.lua
-- Bare one-handed mouse gestures for PaperWM:
--   * Middle-click + drag: slides the PaperWM ribbon 1:1 at 120Hz.
--     Short taps (< threshold) replay cleanly (close Chrome tabs / open links).
--   * Right-click + drag: lifts window out of ribbon (lift_window), carries it
--     1:1 at 120Hz via AXPosition, and drops it back into the ribbon on release.
--     Short taps (< threshold) replay cleanly for context menus.
--   * Windows matching config.mouse.titlebar_only_drag_rules (plus optional
--     ~/.hammerspoon/local_drag_rules.lua) restrict bare drags to the top
--     titlebar/tab-bar strip so in-app 3D orbiting stays 100% native.

local M = {}

local MIDDLE_REPLAY_TAG = 0x50574D
local RIGHT_REPLAY_TAG  = 0x505752

local function loadTitlebarOnlyRules(baseRules)
    local rules = {}
    for _, rule in ipairs(baseRules or {}) do
        table.insert(rules, rule)
    end
    local ok, extra = pcall(dofile, hs.configdir .. "/local_drag_rules.lua")
    if ok and type(extra) == "table" then
        for _, rule in ipairs(extra) do
            table.insert(rules, rule)
        end
    end
    return rules
end

function M.start(opts)
    local PaperWM = opts.paperwm
    local Routing = opts.routing
    local Tweaks  = opts.tweaks
    local cfg     = (opts.config and opts.config.mouse) or {}

    local dragInterval    = 1 / (cfg.drag_hz or 120)
    local midThreshold    = cfg.middle_drag_threshold or 8
    local rightThreshold  = cfg.right_drag_threshold or 16
    local titlebarHeight  = cfg.titlebar_drag_height or 44
    local titlebarRules   = loadTitlebarOnlyRules(cfg.titlebar_only_drag_rules)

    local ET = hs.eventtap.event.types
    local EP = hs.eventtap.event.properties

    local function isPointInWindowTitlebar(pt, win, frameMap)
        if not win then return false end
        local f = (frameMap and frameMap[win:id()]) or win:frame()
        return f ~= nil and pt.y >= f.y and pt.y <= (f.y + titlebarHeight)
    end

    local function canStartBareWindowDrag(pt, win, frameMap)
        if not win then return false end
        local app = win:application()
        local bid = app and app:bundleID() or nil
        local title = win:title() or ""
        if Routing.isTitlebarOnlyDragWindow(bid, title, titlebarRules) then
            return isPointInWindowTitlebar(pt, win, frameMap)
        end
        return true
    end

    -- 1. Middle-click + drag: 1:1 PaperWM ribbon slide
    local midPending = false
    local midStart, midCoro, midAppliedX, midLatestX = nil, nil, nil, nil

    local function flushMidDrag()
        if midCoro and midLatestX and midAppliedX then
            local dx = midLatestX - midAppliedX
            if dx ~= 0 then
                midAppliedX = midLatestX
                midCoro(dx)
                return true
            end
        end
        return false
    end

    local midCoalescer = Tweaks.createDragCoalescer(dragInterval, flushMidDrag)

    local middleWatcher = hs.eventtap.new({
        ET.otherMouseDown,
        ET.otherMouseDragged,
        ET.otherMouseUp,
    }, function(ev)
        if ev:getProperty(EP.eventSourceUserData) == MIDDLE_REPLAY_TAG then
            return false
        end
        if ev:getProperty(EP.mouseEventButtonNumber) ~= 2 then
            return false
        end

        local et = ev:getType()
        if et == ET.otherMouseDown then
            if not ev:getFlags():containExactly({}) then
                return false
            end
            local loc = ev:location()
            local win, _, _, _, frameMap = Tweaks.windowUnderPointFast(PaperWM, loc)
            if not canStartBareWindowDrag(loc, win, frameMap) then
                return false
            end
            midPending = true
            midStart = loc
            return true
        elseif et == ET.otherMouseDragged then
            if midCoro then
                midLatestX = ev:location().x
                midCoalescer:trigger()
                return true
            elseif midPending and midStart then
                local loc = ev:location()
                local dx = loc.x - midStart.x
                local dy = loc.y - midStart.y
                if (dx * dx + dy * dy) >= (midThreshold * midThreshold) then
                    midPending = false
                    local win, space, screen, winMap, frameMap = Tweaks.windowUnderPointFast(PaperWM, midStart)
                    if win and space and screen then
                        midCoalescer:stop()
                        midAppliedX = midStart.x
                        midLatestX = loc.x
                        midCoro = coroutine.wrap(Tweaks.fastSlideWindows)
                        midCoro(PaperWM, space, screen:frame(), winMap, frameMap)
                        midCoalescer:trigger()
                    end
                end
                return true
            end
        elseif et == ET.otherMouseUp then
            if midCoro then
                midCoalescer:stop()
                flushMidDrag()
                midCoro(nil)
                midCoro = nil
                midStart, midAppliedX, midLatestX = nil, nil, nil
                return true
            elseif midPending and midStart then
                local downPt = midStart
                local upPt = ev:location()
                midPending = false
                midStart = nil
                hs.timer.doAfter(0, function()
                    local down = hs.eventtap.event.newMouseEvent(ET.otherMouseDown, downPt)
                    down:setProperty(EP.mouseEventButtonNumber, 2)
                    down:setProperty(EP.eventSourceUserData, MIDDLE_REPLAY_TAG)
                    down:post()
                    local up = hs.eventtap.event.newMouseEvent(ET.otherMouseUp, upPt)
                    up:setProperty(EP.mouseEventButtonNumber, 2)
                    up:setProperty(EP.eventSourceUserData, MIDDLE_REPLAY_TAG)
                    up:post()
                end)
                return true
            end
        end
        return false
    end):start()

    -- 2. Right-click + drag: 1:1 PaperWM lift_window drag-and-drop
    local rightPending = false
    local rightStart, rightLiftWin, rightLiftAx, rightLiftPos = nil, nil, nil, nil
    local rightAppliedX, rightAppliedY, rightLatestX, rightLatestY = nil, nil, nil, nil

    local function flushRightLift()
        if rightLiftWin and rightLatestX and rightAppliedX then
            local dx = rightLatestX - rightAppliedX
            local dy = rightLatestY - rightAppliedY
            if dx ~= 0 or dy ~= 0 then
                rightAppliedX, rightAppliedY = rightLatestX, rightLatestY
                rightLiftPos.x = rightLiftPos.x + dx
                rightLiftPos.y = rightLiftPos.y + dy
                if rightLiftAx then
                    rightLiftAx:setAttributeValue("AXPosition", rightLiftPos)
                else
                    rightLiftWin:setTopLeft(rightLiftPos.x, rightLiftPos.y)
                end
                return true
            end
        end
        return false
    end

    local rightCoalescer = Tweaks.createDragCoalescer(dragInterval, flushRightLift)

    local function resetRightLift()
        rightCoalescer:stop()
        rightPending = false
        rightStart = nil
        rightLiftWin, rightLiftAx, rightLiftPos = nil, nil, nil
        rightAppliedX, rightAppliedY, rightLatestX, rightLatestY = nil, nil, nil, nil
    end

    local rightWatcher = hs.eventtap.new({
        ET.rightMouseDown,
        ET.rightMouseDragged,
        ET.rightMouseUp,
    }, function(ev)
        if ev:getProperty(EP.eventSourceUserData) == RIGHT_REPLAY_TAG then
            return false
        end

        local et = ev:getType()
        if et == ET.rightMouseDown then
            if not ev:getFlags():containExactly({}) then
                return false
            end
            local focused = hs.window.focusedWindow()
            if focused and (not focused:isStandard() or focused:subrole() ~= "AXStandardWindow") then
                return false
            end
            local loc = ev:location()
            local win, _, _, _, frameMap = Tweaks.windowUnderPointFast(PaperWM, loc)
            if not canStartBareWindowDrag(loc, win, frameMap) then
                return false
            end
            rightPending = true
            rightStart = loc
            rightLiftWin = nil
            return true
        elseif et == ET.rightMouseDragged then
            if rightLiftWin then
                local loc = ev:location()
                rightLatestX, rightLatestY = loc.x, loc.y
                rightCoalescer:trigger()
                return true
            elseif rightPending and rightStart then
                local loc = ev:location()
                local dx = loc.x - rightStart.x
                local dy = loc.y - rightStart.y
                if (dx * dx + dy * dy) >= (rightThreshold * rightThreshold) then
                    rightPending = false
                    local win = Tweaks.windowUnderPointFast(PaperWM, rightStart)
                    if win then
                        rightCoalescer:stop()
                        local f = win:frame()
                        rightLiftWin = win
                        rightLiftAx = hs.axuielement.windowElement(win)
                        rightLiftPos = { x = f.x, y = f.y }
                        rightAppliedX, rightAppliedY = rightStart.x, rightStart.y
                        rightLatestX, rightLatestY = loc.x, loc.y
                        PaperWM.floating.toggleFloating(rightLiftWin)
                        rightCoalescer:trigger()
                    end
                end
                return true
            end
        elseif et == ET.rightMouseUp then
            if rightLiftWin then
                rightCoalescer:stop()
                flushRightLift()
                local win = rightLiftWin
                resetRightLift()
                PaperWM.floating.toggleFloating(win)
                if opts.setSlideGuard then
                    opts.setSlideGuard(hs.timer.secondsSinceEpoch() + (hs.window.animationDuration or 0.2) + 0.05)
                end
                return true
            elseif rightPending and rightStart then
                local downPt = rightStart
                local upPt = ev:location()
                resetRightLift()
                hs.timer.doAfter(0, function()
                    local down = hs.eventtap.event.newMouseEvent(ET.rightMouseDown, downPt)
                    down:setProperty(EP.eventSourceUserData, RIGHT_REPLAY_TAG)
                    down:post()
                    local up = hs.eventtap.event.newMouseEvent(ET.rightMouseUp, upPt)
                    up:setProperty(EP.eventSourceUserData, RIGHT_REPLAY_TAG)
                    up:post()
                end)
                return true
            end
        end
        return false
    end):start()

    return {
        middleWatcher = middleWatcher,
        rightWatcher = rightWatcher,
        ensureAlive = function()
            if not middleWatcher:isEnabled() then
                middleWatcher:start()
            end
            if not rightWatcher:isEnabled() then
                rightWatcher:start()
            end
        end,
    }
end

return M
