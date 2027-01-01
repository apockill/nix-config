"""Tests for notify-alex.sh's layout and usage errors; nothing is sent. Run with `just test`."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

SENDER = ["--emoji", "🔀", "--from", "merges"]


def run(*args: str) -> subprocess.CompletedProcess[str]:
    script = str(Path(__file__).with_name("notify-alex.sh"))
    return subprocess.run(
        ["bash", script, "--print", *args], capture_output=True, text=True, check=False
    )


def test_a_headline_alone() -> None:
    assert run(*SENDER, "Merged it").stdout == "-# 🔀 merges\n\n**Merged it**\n"


def test_details_come_before_links_in_the_order_given() -> None:
    parts = ["--link", "https://a", "--detail", "one", "--detail", "two"]
    assert run(*SENDER, *parts, "--link=https://b", "Merged it").stdout == (
        "-# 🔀 merges\n\n**Merged it**\n- one\n- two\n<https://a>\n<https://b>\n"
    )


def test_free_text_is_kept_as_it_is() -> None:
    text = "--print 'a' \"$HOME\" `id` \\n *\nsecond line"
    assert run(*SENDER, f"--detail={text}", "--", text).stdout == (
        f"-# 🔀 merges\n\n**{text}**\n- {text}\n"
    )


@pytest.mark.parametrize(
    ("args", "error"),
    [
        (["--from", "merges", "x"], "--emoji is required"),
        (["--emoji", "🔀", "x"], "--from is required"),
        (SENDER, "one HEADLINE is required"),
        ([*SENDER, ""], "one HEADLINE is required"),
        ([*SENDER, "two", "words"], "one HEADLINE is required"),
        ([*SENDER, "--subject", "s", "x"], "unrecognized option '--subject'"),
        ([*SENDER, "x", "--link"], "option '--link' requires an argument"),
    ],
)
def test_wrong_usage_says_why(args: list[str], error: str) -> None:
    r = run(*args)
    assert (r.returncode, r.stdout) == (2, "")
    assert error in r.stderr
    assert "usage: notify-alex" in r.stderr
