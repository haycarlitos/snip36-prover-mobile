#!/usr/bin/env bash
# Builds the executor library for Android and generates its Kotlin bindings.
#
#   out/android-executor/jniLibs/<abi>/libsnip36_executor.so
#   out/android-executor/kotlin/org/snip36/executor/snip36_executor.kt
#
# Usage: scripts/build-android-executor.sh            default ABIs: arm64-v8a
#        SNIP36_ANDROID_ABIS="arm64-v8a x86_64" scripts/build-android-executor.sh
# Needs: what scripts/build-android-lib.sh needs, and build/sequencer prepared by
# scripts/prepare-executor.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/out/android-executor"
TOOLCHAIN="$(python3 -c "import json; print(json.load(open('$ROOT/pins.json'))['proving']['toolchain'])")"
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-${ANDROID_NDK_LATEST_HOME:-/opt/homebrew/share/android-ndk}}"
[ -d "$ANDROID_NDK_HOME" ] || { echo "no NDK at $ANDROID_NDK_HOME: set ANDROID_NDK_HOME" >&2; exit 1; }
command -v cargo-ndk >/dev/null || { echo "cargo-ndk is required: cargo install cargo-ndk --version 4.1.2 --locked" >&2; exit 1; }
read -r -a ABIS <<<"${SNIP36_ANDROID_ABIS:-arm64-v8a}"

ndk_args=()
for abi in "${ABIS[@]}"; do
  case "$abi" in
    arm64-v8a) t=aarch64-linux-android ;;
    x86_64) t=x86_64-linux-android ;;
    *) echo "unsupported ABI $abi" >&2; exit 1 ;;
  esac
  rustup target list --installed --toolchain "$TOOLCHAIN" | grep -qx "$t" || rustup target add "$t" --toolchain "$TOOLCHAIN"
  ndk_args+=(-t "$abi")
done

rm -rf "$OUT"
CARGO_TARGET_DIR="$ROOT/target-android-executor" "$ROOT/scripts/executor-cargo.sh" ndk "${ndk_args[@]}" --platform 28 \
  -o "$OUT/jniLibs" build --locked --profile phone --lib
"$ROOT/scripts/executor-bindings.sh" kotlin "$OUT/kotlin"

READELF="$(ls "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin/llvm-readelf | head -1)"
NM="$(ls "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin/llvm-nm | head -1)"
for abi in "${ABIS[@]}"; do
  so="$OUT/jniLibs/$abi/libsnip36_executor.so"
  echo "$abi: $(du -h "$so" | cut -f1) $(file -b "$so" | cut -d, -f1-2)"
  # Google Play requires 16 KB page support for API 35+: every LOAD segment 16 KB aligned.
  "$READELF" -l "$so" | awk '/LOAD/ {print $NF}' | sort -u | sed 's/^/  LOAD align /'
  echo "  uniffi symbols: $("$NM" -D --defined-only "$so" | grep -c ' uniffi_snip36_executor_')"
done
echo "Kotlin bindings: $(find "$OUT/kotlin" -name '*.kt' | sed "s|$ROOT/||")"
