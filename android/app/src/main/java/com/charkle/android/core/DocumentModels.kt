package com.charkle.android.core

import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonNames

// ============================================================================
// Wire-Compatible Version Stack & Document Metadata DTOs
// Matches `windows/crates/charkle-types/src/models/{core,document}.rs` 1:1
// ============================================================================

@Serializable
data class AssetVersionStackMetadataDto(
    @SerialName("groupID") val groupId: String,
    val versionNumber: Int = 1,
    @SerialName("parentAssetID") val parentAssetId: String? = null,
    val versionLabel: String? = null,
    val editorName: String? = null,
    val changeNote: String? = null,
    val isPinnedPrimary: Boolean = false
) {
    val displayVersionTag: String
        get() = "v${versionNumber.coerceAtLeast(1)}"
}

@Serializable
data class DocumentDiffSummaryDto(
    @SerialName("comparedToAssetID") val comparedToAssetId: String = "",
    val addedBlocks: Int = 0,
    val removedBlocks: Int = 0,
    val modifiedBlocks: Int = 0,
    val movedBlocks: Int = 0,
    val highRiskNumberChanges: Int = 0,
    val highRiskDateChanges: Int = 0,
    val minimapBuckets: List<Int> = emptyList()
) {
    val totalChangedBlocks: Int
        get() = (addedBlocks.coerceAtLeast(0) +
            removedBlocks.coerceAtLeast(0) +
            modifiedBlocks.coerceAtLeast(0) +
            movedBlocks.coerceAtLeast(0))

    val totalHighRiskChanges: Int
        get() = highRiskNumberChanges.coerceAtLeast(0) + highRiskDateChanges.coerceAtLeast(0)
}

@Serializable
data class DocumentRichMetadataDto(
    val formatFamily: String = "other",
    val wordCount: Int = 0,
    val pageCount: Int = 0,
    val sheetNames: List<String> = emptyList(),
    val hasNativeRevisions: Boolean = false,
    val hasTextLayer: Boolean = true,
    val diffSummary: DocumentDiffSummaryDto? = null
)

// ============================================================================
// Structured Document Inspection Payload
// ============================================================================

@Serializable
data class DocumentTrackRevisionSpanDto(
    val id: String = "",
    val kind: String = "inserted",
    val text: String = "",
    val author: String? = null,
    val dateText: String? = null
)

@Serializable
data class DocumentBlockDto(
    val id: String = "",
    val index: Int = 0,
    val kind: String = "paragraph",
    val headingLevel: Int? = null,
    val sectionTitle: String? = null,
    val text: String = "",
    val tableRows: List<List<String>> = emptyList(),
    val pageNumber: Int? = null,
    val nativeRevisions: List<DocumentTrackRevisionSpanDto> = emptyList(),
    @SerialName("commentIDs") val commentIds: List<String> = emptyList(),
    val isProtectedComplex: Boolean = false,
    val protectionReason: String? = null,
    val xmlParagraphIndex: Int? = null
)

@Serializable
data class SpreadsheetRowDto(
    val id: String = "",
    val rowNumber: Int = 0,
    val values: List<String> = emptyList(),
    val formulasByCol: Map<Int, String> = emptyMap()
)

@Serializable
data class SpreadsheetSheetDto(
    val name: String = "",
    val sheetIndex: Int = 0,
    val headers: List<String> = emptyList(),
    val rows: List<SpreadsheetRowDto> = emptyList(),
    val columnCount: Int = 0,
    val suggestedPrimaryKeyCol: Int? = null
)

@Serializable
data class DocumentCommentDto(
    val id: String = "",
    val author: String = "",
    val dateText: String? = null,
    val text: String = "",
    val anchorBlockIndex: Int? = null,
    val anchorExcerpt: String? = null
)

@Serializable
data class StructuredDocumentPayloadDto(
    @SerialName("assetID") val assetId: String = "",
    val formatFamily: String = "other",
    val title: String = "",
    val authorOrEditor: String? = null,
    val wordCount: Int = 0,
    val pageCount: Int = 0,
    val hasTextLayer: Boolean = true,
    val hasNativeRevisions: Boolean = false,
    val isRedHeaderStyle: Boolean = false,
    val blocks: List<DocumentBlockDto> = emptyList(),
    val sheets: List<SpreadsheetSheetDto> = emptyList(),
    val comments: List<DocumentCommentDto> = emptyList(),
    val plainText: String = ""
)

// ============================================================================
// Version Stack Detection & Mutation
// ============================================================================

@Serializable
data class VersionStackCandidateDto(
    @SerialName("targetGroupID") val targetGroupId: String,
    @SerialName("targetAssetID") val targetAssetId: String,
    val targetTitle: String,
    @SerialName("targetFolderID") val targetFolderId: String? = null,
    val nextVersionNumber: Int = 2,
    val suggestedEditorName: String? = null,
    val suggestedVersionLabel: String? = null,
    val normalizedStem: String = "",
    val similarityScore: Double = 0.0,
    val matchReason: String = "exactStem",
    val existingStackExists: Boolean = false
)

