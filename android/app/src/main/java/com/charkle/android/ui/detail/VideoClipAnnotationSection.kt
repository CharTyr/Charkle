@file:OptIn(ExperimentalMaterial3Api::class)

package com.charkle.android.ui.detail

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ContentCut
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.Flag
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PhotoCamera
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Repeat
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import coil3.compose.AsyncImage
import com.charkle.android.core.AndroidVideoMediaHelper
import com.charkle.android.core.AssetDto
import com.charkle.android.core.VideoClipAnnotationDto
import com.charkle.android.core.VideoClipAnnotationInputDto
import com.charkle.android.core.formatVideoTimestamp
import com.charkle.android.core.parseVideoTimestamp
import com.charkle.android.core.sanitizeClipColorHex
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentSheetDragHandle
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.parseHexColor
import com.charkle.android.store.AppToastTone
import com.charkle.android.store.CharkleAppStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.math.max
import kotlin.math.roundToInt

/** Curated non-violet studio marker palette matching Windows `CLIP_MARKER_COLORS`. */
private val STUDIO_CLIP_COLORS = listOf(
    "#2A60E0" to "钴蓝",
    "#D97706" to "琥珀",
    "#16A34A" to "松绿",
    "#DC2626" to "陶红",
    "#64748B" to "岩灰"
)

private data class ActiveClipPlayback(
    val clipId: String,
    val startSeconds: Double,
    val endSeconds: Double,
    val loop: Boolean
)

/**
 * Material 3 Expressive Video Clip Annotation Studio mirroring Windows `VideoClipAnnotationPanel`:
 * - Displays all cross-platform synced clip markers (`richMetadata.videoClipAnnotations`)
 * - Interactive proportional timeline bar with colored segments and live playhead
 * - Tap any clip to jump & play bounded range (with optional single-clip loop)
 * - Full create/edit ModalBottomSheet with live `设为起点` / `设为终点`, 5 studio colors, and keyframe capture
 */
