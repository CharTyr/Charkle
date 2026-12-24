@file:OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)

package com.charkle.android.ui.shell

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.net.Uri
import android.provider.DocumentsContract
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.draganddrop.dragAndDropTarget
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DriveFileMove
import androidx.compose.material.icons.automirrored.rounded.Label
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DeleteForever
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Dock
import androidx.compose.material.icons.rounded.Layers
import androidx.compose.material.icons.rounded.RestoreFromTrash
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.SelectAll
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.Sync
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draganddrop.DragAndDropEvent
import androidx.compose.ui.draganddrop.DragAndDropTarget
import androidx.compose.ui.draganddrop.toAndroidDragEvent
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.charkle.android.core.AssetDto
import com.charkle.android.core.FilterCriteriaDto
import com.charkle.android.core.activeLocationSummary
import com.charkle.android.core.areMediaKindsStackCompatible
import com.charkle.android.core.enabledBackends
import com.charkle.android.core.formatRelativeCocoaTime
import com.charkle.android.core.hasOnlyUnauthenticatedGoogleBackends
import com.charkle.android.designsystem.CharkleDuotoneIcon
import com.charkle.android.designsystem.CharkleM3Theme
import com.charkle.android.designsystem.FluentBrandMark
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentCardDivider
import com.charkle.android.designsystem.FluentDialogShell
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentInfoBarToast
import com.charkle.android.designsystem.FluentMotion
import com.charkle.android.designsystem.FluentProgressBar
import com.charkle.android.designsystem.FluentSectionCard
import com.charkle.android.designsystem.FluentSettingsRow
import com.charkle.android.designsystem.FluentSheetDragHandle
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.M3AdaptiveNavigationRail
import com.charkle.android.designsystem.M3ConnectedAction
import com.charkle.android.designsystem.M3ConnectedButtonGroup
import com.charkle.android.designsystem.M3FloatingDockSurface
import com.charkle.android.designsystem.M3FloatingNavigationBar
import com.charkle.android.designsystem.M3NavDestination
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.M3SyncStatusDotButton
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import com.charkle.android.store.LibraryScope
import com.charkle.android.store.PrimaryTab
import com.charkle.android.ui.capture.CaptureSheetContent
import com.charkle.android.ui.detail.AssetDetailScreen
import com.charkle.android.ui.detail.AssetInspectorPanel
import com.charkle.android.ui.detail.player.FullscreenVideoHostController
import com.charkle.android.ui.detail.player.FullscreenVideoHostOverlay
import com.charkle.android.ui.detail.player.LocalFullscreenVideoHost
import com.charkle.android.core.LibraryOpenState
import com.charkle.android.ui.gallery.MasonryGalleryScreen
import com.charkle.android.ui.inbox.InboxTriageScreen
import com.charkle.android.ui.moodboard.MoodboardStudioScreen
import com.charkle.android.ui.moodboard.MoodboardsScreen
import com.charkle.android.ui.pinterest.PinterestExploreScreen
import com.charkle.android.ui.search.QuickJumpDialog
import com.charkle.android.ui.search.SearchAndFilterSheetContent
import com.charkle.android.ui.settings.SettingsSheetContent
import com.charkle.android.ui.sidebar.DirectoryBrowseScreen
import com.charkle.android.ui.sidebar.DirectoryDrawerContent
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.Locale

private enum class DetailSource {
    Library,
    Inbox,
    Custom
}

private data class DetailContext(
    val source: DetailSource,
    val initialAssetId: String,
    val fallbackAssets: List<AssetDto> = emptyList(),
    val initialDocumentMode: String = "read",
    val initialCompareBaseId: String? = null,
    val initialCompareTargetId: String? = null
)

private fun countActiveCriteriaFilters(criteria: FilterCriteriaDto): Int {
    var count = 0
    if (criteria.searchQuery.isNotBlank()) count++
    if (criteria.kinds.isNotEmpty()) count++
    if (criteria.selectedColorHex != null) count++
    if (criteria.shape != null) count++
    if (criteria.minRating > 0) count++
    if (criteria.tags.isNotEmpty()) count++
    if (criteria.onlyPinnedOffline) count++
    return count
}

internal fun countActiveViewAndFilterBadges(
    scope: LibraryScope,
    criteria: FilterCriteriaDto
): Int {
    val scopeCount = if (scope != LibraryScope.AllItems) 1 else 0
    return scopeCount + countActiveCriteriaFilters(criteria)
}

internal fun resolveSyncSummary(
    state: CharkleUiState
): Triple<String, Boolean, Boolean> {
    val enabledBackends = state.syncConfig.enabledBackends()
    val status = state.syncStatus
    val hasError = !status.lastError.isNullOrBlank() ||
        status.backendStatuses.any { !it.lastError.isNullOrBlank() }
    val busy = state.isSyncing || status.isSyncing
    val awaitingGoogleSignIn = state.syncConfig.hasOnlyUnauthenticatedGoogleBackends(status)

    val label = when {
        busy -> {
            val pct = status.progressFraction?.let { " ${(it * 100).toInt()}%" }.orEmpty()
            "同步中$pct"
        }
        hasError -> "同步异常"
        enabledBackends.isEmpty() -> "本地保存"
        awaitingGoogleSignIn -> "Google Drive 未登录"
        enabledBackends.size > 1 -> {
            if (status.pendingOpCount > 0) "多后端 待传 ${status.pendingOpCount}"
            else "多后端 已同步"
        }
        else -> {
            val modeName = when (enabledBackends.first().mode) {
                "directAPIWithGDirect", "gdirectMount" -> "Google Drive"
                "webDAV" -> "WebDAV"
                else -> "本地目录"
            }
            when {
                status.pendingOpCount > 0 -> "$modeName 待传 ${status.pendingOpCount}"
                status.lastSyncedAt != null -> "$modeName 已同步"
                else -> "$modeName 已连接"
            }
        }
    }
    return Triple(label, busy, hasError)
}

private tailrec fun Context.findHostActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findHostActivity()
    else -> null
}