@Serializable
data class VersionStackMutationDto(
    val action: String,
    @SerialName("assetIDs") val assetIds: List<String>,
    @SerialName("targetAssetOrGroupID") val targetAssetOrGroupId: String? = null,
    @SerialName("primaryAssetID") val primaryAssetId: String? = null,
    val editorName: String? = null,
    val changeNote: String? = null,
    val versionLabel: String? = null,
    val pinAsPrimary: Boolean = false,
    val adoptTargetFolder: Boolean = true
) {
    companion object {
        fun join(
            assetId: String,
            targetAssetOrGroupId: String,
            editorName: String? = null,
            changeNote: String? = null,
            versionLabel: String? = null,
            pinAsPrimary: Boolean = true,
            adoptTargetFolder: Boolean = true
        ) = VersionStackMutationDto(
            action = "join",
            assetIds = listOf(assetId),
            targetAssetOrGroupId = targetAssetOrGroupId,
            editorName = editorName,
            changeNote = changeNote,
            versionLabel = versionLabel,
            pinAsPrimary = pinAsPrimary,
            adoptTargetFolder = adoptTargetFolder
        )

        fun create(
            assetIds: List<String>,
            primaryAssetId: String? = null,
            editorName: String? = null,
            changeNote: String? = null
        ) = VersionStackMutationDto(
            action = "create",
            assetIds = assetIds,
            primaryAssetId = primaryAssetId,
            editorName = editorName,
            changeNote = changeNote,
            pinAsPrimary = false,
            adoptTargetFolder = true
        )

        fun setPrimary(assetId: String) = VersionStackMutationDto(
            action = "setPrimary",
            assetIds = listOf(assetId),
            primaryAssetId = assetId,
            pinAsPrimary = true,
            adoptTargetFolder = true
        )

        fun unstack(assetId: String) = VersionStackMutationDto(
            action = "unstack",
            assetIds = listOf(assetId),
            pinAsPrimary = false,
            adoptTargetFolder = true
        )

        fun updateMeta(
            assetId: String,
            versionLabel: String? = null,
            editorName: String? = null,
            changeNote: String? = null
        ) = VersionStackMutationDto(
            action = "updateMeta",
            assetIds = listOf(assetId),
            versionLabel = versionLabel,
            editorName = editorName,
            changeNote = changeNote,
            pinAsPrimary = false,
            adoptTargetFolder = true
        )
    }
}

// ============================================================================
// Multi-Modal Diff & Scheme B 2-Way Merge
// ============================================================================

@Serializable
data class DocumentInlineDiffTokenDto(
    val id: String = "",
    val kind: String = "equal",
    val text: String = "",
    val isHighRiskNumber: Boolean = false,
    val isHighRiskDate: Boolean = false
)

@Serializable
data class DocumentHighRiskValuePairDto(
    val id: String = "",
    val flag: String = "numberOrCurrency",
    val oldValue: String? = null,
    val newValue: String? = null
)

@Serializable
data class DocumentTableCellDiffDto(
    val id: String = "",
    val rowIndex: Int = 0,
    val colIndex: Int = 0,
    val rowKey: String? = null,
    val columnHeader: String? = null,
    val changeKind: String = "unchanged",
    val oldValue: String? = null,
    val newValue: String? = null,
    val oldFormula: String? = null,
    val newFormula: String? = null,
    val riskFlags: List<String> = emptyList()
)

@Serializable
data class DocumentDiffHunkDto(
    val id: String = "",
    val hunkIndex: Int = 0,
    val changeKind: String = "unchanged",
    val blockKind: String = "paragraph",
    val sectionTitle: String? = null,
    val baseBlockIndex: Int? = null,
    val targetBlockIndex: Int? = null,
    val movedFromIndex: Int? = null,
    val movedToIndex: Int? = null,
    val pageNumber: Int? = null,
    val baseText: String? = null,
    val targetText: String? = null,
    val baseTableRows: List<List<String>> = emptyList(),
    val targetTableRows: List<List<String>> = emptyList(),
    val inlineTokens: List<DocumentInlineDiffTokenDto> = emptyList(),
    val tableCellDiffs: List<DocumentTableCellDiffDto> = emptyList(),
    val highRiskPairs: List<DocumentHighRiskValuePairDto> = emptyList(),
    val riskFlags: List<String> = emptyList(),
    val isProtectedComplex: Boolean = false,
    val protectionReason: String? = null,
    @SerialName("baseXMLParagraphIndex") val baseXmlParagraphIndex: Int? = null,
    @SerialName("targetXMLParagraphIndex") val targetXmlParagraphIndex: Int? = null
)

@Serializable
data class SpreadsheetRowDiffDto(
    val id: String = "",
    val changeKind: String = "unchanged",
    val primaryKeyValue: String = "",
    val baseRowNumber: Int? = null,
    val targetRowNumber: Int? = null,
    val baseValues: List<String> = emptyList(),
    val targetValues: List<String> = emptyList(),
    val cellDiffs: List<DocumentTableCellDiffDto> = emptyList(),
    val riskFlags: List<String> = emptyList()
)

