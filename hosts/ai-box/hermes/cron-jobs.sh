# Declare one Hermes cron job ($JOB: its JSON from ./cron-jobs.nix): create it, or update it in
# place, leaving a paused job paused.
set -euo pipefail

jobs=$HERMES_HOME/cron/jobs.json
field() { jq -r ".$1" "$JOB"; }
name=$(field name)

args=(--monitor-script "$(field script)" --deliver "$(field deliver)"
  --model "$(field model)" --provider "$(field provider)")
id=""
if [ -e "$jobs" ]; then
  id=$(jq -r --arg name "$name" '.jobs[] | select(.name == $name) | .id' "$jobs")
fi
if [ -n "$id" ]; then
  hermes cron edit "$id" --schedule "$(field schedule)" --prompt "$(field prompt)" "${args[@]}"
else
  hermes cron create --name "$name" "${args[@]}" "$(field schedule)" "$(field prompt)"
fi
