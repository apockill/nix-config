# The repository's Python lint as a build: ruff, black (check only) and pyrefly over every .py file,
# with the settings in ./pyproject.toml and the tools from this flake's nixpkgs. It is a flake
# check (`nix flake check`, `just lint`) and one of ai-box's system.checks, so a lint failure
# fails ai-box's system build.
{
  lib,
  runCommand,
  python3,
  ruff,
  black,
  pyrefly,
}:
let
  # pyrefly reads the types of the libraries the code imports, from this Python: the agent
  # runner's and pytest's, for the tests.
  python = python3.withPackages (ps: [
    ps.pytest
    ps.agent-client-protocol
    ps.pydantic
    ps.fastapi
    ps.starlette
    ps.uvicorn
    ps.httpx
  ]);
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.fileFilter (
      f: f.hasExt "py" || f.name == "pyproject.toml" || f.name == "pyrefly-baseline.json"
    ) ./.;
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
    # Each folder with its own settings against its baseline (its known errors): the agent
    # runner (as its build checks it), then the rest of the repository.
    (cd hosts/ai-box/agents/runner && pyrefly check --progress-bar=no --baseline pyrefly-baseline.json)
    pyrefly check --progress-bar=no --baseline pyrefly-baseline.json
    touch $out
  ''
