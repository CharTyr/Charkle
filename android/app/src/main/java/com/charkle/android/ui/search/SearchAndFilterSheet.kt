@file:OptIn(ExperimentalLayoutApi::class)

package com.charkle.android.ui.search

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
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.rounded.ViewList
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.AudioFile
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Brush
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Clear
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Dashboard
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.Explore
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.GifBox
import androidx.compose.material.icons.rounded.GridView
import androidx.compose.material.icons.rounded.Image
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.rounded.Language
import androidx.compose.material.icons.rounded.Palette
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.Remove
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material.icons.rounded.Tag
import androidx.compose.material.icons.rounded.Videocam
import androidx.compose.material.icons.rounded.ViewInAr
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import com.charkle.android.core.AssetDto
import com.charkle.android.core.FolderDto
import com.charkle.android.core.QuickJumpMatchDto
import com.charkle.android.core.SemanticSearchReportDto
import com.charkle.android.designsystem.CharkleDuotoneIcon
import com.charkle.android.designsystem.CharklePaletteTokens
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentCardDivider
import com.charkle.android.designsystem.FluentDialogShell
import com.charkle.android.designsystem.FluentFilterChip
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentIconButton
import com.charkle.android.designsystem.FluentSectionCard
import com.charkle.android.designsystem.FluentSegmentOption
import com.charkle.android.designsystem.FluentSegmentedControl
import com.charkle.android.designsystem.FluentSpinner
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.M3SegmentedCardGroup
import com.charkle.android.designsystem.parseHexColor
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import com.charkle.android.store.GalleryLayoutMode
import com.charkle.android.store.LibraryScope
import com.charkle.android.store.PrimaryTab
import com.charkle.android.store.resolveRecentFolderBounceTarget
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt

private val SORT_OPTIONS: List<Pair<String, String>> = listOf(
    "newest" to "最新导入",
    "oldest" to "最早导入",
    "nameAsc" to "名称排序",
    "ratingDesc" to "评分优先",
    "fileSizeDesc" to "文件大小"
)

private sealed interface HexDraftValidation {
    data object Empty : HexDraftValidation
    data class Valid(val normalizedSixHex: String, val isShortForm: Boolean) : HexDraftValidation
    data object Incomplete : HexDraftValidation
    data class Invalid(val message: String) : HexDraftValidation
}

private fun validateHexDraft(raw: String): HexDraftValidation {
    val trimmed = raw.trim()
    if (trimmed.isEmpty()) return HexDraftValidation.Empty
    val withoutHash = if (trimmed.startsWith("#")) trimmed.substring(1) else trimmed
    if (withoutHash.isEmpty()) return HexDraftValidation.Incomplete
    val hasIllegal = withoutHash.any { c ->
        c !in '0'..'9' && c !in 'a'..'f' && c !in 'A'..'F'
    }
    if (hasIllegal) {
        return HexDraftValidation.Invalid("仅支持 0-9 与 A-F，请输入 3 位或 6 位色值（如 #F6A 或 #BA6B55）")
    }
    if (withoutHash.length > 6) {
        return HexDraftValidation.Invalid("色值最多 6 位十六进制字符（如 #BA6B55）")
    }
    return when (withoutHash.length) {
        3 -> {
            val upper = withoutHash.uppercase()
            val expanded = "#${upper[0]}${upper[0]}${upper[1]}${upper[1]}${upper[2]}${upper[2]}"
            HexDraftValidation.Valid(normalizedSixHex = expanded, isShortForm = true)
        }
        6 -> HexDraftValidation.Valid(normalizedSixHex = "#${withoutHash.uppercase()}", isShortForm = false)
        else -> HexDraftValidation.Incomplete
    }
}

/**
 * Hardware-keyboard / direct Quick Jump Dialog (`Ctrl+J` parity), styled in Material 3 `28dp` ExtraLarge dialog.
 */
