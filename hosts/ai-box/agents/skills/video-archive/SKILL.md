---
name: video-archive
description: "Use when project work is worth filming. Save B-roll."
---

# Video archive (B-roll for Alex's YouTube)

Alex makes YouTube videos (@apocchill) about what he builds with ai-box: the robot cell, the 3D
printer, the desk, the framework. The script can be rebuilt later from conversations and git;
footage can't. This archive keeps the footage plus a note that says what it shows.

## Is it worth saving? Uniqueness.

"New" and "first" are counted against **what's in the archive**, not against what happened
before: the first time a thing's footage gets into the archive is its first, even if the robot did
it last week. So while the archive is young nearly everything qualifies; and footage ages out (the
bag in hours, renders in days), so capture it while it still exists.

Save a moment when it would be **new to a viewer**, in Alex's words:
- **Things improving**: the same task, visibly better than before (montage material: keep the
  before too if it's still in the buffer).
- **Things failing in a unique way**: a new or funny failure, not the tenth identical one.
- **Things succeeding in a unique way**, or better than before: a first, a new trick, a clean
  end-to-end run.
- **Things being built**: a new UI feature (screenshot or screen recording), a desk/lab view
  being scrubbed, a new part or device moving for the first time.

Skip: routine repeats, runs no different from one already in the archive (check `index.md`),
pure refactors with nothing to see, and every test run. When unsure, one short clip is cheap; a
flood of near-identical clips is not.

## Don't get distracted: hand it to a subagent

Noticing is your job; capturing isn't. Hand the capture to a subagent or background task with:
the time window, the project, which views saw it, and two sentences on what happened and why it's
worth showing. Then carry on with your task. Never pause a robot or a job to film it.

## Layout

`/var/lib/hermes/media/archive/` (backed up nightly to Drive):

```
index.md                                       one line per moment, newest last
2026/2026-12-21_1430_lab_first-plate-lift/     YYYY-MM-DD_HHMM (local time, start)_<project>_<slug>
  cam-top.mp4  cam-wrist.mp4  cam-printer.mp4  one file per view that saw it
  desk-render.mp4  ui-*.png  screen-*.mp4      renders, screenshots, screen recordings
  notes.md
```

`notes.md`:

```
---
project: lab            # lab, desk, printer, framework, ...
start: 2026-12-21T14:30:05-08:00
end:   2026-12-21T14:32:40-08:00
kind:  success          # improving | failure | success | built
files: [cam-top.mp4, cam-wrist.mp4]
links: [Discord thread / session id, PRs as URLs, design doc]
---
What happened, in plain words, and what came just before.
Why it's worth showing (what's unique). Best view and best moment (e.g. "cam-wrist 0:40").
```

`index.md` line: `- 2026-12-21 14:30 · lab · success · first plate lift off the printer bed · 2026/2026-12-21_1430_lab_first-plate-lift/`

## Capturing

- **Lab cameras** (cam-top, cam-wrist, cam-printer): the lab bag keeps the last 4 h of every camera
  at full rate, so you can decide after the fact. The exception is cam-printer: the bag keeps it only
  while the bag's own `follow` has a reader, which a running print's timelapse gives it and
  `box lab-cam-printer echo` doesn't. For robot work at the printer, start a recording before the
  first move, check that its frames rise, and cancel it after the last one:
  `box lab-render record --sources '["cam-printer"]' --fps 10 --detach`, then
  `box lab-render record status <id>` and `record cancel <id>`. Render **one view per file**, not tiled, then copy it in: render keeps its MP4s
  only 7 days.
  ```
  box lab-render video --sources '["cam-top"]' --from-time 2026-12-21T14:30:00-08:00 --to-time 2026-12-21T14:32:45-08:00 --json
  box lab-render artifact --name <artifact name> -o <moment folder>/cam-top.mp4
  ```
  Add a little lead-in and tail (~5-10 s). Long, slow work (a print, a calibration run): add a
  timelapse with `--every-s` or `--speed` as `<view>-timelapse.mp4`.
- **UIs and renders** (desk, lab-sculpt, any `*.alexthiele.io` page): a screenshot, or a short
  screen recording of the interaction (e.g. scrubbing the desk timeline) from the browser.
- Open each file once to check it shows the moment (not black, not the wrong window) before you
  write the note.

## Showing it to Alex on Discord is different

The archive's rule (one view per file, full rate) is for editing later. When you show Alex a run in
chat, send **one sped-up panel of all the cameras** instead (Alex: "when showing me stuff on discord,
I still prefer a sped up panel of all the cameras"): `box lab-render video --sources
'["cam-top","cam-wrist","cam-printer"]' --layout grid --speed 8 --motion-only --max-mb 9`, rendered
within the bag's 4 h, split into parts if the range is long.