@Composable
fun AdaptiveRootShell(store: CharkleAppStore) {
    val state by store.state.collectAsState()

    LaunchedEffect(Unit) {
        store.bootstrap(forceRetry = state.libraryOpenState is LibraryOpenState.Failed)
    }

    if (state.libraryOpenState != LibraryOpenState.Ready || !state.isBootstrapped) {
        val activity = LocalContext.current.findHostActivity()
        CharkleM3Theme(state.appearanceMode, state.followSystemAccentOnControls, state.useWallpaperWorkspaceTint) {
            LibraryRecoveryScreen(state.libraryOpenState, store::retryBootstrap, { activity?.finishAffinity() })
        }
        return
    }

    var showSearchOverlay by remember { mutableStateOf(false) }
    var showViewAndFilterSheet by remember { mutableStateOf(false) }
    var showQuickJumpDialog by remember { mutableStateOf(false) }
    var pasteOnOpen by remember { mutableStateOf(false) }
    var showCaptureSheet by remember { mutableStateOf(false) }
    var showSettingsScreen by remember { mutableStateOf(false) }
    var settingsInitialTab by remember { mutableStateOf("general") }
    var showSyncStatusSheet by remember { mutableStateOf(false) }
    var showBatchMoveSheet by remember { mutableStateOf(false) }
    var showBatchTagDialog by remember { mutableStateOf(false) }
    var showBatchPermanentDeleteConfirm by remember(state.scope, state.loadedAssets, state.isLoading, state.selectedAssetIds) { mutableStateOf(false) }
    var activeDetailContext by remember { mutableStateOf<DetailContext?>(null) }
    var customHydratedMap by remember { mutableStateOf<Map<String, AssetDto>>(emptyMap()) }
    var sharedInspectorTab by remember { mutableIntStateOf(0) }
    var isPhoneBottomBarVisible by remember { mutableStateOf(true) }

    LaunchedEffect(state.activeTab, state.scope) {
        isPhoneBottomBarVisible = true
    }

    LaunchedEffect(activeDetailContext, state.assets, state.inboxAssets) {
        val ctx = activeDetailContext
        if (ctx == null || ctx.source != DetailSource.Custom) {
            customHydratedMap = emptyMap()
            return@LaunchedEffect
        }
        val missingIds = ctx.fallbackAssets.map { it.id }.filter { id ->
            state.assets.none { it.id == id } && state.inboxAssets.none { it.id == id }
        }
        if (missingIds.isEmpty()) return@LaunchedEffect
        val refreshed = withContext(Dispatchers.IO) {
            missingIds.mapNotNull { id ->
                runCatching { store.repository.fetchAsset(id) }.getOrNull()
            }.associateBy { it.id }
        }
        customHydratedMap = refreshed
    }

    LaunchedEffect(state.pendingOpenCapture) {
        if (state.pendingOpenCapture) {
            showCaptureSheet = true
            store.consumePendingOpenCapture()
        }
    }

    LaunchedEffect(state.pendingOpenAssetId, state.assets, state.inboxAssets, state.isLoading) {
        val targetId = state.pendingOpenAssetId ?: return@LaunchedEffect
        when {
            state.assets.any { it.id == targetId } -> {
                activeDetailContext = DetailContext(DetailSource.Library, targetId, state.assets)
                store.consumePendingOpenAsset()
            }
            state.inboxAssets.any { it.id == targetId } -> {
                activeDetailContext = DetailContext(DetailSource.Inbox, targetId, state.inboxAssets)
                store.consumePendingOpenAsset()
            }
            state.isBootstrapped && !state.isLoading -> {
                val fetched = withContext(Dispatchers.IO) {
                    runCatching { store.repository.fetchAsset(targetId) }.getOrNull()
                }
                if (fetched != null) {
                    activeDetailContext = DetailContext(DetailSource.Custom, fetched.id, listOf(fetched))
                }
                store.consumePendingOpenAsset()
            }
        }
    }

    val screenWidthDp = LocalConfiguration.current.screenWidthDp
    val isMediumOrExpanded = screenWidthDp >= 600
    val isExpandedSidebar = screenWidthDp >= 840

    // Android Native Back-Stack Hierarchy (innermost state unwinds first)
    val inSubScope = state.activeTab == PrimaryTab.Library && state.scope != LibraryScope.AllItems
    BackHandler(enabled = state.activeTab != PrimaryTab.Library && !state.isMultiSelectMode) {
        store.selectTab(PrimaryTab.Library)
    }
    BackHandler(enabled = inSubScope && !state.isMultiSelectMode) {
        store.selectScope(LibraryScope.AllItems)
    }
    BackHandler(enabled = state.isMultiSelectMode) {
        store.toggleMultiSelect(false)
    }

    val openAssetFromSearchOrExternal: (AssetDto) -> Unit = { asset ->
        val inLibrary = state.assets.any { it.id == asset.id }
        activeDetailContext = if (inLibrary) {
            DetailContext(DetailSource.Library, asset.id, state.assets)
        } else {
            DetailContext(DetailSource.Custom, asset.id, listOf(asset))
        }
    }

    fun leaveWorkspaces(then: () -> Unit) {
        store.requestLeaveMoodboardThen {
            if (state.activeMoodboardId != null) store.closeMoodboard()
            if (state.showPinterestExplore) store.closePinterestExplore()
            showSettingsScreen = false
            showSearchOverlay = false
            then()
        }
    }

    CharkleM3Theme(
        appearanceMode = state.appearanceMode,
        followSystemAccentOnControls = state.followSystemAccentOnControls,
        useWallpaperWorkspaceTint = state.useWallpaperWorkspaceTint
    ) {
        val c = LocalCharkleFluentColors.current
        val scheme = MaterialTheme.colorScheme
        val reduceMotion = LocalCharkleReduceMotion.current
        val (syncSummary, isSyncBusy, isSyncError) = remember(state.syncConfig, state.syncStatus, state.isSyncing) {
            resolveSyncSummary(state)
        }
        val enabledBackendCount = remember(state.syncConfig) {
            state.syncConfig.enabledBackends().size
        }
        val awaitingGoogleSignIn = remember(state.syncConfig, state.syncStatus) {
            state.syncConfig.hasOnlyUnauthenticatedGoogleBackends(state.syncStatus)
        }
        val syncDotColor = when {
            isSyncError -> c.danger
            state.syncStatus.pendingOpCount > 0 -> c.warning
            enabledBackendCount == 0 || awaitingGoogleSignIn -> scheme.outline
            else -> c.success
        }

        val navDestinations = remember(state.inboxCount) {
            listOf(
                M3NavDestination(PrimaryTab.Library.id, "素材库", "library"),
                M3NavDestination(PrimaryTab.Browse.id, "目录", "folder"),
                M3NavDestination(PrimaryTab.Inbox.id, "收件箱", "inbox", calmCount = state.inboxCount),
                M3NavDestination(PrimaryTab.Moodboards.id, "情绪板", "moodboard")
            )
        }

        val mainContent: @Composable (Modifier) -> Unit = { contentMod ->
            when (state.activeTab) {
                PrimaryTab.Library -> MasonryGalleryScreen(
                    state = state,
                    store = store,
                    onOpenAdvancedSearch = { showViewAndFilterSheet = true },
                    onOpenCapture = { showCaptureSheet = true },
                    onPasteLink = { pasteOnOpen = true; showCaptureSheet = true },
                    onOpenSync = {
                        if (enabledBackendCount > 0) showSyncStatusSheet = true else {
                            settingsInitialTab = "sync"
                            showSettingsScreen = true
                        }
                    },
                    onOpenAsset = { asset ->
                        val inLibrary = state.assets.any { it.id.equals(asset.id, ignoreCase = true) }
                        activeDetailContext = if (inLibrary) {
                            DetailContext(DetailSource.Library, asset.id, state.assets)
                        } else {
                            DetailContext(DetailSource.Custom, asset.id, listOf(asset))
                        }
                    },
                    onOpenVersionCompare = { asset, baseId, targetId ->
                        activeDetailContext = DetailContext(
                            source = DetailSource.Custom,
                            initialAssetId = asset.id,
                            fallbackAssets = listOf(asset),
                            initialDocumentMode = "diff",
                            initialCompareBaseId = baseId,
                            initialCompareTargetId = targetId
                        )
                    },
                    onBottomBarVisibilityChange = { visible ->
                        isPhoneBottomBarVisible = visible
                    },
                    isExpandedWidth = isMediumOrExpanded,
                    modifier = contentMod
                )
                PrimaryTab.Browse -> DirectoryBrowseScreen(
                    state = state,
                    store = store,
                    onSelectScope = { store.selectScope(it) },
                    onOpenPinterest = { store.openPinterestExplore() },
                    modifier = contentMod
                )
                PrimaryTab.Inbox -> {
                    val isInboxForegroundActive = state.activeTab == PrimaryTab.Inbox &&
                        activeDetailContext == null &&
                        !showSearchOverlay &&
                        !showSettingsScreen &&
                        state.activeMoodboardId == null &&
                        !state.showPinterestExplore &&
                        !showCaptureSheet &&
                        !showQuickJumpDialog
                    InboxTriageScreen(
                        state = state,
                        store = store,
                        onOpenAsset = { asset ->
                            activeDetailContext = DetailContext(DetailSource.Inbox, asset.id, state.inboxAssets)
                        },
                        onOpenCapture = { showCaptureSheet = true },
                        isExpandedWidth = isMediumOrExpanded,
                        isForegroundActive = isInboxForegroundActive,
                        modifier = contentMod
                    )
                }
                PrimaryTab.Moodboards -> MoodboardsScreen(
                    state = state,
                    store = store,
                    onOpenBoard = { boardId -> store.openMoodboard(boardId) },
                    isExpandedWidth = isMediumOrExpanded,
                    modifier = contentMod
                )
            }
        }

        val fullscreenVideoHost = remember { FullscreenVideoHostController() }

        CompositionLocalProvider(LocalFullscreenVideoHost provides fullscreenVideoHost) {
            val rootContext = LocalContext.current
            var isExternalDropHovering by remember { mutableStateOf(false) }
            val externalFileDropTarget = remember(rootContext, store, state.activeFolderIdForCapture) {
                object : DragAndDropTarget {
                    override fun onEntered(event: DragAndDropEvent) {
                        isExternalDropHovering = true
                    }

                    override fun onExited(event: DragAndDropEvent) {
                        isExternalDropHovering = false
                    }

                    override fun onEnded(event: DragAndDropEvent) {
                        isExternalDropHovering = false
                    }

                    override fun onDrop(event: DragAndDropEvent): Boolean {
                        isExternalDropHovering = false
                        val androidEvent = event.toAndroidDragEvent()
                        val clipData = androidEvent.clipData ?: return false
                        val fileUris = mutableListOf<Uri>()
                        val treeUris = mutableListOf<Uri>()
                        for (idx in 0 until clipData.itemCount) {
                            val uri = clipData.getItemAt(idx)?.uri ?: continue
                            if (DocumentsContract.isTreeUri(uri) &&
                                !DocumentsContract.isDocumentUri(rootContext, uri)
                            ) {
                                treeUris.add(uri)
                            } else {
                                fileUris.add(uri)
                            }
                        }
                        if (fileUris.isEmpty() && treeUris.isEmpty()) return false
                        val hostActivity = rootContext.findHostActivity()
                        val dropPerms = runCatching {
                            hostActivity?.requestDragAndDropPermissions(androidEvent)
                        }.getOrNull()
                        store.requestLocalFileImport(
                            uris = fileUris,
                            treeUris = treeUris,
                            targetFolderId = state.activeFolderIdForCapture,
                            onReleasePermissions = { runCatching { dropPerms?.release() } },
                        )
                        return true
                    }
                }
            }

            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(scheme.background)
                    .then(
                        Modifier.dragAndDropTarget(
                            shouldStartDragAndDrop = { startEvent ->
                                val desc = startEvent.toAndroidDragEvent().clipDescription
                                desc != null && (0 until desc.mimeTypeCount).any { i ->
                                    val mt = desc.getMimeType(i)
                                    mt != "text/plain" && mt != "text/html"
                                }
                            },
                            target = externalFileDropTarget
                        )
                    )
                    .then(
                        if (isExternalDropHovering) {
                            Modifier.border(2.dp, scheme.primary)
                        } else {
                            Modifier
                        }
                    )
            ) {
            if (isMediumOrExpanded) {
                // =============================================================
                // TABLET & FOLDABLE: Material 3 Adaptive Rail / Sidebar + Supporting Inspector Pane
                // =============================================================
                Row(modifier = Modifier.fillMaxSize()) {
                    if (isExpandedSidebar) {
                        DirectoryDrawerContent(
                            state = state,
                            store = store,
                            onSelectScope = { store.selectScope(it) },
                            onSelectTab = { store.selectTab(it) },
                            onOpenBoard = { store.openMoodboard(it) },
                            onOpenPinterest = { store.openPinterestExplore() },
                            onOpenCapture = { showCaptureSheet = true },
                            onOpenSettings = {
                                settingsInitialTab = "general"
                                showSettingsScreen = true
                            },
                            onOpenSyncStatus = { showSyncStatusSheet = true },
                            syncDotColor = syncDotColor,
                            isSyncing = isSyncBusy,
                            isCollapsed = state.isSidebarCollapsed,
                            onToggleCollapse = { store.toggleSidebarCollapsed() },
                            modifier = Modifier
                                .then(
                                    if (state.isSidebarCollapsed) Modifier.width(80.dp) else Modifier.width(268.dp)
                                )
                                .fillMaxHeight()
                                .statusBarsPadding()
                        )
                    } else {
                        M3AdaptiveNavigationRail(
                            destinations = navDestinations,
                            activeId = state.activeTab.id,
                            onSelect = { id ->
                                PrimaryTab.entries.firstOrNull { it.id == id }?.let { store.selectTab(it) }
                            },
                            onClickCapture = { showCaptureSheet = true },
                            onOpenPinterest = { store.openPinterestExplore() },
                            onOpenSyncStatus = { showSyncStatusSheet = true },
                            onOpenSettings = {
                                settingsInitialTab = "general"
                                showSettingsScreen = true
                            },
                            syncDotColor = syncDotColor,
                            isSyncing = isSyncBusy,
                            modifier = Modifier
                                .fillMaxHeight()
                                .statusBarsPadding()
                        )
                    }

                    Column(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxHeight()
                            .background(scheme.background)
                    ) {
                        M3AdaptiveTopBar(
                            state = state,
                            store = store,
                            isMediumOrExpanded = true,
                            syncDotColor = syncDotColor,
                            isSyncing = isSyncBusy,
                            syncSummary = syncSummary,
                            onOpenSearch = { showSearchOverlay = true },
                            onOpenFilterAndView = { showViewAndFilterSheet = true },
                            onOpenSyncStatus = { showSyncStatusSheet = true },
                            onOpenSettings = {
                                settingsInitialTab = "general"
                                showSettingsScreen = true
                            }
                        )

                        Row(
                            modifier = Modifier
                                .weight(1f)
                                .fillMaxWidth()
                        ) {
                            Box(
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxHeight()
                            ) {
                                mainContent(Modifier.fillMaxSize())

                                if (state.isMultiSelectMode) {
                                    M3MultiSelectConnectedToolbar(
                                        state = state,
                                        store = store,
                                        onRequestBatchShare = {
                                            store.shareAssets(
                                                hostContext = rootContext,
                                                assetIds = state.selectedAssetIds.toList(),
                                                exactVersion = false,
                                                exitMultiSelectOnSuccess = false
                                            )
                                        },
                                        onRequestBatchMove = { showBatchMoveSheet = true },
                                        onRequestBatchTag = { showBatchTagDialog = true },
                                        onRequestPermanentDelete = { showBatchPermanentDeleteConfirm = true },
                                        modifier = Modifier
                                            .align(Alignment.BottomCenter)
                                            .navigationBarsPadding()
                                            .padding(horizontal = 16.dp, vertical = 14.dp)
                                    )
                                }
                            }

                            val selectedAssets = remember(state.assets, state.selectedAssetIds) {
                                if (state.selectedAssetIds.isEmpty()) emptyList()
                                else state.assets.filter { it.id in state.selectedAssetIds }
                            }
                            val inspectedAsset = when {
                                state.isMultiSelectMode && selectedAssets.size == 1 -> selectedAssets.first()
                                else -> state.assets.firstOrNull { it.id == state.inspectedAssetId }
                                    ?: state.assets.firstOrNull()
                            }
                            val showSupportingInspector = state.isTabletInspectorVisible &&
                                state.activeTab == PrimaryTab.Library &&
                                (inspectedAsset != null || (state.isMultiSelectMode && selectedAssets.isNotEmpty()))

                            if (showSupportingInspector) {
                                Surface(
                                    shape = RoundedCornerShape(topStart = 20.dp),
                                    color = if (c.isDark) scheme.surfaceContainerLow else scheme.surfaceContainerLowest,
                                    modifier = Modifier
                                        .width(320.dp)
                                        .fillMaxHeight()
                                        .border(
                                            0.75.dp,
                                            scheme.outlineVariant,
                                            RoundedCornerShape(topStart = 20.dp)
                                        )
                                ) {
                                    if (state.isMultiSelectMode && selectedAssets.size > 1) {
                                        M3MultiSelectSupportingPane(
                                            selectedAssets = selectedAssets,
                                            isTrashScope = state.scope == LibraryScope.Trash,
                                            onShareSelected = {
                                                store.shareAssets(
                                                    hostContext = rootContext,
                                                    assetIds = state.selectedAssetIds.toList(),
                                                    exactVersion = false,
                                                    exitMultiSelectOnSuccess = false
                                                )
                                            },
                                            onMoveToFolder = { showBatchMoveSheet = true },
                                            onAddTag = { showBatchTagDialog = true },
                                            onMergeVersionStack = {
                                                store.createVersionStack(selectedAssets.map { it.id })
                                            },
                                            onTrashOrRestore = {
                                                val ids = state.selectedAssetIds.toList()
                                                if (state.scope == LibraryScope.Trash) {
                                                    store.restoreAssets(ids)
                                                } else {
                                                    store.trashAssets(ids)
                                                }
                                            },
                                            onExitMultiSelect = { store.toggleMultiSelect(false) }
                                        )
                                    } else if (inspectedAsset != null) {
                                        AssetInspectorPanel(
                                            asset = inspectedAsset,
                                            activeTab = sharedInspectorTab,
                                            onSelectTab = { sharedInspectorTab = it },
                                            store = store,
                                            onFilterByColor = { store.setColorFilter(it) },
                                            onSelectSimilar = { targetAsset ->
                                                store.selectInspectedAsset(targetAsset.id)
                                                openAssetFromSearchOrExternal(targetAsset)
                                            },
                                            onSelectVersion = { picked ->
                                                activeDetailContext = DetailContext(
                                                    source = DetailSource.Custom,
                                                    initialAssetId = picked.id,
                                                    fallbackAssets = listOf(picked)
                                                )
                                            },
                                            onCompareVersionPair = { baseId, targetId ->
                                                activeDetailContext = DetailContext(
                                                    source = DetailSource.Custom,
                                                    initialAssetId = inspectedAsset.id,
                                                    fallbackAssets = listOf(inspectedAsset),
                                                    initialDocumentMode = "diff",
                                                    initialCompareBaseId = baseId,
                                                    initialCompareTargetId = targetId
                                                )
                                            },
                                            onShareAsset = { target ->
                                                store.shareAsset(
                                                    hostContext = rootContext,
                                                    asset = target,
                                                    exactVersion = true
                                                )
                                            }
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                // =============================================================
                // PHONE (< 600dp): Edge-to-Edge M3 Stage + Contextual TopBar + Thumb-Zone Floating Bar + FAB
                // =============================================================
                Box(modifier = Modifier.fillMaxSize()) {
                    Column(modifier = Modifier.fillMaxSize()) {
                        M3AdaptiveTopBar(
                            state = state,
                            store = store,
                            isMediumOrExpanded = false,
                            syncDotColor = syncDotColor,
                            isSyncing = isSyncBusy,
                            syncSummary = null,
                            onOpenSearch = { showSearchOverlay = true },
                            onOpenFilterAndView = { showViewAndFilterSheet = true },
                            onOpenSyncStatus = { showSyncStatusSheet = true },
                            onOpenSettings = {
                                settingsInitialTab = "general"
                                showSettingsScreen = true
                            }
                        )

                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .fillMaxWidth()
                        ) {
                            mainContent(Modifier.fillMaxSize())
                        }
                    }

                    if (state.isMultiSelectMode) {
                        M3MultiSelectConnectedToolbar(
                            state = state,
                            store = store,
                            onRequestBatchShare = {
                                store.shareAssets(
                                    hostContext = rootContext,
                                    assetIds = state.selectedAssetIds.toList(),
                                    exactVersion = false,
                                    exitMultiSelectOnSuccess = false
                                )
                            },
                            onRequestBatchMove = { showBatchMoveSheet = true },
                            onRequestBatchTag = { showBatchTagDialog = true },
                            onRequestPermanentDelete = { showBatchPermanentDeleteConfirm = true },
                            modifier = Modifier
                                .align(Alignment.BottomCenter)
                                .navigationBarsPadding()
                                .padding(horizontal = 14.dp, vertical = 12.dp)
                        )
                    } else {
                        M3FloatingNavigationBar(
                            destinations = navDestinations,
                            activeId = state.activeTab.id,
                            onSelect = { id ->
                                PrimaryTab.entries.firstOrNull { it.id == id }?.let { store.selectTab(it) }
                            },
                            onReselectActive = { id ->
                                if (id == PrimaryTab.Library.id) {
                                    showViewAndFilterSheet = true
                                }
                            },
                            onClickCapture = { showCaptureSheet = true },
                            visible = isPhoneBottomBarVisible || state.activeTab != PrimaryTab.Library,
                            modifier = Modifier.align(Alignment.BottomCenter)
                        )
                    }
                }
            }

            // =============================================================
            // FULL-SCREEN NATIVE ROUTES (Predictive Back / BackHandler aware)
            // =============================================================

            // 1. Unified Native M3 Full-Screen Search & Visual Filter View
            AnimatedVisibility(
                visible = showSearchOverlay,
                enter = fadeIn(FluentMotion.fastSpec(reduceMotion)),
                exit = fadeOut(FluentMotion.exitSpec(reduceMotion))
            ) {
                BackHandler { showSearchOverlay = false }
                Surface(
                    color = scheme.background,
                    modifier = Modifier.fillMaxSize()
                ) {
                    SearchAndFilterSheetContent(
                        state = state,
                        store = store,
                        isFullScreenSearch = true,
                        onJumpToFolder = { fid ->
                            leaveWorkspaces { store.selectScope(LibraryScope.Folder(fid)) }
                        },
                        onJumpToTag = { tag ->
                            leaveWorkspaces { store.selectScope(LibraryScope.Tag(tag)) }
                        },
                        onOpenBoard = { boardId ->
                            leaveWorkspaces { store.openMoodboard(boardId) }
                        },
                        onOpenAsset = { asset ->
                            showSearchOverlay = false
                            openAssetFromSearchOrExternal(asset)
                        },
                        onOpenPinterest = {
                            showSearchOverlay = false
                            store.openPinterestExplore()
                        },
                        onDone = { showSearchOverlay = false }
                    )
                }
            }

            // 2. Full-Screen Native Android Settings & Multi-Backend Sync Page
            AnimatedVisibility(
                visible = showSettingsScreen,
                enter = slideInVertically(FluentMotion.normalSpec(reduceMotion)) { it / 10 } +
                    fadeIn(FluentMotion.fastSpec(reduceMotion)),
                exit = slideOutVertically(FluentMotion.exitSpec(reduceMotion)) { it / 12 } +
                    fadeOut(FluentMotion.exitSpec(reduceMotion))
            ) {
                Surface(
                    color = scheme.background,
                    modifier = Modifier.fillMaxSize()
                ) {
                    SettingsSheetContent(
                        state = state,
                        store = store,
                        isExpandedWidth = isMediumOrExpanded,
                        initialTab = settingsInitialTab,
                        onDone = { showSettingsScreen = false }
                    )
                }
            }

            // 3. Full-Screen Interactive Moodboard Studio
            state.activeMoodboardId?.let { activeBoardId ->
                MoodboardStudioScreen(
                    boardId = activeBoardId,
                    state = state,
                    store = store,
                    onClose = { store.closeMoodboard() },
                    onOpenAsset = openAssetFromSearchOrExternal,
                    onRevealAssetInLibrary = { assetId ->
                        store.revealAssetFromMoodboard(assetId, activeBoardId)
                    }
                )
            }

            // 4. Full-Screen Pinterest Infinite 2D Spatial Explorer
            if (state.showPinterestExplore) {
                PinterestExploreScreen(
                    state = state,
                    store = store,
                    onClose = { store.closePinterestExplore() }
                )
            }

            // 5. Full-Screen Immersive Asset Viewer & Inspector
            activeDetailContext?.let { detailCtx ->
                val liveById = remember(state.assets, state.inboxAssets, customHydratedMap) {
                    buildMap(state.assets.size + state.inboxAssets.size + customHydratedMap.size) {
                        customHydratedMap.forEach { (k, v) -> put(k, v) }
                        state.inboxAssets.forEach { put(it.id, it) }
                        state.assets.forEach { put(it.id, it) }
                    }
                }
                val liveAssets = remember(detailCtx, state.assets, state.inboxAssets, liveById, state.isLoading) {
                    when (detailCtx.source) {
                        DetailSource.Library -> {
                            if (state.assets.isEmpty() && state.isLoading) detailCtx.fallbackAssets else state.assets
                        }
                        DetailSource.Inbox -> state.inboxAssets
                        DetailSource.Custom -> {
                            detailCtx.fallbackAssets.mapNotNull { orig ->
                                val fresh = liveById[orig.id] ?: orig
                                if (!orig.isTrashed && fresh.isTrashed) null else fresh
                            }
                        }
                    }
                }

                key(detailCtx.source, detailCtx.initialAssetId) {
                    AssetDetailScreen(
                        assets = liveAssets,
                        initialAssetId = detailCtx.initialAssetId,
                        state = state,
                        store = store,
                        onDismiss = { activeDetailContext = null },
                        onFilterByColor = { hex ->
                            leaveWorkspaces {
                                store.selectTab(PrimaryTab.Library)
                                store.setColorFilter(hex)
                            }
                        },
                        inspectorTab = sharedInspectorTab,
                        onSelectInspectorTab = { sharedInspectorTab = it },
                        onOpenExternalAsset = openAssetFromSearchOrExternal,
                        initialDocumentMode = detailCtx.initialDocumentMode,
                        initialCompareBaseId = detailCtx.initialCompareBaseId,
                        initialCompareTargetId = detailCtx.initialCompareTargetId
                    )
                }
            }

            // Non-blocking Post-Import Smart Version Candidate Prompt
            val pendingCandidate = state.pendingVersionCandidate
            if (pendingCandidate != null && activeDetailContext == null) {
                Surface(
                    shape = M3Radii.LargeShape,
                    color = scheme.surfaceContainerHigh,
                    shadowElevation = 8.dp,
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .navigationBarsPadding()
                        .padding(
                            start = 16.dp,
                            end = 16.dp,
                            bottom = if (isMediumOrExpanded) 18.dp else 94.dp
                        )
                        .border(0.75.dp, scheme.outlineVariant, M3Radii.LargeShape)
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                text = "归入《${pendingCandidate.candidate.targetTitle}》历史版本？",
                                style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
                                color = scheme.onSurface,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            Text(
                                text = "检测到同源文档，可作为 v${pendingCandidate.candidate.nextVersionNumber} 归入版本栈",
                                style = MaterialTheme.typography.bodySmall,
                                color = scheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        FluentButton(
                            onClick = { store.dismissPendingVersionCandidate() },
                            variant = FluentButtonVariant.Subtle,
                            size = FluentButtonSize.Sm
                        ) {
                            Text("保留独立", style = MaterialTheme.typography.labelSmall)
                        }
                        FluentButton(
                            onClick = { store.acceptPendingVersionCandidate(pinAsPrimary = true) },
                            variant = FluentButtonVariant.Accent,
                            size = FluentButtonSize.Sm
                        ) {
                            Text("归入版本", style = MaterialTheme.typography.labelSmall)
                        }
                    }
                }
            }

            // M3 Expressive Floating Download Activity Overlay (shell-level; Detail mounts its own)
            if (activeDetailContext == null && !fullscreenVideoHost.isFullscreenActive) {
                val targetDownloadBottomPadding = when {
                    !isMediumOrExpanded && state.isMultiSelectMode -> 82.dp
                    !isMediumOrExpanded && (isPhoneBottomBarVisible || state.activeTab != PrimaryTab.Library) -> 96.dp
                    !isMediumOrExpanded -> 16.dp
                    state.isMultiSelectMode -> 82.dp
                    else -> 18.dp
                }
                val animatedDownloadBottomPadding by animateDpAsState(
                    targetValue = targetDownloadBottomPadding,
                    animationSpec = FluentMotion.fastSpec(reduceMotion),
                    label = "shellDownloadActivityBottomClearance"
                )
                OriginalDownloadActivityOverlay(
                    batches = state.downloadBatches,
                    onCancelBatch = { store.cancelOriginalDownloadBatch(it) },
                    onDismissBatch = { store.dismissOriginalDownloadBatch(it) },
                    onRetryFailed = { store.retryFailedOriginalDownloadBatch(it) },
                    onSelectFailedInGallery = { failedIds ->
                        leaveWorkspaces { store.selectFailedAssetsInGallery(failedIds) }
                    },
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .navigationBarsPadding()
                        .imePadding()
                        .padding(start = 16.dp, end = 16.dp, bottom = animatedDownloadBottomPadding)
                )
            }

            // 6. Root-Level Fullscreen Immersive Video Overlay (same Window, 0ms ExoPlayer handoff)
            FullscreenVideoHostOverlay(host = fullscreenVideoHost)

            // Topmost M3 Expressive Snackbar
            val hasFullScreenOverlay = fullscreenVideoHost.isFullscreenActive ||
                activeDetailContext != null ||
                state.activeMoodboardId != null ||
                state.showPinterestExplore ||
                showSettingsScreen ||
                showSearchOverlay

            AnimatedVisibility(
                visible = state.toast != null,
                enter = fadeIn(FluentMotion.fastSpec(reduceMotion)) +
                    slideInVertically(FluentMotion.fastSpec(reduceMotion)) { if (hasFullScreenOverlay) -it / 3 else it / 3 },
                exit = fadeOut(FluentMotion.exitSpec(reduceMotion)) +
                    slideOutVertically(FluentMotion.exitSpec(reduceMotion)) { if (hasFullScreenOverlay) -it / 3 else it / 3 },
                modifier = Modifier
                    .align(
                        when {
                            hasFullScreenOverlay -> Alignment.TopCenter
                            isMediumOrExpanded -> Alignment.BottomEnd
                            else -> Alignment.BottomCenter
                        }
                    )
                    .then(
                        if (hasFullScreenOverlay) {
                            Modifier
                                .statusBarsPadding()
                                .padding(top = 64.dp, start = 16.dp, end = 16.dp)
                        } else if (isMediumOrExpanded) {
                            Modifier
                                .navigationBarsPadding()
                                .imePadding()
                                .padding(end = 20.dp, bottom = 24.dp, start = 20.dp)
                        } else {
                            Modifier
                                .navigationBarsPadding()
                                .imePadding()
                                .padding(horizontal = 16.dp, vertical = 86.dp)
                        }
                    )
            ) {
                state.toast?.let { toast ->
                    FluentInfoBarToast(
                        message = toast.message,
                        tone = toast.tone,
                        actionLabel = toast.actionLabel,
                        onAction = toast.onAction,
                        onDismiss = { store.dismissToast() }
                    )
                }
            }

            // Optional Quick Jump Command Dialog (for hardware keyboard shortcut parity)
            if (showQuickJumpDialog) {
                QuickJumpDialog(
                    state = state,
                    store = store,
                    onJumpToFolder = { fid ->
                        leaveWorkspaces { store.selectScope(LibraryScope.Folder(fid)) }
                    },
                    onJumpToTag = { tag ->
                        leaveWorkspaces { store.selectScope(LibraryScope.Tag(tag)) }
                    },
                    onOpenAsset = openAssetFromSearchOrExternal,
                    onOpenBoard = { boardId -> store.openMoodboard(boardId) },
                    onOpenPinterest = { store.openPinterestExplore() },
                    onDismiss = { showQuickJumpDialog = false }
                )
            }

            // =============================================================
            // MATERIAL 3 MODAL BOTTOM SHEETS (`28dp` ExtraLarge Top Corners)
            // =============================================================

            if (showViewAndFilterSheet) {
                ModalBottomSheet(
                    onDismissRequest = { showViewAndFilterSheet = false },
                    shape = M3Radii.SheetTopShape,
                    containerColor = scheme.surfaceContainerLow,
                    dragHandle = { FluentSheetDragHandle() }
                ) {
                    SearchAndFilterSheetContent(
                        state = state,
                        store = store,
                        isFullScreenSearch = false,
                        onJumpToFolder = { fid ->
                            showViewAndFilterSheet = false
                            store.selectScope(LibraryScope.Folder(fid))
                        },
                        onJumpToTag = { tag ->
                            showViewAndFilterSheet = false
                            store.selectScope(LibraryScope.Tag(tag))
                        },
                        onOpenBoard = { boardId ->
                            showViewAndFilterSheet = false
                            store.openMoodboard(boardId)
                        },
                        onOpenAsset = { asset ->
                            showViewAndFilterSheet = false
                            openAssetFromSearchOrExternal(asset)
                        },
                        onOpenPinterest = {
                            showViewAndFilterSheet = false
                            store.openPinterestExplore()
                        },
                        onOpenFullBrowseTab = {
                            showViewAndFilterSheet = false
                            store.selectTab(PrimaryTab.Browse)
                        },
                        onDone = { showViewAndFilterSheet = false }
                    )
                }
            }

            if (showCaptureSheet) {
                ModalBottomSheet(
                    onDismissRequest = { showCaptureSheet = false },
                    shape = M3Radii.SheetTopShape,
                    containerColor = scheme.surfaceContainerLow,
                    dragHandle = { FluentSheetDragHandle() }
                ) {
                    CaptureSheetContent(
                        pasteOnOpen = pasteOnOpen,
                        onPasteConsumed = { pasteOnOpen = false },
                        state = state,
                        store = store,
                        onDone = { showCaptureSheet = false }
                    )
                }
            }

            if (showSyncStatusSheet) {
                ModalBottomSheet(
                    onDismissRequest = { showSyncStatusSheet = false },
                    shape = M3Radii.SheetTopShape,
                    containerColor = scheme.surfaceContainerLow,
                    dragHandle = { FluentSheetDragHandle() }
                ) {
                    M3SyncStatusSheetContent(
                        state = state,
                        syncSummary = syncSummary,
                        isBusy = isSyncBusy,
                        isError = isSyncError,
                        onSyncNow = { store.syncNow() },
                        onOpenSyncSettings = {
                            showSyncStatusSheet = false
                            settingsInitialTab = "sync"
                            showSettingsScreen = true
                        }
                    )
                }
            }

            if (showBatchMoveSheet) {
                val targetIds = state.selectedAssetIds.toList()
                ModalBottomSheet(
                    onDismissRequest = { showBatchMoveSheet = false },
                    shape = M3Radii.SheetTopShape,
                    containerColor = scheme.surfaceContainerLow,
                    dragHandle = { FluentSheetDragHandle() }
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .verticalScroll(rememberScrollState())
                            .navigationBarsPadding()
                            .padding(horizontal = 18.dp)
                            .padding(bottom = 24.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        Text(
                            text = "移动已选的 ${targetIds.size} 项素材",
                            style = MaterialTheme.typography.titleMedium,
                            color = scheme.onSurface
                        )
                        val rows = listOf<Triple<String?, String, String?>>(Triple(null, "收件箱", null)) +
                            state.folders.map { Triple(it.id, it.name, it.colorHex) }
                        FluentSectionCard {
                            rows.forEachIndexed { idx, (fid, name, colorHex) ->
                                if (idx > 0) FluentCardDivider()
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable {
                                            store.moveAssetsToFolder(targetIds, fid, name)
                                            showBatchMoveSheet = false
                                        }
                                        .padding(horizontal = 16.dp, vertical = 14.dp)
                                ) {
                                    CharkleDuotoneIcon(
                                        name = if (fid == null) "inbox" else "folder",
                                        contentDescription = null,
                                        customHex = colorHex,
                                        modifier = Modifier.size(20.dp)
                                    )
                                    Text(
                                        text = name,
                                        style = MaterialTheme.typography.bodyLarge,
                                        color = scheme.onSurface,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                        modifier = Modifier.weight(1f)
                                    )
                                }
                            }
                        }
                    }
                }
            }

            if (showBatchTagDialog) {
                var batchTagDraft by remember { mutableStateOf("") }
                val targetIds = state.selectedAssetIds.toList()
                FluentDialogShell(
                    title = "批量添加标签",
                    subtitle = "为已选的 ${targetIds.size} 项素材统一添加标签",
                    onDismissRequest = { showBatchTagDialog = false },
                    dismissButton = {
                        FluentButton(
                            onClick = { showBatchTagDialog = false },
                            variant = FluentButtonVariant.Subtle,
                            size = FluentButtonSize.Sm
                        ) { Text("取消", style = MaterialTheme.typography.labelLarge) }
                    },
                    confirmButton = {
                        FluentButton(
                            onClick = {
                                store.addTagToAssets(targetIds, batchTagDraft)
                                showBatchTagDialog = false
                            },
                            enabled = batchTagDraft.trim().removePrefix("#").isNotBlank(),
                            variant = FluentButtonVariant.Accent,
                            size = FluentButtonSize.Sm
                        ) { Text("添加", style = MaterialTheme.typography.labelLarge) }
                    }
                ) {
                    FluentTextField(
                        value = batchTagDraft,
                        onValueChange = { batchTagDraft = it },
                        placeholder = "输入标签名称，例如 极简海报",
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                        keyboardActions = KeyboardActions(
                            onDone = {
                                if (batchTagDraft.trim().removePrefix("#").isNotBlank()) {
                                    store.addTagToAssets(targetIds, batchTagDraft)
                                    showBatchTagDialog = false
                                }
                            }
                        )
                    )
                }
            }

            val pendingTitleRename = state.pendingTitleFileRename
            if (pendingTitleRename != null) {
                FluentDialogShell(
                    title = "把文件也改名为「${pendingTitleRename.fileName}」？",
                    onDismissRequest = { store.dismissTitleFileRename() },
                    dismissButton = {
                        FluentButton(
                            onClick = { store.dismissTitleFileRename() },
                            variant = FluentButtonVariant.Subtle,
                            size = FluentButtonSize.Sm
                        ) { Text("保持原文件名", style = MaterialTheme.typography.labelLarge) }
                    },
                    confirmButton = {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            FluentButton(
                                onClick = {
                                    store.confirmTitleFileRename(
                                        rename = pendingTitleRename,
                                        rememberAlways = true
                                    )
                                },
                                variant = FluentButtonVariant.Standard,
                                size = FluentButtonSize.Sm
                            ) { Text("总是重命名", style = MaterialTheme.typography.labelLarge) }
                            FluentButton(
                                onClick = {
                                    store.confirmTitleFileRename(
                                        rename = pendingTitleRename,
                                        rememberAlways = false
                                    )
                                },
                                variant = FluentButtonVariant.Accent,
                                size = FluentButtonSize.Sm
                            ) { Text("重命名文件", style = MaterialTheme.typography.labelLarge) }
                        }
                    }
                ) {
                    Text(
                        text = "同步更新本地原文件和同步目录中的文件名；若保持原名，仅保留已保存的素材标题。",
                        style = MaterialTheme.typography.bodyMedium,
                        color = scheme.onSurfaceVariant
                    )
                }
            }

            val pendingImportPrompt = state.pendingLocalImportPrompt
            if (pendingImportPrompt != null) {
                FluentDialogShell(
                    title = "要复制还是移动这 ${pendingImportPrompt.itemCount} 项？",
                    onDismissRequest = { store.cancelLocalFileImportPrompt(pendingImportPrompt.requestId) },
                    dismissButton = {
                        FluentButton(
                            onClick = { store.cancelLocalFileImportPrompt(pendingImportPrompt.requestId) },
                            variant = FluentButtonVariant.Subtle,
                            size = FluentButtonSize.Sm
                        ) { Text("取消", style = MaterialTheme.typography.labelLarge) }
                    },
                    confirmButton = {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            FluentButton(
                                onClick = {
                                    store.confirmLocalFileImportPrompt(
                                        requestId = pendingImportPrompt.requestId,
                                        moveAfterIngest = false
                                    )
                                },
                                variant = FluentButtonVariant.Standard,
                                size = FluentButtonSize.Sm
                            ) { Text("复制", style = MaterialTheme.typography.labelLarge) }
                            FluentButton(
                                onClick = {
                                    store.confirmLocalFileImportPrompt(
                                        requestId = pendingImportPrompt.requestId,
                                        moveAfterIngest = true
                                    )
                                },
                                variant = FluentButtonVariant.Accent,
                                size = FluentButtonSize.Sm
                            ) { Text("移动", style = MaterialTheme.typography.labelLarge) }
                        }
                    }
                ) {
                    Text(
                        text = "移动会在导入成功并核对一致后，把支持回收的原文件移到回收站。",
                        style = MaterialTheme.typography.bodyMedium,
                        color = scheme.onSurfaceVariant
                    )
                }
            }

            if (showBatchPermanentDeleteConfirm && state.visibleTrashIds.isNotEmpty()) {
                val targetIds = state.visibleTrashIds.filter { it in state.selectedAssetIds }
                FluentDialogShell(
                    title = "彻底删除所选素材",
                    subtitle = "确定从素材库和云同步记录中永久删除已选的 ${targetIds.size} 项素材吗？此操作无法撤销。",
                    onDismissRequest = { showBatchPermanentDeleteConfirm = false },
                    dismissButton = {
                        FluentButton(
                            onClick = { showBatchPermanentDeleteConfirm = false },
                            variant = FluentButtonVariant.Subtle,
                            size = FluentButtonSize.Sm
                        ) { Text("取消", style = MaterialTheme.typography.labelLarge) }
                    },
                    confirmButton = {
                        FluentButton(
                            onClick = {
                                store.permanentlyDeleteAssets(targetIds)
                                store.toggleMultiSelect(false)
                                showBatchPermanentDeleteConfirm = false
                            },
                            variant = FluentButtonVariant.Danger,
                            size = FluentButtonSize.Sm
                        ) { Text("彻底删除", style = MaterialTheme.typography.labelLarge) }
                    }
                ) {}
            }
            }
        }
    }
}

/**
 * Native Android Material 3 Top App Bar:
 * - Morphs seamlessly into a Contextual Multi-Select TopAppBar when `state.isMultiSelectMode` is true
 * - Displays the Charkle App Icon at the top-left on the Library tab (tapping returns to All Items when in a sub-scope),
 *   and consolidates Browse Scope + View & Filter controls into the top-right `Tune` button alongside Search, Sync, and Settings
 */
@Composable
private fun M3AdaptiveTopBar(
    state: CharkleUiState,
    store: CharkleAppStore,
    isMediumOrExpanded: Boolean,
    syncDotColor: Color,
    isSyncing: Boolean,
    syncSummary: String?,
    onOpenSearch: () -> Unit,
    onOpenFilterAndView: () -> Unit,
    onOpenSyncStatus: () -> Unit,
    onOpenSettings: () -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    val activeFilterCount = remember(state.scope, state.criteria) {
        countActiveViewAndFilterBadges(state.scope, state.criteria)
    }

    AnimatedContent(
        targetState = state.isMultiSelectMode,
        transitionSpec = { fadeIn() togetherWith fadeOut() },
        label = "m3TopBarMode"
    ) { inMultiSelect ->
        if (inMultiSelect) {
            // Contextual Selection TopAppBar
            Surface(
                color = scheme.secondaryContainer,
                contentColor = scheme.onSecondaryContainer,
                modifier = Modifier.fillMaxWidth()
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .statusBarsPadding()
                        .height(58.dp)
                        .padding(horizontal = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    IconButton(onClick = { store.toggleMultiSelect(false) }) {
                        Icon(
                            imageVector = Icons.Rounded.Close,
                            contentDescription = "退出多选"
                        )
                    }
                    Text(
                        text = "已选 ${state.selectedAssetIds.size} 项",
                        style = MaterialTheme.typography.titleMedium,
                        color = scheme.onSecondaryContainer,
                        modifier = Modifier.weight(1f)
                    )
                    TextButton(onClick = { store.selectAllVisibleAssets() }) {
                        Icon(
                            imageVector = Icons.Rounded.SelectAll,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp)
                        )
                        Spacer(Modifier.width(6.dp))
                        Text(
                            text = if (state.selectedAssetIds.size == state.assets.size && state.assets.isNotEmpty()) {
                                "取消全选"
                            } else {
                                "全选"
                            },
                            style = MaterialTheme.typography.labelLarge
                        )
                    }
                }
            }
        } else {
            // Normal Native M3 Top App Bar
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(scheme.background)
                    .statusBarsPadding()
                    .height(58.dp)
                    .padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                when (state.activeTab) {
                    PrimaryTab.Library -> {
                        val inSubScope = state.scope != LibraryScope.AllItems
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(38.dp)
                                .clip(RoundedCornerShape(10.dp))
                                .then(
                                    if (inSubScope) {
                                        Modifier.clickable(
                                            role = Role.Button,
                                            onClickLabel = "返回全部素材",
                                            onClick = { store.selectScope(LibraryScope.AllItems) }
                                        )
                                    } else {
                                        Modifier
                                    }
                                )
                        ) {
                            FluentBrandMark(
                                size = 30.dp,
                                contentDescription = if (inSubScope) "Charkle，返回全部素材" else "Charkle"
                            )
                        }
                    }

                    PrimaryTab.Browse -> {
                        Text(
                            text = "目录与分类",
                            style = MaterialTheme.typography.headlineSmall,
                            color = scheme.onSurface,
                            modifier = Modifier.padding(start = 4.dp)
                        )
                    }

                    PrimaryTab.Inbox -> {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            modifier = Modifier.padding(start = 4.dp)
                        ) {
                            Text(
                                text = "收件箱",
                                style = MaterialTheme.typography.headlineSmall,
                                color = scheme.onSurface
                            )
                            if (state.inboxAssets.isNotEmpty()) {
                                Surface(
                                    shape = CircleShape,
                                    color = scheme.secondaryContainer
                                ) {
                                    Text(
                                        text = "${state.inboxAssets.size}",
                                        style = MaterialTheme.typography.labelMedium,
                                        color = scheme.onSecondaryContainer,
                                        modifier = Modifier.padding(horizontal = 9.dp, vertical = 3.dp)
                                    )
                                }
                            }
                        }
                    }

                    PrimaryTab.Moodboards -> {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            modifier = Modifier.padding(start = 4.dp)
                        ) {
                            Text(
                                text = "情绪板",
                                style = MaterialTheme.typography.headlineSmall,
                                color = scheme.onSurface
                            )
                            if (state.boards.isNotEmpty()) {
                                Surface(
                                    shape = CircleShape,
                                    color = scheme.secondaryContainer
                                ) {
                                    Text(
                                        text = "${state.boards.size}",
                                        style = MaterialTheme.typography.labelMedium,
                                        color = scheme.onSecondaryContainer,
                                        modifier = Modifier.padding(horizontal = 9.dp, vertical = 3.dp)
                                    )
                                }
                            }
                        }
                    }
                }

                Spacer(Modifier.weight(1f))

                // Tablet wide search pill vs Phone crisp search icon button
                if (isMediumOrExpanded) {
                    Surface(
                        onClick = onOpenSearch,
                        shape = CircleShape,
                        color = scheme.surfaceContainerHigh,
                        modifier = Modifier
                            .width(240.dp)
                            .height(38.dp)
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            modifier = Modifier.padding(horizontal = 14.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Search,
                                contentDescription = null,
                                tint = scheme.onSurfaceVariant,
                                modifier = Modifier.size(18.dp)
                            )
                            Text(
                                text = state.criteria.searchQuery.ifBlank { "搜索、色板或快跳…" },
                                style = MaterialTheme.typography.bodyMedium,
                                color = if (state.criteria.searchQuery.isBlank()) {
                                    scheme.onSurfaceVariant
                                } else {
                                    scheme.onSurface
                                },
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f)
                            )
                        }
                    }
                } else {
                    IconButton(onClick = onOpenSearch) {
                        Icon(
                            imageVector = Icons.Rounded.Search,
                            contentDescription = "全局搜索与快速跳转",
                            tint = if (state.criteria.searchQuery.isNotBlank()) scheme.primary else scheme.onSurface
                        )
                    }
                }

                if (state.activeTab == PrimaryTab.Library) {
                    IconButton(onClick = onOpenFilterAndView) {
                        if (activeFilterCount > 0) {
                            BadgedBox(
                                badge = {
                                    Badge(
                                        containerColor = scheme.primary,
                                        contentColor = scheme.onPrimary
                                    ) {
                                        Text(activeFilterCount.toString(), style = MaterialTheme.typography.labelSmall)
                                    }
                                }
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.Tune,
                                    contentDescription = "浏览范围、视图与筛选",
                                    tint = scheme.primary
                                )
                            }
                        } else {
                            Icon(
                                imageVector = Icons.Rounded.Tune,
                                contentDescription = "浏览范围、视图与筛选",
                                tint = scheme.onSurfaceVariant
                            )
                        }
                    }
                }

                M3SyncStatusDotButton(
                    dotColor = syncDotColor,
                    isSyncing = isSyncing,
                    summaryLabel = if (isMediumOrExpanded) syncSummary else null,
                    onClick = onOpenSyncStatus
                )

                if (isMediumOrExpanded && state.activeTab == PrimaryTab.Library) {
                    IconButton(onClick = { store.toggleTabletInspector() }) {
                        Icon(
                            imageVector = Icons.Rounded.Dock,
                            contentDescription = if (state.isTabletInspectorVisible) "隐藏检查器" else "显示检查器",
                            tint = if (state.isTabletInspectorVisible) scheme.primary else scheme.onSurfaceVariant
                        )
                    }
                }

                if (!isMediumOrExpanded) {
                    IconButton(onClick = onOpenSettings) {
                        Icon(
                            imageVector = Icons.Rounded.Settings,
                            contentDescription = "设置",
                            tint = scheme.onSurfaceVariant
                        )
                    }
                }
            }
        }
    }
}

