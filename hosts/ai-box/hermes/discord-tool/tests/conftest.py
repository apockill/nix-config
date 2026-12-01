"""What the tests share: the fake Discord, a secrets file, a state folder, a recorder for Alex's
notes and for subprocess.run, and run() to call discord-tool's main against them."""

from __future__ import annotations

import subprocess
import sys
from collections.abc import Iterator
from pathlib import Path

import pytest

# The package from this source tree, wherever pytest runs from (`just test` from the repository's
# root; the nix build from here).
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from discord_tool import cli
from discord_tool.context import Context
from fake_discord import TOKEN, FakeDiscord, FakeThread, serve

THREAD = "1577206251329421323"


@pytest.fixture
def discord() -> Iterator[FakeDiscord]:
    with serve() as fake:
        fake.channels[THREAD] = FakeThread("jig keep-out")
        yield fake


@pytest.fixture
def secrets(tmp_path: Path) -> Path:
    path = tmp_path / "env"
    path.write_text(f"OTHER=x y\nDISCORD_BOT_TOKEN={TOKEN}\n")
    return path


@pytest.fixture
def state(tmp_path: Path) -> Path:
    return tmp_path / "state"


@pytest.fixture
def notes(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    sent: list[str] = []
    monkeypatch.setattr(Context, "notify", lambda _self, text: sent.append(text))
    return sent


@pytest.fixture
def subprocesses(monkeypatch: pytest.MonkeyPatch) -> list[list[str]]:
    """subprocess.run, recorded and answering success."""
    calls: list[list[str]] = []

    def fake_run(cmd: list[str], **_: object) -> subprocess.CompletedProcess[str]:
        calls.append(cmd)
        return subprocess.CompletedProcess(cmd, 0, "", "")

    monkeypatch.setattr(subprocess, "run", fake_run)
    return calls


class Runner:
    def __init__(self, discord: FakeDiscord, secrets: Path, state: Path) -> None:
        self.base = [
            "--api",
            discord.url,
            "--secrets",
            str(secrets),
            "--state",
            str(state),
        ]

    def __call__(self, *args: str) -> int:
        return cli.main([*self.base, *args])


@pytest.fixture
def run(discord: FakeDiscord, secrets: Path, state: Path, notes: list[str]) -> Runner:
    return Runner(discord, secrets, state)
