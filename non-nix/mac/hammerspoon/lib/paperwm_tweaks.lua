-- lib/paperwm_tweaks.lua
-- Performance and ergonomics overrides for PaperWM.spoon without modifying
-- upstream Spoon files:
--   * Disables AXEnhancedUserInterface around Chromium/Electron moves/slides.
--   * Replaces hs.window.get(id) scans with cached PaperWM.state lookups + 120Hz
--     frame coalescing + direct AXPosition for 1:1 cursor-locked Cmd+drag.
--   * Column-steps PaperWM focus on Cmd+scroll anywhere or bare scroll on menu bar/Dock.
--   * Ensures N user Spaces exist, patches Mission Control Chrome title matching,
--     and implements fast zero-Mission-Control Option+Cmd+1..N Space moves.

local M = {}

--- Leading-edge frame coalescer for 120Hz AXPosition drags.
--- Calls `flushFn()` immediately on the first move (0ms start latency), then at
--- `interval` until 3 consecutive idle ticks auto-stop the timer.
function M.createDragCoalescer(interval, flushFn)
    local timer = nil
    local idleTicks = 0

    local coalescer = {}

    function coalescer:stop()
        if timer then
            timer:stop()
            timer = nil
        end
        idleTicks = 0
    end

    function coalescer:trigger()
        if timer then return end
        idleTicks = 0
        flushFn()
        timer = hs.timer.doEvery(interval, function()
            if flushFn() then
                idleTicks = 0
            else
                idleTicks = idleTicks + 1
                if idleTicks >= 3 then
                    coalescer:stop()
                end
            end
        end)
    end

    return coalescer
end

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

local function ensureWorkspaces(targetCount)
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
        for _ = 1, targetCount do
            local cur = countUserSpaces()
            if cur >= targetCount then break end
            local ok = hs.spaces.addSpaceToScreen(scr, false)
            if not ok then break end
            hs.timer.usleep(250000)
            if countUserSpaces() <= cur then break end
        end
    end)
end

