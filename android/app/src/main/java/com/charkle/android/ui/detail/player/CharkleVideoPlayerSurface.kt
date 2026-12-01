@file:OptIn(ExperimentalMaterial3Api::class)
@file:androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)

package com.charkle.android.ui.detail.player

import android.content.Context
import android.media.AudioManager
import android.view.WindowManager
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.displayCutoutPadding
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.List
import androidx.compose.material.icons.automirrored.rounded.VolumeOff
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.AspectRatio
import androidx.compose.material.icons.rounded.Brightness6
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentCut
import androidx.compose.material.icons.rounded.FastForward
import androidx.compose.material.icons.rounded.Forward10
import androidx.compose.material.icons.rounded.Fullscreen
import androidx.compose.material.icons.rounded.FullscreenExit
import androidx.compose.material.icons.rounded.HighQuality
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.LockOpen
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PhotoCamera
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Repeat
import androidx.compose.material.icons.rounded.Replay
import androidx.compose.material.icons.rounded.Replay10
import androidx.compose.material.icons.rounded.ScreenRotation
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material.icons.rounded.Tune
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
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.media3.ui.compose.ContentFrame
import androidx.media3.ui.compose.SURFACE_TYPE_SURFACE_VIEW
import androidx.media3.ui.compose.SURFACE_TYPE_TEXTURE_VIEW
import com.charkle.android.core.VideoClipAnnotationDto
import com.charkle.android.core.formatVideoTimestamp
import com.charkle.android.core.sanitizeClipColorHex
import com.charkle.android.designsystem.FluentSheetDragHandle
import com.charkle.android.designsystem.FluentSpinner
import com.charkle.android.designsystem.FluentToggleSwitch
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.parseHexColor
import kotlinx.coroutines.delay
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.roundToLong

private enum class FullscreenDrawerKind {
    Quality,
    Speed,
    ChaptersAndClips,
    Settings
}

private enum class ActiveCinemaGesture {
    None,
    Seek,
    Brightness,
    Volume
}

private data class CinemaGestureHud(
    val kind: ActiveCinemaGesture,
    val label: String,
    val secondaryLabel: String? = null,
    val fraction: Float = 0f
)

private fun VideoContentScaleMode.toComposeContentScale(): ContentScale = when (this) {
    VideoContentScaleMode.Fit -> ContentScale.Fit
    VideoContentScaleMode.Crop -> ContentScale.Crop
    VideoContentScaleMode.Fill -> ContentScale.FillBounds
}

/**
 * Custom Material 3 Expressive inline video player replacing legacy XML `PlayerView`.
 * Features unified auto-hiding controls, live quality & speed switching, clip timeline markers,
 * double-tap +/-10s seeking, hold-to-2x boost, and seamless handoff to fullscreen.
 */
