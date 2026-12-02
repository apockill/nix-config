"""discord-tool message: react to a message."""

from __future__ import annotations

import argparse

import discord

from .api import DiscordError, snowflake

NAME = "message"
HELP = "react to messages"


def register(group: argparse.ArgumentParser) -> None:
    verbs = group.add_subparsers(dest="verb", required=True, metavar="VERB")
    p = verbs.add_parser(
        "react",
        help="add the bot's reaction (an emoji) to a message in a channel or thread",
    )
    p.add_argument("channel_id", type=snowflake)
    p.add_argument("message_id", type=snowflake)
    p.add_argument("emoji")
    p.set_defaults(run=react)


async def react(client: discord.Client, args: argparse.Namespace) -> None:
    channel = client.get_partial_messageable(int(args.channel_id))
    await channel.get_partial_message(int(args.message_id)).add_reaction(args.emoji)
    message = await channel.fetch_message(int(args.message_id))
    if not any(r.me and str(r.emoji) == args.emoji for r in message.reactions):
        raise DiscordError(
            f"message {args.message_id} doesn't show the bot's {args.emoji}"
        )
    print(f"reacted {args.emoji} to message {args.message_id}")
