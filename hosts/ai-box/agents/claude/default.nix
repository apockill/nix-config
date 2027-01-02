# Claude (Anthropic): everything specific to Claude Code on ai-box.
#   claude-code.nix  the claude CLI (current release), config in ~/.claude
#   acp.nix          claude-agent-acp, Claude Code as an ACP server for the agent runner
#   (here)           user settings, the links to the shared AGENTS.md and skills, the runner's
#                    harness "claude"
{ config, pkgs, ... }:
let
  cfg = config.services.hermes-agent;
  claudeDir = "${cfg.stateDir}/.claude";
  acp = pkgs.callPackage ./acp.nix { claude = config.aiBox.agents.claude.cli; };
in
{
  imports = [
    ./claude-code.nix
    ./skew.nix # claude-agent-acp's SDK and the CLI must be the same Claude Code release
  ];

  aiBox.agents.claude.acp = acp;
  services.hermes-agent.extraPackages = [ acp ];

  # Every claude here keeps its config in ~/.claude (CLAUDE_CONFIG_DIR, ./claude-code.nix), its
  # .claude.json included, so there's no ~/.claude.json to keep.
  aiBox.state.paths.${claudeDir} = {
    backup = "restic";
    why = "Claude Code (agents/claude): session transcripts (kept forever; the agent runner points at them), prompt history, settings and .claude.json (folder trust, onboarding).";
  };

  # Sessions through the runner (../runner): Claude Code's own binary, on the subscription token.
  aiBox.agents.runner.harnesses.claude = {
    command = [ "${acp}/bin/claude-agent-acp" ];
    env = {
      CLAUDE_CONFIG_DIR = claudeDir;
      CLAUDE_CODE_EXECUTABLE = "${config.aiBox.agents.claude.cli}/bin/claude";
    };
    # No compaction window by default: Claude Code's own, near the model's full window. Prefer
    # quality until numbers show a quota problem. A caller can set one per session
    # (--env CLAUDE_CODE_AUTO_COMPACT_WINDOW=...), and the session records it.
    compactWindowEnv = "CLAUDE_CODE_AUTO_COMPACT_WINDOW";
    # The token is inference-only (no `user:mcp_servers` scope), so sessions load none of the account's
    # connectors (Gmail, Calendar, Drive).
    passEnv = [ "CLAUDE_CODE_OAUTH_TOKEN" ];
    # Each would move the session off the subscription: to metered API billing (a key or token),
    # to Bedrock, Vertex or Foundry, or to another endpoint.
    refusedEnv = [
      "ANTHROPIC_API_KEY"
      "ANTHROPIC_AUTH_TOKEN"
      "ANTHROPIC_BASE_URL"
      "CLAUDE_CODE_USE_BEDROCK"
      "CLAUDE_CODE_USE_VERTEX"
      "CLAUDE_CODE_USE_FOUNDRY"
    ];
    transcript = "${claudeDir}/projects/{cwd_slug}/{session_id}.jsonl";
    # In a folder never trusted, the SDK route ignores the project's allow rules.
    claudeTrustFile = "${claudeDir}/.claude.json";
  };

  # At user level Claude Code reads only its own CLAUDE.md, and skills only from .claude/skills:
  # these links give it the shared ones. Measured on 2026-11-18 (claude 2.1.326, the CLI and
  # claude-agent-acp, the API requests themselves): the linked file reaches the model once, in
  # a repo with only AGENTS.md, with a CLAUDE.md importing @AGENTS.md, and with neither; a repo's
  # AGENTS.md reaches it once too, never twice. Claude reading a bare AGENTS.md depends on the
  # account's state (this account's config does, a fresh one didn't); `@AGENTS.md` in a CLAUDE.md
  # works either way.
  aiBox.agents.links = {
    "${claudeDir}/CLAUDE.md" = config.aiBox.agents.instructions;
    "${claudeDir}/skills" = config.aiBox.agents.skillsDir;
  };

  home-manager.users.${cfg.user} =
    { lib, pkgs, ... }:
    {
      # Claude Code writes to its settings, so this is a writable copy rather
      # than a home-manager link. Local changes last until the next activation.
      home.activation.claudeSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run install -D -m 0640 ${
          pkgs.writeText "claude-settings.json" (
            builtins.toJSON {
              theme = "dark";
              # Alex: Opus always at high effort (medium is the Claude Code default).
              effortLevel = "high";
              env.CLAUDE_CODE_EFFORT_LEVEL = "high";
              # Keep session transcripts (Claude Code deletes them after 30 days by default).
              cleanupPeriodDays = 36500; # 100 years; there is no "never"
              # Read by auto mode's classifier, which took chained robot moves for "Destructive or
              # Unwanted Actions" and left a job standing (2027-01-01). Each claim about the lab's
              # apps has to stay true of them (projects/sites: apps/motion, apps/arm).
              autoMode.allow = [
                "$defaults" # keep the built-in exceptions; without it this list replaces them
                (lib.concatStringsSep " " [
                  "Moving the lab's robot arm and gripper, using its cameras and lights, and opening or closing the 3D printer's door with the arm, through the lab's own commands (`box lab-*`), run directly or from a script the job wrote that only calls them, is routine when the job's task calls for it, also several moves in one command."
                  "`lab-motion` plans its moves clear of everything it knows of, except what a move names as meant to be touched; `lab-arm` refuses moves past its limits, or while someone else holds it."
                  "Not covered: starting, resuming or clearing prints, overriding a refusal of the lab's apps, or going around them."
                ])
              ];
            }
          )
        } "$HOME/.claude/settings.json"
      '';
    };
}
