package com.charkle.android.store

import android.content.Context
import android.content.IntentSender
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import com.charkle.android.core.AndroidLocalImportTransfer
import com.charkle.android.core.AndroidVideoMediaHelper
import com.charkle.android.core.AssetDto
import com.charkle.android.core.BatchOriginalShareOutcome
import com.charkle.android.core.CacheStatsDto
import com.charkle.android.core.CachedMediaPathsDto
import com.charkle.android.core.CharkleRepository
import com.charkle.android.ui.moodboard.MoodboardSaveCoordinator
import com.charkle.android.core.PermanentDeleteOutcome
import com.charkle.android.core.LibraryOpenState
import com.charkle.android.core.LibraryNotOpenException
import com.charkle.android.core.ContentResolverImportSourceProvider
import com.charkle.android.core.DocumentComparisonReportDto
import com.charkle.android.core.DocumentMergeDecisionDto
import com.charkle.android.core.DriveSyncConfigDto
import com.charkle.android.core.EditorialLayoutResultDto
import com.charkle.android.core.FigmaBridgeExportReportDto
import com.charkle.android.core.FilterCriteriaDto
import com.charkle.android.core.FolderDto
import com.charkle.android.core.FolderSuggestionDto
import com.charkle.android.core.ImportSourceCandidate
import com.charkle.android.core.LocalImportMode
import com.charkle.android.core.MoodboardDocumentDto
import com.charkle.android.core.MoodboardSummaryDto
import com.charkle.android.core.MoveVerificationPlan
import com.charkle.android.core.OriginalCacheLeaseBackend
import com.charkle.android.core.OriginalDownloadBatch
import com.charkle.android.core.OriginalDownloadCanceller
import com.charkle.android.core.OriginalDownloadCenter
import com.charkle.android.core.OriginalDownloadExecutor
import com.charkle.android.core.OriginalDownloadFile
import com.charkle.android.core.OriginalDownloadSource
import com.charkle.android.core.OriginalShareContract
import com.charkle.android.core.PendingTitleFileRename
import com.charkle.android.core.QuickJumpMatchDto
import com.charkle.android.core.ReleaseLocalVideoReportDto
import com.charkle.android.core.RenameFileWithTitlePreference
import com.charkle.android.core.SYNC_CONFLICT_NOTICE_TEXT
import com.charkle.android.core.ScoredAssetDto
import com.charkle.android.core.SemanticSearchReportDto
import com.charkle.android.core.SmartFolderDto
import com.charkle.android.core.SocialMediaAttachmentDto
import com.charkle.android.core.StructuredDocumentPayloadDto
import com.charkle.android.core.SyncBackendProfileDto
import com.charkle.android.core.SyncStatusDto
import com.charkle.android.core.SynthesizeDocumentResultDto
import com.charkle.android.core.TagCountDto
import com.charkle.android.core.TimedOriginalLeaseManager
import com.charkle.android.core.VersionStackCandidateDto
import com.charkle.android.core.VersionStackMutationDto
import com.charkle.android.core.VideoClipAnnotationInputDto
import com.charkle.android.core.VideoDownloadPreferenceDto
import com.charkle.android.core.VideoDownloadProbeResultDto
import com.charkle.android.core.VideoPlatformAccountStatusDto
import com.charkle.android.core.VideoQualityOptionDto
import com.charkle.android.core.VideoStreamPlaybackPlanDto
import com.charkle.android.core.buildVersionStacksByGroupId
import com.charkle.android.core.executeUnifiedOriginalShare
import com.charkle.android.core.extensionFromMimeFallback
import com.charkle.android.core.foldVersionStackedAssets
import com.charkle.android.core.foregroundSyncCooldownMs
import com.charkle.android.core.formatVideoTimestamp
import com.charkle.android.core.isGoogleDriveBackendMode
import com.charkle.android.core.isVerifiedOriginalFile
import com.charkle.android.core.launchOriginalSharePayload
import com.charkle.android.core.normalizeAssetKey
import com.charkle.android.core.resolvedBackends
import com.charkle.android.core.synchronizePrimaryFields
import com.charkle.android.designsystem.CharkleAppearanceMode
import com.charkle.android.system.CharkleSyncWorker
import com.charkle.android.system.GoogleOAuthKeepAliveService
import com.charkle.android.system.InspirationGlanceWidget
import com.charkle.android.system.hasActiveSyncTarget
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import uniffi.charkle_android_ffi.AndroidSecretVault
import java.io.File
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.exp
import kotlin.math.max

sealed interface LibraryScope {
    data object AllItems : LibraryScope
    data object Inbox : LibraryScope
    data object Recent : LibraryScope
    data object Untagged : LibraryScope
    data object Trash : LibraryScope
    data class Folder(val folderId: String) : LibraryScope
    data class SmartFolder(val smartFolderId: String) : LibraryScope
    data class Tag(val tag: String) : LibraryScope
}

enum class PrimaryTab(val id: String, val label: String) {
    Library("library", "素材库"),
    Browse("browse", "目录"),
    Inbox("inbox", "收件箱"),
    Moodboards("moodboards", "情绪板")
}

enum class AppToastTone {
    Info,
    Success,
    Warning,
    Error
}

data class AppToast(
    val id: Long = System.nanoTime(),
    val message: String,
    val tone: AppToastTone = AppToastTone.Info,
    val actionLabel: String? = null,
    val onAction: (() -> Unit)? = null
)

internal fun formatPermanentDeleteToast(outcome: PermanentDeleteOutcome): AppToast = when {
    outcome.deletedCount == 0 -> AppToast(message = "所选素材已不在回收站，未删除", tone = AppToastTone.Warning)
    outcome.skippedCount > 0 -> AppToast(message = "已彻底删除 ${outcome.deletedCount} 项素材，${outcome.skippedCount} 项已不在回收站，未删除", tone = AppToastTone.Warning)
    else -> AppToast(message = "已彻底删除 ${outcome.deletedCount} 项素材", tone = AppToastTone.Success)
}

enum class GalleryLayoutMode(val wireId: String, val label: String) {
    VerticalMasonry("verticalMasonry", "纵向瀑布流"),
    CompactList("compactList", "紧凑列表")
}

data class PendingVersionCandidatePrompt(
    val importedAsset: AssetDto,
    val candidate: VersionStackCandidateDto
)

data class PendingLocalImportPrompt(
    val requestId: String,
    val itemCount: Int
)

data class PendingRecoverableTrashRequest(
    val requestId: String,
    val intentSender: IntentSender,
    val candidateCount: Int,
    val unverifiedCount: Int,
    val preFailedCount: Int
)

data class IngestProgressState(
    val active: Boolean = false,
    val progress: Float = 0f,
    val stageLabel: String = "",
    val completedItems: Int = 0,
    val totalItems: Int = 0
)

data class CharkleUiState(
    val libraryOpenState: LibraryOpenState = LibraryOpenState.Idle,
    val libraryAssetCount: Long? = null,
    val showLongPressHint: Boolean = false,
    val isBootstrapped: Boolean = false,
    val isLoading: Boolean = true,
    val activeTab: PrimaryTab = PrimaryTab.Library,
    val scope: LibraryScope = LibraryScope.AllItems,
    val loadedAssets: List<AssetDto> = emptyList(),
    val loadedAssetsScope: LibraryScope = LibraryScope.AllItems,
    val versionStacksByGroupId: Map<String, List<AssetDto>> = emptyMap(),
    val pendingVersionCandidate: PendingVersionCandidatePrompt? = null,
    val inboxAssets: List<AssetDto> = emptyList(),
    val folders: List<FolderDto> = emptyList(),
    val smartFolders: List<SmartFolderDto> = emptyList(),
    val boards: List<MoodboardSummaryDto> = emptyList(),
    val tagCounts: List<TagCountDto> = emptyList(),
    val inboxCount: Int = 0,
    val criteria: FilterCriteriaDto = FilterCriteriaDto(),
    val columnCount: Int = 2,
    val galleryLayoutMode: GalleryLayoutMode = GalleryLayoutMode.VerticalMasonry,
    val compactListCategoryFilter: String = "all",
    val compactListColumns: Int = 1,
    val isVisualFilterBarOpen: Boolean = false,
    val isMultiSelectMode: Boolean = false,
    val selectedAssetIds: Set<String> = emptySet(),
    val inspectedAssetId: String? = null,
    val isSidebarCollapsed: Boolean = false,
    val isTabletInspectorVisible: Boolean = true,
    val inspectorDetailsExpanded: Boolean = false,
    val recentFolderIds: List<String> = emptyList(),
    val activeMoodboardId: String? = null,
    val highlightedAssetId: String? = null,
    val showPinterestExplore: Boolean = false,
    val pendingOpenCapture: Boolean = false,
    val pendingOpenAssetId: String? = null,
    val appearanceMode: CharkleAppearanceMode = CharkleAppearanceMode.System,
    val followSystemAccentOnControls: Boolean = false,
    val useWallpaperWorkspaceTint: Boolean = false,
    val defaultColorProofing: Boolean = false,
    val autoRotateVideoFullscreen: Boolean = true,
    val preferredVideoQualityMode: String = "auto",
    val localImportMode: LocalImportMode = LocalImportMode.Ask,
    val renameFileWithTitle: RenameFileWithTitlePreference = RenameFileWithTitlePreference.Ask,
    val pendingTitleFileRename: PendingTitleFileRename? = null,
    val pendingLocalImportPrompt: PendingLocalImportPrompt? = null,
    val pendingRecoverableTrashRequest: PendingRecoverableTrashRequest? = null,
    val syncConfig: DriveSyncConfigDto = DriveSyncConfigDto(),
    val syncStatus: SyncStatusDto = SyncStatusDto(),
    val hasGoogleOAuthClient: Boolean = false,
    val hasGoogleOAuthClientSecret: Boolean = false,
    val googleOAuthClientIdHint: String? = null,
    val isSigningInGoogle: Boolean = false,
    val googleOAuthStatusMessage: String? = null,
    val activeGoogleAuthUrl: String? = null,
    val googleOAuthAwaitingFallback: Boolean = false,
    val cacheStats: CacheStatsDto = CacheStatsDto(),
    val isSyncing: Boolean = false,
    val isIngesting: Boolean = false,
    val ingestProgress: IngestProgressState = IngestProgressState(),
    val downloadBatches: List<OriginalDownloadBatch> = emptyList(),
    val mediaCacheRevision: Long = 0L,
    val toast: AppToast? = null,
    val engineVersion: String = "0.1.0"
) {
    val assets: List<AssetDto>
        get() = if (loadedAssetsScope == scope) loadedAssets else emptyList()

    val visibleTrashIds: List<String>
        get() = if (!isLoading && scope == LibraryScope.Trash && loadedAssetsScope == LibraryScope.Trash) {
            loadedAssets.filter { it.isTrashed }.map { it.id }
        } else emptyList()

    val currentScopeTitle: String
        get() = when (val s = scope) {
            LibraryScope.AllItems -> "全部素材"
            LibraryScope.Inbox -> "收件箱"
            LibraryScope.Recent -> "最近浏览"
            LibraryScope.Untagged -> "未打标签"
            LibraryScope.Trash -> "回收站"
            is LibraryScope.Folder -> folders.firstOrNull {
                it.id.equals(s.folderId, ignoreCase = true)
            }?.name ?: "文件夹"
            is LibraryScope.SmartFolder -> smartFolders.firstOrNull {
                it.id.equals(s.smartFolderId, ignoreCase = true)
            }?.name ?: "智能文件夹"
            is LibraryScope.Tag -> "#${s.tag}"
        }

    val activeFolderIdForCapture: String?
        get() = (scope as? LibraryScope.Folder)?.folderId
}

internal fun normalizeUuidKey(id: String): String = id.trim().uppercase(Locale.ROOT)

/**
 * Lock-free in-memory cache of resolved thumbnail & original file paths populated strictly on IO threads,
 * eliminating synchronous FFI roundtrips, SQLite locks, and `File.exists()` syscalls on Compose's main thread.
 */
internal class MediaPathCache(
    private val maxEntries: Int = 8192
) {
    private val entries = ConcurrentHashMap<String, CachedMediaPathsDto>()

    fun contains(assetId: String): Boolean = entries.containsKey(normalizeUuidKey(assetId))

    fun thumbnailPath(assetId: String, previewTier: Boolean): String? {
        val entry = entries[normalizeUuidKey(assetId)] ?: return null
        return if (previewTier) {
            entry.previewThumbPath ?: entry.gridThumbPath
        } else {
            entry.gridThumbPath ?: entry.previewThumbPath
        }
    }

    fun originalOrThumbPath(assetId: String): String? {
        val entry = entries[normalizeUuidKey(assetId)] ?: return null
        return entry.originalPath ?: entry.previewThumbPath ?: entry.gridThumbPath
    }

    fun putAll(batch: Map<String, CachedMediaPathsDto>) {
        if (batch.isEmpty()) return
        if (entries.size + batch.size > maxEntries) {
            entries.clear()
        }
        batch.forEach { (rawId, paths) ->
            entries[normalizeUuidKey(rawId)] = paths
        }
    }

    fun markResolvedEmpty(assetIds: Collection<String>, resolved: Map<String, CachedMediaPathsDto>) {
        if (entries.size + assetIds.size > maxEntries) {
            entries.clear()
        }
        assetIds.forEach { rawId ->
            val key = normalizeUuidKey(rawId)
            entries[key] = resolved[key] ?: CachedMediaPathsDto()
        }
    }

    fun updateOriginalPath(assetId: String, originalPath: String?) {
        val key = normalizeUuidKey(assetId)
        val existing = entries[key] ?: CachedMediaPathsDto()
        entries[key] = existing.copy(originalPath = originalPath)
    }

    fun clearOriginalPaths() {
        entries.keys.forEach { key ->
            entries.computeIfPresent(key) { _, cur -> cur.copy(originalPath = null) }
        }
    }

    fun invalidate(assetIds: Collection<String>) {
        assetIds.forEach { entries.remove(normalizeUuidKey(it)) }
    }

    fun invalidateMissingThumbnails() {
        entries.entries.removeIf { it.value.gridThumbPath == null && it.value.previewThumbPath == null }
    }

    fun size(): Int = entries.size
}

@Serializable
internal data class PendingPkceSession(
    val codeVerifier: String,
    val state: String,
    val redirectUri: String,
    val expiresAtMs: Long
)

internal sealed interface OAuthRedirectResult {
    data class Authorized(val code: String, val session: PendingPkceSession) : OAuthRedirectResult
    data class Failed(val message: String, val clearSession: Boolean) : OAuthRedirectResult
}

internal fun isLoopbackReturnRedirect(
    path: String?,
    code: String?,
    oauthError: String?
): Boolean {
    val cleanPath = path?.trim()?.trimEnd('/').orEmpty()
    return cleanPath.equals("/loopback-complete", ignoreCase = true) &&
        code.isNullOrBlank() &&
        oauthError.isNullOrBlank()
}

internal fun maskGoogleClientId(clientId: String): String {
    val trimmed = clientId.trim()
    if (trimmed.length <= 24) return trimmed
    return "${trimmed.take(12)}…${trimmed.takeLast(14)}"
}

internal fun evaluateOAuthRedirect(
    code: String?,
    returnedState: String?,
    oauthError: String?,
    session: PendingPkceSession?,
    nowMs: Long
): OAuthRedirectResult {
    if (!oauthError.isNullOrBlank()) {
        val msg = if (oauthError.equals("access_denied", ignoreCase = true)) {
            "Google 授权已取消"
        } else {
            "Google 授权失败：$oauthError"
        }
        return OAuthRedirectResult.Failed(msg, clearSession = true)
    }
    if (code.isNullOrBlank()) {
        return OAuthRedirectResult.Failed("Google 授权已取消", clearSession = true)
    }
    if (session == null) {
        return OAuthRedirectResult.Failed("授权会话已过期，请重新点击登录", clearSession = true)
    }
    if (nowMs > session.expiresAtMs) {
        return OAuthRedirectResult.Failed("授权会话已超时，请重新点击登录", clearSession = true)
    }
    if (returnedState != session.state) {
        return OAuthRedirectResult.Failed("OAuth 安全校验不匹配，请重试", clearSession = false)
    }
    return OAuthRedirectResult.Authorized(code.trim(), session)
}

internal fun sanitizeStagedFileName(
    displayName: String?,
    derivedExtension: String?,
    fallbackTimestampMs: Long = System.currentTimeMillis()
): String {
    val rawLeaf = displayName
        ?.trim()
        ?.substringAfterLast('/')
        ?.substringAfterLast('\\')
        ?.replace("..", "_")
        ?.replace(Regex("[^\\p{L}\\p{N}._-]"), "_")
        ?.trim('.', '_')
        .orEmpty()

    val cleanExt = derivedExtension
        ?.trim()
        ?.trimStart('.')
        ?.lowercase(Locale.ROOT)
        ?.filter { it.isLetterOrDigit() }
        ?.take(12)
        ?.takeIf { it.isNotEmpty() }

    if (rawLeaf.isEmpty()) {
        return "capture_$fallbackTimestampMs.${cleanExt ?: "bin"}"
    }
    val hasExt = rawLeaf.contains('.') && rawLeaf.substringAfterLast('.').let { ext ->
        ext.length in 1..10 && ext.all { it.isLetterOrDigit() }
    }
    return if (hasExt || cleanExt == null) rawLeaf else "$rawLeaf.$cleanExt"
}

internal fun computeStagingProgress(
    completedItems: Int,
    totalItems: Int,
    currentItemBytesRead: Long,
    currentItemTotalBytes: Long?,
    rangeStart: Float = 0.06f,
    rangeEnd: Float = 0.58f
): Float {
    val safeTotal = totalItems.coerceAtLeast(1)
    val safeCompleted = completedItems.coerceIn(0, safeTotal)
    if (safeCompleted >= safeTotal) return rangeEnd
    val safeBytesRead = currentItemBytesRead.coerceAtLeast(0L)
    val itemFraction = when {
        currentItemTotalBytes != null && currentItemTotalBytes > 0L ->
            (safeBytesRead.toDouble() / currentItemTotalBytes.toDouble()).toFloat().coerceIn(0f, 1f)
        safeBytesRead > 0L ->
            (1.0 - exp(-safeBytesRead.toDouble() / (512.0 * 1024.0))).toFloat().coerceIn(0f, 0.92f)
        else -> 0f
    }
    val overall = ((safeCompleted.toFloat() + itemFraction) / safeTotal.toFloat()).coerceIn(0f, 1f)
    return (rangeStart + overall * (rangeEnd - rangeStart)).coerceIn(rangeStart, rangeEnd)
}

