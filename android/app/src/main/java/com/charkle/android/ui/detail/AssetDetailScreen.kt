@file:OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)

package com.charkle.android.ui.detail

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculateCentroidSize
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.DriveFileMove
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.automirrored.rounded.RotateRight
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ColorLens
import androidx.compose.material.icons.rounded.Compare
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Flip
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.RestoreFromTrash
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.StarBorder
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SecondaryTabRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import coil3.request.ImageRequest
import com.charkle.android.core.AssetDto
import com.charkle.android.core.ScoredAssetDto
import com.charkle.android.core.documentFormatLabel
import com.charkle.android.core.formatCompactSpecText
import com.charkle.android.core.formatVideoDurationText
import com.charkle.android.core.hasAssetPixelDimensions
import com.charkle.android.core.hasPlayableBoundVideo
import com.charkle.android.core.isAlphaCapableMediaAsset
import com.charkle.android.core.isSwatchAsset
import com.charkle.android.core.isVideoBookmarkAsset
import com.charkle.android.core.isVideoDetailAsset
import com.charkle.android.core.resolveDetailPagerAssets
import com.charkle.android.core.resolveMimeTypeForAsset
import com.charkle.android.core.sortedVersionStack
import com.charkle.android.designsystem.AmbientTintVariant
import com.charkle.android.designsystem.CharkleDuotoneIcon
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentCardDivider
import com.charkle.android.designsystem.FluentDisclosureHeader
import com.charkle.android.designsystem.FluentFilterChip
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentIconButton
import com.charkle.android.designsystem.FluentMotion
import com.charkle.android.designsystem.FluentSectionCard
import com.charkle.android.designsystem.FluentSheetDragHandle
import com.charkle.android.designsystem.FluentSpinner
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.M3ConnectedAction
import com.charkle.android.designsystem.M3ConnectedButtonGroup
import com.charkle.android.designsystem.M3FloatingDockSurface
import com.charkle.android.designsystem.M3Motion
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.M3SegmentedCardGroup
import com.charkle.android.designsystem.m3BottomDockScrimBrush
import com.charkle.android.designsystem.fluentCheckerboardBackground
import com.charkle.android.designsystem.parseHexColor
import com.charkle.android.designsystem.rememberAssetPreviewFile
import com.charkle.android.designsystem.rememberAssetThumbnailFile
import com.charkle.android.designsystem.rememberM3AmbientTintBrush
import com.charkle.android.store.AppToastTone
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import com.charkle.android.ui.detail.player.LocalFullscreenVideoHost
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.File
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

private fun isDetailAlphaImage(asset: AssetDto): Boolean = isAlphaCapableMediaAsset(asset)

/**
 * Native Android Material 3 Immersive Asset Viewer & Two-Stage Inspector:
 * - Routes documents into unified `DocumentVersionStudioStage` (Read / Diff / Scheme B 2-Way Merge)
 * - Routes `.swatch`, `model3D`, `audio`, `video`, `webBookmark`, and visual version compare (`并排` / `卷帘`)
 * - Single-finger vertical drag-down-to-dismiss gesture (at `1x` zoom) with live backdrop fade & scale
 * - Predictive Back (`BackHandler` closes Inspector / Visual Compare first, then dismisses viewer)
 * - Two-stage (`PartiallyExpanded` / `Expanded`) `28dp` `ModalBottomSheet` Inspector (`素材信息` + `历史版本` & `相似素材`)
 */
