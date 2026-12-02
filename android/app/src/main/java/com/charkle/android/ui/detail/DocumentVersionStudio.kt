package com.charkle.android.ui.detail

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.CompareArrows
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.ArrowDropDown
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ChevronLeft
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.charkle.android.core.AssetDto
import com.charkle.android.core.DocumentBlockDto
import com.charkle.android.core.DocumentCommentDto
import com.charkle.android.core.DocumentComparisonReportDto
import com.charkle.android.core.DocumentDiffHunkDto
import com.charkle.android.core.DocumentInlineDiffTokenDto
import com.charkle.android.core.DocumentMergeDecisionDto
import com.charkle.android.core.SpreadsheetSheetDiffDto
import com.charkle.android.core.SpreadsheetSheetDto
import com.charkle.android.core.StructuredDocumentPayloadDto
import com.charkle.android.core.formatCompactSpecText
import com.charkle.android.core.isMarkdownDocument
import com.charkle.android.core.isPdfDocument
import com.charkle.android.core.isPresentationAsset
import com.charkle.android.core.previewMergedDocumentText
import com.charkle.android.core.resolveDocumentFormatVisual
import com.charkle.android.core.resolveMimeTypeForAsset
import com.charkle.android.core.sortedVersionStack
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentFilterChip
import com.charkle.android.designsystem.FluentIconButton
import com.charkle.android.designsystem.FluentSpinner
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.fluentCardBorder
import com.charkle.android.designsystem.rememberAssetPreviewFile
import com.charkle.android.store.AppToastTone
import com.charkle.android.store.CharkleAppStore
import kotlinx.coroutines.launch
import java.io.File
import kotlin.math.roundToInt

/**
 * Native Android Material 3 Document Version Studio aligned 1:1 with Windows `DocumentVersionStudio.tsx`:
 * - Single unified studio header (`阅读 | 对比 | 合并`, format pill, `vN ▾` switcher, external open, share, inspector)
 * - Pure neutral studio stage (`#F5F5F6` Light / `#141518` Dark) + crisp paper sheet (`#FFFFFF` / `#1C1D20`)
 * - Multi-format Reader (PDF native/text, XLSX/CSV multi-sheet table, PPTX slides, Markdown rendered/raw, DOCX/ODT/EPUB/TXT structured blocks + Word track changes & comments)
 * - Multi-modal Diff (Risk chips, Continuous Paper vs Lockstep 2-Column Split, PDF Red-Cyan Overlay & Split Curtain, Excel Primary-Key row/cell/formula diff)
 * - Scheme B 2-Way Merge (Base/Target template toggle, click-to-pick hunks, custom inline edit, protected complex locks, live merged preview, blank optional note, Save as vN+1)
 */
@Composable
fun DocumentVersionStudioStage(
    asset: AssetDto,
    siblings: List<AssetDto>,
    store: CharkleAppStore,
    initialMode: String = "read",
    initialBaseId: String? = null,
    initialTargetId: String? = null,
    onDismiss: () -> Unit,
    onSelectVersion: (AssetDto) -> Unit,
    onOpenInspector: () -> Unit,
    onShare: (AssetDto) -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val context = LocalContext.current
    val coroutineScope = rememberCoroutineScope()

    val orderedSiblings = remember(siblings, asset) {
        val list = if (siblings.isNotEmpty()) sortedVersionStack(siblings) else listOf(asset)
        if (list.any { it.id.equals(asset.id, ignoreCase = true) }) list else sortedVersionStack(list + asset)
    }
    val hasMultipleVersions = orderedSiblings.size > 1

    var studioMode by remember(asset.id, initialMode, initialBaseId, initialTargetId) {
        mutableStateOf(
            if (hasMultipleVersions && initialMode in setOf("read", "diff", "merge")) initialMode else "read"
        )
    }

    val defaultPair = remember(orderedSiblings, asset.id, initialBaseId, initialTargetId) {
        val target = initialTargetId?.let { tid ->
            orderedSiblings.firstOrNull { it.id.equals(tid, ignoreCase = true) }
        } ?: asset
        val targetIdx = orderedSiblings.indexOfFirst { it.id.equals(target.id, ignoreCase = true) }.coerceAtLeast(0)
        val base = initialBaseId?.let { bid ->
            orderedSiblings.firstOrNull { it.id.equals(bid, ignoreCase = true) }
        } ?: if (targetIdx > 0) {
            orderedSiblings[targetIdx - 1]
        } else {
            orderedSiblings.firstOrNull { !it.id.equals(target.id, ignoreCase = true) } ?: target
        }
        base.id to target.id
    }

    var diffBaseId by remember(defaultPair) { mutableStateOf(defaultPair.first) }
    var diffTargetId by remember(defaultPair) { mutableStateOf(defaultPair.second) }

    // Structured payload for active document reader
    var docPayload by remember(asset.id) { mutableStateOf<StructuredDocumentPayloadDto?>(null) }
    var docLoading by remember(asset.id) { mutableStateOf(true) }
    var docError by remember(asset.id) { mutableStateOf<String?>(null) }

    val originalFile = rememberAssetPreviewFile(
        store = store,
        assetId = asset.id,
        updatedAt = asset.updatedAt,
        upgradeToOriginal = true
    )

    LaunchedEffect(asset.id, asset.updatedAt) {
        docLoading = true
        docError = null
        runCatching { store.readStructuredDocument(asset.id) }
            .onSuccess {
                docPayload = it
                docLoading = false
            }
            .onFailure { err ->
                docError = err.message ?: "无法解析文档内容"
                docLoading = false
            }
    }

    // Comparison report for Diff & Merge modes
    var selectedDiffSheet by remember(diffBaseId, diffTargetId) { mutableStateOf<String?>(null) }
    var selectedDiffPkCol by remember(diffBaseId, diffTargetId) { mutableStateOf<Int?>(null) }
    var diffReport by remember(diffBaseId, diffTargetId) { mutableStateOf<DocumentComparisonReportDto?>(null) }
    var diffLoading by remember(diffBaseId, diffTargetId) { mutableStateOf(false) }
    var diffError by remember(diffBaseId, diffTargetId) { mutableStateOf<String?>(null) }

    LaunchedEffect(studioMode, diffBaseId, diffTargetId, selectedDiffSheet, selectedDiffPkCol) {
        if ((studioMode == "diff" || studioMode == "merge") &&
            hasMultipleVersions &&
            diffBaseId.isNotBlank() &&
            diffTargetId.isNotBlank()
        ) {
            diffLoading = true
            diffError = null
            runCatching {
                store.compareDocumentVersions(
                    baseAssetId = diffBaseId,
                    targetAssetId = diffTargetId,
                    sheetName = selectedDiffSheet,
                    primaryKeyCol = selectedDiffPkCol,
                    useOcrIfScanned = false
                )
            }.onSuccess { report ->
                diffReport = report
                diffLoading = false
            }.onFailure { err ->
                diffError = err.message ?: "版本对比失败"
                diffLoading = false
            }
        }
    }

    val formatVisual = remember(asset.id, asset.fileName, asset.mimeType, asset.richMetadata) {
        resolveDocumentFormatVisual(asset)
    }
    val stageBg = if (c.isDark) Color(0xFF141518) else Color(0xFFF5F5F6)
    val paperBg = if (c.isDark) Color(0xFF1C1D20) else Color(0xFFFFFFFF)
    val currentVerTag = asset.richMetadata?.versionStack?.displayVersionTag ?: "v1"
    var isPreparingExternalOpen by remember(asset.id) { mutableStateOf(false) }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(stageBg)
            .statusBarsPadding()
            .navigationBarsPadding()
    ) {
        // =====================================================================
        // 1. Unified Document Studio Header
        // =====================================================================
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .background(paperBg)
                .padding(horizontal = 8.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                IconButton(onClick = onDismiss, modifier = Modifier.size(36.dp)) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                        contentDescription = "返回",
                        tint = c.textPrimary,
                        modifier = Modifier.size(20.dp)
                    )
                }

                // Format Badge
                val badgeColor = Color(formatVisual.accentArgb)
                Surface(
                    shape = RoundedCornerShape(6.dp),
                    color = badgeColor.copy(alpha = if (c.isDark) 0.22f else 0.12f)
                ) {
                    Text(
                        text = formatVisual.ext,
                        style = MaterialTheme.typography.labelSmall.copy(
                            fontFamily = FontFamily.Monospace,
                            fontWeight = FontWeight.Bold
                        ),
                        color = badgeColor,
                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
                    )
                }

                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = asset.title,
                        style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                        color = c.textPrimary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    val spec = formatCompactSpecText(asset)
                    if (spec.isNotBlank()) {
                        Text(
                            text = spec,
                            style = MaterialTheme.typography.labelSmall,
                            color = c.textSecondary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }

                if (hasMultipleVersions && studioMode == "read") {
                    VersionDropdownPill(
                        label = currentVerTag,
                        siblings = orderedSiblings,
                        selectedId = asset.id,
                        onSelect = { targetId ->
                            orderedSiblings.firstOrNull { it.id.equals(targetId, ignoreCase = true) }
                                ?.let(onSelectVersion)
                        }
                    )
                }

                IconButton(
                    onClick = {
                        if (!isPreparingExternalOpen) {
                            coroutineScope.launch {
                                openAssetInExternalApp(
                                    context = context,
                                    store = store,
                                    asset = asset,
                                    onPreparingChanged = { isPreparingExternalOpen = it }
                                )
                            }
                        }
                    },
                    enabled = !isPreparingExternalOpen,
                    modifier = Modifier.size(34.dp)
                ) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.OpenInNew,
                        contentDescription = if (isPreparingExternalOpen) "正在准备原文件…" else "用其他应用打开",
                        tint = if (isPreparingExternalOpen) c.accent else c.textSecondary,
                        modifier = Modifier.size(18.dp)
                    )
                }

                IconButton(
                    onClick = { onShare(asset) },
                    modifier = Modifier.size(34.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Share,
                        contentDescription = "分享文档",
                        tint = c.textSecondary,
                        modifier = Modifier.size(18.dp)
                    )
                }

                IconButton(
                    onClick = onOpenInspector,
                    modifier = Modifier.size(34.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Info,
                        contentDescription = "文档详情与历史版本",
                        tint = c.textPrimary,
                        modifier = Modifier.size(19.dp)
                    )
                }
            }

            // Row 2: Monochromatic `阅读 | 对比 | 合并` Segmented Control (Multi-version)
            if (hasMultipleVersions) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.Center
                ) {
                    StudioSegmentedControl(
                        options = listOf("read" to "阅读", "diff" to "对比", "merge" to "合并"),
                        selectedKey = studioMode,
                        onSelect = { studioMode = it },
                        equalWidth = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            }
        }

        Box(modifier = Modifier.fillMaxWidth().height(0.75.dp).background(c.strokeDivider))

        if (isPreparingExternalOpen) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(paperBg)
                    .padding(horizontal = 14.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                FluentSpinner(size = 14.dp)
                Text(
                    text = "正在准备原文件…",
                    style = MaterialTheme.typography.labelMedium,
                    color = c.textSecondary
                )
            }
            Box(modifier = Modifier.fillMaxWidth().height(0.75.dp).background(c.strokeDivider))
        }

        // =====================================================================
        // 2. Active Studio Workspace Content
        // =====================================================================
        when (studioMode) {
            "read" -> DocumentReaderBody(
                asset = asset,
                originalFile = originalFile,
                payload = docPayload,
                loading = docLoading,
                error = docError,
                paperBg = paperBg,
                onCopyText = { text ->
                    copyToClipboard(context, asset.title, text)
                    store.showToast("已复制正文", tone = AppToastTone.Success)
                },
                onOpenExternal = {
                    if (!isPreparingExternalOpen) {
                        coroutineScope.launch {
                            openAssetInExternalApp(
                                context = context,
                                store = store,
                                asset = asset,
                                onPreparingChanged = { isPreparingExternalOpen = it }
                            )
                        }
                    }
                },
                modifier = Modifier.fillMaxWidth().weight(1f)
            )

            "diff" -> DocumentDiffBody(
                siblings = orderedSiblings,
                baseId = diffBaseId,
                targetId = diffTargetId,
                onChangePair = { b, t ->
                    diffBaseId = b
                    diffTargetId = t
                    selectedDiffSheet = null
                    selectedDiffPkCol = null
                },
                report = diffReport,
                loading = diffLoading,
                error = diffError,
                selectedSheetName = selectedDiffSheet,
                selectedPkCol = selectedDiffPkCol,
                onSelectSheetAndPk = { sheet, pkCol ->
                    selectedDiffSheet = sheet
                    selectedDiffPkCol = pkCol
                },
                store = store,
                paperBg = paperBg,
                modifier = Modifier.fillMaxWidth().weight(1f)
            )

            "merge" -> DocumentMergeBody(
                siblings = orderedSiblings,
                baseId = diffBaseId,
                targetId = diffTargetId,
                onChangePair = { b, t ->
                    diffBaseId = b
                    diffTargetId = t
                },
                report = diffReport,
                loading = diffLoading,
                error = diffError,
                paperBg = paperBg,
                store = store,
                onSynthesized = { createdAsset ->
                    studioMode = "read"
                    onSelectVersion(createdAsset)
                },
                modifier = Modifier.fillMaxWidth().weight(1f)
            )
        }
    }
}

