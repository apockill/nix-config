"""Discord's REST API with the bot's token: the calls discord-tool's commands share.

The token comes from the agent's secrets file and is never printed.
"""

from __future__ import annotations

import json
import urllib.error
import urllib.request
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

API = "https://discord.com/api/v10"
SECRETS = Path("/run/hermes-secrets/env")

type JsonObject = dict[str, object]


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


@dataclass(frozen=True)
class Message:
    author_id: str
    at: datetime


@dataclass(frozen=True)
class Thread:
    id: str
    name: str
    archived: bool


def _thread(channel: JsonObject) -> Thread:
    meta = channel.get("thread_metadata")
    if not isinstance(meta, dict):
        raise DiscordError(f"{channel.get('id')} is not a thread")
    return Thread(
        str(channel.get("id", "")),
        str(channel.get("name", "")),
        meta.get("archived") is True,
    )


def _error(method: str, path: str, e: urllib.error.HTTPError) -> DiscordError:
    try:
        answer: object = json.loads(e.read())
    except ValueError:
        answer = None
    body: JsonObject = answer if isinstance(answer, dict) else {}
    if e.code == 429:  # noqa: PLR2004 - HTTP Too Many Requests
        retry = body.get("retry_after")
        wait = f"; retry in {retry:.0f} s" if isinstance(retry, int | float) else ""
        return DiscordError(f"{method} {path}: rate limited by Discord{wait}")
    return DiscordError(
        f"{method} {path}: HTTP {e.code} {body.get('message', '')}".rstrip()
    )


class Discord:
    def __init__(self, api: str, token: str) -> None:
        self.api = api
        self.token = token

    def request(self, method: str, path: str, body: JsonObject | None = None) -> object:
        req = urllib.request.Request(
            self.api + path,
            method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers={
                "Authorization": f"Bot {self.token}",
                "Content-Type": "application/json",
                "User-Agent": "DiscordBot (hermes discord-tool, 1)",
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=20) as r:
                return json.loads(r.read())
        except urllib.error.HTTPError as e:
            raise _error(method, path, e) from e
        except (urllib.error.URLError, TimeoutError) as e:
            raise DiscordError(f"{method} {path}: {e}") from e

    def object(
        self, method: str, path: str, body: JsonObject | None = None
    ) -> JsonObject:
        answer = self.request(method, path, body)
        if not isinstance(answer, dict):
            raise DiscordError(
                f"{method} {path}: expected an object, got {type(answer).__name__}"
            )
        return answer

    def bot_id(self) -> str:
        return str(self.object("GET", "/users/@me")["id"])

    def thread(self, thread_id: str) -> Thread:
        return _thread(self.object("GET", f"/channels/{thread_id}"))

    def edit_thread(self, thread_id: str, fields: JsonObject) -> Thread:
        """PATCH a thread's fields (name, archived, ...); returns the thread as Discord answered."""
        return _thread(self.object("PATCH", f"/channels/{thread_id}", fields))

    def newest_message(self, channel_id: str) -> Message | None:
        # Reading an archived thread's messages doesn't reopen it.
        answer = self.request("GET", f"/channels/{channel_id}/messages?limit=1")
        if (
            not isinstance(answer, list)
            or not answer
            or not isinstance(answer[0], dict)
        ):
            return None
        author = answer[0].get("author")
        author_id = str(author.get("id")) if isinstance(author, dict) else ""
        return Message(
            author_id, datetime.fromisoformat(str(answer[0].get("timestamp")))
        )
