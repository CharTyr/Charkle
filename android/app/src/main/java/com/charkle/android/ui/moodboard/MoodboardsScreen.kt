package com.charkle.android.ui.moodboard

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.AutoAwesomeMosaic
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.DriveFileRenameOutline
import androidx.compose.material.icons.rounded.Explore
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import com.charkle.android.core.MoodboardSummaryDto
import com.charkle.android.designsystem.EmptyVignetteKind
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentDialogShell
import com.charkle.android.designsystem.FluentFilterChip
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentIconButton
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.MiniatureEmptyState
import com.charkle.android.designsystem.parseHexColor
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Native Android Material 3 Moodboards Gallery:
 * - Pure neutral studio backdrop with `20dp` Expressive Collage Cards & circular palette strips
 * - Quick Pinterest Spatial Explore chip + thumb-zone Extended FAB (`+ 新建情绪板`)
 */
@Composable
fun MoodboardsScreen(
    state: CharkleUiState,
    store: CharkleAppStore,
    onOpenBoard: (String) -> Unit,
    isExpandedWidth: Boolean = false,
    modifier: Modifier = Modifier
) {
    val scheme = MaterialTheme.colorScheme
    var showCreateDialog by remember { mutableStateOf(false) }
    var newBoardTitle by remember { mutableStateOf("") }
    var renamingBoard by remember { mutableStateOf<MoodboardSummaryDto?>(null) }
    var renameDraft by remember { mutableStateOf("") }
    var deletingBoard by remember { mutableStateOf<MoodboardSummaryDto?>(null) }
    val thumbFileCache = remember { mutableStateMapOf<String, File>() }

    fun submitCreateBoard() {
        val clean = newBoardTitle.trim().ifEmpty { "未命名情绪板" }
        store.createMoodboard(clean, openImmediately = true)
        showCreateDialog = false
    }

    fun submitRenameBoard(target: MoodboardSummaryDto) {
        val clean = renameDraft.trim()
        if (clean.isEmpty()) return
        store.renameMoodboard(target.id, clean)
        renamingBoard = null
    }

    val bottomClearance = if (isExpandedWidth) 88.dp else 156.dp

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(scheme.background)
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
            // Subtle Contextual Subtitle & Pinterest Shortcut Strip
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = "自由拼贴、自动杂志排版与 Figma 桥接导出",
                    style = MaterialTheme.typography.bodySmall,
                    color = scheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                Spacer(Modifier.width(8.dp))
                FluentFilterChip(
                    label = "Pinterest 空间",
                    selected = false,
                    leadingIcon = Icons.Rounded.Explore,
                    onClick = { store.openPinterestExplore() }
                )
            }

            if (state.boards.isEmpty()) {
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .padding(bottom = if (isExpandedWidth) 0.dp else 56.dp),
                    contentAlignment = Alignment.Center
                ) {
                    MiniatureEmptyState(
                        kind = EmptyVignetteKind.EmptyMoodboard,
                        title = "还没有情绪板",
                        subtitle = "创建一个情绪板，自由拼贴灵感素材、色卡带、便签与手写墨水，并与桌面端双向无损同步。",
                        actionLabel = "创建第一个情绪板",
                        onAction = {
                            newBoardTitle = ""
                            showCreateDialog = true
                        }
                    )
                }
            } else {
                LazyVerticalGrid(
                    columns = GridCells.Adaptive(minSize = if (isExpandedWidth) 232.dp else 168.dp),
                    contentPadding = PaddingValues(
                        start = 14.dp,
                        end = 14.dp,
                        top = 8.dp,
                        bottom = bottomClearance
                    ),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    modifier = Modifier.weight(1f)
                ) {
                    items(state.boards, key = { it.id }) { board ->
                        M3MoodboardCard(
                            board = board,
                            thumbFileCache = thumbFileCache,
                            store = store,
                            onOpen = { onOpenBoard(board.id) },
                            onRename = {
                                renamingBoard = board
                                renameDraft = board.title
                            },
                            onTogglePin = { store.toggleMoodboardPinnedOffline(board.id, !board.pinnedOffline) },
                            onDelete = { deletingBoard = board }
                        )
                    }
                }
            }
        }

        // Thumb-Zone Extended FAB for Board Creation
        if (state.boards.isNotEmpty()) {
            ExtendedFloatingActionButton(
                onClick = {
                    newBoardTitle = ""
                    showCreateDialog = true
                },
                icon = { Icon(Icons.Rounded.Add, contentDescription = null) },
                text = { Text("新建情绪板", style = MaterialTheme.typography.labelLarge) },
                containerColor = scheme.secondaryContainer,
                contentColor = scheme.onSecondaryContainer,
                shape = CircleShape,
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(
                        end = 18.dp,
                        bottom = if (isExpandedWidth) 20.dp else 90.dp
                    )
            )
        }
    }

    if (showCreateDialog) {
        FluentDialogShell(
            title = "新建情绪板",
            subtitle = "创建后将立即进入自由画布工作台",
            onDismissRequest = { showCreateDialog = false },
            dismissButton = {
                FluentButton(
                    onClick = { showCreateDialog = false },
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Sm
                ) {
                    Text("取消", style = MaterialTheme.typography.labelLarge)
                }
            },
            confirmButton = {
                FluentButton(
                    onClick = { submitCreateBoard() },
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Sm
                ) {
                    Text("创建并进入", style = MaterialTheme.typography.labelLarge)
                }
            }
        ) {
            FluentTextField(
                value = newBoardTitle,
                onValueChange = { newBoardTitle = it },
                placeholder = "例如：陶土器物光影 / 杂志版式",
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { submitCreateBoard() }),
                modifier = Modifier.fillMaxWidth()
            )
        }
    }

    renamingBoard?.let { target ->
        FluentDialogShell(
            title = "重命名情绪板",
            onDismissRequest = { renamingBoard = null },
            dismissButton = {
                FluentButton(
                    onClick = { renamingBoard = null },
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Sm
                ) {
                    Text("取消", style = MaterialTheme.typography.labelLarge)
                }
            },
            confirmButton = {
                FluentButton(
                    onClick = { submitRenameBoard(target) },
                    enabled = renameDraft.isNotBlank(),
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Sm
                ) {
                    Text("保存", style = MaterialTheme.typography.labelLarge)
                }
            }
        ) {
            FluentTextField(
                value = renameDraft,
                onValueChange = { renameDraft = it },
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { submitRenameBoard(target) }),
                modifier = Modifier.fillMaxWidth()
            )
        }
    }

    deletingBoard?.let { target ->
        FluentDialogShell(
            title = "删除情绪板",
            onDismissRequest = { deletingBoard = null },
            dismissButton = {
                FluentButton(
                    onClick = { deletingBoard = null },
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Sm
                ) {
                    Text("取消", style = MaterialTheme.typography.labelLarge)
                }
            },
            confirmButton = {
                FluentButton(
                    onClick = {
                        store.deleteMoodboard(target.id)
                        deletingBoard = null
                    },
                    variant = FluentButtonVariant.Danger,
                    size = FluentButtonSize.Sm
                ) {
                    Text("删除情绪板", style = MaterialTheme.typography.labelLarge)
                }
            }
        ) {
            Text(
                text = "确认删除「${target.title}」吗？原素材库中的图片文件不会被删除。",
                style = MaterialTheme.typography.bodyMedium,
                color = scheme.onSurfaceVariant
            )
        }
    }
}

