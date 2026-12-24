import Foundation
import UIKit
import CryptoKit

/// One measured proof: samples memory and thermal state every second while the prover runs on a
/// background thread, then verifies on device and writes result.json to the app's Documents
/// folder (visible in Files and over USB thanks to UIFileSharingEnabled).
@MainActor
final class ProverRunner: ObservableObject {
    struct Sample: Codable {
        let t: Double
        let footprint: UInt64
        let available: UInt64
        let thermal: String
    }

    struct Result: Codable {
        let device: String
        let system: String
        let physicalMemory: UInt64
        let availableAtStart: UInt64
        let threads: UInt32
        let exactPool: Bool
        let pieSteps: UInt64
        let precomputesMs: UInt64
        let proveMs: UInt64
        let verifyMs: UInt64
        let proofSha256: String
        let proofLen: Int
        let headerHex: String
        let footprintPeak: UInt64
        let thermalAtEnd: String
        let launchArguments: [String]
        /// The PIE that was proved: its name, whether it came from Documents or the bundle, and its hash.
        let fixture: String
        let pieSource: String
        let pieSha256: String
        let samples: [Sample]
        /// Set when the proof failed while the process stayed alive; the other fields are then
        /// zero or empty. A Jetsam kill writes nothing (see progress.json).
        let error: String?
    }

    @Published var status = "idle"
    @Published var log: [String] = []
    @Published var running = false
    @Published var footprintNow: UInt64 = 0
    @Published var availableNow: UInt64 = DeviceMemory.available()
    @Published var lastResult: Result?

    private var timer: Timer?
    private var samples: [Sample] = []
    private var started = Date()

    func refresh() {
        footprintNow = DeviceMemory.footprint().now
        availableNow = DeviceMemory.available()
    }

    func note(_ line: String) { append(line) }

