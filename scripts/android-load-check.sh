#!/usr/bin/env bash
# Compiles tests/android/load_check.c with the NDK, pushes it with the Android library to the
# connected device and runs it: the .so must load from a plain process and answer through the
# UniFFI C ABI. Needs out/android from scripts/build-android-lib.sh and adb (ANDROID_SERIAL if
# more than one device).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-/opt/homebrew/share/android-ndk}"
CLANG="$(ls "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin/aarch64-linux-android28-clang | head -1)"
SO="$ROOT/out/android/jniLibs/arm64-v8a/libsnip36_prover.so"
[ -f "$SO" ] || { echo "missing $SO: run scripts/build-android-lib.sh" >&2; exit 1; }
DEV=/data/local/tmp/snip36-lib

"$CLANG" -O2 -Wall -o "$ROOT/out/android/load_check" "$ROOT/tests/android/load_check.c" -ldl
adb shell "mkdir -p $DEV"
adb push "$SO" "$ROOT/out/android/load_check" "$DEV/" >/dev/null
adb shell "chmod 755 $DEV/load_check && cd $DEV && ./load_check $DEV/libsnip36_prover.so"
