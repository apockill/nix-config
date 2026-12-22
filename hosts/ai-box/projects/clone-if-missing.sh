# Clone a project's repo to its folder unless a clone is already there; an existing clone is never
# touched (no pulls, no resets). A failed clone (e.g. no network yet) is reported, not fatal: the
# next activation tries again.
# Usage: clone-if-missing <url> <dir>
url=$1
dir=$2

if [ -e "$dir/.git" ]; then
  exit 0
fi
mkdir -p "$(dirname "$dir")"
if ! git clone "$url" "$dir"; then
  echo "clone-if-missing: cloning $url into $dir failed; the next activation tries again" >&2
fi
