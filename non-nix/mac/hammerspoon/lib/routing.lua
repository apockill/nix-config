-- lib/routing.lua
-- Pure, offline-testable routing, hotkey composition, and matching logic.
-- Has ZERO `hs.*` calls so contract tests can execute it under standalone Lua
-- without side effects.

local function loadDefaultConfig()
    local info = debug and debug.getinfo and debug.getinfo(1, "S")
    local src = info and info.source or ""
    if src:sub(1, 1) == "@" then
        local dir = src:sub(2):match("^(.*)[/\\][^/\\]+$")
        if dir and dir ~= "" then
            local ok, cfg = pcall(dofile, dir .. "/../config.lua")
            if ok and type(cfg) == "table" then
                return cfg
            end
        end
    end
    return require("config")
end

local Config = loadDefaultConfig()

local M = {}

-- Tag stamped onto eventSourceUserData when Ctrl+left-click is rewritten in
-- place to Cmd+left-click so PaperWM's Cmd+drag watcher ignores it.
M.CTRL_CLICK_REWRITE_TAG = 0x4C4B43

M.CONFIG = Config
M.WORKSPACE_COUNT = Config.workspaces or 5
M.TERMINAL_BUNDLE_IDS = Config.terminals
M.PAPERWM_SETTINGS = Config.paperwm
M.TITLEBAR_ONLY_DRAG_RULES = Config.mouse.titlebar_only_drag_rules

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

-- Build derived PaperWM and global hotkey tables including workspaces 1..N
M.PAPERWM_HOTKEYS = {}
for action, binding in pairs(Config.hotkeys.paperwm) do
    M.PAPERWM_HOTKEYS[action] = copyBinding(binding)
end
for i = 1, M.WORKSPACE_COUNT do
    local key = tostring(i)
    M.PAPERWM_HOTKEYS["move_window_" .. key] = { { "alt", "cmd" }, key }
    -- Disabled in PaperWM so native Space switching (M.GLOBAL_HOTKEYS.space_1..N) owns Cmd+1..N.
    M.PAPERWM_HOTKEYS["switch_space_" .. key] = false
end

M.GLOBAL_HOTKEYS = {}
for action, binding in pairs(Config.hotkeys.global) do
    M.GLOBAL_HOTKEYS[action] = copyBinding(binding)
end
for i = 1, M.WORKSPACE_COUNT do
    local key = tostring(i)
    M.GLOBAL_HOTKEYS["space_" .. key] = { { "cmd" }, key }
end

-- Full Linux GUI printable/editing key sets (Ctrl -> PID-direct Cmd, Ctrl+Shift -> PID-direct Cmd+Shift).
-- Explicitly EXCLUDED:
--   * "tab"    (Chrome natively uses Ctrl+Tab / Ctrl+Shift+Tab to cycle tabs; must NOT become Cmd+Tab!)
--   * "space"  (IDE autocomplete / input source)
--   * "escape" (Ctrl+Shift+Escape is global Activity Monitor hotkey)
--   * "y" in GUI_CTRL_KEY_LIST (handled specially as Linux Redo: Ctrl+y -> Cmd+Shift+z)
M.GUI_CTRL_KEY_LIST = {
    "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m",
    "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "z",
    "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
    "-", "=", "[", "]", "\\", ";", "'", ",", ".", "/", "`",
    "return",
}

M.GUI_CTRL_SHIFT_KEY_LIST = {
    "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m",
    "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z",
    "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
    "-", "=", "[", "]", "\\", ";", "'", ",", ".", "/", "`",
    "return",
}

M.REPEATABLE_KEYS = {
    z = true,
    y = true,
    left = true,
    right = true,
    delete = true,
    forwarddelete = true,
    ["-"] = true,
    ["="] = true,
}

local GUI_CTRL_KEYS = {}
for _, k in ipairs(M.GUI_CTRL_KEY_LIST) do
    GUI_CTRL_KEYS[k] = true
end

local GUI_CTRL_SHIFT_KEYS = {}
for _, k in ipairs(M.GUI_CTRL_SHIFT_KEY_LIST) do
    GUI_CTRL_SHIFT_KEYS[k] = true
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
--- while leaving terminals and multi-mod clicks untouched.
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
--- Maps pure Ctrl + vertical scroll wheel -> PID-direct Cmd+= / Cmd+- zoom in
--- non-terminal GUI apps, leaving terminals, zero deltas, and multi-mod untouched.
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
--- Handles macOS Mission Control stripping Chromium browser/profile suffixes
--- before middle-ellipsizing long titles.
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
            and (#suffix == 0 or target:sub(-#suffix) == suffix)
    end

    if matchesOne(candidate, title) then
        return true
    end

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
        local lightsCenterX = closeFrame.x + ((zoomFrame.x + zoomFrame.w) - closeFrame.x) / 2
        local aboveLightsY = winFrame.y + math.max(5, math.min(7, math.floor((closeFrame.y - winFrame.y) / 2)))
        add(lightsCenterX, aboveLightsY)
    end

    if zoomFrame then
        add(zoomFrame.x + zoomFrame.w + 18, zoomFrame.y + zoomFrame.h / 2)
    end

    add(clampX((minX + maxX) / 2), winFrame.y + 6)
    add(clampX(winFrame.x + 40), winFrame.y + 6)

    return candidates
end

--- Pure state machine detecting a solo Left-Command tap within timeoutSec.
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

return M
