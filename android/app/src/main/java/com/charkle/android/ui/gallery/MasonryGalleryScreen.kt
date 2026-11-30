@file:OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)

package com.charkle.android.ui.gallery

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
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
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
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
import androidx.compose.material.icons.automirrored.rounded.Sort
import androidx.compose.material.icons.automirrored.rounded.Undo
import androidx.compose.material.icons.automirrored.rounded.ViewList
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.AudioFile
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.CreateNewFolder
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.FilterList
import androidx.compose.material.icons.rounded.GridView
import androidx.compose.material.icons.rounded.Image
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.Language
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.Remove
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.Videocam
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import coil3.request.ImageRequest
import com.charkle.android.core.AssetDto
import com.charkle.android.core.FilterCriteriaDto
import com.charkle.android.core.FolderDto
import com.charkle.android.designsystem.CharkleDuotoneIcon
import com.charkle.android.designsystem.CharklePaletteTokens
import com.charkle.android.designsystem.EmptyVignetteKind
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentDialogShell
import com.charkle.android.designsystem.FluentFilterChip
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentIconButton
import com.charkle.android.designsystem.FluentMotion
import com.charkle.android.designsystem.FluentRadii
import com.charkle.android.designsystem.FluentSegmentOption
import com.charkle.android.designsystem.FluentSegmentedControl
import com.charkle.android.designsystem.FluentSpinner
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.MiniatureEmptyState
import com.charkle.android.designsystem.fluentCardBorder
import com.charkle.android.designsystem.fluentCheckerboardBackground
import com.charkle.android.designsystem.fluentFlyoutBorder
import com.charkle.android.designsystem.parseHexColor
import com.charkle.android.designsystem.rememberAssetThumbnailFile
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import com.charkle.android.store.GalleryLayoutMode
import com.charkle.android.store.LibraryScope
import kotlinx.coroutines.launch
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

private val SORT_OPTIONS: List<Pair<String, String>> = listOf(
    "newest" to "最新导入",
    "oldest" to "最早导入",
    "nameAsc" to "名称排序",
    "ratingDesc" to "评分优先",
    "fileSizeDesc" to "文件大小"
)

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

private fun isAlphaCapableAsset(asset: AssetDto): Boolean {
    val lower = asset.fileName.lowercase(Locale.ROOT)
    val mime = asset.mimeType.lowercase(Locale.ROOT)
    return lower.endsWith(".png") ||
        lower.endsWith(".webp") ||
        lower.endsWith(".svg") ||
        lower.endsWith(".gif") ||
        mime == "image/png" ||
        mime == "image/webp" ||
        mime == "image/svg+xml" ||
        mime == "image/gif" ||
        asset.mediaKind == "designFile"
}

/**
 * Windows 11 Fluent 2 Gallery Stage (`GalleryView.tsx` + `TopFilterCapsule.tsx` 1:1 Android Port):
 * - Clean header with section heading, Filter toggle, Sort dropdown, and View/Density popover
 * - Expandable inline Fluent Visual Filter card (media kinds, aspect ratios, 10 studio swatches, rating)
 * - Contextual single-row Fluent strips for Subfolder shortcuts and Trash recovery
 * - Pure-image virtualized Vertical Masonry (`8dp` cards, alpha checkerboard, pinch zoom) & Compact List
 */
