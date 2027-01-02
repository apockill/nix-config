# The X2D's maintenance tasks in Bambuddy, which tracks when each is due. This list is the source
# for the tasks it names (sync_tasks.py makes Bambuddy match it); others are left alone.
# ../../hermes/printer-maintenance reminds Alex of what is due.
#
# The intervals are Bambu's, from its wiki (X and Y rods: its 1-5 print hours a day; AMS) and the
# X2D's manual (the rest; its week and month are 25 and 100 print hours at about 3 a day).
{ config, pkgs, ... }:
let
  task = interval_type: enabled: interval_hours: guide: description: {
    about = {
      inherit description;
      wiki_url = "https://wiki.bambulab.com/en/${guide}";
    };
    # Bambuddy's field is called hours for days too.
    due = { inherit interval_hours interval_type enabled; };
  };
  hours = task "hours" true; # of printing
  days = task "days" true;
  off = task "hours" false;

  printer = "x2d/maintenance/periodic-maintenance";
  axes = "p2s/maintenance/lubricate-x-y-z-axis"; # covers the X2D
  ams = "ams-2-pro/maintenance/basic-maintenance";
  plate = "filament-acc/acc/pei-plate-clean-guide";

  tasks = {
    # Bambuddy's own. Never rename one: it loses its tracking.
    "Clean Build Plate" = hours 25 plate "Wash with warm water and dish soap";
    "Clean Nozzle/Hotend" = hours 100 printer "Wipe the nozzles hot, and do a cold pull";
    "Lubricate Steel Rods" = days 60 axes "X and Y rods: wipe with alcohol, then oil";
    "Check PTFE Tube" = days 60 ams "Look for wear, in the AMS units too";
    "Clean Steel Rods" = off 100 axes "Part of Lubricate Steel Rods";
    "Check Belt Tension" = off 200 "x2d/maintenance/belt-tension" "The printer reports a loose belt";
    # Ours.
    "Grease Z Screws, Oil Z Rods" = days 90 axes "Wipe with alcohol first";
    "Clean Extruder Gears, Cameras, Chamber Floor" = days 30 printer "Then grease the gears";
    "AMS Desiccant, Funnels, Feeder Gears" = days 30 ams "Replace, clean, and grease";
    "Clean Air Filter Cover" = days 90 printer "Replace the filter when it's dirty";
    # Bambu's 8 rolls, at this printer's average of 27.6 g an hour.
    "Check Filament Cutter" = hours 290 printer "Replace a dull blade";
  };

  bambuddy = "http://127.0.0.1:${toString config.aiBox.printer.bambuddyPort}";
  # E501 clashes with black's formatting.
  sync-tasks = pkgs.writers.writePython3 "bambuddy-maintenance-tasks" { flakeIgnore = [ "E501" ]; } (
    builtins.readFile ./sync_tasks.py
  );
in
{
  systemd.services.bambuddy-maintenance-tasks = {
    description = "Declare the X2D's maintenance tasks in Bambuddy";
    wantedBy = [ "multi-user.target" ];
    wants = [ "bambuddy.service" ];
    after = [
      "bambuddy.service"
      "bambuddy-add-printer.service"
    ];
    startLimitIntervalSec = 0; # keep retrying while the printer isn't in Bambuddy yet
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      Restart = "on-failure";
      RestartSec = "5min";
      DynamicUser = true;
      # Bambuddy answers a few seconds after it starts.
      ExecStartPre = "${pkgs.curl}/bin/curl -sSf -o /dev/null --retry 60 --retry-delay 2 --retry-connrefused ${bambuddy}/health";
      ExecStart = "${sync-tasks} ${bambuddy}/api/v1 20P5AJ662701727 ${pkgs.writeText "x2d-maintenance-tasks.json" (builtins.toJSON tasks)}";
      IPAddressAllow = "localhost";
      IPAddressDeny = "any";
    };
  };
}
