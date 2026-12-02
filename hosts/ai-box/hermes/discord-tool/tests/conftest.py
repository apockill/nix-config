"""What the tests share: the fake Discord with one thread, a secrets file, and run() to call
discord-tool's main against them."""

from __future__ import annotations

import sys
from collections.abc import Callable, Iterator
from pathlib import Path

import pytest

# The package from this source tree, wherever pytest runs from (`just test` from the repository's
# root; the nix build from here).
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from discord_tool import cli
from fake_discord import TOKEN, FakeChannel, FakeDiscord, serve

THREAD = "1577206251329421323"

type Run = Callable[..., int]


@pytest.fixture
def discord() -> Iterator[FakeDiscord]:
    with serve() as fake:
        fake.channels[THREAD] = FakeChannel("jig keep-out")
        yield fake


@pytest.fixture
def secrets(tmp_path: Path) -> Path:
    path = tmp_path / "env"
    path.write_text(f"OTHER=x y\nDISCORD_BOT_TOKEN={TOKEN}\n")
    return path


@pytest.fixture
def run(discord: FakeDiscord, secrets: Path) -> Run:
    def call(*args: str) -> int:
        return cli.main(["--api", discord.url, "--secrets", str(secrets), *args])

    return call
