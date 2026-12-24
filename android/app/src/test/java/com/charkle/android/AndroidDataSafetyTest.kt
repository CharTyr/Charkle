package com.charkle.android

import com.charkle.android.core.BoardNodeDto
import com.charkle.android.core.BoardNodeKindDto
import com.charkle.android.core.LibraryEngineSession
import com.charkle.android.core.LibraryNotOpenException
import com.charkle.android.core.LibraryOpenState
import com.charkle.android.core.MoodboardDocumentDto
import com.charkle.android.core.NoteNodeDto
import com.charkle.android.core.PermanentDeleteOutcome
import com.charkle.android.store.AppToastTone
import com.charkle.android.store.formatPermanentDeleteToast
import com.charkle.android.system.shouldRetrySyncError
import com.charkle.android.ui.moodboard.MoodboardSaveCoordinator
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.*
import org.junit.Test

class AndroidDataSafetyTest {
    private val draft = MoodboardDocumentDto("board", "记录")

    @Test fun openingFailureRequiresExplicitRetryAndConcurrentCallersShareTheResult() = runBlocking {
        var opens = 0
        val session = LibraryEngineSession("library") {
            if (++opens == 1) error("readonly token=hidden")
            "ready"
        }
        assertTrue(session.ensureOpen().isFailure)
        assertTrue(session.ensureOpen().isFailure)
        val state = session.openState.value as LibraryOpenState.Failed
        assertFalse(state.technicalDetail.contains("hidden"))
        assertTrue(state.reason.contains("权限"))
        assertThrows(LibraryNotOpenException::class.java) { session.requireOpenOrThrow() }
        assertFalse(shouldRetrySyncError(LibraryNotOpenException(), 0))
        val retries = List(10) { async { session.ensureOpen(true) } }
        retries.forEach { assertEquals("ready", it.await().getOrThrow()) }
        assertEquals(2, opens)
        assertEquals("ready", session.requireOpenOrThrow())
    }

    @Test fun retryCapsAtThirtySecondsAndPausesUntilForeground() = runBlocking {
        var writes = 0
        var recovered = false
        val waits = Channel<Long>(Channel.UNLIMITED)
        val resume = Channel<Unit>()
        val messages = mutableListOf<Boolean>()
        val session = MoodboardSaveCoordinator("board", this, { doc, _ ->
            writes++
            if (recovered) Result.success(doc) else Result.failure(IllegalStateException("busy"))
        }, { _, success -> messages.add(success) }, { ms -> waits.send(ms); resume.receive() })
        session.setBaseline(draft)
        session.markEdited(draft)
        for (ms in listOf(280L, 3000L, 6000L, 12000L, 30000L)) {
            assertEquals(ms, waits.receive())
            resume.send(Unit)
        }
        assertEquals(30000L, waits.receive())
        assertEquals(listOf(false), messages)
        session.onAppBackgrounded()
        yield()
        assertEquals(6, writes)
        assertSame(draft, session.latestDraft)
        recovered = true
        session.onAppForegrounded()
        yield()
        assertEquals(7, writes)
        assertNull(session.latestDraft)
        assertNull(session.uiState.value.error)
        assertEquals(listOf(false, true), messages)
    }

    @Test fun retryPreservesBaselineAndAdvancesToMergedDocument() = runBlocking {
        val base = MoodboardDocumentDto("board", title = "原标题", subtitle = "原副标题")
        val localEdit = base.copy(subtitle = "本地新副标题")
        val calls = mutableListOf<Pair<MoodboardDocumentDto, MoodboardDocumentDto?>>()
        var allowSave = false
        val session = MoodboardSaveCoordinator("board", this, { doc, editBase ->
            calls.add(doc to editBase)
            if (!allowSave) {
                Result.failure(IllegalStateException("busy"))
            } else {
                // Simulate 3-way merge where another device concurrently updated `title`
                val mergedTitle = if (doc.title != editBase?.title) doc.title else "另一端已同步标题"
                val mergedSubtitle = if (doc.subtitle != editBase?.subtitle) doc.subtitle else "原副标题"
                Result.success(doc.copy(title = mergedTitle, subtitle = mergedSubtitle))
            }
        }, { _, _ -> }, { awaitCancellation() })

        session.setBaseline(base)
        session.markEdited(localEdit, immediate = true)
        yield()
        assertEquals(1, calls.size)
        assertSame(base, calls[0].second)
        assertSame(base, session.baseDocument)
        assertSame(localEdit, session.latestDraft)

        allowSave = true
        session.retry()
        yield()
        assertEquals(2, calls.size)
        assertSame(base, calls[1].second)
        assertNull(session.latestDraft)
        assertEquals("另一端已同步标题", session.baseDocument?.title)
        assertEquals("本地新副标题", session.baseDocument?.subtitle)
        assertEquals(session.baseDocument, session.uiState.value.committedDocument)
    }

