{
  config,
  pkgs,
  lib,
  ...
}:
let
  # nixpkgs' gnomeExtensions.paperwm tracks extensions.gnome.org, which is still on
  # v50.0.1 (GNOME <= 50), so GNOME Shell 51 marks it OUT OF DATE. Pin upstream
  # v51.0.0 (with GNOME 51 fixes) directly until EGO + nixpkgs catch up.
  paperwm = pkgs.stdenvNoCC.mkDerivation rec {
    pname = "gnome-shell-extension-paperwm";
    version = "51.0.0";

    src = pkgs.fetchFromGitHub {
      owner = "paperwm";
      repo = "PaperWM";
      tag = "v${version}";
      hash = "sha256-m01roFOC/iGHWlKer6X/Qn+MWDl6NJ1YG0KPz3IiqH4=";
    };

    nativeBuildInputs = [ pkgs.glib ];

    dontConfigure = true;

    buildPhase = ''
      runHook preBuild
      glib-compile-schemas schemas
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      dest=$out/share/gnome-shell/extensions/${passthru.extensionUuid}
      mkdir -p "$dest"
      cp -r *.js *.ui config resources schemas metadata.json stylesheet.css LICENSE "$dest/"
      rm -f "$dest/schemas/Makefile"
      runHook postInstall
    '';

    passthru = {
      extensionPortalSlug = "paperwm";
      extensionUuid = "paperwm@paperwm.github.com";
    };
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
