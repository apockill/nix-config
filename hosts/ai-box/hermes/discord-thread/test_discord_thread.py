"""Tests for discord_thread.py and hook/handler.py against a fake Discord API. Run with `just test`."""

from __future__ import annotations

import importlib.util
import json
import subprocess
import threading
from collections.abc import Iterator
from datetime import UTC, datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from types import ModuleType
from typing import override

import discord_thread
import pytest

BOT = "111"
ALEX = "222"
THREAD = "1577206251329421323"
TOKEN = "test-token"


def ago(seconds: float) -> datetime:
    return datetime.now(UTC) - timedelta(seconds=seconds)


class FakeDiscord:
    """One thread; records PATCHes and the Authorization headers it saw."""

    def __init__(self) -> None:
        self.archived = False
        self.is_thread = True
        # (author id, posted at) of the newest message, or None for an empty thread.
        self.newest: tuple[str, datetime] | None = (BOT, ago(60))
        self.patches: list[dict[str, bool]] = []
        self.auth: set[str] = set()
        self.fail_patch = False
        # A PATCH that answers 200 but doesn't archive (the read-back must catch it).
        self.ignore_patch = False


@pytest.fixture
def discord() -> Iterator[tuple[FakeDiscord, str]]:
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
            if self.path == "/users/@me":
                self.answer(200, {"id": BOT})
            elif self.path == f"/channels/{THREAD}":
                meta = (
                    {"thread_metadata": {"archived": fake.archived}}
                    if fake.is_thread
                    else {}
                )
                self.answer(200, {"id": THREAD, "name": "jig keep-out", **meta})
            elif self.path == f"/channels/{THREAD}/messages?limit=1":
                if fake.newest is None:
                    self.answer(200, [])
                    return
                author, at = fake.newest
                self.answer(
                    200, [{"author": {"id": author}, "timestamp": at.isoformat()}]
                )
            else:
                self.answer(404, {"message": "Unknown Channel"})

        def do_PATCH(self) -> None:
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            fake.patches.append(body)
            if fake.fail_patch:
                self.answer(403, {"message": "Missing Permissions"})
                return
            if not fake.ignore_patch:
                fake.archived = body["archived"]
            self.answer(200, {"id": THREAD})

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    yield fake, f"http://127.0.0.1:{server.server_address[1]}"
    server.shutdown()


@pytest.fixture
def secrets(tmp_path: Path) -> Path:
    path = tmp_path / "env"
    path.write_text(f"OTHER=x y\nDISCORD_BOT_TOKEN={TOKEN}\n")
    return path


@pytest.fixture
def requests(tmp_path: Path) -> Path:
    return tmp_path / "requests"


