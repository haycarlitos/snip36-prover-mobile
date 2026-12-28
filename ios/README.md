# iOS measurement app (ProverSpike)

A one-screen SwiftUI app that proves the STRK20 transfer fixture on the device through the UniFFI
bindings, sampling the process footprint and the thermal state every second, verifies the proof on
the device and writes `result.json` to its Documents folder. It is the iOS counterpart of
`scripts/run-android-spike.sh`.

Status (2026-12-24): builds, installs and runs on the iPad Air 5 and the iPhone 12 (killed by Jetsam there, see results/README.md) with Xcode 27.3 on macOS Tahoe
26.7.5. Results and findings in `../results/README.md` ("Inside an app process (iPad Air 5th gen").
The Swift smoke test (`scripts/smoke-swift.sh`) passes on the Mac: byte-identical proof, 13 s.

## Devices on hand

| device | chip | RAM | OS | note |
|---|---|---|---|---|
| iPad Air 5th gen (iPad13,16) | M1 | 8 GB | iPadOS 26.5 | measured: 21 to 26 s, 3.5 to 3.8 GB peak, limit 5.36 GB (8.58 GB with the entitlement) |
| iPhone 15 | A16 | 6 GB | unknown | the hard case |

What to learn on each device, in this order: `os_proc_available_memory()` at launch (the per-app
limit the kernel grants; Mopro reports about 3 GB on an iPhone 15 Pro), then whether the proof fits
under it with all threads, then with 2 and 1 threads (2.97 GB at 1 thread on the iPad), then the
same with the `increased-memory-limit` entitlement. On the iPad a free Personal Team was granted
the entitlement (it is in the Xcode-managed profile) and it raised the limit from 5.36 to 8.58 GB.

## Build and run

1. `scripts/build-ios-lib.sh` (needs a full Xcode selected with `xcode-select`): produces
   `out/ios/Snip36ProverFFI.xcframework` (device + simulator, static) and
   `out/ios/Swift/Snip36Prover.swift`. About 8 minutes on an M3 Pro. Apple's `nm` cannot read the
   archive (the objects carry an `__LLVM,__bitcode` section from a newer LLVM than Xcode's, so it
   prints "Not an int attribute"); use `xcrun objdump -t` to check the `uniffi_snip36_prover_*`
   symbols, or just link: `ld` ignores the bitcode section.
   Then `scripts/build-ios-executor.sh`, which the app also links: it produces
   `out/ios-executor/snip36_executorFFI.xcframework` (dynamic; the project embeds and signs it) and
   `out/ios-executor/Swift/Snip36Executor.swift`. It needs `scripts/prepare-executor.sh` first
   ([`docs/executor.md`](../docs/executor.md)).
2. Copy `strk20-transfer.pie.zip` (from `snip-36-prover-backend`, path in `pins.json`) into
   `ios/ProverSpike/Fixtures/`. It is gitignored.
3. `brew install xcodegen`, then in `ios/ProverSpike/`: `xcodegen generate`. The bindings are
   compiled into the app module (XcodeGen `sources`), so app code does not `import Snip36Prover`.
   `Info.plist` must carry `CFBundleExecutable`, `CFBundleIdentifier`, `CFBundleName` and
   `CFBundlePackageType` itself (XcodeGen does not inject them into a custom plist); without them
   devicectl rejects the bundle as "not a valid bundle".
4. Signing, once per Mac: open `ProverSpike.xcodeproj`, target ProverSpike > Signing &
   Capabilities > Team > your Personal Team. Xcode creates the certificate and profile and writes
   the team id into the project; copy it into `project.yml` (`DEVELOPMENT_TEAM`) so `xcodegen
   generate` keeps it. On the device: Settings > Privacy & Security > Developer Mode on, and after
   the first install Settings > General > VPN & Device Management > trust the developer app. The
   profile lasts 7 days.
5. Build and install from the Mac (UDID from `xcrun devicectl list devices`):

       xcodebuild -project ProverSpike.xcodeproj -scheme ProverSpike -configuration Release \
         -destination id=UDID -derivedDataPath /tmp/dd -allowProvisioningUpdates build
       xcrun devicectl device install app --device UDID /tmp/dd/Build/Products/Release-iphoneos/ProverSpike.app

   To measure the default limit, build once more with an empty entitlements plist:
   `CODE_SIGN_ENTITLEMENTS=/path/to/empty.entitlements` on the xcodebuild line.
   While proving, the app rewrites `Documents/progress.json` every second (elapsed, footprint
   now and peak, available memory, thermal state); if Jetsam kills the app the script copies it
   out as `results/NAME/progress.json`, and the JetsamEvent report can be pulled with
   `xcrun devicectl device copy from --device UDID --domain-type systemCrashLogs --source . --destination DIR`.
6. Run from the Mac: `scripts/run-ios-app.sh NAME [THREADS] [EXACT] [FIXTURE]` launches the app with
   `-autostart 1 -threads N -exact 0|1 -fixture NAME` (launch arguments land in `UserDefaults`), waits for the
   proof, pulls `Documents/result-*.json` with devicectl into `results/NAME/result.json` and prints
   one summary line. Keep the app in the foreground with the screen on: the runner disables the
   idle timer, but iOS kills a background process using 80% CPU for 60 s.
   `SNIP36_CAPTURE=balance` starts from a recorded transaction instead of a PIE (`-executions N
   -prove 0|1` in the app): the executor library makes the PIE on the device, `SNIP36_EXECUTIONS`
   times, and `SNIP36_PROVE=0` stops there. Hashes are compared with `executor/pins.json`.
   To compare with a browser prover on the same device, `-openURL URL` makes the app hand a page
   to Safari instead of proving: `xcrun devicectl device process launch --device UDID
   --terminate-existing org.snip36.proverspike -- -openURL "https://..."`. The Safari runs in
   `results/README.md` were started this way (`results/iphone12-safari-threaded-v2.3.1/` has the
   page and its server).
7. Without the Mac: tap "Prove" in the app. Results: Files app > On My iPad > Prover Spike, or
   Finder > device > Files. If the app dies without a result, the Jetsam report is in Settings >
   Privacy & Security > Analytics & Improvements > Analytics Data (`JetsamEvent-*.ips`), or
   `idevicecrashreport -e DIR` (brew `libimobiledevice`): copy it next to the result.

## What the app records

`result.json`: device model, OS, physical RAM, `os_proc_available_memory` before proving, threads,
exact pool flag, PIE steps, precomputes / prove / verify ms, proof length, sha256 (compare with
`pins.json`), 35-byte header, `phys_footprint` peak (`ledger_phys_footprint_peak`, the figure
Jetsam uses), thermal state at the end, the launch arguments, and one sample per second (footprint, available,
thermal).