@Composable
fun QuickJumpDialog(
    state: CharkleUiState,
    store: CharkleAppStore,
    onJumpToFolder: (String) -> Unit,
    onJumpToTag: (String) -> Unit,
    onOpenAsset: (AssetDto) -> Unit,
    onOpenBoard: (String) -> Unit,
    onOpenPinterest: () -> Unit,
    onDismiss: () -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    val coroutineScope = rememberCoroutineScope()
    var query by remember { mutableStateOf("") }
    var isSearching by remember { mutableStateOf(false) }
    var matches by remember { mutableStateOf<List<QuickJumpMatchDto>>(emptyList()) }
    var attempted by remember { mutableStateOf(false) }

    LaunchedEffect(query) {
        val trimmed = query.trim()
        if (trimmed.isNotEmpty()) {
            isSearching = true
            delay(80)
            matches = store.runQuickJump(trimmed)
            attempted = true
            isSearching = false
        } else {
            isSearching = false
            matches = emptyList()
            attempted = false
        }
    }

    FluentDialogShell(
        title = "快速跳转",
        onDismissRequest = onDismiss,
        dismissButton = {
            FluentButton(
                onClick = onDismiss,
                variant = FluentButtonVariant.Subtle,
                size = FluentButtonSize.Sm
            ) { Text("关闭", style = MaterialTheme.typography.labelLarge) }
        }
    ) {
        FluentTextField(
            value = query,
            onValueChange = { query = it },
            placeholder = "输入目录、标签、情绪板或素材标题…",
            leadingContent = {
                Icon(Icons.Rounded.Bolt, contentDescription = null, tint = scheme.primary, modifier = Modifier.size(18.dp))
            },
            trailingContent = if (query.isNotEmpty()) {
                {
                    FluentIconButton(
                        icon = Icons.Rounded.Clear,
                        contentDescription = "清空",
                        onClick = { query = "" },
                        iconSize = 16.dp,
                        buttonSize = 28.dp
                    )
                }
            } else {
                null
            }
        )

        Column(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(max = 320.dp)
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            when {
                query.isBlank() -> {
                    state.folders.take(4).forEach { folder ->
                        M3JumpResultRow(
                            icon = Icons.Rounded.Folder,
                            title = folder.name,
                            subtitle = "文件夹  ${folder.assetCount} 项",
                            onClick = {
                                onDismiss()
                                onJumpToFolder(folder.id)
                            }
                        )
                    }
                    M3JumpResultRow(
                        icon = Icons.Rounded.Explore,
                        title = "Pinterest 无限空间",
                        subtitle = "探索并批量导入灵感画板",
                        onClick = {
                            onDismiss()
                            onOpenPinterest()
                        }
                    )
                }
                isSearching -> {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 20.dp),
                        horizontalArrangement = Arrangement.Center,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        FluentSpinner(size = 22.dp)
                        Spacer(Modifier.width(10.dp))
                        Text("正在检索…", style = MaterialTheme.typography.bodyMedium, color = scheme.onSurfaceVariant)
                    }
                }
                matches.isEmpty() && attempted -> {
                    Text(
                        text = "未找到匹配项",
                        style = MaterialTheme.typography.bodyMedium,
                        color = scheme.onSurfaceVariant,
                        modifier = Modifier.padding(vertical = 16.dp)
                    )
                }
                else -> {
                    matches.forEach { m ->
                        M3QuickJumpMatchItem(
                            match = m,
                            state = state,
                            store = store,
                            coroutineScope = coroutineScope,
                            onJumpToFolder = {
                                onDismiss()
                                onJumpToFolder(it)
                            },
                            onJumpToTag = {
                                onDismiss()
                                onJumpToTag(it)
                            },
                            onOpenBoard = {
                                onDismiss()
                                onOpenBoard(it)
                            },
                            onOpenAsset = {
                                onDismiss()
                                onOpenAsset(it)
                            }
                        )
                    }
                }
            }
        }
    }
}

/**
 * Dual-role Native Android Search & Gallery Filter/View Hub:
 * 1. `isFullScreenSearch = true` (Top Bar `🔍`): Full-screen native M3 `SearchBar` view combining
 *    0ms Quick Jump, Keyword/Pinyin/OCR search, Local Semantic Search, and Studio Color swatches.
 * 2. `isFullScreenSearch = false` (Gallery `Tune` button): Unified BottomSheet for Browse Scope
 *    (Quick Scopes, Recent 2-Folder Bounce, Folders & Manage Directory), Layout Mode
 *    (`瀑布流 / 紧凑列表`), Column Density, Sort Order, Color/Tolerance, and Attribute Filters.
 */
@Composable
fun SearchAndFilterSheetContent(
    state: CharkleUiState,
    store: CharkleAppStore,
    isFullScreenSearch: Boolean = false,
    onJumpToFolder: (String) -> Unit,
    onJumpToTag: (String) -> Unit,
    onOpenBoard: (String) -> Unit = {},
    onOpenAsset: (AssetDto) -> Unit,
    onOpenPinterest: () -> Unit,
    onOpenFullBrowseTab: () -> Unit = {},
    onDone: () -> Unit
) {
    if (isFullScreenSearch) {
        M3FullScreenSearchOverlay(
            state = state,
            store = store,
            onJumpToFolder = onJumpToFolder,
            onJumpToTag = onJumpToTag,
            onOpenBoard = onOpenBoard,
            onOpenAsset = onOpenAsset,
            onOpenPinterest = onOpenPinterest,
            onClose = onDone
        )
    } else {
        M3ViewAndVisualFilterSheet(
            state = state,
            store = store,
            onOpenFullBrowseTab = onOpenFullBrowseTab,
            onDone = onDone
        )
    }
}

