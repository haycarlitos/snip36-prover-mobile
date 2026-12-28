#!/usr/bin/env bash
# Generates the executor's bindings from its host library, with the prover's binding generator
# (both crates pin the same UniFFI version).
#
#   scripts/executor-bindings.sh kotlin|swift OUT_DIR
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ $# -eq 2 ] || { echo "usage: $0 kotlin|swift OUT_DIR" >&2; exit 2; }
TOOLCHAIN="$(python3 -c "import json; print(json.load(open('$ROOT/pins.json'))['proving']['toolchain'])")"
mkdir -p "$2"; dest="$(cd "$2" && pwd)"
(cd "$ROOT" && cargo +"$TOOLCHAIN" build --locked --profile phone -p snip36-prover-ffi --lib --features cli --bin uniffi-bindgen)
"$ROOT/scripts/executor-cargo.sh" build --locked --profile phone --lib
lib="$ROOT/executor/target/phone/libsnip36_executor.dylib"
[ -f "$lib" ] || lib="${lib%.dylib}.so"
# From executor/, where the generator finds the crate's uniffi.toml. --no-format: see build-android-lib.sh.
(cd "$ROOT/executor" && "$ROOT/target/phone/uniffi-bindgen" generate --no-format --library "$lib" --language "$1" --out-dir "$dest")
