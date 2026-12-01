"""Close (archive) a Discord thread when Alex asks Hermes to, after Hermes's reply in it.

Hermes's discord tools can't archive a thread, and a message posted into an archived thread
reopens it, so the thread can't be archived during the turn that answers the request. Instead:

1. Hermes runs `discord-thread close <thread id>` in that turn. It checks the thread exists and
   records the request as a file in the requests directory.
2. When the turn ends, the gateway hook (hook/handler.py, on `agent:end`) runs
   `discord-thread turn-ended <thread id>` for a thread with a request. That takes the request
   and starts `discord-thread archive <thread id>` in a user timer, outside the gateway.
3. `archive` waits until the thread's newest message is the bot's and has been quiet for a
   while (`agent:end` fires just before the reply is sent, and a long reply posts in parts),
   archives the thread and reads it back. A failure goes to Alex with notify-alex.

The bot token comes from the agent's secrets file and is never printed.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path

API = "https://discord.com/api/v10"
SECRETS = Path("/run/hermes-secrets/env")
# One empty file per thread waiting to close, named by its id.
REQUESTS = (
    Path(os.environ.get("HERMES_HOME", Path.home() / ".hermes"))
    / "cache"
    / "discord-thread-close"
)
# How long the bot's newest message must sit unanswered before archiving: a long reply posts as
# several messages a few seconds apart.
QUIET_S = 15
# How often archive checks the thread, and when it gives up (the reply never posted).
POLL_S = 5
GIVE_UP_S = 10 * 60  # 10 minutes


class ThreadError(Exception):
    """An expected failure: printed as one line, exit code 1."""


@dataclass(frozen=True)
class Thread:
    name: str
    archived: bool
    # Author id and time of the newest message; None for an empty thread.
    newest_author: str | None
    newest_at: datetime | None


class Discord:
    def __init__(self, api: str, token: str) -> None:
        self.api = api
        self.token = token

    def call(
        self, method: str, path: str, body: dict[str, bool] | None = None
    ) -> object:
        req = urllib.request.Request(
            self.api + path,
            method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers={
                "Authorization": f"Bot {self.token}",
                "Content-Type": "application/json",
                "User-Agent": "DiscordBot (hermes discord-thread, 1)",
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=20) as r:
                return json.loads(r.read())
        except urllib.error.HTTPError as e:
            raise ThreadError(
                f"{method} {path}: HTTP {e.code} {e.read()[:200]!r}"
            ) from e
        except (urllib.error.URLError, TimeoutError) as e:
            raise ThreadError(f"{method} {path}: {e}") from e

    def bot_id(self) -> str:
        me = self.call("GET", "/users/@me")
        assert isinstance(me, dict)
        return str(me["id"])

    def thread(self, thread_id: str) -> Thread:
        info = self.call("GET", f"/channels/{thread_id}")
        assert isinstance(info, dict)
        meta = info.get("thread_metadata")
        if not isinstance(meta, dict):
            raise ThreadError(f"{thread_id} is not a thread")
        # Reading an archived thread's messages doesn't reopen it.
        newest = self.call("GET", f"/channels/{thread_id}/messages?limit=1")
        assert isinstance(newest, list)
        author, at = None, None
        if newest:
            author = str(newest[0]["author"]["id"])
            at = datetime.fromisoformat(newest[0]["timestamp"])
        return Thread(
            str(info.get("name", "")), meta.get("archived") is True, author, at
        )

    def archive(self, thread_id: str) -> None:
        self.call("PATCH", f"/channels/{thread_id}", {"archived": True})


def read_token(secrets: Path) -> str:
    try:
        lines = secrets.read_text().splitlines()
    except OSError as e:
        raise ThreadError(f"can't read {secrets}: {e.strerror}") from e
    for line in lines:
        if line.startswith("DISCORD_BOT_TOKEN="):
            return line.split("=", 1)[1].strip().strip("'\"")
    raise ThreadError(f"no DISCORD_BOT_TOKEN in {secrets}")


def wait_and_archive(
    discord: Discord, thread_id: str, quiet_s: float, poll_s: float, give_up_s: float
) -> str:
    """Archive once the bot's message is newest and quiet for quiet_s; returns the thread's name."""
    bot = discord.bot_id()
    deadline = time.monotonic() + give_up_s
    while True:
        t = discord.thread(thread_id)
        settled = (
            t.newest_at is not None
            and (datetime.now(UTC) - t.newest_at).total_seconds() >= quiet_s
        )
        if t.newest_author == bot and settled:
            break
        if time.monotonic() >= deadline:
            raise ThreadError(
                f"Hermes's reply in {t.name!r} didn't post within {give_up_s / 60:.0f} minutes; left open"
            )
        time.sleep(poll_s)
    if not t.archived:
        discord.archive(thread_id)
    if not discord.thread(thread_id).archived:
        raise ThreadError(f"{t.name!r} still reads open after archiving")
    return t.name


def start_archive(thread_id: str, program: str) -> None:
    """Run `archive` in a user timer, so it outlives the gateway turn (and a gateway restart)."""
    unit = f"discord-thread-close-{thread_id}"
    cmd = [
        "systemd-run",
        "--user",
        "--collect",
        f"--unit={unit}",
        # notify-alex runs `hermes send`, which needs both.
        f"--setenv=PATH={os.environ.get('PATH', '')}",
        f"--setenv=HOME={os.environ.get('HOME', '')}",
        program,
        "archive",
        thread_id,
    ]
    done = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if done.returncode != 0:
        raise ThreadError(f"systemd-run: {done.stderr.strip()}")


def notify(text: str) -> None:
    if shutil.which("notify-alex"):
        subprocess.run(["notify-alex", text], check=False)


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(
        prog="discord-thread", description=__doc__.split("\n\n")[0]
    )
    p.add_argument("--api", default=API, help=argparse.SUPPRESS)
    p.add_argument("--secrets", type=Path, default=SECRETS, help=argparse.SUPPRESS)
    p.add_argument("--requests", type=Path, default=REQUESTS, help=argparse.SUPPRESS)
    sub = p.add_subparsers(dest="cmd", required=True)
    close = sub.add_parser(
        "close", help="close the thread once this turn's reply has posted"
    )
    close.add_argument("thread_id")
    ended = sub.add_parser(
        "turn-ended", help="(the gateway hook) start archiving a thread with a request"
    )
    ended.add_argument("thread_id")
    archive = sub.add_parser(
        "archive", help="(the user timer) archive once the bot's reply is newest"
    )
    archive.add_argument("thread_id")
    archive.add_argument("--quiet", type=float, default=QUIET_S, help=argparse.SUPPRESS)
    archive.add_argument("--poll", type=float, default=POLL_S, help=argparse.SUPPRESS)
    archive.add_argument(
        "--give-up", type=float, default=GIVE_UP_S, help=argparse.SUPPRESS
    )
    status = sub.add_parser(
        "status", help="show the thread's name, archived state and newest author"
    )
    status.add_argument("thread_id")
    args = p.parse_args(argv)

    thread_id: str = args.thread_id
    if not thread_id.isdigit():
        print(f"discord-thread: not a thread id: {thread_id}", file=sys.stderr)
        return 2
    request: Path = args.requests / thread_id
    try:
        if args.cmd == "turn-ended":
            if request.exists():
                request.unlink()
                start_archive(
                    thread_id, sys.argv[0] if argv is None else "discord-thread"
                )
            return 0
        discord = Discord(args.api, read_token(args.secrets))
        if args.cmd == "close":
            discord.thread(thread_id)  # fail now, in the turn, on a bad id or token
            args.requests.mkdir(parents=True, exist_ok=True)
            request.touch()
            print(f"{thread_id} closes once this turn's reply has posted")
        elif args.cmd == "archive":
            name = wait_and_archive(
                discord, thread_id, args.quiet, args.poll, args.give_up
            )
            print(f"archived {name!r}")
        else:
            t = discord.thread(thread_id)
            from_bot = t.newest_author == discord.bot_id()
            print(f"{t.name}: archived={t.archived} newest_from_bot={from_bot}")
    except (ThreadError, OSError) as e:
        print(f"discord-thread: {e}", file=sys.stderr)
        if args.cmd in ("turn-ended", "archive"):
            notify(f"Couldn't close thread <#{thread_id}>: {e}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
