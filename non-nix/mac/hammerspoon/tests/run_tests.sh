#!/bin/sh
# Offline runner for Hammerspoon Linux-keymap contract tests.
# Pure POSIX sh (zero bashisms). Prefers standalone Lua 5.4 / lua so it works
# headless anywhere, and falls back to Hammerspoon's built-in Lua via `hs -c`.

set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
TEST_FILE="$SCRIPT_DIR/contract_test.lua"
MODULE_FILE=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)/lib/routing.lua

if [ ! -f "$TEST_FILE" ]; then
    printf 'ERROR: test suite not found: %s\n' "$TEST_FILE" >&2
    exit 1
fi

if [ ! -f "$MODULE_FILE" ]; then
    printf 'ERROR: module under test not found: %s\n' "$MODULE_FILE" >&2
    exit 1
fi

escape_lua_str() {
    printf '%s' "$1" | sed "s/\\\\/\\\\\\\\/g; s/'/\\\\'/g"
}

if command -v lua5.4 >/dev/null 2>&1; then
    exec lua5.4 "$TEST_FILE" "$MODULE_FILE"
elif command -v lua >/dev/null 2>&1; then
    exec lua "$TEST_FILE" "$MODULE_FILE"
fi

HS_BIN=""
if [ -x /opt/homebrew/bin/hs ]; then
    HS_BIN="/opt/homebrew/bin/hs"
elif command -v hs >/dev/null 2>&1; then
    HS_BIN=$(command -v hs)
elif [ -x /Applications/Hammerspoon.app/Contents/Frameworks/hs/hs ]; then
    HS_BIN="/Applications/Hammerspoon.app/Contents/Frameworks/hs/hs"
fi

if [ -n "$HS_BIN" ]; then
    ESC_TEST=$(escape_lua_str "$TEST_FILE")
    ESC_MOD=$(escape_lua_str "$MODULE_FILE")
    exec "$HS_BIN" -c "assert(loadfile('$ESC_TEST'))('$ESC_MOD')"
fi

printf 'ERROR: no Lua runtime found (tried lua5.4, lua, /opt/homebrew/bin/hs, hs, Hammerspoon.app)\n' >&2
exit 1
