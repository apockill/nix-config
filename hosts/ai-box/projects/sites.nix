# The web apps and their framework (github.com/apockill/ai-box-apps). What the
# host runs for them (Caddy, the apps runner, the bus) is in ../sites.
{ config, pkgs, ... }:
let
  inherit (config.aiBox.projects.sites) dir;

  # `box`, the apps' CLI, lives in the apps repo. It runs the box.py of
  # $BOX_SITES (a change's working tree), else of the live checkout.
  box = pkgs.writeShellScriptBin "box" ''
    exec ${pkgs.python3}/bin/python3 "''${BOX_SITES:-${dir}}/tools/box/box.py" "$@"
  '';
in
{
  aiBox.projects.sites = {
    repo = "github.com/apockill/ai-box-apps";
    dir = "${config.services.hermes-agent.stateDir}/sites";
    skills.lab = "namespaces/lab/skill";
    packages = [ box ];
  };
}
