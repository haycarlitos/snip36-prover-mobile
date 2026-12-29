# Results

Every row: `spike_phone prove` on the backend's public STRK20 fixtures, proving revision
`9ec459a7` with the backend's low-memory V2 patch, profile `phone` (thin LTO). "heap" is the
requested Rust heap peak from the counting allocator (includes reserved, untouched column-pool
capacity); "rss" is the resident peak the OS reports (what a phone's memory killer sees).

## Mac, Apple M3 Pro (12 cores, 18 GB), macOS 14.8.8, 2026-12-22

| fixture | threads | prove s | heap GB | rss GB | proof bytes | sha256 = stock V2 |
|---|---|---|---|---|---|---|
| strk20-transfer | 12 | 13.6 | 3.63 | 3.65 | 278,074 | yes (d351c50e...) |
| strk20-transfer | 4 | 21.2 | 3.59 | 4.22 | 278,074 | yes |
| strk20-transfer | 2 | 37.6 | 3.59 | 3.56 | 278,074 | yes |
| strk20-transfer | 1 | 72.1 | 3.59 | 2.73 | 278,074 | yes |
| strk20-withdraw | 12 | 13.3 | 3.64 | 3.29 | 278,144 | yes (57c1523a...) |

Readings:

- All five proofs are byte-identical to the stock V2 prover and pass `verify_recursive_circuit`
  (45 ms). The native build changes nothing in the proof.
- Precomputes are lazy (`LazyLock`), so `precomputes_ms` is 29 ms and their cost lands inside
  `prove_ms`.
- The requested heap peak does not move with the thread count (3.59 to 3.64 GB): the peak is a
  serial structure, not per-thread buffers. Fewer threads buy time, not memory, on this port.
- Resident memory varies with run and thread count because the column pool reserves capacity
  whose pages are never touched (see `wasm-pool.patch` in the browser port: "the capacity is only
  reserved, its pages are not touched before they are used"), and macOS compresses idle pages.
  On a phone the figure that matters is resident (VmHWM on Android, phys_footprint on iOS), so the
  single-thread 2.73 GB is the encouraging number and the 4-thread 4.22 GB the worrying one; both
  need confirming on the device, where the sampler records VmHWM directly.
- Proof header `0204006052890aec...` is `V2_HEADER_9EC459A7`, the circuit Kamui's relay accepts
  since PR #188.


## Mac, same machine, patched build (madvise + exact-pool knob), 2026-12-23

| fixture | threads | variant | prove s | heap GB | rss GB | sha256 = stock |
|---|---|---|---|---|---|---|
| strk20-transfer | 12 | base | 14.1 | 3.60 | 2.43 | yes |
| strk20-transfer | 12 | `STWO_EXACT_POOL=1` | 13.3 | 2.69 | 2.33 | yes |
| strk20-transfer | 12 | library `snip36-prover-core` example (exact pool default) | 12.5 | | | yes |

## Samsung Galaxy S24 Ultra (SM-S928B, Snapdragon 8 Gen 3, 12 GB, Android 17), 2026-12-23

Native `aarch64-linux-android` binary run from `adb shell` over Wi-Fi debugging (no app, so no
per-app limit). "hwm" is `VmHWM` from `/proc/self/status`: the resident peak the kernel saw.
Screen state is recorded because it moves the time by about 30%: with the display off the power
policy caps cpu7 at 2.0 to 2.7 GHz (thermal status stayed 0 all night, battery 30 to 32 C).

### Baseline build (same code as the Mac table above)

| fixture | threads | screen | prove s | hwm GB | avail min GB | sha256 = stock |
|---|---|---|---|---|---|---|
| transfer | 8 | on | 44.3 | 3.66 | 1.71 | yes |
| transfer | 8 | on | 48.7 | 3.66 | 2.70 | yes |
| transfer | 8 | off (Doze) | 59.7, 63.3 | 3.66 | 2.4 | yes |
| transfer | 6 on cores 2-7 | off | 50.7 | 3.65 | 2.33 | yes |
| transfer | 4 | off | 52.0 | 3.65 | 1.91 | yes |
| transfer | 4 on cores 4-7 | off | 81.2 | 3.65 | 2.34 | yes |
| transfer | 2 | off | 85.7 | 3.64 | 1.84 | yes |
| transfer | 1 | off | 157.3 | 3.64 | 2.05 | yes |
| withdraw | 8 | off | 54.3 | 3.66 | 2.07 | yes |

Resident peak does not move with the thread count: the 3.6 GB is live data of a serial phase.

### Memory knobs (all byte-identical to stock)

| variant | threads | prove s | hwm GB | note |
|---|---|---|---|---|
| Bionic `M_DECAY_TIME=0` | 8 | 42.2 | 3.67 | nothing |
| Bionic `M_PURGE` every 2 s | 8 | 52.4 | 3.66 | nothing |
| `madvise` compiled for Android (patch 0001) | 8 | 62.5 | 3.65 | nothing alone |
| same, 1 thread | 1 | 136.4 | 3.63 | nothing |
| **exact-size column pool (patch 0002, `STWO_EXACT_POOL=1`)** | 8 | 50.1 | **2.75** | -0.9 GB |
| exact pool | 4 | 69.3 | 2.74 | |
| exact pool | 1 | 145.8 | 2.72 | |
| exact pool + `M_PURGE` | 8 | 47.8 | 2.75 | purge adds nothing |
| exact pool, withdraw fixture | 8 | 41.0 | 2.75 | |
| library crate `prove_fixture` example (exact pool default) | 8 | 66.6 (Doze) | not sampled | stock hash, verified on device |

The reserve the pool keeps "untouched" is not free on Bionic (likely zero-filled by Scudo when
served from its secondary cache), so the browser port's exact-size pool pays off natively too.
With it the prover needs 2.75 GB resident on the phone, 0.9 GB less than the Pixel 7a run in
Chrome (3.69 GB) and below Mopro's "about 3 GB per app" line for iPhone 15 Pro / Pixel 6 Pro.

### Time: SoC-tuned code (same bytes), paired runs in the same screen state (Doze)

| build | prove s (2 runs) | hwm GB |
|---|---|---|
| generic `aarch64-linux-android` (NEON), exact pool | 53.9, 58.9 | 2.75 |
| `-C target-cpu=cortex-x4` minus SVE/SVE2/MTE, exact pool | 44.0, 48.4 | 2.75 |

About 17% faster from instruction selection alone; plain `cortex-x4` SIGILLs (the 8 Gen 3 has no
SVE). A library would ship the generic build and could add a runtime-dispatched tuned path later.

### Pressure runs (a second process holding touched memory)

| hog | variant | prove s | hwm GB | avail min GB | outcome |
|---|---|---|---|---|---|
| 1 GB | base | 56.6 | 3.65 | 1.57 | finished |
| 2 GB | base | 56.3 | 3.65 | 1.09 | finished |
| 3 GB | base | 58.0 | 3.65 | 1.13 | finished |
| 2 GB | exact pool | 52.9 | 2.74 | 1.83 | finished |
| 3 GB | exact pool | 56.9 | 2.75 | 1.32 | finished |

Not conclusive as a simulation of a smaller phone: the S24 Ultra has 12 GB of zram and swaps
the hog out instead of killing anything. An 8 GB or 6 GB device has to be measured directly.

Comparison: the browser prover (v2.0.1, single Worker) reports 3.34 GB of Wasm memory on these
fixtures; the Pixel 7a made Kamui's `prove_jwt` with 3.69 GB peak allocation in 364 s of proving.

## Bindings (2026-12-23)

| path | where | result |
|---|---|---|
| Kotlin bindings (`org.snip36.prover`) on the JVM, Mac M3 Pro, all threads, exact pool | `scripts/smoke-kotlin.sh` | stock hash, verified, prove 12.8 s (Rust example 12.5 s) |
| Android `.so` (arm64-v8a, API 28) loaded from a C process on the Galaxy S24 Ultra | `scripts/android-load-check.sh` | loads, UniFFI contract 30, header 35, needs only libc/libm/libdl |
| Swift bindings on macOS | `scripts/smoke-swift.sh` | blocked: CLT 16.2 compiler rejects its own SDK; runs after Xcode |

Bug found by the Kotlin test and fixed in `snip36-prover-core`: `prepare()` before `prove_pie()`
left rayon's global pool initialised with defaults, so `prove_pie` failed with "The global thread
pool has already been initialized". The core now builds a pool per call (`use_current_thread`,
16 MiB workers, the 64 MiB proving thread joins it); thread count is per call and nothing touches
the global pool.

## Inside an app process (Galaxy S24 Ultra, 2026-12-23)

`android/ProverSpike` (Compose app, foreground service, UniFFI Kotlin bindings), launched with
`scripts/run-android-app.sh`, screen on, phone charging, Doze disabled. `oom_score_adj` stayed 0
(foreground) in every run; `lowMemory` never flagged; thermal status 1 to 2 (light to moderate).
Every proof byte-identical to the stock prover and verified on the device.

| run | threads | pool | prove | VmHWM | min MemAvailable during run |
|---|---|---|---|---|---|
| Tall-exact | 8 | exact | 49.0 s | 2.88 GB | 2.40 GB |
| Tall-exact-2 | 8 | exact | 37.8 s | 2.88 GB | 2.63 GB |
| Tall-exact-3 | 8 | exact | 36.3 s | 2.88 GB | 2.21 GB |
| Tall-exact-4 | 8 | exact | 36.9 s | 2.88 GB | 2.18 GB |
| T4-exact | 4 | exact | 53.9 s | 2.87 GB | 2.66 GB |
| Tall-base | 8 | stock | 46.2 s | 4.25 GB | 2.06 GB |
| Tall-base-2 | 8 | stock | 44.0 s | 4.50 GB | 2.11 GB |
| Tall-base-3 | 8 | stock | 44.6 s | 4.22 GB | 1.73 GB |

Findings:

- The exact-size pool costs the app process 2.88 GB resident (2.75 GB from `adb shell` plus the
  ART runtime and Compose). It is stable to the hundredth across five runs.
- The stock pool inside an app costs **4.2 to 4.5 GB**, against 3.66 GB from `adb shell`: the
  reserved-but-untouched capacity is even less free in an app process than in a shell process.
  The exact pool is therefore not an optimisation but the difference between a prover that fits a
  phone app and one that does not.
- Charging changes the clocks: 36 to 38 s with the charger connected against 44 to 49 s on
  battery with the screen on, same build. The first run of each session is slower (cold caches,
  the JIT of the app itself).
- 4 threads: same memory, 46% more time, as from the shell.

## Inside an app process (iPad Air 5th gen, iPadOS 26.5, 2026-12-23)

`ios/ProverSpike` (SwiftUI, UniFFI Swift bindings compiled into the app, XCFramework from
`scripts/build-ios-lib.sh`), signed with a free Personal Team, launched from the Mac with
`scripts/run-ios-app.sh` (devicectl), screen on, iPad on the Mac's USB-C cable. iPad13,16, Apple M1
(4 performance + 4 efficiency cores), 8 GB. Every proof byte-identical to the stock prover
(`d351c50e...`) and verified on the device in 55 to 110 ms. No run was killed; thermal state
stayed `nominal` for the first runs and `fair` (one step up) once runs were back to back.

| run | threads | pool | entitlement | available at start | prove | footprint peak |
|---|---|---|---|---|---|---|
| Tall-exact | all | exact | yes | 8.58 GB | 21.6 s | 3.64 GB |
| Tall-exact-2 | all | exact | yes | 8.58 GB | 20.7 s | 3.60 GB |
| Tall-exact-3 | all | exact | yes | 8.58 GB | 23.1 s | 3.71 GB |
| Tall-exact-4 | all | exact | yes | 8.58 GB | 23.8 s | 3.61 GB |
| Tall-exact-5 | all | exact | yes | 8.58 GB | 24.8 s | 3.47 GB |
| Tall-exact-6 | all | exact | yes | 8.58 GB | 24.2 s | 3.70 GB |
| Tall-exact-8 | all | exact | yes | 8.58 GB | 26.0 s | 3.51 GB |
| Tall-base | all | stock | yes | 8.58 GB | 22.5 s | 3.80 GB |
| Tall-base-2 | all | stock | yes | 8.58 GB | 24.2 s | 3.71 GB |
| T4-exact | 4 | exact | yes | 8.58 GB | 27.0 s | 3.59 GB |
| T4-base | 4 | stock | yes | 8.58 GB | 26.9 s | 3.75 GB |
| T4-base-2 | 4 | stock | yes | 8.58 GB | 31.9 s | 3.67 GB |
| T2-exact | 2 | exact | yes | 8.58 GB | 46.9 s | 3.35 GB |
| T1-exact | 1 | exact | yes | 8.58 GB | 84.1 s | 2.97 GB |
| Tall-exact-nolimit | all | exact | no | 5.36 GB | 26.3 s | 3.71 GB |
| Tall-base-nolimit | all | stock | no | 5.36 GB | 25.6 s | 3.78 GB |
| Tall-exact-hot1 | all | exact | yes | 8.58 GB | 20.4 s | 3.63 GB |
| Tall-exact-hot2 | all | exact | yes | 8.58 GB | 20.6 s | 3.59 GB |
| Tall-exact-hot3 | all | exact | yes | 8.58 GB | 21.1 s | 3.70 GB |
| Tall-exact-hot4 | all | exact | yes | 8.58 GB | 24.0 s | 3.68 GB |
| Tall-exact-hot5 | all | exact | yes | 8.58 GB | 24.3 s | 3.69 GB |

"available at start" is `os_proc_available_memory()` before proving; "footprint peak" is
`phys_footprint` peak from `task_info(TASK_VM_INFO)`, the figure Jetsam uses. `precomputesMs` is
0 in every row because the library folds the precomputes into the first prove of the process and
the app relaunches for each run, so "prove" includes them (same as the Mac and Android figures).

Findings:

- **The per-app limit on an 8 GB iPad is 5.36 GB by default and 8.58 GB with the
  `increased-memory-limit` entitlement, and a free Personal Team is granted the entitlement**: the
  Xcode-managed profile carries `com.apple.developer.kernel.increased-memory-limit`. The proof
  peaks at 3.5 to 3.8 GB, so it fits either way on this device, with 1.6 GB of headroom without
  the entitlement.
- **The M1 proves in 21 to 26 s with all cores**, against 36 to 49 s on the Galaxy S24 Ultra and
  13 s on the M3 Pro Mac. 4 threads: 27 to 32 s. 2 threads: 47 s. 1 thread: 84 s.
- **The exact-size pool barely matters on iOS**: 3.47 to 3.71 GB exact against 3.71 to 3.80 GB
  stock, where on Android it is 2.88 against 4.2 to 4.5 GB. The footprint is dirty pages; the stock
  pool's reserved-but-untouched capacity never gets dirtied, and iOS libmalloc hands large freed
  blocks back to the kernel at once, so the churn Android keeps resident is not resident here.
  The exact pool stays on (it costs nothing), but on iOS memory is governed by the live data of
  the recursion leg, not by the pool.
- **Fewer threads is the one memory lever**: 1 thread brings the footprint to 2.97 GB at 84 s;
  2 threads 3.35 GB at 47 s. That is the fallback for a 6 GB iPhone if its limit comes out near
  3 GB (Mopro's figure for an iPhone 15 Pro): to be measured on the iPhone 15.
- **Heat does not bite within five back-to-back proofs**: the `hot1` to `hot5` rows are five
  consecutive launches with about 10 s between the end of one proof and the start of the next
  (the time the script needs to copy the result), after the iPad had been idle for hours. Prove
  time crept from 20.4 s to 24.3 s (19%) and `ProcessInfo.thermalState` stayed `nominal` through
  all five; the footprint did not move (3.59 to 3.70 GB). The afternoon series, which mixed
  all-core and 1 to 2 thread runs over a longer stretch, ended several runs at `fair`, also
  without a visible time penalty beyond that creep. The iPad is passively cooled and roomier
  than a phone, so this is the easy case; the Galaxy already showed 36 to 38 s charging against
  44 to 49 s on battery, and an iPhone in a case is the one still to measure.
## A PIE from outside the app (Galaxy S24 Ultra and iPad Air 5, 2026-12-23/24)

The route a `prove_jwt` PIE will take (`docs/prove-jwt-pie.md`): the scripts push a PIE file to the
device and the app proves it instead of the bundled fixture. Validated with the transfer fixture
pushed under the name `external-test.pie.zip`, which is not in either app's bundle:

| run | device | PIE read from | PIE sha256 | prove | verify | peak | proof |
|---|---|---|---|---|---|---|---|
| galaxy-s24u-app-transfer-external-pie | Galaxy, battery, Wi-Fi adb, 2.9 GB available at start | app files dir | `2991773f...` (= the fixture) | 60.7 s | 215 ms | 2.87 GB VmHWM | `d351c50e...` (stock) |
| ipad-air5-app-transfer-external-pie | iPad, all cores, exact pool | Documents | `2991773f...` (= the fixture) | 25.3 s | 63 ms | 3.66 GB footprint | `d351c50e...` (stock) |

Same proof bytes as from the bundled copy, so the file path adds nothing to the measurement. The
Galaxy time is slow because the phone started with 2.9 GB available (other apps open) and on
battery, not because of the pushed file. One trap found on iOS: `devicectl device copy to` with
`--destination Documents` replaces the Documents directory with the file; the destination must be
the full file path (fixed in `scripts/run-ios-app.sh`).

## Inside an app process (iPhone 12, iOS 26.2, 2026-12-24): killed

Same app, same scripts, iPhone13,2 (Apple A14, 4 GB, 3.86 GB reported by `physicalMemory`),
USB cable, screen on, app frontmost. The transfer fixture at its most frugal setting (1 thread,
exact pool), with and without the `increased-memory-limit` entitlement:

| run | threads | pool | entitlement | available at start | killed at | footprint peak before the kill |
|---|---|---|---|---|---|---|
| T1-exact | 1 | exact | yes | 2.45 GB | 41 s, `per-process-limit`, 2.46 GB resident | 2.11 GB at 40 s |
| T1-exact-nolimit | 1 | exact | no | 2.19 GB | 41 s, process gone, no result (no second JetsamEvent report had appeared when we looked) | 2.16 GB at 40 s |

"killed at" comes from the device's `JetsamEvent` report (`devicectl device copy from --domain-type
systemCrashLogs`): `reason: per-process-limit`, `rpages` 150272 pages of 16 KiB, `states:
[active, frontmost]`, kept in `iphone12-app-transfer-T1-exact/jetsam.json` with only the
ProverSpike entry. The app rewrites `Documents/progress.json` every second; both runs stopped at
the 40 s sample with a footprint of 1.8 GB and a peak of 2.1 GB, then crossed the limit in the
next second.

Findings:

- **A 4 GB iPhone cannot hold the proof, even at one thread.** The per-process limit is 2.19 GB
  by default and 2.46 GB with the entitlement (a free Personal Team gets it), against 2.97 GB
  needed by the 1-thread run on the iPad and 3.5 to 3.8 GB with all cores. The kill is the
  per-process limit, not device pressure: `states` says the app was frontmost and active, and
  the device still had free pages.
- **The limit is the whole story for iOS, and the entitlement is worth little on a small phone.**
  Default limit: 2.19 GB on the 3.86 GB iPhone 12 (57% of RAM) and 5.36 GB on the 8.02 GB iPad
  (67%). With `increased-memory-limit`: 2.46 GB on the iPhone 12 (+0.27 GB) against 8.58 GB on
  the iPad (+3.2 GB, above physical RAM). For the 3.0 to 3.8 GB this proof needs, a 6 GB iPhone
  (12 Pro, 13 Pro, 14, 15) is the first candidate, probably only at 1 to 2 threads; 8 GB (15 Pro,
  16, 17) should fit at all cores. Not measured yet: the 6 and 8 GB phones.
- `prove_jwt` needs more than the transfer fixture (3.69 GB in Chrome on the Pixel 7a), so the
  4 GB verdict holds for Kamui's login with margin. (Superseded: with packed traces the iPhone 12
  makes the login proof too, see the last section.)

- The iPad footprint is 0.6 to 0.9 GB above the Android resident size for the same proof and
  pool. Part of it is accounting (phys_footprint counts compressed and IOKit-mapped pages that
  VmHWM does not), part is that the Swift app, Metal/UIKit and the bindings sit in the same
  process. Not investigated further: it fits.

## Profile `panic = "unwind"` and the runtime pool switch (all three devices, 2026-12-24)

The review of PR 2 moved the phone profile from `panic = "abort"` to `unwind` (a prover panic
comes back as `ProverError::Panicked` instead of killing the host app) and replaced the
`STWO_EXACT_POOL` environment variable with `stwo::prover::mempool::set_exact_pool(bool)`, set per
proof. Same libraries rebuilt, same apps, same fixture; all finished proofs are the stock bytes.

| device | setting | abort (earlier runs) | unwind |
|---|---|---|---|
| iPad Air 5, app | all cores, exact pool | 20.4 to 23.1 s, 3.59 to 3.71 GB | 21.8 s and 21.4 s, 3.67 and 3.61 GB |
| Galaxy S24 Ultra, app, screen on | all cores, exact pool | 36.3 to 37.8 s, 2.88 GB | 38.1 s and 38.7 s, 2.88 and 2.89 GB |
| iPhone 12, app | 1 thread, exact pool | killed at 41 s, peak 2.11 GB | killed at 47 s, peak 2.14 GB |

Unwinding costs nothing measurable on the iPad and about 1.5 s (4%) on the Galaxy, inside the
spread of the earlier runs; memory is unchanged. The iPhone 12 dies the same way.

Two Galaxy runs before these (`Tall-exact-unwind` and `-2`: 59.9 s and 68.5 s, same 2.88 GB) were
taken with the phone locked and the screen off. `adb shell dumpsys power` said `Dozing`, the app's
`oom_adj` was 50 instead of 0 (not the foreground app) and `scaling_max_freq` was capped at
2.55 GHz on the prime core (3.40 GHz awake) and about 75% on the others. The morning's
"PIE from outside the app" run (60.7 s) had the same cause. This is the same Doze effect measured
from `adb shell` on 2026-12-23 (54 to 59 s), now seen inside an app: a proof started from a
locked phone takes 1.6 times longer, so a host that proves in the background should expect it,
and the Android script now records `mWakefulness` in `device.txt` and warns when it is not
`Awake`.


## Packed traces from the browser prover (2026-12-25): the iPhone 12 proves

The browser prover's v2.2.0 keeps trace columns and lookup tables packed in as many bits as their
values need and commits traces in batches (`snip-36-prover-wasm`, `patches/prover/threads.patch`,
pinned at v2.3.0 in `pins.json`). The patch is plain Rust, not WebAssembly code, and the native
library builds on the same source tree unchanged. Same fixture, same apps, exact pool; every proof
is the stock bytes, and the withdraw fixture too on the Mac.

Mac M3 Pro, `prove_fixture`, peak memory footprint from `/usr/bin/time -l`, one run each:

| threads | before | with packed traces |
|---|---|---|
| 1 | 64.3 s, 3.89 GB | 77.0 s, 2.71 GB |
| 2 | 34.9 s, 3.97 GB | 40.9 s, 2.41 GB |
| 4 | 19.6 s, 3.93 GB | 22.9 s, 2.78 GB |
| all (12) | 11.7 s, 3.96 GB | 13.9 s, 2.37 GB |

iPhone 12 (A14, 4 GB, iOS 26.2), the app. With the `increased-memory-limit` entitlement 2.45 GB
are available at start, without it 2.19 GB:

| threads | before | with packed traces | peak footprint |
|---|---|---|---|
| 1, entitlement | killed at 41 to 47 s | 107.7, 110.8, 114.5 and 115.7 s | 1.17 to 1.21 GB |
| 2, entitlement | | 79.7 s | 1.18 GB |
| 4, entitlement | | 63.1 s | 1.22 GB |
| all (6), entitlement | | 53.1 s | 1.29 GB |
| all, no entitlement | | 45.9 s | 1.27 GB |
| 1, no entitlement | | 120.7 s | 1.24 GB |
| all, no entitlement, five back to back | | 45.3, 48.9, 60.7, 60.1 and 55.6 s | 1.26 to 1.33 GB |

The phone that Jetsam killed at its limit now finishes with about 0.9 GB to spare under the
default limit, so no entitlement is needed. Thermal state was `nominal` after every single run;
in the five back to back it reached `fair` from the third, the time rose by a third, and nothing
was killed. The peak fell by more on the phone than on the Mac (2.1 GB at the kill against
1.2 GB), which was not looked into.

iPad Air 5 (M1, 8 GB, iPadOS 26.5), the app, entitlement, `nominal` throughout:

| threads | before | with packed traces |
|---|---|---|
| all (8) | 20.4 to 26 s, 3.5 to 3.8 GB | 24.5 and 24.8 s, 1.62 and 1.74 GB |
| 2 | 47 s, 3.35 GB | 52.7 s, 1.52 GB |
| 1 | 84 s, 2.97 GB | 98.3 s, 1.50 GB |

Galaxy S24 Ultra (12 GB, Android 17), the app, all cores, on battery, screen on, over Wi-Fi adb,
the two builds interleaved in one session (2026-12-26):

| build | prove | VmHWM | thermal status at end |
|---|---|---|---|
| before (`pair-old-1`, `-2`) | 34.4 and 35.2 s | 2.89 and 2.88 GB | 0 |
| packed traces (`packed-5`, `-6`, `-7`) | 41.9, 41.8 and 43.2 s | 2.13 to 2.16 GB | 2 |

So on Android the peak falls by a quarter and the proof takes about a fifth longer; the three
packed runs came one after another and ended warmer. Four earlier packed runs the same day
(`packed`, `-2`, `-3`, `-4`) took 118 s (the phone dozed), 72.1, 61.3 and 55.8 s at 2.04 to
2.21 GB, with many other apps open on the phone; the previous build was not run in that state,
so they say nothing about the patch. The iPad pays too, once cold runs are compared; see "Where the extra time of
packed traces goes" below.

Trap in the Android script: after `am force-stop` and `am start`, the app sometimes sat idle
with the autostart extras lost; sending the same `am start` again started the proof. Seen four
times this session, cause not found.

## Where the extra time of packed traces goes (Mac, 2026-12-27)

The packed-traces build is slower everywhere, not on Android alone: 19% on the Mac, about 20% on
the Galaxy, and about 15% on the iPad once its cold runs are compared (20.4 to 21.8 s before,
24.5 and 24.8 s after; the "same speed" read above set them against a range that included hot
runs). Looked at on the Mac, 12 threads, same fixture:

- `/usr/bin/time`: 119 s of CPU in 12.2 s before, 136 s in 15.2 s after. So the build does about
  14% more work and uses its threads a little less well (9.0 cores on average against 9.8).
- A 1 ms `sample` of both: the Merkle hashing is unchanged (30.6k samples each), the FFT loops
  take twice as many (8.0k to 16.6k: columns are no longer kept, so they are transformed again
  where they are read), and waiting threads go from 21k to 30k.
- Raising the three batch limits of the patch (`SOURCED_BATCH` 16 to 64, `REGROWN_BATCH` 8 to 32,
  `MAX_BATCH_BYTES` 64 to 512 MiB) through an experimental switch changed neither the time
  (13.9 to 14.0 s) nor the peak (2.3 to 2.5 GB).
- Making sourced columns keep their stripe 0, the path the patch still has, gave 13.6 s against
  14.0 s for about the same peak: 3%.

Every variant gave the stock proof bytes. So the cost is the patch's trade of time for memory,
spread over the prover, and no setting of it recovers the old speed; none of these experiments is
in the tree. Bionic's allocator, the earlier guess for Android, is not needed to explain it.

## The threaded browser prover in Safari on the iPhone 12 (2026-12-26)

For comparison with the native rows above: the browser prover's threaded module, release v2.3.1
(`threaded-prover.wasm`, SHA-256 `34a84ae9...`, checked against that repository's `assets.json`),
through its own unchanged `public-prover-worker.mjs`, on the same `strk20-transfer.pie.zip`. The
page (`iphone12-safari-threaded-v2.3.1/bench.html`) was served from the Mac behind an HTTPS
tunnel with `Cross-Origin-Opener-Policy: same-origin` and `Cross-Origin-Embedder-Policy:
require-corp`, and opened in Safari from the measurement app (`-openURL`).

| where | threads | result |
|---|---|---|
| Chrome on the Mac (headless, check of the page) | 4 | 26.8 s, 1.60 GB of Wasm memory, stock proof bytes |
| Safari 26.2 on the iPhone 12 (iOS 26.2), page cross-origin isolated, 4 cores reported | 4, 4, 3, 2 | fails after 7.5 to 16.8 s: `RuntimeError: Out of bounds memory access (evaluating 'wasm.spike_worker()')` |
| same | 1 | no result: Safari reloaded the page about every 67 s, three times in a row |
| Safari 27.3.1 on the same iPhone 12 after updating it to iOS 27.3.1 | 4, 2, 1 | no proof: Safari reloaded the page 50, 70 and 96 s after it started proving, one try each, Safari restarted first |
| Safari 26.5 on the iPad Air 5 (iPadOS 26.5), isolated, 8 cores reported | 8 | 45.1 and 49.4 s, 1.77 and 1.74 GB of Wasm memory, stock proof bytes |
| same | 4 | 61.7 s, 1.61 GB |
| same | 2 | 93.3 s, 1.52 GB |

So on the iPhone 12 Safari does not make the proof that the native library makes in 46 s, and
on the iPad Safari makes it in 45 to 49 s where the native library takes 24.5 s, with about the
same memory (1.6 to 1.7 GB native footprint). The times are the module's own `prove_ms`; loading
and compiling it took another 15 s or more through the tunnel. The iPhone was then updated from iOS 26.2 to 27.3.1 to tell Safari's version from the phone's
4 GB. With Safari 27.3.1 the out-of-bounds error is gone, and the page is lost instead: the page
marks its tab when it starts proving and reports when it finds the mark on load, which happened
50 s after the start with 4 threads, 70 s with 2 and 96 s with 1, each in a fresh Safari. No
proof at any thread count. A first batch on 27.3.1 had older tabs of the same page reloading
themselves in the background and is kept apart (`runs-ios27.3.1-first-batch.jsonl`). So on a
4 GB iPhone the limit is the memory Safari gives a page, not the Safari version; the error on
26.2 was either a bug since fixed or another face of the same limit.

How much a page may hold there, measured with `probe2.html` on iOS 27.3.1: it grows a
`WebAssembly.Memory` 64 MB at a time, fills each step with random bytes so the system cannot
compress them, and reports each step. Safari reloaded the page after the report at 1,548 MB
(shared), 1,548 MB (not shared) and 1,740 MB (shared), each in a freshly started Safari. So the
page is lost between about 1.55 and 1.8 GB of touched Wasm memory, and the threaded module used
1.52 to 1.77 GB on the iPad: it sits on that limit (`runs-ios27.3.1-memory-probe.jsonl`).

The native app on the same phone after the update (`iphone12-ios27-app-transfer-*`), no
entitlement: 62.2 and 98.2 s with all cores and 155.5 s with one thread right after the update
and the Safari runs, thermal state `serious`; 48.8 s seven minutes later at `fair`. Peak
footprint 1.33 GB (1.19 GB at one thread), stock bytes every time.

Runs in
`ipad-air5-safari-threaded-v2.3.1/runs.jsonl`.

The page, the probe and the server in `iphone12-safari-threaded-v2.3.1/` were tidied after
these runs (a reload is reported once with its thread count, a record that was not stored is
shown, the first probe is gone); the runs above were made with the earlier versions, whose
records are the `.jsonl` files as they were written.

## The threaded browser prover in Chrome on the Galaxy S24 Ultra (2026-12-27)

Same page and module (v2.3.1) as the Safari runs, opened in Chrome 159 through adb, interleaved
with the native app. Phone awake, on battery at 35 to 28%, screen timeout raised for the session.

| how | threads | prove | memory |
|---|---|---|---|
| Chrome 159, threaded module | 8 | 56.3, 55.5, 60.5 and 58.1 s | 1.68 to 1.73 GB of Wasm memory |
| native app, packed traces (`packed-b35-1`, `-2`, `-3`) | all (8) | 41.1, 41.3 and 44.4 s | 2.16 to 2.18 GB resident |

Every proof is the stock bytes. Loading and compiling the module added 6 to 8 s in Chrome. So on
this phone the browser takes about 1.4 times the native time, and its Wasm memory is smaller
than what the native process holds. Runs in
`galaxy-s24u-chrome-threaded-v2.3.1/runs-battery35.jsonl`; one Chrome run of that session failed
before proving with `Failed to fetch` (the PIE download) and is in the file.

An earlier session the same day, with the battery at 4% on the charger
(`runs-battery4.jsonl`, `packed-8`, `-9`), was slower and uneven: Chrome 103.4, 64.8 and 69.9 s
with 8 threads and 85.7 s with 4; native 45.4 and 44.4 s. A first try at 35% lost three of five
runs to the phone's 30 s screen timeout (a native run in Doze took 68 s) and is not counted.

### Browser and native, same fixture, same devices

| device | native library | threaded browser module v2.3.1 |
|---|---|---|
| iPhone 12, 4 GB | 46 to 49 s, 1.3 GB | no proof: Safari drops the page at 1.55 to 1.8 GB |
| iPad Air 5, 8 GB | 24.5 s, 1.6 to 1.7 GB | Safari 26.5: 45 to 49 s, 1.75 GB |
| Galaxy S24 Ultra, 12 GB | 41 to 44 s, 2.16 GB | Chrome 159: 55 to 60 s, 1.7 GB |

## Kamui's own login proof, `prove_jwt` (all three devices, 2026-12-28)

Two PIEs of a Kamui sign-in made by Adrien from an invented login, pepper and test key, each with
the proof the browser prover makes from it (`threaded-prover.wasm` v2.2.0). `mainnet` runs the
account class live on mainnet (`0x3d42ef38...`), `next` the published next class
(`0x706fed1f...`). The PIE files are not in this repository; every `result.json` has the PIE's
sha256.

| PIE | steps | PIE sha256 | reference proof sha256 |
|---|---|---|---|
| `strk20-transfer`, for comparison | 294,915 | `2991773f...` | `d351c50e...` |
| `kamui-login-mainnet-class` | 1,010,381 | `7a8ea4fa...` | `d2d2660e...` |
| `kamui-login-next-class` | 1,037,837 | `03384c7d...` | `775ddfa1...` |

The measurement apps with packed traces, pushed PIE, screen on. The Android app has the `.so` of
release v0.2.0. **Every finished proof is byte-identical to the browser's reference** and verifies
on the device.

| device | threads | mainnet class | next class |
|---|---|---|---|
| iPhone 12, 4 GB, iOS 27.3.1, no entitlement (2.18 GB available) | all (6) | 60.1 s, 1.34 GB | 67.1 s, 1.34 GB |
| same | 1 | 144.9 s, 1.32 GB | 153.6 s, 1.24 GB |
| iPad Air 5, 8 GB, iPadOS 26.5 | all (8) | 26.4 s, 1.79 GB | 27.6 s, 1.70 GB |
| same | 1 | 104.5 s, 1.63 GB | 110.4 s, 1.66 GB |
| Galaxy S24 Ultra, 12 GB, Android 17, on battery | all (8) | 60.6 and 47.0 s, 2.11 and 2.20 GB | 50.8 and 49.1 s, 2.18 and 2.13 GB |
| Mac M3 Pro, v0.2.0 host build | all (12) | 15.4 s, 2.94 GB | 16.0 s, 2.92 GB |
| same | 1 | 80.9 s, 2.47 GB | 85.3 s, 2.69 GB |
| Mac M3 Pro, build before packed traces | all (12) | 14.4 s, 4.48 GB | 14.6 s, 4.47 GB |

- **The login fits a 4 GB iPhone** with about 0.8 GB to spare under the default limit. It has 3.4
  (mainnet) and 3.5 (next) times the steps of the transfer fixture, and on the phones the peak hardly moves (1.34 against 1.3 GB on
  the iPhone, 1.7 to 1.8 against 1.6 to 1.7 on the iPad, 2.1 to 2.2 against 2.16 on the Galaxy).
  This corrects the reading in the killed section above, which expected the login to need more.
- Time over the transfer fixture, all cores, single cold runs from the sections above:

  | device | login | transfer |
  |---|---|---|
  | iPhone 12 | 60.1 and 67.1 s, iOS 27.3.1, `nominal` | 48.8 s on iOS 27.3.1 at `fair`; 45.9 s on iOS 26.2 at `nominal` |
  | iPad Air 5, iPadOS 26.5, `nominal` | 26.4 and 27.6 s | 24.5 and 24.8 s |
  | Galaxy S24 Ultra, on battery | 47.0 to 50.8 s, without its first run | 41.1 to 44.4 s |

  On the iPhone no transfer run has both the iOS version and the thermal state of the login runs,
  so its difference (23 to 46%) is not the PIE's alone.
- The Galaxy's 60.6 s is the first run, right after the phone was unlocked and with 4.5 GB
  available; the repeats were made in the opposite order. One run per cell elsewhere.
- A first one-thread try on the iPhone was discarded: the app was suspended partway (109 one-second
  samples in 280 s, then none), so it says nothing about the prover.
- The iPhone was at thermal state `serious` after each of the two one-thread runs and `nominal`
  after the all-core ones.

## From a transaction to a proof on the phone (2026-12-28)

The executor library (`docs/executor.md`) inside the same measurement apps. The inputs are the
three transactions `snip-36-prover-wasm` recorded on Sepolia, with their state. No network is used on the
device. Every PIE is byte for byte the browser executor's and every proof the browser prover's
(`96a2e7bd...` for `balance`), verified on the device. Prover v0.2.0 (packed traces), all cores.

The executor alone, three runs in one process:

| device | balance, ms | heads, ms | tails, ms | peak, executor only |
|---|---|---|---|---|
| iPhone 12, iOS 27.3.1 | 622, 530, 520 | 343, 260, 265 | 336, 260, 267 | 62 MB |
| iPad Air 5, iPadOS 26.5 | 561, 491, 485 | 377, 256, 250 | 311, 239, 252 | 146 MB |
| Galaxy S24 Ultra, Android 17 | 805, 672, 691 | 551, 336, 328 | 448, 312, 310 | 348 MB |

Then `balance` from transaction to proof, two runs, each followed by the same PIE proved without
the executor. The time is execution plus proof:

| device | transaction to proof, s | peak GB | same PIE without the executor, s | peak GB |
|---|---|---|---|---|
| iPhone 12, iOS 27.3.1 | 43.8 and 52.4 | 1.34 and 1.34 | 48.9 and 53.8 | 1.31 and 1.38 |
| iPad Air 5, iPadOS 26.5 | 23.7 and 27.6 | 1.62 and 1.61 | 24.2 and 31.2 | 1.69 and 1.68 |
| Galaxy S24 Ultra, Android 17 | 38.1 and 38.3 | 2.17 and 2.20 | 35.6 and 38.2 | 2.13 and 2.15 |

One more run each with `heads`, after the fixes of the code review (`*-tx-to-proof-heads`), proof
`bdf43dcf...` as in the browser: 47.9 s and 1.37 GB on the iPhone, 25.5 s and 1.67 GB on the iPad,
46.3 s and 2.11 GB on the Galaxy, which was dozing. The runs above used the build before them; the
fixes touch error handling only.

Readings:

- Making the PIE takes well under a second on every device, 1 to 3% of the total.
- The executor does not move the peak: it finishes and frees its memory before the proof starts.
- The iPhone 12 ran with the `increased-memory-limit` entitlement (2.45 GB at start). The peak is
  also below the 2.18 GB it had available without it in the login runs.
- The proof times spread more between runs than the executor costs; the second iPad and iPhone runs
  started warmer (`thermalAtEnd` is `fair` in them).
- These are small transactions, 126,000 to 165,000 steps. Kamui's login has not been executed on a
  phone, only proved. For STRK20 see the next section.
- The library adds 21 MB to an iOS app and 22 MB to an Android one, 9 MB compressed on both.

## Transactions of the STRK20 pool on mainnet (2026-12-28)

Two private transactions of StarkWare's shared pool, recorded against mainnet state with
`tools/strk20-capture`. The captures hold a viewing key, so they are not published and CI cannot
repeat this. The apps carry the executor of `fa59589`.

- `strk20-channel`: opens a channel to another account. 340,716 steps, 13 storage reads. Not sent.
- `strk20-mainnet`: a transfer to an account without a channel, so it opens one, spends a note and
  creates two. 403,269 steps, 21 storage reads. **Mainnet accepted it** with the proof the native
  library made on the Mac from the native PIE, and the recipient reads its note.

PIE and proof are the same bytes in every run of a capture: `533b6aa9...` and `b5f342af...` for the
channel, `0da3ecf8...` and `91227216...` for the transfer. So the three devices made the very proof
that mainnet accepted. The browser made the same PIEs, and the same proof for the channel; the
transfer was not proved in the browser.

| device | capture | executor alone, three runs, ms | transaction to proof, s | peak GB |
|---|---|---|---|---|
| iPhone 12 | channel | 914, 808, 805 | 51.8 | 1.31 |
| iPhone 12 | transfer | 981, 888, 887 | 46.9 and 49.6 | 1.35 and 1.36 |
| iPad Air 5 | channel | 831, 750, 745 | 28.0 | 1.67 |
| iPad Air 5 | transfer | 924, 825, 854 | 25.7 and 26.0 | 1.92 and 1.79 |
| Galaxy S24 Ultra | channel | | 45.3 | 2.18 |
| Galaxy S24 Ultra | transfer | 1242, 1240, 1564 | 44.2 and 45.0 | 2.17 and 2.17 |

- The Galaxy's rows are with the screen on. Before that, dozing, the transfer took 68.5 to 81.0 s
  and the channel 86.0 s, with the same proofs; those files were replaced.
- The pool charged 4.5 STRK for each of the two transactions sent, the deposit and the transfer, and
  gas was 1.26 and 1.35 STRK. Recording, executing and proving cost nothing.
