package com.charkle.android

import com.charkle.android.core.AssetDto
import com.charkle.android.core.ExternalOpenResult
import com.charkle.android.core.RenameFileWithTitlePreference
import com.charkle.android.core.SYNC_CONFLICT_NOTICE_TEXT
import com.charkle.android.core.SafDocNode
import com.charkle.android.core.SafMoveRenameCoordinator
import com.charkle.android.core.SafMoveRenameOps
import com.charkle.android.core.SyncReportDto
import com.charkle.android.core.resolveMimeTypeForAsset
import com.charkle.android.store.ManualTitleRenameDecision
import com.charkle.android.store.evaluateManualTitleRename
import com.charkle.android.ui.detail.ExternalOpenDispatcher
import com.charkle.android.ui.detail.ExternalOpenPlan
import com.charkle.android.ui.detail.openAssetOriginalExternally
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.nio.file.Files

class AndroidExternalOpenAndSafRenameTest {

    private val json = Json { ignoreUnknownKeys = true }

    @Test
    fun externalOpen_passesReadableNameAccurateMimeAndReadOnlyGrant_neverUsesThumbnail() = runBlocking {
        val tempDir = Files.createTempDirectory("charkle-open-test").toFile()
        try {
            val original = File(tempDir, "Hero Poster.psd").apply { writeText("psd-bytes") }
            val asset = AssetDto(
                id = "11111111-1111-4111-8111-111111111111",
                title = "Hero Poster",
                fileName = "Hero Poster.psd",
                mediaKind = "designFile",
                mimeType = "application/octet-stream",
            )

            var capturedPlan: ExternalOpenPlan? = null
            val okResult = openAssetOriginalExternally(
                asset = asset,
                resolveOriginal = { Result.success(original) },
                dispatcher = ExternalOpenDispatcher { plan ->
                    capturedPlan = plan
                    ExternalOpenResult.Opened
                },
            )
            assertEquals(ExternalOpenResult.Opened, okResult)
            assertEquals("Hero Poster.psd", capturedPlan?.displayName)
            assertEquals("image/vnd.adobe.photoshop", capturedPlan?.mimeType)
            assertEquals(true, capturedPlan?.readOnlyGrant)

            // No-handler returns cleanly so detail screen stays usable
            val noHandlerResult = openAssetOriginalExternally(
                asset = asset,
                resolveOriginal = { Result.success(original) },
                dispatcher = ExternalOpenDispatcher { ExternalOpenResult.NoHandler },
            )
            assertEquals(ExternalOpenResult.NoHandler, noHandlerResult)

            // Download failure / missing original returns OriginalUnavailable (no thumbnail fallback)
            val missingResult = openAssetOriginalExternally(
                asset = asset,
                resolveOriginal = { Result.failure(IllegalStateException("offline")) },
                dispatcher = ExternalOpenDispatcher { fail("must not open missing original"); ExternalOpenResult.Opened },
            )
            assertTrue(missingResult is ExternalOpenResult.OriginalUnavailable)

            // Web bookmarks cannot be opened as local files
            val bookmark = asset.copy(mediaKind = "webBookmark", mimeType = "text/uri-list")
            val bookmarkResult = openAssetOriginalExternally(
                asset = bookmark,
                resolveOriginal = { Result.success(original) },
                dispatcher = ExternalOpenDispatcher { fail("must not open bookmark file"); ExternalOpenResult.Opened },
            )
            assertTrue(bookmarkResult is ExternalOpenResult.OriginalUnavailable)
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun resolveMimeTypeForAsset_mapsCommonFormatsAndFallsBackToResolvedFileName() {
        val asset = AssetDto(
            id = "22222222-2222-4222-8222-222222222222",
            title = "Deck",
            fileName = "Deck",
            mediaKind = "document",
            mimeType = "application/octet-stream",
        )
        assertEquals("application/pdf", resolveMimeTypeForAsset(asset, "Deck.pdf"))
        assertEquals("image/png", resolveMimeTypeForAsset(asset.copy(fileName = "Photo.PNG")))
        assertEquals("video/mp4", resolveMimeTypeForAsset(asset.copy(fileName = "Clip.mp4")))
        assertEquals("model/gltf-binary", resolveMimeTypeForAsset(asset.copy(fileName = "Robot.glb")))
    }

    @Test
    fun manualTitleRename_evaluatesBookmarkUnchangedAskAndAlways() {
        val image = AssetDto(
            id = "33333333-3333-4333-8333-333333333333",
            title = "Final Key Art",
            fileName = "draft.PNG",
            mediaKind = "image",
            mimeType = "image/png",
        )

        // Ask -> prompts user with suggested name preserving extension case
        val askDecision = evaluateManualTitleRename(
            asset = image,
            suggestedFileName = "Final Key Art.PNG",
            preference = RenameFileWithTitlePreference.Ask,
        )
        assertTrue(askDecision is ManualTitleRenameDecision.PromptUser)
        assertEquals(
            "Final Key Art.PNG",
            (askDecision as ManualTitleRenameDecision.PromptUser).rename.fileName,
        )

        // Always -> renames immediately
        val alwaysDecision = evaluateManualTitleRename(
            asset = image,
            suggestedFileName = "Final Key Art.PNG",
            preference = RenameFileWithTitlePreference.Always,
        )
        assertTrue(alwaysDecision is ManualTitleRenameDecision.RenameImmediately)

        // Unchanged filename -> skip
        assertEquals(
            ManualTitleRenameDecision.Skip,
            evaluateManualTitleRename(image, "draft.PNG", RenameFileWithTitlePreference.Ask),
        )

        // Web bookmark -> skip even on Always
        assertEquals(
            ManualTitleRenameDecision.Skip,
            evaluateManualTitleRename(
                image.copy(mediaKind = "webBookmark"),
                "Final Key Art.webloc",
                RenameFileWithTitlePreference.Always,
            ),
        )
    }

    @Test
    fun safMoveRenameCoordinator_checksSupportsRenameAndPreservesProviderAdjustedName() {
        val source = SafDocNode(
            handle = "content://doc/old-id",
            name = "Old.png",
            mimeType = "image/png",
            size = 128L,
            modifiedAtMs = 1000L,
            isDirectory = false,
            supportsRename = true,
            supportsMove = true,
        )

        var renamedFromHandle: String? = null
        val ops = object : SafMoveRenameOps {
            override fun childNamed(parentHandle: String, name: String): SafDocNode? = null
            override fun renameDocument(handle: String, requestedName: String): SafDocNode {
                renamedFromHandle = handle
                // Simulate SAF provider returning a NEW document URI and an adjusted display name
                return source.copy(
                    handle = "content://doc/brand-new-id",
                    name = "New Name (1).png",
                )
            }
            override fun moveDocument(handle: String, fromParentHandle: String, targetParentHandle: String): SafDocNode =
                source.copy(handle = "content://doc/moved-id")
            override fun copyDocument(targetParentHandle: String, requestedName: String, source: SafDocNode): SafDocNode =
                source.copy(handle = "content://doc/copied-id", name = requestedName)
            override fun deleteDocument(handle: String): Boolean = true
        }

        val renamed = SafMoveRenameCoordinator.moveOrRename(
            source = source,
            fromParentHandle = "content://folder/a",
            targetParentHandle = "content://folder/a",
            requestedName = "New Name.png",
            ops = ops,
        )
        assertEquals("content://doc/old-id", renamedFromHandle)
        assertEquals("content://doc/brand-new-id", renamed.handle)
        assertEquals("New Name (1).png", renamed.name)

        // Without FLAG_SUPPORTS_RENAME, coordinator rejects cleanly before invoking provider rename
        val unsupported = source.copy(supportsRename = false)
        var renameAttempted = false
        val unsupportedOps = object : SafMoveRenameOps by ops {
            override fun renameDocument(handle: String, requestedName: String): SafDocNode {
                renameAttempted = true
                error("should not be called")
            }
        }
        try {
            SafMoveRenameCoordinator.moveOrRename(
                source = unsupported,
                fromParentHandle = "content://folder/a",
                targetParentHandle = "content://folder/a",
                requestedName = "Blocked.png",
                ops = unsupportedOps,
            )
            fail("expected unsupported rename to fail")
        } catch (expected: IllegalStateException) {
            assertTrue(expected.message.orEmpty().contains("不支持重命名"))
        }
        assertTrue(!renameAttempted)

        // Cross-folder move + failed rename rolls back move to original parent
        var rolledBackToFrom = false
        val rollbackOps = object : SafMoveRenameOps by ops {
            override fun moveDocument(handle: String, fromParentHandle: String, targetParentHandle: String): SafDocNode {
                if (targetParentHandle == "content://folder/a") {
                    rolledBackToFrom = true
                }
                return source.copy(handle = "content://doc/moved-id", supportsRename = false)
            }
        }
        try {
            SafMoveRenameCoordinator.moveOrRename(
                source = source,
                fromParentHandle = "content://folder/a",
                targetParentHandle = "content://folder/b",
                requestedName = "RenamedInB.png",
                ops = rollbackOps,
            )
            fail("expected cross-folder move+rename failure")
        } catch (_: IllegalStateException) {
            assertTrue(rolledBackToFrom)
        }
    }

    @Test
    fun syncReportDto_decodesContentConflictsAndNoticeMatchesSpec() {
        val raw = """
            {
              "downloadedOps": 2,
              "uploadedOps": 1,
              "discoveredRemoteAssets": 0,
              "updatedBoards": 0,
              "reconciledRenames": 1,
              "downloadedThumbnails": 0,
              "contentConflicts": [
                {
                  "existingID": "1F4C8D20-3A19-4E77-8B55-9012ABCDEF34",
                  "conflictID": "7B9A2E14-6C41-4F8B-9A12-3D5E7F9012AB",
                  "localModifiedAt": 817825200,
                  "remoteModifiedAt": 817825500
                },
                {
                  "existingID": "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA",
                  "conflictID": "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB",
                  "localModifiedAt": 817825200
                }
              ],
              "durationSeconds": 1.25
            }
        """.trimIndent()
        val decoded = json.decodeFromString<SyncReportDto>(raw)
        assertEquals(2, decoded.contentConflicts.size)
        assertEquals("1F4C8D20-3A19-4E77-8B55-9012ABCDEF34", decoded.contentConflicts[0].existingId)
        assertEquals("7B9A2E14-6C41-4F8B-9A12-3D5E7F9012AB", decoded.contentConflicts[0].conflictId)
        assertEquals(817825500.0, decoded.contentConflicts[0].remoteModifiedAt)
        assertEquals(null, decoded.contentConflicts[1].remoteModifiedAt)
        assertEquals("发现同步冲突，已把两个版本都保留在「历史版本」里", SYNC_CONFLICT_NOTICE_TEXT)
    }
}
