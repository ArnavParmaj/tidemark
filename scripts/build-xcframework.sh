#!/bin/bash
# Builds the Rust engine as an XCFramework plus its Swift bindings for the macOS app.
# Output (not committed): apps/macos/Generated/{TidemarkFFI.xcframework,TidemarkFFI.swift}
# Run it directly, or let Xcode run it as a build phase (Xcode's PATH does not include cargo).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/apps/macos/Generated"
TARGET=aarch64-apple-darwin
CONFIG="${CONFIGURATION:-Debug}"

# Find cargo without relying on the shell profile.
for d in "$HOME/.cargo/bin" /opt/homebrew/opt/rustup/bin /opt/homebrew/bin; do
  if [ -x "$d/cargo" ]; then export PATH="$d:$PATH"; break; fi
done
command -v cargo >/dev/null || { echo "error: cargo not found (install rustup)"; exit 1; }

# Keep Xcode's SDK settings away from cargo build scripts; match the app's deployment target.
unset SDKROOT
export MACOSX_DEPLOYMENT_TARGET=14.0

cd "$ROOT/core" # so rust-toolchain.toml applies
if [ "$CONFIG" = "Release" ]; then PROFILE=release; FLAG=--release; else PROFILE=debug; FLAG=; fi
cargo build -p tidemark-ffi --lib --target "$TARGET" $FLAG
LIB="$ROOT/core/target/$TARGET/$PROFILE/libtidemark_ffi.a"

WORK="$OUT/.work"
mkdir -p "$WORK/headers"
cargo run -q -p tidemark-ffi --bin uniffi-bindgen -- generate --library "$LIB" --language swift --out-dir "$WORK"
cp "$WORK"/tidemark_ffiFFI.h "$WORK/headers/"
cp "$WORK"/tidemark_ffiFFI.modulemap "$WORK/headers/module.modulemap"

# xcodebuild refuses to overwrite, so build next to the old one and swap.
NEXT="$OUT/TidemarkFFI.next.xcframework"
if [ -e "$NEXT" ]; then rm -R "$NEXT"; fi
xcodebuild -create-xcframework -library "$LIB" -headers "$WORK/headers" -output "$NEXT" >/dev/null
if [ -e "$OUT/TidemarkFFI.xcframework" ]; then rm -R "$OUT/TidemarkFFI.xcframework"; fi
mv "$NEXT" "$OUT/TidemarkFFI.xcframework"

# Only replace the Swift file when it changed, so Xcode doesn't recompile it on every build.
if ! cmp -s "$WORK/tidemark_ffi.swift" "$OUT/TidemarkFFI.swift"; then
  cp "$WORK/tidemark_ffi.swift" "$OUT/TidemarkFFI.swift"
fi
echo "engine ready: $OUT"
