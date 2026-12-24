# snip36-prover-mobile

The SNIP-36 recursive prover (Stwo, StarkWare's `privacy-prove` crate) built as an in-process
library for phones: `aarch64-linux-android` and `aarch64-apple-ios`. No child processes, no Python,
no network. The host application owns every secret; this library proves a Cairo PIE and returns the
proof bytes and the output preimage.

Status: measurement spike for starknet-innovation/kamui#44 (step 3) plus the first cut of the
library crate. Nothing here is reviewed or audited.

## Results so far (details in `results/README.md`)

Galaxy S24 Ultra (12 GB, Android 17), native binary, STRK20 transfer fixture: proof in 44 to 49 s
with the screen on (60 s in Doze), byte-identical to the stock StarkWare prover and verified on the
device. Resident peak 3.66 GB with the stock column pool, **2.75 GB with the exact-size pool**
(`patches/proving/0002`). The library crate reproduces the stock hash on the Mac and on the phone.
Inside a real app process (Compose app with a foreground service, UniFFI Kotlin bindings) the
exact pool holds at 2.88 GB while the stock pool climbs to 4.2 to 4.5 GB; 36 to 38 s charging,
44 to 49 s on battery.

iPad Air 5 (M1, 8 GB, iPadOS 26.5), SwiftUI app with the UniFFI Swift bindings, signed with a free
Personal Team: **proof in 21 to 26 s with all cores, footprint peak 3.5 to 3.8 GB**, byte-identical
and verified on the device. The per-app limit is 5.36 GB by default and 8.58 GB with the
`increased-memory-limit` entitlement, which the free team is granted. On iOS the exact pool
changes little (3.5 to 3.7 against 3.7 to 3.8 GB); the thread count is the memory lever: 2 threads
3.35 GB in 47 s, 1 thread 2.97 GB in 84 s. The iPhone 15 (6 GB) is still to be measured.

## Layout

- `crates/snip36-prover-core`: the library. `prepare()`, `prove_pie(pie_zip, &ProveOptions)`,
  `verify(proof, output_preimage)`, `ProofResult::header()` (the 35-byte circuit header the relay
  matches). Proves on its own thread with a 64 MiB stack; exact-size pool on by default.
  `examples/prove_fixture.rs` proves a PIE and prints the proof hash.
- `crates/snip36-prover-ffi`: the UniFFI surface (`uniffi` 0.31.2, the version Bramble's mobile
  apps carry). Kotlin package `org.snip36.prover`, Swift module `Snip36Prover`: `prepare()`,
  `provePie(pieZip, options)`, `verify(proof, outputPreimage)`, `header(proof)`, `headerLen()`,
  `peakRssBytes()`, `availableMemoryBytes()` (iOS: `os_proc_available_memory`), `version()`.
  Builds as cdylib (Android, JNA) and staticlib (iOS XCFramework).
- `scripts/build-android-lib.sh`: `out/android/jniLibs/<abi>/libsnip36_prover.so` plus the Kotlin
  bindings, with the 16 KB page alignment and `uniffi_*` symbol checks. `scripts/build-ios-lib.sh`:
  `out/ios/Snip36ProverFFI.xcframework` plus the Swift bindings (needs a full Xcode).
- `scripts/smoke-kotlin.sh`, `scripts/smoke-swift.sh`: prove the fixture through the generated
  bindings on the Mac (JVM with JNA; swiftc from Xcode) and compare the proof hash with
  `pins.json`. `tests/kotlin/Smoke.kt`, `tests/swift/main.swift`. Both pass with the stock hash
  (Kotlin 12.8 s, Swift 13.1 s on the M3 Pro).
- `scripts/run-android-app.sh`, `scripts/run-ios-app.sh`: launch the measurement apps on a connected
  phone from the Mac with threads and pool as arguments, pull `result.json` into `results/NAME/`.
  With `SNIP36_PIE=/path/to/some.pie.zip` they push that PIE to the device and the app proves it
  instead of the bundled fixture (`docs/prove-jwt-pie.md`); validated on both phones with the
  transfer fixture pushed under another name (`*-app-transfer-external-pie` in `results/`).
- `scripts/android-load-check.sh`: pushes the `.so` to the connected device and loads it from a
  plain C process through the UniFFI C ABI (`tests/android/load_check.c`). Passes on the Galaxy.
- `ios/ProverSpike`: the iOS measurement app (SwiftUI, XcodeGen spec), measured on the iPad Air 5 and the iPhone 12 (killed there); see `ios/README.md`.
- `android/ProverSpike`: the Android measurement app (Compose, foreground service), see
  `android/README.md`; `scripts/run-android-app.sh` installs it, starts a proof and pulls the result.
- `patches/proving/`: our patches on top of the backend's low-memory patch, with the measurements
  that justify each (`README.md` there).
- `build-bin/`: the binaries measured in `results/` (not committed).
- `tools/memhog`: a touched-memory hog for pressure runs.
- `pins.json`: the exact `starkware-libs/proving` revision, the byte-identical low-memory patch from
  `snip-36-prover-backend`, and the stock proof hashes the phone builds must reproduce.
- `spike/spike_phone.rs`: the measurement binary (precomputes, prove, verify) with a counting
  allocator, RSS sampling and a large-stack proving thread.
- `scripts/prepare-sources.sh`: clones proving at the pin, applies the patch, adds the spike.
- `scripts/build-android.sh`, `scripts/run-android-spike.sh`: cross-build with cargo-ndk and run
  from `adb shell` in `/data/local/tmp`, sampling the phone's memory and thermal state.
- `results/`: one directory per run with `result.json`, the log and the system samples.

## Why a PIE and not the transaction

The spike measures the prover alone. The virtual OS executor (the part that turns a transaction into
a PIE) is a later phase: the browser prover already carries an in-process port of it
(`snip-36-prover-wasm/patches/executor/crates/browser_virtual_os`).
