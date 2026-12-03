-- Enable `hs` CLI IPC (lets terminal/scripts reload or query Hammerspoon)
require("hs.ipc")

-- Declarative Hammerspoon app preferences
hs.autoLaunch(true)
hs.dockIcon(true)
hs.automaticallyCheckForUpdates(false)

-- Load Linux-style keybinding, PaperWM settings, and global hotkey contracts
LinuxKeys = dofile(hs.configdir .. "/linux_keys.lua")
hs.window.animationDuration = LinuxKeys.PAPERWM_SETTINGS.animation_duration

PaperWM = hs.loadSpoon("PaperWM")

-- Helper: temporarily disable AXEnhancedUserInterface on an application's AX
-- element (fixes Chromium/Electron Accessibility resize & drag stutter) and
-- return a restore function.
local function disableEnhancedUIForApps(windows)
    local restored = {}
    local seenPid = {}
    for _, win in ipairs(windows) do
        local app = win and win:application()
        local pid = app and app:pid()
        if pid and not seenPid[pid] then
            seenPid[pid] = true
            local axApp = hs.axuielement.applicationElement(app)
            if axApp then
                local ok, val = pcall(function()
                    return axApp:attributeValue("AXEnhancedUserInterface")
                end)
                if ok and val then
                    pcall(function()
                        axApp:setAttributeValue("AXEnhancedUserInterface", false)
                    end)
                    table.insert(restored, axApp)
                end
            end
        end
    end
    return function()
        for _, axApp in ipairs(restored) do
            pcall(function()
                axApp:setAttributeValue("AXEnhancedUserInterface", true)
            end)
        end
    end
end

-- Wrap PaperWM.windows.moveWindow so Chromium/Electron apps resize smoothly.
local origMoveWindow = PaperWM.windows.moveWindow
PaperWM.windows.moveWindow = function(window, frame)
    local restore = disableEnhancedUIForApps({ window })
    local ok, res = pcall(origMoveWindow, window, frame)
    restore()
    if not ok then
        error(res)
    end
    return res
end

-- Fast O(1) lookup of live hs.window objects already cached in PaperWM.state
-- (avoids PaperWM's default hs.window.get(id) IPC scan which costs ~49ms per
-- window twice on every Cmd+click+drag start!).
local function buildSpaceWindowMap(space)
    local map = {}
    local cols = PaperWM.state.windowList(space)
    if cols then
        for _, col in ipairs(cols) do
            for _, win in ipairs(col) do
                local id = win and win:id()
                if id then
                    map[id] = win
                end
            end
        end
    end
    return map
end

