# The repository's Python lint as a build: ruff, black (check only) and mypy over every .py file,
# with the settings in ./pyproject.toml and the tools from this flake's nixpkgs. It is a flake
# check (`nix flake check`, `just lint`) and one of ai-box's system.checks, so a lint failure
# fails ai-box's system build.
{
  lib,
  runCommand,
  python3,
  ruff,
  black,
}:
let
  # mypy reads the types of the libraries the code imports: the agent runner's (pydantic also
  # provides the mypy plugin pyproject.toml names) and pytest's, for the tests.
  python = python3.withPackages (ps: [
    ps.mypy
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
    fileset = lib.fileset.fileFilter (f: f.hasExt "py" || f.name == "pyproject.toml") ./.;
  };
in
runCommand "python-lint"
  {
    nativeBuildInputs = [
      python
      ruff
      black
    ];
  }
  ''
    cp -r --no-preserve=mode ${src} src
    cd src
    export HOME=$TMPDIR
    ruff check --no-cache .
    black --check .
    # One mypy run per directory: several standalone scripts share a module name (monitor.py).
    for dir in $(find . -name '*.py' -printf '%h\n' | sort -u); do
      echo "mypy $dir"
      mypy "$dir"
    done
    touch $out
  ''
