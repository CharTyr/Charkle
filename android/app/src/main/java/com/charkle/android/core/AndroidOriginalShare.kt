package com.charkle.android.core

import android.app.Activity
import android.content.ClipData
import android.content.ClipDescription
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import kotlinx.coroutines.CancellationException
import java.io.File

/**
 * Canonical cross-platform user messages & lease timing constants for Android original export/share.
 * Matches `docs/BATCH_ORIGINAL_EXPORT_SYNC_SPEC.md` §1.2, §2.2 & §4.
 */
object OriginalShareContract {
    const val SHARE_LEASE_TTL_MS: Long = 5L * 60L * 1000L
    const val SHARE_ALL_FAILED_MESSAGE: String = "原文件下载失败，没有分享任何素材"
    const val EXTERNAL_OPEN_UNAVAILABLE_MESSAGE: String = "无法打开：原文件不可用"
    const val SHARE_LAUNCH_FAILED_MESSAGE: String = "无法分享所选内容，请稍后重试"

    fun sharePartialFailedMessage(readyCount: Int, failedCount: Int): String =
        "已准备 $readyCount 项原文件；$failedCount 项原文件下载失败，未分享"
}

data class ReadyOriginalFile(
    val asset: AssetDto,
    val file: File,
    val mimeType: String,
)

/**
 * Serializable, JVM-testable description of the share payload to dispatch to Android's system Chooser.
 */
sealed interface OriginalSharePayload {
    val chooserTitle: String

    data class TextLinks(
        val subject: String,
        val body: String,
        override val chooserTitle: String = "分享链接",
    ) : OriginalSharePayload

    data class SingleFile(
        val file: File,
        val mimeType: String,
        val subject: String,
        override val chooserTitle: String = "分享素材",
    ) : OriginalSharePayload

    data class MultipleFiles(
        val files: List<File>,
        val mimeType: String,
        override val chooserTitle: String = "分享素材",
    ) : OriginalSharePayload
}

/**
 * Structured outcome of the unified single / multi-select batch share pipeline.
 */
sealed interface BatchOriginalShareOutcome {
    data object EmptySelection : BatchOriginalShareOutcome
    data object Cancelled : BatchOriginalShareOutcome
    data class Shared(
        val payload: OriginalSharePayload,
        val readyCount: Int,
        val failedCount: Int,
        val warningMessage: String? = null,
    ) : BatchOriginalShareOutcome

    data class AllFailed(
        val failedCount: Int,
        val warningMessage: String = OriginalShareContract.SHARE_ALL_FAILED_MESSAGE,
    ) : BatchOriginalShareOutcome

    data class DispatchFailed(
        val warningMessage: String = OriginalShareContract.SHARE_LAUNCH_FAILED_MESSAGE,
    ) : BatchOriginalShareOutcome
}

/**
 * Pure cross-window drag payload builder output for tablet/foldable split-screen drag-out.
 * Guarantees cloud-only originals are NEVER substituted with Grid520 / Preview1400 thumbnails.
 */
data class CrossWindowDragPlan(
    val readyFiles: List<ReadyOriginalFile>,
    val missingCloudAssets: List<AssetDto>,
    val mimeType: String,
)

/** Returns `true` for pure online web bookmarks that do NOT own a bound local/cloud video file. */
fun isOnlineOnlyWebBookmark(asset: AssetDto): Boolean =
    asset.mediaKind == "webBookmark" && !hasPlayableBoundVideo(asset)

/**
 * Computes the effective MIME type for single or multi-file sharing:
 * - Single item: exact asset MIME (`resolveMimeTypeForAsset`)
 * - Homogeneous visual/audio/text media (e.g. PNG + JPG): primary wildcard (image, video, audio, text)
 * - Identical non-wildcard application MIME (e.g. multiple PDFs): exact MIME (`application/pdf`)
 * - Mixed media classes: wildcard catch-all
 */
