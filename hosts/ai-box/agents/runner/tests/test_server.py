"""server.py: the service's settings, and serving until it's told to stop."""

from __future__ import annotations

import asyncio
import json
import stat
from pathlib import Path

import pytest
from agent_runner.client import Client
from agent_runner.config import RESTART_EXIT
from agent_runner.server import SettingMissing, Settings, serve
from conftest import fake_harness
from pydantic import ValidationError

ENV = {
    "AGENT_RUNNER_SOCKET": "/run/s",
    "AGENT_RUNNER_STATE": "/state",
    "AGENT_RUNNER_HARNESSES": "/harnesses.json",
    "AGENT_RUNNER_NOTIFY": "notify-alex",
}


def test_settings_from_the_environment() -> None:
    s = Settings.from_env({**ENV, "AGENT_RUNNER_NOTIFY": "notify-alex --quiet"})
    assert s == Settings(
        Path("/run/s"),
        Path("/state"),
        Path("/harnesses.json"),
        ["notify-alex", "--quiet"],
    )


@pytest.mark.parametrize("missing", sorted(ENV))
def test_a_missing_setting(missing: str) -> None:
    env = {k: v for k, v in ENV.items() if k != missing}
    with pytest.raises(SettingMissing, match=f"{missing} isn't set"):
        Settings.from_env(env)
    with pytest.raises(SettingMissing):
        Settings.from_env({**env, missing: ""})


def settings(tmp: Path, harnesses: object) -> Settings:
    (tmp / "harnesses.json").write_text(json.dumps(harnesses))
    return Settings(
        tmp / "run" / "sock", tmp / "state", tmp / "harnesses.json", ["true"]
    )


def test_serve_until_stopped(tmp_path: Path) -> None:
    s = settings(tmp_path, {"default": "fake", "harnesses": {"fake": fake_harness()}})
    s.socket.parent.mkdir()
    s.socket.write_text("a stale socket")

    async def go() -> int:
        stop = asyncio.Event()
        task = asyncio.create_task(serve(s, stop))
        while not s.socket.is_socket():
            await asyncio.sleep(0.02)
        assert stat.S_IMODE(s.socket.stat().st_mode) == 0o600
        harnesses = await asyncio.to_thread(Client(str(s.socket)).harnesses)
        assert harnesses.default == "fake" and harnesses.harnesses == ["fake"]
        stop.set()
        return await task

    assert asyncio.run(go()) == 0


def test_restart_exits_for_systemd(tmp_path: Path) -> None:
    s = settings(tmp_path, {"default": "fake", "harnesses": {"fake": fake_harness()}})

    async def go() -> int:
        task = asyncio.create_task(serve(s, asyncio.Event()))
        while not s.socket.is_socket():
            await asyncio.sleep(0.02)
        restarting = await asyncio.to_thread(Client(str(s.socket)).restart)
        assert restarting.restarting is True
        return await asyncio.wait_for(task, 10)

    assert asyncio.run(go()) == RESTART_EXIT


def test_a_bad_harnesses_file_stops_the_service(tmp_path: Path) -> None:
    s = settings(tmp_path, {"default": "fake", "harnesses": {"fake": {"cmd": ["x"]}}})
    with pytest.raises(ValidationError, match="Extra inputs are not permitted"):
        asyncio.run(serve(s, asyncio.Event()))
    s = settings(tmp_path, {"default": "nobody", "harnesses": {"fake": fake_harness()}})
    with pytest.raises(ValueError, match="default harness 'nobody' isn't defined"):
        asyncio.run(serve(s, asyncio.Event()))
    assert not s.socket.exists()
