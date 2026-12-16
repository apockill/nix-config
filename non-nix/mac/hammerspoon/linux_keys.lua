-- linux_keys.lua
-- Pure-Hammerspoon Linux-style keybinding, window-management, and mouse-routing
-- architecture for macOS (Architecture A: single-tool Hammerspoon config, zero
-- Karabiner dependency).
--
-- Design boundary:
--   * Cmd  = OS / Window Manager / App Launcher layer (PaperWM + global hotkeys)
--   * Ctrl = In-app Linux shortcuts delivered via app-scoped Carbon hotkey modals
--            (immune to macOS Secure Input leaks!) posting PID-direct synthetic
--            events to the frontmost app so they never collide with global Cmd
--            hotkeys; terminals stay 100% untouched except Ctrl+Shift+C/V -> Cmd+C/V.
--   * Bare Cmd+C and Cmd+V are intentionally left UNBOUND globally as a native
--     macOS / Secure Input fallback.
--
-- Pure functions & tables (M.TERMINAL_BUNDLE_IDS, M.PAPERWM_SETTINGS,
-- M.PAPERWM_HOTKEYS, M.GLOBAL_HOTKEYS, M.buildPaperWMHotkeys, M.routeKeyEvent,
-- M.routeMouseClick, M.newLeftCmdTapTracker) have ZERO top-level `hs.*` calls so
-- contract tests can load and verify this module offline without side effects.

local M = {}

M.TERMINAL_BUNDLE_IDS = {
    ["com.apple.Terminal"] = true,
    ["com.googlecode.iterm2"] = true,
    ["com.mitchellh.ghostty"] = true,
    ["net.kovidgoyal.kitty"] = true,
    ["org.alacritty"] = true,
    ["com.github.wez.wezterm"] = true,
    ["dev.warp.Warp-Stable"] = true,
    ["co.zeit.hyper"] = true,
}

M.PAPERWM_SETTINGS = {
    drag_window = { "cmd" },
    scroll_window = { "cmd" },
    scroll_gain = 40.0,
    lift_window = { "alt", "cmd", "shift" },
    window_ratios = { 0.33, 0.49, 0.66 },
    swipe_fingers = 3,
    swipe_gain = 1.0,
    window_gap = 8,
    animation_duration = 0.2,
}

M.PAPERWM_HOTKEYS = {
    focus_left          = { { "cmd" }, "left" },
    focus_right         = { { "cmd" }, "right" },
    focus_up            = { { "cmd" }, "up" },
    focus_down          = { { "cmd" }, "down" },
    swap_left           = { { "cmd", "shift" }, "left" },
    swap_right          = { { "cmd", "shift" }, "right" },
    swap_up             = { { "cmd", "shift" }, "up" },
    swap_down           = { { "cmd", "shift" }, "down" },
    cycle_width         = { { "cmd" }, "r" },
    reverse_cycle_width = { { "cmd", "shift" }, "r" },
    full_width          = { { "cmd" }, "f" },
    slurp_in            = { { "cmd" }, "i" },
    barf_out            = { { "cmd" }, "o" },
    increase_width      = { { "cmd" }, "=" },
    decrease_width      = { { "cmd" }, "-" },
    toggle_floating     = { { "cmd", "shift" }, "escape" },
    -- Keep bare Cmd+c and Cmd+v unbound globally for Secure Input fallback.
    center_window       = { { "alt", "cmd" }, "c" },
    -- Un-collide PaperWM's upstream duplicate (refresh_windows vs cycle_height on alt+cmd+shift+r).
    refresh_windows     = { { "alt", "cmd", "shift" }, "t" },
    move_window_1       = { { "alt", "cmd" }, "1" },
    move_window_2       = { { "alt", "cmd" }, "2" },
    move_window_3       = { { "alt", "cmd" }, "3" },
    move_window_4       = { { "alt", "cmd" }, "4" },
    move_window_5       = { { "alt", "cmd" }, "5" },
    -- Disabled in PaperWM so native Space switching (M.GLOBAL_HOTKEYS.space_1..5) owns Cmd+1..5.
    switch_space_1      = false,
    switch_space_2      = false,
    switch_space_3      = false,
    switch_space_4      = false,
    switch_space_5      = false,
}

