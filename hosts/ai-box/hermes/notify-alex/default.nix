# notify-alex: automated posts to the Discord home channel, and their layout (./notify_alex.py).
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
    default = pkgs.writers.writePython3Bin "notify-alex" {
      flakeIgnore = [ "E501" ]; # clashes with black's formatting
    } (builtins.readFile ./notify_alex.py);
  };

  config = {
    services.hermes-agent.extraPackages = [ config.aiBox.notifyAlex ];
    # For the web apps that tell people something (lab-agents' tell_command).
    systemd.services.ai-box-apps-runner.path = [ config.aiBox.notifyAlex ];
  };
}
