#!/bin/bash
# Creates Tidemark's two release keys, once, on the maintainer's Mac:
#   1. A self-signed code-signing certificate (20 years). Its hash is the app's identity: macOS ties
#      Full Disk Access to it, so the same certificate must sign every release.
#   2. A Sparkle EdDSA key that signs updates. Sparkle's generate_keys also keeps it in the login
#      keychain (account below).
#
#   scripts/make-release-keys.sh <folder outside the repo, ideally on an encrypted backup>
#
# Nothing is uploaded. The last lines print the commands that store the keys as GitHub secrets.
# CI calls this with a throwaway folder and account for its dry run.
set -euo pipefail

OUT="${1:?usage: make-release-keys.sh <empty folder outside the repo>}"
ACCOUNT="${SPARKLE_ACCOUNT:-io.github.arnavparmaj.tidemark}"
OPENSSL="${OPENSSL:-/opt/homebrew/opt/openssl@3/bin/openssl}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ -x "$OPENSSL" ] || { echo "error: needs OpenSSL 3 (brew install openssl@3)"; exit 1; }
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
case "$OUT/" in "$ROOT"/*) echo "error: keep the keys outside the repository"; exit 1 ;; esac
[ -e "$OUT/signing.p12" ] && { echo "error: $OUT already has keys; never replace them"; exit 1; }
umask 077

# --- 1. Code-signing certificate ---
"$OPENSSL" req -x509 -newkey rsa:3072 -sha256 -days 7300 -nodes \
  -subj "/CN=Tidemark Release Signing" \
  -addext "basicConstraints=critical,CA:false" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" \
  -keyout "$OUT/signing-key.pem" -out "$OUT/signing-cert.pem" 2>/dev/null
"$OPENSSL" rand -hex 24 > "$OUT/signing.p12.password"
# -legacy: macOS's `security import` can't read OpenSSL 3's default .p12 encryption.
"$OPENSSL" pkcs12 -export -legacy -name "Tidemark Release Signing" \
  -inkey "$OUT/signing-key.pem" -in "$OUT/signing-cert.pem" \
  -passout "file:$OUT/signing.p12.password" -out "$OUT/signing.p12"
rm "$OUT/signing-key.pem" # the .p12 holds it
SHA1="$("$OPENSSL" x509 -in "$OUT/signing-cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')"

# --- 2. Sparkle key (Sparkle's own tool, from the pinned release) ---
BIN="${SPARKLE_BIN:-}"
if [ -z "$BIN" ]; then
  BIN="$("$ROOT/scripts/sparkle-tools.sh")"
fi
"$BIN/generate_keys" --account "$ACCOUNT" >/dev/null
"$BIN/generate_keys" --account "$ACCOUNT" -x "$OUT/sparkle-private-key"
PUB="$("$BIN/generate_keys" --account "$ACCOUNT" -p)"
echo "$PUB" > "$OUT/sparkle-public-key"

cat <<EOF

Keys written to $OUT:
  signing.p12, signing.p12.password  code-signing certificate (secret)
  signing-cert.pem                   its public half
  sparkle-private-key                Sparkle update key (secret; also in your login keychain)
  sparkle-public-key                 goes into the app as SUPublicEDKey

Certificate SHA-1: $SHA1
Sparkle public key: $PUB

Back up this folder now (an encrypted disk or a password manager). If the certificate is lost,
every user has to grant Full Disk Access again; if the Sparkle key is lost, installed copies can
no longer update themselves.

Then store them in GitHub (run these yourself):
  base64 -i "$OUT/signing.p12" | gh secret set RELEASE_P12
  gh secret set RELEASE_P12_PASSWORD < "$OUT/signing.p12.password"
  gh secret set SPARKLE_PRIVATE_KEY < "$OUT/sparkle-private-key"
  gh variable set RELEASE_CERT_SHA1 --body "$SHA1"
  gh variable set SPARKLE_PUBLIC_KEY --body "$PUB"
EOF
