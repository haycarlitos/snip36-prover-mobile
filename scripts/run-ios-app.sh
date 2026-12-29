#!/usr/bin/env bash
# Runs the iOS measurement app on the connected device from the Mac, then pulls its result.
#
#   scripts/run-ios-app.sh NAME [THREADS] [EXACT] [FIXTURE]
#     NAME     results/NAME/ gets result.json and device.txt
#     THREADS  0 = all cores (default), else the rayon thread count
#     EXACT    1 = exact-size column pool (default), 0 = stock pool
#     FIXTURE  the PIE to prove, without .pie.zip (default strk20-transfer, the bundled one): the
#              app takes Documents/FIXTURE.pie.zip first, then the bundle
#   SNIP36_PIE=/path/to/some.pie.zip copies that file into the app's Documents as FIXTURE.pie.zip
#   first, so any PIE (a prove_jwt one, say) is measured without rebuilding the app. For a PIE
#   that is not the stock transfer fixture, compare proofSha256 in result.json with the sha256 of
#   the proof made elsewhere from the same PIE; stock_hash is NO by design.
#   SNIP36_CAPTURE=balance starts from a recorded transaction (executor/pins.json) instead of a PIE:
#   the app executes it SNIP36_EXECUTIONS times (default 1) and, unless SNIP36_PROVE=0, proves the
#   PIE it made. The hashes are compared with executor/pins.json.
# device.txt drops the identifiers that name this particular device (serial, UDID, ECID, name): results are committed.
# Needs: the app installed on the device (xcodebuild + devicectl install, see ios/README.md) and
# SNIP36_IOS_DEVICE set to the device UDID (default: the first device devicectl lists).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NAME="${1:?usage: $0 NAME [THREADS] [EXACT] [FIXTURE]}"; THREADS="${2:-0}"; EXACT="${3:-1}"; FIXTURE="${4:-strk20-transfer}"
BUNDLE=org.snip36.proverspike
DEV="${SNIP36_IOS_DEVICE:-$(xcrun devicectl list devices --hide-headers 2>/dev/null | awk '{print $(NF-2)}' | grep -E '^[0-9A-F]{8}-' | head -1)}"
[ -n "$DEV" ] || { echo "no device: set SNIP36_IOS_DEVICE" >&2; exit 1; }
OUT="$ROOT/results/$NAME"; mkdir -p "$OUT/raw"; rm -f "$OUT/result.json"
TMP="$(mktemp -d)"; COPIED=0
# The app deletes the capture once it has read it. If this ends without a result (a locked phone, a
# lost connection) it may not have, and a private capture holds a viewing key: blank the copy.
cleanup() {
  if [ "$COPIED" = 1 ]; then
    echo '{}' > "$TMP/blank.json"
    xcrun devicectl device copy to --device "$DEV" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
      --source "$TMP/blank.json" --destination "Documents/$FIXTURE.capture.json" >/dev/null 2>&1 ||
      echo "warning: Documents/$FIXTURE.capture.json may still be on the device; delete the app" >&2
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT; trap 'exit 130' INT TERM

# The app deletes old result-*.json when it autostarts; the listing below is a second guard
# (it may fail transiently, which is why the app's own cleanup is the one that counts).
xcrun devicectl device copy from --device "$DEV" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
  --source Documents --destination "$TMP/before" >/dev/null 2>&1 || true
before=$(find "$TMP/before" -name 'result-*.json' 2>/dev/null | xargs -n1 basename 2>/dev/null | sort || true)

[ -z "${SNIP36_PIE:-}" ] || [ -z "${SNIP36_CAPTURE:-}" ] || { echo "set SNIP36_PIE or SNIP36_CAPTURE, not both" >&2; exit 1; }
if [ -n "${SNIP36_PIE:-}" ]; then
  [ -f "$SNIP36_PIE" ] || { echo "SNIP36_PIE=$SNIP36_PIE is not a file" >&2; exit 1; }
  mkdir -p "$TMP/stage"
  cp "$SNIP36_PIE" "$TMP/stage/$FIXTURE.pie.zip"
  xcrun devicectl device copy to --device "$DEV" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
    --source "$TMP/stage/$FIXTURE.pie.zip" --destination "Documents/$FIXTURE.pie.zip" >/dev/null
  # The destination must be the full file path: "Documents" alone replaces the Documents
  # directory with the file and the app can neither find the PIE nor write its result.
  echo "copied $(basename "$SNIP36_PIE") to Documents/$FIXTURE.pie.zip"
fi

EXECUTIONS=0
if [ -n "${SNIP36_CAPTURE:-}" ]; then
  EXECUTIONS="${SNIP36_EXECUTIONS:-1}"; FIXTURE="$SNIP36_CAPTURE"
  python3 -I "$ROOT/scripts/split-capture.py" "$SNIP36_CAPTURE" "$TMP/stage" >/dev/null
  COPIED=1
  xcrun devicectl device copy to --device "$DEV" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
    --source "$TMP/stage/$FIXTURE.capture.json" --destination "Documents/$FIXTURE.capture.json" >/dev/null
fi

rm -f "$TMP/after/progress.json"
xcrun devicectl device process launch --device "$DEV" --terminate-existing "$BUNDLE" -- \
  -autostart 1 -threads "$THREADS" -exact "$EXACT" -fixture "$FIXTURE" -consumePie "$([ -n "${SNIP36_PIE:-}${SNIP36_CAPTURE:-}" ] && echo 1 || echo 0)" \
  -executions "$EXECUTIONS" -prove "${SNIP36_PROVE:-1}" >/dev/null
start=$(date +%s); misses=0
# One thread on a slow phone can take several minutes: SNIP36_TIMEOUT_S bounds the wait (default 600).
for _ in $(seq 1 $(( ${SNIP36_TIMEOUT_S:-600} / 5 ))); do
  sleep 5
  rm -rf "$TMP/after"
  xcrun devicectl device copy from --device "$DEV" --domain-type appDataContainer --domain-identifier "$BUNDLE" \
    --source Documents --destination "$TMP/after" >/dev/null 2>&1 || true
  after=$(find "$TMP/after" -name 'result-*.json' 2>/dev/null | xargs -n1 basename 2>/dev/null | sort || true)
  new=$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | grep . | tail -1 || true)
  if [ -n "$new" ]; then
    cp "$TMP/after/$new" "$OUT/result.json"; COPIED=0
    break
  fi
  # devicectl fails transiently now and then: only two consecutive successful listings without
  # the process count as a death.
  if procs=$(xcrun devicectl device info processes --device "$DEV" 2>/dev/null) && ! grep -q 'ProverSpike.app/ProverSpike' <<<"$procs"; then
    misses=$((misses + 1))
  else
    misses=0
  fi
  if [ "$misses" -ge 2 ]; then
    echo "$NAME: the app died after $(( $(date +%s) - start )) s with no result (Jetsam?)" | tee "$OUT/raw/died.txt"
    xcrun devicectl device info details --device "$DEV" 2>/dev/null | grep -vE "^\s*• (Identifier|ECID|Serial Number|UDID|Device Name|Tunnel IP Address|Screen Viewing URL|Secure Element ID):" > "$OUT/device.txt" || true
    # The app rewrites Documents/progress.json every second: its last state before the kill.
    if [ -f "$TMP/after/progress.json" ]; then
      cp "$TMP/after/progress.json" "$OUT/progress.json"
      python3 -I - "$OUT/progress.json" <<'PY'
