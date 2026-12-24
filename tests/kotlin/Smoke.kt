// Smoke test of the Kotlin bindings on the JVM (scripts/smoke-kotlin.sh): proves a PIE through the
// generated org.snip36.prover API, verifies it and compares the proof hash with pins.json.
import org.snip36.prover.ProveOptions
import org.snip36.prover.headerLen
import org.snip36.prover.header
import org.snip36.prover.peakRssBytes
import org.snip36.prover.prepare
import org.snip36.prover.provePie
import org.snip36.prover.verify
import org.snip36.prover.version
import java.io.File
import java.security.MessageDigest
import kotlin.system.exitProcess

fun main(args: Array<String>) {
    if (args.size < 2) {
        System.err.println("usage: Smoke PIE_ZIP EXPECTED_SHA256 [THREADS]")
        exitProcess(2)
    }
    val pie = File(args[0]).readBytes()
    val expected = args[1]
    val threads = args.getOrNull(2)?.toUInt() ?: 0u
    println("library: ${version()}")
    println("header length: ${headerLen()}")

    prepare()
    val result = provePie(pie, ProveOptions(threads = threads, exactPool = true, stackMib = 64u))
    val sha = MessageDigest.getInstance("SHA-256").digest(result.proof).joinToString("") { "%02x".format(it) }
    val hdr = header(result.proof).joinToString("") { "%02x".format(it) }
    println("pie steps: ${result.pieSteps}, precomputes ${result.precomputesMs} ms, prove ${result.proveMs} ms")
    println("proof: ${result.proof.size} bytes, header $hdr")
    println("proof sha256: $sha")
    val t = System.nanoTime()
    verify(result.proof, result.outputPreimage)
    println("verified in ${(System.nanoTime() - t) / 1_000_000} ms, peak rss ${peakRssBytes() / 1_000_000u} MB")
    if (sha != expected) {
        System.err.println("HASH MISMATCH: expected $expected")
        exitProcess(1)
    }
    println("OK: byte-identical to the stock prover")
}
