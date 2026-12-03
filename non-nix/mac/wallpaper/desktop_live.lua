-- desktop_live.lua
-- Standalone Hammerspoon module for serving and rendering the animated WebGL2
-- desktop wallpaper on macOS.
--
-- Features:
--   * Serves the repository locally over 127.0.0.1 via hs.httpserver on a
--     random free TCP port (no CORS issues, no Bonjour advertisement).
--   * Spawns a borderless, non-activating, click-through hs.webview at
--     hs.canvas.windowLevels.desktopIcon - 1 on every connected display,
--     rendering /wallpapers/animated/index.html.
--   * AC-power only: watches hs.battery.watcher and renders ONLY while
--     hs.battery.powerSource() == "AC Power". On battery power (or while the
--     display is asleep / locked), webviews are torn down and the local HTTP
--     server is stopped so GPU/CPU usage drops to zero and the native static
--     macOS wallpaper shows seamlessly underneath.
--   * Responds cleanly (debounced) to display hotplug and resolution changes.
--
-- Usage (from ~/.hammerspoon/init.lua):
--   DesktopWallpaper = dofile(hs.configdir .. "/desktop_live.lua"):start()
--   -- DesktopWallpaper:status()
--   -- DesktopWallpaper:stop()

local M = {}

M.ENTRY_PATH = "wallpapers/animated/index.html"
M.WINDOW_TITLE = "DesktopLiveWallpaper"

local MIME_TYPES = {
    html = "text/html; charset=utf-8",
    htm  = "text/html; charset=utf-8",
    js   = "application/javascript; charset=utf-8",
    mjs  = "application/javascript; charset=utf-8",
    css  = "text/css; charset=utf-8",
    json = "application/json; charset=utf-8",
    png  = "image/png",
    jpg  = "image/jpeg",
    jpeg = "image/jpeg",
    webp = "image/webp",
    svg  = "image/svg+xml",
    ico  = "image/x-icon",
    wasm = "application/wasm",
    txt  = "text/plain; charset=utf-8",
}

local state = {
    running = false,
    active = false,
    displayAwake = true,
    repoRoot = nil,
    requestedPort = nil,
    boundPort = nil,
    server = nil,
    webviews = {},
    batteryWatcher = nil,
    screenWatcher = nil,
    caffeinateWatcher = nil,
    screenDebounceTimer = nil,
    lastOnAC = nil,
}

local log = hs.logger.new("desktop_live", "info")

local function followSymlinks(path)
    if not path or path == "" then
        return path
    end
    local current = path
    if hs.fs and hs.fs.symlinkAttributes and hs.fs.readlink then
        for _ = 1, 16 do
            local attrs = hs.fs.symlinkAttributes(current)
            if not attrs or attrs.mode ~= "link" then
                break
            end
            local target = hs.fs.readlink(current)
            if not target or target == "" then
                break
            end
            if target:sub(1, 1) == "/" then
                current = target
            else
                local dir = current:match("^(.*)/[^/]+$") or "."
                current = dir .. "/" .. target
            end
        end
    end
    if hs.fs and hs.fs.pathToAbsolute then
        current = hs.fs.pathToAbsolute(current) or current
    end
    return current
end

local function resolveDefaultRepoRoot()
    local info = debug.getinfo(1, "S")
    if info and info.source and info.source:sub(1, 1) == "@" then
        local scriptPath = followSymlinks(info.source:sub(2))
        -- Expected real path: <repoRoot>/non-nix/mac/wallpaper/desktop_live.lua
        local root = scriptPath:match("^(.*)/non%-nix/mac/wallpaper/[^/]+$")
        if root and root ~= "" then
            return root
        end
    end
    local home = os.getenv("HOME") or ""
    return home .. "/nix-config"
end

local function normalizeRoot(path)
    if not path or path == "" then
        path = resolveDefaultRepoRoot()
    end
    path = followSymlinks(path)
    return (path:gsub("/+$", ""))
end

local function urlDecode(str)
    return (str:gsub("%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
    end))
end

