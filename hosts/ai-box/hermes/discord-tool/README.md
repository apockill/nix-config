# discord-tool

What Hermes does on Discord that its own `discord` / `discord_admin` tools can't, as one command
with a group per area: `discord-tool <group> <verb> ...` (`--help` at each level). It calls
Discord's REST API as the bot, with the token from `/run/hermes-secrets/env`, never printed.

## Groups

- **`thread`** ([threads.py](discord_tool/threads.py)):
  - `close <id>`: close (archive) the thread once this turn's reply has posted. A message in an
    archived thread reopens it, so the close runs after the turn: the gateway hook
    ([hook/](hook/), on `agent:end`) starts a user timer, `discord-tool-close-<id>`, that archives
    once the bot's reply is the newest message and quiet for 15 s, reads it back, and tells Alex
    (`notify-alex`) if anything fails.
  - `rename <id> <name>`: rename it now, read back. Discord allows 2 renames per channel per
    10 minutes; a refusal says when to retry. An archived thread stays archived.
  - `status <id>`: its name, whether it's archived, whether the newest message is the bot's.

## Adding a command

1. A group is a module in `discord_tool/` with `NAME`, `HELP` and `register(parser)`; add it to
   `GROUPS` in [cli.py](discord_tool/cli.py). A new verb in an existing group goes in its
   `register`.
2. Each verb sets `run=<function(args, ctx) -> exit code>`. `ctx` ([context.py](discord_tool/context.py))
   has the Discord client (`ctx.discord()`), a state folder (`ctx.state`, one subfolder per group)
   and `ctx.notify`. Shared API calls go in [api.py](discord_tool/api.py); raise `DiscordError` for
   an expected failure (one line on stderr, exit 1). A verb nobody watches (a hook's, a timer's)
   also sets `failure_note`, and its failures reach Alex.
3. Read back what you changed, and test against the fake Discord
   ([tests/fake_discord.py](tests/fake_discord.py)), adding the routes the verb calls.
4. Say when to use it in AGENTS.md, so every session knows it exists.

`just test` runs the tests, and the package's build runs them too.
