#!/bin/sh
# Create the self-signed identity "rexside dev" that build-app.sh signs with, so the Accessibility grant
# survives rebuilds. It lives in its own keychain, kept out of the keychain search list.
set -eu
cd "$(dirname "$0")/.."
MAIN="$(cd "$(git rev-parse --git-common-dir)/.." && pwd)"
DIR="$MAIN/.scratch/signing"
K="$DIR/dev.keychain-db"
[ -e "$K" ] && { echo "already there: $K" >&2; exit 1; }
mkdir -p "$DIR"

eval "set -- $(security list-keychains -d user | tr '\n' ' ')"
security create-keychain -p rexside "$K"
security list-keychains -d user -s "$@"
security set-keychain-settings "$K"
security unlock-keychain -p rexside "$K"

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
cat > "$T/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = rexside dev
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$T/cert.cnf" \
  -keyout "$T/key.pem" -out "$T/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$T/key.pem" -in "$T/cert.pem" -name "rexside dev" \
  -out "$T/id.p12" -passout pass:rexside
security import "$T/id.p12" -k "$K" -P rexside -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k rexside "$K" >/dev/null
security find-identity -p codesigning "$K"
