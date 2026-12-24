@file:OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)

package com.charkle.android.ui.gallery

import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.staggeredgrid.LazyVerticalStaggeredGrid
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridCells
import androidx.compose.foundation.lazy.staggeredgrid.items
import androidx.compose.foundation.lazy.staggeredgrid.rememberLazyStaggeredGridState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.rounded.ArrowDropDown
import androidx.compose.material.icons.rounded.AudioFile
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.CreateNewFolder
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.Image
import androidx.compose.material.icons.rounded.Language
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.Videocam
import androidx.compose.material.icons.rounded.ViewInAr
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil3.compose.AsyncImage
import coil3.request.ImageRequest
import com.charkle.android.core.AssetDto
import com.charkle.android.core.FilterCriteriaDto
import com.charkle.android.core.FolderDto
import com.charkle.android.core.documentFormatLabel
import com.charkle.android.core.extractDocumentPreviewSummary
import com.charkle.android.core.formatCompactSpecText
import com.charkle.android.core.formatVersionShortTimestamp
import com.charkle.android.core.formatVideoDurationText
import com.charkle.android.core.isAlphaCapableMediaAsset
import com.charkle.android.core.isInlineDocumentCardAsset
import com.charkle.android.core.isMarkdownDocument
import com.charkle.android.core.isPdfDocument
import com.charkle.android.core.isSwatchAsset
import com.charkle.android.core.mediaKindDisplayLabel
import com.charkle.android.core.resolveDocumentFormatVisual
import com.charkle.android.designsystem.CharkleDuotoneIcon
import com.charkle.android.designsystem.EmptyVignetteKind
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentDialogShell
import com.charkle.android.designsystem.FluentFilterChip
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentSpinner
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.M3Motion
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.MiniatureEmptyState
import com.charkle.android.designsystem.fluentCheckerboardBackground
import com.charkle.android.designsystem.parseHexColor
import com.charkle.android.designsystem.rememberAssetThumbnailFile
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import com.charkle.android.store.GalleryLayoutMode
import com.charkle.android.store.LibraryScope
import com.charkle.android.ui.detail.StudioSegmentedControl
import com.charkle.android.ui.detail.VersionTimelineBottomSheet
import kotlinx.coroutines.launch
import java.util.Locale
import kotlin.math.abs
import kotlin.math.sin

private fun countActiveVisualFilters(criteria: FilterCriteriaDto): Int {
    var count = 0
    if (criteria.kinds.isNotEmpty()) count++
    if (criteria.selectedColorHex != null) count++
    if (criteria.shape != null) count++
    if (criteria.minRating > 0) count++
    if (criteria.tags.isNotEmpty()) count++
    if (criteria.onlyPinnedOffline) count++
    return count
}

private fun isAlphaCapableAsset(asset: AssetDto): Boolean = isAlphaCapableMediaAsset(asset)

/**
 * Native Android Material 3 Gallery Stage:
 * - Pure neutral studio ground (`#F5F5F6` / `#141518`) so artwork remains color-accurate
 * - Contextual active-filter pill strip, subfolder shortcut pills, and Trash banner
 * - Scroll-linked bottom navigation hide/reveal for full-bleed mobile browsing
 * - `12dp` concentric masonry (`VerticalMasonry` with editorial doc cards, swatches, audio waveforms, version badges)
 *   & Studio Compact View (`CompactList` with `全部/文档/媒体` sub-toolbar and `vN/M ▾` vertical timeline)
 */