@Serializable
data class SpreadsheetSheetDiffDto(
    val sheetName: String = "",
    val changeKind: String = "unchanged",
    val headers: List<String> = emptyList(),
    val primaryKeyCol: Int? = null,
    val primaryKeyHeader: String? = null,
    val candidatePrimaryKeyCols: List<Int> = emptyList(),
    val addedRowCount: Int = 0,
    val removedRowCount: Int = 0,
    val modifiedRowCount: Int = 0,
    val highRiskCellCount: Int = 0,
    val rowDiffs: List<SpreadsheetRowDiffDto> = emptyList()
)

@Serializable
data class DocumentCommentDiffDto(
    val id: String = "",
    val changeKind: String = "unchanged",
    val comment: DocumentCommentDto = DocumentCommentDto()
)

@Serializable
data class DocumentMergeDecisionDto(
    @SerialName("hunkID") val hunkId: String,
    val choice: String,
    val customText: String? = null
)

@OptIn(ExperimentalSerializationApi::class)
@Serializable
data class DocumentComparisonReportDto(
    @SerialName("baseAssetID") val baseAssetId: String = "",
    @SerialName("targetAssetID") val targetAssetId: String = "",
    val baseTitle: String = "",
    val targetTitle: String = "",
    val formatFamily: String = "other",
    val summary: DocumentDiffSummaryDto = DocumentDiffSummaryDto(),
    val hunks: List<DocumentDiffHunkDto> = emptyList(),
    val sheetDiffs: List<SpreadsheetSheetDiffDto> = emptyList(),
    val commentDiffs: List<DocumentCommentDiffDto> = emptyList(),
    @JsonNames("usedOcr", "usedOCR") val usedOcr: Boolean = false,
    val supportsVisualPageOverlay: Boolean = false,
    val canSynthesizeTwoWay: Boolean = false,
    val synthesisUnavailableReason: String? = null
)

@Serializable
data class SynthesizeDocumentResultDto(
    val createdAsset: AssetDto,
    val updatedStackAssets: List<AssetDto> = emptyList()
)

// ============================================================================
// Material Package (.eaglepack) & PureRef (.pur) Import/Export DTOs
// ============================================================================

@Serializable
data class MaterialPackageImportResultDto(
    val packageName: String = "",
    val importedAssetCount: Int = 0,
    val createdFolderCount: Int = 0,
    @SerialName("rootFolderID") val rootFolderId: String? = null,
    val skippedDeletedCount: Int = 0,
    val skippedMissingCount: Int = 0
)

@Serializable
data class PureRefImportResultDto(
    val sceneName: String = "",
    val formatVersion: String = "",
    val usedFallbackExtraction: Boolean = false,
    val importedAssets: List<AssetDto> = emptyList(),
    @SerialName("rootFolderID") val rootFolderId: String? = null,
    @SerialName("createdBoardID") val createdBoardId: String? = null,
    val createdBoardTitle: String? = null,
    val importedNoteCount: Int = 0,
    val skippedMissingLinkCount: Int = 0
)

@Serializable
data class PureRefExportReportDto(
    val filePath: String = "",
    val imageCount: Int = 0,
    val placementCount: Int = 0,
    val noteCount: Int = 0,
    val skippedCount: Int = 0,
    val byteCount: Int = 0
)

// ============================================================================
// Format Detection, Card Preview & Version Stack Domain Helpers
// Zero middle dots (`·`) in all visible UI strings!
// ============================================================================

private val WORD_DOCUMENT_EXT_RE = Regex("\\.(docx|docm|doc|odt|wps|rtf)$", RegexOption.IGNORE_CASE)
private val SPREADSHEET_EXT_RE = Regex("\\.(xlsx|xlsm|xls|xlsb|ods|et|csv|tsv)$", RegexOption.IGNORE_CASE)
private val PRESENTATION_EXT_RE = Regex("\\.(pptx|pptm|ppsx|ppt|pps|odp|dps|key)$", RegexOption.IGNORE_CASE)
private val MARKDOWN_EXT_RE = Regex("\\.(md|markdown|mdx)$", RegexOption.IGNORE_CASE)
private val ALPHA_CAPABLE_EXT_RE = Regex(
    "\\.(png|svg|webp|gif|apng|ico|tif|tiff|psd|ai|sketch|fig|eps)$",
    RegexOption.IGNORE_CASE
)
private val FILE_EXT_RE = Regex("\\.([a-z0-9]{1,12})$", RegexOption.IGNORE_CASE)
private val LEADING_VERSION_PREFIX_RE = Regex(
    "^(?:v|ver|version)\\s*\\d+(?:\\.\\d+)?(?![A-Za-z0-9])[\\s·•:：\\-—_]*",
    RegexOption.IGNORE_CASE
)

