#!/bin/bash
# Builds Tidemark for release: Release build (arm64), signed with our self-signed certificate as
# the very last step, verified, packed in a DMG with an Applications shortcut, plus a SHA-256.
#
#   VERSION=0.1.0 BUILD=42 P12=/path/signing.p12 P12_PASSWORD_FILE=/path/pw OUT=dist \
#     SPARKLE_PUBLIC_KEY=<base64> [SPARKLE_FEED_URL=<url>] [EXPECT_SHA1=<certificate SHA-1>] \
#     scripts/release.sh
#
# The certificate goes into a temporary keychain that is deleted on exit. On a Mac, codesign is
# pointed at it directly, so the login keychain and the keychain search list are never touched;
# on CI (a throwaway machine) codesign only finds it on the search list. Needs xcodegen and Homebrew's OpenSSL 3.
set -euo pipefail

: "${VERSION:?}" "${BUILD:?}" "${P12:?}" "${P12_PASSWORD_FILE:?}" "${OUT:?}" "${SPARKLE_PUBLIC_KEY:?}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OPENSSL="${OPENSSL:-/opt/homebrew/opt/openssl@3/bin/openssl}"
APP_ID=io.github.arnavparmaj.tidemark
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d)"

# --- The signing identity, in a throwaway keychain ---
KC="$WORK/release.keychain-db"
KC_PW="$("$OPENSSL" rand -hex 24)"
SAVED_LIST="$(security list-keychains -d user | tr -d '"' | xargs)"
cleanup() {
  if [ "${CI:-}" = true ]; then
    # shellcheck disable=SC2086 # one path per word, as listed
    security list-keychains -d user -s $SAVED_LIST
  fi
  security delete-keychain "$KC" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

SHA1="$("$OPENSSL" pkcs12 -in "$P12" -passin "file:$P12_PASSWORD_FILE" -nokeys -legacy 2>/dev/null \
  | "$OPENSSL" x509 -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')"
[ -n "$SHA1" ] || { echo "error: could not read the certificate in $P12"; exit 1; }
if [ -n "${EXPECT_SHA1:-}" ] && [ "$SHA1" != "$(echo "$EXPECT_SHA1" | tr a-f A-F)" ]; then
  echo "error: the signing certificate is $SHA1, expected $EXPECT_SHA1."
  echo "A different certificate would make every user grant Full Disk Access again."
  exit 1
fi

security create-keychain -p "$KC_PW" "$KC"
security set-keychain-settings -lut 3600 "$KC"
security unlock-keychain -p "$KC_PW" "$KC"
security import "$P12" -k "$KC" -f pkcs12 -P "$(cat "$P12_PASSWORD_FILE")" -T /usr/bin/codesign >/dev/null
# Without this, codesign waits on a password prompt nobody sees.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PW" "$KC" >/dev/null
if [ "${CI:-}" = true ]; then
  # shellcheck disable=SC2086
  security list-keychains -d user -s "$KC" $SAVED_LIST
fi
security find-identity -p codesigning "$KC" | grep -q "$SHA1" \
  || { security find-identity -p codesigning "$KC"; echo "error: $SHA1 is not usable for signing"; exit 1; }

# --- Build (unsigned), then sign ---
CONFIGURATION=Release "$ROOT/scripts/build-xcframework.sh"
(cd "$ROOT/apps/macos" && xcodegen generate --quiet)
xcodebuild -project "$ROOT/apps/macos/Tidemark.xcodeproj" -scheme Tidemark -configuration Release \
  -derivedDataPath "$WORK/dd" CODE_SIGNING_ALLOWED=NO \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" SPARKLE_PUBLIC_KEY="$SPARKLE_PUBLIC_KEY" \
  ${SPARKLE_FEED_URL:+SPARKLE_FEED_URL="$SPARKLE_FEED_URL"} build -quiet
APP="$WORK/dd/Build/Products/Release/Tidemark.app"

# Sign last: any change to the bundle after this breaks the signature ("is damaged").
# Hardened runtime, like the Debug builds everything was tested with. The one entitlement lets the
# app load Sparkle.framework, which library validation refuses without an Apple Team ID.
# No timestamp: Apple's server only stamps Apple-issued certificates.
sign() { codesign --force --options runtime --timestamp=none --keychain "$KC" -s "$SHA1" "$@"; }
# Sparkle's helpers first, inside out (Sparkle's documented order), then the app.
SP="$APP/Contents/Frameworks/Sparkle.framework"
sign "$SP/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SP/Versions/B/XPCServices/Downloader.xpc"
sign "$SP/Versions/B/Autoupdate"
sign "$SP/Versions/B/Updater.app"
sign "$SP"
sign --entitlements "$ROOT/apps/macos/Config/Release.entitlements" "$APP"
codesign --verify --deep --strict --verbose=1 "$APP"
# The designated requirement is what keeps Full Disk Access across updates.
REQ="$(codesign -d -r- "$APP" 2>&1)"
echo "$REQ" | grep -q "identifier \"$APP_ID\" and certificate leaf = H\"$(echo "$SHA1" | tr A-F a-f)\"" \
  || { echo "error: unexpected designated requirement: $REQ"; exit 1; }
[ "$(defaults read "$APP/Contents/Info" CFBundleShortVersionString)" = "$VERSION" ]
[ "$(defaults read "$APP/Contents/Info" CFBundleVersion)" = "$BUILD" ]
[ "$(defaults read "$APP/Contents/Info" SUPublicEDKey)" = "$SPARKLE_PUBLIC_KEY" ]

# --- DMG with an Applications shortcut (users could not tell where to drag without it) ---
STAGE="$WORK/dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Tidemark.app"
ln -s /Applications "$STAGE/Applications"
DMG="$OUT/Tidemark-$VERSION.dmg"
rm -f "$DMG"
for try in 1 2 3; do
  # hdiutil sometimes fails with "Resource busy" on CI machines.
  hdiutil create -volname "Tidemark $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" -quiet && break
  [ "$try" = 3 ] && exit 1
  sleep 5
done

# The app inside the DMG must still be intact.
MNT="$WORK/mnt"
mkdir -p "$MNT"
hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$MNT" -quiet
codesign --verify --deep --strict "$MNT/Tidemark.app"
[ -L "$MNT/Applications" ]
hdiutil detach "$MNT" -quiet

(cd "$OUT" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "release ready: $DMG (signed by $SHA1, version $VERSION build $BUILD)"
