"""discord-tool thread: close (request, hand-off, archive), rename, status."""

from __future__ import annotations

import subprocess
import threading
from pathlib import Path

import pytest
from conftest import THREAD, Runner
from discord_tool.threads import requests_dir
from fake_discord import ALEX, BOT, TOKEN, FakeDiscord, ago


def archive(run: Runner, give_up: float = 5) -> int:
    return run(
        "thread",
        "archive",
        THREAD,
        "--quiet",
        "0.5",
        "--poll",
        "0.1",
        "--give-up",
        str(give_up),
    )


# close: in the turn, only a request


def test_close_records_a_request_and_archives_nothing(
    run: Runner, discord: FakeDiscord, state: Path, subprocesses: list[list[str]]
) -> None:
    assert run("thread", "close", THREAD) == 0
    assert (requests_dir(state) / THREAD).exists()
    assert discord.patches == [] and subprocesses == []


def test_close_fails_in_the_turn_on_a_channel_that_isnt_a_thread(
    run: Runner, discord: FakeDiscord, state: Path, notes: list[str]
) -> None:
    discord.channels[THREAD].is_thread = False
    assert run("thread", "close", THREAD) == 1
    assert not (requests_dir(state) / THREAD).exists()
    assert notes == []


# turn-ended: the hook's hand-off to a user timer


def test_turn_ended_starts_the_archive_for_a_requested_thread_once(
    run: Runner, state: Path, subprocesses: list[list[str]]
) -> None:
    requests_dir(state).mkdir(parents=True)
    (requests_dir(state) / THREAD).touch()
    assert run("thread", "turn-ended", THREAD) == 0
    assert run("thread", "turn-ended", THREAD) == 0
    [cmd] = subprocesses
    assert cmd[:4] == [
        "systemd-run",
        "--user",
        "--collect",
        f"--unit=discord-tool-close-{THREAD}",
    ]
    assert cmd[-4:] == ["discord-tool", "thread", "archive", THREAD]
    assert not any(TOKEN in part for part in cmd)
    assert not (requests_dir(state) / THREAD).exists()


def test_turn_ended_without_a_request_does_nothing(
    run: Runner, subprocesses: list[list[str]]
) -> None:
    assert run("thread", "turn-ended", THREAD) == 0
    assert subprocesses == []


def test_turn_ended_tells_alex_when_the_timer_cant_start(
    run: Runner, state: Path, monkeypatch: pytest.MonkeyPatch, notes: list[str]
) -> None:
    requests_dir(state).mkdir(parents=True)
    (requests_dir(state) / THREAD).touch()
    failed = subprocess.CompletedProcess[str]([], 1, "", "Failed to connect to bus")
    monkeypatch.setattr(subprocess, "run", lambda *_a, **_k: failed)
    assert run("thread", "turn-ended", THREAD) == 1
    assert notes == [
        f"Couldn't close thread <#{THREAD}>: systemd-run: Failed to connect to bus"
    ]


# archive: the user timer


def test_archives_once_the_bots_reply_is_newest_and_quiet(
    run: Runner,
    discord: FakeDiscord,
    notes: list[str],
    capsys: pytest.CaptureFixture[str],
) -> None:
    assert archive(run) == 0
    assert discord.patches == [(THREAD, {"archived": True})]
    assert discord.channels[THREAD].archived
    assert discord.auth == {f"Bot {TOKEN}"}
    assert notes == []
    out = capsys.readouterr()
    assert "archived 'jig keep-out'" in out.out
    assert TOKEN not in out.out + out.err


def test_waits_for_the_reply_to_post_and_settle(
    run: Runner, discord: FakeDiscord
) -> None:
    thread = discord.channels[THREAD]
    thread.newest = (ALEX, ago(60))  # Alex's request; the reply hasn't posted yet

    def reply_posts() -> None:
        thread.newest = (BOT, ago(0))

    threading.Timer(0.3, reply_posts).start()
    assert archive(run) == 0
    assert thread.archived