local function fastSlideWindows(self, space, screen_frame, winMap, frameMap)
    local left_margin  = screen_frame.x + self.screen_margin
    local right_margin = screen_frame.x2 - self.screen_margin

    winMap = winMap or buildSpaceWindowMap(space)
    frameMap = frameMap or {}
    local windows = {}
    local rawWindows = {}
    for id, x in pairs(self.state.xPositions(space)) do
        local window = winMap[id] or hs.window.get(id)
        if window then
            self.state.uiWatcherStop(id)
            local frame = frameMap[id] or window:frame()
            table.insert(windows, {
                window = window,
                axWin  = hs.axuielement.windowElement(window),
                frame  = frame,
                pos    = { x = frame.x, y = frame.y },
                x      = x,
            })
            table.insert(rawWindows, window)
        end
    end

    -- Sort left-to-right so we can iterate in travel direction and prevent
    -- transient mid-frame overlap between adjacent windows on macOS WindowServer.
    table.sort(windows, function(a, b) return a.x < b.x end)

    local restoreAX = disableEnhancedUIForApps(rawWindows)

    local function moveItem(item, dx)
        item.x = item.x + dx
        local clamped = math.max(left_margin - item.frame.w, math.min(item.x, right_margin))
        local new_x = math.floor(clamped + 0.5)
        if new_x ~= item.frame.x then
            item.frame.x = new_x
            item.pos.x = new_x
            if item.axWin then
                item.axWin:setAttributeValue("AXPosition", item.pos)
            else
                item.window:setTopLeft(new_x, item.frame.y)
            end
        end
    end

    while true do
        local dx = coroutine.yield()
        if not dx then break end
        if dx > 0 then
            -- Sliding right: move trailing (leftmost) windows first so a delayed
            -- Chrome window briefly tucks under its neighbor instead of flashing
            -- a widened wallpaper gap.
            for i = 1, #windows do
                moveItem(windows[i], dx)
            end
        elseif dx < 0 then
            -- Sliding left: move trailing (rightmost) windows first
            for i = #windows, 1, -1 do
                moveItem(windows[i], dx)
            end
        end
    end

    restoreAX()
    for _, item in ipairs(windows) do
        self.state.uiWatcherStart(item.window:id())
    end
    windows = nil
    rawWindows = nil

    local focused_window = hs.window.focusedWindow()
    if focused_window then
        local frame = focused_window:frame()
        local visible_window = nil
        if frame.x < screen_frame.x then
            visible_window = self.windows.getFirstVisibleWindow(space, screen_frame, self.windows.Direction.LEFT)
        elseif frame.x2 > screen_frame.x2 then
            visible_window = self.windows.getFirstVisibleWindow(space, screen_frame, self.windows.Direction.RIGHT)
        end
        if visible_window and visible_window ~= focused_window then
            visible_window:focus()
        else
            self:tileSpace(space)
        end
    end

    while true do
        coroutine.yield()
    end
end

-- Override PaperWM's swipeHandler, mouseHandler, and scrollHandler:
--   * Eliminates the ~100-400ms hs.window.get(id) startup freeze.
--   * Tracks exact 1:1 cursor coordinates (event:location()) with 120Hz frame
--     coalescing + direct AXPosition so Cmd+click+drag stays glued to the mouse
--     with zero event-queue backlog on high-polling mice.
--   * Adds a 120Hz exponential ease-out interpolator for discrete mouse wheels
--     on Cmd+scroll (and 1:1 coalesced pixel deltas for continuous trackpads).
local DRAG_INTERVAL = 1 / 120
local SCROLL_INTERVAL = 1 / 60

PaperWM.events.swipeHandler = function(self)
    local swipe_coro, screen_frame = nil, nil
    return function(_id, swipeType, dx, dy)
        if swipeType == PaperWM.events.Swipe.BEGIN then
            local focused_window = hs.window.focusedWindow()
            local focused_index = focused_window and self.state.windowIndex(focused_window)
            local screen = focused_index and hs.screen(hs.spaces.spaceDisplay(focused_index.space))
            if not screen then return end
            screen_frame = screen:frame()
            swipe_coro = coroutine.wrap(fastSlideWindows)
            swipe_coro(self, focused_index.space, screen_frame, buildSpaceWindowMap(focused_index.space))
        elseif swipe_coro and swipeType == PaperWM.events.Swipe.END then
            swipe_coro(nil)
            swipe_coro = nil
        elseif swipe_coro and screen_frame and swipeType == PaperWM.events.Swipe.MOVED then
            if math.abs(dy) >= math.abs(dx) then return end
            swipe_coro(math.floor(self.swipe_gain * dx * screen_frame.w))
        end
    end
end

