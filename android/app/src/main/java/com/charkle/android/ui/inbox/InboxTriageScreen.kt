@file:OptIn(ExperimentalMaterial3Api::class)

package com.charkle.android.ui.inbox

import android.content.pm.ActivityInfo
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.staggeredgrid.LazyVerticalStaggeredGrid
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridCells
import androidx.compose.foundation.lazy.staggeredgrid.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DriveFileMove
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.AudioFile
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.ColorLens
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.GridView
import androidx.compose.material.icons.rounded.Image
import androidx.compose.material.icons.rounded.Language
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.PlayCircleOutline
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.StarBorder
import androidx.compose.material.icons.rounded.Style
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material.icons.rounded.Videocam
import androidx.compose.material.icons.rounded.ViewInAr
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import coil3.request.ImageRequest
import com.charkle.android.core.AssetDto
import com.charkle.android.core.FolderDto
import com.charkle.android.core.FolderSuggestionDto
import com.charkle.android.core.VideoStreamPlaybackPlanDto
import com.charkle.android.core.documentFormatLabel
import com.charkle.android.core.formatVideoDurationText
import com.charkle.android.core.hasPlayableBoundVideo
import com.charkle.android.core.isAllowedVideoEmbedUrl
import com.charkle.android.core.isSwatchAsset
import com.charkle.android.core.isVideoBookmarkAsset
import com.charkle.android.core.primaryVideoAttachment
import com.charkle.android.designsystem.AmbientTintVariant
import com.charkle.android.designsystem.CharkleDuotoneIcon
import com.charkle.android.designsystem.EmptyVignetteKind
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentCardDivider
import com.charkle.android.designsystem.FluentFilterChip
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentMotion
import com.charkle.android.designsystem.FluentProgressBar
import com.charkle.android.designsystem.FluentSectionCard
import com.charkle.android.designsystem.FluentSegmentOption
import com.charkle.android.designsystem.FluentSegmentedControl
import com.charkle.android.designsystem.FluentSheetDragHandle
import com.charkle.android.designsystem.FluentSpinner
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.M3ConnectedAction
import com.charkle.android.designsystem.M3ConnectedButtonGroup
import com.charkle.android.designsystem.M3Motion
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.MiniatureEmptyState
import com.charkle.android.designsystem.parseHexColor
import com.charkle.android.designsystem.rememberAssetPreviewFile
import com.charkle.android.designsystem.rememberAssetThumbnailFile
import com.charkle.android.designsystem.rememberM3AmbientTintBrush
import com.charkle.android.store.AppToastTone
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import com.charkle.android.ui.detail.EmbeddedVideoWebViewPlayer
import com.charkle.android.ui.detail.ManagedCharkleVideoPlayer
import com.charkle.android.ui.detail.VideoDownloadBottomSheet
import com.charkle.android.ui.detail.VideoPlatformCookieLoginDialog
import com.charkle.android.ui.detail.openUrlInCustomTab
import com.charkle.android.ui.detail.player.CharklePlayerSource
import com.charkle.android.ui.detail.player.CharkleVideoPlayerController
import com.charkle.android.ui.detail.player.LocalFullscreenVideoHost
import com.charkle.android.ui.detail.player.NativeFullscreenVideoPayload
import com.charkle.android.ui.detail.player.findHostActivity
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.math.abs

internal enum class InboxHeroMediaKind {
    VideoBookmark,
    LocalVideo,
    DirectImage,
    PosterAsset
}

internal enum class InboxVideoPlaybackTier {
    Resolving,
    LocalFile,
    OnlineStream,
    EmbeddedWebView,
    Fallback
}

internal fun classifyInboxHeroMedia(asset: AssetDto): InboxHeroMediaKind {
    return when {
        isVideoBookmarkAsset(asset) -> InboxHeroMediaKind.VideoBookmark
        asset.mediaKind == "video" -> InboxHeroMediaKind.LocalVideo
        asset.mediaKind == "image" || asset.mediaKind == "animatedImage" -> InboxHeroMediaKind.DirectImage
        else -> InboxHeroMediaKind.PosterAsset
    }
}

internal fun resolveInboxVideoPlaybackTier(
    isLocalOnlyVideo: Boolean,
    hasBoundLocalVideo: Boolean,
    localVideoResolved: Boolean,
    loadingLocalVideo: Boolean,
    preferEmbedPlayer: Boolean,
    nativeOnlineFailed: Boolean,
    hasNativeOnlineStreams: Boolean,
    hasValidEmbed: Boolean,
    resolvingOnlinePlan: Boolean,
    hasOnlinePlanAttempted: Boolean,
    isPlaybackActive: Boolean
): InboxVideoPlaybackTier {
    if (isLocalOnlyVideo) {
        return when {
            localVideoResolved -> InboxVideoPlaybackTier.LocalFile
            loadingLocalVideo -> InboxVideoPlaybackTier.Resolving
            else -> InboxVideoPlaybackTier.Fallback
        }
    }
    return when {
        hasBoundLocalVideo && localVideoResolved -> InboxVideoPlaybackTier.LocalFile
        hasBoundLocalVideo && loadingLocalVideo -> InboxVideoPlaybackTier.Resolving
        !preferEmbedPlayer && !nativeOnlineFailed && hasNativeOnlineStreams -> InboxVideoPlaybackTier.OnlineStream
        hasValidEmbed -> InboxVideoPlaybackTier.EmbeddedWebView
        resolvingOnlinePlan || (!hasOnlinePlanAttempted && isPlaybackActive) -> InboxVideoPlaybackTier.Resolving
        else -> InboxVideoPlaybackTier.Fallback
    }
}

/**
 * Native Android Material 3 Inbox Triage Stage:
 * - Focus Triage Mode: Interactive horizontal swipe-card deck (swipe right to archive into recommended/recent folder,
 *   swipe left to skip to next card) + automatic inline video playback for local videos and online video bookmarks +
 *   subtle artwork ambient glow + 1-tap Color-Proofing + M3 Connected Action Dock.
 * - Grid Overview Mode: Sticky M3 quick-archive folder pill strip + `12dp` pure-image masonry grid.
 */
