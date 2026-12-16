-- lib/linux_keys.lua
-- Hammerspoon runtime for Linux-style keybindings, app launchers, window
-- switcher, Mission Control expansion, Ctrl+click rewrite, and Ctrl+scroll zoom.
-- Delegates all pure routing/config contracts to lib/routing.lua.

local Routing = require("lib.routing")

local M = {}

local runtime = {
    started = false,
    guiModal = nil,
    termModal = nil,
    activeModal = nil,
    appWatcher = nil,
    mouseTap = nil,
    flagsTap = nil,
    hotkeys = {},
    chooser = nil,
    leftCmdTap = nil,
    rewritingCtrlClick = false,
    mcExpandTimer = nil,
}

local function modsListToFlags(mods)
    local out = {}
    for _, m in ipairs(mods or {}) do
        out[m] = true
    end
    return out
end

local function postKeyToApp(app, mods, key)
    local outFlags = modsListToFlags(mods)
    local down = hs.eventtap.event.newKeyEvent(mods, key, true)
    down:setFlags(outFlags)
    down:post(app)
    local up = hs.eventtap.event.newKeyEvent(mods, key, false)
    up:setFlags(outFlags)
    up:post(app)
end

-- Trigger native macOS "Switch to Desktop N" (symbolichotkeys 118..122 = Ctrl+Option+1..N).
function M.switchToSpaceDirect(index)
    local key = tostring(index)
    local down = hs.eventtap.event.newKeyEvent({ "ctrl", "alt" }, key, true)
    down:setFlags({ ctrl = true, alt = true })
    down:post()
    local up = hs.eventtap.event.newKeyEvent({ "ctrl", "alt" }, key, false)
    up:setFlags({ ctrl = true, alt = true })
    up:post()
end

local function getMissionControlState()
    local mcGroup = nil
    local wm = hs.application.applicationsForBundleID("com.apple.WindowManager")[1]
    if wm then
        local wme = hs.axuielement.applicationElement(wm)
        for _, el in ipairs(wme or {}) do
            if el.AXIdentifier == "mc.display" then
                mcGroup = wme
                break
            end
        end
    end
    if not mcGroup then
        local dock = hs.application.applicationsForBundleID("com.apple.dock")[1]
        if dock then
            local de = hs.axuielement.applicationElement(dock)
            for _, el in ipairs(de or {}) do
                if el.AXIdentifier == "mc" then
                    mcGroup = el
                    break
                end
            end
        end
    end
    if not mcGroup then
        return false, 0
    end
    local maxBarH = 0
    for _, disp in ipairs(mcGroup) do
        if disp.AXIdentifier == "mc.display" then
            for _, child in ipairs(disp) do
                if child.AXIdentifier == "mc.spaces" then
                    for _, sub in ipairs(child) do
                        if sub.AXIdentifier == "mc.spaces.list" and sub.AXFrame then
                            if sub.AXFrame.h > maxBarH then
                                maxBarH = sub.AXFrame.h
                            end
                        end
                    end
                end
            end
        end
    end
    return true, maxBarH
end

