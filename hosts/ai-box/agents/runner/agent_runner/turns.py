"""A session's turns: sending a message (a new turn, steered into the running one, or queued),
running a turn, how it fails, and cancelling. A part of `Session`.

A turn is one session/prompt, plus one for each message steered in as a prompt. The agent answers
a prompt that was steered over at once, long before the work is done, so the turn ends when none
of its prompts is open, and the last answer says how it ended. This is the same for every harness:
one that isn't steered so has one prompt per turn.

A turn that fails is an `error` event with the agent's own error kind and data. A usage limit
(limits.py) makes the session `limited` until the reset, and Alex is told once per reset; other
failures are told once they repeat (REPEATED_FAILURES in a row). Queued messages are in the
session's record, so a runner restart doesn't lose them, and they go before a newer message.
"""

from __future__ import annotations

import asyncio
import time
from collections.abc import Coroutine
from typing import override

from acp.exceptions import RequestError
from acp.schema import InitializeResponse, PromptResponse

from .agent import AUTH_REQUIRED, AgentExited, AgentProcess
from .base import JsonValue
from .config import REPEATED_FAILURES, SETUP_SECONDS, HarnessSpec
from .errors import RunnerError
from .events import Cancelled, Delivery, Failed, Prompted, TurnEnded
from .inbox import Inbox
from .limits import LimitNotices, active, describe, limit_of, turn_error
from .store import Limit
from .vendors import STEERING, SteeringResult, steering, steers


