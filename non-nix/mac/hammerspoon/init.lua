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
PaperWM.scroll_gain = 10.0
PaperWM.lift_window = { "alt", "cmd", "shift" }

PaperWM:bindHotkeys(PaperWM.default_hotkeys)
PaperWM:start()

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
        if win:isVisible() and hs.geometry.point(pos):inside(win:frame()) then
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
