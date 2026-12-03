package com.charkle.android.core

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

@Serializable
data class LabColorDto(
    val hex: String,
    val l: Double = 50.0,
    val a: Double = 0.0,
    val b: Double = 0.0,
    val proportion: Double = 1.0
)

@Serializable
data class PhotoExifDto(
    val cameraMake: String? = null,
    val cameraModel: String? = null,
    val lensModel: String? = null,
    val capturedAt: String? = null,
    @SerialName("exposureTime") val exposureTime: String? = null,
    @SerialName("fNumber") val apertureFNumber: Double? = null,
    @SerialName("iso") val isoSpeed: Int? = null,
    @SerialName("focalLengthMM") val focalLengthMm: Double? = null,
    val focalLength35mm: Int? = null,
    @SerialName("colorProfile") val colorSpace: String? = null
) {
    val hasMeaningfulCameraInfo: Boolean
        get() = !cameraMake.isNullOrBlank() ||
            !cameraModel.isNullOrBlank() ||
            !lensModel.isNullOrBlank() ||
            !capturedAt.isNullOrBlank() ||
            !exposureTime.isNullOrBlank() ||
            focalLengthMm != null ||
            apertureFNumber != null ||
            isoSpeed != null
}

@Serializable
data class AiGenerationDto(
    val generator: String? = null,
    val prompt: String? = null,
    val negativePrompt: String? = null,
    val modelName: String? = null,
    val sampler: String? = null,
    val steps: Int? = null,
    val cfgScale: Double? = null,
    val seed: String? = null,
    val loras: List<String> = emptyList()
) {
    val hasContent: Boolean
        get() = !prompt.isNullOrBlank() || !modelName.isNullOrBlank() || !generator.isNullOrBlank()
}

@Serializable
data class SocialMediaAttachmentDto(
    val id: String = "",
    val kind: String = "photo",
    val url: String = "",
    @SerialName("thumbnailURL") val thumbnailUrl: String? = null
)

@Serializable
data class SocialPostDto(
    val platform: String = "x",
    val authorName: String? = null,
    val authorHandle: String? = null,
    @SerialName("authorAvatarURL") val authorAvatarUrl: String? = null,
    val publishedAtText: String? = null,
    @SerialName("bodyText") val text: String? = null,
    val quotedAuthor: String? = null,
    val quotedText: String? = null,
    val articleTitle: String? = null,
    @SerialName("mediaURLs") val mediaUrls: List<String> = emptyList(),
    @SerialName("mediaThumbnailURLs") val mediaThumbnailUrls: List<String> = emptyList(),
    val attachments: List<SocialMediaAttachmentDto> = emptyList(),
    val hasVideo: Boolean = false,
    @SerialName("videoURL") val videoUrl: String? = null,
    val replyCount: Long? = null,
    val repostCount: Long? = null,
    val likeCount: Long? = null,
    val viewCount: Long? = null,
    @SerialName("originalURL") val originalUrl: String? = null,
    val mediaFetchFailed: Boolean = false,
    val videoDurationSeconds: Double? = null,
    val videoSummary: String? = null,
    val videoOutline: List<String> = emptyList(),
    @SerialName("videoID") val videoId: String? = null,
    @SerialName("videoCID") val videoCid: Long? = null
) {
    fun effectiveAttachments(): List<SocialMediaAttachmentDto> {
        if (attachments.isNotEmpty()) return attachments
        val items = mutableListOf<SocialMediaAttachmentDto>()
        val seen = mutableSetOf<String>()
        videoUrl?.trim()?.takeIf { it.isNotEmpty() }?.let { v ->
            seen.add(v)
            items.add(
                SocialMediaAttachmentDto(
                    id = "video-0",
                    kind = "video",
                    url = v,
                    thumbnailUrl = mediaThumbnailUrls.firstOrNull()
                )
            )
        }
        mediaUrls.forEachIndexed { idx, raw ->
            val clean = raw.trim()
            if (clean.isEmpty() || !seen.add(clean)) return@forEachIndexed
            val lower = clean.lowercase()
            val isVid = lower.contains(".mp4") ||
                lower.contains(".m3u8") ||
                lower.contains("/ext_tw_video/") ||
                lower.contains("/amplify_video/") ||
                lower.contains("video.twimg.com") ||
                lower.contains("douyinvod.com") ||
                lower.contains("/aweme/v1/play/")
            items.add(
                SocialMediaAttachmentDto(
                    id = "media-$idx",
                    kind = if (isVid) "video" else "photo",
                    url = clean,
                    thumbnailUrl = mediaThumbnailUrls.getOrNull(idx)
                )
            )
        }
        return items
    }
}

@Serializable
data class GitHubRepoDto(
    val owner: String = "",
    val repo: String = "",
    val fullName: String = "",
    val description: String? = null,
    val stars: Long? = null,
    val forks: Long? = null,
    val language: String? = null,
    val topics: List<String> = emptyList(),
    @SerialName("homepageURL") val homepageUrl: String? = null
)

@Serializable
data class WebPageRichMetadataDto(
    val siteName: String? = null,
    val authorName: String? = null,
    val publishedAtText: String? = null,
    val summary: String? = null,
    val attachments: List<SocialMediaAttachmentDto> = emptyList(),
    val hasVideo: Boolean = false,
    val durationSeconds: Double? = null,
    @SerialName("canonicalURL") val canonicalUrl: String? = null
)

@Serializable
data class VideoClipAnnotationDto(
    val id: String,
    val startSeconds: Double = 0.0,
    val endSeconds: Double = 0.0,
    val title: String? = null,
    val note: String = "",
    val colorHex: String? = null,
    val hasThumbnail: Boolean = false,
    val createdAt: Double = 0.0,
    val updatedAt: Double = 0.0
)

@Serializable
data class VideoClipAnnotationInputDto(
    val id: String? = null,
    val startSeconds: Double,
    val endSeconds: Double,
    val title: String? = null,
    val note: String = "",
    val colorHex: String? = null,
    val removeThumbnail: Boolean = false
)

@Serializable
data class AssetRichMetadataDto(
    val githubRepo: GitHubRepoDto? = null,
    val socialPost: SocialPostDto? = null,
    val webPage: WebPageRichMetadataDto? = null,
    val photoExif: PhotoExifDto? = null,
    val aiGeneration: AiGenerationDto? = null,
    val textExcerpt: String? = null,
    val isMarkdown: Boolean = false,
    val model3DFormat: String? = null,
    val videoClipAnnotations: List<VideoClipAnnotationDto> = emptyList(),
    val versionStack: AssetVersionStackMetadataDto? = null,
    val document: DocumentRichMetadataDto? = null
)

