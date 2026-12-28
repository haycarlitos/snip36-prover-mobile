package org.snip36.proverspike

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import org.json.JSONArray
import org.json.JSONObject
import org.snip36.executor.execute
import org.snip36.executor.executorVersion
import org.snip36.prover.ProveOptions
import org.snip36.prover.availableMemoryBytes
import org.snip36.prover.header
import org.snip36.prover.prepare
import org.snip36.prover.provePie
import org.snip36.prover.verify
import org.snip36.prover.version
import java.io.File
import java.security.MessageDigest
import kotlin.concurrent.thread

/**
 * Foreground service that proves the bundled fixture inside this app's process, sampling memory
 * and thermal state every second, then verifies and writes result.json to the app's external
 * files dir (adb pull /sdcard/Android/data/org.snip36.proverspike/files/). The point of the
 * service is to measure under the real per-app accounting (LMK, oom_score_adj) rather than from
 * adb shell.
 */
class ProverService : Service() {
    companion object {
        const val EXTRA_THREADS = "threads"
        const val EXTRA_EXACT = "exact"
        const val EXTRA_FIXTURE = "fixture"
        const val EXTRA_VARIANT = "variant"
        /** Above 0, the fixture is a NAME.capture.json (scripts/split-capture.py) to execute that many times. */
        const val EXTRA_EXECUTIONS = "executions"
        /** False: stop after executing. */
        const val EXTRA_PROVE = "prove"
        const val CHANNEL = "prover"
        /** Stock V2 proof of strk20-transfer.pie.zip, read from pins.json by Gradle. */
        const val EXPECTED_TRANSFER_SHA256 = BuildConfig.EXPECTED_TRANSFER_SHA256
    }

