@file:OptIn(ExperimentalLayoutApi::class)

package com.charkle.android.ui.sidebar

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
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
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.charkle.android.core.FolderDto
import com.charkle.android.core.SmartFolderDto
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
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.FluentWorkspaceSearchBar
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.M3AdaptiveNavigationRail
import com.charkle.android.designsystem.M3NavDestination
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.M3SegmentedCardGroup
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
 * Dedicated Native Android Material 3 Browse & Organization Screen (`PrimaryTab.Browse` — "目录"):
 * Replaces the legacy left-edge hamburger drawer on phones so users never fight Android's edge-back gesture,
 * placing Quick Scopes, Recent 2-Folder Bounce, Pinterest Spatial Explore, Folder Tree CRUD, Smart Folders,
 * and Tags directly in a thumb-friendly scrollable hub.
 */
@Composable
fun DirectoryBrowseScreen(
    state: CharkleUiState,
    store: CharkleAppStore,
    onSelectScope: (LibraryScope) -> Unit,
    onOpenPinterest: () -> Unit,
    modifier: Modifier = Modifier
) {
    val scheme = MaterialTheme.colorScheme
    val c = LocalCharkleFluentColors.current

    var quickFilter by remember { mutableStateOf("") }
    var expandedIds by remember { mutableStateOf<Set<String>>(emptySet()) }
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
        if (query.isEmpty()) state.tagCounts.take(28)
        else state.tagCounts.filter { it.tag.contains(query, ignoreCase = true) }.take(28)
    }

    val recentFolders = remember(state.recentFolderIds, state.folders) {
        state.recentFolderIds.mapNotNull { rid ->
            state.folders.firstOrNull { it.id.equals(rid, ignoreCase = true) }
        }
    }

    LazyColumn(
        modifier = modifier
            .fillMaxSize()
            .background(scheme.background),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 112.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp)
    ) {
        // 1. Pill Filter Input
        item(key = "filter_bar") {
            FluentWorkspaceSearchBar(
                query = quickFilter,
                onQueryChange = { quickFilter = it },
                placeholder = "筛选文件夹、智能目录或标签…",
                modifier = Modifier.fillMaxWidth()
            )
        }

        // 2. Quick Scopes 2x2 Expressive Bento Grid
        if (query.isEmpty()) {
            item(key = "quick_scopes") {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        ScopeBentoTile(
                            label = "全部素材",
                            subtitle = "浏览完整灵感库",
                            duotoneName = "library",
                            active = state.scope == LibraryScope.AllItems,
                            onClick = { onSelectScope(LibraryScope.AllItems) },
                            modifier = Modifier.weight(1f)
                        )
                        ScopeBentoTile(
                            label = "最近浏览",
                            subtitle = "近期查看记录",
                            duotoneName = "recent",
                            active = state.scope == LibraryScope.Recent,
                            onClick = { onSelectScope(LibraryScope.Recent) },
                            modifier = Modifier.weight(1f)
                        )
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        ScopeBentoTile(
                            label = "未打标签",
                            subtitle = "待补充分类标签",
                            duotoneName = "untagged",
                            active = state.scope == LibraryScope.Untagged,
                            onClick = { onSelectScope(LibraryScope.Untagged) },
                            modifier = Modifier.weight(1f)
                        )
                        ScopeBentoTile(
                            label = "回收站",
                            subtitle = "恢复或彻底清理",
                            duotoneName = "trash",
                            active = state.scope == LibraryScope.Trash,
                            onClick = { onSelectScope(LibraryScope.Trash) },
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
            }

            // 3. Recent 2-Folder Quick Bounce Card
            if (recentFolders.isNotEmpty()) {
                item(key = "recent_bounce") {
                    Surface(
                        shape = M3Radii.LargeShape,
                        color = scheme.secondaryContainer.copy(alpha = 0.65f),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.SwapHoriz,
                                contentDescription = null,
                                tint = scheme.primary,
                                modifier = Modifier.size(20.dp)
                            )
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = "最近目录快切",
                                    style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                                    color = scheme.onSecondaryContainer
                                )
                                Text(
                                    text = recentFolders.joinToString(" / ") { it.name },
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = scheme.onSurface,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            if (recentFolders.size >= 2) {
                                FilledTonalButton(
                                    onClick = { store.toggleRecentTwoFolders() },
                                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 6.dp)
                                ) {
                                    Text("来回切换", style = MaterialTheme.typography.labelMedium)
                                }
                            } else {
                                FilledTonalButton(
                                    onClick = { onSelectScope(LibraryScope.Folder(recentFolders.first().id)) },
                                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 6.dp)
                                ) {
                                    Text("进入", style = MaterialTheme.typography.labelMedium)
                                }
                            }
                        }
                    }
                }
            }

            // 4. Pinterest Infinite 2D Spatial Explore Feature Card
            item(key = "pinterest_card") {
                Surface(
                    onClick = onOpenPinterest,
                    shape = M3Radii.LargeShape,
                    color = if (c.isDark) scheme.surfaceContainer else scheme.surfaceContainerLowest,
                    modifier = Modifier
                        .fillMaxWidth()
                        .border(0.75.dp, scheme.outlineVariant, M3Radii.LargeShape)
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(14.dp),
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 14.dp)
                    ) {
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(42.dp)
                                .clip(M3Radii.MediumShape)
                                .background(scheme.primaryContainer)
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Explore,
                                contentDescription = null,
                                tint = scheme.onPrimaryContainer,
                                modifier = Modifier.size(22.dp)
                            )
                        }
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = "Pinterest 无限空间探索",
                                style = MaterialTheme.typography.titleSmall,
                                color = scheme.onSurface
                            )
                            Text(
                                text = "全向 2D 画布漫游、托盘快选与按画板批量导入",
                                style = MaterialTheme.typography.bodySmall,
                                color = scheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        Icon(
                            imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                            contentDescription = null,
                            tint = scheme.onSurfaceVariant
                        )
                    }
                }
            }
        }

        // 5. Hierarchical Folder Tree (M3 Segmented Card Group)
        item(key = "folders_section") {
            if (visibleFolderRows.isEmpty()) {
                M3SegmentedCardGroup(
                    title = "文件夹",
                    caption = "${state.folders.size}",
                    action = {
                        FluentButton(
                            onClick = {
                                createParentId = null
                                newFolderName = ""
                                showCreateFolder = true
                            },
                            variant = FluentButtonVariant.Subtle,
                            size = FluentButtonSize.Xs
                        ) {
                            Icon(Icons.Rounded.CreateNewFolder, contentDescription = null, modifier = Modifier.size(16.dp))
                            Text("新建文件夹", style = MaterialTheme.typography.labelMedium)
                        }
                    },
                    items = listOf {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable {
                                    if (query.isEmpty()) {
                                        createParentId = null
                                        newFolderName = ""
                                        showCreateFolder = true
                                    } else {
                                        quickFilter = ""
                                    }
                                }
                                .padding(horizontal = 16.dp, vertical = 16.dp)
                        ) {
                            Text(
                                text = if (query.isEmpty()) "暂无文件夹，点此创建第一个灵感目录" else "没有匹配的文件夹，点此清空筛选",
                                style = MaterialTheme.typography.bodyMedium,
                                color = scheme.primary
                            )
                            Icon(Icons.Rounded.Add, contentDescription = null, tint = scheme.primary)
                        }
                    }
                )
            } else {
                M3SegmentedCardGroup(
                    title = "文件夹",
                    caption = "${state.folders.size}",
                    action = {
                        FluentButton(
                            onClick = {
                                createParentId = null
                                newFolderName = ""
                                showCreateFolder = true
                            },
                            variant = FluentButtonVariant.Subtle,
                            size = FluentButtonSize.Xs
                        ) {
                            Icon(Icons.Rounded.CreateNewFolder, contentDescription = null, modifier = Modifier.size(16.dp))
                            Text("新建", style = MaterialTheme.typography.labelMedium)
                        }
                    },
                    items = visibleFolderRows.map { node ->
                        {
                            val folder = node.folder
                            val active = (state.scope as? LibraryScope.Folder)?.folderId
                                .equals(folder.id, ignoreCase = true)
                            val expanded = query.isNotEmpty() || folder.id in expandedIds
                            val indentDp = (minOf(node.depth, 4) * 16).dp

                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .background(
                                        if (active) scheme.secondaryContainer.copy(alpha = 0.55f) else Color.Transparent
                                    )
                                    .clickable(role = Role.Button) {
                                        onSelectScope(LibraryScope.Folder(folder.id))
                                    }
                                    .padding(start = 14.dp + indentDp, end = 8.dp, top = 11.dp, bottom = 11.dp)
                            ) {
                                if (node.children.isNotEmpty()) {
                                    Box(
                                        contentAlignment = Alignment.Center,
                                        modifier = Modifier
                                            .size(28.dp)
                                            .clip(CircleShape)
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
                                            tint = scheme.onSurfaceVariant,
                                            modifier = Modifier.size(18.dp)
                                        )
                                    }
                                }
                                CharkleDuotoneIcon(
                                    name = "folder",
                                    contentDescription = null,
                                    active = active,
                                    customHex = folder.colorHex,
                                    modifier = Modifier.size(20.dp)
                                )
                                Text(
                                    text = folder.name,
                                    style = MaterialTheme.typography.bodyLarge.copy(
                                        fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal
                                    ),
                                    color = scheme.onSurface,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f)
                                )
                                if (folder.assetCount > 0) {
                                    Text(
                                        text = folder.assetCount.toString(),
                                        style = MaterialTheme.typography.labelMedium,
                                        color = scheme.onSurfaceVariant
                                    )
                                }
                                IconButton(
                                    onClick = { editingFolder = folder },
                                    modifier = Modifier.size(34.dp)
                                ) {
                                    Icon(
                                        imageVector = Icons.Rounded.MoreHoriz,
                                        contentDescription = "管理文件夹",
                                        tint = scheme.onSurfaceVariant,
                                        modifier = Modifier.size(18.dp)
                                    )
                                }
                            }
                        }
                    }
                )
            }
        }

        // 6. Smart Folders (M3 Segmented Card Group)
        if (filteredSmartFolders.isNotEmpty()) {
            item(key = "smart_folders_section") {
                M3SegmentedCardGroup(
                    title = "智能文件夹",
                    caption = "${filteredSmartFolders.size}",
                    items = filteredSmartFolders.map { sf ->
                        {
                            val active = (state.scope as? LibraryScope.SmartFolder)?.smartFolderId
                                .equals(sf.id, ignoreCase = true)
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(12.dp),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .background(
                                        if (active) scheme.secondaryContainer.copy(alpha = 0.55f) else Color.Transparent
                                    )
                                    .clickable { onSelectScope(LibraryScope.SmartFolder(sf.id)) }
                                    .padding(horizontal = 16.dp, vertical = 13.dp)
                            ) {
                                CharkleDuotoneIcon(
                                    name = "smart-folder",
                                    contentDescription = null,
                                    active = active,
                                    customHex = sf.colorHex,
                                    modifier = Modifier.size(20.dp)
                                )
                                Text(
                                    text = sf.name,
                                    style = MaterialTheme.typography.bodyLarge.copy(
                                        fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal
                                    ),
                                    color = scheme.onSurface,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f)
                                )
                                Icon(
                                    imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                                    contentDescription = null,
                                    tint = scheme.onSurfaceVariant,
                                    modifier = Modifier.size(18.dp)
                                )
                            }
                        }
                    }
                )
            }
        }

        // 7. Popular Tags Cloud
        if (filteredTags.isNotEmpty()) {
            item(key = "tags_section") {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 4.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = "标签",
                            style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
                            color = scheme.primary
                        )
                        Text(
                            text = "${state.tagCounts.size}",
                            style = MaterialTheme.typography.bodySmall,
                            color = scheme.onSurfaceVariant
                        )
                    }
                    FlowRow(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        filteredTags.forEach { tc ->
                            val tagActive = (state.scope as? LibraryScope.Tag)?.tag
                                .equals(tc.tag, ignoreCase = true)
                            FluentFilterChip(
                                label = "#${tc.tag}  ${tc.count}",
                                selected = tagActive,
                                onClick = { onSelectScope(LibraryScope.Tag(tc.tag)) }
                            )
                        }
                    }
                }
            }
        }
    }

    FolderManagementDialogs(
        state = state,
        store = store,
        nodeById = nodeById,
        showCreateFolder = showCreateFolder,
        createParentId = createParentId,
        newFolderName = newFolderName,
        onNewFolderNameChange = { newFolderName = it },
        onDismissCreate = {
            showCreateFolder = false
            newFolderName = ""
        },
        onCreatedChildUnder = { pid -> expandedIds = expandedIds + pid },
        editingFolder = editingFolder,
        onUpdateEditingFolder = { editingFolder = it },
        onRequestSubfolder = { parentId ->
            createParentId = parentId
            newFolderName = ""
            editingFolder = null
            showCreateFolder = true
        },
        onRequestDelete = { target ->
            editingFolder = null
            deletingFolder = target
        },
        deletingFolder = deletingFolder,
        onDismissDelete = { deletingFolder = null }
    )
}