@Serializable
data class AssetDto(
    val id: String,
    val title: String,
    val fileName: String = "",
    @SerialName("folderID") val folderId: String? = null,
    @SerialName("driveFileID") val driveFileId: String? = null,
    val contentHash: String = "",
    val mediaKind: String = "image",
    val mimeType: String = "image/jpeg",
    val fileSizeBytes: Long = 0,
    val pixelWidth: Int = 1200,
    val pixelHeight: Int = 900,
    val durationSeconds: Double? = null,
    val waveformPeaks: List<Float> = emptyList(),
    @SerialName("sourceURL") val sourceUrl: String? = null,
    val sourceDomain: String? = null,
    val notes: String = "",
    val tags: List<String> = emptyList(),
    val suggestedTags: List<String> = emptyList(),
    val aiDescription: String? = null,
    val ocrText: String? = null,
    val dominantColors: List<LabColorDto> = emptyList(),
    val rating: Int = 0,
    val pinnedOffline: Boolean = false,
    val isLocalOriginalCached: Boolean = false,
    val isTrashed: Boolean = false,
    val createdAt: Double = 0.0,
    val updatedAt: Double = 0.0,
    @SerialName("updatedHLC") val updatedHlc: Long = 0L,
    val lastOpenedAt: Double? = null,
    val richMetadata: AssetRichMetadataDto? = null
) {
    val aspectRatio: Float
        get() = if (pixelWidth > 0 && pixelHeight > 0) {
            (pixelWidth.toFloat() / pixelHeight.toFloat()).coerceIn(0.45f, 2.4f)
        } else {
            1.0f
        }

    val isInInbox: Boolean
        get() = folderId == null && !isTrashed

    val primarySwatchHex: String?
        get() = dominantColors.firstOrNull()?.hex

    val displayTypeLabel: String
        get() = when {
            richMetadata?.socialPost != null -> when (richMetadata.socialPost.platform.lowercase()) {
                "xiaohongshu" -> "小红书 笔记"
                "x" -> "X 推文"
                "threads" -> "Threads 贴文"
                "bluesky" -> "Bluesky 贴文"
                "pixiv" -> "Pixiv 作品"
                "instagram" -> "Instagram 贴文"
                "youtube" -> "YouTube 视频"
                "bilibili" -> "B站 视频"
                "douyin" -> "抖音 作品"
                else -> "社媒收藏"
            }
            richMetadata?.githubRepo != null -> "GitHub 仓库"
            else -> when (mediaKind) {
                "image" -> "图片"
                "animatedImage" -> "动图"
                "video" -> "视频"
                "webBookmark" -> "网页"
                "document" -> "文档"
                "designFile" -> "设计文件"
                "audio" -> "音频"
                "model3D" -> "3D 模型"
                else -> "素材"
            }
        }
}

@Serializable
data class FolderDto(
    val id: String,
    val name: String,
    @SerialName("parentID") val parentId: String? = null,
    @SerialName("driveFolderID") val driveFolderId: String? = null,
    val colorHex: String? = null,
    val customSymbol: String? = null,
    val sortOrder: Int = 0,
    val assetCount: Int = 0
)

@Serializable
data class SmartFolderRuleDto(
    val matchMode: String = "all",
    val tags: List<String> = emptyList(),
    val descriptionQuery: String = "",
    val colorHexes: List<String> = emptyList(),
    val colorTolerance: Double = 24.0,
    val mediaKinds: List<String> = emptyList(),
    val minRating: Int = 0
)

@Serializable
data class SmartFolderDto(
    val id: String,
    val name: String,
    val colorHex: String? = null,
    val rule: SmartFolderRuleDto = SmartFolderRuleDto(),
    val sortOrder: Int = 0
)

@Serializable
data class TagCountDto(
    @SerialName("name") val tag: String,
    val count: Int = 0
)

@Serializable
data class CachedMediaPathsDto(
    val gridThumbPath: String? = null,
    val previewThumbPath: String? = null,
    val originalPath: String? = null
)

@Serializable
data class EngineEventEnvelope(
    val type: String,
    val payload: JsonElement? = null
)

@Serializable
data class MoodboardSummaryDto(
    val id: String,
    val title: String,
    val subtitle: String = "",
    val mode: BoardLayoutModeDto = BoardLayoutModeDto.freeform(),
    val itemCount: Int = 0,
    val previewAssetIDs: List<String> = emptyList(),
    val paletteHexes: List<String> = emptyList(),
    val pinnedOffline: Boolean = false,
    val updatedAt: Double = 0.0
)

const val COCOA_EPOCH_OFFSET_SECONDS = 978307200.0
const val LEGACY_PRIMARY_BACKEND_ID = "00000000-0000-0000-0000-000000000001"

fun cocoaNowSeconds(): Double = (System.currentTimeMillis() / 1000.0) - COCOA_EPOCH_OFFSET_SECONDS

fun formatRelativeCocoaTime(
    cocoaSeconds: Double?,
    nowUnixMs: Long = System.currentTimeMillis()
): String? {
    if (cocoaSeconds == null || !cocoaSeconds.isFinite()) return null
    val tsMs = ((cocoaSeconds + COCOA_EPOCH_OFFSET_SECONDS) * 1000.0).toLong()
    val diffSec = ((nowUnixMs - tsMs) / 1000L).coerceAtLeast(0L)
    return when {
        diffSec < 60L -> "刚刚"
        diffSec < 3600L -> "${diffSec / 60L} 分钟前"
        diffSec < 86400L -> "${diffSec / 3600L} 小时前"
        else -> "${diffSec / 86400L} 天前"
    }
}

fun foregroundSyncCooldownMs(autoSyncIntervalSeconds: Int): Long? {
    if (autoSyncIntervalSeconds <= 0) return null
    val secs = if (autoSyncIntervalSeconds <= 180) {
        autoSyncIntervalSeconds.toLong()
    } else {
        (autoSyncIntervalSeconds / 2).coerceIn(180, 600).toLong()
    }
    return secs * 1000L
}

@Serializable
class EmptyWireObj {
    override fun equals(other: Any?): Boolean = other is EmptyWireObj
    override fun hashCode(): Int = 0
}

@Serializable
data class BoardPointDto(
    val x: Double = 0.0,
    val y: Double = 0.0
)

@Serializable
data class BoardRectDto(
    val x: Double = 0.0,
    val y: Double = 0.0,
    val width: Double = 240.0,
    val height: Double = 240.0
)

@Serializable
data class NormalizedCropRectDto(
    val x: Double = 0.0,
    val y: Double = 0.0,
    val width: Double = 1.0,
    val height: Double = 1.0
)

@Serializable
data class AutoLayoutConfigDto(
    val columns: Int = 2,
    val spacing: Double = 14.0,
    val style: String = "balanced",
    val showPaletteStrip: Boolean = true
)

@Serializable
data class AutoEditorialWrapperDto(
    @SerialName("_0") val inner: AutoLayoutConfigDto = AutoLayoutConfigDto()
)

@Serializable
data class BoardLayoutModeDto(
    val freeform: EmptyWireObj? = null,
    val autoEditorial: AutoEditorialWrapperDto? = null
) {
    val isAutoEditorial: Boolean get() = autoEditorial != null
    val editorialConfig: AutoLayoutConfigDto? get() = autoEditorial?.inner

    companion object {
        fun freeform(): BoardLayoutModeDto = BoardLayoutModeDto(freeform = EmptyWireObj(), autoEditorial = null)
        fun autoEditorial(config: AutoLayoutConfigDto = AutoLayoutConfigDto()): BoardLayoutModeDto =
            BoardLayoutModeDto(freeform = null, autoEditorial = AutoEditorialWrapperDto(config))
    }
}