M.GLOBAL_HOTKEYS = {
    space_1          = { { "cmd" }, "1" },
    space_2          = { { "cmd" }, "2" },
    space_3          = { { "cmd" }, "3" },
    space_4          = { { "cmd" }, "4" },
    space_5          = { { "cmd" }, "5" },
    launch_browser   = { { "cmd" }, "w" },
    launch_terminal  = { { "cmd" }, "t" },
    launch_finder    = { { "cmd" }, "e" },
    window_switcher  = { { "cmd" }, "s" },
    close_window     = { { "cmd" }, "q" },
    quit_app         = { { "alt", "cmd" }, "q" },
    lock_screen      = { { "cmd" }, "l" },
    activity_monitor = { { "ctrl", "shift" }, "escape" },
    reload_config    = { { "ctrl", "alt", "cmd" }, "h" },
}

-- Full Linux GUI printable/editing key sets (Ctrl -> PID-direct Cmd, Ctrl+Shift -> PID-direct Cmd+Shift).
-- Explicitly EXCLUDED:
--   * "tab"    (Chrome natively uses Ctrl+Tab / Ctrl+Shift+Tab to cycle tabs; must NOT become Cmd+Tab!)
--   * "space"  (IDE autocomplete / input source)
--   * "escape" (Ctrl+Shift+Escape is global Activity Monitor hotkey)
--   * "y" in GUI_CTRL_KEY_LIST (handled specially as Linux Redo: Ctrl+y -> Cmd+Shift+z)
local GUI_CTRL_KEY_LIST = {
    "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m",
    "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "z",
    "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
    "-", "=", "[", "]", "\\", ";", "'", ",", ".", "/", "`",
    "return",
}

local GUI_CTRL_SHIFT_KEY_LIST = {
    "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m",
    "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z",
    "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
    "-", "=", "[", "]", "\\", ";", "'", ",", ".", "/", "`",
    "return",
}

local GUI_CTRL_KEYS = {}
for _, k in ipairs(GUI_CTRL_KEY_LIST) do
    GUI_CTRL_KEYS[k] = true
end

local GUI_CTRL_SHIFT_KEYS = {}
for _, k in ipairs(GUI_CTRL_SHIFT_KEY_LIST) do
    GUI_CTRL_SHIFT_KEYS[k] = true
end

local REPEATABLE_KEYS = {
    z = true,
    y = true,
    left = true,
    right = true,
    delete = true,
    forwarddelete = true,
    ["-"] = true,
    ["="] = true,
}

local function copyBinding(binding)
    if type(binding) ~= "table" then
        return binding
    end
    local mods = {}
    if type(binding[1]) == "table" then
        for i, m in ipairs(binding[1]) do
            mods[i] = m
        end
    end
    return { mods, binding[2] }
end

--- Build a fresh PaperWM hotkey table by layering M.PAPERWM_HOTKEYS over
--- defaultHotkeys without mutating defaultHotkeys, dropping entries set to false.
function M.buildPaperWMHotkeys(defaultHotkeys)
    local out = {}
    if type(defaultHotkeys) == "table" then
        for action, binding in pairs(defaultHotkeys) do
            out[action] = copyBinding(binding)
        end
    end
    for action, override in pairs(M.PAPERWM_HOTKEYS) do
        if override == false then
            out[action] = nil
        else
            out[action] = copyBinding(override)
        end
    end
    return out
end