private val BOILERPLATE_VERSION_STRINGS = setOf(
    "基于差异审阅合成",
    "本机",
    "初稿",
    "修订版"
)

data class DocumentFormatVisual(
    val ext: String,
    val isWord: Boolean,
    val isSpreadsheet: Boolean,
    val isPresentation: Boolean,
    val isPdf: Boolean,
    val isMarkdown: Boolean,
    val accentArgb: Long
)

data class DocumentPreviewSummary(
    val articleHeading: String?,
    val paragraphs: List<String>
)

fun isPdfDocument(asset: AssetDto): Boolean {
    return asset.mimeType.equals("application/pdf", ignoreCase = true) ||
        asset.fileName.endsWith(".pdf", ignoreCase = true)
}

fun isSwatchAsset(asset: AssetDto): Boolean {
    return asset.fileName.endsWith(".swatch", ignoreCase = true)
}

fun isWordDocumentAsset(asset: AssetDto): Boolean {
    if (asset.mediaKind != "document") return false
    if (WORD_DOCUMENT_EXT_RE.containsMatchIn(asset.fileName)) return true
    val mime = asset.mimeType.lowercase(Locale.ROOT)
    return mime.contains("wordprocessingml") ||
        mime == "application/msword" ||
        mime == "application/vnd.oasis.opendocument.text" ||
        mime == "application/rtf"
}

fun isSpreadsheetAsset(asset: AssetDto): Boolean {
    if (asset.mediaKind != "document") return false
    if (SPREADSHEET_EXT_RE.containsMatchIn(asset.fileName)) return true
    val mime = asset.mimeType.lowercase(Locale.ROOT)
    return mime.contains("spreadsheetml") ||
        mime == "application/vnd.ms-excel" ||
        mime == "application/vnd.oasis.opendocument.spreadsheet" ||
        mime == "text/csv" ||
        mime == "text/tab-separated-values"
}

fun isPresentationAsset(asset: AssetDto): Boolean {
    if (asset.mediaKind != "document") return false
    if (PRESENTATION_EXT_RE.containsMatchIn(asset.fileName)) return true
    val mime = asset.mimeType.lowercase(Locale.ROOT)
    return mime.contains("presentationml") ||
        mime == "application/vnd.ms-powerpoint" ||
        mime == "application/vnd.oasis.opendocument.presentation"
}

fun isMarkdownDocument(asset: AssetDto): Boolean {
    if (asset.mediaKind != "document") return false
    if (asset.richMetadata?.isMarkdown == true) return true
    if (MARKDOWN_EXT_RE.containsMatchIn(asset.fileName)) return true
    val mime = asset.mimeType.lowercase(Locale.ROOT)
    return mime == "text/markdown" || mime == "text/x-markdown"
}

fun documentFormatLabel(asset: AssetDto): String {
    if (isPdfDocument(asset)) return "PDF"
    if (isSwatchAsset(asset)) return "SWATCH"
    val fromExt = FILE_EXT_RE.find(asset.fileName)?.groupValues?.getOrNull(1)?.uppercase(Locale.ROOT)
    if (!fromExt.isNullOrBlank()) return fromExt
    return when (asset.richMetadata?.document?.formatFamily) {
        "docx" -> "DOCX"
        "xlsx" -> "XLSX"
        "pptx" -> "PPTX"
        "pdf" -> "PDF"
        "markdown" -> "MD"
        "plainText" -> "TXT"
        "legacyOffice" -> "DOC"
        "epub" -> "EPUB"
        "ofd" -> "OFD"
        else -> if (asset.richMetadata?.isMarkdown == true) "MD" else "DOC"
    }
}

fun isInlineDocumentCardAsset(asset: AssetDto): Boolean {
    if (asset.mediaKind != "document") return false
    if (isSwatchAsset(asset)) return false
    return !isPdfDocument(asset)
}

fun isAlphaCapableMediaAsset(asset: AssetDto): Boolean {
    if (asset.mediaKind != "image" &&
        asset.mediaKind != "animatedImage" &&
        asset.mediaKind != "designFile"
    ) {
        return false
    }
    if (ALPHA_CAPABLE_EXT_RE.containsMatchIn(asset.fileName)) return true
    val mime = asset.mimeType.lowercase(Locale.ROOT)
    return mime == "image/png" ||
        mime == "image/svg+xml" ||
        mime == "image/webp" ||
        mime == "image/gif" ||
        mime == "image/x-icon" ||
        mime == "image/vnd.microsoft.icon"
}

fun hasAssetPixelDimensions(asset: AssetDto): Boolean {
    return asset.mediaKind != "document" && asset.pixelWidth > 0 && asset.pixelHeight > 0
}

fun mediaKindDisplayLabel(kind: String): String = when (kind) {
    "image" -> "图片"
    "animatedImage" -> "动图"
    "video" -> "视频"
    "audio" -> "音频"
    "document" -> "文档"
    "webBookmark" -> "网页"
    "designFile" -> "设计文件"
    "model3D" -> "3D 模型"
    else -> kind
}