@Composable
fun CharkleInlineVideoPlayer(
    controller: CharkleVideoPlayerController,
    detachedToFullscreen: Boolean,
    clips: List<VideoClipAnnotationDto>,
    autoRotateEnabled: Boolean,
    onToggleAutoRotate: (Boolean) -> Unit,
    onEnterFullscreen: () -> Unit,
    onCaptureCoverFrame: (() -> Unit)? = null,
    isCapturingCover: Boolean = false,
    canSwitchToEmbed: Boolean = false,
    onSwitchToEmbed: (() -> Unit)? = null,
    onOpenDownloadQualitySheet: (() -> Unit)? = null,
    isLocalVideoBookmark: Boolean = false,
    signInPlatform: String? = null,
    onRequestSignInPlatform: ((String) -> Unit)? = null,
    shutterContent: @Composable () -> Unit = { Box(Modifier.fillMaxSize().background(Color(0xFF0B0C0E))) },
    modifier: Modifier = Modifier
) {
    val scheme = MaterialTheme.colorScheme
    var controlsVisible by remember(controller) { mutableStateOf(true) }
    var interactionNonce by remember(controller) { mutableIntStateOf(0) }
    var activeModalKind by remember(controller) { mutableStateOf<FullscreenDrawerKind?>(null) }
    var seekBurstLabel by remember(controller) { mutableStateOf<String?>(null) }
    var seekBurstToken by remember(controller) { mutableIntStateOf(0) }

    // Event-driven progress sync strictly while playing (zero idle polling)
    LaunchedEffect(controller, controller.isPlaying) {
        controller.syncProgressNow()
        while (controller.isPlaying) {
            controller.syncProgressNow()
            delay(200)
        }
    }

    // Auto-hide controls while playing after 3.5s of inactivity
    LaunchedEffect(controlsVisible, controller.isPlaying, activeModalKind, interactionNonce) {
        if (controlsVisible && controller.isPlaying && activeModalKind == null && !detachedToFullscreen) {
            delay(3500)
            controlsVisible = false
        }
    }

    LaunchedEffect(seekBurstToken) {
        if (seekBurstLabel != null) {
            delay(650)
            seekBurstLabel = null
        }
    }

    BoxWithConstraints(
        modifier = modifier
            .fillMaxSize()
            .background(Color(0xFF0B0C0E))
            .pointerInput(controller, detachedToFullscreen) {
                if (detachedToFullscreen) return@pointerInput
                detectTapGestures(
                    onTap = {
                        controlsVisible = !controlsVisible
                        interactionNonce += 1
                    },
                    onDoubleTap = { offset ->
                        val w = size.width.toFloat().coerceAtLeast(1f)
                        when {
                            offset.x < w * 0.32f -> {
                                controller.seekBy(-10_000L)
                                seekBurstLabel = "后退 10 秒"
                                seekBurstToken += 1
                            }
                            offset.x > w * 0.68f -> {
                                controller.seekBy(10_000L)
                                seekBurstLabel = "快进 10 秒"
                                seekBurstToken += 1
                            }
                            else -> {
                                controller.togglePlayPause()
                                controlsVisible = true
                                interactionNonce += 1
                            }
                        }
                    },
                    onLongPress = {
                        controller.startTempSpeedBoost()
                    },
                    onPress = {
                        tryAwaitRelease()
                        if (controller.isTempSpeedBoosting) {
                            controller.endTempSpeedBoost()
                        }
                    }
                )
            }
    ) {
        // Pure Compose video surface (TextureView inline for crisp rounded clipping & smooth HorizontalPager swipe)
        ContentFrame(
            player = if (detachedToFullscreen) null else controller.player,
            modifier = Modifier.fillMaxSize(),
            surfaceType = SURFACE_TYPE_TEXTURE_VIEW,
            contentScale = controller.contentScaleMode.toComposeContentScale(),
            keepContentOnReset = true,
            shutter = shutterContent
        )

        // Top 2.0x Hold-to-Boost pill
        AnimatedVisibility(
            visible = controller.isTempSpeedBoosting,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier
                .align(Alignment.TopCenter)
                .padding(top = 12.dp)
        ) {
            PlayerHudCapsule(
                icon = Icons.Rounded.FastForward,
                text = "2.0x 倍速快进中"
            )
        }

        // Double-tap seek feedback pill
        AnimatedVisibility(
            visible = seekBurstLabel != null && !controller.isTempSpeedBoosting,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier
                .align(Alignment.Center)
        ) {
            PlayerHudCapsule(
                icon = if (seekBurstLabel?.contains("后退") == true) Icons.Rounded.Replay10 else Icons.Rounded.Forward10,
                text = seekBurstLabel.orEmpty()
            )
        }

        // Buffering / Quality switching indicator
        if ((controller.isBuffering || controller.isSwitchingQuality) && !detachedToFullscreen) {
            Surface(
                shape = CircleShape,
                color = Color(0xCC0D0F14),
                modifier = Modifier
                    .align(Alignment.Center)
                    .border(0.5.dp, Color.White.copy(alpha = 0.2f), CircleShape)
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    FluentSpinner(size = 16.dp, strokeWidth = 2.dp, color = Color.White)
                    Text(
                        text = if (controller.isSwitchingQuality) "正在切换清晰度…" else "正在缓冲…",
                        style = MaterialTheme.typography.labelMedium,
                        color = Color.White
                    )
                }
            }
        }

        // Unified Auto-Hiding M3 Studio Controls
        val showOverlay = !detachedToFullscreen && !controller.isTempSpeedBoosting &&
            (controlsVisible || !controller.isPlaying || controller.isEnded)

        AnimatedVisibility(
            visible = showOverlay,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier.fillMaxSize()
        ) {
            Box(modifier = Modifier.fillMaxSize()) {
                // Top scrim & studio status + utility pills
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .align(Alignment.TopCenter)
                        .background(
                            Brush.verticalGradient(
                                listOf(Color(0xB8000000), Color.Transparent)
                            )
                        )
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    // Tech / resolution status badge
                    val badgeText = listOfNotNull(
                        controller.activeSourceTechBadge,
                        controller.activeResolutionDetail
                    ).joinToString(" ")
                    Surface(
                        shape = CircleShape,
                        color = Color(0xA60E1014),
                        modifier = Modifier.border(0.5.dp, Color.White.copy(alpha = 0.16f), CircleShape)
                    ) {
                        Text(
                            text = badgeText,
                            style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.Medium),
                            color = Color.White.copy(alpha = 0.92f),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp)
                        )
                    }

                    Spacer(Modifier.weight(1f))

                    if (canSwitchToEmbed && onSwitchToEmbed != null) {
                        PlayerPillButton(
                            label = "网页版",
                            icon = Icons.Rounded.SwapHoriz,
                            onClick = {
                                interactionNonce += 1
                                onSwitchToEmbed()
                            }
                        )
                    }

                    if (onCaptureCoverFrame != null) {
                        PlayerPillButton(
                            label = if (isCapturingCover) "截帧中…" else "设封面",
                            icon = Icons.Rounded.PhotoCamera,
                            enabled = !isCapturingCover,
                            onClick = {
                                interactionNonce += 1
                                onCaptureCoverFrame()
                            }
                        )
                    }

                    PlayerCircleIconButton(
                        icon = if (controller.isMuted) {
                            Icons.AutoMirrored.Rounded.VolumeOff
                        } else {
                            Icons.AutoMirrored.Rounded.VolumeUp
                        },
                        contentDescription = if (controller.isMuted) "取消静音" else "静音",
                        sizeDp = 30,
                        iconSizeDp = 16,
                        onClick = {
                            interactionNonce += 1
                            controller.toggleMute()
                        }
                    )

                    PlayerCircleIconButton(
                        icon = Icons.Rounded.Settings,
                        contentDescription = "播放器设置",
                        sizeDp = 30,
                        iconSizeDp = 16,
                        onClick = {
                            interactionNonce += 1
                            activeModalKind = FullscreenDrawerKind.Settings
                        }
                    )
                }

                // Center transport controls (hidden while spinner is showing)
                if (!controller.isBuffering && !controller.isSwitchingQuality) {
                    Row(
                        modifier = Modifier.align(Alignment.Center),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(18.dp)
                    ) {
                        PlayerCircleIconButton(
                            icon = Icons.Rounded.Replay10,
                            contentDescription = "后退10秒",
                            sizeDp = 38,
                            iconSizeDp = 20,
                            onClick = {
                                controller.seekBy(-10_000L)
                                interactionNonce += 1
                            }
                        )
                        Surface(
                            shape = CircleShape,
                            color = Color(0xCC0E1014),
                            modifier = Modifier
                                .size(50.dp)
                                .border(1.dp, Color.White.copy(alpha = 0.28f), CircleShape)
                                .clip(CircleShape)
                                .clickable {
                                    controller.togglePlayPause()
                                    interactionNonce += 1
                                }
                        ) {
                            Box(contentAlignment = Alignment.Center) {
                                Icon(
                                    imageVector = when {
                                        controller.isEnded -> Icons.Rounded.Replay
                                        controller.isPlaying -> Icons.Rounded.Pause
                                        else -> Icons.Rounded.PlayArrow
                                    },
                                    contentDescription = if (controller.isPlaying) "暂停" else "播放",
                                    tint = Color.White,
                                    modifier = Modifier.size(28.dp)
                                )
                            }
                        }
                        PlayerCircleIconButton(
                            icon = Icons.Rounded.Forward10,
                            contentDescription = "快进10秒",
                            sizeDp = 38,
                            iconSizeDp = 20,
                            onClick = {
                                controller.seekBy(10_000L)
                                interactionNonce += 1
                            }
                        )
                    }
                }

                // Bottom scrim: Studio Scrubber + Time + Quality + Speed + Fullscreen
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .align(Alignment.BottomCenter)
                        .background(
                            Brush.verticalGradient(
                                listOf(Color.Transparent, Color(0xD8080A0D))
                            )
                        )
                        .padding(horizontal = 10.dp)
                        .padding(top = 12.dp, bottom = 6.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    CharkleVideoScrubber(
                        positionMs = controller.positionMs,
                        bufferedPositionMs = controller.bufferedPositionMs,
                        durationMs = controller.durationMs,
                        clips = clips,
                        accentColor = scheme.primary,
                        onSeekPreview = { interactionNonce += 1 },
                        onSeekCommit = { targetMs ->
                            controller.seekTo(targetMs)
                            interactionNonce += 1
                        }
                    )

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Text(
                            text = "${formatPlayerTimeMs(controller.positionMs)} / ${formatPlayerTimeMs(controller.durationMs)}",
                            style = MaterialTheme.typography.labelSmall.copy(
                                fontFamily = FontFamily.Monospace,
                                fontWeight = FontWeight.Medium
                            ),
                            color = Color.White.copy(alpha = 0.92f),
                            maxLines = 1
                        )

                        Spacer(Modifier.weight(1f))

                        if (controller.qualityOptions.isNotEmpty() || isLocalVideoBookmark) {
                            PlayerPillButton(
                                label = controller.activeQualityShortBadge,
                                accentHighlight = controller.selectedQualityId != "auto" &&
                                    controller.activeEngineMode != NativeStreamEngineMode.LocalFile,
                                onClick = {
                                    interactionNonce += 1
                                    activeModalKind = FullscreenDrawerKind.Quality
                                }
                            )
                        }

                        PlayerPillButton(
                            label = formatPlayerSpeedLabel(controller.playbackSpeed),
                            accentHighlight = controller.playbackSpeed != 1.0f,
                            onClick = {
                                interactionNonce += 1
                                activeModalKind = FullscreenDrawerKind.Speed
                            }
                        )

                        PlayerCircleIconButton(
                            icon = Icons.Rounded.Fullscreen,
                            contentDescription = "进入全屏",
                            sizeDp = 30,
                            iconSizeDp = 18,
                            onClick = {
                                interactionNonce += 1
                                onEnterFullscreen()
                            }
                        )
                    }
                }
            }
        }
    }

    // Inline M3 Bottom Sheet for Quality / Speed / Quick Settings
    val modalKind = activeModalKind
    if (modalKind != null) {
        val sheetState = rememberBottomSheetState(
            initialValue = SheetValue.Hidden,
            enabledValues = setOf(SheetValue.Hidden, SheetValue.Expanded)
        )
        ModalBottomSheet(
            sheetState = sheetState,
            onDismissRequest = { activeModalKind = null },
            shape = M3Radii.SheetTopShape,
            containerColor = if (LocalCharkleFluentColors.current.isDark) {
                scheme.surfaceContainerLow
            } else {
                scheme.surfaceContainerLowest
            },
            dragHandle = { FluentSheetDragHandle() }
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .navigationBarsPadding()
                    .padding(horizontal = 18.dp)
                    .padding(bottom = 24.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                when (modalKind) {
                    FullscreenDrawerKind.Quality -> {
                        QualityPickerContent(
                            controller = controller,
                            darkSurface = false,
                            isLocalVideoBookmark = isLocalVideoBookmark,
                            signInPlatform = signInPlatform,
                            onSelectQuality = { opt ->
                                controller.selectQuality(opt)
                                activeModalKind = null
                            },
                            onRequestSignIn = { plat ->
                                activeModalKind = null
                                onRequestSignInPlatform?.invoke(plat)
                            },
                            onOpenDownloadQualitySheet = onOpenDownloadQualitySheet?.let { openSheet ->
                                {
                                    activeModalKind = null
                                    openSheet()
                                }
                            }
                        )
                    }

                    FullscreenDrawerKind.Speed -> {
                        SpeedPickerContent(
                            currentSpeed = controller.playbackSpeed,
                            darkSurface = false,
                            onSelectSpeed = { speed ->
                                controller.setSpeed(speed)
                                activeModalKind = null
                            }
                        )
                    }

                    FullscreenDrawerKind.Settings -> {
                        PlayerQuickSettingsContent(
                            controller = controller,
                            autoRotateEnabled = autoRotateEnabled,
                            onToggleAutoRotate = onToggleAutoRotate,
                            canSwitchToEmbed = canSwitchToEmbed,
                            onSwitchToEmbed = onSwitchToEmbed?.let { cb ->
                                {
                                    activeModalKind = null
                                    cb()
                                }
                            },
                            onOpenDownloadQualitySheet = onOpenDownloadQualitySheet?.let { cb ->
                                {
                                    activeModalKind = null
                                    cb()
                                }
                            },
                            darkSurface = false
                        )
                    }

                    FullscreenDrawerKind.ChaptersAndClips -> Unit
                }
            }
        }
    }
}

