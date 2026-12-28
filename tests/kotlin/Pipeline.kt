// Both libraries in one JVM process (scripts/smoke-executor.sh): capture, PIE, proof,
// verification, and the two hashes in executor/pins.json.
import org.snip36.executor.ExecutorException
import org.snip36.executor.execute
import org.snip36.executor.executorVersion
import org.snip36.prover.ProveOptions
import org.snip36.prover.peakRssBytes
import org.snip36.prover.provePie
import org.snip36.prover.verify
import org.snip36.prover.version
import java.io.File
import java.security.MessageDigest

fun hex(b: ByteArray) = MessageDigest.getInstance("SHA-256").digest(b).joinToString("") { "%02x".format(it) }

fun main(args: Array<String>) {
    val (dir, pieSha, proofSha) = args
    fun part(name: String) = File(dir, "$name.json").readBytes()
    println("libraries: ${version()}; ${executorVersion()}")

    try {
        execute(part("proof_input"), part("class_input"), "{".toByteArray())
        error("malformed JSON executed")
    } catch (_: ExecutorException.InvalidInput) {
    }

    val e = execute(part("proof_input"), part("class_input"), part("request"))
    println("PIE: ${e.pieZip.size} bytes, preexecute ${e.preexecuteMs} ms, virtual OS ${e.virtualOsMs} ms")
    check(hex(e.pieZip) == pieSha) { "PIE hash differs" }

    val p = provePie(e.pieZip, ProveOptions(threads = 0u, exactPool = true, stackMib = 64u))
    verify(p.proof, p.outputPreimage)
    println("proof: ${p.proveMs} ms, verified, peak rss ${peakRssBytes() / 1_000_000u} MB")
    check(hex(p.proof) == proofSha) { "proof hash differs" }
    println("OK: transaction to proof, both byte-identical to the browser's")
}
