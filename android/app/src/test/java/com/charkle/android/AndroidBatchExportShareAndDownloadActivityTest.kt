package com.charkle.android

import android.content.Intent
import com.charkle.android.core.AssetDto
import com.charkle.android.core.BatchOriginalShareOutcome
import com.charkle.android.core.ExternalOpenResult
import com.charkle.android.core.OriginalCacheLeaseBackend
import com.charkle.android.core.OriginalDownloadBatch
import com.charkle.android.core.OriginalDownloadBatchResult
import com.charkle.android.core.OriginalDownloadCanceller
import com.charkle.android.core.OriginalDownloadCenter
import com.charkle.android.core.OriginalDownloadExecutor
import com.charkle.android.core.OriginalDownloadFile
import com.charkle.android.core.OriginalDownloadItem
import com.charkle.android.core.OriginalDownloadItemStatus
import com.charkle.android.core.OriginalDownloadSource
import com.charkle.android.core.OriginalShareContract
import com.charkle.android.core.OriginalSharePayload
import com.charkle.android.core.ReadyOriginalFile
import com.charkle.android.core.TimedOriginalLeaseManager
import com.charkle.android.core.buildOnlineBookmarksSharePayload
import com.charkle.android.core.describeOriginalShareIntent
import com.charkle.android.core.executeUnifiedOriginalShare
import com.charkle.android.core.formatChineseDuration
import com.charkle.android.core.formatDownloadBatchSummary
import com.charkle.android.core.formatDownloadRateAndEta
import com.charkle.android.core.isVerifiedOriginalFile
import com.charkle.android.core.middleEllipsizeFileName
import com.charkle.android.core.prepareCrossWindowDragPlan
import com.charkle.android.core.resolveBatchShareMimeType
import com.charkle.android.ui.detail.ExternalOpenDispatcher
import com.charkle.android.ui.detail.openAssetOriginalExternally
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.UUID
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger

class AndroidBatchExportShareAndDownloadActivityTest {

    private fun makeAsset(
        id: String,
        fileName: String,
        mediaKind: String = "image",
        mimeType: String = "image/png",
        fileSizeBytes: Long = 2048L,
        sourceUrl: String? = null,
        driveFileId: String? = "drive-$id",
    ) = AssetDto(
        id = id,
        title = fileName.substringBeforeLast('.'),
        fileName = fileName,
        mediaKind = mediaKind,
        mimeType = mimeType,
        fileSizeBytes = fileSizeBytes,
        sourceUrl = sourceUrl,
        driveFileId = driveFileId,
    )

    @Test
    fun strictOriginalGuard_rejectsThumbnailsAndPreviews_andOfflineShareNeverFallsBackToThumbnail() =
        runBlocking {
            val root = Files.createTempDirectory("charkle-strict-orig-test").toFile()
            try {
                val assetId = "11111111-1111-4111-8111-111111111111"
                val thumbsDir = File(root, "Thumbnails").apply { mkdirs() }
                val previewsDir = File(root, "Previews").apply { mkdirs() }
                val origDir = File(root, "Originals/$assetId").apply { mkdirs() }

                val gridThumb = File(thumbsDir, "$assetId.jpg").apply { writeText("grid-thumb") }
                val previewThumb = File(previewsDir, "$assetId.jpg").apply { writeText("preview-thumb") }
                val realOrig = File(origDir, "Final Poster.psd").apply { writeText("real-psd-bytes") }

                assertFalse(isVerifiedOriginalFile(gridThumb))
                assertFalse(isVerifiedOriginalFile(previewThumb))
                assertTrue(isVerifiedOriginalFile(realOrig))

                // External open MUST reject thumbnail files even if resolved path somehow points to Thumbnails/
                val asset = makeAsset(
                    id = assetId,
                    fileName = "Final Poster.psd",
                    mediaKind = "designFile",
                    mimeType = "image/vnd.adobe.photoshop",
                )
                val openResult = openAssetOriginalExternally(
                    asset = asset,
                    resolveOriginal = { Result.success(gridThumb) },
                    dispatcher = ExternalOpenDispatcher {
                        fail("must never open thumbnail as original")
                        ExternalOpenResult.Opened
                    },
                )
                assertTrue(openResult is ExternalOpenResult.OriginalUnavailable)

                // Batch share when offline & only thumbnail exists -> MUST fail cleanly without dispatching share
                var releasedLease: String? = null
                var shareDispatched = false
                val outcome = executeUnifiedOriginalShare(
                    selectedAssetIds = listOf(assetId),
                    exactVersion = false,
                    deduplicateIds = { ids, _ -> ids },
                    fetchAssetsById = { mapOf(assetId to asset) },
                    acquireLease = { "LEASE-OFFLINE" },
                    retainLease = { _, _ -> fail("must not retain lease when all failed") },
                    releaseLease = { releasedLease = it },
                    // Even if lookup erroneously returned a thumbnail path, strict guard filters it out!
                    lookupCachedOriginals = { mapOf(assetId to gridThumb.absolutePath) },
                    touchCachedOriginals = { fail("must not touch unverified thumbnail") },
                    downloadMissingOriginals = { files ->
                        OriginalDownloadBatchResult(
                            batchId = "batch-offline",
                            resolved = emptyMap(),
                            failed = files.associate { it.id to "网络不可用" },
                            cancelled = false,
                        )
                    },
                    dispatchShare = {
                        shareDispatched = true
                        true
                    },
                )
                assertFalse(shareDispatched)
                assertEquals("LEASE-OFFLINE", releasedLease)
                assertTrue(outcome is BatchOriginalShareOutcome.AllFailed)
                assertEquals(
                    OriginalShareContract.SHARE_ALL_FAILED_MESSAGE,
                    (outcome as BatchOriginalShareOutcome.AllFailed).warningMessage,
                )
            } finally {
                root.deleteRecursively()
            }
        }

