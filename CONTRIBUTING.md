# Contributing

Issues and pull requests are welcome. A few things keep this repository useful as evidence:

- **Proofs stay byte-identical.** Any change under `patches/proving/` or to `pins.json` must come
  with a run whose proof hashes to the stock value in `pins.json`, on the Mac and on at least one
  phone. Say which device and which script produced it.
- **Measurements come with their files.** A new number in a README needs its `results/NAME/`
  directory (`result.json` and the samples). Device dumps must not contain serial numbers, UDIDs
  or device names.
- **Small, explained changes.** One topic per pull request, with what was tested and what was not.
- **No em dashes** in code, comments, docs or commits.
- **Nothing private in the repository.** No JWT, pepper, key, PIE of a real login or screenshot of
  one. `*.pie.zip` and `proof.bin` are ignored by git on purpose; fixtures come from
  `snip-36-prover-backend`.

Toolchain: the pinned nightly in `rust-toolchain.toml`; `cargo fmt` and `cargo clippy` before
pushing. Scripts are bash with `set -euo pipefail`; check them with `bash -n`.
