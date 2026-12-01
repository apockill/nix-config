"""A fake Discord API on a local port, for the tests: the routes discord-tool calls, answering
the objects discord.py parses, with Discord's rules that matter to it (an archived thread is
edited only together with unarchiving it). A new command group adds its routes here."""

from __future__ import annotations

import json
import threading
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import override

from discord.utils import time_snowflake

BOT = "111"
ALEX = "222"
TOKEN = "test-token"


def ago(seconds: float) -> datetime:
    return datetime.now(UTC) - timedelta(seconds=seconds)


@dataclass
class FakeThread:
    name: str
    archived: bool = False
    is_thread: bool = True
    # (author id, posted at) of the newest message, or None for an empty thread.
    newest: tuple[str, datetime] | None = field(default_factory=lambda: (BOT, ago(60)))


@dataclass
class FakeDiscord:
    url: str = ""
    channels: dict[str, FakeThread] = field(default_factory=dict)
    patches: list[tuple[str, dict[str, object]]] = field(default_factory=list)
    auth: set[str] = field(default_factory=set)
    # The next PATCH answers this (status, body) instead.
    patch_answer: tuple[int, dict[str, object]] | None = None
    # A PATCH that answers 200 but changes nothing (a read-back must catch it).
    ignore_patch: bool = False


def _user(uid: str) -> dict[str, object]:
    return {"id": uid, "username": f"user-{uid}", "discriminator": "0", "avatar": None}


def _channel(cid: str, t: FakeThread) -> dict[str, object]:
    common = {"id": cid, "name": t.name, "guild_id": "1", "position": 0}
    if not t.is_thread:
        return {**common, "type": 0}
    meta = {
        "archived": t.archived,
        "auto_archive_duration": 1440,
        "archive_timestamp": ago(0).isoformat(),
    }
    counts = {"message_count": 0, "member_count": 0}
    return {
        **common,
        **counts,
        "type": 11,
        "parent_id": "2",
        "owner_id": BOT,
        "thread_metadata": meta,
    }


def _message(cid: str, author: str, at: datetime) -> dict[str, object]:
    # discord.py reads a message's time from its id.
    return {
        "id": str(time_snowflake(at)),
        "channel_id": cid,
        "type": 0,
        "content": "",
        "author": _user(author),
        "timestamp": at.isoformat(),
        "edited_timestamp": None,
        "tts": False,
        "mention_everyone": False,
        "mentions": [],
        "mention_roles": [],
        "attachments": [],
        "embeds": [],
        "pinned": False,
    }


@contextmanager
def serve() -> Iterator[FakeDiscord]:
    fake = FakeDiscord()

    class Handler(BaseHTTPRequestHandler):
        @override
        def log_message(self, format: str, *args: object) -> None:
            pass

        def answer(self, status: int, body: object) -> None:
            data = json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            # discord.py takes a 429 without it for a Cloudflare ban.
            self.send_header("Via", "1.1 google")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self) -> None:
            fake.auth.add(self.headers["Authorization"])
            parts = self.path.split("/")  # "", "channels", id[, "messages?limit=1"]
            if self.path == "/users/@me":
                self.answer(200, {**_user(BOT), "bot": True})
            elif self.path == "/oauth2/applications/@me":  # discord.py's login reads it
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
            elif len(parts) == 3 and parts[2] in fake.channels:
                self.answer(200, _channel(parts[2], fake.channels[parts[2]]))
            elif (
                len(parts) == 4
                and parts[2] in fake.channels
                and parts[3].startswith("messages")
            ):
                newest = fake.channels[parts[2]].newest
                messages: list[dict[str, object]] = (
                    [] if newest is None else [_message(parts[2], *newest)]
                )
                self.answer(200, messages)
            else:
                self.answer(404, {"message": "Unknown Channel", "code": 10003})

        def do_PATCH(self) -> None:
            fake.auth.add(self.headers["Authorization"])
            cid = self.path.split("/")[2]
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            fake.patches.append((cid, body))
            if fake.patch_answer is not None:
                self.answer(*fake.patch_answer)
                fake.patch_answer = None
                return
            t = fake.channels[cid]
            if (
                t.archived
                and body.get("archived") is not False
                and set(body) != {"archived"}
            ):
                self.answer(400, {"message": "Thread is archived", "code": 50083})
                return
            if not fake.ignore_patch:
                t.name = body.get("name", t.name)
                t.archived = body.get("archived", t.archived)
            self.answer(200, _channel(cid, t))

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    fake.url = f"http://127.0.0.1:{server.server_address[1]}"
    try:
        yield fake
    finally:
        server.shutdown()