PaperWM.events.mouseHandler = function(self)
    local LeftMouseDown    = hs.eventtap.event.types.leftMouseDown
    local LeftMouseDragged = hs.eventtap.event.types.leftMouseDragged
    local LeftMouseUp      = hs.eventtap.event.types.leftMouseUp

    local lift_window, lift_ax, lift_pos = nil, nil, nil
    local liftAppliedX, liftAppliedY, liftLatestX, liftLatestY = nil, nil, nil, nil
    local drag_coro = nil
    local dragAppliedX, dragLatestX = nil, nil
    local dragTimer, idleTicks = nil, 0

    local function stopDragTimer()
        if dragTimer then
            dragTimer:stop()
            dragTimer = nil
        end
        idleTicks = 0
    end

    local function flushDrag()
        local moved = false
        if drag_coro and dragLatestX and dragAppliedX then
            local dx = dragLatestX - dragAppliedX
            if dx ~= 0 then
                dragAppliedX = dragLatestX
                drag_coro(dx)
                moved = true
            end
        elseif lift_window and liftLatestX and liftAppliedX then
            local dx = liftLatestX - liftAppliedX
            local dy = liftLatestY - liftAppliedY
            if dx ~= 0 or dy ~= 0 then
                liftAppliedX, liftAppliedY = liftLatestX, liftLatestY
                lift_pos.x = lift_pos.x + dx
                lift_pos.y = lift_pos.y + dy
                if lift_ax then
                    lift_ax:setAttributeValue("AXPosition", lift_pos)
                else
                    lift_window:setTopLeft(lift_pos.x, lift_pos.y)
                end
                moved = true
            end
        end
        return moved
    end

    local function ensureDragTimer()
        if dragTimer then return end
        idleTicks = 0
        -- Leading-edge flush: apply first pixel immediately (0ms start latency)
        flushDrag()
        dragTimer = hs.timer.doEvery(DRAG_INTERVAL, function()
            if flushDrag() then
                idleTicks = 0
            else
                idleTicks = idleTicks + 1
                if idleTicks >= 3 then
                    stopDragTimer()
                end
            end
        end)
    end

    local function windowUnderCursorFast(event)
        local cursor = hs.geometry.new(event:location())
        local screen = hs.fnutils.find(hs.screen.allScreens(), function(s)
            return cursor:inside(s:frame())
        end)
        if not screen then return nil, nil, nil, nil, nil end
        local space = hs.spaces.activeSpaceOnScreen(screen)
        if not space then return nil, nil, nil, nil, nil end
        local winMap = buildSpaceWindowMap(space)
        local frameMap = {}
        for id, _ in pairs(self.state.xPositions(space)) do
            local win = winMap[id]
            if win then
                local f = win:frame()
                frameMap[id] = f
                if cursor:inside(f) then
                    return win, space, screen, winMap, frameMap
                end
            end
        end
        return nil, space, screen, winMap, frameMap
    end

    return function(event)
        local delete_event = false
        local et = event:getType()
        if et == LeftMouseDown then
            local flags = event:getFlags()
            if self.drag_window and flags:containExactly(self.drag_window) then
                local drag_window, space, screen, winMap, frameMap = windowUnderCursorFast(event)
                if drag_window and space and screen then
                    stopDragTimer()
                    local loc = event:location()
                    dragAppliedX = loc.x
                    dragLatestX  = loc.x
                    drag_coro = coroutine.wrap(fastSlideWindows)
                    drag_coro(self, space, screen:frame(), winMap, frameMap)
                    delete_event = true
                end
            elseif self.lift_window and flags:containExactly(self.lift_window) then
                local win = windowUnderCursorFast(event)
                if win then
                    stopDragTimer()
                    local loc = event:location()
                    local f = win:frame()
                    lift_window = win
                    lift_ax = hs.axuielement.windowElement(win)
                    lift_pos = { x = f.x, y = f.y }
                    liftAppliedX, liftAppliedY = loc.x, loc.y
                    liftLatestX, liftLatestY   = loc.x, loc.y
                    self.floating.toggleFloating(lift_window)
                    delete_event = true
                end
            end
        elseif et == LeftMouseDragged then
            if drag_coro then
                dragLatestX = event:location().x
                ensureDragTimer()
                delete_event = true
            elseif lift_window then
                local loc = event:location()
                liftLatestX, liftLatestY = loc.x, loc.y
                ensureDragTimer()
                delete_event = true
            end
        elseif et == LeftMouseUp then
            if drag_coro then
                stopDragTimer()
                flushDrag()
                drag_coro(nil)
                drag_coro = nil
                dragAppliedX, dragLatestX = nil, nil
                delete_event = true
            elseif lift_window then
                stopDragTimer()
                flushDrag()
                self.floating.toggleFloating(lift_window)
                lift_window, lift_ax, lift_pos = nil, nil, nil
                liftAppliedX, liftAppliedY, liftLatestX, liftLatestY = nil, nil, nil, nil
                delete_event = true
            end
        end
        return delete_event
    end
