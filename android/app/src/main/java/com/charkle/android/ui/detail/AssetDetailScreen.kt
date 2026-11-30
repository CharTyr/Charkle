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
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.DriveFileMove
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.rounded.RotateRight
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ColorLens
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Flip
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.RestoreFromTrash
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.StarBorder
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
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
import androidx.core.content.FileProvider
import coil3.compose.AsyncImage
import coil3.request.ImageRequest
import com.charkle.android.core.AssetDto
import com.charkle.android.core.ScoredAssetDto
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
import com.charkle.android.designsystem.FluentRadii
import com.charkle.android.designsystem.FluentSectionCard
import com.charkle.android.designsystem.FluentSegmentOption
import com.charkle.android.designsystem.FluentSegmentedControl
import com.charkle.android.designsystem.FluentSheetDragHandle
import com.charkle.android.designsystem.FluentSpinner
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.fluentCardBorder
import com.charkle.android.designsystem.fluentCheckerboardBackground
import com.charkle.android.designsystem.fluentFlyoutBorder
import com.charkle.android.designsystem.parseHexColor
import com.charkle.android.designsystem.rememberAssetPreviewFile
import com.charkle.android.designsystem.rememberAssetThumbnailFile
import com.charkle.android.designsystem.rememberFluentAmbientTintBrush
import com.charkle.android.store.AppToastTone
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.File
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

private fun isDetailAlphaImage(asset: AssetDto): Boolean {
    val lower = asset.fileName.lowercase(Locale.ROOT)
    val mime = asset.mimeType.lowercase(Locale.ROOT)
    return lower.endsWith(".png") ||
        lower.endsWith(".webp") ||
        lower.endsWith(".svg") ||
        lower.endsWith(".gif") ||
        mime == "image/png" ||
        mime == "image/webp" ||
        mime == "image/svg+xml" ||
        mime == "image/gif"
}