@Composable
fun InboxTriageScreen(
    state: CharkleUiState,
    store: CharkleAppStore,
    onOpenAsset: (AssetDto) -> Unit,
    onOpenCapture: () -> Unit,
    isExpandedWidth: Boolean = false,
    isForegroundActive: Boolean = true,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val reduceMotion = LocalCharkleReduceMotion.current
    val haptics = LocalHapticFeedback.current
    val density = LocalDensity.current

    var isGridMode by remember { mutableStateOf(false) }
    var colorProofing by remember { mutableStateOf(state.defaultColorProofing) }
    var focusedAssetId by remember { mutableStateOf<String?>(null) }
    var lastValidIndex by remember { mutableIntStateOf(0) }
    var showFolderPicker by remember { mutableStateOf(false) }
    var suggestion by remember { mutableStateOf<FolderSuggestionDto?>(null) }

    val inbox = state.inboxAssets
    val safeIndex = remember(inbox, focusedAssetId, lastValidIndex) {
        if (inbox.isEmpty()) 0
        else {
            val byId = focusedAssetId?.let { id -> inbox.indexOfFirst { it.id == id } } ?: -1
            if (byId >= 0) byId else lastValidIndex.coerceIn(0, inbox.lastIndex)
        }
    }
    val activeAsset = inbox.getOrNull(safeIndex)

    LaunchedEffect(activeAsset?.id, safeIndex) {
        focusedAssetId = activeAsset?.id
        lastValidIndex = safeIndex
    }

    LaunchedEffect(activeAsset?.id, state.folders) {
        suggestion = null
        val target = activeAsset ?: return@LaunchedEffect
        val loaded = store.loadFolderSuggestion(target.id)
        if (focusedAssetId == target.id) {
            suggestion = loaded
        }
    }

    val validSuggestion = remember(suggestion, state.folders) {
        val rec = suggestion ?: return@remember null
        val liveFolder = state.folders.firstOrNull {
            it.id.equals(rec.folderId, ignoreCase = true)
        } ?: return@remember null
        rec.copy(folderId = liveFolder.id, folderName = liveFolder.name)
    }

    val defaultArchiveFolder: FolderDto? = remember(validSuggestion, state.recentFolderIds, state.folders) {
        if (validSuggestion != null) {
            state.folders.firstOrNull { it.id.equals(validSuggestion.folderId, ignoreCase = true) }
        } else {
            val recentId = state.recentFolderIds.firstOrNull()
            recentId?.let { rid ->
                state.folders.firstOrNull { it.id.equals(rid, ignoreCase = true) }
            } ?: state.folders.firstOrNull()
        }
    }

    val bottomClearance = if (isExpandedWidth) 16.dp else 94.dp

    if (inbox.isEmpty()) {
        Box(
            modifier = modifier
                .fillMaxSize()
                .background(scheme.background)
                .padding(bottom = if (isExpandedWidth) 0.dp else 56.dp),
            contentAlignment = Alignment.Center
        ) {
            MiniatureEmptyState(
                kind = EmptyVignetteKind.InboxZero,
                title = "收件箱已清空",
                subtitle = "新采集或从其他应用系统分享存入的灵感会先出现在这里，等待一键滑动归档。",
                actionLabel = "导入素材",
                onAction = onOpenCapture
            )
        }
        return
    }

    val focused = activeAsset ?: return

    fun skipToNextAsset() {
        if (inbox.size > 1) {
            val nextIdx = (safeIndex + 1) % inbox.size
            lastValidIndex = nextIdx
            focusedAssetId = inbox[nextIdx].id
        }
    }

    fun archiveFocusedToDefaultOrPick() {
        val target = defaultArchiveFolder
        if (target != null) {
            store.moveAssetsToFolder(listOf(focused.id), target.id, target.name)
        } else {
            showFolderPicker = true
        }
    }

    if (isGridMode) {
        val gridCols = state.columnCount.coerceIn(
            if (isExpandedWidth) 2 else 1,
            if (isExpandedWidth) 7 else 5
        )
        Column(
            modifier = modifier
                .fillMaxSize()
                .background(scheme.background)
        ) {
            M3InboxModeToolbar(
                currentIndex = safeIndex,
                totalCount = inbox.size,
                isGridMode = true,
                colorProofing = colorProofing,
                onToggleColorProofing = { colorProofing = !colorProofing },
                onSelectMode = { isGridMode = it }
            )

            // Sticky M3 Quick-Archive Folder Pill Row
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 12.dp, vertical = 6.dp)
            ) {
                if (validSuggestion != null) {
                    FluentFilterChip(
                        label = "推荐 ${validSuggestion.folderName}",
                        selected = true,
                        leadingIcon = Icons.Rounded.AutoAwesome,
                        onClick = {
                            store.moveAssetsToFolder(
                                listOf(focused.id),
                                validSuggestion.folderId,
                                validSuggestion.folderName
                            )
                        }
                    )
                }
                state.folders.take(8).forEach { folder ->
                    Surface(
                        onClick = {
                            store.moveAssetsToFolder(listOf(focused.id), folder.id, folder.name)
                        },
                        shape = CircleShape,
                        color = scheme.surfaceContainerLow,
                        modifier = Modifier.border(0.75.dp, scheme.outlineVariant, CircleShape)
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 7.dp)
                        ) {
                            CharkleDuotoneIcon(
                                name = "folder",
                                contentDescription = null,
                                customHex = folder.colorHex,
                                modifier = Modifier.size(15.dp)
                            )
                            Text(
                                text = folder.name,
                                style = MaterialTheme.typography.labelMedium,
                                color = scheme.onSurface,
                                maxLines = 1
                            )
                        }
                    }
                }
                FluentButton(
                    onClick = { showFolderPicker = true },
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Xs
                ) {
                    Icon(Icons.Rounded.FolderOpen, contentDescription = null, modifier = Modifier.size(15.dp))
                    Text("全部目录", style = MaterialTheme.typography.labelMedium)
                }
            }

            LazyVerticalStaggeredGrid(
                columns = StaggeredGridCells.Fixed(gridCols),
                modifier = Modifier.weight(1f),
                contentPadding = PaddingValues(
                    start = 10.dp,
                    end = 10.dp,
                    top = 4.dp,
                    bottom = bottomClearance + 12.dp
                ),
                verticalItemSpacing = 8.dp,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                items(inbox, key = { it.id }, contentType = { it.mediaKind }) { item ->
                    M3InboxGridCard(
                        item = item,
                        store = store,
                        onClick = { onOpenAsset(item) }
                    )
                }
            }
        }
    } else {
        // =========================================================================
        // FOCUS TRIAGE DECK: Horizontal Swipe-to-Archive / Swipe-to-Skip + M3 Dock
        // =========================================================================
        val ambientBrush = rememberM3AmbientTintBrush(
            dominantHex = focused.primarySwatchHex,
            isDark = c.isDark,
            variant = AmbientTintVariant.QuickLook,
            colorProofingEnabled = colorProofing
        )
        val queueProgress = (safeIndex + 1f) / inbox.size.coerceAtLeast(1).toFloat()
        val swipeThresholdPx = with(density) { 96.dp.toPx() }

        var rawDragX by remember(focused.id) { mutableFloatStateOf(0f) }
        var thresholdHapticFired by remember(focused.id) { mutableStateOf(false) }
        val animatedDragX by animateFloatAsState(
            targetValue = rawDragX,
            animationSpec = M3Motion.defaultSpatial(reduceMotion),
            label = "inboxSwipeDragX"
        )
        val latestArchiveAction by rememberUpdatedState(::archiveFocusedToDefaultOrPick)
        val latestSkipAction by rememberUpdatedState(::skipToNextAsset)

        Box(
            modifier = modifier
                .fillMaxSize()
                .background(scheme.background)
                .background(ambientBrush)
        ) {
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(bottom = bottomClearance),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                M3InboxModeToolbar(
                    currentIndex = safeIndex,
                    totalCount = inbox.size,
                    isGridMode = false,
                    colorProofing = colorProofing,
                    onToggleColorProofing = { colorProofing = !colorProofing },
                    onSelectMode = { isGridMode = it }
                )

                // Swipeable Hero Artwork / Auto-Loading Video Card (`20dp` M3 Large Shape)
                AnimatedContent(
                    targetState = focused,
                    contentKey = { it.id },
                    transitionSpec = {
                        (fadeIn(FluentMotion.fastSpec(reduceMotion)) +
                            scaleIn(
                                initialScale = 0.96f,
                                animationSpec = FluentMotion.fastSpec(reduceMotion)
                            )) togetherWith fadeOut(FluentMotion.exitSpec(reduceMotion))
                    },
                    label = "m3InboxHero",
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp)
                ) { heroAsset ->
                    val heroKind = remember(
                        heroAsset.id,
                        heroAsset.mediaKind,
                        heroAsset.fileName,
                        heroAsset.mimeType,
                        heroAsset.sourceUrl,
                        heroAsset.isLocalOriginalCached,
                        heroAsset.driveFileId,
                        heroAsset.richMetadata
                    ) {
                        classifyInboxHeroMedia(heroAsset)
                    }
                    val isVideoCard = heroKind == InboxHeroMediaKind.VideoBookmark ||
                        heroKind == InboxHeroMediaKind.LocalVideo
                    val swipeProgress = (animatedDragX / swipeThresholdPx).coerceIn(-1.25f, 1.25f)

                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .graphicsLayer {
                                translationX = animatedDragX
                                rotationZ = if (reduceMotion) 0f else (swipeProgress * 4.2f)
                            }
                            .clip(M3Radii.LargeShape)
                            .background(if (isVideoCard) Color(0xFF0B0C0E) else scheme.surfaceContainer)
                            .border(0.75.dp, scheme.outlineVariant, M3Radii.LargeShape)
                            .pointerInput(heroAsset.id, inbox.size) {
                                detectHorizontalDragGestures(
                                    onDragStart = {
                                        thresholdHapticFired = false
                                    },
                                    onHorizontalDrag = { change, dragAmount ->
                                        change.consume()
                                        rawDragX += dragAmount
                                        val crossed = abs(rawDragX) >= swipeThresholdPx
                                        if (crossed && !thresholdHapticFired) {
                                            thresholdHapticFired = true
                                            haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                        } else if (!crossed) {
                                            thresholdHapticFired = false
                                        }
                                    },
                                    onDragCancel = {
                                        rawDragX = 0f
                                        thresholdHapticFired = false
                                    },
                                    onDragEnd = {
                                        when {
                                            rawDragX >= swipeThresholdPx -> {
                                                rawDragX = 0f
                                                latestArchiveAction()
                                            }
                                            rawDragX <= -swipeThresholdPx && inbox.size > 1 -> {
                                                rawDragX = 0f
                                                latestSkipAction()
                                            }
                                            else -> {
                                                rawDragX = 0f
                                            }
                                        }
                                        thresholdHapticFired = false
                                    }
                                )
                            }
                            .then(
                                if (isVideoCard) Modifier else Modifier.clickable { onOpenAsset(heroAsset) }
                            )
                    ) {
                        if (isVideoCard) {
                            InboxVideoHeroContent(
                                asset = heroAsset,
                                isLocalOnlyVideo = heroKind == InboxHeroMediaKind.LocalVideo,
                                isPlaybackActive = isForegroundActive && heroAsset.id == focused.id,
                                autoRotateVideoFullscreen = state.autoRotateVideoFullscreen,
                                preferredVideoQualityMode = state.preferredVideoQualityMode,
                                onToggleAutoRotateVideoFullscreen = { store.setAutoRotateVideoFullscreen(it) },
                                store = store,
                                onOpenAsset = { onOpenAsset(heroAsset) }
                            )
                        } else {
                            InboxStaticHeroContent(
                                asset = heroAsset,
                                heroKind = heroKind,
                                store = store
                            )
                        }

                        // Live Horizontal Swipe Gesture Cue Pill
                        if (abs(animatedDragX) > 18f) {
                            val isArchivingRight = animatedDragX > 0f
                            Surface(
                                shape = CircleShape,
                                color = if (isArchivingRight) scheme.primary else scheme.inverseSurface,
                                contentColor = if (isArchivingRight) scheme.onPrimary else scheme.inverseOnSurface,
                                shadowElevation = 6.dp,
                                modifier = Modifier
                                    .align(if (isArchivingRight) Alignment.TopStart else Alignment.TopEnd)
                                    .padding(14.dp)
                            ) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp)
                                ) {
                                    Icon(
                                        imageVector = if (isArchivingRight) {
                                            Icons.AutoMirrored.Rounded.DriveFileMove
                                        } else {
                                            Icons.Rounded.SkipNext
                                        },
                                        contentDescription = null,
                                        modifier = Modifier.size(17.dp)
                                    )
                                    Text(
                                        text = if (isArchivingRight) {
                                            defaultArchiveFolder?.let { "归入「${it.name}」" } ?: "选择目录归档"
                                        } else {
                                            "跳过下一张"
                                        },
                                        style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold)
                                    )
                                }
                            }
                        }
                    }
                }

                // Expressive Wavy Queue Progress
                FluentProgressBar(
                    progress = queueProgress,
                    modifier = Modifier.padding(horizontal = 18.dp)
                )

                // Thumb-Zone M3 Triage Action Dock
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    // Primary Archive Row
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        FluentButton(
                            onClick = { archiveFocusedToDefaultOrPick() },
                            variant = FluentButtonVariant.Accent,
                            size = FluentButtonSize.Md,
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(
                                imageVector = if (validSuggestion != null) {
                                    Icons.Rounded.AutoAwesome
                                } else {
                                    Icons.AutoMirrored.Rounded.DriveFileMove
                                },
                                contentDescription = null,
                                modifier = Modifier.size(18.dp)
                            )
                            Text(
                                text = when {
                                    validSuggestion != null -> "归入「${validSuggestion.folderName}」"
                                    defaultArchiveFolder != null -> "归入「${defaultArchiveFolder.name}」"
                                    else -> "归入文件夹"
                                },
                                style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }

                        FluentButton(
                            onClick = { showFolderPicker = true },
                            variant = FluentButtonVariant.Standard,
                            size = FluentButtonSize.Md
                        ) {
                            Icon(Icons.Rounded.FolderOpen, contentDescription = null, modifier = Modifier.size(18.dp))
                            Text("选目录", style = MaterialTheme.typography.labelLarge)
                        }
                    }

                    // Secondary M3 Connected Button Group
                    Box(
                        modifier = Modifier.fillMaxWidth(),
                        contentAlignment = Alignment.Center
                    ) {
                        M3ConnectedButtonGroup(
                            actions = listOf(
                                M3ConnectedAction(
                                    id = "trash",
                                    label = "回收站",
                                    icon = Icons.Rounded.DeleteOutline,
                                    contentDescription = "移至回收站",
                                    destructive = true,
                                    onClick = { store.trashAssets(listOf(focused.id)) }
                                ),
                                M3ConnectedAction(
                                    id = "star",
                                    label = "标星",
                                    icon = if (focused.rating > 0) Icons.Rounded.Star else Icons.Rounded.StarBorder,
                                    contentDescription = "标星",
                                    active = focused.rating > 0,
                                    onClick = {
                                        store.setAssetRating(focused.id, if (focused.rating > 0) 0 else 5)
                                    }
                                ),
                                M3ConnectedAction(
                                    id = "offline",
                                    label = if (focused.pinnedOffline) "已置顶" else "离线",
                                    icon = Icons.Rounded.PushPin,
                                    contentDescription = "离线置顶",
                                    active = focused.pinnedOffline,
                                    onClick = { store.toggleOfflinePin(focused) }
                                ),
                                M3ConnectedAction(
                                    id = "skip",
                                    label = "下一张",
                                    icon = Icons.Rounded.SkipNext,
                                    contentDescription = "跳过下一张",
                                    enabled = inbox.size > 1,
                                    onClick = { skipToNextAsset() }
                                )
                            ),
                            itemHeight = 40.dp
                        )
                    }
                }
            }
        }
    }

    if (showFolderPicker) {
        ModalBottomSheet(
            onDismissRequest = { showFolderPicker = false },
            shape = M3Radii.SheetTopShape,
            containerColor = scheme.surfaceContainerLow,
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
                Text("归档到文件夹", style = MaterialTheme.typography.titleMedium, color = scheme.onSurface)
                if (state.folders.isEmpty()) {
                    Text(
                        text = "还没有文件夹，请先到底部「目录」页创建文件夹。",
                        style = MaterialTheme.typography.bodyMedium,
                        color = scheme.onSurfaceVariant
                    )
                } else {
                    FluentSectionCard {
                        state.folders.forEachIndexed { idx, folder ->
                            if (idx > 0) FluentCardDivider()
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(12.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clickable {
                                        store.moveAssetsToFolder(listOf(focused.id), folder.id, folder.name)
                                        showFolderPicker = false
                                    }
                                    .padding(horizontal = 16.dp, vertical = 14.dp)
                            ) {
                                CharkleDuotoneIcon(
                                    name = "folder",
                                    contentDescription = null,
                                    customHex = folder.colorHex,
                                    modifier = Modifier.size(20.dp)
                                )
                                Text(
                                    text = folder.name,
                                    style = MaterialTheme.typography.bodyLarge,
                                    color = scheme.onSurface,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f)
                                )
                                Text(
                                    text = "${folder.assetCount} 项",
                                    style = MaterialTheme.typography.labelMedium,
                                    color = scheme.onSurfaceVariant
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

/**
 * Auto-loading inline video stage for Inbox Focus triage cards.
 * Supports local videos (`mediaKind == "video"`), bound-local video bookmarks, and online video
 * bookmarks (Bilibili, YouTube, Douyin, Vimeo, web video pages) with cover shutter fallback,
 * native Media3 DASH/HLS/Progressive streaming, official embed fallback, fullscreen handoff,
 * and a dedicated clickable bottom caption bar that never collides with the video scrubber.
 */
@Composable
private fun InboxVideoHeroContent(
    asset: AssetDto,
    isLocalOnlyVideo: Boolean,
    isPlaybackActive: Boolean,
    autoRotateVideoFullscreen: Boolean,
    preferredVideoQualityMode: String,
    onToggleAutoRotateVideoFullscreen: (Boolean) -> Unit,
    store: CharkleAppStore,
    onOpenAsset: () -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    val context = LocalContext.current
    val activity = remember(context) { context.findHostActivity() }
    val fullscreenHost = LocalFullscreenVideoHost.current

    val coverThumbFile = rememberAssetThumbnailFile(
        store = store,
        assetId = asset.id,
        updatedAt = asset.updatedAt,
        previewTier = true
    )

    val post = asset.richMetadata?.socialPost
    val primaryAttachment = remember(asset) { primaryVideoAttachment(asset) }
    val platformKey = post?.platform?.trim()?.lowercase()
    val hasBoundLocalVideo = !isLocalOnlyVideo && hasPlayableBoundVideo(asset)
    val needsLocalVideo = isLocalOnlyVideo || hasBoundLocalVideo
    val effectiveDuration = remember(asset.durationSeconds, post?.videoDurationSeconds) {
        post?.videoDurationSeconds?.takeIf { it > 0.0 } ?: asset.durationSeconds?.takeIf { it > 0.0 }
    }
    val syncedClips = remember(asset.richMetadata?.videoClipAnnotations) {
        asset.richMetadata?.videoClipAnnotations
            .orEmpty()
            .sortedWith(compareBy({ it.startSeconds }, { it.endSeconds }))
    }

    // Local video file resolution (for standalone local videos and bookmarks with downloaded videos)
    var localVideoFile by remember(asset.id, needsLocalVideo) { mutableStateOf<File?>(null) }
    var loadingLocalVideo by remember(asset.id, needsLocalVideo) { mutableStateOf(needsLocalVideo) }
    var localRetryToken by remember(asset.id) { mutableIntStateOf(0) }
    var resolvedLocalToken by remember(asset.id, needsLocalVideo) { mutableIntStateOf(-1) }

    // Online stream playback plan resolution (for Bilibili / YouTube / Douyin / web video bookmarks)
    var playbackPlan by remember(asset.id, asset.sourceUrl) { mutableStateOf<VideoStreamPlaybackPlanDto?>(null) }
    var resolvedPlanToken by remember(asset.id, asset.sourceUrl) { mutableIntStateOf(-1) }
    var resolvingPlan by remember(asset.id, asset.sourceUrl) { mutableStateOf(false) }
    var planRetryToken by remember(asset.id) { mutableIntStateOf(0) }
    var preferEmbedPlayer by remember(asset.id, planRetryToken) { mutableStateOf(false) }
    var nativeOnlineFailed by remember(asset.id, planRetryToken) { mutableStateOf(false) }
    var postLoginQualityBoost by remember(asset.id) { mutableStateOf(false) }

    var activeController by remember(asset.id) { mutableStateOf<CharkleVideoPlayerController?>(null) }
    var loginDialogPlatform by remember(asset.id) { mutableStateOf<String?>(null) }
    var showDownloadSheet by remember(asset.id) { mutableStateOf(false) }

    val effectivePlaybackActive = isPlaybackActive && loginDialogPlatform == null && !showDownloadSheet

    LaunchedEffect(asset.id, needsLocalVideo, asset.isLocalOriginalCached, effectivePlaybackActive, localRetryToken) {
        if (!needsLocalVideo) {
            localVideoFile = null
            loadingLocalVideo = false
            return@LaunchedEffect
        }
        if (!effectivePlaybackActive) return@LaunchedEffect
        if (localVideoFile != null && localVideoFile?.isFile == true && resolvedLocalToken == localRetryToken) {
            loadingLocalVideo = false
            return@LaunchedEffect
        }
        loadingLocalVideo = true
        val resolved = withContext(Dispatchers.IO) {
            store.resolveStrictOriginalFile(asset.id).getOrNull()
        }
        localVideoFile = resolved
        resolvedLocalToken = localRetryToken
        loadingLocalVideo = false
        if (resolved != null) {
            store.touchActiveOriginal(asset.id)
        }
    }

    val shouldResolveOnlinePlan = !isLocalOnlyVideo &&
        (!hasBoundLocalVideo || (!loadingLocalVideo && localVideoFile == null))

    LaunchedEffect(asset.id, asset.sourceUrl, effectivePlaybackActive, shouldResolveOnlinePlan, planRetryToken) {
        if (!shouldResolveOnlinePlan || !effectivePlaybackActive) return@LaunchedEffect
        if (resolvedPlanToken == planRetryToken && playbackPlan != null) return@LaunchedEffect
        if (planRetryToken == 0) {
            delay(120)
        }
        resolvingPlan = true
        try {
            val plan = store.resolveVideoPlaybackPlan(asset.id)
            playbackPlan = plan
            resolvedPlanToken = planRetryToken
            nativeOnlineFailed = false
        } catch (ce: CancellationException) {
            throw ce
        } catch (_: Throwable) {
            playbackPlan = VideoStreamPlaybackPlanDto(watchUrl = asset.sourceUrl)
            resolvedPlanToken = planRetryToken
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

    val activeTier = resolveInboxVideoPlaybackTier(
        isLocalOnlyVideo = isLocalOnlyVideo,
        hasBoundLocalVideo = hasBoundLocalVideo,
        localVideoResolved = localVideoFile != null,
        loadingLocalVideo = loadingLocalVideo,
        preferEmbedPlayer = preferEmbedPlayer,
        nativeOnlineFailed = nativeOnlineFailed,
        hasNativeOnlineStreams = hasNativeOnlineStreams,
        hasValidEmbed = validEmbed != null,
        resolvingOnlinePlan = resolvingPlan,
        hasOnlinePlanAttempted = resolvedPlanToken == planRetryToken && playbackPlan != null,
        isPlaybackActive = effectivePlaybackActive
    )

    val effectiveSignInPlatform = remember(playbackPlan?.platform, platformKey) {
        val cand = playbackPlan?.platform?.trim()?.lowercase() ?: platformKey
        cand?.takeIf { it == "bilibili" || it == "douyin" }
    }

    val sessionKey = remember(asset.id, activeTier, localVideoFile?.absolutePath, planRetryToken) {
        "inbox-vid:${asset.id}:${activeTier.name}:${localVideoFile?.absolutePath.orEmpty()}:$planRetryToken"
    }
    val isInFullscreen = fullscreenHost?.isSessionActive(sessionKey) == true

    DisposableEffect(activity, sessionKey) {
        onDispose {
            if (fullscreenHost?.isSessionActive(sessionKey) == true) {
                fullscreenHost.exitFullscreen(notifyCaller = false)
            }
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
            clips = syncedClips,
            autoRotateEnabled = autoRotateVideoFullscreen,
            onToggleAutoRotate = onToggleAutoRotateVideoFullscreen,
            canSwitchToEmbed = activeTier == InboxVideoPlaybackTier.OnlineStream && validEmbed != null,
            onSwitchToEmbed = if (validEmbed != null) {
                { preferEmbedPlayer = true }
            } else {
                null
            },
            onOpenDownloadQualitySheet = if (!isLocalOnlyVideo && primaryAttachment != null) {
                { showDownloadSheet = true }
            } else {
                null
            },
            isLocalVideoBookmark = !isLocalOnlyVideo && activeTier == InboxVideoPlaybackTier.LocalFile,
            signInPlatform = effectiveSignInPlatform,
            onRequestSignInPlatform = { plat -> loginDialogPlatform = plat },
            onDismissComplete = {
                activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
            }
        )
    }

    LaunchedEffect(isInFullscreen, activeController, autoRotateVideoFullscreen, syncedClips) {
        val ctrl = activeController ?: return@LaunchedEffect
        if (isInFullscreen) {
            fullscreenHost.updateNativePayload(buildFullscreenPayload(ctrl))
        }
    }

    val posterBackdrop: @Composable () -> Unit = {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(Color(0xFF0B0C0E)),
            contentAlignment = Alignment.Center
        ) {
            if (coverThumbFile != null) {
                val coverRequest = remember(coverThumbFile.absolutePath, asset.updatedAt, context) {
                    ImageRequest.Builder(context)
                        .data(coverThumbFile)
                        .memoryCacheKey("inbox_video_cover:${asset.id}:${asset.updatedAt}")
                        .build()
                }
                AsyncImage(
                    model = coverRequest,
                    contentDescription = asset.title,
                    contentScale = ContentScale.Fit,
                    modifier = Modifier.fillMaxSize()
                )
            } else {
                Icon(
                    imageVector = Icons.Rounded.Videocam,
                    contentDescription = null,
                    tint = Color.White.copy(alpha = 0.28f),
                    modifier = Modifier.size(44.dp)
                )
            }
        }
    }

    Column(modifier = Modifier.fillMaxSize()) {
        // 1. Auto-loading Cinema Stage
        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .background(Color(0xFF0B0C0E)),
            contentAlignment = Alignment.Center
        ) {
            when (activeTier) {
                InboxVideoPlaybackTier.LocalFile -> {
                    val file = localVideoFile
                    if (file != null) {
                        ManagedCharkleVideoPlayer(
                            sourceKey = "inbox-local:${file.absolutePath}",
                            source = CharklePlayerSource.LocalFile(file),
                            preferredQualityMode = preferredVideoQualityMode,
                            isActivePage = effectivePlaybackActive,
                            detachedToFullscreen = isInFullscreen,
                            clips = syncedClips,
                            autoRotateEnabled = autoRotateVideoFullscreen,
                            onToggleAutoRotate = onToggleAutoRotateVideoFullscreen,
                            onControllerChanged = { activeController = it },
                            onEnterFullscreen = { ctrl ->
                                fullscreenHost?.enterNativeFullscreen(buildFullscreenPayload(ctrl))
                            },
                            onCaptureCoverFrame = null,
                            isCapturingCover = false,
                            canSwitchToEmbed = false,
                            onSwitchToEmbed = null,
                            onOpenDownloadQualitySheet = if (!isLocalOnlyVideo && primaryAttachment != null) {
                                { showDownloadSheet = true }
                            } else {
                                null
                            },
                            isLocalVideoBookmark = !isLocalOnlyVideo,
                            signInPlatform = effectiveSignInPlatform,
                            onRequestSignInPlatform = { plat -> loginDialogPlatform = plat },
                            onAllNativeSourcesFailed = {
                                if (!isLocalOnlyVideo) {
                                    localVideoFile = null
                                } else {
                                    store.showToast("本地视频解码异常，可点详情查看原文件", tone = AppToastTone.Error)
                                }
                            },
                            shutterContent = posterBackdrop,
                            modifier = Modifier.fillMaxSize()
                        )
                    }
                }

                InboxVideoPlaybackTier.OnlineStream -> {
                    val plan = playbackPlan
                    if (plan != null) {
                        val effectivePreferredQuality = if (postLoginQualityBoost) "highest" else preferredVideoQualityMode
                        ManagedCharkleVideoPlayer(
                            sourceKey = "inbox-online:${asset.id}:$planRetryToken:${plan.hashCode()}",
                            source = CharklePlayerSource.OnlinePlan(plan),
                            preferredQualityMode = effectivePreferredQuality,
                            isActivePage = effectivePlaybackActive,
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
                                fullscreenHost?.enterNativeFullscreen(buildFullscreenPayload(ctrl))
                            },
                            onCaptureCoverFrame = null,
                            isCapturingCover = false,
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

                InboxVideoPlaybackTier.EmbeddedWebView -> {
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
                            isActivePage = effectivePlaybackActive,
                            onOpenExternalUrl = { url -> openUrlInCustomTab(context, url) },
                            modifier = Modifier.fillMaxSize()
                        )
                        if (hasNativeOnlineStreams) {
                            Surface(
                                shape = CircleShape,
                                color = Color(0xB80E1014),
                                modifier = Modifier
                                    .align(Alignment.TopEnd)
                                    .padding(10.dp)
                                    .border(0.5.dp, Color.White.copy(alpha = 0.2f), CircleShape)
                                    .clip(CircleShape)
                                    .clickable {
                                        nativeOnlineFailed = false
                                        preferEmbedPlayer = false
                                    }
                            ) {
                                Row(
                                    modifier = Modifier.padding(horizontal = 9.dp, vertical = 5.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                                ) {
                                    Icon(
                                        imageVector = Icons.Rounded.SwapHoriz,
                                        contentDescription = null,
                                        tint = Color.White,
                                        modifier = Modifier.size(13.dp)
                                    )
                                    Text(
                                        text = "原生播放",
                                        style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.Medium),
                                        color = Color.White
                                    )
                                }
                            }
                        }
                    }
                }

                InboxVideoPlaybackTier.Resolving -> {
                    posterBackdrop()
                    DisposableEffect(Unit) {
                        activeController = null
                        onDispose { }
                    }
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(Color(0x52000000)),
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
                                    text = if (loadingLocalVideo) "正在加载本地视频…" else "正在加载视频流…",
                                    style = MaterialTheme.typography.labelMedium,
                                    color = Color.White
                                )
                            }
                        }
                    }
                }

                InboxVideoPlaybackTier.Fallback -> {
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
                                    colors = listOf(Color(0x48000000), Color(0xC80B0C0E))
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
                                text = if (isLocalOnlyVideo) "本地视频暂不可用，可重试加载或查看详情" else "视频流暂未就绪，可重试连接或打开详情",
                                style = MaterialTheme.typography.labelMedium,
                                color = Color.White.copy(alpha = 0.92f)
                            )
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                FluentButton(
                                    onClick = {
                                        if (isLocalOnlyVideo) {
                                            localRetryToken += 1
                                        } else {
                                            if (hasBoundLocalVideo) localRetryToken += 1
                                            preferEmbedPlayer = false
                                            nativeOnlineFailed = false
                                            planRetryToken += 1
                                        }
                                    },
                                    variant = FluentButtonVariant.Accent,
                                    size = FluentButtonSize.Xs
                                ) {
                                    Icon(Icons.Rounded.Refresh, contentDescription = null, modifier = Modifier.size(14.dp))
                                    Text("重试加载", style = MaterialTheme.typography.labelMedium)
                                }
                                val openUrl = playbackPlan?.watchUrl ?: asset.sourceUrl
                                if (!isLocalOnlyVideo && !openUrl.isNullOrBlank()) {
                                    FluentButton(
                                        onClick = { openUrlInCustomTab(context, openUrl) },
                                        variant = FluentButtonVariant.Standard,
                                        size = FluentButtonSize.Xs
                                    ) {
                                        Icon(
                                            Icons.AutoMirrored.Rounded.OpenInNew,
                                            contentDescription = null,
                                            modifier = Modifier.size(14.dp)
                                        )
                                        Text("外部打开", style = MaterialTheme.typography.labelMedium)
                                    }
                                } else {
                                    FluentButton(
                                        onClick = onOpenAsset,
                                        variant = FluentButtonVariant.Standard,
                                        size = FluentButtonSize.Xs
                                    ) {
                                        Text("查看详情", style = MaterialTheme.typography.labelMedium)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Duration pill over poster while resolving or in fallback
            val posterDurationText = formatVideoDurationText(effectiveDuration)
            if (posterDurationText != null &&
                (activeTier == InboxVideoPlaybackTier.Resolving || activeTier == InboxVideoPlaybackTier.Fallback)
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

        // 2. Dedicated Clickable Caption Footer (never overlaps the video scrubber)
        FluentHairlineDivider()
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(scheme.surfaceContainerLow)
                .clickable(onClick = onOpenAsset)
                .padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp)
            ) {
                Text(
                    text = asset.title,
                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                    color = scheme.onSurface,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                val durationLabel = formatVideoDurationText(effectiveDuration)
                val metaParts = buildList {
                    add(asset.displayTypeLabel)
                    if (asset.pixelWidth > 0 && asset.pixelHeight > 0) {
                        add("${asset.pixelWidth} × ${asset.pixelHeight}")
                    }
                    if (durationLabel != null) {
                        add(durationLabel)
                    }
                    add("右滑归档 / 左滑跳过")
                }
                Text(
                    text = metaParts.joinToString("  "),
                    style = MaterialTheme.typography.labelSmall,
                    color = scheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }

            Surface(
                shape = CircleShape,
                color = scheme.secondaryContainer
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    Text(
                        text = "详情",
                        style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.SemiBold),
                        color = scheme.onSecondaryContainer
                    )
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.OpenInNew,
                        contentDescription = "打开详情",
                        tint = scheme.onSecondaryContainer,
                        modifier = Modifier.size(13.dp)
                    )
                }
            }
        }
    }

    if (showDownloadSheet && primaryAttachment != null) {
        VideoDownloadBottomSheet(
            asset = asset,
            attachment = primaryAttachment,
            store = store,
            onDismiss = { showDownloadSheet = false },
            onDownloaded = {
                localRetryToken += 1
            }
        )
    }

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
 * Full-bleed Focus triage hero card for static images, animated images, and poster-backed assets
 * (social notes, web bookmarks, documents, audio, 3D models, design files, and color swatches).
 */
@Composable
private fun InboxStaticHeroContent(
    asset: AssetDto,
    heroKind: InboxHeroMediaKind,
    store: CharkleAppStore
) {
    val scheme = MaterialTheme.colorScheme
    val coverThumbFile = rememberAssetThumbnailFile(
        store = store,
        assetId = asset.id,
        updatedAt = asset.updatedAt,
        previewTier = true
    )
    val directOriginalFile = if (heroKind == InboxHeroMediaKind.DirectImage) {
        rememberAssetPreviewFile(
            store = store,
            assetId = asset.id,
            updatedAt = asset.updatedAt,
            upgradeToOriginal = true
        )
    } else {
        null
    }
    var originalDecodeFailed by remember(asset.id, directOriginalFile?.absolutePath) {
        mutableStateOf(false)
    }
    val displayImageFile = if (heroKind == InboxHeroMediaKind.DirectImage && !originalDecodeFailed) {
        directOriginalFile ?: coverThumbFile
    } else {
        coverThumbFile
    }

    Box(modifier = Modifier.fillMaxSize()) {
        when {
            isSwatchAsset(asset) && displayImageFile == null -> {
                val swatchColor = remember(asset.primarySwatchHex) {
                    parseHexColor(asset.primarySwatchHex)
                } ?: scheme.primary
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(swatchColor)
                )
            }

            displayImageFile != null -> {
                AsyncImage(
                    model = displayImageFile,
                    contentDescription = asset.title,
                    contentScale = ContentScale.Crop,
                    onError = {
                        if (heroKind == InboxHeroMediaKind.DirectImage &&
                            directOriginalFile != null &&
                            !originalDecodeFailed
                        ) {
                            originalDecodeFailed = true
                        }
                    },
                    modifier = Modifier.fillMaxSize()
                )
            }

            else -> {
                val fallbackIcon = when (asset.mediaKind) {
                    "audio" -> Icons.Rounded.AudioFile
                    "webBookmark" -> Icons.Rounded.Language
                    "model3D" -> Icons.Rounded.ViewInAr
                    "document", "designFile" -> Icons.Rounded.Description
                    else -> Icons.Rounded.Image
                }
                Box(
                    modifier = Modifier.fillMaxSize(),
                    contentAlignment = Alignment.Center
                ) {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.padding(24.dp)
                    ) {
                        Icon(
                            imageVector = fallbackIcon,
                            contentDescription = asset.title,
                            tint = scheme.onSurfaceVariant,
                            modifier = Modifier.size(44.dp)
                        )
                        val ext = documentFormatLabel(asset).ifBlank { asset.displayTypeLabel }
                        Text(
                            text = ext,
                            style = MaterialTheme.typography.labelLarge.copy(fontFamily = FontFamily.Monospace),
                            color = scheme.onSurfaceVariant
                        )
                    }
                }
            }
        }

        // Subtle bottom gradient caption
        Box(
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .height(98.dp)
                .background(
                    Brush.verticalGradient(
                        colors = listOf(
                            Color.Transparent,
                            Color.Black.copy(alpha = 0.30f),
                            Color.Black.copy(alpha = 0.74f)
                        )
                    )
                )
        )
        Column(
            modifier = Modifier
                .align(Alignment.BottomStart)
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = asset.title,
                style = MaterialTheme.typography.titleMedium,
                color = Color.White,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            Text(
                text = "${asset.displayTypeLabel}  ${asset.pixelWidth} × ${asset.pixelHeight}  右滑归档 / 左滑跳过",
                style = MaterialTheme.typography.labelMedium,
                color = Color.White.copy(alpha = 0.84f),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@Composable
private fun M3InboxGridCard(
    item: AssetDto,
    store: CharkleAppStore,
    onClick: () -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    val file = rememberAssetThumbnailFile(
        store = store,
        assetId = item.id,
        updatedAt = item.updatedAt,
        previewTier = false
    )
    val placeholderTint = remember(item.primarySwatchHex) {
        parseHexColor(item.primarySwatchHex)?.copy(alpha = 0.14f)
    } ?: scheme.surfaceContainer
    val isVideo = remember(item.id, item.mediaKind, item.sourceUrl, item.richMetadata) {
        isVideoBookmarkAsset(item) || item.mediaKind == "video"
    }
    val durationLabel = remember(item.durationSeconds, item.richMetadata?.socialPost?.videoDurationSeconds) {
        formatVideoDurationText(
            item.richMetadata?.socialPost?.videoDurationSeconds?.takeIf { it > 0.0 }
                ?: item.durationSeconds?.takeIf { it > 0.0 }
        )
    }

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .aspectRatio(item.aspectRatio)
            .clip(M3Radii.SmallShape)
            .background(placeholderTint)
            .border(0.5.dp, scheme.outlineVariant, M3Radii.SmallShape)
            .clickable(onClick = onClick)
    ) {
        if (file != null) {
            AsyncImage(
                model = file,
                contentDescription = item.title,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize()
            )
        } else if (isVideo) {
            Icon(
                imageVector = Icons.Rounded.Videocam,
                contentDescription = item.title,
                tint = scheme.onSurfaceVariant,
                modifier = Modifier
                    .align(Alignment.Center)
                    .size(28.dp)
            )
        }

        if (isVideo) {
            Surface(
                shape = CircleShape,
                color = Color(0xBD0B0C0E),
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(6.dp)
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.PlayArrow,
                        contentDescription = null,
                        tint = Color.White,
                        modifier = Modifier.size(12.dp)
                    )
                    if (durationLabel != null) {
                        Text(
                            text = durationLabel,
                            style = MaterialTheme.typography.labelSmall.copy(
                                fontFamily = FontFamily.Monospace,
                                fontWeight = FontWeight.SemiBold
                            ),
                            color = Color.White
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun M3InboxModeToolbar(
    currentIndex: Int,
    totalCount: Int,
    isGridMode: Boolean,
    colorProofing: Boolean,
    onToggleColorProofing: () -> Unit,
    onSelectMode: (Boolean) -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Text(
            text = if (isGridMode) "共 $totalCount 项待归档" else "第 ${currentIndex + 1} / $totalCount 张",
            style = MaterialTheme.typography.labelLarge,
            color = scheme.onSurfaceVariant,
            modifier = Modifier.weight(1f)
        )

        if (!isGridMode) {
            FluentFilterChip(
                label = if (colorProofing) "校色中" else "原色校对",
                selected = colorProofing,
                leadingIcon = Icons.Rounded.ColorLens,
                onClick = onToggleColorProofing
            )
        }

        FluentSegmentedControl(
            options = listOf(
                FluentSegmentOption("聚焦", Icons.Rounded.Style),
                FluentSegmentOption("网格", Icons.Rounded.GridView)
            ),
            selectedIndex = if (isGridMode) 1 else 0,
            onSelect = { onSelectMode(it == 1) },
            height = 34.dp,
            modifier = Modifier.width(138.dp)
        )
    }
}
