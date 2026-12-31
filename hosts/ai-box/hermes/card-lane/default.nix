# Coding cards on the agent runner: ./kanban_lane.py works each kanban card assigned to `coder` as a
# runner job and waits on it without a model.
#
# Standard Hermes, used as documented:
#   - the board and its dispatcher: it starts no worker for a `coder` card (`skipped_nonspawnable`);
#     runs, taking back a claim that ran out (a failure booked), notify-subscribe
#   - the `hermes kanban` CLI: list, claim, show, context, heartbeat, comment, complete, block
# Homegrown:
#   - card-lane, a user service beside the runner's: ./kanban_lane.py, on the client of the runner's
#     package (agents-cli)
#   - aiBox.agents.cardLane.harness: the harness for coder cards
#   - the check, in its build: ./test_kanban_lane.py, its last test on Hermes's own board (the
#     dispatcher's tick included), so a Hermes release that changes what the lane relies on fails it
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.hermes-agent;
  lane = config.aiBox.agents.cardLane;
  runner = config.aiBox.agents.runner;
  hermes = "${cfg.package}/bin/hermes";
  py = pkgs.python3Packages;

  kanbanLane = py.buildPythonApplication {
    pname = "kanban-lane";
    version = "1";
    pyproject = false;
    dontUnpack = true;
    dependencies = [ runner.package ];
    nativeCheckInputs = [ py.pytest ];
    installPhase = ''
      install -D ${./kanban_lane.py} $out/bin/kanban-lane
    '';
    # The tests share agents-cli's: its stand-in agent, and the runner's service around it.
    checkPhase = ''
      mkdir tests
      cp ${inputs.agents-cli}/tests/{conftest,fake_acp_agent}.py tests
      cp ${./kanban_lane.py} tests/kanban_lane.py
      cp ${./test_kanban_lane.py} tests/test_kanban_lane.py
      AGENT_RUNNER_HERMES=${hermes} pytest -q -p no:cacheprovider tests
    '';
    makeWrapperArgs = [
      "--set-default"
      "AGENT_RUNNER_SOCKET"
      runner.socket
    ];
    meta.mainProgram = "kanban-lane";
  };

  command = [
    (lib.getExe kanbanLane)
    "--hermes"
    hermes
    "--harness"
    lane.harness
  ];
in
{
  options.aiBox.agents.cardLane = {
    harness = lib.mkOption {
      type = lib.types.enum [
        "claude"
        "antigravity"
      ];
      default = config.aiBox.agents.runner.default;
      defaultText = lib.literalExpression "config.aiBox.agents.runner.default";
      description = "The harness that works coder cards: the runner's default, on its default model.";
    };
  };

  config = {
    home-manager.users.${cfg.user}.systemd.user.services.card-lane = {
      Unit = {
        Description = "Kanban cards assigned to coder, worked on the agent runner";
        Wants = [ "agent-runner.service" ];
        After = [ "agent-runner.service" ];
        # 5 starts in 5 minutes leave it failed: RestartSec alone keeps it under the default limit.
        StartLimitIntervalSec = 300;
      };
      Service = {
        ExecStart = lib.escapeShellArgs command;
        Environment = [
          # The jobs it starts get its PATH, as they would a terminal's.
          "PATH=/run/wrappers/bin:/etc/profiles/per-user/${cfg.user}/bin:/run/current-system/sw/bin"
          "HERMES_HOME=${cfg.stateDir}/.hermes"
        ];
        # A restart takes back the cards still running; their sessions run on in the runner.
        Restart = "always";
        RestartSec = 10;
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