/**
 * Windows 11 Fluent 2 Full-Screen Quick Look Overlay (`QuickLookOverlay.tsx` 1:1 Android Port):
 * - High-purity neutral studio backdrop + subtle radial ambient glow (10% Light / 14% Dark),
 *   with instant 1-tap Color-Proofing override (`#0A0B0D` Dark / `#F6F6F5` Light).
 * - Slim Acrylic top header + synchronized bottom Filmstrip + Acrylic HUD action strip.
 * - Full-resolution media stage (Zoomable image with alpha checkerboard, Media3 Video, Audio, PDF, Editorial).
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
    onOpenExternalAsset: ((AssetDto) -> Unit)? = null
) {
    BackHandler(onBack = onDismiss)
    val c = LocalCharkleFluentColors.current
    val context = LocalContext.current
    val density = LocalDensity.current
    val reduceMotion = LocalCharkleReduceMotion.current

    LaunchedEffect(assets.isEmpty()) {
        if (assets.isEmpty()) onDismiss()
    }
    if (assets.isEmpty()) return

    val initialIndex = remember(initialAssetId) {
        assets.indexOfFirst { it.id == initialAssetId }.coerceAtLeast(0)
    }
    val pagerState = rememberPagerState(initialPage = initialIndex) { assets.size }
    val filmstripState = rememberLazyListState(initialFirstVisibleItemIndex = initialIndex)
    val coroutineScope = rememberCoroutineScope()

    val safePage = pagerState.currentPage.coerceIn(0, assets.lastIndex)
    val currentAsset = assets[safePage]

    var isChromeVisible by remember { mutableStateOf(true) }
    var colorProofing by remember { mutableStateOf(state.defaultColorProofing) }
    var showInspectorSheet by remember { mutableStateOf(false) }
    var localInspectorTab by remember { mutableIntStateOf(inspectorTab) }
    val activeInspectorTab = if (onSelectInspectorTab != null) inspectorTab else localInspectorTab
    val setInspectorTab: (Int) -> Unit = { tab ->
        localInspectorTab = tab
        onSelectInspectorTab?.invoke(tab)
    }
    var showFolderSheet by remember { mutableStateOf(false) }
    var rotationDeg by remember(currentAsset.id) { mutableFloatStateOf(0f) }
    var flipX by remember(currentAsset.id) { mutableStateOf(false) }

    val activeThumbHalfPx = with(density) { 24.dp.roundToPx() }

    LaunchedEffect(currentAsset.id, safePage) {
        store.markOpened(currentAsset.id)
        store.selectInspectedAsset(currentAsset.id)
        if (assets.size > 1) {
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

    val currentIsPdf = currentAsset.fileName.endsWith(".pdf", ignoreCase = true) ||
        currentAsset.mimeType.equals("application/pdf", ignoreCase = true)
    val currentIsRichEditorial = currentAsset.richMetadata?.githubRepo != null ||
        currentAsset.richMetadata?.socialPost != null ||
        currentAsset.richMetadata?.isMarkdown == true ||
        (currentAsset.mediaKind == "webBookmark" && !currentAsset.sourceUrl.isNullOrBlank())
    val currentSupportsImageTransform = currentAsset.mediaKind != "video" &&
        currentAsset.mediaKind != "audio" &&
        !currentIsPdf &&
        !currentIsRichEditorial

    val stageGround = when {
        colorProofing && c.isDark -> Color(0xFF0A0B0D)
        colorProofing && !c.isDark -> Color(0xFFF6F6F5)
        else -> c.canvasSurface
    }
    val ambientBrush = rememberFluentAmbientTintBrush(
        dominantHex = currentAsset.primarySwatchHex,
        isDark = c.isDark,
        variant = AmbientTintVariant.QuickLook,
        colorProofingEnabled = colorProofing
    )

    val chromeEnter = fadeIn(FluentMotion.fastSpec(reduceMotion)) +
        expandVertically(FluentMotion.fastSpec(reduceMotion))
    val chromeExit = fadeOut(FluentMotion.exitSpec(reduceMotion)) +
        shrinkVertically(FluentMotion.exitSpec(reduceMotion))

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(stageGround)
            .background(ambientBrush)
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding()
                .navigationBarsPadding()
        ) {
            // 1. Slim Fluent Acrylic Top Header Bar
            AnimatedVisibility(
                visible = isChromeVisible,
                enter = chromeEnter,
                exit = chromeExit
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(c.acrylicHeaderSurface)
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        FluentIconButton(
                            icon = Icons.AutoMirrored.Rounded.ArrowBack,
                            contentDescription = "返回画廊",
                            variant = FluentButtonVariant.Standard,
                            onClick = onDismiss,
                            buttonSize = 34.dp
                        )

                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = currentAsset.title,
                                style = MaterialTheme.typography.titleSmall,
                                color = c.textPrimary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            Text(
                                text = "${currentAsset.displayTypeLabel}  ${currentAsset.pixelWidth} × ${currentAsset.pixelHeight}",
                                style = MaterialTheme.typography.labelMedium,
                                color = c.textSecondary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }

                        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            FluentIconButton(
                                icon = if (currentAsset.rating > 0) Icons.Rounded.Star else Icons.Rounded.StarBorder,
                                contentDescription = "标星",
                                active = currentAsset.rating > 0,
                                variant = FluentButtonVariant.Subtle,
                                onClick = {
                                    store.setAssetRating(
                                        currentAsset.id,
                                        if (currentAsset.rating > 0) 0 else 5
                                    )
                                },
                                buttonSize = 34.dp
                            )
                            FluentIconButton(
                                icon = Icons.Rounded.ColorLens,
                                contentDescription = if (colorProofing) "开启微弱环境光" else "原色校对",
                                active = colorProofing,
                                variant = FluentButtonVariant.Subtle,
                                onClick = { colorProofing = !colorProofing },
                                buttonSize = 34.dp
                            )
                            FluentIconButton(
                                icon = Icons.Rounded.Share,
                                contentDescription = "分享原文件",
                                variant = FluentButtonVariant.Subtle,
                                onClick = {
                                    coroutineScope.launch {
                                        val file = store.resolveOriginalFile(currentAsset.id)
                                        if (file != null) {
                                            val ok = shareLocalFile(
                                                context = context,
                                                file = file,
                                                mimeType = currentAsset.mimeType,
                                                title = currentAsset.title
                                            )
                                            if (!ok) {
                                                store.showToast("无法分享该文件，请稍后重试", tone = AppToastTone.Error)
                                            }
                                        } else {
                                            store.showToast("原图尚未下载到本地", tone = AppToastTone.Warning)
                                        }
                                    }
                                },
                                buttonSize = 34.dp
                            )
                            FluentIconButton(
                                icon = Icons.Rounded.Info,
                                contentDescription = "打开检查器",
                                active = showInspectorSheet,
                                variant = FluentButtonVariant.Standard,
                                onClick = { showInspectorSheet = true },
                                buttonSize = 34.dp
                            )
                        }
                    }
                    FluentHairlineDivider()
                }
            }

            // 2. Unobstructed Multi-Format Media Stage
            HorizontalPager(
                state = pagerState,
                key = { page -> assets.getOrNull(page)?.id ?: page },
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
            ) { page ->
                val pageAsset = assets.getOrNull(page) ?: return@HorizontalPager
                val isActivePage = page == safePage
                val file = rememberAssetPreviewFile(
                    store = store,
                    assetId = pageAsset.id,
                    updatedAt = pageAsset.updatedAt,
                    upgradeToOriginal = true
                )

                val isPdf = pageAsset.fileName.endsWith(".pdf", ignoreCase = true) ||
                    pageAsset.mimeType.equals("application/pdf", ignoreCase = true)
                val isRichEditorial = pageAsset.richMetadata?.githubRepo != null ||
                    pageAsset.richMetadata?.socialPost != null ||
                    pageAsset.richMetadata?.isMarkdown == true ||
                    (pageAsset.mediaKind == "webBookmark" && !pageAsset.sourceUrl.isNullOrBlank())

                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(horizontal = if (isChromeVisible) 12.dp else 0.dp, vertical = 6.dp),
                    contentAlignment = Alignment.Center
                ) {
                    when {
                        pageAsset.mediaKind == "video" && file != null -> {
                            VideoPlayerStage(file = file, isActivePage = isActivePage)
                        }
                        pageAsset.mediaKind == "audio" && file != null -> {
                            AudioWavyPlayerStage(
                                asset = pageAsset,
                                file = file,
                                isActivePage = isActivePage
                            )
                        }
                        isPdf && file != null -> {
                            PdfDocumentStage(file = file)
                        }
                        isRichEditorial -> {
                            RichEditorialCardStage(
                                asset = pageAsset,
                                coverFile = file,
                                onOpenSourceUrl = { url -> openUrlInCustomTab(context, url) }
                            )
                        }
                        else -> {
                            ZoomableArtworkStage(
                                asset = pageAsset,
                                file = file,
                                isActivePage = isActivePage,
                                isChromeVisible = isChromeVisible,
                                rotationDeg = if (isActivePage) rotationDeg else 0f,
                                flipX = if (isActivePage) flipX else false,
                                onToggleChrome = { isChromeVisible = !isChromeVisible }
                            )
                        }
                    }
                }
            }

            // 3. Bottom Filmstrip + Fluent Acrylic HUD Bar
            AnimatedVisibility(
                visible = isChromeVisible,
                enter = chromeEnter,
                exit = chromeExit
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    if (assets.size > 1) {
                        LazyRow(
                            state = filmstripState,
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                            contentPadding = PaddingValues(horizontal = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            itemsIndexed(assets, key = { _, a -> a.id }) { idx, item ->
                                FilmstripThumbTile(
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

                    // Fluent Acrylic HUD Control Card (8dp radius, 1dp flyout border)
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(FluentRadii.CardShape)
                            .background(c.acrylicBarSurface, FluentRadii.CardShape)
                            .fluentFlyoutBorder(FluentRadii.CardShape)
                            .padding(horizontal = 10.dp, vertical = 8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        LazyRow(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            currentAsset.dominantColors.take(2).forEach { swatch ->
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
                                item(key = "act_rotate") {
                                    FluentFilterChip(
                                        label = "旋转",
                                        selected = (rotationDeg.roundToInt() % 360) != 0,
                                        leadingIcon = Icons.AutoMirrored.Rounded.RotateRight,
                                        onClick = { rotationDeg += 90f }
                                    )
                                }
                                item(key = "act_flip") {
                                    FluentFilterChip(
                                        label = "镜像",
                                        selected = flipX,
                                        leadingIcon = Icons.Rounded.Flip,
                                        onClick = { flipX = !flipX }
                                    )
                                }
                            }
                            if (!currentAsset.isTrashed) {
                                item(key = "act_move") {
                                    FluentFilterChip(
                                        label = "移动到",
                                        selected = false,
                                        leadingIcon = Icons.AutoMirrored.Rounded.DriveFileMove,
                                        onClick = { showFolderSheet = true }
                                    )
                                }
                            }
                            item(key = "act_pin") {
                                FluentFilterChip(
                                    label = if (currentAsset.pinnedOffline) "已离线置顶" else "离线保留",
                                    selected = currentAsset.pinnedOffline,
                                    leadingIcon = Icons.Rounded.PushPin,
                                    onClick = { store.toggleOfflinePin(currentAsset) }
                                )
                            }
                            item(key = "act_trash_or_restore") {
                                if (currentAsset.isTrashed) {
                                    FluentFilterChip(
                                        label = "放回原处",
                                        selected = false,
                                        leadingIcon = Icons.Rounded.RestoreFromTrash,
                                        onClick = {
                                            store.restoreAssets(listOf(currentAsset.id))
                                            if (assets.size <= 1) onDismiss()
                                        }
                                    )
                                } else {
                                    FluentFilterChip(
                                        label = "移至回收站",
                                        selected = false,
                                        leadingIcon = Icons.Rounded.DeleteOutline,
                                        onClick = {
                                            store.trashAssets(listOf(currentAsset.id))
                                            if (assets.size <= 1) onDismiss()
                                        }
                                    )
                                }
                            }
                        }

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            FluentButton(
                                onClick = {
                                    if (safePage > 0) {
                                        coroutineScope.launch { pagerState.animateScrollToPage(safePage - 1) }
                                    }
                                },
                                enabled = safePage > 0,
                                variant = FluentButtonVariant.Standard,
                                size = FluentButtonSize.Sm
                            ) {
                                Icon(Icons.AutoMirrored.Rounded.KeyboardArrowLeft, contentDescription = "上一张", modifier = Modifier.size(18.dp))
                            }

                            FluentButton(
                                onClick = { showInspectorSheet = true },
                                variant = FluentButtonVariant.Accent,
                                size = FluentButtonSize.Sm,
                                modifier = Modifier.weight(1f)
                            ) {
                                Icon(Icons.Rounded.Info, contentDescription = null, modifier = Modifier.size(16.dp))
                                Text(
                                    text = "检查器  ${safePage + 1} / ${assets.size}",
                                    style = MaterialTheme.typography.labelLarge
                                )
                            }

                            FluentButton(
                                onClick = {
                                    if (safePage < assets.lastIndex) {
                                        coroutineScope.launch { pagerState.animateScrollToPage(safePage + 1) }
                                    }
                                },
                                enabled = safePage < assets.lastIndex,
                                variant = FluentButtonVariant.Standard,
                                size = FluentButtonSize.Sm
                            ) {
                                Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, contentDescription = "下一张", modifier = Modifier.size(18.dp))
                            }
                        }
                    }
                }
            }
        }

        if (showInspectorSheet) {
            ModalBottomSheet(
                onDismissRequest = { showInspectorSheet = false },
                shape = RoundedCornerShape(topStart = 12.dp, topEnd = 12.dp),
                containerColor = c.inspectorSurface,
                scrimColor = c.smokeScrim,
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
                        val idx = assets.indexOfFirst { it.id == targetAsset.id }
                        showInspectorSheet = false
                        if (idx >= 0) {
                            coroutineScope.launch { pagerState.animateScrollToPage(idx) }
                        } else {
                            onOpenExternalAsset?.invoke(targetAsset)
                        }
                    }
                )
            }
        }

        if (showFolderSheet) {
            ModalBottomSheet(
                onDismissRequest = { showFolderSheet = false },
                shape = RoundedCornerShape(topStart = 12.dp, topEnd = 12.dp),
                containerColor = c.railSurface,
                scrimColor = c.smokeScrim,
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
                    Text("移动到文件夹", style = MaterialTheme.typography.titleMedium, color = c.textPrimary)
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
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clickable {
                                        store.moveAssetsToFolder(listOf(currentAsset.id), fid, name)
                                        showFolderSheet = false
                                    }
                                    .padding(horizontal = 14.dp, vertical = 12.dp)
                            ) {
                                CharkleDuotoneIcon(
                                    name = if (fid == null) "inbox" else "folder",
                                    contentDescription = null,
                                    customHex = colorHex,
                                    modifier = Modifier.size(18.dp)
                                )
                                Text(
                                    text = name,
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = c.textPrimary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f)
                                )
                                if (isCurrentFolder) {
                                    Text(
                                        text = "当前",
                                        style = MaterialTheme.typography.labelMedium,
                                        color = c.accent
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
private fun FilmstripThumbTile(
    asset: AssetDto,
    store: CharkleAppStore,
    isCurrent: Boolean,
    reduceMotion: Boolean,
    onClick: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val context = LocalContext.current
    val widthDp by animateDpAsState(
        targetValue = if (isCurrent) 48.dp else 32.dp,
        animationSpec = FluentMotion.fastSpec(reduceMotion),
        label = "fluentFilmstripWidth"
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
    val shape = FluentRadii.ControlShape

    Box(
        modifier = Modifier
            .width(widthDp)
            .height(40.dp)
            .clip(shape)
            .background(c.subtleSurface)
            .border(
                width = if (isCurrent) 2.dp else 1.dp,
                color = if (isCurrent) c.accent else c.strokeCard,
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

        Box(
            modifier = Modifier
                .fillMaxSize()
                .pointerInput(asset.id) {
                    awaitEachGesture {
                        awaitFirstDown(requireUnconsumed = false)
                        zoomAnimJob?.cancel()
                        var pastTouchSlop = false
                        var multiTouchActive = false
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

                                if (pressedCount >= 2) multiTouchActive = true

                                if (!pastTouchSlop) {
                                    zoomAccum *= zoomChange
                                    panAccum += panChange
                                    val centroidSize = event.calculateCentroidSize(useCurrent = false)
                                    val zoomMotion = abs(1f - zoomAccum) * centroidSize
                                    val panMotion = panAccum.getDistance()

                                    if (zoomMotion > touchSlop || (pressedCount >= 2 && abs(1f - zoomAccum) > 0.02f)) {
                                        pastTouchSlop = true
                                    } else if (panMotion > touchSlop && scale > 1.02f) {
                                        val maxX = latestComputeMaxX(scale)
                                        val horizontalDominant = abs(panAccum.x) > abs(panAccum.y)
                                        val atLeftEdge = offsetX >= maxX - 2f && panAccum.x > 0f
                                        val atRightEdge = offsetX <= -maxX + 2f && panAccum.x < 0f
                                        if (!(horizontalDominant && (atLeftEdge || atRightEdge || maxX <= 1f))) {
                                            pastTouchSlop = true
                                        }
                                    }
                                }

                                if (pastTouchSlop && (multiTouchActive || scale > 1.02f)) {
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

                        if (scale < 1.04f && (scale != 1f || offsetX != 0f || offsetY != 0f)) {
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
                val frameShape = RoundedCornerShape(if (isChromeVisible) FluentRadii.Card else 0.dp)
                Box(
                    modifier = Modifier.graphicsLayer {
                        translationX = offsetX
                        translationY = offsetY
                        scaleX = scale * animFlipX
                        scaleY = scale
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
                FluentSpinner(size = 28.dp)
            }
        }
    }
}

/**
 * Windows Fluent 2 Hairline-Divided Inspector (`InspectorView.tsx` & `DESIGN.md §7.7` 1:1 Android Port):
 * - Zero card-inside-card nesting: unified `inspectorSurface` + subtle top ambient tint (6%/10%) + 1dp hairlines
 * - Click-to-copy tag text (isolated `x` remove hit target) + inline Tag Autocomplete tray
 * - Default-collapsed "详细信息" section (Basic Specs + gated Camera EXIF + AI Generation parameters)
 */
