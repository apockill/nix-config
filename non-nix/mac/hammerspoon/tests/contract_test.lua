-- Contract tests for Hammerspoon Linux-ergonomic keymap & routing business logic.
--
-- PURPOSE (for humans and future LLMs):
--   This suite encodes the user's explicit behavioral contracts and ergonomic
--   invariants for `../config.lua` + `../lib/routing.lua`. Every test documents
--   WHY a rule exists so future edits know what is safety-critical, what is an
--   explicit user preference (ask the user before changing!), and what prevents
--   regressions.
--
-- RUNTIME INVARIANTS:
--   - Pure Lua 5.4, zero external dependencies, completely offline.
--   - Never touches macOS windows, events, filesystem, or global state (`_G`).
--   - Safe to execute under both standalone `lua` AND Hammerspoon `hs -c`
--     (uses `print` for output and `error(..., 0)` on failure; NEVER `os.exit`).

local function resolveModulePath(passedPath)
    if type(passedPath) == "string" and passedPath ~= "" then
        return passedPath
    end
    local info = debug and debug.getinfo and debug.getinfo(1, "S")
    local src = info and info.source or ""
    if src:sub(1, 1) == "@" then
        local dir = src:sub(2):match("^(.*)[/\\][^/\\]+$")
        if dir and dir ~= "" then
            return dir .. "/../lib/routing.lua"
        end
    end
    return "../lib/routing.lua"
end

local modulePath = resolveModulePath(select(1, ...))
local M = assert(dofile(modulePath), "Failed to load routing module from: " .. tostring(modulePath))

--------------------------------------------------------------------------------
-- Minimal zero-dependency test harness (all local; safe inside live `hs -c`)
--------------------------------------------------------------------------------

local passed = 0
local failed = 0

local MOD_ALIASES = {
    command = "cmd",
    super = "cmd",
    option = "alt",
    control = "ctrl",
}

