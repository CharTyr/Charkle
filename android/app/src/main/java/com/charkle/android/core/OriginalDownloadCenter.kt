package com.charkle.android.core

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.floor
import kotlin.math.max

/**
 * Origin label rendered in the M3 Expressive Download Activity Card.
 * Matches `docs/BATCH_ORIGINAL_EXPORT_SYNC_SPEC.md` §2.1.
 */
enum class OriginalDownloadSource(val label: String) {
    Share("分享到其他应用"),
    OpenExternal("用其他应用打开"),
    DragOut("拖出到其他应用"),
}

data class OriginalDownloadFile(
    val id: String,
    val name: String,
    val sizeBytes: Long,
) {
    companion object {
        fun fromAsset(asset: AssetDto): OriginalDownloadFile = OriginalDownloadFile(
            id = normalizeAssetKey(asset.id),
            name = asset.fileName.trim().ifEmpty { asset.title.trim().ifEmpty { asset.id } },
            sizeBytes = max(0L, asset.fileSizeBytes),
        )
    }
}

sealed interface OriginalDownloadItemStatus {
    data object Waiting : OriginalDownloadItemStatus
    data object Downloading : OriginalDownloadItemStatus
    data object Completed : OriginalDownloadItemStatus
    data object Cancelled : OriginalDownloadItemStatus
    data class Failed(val reason: String) : OriginalDownloadItemStatus

    val isActive: Boolean
        get() = this is Waiting || this is Downloading

    val displayLabel: String
        get() = when (this) {
            Waiting -> "等待"
            Downloading -> "下载中"
            Completed -> "完成"
            Cancelled -> "已取消"
            is Failed -> "失败（${reason.ifBlank { "原文件不可用" }}）"
        }
}

data class OriginalDownloadItem(
    val file: OriginalDownloadFile,
    val status: OriginalDownloadItemStatus = OriginalDownloadItemStatus.Waiting,
    val startedAtMs: Long? = null,
    val bytes: Long = 0L,
    val expectedBytes: Long? = null,
    val receivedByteProgress: Boolean = false,
) {
    val id: String get() = file.id
    val totalBytes: Long get() = expectedBytes?.takeIf { it > 0L } ?: file.sizeBytes
}

data class OriginalDownloadBatch(
    val id: String,
    val source: OriginalDownloadSource,
    val showsSuccessSummary: Boolean,
    val startedAtMs: Long,
    val items: List<OriginalDownloadItem>,
) {
    val isActive: Boolean
        get() = items.any { it.status.isActive }

    val activeItems: List<OriginalDownloadItem>
        get() = items.filter { it.status is OriginalDownloadItemStatus.Downloading }

    val failedItems: List<OriginalDownloadItem>
        get() = items.filter { it.status is OriginalDownloadItemStatus.Failed }

    val completedCount: Int
        get() = items.count { it.status is OriginalDownloadItemStatus.Completed }

    val hasByteProgress: Boolean
        get() = items.any { it.receivedByteProgress }

    val totalKnownBytes: Long
        get() = items.sumOf { max(0L, it.totalBytes) }

    val transferredBytes: Long
        get() = items.sumOf { max(0L, it.bytes) }

    val usesByteProgress: Boolean
        get() = hasByteProgress && items.isNotEmpty() && items.all { it.totalBytes > 0L }

    val progressFraction: Float
        get() = if (usesByteProgress && totalKnownBytes > 0L) {
            (transferredBytes.toFloat() / totalKnownBytes.toFloat()).coerceIn(0f, 1f)
        } else {
            (completedCount.toFloat() / items.size.coerceAtLeast(1).toFloat()).coerceIn(0f, 1f)
        }
}

data class OriginalDownloadBatchResult(
    val batchId: String,
    val resolved: Map<String, File>,
    val failed: Map<String, String>,
    val cancelled: Boolean,
)

fun interface OriginalDownloadExecutor {
    suspend fun download(
        assetId: String,
        consumerId: String,
        onProgress: (receivedBytes: Long, expectedBytes: Long?) -> Unit,
    ): File
}

