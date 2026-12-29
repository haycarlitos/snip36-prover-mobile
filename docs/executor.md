# The executor: from a transaction to a PIE

`executor/` is a second library, `snip36-executor`. It runs one Starknet transaction through the
SNIP-36 virtual OS inside the calling process and returns the Cairo PIE that `prove_pie` proves.
With both libraries a phone goes from a signed transaction to a proof without sending the
transaction to a prover.

The work is done by `browser_virtual_os`, the crate `snip-36-prover-wasm` runs in the browser,
built natively from the same sources (`executor/pins.json`). The three transactions that
repository recorded on Sepolia give the same PIE natively and in the browser, byte for byte.

## API

```
execute(proof_input, class_input, request) -> Execution { pie_zip, output, preexecute_ms, virtual_os_ms }
executor_version() -> String
```

Kotlin: package `org.snip36.executor`. Swift: `Snip36Executor.swift`, compiled into the app next to
the prover's bindings. The call blocks; run it on a background thread.

The three inputs are UTF-8 JSON documents, in the formats of `snip-36-prover-wasm`
(`web/public-pipeline.mjs` builds them; its `fixtures/` hold complete examples):

| Input | What |
|---|---|
| `proof_input` | the block header and the `starknet_getStorageProof` answers for the state the transaction reads |
| `class_input` | the Sierra class and compiled class hash of every contract it calls |
| `request` | the chain, the fee tokens and one signed Invoke V3 with zero tip and zero prices |

The library authenticates the state against the block hash in `proof_input`. It does not know
whether that block is canonical: the host must take the hash from a node it trusts.

## Errors

| Error | Meaning |
|---|---|
| `MissingState { read }` | the transaction reads something the inputs lack: a nonce, a class hash, a storage slot, a class or a compiled class hash. Fetch it for the same block, add it and call again |
| `InvalidInput` | an input is not the JSON expected |
| `Rejected` | a check failed: chain, token, signature missing, state that does not match the header, or the account's validation |
| `Reverted` | the transaction reverted |
| `VirtualOs` | the virtual OS run failed |
| `Panicked`, `ThreadStart` | the executor's own thread died or did not start |

No error carries the underlying message, and a panic of the executor thread prints nothing. Revert
reasons and parser errors can quote calldata, and for a STRK20 transaction the calldata holds the
viewing key. The PIE deserves the same care as the transaction: it contains the execution's memory.

## Limits

- Sierra classes up to 1.10.0 (Cairo 2.22). A class from a newer compiler, or a Cairo 0 class, fails.
- One Invoke V3 per call. No L3.
- The library reads no state itself. The JavaScript that fetches it with few round trips
  (`snip-36-prover-wasm`, `web/`; Kamui's `keychain/`) has no counterpart here yet.
- Upstream marks mainnet as not validated for this executor. One STRK20 transfer executed and proved
  with these libraries was accepted by mainnet (`results/README.md`); that is the only one.
- STRK20 deposits into StarkWare's shared pool need a screening attestation from a service, so
  only transfers and withdrawals can be proved entirely on the phone.
- Not reviewed, not audited.

## Why a separate library

The executor is pinned to cairo-vm 3.2.0 and cairo-lang 2.22, the prover to cairo-vm 4.0.2 and
cairo-lang 2.23-rc. In one Cargo graph the prover's `cairo-program-runner-lib` receives types of
both and does not compile. So the executor has its own workspace and lock.

Two Rust static libraries in one app define the same std symbols (415 duplicates when tried), so
on iOS the executor is a dynamic framework, `snip36_executorFFI.framework`. The app must embed and
sign it.

## Build

```sh
# Sources, patches and the Cairo 0 compiler (build/sequencer). Needs Python 3.10 besides python3,
# and GMP: brew install gmp, or apt install libgmp-dev
PYTHON310=/path/to/python3.10 scripts/prepare-executor.sh

scripts/executor-cargo.sh test --locked --release      # the three captures and the error cases

# The phone builds and the smoke also build the prover, for the joint bindings: its sources first
scripts/prepare-sources.sh
scripts/build-android-executor.sh                      # out/android-executor
scripts/build-ios-executor.sh                          # out/ios-executor
scripts/smoke-executor.sh swift                        # capture to verified proof on the Mac
scripts/smoke-executor.sh kotlin
```

`tools/strk20-capture` records transactions of the STRK20 pool. They hold a viewing key, so they stay
outside the repository; with `SNIP36_PRIVATE_CAPTURES` set to their directory the tests and the apps
use them too.

Python 3.10 and the Cairo 0 compiler are needed only to build: they compile the virtual OS program
that the library embeds.
