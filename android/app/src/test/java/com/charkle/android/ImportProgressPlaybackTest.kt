package com.charkle.android

import com.charkle.android.store.IngestProgressState
import com.charkle.android.store.computeStagingProgress
import com.charkle.android.ui.capture.IMPORT_COMPLETION_MAX_MS
import com.charkle.android.ui.capture.IMPORT_COMPLETION_MIN_MS
import com.charkle.android.ui.capture.IMPORT_MAX_RUNNING_SPEED_PER_SEC
import com.charkle.android.ui.capture.IMPORT_MIN_TOTAL_PLAYBACK_MS
import com.charkle.android.ui.capture.IMPORT_RUNNING_BACKEND_CAP
import com.charkle.android.ui.capture.IMPORT_RUNNING_SOFT_CAP
import com.charkle.android.ui.capture.ImportPlaybackPhase
import com.charkle.android.ui.capture.ImportProgressPlaybackState
import com.charkle.android.ui.capture.computeCompletionSweepDurationMs
import com.charkle.android.ui.capture.computeImportCreepProgress
import com.charkle.android.ui.capture.computeImportWaveAmplitude
import com.charkle.android.ui.capture.evaluateCompletionSweepProgress
import com.charkle.android.ui.capture.resolveCompletionSweepLabel
import com.charkle.android.ui.capture.stepRunningImportProgress
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ImportProgressPlaybackTest {

    @Test
    fun creepProgressStartsAtZeroIncreasesMonotonicallyAndNeverReachesOne() {
        assertEquals(0f, computeImportCreepProgress(-1f), 1e-6f)
        assertEquals(0f, computeImportCreepProgress(0f), 1e-6f)

        val samples = listOf(0.1f, 0.3f, 0.6f, 1.2f, 2.5f, 5.0f, 12.0f, 60.0f)
        var prev = 0f
        for (t in samples) {
            val value = computeImportCreepProgress(t)
            assertTrue("Expected creep($t)=$value > $prev", value > prev)
            assertTrue("Expected creep($t)=$value <= $IMPORT_RUNNING_SOFT_CAP", value <= IMPORT_RUNNING_SOFT_CAP)
            assertTrue("Expected creep($t)=$value < 1f", value < 1f)
            prev = value
        }
    }

    @Test
    fun runningStepCapsInstantTeleportAndNeverMovesBackward() {
        val dt = 1f / 60f
        val afterOneFrame = stepRunningImportProgress(
            current = 0f,
            backendProgress = 0.98f,
            elapsedSec = dt,
            dtSec = dt
        )
        assertTrue("Expected positive movement from 0", afterOneFrame > 0f)
        assertTrue(
            "Single frame should not teleport; expected <= ${IMPORT_MAX_RUNNING_SPEED_PER_SEC * dt + 1e-4f}, got $afterOneFrame",
            afterOneFrame <= IMPORT_MAX_RUNNING_SPEED_PER_SEC * dt + 1e-4f
        )

        val held = stepRunningImportProgress(
            current = 0.65f,
            backendProgress = 0.20f,
            elapsedSec = 0.2f,
            dtSec = dt
        )
        assertEquals("Progress must remain monotonic", 0.65f, held, 1e-6f)

        // Simulate 3 seconds at 60fps with opaque network backend stuck at 0.08f
        var progress = 0f
        var elapsed = 0f
        repeat(180) {
            elapsed += dt
            val next = stepRunningImportProgress(
                current = progress,
                backendProgress = 0.08f,
                elapsedSec = elapsed,
                dtSec = dt
            )
            assertTrue("Expected monotonic advancement at t=$elapsed", next >= progress)
            progress = next
        }
        assertTrue("Expected meaningful advancement over 3s, got $progress", progress in 0.70f..IMPORT_RUNNING_BACKEND_CAP)
    }

    @Test
    fun fastImportHonorsMinimumPlaybackDurationAndSlowImportUsesCrispTail() {
        val fastDuration = computeCompletionSweepDurationMs(
            currentProgress = 0.04f,
            elapsedMs = 40L,
            reduceMotion = false
        )
        assertTrue(
            "Fast import sweep ($fastDuration ms) should honor minimum total playback",
            fastDuration >= IMPORT_MIN_TOTAL_PLAYBACK_MS - 40L
        )
        assertTrue("Sweep should stay bounded <= $IMPORT_COMPLETION_MAX_MS ms", fastDuration <= IMPORT_COMPLETION_MAX_MS)

        val slowDuration = computeCompletionSweepDurationMs(
            currentProgress = 0.88f,
            elapsedMs = 3200L,
            reduceMotion = false
        )
        assertTrue(
            "Slow import tail ($slowDuration ms) should be crisp",
            slowDuration in IMPORT_COMPLETION_MIN_MS..420L
        )

        assertEquals(
            0L,
            computeCompletionSweepDurationMs(currentProgress = 0.10f, elapsedMs = 20L, reduceMotion = true)
        )
    }

    @Test
    fun completionSweepCurveIsContinuousAndReachesOneSmoothly() {
        val start = 0.18f
        assertEquals(start, evaluateCompletionSweepProgress(start, 0f), 1e-6f)
        assertEquals(1f, evaluateCompletionSweepProgress(start, 1f), 1e-6f)

        var prev = start
        for (i in 1..20) {
            val u = i / 20f
            val v = evaluateCompletionSweepProgress(start, u)
            assertTrue("Expected strictly increasing sweep at u=$u", v > prev)
            prev = v
        }
        // Decelerating ease-out moves faster in first quarter than last quarter (no stall at handoff)
        val firstQuarterGain = evaluateCompletionSweepProgress(start, 0.25f) - start
        val lastQuarterGain = 1f - evaluateCompletionSweepProgress(start, 0.75f)
        assertTrue(
            "Expected immediate handoff momentum ($firstQuarterGain > $lastQuarterGain)",
            firstQuarterGain > lastQuarterGain
        )
    }

    @Test
    fun waveAmplitudeUnfurlsEarlyAndFlattensCleanlyAtCompletion() {
        assertEquals(0f, computeImportWaveAmplitude(0f), 1e-6f)
        assertEquals(0f, computeImportWaveAmplitude(0.03f), 1e-6f)
        assertEquals(1f, computeImportWaveAmplitude(0.05f), 1e-6f)
        assertEquals(1f, computeImportWaveAmplitude(0.50f), 1e-6f)
        assertEquals(1f, computeImportWaveAmplitude(0.95f), 1e-6f)
        assertEquals(0f, computeImportWaveAmplitude(0.97f), 1e-6f)
        assertEquals(0f, computeImportWaveAmplitude(1f), 1e-6f)
    }

    @Test
    fun stagingProgressTracksKnownAndUnknownFileSizesAcrossItems() {
        val start = computeStagingProgress(
            completedItems = 0,
            totalItems = 3,
            currentItemBytesRead = 0L,
            currentItemTotalBytes = 1000L
        )
        val midFirst = computeStagingProgress(
            completedItems = 0,
            totalItems = 3,
            currentItemBytesRead = 500L,
            currentItemTotalBytes = 1000L
        )
        val startSecond = computeStagingProgress(
            completedItems = 1,
            totalItems = 3,
            currentItemBytesRead = 0L,
            currentItemTotalBytes = 2000L
        )
        val unknownMid = computeStagingProgress(
            completedItems = 1,
            totalItems = 3,
            currentItemBytesRead = 512L * 1024L,
            currentItemTotalBytes = null
        )
        val allDone = computeStagingProgress(
            completedItems = 3,
            totalItems = 3,
            currentItemBytesRead = 0L,
            currentItemTotalBytes = null
        )

        assertEquals(0.06f, start, 1e-5f)
        assertTrue(midFirst > start)
        assertTrue(startSecond > midFirst)
        assertTrue(unknownMid > startSecond)
        assertEquals(0.58f, allDone, 1e-5f)
    }

    @Test
    fun playbackStateTransitionsHandleSuccessFailureAndReset() {
        val state = ImportProgressPlaybackState()
        assertEquals(ImportPlaybackPhase.Idle, state.phase)
        assertFalse(state.isActive)

        state.start(initialLabel = "正在读取文件…", midwayLabel = "正在写入素材库…")
        val firstSession = state.sessionId
        assertEquals(ImportPlaybackPhase.Running, state.phase)
        assertTrue(state.isActive)
        assertEquals(0f, state.displayProgress, 1e-6f)
        assertEquals(0, state.percentInt)

        state.syncStageFromBackend(
            IngestProgressState(active = true, progress = 0.42f, stageLabel = "正在读取文件 (2/4)…")
        )
        assertEquals("正在读取文件 (2/4)…", state.stageLabel)

        state.markBackendSucceeded(successPayload = "已存入「收件箱」", completedLabel = "导入完成")
        assertEquals(ImportPlaybackPhase.Completing, state.phase)
        assertTrue(state.isActive)

        val message = state.finishCompleted()
        assertEquals("已存入「收件箱」", message)
        assertEquals(ImportPlaybackPhase.Completed, state.phase)
        assertEquals(1f, state.displayProgress, 1e-6f)
        assertEquals(100, state.percentInt)
        assertFalse(state.isActive)

        // Start a second session that fails: markBackendSucceeded afterwards must be ignored
        state.start(initialLabel = "正在连接并解析链接…")
        assertTrue(state.sessionId > firstSession)
        state.markBackendFailed()
        assertEquals(ImportPlaybackPhase.Failed, state.phase)
        assertFalse(state.isActive)
        state.markBackendSucceeded(successPayload = "should-be-ignored")
        assertEquals(ImportPlaybackPhase.Failed, state.phase)

        state.reset()
        assertEquals(ImportPlaybackPhase.Idle, state.phase)
        assertEquals(0f, state.displayProgress, 1e-6f)
        assertFalse(state.isActive)
    }

    @Test
    fun completionSweepLabelProgressesNaturallyAcrossStages() {
        assertEquals(
            "正在读取文件…",
            resolveCompletionSweepLabel(0.25f, "正在读取文件…", "正在写入素材库…", "导入完成")
        )
        assertEquals(
            "正在写入素材库…",
            resolveCompletionSweepLabel(0.65f, "正在读取文件…", "正在写入素材库…", "导入完成")
        )
        assertEquals(
            "导入完成",
            resolveCompletionSweepLabel(0.95f, "正在读取文件…", "正在写入素材库…", "导入完成")
        )
    }
}