function M.apply(PaperWM, opts)
    local Config = opts.config
    local Routing = opts.routing
    local dragInterval = 1 / ((Config.mouse and Config.mouse.drag_hz) or 120)
    local workspaceCount = Config.workspaces or 5

    -- 1. Smooth Chromium/Electron resizes by temporarily disabling AXEnhancedUserInterface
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

    -- 2. O(1) lookup of live hs.window objects cached in PaperWM.state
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

    local function windowUnderPointFast(self, pt)
        local cursor = hs.geometry.new(pt)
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
                for i = 1, #windows do
                    moveItem(windows[i], dx)
                end
            elseif dx < 0 then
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

    -- 3. Override PaperWM swipe, mouse (Cmd+drag & lift_window), and scroll handlers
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
        local LeftMouseDown       = hs.eventtap.event.types.leftMouseDown
        local LeftMouseDragged    = hs.eventtap.event.types.leftMouseDragged
        local LeftMouseUp         = hs.eventtap.event.types.leftMouseUp
        local EventSourceUserData = hs.eventtap.event.properties.eventSourceUserData

        local lift_window, lift_ax, lift_pos = nil, nil, nil
        local liftAppliedX, liftAppliedY, liftLatestX, liftLatestY = nil, nil, nil, nil
        local drag_coro = nil
        local dragAppliedX, dragLatestX = nil, nil

        local function flushDrag()
            if drag_coro and dragLatestX and dragAppliedX then
                local dx = dragLatestX - dragAppliedX
                if dx ~= 0 then
                    dragAppliedX = dragLatestX
                    drag_coro(dx)
                    return true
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
                    return true
                end
            end
            return false
        end

        local dragCoalescer = M.createDragCoalescer(dragInterval, flushDrag)

        return function(event)
            if event:getProperty(EventSourceUserData) == Routing.CTRL_CLICK_REWRITE_TAG then
                return false
            end
            local delete_event = false
            local et = event:getType()
            if et == LeftMouseDown then
                local flags = event:getFlags()
                if self.drag_window and flags:containExactly(self.drag_window) then
                    local drag_window, space, screen, winMap, frameMap = windowUnderPointFast(self, event:location())
                    if drag_window and space and screen then
                        dragCoalescer:stop()
                        local loc = event:location()
                        dragAppliedX = loc.x
                        dragLatestX  = loc.x
                        drag_coro = coroutine.wrap(fastSlideWindows)
                        drag_coro(self, space, screen:frame(), winMap, frameMap)
                        delete_event = true
                    end
                elseif self.lift_window and flags:containExactly(self.lift_window) then
                    local win = windowUnderPointFast(self, event:location())
                    if win then
                        dragCoalescer:stop()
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
                    dragCoalescer:trigger()
                    delete_event = true
                elseif lift_window then
                    local loc = event:location()
                    liftLatestX, liftLatestY = loc.x, loc.y
                    dragCoalescer:trigger()
                    delete_event = true
                end
            elseif et == LeftMouseUp then
                if drag_coro then
                    dragCoalescer:stop()
                    flushDrag()
                    drag_coro(nil)
                    drag_coro = nil
                    dragAppliedX, dragLatestX = nil, nil
                    delete_event = true
                elseif lift_window then
                    dragCoalescer:stop()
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
        local DeltaAxis1   = hs.eventtap.event.properties.scrollWheelEventDeltaAxis1
        local DeltaAxis2   = hs.eventtap.event.properties.scrollWheelEventDeltaAxis2
        local PointAxis1   = hs.eventtap.event.properties.scrollWheelEventPointDeltaAxis1
        local PointAxis2   = hs.eventtap.event.properties.scrollWheelEventPointDeltaAxis2
        local IsContinuous = hs.eventtap.event.properties.scrollWheelEventIsContinuous

        local DISCRETE_COOLDOWN = 0.08
        local CONTINUOUS_COOLDOWN = 0.16
        local CONTINUOUS_THRESHOLD = 40
        local lastStepTime = 0
        local continuousAcc = 0

        local function isCursorOnBarOrDock(event)
            local loc = event:location()
            for _, scr in ipairs(hs.screen.allScreens()) do
                local ff = scr:fullFrame()
                if loc.x >= ff.x and loc.x < ff.x + ff.w
                    and loc.y >= ff.y and loc.y < ff.y + ff.h
                then
                    local f = scr:frame()
                    return loc.y < f.y or loc.y >= (f.y + f.h)
                        or loc.x < f.x or loc.x >= (f.x + f.w)
                end
            end
            return false
        end

        local function stepColumn(dir)
            hs.timer.doAfter(0, function()
                local Direction = self.windows.Direction
                self.windows.focusWindow(dir > 0 and Direction.LEFT or Direction.RIGHT)
            end)
        end

        return function(event)
            if not (self.scroll_window and event:getType() == ScrollWheel) then
                return false
            end
            local flags = event:getFlags()
            local isCmdScroll = flags:containExactly(self.scroll_window or {})
            local isBarScroll = (not isCmdScroll) and flags:containExactly({}) and isCursorOnBarOrDock(event)
            if not (isCmdScroll or isBarScroll) then
                return false
            end

            local now = hs.timer.secondsSinceEpoch()
            local isCont = event:getProperty(IsContinuous) or 0
            if isCont ~= 0 then
                local p1 = event:getProperty(PointAxis1) or 0
                local p2 = event:getProperty(PointAxis2) or 0
                local pd = (math.abs(p1) > math.abs(p2)) and p1 or p2
                if pd == 0 then return true end
                if now - lastStepTime < CONTINUOUS_COOLDOWN then return true end
                continuousAcc = continuousAcc + pd
                if math.abs(continuousAcc) >= CONTINUOUS_THRESHOLD then
                    local dir = continuousAcc > 0 and 1 or -1
                    continuousAcc = 0
                    lastStepTime = now
                    stepColumn(dir)
                end
            else
                local d1 = event:getProperty(DeltaAxis1) or 0
                local d2 = event:getProperty(DeltaAxis2) or 0
                local delta = (math.abs(d1) > math.abs(d2)) and d1 or d2
                if delta ~= 0 and (now - lastStepTime >= DISCRETE_COOLDOWN) then
                    lastStepTime = now
                    stepColumn(delta > 0 and 1 or -1)
                end
            end
            return true
        end
    end

    -- 4. Apply user PaperWM settings, ensure N Spaces exist, ignore live wallpaper
    for key, val in pairs(Config.paperwm) do
        if key ~= "animation_duration" then
            PaperWM[key] = val
        end
    end
    ensureWorkspaces(workspaceCount)
    PaperWM.window_filter:setAppFilter("Hammerspoon", { rejectTitles = "^DesktopLiveWallpaper$" })

    -- 5. Patch Mission Control fallback title matcher for Chromium profile suffixes
    if PaperWM.space and PaperWM.space.MissionControl and PaperWM.space.MissionControl.moveWindowToSpace then
        local fn = PaperWM.space.MissionControl.moveWindowToSpace
        for i = 1, 30 do
            local name = debug.getupvalue(fn, i)
            if not name then break end
            if name == "titleMatches" then
                debug.setupvalue(fn, i, Routing.missionControlTitleMatches)
                break
            end
        end
    end

    -- 6. Fast zero-Mission-Control Option+Cmd+1..N window mover (falls back to Mission Control)
    local fastSpaceMoveActive = false
    local fastMoveEventNum = 42000

    local function pickSafeTitlebarPoint(win, screenFrame)
        local wf = win:frame()
        local axw = hs.axuielement.windowElement(win)
        local cb = axw and axw:attributeValue("AXCloseButton")
        local zb = axw and (axw:attributeValue("AXFullScreenButton") or axw:attributeValue("AXZoomButton"))
        local cf = cb and cb:attributeValue("AXFrame")
        local zf = zb and zb:attributeValue("AXFrame")
        local candidates = Routing.computeTitlebarGrabPoints(wf, screenFrame, cf, zf)
        local sys = hs.axuielement.systemWideElement()
        local badRoles = {
            AXButton = true,
            AXRadioButton = true,
            AXCheckBox = true,
            AXMenuButton = true,
            AXPopUpButton = true,
            AXTextField = true,
            AXTab = true,
        }
        for _, pt in ipairs(candidates) do
            local el = sys and sys:elementAtPosition(pt)
            local role = el and el:attributeValue("AXRole")
            if not badRoles[role] then
                return pt
            end
        end
        return candidates[1]
    end

    local origMoveWindowToSpace = PaperWM.space.moveWindowToSpace
    PaperWM.space.moveWindowToSpace = function(index)
        if fastSpaceMoveActive or (PaperWM.space.MissionControl and PaperWM.space.MissionControl.moving) then
            return
        end
        if type(index) ~= "number" or index < 1 or index > workspaceCount then
            return origMoveWindowToSpace(index)
        end

        local win = hs.window.focusedWindow()
        if not win then return end
        local newSpace = PaperWM.space.MissionControl:getSpaceID(index)
        if not newSpace or hs.spaces.spaceType(newSpace) ~= "user" then return end
        local winSpaces = hs.spaces.windowSpaces(win) or {}
        if winSpaces[1] == newSpace then return end

        local oldScreen = win:screen()
        local newScreen = hs.screen(hs.spaces.spaceDisplay(newSpace))
        if not oldScreen or not newScreen or oldScreen:id() ~= newScreen:id() then
            return origMoveWindowToSpace(index)
        end

        local grabPt = pickSafeTitlebarPoint(win, oldScreen:frame())
        if not grabPt then
            return origMoveWindowToSpace(index)
        end

        fastSpaceMoveActive = true
        local origCursor = hs.mouse.absolutePosition()
        local wasTiled = not PaperWM.floating.isFloating(win)
        if wasTiled then
            PaperWM.floating.toggleFloating(win)
        end

        local pausedMouseWatcher = false
        if PaperWM.events and PaperWM.events.mouse_watcher and PaperWM.events.mouse_watcher:isEnabled() then
            PaperWM.events.mouse_watcher:stop()
            pausedMouseWatcher = true
        end
        local pausedSloppy = opts.pauseSloppyFocus and opts.pauseSloppyFocus() or false

        fastMoveEventNum = fastMoveEventNum + 1
        local evNum = fastMoveEventNum
        local dragPt = { x = grabPt.x + 2, y = grabPt.y }
        local ET = hs.eventtap.event.types
        local EP = hs.eventtap.event.properties

        local function postMouse(et, pt, dx)
            hs.eventtap.event.newMouseEvent(et, pt)
                :rawFlags(0)
                :setProperty(EP.mouseEventNumber, evNum)
                :setProperty(EP.mouseEventClickState, 1)
                :setProperty(EP.mouseEventDeltaX, dx or 0)
                :setProperty(EP.mouseEventDeltaY, 0)
                :post()
        end

        local function finish(succeeded)
            postMouse(ET.leftMouseUp, dragPt, 0)
            hs.mouse.absolutePosition(origCursor)
            if pausedMouseWatcher and PaperWM.events and PaperWM.events.mouse_watcher then
                PaperWM.events.mouse_watcher:start()
            end
            if pausedSloppy and opts.resumeSloppyFocus then
                opts.resumeSloppyFocus()
            end
            fastSpaceMoveActive = false

            if wasTiled and PaperWM.floating.isFloating(win) then
                PaperWM.floating.toggleFloating(win)
            end
            if succeeded then
                win:focus()
            else
                origMoveWindowToSpace(index)
            end
        end

        hs.eventtap.event.newMouseEvent(ET.mouseMoved, grabPt):rawFlags(0):post()
        hs.timer.doAfter(0.01, function()
            postMouse(ET.leftMouseDown, grabPt, 0)
            hs.timer.doAfter(0.015, function()
                postMouse(ET.leftMouseDragged, dragPt, 2)
                hs.timer.doAfter(0.015, function()
                    opts.switchToSpaceDirect(index)
                    local deadline = hs.timer.secondsSinceEpoch() + 0.90
                    local pollTimer = nil
                    pollTimer = hs.timer.doEvery(0.025, function()
                        local curSpaces = hs.spaces.windowSpaces(win) or {}
                        local arrived = false
                        for _, s in ipairs(curSpaces) do
                            if s == newSpace then arrived = true; break end
                        end
                        local activeNow = hs.spaces.activeSpaceOnScreen(newScreen)
                        if arrived and activeNow == newSpace then
                            pollTimer:stop()
                            hs.timer.doAfter(0.02, function() finish(true) end)
                        elseif hs.timer.secondsSinceEpoch() >= deadline then
                            pollTimer:stop()
                            finish(arrived)
                        end
                    end)
                end)
            end)
        end)
    end

    return {
        createDragCoalescer = M.createDragCoalescer,
        windowUnderPointFast = windowUnderPointFast,
        fastSlideWindows = fastSlideWindows,
        isFastSpaceMoveActive = function() return fastSpaceMoveActive end,
        ensureAlive = function()
            if PaperWM.events and PaperWM.events.mouse_watcher and not PaperWM.events.mouse_watcher:isEnabled() then
                PaperWM.events.mouse_watcher:start()
            end
            if PaperWM.events and PaperWM.events.scroll_watcher and not PaperWM.events.scroll_watcher:isEnabled() then
                PaperWM.events.scroll_watcher:start()
            end
        end,
    }
end

return M
