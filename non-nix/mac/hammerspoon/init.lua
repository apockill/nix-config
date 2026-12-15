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
--   * Column-steps PaperWM focus on Cmd+scroll anywhere, or bare scroll over
--     the top menu bar / bottom Dock strip (matching GNOME PaperWM panel scroll).
local DRAG_INTERVAL = 1 / 120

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
        return windowUnderPointFast(self, event:location())
    end

    local EventSourceUserData = hs.eventtap.event.properties.eventSourceUserData

    return function(event)
        if LinuxKeys and LinuxKeys.CTRL_CLICK_REWRITE_TAG
            and event:getProperty(EventSourceUserData) == LinuxKeys.CTRL_CLICK_REWRITE_TAG
        then
            return false
        end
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

-- Apply user-tuned PaperWM settings from LinuxKeys contract
PaperWM.window_ratios = LinuxKeys.PAPERWM_SETTINGS.window_ratios
PaperWM.swipe_fingers = LinuxKeys.PAPERWM_SETTINGS.swipe_fingers
PaperWM.swipe_gain    = LinuxKeys.PAPERWM_SETTINGS.swipe_gain
PaperWM.window_gap    = LinuxKeys.PAPERWM_SETTINGS.window_gap
PaperWM.drag_window   = LinuxKeys.PAPERWM_SETTINGS.drag_window
PaperWM.scroll_window = LinuxKeys.PAPERWM_SETTINGS.scroll_window
PaperWM.scroll_gain   = LinuxKeys.PAPERWM_SETTINGS.scroll_gain
PaperWM.lift_window   = LinuxKeys.PAPERWM_SETTINGS.lift_window

-- Ensure at least 5 user Spaces exist on the primary display (matches Linux 5-workspace setup)
local WORKSPACE_COUNT = 5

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

ensureWorkspaces(WORKSPACE_COUNT)

PaperWM.window_filter:setAppFilter("Hammerspoon", { rejectTitles = "^DesktopLiveWallpaper$" })
-- Patch PaperWM Mission Control thumbnail title matcher (used as fallback) so
-- Chromium windows match cleanly despite " - Google Chrome - <Profile>" suffixes.
if PaperWM.space and PaperWM.space.MissionControl and PaperWM.space.MissionControl.moveWindowToSpace then
    local fn = PaperWM.space.MissionControl.moveWindowToSpace
    for i = 1, 30 do
        local name = debug.getupvalue(fn, i)
        if not name then break end
        if name == "titleMatches" then
            debug.setupvalue(fn, i, LinuxKeys.missionControlTitleMatches)
            break
        end
    end
end

-- Fast zero-Mission-Control Option+Cmd+1..5 window mover:
-- Grabs a verified safe point on the window's titlebar (leftMouseDown + 2px nudge),
-- triggers native macOS "Switch to Desktop 1..5" (Ctrl+Option+1..5) so macOS carries
-- the held window directly to the target Space in one smooth slide (~300ms, no
-- Mission Control overview flash), releases, and re-tiles on the destination Space.
-- Falls back automatically to PaperWM's Mission Control drag if the grab is declined.
local fastSpaceMoveActive = false
local fastMoveEventNum = 42000

local function postNativeSpaceSwitch(index)
    local key = tostring(index)
    local down = hs.eventtap.event.newKeyEvent({ "ctrl", "alt" }, key, true)
    down:setFlags({ ctrl = true, alt = true })
    down:post()
    local up = hs.eventtap.event.newKeyEvent({ "ctrl", "alt" }, key, false)
    up:setFlags({ ctrl = true, alt = true })
    up:post()
end

