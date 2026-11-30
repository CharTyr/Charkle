@file:OptIn(ExperimentalMaterial3Api::class)

package com.charkle.android.ui.shell

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DriveFileMove
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Dock
import androidx.compose.material.icons.rounded.Menu
import androidx.compose.material.icons.rounded.RestoreFromTrash
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material.icons.rounded.Sync
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberDrawerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.charkle.android.core.AssetDto
import com.charkle.android.core.FolderDto
import com.charkle.android.core.SyncStatusDto
import com.charkle.android.core.activeLocationSummary
import com.charkle.android.core.enabledBackends
import com.charkle.android.core.formatRelativeCocoaTime
import com.charkle.android.core.hasOnlyUnauthenticatedGoogleBackends
import com.charkle.android.designsystem.CharkleDuotoneIcon
import com.charkle.android.designsystem.CharkleFluentTheme
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentCardDivider
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentIconButton
import com.charkle.android.designsystem.FluentInfoBarToast
import com.charkle.android.designsystem.FluentMotion
import com.charkle.android.designsystem.FluentNavDestination
import com.charkle.android.designsystem.FluentPhoneBottomBar
import com.charkle.android.designsystem.FluentProgressBar
import com.charkle.android.designsystem.FluentRadii
import com.charkle.android.designsystem.FluentSectionCard
import com.charkle.android.designsystem.FluentSettingsRow
import com.charkle.android.designsystem.FluentSheetDragHandle
import com.charkle.android.designsystem.FluentWorkspaceSearchBar
import com.charkle.android.designsystem.FluentWorkspaceStatusBar
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.fluentFlyoutBorder
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import com.charkle.android.store.LibraryScope
import com.charkle.android.store.PrimaryTab
import com.charkle.android.ui.capture.CaptureSheetContent
import com.charkle.android.ui.detail.AssetDetailScreen
import com.charkle.android.ui.detail.AssetInspectorPanel
import com.charkle.android.ui.gallery.MasonryGalleryScreen
import com.charkle.android.ui.inbox.InboxTriageScreen
import com.charkle.android.ui.moodboard.MoodboardStudioScreen
import com.charkle.android.ui.moodboard.MoodboardsScreen
import com.charkle.android.ui.pinterest.PinterestExploreScreen
import com.charkle.android.ui.search.QuickJumpDialog
import com.charkle.android.ui.search.SearchAndFilterSheetContent
import com.charkle.android.ui.settings.SettingsSheetContent
import com.charkle.android.ui.sidebar.DirectoryDrawerContent
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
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
    val fallbackAssets: List<AssetDto> = emptyList()
)