@Composable
private fun ScopeBentoTile(
    label: String,
    subtitle: String,
    duotoneName: String,
    active: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    val scheme = MaterialTheme.colorScheme
    val c = LocalCharkleFluentColors.current
    val bg = when {
        active -> scheme.secondaryContainer
        c.isDark -> scheme.surfaceContainer
        else -> scheme.surfaceContainerLowest
    }
    Surface(
        onClick = onClick,
        shape = M3Radii.LargeShape,
        color = bg,
        modifier = modifier.border(
            width = if (active) 1.dp else 0.75.dp,
            color = if (active) scheme.primary.copy(alpha = 0.45f) else scheme.outlineVariant,
            shape = M3Radii.LargeShape
        )
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            CharkleDuotoneIcon(
                name = duotoneName,
                contentDescription = null,
                active = active,
                modifier = Modifier.size(22.dp)
            )
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = label,
                    style = MaterialTheme.typography.titleSmall,
                    color = if (active) scheme.onSecondaryContainer else scheme.onSurface,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = scheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

/**
 * Material 3 Adaptive Sidebar for Expanded Tablets / Foldables (`>= 840dp`):
 * Supports full `268dp` M3 Permanent Navigation Sidebar or `80dp` `M3AdaptiveNavigationRail` when collapsed.
 */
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
    onOpenSyncStatus: () -> Unit = {},
    syncDotColor: Color = MaterialTheme.colorScheme.primary,
    isSyncing: Boolean = false,
    modifier: Modifier = Modifier,
    isCollapsed: Boolean = false,
    onToggleCollapse: (() -> Unit)? = null
) {
    val scheme = MaterialTheme.colorScheme
    if (isCollapsed) {
        M3AdaptiveNavigationRail(
            destinations = listOf(
                M3NavDestination(PrimaryTab.Library.id, "素材库", "library"),
                M3NavDestination(PrimaryTab.Browse.id, "目录", "folder"),
                M3NavDestination(PrimaryTab.Inbox.id, "收件箱", "inbox", calmCount = state.inboxCount),
                M3NavDestination(PrimaryTab.Moodboards.id, "情绪板", "moodboard")
            ),
            activeId = state.activeTab.id,
            onSelect = { id ->
                PrimaryTab.entries.firstOrNull { it.id == id }?.let(onSelectTab)
            },
            onClickCapture = onOpenCapture,
            onOpenPinterest = onOpenPinterest,
            onOpenSyncStatus = onOpenSyncStatus,
            onOpenSettings = onOpenSettings,
            syncDotColor = syncDotColor,
            isSyncing = isSyncing,
            headerAction = if (onToggleCollapse != null) {
                {
                    IconButton(onClick = onToggleCollapse) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Rounded.MenuOpen,
                            contentDescription = "展开侧边导航栏",
                            tint = scheme.onSurfaceVariant
                        )
                    }
                }
            } else {
                null
            },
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
            .background(scheme.surfaceContainerLow)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            FluentBrandMark(size = 24.dp)
            Text(
                text = "Charkle",
                style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                color = scheme.onSurface,
                maxLines = 1,
                modifier = Modifier.weight(1f)
            )
            if (onToggleCollapse != null) {
                FluentIconButton(
                    icon = Icons.AutoMirrored.Rounded.MenuOpen,
                    contentDescription = "收起侧栏为导航轨",
                    onClick = onToggleCollapse,
                    buttonSize = 36.dp
                )
            }
        }

        // Primary Expressive Capture Button in Tablet Sidebar
        FluentButton(
            onClick = onOpenCapture,
            variant = FluentButtonVariant.Accent,
            size = FluentButtonSize.Md,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp)
        ) {
            Icon(Icons.Rounded.Add, contentDescription = null, modifier = Modifier.size(20.dp))
            Text("导入与采集素材", style = MaterialTheme.typography.labelLarge)
        }

        Spacer(Modifier.height(10.dp))

        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 10.dp, vertical = 4.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            if (state.folders.size >= 5 || state.tagCounts.size >= 8) {
                FluentWorkspaceSearchBar(
                    query = quickFilter,
                    onQueryChange = { quickFilter = it },
                    placeholder = "筛选目录或标签…",
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(bottom = 8.dp)
                )
            }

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
                label = "最近浏览",
                active = inLibrary && state.scope == LibraryScope.Recent,
                duotoneIconName = "recent",
                onClick = { onSelectScope(LibraryScope.Recent) }
            )
            FluentNavItemRow(
                label = "未打标签",
                active = inLibrary && state.scope == LibraryScope.Untagged,
                duotoneIconName = "untagged",
                onClick = { onSelectScope(LibraryScope.Untagged) }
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
            FluentHairlineDivider(modifier = Modifier.padding(horizontal = 8.dp))
            Spacer(Modifier.height(4.dp))

            FluentDisclosureHeader(
                title = "情绪板",
                expanded = moodboardsExpanded,
                onToggle = { moodboardsExpanded = !moodboardsExpanded },
                countText = if (state.boards.isNotEmpty()) state.boards.size.toString() else null,
                trailing = {
                    FluentIconButton(
                        icon = Icons.Rounded.Add,
                        contentDescription = "情绪板",
                        onClick = { onSelectTab(PrimaryTab.Moodboards) },
                        iconSize = 16.dp,
                        buttonSize = 28.dp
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
                        indentDp = 8.dp,
                        onClick = { onOpenBoard(board.id) }
                    )
                }
            }

            if (filteredSmartFolders.isNotEmpty()) {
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
                        iconSize = 16.dp,
                        buttonSize = 28.dp
                    )
                }
            )
            if (foldersExpanded) {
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
                                        .size(22.dp)
                                        .clip(CircleShape)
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
                                        contentDescription = if (expanded) "收起" else "展开",
                                        tint = scheme.onSurfaceVariant,
                                        modifier = Modifier.size(16.dp)
                                    )
                                }
                            }
                        } else if (hasAnyParentFolder) {
                            { Spacer(Modifier.width(22.dp)) }
                        } else {
                            null
                        },
                        trailingAction = {
                            FluentIconButton(
                                icon = Icons.Rounded.MoreHoriz,
                                contentDescription = "管理文件夹",
                                onClick = { editingFolder = folder },
                                iconSize = 16.dp,
                                buttonSize = 28.dp
                            )
                        },
                        onClick = { onSelectScope(LibraryScope.Folder(folder.id)) }
                    )
                }
            }

            if (filteredTags.isNotEmpty()) {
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

            Spacer(Modifier.height(16.dp))
        }

        FluentHairlineDivider()
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .clickable(role = Role.Button, onClick = onOpenSettings)
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Icon(
                imageVector = Icons.Rounded.Settings,
                contentDescription = null,
                tint = scheme.onSurfaceVariant,
                modifier = Modifier.size(19.dp)
            )
            Text(
                text = "设置与多后端同步",
                style = MaterialTheme.typography.bodyMedium,
                color = scheme.onSurface,
                modifier = Modifier.weight(1f)
            )
        }
    }

    FolderManagementDialogs(
        state = state,
        store = store,
        nodeById = nodeById,
        showCreateFolder = showCreateFolder,
        createParentId = createParentId,
        newFolderName = newFolderName,
        onNewFolderNameChange = { newFolderName = it },
        onDismissCreate = {
            showCreateFolder = false
            newFolderName = ""
        },
        onCreatedChildUnder = { pid -> expandedIds = expandedIds + pid },
        editingFolder = editingFolder,
        onUpdateEditingFolder = { editingFolder = it },
        onRequestSubfolder = { parentId ->
            createParentId = parentId
            newFolderName = ""
            editingFolder = null
            showCreateFolder = true
        },
        onRequestDelete = { target ->
            editingFolder = null
            deletingFolder = target
        },
        deletingFolder = deletingFolder,
        onDismissDelete = { deletingFolder = null }
    )
}

