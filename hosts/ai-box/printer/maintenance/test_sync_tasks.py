"""Tests for sync_tasks.py against a fake Bambuddy. Run with `just test`."""

import json

import pytest
import sync_tasks
from sync_tasks import Row


def task(every: float, unit: str, enabled: bool) -> dict[str, Row]:
    return {
        "about": {"description": "how", "wiki_url": "https://guide"},
        "due": {"interval_hours": every, "interval_type": unit, "enabled": enabled},
    }


TASKS = {
    "Lubricate Steel Rods": task(60, "days", True),
    "Check Belt Tension": task(200, "hours", False),
    "Check Filament Cutter": task(290, "hours", True),
}


class FakeBambuddy:
    """Bambuddy 1.3.1's maintenance calls, with two built-in tasks and one of Alex's own."""

    def __init__(self) -> None:
        self.writes: list[str] = []
        self.types: list[Row] = []
        self.items: list[Row] = []
        for name in ("Lubricate Steel Rods", "Check Belt Tension", "Alex's own"):
            self.types.append({"id": len(self.types), "name": name, "wiki_url": None})
            self.assign(len(self.items))

    def assign(self, kind: int) -> Row:
        self.items.append({"id": 100 + kind, "maintenance_type_id": kind})
        self.items[-1].update(interval_hours=50, interval_type="hours", enabled=True)
        return {"id": 100 + kind, "custom_interval_hours": None, "enabled": True}

    def call(self, method: str, url: str, body: Row | None = None) -> bytes:
        if method != "GET":
            self.writes.append(f"{method} {url}")
        answer: object = {}
        match [method, *url.split("/")[1:]], body or {}:
            case ["GET", "printers", ""], _:
                answer = [{"id": 7, "serial_number": "X2D"}]
            case ["GET", "maintenance", "types"], _:
                answer = self.types
            case ["GET", "maintenance", "printers", "7"], _:
                answer = {"maintenance_items": self.items}
            case ["POST", "maintenance", "types"], new:
                self.types.append({"id": len(self.types), **new})
                answer = self.types[-1]
            case ["POST", "maintenance", "printers", "7", "assign", kind], _:
                answer = self.assign(int(kind))
            case ["PATCH", "maintenance", "types", kind], new:
                self.types[int(kind)].update(new)
            case ["PATCH", "maintenance", "items", item], new:
                new = {k.removeprefix("custom_"): v for k, v in new.items()}
                self.items[int(item) - 100].update(new)
            case _:  # `perform` included
                raise AssertionError(f"unexpected call: {method} {url}")
        return json.dumps(answer).encode()


def test_sync(monkeypatch: pytest.MonkeyPatch) -> None:
    fake = FakeBambuddy()
    monkeypatch.setattr(sync_tasks, "call", fake.call)
    unlisted = json.dumps([fake.types[2], fake.items[2]])

    with pytest.raises(SystemExit):
        sync_tasks.sync("", "NOT ADDED YET", TASKS)
    assert fake.writes == []

    sync_tasks.sync("", "X2D", TASKS)
    has = {t["name"]: {**t, **i} for t, i in zip(fake.types, fake.items, strict=True)}
    assert len(has) == 4
    for name, want in TASKS.items():
        assert {**has[name], **want["about"], **want["due"]} == has[name]
    assert json.dumps([fake.types[2], fake.items[2]]) == unlisted

    fake.writes.clear()
    sync_tasks.sync("", "X2D", TASKS)
    assert fake.writes == []