@Composable
fun MasonryGalleryScreen(
    state: CharkleUiState,
    store: CharkleAppStore,
    onOpenAdvancedSearch: () -> Unit,
    onOpenCapture: () -> Unit,
    onOpenAsset: (AssetDto) -> Unit,
    isExpandedWidth: Boolean = false,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val reduceMotion = LocalCharkleReduceMotion.current
    val haptics = LocalHapticFeedback.current
    val gridState = rememberLazyStaggeredGridState()
    val coroutineScope = rememberCoroutineScope()

    val minCols = if (isExpandedWidth) 2 else 1
    val maxCols = if (isExpandedWidth) 7 else 5
    val activeCols = state.columnCount.coerceIn(minCols, maxCols)
    val latestActiveCols by rememberUpdatedState(activeCols)
    val latestIsMultiSelect by rememberUpdatedState(state.isMultiSelectMode)
    val latestSelectedIds by rememberUpdatedState(state.selectedAssetIds)
    val latestIsExpanded by rememberUpdatedState(isExpandedWidth)

    var sortMenuExpanded by remember { mutableStateOf(false) }
    var viewMenuExpanded by remember { mutableStateOf(false) }
    var showCreateSubfolderDialog by remember { mutableStateOf(false) }
    var subfolderDraft by remember { mutableStateOf("") }
    var showEmptyTrashConfirm by remember { mutableStateOf(false) }

    val visualFilterCount = remember(state.criteria) { countActiveVisualFilters(state.criteria) }
    val hasAnyFilter = visualFilterCount > 0 || state.criteria.searchQuery.isNotBlank()
    val isTrash = state.scope == LibraryScope.Trash
    val activeFolderId = (state.scope as? LibraryScope.Folder)?.folderId
    val childFolders = remember(activeFolderId, state.folders) {
        if (activeFolderId == null) emptyList()
        else state.folders
            .filter { it.parentId.equals(activeFolderId, ignoreCase = true) }
            .sortedWith(compareBy<FolderDto> { it.sortOrder }.thenBy { it.name.lowercase() })
    }

    LaunchedEffect(state.highlightedAssetId, state.assets) {
        val targetId = state.highlightedAssetId ?: return@LaunchedEffect
        val idx = state.assets.indexOfFirst { it.id == targetId }
        if (idx >= 0) {
            gridState.animateScrollToItem(idx)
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

    val currentSortLabel = remember(state.criteria.sortBy) {
        SORT_OPTIONS.firstOrNull { it.first == state.criteria.sortBy }?.second ?: "最新导入"
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(c.canvasSurface)
    ) {
        // 1. Windows Fluent 2 Gallery Header (`TopFilterCapsule.tsx`)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.weight(1f)
            ) {
                Text(
                    text = state.currentScopeTitle,
                    style = if (isExpandedWidth) MaterialTheme.typography.headlineMedium else MaterialTheme.typography.headlineSmall,
                    color = c.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false)
                )
                if (!state.isLoading) {
                    Text(
                        text = state.assets.size.toString(),
                        style = MaterialTheme.typography.labelMedium,
                        color = c.textTertiary,
                        maxLines = 1
                    )
                }
            }

            // Filter Toggle Button
            FluentButton(
                onClick = { store.toggleVisualFilterBar() },
                variant = FluentButtonVariant.Standard,
                size = FluentButtonSize.Xs,
                active = state.isVisualFilterBarOpen || visualFilterCount > 0
            ) {
                Icon(Icons.Rounded.FilterList, contentDescription = "筛选", modifier = Modifier.size(15.dp))
                if (isExpandedWidth) {
                    Text("筛选", style = MaterialTheme.typography.labelMedium)
                }
                if (visualFilterCount > 0) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(16.dp)
                            .clip(CircleShape)
                            .background(c.accent)
                    ) {
                        Text(
                            text = visualFilterCount.toString(),
                            style = MaterialTheme.typography.labelSmall,
                            color = c.accentText
                        )
                    }
                }
            }

            // Sort Dropdown Button
            Box {
                FluentButton(
                    onClick = { sortMenuExpanded = true },
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Xs
                ) {
                    Icon(Icons.AutoMirrored.Rounded.Sort, contentDescription = "排序", modifier = Modifier.size(15.dp))
                    if (isExpandedWidth) {
                        Text(currentSortLabel, style = MaterialTheme.typography.labelMedium)
                    }
                    Icon(Icons.Rounded.KeyboardArrowDown, contentDescription = null, modifier = Modifier.size(14.dp))
                }
                DropdownMenu(
                    expanded = sortMenuExpanded,
                    onDismissRequest = { sortMenuExpanded = false },
                    containerColor = c.elevatedSurface
                ) {
                    SORT_OPTIONS.forEach { (key, label) ->
                        val selected = state.criteria.sortBy == key
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = label,
                                    style = MaterialTheme.typography.bodyMedium.copy(
                                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal
                                    ),
                                    color = if (selected) c.accent else c.textPrimary
                                )
                            },
                            trailingIcon = if (selected) {
                                { Icon(Icons.Rounded.Check, contentDescription = null, tint = c.accent, modifier = Modifier.size(16.dp)) }
                            } else {
                                null
                            },
                            onClick = {
                                sortMenuExpanded = false
                                store.setSortOrder(key)
                            }
                        )
                    }
                }
            }

            // View & Density Popover Button
            Box {
                FluentButton(
                    onClick = { viewMenuExpanded = true },
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Xs,
                    active = viewMenuExpanded
                ) {
                    Icon(
                        imageVector = if (state.galleryLayoutMode == GalleryLayoutMode.CompactList) {
                            Icons.AutoMirrored.Rounded.ViewList
                        } else {
                            Icons.Rounded.GridView
                        },
                        contentDescription = "视图",
                        modifier = Modifier.size(15.dp)
                    )
                    if (isExpandedWidth) {
                        Text("视图", style = MaterialTheme.typography.labelMedium)
                    }
                    Icon(Icons.Rounded.KeyboardArrowDown, contentDescription = null, modifier = Modifier.size(14.dp))
                }
                DropdownMenu(
                    expanded = viewMenuExpanded,
                    onDismissRequest = { viewMenuExpanded = false },
                    containerColor = c.elevatedSurface
                ) {
                    Column(
                        modifier = Modifier
                            .width(236.dp)
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Text("布局模式", style = MaterialTheme.typography.labelMedium, color = c.textSecondary)
                        FluentSegmentedControl(
                            options = listOf(
                                FluentSegmentOption("瀑布流", Icons.Rounded.GridView),
                                FluentSegmentOption("紧凑列表", Icons.AutoMirrored.Rounded.ViewList)
                            ),
                            selectedIndex = if (state.galleryLayoutMode == GalleryLayoutMode.CompactList) 1 else 0,
                            onSelect = { idx ->
                                store.setGalleryLayoutMode(
                                    if (idx == 1) GalleryLayoutMode.CompactList else GalleryLayoutMode.VerticalMasonry
                                )
                            },
                            modifier = Modifier.fillMaxWidth()
                        )
                        if (state.galleryLayoutMode == GalleryLayoutMode.VerticalMasonry) {
                            FluentHairlineDivider()
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween
                            ) {
                                Text("网格列数", style = MaterialTheme.typography.labelMedium, color = c.textSecondary)
                                Text("$activeCols 列", style = MaterialTheme.typography.labelMedium, color = c.textPrimary)
                            }
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                FluentIconButton(
                                    icon = Icons.Rounded.Remove,
                                    contentDescription = "减少列数",
                                    enabled = activeCols > minCols,
                                    variant = FluentButtonVariant.Standard,
                                    onClick = { store.setColumnCount(activeCols - 1) },
                                    buttonSize = 28.dp,
                                    iconSize = 15.dp
                                )
                                Slider(
                                    value = activeCols.toFloat(),
                                    onValueChange = { store.setColumnCount(it.roundToInt()) },
                                    valueRange = minCols.toFloat()..maxCols.toFloat(),
                                    steps = (maxCols - minCols - 1).coerceAtLeast(0),
                                    colors = SliderDefaults.colors(
                                        thumbColor = c.accent,
                                        activeTrackColor = c.accent,
                                        inactiveTrackColor = c.subtleSurface
                                    ),
                                    modifier = Modifier.weight(1f)
                                )
                                FluentIconButton(
                                    icon = Icons.Rounded.Add,
                                    contentDescription = "增加列数",
                                    enabled = activeCols < maxCols,
                                    variant = FluentButtonVariant.Standard,
                                    onClick = { store.setColumnCount(activeCols + 1) },
                                    buttonSize = 28.dp,
                                    iconSize = 15.dp
                                )
                            }
                        }
                    }
                }
            }
        }

        // 2. Expandable Fluent Visual Filter Card (`visual-filter-bar`)
        AnimatedVisibility(
            visible = state.isVisualFilterBarOpen,
            enter = fadeIn(FluentMotion.fastSpec(reduceMotion)) + expandVertically(FluentMotion.fastSpec(reduceMotion)),
            exit = fadeOut(FluentMotion.exitSpec(reduceMotion)) + shrinkVertically(FluentMotion.exitSpec(reduceMotion))
        ) {
            FluentInlineVisualFilterBar(
                criteria = state.criteria,
                store = store,
                onOpenAdvancedSearch = onOpenAdvancedSearch,
                modifier = Modifier.padding(start = 12.dp, end = 12.dp, bottom = 8.dp)
            )
        }

        // 3. Contextual Single-Row Fluent Strips (Subfolders / Trash)
        if (isTrash && state.assets.isNotEmpty()) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 12.dp, end = 12.dp, bottom = 8.dp)
                    .clip(FluentRadii.CardShape)
                    .background(c.acrylicBarSurface, FluentRadii.CardShape)
                    .fluentFlyoutBorder(FluentRadii.CardShape)
                    .padding(horizontal = 12.dp, vertical = 7.dp)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier.weight(1f)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.DeleteOutline,
                        contentDescription = null,
                        tint = c.textSecondary,
                        modifier = Modifier.size(16.dp)
                    )
                    Text(
                        text = "回收站 共 ${state.assets.size} 项",
                        style = MaterialTheme.typography.labelLarge,
                        color = c.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    FluentButton(
                        onClick = { store.restoreAssets(state.assets.map { it.id }) },
                        variant = FluentButtonVariant.Standard,
                        size = FluentButtonSize.Xs
                    ) {
                        Icon(Icons.AutoMirrored.Rounded.Undo, contentDescription = null, modifier = Modifier.size(14.dp))
                        Text("全部放回", style = MaterialTheme.typography.labelMedium)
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

        if (activeFolderId != null) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 12.dp, end = 12.dp, bottom = 8.dp)
                    .clip(FluentRadii.CardShape)
                    .background(c.acrylicBarSurface, FluentRadii.CardShape)
                    .fluentFlyoutBorder(FluentRadii.CardShape)
                    .padding(horizontal = 8.dp, vertical = 6.dp)
            ) {
                if (childFolders.isNotEmpty()) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier
                            .weight(1f)
                            .horizontalScroll(rememberScrollState())
                    ) {
                        childFolders.forEach { child ->
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                modifier = Modifier
                                    .clip(FluentRadii.ControlShape)
                                    .background(c.subtleHover, FluentRadii.ControlShape)
                                    .fluentCardBorder(FluentRadii.ControlShape)
                                    .clickable { store.selectScope(LibraryScope.Folder(child.id)) }
                                    .padding(horizontal = 10.dp, vertical = 6.dp)
                            ) {
                                CharkleDuotoneIcon(
                                    name = "folder",
                                    contentDescription = null,
                                    customHex = child.colorHex,
                                    modifier = Modifier.size(15.dp)
                                )
                                Text(
                                    text = child.name,
                                    style = MaterialTheme.typography.labelMedium,
                                    color = c.textPrimary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                if (child.assetCount > 0) {
                                    Text(
                                        text = child.assetCount.toString(),
                                        style = MaterialTheme.typography.labelSmall,
                                        color = c.textTertiary
                                    )
                                }
                            }
                        }
                    }
                } else {
                    Spacer(Modifier.weight(1f))
                }

                FluentButton(
                    onClick = {
                        subfolderDraft = ""
                        showCreateSubfolderDialog = true
                    },
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Xs
                ) {
                    Icon(Icons.Rounded.CreateNewFolder, contentDescription = null, tint = c.accent, modifier = Modifier.size(15.dp))
                    Text("新建子文件夹", style = MaterialTheme.typography.labelMedium, color = c.accent)
                }
            }
        }

        // 4. Main Gallery Stage (Masonry / Compact List / Empty / Loading)
        PullToRefreshBox(
            isRefreshing = state.isSyncing,
            onRefresh = { store.reloadLibrary(quiet = true) },
            modifier = Modifier.weight(1f)
        ) {
            when {
                state.isLoading && state.assets.isEmpty() -> {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        FluentSpinner(size = 28.dp)
                    }
                }
                state.assets.isEmpty() -> {
                    val isSmartFolder = state.scope is LibraryScope.SmartFolder
                    val kind = when {
                        hasAnyFilter -> EmptyVignetteKind.NoResults
                        state.scope is LibraryScope.Folder || isSmartFolder -> EmptyVignetteKind.EmptyFolder
                        else -> EmptyVignetteKind.EmptyLibrary
                    }
                    Box(
                        modifier = Modifier.fillMaxSize(),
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
                                hasAnyFilter -> "尝试调整关键词、放宽色差范围或清除筛选条件。"
                                isTrash -> "移至回收站的素材会暂存在这里，支持随时放回或彻底清理。"
                                isSmartFolder -> "当前智能文件夹规则下还没有匹配的灵感素材。"
                                else -> "点击顶栏「+」导入图片与链接，或在任意应用中直接分享到 Charkle。"
                            },
                            actionLabel = when {
                                hasAnyFilter -> "清除筛选"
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
                    LazyColumn(
                        contentPadding = PaddingValues(
                            start = 12.dp,
                            end = 12.dp,
                            top = 2.dp,
                            bottom = if (state.isMultiSelectMode) 76.dp else 20.dp
                        ),
                        modifier = Modifier.fillMaxSize()
                    ) {
                        items(state.assets, key = { it.id }, contentType = { it.mediaKind }) { asset ->
                            val isChecked = state.isMultiSelectMode && asset.id in state.selectedAssetIds
                            val isFocused = !state.isMultiSelectMode && (
                                state.highlightedAssetId == asset.id ||
                                    (isExpandedWidth && state.inspectedAssetId == asset.id)
                                )
                            CompactIndexRow(
                                asset = asset,
                                store = store,
                                isCheckedInMultiSelect = isChecked,
                                isFocused = isFocused,
                                isMultiSelectMode = state.isMultiSelectMode,
                                onClick = { onCardClick(asset) },
                                onLongClick = { onCardLongClick(asset) }
                            )
                            FluentHairlineDivider()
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
                            start = 12.dp,
                            end = 12.dp,
                            top = 2.dp,
                            bottom = if (state.isMultiSelectMode) 76.dp else 20.dp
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
                            FluentArtworkCard(
                                asset = asset,
                                store = store,
                                isCheckedInMultiSelect = isCheckedInMultiSelect,
                                isFocusedHighlight = isFocusedHighlight,
                                isMultiSelectMode = state.isMultiSelectMode,
                                onCardClick = onCardClick,
                                onCardLongClick = onCardLongClick
                            )
                        }
                    }
                }
            }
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
            title = "新建子文件夹",
            onDismissRequest = { showCreateSubfolderDialog = false },
            dismissButton = {
                FluentButton(
                    onClick = { showCreateSubfolderDialog = false },
                    variant = FluentButtonVariant.Standard,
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
                placeholder = "子文件夹名称",
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { submitSubfolder() })
            )
        }
    }

    if (showEmptyTrashConfirm) {
        val trashIds = state.assets.map { it.id }
        FluentDialogShell(
            title = "清空回收站（共 ${trashIds.size} 项）？",
            subtitle = "彻底删除后将无法从回收站恢复。",
            onDismissRequest = { showEmptyTrashConfirm = false },
            dismissButton = {
                FluentButton(
                    onClick = { showEmptyTrashConfirm = false },
                    variant = FluentButtonVariant.Standard,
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
}

@Composable
private fun FluentInlineVisualFilterBar(
    criteria: FilterCriteriaDto,
    store: CharkleAppStore,
    onOpenAdvancedSearch: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    var toleranceSlider by remember(criteria.colorTolerance) {
        mutableFloatStateOf(criteria.colorTolerance.toFloat())
    }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .clip(FluentRadii.CardShape)
            .background(c.acrylicBarSurface, FluentRadii.CardShape)
            .fluentFlyoutBorder(FluentRadii.CardShape)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        // Row 1: Media Kinds + Rating + Offline
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            FluentFilterChip(
                label = "图片",
                selected = "image" in criteria.kinds,
                leadingIcon = Icons.Rounded.Image,
                onClick = { store.toggleMediaKindFilter("image") }
            )
            FluentFilterChip(
                label = "视频",
                selected = "video" in criteria.kinds,
                leadingIcon = Icons.Rounded.Videocam,
                onClick = { store.toggleMediaKindFilter("video") }
            )
            FluentFilterChip(
                label = "网页",
                selected = "webBookmark" in criteria.kinds,
                leadingIcon = Icons.Rounded.Language,
                onClick = { store.toggleMediaKindFilter("webBookmark") }
            )
            FluentFilterChip(
                label = "文档",
                selected = "document" in criteria.kinds,
                leadingIcon = Icons.Rounded.Description,
                onClick = { store.toggleMediaKindFilter("document") }
            )
            FluentFilterChip(
                label = "高星",
                selected = criteria.minRating >= 4,
                leadingIcon = Icons.Rounded.Star,
                onClick = { store.setMinRatingFilter(if (criteria.minRating >= 4) 0 else 4) }
            )
            FluentFilterChip(
                label = "仅离线",
                selected = criteria.onlyPinnedOffline,
                leadingIcon = Icons.Rounded.PushPin,
                onClick = { store.toggleOnlyPinnedOfflineFilter() }
            )
        }

        // Row 2: Aspect Ratios + Semantic Search + Clear
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier
                    .weight(1f)
                    .horizontalScroll(rememberScrollState())
            ) {
                listOf("landscape" to "横图", "portrait" to "竖图", "square" to "方图").forEach { (key, label) ->
                    FluentFilterChip(
                        label = label,
                        selected = criteria.shape == key,
                        onClick = { store.setAspectShapeFilter(if (criteria.shape == key) null else key) }
                    )
                }
            }
            FluentButton(
                onClick = onOpenAdvancedSearch,
                variant = FluentButtonVariant.Subtle,
                size = FluentButtonSize.Xs
            ) {
                Icon(Icons.Rounded.AutoAwesome, contentDescription = null, tint = c.accent, modifier = Modifier.size(14.dp))
                Text("语义与色值", style = MaterialTheme.typography.labelMedium, color = c.accent)
            }
            if (criteria.hasVisualFilters || criteria.searchQuery.isNotBlank()) {
                FluentButton(
                    onClick = { store.clearAllFilters() },
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Xs
                ) {
                    Text("重置", style = MaterialTheme.typography.labelMedium)
                }
            }
        }

        // Row 3: 10 Calibrated Studio Color Swatches (`DESIGN.md §2.4`)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            CharklePaletteTokens.filterSwatches.forEach { hex ->
                val selected = criteria.selectedColorHex.equals(hex, ignoreCase = true)
                val swatchColor = parseHexColor(hex) ?: c.accent
                val shape = RoundedCornerShape(5.dp)
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(26.dp)
                        .clip(shape)
                        .background(swatchColor, shape)
                        .border(
                            width = if (selected) 2.dp else 1.dp,
                            color = if (selected) c.accent else c.strokeCard,
                            shape = shape
                        )
                        .clickable { store.toggleColorFilter(hex) }
                ) {
                    if (selected) {
                        Icon(
                            imageVector = Icons.Rounded.Check,
                            contentDescription = "已选色彩",
                            tint = if (swatchColor.luminance() > 0.55f) Color(0xFF18191C) else Color.White,
                            modifier = Modifier.size(14.dp)
                        )
                    }
                }
            }
        }

        if (criteria.selectedColorHex != null) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Text(
                    text = "容差 ${toleranceSlider.roundToInt()}",
                    style = MaterialTheme.typography.labelMedium,
                    color = c.textSecondary
                )
                Slider(
                    value = toleranceSlider,
                    onValueChange = { toleranceSlider = it },
                    onValueChangeFinished = { store.setColorTolerance(toleranceSlider.toDouble()) },
                    valueRange = 10f..55f,
                    colors = SliderDefaults.colors(
                        thumbColor = c.accent,
                        activeTrackColor = c.accent,
                        inactiveTrackColor = c.subtleSurface
                    ),
                    modifier = Modifier.weight(1f)
                )
            }
        }
    }
}

