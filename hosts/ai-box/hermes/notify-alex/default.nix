# notify-alex: automated posts to the Discord home channel, and their layout (./notify-alex.sh).
{
  config,
  lib,
  pkgs,
  ...
}:
{
  options.aiBox.notifyAlex = lib.mkOption {
    type = lib.types.package;
    internal = true;
    readOnly = true;
    default = pkgs.writeShellApplication {
      name = "notify-alex";
      runtimeInputs = with pkgs; [
        coreutils
        gnugrep
        util-linux # getopt
      ];
      text = builtins.readFile ./notify-alex.sh;
    };
  };

  config = {
    services.hermes-agent.extraPackages = [ config.aiBox.notifyAlex ];
    # For the web apps that tell people something (lab-agents' tell_command).
    systemd.services.ai-box-apps-runner.path = [ config.aiBox.notifyAlex ];
  };
}
