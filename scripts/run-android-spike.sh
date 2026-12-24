#!/usr/bin/env bash
# Runs the spike on a connected Android phone from adb shell (no app), sampling the phone's memory
# and thermal state from the Mac while it runs, and pulls the results.
#
#   scripts/run-android-spike.sh MODE RUN_NAME [PIE_ZIP] [THREADS]
#     MODE: precomputes | prove
#     RUN_NAME: results/<RUN_NAME>/ is created
#     PIE_ZIP: path to a .pie.zip (prove only); default: the backend's strk20-transfer fixture
#     THREADS: rayon threads (default: all cores)
#
# Env: BUILD_DIR (default build), EXPECTED (output preimage JSON; "-" accepts any; default: an
# empty list, which only warns), SAMPLE_S (system sampling period, default 3).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODE="${1:?mode}"; RUN="${2:?run name}"
BUILD="${BUILD_DIR:-$ROOT/build}"
PIE="${3:-$BUILD/backend/vendor/low-memory-prover/check/fixtures/strk20-transfer.pie.zip}"
THREADS="${4:-}"
SAMPLE_S="${SAMPLE_S:-3}"
BIN="${SPIKE_BIN:-$BUILD/proving/target-android/aarch64-linux-android/phone/examples/spike_phone}"
# SPIKE_ENV: extra "K=V K=V" for the binary (SPIKE_DECAY, SPIKE_PURGE, SPIKE_VARIANT, ...).
# SPIKE_TASKSET: CPU mask for taskset (for example fc = cores 2-7, the big cores of an 8 Gen 3).
EXTRA_ENV="${SPIKE_ENV:-}"
PREFIX=""; [ -n "${SPIKE_TASKSET:-}" ] && PREFIX="taskset $SPIKE_TASKSET"
OUT="$ROOT/results/$RUN"
DEV=/data/local/tmp/snip36
mkdir -p "$OUT/raw"

adb get-state >/dev/null 2>&1 || { echo "no Android device over adb (enable USB debugging and accept the prompt)" >&2; exit 1; }
adb shell mkdir -p "$DEV/out" >/dev/null
adb push "$BIN" "$DEV/spike_phone" >/dev/null
adb shell chmod 755 "$DEV/spike_phone"
if [ "$MODE" = prove ]; then
  adb push "$PIE" "$DEV/input.pie.zip" >/dev/null
  if [ -n "${EXPECTED:-}" ] && [ "$EXPECTED" != "-" ]; then adb push "$EXPECTED" "$DEV/expected.json" >/dev/null
  else echo '[]' | adb shell "cat > $DEV/expected.json"; fi
fi

# Device facts.
{
  echo "model: $(adb shell getprop ro.product.model | tr -d '\r')"
  echo "android: $(adb shell getprop ro.build.version.release | tr -d '\r') (SDK $(adb shell getprop ro.build.version.sdk | tr -d '\r'))"
  echo "soc: $(adb shell getprop ro.soc.model | tr -d '\r') $(adb shell getprop ro.hardware | tr -d '\r')"
  echo "memtotal_kb: $(adb shell grep MemTotal /proc/meminfo | awk '{print $2}')"
  echo "memavailable_kb_start: $(adb shell grep MemAvailable /proc/meminfo | awk '{print $2}')"
  echo "page_size: $(adb shell getconf PAGE_SIZE | tr -d '\r')"
  echo "cores: $(adb shell cat /sys/devices/system/cpu/present | tr -d '\r')"
  echo "battery_temp_start: $(adb shell dumpsys battery | grep -m1 ' temperature' | tr -d '\r')"
  echo "started: $(date -u +%FT%TZ)"
} | tee "$OUT/device.txt"

# System sampler from the Mac: MemAvailable, thermal status, battery temperature, and the spike's own RSS.
(
  while true; do
    t=$(date +%s)
    ma=$(adb shell grep MemAvailable /proc/meminfo 2>/dev/null | awk '{print $2}')
    th=$(adb shell dumpsys thermalservice 2>/dev/null | grep -m1 -E 'Thermal Status|mStatus' | tr -d '\r' | sed 's/^ *//')
    bt=$(adb shell dumpsys battery 2>/dev/null | grep -m1 ' temperature' | awk '{print $2}' | tr -d '\r')
    rss=$(adb shell "ps -A -o RSS,NAME | grep spike_phone" 2>/dev/null | awk '{s+=$1} END {print s+0}')
    wk=$(adb shell dumpsys power 2>/dev/null | grep -m1 'mWakefulness=' | tr -d '\r' | sed 's/.*=//')
    f7=$(adb shell cat /sys/devices/system/cpu/cpu7/cpufreq/scaling_cur_freq 2>/dev/null | tr -d '\r')
    echo "$t mem_available_kb=$ma spike_rss_kb=$rss battery_temp=$bt wake=$wk cpu7_khz=$f7 $th"
    sleep "$SAMPLE_S"
  done
) > "$OUT/raw/system-samples.txt" 2>&1 &
SAMPLER=$!
trap 'kill $SAMPLER 2>/dev/null || true' EXIT

set +e
echo "binary: $BIN" | tee -a "$OUT/device.txt"
echo "env: SPIKE_THREADS=${THREADS} $EXTRA_ENV taskset=${SPIKE_TASKSET:-}" | tee -a "$OUT/device.txt"
if [ "$MODE" = prove ]; then
  adb shell "cd $DEV && TMPDIR=$DEV SPIKE_THREADS=${THREADS} $EXTRA_ENV $PREFIX ./spike_phone prove input.pie.zip expected.json out" 2>&1 | tee "$OUT/raw/spike.log"
else
  adb shell "cd $DEV && TMPDIR=$DEV SPIKE_THREADS=${THREADS} $EXTRA_ENV $PREFIX ./spike_phone precomputes out" 2>&1 | tee "$OUT/raw/spike.log"
fi
status=${PIPESTATUS[0]}
set -e
kill $SAMPLER 2>/dev/null || true
echo "exit: $status" | tee -a "$OUT/device.txt"
echo "battery_temp_end: $(adb shell dumpsys battery | grep -m1 ' temperature' | tr -d '\r')" | tee -a "$OUT/device.txt"
echo "ended: $(date -u +%FT%TZ)" | tee -a "$OUT/device.txt"

adb pull "$DEV/out/result.json" "$OUT/result.json" >/dev/null 2>&1 || echo "no result.json (killed before it finished?)"
if [ "$MODE" = prove ]; then
  adb pull "$DEV/out/proof.bin" "$OUT/proof.bin" >/dev/null 2>&1 && \
    shasum -a 256 "$OUT/proof.bin" | tee "$OUT/proof.sha256"
  adb pull "$DEV/out/output_preimage.json" "$OUT/output_preimage.json" >/dev/null 2>&1 || true
fi
adb shell rm -rf "$DEV/out" >/dev/null
echo "results in $OUT"
