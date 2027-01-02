---
name: create-webapp
description: "Use when creating, modifying, deploying, or debugging web apps and dashboards on ai-box."
version: 1.0.0
author: Alex Thiele + Hermes Agent
platforms: [linux]
---

# Creating and Modifying Webapps on ai-box

This skill outlines the lifecycle, delegation patterns, and verification standards for web applications hosted on `ai-box` (`*.alexthiele.io`).

## Architecture

- **Repository:** All apps live in the private repository [`apockill/ai-box-apps`](https://github.com/apockill/ai-box-apps), cloned locally to `/var/lib/hermes/projects/sites/`.
- **Dynamic Routing:** Caddy serves each running instance at `https://<address>.alexthiele.io` from its socket, `/run/sites/<address>/app.sock`. An instance is declared in `/var/lib/hermes/projects/sites/namespaces/<namespace>.yaml` (`default.yaml` holds the apps that belong to no system; the robot cell's are in `lab.yaml` and `lab-sim.yaml`); the apps runner (`box ns ...`) runs it under process-compose. No custom Caddy configuration or Nix rebuilds are required.
- **Root Portal:** `https://alexthiele.io` / `https://portal.alexthiele.io` dynamically scans all app directories and renders the catalog.
- **Single-Directory Isolation:** An app's code is self-contained in `apps/<name>`; its instances' state lives in `/var/lib/hermes/sites-instances/<address>/` (`$SITES_STATE_DIR`). Deleting an app: a `box change` that drops its namespace entries and `apps/<name>`; once merged, `box ns destroy <address>` for its state.
- **Changing anything:** every change goes through `box change new <name> --request "<his words>"`, commits in the working tree it prints, `box change review <name>` and `box change merge <name>`; the pre-push hook refuses every push of `main`. The steps are in the repo's `AGENTS.md`, "Changing the repository"; more in `references/spec-workflow.md`, and for running the merge in ai-box-coding-jobs `references/queued-merges.md`.

## Verification and Quality Standard

- **Atomic Verified Commits:** 1 commit in `ai-box-apps` = 1 fully verified, functioning change. Never commit code before proving it works live.
- **Visual Verification Gate:** Always inspect the rendered page visually using `vision_analyze` and capture a screenshot (`MEDIA:/var/lib/hermes/.hermes/browser_screenshots/<app>.png`). Do not rely solely on DOM queries or HTTP status codes—DOM elements can be present in the tree while visually blank, clipped, or occluded.
- **Reporting Gate:** Never report an app or feature as complete until verified end-to-end with high confidence.

## Core Rules

1. **Delegate Coding to a coding agent with `agent`:**
   Hermes is an orchestrator. Delegate coding and UI creation to a coding agent: `agent start "<app>: <job>" <dir> <task-file>` (uses the agent runner's default harness, set by `aiBox.agents.runner.default`; `--harness claude|antigravity` overrides, `--model` picks the model). Its agentic coding loop does a better job than Hermes's for real code changes, so prefer it for any non-trivial edit. Wait on it with `agent wait`, follow it with `agent peek`, steer with `agent send`, end it with `agent stop`.
   The harnesses run on the agent's own subscriptions (flat rate, no per-token API billing); never set `ANTHROPIC_API_KEY` or a Gemini API key, which would switch to metered billing.
2. **Start from Templates:**
   Every app starts from the one template, a node app (`app.py` declares a `Node`; `libs/node` serves its API, health and page), rather than from scratch: see [`templates/backend/README.md`](/var/lib/hermes/projects/sites/templates/backend/README.md).
3. **App Metadata:** Every app must have a valid `meta.json` (`title`, `description`, `icon`; `libs/appkit/manifest.py` has the optional fields, and any other is refused) in its root. An app that wraps a third-party server we don't write (code-server, noVNC, the Hermes dashboard) also sets `"upstream": "<what it wraps>"`.
3a. **An app's API is its CLI (`box`, already on PATH: `box <app> --help`).** It generates a command for every `/api` route of every app from its `/openapi.json` over `app.sock` (`box <app> --help`, `box <app> <cmd> --flag`, `box <app> api METHOD PATH`). Alex wants every useful UI action usable by an LLM this way, without a browser. So for every backend:
   - A node app declares its calls and actions on its `Node`, each with a one-sentence imperative docstring (it becomes `--help`); `libs/node` serves them, health and the schemas (`templates/backend/README.md`). In an app that is plain FastAPI, every `/api` route has such a docstring and `GET /api/health` exists.
   - Need a convenience or composite command? Add an API endpoint; the UI can use it too. Never write CLI-side code per app.
   - **Agent calls (Alex):** a call made for an agent's workflow is tagged with box's agent category and listed first in `--help`; never delete one as dead code (its user is the agent). Add one when you did the same thing in about three separate places to finish a task, or when it's general and clearly useful later; no frivolous APIs. Report friction and propose fixes in your handover.
   - UI-only routes: pages outside `/api` get `include_in_schema=False`; UI-only `/api` routes (video streams) get `openapi_extra={"x-box": {"hidden": "<reason>"}}`. Override an awkward command name with `{"x-box": {"command": "..."}}`.
   - Run `box lint <app>` after any backend change (it checks a running app, so restart first). Use `box` instead of `curl --unix-socket` for checks and for operating apps.
   - Spec and naming rules (CRUD mapping, output format): `/var/lib/hermes/workspace/designs/box.md`.
4. **Portless Socket Binding:** Server backends bind to `$SITES_RUNTIME_DIR/app.sock` (the apps runner sets it; an app from the template gets this from `libs/node`). Never hardcode TCP ports in web servers. Persistent data goes in `$SITES_STATE_DIR`.
5. **Instances are owned by the apps runner:** `ai-box-apps-runner` runs the repo's apps runner (`tools/runner`, over process-compose), which launches, health-checks and heals every declared instance. Never start a copy (`python main.py`, `./start.sh`) by hand: it has no runtime or state directory, and a copy of a live instance would take over its socket. Test backend logic with imports or FastAPI's `TestClient`. To pick up code changes, run `box restart <app>` (it waits until the app is back up; doesn't count against the healing cap). Don't kill the PID; that counts as a crash.
6. **Dotfiles Boundary:**
   Apps live entirely in `ai-box-apps`. Never modify NixOS configuration or Caddy rules for individual applications. If a system change or shared package is needed, propose a PR against `nix-config` and ask Alex first.
7. **Mobile and Foldable Support:**
   Test viewports down to narrow screens (280px–340px width, such as the Pixel 11 Pro Fold outer display). Ensure primary controls and status indicators remain visible without layout breakages or horizontal overflow.
8. **Apps that drive hardware** (Vector, other robots, devices on the LAN): read `references/robotics-hardware-bridges.md` first. Add a rule there only after actually hitting the problem.
9. **Keep start scripts plain.** The apps runner already restarts an app whose command exits, so a start script has no retry loops or per-process restarts of its own: start each process, `wait -n` on the ones that must live, stop the rest cleanly. Alex reads these scripts and asks why when one is complicated. Wrapping a third-party server, or moving a systemd service out of nix-config into an app: `references/upstream-wrapped-apps.md` (its "Moving a host service" section), with the two-PR cutover in ai-box-coding-jobs `references/stacked-changes.md`.

## Workflow

### Creating a New App

1. Open the change, scaffold in its working tree, and declare the app's instance there:
   ```bash
   box change new <app-name> --request "<his words>"   # prints <working tree>
   BOX_SITES=<working tree> box template new <app-name> --template backend
   # then add `  <app-name>: {app: <app-name>}` under instances: in namespaces/default.yaml
   ```
2. Delegate the implementation to a coding agent:
   ```bash
   agent start "<app-name>: initial implementation" <working tree>/apps/<app-name> <task-file>
   agent wait <session>   # until it reports done (or needs you); agent peek <session> shows its output
   ```
3. Verify live operation:
   - For backends: verify the instance is up (`box ns list`) and `curl -s --unix-socket /run/sites/<address>/app.sock http://localhost/` returns 200.
   - For public routing: test over Cloudflare Access with service tokens.
   - For visuals: navigate Chromium via CDP, capture screenshot, and verify layout with `vision_analyze`.
4. Commit in the change's working tree: `git add apps/<app-name> namespaces/<namespace>.yaml && git commit -m "feat(<app-name>): initial implementation"`, then `box change review <app-name>`. Stage only your own paths.

### Modifying an Existing App

1. Inspect existing files in `/var/lib/hermes/projects/sites/apps/<app-name>/`.
2. Hand a coding agent targeted instructions (`agent start`).
3. If the backend process was modified, restart the process to clear in-memory caches.
4. Verify endpoints over the Unix domain socket and inspect the rendered visual state in Chromium before committing.

### Repo-wide changes (several apps, shared tooling)

1. Develop in the working tree `box change new` prints, never in the live checkout; delegate to a coding agent (`agent start`) with a brief that forbids restarting apps, touching the live checkout, non-GET requests to live sockets (Vector moves a physical robot) and pushing.
2. Before merging, `box snapshot <app> -o <dir>/<app>.json` for each app (status, content type and JSON keys of every GET endpoint; GET only, so it's safe on hardware apps). Run `box diff <app> <file>` against the still-old apps once, to prove the comparison itself is clean before restarting anything.
3. Merge with `box change merge <name>`, then `box restart <address>` for each instance its output names, one at a time (it waits for a new PID and `up`). Check `agent list` and `hermes kanban list --status running` first for apps a job is using. After each: `box diff <app> <file>`, `box lint <app>`, and one or two read-only `box <app> ...` commands.
4. An app that fails its diff or lint gets a fix through its own change.

## Troubleshooting

- **502 "<address> isn't running":**
  The address has no runtime directory under `/run/sites/`. Check the instance is declared and running (`box ns check`, `box ns list`); an app no namespace file names doesn't run.
- **Any other 502 Bad Gateway:**
  The backend is down or its socket is gone. The runner heals this on its own within ~2–5 min. Check `/var/lib/apps-health/status.json`, the portal's Status tab, and `/run/sites/<address>/app.log`.
- **404:** the app itself answered; check the path.
- **Never commit ignored artifacts** (`node_modules`, `__pycache__`): `nix develop` copies the tracked tree into the store whenever the checkout changed, and with ~24k `node_modules` files tracked plus `.pyc` churn, every first restart sat in `starting` for ~4 min (nix-daemon at 100% CPU). `git ls-files -ci --exclude-standard` lists offenders; untrack with `git rm --cached`.
- **App marked `failed`:** auto-healing gave up after 3 restarts in an hour, and the `apps-health` cron job pinged Alex. Fix the cause, then re-arm: delete `/run/sites/<address>/.runner.failed` or commit a change to the app.
- **Cloudflare Access Verification:**
  Include `CF-Access-Client-Id` and `CF-Access-Client-Secret` headers when making automated curl checks against `*.alexthiele.io`.
- **Git Tracking for Flakes:**
  Nix requires all files in the flake directory to be tracked by Git. Run `git add <app-name>` before running `nix develop` or `start.sh`.
