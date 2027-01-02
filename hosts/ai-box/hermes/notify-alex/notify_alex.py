"""Post to Alex's Discord home channel. The layout of every automated post is defined here: the
callers pass parts, and ../cron-jobs.sh shows the cron jobs' model an example from --print.
"""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
from collections.abc import Sequence
from pathlib import Path

USAGE = """\
notify-alex --emoji EMOJI --from SENDER [--detail TEXT]... [--link URL]... [--print] [--] HEADLINE
  --print  write the post to stdout and send nothing
Text that starts with "-" goes as --detail=TEXT, or after -- for the headline."""
# What `hermes send` needs; only the gateway's environment has it.
SECRETS = Path("/run/hermes-secrets/env")
SECRET_NAMES = ("DISCORD_BOT_TOKEN", "DISCORD_HOME_CHANNEL")
# By its system path: the web apps' PATH doesn't have it.
HERMES = "/run/current-system/sw/bin/hermes"


def layout(
    emoji: str, sender: str, headline: str, details: Sequence[str], links: Sequence[str]
) -> str:
    lines = [f"-# {emoji} {sender}", "", f"**{headline}**"]
    lines += [f"- {detail}" for detail in details]
    lines += [f"<{link}>" for link in links]  # the brackets stop Discord's preview
    return "\n".join(lines) + "\n"


def read_secrets(path: Path) -> dict[str, str]:
    pairs = (line.partition("=") for line in path.read_text().splitlines())
    values = {name: value.strip().strip("'\"") for name, _, value in pairs}
    for name in SECRET_NAMES:
        if not values.get(name):
            sys.exit(f"notify-alex: no {name} in {path}")
    return {name: values[name] for name in SECRET_NAMES}


def send(post: str) -> int:
    return subprocess.run(
        [HERMES, "send", "--quiet", "--to", "discord", "--file", "-"],
        input=post,
        text=True,
        env={**os.environ, **read_secrets(SECRETS)},
        check=False,
    ).returncode


def filled(value: str) -> str:
    """An argparse type: text that isn't empty."""
    if not value:
        raise argparse.ArgumentTypeError("is empty")
    return value


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        "notify-alex", usage=USAGE, add_help=False, allow_abbrev=False
    )
    parser.add_argument("--emoji", type=filled, required=True)
    parser.add_argument("--from", type=filled, required=True, dest="sender")
    parser.add_argument("--detail", action="append", default=[])
    parser.add_argument("--link", action="append", default=[])
    parser.add_argument("--print", action="store_true")
    parser.add_argument("headline", type=filled, metavar="HEADLINE")
    args = parser.parse_args(argv)
    # argparse takes an unknown option with a space in it for the headline.
    if args.headline.startswith("-") and "--" not in argv:
        parser.error(f"unrecognized arguments: {args.headline}")
    post = layout(args.emoji, args.sender, args.headline, args.detail, args.link)
    if args.print:
        sys.stdout.write(post)
        return 0
    return send(post)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
