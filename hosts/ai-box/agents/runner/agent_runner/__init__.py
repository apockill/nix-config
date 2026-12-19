"""The agent runner: every coding agent session on ai-box, over the Agent Client Protocol.

`agent serve` is the service (server.py). Each session is a harness's own ACP server
(claude-agent-acp, `agy acp`) running as a subprocess of the service; the service holds the
connection and serves a local HTTP API on a unix socket (api.py). Every other verb of `agent` is
the CLI for that API (cli.py). README.md (next to this package) says what the runner is, its
transport and states, and the behaviours worth knowing; api_types.py has the routes and bodies,
events.py the events, and `agent --help` the CLI.

It is built on libraries for everything they cover: the ACP Python SDK (agent-client-protocol:
the JSON-RPC connection, the protocol's pydantic models), pydantic for the runner's own records,
FastAPI and uvicorn for the API, httpx for the CLI's calls. What is the runner's own: sessions
that outlive their callers, the event log and its fan-out, parking requests until someone answers,
jobs and `wait`, the vendors' differences, notifying Alex, and the CLI.

The modules, from the bottom up:
  base, errors  the strict pydantic base and the expected failures
  config      the harnesses file and the runner's fixed limits
  events      the events; store: sessions on disk; bus: numbering, fan-out
  vendors     where the harnesses differ; agent: one agent process on the ACP SDK; opening: its
              session (new, resumed, loaded), mode and model
  parking     permissions and questions waiting for an answer; notify: telling Alex
  limits      usage limits, from the turn error's data
  inbox       what its agent sends a session; turns: its turns, failures and queue; session: one
              session, its process and state
  runner      every session, by name; peers: who calls (from inside a session or not)
  api_types, api, server   the API (FastAPI) and the service (uvicorn)
  client, render, jobs, wait, cli   the CLI
  kanban_lane  `agent kanban-lane`: Hermes kanban cards as jobs (the one Hermes coupling)
"""
