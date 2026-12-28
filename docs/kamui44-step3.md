# kamui#44 step 3: the native SNIP-36 prover on real phones

Write-up for starknet-innovation/kamui#44 ("Spike: prove the login on a phone with
the native Rust SNIP-36 prover"), step 3. Numbers from `../results/README.md`; everything below is
reproducible with the scripts in this repository. Status 2026-12-24: Galaxy, iPad and
iPhone 12 measured with the public STRK20 transfer fixture. Status 2026-12-28: the same three
measured with Kamui's `prove_jwt` too (second update below); a 6 GB iPhone is still pending.

## Conclusion (2026-12-28)

- **Kamui's login proof fits on a 4 GB iPhone.** Native, all cores: 60 and 67 s at 1.34 GB on an
  iPhone 12, 26 and 28 s on an iPad Air 5, 47 to 61 s on a Galaxy S24 Ultra, always the same bytes
  as the browser prover's proof.
- **Android with enough memory: the keychain in Chrome.** On the Galaxy the threaded browser module
  takes 55 to 60 s for the transfer fixture against 41 to 44 s native, so native is a speed gain
  there and not a requirement.
- **iPhones: a Kamui app with the native prover is the option to consider.** Safari makes no proof
  on the iPhone 12. A prover inside each game's app is not an option, because the game would hold
  an owner key.
- **Kamui is not starting that app now.** Before it could ship it needs the login transaction to
  run on the phone too (this library starts from a PIE) and a security review.
- Not measured: a 6 GB iPhone, and the login PIE in a phone's browser with the same setup.

The readings on Android and on the app are the maintainer's, from kamui#44. The sections below are the
record in the order it was made; where they disagree with this one, this one holds.

## Setup

- Prover: `starkware-libs/proving@9ec459a7` (the circuit Sepolia and mainnet accept since
  2026-12-23) with the backend's low-memory V2 patch, linked in process through the `privacy-prove`
  crate. No spawn, no Python. One extra patch (`patches/proving/0002`, an exact-size column pool,
  off by default upstream) that changes no proof bytes.
- Library: `snip36-prover-mobile` (Rust core + UniFFI 0.31 bindings, Kotlin and Swift). API:
  `prepare()`, `provePie(pie, options)`, `verify(proof, outputPreimage)`, `header()`,
  `peakRssBytes()`, `availableMemoryBytes()`. It never sees a JWT, a pepper or a key: the host
  does. `cargo ndk` for arm64-v8a (16 KB pages, API 28+), XCFramework for iOS 17+.
- Check on every run: `sha256(proof)` equals the stock prover's for the same PIE, and the proof
  passes `privacy-circuit-verify` on the device.
- Fixture: the STRK20 transfer PIE from `snip-36-prover-backend` (294,915 steps). The Kamui
  `prove_jwt` PIE is of the same recursive circuit, so memory is the same class; it was
  measured on 2026-12-28 (second update below).

## Results

| device | how | prove | peak memory | limit / free | killed? |
|---|---|---|---|---|---|
| Pixel 7a, 8 GB (step 1b, Adrien) | Chrome, WASM memory64 | 451 s | 3.69 GB | 101 MB left on the device | no |
| Galaxy S24 Ultra, 12 GB, Android 17 | native binary from `adb shell` | 44 to 49 s (battery) | 2.75 GB RSS (exact pool), 3.66 GB (stock pool) | | no |
| Galaxy S24 Ultra | Compose app, foreground service | 36 to 38 s charging, 44 to 49 s battery | 2.88 GB RSS (exact pool), 4.2 to 4.5 GB (stock pool) | `oom_score_adj` 0, `lowMemory` never | no |
| iPad Air 5 (M1), 8 GB, iPadOS 26.5 | SwiftUI app, free Personal Team | 21 to 26 s (all cores) | 3.5 to 3.8 GB footprint | 5.36 GB default, 8.58 GB with `increased-memory-limit` | no |
| iPad Air 5, 2 threads | same | 47 s | 3.35 GB | | no |
| iPad Air 5, 1 thread | same | 84 s | 2.97 GB | | no |
| iPhone 12 (A14), 4 GB, iOS 26.2, 1 thread | same | killed at 41 s | 2.1 GB before the kill | 2.19 GB default, 2.46 GB with the entitlement | **yes**, `per-process-limit` |
| Mac M3 Pro (reference) | same library | 13 s | | | |

Verification on device: 184 to 245 ms on the Galaxy, 55 to 110 ms on the iPad. Thermal: Android 1 to 2 (light to moderate); iPad
`nominal` through five consecutive proofs (20.4 s to 24.3 s, a 19% creep), `fair` at the end of a longer mixed series; no throttling
visible in the times.

