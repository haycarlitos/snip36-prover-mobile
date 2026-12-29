// The part that spends: approve, simulate with the proof, send once, check what the pool did.
import * as lib from "./lib.mjs";

const { provider, starknet, POOL, STRK } = lib;
const { cairo, CallData } = starknet;

export const transferCall = (token, to, amount) => ({
  contractAddress: token,
  entrypoint: "transfer",
  calldata: CallData.compile([to, cairo.uint256(amount)]),
});
const approveCall = (token, amount) => ({
  contractAddress: token,
  entrypoint: "approve",
  calldata: CallData.compile([POOL, cairo.uint256(amount)]),
});

const strk = (amount) => (Number(amount) / 1e18).toFixed(3);
const MAX_POOL_FEE = 5n * 10n ** 18n; // it was 4.5 STRK in December 2026; its admin can change it
const MAX_PLAIN_FEE = 10n ** 18n;

export async function poolFee() {
  const fee = BigInt(await lib.poolContract.get_fee_amount());
  if (fee > MAX_POOL_FEE) throw Error(`the pool now charges ${strk(fee)} STRK; nothing sent`);
  return fee;
}

/** Signs and sends once, if the most it can cost is within the limit. */
async function sendWithin(label, account, calls, maxFee, details = {}) {
  const { overall_fee, resourceBounds } = await account.estimateInvokeFee(calls, { ...details, tip: 0n });
  const most = Object.values(resourceBounds).reduce(
    (sum, { max_amount, max_price_per_unit }) => sum + max_amount * max_price_per_unit,
    0n,
  );
  console.log(`${label}: simulated, fee ${strk(overall_fee)} STRK, at most ${strk(most)}`);
  if (most > maxFee) throw Error(`${label}: the fee could pass the limit; not sent`);
  const { transaction_hash } = await account.execute(calls, { ...details, tip: 0n, resourceBounds });
  // Before waiting: if the wait fails, look this up instead of sending again.
  console.log(`${label}: sent ${transaction_hash}`);
  return confirmed(label, transaction_hash);
}

async function confirmed(label, hash) {
  const receipt = await provider.waitForTransaction(hash);
  if (!receipt.isSuccess()) throw Error(`${label} reverted: ${hash} ${receipt.revert_reason}`);
  console.log(`${label}: ${hash}, fee ${strk(BigInt(receipt.actual_fee.amount))} STRK`);
  return receipt;
}

/** Plain calls, no proof. */
export async function send(label, account, calls) {
  return sendWithin(label, account, calls, MAX_PLAIN_FEE);
}

/** The pool pulls the fee and any deposit from the caller: allow exactly that. */
export async function approve(account, deposits = []) {
  const amounts = new Map([[STRK, await poolFee()]]);
  for (const { token, amount } of deposits) amounts.set(token, (amounts.get(token) ?? 0n) + amount);
  await send("approve", account, [...amounts].map(([token, amount]) => approveCall(token, amount)));
}

/** Sends apply_actions with its proof, once, and only if the simulation accepts it. */
export async function submit(label, account, { call, proof }, maxFee) {
  const receipt = await sendWithin(label, account, [call], maxFee, {
    proof: proof.data,
    proofFacts: proof.proofFacts,
  });
  const events = receipt.events.filter((event) => BigInt(event.from_address) === BigInt(POOL));
  if (events.length === 0) throw Error(`${label}: the pool emitted nothing`);
  console.log(`${label}: ${events.length} pool events`);
}

/**
 * A deposit needs a screening signature, which only a service gives: Starkscan's relay proves it
 * and returns both. The service sees the viewing key of the account that deposits.
 */
export class RelayProofProvider extends lib.LocalProofProvider {
  async prove(transaction, blockId) {
    const key = process.env.STARKSCAN_API_KEY;
    if (!key) throw Error("a deposit needs STARKSCAN_API_KEY");
    const url = "https://api.starkscan.co/v1/SN_MAIN/prove";
    const headers = { "X-Starkscan-Api-Key": key, "Content-Type": "application/json" };
    const answer = async (response) => {
      const body = await response.json().catch(() => ({}));
      if (!response.ok)
        throw Error(`relay ${response.status}: ${JSON.stringify(body.error ?? body.code ?? "")}`);
      return body;
    };
    let job = await answer(
      await fetch(url, {
        method: "POST",
        headers: { ...headers, "Idempotency-Key": `strk20-capture-${blockId}-${Date.now()}` },
        body: JSON.stringify({ block_id: { block_number: blockId }, transaction }),
      }),
    );
    const { jobId } = job;
    for (const end = Date.now() + 600_000; !job.result && !job.terminal && Date.now() < end; ) {
      await new Promise((done) => setTimeout(done, 1000 * Math.max(2, job.pollAfterSeconds ?? 5)));
      job = await answer(await fetch(`${url}/${jobId}`, { headers }));
    }
    const { result } = job;
    if (!result?.proof) throw Error(`relay job ${job.status}: ${JSON.stringify(job.error ?? "")}`);
    if (!result.additional_data?.signature) throw Error("the relay gave no screening signature");
    const messages = result.l2_to_l1_messages.filter(
      (message) => BigInt(message.from_address) === BigInt(POOL),
    );
    if (messages.length !== 1) throw Error("expected one message from the pool");
    return {
      data: result.proof,
      output: messages[0].payload,
      proofFacts: result.proof_facts,
      additionalData: result.additional_data,
    };
  }
}