fun interface OriginalDownloadCanceller {
    fun cancel(consumerId: String)
}

interface OriginalCacheLeaseBackend {
    suspend fun beginLease(assetIds: List<String>): String?
    suspend fun endLease(token: String)
}

/**
 * Manages timed eviction-protection leases (`OriginalCacheLease`) across Android shares and
 * external-open launches so background apps reading `FileProvider` streams never lose files to LRU eviction.
 */
class TimedOriginalLeaseManager(
    private val scope: CoroutineScope,
    private val backend: OriginalCacheLeaseBackend,
) {
    private val scheduledJobs = ConcurrentHashMap<String, Job>()
    private val activeSlotTokens = ConcurrentHashMap<String, String>()

    suspend fun acquire(assetIds: List<String>): String? {
        if (assetIds.isEmpty()) return null
        return runCatching { backend.beginLease(assetIds) }.getOrNull()
    }

    /**
     * Retains [token] for [durationMs] (e.g. 5 minutes after launching system share/open chooser).
     * When [slotKey] is provided (e.g. `"share"`), any previous retained lease for that slot is
     * released cleanly once replaced.
     */
    fun retainFor(
        token: String?,
        durationMs: Long,
        slotKey: String? = null,
    ) {
        if (token.isNullOrBlank()) return
        if (slotKey != null) {
            val previous = activeSlotTokens.put(slotKey, token)
            if (previous != null && previous != token) {
                releaseAsync(previous)
            }
        }
        scheduledJobs.remove(token)?.cancel()
        scheduledJobs[token] = scope.launch {
            try {
                delay(durationMs)
            } finally {
                withContext(NonCancellable) {
                    scheduledJobs.remove(token)
                    if (slotKey != null) {
                        activeSlotTokens.remove(slotKey, token)
                    }
                    runCatching { backend.endLease(token) }
                }
            }
        }
    }

    fun releaseAsync(token: String?) {
        if (token.isNullOrBlank()) return
        scheduledJobs.remove(token)?.cancel()
        activeSlotTokens.entries.removeIf { it.value == token }
        scope.launch {
            runCatching { backend.endLease(token) }
        }
    }

    suspend fun releaseNow(token: String?) {
        if (token.isNullOrBlank()) return
        scheduledJobs.remove(token)?.cancel()
        activeSlotTokens.entries.removeIf { it.value == token }
        runCatching { backend.endLease(token) }
    }

    fun releaseAll() {
        val tokens = (scheduledJobs.keys + activeSlotTokens.values).toSet()
        scheduledJobs.values.forEach { it.cancel() }
        scheduledJobs.clear()
        activeSlotTokens.clear()
        tokens.forEach { token ->
            scope.launch { runCatching { backend.endLease(token) } }
        }
    }
}

/**
 * Application-scoped download coordinator (living in `CharkleAppStore`, surviving screen rotation
 * and Activity recreation) implementing:
 * - Bounded sliding-window concurrency (`parallelism = 4` by default)
 * - Per-asset single-flight multiplexing across concurrent batches
 * - Immediate byte-progress replay for late-joining consumers + strictly monotonic updates
 * - Isolated per-batch cancellation (underlying download cancels only when the last consumer withdraws)
 * - Clean re-queue if a new consumer arrives while a previously cancelled transfer is unwinding
 * - Automatic collapse on full completion, retention of failed items for retry / gallery selection
 */
