-- Enable `hs` CLI IPC (lets terminal/scripts reload or query Hammerspoon)
require("hs.ipc")

-- Declarative Hammerspoon app preferences
hs.autoLaunch(true)
hs.dockIcon(true)
hs.automaticallyCheckForUpdates(false)

-- Reload Hammerspoon config (Ctrl+Option+Cmd+H)
hs.hotkey.bind({ "ctrl", "alt", "cmd" }, "h", function()
    hs.reload()
end)

PaperWM = hs.loadSpoon("PaperWM")

-- Temporarily disable AXEnhancedUserInterface while moving/resizing windows so
-- Chromium/Electron apps resize smoothly without Accessibility lag.
local origMoveWindow = PaperWM.windows.moveWindow
PaperWM.windows.moveWindow = function(window, frame)
    local axApp = nil
    local wasEnhanced = false
    if window then
        local app = window:application()
        if app then
            axApp = hs.axuielement.applicationElement(app)
            if axApp then
                local ok, val = pcall(function()
                    return axApp:attributeValue("AXEnhancedUserInterface")
                end)
                if ok and val then
                    wasEnhanced = true
                    pcall(function()
                        axApp:setAttributeValue("AXEnhancedUserInterface", false)
                    end)
                end
            end
        end
    end

    local ok, res = pcall(origMoveWindow, window, frame)

    if wasEnhanced and axApp then
        pcall(function()
            axApp:setAttributeValue("AXEnhancedUserInterface", true)
        end)
    end

    if not ok then
        error(res)
    end
    return res
end

PaperWM.window_ratios = { 0.33, 0.49, 0.66 }
PaperWM.swipe_fingers = 3
PaperWM.swipe_gain = 1.0
PaperWM.window_gap = 8

-- Mouse controls (for external mouse / docked use without trackpad):
--   Option+Cmd + drag anywhere on a window -> smoothly slide the whole strip
--   Option+Cmd + scroll wheel              -> scroll the strip left/right
--   Option+Cmd+Shift + drag a window       -> lift out and drop in a new tiled slot
PaperWM.drag_window = { "alt", "cmd" }
PaperWM.scroll_window = { "alt", "cmd" }
PaperWM.scroll_gain = 40.0
PaperWM.lift_window = { "alt", "cmd", "shift" }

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
local hotkeys = {}
for action, binding in pairs(PaperWM.default_hotkeys) do
    hotkeys[action] = binding
end
hotkeys.increase_width = { { "alt", "cmd" }, "=" }
hotkeys.decrease_width = { { "alt", "cmd" }, "-" }
-- Linux-matching workspace shortcuts:
--   Cmd+1..4        -> native direct Space switch (relayed to symbolichotkeys 118..121)
--   Option+Cmd+1..4 -> move focused window to Space 1..4
for i = 1, 4 do
    local key = tostring(i)
    hotkeys["switch_space_" .. key] = nil
    hotkeys["move_window_" .. key] = { { "alt", "cmd" }, key }
end
PaperWM:bindHotkeys(hotkeys)
PaperWM:start()

-- Direct native Space switching via macOS symbolichotkeys IDs 118..121 (Ctrl+Option+1..4)
-- avoids PaperWM's Mission Control overview flash while keeping Cmd+1..4 isolated from
-- CtrlTabWatcher's per-PID synthetic Cmd+1..9 tab-switching events.
SpaceSwitchHotkeys = {}
for i = 1, 4 do
    local key = tostring(i)
    SpaceSwitchHotkeys[i] = hs.hotkey.bind({ "cmd" }, key, function()
        local down = hs.eventtap.event.newKeyEvent({ "ctrl", "alt" }, key, true)
        down:setFlags({ ctrl = true, alt = true })
        down:post()
        local up = hs.eventtap.event.newKeyEvent({ "ctrl", "alt" }, key, false)
        up:setFlags({ ctrl = true, alt = true })
        up:post()
    end)
end

-- Linux-style Ctrl+1..9 tab switching in non-terminal GUI apps (e.g. Chrome),
-- posted directly to the frontmost app PID so it bypasses global Cmd+1..4 Space hotkeys
-- while passing raw Ctrl+1..9 untouched to terminals.
local TERMINAL_BUNDLE_IDS = {
    ["com.apple.Terminal"] = true,
    ["com.googlecode.iterm2"] = true,
    ["com.mitchellh.ghostty"] = true,
    ["net.kovidgoyal.kitty"] = true,
    ["org.alacritty"] = true,
    ["com.github.wez.wezterm"] = true,
    ["dev.warp.Warp-Stable"] = true,
    ["co.zeit.hyper"] = true,
}

local DIGIT_KEYCODES = {}
for i = 1, 9 do
    local d = tostring(i)
    local kc = hs.keycodes.map[d]
    if kc then
        DIGIT_KEYCODES[kc] = d
    end
end

CtrlTabWatcher = hs.eventtap.new({ hs.eventtap.event.types.keyDown }, function(ev)
    local digit = DIGIT_KEYCODES[ev:getKeyCode()]
    if not digit then return false end

    local flags = ev:getFlags()
    if not flags.ctrl or flags.cmd or flags.alt or flags.shift or flags.fn then
        return false
    end

    local app = hs.application.frontmostApplication()
    if not app then return false end
    local bid = app:bundleID()
    if bid and TERMINAL_BUNDLE_IDS[bid] then
        return false
    end

    local down = hs.eventtap.event.newKeyEvent({ "cmd" }, digit, true)
    down:setFlags({ cmd = true })
    down:post(app)
    local up = hs.eventtap.event.newKeyEvent({ "cmd" }, digit, false)
    up:setFlags({ cmd = true })
    up:post(app)
    return true
end):start()

-- AC-only animated WebGL2 desktop wallpaper (zero GPU usage on battery)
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
