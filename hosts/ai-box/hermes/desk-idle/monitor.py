"""Cron gate for desk-idle (./default.nix): `ASLEEP` when nothing is on, so no model runs, else
`AWAKE <hour> <what is on>` (the hour makes the agent run once an hour). The printer's chamber
light counts only between prints. A powered arm that holds something adds `arm-holding:<what>`: the
world's attached objects, or the gripper's J7 stopped between open and closed (a close stalls on
what it grips: 12-17's cube read J7 -75.5)."""

import json
import os
import subprocess
import time
from typing import TypedDict

BIN = "/etc/profiles/per-user/hermes/bin"
ENV = {
    **os.environ,
    "PATH": f"{BIN}:/run/current-system/sw/bin:{os.environ.get('PATH', '')}",
}


# The fields of the answers read here; any of them may be missing.
class ArmPower(TypedDict, total=False):
    power: int
    angles: list[float]


class ArmState(TypedDict, total=False):
    state: ArmPower


class SwitchState(TypedDict, total=False):
    on: bool


class Switch(TypedDict, total=False):
    name: str
    state: SwitchState


class Printer(TypedDict, total=False):
    connected: bool
    state: str | None
    light_on: bool


PRINT_BUSY = {"RUNNING", "PREPARE", "SLICING", "PAUSE"}
# lab-arm's gripper (sites apps/arm/app.py): open, empty close, and how far short a close stalls
GRIPPER_OPEN, GRIPPER_CLOSE, GRIPPER_STALL = -116.0, -15.0, 10.0
J7 = 6  # the gripper's index in lab-arm's angles


def box_out(*args: str) -> str | None:
    """`box <args> --json`'s output, or None if it fails."""
    try:
        r = subprocess.run(
            [f"{BIN}/box", *args, "--json"],
            cwd="/var/lib/hermes/sites",
            env=ENV,
            capture_output=True,
            text=True,
            timeout=60,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout if r.returncode == 0 else None


try:
    state: ArmState | None = json.loads(box_out("lab-arm", "state") or "null")
    switches: list[Switch] | None = json.loads(
        box_out("lab-matter", "switches") or "null"
    )
except ValueError:
    state = switches = None
try:
    printer: Printer | None = json.loads(box_out("lab-printer", "status") or "null")
except ValueError:
    printer = None
on = []
if state is None or switches is None or printer is None:
    on.append("unreadable")  # can't tell: let the agent look
if state is not None and switches is not None:
    if state.get("state", {}).get("power") == 1:
        on.append("arm-motors")
        held: list[str] = []
        try:
            glance = json.loads(box_out("lab-desk", "glance") or "null")
            held = [str(h).split()[0] for h in (glance or {}).get("held") or []]
        except (ValueError, AttributeError, IndexError):
            held = ["unreadable"]
        angles = state.get("state", {}).get("angles") or []
        if (
            len(angles) > J7
            and GRIPPER_OPEN + GRIPPER_STALL
            < angles[J7]
            < GRIPPER_CLOSE - GRIPPER_STALL
        ):
            held.append(f"J7={angles[J7]:.0f}")
        if held:
            on.append("arm-holding:" + ",".join(held))
    on += [
        s.get("name", "?").replace(" ", "-")
        for s in switches
        if s.get("state", {}).get("on")
    ]
if (
    printer is not None
    and printer.get("connected")
    and printer.get("light_on")
    and printer.get("state") not in PRINT_BUSY
):
    on.append("Chamber-light")
print(f"AWAKE {time.strftime('%Y-%m-%dT%H')} {' '.join(on)}" if on else "ASLEEP")