@Composable
fun VideoClipAnnotationSection(
    asset: AssetDto,
    player: ExoPlayer?,
    localVideoFile: File?,
    fallbackDurationSeconds: Double?,
    store: CharkleAppStore,
    onAssetUpdated: (AssetDto) -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val coroutineScope = rememberCoroutineScope()

    val clips = remember(asset.richMetadata?.videoClipAnnotations) {
        asset.richMetadata?.videoClipAnnotations
            .orEmpty()
            .sortedWith(compareBy<VideoClipAnnotationDto> { it.startSeconds }.thenBy { it.endSeconds })
    }
    val canCaptureClips = player != null

    var currentSec by remember(asset.id, player) { mutableDoubleStateOf(0.0) }
    var playerDurationSec by remember(asset.id, player) { mutableDoubleStateOf(0.0) }
    var isPlaying by remember(asset.id, player) { mutableStateOf(false) }
    var activePlayback by remember(asset.id, player) { mutableStateOf<ActiveClipPlayback?>(null) }

    var showComposer by remember(asset.id) { mutableStateOf(false) }
    var editingClip by remember(asset.id) { mutableStateOf<VideoClipAnnotationDto?>(null) }
    var deletingClipId by remember(asset.id) { mutableStateOf<String?>(null) }

    val effectiveDuration = remember(playerDurationSec, fallbackDurationSeconds, asset.durationSeconds, clips) {
        when {
            playerDurationSec > 0.0 -> playerDurationSec
            fallbackDurationSeconds != null && fallbackDurationSeconds > 0.0 -> fallbackDurationSeconds
            asset.durationSeconds != null && asset.durationSeconds > 0.0 -> asset.durationSeconds
            else -> clips.maxOfOrNull { it.endSeconds } ?: 0.0
        }
    }

    // Event-driven ExoPlayer listener (zero polling when paused)
    DisposableEffect(player) {
        if (player == null) {
            isPlaying = false
            onDispose { }
        } else {
            val listener = object : Player.Listener {
                override fun onIsPlayingChanged(playing: Boolean) {
                    isPlaying = playing
                    currentSec = (player.currentPosition.coerceAtLeast(0L)) / 1000.0
                }

                override fun onPlaybackStateChanged(playbackState: Int) {
                    if (player.duration > 0L) {
                        playerDurationSec = player.duration / 1000.0
                    }
                    currentSec = (player.currentPosition.coerceAtLeast(0L)) / 1000.0
                    isPlaying = player.isPlaying
                    if (playbackState == Player.STATE_ENDED) {
                        val active = activePlayback
                        if (active != null && active.loop) {
                            player.seekTo((active.startSeconds * 1000.0).toLong().coerceAtLeast(0L))
                            player.play()
                        } else {
                            activePlayback = null
                        }
                    }
                }
            }
            if (player.duration > 0L) {
                playerDurationSec = player.duration / 1000.0
            }
            currentSec = (player.currentPosition.coerceAtLeast(0L)) / 1000.0
            isPlaying = player.isPlaying
            player.addListener(listener)
            onDispose { player.removeListener(listener) }
        }
    }

    // Bounded clip range enforcement strictly while playing
    LaunchedEffect(player, isPlaying, activePlayback) {
        if (player == null || !isPlaying) return@LaunchedEffect
        while (isPlaying) {
            val posSec = (player.currentPosition.coerceAtLeast(0L)) / 1000.0
            currentSec = posSec
            if (player.duration > 0L) {
                playerDurationSec = player.duration / 1000.0
            }
            val active = activePlayback
            if (active != null && active.endSeconds > active.startSeconds + 0.08) {
                if (posSec >= active.endSeconds - 0.08) {
                    if (active.loop) {
                        player.seekTo((active.startSeconds * 1000.0).toLong().coerceAtLeast(0L))
                        player.play()
                    } else {
                        player.pause()
                        player.seekTo((active.endSeconds * 1000.0).toLong().coerceAtLeast(0L))
                        activePlayback = null
                    }
                }
            }
            delay(120)
        }
    }

    fun playClipRange(clip: VideoClipAnnotationDto, loop: Boolean) {
        val activePlayer = player
        if (activePlayer == null) {
            store.showToast("下载视频或切换到原生流式播放后可跳转播放该片段", tone = AppToastTone.Info)
            return
        }
        val startMs = (clip.startSeconds * 1000.0).toLong().coerceAtLeast(0L)
        activePlayback = if (clip.endSeconds > clip.startSeconds + 0.08) {
            ActiveClipPlayback(
                clipId = clip.id,
                startSeconds = clip.startSeconds,
                endSeconds = clip.endSeconds,
                loop = loop
            )
        } else {
            null
        }
        activePlayer.seekTo(startMs)
        activePlayer.play()
        currentSec = clip.startSeconds
    }

    val cardColor = if (c.isDark) scheme.surfaceContainer else scheme.surfaceContainerLowest

    Surface(
        shape = M3Radii.LargeShape,
        color = cardColor,
        modifier = modifier
            .fillMaxWidth()
            .border(0.5.dp, scheme.outlineVariant, M3Radii.LargeShape)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            // Header
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.ContentCut,
                        contentDescription = null,
                        tint = scheme.primary,
                        modifier = Modifier.size(18.dp)
                    )
                    Text(
                        text = "片段标注",
                        style = MaterialTheme.typography.titleSmall,
                        color = scheme.onSurface
                    )
                    if (clips.isNotEmpty()) {
                        Surface(
                            shape = CircleShape,
                            color = scheme.secondaryContainer
                        ) {
                            Text(
                                text = clips.size.toString(),
                                style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.SemiBold),
                                color = scheme.onSecondaryContainer,
                                modifier = Modifier.padding(horizontal = 7.dp, vertical = 1.dp)
                            )
                        }
                    }
                }

                FluentButton(
                    onClick = {
                        editingClip = null
                        showComposer = true
                    },
                    enabled = canCaptureClips,
                    variant = if (canCaptureClips) FluentButtonVariant.Accent else FluentButtonVariant.Standard,
                    size = FluentButtonSize.Xs
                ) {
                    Icon(Icons.Rounded.Add, contentDescription = null, modifier = Modifier.size(15.dp))
                    Text("标记片段", style = MaterialTheme.typography.labelMedium)
                }
            }

            // Proportional Timeline Strip
            if (effectiveDuration > 0.0 && (clips.isNotEmpty() || canCaptureClips)) {
                BoxWithConstraints(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(24.dp)
                        .clip(CircleShape)
                        .background(scheme.surfaceContainerHigh)
                        .border(0.5.dp, scheme.outlineVariant, CircleShape)
                ) {
                    val totalW = maxWidth
                    clips.forEach { clip ->
                        val startFrac = (clip.startSeconds / effectiveDuration).toFloat().coerceIn(0f, 1f)
                        val endFrac = (clip.endSeconds / effectiveDuration).toFloat().coerceIn(startFrac, 1f)
                        val widthFrac = max(endFrac - startFrac, 0.025f).coerceAtMost(1f - startFrac)
                        val markerColor = parseHexColor(sanitizeClipColorHex(clip.colorHex)) ?: scheme.primary
                        val isCurrentClip = activePlayback?.clipId == clip.id
                        Box(
                            modifier = Modifier
                                .offset(x = totalW * startFrac)
                                .width((totalW * widthFrac).coerceAtLeast(8.dp))
                                .fillMaxHeight()
                                .padding(vertical = 3.dp)
                                .clip(CircleShape)
                                .background(markerColor.copy(alpha = if (isCurrentClip) 0.95f else 0.72f))
                                .clickable { playClipRange(clip, loop = false) }
                        )
                    }
                    if (player != null) {
                        val playheadFrac = (currentSec / effectiveDuration).toFloat().coerceIn(0f, 1f)
                        Box(
                            modifier = Modifier
                                .offset(x = (totalW * playheadFrac).coerceIn(0.dp, (totalW - 2.dp).coerceAtLeast(0.dp)))
                                .width(2.dp)
                                .fillMaxHeight()
                                .background(scheme.onSurface)
                        )
                    }
                }
            }

            if (clips.isEmpty()) {
                Text(
                    text = if (canCaptureClips) {
                        "可在视频任意时间段标记镜头、运镜或灵感片段，并与桌面端自动同步"
                    } else {
                        "下载视频到本地或切换原生流式播放后，即可标记精彩片段并精准回放"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = scheme.onSurfaceVariant
                )
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    clips.forEach { clip ->
                        val isThisActive = activePlayback?.clipId == clip.id
                        val isThisLooping = isThisActive && activePlayback?.loop == true
                        VideoClipRowCard(
                            assetId = asset.id,
                            clip = clip,
                            store = store,
                            canPlay = canCaptureClips,
                            isActive = isThisActive,
                            isPlaying = isThisActive && isPlaying,
                            isLooping = isThisLooping,
                            isDeleting = deletingClipId == clip.id,
                            onPlayToggle = {
                                if (isThisActive && isPlaying) {
                                    player?.pause()
                                } else {
                                    playClipRange(clip, loop = isThisLooping)
                                }
                            },
                            onToggleLoop = {
                                if (isThisActive && isThisLooping) {
                                    activePlayback = activePlayback?.copy(loop = false)
                                } else {
                                    playClipRange(clip, loop = true)
                                }
                            },
                            onEdit = {
                                editingClip = clip
                                showComposer = true
                            },
                            onDelete = {
                                if (deletingClipId != null) return@VideoClipRowCard
                                deletingClipId = clip.id
                                coroutineScope.launch {
                                    val updated = store.deleteVideoClipAnnotation(asset.id, clip.id)
                                    if (updated != null) {
                                        if (activePlayback?.clipId == clip.id) activePlayback = null
                                        onAssetUpdated(updated)
                                    }
                                    deletingClipId = null
                                }
                            }
                        )
                    }
                }
            }
        }
    }

    if (showComposer) {
        VideoClipComposerSheet(
            asset = asset,
            editing = editingClip,
            player = player,
            localVideoFile = localVideoFile,
            effectiveDuration = effectiveDuration,
            store = store,
            onDismiss = {
                showComposer = false
                editingClip = null
            },
            onSaved = { updated ->
                onAssetUpdated(updated)
                showComposer = false
                editingClip = null
            }
        )
    }
}

