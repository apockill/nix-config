"""Live smoke tests: a real Claude (Haiku) and a real Antigravity (Flash) session on a private
runner. They skip unless AGENT_RUNNER_LIVE_HARNESSES names the runner's harnesses file (the store
path in the `agent` wrapper's AGENT_RUNNER_HARNESSES), and each skips without its harness's
sign-in: Claude's token in the environment (its pass_env), agy's token file in ~/.gemini.

  AGENT_RUNNER_LIVE_HARNESSES=$(grep -o '/nix/store/[^ ]*harnesses.json' $(which agent)) \\
    CLAUDE_CODE_OAUTH_TOKEN=... pytest tests/test_live.py
"""

from __future__ import annotations

import os
from collections.abc import Iterator
from pathlib import Path

import pytest
from agent_runner.api_types import SessionStatus
from agent_runner.config import Config
from agent_runner.events import QuestionAsked
from conftest import Service, dig, wait_for

LIVE = os.environ.get("AGENT_RUNNER_LIVE_HARNESSES")
CLAUDE_MODEL = os.environ.get("AGENT_RUNNER_LIVE_CLAUDE_MODEL", "haiku")
AGY_MODEL = os.environ.get("AGENT_RUNNER_LIVE_AGY_MODEL", "gemini-3.8-flash-low")
AGY_SIGN_IN = Path.home() / ".gemini/antigravity-cli/antigravity-oauth-token"
TURN_SECONDS = 240.0

pytestmark = pytest.mark.skipif(
    not LIVE,
    reason="live: set AGENT_RUNNER_LIVE_HARNESSES to the runner's harnesses file",
)


def live_service(tmp_path: Path, harness: str) -> Service:
    assert LIVE
    config = Config.load(Path(LIVE))
    spec = config.harnesses.get(harness)
    if spec is None:
        pytest.skip(f"the harnesses file has no {harness}")
    if missing := [k for k in spec.pass_env if not os.environ.get(k)]:
        pytest.skip(f"no sign-in for {harness}: {', '.join(missing)} isn't set")
    # The session's scratch folder isn't marked trusted in the real .claude.json.
    spec = spec.model_copy(update={"claude_trust_file": None})
    service = Service(
        tmp_path,
        {
            "default": harness,
            "harnesses": {harness: spec.model_dump(mode="json", exclude_none=True)},
            "refused_env": [*config.refused_env],
        },
    )
    service.start()
    return service


@pytest.fixture
def claude(tmp_path: Path) -> Iterator[Service]:
    service = live_service(tmp_path, "claude")
    yield service
    service.stop()


@pytest.fixture
def antigravity(tmp_path: Path) -> Iterator[Service]:
    if not AGY_SIGN_IN.exists():
        pytest.skip(f"no sign-in for antigravity: {AGY_SIGN_IN} is missing")
    service = live_service(tmp_path, "antigravity")
    yield service
    service.stop()


def settled(service: Service, name: str, *states: str) -> SessionStatus:
    """The session once it's in one of `states`, or failed."""

    def reached() -> SessionStatus | None:
        s = service.status(name)
        return s if s.state in (*states, "failed") else None

    return wait_for(reached, TURN_SECONDS)


def idle(service: Service, name: str) -> SessionStatus:
    result = settled(service, name, "idle")
    assert result.state == "idle", result.reason
    return result


def test_claude_haiku_runs_a_turn_and_takes_a_message(claude: Service) -> None:
    claude.start_session(
        "live-claude",
        "Reply with exactly LIVE-ONE and nothing else.",
        model=CLAUDE_MODEL,
    )
    assert "LIVE-ONE" in idle(claude, "live-claude").last_message
    sent = claude.call(
        "POST",
        "/v1/sessions/live-claude/send",
        {"text": "Reply with exactly LIVE-TWO and nothing else."},
    )
    assert sent == {"delivery": "sent"}
    done = idle(claude, "live-claude")
    assert "LIVE-TWO" in done.last_message
    assert done.transcript and Path(done.transcript).exists()
    assert claude.client.stop("live-claude").state == "stopped"


def test_claude_asks_a_question_that_parks_until_answered(claude: Service) -> None:
    claude.start_session(
        "live-question",
        "Use the AskUserQuestion tool once to ask me which colour I prefer, with the options"
        " Red and Blue. Then reply with exactly COLOUR-<my answer in capitals>.",
        model=CLAUDE_MODEL,
    )
    s = settled(claude, "live-question", "waiting")
    assert s.state == "waiting", s.reason
    [asked] = s.pending
    assert isinstance(asked.body, QuestionAsked)
    # The question, then Claude's free-text "Other" field (question_0_custom).
    properties = dig(asked.body.schema_, "properties")
    assert isinstance(properties, dict)
    field = next(iter(properties))
    claude.call(
        "POST",
        f"/v1/sessions/live-question/requests/{asked.body.request_id}",
        {"action": "accept", "content": {field: "Blue"}},
    )
    assert "COLOUR-BLUE" in idle(claude, "live-question").last_message


def test_antigravity_flash_runs_a_turn(antigravity: Service) -> None:
    antigravity.start_session(
        "live-agy", "Reply with exactly LIVE-AGY and nothing else.", model=AGY_MODEL
    )
    assert "LIVE-AGY" in idle(antigravity, "live-agy").last_message
    antigravity.call("POST", "/v1/sessions/live-agy/stop", {})
