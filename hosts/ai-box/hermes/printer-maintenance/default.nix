# printer-maintenance: reminds Alex on Discord of the 3D printer's maintenance that is due: when a
# task becomes due, and every Monday while one still is. Bambuddy tracks the tasks (declared in
# ai-box-apps, apps/bambuddy/maintenance.yaml); due_tasks.py is the gate, and the model only words
# the message.
{
  aiBox.hermesCron.printer-maintenance = {
    emoji = "🧽";
    schedule = "0 9 * * *";
    monitorScript = ./due_tasks.py;
    prompt = ''
      The monitor block above lists the maintenance that is due on Alex's 3D printer, each task
      with its guide, under the current week; `OK` means nothing is due.

      Answer exactly [SILENT] if the output is OK, or if the diff only takes tasks off the list
      and the week is the same.
      Otherwise write one short message: every task on the list now, each with its link. Its last
      line is "Tell me when you've done one and I'll record it."
    '';
  };
}
