package org.snip36.proverspike

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle

/**
 * One screen: device memory, threads, exact pool, a Prove button and the log. Launching with
 * `--ez autostart true` (adb) starts the proof without touching the screen:
 *   adb shell am start -n org.snip36.proverspike/.MainActivity --ez autostart true --ei threads 0 --ez exact true
 */
class MainActivity : ComponentActivity() {
    private val askNotifications = registerForActivityResult(ActivityResultContracts.RequestPermission()) { }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Screen on while measuring: the display-off power policy slows the prime core by ~30%.
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            askNotifications.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
        setContent { MaterialTheme { Screen() } }
        if (intent?.getBooleanExtra("autostart", false) == true) {
            startProof(intent.getIntExtra("threads", 0), intent.getBooleanExtra("exact", true),
                intent.getStringExtra("variant") ?: "app-auto", intent.getStringExtra("fixture"),
                intent.getIntExtra("executions", 0), intent.getBooleanExtra("prove", true))
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.getBooleanExtra("autostart", false)) {
            startProof(intent.getIntExtra("threads", 0), intent.getBooleanExtra("exact", true),
                intent.getStringExtra("variant") ?: "app-auto", intent.getStringExtra("fixture"),
                intent.getIntExtra("executions", 0), intent.getBooleanExtra("prove", true))
        }
    }

    /** fixture: a file name in this app's external files dir or in assets; null means the bundled fixture. */
    private fun startProof(threads: Int, exact: Boolean, variant: String, fixture: String? = null,
                           executions: Int = 0, prove: Boolean = true) {
        val i = Intent(this, ProverService::class.java)
            .putExtra(ProverService.EXTRA_THREADS, threads)
            .putExtra(ProverService.EXTRA_EXACT, exact)
            .putExtra(ProverService.EXTRA_VARIANT, variant)
            .putExtra(ProverService.EXTRA_EXECUTIONS, executions)
            .putExtra(ProverService.EXTRA_PROVE, prove)
        if (fixture != null) i.putExtra(ProverService.EXTRA_FIXTURE, fixture)
        startForegroundService(i)
    }

    @Composable
    private fun Screen() {
        val state by ProverState.state.collectAsStateWithLifecycle()
        var threads by rememberSaveable { mutableIntStateOf(0) }
        var exact by rememberSaveable { mutableStateOf(true) }
        val mi = ProcMemory.memoryInfo(this)
        val (heap, largeHeap) = ProcMemory.heapClasses(this)

        Column(
            Modifier.padding(16.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text("SNIP-36 prover spike", style = MaterialTheme.typography.titleLarge)
            Text("${Build.MANUFACTURER} ${Build.MODEL}, Android ${Build.VERSION.RELEASE}")
            Text("RAM ${ProcMemory.gb(mi.totalMem)}, available ${ProcMemory.gb(if (state.running) state.availNow else mi.availMem)}")
            Text("LMK threshold ${ProcMemory.gb(mi.threshold)}, heap class $heap / $largeHeap MB, oom_score_adj ${ProcMemory.oomScoreAdj()}")
            Text("process RSS ${ProcMemory.gb(state.rssNow)}, peak ${ProcMemory.gb(state.rssPeak)}")
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { if (threads > 0) threads-- }, enabled = !state.running) { Text("-") }
                Text("threads: ${if (threads == 0) "all" else threads}", Modifier.padding(top = 12.dp))
                Button(onClick = { if (threads < 8) threads++ }, enabled = !state.running) { Text("+") }
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Switch(checked = exact, onCheckedChange = { exact = it }, enabled = !state.running)
                Text("exact-size column pool", Modifier.padding(top = 12.dp))
            }
            Button(onClick = { startProof(threads, exact, "app") }, enabled = !state.running) {
                Text(if (state.running) "Proving..." else "Prove strk20-transfer")
            }
            Text(state.status, style = MaterialTheme.typography.bodySmall)
            state.log.forEach { Text(it, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall) }
        }
    }
}