--- Pure key routing function.
--- @param keyName string Lowercase Hammerspoon key name (e.g. "c", "1", "home", "left", "delete", "forwarddelete")
--- @param flags table Modifier table ({ ctrl, shift, alt, cmd, fn } booleans)
--- @param bundleID string|nil Frontmost application bundle identifier
--- @return table|nil `{ mods = { ... }, key = "..." }` for PID-direct synthetic post, or nil to pass through untouched
function M.routeKeyEvent(keyName, flags, bundleID)
    if type(keyName) ~= "string" then
        return nil
    end
    local key = keyName:lower()
    flags = flags or {}

    local ctrl  = not not flags.ctrl
    local shift = not not flags.shift
    local alt   = not not flags.alt
    local cmd   = not not flags.cmd
    local fn    = not not flags.fn

    -- Never intercept Cmd or Option chords (WM / macOS layer).
    if cmd or alt then
        return nil
    end

    local isTerminal = (bundleID ~= nil) and (M.TERMINAL_BUNDLE_IDS[bundleID] == true)

    if isTerminal then
        -- Preserve real Unix Ctrl in terminals; only map Linux Ctrl+Shift+C/V -> Cmd+C/V.
        if ctrl and shift and not fn and (key == "c" or key == "v") then
            return { mods = { "cmd" }, key = key }
        end
        return nil
    end

    -- Non-terminal GUI apps:
    -- 1. Home / End -> start/end of line (macOS sets fn=true on navigation keys, so ignore fn here).
    if (key == "home" or key == "end") and not ctrl then
        local targetKey = (key == "home") and "left" or "right"
        if shift then
            return { mods = { "cmd", "shift" }, key = targetKey }
        end
        return { mods = { "cmd" }, key = targetKey }
    end

    -- 2. Ctrl + Shift combos
    if ctrl and shift then
        if key == "left" or key == "right" then
            return { mods = { "alt", "shift" }, key = key }
        end
        if not fn and GUI_CTRL_SHIFT_KEYS[key] then
            return { mods = { "cmd", "shift" }, key = key }
        end
        return nil
    end

    -- 3. Plain Ctrl combos
    if ctrl and not shift then
        if key == "left" or key == "right" then
            return { mods = { "alt" }, key = key }
        end
        if key == "delete" and not fn then
            return { mods = { "alt" }, key = "delete" }
        end
        if key == "forwarddelete" then
            return { mods = { "alt" }, key = "forwarddelete" }
        end
        if not fn and key == "y" then
            return { mods = { "cmd", "shift" }, key = "z" }
        end
        if not fn and GUI_CTRL_KEYS[key] then
            return { mods = { "cmd" }, key = key }
        end
        return nil
    end

    return nil
end

-- Tag stamped onto eventSourceUserData when Ctrl+left-click is rewritten in
-- place to Cmd+left-click so PaperWM's Cmd+drag watcher ignores it.
M.CTRL_CLICK_REWRITE_TAG = 0x4C4B43

-- Windows matching any rule here restrict bare middle-drag (slide) and
-- right-drag (lift) to the top titlebar strip (~44px) so in-app 3D orbiting,
-- canvas panning, and native middle/right-drag work untouched. All other
-- windows allow bare middle/right-drag anywhere on the window.
--
-- Each rule matches when every specified field matches:
--   bundleID      (optional): exact macOS bundle identifier match
--   titleContains (optional): case-insensitive plain substring match on window title
M.TITLEBAR_ONLY_DRAG_RULES = {
    { bundleID = "com.google.Chrome", titleContains = "webviz" },
}

--- Pure matcher for M.TITLEBAR_ONLY_DRAG_RULES.
--- Returns true if the window should restrict bare middle/right-drag to the
--- top titlebar strip instead of anywhere on the window.
function M.isTitlebarOnlyDragWindow(bundleID, title, rules)
    rules = rules or M.TITLEBAR_ONLY_DRAG_RULES
    if type(rules) ~= "table" then
        return false
    end
    local lowerTitle = (type(title) == "string") and title:lower() or ""
    for _, rule in ipairs(rules) do
        if type(rule) == "table" and (rule.bundleID ~= nil or rule.titleContains ~= nil) then
            local bundleOk = (rule.bundleID == nil) or (bundleID == rule.bundleID)
            local titleOk = (rule.titleContains == nil)
                or (type(rule.titleContains) == "string"
                    and rule.titleContains ~= ""
                    and lowerTitle:find(rule.titleContains:lower(), 1, true) ~= nil)
            if bundleOk and titleOk then
                return true
            end
        end
    end
    return false
end

--- Pure mouse-click routing function.
--- Maps pure Ctrl + left-click -> Cmd + left-click in non-terminal GUI apps
--- (e.g. open link in new tab in browsers) while leaving terminals and multi-mod
--- clicks untouched.
function M.routeMouseClick(flags, bundleID)
    flags = flags or {}
    if bundleID ~= nil and M.TERMINAL_BUNDLE_IDS[bundleID] == true then
        return nil
    end
    if flags.ctrl and not flags.cmd and not flags.alt and not flags.shift and not flags.fn then
        return { mods = { "cmd" }, button = "left" }
    end
    return nil
end

