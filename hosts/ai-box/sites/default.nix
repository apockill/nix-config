# Everything the web apps in /var/lib/hermes/sites (the ai-box-apps repo)
# need from the host. Each app is a directory under apps/; its instances,
# declared in the repo's namespaces/, are each served at <address>.alexthiele.io.
#
#   caddy.nix   serves each running instance on its socket in /run/sites, the
#               bus gateway, and static apps' files.
#   runner.nix  runs the repo's apps runner (tools/runner, over process-compose)
#               as the one service for the apps, and alerts Alex when an
#               instance fails (monitor.py).
#   bus.nix     the locked memory the bus's shared memory needs, for every
#               service that runs bus clients.
#   below       the state this feature keeps: the instances' state root,
#               /var/lib/hermes/sites-instances.
#
# The repo's clone, its skill and the `box` CLI are a project (../projects/sites.nix).
# Removing this directory (and its import) removes the whole feature.
{ config, ... }:
let
  # The instances' state, beside the repo checkout rather than in it.
  stateRoot = "${config.services.hermes-agent.stateDir}/sites-instances";
in
{
  imports = [
    ./bus.nix
    ./caddy.nix
    ./runner.nix
  ];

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
