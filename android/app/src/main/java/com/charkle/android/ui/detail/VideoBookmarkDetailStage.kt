@file:androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)

package com.charkle.android.ui.detail

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.pm.ActivityInfo
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.ArrowDropDown
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material.icons.rounded.OfflinePin
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.PlayCircleOutline
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.SmartDisplay
import androidx.compose.material.icons.rounded.Stream
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import coil3.compose.AsyncImage
import coil3.request.ImageRequest
import com.charkle.android.core.AndroidVideoMediaHelper
import com.charkle.android.core.AssetDto
import com.charkle.android.core.VideoEmbedPlayerDto
import com.charkle.android.core.VideoStreamPlaybackPlanDto
import com.charkle.android.core.extractChapterStartSeconds
import com.charkle.android.core.formatCompactCount
import com.charkle.android.core.formatSocialDisplayHandle
import com.charkle.android.core.formatVideoDurationText
import com.charkle.android.core.formatVideoTimestamp
import com.charkle.android.core.hasPlayableBoundVideo
import com.charkle.android.core.isAllowedVideoEmbedUrl
import com.charkle.android.core.primaryVideoAttachment
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentSpinner
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.M3Motion
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.store.AppToastTone
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.ui.detail.player.CharkleInlineVideoPlayer
import com.charkle.android.ui.detail.player.CharklePlayerSource
import com.charkle.android.ui.detail.player.CharkleVideoPlayerController
import com.charkle.android.ui.detail.player.FullscreenOrientationTarget
import com.charkle.android.ui.detail.player.LocalFullscreenVideoHost
import com.charkle.android.ui.detail.player.NativeFullscreenVideoPayload
import com.charkle.android.ui.detail.player.VideoChapterItem
import com.charkle.android.ui.detail.player.VideoSensorAutoRotateEffect
import com.charkle.android.ui.detail.player.findHostActivity
import com.charkle.android.ui.detail.player.resolveFullscreenOrientationTarget
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

private const val EMBED_PLAYER_UA =
    "Mozilla/5.0 (Linux; Android 15; Pixel 9 Pro) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

private enum class ActiveVideoPlaybackTier {
    Resolving,
    LocalFile,
    OnlineStream,
    EmbeddedWebView,
    Fallback
}

