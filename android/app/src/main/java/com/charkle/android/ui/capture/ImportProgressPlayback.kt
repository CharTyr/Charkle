@file:OptIn(ExperimentalMaterial3ExpressiveApi::class)

package com.charkle.android.ui.capture

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.charkle.android.designsystem.FluentRadii
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.M3ExpressiveProgressBar
import com.charkle.android.designsystem.M3Motion
import com.charkle.android.store.IngestProgressState
import kotlinx.coroutines.delay
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.roundToLong

internal const val IMPORT_RUNNING_SOFT_CAP = 0.90f
internal const val IMPORT_RUNNING_BACKEND_CAP = 0.94f
internal const val IMPORT_CREEP_TAU_SEC = 1.45f
internal const val IMPORT_MAX_RUNNING_SPEED_PER_SEC = 1.08f
internal const val IMPORT_MIN_TOTAL_PLAYBACK_MS = 820L
internal const val IMPORT_COMPLETION_MIN_MS = 280L
internal const val IMPORT_COMPLETION_MAX_MS = 920L
internal const val IMPORT_SETTLE_HOLD_MS = 260L

enum class ImportPlaybackPhase {
    Idle,
    Running,
    Completing,
    Completed,
    Failed
}

/**
 * Asymptotic pacing guide used while an opaque backend step (e.g. web link parsing or Rust ingestion)
 * is still running, keeping the wavy progress bar smoothly advancing without falsely hitting 100%.
 */
internal fun computeImportCreepProgress(elapsedSec: Float): Float {
    if (elapsedSec <= 0f) return 0f
    val raw = IMPORT_RUNNING_SOFT_CAP * (1.0 - exp(-elapsedSec.toDouble() / IMPORT_CREEP_TAU_SEC.toDouble())).toFloat()
    return raw.coerceIn(0f, IMPORT_RUNNING_SOFT_CAP)
}

/**
 * Advances the displayed progress monotonically by one frame while backend ingestion is active.
 * Combines real backend staging/stage progress with asymptotic pacing and caps visual jump speed
 * so ultra-fast imports never teleport across the bar in a single frame.
 */
internal fun stepRunningImportProgress(
    current: Float,
    backendProgress: Float,
    elapsedSec: Float,
    dtSec: Float
): Float {
    val safeCurrent = current.coerceIn(0f, IMPORT_RUNNING_BACKEND_CAP)
    val safeDt = dtSec.coerceIn(0f, 0.05f)
    if (safeDt <= 0f) return safeCurrent

    val creep = computeImportCreepProgress(elapsedSec)
    val clampedBackend = backendProgress.coerceIn(0f, IMPORT_RUNNING_BACKEND_CAP)
    val target = max(clampedBackend, creep)
    if (target <= safeCurrent) return safeCurrent

    val smoothDelta = (target - safeCurrent) * (1.0 - exp(-6.8 * safeDt.toDouble())).toFloat()
    val speedCappedDelta = IMPORT_MAX_RUNNING_SPEED_PER_SEC * safeDt
    val step = min(smoothDelta, speedCappedDelta).coerceAtLeast(0f)
    return (safeCurrent + step).coerceIn(safeCurrent, target)
}

/**
 * Computes how long the final completion sweep (`currentProgress -> 1.0f`) should take once the
 * backend succeeds, ensuring both:
 * 1. Fast imports still play a complete, readable 0% -> 100% wavy sweep (`>= IMPORT_MIN_TOTAL_PLAYBACK_MS`).
 * 2. Slow imports finish with a crisp proportional glide (`>= IMPORT_COMPLETION_MIN_MS`).
 */