/**
 * Floating M3 Expressive Connected Batch Action Bar during Contextual Multi-Select.
 */
@Composable
private fun M3MultiSelectConnectedToolbar(
    state: CharkleUiState,
    store: CharkleAppStore,
    onRequestBatchShare: () -> Unit,
    onRequestBatchMove: () -> Unit,
    onRequestBatchTag: () -> Unit,
    onRequestPermanentDelete: () -> Unit,
    modifier: Modifier = Modifier
) {
    val count = state.selectedAssetIds.size
    val isTrashScope = state.scope == LibraryScope.Trash
    val selectedAssets = remember(state.assets, state.selectedAssetIds) {
        if (state.selectedAssetIds.isEmpty()) emptyList()
        else state.assets.filter { it.id in state.selectedAssetIds }
    }
    val canMergeVersions = !isTrashScope &&
        selectedAssets.size >= 2 &&
        selectedAssets.all { !it.isTrashed } &&
        selectedAssets.all { areMediaKindsStackCompatible(selectedAssets.first().mediaKind, it.mediaKind) }

    M3FloatingDockSurface(
        shape = CircleShape,
        shadowElevation = 12.dp,
        modifier = modifier
    ) {
        Box(
            modifier = Modifier
                .padding(6.dp)
                .horizontalScroll(rememberScrollState())
        ) {
            val actions = if (isTrashScope) {
                listOf(
                    M3ConnectedAction(
                        id = "restore",
                        label = "恢复",
                        icon = Icons.Rounded.RestoreFromTrash,
                        contentDescription = "恢复所选素材",
                        active = true,
                        enabled = count > 0,
                        onClick = { store.restoreAssets(state.selectedAssetIds.toList()) }
                    ),
                    M3ConnectedAction(
                        id = "delete_forever",
                        label = "彻底删除",
                        icon = Icons.Rounded.DeleteForever,
                        contentDescription = "彻底删除所选素材",
                        destructive = true,
                        enabled = count > 0,
                        onClick = onRequestPermanentDelete
                    )
                )
            } else {
                buildList {
                    add(
                        M3ConnectedAction(
                            id = "share",
                            label = "分享",
                            icon = Icons.Rounded.Share,
                            contentDescription = "分享所选原文件",
                            active = true,
                            enabled = count > 0,
                            onClick = onRequestBatchShare
                        )
                    )
                    add(
                        M3ConnectedAction(
                            id = "move",
                            label = "移动到",
                            icon = Icons.AutoMirrored.Rounded.DriveFileMove,
                            contentDescription = "移动到文件夹",
                            enabled = count > 0,
                            onClick = onRequestBatchMove
                        )
                    )
                    if (canMergeVersions) {
                        add(
                            M3ConnectedAction(
                                id = "merge_versions",
                                label = "合并版本",
                                icon = Icons.Rounded.Layers,
                                contentDescription = "合并为历史版本栈",
                                enabled = true,
                                onClick = { store.createVersionStack(selectedAssets.map { it.id }) }
                            )
                        )
                    }
                    add(
                        M3ConnectedAction(
                            id = "tag",
                            label = "加标签",
                            icon = Icons.AutoMirrored.Rounded.Label,
                            contentDescription = "批量添加标签",
                            enabled = count > 0,
                            onClick = onRequestBatchTag
                        )
                    )
                    add(
                        M3ConnectedAction(
                            id = "trash",
                            label = "回收站",
                            icon = Icons.Rounded.DeleteOutline,
                            contentDescription = "移至回收站",
                            destructive = true,
                            enabled = count > 0,
                            onClick = { store.trashAssets(state.selectedAssetIds.toList()) }
                        )
                    )
                }
            }
            M3ConnectedButtonGroup(actions = actions, itemHeight = 42.dp)
        }
    }
}