/**
 * Fullscreen immersive studio cinema player hosted directly inside `AdaptiveRootShell`'s root Window.
 * Adapts cleanly to both landscape and portrait fullscreen videos with full touch gestures,
 * screen lock, cutout-aware bars, and right-hand slide-in panels for quality, speed, chapters/clips,
 * and quick playback settings (including the auto-rotate toggle).
 */
@Composable
fun CharkleFullscreenVideoPlayer(
    payload: NativeFullscreenVideoPayload,
    orientationTarget: FullscreenOrientationTarget,
    onToggleOrientation: () -> Unit,
    onExitFullscreen: () -> Unit,
    modifier: Modifier = Modifier
) {
    val context = LocalContext.current
    val activity = remember(context) { context.findHostActivity() }
    val audioManager = remember(context) {
        context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    }
    val scheme = MaterialTheme.colorScheme
    val controller = payload.controller

    var controlsVisible by remember(payload.sessionKey) { mutableStateOf(true) }
    var isScreenLocked by remember(payload.sessionKey) { mutableStateOf(false) }
    var activeDrawer by remember(payload.sessionKey) { mutableStateOf<FullscreenDrawerKind?>(null) }
    var interactionNonce by remember(payload.sessionKey) { mutableIntStateOf(0) }
    var gestureHud by remember(payload.sessionKey) { mutableStateOf<CinemaGestureHud?>(null) }
    var seekBurstLabel by remember(payload.sessionKey) { mutableStateOf<String?>(null) }
    var seekBurstToken by remember(payload.sessionKey) { mutableIntStateOf(0) }

    val latestControlsVisible by rememberUpdatedState(controlsVisible)
    val latestIsLocked by rememberUpdatedState(isScreenLocked)
    val latestActiveDrawer by rememberUpdatedState(activeDrawer)

    LaunchedEffect(controller, controller.isPlaying) {
        controller.syncProgressNow()
        while (controller.isPlaying) {
            controller.syncProgressNow()
            delay(200)
        }
    }

    LaunchedEffect(controlsVisible, controller.isPlaying, activeDrawer, isScreenLocked, interactionNonce) {
        if (controlsVisible && controller.isPlaying && activeDrawer == null) {
            delay(if (isScreenLocked) 2200 else 3800)
            controlsVisible = false
        }
    }

    LaunchedEffect(seekBurstToken) {
        if (seekBurstLabel != null) {
            delay(700)
            seekBurstLabel = null
        }
    }

    DisposableEffect(controller) {
        onDispose {
            if (controller.isTempSpeedBoosting) {
                controller.endTempSpeedBoost()
            }
        }
    }

    BoxWithConstraints(
        modifier = modifier
            .fillMaxSize()
            .background(Color.Black)
    ) {
        val isLandscapeLayout = maxWidth > maxHeight

        // 1. Hardware-accelerated SurfaceView ContentFrame
        ContentFrame(
            player = controller.player,
            modifier = Modifier.fillMaxSize(),
            surfaceType = SURFACE_TYPE_SURFACE_VIEW,
            contentScale = controller.contentScaleMode.toComposeContentScale(),
            keepContentOnReset = true,
            shutter = { Box(Modifier.fillMaxSize().background(Color.Black)) }
        )

        // 2. Cinema Gesture Layer (tap, double-tap +/-10s, hold 2x, drag seek / brightness / volume)
        Box(
            modifier = Modifier
                .fillMaxSize()
                .pointerInput(controller, activity, audioManager) {
                    detectTapGestures(
                        onTap = {
                            if (latestActiveDrawer != null) {
                                activeDrawer = null
                                interactionNonce += 1
                            } else {
                                controlsVisible = !latestControlsVisible
                                interactionNonce += 1
                            }
                        },
                        onDoubleTap = { offset ->
                            if (latestIsLocked || latestActiveDrawer != null) return@detectTapGestures
                            val w = size.width.toFloat().coerceAtLeast(1f)
                            when {
                                offset.x < w * 0.30f -> {
                                    controller.seekBy(-10_000L)
                                    seekBurstLabel = "后退 10 秒"
                                    seekBurstToken += 1
                                }
                                offset.x > w * 0.70f -> {
                                    controller.seekBy(10_000L)
                                    seekBurstLabel = "快进 10 秒"
                                    seekBurstToken += 1
                                }
                                else -> {
                                    controller.togglePlayPause()
                                    controlsVisible = true
                                    interactionNonce += 1
                                }
                            }
                        },
                        onLongPress = {
                            if (!latestIsLocked && latestActiveDrawer == null) {
                                controller.startTempSpeedBoost()
                            }
                        },
                        onPress = {
                            tryAwaitRelease()
                            if (controller.isTempSpeedBoosting) {
                                controller.endTempSpeedBoost()
                            }
                        }
                    )
                }
                .pointerInput(controller, activity, audioManager) {
                    val touchSlop = viewConfiguration.touchSlop
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        if (latestIsLocked || latestActiveDrawer != null) return@awaitEachGesture

                        val startX = down.position.x
                        val startY = down.position.y
                        val widthF = size.width.toFloat().coerceAtLeast(1f)
                        val heightF = size.height.toFloat().coerceAtLeast(1f)
                        // Ignore extreme top/bottom edge swipes reserved for system gesture bars
                        if (startY < heightF * 0.08f || startY > heightF * 0.92f) {
                            return@awaitEachGesture
                        }

                        var gesture = ActiveCinemaGesture.None
                        var seekStartMs = controller.positionMs
                        var pendingSeekMs = seekStartMs
                        var startBrightness = activity?.window?.attributes?.screenBrightness
                            ?.takeIf { it >= 0f }
                            ?: 0.5f
                        val maxVol = audioManager?.getStreamMaxVolume(AudioManager.STREAM_MUSIC)?.coerceAtLeast(1) ?: 15
                        var startVolumeFrac = audioManager?.let {
                            it.getStreamVolume(AudioManager.STREAM_MUSIC).toFloat() / maxVol.toFloat()
                        } ?: 0.5f

                        while (true) {
                            val event = awaitPointerEvent()
                            val change = event.changes.firstOrNull { it.id == down.id } ?: break
                            if (!change.pressed) {
                                if (gesture == ActiveCinemaGesture.Seek) {
                                    controller.seekTo(pendingSeekMs)
                                }
                                gestureHud = null
                                break
                            }
                            val dx = change.position.x - startX
                            val dy = change.position.y - startY

                            if (gesture == ActiveCinemaGesture.None) {
                                if (abs(dx) > touchSlop * 1.4f && abs(dx) > abs(dy) * 1.25f) {
                                    if (controller.durationMs > 0L) {
                                        gesture = ActiveCinemaGesture.Seek
                                        seekStartMs = controller.positionMs
                                        pendingSeekMs = seekStartMs
                                    }
                                } else if (abs(dy) > touchSlop * 1.4f && abs(dy) > abs(dx) * 1.25f) {
                                    gesture = if (startX < widthF * 0.5f) {
                                        ActiveCinemaGesture.Brightness
                                    } else {
                                        ActiveCinemaGesture.Volume
                                    }
                                }
                            }

                            when (gesture) {
                                ActiveCinemaGesture.Seek -> {
                                    change.consume()
                                    val spanMs = controller.durationMs.coerceIn(30_000L, 180_000L)
                                    val deltaMs = ((dx / widthF) * spanMs).roundToLong()
                                    pendingSeekMs = (seekStartMs + deltaMs).coerceIn(0L, controller.durationMs)
                                    val deltaSec = ((pendingSeekMs - seekStartMs) / 1000L)
                                    val deltaText = if (deltaSec >= 0) "+${deltaSec}s" else "${deltaSec}s"
                                    val frac = if (controller.durationMs > 0L) {
                                        (pendingSeekMs.toFloat() / controller.durationMs.toFloat()).coerceIn(0f, 1f)
                                    } else {
                                        0f
                                    }
                                    gestureHud = CinemaGestureHud(
                                        kind = ActiveCinemaGesture.Seek,
                                        label = "${formatPlayerTimeMs(pendingSeekMs)} / ${formatPlayerTimeMs(controller.durationMs)}",
                                        secondaryLabel = deltaText,
                                        fraction = frac
                                    )
                                }

                                ActiveCinemaGesture.Brightness -> {
                                    change.consume()
                                    val next = (startBrightness - (dy / (heightF * 0.65f))).coerceIn(0.02f, 1.0f)
                                    activity?.window?.let { win ->
                                        val lp = win.attributes
                                        lp.screenBrightness = next
                                        win.attributes = lp
                                    }
                                    gestureHud = CinemaGestureHud(
                                        kind = ActiveCinemaGesture.Brightness,
                                        label = "亮度 ${(next * 100f).roundToInt()}%",
                                        fraction = next
                                    )
                                }

                                ActiveCinemaGesture.Volume -> {
                                    change.consume()
                                    val next = (startVolumeFrac - (dy / (heightF * 0.65f))).coerceIn(0f, 1f)
                                    val targetVol = (next * maxVol).roundToInt().coerceIn(0, maxVol)
                                    audioManager?.setStreamVolume(AudioManager.STREAM_MUSIC, targetVol, 0)
                                    gestureHud = CinemaGestureHud(
                                        kind = ActiveCinemaGesture.Volume,
                                        label = if (targetVol == 0) "静音" else "音量 ${(next * 100f).roundToInt()}%",
                                        fraction = next
                                    )
                                }

                                ActiveCinemaGesture.None -> Unit
                            }
                        }
                    }
                }
        )

        // 3. Center HUD indicators (Temp 2x Boost / Seek / Brightness / Volume / Buffering)
        AnimatedVisibility(
            visible = controller.isTempSpeedBoosting,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier
                .align(Alignment.TopCenter)
                .displayCutoutPadding()
                .padding(top = 18.dp)
        ) {
            PlayerHudCapsule(
                icon = Icons.Rounded.FastForward,
                text = "2.0x 倍速快进中"
            )
        }

        val activeHud = gestureHud
        if (activeHud != null) {
            Surface(
                shape = M3Radii.MediumShape,
                color = Color(0xD90E1015),
                modifier = Modifier
                    .align(Alignment.Center)
                    .border(0.5.dp, Color.White.copy(alpha = 0.2f), M3Radii.MediumShape)
            ) {
                Column(
                    modifier = Modifier
                        .widthIn(min = 164.dp)
                        .padding(horizontal = 18.dp, vertical = 14.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    val hudIcon = when (activeHud.kind) {
                        ActiveCinemaGesture.Brightness -> Icons.Rounded.Brightness6
                        ActiveCinemaGesture.Volume -> if (activeHud.fraction <= 0.01f) {
                            Icons.AutoMirrored.Rounded.VolumeOff
                        } else {
                            Icons.AutoMirrored.Rounded.VolumeUp
                        }
                        ActiveCinemaGesture.Seek -> Icons.Rounded.FastForward
                        ActiveCinemaGesture.None -> Icons.Rounded.PlayArrow
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            imageVector = hudIcon,
                            contentDescription = null,
                            tint = Color.White,
                            modifier = Modifier.size(20.dp)
                        )
                        Text(
                            text = activeHud.label,
                            style = MaterialTheme.typography.titleSmall.copy(
                                fontFamily = if (activeHud.kind == ActiveCinemaGesture.Seek) FontFamily.Monospace else FontFamily.Default,
                                fontWeight = FontWeight.SemiBold
                            ),
                            color = Color.White
                        )
                    }
                    if (!activeHud.secondaryLabel.isNullOrBlank()) {
                        Text(
                            text = activeHud.secondaryLabel,
                            style = MaterialTheme.typography.labelMedium.copy(fontFamily = FontFamily.Monospace),
                            color = scheme.primary
                        )
                    }
                    Box(
                        modifier = Modifier
                            .width(132.dp)
                            .height(4.dp)
                            .clip(CircleShape)
                            .background(Color.White.copy(alpha = 0.22f))
                    ) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth(activeHud.fraction.coerceIn(0f, 1f))
                                .fillMaxHeight()
                                .clip(CircleShape)
                                .background(scheme.primary)
                        )
                    }
                }
            }
        } else if (seekBurstLabel != null && !controller.isTempSpeedBoosting) {
            PlayerHudCapsule(
                icon = if (seekBurstLabel?.contains("后退") == true) Icons.Rounded.Replay10 else Icons.Rounded.Forward10,
                text = seekBurstLabel.orEmpty(),
                modifier = Modifier.align(Alignment.Center)
            )
        } else if (controller.isBuffering || controller.isSwitchingQuality) {
            Surface(
                shape = CircleShape,
                color = Color(0xCC0D0F14),
                modifier = Modifier
                    .align(Alignment.Center)
                    .border(0.5.dp, Color.White.copy(alpha = 0.2f), CircleShape)
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    FluentSpinner(size = 18.dp, strokeWidth = 2.dp, color = Color.White)
                    Text(
                        text = if (controller.isSwitchingQuality) "正在切换清晰度…" else "正在缓冲…",
                        style = MaterialTheme.typography.labelLarge,
                        color = Color.White
                    )
                }
            }
        }

        // 4. Screen Lock Toggle Pill (left edge, stays accessible even when locked)
        AnimatedVisibility(
            visible = controlsVisible && activeDrawer == null && !controller.isTempSpeedBoosting,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier
                .align(Alignment.CenterStart)
                .displayCutoutPadding()
                .padding(start = 16.dp)
        ) {
            Surface(
                shape = CircleShape,
                color = if (isScreenLocked) scheme.primary else Color(0xAA101218),
                modifier = Modifier
                    .size(42.dp)
                    .border(0.75.dp, Color.White.copy(alpha = 0.24f), CircleShape)
                    .clip(CircleShape)
                    .clickable {
                        isScreenLocked = !isScreenLocked
                        interactionNonce += 1
                    }
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        imageVector = if (isScreenLocked) Icons.Rounded.Lock else Icons.Rounded.LockOpen,
                        contentDescription = if (isScreenLocked) "解锁屏幕" else "锁定屏幕防误触",
                        tint = Color.White,
                        modifier = Modifier.size(20.dp)
                    )
                }
            }
        }

        // 5. Fullscreen Top & Bottom Studio Controls (hidden when locked or side drawer open)
        val showCinemaChrome = controlsVisible && !isScreenLocked && activeDrawer == null && !controller.isTempSpeedBoosting
        AnimatedVisibility(
            visible = showCinemaChrome,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier.fillMaxSize()
        ) {
            Box(modifier = Modifier.fillMaxSize()) {
                // Top Bar
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .align(Alignment.TopCenter)
                        .background(
                            Brush.verticalGradient(
                                listOf(Color(0xD8000000), Color.Transparent)
                            )
                        )
                        .displayCutoutPadding()
                        .padding(horizontal = 14.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    PlayerCircleIconButton(
                        icon = Icons.AutoMirrored.Rounded.ArrowBack,
                        contentDescription = "退出全屏",
                        sizeDp = 38,
                        iconSizeDp = 21,
                        onClick = onExitFullscreen
                    )

                    Column(
                        modifier = Modifier.weight(1f),
                        verticalArrangement = Arrangement.spacedBy(2.dp)
                    ) {
                        Text(
                            text = payload.title.ifBlank { "视频播放" },
                            style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                            color = Color.White,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        val meta = listOfNotNull(
                            payload.subtitleBadge,
                            controller.activeSourceTechBadge,
                            controller.activeResolutionDetail
                        ).joinToString("  ")
                        if (meta.isNotBlank()) {
                            Text(
                                text = meta,
                                style = MaterialTheme.typography.labelSmall,
                                color = Color.White.copy(alpha = 0.72f),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }

                    if (payload.onCaptureCoverFrame != null) {
                        PlayerPillButton(
                            label = if (payload.isCapturingCover) "截帧中…" else "设封面",
                            icon = Icons.Rounded.PhotoCamera,
                            enabled = !payload.isCapturingCover,
                            onClick = {
                                interactionNonce += 1
                                payload.onCaptureCoverFrame.invoke()
                            }
                        )
                    }

                    if (isLandscapeLayout) {
                        PlayerPillButton(
                            label = controller.contentScaleMode.label,
                            icon = Icons.Rounded.AspectRatio,
                            onClick = {
                                controller.cycleContentScaleMode()
                                interactionNonce += 1
                            }
                        )
                    }

                    PlayerCircleIconButton(
                        icon = Icons.Rounded.ScreenRotation,
                        contentDescription = if (orientationTarget == FullscreenOrientationTarget.Landscape) "切为竖屏" else "切为横屏",
                        sizeDp = 36,
                        iconSizeDp = 18,
                        onClick = {
                            onToggleOrientation()
                            interactionNonce += 1
                        }
                    )

                    PlayerCircleIconButton(
                        icon = if (controller.isMuted) {
                            Icons.AutoMirrored.Rounded.VolumeOff
                        } else {
                            Icons.AutoMirrored.Rounded.VolumeUp
                        },
                        contentDescription = if (controller.isMuted) "取消静音" else "静音",
                        sizeDp = 36,
                        iconSizeDp = 18,
                        onClick = {
                            interactionNonce += 1
                            controller.toggleMute()
                        }
                    )

                    PlayerCircleIconButton(
                        icon = Icons.Rounded.Settings,
                        contentDescription = "播放器设置",
                        sizeDp = 36,
                        iconSizeDp = 18,
                        onClick = {
                            activeDrawer = FullscreenDrawerKind.Settings
                            interactionNonce += 1
                        }
                    )
                }

                // Bottom Bar
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .align(Alignment.BottomCenter)
                        .background(
                            Brush.verticalGradient(
                                listOf(Color.Transparent, Color(0xE005070A))
                            )
                        )
                        .displayCutoutPadding()
                        .padding(horizontal = 18.dp)
                        .padding(top = 18.dp, bottom = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    CharkleVideoScrubber(
                        positionMs = controller.positionMs,
                        bufferedPositionMs = controller.bufferedPositionMs,
                        durationMs = controller.durationMs,
                        clips = payload.clips,
                        accentColor = scheme.primary,
                        largeTouchTarget = true,
                        onSeekPreview = { interactionNonce += 1 },
                        onSeekCommit = { targetMs ->
                            controller.seekTo(targetMs)
                            interactionNonce += 1
                        }
                    )

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        PlayerCircleIconButton(
                            icon = when {
                                controller.isEnded -> Icons.Rounded.Replay
                                controller.isPlaying -> Icons.Rounded.Pause
                                else -> Icons.Rounded.PlayArrow
                            },
                            contentDescription = if (controller.isPlaying) "暂停" else "播放",
                            sizeDp = 38,
                            iconSizeDp = 22,
                            onClick = {
                                controller.togglePlayPause()
                                interactionNonce += 1
                            }
                        )

                        if (isLandscapeLayout) {
                            PlayerCircleIconButton(
                                icon = Icons.Rounded.Replay10,
                                contentDescription = "后退10秒",
                                sizeDp = 34,
                                iconSizeDp = 19,
                                onClick = {
                                    controller.seekBy(-10_000L)
                                    interactionNonce += 1
                                }
                            )
                            PlayerCircleIconButton(
                                icon = Icons.Rounded.Forward10,
                                contentDescription = "快进10秒",
                                sizeDp = 34,
                                iconSizeDp = 19,
                                onClick = {
                                    controller.seekBy(10_000L)
                                    interactionNonce += 1
                                }
                            )
                        }

                        Text(
                            text = "${formatPlayerTimeMs(controller.positionMs)} / ${formatPlayerTimeMs(controller.durationMs)}",
                            style = MaterialTheme.typography.labelMedium.copy(
                                fontFamily = FontFamily.Monospace,
                                fontWeight = FontWeight.Medium
                            ),
                            color = Color.White.copy(alpha = 0.94f),
                            maxLines = 1
                        )

                        Spacer(Modifier.weight(1f))

                        if (payload.chapters.isNotEmpty() || payload.clips.isNotEmpty()) {
                            PlayerPillButton(
                                label = if (payload.clips.isNotEmpty() && payload.chapters.isEmpty()) {
                                    "片段 ${payload.clips.size}"
                                } else {
                                    "章节与片段"
                                },
                                icon = if (payload.clips.isNotEmpty() && payload.chapters.isEmpty()) {
                                    Icons.Rounded.ContentCut
                                } else {
                                    Icons.AutoMirrored.Rounded.List
                                },
                                onClick = {
                                    activeDrawer = FullscreenDrawerKind.ChaptersAndClips
                                    interactionNonce += 1
                                }
                            )
                        }

                        if (controller.qualityOptions.isNotEmpty() || payload.isLocalVideoBookmark) {
                            PlayerPillButton(
                                label = controller.activeQualityShortBadge,
                                icon = Icons.Rounded.HighQuality,
                                accentHighlight = controller.selectedQualityId != "auto" &&
                                    controller.activeEngineMode != NativeStreamEngineMode.LocalFile,
                                onClick = {
                                    activeDrawer = FullscreenDrawerKind.Quality
                                    interactionNonce += 1
                                }
                            )
                        }

                        PlayerPillButton(
                            label = formatPlayerSpeedLabel(controller.playbackSpeed),
                            icon = if (isLandscapeLayout) Icons.Rounded.Speed else null,
                            accentHighlight = controller.playbackSpeed != 1.0f,
                            onClick = {
                                activeDrawer = FullscreenDrawerKind.Speed
                                interactionNonce += 1
                            }
                        )

                        PlayerCircleIconButton(
                            icon = Icons.Rounded.FullscreenExit,
                            contentDescription = "退出全屏",
                            sizeDp = 36,
                            iconSizeDp = 20,
                            onClick = onExitFullscreen
                        )
                    }
                }
            }
        }

        // 6. Translucent Side Drawer (Landscape) / Bottom Overlay Drawer (Portrait)
        AnimatedVisibility(
            visible = activeDrawer != null,
            enter = slideInHorizontally { it } + fadeIn(),
            exit = slideOutHorizontally { it } + fadeOut(),
            modifier = Modifier.align(if (isLandscapeLayout) Alignment.CenterEnd else Alignment.BottomCenter)
        ) {
            val currentDrawer = activeDrawer
            if (currentDrawer != null) {
                Surface(
                    shape = if (isLandscapeLayout) {
                        RoundedCornerShape(topStart = 24.dp, bottomStart = 24.dp)
                    } else {
                        RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp)
                    },
                    color = Color(0xEB13151B),
                    modifier = Modifier
                        .then(
                            if (isLandscapeLayout) {
                                Modifier
                                    .fillMaxHeight()
                                    .width(320.dp)
                            } else {
                                Modifier
                                    .fillMaxWidth()
                                    .height(380.dp)
                            }
                        )
                        .border(
                            width = 0.75.dp,
                            color = Color.White.copy(alpha = 0.14f),
                            shape = if (isLandscapeLayout) {
                                RoundedCornerShape(topStart = 24.dp, bottomStart = 24.dp)
                            } else {
                                RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp)
                            }
                        )
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .displayCutoutPadding()
                            .padding(horizontal = 18.dp, vertical = 16.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Text(
                                text = when (currentDrawer) {
                                    FullscreenDrawerKind.Quality -> "选择清晰度"
                                    FullscreenDrawerKind.Speed -> "播放倍速"
                                    FullscreenDrawerKind.ChaptersAndClips -> "章节与片段标注"
                                    FullscreenDrawerKind.Settings -> "播放器设置"
                                },
                                style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                                color = Color.White
                            )
                            IconButton(
                                onClick = { activeDrawer = null },
                                modifier = Modifier.size(34.dp)
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.Close,
                                    contentDescription = "关闭面板",
                                    tint = Color.White.copy(alpha = 0.8f),
                                    modifier = Modifier.size(19.dp)
                                )
                            }
                        }

                        Column(
                            modifier = Modifier
                                .weight(1f)
                                .fillMaxWidth()
                                .verticalScroll(rememberScrollState()),
                            verticalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            when (currentDrawer) {
                                FullscreenDrawerKind.Quality -> {
                                    QualityPickerContent(
                                        controller = controller,
                                        darkSurface = true,
                                        isLocalVideoBookmark = payload.isLocalVideoBookmark,
                                        signInPlatform = payload.signInPlatform,
                                        onSelectQuality = { opt ->
                                            controller.selectQuality(opt)
                                            activeDrawer = null
                                        },
                                        onRequestSignIn = { plat ->
                                            activeDrawer = null
                                            onExitFullscreen()
                                            payload.onRequestSignInPlatform?.invoke(plat)
                                        },
                                        onOpenDownloadQualitySheet = payload.onOpenDownloadQualitySheet?.let { cb ->
                                            {
                                                activeDrawer = null
                                                onExitFullscreen()
                                                cb()
                                            }
                                        }
                                    )
                                }

                                FullscreenDrawerKind.Speed -> {
                                    SpeedPickerContent(
                                        currentSpeed = controller.playbackSpeed,
                                        darkSurface = true,
                                        onSelectSpeed = { speed ->
                                            controller.setSpeed(speed)
                                            activeDrawer = null
                                        }
                                    )
                                }

                                FullscreenDrawerKind.ChaptersAndClips -> {
                                    ChaptersAndClipsDrawerContent(
                                        chapters = payload.chapters,
                                        clips = payload.clips,
                                        onSeekToSeconds = { sec ->
                                            controller.seekTo((sec * 1000.0).roundToLong().coerceAtLeast(0L))
                                            controller.play()
                                            activeDrawer = null
                                        },
                                        onPlayClip = { clip, loop ->
                                            if (payload.onPlayClip != null) {
                                                payload.onPlayClip.invoke(clip, loop)
                                            } else {
                                                controller.seekTo((clip.startSeconds * 1000.0).roundToLong().coerceAtLeast(0L))
                                                controller.play()
                                            }
                                            activeDrawer = null
                                        }
                                    )
                                }

                                FullscreenDrawerKind.Settings -> {
                                    PlayerQuickSettingsContent(
                                        controller = controller,
                                        autoRotateEnabled = payload.autoRotateEnabled,
                                        onToggleAutoRotate = payload.onToggleAutoRotate,
                                        canSwitchToEmbed = payload.canSwitchToEmbed,
                                        onSwitchToEmbed = payload.onSwitchToEmbed?.let { cb ->
                                            {
                                                activeDrawer = null
                                                onExitFullscreen()
                                                cb()
                                            }
                                        },
                                        onOpenDownloadQualitySheet = payload.onOpenDownloadQualitySheet?.let { cb ->
                                            {
                                                activeDrawer = null
                                                onExitFullscreen()
                                                cb()
                                            }
                                        },
                                        darkSurface = true
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun QualityPickerContent(
    controller: CharkleVideoPlayerController,
    darkSurface: Boolean,
    isLocalVideoBookmark: Boolean,
    signInPlatform: String?,
    onSelectQuality: (PlayerQualityOption) -> Unit,
    onRequestSignIn: (String) -> Unit,
    onOpenDownloadQualitySheet: (() -> Unit)?
) {
    val scheme = MaterialTheme.colorScheme
    val textPrimary = if (darkSurface) Color.White else scheme.onSurface
    val textSecondary = if (darkSurface) Color.White.copy(alpha = 0.68f) else scheme.onSurfaceVariant
    val rowBg = if (darkSurface) Color.White.copy(alpha = 0.06f) else scheme.surfaceContainerLow
    val rowSelectedBg = scheme.primary.copy(alpha = if (darkSurface) 0.24f else 0.14f)
    val rowBorder = if (darkSurface) Color.White.copy(alpha = 0.12f) else scheme.outlineVariant

    if (!darkSurface) {
        Text(
            text = "选择播放清晰度",
            style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
            color = textPrimary
        )
    }

    if (controller.qualityOptions.isEmpty()) {
        Text(
            text = "当前视频仅提供默认清晰度流",
            style = MaterialTheme.typography.bodySmall,
            color = textSecondary
        )
    } else {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            controller.qualityOptions.forEach { opt ->
                val isSelected = opt.id == controller.selectedQualityId && opt.kind != PlayerQualityKind.Locked
                val canSignInUnlock = opt.kind == PlayerQualityKind.Locked &&
                    opt.requiresLogin &&
                    (signInPlatform.equals("bilibili", ignoreCase = true) ||
                        signInPlatform.equals("douyin", ignoreCase = true))

                val metaLine = buildList {
                    if (opt.kind == PlayerQualityKind.Auto && controller.activeRenderedHeight > 0) {
                        add("当前 ${shortResolutionLabel(controller.activeRenderedHeight, controller.activeRenderedFps.takeIf { it > 0 })}")
                    }
                    opt.codec?.takeIf { it.isNotBlank() }?.let { add(it) }
                    opt.fps?.takeIf { it >= 48 }?.let { add("${it}fps") }
                    formatBitrateCompact(opt.bitrate)?.let { add(it) }
                    if (opt.kind == PlayerQualityKind.Locked) {
                        if (opt.requiresLogin) add("登录后即可在线观看")
                        else if (opt.requiresVip) add("需要平台大会员权限")
                    }
                }.joinToString("  ")

                Surface(
                    shape = M3Radii.MediumShape,
                    color = if (isSelected) rowSelectedBg else rowBg,
                    modifier = Modifier
                        .fillMaxWidth()
                        .border(
                            width = if (isSelected) 1.25.dp else 0.5.dp,
                            color = if (isSelected) scheme.primary else rowBorder,
                            shape = M3Radii.MediumShape
                        )
                        .clip(M3Radii.MediumShape)
                        .clickable(enabled = opt.kind != PlayerQualityKind.Locked || canSignInUnlock) {
                            if (canSignInUnlock && signInPlatform != null) {
                                onRequestSignIn(signInPlatform.lowercase(Locale.ROOT))
                            } else if (opt.kind != PlayerQualityKind.Locked) {
                                onSelectQuality(opt)
                            }
                        }
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(2.dp)
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                Text(
                                    text = opt.label,
                                    style = MaterialTheme.typography.bodyMedium.copy(
                                        fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium
                                    ),
                                    color = if (isSelected) {
                                        if (darkSurface) Color.White else scheme.primary
                                    } else {
                                        textPrimary
                                    }
                                )
                                if (!opt.badge.isNullOrBlank()) {
                                    val badgeColor = when {
                                        opt.requiresVip -> Color(0xFFD97706)
                                        opt.requiresLogin -> Color(0xFFEAB308)
                                        else -> scheme.primary
                                    }
                                    Surface(
                                        shape = CircleShape,
                                        color = badgeColor.copy(alpha = if (darkSurface) 0.24f else 0.14f)
                                    ) {
                                        Text(
                                            text = opt.badge,
                                            style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.SemiBold),
                                            color = if (darkSurface && badgeColor == scheme.primary) Color(0xFF93B7FF) else badgeColor,
                                            modifier = Modifier.padding(horizontal = 7.dp, vertical = 1.5.dp)
                                        )
                                    }
                                }
                            }
                            if (metaLine.isNotBlank()) {
                                Text(
                                    text = metaLine,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = textSecondary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                        }

                        when {
                            isSelected -> Icon(
                                imageVector = Icons.Rounded.Check,
                                contentDescription = "已选中",
                                tint = if (darkSurface) Color(0xFF7FA8FF) else scheme.primary,
                                modifier = Modifier.size(19.dp)
                            )
                            opt.kind == PlayerQualityKind.Locked -> Icon(
                                imageVector = Icons.Rounded.Lock,
                                contentDescription = "受限清晰度",
                                tint = if (canSignInUnlock) Color(0xFFEAB308) else textSecondary,
                                modifier = Modifier.size(17.dp)
                            )
                        }
                    }
                }
            }
        }
    }

    if (isLocalVideoBookmark && onOpenDownloadQualitySheet != null) {
        Surface(
            shape = M3Radii.MediumShape,
            color = rowBg,
            modifier = Modifier
                .fillMaxWidth()
                .border(0.5.dp, rowBorder, M3Radii.MediumShape)
                .clip(M3Radii.MediumShape)
                .clickable(onClick = onOpenDownloadQualitySheet)
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.Tune,
                    contentDescription = null,
                    tint = if (darkSurface) Color(0xFF7FA8FF) else scheme.primary,
                    modifier = Modifier.size(18.dp)
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "切换离线分辨率 / 重新下载",
                        style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                        color = textPrimary
                    )
                    Text(
                        text = "当前正在播放本地已缓存原片，可选择其他清晰度重新下载",
                        style = MaterialTheme.typography.labelSmall,
                        color = textSecondary
                    )
                }
            }
        }
    }
}