/**
 * Full-featured Material 3 Expressive detail stage for video bookmarks (YouTube, Bilibili, Douyin,
 * Xiaohongshu, X, Vimeo, Dailymotion, generic web video pages, and bookmarks with locally downloaded
 * originals), powered by Charkle's custom Compose Media3 player:
 * - Multi-resolution MPEG-DASH, HLS, and progressive HTTP streaming with live quality & speed switching
 * - In-place Bilibili / Douyin cookie sign-in directly from locked high-res options
 * - Root-window fullscreen cinema overlay with automatic landscape/portrait adaptation, cutout
 *   immersion, touch gestures, screen lock, and optional sensor auto-rotate toggle
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun VideoBookmarkDetailStage(
    asset: AssetDto,
    coverThumbFile: File?,
    isActivePage: Boolean,
    isChromeVisible: Boolean,
    hasFilmstrip: Boolean,
    autoRotateVideoFullscreen: Boolean = true,
    preferredVideoQualityMode: String = "auto",
    onToggleAutoRotateVideoFullscreen: (Boolean) -> Unit = {},
    store: CharkleAppStore,
    onOpenSourceUrl: (String) -> Unit,
    onShareLocalVideo: (AssetDto) -> Unit,
    onAssetUpdated: (AssetDto) -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val context = LocalContext.current
    val activity = remember(context) { context.findHostActivity() }
    val fullscreenHost = LocalFullscreenVideoHost.current
    val reduceMotion = LocalCharkleReduceMotion.current
    val coroutineScope = rememberCoroutineScope()

    val post = asset.richMetadata?.socialPost
    val webPage = asset.richMetadata?.webPage
    val primaryAttachment = remember(asset) { primaryVideoAttachment(asset) }
    val platformKey = post?.platform?.trim()?.lowercase()
    val effectiveDuration = remember(asset.durationSeconds, post?.videoDurationSeconds) {
        post?.videoDurationSeconds?.takeIf { it > 0.0 } ?: asset.durationSeconds?.takeIf { it > 0.0 }
    }
    val hasBoundLocalVideo = hasPlayableBoundVideo(asset)

    val outlineLines = remember(post?.videoOutline) {
        post?.videoOutline
            ?.flatMap { entry -> entry.lines() }
            ?.map { line -> line.trim() }
            ?.filter { line -> line.isNotEmpty() }
            .orEmpty()
    }
    val parsedChapters = remember(outlineLines) {
        outlineLines.mapNotNull { line ->
            val sec = extractChapterStartSeconds(line) ?: return@mapNotNull null
            val tsLabel = formatVideoTimestamp(sec)
            val cleanTitle = line.replaceFirst(
                Regex("^[^0-9]*\\d{1,2}:\\d{2}(?::\\d{2})?\\s*[-–—|:：]?\\s*"),
                ""
            ).ifBlank { line }
            VideoChapterItem(startSeconds = sec, label = cleanTitle, timestampText = tsLabel)
        }
    }
    val syncedClips = remember(asset.richMetadata?.videoClipAnnotations) {
        asset.richMetadata?.videoClipAnnotations
            .orEmpty()
            .sortedWith(compareBy({ it.startSeconds }, { it.endSeconds }))
    }

    // Local bound video file resolution & release lock
    var localVideoFile by remember(asset.id, asset.updatedAt, hasBoundLocalVideo) { mutableStateOf<File?>(null) }
    var loadingLocalVideo by remember(asset.id, asset.updatedAt, hasBoundLocalVideo) { mutableStateOf(hasBoundLocalVideo) }
    var releasingLocalVideo by remember(asset.id) { mutableStateOf(false) }

    LaunchedEffect(asset.id, asset.updatedAt, hasBoundLocalVideo, releasingLocalVideo) {
        if (!hasBoundLocalVideo || releasingLocalVideo) {
            localVideoFile = null
            loadingLocalVideo = false
            return@LaunchedEffect
        }
        loadingLocalVideo = true
        val resolved = store.resolveStrictOriginalFile(asset.id).getOrNull()
        localVideoFile = resolved
        loadingLocalVideo = false
        if (resolved != null && isActivePage) {
            store.touchActiveOriginal(asset.id)
        }
    }

    // Online playback plan resolution (debounced 120ms so rapid pager swipes don't hammer APIs)
    var playbackPlan by remember(asset.id, asset.sourceUrl) { mutableStateOf<VideoStreamPlaybackPlanDto?>(null) }
    var resolvingPlan by remember(asset.id, asset.sourceUrl) { mutableStateOf(false) }
    var planRetryToken by remember(asset.id) { mutableIntStateOf(0) }
    var preferEmbedPlayer by remember(asset.id, planRetryToken) { mutableStateOf(false) }
    var nativeOnlineFailed by remember(asset.id, planRetryToken) { mutableStateOf(false) }
    var postLoginQualityBoost by remember(asset.id) { mutableStateOf(false) }

    LaunchedEffect(asset.id, isActivePage, hasBoundLocalVideo, releasingLocalVideo, planRetryToken) {
        if (hasBoundLocalVideo && !releasingLocalVideo) return@LaunchedEffect
        if (!isActivePage) return@LaunchedEffect
        if (playbackPlan != null && planRetryToken == 0) return@LaunchedEffect
        delay(120)
        resolvingPlan = true
        try {
            val plan = store.resolveVideoPlaybackPlan(asset.id)
            playbackPlan = plan
            nativeOnlineFailed = false
        } catch (ce: CancellationException) {
            throw ce
        } catch (_: Throwable) {
            playbackPlan = VideoStreamPlaybackPlanDto(watchUrl = asset.sourceUrl)
        } finally {
            resolvingPlan = false
        }
    }

    val validEmbed = remember(playbackPlan) {
        playbackPlan?.embedPlayer?.takeIf {
            isAllowedVideoEmbedUrl(it.url) && it.embedHtml.isNotBlank()
        }
    }
    val hasNativeOnlineStreams = remember(playbackPlan) {
        val p = playbackPlan ?: return@remember false
        p.hasDashManifest || p.directStreams.any { it.url.isNotBlank() }
    }

    val activeTier: ActiveVideoPlaybackTier = when {
        hasBoundLocalVideo && !releasingLocalVideo && localVideoFile != null -> ActiveVideoPlaybackTier.LocalFile
        hasBoundLocalVideo && !releasingLocalVideo && loadingLocalVideo -> ActiveVideoPlaybackTier.Resolving
        !preferEmbedPlayer && !nativeOnlineFailed && hasNativeOnlineStreams -> ActiveVideoPlaybackTier.OnlineStream
        validEmbed != null -> ActiveVideoPlaybackTier.EmbeddedWebView
        resolvingPlan || (playbackPlan == null && isActivePage) -> ActiveVideoPlaybackTier.Resolving
        else -> ActiveVideoPlaybackTier.Fallback
    }

    val effectiveSignInPlatform = remember(playbackPlan?.platform, platformKey) {
        val cand = playbackPlan?.platform?.trim()?.lowercase() ?: platformKey
        cand?.takeIf { it == "bilibili" || it == "douyin" }
    }

    // Active custom player controller shared across inline stage, fullscreen cinema, cover capture, chapters & clips
    var activeController by remember(asset.id) { mutableStateOf<CharkleVideoPlayerController?>(null) }
    var showDownloadSheet by remember(asset.id) { mutableStateOf(false) }
    var showLocalMenu by remember(asset.id) { mutableStateOf(false) }
    var loginDialogPlatform by remember(asset.id) { mutableStateOf<String?>(null) }
    var refreshingMetadata by remember(asset.id) { mutableStateOf(false) }
    var capturingCover by remember(asset.id) { mutableStateOf(false) }
    var descriptionExpanded by remember(asset.id) { mutableStateOf(false) }
    var manualOverrideFullscreen by remember(asset.id) { mutableStateOf<Boolean?>(null) }

    val sessionKey = remember(asset.id, activeTier, localVideoFile?.absolutePath, planRetryToken) {
        "video-bm:${asset.id}:${activeTier.name}:${localVideoFile?.absolutePath.orEmpty()}:$planRetryToken"
    }
    val isInFullscreen = fullscreenHost?.isSessionActive(sessionKey) == true

    // Reset any temporary portrait lock when leaving the video page
    DisposableEffect(activity, asset.id) {
        onDispose {
            if (fullscreenHost?.isSessionActive(sessionKey) == true) {
                fullscreenHost.exitFullscreen(notifyCaller = false)
            }
            if (manualOverrideFullscreen == false) {
                activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            }
        }
    }

    LaunchedEffect(manualOverrideFullscreen, isInFullscreen, isActivePage) {
        if (!isActivePage || isInFullscreen) return@LaunchedEffect
        if (manualOverrideFullscreen == null) {
            activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
    }

    val topPadding by animateDpAsState(
        targetValue = if (isChromeVisible) 76.dp else 14.dp,
        animationSpec = M3Motion.fastSpatial(reduceMotion),
        label = "videoStageTopPad"
    )
    val bottomPadding by animateDpAsState(
        targetValue = if (isChromeVisible) {
            if (hasFilmstrip) 186.dp else 104.dp
        } else {
            24.dp
        },
        animationSpec = M3Motion.fastSpatial(reduceMotion),
        label = "videoStageBottomPad"
    )

    val stageAspectRatio = remember(asset.pixelWidth, asset.pixelHeight, activeController?.videoWidth, activeController?.videoHeight) {
        val w = activeController?.videoWidth?.takeIf { it > 0 } ?: asset.pixelWidth
        val h = activeController?.videoHeight?.takeIf { it > 0 } ?: asset.pixelHeight
        if (w > 0 && h > 0) {
            val raw = w.toFloat() / h.toFloat()
            if (raw < 0.9f) raw.coerceIn(0.68f, 0.9f) else raw.coerceIn(1.33f, 1.95f)
        } else {
            16f / 9f
        }
    }

    fun captureCurrentFrameAsCover() {
        val ctrl = activeController ?: return
        if (capturingCover) return
        val posMs = ctrl.player.currentPosition.coerceAtLeast(0L)
        val captureSource = ctrl.activeCaptureSource()
        if (captureSource.localFile == null && captureSource.streamUrl.isNullOrBlank()) return

        capturingCover = true
        coroutineScope.launch {
            val jpegBytes = withContext(Dispatchers.IO) {
                when {
                    captureSource.localFile != null -> AndroidVideoMediaHelper.extractLocalVideoFrameJpeg(
                        videoFile = captureSource.localFile,
                        positionMs = posMs
                    )
                    !captureSource.streamUrl.isNullOrBlank() -> AndroidVideoMediaHelper.extractRemoteVideoFrameJpeg(
                        streamUrl = captureSource.streamUrl,
                        headers = captureSource.httpHeaders,
                        positionMs = posMs
                    )
                    else -> null
                }
            }
            if (jpegBytes != null && jpegBytes.isNotEmpty()) {
                val updated = store.updateAssetCoverImage(
                    assetId = asset.id,
                    jpegBytes = jpegBytes,
                    timestampSeconds = posMs / 1000.0
                )
                if (updated != null) onAssetUpdated(updated)
            } else {
                store.showToast("当前视频流暂不支持直接截帧，下载到本地后可精准截取封面", tone = AppToastTone.Warning)
            }
            capturingCover = false
        }
    }

    fun buildFullscreenPayload(ctrl: CharkleVideoPlayerController): NativeFullscreenVideoPayload {
        return NativeFullscreenVideoPayload(
            sessionKey = sessionKey,
            title = asset.title,
            subtitleBadge = asset.displayTypeLabel,
            controller = ctrl,
            fallbackWidth = asset.pixelWidth,
            fallbackHeight = asset.pixelHeight,
            chapters = parsedChapters,
            clips = syncedClips,
            autoRotateEnabled = autoRotateVideoFullscreen,
            onToggleAutoRotate = onToggleAutoRotateVideoFullscreen,
            onCaptureCoverFrame = { captureCurrentFrameAsCover() },
            isCapturingCover = capturingCover,
            canSwitchToEmbed = activeTier == ActiveVideoPlaybackTier.OnlineStream && validEmbed != null,
            onSwitchToEmbed = if (validEmbed != null) {
                { preferEmbedPlayer = true }
            } else {
                null
            },
            onOpenDownloadQualitySheet = if (primaryAttachment != null) {
                { showDownloadSheet = true }
            } else {
                null
            },
            isLocalVideoBookmark = activeTier == ActiveVideoPlaybackTier.LocalFile,
            signInPlatform = effectiveSignInPlatform,
            onRequestSignInPlatform = { plat -> loginDialogPlatform = plat },
            onDismissComplete = {
                manualOverrideFullscreen = false
                if (autoRotateVideoFullscreen) {
                    activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                }
            }
        )
    }

    // Keep active fullscreen overlay synced with live clip/capture/setting updates
    LaunchedEffect(
        isInFullscreen,
        activeController,
        autoRotateVideoFullscreen,
        capturingCover,
        syncedClips,
        parsedChapters
    ) {
        val ctrl = activeController ?: return@LaunchedEffect
        if (isInFullscreen) {
            fullscreenHost.updateNativePayload(buildFullscreenPayload(ctrl))
        }
    }

    // Optional physical gravity-sensor auto-rotate fullscreen (controlled by user toggle)
    val isPortraitVideo = remember(
        activeController?.videoWidth,
        activeController?.videoHeight,
        asset.pixelWidth,
        asset.pixelHeight
    ) {
        resolveFullscreenOrientationTarget(
            videoWidth = activeController?.videoWidth ?: 0,
            videoHeight = activeController?.videoHeight ?: 0,
            fallbackWidth = asset.pixelWidth,
            fallbackHeight = asset.pixelHeight
        ) == FullscreenOrientationTarget.Portrait
    }

    VideoSensorAutoRotateEffect(
        enabled = autoRotateVideoFullscreen && activeController != null &&
            (activeTier == ActiveVideoPlaybackTier.LocalFile || activeTier == ActiveVideoPlaybackTier.OnlineStream),
        isActivePage = isActivePage && !showDownloadSheet && loginDialogPlatform == null,
        isFullscreen = isInFullscreen,
        isPortraitVideo = isPortraitVideo,
        manualOverrideFullscreen = manualOverrideFullscreen,
        onSensorAutoSwitch = { decision ->
            manualOverrideFullscreen = decision.nextManualOverride
            val ctrl = activeController
            if (decision.nextFullscreen && !isInFullscreen && ctrl != null) {
                fullscreenHost?.enterNativeFullscreen(buildFullscreenPayload(ctrl))
            } else if (!decision.nextFullscreen && isInFullscreen) {
                fullscreenHost.exitFullscreen(notifyCaller = false)
            }
        }
    )

    val cardColor = if (c.isDark) scheme.surfaceContainer else scheme.surfaceContainerLowest

    Column(
        modifier = modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(top = topPadding.coerceAtLeast(0.dp), bottom = bottomPadding.coerceAtLeast(0.dp))
            .padding(horizontal = 14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        // =====================================================================
        // 1. Hero Cinema Stage (Custom M3 Compose Player / Tier 2 Embed)
        // =====================================================================
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .aspectRatio(stageAspectRatio)
                .clip(M3Radii.LargeShape)
                .background(Color(0xFF0B0C0E))
                .border(0.75.dp, scheme.outlineVariant, M3Radii.LargeShape),
            contentAlignment = Alignment.Center
        ) {
            val posterBackdrop: @Composable () -> Unit = {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color(0xFF0B0C0E))
                ) {
                    if (coverThumbFile != null) {
                        val coverRequest = remember(coverThumbFile.absolutePath, asset.updatedAt, context) {
                            ImageRequest.Builder(context)
                                .data(coverThumbFile)
                                .memoryCacheKey("video_cover:${asset.id}:${asset.updatedAt}")
                                .build()
                        }
                        AsyncImage(
                            model = coverRequest,
                            contentDescription = asset.title,
                            contentScale = ContentScale.Crop,
                            modifier = Modifier.fillMaxSize()
                        )
                    }
                }
            }

            when (activeTier) {
                ActiveVideoPlaybackTier.LocalFile -> {
                    val file = localVideoFile
                    if (file != null) {
                        ManagedCharkleVideoPlayer(
                            sourceKey = "local:${file.absolutePath}:${asset.updatedAt}",
                            source = CharklePlayerSource.LocalFile(file),
                            preferredQualityMode = preferredVideoQualityMode,
                            isActivePage = isActivePage,
                            detachedToFullscreen = isInFullscreen,
                            clips = syncedClips,
                            autoRotateEnabled = autoRotateVideoFullscreen,
                            onToggleAutoRotate = onToggleAutoRotateVideoFullscreen,
                            onControllerChanged = { activeController = it },
                            onEnterFullscreen = { ctrl ->
                                manualOverrideFullscreen = true
                                fullscreenHost?.enterNativeFullscreen(buildFullscreenPayload(ctrl))
                            },
                            onCaptureCoverFrame = { captureCurrentFrameAsCover() },
                            isCapturingCover = capturingCover,
                            canSwitchToEmbed = false,
                            onSwitchToEmbed = null,
                            onOpenDownloadQualitySheet = if (primaryAttachment != null) {
                                { showDownloadSheet = true }
                            } else {
                                null
                            },
                            isLocalVideoBookmark = true,
                            signInPlatform = effectiveSignInPlatform,
                            onRequestSignInPlatform = { plat -> loginDialogPlatform = plat },
                            onAllNativeSourcesFailed = {
                                store.showToast("本地视频解码异常，请尝试重新下载", tone = AppToastTone.Error)
                            },
                            shutterContent = posterBackdrop,
                            modifier = Modifier.fillMaxSize()
                        )
                    }
                }

                ActiveVideoPlaybackTier.OnlineStream -> {
                    val plan = playbackPlan
                    if (plan != null) {
                        val effectivePreferredQuality = if (postLoginQualityBoost) "highest" else preferredVideoQualityMode
                        ManagedCharkleVideoPlayer(
                            sourceKey = "online:${asset.id}:$planRetryToken:${plan.hashCode()}",
                            source = CharklePlayerSource.OnlinePlan(plan),
                            preferredQualityMode = effectivePreferredQuality,
                            isActivePage = isActivePage,
                            detachedToFullscreen = isInFullscreen,
                            clips = syncedClips,
                            autoRotateEnabled = autoRotateVideoFullscreen,
                            onToggleAutoRotate = onToggleAutoRotateVideoFullscreen,
                            onControllerChanged = { ctrl ->
                                activeController = ctrl
                                if (ctrl != null && postLoginQualityBoost) {
                                    postLoginQualityBoost = false
                                }
                            },
                            onEnterFullscreen = { ctrl ->
                                manualOverrideFullscreen = true
                                fullscreenHost?.enterNativeFullscreen(buildFullscreenPayload(ctrl))
                            },
                            onCaptureCoverFrame = { captureCurrentFrameAsCover() },
                            isCapturingCover = capturingCover,
                            canSwitchToEmbed = validEmbed != null,
                            onSwitchToEmbed = if (validEmbed != null) {
                                { preferEmbedPlayer = true }
                            } else {
                                null
                            },
                            onOpenDownloadQualitySheet = if (primaryAttachment != null) {
                                { showDownloadSheet = true }
                            } else {
                                null
                            },
                            isLocalVideoBookmark = false,
                            signInPlatform = effectiveSignInPlatform,
                            onRequestSignInPlatform = { plat -> loginDialogPlatform = plat },
                            onAllNativeSourcesFailed = {
                                nativeOnlineFailed = true
                            },
                            shutterContent = posterBackdrop,
                            modifier = Modifier.fillMaxSize()
                        )
                    }
                }

                ActiveVideoPlaybackTier.EmbeddedWebView -> {
                    posterBackdrop()
                    DisposableEffect(Unit) {
                        activeController = null
                        onDispose { }
                    }
                    val embed = validEmbed
                    if (embed != null) {
                        EmbeddedVideoWebViewPlayer(
                            title = asset.title,
                            embed = embed,
                            fallbackWidth = asset.pixelWidth,
                            fallbackHeight = asset.pixelHeight,
                            isActivePage = isActivePage,
                            onOpenExternalUrl = onOpenSourceUrl,
                            modifier = Modifier.fillMaxSize()
                        )
                        if (hasNativeOnlineStreams) {
                            Box(
                                modifier = Modifier
                                    .align(Alignment.TopEnd)
                                    .padding(10.dp)
                            ) {
                                CinemaOverlayPill(
                                    label = "原生高清播放器",
                                    icon = Icons.Rounded.SwapHoriz,
                                    onClick = {
                                        nativeOnlineFailed = false
                                        preferEmbedPlayer = false
                                    }
                                )
                            }
                        }
                    }
                }

                ActiveVideoPlaybackTier.Resolving -> {
                    posterBackdrop()
                    DisposableEffect(Unit) {
                        activeController = null
                        onDispose { }
                    }
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(Color(0x66000000)),
                        contentAlignment = Alignment.Center
                    ) {
                        Surface(
                            shape = CircleShape,
                            color = Color(0xCC121418)
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                FluentSpinner(size = 16.dp, strokeWidth = 2.dp, color = Color.White)
                                Text(
                                    text = if (loadingLocalVideo) "正在读取本地视频…" else "正在解析高清流与清晰度…",
                                    style = MaterialTheme.typography.labelMedium,
                                    color = Color.White
                                )
                            }
                        }
                    }
                }

                ActiveVideoPlaybackTier.Fallback -> {
                    posterBackdrop()
                    DisposableEffect(Unit) {
                        activeController = null
                        onDispose { }
                    }
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(
                                Brush.verticalGradient(
                                    colors = listOf(Color(0x55000000), Color(0xCC0B0C0E))
                                )
                            )
                            .padding(16.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.PlayCircleOutline,
                                contentDescription = null,
                                tint = Color.White.copy(alpha = 0.9f),
                                modifier = Modifier.size(40.dp)
                            )
                            Text(
                                text = "暂无法直接在线播放，可重试连接或下载到本地观看",
                                style = MaterialTheme.typography.labelMedium,
                                color = Color.White.copy(alpha = 0.92f)
                            )
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                FluentButton(
                                    onClick = {
                                        preferEmbedPlayer = false
                                        nativeOnlineFailed = false
                                        planRetryToken += 1
                                    },
                                    variant = FluentButtonVariant.Accent,
                                    size = FluentButtonSize.Xs
                                ) {
                                    Icon(Icons.Rounded.Refresh, contentDescription = null, modifier = Modifier.size(14.dp))
                                    Text("重试连接", style = MaterialTheme.typography.labelMedium)
                                }
                                val openUrl = playbackPlan?.watchUrl ?: asset.sourceUrl
                                if (!openUrl.isNullOrBlank()) {
                                    FluentButton(
                                        onClick = { onOpenSourceUrl(openUrl) },
                                        variant = FluentButtonVariant.Standard,
                                        size = FluentButtonSize.Xs
                                    ) {
                                        Icon(Icons.AutoMirrored.Rounded.OpenInNew, contentDescription = null, modifier = Modifier.size(14.dp))
                                        Text("外部打开", style = MaterialTheme.typography.labelMedium)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Duration pill over poster when resolving / fallback
            val posterDurationText = formatVideoDurationText(effectiveDuration)
            if (posterDurationText != null &&
                (activeTier == ActiveVideoPlaybackTier.Resolving || activeTier == ActiveVideoPlaybackTier.Fallback)
            ) {
                Surface(
                    shape = RoundedCornerShape(8.dp),
                    color = Color(0xCC0B0C0E),
                    modifier = Modifier
                        .align(Alignment.BottomEnd)
                        .padding(10.dp)
                ) {
                    Text(
                        text = posterDurationText,
                        style = MaterialTheme.typography.labelSmall.copy(
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.SemiBold
                        ),
                        color = Color.White,
                        modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
                    )
                }
            }
        }

        // =====================================================================
        // 2. Video Info, Author, Stats & Download / Storage Action Card
        // =====================================================================
        Surface(
            shape = M3Radii.LargeShape,
            color = cardColor,
            modifier = Modifier
                .fillMaxWidth()
                .border(0.5.dp, scheme.outlineVariant, M3Radii.LargeShape)
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                // Platform + Playback Status + Duration + Refresh
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    FlowRow(
                        modifier = Modifier.weight(1f),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        val brandColor = when (platformKey) {
                            "youtube" -> Color(0xFFFF0033)
                            "bilibili" -> Color(0xFFFB7299)
                            "douyin" -> if (c.isDark) scheme.onSurface else Color(0xFF161823)
                            else -> scheme.primary
                        }
                        VideoMetaBadge(
                            text = asset.displayTypeLabel,
                            tint = brandColor,
                            bg = brandColor.copy(alpha = if (c.isDark) 0.22f else 0.11f)
                        )

                        val durationBadge = formatVideoDurationText(effectiveDuration)
                        if (durationBadge != null) {
                            VideoMetaBadge(
                                text = durationBadge,
                                tint = scheme.onSurfaceVariant,
                                bg = scheme.surfaceContainerHigh,
                                monospace = true
                            )
                        }

                        val (statusIcon, statusLabel, statusTint) = when {
                            hasBoundLocalVideo && asset.pinnedOffline -> Triple(
                                Icons.Rounded.OfflinePin,
                                if (asset.fileSizeBytes > 0L) "常驻离线 ${formatVideoSizeBytes(asset.fileSizeBytes)}" else "常驻离线",
                                c.success
                            )
                            hasBoundLocalVideo -> Triple(
                                Icons.Rounded.CheckCircle,
                                if (asset.fileSizeBytes > 0L) "本地缓存 ${formatVideoSizeBytes(asset.fileSizeBytes)}" else "本地缓存",
                                scheme.primary
                            )
                            activeTier == ActiveVideoPlaybackTier.OnlineStream -> {
                                val ctrl = activeController
                                val qual = ctrl?.activeQualityShortBadge
                                Triple(
                                    Icons.Rounded.Stream,
                                    if (!qual.isNullOrBlank()) "在线流式 $qual" else "在线流式",
                                    scheme.primary
                                )
                            }
                            activeTier == ActiveVideoPlaybackTier.EmbeddedWebView -> Triple(
                                Icons.Rounded.SmartDisplay,
                                "网页播放器",
                                scheme.onSurfaceVariant
                            )
                            else -> Triple(
                                Icons.Rounded.PlayArrow,
                                "零下载书签",
                                scheme.onSurfaceVariant
                            )
                        }
                        VideoMetaBadge(
                            text = statusLabel,
                            tint = statusTint,
                            bg = statusTint.copy(alpha = if (c.isDark) 0.18f else 0.10f),
                            icon = statusIcon
                        )
                    }

                    IconButton(
                        onClick = {
                            if (refreshingMetadata) return@IconButton
                            refreshingMetadata = true
                            coroutineScope.launch {
                                val updated = store.refreshRichAsset(asset.id)
                                if (updated != null) {
                                    onAssetUpdated(updated)
                                    planRetryToken += 1
                                }
                                refreshingMetadata = false
                            }
                        },
                        enabled = !refreshingMetadata,
                        modifier = Modifier.size(34.dp)
                    ) {
                        if (refreshingMetadata) {
                            FluentSpinner(size = 16.dp, strokeWidth = 2.dp)
                        } else {
                            Icon(
                                imageVector = Icons.Rounded.Refresh,
                                contentDescription = "刷新视频简介与封面",
                                tint = scheme.onSurfaceVariant,
                                modifier = Modifier.size(19.dp)
                            )
                        }
                    }
                }

                // Selectable Full Title
                SelectionContainer {
                    Text(
                        text = asset.title,
                        style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                        color = scheme.onSurface
                    )
                }

                // Author Row & Stats (No middle dots)
                val authorName = post?.authorName?.trim()?.takeIf { it.isNotEmpty() }
                    ?: webPage?.siteName?.trim()?.takeIf { it.isNotEmpty() }
                val cleanHandle = post?.let(::formatSocialDisplayHandle)
                val publishDate = post?.publishedAtText?.trim()?.takeIf { it.isNotEmpty() }
                    ?: webPage?.publishedAtText?.trim()?.takeIf { it.isNotEmpty() }
                val statsParts = buildList {
                    formatCompactCount(post?.viewCount)?.let { add("播放 $it") }
                    formatCompactCount(post?.likeCount)?.let { add("点赞 $it") }
                    formatCompactCount(post?.replyCount)?.let { add("评论 $it") }
                    if (publishDate != null) add(publishDate)
                }

                if (authorName != null || cleanHandle != null || statsParts.isNotEmpty()) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        if (authorName != null) {
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .size(34.dp)
                                    .clip(CircleShape)
                                    .background(scheme.primaryContainer)
                            ) {
                                Text(
                                    text = authorName.first().uppercase(),
                                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.Bold),
                                    color = scheme.onPrimaryContainer
                                )
                            }
                        }

                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(2.dp)
                        ) {
                            val authorLine = listOfNotNull(authorName, cleanHandle).joinToString("  ")
                            if (authorLine.isNotBlank()) {
                                Text(
                                    text = authorLine,
                                    style = MaterialTheme.typography.labelLarge,
                                    color = scheme.onSurface,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            if (statsParts.isNotEmpty()) {
                                Text(
                                    text = statsParts.joinToString("  "),
                                    style = MaterialTheme.typography.labelSmall,
                                    color = scheme.onSurfaceVariant,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                        }
                    }
                }

                // Primary Action Row: Download / Local Storage Menu + Open Original Platform
                val openLabel = when (platformKey) {
                    "youtube" -> "在 YouTube 打开"
                    "bilibili" -> "在 B 站打开"
                    "douyin" -> "在抖音打开"
                    else -> "打开原链接"
                }
                val openTargetUrl = post?.originalUrl?.takeIf { it.isNotBlank() }
                    ?: playbackPlan?.watchUrl?.takeIf { it.isNotBlank() }
                    ?: asset.sourceUrl

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (!hasBoundLocalVideo && primaryAttachment != null) {
                        FluentButton(
                            onClick = { showDownloadSheet = true },
                            variant = FluentButtonVariant.Accent,
                            size = FluentButtonSize.Sm,
                            modifier = Modifier.weight(1.15f)
                        ) {
                            Icon(Icons.Rounded.Download, contentDescription = null, modifier = Modifier.size(16.dp))
                            Text("下载到本地", style = MaterialTheme.typography.labelLarge, maxLines = 1)
                        }
                    } else if (hasBoundLocalVideo) {
                        Box(modifier = Modifier.weight(1.15f)) {
                            FluentButton(
                                onClick = { showLocalMenu = true },
                                enabled = !releasingLocalVideo,
                                variant = FluentButtonVariant.Standard,
                                size = FluentButtonSize.Sm,
                                active = true,
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Icon(
                                    imageVector = if (asset.pinnedOffline) Icons.Rounded.OfflinePin else Icons.Rounded.CheckCircle,
                                    contentDescription = null,
                                    modifier = Modifier.size(16.dp)
                                )
                                Text(
                                    text = if (releasingLocalVideo) "释放中…" else "本地视频管理",
                                    style = MaterialTheme.typography.labelLarge,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Icon(Icons.Rounded.ArrowDropDown, contentDescription = null, modifier = Modifier.size(18.dp))
                            }

                            DropdownMenu(
                                expanded = showLocalMenu,
                                onDismissRequest = { showLocalMenu = false }
                            ) {
                                if (primaryAttachment != null) {
                                    DropdownMenuItem(
                                        text = { Text("切换清晰度 / 重新下载") },
                                        leadingIcon = { Icon(Icons.Rounded.Tune, contentDescription = null, modifier = Modifier.size(18.dp)) },
                                        onClick = {
                                            showLocalMenu = false
                                            showDownloadSheet = true
                                        }
                                    )
                                }
                                DropdownMenuItem(
                                    text = { Text(if (asset.pinnedOffline) "取消常驻离线" else "设为常驻离线") },
                                    leadingIcon = { Icon(Icons.Rounded.PushPin, contentDescription = null, modifier = Modifier.size(18.dp)) },
                                    onClick = {
                                        showLocalMenu = false
                                        store.toggleOfflinePin(asset)
                                    }
                                )
                                DropdownMenuItem(
                                    text = { Text("分享导出本地视频") },
                                    leadingIcon = { Icon(Icons.Rounded.Share, contentDescription = null, modifier = Modifier.size(18.dp)) },
                                    onClick = {
                                        showLocalMenu = false
                                        onShareLocalVideo(asset)
                                    }
                                )
                                DropdownMenuItem(
                                    text = { Text("释放本地空间（保留在线书签）", color = scheme.error) },
                                    leadingIcon = {
                                        Icon(
                                            Icons.Rounded.DeleteOutline,
                                            contentDescription = null,
                                            tint = scheme.error,
                                            modifier = Modifier.size(18.dp)
                                        )
                                    },
                                    onClick = {
                                        showLocalMenu = false
                                        releasingLocalVideo = true
                                        activeController = null
                                        localVideoFile = null
                                        coroutineScope.launch {
                                            delay(80)
                                            val report = store.releaseBookmarkLocalVideo(asset.id)
                                            if (report != null) {
                                                val fresh = runCatching { store.repository.fetchAsset(asset.id) }.getOrNull()
                                                if (fresh != null) onAssetUpdated(fresh)
                                                planRetryToken += 1
                                            }
                                            releasingLocalVideo = false
                                        }
                                    }
                                )
                            }
                        }
                    }

                    if (!openTargetUrl.isNullOrBlank()) {
                        FluentButton(
                            onClick = { onOpenSourceUrl(openTargetUrl) },
                            variant = if (!hasBoundLocalVideo && primaryAttachment == null) {
                                FluentButtonVariant.Accent
                            } else {
                                FluentButtonVariant.Standard
                            },
                            size = FluentButtonSize.Sm,
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(Icons.AutoMirrored.Rounded.OpenInNew, contentDescription = null, modifier = Modifier.size(15.dp))
                            Text(
                                text = openLabel,
                                style = MaterialTheme.typography.labelLarge,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
        }

        // =====================================================================
        // 3. Video Clip Annotation Studio (Cross-Platform Synced)
        // =====================================================================
        VideoClipAnnotationSection(
            asset = asset,
            player = activeController?.player,
            localVideoFile = if (activeTier == ActiveVideoPlaybackTier.LocalFile) localVideoFile else null,
            fallbackDurationSeconds = effectiveDuration,
            store = store,
            onAssetUpdated = onAssetUpdated
        )

        // =====================================================================
        // 4. Video Summary & Interactive Chapter Timestamps
        // =====================================================================
        val summaryText = post?.videoSummary?.trim()?.takeIf { it.isNotEmpty() }
        if (summaryText != null || outlineLines.isNotEmpty()) {
            Surface(
                shape = M3Radii.LargeShape,
                color = cardColor,
                modifier = Modifier
                    .fillMaxWidth()
                    .border(0.5.dp, scheme.outlineVariant, M3Radii.LargeShape)
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.AutoAwesome,
                            contentDescription = null,
                            tint = scheme.primary,
                            modifier = Modifier.size(18.dp)
                        )
                        Text(
                            text = if (outlineLines.isNotEmpty()) "视频摘要与章节" else "视频摘要",
                            style = MaterialTheme.typography.titleSmall,
                            color = scheme.onSurface
                        )
                    }

                    if (summaryText != null) {
                        SelectionContainer {
                            Text(
                                text = summaryText,
                                style = MaterialTheme.typography.bodyMedium,
                                color = scheme.onSurface
                            )
                        }
                    }

                    if (summaryText != null && outlineLines.isNotEmpty()) {
                        FluentHairlineDivider()
                    }

                    if (outlineLines.isNotEmpty()) {
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            outlineLines.forEach { line ->
                                val chapterSec = extractChapterStartSeconds(line)
                                if (chapterSec != null) {
                                    val tsLabel = formatVideoTimestamp(chapterSec)
                                    val cleanTitle = line.replaceFirst(
                                        Regex("^[^0-9]*\\d{1,2}:\\d{2}(?::\\d{2})?\\s*[-–—|:：]?\\s*"),
                                        ""
                                    ).ifBlank { line }
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .clip(M3Radii.SmallShape)
                                            .background(scheme.surfaceContainerLow)
                                            .clickable {
                                                val ctrl = activeController
                                                if (ctrl != null) {
                                                    ctrl.seekTo((chapterSec * 1000.0).toLong().coerceAtLeast(0L))
                                                    ctrl.play()
                                                } else {
                                                    store.showToast("切换到原生播放器或下载到本地后可点击章节精准跳转", tone = AppToastTone.Info)
                                                }
                                            }
                                            .padding(horizontal = 10.dp, vertical = 8.dp)
                                    ) {
                                        Surface(
                                            shape = RoundedCornerShape(6.dp),
                                            color = scheme.primaryContainer
                                        ) {
                                            Text(
                                                text = tsLabel,
                                                style = MaterialTheme.typography.labelSmall.copy(
                                                    fontFamily = FontFamily.Monospace,
                                                    fontWeight = FontWeight.SemiBold
                                                ),
                                                color = scheme.onPrimaryContainer,
                                                modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
                                            )
                                        }
                                        Text(
                                            text = cleanTitle,
                                            style = MaterialTheme.typography.bodySmall,
                                            color = scheme.onSurface,
                                            modifier = Modifier.weight(1f)
                                        )
                                    }
                                } else {
                                    Text(
                                        text = line,
                                        style = MaterialTheme.typography.bodySmall,
                                        color = scheme.onSurfaceVariant
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        // =====================================================================
        // 5. Video Description Card (Expandable, Selectable, Copyable, Refreshable)
        // =====================================================================
        val descriptionText = remember(post?.text, webPage?.summary, asset.richMetadata?.textExcerpt) {
            post?.text?.trim()?.takeIf { it.isNotEmpty() }
                ?: webPage?.summary?.trim()?.takeIf { it.isNotEmpty() }
                ?: asset.richMetadata?.textExcerpt?.trim()?.takeIf { it.isNotEmpty() }
        }

        if (descriptionText != null) {
            val isLongDescription = descriptionText.length > 220 || descriptionText.count { it == '\n' } >= 5
            Surface(
                shape = M3Radii.LargeShape,
                color = cardColor,
                modifier = Modifier
                    .fillMaxWidth()
                    .border(0.5.dp, scheme.outlineVariant, M3Radii.LargeShape)
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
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
                                imageVector = Icons.Rounded.Description,
                                contentDescription = null,
                                tint = scheme.primary,
                                modifier = Modifier.size(18.dp)
                            )
                            Text(
                                text = "视频简介",
                                style = MaterialTheme.typography.titleSmall,
                                color = scheme.onSurface
                            )
                        }

                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                            modifier = Modifier
                                .clip(CircleShape)
                                .clickable {
                                    copyTextToClipboard(context, "视频简介", descriptionText)
                                    store.showToast("已复制视频简介", tone = AppToastTone.Success)
                                }
                                .padding(horizontal = 8.dp, vertical = 4.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.ContentCopy,
                                contentDescription = "复制简介",
                                tint = scheme.primary,
                                modifier = Modifier.size(14.dp)
                            )
                            Text(
                                text = "复制",
                                style = MaterialTheme.typography.labelMedium,
                                color = scheme.primary
                            )
                        }
                    }

                    SelectionContainer {
                        Text(
                            text = descriptionText,
                            style = MaterialTheme.typography.bodyMedium,
                            color = scheme.onSurface,
                            maxLines = if (!isLongDescription || descriptionExpanded) Int.MAX_VALUE else 6,
                            overflow = TextOverflow.Ellipsis
                        )
                    }

                    if (isLongDescription) {
                        FluentButton(
                            onClick = { descriptionExpanded = !descriptionExpanded },
                            variant = FluentButtonVariant.Standard,
                            size = FluentButtonSize.Xs,
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Icon(
                                imageVector = if (descriptionExpanded) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                                contentDescription = null,
                                modifier = Modifier.size(16.dp)
                            )
                            Text(
                                text = if (descriptionExpanded) "收起简介" else "展开全部简介",
                                style = MaterialTheme.typography.labelMedium
                            )
                        }
                    }
                }
            }
        } else if (summaryText == null && outlineLines.isEmpty()) {
            Surface(
                shape = M3Radii.LargeShape,
                color = cardColor,
                modifier = Modifier
                    .fillMaxWidth()
                    .border(0.5.dp, scheme.outlineVariant, M3Radii.LargeShape)
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Description,
                        contentDescription = null,
                        tint = scheme.onSurfaceVariant,
                        modifier = Modifier.size(20.dp)
                    )
                    Column(
                        modifier = Modifier.weight(1f),
                        verticalArrangement = Arrangement.spacedBy(2.dp)
                    ) {
                        Text(
                            text = "视频简介待获取",
                            style = MaterialTheme.typography.titleSmall,
                            color = scheme.onSurface
                        )
                        Text(
                            text = "刷新即可拉取视频简介、时长与章节信息",
                            style = MaterialTheme.typography.bodySmall,
                            color = scheme.onSurfaceVariant
                        )
                    }
                    FluentButton(
                        onClick = {
                            if (refreshingMetadata) return@FluentButton
                            refreshingMetadata = true
                            coroutineScope.launch {
                                val updated = store.refreshRichAsset(asset.id)
                                if (updated != null) {
                                    onAssetUpdated(updated)
                                    planRetryToken += 1
                                }
                                refreshingMetadata = false
                            }
                        },
                        enabled = !refreshingMetadata,
                        variant = FluentButtonVariant.Standard,
                        size = FluentButtonSize.Xs
                    ) {
                        Text(if (refreshingMetadata) "获取中…" else "立即获取", style = MaterialTheme.typography.labelMedium)
                    }
                }
            }
        }

        // =====================================================================
        // 6. Clean Copyable Source Link Footer
        // =====================================================================
        val displayUrl = asset.sourceUrl?.trim()?.takeIf { it.isNotEmpty() }
            ?: post?.originalUrl?.trim()?.takeIf { it.isNotEmpty() }
        if (displayUrl != null) {
            Surface(
                shape = M3Radii.MediumShape,
                color = cardColor,
                modifier = Modifier
                    .fillMaxWidth()
                    .border(0.5.dp, scheme.outlineVariant, M3Radii.MediumShape)
                    .clip(M3Radii.MediumShape)
                    .clickable {
                        copyTextToClipboard(context, "视频链接", displayUrl)
                        store.showToast("已复制原视频链接", tone = AppToastTone.Success)
                    }
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Link,
                        contentDescription = null,
                        tint = scheme.onSurfaceVariant,
                        modifier = Modifier.size(16.dp)
                    )
                    Text(
                        text = displayUrl,
                        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                        color = scheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    Icon(
                        imageVector = Icons.Rounded.ContentCopy,
                        contentDescription = "复制原视频链接",
                        tint = scheme.primary,
                        modifier = Modifier.size(15.dp)
                    )
                }
            }
        }
    }

    // Download Quality & Policy ModalBottomSheet
    if (showDownloadSheet && primaryAttachment != null) {
        VideoDownloadBottomSheet(
            asset = asset,
            attachment = primaryAttachment,
            store = store,
            onDismiss = { showDownloadSheet = false },
            onDownloaded = { updated ->
                onAssetUpdated(updated)
            }
        )
    }

    // In-place Bilibili / Douyin Cookie Sign-In Dialog launched from locked high-res quality options
    val dialogPlatform = loginDialogPlatform
    if (dialogPlatform != null &&
        (dialogPlatform.equals("bilibili", ignoreCase = true) ||
            dialogPlatform.equals("douyin", ignoreCase = true))
    ) {
        VideoPlatformCookieLoginDialog(
            platform = dialogPlatform.lowercase(),
            store = store,
            onDismiss = { loginDialogPlatform = null },
            onSignedIn = { status ->
                loginDialogPlatform = null
                val name = status.displayName?.takeIf { it.isNotBlank() }
                    ?: if (dialogPlatform.equals("bilibili", ignoreCase = true)) "Bilibili" else "抖音"
                store.showToast("已登录 $name，正在为您切换高清清晰度…", tone = AppToastTone.Success)
                postLoginQualityBoost = true
                preferEmbedPlayer = false
                nativeOnlineFailed = false
                planRetryToken += 1
            }
        )
    }
}

/**
 * Upgraded Material 3 Expressive detail stage for standalone local video assets (`mediaKind == "video"`),
 * featuring the same custom Compose M3 player, root-window landscape fullscreen, auto-rotate sensor
 * toggle, live keyframe cover capture, and cross-platform synced clip annotations.
 */
