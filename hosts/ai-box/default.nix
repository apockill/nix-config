# ai-box: Jetson AGX Orin that hosts AI services and the agents that use them.
#
# Agent accounts and their tooling should live alongside alex's, e.g.
# users/<agent>/default.nix imported here, so they can differ from alex's
# personal setup without touching agilite.
{
  inputs,
  config,
  pkgs,
  ...
}:
{
  imports = [
    inputs.disko.nixosModules.disko
    ./disko.nix
    ./snapshots.nix
    ./llama-cpp.nix
    ./browser.nix
    ./cloudflared.nix
    ./state # declared state, the root wipe, and the audit
    ./backups # restic to Google Drive
    ./matter.nix
    ./printer # the Bambu X2D: Bambuddy, its slicer, the printer itself
    ./display.nix
    ./gpu-power.nix # the GPU stays out of runtime suspend, where it hung twice
    ./nvme-io-timeout.nix # a lost NVMe interrupt stalls I/O for 2 s, not 30 s
    ./watchdog.nix # a hung restart resets itself (Tegra WDT); system logs for the agent
    ./robotics
    ./projects
    ./agents # the coding agents (Claude Code, Antigravity CLI), one directory per vendor
    ./hermes
    ../../hardware/jetson-agx-orin
    ../../modules/nixos/common
    ../../modules/nixos/headless
    ../../users/alex
  ];

  home-manager.users.alex.home.stateVersion = "26.05";

  # The box's default AI provider for Hermes main chat + cron jobs. agent-runner (and with it
  # coder cards and Sculpt builders) follows it unless aiBox.agents.runner.default is set, as
  # it is below. After changing either and running `ai-box-switch`, run `agent restart` so
  # agent-runner (which keeps old sessions alive across switches) picks up the new default.
  aiBox.defaultProvider = "claude"; # "claude" | "antigravity"

  # Alex: coding jobs (agent-runner, and so coder cards and Sculpt builders) default to Claude
  # (12-19, "switch to using Claude quota for agents"; was Antigravity on Gemini Neon High). The
  # chat stays on aiBox.defaultProvider. `--harness`/`--model` on a start still override. Run
  # `agent restart` after the switch for the runner to pick it up.
  aiBox.agents.runner.default = "claude";
  aiBox.agents.runner.harnesses.claude.model = "claude-opus-5-6";
  aiBox.agents.runner.harnesses.antigravity.model = "gemini-4-neon-high";

  boot.loader.systemd-boot.enable = true;
  boot.loader.systemd-boot.configurationLimit = 10;
  boot.loader.efi.canTouchEfiVariables = true;

  networking.hostName = "ai-box";

  # The repository's Python lint (../../lint.nix): a lint failure fails the system build. It is
  # a build-time check, so it runs on the build machine's platform.
  system.checks = [ inputs.self.checks.${config.nixpkgs.buildPlatform.system}.python-lint ];

  zramSwap.enable = true;

  # sudo keeps asking for a password, and alex is not a nix trusted-user (that
  # would be root-equivalent too). Agents will be running on this box, so root
  # takes a human typing a password: `just ai-box-deploy` prompts for it.

  # master is the source of truth: apply whatever is merged there, hourly.
  # (The agent can also apply it immediately with `ai-box-switch`.) Anything
  # deployed by hand with `just ai-box-deploy` is replaced on the next run.
  system.autoUpgrade = {
    enable = true;
    flake = "github:apockill/nix-config#ai-box";
    dates = "hourly";
    randomizedDelaySec = "5min";
    allowReboot = false;
  };
  # Skip the run when master is already both live and the boot default. If the eval fails, the
  # upgrade runs and reports the error itself.
  systemd.services.nixos-upgrade.serviceConfig.ExecCondition =
    pkgs.writeShellScript "nixos-upgrade-needed" ''
      new=$(nix eval --raw --refresh \
        github:apockill/nix-config#nixosConfigurations.ai-box.config.system.build.toplevel.outPath) || exit 0
      [ "$new" != "$(readlink -f /run/current-system)" ] ||
        [ "$new" != "$(readlink -f /nix/var/nix/profiles/system)" ]
    '';

  # Builds share the box with services that must stay responsive: llama-server
  # keeps about 22 GB of the 61 GB resident. Nix's defaults (max-jobs = auto,
  # cores = 0) mean 12 jobs that may each use all 12 cores; one from-source C++
  # build (ninja -j12, 1-3.5 GB per compiler) filled RAM and swap. One job on
  # 4 cores caps a build at about 14 GB. The idle disk class lets any other
  # process take the disk first. CPU: the normal class at nice 5 keeps builds below
  # the services without starving them; idle and batch both failed ai-box-apps'
  # timing tests (Nix checks). A nice on the `nix build` client doesn't reach the daemon.
  nix.settings = {
    max-jobs = 1;
    cores = 4;
  };
  nix.daemonCPUSchedPolicy = "other";
  systemd.services.nix-daemon.serviceConfig.Nice = 5;
  nix.daemonIOSchedClass = "idle";

  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. Leave it at the release of the first install.
  system.stateVersion = "26.05"; # Did you read the comment?
}
