"""Gateway hook on agent:end: a turn in a Discord thread with a close request has ended.

Runs in the gateway process, so it only checks for the request (most turns have none) and
hands the rest to `discord-thread turn-ended`, which returns at once (../discord_thread.py).
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

# Must match REQUESTS in ../discord_thread.py.
REQUESTS = (
    Path(os.environ.get("HERMES_HOME", Path.home() / ".hermes"))
    / "cache"
    / "discord-thread-close"
)


def handle(event_type: str, context: dict[str, object]) -> None:
    thread = str(context.get("thread_id") or context.get("chat_id") or "")
    if (
        context.get("platform") == "discord"
        and thread.isdigit()
        and (REQUESTS / thread).exists()
    ):
        subprocess.run(
            ["discord-thread", "turn-ended", thread], check=False, timeout=30
        )