@Composable
fun LocalVideoDetailStage(
    asset: AssetDto,
    videoFile: File?,
    coverThumbFile: File?,
    isActivePage: Boolean,
    isChromeVisible: Boolean,
    hasFilmstrip: Boolean,
    autoRotateVideoFullscreen: Boolean = true,
    onToggleAutoRotateVideoFullscreen: (Boolean) -> Unit = {},
    store: CharkleAppStore,
    onAssetUpdated: (AssetDto) -> Unit,
    modifier: Modifier = Modifier
) {
    val scheme = MaterialTheme.colorScheme
    val context = LocalContext.current
    val activity = remember(context) { context.findHostActivity() }
    val fullscreenHost = LocalFullscreenVideoHost.current
    val reduceMotion = LocalCharkleReduceMotion.current
    val coroutineScope = rememberCoroutineScope()

    var activeController by remember(asset.id) { mutableStateOf<CharkleVideoPlayerController?>(null) }
    var capturingCover by remember(asset.id) { mutableStateOf(false) }
    var manualOverrideFullscreen by remember(asset.id) { mutableStateOf<Boolean?>(null) }

    val syncedClips = remember(asset.richMetadata?.videoClipAnnotations) {
        asset.richMetadata?.videoClipAnnotations
            .orEmpty()
            .sortedWith(compareBy({ it.startSeconds }, { it.endSeconds }))
    }

    val sessionKey = remember(asset.id, videoFile?.absolutePath, asset.updatedAt) {
        "local-vid:${asset.id}:${videoFile?.absolutePath.orEmpty()}:${asset.updatedAt}"
    }
    val isInFullscreen = fullscreenHost?.isSessionActive(sessionKey) == true

    LaunchedEffect(asset.id, videoFile?.absolutePath, isActivePage) {
        if (videoFile != null && isActivePage) {
            store.touchActiveOriginal(asset.id)
        }
    }

    DisposableEffect(activity, sessionKey) {
        onDispose {
            if (fullscreenHost?.isSessionActive(sessionKey) == true) {
                fullscreenHost.exitFullscreen(notifyCaller = false)
            }
            if (manualOverrideFullscreen == false) {
                activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            }
        }
    }

    LaunchedEffect(manualOverrideFullscreen, isInFullscreen, isActivePage) {
        if (!isActivePage || isInFullscreen) return@LaunchedEffect
        if (manualOverrideFullscreen == null) {
            activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
    }

    val topPadding by animateDpAsState(
        targetValue = if (isChromeVisible) 76.dp else 14.dp,
        animationSpec = M3Motion.fastSpatial(reduceMotion),
        label = "localVideoTopPad"
    )
    val bottomPadding by animateDpAsState(
        targetValue = if (isChromeVisible) {
            if (hasFilmstrip) 186.dp else 104.dp
        } else {
            24.dp
        },
        animationSpec = M3Motion.fastSpatial(reduceMotion),
        label = "localVideoBottomPad"
    )

    val stageAspectRatio = remember(
        asset.pixelWidth,
        asset.pixelHeight,
        activeController?.videoWidth,
        activeController?.videoHeight
    ) {
        val w = activeController?.videoWidth?.takeIf { it > 0 } ?: asset.pixelWidth
        val h = activeController?.videoHeight?.takeIf { it > 0 } ?: asset.pixelHeight
        if (w > 0 && h > 0) {
            val raw = w.toFloat() / h.toFloat()
            if (raw < 0.9f) raw.coerceIn(0.68f, 0.9f) else raw.coerceIn(1.33f, 1.95f)
        } else {
            16f / 9f
        }
    }

    fun captureLocalCoverFrame() {
        val ctrl = activeController ?: return
        val file = videoFile ?: return
        if (capturingCover) return
        val posMs = ctrl.player.currentPosition.coerceAtLeast(0L)
        capturingCover = true
        coroutineScope.launch {
            val bytes = withContext(Dispatchers.IO) {
                AndroidVideoMediaHelper.extractLocalVideoFrameJpeg(
                    videoFile = file,
                    positionMs = posMs
                )
            }
            if (bytes != null && bytes.isNotEmpty()) {
                val updated = store.updateAssetCoverImage(
                    assetId = asset.id,
                    jpegBytes = bytes,
                    timestampSeconds = posMs / 1000.0
                )
                if (updated != null) onAssetUpdated(updated)
            } else {
                store.showToast("无法截取当前视频画面", tone = AppToastTone.Warning)
            }
            capturingCover = false
        }
    }

    fun buildLocalFullscreenPayload(ctrl: CharkleVideoPlayerController): NativeFullscreenVideoPayload {
        return NativeFullscreenVideoPayload(
            sessionKey = sessionKey,
            title = asset.title,
            subtitleBadge = "本地视频",
            controller = ctrl,
            fallbackWidth = asset.pixelWidth,
            fallbackHeight = asset.pixelHeight,
            clips = syncedClips,
            autoRotateEnabled = autoRotateVideoFullscreen,
            onToggleAutoRotate = onToggleAutoRotateVideoFullscreen,
            onCaptureCoverFrame = { captureLocalCoverFrame() },
            isCapturingCover = capturingCover,
            onDismissComplete = {
                manualOverrideFullscreen = false
                if (autoRotateVideoFullscreen) {
                    activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                }
            }
        )
    }

    LaunchedEffect(isInFullscreen, activeController, autoRotateVideoFullscreen, capturingCover, syncedClips) {
        val ctrl = activeController ?: return@LaunchedEffect
        if (isInFullscreen) {
            fullscreenHost.updateNativePayload(buildLocalFullscreenPayload(ctrl))
        }
    }

    val isPortraitVideo = remember(
        activeController?.videoWidth,
        activeController?.videoHeight,
        asset.pixelWidth,
        asset.pixelHeight
    ) {
        resolveFullscreenOrientationTarget(
            videoWidth = activeController?.videoWidth ?: 0,
            videoHeight = activeController?.videoHeight ?: 0,
            fallbackWidth = asset.pixelWidth,
            fallbackHeight = asset.pixelHeight
        ) == FullscreenOrientationTarget.Portrait
    }

    VideoSensorAutoRotateEffect(
        enabled = autoRotateVideoFullscreen && activeController != null,
        isActivePage = isActivePage,
        isFullscreen = isInFullscreen,
        isPortraitVideo = isPortraitVideo,
        manualOverrideFullscreen = manualOverrideFullscreen,
        onSensorAutoSwitch = { decision ->
            manualOverrideFullscreen = decision.nextManualOverride
            val ctrl = activeController
            if (decision.nextFullscreen && !isInFullscreen && ctrl != null) {
                fullscreenHost?.enterNativeFullscreen(buildLocalFullscreenPayload(ctrl))
            } else if (!decision.nextFullscreen && isInFullscreen) {
                fullscreenHost.exitFullscreen(notifyCaller = false)
            }
        }
    )

    Column(
        modifier = modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(top = topPadding.coerceAtLeast(0.dp), bottom = bottomPadding.coerceAtLeast(0.dp))
            .padding(horizontal = 14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .aspectRatio(stageAspectRatio)
                .clip(M3Radii.LargeShape)
                .background(Color(0xFF0B0C0E))
                .border(0.75.dp, scheme.outlineVariant, M3Radii.LargeShape),
            contentAlignment = Alignment.Center
        ) {
            val posterBackdrop: @Composable () -> Unit = {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color(0xFF0B0C0E))
                ) {
                    if (coverThumbFile != null) {
                        AsyncImage(
                            model = coverThumbFile,
                            contentDescription = asset.title,
                            contentScale = ContentScale.Crop,
                            modifier = Modifier.fillMaxSize()
                        )
                    }
                }
            }

            if (videoFile != null) {
                ManagedCharkleVideoPlayer(
                    sourceKey = "localVideo:${videoFile.absolutePath}:${asset.updatedAt}",
                    source = CharklePlayerSource.LocalFile(videoFile),
                    preferredQualityMode = "auto",
                    isActivePage = isActivePage,
                    detachedToFullscreen = isInFullscreen,
                    clips = syncedClips,
                    autoRotateEnabled = autoRotateVideoFullscreen,
                    onToggleAutoRotate = onToggleAutoRotateVideoFullscreen,
                    onControllerChanged = { activeController = it },
                    onEnterFullscreen = { ctrl ->
                        manualOverrideFullscreen = true
                        fullscreenHost?.enterNativeFullscreen(buildLocalFullscreenPayload(ctrl))
                    },
                    onCaptureCoverFrame = { captureLocalCoverFrame() },
                    isCapturingCover = capturingCover,
                    canSwitchToEmbed = false,
                    onSwitchToEmbed = null,
                    onOpenDownloadQualitySheet = null,
                    isLocalVideoBookmark = false,
                    signInPlatform = null,
                    onRequestSignInPlatform = null,
                    onAllNativeSourcesFailed = {
                        store.showToast("视频播放失败，请检查文件完整性", tone = AppToastTone.Error)
                    },
                    shutterContent = posterBackdrop,
                    modifier = Modifier.fillMaxSize()
                )
            } else {
                posterBackdrop()
                Surface(shape = CircleShape, color = Color(0xCC121418)) {
                    Row(
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        FluentSpinner(size = 16.dp, strokeWidth = 2.dp, color = Color.White)
                        Text("正在加载本地视频…", style = MaterialTheme.typography.labelMedium, color = Color.White)
                    }
                }
            }
        }

        VideoClipAnnotationSection(
            asset = asset,
            player = activeController?.player,
            localVideoFile = videoFile,
            fallbackDurationSeconds = asset.durationSeconds,
            store = store,
            onAssetUpdated = onAssetUpdated
        )
    }
}

