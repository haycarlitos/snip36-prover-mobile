# Patches on top of the browser executor

Applied by `scripts/prepare-executor.sh`, in order, on the `starkware-libs/sequencer` tree that
`snip-36-prover-wasm` prepares for its browser executor (`prepare-sources.py executor`).

- `0001-native-kzg-stub.patch`: the browser port removes the `c-kzg` dependency and gates its stub
  on `target_family = "wasm"`, so the crate only builds for Wasm. This patch uses the stub on every
  target. The executor refuses `use_kzg_da` before running, so no KZG commitment is ever computed.
- `0002-no-jemalloc.patch`: `apollo_infra_utils` depends on jemalloc to re-export it for a macro that
  only the sequencer's binaries use. It does not build for iOS or Android with the pinned version,
  and nothing here installs it as the allocator, so the dependency goes.
- `0003-compressed-programs.patch`: the crate embeds three Cairo 0 programs (the OS, the aggregator
  and the virtual OS, the only one that runs here) as JSON, 39 of the library's 59 MB. The browser
  build embeds them gzipped, without the build machine's paths, and unpacks them on first use;
  this patch does the same on every target. It also builds `browser_virtual_os` as a plain Rust library: its own dynamic library is
  only for Wasm.
- `0004-missing-read-channel.patch`: the state reader reports a value it was not given inside its
  error text, which also carries the panic messages of the contracts that ran. A contract could
  write such a report itself. The patch records the missing read in a thread local too, and the
  library takes it from there.

The PIEs do not change: the three recorded captures give the SHA-256 the browser got
(`executor/pins.json`, checked by `executor/tests/captures.rs`).

`ethnum` is 1.5.3 in `executor/Cargo.lock` instead of the sequencer's 1.5.2, which does not compile
on the pinned nightly.