fun resolveDocumentFormatVisual(asset: AssetDto): DocumentFormatVisual {
    val isWord = isWordDocumentAsset(asset)
    val isSheet = isSpreadsheetAsset(asset)
    val isPpt = isPresentationAsset(asset)
    val isPdf = isPdfDocument(asset)
    val isMd = isMarkdownDocument(asset)
    val ext = when {
        isMd -> "MD"
        isPdf -> "PDF"
        else -> documentFormatLabel(asset).ifBlank { "DOC" }.take(6)
    }
    val accentArgb = when {
        isWord -> 0xFF2B579AL
        isSheet -> 0xFF23985BL
        isPpt -> 0xFFD67B2BL
        isPdf -> 0xFFD44840L
        else -> 0xFF2A60E0L
    }
    return DocumentFormatVisual(
        ext = ext,
        isWord = isWord,
        isSpreadsheet = isSheet,
        isPresentation = isPpt,
        isPdf = isPdf,
        isMarkdown = isMd,
        accentArgb = accentArgb
    )
}

private fun cleanLineForCard(line: String, isMarkdown: Boolean): String {
    var cleaned = line.replace(Regex("\\t+"), " ").replace(Regex("\\s+"), " ").trim()
    if (cleaned.isEmpty()) return ""
    if (isMarkdown) {
        cleaned = cleaned
            .replace(Regex("^#{1,6}\\s+"), "")
            .replace(Regex("^>\\s+"), "")
            .replace(Regex("^[-*+]\\s+"), "• ")
            .replace(Regex("\\*\\*([^*]+)\\*\\*"), "$1")
            .replace(Regex("__([^_]+)__"), "$1")
            .replace(Regex("`([^`]+)`"), "$1")
            .trim()
    }
    return cleaned
}

private fun normalizeComparableTitle(value: String): String {
    return value
        .replace(Regex("\\.[a-z0-9]{1,8}$", RegexOption.IGNORE_CASE), "")
        .replace(Regex("[\\s\\-_]+"), "")
        .lowercase(Locale.ROOT)
}

fun extractDocumentPreviewSummary(
    rawText: String,
    assetTitle: String,
    isMarkdown: Boolean = false
): DocumentPreviewSummary {
    val lines = rawText
        .replace("\r\n", "\n")
        .replace("\r", "\n")
        .split('\n')
        .map { cleanLineForCard(it, isMarkdown) }
        .filter { it.isNotEmpty() }

    if (lines.isEmpty()) {
        return DocumentPreviewSummary(articleHeading = null, paragraphs = emptyList())
    }

    val normalizedTitle = normalizeComparableTitle(assetTitle)
    var startIndex = 0
    var articleHeading: String? = null
    val first = lines[0]
    val firstNorm = normalizeComparableTitle(first)
    if (normalizedTitle.isNotEmpty() && firstNorm == normalizedTitle && lines.size > 1) {
        startIndex = 1
    }
    if (startIndex + 1 < lines.size) {
        val candidate = lines[startIndex]
        if (candidate.length <= 44 && !Regex("[。！？.!?；;]$").containsMatchIn(candidate)) {
            articleHeading = candidate
            startIndex += 1
        }
    }

    val paragraphs = lines.subList(startIndex, minOf(lines.size, startIndex + 6))
    if (paragraphs.isEmpty() && articleHeading != null) {
        return DocumentPreviewSummary(articleHeading = null, paragraphs = listOf(articleHeading))
    }
    return DocumentPreviewSummary(articleHeading = articleHeading, paragraphs = paragraphs)
}

fun strippingRedundantVersionPrefix(raw: String): String {
    var current = raw.trim()
    repeat(4) {
        if (current.isEmpty()) return@repeat
        val next = current.replace(LEADING_VERSION_PREFIX_RE, "").trim()
        if (next == current) return@repeat
        current = next
    }
    return current
}

fun cleanVersionTimelineNote(
    changeNote: String?,
    versionLabel: String?
): String? {
    for (rawCandidate in listOf(changeNote, versionLabel)) {
        if (rawCandidate.isNullOrBlank()) continue
        var cleaned = strippingRedundantVersionPrefix(rawCandidate).trim()
        if ((cleaned.startsWith("(") && cleaned.endsWith(")")) ||
            (cleaned.startsWith("（") && cleaned.endsWith("）"))
        ) {
            cleaned = cleaned.substring(1, cleaned.length - 1).trim()
        }
        if (cleaned.isEmpty() || cleaned.contains("净版") || cleaned in BOILERPLATE_VERSION_STRINGS) {
            continue
        }
        return cleaned
    }
    return null
}

fun cleanVersionEditorName(
    rawEditor: String?,
    alreadyShownNote: String? = null
): String? {
    if (rawEditor.isNullOrBlank()) return null
    val trimmed = rawEditor.trim()
    if (trimmed.isEmpty() || trimmed.contains("净版") || trimmed in BOILERPLATE_VERSION_STRINGS) {
        return null
    }
    if (!alreadyShownNote.isNullOrBlank() && trimmed.equals(alreadyShownNote, ignoreCase = true)) {
        return null
    }
    return trimmed
}

