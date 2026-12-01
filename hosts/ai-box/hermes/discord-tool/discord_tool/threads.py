"""discord-tool thread: close and rename threads, and read one.

Closing: a message posted into an archived thread reopens it, so a thread can't be archived
during the turn that answers Alex's request (the gateway posts that turn's progress lines and
reply after any tool call). Instead:

1. `thread close <id>`, in the turn, checks the thread and records the request
   (<state>/close-requests/<id>).
2. When the turn ends, the gateway hook (../hook/handler.py, on agent:end) runs
   `thread turn-ended <id>`, which takes the request and starts `thread archive <id>` in a user
   timer, outside the gateway.
3. `thread archive` waits until the bot's message is the thread's newest and has been quiet for
   a while (agent:end fires just before the reply is sent, and a long reply posts in parts),
   archives the thread and reads it back. A failure goes to Alex with notify-alex.

Renaming happens at once. Discord allows 2 renames of a channel per 10 minutes.
"""

from __future__ import annotations

import argparse
import asyncio
import os
import subprocess
import time
from datetime import UTC, datetime
from pathlib import Path

from .api import DiscordError, newest_message, thread
from .context import Context

NAME = "thread"
HELP = "close and rename threads, and read one"

# How long the bot's newest message must sit unanswered before archiving: a long reply posts as
# several messages a few seconds apart.
QUIET_S = 15
# How often archive checks the thread, and when it gives up (the reply never posted).
POLL_S = 5
GIVE_UP_S = 10 * 60
MAX_NAME = 100  # Discord's limit for a channel name


def requests_dir(state: Path) -> Path:
    return state / "close-requests"


def snowflake(value: str) -> str:
    if not value.isdigit():
        raise argparse.ArgumentTypeError(f"not a Discord id: {value}")
    return value


def register(group: argparse.ArgumentParser) -> None:
    verbs = group.add_subparsers(dest="verb", required=True, metavar="VERB")

    p = verbs.add_parser(
        "close", help="close (archive) the thread once this turn's reply has posted"
    )
    p.add_argument("thread_id", type=snowflake)
    p.set_defaults(run=close)

    p = verbs.add_parser(
        "rename", help="rename the thread now (Discord allows 2 per 10 minutes)"
    )
    p.add_argument("thread_id", type=snowflake)
    p.add_argument("name")
    p.set_defaults(run=rename)

    p = verbs.add_parser(
        "status",
        help="the thread's name, whether it's archived, whose message is newest",
    )
    p.add_argument("thread_id", type=snowflake)
    p.set_defaults(run=status)

    failure = "Couldn't close thread <#{thread_id}>"
    p = verbs.add_parser(
        "turn-ended",
        help="(the gateway hook) start archiving a thread with a close request",
    )
    p.add_argument("thread_id", type=snowflake)
    p.set_defaults(run=turn_ended, failure_note=failure)

    p = verbs.add_parser(
        "archive",
        help="(the user timer) archive once the bot's reply is newest and quiet",
    )
    p.add_argument("thread_id", type=snowflake)
    p.add_argument("--quiet", type=float, default=QUIET_S, help=argparse.SUPPRESS)
    p.add_argument("--poll", type=float, default=POLL_S, help=argparse.SUPPRESS)
    p.add_argument("--give-up", type=float, default=GIVE_UP_S, help=argparse.SUPPRESS)
    p.set_defaults(run=archive, failure_note=failure)


async def close(args: argparse.Namespace, ctx: Context) -> int:
    thread_id: str = args.thread_id
    async with ctx.discord() as client:
        await thread(client, thread_id)  # fail now, in the turn, on a bad id or token
    requests = requests_dir(ctx.state)
    requests.mkdir(parents=True, exist_ok=True)
    (requests / thread_id).touch()
    print(f"{thread_id} closes once this turn's reply has posted")
    return 0


async def turn_ended(args: argparse.Namespace, ctx: Context) -> int:
    thread_id: str = args.thread_id
    request = requests_dir(ctx.state) / thread_id
    if not request.exists():
        return 0
    request.unlink()
    unit = f"discord-tool-close-{thread_id}"
    cmd = [
        "systemd-run",
        "--user",
        "--collect",
        f"--unit={unit}",
        # notify-alex runs `hermes send`, which needs both.
        f"--setenv=PATH={os.environ.get('PATH', '')}",
        f"--setenv=HOME={os.environ.get('HOME', '')}",
        ctx.program,
        NAME,
        "archive",
        thread_id,
    ]
    done = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if done.returncode != 0:
        raise DiscordError(f"systemd-run: {done.stderr.strip()}")
    return 0


async def archive(args: argparse.Namespace, ctx: Context) -> int:
    thread_id: str = args.thread_id
    quiet: float = args.quiet
    deadline = time.monotonic() + args.give_up
    async with ctx.discord() as client:
        bot = client.user.id if client.user else None
        while True:
            channel = await thread(client, thread_id)
            newest = await newest_message(channel)
            age = None if newest is None else datetime.now(UTC) - newest.created_at
            if (
                newest is not None
                and newest.author.id == bot
                and age
                and age.total_seconds() >= quiet
            ):
                break
            if time.monotonic() >= deadline:
                minutes = args.give_up / 60
                raise DiscordError(
                    f"Hermes's reply in {channel.name!r} didn't post within {minutes:.0f} minutes; left open"
                )
            await asyncio.sleep(args.poll)
        if not channel.archived:
            await channel.edit(archived=True)
        if not (await thread(client, thread_id)).archived:
            raise DiscordError(f"{channel.name!r} still reads open after archiving")
    print(f"archived {channel.name!r}")
    return 0


async def rename(args: argparse.Namespace, ctx: Context) -> int:
    thread_id: str = args.thread_id
    name: str = args.name.strip()
    if not 1 <= len(name) <= MAX_NAME:
        raise DiscordError(
            f"a thread's name is 1 to {MAX_NAME} characters; got {len(name)}"
        )
    async with ctx.discord() as client:
        before = await thread(client, thread_id)
        # Discord edits an archived thread only together with unarchiving it: archive it again.
        edited = await before.edit(name=name, archived=False)
        if before.archived:
            await edited.edit(archived=True)
        after = await thread(client, thread_id)
    if after.name != name or after.archived != before.archived:
        raise DiscordError(
            f"the thread reads {after.name!r}, archived={after.archived} after renaming"
        )
    print(f"renamed {before.name!r} to {name!r}")
    return 0


async def status(args: argparse.Namespace, ctx: Context) -> int:
    async with ctx.discord() as client:
        channel = await thread(client, args.thread_id)
        newest = await newest_message(channel)
        bot = client.user.id if client.user else None
    from_bot = newest is not None and newest.author.id == bot
    print(f"{channel.name}: archived={channel.archived} newest_from_bot={from_bot}")
    return 0
