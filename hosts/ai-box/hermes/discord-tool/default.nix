# discord-tool: Hermes's Discord actions beyond its own discord tools, one command group per area
# (README.md). Built from ./discord_tool on discord.py (Discord's API, errors and rate limits); the
# tests run in the build, so a failure fails the system build.
{ lib, pkgs, ... }:
let
  python = pkgs.python3.withPackages (ps: [ ps.discordpy ]);
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      (lib.fileset.fileFilter (f: f.hasExt "py") ./discord_tool)
      (lib.fileset.fileFilter (f: f.hasExt "py") ./tests)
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
          --set PYTHONPATH $out/lib
      '';
in
{
  services.hermes-agent.extraPackages = [ discord-tool ];
}
