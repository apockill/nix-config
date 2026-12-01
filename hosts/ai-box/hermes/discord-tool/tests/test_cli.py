"""The gateway hook (hook/handler.py) and the CLI's shared behaviour."""

from __future__ import annotations

import importlib.util
from pathlib import Path
from types import ModuleType

import pytest
from conftest import THREAD, Runner
from discord_tool import cli
from discord_tool.context import STATE
from discord_tool.threads import requests_dir

HANDLER = Path(__file__).resolve().parents[1] / "hook" / "handler.py"


def load_handler() -> ModuleType:
    spec = importlib.util.spec_from_file_location("handler", HANDLER)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_the_hook_and_the_command_share_the_requests_folder() -> None:
    assert requests_dir(STATE) == load_handler().REQUESTS


def test_the_hook_hands_only_a_requested_discord_thread_on(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, subprocesses: list[list[str]]
) -> None:
    handler = load_handler()
    monkeypatch.setattr(handler, "REQUESTS", tmp_path)
    (tmp_path / THREAD).touch()
    handler.handle(
        "agent:end", {"platform": "telegram", "chat_id": THREAD, "thread_id": ""}
    )
    handler.handle(
        "agent:end", {"platform": "discord", "chat_id": "999", "thread_id": ""}
    )
    assert subprocesses == []
    handler.handle(
        "agent:end", {"platform": "discord", "chat_id": THREAD, "thread_id": THREAD}
    )
    assert subprocesses == [["discord-tool", "thread", "turn-ended", THREAD]]


def test_every_group_has_a_name_help_and_register() -> None:
    for group in cli.GROUPS:
        assert (
            isinstance(group.NAME, str)
            and isinstance(group.HELP, str)
            and callable(group.register)
        )


def test_help_lists_the_groups(capsys: pytest.CaptureFixture[str]) -> None:
    with pytest.raises(SystemExit):
        cli.main(["--help"])
    assert "thread" in capsys.readouterr().out


def test_a_bad_thread_id_is_a_usage_error(run: Runner) -> None:
    with pytest.raises(SystemExit) as e:
        run("thread", "status", "not-an-id")
    assert e.value.code == 2


def test_missing_secrets_and_no_discord_fail_cleanly(
    tmp_path: Path, secrets: Path
) -> None:
    base = ["--state", str(tmp_path / "state"), "thread", "status", THREAD]
    assert (
        cli.main(
            [
                "--api",
                "http://127.0.0.1:9",
                "--secrets",
                str(tmp_path / "missing"),
                *base,
            ]
        )
        == 1
    )
    assert (
        cli.main(["--api", "http://127.0.0.1:9", "--secrets", str(secrets), *base]) == 1
    )