@Serializable
data class AssetRefNodeDto(
    @SerialName("assetID") val assetId: String,
    val crop: NormalizedCropRectDto? = null,
    val weight: Int = 1,
    val autoplayLoop: Boolean = false
)

@Serializable
data class NoteNodeDto(
    val title: String? = null,
    val text: String = "",
    val style: String = "warm",
    val fontSize: Double = 14.0
)

@Serializable
data class GroupFrameNodeDto(
    val title: String = "",
    val tint: String = "neutral"
)

@Serializable
data class PaletteStripNodeDto(
    val colors: List<LabColorDto> = emptyList(),
    val autoSyncWithBoard: Boolean = true
)

@Serializable
data class BoardNodeKindDto(
    val assetRef: AssetRefNodeDto? = null,
    val note: NoteNodeDto? = null,
    val groupFrame: GroupFrameNodeDto? = null,
    val paletteStrip: PaletteStripNodeDto? = null
)

@Serializable
data class BoardNodeDto(
    val id: String,
    val kind: BoardNodeKindDto,
    val frame: BoardRectDto = BoardRectDto(),
    val zIndex: Int = 0,
    val rotationDegrees: Double = 0.0,
    val flipHorizontal: Boolean = false,
    val flipVertical: Boolean = false,
    val isLocked: Boolean = false,
    val editorialOrder: Int = 0,
    val updatedAt: Double = cocoaNowSeconds()
) {
    val referencedAssetId: String? get() = kind.assetRef?.assetId
}

@Serializable
data class BoardConnectorDto(
    val id: String,
    @SerialName("fromNodeID") val fromNodeId: String,
    val fromAnchor: String = "auto",
    val fromNormalizedPoint: BoardPointDto? = null,
    @SerialName("toNodeID") val toNodeId: String,
    val toAnchor: String = "auto",
    val toNormalizedPoint: BoardPointDto? = null,
    val label: String? = null,
    val colorHex: String = "#5C6672",
    val style: String = "curved",
    val dashed: Boolean = false,
    val updatedAt: Double = cocoaNowSeconds()
)

@Serializable
data class InkStrokePointDto(
    val x: Double,
    val y: Double,
    val pressure: Double = 0.5
)

@Serializable
data class InkStrokeDto(
    val id: String,
    val points: List<InkStrokePointDto> = emptyList(),
    val colorHex: String = "#2A60E0",
    val lineWidth: Double = 3.5,
    val opacity: Double = 0.92,
    val zIndex: Int = 1000,
    val createdAt: Double = cocoaNowSeconds()
)

@Serializable
data class MoodboardDocumentDto(
    val id: String,
    val title: String,
    val subtitle: String = "",
    val mode: BoardLayoutModeDto = BoardLayoutModeDto.freeform(),
    val nodes: List<BoardNodeDto> = emptyList(),
    val connectors: List<BoardConnectorDto> = emptyList(),
    val inkStrokes: List<InkStrokeDto> = emptyList(),
    val extractedPalette: List<LabColorDto> = emptyList(),
    @SerialName("candidateAssetIDs") val candidateAssetIds: List<String> = emptyList(),
    val pinnedOffline: Boolean = false,
    val viewportCenter: BoardPointDto = BoardPointDto(),
    val viewportZoom: Double = 1.0,
    val createdAt: Double = cocoaNowSeconds(),
    val updatedAt: Double = cocoaNowSeconds(),
    @SerialName("updatedHLC") val updatedHlc: Long = 0L
)

@Serializable
data class EditorialSizeDto(
    val width: Double = 0.0,
    val height: Double = 0.0
)

@Serializable
data class EditorialLayoutResultDto(
    val frames: Map<String, BoardRectDto> = emptyMap(),
    val orderedNodeIds: List<String> = emptyList(),
    val contentSize: EditorialSizeDto = EditorialSizeDto(),
    val columnWidth: Double = 240.0,
    val columnCount: Int = 2
)

@Serializable
data class FigmaBridgeExportReportDto(
    val objectCount: Int = 0,
    val imageCount: Int = 0,
    val noteCount: Int = 0,
    val groupCount: Int = 0,
    val paletteCount: Int = 0,
    val connectorCount: Int = 0,
    val strokeCount: Int = 0,
    val reviewCount: Int = 0,
    val bundlePath: String = ""
)

// =========================================================================
// Pinterest Spatial Exploration Models
// =========================================================================

@Serializable
data class PinterestAccountDto(
    val id: String = "",
    val username: String = "",
    val fullName: String = "",
    @SerialName("avatarURL") val avatarUrl: String? = null,
    val email: String? = null
) {
    val displayName: String
        get() = fullName.trim().ifEmpty {
            username.trim().takeIf { it.isNotEmpty() }?.let { "@$it" } ?: "Pinterest 账号"
        }
}

@Serializable
data class PinterestBoardDto(
    val id: String,
    val name: String,
    val urlPath: String = "/",
    val description: String? = null,
    val pinCount: Long = 0L,
    @SerialName("coverImageURL") val coverImageUrl: String? = null,
    val isSecret: Boolean = false,
    val ownerUsername: String? = null
)

@Serializable
data class PinterestPinDto(
    val id: String,
    val title: String = "",
    val description: String = "",
    val authorName: String? = null,
    val authorUsername: String? = null,
    @SerialName("authorAvatarURL") val authorAvatarUrl: String? = null,
    val boardName: String? = null,
    @SerialName("boardID") val boardId: String? = null,
    val domain: String? = null,
    @SerialName("linkURL") val linkUrl: String? = null,
    @SerialName("pinPageURL") val pinPageUrl: String = "",
    @SerialName("originalURL") val originalUrl: String? = null,
    @SerialName("previewURL") val previewUrl: String? = null,
    @SerialName("thumbnailURL") val thumbnailUrl: String? = null,
    @SerialName("videoURL") val videoUrl: String? = null,
    val pixelWidth: Int = 0,
    val pixelHeight: Int = 0,
    val dominantColorHex: String? = null
) {
    val displayTitle: String
        get() = title.trim().ifEmpty {
            description.trim().take(72).ifEmpty {
                boardName?.trim()?.takeIf { it.isNotEmpty() } ?: "Pinterest $id"
            }
        }

    fun bestDisplayUrl(large: Boolean = false): String? =
        if (large) originalUrl ?: previewUrl ?: thumbnailUrl
        else previewUrl ?: originalUrl ?: thumbnailUrl
}

@Serializable
data class PinterestFeedPageDto(
    val pins: List<PinterestPinDto> = emptyList(),
    val nextBookmark: String? = null,
    val hasMore: Boolean = false,
    val sourceDescription: String = ""
)

@Serializable
data class PinterestPinDetailResultDto(
    val pin: PinterestPinDto,
    val similarPins: List<PinterestPinDto> = emptyList(),
    val nextSimilarBookmark: String? = null,
    val hasMoreSimilar: Boolean = false
)