// ============================================================================
// Reader Mode: PDF / XLSX / PPTX / Markdown / DOCX & Structured Paper
// ============================================================================

@Composable
private fun DocumentReaderBody(
    asset: AssetDto,
    originalFile: File?,
    payload: StructuredDocumentPayloadDto?,
    loading: Boolean,
    error: String?,
    paperBg: Color,
    onCopyText: (String) -> Unit,
    onOpenExternal: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val isPdf = isPdfDocument(asset)
    val isMarkdown = isMarkdownDocument(asset)

    var pdfViewMode by remember(asset.id) { mutableStateOf("pages") } // "pages" | "text"
    var markdownViewMode by remember(asset.id) { mutableStateOf("rendered") } // "rendered" | "raw"
    var activeSheetIndex by remember(asset.id) { mutableIntStateOf(0) }

    if (isPdf) {
        val hasExtractedText = payload != null && (payload.blocks.isNotEmpty() || payload.plainText.isNotBlank())
        Column(modifier = modifier.fillMaxSize()) {
            if (hasExtractedText) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    StudioSegmentedControl(
                        options = listOf("pages" to "原版页面", "text" to "提取正文"),
                        selectedKey = pdfViewMode,
                        onSelect = { pdfViewMode = it }
                    )
                    if (pdfViewMode == "text") {
                        FluentButton(
                            onClick = { onCopyText(payload.plainText) },
                            variant = FluentButtonVariant.Subtle,
                            size = FluentButtonSize.Sm
                        ) {
                            Icon(Icons.Rounded.ContentCopy, null, Modifier.size(14.dp))
                            Text("复制正文", style = MaterialTheme.typography.labelSmall)
                        }
                    }
                }
            }

            if (pdfViewMode == "pages" && originalFile != null) {
                PdfDocumentStage(file = originalFile, modifier = Modifier.fillMaxWidth().weight(1f))
            } else if (payload != null) {
                StructuredPaperReader(
                    payload = payload,
                    paperBg = paperBg,
                    onCopyText = onCopyText,
                    modifier = Modifier.fillMaxWidth().weight(1f)
                )
            } else if (loading) {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    FluentSpinner(size = 28.dp)
                }
            } else {
                DocumentFallbackCard(
                    message = error ?: "原 PDF 文件尚未缓存到本地",
                    onOpenExternal = onOpenExternal,
                    modifier = Modifier.fillMaxSize()
                )
            }
        }
        return
    }

    if (loading && payload == null) {
        Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                FluentSpinner(size = 28.dp)
                Text("正在解析文档内容…", style = MaterialTheme.typography.bodySmall, color = c.textSecondary)
            }
        }
        return
    }

    if (payload == null) {
        DocumentFallbackCard(
            message = error ?: "暂不支持内置解析此文档格式，可使用外部应用打开。",
            onOpenExternal = onOpenExternal,
            modifier = modifier.fillMaxSize()
        )
        return
    }

    // Spreadsheet Reader (XLSX / CSV / ODS)
    if (payload.sheets.isNotEmpty()) {
        val safeIdx = activeSheetIndex.coerceIn(0, payload.sheets.lastIndex)
        val sheet = payload.sheets[safeIdx]
        Column(modifier = modifier.fillMaxSize()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                LazyRow(
                    modifier = Modifier.weight(1f),
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    itemsIndexed(payload.sheets) { idx, s ->
                        FluentFilterChip(
                            label = s.name.ifBlank { "Sheet ${idx + 1}" },
                            selected = idx == safeIdx,
                            onClick = { activeSheetIndex = idx }
                        )
                    }
                }
                if (payload.plainText.isNotBlank()) {
                    FluentButton(
                        onClick = { onCopyText(payload.plainText) },
                        variant = FluentButtonVariant.Subtle,
                        size = FluentButtonSize.Sm
                    ) {
                        Icon(Icons.Rounded.ContentCopy, null, Modifier.size(14.dp))
                        Text("复制", style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
            SpreadsheetTableView(
                sheet = sheet,
                paperBg = paperBg,
                modifier = Modifier.fillMaxWidth().weight(1f)
            )
        }
        return
    }

    // Presentation Slides Reader (PPTX / ODP)
    if (isPresentationAsset(asset) || payload.formatFamily == "pptx") {
        val slideBlocks = payload.blocks.filter { it.kind == "slide" || it.text.isNotBlank() }
        if (slideBlocks.isNotEmpty()) {
            LazyColumn(
                modifier = modifier.fillMaxSize(),
                contentPadding = PaddingValues(14.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                itemsIndexed(slideBlocks, key = { idx, b -> "${b.id}_$idx" }) { idx, block ->
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(M3Radii.LargeShape)
                            .background(paperBg, M3Radii.LargeShape)
                            .fluentCardBorder(M3Radii.LargeShape)
                            .padding(18.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Surface(shape = CircleShape, color = c.subtleSurface) {
                                Text(
                                    text = "幻灯片 ${block.pageNumber ?: (idx + 1)}",
                                    style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                    color = c.textSecondary,
                                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                                )
                            }
                            if (!block.sectionTitle.isNullOrBlank()) {
                                Text(
                                    text = block.sectionTitle,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = c.textTertiary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                        }
                        SelectionContainer {
                            Text(
                                text = block.text,
                                style = MaterialTheme.typography.bodyMedium.copy(lineHeight = 23.sp),
                                color = c.textPrimary
                            )
                        }
                        if (block.tableRows.isNotEmpty()) {
                            EmbeddedTableGrid(rows = block.tableRows)
                        }
                    }
                }
            }
            return
        }
    }

    // Markdown Reader (Rendered vs Raw Source)
    if (isMarkdown) {
        val sourceText = payload.plainText.ifBlank { payload.blocks.joinToString("\n\n") { it.text } }
        Column(modifier = modifier.fillMaxSize()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                StudioSegmentedControl(
                    options = listOf("rendered" to "渲染视图", "raw" to "查看原文"),
                    selectedKey = markdownViewMode,
                    onSelect = { markdownViewMode = it }
                )
                FluentButton(
                    onClick = { onCopyText(sourceText) },
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Sm
                ) {
                    Icon(Icons.Rounded.ContentCopy, null, Modifier.size(14.dp))
                    Text("复制正文", style = MaterialTheme.typography.labelSmall)
                }
            }

            if (markdownViewMode == "raw") {
                SelectionContainer {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .weight(1f)
                            .verticalScroll(rememberScrollState())
                            .padding(horizontal = 14.dp, vertical = 4.dp)
                            .padding(bottom = 24.dp)
                            .clip(M3Radii.LargeShape)
                            .background(paperBg, M3Radii.LargeShape)
                            .fluentCardBorder(M3Radii.LargeShape)
                            .padding(16.dp)
                    ) {
                        Text(
                            text = sourceText,
                            style = MaterialTheme.typography.bodySmall.copy(
                                fontFamily = FontFamily.Monospace,
                                lineHeight = 21.sp
                            ),
                            color = c.textPrimary
                        )
                    }
                }
            } else {
                MarkdownRenderedPaper(
                    markdown = sourceText,
                    paperBg = paperBg,
                    modifier = Modifier.fillMaxWidth().weight(1f)
                )
            }
        }
        return
    }

    // Default Structured Paper Reader (DOCX / ODT / EPUB / TXT / Legacy Office)
    StructuredPaperReader(
        payload = payload,
        paperBg = paperBg,
        onCopyText = onCopyText,
        modifier = modifier
    )
}

@Composable
private fun StructuredPaperReader(
    payload: StructuredDocumentPayloadDto,
    paperBg: Color,
    onCopyText: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val hasBlocks = payload.blocks.isNotEmpty()
    val copyBody = payload.plainText.ifBlank { payload.blocks.joinToString("\n\n") { it.text } }

    LazyColumn(
        modifier = modifier.fillMaxSize(),
        contentPadding = PaddingValues(14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        if (copyBody.isNotBlank()) {
            item(key = "reader_toolbar") {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    val infoParts = buildList {
                        if (payload.wordCount > 0) add("${payload.wordCount} 字")
                        if (payload.pageCount > 0) add("${payload.pageCount} 页")
                        if (payload.hasNativeRevisions) add("含 Word 修订痕迹")
                        if (payload.comments.isNotEmpty()) add("${payload.comments.size} 条批注")
                    }
                    Text(
                        text = infoParts.joinToString(" / "),
                        style = MaterialTheme.typography.labelSmall,
                        color = c.textSecondary
                    )
                    FluentButton(
                        onClick = { onCopyText(copyBody) },
                        variant = FluentButtonVariant.Subtle,
                        size = FluentButtonSize.Sm
                    ) {
                        Icon(Icons.Rounded.ContentCopy, null, Modifier.size(14.dp))
                        Text("复制正文", style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
        }

        item(key = "paper_sheet") {
            SelectionContainer {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(M3Radii.LargeShape)
                        .background(paperBg, M3Radii.LargeShape)
                        .fluentCardBorder(M3Radii.LargeShape)
                        .padding(horizontal = 20.dp, vertical = 22.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    if (hasBlocks) {
                        var renderedFirstHeading = false
                        payload.blocks.forEach { block ->
                            val isRedHeader = payload.isRedHeaderStyle &&
                                !renderedFirstHeading &&
                                (block.kind == "heading" || block.index == 0)
                            if (isRedHeader) renderedFirstHeading = true
                            StructuredDocumentBlockView(
                                block = block,
                                isRedHeader = isRedHeader
                            )
                        }
                    } else if (payload.plainText.isNotBlank()) {
                        Text(
                            text = payload.plainText,
                            style = MaterialTheme.typography.bodyMedium.copy(lineHeight = 25.sp),
                            color = c.textPrimary
                        )
                    } else {
                        Text(
                            text = "此文档暂无可提取的正文文本。",
                            style = MaterialTheme.typography.bodyMedium,
                            color = c.textSecondary
                        )
                    }
                }
            }
        }

        if (payload.comments.isNotEmpty()) {
            item(key = "comments_card") {
                DocumentCommentsCard(comments = payload.comments, paperBg = paperBg)
            }
        }
    }
}

@Composable
private fun StructuredDocumentBlockView(
    block: DocumentBlockDto,
    isRedHeader: Boolean
) {
    val c = LocalCharkleFluentColors.current
    val insertedBg = if (c.isDark) Color(0xFF14532D).copy(alpha = 0.45f) else Color(0xFFDCFCE7)
    val insertedFg = if (c.isDark) Color(0xFF86EFAC) else Color(0xFF166534)
    val deletedBg = if (c.isDark) Color(0xFF7F1D1D).copy(alpha = 0.45f) else Color(0xFFFEE2E2)
    val deletedFg = if (c.isDark) Color(0xFFFCA5A5) else Color(0xFF991B1B)

    when (block.kind) {
        "pageBreak" -> {
            Row(
                modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Box(Modifier.weight(1f).height(0.75.dp).background(c.strokeDivider))
                Text(
                    text = block.pageNumber?.let { "第 $it 页" } ?: "分页符",
                    style = MaterialTheme.typography.labelSmall,
                    color = c.textTertiary
                )
                Box(Modifier.weight(1f).height(0.75.dp).background(c.strokeDivider))
            }
        }

        "table" -> {
            if (block.tableRows.isNotEmpty()) {
                EmbeddedTableGrid(rows = block.tableRows)
            } else if (block.text.isNotBlank()) {
                Text(block.text, style = MaterialTheme.typography.bodyMedium, color = c.textPrimary)
            }
        }

        "heading" -> {
            val level = block.headingLevel ?: 1
            val style = when (level) {
                1 -> MaterialTheme.typography.titleLarge.copy(fontWeight = FontWeight.Bold)
                2 -> MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.SemiBold)
                else -> MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold)
            }
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    text = block.text,
                    style = style,
                    color = if (isRedHeader) Color(0xFFC81E1E) else c.textPrimary
                )
                if (isRedHeader) {
                    Box(Modifier.fillMaxWidth().height(2.dp).background(Color(0xFFC81E1E)))
                }
            }
        }

        "quote" -> {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(IntrinsicSize.Min)
                    .clip(RoundedCornerShape(6.dp))
                    .background(c.subtleSurface.copy(alpha = 0.65f))
                    .padding(end = 10.dp)
            ) {
                Box(Modifier.width(3.dp).fillMaxHeight().background(c.accent))
                Text(
                    text = block.text,
                    style = MaterialTheme.typography.bodyMedium.copy(
                        fontStyle = FontStyle.Italic,
                        lineHeight = 23.sp
                    ),
                    color = c.textSecondary,
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp)
                )
            }
        }

        "codeBlock" -> {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(8.dp))
                    .background(c.subtleSurface)
                    .border(0.5.dp, c.strokeDivider, RoundedCornerShape(8.dp))
                    .horizontalScroll(rememberScrollState())
                    .padding(12.dp)
            ) {
                Text(
                    text = block.text,
                    style = MaterialTheme.typography.bodySmall.copy(
                        fontFamily = FontFamily.Monospace,
                        lineHeight = 20.sp
                    ),
                    color = c.textPrimary
                )
            }
        }

        "listItem" -> {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.Top
            ) {
                Text(
                    text = "•",
                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Bold),
                    color = c.textSecondary
                )
                Text(
                    text = block.text,
                    style = MaterialTheme.typography.bodyMedium.copy(lineHeight = 24.sp),
                    color = c.textPrimary,
                    modifier = Modifier.weight(1f)
                )
            }
        }

        else -> {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                if (block.text.isNotBlank()) {
                    Text(
                        text = block.text,
                        style = MaterialTheme.typography.bodyMedium.copy(lineHeight = 25.sp),
                        color = if (isRedHeader) Color(0xFFC81E1E) else c.textPrimary
                    )
                }
                if (block.nativeRevisions.isNotEmpty()) {
                    val revAnnotated = buildAnnotatedString {
                        block.nativeRevisions.forEachIndexed { idx, rev ->
                            if (idx > 0) append("  ")
                            val isIns = rev.kind == "inserted"
                            withStyle(
                                SpanStyle(
                                    background = if (isIns) insertedBg else deletedBg,
                                    color = if (isIns) insertedFg else deletedFg,
                                    textDecoration = if (isIns) TextDecoration.Underline else TextDecoration.LineThrough
                                )
                            ) {
                                append(rev.text)
                            }
                            if (!rev.author.isNullOrBlank()) {
                                withStyle(SpanStyle(color = c.textTertiary, fontSize = 11.sp)) {
                                    append(" [${rev.author}]")
                                }
                            }
                        }
                    }
                    Text(
                        text = revAnnotated,
                        style = MaterialTheme.typography.bodySmall.copy(lineHeight = 20.sp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(6.dp))
                            .background(c.subtleSurface.copy(alpha = 0.55f))
                            .padding(horizontal = 10.dp, vertical = 6.dp)
                    )
                }
            }
        }
    }
}

