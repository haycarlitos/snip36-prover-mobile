#!/usr/bin/env bash
# Cross-builds the spike for Android arm64 (and, with --host, for this Mac) from build/proving.
#
#   scripts/build-android.sh [--host] [BUILD_DIR]
#
# Needs: cargo-ndk 4.x, ANDROID_NDK_HOME (brew: /opt/homebrew/share/android-ndk), the
# aarch64-linux-android target on the pinned nightly.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST=0
if [ "${1:-}" = "--host" ]; then HOST=1; shift; fi
BUILD="${1:-$ROOT/build}"
SRC="$BUILD/proving"
TOOLCHAIN="$(python3 -c "import json; print(json.load(open('$ROOT/pins.json'))['proving']['toolchain'])")"
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-/opt/homebrew/share/android-ndk}"

if [ "$HOST" = 1 ]; then
  (cd "$SRC" && CARGO_TARGET_DIR="$SRC/target-host" cargo +"$TOOLCHAIN" build --locked --profile phone \
     -p privacy-prove --example spike_phone)
  echo "host binary: $SRC/target-host/phone/examples/spike_phone"
  exit 0
fi

command -v cargo-ndk >/dev/null || { echo "cargo-ndk is required: cargo install cargo-ndk --version 4.1.2 --locked" >&2; exit 1; }
rustup target list --installed --toolchain "$TOOLCHAIN" | grep -qx aarch64-linux-android || \
  rustup target add aarch64-linux-android --toolchain "$TOOLCHAIN"
(cd "$SRC" && CARGO_TARGET_DIR="$SRC/target-android" cargo +"$TOOLCHAIN" ndk -t arm64-v8a --platform 28 \
   build --locked --profile phone -p privacy-prove --example spike_phone)
BIN="$SRC/target-android/aarch64-linux-android/phone/examples/spike_phone"
file "$BIN" | sed 's/^/binary: /'
# Page-size check for Android 15+ devices (16 KB): every LOAD segment must be 16 KB aligned.
READELF="$(ls "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin/llvm-readelf | head -1)"
"$READELF" -l "$BIN" | awk '/LOAD/ {print "LOAD align", $NF}' | sort -u
