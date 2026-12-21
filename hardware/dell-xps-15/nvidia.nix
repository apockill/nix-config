{
  config,
  lib,
  pkgs,
  ...
}:
{
  # Enable OpenGL
  hardware.graphics = {
    enable = true;

    # Required for 32-bit OpenGL/Vulkan apps (Steam, Wine, etc.)
    enable32Bit = true;
  };

  # Load nvidia driver for Xorg and Wayland
  services.xserver.videoDrivers = [ "nvidia" ];

  hardware.nvidia = {
    # Modesetting is required.
    modesetting.enable = true;

    # Nvidia power management. Experimental, and can cause sleep/suspend to fail.
    # Enable this if you have graphical corruption issues or application crashes after waking
    # up from sleep. This fixes it by saving the entire VRAM memory to /tmp/ instead
    # of just the bare essentials.
    powerManagement.enable = false;

    # Fine-grained power management. Turns off GPU when not in use.
    # Experimental and only works on modern Nvidia GPUs (Turing or newer).
    powerManagement.finegrained = false;

    # Use the NVIDIA open source kernel module (not to be confused with the
    # independent third-party "nouveau" open source driver).
    # Recommended by NVIDIA and NixOS for Turing and later architectures (RTX 4070 is Ada Lovelace).
    open = true;

    # Enable the Nvidia settings menu,
    # accessible via `nvidia-settings`.
    nvidiaSettings = true;

    # Optionally, you may need to select the appropriate driver version for your specific GPU.
    package = config.boot.kernelPackages.nvidiaPackages.stable;
  };

  # Set up system76-power with the options it needs to work
  hardware.system76.power-daemon.enable = true;
  environment.systemPackages = with pkgs; [ system76-power ];

  # ignore lid switches
  # services.logind.lidSwitch = "ignore";
}