@Composable
private fun SpeedPickerContent(
    currentSpeed: Float,
    darkSurface: Boolean,
    onSelectSpeed: (Float) -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    val textPrimary = if (darkSurface) Color.White else scheme.onSurface
    val rowBg = if (darkSurface) Color.White.copy(alpha = 0.06f) else scheme.surfaceContainerLow
    val rowSelectedBg = scheme.primary.copy(alpha = if (darkSurface) 0.24f else 0.14f)
    val rowBorder = if (darkSurface) Color.White.copy(alpha = 0.12f) else scheme.outlineVariant

    if (!darkSurface) {
        Text(
            text = "播放倍速",
            style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
            color = textPrimary
        )
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        PLAYBACK_SPEED_PRESETS.forEach { speed ->
            val selected = abs(currentSpeed - speed) < 0.01f
            val label = if (speed == 1.0f) "1.0x 正常速度" else "${formatSpeedPlain(speed)}"
            Surface(
                shape = M3Radii.MediumShape,
                color = if (selected) rowSelectedBg else rowBg,
                modifier = Modifier
                    .fillMaxWidth()
                    .border(
                        width = if (selected) 1.25.dp else 0.5.dp,
                        color = if (selected) scheme.primary else rowBorder,
                        shape = M3Radii.MediumShape
                    )
                    .clip(M3Radii.MediumShape)
                    .clickable { onSelectSpeed(speed) }
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text(
                        text = label,
                        style = MaterialTheme.typography.bodyMedium.copy(
                            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium
                        ),
                        color = if (selected) {
                            if (darkSurface) Color.White else scheme.primary
                        } else {
                            textPrimary
                        }
                    )
                    if (selected) {
                        Icon(
                            imageVector = Icons.Rounded.Check,
                            contentDescription = "已选中",
                            tint = if (darkSurface) Color(0xFF7FA8FF) else scheme.primary,
                            modifier = Modifier.size(18.dp)
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ChaptersAndClipsDrawerContent(
    chapters: List<VideoChapterItem>,
    clips: List<VideoClipAnnotationDto>,
    onSeekToSeconds: (Double) -> Unit,
    onPlayClip: (VideoClipAnnotationDto, Boolean) -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    if (chapters.isNotEmpty()) {
        Text(
            text = "视频章节 (${chapters.size})",
            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
            color = Color.White.copy(alpha = 0.7f)
        )
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            chapters.forEach { ch ->
                Surface(
                    shape = M3Radii.SmallShape,
                    color = Color.White.copy(alpha = 0.06f),
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(M3Radii.SmallShape)
                        .clickable { onSeekToSeconds(ch.startSeconds) }
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 10.dp, vertical = 9.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Surface(
                            shape = RoundedCornerShape(6.dp),
                            color = scheme.primary.copy(alpha = 0.25f)
                        ) {
                            Text(
                                text = ch.timestampText,
                                style = MaterialTheme.typography.labelSmall.copy(
                                    fontFamily = FontFamily.Monospace,
                                    fontWeight = FontWeight.SemiBold
                                ),
                                color = Color(0xFF93B7FF),
                                modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
                            )
                        }
                        Text(
                            text = ch.label,
                            style = MaterialTheme.typography.bodySmall,
                            color = Color.White.copy(alpha = 0.92f),
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
            }
        }
    }

    if (clips.isNotEmpty()) {
        Spacer(Modifier.height(4.dp))
        Text(
            text = "片段标注 (${clips.size})",
            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
            color = Color.White.copy(alpha = 0.7f)
        )
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            clips.forEach { clip ->
                val markerColor = parseHexColor(sanitizeClipColorHex(clip.colorHex)) ?: scheme.primary
                val rangeText = "${formatVideoTimestamp(clip.startSeconds)} - ${formatVideoTimestamp(clip.endSeconds)}"
                Surface(
                    shape = M3Radii.SmallShape,
                    color = Color.White.copy(alpha = 0.06f),
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(M3Radii.SmallShape)
                        .clickable { onPlayClip(clip, false) }
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 10.dp, vertical = 9.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .width(3.5.dp)
                                .height(30.dp)
                                .clip(CircleShape)
                                .background(markerColor)
                        )
                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(2.dp)
                        ) {
                            Text(
                                text = rangeText,
                                style = MaterialTheme.typography.labelSmall.copy(
                                    fontFamily = FontFamily.Monospace,
                                    fontWeight = FontWeight.SemiBold
                                ),
                                color = markerColor
                            )
                            Text(
                                text = clip.title?.takeIf { it.isNotBlank() }
                                    ?: clip.note.takeIf { it.isNotBlank() }
                                    ?: "标记片段",
                                style = MaterialTheme.typography.bodySmall,
                                color = Color.White.copy(alpha = 0.92f),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        IconButton(
                            onClick = { onPlayClip(clip, true) },
                            modifier = Modifier.size(30.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Repeat,
                                contentDescription = "循环播放该片段",
                                tint = Color.White.copy(alpha = 0.8f),
                                modifier = Modifier.size(16.dp)
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PlayerQuickSettingsContent(
    controller: CharkleVideoPlayerController,
    autoRotateEnabled: Boolean,
    onToggleAutoRotate: (Boolean) -> Unit,
    canSwitchToEmbed: Boolean,
    onSwitchToEmbed: (() -> Unit)?,
    onOpenDownloadQualitySheet: (() -> Unit)?,
    darkSurface: Boolean
) {
    val scheme = MaterialTheme.colorScheme
    val textPrimary = if (darkSurface) Color.White else scheme.onSurface
    val textSecondary = if (darkSurface) Color.White.copy(alpha = 0.68f) else scheme.onSurfaceVariant
    val rowBg = if (darkSurface) Color.White.copy(alpha = 0.06f) else scheme.surfaceContainerLow
    val rowBorder = if (darkSurface) Color.White.copy(alpha = 0.12f) else scheme.outlineVariant

    if (!darkSurface) {
        Text(
            text = "播放器设置",
            style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
            color = textPrimary
        )
    }

    // Auto-rotate fullscreen toggle
    Surface(
        shape = M3Radii.MediumShape,
        color = rowBg,
        modifier = Modifier
            .fillMaxWidth()
            .border(0.5.dp, rowBorder, M3Radii.MediumShape)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Icon(
                imageVector = Icons.Rounded.ScreenRotation,
                contentDescription = null,
                tint = if (darkSurface) Color(0xFF7FA8FF) else scheme.primary,
                modifier = Modifier.size(20.dp)
            )
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp)
            ) {
                Text(
                    text = "横握手机自动切换全屏",
                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                    color = textPrimary
                )
                Text(
                    text = "横持自动进入全屏，竖持自动退出（遵循系统自动旋转）",
                    style = MaterialTheme.typography.labelSmall,
                    color = textSecondary
                )
            }
            FluentToggleSwitch(
                checked = autoRotateEnabled,
                onCheckedChange = onToggleAutoRotate
            )
        }
    }

    // Video Fill / Aspect Mode Selector
    Surface(
        shape = M3Radii.MediumShape,
        color = rowBg,
        modifier = Modifier
            .fillMaxWidth()
            .border(0.5.dp, rowBorder, M3Radii.MediumShape)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.AspectRatio,
                    contentDescription = null,
                    tint = if (darkSurface) Color(0xFF7FA8FF) else scheme.primary,
                    modifier = Modifier.size(18.dp)
                )
                Text(
                    text = "画面填充模式",
                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                    color = textPrimary
                )
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                VideoContentScaleMode.entries.forEach { mode ->
                    val selected = controller.contentScaleMode == mode
                    Surface(
                        shape = CircleShape,
                        color = if (selected) scheme.primary else Color.Transparent,
                        modifier = Modifier
                            .weight(1f)
                            .border(
                                width = if (selected) 0.dp else 0.75.dp,
                                color = if (selected) Color.Transparent else rowBorder,
                                shape = CircleShape
                            )
                            .clip(CircleShape)
                            .clickable { controller.setContentScale(mode) }
                    ) {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier.padding(vertical = 8.dp)
                        ) {
                            Text(
                                text = mode.label,
                                style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.Medium),
                                color = if (selected) Color.White else textPrimary,
                                maxLines = 1
                            )
                        }
                    }
                }
            }
        }
    }

    if (canSwitchToEmbed && onSwitchToEmbed != null) {
        Surface(
            shape = M3Radii.MediumShape,
            color = rowBg,
            modifier = Modifier
                .fillMaxWidth()
                .border(0.5.dp, rowBorder, M3Radii.MediumShape)
                .clip(M3Radii.MediumShape)
                .clickable(onClick = onSwitchToEmbed)
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.SwapHoriz,
                    contentDescription = null,
                    tint = textSecondary,
                    modifier = Modifier.size(18.dp)
                )
                Text(
                    text = "切换至平台网页播放器",
                    style = MaterialTheme.typography.bodyMedium,
                    color = textPrimary
                )
            }
        }
    }

    if (onOpenDownloadQualitySheet != null) {
        Surface(
            shape = M3Radii.MediumShape,
            color = rowBg,
            modifier = Modifier
                .fillMaxWidth()
                .border(0.5.dp, rowBorder, M3Radii.MediumShape)
                .clip(M3Radii.MediumShape)
                .clickable(onClick = onOpenDownloadQualitySheet)
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.Tune,
                    contentDescription = null,
                    tint = textSecondary,
                    modifier = Modifier.size(18.dp)
                )
                Text(
                    text = "选择下载清晰度到本地缓存",
                    style = MaterialTheme.typography.bodyMedium,
                    color = textPrimary
                )
            }
        }
    }
}

/**
 * Custom studio timeline scrubber with buffered bar, Cobalt Blue progress fill, colored clip
 * annotation segments, and smooth tap / drag seeking with a live floating timestamp preview.
 */
@Composable
private fun CharkleVideoScrubber(
    positionMs: Long,
    bufferedPositionMs: Long,
    durationMs: Long,
    clips: List<VideoClipAnnotationDto>,
    accentColor: Color,
    largeTouchTarget: Boolean = false,
    onSeekPreview: (Long) -> Unit,
    onSeekCommit: (Long) -> Unit
) {
    val density = LocalDensity.current
    var isDragging by remember { mutableStateOf(false) }
    var dragFraction by remember { mutableFloatStateOf(0f) }

    val playedFraction = if (durationMs > 0L) {
        if (isDragging) dragFraction else (positionMs.toFloat() / durationMs.toFloat()).coerceIn(0f, 1f)
    } else {
        0f
    }
    val bufferedFraction = if (durationMs > 0L) {
        (bufferedPositionMs.toFloat() / durationMs.toFloat()).coerceIn(playedFraction, 1f)
    } else {
        0f
    }

    val latestDuration by rememberUpdatedState(durationMs)
    val latestOnPreview by rememberUpdatedState(onSeekPreview)
    val latestOnCommit by rememberUpdatedState(onSeekCommit)

    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(2.dp)
    ) {
        if (isDragging && durationMs > 0L) {
            val previewMs = (dragFraction * durationMs).roundToLong()
            Box(modifier = Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                Surface(
                    shape = CircleShape,
                    color = Color(0xD90E1015),
                    modifier = Modifier.border(0.5.dp, Color.White.copy(alpha = 0.2f), CircleShape)
                ) {
                    Text(
                        text = "${formatPlayerTimeMs(previewMs)} / ${formatPlayerTimeMs(durationMs)}",
                        style = MaterialTheme.typography.labelSmall.copy(
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.SemiBold
                        ),
                        color = Color.White,
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 3.dp)
                    )
                }
            }
        }

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(if (largeTouchTarget) 28.dp else 22.dp)
                .pointerInput(Unit) {
                    detectTapGestures { offset ->
                        val dur = latestDuration
                        if (dur <= 0L) return@detectTapGestures
                        val frac = (offset.x / size.width.toFloat().coerceAtLeast(1f)).coerceIn(0f, 1f)
                        latestOnCommit((frac * dur).roundToLong())
                    }
                }
                .pointerInput(Unit) {
                    detectHorizontalDragGestures(
                        onDragStart = { offset ->
                            val dur = latestDuration
                            if (dur <= 0L) return@detectHorizontalDragGestures
                            isDragging = true
                            val frac = (offset.x / size.width.toFloat().coerceAtLeast(1f)).coerceIn(0f, 1f)
                            dragFraction = frac
                            latestOnPreview((frac * dur).roundToLong())
                        },
                        onHorizontalDrag = { change, _ ->
                            val dur = latestDuration
                            if (dur <= 0L) return@detectHorizontalDragGestures
                            change.consume()
                            val frac = (change.position.x / size.width.toFloat().coerceAtLeast(1f)).coerceIn(0f, 1f)
                            dragFraction = frac
                            latestOnPreview((frac * dur).roundToLong())
                        },
                        onDragEnd = {
                            val dur = latestDuration
                            if (isDragging && dur > 0L) {
                                latestOnCommit((dragFraction * dur).roundToLong())
                            }
                            isDragging = false
                        },
                        onDragCancel = {
                            isDragging = false
                        }
                    )
                },
            contentAlignment = Alignment.Center
        ) {
            val trackHeightPx = with(density) { (if (isDragging) 5.dp else 3.5.dp).toPx() }
            val thumbRadiusPx = with(density) { (if (isDragging) 8.dp else 5.5.dp).toPx() }

            Canvas(modifier = Modifier.fillMaxSize()) {
                val centerY = size.height / 2f
                val trackTop = centerY - trackHeightPx / 2f
                val radius = CornerRadius(trackHeightPx / 2f, trackHeightPx / 2f)

                // Track background
                drawRoundRect(
                    color = Color.White.copy(alpha = 0.24f),
                    topLeft = Offset(0f, trackTop),
                    size = Size(size.width, trackHeightPx),
                    cornerRadius = radius
                )

                // Buffered segment
                if (bufferedFraction > 0f) {
                    drawRoundRect(
                        color = Color.White.copy(alpha = 0.42f),
                        topLeft = Offset(0f, trackTop),
                        size = Size(size.width * bufferedFraction, trackHeightPx),
                        cornerRadius = radius
                    )
                }

                // Clip annotation markers overlay on track
                if (durationMs > 0L && clips.isNotEmpty()) {
                    val durSec = durationMs / 1000.0
                    clips.forEach { clip ->
                        val sFrac = (clip.startSeconds / durSec).toFloat().coerceIn(0f, 1f)
                        val eFrac = (clip.endSeconds / durSec).toFloat().coerceIn(sFrac, 1f)
                        val spanW = ((eFrac - sFrac) * size.width).coerceAtLeast(trackHeightPx * 1.4f)
                        val clipColor = parseHexColor(sanitizeClipColorHex(clip.colorHex)) ?: Color(0xFFEAB308)
                        drawRoundRect(
                            color = clipColor.copy(alpha = 0.92f),
                            topLeft = Offset(sFrac * size.width, trackTop - 0.8f),
                            size = Size(spanW.coerceAtMost(size.width - sFrac * size.width), trackHeightPx + 1.6f),
                            cornerRadius = radius
                        )
                    }
                }

                // Active played fill
                val playedW = (size.width * playedFraction).coerceIn(0f, size.width)
                if (playedW > 0f) {
                    drawRoundRect(
                        color = accentColor,
                        topLeft = Offset(0f, trackTop),
                        size = Size(playedW, trackHeightPx),
                        cornerRadius = radius
                    )
                }

                // Thumb dot
                val thumbX = playedW.coerceIn(thumbRadiusPx, (size.width - thumbRadiusPx).coerceAtLeast(thumbRadiusPx))
                drawCircle(
                    color = Color.White,
                    radius = thumbRadiusPx,
                    center = Offset(thumbX, centerY)
                )
            }
        }
    }
}

