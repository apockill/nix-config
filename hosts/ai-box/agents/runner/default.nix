# The agent runner: every coding agent session on ai-box, over the Agent Client Protocol (ACP).
#
# One service holds every session: it starts the harness's own ACP server for each one
# (claude-agent-acp, `agy acp`) and serves a local API on a unix socket. `agent` is its CLI and
# the service (`agent serve`): sessions, and jobs (a session named after a title, its task file the
# first message). ./README.md says what it is and how it behaves; the API is in
# ./agent_runner/api_types.py and the CLI in `agent --help`. The code is the typed package
# ./agent_runner (one concern per module, listed in its __init__.py), on the ACP Python SDK,
# pydantic, FastAPI and uvicorn; ./tests has a test module per source module, the end-to-end
# tests against ./tests/fake_acp_agent.py, and live smoke tests that skip without a sign-in. The
# package's build runs pyrefly and the tests, so a type error or a failing test fails the
# system build.
#
# It's a user service of the agent's user, not part of the Hermes gateway, so a gateway restart
# (every switch that touches it) leaves sessions running. A switch doesn't restart it either
# (keep-old); `agent restart` applies a new runner (the service exits with 75, and systemd starts
# the current version). A restart or a boot ends the harness processes, not their sessions: the
# records stay, and the next message resumes the agent's own session (session/resume).
#
# Each vendor directory declares its harness here (aiBox.agents.runner.harnesses.<name>): command,
# environment, mode, transcript path. The runner itself knows only ACP.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.hermes-agent;
  runnerCfg = config.aiBox.agents.runner;
  state = "${cfg.stateDir}/agent-runner";
  secretsEnv = "/run/hermes-secrets/env";

  harnessesFile = pkgs.writeText "agent-runner-harnesses.json" (
    builtins.toJSON {
      default = runnerCfg.default;
      harnesses = lib.mapAttrs (_: h: {
        inherit (h)
          command
          env
          mode
          model
          transcript
          ;
        pass_env = h.passEnv;
        claude_trust_file = h.claudeTrustFile;
        compact_window_env = h.compactWindowEnv;
        steer_by_prompt = h.steerByPrompt;
      }) runnerCfg.harnesses;
      refused_env = lib.unique (lib.concatMap (h: h.refusedEnv) (lib.attrValues runnerCfg.harnesses));
      # The service runs with UMask 0077; its harnesses keep a user service's usual 0022, since
      # they write files in repositories others read (Caddy serves sites from them).
      harness_umask = "0022";
      parked_notify_seconds = runnerCfg.notifyUnansweredAfter * 60;
    }
  );

  py = pkgs.python3Packages;
  agentRunner = py.buildPythonApplication {
    pname = "agent-runner";
    version = "1";
    pyproject = true;
    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [
        ./pyproject.toml
        (lib.fileset.fileFilter (f: f.hasExt "py") ./agent_runner)
        (lib.fileset.fileFilter (f: f.hasExt "py") ./tests)
      ];
    };
    build-system = [ py.setuptools ];
    # The ACP Python SDK (agentclientprotocol/python-sdk) and the API's web stack, from nixpkgs.
    dependencies = [
      py.agent-client-protocol
      py.pydantic
      py.fastapi
      py.starlette
      py.uvicorn
      py.httpx
    ];
    nativeCheckInputs = [
      py.pytest
      pkgs.pyrefly
    ];
    # The type check (pyproject.toml's settings) and the tests are part of the build: either
    # failing fails the toplevel. The live smoke tests (tests/test_live.py) skip here: the
    # sandbox has no sign-in.
    checkPhase = ''
      runHook preCheck
      pyrefly check --progress-bar=no
      pytest -q -p no:cacheprovider tests
      runHook postCheck
    '';
    pythonImportsCheck = [ "agent_runner" ];
    makeWrapperArgs = [
      "--set-default"
      "AGENT_RUNNER_SOCKET"
      runnerCfg.socket
      "--set-default"
      "AGENT_RUNNER_STATE"
      state
      "--set-default"
      "AGENT_RUNNER_HARNESSES"
      "${harnessesFile}"
      "--set-default"
      "AGENT_RUNNER_NOTIFY"
      "notify-alex"
    ];
    meta.mainProgram = "agent";
  };

  # The service gets only the secrets its harnesses pass through (the subscription token), read from
  # the secrets file, which may not be there yet at boot: user services can't wait for
  # hermes-secrets, a system unit. It fails if one is still missing after 5 minutes.
  passEnv = lib.unique (lib.concatMap (h: h.passEnv) (lib.attrValues runnerCfg.harnesses));
  serve = pkgs.writeShellScript "agent-runner-serve" ''
    set -euo pipefail
    for _ in $(seq 60); do [ -r ${secretsEnv} ] && break; sleep 5; done
    vars=$(${pkgs.gnused}/bin/sed -nE '/^(${lib.concatStringsSep "|" passEnv})=/p' ${secretsEnv})
    set -a
    eval "$vars"
    set +a
    for v in ${toString passEnv}; do
      [ -n "''${!v:-}" ] || { echo "agent-runner: $v is missing from ${secretsEnv}" >&2; exit 1; }
    done
    exec ${agentRunner}/bin/agent serve
  '';
