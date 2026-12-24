#!/usr/bin/env bash
# Builds the host dylib, generates the Kotlin bindings and runs tests/kotlin/Smoke.kt on the JVM
# against them: the bindings and the library are exercised end to end without an Android device.
#
#   scripts/smoke-kotlin.sh PIE_ZIP EXPECTED_SHA256 [THREADS]
#
# Needs: JAVA_HOME (JDK 17+), kotlinc on PATH or KOTLINC, JNA_JAR (jna-5.x.jar) and, for the
# generated code's imports, COROUTINES_JAR (kotlinx-coroutines-core-jvm). The toolchain comes from
# rust-toolchain.toml (run through rustup's cargo).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/out/host-kotlin"
: "${JAVA_HOME:?set JAVA_HOME to a JDK 17+}"
KOTLINC="${KOTLINC:-kotlinc}"
: "${JNA_JAR:?set JNA_JAR to jna-5.x.jar}"
: "${COROUTINES_JAR:?set COROUTINES_JAR to kotlinx-coroutines-core-jvm.jar}"
[ $# -ge 2 ] || { echo "usage: $0 PIE_ZIP EXPECTED_SHA256 [THREADS]" >&2; exit 2; }

(cd "$ROOT" && cargo build --locked --profile phone -p snip36-prover-ffi --lib --features cli --bin uniffi-bindgen)
rm -rf "$OUT" && mkdir -p "$OUT/classes"
"$ROOT/target/phone/uniffi-bindgen" generate --no-format --library "$ROOT/target/phone/libsnip36_prover.dylib" \
  --language kotlin --out-dir "$OUT/kotlin"
CP="$JNA_JAR:$COROUTINES_JAR"
JAVA_HOME="$JAVA_HOME" "$KOTLINC" -cp "$CP" -d "$OUT/classes" "$ROOT/tests/kotlin/Smoke.kt" $(find "$OUT/kotlin" -name '*.kt') 2>&1 | grep -v '^warning' || true
# jna.library.path: where libsnip36_prover.dylib is; the bindings load it by its cdylib_name.
KOTLIN_LIB="$(cd "$(dirname "$(command -v "$KOTLINC")")/../lib" && pwd)"
"$JAVA_HOME/bin/java" -Djna.library.path="$ROOT/target/phone" -cp "$OUT/classes:$CP:$KOTLIN_LIB/kotlin-stdlib.jar" SmokeKt "$@"