end

PaperWM.events.scrollHandler = function(self)
    local ScrollWheel  = hs.eventtap.event.types.scrollWheel
    local FlagsChanged = hs.eventtap.event.types.flagsChanged
    local DeltaAxis1   = hs.eventtap.event.properties.scrollWheelEventDeltaAxis1
    local DeltaAxis2   = hs.eventtap.event.properties.scrollWheelEventDeltaAxis2
    local PointAxis1   = hs.eventtap.event.properties.scrollWheelEventPointDeltaAxis1
    local PointAxis2   = hs.eventtap.event.properties.scrollWheelEventPointDeltaAxis2
    local IsContinuous = hs.eventtap.event.properties.scrollWheelEventIsContinuous

    -- Exact 2nd-order critically damped spring (zero overshoot, C1-continuous
    -- velocity so rapid wheel notches blend into a steady cruise instead of
    -- sawtooth accel/decel spikes). omega=28 reaches peak velocity in ~36ms
    -- and settles ~95% in ~170ms.
    local SPRING_OMEGA = 28.0
    local CONTINUOUS_GAIN = 2.0

    local flags_watcher, scroll_coro = nil, nil
    local smoothTimer, lastTickTime = nil, nil
    local remainingDx = 0
    local velocity = 0
    local continuousDx = 0
    local finalizeWhenSettled = false

    local function stopSmoothTimer()
        if smoothTimer then
            smoothTimer:stop()
            smoothTimer = nil
        end
        lastTickTime = nil
    end

    local function stopFlagsWatcher()
        if flags_watcher then
            flags_watcher:stop()
            flags_watcher = nil
        end
    end

    local function finalizeScroll()
        stopSmoothTimer()
        stopFlagsWatcher()
        remainingDx = 0
        velocity = 0
        continuousDx = 0
        finalizeWhenSettled = false
        if scroll_coro then
            scroll_coro(nil)
            scroll_coro = nil
        end
    end

    local function modsStillHeld()
        local needed = self.scroll_window or {}
        local cur = hs.eventtap.checkKeyboardModifiers()
        for _, m in ipairs(needed) do
            if not cur[m] then return false end
        end
        return true
    end

    local function stepScroll()
        if not scroll_coro then
            stopSmoothTimer()
            return
        end

        local now = hs.timer.secondsSinceEpoch()
        local dt = lastTickTime and (now - lastTickTime) or SCROLL_INTERVAL
        if dt < 0.001 then dt = SCROLL_INTERVAL end
        if dt > 0.05 then dt = 0.05 end
        lastTickTime = now

        local step = 0
        if continuousDx ~= 0 then
            step = step + continuousDx
            continuousDx = 0
        end

        if remainingDx ~= 0 or velocity ~= 0 then
            if math.abs(remainingDx) < 0.75 and math.abs(velocity) < 15 then
                step = step + remainingDx
                remainingDx = 0
                velocity = 0
            else
                -- Analytical critically damped spring step (unconditionally stable)
                local e0 = -remainingDx
                local v0 = velocity
                local exp = math.exp(-SPRING_OMEGA * dt)
                local temp = v0 + SPRING_OMEGA * e0
                local e1 = (e0 + temp * dt) * exp
                local v1 = (v0 - SPRING_OMEGA * temp * dt) * exp
                step = step + (e1 - e0)
                remainingDx = -e1
                velocity = v1
            end
        end

        if step ~= 0 then
            scroll_coro(step)
        end

        local settled = (remainingDx == 0 and velocity == 0 and continuousDx == 0)
        if settled then
            if finalizeWhenSettled or not modsStillHeld() then
                finalizeScroll()
            else
                stopSmoothTimer()
            end
        end
    end

    local function ensureSmoothTimer()
        if smoothTimer then return end
        lastTickTime = hs.timer.secondsSinceEpoch()
        stepScroll()
        if scroll_coro and (remainingDx ~= 0 or velocity ~= 0 or continuousDx ~= 0) then
            smoothTimer = hs.timer.doEvery(SCROLL_INTERVAL, stepScroll)
        end
    end

    return function(event)
        local delete_event = false
        if self.scroll_window and event:getType() == ScrollWheel
            and event:getFlags():containExactly(self.scroll_window or {})
        then
            delete_event = true
            finalizeWhenSettled = false

            if not scroll_coro then
                local focused_window = hs.window.focusedWindow()
                local focused_index = focused_window and self.state.windowIndex(focused_window)
                local screen = focused_index and hs.screen(hs.spaces.spaceDisplay(focused_index.space))
                if not screen then
                    return delete_event
                end
                scroll_coro = coroutine.wrap(fastSlideWindows)
                scroll_coro(self, focused_index.space, screen:frame(), buildSpaceWindowMap(focused_index.space))
            end

            local isCont = event:getProperty(IsContinuous) or 0
            if isCont ~= 0 then
                local p1 = event:getProperty(PointAxis1) or 0
                local p2 = event:getProperty(PointAxis2) or 0
                local pd = (math.abs(p1) > math.abs(p2)) and p1 or p2
                continuousDx = continuousDx + (pd * CONTINUOUS_GAIN)
            else
                local d1 = event:getProperty(DeltaAxis1) or 0
                local d2 = event:getProperty(DeltaAxis2) or 0
                local delta = (math.abs(d1) > math.abs(d2)) and d1 or d2
                remainingDx = remainingDx + (delta * (self.scroll_gain or 40))
            end

            ensureSmoothTimer()

            if not flags_watcher then
                flags_watcher = hs.eventtap.new({ FlagsChanged }, function(fev)
                    if not fev:getFlags():contain(self.scroll_window or {}) then
                        stopFlagsWatcher()
                        if remainingDx == 0 and velocity == 0 and continuousDx == 0 then
                            finalizeScroll()
                        else
                            -- Let the brief spring glide finish smoothly before snapping
                            finalizeWhenSettled = true
                            ensureSmoothTimer()
                        end
                    end
                    return false
                end):start()
            end
        end
        return delete_event
    end