@Serializable
data class SpatialRectDto(
    val x: Double = 0.0,
    val y: Double = 0.0,
    val width: Double = 224.0,
    val height: Double = 280.0
)

@Serializable
data class PinterestSpatialCardDto(
    val id: String,
    val pin: PinterestPinDto,
    val frame: SpatialRectDto,
    val columnIndex: Int = 0,
    val ringIndex: Int = 0
)

@Serializable
data class PinterestBatchImportReportDto(
    val importedAssets: List<AssetDto> = emptyList(),
    @SerialName("skippedDuplicatePinIDs") val skippedDuplicatePinIds: List<String> = emptyList(),
    @SerialName("failedPinIDs") val failedPinIds: List<String> = emptyList(),
    val errors: List<String> = emptyList()
)

@Serializable
data class PinterestBoardsImportReportDto(
    @SerialName("createdOrReusedFolderIDs") val createdOrReusedFolderIds: List<String> = emptyList(),
    val importedAssetCount: Int = 0,
    val skippedDuplicateCount: Int = 0,
    val failedPinCount: Int = 0,
    val errors: List<String> = emptyList(),
    val wasCancelled: Boolean = false
)

@Serializable
data class FolderSuggestionDto(
    @SerialName("folderID") val folderId: String,
    val folderName: String,
    val confidence: Double = 0.0,
    val reason: String = ""
)

@Serializable
data class ScoredAssetDto(
    val asset: AssetDto,
    val score: Double = 0.0,
    val matchReasons: List<String> = emptyList()
)

@Serializable
data class FilterCriteriaDto(
    val searchQuery: String = "",
    val kinds: Set<String> = emptySet(),
    val selectedColorHex: String? = null,
    val colorTolerance: Double = 28.0,
    val shape: String? = null,
    val minRating: Int = 0,
    val tags: Set<String> = emptySet(),
    @SerialName("folderID") val folderId: String? = null,
    val includeSubfolders: Boolean = true,
    val onlyInbox: Boolean = false,
    val onlyUntagged: Boolean = false,
    val onlyRecentDays: Int? = null,
    val onlyPinnedOffline: Boolean = false,
    val includeTrashed: Boolean = false,
    val onlyTrashed: Boolean = false,
    val sortBy: String = "newest"
) {
    val hasVisualFilters: Boolean
        get() = kinds.isNotEmpty() ||
            selectedColorHex != null ||
            shape != null ||
            minRating > 0 ||
            tags.isNotEmpty() ||
            onlyPinnedOffline
}

@Serializable
data class CacheStatsDto(
    val thumbnailBytes: Long = 0L,
    val originalCacheBytes: Long = 0L,
    val pinnedOfflineBytes: Long = 0L,
    val budgetBytes: Long = 4L * 1024L * 1024L * 1024L,
    val cachedOriginalCount: Int = 0,
    val pinnedAssetCount: Int = 0
)

@Serializable
data class SyncBackendProfileDto(
    val id: String = "",
    val name: String = "Google Drive",
    val mode: String = "directAPIWithGDirect",
    val isEnabled: Boolean = true,
    val isPrimary: Boolean = false,
    val rootFolderName: String = "Charkle",
    @SerialName("sharedFolderURLOrID") val sharedFolderUrlOrId: String = "",
    val mountPath: String = "",
    @SerialName("selectedGDirectAccount") val selectedGDirectAccount: String? = null,
    @SerialName("useGDirectIPAcceleration") val useGDirectIpAcceleration: Boolean = true,
    @SerialName("iCloudFolderName") val icloudFolderName: String = "Charkle",
    @SerialName("iCloudCustomFolderPath") val icloudCustomFolderPath: String = "",
    @SerialName("iCloudContainerIdentifier") val icloudContainerIdentifier: String = "",
    @SerialName("webDAVServerURL") val webdavServerUrl: String = "",
    @SerialName("webDAVUsername") val webdavUsername: String = "",
    @SerialName("webDAVRemotePath") val webdavRemotePath: String = "/Charkle",
    val localLibraryPath: String = ""
)

@Serializable
data class DriveSyncConfigDto(
    val mode: String = "localOnly",
    val rootFolderName: String = "Charkle",
    @SerialName("sharedFolderURLOrID") val sharedFolderUrlOrId: String = "",
    val mountPath: String = "",
    @SerialName("selectedGDirectAccount") val selectedGDirectAccount: String? = null,
    @SerialName("useGDirectIPAcceleration") val useGDirectIpAcceleration: Boolean = true,
    @SerialName("iCloudFolderName") val icloudFolderName: String = "Charkle",
    @SerialName("iCloudCustomFolderPath") val icloudCustomFolderPath: String = "",
    @SerialName("webDAVServerURL") val webdavServerUrl: String = "",
    @SerialName("webDAVUsername") val webdavUsername: String = "",
    @SerialName("webDAVRemotePath") val webdavRemotePath: String = "/Charkle",
    val localLibraryPath: String = "",
    val backends: List<SyncBackendProfileDto> = emptyList(),
    val autoSyncIntervalSeconds: Int = 120,
    val syncThumbnails: Boolean = true,
    val syncEmbeddings: Boolean = true
)

fun isGoogleDriveBackendMode(mode: String): Boolean =
    mode == "directAPIWithGDirect" || mode == "gdirectMount"

fun isPlaceholderLocalSyncPath(path: String): Boolean {
    val trimmed = path.trim()
    return trimmed.isEmpty() || trimmed == "./Charkle"
}

fun defaultSyncBackendLabel(mode: String): String = when (mode) {
    "directAPIWithGDirect" -> "Google Drive"
    "gdirectMount" -> "Google Drive 挂载盘"
    "iCloudDrive" -> "iCloud Drive"
    "webDAV" -> "WebDAV 云盘"
    else -> "本地同步目录"
}

/**
 * Mirrors `charkle-core`'s `DriveSyncConfig::resolved_backends()` so legacy single-backend
 * configs (such as a fresh install's default `mode = "directAPIWithGDirect", backends = []`)
 * are represented consistently across Android UI, store mutations, and background sync workers.
 */
fun DriveSyncConfigDto.resolvedBackends(): List<SyncBackendProfileDto> {
    if (backends.isNotEmpty()) {
        val normalized = backends.map { profile ->
            if (profile.name.isBlank()) {
                profile.copy(name = defaultSyncBackendLabel(profile.mode))
            } else {
                profile
            }
        }
        return if (normalized.any { it.isPrimary }) {
            normalized
        } else {
            normalized.mapIndexed { idx, profile -> profile.copy(isPrimary = idx == 0) }
        }
    }
    if (mode == "localOnly" && isPlaceholderLocalSyncPath(localLibraryPath)) {
        return emptyList()
    }
    return listOf(
        SyncBackendProfileDto(
            id = LEGACY_PRIMARY_BACKEND_ID,
            name = defaultSyncBackendLabel(mode),
            mode = mode,
            isEnabled = true,
            isPrimary = true,
            rootFolderName = rootFolderName.ifBlank { "Charkle" },
            sharedFolderUrlOrId = sharedFolderUrlOrId,
            mountPath = mountPath,
            selectedGDirectAccount = selectedGDirectAccount,
            useGDirectIpAcceleration = useGDirectIpAcceleration,
            icloudFolderName = icloudFolderName.ifBlank { "Charkle" },
            icloudCustomFolderPath = icloudCustomFolderPath,
            webdavServerUrl = webdavServerUrl,
            webdavUsername = webdavUsername,
            webdavRemotePath = webdavRemotePath.ifBlank { "/Charkle" },
            localLibraryPath = localLibraryPath
        )
    )
}

