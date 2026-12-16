#!/bin/bash
# Downloads Sparkle's official release tools (pinned version, checked against its SHA-256) once,
# into a cache folder, and prints the folder holding generate_keys and sign_update.
set -euo pipefail

VERSION=2.11.0
SHA256=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
DIR="${SPARKLE_CACHE:-$HOME/Library/Caches/tidemark-release}/sparkle-$VERSION"

if [ ! -x "$DIR/bin/sign_update" ]; then
  mkdir -p "$DIR"
  TAR="$DIR/Sparkle-$VERSION.tar.xz"
  curl -fsSL -o "$TAR" "https://github.com/sparkle-project/Sparkle/releases/download/$VERSION/Sparkle-$VERSION.tar.xz"
  echo "$SHA256  $TAR" | shasum -a 256 -c - >&2
  tar -xJf "$TAR" -C "$DIR"
  rm "$TAR"
fi
echo "$DIR/bin"
