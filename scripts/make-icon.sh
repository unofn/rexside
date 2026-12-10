#!/bin/sh
# Regenerate packaging/AppIcon.icns from scripts/make-icon.swift (only needed when the drawing changes;
# build-app.sh copies the committed .icns into the app).
set -eu
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
swift scripts/make-icon.swift "$TMP/icon.png"
SET="$TMP/AppIcon.iconset"
mkdir -p "$SET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d "$TMP/icon.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
mkdir -p packaging
iconutil -c icns "$SET" -o packaging/AppIcon.icns
echo "wrote packaging/AppIcon.icns"
