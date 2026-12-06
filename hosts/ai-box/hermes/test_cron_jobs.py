"""Tests for cron-jobs.sh, against a fake `hermes` that edits jobs.json. Run with `just test`."""

from __future__ import annotations

import json
import os
import subprocess
from pathlib import Path

import pytest

# Logs each verb; `create` adds the job, `resume` schedules it unless RESUME_IGNORED is set.
FAKE_HERMES = """#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
home, verb = Path(os.environ["HERMES_HOME"]), sys.argv[2]
with (home / "calls").open("a") as f:
    f.write(verb + " ")
jobs = home / "cron" / "jobs.json"
data = json.loads(jobs.read_text()) if jobs.exists() else {"jobs": []}
if verb == "create":
    data["jobs"].append({"id": "new", "name": sys.argv[4], "enabled": True, "state": "scheduled"})
elif verb == "resume" and not os.environ.get("RESUME_IGNORED"):
    data["jobs"][0].update(enabled=True, state="scheduled")
jobs.write_text(json.dumps(data))
"""
JOB = {"schedule": "every 5m", "prompt": "p", "deliver": "discord", "model": "m"}


def declare(tmp: Path, jobs: str | None, **env: str) -> tuple[int, str, str]:
    """Runs the script; its exit code, stderr and the verbs it called."""
    (tmp / "cron").mkdir()
    if jobs is not None:
        (tmp / "cron" / "jobs.json").write_text(jobs)
    (tmp / "hermes").write_text(FAKE_HERMES)
    (tmp / "hermes").chmod(0o755)
    job = {**JOB, "name": "arm-alert", "provider": "anthropic", "script": "s.py"}
    (tmp / "job.json").write_text(json.dumps(job))
    r = subprocess.run(
        ["bash", str(Path(__file__).with_name("cron-jobs.sh"))],
        env={
            **os.environ,
            **env,
            "PATH": f"{tmp}:{os.environ['PATH']}",
            "HERMES_HOME": str(tmp),
            "JOB": str(tmp / "job.json"),
        },
        capture_output=True,
        text=True,
        check=False,
    )
    calls = tmp / "calls"
    return r.returncode, r.stderr, calls.read_text() if calls.exists() else ""


def existing(state: str, enabled: bool) -> str:
    job = {"id": "a1", "name": "arm-alert", "enabled": enabled, "state": state}
    return json.dumps({"jobs": [job]})


def test_a_new_job_is_created(tmp_path: Path) -> None:
    assert declare(tmp_path, None) == (0, "", "create ")


def test_a_scheduled_job_is_edited_only(tmp_path: Path) -> None:
    assert declare(tmp_path, existing("scheduled", True)) == (0, "", "edit ")


def test_a_paused_job_is_resumed(tmp_path: Path) -> None:
    assert declare(tmp_path, existing("paused", False)) == (0, "", "edit resume ")


def test_a_job_left_paused_fails(tmp_path: Path) -> None:
    code, err, _ = declare(tmp_path, existing("paused", False), RESUME_IGNORED="1")
    assert code == 1
    assert "arm-alert is not scheduled (enabled, state: false paused)" in err


@pytest.mark.parametrize("text", ["{not json", '{"jobs": 3}'])
def test_an_unreadable_jobs_file_fails_without_creating(
    tmp_path: Path, text: str
) -> None:
    code, _, calls = declare(tmp_path, text)
    assert code != 0
    assert calls == ""