local function pickSafeTitlebarPoint(win, screenFrame)
    local wf = win:frame()
    local axw = hs.axuielement.windowElement(win)
    local cb = axw and axw:attributeValue("AXCloseButton")
    local zb = axw and (axw:attributeValue("AXFullScreenButton") or axw:attributeValue("AXZoomButton"))
    local cf = cb and cb:attributeValue("AXFrame")
    local zf = zb and zb:attributeValue("AXFrame")
    local candidates = LinuxKeys.computeTitlebarGrabPoints(wf, screenFrame, cf, zf)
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
    -- Only Spaces 1..WORKSPACE_COUNT have native Ctrl+Option+1..N symbolichotkeys bound
    if type(index) ~= "number" or index < 1 or index > WORKSPACE_COUNT then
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

    -- Pause mouse watchers so PaperWM Cmd+drag and sloppy focus ignore the synthetic hold
    local pausedTaps = {}
    local function pauseTap(tap)
        if tap and tap:isEnabled() then
            tap:stop()
            table.insert(pausedTaps, tap)
        end
    end
    pauseTap(PaperWM.events and PaperWM.events.mouse_watcher)
    pauseTap(SloppyFocusWatcher)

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
        for _, tap in ipairs(pausedTaps) do
            tap:start()
        end
        fastSpaceMoveActive = false

        if succeeded then
            if wasTiled and PaperWM.floating.isFloating(win) then
                PaperWM.floating.toggleFloating(win)
            end
            win:focus()
        else
            if wasTiled and PaperWM.floating.isFloating(win) then
                PaperWM.floating.toggleFloating(win)
            end
            origMoveWindowToSpace(index)
        end
    end

    -- Step 1: Move to titlebar grab spot and press left mouse button
    hs.eventtap.event.newMouseEvent(ET.mouseMoved, grabPt):rawFlags(0):post()
    hs.timer.doAfter(0.01, function()
        postMouse(ET.leftMouseDown, grabPt, 0)
        -- Step 2: Tiny 2px nudge so WindowServer locks the window into drag state
        hs.timer.doAfter(0.015, function()
            postMouse(ET.leftMouseDragged, dragPt, 2)
            -- Step 3: Trigger native macOS Space slide (Ctrl+Option+1..4)
            hs.timer.doAfter(0.015, function()
                postNativeSpaceSwitch(index)
                -- Step 4: Poll until window arrives on destination Space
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
                        -- Brief 20ms settle so Space transition completes cleanly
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

PaperWM:bindHotkeys(LinuxKeys.buildPaperWMHotkeys(PaperWM.default_hotkeys))
PaperWM:start()

-- Start SecureInput-immune Carbon hotkey modals, mouse routing, and global hotkeys
LinuxKeys.start()

-- AC-only animated .mov desktop wallpaper (zero GPU usage on battery)
DesktopWallpaper = dofile(hs.configdir .. "/desktop_live.lua"):start()

-- Sloppy focus (focus follows mouse) for PaperWM tiled windows.
-- Near-instant (~1ms, leading-edge 60Hz throttled — fires while the cursor is
-- still moving instead of waiting for the mouse to stop) using PaperWM's cached
-- windowList instead of slow hs.window.orderedWindows(). Preserves safety around
-- floating dialogs/popups, 1px off-screen slivers, drags, and modifier chords.
local sloppyTimer = nil
local sloppyScheduledAt = 0
local lastSloppyCheckTime = 0
local slideGuardUntil = 0
local lastFocusedId = nil
local lastFocusedFrame = nil
local sloppySuppressUntil = {}
local SLOPPY_THROTTLE = 1 / 60
local SLOPPY_STALE_SEC = 0.25

local function pointInFrame(pos, f)
    return f and pos.x >= f.x and pos.x <= f.x2 and pos.y >= f.y and pos.y <= f.y2
end

local function isWindowFocusable(win, now)
    if not win then return false end
    local id = win:id()
    if not id then return false end
    local suppressedUntil = sloppySuppressUntil[id]
    if suppressedUntil then
        if now < suppressedUntil then
            return false
        end
        sloppySuppressUntil[id] = nil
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
        sloppySuppressUntil[id] = hs.timer.secondsSinceEpoch() + 1.0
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
            sloppySuppressUntil[id] = nil
        end
    end)
end

local function focusWindowUnderCursor()
    local now = hs.timer.secondsSinceEpoch()
    lastSloppyCheckTime = now
    if now < slideGuardUntil then return end
    if fastSpaceMoveActive or (PaperWM.space and PaperWM.space.MissionControl and PaperWM.space.MissionControl.moving) then
        return
    end
    if next(hs.mouse.getButtons()) ~= nil then return end

    local mods = hs.eventtap.checkKeyboardModifiers()
    if mods.alt or mods.cmd or mods.ctrl then return end

    local pos = hs.mouse.absolutePosition()
    local screen = hs.mouse.getCurrentScreen()
    if not screen then return end
    local sf = screen:frame()
    -- Skip menu bar, Dock strip, and outermost 4px edges (where PaperWM parks slivers)
    if pos.y < sf.y or pos.y >= sf.y2 or pos.x <= sf.x + 4 or pos.x >= sf.x2 - 4 then
        return
    end

    local focused = hs.window.focusedWindow()
    local focusedId = focused and focused:id()
    if focused then
        -- Never steal focus while a transient popover, Chrome profile/extension
        -- bubble, chooser, dialog, or sheet is focused (moving the mouse off the
        -- trigger button toward the popup would otherwise dismiss it immediately).
        if not focused:isStandard() or focused:subrole() ~= "AXStandardWindow" then
            return
        end
    end
    if focusedId then
        if focusedId ~= lastFocusedId or not lastFocusedFrame then
            lastFocusedId = focusedId
            lastFocusedFrame = focused:frame()
        end
        -- Fast path: cursor is still inside the currently focused window (0 AX IPC)
        if pointInFrame(pos, lastFocusedFrame) then
            -- Re-verify frame only if cursor is near edges? No: focused window
            -- only changes frame on tile/resize/drag, which is rare; if cursor
            -- stays inside the focused PaperWM or floating window, nothing to do.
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

    -- Find PaperWM-tiled window under cursor (check active row first in stacked columns)
    local targetWin, targetFrame = nil, nil
    for colIdx, col in ipairs(cols) do
        local isStacked = PaperWM.state.isStacked and PaperWM.state.isStacked(space, colIdx)
        if isStacked and PaperWM.state.activeRow then
            local activeRow = PaperWM.state.activeRow(space, colIdx)
            local aw = col[activeRow]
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

    -- Ignore 1px off-screen edge slivers
    local visibleW = math.min(targetFrame.x2, sf.x2) - math.max(targetFrame.x, sf.x)
    if visibleW < 40 then return end

    -- Only apply a brief slide guard if focusing this partially off-screen window
    -- will trigger PaperWM to slide it onto screen (fully visible = 0ms cooldown)
    if targetFrame.x < sf.x or targetFrame.x2 > sf.x2 then
        slideGuardUntil = now + (hs.window.animationDuration or 0.2) + 0.04
    end

    lastFocusedId = targetWin:id()
    lastFocusedFrame = targetFrame
    targetWin:focus()
end

SloppyFocusWatcher = hs.eventtap.new({ hs.eventtap.event.types.mouseMoved }, function()
    local now = hs.timer.secondsSinceEpoch()
    -- Hold the timer in a strong module-level reference and self-heal if a
    -- scheduled timer is ever dropped or delayed across sleep/display changes.
    if sloppyTimer and sloppyTimer:running() and (now - sloppyScheduledAt) < SLOPPY_STALE_SEC then
        return false
    end
    if sloppyTimer then
        sloppyTimer:stop()
        sloppyTimer = nil
    end
    local elapsed = now - lastSloppyCheckTime
    local delay = (elapsed >= SLOPPY_THROTTLE) and 0 or math.max(0, SLOPPY_THROTTLE - elapsed)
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

-- Bare middle-drag (slide) and right-drag (lift) work anywhere on a PaperWM
-- window by default, except for windows matching TITLEBAR_ONLY_DRAG_RULES
-- (e.g. 3D viewers / CAD tools that need native middle/right-drag orbiting),
-- where bare drags are restricted to the top titlebar/tab-bar strip (~44px).
-- Optional machine-local rules can be placed in ~/.hammerspoon/local_drag_rules.lua
-- returning a list of { bundleID = ..., titleContains = ... } tables.
local TITLEBAR_DRAG_HEIGHT = 44
local titlebarOnlyDragRules = {}
for _, rule in ipairs(LinuxKeys.TITLEBAR_ONLY_DRAG_RULES or {}) do
    table.insert(titlebarOnlyDragRules, rule)
end
do
    local localRulesPath = hs.configdir .. "/local_drag_rules.lua"
    local ok, extra = pcall(dofile, localRulesPath)
    if ok and type(extra) == "table" then
        for _, rule in ipairs(extra) do
            table.insert(titlebarOnlyDragRules, rule)
        end
    end
end

local function isPointInWindowTitlebar(pt, win, frameMap)
    if not win then return false end
    local f = (frameMap and frameMap[win:id()]) or win:frame()
    return f ~= nil and pt.y >= f.y and pt.y <= (f.y + TITLEBAR_DRAG_HEIGHT)
end

local function canStartBareWindowDrag(pt, win, frameMap)
    if not win then return false end
    local app = win:application()
    local bid = app and app:bundleID() or nil
    local title = win:title() or ""
    if LinuxKeys.isTitlebarOnlyDragWindow(bid, title, titlebarOnlyDragRules) then
        return isPointInWindowTitlebar(pt, win, frameMap)
    end
    return true
end

-- Middle-click + drag slides the PaperWM ribbon 1:1 without needing Cmd
-- (anywhere on normal windows; top 44px titlebar on titlebar-only windows).
-- Uses an 8px drag threshold so normal middle-click taps (<8px) replay cleanly.
local MIDDLE_DRAG_THRESHOLD = 8
local MIDDLE_REPLAY_TAG = 0x50574D
local midPending, midStart, midCoro = false, nil, nil
local midAppliedX, midLatestX, midTimer, midIdleTicks = nil, nil, nil, 0

local function stopMidTimer()
    if midTimer then
        midTimer:stop()
        midTimer = nil
    end
    midIdleTicks = 0
end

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

local function ensureMidTimer()
    if midTimer then return end
    midIdleTicks = 0
    flushMidDrag()
    midTimer = hs.timer.doEvery(DRAG_INTERVAL, function()
        if flushMidDrag() then
            midIdleTicks = 0
        else
            midIdleTicks = midIdleTicks + 1
            if midIdleTicks >= 3 then
                stopMidTimer()
            end
        end
    end)
end

do
    local ET = hs.eventtap.event.types
    local EP = hs.eventtap.event.properties
    MiddleDragWatcher = hs.eventtap.new({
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
            local win, _, _, _, frameMap = windowUnderPointFast(PaperWM, loc)
            if not canStartBareWindowDrag(loc, win, frameMap) then
                return false
            end
            midPending = true
            midStart = loc
            return true
        elseif et == ET.otherMouseDragged then
            if midCoro then
                midLatestX = ev:location().x
                ensureMidTimer()
                return true
            elseif midPending and midStart then
                local loc = ev:location()
                local dx = loc.x - midStart.x
                local dy = loc.y - midStart.y
                if (dx * dx + dy * dy) >= (MIDDLE_DRAG_THRESHOLD * MIDDLE_DRAG_THRESHOLD) then
                    midPending = false
                    local win, space, screen, winMap, frameMap = windowUnderPointFast(PaperWM, midStart)
                    if win and space and screen then
                        stopMidTimer()
                        midAppliedX = midStart.x
                        midLatestX = loc.x
                        midCoro = coroutine.wrap(fastSlideWindows)
                        midCoro(PaperWM, space, screen:frame(), winMap, frameMap)
                        ensureMidTimer()
                    end
                end
                return true
            end
        elseif et == ET.otherMouseUp then
            if midCoro then
                stopMidTimer()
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
                -- Replay clean middle-click tap (closes Chrome tabs / opens links)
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
end

-- Right-click + drag on a PaperWM-tiled window acts like PaperWM lift_window
-- (Option+Shift+Cmd+drag): lifts the window out of the ribbon, carries it 1:1
-- with the cursor at 120Hz via AXPosition, and drops it back into the ribbon
-- at the new position on release.
-- Normal right-click taps (<16px movement) replay immediately on mouseUp so
-- context menus still open; modifier + right-click and clicks outside tiled
-- windows (Dock, menu bar, popovers) pass through natively.
local RIGHT_DRAG_THRESHOLD = 16
local RIGHT_REPLAY_TAG = 0x505752
local rightPending = false
local rightStart, rightLiftWin, rightLiftAx, rightLiftPos = nil, nil, nil, nil
local rightAppliedX, rightAppliedY, rightLatestX, rightLatestY = nil, nil, nil, nil
local rightLiftTimer, rightIdleTicks = nil, 0

local function stopRightLiftTimer()
    if rightLiftTimer then
        rightLiftTimer:stop()
        rightLiftTimer = nil
    end
    rightIdleTicks = 0
end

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

local function ensureRightLiftTimer()
    if rightLiftTimer then return end
    rightIdleTicks = 0
    flushRightLift()
    rightLiftTimer = hs.timer.doEvery(DRAG_INTERVAL, function()
        if flushRightLift() then
            rightIdleTicks = 0
        else
            rightIdleTicks = rightIdleTicks + 1
            if rightIdleTicks >= 3 then
                stopRightLiftTimer()
            end
        end
    end)
end

do
    local ET = hs.eventtap.event.types
    local EP = hs.eventtap.event.properties

    local function resetRightLift()
        stopRightLiftTimer()
        rightPending = false
        rightStart = nil
        rightLiftWin, rightLiftAx, rightLiftPos = nil, nil, nil
        rightAppliedX, rightAppliedY, rightLatestX, rightLatestY = nil, nil, nil, nil
    end

    RightDragWatcher = hs.eventtap.new({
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
            local win, _, _, _, frameMap = windowUnderPointFast(PaperWM, loc)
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
                ensureRightLiftTimer()
                return true
            elseif rightPending and rightStart then
                local loc = ev:location()
                local dx = loc.x - rightStart.x
                local dy = loc.y - rightStart.y
                if (dx * dx + dy * dy) >= (RIGHT_DRAG_THRESHOLD * RIGHT_DRAG_THRESHOLD) then
                    rightPending = false
                    local win = windowUnderPointFast(PaperWM, rightStart)
                    if win then
                        stopRightLiftTimer()
                        local f = win:frame()
                        rightLiftWin = win
                        rightLiftAx = hs.axuielement.windowElement(win)
                        rightLiftPos = { x = f.x, y = f.y }
                        rightAppliedX, rightAppliedY = rightStart.x, rightStart.y
                        rightLatestX, rightLatestY = loc.x, loc.y
                        PaperWM.floating.toggleFloating(rightLiftWin)
                        ensureRightLiftTimer()
                    end
                end
                return true
            end
        elseif et == ET.rightMouseUp then
            if rightLiftWin then
                stopRightLiftTimer()
                flushRightLift()
                local win = rightLiftWin
                resetRightLift()
                PaperWM.floating.toggleFloating(win)
                slideGuardUntil = hs.timer.secondsSinceEpoch() + (hs.window.animationDuration or 0.2) + 0.05
                return true
            elseif rightPending and rightStart then
                local downPt = rightStart
                local upPt = ev:location()
                resetRightLift()
                -- Replay clean right-click tap so context menus open normally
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
end

-- Keep PaperWM and eventtaps healthy across monitor plug/unplug and sleep/unlock.
-- Avoids nuclear PaperWM:stop()/start() while locked (which caused hs.window.filter
-- registration failures against loginwindow) and re-enables any CGEventTaps macOS
-- quietly disables across sleep/display transitions.
local screenRetileTimer = nil
local systemLockedOrAsleep = false
local pendingRefreshOnUnlock = false

local function ensureRuntimeHealthy()
    lastFocusedId = nil
    lastFocusedFrame = nil
    if sloppyTimer then
        sloppyTimer:stop()
        sloppyTimer = nil
    end
    sloppyScheduledAt = 0
    if SloppyFocusWatcher and not SloppyFocusWatcher:isEnabled() then
        SloppyFocusWatcher:start()
    end
    if MiddleDragWatcher and not MiddleDragWatcher:isEnabled() then
        MiddleDragWatcher:start()
    end
    if RightDragWatcher and not RightDragWatcher:isEnabled() then
        RightDragWatcher:start()
    end
    if PaperWM.events and PaperWM.events.mouse_watcher and not PaperWM.events.mouse_watcher:isEnabled() then
        PaperWM.events.mouse_watcher:start()
    end
    if PaperWM.events and PaperWM.events.scroll_watcher and not PaperWM.events.scroll_watcher:isEnabled() then
        PaperWM.events.scroll_watcher:start()
    end
    if LinuxKeys and LinuxKeys.ensureEventTapsAlive then
        LinuxKeys.ensureEventTapsAlive()
    end
end

local function schedulePaperWMRefresh(delaySec)
    if screenRetileTimer then
        screenRetileTimer:stop()
        screenRetileTimer = nil
    end
    if systemLockedOrAsleep then
        pendingRefreshOnUnlock = true
        return
    end
    screenRetileTimer = hs.timer.doAfter(delaySec or 0.9, function()
        screenRetileTimer = nil
        if systemLockedOrAsleep then
            pendingRefreshOnUnlock = true
            return
        end
        pendingRefreshOnUnlock = false
        ensureRuntimeHealthy()
        PaperWM.windows.refreshWindows()
    end)
end

ScreenWatcher = hs.screen.watcher.new(function()
    schedulePaperWMRefresh(0.9)
end):start()

PaperWMWakeWatcher = hs.caffeinate.watcher.new(function(eventType)
    local cw = hs.caffeinate.watcher
    if eventType == cw.screensDidSleep
        or eventType == cw.systemWillSleep
        or eventType == cw.screensDidLock
        or eventType == cw.sessionDidResignActive
    then
        systemLockedOrAsleep = true
    elseif eventType == cw.screensDidWake
        or eventType == cw.systemDidWake
        or eventType == cw.screensDidUnlock
        or eventType == cw.sessionDidBecomeActive
    then
        systemLockedOrAsleep = false
        ensureRuntimeHealthy()
        if pendingRefreshOnUnlock then
            schedulePaperWMRefresh(0.8)
        end
    end
end):start()

hs.alert.show("Hammerspoon + PaperWM loaded")
