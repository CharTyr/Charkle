package com.charkle.android

import com.charkle.android.core.LibraryEngineSession
import com.charkle.android.core.LibraryNotOpenException
import com.charkle.android.core.LibraryOpenState
import com.charkle.android.core.MoodboardDocumentDto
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
        val session = MoodboardSaveCoordinator("board", this, {
            writes++
            if (recovered) Result.success(it) else Result.failure(IllegalStateException("busy"))
        }, { _, success -> messages.add(success) }, { ms -> waits.send(ms); resume.receive() })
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

    @Test fun leaveWaitsForNewerEditsAndNeverClearsFailedDraft() = runBlocking {
        val gate = CompletableDeferred<Unit>()
        val writes = mutableListOf<String>()
        var exits = 0
        val session = MoodboardSaveCoordinator("board", this, {
            writes.add(it.title)
            gate.await()
            if (it == draft) Result.success(it) else Result.failure(IllegalStateException("readonly"))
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
        val session = MoodboardSaveCoordinator("board", this, {
            if (++saves == 1) Result.failure(IllegalStateException("busy")) else Result.success(it)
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
