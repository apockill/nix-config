"""Gateway hook on agent:end: a turn in a Discord thread Hermes was asked to close has ended.

Runs in the gateway process, so it only checks for a close request (most turns have none) and
hands the rest to `discord-tool thread turn-ended`, which returns at once
(../discord_tool/threads.py).
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

# The nix build puts the package's own path here, so the hook doesn't depend on the gateway's PATH.
DISCORD_TOOL = "discord-tool"
# Must match threads.requests_dir(context.STATE) (a test checks).
REQUESTS = (
    Path(os.environ.get("HERMES_HOME", Path.home() / ".hermes"))
    / "cache"
    / "discord-tool"
    / "close-requests"
)


def handle(event_type: str, context: dict[str, object]) -> None:
    thread = str(context.get("thread_id") or context.get("chat_id") or "")
    if (
        context.get("platform") == "discord"
        and thread.isdigit()
        and (REQUESTS / thread).exists()
    ):
        subprocess.run(
            [DISCORD_TOOL, "thread", "turn-ended", thread], check=False, timeout=30
        )