@Composable
private fun M3FullScreenSearchOverlay(
    state: CharkleUiState,
    store: CharkleAppStore,
    onJumpToFolder: (String) -> Unit,
    onJumpToTag: (String) -> Unit,
    onOpenBoard: (String) -> Unit,
    onOpenAsset: (AssetDto) -> Unit,
    onOpenPinterest: () -> Unit,
    onClose: () -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    val c = LocalCharkleFluentColors.current
    val coroutineScope = rememberCoroutineScope()
    val keyboardController = LocalSoftwareKeyboardController.current
    val focusRequester = remember { FocusRequester() }

    var queryDraft by remember { mutableStateOf(state.criteria.searchQuery) }
    var semanticMode by remember { mutableStateOf(false) }

    var quickMatches by remember { mutableStateOf<List<QuickJumpMatchDto>>(emptyList()) }
    var isSearchingQuick by remember { mutableStateOf(false) }

    var semanticReport by remember { mutableStateOf<SemanticSearchReportDto?>(null) }
    var isSearchingSemantic by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        runCatching { focusRequester.requestFocus() }
    }

    LaunchedEffect(queryDraft) {
        val trimmed = queryDraft.trim()
        if (trimmed.isNotEmpty()) {
            isSearchingQuick = true
            delay(75)
            quickMatches = store.runQuickJump(trimmed)
            isSearchingQuick = false
        } else {
            isSearchingQuick = false
            quickMatches = emptyList()
        }
    }

    LaunchedEffect(queryDraft, semanticMode) {
        val trimmed = queryDraft.trim()
        if (semanticMode && trimmed.isNotEmpty()) {
            isSearchingSemantic = true
            delay(180)
            semanticReport = store.runLocalSemanticSearch(trimmed)
            isSearchingSemantic = false
        } else if (trimmed.isEmpty()) {
            isSearchingSemantic = false
            semanticReport = null
        }
    }

    fun applyKeywordToGallery(raw: String) {
        val clean = raw.trim()
        keyboardController?.hide()
        if (state.activeTab != PrimaryTab.Library) {
            store.selectTab(PrimaryTab.Library)
        }
        store.setSearchQuery(clean)
        onClose()
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(scheme.background)
            .statusBarsPadding()
            .imePadding()
    ) {
        // Native Android M3 Expanded Search Header Bar
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 8.dp)
        ) {
            Surface(
                shape = CircleShape,
                color = scheme.surfaceContainerHigh,
                modifier = Modifier
                    .weight(1f)
                    .height(50.dp)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.padding(start = 6.dp, end = 10.dp)
                ) {
                    IconButton(onClick = onClose) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                            contentDescription = "返回",
                            tint = scheme.onSurface
                        )
                    }
                    Box(
                        modifier = Modifier.weight(1f),
                        contentAlignment = Alignment.CenterStart
                    ) {
                        if (queryDraft.isEmpty()) {
                            Text(
                                text = if (semanticMode) {
                                    "输入画面意象（如：暖色调极简建筑）…"
                                } else {
                                    "搜索素材、拼音、标签或快速跳转…"
                                },
                                style = MaterialTheme.typography.bodyLarge,
                                color = scheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        BasicTextField(
                            value = queryDraft,
                            onValueChange = { queryDraft = it },
                            singleLine = true,
                            textStyle = MaterialTheme.typography.bodyLarge.copy(color = scheme.onSurface),
                            cursorBrush = SolidColor(scheme.primary),
                            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                            keyboardActions = KeyboardActions(
                                onSearch = {
                                    if (!semanticMode) {
                                        applyKeywordToGallery(queryDraft)
                                    } else {
                                        keyboardController?.hide()
                                    }
                                }
                            ),
                            modifier = Modifier
                                .fillMaxWidth()
                                .focusRequester(focusRequester)
                        )
                    }
                    if (queryDraft.isNotEmpty()) {
                        IconButton(
                            onClick = {
                                queryDraft = ""
                                if (state.criteria.searchQuery.isNotEmpty()) {
                                    store.setSearchQuery("")
                                }
                            },
                            modifier = Modifier.size(34.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Close,
                                contentDescription = "清空输入",
                                tint = scheme.onSurfaceVariant,
                                modifier = Modifier.size(18.dp)
                            )
                        }
                    }
                }
            }
        }

        // Mode Chips Row (Standard Search + Quick Jump vs Local Semantic Imagery)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 4.dp)
        ) {
            FluentFilterChip(
                label = "关键词与快跳",
                selected = !semanticMode,
                leadingIcon = Icons.Rounded.Search,
                onClick = { semanticMode = false }
            )
            FluentFilterChip(
                label = "画面语义检索",
                selected = semanticMode,
                leadingIcon = Icons.Rounded.AutoAwesome,
                onClick = { semanticMode = true }
            )
            if (queryDraft.isNotBlank() && !semanticMode) {
                Spacer(Modifier.weight(1f))
                FluentButton(
                    onClick = { applyKeywordToGallery(queryDraft) },
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Xs
                ) {
                    Text("在画廊中查看", style = MaterialTheme.typography.labelMedium)
                }
            }
        }

        FluentHairlineDivider(modifier = Modifier.padding(top = 6.dp))

        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            val trimmed = queryDraft.trim()
            if (semanticMode) {
                if (trimmed.isEmpty()) {
                    item(key = "semantic_suggestions") {
                        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            Text(
                                text = "本地语义意象示例",
                                style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
                                color = scheme.primary
                            )
                            FlowRow(
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                listOf("暖色调建筑", "极简界面排版", "胶片质感人像", "高对比光影海报").forEach { sample ->
                                    FluentFilterChip(
                                        label = sample,
                                        selected = false,
                                        onClick = { queryDraft = sample }
                                    )
                                }
                            }
                        }
                    }
                } else if (isSearchingSemantic) {
                    item(key = "semantic_loading") {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 28.dp),
                            horizontalArrangement = Arrangement.Center,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            FluentSpinner(size = 24.dp)
                            Spacer(Modifier.width(10.dp))
                            Text("正在检索相似画面意象…", style = MaterialTheme.typography.bodyMedium, color = scheme.onSurfaceVariant)
                        }
                    }
                } else {
                    val report = semanticReport
                    if (report != null && report.hits.isNotEmpty()) {
                        item(key = "semantic_hits") {
                            M3SegmentedCardGroup(
                                title = "语义匹配结果",
                                caption = "${report.hits.size} 项",
                                items = report.hits.take(18).map { hit ->
                                    {
                                        val thumb = remember(hit.asset.id, state.mediaCacheRevision) {
                                            store.thumbnailFile(hit.asset.id)
                                        }
                                        Row(
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                                            modifier = Modifier
                                                .fillMaxWidth()
                                                .clickable { onOpenAsset(hit.asset) }
                                                .padding(horizontal = 14.dp, vertical = 10.dp)
                                        ) {
                                            Box(
                                                contentAlignment = Alignment.Center,
                                                modifier = Modifier
                                                    .size(48.dp)
                                                    .clip(M3Radii.ExtraSmallShape)
                                                    .background(scheme.surfaceContainerHigh)
                                            ) {
                                                if (thumb != null) {
                                                    AsyncImage(
                                                        model = thumb,
                                                        contentDescription = hit.asset.title,
                                                        contentScale = ContentScale.Crop,
                                                        modifier = Modifier.fillMaxSize()
                                                    )
                                                } else {
                                                    Icon(Icons.Rounded.Image, contentDescription = null, tint = scheme.onSurfaceVariant)
                                                }
                                            }
                                            Column(modifier = Modifier.weight(1f)) {
                                                Text(
                                                    text = hit.asset.title,
                                                    style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.Medium),
                                                    color = scheme.onSurface,
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis
                                                )
                                                val detail = hit.reason.ifBlank { hit.sourceLabel }
                                                if (detail.isNotBlank()) {
                                                    Text(
                                                        text = detail,
                                                        style = MaterialTheme.typography.bodySmall,
                                                        color = scheme.onSurfaceVariant,
                                                        maxLines = 1,
                                                        overflow = TextOverflow.Ellipsis
                                                    )
                                                }
                                            }
                                            Icon(
                                                imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                                                contentDescription = null,
                                                tint = scheme.onSurfaceVariant
                                            )
                                        }
                                    }
                                }
                            )
                        }
                    } else if (report != null) {
                        item(key = "semantic_empty") {
                            Text(
                                text = "未找到匹配的视觉意象，请尝试更宽泛的描述词。",
                                style = MaterialTheme.typography.bodyMedium,
                                color = scheme.onSurfaceVariant,
                                modifier = Modifier.padding(vertical = 20.dp)
                            )
                        }
                    }
                }
            } else if (trimmed.isNotEmpty()) {
                // Instant 0ms Quick Jump Matches + Direct Keyword Action
                item(key = "keyword_apply_card") {
                    Surface(
                        onClick = { applyKeywordToGallery(trimmed) },
                        shape = M3Radii.LargeShape,
                        color = scheme.secondaryContainer
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 16.dp, vertical = 14.dp)
                        ) {
                            Icon(Icons.Rounded.Search, contentDescription = null, tint = scheme.onSecondaryContainer)
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = "搜索包含「$trimmed」的全部素材",
                                    style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.SemiBold),
                                    color = scheme.onSecondaryContainer,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Text(
                                    text = "匹配标题、备注、拼音缩写与离线 OCR 文本",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = scheme.onSecondaryContainer.copy(alpha = 0.8f)
                                )
                            }
                            Icon(
                                imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                                contentDescription = null,
                                tint = scheme.onSecondaryContainer
                            )
                        }
                    }
                }

                if (quickMatches.isNotEmpty()) {
                    item(key = "quick_jump_matches") {
                        M3SegmentedCardGroup(
                            title = "快速直达",
                            caption = "${quickMatches.size}",
                            items = quickMatches.map { match ->
                                {
                                    M3QuickJumpMatchItem(
                                        match = match,
                                        state = state,
                                        store = store,
                                        coroutineScope = coroutineScope,
                                        onJumpToFolder = onJumpToFolder,
                                        onJumpToTag = onJumpToTag,
                                        onOpenBoard = onOpenBoard,
                                        onOpenAsset = onOpenAsset
                                    )
                                }
                            }
                        )
                    }
                } else if (isSearchingQuick) {
                    item(key = "quick_loading") {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 16.dp),
                            horizontalArrangement = Arrangement.Center
                        ) {
                            FluentSpinner(size = 20.dp)
                        }
                    }
                }
            } else {
                // Zero-Query Discovery: Studio Color Swatches + Quick Destinations
                item(key = "color_quick_pick") {
                    StudioColorPickerSection(
                        state = state,
                        store = store,
                        onColorApplied = {
                            if (state.activeTab != PrimaryTab.Library) {
                                store.selectTab(PrimaryTab.Library)
                            }
                        }
                    )
                }

                item(key = "quick_destinations") {
                    val quickItems = buildList<@Composable () -> Unit> {
                        state.folders.take(4).forEach { folder ->
                            add {
                                M3JumpResultRow(
                                    icon = Icons.Rounded.Folder,
                                    title = folder.name,
                                    subtitle = "文件夹  ${folder.assetCount} 项",
                                    onClick = { onJumpToFolder(folder.id) }
                                )
                            }
                        }
                        state.boards.take(2).forEach { board ->
                            add {
                                M3JumpResultRow(
                                    icon = Icons.Rounded.Dashboard,
                                    title = board.title,
                                    subtitle = "情绪板  ${board.itemCount} 个元素",
                                    onClick = { onOpenBoard(board.id) }
                                )
                            }
                        }
                        add {
                            M3JumpResultRow(
                                icon = Icons.Rounded.Explore,
                                title = "Pinterest 无限空间",
                                subtitle = "全向 2D 画布探索与批量入库",
                                onClick = onOpenPinterest
                            )
                        }
                    }
                    M3SegmentedCardGroup(
                        title = "快捷直达",
                        items = quickItems
                    )
                }
            }
        }
    }
}

