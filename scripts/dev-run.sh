#!/bin/sh
# Run the built app against an isolated Rex server and a .scratch data directory.
#
#   scripts/dev-run.sh <name>            # foreground; Ctrl-C to quit
#   HEADLESS=0 scripts/dev-run.sh <name> # make the windows visible on screen
#
# Extra environment variables (REXSIDE_GH=..., etc.) pass through. REXSIDE_APP picks another bundle
# (see build-app.sh).
set -eu
cd "$(dirname "$0")/.."
NAME="${1:?name of the isolated server, see scripts/rex-server.sh}"
APP="${REXSIDE_APP:-$PWD/build/Rexside.app}/Contents/MacOS/rexside"
[ -x "$APP" ] || { echo "build first: scripts/build-app.sh" >&2; exit 1; }
mkdir -p "$PWD/.scratch/data-$NAME"
export REXSIDE_REX_SERVER="unix://$PWD/.scratch/rex-$NAME.sock"
export REXSIDE_DATA_DIR="$PWD/.scratch/data-$NAME"
export REXSIDE_INSTANCE="${REXSIDE_INSTANCE:-$NAME}"
export REXSIDE_PANEL="${REXSIDE_PANEL:-floating}"
export REXSIDE_ALWAYS_SHOW="${REXSIDE_ALWAYS_SHOW:-1}"
export REXSIDE_DEBUG=1
export REXSIDE_HEADLESS="${HEADLESS:-1}"
exec "$APP"