@pytest.fixture
def notes(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    sent: list[str] = []
    monkeypatch.setattr(discord_thread, "notify", sent.append)
    return sent


@pytest.fixture
def systemd_run(monkeypatch: pytest.MonkeyPatch) -> list[list[str]]:
    calls: list[list[str]] = []

    def fake_run(cmd: list[str], **_: object) -> subprocess.CompletedProcess[str]:
        calls.append(cmd)
        return subprocess.CompletedProcess(cmd, 0, "", "")

    monkeypatch.setattr(subprocess, "run", fake_run)
    return calls


def run(api: str, secrets: Path, requests: Path, *args: str) -> int:
    return discord_thread.main(
        ["--api", api, "--secrets", str(secrets), "--requests", str(requests), *args]
    )


def archive(api: str, secrets: Path, give_up: float = 5) -> int:
    args = [
        "archive",
        THREAD,
        "--quiet",
        "0.5",
        "--poll",
        "0.1",
        "--give-up",
        str(give_up),
    ]
    return run(api, secrets, Path("/nonexistent"), *args)


def test_close_records_a_request_and_archives_nothing(
    discord: tuple[FakeDiscord, str],
    secrets: Path,
    requests: Path,
    systemd_run: list[list[str]],
) -> None:
    fake, api = discord
    assert run(api, secrets, requests, "close", THREAD) == 0
    assert (requests / THREAD).exists()
    assert fake.patches == [] and systemd_run == []


def test_close_fails_in_the_turn_on_a_channel_that_isnt_a_thread(
    discord: tuple[FakeDiscord, str], secrets: Path, requests: Path, notes: list[str]
) -> None:
    fake, api = discord
    fake.is_thread = False
    assert run(api, secrets, requests, "close", THREAD) == 1
    assert not (requests / THREAD).exists()
    assert notes == []


def test_turn_ended_starts_the_archive_for_a_requested_thread_once(
    secrets: Path, requests: Path, systemd_run: list[list[str]]
) -> None:
    requests.mkdir()
    (requests / THREAD).touch()
    assert run("http://127.0.0.1:9", secrets, requests, "turn-ended", THREAD) == 0
    assert run("http://127.0.0.1:9", secrets, requests, "turn-ended", THREAD) == 0
    [cmd] = systemd_run
    assert cmd[:4] == [
        "systemd-run",
        "--user",
        "--collect",
        f"--unit=discord-thread-close-{THREAD}",
    ]
    assert cmd[-3:] == ["discord-thread", "archive", THREAD]
    assert not any(TOKEN in part for part in cmd)
    assert not (requests / THREAD).exists()


def test_turn_ended_without_a_request_does_nothing(
    secrets: Path, requests: Path, systemd_run: list[list[str]]
) -> None:
    assert run("http://127.0.0.1:9", secrets, requests, "turn-ended", THREAD) == 0
    assert systemd_run == []


def test_turn_ended_tells_alex_when_the_timer_cant_start(
    secrets: Path, requests: Path, monkeypatch: pytest.MonkeyPatch, notes: list[str]
) -> None:
    requests.mkdir()
    (requests / THREAD).touch()
    failed = subprocess.CompletedProcess[str]([], 1, "", "Failed to connect to bus")
    monkeypatch.setattr(subprocess, "run", lambda *_a, **_k: failed)
    assert run("http://127.0.0.1:9", secrets, requests, "turn-ended", THREAD) == 1
    assert len(notes) == 1 and "Failed to connect to bus" in notes[0]


def test_archives_once_the_bots_reply_is_newest_and_quiet(
    discord: tuple[FakeDiscord, str],
    secrets: Path,
    notes: list[str],
    capsys: pytest.CaptureFixture[str],
) -> None:
    fake, api = discord
    assert archive(api, secrets) == 0
    assert fake.patches == [{"archived": True}]
    assert fake.archived
    assert fake.auth == {f"Bot {TOKEN}"}
    assert notes == []
    out = capsys.readouterr()
    assert "archived 'jig keep-out'" in out.out
    assert TOKEN not in out.out + out.err


def test_waits_for_the_reply_to_post_and_settle(
    discord: tuple[FakeDiscord, str], secrets: Path, notes: list[str]
) -> None:
    fake, api = discord
    fake.newest = (ALEX, ago(60))  # Alex's request; the reply hasn't posted yet

    def reply_posts() -> None:
        fake.newest = (BOT, ago(0))

    threading.Timer(0.3, reply_posts).start()
    assert archive(api, secrets) == 0
    assert fake.archived


def test_leaves_it_open_and_tells_alex_when_the_reply_never_posts(
    discord: tuple[FakeDiscord, str], secrets: Path, notes: list[str]
) -> None:
    fake, api = discord
    fake.newest = (ALEX, ago(60))
    assert archive(api, secrets, give_up=0.3) == 1
    assert fake.patches == []
    assert len(notes) == 1 and f"<#{THREAD}>" in notes[0] and "left open" in notes[0]


def test_a_refused_archive_tells_alex(
    discord: tuple[FakeDiscord, str], secrets: Path, notes: list[str]
) -> None:
    fake, api = discord
    fake.fail_patch = True
    assert archive(api, secrets) == 1
    assert len(notes) == 1 and "HTTP 403" in notes[0]


def test_an_archive_that_didnt_take_tells_alex(
    discord: tuple[FakeDiscord, str], secrets: Path, notes: list[str]
) -> None:
    fake, api = discord
    fake.ignore_patch = True
    assert archive(api, secrets) == 1
    assert len(notes) == 1 and "still reads open" in notes[0]


def test_an_already_archived_thread_is_left_alone(
    discord: tuple[FakeDiscord, str], secrets: Path, notes: list[str]
) -> None:
    fake, api = discord
    fake.archived = True
    assert archive(api, secrets) == 0
    assert fake.patches == []


def test_status(
    discord: tuple[FakeDiscord, str],
    secrets: Path,
    requests: Path,
    capsys: pytest.CaptureFixture[str],
) -> None:
    fake, api = discord
    fake.newest = None
    assert run(api, secrets, requests, "status", THREAD) == 0
    assert (
        capsys.readouterr().out
        == "jig keep-out: archived=False newest_from_bot=False\n"
    )


def test_bad_input(secrets: Path, requests: Path, tmp_path: Path) -> None:
    assert run("http://127.0.0.1:9", secrets, requests, "status", "not-an-id") == 2
    assert (
        run("http://127.0.0.1:9", tmp_path / "missing", requests, "status", THREAD) == 1
    )
    assert (
        run("http://127.0.0.1:9", secrets, requests, "status", THREAD) == 1
    )  # nothing listening


@pytest.fixture
def handler(requests: Path, monkeypatch: pytest.MonkeyPatch) -> ModuleType:
    spec = importlib.util.spec_from_file_location(
        "handler", Path(__file__).parent / "hook" / "handler.py"
    )
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    monkeypatch.setattr(module, "REQUESTS", requests)
    return module


def test_the_hook_and_the_command_share_the_requests_directory(
    handler: ModuleType,
) -> None:
    spec = importlib.util.spec_from_file_location(
        "fresh", Path(__file__).parent / "hook" / "handler.py"
    )
    assert spec is not None and spec.loader is not None
    fresh = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(fresh)
    assert fresh.REQUESTS == discord_thread.REQUESTS


def test_the_hook_hands_a_requested_thread_to_turn_ended(
    handler: ModuleType, requests: Path, systemd_run: list[list[str]]
) -> None:
    requests.mkdir()
    (requests / THREAD).touch()
    handler.handle(
        "agent:end", {"platform": "telegram", "chat_id": THREAD, "thread_id": ""}
    )
    handler.handle(
        "agent:end", {"platform": "discord", "chat_id": "999", "thread_id": ""}
    )
    assert systemd_run == []
    handler.handle(
        "agent:end", {"platform": "discord", "chat_id": THREAD, "thread_id": THREAD}
    )
    assert systemd_run == [["discord-thread", "turn-ended", THREAD]]
