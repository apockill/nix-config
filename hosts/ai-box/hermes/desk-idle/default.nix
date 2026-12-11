# desk-idle: puts Alex's desk to sleep (arm rested and released, desk light and projector off)
# once nothing has used it for an hour, and the printer's chamber light likewise once nothing has
# used the printer for an hour (Alex, 12-10: the X2D leaves it on after every print). monitor.py
# is only a cheap gate: while everything is off no model runs; while something is on, a Claude
# agent (Alex, 11-13: smarter than the local model, which twice switched the projector off while
# the desk was in use) decides once an hour. The job needs terminal and vision (Alex's explicit
# OK for this job); its toolsets are set on the job.
{
  aiBox.hermesCron.desk-idle = {
    schedule = "30 * * * *";
    monitorScript = ./monitor.py;
    prompt = ''
      The line above is desk-idle's gate. ASLEEP: answer exactly [SILENT]. AWAKE ... lists
      what is on (arm-motors, Desk-light, Projector, and Chamber-light: the 3D printer's, listed
      only while it isn't printing). Decide, for the desk and for the printer separately, whether
      it is in use, and only if it is clearly idle switch off what of it is on. The desk is a
      robot cell run by the lab apps in /var/lib/hermes/sites (`box <instance> --help` lists
      each one's calls); the printer, a Bambu X2D, is its lab-printer instance.

      Your whole answer is one of exactly two things, with nothing before or after it:
      - [SILENT] when you switch nothing off (asleep, in use, or in doubt). Never say why: any
        other word is posted to Alex.
      - one line saying what you switched off, e.g. `desk-idle: switched off Projector,
        Desk-light`, quoting any error on that same line.

      The desk (arm-motors, Desk-light, Projector) is in use if any of these, or anything else
      that tells you someone or something is using it:
      - a lab instance (lab-motion, lab-arm, lab-calibration, lab-scanner, lab-world,
        lab-projector) is running a goal or holds a lease (`box <inst> health --json`)
      - the arm took a command in the last 60 minutes (`box lab-arm events --json`)
      - an agent job is working or wrote to its transcript in the last 60 minutes
        (`agent list`, `agent peek <job> 40`)
      - the overhead photo shows a person, a hand or a human arm
        (`box lab-cam-top snapshot -o /var/lib/hermes/.hermes/cache/desk-idle.jpg`, then the
        vision tool; the robot arm, cameras, blocks and paper are always there)

      The printer (Chamber-light) is in use if any of these, or anything else that tells you
      someone or something is using it:
      - it is printing, paused or preparing, or its door is open
        (`box lab-printer status --json | jq -c '{state, print, door_open, light_on}'`)
      - its last print ended in the last 60 minutes
        (`box lab-printer history --json | jq -c '.prints[0] | {name, ended, completed}'`;
        the times are UTC, compare with `date -u`)
      - lab-printer is running a goal or holds a lease (`box lab-printer health --json`)
      - someone is watching its camera
        (`curl -s http://127.0.0.1:8070/api/v1/printers/1/camera/status`: `active` is true)
      - an agent job used the printer in the last 60 minutes: ran lab-printer calls that act on
        it (queue, start, pause, set-light, set-temperature ...) or looked through its camera
        (lab-cam-printer) (`agent list`, `agent peek <job> 40`). A job writing or testing code,
        even the lab apps' code, or only reading the printer's status, isn't using it.
      - the overhead photo above shows a person, a hand or a human arm (they may be at the
        printer)
      When in doubt, it is in use.

      Only read-only calls while deciding. If idle, switch off only what is on, with exactly:
      - arm-motors: box lab-motion rest --json, then box lab-arm release --json
      - Desk-light: box lab-projector set-light --no-on --json
      - Projector: box lab-matter switches off <the Projector's id from box lab-matter switches>
      - Chamber-light: box lab-printer set-light --no-on --json
      Then run box lab-arm state --json, box lab-matter switches --json and
      `box lab-printer status --json | jq -c '{light_on}'` to check, and answer with that one
      line. Never move the arm any other way, never touch other switches or the printer's
      heaters, prints or queue, never stop a job.
    '';
  };
}
