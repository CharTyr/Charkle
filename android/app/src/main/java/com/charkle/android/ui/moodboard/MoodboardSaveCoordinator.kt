package com.charkle.android.ui.moodboard

import com.charkle.android.core.MoodboardDocumentDto
import com.charkle.android.core.classifyLibraryOpenError
import com.charkle.android.core.safeLibraryDetail
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

internal data class BoardSaveState(
    val saving: Boolean = false,
    val error: String? = null,
    val detail: String? = null,
    val confirmLeave: Boolean = false
)

/** One active board, confined to the store's main dispatcher across Activity recreation. */
internal class MoodboardSaveCoordinator(
    val boardId: String,
    private val scope: CoroutineScope,
    private val save: suspend (MoodboardDocumentDto) -> Result<MoodboardDocumentDto>,
    private val notify: (String, Boolean) -> Unit,
    private val wait: suspend (Long) -> Unit = { delay(it) }
) {
    private val writes = Mutex()
    private val state = MutableStateFlow(BoardSaveState())
    val uiState = state.asStateFlow()
    var latestDraft: MoodboardDocumentDto? = null
        private set
    private var revision = 0L
    private var timer: Job? = null
    private var attempt = 0
    private var foreground = true
    private var leave: (() -> Unit)? = null
    private val backoff = longArrayOf(3000L, 6000L, 12000L, 30000L)

    fun markEdited(doc: MoodboardDocumentDto, immediate: Boolean = false) {
        require(doc.id.equals(boardId, ignoreCase = true))
        revision++
        latestDraft = doc
        attempt = 0
        timer?.cancel()
        if (!writes.isLocked) schedule(if (immediate || state.value.error != null) 0L else 280L)
    }

    private fun schedule(ms: Long) {
        if (!foreground || leave != null || latestDraft == null) return
        timer?.cancel()
        timer = scope.launch {
            if (ms > 0) wait(ms)
            timer = null
            flushNow()
        }
    }

    suspend fun flushNow(silent: Boolean = false): Boolean = writes.withLock {
        timer?.cancel()
        while (latestDraft != null) {
            val snapshot = checkNotNull(latestDraft)
            val version = revision
            val wasFailed = state.value.error != null
            state.update { it.copy(saving = true) }
            val result = withContext(NonCancellable) { save(snapshot) }
            if (version != revision) continue
            val error = result.exceptionOrNull()
            if (error != null) {
                val reason = classifyLibraryOpenError(error)
                state.update { it.copy(saving = false, error = reason, detail = safeLibraryDetail(error)) }
                if (foreground && !silent && !wasFailed) notify("情绪板未保存，草稿已保留。$reason", false)
                if (foreground && leave == null) {
                    schedule(backoff[attempt])
                    attempt = (attempt + 1).coerceAtMost(backoff.lastIndex)
                }
                return@withLock false
            }
            latestDraft = null
            attempt = 0
            state.value = BoardSaveState()
            if (wasFailed && foreground && !silent) notify("情绪板已保存", true)
        }
        true
    }

    fun retry() {
        if (state.value.saving) return
        attempt = 0
        if (leave == null) schedule(0) else tryLeave()
    }

    fun requestLeave(action: () -> Unit) {
        if (leave != null) return
        if (latestDraft == null) return action()
        leave = action
        tryLeave()
    }

    private fun tryLeave() {
        scope.launch {
            if (flushNow()) completeLeave() else state.update { it.copy(confirmLeave = true) }
        }
    }

    private fun completeLeave() {
        val action = leave
        leave = null
        state.update { it.copy(confirmLeave = false) }
        action?.invoke()
    }

    fun stay() {
        if (state.value.saving) return
        leave = null
        state.update { it.copy(confirmLeave = false) }
        schedule(backoff[attempt])
    }

    fun discardAndLeave() {
        if (state.value.saving || leave == null) return
        timer?.cancel()
        latestDraft = null
        state.value = BoardSaveState()
        completeLeave()
    }

    fun onAppBackgrounded() {
        if (!foreground) return
        foreground = false
        timer?.cancel()
        scope.launch(NonCancellable) {
            if (flushNow(silent = true) && leave != null) completeLeave()
        }
    }

    fun onAppForegrounded() {
        if (foreground) return
        foreground = true
        if (latestDraft != null) retry()
    }
}
