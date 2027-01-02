# Declare one Hermes cron job ($JOB: its JSON from ./cron-jobs.nix): create it, or update it in
# place, leaving a paused job paused.
set -euo pipefail

jobs=$HERMES_HOME/cron/jobs.json
field() { jq -r ".$1" "$JOB"; }
name=$(field name)

args=(--monitor-script "$(field script)" --deliver "$(field deliver)"
  --model "$(field model)" --provider "$(field provider)")
# Hermes delivers the model's answer as it is, so the prompt ends with the layout it must have.
example=$(notify-alex --print --emoji "$(field emoji)" --from "$name" \
  --detail DETAIL --link https://LINK "ONE-LINE HEADLINE")
prompt="$(field prompt)

Lay out a message for Alex exactly like this, with only the details (a short bullet each) and
links (a line each) it needs:

$example

No other headings, no sign-off. [SILENT] is still the whole answer, with no header."
id=""
if [ -e "$jobs" ]; then
  id=$(jq -r --arg name "$name" '.jobs[] | select(.name == $name) | .id' "$jobs")
fi
if [ -n "$id" ]; then
  hermes cron edit "$id" --schedule "$(field schedule)" --prompt "$prompt" "${args[@]}"
else
  hermes cron create --name "$name" "${args[@]}" "$(field schedule)" "$prompt"
fi