end

-- Apply user-tuned PaperWM settings from LinuxKeys contract
PaperWM.window_ratios = LinuxKeys.PAPERWM_SETTINGS.window_ratios
PaperWM.swipe_fingers = LinuxKeys.PAPERWM_SETTINGS.swipe_fingers
PaperWM.swipe_gain    = LinuxKeys.PAPERWM_SETTINGS.swipe_gain
PaperWM.window_gap    = LinuxKeys.PAPERWM_SETTINGS.window_gap
PaperWM.drag_window   = LinuxKeys.PAPERWM_SETTINGS.drag_window
PaperWM.scroll_window = LinuxKeys.PAPERWM_SETTINGS.scroll_window
PaperWM.scroll_gain   = LinuxKeys.PAPERWM_SETTINGS.scroll_gain
PaperWM.lift_window   = LinuxKeys.PAPERWM_SETTINGS.lift_window

-- Ensure at least 4 user Spaces exist on the primary display (matches Linux 4-workspace setup)
local function ensureFourSpaces()
    pcall(function()
        local scr = hs.screen.mainScreen()
        if not scr then return end
        local uuid = scr:getUUID()
        local function countUserSpaces()
            local n = 0
            for _, sid in ipairs((hs.spaces.allSpaces() or {})[uuid] or {}) do
                if hs.spaces.spaceType(sid) == "user" then
                    n = n + 1
                end
            end
            return n
        end
        for _ = 1, 4 do
            local cur = countUserSpaces()
            if cur >= 4 then break end
            local ok = hs.spaces.addSpaceToScreen(scr, false)
            if not ok then break end
            hs.timer.usleep(250000)
            if countUserSpaces() <= cur then break end
        end
    end)