@Composable
private fun EmbeddedTableGrid(rows: List<List<String>>) {
    val c = LocalCharkleFluentColors.current
    val colCount = rows.maxOfOrNull { it.size } ?: 0
    if (colCount == 0) return

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(8.dp))
            .border(0.75.dp, c.strokeDivider, RoundedCornerShape(8.dp))
            .horizontalScroll(rememberScrollState())
    ) {
        rows.forEachIndexed { rowIdx, cells ->
            val isHeader = rowIdx == 0
            Row(
                modifier = Modifier
                    .background(if (isHeader) c.subtleSurface else Color.Transparent)
            ) {
                for (col in 0 until colCount) {
                    val cellText = cells.getOrNull(col).orEmpty()
                    Box(
                        modifier = Modifier
                            .widthIn(min = 96.dp, max = 240.dp)
                            .border(0.5.dp, c.strokeDivider.copy(alpha = 0.6f))
                            .padding(horizontal = 10.dp, vertical = 7.dp)
                    ) {
                        Text(
                            text = cellText,
                            style = if (isHeader) {
                                MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold)
                            } else {
                                MaterialTheme.typography.bodySmall
                            },
                            color = c.textPrimary
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun SpreadsheetTableView(
    sheet: SpreadsheetSheetDto,
    paperBg: Color,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val colCount = maxOf(sheet.columnCount, sheet.headers.size, sheet.rows.maxOfOrNull { it.values.size } ?: 0)
    val hScroll = rememberScrollState()

    if (colCount == 0 && sheet.rows.isEmpty()) {
        Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Text("当前工作表暂无数据", style = MaterialTheme.typography.bodyMedium, color = c.textSecondary)
        }
        return
    }

    LazyColumn(
        modifier = modifier
            .fillMaxSize()
            .padding(horizontal = 12.dp)
            .padding(bottom = 14.dp)
            .clip(M3Radii.LargeShape)
            .background(paperBg, M3Radii.LargeShape)
            .fluentCardBorder(M3Radii.LargeShape)
    ) {
        if (sheet.headers.isNotEmpty()) {
            item(key = "sheet_header") {
                Row(
                    modifier = Modifier
                        .horizontalScroll(hScroll)
                        .background(c.subtleSurface)
                ) {
                    Box(
                        modifier = Modifier
                            .width(44.dp)
                            .border(0.5.dp, c.strokeDivider)
                            .padding(horizontal = 6.dp, vertical = 8.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text("#", style = MaterialTheme.typography.labelSmall, color = c.textTertiary)
                    }
                    for (col in 0 until colCount) {
                        val headerText = sheet.headers.getOrNull(col)?.ifBlank { "列 ${col + 1}" } ?: "列 ${col + 1}"
                        Box(
                            modifier = Modifier
                                .width(128.dp)
                                .border(0.5.dp, c.strokeDivider)
                                .padding(horizontal = 10.dp, vertical = 8.dp)
                        ) {
                            Text(
                                text = headerText,
                                style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                                color = c.textPrimary,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
        }

        items(sheet.rows, key = { it.id.ifBlank { "row_${it.rowNumber}" } }) { row ->
            Row(modifier = Modifier.horizontalScroll(hScroll)) {
                Box(
                    modifier = Modifier
                        .width(44.dp)
                        .border(0.5.dp, c.strokeDivider.copy(alpha = 0.5f))
                        .padding(horizontal = 6.dp, vertical = 7.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text = row.rowNumber.toString(),
                        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                        color = c.textTertiary
                    )
                }
                for (col in 0 until colCount) {
                    val value = row.values.getOrNull(col).orEmpty()
                    val formula = row.formulasByCol[col]
                    Column(
                        modifier = Modifier
                            .width(128.dp)
                            .border(0.5.dp, c.strokeDivider.copy(alpha = 0.5f))
                            .padding(horizontal = 10.dp, vertical = 7.dp)
                    ) {
                        Text(
                            text = value,
                            style = MaterialTheme.typography.bodySmall,
                            color = c.textPrimary,
                            maxLines = 3,
                            overflow = TextOverflow.Ellipsis
                        )
                        if (!formula.isNullOrBlank()) {
                            Text(
                                text = formula,
                                style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                color = c.accent,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun DocumentCommentsCard(
    comments: List<DocumentCommentDto>,
    paperBg: Color
) {
    val c = LocalCharkleFluentColors.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(M3Radii.LargeShape)
            .background(paperBg, M3Radii.LargeShape)
            .fluentCardBorder(M3Radii.LargeShape)
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Text(
            text = "文档批注 (${comments.size})",
            style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
            color = c.textPrimary
        )
        comments.forEach { comment ->
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(M3Radii.SmallShape)
                    .background(c.subtleSurface.copy(alpha = 0.6f))
                    .padding(10.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    Text(
                        text = comment.author.ifBlank { "批注" },
                        style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                        color = c.textPrimary
                    )
                    if (!comment.dateText.isNullOrBlank()) {
                        Text(
                            text = comment.dateText,
                            style = MaterialTheme.typography.labelSmall,
                            color = c.textTertiary
                        )
                    }
                }
                if (!comment.anchorExcerpt.isNullOrBlank()) {
                    Text(
                        text = "「${comment.anchorExcerpt}」",
                        style = MaterialTheme.typography.labelSmall,
                        color = c.textSecondary,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                Text(
                    text = comment.text,
                    style = MaterialTheme.typography.bodySmall,
                    color = c.textPrimary
                )
            }
        }
    }
}

@Composable
private fun MarkdownRenderedPaper(
    markdown: String,
    paperBg: Color,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val lines = remember(markdown) { markdown.replace("\r\n", "\n").split('\n') }

    SelectionContainer(modifier = modifier) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 14.dp, vertical = 4.dp)
                .padding(bottom = 24.dp)
                .clip(M3Radii.LargeShape)
                .background(paperBg, M3Radii.LargeShape)
                .fluentCardBorder(M3Radii.LargeShape)
                .padding(horizontal = 20.dp, vertical = 22.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            var idx = 0
            while (idx < lines.size) {
                val line = lines[idx]
                val trimmed = line.trim()

                // Fenced code block
                if (trimmed.startsWith("```")) {
                    val codeLines = mutableListOf<String>()
                    idx += 1
                    while (idx < lines.size && !lines[idx].trim().startsWith("```")) {
                        codeLines += lines[idx]
                        idx += 1
                    }
                    idx += 1
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(8.dp))
                            .background(c.subtleSurface)
                            .border(0.5.dp, c.strokeDivider, RoundedCornerShape(8.dp))
                            .horizontalScroll(rememberScrollState())
                            .padding(12.dp)
                    ) {
                        Text(
                            text = codeLines.joinToString("\n"),
                            style = MaterialTheme.typography.bodySmall.copy(
                                fontFamily = FontFamily.Monospace,
                                lineHeight = 20.sp
                            ),
                            color = c.textPrimary
                        )
                    }
                    continue
                }

                // GFM Table
                if (trimmed.startsWith("|") && idx + 1 < lines.size && lines[idx + 1].trim().contains("---")) {
                    val tableRows = mutableListOf<List<String>>()
                    while (idx < lines.size && lines[idx].trim().startsWith("|")) {
                        val rawRow = lines[idx].trim()
                        if (!Regex("^\\|[\\s:\\-|]+\\|$").matches(rawRow)) {
                            tableRows += rawRow.trim('|').split('|').map { it.trim() }
                        }
                        idx += 1
                    }
                    if (tableRows.isNotEmpty()) {
                        EmbeddedTableGrid(rows = tableRows)
                    }
                    continue
                }

                when {
                    trimmed.isEmpty() -> Spacer(Modifier.height(2.dp))
                    trimmed == "---" || trimmed == "***" || trimmed == "___" -> {
                        Box(Modifier.fillMaxWidth().height(0.75.dp).background(c.strokeDivider))
                    }
                    trimmed.startsWith("#### ") -> {
                        Text(
                            text = parseInlineMarkdown(trimmed.removePrefix("#### "), c.accent, c.subtleSurface),
                            style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                            color = c.textPrimary
                        )
                    }
                    trimmed.startsWith("### ") -> {
                        Text(
                            text = parseInlineMarkdown(trimmed.removePrefix("### "), c.accent, c.subtleSurface),
                            style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.Bold),
                            color = c.textPrimary
                        )
                    }
                    trimmed.startsWith("## ") -> {
                        Text(
                            text = parseInlineMarkdown(trimmed.removePrefix("## "), c.accent, c.subtleSurface),
                            style = MaterialTheme.typography.titleMedium.copy(fontWeight = FontWeight.Bold),
                            color = c.textPrimary
                        )
                    }
                    trimmed.startsWith("# ") -> {
                        Text(
                            text = parseInlineMarkdown(trimmed.removePrefix("# "), c.accent, c.subtleSurface),
                            style = MaterialTheme.typography.titleLarge.copy(fontWeight = FontWeight.Bold),
                            color = c.textPrimary
                        )
                    }
                    trimmed.startsWith("> ") -> {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(IntrinsicSize.Min)
                                .clip(RoundedCornerShape(6.dp))
                                .background(c.subtleSurface.copy(alpha = 0.6f))
                        ) {
                            Box(Modifier.width(3.dp).fillMaxHeight().background(c.accent))
                            Text(
                                text = parseInlineMarkdown(trimmed.removePrefix("> "), c.accent, c.subtleSurface),
                                style = MaterialTheme.typography.bodyMedium.copy(lineHeight = 23.sp),
                                color = c.textSecondary,
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 7.dp)
                            )
                        }
                    }
                    trimmed.startsWith("- ") || trimmed.startsWith("* ") || trimmed.startsWith("+ ") -> {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text("•", style = MaterialTheme.typography.bodyMedium, color = c.textSecondary)
                            Text(
                                text = parseInlineMarkdown(trimmed.drop(2), c.accent, c.subtleSurface),
                                style = MaterialTheme.typography.bodyMedium.copy(lineHeight = 24.sp),
                                color = c.textPrimary,
                                modifier = Modifier.weight(1f)
                            )
                        }
                    }
                    else -> {
                        Text(
                            text = parseInlineMarkdown(line, c.accent, c.subtleSurface),
                            style = MaterialTheme.typography.bodyMedium.copy(lineHeight = 25.sp),
                            color = c.textPrimary
                        )
                    }
                }
                idx += 1
            }
        }
    }
}

private fun parseInlineMarkdown(text: String, accentColor: Color, codeBg: Color): AnnotatedString {
    val pattern = Regex("(`[^`]+`|\\*\\*[^*]+\\*\\*|__[^_]+__|\\*[^*]+\\*|\\[[^\\]]+\\]\\([^)]+\\))")
    return buildAnnotatedString {
        var last = 0
        for (m in pattern.findAll(text)) {
            if (m.range.first > last) {
                append(text.substring(last, m.range.first))
            }
            val token = m.value
            when {
                token.startsWith("`") && token.endsWith("`") -> {
                    withStyle(SpanStyle(fontFamily = FontFamily.Monospace, background = codeBg)) {
                        append(" ${token.substring(1, token.length - 1)} ")
                    }
                }
                (token.startsWith("**") && token.endsWith("**")) ||
                    (token.startsWith("__") && token.endsWith("__")) -> {
                    withStyle(SpanStyle(fontWeight = FontWeight.Bold)) {
                        append(token.substring(2, token.length - 2))
                    }
                }
                token.startsWith("*") && token.endsWith("*") -> {
                    withStyle(SpanStyle(fontStyle = FontStyle.Italic)) {
                        append(token.substring(1, token.length - 1))
                    }
                }
                token.startsWith("[") -> {
                    val label = token.substringAfter('[').substringBefore(']')
                    withStyle(SpanStyle(color = accentColor, textDecoration = TextDecoration.Underline)) {
                        append(label)
                    }
                }
                else -> append(token)
            }
            last = m.range.last + 1
        }
        if (last < text.length) {
            append(text.substring(last))
        }
    }
}

// ============================================================================
// Diff Mode: Risk Chips, Continuous Paper, 2-Column Split, PDF Visual, Excel PK
// ============================================================================

@Composable
private fun DocumentDiffBody(
    siblings: List<AssetDto>,
    baseId: String,
    targetId: String,
    onChangePair: (String, String) -> Unit,
    report: DocumentComparisonReportDto?,
    loading: Boolean,
    error: String?,
    selectedSheetName: String?,
    selectedPkCol: Int?,
    onSelectSheetAndPk: (String?, Int?) -> Unit,
    store: CharkleAppStore,
    paperBg: Color,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val listState = rememberLazyListState()
    val coroutineScope = rememberCoroutineScope()

    val baseAsset = siblings.firstOrNull { it.id.equals(baseId, ignoreCase = true) } ?: siblings.firstOrNull()
    val targetAsset = siblings.firstOrNull { it.id.equals(targetId, ignoreCase = true) } ?: siblings.lastOrNull()
    val baseTag = baseAsset?.richMetadata?.versionStack?.displayVersionTag ?: "v1"
    val targetTag = targetAsset?.richMetadata?.versionStack?.displayVersionTag ?: "v2"

    val isPdfDiff = report?.formatFamily == "pdf" ||
        (baseAsset != null && isPdfDocument(baseAsset)) ||
        (targetAsset != null && isPdfDocument(targetAsset))

    var riskFilter by remember { mutableStateOf("all") } // all | numberOrCurrency | dateOrDeadline | tableMutation | nativeRevisionOrComment
    var layoutMode by remember(isPdfDiff) { mutableStateOf("review") } // review | split | overlay | curtain
    var onlyChanged by remember { mutableStateOf(false) }
    var activeChangeStep by remember(report) { mutableIntStateOf(0) }

    Column(modifier = modifier.fillMaxSize()) {
        // Compact Diff Control Strip
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .background(paperBg)
                .padding(horizontal = 10.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            // Row 1: Version pair selector + Layout switch
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                VersionDropdownPill(
                    label = baseTag,
                    siblings = siblings,
                    selectedId = baseId,
                    onSelect = { onChangePair(it, targetId) }
                )
                FluentIconButton(
                    icon = Icons.Rounded.SwapHoriz,
                    contentDescription = "交换版本",
                    onClick = { onChangePair(targetId, baseId) },
                    iconSize = 16.dp,
                    buttonSize = 28.dp
                )
                VersionDropdownPill(
                    label = targetTag,
                    siblings = siblings,
                    selectedId = targetId,
                    onSelect = { onChangePair(baseId, it) }
                )

                Spacer(Modifier.weight(1f))

                if (isPdfDiff) {
                    StudioSegmentedControl(
                        options = listOf("review" to "文本", "overlay" to "叠层", "curtain" to "卷帘"),
                        selectedKey = if (layoutMode in setOf("review", "overlay", "curtain")) layoutMode else "review",
                        onSelect = { layoutMode = it }
                    )
                } else if (report == null || report.sheetDiffs.isEmpty()) {
                    StudioSegmentedControl(
                        options = listOf("review" to "审阅", "split" to "双栏"),
                        selectedKey = if (layoutMode == "split") "split" else "review",
                        onSelect = { layoutMode = it }
                    )
                }
            }

            // Row 2: Monochromatic Risk Filter Chips + Only Changed + Step Arrows (text diff)
            if (report != null && layoutMode != "overlay" && layoutMode != "curtain" && report.sheetDiffs.isEmpty()) {
                val numCount = report.summary.highRiskNumberChanges
                val dateCount = report.summary.highRiskDateChanges
                val tableCount = report.hunks.count { "tableMutation" in it.riskFlags }
                val commentCount = report.commentDiffs.size

                val changedIndices = remember(report.hunks, riskFilter) {
                    report.hunks.mapIndexedNotNull { idx, h ->
                        val matchesRisk = riskFilter == "all" || riskFilter in h.riskFlags
                        if (h.changeKind != "unchanged" && matchesRisk) idx else null
                    }
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    LazyRow(
                        modifier = Modifier.weight(1f),
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        item {
                            FluentFilterChip(
                                label = "全部 (${report.summary.totalChangedBlocks})",
                                selected = riskFilter == "all",
                                onClick = { riskFilter = "all" }
                            )
                        }
                        if (numCount > 0) {
                            item {
                                FluentFilterChip(
                                    label = "数字 $numCount",
                                    selected = riskFilter == "numberOrCurrency",
                                    onClick = { riskFilter = if (riskFilter == "numberOrCurrency") "all" else "numberOrCurrency" }
                                )
                            }
                        }
                        if (dateCount > 0) {
                            item {
                                FluentFilterChip(
                                    label = "时间 $dateCount",
                                    selected = riskFilter == "dateOrDeadline",
                                    onClick = { riskFilter = if (riskFilter == "dateOrDeadline") "all" else "dateOrDeadline" }
                                )
                            }
                        }
                        if (tableCount > 0) {
                            item {
                                FluentFilterChip(
                                    label = "表格 $tableCount",
                                    selected = riskFilter == "tableMutation",
                                    onClick = { riskFilter = if (riskFilter == "tableMutation") "all" else "tableMutation" }
                                )
                            }
                        }
                        if (commentCount > 0) {
                            item {
                                FluentFilterChip(
                                    label = "批注 $commentCount",
                                    selected = riskFilter == "nativeRevisionOrComment",
                                    onClick = {
                                        riskFilter = if (riskFilter == "nativeRevisionOrComment") "all" else "nativeRevisionOrComment"
                                    }
                                )
                            }
                        }
                        item {
                            FluentFilterChip(
                                label = "仅看改动",
                                selected = onlyChanged,
                                onClick = { onlyChanged = !onlyChanged }
                            )
                        }
                    }

                    if (changedIndices.isNotEmpty()) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            FluentIconButton(
                                icon = Icons.Rounded.KeyboardArrowUp,
                                contentDescription = "上一处改动",
                                onClick = {
                                    activeChangeStep = (activeChangeStep - 1 + changedIndices.size) % changedIndices.size
                                    coroutineScope.launch {
                                        listState.animateScrollToItem(changedIndices[activeChangeStep].coerceAtLeast(0))
                                    }
                                },
                                iconSize = 18.dp,
                                buttonSize = 28.dp
                            )
                            Text(
                                text = "${(activeChangeStep.coerceIn(0, changedIndices.lastIndex)) + 1}/${changedIndices.size}",
                                style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                color = c.textSecondary
                            )
                            FluentIconButton(
                                icon = Icons.Rounded.KeyboardArrowDown,
                                contentDescription = "下一处改动",
                                onClick = {
                                    activeChangeStep = (activeChangeStep + 1) % changedIndices.size
                                    coroutineScope.launch {
                                        listState.animateScrollToItem(changedIndices[activeChangeStep].coerceAtLeast(0))
                                    }
                                },
                                iconSize = 18.dp,
                                buttonSize = 28.dp
                            )
                        }
                    }
                }
            }
        }

        Box(modifier = Modifier.fillMaxWidth().height(0.75.dp).background(c.strokeDivider))

        // PDF Visual Diff Mode (`overlay` Red-Cyan / `curtain` Split Wipe)
        if (isPdfDiff && (layoutMode == "overlay" || layoutMode == "curtain") && baseAsset != null && targetAsset != null) {
            PdfVisualDiffStage(
                baseAsset = baseAsset,
                targetAsset = targetAsset,
                baseTag = baseTag,
                targetTag = targetTag,
                mode = layoutMode,
                store = store,
                modifier = Modifier.fillMaxWidth().weight(1f)
            )
            return
        }

        if (loading) {
            Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    FluentSpinner(size = 28.dp)
                    Text("正在计算版本差异…", style = MaterialTheme.typography.bodySmall, color = c.textSecondary)
                }
            }
            return
        }

        if (error != null || report == null) {
            Box(Modifier.fillMaxWidth().weight(1f).padding(24.dp), contentAlignment = Alignment.Center) {
                Text(error ?: "暂无差异报告", style = MaterialTheme.typography.bodyMedium, color = c.textSecondary)
            }
            return
        }

        // Excel Primary-Key Diff View
        if (report.sheetDiffs.isNotEmpty()) {
            SpreadsheetDiffView(
                sheetDiffs = report.sheetDiffs,
                selectedSheetName = selectedSheetName,
                selectedPkCol = selectedPkCol,
                onSelectSheetAndPk = onSelectSheetAndPk,
                paperBg = paperBg,
                modifier = Modifier.fillMaxWidth().weight(1f)
            )
            return
        }

        // Continuous Paper Sheet or Lockstep 2-Column Split Diff
        val displayEntries = remember(report.hunks, riskFilter, onlyChanged) {
            buildDiffDisplayEntries(report.hunks, riskFilter, onlyChanged)
        }

        LazyColumn(
            state = listState,
            modifier = Modifier.fillMaxWidth().weight(1f),
            contentPadding = PaddingValues(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            if (report.summary.totalChangedBlocks == 0 && report.commentDiffs.isEmpty()) {
                item(key = "no_diff") {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(M3Radii.LargeShape)
                            .background(paperBg, M3Radii.LargeShape)
                            .fluentCardBorder(M3Radii.LargeShape)
                            .padding(24.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text("两个版本正文内容完全一致，未发现差异。", style = MaterialTheme.typography.bodyMedium, color = c.textSecondary)
                    }
                }
            }

            itemsIndexed(displayEntries, key = { idx, e -> "${e.key}_$idx" }) { _, entry ->
                when (entry) {
                    is DiffDisplayEntry.CollapsedUnchanged -> {
                        Row(
                            modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Box(Modifier.weight(1f).height(0.75.dp).background(c.strokeDivider))
                            Text(
                                text = "⋯ 省略 ${entry.count} 个未改动段落",
                                style = MaterialTheme.typography.labelSmall,
                                color = c.textTertiary
                            )
                            Box(Modifier.weight(1f).height(0.75.dp).background(c.strokeDivider))
                        }
                    }

                    is DiffDisplayEntry.HunkItem -> {
                        if (layoutMode == "split") {
                            SplitDiffHunkRow(
                                hunk = entry.hunk,
                                baseTag = baseTag,
                                targetTag = targetTag,
                                paperBg = paperBg
                            )
                        } else {
                            ContinuousDiffHunkCard(
                                hunk = entry.hunk,
                                paperBg = paperBg
                            )
                        }
                    }
                }
            }

            if (report.commentDiffs.isNotEmpty() &&
                (riskFilter == "all" || riskFilter == "nativeRevisionOrComment")
            ) {
                item(key = "comment_diffs") {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(M3Radii.LargeShape)
                            .background(paperBg, M3Radii.LargeShape)
                            .fluentCardBorder(M3Radii.LargeShape)
                            .padding(14.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text(
                            text = "批注变动 (${report.commentDiffs.size})",
                            style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                            color = c.textPrimary
                        )
                        report.commentDiffs.forEach { cd ->
                            val tag = when (cd.changeKind) {
                                "added" -> "新增"
                                "removed" -> "删除"
                                else -> "修改"
                            }
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(M3Radii.SmallShape)
                                    .background(c.subtleSurface.copy(alpha = 0.65f))
                                    .padding(10.dp),
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Surface(shape = CircleShape, color = c.accentSoft) {
                                    Text(
                                        text = tag,
                                        style = MaterialTheme.typography.labelSmall,
                                        color = c.accent,
                                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
                                    )
                                }
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = cd.comment.author.ifBlank { "批注" },
                                        style = MaterialTheme.typography.labelMedium,
                                        color = c.textPrimary
                                    )
                                    Text(
                                        text = cd.comment.text,
                                        style = MaterialTheme.typography.bodySmall,
                                        color = c.textSecondary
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

private sealed class DiffDisplayEntry(val key: String) {
    class HunkItem(val hunk: DocumentDiffHunkDto) : DiffDisplayEntry("hunk_${hunk.id}")
    class CollapsedUnchanged(val count: Int, index: Int) : DiffDisplayEntry("collapsed_$index")
}

private fun buildDiffDisplayEntries(
    hunks: List<DocumentDiffHunkDto>,
    riskFilter: String,
    onlyChanged: Boolean
): List<DiffDisplayEntry> {
    val out = mutableListOf<DiffDisplayEntry>()
    var skipped = 0
    hunks.forEachIndexed { idx, hunk ->
        val isChanged = hunk.changeKind != "unchanged"
        val matchesRisk = riskFilter == "all" || riskFilter in hunk.riskFlags
        val include = if (onlyChanged || riskFilter != "all") {
            isChanged && matchesRisk
        } else {
            true
        }
        if (include) {
            if (skipped > 0) {
                out += DiffDisplayEntry.CollapsedUnchanged(skipped, idx)
                skipped = 0
            }
            out += DiffDisplayEntry.HunkItem(hunk)
        } else {
            skipped += 1
        }
    }
    if (skipped > 0 && out.isNotEmpty()) {
        out += DiffDisplayEntry.CollapsedUnchanged(skipped, hunks.size)
    }
    return out
}

@Composable
private fun ContinuousDiffHunkCard(
    hunk: DocumentDiffHunkDto,
    paperBg: Color
) {
    val c = LocalCharkleFluentColors.current
    val isDark = c.isDark
    val barColor = when (hunk.changeKind) {
        "added" -> if (isDark) Color(0xFF4ADE80) else Color(0xFF16A34A)
        "removed" -> if (isDark) Color(0xFFF87171) else Color(0xFFDC2626)
        "modified" -> c.accent
        "moved" -> if (isDark) Color(0xFF60A5FA) else Color(0xFF2563EB)
        else -> Color.Transparent
    }
    val changeLabel = when (hunk.changeKind) {
        "added" -> "新增"
        "removed" -> "删除"
        "modified" -> "修改"
        "moved" -> "移动"
        else -> null
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(IntrinsicSize.Min)
            .clip(M3Radii.MediumShape)
            .background(paperBg, M3Radii.MediumShape)
            .fluentCardBorder(M3Radii.MediumShape)
    ) {
        Box(
            modifier = Modifier
                .width(if (hunk.changeKind != "unchanged") 3.5.dp else 0.dp)
                .fillMaxHeight()
                .background(barColor)
        )
        Column(
            modifier = Modifier
                .weight(1f)
                .padding(horizontal = 14.dp, vertical = 11.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            if (changeLabel != null || !hunk.sectionTitle.isNullOrBlank() || hunk.riskFlags.isNotEmpty()) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    if (changeLabel != null) {
                        Text(
                            text = changeLabel,
                            style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.SemiBold),
                            color = barColor
                        )
                    }
                    if (!hunk.sectionTitle.isNullOrBlank()) {
                        Text(
                            text = hunk.sectionTitle,
                            style = MaterialTheme.typography.labelSmall,
                            color = c.textTertiary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    hunk.riskFlags.forEach { flag ->
                        val riskLabel = when (flag) {
                            "numberOrCurrency" -> "数字变动"
                            "dateOrDeadline" -> "时间变动"
                            "tableMutation" -> "表格变动"
                            "nativeRevisionOrComment" -> "批注/修订"
                            else -> null
                        }
                        if (riskLabel != null) {
                            Surface(shape = CircleShape, color = c.subtleSurface) {
                                Text(
                                    text = riskLabel,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = c.textSecondary,
                                    modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.dp)
                                )
                            }
                        }
                    }
                }
            }

            if (hunk.inlineTokens.isNotEmpty()) {
                SelectionContainer {
                    Text(
                        text = buildInlineDiffAnnotated(hunk.inlineTokens, isDark),
                        style = MaterialTheme.typography.bodyMedium.copy(lineHeight = 24.sp),
                        color = c.textPrimary
                    )
                }
            } else {
                val text = hunk.targetText ?: hunk.baseText.orEmpty()
                if (text.isNotBlank()) {
                    SelectionContainer {
                        Text(
                            text = text,
                            style = MaterialTheme.typography.bodyMedium.copy(
                                lineHeight = 24.sp,
                                textDecoration = if (hunk.changeKind == "removed") TextDecoration.LineThrough else null
                            ),
                            color = if (hunk.changeKind == "removed") c.textSecondary else c.textPrimary
                        )
                    }
                }
            }

            if (hunk.tableCellDiffs.isNotEmpty()) {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    hunk.tableCellDiffs.take(12).forEach { cell ->
                        val colLabel = cell.columnHeader ?: "列${cell.colIndex + 1}"
                        Text(
                            text = "$colLabel：${cell.oldValue.orEmpty().ifBlank { "空" }} → ${cell.newValue.orEmpty().ifBlank { "空" }}",
                            style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                            color = c.textSecondary
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun SplitDiffHunkRow(
    hunk: DocumentDiffHunkDto,
    baseTag: String,
    targetTag: String,
    paperBg: Color
) {
    val c = LocalCharkleFluentColors.current
    val isDark = c.isDark
    val removedTint = if (isDark) Color(0xFF7F1D1D).copy(alpha = 0.25f) else Color(0xFFFEF2F2)
    val addedTint = if (isDark) Color(0xFF14532D).copy(alpha = 0.25f) else Color(0xFFF0FDF4)

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(IntrinsicSize.Min)
            .clip(M3Radii.MediumShape)
            .background(paperBg, M3Radii.MediumShape)
            .fluentCardBorder(M3Radii.MediumShape)
    ) {
        // Left: Base
        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxHeight()
                .background(if (hunk.changeKind in setOf("removed", "modified")) removedTint else Color.Transparent)
                .padding(10.dp),
            verticalArrangement = Arrangement.spacedBy(3.dp)
        ) {
            Text(baseTag, style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace), color = c.textTertiary)
            Text(
                text = hunk.baseText ?: "—",
                style = MaterialTheme.typography.bodySmall.copy(lineHeight = 20.sp),
                color = if (hunk.baseText != null) c.textPrimary else c.textTertiary
            )
        }
        Box(Modifier.width(0.75.dp).fillMaxHeight().background(c.strokeDivider))
        // Right: Target
        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxHeight()
                .background(if (hunk.changeKind in setOf("added", "modified")) addedTint else Color.Transparent)
                .padding(10.dp),
            verticalArrangement = Arrangement.spacedBy(3.dp)
        ) {
            Text(targetTag, style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace), color = c.textTertiary)
            Text(
                text = hunk.targetText ?: "—",
                style = MaterialTheme.typography.bodySmall.copy(lineHeight = 20.sp),
                color = if (hunk.targetText != null) c.textPrimary else c.textTertiary
            )
        }
    }
}

private fun buildInlineDiffAnnotated(
    tokens: List<DocumentInlineDiffTokenDto>,
    isDark: Boolean
): AnnotatedString {
    val insBg = if (isDark) Color(0xFF14532D).copy(alpha = 0.50f) else Color(0xFFDCFCE7)
    val insFg = if (isDark) Color(0xFF86EFAC) else Color(0xFF166534)
    val delBg = if (isDark) Color(0xFF7F1D1D).copy(alpha = 0.50f) else Color(0xFFFEE2E2)
    val delFg = if (isDark) Color(0xFFFCA5A5) else Color(0xFF991B1B)

    return buildAnnotatedString {
        tokens.forEach { tok ->
            val highRisk = tok.isHighRiskNumber || tok.isHighRiskDate
            when (tok.kind) {
                "inserted" -> withStyle(
                    SpanStyle(
                        background = insBg,
                        color = insFg,
                        fontWeight = if (highRisk) FontWeight.Bold else FontWeight.Medium,
                        textDecoration = if (highRisk) TextDecoration.Underline else null
                    )
                ) { append(tok.text) }

                "deleted" -> withStyle(
                    SpanStyle(
                        background = delBg,
                        color = delFg,
                        fontWeight = if (highRisk) FontWeight.Bold else FontWeight.Normal,
                        textDecoration = TextDecoration.LineThrough
                    )
                ) { append(tok.text) }

                else -> append(tok.text)
            }
        }
    }
}

@Composable
private fun SpreadsheetDiffView(
    sheetDiffs: List<SpreadsheetSheetDiffDto>,
    selectedSheetName: String?,
    selectedPkCol: Int?,
    onSelectSheetAndPk: (String?, Int?) -> Unit,
    paperBg: Color,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val isDark = c.isDark
    val activeSheet = sheetDiffs.firstOrNull { it.sheetName == selectedSheetName } ?: sheetDiffs.first()
    var pkMenuExpanded by remember { mutableStateOf(false) }

    Column(modifier = modifier.fillMaxSize()) {
        // Sheet selector + Primary-Key column picker
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            LazyRow(
                modifier = Modifier.weight(1f),
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                items(sheetDiffs, key = { it.sheetName }) { sheet ->
                    FluentFilterChip(
                        label = sheet.sheetName,
                        selected = sheet.sheetName == activeSheet.sheetName,
                        onClick = { onSelectSheetAndPk(sheet.sheetName, null) }
                    )
                }
            }

            if (activeSheet.headers.isNotEmpty()) {
                Box {
                    Row(
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(c.subtleSurface)
                            .border(0.75.dp, c.strokeDivider, CircleShape)
                            .clickable { pkMenuExpanded = true }
                            .padding(start = 10.dp, end = 6.dp, top = 5.dp, bottom = 5.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        val pkTitle = activeSheet.primaryKeyHeader
                            ?: activeSheet.primaryKeyCol?.let { activeSheet.headers.getOrNull(it) }
                            ?: "主键列"
                        Text(
                            text = "主键: $pkTitle",
                            style = MaterialTheme.typography.labelSmall,
                            color = c.textPrimary
                        )
                        Icon(Icons.Rounded.ArrowDropDown, null, tint = c.textSecondary, modifier = Modifier.size(16.dp))
                    }
                    DropdownMenu(expanded = pkMenuExpanded, onDismissRequest = { pkMenuExpanded = false }) {
                        activeSheet.headers.forEachIndexed { idx, header ->
                            DropdownMenuItem(
                                text = {
                                    Text(
                                        text = header.ifBlank { "列 ${idx + 1}" },
                                        fontWeight = if (idx == (selectedPkCol ?: activeSheet.primaryKeyCol)) {
                                            FontWeight.Bold
                                        } else {
                                            FontWeight.Normal
                                        }
                                    )
                                },
                                onClick = {
                                    pkMenuExpanded = false
                                    onSelectSheetAndPk(activeSheet.sheetName, idx)
                                }
                            )
                        }
                    }
                }
            }
        }

        // Row counts strip
        Text(
            text = "新增 ${activeSheet.addedRowCount} 行 / 删除 ${activeSheet.removedRowCount} 行 / 修改 ${activeSheet.modifiedRowCount} 行",
            style = MaterialTheme.typography.labelSmall,
            color = c.textSecondary,
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 2.dp)
        )

        val changedRows = remember(activeSheet) {
            activeSheet.rowDiffs.filter { it.changeKind != "unchanged" }
        }

        LazyColumn(
            modifier = Modifier.fillMaxWidth().weight(1f),
            contentPadding = PaddingValues(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            if (changedRows.isEmpty()) {
                item(key = "sheet_same") {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(M3Radii.LargeShape)
                            .background(paperBg, M3Radii.LargeShape)
                            .fluentCardBorder(M3Radii.LargeShape)
                            .padding(20.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text("当前工作表无行级变动。", style = MaterialTheme.typography.bodyMedium, color = c.textSecondary)
                    }
                }
            }
            items(changedRows, key = { it.id }) { row ->
                val badgeColor = when (row.changeKind) {
                    "added" -> if (isDark) Color(0xFF4ADE80) else Color(0xFF16A34A)
                    "removed" -> if (isDark) Color(0xFFF87171) else Color(0xFFDC2626)
                    else -> c.accent
                }
                val kindLabel = when (row.changeKind) {
                    "added" -> "新增行"
                    "removed" -> "删除行"
                    else -> "修改行"
                }
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(M3Radii.MediumShape)
                        .background(paperBg, M3Radii.MediumShape)
                        .fluentCardBorder(M3Radii.MediumShape)
                        .padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text(
                            text = kindLabel,
                            style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.SemiBold),
                            color = badgeColor
                        )
                        Text(
                            text = row.primaryKeyValue.ifBlank { "第 ${row.targetRowNumber ?: row.baseRowNumber ?: 0} 行" },
                            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                            color = c.textPrimary
                        )
                    }

                    if (row.cellDiffs.isNotEmpty()) {
                        row.cellDiffs.forEach { cell ->
                            val colName = cell.columnHeader ?: activeSheet.headers.getOrNull(cell.colIndex) ?: "列 ${cell.colIndex + 1}"
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(6.dp))
                                    .background(c.subtleSurface.copy(alpha = 0.6f))
                                    .padding(horizontal = 10.dp, vertical = 6.dp),
                                verticalArrangement = Arrangement.spacedBy(2.dp)
                            ) {
                                Text(colName, style = MaterialTheme.typography.labelSmall, color = c.textSecondary)
                                Text(
                                    text = "${cell.oldValue.orEmpty().ifBlank { "空" }}  →  ${cell.newValue.orEmpty().ifBlank { "空" }}",
                                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                                    color = c.textPrimary
                                )
                                if (!cell.oldFormula.isNullOrBlank() || !cell.newFormula.isNullOrBlank()) {
                                    Text(
                                        text = "公式：${cell.oldFormula.orEmpty().ifBlank { "无" }} → ${cell.newFormula.orEmpty().ifBlank { "无" }}",
                                        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                        color = c.accent
                                    )
                                }
                            }
                        }
                    } else {
                        val previewVals = (if (row.changeKind == "removed") row.baseValues else row.targetValues)
                            .filter { it.isNotBlank() }
                            .take(6)
                            .joinToString(" | ")
                        if (previewVals.isNotBlank()) {
                            Text(previewVals, style = MaterialTheme.typography.bodySmall, color = c.textSecondary)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PdfVisualDiffStage(
    baseAsset: AssetDto,
    targetAsset: AssetDto,
    baseTag: String,
    targetTag: String,
    mode: String, // "overlay" | "curtain"
    store: CharkleAppStore,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val baseFile = rememberAssetPreviewFile(store, baseAsset.id, baseAsset.updatedAt, upgradeToOriginal = true)
    val targetFile = rememberAssetPreviewFile(store, targetAsset.id, targetAsset.updatedAt, upgradeToOriginal = true)

    var pageIndex by remember(baseAsset.id, targetAsset.id) { mutableIntStateOf(0) }
    var totalPages by remember(baseAsset.id, targetAsset.id) { mutableIntStateOf(1) }
    var baseBmp by remember(baseAsset.id, pageIndex) { mutableStateOf<Bitmap?>(null) }
    var targetBmp by remember(targetAsset.id, pageIndex) { mutableStateOf<Bitmap?>(null) }
    var curtainRatio by remember { mutableFloatStateOf(0.5f) }

    LaunchedEffect(baseFile?.absolutePath, targetFile?.absolutePath) {
        val bc = baseFile?.let { getPdfPageCount(it) } ?: 0
        val tc = targetFile?.let { getPdfPageCount(it) } ?: 0
        totalPages = maxOf(bc, tc, 1)
        if (pageIndex >= totalPages) pageIndex = 0
    }

    LaunchedEffect(baseFile?.absolutePath, targetFile?.absolutePath, pageIndex) {
        baseBmp = baseFile?.let { renderPdfPageBitmap(it, pageIndex, 1080) }
        targetBmp = targetFile?.let { renderPdfPageBitmap(it, pageIndex, 1080) }
    }

    Column(modifier = modifier.fillMaxSize().padding(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        // Page Switcher Strip
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text(
                text = if (mode == "overlay") "红蓝叠层（红为旧版移除 / 青蓝为新版新增）" else "拖动卷帘对比原版页面",
                style = MaterialTheme.typography.labelSmall,
                color = c.textSecondary
            )
            if (totalPages > 1) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    FluentIconButton(
                        icon = Icons.Rounded.ChevronLeft,
                        contentDescription = "上一页",
                        enabled = pageIndex > 0,
                        onClick = { pageIndex = (pageIndex - 1).coerceAtLeast(0) },
                        iconSize = 18.dp,
                        buttonSize = 28.dp
                    )
                    Text(
                        text = "${pageIndex + 1} / $totalPages",
                        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                        color = c.textPrimary
                    )
                    FluentIconButton(
                        icon = Icons.Rounded.ChevronRight,
                        contentDescription = "下一页",
                        enabled = pageIndex < totalPages - 1,
                        onClick = { pageIndex = (pageIndex + 1).coerceAtMost(totalPages - 1) },
                        iconSize = 18.dp,
                        buttonSize = 28.dp
                    )
                }
            }
        }

        val bImg = baseBmp
        val tImg = targetBmp
        if (bImg == null && tImg == null) {
            Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
                FluentSpinner(size = 28.dp)
            }
            return
        }

        if (mode == "overlay") {
            // Red-Cyan Optical Difference Overlay
            val redTintMatrix = remember {
                ColorMatrix(
                    floatArrayOf(
                        1f, 0f, 0f, 0f, 0f,
                        0f, 0.25f, 0f, 0f, 180f,
                        0f, 0f, 0.25f, 0f, 180f,
                        0f, 0f, 0f, 1f, 0f
                    )
                )
            }
            val cyanTintMatrix = remember {
                ColorMatrix(
                    floatArrayOf(
                        0.25f, 0f, 0f, 0f, 180f,
                        0f, 1f, 0f, 0f, 0f,
                        0f, 0f, 1f, 0f, 0f,
                        0f, 0f, 0f, 1f, 0f
                    )
                )
            }
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f)
                    .clip(M3Radii.LargeShape)
                    .background(Color.White)
                    .fluentCardBorder(M3Radii.LargeShape),
                contentAlignment = Alignment.Center
            ) {
                Canvas(modifier = Modifier.fillMaxSize().padding(8.dp)) {
                    bImg?.let { bmp ->
                        val img = bmp.asImageBitmap()
                        val dstSize = fitSize(bmp.width.toFloat(), bmp.height.toFloat(), size.width, size.height)
                        val left = ((size.width - dstSize.width) / 2f).roundToInt()
                        val top = ((size.height - dstSize.height) / 2f).roundToInt()
                        drawImage(
                            image = img,
                            dstOffset = IntOffset(left, top),
                            dstSize = androidx.compose.ui.unit.IntSize(dstSize.width.roundToInt(), dstSize.height.roundToInt()),
                            colorFilter = ColorFilter.colorMatrix(redTintMatrix)
                        )
                    }
                    tImg?.let { bmp ->
                        val img = bmp.asImageBitmap()
                        val dstSize = fitSize(bmp.width.toFloat(), bmp.height.toFloat(), size.width, size.height)
                        val left = ((size.width - dstSize.width) / 2f).roundToInt()
                        val top = ((size.height - dstSize.height) / 2f).roundToInt()
                        drawImage(
                            image = img,
                            dstOffset = IntOffset(left, top),
                            dstSize = androidx.compose.ui.unit.IntSize(dstSize.width.roundToInt(), dstSize.height.roundToInt()),
                            colorFilter = ColorFilter.colorMatrix(cyanTintMatrix),
                            blendMode = BlendMode.Multiply
                        )
                    }
                }
            }
        } else {
            // Split Curtain Wipe
            BoxWithConstraints(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f)
                    .clip(M3Radii.LargeShape)
                    .background(Color.White)
                    .fluentCardBorder(M3Radii.LargeShape)
                    .pointerInput(Unit) {
                        detectHorizontalDragGestures { change, _ ->
                            change.consume()
                            if (size.width > 0) {
                                curtainRatio = (change.position.x / size.width.toFloat()).coerceIn(0.05f, 0.95f)
                            }
                        }
                    }
            ) {
                val widthPx = with(LocalDensity.current) { maxWidth.toPx() }
                val dividerX = (widthPx * curtainRatio).roundToInt()

                tImg?.let { bmp ->
                    Image(
                        bitmap = bmp.asImageBitmap(),
                        contentDescription = targetTag,
                        contentScale = ContentScale.Fit,
                        modifier = Modifier.fillMaxSize().padding(6.dp)
                    )
                }
                bImg?.let { bmp ->
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .drawWithContent {
                                clipRect(right = size.width * curtainRatio) {
                                    this@drawWithContent.drawContent()
                                }
                            }
                    ) {
                        Image(
                            bitmap = bmp.asImageBitmap(),
                            contentDescription = baseTag,
                            contentScale = ContentScale.Fit,
                            modifier = Modifier.fillMaxSize().padding(6.dp)
                        )
                    }
                }

                Box(
                    modifier = Modifier
                        .offset { IntOffset(dividerX - 1, 0) }
                        .width(2.dp)
                        .fillMaxHeight()
                        .background(c.accent)
                )
                Surface(
                    shape = CircleShape,
                    color = c.elevatedSurface,
                    shadowElevation = 3.dp,
                    modifier = Modifier
                        .align(Alignment.CenterStart)
                        .offset { IntOffset((dividerX - 36).coerceAtLeast(0), 0) }
                        .size(32.dp)
                        .border(1.dp, c.strokeDivider, CircleShape)
                ) {
                    Box(contentAlignment = Alignment.Center) {
                        Icon(Icons.AutoMirrored.Rounded.CompareArrows, null, tint = c.textPrimary, modifier = Modifier.size(16.dp))
                    }
                }
            }
        }
    }
}

private fun fitSize(srcW: Float, srcH: Float, dstW: Float, dstH: Float): androidx.compose.ui.geometry.Size {
    if (srcW <= 0f || srcH <= 0f) return androidx.compose.ui.geometry.Size(dstW, dstH)
    val scale = minOf(dstW / srcW, dstH / srcH)
    return androidx.compose.ui.geometry.Size(srcW * scale, srcH * scale)
}

// ============================================================================
// Scheme B 2-Way Merge Mode
// ============================================================================

@Composable
private fun DocumentMergeBody(
    siblings: List<AssetDto>,
    baseId: String,
    targetId: String,
    onChangePair: (String, String) -> Unit,
    report: DocumentComparisonReportDto?,
    loading: Boolean,
    error: String?,
    paperBg: Color,
    store: CharkleAppStore,
    onSynthesized: (AssetDto) -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val isDark = c.isDark
    val coroutineScope = rememberCoroutineScope()

    val baseAsset = siblings.firstOrNull { it.id.equals(baseId, ignoreCase = true) } ?: siblings.firstOrNull()
    val targetAsset = siblings.firstOrNull { it.id.equals(targetId, ignoreCase = true) } ?: siblings.lastOrNull()
    val baseTag = baseAsset?.richMetadata?.versionStack?.displayVersionTag ?: "v1"
    val targetTag = targetAsset?.richMetadata?.versionStack?.displayVersionTag ?: "v2"
    val nextVersionNum = (siblings.maxOfOrNull { it.richMetadata?.versionStack?.versionNumber ?: 1 } ?: 1) + 1

    var preferTargetTemplate by remember(baseId, targetId) { mutableStateOf(true) }
    val decisionChoices = remember(baseId, targetId) { mutableStateMapOf<String, String>() }
    val customTexts = remember(baseId, targetId) { mutableStateMapOf<String, String>() }
    val editingHunks = remember(baseId, targetId) { mutableStateMapOf<String, Boolean>() }
    var previewExpanded by remember { mutableStateOf(false) }
    var editorName by remember { mutableStateOf("") }
    // Strictly empty default note per Windows parity guardrail
    var changeNote by remember { mutableStateOf("") }
    var isSaving by remember { mutableStateOf(false) }

    Column(modifier = modifier.fillMaxSize()) {
        // Pair & Base Template Strip
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .background(paperBg)
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                VersionDropdownPill(baseTag, siblings, baseId) { onChangePair(it, targetId) }
                FluentIconButton(
                    icon = Icons.Rounded.SwapHoriz,
                    contentDescription = "交换版本",
                    onClick = { onChangePair(targetId, baseId) },
                    iconSize = 16.dp,
                    buttonSize = 28.dp
                )
                VersionDropdownPill(targetTag, siblings, targetId) { onChangePair(baseId, it) }
                Spacer(Modifier.weight(1f))
                Text(
                    text = "底稿",
                    style = MaterialTheme.typography.labelSmall,
                    color = c.textSecondary
                )
                StudioSegmentedControl(
                    options = listOf("target" to "以新版为准", "base" to "以旧版为准"),
                    selectedKey = if (preferTargetTemplate) "target" else "base",
                    onSelect = { preferTargetTemplate = it == "target" }
                )
            }
        }

        Box(Modifier.fillMaxWidth().height(0.75.dp).background(c.strokeDivider))

        if (loading) {
            Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
                FluentSpinner(size = 28.dp)
            }
            return
        }

        if (error != null || report == null) {
            Box(Modifier.fillMaxWidth().weight(1f).padding(24.dp), contentAlignment = Alignment.Center) {
                Text(error ?: "无法加载合并视图", style = MaterialTheme.typography.bodyMedium, color = c.textSecondary)
            }
            return
        }

        if (!report.canSynthesizeTwoWay) {
            Box(Modifier.fillMaxWidth().weight(1f).padding(20.dp), contentAlignment = Alignment.Center) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(M3Radii.LargeShape)
                        .background(paperBg, M3Radii.LargeShape)
                        .fluentCardBorder(M3Radii.LargeShape)
                        .padding(20.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Icon(Icons.Rounded.Lock, null, tint = c.textSecondary, modifier = Modifier.size(28.dp))
                    Text("只读保护格式", style = MaterialTheme.typography.titleSmall, color = c.textPrimary)
                    Text(
                        text = report.synthesisUnavailableReason
                            ?: "当前文档格式（如 PDF、电子表格、幻灯片或旧版二进制文档）不支持双路文本合成，仅提供对比审阅。",
                        style = MaterialTheme.typography.bodySmall,
                        color = c.textSecondary
                    )
                }
            }
            return
        }

        val changedHunks = remember(report.hunks) {
            report.hunks.filter { it.changeKind != "unchanged" }
        }
        val effectiveDecisions = remember(changedHunks, decisionChoices.toMap(), customTexts.toMap(), preferTargetTemplate) {
            changedHunks.filter { !it.isProtectedComplex }.map { h ->
                val choice = decisionChoices[h.id] ?: if (preferTargetTemplate) "acceptTarget" else "keepBase"
                DocumentMergeDecisionDto(
                    hunkId = h.id,
                    choice = choice,
                    customText = if (choice == "customText") customTexts[h.id] else null
                )
            }
        }
        val liveMergedPreview = remember(report, preferTargetTemplate, effectiveDecisions) {
            previewMergedDocumentText(report, preferTargetTemplate, effectiveDecisions)
        }

        LazyColumn(
            modifier = Modifier.fillMaxWidth().weight(1f),
            contentPadding = PaddingValues(12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            if (changedHunks.isEmpty()) {
                item(key = "no_merge_changes") {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(M3Radii.LargeShape)
                            .background(paperBg, M3Radii.LargeShape)
                            .fluentCardBorder(M3Radii.LargeShape)
                            .padding(20.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text("两个版本无差异段落，可直接保存或返回阅读。", style = MaterialTheme.typography.bodyMedium, color = c.textSecondary)
                    }
                }
            }

            items(changedHunks, key = { it.id }) { hunk ->
                val defaultChoice = if (preferTargetTemplate) "acceptTarget" else "keepBase"
                val chosen = decisionChoices[hunk.id] ?: defaultChoice
                val isEditingCustom = editingHunks[hunk.id] == true

                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(M3Radii.MediumShape)
                        .background(paperBg, M3Radii.MediumShape)
                        .fluentCardBorder(M3Radii.MediumShape)
                        .padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = hunk.sectionTitle?.ifBlank { null } ?: "改动段落 #${hunk.hunkIndex + 1}",
                            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                            color = c.textPrimary
                        )
                        if (hunk.isProtectedComplex) {
                            Surface(shape = CircleShape, color = c.subtleSurface) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                                ) {
                                    Icon(Icons.Rounded.Lock, null, tint = c.textSecondary, modifier = Modifier.size(12.dp))
                                    Text("受保护结构", style = MaterialTheme.typography.labelSmall, color = c.textSecondary)
                                }
                            }
                        } else {
                            FluentButton(
                                onClick = {
                                    val nextEdit = !isEditingCustom
                                    editingHunks[hunk.id] = nextEdit
                                    if (nextEdit) {
                                        if (customTexts[hunk.id] == null) {
                                            customTexts[hunk.id] = if (chosen == "keepBase") {
                                                hunk.baseText.orEmpty()
                                            } else {
                                                hunk.targetText.orEmpty()
                                            }
                                        }
                                        decisionChoices[hunk.id] = "customText"
                                    }
                                },
                                variant = if (chosen == "customText") FluentButtonVariant.Accent else FluentButtonVariant.Subtle,
                                size = FluentButtonSize.Sm
                            ) {
                                Icon(Icons.Rounded.Edit, null, Modifier.size(13.dp))
                                Text("微调", style = MaterialTheme.typography.labelSmall)
                            }
                        }
                    }

                    if (hunk.isProtectedComplex) {
                        Text(
                            text = hunk.protectionReason ?: "包含复杂排版或表格结构，将自动沿用底稿版本以防损坏。",
                            style = MaterialTheme.typography.bodySmall,
                            color = c.textSecondary
                        )
                    } else {
                        // Clickable Base Option (-)
                        MergeOptionRow(
                            prefix = "− $baseTag",
                            text = hunk.baseText ?: "（此版无该段）",
                            selected = chosen == "keepBase",
                            tintColor = if (isDark) Color(0xFFF87171) else Color(0xFFDC2626),
                            onClick = {
                                decisionChoices[hunk.id] = "keepBase"
                                editingHunks[hunk.id] = false
                            }
                        )
                        // Clickable Target Option (+)
                        MergeOptionRow(
                            prefix = "+ $targetTag",
                            text = hunk.targetText ?: "（此版已删除该段）",
                            selected = chosen == "acceptTarget",
                            tintColor = if (isDark) Color(0xFF4ADE80) else Color(0xFF16A34A),
                            onClick = {
                                decisionChoices[hunk.id] = "acceptTarget"
                                editingHunks[hunk.id] = false
                            }
                        )

                        if (isEditingCustom) {
                            FluentTextField(
                                value = customTexts[hunk.id].orEmpty(),
                                onValueChange = {
                                    customTexts[hunk.id] = it
                                    decisionChoices[hunk.id] = "customText"
                                },
                                label = "自定义合并文本",
                                singleLine = false,
                                maxLines = 5
                            )
                        }
                    }
                }
            }

            // Collapsible Live Merged Preview
            item(key = "merged_preview") {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(M3Radii.MediumShape)
                        .background(paperBg, M3Radii.MediumShape)
                        .fluentCardBorder(M3Radii.MediumShape)
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { previewExpanded = !previewExpanded }
                            .padding(horizontal = 14.dp, vertical = 11.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Text(
                            text = "合并预览",
                            style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                            color = c.textPrimary
                        )
                        Icon(
                            imageVector = if (previewExpanded) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                            contentDescription = if (previewExpanded) "收起预览" else "展开预览",
                            tint = c.textSecondary
                        )
                    }
                    if (previewExpanded) {
                        Box(Modifier.fillMaxWidth().height(0.75.dp).background(c.strokeDivider))
                        Text(
                            text = liveMergedPreview.ifBlank { "（合并结果为空）" },
                            style = MaterialTheme.typography.bodySmall.copy(lineHeight = 22.sp),
                            color = c.textPrimary,
                            modifier = Modifier.padding(14.dp)
                        )
                    }
                }
            }
        }

        // Compact Save Footer
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .background(paperBg)
                .border(0.75.dp, c.strokeDivider)
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                FluentTextField(
                    value = editorName,
                    onValueChange = { editorName = it },
                    placeholder = "修改人（可选）",
                    singleLine = true,
                    modifier = Modifier.weight(1f)
                )
                FluentTextField(
                    value = changeNote,
                    onValueChange = { changeNote = it },
                    placeholder = "备注（可选）",
                    singleLine = true,
                    modifier = Modifier.weight(1.4f)
                )
            }
            FluentButton(
                onClick = {
                    if (isSaving) return@FluentButton
                    isSaving = true
                    coroutineScope.launch {
                        runCatching {
                            store.synthesizeDocumentVersion(
                                baseAssetId = baseId,
                                targetAssetId = targetId,
                                preferTargetAsTemplate = preferTargetTemplate,
                                decisions = effectiveDecisions,
                                editorName = editorName,
                                changeNote = changeNote
                            )
                        }.onSuccess { result ->
                            isSaving = false
                            onSynthesized(result.createdAsset)
                        }.onFailure { err ->
                            isSaving = false
                            store.showToast("合并保存失败：${err.message ?: "请重试"}", tone = AppToastTone.Error)
                        }
                    }
                },
                enabled = !isSaving,
                variant = FluentButtonVariant.Accent,
                size = FluentButtonSize.Md,
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(
                    text = if (isSaving) "正在生成新版本…" else "保存为新版本 (v$nextVersionNum)",
                    style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold)
                )
            }
        }
    }
}

