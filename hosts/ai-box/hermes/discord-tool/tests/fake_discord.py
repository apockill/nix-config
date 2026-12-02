"""A fake Discord API on a local port, for the tests: the routes discord-tool calls, answering
the objects discord.py parses, with Discord's rules that matter to it (an archived thread is
edited only together with unarchiving it). A new verb adds its routes here."""

from __future__ import annotations

import json
import threading
import urllib.parse
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import override

from discord.utils import time_snowflake

BOT = "111"
ALEX = "222"
GUILD = "1"
TOKEN = "test-token"


def ago(minutes: float) -> datetime:
    return datetime.now(UTC) - timedelta(minutes=minutes)


@dataclass
class FakeChannel:
    name: str
    archived: bool = False
    is_thread: bool = True
    last_message: datetime = field(default_factory=lambda: ago(1))


@dataclass
class FakeDiscord:
    url: str = ""
    channels: dict[str, FakeChannel] = field(default_factory=dict)
    patches: list[tuple[str, dict[str, object]]] = field(default_factory=list)
    # (channel id, message id, emoji) the bot reacted with.
    reactions: set[tuple[str, str, str]] = field(default_factory=set)
    auth: set[str] = field(default_factory=set)
    # The next PATCH answers this (status, body) instead.
    patch_answer: tuple[int, dict[str, object]] | None = None
    # Writes answer success but change nothing (a read-back must catch it).
    ignore_writes: bool = False


def _user(uid: str) -> dict[str, object]:
    return {"id": uid, "username": f"user-{uid}", "discriminator": "0", "avatar": None}


def _channel(cid: str, c: FakeChannel) -> dict[str, object]:
    common = {"id": cid, "name": c.name, "guild_id": GUILD, "position": 0}
    if not c.is_thread:
        return {**common, "type": 0}
    meta = {
        "archived": c.archived,
        "auto_archive_duration": 1440,
        "archive_timestamp": ago(0).isoformat(),
    }
    return {
        **common,
        "type": 11,
        "parent_id": "2",
        "owner_id": BOT,
        "message_count": 1,
        "member_count": 1,
        "last_message_id": str(time_snowflake(c.last_message)),
        "thread_metadata": meta,
    }


def _message(fake: FakeDiscord, cid: str, mid: str) -> dict[str, object]:
    mine = [e for c, m, e in fake.reactions if (c, m) == (cid, mid)]
    return {
        "id": mid,
        "channel_id": cid,
        "type": 0,
        "content": "LGTM",
        "author": _user(ALEX),
        "timestamp": ago(1).isoformat(),
        "edited_timestamp": None,
        "tts": False,
        "mention_everyone": False,
        "mentions": [],
        "mention_roles": [],
        "attachments": [],
        "embeds": [],
        "pinned": False,
        "reactions": [
            {"emoji": {"id": None, "name": e}, "count": 1, "me": True} for e in mine
        ],
    }


@contextmanager
def serve() -> Iterator[FakeDiscord]:
    fake = FakeDiscord()

    class Handler(BaseHTTPRequestHandler):
        @override
        def log_message(self, format: str, *args: object) -> None:
            pass

        def answer(self, status: int, body: object = None) -> None:
            data = b"" if body is None else json.dumps(body).encode()
            self.send_response(status)
            if body is not None:
                self.send_header("Content-Type", "application/json")
            # discord.py takes a 429 without it for a Cloudflare ban.
            self.send_header("Via", "1.1 google")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def parts(self) -> list[str]:
            fake.auth.add(self.headers["Authorization"])
            return urllib.parse.unquote(self.path.split("?")[0]).split("/")[1:]

        def do_GET(self) -> None:
            match self.parts():
                case ["users", "@me"]:
                    self.answer(200, {**_user(BOT), "bot": True})
                case ["oauth2", "applications", "@me"]:  # discord.py's login reads it
                    app = {
                        "id": BOT,
                        "name": "bot",
                        "description": "",
                        "icon": None,
                        "verify_key": "",
                    }
                    self.answer(
                        200,
                        {
                            **app,
                            "bot_public": False,
                            "bot_require_code_grant": False,
                            "owner": _user(ALEX),
                        },
                    )
                case ["users", "@me", "guilds"]:
                    self.answer(
                        200,
                        [
                            {
                                "id": GUILD,
                                "name": "server",
                                "icon": None,
                                "owner": False,
                                "features": [],
                            }
                        ],
                    )
                case ["guilds", "1", "threads", "active"]:
                    threads = [
                        _channel(i, c)
                        for i, c in fake.channels.items()
                        if c.is_thread and not c.archived
                    ]
                    self.answer(200, {"threads": threads, "members": []})
                case ["channels", cid] if cid in fake.channels:
                    self.answer(200, _channel(cid, fake.channels[cid]))
                case ["channels", cid, "messages", mid]:
                    self.answer(200, _message(fake, cid, mid))
                case _:
                    self.answer(404, {"message": "Unknown Channel", "code": 10003})

        def do_PATCH(self) -> None:
            [_, cid] = self.parts()
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            fake.patches.append((cid, body))
            if fake.patch_answer is not None:
                self.answer(*fake.patch_answer)
                fake.patch_answer = None
                return
            c = fake.channels[cid]
            if (
                c.archived
                and body.get("archived") is not False
                and set(body) != {"archived"}
            ):
                self.answer(400, {"message": "Thread is archived", "code": 50083})
                return
            if not fake.ignore_writes:
                c.name = body.get("name", c.name)
                c.archived = body.get("archived", c.archived)
            self.answer(200, _channel(cid, c))

        def do_PUT(self) -> None:
            [_, cid, _, mid, _, emoji, _] = (
                self.parts()
            )  # channels/<c>/messages/<m>/reactions/<e>/@me
            if not fake.ignore_writes:
                fake.reactions.add((cid, mid, emoji))
            self.answer(204)

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    fake.url = f"http://127.0.0.1:{server.server_address[1]}"
    try:
        yield fake
    finally:
        server.shutdown()