internal fun computeCompletionSweepDurationMs(
    currentProgress: Float,
    elapsedMs: Long,
    reduceMotion: Boolean
): Long {
    if (reduceMotion) return 0L
    val remaining = (1f - currentProgress.coerceIn(0f, 1f)).coerceIn(0f, 1f)
    if (remaining <= 0.001f) return 0L

    val minForTotal = (IMPORT_MIN_TOTAL_PLAYBACK_MS - elapsedMs.coerceAtLeast(0L)).coerceAtLeast(0L)
    val proportionalTail = (IMPORT_COMPLETION_MIN_MS + remaining * 440f).roundToLong()
    return max(minForTotal, proportionalTail).coerceIn(IMPORT_COMPLETION_MIN_MS, IMPORT_COMPLETION_MAX_MS)
}

/**
 * Evaluates the eased completion sweep from [startProgress] to `1f` for normalized time [fraction] in `[0, 1]`.
 * Uses a continuous-velocity decelerating ease-out curve so the handoff from active progress feels seamless.
 */
internal fun evaluateCompletionSweepProgress(startProgress: Float, fraction: Float): Float {
    val start = startProgress.coerceIn(0f, 1f)
    val u = fraction.coerceIn(0f, 1f)
    val eased = 1f - (1f - u).pow(2.15f)
    return (start + (1f - start) * eased).coerceIn(start, 1f)
}

/**
 * Wave amplitude schedule tailored for import playback:
 * unfurls almost immediately past 3% so the flowing M3 wave spans the full sweep,
 * then flattens gracefully past 97% into a crisp completed bar at 100%.
 */
internal fun computeImportWaveAmplitude(progress: Float): Float {
    val clamped = progress.coerceIn(0f, 1f)
    return if (clamped <= 0.03f || clamped >= 0.97f) 0f else 1f
}

/**
 * Selects the displayed status label during the completion sweep so even ultra-fast imports
 * smoothly reflect mid-import processing before announcing completion near 100%.
 */
internal fun resolveCompletionSweepLabel(
    progress: Float,
    activeLabel: String,
    midwayLabel: String,
    completedLabel: String
): String = when {
    progress >= 0.94f -> completedLabel
    progress >= 0.56f && midwayLabel.isNotBlank() -> midwayLabel
    activeLabel.isNotBlank() -> activeLabel
    else -> midwayLabel.ifBlank { completedLabel }
}

@Stable
class ImportProgressPlaybackState {
    var phase by mutableStateOf(ImportPlaybackPhase.Idle)
        internal set

    var displayProgress by mutableFloatStateOf(0f)
        internal set

    var stageLabel by mutableStateOf("")
        internal set

    var sessionId by mutableIntStateOf(0)
        internal set

    private var pendingSuccessPayload: String = ""
    private var midwaySweepLabel: String = "正在写入素材库…"
    private var completedSweepLabel: String = "导入完成"
    private var lastActiveBackendLabel: String = ""

    val isActive: Boolean
        get() = phase == ImportPlaybackPhase.Running || phase == ImportPlaybackPhase.Completing

    val isCompletedBeat: Boolean
        get() = phase == ImportPlaybackPhase.Completing && displayProgress >= 0.995f

    val percentInt: Int
        get() = (displayProgress.coerceIn(0f, 1f) * 100f).roundToInt().coerceIn(0, 100)

    fun start(
        initialLabel: String = "正在导入并解析内容…",
        midwayLabel: String = "正在写入素材库…"
    ) {
        sessionId += 1
        displayProgress = 0f
        stageLabel = initialLabel
        lastActiveBackendLabel = initialLabel
        midwaySweepLabel = midwayLabel
        completedSweepLabel = "导入完成"
        pendingSuccessPayload = ""
        phase = ImportPlaybackPhase.Running
    }

    fun markBackendSucceeded(
        successPayload: String,
        completedLabel: String = "导入完成"
    ) {
        if (phase != ImportPlaybackPhase.Running) return
        pendingSuccessPayload = successPayload
        completedSweepLabel = completedLabel
        phase = ImportPlaybackPhase.Completing
    }

    fun markBackendFailed() {
        if (phase == ImportPlaybackPhase.Running || phase == ImportPlaybackPhase.Completing) {
            phase = ImportPlaybackPhase.Failed
        }
    }