@Composable
internal fun ManagedCharkleVideoPlayer(
    sourceKey: String,
    source: CharklePlayerSource,
    preferredQualityMode: String,
    isActivePage: Boolean,
    detachedToFullscreen: Boolean,
    clips: List<com.charkle.android.core.VideoClipAnnotationDto>,
    autoRotateEnabled: Boolean,
    onToggleAutoRotate: (Boolean) -> Unit,
    onControllerChanged: (CharkleVideoPlayerController?) -> Unit,
    onEnterFullscreen: (CharkleVideoPlayerController) -> Unit,
    onCaptureCoverFrame: (() -> Unit)?,
    isCapturingCover: Boolean,
    canSwitchToEmbed: Boolean,
    onSwitchToEmbed: (() -> Unit)?,
    onOpenDownloadQualitySheet: (() -> Unit)?,
    isLocalVideoBookmark: Boolean,
    signInPlatform: String?,
    onRequestSignInPlatform: ((String) -> Unit)?,
    onAllNativeSourcesFailed: () -> Unit,
    shutterContent: @Composable () -> Unit,
    modifier: Modifier = Modifier
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val latestIsActive by rememberUpdatedState(isActivePage)
    val latestOnControllerChanged by rememberUpdatedState(onControllerChanged)
    val latestOnFailed by rememberUpdatedState(onAllNativeSourcesFailed)

    val controller = remember(sourceKey) {
        CharkleVideoPlayerController(
            context = context,
            source = source,
            preferredQualityMode = preferredQualityMode,
            initialPlayWhenReady = isActivePage,
            onAllNativeSourcesFailed = { latestOnFailed() }
        )
    }

    LaunchedEffect(controller, isActivePage) {
        controller.setActivePage(isActivePage)
    }

    DisposableEffect(lifecycleOwner, controller) {
        latestOnControllerChanged(controller)
        var resumeOnForeground = false
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_PAUSE -> {
                    if (controller.player.isPlaying || controller.player.playWhenReady) {
                        resumeOnForeground = true
                    }
                    controller.pause()
                }
                Lifecycle.Event.ON_STOP -> controller.pause()
                Lifecycle.Event.ON_RESUME -> {
                    if (resumeOnForeground && latestIsActive) {
                        controller.play()
                    }
                    resumeOnForeground = false
                }
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)

        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
            latestOnControllerChanged(null)
            controller.release()
        }
    }

    CharkleInlineVideoPlayer(
        controller = controller,
        detachedToFullscreen = detachedToFullscreen,
        clips = clips,
        autoRotateEnabled = autoRotateEnabled,
        onToggleAutoRotate = onToggleAutoRotate,
        onEnterFullscreen = { onEnterFullscreen(controller) },
        onCaptureCoverFrame = onCaptureCoverFrame,
        isCapturingCover = isCapturingCover,
        canSwitchToEmbed = canSwitchToEmbed,
        onSwitchToEmbed = onSwitchToEmbed,
        onOpenDownloadQualitySheet = onOpenDownloadQualitySheet,
        isLocalVideoBookmark = isLocalVideoBookmark,
        signInPlatform = signInPlatform,
        onRequestSignInPlatform = onRequestSignInPlatform,
        shutterContent = shutterContent,
        modifier = modifier
    )
}

