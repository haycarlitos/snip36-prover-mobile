#!/usr/bin/env bash
# Builds the UniFFI library for Android and generates its Kotlin bindings.
#
#   out/android/jniLibs/<abi>/libsnip36_prover.so          (profile "phone": thin LTO, not stripped)
#   out/android/kotlin/org/snip36/prover/snip36_prover.kt  (UniFFI names the file after the crate)
#
# Usage: scripts/build-android-lib.sh            default ABIs: arm64-v8a
#        SNIP36_ANDROID_ABIS="arm64-v8a x86_64" scripts/build-android-lib.sh   (x86_64 for the emulator)
# Needs: cargo-ndk 4.x, ANDROID_NDK_HOME (brew: /opt/homebrew/share/android-ndk), the pinned nightly
# with the Android targets, and build/proving prepared by scripts/prepare-sources.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/out/android"
TOOLCHAIN="$(python3 -c "import json; print(json.load(open('$ROOT/pins.json'))['proving']['toolchain'])")"
# Homebrew's cask locally; GitHub's Ubuntu runners export ANDROID_NDK_LATEST_HOME instead.
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-${ANDROID_NDK_LATEST_HOME:-/opt/homebrew/share/android-ndk}}"
[ -d "$ANDROID_NDK_HOME" ] || { echo "no NDK at $ANDROID_NDK_HOME: set ANDROID_NDK_HOME" >&2; exit 1; }
read -r -a ABIS <<<"${SNIP36_ANDROID_ABIS:-arm64-v8a}"

command -v cargo-ndk >/dev/null || { echo "cargo-ndk is required: cargo install cargo-ndk --version 4.1.2 --locked" >&2; exit 1; }
[ -d "$ROOT/build/proving" ] || { echo "build/proving is missing: run scripts/prepare-sources.sh" >&2; exit 1; }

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

rm -rf "$OUT/jniLibs" "$OUT/kotlin"
# --platform 28: Android 9, the same floor Bramble uses. The output tree is what Gradle expects
# under app/src/main/jniLibs.
(cd "$ROOT" && CARGO_TARGET_DIR="$ROOT/target-android" cargo +"$TOOLCHAIN" ndk "${ndk_args[@]}" --platform 28 \
  -o "$OUT/jniLibs" build --locked --profile phone -p snip36-prover-ffi --lib)

# Bindings come from the host build's metadata, so they match the exact source compiled above.
(cd "$ROOT" && cargo +"$TOOLCHAIN" build --locked --profile phone -p snip36-prover-ffi --lib --features cli --bin uniffi-bindgen)
HOST_LIB="$ROOT/target/phone/libsnip36_prover.dylib"
[ -f "$HOST_LIB" ] || HOST_LIB="$ROOT/target/phone/libsnip36_prover.so"
# --no-format: otherwise uniffi runs any ktlint on PATH over the generated file, which takes minutes.
(cd "$ROOT" && "$ROOT/target/phone/uniffi-bindgen" generate --no-format --library "$HOST_LIB" \
  --language kotlin --out-dir "$OUT/kotlin")

READELF="$(ls "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin/llvm-readelf | head -1)"
NM="$(ls "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin/llvm-nm | head -1)"
for abi in "${ABIS[@]}"; do
  so="$OUT/jniLibs/$abi/libsnip36_prover.so"
  echo "$abi: $(du -h "$so" | cut -f1) $(file -b "$so" | cut -d, -f1-2)"
  # Google Play requires 16 KB page support for API 35+: every LOAD segment 16 KB aligned.
  "$READELF" -l "$so" | awk '/LOAD/ {print $NF}' | sort -u | sed 's/^/  LOAD align /'
  # The UniFFI checksum and function symbols the Kotlin side binds through JNA.
  echo "  uniffi symbols: $("$NM" -D --defined-only "$so" | grep -c ' uniffi_snip36_prover_')"
done
echo "Kotlin bindings: $(find "$OUT/kotlin" -name '*.kt' | sed "s|$ROOT/||")"