@Composable
private fun M3MultiSelectSupportingPane(
    selectedAssets: List<AssetDto>,
    isTrashScope: Boolean,
    onShareSelected: () -> Unit,
    onMoveToFolder: () -> Unit,
    onAddTag: () -> Unit,
    onMergeVersionStack: () -> Unit = {},
    onTrashOrRestore: () -> Unit,
    onExitMultiSelect: () -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    val totalBytes = remember(selectedAssets) { selectedAssets.sumOf { it.fileSizeBytes } }
    val canMergeVersions = !isTrashScope &&
        selectedAssets.size >= 2 &&
        selectedAssets.all { !it.isTrashed } &&
        selectedAssets.all { areMediaKindsStackCompatible(selectedAssets.first().mediaKind, it.mediaKind) }
    val kindSummary = remember(selectedAssets) {
        selectedAssets.groupingBy { it.displayTypeLabel }.eachCount()
            .entries.sortedByDescending { it.value }
            .take(3)
            .joinToString("、") { "${it.key} ${it.value}" }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 16.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text(
                text = "已选 ${selectedAssets.size} 项",
                style = MaterialTheme.typography.titleMedium,
                color = scheme.onSurface
            )
            TextButton(onClick = onExitMultiSelect) {
                Text("完成", style = MaterialTheme.typography.labelLarge)
            }
        }

        FluentHairlineDivider()

        FluentSectionCard(title = "批量摘要") {
            FluentSettingsRow(
                title = "类型分布",
                subtitle = kindSummary.ifBlank { "素材" }
            )
            FluentCardDivider()
            FluentSettingsRow(
                title = "总大小",
                subtitle = formatShellBytes(totalBytes)
            )
        }

        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (!isTrashScope) {
                FluentButton(
                    onClick = onShareSelected,
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Md,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(Icons.Rounded.Share, contentDescription = null, modifier = Modifier.size(18.dp))
                    Text("分享", style = MaterialTheme.typography.labelLarge)
                }
                FluentButton(
                    onClick = onMoveToFolder,
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Md,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(Icons.AutoMirrored.Rounded.DriveFileMove, contentDescription = null, modifier = Modifier.size(18.dp))
                    Text("移动到文件夹", style = MaterialTheme.typography.labelLarge)
                }
                FluentButton(
                    onClick = onAddTag,
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Md,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(Icons.AutoMirrored.Rounded.Label, contentDescription = null, modifier = Modifier.size(18.dp))
                    Text("批量添加标签", style = MaterialTheme.typography.labelLarge)
                }
                if (canMergeVersions) {
                    FluentButton(
                        onClick = onMergeVersionStack,
                        variant = FluentButtonVariant.Standard,
                        size = FluentButtonSize.Md,
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Icon(Icons.Rounded.Layers, contentDescription = null, modifier = Modifier.size(18.dp))
                        Text("合并为历史版本", style = MaterialTheme.typography.labelLarge)
                    }
                }
            }
            FluentButton(
                onClick = onTrashOrRestore,
                variant = if (isTrashScope) FluentButtonVariant.Accent else FluentButtonVariant.Danger,
                size = FluentButtonSize.Md,
                modifier = Modifier.fillMaxWidth()
            ) {
                Icon(
                    imageVector = if (isTrashScope) Icons.Rounded.RestoreFromTrash else Icons.Rounded.DeleteOutline,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp)
                )
                Text(
                    text = if (isTrashScope) "从回收站恢复所选" else "移至回收站",
                    style = MaterialTheme.typography.labelLarge
                )
            }
        }
    }
}