    @Test
    fun rejectedChooserReleasesTheActiveLeaseOnce() = runBlocking {
        val root = Files.createTempDirectory("share-rejected").toFile()
        try {
            val file = File(root, "photo.png").apply { writeText("original") }
            val asset = makeAsset("A", file.name)
            var releases = 0
            val outcome = executeUnifiedOriginalShare(
                selectedAssetIds = listOf(asset.id),
                exactVersion = true,
                deduplicateIds = { ids, _ -> ids },
                fetchAssetsById = { mapOf(asset.id to asset) },
                acquireLease = { "active" },
                retainLease = { _, _ -> fail("rejected share cannot retain a lease") },
                releaseLease = { releases++ },
                lookupCachedOriginals = { mapOf(asset.id to file.absolutePath) },
                touchCachedOriginals = {},
                downloadMissingOriginals = { error("cached original") },
                dispatchShare = { false }
            )
            assertTrue(outcome is BatchOriginalShareOutcome.DispatchFailed)
            assertEquals(1, releases)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun batchShare_supportsOver50ItemsWithoutCap_preservesSelectionOrder_leases5Min_andBuildsClipData() =
        runBlocking {
            val root = Files.createTempDirectory("charkle-batch-55-test").toFile()
            try {
                // 55 distinct assets (> legacy 32 cap), plus duplicate stack entry resolved to primary.
                val ids = (1..55).map { idx ->
                    String.format("00000000-0000-4000-8000-%012d", idx)
                }
                val duplicateHistoricalId = "00000000-0000-4000-8000-999999999999"
                val assetsById = LinkedHashMap<String, AssetDto>()
                val cachedMap = LinkedHashMap<String, String>()
                val cloudFiles = LinkedHashMap<String, File>()

                ids.forEachIndexed { idx, id ->
                    val name = "Reference_${idx + 1}.png"
                    assetsById[id] = makeAsset(id = id, fileName = name, mimeType = "image/png")
                    val origDir = File(root, "Originals/$id").apply { mkdirs() }
                    val file = File(origDir, name).apply { writeText("payload-${idx + 1}") }
                    if (idx < 40) {
                        cachedMap[id] = file.absolutePath
                    } else {
                        cloudFiles[id] = file
                    }
                }

                // Selection puts duplicateHistoricalId first (maps to ids[0]), then ids[1..54], then ids[0] again.
                val selection = listOf(duplicateHistoricalId) + ids.drop(1) + listOf(ids[0])
                val events = mutableListOf<String>()
                var touchCalls = 0
                var touchedCount = 0
                var retainedToken: String? = null
                var retainedDurationMs = 0L
                var dispatchedPayload: OriginalSharePayload? = null

                val outcome = executeUnifiedOriginalShare(
                    selectedAssetIds = selection,
                    exactVersion = false,
                    deduplicateIds = { raw, exact ->
                        assertFalse(exact)
                        raw.map { if (it == duplicateHistoricalId) ids[0] else it }.distinct()
                    },
                    fetchAssetsById = { assetsById },
                    acquireLease = { requested ->
                        events.add("lease:${requested.size}")
                        "LEASE-55"
                    },
                    retainLease = { token, durationMs ->
                        retainedToken = token
                        retainedDurationMs = durationMs
                    },
                    releaseLease = { fail("lease should stay retained after successful share") },
                    lookupCachedOriginals = {
                        events.add("lookup")
                        cachedMap
                    },
                    touchCachedOriginals = { touched ->
                        touchCalls += 1
                        touchedCount = touched.size
                    },
                    downloadMissingOriginals = { missing ->
                        assertEquals(15, missing.size)
                        OriginalDownloadBatchResult(
                            batchId = "b-55",
                            resolved = missing.associate { it.id to cloudFiles.getValue(it.id) },
                            failed = emptyMap(),
                            cancelled = false,
                        )
                    },
                    dispatchShare = { payload ->
                        dispatchedPayload = payload
                        true
                    },
                )

                assertEquals(listOf("lease:55", "lookup"), events)
                assertEquals(1, touchCalls)
                assertEquals(40, touchedCount)
                assertEquals("LEASE-55", retainedToken)
                assertEquals(OriginalShareContract.SHARE_LEASE_TTL_MS, retainedDurationMs)
                assertTrue(outcome is BatchOriginalShareOutcome.Shared)
                val shared = outcome as BatchOriginalShareOutcome.Shared
                assertEquals(55, shared.readyCount)
                assertEquals(0, shared.failedCount)
                assertNull(shared.warningMessage)

                val multiPayload = dispatchedPayload as OriginalSharePayload.MultipleFiles
                assertEquals(55, multiPayload.files.size)
                assertEquals("Reference_1.png", multiPayload.files.first().name)
                assertEquals("Reference_55.png", multiPayload.files.last().name)

                val intentSpec = describeOriginalShareIntent(multiPayload) { f ->
                    "content://com.charkle.android.fileprovider/charkle_library/Originals/${f.parentFile?.name}/${f.name}"
                }
                assertEquals(Intent.ACTION_SEND_MULTIPLE, intentSpec.action)
                assertEquals("image/*", intentSpec.mimeType)
                assertEquals(55, intentSpec.streamUris.size)
                assertEquals(intentSpec.streamUris, intentSpec.clipDataUris)
                assertTrue(intentSpec.grantReadUriPermission)
            } finally {
                root.deleteRecursively()
            }
        }

    @Test
    fun batchShare_handlesPartialFailure_singleFileActionSend_mixedMime_andOnlineBookmarks() =
        runBlocking {
            val root = Files.createTempDirectory("charkle-share-modes-test").toFile()
            try {
                val imgId = "10000000-0000-4000-8000-000000000001"
                val pdfId = "10000000-0000-4000-8000-000000000002"
                val failId = "10000000-0000-4000-8000-000000000003"
                val bmId1 = "10000000-0000-4000-8000-000000000004"
                val bmId2 = "10000000-0000-4000-8000-000000000005"

                val imgFile = File(File(root, "Originals/$imgId").apply { mkdirs() }, "Shot.jpg")
                    .apply { writeText("jpg") }
                val pdfFile = File(File(root, "Originals/$pdfId").apply { mkdirs() }, "Deck.pdf")
                    .apply { writeText("pdf") }

                val imgAsset = makeAsset(imgId, "Shot.jpg", "image", "image/jpeg")
                val pdfAsset = makeAsset(pdfId, "Deck.pdf", "document", "application/pdf")
                val failAsset = makeAsset(failId, "Missing.mp4", "video", "video/mp4")
                val bm1 = makeAsset(
                    id = bmId1,
                    fileName = "Bookmark1.url",
                    mediaKind = "webBookmark",
                    mimeType = "text/uri-list",
                    sourceUrl = "https://example.com/a",
                    driveFileId = null,
                ).copy(title = "参考链接 A")
                val bm2 = makeAsset(
                    id = bmId2,
                    fileName = "Bookmark2.url",
                    mediaKind = "webBookmark",
                    mimeType = "text/uri-list",
                    sourceUrl = "https://example.com/b",
                    driveFileId = null,
                ).copy(title = "参考链接 B")

                // 1) Mixed selection (2 ready originals + 1 failed original + 1 online bookmark)
                // Online bookmark does not inflate failedCount; mixed MIME resolves to */*.
                var capturedPayload: OriginalSharePayload? = null
                val partialOutcome = executeUnifiedOriginalShare(
                    selectedAssetIds = listOf(imgId, pdfId, failId, bmId1),
                    exactVersion = false,
                    deduplicateIds = { ids, _ -> ids },
                    fetchAssetsById = {
                        mapOf(
                            imgId to imgAsset,
                            pdfId to pdfAsset,
                            failId to failAsset,
                            bmId1 to bm1,
                        )
                    },
                    acquireLease = { "LEASE-PARTIAL" },
                    retainLease = { _, _ -> },
                    releaseLease = {},
                    lookupCachedOriginals = {
                        mapOf(imgId to imgFile.absolutePath, pdfId to pdfFile.absolutePath)
                    },
                    touchCachedOriginals = {},
                    downloadMissingOriginals = { missing ->
                        assertEquals(listOf(failId), missing.map { it.id })
                        OriginalDownloadBatchResult(
                            batchId = "b-partial",
                            resolved = emptyMap(),
                            failed = mapOf(failId to "连接超时"),
                            cancelled = false,
                        )
                    },
                    dispatchShare = {
                        capturedPayload = it
                        true
                    },
                )
                assertTrue(partialOutcome is BatchOriginalShareOutcome.Shared)
                val partialShared = partialOutcome as BatchOriginalShareOutcome.Shared
                assertEquals(2, partialShared.readyCount)
                assertEquals(1, partialShared.failedCount)
                assertEquals("已准备 2 项原文件；1 项原文件下载失败，未分享", partialShared.warningMessage)
                val multi = capturedPayload as OriginalSharePayload.MultipleFiles
                assertEquals("*/*", multi.mimeType)

                // 2) Single ready file uses ACTION_SEND with ClipData & read grant
                val singlePayload = OriginalSharePayload.SingleFile(
                    file = imgFile,
                    mimeType = "image/jpeg",
                    subject = imgAsset.title,
                )
                val singleSpec = describeOriginalShareIntent(singlePayload) { "content://uri/${it.name}" }
                assertEquals(Intent.ACTION_SEND, singleSpec.action)
                assertEquals("image/jpeg", singleSpec.mimeType)
                assertEquals(listOf("content://uri/Shot.jpg"), singleSpec.streamUris)
                assertEquals(listOf("content://uri/Shot.jpg"), singleSpec.clipDataUris)
                assertTrue(singleSpec.grantReadUriPermission)

                // 3) Pure online bookmarks (multiple) merge newline-separated title + URL
                val textPayload = buildOnlineBookmarksSharePayload(listOf(bm1, bm2))
                assertNotNull(textPayload)
                assertEquals("参考链接 A\nhttps://example.com/a\n参考链接 B\nhttps://example.com/b", textPayload?.body)
                val textSpec = describeOriginalShareIntent(textPayload!!) { "" }
                assertEquals(Intent.ACTION_SEND, textSpec.action)
                assertEquals("text/plain", textSpec.mimeType)

                // 4) Identical application MIME (2 PDFs) keeps application/pdf
                val twoPdfsMime = resolveBatchShareMimeType(
                    listOf(
                        ReadyOriginalFile(pdfAsset, pdfFile, "application/pdf"),
                        ReadyOriginalFile(pdfAsset, pdfFile, "application/pdf"),
                    )
                )
                assertEquals("application/pdf", twoPdfsMime)
            } finally {
                root.deleteRecursively()
            }
        }

    @Test
    fun downloadCenter_boundsParallelismTo4_multiplexesConsumers_isolatesCancel_andRetriesFailed() =
        runBlocking {
            val root = Files.createTempDirectory("charkle-dl-center-test").toFile()
            val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
            try {
                // 1) Verify bounded concurrency <= 4 across 12 files
                val inFlight = AtomicInteger(0)
                val maxInFlight = AtomicInteger(0)
                val summaries = CopyOnWriteArrayList<String>()

                val boundedCenter = OriginalDownloadCenter(
                    scope = scope,
                    executor = OriginalDownloadExecutor { id, _, onProgress ->
                        val active = inFlight.incrementAndGet()
                        maxInFlight.updateAndGet { prev -> maxOf(prev, active) }
                        try {
                            onProgress(512L, 1024L)
                            delay(25)
                            onProgress(1024L, 1024L)
                            File(root, "$id.bin").apply { writeBytes(ByteArray(1024)) }
                        } finally {
                            inFlight.decrementAndGet()
                        }
                    },
                    parallelism = 4,
                    onSummary = { summaries.add(it) },
                )

                val files12 = (1..12).map { i ->
                    OriginalDownloadFile(
                        id = String.format("20000000-0000-4000-8000-%012d", i),
                        name = "Asset_$i.png",
                        sizeBytes = 1024L,
                    )
                }
                val res12 = boundedCenter.downloadBatch(
                    files = files12,
                    source = OriginalDownloadSource.Share,
                    showsSuccessSummary = false,
                )
                assertFalse(res12.cancelled)
                assertEquals(12, res12.resolved.size)
                assertTrue("peak concurrency must be <= 4, was ${maxInFlight.get()}", maxInFlight.get() <= 4)
                assertTrue("all-success batch should auto-collapse", boundedCenter.batches.value.isEmpty())

                // 2) Single-flight multiplexing + late joiner progress replay + isolated batch cancel
                val sharedId = "30000000-0000-4000-8000-000000000001"
                val underlyingStarts = AtomicInteger(0)
                val cancelledConsumers = CopyOnWriteArrayList<String>()
                val halfwayReached = CompletableDeferred<Unit>()
                val allowFinish = CompletableDeferred<Unit>()

                val muxCenter = OriginalDownloadCenter(
                    scope = scope,
                    executor = OriginalDownloadExecutor { id, _, onProgress ->
                        underlyingStarts.incrementAndGet()
                        onProgress(4_000L, 10_000L)
                        halfwayReached.complete(Unit)
                        allowFinish.await()
                        onProgress(10_000L, 10_000L)
                        File(root, "$id.mp4").apply { writeBytes(ByteArray(10_000)) }
                    },
                    canceller = OriginalDownloadCanceller { cid -> cancelledConsumers.add(cid) },
                    parallelism = 4,
                )

                val fileSpec = OriginalDownloadFile(sharedId, "Clip.mp4", 10_000L)
                val handleA = muxCenter.startBatch(listOf(fileSpec), OriginalDownloadSource.Share)
                halfwayReached.await()

                val handleB = muxCenter.startBatch(listOf(fileSpec), OriginalDownloadSource.OpenExternal)
                // Give brief settle time for replay into batch B
                delay(30)
                val batchBState = muxCenter.batches.value.first { it.id == handleB.batchId }
                assertTrue("late joiner must replay latest byte progress", batchBState.transferredBytes >= 4_000L)
                assertEquals(1, underlyingStarts.get())

                // Cancelling batch A MUST NOT cancel batch B or the underlying consumer
                handleA.cancel()
                val resA = handleA.await()
                assertTrue(resA.cancelled)
                delay(30)
                assertTrue("underlying consumer must stay alive while batch B is active", cancelledConsumers.isEmpty())

                allowFinish.complete(Unit)
                val resB = handleB.await()
                assertFalse(resB.cancelled)
                assertEquals(1, resB.resolved.size)
                assertEquals(1, underlyingStarts.get())

                // 3) Failure retention + retryFailed with success summary toast
                val flakyId = "40000000-0000-4000-8000-000000000001"
                val attempts = AtomicInteger(0)
                val retrySummaries = CopyOnWriteArrayList<String>()
                val retryCenter = OriginalDownloadCenter(
                    scope = scope,
                    executor = OriginalDownloadExecutor { id, _, onProgress ->
                        if (attempts.incrementAndGet() == 1) {
                            throw IllegalStateException("网络断开")
                        }
                        onProgress(2048L, 2048L)
                        File(root, "$id.jpg").apply { writeBytes(ByteArray(2048)) }
                    },
                    onSummary = { retrySummaries.add(it) },
                )

                val failResult = retryCenter.downloadBatch(
                    files = listOf(OriginalDownloadFile(flakyId, "RetryMe.jpg", 2048L)),
                    source = OriginalDownloadSource.Share,
                )
                assertEquals(1, failResult.failed.size)
                assertEquals(1, retryCenter.batches.value.size)
                val failedBatch = retryCenter.batches.value.first()
                assertEquals(1, failedBatch.failedItems.size)
                assertEquals("失败（网络断开）", failedBatch.failedItems.first().status.displayLabel)

                val retryJob = retryCenter.retryFailed(failedBatch.id)
                assertNotNull(retryJob)
                retryJob!!.join()
                assertTrue("successful retry must collapse batch", retryCenter.batches.value.isEmpty())
                assertEquals(listOf("已下载 1 项原文件"), retrySummaries)
            } finally {
                scope.cancel()
                root.deleteRecursively()
            }
        }

    @Test
    fun timedLeaseManager_replacesSlotAndReleasesAfterTtl() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val active = mutableSetOf<String>()
            val released = CopyOnWriteArrayList<String>()
            val backend = object : OriginalCacheLeaseBackend {
                override suspend fun beginLease(assetIds: List<String>): String {
                    val token = UUID.randomUUID().toString()
                    synchronized(active) { active.add(token) }
                    return token
                }

                override suspend fun endLease(token: String) {
                    synchronized(active) { active.remove(token) }
                    released.add(token)
                }
            }

            val manager = TimedOriginalLeaseManager(scope, backend)
            val t1 = manager.acquire(listOf("A"))!!
            manager.retainFor(t1, durationMs = 5_000L, slotKey = "share")

            val t2 = manager.acquire(listOf("B"))!!
            manager.retainFor(t2, durationMs = 60L, slotKey = "share")
            delay(150L)

            assertTrue("replacing share slot must release t1", t1 in released)
            assertTrue("t2 must auto-release after TTL", t2 in released)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun formattingHelpers_renderPureChineseDurationsZeroMiddleDotsAndStrictDragPlan() {
        assertEquals("0 秒", formatChineseDuration(Double.NaN))
        assertEquals("45 秒", formatChineseDuration(45.9))
        assertEquals("1 分 5 秒", formatChineseDuration(65.0))
        assertEquals("2 分", formatChineseDuration(120.0))
        assertEquals("1 小时 3 分", formatChineseDuration(3780.0))
        assertEquals("2 小时", formatChineseDuration(7200.0))

        val batchBytes = OriginalDownloadBatch(
            id = "b1",
            source = OriginalDownloadSource.Share,
            showsSuccessSummary = false,
            startedAtMs = 1_000L,
            items = listOf(
                OriginalDownloadItem(
                    file = OriginalDownloadFile("A", "Very_Long_Architectural_Reference_Drawing_v4.psd", 10_000L),
                    status = OriginalDownloadItemStatus.Downloading,
                    startedAtMs = 1_000L,
                    bytes = 5_000L,
                    expectedBytes = 10_000L,
                    receivedByteProgress = true,
                ),
            ),
        )
        val summary = formatDownloadBatchSummary(batchBytes)
        assertFalse("Android visible summary must never contain middle dot", summary.contains('·'))
        assertTrue(summary.contains("0/1 项"))
        assertTrue(summary.contains("4.9 KB / 9.8 KB"))

        val rateEta = formatDownloadRateAndEta(batchBytes, nowMs = 3_000L)
        assertNotNull(rateEta)
        assertTrue(rateEta!!.contains("/s，约 2 秒"))

        val truncated = middleEllipsizeFileName("Very_Long_Architectural_Reference_Drawing_v4.psd", maxChars = 24)
        assertTrue(truncated.contains("…"))
        assertTrue(truncated.endsWith(".psd"))

        // Cross-window drag guard strictly rejects uncached items and thumbnail paths
        val root = Files.createTempDirectory("charkle-drag-guard-test").toFile()
        try {
            val idReady = "50000000-0000-4000-8000-000000000001"
            val idCloud = "50000000-0000-4000-8000-000000000002"
            val origFile = File(File(root, "Originals/$idReady").apply { mkdirs() }, "Ready.png")
                .apply { writeText("ok") }
            val thumbFile = File(File(root, "Thumbnails").apply { mkdirs() }, "$idCloud.jpg")
                .apply { writeText("thumb") }

            val plan = prepareCrossWindowDragPlan(
                deduplicatedAssets = listOf(
                    makeAsset(idReady, "Ready.png"),
                    makeAsset(idCloud, "CloudOnly.png"),
                ),
                cachedOriginalPaths = mapOf(
                    idReady to origFile.absolutePath,
                    idCloud to thumbFile.absolutePath,
                ),
            )
            assertEquals(1, plan.readyFiles.size)
            assertEquals(origFile.absolutePath, plan.readyFiles.first().file.absolutePath)
            assertEquals(listOf(idCloud), plan.missingCloudAssets.map { it.id })
        } finally {
            root.deleteRecursively()
        }
    }
}
