"""Tests for config.py: the harnesses file."""

from __future__ import annotations

import json
from pathlib import Path

import pytest
from agent_runner.base import JsonObject
from agent_runner.config import Config, HarnessSpec
from pydantic import ValidationError


def write(tmp_path: Path, data: JsonObject) -> Path:
    path = tmp_path / "harnesses.json"
    path.write_text(json.dumps(data))
    return path


def test_the_harnesses_file_as_default_nix_writes_it(tmp_path: Path) -> None:
    config = Config.load(
        write(
            tmp_path,
            {
                "default": "claude",
                "harnesses": {
                    "claude": {
                        "command": ["claude-agent-acp"],
                        "env": {"CLAUDE_CONFIG_DIR": "/c"},
                        "mode": None,
                        "transcript": "/c/{cwd_slug}/{session_id}.jsonl",
                        "pass_env": ["CLAUDE_CODE_OAUTH_TOKEN"],
                        "claude_trust_file": "/c/.claude.json",
                    },
                    "antigravity": {
                        "command": ["agy", "acp"],
                        "mode": "auto",
                        "model": "gemini-4-neon-high",
                    },
                },
                "refused_env": ["ANTHROPIC_API_KEY"],
            },
        )
    )
    assert config.default_harness == "claude"
    assert config.refused_env == ["ANTHROPIC_API_KEY"]
    assert config.harnesses["antigravity"] == HarnessSpec(
        command=["agy", "acp"], mode="auto", model="gemini-4-neon-high"
    )
    assert config.harnesses["claude"].pass_env == ["CLAUDE_CODE_OAUTH_TOKEN"]


@pytest.mark.parametrize(
    "data, error",
    [
        ({"default": "x", "harnesses": {"x": {"command": ["a"], "cmd": 1}}}, "cmd"),
        ({"default": "y", "harnesses": {"x": {"command": ["a"]}}}, "isn't defined"),
        ({"default": "x", "harnesses": {"x": {"command": []}}}, "at least 1 item"),
        ({"default": "x", "harnesses": {"x": {"command": "a"}}}, "harnesses.x.command"),
        (
            {"default": "x", "harnesses": {"x": {"command": [1]}}},
            "harnesses.x.command.0",
        ),
        ({"harnesses": {"x": {"command": ["a"]}}}, "default\n  Field required"),
        ({"default": "x", "harnesses": {"x": {"command": ["a"]}}, "more": 1}, "more"),
    ],
)
def test_a_file_that_does_not_fit_stops_the_service(
    tmp_path: Path, data: JsonObject, error: str
) -> None:
    with pytest.raises(ValidationError, match=error):
        Config.load(write(tmp_path, data))


def test_refused_env_is_optional(tmp_path: Path) -> None:
    config = Config.load(
        write(tmp_path, {"default": "x", "harnesses": {"x": {"command": ["a"]}}})
    )
    assert config.refused_env == []
