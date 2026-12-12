# The ACP Python SDK the runner is written against: 0.10.0, built with the system's Python. NixOS
# 26.11 ships 0.12, whose schema (v1.19) drops `session/set_model` and the `models` a new
# session reports, which is how the runner gives agy its model (vendors.choose_model). Moving
# to 0.12 is its own change, reviewed on its own. Used by ./default.nix and the repo's lint.
py:
py.agent-client-protocol.overridePythonAttrs (old: {
  version = "0.10.0";
  # NixOS 26.05's source for it.
  src = old.src.override {
    tag = "0.10.0";
    hash = "sha256-JndUYT3oimoDs6WDA4ixhNCZnswUAZA4nab5DT1xpbQ=";
  };
  dependencies = [ py.pydantic ];
})
