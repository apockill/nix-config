# Long-term projects the agent develops, each declared as aiBox.projects.<name> in its own file
# here. For each project this module makes:
#   1. the clone in `dir`, on activation if missing, never touched after (./clone-if-missing.sh)
#   2. its state entry (backup = git)
#   3. its skills: entries of aiBox.agents.skills (../agents) pointing into the live clone, so a
#      change on its checked-out branch reaches every agent at once
#   4. its packages, on the agent's PATH
# A project's own file keeps only what is special to it (e.g. a wrapper that runs the clone).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.hermes-agent;
  projects = config.aiBox.projects;

  cloneIfMissing = pkgs.writeShellApplication {
    name = "clone-if-missing";
    runtimeInputs = [ pkgs.git ];
    text = builtins.readFile ./clone-if-missing.sh;
  };
in
{
  imports = [
    ./sites.nix
    ./syseng-spec-dev.nix
  ];

  options.aiBox.projects = lib.mkOption {
    default = { };
    description = "Long-term projects: a clone of each repo on the box, with its skills and tools.";
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }:
        {
          options = {
            repo = lib.mkOption {
              type = lib.types.str;
              example = "github.com/apockill/syseng-spec-dev";
              description = "The repo, cloned over https.";
            };
            dir = lib.mkOption {
              type = lib.types.str;
              default = "${cfg.stateDir}/projects/${name}";
              description = "Where the clone lives.";
            };
            skills = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              default = { };
              description = "Skills every agent shares: name -> the skill's folder, relative to the clone.";
            };
            packages = lib.mkOption {
              type = lib.types.listOf lib.types.package;
              default = [ ];
              description = "Tools put on the agent's PATH.";
            };
          };
        }
      )
    );
  };

  config = {
    aiBox.state.paths = lib.mapAttrs' (
      name: p:
      lib.nameValuePair p.dir {
        backup = "git";
        inherit (p) repo;
        why = "The agent's clone of the ${name} project (aiBox.projects, hosts/ai-box/projects).";
      }
    ) projects;

    aiBox.agents.skills = lib.mkMerge (
      lib.mapAttrsToList (_: p: lib.mapAttrs (_: path: "${p.dir}/${path}") p.skills) projects
    );

    services.hermes-agent.extraPackages = lib.concatMap (p: p.packages) (lib.attrValues projects);

    # The clones are kept folders (state/persist.nix): clone only once they're mounted.
    systemd.services."home-manager-${cfg.user}".unitConfig.RequiresMountsFor = lib.mapAttrsToList (
      _: p: p.dir
    ) projects;

    home-manager.users.${cfg.user} =
      { lib, ... }:
      {
        home.activation.cloneProjects = lib.hm.dag.entryAfter [ "writeBoundary" ] (
          lib.concatMapStrings (p: ''
            run ${lib.getExe cloneIfMissing} https://${p.repo}.git ${p.dir}
          '') (lib.attrValues projects)
        );
      };
  };
}