fun DriveSyncConfigDto.enabledBackends(): List<SyncBackendProfileDto> =
    resolvedBackends().filter { backend ->
        backend.isEnabled &&
            (backend.mode != "localOnly" || !isPlaceholderLocalSyncPath(backend.localLibraryPath))
    }

fun DriveSyncConfigDto.synchronizePrimaryFields(): DriveSyncConfigDto {
    if (backends.isEmpty()) {
        return if (mode == "localOnly" && isPlaceholderLocalSyncPath(localLibraryPath)) {
            copy(localLibraryPath = "")
        } else {
            this
        }
    }
    val primaryIdx = backends.indexOfFirst { it.isPrimary && it.isEnabled }
        .takeIf { it >= 0 }
        ?: backends.indexOfFirst { it.isPrimary }.takeIf { it >= 0 }
        ?: backends.indexOfFirst { it.isEnabled }.takeIf { it >= 0 }
        ?: 0
    val normalized = backends.mapIndexed { idx, profile ->
        profile.copy(
            isPrimary = idx == primaryIdx,
            name = profile.name.ifBlank { defaultSyncBackendLabel(profile.mode) }
        )
    }
    val primary = normalized[primaryIdx]
    return copy(
        mode = primary.mode,
        rootFolderName = primary.rootFolderName,
        sharedFolderUrlOrId = primary.sharedFolderUrlOrId,
        mountPath = primary.mountPath,
        selectedGDirectAccount = primary.selectedGDirectAccount,
        useGDirectIpAcceleration = primary.useGDirectIpAcceleration,
        icloudFolderName = primary.icloudFolderName,
        icloudCustomFolderPath = primary.icloudCustomFolderPath,
        webdavServerUrl = primary.webdavServerUrl,
        webdavUsername = primary.webdavUsername,
        webdavRemotePath = primary.webdavRemotePath,
        localLibraryPath = primary.localLibraryPath,
        backends = normalized
    )
}

fun DriveSyncConfigDto.activeLocationSummary(): String {
    val active = enabledBackends()
    if (active.isEmpty()) return "纯本地离线运行"
    if (active.size > 1) {
        val names = active.joinToString(" + ") { it.name.ifBlank { defaultSyncBackendLabel(it.mode) } }
        return "$names（${active.size} 个同步后端）"
    }
    val single = active.first()
    return when (single.mode) {
        "directAPIWithGDirect" -> {
            if (single.sharedFolderUrlOrId.isNotBlank()) "Google Drive 共享目录"
            else "Google Drive / ${single.rootFolderName.trim('/').ifBlank { "Charkle" }}"
        }
        "webDAV" -> "WebDAV / ${single.webdavRemotePath.trim('/').ifBlank { "Charkle" }}"
        "localOnly" -> single.localLibraryPath.ifBlank { "本地同步目录" }
        else -> single.name.ifBlank { defaultSyncBackendLabel(single.mode) }
    }
}

@Serializable
data class DriveAccountInfoDto(
    val displayName: String = "",
    val email: String = "",
    val storageUsedBytes: Long? = null,
    val storageLimitBytes: Long? = null,
    val source: String = ""
)

fun DriveAccountInfoDto.isGoogleDirectAccount(): Boolean {
    val cleanEmail = email.trim()
    if (cleanEmail.isEmpty() || !cleanEmail.contains('@')) return false
    val normalizedSource = source.trim().lowercase()
    return normalizedSource !in setOf("webdav", "本地文件夹", "local folder", "icloud drive", "icloud")
}

internal fun isSyncPhaseActive(phase: JsonElement?): Boolean {
    return when (phase) {
        is JsonPrimitive -> {
            val raw = phase.content
            raw.equals("scanning", ignoreCase = true) || raw.equals("merging", ignoreCase = true)
        }
        is JsonObject -> phase.containsKey("uploading") || phase.containsKey("downloading")
        else -> false
    }
}

@Serializable
data class SyncBackendStatusDto(
    @SerialName("backendID") val backendId: String = "",
    val name: String = "",
    val mode: String = "localOnly",
    val isEnabled: Boolean = true,
    val isPrimary: Boolean = false,
    val phase: JsonElement? = null,
    val lastSyncedAt: Double? = null,
    val account: DriveAccountInfoDto? = null,
    val lastError: String? = null,
    val currentDetail: String? = null,
    val progressFraction: Double? = null,
    val locationSummary: String = ""
) {
    val isSyncing: Boolean
        get() = isSyncPhaseActive(phase)
}

@Serializable
data class SyncStatusDto(
    val phase: JsonElement? = null,
    val lastSyncedAt: Double? = null,
    val currentDetail: String? = null,
    val progressFraction: Double? = null,
    val pendingOpCount: Int = 0,
    val activeMode: String = "localOnly",
    val lastError: String? = null,
    val account: DriveAccountInfoDto? = null,
    val backendStatuses: List<SyncBackendStatusDto> = emptyList()
) {
    val isSyncing: Boolean
        get() = isSyncPhaseActive(phase) || backendStatuses.any { it.isSyncing }

    fun signedInGoogleAccount(): DriveAccountInfoDto? {
        return backendStatuses
            .firstOrNull { isGoogleDriveBackendMode(it.mode) && it.account?.isGoogleDirectAccount() == true }
            ?.account
            ?: account?.takeIf { it.isGoogleDirectAccount() }
    }
}

fun DriveSyncConfigDto.hasOnlyUnauthenticatedGoogleBackends(syncStatus: SyncStatusDto): Boolean {
    val active = enabledBackends()
    if (active.isEmpty()) return false
    return active.all { isGoogleDriveBackendMode(it.mode) } &&
        syncStatus.signedInGoogleAccount() == null
}

@Serializable
data class QuickJumpMatchDto(
    val id: String,
    val kind: String,
    val title: String,
    val subtitle: String = "",
    @SerialName("targetUUID") val targetUuid: String? = null,
    val tagName: String? = null,
    val score: Double = 0.0
)

@Serializable
data class SemanticSearchHitDto(
    val asset: AssetDto,
    val score: Double = 0.0,
    val reason: String = "",
    val sourceLabel: String = ""
)

@Serializable
data class SemanticSearchReportDto(
    val query: String = "",
    val summary: String = "",
    val hits: List<SemanticSearchHitDto> = emptyList()
)

