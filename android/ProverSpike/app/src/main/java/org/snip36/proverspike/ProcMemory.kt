package org.snip36.proverspike

import android.app.ActivityManager
import android.content.Context
import android.os.PowerManager
import java.io.File

/** Memory and thermal figures of this app process as Android accounts them. */
object ProcMemory {
    /** VmRSS and VmHWM of this process from /proc/self/status, in bytes. */
    fun rss(): Pair<Long, Long> {
        var now = 0L
        var peak = 0L
        runCatching {
            File("/proc/self/status").forEachLine { line ->
                when {
                    line.startsWith("VmRSS:") -> now = line.kb()
                    line.startsWith("VmHWM:") -> peak = line.kb()
                }
            }
        }
        return now to peak
    }

    private fun String.kb(): Long = split(Regex("\\s+")).getOrNull(1)?.toLongOrNull()?.times(1024) ?: 0L

    fun oomScoreAdj(): Int = runCatching { File("/proc/self/oom_score_adj").readText().trim().toInt() }.getOrDefault(0)

    fun memoryInfo(ctx: Context): ActivityManager.MemoryInfo {
        val am = ctx.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        return ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
    }

    /** Java heap limits; the prover's memory is native and not bound by them, recorded for context. */
    fun heapClasses(ctx: Context): Pair<Int, Int> {
        val am = ctx.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        return am.memoryClass to am.largeMemoryClass
    }

    fun thermal(ctx: Context): Int {
        val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
        return pm.currentThermalStatus
    }

    fun gb(bytes: Long): String = String.format("%.2f GB", bytes / 1e9)
}