@Composable
private fun MergeOptionRow(
    prefix: String,
    text: String,
    selected: Boolean,
    tintColor: Color,
    onClick: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val bg = if (selected) tintColor.copy(alpha = if (c.isDark) 0.20f else 0.10f) else c.subtleSurface.copy(alpha = 0.45f)
    val borderColor = if (selected) tintColor.copy(alpha = 0.72f) else c.strokeDivider

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(M3Radii.SmallShape)
            .background(bg)
            .border(if (selected) 1.25.dp else 0.5.dp, borderColor, M3Radii.SmallShape)
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Text(
            text = prefix,
            style = MaterialTheme.typography.labelSmall.copy(
                fontFamily = FontFamily.Monospace,
                fontWeight = FontWeight.Bold
            ),
            color = tintColor
        )
        Text(
            text = text,
            style = MaterialTheme.typography.bodySmall.copy(lineHeight = 20.sp),
            color = c.textPrimary,
            modifier = Modifier.weight(1f)
        )
        if (selected) {
            Icon(Icons.Rounded.Check, contentDescription = "已选中", tint = tintColor, modifier = Modifier.size(16.dp))
        }
    }
}

@Composable
private fun DocumentFallbackCard(
    message: String,
    onOpenExternal: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    Box(modifier.padding(24.dp), contentAlignment = Alignment.Center) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(M3Radii.LargeShape)
                .background(c.elevatedSurface, M3Radii.LargeShape)
                .fluentCardBorder(M3Radii.LargeShape)
                .padding(22.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Text(message, style = MaterialTheme.typography.bodyMedium, color = c.textSecondary)
            FluentButton(
                onClick = onOpenExternal,
                variant = FluentButtonVariant.Accent,
                size = FluentButtonSize.Md
            ) {
                Icon(Icons.AutoMirrored.Rounded.OpenInNew, null, Modifier.size(16.dp))
                Text("用其他应用打开", style = MaterialTheme.typography.labelLarge)
            }
        }
    }
}

@Composable
internal fun StudioSegmentedControl(
    options: List<Pair<String, String>>,
    selectedKey: String,
    onSelect: (String) -> Unit,
    equalWidth: Boolean = false,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    Row(
        modifier = modifier
            .clip(CircleShape)
            .background(c.subtleSurface)
            .border(0.75.dp, c.strokeDivider, CircleShape)
            .padding(2.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp)
    ) {
        options.forEach { (key, label) ->
            val selected = selectedKey == key
            Box(
                contentAlignment = Alignment.Center,
                modifier = (if (equalWidth) Modifier.weight(1f) else Modifier)
                    .clip(CircleShape)
                    .background(if (selected) c.elevatedSurface else Color.Transparent)
                    .clickable { onSelect(key) }
                    .padding(horizontal = 12.dp, vertical = 6.dp)
            ) {
                Text(
                    text = label,
                    style = MaterialTheme.typography.labelMedium.copy(
                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal
                    ),
                    color = if (selected) c.textPrimary else c.textSecondary,
                    maxLines = 1
                )
            }
        }
    }
}

private fun copyToClipboard(context: Context, label: String, text: String) {
    val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
    cm?.setPrimaryClip(ClipData.newPlainText(label, text))
}
