# Android measurement app (ProverSpike)

A one-screen Compose app with a foreground service that proves the STRK20 transfer fixture inside
the app's own process, through the UniFFI Kotlin bindings, sampling `/proc/self/status`,
`ActivityManager.MemoryInfo` and the thermal status every second, verifies on the device and
writes `result.json` to the app's external files dir. It is the app-process counterpart of
`scripts/run-android-spike.sh` (which runs a binary from `adb shell`, outside any app limit).

Why: a binary under `adb shell` has `oom_score_adj` -1000 and no app accounting. A real app is
what lmkd kills first when memory is short, so the 2.75 GB figure had to be confirmed from inside
an app process with a foreground service, the way Kamui's keychain app or Chipi would run it.

## Build

The Gradle set is Bramble's (AGP 9.1.1, Kotlin Compose plugin 2.2.10, Gradle 9.3.1, compileSdk 37,
minSdk 28, JNA 5.19.1). Tooling used here without Android Studio: Temurin JDK 21 and Gradle 9.3.1
unpacked under `~/dev/snip36-deps/jvm`, the SDK command line tools cask with
`platforms/android-37.0` and `build-tools/37.0.0`.

1. `scripts/build-android-lib.sh`: `out/android/jniLibs` and `out/android/kotlin`, which the app
   reads directly (no copy). Then `scripts/build-android-executor.sh` for `out/android-executor`,
   the executor library, after `scripts/prepare-executor.sh` ([`docs/executor.md`](../docs/executor.md)).
2. `cd android/ProverSpike && printf 'sdk.dir=/opt/homebrew/share/android-commandlinetools\n' > local.properties`
3. `SNIP36_FIXTURE=/path/to/strk20-transfer.pie.zip ./gradlew assembleRelease` (the fixture goes
   into the APK's assets at build time; it is never committed). The release build is signed with
   the debug key: it is a measurement tool.

## Run

`scripts/run-android-app.sh NAME [THREADS] [EXACT] [VARIANT] [FIXTURE]` installs the APK, launches the
activity with `--ez autostart true` (the proof starts without tapping), samples the system while
it runs, pulls `result.json` into `results/NAME/` and prints one line. Unlock the phone first; the
activity keeps the screen on. `SNIP36_CAPTURE=balance` starts from a recorded transaction instead
of a PIE: the executor library makes the PIE on the phone, `SNIP36_EXECUTIONS` times, and
`SNIP36_PROVE=false` stops there. Hashes are compared with `executor/pins.json`.

`result.json` fields: device, Android, library version, threads, exact pool, `totalMem`,
`availMem` at start and end, lmk `threshold`, `memoryClass` / `largeMemoryClass` (Java heap, for
context), PIE steps, precomputes / prove / verify ms, proof length and sha256, `stock_hash`
(compared with `pins.json`), `VmHWM`, thermal status at the end, and one sample per second
(`rss`, `hwm`, `avail`, `lowMemory`, thermal, `oom_score_adj`).
