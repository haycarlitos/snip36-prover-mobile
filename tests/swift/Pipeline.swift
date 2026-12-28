// Both libraries in one process and one Swift module, as an app links them (scripts/smoke-executor.sh):
// capture, PIE, proof, verification, and the two hashes in executor/pins.json.
import CryptoKit
import Foundation

struct Capture: Decodable {
    let proofInput, classInput, request: String
}

func hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

@main
struct Pipeline {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 4 else { fatalError("usage: Pipeline CAPTURE PIE_SHA256 PROOF_SHA256") }
        let c = try JSONDecoder().decode(Capture.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
        print("libraries: \(version()); \(executorVersion())")

        do {
            _ = try execute(proofInput: Data(c.proofInput.utf8), classInput: Data(c.classInput.utf8), request: Data("{".utf8))
            fatalError("malformed JSON executed")
        } catch ExecutorError.InvalidInput {}

        let e = try execute(proofInput: Data(c.proofInput.utf8), classInput: Data(c.classInput.utf8), request: Data(c.request.utf8))
        print("PIE: \(e.pieZip.count) bytes, preexecute \(e.preexecuteMs) ms, virtual OS \(e.virtualOsMs) ms, peak rss \(peakRssBytes() / 1_000_000) MB")
        precondition(hex(e.pieZip) == args[2], "PIE hash differs")

        let p = try provePie(pieZip: e.pieZip, options: ProveOptions(threads: 0, exactPool: true, stackMib: 64))
        try verify(proof: p.proof, outputPreimage: p.outputPreimage)
        print("proof: \(p.proveMs) ms, verified, peak rss \(peakRssBytes() / 1_000_000) MB")
        precondition(hex(p.proof) == args[3], "proof hash differs")
        print("OK: transaction to proof, both byte-identical to the browser's")
    }
}