fun sortedVersionStack(siblings: List<AssetDto>): List<AssetDto> {
    return siblings.sortedWith(
        compareBy<AssetDto>(
            { it.richMetadata?.versionStack?.versionNumber ?: 1 },
            { it.createdAt },
            { it.id }
        )
    )
}

fun resolvePrimaryVersionAsset(siblings: List<AssetDto>): AssetDto? {
    if (siblings.isEmpty()) return null
    val ordered = sortedVersionStack(siblings)
    return ordered.lastOrNull { it.richMetadata?.versionStack?.isPinnedPrimary == true }
        ?: ordered.lastOrNull()
}

fun newerThanPrimaryCount(siblings: List<AssetDto>): Int {
    val primary = resolvePrimaryVersionAsset(siblings) ?: return 0
    val primaryVer = primary.richMetadata?.versionStack?.versionNumber ?: return 0
    return siblings.count { (it.richMetadata?.versionStack?.versionNumber ?: 0) > primaryVer }
}

fun totalDiffChangedBlocks(summary: DocumentDiffSummaryDto?): Int {
    return summary?.totalChangedBlocks ?: 0
}

fun areMediaKindsStackCompatible(a: String, b: String): Boolean {
    if (a == b) return true
    val visual = setOf("image", "animatedImage", "designFile")
    return a in visual && b in visual
}

fun formatVersionShortTimestamp(cocoaSeconds: Double?): String {
    if (cocoaSeconds == null || !cocoaSeconds.isFinite() || cocoaSeconds == 0.0) return "—"
    val ms = ((cocoaSeconds + COCOA_EPOCH_OFFSET_SECONDS) * 1000.0).toLong()
    val fmt = SimpleDateFormat("MM-dd HH:mm", Locale.US)
    return fmt.format(Date(ms))
}

fun formatCompactSpecText(asset: AssetDto): String {
    val doc = asset.richMetadata?.document
    if (asset.mediaKind == "document" && !isSwatchAsset(asset)) {
        val parts = mutableListOf<String>()
        val fmtLabel = documentFormatLabel(asset)
        if (fmtLabel.isNotBlank()) parts += fmtLabel
        if (doc != null) {
            if (doc.sheetNames.isNotEmpty()) {
                parts += "${doc.sheetNames.size} 表"
            } else if (doc.pageCount > 0 && (isPdfDocument(asset) || isPresentationAsset(asset))) {
                parts += "${doc.pageCount} 页"
            }
            if (doc.wordCount > 0) {
                parts += if (doc.wordCount >= 10000) {
                    String.format(Locale.US, "%.1f 万字", doc.wordCount / 10000.0)
                } else {
                    "${doc.wordCount} 字"
                }
            }
        }
        if (parts.size <= 1 && asset.fileSizeBytes > 0) {
            parts += formatFileSizeShort(asset.fileSizeBytes)
        }
        return parts.joinToString(" / ")
    }
    if (asset.mediaKind == "audio") {
        val parts = mutableListOf<String>()
        val ext = documentFormatLabel(asset)
        if (ext.isNotBlank()) parts += ext
        formatVideoDurationText(asset.durationSeconds)?.let { parts += it }
        if (asset.fileSizeBytes > 0) parts += formatFileSizeShort(asset.fileSizeBytes)
        return parts.joinToString(" / ")
    }
    if (asset.mediaKind == "model3D") {
        val parts = mutableListOf<String>()
        val fmt = (asset.richMetadata?.model3DFormat ?: documentFormatLabel(asset)).uppercase(Locale.ROOT)
        if (fmt.isNotBlank()) parts += fmt
        if (asset.fileSizeBytes > 0) parts += formatFileSizeShort(asset.fileSizeBytes)
        return parts.joinToString(" / ")
    }
    val parts = mutableListOf<String>()
    if (hasAssetPixelDimensions(asset)) {
        parts += "${asset.pixelWidth}×${asset.pixelHeight}"
    }
    if (asset.mediaKind == "video") {
        formatVideoDurationText(asset.durationSeconds)?.let { parts += it }
    }
    if (asset.fileSizeBytes > 0) {
        parts += formatFileSizeShort(asset.fileSizeBytes)
    }
    return parts.joinToString(" / ")
}

fun formatFileSizeShort(bytes: Long): String {
    if (bytes <= 0L) return "0 B"
    val kb = bytes / 1024.0
    if (kb < 1024.0) return String.format(Locale.US, "%.0f KB", kb.coerceAtLeast(1.0))
    val mb = kb / 1024.0
    if (mb < 1024.0) return String.format(Locale.US, "%.1f MB", mb)
    val gb = mb / 1024.0
    return String.format(Locale.US, "%.2f GB", gb)
}

