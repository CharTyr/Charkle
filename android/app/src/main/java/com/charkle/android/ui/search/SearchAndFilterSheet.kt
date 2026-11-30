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
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Clear
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Dashboard
import androidx.compose.material.icons.rounded.Explore
import androidx.compose.material.icons.rounded.FilterList
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.Image
import androidx.compose.material.icons.rounded.Language
import androidx.compose.material.icons.rounded.Palette
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.Tag
import androidx.compose.material.icons.rounded.Videocam
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import coil3.compose.AsyncImage
import com.charkle.android.core.AssetDto
import com.charkle.android.core.QuickJumpMatchDto
import com.charkle.android.core.SemanticSearchReportDto
import com.charkle.android.designsystem.CharklePaletteTokens
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentCardDivider
import com.charkle.android.designsystem.FluentFilterChip
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentIconButton
import com.charkle.android.designsystem.FluentRadii
import com.charkle.android.designsystem.FluentSectionCard
import com.charkle.android.designsystem.FluentSegmentOption
import com.charkle.android.designsystem.FluentSegmentedControl
import com.charkle.android.designsystem.FluentSpinner
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.fluentCardBorder
import com.charkle.android.designsystem.fluentFlyoutBorder
import com.charkle.android.designsystem.parseHexColor
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt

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
 * Windows `JumpAnywhereModal.tsx` 0ms Instant Command Palette for Android.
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
    val c = LocalCharkleFluentColors.current
    val coroutineScope = rememberCoroutineScope()
    var query by remember { mutableStateOf("") }
    var isSearching by remember { mutableStateOf(false) }
    var matches by remember { mutableStateOf<List<QuickJumpMatchDto>>(emptyList()) }
    var attempted by remember { mutableStateOf(false) }

    LaunchedEffect(query) {
        val trimmed = query.trim()
        if (trimmed.isNotEmpty()) {
            isSearching = true
            delay(90)
            matches = store.runQuickJump(trimmed)
            attempted = true
            isSearching = false
        } else {
            isSearching = false
            matches = emptyList()
            attempted = false
        }
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Surface(
            shape = FluentRadii.DialogShape,
            color = c.elevatedSurface,
            contentColor = c.textPrimary,
            shadowElevation = 16.dp,
            modifier = Modifier
                .fillMaxWidth(0.92f)
                .widthIn(max = 520.dp)
                .fluentFlyoutBorder(FluentRadii.DialogShape)
        ) {
            Column(modifier = Modifier.fillMaxWidth()) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 12.dp)
                ) {
                    Icon(Icons.Rounded.Bolt, contentDescription = null, tint = c.accent, modifier = Modifier.size(18.dp))
                    FluentTextField(
                        value = query,
                        onValueChange = { query = it },
                        placeholder = "跳转到文件夹、标签、情绪板或素材…",
                        trailingContent = if (query.isNotEmpty()) {
                            {
                                FluentIconButton(
                                    icon = Icons.Rounded.Clear,
                                    contentDescription = "清空",
                                    onClick = { query = "" },
                                    iconSize = 14.dp,
                                    buttonSize = 22.dp
                                )
                            }
                        } else {
                            null
                        },
                        modifier = Modifier.weight(1f)
                    )
                    FluentIconButton(
                        icon = Icons.Rounded.Close,
                        contentDescription = "关闭",
                        onClick = onDismiss,
                        buttonSize = 32.dp
                    )
                }

                FluentHairlineDivider()

                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 380.dp)
                        .verticalScroll(rememberScrollState())
                        .padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    when {
                        query.isBlank() -> {
                            Text("快捷入口", style = MaterialTheme.typography.labelMedium, color = c.textSecondary)
                            state.folders.take(5).forEach { folder ->
                                JumpResultRow(
                                    icon = Icons.Rounded.Folder,
                                    title = folder.name,
                                    subtitle = "文件夹  ${folder.assetCount} 项",
                                    onClick = {
                                        onDismiss()
                                        onJumpToFolder(folder.id)
                                    }
                                )
                            }
                            state.boards.take(3).forEach { board ->
                                JumpResultRow(
                                    icon = Icons.Rounded.Dashboard,
                                    title = board.title,
                                    subtitle = "情绪板  ${board.itemCount} 个元素",
                                    onClick = {
                                        onDismiss()
                                        onOpenBoard(board.id)
                                    }
                                )
                            }
                            JumpResultRow(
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
                                    .padding(vertical = 24.dp),
                                horizontalArrangement = Arrangement.Center,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                FluentSpinner(size = 20.dp)
                                Spacer(Modifier.width(10.dp))
                                Text("正在匹配…", style = MaterialTheme.typography.bodySmall, color = c.textSecondary)
                            }
                        }
                        matches.isEmpty() && attempted -> {
                            Text(
                                text = "未找到匹配的目录、标签或素材",
                                style = MaterialTheme.typography.bodySmall,
                                color = c.textSecondary,
                                modifier = Modifier.padding(vertical = 20.dp, horizontal = 8.dp)
                            )
                        }
                        else -> {
                            matches.forEach { m ->
                                val icon = when (m.kind) {
                                    "folder" -> Icons.Rounded.Folder
                                    "tag" -> Icons.Rounded.Tag
                                    "moodboard" -> Icons.Rounded.Dashboard
                                    else -> Icons.Rounded.Image
                                }
                                JumpResultRow(
                                    icon = icon,
                                    title = m.title,
                                    subtitle = m.subtitle,
                                    onClick = {
                                        when (m.kind) {
                                            "folder" -> m.targetUuid?.let {
                                                onDismiss()
                                                onJumpToFolder(it)
                                            }
                                            "tag" -> {
                                                val tagName = m.tagName ?: m.title.removePrefix("#")
                                                onDismiss()
                                                onJumpToTag(tagName)
                                            }
                                            "moodboard" -> m.targetUuid?.let {
                                                onDismiss()
                                                onOpenBoard(it)
                                            }
                                            "asset" -> {
                                                val targetId = m.targetUuid
                                                if (targetId != null) {
                                                    coroutineScope.launch {
                                                        val asset = state.assets.firstOrNull { it.id == targetId }
                                                            ?: store.repository.fetchAsset(targetId)
                                                        if (asset != null) {
                                                            onDismiss()
                                                            onOpenAsset(asset)
                                                        }
                                                    }
                                                }
                                            }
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
}

@Composable
private fun JumpResultRow(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    title: String,
    subtitle: String,
    onClick: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(FluentRadii.ControlShape)
            .background(c.subtleHover.copy(alpha = 0.55f), FluentRadii.ControlShape)
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 9.dp)
    ) {
        Icon(icon, contentDescription = null, tint = c.accent, modifier = Modifier.size(17.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                color = c.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            if (subtitle.isNotBlank()) {
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = c.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
        Icon(
            imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
            contentDescription = null,
            tint = c.textTertiary,
            modifier = Modifier.size(16.dp)
        )
    }
}

/**
 * Windows Fluent 2 Advanced Visual Filter, Studio Color Picker, Local Semantic Search & Quick Jump Sheet.
 */
@Composable
fun SearchAndFilterSheetContent(
    state: CharkleUiState,
    store: CharkleAppStore,
    onJumpToFolder: (String) -> Unit,
    onJumpToTag: (String) -> Unit,
    onOpenAsset: (AssetDto) -> Unit,
    onOpenPinterest: () -> Unit,
    onDone: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val coroutineScope = rememberCoroutineScope()
    val keyboardController = LocalSoftwareKeyboardController.current

    var mode by remember { mutableIntStateOf(0) } // 0: Filter/Color, 1: Semantic, 2: Quick Jump
    var hexDraft by remember { mutableStateOf(state.criteria.selectedColorHex.orEmpty()) }
    var hexSubmitError by remember { mutableStateOf<String?>(null) }

    var sliderTolerance by remember { mutableFloatStateOf(state.criteria.colorTolerance.toFloat()) }
    var isDraggingTolerance by remember { mutableStateOf(false) }

    var semanticQuery by remember { mutableStateOf("") }
    var isSearchingSemantic by remember { mutableStateOf(false) }
    var semanticReport by remember { mutableStateOf<SemanticSearchReportDto?>(null) }
    var semanticAttempted by remember { mutableStateOf(false) }

    var jumpQuery by remember { mutableStateOf("") }
    var isSearchingJump by remember { mutableStateOf(false) }
    var jumpMatches by remember { mutableStateOf<List<QuickJumpMatchDto>>(emptyList()) }
    var jumpAttempted by remember { mutableStateOf(false) }

    val criteria = state.criteria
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
        else -> "宽松"
    }

    LaunchedEffect(semanticQuery, mode) {
        val trimmed = semanticQuery.trim()
        if (mode == 1 && trimmed.isNotEmpty()) {
            isSearchingSemantic = true
            delay(180)
            semanticReport = store.runLocalSemanticSearch(trimmed)
            semanticAttempted = true
            isSearchingSemantic = false
        } else if (trimmed.isEmpty()) {
            isSearchingSemantic = false
            semanticReport = null
            semanticAttempted = false
        }
    }

    LaunchedEffect(jumpQuery, mode) {
        val trimmed = jumpQuery.trim()
        if (mode == 2 && trimmed.isNotEmpty()) {
            isSearchingJump = true
            delay(110)
            jumpMatches = store.runQuickJump(trimmed)
            jumpAttempted = true
            isSearchingJump = false
        } else if (trimmed.isEmpty()) {
            isSearchingJump = false
            jumpMatches = emptyList()
            jumpAttempted = false
        }
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .navigationBarsPadding()
            .padding(horizontal = 18.dp)
            .padding(bottom = 28.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text(
                text = "高级筛选与语义检索",
                style = MaterialTheme.typography.titleMedium,
                color = c.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                if (criteria.hasVisualFilters || criteria.searchQuery.isNotBlank()) {
                    FluentButton(
                        onClick = {
                            hexDraft = ""
                            hexSubmitError = null
                            store.clearAllFilters()
                        },
                        variant = FluentButtonVariant.Subtle,
                        size = FluentButtonSize.Xs
                    ) { Text("重置", style = MaterialTheme.typography.labelMedium) }
                }
                FluentButton(
                    onClick = onDone,
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Xs
                ) { Text("完成", style = MaterialTheme.typography.labelMedium) }
            }
        }

        FluentSegmentedControl(
            options = listOf(
                FluentSegmentOption("筛色", Icons.Rounded.FilterList),
                FluentSegmentOption("语义", Icons.Rounded.AutoAwesome),
                FluentSegmentOption("跳转", Icons.Rounded.Bolt),
                FluentSegmentOption("空间", Icons.Rounded.Explore)
            ),
            selectedIndex = mode,
            onSelect = { idx ->
                if (idx == 3) {
                    onDone()
                    onOpenPinterest()
                } else {
                    mode = idx
                }
            },
            modifier = Modifier.fillMaxWidth()
        )

        when (mode) {
            0 -> {
                FluentTextField(
                    value = criteria.searchQuery,
                    onValueChange = { store.setSearchQuery(it) },
                    placeholder = "关键词、中文拼音、标签或备注…",
                    leadingContent = {
                        Icon(Icons.Rounded.Search, contentDescription = null, tint = c.textSecondary, modifier = Modifier.size(16.dp))
                    },
                    trailingContent = if (criteria.searchQuery.isNotEmpty()) {
                        {
                            FluentIconButton(
                                icon = Icons.Rounded.Clear,
                                contentDescription = "清空关键词",
                                onClick = { store.setSearchQuery("") },
                                iconSize = 14.dp,
                                buttonSize = 22.dp
                            )
                        }
                    } else {
                        null
                    }
                )

                FluentSectionCard(title = "主色调筛选", caption = "10 枚工作室色板与自定义 HEX") {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        CharklePaletteTokens.filterSwatches.chunked(5).forEach { rowHexes ->
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween
                            ) {
                                rowHexes.forEach { hex ->
                                    val selected = criteria.selectedColorHex.equals(hex, ignoreCase = true)
                                    val swatchColor = parseHexColor(hex) ?: c.accent
                                    val shape = RoundedCornerShape(6.dp)
                                    Box(
                                        contentAlignment = Alignment.Center,
                                        modifier = Modifier
                                            .size(38.dp)
                                            .clip(shape)
                                            .background(swatchColor, shape)
                                            .border(
                                                width = if (selected) 2.dp else 1.dp,
                                                color = if (selected) c.accent else c.strokeCard,
                                                shape = shape
                                            )
                                            .clickable {
                                                hexSubmitError = null
                                                store.toggleColorFilter(hex)
                                            }
                                    ) {
                                        if (selected) {
                                            Icon(
                                                imageVector = Icons.Rounded.Check,
                                                contentDescription = "已选中",
                                                tint = if (swatchColor.luminance() > 0.55f) Color(0xFF18191C) else Color.White,
                                                modifier = Modifier.size(16.dp)
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }

                    FluentCardDivider()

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

                    Box(modifier = Modifier.padding(14.dp)) {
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
                                        if (!parsed.isShortForm) store.setColorFilter(parsed.normalizedSixHex)
                                    }
                                    else -> Unit
                                }
                            },
                            placeholder = "自定义色值，如 #BA6B55",
                            leadingContent = {
                                if (previewColor != null) {
                                    Box(
                                        modifier = Modifier
                                            .size(16.dp)
                                            .clip(RoundedCornerShape(4.dp))
                                            .background(previewColor)
                                            .border(1.dp, c.strokeCard, RoundedCornerShape(4.dp))
                                    )
                                } else {
                                    Icon(Icons.Rounded.Palette, contentDescription = null, tint = c.textSecondary, modifier = Modifier.size(16.dp))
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
                                        iconSize = 14.dp,
                                        buttonSize = 22.dp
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
                    }

                    if (criteria.selectedColorHex != null) {
                        val activeHex = criteria.selectedColorHex.uppercase()
                        FluentCardDivider()
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 14.dp, vertical = 12.dp),
                            verticalArrangement = Arrangement.spacedBy(4.dp)
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    text = "色差容差  $activeHex",
                                    style = MaterialTheme.typography.labelMedium.copy(fontFamily = FontFamily.Monospace),
                                    color = c.textPrimary
                                )
                                Text(
                                    text = "$toleranceLabel ${sliderTolerance.roundToInt()}  命中 ${state.assets.size}",
                                    style = MaterialTheme.typography.labelMedium,
                                    color = c.accent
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
                                    thumbColor = c.accent,
                                    activeTrackColor = c.accent,
                                    inactiveTrackColor = c.subtleSurface
                                )
                            )
                        }
                    }
                }

                FluentSectionCard(title = "素材类型与评分") {
                    Column(
                        modifier = Modifier.padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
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
                        }
                        FluentHairlineDivider()
                        FluentSegmentedControl(
                            options = listOf(0, 3, 4, 5).map { stars ->
                                FluentSegmentOption(
                                    label = if (stars == 0) "不限" else "$stars 星+",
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

            1 -> {
                FluentTextField(
                    value = semanticQuery,
                    onValueChange = { semanticQuery = it },
                    placeholder = "输入画面意象，如「暖色调建筑」「深绿极简界面」…",
                    leadingContent = {
                        Icon(Icons.Rounded.AutoAwesome, contentDescription = null, tint = c.accent, modifier = Modifier.size(16.dp))
                    },
                    trailingContent = if (semanticQuery.isNotEmpty()) {
                        {
                            FluentIconButton(
                                icon = Icons.Rounded.Clear,
                                contentDescription = "清空语义搜索",
                                onClick = { semanticQuery = "" },
                                iconSize = 14.dp,
                                buttonSize = 22.dp
                            )
                        }
                    } else {
                        null
                    }
                )

                when {
                    semanticQuery.isBlank() -> {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text(
                                text = "支持色感、构图与画面描述检索，试试：",
                                style = MaterialTheme.typography.bodySmall,
                                color = c.textSecondary
                            )
                            FlowRow(
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                listOf("暖色调建筑", "极简界面", "胶片人像", "高对比光影").forEach { suggestion ->
                                    FluentFilterChip(
                                        label = suggestion,
                                        selected = false,
                                        onClick = { semanticQuery = suggestion }
                                    )
                                }
                            }
                        }
                    }
                    isSearchingSemantic -> {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 24.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.Center
                        ) {
                            FluentSpinner(size = 20.dp)
                            Spacer(Modifier.width(10.dp))
                            Text("正在检索画面意象…", style = MaterialTheme.typography.bodySmall, color = c.textSecondary)
                        }
                    }
                    else -> {
                        val report = semanticReport
                        if (report == null && semanticAttempted) {
                            Text("暂未返回结果，请更换画面描述重试。", style = MaterialTheme.typography.bodySmall, color = c.textSecondary)
                        } else if (report != null) {
                            if (report.summary.isNotBlank()) {
                                Text(report.summary, style = MaterialTheme.typography.bodySmall, color = c.textSecondary)
                            }
                            if (report.hits.isEmpty()) {
                                Text("未找到匹配的视觉意象，请尝试更宽泛的描述。", style = MaterialTheme.typography.bodySmall, color = c.textSecondary)
                            } else {
                                val displayedHits = report.hits.take(15)
                                FluentSectionCard(title = "命中素材", caption = "${report.hits.size} 项") {
                                    displayedHits.forEachIndexed { idx, hit ->
                                        if (idx > 0) FluentCardDivider()
                                        val thumb = remember(hit.asset.id, state.mediaCacheRevision) {
                                            store.thumbnailFile(hit.asset.id)
                                        }
                                        Row(
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                                            modifier = Modifier
                                                .fillMaxWidth()
                                                .clickable {
                                                    onDone()
                                                    onOpenAsset(hit.asset)
                                                }
                                                .padding(horizontal = 12.dp, vertical = 9.dp)
                                        ) {
                                            Box(
                                                contentAlignment = Alignment.Center,
                                                modifier = Modifier
                                                    .size(42.dp)
                                                    .clip(RoundedCornerShape(6.dp))
                                                    .background(c.subtleSurface)
                                                    .fluentCardBorder(RoundedCornerShape(6.dp))
                                            ) {
                                                if (thumb != null) {
                                                    AsyncImage(
                                                        model = thumb,
                                                        contentDescription = hit.asset.title,
                                                        contentScale = ContentScale.Crop,
                                                        modifier = Modifier.matchParentSize()
                                                    )
                                                } else {
                                                    Icon(Icons.Rounded.Image, contentDescription = null, tint = c.textTertiary, modifier = Modifier.size(18.dp))
                                                }
                                            }
                                            Column(modifier = Modifier.weight(1f)) {
                                                Text(
                                                    text = hit.asset.title,
                                                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                                                    color = c.textPrimary,
                                                    maxLines = 1,
                                                    overflow = TextOverflow.Ellipsis
                                                )
                                                val detail = hit.reason.ifBlank { hit.sourceLabel }
                                                if (detail.isNotBlank()) {
                                                    Text(
                                                        text = detail,
                                                        style = MaterialTheme.typography.bodySmall,
                                                        color = c.textSecondary,
                                                        maxLines = 1,
                                                        overflow = TextOverflow.Ellipsis
                                                    )
                                                }
                                            }
                                            Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, contentDescription = null, tint = c.textTertiary, modifier = Modifier.size(16.dp))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            2 -> {
                FluentTextField(
                    value = jumpQuery,
                    onValueChange = { jumpQuery = it },
                    placeholder = "直达文件夹、标签、情绪板或素材…",
                    leadingContent = {
                        Icon(Icons.Rounded.Bolt, contentDescription = null, tint = c.accent, modifier = Modifier.size(16.dp))
                    },
                    trailingContent = if (jumpQuery.isNotEmpty()) {
                        {
                            FluentIconButton(
                                icon = Icons.Rounded.Clear,
                                contentDescription = "清空",
                                onClick = { jumpQuery = "" },
                                iconSize = 14.dp,
                                buttonSize = 22.dp
                            )
                        }
                    } else {
                        null
                    }
                )

                when {
                    isSearchingJump -> {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 20.dp),
                            horizontalArrangement = Arrangement.Center
                        ) { FluentSpinner(size = 20.dp) }
                    }
                    jumpMatches.isEmpty() && jumpAttempted -> {
                        Text("未找到匹配的目录、标签或素材", style = MaterialTheme.typography.bodySmall, color = c.textSecondary)
                    }
                    else -> {
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            jumpMatches.forEach { m ->
                                val icon = when (m.kind) {
                                    "folder" -> Icons.Rounded.Folder
                                    "tag" -> Icons.Rounded.Tag
                                    "moodboard" -> Icons.Rounded.Dashboard
                                    else -> Icons.Rounded.Image
                                }
                                JumpResultRow(
                                    icon = icon,
                                    title = m.title,
                                    subtitle = m.subtitle,
                                    onClick = {
                                        when (m.kind) {
                                            "folder" -> m.targetUuid?.let {
                                                onDone()
                                                onJumpToFolder(it)
                                            }
                                            "tag" -> {
                                                val tagName = m.tagName ?: m.title.removePrefix("#")
                                                onDone()
                                                onJumpToTag(tagName)
                                            }
                                            "asset" -> {
                                                val targetId = m.targetUuid
                                                if (targetId != null) {
                                                    coroutineScope.launch {
                                                        val asset = state.assets.firstOrNull { it.id == targetId }
                                                            ?: store.repository.fetchAsset(targetId)
                                                        if (asset != null) {
                                                            onDone()
                                                            onOpenAsset(asset)
                                                        }
                                                    }
                                                }
                                            }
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
}