local function normalizeModList(mods)
    local out = {}
    local seen = {}
    local count = 0
    for _, m in ipairs(mods or {}) do
        count = count + 1
        local lm = string.lower(tostring(m))
        lm = MOD_ALIASES[lm] or lm
        if not seen[lm] then
            seen[lm] = true
            out[#out + 1] = lm
        end
    end
    table.sort(out)
    return table.concat(out, "+"), count, #out
end

local function canonicalCombo(mods, key)
    local m = normalizeModList(mods)
    local k = string.lower(tostring(key))
    if m == "" then
        return k
    end
    return m .. "+" .. k
end

local function formatResult(res)
    if res == nil then
        return "nil"
    end
    if type(res) ~= "table" then
        return tostring(res)
    end
    local parts = {}
    if res.mods ~= nil then
        parts[#parts + 1] = "mods={" .. table.concat(res.mods, ",") .. "}"
    end
    if res.key ~= nil then
        parts[#parts + 1] = "key=" .. tostring(res.key)
    end
    if res.button ~= nil then
        parts[#parts + 1] = "button=" .. tostring(res.button)
    end
    if #parts == 0 then
        return "{}"
    end
    return "{ " .. table.concat(parts, ", ") .. " }"
end

local function fail(msg)
    error(msg, 0)
end

local function assertTrue(cond, why)
    if not cond then
        fail(why)
    end
end

local function assertFalse(cond, why)
    if cond then
        fail(why)
    end
end

local function assertEqual(actual, expected, why)
    if actual ~= expected then
        fail(string.format("%s (expected %s, got %s)", why, tostring(expected), tostring(actual)))
    end
end

local function assertNil(actual, why)
    if actual ~= nil then
        fail(string.format("%s (expected nil, got %s)", why, formatResult(actual)))
    end
end

local function assertKeyMapping(actual, expectedMods, expectedKey, why)
    if type(actual) ~= "table" then
        fail(string.format(
            "%s (expected { mods={%s}, key=%s }, got %s)",
            why, table.concat(expectedMods, ","), tostring(expectedKey), formatResult(actual)
        ))
    end
    local actualNorm, rawCount, uniqueCount = normalizeModList(actual.mods)
    local expectedNorm = normalizeModList(expectedMods)
    local actualKey = actual.key and string.lower(tostring(actual.key)) or nil
    local expKey = string.lower(tostring(expectedKey))
    if rawCount ~= uniqueCount then
        fail(string.format("%s (duplicate modifiers in %s)", why, formatResult(actual)))
    end
    if actualNorm ~= expectedNorm or actualKey ~= expKey then
        fail(string.format(
            "%s (expected %s, got %s [%s])",
            why,
            canonicalCombo(expectedMods, expectedKey),
            canonicalCombo(actual.mods, actual.key),
            formatResult(actual)
        ))
    end
end

local function assertMouseMapping(actual, expectedMods, expectedButton, why)
    if type(actual) ~= "table" then
        fail(string.format(
            "%s (expected { mods={%s}, button=%s }, got %s)",
            why, table.concat(expectedMods, ","), tostring(expectedButton), formatResult(actual)
        ))
    end
    local actualNorm, rawCount, uniqueCount = normalizeModList(actual.mods)
    local expectedNorm = normalizeModList(expectedMods)
    if rawCount ~= uniqueCount then
        fail(string.format("%s (duplicate modifiers in %s)", why, formatResult(actual)))
    end
    if actualNorm ~= expectedNorm or actual.button ~= expectedButton then
        fail(string.format(
            "%s (expected { mods={%s}, button=%s }, got %s)",
            why, table.concat(expectedMods, ","), tostring(expectedButton), formatResult(actual)
        ))
    end
end

local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("PASS  " .. name)
    else
        failed = failed + 1
        print("FAIL  " .. name)
        print("      " .. tostring(err))
    end
end

--------------------------------------------------------------------------------
-- Shared public fixtures
--------------------------------------------------------------------------------

local GUI_CHROME = "com.google.Chrome"
local GUI_SAFARI = "com.apple.Safari"
local GUI_VSCODE = "com.microsoft.VSCode"
local GUI_APPS = { GUI_CHROME, GUI_SAFARI, GUI_VSCODE }

local ALL_TERMINALS = {
    "com.apple.Terminal",
    "com.googlecode.iterm2",
    "com.mitchellh.ghostty",
    "net.kovidgoyal.kitty",
    "org.alacritty",
    "com.github.wez.wezterm",
    "dev.warp.Warp-Stable",
    "co.zeit.hyper",
}

-- Realistic mirror of upstream PaperWM.default_hotkeys (including upstream's
-- refresh_windows / cycle_height duplicate on alt+cmd+shift+r) so collision
-- and immutability tests exercise the real default table shape.
local function makeMockPaperWMDefaults()
    return {
        stop_events          = { { "alt", "cmd", "shift" }, "q" },
        refresh_windows      = { { "alt", "cmd", "shift" }, "r" },
        dump_state           = { { "alt", "cmd", "shift" }, "d" },
        toggle_floating      = { { "alt", "cmd", "shift" }, "escape" },
        focus_floating       = { { "alt", "cmd", "shift" }, "f" },
        focus_left           = { { "alt", "cmd" }, "left" },
        focus_right          = { { "alt", "cmd" }, "right" },
        focus_up             = { { "alt", "cmd" }, "up" },
        focus_down           = { { "alt", "cmd" }, "down" },
        swap_left            = { { "alt", "cmd", "shift" }, "left" },
        swap_right           = { { "alt", "cmd", "shift" }, "right" },
        swap_up              = { { "alt", "cmd", "shift" }, "up" },
        swap_down            = { { "alt", "cmd", "shift" }, "down" },
        center_window        = { { "alt", "cmd" }, "c" },
        anchor_window_left   = { { "ctrl", "alt", "cmd" }, "," },
        anchor_window_right  = { { "ctrl", "alt", "cmd" }, "." },
        full_width           = { { "alt", "cmd" }, "f" },
        cycle_width          = { { "alt", "cmd" }, "r" },
        cycle_height         = { { "alt", "cmd", "shift" }, "r" },
        reverse_cycle_width  = { { "ctrl", "alt", "cmd" }, "r" },
        reverse_cycle_height = { { "ctrl", "alt", "cmd", "shift" }, "r" },
        slurp_in             = { { "alt", "cmd" }, "i" },
        barf_out             = { { "alt", "cmd" }, "o" },
        toggle_stack         = { { "alt", "cmd", "shift" }, "s" },
        split_screen         = { { "alt", "cmd" }, "s" },
        switch_recent_space  = { { "ctrl", "alt", "cmd" }, "6" },
        switch_space_l       = { { "alt", "cmd" }, "," },
        switch_space_r       = { { "alt", "cmd" }, "." },
        switch_space_1       = { { "alt", "cmd" }, "1" },
        switch_space_2       = { { "alt", "cmd" }, "2" },
        switch_space_3       = { { "alt", "cmd" }, "3" },
        switch_space_4       = { { "alt", "cmd" }, "4" },
        switch_space_5       = { { "alt", "cmd" }, "5" },
        switch_space_6       = { { "alt", "cmd" }, "6" },
        switch_space_7       = { { "alt", "cmd" }, "7" },
        switch_space_8       = { { "alt", "cmd" }, "8" },
        switch_space_9       = { { "alt", "cmd" }, "9" },
        move_window_l        = { { "ctrl", "alt", "cmd" }, "left" },
        move_window_r        = { { "ctrl", "alt", "cmd" }, "right" },
        move_window_u        = { { "ctrl", "alt", "cmd" }, "up" },
        move_window_d        = { { "ctrl", "alt", "cmd" }, "down" },
        move_window_1        = { { "alt", "cmd", "shift" }, "1" },
        move_window_2        = { { "alt", "cmd", "shift" }, "2" },
        move_window_3        = { { "alt", "cmd", "shift" }, "3" },
        move_window_4        = { { "alt", "cmd", "shift" }, "4" },
        move_window_5        = { { "alt", "cmd", "shift" }, "5" },
        move_window_6        = { { "alt", "cmd", "shift" }, "6" },
        move_window_7        = { { "alt", "cmd", "shift" }, "7" },
        move_window_8        = { { "alt", "cmd", "shift" }, "8" },
        move_window_9        = { { "alt", "cmd", "shift" }, "9" },
    }
end

--------------------------------------------------------------------------------
-- 1. routeKeyEvent: Non-terminal GUI apps (Linux Ctrl -> macOS Cmd muscle memory)
--------------------------------------------------------------------------------

local ALL_LETTERS = {
    "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m",
    "n", "o", "p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z",
}

local ALL_DIGITS = { "0", "1", "2", "3", "4", "5", "6", "7", "8", "9" }

local ALL_PUNCTUATION_AND_RETURN = {
    "-", "=", "[", "]", "\\", ";", "'", ",", ".", "/", "`", "return",
}

-- WHY: In non-terminal GUI apps, ALL standard Linux Ctrl+<letter> shortcuts
-- (except Ctrl+y Redo) map to PID-direct Cmd+<letter> so the user keeps full
-- Linux muscle memory across browsers, Docs (Ctrl+B/I/U/K), and IDEs (Ctrl+D/G)
-- without whack-a-mole gaps. Delivered PID-directly so Ctrl+w (close tab),
-- Ctrl+i (italic), Ctrl+s (save), and Ctrl+q never collide with global Cmd
-- PaperWM/launcher hotkeys.
test("GUI: Ctrl + all 25 letters (a-z except y) map to PID-direct Cmd + letter", function()
    for _, bid in ipairs(GUI_APPS) do
        for _, key in ipairs(ALL_LETTERS) do
            if key ~= "y" then
                local res = M.routeKeyEvent(key, { ctrl = true }, bid)
                assertKeyMapping(
                    res,
                    { "cmd" },
                    key,
                    string.format(
                        "Ctrl+%s in %s must route to PID-direct Cmd+%s for full Linux GUI muscle memory (including Docs Ctrl+b/i/u/k and IDE Ctrl+d/g)",
                        key, bid, key
                    )
                )
            end
        end
    end
end)

-- WHY: Linux/Windows apps bind Redo to Ctrl+y, whereas macOS native apps bind
-- Redo to Cmd+Shift+z.
test("GUI: Ctrl+y (Linux Redo) maps to Cmd+Shift+z (macOS Redo)", function()
    for _, bid in ipairs(GUI_APPS) do
        local res = M.routeKeyEvent("y", { ctrl = true }, bid)
        assertKeyMapping(
            res,
            { "cmd", "shift" },
            "z",
            string.format("Ctrl+y in %s must map to macOS Redo (Cmd+Shift+z)", bid)
        )
    end
end)

-- WHY: Preserves all Linux Ctrl+Shift printable/editing chords across browsers,
-- Docs (e.g. Ctrl+Shift+8 bulleted list, Ctrl+Shift+7 numbered list, Ctrl+Shift+v
-- paste without formatting), and IDEs (Ctrl+Shift+p/f/g/k/return).
test("GUI: Ctrl+Shift + all letters (a-z), digits (0-9), punctuation, and return map to Cmd+Shift + same key", function()
    local allShiftKeys = {}
    for _, k in ipairs(ALL_LETTERS) do allShiftKeys[#allShiftKeys + 1] = k end
    for _, k in ipairs(ALL_DIGITS) do allShiftKeys[#allShiftKeys + 1] = k end
    for _, k in ipairs(ALL_PUNCTUATION_AND_RETURN) do allShiftKeys[#allShiftKeys + 1] = k end

    for _, bid in ipairs(GUI_APPS) do
        for _, key in ipairs(allShiftKeys) do
            local res = M.routeKeyEvent(key, { ctrl = true, shift = true }, bid)
            assertKeyMapping(
                res,
                { "cmd", "shift" },
                key,
                string.format(
                    "Ctrl+Shift+%s in %s must route to Cmd+Shift+%s (e.g. Docs Ctrl+Shift+8 bulleted list, browser/IDE chords)",
                    key, bid, key
                )
            )
        end
    end
end)

-- WHY: Ctrl+0..9 switches browser/app tabs (1..9) and resets zoom (0) via
-- PID-direct Cmd+0..9, staying completely isolated from global Carbon Cmd+1..4
-- Space switching.
test("GUI: Ctrl+0..9 map to PID-direct Cmd+0..9 (tab switching & zoom reset, isolated from Cmd+1..4 Spaces)", function()
    for _, bid in ipairs({ GUI_CHROME, GUI_SAFARI }) do
        for _, digit in ipairs(ALL_DIGITS) do
            local res = M.routeKeyEvent(digit, { ctrl = true }, bid)
            assertKeyMapping(
                res,
                { "cmd" },
                digit,
                string.format(
                    "Ctrl+%s in %s must route to PID-direct Cmd+%s without triggering global Cmd+1..4 Spaces",
                    digit, bid, digit
                )
            )
        end
    end
end)

-- WHY: Preserves Linux Ctrl+punctuation and Ctrl+Enter shortcuts in browsers,
-- Docs, and IDEs (Ctrl+=/- zoom, Ctrl+/ toggle comment, Ctrl+Enter submit/send,
-- Ctrl+[/] indent/history, Ctrl+, settings).
test("GUI: Ctrl + punctuation and return map to PID-direct Cmd + same key", function()
    for _, bid in ipairs(GUI_APPS) do
        for _, key in ipairs(ALL_PUNCTUATION_AND_RETURN) do
            local res = M.routeKeyEvent(key, { ctrl = true }, bid)
            assertKeyMapping(
                res,
                { "cmd" },
                key,
                string.format(
                    "Ctrl+%s in %s must route to PID-direct Cmd+%s (zoom Ctrl+=/-, comment Ctrl+/, submit Ctrl+Enter, etc.)",
                    key, bid, key
                )
            )
        end
    end
end)

-- WHY: macOS Home/End scroll the document viewport instead of moving the text
-- cursor. Linux Home/End (and MacBook Fn+Left/Right, which emits home/end with
-- flags.fn = true) must jump or select to start/end of the current line.
test("GUI: Home/End and Shift+Home/End jump/select to line start/end (with or without fn flag)", function()
    local cases = {
        { key = "home", flags = {},                        mods = { "cmd" },          outKey = "left",  desc = "Home" },
        { key = "home", flags = { fn = true },             mods = { "cmd" },          outKey = "left",  desc = "Fn+Left (Home)" },
        { key = "end",  flags = {},                        mods = { "cmd" },          outKey = "right", desc = "End" },
        { key = "end",  flags = { fn = true },             mods = { "cmd" },          outKey = "right", desc = "Fn+Right (End)" },
        { key = "home", flags = { shift = true },          mods = { "cmd", "shift" }, outKey = "left",  desc = "Shift+Home" },
        { key = "home", flags = { shift = true, fn = true }, mods = { "cmd", "shift" }, outKey = "left", desc = "Shift+Fn+Left" },
        { key = "end",  flags = { shift = true },          mods = { "cmd", "shift" }, outKey = "right", desc = "Shift+End" },
        { key = "end",  flags = { shift = true, fn = true }, mods = { "cmd", "shift" }, outKey = "right", desc = "Shift+Fn+Right" },
    }
    for _, bid in ipairs({ GUI_CHROME, GUI_VSCODE }) do
        for _, c in ipairs(cases) do
            local res = M.routeKeyEvent(c.key, c.flags, bid)
            assertKeyMapping(
                res,
                c.mods,
                c.outKey,
                string.format(
                    "%s in %s must move/select to line start/end (macOS Home/End scroll viewport instead)",
                    c.desc, bid
                )
            )
        end
    end
end)

-- WHY: Linux uses Ctrl+Left/Right (and Ctrl+Shift+Left/Right) for word-wise
-- cursor movement and selection; macOS uses Option+Left/Right. Note macOS sets
-- flags.fn = true on arrow keys, so both fn=false and fn=true must work.
test("GUI: Ctrl+Left/Right and Ctrl+Shift+Left/Right jump/select by word", function()
    local cases = {
        { key = "left",  flags = { ctrl = true },                             mods = { "alt" },          desc = "Ctrl+Left" },
        { key = "left",  flags = { ctrl = true, fn = true },                  mods = { "alt" },          desc = "Ctrl+Left (fn)" },
        { key = "right", flags = { ctrl = true },                             mods = { "alt" },          desc = "Ctrl+Right" },
        { key = "right", flags = { ctrl = true, fn = true },                  mods = { "alt" },          desc = "Ctrl+Right (fn)" },
        { key = "left",  flags = { ctrl = true, shift = true },               mods = { "alt", "shift" }, desc = "Ctrl+Shift+Left" },
        { key = "left",  flags = { ctrl = true, shift = true, fn = true },    mods = { "alt", "shift" }, desc = "Ctrl+Shift+Left (fn)" },
        { key = "right", flags = { ctrl = true, shift = true },               mods = { "alt", "shift" }, desc = "Ctrl+Shift+Right" },
        { key = "right", flags = { ctrl = true, shift = true, fn = true },    mods = { "alt", "shift" }, desc = "Ctrl+Shift+Right (fn)" },
    }
    for _, bid in ipairs({ GUI_CHROME, GUI_VSCODE }) do
        for _, c in ipairs(cases) do
            local res = M.routeKeyEvent(c.key, c.flags, bid)
            assertKeyMapping(
                res,
                c.mods,
                c.key,
                string.format("%s in %s must map to macOS Option-word navigation", c.desc, bid)
            )
        end
    end
end)

-- WHY: Linux uses Ctrl+Backspace (delete) and Ctrl+Delete (forwarddelete) to
-- delete whole words left/right; macOS uses Option+Backspace/ForwardDelete.
test("GUI: Ctrl+delete and Ctrl+forwarddelete delete word left/right", function()
    local cases = {
        { key = "delete",        flags = { ctrl = true },            desc = "Ctrl+Backspace" },
        { key = "forwarddelete", flags = { ctrl = true },            desc = "Ctrl+ForwardDelete" },
        { key = "forwarddelete", flags = { ctrl = true, fn = true }, desc = "Ctrl+Fn+Backspace (ForwardDelete)" },
    }
    for _, bid in ipairs({ GUI_CHROME, GUI_VSCODE }) do
        for _, c in ipairs(cases) do
            local res = M.routeKeyEvent(c.key, c.flags, bid)
            assertKeyMapping(
                res,
                { "alt" },
                c.key,
                string.format("%s in %s must map to Option+%s for word deletion", c.desc, bid, c.key)
            )
        end
    end
end)

-- WHY: Certain Ctrl chords MUST stay excluded from GUI Ctrl->Cmd remapping:
--   * Ctrl+Tab / Ctrl+Shift+Tab: Chrome/Firefox/VSCode natively cycle tabs with
--     Ctrl+Tab; remapping to Cmd+Tab would hijack the macOS App Switcher!
--   * Ctrl+Space / Ctrl+Shift+Space: IDEs use Ctrl+Space for autocomplete and
--     macOS uses it for input sources; remapping to Cmd+Space would trigger Spotlight!
--   * Ctrl+Escape / Ctrl+Shift+Escape: Ctrl+Shift+Escape is the global Activity
--     Monitor hotkey.
test("GUI: Ctrl+Tab, Ctrl+Shift+Tab, Ctrl+Space, and Ctrl+Escape MUST pass through untouched (nil)", function()
    local exclusions = {
        { key = "tab",    flags = { ctrl = true },               reason = "Chrome/IDE native next-tab cycling (must NOT become Cmd+Tab App Switcher)" },
        { key = "tab",    flags = { ctrl = true, shift = true }, reason = "Chrome/IDE native prev-tab cycling (must NOT become Cmd+Shift+Tab App Switcher)" },
        { key = "space",  flags = { ctrl = true },               reason = "IDE autocomplete / input source (must NOT become Cmd+Space Spotlight)" },
        { key = "space",  flags = { ctrl = true, shift = true }, reason = "IDE parameter/type info (must NOT become Cmd+Shift+Space)" },
        { key = "escape", flags = { ctrl = true },               reason = "native Escape chord (must NOT remap)" },
        { key = "escape", flags = { ctrl = true, shift = true }, reason = "global Activity Monitor hotkey (must NOT remap)" },
    }
    for _, bid in ipairs(GUI_APPS) do
        for _, ex in ipairs(exclusions) do
            local res = M.routeKeyEvent(ex.key, ex.flags, bid)
            assertNil(
                res,
                string.format(
                    "%s+%s in %s MUST return nil: %s",
                    ex.flags.shift and "Ctrl+Shift" or "Ctrl",
                    ex.key,
                    bid,
                    ex.reason
                )
            )
        end
    end
end)

-- WHY: routeKeyEvent must NEVER intercept Cmd/Option WM hotkeys, Secure Input
-- Cmd+c/v chords, multi-modifier system shortcuts (reload, Space relay), or
-- plain unmodified keys.
test("GUI: Cmd/Option chords, multi-modifier combos, and plain keys pass through untouched", function()
    local passthroughCases = {
        -- Plain Cmd (WM / launcher / Secure Input fallback layer)
        { key = "w",      flags = { cmd = true },                          desc = "Cmd+w (launch browser)" },
        { key = "q",      flags = { cmd = true },                          desc = "Cmd+q (close window)" },
        { key = "1",      flags = { cmd = true },                          desc = "Cmd+1 (switch Space 1)" },
        { key = "c",      flags = { cmd = true },                          desc = "Cmd+c (Secure Input fallback)" },
        { key = "v",      flags = { cmd = true },                          desc = "Cmd+v (Secure Input fallback)" },
        { key = "left",   flags = { cmd = true },                          desc = "Cmd+Left (focus left)" },
        -- Option+Cmd chords
        { key = "c",      flags = { alt = true, cmd = true },              desc = "Option+Cmd+c (center window)" },
        { key = "1",      flags = { alt = true, cmd = true },              desc = "Option+Cmd+1 (move window to Space 1)" },
        { key = "q",      flags = { alt = true, cmd = true },              desc = "Option+Cmd+q (quit app)" },
        -- Multi-modifier chords involving Ctrl
        { key = "h",      flags = { ctrl = true, alt = true, cmd = true }, desc = "Ctrl+Option+Cmd+h (reload config)" },
        { key = "1",      flags = { ctrl = true, alt = true },             desc = "Ctrl+Option+1 (native Space relay)" },
        { key = "c",      flags = { ctrl = true, cmd = true },             desc = "Ctrl+Cmd+c" },
        { key = "left",   flags = { ctrl = true, alt = true },             desc = "Ctrl+Option+Left" },
        { key = "delete", flags = { ctrl = true, alt = true },             desc = "Ctrl+Option+Delete" },
        -- Plain unmodified keys
        { key = "a",      flags = {},                                      desc = "plain a" },
        { key = "left",   flags = {},                                      desc = "plain Left arrow" },
        { key = "return", flags = {},                                      desc = "plain Return" },
        { key = "tab",    flags = {},                                      desc = "plain Tab" },
        { key = "space",  flags = {},                                      desc = "plain Space" },
    }
    for _, c in ipairs(passthroughCases) do
        local res = M.routeKeyEvent(c.key, c.flags, GUI_CHROME)
        assertNil(
            res,
            string.format(
                "%s must pass through untouched (nil) so WM/system/native chords are never intercepted",
                c.desc
            )
        )
    end
end)

--------------------------------------------------------------------------------
-- 2. routeKeyEvent: Terminal protection (authentic Unix Ctrl + Ctrl+Shift+C/V)
--------------------------------------------------------------------------------

-- WHY: All 8 common macOS terminal emulators must be recognized so switching
-- terminals never silently breaks Unix SIGINT (Ctrl+C) or EOF (Ctrl+D).
test("Terminals: TERMINAL_BUNDLE_IDS recognizes all 8 supported terminals and no GUI apps", function()
    assertTrue(
        type(M.TERMINAL_BUNDLE_IDS) == "table",
        "M.TERMINAL_BUNDLE_IDS must be a lookup table of terminal bundle IDs"
    )
    for _, bid in ipairs(ALL_TERMINALS) do
        assertTrue(
            M.TERMINAL_BUNDLE_IDS[bid] == true,
            string.format(
                "Terminal %s must be present in M.TERMINAL_BUNDLE_IDS to protect real Unix Ctrl signals",
                bid
            )
        )
    end
    for _, bid in ipairs(GUI_APPS) do
        assertFalse(
            M.TERMINAL_BUNDLE_IDS[bid] == true,
            string.format("GUI app %s must NOT be classified as a terminal", bid)
        )
    end
end)

-- WHY: Terminals MUST receive ALL raw Unix Ctrl sequences untouched (Ctrl+C
-- SIGINT, Ctrl+Z suspend, Ctrl+D EOF, Ctrl+R reverse-search, Ctrl+L clear,
-- Ctrl+W kill word, Ctrl+A/E line nav, Ctrl+[/]/\/punctuation, tmux/vim
-- Ctrl+digits & arrows) — expanding GUI Ctrl coverage must NEVER leak into
-- terminals.
test("Terminals: plain Ctrl shortcuts pass through untouched (nil) across all 8 terminals", function()
    local unixCtrlKeys = {}
    for _, k in ipairs(ALL_LETTERS) do unixCtrlKeys[#unixCtrlKeys + 1] = k end
    for _, k in ipairs(ALL_DIGITS) do unixCtrlKeys[#unixCtrlKeys + 1] = k end
    for _, k in ipairs(ALL_PUNCTUATION_AND_RETURN) do unixCtrlKeys[#unixCtrlKeys + 1] = k end
    for _, k in ipairs({ "tab", "space", "left", "right", "delete", "forwarddelete" }) do
        unixCtrlKeys[#unixCtrlKeys + 1] = k
    end
    for _, bid in ipairs(ALL_TERMINALS) do
        for _, key in ipairs(unixCtrlKeys) do
            local res = M.routeKeyEvent(key, { ctrl = true }, bid)
            assertNil(
                res,
                string.format(
                    "Ctrl+%s in terminal %s MUST return nil to preserve authentic Unix/shell/tmux Ctrl behavior",
                    key, bid
                )
            )
        end
    end
end)

-- WHY: Matches Linux/GNOME Terminal copy/paste (Ctrl+Shift+C / Ctrl+Shift+V),
-- letting users copy/paste cleanly without accidentally sending Ctrl+C SIGINT.
test("Terminals: Ctrl+Shift+C and Ctrl+Shift+V map to Cmd+C and Cmd+V across all 8 terminals", function()
    for _, bid in ipairs(ALL_TERMINALS) do
        local copyRes = M.routeKeyEvent("c", { ctrl = true, shift = true }, bid)
        assertKeyMapping(
            copyRes,
            { "cmd" },
            "c",
            string.format(
                "Ctrl+Shift+C in terminal %s must map to Cmd+C (Linux terminal copy without sending SIGINT)",
                bid
            )
        )
        local pasteRes = M.routeKeyEvent("v", { ctrl = true, shift = true }, bid)
        assertKeyMapping(
            pasteRes,
            { "cmd" },
            "v",
            string.format(
                "Ctrl+Shift+V in terminal %s must map to Cmd+V (Linux terminal paste)",
                bid
            )
        )
    end
end)

-- WHY: Shells (zsh/bash), tmux, and TUI editors (vim/neovim) handle Home/End
-- and non-C/V Ctrl+Shift chords natively; remapping them breaks terminal nav.
test("Terminals: Home/End and non-C/V Ctrl+Shift chords pass through untouched (nil)", function()
    local cases = {
        { key = "home",  flags = {},                          desc = "Home" },
        { key = "home",  flags = { fn = true },               desc = "Home (fn)" },
        { key = "end",   flags = {},                          desc = "End" },
        { key = "end",   flags = { fn = true },               desc = "End (fn)" },
        { key = "home",  flags = { shift = true },            desc = "Shift+Home" },
        { key = "end",   flags = { shift = true },            desc = "Shift+End" },
        { key = "t",      flags = { ctrl = true, shift = true }, desc = "Ctrl+Shift+t" },
        { key = "w",      flags = { ctrl = true, shift = true }, desc = "Ctrl+Shift+w" },
        { key = "g",      flags = { ctrl = true, shift = true }, desc = "Ctrl+Shift+g" },
        { key = "8",      flags = { ctrl = true, shift = true }, desc = "Ctrl+Shift+8" },
        { key = "/",      flags = { ctrl = true, shift = true }, desc = "Ctrl+Shift+/" },
        { key = "return", flags = { ctrl = true, shift = true }, desc = "Ctrl+Shift+Return" },
        { key = "tab",    flags = { ctrl = true, shift = true }, desc = "Ctrl+Shift+Tab" },
        { key = "left",   flags = { ctrl = true, shift = true }, desc = "Ctrl+Shift+Left" },
        { key = "right",  flags = { ctrl = true, shift = true }, desc = "Ctrl+Shift+Right" },
    }
    for _, bid in ipairs(ALL_TERMINALS) do
        for _, c in ipairs(cases) do
            local res = M.routeKeyEvent(c.key, c.flags, bid)
            assertNil(
                res,
                string.format(
                    "%s in terminal %s must pass through untouched so shell/tmux/TUI handle it natively",
                    c.desc, bid
                )
            )
        end
    end
end)

--------------------------------------------------------------------------------
-- 3. routeMouseClick: Linux Ctrl+click -> macOS Cmd+click
--------------------------------------------------------------------------------

-- WHY: Matches Linux/Windows "open link in new tab" (browsers) and "go to
-- definition" (IDEs) via pure Ctrl + left-click.
test("Mouse: pure Ctrl+left-click maps to Cmd+left-click in non-terminal GUI apps", function()
    for _, bid in ipairs(GUI_APPS) do
        local res = M.routeMouseClick({ ctrl = true }, bid)
        assertMouseMapping(
            res,
            { "cmd" },
            "left",
            string.format("Pure Ctrl+click in %s must route to Cmd+left-click (open in new tab / go-to-def)", bid)
        )
    end
end)

-- WHY: Terminal apps and tmux use mouse events and modifier clicks natively;
-- rewriting Ctrl+click inside terminals breaks terminal mouse reporting.
test("Mouse: Ctrl+left-click passes through untouched (nil) across all 8 terminals", function()
    for _, bid in ipairs(ALL_TERMINALS) do
        local res = M.routeMouseClick({ ctrl = true }, bid)
        assertNil(
            res,
            string.format("Ctrl+click in terminal %s must pass through untouched (nil)", bid)
        )
    end
end)

-- WHY: Only pure Ctrl+click should remap; clicks with extra modifiers (cmd,
-- alt, shift) or without ctrl (plain click, Cmd+drag in PaperWM) must never
-- be altered.
test("Mouse: non-Ctrl clicks and Ctrl+extra-modifier clicks pass through untouched (nil)", function()
    local cases = {
        { flags = {},                                       desc = "plain left-click" },
        { flags = { cmd = true },                           desc = "Cmd+click (PaperWM drag / native)" },
        { flags = { alt = true },                           desc = "Option+click" },
        { flags = { shift = true },                         desc = "Shift+click" },
        { flags = { ctrl = true, cmd = true },              desc = "Ctrl+Cmd+click" },
        { flags = { ctrl = true, alt = true },              desc = "Ctrl+Option+click" },
        { flags = { ctrl = true, shift = true },            desc = "Ctrl+Shift+click" },
        { flags = { ctrl = true, cmd = true, shift = true }, desc = "Ctrl+Cmd+Shift+click" },
    }
    for _, c in ipairs(cases) do
        local res = M.routeMouseClick(c.flags, GUI_CHROME)
        assertNil(
            res,
            string.format("%s in GUI app must pass through untouched (nil)", c.desc)
        )
    end
end)

-- WHY: macOS Chrome intentionally omits Linux/Windows Ctrl+scroll page zoom;
-- routing pure Ctrl+scroll up/down to PID-direct Cmd+=/Cmd+- restores Linux
-- zoom ergonomics in GUI apps while leaving terminals and multi-mod scrolls alone.
test("Mouse: pure Ctrl+scroll zooms in/out (Cmd+=/Cmd+-) in GUI apps and skips terminals", function()
    for _, bid in ipairs(GUI_APPS) do
        assertKeyMapping(
            M.routeCtrlScroll({ ctrl = true }, 3, bid),
            { "cmd" },
            "=",
            string.format("Ctrl+scroll up in %s must map to Cmd+= (zoom in)", bid)
        )
        assertKeyMapping(
            M.routeCtrlScroll({ ctrl = true }, -3, bid),
            { "cmd" },
            "-",
            string.format("Ctrl+scroll down in %s must map to Cmd+- (zoom out)", bid)
        )
    end

    for _, bid in ipairs(ALL_TERMINALS) do
        assertNil(
            M.routeCtrlScroll({ ctrl = true }, 3, bid),
            string.format("Ctrl+scroll up in terminal %s must pass through untouched (nil)", bid)
        )
        assertNil(
            M.routeCtrlScroll({ ctrl = true }, -3, bid),
            string.format("Ctrl+scroll down in terminal %s must pass through untouched (nil)", bid)
        )
    end

    assertNil(M.routeCtrlScroll({ ctrl = true }, 0, GUI_CHROME), "Zero scroll delta must return nil")
    assertNil(M.routeCtrlScroll({}, 3, GUI_CHROME), "Plain scroll must return nil")
    assertNil(M.routeCtrlScroll({ cmd = true }, 3, GUI_CHROME), "Cmd+scroll (PaperWM) must return nil")
    assertNil(M.routeCtrlScroll({ ctrl = true, shift = true }, 3, GUI_CHROME), "Ctrl+Shift+scroll must return nil")
end)

-- WHY: On macOS 26, Mission Control strips " - Google Chrome - <Profile>" from
-- Chrome window thumbnails before middle-ellipsizing long titles, causing
-- PaperWM's Option+Cmd+1..4 moveWindowToSpace to fail on Chrome windows.
test("Mission Control: title matcher handles exact, Chrome profile-stripped, and ellipsized titles", function()
    assertTrue(
        M.missionControlTitleMatches("General Test Conversation...", "General Test Conversation..."),
        "Exact non-Chrome title must match"
    )
    assertTrue(
        M.missionControlTitleMatches("Tasks", "Tasks - Google Chrome - Work"),
        "Mission Control tab title must match Chrome window title with profile suffix"
    )
    assertTrue(
        M.missionControlTitleMatches("Google Gemini", "Google Gemini - Google Chrome"),
        "Mission Control tab title must match Chrome window title without profile suffix"
    )
    assertTrue(
        M.missionControlTitleMatches(
            "is there a way to create a sample…to a specific workspace - Docs",
            "is there a way to create a sample url that opens a new chat already set to a specific workspace - Docs - Google Chrome - Work"
        ),
        "Ellipsized Mission Control title must match stripped long Chrome title"
    )
    assertTrue(
        M.missionControlTitleMatches(
            "Keyboard Checker | The best online keyboard tester",
            "Keyboard Checker | The best online keyboard tester - High memory usage - 1.2 GB - Google Chrome - Work"
        ),
        "Mission Control title must match Chrome title with transient High memory usage suffix"
    )
    assertFalse(
        M.missionControlTitleMatches("Tasks", "Calendar - Google Chrome - Work"),
        "Different Chrome tab title must NOT match"
    )
    assertFalse(
        M.missionControlTitleMatches("", "Tasks - Google Chrome - Work"),
        "Empty Mission Control candidate must NOT match"
    )
end)

-- WHY: Zero-Mission-Control Option+Cmd+1..4 Space moves grab a safe point on
-- the window's titlebar (above traffic lights on tab-in-titlebar apps like
-- Chrome/Electron, or right of the zoom button on native macOS apps), always
-- clamped inside the visible screen frame and below the 4px resize border.
test("Titlebar grab point: computes safe on-screen grab points for Chrome and native apps", function()
    local screen = { x = 0, y = 30, w = 5120, h = 1410 }

    -- Chrome / Electron: traffic lights sit 12px below top edge -> grab above lights
    local chromeWin = { x = 1500, y = 38, w = 1678, h = 1394 }
    local chromeClose = { x = 1512, y = 50, w = 16, h = 16 }
    local chromeZoom  = { x = 1558, y = 50, w = 16, h = 16 }
    local pts = M.computeTitlebarGrabPoints(chromeWin, screen, chromeClose, chromeZoom)
    assertTrue(#pts >= 2, "Chrome window must produce multiple fallback grab points")
    assertTrue(pts[1].y >= chromeWin.y + 5 and pts[1].y < chromeClose.y, "Chrome primary grab must sit in solid strip above traffic lights")
    assertTrue(pts[1].x >= chromeClose.x and pts[1].x <= chromeZoom.x + chromeZoom.w, "Chrome primary grab X must align over traffic lights (never over tabs)")

    -- Native macOS app (e.g. Terminal/Notes): traffic lights sit 6px below top -> grab right of zoom button
    local nativeWin = { x = 200, y = 38, w = 1000, h = 1394 }
    local nativeClose = { x = 212, y = 44, w = 14, h = 14 }
    local nativeZoom  = { x = 252, y = 44, w = 14, h = 14 }
    local npts = M.computeTitlebarGrabPoints(nativeWin, screen, nativeClose, nativeZoom)
    assertTrue(#npts >= 1, "Native window must produce grab points")
    assertTrue(npts[1].x > nativeZoom.x + nativeZoom.w, "Native primary grab must sit right of the green zoom button")

    -- Partially off-screen left window: grab points must still stay inside visible screen
    local offWin = { x = -400, y = 38, w = 1678, h = 1394 }
    local opts = M.computeTitlebarGrabPoints(offWin, screen, nil, nil)
    assertTrue(#opts >= 1, "Partially off-screen window must still produce a visible grab point")
    assertTrue(opts[1].x >= screen.x + 12 and opts[1].x < offWin.x + offWin.w, "Grab point must stay inside both screen and window")
end)

--------------------------------------------------------------------------------
-- 4. LeftCmdTapTracker state machine: solo Left Cmd tap -> Mission Control
--------------------------------------------------------------------------------

-- WHY: Mirrors tapping the Linux Super key alone to open GNOME Overview /
-- macOS Mission Control without breaking any Cmd+<key> or Cmd+drag chords.
test("LeftCmdTapTracker: quick solo Left Cmd tap within timeout fires Mission Control", function()
    local tracker = M.newLeftCmdTapTracker(0.25)
    assertFalse(
        tracker:onFlagsChanged({ cmd = true }, 100.00),
        "Pressing Left Cmd must NOT fire immediately (wait for clean release)"
    )
    assertTrue(
        tracker:onFlagsChanged({}, 100.12),
        "Releasing solo Left Cmd within 0.25s with no other input must return true (toggle Mission Control)"
    )

    -- Also check just inside the 0.25s boundary
    assertFalse(tracker:onFlagsChanged({ cmd = true }, 200.00), "Press must not fire")
    assertTrue(
        tracker:onFlagsChanged({}, 200.24),
        "Solo Left Cmd tap at 240ms (< 250ms timeout) must still fire"
    )
end)

-- WHY: Holding Left Cmd while pausing or thinking must NOT unexpectedly pop
-- open Mission Control when the user releases Cmd.
test("LeftCmdTapTracker: holding Left Cmd past timeout cancels tap", function()
    local tracker = M.newLeftCmdTapTracker(0.25)
    assertFalse(tracker:onFlagsChanged({ cmd = true }, 10.00), "Press must not fire")
    assertFalse(
        tracker:onFlagsChanged({}, 10.30),
        "Holding Left Cmd longer than 250ms must cancel solo tap so pausing while thinking never triggers Mission Control"
    )
end)

-- WHY: Every Cmd+<key> hotkey (Cmd+w, Cmd+1, Cmd+r) and Cmd+drag/scroll
-- PaperWM gesture holds Left Cmd; any key or mouse input MUST cancel the tap.
test("LeftCmdTapTracker: keypress or mouse drag (:onOtherInput) during hold cancels tap", function()
    local tracker = M.newLeftCmdTapTracker(0.25)

    -- Scenario A: quick Cmd+<key> chord (e.g. Cmd+w)
    assertFalse(tracker:onFlagsChanged({ cmd = true }, 10.00), "Press must not fire")
    tracker:onOtherInput()
    assertFalse(
        tracker:onFlagsChanged({}, 10.08),
        "Keypress during Left Cmd hold (e.g. Cmd+w) must cancel solo tap"
    )

    -- Scenario B: quick Cmd+drag / Cmd+scroll in PaperWM
    assertFalse(tracker:onFlagsChanged({ cmd = true }, 20.00), "Press must not fire")
    tracker:onOtherInput()
    tracker:onOtherInput()
    assertFalse(
        tracker:onFlagsChanged({}, 20.10),
        "Mouse click/drag during Left Cmd hold must cancel solo tap"
    )
end)

-- WHY: Multi-modifier chords (Option+Cmd+1..4, Cmd+Shift+arrows, Ctrl+Option+Cmd+h)
-- must NEVER misfire Mission Control even when pressed and released rapidly.
test("LeftCmdTapTracker: combining Left Cmd with any other modifier cancels tap", function()
    local tracker = M.newLeftCmdTapTracker(0.25)

    -- Cmd pressed, then Option added, then Cmd released before Option
    assertFalse(tracker:onFlagsChanged({ cmd = true }, 10.00), "Cmd press must not fire")
    assertFalse(tracker:onFlagsChanged({ cmd = true, alt = true }, 10.05), "Adding Option must not fire")
    assertFalse(tracker:onFlagsChanged({ alt = true }, 10.08), "Releasing Cmd while Option held must not fire")
    assertFalse(tracker:onFlagsChanged({}, 10.10), "Releasing Option must not fire")

    -- Cmd pressed, Shift tapped and released while Cmd still held, then Cmd released
    assertFalse(tracker:onFlagsChanged({ cmd = true }, 20.00), "Cmd press must not fire")
    assertFalse(tracker:onFlagsChanged({ cmd = true, shift = true }, 20.04), "Adding Shift must not fire")
    assertFalse(tracker:onFlagsChanged({ cmd = true }, 20.08), "Releasing Shift must not fire")
    assertFalse(
        tracker:onFlagsChanged({}, 20.12),
        "Releasing Cmd after Shift was pressed during the same hold MUST stay cancelled"
    )

    -- Option already held before Cmd pressed (Cmd released first)
    assertFalse(tracker:onFlagsChanged({ alt = true }, 30.00), "Option press must not fire")
    assertFalse(tracker:onFlagsChanged({ alt = true, cmd = true }, 30.04), "Adding Cmd to Option must not fire")
    assertFalse(tracker:onFlagsChanged({ alt = true }, 30.08), "Releasing Cmd must not fire")
    assertFalse(tracker:onFlagsChanged({}, 30.10), "Releasing Option must not fire")

    -- Option already held before Cmd pressed (Option released BEFORE Cmd)
    assertFalse(tracker:onFlagsChanged({ alt = true }, 40.00), "Option press must not fire")
    assertFalse(tracker:onFlagsChanged({ alt = true, cmd = true }, 40.04), "Adding Cmd to Option must not fire")
    assertFalse(tracker:onFlagsChanged({ cmd = true }, 40.08), "Releasing Option while Cmd still held must not fire")
    assertFalse(
        tracker:onFlagsChanged({}, 40.12),
        "Releasing Cmd last after an Option+Cmd chord MUST stay cancelled"
    )
end)

-- WHY: State must cleanly reset after cancelled/timed-out holds so one Cmd+w
-- or long hold does not poison subsequent solo Left Cmd taps.
test("LeftCmdTapTracker: re-arms cleanly after cancellations and ignores spurious releases", function()
    local tracker = M.newLeftCmdTapTracker(0.25)

    -- Spurious release with no prior press
    assertFalse(tracker:onFlagsChanged({}, 1.00), "Release without prior press must return false")

    -- Cancelled by input, then followed by a valid solo tap
    assertFalse(tracker:onFlagsChanged({ cmd = true }, 10.00), "Press must not fire")
    tracker:onOtherInput()
    assertFalse(tracker:onFlagsChanged({}, 10.05), "Cancelled tap must not fire")
    assertFalse(tracker:onFlagsChanged({ cmd = true }, 11.00), "Next press must not fire")
    assertTrue(
        tracker:onFlagsChanged({}, 11.10),
        "Tracker must re-arm cleanly after a cancelled chord so subsequent solo taps fire"
    )

    -- Timed out hold, then followed by a valid solo tap
    assertFalse(tracker:onFlagsChanged({ cmd = true }, 20.00), "Press must not fire")
    assertFalse(tracker:onFlagsChanged({}, 20.50), "Timed-out hold must not fire")
    assertFalse(tracker:onFlagsChanged({ cmd = true }, 21.00), "Next press must not fire")
    assertTrue(
        tracker:onFlagsChanged({}, 21.10),
        "Tracker must re-arm cleanly after a timed-out hold"
    )
end)

--------------------------------------------------------------------------------
-- 5. Keymap safety invariants: Secure Input fallback, immutability, zero collisions
--------------------------------------------------------------------------------

-- WHY: macOS blocks hs.eventtap inside Secure Input contexts (password prompts,
-- sudo, hardened terminals), disabling Ctrl+c/Ctrl+v remapping there. Keeping
-- bare Cmd+c and Cmd+v unbound globally guarantees a native copy/paste fallback.
-- DO NOT bind bare Cmd+c or Cmd+v without explicitly asking the user first!
test("Secure Input invariant: bare Cmd+c and Cmd+v MUST remain unclaimed globally", function()
    local forbidden = {
        ["cmd+c"] = true,
        ["cmd+v"] = true,
    }
    local merged = M.buildPaperWMHotkeys(makeMockPaperWMDefaults())

    local function checkTable(tbl, label)
        for action, binding in pairs(tbl) do
            if type(binding) == "table" and binding[1] and binding[2] then
                local combo = canonicalCombo(binding[1], binding[2])
                assertFalse(
                    forbidden[combo] == true,
                    string.format(
                        "%s.%s claims bare %s! macOS disables hs.eventtap in Secure Input password fields & hardened terminals, so bare Cmd+c/Cmd+v MUST stay free as a native copy/paste fallback (ask the user before changing).",
                        label, action, combo
                    )
                )
            end
        end
    end

    checkTable(M.PAPERWM_HOTKEYS, "PAPERWM_HOTKEYS")
    checkTable(M.GLOBAL_HOTKEYS, "GLOBAL_HOTKEYS")
    checkTable(merged, "buildPaperWMHotkeys(defaults)")

    assertTrue(
        type(merged.center_window) == "table",
        "center_window must remain bound on Option+Cmd+c (not bare Cmd+c)"
    )
    assertEqual(
        canonicalCombo(merged.center_window[1], merged.center_window[2]),
        "alt+cmd+c",
        "center_window must stay on Option+Cmd+c so bare Cmd+c remains free for Secure Input fallback"
    )
end)

-- WHY: Mutating PaperWM.default_hotkeys breaks idempotent reloads; dropping
-- switch_space_1..5 (via `false`) ensures PaperWM's Mission-Control switcher
-- never competes with native direct Cmd+1..5 Space switching.
test("buildPaperWMHotkeys: returns a new table (never mutates defaults) and clears switch_space_1..5", function()
    local defaults = makeMockPaperWMDefaults()

    -- Snapshot original defaults so we can prove zero mutation
    local snapshot = {}
    local origCount = 0
    for action, binding in pairs(defaults) do
        origCount = origCount + 1
        snapshot[action] = canonicalCombo(binding[1], binding[2])
    end

    local merged = M.buildPaperWMHotkeys(defaults)

    assertTrue(
        type(merged) == "table" and merged ~= defaults,
        "buildPaperWMHotkeys must return a brand-new table instead of mutating its input"
    )

    local afterCount = 0
    for action, binding in pairs(defaults) do
        afterCount = afterCount + 1
        assertEqual(
            canonicalCombo(binding[1], binding[2]),
            snapshot[action],
            string.format("buildPaperWMHotkeys mutated defaultHotkeys.%s", action)
        )
    end
    assertEqual(afterCount, origCount, "buildPaperWMHotkeys added or removed keys on defaultHotkeys")

    for i = 1, 5 do
        local action = "switch_space_" .. tostring(i)
        assertNil(
            merged[action],
            string.format(
                "PaperWM %s must be nil (dropped via false) so native direct Cmd+%d Space switching handles it cleanly without Mission Control flash",
                action, i
            )
        )
    end
end)

-- WHY: Duplicate Carbon global hotkeys cause Hammerspoon to silently disable
-- the earlier binding ("Disabled previous hotkey"), breaking window management
-- or app launchers with no obvious user feedback.
test("Keymap integrity: ZERO duplicate (mods, key) collisions across PaperWM + GLOBAL_HOTKEYS", function()
    local merged = M.buildPaperWMHotkeys(makeMockPaperWMDefaults())
    local seen = {}

    local function registerAll(tbl, source)
        for action, binding in pairs(tbl) do
            if type(binding) == "table" and binding[1] and binding[2] then
                local combo = canonicalCombo(binding[1], binding[2])
                local owner = source .. "." .. action
                if seen[combo] then
                    fail(string.format(
                        "Global hotkey collision on '%s': both %s and %s claim the same chord! Duplicate global hotkeys silently disable the earlier binding in Hammerspoon.",
                        combo, seen[combo], owner
                    ))
                end
                seen[combo] = owner
            end
        end
    end

    registerAll(merged, "PaperWM")
    registerAll(M.GLOBAL_HOTKEYS, "Global")
end)

-- WHY: Encodes the user's Linux-aligned Super-key WM & launcher layout:
--   - Cmd acts as Linux Super for window focus/swap/width/float, Spaces 1..4,
--     app launchers, fuzzy switcher, and close-window (Cmd+q closes ONE window,
--     while Option+Cmd+q is the explicit Quit App escape hatch).
test("Keymap intent: core Linux-ergonomic PaperWM and global hotkeys match user contract", function()
    local merged = M.buildPaperWMHotkeys(makeMockPaperWMDefaults())

    local expectedPaperWM = {
        focus_left          = "cmd+left",
        focus_right         = "cmd+right",
        focus_up            = "cmd+up",
        focus_down          = "cmd+down",
        swap_left           = "cmd+shift+left",
        swap_right          = "cmd+shift+right",
        swap_up             = "cmd+shift+up",
        swap_down           = "cmd+shift+down",
        cycle_width         = "cmd+r",
        reverse_cycle_width = "cmd+shift+r",
        full_width          = "cmd+f",
        slurp_in            = "cmd+i",
        barf_out            = "cmd+o",
        increase_width      = "cmd+=",
        decrease_width      = "cmd+-",
        toggle_floating     = "cmd+shift+escape",
        center_window       = "alt+cmd+c",
        move_window_1       = "alt+cmd+1",
        move_window_2       = "alt+cmd+2",
        move_window_3       = "alt+cmd+3",
        move_window_4       = "alt+cmd+4",
        move_window_5       = "alt+cmd+5",
    }

    for action, expectedCombo in pairs(expectedPaperWM) do
        local binding = merged[action]
        assertTrue(
            type(binding) == "table" and binding[1] and binding[2],
            string.format("PaperWM.%s must be bound to %s", action, expectedCombo)
        )
        assertEqual(
            canonicalCombo(binding[1], binding[2]),
            expectedCombo,
            string.format("PaperWM.%s must match Linux Super-key WM contract", action)
        )
    end

    local expectedGlobal = {
        space_1          = "cmd+1",
        space_2          = "cmd+2",
        space_3          = "cmd+3",
        space_4          = "cmd+4",
        space_5          = "cmd+5",
        launch_browser   = "cmd+w",
        launch_terminal  = "cmd+t",
        launch_finder    = "cmd+e",
        window_switcher  = "cmd+s",
        close_window     = "cmd+q",
        quit_app         = "alt+cmd+q",
        lock_screen      = "cmd+l",
        activity_monitor = "ctrl+shift+escape",
        reload_config    = "alt+cmd+ctrl+h",
    }

    for action, expectedCombo in pairs(expectedGlobal) do
        local binding = M.GLOBAL_HOTKEYS[action]
        assertTrue(
            type(binding) == "table" and binding[1] and binding[2],
            string.format("GLOBAL_HOTKEYS.%s must be bound to %s", action, expectedCombo)
        )
        assertEqual(
            canonicalCombo(binding[1], binding[2]),
            expectedCombo,
            string.format("GLOBAL_HOTKEYS.%s must match Linux Super-key launcher/OS contract", action)
        )
    end
end)

--------------------------------------------------------------------------------
-- 6. Explicit user-approved PaperWM UX behavioral invariants
--------------------------------------------------------------------------------

-- WHY: User deliberately moved PaperWM mouse drag & horizontal scroll from
-- two-key Option+Cmd to single-key Cmd (matching Linux Super+drag/scroll
-- ergonomics for external mouse / docked use).
test("PaperWM UX: drag_window and scroll_window use single-modifier Cmd", function()
    assertTrue(
        type(M.PAPERWM_SETTINGS) == "table",
        "M.PAPERWM_SETTINGS must be exported"
    )
    assertEqual(
        normalizeModList(M.PAPERWM_SETTINGS.drag_window),
        "cmd",
        "drag_window must be {'cmd'} (single-key Super+drag ergonomics; ask user before reverting to Option+Cmd)"
    )
    assertEqual(
        normalizeModList(M.PAPERWM_SETTINGS.scroll_window),
        "cmd",
        "scroll_window must be {'cmd'} (single-key Super+scroll ergonomics; ask user before reverting to Option+Cmd)"
    )
end)

-- WHY: User explicitly tested animation_duration = 0 and rejected it as
-- feeling worse/jarring compared to the smooth default (0.2s).
-- DO NOT set animation_duration to 0 without asking the user first!
test("PaperWM UX: animation_duration MUST stay non-zero (user rejected 0 as worse)", function()
    local dur = M.PAPERWM_SETTINGS and M.PAPERWM_SETTINGS.animation_duration
    assertTrue(
        type(dur) == "number" and dur > 0,
        "PAPERWM_SETTINGS.animation_duration must be > 0 (user explicitly tried 0 and rejected it as worse/jarring — do NOT set to 0 without asking the user first!)"
    )
end)

-- WHY: Bare middle/right-drag works anywhere by default, but 3D/CAD windows
-- matching TITLEBAR_ONLY_DRAG_RULES must restrict bare drags to the titlebar
-- so in-app 3D orbiting stays native.
test("Mouse: isTitlebarOnlyDragWindow matches default Chrome webviz rule and custom rules cleanly", function()
    assertTrue(
        M.isTitlebarOnlyDragWindow("com.google.Chrome", "WebViz - Scene 3D - Google Chrome"),
        "Chrome tab containing 'webviz' (case-insensitive) must restrict bare drags to titlebar"
    )
    assertTrue(
        M.isTitlebarOnlyDragWindow("com.google.Chrome", "playback?layout=webviz - Google Chrome"),
        "Chrome tab containing lowercase 'webviz' must match"
    )
    assertFalse(
        M.isTitlebarOnlyDragWindow("com.google.Chrome", "GitHub - nix-config - Google Chrome"),
        "Normal Chrome tab without 'webviz' must keep anywhere-on-window drag"
    )
    assertFalse(
        M.isTitlebarOnlyDragWindow("com.apple.Terminal", "webviz logs"),
        "Non-Chrome app must not match Chrome-scoped webviz rule"
    )

    local customRules = {
        { bundleID = "org.blenderfoundation.blender" },
        { titleContains = "onshape" },
        {}, -- empty rule must never match everything
    }
    assertTrue(
        M.isTitlebarOnlyDragWindow("org.blenderfoundation.blender", "Untitled", customRules),
        "bundleID-only rule must match any window of that app"
    )
    assertTrue(
        M.isTitlebarOnlyDragWindow("com.apple.Safari", "Bracket Assembly - Onshape", customRules),
        "titleContains-only rule must match case-insensitively across apps"
    )
    assertFalse(
        M.isTitlebarOnlyDragWindow("com.apple.Finder", "Documents", customRules),
        "Unmatched window must return false (and empty rule must be ignored)"
    )
end)

--------------------------------------------------------------------------------
-- Summary
--------------------------------------------------------------------------------

local total = passed + failed
print(string.format("\nSummary: %d passed, %d failed, %d total", passed, failed, total))

if failed > 0 then
    error(string.format("%d of %d contract test(s) failed", failed, total), 0)
end
