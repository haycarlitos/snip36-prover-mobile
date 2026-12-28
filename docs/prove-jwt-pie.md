# Proving Kamui's real login (prove_jwt) on a phone

The phone measurements in `results/` use the public STRK20 fixtures. Step 3 of
starknet-innovation/kamui#44 asks for the proof Kamui actually makes at sign-in: the `prove_jwt`
execution over a Google id token and the user's pepper. Kamui keeps neither on disk, so the PIE
has to be taken from a live measuring sign-in. This is the route, end to end.

**Update, 2026-12-28:** the login was measured with two PIEs made from an invented login instead,
so no real token or pepper was involved; results in `results/README.md`, last section. The
export below was not needed for that and kamui#212 is not merged.

## 1. Get the PIE and the browser's proof out of the keychain

The keychain's measuring sign-in (`KAMUI_MEASURE_PROOF=1`, Sepolia only, issue #44 step 1) makes
the login proof and stops before anything is sent. The fork branch `keychain-measure-pie-export`
(haycarlitos/kamui, worktree `~/dev/kamui-pie-export`) adds `KAMUI_EXPORT_PIE=1`: with it, the
measuring sign-in also downloads two files from the page,

- `kamui-login-<time>.pie.zip`: the Cairo PIE the execution worker made (the same bytes it hands
  to the prover worker), and
- `kamui-login-<time>.proof.bin`: the proof the browser made from it.

Nothing is stored in the browser and nothing is sent; the setting is refused without
`KAMUI_MEASURE_PROOF=1`, so it exists on Sepolia only. The page says the files hold the sign-in
token and the pepper. `keychain/tests/measure.spec.ts` covers the downloads and that no request
leaves the page.

Two ways to run it:

- **On the Foundation's Sepolia keychain**, once the branch is merged and Adrien sets both
  variables for a day: sign in at sepolia.kamui.page with "Measure with Google" from desktop
  Chrome, with an account that already exists there. This is the simple way.
- **On a local keychain** (`bun run server.ts` with `KAMUI_MEASURE_PROOF=1 KAMUI_EXPORT_PIE=1`,
  CHAIN_ID SN_SEPOLIA, `KEYCHAIN_PROVER=v2.0.1` (what sepolia.kamui.page serves since kamui#201; same circuit, header and PIE as v2.0.0), `PEPPER_URL=https://pepper-sepolia.kamui.page`
  and the public Google client id from sepolia.kamui.page/config.json). Two things outside this
  repo have to allow it, checked on 2026-12-23: the Sepolia pepper service answers
  `ORIGIN_NOT_ALLOWED` to `http://localhost:5173`, and whether the Google client accepts
  `http://localhost:5173/callback` can only be seen by trying a sign-in (Google checks the
  redirect after the account is chosen). Both are the operator's settings.

The files hold a live id token (valid for about an hour) and the account's pepper. Keep them on
the measuring computer and the phones, never in a repository or a message, and delete them when
the measurement is done. `*.pie.zip` and `*.proof.bin` are gitignored here.

## 2. Prove the same PIE on the phones

Both measurement apps take a PIE from the device instead of the bundled fixture when a file of
the requested name is there, so no rebuild is needed:

    # Android (adb over USB or Wi-Fi): pushes the file into the app's files dir, proves it
    SNIP36_PIE=~/Downloads/kamui-login-<time>.pie.zip \
      scripts/run-android-app.sh galaxy-prove_jwt-Tall 0 true app kamui-login.pie.zip

    # iOS (devicectl, over USB or Wi-Fi): copies the file into the app's Documents, proves it
    SNIP36_PIE=~/Downloads/kamui-login-<time>.pie.zip \
      scripts/run-ios-app.sh ipad-prove_jwt-Tall 0 1 kamui-login

The result JSON records `fixture`, where the PIE came from (`files`/`documents` against
`assets`/`bundle`) and the PIE's sha256, so a run on the wrong file is visible.

## 3. Check it is the same proof

`stock_hash` is false for anything but the public transfer fixture; the check for a prove_jwt run
is against the browser's proof of the same PIE:

    shasum -a 256 ~/Downloads/kamui-login-<time>.proof.bin
    python3 -c 'import json;print(json.load(open("results/<name>/result.json"))["proof_sha256"])'  # Android
    python3 -c 'import json;print(json.load(open("results/<name>/result.json"))["proofSha256"])'   # iOS

Equal hashes mean the phone made, byte for byte, the proof the browser made, which is what the
backend's `/relay` would accept. The phone also verifies the proof itself (`verify_ms`).

## 4. Memory and time to expect

The `prove_jwt` PIE is larger than the STRK20 transfer (RSA-2048 signature check plus the JWT
parsing in Cairo), so the recursion leg is the same and the leaf is bigger. The Pixel 7a Chrome
run of step 1b peaked at 3.69 GB for it, against 2.68 to 3.34 GB for the STRK20 fixtures in the
same WASM prover. The expectation here was a similar margin natively; measured, the peak on the
phones hardly moves, and with all cores the proof takes 23 to 46% longer than the transfer on the
iPhone 12, 6 to 13% on the iPad and 6 to 24% on the Galaxy leaving out its first run
(`results/README.md`, last section).