@Composable
fun MasonryGalleryScreen(
    state: CharkleUiState,
    store: CharkleAppStore,
    onOpenAdvancedSearch: () -> Unit,
    onOpenCapture: () -> Unit,
    onPasteLink: () -> Unit,
    onOpenSync: () -> Unit,
    onOpenAsset: (AssetDto) -> Unit,
    onOpenVersionCompare: ((asset: AssetDto, baseId: String, targetId: String) -> Unit)? = null,
    onBottomBarVisibilityChange: (Boolean) -> Unit = {},
    isExpandedWidth: Boolean = false,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val reduceMotion = LocalCharkleReduceMotion.current
    val haptics = LocalHapticFeedback.current
    val gridState = rememberLazyStaggeredGridState()
    val listState = rememberLazyListState()
    val coroutineScope = rememberCoroutineScope()

    val minCols = if (isExpandedWidth) 2 else 1
    val maxCols = if (isExpandedWidth) 7 else 5
    val activeCols = state.columnCount.coerceIn(minCols, maxCols)
    val latestActiveCols by rememberUpdatedState(activeCols)
    val latestIsMultiSelect by rememberUpdatedState(state.isMultiSelectMode)
    val latestSelectedIds by rememberUpdatedState(state.selectedAssetIds)
    val latestIsExpanded by rememberUpdatedState(isExpandedWidth)

    var showCreateSubfolderDialog by remember { mutableStateOf(false) }
    var subfolderDraft by remember { mutableStateOf("") }
    var showEmptyTrashConfirm by remember(state.scope, state.loadedAssets, state.isLoading, state.selectedAssetIds) { mutableStateOf(false) }
    var versionTimelineAsset by remember { mutableStateOf<AssetDto?>(null) }

    val visualFilterCount = remember(state.criteria) { countActiveVisualFilters(state.criteria) }
    val hasAnyFilter = visualFilterCount > 0 || state.criteria.searchQuery.isNotBlank()
    val inSubScope = state.scope != LibraryScope.AllItems
    val isTrash = state.scope == LibraryScope.Trash
    val activeFolderId = (state.scope as? LibraryScope.Folder)?.folderId
    val childFolders = remember(activeFolderId, state.folders) {
        if (activeFolderId == null) emptyList()
        else state.folders
            .filter { it.parentId.equals(activeFolderId, ignoreCase = true) }
            .sortedWith(compareBy<FolderDto> { it.sortOrder }.thenBy { it.name.lowercase() })
    }

    // Smooth scroll-direction detector for thumb-zone bottom bar collapse/reveal on phones
    LaunchedEffect(gridState, state.galleryLayoutMode) {
        if (state.galleryLayoutMode != GalleryLayoutMode.VerticalMasonry) return@LaunchedEffect
        var prevIndex = gridState.firstVisibleItemIndex
        var prevOffset = gridState.firstVisibleItemScrollOffset
        snapshotFlow { gridState.firstVisibleItemIndex to gridState.firstVisibleItemScrollOffset }
            .collect { (idx, offset) ->
                if (idx == 0 && offset < 24) {
                    onBottomBarVisibilityChange(true)
                } else {
                    val delta = (idx - prevIndex) * 400 + (offset - prevOffset)
                    if (delta > 36) {
                        onBottomBarVisibilityChange(false)
                    } else if (delta < -28) {
                        onBottomBarVisibilityChange(true)
                    }
                }
                prevIndex = idx
                prevOffset = offset
            }
    }

    LaunchedEffect(listState, state.galleryLayoutMode) {
        if (state.galleryLayoutMode != GalleryLayoutMode.CompactList) return@LaunchedEffect
        var prevIndex = listState.firstVisibleItemIndex
        var prevOffset = listState.firstVisibleItemScrollOffset
        snapshotFlow { listState.firstVisibleItemIndex to listState.firstVisibleItemScrollOffset }
            .collect { (idx, offset) ->
                if (idx == 0 && offset < 24) {
                    onBottomBarVisibilityChange(true)
                } else {
                    val delta = (idx - prevIndex) * 240 + (offset - prevOffset)
                    if (delta > 32) {
                        onBottomBarVisibilityChange(false)
                    } else if (delta < -24) {
                        onBottomBarVisibilityChange(true)
                    }
                }
                prevIndex = idx
                prevOffset = offset
            }
    }

    LaunchedEffect(state.highlightedAssetId, state.assets) {
        val targetId = state.highlightedAssetId ?: return@LaunchedEffect
        val idx = state.assets.indexOfFirst { it.id == targetId }
        if (idx >= 0) {
            if (state.galleryLayoutMode == GalleryLayoutMode.CompactList) {
                listState.animateScrollToItem(idx)
            } else {
                gridState.animateScrollToItem(idx)
            }
        }
    }

    val onCardClick = remember(store, onOpenAsset) {
        { asset: AssetDto ->
            if (latestIsMultiSelect) {
                val ids = latestSelectedIds
                if (asset.id in ids && ids.size == 1) {
                    store.toggleMultiSelect(false)
                } else {
                    store.toggleAssetSelection(asset.id)
                    if (latestIsExpanded && asset.id !in ids) {
                        store.selectInspectedAsset(asset.id)
                    }
                }
            } else {
                store.selectInspectedAsset(asset.id)
                onOpenAsset(asset)
            }
        }
    }

    val onCardLongClick = remember(store, haptics) {
        { asset: AssetDto ->
            store.markLongPressSeen()
            haptics.performHapticFeedback(HapticFeedbackType.LongPress)
            val ids = latestSelectedIds
            if (latestIsMultiSelect && asset.id in ids && ids.size == 1) {
                store.toggleMultiSelect(false)
            } else {
                store.toggleAssetSelection(asset.id)
                if (latestIsExpanded && asset.id !in ids) {
                    store.selectInspectedAsset(asset.id)
                }
            }
        }
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(scheme.background)
    ) {
        // 1. Active Scope & Filter Chips Row (only shown when in a sub-scope or search/color/visual filters are active)
        if (inSubScope || hasAnyFilter) {
            M3ActiveFilterChipsRow(
                state = state,
                hasAnyFilter = hasAnyFilter,
                resultCount = state.assets.size,
                store = store,
                onOpenFilterSheet = onOpenAdvancedSearch
            )
        }

        // 2. Trash Contextual Banner
        if (isTrash && state.assets.isNotEmpty()) {
            Surface(
                shape = M3Radii.MediumShape,
                color = scheme.surfaceContainer,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 6.dp)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp)
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier.weight(1f)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.DeleteOutline,
                            contentDescription = null,
                            tint = scheme.onSurfaceVariant,
                            modifier = Modifier.size(18.dp)
                        )
                        Text(
                            text = "回收站共 ${state.assets.size} 项",
                            style = MaterialTheme.typography.labelLarge,
                            color = scheme.onSurface,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        FluentButton(
                            onClick = { store.restoreAssets(state.assets.map { it.id }) },
                            variant = FluentButtonVariant.Standard,
                            size = FluentButtonSize.Xs
                        ) {
                            Icon(Icons.AutoMirrored.Rounded.Undo, contentDescription = null, modifier = Modifier.size(15.dp))
                            Text("全部恢复", style = MaterialTheme.typography.labelMedium)
                        }
                        FluentButton(
                            onClick = { showEmptyTrashConfirm = true },
                            variant = FluentButtonVariant.Danger,
                            size = FluentButtonSize.Xs
                        ) {
                            Text("清空", style = MaterialTheme.typography.labelMedium)
                        }
                    }
                }
            }
        }

        // 3. Subfolder Shortcut Pill Strip (when inside a Folder)
        if (activeFolderId != null) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 12.dp, vertical = 4.dp)
            ) {
                childFolders.forEach { child ->
                    Surface(
                        onClick = { store.selectScope(LibraryScope.Folder(child.id)) },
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
                                customHex = child.colorHex,
                                modifier = Modifier.size(16.dp)
                            )
                            Text(
                                text = child.name,
                                style = MaterialTheme.typography.labelMedium,
                                color = scheme.onSurface,
                                maxLines = 1
                            )
                            if (child.assetCount > 0) {
                                Text(
                                    text = child.assetCount.toString(),
                                    style = MaterialTheme.typography.labelSmall,
                                    color = scheme.onSurfaceVariant
                                )
                            }
                        }
                    }
                }

                Surface(
                    onClick = {
                        subfolderDraft = ""
                        showCreateSubfolderDialog = true
                    },
                    shape = CircleShape,
                    color = scheme.secondaryContainer.copy(alpha = 0.65f)
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 7.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.CreateNewFolder,
                            contentDescription = null,
                            tint = scheme.onSecondaryContainer,
                            modifier = Modifier.size(15.dp)
                        )
                        Text(
                            text = "新建子目录",
                            style = MaterialTheme.typography.labelMedium,
                            color = scheme.onSecondaryContainer
                        )
                    }
                }
            }
        }

        // 4. Main Gallery Stage (Masonry / Compact List / Empty / Loading)
        val bottomClearance = when {
            state.isMultiSelectMode -> 88.dp
            isExpandedWidth -> 24.dp
            else -> 104.dp
        }

        val showQuickstart = !state.isLoading && state.assets.isEmpty() && !hasAnyFilter &&
            state.scope == LibraryScope.AllItems && state.loadedAssetsScope == state.scope && state.libraryAssetCount == 0L
        PullToRefreshBox(
            isRefreshing = state.isSyncing,
            onRefresh = { store.syncNow() },
            modifier = Modifier.weight(1f)
        ) {
            when {
                state.isLoading && state.assets.isEmpty() -> {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        FluentSpinner(size = 32.dp)
                    }
                }
                showQuickstart -> Unit
                state.assets.isEmpty() -> {
                    val isSmartFolder = state.scope is LibraryScope.SmartFolder
                    val kind = when {
                        hasAnyFilter -> EmptyVignetteKind.NoResults
                        state.scope is LibraryScope.Folder || isSmartFolder -> EmptyVignetteKind.EmptyFolder
                        else -> EmptyVignetteKind.EmptyLibrary
                    }
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(bottom = if (isExpandedWidth) 0.dp else 56.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        MiniatureEmptyState(
                            kind = kind,
                            title = when {
                                hasAnyFilter -> "没有匹配的素材"
                                isTrash -> "回收站是空的"
                                isSmartFolder -> "暂无符合条件的素材"
                                else -> "这里还没有素材"
                            },
                            subtitle = when {
                                hasAnyFilter -> "尝试调整关键词、放宽色差范围或清空筛选条件。"
                                isTrash -> "移至回收站的素材会暂存在这里，支持随时恢复或彻底清理。"
                                isSmartFolder -> "当前智能文件夹规则下还没有匹配的灵感素材。"
                                else -> "点击右下角「+」按钮采集相册图片与链接，或从任意应用直接分享到 Charkle。"
                            },
                            actionLabel = when {
                                hasAnyFilter -> "清空筛选"
                                isTrash || isSmartFolder -> "返回全部素材"
                                else -> "导入素材"
                            },
                            onAction = when {
                                hasAnyFilter -> ({ store.clearAllFilters() })
                                isTrash || isSmartFolder -> ({ store.selectScope(LibraryScope.AllItems) })
                                else -> onOpenCapture
                            }
                        )
                    }
                }
                state.galleryLayoutMode == GalleryLayoutMode.CompactList -> {
                    val docCount = remember(state.assets) { state.assets.count { it.mediaKind == "document" } }
                    val mediaCount = state.assets.size - docCount
                    val isMixedCollection = docCount > 0 && mediaCount > 0
                    val activeFilter = if (isMixedCollection) state.compactListCategoryFilter else "all"
                    val compactAssets = remember(state.assets, activeFilter) {
                        when (activeFilter) {
                            "document" -> state.assets.filter { it.mediaKind == "document" }
                            "media" -> state.assets.filter { it.mediaKind != "document" }
                            else -> state.assets
                        }
                    }
                    val effectiveCols = if (isExpandedWidth && state.compactListColumns == 2) 2 else 1
                    val paperBg = if (c.isDark) Color(0xFF1C1D20) else Color(0xFFFFFFFF)

                    Column(modifier = Modifier.fillMaxSize()) {
                        // Studio Compact View Sub-Toolbar
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 14.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            if (isMixedCollection) {
                                StudioSegmentedControl(
                                    options = listOf(
                                        "all" to "全部 (${state.assets.size})",
                                        "document" to "文档 ($docCount)",
                                        "media" to "媒体 ($mediaCount)"
                                    ),
                                    selectedKey = activeFilter,
                                    onSelect = { store.setCompactListCategoryFilter(it) }
                                )
                            } else {
                                Text(
                                    text = "${compactAssets.size} 项",
                                    style = MaterialTheme.typography.labelMedium,
                                    color = scheme.onSurfaceVariant
                                )
                            }

                            if (isExpandedWidth) {
                                StudioSegmentedControl(
                                    options = listOf("1" to "单列", "2" to "双列"),
                                    selectedKey = effectiveCols.toString(),
                                    onSelect = { store.setCompactListColumns(it.toIntOrNull() ?: 1) }
                                )
                            }
                        }

                        val chunkedRows = remember(compactAssets, effectiveCols) {
                            if (effectiveCols == 2) compactAssets.chunked(2) else compactAssets.map { listOf(it) }
                        }

                        LazyColumn(
                            state = listState,
                            contentPadding = PaddingValues(
                                start = 12.dp,
                                end = 12.dp,
                                top = 2.dp,
                                bottom = bottomClearance
                            ),
                            verticalArrangement = Arrangement.spacedBy(if (effectiveCols == 2) 8.dp else 0.dp),
                            modifier = Modifier.fillMaxSize()
                        ) {
                            items(
                                items = chunkedRows,
                                key = { row -> row.joinToString("_") { it.id } }
                            ) { rowItems ->
                                if (effectiveCols == 2) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                                    ) {
                                        rowItems.forEach { asset ->
                                            val isChecked = state.isMultiSelectMode && asset.id in state.selectedAssetIds
                                            val isFocused = !state.isMultiSelectMode && (
                                                state.highlightedAssetId == asset.id ||
                                                    (isExpandedWidth && state.inspectedAssetId == asset.id)
                                                )
                                            val stackCount = asset.richMetadata?.versionStack?.groupId?.let { gid ->
                                                state.versionStacksByGroupId[gid]?.count { it.isTrashed == asset.isTrashed }
                                            } ?: 1
                                            Box(
                                                modifier = Modifier
                                                    .weight(1f)
                                                    .clip(M3Radii.SmallShape)
                                                    .background(paperBg, M3Radii.SmallShape)
                                                    .border(0.75.dp, scheme.outlineVariant, M3Radii.SmallShape)
                                            ) {
                                                M3CompactIndexRow(
                                                    asset = asset,
                                                    store = store,
                                                    stackCount = stackCount,
                                                    isCheckedInMultiSelect = isChecked,
                                                    isFocused = isFocused,
                                                    isMultiSelectMode = state.isMultiSelectMode,
                                                    onClick = { onCardClick(asset) },
                                                    onLongClick = { onCardLongClick(asset) },
                                                    onOpenVersionTimeline = { versionTimelineAsset = asset }
                                                )
                                            }
                                        }
                                        if (rowItems.size == 1) {
                                            Spacer(Modifier.weight(1f))
                                        }
                                    }
                                } else {
                                    val asset = rowItems.first()
                                    val isChecked = state.isMultiSelectMode && asset.id in state.selectedAssetIds
                                    val isFocused = !state.isMultiSelectMode && (
                                        state.highlightedAssetId == asset.id ||
                                            (isExpandedWidth && state.inspectedAssetId == asset.id)
                                        )
                                    val stackCount = asset.richMetadata?.versionStack?.groupId?.let { gid ->
                                        state.versionStacksByGroupId[gid]?.count { it.isTrashed == asset.isTrashed }
                                    } ?: 1
                                    Column(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .background(paperBg)
                                    ) {
                                        M3CompactIndexRow(
                                            asset = asset,
                                            store = store,
                                            stackCount = stackCount,
                                            isCheckedInMultiSelect = isChecked,
                                            isFocused = isFocused,
                                            isMultiSelectMode = state.isMultiSelectMode,
                                            onClick = { onCardClick(asset) },
                                            onLongClick = { onCardLongClick(asset) },
                                            onOpenVersionTimeline = { versionTimelineAsset = asset }
                                        )
                                        FluentHairlineDivider(modifier = Modifier.padding(horizontal = 12.dp))
                                    }
                                }
                            }
                        }
                    }
                }
                else -> {
                    LazyVerticalStaggeredGrid(
                        state = gridState,
                        columns = StaggeredGridCells.Fixed(activeCols),
                        modifier = Modifier
                            .fillMaxSize()
                            .pointerInput(minCols, maxCols) {
                                awaitEachGesture {
                                    awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                                    var cumulativeZoom = 1f
                                    var curCols = latestActiveCols
                                    var pinching = false
                                    do {
                                        val event = awaitPointerEvent(pass = PointerEventPass.Initial)
                                        val pressedCount = event.changes.count { it.pressed }
                                        if (pressedCount >= 2) {
                                            val zoom = event.calculateZoom()
                                            if (zoom != 1f) {
                                                cumulativeZoom *= zoom
                                                if (!pinching && abs(1f - cumulativeZoom) > 0.04f) {
                                                    pinching = true
                                                    curCols = latestActiveCols
                                                }
                                                if (pinching) {
                                                    event.changes.forEach {
                                                        if (it.positionChanged()) it.consume()
                                                    }
                                                    val nextCols = when {
                                                        cumulativeZoom >= 1.24f && curCols > minCols -> curCols - 1
                                                        cumulativeZoom <= 0.80f && curCols < maxCols -> curCols + 1
                                                        else -> curCols
                                                    }
                                                    if (nextCols != curCols) {
                                                        val visible = gridState.layoutInfo.visibleItemsInfo
                                                        val anchorIdx = visible.getOrNull(visible.size / 2)?.index
                                                        curCols = nextCols
                                                        cumulativeZoom = 1f
                                                        haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                                        store.setColumnCount(curCols)
                                                        if (anchorIdx != null && anchorIdx > 0) {
                                                            coroutineScope.launch {
                                                                gridState.scrollToItem(anchorIdx)
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        } else {
                                            cumulativeZoom = 1f
                                            pinching = false
                                        }
                                    } while (event.changes.any { it.pressed })
                                }
                            },
                        contentPadding = PaddingValues(
                            start = 10.dp,
                            end = 10.dp,
                            top = 4.dp,
                            bottom = bottomClearance
                        ),
                        verticalItemSpacing = 8.dp,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        items(
                            items = state.assets,
                            key = { it.id },
                            contentType = { it.mediaKind }
                        ) { asset ->
                            val isCheckedInMultiSelect = state.isMultiSelectMode && asset.id in state.selectedAssetIds
                            val isFocusedHighlight = !state.isMultiSelectMode && (
                                state.highlightedAssetId == asset.id ||
                                    (isExpandedWidth && state.inspectedAssetId == asset.id)
                                )
                            val stackCount = asset.richMetadata?.versionStack?.groupId?.let { gid ->
                                state.versionStacksByGroupId[gid]?.count { it.isTrashed == asset.isTrashed }
                            } ?: 1
                            M3ArtworkCard(
                                asset = asset,
                                store = store,
                                stackCount = stackCount,
                                isCheckedInMultiSelect = isCheckedInMultiSelect,
                                isFocusedHighlight = isFocusedHighlight,
                                isMultiSelectMode = state.isMultiSelectMode,
                                reduceMotion = reduceMotion,
                                onCardClick = onCardClick,
                                onCardLongClick = onCardLongClick
                            )
                        }
                    }
                }
            }
            LibraryQuickstart(state, store, showQuickstart, if (isExpandedWidth) 24.dp else 104.dp,
                onPasteLink, onOpenSync, modifier = Modifier.align(Alignment.BottomCenter))
        }
    }

    if (showCreateSubfolderDialog && activeFolderId != null) {
        fun submitSubfolder() {
            val clean = subfolderDraft.trim()
            if (clean.isEmpty()) return
            store.createFolder(clean, parentId = activeFolderId)
            subfolderDraft = ""
            showCreateSubfolderDialog = false
        }
        FluentDialogShell(
            title = "新建子目录",
            onDismissRequest = { showCreateSubfolderDialog = false },
            dismissButton = {
                FluentButton(
                    onClick = { showCreateSubfolderDialog = false },
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Sm
                ) { Text("取消", style = MaterialTheme.typography.labelLarge) }
            },
            confirmButton = {
                FluentButton(
                    onClick = { submitSubfolder() },
                    enabled = subfolderDraft.isNotBlank(),
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Sm
                ) { Text("创建", style = MaterialTheme.typography.labelLarge) }
            }
        ) {
            FluentTextField(
                value = subfolderDraft,
                onValueChange = { subfolderDraft = it },
                placeholder = "输入子目录名称",
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { submitSubfolder() })
            )
        }
    }

    if (showEmptyTrashConfirm && state.visibleTrashIds.isNotEmpty()) {
        val trashIds = state.visibleTrashIds
        FluentDialogShell(
            title = "清空回收站（共 ${trashIds.size} 项）？",
            subtitle = "彻底删除后将无法恢复。",
            onDismissRequest = { showEmptyTrashConfirm = false },
            dismissButton = {
                FluentButton(
                    onClick = { showEmptyTrashConfirm = false },
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Sm
                ) { Text("取消", style = MaterialTheme.typography.labelLarge) }
            },
            confirmButton = {
                FluentButton(
                    onClick = {
                        showEmptyTrashConfirm = false
                        store.permanentlyDeleteAssets(trashIds)
                    },
                    variant = FluentButtonVariant.Danger,
                    size = FluentButtonSize.Sm
                ) { Text("彻底删除", style = MaterialTheme.typography.labelLarge) }
            }
        ) {}
    }

    versionTimelineAsset?.let { targetAsset ->
        VersionTimelineBottomSheet(
            asset = targetAsset,
            store = store,
            onDismiss = { versionTimelineAsset = null },
            onOpenVersion = { picked ->
                versionTimelineAsset = null
                onOpenAsset(picked)
            },
            onComparePair = { baseId, targetId ->
                versionTimelineAsset = null
                if (onOpenVersionCompare != null) {
                    onOpenVersionCompare(targetAsset, baseId, targetId)
                } else {
                    onOpenAsset(targetAsset)
                }
            }
        )
    }
}