@Composable
private fun M3MoodboardCard(
    board: MoodboardSummaryDto,
    thumbFileCache: MutableMap<String, File>,
    store: CharkleAppStore,
    onOpen: () -> Unit,
    onRename: () -> Unit,
    onTogglePin: () -> Unit,
    onDelete: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val previewIds = remember(board.previewAssetIDs) { board.previewAssetIDs.take(3) }
    var previewFiles by remember(previewIds) {
        mutableStateOf(previewIds.mapNotNull { thumbFileCache[it.uppercase()] })
    }

    LaunchedEffect(previewIds) {
        if (previewIds.isEmpty()) {
            previewFiles = emptyList()
            return@LaunchedEffect
        }
        val missing = previewIds.filter { thumbFileCache[it.uppercase()] == null }
        if (missing.isNotEmpty()) {
            val resolved = withContext(Dispatchers.IO) {
                missing.mapNotNull { id ->
                    store.thumbnailFile(id)?.let { id.uppercase() to it }
                }
            }
            resolved.forEach { (k, f) -> thumbFileCache[k] = f }
        }
        previewFiles = previewIds.mapNotNull { thumbFileCache[it.uppercase()] }
    }

    val tintAccent = remember(board.paletteHexes) {
        board.paletteHexes.firstOrNull()?.let { parseHexColor(it) }
    }
    var menuExpanded by remember { mutableStateOf(false) }
    val cardBg = if (c.isDark) scheme.surfaceContainer else scheme.surfaceContainerLowest

    Surface(
        onClick = onOpen,
        shape = M3Radii.LargeShape,
        color = cardBg,
        modifier = Modifier
            .fillMaxWidth()
            .border(0.75.dp, scheme.outlineVariant, M3Radii.LargeShape)
    ) {
        Column {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .aspectRatio(1.25f)
                    .background(
                        tintAccent?.copy(alpha = if (c.isDark) 0.14f else 0.08f)
                            ?: scheme.surfaceContainerHigh
                    )
            ) {
                when {
                    previewFiles.size >= 3 -> {
                        Row(
                            modifier = Modifier.fillMaxSize(),
                            horizontalArrangement = Arrangement.spacedBy(2.dp)
                        ) {
                            AsyncImage(
                                model = previewFiles[0],
                                contentDescription = board.title,
                                contentScale = ContentScale.Crop,
                                modifier = Modifier
                                    .weight(1.2f)
                                    .fillMaxHeight()
                            )
                            Column(
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxHeight(),
                                verticalArrangement = Arrangement.spacedBy(2.dp)
                            ) {
                                AsyncImage(
                                    model = previewFiles[1],
                                    contentDescription = null,
                                    contentScale = ContentScale.Crop,
                                    modifier = Modifier
                                        .weight(1f)
                                        .fillMaxWidth()
                                )
                                AsyncImage(
                                    model = previewFiles[2],
                                    contentDescription = null,
                                    contentScale = ContentScale.Crop,
                                    modifier = Modifier
                                        .weight(1f)
                                        .fillMaxWidth()
                                )
                            }
                        }
                    }

                    previewFiles.size == 2 -> {
                        Row(
                            modifier = Modifier.fillMaxSize(),
                            horizontalArrangement = Arrangement.spacedBy(2.dp)
                        ) {
                            previewFiles.forEach { file ->
                                AsyncImage(
                                    model = file,
                                    contentDescription = board.title,
                                    contentScale = ContentScale.Crop,
                                    modifier = Modifier
                                        .weight(1f)
                                        .fillMaxHeight()
                                )
                            }
                        }
                    }

                    previewFiles.size == 1 -> {
                        AsyncImage(
                            model = previewFiles[0],
                            contentDescription = board.title,
                            contentScale = ContentScale.Crop,
                            modifier = Modifier.fillMaxSize()
                        )
                    }

                    else -> {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            Icon(
                                imageVector = Icons.Rounded.AutoAwesomeMosaic,
                                contentDescription = null,
                                tint = scheme.onSurfaceVariant.copy(alpha = 0.4f),
                                modifier = Modifier.size(32.dp)
                            )
                        }
                    }
                }

                if (board.pinnedOffline) {
                    Surface(
                        shape = CircleShape,
                        color = scheme.surfaceContainerHigh.copy(alpha = 0.9f),
                        modifier = Modifier
                            .align(Alignment.TopStart)
                            .padding(10.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.PushPin,
                            contentDescription = "已离线置顶",
                            tint = scheme.primary,
                            modifier = Modifier
                                .padding(6.dp)
                                .size(14.dp)
                        )
                    }
                }

                Box(
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .padding(8.dp)
                ) {
                    FluentIconButton(
                        icon = Icons.Rounded.MoreHoriz,
                        contentDescription = "更多操作",
                        onClick = { menuExpanded = true },
                        variant = FluentButtonVariant.Acrylic,
                        iconSize = 18.dp,
                        buttonSize = 32.dp
                    )
                    DropdownMenu(
                        expanded = menuExpanded,
                        onDismissRequest = { menuExpanded = false },
                        containerColor = scheme.surfaceContainerHigh
                    ) {
                        DropdownMenuItem(
                            text = { Text("重命名", color = scheme.onSurface) },
                            leadingIcon = { Icon(Icons.Rounded.DriveFileRenameOutline, null, tint = scheme.onSurfaceVariant) },
                            onClick = { menuExpanded = false; onRename() }
                        )
                        DropdownMenuItem(
                            text = { Text(if (board.pinnedOffline) "取消离线置顶" else "离线置顶", color = scheme.onSurface) },
                            leadingIcon = { Icon(Icons.Rounded.PushPin, null, tint = scheme.onSurfaceVariant) },
                            onClick = { menuExpanded = false; onTogglePin() }
                        )
                        DropdownMenuItem(
                            text = { Text("删除情绪板", color = scheme.error) },
                            leadingIcon = { Icon(Icons.Rounded.DeleteOutline, null, tint = scheme.error) },
                            onClick = { menuExpanded = false; onDelete() }
                        )
                    }
                }
            }

            FluentHairlineDivider()

            Column(
                modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Text(
                    text = board.title,
                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                    color = scheme.onSurface,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        text = "${board.itemCount} 个元素",
                        style = MaterialTheme.typography.labelMedium,
                        color = scheme.onSurfaceVariant
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        board.paletteHexes.take(4).forEach { hex ->
                            parseHexColor(hex)?.let { swatch ->
                                Box(
                                    modifier = Modifier
                                        .size(13.dp)
                                        .clip(CircleShape)
                                        .background(swatch)
                                        .border(0.5.dp, scheme.outlineVariant, CircleShape)
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}
