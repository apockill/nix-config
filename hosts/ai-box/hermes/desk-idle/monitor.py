"""Cron gate for desk-idle (see ./default.nix): is anything on the desk awake?

Prints `ASLEEP` when the arm's motors, the desk light, the projector and the printer's chamber
light are all off, so the agent never runs. Otherwise prints `AWAKE <hour> <what is on>`: the hour
changes the output each tick, so Hermes's monitor mode runs the agent every hour while something
stays on.

The chamber light is listed only while the printer isn't busy with a print: a print is plainly a
use, so no model runs for it. Bambu's firmware switches the light on at a print's start (its
camera's spaghetti detection needs it; Bambu's forum and support, not yet seen on this X2D) and
often leaves it on afterwards. A printer that is off or that Bambuddy can't
reach has no light to switch; lab-printer itself unreadable is `unreadable`, like the rest.
"""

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


# The printer's states that are a print in progress (lab-printer's PRINTING, and paused).
PRINT_BUSY = {"RUNNING", "PREPARE", "SLICING", "PAUSE"}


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
