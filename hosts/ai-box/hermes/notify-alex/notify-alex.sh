# Post to Alex's Discord home channel. The layout of every automated post is defined here: the
# callers pass parts, and ../cron-jobs.sh shows the cron jobs' model an example from --print.
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: notify-alex --emoji EMOJI --from SENDER [--detail TEXT]... [--link URL]... [--print] [--] HEADLINE
  --print  write the post to stdout and send nothing
Text that starts with "-" goes as --detail=TEXT, or after -- for the headline.
EOF
  exit 2
}
wrong() {
  echo "notify-alex: $1" >&2
  usage
}

opts=$(getopt -n notify-alex -o '' -l emoji:,from:,detail:,link:,print -- "$@") || usage
eval set -- "$opts"
emoji="" from="" details="" links="" print=""
while [ "$1" != -- ]; do
  case $1 in
    --emoji) emoji=$2 ;;
    --from) from=$2 ;;
    --detail) details+=$'\n'"- $2" ;;
    --link) links+=$'\n'"<$2>" ;; # the brackets stop Discord's preview
    --print) print=1 && shift && continue ;;
  esac
  shift 2
done
shift
[ -n "$emoji" ] || wrong "--emoji is required"
[ -n "$from" ] || wrong "--from is required"
[ $# = 1 ] && [ -n "$1" ] || wrong "one HEADLINE is required, in quotes"

post="-# $emoji $from

**$1**$details$links"

if [ -n "$print" ]; then
  printf '%s\n' "$post"
  exit
fi

# `hermes send` needs the Discord bot token, which only the gateway's environment has.
set -a
eval "$(grep -E '^DISCORD_(BOT_TOKEN|HOME_CHANNEL)=' /run/hermes-secrets/env)"
set +a
# By its system path: the web apps' PATH doesn't have it.
printf '%s\n' "$post" | /run/current-system/sw/bin/hermes send --quiet --to discord --file -
