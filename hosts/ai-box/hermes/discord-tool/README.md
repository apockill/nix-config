# discord-tool

What Hermes does on Discord that its own `discord` / `discord_admin` tools can't, as one command
with a group per area: `discord-tool <group> <verb> ...` (`--help` at each level). It uses
discord.py over HTTP as the bot, with the token from `/run/hermes-secrets/env`, never printed.

- **`thread`** ([threads.py](discord_tool/threads.py)): `rename <id> <name>` (read back; an
  archived thread stays archived; Discord allows 2 renames per thread per 10 minutes, and a
  refusal says when to retry; Discord posts a "changed the channel name" line in the thread), `list` (the open threads, most recently active first).
- **`message`** ([messages.py](discord_tool/messages.py)): `react <channel or thread id>
  <message id> <emoji>` (read back). Discord refuses it in an archived thread.

## Adding a command

1. A group is a module in `discord_tool/` with `NAME`, `HELP` and `register(parser)`, listed in
   `GROUPS` in [cli.py](discord_tool/cli.py); a new verb in a group goes in its `register`.
2. A verb sets `run=<async function(client, args)>`; `client` is a logged-in discord.py client.
   Shared helpers go in [api.py](discord_tool/api.py); raise `DiscordError` for an expected
   failure (one line on stderr, exit 1).
3. Read back what the verb changed, and test it against the fake Discord
   ([tests/fake_discord.py](tests/fake_discord.py)), adding the routes it calls.
4. Say when to use it in AGENTS.md, so every session knows it exists.

`just test` runs the tests, and the package's build runs them too.
