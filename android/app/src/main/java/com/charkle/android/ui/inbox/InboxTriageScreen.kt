@file:OptIn(ExperimentalMaterial3Api::class)

package com.charkle.android.ui.inbox

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DriveFileMove
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.ColorLens
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.GridView
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.StarBorder
import androidx.compose.material.icons.rounded.Style
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import com.charkle.android.core.AssetDto
import com.charkle.android.core.FolderSuggestionDto
import com.charkle.android.designsystem.AmbientTintVariant
import com.charkle.android.designsystem.CharkleDuotoneIcon
import com.charkle.android.designsystem.EmptyVignetteKind
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentCardDivider
import com.charkle.android.designsystem.FluentIconButton
import com.charkle.android.designsystem.FluentMotion
import com.charkle.android.designsystem.FluentProgressBar
import com.charkle.android.designsystem.FluentRadii
import com.charkle.android.designsystem.FluentSectionCard
import com.charkle.android.designsystem.FluentSegmentOption
import com.charkle.android.designsystem.FluentSegmentedControl
import com.charkle.android.designsystem.FluentSheetDragHandle
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.MiniatureEmptyState
import com.charkle.android.designsystem.fluentCardBorder
import com.charkle.android.designsystem.fluentFlyoutBorder
import com.charkle.android.designsystem.parseHexColor
import com.charkle.android.designsystem.rememberAssetPreviewFile
import com.charkle.android.designsystem.rememberAssetThumbnailFile
import com.charkle.android.designsystem.rememberFluentAmbientTintBrush
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState

/**
 * Windows 11 Fluent 2 Inbox Triage Stage:
 * - High-purity neutral studio ground with subtle optional radial ambient glow (10%/14%, zero saturated wash)
 * - Dual mode: Focus Triage deck (crisp 8dp framed artwork, linear progress, Fluent triage controls)
 *   AND Grid Overview with Windows-style single-row quick-archive folder strip (`InboxTriageBar.tsx`).
 */
