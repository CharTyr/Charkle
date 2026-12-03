package com.charkle.android

import com.charkle.android.core.AndroidLocalImportTransfer
import com.charkle.android.core.AndroidImportSourceProvider
import com.charkle.android.core.AssetDto
import com.charkle.android.core.ImportSourceCandidate
import com.charkle.android.core.LocalImportMode
import com.charkle.android.core.ProtectedRootsConfig
import com.charkle.android.core.RenameFileWithTitlePreference
import com.charkle.android.core.SourceEntrySnapshot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.InputStream
import java.security.MessageDigest

class AndroidLocalImportTransferTest {

    private class FakeImportProvider(
        private val wholeTreeTrashableUris: Set<String> = emptySet(),
    ) : AndroidImportSourceProvider {
        val snapshots = linkedMapOf<String, SourceEntrySnapshot>()
        val children = linkedMapOf<String, List<SourceEntrySnapshot>>()
        val payloads = linkedMapOf<String, ByteArray>()
        val mutateSnapshotAfterFirstRead = linkedMapOf<String, SourceEntrySnapshot>()
        val unreadableUris = hashSetOf<String>()
        private val readCounts = hashMapOf<String, Int>()

        fun addFile(
            uri: String,
            name: String,
            bytes: ByteArray,
            modifiedMs: Long = 1_700_000_000_000L,
            mediaStoreRowUri: String? = null,
            supportsDeleteOnly: Boolean = false,
            localPath: String? = null,
            authority: String? = "com.android.externalstorage.documents",
            documentId: String? = null,
            isSymlinkOrSpecial: Boolean = false,
            canRead: Boolean = true,
        ): SourceEntrySnapshot {
            val snap = SourceEntrySnapshot(
                uriString = uri,
                displayName = name,
                sizeBytes = bytes.size.toLong(),
                lastModifiedMs = modifiedMs,
                isDirectory = false,
                isSymlinkOrSpecial = isSymlinkOrSpecial,
                documentId = documentId,
                canRead = canRead,
                supportsDeleteOnly = supportsDeleteOnly,
                mediaStoreRowUri = mediaStoreRowUri,
                resolvedLocalPath = localPath,
                authority = authority,
            )
            snapshots[uri] = snap
            payloads[uri] = bytes
            return snap
        }

        fun addDir(
            uri: String,
            name: String,
            childList: List<SourceEntrySnapshot>,
            modifiedMs: Long = 1_700_000_000_000L,
            mediaStoreRowUri: String? = null,
            localPath: String? = null,
            authority: String? = "com.android.externalstorage.documents",
            documentId: String? = null,
        ): SourceEntrySnapshot {
            val snap = SourceEntrySnapshot(
                uriString = uri,
                displayName = name,
                sizeBytes = null,
                lastModifiedMs = modifiedMs,
                isDirectory = true,
                documentId = documentId,
                mediaStoreRowUri = mediaStoreRowUri,
                resolvedLocalPath = localPath,
                authority = authority,
            )
            snapshots[uri] = snap
            children[uri] = childList
            return snap
        }

        override fun snapshot(uriString: String, isTree: Boolean): SourceEntrySnapshot? {
            val reads = readCounts[uriString] ?: 0
            if (reads > 0) {
                mutateSnapshotAfterFirstRead[uriString]?.let { return it }
            }
            return snapshots[uriString]
        }

        override fun listChildren(directoryUriString: String): List<SourceEntrySnapshot>? =
            children[directoryUriString]

        override fun openInputStream(uriString: String): InputStream? {
            if (uriString in unreadableUris) return null
            val bytes = payloads[uriString] ?: return null
            readCounts[uriString] = (readCounts[uriString] ?: 0) + 1
            return ByteArrayInputStream(bytes)
        }

        override fun supportsRecoverableWholeTreeTrash(directory: SourceEntrySnapshot): Boolean =
            directory.uriString in wholeTreeTrashableUris
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun assetWithHash(id: String, name: String, bytes: ByteArray): AssetDto =
        AssetDto(
            id = id,
            title = name.substringBeforeLast('.'),
            fileName = name,
            mediaKind = "image",
            mimeType = "image/png",
            fileSizeBytes = bytes.size.toLong(),
            contentHash = sha256Hex(bytes),
        )

    @Test
    fun filtersMovableSources_excludesProtectedRootsAncestorsOwnAuthoritySymlinksAndBundles() {
        val provider = FakeImportProvider()
        val normalBytes = "normal".toByteArray()
        provider.addFile(
            uri = "content://media/external/images/media/10",
            name = "ok.png",
            bytes = normalBytes,
            mediaStoreRowUri = "content://media/external/images/media/10",
            localPath = "/storage/emulated/0/Pictures/ok.png",
            authority = "media",
        )
        provider.addFile(
            uri = "content://inside-library",
            name = "inside.png",
            bytes = normalBytes,
            localPath = "/data/user/0/com.charkle.android/files/Charkle/Originals/ABC/inside.png",
        )
        provider.addDir(
            uri = "content://ancestor-of-protected",
            name = "app-root",
            childList = emptyList(),
            localPath = "/data/user/0/com.charkle.android",
        )
        provider.addFile(
            uri = "content://com.charkle.android.fileprovider/charkle_library/a.png",
            name = "self-fp.png",
            bytes = normalBytes,
            authority = "com.charkle.android.fileprovider",
        )
        provider.addFile(
            uri = "content://saf-sync-child",
            name = "synced.png",
            bytes = normalBytes,
            authority = "com.android.externalstorage.documents",
            documentId = "primary:SyncRoot/Sub/synced.png",
        )
        provider.addFile(
            uri = "content://virtual-doc",
            name = "virtual.gdoc",
            bytes = normalBytes,
            isSymlinkOrSpecial = true,
        )
        provider.addFile(
            uri = "content://scene-board",
            name = "Mood.charkleboard",
            bytes = normalBytes,
        )

        val protectedRoots = ProtectedRootsConfig(
            protectedPathPrefixes = setOf("/data/user/0/com.charkle.android/files/Charkle"),
            protectedAuthorities = setOf("com.charkle.android.fileprovider"),
            protectedTreeDocPrefixes = setOf("com.android.externalstorage.documents" to "primary:SyncRoot"),
        )

        val filtered = AndroidLocalImportTransfer.filterMovableSources(
            requested = listOf(
                ImportSourceCandidate("content://media/external/images/media/10"),
                ImportSourceCandidate("content://media/external/images/media/10"), // duplicate
                ImportSourceCandidate("content://inside-library"),
                ImportSourceCandidate("content://ancestor-of-protected", isTree = true),
                ImportSourceCandidate("content://com.charkle.android.fileprovider/charkle_library/a.png"),
                ImportSourceCandidate("content://saf-sync-child"),
                ImportSourceCandidate("content://virtual-doc"),
                ImportSourceCandidate("content://scene-board"),
            ),
            provider = provider,
            protectedRoots = protectedRoots,
        )

        assertEquals(6, filtered.promptItemCount)
        assertEquals(1, filtered.movableCandidates.size)
        assertEquals("content://media/external/images/media/10", filtered.movableCandidates.single().uriString)
        assertEquals(5, filtered.rejectedMoveCount)
    }

    @Test
    fun movesOnlyMatchingFiles_verifiesOriginalUriBytesSnapshotStabilityAndRejectsDeleteOnly() {
        val provider = FakeImportProvider()
        val okBytes = "verified-original-bytes".toByteArray()
        val changedBytes = "mutated-bytes".toByteArray()
        val driftBytes = "drifting-bytes".toByteArray()
        val deleteOnlyBytes = "saf-delete-only-bytes".toByteArray()
        val revokedBytes = "revoked-bytes".toByteArray()

        provider.addFile(
            uri = "content://media/external/images/media/101",
            name = "ok.png",
            bytes = okBytes,
            mediaStoreRowUri = "content://media/external/images/media/101",
            authority = "media",
        )
        provider.addFile(
            uri = "content://media/external/images/media/102",
            name = "changed.png",
            bytes = "different-from-ingested".toByteArray(),
            mediaStoreRowUri = "content://media/external/images/media/102",
            authority = "media",
        )
        val driftSnap = provider.addFile(
            uri = "content://media/external/images/media/103",
            name = "drift.png",
            bytes = driftBytes,
            modifiedMs = 1000L,
            mediaStoreRowUri = "content://media/external/images/media/103",
            authority = "media",
        )
        provider.mutateSnapshotAfterFirstRead["content://media/external/images/media/103"] =
            driftSnap.copy(lastModifiedMs = 2000L)

        // SAF document with FLAG_SUPPORTS_DELETE ONLY (no recoverable MediaStore row): MUST NOT delete permanently!
        provider.addFile(
            uri = "content://saf.provider/document/delete-only",
            name = "saf-only.png",
            bytes = deleteOnlyBytes,
            supportsDeleteOnly = true,
            mediaStoreRowUri = null,
        )

        // Revoked URI permission after staging
        provider.addFile(
            uri = "content://media/external/images/media/104",
            name = "revoked.png",
            bytes = revokedBytes,
            mediaStoreRowUri = "content://media/external/images/media/104",
        )
        provider.unreadableUris.add("content://media/external/images/media/104")

        val created = listOf(
            assetWithHash("A1", "ok.png", okBytes),
            assetWithHash("A2", "changed.png", changedBytes),
            assetWithHash("A3", "drift.png", driftBytes),
            assetWithHash("A4", "saf-only.png", deleteOnlyBytes),
            assetWithHash("A5", "revoked.png", revokedBytes),
        )

        val candidates = listOf(
            ImportSourceCandidate("content://media/external/images/media/101"),
            ImportSourceCandidate("content://media/external/images/media/102"),
            ImportSourceCandidate("content://media/external/images/media/103"),
            ImportSourceCandidate("content://saf.provider/document/delete-only"),
            ImportSourceCandidate("content://media/external/images/media/104"),
        )

        // Empty ingest result must not trash anything
        val emptyPlan = AndroidLocalImportTransfer.planPostIngestMove(
            requested = candidates,
            createdAssets = emptyList(),
            provider = provider,
            protectedRoots = ProtectedRootsConfig(),
            supportsMediaStoreTrash = true,
        )
        assertTrue(emptyPlan.trashableMediaStoreUris.isEmpty())
        assertEquals(0, emptyPlan.unverifiedCount)
        assertEquals(0, emptyPlan.preFailedCount)

        val plan = AndroidLocalImportTransfer.planPostIngestMove(
            requested = candidates,
            createdAssets = created,
            provider = provider,
            protectedRoots = ProtectedRootsConfig(),
            supportsMediaStoreTrash = true,
        )
        assertEquals(listOf("content://media/external/images/media/101"), plan.trashableMediaStoreUris)
        assertEquals(3, plan.unverifiedCount) // changed + drift + revoked
        assertEquals(1, plan.preFailedCount) // saf delete-only retained

        val confirmed = AndroidLocalImportTransfer.finalizeMoveResult(plan, trashConfirmedBySystem = true)
        assertEquals(1, confirmed.movedCount)
        assertEquals(3, confirmed.unverifiedCount)
        assertEquals(1, confirmed.failedCount)
        assertTrue(confirmed.hasWarnings)
        assertEquals(
            "已把 1 项原文件移到回收站；3 项与导入内容不一致，已保留原文件；1 项无法移到回收站，已保留原文件",
            confirmed.formatMessage(),
        )

        val cancelled = AndroidLocalImportTransfer.finalizeMoveResult(plan, trashConfirmedBySystem = false)
        assertEquals(0, cancelled.movedCount)
        assertEquals(3, cancelled.unverifiedCount)
        assertEquals(2, cancelled.failedCount)
        assertEquals(
            "已把 0 项原文件移到回收站；3 项与导入内容不一致，已保留原文件；2 项无法移到回收站，已保留原文件",
            cancelled.formatMessage(),
        )
    }

    @Test
    fun movesVerifiedFolderOnceIgnoringSystemFiles() {
        val treeUri = "content://recoverable.provider/tree/album"
        val provider = FakeImportProvider(wholeTreeTrashableUris = setOf(treeUri))
        val imgBytes = "album-image".toByteArray()
        val imgSnap = provider.addFile(
            uri = "$treeUri/hero.png",
            name = "hero.png",
            bytes = imgBytes,
            mediaStoreRowUri = "content://media/external/images/media/201",
        )
        val junk1 = provider.addFile("$treeUri/.DS_Store", ".DS_Store", byteArrayOf(1))
        val junk2 = provider.addFile("$treeUri/._hero.png", "._hero.png", byteArrayOf(2))
        val junk3 = provider.addFile("$treeUri/Icon\r", "Icon\r", byteArrayOf(3))
        val junk4 = provider.addFile("$treeUri/.localized", ".localized", byteArrayOf(4))
        provider.addDir(treeUri, "Album", listOf(imgSnap, junk1, junk2, junk3, junk4))

        val plan = AndroidLocalImportTransfer.planPostIngestMove(
            requested = listOf(ImportSourceCandidate(treeUri, isTree = true)),
            createdAssets = listOf(assetWithHash("B1", "hero.png", imgBytes)),
            provider = provider,
            protectedRoots = ProtectedRootsConfig(),
            supportsMediaStoreTrash = true,
        )
        assertEquals(listOf(treeUri), plan.trashableMediaStoreUris)
        assertEquals(0, plan.unverifiedCount)
        assertEquals(0, plan.preFailedCount)

        val summary = AndroidLocalImportTransfer.finalizeMoveResult(plan, trashConfirmedBySystem = true)
        assertFalse(summary.hasWarnings)
        assertEquals("已把 1 项原文件移到回收站", summary.formatMessage())
    }

    @Test
    fun movesOnlyVerifiedFilesInPartialFolder_respectsSkippedDirsMaxDepthAndEmptyDir() {
        val provider = FakeImportProvider(wholeTreeTrashableUris = setOf("content://tree/partial"))
        val ok1 = "ok-1".toByteArray()
        val ok2 = "ok-2".toByteArray()
        val childMedia = provider.addFile(
            uri = "content://tree/partial/ok1.png",
            name = "ok1.png",
            bytes = ok1,
            mediaStoreRowUri = "content://media/external/images/media/301",
        )
        val childSafOnly = provider.addFile(
            uri = "content://tree/partial/ok2.png",
            name = "ok2.png",
            bytes = ok2,
            supportsDeleteOnly = true,
            mediaStoreRowUri = null,
        )
        val childMismatch = provider.addFile(
            uri = "content://tree/partial/other.png",
            name = "other.png",
            bytes = "not-imported".toByteArray(),
            mediaStoreRowUri = "content://media/external/images/media/302",
        )
        val skippedGit = provider.addDir("content://tree/partial/.git", ".git", emptyList())
        provider.addDir(
            uri = "content://tree/partial",
            name = "Partial",
            childList = listOf(childMedia, childSafOnly, childMismatch, skippedGit),
        )

        // Empty/junk-only folder
        val junkOnly = provider.addFile("content://tree/empty/.DS_Store", ".DS_Store", byteArrayOf(9))
        provider.addDir("content://tree/empty", "Empty", listOf(junkOnly))

        // Deep folder hitting depth >= 16
        var deepUri = "content://tree/deep/level16"
        provider.addDir(deepUri, "level16", emptyList())
        for (d in 15 downTo 0) {
            val parentUri = if (d == 0) "content://tree/deep" else "content://tree/deep/level$d"
            val childSnap = provider.snapshots[deepUri]!!
            provider.addDir(parentUri, "level$d", listOf(childSnap))
            deepUri = parentUri
        }

        val plan = AndroidLocalImportTransfer.planPostIngestMove(
            requested = listOf(
                ImportSourceCandidate("content://tree/partial", isTree = true),
                ImportSourceCandidate("content://tree/empty", isTree = true),
                ImportSourceCandidate("content://tree/deep", isTree = true),
            ),
            createdAssets = listOf(
                assetWithHash("C1", "ok1.png", ok1),
                assetWithHash("C2", "ok2.png", ok2),
            ),
            provider = provider,
            protectedRoots = ProtectedRootsConfig(),
            supportsMediaStoreTrash = true,
        )

        assertEquals(listOf("content://media/external/images/media/301"), plan.trashableMediaStoreUris)
        assertEquals(3, plan.unverifiedCount) // childMismatch + empty dir + depth>=16
        assertEquals(1, plan.preFailedCount) // childSafOnly
    }

    @Test
    fun preferencesDefaultToAskAndHandleUnknownValuesSafely() {
        assertEquals(LocalImportMode.Ask, LocalImportMode.fromWire(null))
        assertEquals(LocalImportMode.Ask, LocalImportMode.fromWire(""))
        assertEquals(LocalImportMode.Ask, LocalImportMode.fromWire("permanentDelete"))
        assertEquals(LocalImportMode.Copy, LocalImportMode.fromWire("copy"))
        assertEquals(LocalImportMode.Move, LocalImportMode.fromWire("move"))

        assertEquals(RenameFileWithTitlePreference.Ask, RenameFileWithTitlePreference.fromWire(null))
        assertEquals(RenameFileWithTitlePreference.Ask, RenameFileWithTitlePreference.fromWire("unknown"))
        assertEquals(RenameFileWithTitlePreference.Always, RenameFileWithTitlePreference.fromWire("always"))
    }
}
