"""Discord's API through discord.py, as the bot, with the token from the agent's secrets file
(never printed). discord.py makes the HTTP calls and handles Discord's errors and rate limits;
this connects over HTTP only (no gateway session) and turns its errors into one line."""

from __future__ import annotations

from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from pathlib import Path

import discord

API = discord.http.Route.BASE
SECRETS = Path("/run/hermes-secrets/env")
# A rate limit longer than this fails the call instead of waiting (discord.py's minimum).
MAX_RATELIMIT_WAIT = 30.0


class DiscordError(Exception):
    """An expected failure: printed as one line, exit code 1."""


def read_token(secrets: Path) -> str:
    try:
        lines = secrets.read_text().splitlines()
    except OSError as e:
        raise DiscordError(f"can't read {secrets}: {e.strerror}") from e
    for line in lines:
        if line.startswith("DISCORD_BOT_TOKEN="):
            return line.split("=", 1)[1].strip().strip("'\"")
    raise DiscordError(f"no DISCORD_BOT_TOKEN in {secrets}")


@asynccontextmanager
async def connect(api: str, token: str) -> AsyncIterator[discord.Client]:
    discord.http.Route.BASE = api
    client = discord.Client(
        intents=discord.Intents.none(), max_ratelimit_timeout=MAX_RATELIMIT_WAIT
    )
    try:
        await client.login(token)
        yield client
    except discord.RateLimited as e:
        raise DiscordError(
            f"rate limited by Discord; retry in {e.retry_after:.0f} s"
        ) from e
    except discord.DiscordException as e:
        raise DiscordError(str(e)) from e
    finally:
        await client.close()


async def thread(client: discord.Client, thread_id: str) -> discord.Thread:
    channel = await client.fetch_channel(int(thread_id))
    if not isinstance(channel, discord.Thread):
        raise DiscordError(f"{thread_id} is not a thread")
    return channel


async def newest_message(channel: discord.Thread) -> discord.Message | None:
    # Reading an archived thread's messages doesn't reopen it.
    async for message in channel.history(limit=1):
        return message
    return None
