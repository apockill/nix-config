"""discord-tool: what Hermes does on Discord that its own discord tools can't.

One command group per area (`discord-tool thread ...`); README.md says how to add one.
"""

from __future__ import annotations

import argparse
import asyncio
import sys
from pathlib import Path
from types import ModuleType

from . import messages, threads
from .api import API, SECRETS, DiscordError, connect, read_token

# Each group is a module with NAME, HELP and register(parser): register adds the group's verbs,
# each with set_defaults(run=<async function(client, args)>).
GROUPS: tuple[ModuleType, ...] = (threads, messages)


def parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="discord-tool", description=__doc__.split("\n\n")[0]
    )
    p.add_argument("--api", default=API, help=argparse.SUPPRESS)
    p.add_argument("--secrets", type=Path, default=SECRETS, help=argparse.SUPPRESS)
    groups = p.add_subparsers(dest="group", required=True, metavar="GROUP")
    for group in GROUPS:
        group.register(
            groups.add_parser(group.NAME, help=group.HELP, description=group.HELP)
        )
    return p


async def run(args: argparse.Namespace) -> None:
    async with connect(args.api, read_token(args.secrets)) as client:
        await args.run(client, args)


def main(argv: list[str] | None = None) -> int:
    args = parser().parse_args(argv)
    try:
        asyncio.run(run(args))
    except (DiscordError, OSError) as e:
        print(f"discord-tool: {e}", file=sys.stderr)
        return 1
    return 0
