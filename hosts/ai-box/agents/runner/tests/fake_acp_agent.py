"""A stand-in ACP agent for the tests: newline-delimited JSON-RPC on stdio, no model.

What a prompt does depends on its text (see `turn`). FAKE_AUTH=fail-new makes session/new say the
sign-in is missing, as `agy acp` does; the prompt "auth" fails the turn the same way, as
claude-agent-acp does with a bad token. FAKE_STEERING=1 advertises steering. FAKE_LOAD_ONLY=1
advertises session/load but not session/resume (as agy does) and replays a message on load.
FAKE_NO_MODEL=1 omits the model config option. FAKE_LOG names a file that
gets every message the agent receives.

FAKE_STEER_BY_PROMPT=1 takes a second prompt into the running turn as agy 1.6 does (see
`steer_over`): the first is answered `end_turn` at once, some of its text comes after that, and a
second prompt while a request is open is an error. "slow fail" and "slow limit <t>" answer with
that failure instead when they're steered over; "slow cross" asks a permission just as the second
prompt arrives, so that one is refused; "permission slow" goes on after its answer until
cancelled or steered over.

Turns that fail as claude-agent-acp 0.108 fails them (v2/outcome.js, result-end.js): "limit <t>"
with a usage limit resetting at <t> (Unix seconds), "limit-unknown" with one that gives no reset time,
"fail" with a server error. "call <socket> <path>" has a tool's process (a grandchild) GET the
runner's API and say the answer's status line; "call-escaped" does it from a process that left
the agent's tree (double fork). "umask" says the agent's umask. A prompt with lines starting
"fake: " (a kanban card's brief) does what its last one says.
"""

from __future__ import annotations

import itertools
import json
import os
import subprocess
import sys
import threading
import time
import uuid
from pathlib import Path

# JSON as `json` reads and writes it; the fake has only the standard library.
type Json = dict[str, Json] | list[Json] | str | int | float | bool | None
type RpcId = int | str

lock = threading.Lock()
answers: dict[RpcId, dict[str, Json]] = {}
answered = threading.Condition(lock)
request_ids = itertools.count(1000)
cancelled = threading.Event()
# The prompt being worked on (its id and text), and the requests waiting for the client.
current: list[tuple[RpcId, str]] = []
asking: set[RpcId] = set()


def finish(rid: RpcId) -> bool:
    """Whether a prompt is still to be answered: not if it was steered over."""
    with lock:
        still = [p for p in current if p[0] == rid]
        current[:] = [p for p in current if p[0] != rid]
        return bool(still)


def send(msg: dict[str, Json]) -> None:
    with lock:
        sys.stdout.write(json.dumps(msg) + "\n")
        sys.stdout.flush()


def update(session: str, upd: dict[str, Json]) -> None:
    send(
        {
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {"sessionId": session, "update": upd},
        }
    )


def say(session: str, text: str) -> None:
    update(
        session,
        {
            "sessionUpdate": "agent_message_chunk",
            "content": {"type": "text", "text": text},
        },
    )


def next_request_id() -> int:
    with lock:
        return next(request_ids)


def ask(method: str, params: dict[str, Json]) -> dict[str, Json]:
    """A request to the client; waits for its answer (its result, or its error)."""
    rid = next_request_id()
    asking.add(rid)
    send({"jsonrpc": "2.0", "id": rid, "method": method, "params": params})
    with answered:
        answered.wait_for(lambda: rid in answers)
        return answers.pop(rid)


# A tool's process: GET a path of the runner's API on its socket, print the status line.
CALL = """
import socket, sys
s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1])
s.sendall(b"GET " + sys.argv[2].encode() + b" HTTP/1.1\\r\\nHost: x\\r\\nConnection: close\\r\\n\\r\\n")
out = b""
while chunk := s.recv(65536):
    out += chunk
head, _, body = out.partition(b"\\r\\n\\r\\n")
print(head.split(b"\\r\\n")[0].decode(), body.decode())
"""


def call_runner(sock: str, path: str, escaped: bool) -> str:
    if not escaped:
        run = [sys.executable, "-c", CALL, sock, path]
        return subprocess.run(
            run, capture_output=True, text=True, check=False
        ).stdout.strip()
    # Leave the agent's tree: a child forks the caller and exits, so the caller is reparented.
    read, write = os.pipe()
    if os.fork() == 0:
        os.setsid()
        if os.fork() == 0:
            os.dup2(write, 1)
            os.execv(sys.executable, [sys.executable, "-c", CALL, sock, path])
        os._exit(0)
    os.close(write)
    with os.fdopen(read) as f:
        return f.read().strip()