fun previewMergedDocumentText(
    report: DocumentComparisonReportDto,
    preferTargetAsTemplate: Boolean,
    decisions: List<DocumentMergeDecisionDto>
): String {
    val byHunk = decisions.associateBy { it.hunkId }
    val defaultChoice = if (preferTargetAsTemplate) "acceptTarget" else "keepBase"
    val lines = mutableListOf<String>()
    for (hunk in report.hunks) {
        if (hunk.isProtectedComplex) {
            val fallback = if (preferTargetAsTemplate) {
                hunk.targetText ?: hunk.baseText
            } else {
                hunk.baseText ?: hunk.targetText
            }
            if (fallback != null) lines += fallback
            continue
        }
        val decision = byHunk[hunk.id]
        val choice = decision?.choice ?: defaultChoice
        when (choice) {
            "keepBase" -> hunk.baseText?.let { lines += it }
            "acceptTarget" -> hunk.targetText?.let { lines += it }
            "customText" -> decision?.customText?.let { lines += it }
        }
    }
    return lines.joinToString("\n\n")
}

fun buildVersionStacksByGroupId(pool: List<AssetDto>): Map<String, List<AssetDto>> {
    val grouped = linkedMapOf<String, MutableList<AssetDto>>()
    for (asset in pool) {
        val gid = asset.richMetadata?.versionStack?.groupId ?: continue
        grouped.getOrPut(gid) { mutableListOf() }.add(asset)
    }
    return grouped.mapValues { (_, list) -> sortedVersionStack(list) }
}

fun getVersionStackSiblingsFromPool(
    pool: List<AssetDto>,
    assetId: String
): List<AssetDto> {
    val target = pool.firstOrNull { it.id == assetId } ?: return emptyList()
    val gid = target.richMetadata?.versionStack?.groupId ?: return listOf(target)
    val siblings = pool.filter {
        it.richMetadata?.versionStack?.groupId == gid && it.isTrashed == target.isTrashed
    }
    return if (siblings.isNotEmpty()) sortedVersionStack(siblings) else listOf(target)
}

fun foldVersionStackedAssets(
    rawAssets: List<AssetDto>,
    allAssets: List<AssetDto>,
    scope: String = "allItems"
): List<AssetDto> = foldVersionStackedAssets(
    rawAssets, buildVersionStacksByGroupId(allAssets.ifEmpty { rawAssets }), scope
)

fun foldVersionStackedAssets(
    rawAssets: List<AssetDto>,
    allByGroup: Map<String, List<AssetDto>>,
    scope: String
): List<AssetDto> {
    if (rawAssets.isEmpty()) return emptyList()
    val inListByGroup = linkedMapOf<String, MutableList<AssetDto>>()
    for (item in rawAssets) {
        val gid = item.richMetadata?.versionStack?.groupId ?: continue
        inListByGroup.getOrPut(gid) { mutableListOf() }.add(item)
    }
    if (inListByGroup.isEmpty()) return rawAssets

    val emittedGroups = hashSetOf<String>()
    val out = mutableListOf<AssetDto>()

    for (item in rawAssets) {
        val gid = item.richMetadata?.versionStack?.groupId
        if (gid == null) {
            out += item
            continue
        }
        if (!emittedGroups.add(gid)) continue

        val inListMembers = inListByGroup[gid] ?: listOf(item)
        val allMembers = allByGroup[gid] ?: inListMembers
        val scopeCompatible = allMembers.filter { member ->
            when (scope) {
                "trash" -> member.isTrashed
                "inbox" -> !member.isTrashed && member.folderId == null
                else -> !member.isTrashed
            }
        }
        val inListIds = inListMembers.mapTo(hashSetOf()) { it.id }
        val candidatePrimary = resolvePrimaryVersionAsset(scopeCompatible)
        val chosen = if (candidatePrimary != null &&
            (scope == "allItems" || scope == "inbox" || candidatePrimary.id in inListIds)
        ) {
            candidatePrimary
        } else {
            resolvePrimaryVersionAsset(inListMembers) ?: item
        }
        out += chosen
    }
    return out
}

/**
 * Fallback MIME-to-extension mapping for Office, Markdown, EPUB, 3D, Design, and Archive formats
 * where Android's `MimeTypeMap.getExtensionFromMimeType` often returns `null`.
 */
