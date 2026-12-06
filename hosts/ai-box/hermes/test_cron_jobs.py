"""Tests for cron-jobs.sh, against a fake `hermes` that edits jobs.json. Run with `just test`."""

from __future__ import annotations

import json
import os
import subprocess
from pathlib import Path

import pytest

SCRIPT = Path(__file__).with_name("cron-jobs.sh")
FAKE_HERMES = """#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
home = Path(os.environ["HERMES_HOME"])
with (home / "calls").open("a") as f:
    f.write(" ".join(sys.argv[2:3]) + "\\n")
jobs = home / "cron" / "jobs.json"
verb = sys.argv[2]
if verb == "create":
    jobs.parent.mkdir(exist_ok=True)
    data = json.loads(jobs.read_text()) if jobs.exists() else {"jobs": []}
    data["jobs"].append({"id": "new", "name": sys.argv[4], "enabled": True, "state": "scheduled"})
    jobs.write_text(json.dumps(data))
elif verb == "resume" and not os.environ.get("RESUME_IGNORED"):
    data = json.loads(jobs.read_text())
    for j in data["jobs"]:
        if j["id"] == sys.argv[3]:
            j.update(enabled=True, state="scheduled")
    jobs.write_text(json.dumps(data))
"""


def declare(
    tmp: Path, jobs: object | str | None, **env: str
) -> tuple[subprocess.CompletedProcess[str], list[str]]:
    home = tmp / "hermes"
    (home / "cron").mkdir(parents=True)
    if jobs is not None:
        text = jobs if isinstance(jobs, str) else json.dumps({"jobs": jobs})
        (home / "cron" / "jobs.json").write_text(text)
    bin_dir = tmp / "bin"
    bin_dir.mkdir()
    (bin_dir / "hermes").write_text(FAKE_HERMES)
    (bin_dir / "hermes").chmod(0o755)
    job = tmp / "job.json"
    job.write_text(
        json.dumps(
            {
                "name": "arm-alert",
                "schedule": "every 5m",
                "prompt": "p",
                "deliver": "discord",
                "model": "m",
                "provider": "anthropic",
                "script": "arm-alert-monitor.py",
            }
        )
    )
    r = subprocess.run(
        ["bash", str(SCRIPT)],
        env={
            **os.environ,
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "HERMES_HOME": str(home),
            "JOB": str(job),
            **env,
        },
        capture_output=True,
        text=True,
        check=False,
    )
    calls = home / "calls"
    return r, calls.read_text().split() if calls.exists() else []


def job(state: str, enabled: bool) -> dict[str, object]:
    return {"id": "a1", "name": "arm-alert", "enabled": enabled, "state": state}


def test_a_new_job_is_created(tmp_path: Path) -> None:
    r, calls = declare(tmp_path, None)
    assert r.returncode == 0, r.stderr
    assert calls == ["create"]


def test_a_scheduled_job_is_edited_only(tmp_path: Path) -> None:
    r, calls = declare(tmp_path, [job("scheduled", True)])
    assert r.returncode == 0, r.stderr
    assert calls == ["edit"]


def test_a_paused_job_is_resumed(tmp_path: Path) -> None:
    r, calls = declare(tmp_path, [job("paused", False)])
    assert r.returncode == 0, r.stderr
    assert calls == ["edit", "resume"]


def test_a_job_left_paused_fails(tmp_path: Path) -> None:
    r, _ = declare(tmp_path, [job("paused", False)], RESUME_IGNORED="1")
    assert r.returncode == 1
    assert "arm-alert is not scheduled (enabled, state: false paused)" in r.stderr


@pytest.mark.parametrize("text", ["{not json", '{"jobs": 3}'])
def test_an_unreadable_jobs_file_fails_without_creating(
    tmp_path: Path, text: str
) -> None:
    r, calls = declare(tmp_path, text)
    assert r.returncode != 0
    assert calls == []