class Turns(Inbox):
    """A session's turns (Session's base: these use its state)."""

    agent: AgentProcess | None
    init: InitializeResponse | None
    turn: asyncio.Task[None] | None
    # The running turn's open prompts and their texts, oldest first, and the answers to take.
    prompts: dict[asyncio.Task[PromptResponse], str]
    answered: asyncio.Queue[asyncio.Task[PromptResponse]]
    limit_notices: LimitNotices

    @property
    def spec(self) -> HarnessSpec:
        raise NotImplementedError

    @property
    def alive(self) -> bool:
        raise NotImplementedError

    @property
    def agent_session(self) -> str:
        raise NotImplementedError

    def tell_alex(self, message: str) -> None:
        raise NotImplementedError

    def spawn(self, coro: Coroutine[object, None, None]) -> None:
        raise NotImplementedError

    async def open(self, resume: str | None) -> None:
        raise NotImplementedError

    async def fail(self, reason: str) -> None:
        raise NotImplementedError

    def explain(self, error: BaseException, doing: str) -> str:
        raise NotImplementedError

    @property
    def queue(self) -> list[str]:
        return self.record.queued

    async def send(self, text: str) -> Delivery:
        """Hand the agent a message: a new turn, steered into the running one, or queued."""
        if self.record.state == "stopped":
            raise RunnerError(f"{self.name} is stopped", 409)
        if (
            (limit := self.record.limit)
            and active(limit, time.time())
            and limit.resets_at is not None
        ):
            raise RunnerError(
                f"{self.name} hit the {describe(limit)}; send again after that",
                429,
                limit.resets_at,
            )
        if not self.alive:
            if not self.record.agent_session_id:
                raise RunnerError(
                    f"{self.name} never started, so there's nothing to resume", 409
                )
            await self.open(resume=self.record.agent_session_id)
        if self.turn and not self.turn.done():
            if await self.steer(text):
                return "steered"
            if self.turn and not self.turn.done():
                return self.enqueue(text)
        if self.queue:
            # Messages queued before (a turn that failed, the agent or the runner restarted)
            # go first, in order.
            delivery = self.enqueue(text)
            self.next_turn()
            return delivery
        self.start_turn(text)
        return "sent"

    def enqueue(self, text: str) -> Delivery:
        self.queue.append(text)
        self.save()
        self.emit(Prompted(text=text, delivery="queued"))
        return "queued"

    async def steer(self, text: str) -> bool:
        """Put a message into the running turn, the way the harness takes one (vendors.py); False
        if it can't now, or ever."""
        assert self.agent and self.init
        if self.spec.steer_by_prompt:
            if self.record.state != "running":
                return False  # its own request is open; `unparked` sends what's queued
            self.queue.append(text)
            self.steer_queued()
            return True
        if not steers(self.init):
            return False
        raw = await self.agent.extension(
            STEERING, steering(self.agent_session, text), SETUP_SECONDS
        )
        if SteeringResult.model_validate(raw or {}).outcome != "injected":
            return False
        self.emit(Prompted(text=text, delivery="steered"))
        return True

    def steer_queued(self) -> None:
        """The queued messages, in order, as prompts into the running turn."""
        while self.queue:
            text = self.queue.pop(0)
            self.save()
            self.emit(Prompted(text=text, delivery="steered"))
            self.prompt(text)

    @override
    def unparked(self) -> None:
        """A request of the agent's was answered or withdrawn: what was queued meanwhile goes."""
        if self.record.state == "running" and self.spec.steer_by_prompt:
            self.steer_queued()
        elif self.record.state == "idle" and self.queue:
            self.next_turn()

    def prompt(self, text: str) -> None:
        assert self.agent
        task = asyncio.create_task(self.agent.prompt(self.agent_session, text))
        self.prompts[task] = text
        task.add_done_callback(self.answered.put_nowait)

    def start_turn(self, text: str) -> None:
        self.first_update.clear()
        self.emit(Prompted(text=text, delivery="sent"))
        self.last_text = ""
        self.record.turns += 1
        self.prompt(text)
        self.turn = asyncio.create_task(self.run_turn())
        self.settle_state()

    def next_turn(self) -> None:
        """The oldest queued message, as a new turn."""
        text = self.queue.pop(0)
        self.save()
        self.start_turn(text)

    async def run_turn(self) -> None:
        """Take the prompts' answers as they come, until none is open."""
        gone = False
        try:
            while self.prompts:
                gone = not await self.take_answer(await self.answered.get()) or gone
        finally:
            self.first_update.set()
            if self.turn is asyncio.current_task():
                self.turn = None
        if gone:
            return
        self.settle_state()
        if self.queue and self.record.state in ("idle", "running"):
            self.next_turn()

    async def take_answer(self, prompt: asyncio.Task[PromptResponse]) -> bool:
        """One prompt's answer: a failure is reported at once, the turn's end only when no other
        prompt is open. False if the agent is gone."""
        oldest = next(iter(self.prompts)) is prompt
        text = self.prompts.pop(prompt)
        try:
            stop_reason = prompt.result().stop_reason
        except RequestError as e:
            if e.code == AUTH_REQUIRED:
                await self.fail(self.explain(e, "the turn failed"))
                return False
            if not oldest and turn_error(e.data).error_kind is None:
                # An accepted prompt closes the one before it, and that's still open: the agent
                # never took this one (a request of its own crossed it on the way).
                self.emit(Failed(message=f"the agent couldn't be steered: {e}"))
                self.enqueue(text)
                return True
            self.turn_failed(f"the turn failed: {e}", e.data)
        except RunnerError as e:
            self.turn_failed(f"the turn failed: {e}", None)
        except AgentExited:
            return False  # watch() reports it
        else:
            if not self.prompts:
                self.ended_well(stop_reason)
        return True

    def ended_well(self, stop_reason: str | None) -> None:
        self.record.limit = None
        self.record.failed_turns = 0
        self.save()
        self.emit(TurnEnded(stop_reason=stop_reason))

    def turn_failed(self, message: str, data: JsonValue) -> None:
        """An error event with the agent's error kind and data; a limit, or a repeat, is told."""
        kind = turn_error(data)
        self.emit(Failed(message=message, error_kind=kind.error_kind, data=data))
        if limit := limit_of(kind):
            self.limited(limit)
            return
        if self.prompts:
            return  # the turn goes on: its last answer says whether it failed
        self.record.failed_turns += 1
        self.save()
        if self.record.failed_turns == REPEATED_FAILURES:
            self.tell_alex(
                f"agent-runner: session {self.name} ({self.record.harness}): its last"
                f" {REPEATED_FAILURES} turns failed; the last: {message[:300]}"
            )

    def limited(self, limit: Limit) -> None:
        """The account's usage limit: `limited` until it resets (then `idle` again by itself);
        queued messages stay queued. Alex hears of it once per reset."""
        self.record.limit = limit
        self.save()
        now = time.time()
        if self.limit_notices.first(self.record.harness, limit, now):
            queued = f"; {len(self.queue)} queued messages wait" if self.queue else ""
            self.tell_alex(
                f"agent-runner: {self.record.harness} hit its {describe(limit)}: session"
                f" {self.name} is limited (sends are refused until then){queued}"
            )
        if limit.resets_at is not None:
            self.spawn(self.limit_ends(limit, limit.resets_at - now))

    async def limit_ends(self, limit: Limit, after: float) -> None:
        await asyncio.sleep(max(0.0, after))
        if self.record.limit == limit and not (self.turn and not self.turn.done()):
            self.settle_state()

    async def cancel(self) -> None:
        """End the turn, cancel open requests, drop the queue; the agent stays up."""
        self.queue.clear()
        self.save()
        for request_id in list(self.parking.open):
            self.resolved(request_id, self.parking.cancel(request_id))
        if self.agent and self.alive and self.record.agent_session_id:
            await self.agent.cancel(self.agent_session)
            self.emit(Cancelled())
