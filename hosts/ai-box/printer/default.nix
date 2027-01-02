# What ai-box gives Bambuddy, the Bambu X2D's server, an app of ai-box-apps (apps/bambuddy)
# on 127.0.0.1:8070:
#   slicer.nix        the native Bambu Studio CLI behind orca-slicer-api on 127.0.0.1:3001
#   profiles/         the slicer's stock profiles, with filament templates merged as the app does
# and the X2D's access code, which the app adds the printer to Bambuddy with.
#
# Bambu Studio comes from a nixpkgs instance with the default (non-CUDA) config; unfree, it
# builds here once per bump.
{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  release = import inputs.nixpkgs {
    inherit (pkgs.stdenv.hostPlatform) system;
    # Bambu Studio's licence is AGPL plus the proprietary networking plugin it can download
    # (the slicer's sandbox has no network, so it never does).
    config.allowUnfreePredicate = pkg: lib.getName pkg == "bambu-studio";
  };
in
{
  imports = [ ./slicer.nix ];

  options.aiBox.printer = {
    slicerPort = lib.mkOption {
      type = lib.types.port;
      # Bambuddy's default Bambu Studio API URL is http://localhost:3001.
      default = 3001;
      internal = true;
      description = "The slicer API's loopback port.";
    };
  };

  config.nixpkgs.overlays = [
    (_: _: {
      inherit (release) bambu-studio;
    })
  ];

  # The printer's LAN password for MQTT, FTPS and the camera: the password field of
  # "Bambu LAN Mode Settings".
  config.aiBox.hermesSecrets = ''
    # Bambu X2D LAN access code (ai-box-apps, apps/bambuddy)
    BAMBU_X2D_ACCESS_CODE={{ op://ai-assistant/tdecu3s5ihyjpnnst3fvhqjaxa/password }}
  '';
}
