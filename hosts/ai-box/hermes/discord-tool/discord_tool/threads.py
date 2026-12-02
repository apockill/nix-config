"""discord-tool thread: rename threads, and list the open ones."""

from __future__ import annotations

import argparse
from datetime import UTC, datetime

import discord
from discord.utils import snowflake_time

from .api import DiscordError, snowflake, thread

NAME = "thread"
HELP = "rename threads, and list the open ones"
MAX_NAME = 100  # Discord's limit for a channel name


def register(group: argparse.ArgumentParser) -> None:
    verbs = group.add_subparsers(dest="verb", required=True, metavar="VERB")
    p = verbs.add_parser(
        "rename",
        help="rename a thread (Discord allows 2 renames per thread per 10 minutes)",
    )
    p.add_argument("thread_id", type=snowflake)
    p.add_argument("name")
    p.set_defaults(run=rename)
    verbs.add_parser(
        "list", help="the open threads, most recently active first"
    ).set_defaults(run=list_open)


async def rename(client: discord.Client, args: argparse.Namespace) -> None:
    name: str = args.name.strip()
    if not 1 <= len(name) <= MAX_NAME:
        raise DiscordError(
            f"a thread's name is 1 to {MAX_NAME} characters; got {len(name)}"
        )
    before = await thread(client, args.thread_id)
    # Discord edits an archived thread only together with unarchiving it: archive it again after.
    edited = await before.edit(name=name, archived=False)
    if before.archived:
        await edited.edit(archived=True)
    after = await thread(client, args.thread_id)
    if after.name != name or after.archived != before.archived:
        raise DiscordError(
            f"the thread reads {after.name!r}, archived={after.archived} after renaming"
        )
    print(f"renamed {before.name!r} to {name!r}")


def _last_active(t: discord.Thread) -> datetime:
    return snowflake_time(t.last_message_id or t.id)


async def list_open(client: discord.Client, args: argparse.Namespace) -> None:
    open_threads: list[discord.Thread] = []
    async for guild in client.fetch_guilds():
        open_threads += await guild.active_threads()
    for t in sorted(open_threads, key=_last_active, reverse=True):
        minutes = int((datetime.now(UTC) - _last_active(t)).total_seconds() // 60)
        hours, minutes = divmod(minutes, 60)
        ago = f"{hours} h {minutes} min" if hours else f"{minutes} min"
        print(f"{t.id}  {t.name}  (last message {ago} ago)")
