# Declare one Hermes cron job ($JOB: its JSON from ./cron-jobs.nix): create it, or update it in
# place and resume it if paused. Fails unless the job ends up scheduled.
set -euo pipefail

jobs=$HERMES_HOME/cron/jobs.json
field() { jq -r ".$1" "$JOB"; }
name=$(field name)
lookup() { jq -r --arg name "$name" ".jobs[] | select(.name == \$name) | $1" "$jobs"; }

args=(--monitor-script "$(field script)" --deliver "$(field deliver)"
  --model "$(field model)" --provider "$(field provider)")
id=""
if [ -e "$jobs" ]; then
  id=$(lookup .id)
fi
if [ -n "$id" ]; then
  hermes cron edit "$id" --schedule "$(field schedule)" --prompt "$(field prompt)" "${args[@]}"
  if [ "$(lookup .state)" != scheduled ]; then
    hermes cron resume "$id"
  fi
else
  hermes cron create --name "$name" "${args[@]}" "$(field schedule)" "$(field prompt)"
fi

got=$(lookup '"\(.enabled) \(.state)"')
if [ "$got" != "true scheduled" ]; then
  echo "cron job $name is not scheduled (enabled, state: ${got:-missing})" >&2
  exit 1
fi
