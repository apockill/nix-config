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
