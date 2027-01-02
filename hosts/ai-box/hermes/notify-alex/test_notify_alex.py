"""Tests for notify_alex.py; nothing is sent. Run with `just test`."""

from __future__ import annotations

from pathlib import Path

import notify_alex
import pytest

SENDER = ["--emoji", "🔀", "--from", "merges"]


def test_a_headline_alone() -> None:
    post = notify_alex.layout("🔀", "merges", "Merged it", [], [])
    assert post == "-# 🔀 merges\n\n**Merged it**\n"


def test_details_come_before_links_in_the_order_given() -> None:
    links = ["https://a", "https://b"]
    post = notify_alex.layout("🔀", "merges", "Merged it", ["one", "two"], links)
    assert post == (
        "-# 🔀 merges\n\n**Merged it**\n- one\n- two\n<https://a>\n<https://b>\n"
    )


def test_free_text_is_kept_as_it_is(capsys: pytest.CaptureFixture[str]) -> None:
    text = "--print 'a' \"$HOME\" `id` \\n *\nsecond line"
    args = [*SENDER, "--print", f"--detail={text}", "--detail=-x", "--", text]
    assert notify_alex.main(args) == 0
    assert capsys.readouterr().out == f"-# 🔀 merges\n\n**{text}**\n- {text}\n- -x\n"


@pytest.mark.parametrize(
    ("args", "error"),
    [
        (["--from", "merges", "x"], "required: --emoji"),
        (["--emoji", "🔀", "x"], "required: --from"),
        (["--emoji", "", "--from", "merges", "x"], "--emoji: is empty"),
        (SENDER, "required: HEADLINE"),
        ([*SENDER, ""], "HEADLINE: is empty"),
        ([*SENDER, "two", "words"], "unrecognized arguments: words"),
        ([*SENDER, "--subject", "s", "x"], "unrecognized arguments: --subject"),
        ([*SENDER, "--subject=a b"], "unrecognized arguments: --subject=a b"),
        ([*SENDER, "--det=d", "x"], "unrecognized arguments: --det=d"),
        ([*SENDER, "x", "--link"], "--link: expected one argument"),
    ],
)
def test_wrong_usage_says_why_and_sends_nothing(
    args: list[str],
    error: str,
    capsys: pytest.CaptureFixture[str],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    sent: list[str] = []
    monkeypatch.setattr(notify_alex, "send", sent.append)
    with pytest.raises(SystemExit) as e:
        notify_alex.main(args)
    out, err = capsys.readouterr()
    assert (e.value.code, out, sent) == (2, "", [])
    assert error in err
    assert "usage: notify-alex" in err


def test_a_send_gets_the_secrets_in_its_environment_only(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    hermes, secrets = tmp_path / "hermes", tmp_path / "env"
    hermes.write_text(
        f'#!/bin/sh\ncd {tmp_path}\necho "$DISCORD_BOT_TOKEN $DISCORD_HOME_CHANNEL $OTHER" >got\n'
        'echo "$*" >args\ncat >post\nexit 7\n'
    )
    hermes.chmod(0o755)
    secrets.write_text("OTHER=o\nDISCORD_BOT_TOKEN='t=$(id)'\nDISCORD_HOME_CHANNEL=1\n")
    monkeypatch.setattr(notify_alex, "HERMES", str(hermes))
    monkeypatch.setattr(notify_alex, "SECRETS", secrets)
    assert notify_alex.main([*SENDER, "x"]) == 7
    assert (tmp_path / "got").read_text() == "t=$(id) 1 \n"
    assert (tmp_path / "args").read_text() == "send --quiet --to discord --file -\n"
    assert (tmp_path / "post").read_text() == "-# 🔀 merges\n\n**x**\n"


def test_a_missing_secret_is_named(tmp_path: Path) -> None:
    (tmp_path / "env").write_text("DISCORD_BOT_TOKEN=t\nDISCORD_HOME_CHANNEL=\n")
    with pytest.raises(SystemExit, match="no DISCORD_HOME_CHANNEL in"):
        notify_alex.read_secrets(tmp_path / "env")