@Composable
fun AssetDetailScreen(
    assets: List<AssetDto>,
    initialAssetId: String,
    state: CharkleUiState,
    store: CharkleAppStore,
    onDismiss: () -> Unit,
    onFilterByColor: (String) -> Unit,
    inspectorTab: Int = 0,
    onSelectInspectorTab: ((Int) -> Unit)? = null,
    onOpenExternalAsset: ((AssetDto) -> Unit)? = null,
    initialDocumentMode: String = "read",
    initialCompareBaseId: String? = null,
    initialCompareTargetId: String? = null
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val context = LocalContext.current
    val density = LocalDensity.current
    val reduceMotion = LocalCharkleReduceMotion.current

    var showInspectorSheet by remember { mutableStateOf(false) }
    var showFolderSheet by remember { mutableStateOf(false) }
    var requestedDocMode by remember(initialAssetId, initialDocumentMode) { mutableStateOf(initialDocumentMode) }
    var requestedComparePair by remember(initialAssetId, initialCompareBaseId, initialCompareTargetId) {
        mutableStateOf(
            if (initialCompareBaseId != null && initialCompareTargetId != null) {
                initialCompareBaseId to initialCompareTargetId
            } else {
                null
            }
        )
    }
    var visualComparePair by remember(initialAssetId) { mutableStateOf<Pair<String, String>?>(null) }
    var isPreparingExternalOpen by remember(initialAssetId) { mutableStateOf(false) }
    var showTopMoreMenu by remember(initialAssetId) { mutableStateOf(false) }

    BackHandler(onBack = onDismiss)
    BackHandler(enabled = visualComparePair != null) { visualComparePair = null }
    BackHandler(enabled = showInspectorSheet) { showInspectorSheet = false }

    // Scope detail navigation by media category:
    // - Video playback stays isolated on the opened video (no horizontal swipe switching or filmstrip).
    // - Non-video browsing (images, animated images, design files, etc.) skips video items so swiping
    //   switches images cleanly without landing on a swipe-locked video page.
    val hasInitialAsset = remember(assets, initialAssetId) {
        assets.any { it.id.equals(initialAssetId, ignoreCase = true) }
    }
    var initialAssetFallback by remember(initialAssetId) { mutableStateOf<AssetDto?>(null) }
    var lookedUpInitialAsset by remember(initialAssetId, hasInitialAsset) { mutableStateOf(false) }
    LaunchedEffect(initialAssetId, hasInitialAsset) {
        if (!hasInitialAsset) {
            initialAssetFallback = store.loadDetailAsset(initialAssetId)
            lookedUpInitialAsset = true
        }
    }
    if (!hasInitialAsset && !lookedUpInitialAsset) return

    val resolvedBaseAssets = remember(assets, initialAssetId, initialAssetFallback) {
        resolveDetailPagerAssets(
            assets = assets,
            initialAssetId = initialAssetId,
            fallbackInitialAsset = initialAssetFallback
        )
    }

    LaunchedEffect(resolvedBaseAssets.isEmpty()) {
        if (resolvedBaseAssets.isEmpty()) onDismiss()
    }
    if (resolvedBaseAssets.isEmpty()) return

    val assetOverrides = remember { mutableStateMapOf<String, AssetDto>() }
    val activeVersionIdBySlot = remember { mutableStateMapOf<String, String>() }
    val versionsById = remember(state.versionStacksByGroupId) {
        state.versionStacksByGroupId.values.asSequence().flatten().associateBy { it.id.uppercase(Locale.ROOT) }
    }

    val effectiveAssets by remember(resolvedBaseAssets, versionsById) {
        derivedStateOf {
            resolvedBaseAssets.map { slotAsset ->
                val switchedId = activeVersionIdBySlot[slotAsset.id] ?: slotAsset.id
                val version = versionsById[switchedId.uppercase(Locale.ROOT)]
                val resolved = if (version != null && (switchedId != slotAsset.id || version.updatedAt >= slotAsset.updatedAt)) {
                    version
                } else {
                    assetOverrides[switchedId].takeIf { switchedId != slotAsset.id } ?: slotAsset
                }
                val local = assetOverrides[resolved.id]
                if (local != null && local.updatedAt >= resolved.updatedAt) local else resolved
            }
        }
    }

    val initialIndex = remember(initialAssetId, resolvedBaseAssets) {
        resolvedBaseAssets.indexOfFirst { it.id.equals(initialAssetId, ignoreCase = true) }.coerceAtLeast(0)
    }
    val pagerState = rememberPagerState(initialPage = initialIndex) { effectiveAssets.size }
    val filmstripState = rememberLazyListState(initialFirstVisibleItemIndex = initialIndex)
    val coroutineScope = rememberCoroutineScope()

    val safePage = pagerState.currentPage.coerceIn(0, effectiveAssets.lastIndex)
    val currentSlotAsset = resolvedBaseAssets[safePage]
    val currentAsset = effectiveAssets[safePage]
    val currentIsVideo = isVideoDetailAsset(currentAsset)
    val showFilmstrip = !currentIsVideo && effectiveAssets.size > 1
    val showQuickChipStrip = !currentIsVideo
    val currentSiblings = remember(currentAsset, state.versionStacksByGroupId) {
        store.getVersionStackSiblings(currentAsset)
    }

    // Trigger visual compare immediately when launched with an explicit pair on a visual asset
    LaunchedEffect(initialAssetId, initialCompareBaseId, initialCompareTargetId) {
        if (initialCompareBaseId != null &&
            initialCompareTargetId != null &&
            currentAsset.mediaKind != "document" &&
            currentSiblings.size > 1
        ) {
            visualComparePair = initialCompareBaseId to initialCompareTargetId
        }
    }

    var isChromeVisible by remember { mutableStateOf(true) }
    var colorProofing by remember { mutableStateOf(state.defaultColorProofing) }
    var localInspectorTab by remember { mutableIntStateOf(inspectorTab) }
    val activeInspectorTab = if (onSelectInspectorTab != null) inspectorTab else localInspectorTab
    val setInspectorTab: (Int) -> Unit = { tab ->
        localInspectorTab = tab
        onSelectInspectorTab?.invoke(tab)
    }
    var rotationDeg by remember(currentAsset.id) { mutableFloatStateOf(0f) }
    var flipX by remember(currentAsset.id) { mutableStateOf(false) }

    // Vertical drag-to-dismiss state (active when unzoomed)
    var dismissDragY by remember(currentAsset.id) { mutableFloatStateOf(0f) }
    val animatedDismissY by animateFloatAsState(
        targetValue = dismissDragY,
        animationSpec = M3Motion.defaultSpatial(reduceMotion),
        label = "detailDismissY"
    )
    val dismissThresholdPx = with(density) { 115.dp.toPx() }
    val backdropAlpha = (1f - (abs(animatedDismissY) / (dismissThresholdPx * 3.2f))).coerceIn(0.35f, 1f)

    val activeThumbHalfPx = with(density) { 24.dp.roundToPx() }

    LaunchedEffect(currentAsset.id, safePage, showFilmstrip) {
        store.markOpened(currentAsset.id)
        store.selectInspectedAsset(currentAsset.id)
        if (showFilmstrip) {
            val viewportWidth = filmstripState.layoutInfo.viewportSize.width
            val centerOffset = if (viewportWidth > 0) -(viewportWidth / 2 - activeThumbHalfPx) else 0
            val dist = abs(filmstripState.firstVisibleItemIndex - safePage)
            if (dist > 15 || reduceMotion) {
                filmstripState.scrollToItem(safePage, centerOffset)
            } else {
                filmstripState.animateScrollToItem(safePage, centerOffset)
            }
        }
    }

    val currentIsDocumentStudio = currentAsset.mediaKind == "document" && !isSwatchAsset(currentAsset)
    val currentIsSwatch = isSwatchAsset(currentAsset)
    val currentIsModel3D = currentAsset.mediaKind == "model3D"
    val currentIsVideoBookmark = isVideoBookmarkAsset(currentAsset)
    val currentIsRichEditorial = !currentIsVideoBookmark && !currentIsDocumentStudio && (
        currentAsset.richMetadata?.githubRepo != null ||
            currentAsset.richMetadata?.socialPost != null ||
            (currentAsset.mediaKind == "webBookmark" && !currentAsset.sourceUrl.isNullOrBlank())
        )
    val currentSupportsImageTransform = currentAsset.mediaKind != "video" &&
        currentAsset.mediaKind != "audio" &&
        !currentIsDocumentStudio &&
        !currentIsSwatch &&
        !currentIsModel3D &&
        !currentIsVideoBookmark &&
        !currentIsRichEditorial

    val stageGround = when {
        colorProofing && c.isDark -> Color(0xFF0A0B0D)
        colorProofing && !c.isDark -> Color(0xFFF5F5F6)
        else -> scheme.background
    }
    val ambientBrush = rememberM3AmbientTintBrush(
        dominantHex = currentAsset.primarySwatchHex,
        isDark = c.isDark,
        variant = AmbientTintVariant.QuickLook,
        colorProofingEnabled = colorProofing
    )

    fun shareAsset(target: AssetDto) {
        store.shareAsset(hostContext = context, asset = target, exactVersion = true)
    }

    // Full-screen Visual Version Compare overlay for multi-version images/design files
    val activeVisualCompare = visualComparePair
    if (activeVisualCompare != null && !currentIsDocumentStudio && currentSiblings.size > 1) {
        VisualVersionCompareStage(
            siblings = currentSiblings,
            initialBaseId = activeVisualCompare.first,
            initialTargetId = activeVisualCompare.second,
            store = store,
            onExitCompare = { visualComparePair = null }
        )
        return
    }

    val fullscreenHost = LocalFullscreenVideoHost.current

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(stageGround.copy(alpha = backdropAlpha))
            .background(ambientBrush, alpha = backdropAlpha)
    ) {
        // 1. Edge-to-Edge Multi-Format Media Stage
        val canSwipePager = !currentIsDocumentStudio &&
            !currentIsVideo &&
            fullscreenHost?.isFullscreenActive != true &&
            effectiveAssets.size > 1
        HorizontalPager(
            state = pagerState,
            key = { page -> resolvedBaseAssets.getOrNull(page)?.id ?: page },
            userScrollEnabled = canSwipePager,
            modifier = Modifier.fillMaxSize()
        ) { page ->
            val slotAsset = resolvedBaseAssets.getOrNull(page) ?: return@HorizontalPager
            val pageAsset = effectiveAssets.getOrNull(page) ?: slotAsset
            val isActivePage = page == safePage

            val isDocStudio = pageAsset.mediaKind == "document" && !isSwatchAsset(pageAsset)
            val isSwatch = isSwatchAsset(pageAsset)
            val isModel3D = pageAsset.mediaKind == "model3D"
            val isVideoBookmark = isVideoBookmarkAsset(pageAsset)
            val isLocalVideo = pageAsset.mediaKind == "video"
            val isRichEditorial = !isVideoBookmark && !isDocStudio && (
                pageAsset.richMetadata?.githubRepo != null ||
                    pageAsset.richMetadata?.socialPost != null ||
                    (pageAsset.mediaKind == "webBookmark" && !pageAsset.sourceUrl.isNullOrBlank())
                )

            if (isDocStudio) {
                val pageSiblings = remember(pageAsset, state.versionStacksByGroupId) {
                    store.getVersionStackSiblings(pageAsset)
                }
                DocumentVersionStudioStage(
                    asset = pageAsset,
                    siblings = pageSiblings,
                    store = store,
                    initialMode = if (isActivePage) requestedDocMode else "read",
                    initialBaseId = if (isActivePage) requestedComparePair?.first else null,
                    initialTargetId = if (isActivePage) requestedComparePair?.second else null,
                    onDismiss = onDismiss,
                    onSelectVersion = { picked ->
                        assetOverrides[picked.id] = picked
                        activeVersionIdBySlot[slotAsset.id] = picked.id
                        requestedDocMode = "read"
                        requestedComparePair = null
                    },
                    onOpenInspector = { showInspectorSheet = true },
                    onShare = { shareAsset(it) }
                )
                return@HorizontalPager
            }

            val coverThumbFile = rememberAssetThumbnailFile(
                store = store,
                assetId = pageAsset.id,
                updatedAt = pageAsset.updatedAt,
                previewTier = true
            )
            val originalFile = if (!isVideoBookmark && !isRichEditorial && !isSwatch) {
                rememberAssetPreviewFile(
                    store = store,
                    assetId = pageAsset.id,
                    updatedAt = pageAsset.updatedAt,
                    upgradeToOriginal = true
                )
            } else {
                null
            }

            when {
                isSwatch -> {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(vertical = if (isChromeVisible) 72.dp else 16.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        SwatchDetailStage(
                            asset = pageAsset,
                            onFilterByColor = { hex ->
                                onDismiss()
                                onFilterByColor(hex)
                            },
                            onCopiedHex = { hex ->
                                store.showToast("已复制色值 $hex", tone = AppToastTone.Success)
                            }
                        )
                    }
                }
                isModel3D -> {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(
                                top = if (isChromeVisible) 76.dp else 12.dp,
                                bottom = if (isChromeVisible) (if (showFilmstrip) 186.dp else 132.dp) else 16.dp
                            ),
                        contentAlignment = Alignment.Center
                    ) {
                        Model3DDetailStage(
                            asset = pageAsset,
                            file = originalFile
                        )
                    }
                }
                isVideoBookmark -> {
                    VideoBookmarkDetailStage(
                        asset = pageAsset,
                        coverThumbFile = coverThumbFile,
                        isActivePage = isActivePage,
                        isChromeVisible = isChromeVisible,
                        hasFilmstrip = showFilmstrip,
                        autoRotateVideoFullscreen = state.autoRotateVideoFullscreen,
                        preferredVideoQualityMode = state.preferredVideoQualityMode,
                        onToggleAutoRotateVideoFullscreen = { store.setAutoRotateVideoFullscreen(it) },
                        store = store,
                        onOpenSourceUrl = { url -> openUrlInCustomTab(context, url) },
                        onShareLocalVideo = { shareAsset(it) },
                        onAssetUpdated = { updated -> assetOverrides[updated.id] = updated }
                    )
                }
                isLocalVideo -> {
                    LocalVideoDetailStage(
                        asset = pageAsset,
                        videoFile = originalFile,
                        coverThumbFile = coverThumbFile,
                        isActivePage = isActivePage,
                        isChromeVisible = isChromeVisible,
                        hasFilmstrip = showFilmstrip,
                        autoRotateVideoFullscreen = state.autoRotateVideoFullscreen,
                        onToggleAutoRotateVideoFullscreen = { store.setAutoRotateVideoFullscreen(it) },
                        store = store,
                        onAssetUpdated = { updated -> assetOverrides[updated.id] = updated }
                    )
                }
                isRichEditorial -> {
                    RichEditorialCardStage(
                        asset = pageAsset,
                        coverFile = coverThumbFile,
                        onOpenSourceUrl = { url -> openUrlInCustomTab(context, url) },
                        isChromeVisible = isChromeVisible,
                        hasFilmstrip = showFilmstrip
                    )
                }
                else -> {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(
                                horizontal = if (isChromeVisible) 8.dp else 0.dp,
                                vertical = if (isChromeVisible) 64.dp else 0.dp
                            ),
                        contentAlignment = Alignment.Center
                    ) {
                        when {
                            pageAsset.mediaKind == "audio" && originalFile != null -> {
                                AudioWavyPlayerStage(
                                    asset = pageAsset,
                                    file = originalFile,
                                    isActivePage = isActivePage
                                )
                            }
                            else -> {
                                ZoomableArtworkStage(
                                    asset = pageAsset,
                                    file = originalFile,
                                    isActivePage = isActivePage,
                                    isChromeVisible = isChromeVisible,
                                    rotationDeg = if (isActivePage) rotationDeg else 0f,
                                    flipX = if (isActivePage) flipX else false,
                                    verticalDismissOffsetY = if (isActivePage) animatedDismissY else 0f,
                                    onVerticalDismissDrag = { dy ->
                                        if (isActivePage) dismissDragY += dy
                                    },
                                    onVerticalDismissRelease = {
                                        if (abs(dismissDragY) >= dismissThresholdPx) {
                                            dismissDragY = 0f
                                            onDismiss()
                                        } else {
                                            dismissDragY = 0f
                                        }
                                    },
                                    onToggleChrome = { isChromeVisible = !isChromeVisible }
                                )
                            }
                        }
                    }
                }
            }
        }

        // 2. Floating M3 Top Pill Bar (Hidden for Document Studio which hosts its own unified header)
        AnimatedVisibility(
            visible = !currentIsDocumentStudio && isChromeVisible && abs(animatedDismissY) < 24f,
            enter = slideInVertically(M3Motion.defaultSpatial(reduceMotion)) { -it } +
                fadeIn(M3Motion.fastEffects(reduceMotion)),
            exit = slideOutVertically(M3Motion.fastEffects(reduceMotion)) { -it } +
                fadeOut(M3Motion.fastEffects(reduceMotion)),
            modifier = Modifier.align(Alignment.TopCenter)
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .statusBarsPadding()
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                M3FloatingDockSurface(
                    shape = CircleShape,
                    shadowElevation = 6.dp
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.padding(end = 14.dp)
                    ) {
                        IconButton(onClick = onDismiss) {
                            Icon(
                                imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                                contentDescription = "返回",
                                tint = scheme.onSurface
                            )
                        }
                        Column(
                            modifier = Modifier.width(148.dp)
                        ) {
                            Text(
                                text = currentAsset.title,
                                style = MaterialTheme.typography.titleSmall,
                                color = scheme.onSurface,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            val topSubtitleMeta = formatVideoDurationText(
                                currentAsset.richMetadata?.socialPost?.videoDurationSeconds ?: currentAsset.durationSeconds
                            ) ?: if (currentAsset.pixelWidth > 0 && currentAsset.pixelHeight > 0) {
                                "${currentAsset.pixelWidth}×${currentAsset.pixelHeight}"
                            } else {
                                currentAsset.displayTypeLabel
                            }
                            val topSubtitleText = if (effectiveAssets.size > 1) {
                                "${safePage + 1} / ${effectiveAssets.size}  $topSubtitleMeta"
                            } else if (topSubtitleMeta == currentAsset.displayTypeLabel) {
                                topSubtitleMeta
                            } else {
                                "${currentAsset.displayTypeLabel}  $topSubtitleMeta"
                            }
                            Text(
                                text = topSubtitleText,
                                style = MaterialTheme.typography.labelSmall,
                                color = scheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }

                Spacer(Modifier.weight(1f))

                // Right Floating M3 Quick Utility Pills
                M3FloatingDockSurface(
                    shape = CircleShape,
                    shadowElevation = 6.dp
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.padding(horizontal = 4.dp, vertical = 2.dp)
                    ) {
                        IconButton(
                            onClick = { colorProofing = !colorProofing },
                            modifier = Modifier.size(38.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.ColorLens,
                                contentDescription = if (colorProofing) "关闭原色校对" else "开启原色校对",
                                tint = if (colorProofing) scheme.primary else scheme.onSurfaceVariant,
                                modifier = Modifier.size(20.dp)
                            )
                        }
                        IconButton(
                            onClick = {
                                store.setAssetRating(currentAsset.id, if (currentAsset.rating > 0) 0 else 5)
                            },
                            modifier = Modifier.size(38.dp)
                        ) {
                            Icon(
                                imageVector = if (currentAsset.rating > 0) Icons.Rounded.Star else Icons.Rounded.StarBorder,
                                contentDescription = "标星",
                                tint = if (currentAsset.rating > 0) Color(0xFFE5A93B) else scheme.onSurfaceVariant,
                                modifier = Modifier.size(20.dp)
                            )
                        }
                        IconButton(
                            onClick = { shareAsset(currentAsset) },
                            modifier = Modifier.size(38.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Share,
                                contentDescription = "系统分享",
                                tint = scheme.onSurfaceVariant,
                                modifier = Modifier.size(19.dp)
                            )
                        }
                        if (currentAsset.mediaKind != "webBookmark") {
                            Box {
                                IconButton(
                                    onClick = { showTopMoreMenu = true },
                                    modifier = Modifier.size(38.dp)
                                ) {
                                    Icon(
                                        imageVector = Icons.Rounded.MoreVert,
                                        contentDescription = "更多操作",
                                        tint = scheme.onSurfaceVariant,
                                        modifier = Modifier.size(20.dp)
                                    )
                                }
                                DropdownMenu(
                                    expanded = showTopMoreMenu,
                                    onDismissRequest = { showTopMoreMenu = false }
                                ) {
                                    DropdownMenuItem(
                                        text = { Text("用其他应用打开") },
                                        leadingIcon = {
                                            Icon(
                                                imageVector = Icons.AutoMirrored.Rounded.OpenInNew,
                                                contentDescription = null,
                                                modifier = Modifier.size(18.dp)
                                            )
                                        },
                                        enabled = !isPreparingExternalOpen,
                                        onClick = {
                                            showTopMoreMenu = false
                                            coroutineScope.launch {
                                                openAssetInExternalApp(
                                                    context = context,
                                                    store = store,
                                                    asset = currentAsset,
                                                    onPreparingChanged = { isPreparingExternalOpen = it }
                                                )
                                            }
                                        }
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        AnimatedVisibility(
            visible = isPreparingExternalOpen,
            enter = fadeIn(M3Motion.fastEffects(reduceMotion)),
            exit = fadeOut(M3Motion.fastEffects(reduceMotion)),
            modifier = Modifier
                .align(Alignment.TopCenter)
                .statusBarsPadding()
                .padding(top = 62.dp)
        ) {
            M3FloatingDockSurface(shape = CircleShape, shadowElevation = 6.dp) {
                Row(
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(14.dp),
                        strokeWidth = 2.dp,
                        color = scheme.primary
                    )
                    Text(
                        text = "正在准备原文件…",
                        style = MaterialTheme.typography.labelMedium,
                        color = scheme.onSurface
                    )
                }
            }
        }

        // 3. Floating M3 Bottom Filmstrip & Connected Action Dock (Hidden for Document Studio)
        val bottomDockScrim = m3BottomDockScrimBrush(stageGround)
        AnimatedVisibility(
            visible = !currentIsDocumentStudio && isChromeVisible && abs(animatedDismissY) < 24f,
            enter = slideInVertically(M3Motion.defaultSpatial(reduceMotion)) { it } +
                fadeIn(M3Motion.fastEffects(reduceMotion)),
            exit = slideOutVertically(M3Motion.fastEffects(reduceMotion)) { it } +
                fadeOut(M3Motion.fastEffects(reduceMotion)),
            modifier = Modifier.align(Alignment.BottomCenter)
        ) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(bottomDockScrim)
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .navigationBarsPadding()
                        .padding(
                            start = 14.dp,
                            end = 14.dp,
                            top = if (showQuickChipStrip || showFilmstrip) 16.dp else 18.dp,
                            bottom = 10.dp
                        ),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    // Quick Swatch & Transform Chip Strip (hidden on video playback to keep lower cards unobstructed)
                    if (showQuickChipStrip) {
                        LazyRow(
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            currentAsset.dominantColors.take(3).forEach { swatch ->
                                val parsed = parseHexColor(swatch.hex) ?: return@forEach
                                item(key = "swatch_${swatch.hex}") {
                                    FluentFilterChip(
                                        label = swatch.hex.uppercase(Locale.ROOT),
                                        selected = false,
                                        swatchColor = parsed,
                                        onClick = {
                                            onDismiss()
                                            onFilterByColor(swatch.hex)
                                        }
                                    )
                                }
                            }
                            if (currentSupportsImageTransform) {
                                item(key = "rotate") {
                                    FluentFilterChip(
                                        label = "旋转",
                                        selected = (rotationDeg.roundToInt() % 360) != 0,
                                        leadingIcon = Icons.AutoMirrored.Rounded.RotateRight,
                                        onClick = { rotationDeg += 90f }
                                    )
                                }
                                item(key = "flip") {
                                    FluentFilterChip(
                                        label = "镜像",
                                        selected = flipX,
                                        leadingIcon = Icons.Rounded.Flip,
                                        onClick = { flipX = !flipX }
                                    )
                                }
                            }
                            if (currentSiblings.size > 1 && currentAsset.mediaKind in setOf("image", "animatedImage", "designFile")) {
                                item(key = "visual_compare") {
                                    FluentFilterChip(
                                        label = "对比版本 (${currentSiblings.size})",
                                        selected = false,
                                        leadingIcon = Icons.Rounded.Compare,
                                        onClick = {
                                            val pair = currentSiblings[currentSiblings.size - 2].id to currentSiblings.last().id
                                            visualComparePair = pair
                                        }
                                    )
                                }
                            }
                            if (currentAsset.mediaKind != "webBookmark") {
                                item(key = "open_external") {
                                    FluentFilterChip(
                                        label = if (isPreparingExternalOpen) "正在准备原文件…" else "用其他应用打开",
                                        selected = isPreparingExternalOpen,
                                        leadingIcon = Icons.AutoMirrored.Rounded.OpenInNew,
                                        onClick = {
                                            if (!isPreparingExternalOpen) {
                                                coroutineScope.launch {
                                                    openAssetInExternalApp(
                                                        context = context,
                                                        store = store,
                                                        asset = currentAsset,
                                                        onPreparingChanged = { isPreparingExternalOpen = it }
                                                    )
                                                }
                                            }
                                        }
                                    )
                                }
                            }
                            item(key = "offline") {
                                FluentFilterChip(
                                    label = if (currentAsset.pinnedOffline) "已离线" else "离线保留",
                                    selected = currentAsset.pinnedOffline,
                                    leadingIcon = Icons.Rounded.PushPin,
                                    onClick = { store.toggleOfflinePin(currentAsset) }
                                )
                            }
                        }
                    }

                    // Synchronized Filmstrip Scrubber (images / non-video assets only)
                    if (showFilmstrip) {
                        LazyRow(
                            state = filmstripState,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            contentPadding = PaddingValues(horizontal = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            itemsIndexed(effectiveAssets, key = { _, a -> a.id }) { idx, item ->
                                M3FilmstripTile(
                                    asset = item,
                                    store = store,
                                    isCurrent = idx == safePage,
                                    reduceMotion = reduceMotion,
                                    onClick = {
                                        coroutineScope.launch {
                                            if (abs(idx - safePage) > 12 || reduceMotion) {
                                                pagerState.scrollToPage(idx)
                                            } else {
                                                pagerState.animateScrollToPage(idx)
                                            }
                                        }
                                    }
                                )
                            }
                        }
                    }

                    // M3 Expressive Layered Connected Bottom Action Dock (concentric 6dp shell padding)
                    M3FloatingDockSurface(
                        shape = CircleShape,
                        shadowElevation = 12.dp
                    ) {
                        Box(modifier = Modifier.padding(6.dp)) {
                            val bottomActions = buildList {
                                if (!currentAsset.isTrashed) {
                                    add(
                                        M3ConnectedAction(
                                            id = "move",
                                            label = "移动到",
                                            icon = Icons.AutoMirrored.Rounded.DriveFileMove,
                                            contentDescription = "移动到文件夹",
                                            onClick = { showFolderSheet = true }
                                        )
                                    )
                                }
                                add(
                                    M3ConnectedAction(
                                        id = "inspector",
                                        label = "详情与相似",
                                        icon = Icons.Rounded.Info,
                                        contentDescription = "打开详情与相似素材检查器",
                                        active = true,
                                        onClick = { showInspectorSheet = true }
                                    )
                                )
                                if (currentAsset.isTrashed) {
                                    add(
                                        M3ConnectedAction(
                                            id = "restore",
                                            label = "恢复",
                                            icon = Icons.Rounded.RestoreFromTrash,
                                            contentDescription = "从回收站恢复",
                                            onClick = {
                                                store.restoreAssets(listOf(currentAsset.id))
                                                if (effectiveAssets.size <= 1) onDismiss()
                                            }
                                        )
                                    )
                                } else {
                                    add(
                                        M3ConnectedAction(
                                            id = "trash",
                                            label = "删除",
                                            icon = Icons.Rounded.DeleteOutline,
                                            contentDescription = "移至回收站",
                                            destructive = true,
                                            onClick = {
                                                store.trashAssets(listOf(currentAsset.id))
                                                if (effectiveAssets.size <= 1) onDismiss()
                                            }
                                        )
                                    )
                                }
                            }
                            M3ConnectedButtonGroup(actions = bottomActions, itemHeight = 42.dp)
                        }
                    }
                }
            }
        }

        // M3 Expressive Floating Download Activity Overlay (avoids bottom dock, chips & nav bars)
        val downloadOverlayBottomClearance = when {
            currentIsDocumentStudio -> 18.dp
            !isChromeVisible -> 18.dp
            showQuickChipStrip && showFilmstrip -> 184.dp
            showQuickChipStrip || showFilmstrip -> 138.dp
            else -> 90.dp
        }
        com.charkle.android.ui.shell.OriginalDownloadActivityOverlay(
            batches = state.downloadBatches,
            onCancelBatch = { store.cancelOriginalDownloadBatch(it) },
            onDismissBatch = { store.dismissOriginalDownloadBatch(it) },
            onRetryFailed = { store.retryFailedOriginalDownloadBatch(it) },
            onSelectFailedInGallery = { failedIds ->
                onDismiss()
                store.selectFailedAssetsInGallery(failedIds)
            },
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .navigationBarsPadding()
                .padding(start = 16.dp, end = 16.dp, bottom = downloadOverlayBottomClearance)
        )

        // Two-Stage (`PartiallyExpanded` / `Expanded`) `28dp` M3 ModalBottomSheet Inspector
        if (showInspectorSheet) {
            val inspectorSheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false)
            ModalBottomSheet(
                sheetState = inspectorSheetState,
                onDismissRequest = { showInspectorSheet = false },
                shape = M3Radii.SheetTopShape,
                containerColor = if (c.isDark) scheme.surfaceContainerLow else scheme.surfaceContainerLowest,
                dragHandle = { FluentSheetDragHandle() }
            ) {
                AssetInspectorPanel(
                    asset = currentAsset,
                    activeTab = activeInspectorTab,
                    onSelectTab = setInspectorTab,
                    store = store,
                    onFilterByColor = { hex ->
                        showInspectorSheet = false
                        onDismiss()
                        onFilterByColor(hex)
                    },
                    onSelectSimilar = { targetAsset ->
                        val idx = effectiveAssets.indexOfFirst { it.id == targetAsset.id }
                        showInspectorSheet = false
                        if (idx >= 0) {
                            coroutineScope.launch { pagerState.animateScrollToPage(idx) }
                        } else {
                            onOpenExternalAsset?.invoke(targetAsset)
                        }
                    },
                    onSelectVersion = { picked ->
                        assetOverrides[picked.id] = picked
                        activeVersionIdBySlot[currentSlotAsset.id] = picked.id
                        requestedDocMode = "read"
                        requestedComparePair = null
                        showInspectorSheet = false
                    },
                    onCompareVersionPair = { baseId, targetId ->
                        showInspectorSheet = false
                        if (currentIsDocumentStudio) {
                            requestedComparePair = baseId to targetId
                            requestedDocMode = "diff"
                        } else {
                            visualComparePair = baseId to targetId
                        }
                    },
                    onShareAsset = { shareAsset(it) },
                    onAssetUpdated = { updated -> assetOverrides[updated.id] = updated }
                )
            }
        }

        if (showFolderSheet) {
            ModalBottomSheet(
                onDismissRequest = { showFolderSheet = false },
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
                    Text("移动到文件夹", style = MaterialTheme.typography.titleMedium, color = scheme.onSurface)
                    val rows = listOf<Triple<String?, String, String?>>(Triple(null, "收件箱", null)) +
                        state.folders.map { Triple(it.id, it.name, it.colorHex) }
                    FluentSectionCard {
                        rows.forEachIndexed { idx, (fid, name, colorHex) ->
                            if (idx > 0) FluentCardDivider()
                            val isCurrentFolder = (currentAsset.folderId == null && fid == null) ||
                                (currentAsset.folderId != null && fid != null &&
                                    currentAsset.folderId.equals(fid, ignoreCase = true))
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(12.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clickable {
                                        store.moveAssetsToFolder(listOf(currentAsset.id), fid, name)
                                        showFolderSheet = false
                                    }
                                    .padding(horizontal = 16.dp, vertical = 14.dp)
                            ) {
                                CharkleDuotoneIcon(
                                    name = if (fid == null) "inbox" else "folder",
                                    contentDescription = null,
                                    customHex = colorHex,
                                    modifier = Modifier.size(20.dp)
                                )
                                Text(
                                    text = name,
                                    style = MaterialTheme.typography.bodyLarge,
                                    color = scheme.onSurface,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f)
                                )
                                if (isCurrentFolder) {
                                    Text(
                                        text = "当前",
                                        style = MaterialTheme.typography.labelMedium,
                                        color = scheme.primary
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
private fun M3FilmstripTile(
    asset: AssetDto,
    store: CharkleAppStore,
    isCurrent: Boolean,
    reduceMotion: Boolean,
    onClick: () -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    val context = LocalContext.current
    val widthDp by animateDpAsState(
        targetValue = if (isCurrent) 52.dp else 34.dp,
        animationSpec = M3Motion.fastSpatial(reduceMotion),
        label = "m3FilmstripWidth"
    )
    val thumb = rememberAssetThumbnailFile(
        store = store,
        assetId = asset.id,
        updatedAt = asset.updatedAt,
        previewTier = false
    )
    val request = remember(thumb, asset.id, asset.updatedAt, context) {
        thumb?.let {
            ImageRequest.Builder(context)
                .data(it)
                .memoryCacheKey("filmstrip_thumb:${asset.id}:${asset.updatedAt}")
                .build()
        }
    }
    val shape = M3Radii.ExtraSmallShape
    val tileElevation by animateDpAsState(
        targetValue = if (isCurrent) 5.dp else 1.dp,
        animationSpec = M3Motion.fastEffects(reduceMotion),
        label = "m3FilmstripElev"
    )

    Box(
        modifier = Modifier
            .width(widthDp)
            .height(40.dp)
            .shadow(
                elevation = tileElevation,
                shape = shape,
                clip = false,
                ambientColor = if (isCurrent) scheme.primary.copy(alpha = 0.25f) else Color.Black.copy(alpha = 0.14f),
                spotColor = if (isCurrent) scheme.primary.copy(alpha = 0.35f) else Color.Black.copy(alpha = 0.18f)
            )
            .clip(shape)
            .background(scheme.surfaceContainer)
            .border(
                width = if (isCurrent) 2.dp else 0.75.dp,
                color = if (isCurrent) scheme.primary else scheme.outlineVariant,
                shape = shape
            )
            .clickable(onClick = onClick)
    ) {
        if (request != null) {
            AsyncImage(
                model = request,
                contentDescription = asset.title,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize()
            )
        }
    }
}

@Composable
private fun ZoomableArtworkStage(
    asset: AssetDto,
    file: File?,
    isActivePage: Boolean,
    isChromeVisible: Boolean,
    rotationDeg: Float,
    flipX: Boolean,
    verticalDismissOffsetY: Float,
    onVerticalDismissDrag: (Float) -> Unit,
    onVerticalDismissRelease: () -> Unit,
    onToggleChrome: () -> Unit
) {
    val reduceMotion = LocalCharkleReduceMotion.current
    val coroutineScope = rememberCoroutineScope()
    val isAlpha = remember(asset.fileName, asset.mimeType) { isDetailAlphaImage(asset) }

    var scale by remember(asset.id) { mutableFloatStateOf(1f) }
    var offsetX by remember(asset.id) { mutableFloatStateOf(0f) }
    var offsetY by remember(asset.id) { mutableFloatStateOf(0f) }
    var zoomAnimJob by remember(asset.id) { mutableStateOf<Job?>(null) }

    val animRotation by animateFloatAsState(
        targetValue = rotationDeg,
        animationSpec = FluentMotion.normalSpec(reduceMotion),
        label = "artworkRotation"
    )
    val animFlipX by animateFloatAsState(
        targetValue = if (flipX) -1f else 1f,
        animationSpec = FluentMotion.fastSpec(reduceMotion),
        label = "artworkFlipX"
    )

    LaunchedEffect(isActivePage) {
        if (!isActivePage) {
            zoomAnimJob?.cancel()
            scale = 1f
            offsetX = 0f
            offsetY = 0f
        }
    }

    val naturalAspectRatio = if (asset.pixelWidth > 0 && asset.pixelHeight > 0) {
        asset.pixelWidth.toFloat() / asset.pixelHeight.toFloat()
    } else {
        asset.aspectRatio
    }.coerceAtLeast(0.1f)

    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .clipToBounds(),
        contentAlignment = Alignment.Center
    ) {
        val density = LocalDensity.current
        val availW = maxWidth.value.coerceAtLeast(1f)
        val availH = maxHeight.value.coerceAtLeast(1f)
        val availWPx = with(density) { maxWidth.toPx() }.coerceAtLeast(1f)
        val availHPx = with(density) { maxHeight.toPx() }.coerceAtLeast(1f)
        val isQuarterTurn = (((rotationDeg.roundToInt() % 180) + 180) % 180) == 90

        val targetHeightDp = if (isQuarterTurn) {
            minOf(availW, availH / naturalAspectRatio)
        } else {
            minOf(availH, availW / naturalAspectRatio)
        }
        val targetWidthDp = targetHeightDp * naturalAspectRatio
        val targetWidthPx = with(density) { targetWidthDp.dp.toPx() }
        val targetHeightPx = with(density) { targetHeightDp.dp.toPx() }

        fun computeMaxOffsetX(forScale: Float): Float {
            val visualW = (if (isQuarterTurn) targetHeightPx else targetWidthPx) * forScale
            return ((visualW - availWPx) / 2f).coerceAtLeast(0f)
        }

        fun computeMaxOffsetY(forScale: Float): Float {
            val visualH = (if (isQuarterTurn) targetWidthPx else targetHeightPx) * forScale
            return ((visualH - availHPx) / 2f).coerceAtLeast(0f)
        }

        LaunchedEffect(isQuarterTurn, availWPx, availHPx) {
            if (scale <= 1.02f) {
                offsetX = 0f
                offsetY = 0f
            } else {
                val maxX = computeMaxOffsetX(scale)
                val maxY = computeMaxOffsetY(scale)
                offsetX = offsetX.coerceIn(-maxX, maxX)
                offsetY = offsetY.coerceIn(-maxY, maxY)
            }
        }

        val latestComputeMaxX by rememberUpdatedState(::computeMaxOffsetX)
        val latestComputeMaxY by rememberUpdatedState(::computeMaxOffsetY)
        val latestToggleChrome by rememberUpdatedState(onToggleChrome)
        val latestDismissDrag by rememberUpdatedState(onVerticalDismissDrag)
        val latestDismissRelease by rememberUpdatedState(onVerticalDismissRelease)

        fun animateTransformTo(targetScale: Float, targetX: Float, targetY: Float) {
            zoomAnimJob?.cancel()
            if (reduceMotion) {
                scale = targetScale
                offsetX = targetX
                offsetY = targetY
                return
            }
            val startScale = scale
            val startX = offsetX
            val startY = offsetY
            zoomAnimJob = coroutineScope.launch {
                animate(
                    initialValue = 0f,
                    targetValue = 1f,
                    animationSpec = FluentMotion.normalSpec(false)
                ) { t, _ ->
                    scale = startScale + (targetScale - startScale) * t
                    offsetX = startX + (targetX - startX) * t
                    offsetY = startY + (targetY - startY) * t
                }
                scale = targetScale
                offsetX = targetX
                offsetY = targetY
            }
        }

        val animatedWidth by animateDpAsState(
            targetValue = targetWidthDp.dp,
            animationSpec = FluentMotion.normalSpec(reduceMotion),
            label = "rotatedArtworkWidth"
        )
        val animatedHeight by animateDpAsState(
            targetValue = targetHeightDp.dp,
            animationSpec = FluentMotion.normalSpec(reduceMotion),
            label = "rotatedArtworkHeight"
        )

        val dismissScale = (1f - (abs(verticalDismissOffsetY) / 1500f)).coerceIn(0.82f, 1f)

        Box(
            modifier = Modifier
                .fillMaxSize()
                .pointerInput(asset.id) {
                    awaitEachGesture {
                        awaitFirstDown(requireUnconsumed = false)
                        zoomAnimJob?.cancel()
                        var pastTouchSlop = false
                        var multiTouchActive = false
                        var verticalDismissActive = false
                        var panAccum = Offset.Zero
                        var zoomAccum = 1f
                        val touchSlop = viewConfiguration.touchSlop

                        do {
                            val event = awaitPointerEvent()
                            val canceled = event.changes.any { it.isConsumed }
                            if (!canceled) {
                                val pressedCount = event.changes.count { it.pressed }
                                val zoomChange = event.calculateZoom()
                                val panChange = event.calculatePan()

                                if (pressedCount >= 2) {
                                    multiTouchActive = true
                                    verticalDismissActive = false
                                }

                                if (!pastTouchSlop) {
                                    zoomAccum *= zoomChange
                                    panAccum += panChange
                                    val centroidSize = event.calculateCentroidSize(useCurrent = false)
                                    val zoomMotion = abs(1f - zoomAccum) * centroidSize
                                    val panMotion = panAccum.getDistance()

                                    if (zoomMotion > touchSlop || (pressedCount >= 2 && abs(1f - zoomAccum) > 0.02f)) {
                                        pastTouchSlop = true
                                    } else if (panMotion > touchSlop) {
                                        if (scale > 1.02f) {
                                            val maxX = latestComputeMaxX(scale)
                                            val horizontalDominant = abs(panAccum.x) > abs(panAccum.y)
                                            val atLeftEdge = offsetX >= maxX - 2f && panAccum.x > 0f
                                            val atRightEdge = offsetX <= -maxX + 2f && panAccum.x < 0f
                                            if (!(horizontalDominant && (atLeftEdge || atRightEdge || maxX <= 1f))) {
                                                pastTouchSlop = true
                                            }
                                        } else if (!multiTouchActive && abs(panAccum.y) > abs(panAccum.x) * 1.25f) {
                                            // Single-finger vertical drag at 1x zoom -> Android Swipe-to-Dismiss
                                            pastTouchSlop = true
                                            verticalDismissActive = true
                                        }
                                    }
                                }

                                if (pastTouchSlop && verticalDismissActive && !multiTouchActive && scale <= 1.02f) {
                                    latestDismissDrag(panChange.y)
                                    event.changes.forEach { if (it.positionChanged()) it.consume() }
                                } else if (pastTouchSlop && (multiTouchActive || scale > 1.02f)) {
                                    val oldScale = scale
                                    val newScale = (oldScale * zoomChange).coerceIn(1f, 8f)
                                    val newMaxX = latestComputeMaxX(newScale)
                                    val newMaxY = latestComputeMaxY(newScale)

                                    val centroid = event.calculateCentroid(useCurrent = false)
                                    val centerX = size.width / 2f
                                    val centerY = size.height / 2f
                                    val ratio = if (oldScale > 0f) newScale / oldScale else 1f

                                    val rawX = if (centroid != Offset.Unspecified && zoomChange != 1f) {
                                        (offsetX - (centroid.x - centerX)) * ratio + (centroid.x - centerX) + panChange.x
                                    } else {
                                        offsetX + panChange.x
                                    }
                                    val rawY = if (centroid != Offset.Unspecified && zoomChange != 1f) {
                                        (offsetY - (centroid.y - centerY)) * ratio + (centroid.y - centerY) + panChange.y
                                    } else {
                                        offsetY + panChange.y
                                    }

                                    val prevX = offsetX
                                    val prevY = offsetY
                                    val nextX = if (newScale <= 1.02f) 0f else rawX.coerceIn(-newMaxX, newMaxX)
                                    val nextY = if (newScale <= 1.02f) 0f else rawY.coerceIn(-newMaxY, newMaxY)

                                    scale = newScale
                                    offsetX = nextX
                                    offsetY = nextY

                                    val movedX = abs(nextX - prevX) > 0.25f
                                    val movedY = abs(nextY - prevY) > 0.25f
                                    val shouldConsume = pressedCount >= 2 ||
                                        zoomChange != 1f ||
                                        movedX ||
                                        movedY ||
                                        abs(panChange.y) >= abs(panChange.x)
                                    if (shouldConsume) {
                                        event.changes.forEach { if (it.positionChanged()) it.consume() }
                                    }
                                }
                            }
                        } while (!canceled && event.changes.any { it.pressed })

                        if (verticalDismissActive) {
                            latestDismissRelease()
                        } else if (scale < 1.04f && (scale != 1f || offsetX != 0f || offsetY != 0f)) {
                            animateTransformTo(1f, 0f, 0f)
                        }
                    }
                }
                .pointerInput(asset.id) {
                    detectTapGestures(
                        onTap = { latestToggleChrome() },
                        onDoubleTap = { tapOffset ->
                            if (scale > 1.05f) {
                                animateTransformTo(1f, 0f, 0f)
                            } else {
                                val targetScale = 2.6f
                                val maxX = latestComputeMaxX(targetScale)
                                val maxY = latestComputeMaxY(targetScale)
                                val centerX = size.width / 2f
                                val centerY = size.height / 2f
                                val targetX = ((centerX - tapOffset.x) * (targetScale - 1f)).coerceIn(-maxX, maxX)
                                val targetY = ((centerY - tapOffset.y) * (targetScale - 1f)).coerceIn(-maxY, maxY)
                                animateTransformTo(targetScale, targetX, targetY)
                            }
                        }
                    )
                },
            contentAlignment = Alignment.Center
        ) {
            if (file != null) {
                val frameShape = RoundedCornerShape(if (isChromeVisible) 14.dp else 0.dp)
                Box(
                    modifier = Modifier.graphicsLayer {
                        translationX = offsetX
                        translationY = offsetY + verticalDismissOffsetY
                        scaleX = scale * dismissScale * animFlipX
                        scaleY = scale * dismissScale
                    }
                ) {
                    AsyncImage(
                        model = file,
                        contentDescription = asset.title,
                        contentScale = ContentScale.Fit,
                        modifier = Modifier
                            .requiredSize(width = animatedWidth, height = animatedHeight)
                            .graphicsLayer { rotationZ = animRotation }
                            .clip(frameShape)
                            .then(if (isAlpha) Modifier.fluentCheckerboardBackground(10.dp) else Modifier)
                    )
                }
            } else {
                FluentSpinner(size = 30.dp)
            }
        }
    }
}

/**
 * Material 3 Asset Inspector Panel (`AssetInspectorPanel`):
 * - Shared seamlessly between Phone Two-Stage `ModalBottomSheet` and Tablet `320dp` Supporting Pane
 * - Native M3 `SecondaryTabRow` (`信息` / `相似素材`)
 * - Subtle top artwork ambient wash (`6%` Light / `10%` Dark per `DESIGN.md §2.3`)
 * - Circular palette swatches, inline Title/Notes editor, Tap-to-Copy + isolated `x` Tag pills with autocomplete,
 *   and collapsible Technical/EXIF/AI Prompt card
 */
@Composable
fun AssetInspectorPanel(
    asset: AssetDto,
    activeTab: Int,
    onSelectTab: (Int) -> Unit,
    store: CharkleAppStore,
    onFilterByColor: (String) -> Unit,
    onSelectSimilar: (AssetDto) -> Unit,
    onSelectVersion: ((AssetDto) -> Unit)? = null,
    onCompareVersionPair: ((baseId: String, targetId: String) -> Unit)? = null,
    onShareAsset: ((AssetDto) -> Unit)? = null,
    onAssetUpdated: ((AssetDto) -> Unit)? = null,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val context = LocalContext.current
    val uiState by store.state.collectAsState()

    var titleDraft by remember(asset.id) { mutableStateOf(asset.title) }
    var notesDraft by remember(asset.id) { mutableStateOf(asset.notes) }
    var lastSyncedTitle by remember(asset.id) { mutableStateOf(asset.title) }
    var lastSyncedNotes by remember(asset.id) { mutableStateOf(asset.notes) }
    var lastSubmittedKey by remember(asset.id) { mutableStateOf<Pair<String, String>?>(null) }
    var titleHadFocus by remember(asset.id) { mutableStateOf(false) }
    var newTagDraft by remember(asset.id) { mutableStateOf("") }
    var similarItems by remember(asset.id) { mutableStateOf<List<ScoredAssetDto>?>(null) }

    LaunchedEffect(asset.id, asset.title, asset.notes) {
        if (titleDraft == lastSyncedTitle) titleDraft = asset.title
        if (notesDraft == lastSyncedNotes) notesDraft = asset.notes
        lastSyncedTitle = asset.title
        lastSyncedNotes = asset.notes
        if (lastSubmittedKey == (asset.title to asset.notes)) {
            lastSubmittedKey = null
        }
    }

    val trimmedTitle = titleDraft.trim()
    val isTitleInvalid = trimmedTitle.isEmpty()
    val titleChanged = trimmedTitle != asset.title
    val notesChanged = notesDraft != asset.notes
    val isDirty = titleChanged || notesChanged

    fun commitDraftIfNeeded(includeTitle: Boolean = true) {
        val cleanTitle = titleDraft.trim()
        val hasTitleChange = includeTitle && cleanTitle.isNotEmpty() && cleanTitle != asset.title
        val hasNotesChange = notesDraft != asset.notes
        if (!hasTitleChange && !hasNotesChange) return
        val submitPair = (if (hasTitleChange) cleanTitle else asset.title) to notesDraft
        if (lastSubmittedKey == submitPair) return
        lastSubmittedKey = submitPair
        store.updateAssetDetails(
            assetId = asset.id,
            title = if (hasTitleChange) cleanTitle else null,
            notes = if (hasNotesChange) notesDraft else null,
            manualTitleCommit = hasTitleChange,
            onAssetSaved = { updated -> onAssetUpdated?.invoke(updated) }
        )
    }

    LaunchedEffect(asset.id, notesDraft) {
        if (notesChanged && !isTitleInvalid) {
            delay(900)
            commitDraftIfNeeded(includeTitle = false)
        }
    }

    val latestCommit by rememberUpdatedState { commitDraftIfNeeded(includeTitle = true) }
    DisposableEffect(asset.id) {
        onDispose { latestCommit() }
    }

    LaunchedEffect(asset.id, activeTab) {
        if (activeTab == 1 && similarItems == null) {
            similarItems = store.loadSimilarAssets(asset.id)
        }
    }

    fun addSingleTag(raw: String) {
        val clean = raw.trim().removePrefix("#").trim()
        if (clean.isEmpty()) return
        if (asset.tags.any { it.equals(clean, ignoreCase = true) }) {
            store.showToast("标签 #$clean 已存在")
            newTagDraft = ""
            return
        }
        store.updateAssetDetails(asset.id, addTags = listOf(clean))
        newTagDraft = ""
    }

    val topAmbient = rememberM3AmbientTintBrush(
        dominantHex = asset.primarySwatchHex,
        isDark = c.isDark,
        variant = AmbientTintVariant.Inspector,
        colorProofingEnabled = false
    )

    val autocompleteMatches = remember(newTagDraft, uiState.tagCounts, asset.tags) {
        val q = newTagDraft.trim().removePrefix("#").trim()
        if (q.isEmpty()) emptyList()
        else uiState.tagCounts
            .filter { tc ->
                tc.tag.contains(q, ignoreCase = true) &&
                    asset.tags.none { it.equals(tc.tag, ignoreCase = true) }
            }
            .sortedWith(
                compareByDescending<com.charkle.android.core.TagCountDto> { it.tag.equals(q, ignoreCase = true) }
                    .thenByDescending { it.tag.startsWith(q, ignoreCase = true) }
                    .thenByDescending { it.count }
            )
            .take(6)
    }

    Box(
        modifier = modifier
            .fillMaxWidth()
            .background(if (c.isDark) scheme.surfaceContainerLow else scheme.surfaceContainerLowest)
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(148.dp)
                .background(topAmbient)
        )

        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .imePadding()
                .padding(horizontal = 16.dp, vertical = 6.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            SecondaryTabRow(
                selectedTabIndex = activeTab.coerceIn(0, 1),
                containerColor = Color.Transparent
            ) {
                Tab(
                    selected = activeTab == 0,
                    onClick = { onSelectTab(0) },
                    text = { Text("素材信息", style = MaterialTheme.typography.labelLarge) }
                )
                Tab(
                    selected = activeTab == 1,
                    onClick = { onSelectTab(1) },
                    text = { Text("相似素材", style = MaterialTheme.typography.labelLarge) }
                )
            }

            if (activeTab == 0) {
                // 1. Extracted Dominant Color Swatches (Circular M3 Swatches)
                if (asset.dominantColors.isNotEmpty()) {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(
                            text = "主色板（点击复制并按色筛选）",
                            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                            color = scheme.onSurfaceVariant
                        )
                        LazyRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            items(asset.dominantColors, key = { it.hex }) { swatch ->
                                val parsed = parseHexColor(swatch.hex) ?: scheme.primary
                                val upperHex = swatch.hex.uppercase(Locale.ROOT)
                                Column(
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    modifier = Modifier
                                        .clip(M3Radii.SmallShape)
                                        .clickable {
                                            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                            cm?.setPrimaryClip(ClipData.newPlainText("Charkle Color", upperHex))
                                            store.showToast("已复制色值 $upperHex", tone = AppToastTone.Success)
                                            onFilterByColor(swatch.hex)
                                        }
                                        .padding(4.dp)
                                ) {
                                    Box(
                                        Modifier
                                            .size(38.dp)
                                            .clip(CircleShape)
                                            .background(parsed)
                                            .border(1.dp, scheme.outlineVariant, CircleShape)
                                    )
                                    Spacer(Modifier.height(4.dp))
                                    Text(
                                        text = upperHex,
                                        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                        color = scheme.onSurfaceVariant
                                    )
                                }
                            }
                        }
                    }
                }

                // 2. Star Rating, Offline Pin + Editable Title & Notes
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = "评分",
                            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                            color = scheme.onSurfaceVariant
                        )
                        Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                            for (star in 1..5) {
                                IconButton(
                                    onClick = {
                                        store.setAssetRating(asset.id, if (asset.rating == star) 0 else star)
                                    },
                                    modifier = Modifier.size(34.dp)
                                ) {
                                    Icon(
                                        imageVector = if (star <= asset.rating) Icons.Rounded.Star else Icons.Rounded.StarBorder,
                                        contentDescription = "$star 星",
                                        tint = if (star <= asset.rating) Color(0xFFE5A93B) else scheme.onSurfaceVariant,
                                        modifier = Modifier.size(20.dp)
                                    )
                                }
                            }
                        }
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = "离线保留",
                            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                            color = scheme.onSurfaceVariant
                        )
                        FluentFilterChip(
                            label = if (asset.pinnedOffline) "已置顶离线" else "设为离线保留",
                            selected = asset.pinnedOffline,
                            leadingIcon = Icons.Rounded.PushPin,
                            onClick = { store.toggleOfflinePin(asset) }
                        )
                    }

                    FluentTextField(
                        value = titleDraft,
                        onValueChange = { titleDraft = it },
                        label = "标题",
                        isError = isTitleInvalid,
                        supportingText = if (isTitleInvalid) "标题不能为空" else null,
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                        keyboardActions = KeyboardActions(onDone = { commitDraftIfNeeded(includeTitle = true) }),
                        modifier = Modifier.onFocusChanged { focusState ->
                            if (focusState.isFocused) {
                                titleHadFocus = true
                            } else if (titleHadFocus) {
                                titleHadFocus = false
                                commitDraftIfNeeded(includeTitle = true)
                            }
                        }
                    )

                    FluentTextField(
                        value = notesDraft,
                        onValueChange = { notesDraft = it },
                        label = "创作备注",
                        placeholder = "记录灵感亮点、构图或用色思路…",
                        singleLine = false,
                        maxLines = 4
                    )

                    if (isDirty) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Text(
                                text = if (isTitleInvalid) "请输入有效标题" else "停顿或关闭后自动保存",
                                style = MaterialTheme.typography.labelSmall,
                                color = if (isTitleInvalid) scheme.error else scheme.onSurfaceVariant
                            )
                            FluentButton(
                                onClick = { commitDraftIfNeeded(includeTitle = true) },
                                enabled = !isTitleInvalid,
                                variant = FluentButtonVariant.Accent,
                                size = FluentButtonSize.Xs
                            ) {
                                Icon(Icons.Rounded.Check, contentDescription = null, modifier = Modifier.size(14.dp))
                                Text("立即保存", style = MaterialTheme.typography.labelMedium)
                            }
                        }
                    }
                }

                FluentHairlineDivider()

                // 3. Tags (Pill Chips with Tap-to-Copy + Isolated Remove + Autocomplete)
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = "标签",
                            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                            color = scheme.onSurfaceVariant
                        )
                        if (asset.tags.size > 1) {
                            Text(
                                text = "复制全部",
                                style = MaterialTheme.typography.labelMedium,
                                color = scheme.primary,
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .clickable {
                                        val joined = asset.tags.joinToString(" ")
                                        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                        cm?.setPrimaryClip(ClipData.newPlainText("Charkle Tags", joined))
                                        store.showToast("已复制 ${asset.tags.size} 个标签", tone = AppToastTone.Success)
                                    }
                                    .padding(horizontal = 8.dp, vertical = 3.dp)
                            )
                        }
                    }

                    if (asset.tags.isNotEmpty()) {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            asset.tags.forEach { tag ->
                                Surface(
                                    shape = CircleShape,
                                    color = scheme.secondaryContainer
                                ) {
                                    Row(verticalAlignment = Alignment.CenterVertically) {
                                        Text(
                                            text = "#$tag",
                                            style = MaterialTheme.typography.labelMedium,
                                            color = scheme.onSecondaryContainer,
                                            modifier = Modifier
                                                .clickable(role = Role.Button) {
                                                    val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                                    cm?.setPrimaryClip(ClipData.newPlainText("Charkle Tag", tag))
                                                    store.showToast("已复制标签 $tag", tone = AppToastTone.Success)
                                                }
                                                .padding(start = 12.dp, end = 6.dp, top = 6.dp, bottom = 6.dp)
                                        )
                                        Box(
                                            contentAlignment = Alignment.Center,
                                            modifier = Modifier
                                                .clickable(role = Role.Button) {
                                                    store.updateAssetDetails(asset.id, removeTags = listOf(tag))
                                                }
                                                .padding(start = 2.dp, end = 10.dp, top = 6.dp, bottom = 6.dp)
                                        ) {
                                            Icon(
                                                imageVector = Icons.Rounded.Close,
                                                contentDescription = "移除标签 $tag",
                                                tint = scheme.onSecondaryContainer,
                                                modifier = Modifier.size(14.dp)
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }

                    val availableSuggested = remember(asset.suggestedTags, asset.tags) {
                        asset.suggestedTags.filter { cand ->
                            asset.tags.none { it.equals(cand, ignoreCase = true) }
                        }.take(6)
                    }
                    if (availableSuggested.isNotEmpty()) {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            availableSuggested.forEach { suggested ->
                                FluentFilterChip(
                                    label = suggested,
                                    selected = false,
                                    leadingIcon = Icons.Rounded.Add,
                                    onClick = { addSingleTag(suggested) }
                                )
                            }
                        }
                    }

                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        FluentTextField(
                            value = newTagDraft,
                            onValueChange = { newTagDraft = it },
                            placeholder = "输入新标签（回车添加）…",
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                            keyboardActions = KeyboardActions(onDone = { addSingleTag(newTagDraft) }),
                            modifier = Modifier.weight(1f)
                        )
                        FluentIconButton(
                            icon = Icons.Rounded.Add,
                            contentDescription = "添加标签",
                            enabled = newTagDraft.trim().removePrefix("#").isNotEmpty(),
                            variant = FluentButtonVariant.Standard,
                            onClick = { addSingleTag(newTagDraft) },
                            buttonSize = 42.dp
                        )
                    }

                    if (autocompleteMatches.isNotEmpty()) {
                        M3SegmentedCardGroup(
                            items = autocompleteMatches.map { tc ->
                                {
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .clickable { addSingleTag(tc.tag) }
                                            .padding(horizontal = 14.dp, vertical = 10.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.SpaceBetween
                                    ) {
                                        Text(
                                            text = "#${tc.tag}",
                                            style = MaterialTheme.typography.bodyMedium,
                                            color = scheme.onSurface
                                        )
                                        Text(
                                            text = tc.count.toString(),
                                            style = MaterialTheme.typography.labelSmall,
                                            color = scheme.onSurfaceVariant
                                        )
                                    }
                                }
                            }
                        )
                    }
                }

                FluentHairlineDivider()

                // 3.5 Version History & Stack Timeline (Windows Parity)
                VersionHistorySection(
                    asset = asset,
                    store = store,
                    onSelectVersion = { picked ->
                        onSelectVersion?.invoke(picked) ?: onSelectSimilar(picked)
                    },
                    onComparePair = { baseId, targetId ->
                        onCompareVersionPair?.invoke(baseId, targetId)
                    },
                    onShareVersion = onShareAsset
                )

                FluentHairlineDivider()

                // 4. Default-Collapsed Technical, Document, EXIF & AI Generation Details
                FluentDisclosureHeader(
                    title = "详细信息",
                    expanded = uiState.inspectorDetailsExpanded,
                    onToggle = { store.setInspectorDetailsExpanded(!uiState.inspectorDetailsExpanded) }
                )

                if (uiState.inspectorDetailsExpanded) {
                    Surface(
                        shape = M3Radii.LargeShape,
                        color = scheme.surfaceContainer,
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(
                            modifier = Modifier.padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            M3InspectorSpecRow("类型", asset.displayTypeLabel)
                            val fmtLabel = documentFormatLabel(asset)
                            if (fmtLabel.isNotBlank() && (asset.mediaKind == "document" || asset.mediaKind == "designFile" || asset.mediaKind == "model3D")) {
                                M3InspectorSpecRow("格式", fmtLabel)
                            }
                            asset.richMetadata?.document?.let { docMeta ->
                                if (docMeta.pageCount > 0) M3InspectorSpecRow("页数", "${docMeta.pageCount} 页")
                                if (docMeta.wordCount > 0) M3InspectorSpecRow("字数", "${docMeta.wordCount} 字")
                                if (docMeta.sheetNames.isNotEmpty()) {
                                    M3InspectorSpecRow("工作表", docMeta.sheetNames.joinToString("、"))
                                }
                                if (docMeta.hasNativeRevisions) {
                                    M3InspectorSpecRow("原生修订", "含 Word 修订痕迹")
                                }
                            }
                            if (hasAssetPixelDimensions(asset)) {
                                M3InspectorSpecRow("尺寸", "${asset.pixelWidth} × ${asset.pixelHeight} px")
                            }
                            val durationLabel = formatVideoDurationText(
                                asset.richMetadata?.socialPost?.videoDurationSeconds ?: asset.durationSeconds
                            )
                            if (durationLabel != null) {
                                M3InspectorSpecRow("时长", durationLabel)
                            }
                            if (isVideoBookmarkAsset(asset)) {
                                val storageMode = when {
                                    hasPlayableBoundVideo(asset) && asset.pinnedOffline -> "已下载（常驻离线）"
                                    hasPlayableBoundVideo(asset) -> "已下载（本地缓存）"
                                    else -> "在线流式（未占空间）"
                                }
                                M3InspectorSpecRow("视频存储", storageMode)
                            }
                            val clipCount = asset.richMetadata?.videoClipAnnotations?.size ?: 0
                            if (clipCount > 0) {
                                M3InspectorSpecRow("片段标注", "$clipCount 段")
                            }
                            if (asset.fileSizeBytes > 0) {
                                M3InspectorSpecRow("大小", formatBytes(asset.fileSizeBytes))
                            }
                            asset.sourceDomain?.takeIf { it.isNotBlank() }?.let {
                                M3InspectorSpecRow("来源", it)
                            }
                            asset.richMetadata?.socialPost?.videoSummary?.trim()?.takeIf { it.isNotEmpty() }?.let { summary ->
                                FluentHairlineDivider(modifier = Modifier.padding(vertical = 4.dp))
                                Text(
                                    text = summary,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = scheme.onSurfaceVariant,
                                    maxLines = 4,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            asset.sourceUrl?.takeIf { it.isNotBlank() }?.let { url ->
                                Text(
                                    text = "在浏览器打开来源链接",
                                    style = MaterialTheme.typography.labelMedium,
                                    color = scheme.primary,
                                    modifier = Modifier
                                        .clip(CircleShape)
                                        .clickable { openUrlInCustomTab(context, url) }
                                        .padding(vertical = 4.dp)
                                )
                            }

                            asset.richMetadata?.photoExif?.takeIf { it.hasMeaningfulCameraInfo }?.let { exif ->
                                FluentHairlineDivider(modifier = Modifier.padding(vertical = 4.dp))
                                listOfNotNull(exif.cameraMake, exif.cameraModel)
                                    .joinToString(" ")
                                    .takeIf { it.isNotBlank() }
                                    ?.let { M3InspectorSpecRow("相机", it) }
                                exif.lensModel?.let { M3InspectorSpecRow("镜头", it) }
                                exif.focalLengthMm?.let { M3InspectorSpecRow("焦距", "${it.toInt()} mm") }
                                exif.apertureFNumber?.let { M3InspectorSpecRow("光圈", "f/$it") }
                                exif.isoSpeed?.let { M3InspectorSpecRow("ISO", it.toString()) }
                            }

                            asset.richMetadata?.aiGeneration?.takeIf { it.hasContent }?.let { ai ->
                                FluentHairlineDivider(modifier = Modifier.padding(vertical = 4.dp))
                                ai.modelName?.let { M3InspectorSpecRow("模型", it) }
                                ai.prompt?.let { prompt ->
                                    Text(
                                        text = prompt,
                                        style = MaterialTheme.typography.bodySmall,
                                        color = scheme.onSurfaceVariant,
                                        modifier = Modifier.padding(top = 4.dp)
                                    )
                                }
                            }
                        }
                    }
                }
            } else {
                // Similar Assets Tab
                val items = similarItems
                if (items == null) {
                    Box(Modifier.fillMaxWidth().height(140.dp), contentAlignment = Alignment.Center) {
                        FluentSpinner(size = 28.dp)
                    }
                } else if (items.isEmpty()) {
                    Text(
                        text = "暂无足够的视觉相似结果。",
                        style = MaterialTheme.typography.bodyMedium,
                        color = scheme.onSurfaceVariant,
                        modifier = Modifier.padding(vertical = 24.dp)
                    )
                } else {
                    LazyRow(
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        contentPadding = PaddingValues(vertical = 6.dp)
                    ) {
                        items(items, key = { it.asset.id }) { scored ->
                            M3SimilarAssetCard(
                                scored = scored,
                                store = store,
                                onClick = { onSelectSimilar(scored.asset) }
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun M3InspectorSpecRow(label: String, value: String) {
    val scheme = MaterialTheme.colorScheme
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 2.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            color = scheme.onSurfaceVariant
        )
        Spacer(Modifier.width(12.dp))
        Text(
            text = value,
            style = MaterialTheme.typography.bodySmall.copy(fontWeight = FontWeight.Medium),
            color = scheme.onSurface,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis
        )
    }
}

@Composable
private fun M3SimilarAssetCard(
    scored: ScoredAssetDto,
    store: CharkleAppStore,
    onClick: () -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    val file = rememberAssetThumbnailFile(
        store = store,
        assetId = scored.asset.id,
        updatedAt = scored.asset.updatedAt,
        previewTier = false
    )
    Column(
        modifier = Modifier
            .width(118.dp)
            .clip(M3Radii.MediumShape)
            .clickable(onClick = onClick),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(132.dp)
                .clip(M3Radii.MediumShape)
                .background(scheme.surfaceContainer)
                .border(0.5.dp, scheme.outlineVariant, M3Radii.MediumShape)
        ) {
            if (file != null) {
                AsyncImage(
                    model = file,
                    contentDescription = scored.asset.title,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize()
                )
            }
        }
        Text(
            text = "${(scored.score * 100).toInt()}% 相似",
            style = MaterialTheme.typography.labelSmall,
            color = scheme.onSurfaceVariant,
            modifier = Modifier.padding(horizontal = 4.dp)
        )
    }
}

internal fun openUrlInCustomTab(context: Context, url: String) {
    val parsed = runCatching { Uri.parse(url) }.getOrNull() ?: return
    val launched = runCatching {
        CustomTabsIntent.Builder().setShowTitle(true).build().launchUrl(context, parsed)
        true
    }.getOrDefault(false)
    if (!launched) {
        runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, parsed)) }
    }
}

private fun formatBytes(bytes: Long): String {
    if (bytes < 1024) return "$bytes B"
    val kb = bytes / 1024.0
    if (kb < 1024) return String.format(Locale.US, "%.1f KB", kb)
    val mb = kb / 1024.0
    if (mb < 1024) return String.format(Locale.US, "%.1f MB", mb)
    return String.format(Locale.US, "%.2f GB", mb / 1024.0)
}