private fun buildFolderBreadcrumbs(folders: List<FolderDto>, targetId: String): List<FolderDto> {
    val byId = folders.associateBy { it.id.uppercase() }
    val chain = mutableListOf<FolderDto>()
    val visited = mutableSetOf<String>()
    var cur = byId[targetId.uppercase()]
    while (cur != null && visited.add(cur.id.uppercase())) {
        chain.add(0, cur)
        cur = cur.parentId?.let { byId[it.uppercase()] }
    }
    return chain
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

@Composable
fun AdaptiveRootShell(store: CharkleAppStore) {
    val state by store.state.collectAsState()
    val coroutineScope = rememberCoroutineScope()

    LaunchedEffect(Unit) {
        store.bootstrap()
    }

    var showSearchFilterSheet by remember { mutableStateOf(false) }
    var showQuickJumpDialog by remember { mutableStateOf(false) }
    var showCaptureSheet by remember { mutableStateOf(false) }
    var showSettingsSheet by remember { mutableStateOf(false) }
    var settingsInitialTab by remember { mutableStateOf("general") }
    var showSyncStatusSheet by remember { mutableStateOf(false) }
    var showBatchMoveSheet by remember { mutableStateOf(false) }
    var activeDetailContext by remember { mutableStateOf<DetailContext?>(null) }
    var customHydratedMap by remember { mutableStateOf<Map<String, AssetDto>>(emptyMap()) }
    var sharedInspectorTab by remember { mutableIntStateOf(0) }

    val drawerState = rememberDrawerState(initialValue = DrawerValue.Closed)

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
    val isExpandedWidth = screenWidthDp >= 600

    LaunchedEffect(isExpandedWidth) {
        if (isExpandedWidth && drawerState.isOpen) {
            drawerState.close()
        }
    }

    BackHandler(enabled = drawerState.isOpen) {
        coroutineScope.launch { drawerState.close() }
    }
    BackHandler(enabled = state.activeTab != PrimaryTab.Library) {
        store.selectTab(PrimaryTab.Library)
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

    val closeFullScreenWorkspaces: () -> Unit = {
        if (state.activeMoodboardId != null) store.closeMoodboard()
        if (state.showPinterestExplore) store.closePinterestExplore()
    }

    CharkleFluentTheme(
        appearanceMode = state.appearanceMode,
        followSystemAccentOnControls = state.followSystemAccentOnControls,
        useWallpaperWorkspaceTint = state.useWallpaperWorkspaceTint
    ) {
        val c = LocalCharkleFluentColors.current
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
            enabledBackendCount == 0 || awaitingGoogleSignIn -> c.textTertiary
            else -> c.success
        }

        val mainContent: @Composable (Modifier) -> Unit = { contentMod ->
            when (state.activeTab) {
                PrimaryTab.Library -> MasonryGalleryScreen(
                    state = state,
                    store = store,
                    onOpenAdvancedSearch = { showSearchFilterSheet = true },
                    onOpenCapture = { showCaptureSheet = true },
                    onOpenAsset = { asset ->
                        activeDetailContext = DetailContext(DetailSource.Library, asset.id, state.assets)
                    },
                    isExpandedWidth = isExpandedWidth,
                    modifier = contentMod
                )
                PrimaryTab.Inbox -> InboxTriageScreen(
                    state = state,
                    store = store,
                    onOpenAsset = { asset ->
                        activeDetailContext = DetailContext(DetailSource.Inbox, asset.id, state.inboxAssets)
                    },
                    onOpenCapture = { showCaptureSheet = true },
                    isExpandedWidth = isExpandedWidth,
                    modifier = contentMod
                )
                PrimaryTab.Moodboards -> MoodboardsScreen(
                    state = state,
                    store = store,
                    onOpenBoard = { boardId -> store.openMoodboard(boardId) },
                    isExpandedWidth = isExpandedWidth,
                    modifier = contentMod
                )
            }
        }

        Box(modifier = Modifier.fillMaxSize()) {
            if (isExpandedWidth) {
                // =============================================================
                // TABLET / FOLDABLE: 1:1 Windows 11 3-Pane Workspace + Status Bar
                // =============================================================
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(c.railSurface)
                ) {
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                    ) {
                        // Left Collapsible Windows NavigationView Rail / Sidebar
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
                                showSettingsSheet = true
                            },
                            isCollapsed = state.isSidebarCollapsed,
                            onToggleCollapse = { store.toggleSidebarCollapsed() },
                            modifier = Modifier
                                .then(
                                    if (state.isSidebarCollapsed) Modifier.width(68.dp) else Modifier.width(248.dp)
                                )
                                .fillMaxHeight()
                                .statusBarsPadding()
                        )

                        // Right Column: Slim 48dp Titlebar + Rounded Top-Left Elevated Frame
                        Column(
                            modifier = Modifier
                                .weight(1f)
                                .fillMaxHeight()
                                .background(c.topBarSurface)
                        ) {
                            FluentDesktopTopBar(
                                state = state,
                                store = store,
                                onOpenQuickJump = { showQuickJumpDialog = true },
                                onOpenCapture = { showCaptureSheet = true },
                                onOpenSettings = {
                                    settingsInitialTab = "general"
                                    showSettingsSheet = true
                                }
                            )

                            // Rounded top-left elevated canvas + docked right 300dp inspector
                            val frameShape = RoundedCornerShape(topStart = FluentRadii.Overlay)
                            Row(
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxWidth()
                                    .clip(frameShape)
                                    .background(c.canvasSurface, frameShape)
                                    .border(1.dp, c.strokeCard, frameShape)
                            ) {
                                Box(
                                    modifier = Modifier
                                        .weight(1f)
                                        .fillMaxHeight()
                                ) {
                                    mainContent(Modifier.fillMaxSize())

                                    if (state.isMultiSelectMode) {
                                        FluentMultiSelectAcrylicBar(
                                            state = state,
                                            store = store,
                                            onRequestBatchMove = { showBatchMoveSheet = true },
                                            modifier = Modifier
                                                .align(Alignment.BottomCenter)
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
                                val showDockedInspector = state.isTabletInspectorVisible &&
                                    state.activeTab == PrimaryTab.Library &&
                                    (inspectedAsset != null || (state.isMultiSelectMode && selectedAssets.isNotEmpty()))

                                if (showDockedInspector) {
                                    Box(
                                        modifier = Modifier
                                            .width(1.dp)
                                            .fillMaxHeight()
                                            .background(c.strokeDivider)
                                    )
                                    Box(
                                        modifier = Modifier
                                            .width(300.dp)
                                            .fillMaxHeight()
                                            .background(c.inspectorSurface)
                                    ) {
                                        if (state.isMultiSelectMode && selectedAssets.size > 1) {
                                            FluentMultiSelectInspectorPane(
                                                selectedAssets = selectedAssets,
                                                isTrashScope = state.scope == LibraryScope.Trash,
                                                onMoveToFolder = { showBatchMoveSheet = true },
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
                                                }
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Full-width Windows 11 Workspace Status Bar (36dp)
                    val statusCountText = when {
                        state.activeTab == PrimaryTab.Moodboards -> "共 ${state.boards.size} 个情绪板"
                        state.activeTab == PrimaryTab.Inbox -> "收件箱待整理 ${state.inboxAssets.size} 项"
                        state.isMultiSelectMode && state.selectedAssetIds.isNotEmpty() ->
                            "已选 ${state.selectedAssetIds.size} 项"
                        !state.isLoading -> "${state.assets.size} 项素材"
                        else -> null
                    }
                    FluentWorkspaceStatusBar(
                        countText = statusCountText,
                        syncSummary = syncSummary,
                        dotColor = syncDotColor,
                        isSyncing = isSyncBusy,
                        isError = isSyncError,
                        onClickSync = { showSyncStatusSheet = true }
                    )
                }
            } else {
                // =============================================================
                // PHONE: Fluent 2 Top Search Chrome + Rounded Canvas + Bottom Bar + Left Drawer
                // =============================================================
                ModalNavigationDrawer(
                    drawerState = drawerState,
                    gesturesEnabled = activeDetailContext == null &&
                        state.activeMoodboardId == null &&
                        !state.showPinterestExplore,
                    scrimColor = c.smokeScrim,
                    drawerContent = {
                        ModalDrawerSheet(
                            drawerShape = RoundedCornerShape(topEnd = FluentRadii.Overlay, bottomEnd = FluentRadii.Overlay),
                            drawerContainerColor = c.railSurface,
                            modifier = Modifier.width(292.dp)
                        ) {
                            DirectoryDrawerContent(
                                state = state,
                                store = store,
                                onSelectScope = { newScope ->
                                    store.selectScope(newScope)
                                    coroutineScope.launch { drawerState.close() }
                                },
                                onSelectTab = { tab ->
                                    store.selectTab(tab)
                                    coroutineScope.launch { drawerState.close() }
                                },
                                onOpenBoard = { boardId ->
                                    coroutineScope.launch { drawerState.close() }
                                    store.openMoodboard(boardId)
                                },
                                onOpenPinterest = {
                                    coroutineScope.launch { drawerState.close() }
                                    store.openPinterestExplore()
                                },
                                onOpenCapture = {
                                    coroutineScope.launch { drawerState.close() }
                                    showCaptureSheet = true
                                },
                                onOpenSettings = {
                                    coroutineScope.launch { drawerState.close() }
                                    settingsInitialTab = "general"
                                    showSettingsSheet = true
                                },
                                showCloseButton = true,
                                onCloseDrawer = { coroutineScope.launch { drawerState.close() } },
                                modifier = Modifier
                                    .fillMaxSize()
                                    .navigationBarsPadding()
                            )
                        }
                    }
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(c.topBarSurface)
                    ) {
                        // Fluent Mobile Workspace Top Bar (Drawer Toggle + 8dp Inline Search + Actions)
                        FluentMobileTopBar(
                            state = state,
                            store = store,
                            onOpenDrawer = { coroutineScope.launch { drawerState.open() } },
                            onOpenQuickJump = { showQuickJumpDialog = true },
                            onOpenCapture = { showCaptureSheet = true },
                            onOpenSettings = {
                                settingsInitialTab = "general"
                                showSettingsSheet = true
                            }
                        )

                        // Rounded Elevated Main Canvas Surface
                        val canvasShape = RoundedCornerShape(topStart = 10.dp, topEnd = 10.dp)
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .fillMaxWidth()
                                .clip(canvasShape)
                                .background(c.canvasSurface, canvasShape)
                                .border(1.dp, c.strokeCard, canvasShape)
                        ) {
                            mainContent(Modifier.fillMaxSize())

                            if (state.isMultiSelectMode) {
                                FluentMultiSelectAcrylicBar(
                                    state = state,
                                    store = store,
                                    onRequestBatchMove = { showBatchMoveSheet = true },
                                    modifier = Modifier
                                        .align(Alignment.BottomCenter)
                                        .padding(horizontal = 12.dp, vertical = 12.dp)
                                )
                            }
                        }

                        // Docked Fluent 2 Bottom Navigation Bar (3dp Accent Indicator + Calm Tabular Count)
                        FluentPhoneBottomBar(
                            destinations = listOf(
                                FluentNavDestination(
                                    id = PrimaryTab.Library.id,
                                    label = "素材库",
                                    duotoneIconName = "library"
                                ),
                                FluentNavDestination(
                                    id = PrimaryTab.Inbox.id,
                                    label = "收件箱",
                                    duotoneIconName = "inbox",
                                    calmCount = state.inboxCount
                                ),
                                FluentNavDestination(
                                    id = PrimaryTab.Moodboards.id,
                                    label = "情绪板",
                                    duotoneIconName = "moodboard"
                                )
                            ),
                            activeId = state.activeTab.id,
                            onSelect = { id ->
                                PrimaryTab.entries.firstOrNull { it.id == id }?.let { store.selectTab(it) }
                            },
                            onReselectLibrary = { coroutineScope.launch { drawerState.open() } },
                            syncDotColor = syncDotColor,
                            isSyncing = isSyncBusy,
                            onOpenSyncStatus = { showSyncStatusSheet = true }
                        )
                    }
                }
            }

            // Full-Screen Interactive Moodboard Studio Overlay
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

            // Full-Screen Pinterest Infinite 2D Spatial Explorer
            if (state.showPinterestExplore) {
                PinterestExploreScreen(
                    state = state,
                    store = store,
                    onClose = { store.closePinterestExplore() }
                )
            }

            // Full-Screen Windows-Style Quick Look Overlay (Neutral + Subtle Ambient Glow)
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

                AssetDetailScreen(
                    assets = liveAssets,
                    initialAssetId = detailCtx.initialAssetId,
                    state = state,
                    store = store,
                    onDismiss = { activeDetailContext = null },
                    onFilterByColor = { hex ->
                        closeFullScreenWorkspaces()
                        store.selectTab(PrimaryTab.Library)
                        store.setColorFilter(hex)
                    },
                    inspectorTab = sharedInspectorTab,
                    onSelectInspectorTab = { sharedInspectorTab = it },
                    onOpenExternalAsset = { target ->
                        activeDetailContext = DetailContext(DetailSource.Custom, target.id, listOf(target))
                    }
                )
            }

            // Fluent 2 InfoBar Toast (always topmost above overlays, safe-area aware)
            val hasFullScreenOverlay = activeDetailContext != null ||
                state.activeMoodboardId != null ||
                state.showPinterestExplore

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
                            isExpandedWidth -> Alignment.BottomEnd
                            else -> Alignment.BottomCenter
                        }
                    )
                    .then(
                        if (hasFullScreenOverlay) {
                            Modifier
                                .statusBarsPadding()
                                .padding(top = 60.dp, start = 16.dp, end = 16.dp)
                        } else if (isExpandedWidth) {
                            Modifier
                                .navigationBarsPadding()
                                .imePadding()
                                .padding(end = 18.dp, bottom = 48.dp, start = 18.dp)
                        } else {
                            Modifier
                                .navigationBarsPadding()
                                .imePadding()
                                .padding(horizontal = 14.dp, vertical = 68.dp)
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

            // 0ms Instant Quick Jump Command Palette (`Ctrl+J` parity)
            if (showQuickJumpDialog) {
                QuickJumpDialog(
                    state = state,
                    store = store,
                    onJumpToFolder = { fid ->
                        closeFullScreenWorkspaces()
                        store.selectScope(LibraryScope.Folder(fid))
                    },
                    onJumpToTag = { tag ->
                        closeFullScreenWorkspaces()
                        store.selectScope(LibraryScope.Tag(tag))
                    },
                    onOpenAsset = openAssetFromSearchOrExternal,
                    onOpenBoard = { boardId -> store.openMoodboard(boardId) },
                    onOpenPinterest = { store.openPinterestExplore() },
                    onDismiss = { showQuickJumpDialog = false }
                )
            }

            // Fluent Modal Bottom Sheets (12dp crisp top corners, Fluent drag handle)
            val sheetShape = RoundedCornerShape(topStart = 12.dp, topEnd = 12.dp)

            if (showSearchFilterSheet) {
                ModalBottomSheet(
                    onDismissRequest = { showSearchFilterSheet = false },
                    shape = sheetShape,
                    containerColor = c.railSurface,
                    scrimColor = c.smokeScrim,
                    dragHandle = { FluentSheetDragHandle() }
                ) {
                    SearchAndFilterSheetContent(
                        state = state,
                        store = store,
                        onJumpToFolder = { fid ->
                            closeFullScreenWorkspaces()
                            store.selectScope(LibraryScope.Folder(fid))
                        },
                        onJumpToTag = { tag ->
                            closeFullScreenWorkspaces()
                            store.selectScope(LibraryScope.Tag(tag))
                        },
                        onOpenAsset = openAssetFromSearchOrExternal,
                        onOpenPinterest = { store.openPinterestExplore() },
                        onDone = { showSearchFilterSheet = false }
                    )
                }
            }

            if (showCaptureSheet) {
                ModalBottomSheet(
                    onDismissRequest = { showCaptureSheet = false },
                    shape = sheetShape,
                    containerColor = c.railSurface,
                    scrimColor = c.smokeScrim,
                    dragHandle = { FluentSheetDragHandle() }
                ) {
                    CaptureSheetContent(
                        state = state,
                        store = store,
                        onDone = { showCaptureSheet = false }
                    )
                }
            }

            if (showSettingsSheet) {
                ModalBottomSheet(
                    onDismissRequest = { showSettingsSheet = false },
                    shape = sheetShape,
                    containerColor = c.railSurface,
                    scrimColor = c.smokeScrim,
                    dragHandle = { FluentSheetDragHandle() }
                ) {
                    SettingsSheetContent(
                        state = state,
                        store = store,
                        isExpandedWidth = isExpandedWidth,
                        initialTab = settingsInitialTab,
                        onDone = { showSettingsSheet = false }
                    )
                }
            }

            if (showSyncStatusSheet) {
                ModalBottomSheet(
                    onDismissRequest = { showSyncStatusSheet = false },
                    shape = sheetShape,
                    containerColor = c.railSurface,
                    scrimColor = c.smokeScrim,
                    dragHandle = { FluentSheetDragHandle() }
                ) {
                    FluentSyncStatusSheetContent(
                        state = state,
                        syncSummary = syncSummary,
                        isBusy = isSyncBusy,
                        isError = isSyncError,
                        onSyncNow = { store.syncNow() },
                        onOpenSyncSettings = {
                            showSyncStatusSheet = false
                            settingsInitialTab = "sync"
                            showSettingsSheet = true
                        }
                    )
                }
            }

            if (showBatchMoveSheet) {
                val targetIds = state.selectedAssetIds.toList()
                ModalBottomSheet(
                    onDismissRequest = { showBatchMoveSheet = false },
                    shape = sheetShape,
                    containerColor = c.railSurface,
                    scrimColor = c.smokeScrim,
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
                            color = c.textPrimary
                        )
                        val rows = listOf<Triple<String?, String, String?>>(Triple(null, "收件箱", null)) +
                            state.folders.map { Triple(it.id, it.name, it.colorHex) }
                        FluentSectionCard {
                            rows.forEachIndexed { idx, (fid, name, colorHex) ->
                                if (idx > 0) FluentCardDivider()
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable {
                                            store.moveAssetsToFolder(targetIds, fid, name)
                                            showBatchMoveSheet = false
                                        }
                                        .padding(horizontal = 14.dp, vertical = 12.dp)
                                ) {
                                    CharkleDuotoneIcon(
                                        name = if (fid == null) "inbox" else "folder",
                                        contentDescription = null,
                                        customHex = colorHex,
                                        modifier = Modifier.size(18.dp)
                                    )
                                    Text(
                                        text = name,
                                        style = MaterialTheme.typography.bodyMedium,
                                        color = c.textPrimary,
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
        }
    }
}

@Composable
private fun FluentMobileTopBar(
    state: CharkleUiState,
    store: CharkleAppStore,
    onOpenDrawer: () -> Unit,
    onOpenQuickJump: () -> Unit,
    onOpenCapture: () -> Unit,
    onOpenSettings: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(c.topBarSurface)
            .statusBarsPadding()
            .padding(horizontal = 10.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        FluentIconButton(
            icon = Icons.Rounded.Menu,
            contentDescription = "打开目录侧栏",
            onClick = onOpenDrawer,
            buttonSize = 34.dp
        )

        FluentWorkspaceSearchBar(
            query = state.criteria.searchQuery,
            onQueryChange = { q ->
                if (state.activeTab != PrimaryTab.Library && q.isNotBlank()) {
                    store.selectTab(PrimaryTab.Library)
                }
                store.setSearchQuery(q)
            },
            placeholder = "搜索素材或内容…",
            onOpenQuickJump = onOpenQuickJump,
            modifier = Modifier.weight(1f)
        )

        FluentIconButton(
            icon = Icons.Rounded.Add,
            contentDescription = "采集素材",
            onClick = onOpenCapture,
            buttonSize = 34.dp
        )

        FluentIconButton(
            icon = Icons.Rounded.Settings,
            contentDescription = "设置与同步",
            onClick = onOpenSettings,
            buttonSize = 34.dp
        )
    }
}

@Composable
private fun FluentDesktopTopBar(
    state: CharkleUiState,
    store: CharkleAppStore,
    onOpenQuickJump: () -> Unit,
    onOpenCapture: () -> Unit,
    onOpenSettings: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val folderBreadcrumbs = remember(state.scope, state.folders, state.activeTab) {
        if (state.activeTab == PrimaryTab.Library && state.scope is LibraryScope.Folder) {
            buildFolderBreadcrumbs(state.folders, state.scope.folderId)
        } else {
            emptyList()
        }
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(c.topBarSurface)
            .statusBarsPadding()
            .height(48.dp)
            .padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        // Folder breadcrumbs when inside a folder
        if (folderBreadcrumbs.isNotEmpty()) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(2.dp),
                modifier = Modifier
                    .weight(1f, fill = false)
                    .horizontalScroll(rememberScrollState())
            ) {
                folderBreadcrumbs.forEachIndexed { idx, crumb ->
                    val isLast = idx == folderBreadcrumbs.lastIndex
                    if (idx > 0) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                            contentDescription = null,
                            tint = c.textTertiary,
                            modifier = Modifier.size(14.dp)
                        )
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        modifier = Modifier
                            .clip(FluentRadii.ControlShape)
                            .then(
                                if (!isLast) {
                                    Modifier.clickable { store.selectScope(LibraryScope.Folder(crumb.id)) }
                                } else {
                                    Modifier
                                }
                            )
                            .padding(horizontal = 6.dp, vertical = 4.dp)
                    ) {
                        if (isLast) {
                            CharkleDuotoneIcon(
                                name = "folder",
                                contentDescription = null,
                                active = true,
                                customHex = crumb.colorHex,
                                modifier = Modifier.size(14.dp)
                            )
                        }
                        Text(
                            text = crumb.name,
                            style = MaterialTheme.typography.bodySmall.copy(
                                fontWeight = if (isLast) FontWeight.SemiBold else FontWeight.Normal
                            ),
                            color = if (isLast) c.textPrimary else c.textSecondary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            }
        }

        // Windows WorkspaceSearch (8dp soft-rounded uniform stroke)
        FluentWorkspaceSearchBar(
            query = state.criteria.searchQuery,
            onQueryChange = { q ->
                if (state.activeTab != PrimaryTab.Library && q.isNotBlank()) {
                    store.selectTab(PrimaryTab.Library)
                }
                store.setSearchQuery(q)
            },
            placeholder = "搜索素材或内容…",
            onOpenQuickJump = onOpenQuickJump,
            modifier = Modifier
                .width(268.dp)
                .weight(1f, fill = false)
        )

        Spacer(Modifier.weight(1f))

        // Right Fluent utility cluster (Recent Folder Bounce + Capture + Inspector Toggle + Settings)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            if (state.recentFolderIds.size >= 2) {
                FluentIconButton(
                    icon = Icons.Rounded.SwapHoriz,
                    contentDescription = "切换最近文件夹",
                    onClick = { store.toggleRecentTwoFolders() },
                    buttonSize = 32.dp
                )
            }
            FluentIconButton(
                icon = Icons.Rounded.Add,
                contentDescription = "采集素材",
                onClick = onOpenCapture,
                buttonSize = 32.dp
            )
            Box(
                modifier = Modifier
                    .padding(horizontal = 2.dp)
                    .width(1.dp)
                    .height(14.dp)
                    .background(c.strokeDivider)
            )
            FluentIconButton(
                icon = Icons.Rounded.Dock,
                contentDescription = if (state.isTabletInspectorVisible) "隐藏右侧检查器" else "显示右侧检查器",
                active = state.isTabletInspectorVisible && state.activeTab == PrimaryTab.Library,
                onClick = { store.toggleTabletInspector() },
                buttonSize = 32.dp
            )
            FluentIconButton(
                icon = Icons.Rounded.Settings,
                contentDescription = "设置中心",
                onClick = onOpenSettings,
                buttonSize = 32.dp
            )
        }
    }
}

@Composable
private fun FluentMultiSelectAcrylicBar(
    state: CharkleUiState,
    store: CharkleAppStore,
    onRequestBatchMove: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val count = state.selectedAssetIds.size
    val isTrashScope = state.scope == LibraryScope.Trash

    Surface(
        shape = FluentRadii.OverlayShape,
        color = c.acrylicSurface,
        contentColor = c.textPrimary,
        shadowElevation = 8.dp,
        modifier = modifier.fluentFlyoutBorder(FluentRadii.OverlayShape)
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 7.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Text(
                text = "已选 $count 项",
                style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
                color = c.textPrimary,
                modifier = Modifier.padding(horizontal = 4.dp)
            )
            Box(
                modifier = Modifier
                    .width(1.dp)
                    .height(16.dp)
                    .background(c.strokeDivider)
            )
            if (isTrashScope) {
                FluentButton(
                    onClick = {
                        if (count > 0) store.restoreAssets(state.selectedAssetIds.toList())
                    },
                    enabled = count > 0,
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Xs
                ) {
                    Icon(Icons.Rounded.RestoreFromTrash, contentDescription = null, modifier = Modifier.size(15.dp))
                    Text("恢复", style = MaterialTheme.typography.labelMedium)
                }
            } else {
                FluentButton(
                    onClick = { if (count > 0) onRequestBatchMove() },
                    enabled = count > 0,
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Xs
                ) {
                    Icon(Icons.AutoMirrored.Rounded.DriveFileMove, contentDescription = null, modifier = Modifier.size(15.dp))
                    Text("移动到", style = MaterialTheme.typography.labelMedium)
                }
                FluentButton(
                    onClick = {
                        if (count > 0) store.trashAssets(state.selectedAssetIds.toList())
                    },
                    enabled = count > 0,
                    variant = FluentButtonVariant.Danger,
                    size = FluentButtonSize.Xs
                ) {
                    Icon(Icons.Rounded.DeleteOutline, contentDescription = null, modifier = Modifier.size(15.dp))
                    Text("回收站", style = MaterialTheme.typography.labelMedium)
                }
            }
            FluentIconButton(
                icon = Icons.Rounded.Close,
                contentDescription = "退出多选",
                onClick = { store.toggleMultiSelect(false) },
                iconSize = 16.dp,
                buttonSize = 28.dp
            )
        }
    }
}

@Composable
private fun FluentMultiSelectInspectorPane(
    selectedAssets: List<AssetDto>,
    isTrashScope: Boolean,
    onMoveToFolder: () -> Unit,
    onTrashOrRestore: () -> Unit,
    onExitMultiSelect: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val totalBytes = remember(selectedAssets) { selectedAssets.sumOf { it.fileSizeBytes } }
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
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text(
                text = "已选 ${selectedAssets.size} 项",
                style = MaterialTheme.typography.titleMedium,
                color = c.textPrimary
            )
            FluentButton(
                onClick = onExitMultiSelect,
                variant = FluentButtonVariant.Subtle,
                size = FluentButtonSize.Xs
            ) {
                Text("完成", style = MaterialTheme.typography.labelMedium)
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

        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (!isTrashScope) {
                FluentButton(
                    onClick = onMoveToFolder,
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Sm,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(Icons.AutoMirrored.Rounded.DriveFileMove, contentDescription = null, modifier = Modifier.size(16.dp))
                    Text("移动到文件夹", style = MaterialTheme.typography.labelLarge)
                }
            }
            FluentButton(
                onClick = onTrashOrRestore,
                variant = if (isTrashScope) FluentButtonVariant.Accent else FluentButtonVariant.Danger,
                size = FluentButtonSize.Sm,
                modifier = Modifier.fillMaxWidth()
            ) {
                Icon(
                    imageVector = if (isTrashScope) Icons.Rounded.RestoreFromTrash else Icons.Rounded.DeleteOutline,
                    contentDescription = null,
                    modifier = Modifier.size(16.dp)
                )
                Text(
                    text = if (isTrashScope) "从回收站恢复所选" else "移至回收站",
                    style = MaterialTheme.typography.labelLarge
                )
            }
        }
    }
}

/**
 * Windows `WorkspaceStatusBar` Sync Status Popover rendered cleanly as a Fluent bottom sheet.
 */
@Composable
private fun FluentSyncStatusSheetContent(
    state: CharkleUiState,
    syncSummary: String,
    isBusy: Boolean,
    isError: Boolean,
    onSyncNow: () -> Unit,
    onOpenSyncSettings: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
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
            .padding(horizontal = 18.dp)
            .padding(bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = if (enabledCount == 0) "本地存储模式" else syncSummary,
                    style = MaterialTheme.typography.titleMedium,
                    color = c.textPrimary
                )
                Text(
                    text = when {
                        enabledCount == 0 -> "当前仅保存在本机"
                        awaitingGoogleSignIn -> "请先登录 Google 账号以开启云端双向同步"
                        lastSyncedLabel != null -> "已启用 $enabledCount 个同步后端 / 上次同步 $lastSyncedLabel"
                        else -> "已启用 $enabledCount 个同步后端 / ${state.syncConfig.activeLocationSummary()}"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = c.textSecondary
                )
            }
            if (isBusy && fraction != null) {
                Text(
                    text = "${(fraction * 100).toInt()}%",
                    style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
                    color = c.accent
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
                        color = c.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        }

        if (!isBusy && isError && !errorText.isNullOrBlank()) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(FluentRadii.ControlShape)
                    .background(c.dangerSoft, FluentRadii.ControlShape)
                    .padding(10.dp)
            ) {
                Text(
                    text = errorText,
                    style = MaterialTheme.typography.bodySmall,
                    color = c.danger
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
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            if (isSyncReady) {
                FluentButton(
                    onClick = onSyncNow,
                    enabled = !isBusy,
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Sm,
                    modifier = Modifier.weight(1f)
                ) {
                    Icon(Icons.Rounded.Sync, contentDescription = null, modifier = Modifier.size(16.dp))
                    Text(if (isBusy) "同步中…" else "立即同步", style = MaterialTheme.typography.labelLarge)
                }
            }
            FluentButton(
                onClick = onOpenSyncSettings,
                variant = if (!isSyncReady) FluentButtonVariant.Accent else FluentButtonVariant.Standard,
                size = FluentButtonSize.Sm,
                modifier = Modifier.weight(1f)
            ) {
                Text(
                    text = when {
                        awaitingGoogleSignIn -> "登录 Google Drive"
                        enabledCount == 0 -> "配置云端同步"
                        else -> "同步设置"
                    },
                    style = MaterialTheme.typography.labelLarge
                )
            }
        }
    }
}

private fun formatShellBytes(bytes: Long): String {
    if (bytes <= 0L) return "0 B"
    if (bytes < 1024L) return "$bytes B"
    val kb = bytes / 1024.0
    if (kb < 1024.0) return String.format(Locale.US, "%.1f KB", kb)
    val mb = kb / 1024.0
    if (mb < 1024.0) return String.format(Locale.US, "%.1f MB", mb)
    return String.format(Locale.US, "%.2f GB", mb / 1024.0)
}
