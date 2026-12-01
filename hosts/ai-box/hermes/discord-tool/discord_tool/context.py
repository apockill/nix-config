"""What every command gets besides its arguments: a Discord connection, its state folder, notify."""

from __future__ import annotations

import os
import shutil
import subprocess
from contextlib import AbstractAsyncContextManager
from dataclasses import dataclass, field
from pathlib import Path

import discord

from .api import connect, read_token

# Each command group keeps its files in a subfolder (threads: close-requests/).
STATE = (
    Path(os.environ.get("HERMES_HOME", Path.home() / ".hermes"))
    / "cache"
    / "discord-tool"
)


@dataclass
class Context:
    api: str
    secrets: Path
    state: Path
    # This command's own path, for work it hands to a user timer: the nix wrapper sets it.
    program: str = field(
        default_factory=lambda: os.environ.get("DISCORD_TOOL_BIN", "discord-tool")
    )

    def discord(self) -> AbstractAsyncContextManager[discord.Client]:
        """`async with ctx.discord() as client:` a discord.py client, logged in over HTTP."""
        return connect(self.api, read_token(self.secrets))

    def notify(self, text: str) -> None:
        """Tell Alex on Discord (notify-alex), for failures nobody is watching."""
        if shutil.which("notify-alex"):
            subprocess.run(["notify-alex", text], check=False)