/**
 * Tier 2 Official Embedded Player (`YouTube` / `Bilibili` / `Vimeo` / `Dailymotion`) loaded via
 * `loadDataWithBaseURL(embed.referer, embed.embedHtml, ...)` to preserve `Referer` / `origin`
 * headers, route fullscreen into `LocalFullscreenVideoHost` (with auto-landscape & immersive bars),
 * route external clicks to Chrome Custom Tabs, and safely pause/destroy on pager switch or dispose.
 */
@SuppressLint("SetJavaScriptEnabled")
@Composable
internal fun EmbeddedVideoWebViewPlayer(
    title: String,
    embed: VideoEmbedPlayerDto,
    fallbackWidth: Int,
    fallbackHeight: Int,
    isActivePage: Boolean,
    onOpenExternalUrl: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    val lifecycleOwner = LocalLifecycleOwner.current
    val fullscreenHost = LocalFullscreenVideoHost.current
    val latestOnOpenExternal by rememberUpdatedState(onOpenExternalUrl)
    var webViewRef by remember(embed.url) { mutableStateOf<WebView?>(null) }
    var destroyed by remember(embed.url) { mutableStateOf(false) }
    var customFullscreenView by remember(embed.url) { mutableStateOf<View?>(null) }
    var customFullscreenCallback by remember(embed.url) { mutableStateOf<WebChromeClient.CustomViewCallback?>(null) }

    val initialOrientation = remember(fallbackWidth, fallbackHeight) {
        resolveFullscreenOrientationTarget(
            videoWidth = fallbackWidth,
            videoHeight = fallbackHeight
        )
    }

    LaunchedEffect(webViewRef, isActivePage) {
        val view = webViewRef ?: return@LaunchedEffect
        if (destroyed) return@LaunchedEffect
        if (isActivePage) {
            runCatching { view.onResume() }
        } else {
            runCatching {
                view.evaluateJavascript(
                    "(function(){document.querySelectorAll('video,audio').forEach(function(m){try{m.pause();}catch(e){}});})();",
                    null
                )
                view.onPause()
            }
        }
    }

    DisposableEffect(lifecycleOwner, embed.url) {
        val observer = LifecycleEventObserver { _, event ->
            val view = webViewRef ?: return@LifecycleEventObserver
            if (destroyed) return@LifecycleEventObserver
            when (event) {
                Lifecycle.Event.ON_PAUSE, Lifecycle.Event.ON_STOP -> runCatching { view.onPause() }
                Lifecycle.Event.ON_RESUME -> if (isActivePage) runCatching { view.onResume() }
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)

        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
            if (customFullscreenView != null && fullscreenHost != null) {
                fullscreenHost.exitFullscreen(notifyCaller = false)
            }
            runCatching { customFullscreenCallback?.onCustomViewHidden() }
            customFullscreenCallback = null
            customFullscreenView = null
            val view = webViewRef
            if (view != null && !destroyed) {
                destroyed = true
                tearDownEmbedWebView(view)
                webViewRef = null
            }
        }
    }

    AndroidView(
        modifier = modifier,
        factory = { ctx ->
            WebView(ctx).apply {
                setBackgroundColor(android.graphics.Color.BLACK)
                val cm = CookieManager.getInstance()
                cm.setAcceptCookie(true)
                cm.setAcceptThirdPartyCookies(this, true)
                settings.javaScriptEnabled = true
                settings.domStorageEnabled = true
                settings.mediaPlaybackRequiresUserGesture = false
                settings.loadWithOverviewMode = true
                settings.useWideViewPort = true
                settings.userAgentString = embed.userAgent?.takeIf { it.isNotBlank() } ?: EMBED_PLAYER_UA

                webChromeClient = object : WebChromeClient() {
                    override fun onShowCustomView(view: View?, callback: CustomViewCallback?) {
                        if (view == null) {
                            callback?.onCustomViewHidden()
                            return
                        }
                        customFullscreenCallback?.onCustomViewHidden()
                        customFullscreenView = view
                        customFullscreenCallback = callback
                        if (fullscreenHost != null) {
                            fullscreenHost.enterWebFullscreen(
                                title = title,
                                customView = view,
                                initialOrientation = initialOrientation,
                                onDismiss = {
                                    runCatching { customFullscreenCallback?.onCustomViewHidden() }
                                    customFullscreenCallback = null
                                    customFullscreenView = null
                                }
                            )
                        }
                    }

                    override fun onHideCustomView() {
                        if (fullscreenHost != null && customFullscreenView != null) {
                            fullscreenHost.exitFullscreen(notifyCaller = false)
                        }
                        customFullscreenView = null
                        customFullscreenCallback = null
                    }
                }

                webViewClient = object : WebViewClient() {
                    override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                        val reqUrl = request?.url?.toString() ?: return false
                        if (request.isForMainFrame) {
                            if (reqUrl.equals("about:blank", ignoreCase = true) ||
                                reqUrl.startsWith(embed.referer, ignoreCase = true) ||
                                isAllowedVideoEmbedUrl(reqUrl)
                            ) {
                                return false
                            }
                            if (reqUrl.startsWith("https://", ignoreCase = true) ||
                                reqUrl.startsWith("http://", ignoreCase = true)
                            ) {
                                latestOnOpenExternal(reqUrl)
                            }
                            return true
                        }
                        return false
                    }
                }

                webViewRef = this
                val baseUrl = embed.referer.takeIf { it.startsWith("https://", ignoreCase = true) }
                    ?: "https://charkle.app/"
                loadDataWithBaseURL(baseUrl, embed.embedHtml, "text/html", "UTF-8", null)
            }
        },
        onRelease = { view ->
            if (!destroyed) {
                destroyed = true
                tearDownEmbedWebView(view)
                webViewRef = null
            }
        }
    )

    // Safety fallback if rendered outside `LocalFullscreenVideoHost`
    val fsView = customFullscreenView
    if (fsView != null && fullscreenHost == null) {
        Dialog(
            onDismissRequest = {
                runCatching { customFullscreenCallback?.onCustomViewHidden() }
                customFullscreenCallback = null
                customFullscreenView = null
            },
            properties = DialogProperties(
                usePlatformDefaultWidth = false,
                decorFitsSystemWindows = false
            )
        ) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color.Black)
            ) {
                AndroidView(
                    factory = { ctx ->
                        FrameLayout(ctx).apply {
                            (fsView.parent as? ViewGroup)?.removeView(fsView)
                            addView(
                                fsView,
                                FrameLayout.LayoutParams(
                                    ViewGroup.LayoutParams.MATCH_PARENT,
                                    ViewGroup.LayoutParams.MATCH_PARENT
                                )
                            )
                        }
                    },
                    onRelease = { container ->
                        container.removeAllViews()
                    },
                    modifier = Modifier.fillMaxSize()
                )
            }
        }
    }
}

