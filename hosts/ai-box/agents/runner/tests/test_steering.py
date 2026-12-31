"""turns.py's steering by a second prompt, against the stand-in agent doing it as agy does: the
steered-over prompt is answered at once, and the turn goes on until the last one is."""

from __future__ import annotations

import asyncio
import re
import time
from pathlib import Path
from typing import cast

import pytest
from acp.exceptions import RequestError
from acp.schema import InitializeResponse, PromptResponse
from agent_runner.agent import AgentProcess
from agent_runner.base import JsonObject
from agent_runner.bus import EventBus
from agent_runner.client import ClientError
from agent_runner.config import Config, HarnessSpec
from agent_runner.events import Failed, Prompted, StateChanged, TurnEnded
from agent_runner.limits import LimitNotices
from agent_runner.notify import Notifier
from agent_runner.peers import Peers
from agent_runner.session import Services, Session
from agent_runner.store import Limit, Record, Store
from agent_runner.wait import Waiting, wait
from conftest import Service, bodies, wait_for


def running(service: Service, name: str, task: str = "slow") -> None:
    service.start_session(name)
    service.client.send(name, task)
    service.wait_state(name, "running")


def deliveries(service: Service, name: str) -> list[tuple[str, str]]:
    return [(p.text, p.delivery) for p in bodies(service.events(name), Prompted)]


def states(service: Service, name: str) -> list[str]:
    return [s.state for s in bodies(service.events(name), StateChanged)]


def test_steers_go_in_at_once_and_the_turn_ends_once(service: Service) -> None:
    running(service, "s")
    assert service.client.send("s", "slow").delivery == "steered"
    wait_for(lambda: "late words" in service.status("s").last_message)
    time.sleep(0.2)
    # The first prompt has been answered; the turn hasn't ended.
    assert service.status("s").state == "running"
    assert not bodies(service.events("s"), TurnEnded)
    assert service.client.send("s", "hello").delivery == "steered"
    done = service.wait_state("s", "idle")
    assert done.last_message.endswith("echo: hello") and done.turns == 1
    assert len(bodies(service.events("s"), TurnEnded)) == 1
    assert states(service, "s") == ["idle", "running", "idle"]
    assert deliveries(service, "s") == [
        ("slow", "sent"),
        ("slow", "steered"),
        ("hello", "steered"),
    ]
    assert service.client.send("s", "again").delivery == "sent"
    assert service.wait_state("s", "idle").turns == 2


def test_wait_holds_until_the_steered_turn_is_over(service: Service) -> None:
    running(service, "w")
    service.client.send("w", "slow")
    wait_for(lambda: "late words" in service.status("w").last_message)
    # "late words" is the first prompt's, so it's no answer to the message.
    how = Waiting(every=0.05, timeout=0.5, idle=0)
    late = Waiting(marker=re.compile("^late"), every=0.05, timeout=0.5, idle=0)
    assert wait(service.client, "w", late).outcome == "TIMEOUT"
    service.client.send("w", "say NIX-DONE: new")
    service.wait_state("w", "idle")
    assert wait(service.client, "w", how).lines == ["MARKER NIX-DONE: new"]


def test_a_message_waits_for_an_open_request_then_goes_in(service: Service) -> None:
    service.start_session("p")
    service.client.send("p", "permission slow")
    service.wait_state("p", "waiting")
    assert service.client.send("p", "slow").delivery == "queued"
    assert service.client.send("p", "hello").delivery == "queued"
    assert service.status("p").queued == ["slow", "hello"]
    service.call("POST", "/v1/sessions/p/requests/p1", {"option_id": "allow"})
    done = service.wait_state("p", "idle")
    assert done.last_message.endswith("echo: hello")
    assert (done.queued, done.turns) == ([], 1)
    assert not bodies(service.events("p"), Failed)
    assert len(bodies(service.events("p"), TurnEnded)) == 1
    assert deliveries(service, "p") == [
        ("permission slow", "sent"),
        ("slow", "queued"),
        ("hello", "queued"),
        ("slow", "steered"),
        ("hello", "steered"),
    ]


def test_a_message_a_request_crossed_is_queued_not_lost(service: Service) -> None:
    running(service, "x", "slow cross")
    # Steered as far as the runner knows; the agent refuses it, having just asked.
    assert service.client.send("x", "hello").delivery == "steered"
    wait_for(lambda: service.status("x").queued == ["hello"])
    assert service.wait_state("x", "waiting").failed_turns == 0
    [refused] = bodies(service.events("x"), Failed)
    assert "couldn't be steered: a request is open" in refused.message
    service.call("POST", "/v1/sessions/x/requests/p1", {"option_id": "allow"})
    done = service.wait_state("x", "idle")
    assert done.last_message.count("echo: hello") == 1 and done.turns == 1
    assert len(bodies(service.events("x"), TurnEnded)) == 1


def test_a_failure_of_the_last_prompt_is_the_turns(service: Service) -> None:
    running(service, "f")
    service.client.send("f", "fail")
    assert service.wait_state("f", "idle").failed_turns == 1
    assert [e.error_kind for e in bodies(service.events("f"), Failed)] == [
        "server_error"
    ]
    assert not bodies(service.events("f"), TurnEnded)
    resets = int(time.time()) + 3600
    service.client.send("f", "slow")
    service.client.send("f", f"limit {resets}")
    assert service.wait_state("f", "limited").limit == Limit(
        resets_at=float(resets), kind="five_hour"
    )


