// What the commands of capture.mjs share: the pool, the accounts and a proof provider that proves
// on this machine instead of sending the transaction, and the viewing key in it, to a service.
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const SDK = path.join(ROOT, "build/starknet-privacy");
const WASM = path.join(ROOT, "build/browser-prover");
export const sdk = await import(path.join(SDK, "sdk/dist/index.js"));
export const { ContractDiscoveryProvider } = await import(path.join(SDK, "sdk/dist/testing/index.js"));
const { PrivacyPoolABI } = await import(path.join(SDK, "sdk/dist/internal/abi.js"));
const { getDefaultProofDetails } = await import(
  path.join(SDK, "sdk/dist/internal/proof-invocation-factory.js")
);
export const starknet = await import(path.join(SDK, "node_modules/starknet/dist/index.mjs"));
const { NETWORKS } = await import(path.join(WASM, "scripts/custom-input.mjs"));
const { proofFacts } = await import(path.join(WASM, "scripts/transaction.mjs"));

/** StarkWare's shared pool and the network it is on. */
export const POOL = "0x040337b1af3c663e86e333bab5a4b28da8d4652a15a69beee2b677776ffe812a";
export const STRK = "0x04718f5a0fc34cc1af16a1cdee98ffb20c31f5cd61d6ab07201858f4287c938d";
export const USDC = "0x033068f6539f8e6e6b131e6b2b814e6c34a5224bc66947c47dab9dfee93b35fb";
export const CHAIN_ID = "0x534e5f4d41494e"; // SN_MAIN
// custom-run.mjs reads state only from the nodes it allows; the same one serves discovery.
export const RPC = "https://api.zan.top/public/starknet-mainnet/rpc/v0_10";

if (!process.env.STRK20_HOME)
  throw Error("STRK20_HOME must name a private directory outside the repository");
export const home = path.resolve(process.env.STRK20_HOME);
if (path.relative(ROOT, home).split(path.sep)[0] !== "..")
  throw Error("STRK20_HOME must be outside the repository: it holds keys");
export const captures = path.join(home, "captures");

// The public node drops bursts of reads. Those are asked again; a transaction never is.
async function patientFetch(url, options) {
  for (let wait = 1000; ; wait *= 2) {
    const last = wait > 8000 || /starknet_add/.test(options.body);
    try {
      const response = await fetch(url, options);
      if (last || !(response.status === 429 || /-32007|-32005/.test(await response.clone().text())))
        return response;
    } catch (error) {
      if (last) throw error;
    }
    await new Promise((done) => setTimeout(done, wait));
  }
}
export const provider = new starknet.RpcProvider({ nodeUrl: RPC, baseFetch: patientFetch });
export const poolContract = new starknet.Contract({
  abi: PrivacyPoolABI,
  address: POOL,
  providerOrAccount: provider,
});

/** keys/NAME.json: {address, privateKey, viewingKey}; the funder has no viewing key. */
export function user(name) {
  const { address, privateKey, viewingKey } = JSON.parse(
    readFileSync(path.join(home, "keys", `${name}.json`), "utf8"),
  );
  const account = new starknet.Account({ provider, address, signer: privateKey, cairoVersion: "1" });
  return { address, account, viewingKey: viewingKey && BigInt(viewingKey) };
}

export const discovery = () => new ContractDiscoveryProvider(poolContract);

export function transfersOf(who, provingProvider) {
  return sdk.createPrivateTransfers({
    account: who.account,
    viewingKeyProvider: { getViewingKey: async () => who.viewingKey },
    provingProvider,
    discoveryProvider: discovery(),
    poolContractAddress: POOL,
  });
}

const sha256 = (bytes) => createHash("sha256").update(bytes).digest("hex");
const run = (command, args, options = {}) =>
  execFileSync(command, args, {
    cwd: ROOT,
    encoding: "utf8",
    maxBuffer: 64 << 20,
    stdio: ["ignore", "pipe", "inherit"],
    ...options,
  });

/** The one L2 to L1 message the pool sends: [class hash, ...server actions]. */
function poolMessage(callInfo) {
  const found = [];
  (function walk(call) {
    for (const { message } of call?.execution?.l2_to_l1_messages ?? [])
      found.push(message.payload);
    for (const inner of call?.inner_calls ?? []) walk(inner);
  })(callInfo);
  if (found.length !== 1) throw Error(`expected one message from the pool, found ${found.length}`);
  return found[0];
}

