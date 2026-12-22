# The syseng spec toolkit (github.com/apockill/syseng-spec-dev): Alex iterates
# on it, and the agent dogfoods it on other projects.
#
# - `spec` runs the clone's source, so a toolkit change is live everywhere at
#   once, with no install or upgrade step. Agents and the toolkit's Claude
#   Code hooks run `spec` from the PATH on most tool calls, so it's plain
#   Python rather than a Nix build per call.
# - The skill is shared from the clone (./default.nix); `spec init` links the
#   subagents from ~/.claude to it, so they're live too.
{ config, pkgs, ... }:
let
  cfg = config.services.hermes-agent;
  inherit (config.aiBox.projects.syseng-spec-dev) dir;

  # The toolkit's [project] dependencies in its pyproject.toml. A new
  # dependency there needs adding here too.
  python = pkgs.python3.withPackages (ps: [
    ps.pyyaml
    ps.pydantic
  ]);

  spec = pkgs.writeShellScriptBin "spec" ''
    if [ ! -d ${dir}/src/syseng ]; then
      echo "spec: no toolkit checkout at ${dir}" >&2
      exit 1
    fi
    PYTHONPATH="${dir}/src''${PYTHONPATH:+:$PYTHONPATH}" exec ${python}/bin/python3 -m syseng "$@"
  '';
in
{
  aiBox.projects.syseng-spec-dev = {
    repo = "github.com/apockill/syseng-spec-dev";
    skills.syseng = "src/syseng/skill";
    packages = [ spec ];
  };

  aiBox.state.paths."${cfg.stateDir}/.promptfoo" = {
    backup = "cache";
    why = "promptfoo's eval history database, written by the toolkit's prompt tests; handy to compare runs, rebuilt by running them again.";
  };
}
