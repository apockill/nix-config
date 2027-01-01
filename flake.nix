{
  inputs = {
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.11";
    nix-vscode-extensions = {
      url = "github:nix-community/nix-vscode-extensions";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    antigravity-nix = {
      url = "github:jacopone/antigravity-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    claude-code-nix = {
      url = "github:sadjow/claude-code-nix";
    };

    # The agent runner on ai-box: `agent`, its service and CLI (hosts/ai-box/agents/runner).
    agents-cli = {
      url = "github:apockill/agents-cli";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Jetson (ai-box) support. jetpack-nixos tracks the same NixOS release.
    jetpack-nixos = {
      url = "github:anduril/jetpack-nixos";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Declarative disk partitioning, used to install ai-box onto its NVMe
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Wipes ai-box's root on boot; declared state lives in /persist
    # (hosts/ai-box/state).
    # Its nixpkgs and home-manager inputs are only for its own tests.
    impermanence = {
      url = "github:nix-community/impermanence";
      inputs.nixpkgs.follows = "";
      inputs.home-manager.follows = "";
    };

    # Alex's agent on ai-box. Pinned to a release: upstream treats Nix as a
    # best-effort platform and main can break. Its Python/Node build follows
    # its own nixpkgs, which is what upstream tests.
    hermes-agent.url = "github:NousResearch/hermes-agent/v1.0.8";

    # PaperWM v51.0.0 for GNOME Shell 51; drop once extensions.gnome.org + nixpkgs catch up.
    paperwm = {
      url = "github:paperwm/PaperWM/v51.0.0";
      flake = false;
    };
  };

  outputs =
    { self, nixpkgs, ... }@inputs:
    let
      mkHost =
        hostDir:
        nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs; };
          modules = [ hostDir ];
        };
    in
    {
      nixosConfigurations = {
        agilite = mkHost ./hosts/agilite;
        ai-box = mkHost ./hosts/ai-box;
      };

      # The Python lint (./lint.nix), for `nix flake check` on either host's platform; ai-box's
      # system build includes it too.
      checks = nixpkgs.lib.genAttrs [ "aarch64-linux" "x86_64-linux" ] (system: {
        python-lint = nixpkgs.legacyPackages.${system}.callPackage ./lint.nix {
          inherit (inputs) agents-cli;
        };
      });

      # Firmware flash script for ai-box, run from an x86_64 machine (NVIDIA's
      # flashing tools are x86_64-only). The firmware and kernel it flashes still
      # run on the Jetson, so this variant of ai-box is cross-compiled from
      # x86_64 to aarch64. CUDA is turned off because nixpkgs can't cross-compile
      # it, and flashing doesn't need it. See hosts/ai-box/README.md.
      packages.x86_64-linux.ai-box-flash-script =
        (self.nixosConfigurations.ai-box.extendModules {
          modules = [
            {
              nixpkgs.buildPlatform = "x86_64-linux";
              hardware.nvidia-jetpack.configureCuda = false;
            }
          ];
        }).config.system.build.flashScript;
    };
}
