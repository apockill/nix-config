# discord-tool: Hermes's Discord actions beyond its own discord tools, one command group per area
# (README.md). Built from ./discord_tool on discord.py (Discord's API, errors and rate limits); the
# tests run in the build, so a failure fails the system build. The gateway hook ./hook closes a thread after the
# turn that was asked to (discord-tool thread close).
{ lib, pkgs, ... }:
let
  python = pkgs.python3.withPackages (ps: [ ps.discordpy ]);
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      (lib.fileset.fileFilter (f: f.hasExt "py") ./discord_tool)
      (lib.fileset.fileFilter (f: f.hasExt "py") ./tests)
      ./hook/handler.py
    ];
  };
  discord-tool =
    pkgs.runCommand "discord-tool"
      {
        nativeBuildInputs = [
          pkgs.makeWrapper
          (pkgs.python3.withPackages (ps: [
            ps.discordpy
            ps.pytest
          ]))
        ];
        meta.mainProgram = "discord-tool";
      }
      ''
        cp -r --no-preserve=mode ${src} src
        (cd src && HOME=$TMPDIR pytest -q -p no:cacheprovider tests)
        mkdir -p $out/lib
        cp -r ${src}/discord_tool $out/lib/
        makeWrapper ${python.interpreter} $out/bin/discord-tool \
          --add-flags "-m discord_tool" \
          --set PYTHONPATH $out/lib \
          --set DISCORD_TOOL_BIN $out/bin/discord-tool
      '';
  # The hook calls the package by its store path, not through the gateway's PATH.
  handlerSource = builtins.readFile ./hook/handler.py;
  handlerLine = ''DISCORD_TOOL = "discord-tool"'';
  hookHandler = pkgs.writeText "handler.py" (
    lib.throwIfNot (lib.hasInfix handlerLine handlerSource)
      "discord-tool: hook/handler.py no longer has `${handlerLine}` to point at the package"
      (
        builtins.replaceStrings
          [ handlerLine ]
          [
            ''DISCORD_TOOL = "${lib.getExe discord-tool}"''
          ]
          handlerSource
      )
  );
in
{
  services.hermes-agent = {
    extraPackages = [ discord-tool ];
    # The gateway loads hooks when it starts.
    hermesHomeFiles = {
      "hooks/discord-thread-close/HOOK.yaml" = ./hook/HOOK.yaml;
      "hooks/discord-thread-close/handler.py" = hookHandler;
    };
  };
}
