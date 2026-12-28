#!/usr/bin/env bash
# Prints the fingerprint of everything build/sequencer is made from: the pins, the local patches
# and the script that prepares it. prepare-executor.sh writes it, executor-cargo.sh checks it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cat <(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1]))['packed_traces_patch']['rev'])" "$ROOT/pins.json") \
  "$ROOT/executor/pins.json" "$ROOT"/patches/sequencer/*.patch "$ROOT/scripts/prepare-executor.sh" | shasum -a 256 | cut -d' ' -f1
