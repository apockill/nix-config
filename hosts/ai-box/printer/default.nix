# The Bambu X2D's services on ai-box (the lab-printer node in ai-box-apps wraps them):
#   bambuddy.nix      Bambuddy on 127.0.0.1:8070, and bambuddy.alexthiele.io for lab-printer's frame
#   slicer.nix        the native Bambu Studio CLI behind orca-slicer-api on 127.0.0.1:3001
#   profiles/         the slicer's stock profiles, with filament templates merged as the app does
#   printer-add/      adds the X2D to Bambuddy, with its access code from 1Password
#   maintenance/      the X2D's maintenance tasks in Bambuddy: what, how often, and the guide
#
# Bambuddy and Bambu Studio come from a nixpkgs instance with the default (non-CUDA) config, so
# they match cache.nixos.org (Bambu Studio, unfree, still builds here once per bump).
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
    ./bambuddy.nix
    ./slicer.nix
    ./printer-add
    ./maintenance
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
      # 1.3.1 slices every filament onto one nozzle of the X2D. maziggy/bambuddy#3270 (backend
      # only; slicer side in ./orca-slicer-api.nix) fixes it; drop once nixpkgs has 1.4.0+.
      bambuddy = release.bambuddy.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [
          (pkgs.fetchpatch {
            name = "bambuddy-3270-dual-nozzle-filament-map.patch";
            url = "https://github.com/maziggy/bambuddy/compare/f3ae6fdd5755abd4e81dfa6cefcd9fbc0d7a2167...6a42125c3fcc995faead661066d88c9350cad852.diff";
            hash = "sha256-QiImiX0oiopZMpo1DvHvFD4I/i0gkdsPKD432jYBPoQ=";
          })
        ];
      });
    })
  ];
}
