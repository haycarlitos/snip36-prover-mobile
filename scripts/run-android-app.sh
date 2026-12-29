#!/usr/bin/env bash
# Installs the Android spike app, starts a proof inside it (no tapping) and pulls the result into
# results/<name>/. Measures the prover under the app's own memory accounting, as opposed to
# scripts/run-android-spike.sh which runs a binary from adb shell.
#
#   scripts/run-android-app.sh NAME [THREADS] [EXACT true|false] [VARIANT] [FIXTURE]
#
#   FIXTURE is the PIE file name the app proves (default strk20-transfer.pie.zip, the bundled one).
#   With SNIP36_PIE=/path/to/some.pie.zip the file is pushed to the app's files dir under that
#   name first, so any PIE (a prove_jwt one, say) is measured without rebuilding the APK. For a
#   PIE that is not the stock transfer fixture, compare proof_sha256 in result.json with the
#   sha256 of the proof made elsewhere from the same PIE; stock_hash is false by design.
#
#   SNIP36_CAPTURE=balance starts from a recorded transaction (executor/pins.json) instead of a PIE:
#   the app executes it SNIP36_EXECUTIONS times (default 1) and, unless SNIP36_PROVE=false, proves
#   the PIE it made. The hashes are compared with executor/pins.json.
#
# Needs: the APK from android/ProverSpike (./gradlew assembleRelease with SNIP36_FIXTURE set),
# adb with the device connected (ANDROID_SERIAL if more than one). The device must be unlocked
# with the screen on; the activity keeps it on while proving.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NAME="${1:?usage: $0 NAME [THREADS] [EXACT] [VARIANT]}"
THREADS="${2:-0}"
EXACT="${3:-true}"
VARIANT="${4:-app}"
FIXTURE="${5:-strk20-transfer.pie.zip}"
APK="$ROOT/android/ProverSpike/app/build/outputs/apk/release/app-release.apk"
PKG=org.snip36.proverspike
DEVDIR="/sdcard/Android/data/$PKG/files"
OUT="$ROOT/results/$NAME"

[ -f "$APK" ] || { echo "missing $APK: build it first" >&2; exit 1; }

# Wi-Fi debugging drops to "offline" now and then; reconnect until adb reports "device".
ensure_device() {
  for _ in $(seq 1 12); do
    state="$(adb devices | awk -v s="${ANDROID_SERIAL:-}" 'NR>1 && (s=="" || $1==s) {print $2; exit}')"
    [ "$state" = "device" ] && return 0
    [ -n "${ANDROID_SERIAL:-}" ] && { adb disconnect "$ANDROID_SERIAL" >/dev/null 2>&1; (adb connect "$ANDROID_SERIAL" >/dev/null 2>&1 &); }
    sleep 5
  done
  echo "device not reachable" >&2
  return 1
}
[ -z "${SNIP36_PIE:-}" ] || [ -z "${SNIP36_CAPTURE:-}" ] || { echo "set SNIP36_PIE or SNIP36_CAPTURE, not both" >&2; exit 1; }
ensure_device
mkdir -p "$OUT/raw"; rm -f "$OUT/result.json"
# Removes the PIE or capture this script pushed, however it ends: a PIE would shadow the bundled
# fixture in later runs, and a private capture holds a viewing key.
STAGE="$(mktemp -d)"; PUSHED=""
cleanup() {
  rm -rf "$STAGE"
  [ -n "$PUSHED" ] || return 0
  adb shell "rm -f '$PUSHED'" >/dev/null 2>&1 || { ensure_device && adb shell "rm -f '$PUSHED'" >/dev/null 2>&1; } ||
    echo "warning: $PUSHED is still on the phone; delete it" >&2
}
trap cleanup EXIT; trap 'exit 130' INT TERM
# Updating the app while it is on screen makes the system relaunch it, without our arguments, right
# after this script starts it: the run then waits for a proof nobody asked for.
adb shell am force-stop "$PKG"
installed=0
for _ in 1 2 3; do adb install -r -g "$APK" 2>&1 | grep -q Success && { installed=1; break; }; ensure_device; done
[ "$installed" = 1 ] || { echo "adb install failed three times; not measuring the copy already on the phone" >&2; exit 1; }
adb shell "rm -f $DEVDIR/result-*.json" 2>/dev/null || true
if [ -n "${SNIP36_PIE:-}" ]; then
  [ -f "$SNIP36_PIE" ] || { echo "SNIP36_PIE=$SNIP36_PIE is not a file" >&2; exit 1; }
  adb shell "mkdir -p $DEVDIR" >/dev/null 2>&1 || true
  PUSHED="$DEVDIR/$FIXTURE"
  adb push "$SNIP36_PIE" "$DEVDIR/$FIXTURE" >/dev/null
  echo "pushed $(basename "$SNIP36_PIE") as $FIXTURE"
