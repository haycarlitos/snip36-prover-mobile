#!/usr/bin/env bash
# Builds the host dylib, generates the Swift bindings and runs tests/swift/main.swift on macOS
# with the Command Line Tools' swiftc: no Xcode needed to exercise the Swift surface.
#
#   scripts/smoke-swift.sh PIE_ZIP EXPECTED_SHA256 [THREADS]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/out/host-swift"
[ $# -ge 2 ] || { echo "usage: $0 PIE_ZIP EXPECTED_SHA256 [THREADS]" >&2; exit 2; }

(cd "$ROOT" && cargo build --locked --profile phone -p snip36-prover-ffi --lib --features cli --bin uniffi-bindgen)
rm -rf "$OUT" && mkdir -p "$OUT/headers"
"$ROOT/target/phone/uniffi-bindgen" generate --no-format --library "$ROOT/target/phone/libsnip36_prover.dylib" \
  --language swift --out-dir "$OUT/bindings"
mv "$OUT/bindings/snip36_proverFFI.h" "$OUT/headers/"
cat > "$OUT/headers/module.modulemap" <<'MAP'
module snip36_proverFFI {
    header "snip36_proverFFI.h"
    export *
}
MAP
xcrun swiftc -O -o "$OUT/smoke" "$ROOT/tests/swift/main.swift" "$OUT/bindings/Snip36Prover.swift" \
  -I "$OUT/headers" -L "$ROOT/target/phone" -lsnip36_prover -Xlinker -rpath -Xlinker "$ROOT/target/phone"
"$OUT/smoke" "$@"
