{
  inputs,
  pkgs,
  config,
  ...
}:
let
  marketplace = (pkgs.extend inputs.nix-vscode-extensions.overlays.default).vscode-marketplace;

  # The Claude Code VS Code extension bundles a Linux binary that needs patchelf on NixOS.
  claudeCode = marketplace.anthropic.claude-code.overrideAttrs (old: {
    nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ pkgs.autoPatchelfHook ];
    buildInputs = (old.buildInputs or [ ]) ++ [
      pkgs.stdenv.cc.cc.lib
      pkgs.glib
      pkgs.libsecret
      pkgs.alsa-lib
    ];
  });
in
{
  programs.vscode = {
    enable = true;
    mutableExtensionsDir = true;

    profiles.default = {
      enableUpdateCheck = false;
      enableExtensionUpdateCheck = false;

      userSettings = {
        # --- C / C++ & Clangd Settings ---
        # Delegate code intelligence to clangd while keeping cpptools for debugging
        "C_Cpp.intelliSenseEngine" = "disabled";
      };

      keybindings = [
        # Keybindings for toggling between diff editor
        {
          key = "ctrl+shift+d";
          command = "git.openFile";
          when = "isInDiffEditor";
        }
        {
          key = "ctrl+shift+d";
          command = "git.openChange";
          when = "editorFocus && !isInDiffEditor";
        }
        {
          key = "ctrl+shift+d";
          command = "git.openFile";
          when = "focusedView == 'workbench.scm'";
        }
      ];

      extensions = with marketplace; [
        # --- JetBrains Keybindings ---
        isudox.vscode-jetbrains-keybindings

        # --- Python Suite ---
        ms-python.python
        ms-python.vscode-pylance
        ms-python.debugpy

        # --- C++ Suite ---
        ms-vscode.cpptools
        llvm-vs-code-extensions.vscode-clangd

        # --- Nix & DevOps ---
        jnoortheen.nix-ide
        mkhl.direnv

        # --- AI Assistants ---
        claudeCode
      ];
    };
  };

  # Solution adapted from bemyak in https://github.com/nix-community/home-manager/issues/1800#issuecomment-2262881846
  # This replaces the read-only symlink with a writable copy using 'install'
  home.activation.makeVSCodeConfigWritable = {
    after = [ "writeBoundary" ];
    before = [ ];
    data = ''
      for file in settings.json keybindings.json; do
        configPath="${config.home.homeDirectory}/.config/Code/User/$file"

        # If the file is a symlink (which Home Manager generates), 
        # overwrite it with a writable copy of its target.
        if [ -L "$configPath" ]; then
          install -m 0640 "$(readlink "$configPath")" "$configPath"
        fi
      done
    '';
  };
}