@Composable
fun InboxTriageScreen(
    state: CharkleUiState,
    store: CharkleAppStore,
    onOpenAsset: (AssetDto) -> Unit,
    onOpenCapture: () -> Unit,
    isExpandedWidth: Boolean = false,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val reduceMotion = LocalCharkleReduceMotion.current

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

    if (inbox.isEmpty()) {
        Box(
            modifier = modifier
                .fillMaxSize()
                .background(c.canvasSurface),
            contentAlignment = Alignment.Center
        ) {
            MiniatureEmptyState(
                kind = EmptyVignetteKind.InboxZero,
                title = "收件箱已清空",
                subtitle = "新采集或从任意应用系统分享存入的灵感会先出现在这里，等待一键归档。",
                actionLabel = "导入素材",
                onAction = onOpenCapture
            )
        }
        return
    }

    val focused = activeAsset ?: return

    if (isGridMode) {
        val gridCols = state.columnCount.coerceIn(
            if (isExpandedWidth) 2 else 1,
            if (isExpandedWidth) 7 else 5
        )
        Column(
            modifier = modifier
                .fillMaxSize()
                .background(c.canvasSurface)
        ) {
            InboxFluentHeaderRow(
                count = inbox.size,
                isGridMode = true,
                colorProofing = colorProofing,
                onToggleColorProofing = { colorProofing = !colorProofing },
                onSelectMode = { isGridMode = it }
            )

            // Windows `InboxTriageBar.tsx` single-row quick-archive strip
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 12.dp, end = 12.dp, bottom = 8.dp)
                    .clip(FluentRadii.CardShape)
                    .background(c.acrylicBarSurface, FluentRadii.CardShape)
                    .fluentFlyoutBorder(FluentRadii.CardShape)
                    .padding(horizontal = 10.dp, vertical = 6.dp)
            ) {
                if (validSuggestion != null) {
                    FluentButton(
                        onClick = {
                            store.moveAssetsToFolder(
                                listOf(focused.id),
                                validSuggestion.folderId,
                                validSuggestion.folderName
                            )
                        },
                        variant = FluentButtonVariant.Standard,
                        size = FluentButtonSize.Xs,
                        active = true
                    ) {
                        Icon(Icons.Rounded.AutoAwesome, contentDescription = null, modifier = Modifier.size(13.dp))
                        Text(
                            text = "推荐 ${validSuggestion.folderName}",
                            style = MaterialTheme.typography.labelMedium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
                Row(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier
                        .weight(1f)
                        .horizontalScroll(rememberScrollState())
                ) {
                    state.folders.take(8).forEachIndexed { idx, folder ->
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                            modifier = Modifier
                                .clip(FluentRadii.ControlShape)
                                .background(c.subtleHover, FluentRadii.ControlShape)
                                .clickable {
                                    store.moveAssetsToFolder(listOf(focused.id), folder.id, folder.name)
                                }
                                .padding(horizontal = 8.dp, vertical = 5.dp)
                        ) {
                            Text(
                                text = (idx + 1).toString(),
                                style = MaterialTheme.typography.labelSmall,
                                color = c.textTertiary
                            )
                            CharkleDuotoneIcon(
                                name = "folder",
                                contentDescription = null,
                                customHex = folder.colorHex,
                                modifier = Modifier.size(13.dp)
                            )
                            Text(
                                text = folder.name,
                                style = MaterialTheme.typography.labelMedium,
                                color = c.textPrimary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
                FluentButton(
                    onClick = { showFolderPicker = true },
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Xs
                ) {
                    Icon(Icons.Rounded.FolderOpen, contentDescription = null, modifier = Modifier.size(14.dp))
                    Text("目录", style = MaterialTheme.typography.labelMedium)
                }
            }

            LazyVerticalStaggeredGrid(
                columns = StaggeredGridCells.Fixed(gridCols),
                modifier = Modifier.weight(1f),
                contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = 2.dp, bottom = 20.dp),
                verticalItemSpacing = 8.dp,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                items(inbox, key = { it.id }, contentType = { it.mediaKind }) { item ->
                    InboxGridCard(
                        item = item,
                        store = store,
                        onClick = { onOpenAsset(item) }
                    )
                }
            }
        }
    } else {
        // Calm Neutral Focus Triage Deck + Subtle Radial Ambient Glow (10%/14%)
        val ambientBrush = rememberFluentAmbientTintBrush(
            dominantHex = focused.primarySwatchHex,
            isDark = c.isDark,
            variant = AmbientTintVariant.QuickLook,
            colorProofingEnabled = colorProofing
        )
        val queueProgress = (safeIndex + 1f) / inbox.size.coerceAtLeast(1).toFloat()

        Box(
            modifier = modifier
                .fillMaxSize()
                .background(c.canvasSurface)
                .background(ambientBrush)
        ) {
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(bottom = 14.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                InboxFluentHeaderRow(
                    count = inbox.size,
                    isGridMode = false,
                    colorProofing = colorProofing,
                    onToggleColorProofing = { colorProofing = !colorProofing },
                    onSelectMode = { isGridMode = it }
                )

                // Crisp 8dp-radius Framed Hero Artwork Preview
                AnimatedContent(
                    targetState = focused,
                    contentKey = { it.id },
                    transitionSpec = {
                        (fadeIn(FluentMotion.fastSpec(reduceMotion)) +
                            scaleIn(
                                initialScale = 0.985f,
                                animationSpec = FluentMotion.fastSpec(reduceMotion)
                            )) togetherWith fadeOut(FluentMotion.exitSpec(reduceMotion))
                    },
                    label = "fluentInboxHero",
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp)
                ) { heroAsset ->
                    val previewFile = rememberAssetPreviewFile(
                        store = store,
                        assetId = heroAsset.id,
                        updatedAt = heroAsset.updatedAt,
                        upgradeToOriginal = true
                    )
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .clip(FluentRadii.CardShape)
                            .background(c.elevatedSurface)
                            .fluentCardBorder(FluentRadii.CardShape)
                            .clickable { onOpenAsset(heroAsset) }
                    ) {
                        if (previewFile != null) {
                            AsyncImage(
                                model = previewFile,
                                contentDescription = heroAsset.title,
                                contentScale = ContentScale.Crop,
                                modifier = Modifier.fillMaxSize()
                            )
                        }

                        // Quiet top-right queue counter badge (4dp Fluent corner)
                        Surface(
                            shape = FluentRadii.ControlShape,
                            color = c.acrylicDarkSurface,
                            contentColor = Color.White,
                            modifier = Modifier
                                .align(Alignment.TopEnd)
                                .padding(10.dp)
                        ) {
                            Text(
                                text = "${safeIndex + 1} / ${inbox.size}",
                                style = MaterialTheme.typography.labelMedium,
                                modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                            )
                        }

                        Box(
                            modifier = Modifier
                                .align(Alignment.BottomCenter)
                                .fillMaxWidth()
                                .height(92.dp)
                                .background(
                                    Brush.verticalGradient(
                                        colors = listOf(
                                            Color.Transparent,
                                            Color.Black.copy(alpha = 0.28f),
                                            Color.Black.copy(alpha = 0.72f)
                                        )
                                    )
                                )
                        )
                        Column(
                            modifier = Modifier
                                .align(Alignment.BottomStart)
                                .padding(14.dp)
                        ) {
                            Text(
                                text = heroAsset.title,
                                style = MaterialTheme.typography.titleMedium,
                                color = Color.White,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            Text(
                                text = "${heroAsset.displayTypeLabel}  ${heroAsset.pixelWidth} × ${heroAsset.pixelHeight}",
                                style = MaterialTheme.typography.labelMedium,
                                color = Color.White.copy(alpha = 0.84f),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }

                // Crisp 3dp Fluent Linear Queue Progress
                FluentProgressBar(
                    progress = queueProgress,
                    modifier = Modifier.padding(horizontal = 14.dp)
                )

                // Fluent Acrylic Action Deck (Secondary micro-tools + Primary Triage Row)
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp)
                        .clip(FluentRadii.CardShape)
                        .background(c.acrylicBarSurface, FluentRadii.CardShape)
                        .fluentFlyoutBorder(FluentRadii.CardShape)
                        .padding(10.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        FluentButton(
                            onClick = {
                                store.setAssetRating(focused.id, if (focused.rating > 0) 0 else 5)
                            },
                            variant = FluentButtonVariant.Standard,
                            size = FluentButtonSize.Xs,
                            active = focused.rating > 0,
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(
                                imageVector = if (focused.rating > 0) Icons.Rounded.Star else Icons.Rounded.StarBorder,
                                contentDescription = null,
                                modifier = Modifier.size(15.dp)
                            )
                            Text("标星", style = MaterialTheme.typography.labelMedium)
                        }
                        FluentButton(
                            onClick = { store.toggleOfflinePin(focused) },
                            variant = FluentButtonVariant.Standard,
                            size = FluentButtonSize.Xs,
                            active = focused.pinnedOffline,
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(Icons.Rounded.PushPin, contentDescription = null, modifier = Modifier.size(15.dp))
                            Text(if (focused.pinnedOffline) "已置顶" else "离线", style = MaterialTheme.typography.labelMedium)
                        }
                        FluentButton(
                            onClick = { showFolderPicker = true },
                            variant = FluentButtonVariant.Standard,
                            size = FluentButtonSize.Xs,
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(Icons.Rounded.FolderOpen, contentDescription = null, modifier = Modifier.size(15.dp))
                            Text("选目录", style = MaterialTheme.typography.labelMedium)
                        }
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        FluentButton(
                            onClick = { store.trashAssets(listOf(focused.id)) },
                            variant = FluentButtonVariant.Danger,
                            size = FluentButtonSize.Md
                        ) {
                            Icon(Icons.Rounded.DeleteOutline, contentDescription = "移至回收站", modifier = Modifier.size(17.dp))
                        }

                        FluentButton(
                            onClick = {
                                if (validSuggestion != null) {
                                    store.moveAssetsToFolder(
                                        listOf(focused.id),
                                        validSuggestion.folderId,
                                        validSuggestion.folderName
                                    )
                                } else {
                                    showFolderPicker = true
                                }
                            },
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
                                modifier = Modifier.size(16.dp)
                            )
                            Text(
                                text = if (validSuggestion != null) {
                                    "归入「${validSuggestion.folderName}」"
                                } else {
                                    "归入文件夹"
                                },
                                style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }

                        FluentButton(
                            onClick = {
                                if (inbox.size > 1) {
                                    val nextIdx = (safeIndex + 1) % inbox.size
                                    lastValidIndex = nextIdx
                                    focusedAssetId = inbox[nextIdx].id
                                }
                            },
                            enabled = inbox.size > 1,
                            variant = FluentButtonVariant.Standard,
                            size = FluentButtonSize.Md
                        ) {
                            Icon(Icons.Rounded.SkipNext, contentDescription = "下一张", modifier = Modifier.size(18.dp))
                        }
                    }
                }
            }
        }
    }

    if (showFolderPicker) {
        ModalBottomSheet(
            onDismissRequest = { showFolderPicker = false },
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
                Text("选择目标文件夹", style = MaterialTheme.typography.titleMedium, color = c.textPrimary)
                if (state.folders.isEmpty()) {
                    Text(
                        text = "还没有文件夹，请先在左侧目录中新建。",
                        style = MaterialTheme.typography.bodyMedium,
                        color = c.textSecondary
                    )
                } else {
                    FluentSectionCard {
                        state.folders.forEachIndexed { idx, folder ->
                            if (idx > 0) FluentCardDivider()
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clickable {
                                        store.moveAssetsToFolder(listOf(focused.id), folder.id, folder.name)
                                        showFolderPicker = false
                                    }
                                    .padding(horizontal = 14.dp, vertical = 12.dp)
                            ) {
                                CharkleDuotoneIcon(
                                    name = "folder",
                                    contentDescription = null,
                                    customHex = folder.colorHex,
                                    modifier = Modifier.size(18.dp)
                                )
                                Text(
                                    text = folder.name,
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = c.textPrimary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f)
                                )
                                Text(
                                    text = "${folder.assetCount} 项",
                                    style = MaterialTheme.typography.labelMedium,
                                    color = c.textTertiary
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun InboxGridCard(
    item: AssetDto,
    store: CharkleAppStore,
    onClick: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val file = rememberAssetThumbnailFile(
        store = store,
        assetId = item.id,
        updatedAt = item.updatedAt,
        previewTier = false
    )
    val placeholderTint = remember(item.primarySwatchHex) {
        parseHexColor(item.primarySwatchHex)?.copy(alpha = 0.16f)
    } ?: c.subtleSurface

    Box(
        modifier = Modifier
            .fillMaxWidth()
            .aspectRatio(item.aspectRatio)
            .clip(FluentRadii.CardShape)
            .background(placeholderTint)
            .border(1.dp, c.strokeCard, FluentRadii.CardShape)
            .clickable(onClick = onClick)
    ) {
        if (file != null) {
            AsyncImage(
                model = file,
                contentDescription = item.title,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize()
            )
        }
    }
}

@Composable
private fun InboxFluentHeaderRow(
    count: Int,
    isGridMode: Boolean,
    colorProofing: Boolean,
    onToggleColorProofing: () -> Unit,
    onSelectMode: (Boolean) -> Unit
) {
    val c = LocalCharkleFluentColors.current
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
                text = "收件箱",
                style = MaterialTheme.typography.headlineSmall,
                color = c.textPrimary,
                maxLines = 1
            )
            Text(
                text = "待整理 $count 项",
                style = MaterialTheme.typography.labelMedium,
                color = c.textTertiary,
                maxLines = 1
            )
        }

        if (!isGridMode) {
            FluentIconButton(
                icon = Icons.Rounded.ColorLens,
                contentDescription = if (colorProofing) "开启微弱环境光" else "原色校对",
                active = colorProofing,
                variant = FluentButtonVariant.Standard,
                onClick = onToggleColorProofing,
                buttonSize = 32.dp,
                iconSize = 16.dp
            )
        }

        FluentSegmentedControl(
            options = listOf(
                FluentSegmentOption("逐张", Icons.Rounded.Style),
                FluentSegmentOption("总览", Icons.Rounded.GridView)
            ),
            selectedIndex = if (isGridMode) 1 else 0,
            onSelect = { onSelectMode(it == 1) },
            height = 32.dp,
            modifier = Modifier.width(136.dp)
        )
    }
}
