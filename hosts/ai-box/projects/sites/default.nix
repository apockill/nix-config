# The web apps and their framework (github.com/apockill/ai-box-apps): the project
# (its clone, the `lab` skill, the `box` CLI) and everything the host runs for it.
# Each app is a directory under apps/; its instances, declared in the repo's
# namespaces/, are each served at <address>.alexthiele.io.
#
#   caddy.nix   serves each running instance on its socket in /run/sites, the
#               bus gateway, and static apps' files.
#   runner.nix  runs the repo's apps runner (tools/runner, over process-compose)
#               as the one service for the apps, and alerts Alex when an
#               instance fails (monitor.py).
#   bus.nix     the locked memory the bus's shared memory needs, for every
#               service that runs bus clients.
#   vector.nix  the host side of the vector app: escapepod.local, its firewall
#               ports and its Caddy proxy.
#   below       the project declaration, and the state this feature keeps: the
#               instances' state root, /var/lib/hermes/sites-instances.
#
# Removing this directory (and its import) removes the whole feature.
{ config, pkgs, ... }:
let
  inherit (config.aiBox.projects.sites) dir;

  # The instances' state, beside the repo checkout rather than in it.
  stateRoot = "${config.services.hermes-agent.stateDir}/sites-instances";

  # `box`, the apps' CLI, lives in the apps repo. It runs the box.py of
  # $BOX_SITES (a change's working tree), else of the live checkout, and tells
  # it where the live checkout is (as the apps runner does: ./runner.nix).
  box = pkgs.writeShellScriptBin "box" ''
    export SITES_LIVE_CHECKOUT="''${SITES_LIVE_CHECKOUT:-${dir}}"
    exec ${pkgs.python3}/bin/python3 "''${BOX_SITES:-${dir}}/tools/box/box.py" "$@"
  '';
in
{
  imports = [
    ./bus.nix
    ./caddy.nix
    ./runner.nix
    ./vector.nix
  ];

  aiBox.projects.sites = {
    repo = "github.com/apockill/ai-box-apps";
    skills.lab = "namespaces/lab/skill";
    packages = [ box ];
  };

  # Where `box change` puts working trees: a kept path (../../state/paths.nix).
  # Its default, beside the clone, is wiped at boot.
  home-manager.users.${config.services.hermes-agent.user}.programs.git.settings.box.worktrees =
    "${config.services.hermes-agent.stateDir}/worktrees";

  aiBox.state.paths = {
    # restic
    "${stateRoot}" = {
      backup = "restic";
      why = "The web apps' state root (ai-box-apps DR-42): one directory per app instance (databases, settings, credentials), outside the apps repo so no git clean or worktree reaches it; .trash/ holds destroyed instances' state, .runner/ which namespaces are up.";
    };
    # ephemeral
    "${stateRoot}-scratch" = {
      backup = "ephemeral";
      why = "Scratch state of apps run from working trees other than the live checkout (ai-box-apps STATE-6); fine to lose.";
    };
    # host
    "/var/lib/apps-health" = {
      backup = "host";
      why = "This box's uptime and incident history (portal Status tab).";
    };
  };
}
