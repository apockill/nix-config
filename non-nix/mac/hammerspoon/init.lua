-- init.lua
-- Clean entrypoint wiring config.lua + lib/*.lua + PaperWM + live wallpaper.
-- To change settings (workspaces, hotkeys, drag rules, thresholds), edit config.lua.

-- Enable `hs` CLI IPC (lets terminal/scripts reload or query Hammerspoon)
require("hs.ipc")

-- Declarative Hammerspoon app preferences
hs.autoLaunch(true)
hs.dockIcon(true)
hs.automaticallyCheckForUpdates(false)

local Config        = require("config")
local Routing       = require("lib.routing")
local PaperWMTweaks = require("lib.paperwm_tweaks")
local SloppyFocus   = require("lib.sloppy_focus")
local MouseGestures = require("lib.mouse_gestures")

LinuxKeys = require("lib.linux_keys")
hs.window.animationDuration = Config.paperwm.animation_duration

-- Load PaperWM and apply 120Hz drag/scroll, AX fix, 5 Spaces, and fast Space move
PaperWM = hs.loadSpoon("PaperWM")

local sloppyController = nil
local tweaks = PaperWMTweaks.apply(PaperWM, {
    config = Config,
    routing = Routing,
    switchToSpaceDirect = LinuxKeys.switchToSpaceDirect,
    pauseSloppyFocus = function()
        return sloppyController and sloppyController.pause() or false
    end,
    resumeSloppyFocus = function()
        if sloppyController then sloppyController.resume() end
    end,
})

PaperWM:bindHotkeys(Routing.buildPaperWMHotkeys(PaperWM.default_hotkeys))
PaperWM:start()

-- Start SecureInput-immune Carbon modals, Ctrl+click/scroll, global hotkeys, and live wallpaper
LinuxKeys.start()
DesktopWallpaper = dofile(hs.configdir .. "/desktop_live.lua"):start()

-- Start sloppy focus and bare middle/right mouse drag gestures
sloppyController = SloppyFocus.start({
    paperwm = PaperWM,
    config = Config,
    isSpaceMoveActive = tweaks.isFastSpaceMoveActive,
})
SloppyFocusWatcher = sloppyController.watcher

local gestureController = MouseGestures.start({
    paperwm = PaperWM,
    config = Config,
    routing = Routing,
    tweaks = tweaks,
    setSlideGuard = sloppyController.setSlideGuard,
})
MiddleDragWatcher = gestureController.middleWatcher
RightDragWatcher  = gestureController.rightWatcher

-- Keep PaperWM and CGEventTaps healthy across monitor plug/unplug and sleep/unlock
local screenRetileTimer = nil
local systemLockedOrAsleep = false
local pendingRefreshOnUnlock = false

local function ensureRuntimeHealthy()
    sloppyController.ensureAlive()
    gestureController.ensureAlive()
    tweaks.ensureAlive()
    LinuxKeys.ensureEventTapsAlive()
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