private fun buildGalleryFolderBreadcrumbs(folders: List<FolderDto>, targetId: String): List<FolderDto> {
    val byId = folders.associateBy { it.id.uppercase() }
    val chain = mutableListOf<FolderDto>()
    val visited = mutableSetOf<String>()
    var cur = byId[targetId.uppercase()]
    while (cur != null && visited.add(cur.id.uppercase())) {
        chain.add(0, cur)
        cur = cur.parentId?.let { byId[it.uppercase()] }
    }
    return chain
}

@Composable
private fun M3ActiveFilterChipsRow(
    state: CharkleUiState,
    hasAnyFilter: Boolean,
    resultCount: Int,
    store: CharkleAppStore,
    onOpenFilterSheet: () -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    val criteria = state.criteria
    val inSubScope = state.scope != LibraryScope.AllItems
    val folderBreadcrumbs = remember(state.scope, state.folders) {
        val fid = (state.scope as? LibraryScope.Folder)?.folderId
        if (fid != null) buildGalleryFolderBreadcrumbs(state.folders, fid) else emptyList()
    }
    val activeFolderColor = remember(state.scope, state.folders) {
        (state.scope as? LibraryScope.Folder)?.let { fScope ->
            state.folders.firstOrNull { it.id.equals(fScope.folderId, ignoreCase = true) }?.colorHex
        }
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 12.dp, vertical = 4.dp)
    ) {
        if (inSubScope) {
            if (folderBreadcrumbs.size > 1) {
                folderBreadcrumbs.dropLast(1).forEach { ancestor ->
                    Surface(
                        onClick = { store.selectScope(LibraryScope.Folder(ancestor.id)) },
                        shape = CircleShape,
                        color = scheme.surfaceContainerLow,
                        modifier = Modifier.border(0.75.dp, scheme.outlineVariant, CircleShape)
                    ) {
                        Text(
                            text = ancestor.name,
                            style = MaterialTheme.typography.labelMedium,
                            color = scheme.onSurfaceVariant,
                            maxLines = 1,
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp)
                        )
                    }
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                        contentDescription = null,
                        tint = scheme.onSurfaceVariant,
                        modifier = Modifier.size(14.dp)
                    )
                }
            }

            Surface(
                onClick = onOpenFilterSheet,
                shape = CircleShape,
                color = scheme.secondaryContainer,
                modifier = Modifier.border(0.85.dp, scheme.primary.copy(alpha = 0.45f), CircleShape)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier.padding(start = 11.dp, end = 6.dp, top = 5.dp, bottom = 5.dp)
                ) {
                    CharkleDuotoneIcon(
                        name = when (state.scope) {
                            LibraryScope.AllItems -> "library"
                            LibraryScope.Inbox -> "inbox"
                            LibraryScope.Recent -> "recent"
                            LibraryScope.Untagged -> "untagged"
                            LibraryScope.Trash -> "trash"
                            is LibraryScope.SmartFolder -> "smart-folder"
                            else -> "folder"
                        },
                        contentDescription = null,
                        active = true,
                        customHex = activeFolderColor,
                        modifier = Modifier.size(15.dp)
                    )
                    Text(
                        text = state.currentScopeTitle,
                        style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                        color = scheme.onSecondaryContainer,
                        maxLines = 1
                    )
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(20.dp)
                            .clip(CircleShape)
                            .clickable(
                                role = Role.Button,
                                onClickLabel = "返回全部素材",
                                onClick = { store.selectScope(LibraryScope.AllItems) }
                            )
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Close,
                            contentDescription = "返回全部素材",
                            tint = scheme.onSecondaryContainer,
                            modifier = Modifier.size(14.dp)
                        )
                    }
                }
            }
        }

        Text(
            text = if (hasAnyFilter) "$resultCount 项结果" else "$resultCount 项",
            style = MaterialTheme.typography.labelMedium,
            color = scheme.onSurfaceVariant,
            modifier = Modifier.padding(horizontal = 2.dp)
        )
        if (criteria.searchQuery.isNotBlank()) {
            FluentFilterChip(
                label = "「${criteria.searchQuery}」",
                selected = true,
                leadingIcon = Icons.Rounded.Close,
                onClick = { store.setSearchQuery("") }
            )
        }
        criteria.selectedColorHex?.let { hex ->
            FluentFilterChip(
                label = hex.uppercase(),
                selected = true,
                swatchColor = parseHexColor(hex),
                onClick = { store.setColorFilter(null) }
            )
        }
        criteria.kinds.forEach { kind ->
            FluentFilterChip(
                label = mediaKindDisplayLabel(kind),
                selected = true,
                onClick = { store.toggleMediaKindFilter(kind) }
            )
        }
        criteria.shape?.let { shapeKey ->
            val shapeLabel = when (shapeKey) {
                "landscape" -> "横图"
                "portrait" -> "竖图"
                "square" -> "方图"
                else -> shapeKey
            }
            FluentFilterChip(
                label = shapeLabel,
                selected = true,
                onClick = { store.setAspectShapeFilter(null) }
            )
        }
        if (criteria.minRating > 0) {
            FluentFilterChip(
                label = "${criteria.minRating}星+",
                selected = true,
                leadingIcon = Icons.Rounded.Star,
                onClick = { store.setMinRatingFilter(0) }
            )
        }
        if (criteria.onlyPinnedOffline) {
            FluentFilterChip(
                label = "仅离线",
                selected = true,
                leadingIcon = Icons.Rounded.PushPin,
                onClick = { store.toggleOnlyPinnedOfflineFilter() }
            )
        }
        criteria.tags.forEach { tag ->
            FluentFilterChip(
                label = "#$tag",
                selected = true,
                onClick = { store.toggleTagFilter(tag) }
            )
        }
        if (hasAnyFilter) {
            FluentButton(
                onClick = { store.clearAllFilters() },
                variant = FluentButtonVariant.Subtle,
                size = FluentButtonSize.Xs
            ) {
                Text("清空", style = MaterialTheme.typography.labelMedium)
            }
        }
    }
}