@Composable
private fun VideoClipRowCard(
    assetId: String,
    clip: VideoClipAnnotationDto,
    store: CharkleAppStore,
    canPlay: Boolean,
    isActive: Boolean,
    isPlaying: Boolean,
    isLooping: Boolean,
    isDeleting: Boolean,
    onPlayToggle: () -> Unit,
    onToggleLoop: () -> Unit,
    onEdit: () -> Unit,
    onDelete: () -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    val markerColor = parseHexColor(sanitizeClipColorHex(clip.colorHex)) ?: scheme.primary
    val thumbFile by produceState<File?>(initialValue = null, key1 = assetId, key2 = clip.id, key3 = clip.hasThumbnail) {
        value = if (clip.hasThumbnail) store.resolveClipThumbnailFile(assetId, clip.id) else null
    }
    val spanSec = (clip.endSeconds - clip.startSeconds).coerceAtLeast(0.0)
    val spanText = if (spanSec < 60.0) "${max(1, spanSec.roundToInt())}s" else formatVideoTimestamp(spanSec)
    val rangeText = "${formatVideoTimestamp(clip.startSeconds)} - ${formatVideoTimestamp(clip.endSeconds)}"

    Surface(
        shape = M3Radii.MediumShape,
        color = if (isActive) scheme.primaryContainer.copy(alpha = 0.45f) else scheme.surfaceContainerLow,
        modifier = Modifier
            .fillMaxWidth()
            .border(
                width = if (isActive) 1.dp else 0.5.dp,
                color = if (isActive) scheme.primary else scheme.outlineVariant,
                shape = M3Radii.MediumShape
            )
            .clip(M3Radii.MediumShape)
            .clickable(onClick = onPlayToggle)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            // Color accent pill
            Box(
                modifier = Modifier
                    .width(4.dp)
                    .height(44.dp)
                    .clip(CircleShape)
                    .background(markerColor)
            )

            // Optional keyframe thumbnail
            if (thumbFile != null) {
                AsyncImage(
                    model = thumbFile,
                    contentDescription = clip.title ?: rangeText,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier
                        .size(width = 64.dp, height = 42.dp)
                        .clip(M3Radii.ExtraSmallShape)
                        .background(Color.Black)
                )
            }

            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(3.dp)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Surface(
                        shape = RoundedCornerShape(6.dp),
                        color = markerColor.copy(alpha = 0.16f)
                    ) {
                        Text(
                            text = rangeText,
                            style = MaterialTheme.typography.labelSmall.copy(
                                fontFamily = FontFamily.Monospace,
                                fontWeight = FontWeight.SemiBold
                            ),
                            color = markerColor,
                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.5.dp)
                        )
                    }
                    Text(
                        text = spanText,
                        style = MaterialTheme.typography.labelSmall,
                        color = scheme.onSurfaceVariant
                    )
                }
                val headline = clip.title?.trim()?.takeIf { it.isNotEmpty() }
                if (headline != null) {
                    Text(
                        text = headline,
                        style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.SemiBold),
                        color = scheme.onSurface,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                if (clip.note.isNotBlank()) {
                    Text(
                        text = clip.note,
                        style = MaterialTheme.typography.bodySmall,
                        color = scheme.onSurfaceVariant,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }

            Row(verticalAlignment = Alignment.CenterVertically) {
                IconButton(
                    onClick = onPlayToggle,
                    modifier = Modifier.size(34.dp)
                ) {
                    Icon(
                        imageVector = if (isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                        contentDescription = if (isPlaying) "暂停片段" else "播放片段",
                        tint = if (canPlay) scheme.primary else scheme.onSurfaceVariant,
                        modifier = Modifier.size(19.dp)
                    )
                }
                if (canPlay) {
                    IconButton(
                        onClick = onToggleLoop,
                        modifier = Modifier.size(32.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Repeat,
                            contentDescription = if (isLooping) "关闭循环" else "循环该片段",
                            tint = if (isLooping) scheme.primary else scheme.onSurfaceVariant,
                            modifier = Modifier.size(17.dp)
                        )
                    }
                }
                IconButton(
                    onClick = onEdit,
                    modifier = Modifier.size(32.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Edit,
                        contentDescription = "编辑片段",
                        tint = scheme.onSurfaceVariant,
                        modifier = Modifier.size(16.dp)
                    )
                }
                IconButton(
                    onClick = onDelete,
                    enabled = !isDeleting,
                    modifier = Modifier.size(32.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.DeleteOutline,
                        contentDescription = "删除片段",
                        tint = scheme.error.copy(alpha = 0.85f),
                        modifier = Modifier.size(16.dp)
                    )
                }
            }
        }
    }
}

