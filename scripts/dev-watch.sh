#!/bin/sh
# Rebuild and relaunch Rexside whenever Sources/ or Package.swift change, so the UI can be watched while
# it is being changed. A failed build keeps the running app; the build log is in .scratch/logs/dev-watch.log.
#
#   scripts/dev-watch.sh            # default Rex server (read-only), data in .scratch/data-live
#   REXSIDE_REX_SERVER=unix://... scripts/dev-watch.sh
#   REXSIDE_GH="$(command -v gh)" scripts/dev-watch.sh   # also show real PRs (calls GitHub)
#
# Repos come from the directories open in Rex; git is only read. Without REXSIDE_GH no gh runs, so there
# are no PR badges and nothing goes to GitHub.
#
# Polls once a second (no file-watching tool needed). Ctrl-C stops watching and leaves the app running.
set -u
cd "$(dirname "$0")/.."
ROOT="$PWD"
DATA="${REXSIDE_DATA_DIR:-$ROOT/.scratch/data-live}"
LOG="$ROOT/.scratch/logs/dev-watch.log"
STAMP="$ROOT/.scratch/dev-watch.stamp"
mkdir -p "$DATA" "$(dirname "$LOG")"

launch() {
  pkill -x rexside 2>/dev/null
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x rexside >/dev/null || break; sleep 0.2; done
  set -- --env "REXSIDE_DATA_DIR=$DATA" --env REXSIDE_DEBUG=1 --env REXSIDE_INSTANCE=live
  [ -n "${REXSIDE_REX_SERVER:-}" ] && set -- "$@" --env "REXSIDE_REX_SERVER=$REXSIDE_REX_SERVER"
  set -- "$@" --env "REXSIDE_GH=${REXSIDE_GH:-$ROOT/.scratch/no-gh}"
  open -n "$ROOT/build/Rexside.app" "$@"
}

build_and_launch() {
  echo "$(date +%T) building…"
  if scripts/build-app.sh >"$LOG" 2>&1; then
    launch
    echo "$(date +%T) relaunched"
  else
    echo "$(date +%T) build failed, app left as it was:"
    grep -E "error:" "$LOG" | head -5
  fi
}

touch "$STAMP"
build_and_launch
while :; do
  sleep 1
  changed=$(find Sources Package.swift packaging -newer "$STAMP" -type f 2>/dev/null | head -1)
  [ -z "$changed" ] && continue
  sleep 0.5 # let a burst of edits land
  touch "$STAMP"
  build_and_launch
done
