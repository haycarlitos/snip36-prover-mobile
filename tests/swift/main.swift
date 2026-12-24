// Smoke test of the Swift bindings on macOS (scripts/smoke-swift.sh): the same steps as the
// Kotlin one, compiled with the Command Line Tools' swiftc against the host dylib.
import Foundation
import CryptoKit

let args = CommandLine.arguments
guard args.count >= 3 else {
    FileHandle.standardError.write("usage: Smoke PIE_ZIP EXPECTED_SHA256 [THREADS]\n".data(using: .utf8)!)
    exit(2)
}
let pie = try Data(contentsOf: URL(fileURLWithPath: args[1]))
let expected = args[2]
let threads = args.count > 3 ? UInt32(args[3]) ?? 0 : 0
print("library: \(version())")
print("header length: \(headerLen())")

try prepare()
let result = try provePie(pieZip: pie, options: ProveOptions(threads: threads, exactPool: true, stackMib: 64))
let sha = SHA256.hash(data: result.proof).map { String(format: "%02x", $0) }.joined()
let hdr = header(proof: result.proof).map { String(format: "%02x", $0) }.joined()
print("pie steps: \(result.pieSteps), precomputes \(result.precomputesMs) ms, prove \(result.proveMs) ms")
print("proof: \(result.proof.count) bytes, header \(hdr)")
print("proof sha256: \(sha)")
let t = Date()
try verify(proof: result.proof, outputPreimage: result.outputPreimage)
print("verified in \(Int(Date().timeIntervalSince(t) * 1000)) ms, peak rss \(peakRssBytes() / 1_000_000) MB")
guard sha == expected else {
    FileHandle.standardError.write("HASH MISMATCH: expected \(expected)\n".data(using: .utf8)!)
    exit(1)
}
print("OK: byte-identical to the stock prover")