@Composable
private fun PlayerHudCapsule(
    icon: ImageVector,
    text: String,
    modifier: Modifier = Modifier
) {
    Surface(
        shape = CircleShape,
        color = Color(0xCC0E1015),
        modifier = modifier.border(0.5.dp, Color.White.copy(alpha = 0.22f), CircleShape)
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = Color.White,
                modifier = Modifier.size(15.dp)
            )
            Text(
                text = text,
                style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                color = Color.White
            )
        }
    }
}

@Composable
private fun PlayerPillButton(
    label: String,
    icon: ImageVector? = null,
    accentHighlight: Boolean = false,
    enabled: Boolean = true,
    onClick: () -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    Surface(
        shape = CircleShape,
        color = if (accentHighlight) scheme.primary.copy(alpha = 0.86f) else Color(0xB80E1014),
        modifier = Modifier
            .border(
                width = 0.5.dp,
                color = if (accentHighlight) Color.White.copy(alpha = 0.32f) else Color.White.copy(alpha = 0.20f),
                shape = CircleShape
            )
            .clip(CircleShape)
            .clickable(enabled = enabled, onClick = onClick)
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 9.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            if (icon != null) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = Color.White,
                    modifier = Modifier.size(13.dp)
                )
            }
            Text(
                text = label,
                style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.SemiBold),
                color = Color.White,
                maxLines = 1
            )
        }
    }
}

