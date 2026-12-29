// Records private transactions of the STRK20 pool on mainnet, as the executor takes them.
//
//   STRK20_HOME=DIR node tools/strk20-capture/capture.mjs COMMAND
//
//   status      balances, registration and private notes of both accounts. Reads only.
//   rehearsal   sender opens a channel to recipient: the pool and the account run for real and no
//               balance is needed. Records, executes, proves. Sends nothing.
//   transfer    the same for 0.005 USDC from sender to recipient. Sender needs a private note.
//
// These send transactions on mainnet and spend STRK (the pool's fee, and gas):
//
//   fund        funder gives sender what the next two need: FUND_STRK and the 0.02 USDC
//   deposit     sender puts 0.02 USDC in the pool. Needs STARKSCAN_API_KEY, see submit.mjs.
//   submit      sends the recorded transfer with its proof, within some 430 blocks of recording it
//   sweep       sender returns its STRK to funder
//
// DIR/keys/{sender,recipient}.json hold {address, privateKey, viewingKey}, funder.json without the last;
// captures go to
// DIR/captures. A capture holds the sender's viewing key: never publish one.
import { existsSync } from "node:fs";
import path from "node:path";
import * as lib from "./lib.mjs";
import { RelayProofProvider, approve, send, submit, transferCall } from "./submit.mjs";

const { provider, discovery, user, transfersOf, STRK, USDC } = lib;
const DEPOSIT = 20_000n; // 0.02 USDC
const TRANSFER = 5_000n;
const MAX_FEE = 7n * 10n ** 18n; // per transaction with a proof
const OPTIONS = { autoDiscover: { notes: "refresh", channels: "refresh" }, autoSetup: true };
const units = (amount, decimals) => Number(amount) / 10 ** decimals;

async function balance(token, address) {
  const [low, high] = await provider.callContract({
    contractAddress: token,
    entrypoint: "balanceOf",
    calldata: [address],
  });
  return BigInt(low) + (BigInt(high) << 128n);
}

/** A block old enough for the network to know its hash when the proof arrives. */
const provingBlock = async () => (await provider.getBlockNumber()) - 12;

const commands = {
  async status() {
    for (const name of ["sender", "recipient"]) {
      const who = user(name);
      const registered = BigInt(await lib.poolContract.get_public_key(who.address)) !== 0n;
      const { notes } = await discovery().discoverNotes(BigInt(who.address), who.viewingKey, {
        tokens: [BigInt(USDC)],
      });
      const mine = notes.get(BigInt(USDC)) ?? [];
      console.log(
        `${name}: ${units(await balance(STRK, who.address), 18).toFixed(3)} STRK, ` +
          `${units(await balance(USDC, who.address), 6)} USDC, registered ${registered}, ` +
          `private USDC notes [${mine.map((note) => units(note.amount, 6)).join(", ")}]`,
      );
    }
  },

  async rehearsal() {
    const sender = user("sender");
    await transfersOf(sender, new lib.LocalProofProvider("strk20-channel"))
      .build({ autoDiscover: { notes: "refresh", channels: "refresh" } })
      .setup(user("recipient").address)
      .execute({ provingBlockId: await provingBlock() });
  },

  async fund() {
    if (!/^\d+(\.\d{1,3})?$/.test(process.env.FUND_STRK ?? ""))
      throw Error("FUND_STRK must be an amount with at most three decimals");
    const strk = BigInt(Math.round(Number(process.env.FUND_STRK) * 1000)) * 10n ** 15n;
    if (strk === 0n) throw Error("FUND_STRK must be positive");
    const { address } = user("sender");
    await send("fund", user("funder").account, [
      transferCall(STRK, address, strk),
      transferCall(USDC, address, DEPOSIT),
    ]);
  },

  async deposit() {
    const sender = user("sender");
    await approve(sender.account, [{ token: USDC, amount: DEPOSIT }]);
    const { callAndProof } = await transfersOf(sender, new RelayProofProvider("deposit"))
      .build(OPTIONS)
      .with(USDC, (usdc) => usdc.deposit({ amount: DEPOSIT }).surplusTo(sender.address))
      .execute({ provingBlockId: await provingBlock() });
    await submit("deposit", sender.account, callAndProof, MAX_FEE);
  },

  async transfer() {
    const sender = user("sender");
    await transfersOf(sender, new lib.LocalProofProvider("strk20-mainnet"))
      .build({ ...OPTIONS, autoSelectNotes: "naive" })
      .with(USDC, (usdc) =>
        usdc
          .transfer({ recipient: user("recipient").address, amount: TRANSFER })
          .surplusTo(sender.address),
      )
      .execute({ provingBlockId: await provingBlock() });
  },

  async submit() {
    const { account } = user("sender");
    const proof = lib.recorded("strk20-mainnet");
    // The message is [class hash, ...server actions]; 0x1 is None: only deposits are screened.
    const calldata = [...proof.output.slice(1), "0x1"];
    const call = { contractAddress: lib.POOL, entrypoint: "apply_actions", calldata };
    await approve(account);
    await submit("transfer", account, { call, proof }, MAX_FEE);
  },

  async sweep() {
    const { address, account } = user("sender");
    const reserve = 5n * 10n ** 17n; // pays for this transaction
    const amount = (await balance(STRK, address)) - reserve;
    if (amount > 0n)
      await send("sweep", account, [transferCall(STRK, user("funder").address, amount)]);
  },
};

const command = commands[process.argv[2]];
if (!command) throw Error(`commands: ${Object.keys(commands).join(", ")}`);
if (!existsSync(path.join(lib.home, "keys"))) throw Error("STRK20_HOME has no keys directory");
await command();
