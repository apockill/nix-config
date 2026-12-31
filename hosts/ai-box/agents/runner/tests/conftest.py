"""What the tests share: the runner's service in a thread, on a scratch socket and state folder,
with the stand-in agent (fake_acp_agent.py) as its harnesses."""

from __future__ import annotations

import asyncio
import json
import sys
import threading
import time
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import Literal

import pytest
from pydantic import BaseModel

# The package from this source tree, wherever pytest runs from (`just test` from the repository's
# root; the nix build from here).
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from agent_runner.api_types import SessionStatus
from agent_runner.base import JsonObject, JsonValue
from agent_runner.client import Client, ClientError
from agent_runner.events import Event
from agent_runner.server import Settings, serve

FAKE = str(Path(__file__).with_name("fake_acp_agent.py"))


def wait_for[T](
    check: Callable[[], T | Literal[False] | None], timeout: float = 15
) -> T:
    """`check`'s first truthy value, asked every 50 ms."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if value := check():
            return value
        time.sleep(0.05)
    raise AssertionError(f"timed out waiting for {check}")


def fake_harness(**env: str) -> JsonObject:
    return {
        "command": [sys.executable, FAKE],
        "env": {**env},
        "transcript": "/t/{cwd_slug}/{session_id}.jsonl",
    }


def dig(value: JsonValue, *path: str | int) -> JsonValue:
    """The value at `path` in JSON, each step an object's key or a list's index."""
    for step in path:
        match value, step:
            case dict(), str():
                value = value[step]
            case list(), int():
                value = value[step]
            case _:
                raise AssertionError(f"no {step!r} in {value!r}")
    return value


def bodies[B: BaseModel](events: list[Event], kind: type[B]) -> list[B]:
    """The bodies of `kind` among `events`, in order."""
    return [e.body for e in events if isinstance(e.body, kind)]


class Service:
    """The runner's service in a thread of its own."""

    def __init__(self, tmp: Path, harnesses: JsonObject) -> None:
        self.tmp = tmp
        self.socket = tmp / "run" / "sock"
        self.state = tmp / "state"
        self.notified = tmp / "notified.txt"
        self.harnesses_file = tmp / "harnesses.json"
        self.harnesses_file.write_text(json.dumps(harnesses))
        self.client = Client(str(self.socket))
        self.thread: threading.Thread | None = None
        self.exit_code: int | None = None

    @property
    def settings(self) -> Settings:
        notify = ["sh", "-c", f'printf "%s\\n" "$1" >> {self.notified}', "notify"]
        return Settings(self.socket, self.state, self.harnesses_file, notify)

    def start(self) -> None:
        loop = asyncio.new_event_loop()
        stop = asyncio.Event()
        self.loop, self.stop_event = loop, stop
        settings = self.settings

        def run() -> None:
            self.exit_code = loop.run_until_complete(serve(settings, stop))

        self.socket.unlink(missing_ok=True)
        self.thread = threading.Thread(target=run, daemon=True)
        self.thread.start()
        # The socket's file is there from its bind, a moment before the server listens.
        wait_for(self.answers)

    def answers(self) -> bool:
        try:
            self.client.harnesses()
        except ClientError:
            return False
        return True

    def stop(self) -> None:
        if self.thread:
            self.loop.call_soon_threadsafe(self.stop_event.set)
            self.thread.join(20)
            self.thread = None

    def call(self, method: str, path: str, body: JsonObject | None = None) -> JsonValue:
        return self.client.call(method, path, body)

    def start_session(
        self, name: str, task: str | None = None, **extra: JsonValue
    ) -> SessionStatus:
        body: JsonObject = {"name": name, "dir": str(self.tmp), **extra}
        if task is not None:
            body["task"] = task
        return self.client.typed(SessionStatus, "POST", "/v1/sessions", body)

    def status(self, name: str) -> SessionStatus:
        return self.client.status(name)

    def wait_state(self, name: str, *states: str) -> SessionStatus:
        def reached() -> SessionStatus | None:
            s = self.status(name)
            return s if s.state in states else None

        return wait_for(reached)

    def events(self, name: str) -> list[Event]:
        stream = self.client.events(f"/v1/sessions/{name}/events?since=0")
        return [e for e in stream if isinstance(e, Event)]

    def agent_log(self) -> list[JsonObject]:
        log = self.tmp / "fake.log"
        return [json.loads(line) for line in log.read_text().splitlines()]


HARNESSES: JsonObject = {
    "steering": fake_harness(FAKE_STEERING="1"),
    "prompted": {**fake_harness(FAKE_STEER_BY_PROMPT="1"), "steer_by_prompt": True},
    "nosignin": fake_harness(FAKE_AUTH="fail-new"),
    "loadonly": fake_harness(FAKE_LOAD_ONLY="1"),
    "configmodel": fake_harness(FAKE_CONFIG_MODEL="1"),
    "token": {**fake_harness(), "pass_env": ["PASSED_TOKEN"]},
    "windowed": {**fake_harness(), "compact_window_env": "WINDOW"},
    "withmodel": {**fake_harness(), "model": "small"},
}


@pytest.fixture
def service(tmp_path: Path) -> Iterator[Service]:
    s = Service(
        tmp_path,
        {
            "default": "fake",
            "harnesses": {
                "fake": fake_harness(FAKE_LOG=str(tmp_path / "fake.log")),
                "auto": {
                    **fake_harness(),
                    "mode": "auto",
                    "claude_trust_file": str(tmp_path / "claude.json"),
                },
                **HARNESSES,
            },
            "refused_env": ["ANTHROPIC_API_KEY"],
        },
    )
    s.start()
    yield s
    s.stop()