import json, sys
p = json.load(open(sys.argv[1]))
print(f'last progress: elapsed={p["elapsedMs"]/1000:.1f}s footprint_now={p["footprintNow"]/1e9:.2f}GB '
      f'footprint_peak={p["footprintPeak"]/1e9:.2f}GB available_now={p["availableNow"]/1e9:.2f}GB '
      f'available_at_start={p["availableAtStart"]/1e9:.2f}GB physical={p["physicalMemory"]/1e9:.2f}GB thermal={p["thermal"]}')
PY
    fi
    exit 2
  fi
done
[ -f "$OUT/result.json" ] || { echo "$NAME: timed out waiting for the result" >&2; exit 3; }
xcrun devicectl device info details --device "$DEV" 2>/dev/null | grep -vE "^\s*• (Identifier|ECID|Serial Number|UDID|Device Name|Tunnel IP Address|Screen Viewing URL|Secure Element ID):" > "$OUT/device.txt" || true
python3 -I "$ROOT/scripts/check-executions.py" "$OUT/result.json" && exit 0 || [ $? -eq 3 ] || exit 5
python3 -I - "$OUT/result.json" "$NAME" "$ROOT/pins.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
if r.get("error"):
    print(f'{sys.argv[2]}: the proof FAILED in the app: {r["error"]} (pie={r.get("fixture")}.pie.zip from {r.get("pieSource")})')
    sys.exit(4)
ok = r["proofSha256"] == json.load(open(sys.argv[3]))["fixtures"]["stock_v2_proof_sha256"]["strk20-transfer"]
print(f'{sys.argv[2]}: threads={r["threads"] or "all"} exact={r["exactPool"]} prove={r["proveMs"]/1000:.1f}s '
      f'verify={r["verifyMs"]}ms peak_footprint={r["footprintPeak"]/1e9:.2f}GB avail_start={r["availableAtStart"]/1e9:.2f}GB '
      f'thermal_end={r["thermalAtEnd"]} stock_hash={"yes" if ok else "NO"} '
      f'pie={r.get("fixture", "?")}.pie.zip from {r.get("pieSource", "?")} proof_sha256={r["proofSha256"][:16]}')
PY
