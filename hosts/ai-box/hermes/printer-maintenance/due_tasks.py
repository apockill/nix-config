"""Cron gate for printer-maintenance (./default.nix): `OK` when none of the 3D printer's
maintenance is due, else the ISO week and the due tasks with their guides. So the output changes
only when the due set does, or when a week starts with something still due.

A failed call is tried again for 5 minutes, longer than lab-printer takes to restart. Then the
script exits non-zero, which Hermes tells Alex: reminders can't stop unnoticed.
"""

import json
import os
import subprocess
import sys
import time
from datetime import date
from typing import TypedDict

BIN = "/etc/profiles/per-user/hermes/bin"
PATH = f"{BIN}:/run/current-system/sw/bin:{os.environ.get('PATH', '')}"
TRIES = 11
WAIT_S = 30


class Task(TypedDict):
    """A task in `box lab-printer maintenance`, in the fields read here."""

    name: str
    due: bool
    guide: str | None


def report(today: date) -> str:
    out = subprocess.run(
        ["box", "lab-printer", "maintenance", "--json"],
        env={**os.environ, "PATH": PATH},
        stdout=subprocess.PIPE,
        timeout=60,
        check=True,
    ).stdout
    tasks: list[Task] = json.loads(out)["tasks"]
    due = sorted(
        f"- {t['name']}: {t['guide'] or 'no guide'}" for t in tasks if t["due"]
    )
    return "\n".join([f"DUE, week {today:%G-W%V}:", *due]) if due else "OK"


def main() -> None:
    for left in reversed(range(TRIES)):
        try:
            print(report(date.today()))
            return
        except (OSError, subprocess.SubprocessError, ValueError, KeyError) as e:
            if not left:
                sys.exit(f"can't read lab-printer's maintenance: {e!r}")
            time.sleep(WAIT_S)


if __name__ == "__main__":
    main()
