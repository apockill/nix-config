# claude-agent-acp: Claude Code as an Agent Client Protocol (ACP) server, so the agent runner
# (../runner) drives Claude the same way it drives Antigravity. It's the Claude Agent SDK over the
# same claude binary as the agent's own CLI (CLAUDE_CODE_EXECUTABLE), with Claude Code's system
# prompt, tools and settings; the deltas from the interactive CLI are in the spike's findings
# (workspace designs/agent-agnostic-spike.md).
#
# nixpkgs has it (26.11: 0.107.0), but it must bundle the SDK for the claude that claude-code-nix
# gives us (./skew.nix), so it is pinned here, built the same way (nixpkgs' pkgs/by-name/cl/
# claude-agent-acp). To update: pick the release whose SDK names the CLI's version (its
# package-lock.json's claude-agent-sdk, whose claudeCodeVersion is on npm), lock claude-code-nix
# to that CLI, set both hashes to lib.fakeHash, build, and copy the hashes nix reports.
{
  lib,
  buildNpmPackage,
  fetchFromGitHub,
  makeWrapper,
  claude,
}:
buildNpmPackage (finalAttrs: {
  pname = "claude-agent-acp";
  version = "0.118.1";

  src = fetchFromGitHub {
    owner = "agentclientprotocol";
    repo = "claude-agent-acp";
    tag = "v${finalAttrs.version}";
    hash = "sha256-bxn0BN0v0YM+9TVLiPJcYfMEaArLQMrthgW19q2XB/Q=";
  };

  npmDepsHash = "sha256-IbD6CibSSLDW53OGTUQ6uB+KZcuBzJhWoA4w0g3N4xY=";

  nativeBuildInputs = [ makeWrapper ];

  # The SDK's own bundled claude is a generic-Linux binary that NixOS can't run (354 MB): the
  # adapter starts the agent's claude instead, so there's one Claude Code build for every route.
  postInstall = ''
    rm -r $out/lib/node_modules/@agentclientprotocol/claude-agent-acp/node_modules/@anthropic-ai/claude-agent-sdk-linux-*
    wrapProgram $out/bin/claude-agent-acp \
      --set-default CLAUDE_CODE_EXECUTABLE ${claude}/bin/claude
  '';

  meta = {
    description = "ACP-compatible coding agent powered by the Claude Agent SDK";
    homepage = "https://github.com/agentclientprotocol/claude-agent-acp";
    license = lib.licenses.asl20;
    mainProgram = "claude-agent-acp";
  };
})