internal fun buildEffectiveCriteria(scope: LibraryScope, base: FilterCriteriaDto): FilterCriteriaDto {
    val cleanBase = base.copy(
        folderId = null,
        includeSubfolders = true,
        onlyInbox = false,
        onlyUntagged = false,
        onlyRecentDays = null,
        onlyTrashed = false,
        includeTrashed = false
    )
    return when (scope) {
        LibraryScope.AllItems -> cleanBase
        LibraryScope.Inbox -> cleanBase.copy(onlyInbox = true)
        LibraryScope.Recent -> cleanBase.copy(onlyRecentDays = 14)
        LibraryScope.Untagged -> cleanBase.copy(onlyUntagged = true)
        LibraryScope.Trash -> cleanBase.copy(onlyTrashed = true, includeTrashed = true)
        is LibraryScope.Folder -> cleanBase.copy(folderId = scope.folderId, includeSubfolders = true)
        is LibraryScope.SmartFolder -> cleanBase
        is LibraryScope.Tag -> cleanBase.copy(tags = cleanBase.tags + scope.tag)
    }
}

internal fun collectFolderSubtreeIds(rootFolderId: String, folders: List<FolderDto>): Set<String> {
    val targetRoot = normalizeUuidKey(rootFolderId)
    val childrenByParent = folders.groupBy { it.parentId?.let(::normalizeUuidKey) }
    val visited = mutableSetOf<String>()
    val stack = ArrayDeque<String>()
    stack.add(targetRoot)
    while (stack.isNotEmpty()) {
        val current = stack.removeLast()
        if (!visited.add(current)) continue
        childrenByParent[current].orEmpty().forEach { child ->
            stack.add(normalizeUuidKey(child.id))
        }
    }
    return visited
}

internal fun recordRecentFolderVisit(history: List<String>, folderId: String): List<String> {
    val clean = folderId.trim()
    if (clean.isEmpty()) return history
    val filtered = history.filterNot { it.equals(clean, ignoreCase = true) }
    return (listOf(clean) + filtered).take(2)
}

internal fun resolveRecentFolderBounceTarget(
    history: List<String>,
    currentFolderId: String?,
    validFolderIds: Set<String>
): String? {
    val validNorm = validFolderIds.map(::normalizeUuidKey).toSet()
    val validHistory = history.filter { normalizeUuidKey(it) in validNorm }
    if (validHistory.isEmpty()) return null
    val first = validHistory.first()
    if (currentFolderId != null && first.equals(currentFolderId, ignoreCase = true)) {
        return validHistory.getOrNull(1)
    }
    return first
}

internal fun mergeSyncBackendUpsert(
    current: DriveSyncConfigDto,
    profile: SyncBackendProfileDto
): DriveSyncConfigDto {
    val list = current.resolvedBackends().toMutableList()
    val idx = list.indexOfFirst { it.id.equals(profile.id, ignoreCase = true) }
    if (idx >= 0) {
        list[idx] = profile
    } else {
        list.add(profile)
    }
    val adjusted = if (profile.isPrimary) {
        list.map { item -> item.copy(isPrimary = item.id.equals(profile.id, ignoreCase = true)) }
    } else {
        list
    }
    return current.copy(backends = adjusted).synchronizePrimaryFields()
}

internal fun removeSyncBackendFromConfig(
    current: DriveSyncConfigDto,
    backendId: String
): DriveSyncConfigDto {
    val remaining = current.resolvedBackends().filterNot { it.id.equals(backendId, ignoreCase = true) }
    if (remaining.isEmpty()) {
        return current.copy(
            mode = "localOnly",
            localLibraryPath = "",
            backends = emptyList()
        )
    }
    return current.copy(backends = remaining).synchronizePrimaryFields()
}

internal fun applyPrimaryGoogleDriveSettings(
    current: DriveSyncConfigDto,
    rootFolderName: String? = null,
    sharedFolderUrlOrId: String? = null
): DriveSyncConfigDto {
    val nextRoot = rootFolderName?.trim()?.ifBlank { "Charkle" }
    val nextShared = sharedFolderUrlOrId?.trim()
    val resolved = current.resolvedBackends()
    val googleIdx = resolved.indexOfFirst { isGoogleDriveBackendMode(it.mode) && it.isPrimary }
        .takeIf { it >= 0 }
        ?: resolved.indexOfFirst { isGoogleDriveBackendMode(it.mode) }
    if (googleIdx < 0) {
        return current.copy(
            rootFolderName = nextRoot ?: current.rootFolderName,
            sharedFolderUrlOrId = nextShared ?: current.sharedFolderUrlOrId
        )
    }
    val target = resolved[googleIdx]
    val updatedProfile = target.copy(
        rootFolderName = nextRoot ?: target.rootFolderName,
        sharedFolderUrlOrId = nextShared ?: target.sharedFolderUrlOrId
    )
    val updatedBackends = resolved.toMutableList().apply { set(googleIdx, updatedProfile) }
    return current.copy(backends = updatedBackends).synchronizePrimaryFields()
}

internal sealed interface ManualTitleRenameDecision {
    data object Skip : ManualTitleRenameDecision
    data class RenameImmediately(val rename: PendingTitleFileRename) : ManualTitleRenameDecision
    data class PromptUser(val rename: PendingTitleFileRename) : ManualTitleRenameDecision
}

internal fun evaluateManualTitleRename(
    asset: AssetDto,
    suggestedFileName: String,
    preference: RenameFileWithTitlePreference,
): ManualTitleRenameDecision {
    if (asset.mediaKind == "webBookmark") return ManualTitleRenameDecision.Skip
    if (suggestedFileName.isBlank() || suggestedFileName == asset.fileName) {
        return ManualTitleRenameDecision.Skip
    }
    val pending = PendingTitleFileRename(
        assetId = asset.id,
        title = asset.title,
        fileName = suggestedFileName,
    )
    return when (preference) {
        RenameFileWithTitlePreference.Always -> ManualTitleRenameDecision.RenameImmediately(pending)
        RenameFileWithTitlePreference.Ask -> ManualTitleRenameDecision.PromptUser(pending)
    }
}

