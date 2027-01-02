"""Tests for due_tasks.py with a fake `box`. Run with `just test`."""

import json
from datetime import date
from pathlib import Path
from types import SimpleNamespace

import due_tasks
import pytest

PLATE = {"name": "Clean Build Plate", "due": True, "guide": "https://plate"}
RODS = {"name": "Lubricate Steel Rods", "due": True, "guide": None}
CUTTER = {"name": "Check Filament Cutter", "due": False, "guide": "https://cutter"}
FRIDAY, SUNDAY, MONDAY = date(2027, 1, 1), date(2027, 1, 3), date(2027, 1, 4)


@pytest.fixture
def answer(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """The file the fake `box` answers from; while there is none, it fails."""
    box = tmp_path / "box"
    box.write_text(
        f'#!/bin/sh\n[ "$*" = "lab-printer maintenance --json" ] && cat {tmp_path}/answer'
    )
    box.chmod(0o755)
    monkeypatch.setattr(due_tasks, "PATH", f"{tmp_path}:{due_tasks.PATH}")
    return tmp_path / "answer"


def test_output_changes_only_with_the_due_set_or_the_week(answer: Path) -> None:
    answer.write_text(json.dumps({"tasks": [CUTTER]}))
    assert due_tasks.report(FRIDAY) == due_tasks.report(MONDAY) == "OK"

    answer.write_text(json.dumps({"tasks": [RODS, CUTTER, PLATE]}))
    due = "- Clean Build Plate: https://plate\n- Lubricate Steel Rods: no guide"
    assert due_tasks.report(FRIDAY) == f"DUE, week 2026-W53:\n{due}"
    assert due_tasks.report(SUNDAY) == due_tasks.report(FRIDAY)
    assert due_tasks.report(MONDAY) == f"DUE, week 2027-W01:\n{due}"


def test_a_restart_is_waited_out_and_a_lasting_failure_exits(
    answer: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    waits: list[float] = []
    # Only due_tasks's own sleep: subprocess sleeps too while it waits for `box`.
    monkeypatch.setattr(due_tasks, "time", SimpleNamespace(sleep=waits.append))
    with pytest.raises(SystemExit, match="can't read lab-printer's maintenance"):
        due_tasks.main()
    assert sum(waits) == 300

    def back_up(_: float) -> None:
        answer.write_text('{"tasks": []}')

    monkeypatch.setattr(due_tasks, "time", SimpleNamespace(sleep=back_up))
    due_tasks.main()
    assert capsys.readouterr().out == "OK\n"
