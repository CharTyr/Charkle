package com.charkle.android.ui.sidebar

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.rounded.MenuOpen
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.CreateNewFolder
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Explore
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.Menu
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.charkle.android.core.FolderDto
import com.charkle.android.core.SmartFolderDto
import com.charkle.android.core.SmartFolderRuleDto
import com.charkle.android.designsystem.CharkleDuotoneIcon
import com.charkle.android.designsystem.CharklePaletteTokens
import com.charkle.android.designsystem.FluentBrandMark
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentDialogShell
import com.charkle.android.designsystem.FluentDisclosureHeader
import com.charkle.android.designsystem.FluentFilterChip
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentIconButton
import com.charkle.android.designsystem.FluentNavItemRow
import com.charkle.android.designsystem.FluentRadii
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.parseHexColor
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import com.charkle.android.store.LibraryScope
import com.charkle.android.store.PrimaryTab

private data class FolderTreeNode(
    val folder: FolderDto,
    val depth: Int,
    val children: List<FolderTreeNode>
)

private fun buildFolderForest(folders: List<FolderDto>): List<FolderTreeNode> {
    val byParent = folders.groupBy { it.parentId?.uppercase() }
    val knownIds = folders.map { it.id.uppercase() }.toSet()
    val visited = mutableSetOf<String>()

    fun build(list: List<FolderDto>, depth: Int): List<FolderTreeNode> {
        return list.sortedWith(compareBy<FolderDto> { it.sortOrder }.thenBy { it.name.lowercase() })
            .mapNotNull { folder ->
                val normId = folder.id.uppercase()
                if (!visited.add(normId)) return@mapNotNull null
                FolderTreeNode(
                    folder = folder,
                    depth = depth,
                    children = build(byParent[normId].orEmpty(), depth + 1)
                )
            }
    }

    val roots = folders.filter { f ->
        val p = f.parentId?.uppercase()
        p == null || p !in knownIds
    }
    val primaryTree = build(roots, 0)
    val remaining = folders.filter { it.id.uppercase() !in visited }
    return if (remaining.isEmpty()) primaryTree else primaryTree + build(remaining, 0)
}

private fun findAncestorIds(folders: List<FolderDto>, targetId: String): Set<String> {
    val byId = folders.associateBy { it.id.uppercase() }
    val ancestors = mutableSetOf<String>()
    var current = byId[targetId.uppercase()]?.parentId?.uppercase()
    var guard = 0
    while (current != null && guard < 64) {
        val parent = byId[current] ?: break
        if (!ancestors.add(parent.id)) break
        current = parent.parentId?.uppercase()
        guard++
    }
    return ancestors
}

private fun countDescendants(node: FolderTreeNode): Int {
    var total = node.children.size
    for (child in node.children) {
        total += countDescendants(child)
    }
    return total
}

private fun containsQuery(nodes: List<FolderTreeNode>, query: String): Boolean {
    for (n in nodes) {
        if (n.folder.name.contains(query, ignoreCase = true)) return true
        if (containsQuery(n.children, query)) return true
    }
    return false
}