class OriginalDownloadCenter(
    private val scope: CoroutineScope,
    private val executor: OriginalDownloadExecutor,
    private val canceller: OriginalDownloadCanceller = OriginalDownloadCanceller {},
    private val leaseBackend: OriginalCacheLeaseBackend? = null,
    private val parallelism: Int = 4,
    private val clockMs: () -> Long = System::currentTimeMillis,
    private val onSummary: ((String) -> Unit)? = null,
) {
    private val _batches = MutableStateFlow<List<OriginalDownloadBatch>>(emptyList())
    val batches: StateFlow<List<OriginalDownloadBatch>> = _batches.asStateFlow()

    private val workMutex = Mutex()
    private val maxWorkers = max(1, parallelism)
    private val entries = LinkedHashMap<String, InFlightEntry>()
    private val waiting = ArrayDeque<String>()
    private var runningWorkers = 0

    private val batchStates = ConcurrentHashMap<String, ManagedBatch>()

    private sealed interface TicketEvent {
        data object Started : TicketEvent
        data class Progress(val bytes: Long, val expected: Long?) : TicketEvent
        data class Completed(val file: File, val bytes: Long) : TicketEvent
        data class Failed(val reason: String) : TicketEvent
        data object Cancelled : TicketEvent
    }

    private class Ticket(
        val batchId: String,
        val file: OriginalDownloadFile,
        val onEvent: (TicketEvent) -> Unit,
    ) {
        val cancelled = AtomicBoolean(false)
        val finished = AtomicBoolean(false)
        val result = CompletableDeferred<Result<File>>()

        fun markStarted() {
            if (cancelled.get() || finished.get()) return
            onEvent(TicketEvent.Started)
        }

        fun reportProgress(bytes: Long, expected: Long?) {
            if (cancelled.get() || finished.get()) return
            onEvent(TicketEvent.Progress(bytes, expected))
        }

        fun finishSuccess(file: File, bytes: Long) {
            if (!finished.compareAndSet(false, true)) return
            if (cancelled.get()) {
                result.complete(Result.failure(CancellationException("已取消")))
                return
            }
            onEvent(TicketEvent.Completed(file, bytes))
            result.complete(Result.success(file))
        }

        fun finishFailure(reason: String, error: Throwable) {
            if (!finished.compareAndSet(false, true)) return
            if (cancelled.get()) {
                result.complete(Result.failure(CancellationException("已取消")))
                return
            }
            onEvent(TicketEvent.Failed(reason))
            result.complete(Result.failure(error))
        }

        fun markCancelled(): Boolean {
            if (!cancelled.compareAndSet(false, true)) return false
            if (finished.compareAndSet(false, true)) {
                onEvent(TicketEvent.Cancelled)
                result.complete(Result.failure(CancellationException("已取消")))
            }
            return true
        }
    }

    private class ManagedBatch(
        val id: String,
        val tickets: Map<String, Ticket>,
        val leaseToken: String?,
        val cancelled: AtomicBoolean = AtomicBoolean(false),
    )

    private class InFlightEntry(
        val file: OriginalDownloadFile,
        val tickets: LinkedHashMap<String, Ticket> = LinkedHashMap(),
        var job: Job? = null,
        var transferId: String? = null,
        var consumerId: String? = null,
        var cancelledUnderlying: Boolean = false,
        var latestBytes: Long = 0L,
        var latestExpected: Long? = null,
    )

    class BatchHandle internal constructor(
        val batchId: String,
        private val awaitBlock: suspend () -> OriginalDownloadBatchResult,
        private val cancelBlock: () -> Unit,
    ) {
        suspend fun await(): OriginalDownloadBatchResult = awaitBlock()
        fun cancel() = cancelBlock()
    }

    /**
     * Starts a tracked download batch for [files] (deduplicating IDs in selection order).
     * Returns a [BatchHandle] whose [BatchHandle.await] suspends until every ticket finishes or cancels.
     */
    suspend fun startBatch(
        files: List<OriginalDownloadFile>,
        source: OriginalDownloadSource,
        showsSuccessSummary: Boolean = false,
    ): BatchHandle {
        val uniqueFiles = LinkedHashMap<String, OriginalDownloadFile>()
        for (raw in files) {
            val key = normalizeAssetKey(raw.id)
            if (key.isNotEmpty() && !uniqueFiles.containsKey(key)) {
                uniqueFiles[key] = raw.copy(id = key)
            }
        }
        val orderedFiles = uniqueFiles.values.toList()
        val batchId = UUID.randomUUID().toString().uppercase(Locale.ROOT)

        if (orderedFiles.isEmpty()) {
            return BatchHandle(
                batchId = batchId,
                awaitBlock = {
                    OriginalDownloadBatchResult(
                        batchId = batchId,
                        resolved = emptyMap(),
                        failed = emptyMap(),
                        cancelled = false,
                    )
                },
                cancelBlock = {},
            )
        }

        val leaseToken = leaseBackend?.let { backend ->
            runCatching { backend.beginLease(orderedFiles.map { it.id }) }.getOrNull()
        }

        val tickets = LinkedHashMap<String, Ticket>(orderedFiles.size)
        for (file in orderedFiles) {
            tickets[file.id] = Ticket(
                batchId = batchId,
                file = file,
                onEvent = { event -> applyTicketEvent(batchId, file.id, event) },
            )
        }

        val managed = ManagedBatch(
            id = batchId,
            tickets = tickets,
            leaseToken = leaseToken,
        )
        batchStates[batchId] = managed

        val initialBatch = OriginalDownloadBatch(
            id = batchId,
            source = source,
            showsSuccessSummary = showsSuccessSummary || source == OriginalDownloadSource.DragOut,
            startedAtMs = clockMs(),
            items = orderedFiles.map { OriginalDownloadItem(file = it) },
        )
        _batches.update { it + initialBatch }

        submitTickets(batchId, orderedFiles.map { it to tickets.getValue(it.id) })

        return BatchHandle(
            batchId = batchId,
            awaitBlock = { awaitBatch(managed, orderedFiles) },
            cancelBlock = { cancelBatch(batchId) },
        )
    }

    suspend fun downloadBatch(
        files: List<OriginalDownloadFile>,
        source: OriginalDownloadSource,
        showsSuccessSummary: Boolean = false,
    ): OriginalDownloadBatchResult =
        startBatch(files, source, showsSuccessSummary).await()

    fun cancelBatch(batchId: String) {
        val managed = batchStates[batchId] ?: return
        managed.cancelled.set(true)
        val cancelledIds = mutableListOf<String>()
        managed.tickets.forEach { (assetId, ticket) ->
            if (ticket.markCancelled()) {
                cancelledIds.add(assetId)
            }
        }
        if (cancelledIds.isNotEmpty()) {
            scope.launch {
                withdrawBatchTickets(batchId, cancelledIds)
            }
        }
    }

    fun retryFailed(batchId: String): Job? {
        val current = _batches.value.firstOrNull { it.id == batchId } ?: return null
        if (current.isActive || current.failedItems.isEmpty()) return null
        val filesToRetry = current.failedItems.map { it.file }
        val source = current.source
        dismissBatch(batchId)
        return scope.launch {
            downloadBatch(
                files = filesToRetry,
                source = source,
                showsSuccessSummary = true,
            )
        }
    }

    fun dismissBatch(batchId: String) {
        _batches.update { list ->
            list.filterNot { it.id == batchId && !it.isActive }
        }
    }

    private suspend fun awaitBatch(
        managed: ManagedBatch,
        orderedFiles: List<OriginalDownloadFile>,
    ): OriginalDownloadBatchResult {
        val resolved = LinkedHashMap<String, File>()
        val failed = LinkedHashMap<String, String>()
        try {
            for (file in orderedFiles) {
                val ticket = managed.tickets.getValue(file.id)
                val outcome = ticket.result.await()
                outcome.fold(
                    onSuccess = { resolved[file.id] = it },
                    onFailure = { err ->
                        if (err !is CancellationException && !managed.cancelled.get()) {
                            failed[file.id] = err.message?.takeIf { it.isNotBlank() } ?: "原文件不可用"
                        }
                    },
                )
            }
            return OriginalDownloadBatchResult(
                batchId = managed.id,
                resolved = resolved,
                failed = failed,
                cancelled = managed.cancelled.get(),
            )
        } catch (ce: CancellationException) {
            cancelBatch(managed.id)
            throw ce
        } finally {
            if (managed.leaseToken != null) {
                withContext(NonCancellable) {
                    runCatching { leaseBackend?.endLease(managed.leaseToken) }
                }
            }
        }
    }

    private suspend fun submitTickets(
        batchId: String,
        submissions: List<Pair<OriginalDownloadFile, Ticket>>,
    ) {
        workMutex.withLock {
            for ((file, ticket) in submissions) {
                if (ticket.cancelled.get()) continue
                val existing = entries[file.id]
                if (existing != null) {
                    existing.tickets[batchId] = ticket
                    if (existing.job != null && !existing.cancelledUnderlying) {
                        ticket.markStarted()
                        if (existing.latestBytes > 0L) {
                            ticket.reportProgress(existing.latestBytes, existing.latestExpected)
                        }
                    }
                } else {
                    val entry = InFlightEntry(file = file)
                    entry.tickets[batchId] = ticket
                    entries[file.id] = entry
                    waiting.addLast(file.id)
                }
            }
            drainLocked()
        }
    }

    private suspend fun withdrawBatchTickets(batchId: String, assetIds: List<String>) {
        var consumersToCancel: MutableList<Pair<Job?, String?>>? = null
        workMutex.withLock {
            for (assetId in assetIds) {
                val entry = entries[assetId] ?: continue
                if (entry.tickets.remove(batchId) == null) continue
                if (entry.tickets.isEmpty()) {
                    if (entry.job != null) {
                        entry.cancelledUnderlying = true
                        val list = consumersToCancel ?: mutableListOf<Pair<Job?, String?>>().also {
                            consumersToCancel = it
                        }
                        list.add(entry.job to entry.consumerId)
                    } else {
                        entries.remove(assetId)
                        waiting.remove(assetId)
                    }
                }
            }
        }
        consumersToCancel?.forEach { (job, consumerId) ->
            if (!consumerId.isNullOrBlank()) {
                runCatching { canceller.cancel(consumerId) }
            }
            job?.cancel()
        }
    }

    private fun drainLocked() {
        while (runningWorkers < maxWorkers && waiting.isNotEmpty()) {
            val assetId = waiting.removeFirst()
            val entry = entries[assetId] ?: continue
            if (entry.job != null) continue
            if (entry.tickets.isEmpty()) {
                entries.remove(assetId)
                continue
            }
            runningWorkers += 1
            val transferId = UUID.randomUUID().toString()
            val consumerId = UUID.randomUUID().toString()
            entry.transferId = transferId
            entry.consumerId = consumerId
            entry.cancelledUnderlying = false
            entry.latestBytes = 0L
            entry.latestExpected = null
            entry.tickets.values.forEach { it.markStarted() }

            val fileMeta = entry.file
            entry.job = scope.launch {
                try {
                    val downloaded = executor.download(assetId, consumerId) { received, expected ->
                        scope.launch {
                            reportEntryProgress(assetId, transferId, received, expected)
                        }
                    }
                    check(downloaded.isFile && downloaded.canRead()) { "原文件不可用" }
                    val actualBytes = downloaded.length().takeIf { it > 0L } ?: fileMeta.sizeBytes
                    finishEntry(assetId, transferId, Result.success(downloaded), actualBytes, cancelled = false)
                } catch (ce: CancellationException) {
                    finishEntry(assetId, transferId, Result.failure(ce), 0L, cancelled = true)
                } catch (err: Throwable) {
                    val isCancelledMsg = err.message?.contains("已取消") == true
                    finishEntry(assetId, transferId, Result.failure(err), 0L, cancelled = isCancelledMsg)
                }
            }
        }
    }

    private suspend fun reportEntryProgress(
        assetId: String,
        transferId: String,
        receivedBytes: Long,
        expectedBytes: Long?,
    ) {
        workMutex.withLock {
            val entry = entries[assetId] ?: return
            if (entry.transferId != transferId || entry.cancelledUnderlying) return
            if (receivedBytes <= entry.latestBytes) return
            entry.latestBytes = receivedBytes
            if (expectedBytes != null && expectedBytes > 0L) {
                entry.latestExpected = expectedBytes
            }
            val expected = entry.latestExpected ?: expectedBytes
            entry.tickets.values.forEach { it.reportProgress(receivedBytes, expected) }
        }
    }

    private suspend fun finishEntry(
        assetId: String,
        transferId: String,
        outcome: Result<File>,
        actualBytes: Long,
        cancelled: Boolean,
    ) {
        val ticketsToNotify: List<Ticket>
        workMutex.withLock {
            runningWorkers = max(0, runningWorkers - 1)
            val entry = entries[assetId]
            if (entry != null && entry.transferId == transferId) {
                entries.remove(assetId)
                val remaining = entry.tickets.filterValues { !it.cancelled.get() }
                if (cancelled && remaining.isNotEmpty()) {
                    // A new consumer arrived while the previous cancelled transfer was winding down.
                    val fresh = InFlightEntry(file = entry.file)
                    fresh.tickets.putAll(remaining)
                    entries[assetId] = fresh
                    waiting.addLast(assetId)
                    ticketsToNotify = emptyList()
                } else {
                    ticketsToNotify = remaining.values.toList()
                }
            } else {
                ticketsToNotify = emptyList()
            }
            drainLocked()
        }

        if (ticketsToNotify.isNotEmpty()) {
            outcome.fold(
                onSuccess = { file ->
                    ticketsToNotify.forEach { it.finishSuccess(file, actualBytes) }
                },
                onFailure = { err ->
                    val reason = err.message?.takeIf { it.isNotBlank() } ?: "原文件不可用"
                    ticketsToNotify.forEach { it.finishFailure(reason, err) }
                },
            )
        }
    }

    private fun applyTicketEvent(batchId: String, assetId: String, event: TicketEvent) {
        var summaryToEmit: String? = null
        var finishedBatch = false

        _batches.update { currentList ->
            val batchIdx = currentList.indexOfFirst { it.id == batchId }
            if (batchIdx < 0) return@update currentList
            val batch = currentList[batchIdx]
            val itemIdx = batch.items.indexOfFirst { it.id == assetId }
            if (itemIdx < 0) return@update currentList
            val currentItem = batch.items[itemIdx]
            if (!currentItem.status.isActive) return@update currentList

            val now = clockMs()
            val updatedItem = when (event) {
                TicketEvent.Started -> currentItem.copy(
                    status = OriginalDownloadItemStatus.Downloading,
                    startedAtMs = currentItem.startedAtMs ?: now,
                )
                is TicketEvent.Progress -> currentItem.copy(
                    status = OriginalDownloadItemStatus.Downloading,
                    startedAtMs = currentItem.startedAtMs ?: now,
                    bytes = max(currentItem.bytes, event.bytes),
                    expectedBytes = event.expected?.takeIf { it > 0L } ?: currentItem.expectedBytes,
                    receivedByteProgress = true,
                )
                is TicketEvent.Completed -> currentItem.copy(
                    status = OriginalDownloadItemStatus.Completed,
                    bytes = max(currentItem.bytes, event.bytes),
                    expectedBytes = if (event.bytes > 0L) event.bytes else currentItem.expectedBytes,
                )
                is TicketEvent.Failed -> currentItem.copy(
                    status = OriginalDownloadItemStatus.Failed(event.reason),
                )
                TicketEvent.Cancelled -> currentItem.copy(
                    status = OriginalDownloadItemStatus.Cancelled,
                )
            }

            val updatedItems = batch.items.toMutableList().apply { set(itemIdx, updatedItem) }
            val updatedBatch = batch.copy(items = updatedItems)

            if (updatedBatch.isActive) {
                currentList.toMutableList().apply { set(batchIdx, updatedBatch) }
            } else {
                finishedBatch = true
                if (updatedBatch.failedItems.isEmpty() && updatedBatch.completedCount == updatedBatch.items.size) {
                    if (updatedBatch.showsSuccessSummary) {
                        summaryToEmit = "已下载 ${updatedBatch.completedCount} 项原文件"
                    }
                    currentList.toMutableList().apply { removeAt(batchIdx) }
                } else {
                    currentList.toMutableList().apply { set(batchIdx, updatedBatch) }
                }
            }
        }

        if (finishedBatch) {
            batchStates.remove(batchId)
        }
        summaryToEmit?.let { msg -> onSummary?.invoke(msg) }
    }
}

