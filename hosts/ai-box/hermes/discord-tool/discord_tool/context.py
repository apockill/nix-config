"""What every command gets besides its arguments: the Discord client, its state folder, notify."""

from __future__ import annotations

import os
import shutil
import subprocess
from dataclasses import dataclass, field
from pathlib import Path

from .api import Discord, read_token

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
    _discord: Discord | None = None

    def discord(self) -> Discord:
        if self._discord is None:
            self._discord = Discord(self.api, read_token(self.secrets))
        return self._discord

    def notify(self, text: str) -> None:
        """Tell Alex on Discord (notify-alex), for failures nobody is watching."""
        if shutil.which("notify-alex"):
            subprocess.run(["notify-alex", text], check=False)