/**
 * Pure-Image `12dp` Concentric Material 3 Artwork Card:
 * - Zero text clutter underneath (`DESIGN.md §1.1`)
 * - Smooth inset & `2.5dp` primary ring when selected in Multi-Select mode
 */
@Composable
private fun M3ArtworkCard(
    asset: AssetDto,
    store: CharkleAppStore,
    stackCount: Int = 1,
    isCheckedInMultiSelect: Boolean,
    isFocusedHighlight: Boolean,
    isMultiSelectMode: Boolean,
    reduceMotion: Boolean,
    onCardClick: (AssetDto) -> Unit,
    onCardLongClick: (AssetDto) -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val context = LocalContext.current
    val isInlineDoc = remember(asset.mediaKind, asset.fileName, asset.mimeType) {
        isInlineDocumentCardAsset(asset)
    }
    val isSwatch = remember(asset.fileName) { isSwatchAsset(asset) }
    val isAudio = asset.mediaKind == "audio"

    val thumbFile = if (!isInlineDoc && !isSwatch && !isAudio) {
        rememberAssetThumbnailFile(
            store = store,
            assetId = asset.id,
            updatedAt = asset.updatedAt,
            previewTier = false
        )
    } else {
        null
    }
    val placeholderTint = remember(asset.primarySwatchHex) {
        parseHexColor(asset.primarySwatchHex)?.copy(alpha = 0.14f)
    } ?: scheme.surfaceContainer
    val isAlpha = remember(asset.fileName, asset.mimeType, asset.mediaKind) {
        isAlphaCapableAsset(asset)
    }
    val showAccentRing = isCheckedInMultiSelect || isFocusedHighlight
    val cardShape = M3Radii.SmallShape // 12.dp
    val rawInsetPadding by animateDpAsState(
        targetValue = if (isCheckedInMultiSelect) 5.dp else 0.dp,
        animationSpec = M3Motion.fastEffects(reduceMotion),
        label = "m3CardSelectInset"
    )
    // Compose Modifier.padding rejects negative Dp values; clamp defensively after non-overshooting spring.
    val insetPadding = rawInsetPadding.coerceAtLeast(0.dp)
    val imageRequest = remember(thumbFile, asset.id, asset.updatedAt, context) {
        thumbFile?.let { file ->
            ImageRequest.Builder(context)
                .data(file)
                .memoryCacheKey("gallery_thumb:${asset.id}:${asset.updatedAt}")
                .build()
        }
    }

    val cardAspectRatio = when {
        isInlineDoc -> 0.78f
        isSwatch -> 0.92f
        isAudio -> 1.15f
        else -> asset.aspectRatio
    }

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .aspectRatio(cardAspectRatio)
            .clip(cardShape)
            .background(
                if (isCheckedInMultiSelect) scheme.primaryContainer.copy(alpha = 0.5f) else Color.Transparent,
                cardShape
            )
            .then(
                if (showAccentRing) {
                    Modifier.border(2.5.dp, scheme.primary, cardShape)
                } else {
                    Modifier.border(0.5.dp, scheme.outlineVariant, cardShape)
                }
            )
            .semantics {
                if (isMultiSelectMode) this.selected = isCheckedInMultiSelect
            }
            .combinedClickable(
                role = Role.Button,
                onClick = { onCardClick(asset) },
                onLongClick = { onCardLongClick(asset) }
            )
    ) {
        val innerShape = if (isCheckedInMultiSelect) RoundedCornerShape(8.dp) else cardShape
        val paperBg = if (c.isDark) Color(0xFF1C1D20) else Color(0xFFFFFFFF)

        when {
            isInlineDoc -> {
                val visual = remember(asset.id, asset.fileName, asset.mimeType, asset.richMetadata) {
                    resolveDocumentFormatVisual(asset)
                }
                val accent = Color(visual.accentArgb)
                var rawText by remember(asset.id, asset.updatedAt) {
                    mutableStateOf(
                        asset.richMetadata?.textExcerpt?.takeIf { it.isNotBlank() }
                            ?: store.cachedAssetText(asset.id)
                    )
                }
                LaunchedEffect(asset.id, asset.updatedAt) {
                    if (rawText.isNullOrBlank()) {
                        rawText = runCatching { store.readAssetTextContent(asset.id) }.getOrNull()
                    }
                }
                val summary = remember(rawText, asset.title, visual.isMarkdown) {
                    rawText?.let { extractDocumentPreviewSummary(it, asset.title, visual.isMarkdown) }
                }

                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(insetPadding)
                        .clip(innerShape)
                        .background(paperBg)
                ) {
                    // Top format accent bar
                    Box(Modifier.fillMaxWidth().height(3.dp).background(accent))
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .weight(1f)
                            .padding(horizontal = 11.dp, vertical = 9.dp),
                        verticalArrangement = Arrangement.spacedBy(5.dp)
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Surface(
                                shape = RoundedCornerShape(5.dp),
                                color = accent.copy(alpha = if (c.isDark) 0.22f else 0.12f)
                            ) {
                                Text(
                                    text = visual.ext,
                                    style = MaterialTheme.typography.labelSmall.copy(
                                        fontFamily = FontFamily.Monospace,
                                        fontWeight = FontWeight.Bold
                                    ),
                                    color = accent,
                                    modifier = Modifier.padding(horizontal = 5.dp, vertical = 1.5.dp)
                                )
                            }
                            if (stackCount > 1) {
                                val verTag = asset.richMetadata?.versionStack?.displayVersionTag ?: "v$stackCount"
                                Surface(shape = CircleShape, color = c.subtleSurface) {
                                    Text(
                                        text = "$verTag/$stackCount",
                                        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                        color = c.textPrimary,
                                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.dp)
                                    )
                                }
                            }
                        }

                        Text(
                            text = asset.title,
                            style = MaterialTheme.typography.titleSmall.copy(
                                fontWeight = FontWeight.SemiBold,
                                lineHeight = 18.sp
                            ),
                            color = c.textPrimary,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis
                        )

                        if (summary != null && (summary.articleHeading != null || summary.paragraphs.isNotEmpty())) {
                            if (!summary.articleHeading.isNullOrBlank()) {
                                Text(
                                    text = summary.articleHeading,
                                    style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.Medium),
                                    color = c.textSecondary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            val bodyPreview = summary.paragraphs.take(3).joinToString("\n")
                            if (bodyPreview.isNotBlank()) {
                                Text(
                                    text = bodyPreview,
                                    style = MaterialTheme.typography.bodySmall.copy(
                                        fontSize = 11.sp,
                                        lineHeight = 16.sp
                                    ),
                                    color = c.textSecondary,
                                    maxLines = 5,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f, fill = false)
                                )
                            }
                        } else {
                            Spacer(Modifier.weight(1f))
                        }

                        Spacer(Modifier.weight(1f))
                        val spec = formatCompactSpecText(asset)
                        if (spec.isNotBlank()) {
                            Text(
                                text = spec,
                                style = MaterialTheme.typography.labelSmall,
                                color = c.textTertiary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }

            isSwatch -> {
                val hex = (asset.dominantColors.firstOrNull()?.hex
                    ?: Regex("#[0-9A-Fa-f]{6}").find(asset.title)?.value
                    ?: "#2A60E0").uppercase(Locale.ROOT)
                val color = parseHexColor(hex) ?: c.accent
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(insetPadding)
                        .clip(innerShape)
                        .background(paperBg)
                ) {
                    Box(Modifier.fillMaxWidth().weight(1f).background(color))
                    Column(
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 8.dp),
                        verticalArrangement = Arrangement.spacedBy(2.dp)
                    ) {
                        Text(
                            text = hex,
                            style = MaterialTheme.typography.labelMedium.copy(
                                fontFamily = FontFamily.Monospace,
                                fontWeight = FontWeight.SemiBold
                            ),
                            color = c.textPrimary,
                            maxLines = 1
                        )
                        Text(
                            text = asset.title,
                            style = MaterialTheme.typography.labelSmall,
                            color = c.textSecondary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            }

            isAudio -> {
                val peaks = remember(asset.id, asset.waveformPeaks) {
                    if (asset.waveformPeaks.isNotEmpty()) asset.waveformPeaks.take(28)
                    else List(24) { idx ->
                        (0.24f + 0.56f * abs(sin(idx * 0.52 + (asset.id.hashCode() and 7))).toFloat())
                    }
                }
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(insetPadding)
                        .clip(innerShape)
                        .background(paperBg)
                        .padding(12.dp),
                    verticalArrangement = Arrangement.SpaceBetween
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(Icons.Rounded.GraphicEq, null, tint = c.accent, modifier = Modifier.size(18.dp))
                        val dur = formatVideoDurationText(asset.durationSeconds)
                        if (dur != null) {
                            Text(
                                text = dur,
                                style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                color = c.textSecondary
                            )
                        }
                    }
                    Canvas(modifier = Modifier.fillMaxWidth().height(42.dp)) {
                        val n = peaks.size.coerceAtLeast(1)
                        val step = size.width / n
                        val w = (step * 0.55f).coerceIn(2.dp.toPx(), 4.dp.toPx())
                        val cy = size.height / 2f
                        peaks.forEachIndexed { idx, p ->
                            val h = (p.coerceIn(0.15f, 1f) * size.height * 0.85f).coerceAtLeast(4.dp.toPx())
                            drawRoundRect(
                                color = c.accent.copy(alpha = 0.78f),
                                topLeft = Offset(idx * step + (step - w) / 2f, cy - h / 2f),
                                size = Size(w, h),
                                cornerRadius = CornerRadius(w / 2f, w / 2f)
                            )
                        }
                    }
                    Text(
                        text = asset.title,
                        style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.Medium),
                        color = c.textPrimary,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }

            else -> {
                val innerModifier = Modifier
                    .fillMaxSize()
                    .padding(insetPadding)
                    .clip(innerShape)
                    .then(
                        if (isAlpha) Modifier.fluentCheckerboardBackground(8.dp)
                        else Modifier.background(placeholderTint)
                    )

                if (imageRequest != null) {
                    AsyncImage(
                        model = imageRequest,
                        contentDescription = asset.title,
                        contentScale = ContentScale.Crop,
                        modifier = innerModifier
                    )
                } else {
                    val fallbackIcon = when (asset.mediaKind) {
                        "video" -> Icons.Rounded.Videocam
                        "audio" -> Icons.Rounded.AudioFile
                        "webBookmark" -> Icons.Rounded.Language
                        "model3D" -> Icons.Rounded.ViewInAr
                        "document", "designFile" -> Icons.Rounded.Description
                        else -> Icons.Rounded.Image
                    }
                    Box(innerModifier, contentAlignment = Alignment.Center) {
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                            modifier = Modifier.padding(10.dp)
                        ) {
                            Icon(
                                imageVector = fallbackIcon,
                                contentDescription = asset.title,
                                tint = c.textTertiary,
                                modifier = Modifier.size(28.dp)
                            )
                            val ext = documentFormatLabel(asset)
                            if (ext.isNotBlank()) {
                                Text(
                                    text = ext,
                                    style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                    color = c.textSecondary
                                )
                            }
                        }
                    }
                }
            }
        }

        // Top-End Media / Format / Stack Badge (for non-inline-doc visual cards)
        val topEndBadge = when {
            isInlineDoc -> null
            asset.mediaKind == "video" -> "VIDEO"
            asset.mediaKind == "animatedImage" -> "GIF"
            isPdfDocument(asset) -> "PDF"
            asset.mediaKind == "model3D" -> (asset.richMetadata?.model3DFormat ?: documentFormatLabel(asset)).ifBlank { "3D" }.uppercase()
            asset.mediaKind == "designFile" -> documentFormatLabel(asset).ifBlank { "DESIGN" }
            else -> null
        }

        if (topEndBadge != null || (!isInlineDoc && stackCount > 1)) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(7.dp)
            ) {
                if (!isInlineDoc && stackCount > 1) {
                    val verTag = asset.richMetadata?.versionStack?.displayVersionTag ?: "v$stackCount"
                    Surface(shape = CircleShape, color = Color(0xCC141518)) {
                        Text(
                            text = "$verTag/$stackCount",
                            style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                            color = Color.White,
                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.5.dp)
                        )
                    }
                }
                if (topEndBadge != null) {
                    Surface(shape = CircleShape, color = Color(0xB8141518)) {
                        Row(
                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.5.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(2.dp)
                        ) {
                            if (topEndBadge == "VIDEO") {
                                Icon(
                                    imageVector = Icons.Rounded.PlayArrow,
                                    contentDescription = "视频",
                                    tint = Color.White,
                                    modifier = Modifier.size(13.dp)
                                )
                            } else {
                                Text(
                                    text = topEndBadge,
                                    style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                    color = Color.White
                                )
                            }
                        }
                    }
                }
            }
        }

        // Rating Pill Badge
        if (asset.rating > 0 && !isMultiSelectMode) {
            Surface(
                shape = CircleShape,
                color = Color(0xB3141518),
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(8.dp)
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Star,
                        contentDescription = null,
                        tint = Color(0xFFF2B23E),
                        modifier = Modifier.size(12.dp)
                    )
                    Text(
                        text = asset.rating.toString(),
                        style = MaterialTheme.typography.labelSmall,
                        color = Color.White
                    )
                }
            }
        }

        // Native Android Circular Multi-Select Checkmark
        if (isMultiSelectMode) {
            Box(
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .padding(8.dp)
                    .size(24.dp)
                    .clip(CircleShape)
                    .background(if (isCheckedInMultiSelect) scheme.primary else Color(0x8A141518))
                    .then(
                        if (!isCheckedInMultiSelect) {
                            Modifier.border(1.5.dp, Color.White.copy(alpha = 0.9f), CircleShape)
                        } else {
                            Modifier
                        }
                    ),
                contentAlignment = Alignment.Center
            ) {
                if (isCheckedInMultiSelect) {
                    Icon(
                        imageVector = Icons.Rounded.Check,
                        contentDescription = "已选中",
                        tint = scheme.onPrimary,
                        modifier = Modifier.size(15.dp)
                    )
                }
            }
        }
    }
}

