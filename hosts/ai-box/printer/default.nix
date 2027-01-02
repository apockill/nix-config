# The Bambu X2D's services on ai-box. Bambuddy itself, which they serve, is an app of
# ai-box-apps (apps/bambuddy) on 127.0.0.1:8070:
#   slicer.nix        the native Bambu Studio CLI behind orca-slicer-api on 127.0.0.1:3001
#   profiles/         the slicer's stock profiles, with filament templates merged as the app does
#   printer-add/      adds the X2D to Bambuddy, with its access code from 1Password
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
  imports = [
    ./slicer.nix
    ./printer-add
  ];

  options.aiBox.printer = {
    bambuddyPort = lib.mkOption {
      type = lib.types.port;
      default = 8070;
      internal = true;
      description = "Bambuddy's loopback port.";
    };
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
}
