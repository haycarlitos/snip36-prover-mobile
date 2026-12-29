# strk20-capture

Records private transactions of the STRK20 pool on mainnet in the format the executor takes, and
proves them on this machine. StarkWare's SDK builds and signs them; the provider in `lib.mjs`
replaces its proving service, so the viewing key in the transaction does not leave the machine.
The exception is `deposit`: it needs a screening signature that only a service gives.

For each recorded transaction the tool requires that the native PIE is the browser's, byte for
byte, verifies the proof, and writes both hashes to `pins.json`, next to the captures.

**A capture holds a mainnet viewing key and a signature. Never publish one.** They live outside
this repository, in the directory `STRK20_HOME` names; the tool refuses one inside it.

## Setup

```sh
# StarkWare's SDK, tag PRIVACY-0.14.4-RC.2
git clone https://github.com/starkware-libs/starknet-privacy build/starknet-privacy
git -C build/starknet-privacy checkout f7fb72a9a7d0cb1a2ad447fec55c1207029ae093
(cd build/starknet-privacy && npm ci -w sdk --ignore-scripts && npm run build -w sdk)

# The browser prover, at the release v2.3.1
git clone https://github.com/starknet-innovation/snip-36-prover-wasm build/browser-prover
git -C build/browser-prover checkout 364b73c
(cd build/browser-prover && npm ci && npm run demo:build && npx playwright install chromium-headless-shell)

# The two native steps. Their sources first: docs/executor.md says what these need
scripts/prepare-sources.sh
PYTHON310=/path/to/python3.10 scripts/prepare-executor.sh
scripts/executor-cargo.sh build --locked --release --example execute_capture
cargo build --locked --profile phone -p snip36-prover-core --example prove_fixture
```

`STRK20_HOME/keys/` holds `sender.json` and `recipient.json`, `{address, privateKey, viewingKey}`
of two deployed accounts registered in the pool, and `funder.json` without the last field.

## Use

```sh
STRK20_HOME=~/.snip36-strk20 node tools/strk20-capture/capture.mjs status
STRK20_HOME=~/.snip36-strk20 node tools/strk20-capture/capture.mjs rehearsal
```

Both are free, and so is `transfer`, once the sender has a private note. `capture.mjs` lists the
commands that send transactions and what they spend.

Nodes keep the state proofs of recent blocks only, and the pool takes proofs up to 450 blocks old,
12 of which have passed when a recording starts: submit a transfer soon after recording it. The capture itself can be executed and proved at any time.

To measure a capture on a phone, or to run the executor's tests on it:

```sh
export SNIP36_PRIVATE_CAPTURES=~/.snip36-strk20/captures
SNIP36_CAPTURE=strk20-channel scripts/run-ios-app.sh NAME
scripts/executor-cargo.sh test --locked --release
```