/**
 * Windows 11 Fluent 2 NavigationView Sidebar (`SidebarView.tsx` 1:1 Android Port):
 * - Top 48dp brand header with Charkle mark, collapse toggle, and quick capture
 * - Primary scopes with 3dp x 16dp accent selection indicator and calm tabular Inbox counts
 * - Moodboards section, collapsible Smart Folders, collapsible hierarchical Folder Tree, Tags & Pinterest
 * - Supports collapsed 72dp icon rail mode on tablets/foldables
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun DirectoryDrawerContent(
    state: CharkleUiState,
    store: CharkleAppStore,
    onSelectScope: (LibraryScope) -> Unit,
    onSelectTab: (PrimaryTab) -> Unit,
    onOpenBoard: (String) -> Unit,
    onOpenPinterest: () -> Unit,
    onOpenCapture: () -> Unit,
    onOpenSettings: () -> Unit,
    modifier: Modifier = Modifier,
    isCollapsed: Boolean = false,
    onToggleCollapse: (() -> Unit)? = null,
    showCloseButton: Boolean = false,
    onCloseDrawer: (() -> Unit)? = null
) {
    val c = LocalCharkleFluentColors.current

    if (isCollapsed) {
        CollapsedFluentRail(
            state = state,
            onSelectScope = onSelectScope,
            onSelectTab = onSelectTab,
            onOpenPinterest = onOpenPinterest,
            onOpenCapture = onOpenCapture,
            onExpand = { onToggleCollapse?.invoke() },
            modifier = modifier
        )
        return
    }

    var quickFilter by remember { mutableStateOf("") }
    var expandedIds by remember { mutableStateOf<Set<String>>(emptySet()) }
    var moodboardsExpanded by remember { mutableStateOf(true) }
    var smartFoldersExpanded by remember { mutableStateOf(true) }
    var foldersExpanded by remember { mutableStateOf(true) }
    var tagsExpanded by remember { mutableStateOf(true) }

    var createParentId by remember { mutableStateOf<String?>(null) }
    var showCreateFolder by remember { mutableStateOf(false) }
    var newFolderName by remember { mutableStateOf("") }
    var editingFolder by remember { mutableStateOf<FolderDto?>(null) }
    var deletingFolder by remember { mutableStateOf<FolderDto?>(null) }

    val forest = remember(state.folders) { buildFolderForest(state.folders) }
    val nodeById = remember(forest) {
        val map = mutableMapOf<String, FolderTreeNode>()
        fun index(nodes: List<FolderTreeNode>) {
            for (n in nodes) {
                map[n.folder.id.uppercase()] = n
                index(n.children)
            }
        }
        index(forest)
        map
    }
    val query = quickFilter.trim()

    LaunchedEffect(state.scope, state.folders) {
        val activeFolderId = (state.scope as? LibraryScope.Folder)?.folderId ?: return@LaunchedEffect
        val ancestors = findAncestorIds(state.folders, activeFolderId)
        if (ancestors.isNotEmpty()) {
            expandedIds = expandedIds + ancestors
        }
    }

    val visibleFolderRows = remember(forest, expandedIds, query) {
        val out = mutableListOf<FolderTreeNode>()
        fun walk(nodes: List<FolderTreeNode>) {
            for (n in nodes) {
                val matchesSelf = query.isEmpty() || n.folder.name.contains(query, ignoreCase = true)
                val hasMatchingDesc = query.isNotEmpty() && containsQuery(n.children, query)
                if (matchesSelf || hasMatchingDesc) {
                    out.add(n)
                    if (n.children.isNotEmpty() && (query.isNotEmpty() || n.folder.id in expandedIds)) {
                        walk(n.children)
                    }
                }
            }
        }
        walk(forest)
        out
    }

    val filteredSmartFolders = remember(state.smartFolders, query) {
        val sorted = state.smartFolders.sortedWith(
            compareBy<SmartFolderDto> { it.sortOrder }.thenBy { it.name.lowercase() }
        )
        if (query.isEmpty()) sorted
        else sorted.filter { it.name.contains(query, ignoreCase = true) }
    }

    val filteredTags = remember(state.tagCounts, query) {
        if (query.isEmpty()) state.tagCounts.take(18)
        else state.tagCounts.filter { it.tag.contains(query, ignoreCase = true) }.take(18)
    }

    val hasAnyParentFolder = remember(forest) { forest.any { it.children.isNotEmpty() } }

    Column(
        modifier = modifier
            .fillMaxHeight()
            .background(c.railSurface)
    ) {
        // Windows 11 Brand Header (48dp)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(48.dp)
                .padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            FluentBrandMark(size = 22.dp)
            Text(
                text = "Charkle",
                style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                color = c.textPrimary,
                maxLines = 1,
                modifier = Modifier.weight(1f)
            )
            if (onToggleCollapse != null) {
                FluentIconButton(
                    icon = Icons.AutoMirrored.Rounded.MenuOpen,
                    contentDescription = "折叠侧边栏",
                    onClick = onToggleCollapse,
                    iconSize = 18.dp,
                    buttonSize = 30.dp
                )
            }
            FluentIconButton(
                icon = Icons.Rounded.Add,
                contentDescription = "快速采集",
                onClick = onOpenCapture,
                iconSize = 18.dp,
                buttonSize = 30.dp
            )
            if (showCloseButton && onCloseDrawer != null) {
                FluentIconButton(
                    icon = Icons.Rounded.Close,
                    contentDescription = "关闭目录",
                    onClick = onCloseDrawer,
                    iconSize = 18.dp,
                    buttonSize = 30.dp
                )
            }
        }

        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 8.dp, vertical = 4.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            // Optional inline folder quick-filter when folders or tags grow
            if (state.folders.size >= 6 || state.tagCounts.size >= 10) {
                FluentTextField(
                    value = quickFilter,
                    onValueChange = { quickFilter = it },
                    placeholder = "筛选目录或标签…",
                    trailingContent = if (quickFilter.isNotEmpty()) {
                        {
                            FluentIconButton(
                                icon = Icons.Rounded.Close,
                                contentDescription = "清空筛选",
                                onClick = { quickFilter = "" },
                                iconSize = 14.dp,
                                buttonSize = 22.dp
                            )
                        }
                    } else {
                        null
                    },
                    modifier = Modifier.padding(horizontal = 2.dp, vertical = 4.dp)
                )
            }

            // Primary Navigation Scopes (Calm neutral counts, zero loud accent pills on Inbox)
            val inLibrary = state.activeTab == PrimaryTab.Library
            FluentNavItemRow(
                label = "全部素材",
                active = inLibrary && state.scope == LibraryScope.AllItems,
                duotoneIconName = "library",
                onClick = { onSelectScope(LibraryScope.AllItems) }
            )
            FluentNavItemRow(
                label = "收件箱",
                active = state.activeTab == PrimaryTab.Inbox || (inLibrary && state.scope == LibraryScope.Inbox),
                duotoneIconName = "inbox",
                badgeText = if (state.inboxCount > 0) state.inboxCount.toString() else null,
                onClick = { onSelectTab(PrimaryTab.Inbox) }
            )
            FluentNavItemRow(
                label = "未打标签",
                active = inLibrary && state.scope == LibraryScope.Untagged,
                duotoneIconName = "untagged",
                onClick = { onSelectScope(LibraryScope.Untagged) }
            )
            FluentNavItemRow(
                label = "最近浏览",
                active = inLibrary && state.scope == LibraryScope.Recent,
                duotoneIconName = "recent",
                onClick = { onSelectScope(LibraryScope.Recent) }
            )
            FluentNavItemRow(
                label = "回收站",
                active = inLibrary && state.scope == LibraryScope.Trash,
                duotoneIconName = "trash",
                onClick = { onSelectScope(LibraryScope.Trash) }
            )
            FluentNavItemRow(
                label = "Pinterest 空间",
                active = state.showPinterestExplore,
                vectorIcon = Icons.Rounded.Explore,
                onClick = onOpenPinterest
            )

            Spacer(Modifier.height(6.dp))
            FluentHairlineDivider(modifier = Modifier.padding(horizontal = 4.dp))
            Spacer(Modifier.height(4.dp))

            // Moodboards Section
            FluentDisclosureHeader(
                title = "情绪板",
                expanded = moodboardsExpanded,
                onToggle = { moodboardsExpanded = !moodboardsExpanded },
                countText = if (state.boards.isNotEmpty()) state.boards.size.toString() else null,
                trailing = {
                    FluentIconButton(
                        icon = Icons.Rounded.Add,
                        contentDescription = "查看或新建情绪板",
                        onClick = { onSelectTab(PrimaryTab.Moodboards) },
                        iconSize = 15.dp,
                        buttonSize = 24.dp
                    )
                }
            )
            if (moodboardsExpanded) {
                FluentNavItemRow(
                    label = "全部情绪板",
                    active = state.activeTab == PrimaryTab.Moodboards && state.activeMoodboardId == null,
                    duotoneIconName = "moodboard",
                    badgeText = if (state.boards.isNotEmpty()) state.boards.size.toString() else null,
                    onClick = { onSelectTab(PrimaryTab.Moodboards) }
                )
                state.boards.take(6).forEach { board ->
                    FluentNavItemRow(
                        label = board.title,
                        active = state.activeMoodboardId == board.id,
                        duotoneIconName = "sparkle-board",
                        isPinnedOffline = board.pinnedOffline,
                        badgeText = if (board.itemCount > 0) board.itemCount.toString() else null,
                        indentDp = 6.dp,
                        onClick = { onOpenBoard(board.id) }
                    )
                }
            }

            // Smart Folders Section
            if (filteredSmartFolders.isNotEmpty()) {
                Spacer(Modifier.height(4.dp))
                FluentDisclosureHeader(
                    title = "智能文件夹",
                    expanded = smartFoldersExpanded,
                    onToggle = { smartFoldersExpanded = !smartFoldersExpanded },
                    countText = filteredSmartFolders.size.toString()
                )
                if (smartFoldersExpanded) {
                    filteredSmartFolders.forEach { sf ->
                        val active = inLibrary && (state.scope as? LibraryScope.SmartFolder)?.smartFolderId
                            .equals(sf.id, ignoreCase = true)
                        FluentNavItemRow(
                            label = sf.name,
                            active = active,
                            duotoneIconName = "smart-folder",
                            customFolderHex = sf.colorHex,
                            onClick = { onSelectScope(LibraryScope.SmartFolder(sf.id)) }
                        )
                    }
                }
            }

            // Hierarchical Folders Tree Section
            Spacer(Modifier.height(4.dp))
            FluentDisclosureHeader(
                title = "文件夹",
                expanded = foldersExpanded,
                onToggle = { foldersExpanded = !foldersExpanded },
                countText = state.folders.size.toString(),
                trailing = {
                    FluentIconButton(
                        icon = Icons.Rounded.CreateNewFolder,
                        contentDescription = "新建文件夹",
                        onClick = {
                            createParentId = null
                            newFolderName = ""
                            showCreateFolder = true
                        },
                        iconSize = 15.dp,
                        buttonSize = 24.dp
                    )
                }
            )
            if (foldersExpanded) {
                if (visibleFolderRows.isEmpty()) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(FluentRadii.ControlShape)
                            .clickable {
                                if (query.isEmpty()) {
                                    createParentId = null
                                    newFolderName = ""
                                    showCreateFolder = true
                                } else {
                                    quickFilter = ""
                                }
                            }
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = if (query.isEmpty()) "点击新建文件夹" else "无匹配目录，点此清空筛选",
                            style = MaterialTheme.typography.bodySmall,
                            color = c.accent
                        )
                    }
                } else {
                    visibleFolderRows.forEach { node ->
                        val folder = node.folder
                        val active = inLibrary && (state.scope as? LibraryScope.Folder)?.folderId
                            .equals(folder.id, ignoreCase = true)
                        val expanded = query.isNotEmpty() || folder.id in expandedIds
                        val indentDp = (minOf(node.depth, 4) * 14).dp

                        FluentNavItemRow(
                            label = folder.name,
                            active = active,
                            duotoneIconName = "folder",
                            customFolderHex = folder.colorHex,
                            badgeText = if (folder.assetCount > 0) folder.assetCount.toString() else null,
                            indentDp = indentDp,
                            leadingExpander = if (node.children.isNotEmpty()) {
                                {
                                    Box(
                                        contentAlignment = Alignment.Center,
                                        modifier = Modifier
                                            .size(20.dp)
                                            .clip(FluentRadii.ControlShape)
                                            .clickable(role = Role.Button) {
                                                expandedIds = if (folder.id in expandedIds) {
                                                    expandedIds - folder.id
                                                } else {
                                                    expandedIds + folder.id
                                                }
                                            }
                                    ) {
                                        Icon(
                                            imageVector = if (expanded) {
                                                Icons.Rounded.KeyboardArrowDown
                                            } else {
                                                Icons.AutoMirrored.Rounded.KeyboardArrowRight
                                            },
                                            contentDescription = if (expanded) "收起子文件夹" else "展开子文件夹",
                                            tint = c.textTertiary,
                                            modifier = Modifier.size(14.dp)
                                        )
                                    }
                                }
                            } else if (hasAnyParentFolder) {
                                { Spacer(Modifier.width(20.dp)) }
                            } else {
                                null
                            },
                            trailingAction = {
                                FluentIconButton(
                                    icon = Icons.Rounded.MoreHoriz,
                                    contentDescription = "管理文件夹",
                                    onClick = { editingFolder = folder },
                                    iconSize = 15.dp,
                                    buttonSize = 24.dp
                                )
                            },
                            onClick = { onSelectScope(LibraryScope.Folder(folder.id)) }
                        )
                    }
                }
            }

            // Popular Tags Section (Zero middle-dot concatenation)
            if (filteredTags.isNotEmpty()) {
                Spacer(Modifier.height(4.dp))
                FluentDisclosureHeader(
                    title = "标签",
                    expanded = tagsExpanded,
                    onToggle = { tagsExpanded = !tagsExpanded },
                    countText = state.tagCounts.size.toString()
                )
                if (tagsExpanded) {
                    FlowRow(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 6.dp, vertical = 4.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        filteredTags.forEach { tc ->
                            val tagActive = inLibrary && (state.scope as? LibraryScope.Tag)?.tag
                                .equals(tc.tag, ignoreCase = true)
                            FluentFilterChip(
                                label = "#${tc.tag} ${tc.count}",
                                selected = tagActive,
                                onClick = { onSelectScope(LibraryScope.Tag(tc.tag)) }
                            )
                        }
                    }
                }
            }

            Spacer(Modifier.height(12.dp))
        }

        // Bottom Settings entry in Phone Drawer (keeps parity when sidebar is opened on phone)
        if (showCloseButton) {
            FluentHairlineDivider()
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable(role = Role.Button, onClick = onOpenSettings)
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.Settings,
                    contentDescription = null,
                    tint = c.textSecondary,
                    modifier = Modifier.size(18.dp)
                )
                Text(
                    text = "设置与多后端同步",
                    style = MaterialTheme.typography.bodyMedium,
                    color = c.textPrimary
                )
            }
        }
    }

    // Create Folder Dialog (WinUI 3 ContentDialog)
    if (showCreateFolder) {
        val parentFolder = createParentId?.let { pid ->
            state.folders.firstOrNull { it.id.equals(pid, ignoreCase = true) }
        }
        val canCreate = newFolderName.trim().isNotEmpty()
        fun submitCreate() {
            val trimmed = newFolderName.trim()
            if (trimmed.isEmpty()) return
            val pid = createParentId
            store.createFolder(trimmed, parentId = pid)
            if (pid != null) {
                expandedIds = expandedIds + pid
            }
            newFolderName = ""
            showCreateFolder = false
        }

        FluentDialogShell(
            title = if (parentFolder == null) "新建文件夹" else "新建子文件夹",
            subtitle = parentFolder?.let { "位置：${it.name}" },
            onDismissRequest = {
                showCreateFolder = false
                newFolderName = ""
            },
            dismissButton = {
                FluentButton(
                    onClick = {
                        showCreateFolder = false
                        newFolderName = ""
                    },
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Sm
                ) { Text("取消", style = MaterialTheme.typography.labelLarge) }
            },
            confirmButton = {
                FluentButton(
                    onClick = { submitCreate() },
                    enabled = canCreate,
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Sm
                ) { Text("创建", style = MaterialTheme.typography.labelLarge) }
            }
        ) {
            FluentTextField(
                value = newFolderName,
                onValueChange = { newFolderName = it },
                placeholder = "例如：色彩参考、构图灵感",
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { submitCreate() })
            )
        }
    }

    // Manage Folder Dialog
    editingFolder?.let { target ->
        var renameDraft by remember(target.id) { mutableStateOf(target.name) }
        val trimmedRename = renameDraft.trim()
        val canSave = trimmedRename.isNotEmpty()

        FluentDialogShell(
            title = "管理文件夹",
            onDismissRequest = { editingFolder = null },
            dismissButton = {
                FluentButton(
                    onClick = { editingFolder = null },
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Sm
                ) { Text("关闭", style = MaterialTheme.typography.labelLarge) }
            },
            confirmButton = {
                FluentButton(
                    onClick = {
                        if (trimmedRename.isNotEmpty() && trimmedRename != target.name) {
                            store.renameFolder(target.id, trimmedRename)
                        }
                        editingFolder = null
                    },
                    enabled = canSave,
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Sm
                ) { Text("保存", style = MaterialTheme.typography.labelLarge) }
            }
        ) {
            FluentTextField(
                value = renameDraft,
                onValueChange = { renameDraft = it },
                label = "文件夹名称",
                isError = renameDraft.isBlank(),
                supportingText = if (renameDraft.isBlank()) "文件夹名称不能为空" else null,
                singleLine = true
            )

            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = "文件夹色标",
                        style = MaterialTheme.typography.labelMedium,
                        color = c.textSecondary
                    )
                    if (target.colorHex != null) {
                        Text(
                            text = "恢复默认",
                            style = MaterialTheme.typography.labelMedium,
                            color = c.accent,
                            modifier = Modifier
                                .clip(FluentRadii.ControlShape)
                                .clickable {
                                    store.updateFolderColor(target.id, null)
                                    editingFolder = target.copy(colorHex = null)
                                }
                                .padding(horizontal = 6.dp, vertical = 2.dp)
                        )
                    }
                }
                CharklePaletteTokens.folderPalette.chunked(4).forEach { rowHexes ->
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        rowHexes.forEach { hex ->
                            val swatch = parseHexColor(hex) ?: c.accent
                            val isSelected = target.colorHex.equals(hex, ignoreCase = true)
                            val swatchShape = RoundedCornerShape(6.dp)
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .size(34.dp)
                                    .clip(swatchShape)
                                    .background(swatch)
                                    .border(
                                        width = if (isSelected) 2.dp else 1.dp,
                                        color = if (isSelected) c.textPrimary else c.strokeCard,
                                        shape = swatchShape
                                    )
                                    .clickable {
                                        val nextHex = if (isSelected) null else hex
                                        store.updateFolderColor(target.id, nextHex)
                                        editingFolder = target.copy(colorHex = nextHex)
                                    }
                            ) {
                                if (isSelected) {
                                    Icon(
                                        imageVector = Icons.Rounded.Check,
                                        contentDescription = "已选色标",
                                        tint = if (swatch.luminance() > 0.55f) Color(0xFF18191C) else Color.White,
                                        modifier = Modifier.size(16.dp)
                                    )
                                }
                            }
                        }
                    }
                }
            }

            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                FluentButton(
                    onClick = {
                        createParentId = target.id
                        newFolderName = ""
                        editingFolder = null
                        showCreateFolder = true
                    },
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Sm,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(Icons.Rounded.CreateNewFolder, contentDescription = null, modifier = Modifier.size(16.dp))
                    Text("新建子文件夹", style = MaterialTheme.typography.labelLarge)
                }
                FluentButton(
                    onClick = {
                        editingFolder = null
                        deletingFolder = target
                    },
                    variant = FluentButtonVariant.Danger,
                    size = FluentButtonSize.Sm,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(Icons.Rounded.DeleteOutline, contentDescription = null, modifier = Modifier.size(16.dp))
                    Text("删除文件夹", style = MaterialTheme.typography.labelLarge)
                }
            }
        }
    }

    // Delete Folder Confirmation Dialog
    deletingFolder?.let { target ->
        val descendantCount = nodeById[target.id.uppercase()]?.let { countDescendants(it) } ?: 0
        val detailMessage = buildString {
            append("确定删除文件夹「${target.name}」吗？")
            if (descendantCount > 0) {
                append("（含 $descendantCount 个子文件夹）")
            }
            if (target.assetCount > 0) {
                append("当前包含约 ${target.assetCount} 项素材。")
            }
        }

        FluentDialogShell(
            title = "删除文件夹",
            subtitle = detailMessage,
            onDismissRequest = { deletingFolder = null },
            dismissButton = {
                FluentButton(
                    onClick = { deletingFolder = null },
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Sm
                ) { Text("取消", style = MaterialTheme.typography.labelLarge) }
            }
        ) {
            FluentButton(
                onClick = {
                    store.deleteFolder(target.id, trashContents = false)
                    deletingFolder = null
                },
                variant = FluentButtonVariant.Standard,
                size = FluentButtonSize.Sm,
                modifier = Modifier.fillMaxWidth()
            ) {
                Text("仅删除目录，素材移入收件箱", style = MaterialTheme.typography.labelLarge)
            }
            FluentButton(
                onClick = {
                    store.deleteFolder(target.id, trashContents = true)
                    deletingFolder = null
                },
                variant = FluentButtonVariant.Danger,
                size = FluentButtonSize.Sm,
                modifier = Modifier.fillMaxWidth()
            ) {
                Icon(Icons.Rounded.DeleteOutline, contentDescription = null, modifier = Modifier.size(16.dp))
                Text("连同素材移入回收站", style = MaterialTheme.typography.labelLarge)
            }
        }
    }
}

/**
 * Windows 11 Collapsed 68dp Icon Rail (`SidebarView.tsx` collapsed mode):
 * Zero notification dot on Inbox (`DESIGN.md §7.7`), crisp 3dp x 16dp active accent indicator.
 */
