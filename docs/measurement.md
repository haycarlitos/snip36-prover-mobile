# Measurement protocol (kamui#44, step 3)

What the spike must answer: can a phone make the SNIP-36 recursive proof natively, with how much
memory and time, and is the proof byte-identical to the stock prover's.

## Inputs

| Input | Source | Why |
|---|---|---|
| `strk20-transfer.pie.zip`, `strk20-withdraw.pie.zip` | `snip-36-prover-backend/vendor/low-memory-prover/check/fixtures` | Public, with stock V2 proof hashes in `check-v2/expected.sha256`; same recursive circuit as Kamui's login proof |
| Kamui `prove_jwt` PIE | exported from the keychain's measure mode (phase 2, with Adrien) | The real workload: 3.69 GB peak allocation in the browser on a Pixel 7a |

## What is recorded per run

From the binary (`result.json`): threads, PIE steps, precomputes ms, prove ms, verify ms, requested
heap peak (counting allocator), resident peak (VmHWM), MemAvailable minimum, RSS samples every 2 s,
proof size and 35-byte header.

From the Mac (`raw/system-samples.txt`): MemAvailable, thermal status, battery temperature and the
spike's RSS every 3 s. `device.txt`: model, Android version, SoC, RAM, page size, cores, battery
temperature before and after, exit status.

## Matrix

Paired runs, alternating A and B, as the provably.fast harness does; at least 3 pairs per cell.

| Cell | Threads | Notes |
|---|---|---|
| T-all | all cores | the default a library would ship |
| T-4 | 4 | big cores only on most SoCs |
| T-2 | 2 | memory floor vs time |
| T-1 | 1 | comparable to the browser Worker and to `frontier-gap.md` |

Then, on the best cell: one run with the phone warm (right after a previous run), one with two large
apps open (browser with 10 tabs, a game) to see whether Android kills the process, and one with the
screen off (Doze) to see whether it is throttled.

## Variants (knobs of the spike binary)

All are environment variables read by `spike_phone` or by the patched `stwo`; none changes the
proof bytes (checked against the stock hash on every run).

| Variable | Where | Effect |
|---|---|---|
| `SPIKE_THREADS=N` | spike | rayon global pool size |
| `SPIKE_TASKSET` (script) | script | `taskset MASK` before the binary; `fc` = cores 2-7 of an 8 Gen 3 |
| `SPIKE_DECAY=0` | spike, Android only | Bionic `mallopt(M_DECAY_TIME, 0)`: free pages go back at once |
| `SPIKE_PURGE=1` | spike, Android only | Bionic `mallopt(M_PURGE, 0)` on every sampler tick |
| `STWO_EXACT_POOL=1` | spike, through `stwo::prover::mempool::set_exact_pool` (patch 0002) | column pool allocates exact sizes, no reserved capacity |
| build `0001-android-madvise` | stwo column.rs | `madvise` and `trim_heap` compiled for `target_os = "android"` too |
| build `RUSTFLAGS=-C target-cpu=cortex-x4` | rustc | SoC-tuned code, to measure time headroom only. Plain `cortex-x4` dies with SIGILL on the 8 Gen 3 (the CPU name implies SVE2 and MTE, which Qualcomm's part lacks); subtract them: `-C target-feature=-sve,-sve2,-sve2-aes,-sve2-bitperm,-sve2-sha3,-sve2-sm4,-mte`. A shipping library stays on the generic `aarch64-linux-android` baseline (NEON) |

Screen state matters more than heat on the S24 Ultra: with the display off the kernel's power policy
caps the big cores (cpu7 at 2.0 to 2.7 GHz of 3.4) and a proof takes about 30% longer, with thermal
status 0 throughout. Record `wake=` and `cpu7_khz=` from the system sampler with every time figure,
and compare times only between runs in the same state.

## Pass criteria

- `sha256(proof.bin)` equals the stock V2 value for the fixture on every platform (Mac, Android,
  later iOS). A different hash is a bug, not a measurement.
- `verify_recursive_circuit` accepts the proof on the device.
- The process finishes without being killed in the quiet run. Kills in the stress runs are recorded
  with `MemAvailable` at the time.

## Comparison baseline

Adrien's step 1 (browser prover, Pixel 7a, 8 GB, Chrome 158/159):

| | Kamui `prove_jwt` | public capture (3 runs) |
|---|---|---|
| wall time | 451 s | 192 to 202 s |
| proving | 364 s | 183 to 193 s |
| prover Wasm memory | 3.71 GB | 3.20 GB |
| prover peak allocation | 3.69 GB | 2.35 GB |
| least memory left | 101 MB | 323 to 474 MB |

The native build should be compared on the same PIE, with the same thread count noted.
