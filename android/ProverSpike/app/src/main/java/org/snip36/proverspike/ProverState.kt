package org.snip36.proverspike

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/** What the UI shows: the service writes, the activity reads. One process, so a plain object. */
object ProverState {
    data class Snapshot(
        val running: Boolean = false,
        val status: String = "idle",
        val log: List<String> = emptyList(),
        val rssNow: Long = 0,
        val rssPeak: Long = 0,
        val availNow: Long = 0,
        val resultPath: String? = null,
    )

    private val _state = MutableStateFlow(Snapshot())
    val state: StateFlow<Snapshot> = _state

    fun update(f: (Snapshot) -> Snapshot) {
        _state.value = f(_state.value)
    }

    fun log(line: String) = update { it.copy(log = it.log + line) }
}
