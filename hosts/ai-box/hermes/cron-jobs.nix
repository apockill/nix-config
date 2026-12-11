# Declarative Hermes cron jobs in "monitor" mode.
#
#   aiBox.hermesCron.<name> = {
#     schedule = "every 5m";
#     monitorScript = ./monitor.py;  # cheap source; its output must be stable
#     prompt = "...";                # run by the cron model only when output changes
#     emoji = "💤";                  # tags the job's Discord posts
#   };
#
# The script is installed into HERMES_HOME/scripts (cron requires that), and a
# oneshot (./cron-jobs.sh) creates the job or updates it in place (a pause
# stays), so jobs live in nix-config instead of only in jobs.json.
#
# Hermes's "Cronjob Response: <name> (job_id: ...) ----" wrapper is off
# (cron.wrap_response, ./default.nix); every prompt ends with `formatting`
# instead (Alex, 12-11): a `-# <emoji> <name>` subtext line, a bold headline, bullets.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  hermes = config.services.hermes-agent;
  jobs = config.aiBox.hermesCron;
  scriptName = name: "${name}-monitor.py";
  formatting = name: job: ''

    Format a message for Alex for Discord: first the line `-# ${job.emoji} ${name}`, then a
    bold one-line headline (`**...**`), then any details as short `- ` bullets. Put each link
    on its own line inside angle brackets (`<https://...>`) so Discord doesn't unfurl it. No
    other headings, no sign-off. [SILENT] is still the whole answer, with no header.
  '';
in
{
  options.aiBox.hermesCron = lib.mkOption {
    default = { };
    description = "Hermes cron jobs in monitor mode, declared in nix-config.";
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          schedule = lib.mkOption { type = lib.types.str; };
          monitorScript = lib.mkOption { type = lib.types.path; };
          prompt = lib.mkOption { type = lib.types.str; };
          emoji = lib.mkOption {
            type = lib.types.str;
            default = "🤖";
            description = "Leads the job's Discord posts (`-# <emoji> <name>`).";
          };
          deliver = lib.mkOption {
            type = lib.types.str;
            default = "discord";
          };
          # Pinned explicitly (not left empty to follow cron.model at run time), so jobs.json
          # and `hermes cron list` show the model each job runs.
          model = lib.mkOption {
            type = lib.types.str;
            default = hermes.settings.cron.model;
            defaultText = lib.literalExpression "config.services.hermes-agent.settings.cron.model";
            description = "The model the job runs; empty follows cron.model at run time.";
          };
          provider = lib.mkOption {
            type = lib.types.str;
            default = hermes.settings.cron.model_provider;
            defaultText = lib.literalExpression "config.services.hermes-agent.settings.cron.model_provider";
            description = "The provider paired with `model`.";
          };
        };
      }
    );
  };

  config = lib.mkIf (jobs != { }) {
    services.hermes-agent.hermesHomeFiles = lib.mapAttrs' (
      name: job: lib.nameValuePair "scripts/${scriptName name}" job.monitorScript
    ) jobs;

    systemd.services = lib.mapAttrs' (
      name: job:
      lib.nameValuePair "hermes-cron-${name}" {
        description = "Declare the ${name} Hermes cron job";
        after = [ "hermes-agent.service" ];
        wantedBy = [ "multi-user.target" ];
        path = [
          pkgs.jq
          hermes.package
        ];
        environment = {
          HERMES_HOME = "${hermes.stateDir}/.hermes";
          HOME = hermes.stateDir;
          JOB = pkgs.writeText "hermes-cron-${name}.json" (
            builtins.toJSON {
              inherit name;
              prompt = job.prompt + formatting name job;
              inherit (job)
                schedule
                deliver
                model
                provider
                ;
              script = scriptName name;
            }
          );
        };
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = hermes.user;
          Group = hermes.group;
        };
        script = builtins.readFile ./cron-jobs.sh;
      }
    ) jobs;
  };
}
