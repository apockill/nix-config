-- config.lua
-- Single declarative configuration file for the macOS Hammerspoon + PaperWM
-- setup. Edit settings here instead of digging through lib/*.lua plumbing.
--
-- Design boundary:
--   * Cmd  = OS / Window Manager / App Launcher layer (PaperWM + global hotkeys)
--   * Ctrl = In-app Linux shortcuts (terminals stay raw Unix Ctrl except Ctrl+Shift+C/V)
--   * Bare Cmd+C and Cmd+V stay unbound globally as a macOS / Secure Input fallback.

return {
    -- Number of macOS Spaces to auto-create and wire up (Cmd+1..N, Option+Cmd+1..N).
    -- Keep in sync with symbolichotkeys 118..(117+N) in non-nix/mac/macos-defaults.sh.
    workspaces = 5,

    -- PaperWM tiling & animation settings
    paperwm = {
        window_ratios = { 0.33, 0.49, 0.66 },
        window_gap = 8,
        -- Keep non-zero: 0 was tested and feels jarring compared to 0.2s.
        animation_duration = 0.2,
        drag_window = { "cmd" },
        scroll_window = { "cmd" },
        scroll_gain = 40.0,
        lift_window = { "alt", "cmd", "shift" },
        swipe_fingers = 3,
        swipe_gain = 1.0,
    },

    -- Hotkey bindings (workspace 1..N bindings are derived automatically from `workspaces`)
    hotkeys = {
        paperwm = {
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
            -- Un-collide PaperWM's upstream duplicate (refresh_windows vs cycle_height).
            refresh_windows     = { { "alt", "cmd", "shift" }, "t" },
        },
        global = {
            launch_browser   = { { "cmd" }, "w" },
            launch_terminal  = { { "cmd" }, "t" },
            launch_finder    = { { "cmd" }, "e" },
            window_switcher  = { { "cmd" }, "s" },
            close_window     = { { "cmd" }, "q" },
            quit_app         = { { "alt", "cmd" }, "q" },
            lock_screen      = { { "cmd" }, "l" },
            activity_monitor = { { "ctrl", "shift" }, "escape" },
            reload_config    = { { "ctrl", "alt", "cmd" }, "h" },
        },
    },

    -- Terminal apps where plain Ctrl stays 100% raw Unix (only Ctrl+Shift+C/V map to Cmd+C/V)
    terminals = {
        ["com.apple.Terminal"] = true,
        ["com.googlecode.iterm2"] = true,
        ["com.mitchellh.ghostty"] = true,
        ["net.kovidgoyal.kitty"] = true,
        ["org.alacritty"] = true,
        ["com.github.wez.wezterm"] = true,
        ["dev.warp.Warp-Stable"] = true,
        ["co.zeit.hyper"] = true,
    },

    -- Bare mouse drag gestures (middle-drag = slide ribbon, right-drag = lift_window)
    mouse = {
        drag_hz = 120,
        middle_drag_threshold = 8,
        right_drag_threshold = 16,
        titlebar_drag_height = 44,
        -- Windows matching any rule here restrict bare middle/right-drag to the
        -- top titlebar strip (~44px) so in-app 3D orbiting/panning stays native.
        -- Optional untracked local rules can also live in ~/.hammerspoon/local_drag_rules.lua.
        titlebar_only_drag_rules = {
            { bundleID = "com.google.Chrome", titleContains = "webviz" },
        },
    },

    -- Sloppy focus (focus follows mouse) tuning
    sloppy_focus = {
        throttle_hz = 60,
        stale_sec = 0.25,
        edge_margin = 4,
        min_visible_width = 40,
        minimize_suppress_sec = 1.0,
    },

    -- Solo Left-Cmd tap threshold for toggling expanded Mission Control
    left_cmd_tap_timeout = 0.25,
}
