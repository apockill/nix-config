"""Tests for cron-jobs.sh, against a fake `hermes` that edits jobs.json. Run with `just test`."""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

# Logs each verb and the last prompt; `create` adds the job.
FAKE_HERMES = """#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
home, verb = Path(os.environ["HERMES_HOME"]), sys.argv[2]
with (home / "calls").open("a") as f:
    f.write(verb + " ")
prompt = sys.argv[-1] if verb == "create" else sys.argv[sys.argv.index("--prompt") + 1]
(home / "prompt").write_text(prompt)
jobs = home / "cron" / "jobs.json"
data = json.loads(jobs.read_text()) if jobs.exists() else {"jobs": []}
if verb == "create":
    data["jobs"].append({"id": "new", "name": sys.argv[4], "enabled": True, "state": "scheduled"})
jobs.write_text(json.dumps(data))
"""
JOB = {
    "schedule": "every 5m",
    "prompt": "p",
    "emoji": "🦾",
    "deliver": "discord",
    "model": "m",
}
NOTIFY_ALEX = Path(__file__).with_name("notify-alex") / "notify_alex.py"


def declare(tmp: Path, jobs: str | None) -> tuple[int, str]:
    """Runs the script; its exit code and the verbs it called."""
    (tmp / "cron").mkdir()
    if jobs is not None:
        (tmp / "cron" / "jobs.json").write_text(jobs)
    (tmp / "hermes").write_text(FAKE_HERMES)
    (tmp / "hermes").chmod(0o755)
    (tmp / "notify-alex").write_text(
        f'#!/bin/sh\nexec {sys.executable} {NOTIFY_ALEX} "$@"\n'
    )
    (tmp / "notify-alex").chmod(0o755)
    job = {**JOB, "name": "arm-alert", "provider": "anthropic", "script": "s.py"}
    (tmp / "job.json").write_text(json.dumps(job))
    r = subprocess.run(
        ["bash", str(Path(__file__).with_name("cron-jobs.sh"))],
        env={
            **os.environ,
            "PATH": f"{tmp}:{os.environ['PATH']}",
            "HERMES_HOME": str(tmp),
            "JOB": str(tmp / "job.json"),
        },
        capture_output=True,
        text=True,
        check=False,
    )
    calls = tmp / "calls"
    return r.returncode, calls.read_text() if calls.exists() else ""


def existing(state: str, enabled: bool) -> str:
    job = {"id": "a1", "name": "arm-alert", "enabled": enabled, "state": state}
    return json.dumps({"jobs": [job]})


def test_a_new_job_is_created(tmp_path: Path) -> None:
    assert declare(tmp_path, None) == (0, "create ")


@pytest.mark.parametrize(("state", "enabled"), [("scheduled", True), ("paused", False)])
def test_an_existing_job_is_edited_only(
    tmp_path: Path, state: str, enabled: bool
) -> None:
    assert declare(tmp_path, existing(state, enabled)) == (0, "edit ")


@pytest.mark.parametrize("jobs", [None, existing("scheduled", True)])
def test_the_prompt_ends_with_the_layout_notify_alex_makes(
    tmp_path: Path, jobs: str | None
) -> None:
    declare(tmp_path, jobs)
    prompt = (tmp_path / "prompt").read_text()
    assert prompt.startswith("p\n\n")
    assert "\n\n-# 🦾 arm-alert\n\n**ONE-LINE HEADLINE**\n- DETAIL\n" in prompt


@pytest.mark.parametrize("text", ["{not json", '{"jobs": 3}'])
def test_an_unreadable_jobs_file_fails_without_creating(
    tmp_path: Path, text: str
) -> None:
    code, calls = declare(tmp_path, text)
    assert code != 0
    assert calls == ""
