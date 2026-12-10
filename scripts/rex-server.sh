#!/bin/sh
# Start, stop or inspect an isolated Rex server for development and tests.
#
#   scripts/rex-server.sh <name> start    # socket at .scratch/rex-<name>.sock, state in .scratch/rex-<name>/
#   scripts/rex-server.sh <name> stop
#   scripts/rex-server.sh <name> status
#   scripts/rex-server.sh <name> addr     # prints unix://... for REXSIDE_REX_SERVER and rex -S
#   scripts/rex-server.sh <name> rex ARGS # runs rex -S <addr> --autostart=false ARGS
#
# Never touches the user's own server (~/Library/Application Support/rex/server.sock).
set -eu
cd "$(dirname "$0")/.."
REX="${REXSIDE_REX_CLI:-/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex}"
NAME="${1:?name}"
CMD="${2:?start|stop|status|addr|rex}"
DIR="$PWD/.scratch/rex-$NAME"
SOCK="$PWD/.scratch/rex-$NAME.sock"
ADDR="unix://$SOCK"
if [ "$(printf %s "$SOCK" | wc -c)" -gt 100 ]; then
  echo "socket path too long for macOS (>100 bytes): $SOCK" >&2
  exit 1
fi

case "$CMD" in
  start)
    mkdir -p "$DIR"
    [ -f "$DIR/init.lua" ] || : > "$DIR/init.lua"
    if "$REX" -S "$ADDR" --autostart=false server status >/dev/null 2>&1; then
      echo "already running: $ADDR"; exit 0
    fi
    nohup "$REX" server run --listen "$ADDR" --state-dir "$DIR/state" --restore=false --config "$DIR/init.lua" \
      >"$DIR/server.log" 2>&1 &
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
      if "$REX" -S "$ADDR" --autostart=false server status >/dev/null 2>&1; then echo "$ADDR"; exit 0; fi
      sleep 0.2
    done
    echo "server did not start; see $DIR/server.log" >&2; exit 1
    ;;
  stop)
    "$REX" -S "$ADDR" --autostart=false server stop >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      pgrep -f -- "--listen $ADDR" >/dev/null 2>&1 || exit 0
      sleep 0.2
    done
    echo "server still running for $ADDR" >&2; exit 1
    ;;
  status)
    "$REX" -S "$ADDR" --autostart=false server status
    ;;
  addr)
    echo "$ADDR"
    ;;
  rex)
    shift 2
    exec "$REX" -S "$ADDR" --autostart=false "$@"
    ;;
  *)
    echo "unknown command $CMD" >&2; exit 2
    ;;
esac