/**
 * Gallery Browse Scope, View & Visual Filter BottomSheet (`Tune` icon in Gallery Top Bar):
 * Provides instant thumb-zone access to Browse Scope (All / Recent / Untagged / Trash / Folders /
 * Recent 2-Folder Bounce), Masonry vs Compact List, Column Density, Sort Order,
 * Studio Color Swatches + Tolerance, Media Kinds, Aspect Shapes, and Rating without opening the keyboard.
 */
@Composable
private fun M3ViewAndVisualFilterSheet(
    state: CharkleUiState,
    store: CharkleAppStore,
    onOpenFullBrowseTab: () -> Unit,
    onDone: () -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    val isExpanded = LocalConfiguration.current.screenWidthDp >= 600
    val minCols = if (isExpanded) 2 else 1
    val maxCols = if (isExpanded) 7 else 5
    val activeCols = state.columnCount.coerceIn(minCols, maxCols)
    val criteria = state.criteria

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .navigationBarsPadding()
            .padding(horizontal = 18.dp)
            .padding(bottom = 28.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text(
                text = "视图与筛选",
                style = MaterialTheme.typography.titleMedium,
                color = scheme.onSurface
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (criteria.hasVisualFilters || criteria.searchQuery.isNotBlank()) {
                    FluentButton(
                        onClick = { store.clearAllFilters() },
                        variant = FluentButtonVariant.Subtle,
                        size = FluentButtonSize.Xs
                    ) {
                        Text("重置筛选", style = MaterialTheme.typography.labelMedium)
                    }
                }
                FluentButton(
                    onClick = onDone,
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Xs
                ) {
                    Text("完成", style = MaterialTheme.typography.labelMedium)
                }
            }
        }

        // 1. Browse Scope Switcher (Quick Scopes + Folders + Recent Bounce + Manage Directory)
        BrowseScopeSection(
            state = state,
            store = store,
            onOpenFullBrowseTab = onOpenFullBrowseTab
        )

        // 2. Layout Mode, Column Density & Sort Order
        FluentSectionCard(title = "画廊布局与排序") {
            Column(
                modifier = Modifier.padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp)
            ) {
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
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Text(
                            text = "列数  $activeCols 列",
                            style = MaterialTheme.typography.labelLarge,
                            color = scheme.onSurface,
                            modifier = Modifier.widthIn(min = 68.dp)
                        )
                        FluentIconButton(
                            icon = Icons.Rounded.Remove,
                            contentDescription = "减少列数",
                            enabled = activeCols > minCols,
                            variant = FluentButtonVariant.Standard,
                            onClick = { store.setColumnCount(activeCols - 1) },
                            buttonSize = 34.dp
                        )
                        Slider(
                            value = activeCols.toFloat(),
                            onValueChange = { store.setColumnCount(it.roundToInt()) },
                            valueRange = minCols.toFloat()..maxCols.toFloat(),
                            steps = (maxCols - minCols - 1).coerceAtLeast(0),
                            modifier = Modifier.weight(1f)
                        )
                        FluentIconButton(
                            icon = Icons.Rounded.Add,
                            contentDescription = "增加列数",
                            enabled = activeCols < maxCols,
                            variant = FluentButtonVariant.Standard,
                            onClick = { store.setColumnCount(activeCols + 1) },
                            buttonSize = 34.dp
                        )
                    }
                }

                FluentHairlineDivider()

                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    SORT_OPTIONS.forEach { (key, label) ->
                        FluentFilterChip(
                            label = label,
                            selected = criteria.sortBy == key,
                            onClick = { store.setSortOrder(key) }
                        )
                    }
                }
            }
        }

        // 3. Studio Color Swatches & Tolerance
        StudioColorPickerSection(state = state, store = store)

        // 4. Media Kinds, Aspect Shapes, Rating & Offline
        FluentSectionCard(title = "类型、画幅与评分") {
            Column(
                modifier = Modifier.padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    FluentFilterChip(
                        label = "图片",
                        selected = "image" in criteria.kinds,
                        leadingIcon = Icons.Rounded.Image,
                        onClick = { store.toggleMediaKindFilter("image") }
                    )
                    FluentFilterChip(
                        label = "动图",
                        selected = "animatedImage" in criteria.kinds,
                        leadingIcon = Icons.Rounded.GifBox,
                        onClick = { store.toggleMediaKindFilter("animatedImage") }
                    )
                    FluentFilterChip(
                        label = "视频",
                        selected = "video" in criteria.kinds,
                        leadingIcon = Icons.Rounded.Videocam,
                        onClick = { store.toggleMediaKindFilter("video") }
                    )
                    FluentFilterChip(
                        label = "文档",
                        selected = "document" in criteria.kinds,
                        leadingIcon = Icons.Rounded.Description,
                        onClick = { store.toggleMediaKindFilter("document") }
                    )
                    FluentFilterChip(
                        label = "设计文件",
                        selected = "designFile" in criteria.kinds,
                        leadingIcon = Icons.Rounded.Brush,
                        onClick = { store.toggleMediaKindFilter("designFile") }
                    )
                    FluentFilterChip(
                        label = "音频",
                        selected = "audio" in criteria.kinds,
                        leadingIcon = Icons.Rounded.AudioFile,
                        onClick = { store.toggleMediaKindFilter("audio") }
                    )
                    FluentFilterChip(
                        label = "3D 模型",
                        selected = "model3D" in criteria.kinds,
                        leadingIcon = Icons.Rounded.ViewInAr,
                        onClick = { store.toggleMediaKindFilter("model3D") }
                    )
                    FluentFilterChip(
                        label = "网页",
                        selected = "webBookmark" in criteria.kinds,
                        leadingIcon = Icons.Rounded.Language,
                        onClick = { store.toggleMediaKindFilter("webBookmark") }
                    )
                    FluentFilterChip(
                        label = "仅离线",
                        selected = criteria.onlyPinnedOffline,
                        leadingIcon = Icons.Rounded.PushPin,
                        onClick = { store.toggleOnlyPinnedOfflineFilter() }
                    )
                }

                FluentHairlineDivider()

                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    listOf("landscape" to "横构图", "portrait" to "竖构图", "square" to "方构图").forEach { (key, label) ->
                        FluentFilterChip(
                            label = label,
                            selected = criteria.shape == key,
                            onClick = { store.setAspectShapeFilter(if (criteria.shape == key) null else key) }
                        )
                    }
                }

                FluentHairlineDivider()

                FluentSegmentedControl(
                    options = listOf(0, 3, 4, 5).map { stars ->
                        FluentSegmentOption(
                            label = if (stars == 0) "评分不限" else "$stars 星+",
                            icon = if (stars == 0) null else Icons.Rounded.Star
                        )
                    },
                    selectedIndex = listOf(0, 3, 4, 5).indexOf(criteria.minRating).coerceAtLeast(0),
                    onSelect = { idx ->
                        store.setMinRatingFilter(listOf(0, 3, 4, 5)[idx])
                    },
                    modifier = Modifier.fillMaxWidth()
                )
            }
        }
    }
}

