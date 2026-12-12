# Baseline for every machine (desktop or headless): nix settings, locale,
# networking, docker, and the CLI tools I expect to find everywhere.
{ pkgs, ... }:
{
  imports = [ ./docker.nix ];

  # Some general system settings
  time.timeZone = "America/Los_Angeles";
  i18n.defaultLocale = "en_US.UTF-8";
  i18n.extraLocaleSettings = {
    LC_ALL = "en_US.UTF-8";
  };
  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    auto-optimise-store = true;
  };

  networking.networkmanager.enable = true;

  # Resolve <hostname>.local names (e.g. ai-box.local) via mDNS
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    # NixOS 26.11 writes this only when services.avahi.wideArea is on, and avahi's own default is
    # on (CVE-2024-52615); 26.05 wrote it off.
    settings.wide-area.enable-wide-area = false;
  };
  nixpkgs.config.allowUnfree = true;

  environment.systemPackages = with pkgs; [
    # CLI tools for development
    git
    git-lfs
    just
    nixfmt # For nix code formatting

    # Languages
    python3

    # CLI Applications (general)
    tree
  ];
}