/** The proof of a recorded transaction, as the SDK takes it from a proving service. */
export function recorded(name) {
  const work = path.join(captures, `${name}.run`);
  const pin = JSON.parse(readFileSync(path.join(captures, "pins.json"), "utf8"))[name];
  for (const [file, expected] of [["native.pie.zip", pin.pie_sha256], ["proof.bin", pin.proof_sha256]])
    if (sha256(readFileSync(path.join(work, file))) !== expected)
      throw Error(`${name}: ${file} is not of the last complete recording`);
  const json = (file) => JSON.parse(readFileSync(path.join(work, file), "utf8"));
  return {
    data: readFileSync(path.join(work, "proof.bin")).toString("base64"),
    output: poolMessage(json("execution.json").execution.execution.execute_call_info),
    proofFacts: proofFacts(json("output_preimage.json")),
  };
}

/**
 * Records the transaction as captures/NAME.json with the browser's executor, makes the PIE again
 * with the native one, requires the same bytes, proves it and pins both hashes.
 */
export class LocalProofProvider {
  constructor(name) {
    this.name = name;
  }
  async getDefaultDetails() {
    return getDefaultProofDetails(CHAIN_ID);
  }
  async prove(invocation, blockId) {
    if (typeof blockId !== "number") throw Error("a capture needs a fixed block number");
    const { type, version, ...transaction } = invocation;
    if (type !== "INVOKE" || version !== "0x3") throw Error("expected an Invoke V3");
    const work = path.join(captures, `${this.name}.run`);
    rmSync(work, { recursive: true, force: true }); // no file of an earlier recording survives
    mkdirSync(work, { recursive: true, mode: 0o700 });
    const input = {
      request: {
        captured_chain_id: CHAIN_ID,
        chain_info: {
          chain_id: NETWORKS.mainnet.chain_id,
          fee_token_addresses: {
            eth_fee_token_address: NETWORKS.mainnet.eth_fee_token_address,
            strk_fee_token_address: starknet.num.cleanHex(STRK),
          },
          is_l3: false,
        },
        transaction,
      },
      source: { endpoint: RPC, block_id: { block_number: blockId } },
    };
    writeFileSync(path.join(work, "browser-input.json"), JSON.stringify(input), { mode: 0o600 });
    const started = Date.now();
    const log = run(
      process.execPath,
      ["scripts/custom-run.mjs", ...(process.env.BROWSER_PROOF ? [] : ["--execution-only"])],
      { cwd: WASM, env: { ...process.env, RUN_DIR: work } },
    );
    const receipt = JSON.parse(readFileSync(path.join(work, "execution.json"), "utf8"));
    const reads = receipt.proof_input.storage_reads.length;
    const steps = JSON.parse(readFileSync(path.join(work, "execution-resources.json"), "utf8"))
      .virtual_os.n_steps;
    console.log(`browser: PIE in ${((Date.now() - started) / 1000).toFixed(0)} s, ` +
      `${steps} steps, ${reads} storage reads, ${receipt.class_input.length} classes`);
    const file = path.join(captures, `${this.name}.json`);
    writeFileSync(file, JSON.stringify(receipt), { mode: 0o600 });

    const pie = path.join(work, "native.pie.zip");
    run(path.join(ROOT, "executor/target/release/examples/execute_capture"), [file, pie]);
    const pieSha = sha256(readFileSync(pie));
    if (pieSha !== receipt.report.pie_sha256) throw Error("the native PIE is not the browser's");
    console.log(`native: the same PIE, ${pieSha}`);

    const report = JSON.parse(
      run(path.join(ROOT, "target/phone/examples/prove_fixture"), [pie, "0", work]),
    );
    const proof = readFileSync(path.join(work, "proof.bin"));
    const proofSha = sha256(proof);
    if (proofSha !== report.proof_sha256) throw Error("the proof written is not the one verified");
    console.log(`native: proved in ${(report.prove_ms / 1000).toFixed(1)} s, verified, ${proofSha}`);
    if (process.env.BROWSER_PROOF) {
      const theirs = JSON.parse(readFileSync(path.join(work, "proof.json"), "utf8")).report;
      if (theirs.proof_sha256 !== proofSha) throw Error("the native proof is not the browser's");
      console.log("browser: the same proof");
    }
    this.pin({ file: `${this.name}.json`, pie_sha256: pieSha, proof_sha256: proofSha });
    return recorded(this.name);
  }
  pin(entry) {
    const file = path.join(captures, "pins.json");
    let pins = {};
    try {
      pins = JSON.parse(readFileSync(file, "utf8"));
    } catch {}
    writeFileSync(file, JSON.stringify({ ...pins, [this.name]: entry }, null, 2) + "\n", {
      mode: 0o600,
    });
  }
}
