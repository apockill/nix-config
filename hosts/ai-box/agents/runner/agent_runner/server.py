"""`agent serve`: the service, the API served by uvicorn on the unix socket. Its settings come
from the environment (default.nix sets them):

AGENT_RUNNER_SOCKET     the API's unix socket
AGENT_RUNNER_STATE      the state folder: sessions/<name>/{session.json,events.jsonl,agent.log}
AGENT_RUNNER_HARNESSES  the harnesses file (JSON)
AGENT_RUNNER_NOTIFY     the command that tells Alex when a session fails (message as last argument)
AGENT_RUNNER_OWN_CGROUP 1 in the service: its cgroup is its own, so a caller in it is inside a
                        session (peers.py)
"""

from __future__ import annotations

import asyncio
import contextlib
import signal
import socket
import struct
import sys
from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import cast, override

import uvicorn
from uvicorn._types import (
    ASGI3Application,
    ASGIReceiveCallable,
    ASGISendCallable,
    Scope,
)
from uvicorn.protocols.http.h11_impl import H11Protocol

from .api import PEER_PID, Api
from .config import RESTART_EXIT, Config
from .notify import Notifier
from .peers import Peers
from .runner import Runner
from .store import Store


class SettingMissing(Exception):
    pass


@dataclass(frozen=True)
class Settings:
    socket: Path
    state: Path
    harnesses: Path
    notify: list[str]
    own_cgroup: bool = False

    @classmethod
    def from_env(cls, environ: Mapping[str, str]) -> Settings:
        def need(name: str) -> str:
            value = environ.get(name)
            if not value:
                raise SettingMissing(
                    f"{name} isn't set (agents/runner/default.nix sets it)"
                )
            return value

        return cls(
            Path(need("AGENT_RUNNER_SOCKET")),
            Path(need("AGENT_RUNNER_STATE")),
            Path(need("AGENT_RUNNER_HARNESSES")),
            need("AGENT_RUNNER_NOTIFY").split(),
            environ.get("AGENT_RUNNER_OWN_CGROUP") == "1",
        )


def listen(path: Path) -> socket.socket:
    """The API's socket: the agent's user only (uvicorn's own would be 0666)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    path.unlink(missing_ok=True)
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.bind(str(path))
    path.chmod(0o600)
    sock.listen(128)
    return sock


def peer_pid(transport: asyncio.BaseTransport) -> int | None:
    """The pid of the process on the other end of a unix socket (SO_PEERCRED)."""
    sock = transport.get_extra_info("socket")
    if sock is None or sock.family != socket.AF_UNIX:
        return None
    creds = sock.getsockopt(
        socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i")
    )
    pid: int = struct.unpack("3i", creds)[0]
    return pid


class PeerProtocol(H11Protocol):
    """uvicorn's HTTP/1.1 protocol, with each request's scope naming the calling process."""

    @override
    def connection_made(self, transport: asyncio.Transport) -> None:
        super().connection_made(transport)
        # uvicorn types its loaded app as a union of its middleware classes; each is an ASGI3 app.
        app = cast(ASGI3Application, self.app)
        pid = peer_pid(transport)

        async def with_peer(
            scope: Scope, receive: ASGIReceiveCallable, send: ASGISendCallable
        ) -> None:
            if scope["type"] == "http":
                # An ASGI extension: the server's own addition to the scope.
                peer: dict[object, object] = {"pid": pid}
                extensions = {**scope.get("extensions", {}), PEER_PID: peer}
                scope = {**scope, "extensions": extensions}
            await app(scope, receive, send)

        self.app = with_peer


async def serve(settings: Settings, stop: asyncio.Event | None = None) -> int:
    """Serve until SIGTERM/SIGINT (or, given one, until `stop` is set: the tests).

    Returns the exit code: RESTART_EXIT after POST /v1/restart, else 0.
    """
    peers = Peers(str(settings.socket), settings.own_cgroup)
    runner = Runner(
        Config.load(settings.harnesses),
        Store(settings.state),
        Notifier(settings.notify),
        peers,
    )
    runner.load()
    if stop is None:
        stop = asyncio.Event()
        loop = asyncio.get_running_loop()
        for sig in (signal.SIGTERM, signal.SIGINT):
            loop.add_signal_handler(sig, stop.set)
    api = Api(runner, stop)
    config = uvicorn.Config(
        api.app(),
        http=PeerProtocol,
        log_level="warning",
        lifespan="off",
        access_log=False,
    )
    server = uvicorn.Server(config)
    sock = listen(settings.socket)
    print(
        f"agent-runner: serving on {settings.socket}, {len(runner.sessions)} sessions on record",
        file=sys.stderr,
        flush=True,
    )
    serving = asyncio.create_task(server.serve(sockets=[sock]))
    stopped = asyncio.create_task(stop.wait())
    await asyncio.wait({serving, stopped}, return_when=asyncio.FIRST_COMPLETED)
    server.should_exit = True
    # Live event streams end with the service.
    server.force_exit = True
    await serving
    stopped.cancel()
    with contextlib.suppress(OSError):
        sock.close()
    await runner.shutdown()
    return RESTART_EXIT if api.restart_requested else 0