@Composable
private fun M3CompactIndexRow(
    asset: AssetDto,
    store: CharkleAppStore,
    stackCount: Int = 1,
    isCheckedInMultiSelect: Boolean,
    isFocused: Boolean,
    isMultiSelectMode: Boolean,
    onClick: () -> Unit,
    onLongClick: () -> Unit,
    onOpenVersionTimeline: () -> Unit = {}
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val isDoc = asset.mediaKind == "document" && !isSwatchAsset(asset)
    val isSwatch = isSwatchAsset(asset)
    val thumbFile = if (!isSwatch && (!isDoc || isPdfDocument(asset))) {
        rememberAssetThumbnailFile(
            store = store,
            assetId = asset.id,
            updatedAt = asset.updatedAt,
            previewTier = false
        )
    } else {
        null
    }
    val isAlpha = remember(asset.fileName, asset.mimeType, asset.mediaKind) {
        isAlphaCapableAsset(asset)
    }
    val visual = remember(asset.id, asset.fileName, asset.mimeType, asset.richMetadata) {
        resolveDocumentFormatVisual(asset)
    }
    val verTag = asset.richMetadata?.versionStack?.displayVersionTag ?: "v$stackCount"

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(M3Radii.SmallShape)
            .background(
                when {
                    isCheckedInMultiSelect -> scheme.secondaryContainer
                    isFocused -> scheme.surfaceContainerHigh
                    else -> Color.Transparent
                }
            )
            .combinedClickable(
                role = Role.Button,
                onClick = onClick,
                onLongClick = onLongClick
            )
            .padding(horizontal = 12.dp, vertical = 10.dp)
    ) {
        if (isMultiSelectMode) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(22.dp)
                    .clip(CircleShape)
                    .background(if (isCheckedInMultiSelect) scheme.primary else Color.Transparent)
                    .border(
                        width = 1.5.dp,
                        color = if (isCheckedInMultiSelect) scheme.primary else scheme.outline,
                        shape = CircleShape
                    )
            ) {
                if (isCheckedInMultiSelect) {
                    Icon(Icons.Rounded.Check, contentDescription = null, tint = scheme.onPrimary, modifier = Modifier.size(14.dp))
                }
            }
        }

        // Left Thumbnail / Document Sheet Miniature (with subtle back-sheet offset when version-stacked)
        if (isDoc) {
            val accent = Color(visual.accentArgb)
            Box(modifier = Modifier.size(width = 42.dp, height = 50.dp), contentAlignment = Alignment.Center) {
                if (stackCount > 1) {
                    Box(
                        modifier = Modifier
                            .offset(x = 3.dp, y = (-2).dp)
                            .size(width = 36.dp, height = 46.dp)
                            .clip(RoundedCornerShape(6.dp))
                            .background(c.subtleSurface)
                            .border(0.5.dp, scheme.outlineVariant, RoundedCornerShape(6.dp))
                    )
                }
                Box(
                    modifier = Modifier
                        .size(width = 38.dp, height = 48.dp)
                        .clip(RoundedCornerShape(6.dp))
                        .background(if (c.isDark) Color(0xFF23252A) else Color.White)
                        .border(0.75.dp, scheme.outlineVariant, RoundedCornerShape(6.dp)),
                    contentAlignment = Alignment.Center
                ) {
                    if (thumbFile != null) {
                        AsyncImage(
                            model = thumbFile,
                            contentDescription = asset.title,
                            contentScale = ContentScale.Crop,
                            modifier = Modifier.fillMaxSize()
                        )
                    } else {
                        Column(modifier = Modifier.fillMaxSize()) {
                            Box(Modifier.fillMaxWidth().height(3.dp).background(accent))
                            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                                Text(
                                    text = visual.ext.take(4),
                                    style = MaterialTheme.typography.labelSmall.copy(
                                        fontSize = 9.sp,
                                        fontFamily = FontFamily.Monospace,
                                        fontWeight = FontWeight.Bold
                                    ),
                                    color = accent
                                )
                            }
                        }
                    }
                }
            }
        } else {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(46.dp)
                    .clip(M3Radii.ExtraSmallShape)
                    .then(
                        when {
                            isSwatch -> Modifier.background(parseHexColor(asset.primarySwatchHex) ?: c.accent)
                            isAlpha -> Modifier.fluentCheckerboardBackground(6.dp)
                            else -> Modifier.background(scheme.surfaceContainer)
                        }
                    )
                    .border(0.5.dp, scheme.outlineVariant, M3Radii.ExtraSmallShape)
            ) {
                if (thumbFile != null) {
                    AsyncImage(
                        model = thumbFile,
                        contentDescription = asset.title,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.fillMaxSize()
                    )
                } else if (!isSwatch) {
                    val icon = when (asset.mediaKind) {
                        "audio" -> Icons.Rounded.GraphicEq
                        "model3D" -> Icons.Rounded.ViewInAr
                        "video" -> Icons.Rounded.Videocam
                        else -> Icons.Rounded.Image
                    }
                    Icon(icon, contentDescription = null, tint = scheme.onSurfaceVariant, modifier = Modifier.size(20.dp))
                }
            }
        }

        // Center Title, Spec, Tags & Audio-Only Waveform Sparkbar (Zero 12-stick doc barcode!)
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(3.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Text(
                    text = asset.title,
                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                    color = scheme.onSurface,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false)
                )
                if (stackCount > 1 && !isMultiSelectMode) {
                    Surface(
                        onClick = onOpenVersionTimeline,
                        shape = CircleShape,
                        color = c.subtleSurface,
                        modifier = Modifier.border(0.5.dp, scheme.outlineVariant, CircleShape)
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier.padding(start = 6.dp, end = 3.dp, top = 1.dp, bottom = 1.dp)
                        ) {
                            Text(
                                text = "$verTag/$stackCount",
                                style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                color = scheme.onSurface
                            )
                            Icon(
                                imageVector = Icons.Rounded.ArrowDropDown,
                                contentDescription = "查看历史版本",
                                tint = scheme.onSurfaceVariant,
                                modifier = Modifier.size(14.dp)
                            )
                        }
                    }
                }
            }

            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                val spec = formatCompactSpecText(asset)
                Text(
                    text = spec.ifBlank { asset.displayTypeLabel },
                    style = MaterialTheme.typography.labelSmall,
                    color = scheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                if (asset.mediaKind == "audio" && asset.waveformPeaks.isNotEmpty()) {
                    val sparkPeaks = remember(asset.id, asset.waveformPeaks) { asset.waveformPeaks.take(14) }
                    Canvas(modifier = Modifier.width(44.dp).height(12.dp)) {
                        val step = size.width / sparkPeaks.size.coerceAtLeast(1)
                        val w = (step * 0.55f).coerceAtLeast(1.5.dp.toPx())
                        val cy = size.height / 2f
                        sparkPeaks.forEachIndexed { idx, p ->
                            val h = (p.coerceIn(0.2f, 1f) * size.height).coerceAtLeast(2.dp.toPx())
                            drawRoundRect(
                                color = c.accent.copy(alpha = 0.72f),
                                topLeft = Offset(idx * step, cy - h / 2f),
                                size = Size(w, h),
                                cornerRadius = CornerRadius(w / 2f, w / 2f)
                            )
                        }
                    }
                }
                if (asset.tags.isNotEmpty()) {
                    Text(
                        text = "#${asset.tags.first()}",
                        style = MaterialTheme.typography.labelSmall,
                        color = scheme.primary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        }

        // Right-aligned timestamp & optional rating
        Column(
            horizontalAlignment = Alignment.End,
            verticalArrangement = Arrangement.spacedBy(3.dp)
        ) {
            Text(
                text = formatVersionShortTimestamp(asset.updatedAt.takeIf { it > 0.0 } ?: asset.createdAt),
                style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                color = scheme.onSurfaceVariant
            )
            if (asset.rating > 0) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Icon(Icons.Rounded.Star, contentDescription = null, tint = Color(0xFFE5A93B), modifier = Modifier.size(12.dp))
                    Text(asset.rating.toString(), style = MaterialTheme.typography.labelSmall, color = scheme.onSurfaceVariant)
                }
            }
        }
    }
}