PERMISSION: dict[str, Json] = {
    "toolCall": {"toolCallId": "t1", "title": "touch x"},
    "options": [
        {"optionId": "allow", "name": "Allow", "kind": "allow_once"},
        {"optionId": "reject", "name": "Reject", "kind": "reject_once"},
    ],
}


def steer_over(rid: RpcId, session: str) -> bool:
    """A prompt while another is open: answers that one and says a last word of its turn; False
    (and an error) while a request is open."""
    with lock:
        before = current[0] if current else None
    if before and before[1] == "slow cross":
        current[0] = (before[0], "slow")  # it asks once
        params: dict[str, Json] = {"sessionId": session, **PERMISSION}
        ask_later = threading.Thread(
            target=ask, args=("session/request_permission", params), daemon=True
        )
        ask_later.start()
        while not asking:
            time.sleep(0.01)
    if asking:
        error: Json = {"code": -32603, "message": "a request is open"}
        send({"jsonrpc": "2.0", "id": rid, "error": error})
        return False
    if before and finish(before[0]):
        how = before[1].removeprefix("slow").strip()
        if how.startswith(("fail", "limit")):
            fail(before[0], how)
        else:
            result: Json = {"stopReason": "end_turn"}
            send({"jsonrpc": "2.0", "id": before[0], "result": result})
        say(session, "late words\n")
    return True


def fail(rid: RpcId, how: str) -> None:
    if how == "fail":
        return turn_error(rid, "API Error: 500", {"errorKind": "server_error"})
    data: dict[str, Json] = {"errorKind": "rate_limit"}
    if how != "limit-unknown":
        data["rateLimit"] = {
            "status": "rejected",
            "resetsAt": int(how.split()[1]),
            "rateLimitType": "five_hour",
            "utilization": 1.0,
        }
    turn_error(rid, "You've hit your session limit · resets 7am", data)


def turn_error(rid: RpcId, message: str, data: dict[str, Json]) -> None:
    error: dict[str, Json] = {
        "code": -32603,
        "message": f"Internal error: {message}",
        "data": data,
    }
    send({"jsonrpc": "2.0", "id": rid, "error": error})


def turn(rid: RpcId, session: str, text: str) -> None:
    def done(reason: str = "end_turn") -> None:
        if finish(rid):
            send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": reason}})

    scripted = [line[6:] for line in text.splitlines() if line.startswith("fake: ")]
    text = scripted[-1] if scripted else text
    if text == "fail" or text.startswith("limit"):
        finish(rid)
        return fail(rid, text)
    if text.startswith("call"):
        _, sock, path = text.split()
        say(session, call_runner(sock, path, text.startswith("call-escaped")))
        return done()
    if text == "umask":
        mask = os.umask(0)
        os.umask(mask)
        say(session, f"umask {mask:04o}")
        return done()

    if text == "auth":
        say(session, "Failed to authenticate. API Error: 401")
        send(
            {
                "jsonrpc": "2.0",
                "id": rid,
                "error": {"code": -32000, "message": "Authentication required"},
            }
        )
        return
    if text == "exit":
        os._exit(3)
    if text == "env":
        keys = ("RUNNER_TEST_VAR", "ANTHROPIC_API_KEY", "PASSED_TOKEN")
        say(session, " ".join(f"{k}={os.environ.get(k, '-')}" for k in keys))
        return done()
    if text.startswith("permission"):
        update(
            session,
            {
                "sessionUpdate": "tool_call",
                "toolCallId": "t1",
                "title": "touch x",
                "kind": "execute",
                "status": "pending",
            },
        )
        result = ask(
            "session/request_permission",
            {"sessionId": session, **PERMISSION},
        )
        say(session, f"permission: {json.dumps(result['outcome'])}")
        if text.endswith("slow"):
            cancelled.clear()
            cancelled.wait(30)
        return done()
    if text == "question":
        result = ask(
            "elicitation/create",
            {
                "sessionId": session,
                "mode": "form",
                "message": "Which colour?",
                "requestedSchema": {
                    "type": "object",
                    "properties": {
                        "colour": {"type": "string", "enum": ["red", "blue"]}
                    },
                },
            },
        )
        say(session, f"question: {json.dumps(result)}")
        return done()
    if text.startswith("slow"):
        cancelled.clear()
        say(session, "working")
        cancelled.wait(30)
        return done("cancelled" if cancelled.is_set() else "end_turn")
    if text.startswith("say "):
        say(session, text[4:])
        return done()
    if text == "malformed":
        # A permission request without its options' ids: the runner refuses it.
        result = ask(
            "session/request_permission",
            {"sessionId": session, "toolCall": {"toolCallId": "t1"}, "options": [{}]},
        )
        say(session, f"malformed: {json.dumps(result)}")
        return done()
    if text == "unknown":
        result = ask("fs/read_text_file", {"sessionId": session, "path": "/x"})
        say(session, f"unknown: {json.dumps(result)}")
        return done()
    if text == "notify":
        send({"jsonrpc": "2.0", "method": "auth/status_update", "params": {"ok": True}})
        return done()
    if text == "withdraw":
        asked = next_request_id()  # not `rid`: done() answers the prompt's
        send(
            {
                "jsonrpc": "2.0",
                "id": asked,
                "method": "session/request_permission",
                "params": {
                    "sessionId": session,
                    "toolCall": {"toolCallId": "t2", "title": "rm y"},
                    "options": [
                        {"optionId": "allow", "name": "Allow", "kind": "allow_once"}
                    ],
                },
            }
        )
        time.sleep(0.3)
        send(
            {
                "jsonrpc": "2.0",
                "method": "$/cancel_request",
                "params": {"requestId": asked},
            }
        )
        return done()
    if text == "later":
        say(session, "now")
        done()
        time.sleep(0.5)
        say(session, " and later")
        return
    say(session, f"echo: {text}")
    done()