@Composable
private fun VideoClipComposerSheet(
    asset: AssetDto,
    editing: VideoClipAnnotationDto?,
    player: ExoPlayer?,
    localVideoFile: File?,
    effectiveDuration: Double,
    store: CharkleAppStore,
    onDismiss: () -> Unit,
    onSaved: (AssetDto) -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    val coroutineScope = rememberCoroutineScope()
    val sheetState = rememberBottomSheetState(
        initialValue = SheetValue.Hidden,
        enabledValues = setOf(SheetValue.Hidden, SheetValue.Expanded)
    )

    val initialStart = remember(editing, player) {
        editing?.startSeconds ?: ((player?.currentPosition?.coerceAtLeast(0L) ?: 0L) / 1000.0)
    }
    val initialEnd = remember(editing, initialStart, effectiveDuration) {
        editing?.endSeconds ?: run {
            val cand = initialStart + 5.0
            if (effectiveDuration > initialStart) cand.coerceAtMost(effectiveDuration) else cand
        }
    }

    var startText by remember(editing?.id) { mutableStateOf(formatVideoTimestamp(initialStart)) }
    var endText by remember(editing?.id) { mutableStateOf(formatVideoTimestamp(initialEnd)) }
    var titleDraft by remember(editing?.id) { mutableStateOf(editing?.title.orEmpty()) }
    var noteDraft by remember(editing?.id) { mutableStateOf(editing?.note.orEmpty()) }
    var selectedColorHex by remember(editing?.id) {
        mutableStateOf(sanitizeClipColorHex(editing?.colorHex, STUDIO_CLIP_COLORS.first().first))
    }
    var capturedThumbBytes by remember(editing?.id) { mutableStateOf<ByteArray?>(null) }
    var capturingThumb by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var errorMsg by remember { mutableStateOf<String?>(null) }

    fun captureThumbAt(sec: Double) {
        val videoFile = localVideoFile ?: return
        if (capturingThumb) return
        capturingThumb = true
        coroutineScope.launch {
            val bytes = withContext(Dispatchers.IO) {
                AndroidVideoMediaHelper.extractLocalVideoFrameJpeg(
                    videoFile = videoFile,
                    positionMs = (sec * 1000.0).toLong().coerceAtLeast(0L),
                    maxSide = 480,
                    quality = 85
                )
            }
            if (bytes != null) {
                capturedThumbBytes = bytes
            }
            capturingThumb = false
        }
    }

    LaunchedEffect(editing?.id, localVideoFile?.absolutePath) {
        if (editing == null && localVideoFile != null) {
            captureThumbAt(initialStart)
        }
    }

    ModalBottomSheet(
        sheetState = sheetState,
        onDismissRequest = { if (!saving) onDismiss() },
        shape = M3Radii.SheetTopShape,
        containerColor = scheme.surfaceContainerLow,
        dragHandle = { FluentSheetDragHandle() }
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .imePadding()
                .padding(horizontal = 18.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = if (editing == null) "新建片段标注" else "编辑片段标注",
                    style = MaterialTheme.typography.titleMedium,
                    color = scheme.onSurface
                )
                if (localVideoFile != null) {
                    FluentButton(
                        onClick = {
                            val sec = (player?.currentPosition?.coerceAtLeast(0L) ?: 0L) / 1000.0
                            captureThumbAt(sec)
                        },
                        enabled = !capturingThumb && !saving,
                        variant = FluentButtonVariant.Standard,
                        size = FluentButtonSize.Xs
                    ) {
                        Icon(Icons.Rounded.PhotoCamera, contentDescription = null, modifier = Modifier.size(14.dp))
                        Text(
                            if (capturingThumb) "截取中…" else if (capturedThumbBytes != null) "重截缩略图" else "截取当前帧",
                            style = MaterialTheme.typography.labelMedium
                        )
                    }
                }
            }

            // Start & End time pickers with live capture pills
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    FluentTextField(
                        value = startText,
                        onValueChange = { startText = it; errorMsg = null },
                        label = "起点 (MM:SS)",
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Next)
                    )
                    if (player != null) {
                        FluentButton(
                            onClick = {
                                val nowSec = (player.currentPosition.coerceAtLeast(0L)) / 1000.0
                                startText = formatVideoTimestamp(nowSec)
                                val parsedEnd = parseVideoTimestamp(endText)
                                if (parsedEnd == null || parsedEnd < nowSec) {
                                    val nextEnd = if (effectiveDuration > nowSec) {
                                        (nowSec + 5.0).coerceAtMost(effectiveDuration)
                                    } else {
                                        nowSec + 5.0
                                    }
                                    endText = formatVideoTimestamp(nextEnd)
                                }
                                errorMsg = null
                                captureThumbAt(nowSec)
                            },
                            variant = FluentButtonVariant.Standard,
                            size = FluentButtonSize.Xs,
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Icon(Icons.Rounded.Flag, contentDescription = null, modifier = Modifier.size(14.dp))
                            Text("设为当前起点", style = MaterialTheme.typography.labelMedium)
                        }
                    }
                }

                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    FluentTextField(
                        value = endText,
                        onValueChange = { endText = it; errorMsg = null },
                        label = "终点 (MM:SS)",
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Next)
                    )
                    if (player != null) {
                        FluentButton(
                            onClick = {
                                val nowSec = (player.currentPosition.coerceAtLeast(0L)) / 1000.0
                                endText = formatVideoTimestamp(nowSec)
                                val parsedStart = parseVideoTimestamp(startText)
                                if (parsedStart == null || parsedStart > nowSec) {
                                    startText = formatVideoTimestamp((nowSec - 5.0).coerceAtLeast(0.0))
                                }
                                errorMsg = null
                            },
                            variant = FluentButtonVariant.Standard,
                            size = FluentButtonSize.Xs,
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Icon(Icons.Rounded.Flag, contentDescription = null, modifier = Modifier.size(14.dp))
                            Text("设为当前终点", style = MaterialTheme.typography.labelMedium)
                        }
                    }
                }
            }

            // Curated studio marker colors
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text("标记颜色", style = MaterialTheme.typography.labelMedium, color = scheme.onSurfaceVariant)
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    STUDIO_CLIP_COLORS.forEach { (hex, label) ->
                        val color = parseHexColor(hex) ?: scheme.primary
                        val selected = selectedColorHex.equals(hex, ignoreCase = true)
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(30.dp)
                                .clip(CircleShape)
                                .background(color)
                                .border(
                                    width = if (selected) 2.5.dp else 1.dp,
                                    color = if (selected) scheme.onSurface else scheme.outlineVariant,
                                    shape = CircleShape
                                )
                                .clickable { selectedColorHex = hex }
                        ) {
                            if (selected) {
                                Icon(
                                    imageVector = Icons.Rounded.Check,
                                    contentDescription = label,
                                    tint = Color.White,
                                    modifier = Modifier.size(16.dp)
                                )
                            }
                        }
                    }
                }
            }

            FluentTextField(
                value = titleDraft,
                onValueChange = { titleDraft = it; errorMsg = null },
                label = "片段标题",
                placeholder = "例如 运镜转场 / 灯光参考",
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Next)
            )

            FluentTextField(
                value = noteDraft,
                onValueChange = { noteDraft = it; errorMsg = null },
                label = "标注说明",
                placeholder = "记录画面亮点、构图节奏或剪辑灵感…",
                singleLine = false,
                maxLines = 4
            )

            if (errorMsg != null) {
                Text(
                    text = errorMsg!!,
                    style = MaterialTheme.typography.bodySmall,
                    color = scheme.error
                )
            }

            FluentHairlineDivider()

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.End)
            ) {
                FluentButton(
                    onClick = onDismiss,
                    enabled = !saving,
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Sm
                ) {
                    Text("取消")
                }
                FluentButton(
                    onClick = {
                        val s = parseVideoTimestamp(startText)
                        val e = parseVideoTimestamp(endText)
                        if (s == null || e == null) {
                            errorMsg = "时间格式无效，请输入如 01:24"
                            return@FluentButton
                        }
                        if (e < s) {
                            errorMsg = "结束时间不能早于开始时间"
                            return@FluentButton
                        }
                        if (titleDraft.trim().isEmpty() && noteDraft.trim().isEmpty()) {
                            errorMsg = "请至少填写片段标题或标注说明"
                            return@FluentButton
                        }
                        saving = true
                        errorMsg = null
                        coroutineScope.launch {
                            val updated = store.upsertVideoClipAnnotation(
                                assetId = asset.id,
                                input = VideoClipAnnotationInputDto(
                                    id = editing?.id,
                                    startSeconds = s,
                                    endSeconds = e,
                                    title = titleDraft.trim().takeIf { it.isNotEmpty() },
                                    note = noteDraft.trim(),
                                    colorHex = selectedColorHex,
                                    removeThumbnail = false
                                ),
                                thumbnailBytes = capturedThumbBytes
                            )
                            saving = false
                            if (updated != null) {
                                onSaved(updated)
                            }
                        }
                    },
                    enabled = !saving,
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Sm
                ) {
                    Icon(Icons.Rounded.Check, contentDescription = null, modifier = Modifier.size(16.dp))
                    Text(if (saving) "保存中…" else "保存片段")
                }
            }
        }
    }
}
