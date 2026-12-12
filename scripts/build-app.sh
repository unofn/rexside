#!/bin/sh
# Build rexside and package it as build/Rexside.app, signed with the stable self-signed identity
# "rexside dev" so the Accessibility grant survives rebuilds.
#
#   scripts/build-app.sh            # debug build
#   scripts/build-app.sh release    # release build
#   REXSIDE_APP=/abs/X.app scripts/build-app.sh   # somewhere else (keeps a running build/Rexside.app intact)
#     Running that copy registers the same bundle id a second time with LaunchServices; afterwards
#     `lsregister -u` it and delete it (two registrations once left PR notifications without an icon).
#
# The signing keychain lives in the MAIN checkout's .scratch/signing (gitignored), so worktrees find it
# through `git rev-parse --git-common-dir` instead of their own .scratch.
set -eu
cd "$(dirname "$0")/.."
ROOT="$PWD"
CONFIG="${1:-debug}"

MAIN="$(cd "$(git rev-parse --git-common-dir)/.." && pwd)"
KEYCHAIN="$MAIN/.scratch/signing/dev.keychain-db"
IDENTITY="rexside dev"

swift build -c "$CONFIG" --product rexside
BIN="$(swift build -c "$CONFIG" --show-bin-path)/rexside"

APP="${REXSIDE_APP:-$ROOT/build/Rexside.app}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/rexside"
cp "$ROOT/packaging/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
VERSION="${REXSIDE_VERSION:-0.1.0}"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.usefn.rexside</string>
<key>CFBundleName</key><string>Rexside</string>
<key>CFBundleDisplayName</key><string>Rexside</string>
<key>CFBundleExecutable</key><string>rexside</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>27.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
EOF

if [ -n "${REXSIDE_SIGNING_IDENTITY:-}" ]; then
  codesign --force --options runtime --timestamp -s "$REXSIDE_SIGNING_IDENTITY" "$APP"
elif [ -f "$KEYCHAIN" ]; then
  security unlock-keychain -p rexside "$KEYCHAIN"
  codesign --force --keychain "$KEYCHAIN" -s "$IDENTITY" "$APP"
  codesign -d -r- "$APP" 2>&1 | grep designated || true
else
  echo "warning: $KEYCHAIN not found; signing ad-hoc (Accessibility grants won't survive rebuilds)" >&2
  codesign --force -s - "$APP"
fi
echo "built $APP"
