# Patches on top of the low-memory V2 prover

Applied by `scripts/prepare-sources.sh`, in order, on the source tree the browser prover's own
script prepares (`snip-36-prover-wasm` at the revision in `pins.json`, `prepare-sources.py
prover-threads`): the backend's `proving-v2.patch`, the browser crate, the Wasm pool patch and
`threads.patch`, whose packed traces and batched trace commits are what cut the native peak
(`results/README.md`, last section). Neither
changes the proof: every run in `results/` with them is byte-identical to the stock V2 prover.

- `0001-android-madvise.patch`: the low-memory patch guards `madvise` (`MADV_HUGEPAGE`,
  `MADV_POPULATE_WRITE`, `MADV_DONTNEED`) and `malloc_trim` with `cfg(target_os = "linux")`.
  Android's `target_os` is `android`, so on a phone all of them compiled to no-ops. This patch
  compiles them for Android too and uses Bionic's `mallopt(M_PURGE, 0)` as `trim_heap`. Measured
  effect on the S24 Ultra: none on peak memory (the peak is live data, not retained free pages).
- `0002-exact-pool-switch.patch`: `stwo::prover::mempool::set_exact_pool(true)` makes the column
  pool allocate exact sizes instead of reserving capacity for the next size (an `AtomicBool` read
  on every allocation, so a host sets it per proof; the spike binary maps `STWO_EXACT_POOL=1` to it). The browser port does the same unconditionally
  (`wasm-pool.patch`), because Wasm has no untouched pages. On Android the reserve is not free
  either: resident peak fell from 3.66 GB to 2.75 GB on strk20-transfer, same bytes, same time.
  Likely cause (not verified in Scudo's source): Bionic's allocator zero-fills large `calloc`
  blocks it serves from its secondary cache, which touches the whole reserve. This is a
  runtime option of `stwo`; the browser prover shipped the same change unconditionally as v2.0.1
  (`snip-36-prover-wasm#48`, gated on `target_family = "wasm"`).