local function toggleMissionControlExpanded()
    if runtime.mcExpandTimer then
        runtime.mcExpandTimer:stop()
        runtime.mcExpandTimer = nil
    end

    if getMissionControlState() then
        hs.spaces.closeMissionControl()
        return
    end

    local origPos = hs.mouse.absolutePosition()
    local scr = hs.mouse.getCurrentScreen() or hs.screen.mainScreen()
    if not scr then
        hs.spaces.openMissionControl()
        return
    end
    local full = scr:fullFrame()
    local topPt = { x = math.floor(full.x + full.w / 2), y = full.y + 8 }
    local topNudge = { x = topPt.x + 1, y = topPt.y }
    local nudged = false

    -- Open Mission Control and move cursor to the top Spaces bar immediately
    -- so macOS begins expanding live desktop thumbnails as soon as it renders.
    hs.spaces.openMissionControl()
    hs.eventtap.event.newMouseEvent(hs.eventtap.event.types.mouseMoved, topPt):rawFlags(0):post()

    local deadline = hs.timer.secondsSinceEpoch() + 0.55
    runtime.mcExpandTimer = hs.timer.doEvery(0.02, function()
        local curPos = hs.mouse.absolutePosition()
        if math.abs(curPos.x - topPt.x) > 40 or math.abs(curPos.y - topPt.y) > 40 then
            if runtime.mcExpandTimer then runtime.mcExpandTimer:stop(); runtime.mcExpandTimer = nil end
            return
        end

        local openNow, barH = getMissionControlState()
        if openNow and barH > 40 then
            if runtime.mcExpandTimer then runtime.mcExpandTimer:stop(); runtime.mcExpandTimer = nil end
            hs.mouse.absolutePosition(origPos)
            return
        end

        if openNow and not nudged then
            nudged = true
            hs.eventtap.event.newMouseEvent(hs.eventtap.event.types.mouseMoved, topNudge):rawFlags(0):post()
        end

        if hs.timer.secondsSinceEpoch() >= deadline then
            if runtime.mcExpandTimer then runtime.mcExpandTimer:stop(); runtime.mcExpandTimer = nil end
            hs.mouse.absolutePosition(origPos)
        end
    end)
end

local function launchBrowser()
    local chrome = hs.application.get("com.google.Chrome")
    if chrome and chrome:selectMenuItem({ "File", "New Window" }) then
        chrome:activate()
    else
        hs.task.new("/usr/bin/open", nil, { "-a", "Google Chrome" }):start()
    end
end

local function launchTerminal()
    if hs.application.get("com.apple.Terminal") then
        hs.task.new("/usr/bin/osascript", nil, {
            "-e", 'tell application "Terminal" to do script ""',
            "-e", 'tell application "Terminal" to activate',
        }):start()
    else
        hs.task.new("/usr/bin/open", nil, { "-a", "Terminal" }):start()
    end
end

local function launchFinder()
    local finder = hs.application.get("com.apple.finder")
    if finder and finder:selectMenuItem({ "File", "New Finder Window" }) then
        finder:activate()
    else
        hs.task.new("/usr/bin/open", nil, { os.getenv("HOME") or "/" }):start()
    end
end

local function launchActivityMonitor()
    hs.task.new("/usr/bin/open", nil, { "/System/Applications/Utilities/Activity Monitor.app" }):start()
end

local function launchScreenshot()
    hs.task.new("/usr/sbin/screencapture", nil, { "-ic" }):start()
end

local function closeFocusedWindow()
    local win = hs.window.focusedWindow()
    if not win or win:title() == "DesktopLiveWallpaper" then return end
    win:close()
end

local function quitFrontmostApp()
    local app = hs.application.frontmostApplication()
    if not app then return end
    local bid = app:bundleID()
    if bid == "com.apple.finder" or bid == "org.hammerspoon.Hammerspoon" then
        return
    end
    app:kill()
end

local function showWindowSwitcher()
    local choices = {}
    local seen = {}
    for _, list in ipairs({ hs.window.orderedWindows(), hs.window.allWindows() }) do
        for _, win in ipairs(list) do
            local id = win:id()
            if id and not seen[id] and win:isStandard() and win:title() ~= "DesktopLiveWallpaper" then
                seen[id] = true
                local app = win:application()
                local appName = app and app:name() or ""
                local bid = app and app:bundleID() or nil
                local title = win:title()
                if title == "" then
                    title = appName
                end
                table.insert(choices, {
                    text = title,
                    subText = appName,
                    image = bid and hs.image.imageFromAppBundle(bid) or nil,
                    windowId = id,
                })
            end
        end
    end

    if not runtime.chooser then
        runtime.chooser = hs.chooser.new(function(choice)
            if not choice or not choice.windowId then return end
            local target = hs.window.get(choice.windowId)
            if target then
                target:unminimize()
                target:focus()
            end
        end)
        runtime.chooser:searchSubText(true)
        runtime.chooser:placeholderText("Switch window...")
    end

    runtime.chooser:choices(choices)
    runtime.chooser:query("")
    runtime.chooser:show()