const val SYNC_CONFLICT_NOTICE_TEXT = "发现同步冲突，已把两个版本都保留在「历史版本」里"

enum class LocalImportMode(val wireValue: String, val label: String) {
    Ask("ask", "每次询问"),
    Copy("copy", "复制"),
    Move("move", "移动");

    companion object {
        fun fromWire(raw: String?): LocalImportMode =
            entries.firstOrNull { it.wireValue == raw?.trim() } ?: Ask
    }
}

enum class RenameFileWithTitlePreference(val wireValue: String, val label: String) {
    Ask("ask", "每次询问"),
    Always("always", "总是");

    companion object {
        fun fromWire(raw: String?): RenameFileWithTitlePreference =
            entries.firstOrNull { it.wireValue == raw?.trim() } ?: Ask
    }
}

data class PendingTitleFileRename(
    val assetId: String,
    val title: String,
    val fileName: String
)

sealed interface ExternalOpenResult {
    data object Opened : ExternalOpenResult
    data object NoHandler : ExternalOpenResult
    data class OriginalUnavailable(val detail: String? = null) : ExternalOpenResult
    data class Failed(val detail: String? = null) : ExternalOpenResult
}

@Serializable
data class SyncContentConflictDto(
    @SerialName("existingID") val existingId: String,
    @SerialName("conflictID") val conflictId: String,
    val localModifiedAt: Double = 0.0,
    val remoteModifiedAt: Double? = null
)

@Serializable
data class SyncReportDto(
    @SerialName("downloadedOps") val pulledOps: Int = 0,
    @SerialName("uploadedOps") val pushedOps: Int = 0,
    val discoveredRemoteAssets: Int = 0,
    val updatedBoards: Int = 0,
    val reconciledRenames: Int = 0,
    val downloadedThumbnails: Int = 0,
    val contentConflicts: List<SyncContentConflictDto> = emptyList(),
    val durationSeconds: Double = 0.0
)

// =========================================================================
// Video Streaming, Download Quality Probe, Auth & Clip Helpers
// =========================================================================

@Serializable
data class VideoDirectStreamDto(
    val url: String = "",
    val httpHeaders: Map<String, String> = emptyMap(),
    val isHls: Boolean = false,
    val id: String? = null,
    val label: String? = null,
    val height: Int? = null,
    val width: Int? = null,
    val fps: Int? = null,
    val codec: String? = null,
    val bitrate: Long? = null,
    val badge: String? = null
)

@Serializable
data class VideoDashVideoTrackDto(
    val id: String = "",
    val label: String = "",
    val height: Int = 720,
    val width: Int? = null,
    val fps: Int? = null,
    val bandwidth: Long = 0L,
    val mimeType: String = "video/mp4",
    val codecs: String = "avc1.640028",
    val codecLabel: String? = null,
    val baseUrl: String = "",
    val backupUrls: List<String> = emptyList(),
    val initRange: String = "",
    val indexRange: String = "",
    val frameRate: String? = null,
    val sar: String? = null,
    val badge: String? = null,
    val bilibiliQn: Int? = null
)

@Serializable
data class VideoDashAudioTrackDto(
    val id: String = "",
    val bandwidth: Long = 0L,
    val mimeType: String = "audio/mp4",
    val codecs: String = "mp4a.40.2",
    val baseUrl: String = "",
    val backupUrls: List<String> = emptyList(),
    val initRange: String = "",
    val indexRange: String = ""
)

@Serializable
data class VideoDashManifestDto(
    val durationMs: Long = 0L,
    val minBufferTimeMs: Long = 1500L,
    val httpHeaders: Map<String, String> = emptyMap(),
    val videoTracks: List<VideoDashVideoTrackDto> = emptyList(),
    val audioTracks: List<VideoDashAudioTrackDto> = emptyList()
)

@Serializable
data class VideoLockedQualityOptionDto(
    val id: String = "",
    val label: String = "",
    val height: Int = 1080,
    val fps: Int? = null,
    val badge: String? = null,
    val requiresLogin: Boolean = false,
    val requiresVip: Boolean = false,
    val bilibiliQn: Int? = null
)

@Serializable
data class VideoEmbedPlayerDto(
    val url: String = "",
    val referer: String = "https://charkle.app",
    val userAgent: String? = null,
    val useIframeWrapper: Boolean = true,
    val embedHtml: String = ""
)

@Serializable
data class VideoStreamPlaybackPlanDto(
    val directStreams: List<VideoDirectStreamDto> = emptyList(),
    val dashManifest: VideoDashManifestDto? = null,
    val lockedQualities: List<VideoLockedQualityOptionDto> = emptyList(),
    val platform: String? = null,
    val account: VideoPlatformAccountStatusDto? = null,
    val embedPlayer: VideoEmbedPlayerDto? = null,
    val watchUrl: String? = null
) {
    val hasDashManifest: Boolean
        get() = dashManifest != null && dashManifest.videoTracks.isNotEmpty()

    val hasPlayableSource: Boolean
        get() = hasDashManifest || directStreams.isNotEmpty() || embedPlayer != null
}

@Serializable
data class VideoDownloadToolchainStatusDto(
    val ytDlpInstalled: Boolean = false,
    val ytDlpPath: String? = null,
    val ytDlpVersion: String? = null,
    val ffmpegInstalled: Boolean = false,
    val ffmpegPath: String? = null,
    val ffmpegVersion: String? = null,
    val jsRuntime: String? = null,
    val readyForHighRes: Boolean = false,
    val installDir: String = ""
)

@Serializable
data class VideoPlatformAccountStatusDto(
    val platform: String = "bilibili",
    val signedIn: Boolean = false,
    val displayName: String? = null,
    val handle: String? = null,
    val avatarUrl: String? = null,
    val isVip: Boolean = false,
    val vipLabel: String? = null,
    val cookieCount: Int = 0,
    val updatedAt: String? = null
)

@Serializable
data class VideoQualityOptionDto(
    val id: String = "",
    val label: String = "",
    val height: Int = 720,
    val width: Int? = null,
    val fps: Int? = null,
    val codec: String? = null,
    val fileSizeBytes: Long? = null,
    val formatSelector: String? = null,
    val bilibiliQn: Int? = null,
    val requiresLogin: Boolean = false,
    val requiresVip: Boolean = false,
    val requiresFfmpeg: Boolean = false,
    val requiresYtDlp: Boolean = false,
    val isProgressive: Boolean = false,
    val badge: String? = null
) {
    /**
     * True when Android can download this option natively without desktop `yt-dlp`:
     * - progressive direct MP4 (`isProgressive`),
     * - Bilibili DASH audio/video muxable via Android's built-in `MediaMuxer` (`!requiresYtDlp`), or
     * - YouTube InnerTube adaptive MP4 (H.264 / HEVC + AAC) muxable via Android's `MediaMuxer`.
     */
    fun canDownloadNativelyOnAndroid(platform: String?): Boolean {
        if (requiresLogin || requiresVip) return false
        if (isProgressive) return true
        if (platform.equals("bilibili", ignoreCase = true) && !requiresYtDlp) return true
        if (platform.equals("youtube", ignoreCase = true) &&
            (codec.equals("H.264", ignoreCase = true) || codec.equals("HEVC", ignoreCase = true))
        ) {
            return true
        }
        return false
    }
}