def model_option(current: str) -> dict[str, Json]:
    """Claude's way to offer models: a select config option of category "model"."""
    return {
        "id": "model",
        "name": "Model",
        "category": "model",
        "type": "select",
        "currentValue": current,
        "options": [
            {"value": "big", "name": "Big"},
            {"value": "small", "name": "Small"},
        ],
    }


def main() -> None:
    log = Path(os.environ["FAKE_LOG"]).open("a") if os.environ.get("FAKE_LOG") else None
    for line in sys.stdin:
        msg = json.loads(line)
        if log:
            log.write(line)
            log.flush()
        method, rid, params = msg.get("method"), msg.get("id"), msg.get("params") or {}
        if method is None:
            asking.discard(rid)
            with answered:
                answers[rid] = msg.get("result", msg.get("error"))
                answered.notify_all()
            continue
        if method == "initialize":
            meta: Json = (
                {"steering": {"supported": True}}
                if os.environ.get("FAKE_STEERING")
                else None
            )
            send(
                {
                    "jsonrpc": "2.0",
                    "id": rid,
                    "result": {
                        "protocolVersion": 1,
                        "agentInfo": {"name": "fake", "version": "0"},
                        "agentCapabilities": {
                            "loadSession": True,
                            "sessionCapabilities": (
                                {}
                                if os.environ.get("FAKE_LOAD_ONLY")
                                else {"resume": {}}
                            ),
                        },
                        "_meta": meta,
                    },
                }
            )
        elif method == "session/new":
            if os.environ.get("FAKE_AUTH") == "fail-new":
                send(
                    {
                        "jsonrpc": "2.0",
                        "id": rid,
                        "error": {"code": -32000, "message": "Authentication required"},
                    }
                )
                continue
            result: dict[str, Json] = {"sessionId": str(uuid.uuid4())}
            if not os.environ.get("FAKE_NO_MODEL"):
                result["configOptions"] = [model_option("big")]
            send({"jsonrpc": "2.0", "id": rid, "result": result})
        elif method == "session/resume":
            send(
                {
                    "jsonrpc": "2.0",
                    "id": rid,
                    "result": {"configOptions": [model_option("big")]},
                }
            )
        elif method == "session/load":
            # The conversation so far comes back as updates before the answer.
            say(params["sessionId"], "history")
            send({"jsonrpc": "2.0", "id": rid, "result": {}})
        elif method == "session/set_config_option":
            val = params["value"]
            if not os.environ.get("FAKE_CONFIG_MODEL") and val not in ("big", "small"):
                send(
                    {
                        "jsonrpc": "2.0",
                        "id": rid,
                        "error": {
                            "code": -32602,
                            "message": f"fake has no model {val!r}; it has: big, small",
                        },
                    }
                )
            else:
                option = model_option(val)
                send(
                    {"jsonrpc": "2.0", "id": rid, "result": {"configOptions": [option]}}
                )
        elif method == "session/set_mode":
            send({"jsonrpc": "2.0", "id": rid, "result": {}})
        elif method == "_session/steering":
            send({"jsonrpc": "2.0", "id": rid, "result": {"outcome": "injected"}})
        elif method == "session/prompt":
            text = "".join(block.get("text", "") for block in params["prompt"])
            if os.environ.get("FAKE_STEER_BY_PROMPT") and not steer_over(
                rid, params["sessionId"]
            ):
                continue
            with lock:
                current.append((rid, text))
            threading.Thread(
                target=turn, args=(rid, params["sessionId"], text), daemon=True
            ).start()
        elif method == "session/cancel":
            cancelled.set()
        elif rid is not None:
            send(
                {
                    "jsonrpc": "2.0",
                    "id": rid,
                    "error": {"code": -32601, "message": method},
                }
            )


if __name__ == "__main__":
    main()
