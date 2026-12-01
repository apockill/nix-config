# discord-thread: closes (archives) a Discord thread when Alex asks Hermes to, once Hermes's reply
# in it has posted: `discord-thread close <thread id>`, plus a gateway hook on agent:end
# (discord_thread.py has the details).
{ pkgs, ... }:
let
  discord-thread = pkgs.writers.writePython3Bin "discord-thread" {
    # E501 and W503 clash with black's formatting.
    flakeIgnore = [
      "E501"
      "W503"
    ];
  } (builtins.readFile ./discord_thread.py);
in
{
  services.hermes-agent = {
    extraPackages = [ discord-thread ];
    # The gateway loads hooks when it starts.
    hermesHomeFiles = {
      "hooks/discord-thread-close/HOOK.yaml" = ./hook/HOOK.yaml;
      "hooks/discord-thread-close/handler.py" = ./hook/handler.py;
    };
  };
}
