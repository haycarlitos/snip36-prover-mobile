#!/usr/bin/env bash
# Builds the executor library for iOS and generates its Swift bindings.
#
#   out/ios-executor/snip36_executorFFI.xcframework   device (arm64) + simulator (arm64), dynamic
#   out/ios-executor/Swift/Snip36Executor.swift       UniFFI bindings compiled into the app
#
# Dynamic, unlike the prover: two Rust static libraries in one app define the same std symbols.
# The app must embed and sign the framework.
#
# Usage: scripts/build-ios-executor.sh
#        SNIP36_IOS_TARGETS="aarch64-apple-ios" scripts/build-ios-executor.sh   (device slice only)
# Needs: what scripts/build-ios-lib.sh needs, and build/sequencer prepared by scripts/prepare-executor.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/out/ios-executor"
NAME=snip36_executorFFI
MIN_IOS=17.0
TOOLCHAIN="$(python3 -c "import json; print(json.load(open('$ROOT/pins.json'))['proving']['toolchain'])")"
VERSION="$(sed -n 's/^version = "\([0-9.]*\).*/\1/p' "$ROOT/executor/Cargo.toml" | head -1)"
read -r -a TARGETS <<<"${SNIP36_IOS_TARGETS:-aarch64-apple-ios aarch64-apple-ios-sim}"
xcode-select -p 2>/dev/null | grep -qE 'Xcode[^/]*\.app' || { echo "a full Xcode is required (xcode-select -p points at $(xcode-select -p 2>/dev/null || echo nothing))." >&2; exit 1; }

for target in "${TARGETS[@]}"; do
  rustup target list --installed --toolchain "$TOOLCHAIN" | grep -qx "$target" || rustup target add "$target" --toolchain "$TOOLCHAIN"
  IPHONEOS_DEPLOYMENT_TARGET=$MIN_IOS CARGO_TARGET_DIR="$ROOT/target-ios-executor" \
    "$ROOT/scripts/executor-cargo.sh" build --locked --profile phone --lib --target "$target"
done

rm -rf "$OUT" && mkdir -p "$OUT/Swift"
"$ROOT/scripts/executor-bindings.sh" swift "$OUT/bindings"
mv "$OUT/bindings/Snip36Executor.swift" "$OUT/Swift/"

xcframework_args=()
for target in "${TARGETS[@]}"; do
  case "$target" in *-sim) platform=iPhoneSimulator ;; *) platform=iPhoneOS ;; esac
  # The framework is named after the module the Swift bindings import.
  fw="$OUT/slices/$target/$NAME.framework"
  mkdir -p "$fw/Headers" "$fw/Modules"
  # -x drops local symbols; the exported UniFFI ones stay.
  strip -x -o "$fw/$NAME" "$ROOT/target-ios-executor/$target/phone/libsnip36_executor.dylib" 2>/dev/null
  install_name_tool -id "@rpath/$NAME.framework/$NAME" "$fw/$NAME" 2>/dev/null
  cp "$OUT/bindings/$NAME.h" "$fw/Headers/"
  cat > "$fw/Modules/module.modulemap" <<MAP
framework module $NAME {
    header "$NAME.h"
    export *
}
MAP
  cat > "$fw/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>org.snip36.executor</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleSupportedPlatforms</key><array><string>$platform</string></array>
  <key>MinimumOSVersion</key><string>$MIN_IOS</string>
</dict>
</plist>
PLIST
  # The whole bundle, so the signature takes its identifier from Info.plist. Xcode keeps that
  # identifier when it signs again for the app, and a device refuses one that differs.
  codesign --force --sign - "$fw" 2>/dev/null
  echo "$target: $(du -h "$fw/$NAME" | cut -f1), $(nm -gU "$fw/$NAME" | grep -c ' _uniffi_snip36_executor_') uniffi symbols, id $(otool -D "$fw/$NAME" | tail -1)"
  xcframework_args+=(-framework "$fw")
done
xcodebuild -create-xcframework "${xcframework_args[@]}" -output "$OUT/$NAME.xcframework" >/dev/null
rm -rf "$OUT/slices" "$OUT/bindings"
echo "iOS executor -> $OUT"
ls "$OUT/$NAME.xcframework"