    @Test fun inFlightNewerEditUsesSubmittedSnapshotAsNextBaseline() = runBlocking {
        val base = MoodboardDocumentDto("board", title = "原标题", subtitle = "S0")
        val edit1 = base.copy(subtitle = "S1")
        val edit2 = edit1.copy(subtitle = "S2")
        val gate = CompletableDeferred<Unit>()
        val calls = mutableListOf<Pair<MoodboardDocumentDto, MoodboardDocumentDto?>>()
        var failSecond = false
        val session = MoodboardSaveCoordinator("board", this, { doc, editBase ->
            calls.add(doc to editBase)
            if (calls.size == 1) gate.await()
            if (calls.size == 2 && failSecond) {
                Result.failure(IllegalStateException("busy"))
            } else {
                val title = if (doc.title != editBase?.title) doc.title else "远端标题"
                Result.success(doc.copy(title = title))
            }
        }, { _, _ -> }, { awaitCancellation() })

        session.setBaseline(base)
        session.markEdited(edit1, immediate = true)
        yield()
        session.markEdited(edit2)
        gate.complete(Unit)
        repeat(5) { yield() }

        assertEquals(2, calls.size)
        assertSame(base, calls[0].second)
        assertSame(edit1, calls[1].second)
        assertEquals("远端标题", session.baseDocument?.title)
        assertEquals("S2", session.baseDocument?.subtitle)
        assertEquals(session.baseDocument, session.uiState.value.committedDocument)

        // When Save 1 succeeds in-flight while Save 2 arrives and fails, discarding Save 2 must
        // restore Save 1's merged document (with remote title), not the earlier pre-Save-1 base.
        val gate2 = CompletableDeferred<Unit>()
        failSecond = true
        calls.clear()
        val session2 = MoodboardSaveCoordinator("board", this, { doc, editBase ->
            calls.add(doc to editBase)
            if (calls.size == 1) gate2.await()
            if (calls.size >= 2 && failSecond) {
                Result.failure(IllegalStateException("busy"))
            } else {
                val title = if (doc.title != editBase?.title) doc.title else "远端合入标题"
                Result.success(doc.copy(title = title))
            }
        }, { _, _ -> }, { awaitCancellation() })
        session2.setBaseline(base)
        session2.markEdited(edit1, immediate = true)
        yield()
        session2.markEdited(edit2)
        gate2.complete(Unit)
        repeat(5) { yield() }
        var exited = false
        session2.requestLeave { exited = true }
        yield()
        session2.discardAndLeave()
        assertTrue(exited)
        assertEquals("远端合入标题", session2.uiState.value.committedDocument?.title)
        assertEquals("S1", session2.uiState.value.committedDocument?.subtitle)
    }

