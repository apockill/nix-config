# desk-idle: once an hour, switches off what's on at the desk (arm motors, desk light, projector)
# and the printer's chamber light when nothing is using it. monitor.py keeps the model from running
# while everything is off. A Claude model decides (Alex, 11-13: the local model switched things off
# while in use); the job has terminal and vision (Alex's OK), set on the job. It never releases an
# arm that holds something (Alex, 12-17: "When I came in this morning, the robot was resting with
# a red cube still gripped in its gripper."): monitor.py reports the hold, a person takes it out.
{
  aiBox.hermesCron.desk-idle = {
    emoji = "💤";
    schedule = "30 * * * *";
    monitorScript = ./monitor.py;
    prompt = ''
      The line above lists what is on (ASLEEP: answer exactly [SILENT]). Switch off what isn't
      in use, with the lab apps in /var/lib/hermes/sites (`box <instance> --help`).

      Answer with exactly one of these; any other word is posted to Alex:
      - [SILENT] if you switch nothing off.
      - what you switched off (headline e.g. `Switched off Projector, Chamber-light`), with
        any error and nothing else.
      - for an idle arm that holds something (the line lists `arm-holding:`): leave its motors
        on, never rest or release it, and say the arm is idle holding <what> and needs a person
        to take it out (after any headline). Say it only on the first idle run: the arm's last
        command was under 2 hours ago; later runs leave it out.

      In use (when in doubt, it is):
      - desk (arm-motors, Desk-light, Projector): a lab instance (lab-motion, lab-arm,
        lab-calibration, lab-scanner, lab-world, lab-projector) runs a goal or holds a lease
        (`box <inst> health --json`), or the arm took a command in the last hour
        (`box lab-arm events --json`).
      - Chamber-light (the 3D printer's, listed only between prints): lab-printer runs a goal or
        holds a lease, its door is open, its last print ended under an hour ago
        (`box lab-printer status --json`, `history --json`; UTC), or someone watches its camera
        (`curl -s 127.0.0.1:8070/api/v1/printers/1/camera/status`: `active`).
      - either: an agent job ran its box calls or looked through its cameras in the last hour
        (`agent list`, `agent peek <job> 40`; writing or testing code doesn't count), or the
        overhead photo shows a person or a hand (`box lab-cam-top snapshot -o
        /var/lib/hermes/.hermes/cache/desk-idle.jpg`, then vision; the robot arm is always there).

      Only read-only calls until you switch off, with exactly:
      - arm-motors (not holding): box lab-motion rest --json, then box lab-arm release --json
        only if the rest succeeded; else leave it powered and say the rest failed
      - Desk-light: box lab-projector set-light --no-on --json
      - Projector: box lab-matter switches off <its id from box lab-matter switches>
      - Chamber-light: box lab-printer set-light --no-on --json
      Then read them back (lab-arm state, lab-matter switches, lab-printer status). Never touch
      anything else or stop a job.
    '';
  };
}