in
{
  options.aiBox.agents.runner = {
    package = lib.mkOption {
      type = lib.types.package;
      internal = true;
      readOnly = true;
      default = agentRunner;
      description = "The runner's CLI and service, `agent`.";
    };
    default = lib.mkOption {
      type = lib.types.str;
      default = config.aiBox.defaultProvider;
      defaultText = lib.literalExpression "config.aiBox.defaultProvider";
      description = "The harness a session gets when `start` names none.";
    };
    socket = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = "${state}/sock";
      description = "The runner's API (agent_runner/api_types.py): HTTP on a unix socket (0600), the agent's user only; from inside a session only if it was started with allow_runner.";
    };
    notifyUnansweredAfter = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = "Minutes a permission or question may wait for an answer before Alex is told (once per request).";
    };
    harnesses = lib.mkOption {
      description = "The harnesses the runner can start, one per vendor directory.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            command = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              description = "The harness's ACP server, speaking ACP on stdio.";
            };
            env = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              default = { };
            };
            passEnv = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Variables from the secrets file the harness gets (its sign-in); a session fails if one is missing.";
            };
            refusedEnv = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Variables no session may get: they'd switch it from the subscription to metered billing.";
            };
            mode = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "The mode every session is set to (session/set_mode); null keeps the harness's default.";
            };
            model = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "The model a session gets when its start names none (a full id the harness offers); null keeps the harness's own.";
            };
            transcript = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Where the harness writes a session's transcript: {session_id}, {cwd}, {cwd_slug}.";
            };
            claudeTrustFile = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Claude Code's .claude.json, where each session's folder is marked trusted.";
            };
            compactWindowEnv = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "The variable the harness reads its compaction window from; its value (from `env`, or a session's own) is in the session's record.";
            };
            steerByPrompt = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether a second session/prompt goes into the running turn, for a harness that doesn't advertise steering.";
            };
          };
        }
      );
    };
  };

  config = {
    services.hermes-agent.extraPackages = [ agentRunner ];

    aiBox.state.paths.${state} = {
      backup = "cache";
      why = "The agent runner's session records and event logs (agents/runner): the index from a session's name to the harness's own session and transcript, so a session resumes after a reboot. Transcripts themselves live with each harness (~/.claude, ~/.gemini).";
    };

    home-manager.users.${cfg.user}.systemd.user.services.agent-runner = {
      Unit = {
        Description = "The coding agents' sessions over ACP (agent serve)";
        After = [ "network-online.target" ];
        # A switch mustn't end running sessions; the new runner applies on the next start.
        X-SwitchMethod = "keep-old";
      };
      Service = {
        ExecStart = "${serve}";
        Environment = [
          "PATH=/run/wrappers/bin:/etc/profiles/per-user/${cfg.user}/bin:/run/current-system/sw/bin"
          "LANG=C.UTF-8"
          # Its cgroup is its own: a caller in it is one of its harnesses' processes (peers.py).
          "AGENT_RUNNER_OWN_CGROUP=1"
        ];
        # Its socket, records and event logs (tool outputs, file contents) are its user's only;
        # the user's group has other members (caddy). Harnesses get 0022 back (harnesses file).
        UMask = "0077";
        WorkingDirectory = cfg.stateDir;
        Restart = "on-failure";
        RestartSec = 5;
        # Stopping ends every harness (they run in the service's cgroup); sessions stay resumable.
        TimeoutStopSec = 30;
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
