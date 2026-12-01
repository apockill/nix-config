"""discord-tool: what Hermes does on Discord that its own discord tools can't.

One command group per area (`discord-tool thread ...`); README.md says how to add one.
"""

from __future__ import annotations

import argparse
import asyncio
import sys
from pathlib import Path
from types import ModuleType

from . import threads
from .api import API, SECRETS, DiscordError
from .context import STATE, Context

# Each group is a module with NAME, HELP and register(parser): register adds the group's verbs,
# each with set_defaults(run=<async function(args, ctx) -> exit code>) and, for a verb nobody watches
# (a hook's, a timer's), failure_note=<what Alex is told, formatted with the arguments>.
GROUPS: tuple[ModuleType, ...] = (threads,)


def parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="discord-tool", description=__doc__.split("\n\n")[0]
    )
    p.add_argument("--api", default=API, help=argparse.SUPPRESS)
    p.add_argument("--secrets", type=Path, default=SECRETS, help=argparse.SUPPRESS)
    p.add_argument("--state", type=Path, default=STATE, help=argparse.SUPPRESS)
    groups = p.add_subparsers(dest="group", required=True, metavar="GROUP")
    for group in GROUPS:
        group.register(
            groups.add_parser(group.NAME, help=group.HELP, description=group.HELP)
        )
    return p


def main(argv: list[str] | None = None) -> int:
    args = parser().parse_args(argv)
    ctx = Context(api=args.api, secrets=args.secrets, state=args.state)
    try:
        code: int = asyncio.run(args.run(args, ctx))
    except (DiscordError, OSError) as e:
        print(f"discord-tool: {e}", file=sys.stderr)
        note: str | None = getattr(args, "failure_note", None)
        if note is not None:
            ctx.notify(f"{note.format(**vars(args))}: {e}")
        return 1
    return code
