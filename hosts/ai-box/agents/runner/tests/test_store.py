"""Tests for store.py: records, event logs and retention on disk."""

from __future__ import annotations

import json
import stat
from pathlib import Path

import pytest
from agent_runner.base import JsonValue
from agent_runner.config import KEEP_ENDED_SECONDS
from agent_runner.events import Event, Failed, StateChanged
from agent_runner.store import Record, SessionFiles, Store, write_private
from pydantic import ValidationError


def record(name: str = "job", **extra: JsonValue) -> Record:
    fields = {"name": name, "harness": "fake", "dir": "/w", "created_at": 1.0, **extra}
    return Record.model_validate(fields)


def test_write_private_replaces_the_file_for_its_owner_only(tmp_path: Path) -> None:
    path = tmp_path / "a" / "b.json"
    write_private(path, "one")
    write_private(path, "two")
    assert path.read_text() == "two"
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    # No temporary left behind.
    assert [p.name for p in path.parent.iterdir()] == ["b.json"]


def test_a_record_saves_and_loads(tmp_path: Path) -> None:
    files = SessionFiles(tmp_path / "job")
    rec = record(env={"A": "secret"}, session_meta={"x": [1]}, state="idle", turns=2)
    files.save(rec)
    assert files.load() == rec
    with pytest.raises(ValidationError):
        files.record.write_text(
            files.record.read_text().replace('"turns": 2', '"turns": "2"')
        )
        files.load()
    on_disk = json.loads(files.record.read_text())
    assert on_disk["env"] == {"A": "secret"}  # the values are kept, for resumes
    assert stat.S_IMODE(files.record.stat().st_mode) == 0o600


def test_a_pre_rename_record_migrates_in_place(tmp_path: Path) -> None:
    files = SessionFiles(tmp_path / "job")
    files.folder.mkdir()
    old = {
        "name": "job",
        "agent": "claude",
        "dir": "/w",
        "created_at": 1795000000.0,
        "state": "offline",
        "reason": "the runner restarted; a message resumes it",
        "model": "haiku",
        "mode": None,
        "origin": "job: Job",
        "env": {"PATH": "/bin"},
        "session_meta": None,
        "agent_session_id": "9c32",
        "transcript": "/t.jsonl",
        "title": None,
        "updated_at": 1795000042.5,
        "turns": 1,
    }
    files.record.write_text(json.dumps(old))
    loaded = files.load()
    assert loaded.harness == "claude"
    assert loaded.agent_session_id == "9c32" and loaded.state == "offline"
    # Migrated in place on disk: "agent" became "harness", and the rest stayed field for field.
    written = json.loads(files.record.read_text())
    expected = {"harness" if k == "agent" else k: v for k, v in old.items()}
    assert {k: written[k] for k in expected} == expected
    assert "agent" not in written
    assert list(written)[: len(expected)] == list(expected)
    assert {k: written[k] for k in list(written)[len(expected) :]} == {
        "queued": [],
        "limit": None,
        "compact_window": None,
        "allow_runner": False,
        "failed_turns": 0,
        "misfits": 0,
        "notify_error": None,
    }
    # Record itself has no alias, and a record carrying both fields is rejected.
    with pytest.raises(ValidationError):
        Record.model_validate(old)
    both = {**old, "harness": "antigravity"}
    files.record.write_text(json.dumps(both))
    with pytest.raises(ValidationError):
        files.load()