end

local function appUnderPoint(pt)
    for _, win in ipairs(hs.window.orderedWindows()) do
        if win:isVisible()
            and win:title() ~= "DesktopLiveWallpaper"
            and hs.geometry.point(pt):inside(win:frame())
        then
            return win:application()
        end
    end
    return hs.application.frontmostApplication()
end

-- Bind a single Carbon hotkey entry onto a modal, validating live against
-- Routing.routeKeyEvent so app-focus race windows never misroute a keypress.
local function bindModalRoute(modal, mods, key, allowRepeat)
    local flags = modsListToFlags(mods)
    local fn = function()
        if runtime.leftCmdTap then
            runtime.leftCmdTap:onOtherInput()
        end
        local app = hs.application.frontmostApplication()
        if not app then return end
        local routed = Routing.routeKeyEvent(key, flags, app:bundleID())
        if routed then
            postKeyToApp(app, routed.mods, routed.key)
        else
            postKeyToApp(app, mods, key)
        end
    end
    modal:bind(mods, key, fn, nil, allowRepeat and fn or nil)
end

local function buildModals()
    -- Carbon hs.hotkey.modal stays 100% functional even when macOS Secure Input is active.
    local guiModal = hs.hotkey.modal.new()

    for _, k in ipairs(Routing.GUI_CTRL_KEY_LIST) do
        bindModalRoute(guiModal, { "ctrl" }, k, Routing.REPEATABLE_KEYS[k] == true)
    end
    bindModalRoute(guiModal, { "ctrl" }, "y", true)
    bindModalRoute(guiModal, { "ctrl" }, "left", true)
    bindModalRoute(guiModal, { "ctrl" }, "right", true)
    bindModalRoute(guiModal, { "ctrl" }, "delete", true)
    bindModalRoute(guiModal, { "ctrl" }, "forwarddelete", true)

    for _, k in ipairs(Routing.GUI_CTRL_SHIFT_KEY_LIST) do
        bindModalRoute(guiModal, { "ctrl", "shift" }, k, Routing.REPEATABLE_KEYS[k] == true)
    end
    bindModalRoute(guiModal, { "ctrl", "shift" }, "left", true)
    bindModalRoute(guiModal, { "ctrl", "shift" }, "right", true)

    bindModalRoute(guiModal, {}, "home", false)
    bindModalRoute(guiModal, {}, "end", false)
    bindModalRoute(guiModal, { "shift" }, "home", false)
    bindModalRoute(guiModal, { "shift" }, "end", false)

    local termModal = hs.hotkey.modal.new()
    bindModalRoute(termModal, { "ctrl", "shift" }, "c", false)
    bindModalRoute(termModal, { "ctrl", "shift" }, "v", false)

    return guiModal, termModal
end

local function syncModalForApp(app)
    local bid = app and app:bundleID() or nil
    local want = (bid ~= nil and Routing.TERMINAL_BUNDLE_IDS[bid] == true) and "terminal" or "gui"
    if want == runtime.activeModal then
        return
    end
    if runtime.activeModal == "gui" and runtime.guiModal then
        runtime.guiModal:exit()
    elseif runtime.activeModal == "terminal" and runtime.termModal then
        runtime.termModal:exit()
    end
    if want == "terminal" and runtime.termModal then
        runtime.termModal:enter()
    elseif want == "gui" and runtime.guiModal then
        runtime.guiModal:enter()
    end
    runtime.activeModal = want
end