@Serializable
data class VideoDownloadProbeResultDto(
    val platform: String? = null,
    val platformLabel: String = "网页视频",
    val title: String = "",
    val durationSeconds: Double? = null,
    val account: VideoPlatformAccountStatusDto? = null,
    val toolchain: VideoDownloadToolchainStatusDto = VideoDownloadToolchainStatusDto(),
    val options: List<VideoQualityOptionDto> = emptyList(),
    val recommendedOptionId: String? = null,
    val loginGuidance: String? = null,
    val engineGuidance: String? = null
)

@Serializable
data class VideoDownloadPreferenceDto(
    val qualityId: String? = null,
    val maxHeight: Int? = null,
    val formatSelector: String? = null,
    val bilibiliQn: Int? = null,
    val pinOffline: Boolean? = null
)

@Serializable
data class DashTracksDownloadDto(
    val videoPath: String,
    val audioPath: String? = null,
    val stagingDir: String = ""
)

@Serializable
data class ReleaseLocalVideoReportDto(
    val releasedAssetIds: List<String> = emptyList(),
    val freedBytes: Long = 0L,
    val skippedPinnedCount: Int = 0,
    val skippedUnsupportedCount: Int = 0,
    val cacheStats: CacheStatsDto = CacheStatsDto()
)

private val ATTACHED_VIDEO_EXT_REGEX = Regex("\\.(mp4|mov|m4v|webm|mkv|avi)$", RegexOption.IGNORE_CASE)
private val HEX_24_REGEX = Regex("^[0-9a-fA-F]{24}$")
private val DOUYIN_SEC_UID_REGEX = Regex("^MS4wLjAB[A-Za-z0-9_-]{12,}$")
private val LONG_DIGITS_REGEX = Regex("^\\d{12,}$")
private val YOUTUBE_CHANNEL_ID_REGEX = Regex("^UC[A-Za-z0-9_-]{18,}$")
private val CLIP_HEX_REGEX = Regex("^#[0-9A-Fa-f]{6}$")
private val CHAPTER_TIMESTAMP_REGEX = Regex("^[^0-9]*(\\d{1,2}:\\d{2}(?::\\d{2})?)(?:\\s|[-–—|:：]|$)")

fun isVideoSocialPlatform(platform: String?): Boolean {
    val p = platform?.trim()?.lowercase() ?: return false
    return p == "youtube" || p == "bilibili"
}

fun isZeroDownloadVideoBookmark(post: SocialPostDto?): Boolean {
    if (post == null) return false
    val p = post.platform.trim().lowercase()
    return isVideoSocialPlatform(p) || (p == "douyin" && post.hasVideo)
}

fun hasAttachedVideoFile(asset: AssetDto): Boolean {
    if (asset.mimeType.trim().lowercase().startsWith("video/")) return true
    return ATTACHED_VIDEO_EXT_REGEX.containsMatchIn(asset.fileName.trim())
}

fun hasPlayableBoundVideo(asset: AssetDto): Boolean {
    if (asset.mediaKind != "webBookmark") return false
    if (!hasAttachedVideoFile(asset)) return false
    return asset.isLocalOriginalCached || !asset.driveFileId.isNullOrBlank()
}

fun isStreamableVideoUrl(rawUrl: String?): Boolean {
    val clean = rawUrl?.trim()?.lowercase() ?: return false
    if (!(clean.startsWith("https://") || clean.startsWith("http://"))) return false
    val hostAndPath = clean.substringAfter("://")
    val host = hostAndPath.substringBefore('/').substringBefore('?').substringBefore(':')
    val path = "/" + hostAndPath.substringAfter('/', "").substringBefore('?')
    return when {
        host == "youtu.be" || host == "www.youtu.be" ||
            host == "youtube.com" || host.endsWith(".youtube.com") ||
            host == "youtube-nocookie.com" || host.endsWith(".youtube-nocookie.com") -> true
        host == "b23.tv" || host == "www.b23.tv" ||
            host == "bilibili.com" || host.endsWith(".bilibili.com") -> {
            path.contains("/video/") || path.contains("/bangumi/play/") || path.contains("/cheese/play/") ||
                host.endsWith("b23.tv") || clean.contains("bvid=")
        }
        host == "vimeo.com" || host == "www.vimeo.com" || host == "player.vimeo.com" -> true
        host == "dailymotion.com" || host == "www.dailymotion.com" || host == "dai.ly" || host == "geo.dailymotion.com" -> true
        path.endsWith(".mp4") || path.endsWith(".webm") || path.endsWith(".mov") || path.endsWith(".m4v") || path.endsWith(".m3u8") -> true
        else -> false
    }
}

fun isVideoBookmarkAsset(asset: AssetDto): Boolean {
    if (asset.mediaKind != "webBookmark") return false
    val rich = asset.richMetadata
    if (rich?.githubRepo != null) return false
    if (hasPlayableBoundVideo(asset)) return true
    if (isZeroDownloadVideoBookmark(rich?.socialPost)) return true
    val web = rich?.webPage
    if (web != null && (web.hasVideo || web.attachments.any { it.kind == "video" })) return true
    return isStreamableVideoUrl(asset.sourceUrl)
}

/**
 * Returns true for any asset routed into a video playback stage (standalone local videos
 * or video bookmarks such as Bilibili / YouTube / Douyin / web video bookmarks).
 */
fun isVideoDetailAsset(asset: AssetDto): Boolean =
    asset.mediaKind == "video" || isVideoBookmarkAsset(asset)

/**
 * Resolves the navigable pager sequence for `AssetDetailScreen`:
 * - Opening a video isolates the playback stage to that single video (no horizontal swipe switching or filmstrip).
 * - Opening a non-video asset (images, animated images, design files, etc.) filters out video assets so
 *   horizontal swiping and the filmstrip switch smoothly between non-video items without sliding into a
 *   swipe-locked video dead-end.
 */
fun resolveDetailPagerAssets(
    assets: List<AssetDto>,
    initialAssetId: String,
    fallbackInitialAsset: AssetDto? = null
): List<AssetDto> {
    val matchedInList = assets.firstOrNull { it.id.equals(initialAssetId, ignoreCase = true) }
    val matchedInitial = matchedInList ?: fallbackInitialAsset
    val baseList = when {
        matchedInList != null -> assets
        fallbackInitialAsset != null -> listOf(fallbackInitialAsset) + assets
        else -> assets
    }
    if (baseList.isEmpty()) return emptyList()
    if (matchedInitial != null && isVideoDetailAsset(matchedInitial)) {
        return listOf(matchedInitial)
    }
    val nonVideoAssets = baseList.filterNot(::isVideoDetailAsset)
    return nonVideoAssets.ifEmpty { listOfNotNull(matchedInitial) }
}

