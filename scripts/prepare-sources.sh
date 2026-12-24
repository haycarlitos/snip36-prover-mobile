#!/usr/bin/env bash
# Prepares build/proving: starkware-libs/proving at the pinned revision, the backend's byte-identical
# low-memory V2 patch, and the spike example. Refuses a patch whose SHA-256 differs from pins.json.
#
#   scripts/prepare-sources.sh [BUILD_DIR]      (default: build)
#
# Needs: git, python3, rustup. Installs the pinned nightly if missing.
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

# proving at the pinned revision, pristine, then patched.
if [ ! -d "$BUILD/proving/.git" ]; then
  mkdir -p "$BUILD/proving"
  git -C "$BUILD/proving" init -q
  git -C "$BUILD/proving" remote add origin https://github.com/starkware-libs/proving.git
  git -C "$BUILD/proving" fetch -q --depth 1 origin "$PROVING_REV"
  git -C "$BUILD/proving" checkout -q FETCH_HEAD
fi
src="$BUILD/proving"
[ "$(git -C "$src" rev-parse HEAD)" = "$PROVING_REV" ] || { echo "build/proving is not at $PROVING_REV" >&2; exit 1; }
if [ -n "$(git -C "$src" status --porcelain)" ]; then
  # Already patched by an earlier run: every patch must be present (reverse-applying it cleanly
  # proves that), or this run must not go on with a half-patched tree.
  for p in "$PATCH" "$ROOT"/patches/proving/*.patch; do
    git -C "$src" apply --check -R "$p" 2>/dev/null || {
      echo "build/proving has local changes but $(basename "$p") is not applied; delete the directory and run again" >&2
      exit 1
    }
  done
  echo "build/proving already patched; checked all patches are applied" >&2
else
  git -C "$src" apply "$PATCH"
  # Our own portability and memory patches on top (see patches/proving/README.md).
  for extra in "$ROOT"/patches/proving/*.patch; do git -C "$src" apply "$extra"; done
  # rayon for the spike's thread pool; it is already in Cargo.lock, so only an edge is added.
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
fi
mkdir -p "$src/crates/privacy_prove/examples"
cp "$ROOT/spike/spike_phone.rs" "$src/crates/privacy_prove/examples/spike_phone.rs"
(cd "$src" && cargo +"$TOOLCHAIN" fetch >/dev/null)
echo "prepared $src (lock diff:)"
git -C "$src" diff --stat -- Cargo.lock | tail -1