fun resolveBatchShareMimeType(items: List<ReadyOriginalFile>): String {
    if (items.isEmpty()) return "*/*"
    if (items.size == 1) return items.first().mimeType.ifBlank { "*/*" }
    val normalized = items.map { it.mimeType.trim().lowercase().ifBlank { "*/*" } }
    if (normalized.any { it == "*/*" || !it.contains('/') }) return "*/*"
    val primaries = normalized.map { it.substringBefore('/') }.toSet()
    if (primaries.size == 1) {
        val primary = primaries.first()
        if (primary in setOf("image", "video", "audio", "text")) {
            return "$primary/*"
        }
        val distinctExact = normalized.toSet()
        if (distinctExact.size == 1) {
            return distinctExact.first()
        }
    }
    return "*/*"
}

/**
 * Builds a `text/plain` share payload when all selected items are pure online bookmarks.
 */
fun buildOnlineBookmarksSharePayload(bookmarks: List<AssetDto>): OriginalSharePayload.TextLinks? {
    val entries = bookmarks.mapNotNull { asset ->
        val url = asset.sourceUrl?.trim()?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
        val title = asset.title.trim()
        title to url
    }
    if (entries.isEmpty()) return null
    return if (entries.size == 1) {
        val (title, url) = entries.first()
        OriginalSharePayload.TextLinks(
            subject = title,
            body = if (title.isNotBlank()) "$title\n$url" else url,
            chooserTitle = "分享链接",
        )
    } else {
        OriginalSharePayload.TextLinks(
            subject = "分享 ${entries.size} 条链接",
            body = entries.joinToString("\n") { (title, url) ->
                if (title.isNotBlank()) "$title\n$url" else url
            },
            chooserTitle = "分享链接",
        )
    }
}

/**
 * Builds a single-file or multi-file share payload from verified local original files.
 */
fun buildOriginalFilesSharePayload(ready: List<ReadyOriginalFile>): OriginalSharePayload? {
    if (ready.isEmpty()) return null
    return if (ready.size == 1) {
        val item = ready.first()
        OriginalSharePayload.SingleFile(
            file = item.file,
            mimeType = item.mimeType.ifBlank { "*/*" },
            subject = item.asset.title,
            chooserTitle = "分享素材",
        )
    } else {
        OriginalSharePayload.MultipleFiles(
            files = ready.map { it.file },
            mimeType = resolveBatchShareMimeType(ready),
            chooserTitle = "分享素材",
        )
    }
}

/**
 * JVM-testable mirror of the Android share [Intent] action, MIME type, stream URIs,
 * `ClipData` URI list, and `FLAG_GRANT_READ_URI_PERMISSION` flag.
 */
data class OriginalShareIntentSpec(
    val action: String,
    val mimeType: String,
    val subject: String? = null,
    val textBody: String? = null,
    val streamUris: List<String> = emptyList(),
    val clipDataUris: List<String> = emptyList(),
    val grantReadUriPermission: Boolean = false,
)

/**
 * Produces the canonical [OriginalShareIntentSpec] matching [buildOriginalShareIntent].
 */
fun describeOriginalShareIntent(
    payload: OriginalSharePayload,
    uriStringForFile: (File) -> String,
): OriginalShareIntentSpec = when (payload) {
    is OriginalSharePayload.TextLinks -> OriginalShareIntentSpec(
        action = Intent.ACTION_SEND,
        mimeType = "text/plain",
        subject = payload.subject.takeIf { it.isNotBlank() },
        textBody = payload.body,
        grantReadUriPermission = false,
    )
    is OriginalSharePayload.SingleFile -> {
        val uri = uriStringForFile(payload.file)
        OriginalShareIntentSpec(
            action = Intent.ACTION_SEND,
            mimeType = payload.mimeType.ifBlank { "*/*" },
            subject = payload.subject.takeIf { it.isNotBlank() },
            streamUris = listOf(uri),
            clipDataUris = listOf(uri),
            grantReadUriPermission = true,
        )
    }
    is OriginalSharePayload.MultipleFiles -> {
        val uris = payload.files.map(uriStringForFile)
        OriginalShareIntentSpec(
            action = Intent.ACTION_SEND_MULTIPLE,
            mimeType = payload.mimeType.ifBlank { "*/*" },
            streamUris = uris,
            clipDataUris = uris,
            grantReadUriPermission = true,
        )
    }
}