@Composable
fun AssetInspectorPanel(
    asset: AssetDto,
    activeTab: Int,
    onSelectTab: (Int) -> Unit,
    store: CharkleAppStore,
    onFilterByColor: (String) -> Unit,
    onSelectSimilar: (AssetDto) -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val context = LocalContext.current
    val uiState by store.state.collectAsState()

    var titleDraft by remember(asset.id) { mutableStateOf(asset.title) }
    var notesDraft by remember(asset.id) { mutableStateOf(asset.notes) }
    var lastSyncedTitle by remember(asset.id) { mutableStateOf(asset.title) }
    var lastSyncedNotes by remember(asset.id) { mutableStateOf(asset.notes) }
    var lastSubmittedKey by remember(asset.id) { mutableStateOf<Pair<String, String>?>(null) }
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

    fun commitDraftIfNeeded() {
        val cleanTitle = titleDraft.trim()
        val hasTitleChange = cleanTitle.isNotEmpty() && cleanTitle != asset.title
        val hasNotesChange = notesDraft != asset.notes
        if (!hasTitleChange && !hasNotesChange) return
        val submitPair = (if (hasTitleChange) cleanTitle else asset.title) to notesDraft
        if (lastSubmittedKey == submitPair) return
        lastSubmittedKey = submitPair
        store.updateAssetDetails(
            assetId = asset.id,
            title = if (hasTitleChange) cleanTitle else null,
            notes = if (hasNotesChange) notesDraft else null
        )
    }

    LaunchedEffect(asset.id, titleDraft, notesDraft) {
        if (isDirty && !isTitleInvalid) {
            delay(900)
            commitDraftIfNeeded()
        }
    }

    val latestCommit by rememberUpdatedState(::commitDraftIfNeeded)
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

    val topAmbient = rememberFluentAmbientTintBrush(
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
            .background(c.inspectorSurface)
    ) {
        // Subtle 140dp top ambient wash (6% Light / 10% Dark per DESIGN.md §2.3)
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(140.dp)
                .background(topAmbient)
        )

        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .imePadding()
                .padding(horizontal = 16.dp, vertical = 10.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            // Inspector Header + 2-Tab Segmented Switcher
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Text(
                    text = trimmedTitle.ifEmpty { asset.title },
                    style = MaterialTheme.typography.titleMedium,
                    color = c.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                FluentSegmentedControl(
                    options = listOf(
                        FluentSegmentOption("信息", Icons.Rounded.Info),
                        FluentSegmentOption("相似", Icons.Rounded.AutoAwesome)
                    ),
                    selectedIndex = activeTab,
                    onSelect = onSelectTab,
                    height = 30.dp,
                    modifier = Modifier.width(128.dp)
                )
            }

            FluentHairlineDivider()

            if (activeTab == 0) {
                // 1. Extracted Dominant Palette (6dp rounded squares, tap to copy & filter)
                if (asset.dominantColors.isNotEmpty()) {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(
                            text = "主色板",
                            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                            color = c.textSecondary
                        )
                        LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            items(asset.dominantColors, key = { it.hex }) { swatch ->
                                val parsed = parseHexColor(swatch.hex) ?: c.accent
                                val upperHex = swatch.hex.uppercase(Locale.ROOT)
                                val swatchShape = RoundedCornerShape(6.dp)
                                Column(
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    modifier = Modifier
                                        .clip(FluentRadii.ControlShape)
                                        .clickable {
                                            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                            cm?.setPrimaryClip(ClipData.newPlainText("Charkle Color", upperHex))
                                            store.showToast("已复制色值 $upperHex", tone = AppToastTone.Success)
                                            onFilterByColor(swatch.hex)
                                        }
                                        .padding(2.dp)
                                ) {
                                    Box(
                                        Modifier
                                            .size(34.dp)
                                            .clip(swatchShape)
                                            .background(parsed)
                                            .border(1.dp, c.strokeCard, swatchShape)
                                    )
                                    Spacer(Modifier.height(4.dp))
                                    Text(
                                        text = upperHex,
                                        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                        color = c.textTertiary
                                    )
                                }
                            }
                        }
                    }
                    FluentHairlineDivider()
                }

                // 2. Rating + Inline Title & Notes
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = "评分",
                            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                            color = c.textSecondary
                        )
                        Row(horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                            for (star in 1..5) {
                                FluentIconButton(
                                    icon = if (star <= asset.rating) Icons.Rounded.Star else Icons.Rounded.StarBorder,
                                    contentDescription = "$star 星",
                                    onClick = {
                                        store.setAssetRating(asset.id, if (asset.rating == star) 0 else star)
                                    },
                                    active = star <= asset.rating,
                                    iconSize = 18.dp,
                                    buttonSize = 28.dp
                                )
                            }
                        }
                    }

                    FluentTextField(
                        value = titleDraft,
                        onValueChange = { titleDraft = it },
                        label = "标题",
                        isError = isTitleInvalid,
                        supportingText = if (isTitleInvalid) "标题不能为空" else null,
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                        keyboardActions = KeyboardActions(onDone = { commitDraftIfNeeded() })
                    )

                    FluentTextField(
                        value = notesDraft,
                        onValueChange = { notesDraft = it },
                        label = "备注",
                        placeholder = "添加创作思路或参考说明…",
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
                                color = if (isTitleInvalid) c.danger else c.textTertiary
                            )
                            FluentButton(
                                onClick = { commitDraftIfNeeded() },
                                enabled = !isTitleInvalid,
                                variant = FluentButtonVariant.Accent,
                                size = FluentButtonSize.Xs
                            ) {
                                Icon(Icons.Rounded.Check, contentDescription = null, modifier = Modifier.size(14.dp))
                                Text("保存", style = MaterialTheme.typography.labelMedium)
                            }
                        }
                    }
                }

                FluentHairlineDivider()

                // 3. Tags (Click-to-Copy Tag Text + Isolated Remove + Inline Autocomplete Tray)
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = "标签",
                            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                            color = c.textSecondary
                        )
                        if (asset.tags.size > 1) {
                            Text(
                                text = "复制全部",
                                style = MaterialTheme.typography.labelMedium,
                                color = c.accent,
                                modifier = Modifier
                                    .clip(FluentRadii.ControlShape)
                                    .clickable {
                                        val joined = asset.tags.joinToString(" ")
                                        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                        cm?.setPrimaryClip(ClipData.newPlainText("Charkle Tags", joined))
                                        store.showToast("已复制 ${asset.tags.size} 个标签", tone = AppToastTone.Success)
                                    }
                                    .padding(horizontal = 4.dp, vertical = 2.dp)
                            )
                        }
                    }

                    if (asset.tags.isNotEmpty()) {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            asset.tags.forEach { tag ->
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    modifier = Modifier
                                        .clip(FluentRadii.ControlShape)
                                        .background(c.accentSoft, FluentRadii.ControlShape)
                                        .border(1.dp, c.accentRing, FluentRadii.ControlShape)
                                ) {
                                    // Isolated Click-to-Copy text target
                                    Text(
                                        text = "#$tag",
                                        style = MaterialTheme.typography.labelMedium,
                                        color = c.accent,
                                        modifier = Modifier
                                            .clickable(role = Role.Button) {
                                                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                                cm?.setPrimaryClip(ClipData.newPlainText("Charkle Tag", tag))
                                                store.showToast("已复制标签 $tag", tone = AppToastTone.Success)
                                            }
                                            .padding(start = 8.dp, end = 4.dp, top = 4.dp, bottom = 4.dp)
                                    )
                                    // Isolated Remove hit target
                                    Box(
                                        contentAlignment = Alignment.Center,
                                        modifier = Modifier
                                            .clickable(role = Role.Button) {
                                                store.updateAssetDetails(asset.id, removeTags = listOf(tag))
                                            }
                                            .padding(start = 2.dp, end = 6.dp, top = 4.dp, bottom = 4.dp)
                                    ) {
                                        Icon(
                                            imageVector = Icons.Rounded.Close,
                                            contentDescription = "移除标签 $tag",
                                            tint = c.accent,
                                            modifier = Modifier.size(13.dp)
                                        )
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
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        FluentTextField(
                            value = newTagDraft,
                            onValueChange = { newTagDraft = it },
                            placeholder = "输入标签（回车添加）…",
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
                            buttonSize = 36.dp
                        )
                    }

                    // Inline Tag Autocomplete Candidates Tray
                    if (autocompleteMatches.isNotEmpty()) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(FluentRadii.ControlShape)
                                .background(c.elevatedSurface, FluentRadii.ControlShape)
                                .fluentCardBorder(FluentRadii.ControlShape)
                        ) {
                            autocompleteMatches.forEachIndexed { idx, tc ->
                                if (idx > 0) FluentHairlineDivider()
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable { addSingleTag(tc.tag) }
                                        .padding(horizontal = 10.dp, vertical = 7.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.SpaceBetween
                                ) {
                                    Text(
                                        text = "#${tc.tag}",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = c.textPrimary
                                    )
                                    Text(
                                        text = tc.count.toString(),
                                        style = MaterialTheme.typography.labelSmall,
                                        color = c.textTertiary
                                    )
                                }
                            }
                        }
                    }
                }

                FluentHairlineDivider()

                // 4. Default-Collapsed "详细信息" (`DESIGN.md §7.7` & Windows `inspectorCategories.ts`)
                FluentDisclosureHeader(
                    title = "详细信息",
                    expanded = uiState.inspectorDetailsExpanded,
                    onToggle = { store.setInspectorDetailsExpanded(!uiState.inspectorDetailsExpanded) }
                )

                if (uiState.inspectorDetailsExpanded) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 4.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp)
                    ) {
                        InspectorSpecRow("类型", asset.displayTypeLabel)
                        InspectorSpecRow("尺寸", "${asset.pixelWidth} × ${asset.pixelHeight} px")
                        if (asset.fileSizeBytes > 0) {
                            InspectorSpecRow("大小", formatBytes(asset.fileSizeBytes))
                        }
                        asset.sourceDomain?.takeIf { it.isNotBlank() }?.let {
                            InspectorSpecRow("来源", it)
                        }

                        // Camera EXIF gated strictly by meaningful camera metadata
                        asset.richMetadata?.photoExif?.takeIf { it.hasMeaningfulCameraInfo }?.let { exif ->
                            Spacer(Modifier.height(6.dp))
                            FluentHairlineDivider()
                            Spacer(Modifier.height(6.dp))
                            listOfNotNull(exif.cameraMake, exif.cameraModel)
                                .joinToString(" ")
                                .takeIf { it.isNotBlank() }
                                ?.let { InspectorSpecRow("相机", it) }
                            exif.lensModel?.let { InspectorSpecRow("镜头", it) }
                            exif.focalLengthMm?.let { InspectorSpecRow("焦距", "${it.toInt()} mm") }
                            exif.apertureFNumber?.let { InspectorSpecRow("光圈", "f/$it") }
                            exif.isoSpeed?.let { InspectorSpecRow("ISO", it.toString()) }
                        }

                        // AI Generation Parameters
                        asset.richMetadata?.aiGeneration?.takeIf { it.hasContent }?.let { ai ->
                            Spacer(Modifier.height(6.dp))
                            FluentHairlineDivider()
                            Spacer(Modifier.height(6.dp))
                            ai.modelName?.let { InspectorSpecRow("模型", it) }
                            ai.prompt?.let { prompt ->
                                Text(
                                    text = prompt,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = c.textSecondary,
                                    modifier = Modifier.padding(top = 4.dp)
                                )
                            }
                        }
                    }
                }
            } else {
                // Similar Assets Tab
                val items = similarItems
                if (items == null) {
                    Box(Modifier.fillMaxWidth().height(120.dp), contentAlignment = Alignment.Center) {
                        FluentSpinner(size = 24.dp)
                    }
                } else if (items.isEmpty()) {
                    Text(
                        text = "暂无足够的视觉相似结果。",
                        style = MaterialTheme.typography.bodyMedium,
                        color = c.textSecondary,
                        modifier = Modifier.padding(vertical = 20.dp)
                    )
                } else {
                    LazyRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        contentPadding = PaddingValues(vertical = 4.dp)
                    ) {
                        items(items, key = { it.asset.id }) { scored ->
                            SimilarAssetCard(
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
private fun InspectorSpecRow(label: String, value: String) {
    val c = LocalCharkleFluentColors.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 4.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            color = c.textSecondary
        )
        Spacer(Modifier.width(12.dp))
        Text(
            text = value,
            style = MaterialTheme.typography.bodySmall.copy(fontWeight = FontWeight.Medium),
            color = c.textPrimary,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis
        )
    }
}

@Composable
private fun SimilarAssetCard(
    scored: ScoredAssetDto,
    store: CharkleAppStore,
    onClick: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val file = rememberAssetThumbnailFile(
        store = store,
        assetId = scored.asset.id,
        updatedAt = scored.asset.updatedAt,
        previewTier = false
    )
    Column(
        modifier = Modifier
            .width(112.dp)
            .clickable(onClick = onClick),
        verticalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(124.dp)
                .clip(FluentRadii.CardShape)
                .background(c.subtleSurface)
                .fluentCardBorder(FluentRadii.CardShape)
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
            color = c.textSecondary
        )
    }
}

private fun shareLocalFile(context: Context, file: File, mimeType: String, title: String): Boolean {
    return runCatching {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        val shareIntent = Intent(Intent.ACTION_SEND).apply {
            type = mimeType.ifBlank { "*/*" }
            putExtra(Intent.EXTRA_STREAM, uri)
            putExtra(Intent.EXTRA_SUBJECT, title)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(Intent.createChooser(shareIntent, "分享素材"))
        true
    }.getOrDefault(false)
}

private fun openUrlInCustomTab(context: Context, url: String) {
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
