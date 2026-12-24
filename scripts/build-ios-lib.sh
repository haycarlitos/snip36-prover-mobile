#!/usr/bin/env bash
# Builds the UniFFI library for iOS and generates its Swift bindings.
#
#   out/ios/Snip36ProverFFI.xcframework   device (arm64) + simulator (arm64), static
#   out/ios/Swift/Snip36Prover.swift      UniFFI bindings compiled into the app
#
# Usage: scripts/build-ios-lib.sh
#        SNIP36_IOS_TARGETS="aarch64-apple-ios" scripts/build-ios-lib.sh   (device slice only)
# Needs: a full Xcode (xcodebuild, the iOS SDK), the pinned nightly with the iOS targets, and
# build/proving prepared by scripts/prepare-sources.sh. The device on hand (iPadOS 26.5) needs
# Xcode 26.5 or newer, which needs macOS Tahoe 26.2 or newer.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/out/ios"
TOOLCHAIN="$(python3 -c "import json; print(json.load(open('$ROOT/pins.json'))['proving']['toolchain'])")"
read -r -a TARGETS <<<"${SNIP36_IOS_TARGETS:-aarch64-apple-ios aarch64-apple-ios-sim}"

# A full Xcode: /Applications/Xcode.app locally, /Applications/Xcode_<version>.app on GitHub's runners.
if ! xcode-select -p 2>/dev/null | grep -qE 'Xcode[^/]*\.app'; then
  echo "a full Xcode is required (xcode-select -p points at $(xcode-select -p 2>/dev/null || echo nothing))." >&2
  echo "The Command Line Tools alone have no iOS SDK and no xcodebuild -create-xcframework." >&2
  exit 1
fi
[ -d "$ROOT/build/proving" ] || { echo "build/proving is missing: run scripts/prepare-sources.sh" >&2; exit 1; }

for target in "${TARGETS[@]}"; do
  rustup target list --installed --toolchain "$TOOLCHAIN" | grep -qx "$target" || rustup target add "$target" --toolchain "$TOOLCHAIN"
  # 17.0: iPhone 15 ships with it; the iPad Air (M1) on hand runs 26.5.
  (cd "$ROOT" && IPHONEOS_DEPLOYMENT_TARGET=17.0 CARGO_TARGET_DIR="$ROOT/target-ios" \
    cargo +"$TOOLCHAIN" build --locked --profile phone -p snip36-prover-ffi --lib --target "$target")
done

(cd "$ROOT" && cargo +"$TOOLCHAIN" build --locked --profile phone -p snip36-prover-ffi --lib --features cli --bin uniffi-bindgen)
rm -rf "$OUT" && mkdir -p "$OUT/Swift" "$OUT/headers"
# --no-format: otherwise uniffi runs any swiftformat on PATH, so output depends on the machine.
(cd "$ROOT" && "$ROOT/target/phone/uniffi-bindgen" generate --no-format --library "$ROOT/target/phone/libsnip36_prover.dylib" \
  --language swift --out-dir "$OUT/bindings")
mv "$OUT/bindings/Snip36Prover.swift" "$OUT/Swift/"
mv "$OUT/bindings/snip36_proverFFI.h" "$OUT/headers/"
# The XCFramework's module must be named after the header the Swift bindings import.
cat > "$OUT/headers/module.modulemap" <<'MAP'
module snip36_proverFFI {
    header "snip36_proverFFI.h"
    export *
}
MAP
rm -rf "$OUT/bindings"

xcframework_args=()
for target in "${TARGETS[@]}"; do
  xcframework_args+=(-library "$ROOT/target-ios/$target/phone/libsnip36_prover.a" -headers "$OUT/headers")
done
xcodebuild -create-xcframework "${xcframework_args[@]}" -output "$OUT/Snip36ProverFFI.xcframework" >/dev/null
echo "iOS library -> $OUT"
ls "$OUT/Snip36ProverFFI.xcframework"