@Composable
private fun FolderManagementDialogs(
    state: CharkleUiState,
    store: CharkleAppStore,
    nodeById: Map<String, FolderTreeNode>,
    showCreateFolder: Boolean,
    createParentId: String?,
    newFolderName: String,
    onNewFolderNameChange: (String) -> Unit,
    onDismissCreate: () -> Unit,
    onCreatedChildUnder: (String) -> Unit,
    editingFolder: FolderDto?,
    onUpdateEditingFolder: (FolderDto?) -> Unit,
    onRequestSubfolder: (String) -> Unit,
    onRequestDelete: (FolderDto) -> Unit,
    deletingFolder: FolderDto?,
    onDismissDelete: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme

    if (showCreateFolder) {
        val parentFolder = createParentId?.let { pid ->
            state.folders.firstOrNull { it.id.equals(pid, ignoreCase = true) }
        }
        val canCreate = newFolderName.trim().isNotEmpty()
        fun submitCreate() {
            val trimmed = newFolderName.trim()
            if (trimmed.isEmpty()) return
            store.createFolder(trimmed, parentId = createParentId)
            if (createParentId != null) {
                onCreatedChildUnder(createParentId)
            }
            onDismissCreate()
        }

        FluentDialogShell(
            title = if (parentFolder == null) "新建文件夹" else "新建子文件夹",
            subtitle = parentFolder?.let { "上级目录：${it.name}" },
            onDismissRequest = onDismissCreate,
            dismissButton = {
                FluentButton(
                    onClick = onDismissCreate,
                    variant = FluentButtonVariant.Subtle,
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
                onValueChange = onNewFolderNameChange,
                placeholder = "例如：色彩参考、构图灵感",
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { submitCreate() })
            )
        }
    }

    editingFolder?.let { target ->
        var renameDraft by remember(target.id) { mutableStateOf(target.name) }
        val trimmedRename = renameDraft.trim()
        val canSave = trimmedRename.isNotEmpty()

        FluentDialogShell(
            title = "管理文件夹",
            onDismissRequest = { onUpdateEditingFolder(null) },
            dismissButton = {
                FluentButton(
                    onClick = { onUpdateEditingFolder(null) },
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Sm
                ) { Text("取消", style = MaterialTheme.typography.labelLarge) }
            },
            confirmButton = {
                FluentButton(
                    onClick = {
                        if (trimmedRename.isNotEmpty() && trimmedRename != target.name) {
                            store.renameFolder(target.id, trimmedRename)
                        }
                        onUpdateEditingFolder(null)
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

            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = "文件夹色标",
                        style = MaterialTheme.typography.labelMedium,
                        color = scheme.onSurfaceVariant
                    )
                    if (target.colorHex != null) {
                        Text(
                            text = "恢复默认",
                            style = MaterialTheme.typography.labelMedium,
                            color = scheme.primary,
                            modifier = Modifier
                                .clip(CircleShape)
                                .clickable {
                                    store.updateFolderColor(target.id, null)
                                    onUpdateEditingFolder(target.copy(colorHex = null))
                                }
                                .padding(horizontal = 8.dp, vertical = 4.dp)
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
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .size(38.dp)
                                    .clip(CircleShape)
                                    .background(swatch)
                                    .border(
                                        width = if (isSelected) 2.5.dp else 1.dp,
                                        color = if (isSelected) scheme.onSurface else scheme.outlineVariant,
                                        shape = CircleShape
                                    )
                                    .clickable {
                                        val nextHex = if (isSelected) null else hex
                                        store.updateFolderColor(target.id, nextHex)
                                        onUpdateEditingFolder(target.copy(colorHex = nextHex))
                                    }
                            ) {
                                if (isSelected) {
                                    Icon(
                                        imageVector = Icons.Rounded.Check,
                                        contentDescription = "已选色标",
                                        tint = if (swatch.luminance() > 0.55f) Color(0xFF18191C) else Color.White,
                                        modifier = Modifier.size(18.dp)
                                    )
                                }
                            }
                        }
                    }
                }
            }

            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                FluentButton(
                    onClick = { onRequestSubfolder(target.id) },
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Sm,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(Icons.Rounded.CreateNewFolder, contentDescription = null, modifier = Modifier.size(16.dp))
                    Text("新建子文件夹", style = MaterialTheme.typography.labelLarge)
                }
                FluentButton(
                    onClick = { onRequestDelete(target) },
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
            onDismissRequest = onDismissDelete,
            dismissButton = {
                FluentButton(
                    onClick = onDismissDelete,
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Sm
                ) { Text("取消", style = MaterialTheme.typography.labelLarge) }
            }
        ) {
            FluentButton(
                onClick = {
                    store.deleteFolder(target.id, trashContents = false)
                    onDismissDelete()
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
                    onDismissDelete()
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
