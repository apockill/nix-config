# The repository's Python lint as a build: ruff, black (check only) and pyrefly over every .py file,
# with the settings in ./pyproject.toml and the tools from this flake's nixpkgs. It is a flake
# check (`nix flake check`, `just lint`) and one of ai-box's system.checks, so a lint failure
# fails ai-box's system build.
{
  lib,
  runCommand,
  stdenv,
  python3,
  ruff,
  black,
  pyrefly,
  agents-cli,
}:
let
  # pyrefly reads the types of the libraries the code imports, from this Python: the agent runner's
  # (agents-cli) for the card lane, discord-tool's, and pytest's for the tests.
  python = python3.withPackages (ps: [
    ps.pytest
    # Untested here: its tests run where the system builds it.
    (agents-cli.packages.${stdenv.hostPlatform.system}.default.overridePythonAttrs { doCheck = false; })
    ps.discordpy
  ]);
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.fileFilter (f: f.hasExt "py" || f.name == "pyproject.toml") ./.;
  };
in
runCommand "python-lint"
  {
    nativeBuildInputs = [
      python
      ruff
      black
      pyrefly
    ];
  }
  ''
    cp -r --no-preserve=mode ${src} src
    cd src
    export HOME=$TMPDIR
    ruff check --no-cache .
    black --check .
    # The library types come from the lint Python alone, not the PYTHONPATH black's hook sets.
    unset PYTHONPATH
    # The card lane's test uses the runner's test helpers, as in its build.
    cp ${agents-cli}/tests/{conftest,fake_acp_agent}.py hosts/ai-box/hermes/card-lane
    pyrefly check --progress-bar=no
    touch $out
  ''