    @Volatile private var working = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val threads = intent?.getIntExtra(EXTRA_THREADS, 0) ?: 0
        val exact = intent?.getBooleanExtra(EXTRA_EXACT, true) ?: true
        val fixture = intent?.getStringExtra(EXTRA_FIXTURE) ?: "strk20-transfer.pie.zip"
        val variant = intent?.getStringExtra(EXTRA_VARIANT) ?: "app"
        val executions = intent?.getIntExtra(EXTRA_EXECUTIONS, 0) ?: 0
        val prove = intent?.getBooleanExtra(EXTRA_PROVE, true) ?: true
        startAsForeground()
        if (!working) {
            working = true
            thread(name = "prover-driver") { run(threads, exact, fixture, variant, executions, prove) }
        }
        return START_NOT_STICKY
    }

    private fun startAsForeground() {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "Prover", NotificationManager.IMPORTANCE_LOW))
        val n: Notification = Notification.Builder(this, CHANNEL)
            .setContentTitle("SNIP-36 prover")
            .setContentText("proving in this process")
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(1, n)
        }
    }

    private fun sha256(b: ByteArray) = MessageDigest.getInstance("SHA-256").digest(b).joinToString("") { "%02x".format(it) }

    /** Runs the executor library on a capture `times` times, records each run, returns the last PIE. */
    private fun executeCapture(capture: ByteArray, times: Int, stats: JSONArray): ByteArray {
        val c = JSONObject(String(capture))
        fun part(name: String) = c.getString(name).toByteArray()
        var pie = ByteArray(0)
        repeat(times) {
            val t = System.nanoTime()
            val e = execute(part("proofInput"), part("classInput"), part("request"))
            val wallMs = (System.nanoTime() - t) / 1_000_000
            pie = e.pieZip
            stats.put(JSONObject().apply {
                put("library", executorVersion()); put("pieSha256", sha256(pie)); put("pieBytes", pie.size)
                put("preexecuteMs", e.preexecuteMs.toLong()); put("virtualOsMs", e.virtualOsMs.toLong())
                put("wallMs", wallMs); put("footprintPeak", ProcMemory.rss().second)
            })
            ProverState.log("executed in $wallMs ms, PIE sha256 ${sha256(pie).take(16)}")
        }
        return pie
    }

    private fun run(threads: Int, exact: Boolean, fixture: String, variant: String, executions: Int, prove: Boolean) {
        val pm = getSystemService(PowerManager::class.java)
        val wake = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "snip36:prove").also { it.acquire(10 * 60 * 1000L) }
        val samples = JSONArray()
        val t0 = System.nanoTime()
        ProverState.update { it.copy(running = true, status = "proving", log = emptyList(), resultPath = null) }
        val mem0 = ProcMemory.memoryInfo(this)
        ProverState.log("library: ${version()}")
        ProverState.log("system avail ${ProcMemory.gb(mem0.availMem)} of ${ProcMemory.gb(mem0.totalMem)}, lmk threshold ${ProcMemory.gb(mem0.threshold)}, oom_score_adj ${ProcMemory.oomScoreAdj()}")
        ProverState.log("threads ${if (threads == 0) "all" else threads}, exact pool $exact, thermal ${ProcMemory.thermal(this)}")

        val sampler = thread(name = "sampler") {
            try {
                while (!Thread.currentThread().isInterrupted) {
                    val (now, peak) = ProcMemory.rss()
                    val mi = ProcMemory.memoryInfo(this)
                    ProverState.update { it.copy(rssNow = now, rssPeak = peak, availNow = mi.availMem) }
                    samples.put(JSONObject().apply {
                        put("t", (System.nanoTime() - t0) / 1e9)
                        put("rss", now); put("hwm", peak); put("avail", mi.availMem)
                        put("low", mi.lowMemory); put("thermal", ProcMemory.thermal(this@ProverService))
                        put("oom_adj", ProcMemory.oomScoreAdj())
                    })
                    Thread.sleep(1000)
                }
            } catch (_: InterruptedException) { }
        }

        var error: String? = null
        var sha = ""
        var hdr = ""
        var proveMs = 0L
        var precomputesMs = 0L
        var verifyMs = 0L
        var steps = 0L
        var proofLen = 0
        var pieSource = ""
        var pieSha = ""
        val executed = JSONArray()
        try {
            // A PIE pushed into this app's external files dir (scripts/run-android-app.sh with
            // SNIP36_PIE, or adb push) wins over a bundled asset of the same name: any PIE, no rebuild.
            val pushed = File(getExternalFilesDir(null) ?: filesDir, fixture)
            pieSource = if (pushed.exists()) "files" else "assets"
            val input = if (pushed.exists()) pushed.readBytes() else assets.open(fixture).use { it.readBytes() }
            ProverState.log("input $fixture from $pieSource, ${input.size} bytes")
            val pie = if (executions > 0) executeCapture(input, executions, executed) else input
            pieSha = sha256(pie)
            if (prove) {
                val tp = System.nanoTime()
                prepare()
                precomputesMs = (System.nanoTime() - tp) / 1_000_000
                val r = provePie(pie, ProveOptions(threads = threads.toUInt(), exactPool = exact, stackMib = 64u))
                proveMs = r.proveMs.toLong()
                steps = r.pieSteps.toLong()
                proofLen = r.proof.size
                sha = sha256(r.proof)
                hdr = header(r.proof).joinToString("") { "%02x".format(it) }
                val tv = System.nanoTime()
                verify(r.proof, r.outputPreimage)
                verifyMs = (System.nanoTime() - tv) / 1_000_000
            }
        } catch (e: Throwable) {
            error = e.toString()
        }
        sampler.interrupt(); sampler.join()
        wake.release()

        val (_, hwm) = ProcMemory.rss()
        val mem1 = ProcMemory.memoryInfo(this)
        val (heap, largeHeap) = ProcMemory.heapClasses(this)
        val result = JSONObject().apply {
            put("variant", variant); put("fixture", fixture); put("pie_source", pieSource); put("pie_sha256", pieSha)
            put("device", "${Build.MANUFACTURER} ${Build.MODEL} (${Build.DEVICE})")
            put("android", "${Build.VERSION.RELEASE} (SDK ${Build.VERSION.SDK_INT})")
            put("library", version())
            put("threads", threads); put("exact_pool", exact)
            put("total_mem", mem0.totalMem); put("avail_at_start", mem0.availMem); put("avail_at_end", mem1.availMem)
            put("lmk_threshold", mem0.threshold); put("memory_class_mb", heap); put("large_memory_class_mb", largeHeap)
            put("lib_available_memory_at_end", availableMemoryBytes().toLong())
            put("pie_steps", steps); put("precomputes_ms", precomputesMs); put("prove_ms", proveMs); put("verify_ms", verifyMs)
            put("proof_len", proofLen); put("proof_sha256", sha); put("header", hdr)
            put("stock_hash", sha == EXPECTED_TRANSFER_SHA256 && fixture == "strk20-transfer.pie.zip")
            put("vm_hwm", hwm); put("thermal_at_end", ProcMemory.thermal(this@ProverService))
            put("wall_ms", (System.nanoTime() - t0) / 1_000_000)
            if (error != null) put("error", error)
            if (executions > 0) put("executions", executed)
            put("samples", samples)
        }
        val dir = getExternalFilesDir(null) ?: filesDir
        val file = File(dir, "result-${System.currentTimeMillis() / 1000}.json")
        file.writeText(result.toString(2))

        val status = if (error == null && !prove) {
            "executed $executions times, VmHWM ${ProcMemory.gb(hwm)}"
        } else if (error == null) {
            "proved in $proveMs ms, verified in $verifyMs ms, VmHWM ${ProcMemory.gb(hwm)}, " +
                (if (sha == EXPECTED_TRANSFER_SHA256) "stock hash" else "hash $sha")
        } else "failed: $error"
        ProverState.log(status)
        ProverState.log("saved ${file.path}")
        ProverState.update { it.copy(running = false, status = status, resultPath = file.path) }
        working = false
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }
}
