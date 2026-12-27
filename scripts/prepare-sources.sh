#!/usr/bin/env bash
# Prepares build/proving: starkware-libs/proving at the pinned revision with the backend's
# byte-identical low-memory V2 patch and the browser prover's packed-traces patch, as the browser
# prover's own script prepares them, then this repository's patches and the spike example.
# Refuses a patch whose SHA-256 differs from pins.json.
#
#   scripts/prepare-sources.sh [BUILD_DIR]      (default: build)
#
# Needs: git, python3 (3.11 or later), rustup. Installs the pinned nightly if missing.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="${1:-$ROOT/build}"
PINS="$ROOT/pins.json"
pin() { python3 -c "import json,sys; d=json.load(open('$PINS')); print(eval('d'+sys.argv[1]))" "$1"; }

PROVING_REV="$(pin "['proving']['rev']")"
TOOLCHAIN="$(pin "['proving']['toolchain']")"
PATCH_SHA="$(pin "['low_memory_patch']['sha256']")"
PATCH_PATH="$(pin "['low_memory_patch']['path']")"
BACKEND_URL="$(pin "['low_memory_patch']['repository']")"
WASM_URL="$(pin "['packed_traces_patch']['repository']")"
WASM_REV="$(pin "['packed_traces_patch']['rev']")"
WASM_PATCH_PATH="$(pin "['packed_traces_patch']['path']")"
WASM_PATCH_SHA="$(pin "['packed_traces_patch']['sha256']")"

# The browser prover's prepare-sources.py imports tomllib, which Python has since 3.11.
python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' || { echo "python3 is $(python3 -V 2>&1); scripts/prepare-sources.sh needs Python 3.11 or later" >&2; exit 1; }

mkdir -p "$BUILD"
rustup toolchain list | grep -q "^$TOOLCHAIN" || \
  rustup toolchain install "$TOOLCHAIN" --profile minimal --component rust-src

# The backend repo: only for the patch and the fixtures.
if [ ! -d "$BUILD/backend/.git" ]; then
  git clone -q --depth 1 "$BACKEND_URL" "$BUILD/backend"
fi
PATCH="$BUILD/backend/$PATCH_PATH"
actual="$(shasum -a 256 "$PATCH" | cut -d' ' -f1)"
[ "$actual" = "$PATCH_SHA" ] || { echo "low-memory patch sha256 $actual differs from pins.json $PATCH_SHA" >&2; exit 1; }

# proving at the pinned revision with the low-memory and packed-traces patches: the browser
# prover's repository prepares that tree (it checks both patches against its own pins), and it
# is moved here. Its threads patch is checked against ours first.
if [ ! -d "$BUILD/proving/.git" ]; then
  if [ ! -d "$BUILD/prover-wasm/.git" ]; then
    mkdir -p "$BUILD/prover-wasm"
    git -C "$BUILD/prover-wasm" init -q
    git -C "$BUILD/prover-wasm" remote add origin "$WASM_URL"
    git -C "$BUILD/prover-wasm" fetch -q --depth 1 origin "$WASM_REV"
    git -C "$BUILD/prover-wasm" checkout -q FETCH_HEAD
  fi
  [ "$(git -C "$BUILD/prover-wasm" rev-parse HEAD)" = "$WASM_REV" ] || { echo "build/prover-wasm is not at $WASM_REV" >&2; exit 1; }
  actual="$(shasum -a 256 "$BUILD/prover-wasm/$WASM_PATCH_PATH" | cut -d' ' -f1)"
  [ "$actual" = "$WASM_PATCH_SHA" ] || { echo "packed-traces patch sha256 $actual differs from pins.json $WASM_PATCH_SHA" >&2; exit 1; }
  grep -q "\"low_memory_patch_sha256\": \"$PATCH_SHA\"" "$BUILD/prover-wasm/pins.json" || { echo "the browser prover pins another low-memory patch than pins.json" >&2; exit 1; }
  rm -rf "$BUILD/prover-wasm/build/proving-threads"
  (cd "$BUILD/prover-wasm" && python3 scripts/prepare-sources.py prover-threads >/dev/null)
  mv "$BUILD/prover-wasm/build/proving-threads" "$BUILD/proving"
  FRESH=1
fi
src="$BUILD/proving"
[ "$(git -C "$src" rev-parse HEAD)" = "$PROVING_REV" ] || { echo "build/proving is not at $PROVING_REV" >&2; exit 1; }
# What the patched tree must have been built from: the pins, the local patches and this script.
# The patches stack on the same files, so reverse-applying each one alone cannot prove they are
# all present; a stamp written after patching does.
STAMP="$(cat "$ROOT/pins.json" "$ROOT"/patches/proving/*.patch "$0" | python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())')"
if [ "${FRESH:-0}" != 1 ]; then
  # Prepared by an earlier run (or restored from a cache): accept it only if it was patched from
  # exactly these inputs; anything else is a half-patched or stale tree.
  if [ "$(cat "$src/.snip36-patched" 2>/dev/null)" = "$STAMP" ]; then
    echo "build/proving already patched from the current pins and patches" >&2
  else
    echo "build/proving does not match the current pins and patches; delete the directory and run again" >&2
    exit 1
  fi
else
  # Our own portability and memory patches on top (see patches/proving/README.md).
  for extra in "$ROOT"/patches/proving/*.patch; do git -C "$src" apply "$extra"; done
  # rayon for the spike's thread pool.
  sed -i.bak 's/^\[dev-dependencies\]$/[dev-dependencies]\nrayon.workspace = true/' "$src/crates/privacy_prove/Cargo.toml"
  rm -f "$src/crates/privacy_prove/Cargo.toml.bak"
  cat >> "$src/Cargo.toml" <<'EOF'

# Phone spike (kamui#44 step 3): the build profile kkrt-labs/cairo-mobile ships on iOS and Android.
[profile.phone]
inherits = "release"
lto = "thin"
codegen-units = 1
panic = "abort"
overflow-checks = false
EOF
  echo "$STAMP" > "$src/.snip36-patched"
fi
mkdir -p "$src/crates/privacy_prove/examples"
cp "$ROOT/spike/spike_phone.rs" "$src/crates/privacy_prove/examples/spike_phone.rs"
(cd "$src" && cargo +"$TOOLCHAIN" fetch >/dev/null)
echo "prepared $src (lock diff:)"
git -C "$src" diff --stat -- Cargo.lock | tail -1
