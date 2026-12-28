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
        /// The prover's version(): which patches it carries decides the memory figures.
        let library: String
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
        /// Set when the PIE was made on the device from a capture: one entry per execution.
        let executions: [ExecutionStats]?
        let samples: [Sample]
        /// Set when the proof failed while the process stayed alive; the other fields are then
        /// zero or empty. A Jetsam kill writes nothing (see progress.json).
        let error: String?
    }

    /// One run of the executor library. `footprintPeak` is the process peak right after it.
    struct ExecutionStats: Codable {
        let library: String
        let pieSha256: String
        let pieBytes: Int
        let preexecuteMs: UInt64
        let virtualOsMs: UInt64
        let wallMs: UInt64
        let footprintPeak: UInt64
    }

    /// NAME.capture.json from scripts/split-capture.py: the three inputs of execute().
    struct Capture: Decodable {
        let proofInput, classInput, request: String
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
    ///
    /// `executions` > 0: the input is Documents/<fixture>.capture.json instead of a PIE. It is
    /// executed that many times and, with `prove`, the last PIE is proved.
    func run(fixture: String, threads: UInt32, exactPool: Bool, consumePie: Bool = false, clearResults: Bool = false,
             executions: Int = 0, prove: Bool = true) {
        guard !running else { return }
        if clearResults, let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
           let old = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in old where f.lastPathComponent.hasPrefix("result-") { try? FileManager.default.removeItem(at: f) }
        }
        // A PIE copied into Documents (scripts/run-ios-app.sh with SNIP36_PIE, or devicectl copy to)
        // wins over a bundled fixture of the same name, so any PIE is measured without a rebuild.
        let suffix = executions > 0 ? "capture.json" : "pie.zip"
        let inDocuments = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("\(fixture).\(suffix)")
        let url: URL
        let pieSource: String
        if let d = inDocuments, FileManager.default.fileExists(atPath: d.path) {
            url = d; pieSource = "documents"
        } else if let b = Bundle.main.url(forResource: fixture, withExtension: suffix) {
            url = b; pieSource = "bundle"
        } else {
            status = "fixture \(fixture).\(suffix) is neither in Documents nor in the bundle (see ios/README.md)"
            return
        }
        guard let input = try? Data(contentsOf: url) else {
            status = "could not read \(url.lastPathComponent)"
            return
        }
        if consumePie && pieSource == "documents" { try? FileManager.default.removeItem(at: url) }
        let inputSha256 = Self.hex(input)
        running = true
        samples = []
        log = []
        started = Date()
        let availableAtStart = DeviceMemory.available()
        append("available before proving: \(DeviceMemory.gb(availableAtStart)) of \(DeviceMemory.gb(DeviceMemory.physicalMemory))")
        append("thermal: \(DeviceMemory.thermalState()), threads: \(threads == 0 ? "all" : String(threads)), exact pool: \(exactPool)")
        append("input: \(fixture).\(suffix) from \(pieSource), \(input.count) bytes, sha256 \(inputSha256.prefix(16))")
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
            var stats: [ExecutionStats] = []
            var pie = input
            let outcome: Swift.Result<(ProofResult, UInt64)?, Error>
            do {
                if executions > 0 {
                    let c = try JSONDecoder().decode(Capture.self, from: input)
                    for _ in 0..<executions {
                        let t = Date()
                        let e = try execute(proofInput: Data(c.proofInput.utf8), classInput: Data(c.classInput.utf8),
                                            request: Data(c.request.utf8))
                        let wall = UInt64(Date().timeIntervalSince(t) * 1000)
                        pie = e.pieZip
                        stats.append(ExecutionStats(
                            library: executorVersion(), pieSha256: Self.hex(pie), pieBytes: pie.count,
                            preexecuteMs: e.preexecuteMs, virtualOsMs: e.virtualOsMs, wallMs: wall,
                            footprintPeak: DeviceMemory.footprint().peak))
                    }
                }
                guard prove else { throw Stop.executedOnly }
                try prepare()
                let r = try provePie(pieZip: pie, options: opts)
                let t = Date()
                try verify(proof: r.proof, outputPreimage: r.outputPreimage)
                outcome = .success((r, UInt64(Date().timeIntervalSince(t) * 1000)))
            } catch Stop.executedOnly {
                outcome = .success(nil)
            } catch {
                outcome = .failure(error)
            }
            let executed = stats, pieSha256 = executions > 0 ? (stats.last?.pieSha256 ?? "") : inputSha256
            Task { @MainActor in
                self?.finish(outcome, threads: threads, exactPool: exactPool, availableAtStart: availableAtStart,
                             fixture: fixture, pieSource: pieSource, pieSha256: pieSha256,
                             executions: executions > 0 ? executed : nil)
            }
        }
    }

    private enum Stop: Error { case executedOnly }

    nonisolated private static func hex(_ d: Data) -> String {
        SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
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

    private func finish(_ outcome: Swift.Result<(ProofResult, UInt64)?, Error>, threads: UInt32,
                        exactPool: Bool, availableAtStart: UInt64,
                        fixture: String, pieSource: String, pieSha256: String, executions: [ExecutionStats]?) {
        timer?.invalidate()
        timer = nil
        UIApplication.shared.isIdleTimerDisabled = false
        running = false
        sample()
        for e in executions ?? [] {
            append("executed in \(e.wallMs) ms (\(e.preexecuteMs) + \(e.virtualOsMs)), PIE sha256 \(e.pieSha256.prefix(16)), peak \(DeviceMemory.gb(e.footprintPeak))")
        }
        /// A result without a proof: a failure, or a run that only executes.
        func saveWithoutProof(error: String?) {
            save(Result(
                device: UIDevice.current.model + " " + modelIdentifier(),
                system: UIDevice.current.systemName + " " + UIDevice.current.systemVersion,
                library: version(),
                physicalMemory: DeviceMemory.physicalMemory, availableAtStart: availableAtStart,
                threads: threads, exactPool: exactPool, pieSteps: 0, precomputesMs: 0, proveMs: 0, verifyMs: 0,
                proofSha256: "", proofLen: 0, headerHex: "",
                footprintPeak: DeviceMemory.footprint().peak, thermalAtEnd: DeviceMemory.thermalState(),
                launchArguments: Array(ProcessInfo.processInfo.arguments.dropFirst()),
                fixture: fixture, pieSource: pieSource, pieSha256: pieSha256, executions: executions,
                samples: samples, error: error))
        }
        switch outcome {
        case .failure(let e):
            status = "failed: \(e)"
            append(status)
            // Leave a result behind so the script stops waiting and records the failure.
            saveWithoutProof(error: "\(e)")
        case .success(nil):
            status = "executed \(executions?.count ?? 0) times"
            append(status)
            saveWithoutProof(error: nil)
        case .success(let (r, verifyMs)?):
            let sha = Self.hex(r.proof)
            let hdr = r.proof.prefix(Int(headerLen())).map { String(format: "%02x", $0) }.joined()
            let result = Result(
                device: UIDevice.current.model + " " + modelIdentifier(),
                system: UIDevice.current.systemName + " " + UIDevice.current.systemVersion,
                library: version(),
                physicalMemory: DeviceMemory.physicalMemory, availableAtStart: availableAtStart,
                threads: threads, exactPool: exactPool, pieSteps: r.pieSteps,
                precomputesMs: r.precomputesMs, proveMs: r.proveMs, verifyMs: verifyMs,
                proofSha256: sha, proofLen: r.proof.count, headerHex: hdr,
                footprintPeak: DeviceMemory.footprint().peak, thermalAtEnd: DeviceMemory.thermalState(),
                launchArguments: Array(ProcessInfo.processInfo.arguments.dropFirst()),
                fixture: fixture, pieSource: pieSource, pieSha256: pieSha256, executions: executions,
                samples: samples, error: nil)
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