@Composable
private fun FluentArtworkCard(
    asset: AssetDto,
    store: CharkleAppStore,
    isCheckedInMultiSelect: Boolean,
    isFocusedHighlight: Boolean,
    isMultiSelectMode: Boolean,
    onCardClick: (AssetDto) -> Unit,
    onCardLongClick: (AssetDto) -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val context = LocalContext.current
    val thumbFile = rememberAssetThumbnailFile(
        store = store,
        assetId = asset.id,
        updatedAt = asset.updatedAt,
        previewTier = false
    )
    val placeholderTint = remember(asset.primarySwatchHex) {
        parseHexColor(asset.primarySwatchHex)?.copy(alpha = 0.16f)
    } ?: c.subtleSurface
    val isAlpha = remember(asset.fileName, asset.mimeType, asset.mediaKind) {
        isAlphaCapableAsset(asset)
    }
    val showAccentRing = isCheckedInMultiSelect || isFocusedHighlight
    val imageRequest = remember(thumbFile, asset.id, asset.updatedAt, context) {
        thumbFile?.let { file ->
            ImageRequest.Builder(context)
                .data(file)
                .memoryCacheKey("gallery_thumb:${asset.id}:${asset.updatedAt}")
                .build()
        }
    }

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .aspectRatio(asset.aspectRatio)
            .clip(FluentRadii.CardShape)
            .then(
                if (isAlpha) Modifier.fluentCheckerboardBackground(8.dp)
                else Modifier.background(placeholderTint)
            )
            .then(
                if (showAccentRing) {
                    Modifier.border(2.dp, c.accent, FluentRadii.CardShape)
                } else {
                    Modifier.border(1.dp, c.strokeCard, FluentRadii.CardShape)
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
        val innerModifier = if (isCheckedInMultiSelect) {
            Modifier
                .fillMaxSize()
                .padding(3.dp)
                .clip(RoundedCornerShape(5.dp))
        } else {
            Modifier.fillMaxSize()
        }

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
                "document", "designFile" -> Icons.Rounded.Description
                else -> Icons.Rounded.Image
            }
            Box(innerModifier, contentAlignment = Alignment.Center) {
                Icon(
                    imageVector = fallbackIcon,
                    contentDescription = asset.title,
                    tint = c.textTertiary
                )
            }
        }

        // Crisp 4dp Media Badge (Video / GIF)
        if (asset.mediaKind == "video" || asset.mediaKind == "animatedImage") {
            Surface(
                shape = FluentRadii.ControlShape,
                color = Color(0xB8141517),
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(6.dp)
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 5.dp, vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    if (asset.mediaKind == "video") {
                        Icon(
                            imageVector = Icons.Rounded.PlayArrow,
                            contentDescription = "视频",
                            tint = Color.White,
                            modifier = Modifier.size(12.dp)
                        )
                    } else {
                        Text(
                            text = "GIF",
                            style = MaterialTheme.typography.labelSmall,
                            color = Color.White
                        )
                    }
                }
            }
        }

        // Crisp 4dp Rating Badge
        if (asset.rating > 0 && !isMultiSelectMode) {
            Surface(
                shape = FluentRadii.ControlShape,
                color = Color(0xB3141517),
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(6.dp)
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 5.dp, vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Star,
                        contentDescription = null,
                        tint = Color(0xFFF2B23E),
                        modifier = Modifier.size(11.dp)
                    )
                    Text(
                        text = asset.rating.toString(),
                        style = MaterialTheme.typography.labelSmall,
                        color = Color.White
                    )
                }
            }
        }

        if (isMultiSelectMode) {
            Box(
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .padding(7.dp)
                    .size(20.dp)
                    .clip(FluentRadii.ControlShape)
                    .background(if (isCheckedInMultiSelect) c.accent else Color(0x8A141517))
                    .then(
                        if (!isCheckedInMultiSelect) {
                            Modifier.border(1.5.dp, Color.White.copy(alpha = 0.85f), FluentRadii.ControlShape)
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
                        tint = c.accentText,
                        modifier = Modifier.size(14.dp)
                    )
                }
            }
        }
    }
}

