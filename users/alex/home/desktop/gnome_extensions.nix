{
  config,
  inputs,
  pkgs,
  lib,
  ...
}:
let
  paperwm = pkgs.gnomeExtensions.paperwm.overrideAttrs {
    version = "51.0.0";
    src = inputs.paperwm;
  };
in
{
  home.packages = with pkgs; [
    gnomeExtensions.blur-my-shell
    paperwm
    gnomeExtensions.system-monitor
    gnomeExtensions.workspace-indicator
    gnomeExtensions.auto-move-windows
  ];

  dconf.settings = {
    ### ENABLE EXTENSIONS
    "org/gnome/shell" = {
      enabled-extensions = [
        # User installed
        pkgs.gnomeExtensions.blur-my-shell.extensionUuid
        paperwm.extensionUuid

        # Came with system
        pkgs.gnomeExtensions.system-monitor.extensionUuid
        pkgs.gnomeExtensions.workspace-indicator.extensionUuid
        pkgs.gnomeExtensions.auto-move-windows.extensionUuid
      ];
      disabled-extensions = [ ];
      disable-user-extensions = false;
    };

    ### EXTENSION SETTINGS

    # Configure "Auto Move Windows" extension with specific application -> workspace pairs
    "org/gnome/shell/extensions/auto-move-windows" = {
      application-list = [
        "code.desktop:2"
        "antigravity.desktop:2"
        "spotify.desktop:4"
        "org.gnome.SystemMonitor.desktop:4"
        "insync.desktop:4"
      ];
    };

    # Add PaperWM specific settings here if needed, e.g.:
    "org/gnome/shell/extensions/paperwm" = {
      cycle-width-steps = [
        0.33
        0.5
      ];
      default-focus-mode = 0; # "Center" is 1
      show-workspace-indicator = false;
    };
    # PaperWM Keybindings
    "org/gnome/shell/extensions/paperwm/keybindings" = {
      # Take-window defaults to Super+T, which messes with my terminal cmd
      take-window = [ ];
    };
  };
}
