package com.charkle.android.core

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

sealed interface LibraryOpenState {
    data object Idle : LibraryOpenState
    data object Opening : LibraryOpenState
    data object Ready : LibraryOpenState
    data class Failed(val reason: String, val libraryPath: String, val technicalDetail: String) : LibraryOpenState
}

class LibraryNotOpenException : IllegalStateException("本地素材库尚未打开")

internal fun classifyLibraryOpenError(error: Throwable): String {
    val message = error.message.orEmpty().lowercase()
    return when {
        listOf("no space", "disk is full", "sqlite_full", "enospc").any(message::contains) -> "设备存储空间不足，请释放空间后重试。"
        listOf("readonly", "read-only", "permission", "denied", "eacces").any(message::contains) -> "素材库目录无法写入，请检查存储权限后重试。"
        listOf("locked", "busy").any(message::contains) -> "素材库正被占用，请稍后重试。"
        listOf("malformed", "not a database", "corrupt").any(message::contains) -> "素材库文件可能已损坏，请检查设备存储或从备份恢复。"
        else -> "暂时无法读写本地素材库，请检查设备存储后重试。"
    }
}

internal fun safeLibraryDetail(error: Throwable): String = error.message.orEmpty()
    .lineSequence().firstOrNull().orEmpty()
    .replace(Regex("(?i)(authorization|bearer|token|password|secret|api[_-]?key)\\b.*"), "[已隐藏]")
    .replace(Regex("https?://\\S+"), "[已隐藏]")
    .take(1000).ifBlank { error.javaClass.simpleName }

/** Only a foreground retry may replace a failed open attempt. */
class LibraryEngineSession<T : Any>(val libraryPath: String, private val open: suspend () -> T) {
    private val mutex = Mutex()
    private val state = MutableStateFlow<LibraryOpenState>(LibraryOpenState.Idle)
    val openState = state.asStateFlow()
    private var handle: T? = null
    val readyEngine: T? get() = if (state.value == LibraryOpenState.Ready) handle else null
    fun requireOpenOrThrow(): T = readyEngine ?: throw LibraryNotOpenException()

    suspend fun ensureOpen(forceRetry: Boolean = false): Result<T> {
        val observed = state.value
        return mutex.withLock {
            readyEngine?.let { return@withLock Result.success(it) }
            if (state.value is LibraryOpenState.Failed && (!forceRetry || state.value !== observed)) {
                return@withLock Result.failure(LibraryNotOpenException())
            }
            state.value = LibraryOpenState.Opening
            try {
                val engine = withContext(Dispatchers.IO) { open() }
                handle = engine
                state.value = LibraryOpenState.Ready
                Result.success(engine)
            } catch (cancelled: CancellationException) {
                state.value = LibraryOpenState.Idle
                throw cancelled
            } catch (error: Throwable) {
                state.value = LibraryOpenState.Failed(classifyLibraryOpenError(error), libraryPath, safeLibraryDetail(error))
                Result.failure(error)
            }
        }
    }
}