    /// `consumePie`: delete Documents/<fixture>.pie.zip after reading it (a script-pushed PIE must
    /// not shadow the bundled fixture of the same name in later runs). Autostart also removes old
    /// result files first, so a run's result is never mistaken for an earlier one.
    func run(fixture: String, threads: UInt32, exactPool: Bool, consumePie: Bool = false, clearResults: Bool = false) {
        guard !running else { return }
        if clearResults, let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
           let old = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in old where f.lastPathComponent.hasPrefix("result-") { try? FileManager.default.removeItem(at: f) }
        }
        // A PIE copied into Documents (scripts/run-ios-app.sh with SNIP36_PIE, or devicectl copy to)
        // wins over a bundled fixture of the same name, so any PIE is measured without a rebuild.
        let inDocuments = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("\(fixture).pie.zip")
        let url: URL
        let pieSource: String
        if let d = inDocuments, FileManager.default.fileExists(atPath: d.path) {
            url = d; pieSource = "documents"
        } else if let b = Bundle.main.url(forResource: fixture, withExtension: "pie.zip") {
            url = b; pieSource = "bundle"
        } else {
            status = "fixture \(fixture).pie.zip is neither in Documents nor in the bundle (see ios/README.md)"
            return
        }
        guard let pie = try? Data(contentsOf: url) else {
            status = "could not read \(url.lastPathComponent)"
            return
        }
        if consumePie && pieSource == "documents" { try? FileManager.default.removeItem(at: url) }
        let pieSha256 = SHA256.hash(data: pie).map { String(format: "%02x", $0) }.joined()
        running = true
        samples = []
        log = []
        started = Date()
        let availableAtStart = DeviceMemory.available()
        append("available before proving: \(DeviceMemory.gb(availableAtStart)) of \(DeviceMemory.gb(DeviceMemory.physicalMemory))")
        append("thermal: \(DeviceMemory.thermalState()), threads: \(threads == 0 ? "all" : String(threads)), exact pool: \(exactPool)")
        append("PIE: \(fixture).pie.zip from \(pieSource), \(pie.count) bytes, sha256 \(pieSha256.prefix(16))")
        UIApplication.shared.isIdleTimerDisabled = true
        status = "proving"
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }

        progressHeader = ["fixture": fixture, "pieSource": pieSource, "threads": Int(threads), "exactPool": exactPool,
                          "availableAtStart": Int(availableAtStart), "physicalMemory": Int(DeviceMemory.physicalMemory)]
        writeProgress()

        let opts = ProveOptions(threads: threads, exactPool: exactPool, stackMib: 64)
        // Never on the main thread: the proof blocks for a minute and needs a big stack.
        Thread.detachNewThread { [weak self] in
            let outcome: Swift.Result<(ProofResult, UInt64), Error>
            do {
                try prepare()
                let r = try provePie(pieZip: pie, options: opts)
                let t = Date()
                try verify(proof: r.proof, outputPreimage: r.outputPreimage)
                outcome = .success((r, UInt64(Date().timeIntervalSince(t) * 1000)))
            } catch {
                outcome = .failure(error)
            }
            Task { @MainActor in
                self?.finish(outcome, threads: threads, exactPool: exactPool, availableAtStart: availableAtStart,
                             fixture: fixture, pieSource: pieSource, pieSha256: pieSha256)
            }
        }
    }

    private func sample() {
        let f = DeviceMemory.footprint()
        footprintNow = f.now
        availableNow = DeviceMemory.available()
        samples.append(Sample(t: Date().timeIntervalSince(started), footprint: f.now,
                              available: availableNow, thermal: DeviceMemory.thermalState()))
        writeProgress()
    }

    private var progressHeader: [String: Any] = [:]

    /// Documents/progress.json, rewritten every second while proving, so a run that Jetsam kills
    /// still leaves its last footprint, available memory and elapsed time behind (run-ios-app.sh
    /// copies it out when the process disappears without a result).
    private func writeProgress() {
        var p = progressHeader
        let f = DeviceMemory.footprint()
        p["elapsedMs"] = Int(Date().timeIntervalSince(started) * 1000)
        p["footprintNow"] = Int(f.now)
        p["footprintPeak"] = Int(f.peak)
        p["availableNow"] = Int(DeviceMemory.available())
        p["thermal"] = DeviceMemory.thermalState()
        p["samples"] = samples.count
        guard let data = try? JSONSerialization.data(withJSONObject: p, options: [.prettyPrinted, .sortedKeys]),
              let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        try? data.write(to: dir.appendingPathComponent("progress.json"), options: .atomic)
    }

    private func finish(_ outcome: Swift.Result<(ProofResult, UInt64), Error>, threads: UInt32,
                        exactPool: Bool, availableAtStart: UInt64,
                        fixture: String, pieSource: String, pieSha256: String) {
        timer?.invalidate()
        timer = nil
        UIApplication.shared.isIdleTimerDisabled = false
        running = false
        sample()
        switch outcome {
        case .failure(let e):
            status = "failed: \(e)"
            append(status)
            // Leave a result behind so the script stops waiting and records the failure.
            save(Result(
                device: UIDevice.current.model + " " + modelIdentifier(),
                system: UIDevice.current.systemName + " " + UIDevice.current.systemVersion,
                physicalMemory: DeviceMemory.physicalMemory, availableAtStart: availableAtStart,
                threads: threads, exactPool: exactPool, pieSteps: 0, precomputesMs: 0, proveMs: 0, verifyMs: 0,
                proofSha256: "", proofLen: 0, headerHex: "",
                footprintPeak: DeviceMemory.footprint().peak, thermalAtEnd: DeviceMemory.thermalState(),
                launchArguments: Array(ProcessInfo.processInfo.arguments.dropFirst()),
                fixture: fixture, pieSource: pieSource, pieSha256: pieSha256, samples: samples,
                error: "\(e)"))
        case .success(let (r, verifyMs)):
            let sha = SHA256.hash(data: r.proof).map { String(format: "%02x", $0) }.joined()
            let hdr = r.proof.prefix(Int(headerLen())).map { String(format: "%02x", $0) }.joined()
            let result = Result(
                device: UIDevice.current.model + " " + modelIdentifier(),
                system: UIDevice.current.systemName + " " + UIDevice.current.systemVersion,
                physicalMemory: DeviceMemory.physicalMemory, availableAtStart: availableAtStart,
                threads: threads, exactPool: exactPool, pieSteps: r.pieSteps,
                precomputesMs: r.precomputesMs, proveMs: r.proveMs, verifyMs: verifyMs,
                proofSha256: sha, proofLen: r.proof.count, headerHex: hdr,
                footprintPeak: DeviceMemory.footprint().peak, thermalAtEnd: DeviceMemory.thermalState(),
                launchArguments: Array(ProcessInfo.processInfo.arguments.dropFirst()),
                fixture: fixture, pieSource: pieSource, pieSha256: pieSha256, samples: samples,
                error: nil)
            lastResult = result
            status = "proved in \(r.proveMs) ms, verified in \(verifyMs) ms"
            append(status)
            append("proof sha256 \(sha)")
            append("footprint peak \(DeviceMemory.gb(result.footprintPeak))")
            save(result)
        }
    }

    private func save(_ r: Result) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(r),
              let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let name = "result-\(Int(Date().timeIntervalSince1970)).json"
        try? data.write(to: dir.appendingPathComponent(name))
        append("saved Documents/\(name)")
    }

    private func append(_ s: String) {
        log.append(s)
    }

    private func modelIdentifier() -> String {
        var sys = utsname()
        uname(&sys)
        return withUnsafePointer(to: &sys.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) }
        }
    }
}