    fun reset() {
        sessionId += 1
        phase = ImportPlaybackPhase.Idle
        displayProgress = 0f
        stageLabel = ""
        lastActiveBackendLabel = ""
        pendingSuccessPayload = ""
    }

    internal fun syncStageFromBackend(ingest: IngestProgressState) {
        val label = ingest.stageLabel.trim()
        if (label.isNotEmpty() && ingest.progress < 0.95f) {
            lastActiveBackendLabel = label
            stageLabel = label
        }
    }

    internal fun updateSweepLabelForProgress(progress: Float) {
        stageLabel = resolveCompletionSweepLabel(
            progress = progress,
            activeLabel = lastActiveBackendLabel,
            midwayLabel = midwaySweepLabel,
            completedLabel = completedSweepLabel
        )
    }

    internal fun finishCompleted(): String {
        displayProgress = 1f
        stageLabel = completedSweepLabel
        phase = ImportPlaybackPhase.Completed
        return pendingSuccessPayload
    }
}

@Composable
fun rememberImportProgressPlayback(
    ingestProgress: IngestProgressState,
    onPlaybackCompleted: (String) -> Unit,
    resetKey: Any? = Unit
): ImportProgressPlaybackState {
    val controller = remember(resetKey) { ImportProgressPlaybackState() }
    val reduceMotion = LocalCharkleReduceMotion.current
    val latestIngest by rememberUpdatedState(ingestProgress)
    val latestReduceMotion by rememberUpdatedState(reduceMotion)
    val latestOnCompleted by rememberUpdatedState(onPlaybackCompleted)

    LaunchedEffect(controller, controller.sessionId) {
        if (controller.phase != ImportPlaybackPhase.Running &&
            controller.phase != ImportPlaybackPhase.Completing
        ) {
            return@LaunchedEffect
        }

        if (latestReduceMotion) {
            while (controller.phase == ImportPlaybackPhase.Running) {
                val ingest = latestIngest
                if (ingest.active) {
                    controller.syncStageFromBackend(ingest)
                    controller.displayProgress = max(
                        controller.displayProgress,
                        ingest.progress.coerceIn(0f, IMPORT_RUNNING_BACKEND_CAP)
                    )
                }
                withFrameNanos { }
            }
            if (controller.phase == ImportPlaybackPhase.Completing) {
                val payload = controller.finishCompleted()
                latestOnCompleted(payload)
            }
            return@LaunchedEffect
        }

        var startNanos = -1L
        var lastFrameNanos = -1L

        while (controller.phase == ImportPlaybackPhase.Running) {
            withFrameNanos { frameNanos ->
                if (startNanos < 0L) {
                    startNanos = frameNanos
                    lastFrameNanos = frameNanos
                }
                val dtSec = (frameNanos - lastFrameNanos).coerceAtLeast(0L) / 1_000_000_000f
                val elapsedSec = (frameNanos - startNanos).coerceAtLeast(0L) / 1_000_000_000f
                lastFrameNanos = frameNanos

                val ingest = latestIngest
                if (ingest.active) {
                    controller.syncStageFromBackend(ingest)
                }
                val backendFraction = if (ingest.active) ingest.progress else 0f
                controller.displayProgress = stepRunningImportProgress(
                    current = controller.displayProgress,
                    backendProgress = backendFraction,
                    elapsedSec = elapsedSec,
                    dtSec = dtSec
                )
            }
        }

        if (controller.phase != ImportPlaybackPhase.Completing) return@LaunchedEffect

        val sweepStartProgress = controller.displayProgress.coerceIn(0f, 1f)
        val elapsedMs = if (startNanos >= 0L && lastFrameNanos >= startNanos) {
            (lastFrameNanos - startNanos) / 1_000_000L
        } else {
            0L
        }
        val sweepDurationMs = computeCompletionSweepDurationMs(
            currentProgress = sweepStartProgress,
            elapsedMs = elapsedMs,
            reduceMotion = false
        )

        if (sweepDurationMs > 0L) {
            val sweepDurationNanos = sweepDurationMs * 1_000_000L
            var sweepStartNanos = -1L
            while (controller.phase == ImportPlaybackPhase.Completing) {
                var reachedEnd = false
                withFrameNanos { frameNanos ->
                    if (sweepStartNanos < 0L) sweepStartNanos = frameNanos
                    val u = ((frameNanos - sweepStartNanos).coerceAtLeast(0L).toFloat() /
                        sweepDurationNanos.toFloat()).coerceIn(0f, 1f)
                    val next = evaluateCompletionSweepProgress(sweepStartProgress, u)
                    controller.displayProgress = next
                    controller.updateSweepLabelForProgress(next)
                    if (u >= 1f) reachedEnd = true
                }
                if (reachedEnd) break
            }
        }

        if (controller.phase != ImportPlaybackPhase.Completing) return@LaunchedEffect
        controller.displayProgress = 1f
        controller.updateSweepLabelForProgress(1f)

        delay(IMPORT_SETTLE_HOLD_MS)

        if (controller.phase != ImportPlaybackPhase.Completing) return@LaunchedEffect
        val payload = controller.finishCompleted()
        latestOnCompleted(payload)
    }

    return controller
}