private const val MAX_COLLAPSED_SCOPE_FOLDERS = 5

@Composable
private fun BrowseScopeSection(
    state: CharkleUiState,
    store: CharkleAppStore,
    onOpenFullBrowseTab: () -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    var foldersExpanded by remember { mutableStateOf(false) }

    val sortedFolders = remember(state.folders) {
        state.folders.sortedWith(compareBy<FolderDto> { it.sortOrder }.thenBy { it.name.lowercase() })
    }
    val activeFolderId = (state.scope as? LibraryScope.Folder)?.folderId
    val visibleFolders = remember(sortedFolders, activeFolderId, foldersExpanded) {
        if (foldersExpanded || sortedFolders.size <= MAX_COLLAPSED_SCOPE_FOLDERS) {
            sortedFolders
        } else {
            val head = sortedFolders.take(MAX_COLLAPSED_SCOPE_FOLDERS)
            val activeFolder = activeFolderId?.let { id ->
                sortedFolders.firstOrNull { it.id.equals(id, ignoreCase = true) }
            }
            if (activeFolder != null && head.none { it.id.equals(activeFolder.id, ignoreCase = true) }) {
                head.dropLast(1) + activeFolder
            } else {
                head
            }
        }
    }
    val canBounceRecentFolders = remember(state.recentFolderIds, state.folders, state.scope) {
        state.recentFolderIds.size >= 2 && resolveRecentFolderBounceTarget(
            history = state.recentFolderIds,
            currentFolderId = activeFolderId,
            validFolderIds = state.folders.map { it.id }.toSet()
        ) != null
    }
    val isCustomSubScope = state.scope is LibraryScope.SmartFolder ||
        state.scope is LibraryScope.Tag ||
        state.scope == LibraryScope.Inbox

    FluentSectionCard(
        title = "浏览范围",
        caption = state.currentScopeTitle,
        action = {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                if (canBounceRecentFolders) {
                    FluentButton(
                        onClick = { store.toggleRecentTwoFolders() },
                        variant = FluentButtonVariant.Subtle,
                        size = FluentButtonSize.Xs
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.SwapHoriz,
                            contentDescription = "切换最近两个文件夹",
                            modifier = Modifier.size(15.dp)
                        )
                        Text("最近切换", style = MaterialTheme.typography.labelMedium)
                    }
                }
                FluentButton(
                    onClick = onOpenFullBrowseTab,
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Xs
                ) {
                    Text("管理目录", style = MaterialTheme.typography.labelMedium)
                }
            }
        }
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                FluentFilterChip(
                    label = "全部素材",
                    selected = state.scope == LibraryScope.AllItems,
                    onClick = { store.selectScope(LibraryScope.AllItems) }
                )
                FluentFilterChip(
                    label = "最近浏览",
                    selected = state.scope == LibraryScope.Recent,
                    onClick = { store.selectScope(LibraryScope.Recent) }
                )
                FluentFilterChip(
                    label = "未打标签",
                    selected = state.scope == LibraryScope.Untagged,
                    onClick = { store.selectScope(LibraryScope.Untagged) }
                )
                FluentFilterChip(
                    label = "回收站",
                    selected = state.scope == LibraryScope.Trash,
                    onClick = { store.selectScope(LibraryScope.Trash) }
                )
                if (isCustomSubScope) {
                    FluentFilterChip(
                        label = state.currentScopeTitle,
                        selected = true,
                        onClick = { store.selectScope(LibraryScope.AllItems) }
                    )
                }
            }

            if (sortedFolders.isNotEmpty()) {
                FluentHairlineDivider()

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text(
                        text = "文件夹",
                        style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                        color = scheme.onSurfaceVariant
                    )
                    Text(
                        text = "${sortedFolders.size} 个",
                        style = MaterialTheme.typography.labelSmall,
                        color = scheme.onSurfaceVariant
                    )
                }

                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    visibleFolders.forEach { folder ->
                        val active = activeFolderId.equals(folder.id, ignoreCase = true)
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(M3Radii.SmallShape)
                                .background(
                                    if (active) scheme.secondaryContainer.copy(alpha = 0.6f)
                                    else Color.Transparent
                                )
                                .clickable { store.selectScope(LibraryScope.Folder(folder.id)) }
                                .padding(horizontal = 10.dp, vertical = 9.dp)
                        ) {
                            CharkleDuotoneIcon(
                                name = "folder",
                                contentDescription = null,
                                active = active,
                                customHex = folder.colorHex,
                                modifier = Modifier.size(18.dp)
                            )
                            Text(
                                text = folder.name,
                                style = MaterialTheme.typography.bodyMedium.copy(
                                    fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal
                                ),
                                color = if (active) scheme.onSecondaryContainer else scheme.onSurface,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f)
                            )
                            if (folder.assetCount > 0) {
                                Text(
                                    text = folder.assetCount.toString(),
                                    style = MaterialTheme.typography.labelMedium,
                                    color = if (active) scheme.onSecondaryContainer else scheme.onSurfaceVariant
                                )
                            }
                            if (active) {
                                Icon(
                                    imageVector = Icons.Rounded.Check,
                                    contentDescription = "已选中",
                                    tint = scheme.primary,
                                    modifier = Modifier.size(16.dp)
                                )
                            }
                        }
                    }
                }

                if (sortedFolders.size > MAX_COLLAPSED_SCOPE_FOLDERS) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.Center,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(M3Radii.SmallShape)
                            .clickable { foldersExpanded = !foldersExpanded }
                            .padding(vertical = 6.dp)
                    ) {
                        Text(
                            text = if (foldersExpanded) "收起文件夹列表" else "展开全部 ${sortedFolders.size} 个文件夹",
                            style = MaterialTheme.typography.labelMedium,
                            color = scheme.primary
                        )
                        Spacer(Modifier.width(4.dp))
                        Icon(
                            imageVector = if (foldersExpanded) {
                                Icons.Rounded.KeyboardArrowUp
                            } else {
                                Icons.Rounded.KeyboardArrowDown
                            },
                            contentDescription = null,
                            tint = scheme.primary,
                            modifier = Modifier.size(16.dp)
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun StudioColorPickerSection(
    state: CharkleUiState,
    store: CharkleAppStore,
    onColorApplied: () -> Unit = {}
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val keyboardController = LocalSoftwareKeyboardController.current
    val criteria = state.criteria

    var hexDraft by remember { mutableStateOf(criteria.selectedColorHex.orEmpty()) }
    var hexSubmitError by remember { mutableStateOf<String?>(null) }
    var sliderTolerance by remember { mutableFloatStateOf(criteria.colorTolerance.toFloat()) }
    var isDraggingTolerance by remember { mutableStateOf(false) }

    val hexValidation = remember(hexDraft) { validateHexDraft(hexDraft) }

    LaunchedEffect(criteria.selectedColorHex) {
        val external = criteria.selectedColorHex
        val currentNormalized = (validateHexDraft(hexDraft) as? HexDraftValidation.Valid)?.normalizedSixHex
        if (external == null) {
            if (currentNormalized != null) {
                hexDraft = ""
                hexSubmitError = null
            }
        } else if (!external.equals(currentNormalized, ignoreCase = true)) {
            hexDraft = external.uppercase()
            hexSubmitError = null
        }
    }

    LaunchedEffect(hexDraft) {
        val v = validateHexDraft(hexDraft)
        if (v is HexDraftValidation.Valid && v.isShortForm) {
            delay(260)
            if (!criteria.selectedColorHex.equals(v.normalizedSixHex, ignoreCase = true)) {
                store.setColorFilter(v.normalizedSixHex)
                onColorApplied()
            }
        }
    }

    LaunchedEffect(criteria.colorTolerance) {
        if (!isDraggingTolerance) sliderTolerance = criteria.colorTolerance.toFloat()
    }

    LaunchedEffect(sliderTolerance, isDraggingTolerance) {
        if (isDraggingTolerance) {
            delay(130)
            if (abs(sliderTolerance.toDouble() - criteria.colorTolerance) >= 0.5) {
                store.setColorTolerance(sliderTolerance.toDouble())
            }
        }
    }

    val toleranceLabel = when {
        sliderTolerance <= 20f -> "精确"
        sliderTolerance <= 34f -> "适中"
        else -> "宽泛"
    }

    FluentSectionCard(title = "主色调筛选", caption = "10 枚工作室校准色板与自定义 HEX") {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            CharklePaletteTokens.filterSwatches.chunked(5).forEach { rowHexes ->
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    rowHexes.forEach { hex ->
                        val selected = criteria.selectedColorHex.equals(hex, ignoreCase = true)
                        val swatchColor = parseHexColor(hex) ?: c.accent
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(42.dp)
                                .clip(CircleShape)
                                .background(swatchColor, CircleShape)
                                .border(
                                    width = if (selected) 2.5.dp else 1.dp,
                                    color = if (selected) scheme.primary else scheme.outlineVariant,
                                    shape = CircleShape
                                )
                                .clickable {
                                    hexSubmitError = null
                                    store.toggleColorFilter(hex)
                                    onColorApplied()
                                }
                        ) {
                            if (selected) {
                                Icon(
                                    imageVector = Icons.Rounded.Check,
                                    contentDescription = "已选中",
                                    tint = if (swatchColor.luminance() > 0.55f) Color(0xFF18191C) else Color.White,
                                    modifier = Modifier.size(18.dp)
                                )
                            }
                        }
                    }
                }
            }

            val previewHex = (hexValidation as? HexDraftValidation.Valid)?.normalizedSixHex
                ?: criteria.selectedColorHex
            val previewColor = parseHexColor(previewHex)
            val errorText = (hexValidation as? HexDraftValidation.Invalid)?.message ?: hexSubmitError
            val supportingLabel = when {
                errorText != null -> errorText
                hexValidation is HexDraftValidation.Incomplete -> "请输入 3 位或 6 位十六进制色值，如 #F6A 或 #BA6B55"
                hexValidation is HexDraftValidation.Valid && hexValidation.isShortForm ->
                    "已自动展开为 ${hexValidation.normalizedSixHex}"
                else -> null
            }

            FluentTextField(
                value = hexDraft,
                onValueChange = { raw ->
                    val filtered = raw.replace("\n", "").uppercase()
                    hexDraft = filtered
                    hexSubmitError = null
                    when (val parsed = validateHexDraft(filtered)) {
                        HexDraftValidation.Empty -> {
                            if (criteria.selectedColorHex != null) store.setColorFilter(null)
                        }
                        is HexDraftValidation.Valid -> {
                            if (!parsed.isShortForm) {
                                store.setColorFilter(parsed.normalizedSixHex)
                                onColorApplied()
                            }
                        }
                        else -> Unit
                    }
                },
                placeholder = "自定义色值，如 #BA6B55",
                leadingContent = {
                    if (previewColor != null) {
                        Box(
                            modifier = Modifier
                                .size(18.dp)
                                .clip(CircleShape)
                                .background(previewColor)
                                .border(1.dp, scheme.outlineVariant, CircleShape)
                        )
                    } else {
                        Icon(Icons.Rounded.Palette, contentDescription = null, tint = scheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
                    }
                },
                trailingContent = if (hexDraft.isNotEmpty() || criteria.selectedColorHex != null) {
                    {
                        FluentIconButton(
                            icon = Icons.Rounded.Clear,
                            contentDescription = "清除色值",
                            onClick = {
                                hexDraft = ""
                                hexSubmitError = null
                                store.setColorFilter(null)
                            },
                            iconSize = 16.dp,
                            buttonSize = 28.dp
                        )
                    }
                } else {
                    null
                },
                isError = errorText != null,
                supportingText = supportingLabel,
                textStyle = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(
                    onDone = {
                        when (val parsed = validateHexDraft(hexDraft)) {
                            is HexDraftValidation.Valid -> {
                                hexDraft = parsed.normalizedSixHex
                                hexSubmitError = null
                                store.setColorFilter(parsed.normalizedSixHex)
                                onColorApplied()
                                keyboardController?.hide()
                            }
                            HexDraftValidation.Empty -> {
                                store.setColorFilter(null)
                                keyboardController?.hide()
                            }
                            HexDraftValidation.Incomplete -> {
                                hexSubmitError = "色值位数不完整，请输入 3 位或 6 位（如 #F6A 或 #BA6B55）"
                            }
                            is HexDraftValidation.Invalid -> {
                                hexSubmitError = parsed.message
                            }
                        }
                    }
                )
            )

            if (criteria.selectedColorHex != null) {
                val activeHex = criteria.selectedColorHex.uppercase()
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = "色差范围  $activeHex",
                            style = MaterialTheme.typography.labelMedium.copy(fontFamily = FontFamily.Monospace),
                            color = scheme.onSurface
                        )
                        Text(
                            text = "$toleranceLabel ${sliderTolerance.roundToInt()}  命中 ${state.assets.size}",
                            style = MaterialTheme.typography.labelMedium,
                            color = scheme.primary
                        )
                    }
                    Slider(
                        value = sliderTolerance,
                        onValueChange = { next ->
                            isDraggingTolerance = true
                            sliderTolerance = next
                        },
                        onValueChangeFinished = {
                            isDraggingTolerance = false
                            store.setColorTolerance(sliderTolerance.toDouble())
                        },
                        valueRange = 10f..55f,
                        colors = SliderDefaults.colors(
                            thumbColor = scheme.primary,
                            activeTrackColor = scheme.primary,
                            inactiveTrackColor = scheme.surfaceContainerHighest
                        )
                    )
                }
            }
        }
    }
}

