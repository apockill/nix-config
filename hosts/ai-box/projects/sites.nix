# The web apps and their framework (github.com/apockill/ai-box-apps). What the
# host runs for them (Caddy, the apps runner, the bus) is in ../sites.
{ config, pkgs, ... }:
let
  inherit (config.aiBox.projects.sites) dir;

  # `box`, the apps' CLI, lives in the apps repo. It runs the box.py of
  # $BOX_SITES (a change's working tree), else of the live checkout, and tells
  # it where the live checkout is (as the apps runner does: ../sites/runner.nix).
  box = pkgs.writeShellScriptBin "box" ''
    export SITES_LIVE_CHECKOUT="''${SITES_LIVE_CHECKOUT:-${dir}}"
    exec ${pkgs.python3}/bin/python3 "''${BOX_SITES:-${dir}}/tools/box/box.py" "$@"
  '';
in
{
  aiBox.projects.sites = {
    repo = "github.com/apockill/ai-box-apps";
    skills.lab = "namespaces/lab/skill";
    packages = [ box ];
  };
}