internal fun normalizeAssetKey(raw: String): String = raw.trim().uppercase(Locale.ROOT)

/**
 * Formats elapsed or remaining durations strictly in Chinese regardless of device locale.
 * Matches `docs/BATCH_ORIGINAL_EXPORT_SYNC_SPEC.md` §2.1:
 * `X 小时 Y 分` / `X 分 Y 秒` / `X 秒`.
 */
fun formatChineseDuration(seconds: Double): String {
    val total = if (seconds.isFinite() && seconds > 0.0) floor(seconds).toLong() else 0L
    val hours = total / 3600L
    val minutes = (total % 3600L) / 60L
    val secs = total % 60L
    if (hours > 0L) {
        if (minutes > 0L) return "$hours 小时 $minutes 分"
        if (secs > 0L) return "$hours 小时 $secs 秒"
        return "$hours 小时"
    }
    if (minutes > 0L) {
        if (secs > 0L) return "$minutes 分 $secs 秒"
        return "$minutes 分"
    }
    return "$secs 秒"
}

fun formatDownloadBytes(bytes: Long): String {
    if (bytes <= 0L) return "0 B"
    if (bytes < 1024L) return "$bytes B"
    val kb = bytes / 1024.0
    if (kb < 1024.0) return String.format(Locale.US, "%.1f KB", kb)
    val mb = kb / 1024.0
    if (mb < 1024.0) return String.format(Locale.US, "%.1f MB", mb)
    return String.format(Locale.US, "%.2f GB", mb / 1024.0)
}

