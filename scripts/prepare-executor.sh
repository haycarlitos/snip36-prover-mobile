#!/usr/bin/env bash
# Prepares build/sequencer: starkware-libs/sequencer at the pinned revision with the browser
# executor's patches, as snip-36-prover-wasm's own script prepares it, then patches/sequencer.
# Also prepares the Cairo 0 compiler that builds the virtual OS program (build time only).
#
#   scripts/prepare-executor.sh [BUILD_DIR]      (default: build)
#
# Needs: git, python3 (3.11 or later), rustup, and Python 3.10 for the Cairo 0 compiler
# (PYTHON310, default python3.10). Its fastecdsa dependency builds against GMP.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="${1:-$ROOT/build}"
mkdir -p "$BUILD"; BUILD="$(cd "$BUILD" && pwd)"
pin() { python3 -I -c "import json,sys; d=json.load(open(sys.argv[1])); print(eval('d'+sys.argv[2]))" "$1" "$2"; }

TOOLCHAIN="$(pin "$ROOT/pins.json" "['proving']['toolchain']")"
WASM_URL="$(pin "$ROOT/pins.json" "['packed_traces_patch']['repository']")"
WASM_REV="$(pin "$ROOT/pins.json" "['packed_traces_patch']['rev']")"
SEQUENCER_REV="$(pin "$ROOT/executor/pins.json" "['sequencer']['rev']")"
PROGRAM_HASH="$(pin "$ROOT/executor/pins.json" "['sequencer']['virtual_os_program_hash']")"
PYTHON310="${PYTHON310:-python3.10}"

python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' || { echo "python3 is $(python3 -V 2>&1); scripts/prepare-executor.sh needs Python 3.11 or later" >&2; exit 1; }
rustup toolchain list | grep -q "^$TOOLCHAIN" || \
  rustup toolchain install "$TOOLCHAIN" --profile minimal --component rust-src

wasm="$BUILD/prover-wasm"
if [ ! -d "$wasm/.git" ]; then
  mkdir -p "$wasm"
  git -C "$wasm" init -q
  git -C "$wasm" remote add origin "$WASM_URL"
  git -C "$wasm" fetch -q --depth 1 origin "$WASM_REV"
  git -C "$wasm" checkout -q FETCH_HEAD
fi
[ "$(git -C "$wasm" rev-parse HEAD)" = "$WASM_REV" ] || { echo "$wasm is not at $WASM_REV" >&2; exit 1; }
[ "$(pin "$wasm/pins.json" "['sequencer']")" = "$SEQUENCER_REV" ] || { echo "the browser executor pins another sequencer than executor/pins.json" >&2; exit 1; }
[ "$(pin "$wasm/pins.json" "['program_hash']")" = "$PROGRAM_HASH" ] || { echo "the browser executor pins another virtual OS than executor/pins.json" >&2; exit 1; }

# The Cairo 0 compiler, as the browser executor's build.sh installs it: checksum-pinned source,
# pinned dependencies, then its own check. The marker is written last.
venv="$wasm/build/compiler-venv"
if [ ! -f "$venv/.ready" ]; then
  "$PYTHON310" -c 'import sys; sys.exit(0 if sys.version_info[:2] == (3, 10) else 1)' || { echo "PYTHON310=$PYTHON310 is not Python 3.10" >&2; exit 1; }
  (cd "$wasm" && python3 scripts/prepare-compiler.py
    [ -d build/compiler-venv ] || "$PYTHON310" -m venv build/compiler-venv
    build/compiler-venv/bin/pip install -q --disable-pip-version-check --no-deps build/compiler-source/cairo-lang-0.14.3a3
    build/compiler-venv/bin/pip install -q --disable-pip-version-check -r patches/executor/python-requirements.txt
    build/compiler-venv/bin/pip check)
  touch "$venv/.ready"
fi
"$venv/bin/python" "$wasm/scripts/check-compiler.py"

src="$BUILD/sequencer"
# What the tree must have been built from: the pins, the local patches and this script.
STAMP="$(cat "$ROOT/executor/pins.json" "$ROOT"/patches/sequencer/*.patch "$0" <(echo "$WASM_REV") | shasum -a 256 | cut -d' ' -f1)"
if [ -d "$src" ]; then
  [ "$(cat "$src/.snip36-patched" 2>/dev/null)" = "$STAMP" ] || { echo "$src does not match the current pins and patches; delete the directory and run again" >&2; exit 1; }
  echo "$src already patched from the current pins and patches"
else
  # An interrupted run leaves only the browser's own tree behind, never a half-patched build/sequencer.
  rm -rf "$wasm/build/sequencer"
  (cd "$wasm" && python3 scripts/prepare-sources.py executor >/dev/null)
  tree="$wasm/build/sequencer"
  [ "$(git -C "$tree" rev-parse HEAD)" = "$SEQUENCER_REV" ] || { echo "$tree is not at $SEQUENCER_REV" >&2; exit 1; }
  for extra in "$ROOT"/patches/sequencer/*.patch; do git -C "$tree" apply "$extra"; done
  echo "$STAMP" > "$tree/.snip36-patched"
  mv "$tree" "$src"
  echo "prepared $src"
fi