/**
 * Builds the Android share [Intent] with complete `ClipData` and `FLAG_GRANT_READ_URI_PERMISSION`
 * so Android 10-16 System Chooser propagates read grants to every URI in `ACTION_SEND_MULTIPLE`.
 */
fun buildOriginalShareIntent(
    payload: OriginalSharePayload,
    uriForFile: (File) -> Uri,
): Intent = when (payload) {
    is OriginalSharePayload.TextLinks -> Intent(Intent.ACTION_SEND).apply {
        type = "text/plain"
        if (payload.subject.isNotBlank()) {
            putExtra(Intent.EXTRA_SUBJECT, payload.subject)
        }
        putExtra(Intent.EXTRA_TEXT, payload.body)
    }
    is OriginalSharePayload.SingleFile -> {
        val uri = uriForFile(payload.file)
        val mime = payload.mimeType.ifBlank { "*/*" }
        Intent(Intent.ACTION_SEND).apply {
            type = mime
            putExtra(Intent.EXTRA_STREAM, uri)
            if (payload.subject.isNotBlank()) {
                putExtra(Intent.EXTRA_SUBJECT, payload.subject)
            }
            clipData = ClipData(
                ClipDescription(payload.file.name, arrayOf(mime)),
                ClipData.Item(uri),
            )
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    }
    is OriginalSharePayload.MultipleFiles -> {
        val uris = ArrayList<Uri>(payload.files.size)
        for (file in payload.files) {
            uris.add(uriForFile(file))
        }
        val mime = payload.mimeType.ifBlank { "*/*" }
        val clip = ClipData(
            ClipDescription(payload.chooserTitle, arrayOf(mime)),
            ClipData.Item(uris.first()),
        ).apply {
            for (idx in 1 until uris.size) {
                addItem(ClipData.Item(uris[idx]))
            }
        }
        Intent(Intent.ACTION_SEND_MULTIPLE).apply {
            type = mime
            putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
            clipData = clip
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    }
}

/**
 * Launches Android's system Share Chooser via `FileProvider` (`Originals/<UUID>/<storageFileName>`),
 * exposing the real human-readable filename and read grants for every URI.
 */
fun launchOriginalSharePayload(
    context: Context,
    payload: OriginalSharePayload,
): Boolean = runCatching {
    val authority = "${context.packageName}.fileprovider"
    val shareIntent = buildOriginalShareIntent(payload) { file ->
        FileProvider.getUriForFile(context, authority, file)
    }
    val chooser = Intent.createChooser(shareIntent, payload.chooserTitle).apply {
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        if (context !is Activity) {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
    }
    context.startActivity(chooser)
    true
}.getOrDefault(false)

/**
 * Builds a strict cross-window drag plan (`startDragAndDrop`) for tablet/foldable split screen:
 * - Resolves deduplicated stack primary IDs in selection order
 * - Includes ONLY verified cached real original files (never `Grid520` / `Preview1400` thumbnails!)
 * - Returns uncached cloud originals separately so the caller can pre-download them in
 *   `OriginalDownloadCenter` (`OriginalDownloadSource.DragOut`).
 */
fun prepareCrossWindowDragPlan(
    deduplicatedAssets: List<AssetDto>,
    cachedOriginalPaths: Map<String, String>,
): CrossWindowDragPlan {
    val ready = mutableListOf<ReadyOriginalFile>()
    val missing = mutableListOf<AssetDto>()
    for (asset in deduplicatedAssets) {
        if (isOnlineOnlyWebBookmark(asset)) continue
        val key = normalizeAssetKey(asset.id)
        val file = cachedOriginalPaths[key]?.let(::File)?.takeIf { isVerifiedOriginalFile(it) }
        if (file != null) {
            ready.add(
                ReadyOriginalFile(
                    asset = asset,
                    file = file,
                    mimeType = resolveMimeTypeForAsset(asset, file.name),
                )
            )
        } else {
            missing.add(asset)
        }
    }
    return CrossWindowDragPlan(
        readyFiles = ready,
        missingCloudAssets = missing,
        mimeType = resolveBatchShareMimeType(ready),
    )
}

/**
 * Builds a `ClipData` strictly from verified cached originals for Android `startDragAndDrop`.
 * Returns `null` when no verified original is ready locally (never substitutes thumbnails).
 */
fun buildStrictDragClipData(
    plan: CrossWindowDragPlan,
    uriForFile: (File) -> Uri,
): ClipData? {
    if (plan.readyFiles.isEmpty()) return null
    val first = plan.readyFiles.first()
    val clip = ClipData(
        ClipDescription(first.file.name, arrayOf(plan.mimeType)),
        ClipData.Item(uriForFile(first.file)),
    )
    for (idx in 1 until plan.readyFiles.size) {
        clip.addItem(ClipData.Item(uriForFile(plan.readyFiles[idx].file)))
    }
    return clip
}

/**
 * Guards against ever mistaking a `Thumbnails/` or `Previews/` image for a real original file.
 */
fun isVerifiedOriginalFile(file: File): Boolean {
    if (!file.isFile || !file.canRead()) return false
    val normalized = file.path.replace('\\', '/')
    if (normalized.contains("/Thumbnails/") || normalized.contains("/Previews/")) {
        return false
    }
    return true
}

/**
 * Unified single-item & uncapped multi-select batch original share pipeline:
 * 1. Deduplicate selected IDs in original selection order (stack primaries unless `exactVersion = true`)
 * 2. Pure online-only bookmarks -> text link share (single or newline-joined multi-link)
 * 3. File-backed assets -> acquire `OriginalCacheLease` BEFORE cache lookup -> batch check cached
 *    originals -> single-transaction batch touch for local hits -> bounded 4-way download via
 *    `OriginalDownloadCenter` for missing cloud items -> verify real files (zero thumbnail fallback!)
 *    -> retain lease for 5 minutes upon launching Chooser (release immediately on cancel or all-failed)
 *    -> emit exact §2.2 warning messages for partial or total failures.
 */
suspend fun executeUnifiedOriginalShare(
    selectedAssetIds: List<String>,
    exactVersion: Boolean,
    deduplicateIds: suspend (assetIds: List<String>, exactVersion: Boolean) -> List<String>,
    fetchAssetsById: suspend (assetIds: List<String>) -> Map<String, AssetDto>,
    acquireLease: suspend (assetIds: List<String>) -> String?,
    retainLease: (token: String?, durationMs: Long) -> Unit,
    releaseLease: suspend (token: String?) -> Unit,
    lookupCachedOriginals: suspend (assetIds: List<String>) -> Map<String, String>,
    touchCachedOriginals: suspend (assetIds: List<String>) -> Unit,
    downloadMissingOriginals: suspend (files: List<OriginalDownloadFile>) -> OriginalDownloadBatchResult,
    onOriginalsMaterialized: (Map<String, File>) -> Unit = {},
    dispatchShare: (OriginalSharePayload) -> Boolean,
): BatchOriginalShareOutcome {
    if (selectedAssetIds.isEmpty()) return BatchOriginalShareOutcome.EmptySelection

    val deduplicatedIds = deduplicateIds(selectedAssetIds, exactVersion)
        .map(::normalizeAssetKey)
        .filter { it.isNotEmpty() }
        .distinct()
    if (deduplicatedIds.isEmpty()) return BatchOriginalShareOutcome.EmptySelection

    val assetMap = fetchAssetsById(deduplicatedIds)
    val orderedAssets = deduplicatedIds.mapNotNull { id -> assetMap[id] }
    val missingRecords = deduplicatedIds.size - orderedAssets.size
    if (orderedAssets.isEmpty()) return BatchOriginalShareOutcome.AllFailed(deduplicatedIds.size)

    val onlineBookmarks = mutableListOf<AssetDto>()
    val fileTargets = mutableListOf<AssetDto>()
    for (asset in orderedAssets) {
        if (isOnlineOnlyWebBookmark(asset)) {
            onlineBookmarks.add(asset)
        } else {
            fileTargets.add(asset)
        }
    }

    // All selected items are pure online bookmarks (no bound video files).
    if (fileTargets.isEmpty()) {
        val textPayload = buildOnlineBookmarksSharePayload(onlineBookmarks)
            ?: return BatchOriginalShareOutcome.AllFailed(onlineBookmarks.size)
        return if (dispatchShare(textPayload)) {
            BatchOriginalShareOutcome.Shared(
                payload = textPayload,
                readyCount = onlineBookmarks.size,
                failedCount = missingRecords,
                warningMessage = if (missingRecords == 0) null else
                    OriginalShareContract.sharePartialFailedMessage(onlineBookmarks.size, missingRecords),
            )
        } else {
            BatchOriginalShareOutcome.DispatchFailed()
        }
    }

    val targetIds = fileTargets.map { normalizeAssetKey(it.id) }
    val leaseToken = acquireLease(targetIds)
    var leaseRetained = false
    try {
        val rawCached = lookupCachedOriginals(targetIds)
        val verifiedCached = LinkedHashMap<String, File>()
        for ((rawId, path) in rawCached) {
            val key = normalizeAssetKey(rawId)
            val file = File(path)
            if (isVerifiedOriginalFile(file)) {
                verifiedCached[key] = file
            }
        }

        if (verifiedCached.isNotEmpty()) {
            // Single-transaction batch touch for all locally cached hits.
            runCatching { touchCachedOriginals(verifiedCached.keys.toList()) }
        }

        val missingFiles = fileTargets
            .filter { !verifiedCached.containsKey(normalizeAssetKey(it.id)) }
            .map { OriginalDownloadFile.fromAsset(it) }

        val downloadedById: Map<String, File>
        if (missingFiles.isNotEmpty()) {
            val batchResult = downloadMissingOriginals(missingFiles)
            if (batchResult.cancelled) {
                return BatchOriginalShareOutcome.Cancelled
            }
            downloadedById = batchResult.resolved
                .mapKeys { normalizeAssetKey(it.key) }
                .filterValues { isVerifiedOriginalFile(it) }
            if (downloadedById.isNotEmpty()) {
                onOriginalsMaterialized(downloadedById)
            }
        } else {
            downloadedById = emptyMap()
        }

        // Assemble ready items strictly in original selection order.
        val readyItems = ArrayList<ReadyOriginalFile>(fileTargets.size)
        for (asset in fileTargets) {
            val key = normalizeAssetKey(asset.id)
            val file = verifiedCached[key] ?: downloadedById[key] ?: continue
            readyItems.add(
                ReadyOriginalFile(
                    asset = asset,
                    file = file,
                    mimeType = resolveMimeTypeForAsset(asset, file.name),
                )
            )
        }

        val failedCount = fileTargets.size - readyItems.size + missingRecords
        val payload = buildOriginalFilesSharePayload(readyItems)
            ?: return BatchOriginalShareOutcome.AllFailed(
                failedCount = failedCount,
                warningMessage = OriginalShareContract.SHARE_ALL_FAILED_MESSAGE,
            )

        // The lease is already active. Transfer its lifetime only after the chooser accepts the payload.
        if (!dispatchShare(payload)) return BatchOriginalShareOutcome.DispatchFailed()
        retainLease(leaseToken, OriginalShareContract.SHARE_LEASE_TTL_MS)
        leaseRetained = true

        val warning = if (failedCount > 0) {
            OriginalShareContract.sharePartialFailedMessage(readyItems.size, failedCount)
        } else {
            null
        }
        return BatchOriginalShareOutcome.Shared(
            payload = payload,
            readyCount = readyItems.size,
            failedCount = failedCount,
            warningMessage = warning,
        )
    } catch (ce: CancellationException) {
        throw ce
    } finally {
        if (!leaseRetained) {
            releaseLease(leaseToken)
        }
    }
}