fun extensionFromMimeFallback(mimeType: String?): String? {
    val clean = mimeType?.trim()?.lowercase(Locale.ROOT)?.substringBefore(';')?.trim() ?: return null
    return when (clean) {
        "application/pdf" -> "pdf"
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document" -> "docx"
        "application/vnd.ms-word.document.macroenabled.12" -> "docm"
        "application/msword" -> "doc"
        "application/vnd.oasis.opendocument.text" -> "odt"
        "application/rtf", "text/rtf" -> "rtf"
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" -> "xlsx"
        "application/vnd.ms-excel.sheet.macroenabled.12" -> "xlsm"
        "application/vnd.ms-excel" -> "xls"
        "application/vnd.oasis.opendocument.spreadsheet" -> "ods"
        "text/csv", "application/csv" -> "csv"
        "text/tab-separated-values" -> "tsv"
        "application/vnd.openxmlformats-officedocument.presentationml.presentation" -> "pptx"
        "application/vnd.ms-powerpoint.presentation.macroenabled.12" -> "pptm"
        "application/vnd.ms-powerpoint" -> "ppt"
        "application/vnd.oasis.opendocument.presentation" -> "odp"
        "text/markdown", "text/x-markdown" -> "md"
        "text/plain" -> "txt"
        "application/json" -> "json"
        "application/x-yaml", "text/yaml" -> "yaml"
        "application/epub+zip" -> "epub"
        "image/svg+xml" -> "svg"
        "image/png" -> "png"
        "image/jpeg" -> "jpg"
        "image/webp" -> "webp"
        "image/gif" -> "gif"
        "image/heic" -> "heic"
        "image/heif" -> "heif"
        "image/avif" -> "avif"
        "image/tiff" -> "tiff"
        "image/vnd.adobe.photoshop", "application/x-photoshop" -> "psd"
        "video/mp4" -> "mp4"
        "video/quicktime" -> "mov"
        "video/webm" -> "webm"
        "video/x-matroska" -> "mkv"
        "audio/mpeg" -> "mp3"
        "audio/wav", "audio/x-wav" -> "wav"
        "audio/flac" -> "flac"
        "audio/mp4", "audio/x-m4a" -> "m4a"
        "audio/ogg" -> "ogg"
        "audio/aac" -> "aac"
        "model/gltf-binary" -> "glb"
        "model/gltf+json" -> "gltf"
        "model/obj", "application/x-tgif" -> "obj"
        "model/stl", "application/sla" -> "stl"
        "model/vnd.usdz+zip" -> "usdz"
        else -> null
    }
}

fun resolveMimeTypeForAsset(asset: AssetDto, resolvedFileName: String? = null): String {
    val existing = asset.mimeType.trim()
    if (existing.isNotEmpty() && existing != "application/octet-stream" && existing != "*/*") {
        return existing
    }
    val ext = FILE_EXT_RE.find(asset.fileName)?.groupValues?.getOrNull(1)?.lowercase(Locale.ROOT)
        ?: resolvedFileName?.let { FILE_EXT_RE.find(it)?.groupValues?.getOrNull(1)?.lowercase(Locale.ROOT) }
    return when (ext) {
        "png" -> "image/png"
        "jpg", "jpeg" -> "image/jpeg"
        "webp" -> "image/webp"
        "gif" -> "image/gif"
        "heic" -> "image/heic"
        "heif" -> "image/heif"
        "avif" -> "image/avif"
        "bmp" -> "image/bmp"
        "tif", "tiff" -> "image/tiff"
        "pdf" -> "application/pdf"
        "docx" -> "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        "doc" -> "application/msword"
        "odt" -> "application/vnd.oasis.opendocument.text"
        "rtf" -> "application/rtf"
        "xlsx" -> "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        "xls" -> "application/vnd.ms-excel"
        "ods" -> "application/vnd.oasis.opendocument.spreadsheet"
        "csv" -> "text/csv"
        "pptx" -> "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        "ppt" -> "application/vnd.ms-powerpoint"
        "odp" -> "application/vnd.oasis.opendocument.presentation"
        "md", "markdown" -> "text/markdown"
        "txt", "log", "json", "yaml", "yml", "toml", "xml", "ini" -> "text/plain"
        "epub" -> "application/epub+zip"
        "svg" -> "image/svg+xml"
        "psd" -> "image/vnd.adobe.photoshop"
        "ai", "eps" -> "application/postscript"
        "sketch", "fig", "xd" -> "application/octet-stream"
        "glb" -> "model/gltf-binary"
        "gltf" -> "model/gltf+json"
        "obj" -> "model/obj"
        "stl" -> "model/stl"
        "usdz" -> "model/vnd.usdz+zip"
        "mp3" -> "audio/mpeg"
        "wav" -> "audio/wav"
        "flac" -> "audio/flac"
        "m4a", "aac" -> "audio/mp4"
        "ogg", "opus" -> "audio/ogg"
        "mp4", "m4v" -> "video/mp4"
        "mov" -> "video/quicktime"
        "mkv" -> "video/x-matroska"
        "webm" -> "video/webm"
        else -> "*/*"
    }
}

fun sanitizeImportedFileName(rawName: String?, mimeType: String?): String {
    val base = rawName
        ?.substringAfterLast('/')
        ?.substringAfterLast('\\')
        ?.replace(Regex("[\\u0000-\\u001F]"), "")
        ?.trim()
        .orEmpty()
    val safeBase = if (base.isEmpty() || base == "." || base == "..") {
        "import_${System.currentTimeMillis()}"
    } else {
        base
    }
    if (FILE_EXT_RE.containsMatchIn(safeBase)) return safeBase
    val ext = extensionFromMimeFallback(mimeType)
    return if (!ext.isNullOrBlank()) "$safeBase.$ext" else safeBase
}