@Composable
private fun M3SyncStatusSheetContent(
    state: CharkleUiState,
    syncSummary: String,
    isBusy: Boolean,
    isError: Boolean,
    onSyncNow: () -> Unit,
    onOpenSyncSettings: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val enabledCount = state.syncConfig.enabledBackends().size
    val awaitingGoogleSignIn = state.syncConfig.hasOnlyUnauthenticatedGoogleBackends(state.syncStatus)
    val isSyncReady = enabledCount > 0 && !awaitingGoogleSignIn
    val lastSyncedLabel = formatRelativeCocoaTime(state.syncStatus.lastSyncedAt)
    val pending = state.syncStatus.pendingOpCount
    val fraction = state.syncStatus.progressFraction?.toFloat()
    val errorText = state.syncStatus.lastError
        ?: state.syncStatus.backendStatuses.firstOrNull { !it.lastError.isNullOrBlank() }?.lastError

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .navigationBarsPadding()
            .padding(horizontal = 20.dp)
            .padding(bottom = 26.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = if (enabledCount == 0) "本地存储模式" else syncSummary,
                    style = MaterialTheme.typography.titleMedium,
                    color = scheme.onSurface
                )
                Text(
                    text = when {
                        enabledCount == 0 -> "当前仅保存在本机"
                        awaitingGoogleSignIn -> "请先登录 Google 账号以开启云端双向同步"
                        lastSyncedLabel != null -> "已启用 $enabledCount 个同步后端 / 上次同步 $lastSyncedLabel"
                        else -> "已启用 $enabledCount 个同步后端 / ${state.syncConfig.activeLocationSummary()}"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = scheme.onSurfaceVariant
                )
            }
            if (isBusy && fraction != null) {
                Text(
                    text = "${(fraction * 100).toInt()}%",
                    style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
                    color = scheme.primary
                )
            }
        }

        if (isBusy) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                FluentProgressBar(progress = fraction ?: 0.35f)
                state.syncStatus.currentDetail?.takeIf { it.isNotBlank() }?.let { detail ->
                    Text(
                        text = detail,
                        style = MaterialTheme.typography.bodySmall,
                        color = scheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        }

        if (!isBusy && isError && !errorText.isNullOrBlank()) {
            Surface(
                shape = M3Radii.MediumShape,
                color = scheme.errorContainer,
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(
                    text = errorText,
                    style = MaterialTheme.typography.bodySmall,
                    color = scheme.onErrorContainer,
                    modifier = Modifier.padding(12.dp)
                )
            }
        }

        FluentSectionCard {
            FluentSettingsRow(
                title = "待传队列",
                subtitle = if (pending > 0) "$pending 项等待同步" else "已清空"
            )
            FluentCardDivider()
            FluentSettingsRow(
                title = "本地已缓存原图",
                subtitle = "${state.cacheStats.cachedOriginalCount} 项（离线置顶 ${state.cacheStats.pinnedAssetCount} 项）"
            )
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            if (isSyncReady) {
                FluentButton(
                    onClick = onSyncNow,
                    enabled = !isBusy,
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Md,
                    modifier = Modifier.weight(1f)
                ) {
                    Icon(Icons.Rounded.Sync, contentDescription = null, modifier = Modifier.size(18.dp))
                    Text(if (isBusy) "同步中…" else "立即同步", style = MaterialTheme.typography.labelLarge)
                }
            }
            FluentButton(
                onClick = onOpenSyncSettings,
                variant = if (isSyncReady) FluentButtonVariant.Standard else FluentButtonVariant.Accent,
                size = FluentButtonSize.Md,
                modifier = Modifier.weight(1f)
            ) {
                Icon(Icons.Rounded.Settings, contentDescription = null, modifier = Modifier.size(18.dp))
                Text("同步设置", style = MaterialTheme.typography.labelLarge)
            }
        }
    }
}

private fun formatShellBytes(bytes: Long): String {
    if (bytes <= 0L) return "0 B"
    val kb = 1024.0
    val mb = kb * 1024.0
    val gb = mb * 1024.0
    return when {
        bytes >= gb -> String.format(Locale.ROOT, "%.2f GB", bytes / gb)
        bytes >= mb -> String.format(Locale.ROOT, "%.1f MB", bytes / mb)
        bytes >= kb -> String.format(Locale.ROOT, "%.0f KB", bytes / kb)
        else -> "$bytes B"
    }
}