/**
 * Unified M3 Expressive import progress banner with live stage label, tabular percentage,
 * and smooth 60fps 0% -> 100% wavy progress bar playback.
 */
@Composable
fun M3ImportProgressCard(
    playback: ImportProgressPlaybackState,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val reduceMotion = LocalCharkleReduceMotion.current
    val isDoneBeat = playback.isCompletedBeat

    val accentColor by animateColorAsState(
        targetValue = if (isDoneBeat) c.success else scheme.primary,
        animationSpec = M3Motion.fastEffects(reduceMotion),
        label = "importProgressAccent"
    )
    val borderColor by animateColorAsState(
        targetValue = if (isDoneBeat) c.success.copy(alpha = 0.42f) else scheme.outlineVariant,
        animationSpec = M3Motion.fastEffects(reduceMotion),
        label = "importProgressBorder"
    )

    Column(
        modifier = modifier
            .fillMaxWidth()
            .clip(FluentRadii.ControlShape)
            .background(scheme.surfaceContainer, FluentRadii.ControlShape)
            .border(0.75.dp, borderColor, FluentRadii.ControlShape)
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            AnimatedVisibility(
                visible = isDoneBeat,
                enter = fadeIn(M3Motion.fastEffects(reduceMotion)) +
                    scaleIn(M3Motion.fastSpatial(reduceMotion), initialScale = 0.72f),
                exit = fadeOut(M3Motion.fastEffects(reduceMotion)) +
                    scaleOut(M3Motion.fastEffects(reduceMotion), targetScale = 0.72f)
            ) {
                Icon(
                    imageVector = Icons.Rounded.CheckCircle,
                    contentDescription = null,
                    tint = c.success,
                    modifier = Modifier.size(16.dp)
                )
            }
            Text(
                text = playback.stageLabel.ifBlank { "正在导入并解析内容…" },
                style = MaterialTheme.typography.labelMedium.copy(
                    fontWeight = FontWeight.Medium
                ),
                color = if (isDoneBeat) c.success else scheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            Text(
                text = "${playback.percentInt}%",
                style = MaterialTheme.typography.labelLarge.copy(
                    fontWeight = FontWeight.SemiBold
                ),
                color = accentColor,
                maxLines = 1
            )
        }

        M3ExpressiveProgressBar(
            progress = { playback.displayProgress },
            color = accentColor,
            trackColor = scheme.surfaceContainerHighest,
            amplitude = ::computeImportWaveAmplitude,
            wavelength = 32.dp,
            waveSpeed = 48.dp,
            modifier = Modifier.fillMaxWidth()
        )
    }
}
