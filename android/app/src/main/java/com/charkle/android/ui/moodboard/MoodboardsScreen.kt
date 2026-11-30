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
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.AutoAwesomeMosaic
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.DriveFileRenameOutline
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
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
import androidx.compose.ui.semantics.Role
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
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentIconButton
import com.charkle.android.designsystem.FluentRadii
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.MiniatureEmptyState
import com.charkle.android.designsystem.fluentCardBorder
import com.charkle.android.designsystem.fluentFlyoutBorder
import com.charkle.android.designsystem.parseHexColor
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

@Composable
fun MoodboardsScreen(
    state: CharkleUiState,
    store: CharkleAppStore,
    onOpenBoard: (String) -> Unit,
    isExpandedWidth: Boolean = false,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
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

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(c.canvasSurface)
    ) {
        // Fluent 2 sticky section header
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(2.dp)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        text = "情绪板",
                        style = MaterialTheme.typography.titleMedium,
                        color = c.textPrimary
                    )
                    if (state.boards.isNotEmpty()) {
                        Text(
                            text = "${state.boards.size} 个",
                            style = MaterialTheme.typography.labelMedium,
                            color = c.textTertiary
                        )
                    }
                }
                Text(
                    text = "支持自由画布、自动杂志排版与 Figma (.charkleboard) 导出",
                    style = MaterialTheme.typography.bodySmall,
                    color = c.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
            Spacer(Modifier.width(10.dp))
            FluentButton(
                onClick = {
                    newBoardTitle = ""
                    showCreateDialog = true
                },
                variant = FluentButtonVariant.Accent,
                size = FluentButtonSize.Sm
            ) {
                Icon(Icons.Rounded.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                Text("新建", style = MaterialTheme.typography.labelLarge)
            }
        }
        FluentHairlineDivider()

        if (state.boards.isEmpty()) {
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth(),
                contentAlignment = Alignment.Center
            ) {
                MiniatureEmptyState(
                    kind = EmptyVignetteKind.EmptyMoodboard,
                    title = "还没有情绪板",
                    subtitle = "创建一个情绪板，自由拼贴灵感素材、色板、便签与手写批注，并与 Mac / Windows 双向无损同步。",
                    actionLabel = "创建第一个情绪板",
                    onAction = {
                        newBoardTitle = ""
                        showCreateDialog = true
                    }
                )
            }
        } else {
            LazyVerticalGrid(
                columns = GridCells.Adaptive(minSize = if (isExpandedWidth) 220.dp else 172.dp),
                contentPadding = PaddingValues(start = 14.dp, end = 14.dp, top = 14.dp, bottom = 28.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier.weight(1f)
            ) {
                items(state.boards, key = { it.id }) { board ->
                    MoodboardCard(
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

    if (showCreateDialog) {
        FluentDialogShell(
            title = "新建情绪板",
            subtitle = "创建后将立即进入自由画布工作台",
            onDismissRequest = { showCreateDialog = false },
            dismissButton = {
                FluentButton(
                    onClick = { showCreateDialog = false },
                    variant = FluentButtonVariant.Standard,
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
                placeholder = "例如：陶土陶瓷光影 / 杂志排版",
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
                    variant = FluentButtonVariant.Standard,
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
                    variant = FluentButtonVariant.Standard,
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
                text = "确认删除「${target.title}」？原素材库中的图片文件不会被删除。",
                style = MaterialTheme.typography.bodyMedium,
                color = c.textSecondary
            )
        }
    }
}

@Composable
private fun MoodboardCard(
    board: MoodboardSummaryDto,
    thumbFileCache: MutableMap<String, File>,
    store: CharkleAppStore,
    onOpen: () -> Unit,
    onRename: () -> Unit,
    onTogglePin: () -> Unit,
    onDelete: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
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

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(FluentRadii.CardShape)
            .background(c.cardSolidSurface, FluentRadii.CardShape)
            .fluentCardBorder(FluentRadii.CardShape)
            .clickable(role = Role.Button, onClick = onOpen)
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .aspectRatio(1.25f)
                .background(
                    tintAccent?.copy(alpha = if (c.isDark) 0.14f else 0.08f) ?: c.subtleSurface
                )
        ) {
            when {
                previewFiles.size >= 3 -> {
                    Row(
                        modifier = Modifier.fillMaxSize(),
                        horizontalArrangement = Arrangement.spacedBy(1.5.dp)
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
                            verticalArrangement = Arrangement.spacedBy(1.5.dp)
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
                        horizontalArrangement = Arrangement.spacedBy(1.5.dp)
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
                            tint = c.textTertiary.copy(alpha = 0.45f),
                            modifier = Modifier.size(30.dp)
                        )
                    }
                }
            }

            if (board.pinnedOffline) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .align(Alignment.TopStart)
                        .padding(8.dp)
                        .clip(FluentRadii.ControlShape)
                        .background(c.acrylicSurface, FluentRadii.ControlShape)
                        .fluentFlyoutBorder(FluentRadii.ControlShape)
                        .padding(5.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.PushPin,
                        contentDescription = "已离线置顶",
                        tint = c.accent,
                        modifier = Modifier.size(13.dp)
                    )
                }
            }

            Box(
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(6.dp)
            ) {
                FluentIconButton(
                    icon = Icons.Rounded.MoreHoriz,
                    contentDescription = "更多操作",
                    onClick = { menuExpanded = true },
                    variant = FluentButtonVariant.Acrylic,
                    iconSize = 16.dp,
                    buttonSize = 28.dp
                )
                DropdownMenu(
                    expanded = menuExpanded,
                    onDismissRequest = { menuExpanded = false },
                    containerColor = c.elevatedSurface
                ) {
                    DropdownMenuItem(
                        text = { Text("重命名", color = c.textPrimary) },
                        leadingIcon = { Icon(Icons.Rounded.DriveFileRenameOutline, null, tint = c.textSecondary) },
                        onClick = { menuExpanded = false; onRename() }
                    )
                    DropdownMenuItem(
                        text = { Text(if (board.pinnedOffline) "取消离线置顶" else "离线置顶", color = c.textPrimary) },
                        leadingIcon = { Icon(Icons.Rounded.PushPin, null, tint = c.textSecondary) },
                        onClick = { menuExpanded = false; onTogglePin() }
                    )
                    DropdownMenuItem(
                        text = { Text("删除情绪板", color = c.danger) },
                        leadingIcon = { Icon(Icons.Rounded.DeleteOutline, null, tint = c.danger) },
                        onClick = { menuExpanded = false; onDelete() }
                    )
                }
            }
        }

        FluentHairlineDivider()

        Column(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Text(
                text = board.title,
                style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.Medium),
                color = c.textPrimary,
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
                    color = c.textTertiary
                )
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    board.paletteHexes.take(4).forEach { hex ->
                        parseHexColor(hex)?.let { swatch ->
                            Box(
                                modifier = Modifier
                                    .size(12.dp)
                                    .clip(FluentRadii.ControlShape)
                                    .background(swatch)
                                    .border(0.5.dp, c.strokeCard, FluentRadii.ControlShape)
                            )
                        }
                    }
                }
            }
        }
    }
}
