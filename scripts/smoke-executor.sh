#!/usr/bin/env bash
# Runs a recorded transaction from capture to verified proof on the Mac, through the bindings of
# both libraries in one process, without a phone.
#
#   scripts/smoke-executor.sh swift      links the static prover and the dynamic executor, as iOS does
#   scripts/smoke-executor.sh kotlin     loads both through JNA, as Android does
#
# kotlin needs the same variables as scripts/smoke-kotlin.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LANG_="${1:?usage: $0 swift|kotlin}"
OUT="$ROOT/out/host-executor-$LANG_"
rm -rf "$OUT" && mkdir -p "$OUT"
read -r PIE_SHA PROOF_SHA < <(python3 -I "$ROOT/scripts/split-capture.py" balance "$OUT/capture")

"$ROOT/scripts/executor-bindings.sh" "$LANG_" "$OUT/bindings"
(cd "$ROOT" && target/phone/uniffi-bindgen generate --no-format --library target/phone/libsnip36_prover.dylib --language "$LANG_" --out-dir "$OUT/bindings")
case "$LANG_" in
  swift)
    { for m in snip36_proverFFI snip36_executorFFI; do printf 'module %s {\n    header "%s.h"\n    export *\n}\n' "$m" "$m"; done; } > "$OUT/bindings/module.modulemap"
    xcrun swiftc -O -swift-version 5 -parse-as-library -o "$OUT/pipeline" "$ROOT/tests/swift/Pipeline.swift" "$OUT"/bindings/*.swift \
      -I "$OUT/bindings" "$ROOT/target/phone/libsnip36_prover.a" "$ROOT/executor/target/phone/libsnip36_executor.dylib" -lc++
    "$OUT/pipeline" "$OUT/capture/balance.capture.json" "$PIE_SHA" "$PROOF_SHA" ;;
  kotlin)
    : "${JAVA_HOME:?set JAVA_HOME to a JDK 17+}" "${JNA_JAR:?set JNA_JAR to jna-5.x.jar}" "${COROUTINES_JAR:?set COROUTINES_JAR to kotlinx-coroutines-core-jvm.jar}"
    KOTLINC="${KOTLINC:-kotlinc}"; CP="$JNA_JAR:$COROUTINES_JAR"
    "$KOTLINC" -nowarn -cp "$CP" -d "$OUT/classes" "$ROOT/tests/kotlin/Pipeline.kt" $(find "$OUT/bindings" -name '*.kt')
    KOTLIN_LIB="$(cd "$(dirname "$(command -v "$KOTLINC")")/../lib" && pwd)"
    "$JAVA_HOME/bin/java" -Djna.library.path="$ROOT/target/phone:$ROOT/executor/target/phone" -cp "$OUT/classes:$CP:$KOTLIN_LIB/kotlin-stdlib.jar" \
      PipelineKt "$OUT/capture" "$PIE_SHA" "$PROOF_SHA" ;;
  *) echo "usage: $0 swift|kotlin" >&2; exit 2 ;;
esac