@Composable
private fun CollapsedFluentRail(
    state: CharkleUiState,
    onSelectScope: (LibraryScope) -> Unit,
    onSelectTab: (PrimaryTab) -> Unit,
    onOpenPinterest: () -> Unit,
    onOpenCapture: () -> Unit,
    onExpand: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val inLibrary = state.activeTab == PrimaryTab.Library

    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp),
        modifier = modifier
            .width(68.dp)
            .fillMaxHeight()
            .background(c.railSurface)
            .padding(vertical = 8.dp, horizontal = 8.dp)
    ) {
        FluentBrandMark(size = 22.dp)
        Spacer(Modifier.height(4.dp))
        FluentIconButton(
            icon = Icons.Rounded.Menu,
            contentDescription = "展开侧边栏",
            onClick = onExpand,
            buttonSize = 36.dp
        )
        FluentIconButton(
            icon = Icons.Rounded.Add,
            contentDescription = "快速采集",
            onClick = onOpenCapture,
            buttonSize = 36.dp
        )
        FluentHairlineDivider(modifier = Modifier.padding(vertical = 4.dp))

        CollapsedRailItem(
            duotoneName = "library",
            contentDescription = "全部素材",
            active = inLibrary && state.scope == LibraryScope.AllItems,
            onClick = { onSelectScope(LibraryScope.AllItems) }
        )
        CollapsedRailItem(
            duotoneName = "inbox",
            contentDescription = if (state.inboxCount > 0) "收件箱（${state.inboxCount}）" else "收件箱",
            active = state.activeTab == PrimaryTab.Inbox || (inLibrary && state.scope == LibraryScope.Inbox),
            onClick = { onSelectTab(PrimaryTab.Inbox) }
        )
        CollapsedRailItem(
            duotoneName = "untagged",
            contentDescription = "未打标签",
            active = inLibrary && state.scope == LibraryScope.Untagged,
            onClick = { onSelectScope(LibraryScope.Untagged) }
        )
        CollapsedRailItem(
            duotoneName = "recent",
            contentDescription = "最近浏览",
            active = inLibrary && state.scope == LibraryScope.Recent,
            onClick = { onSelectScope(LibraryScope.Recent) }
        )
        CollapsedRailItem(
            duotoneName = "trash",
            contentDescription = "回收站",
            active = inLibrary && state.scope == LibraryScope.Trash,
            onClick = { onSelectScope(LibraryScope.Trash) }
        )

        FluentHairlineDivider(modifier = Modifier.padding(vertical = 4.dp))

        CollapsedRailItem(
            duotoneName = "moodboard",
            contentDescription = "情绪板",
            active = state.activeTab == PrimaryTab.Moodboards,
            onClick = { onSelectTab(PrimaryTab.Moodboards) }
        )
        CollapsedRailItem(
            vectorIcon = Icons.Rounded.Explore,
            contentDescription = "Pinterest 空间",
            active = state.showPinterestExplore,
            onClick = onOpenPinterest
        )

        val topFolders = remember(state.folders) {
            state.folders.filter { it.parentId == null }.take(5)
        }
        if (topFolders.isNotEmpty()) {
            FluentHairlineDivider(modifier = Modifier.padding(vertical = 4.dp))
            topFolders.forEach { folder ->
                val active = inLibrary && (state.scope as? LibraryScope.Folder)?.folderId
                    .equals(folder.id, ignoreCase = true)
                CollapsedRailItem(
                    duotoneName = "folder",
                    customFolderHex = folder.colorHex,
                    contentDescription = folder.name,
                    active = active,
                    onClick = { onSelectScope(LibraryScope.Folder(folder.id)) }
                )
            }
        }
    }
}