/**
 * Windows `compactList` hairline index row (`DESIGN.md §7.7`).
 */
@Composable
private fun CompactIndexRow(
    asset: AssetDto,
    store: CharkleAppStore,
    isCheckedInMultiSelect: Boolean,
    isFocused: Boolean,
    isMultiSelectMode: Boolean,
    onClick: () -> Unit,
    onLongClick: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val thumbFile = rememberAssetThumbnailFile(
        store = store,
        assetId = asset.id,
        updatedAt = asset.updatedAt,
        previewTier = false
    )
    val isAlpha = remember(asset.fileName, asset.mimeType, asset.mediaKind) {
        isAlphaCapableAsset(asset)
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(FluentRadii.ControlShape)
            .background(
                when {
                    isCheckedInMultiSelect -> c.accentSoft
                    isFocused -> c.navSelected
                    else -> Color.Transparent
                }
            )
            .combinedClickable(
                role = Role.Button,
                onClick = onClick,
                onLongClick = onLongClick
            )
            .padding(horizontal = 8.dp, vertical = 7.dp)
    ) {
        if (isMultiSelectMode) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(18.dp)
                    .clip(FluentRadii.ControlShape)
                    .background(if (isCheckedInMultiSelect) c.accent else Color.Transparent)
                    .border(
                        width = 1.dp,
                        color = if (isCheckedInMultiSelect) c.accent else c.switchBorder,
                        shape = FluentRadii.ControlShape
                    )
            ) {
                if (isCheckedInMultiSelect) {
                    Icon(Icons.Rounded.Check, contentDescription = null, tint = c.accentText, modifier = Modifier.size(13.dp))
                }
            }
        }

        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(44.dp)
                .clip(RoundedCornerShape(6.dp))
                .then(if (isAlpha) Modifier.fluentCheckerboardBackground(6.dp) else Modifier.background(c.subtleSurface))
                .fluentCardBorder(RoundedCornerShape(6.dp))
        ) {
            if (thumbFile != null) {
                AsyncImage(
                    model = thumbFile,
                    contentDescription = asset.title,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize()
                )
            } else {
                Icon(Icons.Rounded.Image, contentDescription = null, tint = c.textTertiary, modifier = Modifier.size(18.dp))
            }
        }

        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = asset.title,
                style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                color = c.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = asset.displayTypeLabel,
                    style = MaterialTheme.typography.labelMedium,
                    color = c.textSecondary
                )
                if (asset.pixelWidth > 0 && asset.pixelHeight > 0) {
                    Text(
                        text = "${asset.pixelWidth} × ${asset.pixelHeight}",
                        style = MaterialTheme.typography.labelMedium,
                        color = c.textTertiary
                    )
                }
                if (asset.tags.isNotEmpty()) {
                    Text(
                        text = "#${asset.tags.first()}",
                        style = MaterialTheme.typography.labelMedium,
                        color = c.accent,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        }

        if (asset.rating > 0) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(2.dp)
            ) {
                Icon(Icons.Rounded.Star, contentDescription = null, tint = Color(0xFFE5A93B), modifier = Modifier.size(13.dp))
                Text(asset.rating.toString(), style = MaterialTheme.typography.labelMedium, color = c.textSecondary)
            }
        }
    }
}