def test_the_event_log(tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
    files = SessionFiles(tmp_path / "job")
    assert list(files.read_events()) == []
    assert files.last_event() == (0, 0.0)
    events = [
        Event(seq=i, ts=float(i), session="job", body=StateChanged(state="idle"))
        for i in (1, 2, 3)
    ]
    for event in events:
        files.append(event)
    with files.events.open("a") as f:
        f.write("not json\n")
    files.append(Event(seq=4, ts=4.0, session="job", body=Failed(message="x")))
    assert [e.seq for e in files.read_events()] == [1, 2, 3, 4]
    assert [e.seq for e in files.read_events(since=2)] == [3, 4]
    assert "events.jsonl:4: not an event" in capsys.readouterr().err
    assert files.last_event() == (4, 4.0)


def test_last_event_skips_a_torn_last_line(tmp_path: Path) -> None:
    files = SessionFiles(tmp_path / "job")
    files.append(Event(seq=9, ts=9.5, session="job", body=StateChanged(state="idle")))
    with files.events.open("a") as f:
        f.write('{"seq": 10, "ts"')
    assert files.last_event() == (9, 9.5)


def test_an_unreadable_event_log_raises(tmp_path: Path) -> None:
    files = SessionFiles(tmp_path / "job")
    files.events.mkdir(parents=True)
    with pytest.raises(IsADirectoryError):
        files.last_event()


def test_a_log_that_cannot_be_written_is_reported(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    (tmp_path / "file").write_text("")
    files = SessionFiles(tmp_path / "file" / "job")
    files.append(Event(seq=1, ts=1.0, session="job", body=StateChanged(state="idle")))
    assert "can't log an event of job" in capsys.readouterr().err


def test_load_keeps_live_and_recent_records_and_prunes_old_ended_ones(
    tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    store = Store(tmp_path)
    assert store.load(0.0) == ([], [])
    now = 10 * KEEP_ENDED_SECONDS
    old = now - KEEP_ENDED_SECONDS - 1
    store.files("a-live").save(record("a-live", state="idle", updated_at=old))
    store.files("b-recent").save(
        record("b-recent", state="stopped", updated_at=now - 5)
    )
    store.files("c-old").save(record("c-old", state="failed", updated_at=old))
    bad = store.files("d-bad")
    bad.folder.mkdir()
    bad.record.write_text('{"name": 1}')
    records, unreadable = store.load(now)
    assert [r.name for r in records] == ["a-live", "b-recent"]
    assert [u.name for u in unreadable] == ["d-bad"]
    assert unreadable[0].error == "4 validation errors for Record"
    assert not store.files("c-old").folder.exists()
    assert "can't read" in capsys.readouterr().err
    store.remove("a-live")
    assert not store.files("a-live").folder.exists()


def test_the_last_event_behind_a_long_line(tmp_path: Path) -> None:
    files = SessionFiles(tmp_path / "job")
    files.append(Event(seq=7, ts=7.0, session="job", body=Failed(message="x")))
    # A tool's whole output in one event, then a line a crash cut short.
    files.append(
        Event(seq=8, ts=8.0, session="job", body=Failed(message="y" * 300_000))
    )
    with files.events.open("a") as f:
        f.write('{"seq": 9, "ts": 9.0, "session": "job", "kind": "err')
    assert files.last_event() == (8, 8.0)
    files.events.write_text('{"seq": 9, "ts": 9.0, "sess')
    assert files.last_event() == (0, 0.0)


def test_load_makes_old_files_private(tmp_path: Path) -> None:
    store = Store(tmp_path)
    files = store.files("job")
    files.save(record("job"))
    files.append(Event(seq=1, ts=1.0, session="job", body=Failed(message="x")))
    files.events.chmod(0o644)
    files.folder.chmod(0o755)
    store.load(0.0)
    assert stat.S_IMODE(files.events.stat().st_mode) == 0o600
    assert stat.S_IMODE(files.folder.stat().st_mode) == 0o700


def test_a_file_that_cant_be_made_private_stops_the_load(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    store = Store(tmp_path)
    files = store.files("job")
    files.save(record("job"))
    chmod = Path.chmod

    def refuse(path: Path, mode: int) -> None:
        if path == files.record:
            raise PermissionError(1, "Operation not permitted", str(path))
        chmod(path, mode)

    monkeypatch.setattr(Path, "chmod", refuse)
    with pytest.raises(PermissionError):
        store.load(0.0)