@Composable
private fun PlayerCircleIconButton(
    icon: ImageVector,
    contentDescription: String,
    sizeDp: Int,
    iconSizeDp: Int,
    onClick: () -> Unit
) {
    Surface(
        shape = CircleShape,
        color = Color(0xB80E1014),
        modifier = Modifier
            .size(sizeDp.dp)
            .border(0.5.dp, Color.White.copy(alpha = 0.20f), CircleShape)
            .clip(CircleShape)
            .clickable(onClick = onClick)
    ) {
        Box(contentAlignment = Alignment.Center) {
            Icon(
                imageVector = icon,
                contentDescription = contentDescription,
                tint = Color.White,
                modifier = Modifier.size(iconSizeDp.dp)
            )
        }
    }
}

private fun formatSpeedPlain(speed: Float): String {
    val text = String.format(Locale.US, "%.2fx", speed).replace(".00x", ".0x")
    return if (text.endsWith("0x") && !text.endsWith(".0x")) text.dropLast(2) + "x" else text
}

fun formatPlayerTimeMs(ms: Long): String {
    val totalSec = (ms / 1000L).coerceAtLeast(0L)
    val h = totalSec / 3600L
    val m = (totalSec % 3600L) / 60L
    val s = totalSec % 60L
    return if (h > 0L) {
        String.format(Locale.US, "%d:%02d:%02d", h, m, s)
    } else {
        String.format(Locale.US, "%02d:%02d", m, s)
    }
}