--- Pure Ctrl+scroll routing function.
--- Maps pure Ctrl + vertical scroll wheel -> PID-direct Cmd+= (zoom in) /
--- Cmd+- (zoom out) in non-terminal GUI apps (matching Linux Chrome/app zoom),
--- while leaving terminals, zero deltas, and multi-modifier scrolls untouched.
function M.routeCtrlScroll(flags, delta, bundleID)
    flags = flags or {}
    if bundleID ~= nil and M.TERMINAL_BUNDLE_IDS[bundleID] == true then
        return nil
    end
    if type(delta) ~= "number" or delta == 0 then
        return nil
    end
    if flags.ctrl and not flags.cmd and not flags.alt and not flags.shift and not flags.fn then
        return { mods = { "cmd" }, key = (delta > 0) and "=" or "-" }
    end
    return nil
end

--- Pure Mission Control window-thumbnail title matcher.
--- macOS Mission Control strips Chromium browser/profile suffixes (e.g.
--- " - Google Chrome - Profile") from thumbnail AXTitles before middle-
--- ellipsizing long titles, whereas hs.window:title() includes them.
--- Matches exact titles, Chromium-stripped titles, and "prefix…suffix" ellipsized
--- titles without modifying upstream PaperWM.spoon.
function M.missionControlTitleMatches(candidate, title)
    if type(candidate) ~= "string" or candidate == "" or type(title) ~= "string" or title == "" then
        return false
    end

    local function matchesOne(cand, target)
        if cand == target then
            return true
        end
        local prefix, suffix = cand:match("^(.-)…(.*)$")
        if not prefix or #prefix < 8 then
            return false
        end
        return target:sub(1, #prefix) == prefix
            and (suffix == "" or target:sub(#target - #suffix + 1) == suffix)
    end

    if matchesOne(candidate, title) then
        return true
    end

    -- Strip Chromium/browser app + profile suffixes (e.g. " - Google Chrome - Profile")
    local browserPatterns = {
        "%s+%-%s+Google Chrome.*$",
        "%s+%-%s+Chromium.*$",
        "%s+%-%s+Brave.*$",
        "%s+%-%s+Microsoft Edge.*$",
    }
    for _, pat in ipairs(browserPatterns) do
        local stripped, n = title:gsub(pat, "")
        if n > 0 and stripped ~= "" then
            if matchesOne(candidate, stripped) then
                return true
            end
            -- Also strip transient Chrome tab-status suffixes if Mission Control omits them
            local clean = stripped
                :gsub("%s+%-%s+High memory usage%s+%-%s+[^%-]+$", "")
                :gsub("%s+%-%s+Audio playing$", "")
                :gsub("%s+%-%s+Audio muted$", "")
            if clean ~= stripped and clean ~= "" and matchesOne(candidate, clean) then
                return true
            end
        end
    end

    return false
end

--- Pure titlebar grab-point calculator for zero-Mission-Control Space moves.
--- Returns an ordered list of safe, on-screen { x, y } candidate points on a
--- window's titlebar (avoiding traffic-light buttons, Chrome tabs, and the 4px
--- top resize border).
function M.computeTitlebarGrabPoints(winFrame, screenFrame, closeFrame, zoomFrame)
    if type(winFrame) ~= "table" or type(screenFrame) ~= "table" then
        return {}
    end
    local minX = math.max(winFrame.x + 10, screenFrame.x + 12)
    local maxX = math.min(winFrame.x + winFrame.w - 10, screenFrame.x + screenFrame.w - 12)
    if minX > maxX then
        return {}
    end

    local function clampX(x)
        return math.floor(math.max(minX, math.min(maxX, x)) + 0.5)
    end

    local candidates = {}
    local function add(x, y)
        if x >= minX and x <= maxX and y >= screenFrame.y and y < screenFrame.y + screenFrame.h then
            table.insert(candidates, { x = math.floor(x + 0.5), y = math.floor(y + 0.5) })
        end
    end

    local hasTallTopStrip = closeFrame and (closeFrame.y - winFrame.y) >= 10

    if hasTallTopStrip and closeFrame and zoomFrame then
        -- Tab-in-titlebar apps (Chrome, Electron/Antigravity, Cider):
        -- 11-12px solid titlebar strip directly above the traffic lights has
        -- zero tabs, zero buttons, and is below the 4px top resize edge.
        local lightsCenterX = closeFrame.x + ((zoomFrame.x + zoomFrame.w) - closeFrame.x) / 2
        local aboveLightsY = winFrame.y + math.max(5, math.min(7, math.floor((closeFrame.y - winFrame.y) / 2)))
        add(lightsCenterX, aboveLightsY)
    end

    if zoomFrame then
        -- Native macOS apps (Terminal, Finder, Notes, System Settings):
        -- directly right of the green zoom button, vertically centered in titlebar.
        add(zoomFrame.x + zoomFrame.w + 18, zoomFrame.y + zoomFrame.h / 2)
    end

    -- Fallback: top 6px drag strip centered in the visible portion of the window
    add(clampX((minX + maxX) / 2), winFrame.y + 6)
    add(clampX(winFrame.x + 40), winFrame.y + 6)

    return candidates
end

--- Pure state machine detecting a solo Left-Command tap within timeoutSec
--- (default 0.25s) with no other modifier, key, or mouse input during the press.
function M.newLeftCmdTapTracker(timeoutSec)
    local limit = timeoutSec or 0.25
    local pending = false
    local downTime = nil
    local cancelled = false

    local tracker = {}

    function tracker:onOtherInput()
        if pending then
            cancelled = true
            pending = false
        end
    end

    function tracker:onFlagsChanged(flags, now)
        flags = flags or {}
        local cmd = flags.cmd == true
        local anyOther = (flags.ctrl == true)
            or (flags.alt == true)
            or (flags.shift == true)
            or (flags.fn == true)

        if cmd then
            if anyOther then
                cancelled = true
                pending = false
                return false
            end
            if not pending and not cancelled then
                pending = true
                downTime = now
            end
            return false
        end

        -- Cmd released
        local shouldFire = false
        if pending and not cancelled and not anyOther and downTime ~= nil then
            local elapsed = now - downTime
            if elapsed >= 0 and elapsed <= limit then
                shouldFire = true
            end
        end
        pending = false
        downTime = nil
        cancelled = false
        return shouldFire
    end

    return tracker
end

-- ---------------------------------------------------------------------------
-- Runtime Hammerspoon bindings (only executed when M.start() is called)
-- ---------------------------------------------------------------------------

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
    swallowedCtrlClick = false,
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

local function switchToSpaceDirect(index)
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

local mcExpandTimer = nil

local function toggleMissionControlExpanded()
    if mcExpandTimer then
        mcExpandTimer:stop()
        mcExpandTimer = nil
    end

    local isOpen = getMissionControlState()
    if isOpen then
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
    -- (0ms blind wait) so macOS begins expanding live desktop thumbnails as
    -- soon as Mission Control starts rendering.
    hs.spaces.openMissionControl()
    hs.eventtap.event.newMouseEvent(hs.eventtap.event.types.mouseMoved, topPt):rawFlags(0):post()

    local deadline = hs.timer.secondsSinceEpoch() + 0.55
    mcExpandTimer = hs.timer.doEvery(0.02, function()
        -- If the user already moved the mouse themselves, stop immediately
        local curPos = hs.mouse.absolutePosition()
        if math.abs(curPos.x - topPt.x) > 40 or math.abs(curPos.y - topPt.y) > 40 then
            if mcExpandTimer then mcExpandTimer:stop(); mcExpandTimer = nil end
            return
        end

        local openNow, barH = getMissionControlState()
        if openNow and barH > 40 then
            if mcExpandTimer then mcExpandTimer:stop(); mcExpandTimer = nil end
            hs.mouse.absolutePosition(origPos)
            return
        end

        -- Once Mission Control appears with collapsed bar, send a 1px hover nudge
        if openNow and not nudged then
            nudged = true
            hs.eventtap.event.newMouseEvent(hs.eventtap.event.types.mouseMoved, topNudge):rawFlags(0):post()
        end

        if hs.timer.secondsSinceEpoch() >= deadline then
            if mcExpandTimer then mcExpandTimer:stop(); mcExpandTimer = nil end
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
    if not win then return end
    if win:title() == "DesktopLiveWallpaper" then return end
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
-- M.routeKeyEvent so app-focus race windows can never misroute a keypress.
local function bindModalRoute(modal, mods, key, allowRepeat)
    local flags = modsListToFlags(mods)
    local fn = function()
        if runtime.leftCmdTap then
            runtime.leftCmdTap:onOtherInput()
        end
        local app = hs.application.frontmostApplication()
        if not app then return end
        local routed = M.routeKeyEvent(key, flags, app:bundleID())
        if routed then
            postKeyToApp(app, routed.mods, routed.key)
        else
            postKeyToApp(app, mods, key)
        end
    end
    modal:bind(mods, key, fn, nil, allowRepeat and fn or nil)
end

local function buildModals()
    -- Carbon hs.hotkey.modal uses RegisterEventHotKey, which stays 100% functional
    -- even when macOS Secure Input is enabled or leaked by loginwindow.
    local guiModal = hs.hotkey.modal.new()

    -- Plain Ctrl + GUI editing/browser/tab keys
    for _, k in ipairs(GUI_CTRL_KEY_LIST) do
        bindModalRoute(guiModal, { "ctrl" }, k, REPEATABLE_KEYS[k] == true)
    end
    -- Linux Redo (Ctrl+Y -> Cmd+Shift+Z)
    bindModalRoute(guiModal, { "ctrl" }, "y", true)
    -- Word jump & word delete
    bindModalRoute(guiModal, { "ctrl" }, "left", true)
    bindModalRoute(guiModal, { "ctrl" }, "right", true)
    bindModalRoute(guiModal, { "ctrl" }, "delete", true)
    bindModalRoute(guiModal, { "ctrl" }, "forwarddelete", true)

    -- Ctrl + Shift GUI shortcuts & word selection
    for _, k in ipairs(GUI_CTRL_SHIFT_KEY_LIST) do
        bindModalRoute(guiModal, { "ctrl", "shift" }, k, REPEATABLE_KEYS[k] == true)
    end
    bindModalRoute(guiModal, { "ctrl", "shift" }, "left", true)
    bindModalRoute(guiModal, { "ctrl", "shift" }, "right", true)

    -- Home / End and Shift + Home / End -> line start / line end
    bindModalRoute(guiModal, {}, "home", false)
    bindModalRoute(guiModal, {}, "end", false)
    bindModalRoute(guiModal, { "shift" }, "home", false)
    bindModalRoute(guiModal, { "shift" }, "end", false)

    -- Terminal modal: leave plain Ctrl 100% unbound/native; bind only Ctrl+Shift+C/V
    local termModal = hs.hotkey.modal.new()
    bindModalRoute(termModal, { "ctrl", "shift" }, "c", false)
    bindModalRoute(termModal, { "ctrl", "shift" }, "v", false)

    return guiModal, termModal
end

local function syncModalForApp(app)
    local bid = app and app:bundleID() or nil
    local want = (bid ~= nil and M.TERMINAL_BUNDLE_IDS[bid] == true) and "terminal" or "gui"
    if want == runtime.activeModal then
        return
    end
    -- Always exit previous modal before entering the next to avoid any overlap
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
    if mcExpandTimer then
        mcExpandTimer:stop()
        mcExpandTimer = nil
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
    runtime.swallowedCtrlClick = false
    runtime.started = false
    return M
end

function M.start()
    if runtime.started then
        M.stop()
    end

    runtime.leftCmdTap = M.newLeftCmdTapTracker(0.25)

    -- 1. App-scoped Carbon hotkey modals (immune to macOS Secure Input leaks)
    runtime.guiModal, runtime.termModal = buildModals()
    runtime.appWatcher = hs.application.watcher.new(function(_appName, eventType, app)
        if eventType == hs.application.watcher.activated then
            syncModalForApp(app)
        end
    end):start()
    syncModalForApp(hs.application.frontmostApplication())

    -- 2. Mouse eventtap: pure Ctrl+left-click -> in-place Cmd+left-click
    --    (mutating the live CGEvent so WindowServer preserves hit-testing,
    --    windowNumber, and AppKit/Chromium bookmark & link handling, while
    --    stamping CTRL_CLICK_REWRITE_TAG so PaperWM's Cmd+drag ignores it),
    --    pure Ctrl+scroll -> PID-direct Cmd+= / Cmd+- zoom in GUI apps,
    --    plus cancel solo Left-Cmd tap on any mouse/scroll input.
    --    Fast-path: only queries app/window when flags.ctrl is actually held,
    --    adding ~0.001ms overhead on normal clicks, scrolling, and Cmd+drag!
    local ScrollDeltaAxis1    = hs.eventtap.event.properties.scrollWheelEventDeltaAxis1
    local ScrollPointAxis1    = hs.eventtap.event.properties.scrollWheelEventPointDeltaAxis1
    local ScrollIsContinuous  = hs.eventtap.event.properties.scrollWheelEventIsContinuous
    local EventSourceUserData = hs.eventtap.event.properties.eventSourceUserData
    local lastZoomTime = 0
    local continuousZoomAcc = 0

    runtime.mouseTap = hs.eventtap.new({
        hs.eventtap.event.types.leftMouseDown,
        hs.eventtap.event.types.leftMouseUp,
        hs.eventtap.event.types.leftMouseDragged,
        hs.eventtap.event.types.rightMouseDown,
        hs.eventtap.event.types.scrollWheel,
    }, function(ev)
        if runtime.leftCmdTap then
            runtime.leftCmdTap:onOtherInput()
        end

        local et = ev:getType()
        if et == hs.eventtap.event.types.leftMouseDown then
            local flags = ev:getFlags()
            if flags.ctrl and not flags.cmd and not flags.alt and not flags.shift and not flags.fn then
                local pt = ev:location()
                local app = appUnderPoint(pt)
                local bid = app and app:bundleID() or nil
                local routed = M.routeMouseClick(flags, bid)
                if routed then
                    runtime.swallowedCtrlClick = true
                    ev:setFlags(modsListToFlags(routed.mods))
                    ev:setProperty(EventSourceUserData, M.CTRL_CLICK_REWRITE_TAG)
                    return false
                end
            end
        elseif et == hs.eventtap.event.types.leftMouseDragged and runtime.swallowedCtrlClick then
            ev:setFlags({ cmd = true })
            ev:setProperty(EventSourceUserData, M.CTRL_CLICK_REWRITE_TAG)
            return false
        elseif et == hs.eventtap.event.types.leftMouseUp and runtime.swallowedCtrlClick then
            runtime.swallowedCtrlClick = false
            ev:setFlags({ cmd = true })
            ev:setProperty(EventSourceUserData, M.CTRL_CLICK_REWRITE_TAG)
            return false
        elseif et == hs.eventtap.event.types.scrollWheel then
            local flags = ev:getFlags()
            if flags.ctrl and not flags.cmd and not flags.alt and not flags.shift and not flags.fn then
                local app = hs.application.frontmostApplication()
                local bid = app and app:bundleID() or nil
                if bid ~= nil and M.TERMINAL_BUNDLE_IDS[bid] == true then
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
                    local routed = M.routeCtrlScroll(flags, zoomDelta, bid)
                    if routed then
                        lastZoomTime = now
                        postKeyToApp(app, routed.mods, routed.key)
                    end
                end
                -- Swallow pure Ctrl+scroll in GUI apps so the page doesn't scroll while zooming
                return true
            end
        end

        return false
    end):start()

    -- 3. FlagsChanged eventtap: solo Left Command tap (keycode 55, <= 250ms) -> toggle Mission Control
    runtime.flagsTap = hs.eventtap.new({ hs.eventtap.event.types.flagsChanged }, function(ev)
        if not runtime.leftCmdTap then
            return false
        end
        local kc = ev:getKeyCode()
        if kc == 54 then
            runtime.leftCmdTap:onOtherInput()
            return false
        end
        if kc == 55 or ev:getFlags().ctrl or ev:getFlags().alt or ev:getFlags().shift or ev:getFlags().fn then
            local shouldToggle = runtime.leftCmdTap:onFlagsChanged(ev:getFlags(), hs.timer.secondsSinceEpoch())
            if shouldToggle then
                toggleMissionControlExpanded()
            end
        end
        return false
    end):start()

    -- 4. Register M.GLOBAL_HOTKEYS (plus hardware PrintScreen / F13) cleanly via Carbon hotkeys
    local actions = {
        space_1          = function() switchToSpaceDirect(1) end,
        space_2          = function() switchToSpaceDirect(2) end,
        space_3          = function() switchToSpaceDirect(3) end,
        space_4          = function() switchToSpaceDirect(4) end,
        space_5          = function() switchToSpaceDirect(5) end,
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

    for name, binding in pairs(M.GLOBAL_HOTKEYS) do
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

    -- Optional hardware PrintScreen (F13 / keycode 105) -> interactive clipboard screenshot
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