@Composable
private fun M3QuickJumpMatchItem(
    match: QuickJumpMatchDto,
    state: CharkleUiState,
    store: CharkleAppStore,
    coroutineScope: kotlinx.coroutines.CoroutineScope,
    onJumpToFolder: (String) -> Unit,
    onJumpToTag: (String) -> Unit,
    onOpenBoard: (String) -> Unit,
    onOpenAsset: (AssetDto) -> Unit
) {
    val icon = when (match.kind) {
        "folder" -> Icons.Rounded.Folder
        "tag" -> Icons.Rounded.Tag
        "moodboard" -> Icons.Rounded.Dashboard
        else -> Icons.Rounded.Image
    }
    M3JumpResultRow(
        icon = icon,
        title = match.title,
        subtitle = match.subtitle,
        onClick = {
            when (match.kind) {
                "folder" -> match.targetUuid?.let(onJumpToFolder)
                "tag" -> {
                    val tagName = match.tagName ?: match.title.removePrefix("#")
                    onJumpToTag(tagName)
                }
                "moodboard" -> match.targetUuid?.let(onOpenBoard)
                "asset" -> {
                    val targetId = match.targetUuid
                    if (targetId != null) {
                        coroutineScope.launch {
                            val asset = state.assets.firstOrNull { it.id == targetId }
                                ?: store.repository.fetchAsset(targetId)
                            if (asset != null) {
                                onOpenAsset(asset)
                            }
                        }
                    }
                }
            }
        }
    )
}

@Composable
private fun M3JumpResultRow(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    title: String,
    subtitle: String,
    onClick: () -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 12.dp)
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(36.dp)
                .clip(CircleShape)
                .background(scheme.surfaceContainerHigh)
        ) {
            Icon(icon, contentDescription = null, tint = scheme.primary, modifier = Modifier.size(18.dp))
        }
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.Medium),
                color = scheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            if (subtitle.isNotBlank()) {
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = scheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
        Icon(
            imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
            contentDescription = null,
            tint = scheme.onSurfaceVariant,
            modifier = Modifier.size(18.dp)
        )
    }
}