/**
 * Formats batch progress summary with zero middle dots (`·`), adhering to Android M3 Expressive spec.
 */
fun formatDownloadBatchSummary(batch: OriginalDownloadBatch): String {
    val completed = "${batch.completedCount}/${batch.items.size} 项"
    return when {
        batch.usesByteProgress ->
            "$completed  ${formatDownloadBytes(batch.transferredBytes)} / ${formatDownloadBytes(batch.totalKnownBytes)}"
        batch.hasByteProgress ->
            "$completed  已下载 ${formatDownloadBytes(batch.transferredBytes)}"
        else -> completed
    }
}

/**
 * Formats live throughput and pure-Chinese ETA when byte progress is available.
 */
fun formatDownloadRateAndEta(batch: OriginalDownloadBatch, nowMs: Long): String? {
    if (!batch.isActive || !batch.hasByteProgress || batch.transferredBytes <= 0L) return null
    val elapsedSeconds = max(1.0, (nowMs - batch.startedAtMs) / 1000.0)
    val rate = batch.transferredBytes.toDouble() / elapsedSeconds
    if (!rate.isFinite() || rate <= 0.0) return null
    return if (batch.usesByteProgress && batch.totalKnownBytes > batch.transferredBytes) {
        val remainingSeconds = (batch.totalKnownBytes - batch.transferredBytes).toDouble() / rate
        "${formatDownloadBytes(rate.toLong())}/s，约 ${formatChineseDuration(remainingSeconds)}"
    } else {
        "${formatDownloadBytes(rate.toLong())}/s"
    }
}

/**
 * Middle-truncates long filenames so both leading title context and trailing extension stay legible.
 */
fun middleEllipsizeFileName(name: String, maxChars: Int = 34): String {
    val clean = name.trim()
    if (clean.length <= maxChars || maxChars < 8) return clean
    val dotIdx = clean.lastIndexOf('.')
    val extLen = if (dotIdx > 0 && clean.length - dotIdx <= 10) clean.length - dotIdx else 0
    val tailLen = max(extLen + 4, (maxChars - 1) / 3).coerceAtMost(maxChars - 4)
    val headLen = (maxChars - 1 - tailLen).coerceAtLeast(3)
    return clean.take(headLen) + "…" + clean.takeLast(tailLen)
}
