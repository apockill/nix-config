# Delete the empty session rows Hermes's cron fires leave behind once they are a day old: the
# ended ones, and the open ones nothing ends while the gateway runs. Through the running gateway.
set -euo pipefail

hermes sessions prune --source cron --max-messages 0 --max-tokens 0 --max-tool-calls 0 \
  --older-than 1d --yes

# --never-active ignores --source, so check its candidates first. A 23h dry run lists every row the
# 1-day prune below can match within the hour; unless all of them are cron rows, stop.
listing=$(hermes sessions prune --never-active --older-than 23h --dry-run)
total=$(awk '/^No never-active/ { print 0 } /^[0-9]+ never-active keyed/ { print $1 }' <<<"$listing")
cron=$(awk '/^  / && $4 == "cron"' <<<"$listing" | wc -l)
if [ -z "$total" ] || [ "$total" -ne "$cron" ]; then
  echo "never-active candidates are not all cron rows (total ${total:-unknown}, cron $cron):" >&2
  awk '/^  / && $4 != "cron"' <<<"$listing" >&2
  exit 1
fi
echo "never-active candidates (23h): $total, all cron"

hermes sessions prune --never-active --older-than 1d --yes
