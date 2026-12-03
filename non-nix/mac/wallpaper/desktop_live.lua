-- desktop_live.lua
-- Standalone Hammerspoon module for rendering the animated .mov desktop
-- wallpaper on macOS.
--
-- Features:
--   * Serves the video and poster locally over 127.0.0.1 via hs.httpserver on
--     a random free TCP port with HTTP 206 byte-range support (no Bonjour
--     advertisement, no external HTML file required).
--   * Spawns a borderless, non-activating, click-through hs.webview at
--     hs.canvas.windowLevels.desktopIcon - 1 on every connected display,
--     looping /wallpapers/5120x1440-wallpaper-animated.mov via hardware HEVC
--     decode (the same .mov used by install-lockscreen.sh).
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

M.VIDEO_PATH = "wallpapers/5120x1440-wallpaper-animated.mov"
M.POSTER_PATH = "wallpapers/5120x1440-wallpaper.jpg"
M.WINDOW_TITLE = "DesktopLiveWallpaper"

-- Cap open-ended byte-range responses so Lua never loads the entire video into RAM.
local MAX_RANGE_CHUNK = 2 * 1024 * 1024

local MIME_TYPES = {
    mov  = "video/quicktime",
    mp4  = "video/mp4",
    m4v  = "video/x-m4v",
    webm = "video/webm",
    png  = "image/png",
    jpg  = "image/jpeg",
    jpeg = "image/jpeg",
    webp = "image/webp",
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

local function getHeaderCI(headers, name)
    if type(headers) ~= "table" then
        return nil
    end
    local lower = name:lower()
    for k, v in pairs(headers) do
        if type(k) == "string" and k:lower() == lower then
            return v
        end
    end
    return nil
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
    return string.format("http://127.0.0.1:%d/", state.boundPort)
end

local function renderPlayerHTML()
    return string.format([[<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
  html, body {
    margin: 0;
    padding: 0;
    width: 100%%;
    height: 100%%;
    overflow: hidden;
    background: #04060d;
    pointer-events: none;
    user-select: none;
    -webkit-user-select: none;
    cursor: default;
  }
  video {
    position: fixed;
    inset: 0;
    width: 100vw;
    height: 100vh;
    object-fit: cover;
    display: block;
    pointer-events: none;
  }
</style>
</head>
<body>
  <video id="bg" autoplay loop muted playsinline preload="auto" poster="/%s">
    <source src="/%s" type="video/quicktime">
  </video>
  <script>
    (function() {
      var v = document.getElementById('bg');
      v.muted = true;
      var kick = function() {
        if (v.paused) {
          var p = v.play();
          if (p && p.catch) p.catch(function() {});
        }
      };
      v.addEventListener('loadeddata', kick);
      v.addEventListener('canplay', kick);
      v.addEventListener('stalled', kick);
      document.addEventListener('visibilitychange', function() {
        if (!document.hidden) kick();
      });
      kick();
    })();
  </script>
</body>
</html>
]], M.POSTER_PATH, M.VIDEO_PATH)
end

-- Parse a single HTTP "bytes=..." Range header into inclusive 0-based (startPos, endPos).
-- Returns: startPos, endPos (numbers) on valid range; nil, "unsatisfiable" on invalid range.
local function parseByteRange(rangeHeader, fileSize)
    if type(rangeHeader) ~= "string" then
        return nil, nil
    end
    local spec = rangeHeader:match("^%s*bytes%s*=%s*([^,%s]+)")
    if not spec or fileSize <= 0 then
        return nil, "unsatisfiable"
    end

    local startStr, endStr = spec:match("^(%d*)%-(%d*)$")
    if not startStr then
        return nil, "unsatisfiable"
    end

    local startPos, endPos
    if startStr == "" then
        -- Suffix range: bytes=-N
        local suffix = tonumber(endStr)
        if not suffix or suffix <= 0 then
            return nil, "unsatisfiable"
        end
        startPos = math.max(0, fileSize - suffix)
        endPos = fileSize - 1
    else
        startPos = tonumber(startStr)
        if not startPos or startPos >= fileSize then
            return nil, "unsatisfiable"
        end
        if endStr == "" then
            endPos = math.min(fileSize - 1, startPos + MAX_RANGE_CHUNK - 1)
        else
            endPos = tonumber(endStr)
            if not endPos or endPos < startPos then
                return nil, "unsatisfiable"
            end
            endPos = math.min(fileSize - 1, endPos)
        end
    end

    return startPos, endPos
end

local function handleHttpRequest(method, rawPath, headers, _body)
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

    -- Serve the minimal inline <video> player page at /
    if decoded == "" or decoded == "/" then
        local html = renderPlayerHTML()
        local respHeaders = {
            ["Content-Type"] = "text/html; charset=utf-8",
            ["Content-Length"] = tostring(#html),
            ["Cache-Control"] = "no-cache",
        }
        if method == "HEAD" then
            return "", 200, respHeaders
        end
        return html, 200, respHeaders
    end

    local relPath = decoded:gsub("^/+", "")
    local root = state.repoRoot
    local candidate = root .. "/" .. relPath

    local resolved = candidate
    if hs.fs and hs.fs.pathToAbsolute then
        resolved = hs.fs.pathToAbsolute(candidate)
    end
    if not resolved then
        return "Not Found", 404, { ["Content-Type"] = "text/plain; charset=utf-8" }
    end

    -- Strictly confine served files inside repoRoot/wallpapers/
    local allowedPrefix = root .. "/wallpapers/"
    if resolved:sub(1, #allowedPrefix) ~= allowedPrefix then
        return "Forbidden", 403, { ["Content-Type"] = "text/plain; charset=utf-8" }
    end

    local f = io.open(resolved, "rb")
    if not f then
        return "Not Found", 404, { ["Content-Type"] = "text/plain; charset=utf-8" }
    end

    local fileSize = f:seek("end") or 0
    local mime = mimeForPath(resolved)
    local rangeHeader = getHeaderCI(headers, "range")

    if rangeHeader then
        local startPos, endPos = parseByteRange(rangeHeader, fileSize)
        if not startPos then
            f:close()
            return "Range Not Satisfiable", 416, {
                ["Content-Type"] = "text/plain; charset=utf-8",
                ["Content-Range"] = string.format("bytes */%d", fileSize),
                ["Accept-Ranges"] = "bytes",
            }
        end

        local chunkLen = endPos - startPos + 1
        local respHeaders = {
            ["Content-Type"] = mime,
            ["Content-Length"] = tostring(chunkLen),
            ["Content-Range"] = string.format("bytes %d-%d/%d", startPos, endPos, fileSize),
            ["Accept-Ranges"] = "bytes",
            ["Cache-Control"] = "public, max-age=3600",
        }

        if method == "HEAD" then
            f:close()
            return "", 206, respHeaders
        end

        f:seek("set", startPos)
        local chunk = f:read(chunkLen)
        f:close()
        if not chunk then
            return "Internal Server Error", 500, { ["Content-Type"] = "text/plain; charset=utf-8" }
        end
        return chunk, 206, respHeaders
    end

    local respHeaders = {
        ["Content-Type"] = mime,
        ["Content-Length"] = tostring(fileSize),
        ["Accept-Ranges"] = "bytes",
        ["Cache-Control"] = "public, max-age=3600",
    }

    if method == "HEAD" then
        f:close()
        return "", 200, respHeaders
    end

    f:seek("set", 0)
    local content = f:read("*a")
    f:close()
    if not content then
        return "Internal Server Error", 500, { ["Content-Type"] = "text/plain; charset=utf-8" }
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
    log.f("Serving %s on http://127.0.0.1:%d", M.VIDEO_PATH, state.boundPort)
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

    local prefs = {
        developerExtrasEnabled = false,
        javaScriptCanOpenWindowsAutomatically = false,
        suppressesIncrementalRendering = true,
        privateBrowsing = true,
    }

    local wv = hs.webview.new(frame, prefs)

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
        video = M.VIDEO_PATH,
        screenCount = #state.webviews,
    }
end

return M