local function mimeForPath(path)
    local ext = path:match("%.([%w]+)$")
    if ext then
        return MIME_TYPES[ext:lower()] or "application/octet-stream"
    end
    return "application/octet-stream"
end

local function isOnACPower()
    if not hs.battery or not hs.battery.powerSource then
        return true
    end
    return hs.battery.powerSource() == "AC Power"
end

local function buildWallpaperURL()
    if not state.boundPort or state.boundPort <= 0 then
        return nil
    end
    return string.format("http://127.0.0.1:%d/%s", state.boundPort, M.ENTRY_PATH)
end

local function handleHttpRequest(method, rawPath, _headers, _body)
    if method ~= "GET" and method ~= "HEAD" then
        return "Method Not Allowed", 405, {
            ["Content-Type"] = "text/plain; charset=utf-8",
            ["Allow"] = "GET, HEAD",
        }
    end

    local pathOnly = (rawPath or "/"):match("^([^?#]*)") or "/"
    local decoded = urlDecode(pathOnly)

    -- Block null bytes and path traversal segments
    if decoded:find("\0", 1, true) or decoded:find("..", 1, true) then
        return "Forbidden", 403, { ["Content-Type"] = "text/plain; charset=utf-8" }
    end

    -- Default directory requests to index.html
    if decoded == "" or decoded == "/" then
        decoded = "/" .. M.ENTRY_PATH
    elseif decoded:sub(-1) == "/" then
        decoded = decoded .. "index.html"
    end

    local relPath = decoded:gsub("^/+", "")
    local root = state.repoRoot
    local candidate = root .. "/" .. relPath

    if hs.fs and hs.fs.attributes then
        local attrs = hs.fs.attributes(candidate)
        if attrs and attrs.mode == "directory" then
            candidate = candidate .. "/index.html"
        end
    end

    local resolved = candidate
    if hs.fs and hs.fs.pathToAbsolute then
        resolved = hs.fs.pathToAbsolute(candidate)
    end
    if not resolved then
        return "Not Found", 404, { ["Content-Type"] = "text/plain; charset=utf-8" }
    end

    -- Strictly confine served files inside repoRoot
    local rootPrefix = root .. "/"
    if resolved ~= root and resolved:sub(1, #rootPrefix) ~= rootPrefix then
        return "Forbidden", 403, { ["Content-Type"] = "text/plain; charset=utf-8" }
    end

    local f = io.open(resolved, "rb")
    if not f then
        return "Not Found", 404, { ["Content-Type"] = "text/plain; charset=utf-8" }
    end
    local content = f:read("*a")
    f:close()

    if not content then
        return "Internal Server Error", 500, { ["Content-Type"] = "text/plain; charset=utf-8" }
    end

    local mime = mimeForPath(resolved)
    local isStaticImage = mime:sub(1, 6) == "image/"
    local respHeaders = {
        ["Content-Type"] = mime,
        ["Content-Length"] = tostring(#content),
        ["Access-Control-Allow-Origin"] = "*",
        ["Cache-Control"] = isStaticImage and "public, max-age=3600" or "no-cache",
    }

    if method == "HEAD" then
        return "", 200, respHeaders
    end
    return content, 200, respHeaders
end

local function startServer()
    if state.server then
        return true
    end

    -- SSL = false, Bonjour = false: strictly local loopback server
    local srv = hs.httpserver.new(false, false)
    srv:setInterface("127.0.0.1")
    if state.requestedPort and state.requestedPort > 0 then
        srv:setPort(state.requestedPort)
    end
    srv:setCallback(handleHttpRequest)

    local ok = srv:start()
    if not ok then
        log.e("Failed to start local HTTP server on 127.0.0.1")
        return false
    end

    local port = srv:getPort()
    if not port or port <= 0 then
        log.e("Local HTTP server started without a valid bound port")
        srv:stop()
        return false
    end

    state.server = srv
    state.boundPort = port
    log.f("Serving %s on http://127.0.0.1:%d", state.repoRoot, state.boundPort)
    return true
end

local function stopServer()
    if state.server then
        state.server:stop()
        state.server = nil
    end
    state.boundPort = nil
end

local function destroyWebviews()
    for _, wv in ipairs(state.webviews) do
        if wv then
            pcall(function()
                wv:hide()
                wv:delete()
            end)
        end
    end
    state.webviews = {}
end

local function createWebviewForScreen(screen, targetURL)
    local frame = screen:fullFrame()

    -- Inject non-interactive styling so web content never highlights text,
    -- shows scrollbars, or captures pointer gestures.
    local ucc = hs.webview.usercontent.new("desktopLive")
    ucc:injectScript({
        source = [[
            (function() {
                var s = document.createElement('style');
                s.textContent = 'html, body, canvas { pointer-events: none !important; user-select: none !important; -webkit-user-select: none !important; overflow: hidden !important; cursor: default !important; }';
                (document.head || document.documentElement).appendChild(s);
            })();
        ]],
        injectionTime = "documentEnd",
        mainFrame = true,
    })

    local prefs = {
        developerExtrasEnabled = false,
        javaScriptCanOpenWindowsAutomatically = false,
        suppressesIncrementalRendering = true,
        privateBrowsing = true,
    }

    local wv = hs.webview.new(frame, prefs, ucc)

    -- Borderless + non-activating window sitting strictly underneath Finder's
    -- desktop icon layer so desktop icons remain clickable and tiling window
    -- managers (such as PaperWM) ignore this window completely.
    wv:windowStyle({ "borderless", "nonactivating" })
    wv:level(hs.canvas.windowLevels.desktopIcon - 1)
    wv:behaviorAsLabels({ "canJoinAllSpaces", "stationary", "ignoresCycle" })
    wv:allowTextEntry(false)
    wv:allowGestures(false)
    wv:allowNewWindows(false)
    wv:closeOnEscape(false)
    wv:shadow(false)
    wv:darkMode(true)
    wv:transparent(false)
    wv:deleteOnClose(false)
    wv:windowTitle(M.WINDOW_TITLE)

    -- Restrict navigation strictly to our local loopback server
    local allowedPrefix = string.format("http://127.0.0.1:%d/", state.boundPort)
    wv:policyCallback(function(action, _webview, details)
        if action == "newWindow" then
            return false
        end
        if action == "navigationAction" and details and details.request and details.request.URL then
            local rawURL = details.request.URL
            local reqURL = type(rawURL) == "string" and rawURL
                or (type(rawURL) == "table" and (rawURL.url or rawURL.URL or rawURL.absoluteString))
                or tostring(rawURL)
            if type(reqURL) == "string" and reqURL:sub(1, #allowedPrefix) == allowedPrefix then
                return true
            end
            return false
        end
        return true
    end)

    wv:frame(frame)
    wv:url(targetURL)
    wv:show()
    return wv
end

local function spawnWebviews()
    destroyWebviews()
    local targetURL = buildWallpaperURL()
    if not targetURL then
        return
    end
    local screens = hs.screen.allScreens()
    for _, screen in ipairs(screens) do
        local wv = createWebviewForScreen(screen, targetURL)
        table.insert(state.webviews, wv)
    end
end

local function deactivateLiveWallpaper(reason)
    if not state.active and #state.webviews == 0 and not state.server then
        return
    end
    state.active = false
    destroyWebviews()
    stopServer()
    if reason then
        log.f("Paused live wallpaper (%s)", reason)
    end
end

local function activateLiveWallpaper(reason)
    if not state.running then
        return
    end
    if not startServer() then
        return
    end
    spawnWebviews()
    state.active = true
    if reason then
        log.f("Active live wallpaper (%s)", reason)
    end
end

local function syncPowerAndDisplayState(reason)
    if not state.running then
        return
    end
    local onAC = isOnACPower()
    state.lastOnAC = onAC
    local shouldBeActive = onAC and state.displayAwake

    if shouldBeActive and not state.active then
        activateLiveWallpaper(reason or "AC Power")
    elseif (not shouldBeActive) and state.active then
        local pauseReason = not onAC and "Battery Power" or (reason or "Display inactive")
        deactivateLiveWallpaper(pauseReason)
    end
end

local function onBatteryEvent()
    if not state.running then
        return
    end
    local onAC = isOnACPower()
    if onAC ~= state.lastOnAC then
        syncPowerAndDisplayState(onAC and "Switched to AC Power" or "Switched to Battery Power")
    end
end

local function onScreenLayoutChanged()
    if not state.running then
        return
    end
    if state.screenDebounceTimer then
        state.screenDebounceTimer:stop()
        state.screenDebounceTimer = nil
    end
    -- Debounce so macOS finishes settling display geometry after dock/undock
    state.screenDebounceTimer = hs.timer.doAfter(0.75, function()
        state.screenDebounceTimer = nil
        if state.running and state.active and isOnACPower() and state.displayAwake then
            log.i("Display layout changed; rebuilding live wallpaper webviews")
            spawnWebviews()
        end
    end)
end

local function onCaffeinateEvent(eventType)
    if not state.running or not hs.caffeinate or not hs.caffeinate.watcher then
        return
    end
    local cw = hs.caffeinate.watcher
    if eventType == cw.screensDidSleep
        or eventType == cw.systemWillSleep
        or eventType == cw.screensDidLock
        or eventType == cw.sessionDidResignActive
    then
        state.displayAwake = false
        syncPowerAndDisplayState("Display sleep/lock")
    elseif eventType == cw.screensDidWake
        or eventType == cw.systemDidWake
        or eventType == cw.screensDidUnlock
        or eventType == cw.sessionDidBecomeActive
    then
        state.displayAwake = true
        syncPowerAndDisplayState("Display wake/unlock")
    end
end

--- Start the AC-gated animated desktop wallpaper controller.
--- @param opts table|nil Optional settings: { repoRoot = "/path/to/nix-config", port = nil }
function M:start(opts)
    opts = opts or {}

    if state.running then
        self:stop()
    end

    state.repoRoot = normalizeRoot(opts.repoRoot or state.repoRoot)
    state.requestedPort = opts.port
    state.displayAwake = true
    state.running = true
    state.lastOnAC = nil

    if hs.battery and hs.battery.watcher then
        state.batteryWatcher = hs.battery.watcher.new(onBatteryEvent):start()
    end
    if hs.screen and hs.screen.watcher then
        state.screenWatcher = hs.screen.watcher.new(onScreenLayoutChanged):start()
    end
    if hs.caffeinate and hs.caffeinate.watcher then
        state.caffeinateWatcher = hs.caffeinate.watcher.new(onCaffeinateEvent):start()
    end

    syncPowerAndDisplayState("Started")
    if not state.active then
        log.f("Armed live wallpaper (idle on %s; will activate automatically on AC Power)",
            (hs.battery and hs.battery.powerSource and hs.battery.powerSource()) or "unknown"
        )
    end
    return self
end

--- Stop all watchers, remove all desktop webviews, and shut down the HTTP server.
function M:stop()
    state.running = false

    if state.screenDebounceTimer then
        state.screenDebounceTimer:stop()
        state.screenDebounceTimer = nil
    end
    if state.batteryWatcher then
        state.batteryWatcher:stop()
        state.batteryWatcher = nil
    end
    if state.screenWatcher then
        state.screenWatcher:stop()
        state.screenWatcher = nil
    end
    if state.caffeinateWatcher then
        state.caffeinateWatcher:stop()
        state.caffeinateWatcher = nil
    end

    deactivateLiveWallpaper("Stopped")
    state.lastOnAC = nil
    return self
end

--- Inspect active desktop hs.webview objects (read-only copy).
function M:webviews()
    local copy = {}
    for i, wv in ipairs(state.webviews) do
        copy[i] = wv
    end
    return copy
end

--- Inspect current module state (safe for Hammerspoon console diagnostics).
function M:status()
    return {
        running = state.running,
        active = state.active,
        onAC = isOnACPower(),
        powerSource = (hs.battery and hs.battery.powerSource and hs.battery.powerSource()) or "unknown",
        displayAwake = state.displayAwake,
        repoRoot = state.repoRoot or normalizeRoot(nil),
        port = state.boundPort,
        url = buildWallpaperURL(),
        screenCount = #state.webviews,
    }
end

return M