fun primaryVideoAttachment(asset: AssetDto): SocialMediaAttachmentDto? {
    val post = asset.richMetadata?.socialPost
    if (post != null) {
        val attachments = post.effectiveAttachments()
        val firstVideo = attachments.firstOrNull { it.kind == "video" }
        val url = when {
            isVideoSocialPlatform(post.platform) -> post.originalUrl?.trim()?.takeIf { it.isNotEmpty() }
                ?: asset.sourceUrl?.trim()
                ?: firstVideo?.url
            else -> firstVideo?.url?.trim()?.takeIf { it.isNotEmpty() }
                ?: post.videoUrl?.trim()?.takeIf { it.isNotEmpty() }
                ?: post.originalUrl?.trim()?.takeIf { it.isNotEmpty() }
                ?: asset.sourceUrl?.trim()
        }
        if (!url.isNullOrBlank()) {
            return SocialMediaAttachmentDto(
                id = firstVideo?.id?.ifBlank { "video-bookmark-0" } ?: "video-bookmark-0",
                kind = "video",
                url = url,
                thumbnailUrl = firstVideo?.thumbnailUrl
                    ?: post.mediaThumbnailUrls.firstOrNull()
                    ?: post.mediaUrls.firstOrNull()
            )
        }
    }
    val web = asset.richMetadata?.webPage
    val webVideo = web?.attachments?.firstOrNull { it.kind == "video" }
    if (webVideo != null && webVideo.url.isNotBlank()) return webVideo
    val fallbackUrl = web?.canonicalUrl?.trim()?.takeIf { it.isNotEmpty() }
        ?: asset.sourceUrl?.trim()?.takeIf { it.isNotEmpty() }
    if (!fallbackUrl.isNullOrBlank() && (web?.hasVideo == true || isStreamableVideoUrl(fallbackUrl) || hasAttachedVideoFile(asset))) {
        return SocialMediaAttachmentDto(
            id = "web-video-0",
            kind = "video",
            url = fallbackUrl,
            thumbnailUrl = null
        )
    }
    return null
}

fun formatSocialDisplayHandle(post: SocialPostDto): String? {
    val clean = post.authorHandle.orEmpty().trim().trimStart('@').trim()
    if (clean.isEmpty()) return null
    val authorName = post.authorName.orEmpty().trim()
    val lower = clean.lowercase()
    return when (post.platform.trim().lowercase()) {
        "xiaohongshu" -> {
            if (HEX_24_REGEX.matches(clean) || lower == "xiaohongshu" || clean == authorName) null
            else "小红书号 $clean"
        }
        "douyin" -> {
            if (DOUYIN_SEC_UID_REGEX.matches(clean) || LONG_DIGITS_REGEX.matches(clean) ||
                lower == "douyin" || lower == "iesdouyin" || clean == authorName
            ) null
            else if (clean.startsWith("抖音号")) clean else "抖音号 $clean"
        }
        "bilibili" -> {
            if (clean == authorName || lower == "bilibili") null
            else if (clean.startsWith("UP ")) clean else "@$clean"
        }
        "youtube" -> {
            if (clean == authorName || lower == "youtube" || YOUTUBE_CHANNEL_ID_REGEX.matches(clean)) null
            else "@$clean"
        }
        else -> if (clean == authorName) null else "@$clean"
    }
}

fun formatVideoDurationText(seconds: Double?): String? {
    if (seconds == null || !seconds.isFinite() || seconds <= 0.0) return null
    val total = kotlin.math.round(seconds).toLong().coerceAtLeast(1L)
    val h = total / 3600L
    val m = (total % 3600L) / 60L
    val s = total % 60L
    return if (h > 0L) {
        String.format(java.util.Locale.US, "%d:%02d:%02d", h, m, s)
    } else {
        String.format(java.util.Locale.US, "%02d:%02d", m, s)
    }
}

fun formatVideoTimestamp(seconds: Double): String {
    val safe = if (seconds.isFinite() && seconds >= 0.0) seconds else 0.0
    val total = kotlin.math.floor(safe + 0.0001).toLong().coerceAtLeast(0L)
    val h = total / 3600L
    val m = (total % 3600L) / 60L
    val s = total % 60L
    return if (h > 0L) {
        String.format(java.util.Locale.US, "%d:%02d:%02d", h, m, s)
    } else {
        String.format(java.util.Locale.US, "%02d:%02d", m, s)
    }
}

fun parseVideoTimestamp(raw: String): Double? {
    val trimmed = raw.trim()
    if (trimmed.isEmpty()) return null
    val parts = trimmed.split(':')
    return when (parts.size) {
        1 -> parts[0].toDoubleOrNull()?.takeIf { it.isFinite() && it >= 0.0 }
        2 -> {
            val mins = parts[0].toLongOrNull() ?: return null
            val secs = parts[1].toDoubleOrNull() ?: return null
            if (mins < 0 || !secs.isFinite() || secs < 0.0 || secs >= 60.0) null
            else mins * 60.0 + secs
        }
        3 -> {
            val hrs = parts[0].toLongOrNull() ?: return null
            val mins = parts[1].toLongOrNull() ?: return null
            val secs = parts[2].toDoubleOrNull() ?: return null
            if (hrs < 0 || mins !in 0..59 || !secs.isFinite() || secs < 0.0 || secs >= 60.0) null
            else hrs * 3600.0 + mins * 60.0 + secs
        }
        else -> null
    }
}

fun extractChapterStartSeconds(line: String): Double? {
    val match = CHAPTER_TIMESTAMP_REGEX.find(line.trim()) ?: return null
    return parseVideoTimestamp(match.groupValues[1])
}

fun formatCompactCount(count: Long?): String? {
    if (count == null || count <= 0L) return null
    return when {
        count >= 100_000_000L -> String.format(java.util.Locale.US, "%.1f 亿", count / 100_000_000.0)
        count >= 10_000L -> String.format(java.util.Locale.US, "%.1f 万", count / 10_000.0)
        else -> count.toString()
    }
}

fun sanitizeClipColorHex(raw: String?, fallback: String = "#2A60E0"): String {
    val trimmed = raw?.trim().orEmpty()
    return if (CLIP_HEX_REGEX.matches(trimmed)) trimmed.uppercase(java.util.Locale.ROOT) else fallback
}

fun isAllowedVideoEmbedUrl(rawUrl: String?): Boolean {
    val clean = rawUrl?.trim() ?: return false
    if (!clean.startsWith("https://", ignoreCase = true)) return false
    val host = clean.substringAfter("://").substringBefore('/').substringBefore('?').substringBefore(':').lowercase()
    if (host.isEmpty() || host == "localhost" || host == "127.0.0.1" || host.startsWith("192.168.") || host.startsWith("10.")) {
        return false
    }
    return host == "www.youtube.com" ||
        host == "youtube.com" ||
        host == "www.youtube-nocookie.com" ||
        host == "youtube-nocookie.com" ||
        host == "player.bilibili.com" ||
        host == "player.vimeo.com" ||
        host == "geo.dailymotion.com" ||
        host.startsWith("player.") ||
        clean.contains("/embed/", ignoreCase = true)
}