def test_leaves_it_open_and_tells_alex_when_the_reply_never_posts(
    run: Runner, discord: FakeDiscord, notes: list[str]
) -> None:
    discord.channels[THREAD].newest = (ALEX, ago(60))
    assert archive(run, give_up=0.3) == 1
    assert discord.patches == []
    assert len(notes) == 1 and f"<#{THREAD}>" in notes[0] and "left open" in notes[0]


def test_a_refused_archive_tells_alex(
    run: Runner, discord: FakeDiscord, notes: list[str]
) -> None:
    discord.patch_answer = (403, {"message": "Missing Permissions", "code": 50013})
    assert archive(run) == 1
    assert (
        len(notes) == 1
        and "403 Forbidden (error code: 50013): Missing Permissions" in notes[0]
    )


def test_an_archive_that_didnt_take_tells_alex(
    run: Runner, discord: FakeDiscord, notes: list[str]
) -> None:
    discord.ignore_patch = True
    assert archive(run) == 1
    assert len(notes) == 1 and "still reads open" in notes[0]


def test_an_already_archived_thread_is_left_alone(
    run: Runner, discord: FakeDiscord
) -> None:
    discord.channels[THREAD].archived = True
    assert archive(run) == 0
    assert discord.patches == []


# rename


def test_rename(
    run: Runner, discord: FakeDiscord, capsys: pytest.CaptureFixture[str]
) -> None:
    assert run("thread", "rename", THREAD, "  Cal jig: keep-out removed ") == 0
    assert discord.patches == [
        (THREAD, {"name": "Cal jig: keep-out removed", "archived": False})
    ]
    assert discord.channels[THREAD].name == "Cal jig: keep-out removed"
    assert not discord.channels[THREAD].archived
    assert (
        capsys.readouterr().out
        == "renamed 'jig keep-out' to 'Cal jig: keep-out removed'\n"
    )


def test_renaming_an_archived_thread_leaves_it_archived(
    run: Runner, discord: FakeDiscord
) -> None:
    discord.channels[THREAD].archived = True
    assert run("thread", "rename", THREAD, "new") == 0
    assert discord.patches == [
        (THREAD, {"name": "new", "archived": False}),
        (THREAD, {"archived": True}),
    ]
    assert discord.channels[THREAD].name == "new" and discord.channels[THREAD].archived


def test_rename_reports_discords_rate_limit(
    run: Runner,
    discord: FakeDiscord,
    capsys: pytest.CaptureFixture[str],
    notes: list[str],
) -> None:
    discord.patch_answer = (
        429,
        {
            "message": "You are being rate limited.",
            "retry_after": 412.6,
            "global": False,
        },
    )
    assert run("thread", "rename", THREAD, "new") == 1
    assert "rate limited by Discord; retry in 413 s" in capsys.readouterr().err
    assert discord.channels[THREAD].name == "jig keep-out"
    assert notes == []  # Hermes is in the turn and reports it itself


def test_a_rename_that_didnt_take_fails(
    run: Runner, discord: FakeDiscord, capsys: pytest.CaptureFixture[str]
) -> None:
    discord.ignore_patch = True
    assert run("thread", "rename", THREAD, "new") == 1
    assert "reads 'jig keep-out'" in capsys.readouterr().err


@pytest.mark.parametrize("name", ["", "   ", "x" * 101])
def test_rename_refuses_a_name_discord_wouldnt_take(
    run: Runner, discord: FakeDiscord, name: str
) -> None:
    assert run("thread", "rename", THREAD, name) == 1
    assert discord.patches == []


# status


def test_status(
    run: Runner, discord: FakeDiscord, capsys: pytest.CaptureFixture[str]
) -> None:
    discord.channels[THREAD].newest = None
    assert run("thread", "status", THREAD) == 0
    assert (
        capsys.readouterr().out
        == "jig keep-out: archived=False newest_from_bot=False\n"
    )