end

ensureFourSpaces()

PaperWM.window_filter:setAppFilter("Hammerspoon", { rejectTitles = "^DesktopLiveWallpaper$" })
PaperWM:bindHotkeys(LinuxKeys.buildPaperWMHotkeys(PaperWM.default_hotkeys))
PaperWM:start()

-- Start SecureInput-immune Carbon hotkey modals, mouse routing, and global hotkeys
LinuxKeys.start()

-- AC-only animated .mov desktop wallpaper (zero GPU usage on battery)
DesktopWallpaper = dofile(hs.configdir .. "/desktop_live.lua"):start()

-- Sloppy focus (focus follows mouse) for PaperWM tiled windows.
-- Hovering a partially-visible window focuses it so PaperWM slides it into view,
-- while ignoring 1px off-screen edge slivers, drags, and modifier chords.
local sloppyFocusTimer = nil
local lastSloppyFocusTime = 0
local SLOPPY_FOCUS_DELAY = 0.08
local SLOPPY_FOCUS_COOLDOWN = 0.35

local function focusWindowUnderCursor()
    sloppyFocusTimer = nil
    local now = hs.timer.secondsSinceEpoch()
    if now - lastSloppyFocusTime < SLOPPY_FOCUS_COOLDOWN then return end
    if next(hs.mouse.getButtons()) ~= nil then return end

    local mods = hs.eventtap.checkKeyboardModifiers()
    if mods.alt or mods.cmd or mods.ctrl then return end

    local pos = hs.mouse.absolutePosition()
    local screen = hs.mouse.getCurrentScreen()
    if not screen then return end
    local sf = screen:frame()
    -- Skip menu bar and outermost 4px edges (where PaperWM parks off-screen slivers)
    if pos.y < sf.y or pos.x <= sf.x + 4 or pos.x >= sf.x2 - 4 then return end

    local topWin = nil
    for _, win in ipairs(hs.window.orderedWindows()) do
        if win:isVisible()
            and win:title() ~= "DesktopLiveWallpaper"
            and hs.geometry.point(pos):inside(win:frame())
        then
            topWin = win
            break
        end
    end
    if not topWin then return end

    local focused = hs.window.focusedWindow()
    if focused and topWin:id() == focused:id() then return end

    -- Only auto-focus PaperWM-tiled windows with enough visible area (not 1px edge slivers)
    if not PaperWM.state.windowIndex(topWin) then return end
    local wf = topWin:frame()
    local visibleW = math.min(wf.x2, sf.x2) - math.max(wf.x, sf.x)
    if visibleW < 40 then return end

    lastSloppyFocusTime = now
    topWin:focus()
end

SloppyFocusWatcher = hs.eventtap.new({ hs.eventtap.event.types.mouseMoved }, function()
    if sloppyFocusTimer then sloppyFocusTimer:stop() end
    sloppyFocusTimer = hs.timer.doAfter(SLOPPY_FOCUS_DELAY, focusWindowUnderCursor)
    return false
end):start()

-- Re-tile cleanly after plugging/unplugging external displays (debounced so macOS finishes settling)
local screenRetileTimer = nil
ScreenWatcher = hs.screen.watcher.new(function()
    if screenRetileTimer then screenRetileTimer:stop() end
    screenRetileTimer = hs.timer.doAfter(1.5, function()
        screenRetileTimer = nil
        PaperWM:stop()
        PaperWM:start()
    end)
end):start()

hs.alert.show("Hammerspoon + PaperWM loaded")
