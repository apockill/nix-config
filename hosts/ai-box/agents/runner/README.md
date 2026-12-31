# The agent runner on ai-box

Every coding agent session on ai-box runs through this service: Claude Code (harness `claude`) and
the Antigravity CLI (`antigravity`). Its code is [agents-cli](https://github.com/apockill/agents-cli),
a flake input; what the runner is, how it behaves, its states, transport and API are in that
repository's README. Here is what's about this machine: the options (`aiBox.agents.runner`), the
harnesses file made from them, and the service with its settings. Hermes and Sculpt start jobs, and
Alex watches and steers them in the live view.

- **Use it** with `agent` (`agent --help`), the only way to run a coding job.
- **Service:** `agent-runner.service`, a *user* service apart from the Hermes gateway, so a gateway
  restart leaves sessions running. A switch doesn't restart it; `agent restart` does.
- **State:** `/var/lib/hermes/agent-runner/` (`sessions/<name>/`, and the API's socket, `sock`).
- **Defaults:** the default harness and each one's model are set in `hosts/ai-box/default.nix`.
- **Kanban cards** assigned to `coder` are worked as jobs by `hosts/ai-box/hermes/card-lane`.
- **To change the runner,** change agents-cli, then `nix flake update agents-cli` here. To try a
  checkout first, build with `--override-input agents-cli path:<checkout>`.

**Another harness** is its own directory beside this one, declaring
`aiBox.agents.runner.harnesses.<name>`, plus agents-cli's one live check ("Add a harness").

**Vendor defaults.** Alex: "I want the best agentic experience, and only when we want to change
from the defaults because we have an engineering reason, such as in Sculpt, do we diverge from
that." Beyond what makes a harness behave as its own CLI does, the only default set here is the
model Alex picks per harness (`aiBox.agents.runner.harnesses.<name>.model`); a caller may set more,
for a reason it states
(Sculpt's builders: 200k compaction, SCBUILD-15, and a tool fence). Anything that could cost agent
quality needs Alex's review first.

**Alex is told** with `notify-alex`, whenever the runner runs its notify command (that README, "No
fallbacks").

## Sign-in and permissions

- **Claude** uses the subscription token (`CLAUDE_CODE_OAUTH_TOKEN`, from the secrets file) and fails
  without it rather than use another login. The token is inference-only (no `user:mcp_servers`
  scope), so its sessions load none of the account's connectors (Gmail, Calendar, Drive); Sculpt's
  builders set `ENABLE_CLAUDEAI_MCP_SERVERS=false` too, in case the token ever changes. It runs in
  `auto`, so few tool calls ask.
- **Antigravity** uses the Google sign-in in `~/.gemini` (`antigravity-login` restores it from the
  vault). It runs in `auto` with `--dangerously-skip-permissions`, so it never asks for tool
  permissions.