def test_a_failure_of_the_steered_over_prompt_is_reported_too(service: Service) -> None:
    running(service, "f", "slow fail")
    service.client.send("f", "slow")
    wait_for(lambda: bodies(service.events("f"), Failed))
    assert service.status("f").state == "running"
    service.client.send("f", "fail")
    # Both failures are told, as one failed turn.
    assert service.wait_state("f", "idle").failed_turns == 1
    assert len(bodies(service.events("f"), Failed)) == 2
    running(service, "l", f"slow limit {int(time.time()) + 3600}")
    service.client.send("l", "slow")
    wait_for(lambda: service.status("l").limit)
    with pytest.raises(ClientError, match="hit the usage limit"):
        service.client.send("l", "more")
    assert service.status("l").state == "running"
    service.call("POST", "/v1/sessions/l/cancel", {})
    service.wait_state("l", "idle")


def test_cancel_ends_a_steered_turn(service: Service) -> None:
    running(service, "c")
    service.client.send("c", "slow")
    wait_for(lambda: "late words" in service.status("c").last_message)
    service.call("POST", "/v1/sessions/c/cancel", {})
    service.wait_state("c", "idle")
    [end] = bodies(service.events("c"), TurnEnded)
    assert end.stop_reason == "cancelled"


def test_an_agent_that_dies_after_a_steer_fails_the_session(service: Service) -> None:
    running(service, "d")
    service.client.send("d", "exit")
    s = service.wait_state("d", "failed")
    assert s.reason is not None and "exited (code 3)" in s.reason
    assert not bodies(service.events("d"), TurnEnded)
    assert service.client.send("d", "hello").delivery == "sent"
    assert service.wait_state("d", "idle").last_message == "echo: hello"


class Answers:
    """An agent whose prompts the test answers, when it likes."""

    running = True

    def __init__(self) -> None:
        self.prompts: dict[str, asyncio.Future[PromptResponse]] = {}

    async def prompt(self, session_id: str, text: str) -> PromptResponse:
        self.prompts[text] = asyncio.get_running_loop().create_future()
        return await self.prompts[text]

    def end(self, text: str) -> None:
        self.prompts[text].set_result(PromptResponse(stopReason="end_turn"))


def raced(tmp: Path) -> tuple[Session, Answers]:
    """A session on `Answers`: the test decides what the runner has seen when."""
    spec = HarnessSpec(command=["x"])
    config = Config(harnesses={"x": spec}, default="x")
    services = Services(
        config, EventBus(), Notifier(["true"]), Peers("/x"), LimitNotices()
    )
    record = Record(name="r", harness="x", dir="/", created_at=0.0, state="idle")
    record.agent_session_id = "s"
    session = Session(services, record, Store(tmp).files("r"))
    agent = Answers()
    session.agent = cast(AgentProcess, agent)
    session.init = InitializeResponse(protocolVersion=1)
    return session, agent


async def settle() -> None:
    for _ in range(10):
        await asyncio.sleep(0)


def test_a_turn_that_ends_as_the_message_goes_in(tmp_path: Path) -> None:
    async def race() -> None:
        session, agent = raced(tmp_path)
        assert await session.send("one") == "sent"
        await settle()
        # The agent has ended the turn, the runner hasn't taken the answer yet.
        agent.end("one")
        assert await session.send("two") == "steered"
        await settle()
        assert list(agent.prompts) == ["one", "two"]
        assert session.record.state == "running"
        agent.end("two")
        await settle()
        assert session.record.state == "idle" and session.turn is None
        # A moment later it's a new turn.
        assert await session.send("three") == "sent"
        await settle()
        agent.end("three")
        await settle()
        events = list(session.files.read_events())
        assert len(bodies(events, TurnEnded)) == 2 and session.record.turns == 2

    asyncio.run(race())


def test_a_harness_that_cant_be_steered_gets_it_as_the_next_turn(
    tmp_path: Path,
) -> None:
    async def refused() -> None:
        session, agent = raced(tmp_path)
        await session.send("one")
        await settle()
        for text in ("two", "three"):
            await session.send(text)
            await settle()
            for waiting in [t for t in agent.prompts if t != "one"]:
                refusal = RequestError(-32603, "busy")
                agent.prompts.pop(waiting).set_exception(refusal)
            await settle()
        assert session.queue == ["two", "three"]
        for text in ("one", "two", "three"):
            assert list(agent.prompts) == [text]
            agent.end(text)
            del agent.prompts[text]
            await settle()
        assert session.queue == [] and session.record.turns == 3

    asyncio.run(refused())


def test_a_message_queued_at_a_request_that_outlives_its_turn(tmp_path: Path) -> None:
    async def outlived() -> None:
        session, agent = raced(tmp_path)
        await session.send("one")
        await settle()
        asked: JsonObject = {
            "sessionId": "s",
            "toolCall": {"toolCallId": "t"},
            "options": [{"optionId": "ok", "name": "OK", "kind": "allow_once"}],
        }
        session.asked_by_agent("session/request_permission", 7, asked)
        assert await session.send("two") == "queued"
        agent.end("one")
        await settle()
        assert session.record.state == "waiting"
        assert list(agent.prompts) == ["one"]
        session.answer("p1", {"option_id": "ok"})
        await settle()
        assert list(agent.prompts) == ["one", "two"] and session.record.turns == 2
        for task in session.tasks:
            task.cancel()
        agent.end("two")
        await settle()

    asyncio.run(outlived())
