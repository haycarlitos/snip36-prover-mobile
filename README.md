# snip36-prover-mobile

[![CI](https://github.com/haycarlitos/snip36-prover-mobile/actions/workflows/ci.yml/badge.svg)](https://github.com/haycarlitos/snip36-prover-mobile/actions/workflows/ci.yml)

The SNIP-36 recursive prover (Stwo, StarkWare's `privacy-prove` crate) as an in-process library
for phones, with UniFFI bindings for Kotlin and Swift. It proves a Cairo PIE on
`aarch64-linux-android` and `aarch64-apple-ios` and returns the proof bytes and the output
preimage. No child processes, no Python, no network. The proofs are byte-identical to the stock
StarkWare prover's, so nothing downstream (relay, verifier, contracts) has to change.

The host application owns every secret. This library never sees a JWT, a pepper or a key; it is
handed a PIE and gives back a proof.

A second library, [`executor/`](docs/executor.md), makes that PIE: it runs a signed transaction
through the virtual OS in the same process, so a host can go from transaction to proof on the
phone. Unreleased; it does not fetch the state itself yet.

## Who it is for

Any Starknet wallet that makes SNIP-36 proofs and wants to make them on the user's phone instead of
on a computer or a remote prover:

- [Kamui](https://github.com/starknet-innovation/kamui): creating an account or adding a phone
  through Google needs the `prove_jwt` proof, which a desktop browser makes and, since prover
  v2.1.0 (2026-12-25), Chrome on an Android phone with 8 GB; iPhones and iPads are not offered it
  ([kamui#44](https://github.com/starknet-innovation/kamui/issues/44)). This repository is step 3
  of that issue.
- Bramble and other wallets that do STRK20 privacy transfers and currently prove remotely.
- Chipi's private mode (STRK20).

## Status

A measurement spike that grew a library. Measured on real devices (below); not reviewed, not
audited, API not frozen. Treat `0.2.0` as the version of a prototype. What is missing before
anyone ships it is listed under [Roadmap](#roadmap).

## Results

Public STRK20 transfer fixture unless the row says login or transaction, same recursive circuit as the login proof, proving revision
`9ec459a7` (SHARP 8.0.2 RC1, the circuit Sepolia and mainnet accept since 2026-12-22/23) plus the
low-memory V2 patch; the rows marked packed traces also have the browser prover's v2.2.0 memory
work, which the library builds on since 2026-12-25. Every finished proof hashes to the stock value and verifies on the device.
Details and every result file: [`results/README.md`](results/README.md).

| Device | How | Prove | Peak memory | Per-app limit | Killed? |
|---|---|---|---|---|---|
| Pixel 7a, 8 GB (Kamui's step 1b, for comparison) | Chrome, Wasm, prover v1.1.2 | 451 s | 3.69 GB | | no |
| Galaxy S24 Ultra, 12 GB, Android 17 | Compose app, foreground service | 36 to 38 s charging, 44 to 49 s on battery | 2.88 GB resident (exact pool), 4.2 to 4.5 GB (stock pool) | no low-memory callback | no |
| Galaxy S24 Ultra, packed traces | same app, on battery | 42 to 43 s (34 to 35 s without, same session) | 2.13 to 2.16 GB resident | | no |
| iPad Air 5 (M1), 8 GB, iPadOS 26.5 | SwiftUI app, free Personal Team | 21 to 26 s all cores, 47 s at 2 threads, 84 s at 1 | 3.5 to 3.8 GB footprint; 3.35 GB at 2 threads, 2.97 GB at 1 | 5.36 GB default, 8.58 GB with `increased-memory-limit` | no |
| iPad Air 5, packed traces | same app | 24.5 and 24.8 s all cores, 98 s at 1 thread | 1.62 to 1.74 GB; 1.50 GB at 1 thread | | no |
| iPhone 12 (A14), 4 GB, iOS 26.2 | same app, 1 thread | killed at 41 s | 2.1 GB before the kill | 2.19 GB default, 2.46 GB with the entitlement | yes, Jetsam `per-process-limit` |
| iPhone 12, packed traces | same app, no entitlement | 46 s all cores (45 to 61 s over five back to back), 108 to 121 s at 1 thread | 1.27 GB, 1.2 GB at 1 thread | 2.19 GB default | no |
| **Kamui's login (`prove_jwt`)**, iPhone 12 | same app, no entitlement, packed traces | 60 and 67 s all cores | 1.34 GB | 2.18 GB available at start, default limit | no |
| Kamui's login, iPad Air 5 | same app, packed traces | 26 and 28 s all cores | 1.70 to 1.79 GB | | no |
| Kamui's login, Galaxy S24 Ultra | same app, packed traces, on battery | 47 to 51 s, 61 s on the first run | 2.11 to 2.20 GB | | no |
| **From a transaction**, iPhone 12 | same app plus the executor library, recorded Sepolia transaction | 43.8 and 52.4 s, execution included | 1.34 and 1.34 GB | 2.45 GB available at start, with the entitlement | no |
| From a transaction, iPad Air 5 | same | 23.7 and 27.6 s | 1.62 and 1.61 GB | | no |
| From a transaction, Galaxy S24 Ultra | same | 38.1 and 38.3 s | 2.17 and 2.20 GB | | no |
| **From a transaction**, iPhone 12 | same app, a STRK20 transfer on mainnet whose proof mainnet accepted | 46.9 and 49.6 s, execution included | 1.35 and 1.36 GB | 2.45 GB available at start, with the entitlement | no |
| From a transaction, iPad Air 5 | same transfer | 25.7 and 26.0 s | 1.92 and 1.79 GB | | no |
| From a transaction, Galaxy S24 Ultra | same transfer | 44.2 and 45.0 s | 2.17 and 2.17 GB | | no |
| Mac M3 Pro, 18 GB (reference) | same library through the Kotlin and Swift bindings | 12.8 s and 13.1 s | | | |

What the numbers say:

- Kamui's own login proof, from two PIEs with an invented login, fits a 4 GB iPhone with 0.8 GB to
  spare, and on all three devices it is byte for byte the proof the browser prover makes.
- Against the browser prover of the first comparison (v1.1.2, 451 s on a Pixel 7a) native is 10
  to 20 times faster. The browser has moved since: v2.3.0 has threads and 32-bit memory, Kamui
  reports about 1.7 GB of Wasm memory for the login proof, 44 to 54 s on a Pixel 11 Pro and 114
  to 160 s on the Pixel 7a, and no measurement on an iPhone. The same devices have not been
  measured with both.
- Memory was the constraint, and it is the per-app limit, not the device. With the browser
  prover's packed traces (v2.2.0), which the native library now builds on, a 4 GB iPhone 12 holds
  the proof at 1.3 GB under its default 2.19 GB limit, where Jetsam killed it before. The iPad's
  peak halves and the Galaxy's falls by a quarter, for 15 to 20% more time on both.
- Fewer threads is the one memory lever on iOS (2.97 GB at 1 thread against 3.5 to 3.8 GB with
  all cores); the exact-size pool is the lever on Android (2.88 against 4.2 to 4.5 GB).
- Heat did not bite within five back-to-back proofs on the iPad (`nominal` throughout, 19% creep).

## How the proofs stay byte-identical

- [`pins.json`](pins.json) names the exact `starkware-libs/proving` revision, the toolchain, the
  SHA-256 of the low-memory V2 patch from `snip-36-prover-backend`, the revision and SHA-256 of
  the browser prover's packed-traces patch (`snip-36-prover-wasm` v2.3.0), and the stock proof
  hashes the phone builds must reproduce. `scripts/prepare-sources.sh` refuses a patch whose hash differs.
- [`patches/proving/`](patches/proving/README.md) holds the two patches of this repository on top
  of that: `madvise` and `malloc_trim` compiled for `target_os = "android"` (the backend's patch
  only covered `linux`), and an exact-size column pool behind a runtime switch. Neither
  changes a proof byte; the browser prover shipped the same pool change as v2.0.1
  (snip-36-prover-wasm#48).
- Every run in `results/` records the proof's SHA-256 next to the stock one.

## Quickstart

Needs git, python3 (3.11 or later) and rustup; the scripts install the pinned nightly (`rust-toolchain.toml`).

```sh
# 1. The prover sources at the pin, patched (build/proving)
scripts/prepare-sources.sh

# 2. Prove a public fixture on this machine with the library API and compare with pins.json
#    (fixtures: snip-36-prover-backend, vendor/low-memory-prover/check/fixtures)
cargo run --release -p snip36-prover-core --example prove_fixture -- /path/to/strk20-transfer.pie.zip

# 3. Android: libsnip36_prover.so (arm64-v8a, 16 KB pages) and the Kotlin bindings in out/android
#    Needs cargo-ndk 4.x and ANDROID_NDK_HOME
scripts/build-android-lib.sh

# 4. iOS: Snip36ProverFFI.xcframework and the Swift bindings in out/ios
#    Needs a full Xcode
scripts/build-ios-lib.sh

# 5. The bindings end to end on the Mac, without a device (JVM with JNA; swiftc)
scripts/smoke-kotlin.sh /path/to/strk20-transfer.pie.zip <stock sha256 from pins.json>
scripts/smoke-swift.sh  /path/to/strk20-transfer.pie.zip <stock sha256 from pins.json>
```

The executor has its own steps and needs Python 3.10 to build: [`docs/executor.md`](docs/executor.md).

Measuring on a phone: [`android/README.md`](android/README.md) and
[`ios/README.md`](ios/README.md) build the two measurement apps; `scripts/run-android-app.sh` and
`scripts/run-ios-app.sh` install them, start a proof with the thread count and pool as arguments,
and pull `result.json` into `results/NAME/`. `SNIP36_PIE=/path/to/some.pie.zip` pushes any PIE to
the device and proves that instead of the bundled fixture ([`docs/prove-jwt-pie.md`](docs/prove-jwt-pie.md)).

## API

Rust (`crates/snip36-prover-core`):

```rust
let _pre = snip36_prover_core::prepare()?;                // circuit precomputes, once per process (prove_pie also does this on first use)
let r = snip36_prover_core::prove_pie(&pie_zip, &ProveOptions { threads: Some(2), exact_pool: true, ..Default::default() })?;
snip36_prover_core::verify(&r.proof, &r.output_preimage)?;
r.header();                                               // the 35-byte circuit header the relay matches
```

Kotlin (`org.snip36.prover`) and Swift (`Snip36Prover`), generated by UniFFI from
`crates/snip36-prover-ffi`: `prepare()`, `provePie(pieZip, options)`, `verify(proof, outputPreimage)`,
`header(proof)`, `headerLen()`, `peakRssBytes()`, `availableMemoryBytes()` (iOS:
`os_proc_available_memory`), `version()`. The proof runs on its own thread with a 64 MiB stack;
never call it from the main thread.

## Layout

| Path | What |
|---|---|
| `crates/snip36-prover-core` | the library; `examples/prove_fixture.rs` |
| `crates/snip36-prover-ffi` | the UniFFI surface (cdylib for Android, staticlib for iOS) and the `uniffi-bindgen` binary |
| `executor/` | the executor library, a workspace of its own; `pins.json` with the expected PIE hashes; `examples/execute_capture.rs` |
| `tools/strk20-capture/` | records transactions of the STRK20 pool on mainnet for the executor; what it records stays private |
| `scripts/` | source preparation, Android and iOS library builds, JVM and Swift smoke tests, app runners, the `adb shell` spike |
| `android/ProverSpike`, `ios/ProverSpike` | the measurement apps (Compose with a foreground service; SwiftUI with per-second `progress.json`) |
| `spike/spike_phone.rs` | the measurement binary: counting allocator, RSS sampling, large-stack proving thread |
| `patches/proving/` | the two patches and the measurements that justify them |
| `patches/sequencer/` | four patches that build the browser's executor natively |
| `tests/` | Kotlin and Swift smoke tests, the Android C load check |
| `tools/memhog` | a touched-memory hog for pressure runs |
| `docs/` | the measurement protocol, the kamui#44 write-up, the `prove_jwt` PIE route |
| `results/` | one directory per run: `result.json`, logs, system samples |

## Roadmap

- A 6 GB iPhone in Safari: the threaded browser prover finishes on an 8 GB iPad (45 to 49 s, twice the native time) and is lost on the 4 GB iPhone 12, on iOS 26.2 and 27.3.1 alike.
- A 6 GB and an 8 GB iPhone.
- CI: build for both targets on every push and gate on the stock proof hash, as
  `starknet-innovation/proving`'s release gate does.
- Prebuilt artifacts per release (`.so`, XCFramework, bindings) once the API is frozen.
- The executor: fetching the state a transaction reads with few round trips, as the browser
  pipeline does; then a real login from transaction to proof on a phone.
- Where the repository should live: here for now, `starknet-innovation` if the Foundation wants it.

## Contributing and security

See [CONTRIBUTING.md](CONTRIBUTING.md). This code is not audited; please report anything that
could make a proof wrong or leak a host's data as described in [SECURITY.md](SECURITY.md).

## License

Apache-2.0, like the Kamui and snip-36-prover repositories.
