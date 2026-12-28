#!/usr/bin/env bash
# Runs cargo in executor/ with the pinned nightly and the Cairo 0 compiler on PATH, which the
# build script of the virtual OS program calls.
#
#   scripts/executor-cargo.sh build --locked --profile phone
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLCHAIN="$(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1]))['proving']['toolchain'])" "$ROOT/pins.json")"
[ "$(cat "$ROOT/build/sequencer/.snip36-patched" 2>/dev/null)" = "$("$ROOT/scripts/executor-stamp.sh")" ] || {
  echo "build/sequencer is missing or was made from other pins or patches: delete it and run scripts/prepare-executor.sh" >&2; exit 1; }
export PATH="$ROOT/build/prover-wasm/build/compiler-venv/bin:$PATH"
cd "$ROOT/executor"
exec cargo +"$TOOLCHAIN" "$@"
