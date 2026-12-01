"""A fake Discord API on a local port, for the tests: the routes discord-tool calls, with
Discord's rules that matter to it (an archived thread is edited only together with unarchiving
it). A new command group adds its routes here."""

from __future__ import annotations

import json
import threading
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import override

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


def _channel(cid: str, t: FakeThread) -> dict[str, object]:
    meta = {"thread_metadata": {"archived": t.archived}} if t.is_thread else {}
    return {"id": cid, "name": t.name, **meta}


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
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self) -> None:
            fake.auth.add(self.headers["Authorization"])
            parts = self.path.split("/")  # "", "channels", id[, "messages?limit=1"]
            if self.path == "/users/@me":
                self.answer(200, {"id": BOT})
            elif len(parts) == 3 and parts[2] in fake.channels:
                self.answer(200, _channel(parts[2], fake.channels[parts[2]]))
            elif (
                len(parts) == 4
                and parts[2] in fake.channels
                and parts[3] == "messages?limit=1"
            ):
                newest = fake.channels[parts[2]].newest
                messages: list[dict[str, object]] = (
                    []
                    if newest is None
                    else [
                        {
                            "author": {"id": newest[0]},
                            "timestamp": newest[1].isoformat(),
                        }
                    ]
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