function M.stop()
    if runtime.mcExpandTimer then
        runtime.mcExpandTimer:stop()
        runtime.mcExpandTimer = nil
    end
    if runtime.appWatcher then
        runtime.appWatcher:stop()
        runtime.appWatcher = nil
    end
    if runtime.guiModal then
        runtime.guiModal:exit()
        runtime.guiModal:delete()
        runtime.guiModal = nil
    end
    if runtime.termModal then
        runtime.termModal:exit()
        runtime.termModal:delete()
        runtime.termModal = nil
    end
    runtime.activeModal = nil
    if runtime.mouseTap then
        runtime.mouseTap:stop()
        runtime.mouseTap = nil
    end
    if runtime.flagsTap then
        runtime.flagsTap:stop()
        runtime.flagsTap = nil
    end
    for _, hk in ipairs(runtime.hotkeys) do
        hk:delete()
    end
    runtime.hotkeys = {}
    runtime.leftCmdTap = nil
    runtime.rewritingCtrlClick = false
    runtime.started = false
    return M
end

function M.start()
    if runtime.started then
        M.stop()
    end

    runtime.leftCmdTap = Routing.newLeftCmdTapTracker(Routing.CONFIG.left_cmd_tap_timeout)

    -- 1. App-scoped Carbon hotkey modals
    runtime.guiModal, runtime.termModal = buildModals()
    runtime.appWatcher = hs.application.watcher.new(function(_, eventType, appObject)
        if eventType == hs.application.watcher.activated then
            syncModalForApp(appObject)
        end
    end):start()
    syncModalForApp(hs.application.frontmostApplication())

    -- 2. Mouse eventtap: pure Ctrl+left-click -> in-place Cmd+left-click through
    --    WindowServer (tagged so PaperWM Cmd+drag ignores it), pure Ctrl+scroll ->
    --    PID-direct Cmd+=/Cmd+- zoom in GUI apps, plus cancel solo Left-Cmd tap.
    local ET = hs.eventtap.event.types
    local EP = hs.eventtap.event.properties
    local ScrollDeltaAxis1    = EP.scrollWheelEventDeltaAxis1
    local ScrollPointAxis1    = EP.scrollWheelEventPointDeltaAxis1
    local ScrollIsContinuous  = EP.scrollWheelEventIsContinuous
    local EventSourceUserData = EP.eventSourceUserData
    local lastZoomTime = 0
    local continuousZoomAcc = 0

    runtime.mouseTap = hs.eventtap.new({
        ET.leftMouseDown,
        ET.leftMouseUp,
        ET.leftMouseDragged,
        ET.rightMouseDown,
        ET.scrollWheel,
    }, function(ev)
        if runtime.leftCmdTap then
            runtime.leftCmdTap:onOtherInput()
        end

        local et = ev:getType()
        if et == ET.leftMouseDown then
            local flags = ev:getFlags()
            if flags.ctrl and not flags.cmd and not flags.alt and not flags.shift and not flags.fn then
                local app = appUnderPoint(ev:location())
                local bid = app and app:bundleID() or nil
                local routed = Routing.routeMouseClick(flags, bid)
                if routed then
                    runtime.rewritingCtrlClick = true
                    ev:setFlags(modsListToFlags(routed.mods))
                    ev:setProperty(EventSourceUserData, Routing.CTRL_CLICK_REWRITE_TAG)
                    return false
                end
            end
        elseif et == ET.leftMouseDragged and runtime.rewritingCtrlClick then
            ev:setFlags({ cmd = true })
            ev:setProperty(EventSourceUserData, Routing.CTRL_CLICK_REWRITE_TAG)
            return false
        elseif et == ET.leftMouseUp and runtime.rewritingCtrlClick then
            runtime.rewritingCtrlClick = false
            ev:setFlags({ cmd = true })
            ev:setProperty(EventSourceUserData, Routing.CTRL_CLICK_REWRITE_TAG)
            return false
        elseif et == ET.scrollWheel then
            local flags = ev:getFlags()
            if flags.ctrl and not flags.cmd and not flags.alt and not flags.shift and not flags.fn then
                local app = hs.application.frontmostApplication()
                local bid = app and app:bundleID() or nil
                if bid ~= nil and Routing.TERMINAL_BUNDLE_IDS[bid] == true then
                    return false
                end
                local now = hs.timer.secondsSinceEpoch()
                local isCont = ev:getProperty(ScrollIsContinuous) or 0
                local zoomDelta = 0
                if isCont ~= 0 then
                    local pd = ev:getProperty(ScrollPointAxis1) or 0
                    if pd ~= 0 and (now - lastZoomTime >= 0.12) then
                        continuousZoomAcc = continuousZoomAcc + pd
                        if math.abs(continuousZoomAcc) >= 30 then
                            zoomDelta = continuousZoomAcc
                            continuousZoomAcc = 0
                        end
                    end
                else
                    local d1 = ev:getProperty(ScrollDeltaAxis1) or 0
                    if d1 ~= 0 and (now - lastZoomTime >= 0.06) then
                        zoomDelta = d1
                    end
                end
                if zoomDelta ~= 0 and app then
                    local routed = Routing.routeCtrlScroll(flags, zoomDelta, bid)
                    if routed then
                        lastZoomTime = now
                        postKeyToApp(app, routed.mods, routed.key)
                    end
                end
                return true
            end
        end

        return false
    end):start()

    -- 3. FlagsChanged eventtap: solo Left Command tap (keycode 55) -> toggle Mission Control
    runtime.flagsTap = hs.eventtap.new({ ET.flagsChanged }, function(ev)
        if not runtime.leftCmdTap then
            return false
        end
        local kc = ev:getKeyCode()
        if kc == 54 then
            runtime.leftCmdTap:onOtherInput()
            return false
        end
        if kc == 55 or ev:getFlags().ctrl or ev:getFlags().alt or ev:getFlags().shift or ev:getFlags().fn then
            if runtime.leftCmdTap:onFlagsChanged(ev:getFlags(), hs.timer.secondsSinceEpoch()) then
                toggleMissionControlExpanded()
            end
        end
        return false
    end):start()

    -- 4. Global Carbon hotkeys (including workspaces 1..N and hardware PrintScreen / F13)
    local actions = {
        launch_browser   = launchBrowser,
        launch_terminal  = launchTerminal,
        launch_finder    = launchFinder,
        window_switcher  = showWindowSwitcher,
        close_window     = closeFocusedWindow,
        quit_app         = quitFrontmostApp,
        lock_screen      = function() hs.caffeinate.lockScreen() end,
        activity_monitor = launchActivityMonitor,
        reload_config    = function() hs.reload() end,
    }
    for i = 1, Routing.WORKSPACE_COUNT do
        actions["space_" .. tostring(i)] = function() M.switchToSpaceDirect(i) end
    end

    for name, binding in pairs(Routing.GLOBAL_HOTKEYS) do
        local fn = actions[name]
        if fn and type(binding) == "table" then
            local wrapped = function()
                if runtime.leftCmdTap then
                    runtime.leftCmdTap:onOtherInput()
                end
                fn()
            end
            table.insert(runtime.hotkeys, hs.hotkey.bind(binding[1], binding[2], wrapped))
        end
    end

    if hs.keycodes.map["f13"] then
        table.insert(runtime.hotkeys, hs.hotkey.bind({}, "f13", launchScreenshot))
    end

    runtime.started = true
    return M
end

function M.ensureEventTapsAlive()
    if runtime.mouseTap and not runtime.mouseTap:isEnabled() then
        runtime.mouseTap:start()
    end
    if runtime.flagsTap and not runtime.flagsTap:isEnabled() then
        runtime.flagsTap:start()
    end
    if runtime.started then
        syncModalForApp(hs.application.frontmostApplication())
    end
end

function M.status()
    return {
        started = runtime.started,
        activeModal = runtime.activeModal,
        guiModalActive = runtime.activeModal == "gui",
        termModalActive = runtime.activeModal == "terminal",
        appWatcherActive = runtime.appWatcher ~= nil,
        mouseTapEnabled = runtime.mouseTap ~= nil and runtime.mouseTap:isEnabled() or false,
        flagsTapEnabled = runtime.flagsTap ~= nil and runtime.flagsTap:isEnabled() or false,
        globalHotkeyCount = #runtime.hotkeys,
        secureInputEnabled = hs.eventtap.isSecureInputEnabled(),
    }
end

return M