    @Test fun editOnStaleCanvasBeforeCommittedMergeArrivesPreservesRemoteNodes() = runBlocking {
        val base = MoodboardDocumentDto("board", title = "原标题", subtitle = "S0")
        val edit1 = base.copy(subtitle = "S1")
        val edit2FromStaleCanvas = edit1.copy(subtitle = "S2")
        val remoteNodeX = BoardNodeDto(
            id = "REMOTE-NODE-X",
            kind = BoardNodeKindDto(note = NoteNodeDto(title = "远端便签", text = "X"))
        )

        var stored = base.copy(nodes = listOf(remoteNodeX))
        val calls = mutableListOf<Pair<MoodboardDocumentDto, MoodboardDocumentDto?>>()
        var failNext = false
        val session = MoodboardSaveCoordinator("board", this, { doc, editBase ->
            calls.add(doc to editBase)
            if (failNext) {
                Result.failure(IllegalStateException("busy"))
            } else {
                // Realistic 3-way merge of nodes + subtitle against `stored`:
                // only nodes present in `editBase` and missing in `doc` are deleted!
                val baseIds = editBase?.nodes?.map { it.id }?.toSet().orEmpty()
                val docIds = doc.nodes.map { it.id }.toSet()
                val deletedIds = baseIds - docIds
                val mergedNodes = stored.nodes.filterNot { it.id in deletedIds } +
                    doc.nodes.filter { node -> stored.nodes.none { it.id == node.id } }
                val mergedSubtitle = if (doc.subtitle != editBase?.subtitle) doc.subtitle else stored.subtitle
                stored = stored.copy(subtitle = mergedSubtitle, nodes = mergedNodes)
                Result.success(stored)
            }
        }, { _, _ -> }, { awaitCancellation() })

        // 1. Save 1 merges remote node X into `committedDocument`, setting `latestDraft = null`.
        session.setBaseline(base)
        session.markEdited(edit1, immediate = true, base = base)
        repeat(3) { yield() }
        assertNull(session.latestDraft)
        assertEquals(listOf("REMOTE-NODE-X"), session.uiState.value.committedDocument?.nodes?.map { it.id })
        val revAfterFirstSave = session.uiState.value.committedRevision

        // 2. Race window: BEFORE Compose's LaunchedEffect delivers `committedDocument` to the
        // canvas, the user edits stale `edit1` (which does NOT have node X) into `edit2`.
        session.markEdited(edit2FromStaleCanvas, immediate = true, base = edit1)
        repeat(3) { yield() }

        assertEquals(2, calls.size)
        assertSame(edit1, calls[1].second)
        assertNull(session.latestDraft)
        assertEquals("S2", session.baseDocument?.subtitle)
        assertEquals(listOf("REMOTE-NODE-X"), session.baseDocument?.nodes?.map { it.id })
        assertTrue(session.uiState.value.committedRevision > revAfterFirstSave)

        // 3. If a subsequent stale-canvas edit fails and the user discards it, `committedDocument`
        // must restore the last persisted merged document (with X), never the stale UI base.
        failNext = true
        val edit3Stale = edit2FromStaleCanvas.copy(subtitle = "S3-failed")
        session.markEdited(edit3Stale, immediate = true, base = edit2FromStaleCanvas)
        repeat(3) { yield() }
        var left = false
        session.requestLeave { left = true }
        yield()
        session.discardAndLeave()
        assertTrue(left)
        assertEquals(listOf("REMOTE-NODE-X"), session.uiState.value.committedDocument?.nodes?.map { it.id })
        assertEquals("S2", session.uiState.value.committedDocument?.subtitle)
    }

    @Test fun leaveWaitsForNewerEditsAndNeverClearsFailedDraft() = runBlocking {
        val gate = CompletableDeferred<Unit>()
        val writes = mutableListOf<String>()
        var exits = 0
        val session = MoodboardSaveCoordinator("board", this, { doc, _ ->
            writes.add(doc.title)
            gate.await()
            if (doc == draft) Result.success(doc) else Result.failure(IllegalStateException("readonly"))
        }, { _, _ -> }, { awaitCancellation() })
        session.markEdited(draft, true)
        yield()
        val latest = draft.copy(title = "新内容")
        session.markEdited(latest)
        session.requestLeave { exits++ }
        gate.complete(Unit)
        repeat(5) { yield() }
        assertEquals("新内容", writes.last())
        assertEquals(0, exits)
        assertTrue(session.uiState.value.confirmLeave)
        session.stay()
        assertSame(latest, session.latestDraft)
        assertFalse(session.flushNow())
        assertSame(latest, session.latestDraft)
        session.requestLeave { exits++ }
        yield()
        session.retry()
        yield()
        assertEquals(0, exits)
        session.discardAndLeave()
        assertEquals(1, exits)
        assertNull(session.latestDraft)
    }

    @Test fun cleanBoardExitsWithoutAnyWriteAndRetryResumesOnePendingAction() = runBlocking {
        var saves = 0
        var exits = 0
        val session = MoodboardSaveCoordinator("board", this, { doc, _ ->
            if (++saves == 1) Result.failure(IllegalStateException("busy")) else Result.success(doc)
        }, { _, _ -> }, { awaitCancellation() })
        session.requestLeave { exits++ }
        assertEquals(0, saves)
        session.markEdited(draft)
        session.requestLeave { exits++ }
        yield()
        assertEquals(1, exits)
        session.retry()
        yield()
        assertEquals(2, exits)
        assertNull(session.latestDraft)
    }

    @Test fun permanentDeleteFeedbackUsesActualOutcomes() {
        fun feedback(deleted: Int, skipped: Int, missing: Int) =
            formatPermanentDeleteToast(PermanentDeleteOutcome(deleted, skipped, missing))
        assertEquals("已彻底删除 4 项素材", feedback(4, 0, 0).message)
        assertEquals("已彻底删除 1 项素材，3 项已不在回收站，未删除", feedback(1, 1, 2).message)
        assertEquals("所选素材已不在回收站，未删除", feedback(0, 1, 2).message)
        assertEquals(AppToastTone.Warning, feedback(0, 1, 2).tone)
    }
}
