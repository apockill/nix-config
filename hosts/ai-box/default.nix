# ai-box: Jetson AGX Orin that hosts AI services and the agents that use them.
#
# Agent accounts and their tooling should live alongside alex's, e.g.
# users/<agent>/default.nix imported here, so they can differ from alex's
# personal setup without touching agilite.
{ inputs, config, ... }:
{
  imports = [
    inputs.disko.nixosModules.disko
    ./disko.nix
    ./snapshots.nix
    ./llama-cpp.nix
    ./browser.nix
    ./cloudflared.nix
    ./sites
    ./state # declared state, the root wipe, and the audit
    ./backups # restic to Google Drive
    ./vector.nix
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

  # Single switch for the box's default AI provider: Hermes main chat + cron jobs,
  # agent-runner, and Sculpt builders (which follow agent-runner's default).
  # After flipping this line and running `ai-box-switch`, run `agent restart` so
  # agent-runner (which keeps old sessions alive across switches) picks up the new default.
  aiBox.defaultProvider = "claude"; # "claude" | "antigravity"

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

  # Builds share the box with services that must stay responsive: llama-server
  # keeps about 22 GB of the 61 GB resident. Nix's defaults (max-jobs = auto,
  # cores = 0) mean 12 jobs that may each use all 12 cores; one from-source C++
  # build (ninja -j12, 1-3.5 GB per compiler) filled RAM and swap. One job on
  # 4 cores caps a build at about 14 GB. The idle disk class lets any other
  # process take the disk first. The CPU: builds run in the batch class at
  # nice 5, below the services (nice 0) but never starved outright -
  # ai-box-apps' merges run every test as a Nix check (its DR-720), and in the
  # idle class any runnable process (a live app, llama-server, another agent's
  # tests) took the CPU from them entirely, so their timing tests failed (its
  # merge of 2026-12-06: the arm's reader at 24 of its 30 readings a second, a
  # bench arm's correction overshooting the desk). A nice on the `nix build`
  # client doesn't reach the daemon's builders.
  nix.settings = {
    max-jobs = 1;
    cores = 4;
  };
  nix.daemonCPUSchedPolicy = "batch";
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
