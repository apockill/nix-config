"""discord-tool against the fake Discord: thread rename and list, message react, the CLI."""

from __future__ import annotations

from pathlib import Path

import pytest
from conftest import THREAD, Run
from discord_tool import cli
from fake_discord import TOKEN, FakeChannel, FakeDiscord, ago

# thread rename


def test_rename(
    run: Run, discord: FakeDiscord, capsys: pytest.CaptureFixture[str]
) -> None:
    assert run("thread", "rename", THREAD, "  Closed: jig keep-out ") == 0
    assert discord.patches == [
        (THREAD, {"name": "Closed: jig keep-out", "archived": False})
    ]
    assert discord.channels[THREAD].name == "Closed: jig keep-out"
    assert discord.auth == {f"Bot {TOKEN}"}
    out = capsys.readouterr()
    assert out.out == "renamed 'jig keep-out' to 'Closed: jig keep-out'\n"
    assert TOKEN not in out.out + out.err


def test_renaming_an_archived_thread_leaves_it_archived(
    run: Run, discord: FakeDiscord
) -> None:
    discord.channels[THREAD].archived = True
    assert run("thread", "rename", THREAD, "new") == 0
    assert discord.patches == [
        (THREAD, {"name": "new", "archived": False}),
        (THREAD, {"archived": True}),
    ]
    assert discord.channels[THREAD].name == "new" and discord.channels[THREAD].archived


def test_rename_reports_discords_rate_limit(
    run: Run, discord: FakeDiscord, capsys: pytest.CaptureFixture[str]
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


def test_a_rename_that_didnt_take_fails(
    run: Run, discord: FakeDiscord, capsys: pytest.CaptureFixture[str]
) -> None:
    discord.ignore_writes = True
    assert run("thread", "rename", THREAD, "new") == 1
    assert "reads 'jig keep-out'" in capsys.readouterr().err


@pytest.mark.parametrize("name", ["", "   ", "x" * 101])
def test_rename_refuses_a_name_discord_wouldnt_take(
    run: Run, discord: FakeDiscord, name: str
) -> None:
    assert run("thread", "rename", THREAD, name) == 1
    assert discord.patches == []


def test_rename_refuses_a_channel_that_isnt_a_thread(
    run: Run, discord: FakeDiscord, capsys: pytest.CaptureFixture[str]
) -> None:
    discord.channels[THREAD].is_thread = False
    assert run("thread", "rename", THREAD, "new") == 1
    assert "is not a thread" in capsys.readouterr().err
    assert discord.patches == []


# thread list


def test_list_shows_open_threads_most_recent_first(
    run: Run, discord: FakeDiscord, capsys: pytest.CaptureFixture[str]
) -> None:
    discord.channels["5"] = FakeChannel("older", last_message=ago(300))
    discord.channels["6"] = FakeChannel("archived", archived=True)
    discord.channels["7"] = FakeChannel("a channel", is_thread=False)
    assert run("thread", "list") == 0
    assert capsys.readouterr().out == (
        f"{THREAD}  jig keep-out  (last message 1 min ago)\n5  older  (last message 5 h 0 min ago)\n"
    )


# message react


def test_react(
    run: Run, discord: FakeDiscord, capsys: pytest.CaptureFixture[str]
) -> None:
    assert run("message", "react", THREAD, "42", "✅") == 0
    assert discord.reactions == {(THREAD, "42", "✅")}
    assert capsys.readouterr().out == "reacted ✅ to message 42\n"


def test_a_reaction_that_didnt_take_fails(
    run: Run, discord: FakeDiscord, capsys: pytest.CaptureFixture[str]
) -> None:
    discord.ignore_writes = True
    assert run("message", "react", THREAD, "42", "✅") == 1
    assert "doesn't show the bot's ✅" in capsys.readouterr().err


# the CLI


def test_help_lists_the_groups(capsys: pytest.CaptureFixture[str]) -> None:
    with pytest.raises(SystemExit):
        cli.main(["--help"])
    out = capsys.readouterr().out
    assert all(group.NAME in out for group in cli.GROUPS)


def test_a_bad_id_is_a_usage_error(run: Run) -> None:
    with pytest.raises(SystemExit) as e:
        run("thread", "rename", "not-an-id", "new")
    assert e.value.code == 2


def test_missing_secrets_and_no_discord_fail_cleanly(
    tmp_path: Path, secrets: Path
) -> None:
    args = ["thread", "rename", THREAD, "new"]
    assert (
        cli.main(
            [
                "--api",
                "http://127.0.0.1:9",
                "--secrets",
                str(tmp_path / "missing"),
                *args,
            ]
        )
        == 1
    )
    assert (
        cli.main(["--api", "http://127.0.0.1:9", "--secrets", str(secrets), *args]) == 1
    )