fi
EXECUTIONS=0
if [ -n "${SNIP36_CAPTURE:-}" ]; then
  EXECUTIONS="${SNIP36_EXECUTIONS:-1}"; FIXTURE="$SNIP36_CAPTURE.capture.json"
  python3 -I "$ROOT/scripts/split-capture.py" "$SNIP36_CAPTURE" "$STAGE" >/dev/null
  adb shell "mkdir -p $DEVDIR" >/dev/null 2>&1 || true
  PUSHED="$DEVDIR/$FIXTURE"
  adb push "$STAGE/$FIXTURE" "$DEVDIR/$FIXTURE" >/dev/null
fi
adb shell "dumpsys battery | grep -m1 ' level'; dumpsys battery | grep -m1 ' temperature'; dumpsys power | grep -m1 'mWakefulness='; getprop ro.product.model; getprop ro.build.version.release" > "$OUT/device.txt"
# A locked phone (Doze) caps the CPU clocks and proves about 1.6x slower (results/README.md).
grep -q 'mWakefulness=Awake' "$OUT/device.txt" || echo "warning: the screen is off or the phone is dozing ($(grep -o 'mWakefulness=[A-Za-z]*' "$OUT/device.txt")); unlock it for a comparable time" >&2
adb shell am force-stop "$PKG"
adb shell am start -W -n "$PKG/.MainActivity" --ez autostart true --ei threads "$THREADS" --ez exact "$EXACT" --es variant "$VARIANT" --es fixture "$FIXTURE" \
  --ei executions "$EXECUTIONS" --ez prove "${SNIP36_PROVE:-true}" >/dev/null
echo "proof started in app ($THREADS threads, exact $EXACT, $FIXTURE); waiting for result"

# System-wide samples while it runs, like the shell spike: MemAvailable, the app's oom_score_adj,
# the prime core's clock, thermal status, and whether lmkd killed anything.
: > "$OUT/raw/system-samples.txt"
for _ in $(seq 1 400); do
  # A Wi-Fi debugging drop must not read as the app dying: reconnect before concluding anything.
  adb get-state >/dev/null 2>&1 || ensure_device || true
  if adb shell "ls $DEVDIR/result-*.json" >/dev/null 2>&1; then break; fi
  pid="$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r' || true)"
  adb shell "echo t=\$(date +%s) avail=\$(grep MemAvailable /proc/meminfo | awk '{print \$2}') \
    oom_adj=\$(cat /proc/${pid:-0}/oom_score_adj 2>/dev/null) \
    rss_kb=\$(grep VmRSS /proc/${pid:-0}/status 2>/dev/null | awk '{print \$2}') \
    cpu7_khz=\$(cat /sys/devices/system/cpu/cpu7/cpufreq/scaling_cur_freq 2>/dev/null) \
    thermal=\$(dumpsys thermalservice 2>/dev/null | grep -m1 'Thermal Status' | awk '{print \$NF}')" \
    >> "$OUT/raw/system-samples.txt" 2>/dev/null || true
  sleep 1
done
ensure_device || true
if ! adb shell "ls $DEVDIR/result-*.json" >/dev/null 2>&1; then
  echo "no result after the wait: the process may have been killed" >&2
  adb shell "pidof $PKG || echo 'process gone'" >&2
  adb logcat -d -s lmkd ActivityManager:I 2>/dev/null | grep -i "kill\|$PKG" | tail -20 > "$OUT/raw/logcat-kill.txt" || true
  exit 2
fi
ensure_device
adb pull "$(adb shell "ls $DEVDIR/result-*.json" | tr -d '\r' | head -1)" "$OUT/result.json" >/dev/null
adb logcat -d -s lmkd:V 2>/dev/null | tail -20 > "$OUT/raw/lmkd.txt" || true
python3 -I "$ROOT/scripts/check-executions.py" "$OUT/result.json" && { echo "saved $OUT"; exit 0; } || [ $? -eq 3 ] || exit 5
python3 - "$OUT/result.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
gb = lambda b: f"{b/1e9:.2f} GB"
print(f"{r['device']} Android {r['android']}: prove {r['prove_ms']} ms, verify {r['verify_ms']} ms, "
      f"VmHWM {gb(r['vm_hwm'])}, avail {gb(r['avail_at_start'])} -> {gb(r['avail_at_end'])}, "
      f"stock hash: {r['stock_hash']}, thermal {r['thermal_at_end']}, "
      f"PIE {r.get('fixture')} from {r.get('pie_source', '?')}, proof sha256 {r['proof_sha256'][:16]}" + (f", ERROR {r['error']}" if 'error' in r else ''))
PY
echo "saved $OUT"