private fun tearDownEmbedWebView(view: WebView) {
    runCatching {
        view.stopLoading()
        view.onPause()
        view.loadUrl("about:blank")
        view.clearHistory()
        view.removeAllViews()
        (view.parent as? ViewGroup)?.removeView(view)
        view.destroy()
    }
}

@Composable
private fun CinemaOverlayPill(
    label: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    enabled: Boolean = true,
    onClick: () -> Unit
) {
    Surface(
        shape = CircleShape,
        color = Color(0xB80E1014),
        modifier = Modifier
            .border(0.5.dp, Color.White.copy(alpha = 0.2f), CircleShape)
            .clip(CircleShape)
            .clickable(enabled = enabled, onClick = onClick)
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 9.dp, vertical = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = Color.White,
                modifier = Modifier.size(13.dp)
            )
            Text(
                text = label,
                style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.Medium),
                color = Color.White
            )
        }
    }
}

@Composable
private fun VideoMetaBadge(
    text: String,
    tint: Color,
    bg: Color,
    icon: androidx.compose.ui.graphics.vector.ImageVector? = null,
    monospace: Boolean = false
) {
    Surface(
        shape = CircleShape,
        color = bg
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            if (icon != null) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = tint,
                    modifier = Modifier.size(13.dp)
                )
            }
            Text(
                text = text,
                style = MaterialTheme.typography.labelSmall.copy(
                    fontWeight = FontWeight.SemiBold,
                    fontFamily = if (monospace) FontFamily.Monospace else FontFamily.Default
                ),
                color = tint,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

private fun copyTextToClipboard(context: Context, label: String, text: String) {
    val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
    cm?.setPrimaryClip(ClipData.newPlainText(label, text))
}