Since these runs, upstream moved (2026-12-24): the keychain ships prover **v2.0.1** (kamui#201,
snip-36-prover-wasm#48), which is the exact-size column pool this spike added as
`patches/proving/0002`, gated on `target_family = "wasm"` instead of an environment variable,
plus `shrink_to_fit` on release. Browser memory on the public balance capture fell from 4.92 to
3.34 GB of Wasm linear memory (2.68 GB peak requested, the same figure as the native 1-thread
exact-pool run on the Galaxy). The Pixel 7a row above is the v1.1.2 run and the 451 s stand; the
browser's memory on a phone has not been re-measured with v2.0.1. kamui#205 also cut the
execution step before the proof from 31 executions and 71 RPC calls to 1 and 13.

## What it means for Kamui

1. **Native is 10 to 20 times faster than the browser on the same class of phone** (451 s in
   Chrome on a Pixel 7a against 21 to 49 s native) and it works on iOS, where the WASM path cannot
   run at all.
2. **Memory is the constraint, and it is manageable.** Android: the stock pool needs 4.2 to 4.5 GB
   inside an app, the exact-size pool 2.88 GB; the pool is the difference between fitting an 8 GB
   phone and not. iOS: the footprint is 3.5 to 3.8 GB regardless of the pool, and the per-app
   limit on an 8 GB iPad is 5.36 GB (8.58 with the entitlement, which a free team gets), and on a
   4 GB iPhone 12 it is 2.19 GB (2.46 with the entitlement): Jetsam kills the proof there at 41 s
   even at 1 thread, and the entitlement adds only 0.27 GB there (3.2 GB on the iPad). The default
   limit was 57% of RAM on the iPhone 12 and 67% on the iPad, so a 6 GB iPhone should land near
   3.4 to 4 GB and fit only at 1 to 2 threads (2.97 and 3.35 GB), and an 8 GB iPhone at all
   cores; neither is measured yet. The floor for Kamui on iOS is a 6 GB phone.
3. **The proof is the same bytes** as the stock prover everywhere, so the backend and the
   verifier need no change; the header stays the host's decision (Kamui already relays two).
4. **Recommendation** (tentative when written, 2026-12-24; replaced by the conclusion at the top): a native
   keychain app that embeds this library, with the pepper never leaving the host. A companion app
   would carry the same prover but add a hand-off; "none" is off the table because the numbers
   are not marginal. Since 2026-12-24 Kamui has an Expo package (kamui#203, #206, #207) that
   lets a phone app use an existing account's session, with its README saying first that
   creating an account or adding a phone through Google "still needs a computer, because
   phones cannot make the login proof". This library is the piece that sentence is missing,
   and the Expo package's native shell is one place it could live.

## Update, 2026-12-25: packed traces, and the iPhone 12 proves

Two things changed after the sections above were written; their numbers are left as measured.

- **The browser prover has threads.** Kamui's keychain can serve v2.1.0 to v2.3.0, a second module
  with threads and 32-bit memory. Its `CLIENT_PROVING.md` reports about 1.7 GB of Wasm memory for
  a login proof, 20 s on an M3 Max, 44 to 54 s for a public transaction on a Pixel 11 Pro and 114
  to 160 s for a login on the Pixel 7a. Chrome on an Android phone with 8 GB is offered the
  sign-in; iPhones and iPads are refused because nobody has measured one. So "phones cannot make
  the login proof" no longer holds for Android, and the 10 to 20 times of reading 1 is against
  v1.1.2 only.
- **The same memory work fits the native library.** v2.2.0's packed traces and batched trace
  commits are plain Rust. Built on that source tree (`pins.json`, `packed_traces_patch`), the
  native prover gives the stock bytes and the iPhone 12 that Jetsam killed now proves: 46 s with
  all six cores at 1.27 GB, under the default 2.19 GB limit with no entitlement, and 45 to 61 s
  over five proofs back to back. The iPad Air 5 goes from 3.5 to 3.8 GB to 1.6 to 1.7 GB for
  about 15% more time (24.5 s against 20 to 22 s cold); the Galaxy S24 Ultra from 2.88 to 2.15 GB for 42 s instead of 35. Tables in
  `results/README.md`, last section.

For iOS this turns the answer around: a 4 GB iPhone can make this circuit's proof natively, with
memory to spare. What remains to know is how Safari does with the threaded module on the same
phone, since that would need no app.

## Update, 2026-12-28: Kamui's login proof on the three devices

Adrien made two PIEs of a sign-in from an invented login, one per account class, with the browser
prover's proof of each. The native library makes the same bytes on every device:

| device, all cores | mainnet class | next class |
|---|---|---|
| iPhone 12, 4 GB, no entitlement | 60.1 s, 1.34 GB | 67.1 s, 1.34 GB |
| iPad Air 5, 8 GB | 26.4 s, 1.79 GB | 27.6 s, 1.70 GB |
| Galaxy S24 Ultra, 12 GB | 60.6 and 47.0 s, 2.1 to 2.2 GB | 50.8 and 49.1 s, 2.1 to 2.2 GB |

The login has 3.4 (mainnet class) and 3.5 (next class) times the steps of the transfer fixture and about the same peak on the phones, so the
fixture's memory figures stand for it. That is the "done when" of step 3: Kamui's proof measured
on real phones, accepted by the same verifier. Tables in `results/README.md`, last section.

## Open

- A 6 GB iPhone (12 Pro, 13 Pro, 14, 15) and an 8 GB one (15 Pro or later): `os_proc_available_memory`
  and the thread count that fits. The 4 GB iPhone 12 was out when this was written and proves since the update above.
- Hot-phone runs on an iPhone (the iPad stayed `nominal` over five consecutive proofs) and low-battery runs; a run with two large apps in the background on Android.
- Where the library should live (haycarlitos now; starknet-innovation if wanted).
