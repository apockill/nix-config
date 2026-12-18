# cron-session-prune: daily, deletes empty cron session rows in Hermes's state.db once a day old.
{ config, pkgs, ... }:
let
  hermes = config.services.hermes-agent;
in
{
  systemd.services.hermes-cron-session-prune = {
    description = "Delete empty Hermes cron session rows older than a day";
    after = [ "hermes-agent.service" ];
    path = [
      hermes.package
      pkgs.gawk
    ];
    environment = {
      HERMES_HOME = "${hermes.stateDir}/.hermes";
      HOME = hermes.stateDir;
    };
    serviceConfig = {
      Type = "oneshot";
      User = hermes.user;
      Group = hermes.group;
    };
    script = builtins.readFile ./prune.sh;
  };

  systemd.timers.hermes-cron-session-prune = {
    wantedBy = [ "timers.target" ];
    timerConfig.OnCalendar = "04:30";
  };
}