class CharkleAppStore(
    private val context: Context,
    val repository: CharkleRepository,
    private val vault: AndroidSecretVault? = null
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val prefs = context.getSharedPreferences("charkle_ui_prefs", Context.MODE_PRIVATE)
    private val mediaPathCache = MediaPathCache()
    private val structuredDocCache = ConcurrentHashMap<String, StructuredDocumentPayloadDto>()
    private val assetTextCache = ConcurrentHashMap<String, String>()
    private val pkceJson = Json { ignoreUnknownKeys = true }

    private val _state = MutableStateFlow(
        CharkleUiState(
            columnCount = prefs.getInt("column_count", 2).coerceIn(1, 7),
            galleryLayoutMode = GalleryLayoutMode.entries.firstOrNull {
                it.wireId == prefs.getString("gallery_layout_mode", GalleryLayoutMode.VerticalMasonry.wireId)
            } ?: GalleryLayoutMode.VerticalMasonry,
            isSidebarCollapsed = prefs.getBoolean("sidebar_collapsed", false),
            appearanceMode = CharkleAppearanceMode.entries.getOrElse(
                prefs.getInt("appearance_mode", 0)
            ) { CharkleAppearanceMode.System },
            followSystemAccentOnControls = prefs.getBoolean("follow_system_accent", false),
            useWallpaperWorkspaceTint = prefs.getBoolean("use_wallpaper_workspace_tint", false),
            defaultColorProofing = prefs.getBoolean("default_color_proofing", false),
            autoRotateVideoFullscreen = prefs.getBoolean("auto_rotate_video_fullscreen", true),
            preferredVideoQualityMode = prefs.getString("preferred_video_quality_mode", "auto") ?: "auto",
            localImportMode = LocalImportMode.fromWire(prefs.getString("local_import_mode", null)),
            renameFileWithTitle = RenameFileWithTitlePreference.fromWire(
                prefs.getString("rename_file_with_title", null)
            ),
            engineVersion = repository.engineVersion()
        )
    )
    val state: StateFlow<CharkleUiState> = _state.asStateFlow()

    private var bootstrapJob: Job? = null
    private val syncInFlight = AtomicBoolean(false)
    private val syncConfigMutex = Mutex()
    private val lastSyncCompletedAtMs = AtomicLong(0L)
    private val lastConflictNoticeAtMs = AtomicLong(0L)
    private val activeIngestCount = AtomicInteger(0)
    private val libraryGeneration = AtomicLong(0L)
    private val assetsGeneration = AtomicLong(0L)
    private val inboxGeneration = AtomicLong(0L)
    private val boardsGeneration = AtomicLong(0L)

    private var toastJob: Job? = null
    private var searchDebounceJob: Job? = null
    private var assetsLoadJob: Job? = null
    private var inboxLoadJob: Job? = null
    private var libraryLoadJob: Job? = null
    private var eventReloadCoalesceJob: Job? = null
    private var eventReloadNeedsStructure = false
    private var boardLoadJob: Job? = null
    private var widgetRefreshJob: Job? = null
    private var highlightJob: Job? = null
    private var mediaPrefetchJob: Job? = null
    private var googleLoopbackJob: Job? = null
    private val pendingPrefetchIds = ConcurrentHashMap.newKeySet<String>()
    private val pendingImportSessions = ConcurrentHashMap<String, PendingLocalImportSession>()
    private val pendingTrashSessions = ConcurrentHashMap<String, PendingTrashSession>()

    private data class PendingLocalImportSession(
        val requestId: String,
        val uris: List<Uri>,
        val treeUris: List<Uri>,
        val targetFolderId: String?,
        val onReleasePermissions: (() -> Unit)?,
        val onStartImport: (() -> Unit)?,
        val onError: (String) -> Unit,
        val onDone: () -> Unit,
    )

    private data class PendingTrashSession(
        val requestId: String,
        val plan: MoveVerificationPlan,
        val onReleasePermissions: (() -> Unit)?,
    )

    @Volatile
    private var pendingGooglePkce: PendingPkceSession? = null

    @Volatile
    private var activeGoogleLoopbackSessionId: String? = null

    @Volatile
    private var googleLoopbackCallbackReceived: Boolean = false

    private var googleOAuthResumeCheckJob: Job? = null

    private val originalLeaseBackend = object : OriginalCacheLeaseBackend {
        override suspend fun beginLease(assetIds: List<String>): String? =
            repository.beginOriginalCacheLease(assetIds)

        override suspend fun endLease(token: String) {
            repository.endOriginalCacheLease(token)
        }
    }

    private val originalLeaseManager = TimedOriginalLeaseManager(
        scope = scope,
        backend = originalLeaseBackend,
    )

    val originalDownloadCenter: OriginalDownloadCenter = OriginalDownloadCenter(
        scope = scope,
        executor = OriginalDownloadExecutor { assetId, consumerId, onProgress ->
            val path = repository.downloadOriginalWithProgress(
                assetId = assetId,
                consumerId = consumerId,
                onProgress = onProgress,
            )
            val file = File(path)
            check(isVerifiedOriginalFile(file)) { "原文件不可用" }
            mediaPathCache.updateOriginalPath(assetId, file.absolutePath)
            bumpMediaCacheRevision()
            file
        },
        canceller = OriginalDownloadCanceller { consumerId ->
            repository.cancelOriginalDownloadConsumer(consumerId)
        },
        leaseBackend = originalLeaseBackend,
        parallelism = 4,
        onSummary = { summary -> showToast(summary, tone = AppToastTone.Success) },
    )

    init {
        scope.launch {
            repository.openState.collect { status ->
                _state.update { it.copy(libraryOpenState = status) }
            }
        }
        scope.launch {
            repository.events.collect { rawEvent ->
                handleEngineEvent(rawEvent)
            }
        }
        scope.launch {
            originalDownloadCenter.batches.collect { batches ->
                _state.update { it.copy(downloadBatches = batches) }
            }
        }
    }

    private fun handleEngineEvent(rawEvent: String) {
        val envelope = repository.decodeEngineEvent(rawEvent)
        if (envelope == null) {
            scheduleCoalescedLibraryReload()
            return
        }
        when (envelope.type) {
            "syncStatus" -> {
                val payload = envelope.payload ?: return
                val status = repository.decodeSyncStatus(payload) ?: return
                _state.update { it.copy(syncStatus = status) }
            }
            "syncProgressiveThumbnails" -> {
                val ids = envelope.payload?.let(repository::decodeUuidList).orEmpty()
                if (ids.isNotEmpty()) {
                    mediaPathCache.invalidate(ids)
                    bumpMediaCacheRevision()
                }
            }
            "syncConflictsResolved" -> {
                notifySyncConflictsResolved()
            }
            "assetEnriched" -> scheduleCoalescedLibraryReload(refreshStructure = false)
            "boardUpdated" -> scheduleBoardsReload()
            else -> {
                scheduleCoalescedLibraryReload()
            }
        }
    }

    private fun scheduleCoalescedLibraryReload(refreshStructure: Boolean = true) {
        eventReloadNeedsStructure = eventReloadNeedsStructure || refreshStructure
        if (eventReloadCoalesceJob?.isActive == true) return
        eventReloadCoalesceJob = scope.launch {
            delay(80)
            val needsStructure = eventReloadNeedsStructure
            eventReloadNeedsStructure = false
            val refreshStructure = needsStructure || libraryLoadJob?.isActive == true
            reloadLibrary(quiet = true, refreshStructure = refreshStructure)
        }
    }

    private fun scheduleBoardsReload() {
        val generation = boardsGeneration.incrementAndGet()
        boardLoadJob?.cancel()
        boardLoadJob = scope.launch {
            delay(80)
            val boards = readLibraryQuery { repository.fetchBoards() }
            if (generation != boardsGeneration.get()) return@launch
            if (boards != null) {
                _state.update { it.copy(boards = boards) }
            } else {
                showLibraryReadError { scheduleBoardsReload() }
            }
        }
    }

    private fun scheduleWidgetRefresh() {
        widgetRefreshJob?.cancel()
        widgetRefreshJob = scope.launch(Dispatchers.IO) {
            delay(1500)
            InspirationGlanceWidget.updateAllWidgets(context)
        }
    }

    fun isLibraryReady() = repository.openState.value == LibraryOpenState.Ready

    fun bootstrap(forceRetry: Boolean = false) {
        if (bootstrapJob?.isActive == true || _state.value.isBootstrapped) return
        bootstrapJob = scope.launch {
            if (repository.ensureOpen(forceRetry).isFailure) {
                _state.update { it.copy(isLoading = false) }
                return@launch
            }
            val version = repository.engineVersionAsync()
            val count = readLibraryQuery { repository.libraryAssetCount() }
            val eligible = prefs.getBoolean("quickstart_eligible", count == 0L)
            if (!prefs.contains("quickstart_eligible")) {
                prefs.edit().putBoolean("quickstart_eligible", eligible).apply()
            }
            _state.update {
                it.copy(engineVersion = version, isBootstrapped = true, isLoading = true,
                    libraryAssetCount = count,
                    showLongPressHint = eligible && !prefs.getBoolean("quickstart_long_press_seen", false))
            }
            val drainedConflicts = runCatching { repository.drainPendingContentConflicts() }
                .getOrDefault(emptyList())
            if (drainedConflicts.isNotEmpty()) {
                notifySyncConflictsResolved()
            }
            reloadLibrary(quiet = false)
            loadSyncAndStorage()
            scope.launch(Dispatchers.IO) {
                val moved = runCatching { repository.migrateOriginalsToReadableLayout() }.getOrDefault(0L)
                if (moved > 0L) {
                    mediaPathCache.clearOriginalPaths()
                    bumpMediaCacheRevision()
                }
            }
            reconcileBackgroundSyncSchedule()
            syncQuietlyIfReady(respectAutoSyncEnabled = true)
        }
    }

    fun retryBootstrap() = bootstrap(forceRetry = true)

    fun markLongPressSeen() {
        if (!_state.value.showLongPressHint) return
        _state.update { it.copy(showLongPressHint = false) }
        prefs.edit().putBoolean("quickstart_long_press_seen", true).apply()
    }

    fun selectTab(tab: PrimaryTab) {
        _state.update { it.copy(activeTab = tab, isMultiSelectMode = false, selectedAssetIds = emptySet()) }
        if (tab == PrimaryTab.Inbox) {
            scheduleInboxReload()
        }
    }

    fun selectScope(newScope: LibraryScope) {
        searchDebounceJob?.cancel()
        _state.update { current ->
            val nextRecent = if (newScope is LibraryScope.Folder) {
                recordRecentFolderVisit(current.recentFolderIds, newScope.folderId)
            } else {
                current.recentFolderIds
            }
            current.copy(
                activeTab = PrimaryTab.Library,
                scope = newScope,
                recentFolderIds = nextRecent,
                isMultiSelectMode = false,
                selectedAssetIds = emptySet()
            )
        }
        scheduleAssetsReload()
    }

    fun toggleRecentTwoFolders(): Boolean {
        val current = _state.value
        val validIds = current.folders.map { it.id }.toSet()
        val currentFolderId = (current.scope as? LibraryScope.Folder)?.folderId
        val targetId = resolveRecentFolderBounceTarget(current.recentFolderIds, currentFolderId, validIds)
            ?: return false
        selectScope(LibraryScope.Folder(targetId))
        return true
    }

    fun setAspectShapeFilter(shape: String?) {
        searchDebounceJob?.cancel()
        _state.update { it.copy(criteria = it.criteria.copy(shape = shape)) }
        scheduleAssetsReload()
    }

    fun toggleOnlyPinnedOfflineFilter() {
        searchDebounceJob?.cancel()
        _state.update {
            it.copy(criteria = it.criteria.copy(onlyPinnedOffline = !it.criteria.onlyPinnedOffline))
        }
        scheduleAssetsReload()
    }

    fun toggleTagFilter(tag: String) {
        searchDebounceJob?.cancel()
        val current = _state.value.criteria.tags
        val next = if (tag in current) current - tag else current + tag
        _state.update { it.copy(criteria = it.criteria.copy(tags = next)) }
        scheduleAssetsReload()
    }

    fun setGalleryLayoutMode(mode: GalleryLayoutMode) {
        prefs.edit().putString("gallery_layout_mode", mode.wireId).apply()
        _state.update { it.copy(galleryLayoutMode = mode) }
    }

    fun toggleVisualFilterBar() {
        _state.update { it.copy(isVisualFilterBarOpen = !it.isVisualFilterBarOpen) }
    }

    fun setVisualFilterBarOpen(open: Boolean) {
        _state.update { it.copy(isVisualFilterBarOpen = open) }
    }

    fun toggleSidebarCollapsed() {
        _state.update { current ->
            val next = !current.isSidebarCollapsed
            prefs.edit().putBoolean("sidebar_collapsed", next).apply()
            current.copy(isSidebarCollapsed = next)
        }
    }

    fun setInspectorDetailsExpanded(expanded: Boolean) {
        _state.update { it.copy(inspectorDetailsExpanded = expanded) }
    }

    fun setSearchQuery(query: String) {
        _state.update { it.copy(criteria = it.criteria.copy(searchQuery = query)) }
        searchDebounceJob?.cancel()
        assetsLoadJob?.cancel()
        searchDebounceJob = scope.launch {
            delay(140)
            reloadAssetsNow()
        }
    }

    fun setColorFilter(hex: String?) {
        searchDebounceJob?.cancel()
        _state.update { it.copy(criteria = it.criteria.copy(selectedColorHex = hex)) }
        scheduleAssetsReload()
    }

    fun toggleColorFilter(hex: String) {
        val current = _state.value.criteria.selectedColorHex
        setColorFilter(if (current.equals(hex, ignoreCase = true)) null else hex)
    }

    fun setColorTolerance(tolerance: Double) {
        _state.update { it.copy(criteria = it.criteria.copy(colorTolerance = tolerance.coerceIn(10.0, 55.0))) }
        searchDebounceJob?.cancel()
        assetsLoadJob?.cancel()
        searchDebounceJob = scope.launch {
            delay(100)
            reloadAssetsNow()
        }
    }

    fun toggleMediaKindFilter(kind: String) {
        searchDebounceJob?.cancel()
        val current = _state.value.criteria.kinds
        val next = if (kind in current) current - kind else current + kind
        _state.update { it.copy(criteria = it.criteria.copy(kinds = next)) }
        scheduleAssetsReload()
    }

    fun setMinRatingFilter(minRating: Int) {
        searchDebounceJob?.cancel()
        _state.update { it.copy(criteria = it.criteria.copy(minRating = minRating)) }
        scheduleAssetsReload()
    }

    fun setSortOrder(sortBy: String) {
        searchDebounceJob?.cancel()
        _state.update { it.copy(criteria = it.criteria.copy(sortBy = sortBy)) }
        scheduleAssetsReload()
    }

    fun clearAllFilters() {
        searchDebounceJob?.cancel()
        _state.update { it.copy(criteria = FilterCriteriaDto()) }
        scheduleAssetsReload()
    }

    fun setColumnCount(cols: Int) {
        val clamped = cols.coerceIn(1, 7)
        prefs.edit().putInt("column_count", clamped).apply()
        _state.update { it.copy(columnCount = clamped) }
    }

    fun selectInspectedAsset(assetId: String?) {
        _state.update { it.copy(inspectedAssetId = assetId) }
    }

    fun toggleTabletInspector() {
        _state.update { it.copy(isTabletInspectorVisible = !it.isTabletInspectorVisible) }
    }

    fun openPinterestExplore() {
        _state.update { it.copy(showPinterestExplore = true) }
    }

    fun closePinterestExplore() {
        _state.update { it.copy(showPinterestExplore = false) }
    }

    fun requestOpenCaptureFromIntent() {
        _state.update { it.copy(pendingOpenCapture = true) }
    }

    fun consumePendingOpenCapture() {
        _state.update { it.copy(pendingOpenCapture = false) }
    }

    fun requestOpenAssetFromIntent(assetId: String) {
        requestLeaveMoodboardThen {
            val cleanId = normalizeUuidKey(assetId)
            if (cleanId.isEmpty()) return@requestLeaveMoodboardThen
            searchDebounceJob?.cancel()
            _state.update {
                it.copy(
                    activeTab = PrimaryTab.Library,
                    scope = LibraryScope.AllItems,
                    criteria = FilterCriteriaDto(),
                    activeMoodboardId = null,
                    showPinterestExplore = false,
                    pendingOpenAssetId = cleanId
                )
            }
            if (isLibraryReady()) scheduleAssetsReload()
        }
    }

    fun consumePendingOpenAsset() {
        _state.update { it.copy(pendingOpenAssetId = null) }
    }

    fun openMoodboard(boardId: String) {
        if (state.value.activeMoodboardId == boardId) return
        requestLeaveMoodboardThen {
            _state.update { it.copy(activeMoodboardId = boardId) }
        }
    }

    fun closeMoodboard() {
        requestLeaveMoodboardThen {
            _state.update { it.copy(activeMoodboardId = null) }
            reloadLibrary(quiet = true)
        }
    }

    fun createMoodboard(title: String, openImmediately: Boolean = true) {
        if (!isLibraryReady()) return
        scope.launch {
            runCatching { repository.createBoard(title) }
                .onSuccess { doc ->
                    reloadLibrary(quiet = true)
                    showToast("已创建情绪板「${doc.title}」")
                    if (openImmediately) {
                        openMoodboard(doc.id)
                    }
                }
                .onFailure { showToast("创建情绪板失败：${it.message}") }
        }
    }

    fun renameMoodboard(boardId: String, newTitle: String) {
        if (!isLibraryReady()) return
        val clean = newTitle.trim()
        if (clean.isEmpty()) return
        scope.launch {
            runCatching {
                val doc = repository.fetchBoard(boardId) ?: return@runCatching null
                repository.saveBoardEdit(doc.copy(title = clean), doc)
            }.onSuccess { saved ->
                if (saved != null) {
                    reloadLibrary(quiet = true)
                    showToast("已重命名为「${saved.title}」")
                }
            }.onFailure { showToast("重命名失败：${it.message}") }
        }
    }

    fun deleteMoodboard(boardId: String) {
        if (!isLibraryReady()) return
        if (state.value.activeMoodboardId == boardId) {
            requestLeaveMoodboardThen {
                closeMoodboard()
                deleteMoodboard(boardId)
            }
            return
        }
        scope.launch {
            runCatching { repository.deleteBoard(boardId) }
                .onSuccess {
                    if (_state.value.activeMoodboardId == boardId) {
                        closeMoodboard()
                    }
                    reloadLibrary(quiet = true)
                    showToast("已删除情绪板")
                }
                .onFailure { showToast("删除情绪板失败：${it.message}") }
        }
    }

    fun toggleMoodboardPinnedOffline(boardId: String, pinned: Boolean) {
        if (!isLibraryReady()) return
        scope.launch {
            runCatching { repository.setBoardPinnedOffline(boardId, pinned) }
                .onSuccess {
                    reloadLibrary(quiet = true)
                    showToast(if (pinned) "已离线置顶该情绪板" else "已取消情绪板离线置顶")
                }
        }
    }

    suspend fun loadMoodboard(boardId: String): MoodboardDocumentDto? {
        val doc = runCatching { repository.fetchBoard(boardId) }.getOrNull() ?: return null
        val refIds = doc.nodes.mapNotNull { it.referencedAssetId } + doc.candidateAssetIds
        if (refIds.isNotEmpty()) {
            warmMediaPaths(refIds)
        }
        return doc
    }

    private var activeBoardSave: MoodboardSaveCoordinator? = null

    internal fun boardSaveCoordinator(boardId: String): MoodboardSaveCoordinator {
        activeBoardSave?.takeIf { it.boardId == boardId }?.let { return it }
        return MoodboardSaveCoordinator(
            boardId = boardId,
            scope = scope,
            save = { document, base -> saveMoodboard(document, base) },
            notify = { message, success ->
                showToast(message, tone = if (success) AppToastTone.Success else AppToastTone.Error)
            }
        ).also { activeBoardSave = it }
    }

    fun requestLeaveMoodboardThen(action: () -> Unit) {
        val current = activeBoardSave
        if (current != null && current.boardId == state.value.activeMoodboardId) {
            current.requestLeave(action)
        } else action()
    }

    suspend fun saveMoodboard(
        document: MoodboardDocumentDto,
        base: MoodboardDocumentDto? = null
    ): Result<MoodboardDocumentDto> {
        if (!isLibraryReady()) return Result.failure(LibraryNotOpenException())
        return runCatching {
            if (base != null) repository.saveBoardEdit(document, base)
            else repository.saveBoard(document)
        }.onSuccess { reloadLibrary(quiet = true) }
    }

    suspend fun solveEditorialLayout(
        document: MoodboardDocumentDto,
        containerWidth: Double
    ): EditorialLayoutResultDto? {
        return runCatching { repository.solveEditorialLayout(document, containerWidth) }.getOrNull()
    }

    suspend fun exportBoardPngFile(boardId: String, title: String): File? = withContext(Dispatchers.IO) {
        runCatching {
            val bytes = repository.exportBoardImageBytes(boardId)
            val safeName = title.replace(Regex("[^a-zA-Z0-9\\u4e00-\\u9fa5._-]"), "_").ifBlank { "moodboard" }
            val dir = File(context.cacheDir, "exports").apply { mkdirs() }
            File(dir, "${safeName}_${System.currentTimeMillis()}.png").apply { writeBytes(bytes) }
        }.getOrNull()
    }

    suspend fun exportBoardFigmaBridgeFile(
        boardId: String,
        title: String
    ): Pair<File, FigmaBridgeExportReportDto>? = withContext(Dispatchers.IO) {
        runCatching {
            val safeName = title.replace(Regex("[^a-zA-Z0-9\\u4e00-\\u9fa5._-]"), "_").ifBlank { "moodboard" }
            val dir = File(context.cacheDir, "exports").apply { mkdirs() }
            val outFile = File(dir, "${safeName}.charkleboard")
            val report = repository.exportBoardFigmaBridge(boardId, outFile.absolutePath)
            outFile to report
        }.getOrNull()
    }

    fun revealAssetFromMoodboard(assetId: String, sourceBoardId: String) {
        requestLeaveMoodboardThen {
            searchDebounceJob?.cancel()
            highlightJob?.cancel()
            _state.update {
                it.copy(
                    activeMoodboardId = null,
                    activeTab = PrimaryTab.Library,
                    scope = LibraryScope.AllItems,
                    inspectedAssetId = assetId,
                    highlightedAssetId = assetId
                )
            }
            highlightJob = scope.launch {
                reloadAssetsNow()
                showToast(
                    message = "已在素材库中定位素材",
                    actionLabel = "返回情绪板",
                    onAction = { openMoodboard(sourceBoardId) }
                )
                delay(3200)
                _state.update { if (it.highlightedAssetId == assetId) it.copy(highlightedAssetId = null) else it }
            }
        }
    }

    fun setLocalImportMode(mode: LocalImportMode) {
        prefs.edit().putString("local_import_mode", mode.wireValue).apply()
        _state.update { it.copy(localImportMode = mode) }
    }

    fun setRenameFileWithTitle(preference: RenameFileWithTitlePreference) {
        prefs.edit().putString("rename_file_with_title", preference.wireValue).apply()
        _state.update { it.copy(renameFileWithTitle = preference) }
    }

    private fun notifySyncConflictsResolved() {
        mediaPathCache.clearOriginalPaths()
        bumpMediaCacheRevision()
        scheduleCoalescedLibraryReload(refreshStructure = true)
        val now = System.currentTimeMillis()
        val prev = lastConflictNoticeAtMs.get()
        if (now - prev >= 2_500L && lastConflictNoticeAtMs.compareAndSet(prev, now)) {
            showToast(SYNC_CONFLICT_NOTICE_TEXT, tone = AppToastTone.Warning)
        }
    }

    /**
     * Strictly resolves ONLY a verified cached or cloud-downloaded real original file.
     * NEVER falls back to `Grid520` / `Preview1400` thumbnails.
     *
     * When [source] is non-null (e.g. `OpenExternal` or `Share`), missing cloud originals are
     * fetched through [originalDownloadCenter] so the M3 Download Activity Card displays live
     * progress, speed/ETA, cancellation and retry actions, and a 5-minute `OriginalCacheLease` is
     * retained so external apps can stream from `FileProvider` without LRU eviction.
     */
    suspend fun resolveStrictOriginalFile(
        assetId: String,
        source: OriginalDownloadSource? = null,
        assetHint: AssetDto? = null,
    ): Result<File> = withContext(Dispatchers.IO) {
        val canonicalId = normalizeAssetKey(assetId)
        val leaseToken = originalLeaseManager.acquire(listOf(canonicalId))
        var leaseRetained = false
        try {
            val cached = repository.cachedOriginalPathAsync(canonicalId)
                ?.let(::File)
                ?.takeIf { isVerifiedOriginalFile(it) }
            if (cached != null) {
                mediaPathCache.updateOriginalPath(canonicalId, cached.absolutePath)
                runCatching { repository.touchCachedOriginals(listOf(canonicalId)) }
                if (source != null) {
                    originalLeaseManager.retainFor(
                        token = leaseToken,
                        durationMs = OriginalShareContract.SHARE_LEASE_TTL_MS,
                        slotKey = "single_${source.name}",
                    )
                    leaseRetained = true
                }
                return@withContext Result.success(cached)
            }

            if (source != null) {
                val asset = assetHint ?: lookupAssetsById(listOf(canonicalId))[canonicalId]
                val downloadFile = asset?.let { OriginalDownloadFile.fromAsset(it) }
                    ?: OriginalDownloadFile(id = canonicalId, name = canonicalId, sizeBytes = 0L)
                val batchResult = originalDownloadCenter.downloadBatch(
                    files = listOf(downloadFile),
                    source = source,
                    showsSuccessSummary = false,
                )
                if (batchResult.cancelled) {
                    return@withContext Result.failure(CancellationException("已取消"))
                }
                val file = batchResult.resolved[canonicalId]?.takeIf { isVerifiedOriginalFile(it) }
                if (file != null) {
                    mediaPathCache.updateOriginalPath(canonicalId, file.absolutePath)
                    bumpMediaCacheRevision()
                    originalLeaseManager.retainFor(
                        token = leaseToken,
                        durationMs = OriginalShareContract.SHARE_LEASE_TTL_MS,
                        slotKey = "single_${source.name}",
                    )
                    leaseRetained = true
                    return@withContext Result.success(file)
                }
                val reason = batchResult.failed[canonicalId] ?: "原文件不可用"
                return@withContext Result.failure(IllegalStateException(reason))
            }

            runCatching {
                val path = repository.originalPathOrDownload(canonicalId)
                val file = File(path)
                check(isVerifiedOriginalFile(file)) { "原文件不可用" }
                mediaPathCache.updateOriginalPath(canonicalId, file.absolutePath)
                bumpMediaCacheRevision()
                file
            }
        } finally {
            if (!leaseRetained) {
                originalLeaseManager.releaseNow(leaseToken)
            }
        }
    }

    /**
     * Resolves strictly the actual cached or cloud-downloaded original file for external open
     * (wired through [originalDownloadCenter] with a 5-minute eviction lease, never thumbnails).
     */
    suspend fun resolveActualOriginalForExternalOpen(
        assetId: String,
        assetHint: AssetDto? = null,
    ): Result<File> = resolveStrictOriginalFile(
        assetId = assetId,
        source = OriginalDownloadSource.OpenExternal,
        assetHint = assetHint,
    )

    /**
     * Resolves the highest-fidelity image strictly for in-app visual display (falling back to cached
     * preview/grid thumbnails when offline). MUST NEVER be used for sharing or external app open.
     */
    suspend fun resolveDisplayPreviewFile(assetId: String): File? = withContext(Dispatchers.IO) {
        val strict = resolveStrictOriginalFile(assetId, source = null).getOrNull()
        if (strict != null) return@withContext strict
        warmMediaPaths(listOf(assetId))
        mediaPathCache.originalOrThumbPath(assetId)?.let(::File)
    }

    /**
     * Unified single-item & uncapped multi-select batch original share pipeline.
     */
    fun shareAssets(
        hostContext: Context,
        assetIds: List<String>,
        exactVersion: Boolean = false,
        exitMultiSelectOnSuccess: Boolean = false,
    ) {
        if (assetIds.isEmpty()) return
        scope.launch {
            val outcome = try {
                executeUnifiedOriginalShare(
                    selectedAssetIds = assetIds,
                    exactVersion = exactVersion,
                    deduplicateIds = { ids, exact ->
                        repository.deduplicateExportAssetIds(ids, exactVersion = exact)
                    },
                    fetchAssetsById = { ids -> lookupAssetsById(ids) },
                    acquireLease = { ids -> originalLeaseManager.acquire(ids) },
                    retainLease = { token, durationMs ->
                        originalLeaseManager.retainFor(
                            token = token,
                            durationMs = durationMs,
                            slotKey = "share",
                        )
                    },
                    releaseLease = { token -> originalLeaseManager.releaseNow(token) },
                    lookupCachedOriginals = { ids -> repository.cachedOriginalPaths(ids) },
                    touchCachedOriginals = { ids -> repository.touchCachedOriginals(ids) },
                    downloadMissingOriginals = { missingFiles ->
                        originalDownloadCenter.downloadBatch(
                            files = missingFiles,
                            source = OriginalDownloadSource.Share,
                            showsSuccessSummary = false,
                        )
                    },
                    onOriginalsMaterialized = { filesById ->
                        filesById.forEach { (id, file) ->
                            mediaPathCache.updateOriginalPath(id, file.absolutePath)
                        }
                        bumpMediaCacheRevision()
                    },
                    dispatchShare = { payload ->
                        launchOriginalSharePayload(hostContext, payload)
                    },
                )
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                BatchOriginalShareOutcome.AllFailed(assetIds.size)
            }

            when (outcome) {
                BatchOriginalShareOutcome.EmptySelection,
                BatchOriginalShareOutcome.Cancelled -> Unit
                is BatchOriginalShareOutcome.Shared -> {
                    if (exitMultiSelectOnSuccess && outcome.failedCount == 0) {
                        toggleMultiSelect(false)
                    }
                    outcome.warningMessage?.let { msg ->
                        showToast(msg, tone = AppToastTone.Warning)
                    }
                }
                is BatchOriginalShareOutcome.AllFailed -> {
                    showToast(outcome.warningMessage, tone = AppToastTone.Warning)
                }
                is BatchOriginalShareOutcome.DispatchFailed -> {
                    showToast(outcome.warningMessage, tone = AppToastTone.Error)
                }
            }
        }
    }

    fun shareAsset(
        hostContext: Context,
        asset: AssetDto,
        exactVersion: Boolean = true,
    ) {
        shareAssets(
            hostContext = hostContext,
            assetIds = listOf(asset.id),
            exactVersion = exactVersion,
            exitMultiSelectOnSuccess = false,
        )
    }

    fun cancelOriginalDownloadBatch(batchId: String) {
        originalDownloadCenter.cancelBatch(batchId)
    }

    fun dismissOriginalDownloadBatch(batchId: String) {
        originalDownloadCenter.dismissBatch(batchId)
    }

    fun retryFailedOriginalDownloadBatch(batchId: String) {
        originalDownloadCenter.retryFailed(batchId)
    }

    fun selectFailedAssetsInGallery(assetIds: List<String>) {
        requestLeaveMoodboardThen {
            val canonical = assetIds.map(::normalizeAssetKey).filter { it.isNotEmpty() }.distinct()
            if (canonical.isEmpty()) return@requestLeaveMoodboardThen

            val snapshot = _state.value
            val visibleById = snapshot.assets.associateBy { normalizeAssetKey(it.id) }
            val allVisibleInCurrentScope = snapshot.activeTab == PrimaryTab.Library &&
                canonical.all { visibleById.containsKey(it) }

            if (allVisibleInCurrentScope) {
                val matchedOriginalIds = canonical.mapNotNull { visibleById[it]?.id }.toSet()
                _state.update {
                    it.copy(
                        activeMoodboardId = null,
                        showPinterestExplore = false,
                        isMultiSelectMode = true,
                        selectedAssetIds = matchedOriginalIds,
                        inspectedAssetId = matchedOriginalIds.firstOrNull() ?: it.inspectedAssetId,
                        highlightedAssetId = matchedOriginalIds.firstOrNull(),
                    )
                }
                return@requestLeaveMoodboardThen
            }

            searchDebounceJob?.cancel()
            highlightJob?.cancel()
            val needsReload = snapshot.scope != LibraryScope.AllItems || snapshot.criteria != FilterCriteriaDto()
            _state.update {
                it.copy(
                    activeTab = PrimaryTab.Library,
                    scope = LibraryScope.AllItems,
                    criteria = FilterCriteriaDto(),
                    activeMoodboardId = null,
                    showPinterestExplore = false,
                    isMultiSelectMode = true,
                    selectedAssetIds = canonical.toSet(),
                    inspectedAssetId = canonical.firstOrNull(),
                    highlightedAssetId = canonical.firstOrNull(),
                )
            }
            if (needsReload) {
                highlightJob = scope.launch {
                    reloadAssetsNow()
                    val loadedById = _state.value.assets.associateBy { normalizeAssetKey(it.id) }
                    val matchedIds = canonical.mapNotNull { loadedById[it]?.id }.ifEmpty { canonical }
                    _state.update {
                        it.copy(
                            isMultiSelectMode = true,
                            selectedAssetIds = matchedIds.toSet(),
                            inspectedAssetId = matchedIds.firstOrNull(),
                            highlightedAssetId = matchedIds.firstOrNull(),
                        )
                    }
                }
            }
        }
    }

    private suspend fun lookupAssetsById(assetIds: List<String>): Map<String, AssetDto> {
        val snapshot = _state.value
        val index = LinkedHashMap<String, AssetDto>()
        snapshot.assets.forEach { index[normalizeAssetKey(it.id)] = it }
        snapshot.inboxAssets.forEach { index.putIfAbsent(normalizeAssetKey(it.id), it) }
        snapshot.versionStacksByGroupId.values.forEach { siblings ->
            siblings.forEach { index.putIfAbsent(normalizeAssetKey(it.id), it) }
        }
        val result = LinkedHashMap<String, AssetDto>(assetIds.size)
        for (raw in assetIds) {
            val key = normalizeAssetKey(raw)
            val found = index[key] ?: runCatching { repository.fetchAsset(key) }.getOrNull()
            if (found != null) {
                result[key] = found
            }
        }
        return result
    }

    suspend fun runQuickJump(query: String): List<QuickJumpMatchDto> {
        val trimmed = query.trim()
        if (trimmed.isEmpty()) return emptyList()
        return runCatching { repository.quickJump(trimmed, limit = 20) }.getOrDefault(emptyList())
    }

    suspend fun runLocalSemanticSearch(query: String): SemanticSearchReportDto? {
        val trimmed = query.trim()
        if (trimmed.isEmpty()) return null
        val criteria = buildEffectiveCriteria(_state.value.scope, _state.value.criteria)
        val report = runCatching { repository.semanticSearchLocal(trimmed, criteria, limit = 40) }.getOrNull()
        if (report != null && report.hits.isNotEmpty()) {
            warmMediaPaths(report.hits.map { it.asset.id })
        }
        return report
    }

    fun updateAssetDetails(
        assetId: String,
        title: String? = null,
        notes: String? = null,
        addTags: List<String> = emptyList(),
        removeTags: List<String> = emptyList(),
        manualTitleCommit: Boolean = false,
        onAssetSaved: ((AssetDto) -> Unit)? = null
    ) {
        if (!isLibraryReady()) return
        scope.launch {
            runCatching {
                repository.updateAssets(
                    assetIds = listOf(assetId),
                    title = title,
                    notes = notes,
                    addTags = addTags,
                    removeTags = removeTags
                )
                if (manualTitleCommit && !title.isNullOrBlank()) {
                    repository.fetchAsset(assetId)
                } else {
                    null
                }
            }.onSuccess { savedAsset ->
                reloadLibrary(quiet = true)
                showToast("已保存素材信息")
                if (savedAsset != null) {
                    onAssetSaved?.invoke(savedAsset)
                    handleManualTitleSaved(savedAsset, onRenamed = onAssetSaved)
                }
            }.onFailure {
                showToast("保存失败：${it.message}")
            }
        }
    }

    private fun handleManualTitleSaved(
        savedAsset: AssetDto,
        onRenamed: ((AssetDto) -> Unit)? = null,
    ) {
        if (savedAsset.mediaKind == "webBookmark") return
        scope.launch {
            val suggested = runCatching {
                repository.suggestedFileNameForTitle(savedAsset.fileName, savedAsset.title)
            }.getOrNull() ?: return@launch
            when (val decision = evaluateManualTitleRename(savedAsset, suggested, _state.value.renameFileWithTitle)) {
                ManualTitleRenameDecision.Skip -> Unit
                is ManualTitleRenameDecision.RenameImmediately -> {
                    performTitleFileRename(decision.rename, onRenamed = onRenamed)
                }
                is ManualTitleRenameDecision.PromptUser -> {
                    _state.update { it.copy(pendingTitleFileRename = decision.rename) }
                }
            }
        }
    }

    fun confirmTitleFileRename(
        rename: PendingTitleFileRename,
        rememberAlways: Boolean = false,
        onRenamed: ((AssetDto) -> Unit)? = null,
    ) {
        if (!isLibraryReady()) return
        _state.update { current ->
            if (current.pendingTitleFileRename == rename) {
                current.copy(pendingTitleFileRename = null)
            } else {
                current
            }
        }
        if (rememberAlways) {
            setRenameFileWithTitle(RenameFileWithTitlePreference.Always)
        }
        scope.launch {
            performTitleFileRename(rename, onRenamed = onRenamed)
        }
    }

    fun dismissTitleFileRename() {
        _state.update { it.copy(pendingTitleFileRename = null) }
    }

    private suspend fun performTitleFileRename(
        rename: PendingTitleFileRename,
        onRenamed: ((AssetDto) -> Unit)? = null,
    ) {
        val current = runCatching { repository.fetchAsset(rename.assetId) }.getOrNull() ?: return
        if (current.title != rename.title || current.mediaKind == "webBookmark") return
        runCatching {
            repository.renameOriginalFile(rename.assetId, rename.title)
        }.onSuccess { updated ->
            mediaPathCache.invalidate(listOf(updated.id))
            bumpMediaCacheRevision()
            reloadLibrary(quiet = true)
            onRenamed?.invoke(updated)
            showToast("已将文件重命名为「${updated.fileName}」", tone = AppToastTone.Success)
        }.onFailure { err ->
            showToast("无法重命名文件：${err.message ?: "未知错误"}", tone = AppToastTone.Error)
        }
    }

    fun renameFolder(folderId: String, newName: String) {
        if (!isLibraryReady()) return
        val clean = newName.trim()
        if (clean.isEmpty()) return
        scope.launch {
            runCatching { repository.renameFolder(folderId, clean) }
                .onSuccess {
                    reloadLibrary(quiet = true)
                    showToast("已重命名为「${it.name}」")
                }
                .onFailure { showToast("重命名失败：${it.message}") }
        }
    }

    fun updateFolderColor(folderId: String, colorHex: String?) {
        if (!isLibraryReady()) return
        scope.launch {
            runCatching { repository.updateFolderAppearance(folderId, colorHex) }
                .onSuccess { reloadLibrary(quiet = true) }
        }
    }

    fun deleteFolder(folderId: String, trashContents: Boolean = false) {
        if (!isLibraryReady()) return
        scope.launch {
            val affectedIds = collectFolderSubtreeIds(folderId, _state.value.folders)
            runCatching { repository.deleteFolder(folderId, trashContents) }
                .onSuccess {
                    val activeFolderId = (_state.value.scope as? LibraryScope.Folder)?.folderId
                    if (activeFolderId != null && normalizeUuidKey(activeFolderId) in affectedIds) {
                        _state.update {
                            it.copy(
                                scope = LibraryScope.AllItems,
                                isMultiSelectMode = false,
                                selectedAssetIds = emptySet()
                            )
                        }
                    }
                    reloadLibrary(quiet = true)
                    showToast("已移除文件夹")
                }
                .onFailure { showToast("删除文件夹失败：${it.message}") }
        }
    }

    fun upsertSyncBackend(
        profile: SyncBackendProfileDto,
        webdavPassword: String? = null,
        onComplete: (String?) -> Unit = {}
    ) {
        if (!isLibraryReady()) return
        updateSyncConfig(
            successMessage = "已保存同步后端「${profile.name}」",
            onComplete = onComplete,
            afterSave = {
                if (!webdavPassword.isNullOrBlank() && profile.mode == "webDAV") {
                    repository.saveBackendWebDavPassword(profile.id, webdavPassword)
                }
            }
        ) { mergeSyncBackendUpsert(it, profile) }
    }

    fun removeSyncBackend(backendId: String) {
        if (!isLibraryReady()) return
        updateSyncConfig(successMessage = "已移除同步后端") {
            removeSyncBackendFromConfig(it, backendId)
        }
    }

    suspend fun hasBackendWebDavPassword(backendId: String): Boolean {
        return runCatching { repository.hasBackendWebDavPassword(backendId) }.getOrDefault(false)
    }

    fun testSyncBackend(profile: SyncBackendProfileDto, webdavPassword: String? = null) {
        scope.launch {
            showToast("正在测试连接…")
            runCatching { repository.testBackendConnection(profile, webdavPassword) }
                .onSuccess { info ->
                    val label = info.displayName.ifBlank { info.email.ifBlank { info.source } }
                    showToast("连接成功：$label")
                }
                .onFailure {
                    showToast("连接失败：${it.message}")
                }
        }
    }

    fun importGoogleOAuthClientJson(
        uri: Uri,
        onImported: (() -> Unit)? = null
    ) {
        if (!isLibraryReady()) return
        scope.launch {
            val bytes = withContext(Dispatchers.IO) {
                runCatching {
                    context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
                }.getOrNull()
            }
            if (bytes == null || bytes.isEmpty()) {
                showToast("无法读取凭据 JSON 文件", tone = AppToastTone.Error)
                return@launch
            }
            runCatching { repository.importGoogleOAuthClientJson(bytes) }
                .onSuccess {
                    loadSyncAndStorage()
                    showToast("已导入 Google 桌面端登录凭据", tone = AppToastTone.Success)
                    onImported?.invoke()
                }
                .onFailure {
                    showToast("导入失败：${it.message}", tone = AppToastTone.Error)
                }
        }
    }

    /**
     * Runs the RFC 8252 loopback (`127.0.0.1:<port>/oauth2callback`) PKCE flow matching Windows/macOS,
     * allowing users to sign in on Android using the exact same Google Cloud Desktop OAuth credentials
     * (`client_secret.json` or Client ID + Client Secret).
     *
     * Uses `GoogleOAuthKeepAliveService` (`shortService`) while the browser is active so Android's
     * Cached Apps Freezer / OEM tombstones cannot freeze Charkle's loopback listener mid-login.
     */
    fun beginGoogleOAuthFlow(
        forceAccountPicker: Boolean = false,
        onLaunchUrl: (String) -> String?
    ) {
        if (!isLibraryReady()) return
        googleLoopbackJob?.cancel()
        googleOAuthResumeCheckJob?.cancel()
        val prevSessionId = activeGoogleLoopbackSessionId
        activeGoogleLoopbackSessionId = null
        googleLoopbackCallbackReceived = false
        if (prevSessionId != null) {
            scope.launch(Dispatchers.IO) {
                runCatching { repository.cancelGoogleLoopbackAuth(prevSessionId) }
            }
        }

        googleLoopbackJob = scope.launch {
            _state.update {
                it.copy(
                    isSigningInGoogle = true,
                    googleOAuthStatusMessage = "正在启动本地安全回调并打开浏览器…",
                    activeGoogleAuthUrl = null,
                    googleOAuthAwaitingFallback = false
                )
            }
            GoogleOAuthKeepAliveService.start(context)
            var currentSessionId: String? = null
            try {
                val started = repository.startGoogleLoopbackAuth(
                    fullDriveScope = true,
                    forceAccountPicker = forceAccountPicker
                )
                currentSessionId = started.sessionId
                activeGoogleLoopbackSessionId = started.sessionId
                _state.update {
                    it.copy(
                        googleOAuthStatusMessage = "正在等待浏览器完成 Google 授权，授权后将自动返回 Charkle…",
                        activeGoogleAuthUrl = started.authUrl,
                        googleOAuthAwaitingFallback = false
                    )
                }

                val launchError = onLaunchUrl(started.authUrl)
                if (launchError != null) {
                    withContext(NonCancellable) {
                        runCatching { repository.cancelGoogleLoopbackAuth(started.sessionId) }
                    }
                    if (activeGoogleLoopbackSessionId == started.sessionId) {
                        activeGoogleLoopbackSessionId = null
                        googleLoopbackCallbackReceived = false
                        _state.update {
                            it.copy(
                                isSigningInGoogle = false,
                                googleOAuthStatusMessage = null,
                                activeGoogleAuthUrl = null,
                                googleOAuthAwaitingFallback = false
                            )
                        }
                    }
                    showToast(launchError, tone = AppToastTone.Error)
                    return@launch
                }

                val updatedStatus = repository.awaitGoogleLoopbackAuth(started.sessionId)
                if (activeGoogleLoopbackSessionId == started.sessionId) {
                    activeGoogleLoopbackSessionId = null
                    googleLoopbackCallbackReceived = false
                    _state.update {
                        it.copy(
                            isSigningInGoogle = false,
                            googleOAuthStatusMessage = null,
                            activeGoogleAuthUrl = null,
                            googleOAuthAwaitingFallback = false,
                            syncStatus = updatedStatus
                        )
                    }
                }
                loadSyncAndStorage()
                reconcileBackgroundSyncSchedule()
                val signedInEmail = updatedStatus.signedInGoogleAccount()?.email
                    ?.takeIf { it.isNotBlank() }
                showToast(
                    message = if (signedInEmail != null) {
                        "已连接 Google Drive（$signedInEmail）"
                    } else {
                        "Google Drive 登录成功"
                    },
                    tone = AppToastTone.Success
                )
                syncNow()
            } catch (ce: CancellationException) {
                val sid = currentSessionId
                if (sid != null) {
                    withContext(NonCancellable) {
                        runCatching { repository.cancelGoogleLoopbackAuth(sid) }
                    }
                }
                throw ce
            } catch (t: Throwable) {
                val sid = currentSessionId
                if (sid == null || activeGoogleLoopbackSessionId == sid) {
                    activeGoogleLoopbackSessionId = null
                    googleLoopbackCallbackReceived = false
                    _state.update {
                        it.copy(
                            isSigningInGoogle = false,
                            googleOAuthStatusMessage = null,
                            activeGoogleAuthUrl = null,
                            googleOAuthAwaitingFallback = false
                        )
                    }
                }
                showToast(t.message?.takeIf { it.isNotBlank() } ?: "Google 登录失败，请重试", tone = AppToastTone.Error)
            } finally {
                val sid = currentSessionId
                if (sid != null && activeGoogleLoopbackSessionId == sid) {
                    activeGoogleLoopbackSessionId = null
                }
                if (activeGoogleLoopbackSessionId == null) {
                    googleOAuthResumeCheckJob?.cancel()
                    GoogleOAuthKeepAliveService.stop()
                }
            }
        }
    }

    fun onAppResumed() {
        if (!isLibraryReady()) return
        onAppResumedDuringGoogleOAuth()
        if (!_state.value.isBootstrapped || _state.value.isSigningInGoogle || syncInFlight.get()) {
            return
        }
        val cooldownMs = foregroundSyncCooldownMs(_state.value.syncConfig.autoSyncIntervalSeconds)
            ?: return
        val lastMs = lastSyncCompletedAtMs.get()
        if (lastMs == 0L || (System.currentTimeMillis() - lastMs) >= cooldownMs) {
            syncQuietlyIfReady(respectAutoSyncEnabled = true)
        }
    }

    fun onAppResumedDuringGoogleOAuth() {
        val current = _state.value
        if (!current.isSigningInGoogle || current.activeGoogleAuthUrl.isNullOrBlank() || googleLoopbackCallbackReceived) {
            return
        }
        val sessionIdAtResume = activeGoogleLoopbackSessionId ?: return
        googleOAuthResumeCheckJob?.cancel()
        googleOAuthResumeCheckJob = scope.launch {
            // Allow a brief grace window so a concurrent OAuthRedirectActivity callback can arrive first.
            delay(450)
            if (activeGoogleLoopbackSessionId == sessionIdAtResume &&
                _state.value.isSigningInGoogle &&
                !googleLoopbackCallbackReceived
            ) {
                _state.update { it.copy(googleOAuthAwaitingFallback = true) }
            }
        }
    }

    fun submitManualGoogleOAuthCallback(
        rawInput: String,
        onSubmitted: (() -> Unit)? = null
    ) {
        val sid = activeGoogleLoopbackSessionId
        if (sid.isNullOrBlank()) {
            showToast("当前没有进行中的 Google 登录会话，请重新点击登录", tone = AppToastTone.Warning)
            return
        }
        val trimmed = rawInput.trim()
        if (trimmed.isEmpty()) {
            showToast("请先粘贴浏览器回调链接或授权码", tone = AppToastTone.Warning)
            return
        }
        scope.launch {
            runCatching { repository.submitGoogleLoopbackCallback(sid, trimmed) }
                .onSuccess {
                    googleLoopbackCallbackReceived = true
                    _state.update {
                        it.copy(
                            googleOAuthStatusMessage = "正在校验回调并安全换取访问令牌…",
                            googleOAuthAwaitingFallback = false
                        )
                    }
                    onSubmitted?.invoke()
                }
                .onFailure { err ->
                    showToast(
                        err.message?.takeIf { it.isNotBlank() } ?: "无法解析回调链接，请确认完整复制后再试",
                        tone = AppToastTone.Error
                    )
                }
        }
    }

    fun cancelGoogleOAuthFlow() {
        val sid = activeGoogleLoopbackSessionId
        activeGoogleLoopbackSessionId = null
        googleLoopbackCallbackReceived = false
        googleOAuthResumeCheckJob?.cancel()
        googleOAuthResumeCheckJob = null
        googleLoopbackJob?.cancel()
        googleLoopbackJob = null
        GoogleOAuthKeepAliveService.stop()
        _state.update {
            it.copy(
                isSigningInGoogle = false,
                googleOAuthStatusMessage = null,
                activeGoogleAuthUrl = null,
                googleOAuthAwaitingFallback = false
            )
        }
        scope.launch(Dispatchers.IO) {
            runCatching { repository.cancelGoogleLoopbackAuth(sid) }
        }
        showToast("已取消 Google 登录")
    }

    fun handleOAuthRedirectUri(uri: Uri) {
        if (!isLibraryReady()) return
        val code = uri.getQueryParameter("code")
        val returnedState = uri.getQueryParameter("state")
        val oauthError = uri.getQueryParameter("error")

        if (isLoopbackReturnRedirect(uri.path, code, oauthError)) {
            // The local 127.0.0.1 loopback server has already captured the callback and is completing token exchange.
            googleLoopbackCallbackReceived = true
            googleOAuthResumeCheckJob?.cancel()
            val status = uri.getQueryParameter("status")
            _state.update {
                if (!it.isSigningInGoogle) {
                    it
                } else {
                    it.copy(
                        googleOAuthStatusMessage = if (status.equals("error", ignoreCase = true)) {
                            "正在处理 Google 授权结果…"
                        } else {
                            "已收到 Google 授权回调，正在安全换取访问令牌…"
                        },
                        googleOAuthAwaitingFallback = false
                    )
                }
            }
            return
        }

        scope.launch {
            val session = pendingGooglePkce ?: withContext(Dispatchers.IO) {
                runCatching {
                    vault?.getSecret(PKCE_VAULT_KEY)?.let { raw ->
                        pkceJson.decodeFromString<PendingPkceSession>(raw)
                    }
                }.getOrNull()
            }

            when (
                val outcome = evaluateOAuthRedirect(
                    code = code,
                    returnedState = returnedState,
                    oauthError = oauthError,
                    session = session,
                    nowMs = System.currentTimeMillis()
                )
            ) {
                is OAuthRedirectResult.Failed -> {
                    if (outcome.clearSession) {
                        clearPendingPkceSession()
                    }
                    showToast(outcome.message)
                }
                is OAuthRedirectResult.Authorized -> {
                    clearPendingPkceSession()
                    runCatching {
                        repository.completeGooglePkceAuth(
                            code = outcome.code,
                            codeVerifier = outcome.session.codeVerifier,
                            redirectUri = outcome.session.redirectUri
                        )
                    }.onSuccess {
                        loadSyncAndStorage()
                        reconcileBackgroundSyncSchedule()
                        showToast("Google Drive 登录成功", tone = AppToastTone.Success)
                        syncNow()
                    }.onFailure {
                        showToast("换取授权令牌失败：${it.message}", tone = AppToastTone.Error)
                    }
                }
            }
        }
    }

    private suspend fun clearPendingPkceSession() {
        pendingGooglePkce = null
        withContext(Dispatchers.IO) {
            runCatching { vault?.deleteSecret(PKCE_VAULT_KEY) }
        }
    }

    fun signOutGoogle() {
        if (!isLibraryReady()) return
        val sid = activeGoogleLoopbackSessionId
        activeGoogleLoopbackSessionId = null
        googleLoopbackCallbackReceived = false
        googleOAuthResumeCheckJob?.cancel()
        googleOAuthResumeCheckJob = null
        googleLoopbackJob?.cancel()
        googleLoopbackJob = null
        GoogleOAuthKeepAliveService.stop()
        _state.update {
            it.copy(
                isSigningInGoogle = false,
                googleOAuthStatusMessage = null,
                activeGoogleAuthUrl = null,
                googleOAuthAwaitingFallback = false
            )
        }
        scope.launch {
            if (sid != null) {
                runCatching { repository.cancelGoogleLoopbackAuth(sid) }
            }
            runCatching { repository.googleOAuthSignOut() }
                .onSuccess {
                    clearPendingPkceSession()
                    loadSyncAndStorage()
                    showToast("已退出 Google 账号")
                }
                .onFailure {
                    showToast("退出失败：${it.message}", tone = AppToastTone.Error)
                }
        }
    }

    fun updatePrimaryGoogleDriveSettings(
        rootFolderName: String? = null,
        sharedFolderUrlOrId: String? = null
    ) {
        updateSyncConfig(successMessage = "已更新 Google Drive 路径设置") { current ->
            applyPrimaryGoogleDriveSettings(
                current = current,
                rootFolderName = rootFolderName,
                sharedFolderUrlOrId = sharedFolderUrlOrId
            )
        }
    }

    fun updateBackgroundSyncIntervalMinutes(minutes: Long) {
        updateSyncConfig(
            successMessage = if (minutes <= 0L) "已切为手动同步" else "已设为每 $minutes 分钟后台增量同步",
            replaceSchedule = true
        ) {
            it.copy(autoSyncIntervalSeconds = (minutes * 60L).toInt())
        }
    }

    fun updateSyncFlags(syncThumbnails: Boolean? = null, syncEmbeddings: Boolean? = null) {
        updateSyncConfig { current ->
            current.copy(
                syncThumbnails = syncThumbnails ?: current.syncThumbnails,
                syncEmbeddings = syncEmbeddings ?: current.syncEmbeddings
            )
        }
    }

    private fun updateSyncConfig(
        successMessage: String? = null,
        replaceSchedule: Boolean = false,
        afterSave: suspend () -> Unit = {},
        onComplete: (String?) -> Unit = {},
        transform: (DriveSyncConfigDto) -> DriveSyncConfigDto
    ) {
        if (!isLibraryReady()) return
        scope.launch {
            var saved = false
            var failure: String? = null
            try {
                syncConfigMutex.withLock {
                    val committed = repository.updateSyncConfig(transform)
                    saved = true
                    _state.update { it.copy(syncConfig = committed) }
                    val credentialError = try {
                        afterSave()
                        null
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (error: Exception) {
                        error
                    }
                    ensureBackgroundSyncSchedule(committed, replaceExisting = replaceSchedule)
                    if (credentialError != null) throw credentialError
                }
                loadSyncAndStorage()
                successMessage?.let { showToast(it, tone = AppToastTone.Success) }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                val message = if (saved) "同步设置已保存，但后续配置失败" else "保存同步设置失败"
                failure = error.message?.let { "$message：$it" } ?: message
                showToast(failure, tone = AppToastTone.Error)
            }
            onComplete(failure)
        }
    }

    fun cycleColumnCount() {
        val next = when (_state.value.columnCount) {
            2 -> 3
            3 -> 4
            4 -> 1
            else -> 2
        }
        setColumnCount(next)
    }

    fun setAppearanceMode(mode: CharkleAppearanceMode) {
        prefs.edit().putInt("appearance_mode", mode.ordinal).apply()
        _state.update { it.copy(appearanceMode = mode) }
    }

    fun setFollowSystemAccent(enabled: Boolean) {
        prefs.edit().putBoolean("follow_system_accent", enabled).apply()
        _state.update { it.copy(followSystemAccentOnControls = enabled) }
    }

    fun setUseWallpaperWorkspaceTint(enabled: Boolean) {
        prefs.edit().putBoolean("use_wallpaper_workspace_tint", enabled).apply()
        _state.update { it.copy(useWallpaperWorkspaceTint = enabled) }
    }

    fun setDefaultColorProofing(enabled: Boolean) {
        prefs.edit().putBoolean("default_color_proofing", enabled).apply()
        _state.update { it.copy(defaultColorProofing = enabled) }
    }

    fun setAutoRotateVideoFullscreen(enabled: Boolean) {
        prefs.edit().putBoolean("auto_rotate_video_fullscreen", enabled).apply()
        _state.update { it.copy(autoRotateVideoFullscreen = enabled) }
    }

    fun setPreferredVideoQualityMode(mode: String) {
        val clean = when (mode.trim().lowercase(Locale.ROOT)) {
            "auto", "highest", "1080", "720" -> mode.trim().lowercase(Locale.ROOT)
            else -> "auto"
        }
        prefs.edit().putString("preferred_video_quality_mode", clean).apply()
        _state.update { it.copy(preferredVideoQualityMode = clean) }
    }

    fun toggleMultiSelect(enabled: Boolean) {
        _state.update {
            it.copy(
                isMultiSelectMode = enabled,
                selectedAssetIds = if (enabled) it.selectedAssetIds else emptySet()
            )
        }
    }

    fun selectAllVisibleAssets() {
        _state.update { current ->
            val allIds = current.assets.map { it.id }.toSet()
            current.copy(
                isMultiSelectMode = true,
                selectedAssetIds = if (current.selectedAssetIds.size == allIds.size && allIds.isNotEmpty()) {
                    emptySet()
                } else {
                    allIds
                }
            )
        }
    }

    fun addTagToAssets(assetIds: List<String>, rawTag: String) {
        if (!isLibraryReady()) return
        val cleanTag = rawTag.trim().removePrefix("#").trim()
        if (assetIds.isEmpty() || cleanTag.isEmpty()) return
        scope.launch {
            runCatching {
                repository.updateAssets(
                    assetIds = assetIds,
                    addTags = listOf(cleanTag)
                )
            }.onSuccess {
                _state.update { it.copy(isMultiSelectMode = false, selectedAssetIds = emptySet()) }
                reloadLibrary(quiet = true)
                showToast("已为 ${assetIds.size} 项素材添加标签 #$cleanTag", tone = AppToastTone.Success)
            }.onFailure {
                showToast("添加标签失败：${it.message}", tone = AppToastTone.Error)
            }
        }
    }

    fun toggleAssetSelection(assetId: String) {
        _state.update { current ->
            val next = if (assetId in current.selectedAssetIds) {
                current.selectedAssetIds - assetId
            } else {
                current.selectedAssetIds + assetId
            }
            current.copy(
                isMultiSelectMode = next.isNotEmpty() || current.isMultiSelectMode,
                selectedAssetIds = next
            )
        }
    }

    /**
     * Pure lock-free in-memory lookup safe to invoke during Compose composition (zero FFI or disk I/O).
     * Cache misses schedule an asynchronous batched background prefetch and update `mediaCacheRevision`.
     */
    fun thumbnailFile(assetId: String, previewTier: Boolean = false): File? {
        if (!mediaPathCache.contains(assetId)) {
            enqueueMediaPathPrefetch(assetId)
            return null
        }
        return mediaPathCache.thumbnailPath(assetId, previewTier)?.let(::File)
    }

    /**
     * Pure lock-free in-memory lookup safe to invoke during Compose composition (zero FFI or disk I/O).
     */
    fun originalOrThumbFile(assetId: String): File? {
        if (!mediaPathCache.contains(assetId)) {
            enqueueMediaPathPrefetch(assetId)
            return null
        }
        return mediaPathCache.originalOrThumbPath(assetId)?.let(::File)
    }

    suspend fun prefetchMediaPaths(assetIds: Collection<String>) {
        if (warmMediaPaths(assetIds)) bumpMediaCacheRevision()
    }

    private fun enqueueMediaPathPrefetch(assetId: String) {
        val key = normalizeUuidKey(assetId)
        if (key.isEmpty()) return
        pendingPrefetchIds.add(key)
        if (mediaPrefetchJob?.isActive == true) return
        mediaPrefetchJob = scope.launch {
            delay(16)
            while (pendingPrefetchIds.isNotEmpty()) {
                val batch = pendingPrefetchIds.take(48)
                pendingPrefetchIds.removeAll(batch.toSet())
                if (warmMediaPaths(batch)) bumpMediaCacheRevision()
            }
        }
    }

    private suspend fun warmMediaPaths(assetIds: Collection<String>): Boolean =
        withContext(Dispatchers.IO) {
            val unique = assetIds.map(::normalizeUuidKey).filter(String::isNotEmpty).distinct()
            var updated = false
            for (batch in unique.chunked(48)) {
                val resolved = readLibraryQuery { repository.resolveMediaPaths(batch) } ?: break
                mediaPathCache.markResolvedEmpty(batch, resolved)
                updated = true
            }
            updated
        }

    private fun bumpMediaCacheRevision() {
        _state.update { it.copy(mediaCacheRevision = it.mediaCacheRevision + 1L) }
    }

    suspend fun loadFolderSuggestion(assetId: String): FolderSuggestionDto? {
        return runCatching { repository.suggestFolder(assetId) }.getOrNull()
    }

    suspend fun loadSimilarAssets(assetId: String): List<ScoredAssetDto> {
        val items = runCatching { repository.similarAssets(assetId, limit = 12) }.getOrDefault(emptyList())
        if (items.isNotEmpty()) {
            warmMediaPaths(items.map { it.asset.id })
        }
        return items
    }

    fun markOpened(assetId: String) {
        if (!isLibraryReady()) return
        scope.launch { runCatching { repository.markAssetOpened(assetId) } }
    }

    fun touchActiveOriginal(assetId: String) {
        if (!isLibraryReady()) return
        scope.launch(Dispatchers.IO) { repository.touchActiveOriginal(assetId) }
    }

    private fun replaceAssetInState(updated: AssetDto) {
        val targetKey = normalizeUuidKey(updated.id)
        _state.update { current ->
            current.copy(
                loadedAssets = current.loadedAssets.map { if (normalizeUuidKey(it.id) == targetKey) updated else it },
                inboxAssets = current.inboxAssets.map { if (normalizeUuidKey(it.id) == targetKey) updated else it },
                mediaCacheRevision = current.mediaCacheRevision + 1L
            )
        }
    }

    suspend fun resolveVideoPlaybackPlan(assetId: String): VideoStreamPlaybackPlanDto {
        return runCatching { repository.resolveVideoPlaybackPlan(assetId) }
            .getOrElse { VideoStreamPlaybackPlanDto() }
    }

    suspend fun probeVideoDownloadOptions(
        assetId: String,
        attachmentUrl: String?
    ): VideoDownloadProbeResultDto {
        return repository.probeVideoDownloadOptions(assetId, attachmentUrl)
    }

    /**
     * Downloads a video bookmark attachment and merges it directly onto the source bookmark asset.
     * Supports both native progressive MP4 streams and zero-FFmpeg Android `MediaMuxer` DASH remuxing
     * (e.g. Bilibili 1080P/4K DASH after sign-in, or YouTube adaptive H.264 + AAC direct streams).
     */
    suspend fun downloadBookmarkVideo(
        asset: AssetDto,
        attachment: SocialMediaAttachmentDto,
        selectedOption: VideoQualityOptionDto?,
        pinOffline: Boolean
    ): AssetDto {
        val pref = VideoDownloadPreferenceDto(
            qualityId = selectedOption?.id,
            maxHeight = selectedOption?.height,
            formatSelector = selectedOption?.formatSelector,
            bilibiliQn = selectedOption?.bilibiliQn,
            pinOffline = pinOffline
        )
        val platform = asset.richMetadata?.socialPost?.platform?.lowercase()
        val shouldUseAndroidDashMux = selectedOption != null &&
            selectedOption.requiresFfmpeg &&
            !selectedOption.isProgressive &&
            (
                !selectedOption.requiresYtDlp ||
                    (platform == "youtube" && selectedOption.canDownloadNativelyOnAndroid("youtube"))
            )

        val updated = if (shouldUseAndroidDashMux) {
            downloadAndMuxDashOnAndroid(asset, attachment, pref, pinOffline)
        } else {
            try {
                repository.extractLinkMediaAttachment(
                    assetId = asset.id,
                    attachmentUrl = attachment.url,
                    attachmentKind = attachment.kind.ifBlank { "video" },
                    attachmentIndex = 0,
                    preference = pref
                )
            } catch (primaryErr: Throwable) {
                val platform = asset.richMetadata?.socialPost?.platform?.lowercase()
                if (platform == "bilibili" || platform == "youtube") {
                    runCatching {
                        downloadAndMuxDashOnAndroid(asset, attachment, pref, pinOffline)
                    }.getOrElse { throw primaryErr }
                } else {
                    throw primaryErr
                }
            }
        }

        mediaPathCache.invalidate(listOf(updated.id))
        warmMediaPaths(listOf(updated.id))
        replaceAssetInState(updated)
        reloadLibrary(quiet = true)
        scope.launch { loadSyncAndStorage() }
        showToast(
            message = if (selectedOption != null) {
                "已下载 ${selectedOption.label} 并保存到当前视频书签"
            } else {
                "已下载视频并保存到当前书签"
            },
            tone = AppToastTone.Success
        )
        return updated
    }

    private suspend fun downloadAndMuxDashOnAndroid(
        asset: AssetDto,
        attachment: SocialMediaAttachmentDto,
        pref: VideoDownloadPreferenceDto,
        pinOffline: Boolean
    ): AssetDto {
        val tracks = repository.downloadDashTracksForMux(asset.id, pref)
        val videoFile = File(tracks.videoPath)
        val audioFile = tracks.audioPath?.takeIf { it.isNotBlank() }?.let(::File)
        val outDir = tracks.stagingDir.takeIf { it.isNotBlank() }?.let(::File)
            ?: File(context.cacheDir, "dash-mux").apply { mkdirs() }
        val muxedFile = File(outDir, "android-mux-${System.nanoTime()}.mp4")
        try {
            val muxedOk = withContext(Dispatchers.IO) {
                AndroidVideoMediaHelper.muxDashTracksToMp4(
                    videoFile = videoFile,
                    audioFile = audioFile,
                    outputFile = muxedFile
                )
            }
            if (!muxedOk) {
                throw IllegalStateException("手机端合并高清音视频轨道失败，请尝试切换为 H.264 或免组件直下清晰度")
            }
            return repository.attachLocalVideoToBookmark(
                assetId = asset.id,
                videoPath = muxedFile.absolutePath,
                fallbackSourceUrl = attachment.url,
                pinOffline = pinOffline
            )
        } finally {
            withContext(NonCancellable + Dispatchers.IO) {
                runCatching { if (videoFile.exists()) videoFile.delete() }
                runCatching { if (audioFile != null && audioFile.exists()) audioFile.delete() }
                runCatching { if (muxedFile.exists()) muxedFile.delete() }
            }
        }
    }

    suspend fun releaseBookmarkLocalVideo(assetId: String): ReleaseLocalVideoReportDto? {
        return runCatching {
            val report = repository.releaseBookmarkLocalVideos(listOf(assetId), allowPinned = true)
            mediaPathCache.invalidate(listOf(assetId))
            warmMediaPaths(listOf(assetId))
            repository.fetchAsset(assetId)?.let(::replaceAssetInState)
            reloadLibrary(quiet = true)
            scope.launch { loadSyncAndStorage() }
            val freedMb = report.freedBytes / (1024.0 * 1024.0)
            val freedText = if (report.freedBytes > 0L) {
                String.format(Locale.US, "（已释放 %.1f MB）", freedMb)
            } else {
                ""
            }
            showToast("已释放本地视频空间$freedText", tone = AppToastTone.Info)
            report
        }.onFailure { err ->
            showToast("释放空间失败：${err.message ?: "请稍后重试"}", tone = AppToastTone.Error)
        }.getOrNull()
    }

    suspend fun refreshRichAsset(assetId: String): AssetDto? {
        return runCatching {
            val updated = repository.refreshRichAsset(assetId)
            mediaPathCache.invalidate(listOf(updated.id))
            warmMediaPaths(listOf(updated.id))
            replaceAssetInState(updated)
            reloadLibrary(quiet = true)
            showToast("已刷新视频简介与封面信息", tone = AppToastTone.Success)
            updated
        }.onFailure { err ->
            showToast("刷新信息失败：${err.message ?: "请检查网络连接"}", tone = AppToastTone.Error)
        }.getOrNull()
    }

    suspend fun updateAssetCoverImage(
        assetId: String,
        jpegBytes: ByteArray,
        timestampSeconds: Double? = null
    ): AssetDto? {
        return runCatching {
            val updated = repository.updateAssetCoverImage(assetId, jpegBytes)
            mediaPathCache.invalidate(listOf(updated.id))
            warmMediaPaths(listOf(updated.id))
            replaceAssetInState(updated)
            reloadLibrary(quiet = true)
            val tsHint = timestampSeconds?.takeIf { it.isFinite() && it >= 0.0 }
                ?.let { "（${formatVideoTimestamp(it)}）" }
                .orEmpty()
            showToast("已将当前画面设为封面$tsHint", tone = AppToastTone.Success)
            updated
        }.onFailure { err ->
            showToast("设置封面失败：${err.message ?: "请稍后重试"}", tone = AppToastTone.Error)
        }.getOrNull()
    }

    suspend fun upsertVideoClipAnnotation(
        assetId: String,
        input: VideoClipAnnotationInputDto,
        thumbnailBytes: ByteArray? = null
    ): AssetDto? {
        return runCatching {
            val updated = repository.upsertVideoClipAnnotation(assetId, input, thumbnailBytes)
            replaceAssetInState(updated)
            reloadLibrary(quiet = true)
            showToast(
                if (input.id.isNullOrBlank()) "已添加视频片段标注" else "已更新片段标注",
                tone = AppToastTone.Success
            )
            updated
        }.onFailure { err ->
            showToast("保存片段标注失败：${err.message ?: "请检查时间范围"}", tone = AppToastTone.Error)
        }.getOrNull()
    }

    suspend fun deleteVideoClipAnnotation(assetId: String, clipId: String): AssetDto? {
        return runCatching {
            val updated = repository.deleteVideoClipAnnotation(assetId, clipId)
            replaceAssetInState(updated)
            reloadLibrary(quiet = true)
            showToast("已移除片段标注", tone = AppToastTone.Info)
            updated
        }.onFailure { err ->
            showToast("移除片段标注失败：${err.message ?: "请稍后重试"}", tone = AppToastTone.Error)
        }.getOrNull()
    }

    suspend fun resolveClipThumbnailFile(assetId: String, clipId: String): File? {
        val path = repository.cachedClipThumbnailPath(assetId, clipId) ?: return null
        return File(path).takeIf { it.isFile }
    }

    suspend fun saveVideoPlatformCookies(
        platform: String,
        cookieHeader: String
    ): VideoPlatformAccountStatusDto {
        return repository.videoAuthSaveCookies(platform, cookieHeader)
    }

    suspend fun signOutVideoPlatform(platform: String) {
        repository.videoAuthSignOut(platform)
    }

    fun setAssetRating(assetId: String, rating: Int) {
        if (!isLibraryReady()) return
        scope.launch {
            runCatching { repository.updateAssets(listOf(assetId), rating = rating) }
                .onSuccess {
                    reloadLibrary(quiet = true)
                    showToast(if (rating > 0) "已评为 $rating 星" else "已清除星标")
                }
                .onFailure { showToast("更新评分失败：${it.message}") }
        }
    }

    fun toggleOfflinePin(asset: AssetDto) {
        if (!isLibraryReady()) return
        val next = !asset.pinnedOffline
        scope.launch {
            runCatching { repository.updateAssets(listOf(asset.id), pinnedOffline = next) }
                .onSuccess {
                    reloadLibrary(quiet = true)
                    loadSyncAndStorage()
                    showToast(if (next) "已置顶离线原图" else "已取消离线置顶")
                }
        }
    }

    fun moveAssetsToFolder(assetIds: List<String>, folderId: String?, folderName: String? = null) {
        if (!isLibraryReady()) return
        if (assetIds.isEmpty()) return
        scope.launch {
            runCatching {
                repository.updateAssets(
                    assetIds = assetIds,
                    folderId = folderId,
                    moveToInbox = folderId == null,
                    propagateToVersionStack = true
                )
            }.onSuccess {
                _state.update { it.copy(isMultiSelectMode = false, selectedAssetIds = emptySet()) }
                reloadLibrary(quiet = true)
                val dest = folderName ?: if (folderId == null) "收件箱" else "目标文件夹"
                showToast("已归入「$dest」")
            }.onFailure {
                showToast("移动失败：${it.message}")
            }
        }
    }

    fun trashAssets(assetIds: List<String>) {
        if (!isLibraryReady()) return
        if (assetIds.isEmpty()) return
        scope.launch {
            runCatching {
                repository.updateAssets(
                    assetIds = assetIds,
                    isTrashed = true,
                    propagateToVersionStack = true
                )
            }.onSuccess {
                _state.update { it.copy(isMultiSelectMode = false, selectedAssetIds = emptySet()) }
                reloadLibrary(quiet = true)
                showToast(
                    message = "已移至回收站（${assetIds.size} 项）",
                    actionLabel = "撤销",
                    onAction = { restoreAssets(assetIds) }
                )
            }
        }
    }

    fun restoreAssets(assetIds: List<String>) {
        if (!isLibraryReady()) return
        if (assetIds.isEmpty()) return
        scope.launch {
            runCatching {
                repository.updateAssets(
                    assetIds = assetIds,
                    isTrashed = false,
                    propagateToVersionStack = true
                )
            }.onSuccess {
                _state.update { it.copy(isMultiSelectMode = false, selectedAssetIds = emptySet()) }
                reloadLibrary(quiet = true)
                showToast("已放回原处（${assetIds.size} 项）", tone = AppToastTone.Success)
            }
        }
    }

    fun permanentlyDeleteAssets(assetIds: List<String>) {
        if (!isLibraryReady()) return
        val visible = state.value.visibleTrashIds.toSet()
        if (assetIds.isEmpty() || !visible.containsAll(assetIds)) return
        scope.launch {
            runCatching { repository.permanentlyDeleteAssets(assetIds) }
                .onSuccess { result ->
                    _state.update { it.copy(isMultiSelectMode = false, selectedAssetIds = emptySet()) }
                    reloadLibrary(quiet = true)
                    val toast = formatPermanentDeleteToast(result)
                    showToast(toast.message, tone = toast.tone)
                }
                .onFailure {
                    showToast("彻底删除失败：${it.message}", tone = AppToastTone.Error)
                }
        }
    }

    fun updateAssetNotesAndTags(assetId: String, notes: String, addTags: List<String>, removeTags: List<String>) {
        if (!isLibraryReady()) return
        scope.launch {
            runCatching {
                repository.updateAssets(
                    assetIds = listOf(assetId),
                    notes = notes,
                    addTags = addTags,
                    removeTags = removeTags
                )
            }.onSuccess {
                reloadLibrary(quiet = true)
                showToast("已保存素材信息")
            }
        }
    }

    fun createFolder(name: String, parentId: String? = null) {
        if (!isLibraryReady()) return
        val clean = name.trim()
        if (clean.isEmpty()) return
        scope.launch {
            runCatching { repository.createFolder(clean, parentId) }
                .onSuccess {
                    reloadLibrary(quiet = true)
                    showToast("已创建文件夹「${it.name}」")
                }
                .onFailure { showToast("创建失败：${it.message}") }
        }
    }

    fun ingestWebUrl(
        rawText: String,
        targetFolderId: String? = null,
        title: String? = null,
        notes: String? = null,
        onError: (String) -> Unit = {},
        onDone: () -> Unit = {}
    ) {
        if (!isLibraryReady()) {
            onError("本地素材库无法打开，暂不可存入")
            return
        }
        val cleaned = rawText.trim()
        if (cleaned.isEmpty()) {
            val msg = "请输入或粘贴有效的网页链接"
            onError(msg)
            showToast(msg)
            return
        }
        scope.launch {
            beginIngest(
                stageLabel = "正在连接并解析链接…",
                totalItems = 1,
                initialProgress = 0.08f
            )
            try {
                val imported = repository.ingestWebUrl(
                    url = cleaned,
                    title = title,
                    notes = notes,
                    targetFolderId = targetFolderId
                )
                updateIngestProgress(
                    progress = 0.86f,
                    stageLabel = "正在写入素材库并生成预览…",
                    completedItems = imported.size,
                    totalItems = imported.size.coerceAtLeast(1)
                )
                warmMediaPaths(imported.map { it.id })
                reloadLibrary(quiet = true)
                updateIngestProgress(
                    progress = 0.98f,
                    stageLabel = "收藏完成",
                    completedItems = imported.size,
                    totalItems = imported.size.coerceAtLeast(1)
                )
                showToast("已收藏 ${imported.size} 项网页/灵感")
                onDone()
            } catch (ce: CancellationException) {
                throw ce
            } catch (t: Throwable) {
                val msg = "采集链接失败：${t.message ?: "请检查网络或链接格式"}"
                showToast(msg)
                onError(msg)
            } finally {
                endIngest()
            }
        }
    }

    /**
     * Entry point for user-initiated local file picker (`OpenMultipleDocuments`) and external
     * drag-and-drop imports governed by `localImportMode` (`ask | copy | move`).
     * Preserves original URIs and temporary permissions until post-ingest verification & trash complete.
     */
    fun requestLocalFileImport(
        uris: List<Uri>,
        treeUris: List<Uri> = emptyList(),
        targetFolderId: String? = null,
        onReleasePermissions: (() -> Unit)? = null,
        onStartImport: (() -> Unit)? = null,
        onError: (String) -> Unit = {},
        onDone: () -> Unit = {}
    ) {
        if (!isLibraryReady()) {
            onReleasePermissions?.invoke()
            onError("本地素材库无法打开，暂不可存入")
            return
        }
        if (uris.isEmpty() && treeUris.isEmpty()) {
            onReleasePermissions?.invoke()
            onError("未选择可导入的文件")
            return
        }
        val requestId = java.util.UUID.randomUUID().toString()
        val session = PendingLocalImportSession(
            requestId = requestId,
            uris = uris,
            treeUris = treeUris,
            targetFolderId = targetFolderId,
            onReleasePermissions = onReleasePermissions,
            onStartImport = onStartImport,
            onError = onError,
            onDone = onDone,
        )
        scope.launch {
            val candidates = buildImportCandidates(uris, treeUris)
            val promptCount = withContext(Dispatchers.IO) {
                val provider = ContentResolverImportSourceProvider(context)
                val protectedRoots = ContentResolverImportSourceProvider.buildProtectedRoots(
                    context,
                    _state.value.syncConfig
                )
                AndroidLocalImportTransfer.filterMovableSources(
                    requested = candidates,
                    provider = provider,
                    protectedRoots = protectedRoots,
                ).promptItemCount
            }
            when (_state.value.localImportMode) {
                LocalImportMode.Ask -> {
                    if (promptCount > 0) {
                        pendingImportSessions[requestId] = session
                        _state.update {
                            it.copy(
                                pendingLocalImportPrompt = PendingLocalImportPrompt(
                                    requestId = requestId,
                                    itemCount = promptCount,
                                )
                            )
                        }
                    } else {
                        session.onStartImport?.invoke()
                        executeLocalFileImport(session, moveAfterIngest = false)
                    }
                }
                LocalImportMode.Copy -> {
                    session.onStartImport?.invoke()
                    executeLocalFileImport(session, moveAfterIngest = false)
                }
                LocalImportMode.Move -> {
                    session.onStartImport?.invoke()
                    executeLocalFileImport(session, moveAfterIngest = promptCount > 0)
                }
            }
        }
    }

    fun confirmLocalFileImportPrompt(requestId: String, moveAfterIngest: Boolean) {
        val session = pendingImportSessions.remove(requestId)
        _state.update { current ->
            if (current.pendingLocalImportPrompt?.requestId == requestId) {
                current.copy(pendingLocalImportPrompt = null)
            } else {
                current
            }
        }
        if (session == null) return
        session.onStartImport?.invoke()
        scope.launch {
            executeLocalFileImport(session, moveAfterIngest = moveAfterIngest)
        }
    }

    fun cancelLocalFileImportPrompt(requestId: String) {
        val session = pendingImportSessions.remove(requestId)
        _state.update { current ->
            if (current.pendingLocalImportPrompt?.requestId == requestId) {
                current.copy(pendingLocalImportPrompt = null)
            } else {
                current
            }
        }
        session?.onReleasePermissions?.invoke()
    }

    fun onRecoverableTrashResult(requestId: String, confirmed: Boolean) {
        val session = pendingTrashSessions.remove(requestId)
        _state.update { current ->
            if (current.pendingRecoverableTrashRequest?.requestId == requestId) {
                current.copy(pendingRecoverableTrashRequest = null)
            } else {
                current
            }
        }
        if (session == null) return
        runCatching { session.onReleasePermissions?.invoke() }
        val summary = AndroidLocalImportTransfer.finalizeMoveResult(
            plan = session.plan,
            trashConfirmedBySystem = confirmed,
        )
        showToast(
            message = summary.formatMessage(),
            tone = if (summary.hasWarnings) AppToastTone.Warning else AppToastTone.Success,
        )
    }

    private fun buildImportCandidates(uris: List<Uri>, treeUris: List<Uri>): List<ImportSourceCandidate> {
        val list = mutableListOf<ImportSourceCandidate>()
        for (uri in uris) {
            list.add(
                ImportSourceCandidate(
                    uriString = uri.toString(),
                    isTree = DocumentsContract.isTreeUri(uri) && !DocumentsContract.isDocumentUri(context, uri),
                )
            )
        }
        for (tree in treeUris) {
            list.add(
                ImportSourceCandidate(
                    uriString = tree.toString(),
                    isTree = true,
                )
            )
        }
        return list
    }

    private suspend fun executeLocalFileImport(
        session: PendingLocalImportSession,
        moveAfterIngest: Boolean,
    ) {
        var permissionsTransferredToTrash = false
        try {
            val provider = ContentResolverImportSourceProvider(context)
            val stageableUris = withContext(Dispatchers.IO) {
                provider.collectStageableFileUris(session.uris, session.treeUris)
            }
            if (stageableUris.isEmpty()) {
                val msg = "未找到可导入的文件"
                showToast(msg)
                session.onError(msg)
                return
            }
            beginIngest(
                stageLabel = if (stageableUris.size > 1) "准备读取 ${stageableUris.size} 项文件…" else "正在读取文件…",
                totalItems = stageableUris.size,
                initialProgress = 0.06f
            )
            try {
                val result = stageAndIngestUris(stageableUris, targetFolderId = session.targetFolderId)
                result.onSuccess { imported ->
                    if (imported.isNotEmpty()) {
                        updateIngestProgress(
                            progress = 0.88f,
                            stageLabel = "正在生成预览与刷新素材库…",
                            completedItems = imported.size,
                            totalItems = stageableUris.size
                        )
                        warmMediaPaths(imported.map { it.id })
                        reloadLibrary(quiet = true)
                        loadSyncAndStorage()
                        updateIngestProgress(
                            progress = 0.98f,
                            stageLabel = "导入完成",
                            completedItems = imported.size,
                            totalItems = stageableUris.size
                        )
                        if (moveAfterIngest) {
                            val candidates = buildImportCandidates(session.uris, session.treeUris)
                            val plan = withContext(Dispatchers.IO) {
                                val protectedRoots = ContentResolverImportSourceProvider.buildProtectedRoots(
                                    context,
                                    _state.value.syncConfig
                                )
                                AndroidLocalImportTransfer.planPostIngestMove(
                                    requested = candidates,
                                    createdAssets = imported,
                                    provider = provider,
                                    protectedRoots = protectedRoots,
                                    supportsMediaStoreTrash = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R,
                                )
                            }
                            if (plan.trashableMediaStoreUris.isNotEmpty() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                                val trashUris = plan.trashableMediaStoreUris.map(Uri::parse)
                                val pendingIntent = runCatching {
                                    MediaStore.createTrashRequest(context.contentResolver, trashUris, true)
                                }.getOrNull()
                                if (pendingIntent != null) {
                                    val trashReqId = java.util.UUID.randomUUID().toString()
                                    pendingTrashSessions[trashReqId] = PendingTrashSession(
                                        requestId = trashReqId,
                                        plan = plan,
                                        onReleasePermissions = session.onReleasePermissions,
                                    )
                                    permissionsTransferredToTrash = true
                                    _state.update {
                                        it.copy(
                                            pendingRecoverableTrashRequest = PendingRecoverableTrashRequest(
                                                requestId = trashReqId,
                                                intentSender = pendingIntent.intentSender,
                                                candidateCount = trashUris.size,
                                                unverifiedCount = plan.unverifiedCount,
                                                preFailedCount = plan.preFailedCount,
                                            )
                                        )
                                    }
                                } else {
                                    val summary = AndroidLocalImportTransfer.finalizeMoveResult(
                                        plan = plan,
                                        trashConfirmedBySystem = false,
                                    )
                                    showToast(
                                        message = summary.formatMessage(),
                                        tone = if (summary.hasWarnings) AppToastTone.Warning else AppToastTone.Success,
                                    )
                                }
                            } else {
                                val summary = AndroidLocalImportTransfer.finalizeMoveResult(
                                    plan = plan,
                                    trashConfirmedBySystem = false,
                                )
                                showToast(
                                    message = summary.formatMessage(),
                                    tone = if (summary.hasWarnings) AppToastTone.Warning else AppToastTone.Success,
                                )
                            }
                        } else {
                            showToast("已收藏 ${imported.size} 项素材", tone = AppToastTone.Success)
                        }
                        if (imported.size <= 3) {
                            val probe = imported.firstOrNull { it.richMetadata?.versionStack == null }
                            if (probe != null) {
                                scope.launch {
                                    val candidate = runCatching {
                                        repository.detectVersionStackCandidate(
                                            assetId = probe.id,
                                            targetFolderId = session.targetFolderId ?: probe.folderId
                                        )
                                    }.getOrNull()
                                    if (candidate != null) {
                                        _state.update {
                                            it.copy(
                                                pendingVersionCandidate = PendingVersionCandidatePrompt(
                                                    importedAsset = probe,
                                                    candidate = candidate
                                                )
                                            )
                                        }
                                    }
                                }
                            }
                        }
                        session.onDone()
                    } else {
                        val msg = "未能导入所选文件"
                        showToast(msg)
                        session.onError(msg)
                    }
                }.onFailure { err ->
                    val msg = err.message?.takeIf { it.isNotBlank() } ?: "未能读取所选文件"
                    showToast(msg)
                    session.onError(msg)
                }
            } finally {
                endIngest()
            }
        } finally {
            if (!permissionsTransferredToTrash) {
                runCatching { session.onReleasePermissions?.invoke() }
            }
        }
    }

    fun ingestContentUris(
        uris: List<Uri>,
        targetFolderId: String? = null,
        onError: (String) -> Unit = {},
        onDone: () -> Unit = {}
    ) {
        if (!isLibraryReady()) {
            onError("本地素材库无法打开，暂不可存入")
            return
        }
        if (uris.isEmpty()) {
            val msg = "未选择可导入的文件"
            onError(msg)
            return
        }
        scope.launch {
            beginIngest(
                stageLabel = if (uris.size > 1) "准备读取 ${uris.size} 项文件…" else "正在读取文件…",
                totalItems = uris.size,
                initialProgress = 0.06f
            )
            try {
                val result = stageAndIngestUris(uris, targetFolderId = targetFolderId)
                result.onSuccess { imported ->
                    if (imported.isNotEmpty()) {
                        updateIngestProgress(
                            progress = 0.88f,
                            stageLabel = "正在生成预览与刷新素材库…",
                            completedItems = imported.size,
                            totalItems = uris.size
                        )
                        warmMediaPaths(imported.map { it.id })
                        reloadLibrary(quiet = true)
                        loadSyncAndStorage()
                        updateIngestProgress(
                            progress = 0.98f,
                            stageLabel = "导入完成",
                            completedItems = imported.size,
                            totalItems = uris.size
                        )
                        showToast("已收藏 ${imported.size} 项素材", tone = AppToastTone.Success)
                        // Check smart version stack candidate for single or small-batch local file imports
                        if (imported.size <= 3) {
                            val probe = imported.firstOrNull { it.richMetadata?.versionStack == null }
                            if (probe != null) {
                                scope.launch {
                                    val candidate = runCatching {
                                        repository.detectVersionStackCandidate(
                                            assetId = probe.id,
                                            targetFolderId = targetFolderId ?: probe.folderId
                                        )
                                    }.getOrNull()
                                    if (candidate != null) {
                                        _state.update {
                                            it.copy(
                                                pendingVersionCandidate = PendingVersionCandidatePrompt(
                                                    importedAsset = probe,
                                                    candidate = candidate
                                                )
                                            )
                                        }
                                    }
                                }
                            }
                        }
                        onDone()
                    } else {
                        val msg = "未能导入所选文件"
                        showToast(msg)
                        onError(msg)
                    }
                }.onFailure { err ->
                    val msg = err.message?.takeIf { it.isNotBlank() } ?: "未能读取所选文件"
                    showToast(msg)
                    onError(msg)
                }
            } finally {
                endIngest()
            }
        }
    }

    private suspend fun stageAndIngestUris(
        uris: List<Uri>,
        targetFolderId: String? = null
    ): Result<List<AssetDto>> = withContext(Dispatchers.IO) {
        val stagingRoot = File(context.cacheDir, "ingest-staging").apply { mkdirs() }
        val createdDirs = mutableListOf<File>()
        val stagedPaths = mutableListOf<String>()
        val totalCount = uris.size.coerceAtLeast(1)
        try {
            val buffer = ByteArray(64 * 1024)
            uris.forEachIndexed { idx, uri ->
                val (displayName, totalBytes) = resolveUriMeta(uri)
                val mime = runCatching { context.contentResolver.getType(uri) }.getOrNull()
                val ext = extensionFromMimeFallback(mime)
                    ?: mime?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) }
                val safeName = sanitizeStagedFileName(displayName, ext)
                val itemDir = File(stagingRoot, "item_${System.nanoTime()}_$idx").apply { mkdirs() }
                createdDirs.add(itemDir)
                val dst = File(itemDir, safeName)
                val readLabel = if (totalCount > 1) {
                    "正在读取文件 (${idx + 1}/$totalCount)…"
                } else {
                    "正在读取文件…"
                }
                updateIngestProgress(
                    progress = computeStagingProgress(
                        completedItems = idx,
                        totalItems = totalCount,
                        currentItemBytesRead = 0L,
                        currentItemTotalBytes = totalBytes
                    ),
                    stageLabel = readLabel,
                    completedItems = idx,
                    totalItems = totalCount
                )
                runCatching {
                    context.contentResolver.openInputStream(uri)?.use { input ->
                        dst.outputStream().use { output ->
                            var bytesRead = 0L
                            var lastEmitNs = System.nanoTime()
                            var lastEmittedProgress = -1f
                            while (true) {
                                val read = input.read(buffer)
                                if (read < 0) break
                                if (read > 0) {
                                    output.write(buffer, 0, read)
                                    bytesRead += read
                                    val nowNs = System.nanoTime()
                                    val frac = computeStagingProgress(
                                        completedItems = idx,
                                        totalItems = totalCount,
                                        currentItemBytesRead = bytesRead,
                                        currentItemTotalBytes = totalBytes
                                    )
                                    if (nowNs - lastEmitNs >= 32_000_000L || frac - lastEmittedProgress >= 0.015f) {
                                        lastEmitNs = nowNs
                                        lastEmittedProgress = frac
                                        updateIngestProgress(
                                            progress = frac,
                                            stageLabel = readLabel,
                                            completedItems = idx,
                                            totalItems = totalCount
                                        )
                                    }
                                }
                            }
                        }
                    }
                    if (dst.isFile && dst.length() > 0L) {
                        stagedPaths.add(dst.absolutePath)
                    }
                }
                updateIngestProgress(
                    progress = computeStagingProgress(
                        completedItems = idx + 1,
                        totalItems = totalCount,
                        currentItemBytesRead = 0L,
                        currentItemTotalBytes = null
                    ),
                    stageLabel = readLabel,
                    completedItems = idx + 1,
                    totalItems = totalCount
                )
            }
            if (stagedPaths.isEmpty()) {
                Result.failure(IllegalStateException("未能读取所选文件"))
            } else {
                updateIngestProgress(
                    progress = 0.62f,
                    stageLabel = if (stagedPaths.size > 1) {
                        "正在解析并写入素材库 (${stagedPaths.size} 项)…"
                    } else {
                        "正在解析并写入素材库…"
                    },
                    completedItems = stagedPaths.size,
                    totalItems = totalCount
                )
                runCatching {
                    repository.ingestLocalFiles(stagedPaths, targetFolderId = targetFolderId)
                }
            }
        } finally {
            withContext(NonCancellable) {
                createdDirs.forEach { dir ->
                    runCatching { dir.deleteRecursively() }
                }
            }
        }
    }

    fun ingestTextNote(
        text: String,
        title: String? = null,
        targetFolderId: String? = null,
        onError: (String) -> Unit = {},
        onDone: () -> Unit = {}
    ) {
        if (!isLibraryReady()) {
            onError("本地素材库无法打开，暂不可存入")
            return
        }
        val cleaned = text.trim()
        if (cleaned.isEmpty()) {
            val msg = "请输入文档或笔记内容"
            onError(msg)
            showToast(msg)
            return
        }
        scope.launch {
            beginIngest(
                stageLabel = "正在保存文本笔记…",
                totalItems = 1,
                initialProgress = 0.10f
            )
            try {
                val imported = repository.ingestTextNote(
                    text = cleaned,
                    title = title?.trim()?.takeIf { it.isNotEmpty() },
                    targetFolderId = targetFolderId
                )
                updateIngestProgress(
                    progress = 0.86f,
                    stageLabel = "正在整理素材库…",
                    completedItems = imported.size,
                    totalItems = 1
                )
                warmMediaPaths(imported.map { it.id })
                reloadLibrary(quiet = true)
                updateIngestProgress(
                    progress = 0.98f,
                    stageLabel = "保存完成",
                    completedItems = imported.size,
                    totalItems = 1
                )
                showToast("已保存 Markdown 文档", tone = AppToastTone.Success)
                onDone()
            } catch (ce: CancellationException) {
                throw ce
            } catch (t: Throwable) {
                val msg = "保存笔记失败：${t.message ?: "请重试"}"
                showToast(msg, tone = AppToastTone.Error)
                onError(msg)
            } finally {
                endIngest()
            }
        }
    }

    fun setCompactListCategoryFilter(filter: String) {
        val normalized = if (filter in setOf("all", "document", "media")) filter else "all"
        _state.update { it.copy(compactListCategoryFilter = normalized) }
    }

    fun setCompactListColumns(columns: Int) {
        val clamped = columns.coerceIn(1, 2)
        _state.update { it.copy(compactListColumns = clamped) }
    }

    fun getAssetById(assetId: String): AssetDto? {
        val s = _state.value
        return s.assets.firstOrNull { it.id.equals(assetId, ignoreCase = true) }
            ?: s.inboxAssets.firstOrNull { it.id.equals(assetId, ignoreCase = true) }
            ?: s.versionStacksByGroupId.values.asSequence().flatten()
                .firstOrNull { it.id.equals(assetId, ignoreCase = true) }
    }

    suspend fun loadDetailAsset(assetId: String): AssetDto? =
        getAssetById(assetId) ?: readLibraryQuery { repository.fetchAsset(assetId) }

    fun getVersionStackSiblings(asset: AssetDto): List<AssetDto> {
        val groupId = asset.richMetadata?.versionStack?.groupId ?: return listOf(asset)
        return _state.value.versionStacksByGroupId[groupId].orEmpty()
            .filter { it.isTrashed == asset.isTrashed }
            .ifEmpty { listOf(asset) }
    }

    fun cachedAssetText(assetId: String): String? = assetTextCache[normalizeUuidKey(assetId)]

    suspend fun readStructuredDocument(
        assetId: String,
        forceRefresh: Boolean = false
    ): StructuredDocumentPayloadDto {
        val key = normalizeUuidKey(assetId)
        if (!forceRefresh) {
            structuredDocCache[key]?.let { return it }
        }
        val payload = repository.readStructuredDocument(assetId)
        if (structuredDocCache.size > 96) structuredDocCache.clear()
        structuredDocCache[key] = payload
        if (payload.plainText.isNotBlank()) {
            if (assetTextCache.size > 400) assetTextCache.clear()
            assetTextCache[key] = payload.plainText.take(2400)
        }
        return payload
    }

    suspend fun readAssetTextContent(assetId: String): String? {
        val key = normalizeUuidKey(assetId)
        assetTextCache[key]?.let { return it }
        val text = repository.readAssetTextContent(assetId)
        if (!text.isNullOrBlank()) {
            if (assetTextCache.size > 400) assetTextCache.clear()
            assetTextCache[key] = text
        }
        return text
    }

    suspend fun detectVersionStackCandidate(assetId: String): VersionStackCandidateDto? {
        val asset = loadDetailAsset(assetId)
        return runCatching {
            repository.detectVersionStackCandidate(
                assetId = assetId,
                targetFolderId = asset?.folderId
            )
        }.getOrNull()
    }

    suspend fun compareDocumentVersions(
        baseAssetId: String,
        targetAssetId: String,
        sheetName: String? = null,
        primaryKeyCol: Int? = null,
        useOcrIfScanned: Boolean = false
    ): DocumentComparisonReportDto {
        return repository.compareDocumentVersions(
            baseAssetId = baseAssetId,
            targetAssetId = targetAssetId,
            sheetName = sheetName,
            primaryKeyCol = primaryKeyCol,
            useOcrIfScanned = useOcrIfScanned
        )
    }

    suspend fun synthesizeDocumentVersion(
        baseAssetId: String,
        targetAssetId: String,
        preferTargetAsTemplate: Boolean,
        decisions: List<DocumentMergeDecisionDto>,
        editorName: String? = null,
        changeNote: String? = null
    ): SynthesizeDocumentResultDto {
        val result = repository.synthesizeDocumentVersion(
            baseAssetId = baseAssetId,
            targetAssetId = targetAssetId,
            preferTargetAsTemplate = preferTargetAsTemplate,
            decisions = decisions,
            editorName = editorName?.trim()?.takeIf { it.isNotEmpty() },
            changeNote = changeNote?.trim()?.takeIf { it.isNotEmpty() }
        )
        invalidateDocumentCaches(result.updatedStackAssets.map { it.id } + result.createdAsset.id)
        warmMediaPaths(listOf(result.createdAsset.id))
        reloadLibrary(quiet = true)
        val verNum = result.createdAsset.richMetadata?.versionStack?.versionNumber
        val label = if (verNum != null) "v$verNum" else "新版本"
        showToast("已保存为 $label 并设为主版本", tone = AppToastTone.Success)
        return result
    }

    fun joinVersionStack(
        assetId: String,
        targetAssetOrGroupId: String,
        editorName: String? = null,
        changeNote: String? = null,
        versionLabel: String? = null,
        pinAsPrimary: Boolean = true,
        adoptTargetFolder: Boolean = true,
        onDone: (List<AssetDto>) -> Unit = {}
    ) {
        if (!isLibraryReady()) return
        scope.launch {
            runCatching {
                repository.manageVersionStack(
                    VersionStackMutationDto.join(
                        assetId = assetId,
                        targetAssetOrGroupId = targetAssetOrGroupId,
                        editorName = editorName?.trim()?.takeIf { it.isNotEmpty() },
                        changeNote = changeNote?.trim()?.takeIf { it.isNotEmpty() },
                        versionLabel = versionLabel?.trim()?.takeIf { it.isNotEmpty() },
                        pinAsPrimary = pinAsPrimary,
                        adoptTargetFolder = adoptTargetFolder
                    )
                )
            }.onSuccess { updated ->
                invalidateDocumentCaches(updated.map { it.id })
                reloadLibrary(quiet = true)
                showToast("已归入历史版本", tone = AppToastTone.Success)
                onDone(updated)
            }.onFailure { err ->
                showToast("归入版本失败：${err.message ?: "请重试"}", tone = AppToastTone.Error)
            }
        }
    }

    fun createVersionStack(
        assetIds: List<String>,
        primaryAssetId: String? = null,
        editorName: String? = null,
        changeNote: String? = null,
        onDone: (List<AssetDto>) -> Unit = {}
    ) {
        if (!isLibraryReady()) return
        if (assetIds.size < 2) {
            showToast("请至少选择 2 个素材合并为历史版本")
            return
        }
        scope.launch {
            runCatching {
                repository.manageVersionStack(
                    VersionStackMutationDto.create(
                        assetIds = assetIds,
                        primaryAssetId = primaryAssetId,
                        editorName = editorName?.trim()?.takeIf { it.isNotEmpty() },
                        changeNote = changeNote?.trim()?.takeIf { it.isNotEmpty() }
                    )
                )
            }.onSuccess { updated ->
                invalidateDocumentCaches(updated.map { it.id })
                _state.update { it.copy(isMultiSelectMode = false, selectedAssetIds = emptySet()) }
                reloadLibrary(quiet = true)
                showToast("已合并为 ${updated.size} 个历史版本", tone = AppToastTone.Success)
                onDone(updated)
            }.onFailure { err ->
                showToast("合并版本失败：${err.message ?: "请确认所选素材类型兼容"}", tone = AppToastTone.Error)
            }
        }
    }

    fun setPrimaryVersion(assetId: String, onDone: (List<AssetDto>) -> Unit = {}) {
        if (!isLibraryReady()) return
        scope.launch {
            runCatching {
                repository.manageVersionStack(VersionStackMutationDto.setPrimary(assetId))
            }.onSuccess { updated ->
                invalidateDocumentCaches(updated.map { it.id })
                reloadLibrary(quiet = true)
                val ver = updated.firstOrNull { it.id.equals(assetId, ignoreCase = true) }
                    ?.richMetadata?.versionStack?.displayVersionTag ?: "该版本"
                showToast("已将 $ver 设为主版本", tone = AppToastTone.Success)
                onDone(updated)
            }.onFailure { err ->
                showToast("切换主版本失败：${err.message ?: "请重试"}", tone = AppToastTone.Error)
            }
        }
    }

    fun unstackVersion(assetId: String, onDone: (List<AssetDto>) -> Unit = {}) {
        if (!isLibraryReady()) return
        scope.launch {
            runCatching {
                repository.manageVersionStack(VersionStackMutationDto.unstack(assetId))
            }.onSuccess { updated ->
                invalidateDocumentCaches(updated.map { it.id } + assetId)
                reloadLibrary(quiet = true)
                showToast("已拆分为独立素材", tone = AppToastTone.Success)
                onDone(updated)
            }.onFailure { err ->
                showToast("拆分失败：${err.message ?: "请重试"}", tone = AppToastTone.Error)
            }
        }
    }

    fun updateVersionMetadata(
        assetId: String,
        versionLabel: String? = null,
        editorName: String? = null,
        changeNote: String? = null,
        onDone: (List<AssetDto>) -> Unit = {}
    ) {
        if (!isLibraryReady()) return
        scope.launch {
            runCatching {
                repository.manageVersionStack(
                    VersionStackMutationDto.updateMeta(
                        assetId = assetId,
                        versionLabel = versionLabel?.trim(),
                        editorName = editorName?.trim(),
                        changeNote = changeNote?.trim()
                    )
                )
            }.onSuccess { updated ->
                invalidateDocumentCaches(updated.map { it.id })
                reloadLibrary(quiet = true)
                showToast("已更新版本信息", tone = AppToastTone.Success)
                onDone(updated)
            }.onFailure { err ->
                showToast("更新版本信息失败：${err.message ?: "请重试"}", tone = AppToastTone.Error)
            }
        }
    }

    fun importNewVersionForAsset(
        targetAssetId: String,
        uris: List<Uri>,
        editorName: String? = null,
        changeNote: String? = null,
        pinAsPrimary: Boolean = true,
        onDone: (AssetDto?) -> Unit = {}
    ) {
        if (!isLibraryReady()) return
        if (uris.isEmpty()) return
        scope.launch {
            beginIngest(
                stageLabel = "正在导入新版本…",
                totalItems = uris.size,
                initialProgress = 0.06f
            )
            try {
                val targetAsset = getAssetById(targetAssetId) ?: repository.fetchAsset(targetAssetId)
                val targetGroupOrId = targetAsset?.richMetadata?.versionStack?.groupId ?: targetAssetId
                val ingestResult = stageAndIngestUris(uris, targetFolderId = targetAsset?.folderId)
                ingestResult.onSuccess { imported ->
                    if (imported.isEmpty()) {
                        showToast("未能导入所选新版本文件", tone = AppToastTone.Warning)
                        onDone(null)
                        return@onSuccess
                    }
                    var latestJoined: AssetDto? = null
                    for ((index, asset) in imported.withIndex()) {
                        val isLast = index == imported.lastIndex
                        runCatching {
                            repository.manageVersionStack(
                                VersionStackMutationDto.join(
                                    assetId = asset.id,
                                    targetAssetOrGroupId = targetGroupOrId,
                                    editorName = editorName?.trim()?.takeIf { it.isNotEmpty() },
                                    changeNote = changeNote?.trim()?.takeIf { it.isNotEmpty() },
                                    pinAsPrimary = pinAsPrimary && isLast,
                                    adoptTargetFolder = true
                                )
                            )
                        }.onSuccess { stack ->
                            latestJoined = stack.firstOrNull { it.id.equals(asset.id, ignoreCase = true) } ?: asset
                            invalidateDocumentCaches(stack.map { it.id })
                        }
                    }
                    warmMediaPaths(imported.map { it.id })
                    reloadLibrary(quiet = true)
                    val verTag = latestJoined?.richMetadata?.versionStack?.displayVersionTag ?: "新版本"
                    showToast("已导入并归入 $verTag", tone = AppToastTone.Success)
                    onDone(latestJoined)
                }.onFailure { err ->
                    showToast("导入新版本失败：${err.message ?: "请重试"}", tone = AppToastTone.Error)
                    onDone(null)
                }
            } finally {
                endIngest()
            }
        }
    }

    fun acceptPendingVersionCandidate(pinAsPrimary: Boolean = true) {
        val pending = _state.value.pendingVersionCandidate ?: return
        _state.update { it.copy(pendingVersionCandidate = null) }
        joinVersionStack(
            assetId = pending.importedAsset.id,
            targetAssetOrGroupId = if (pending.candidate.existingStackExists) {
                pending.candidate.targetGroupId
            } else {
                pending.candidate.targetAssetId
            },
            editorName = pending.candidate.suggestedEditorName,
            versionLabel = pending.candidate.suggestedVersionLabel,
            pinAsPrimary = pinAsPrimary,
            adoptTargetFolder = true
        )
    }

    fun dismissPendingVersionCandidate() {
        _state.update { it.copy(pendingVersionCandidate = null) }
    }

    suspend fun resolvePrimaryAssetForExport(assetId: String): AssetDto? {
        return runCatching { repository.resolvePrimaryStackAsset(assetId) }.getOrNull()
            ?: getAssetById(assetId)
            ?: readLibraryQuery { repository.fetchAsset(assetId) }
    }

    private fun invalidateDocumentCaches(assetIds: Collection<String>) {
        assetIds.forEach { id ->
            val key = normalizeUuidKey(id)
            structuredDocCache.remove(key)
            assetTextCache.remove(key)
        }
    }

    private fun foldScopeKey(scope: LibraryScope): String = when (scope) {
        LibraryScope.AllItems -> "allItems"
        LibraryScope.Inbox -> "inbox"
        LibraryScope.Trash -> "trash"
        else -> "filtered"
    }

    private fun beginIngest(
        stageLabel: String = "正在导入并解析内容…",
        totalItems: Int = 1,
        initialProgress: Float = 0.05f
    ) {
        if (activeIngestCount.incrementAndGet() > 0) {
            val clamped = initialProgress.coerceIn(0f, 0.95f)
            _state.update {
                it.copy(
                    isIngesting = true,
                    ingestProgress = IngestProgressState(
                        active = true,
                        progress = clamped,
                        stageLabel = stageLabel,
                        completedItems = 0,
                        totalItems = totalItems.coerceAtLeast(1)
                    )
                )
            }
        }
    }

    private fun updateIngestProgress(
        progress: Float,
        stageLabel: String,
        completedItems: Int? = null,
        totalItems: Int? = null
    ) {
        if (activeIngestCount.get() <= 0) return
        val clamped = progress.coerceIn(0f, 0.99f)
        _state.update { current ->
            val prev = current.ingestProgress
            current.copy(
                ingestProgress = prev.copy(
                    active = true,
                    progress = max(prev.progress, clamped),
                    stageLabel = stageLabel,
                    completedItems = completedItems ?: prev.completedItems,
                    totalItems = (totalItems ?: prev.totalItems).coerceAtLeast(1)
                )
            )
        }
    }

    private fun endIngest() {
        if (activeIngestCount.decrementAndGet().coerceAtLeast(0) == 0) {
            activeIngestCount.set(0)
            _state.update {
                it.copy(
                    isIngesting = false,
                    ingestProgress = IngestProgressState()
                )
            }
        }
    }

    private suspend fun reconcileBackgroundSyncSchedule() {
        try {
            syncConfigMutex.withLock {
                ensureBackgroundSyncSchedule(repository.syncConfig(), replaceExisting = true)
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            showToast("更新后台同步任务失败：${error.message}", tone = AppToastTone.Error)
        }
    }

    private suspend fun ensureBackgroundSyncSchedule(
        config: DriveSyncConfigDto,
        replaceExisting: Boolean
    ) {
        val minutes = if (config.autoSyncIntervalSeconds > 0 && hasActiveSyncTarget(config)) {
            (config.autoSyncIntervalSeconds / 60L).coerceAtLeast(15L)
        } else {
            0L
        }
        CharkleSyncWorker.schedule(context, minutes, replaceExisting = replaceExisting)
    }

    fun syncQuietlyIfReady(respectAutoSyncEnabled: Boolean = true) {
        if (!isLibraryReady()) return
        if (!syncInFlight.compareAndSet(false, true)) return
        scope.launch {
            try {
                val report = runCatching {
                    repository.syncQuietlyIfReady(respectAutoSyncEnabled)
                }.getOrNull()
                if (report != null) {
                    lastSyncCompletedAtMs.set(System.currentTimeMillis())
                    loadSyncAndStorage()
                    if (report.contentConflicts.isNotEmpty()) {
                        notifySyncConflictsResolved()
                    } else if (report.pulledOps > 0 ||
                        report.discoveredRemoteAssets > 0 ||
                        report.updatedBoards > 0 ||
                        report.downloadedThumbnails > 0
                    ) {
                        reloadLibrary(quiet = true)
                    }
                }
            } finally {
                syncInFlight.set(false)
            }
        }
    }

    fun syncNow() {
        if (!isLibraryReady()) return
        if (!syncInFlight.compareAndSet(false, true)) return
        scope.launch {
            _state.update { it.copy(isSyncing = true) }
            try {
                runCatching { repository.syncNow() }
                    .onSuccess { report ->
                        lastSyncCompletedAtMs.set(System.currentTimeMillis())
                        reloadLibrary(quiet = true)
                        loadSyncAndStorage()
                        if (report.contentConflicts.isNotEmpty()) {
                            notifySyncConflictsResolved()
                        } else {
                            val discovered = if (report.discoveredRemoteAssets > 0) {
                                "，新发现 ${report.discoveredRemoteAssets} 项"
                            } else {
                                ""
                            }
                            showToast(
                                message = "同步完成：拉取 ${report.pulledOps} / 上传 ${report.pushedOps}$discovered",
                                tone = AppToastTone.Success
                            )
                        }
                    }
                    .onFailure {
                        loadSyncAndStorage()
                        showToast(
                            message = "同步提示：${it.message ?: "请先配置云盘后端"}",
                            tone = AppToastTone.Error
                        )
                    }
            } finally {
                syncInFlight.set(false)
                _state.update { it.copy(isSyncing = false) }
            }
        }
    }

    fun saveGoogleOAuthClient(
        clientId: String,
        clientSecret: String?,
        onSaved: (() -> Unit)? = null
    ) {
        if (!isLibraryReady()) return
        scope.launch {
            val cleanId = clientId.trim()
            val cleanSecret = clientSecret?.trim()?.takeIf { it.isNotEmpty() }
            runCatching { repository.saveGoogleOAuthClientId(cleanId, cleanSecret) }
                .onSuccess {
                    loadSyncAndStorage()
                    showToast("已保存 Google 桌面端登录凭据", tone = AppToastTone.Success)
                    onSaved?.invoke()
                }
                .onFailure { showToast("保存失败：${it.message}", tone = AppToastTone.Error) }
        }
    }

    fun saveGoogleClientId(clientId: String, clientSecret: String? = null) {
        saveGoogleOAuthClient(clientId = clientId, clientSecret = clientSecret)
    }

    fun setCacheBudgetGb(gb: Double) {
        if (!isLibraryReady()) return
        scope.launch {
            val bytes = (gb * 1024.0 * 1024.0 * 1024.0).toLong()
            runCatching { repository.setCacheBudgetBytes(bytes) }
                .onSuccess { appliedBytes ->
                    val appliedGb = appliedBytes / (1024.0 * 1024.0 * 1024.0)
                    mediaPathCache.clearOriginalPaths()
                    val activeIds = (_state.value.assets + _state.value.inboxAssets).map { it.id }
                    warmMediaPaths(activeIds)
                    bumpMediaCacheRevision()
                    loadSyncAndStorage()
                    showToast("原图缓存上限已设为 ${String.format(Locale.ROOT, "%.0f", appliedGb)} GB")
                }
                .onFailure { showToast("更新缓存上限失败：${it.message}") }
        }
    }

    fun evictCacheNow() {
        if (!isLibraryReady()) return
        scope.launch {
            runCatching { repository.evictCacheNow() }
                .onSuccess { stats ->
                    mediaPathCache.clearOriginalPaths()
                    val activeIds = (_state.value.assets + _state.value.inboxAssets).map { it.id }
                    warmMediaPaths(activeIds)
                    _state.update {
                        it.copy(
                            cacheStats = stats,
                            mediaCacheRevision = it.mediaCacheRevision + 1L
                        )
                    }
                    showToast("已清理可回收原图缓存")
                }
        }
    }

    fun showToast(
        message: String,
        actionLabel: String? = null,
        onAction: (() -> Unit)? = null,
        tone: AppToastTone = AppToastTone.Info
    ) {
        toastJob?.cancel()
        val toast = AppToast(
            message = message,
            tone = tone,
            actionLabel = actionLabel,
            onAction = onAction
        )
        _state.update { it.copy(toast = toast) }
        toastJob = scope.launch {
            delay(if (actionLabel != null) 4800 else 3000)
            _state.update { if (it.toast?.id == toast.id) it.copy(toast = null) else it }
        }
    }

    fun dismissToast() {
        toastJob?.cancel()
        _state.update { it.copy(toast = null) }
    }

    fun reloadLibrary(quiet: Boolean = false) = reloadLibrary(quiet, refreshStructure = true)

    private fun reloadLibrary(quiet: Boolean, refreshStructure: Boolean) {
        val gen = libraryGeneration.incrementAndGet()
        val assetsGen = assetsGeneration.incrementAndGet()
        val inboxGen = inboxGeneration.incrementAndGet()
        val boardsGen = if (refreshStructure) boardsGeneration.incrementAndGet() else null
        libraryLoadJob?.cancel()
        assetsLoadJob?.cancel()
        inboxLoadJob?.cancel()
        if (refreshStructure) boardLoadJob?.cancel()

        libraryLoadJob = scope.launch {
            if (!quiet) _state.update { it.copy(isLoading = true) }
            try {
                val start = _state.value
                val count = readLibraryQuery { repository.libraryAssetCount() }
                val snapshot = coroutineScope {
                    val folders = async { if (refreshStructure) readLibraryQuery { repository.fetchFolders() } else null }
                    val smartFolders = async { if (refreshStructure) readLibraryQuery { repository.fetchSmartFolders() } else null }
                    val boards = async { if (refreshStructure) readLibraryQuery { repository.fetchBoards() } else null }
                    val tags = async { readLibraryQuery { repository.fetchTagCounts() } }
                    val stacked = async { readLibraryQuery { repository.fetchStackedAssets() } }
                    val assets = async { readLibraryQuery { fetchAssetsForScope(start.scope, start.criteria) } }
                    val inbox = async { readLibraryQuery { fetchInboxAssets() } }
                    LibraryReloadSnapshot(
                        folders.await(), smartFolders.await(), boards.await(), tags.await(),
                        stacked.await(), assets.await(), inbox.await()
                    )
                }
                val (groups, foldedAssets, foldedInbox) = withContext(Dispatchers.Default) {
                    val groups = snapshot.stackedAssets?.let(::buildVersionStacksByGroupId)
                        ?: start.versionStacksByGroupId
                    Triple(
                        groups,
                        snapshot.assets?.let { foldVersionStackedAssets(it, groups, foldScopeKey(start.scope)) },
                        snapshot.inboxAssets?.let { foldVersionStackedAssets(it, groups, "inbox") }
                    )
                }
                if (gen != libraryGeneration.get()) return@launch

                mediaPathCache.invalidateMissingThumbnails()
                _state.update { current ->
                    val applyAssets = foldedAssets != null && assetsGen == assetsGeneration.get() &&
                        current.scope == start.scope && current.criteria == start.criteria
                    val nextInbox = foldedInbox?.takeIf { inboxGen == inboxGeneration.get() }
                    current.copy(
                        libraryAssetCount = count,
                        folders = snapshot.folders ?: current.folders,
                        smartFolders = snapshot.smartFolders ?: current.smartFolders,
                        boards = snapshot.boards?.takeIf { boardsGen == boardsGeneration.get() } ?: current.boards,
                        tagCounts = snapshot.tagCounts ?: current.tagCounts,
                        versionStacksByGroupId = groups,
                        loadedAssets = if (applyAssets) checkNotNull(foldedAssets) else current.loadedAssets,
                        loadedAssetsScope = if (applyAssets) start.scope else current.loadedAssetsScope,
                        inboxAssets = nextInbox ?: current.inboxAssets,
                        inboxCount = nextInbox?.size ?: current.inboxCount,
                        mediaCacheRevision = current.mediaCacheRevision + 1L,
                        isLoading = false
                    )
                }
                if (snapshot.hasFailure(refreshStructure)) showLibraryReadError { reloadLibrary(quiet = true) }
                if (foldedAssets != null || foldedInbox != null || snapshot.boards != null) scheduleWidgetRefresh()
            } finally {
                if (gen == libraryGeneration.get() && _state.value.isLoading) {
                    _state.update { it.copy(isLoading = false) }
                }
            }
        }
    }

    private fun scheduleAssetsReload() {
        assetsLoadJob?.cancel()
        assetsLoadJob = scope.launch { reloadAssetsNow() }
    }

    private suspend fun reloadAssetsNow() {
        val gen = assetsGeneration.incrementAndGet()
        val start = _state.value
        val raw = readLibraryQuery { fetchAssetsForScope(start.scope, start.criteria) }
        val fetched = raw?.let {
            withContext(Dispatchers.Default) {
                foldVersionStackedAssets(it, _state.value.versionStacksByGroupId, foldScopeKey(start.scope))
            }
        }
        if (gen != assetsGeneration.get()) return
        if (fetched == null) {
            showLibraryReadError { scheduleAssetsReload() }
            return
        }
        _state.update { current ->
            if (current.scope == start.scope && current.criteria == start.criteria) {
                current.copy(loadedAssets = fetched, loadedAssetsScope = start.scope)
            } else {
                current
            }
        }
    }

    private suspend fun fetchAssetsForScope(
        targetScope: LibraryScope,
        baseCriteria: FilterCriteriaDto
    ): List<AssetDto> {
        val criteria = buildEffectiveCriteria(targetScope, baseCriteria)
        return when (targetScope) {
            is LibraryScope.SmartFolder -> repository.fetchSmartFolderAssets(targetScope.smartFolderId, criteria)
            else -> repository.fetchAssets(criteria)
        }
    }

    private suspend fun fetchInboxAssets(): List<AssetDto> = repository.fetchAssets(
        FilterCriteriaDto(onlyInbox = true, includeSubfolders = false)
    )

    private fun scheduleInboxReload() {
        inboxLoadJob?.cancel()
        inboxLoadJob = scope.launch {
            val gen = inboxGeneration.incrementAndGet()
            val fetched = readLibraryQuery { fetchInboxAssets() }?.let {
                withContext(Dispatchers.Default) {
                    foldVersionStackedAssets(it, _state.value.versionStacksByGroupId, "inbox")
                }
            }
            if (gen != inboxGeneration.get()) return@launch
            if (fetched == null) {
                showLibraryReadError { scheduleInboxReload() }
            } else {
                _state.update { it.copy(inboxAssets = fetched, inboxCount = fetched.size) }
            }
        }
    }

    private suspend fun <T> readLibraryQuery(query: suspend () -> T): T? = try {
        query()
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (error: Exception) {
        android.util.Log.w("CharkleLibrary", "Library read failed: ${error.javaClass.simpleName}")
        null
    }

    private fun showLibraryReadError(retry: () -> Unit) {
        showToast("部分素材库数据加载失败", actionLabel = "重试", onAction = retry, tone = AppToastTone.Error)
    }

    private suspend fun loadSyncAndStorage() = syncConfigMutex.withLock {
        val snapshot = coroutineScope {
            val cfgDef = async { runCatching { repository.syncConfig() }.getOrNull() }
            val stDef = async { runCatching { repository.syncStatus() }.getOrDefault(SyncStatusDto()) }
            val statsDef = async { runCatching { repository.cacheStats() }.getOrDefault(CacheStatsDto()) }
            val oauthSummaryDef = async { runCatching { repository.googleOAuthClientSummary() }.getOrNull() }
            val oauthSummary = oauthSummaryDef.await()
            SyncAndStorageSnapshot(
                config = cfgDef.await(),
                status = stDef.await(),
                cacheStats = statsDef.await(),
                hasGoogleOAuthClient = oauthSummary != null,
                hasGoogleOAuthClientSecret = oauthSummary?.hasClientSecret == true,
                googleOAuthClientIdHint = oauthSummary?.clientId?.let(::maskGoogleClientId)
            )
        }
        _state.update {
            it.copy(
                syncConfig = snapshot.config ?: it.syncConfig,
                syncStatus = snapshot.status,
                cacheStats = snapshot.cacheStats,
                hasGoogleOAuthClient = snapshot.hasGoogleOAuthClient,
                hasGoogleOAuthClientSecret = snapshot.hasGoogleOAuthClientSecret,
                googleOAuthClientIdHint = snapshot.googleOAuthClientIdHint
            )
        }
    }

    private fun resolveUriMeta(uri: Uri): Pair<String?, Long?> {
        return runCatching {
            val projection = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
            context.contentResolver.query(uri, projection, null, null, null)?.use { c ->
                if (!c.moveToFirst()) return@use null to null
                val nameIdx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeIdx = c.getColumnIndex(OpenableColumns.SIZE)
                val name = if (nameIdx >= 0 && !c.isNull(nameIdx)) c.getString(nameIdx) else null
                val size = if (sizeIdx >= 0 && !c.isNull(sizeIdx)) {
                    c.getLong(sizeIdx).takeIf { it > 0L }
                } else {
                    null
                }
                name to size
            } ?: (null to null)
        }.getOrDefault(null to null)
    }

    private data class LibraryReloadSnapshot(
        val folders: List<FolderDto>?,
        val smartFolders: List<SmartFolderDto>?,
        val boards: List<MoodboardSummaryDto>?,
        val tagCounts: List<TagCountDto>?,
        val stackedAssets: List<AssetDto>?,
        val assets: List<AssetDto>?,
        val inboxAssets: List<AssetDto>?
    ) {
        fun hasFailure(refreshStructure: Boolean): Boolean =
            (refreshStructure && (folders == null || smartFolders == null || boards == null)) ||
                tagCounts == null || stackedAssets == null || assets == null || inboxAssets == null
    }

    private data class SyncAndStorageSnapshot(
        val config: DriveSyncConfigDto?,
        val status: SyncStatusDto,
        val cacheStats: CacheStatsDto,
        val hasGoogleOAuthClient: Boolean,
        val hasGoogleOAuthClientSecret: Boolean,
        val googleOAuthClientIdHint: String?
    )

    companion object {
        private const val PKCE_VAULT_KEY = "android.oauth.pending_pkce_v1"
        private const val PKCE_TTL_MS = 15L * 60L * 1000L
    }
}