@Composable
private fun CollapsedRailItem(
    contentDescription: String,
    active: Boolean,
    onClick: () -> Unit,
    duotoneName: String? = null,
    customFolderHex: String? = null,
    vectorIcon: androidx.compose.ui.graphics.vector.ImageVector? = null
) {
    val c = LocalCharkleFluentColors.current
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(width = 48.dp, height = 38.dp)
            .clip(FluentRadii.ControlShape)
            .background(if (active) c.navSelected else Color.Transparent, FluentRadii.ControlShape)
            .semantics { this.selected = active }
            .clickable(role = Role.Tab, onClick = onClick)
    ) {
        if (active) {
            Box(
                modifier = Modifier
                    .align(Alignment.CenterStart)
                    .size(width = 3.dp, height = 16.dp)
                    .clip(CircleShape)
                    .background(c.accent)
            )
        }
        if (duotoneName != null) {
            CharkleDuotoneIcon(
                name = duotoneName,
                contentDescription = contentDescription,
                active = active,
                customHex = customFolderHex,
                modifier = Modifier.size(18.dp)
            )
        } else if (vectorIcon != null) {
            Icon(
                imageVector = vectorIcon,
                contentDescription = contentDescription,
                tint = if (active) c.accent else c.textSecondary,
                modifier = Modifier.size(18.dp)
            )
        }
    }
}

internal fun summarizeSmartFolderRule(rule: SmartFolderRuleDto): String? {
    val parts = buildList {
        if (rule.tags.isNotEmpty()) add("标签 ${rule.tags.take(2).joinToString("、") { "#$it" }}")
        if (rule.minRating > 0) add("${rule.minRating}星及以上")
        if (rule.colorHexes.isNotEmpty()) add("色彩 ${rule.colorHexes.first().uppercase()}")
        if (rule.mediaKinds.isNotEmpty()) add("${rule.mediaKinds.size} 种类型")
        if (rule.descriptionQuery.isNotBlank()) add("含「${rule.descriptionQuery}」")
    }
    return parts.takeIf { it.isNotEmpty() }?.joinToString(" / ")
}
