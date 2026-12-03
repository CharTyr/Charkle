import CharkleCore
import SwiftUI

enum CompactTab: Hashable {
    case library
    case inbox
    case moodboards
    case search
    case settings
}

enum PreviewZoomOrigin: Hashable, Sendable {
    case library
    case inboxTriage
    case inboxGrid
    case visualSearch
    case moodboard
}

struct PreviewZoomSourceID: Hashable, Sendable {
    let origin: PreviewZoomOrigin
    let assetID: UUID
}

/// Universal iPadOS + iOS root shell:
/// - Regular width (iPad): 2-column `NavigationSplitView` (Redesigned Collapsible Sidebar + Detail).
/// - Compact width (iPhone / Slide Over): Custom Liquid Glass Morphing Bottom Bar (Scheme A):
///   Left 3-tab capsule (`素材库` / `收件箱` / `情绪板`) with real-time scrubbing lens & swipe-up/re-tap
///   Directory drawer; Right companion capsule (`⚙️` 1-tap unified Settings + `🔍` Liquid Search morph).
struct RootShellView: View {
    @Bindable var store: MobileAppStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var previewZoomNamespace

    @State private var compactTab: CompactTab = .library
    @State private var visitedCompactTabs: Set<CompactTab> = [.library]
    @State private var lastPrimaryTab: MobilePrimaryTab = .library
    @State private var isBottomSearchExpanded: Bool = false
    @State private var searchScopeMode: MobileSearchScopeMode = .all
    @State private var rememberedFolderID: UUID? = nil
    @State private var savedLibraryScopeBeforeSearch: MobileScope? = nil

    @State private var searchTabIsPinterest: Bool = false
    @State private var moodboardPath: [UUID] = []
    @State private var settingsPath: [MobileSettingsRoute] = []
    @State private var settingsSheetPath: [MobileSettingsRoute] = []
    @State private var splitVisibility: NavigationSplitViewVisibility = .automatic
    @State private var isCapturePresented = false
    @State private var captureInitialFocus: MobileCaptureInitialFocus = .general
    @State private var isSettingsSheetPresented = false
    @State private var isFolderDrawerPresented = false
    @State private var isCreateBoardSheetPresented = false

    private struct DetailPresentation: Identifiable {
        let id: UUID
        let initialAsset: AssetRecord
        let allAssets: [AssetRecord]
        let origin: PreviewZoomOrigin
        let initialInspectorTab: AssetDetailView.DetailInspectorTab
        let openInspectorImmediately: Bool
        let initialDocumentMode: MobileDocumentStageMode
        let initialDiffComparePair: (baseID: UUID, targetID: UUID)?
    }

    @State private var detailPresentation: DetailPresentation?

    @State private var showNewFolderAlert = false
    @State private var showDrawerNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var iPadSearchFocusTrigger: UInt64 = 0
    @State private var dockMinimizeController = MobileDockMinimizeController()

    private var showsCompactBottomBar: Bool {
        guard horizontalSizeClass != .regular else { return false }
        if store.isMultiSelectMode { return false }
        if compactTab == .moodboards && !moodboardPath.isEmpty { return false }
        if compactTab == .search && searchTabIsPinterest { return false }
        return true
    }

    private var activeFolderScopeTitle: String? {
        guard let id = rememberedFolderID ?? store.activeFolderIDForCapture else { return nil }
        return store.folders.first(where: { $0.id == id })?.name
    }

    private var isMainGalleryVisibleForQuickstart: Bool {
        if horizontalSizeClass == .regular {
            switch store.scope {
            case .inbox, .moodboardsHome, .moodboard, .pinterest, .trash:
                return false
            default:
                return true
            }
        } else {
            return compactTab == .library && !isBottomSearchExpanded && store.scope != .trash
        }
    }

    private var isQuickstartHintOverlayPaused: Bool {
        isCapturePresented
            || isSettingsSheetPresented
            || isCreateBoardSheetPresented
            || isFolderDrawerPresented
            || detailPresentation != nil
            || store.pendingDroppedImport != nil
            || store.isMoodboardLeaveConfirmPresented
            || showNewFolderAlert
            || showDrawerNewFolderAlert
            || store.isMultiSelectMode
            || store.isReorderMode
            || !isMainGalleryVisibleForQuickstart
    }

    private var quickstartHintTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 10)),
            removal: .opacity.combined(with: .offset(y: 6))
        )
    }

    private func presentCapture(_ focus: MobileCaptureInitialFocus = .general) {
        captureInitialFocus = focus
        isCapturePresented = true
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if horizontalSizeClass == .regular {
                    regularIPadShell
                } else {
                    compactIPhoneShell
                }
            }

            if let firstPrompt = store.pendingStackPrompts.first {
                MobileVersionStackPromptBanner(store: store, prompt: firstPrompt)
                    .padding(.horizontal, MobileTheme.Space.md)
                    .padding(
                        .bottom,
                        floatingBaseBottomPadding
                            + (store.toast != nil ? 58 : 0)
                            + (store.isEnrichingTags ? 50 : 0)
                            + (store.showsSubjectCutoutProgress ? 50 : 0)
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(95)
            }

            if store.isEnrichingTags {
                ShellRetagProgressCapsule(store: store)
                    .padding(.horizontal, MobileTheme.Space.lg)
                    .padding(.bottom, floatingBaseBottomPadding + (store.toast != nil ? 58 : 0))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(97)
            }

            if store.showsSubjectCutoutProgress {
                ShellSubjectCutoutProgressCapsule(store: store)
                    .padding(.horizontal, MobileTheme.Space.lg)
                    .padding(
                        .bottom,
                        floatingBaseBottomPadding + (store.toast != nil ? 58 : 0) + (store.isEnrichingTags ? 50 : 0)
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(96)
            }

            if let toast = store.toast {
                ShellToastBanner(store: store, toast: toast)
                    .padding(.horizontal, MobileTheme.Space.lg)
                    .padding(.bottom, floatingBaseBottomPadding)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(100)
            }

            if let hint = store.quickstartHints.activeHint, !isQuickstartHintOverlayPaused {
                MobileQuickstartHintCapsule(
                    hint: hint,
                    onAcknowledge: {
                        store.quickstartHints.dismiss(reason: .acknowledged)
                    },
                    onSwipeDismiss: {
                        store.quickstartHints.dismiss(reason: .swiped)
                    }
                )
                .padding(.horizontal, MobileTheme.Space.lg)
                .padding(
                    .bottom,
                    floatingBaseBottomPadding
                        + (store.toast != nil ? 58 : 0)
                        + (store.isEnrichingTags ? 50 : 0)
                        + (store.showsSubjectCutoutProgress ? 50 : 0)
                        + (store.pendingStackPrompts.isEmpty ? 0 : 66)
                )
                .transition(quickstartHintTransition)
                .zIndex(92)
            }
        }
        .animation(
            MobileMotion.accessible(
                store.quickstartHints.activeHint != nil ? MobileMotion.enterSm : MobileMotion.exitSm,
                reduced: reduceMotion
            ),
            value: store.quickstartHints.activeHint
        )
        .onAppear {
            store.quickstartHints.setOverlayPaused(isQuickstartHintOverlayPaused)
        }
        .onChange(of: isQuickstartHintOverlayPaused) { _, paused in
            store.quickstartHints.setOverlayPaused(paused)
        }
        .animation(
            MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion),
            value: store.pendingStackPrompts.first?.id
        )
        .animation(
            MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion),
            value: store.isEnrichingTags
        )
        .animation(
            MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion),
            value: store.showsSubjectCutoutProgress
        )
        .onChange(of: store.requestedSettingsRoute) { _, route in
            guard let route else { return }
            store.requestedSettingsRoute = nil
            openSettings(at: route)
        }
        .mobileLocalImportConfirmation($store.pendingDroppedImport)
        .sheet(isPresented: $isCapturePresented, onDismiss: {
            captureInitialFocus = .general
        }) {
            CaptureSheetView(store: store, initialFocus: captureInitialFocus)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isSettingsSheetPresented) {
            NavigationStack(path: $settingsSheetPath) {
                MobileSettingsView(store: store, showDoneButton: true)
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: $isCreateBoardSheetPresented) {
            NavigationStack {
                CreateMoodboardSheet(store: store) { createdID in
                    isCreateBoardSheetPresented = false
                    openBoard(createdID)
                }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isFolderDrawerPresented) {
            NavigationStack {
                SidebarNavigationView(
                    store: store,
                    isCompactSheet: true,
                    onSelectScope: { scope in
                        navigateToScope(scope)
                        isFolderDrawerPresented = false
                    },
                    onOpenSyncSettings: {
                        isFolderDrawerPresented = false
                        openCompactSettings(jumpToSync: false)
                    },
                    onCreateFolder: {
                        showDrawerNewFolderAlert = true
                    },
                    onCreateMoodboard: {
                        isFolderDrawerPresented = false
                        isCreateBoardSheetPresented = true
                    }
                )
                .navigationTitle("目录与筛选")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { isFolderDrawerPresented = false }
                    }
                }
                .alert("新建文件夹", isPresented: $showDrawerNewFolderAlert) {
                    TextField("文件夹名称", text: $newFolderName)
                    Button("取消", role: .cancel) { newFolderName = "" }
                    Button("创建") {
                        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                        newFolderName = ""
                        guard !name.isEmpty else { return }
                        let parentID = store.activeFolderIDForCapture
                        Task { await store.createFolder(name: name, parentID: parentID) }
                    }
                } message: {
                    Text("新建文件夹将同步到已连接的云端后端。")
                }
            }
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $detailPresentation) { presentation in
            DetailCoverTransitionHost(
                store: store,
                initialAsset: presentation.initialAsset,
                allAssets: presentation.allAssets,
                origin: presentation.origin,
                initialInspectorTab: presentation.initialInspectorTab,
                openInspectorImmediately: presentation.openInspectorImmediately,
                initialDocumentMode: presentation.initialDocumentMode,
                initialDiffComparePair: presentation.initialDiffComparePair,
                zoomNamespace: previewZoomNamespace,
                onFilterByColor: { hex in
                    detailPresentation = nil
                    store.setColorFilter(hex)
                },
                onFilterByTag: { tag in
                    detailPresentation = nil
                    Task { @MainActor in
                        if store.hasUnsavedActiveMoodboard {
                            try? await Task.sleep(for: .milliseconds(350))
                        }
                        store.requestLeaveActiveMoodboard(.filterByTag(tag)) {
                            store.selectScope(.tag(tag))
                            if horizontalSizeClass != .regular {
                                isBottomSearchExpanded = false
                                compactTab = .library
                            }
                        }
                    }
                }
            )
        }
        .mobileTitleFileRenameConfirmation(store: store, enabled: detailPresentation == nil)
        .alert("情绪板尚未保存", isPresented: $store.isMoodboardLeaveConfirmPresented) {
            Button("重试保存") {
                Task { await store.retrySaveAndCompletePendingMoodboardLeave() }
            }
            Button("放弃修改", role: .destructive) {
                store.discardChangesAndCompletePendingMoodboardLeave()
            }
            Button("留在此处", role: .cancel) {
                store.cancelPendingMoodboardLeave()
            }
        } message: {
            Text("最新修改尚未保存到素材库（\(store.moodboardLeaveErrorSummary)）。离开将丢失未保存的修改。")
        }
        .alert("新建文件夹", isPresented: $showNewFolderAlert) {
            TextField("文件夹名称", text: $newFolderName)
            Button("取消", role: .cancel) { newFolderName = "" }
            Button("创建") {
                let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                newFolderName = ""
                guard !name.isEmpty else { return }
                let parentID = store.activeFolderIDForCapture
                Task { await store.createFolder(name: name, parentID: parentID) }
            }
        } message: {
            Text("新建文件夹将通过已连接的云端后端双向同步到 Mac 与 Windows。")
        }
        .onChange(of: store.scope) { _, nextScope in
            if case .folder(let id) = nextScope {
                rememberedFolderID = id
            }
        }
    }

    // MARK: - iPad Regular Layout (Apple Photos-Aligned Full-Bleed Liquid Glass + Adaptive Sidebar)

    private var regularIPadShell: some View {
        NavigationSplitView(columnVisibility: $splitVisibility) {
            SidebarNavigationView(
                store: store,
                isCompactSheet: false,
                onSelectScope: { requestScopeChange($0) },
                onOpenSyncSettings: { openIPadSettings(jumpToSync: false) },
                onCreateFolder: { showNewFolderAlert = true },
                onCreateMoodboard: { isCreateBoardSheetPresented = true }
            )
            .navigationTitle("Charkle")
            .navigationSplitViewColumnWidth(min: 268, ideal: 296, max: 340)
        } detail: {
            NavigationStack {
                Group {
                    switch store.scope {
                    case .inbox:
                        InboxTriageView(
                            store: store,
                            zoomNamespace: previewZoomNamespace,
                            onOpenAsset: { asset, origin in openAsset(asset, from: origin) },
                            onOpenDiff: { asset, baseID, targetID, origin in
                                openAssetDiff(asset, baseID: baseID, targetID: targetID, from: origin)
                            },
                            onFindSimilar: { asset, origin in openAsset(asset, from: origin, inspectorTab: .similar, openInspector: true) },
                            onOpenCapture: { isCapturePresented = true }
                        )
                        .navigationTitle("收件箱")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItemGroup(placement: .topBarTrailing) {
                                Button {
                                    Task { await store.captureFromPasteboard() }
                                } label: {
                                    Label("粘贴收藏", systemImage: "doc.on.clipboard")
                                }
                                Button {
                                    isCapturePresented = true
                                } label: {
                                    Label("采集素材", systemImage: "plus")
                                }
                            }
                        }
                    case .moodboardsHome:
                        MoodboardsListView(
                            store: store,
                            onOpenBoard: { openBoard($0) }
                        )
                    case .moodboard(let boardID):
                        MoodboardStudioView(
                            store: store,
                            boardID: boardID,
                            onOpenAsset: { openAsset($0, from: .moodboard) },
                            onRevealAssetInLibrary: { revealAssetInLibrary($0, sourceBoardID: boardID) }
                        )
                    case .pinterest:
                        PinterestExploreMobileView(
                            store: store,
                            controller: store.pinterestController,
                            onToggleSidebar: {
                                withAnimation(MobileMotion.drawerEase) {
                                    splitVisibility = (splitVisibility == .detailOnly) ? .all : .detailOnly
                                }
                            }
                        )
                        .toolbar(.hidden, for: .navigationBar)
                    default:
                        MasonryGalleryView(
                            store: store,
                            isCompact: false,
                            showPhotosFloatingHeader: true,
                            focusSearchTrigger: iPadSearchFocusTrigger,
                            zoomNamespace: previewZoomNamespace,
                            zoomOrigin: .library,
                            onOpenAsset: { openAsset($0, from: .library) },
                            onOpenDiff: { asset, baseID, targetID in
                                openAssetDiff(asset, baseID: baseID, targetID: targetID, from: .library)
                            },
                            onFindSimilar: { openAsset($0, from: .library, inspectorTab: .similar, openInspector: true) },
                            onOpenCapture: { presentCapture(.general) },
                            onOpenCapturePhotos: { presentCapture(.photos) },
                            onOpenCaptureLink: { presentCapture(.link) },
                            onOpenSyncSettings: { openIPadSettings(jumpToSync: true) },
                            onOpenFolders: nil,
                            onToggleSidebar: {
                                withAnimation(MobileMotion.drawerEase) {
                                    splitVisibility = (splitVisibility == .detailOnly) ? .all : .detailOnly
                                }
                            },
                            isSidebarVisible: splitVisibility != .detailOnly,
                            onPasteCapture: {
                                Task { await store.captureFromPasteboard() }
                            },
                            onSyncNow: {
                                if store.hasConnectedCloudBackend {
                                    Task { await store.syncNow(quiet: false) }
                                } else {
                                    openIPadSettings(jumpToSync: true)
                                }
                            }
                        )
                        .toolbar(.hidden, for: .navigationBar)
                    }
                }
            }
            .background {
                // Keep hardware keyboard shortcuts active even when the floating gallery header retracts
                HStack(spacing: 0) {
                    Button("") {
                        iPadSearchFocusTrigger &+= 1
                    }
                    .keyboardShortcut("f", modifiers: .command)

                    Button("") {
                        Task { await store.captureFromPasteboard() }
                    }
                    .keyboardShortcut("v", modifiers: [.command, .shift])

                    Button("") {
                        isCapturePresented = true
                    }
                    .keyboardShortcut("n", modifiers: .command)

                    Button("") {
                        if store.hasConnectedCloudBackend {
                            Task { await store.syncNow(quiet: false) }
                        } else {
                            openIPadSettings(jumpToSync: true)
                        }
                    }
                    .keyboardShortcut("r", modifiers: .command)

                    Button("") {
                        withAnimation(MobileMotion.drawerEase) {
                            splitVisibility = (splitVisibility == .detailOnly) ? .all : .detailOnly
                        }
                    }
                    .keyboardShortcut("s", modifiers: [.command, .option])

                    Button("") {
                        if let targetID = store.nextRecentFolderTarget(),
                           let folder = store.folders.first(where: { $0.id == targetID }) {
                            requestScopeChange(.folder(targetID), afterSwitchToast: "已切换到「\(folder.name)」")
                        } else {
                            store.showToast("打开过至少两个文件夹后，可用 ⌃Tab 快速来回切换", tone: .info)
                        }
                    }
                    .keyboardShortcut(.tab, modifiers: .control)

                    Button("") {
                        store.setGalleryLayoutMode(.verticalMasonry, rememberForCurrentScope: true)
                    }
                    .keyboardShortcut("1", modifiers: .command)

                    Button("") {
                        store.setGalleryLayoutMode(.compactList, rememberForCurrentScope: true)
                    }
                    .keyboardShortcut("5", modifiers: .command)
                }
                .opacity(0.001)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    // MARK: - iPhone Compact Layout (Liquid Glass Morphing Bottom Bar — Scheme A)

    private var compactIPhoneShell: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                compactTabSlot(.library) {
                NavigationStack {
                    MasonryGalleryView(
                        store: store,
                        isCompact: true,
                        showPhotosFloatingHeader: true,
                        isTabActive: compactTab == .library,
                        zoomNamespace: previewZoomNamespace,
                        zoomOrigin: .library,
                        onOpenAsset: { openAsset($0, from: .library) },
                        onOpenDiff: { asset, baseID, targetID in
                            openAssetDiff(asset, baseID: baseID, targetID: targetID, from: .library)
                        },
                        onFindSimilar: { openAsset($0, from: .library, inspectorTab: .similar, openInspector: true) },
                        onOpenCapture: { presentCapture(.general) },
                        onOpenCapturePhotos: { presentCapture(.photos) },
                        onOpenCaptureLink: { presentCapture(.link) },
                        onOpenSyncSettings: { openCompactSettings(jumpToSync: true) },
                        onOpenFolders: { isFolderDrawerPresented = true }
                    )
                    .toolbar(.hidden, for: .navigationBar)
                }
            }

            if visitedCompactTabs.contains(.inbox) {
                compactTabSlot(.inbox) {
                    NavigationStack {
                        InboxTriageView(
                            store: store,
                            zoomNamespace: previewZoomNamespace,
                            onOpenAsset: { asset, origin in openAsset(asset, from: origin) },
                            onOpenDiff: { asset, baseID, targetID, origin in
                                openAssetDiff(asset, baseID: baseID, targetID: targetID, from: origin)
                            },
                            onFindSimilar: { asset, origin in openAsset(asset, from: origin, inspectorTab: .similar, openInspector: true) },
                            onOpenCapture: { isCapturePresented = true }
                        )
                        .charkleScrollEdgeSoft(for: .bottom)
                        .navigationTitle("收件箱")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button {
                                    isCapturePresented = true
                                } label: {
                                    Image(systemName: "plus")
                                }
                            }
                        }
                    }
                }
            }

            if visitedCompactTabs.contains(.moodboards) {
                compactTabSlot(.moodboards) {
                    NavigationStack(path: $moodboardPath) {
                        MoodboardsListView(
                            store: store,
                            onOpenBoard: { boardID in
                                moodboardPath.append(boardID)
                            }
                        )
                        .charkleScrollEdgeSoft(for: .bottom)
                        .navigationDestination(for: UUID.self) { boardID in
                            MoodboardStudioView(
                                store: store,
                                boardID: boardID,
                                onOpenAsset: { openAsset($0, from: .moodboard) },
                                onRevealAssetInLibrary: { revealAssetInLibrary($0, sourceBoardID: boardID) },
                                onRequestBack: { requestPopCompactBoard() }
                            )
                        }
                    }
                    .onChange(of: moodboardPath) { _, path in
                        if path.isEmpty {
                            store.deactivateMoodboardSessionIfClean()
                        }
                    }
                }
            }

            if visitedCompactTabs.contains(.search) {
                compactTabSlot(.search) {
                    NavigationStack {
                        Group {
                            if searchTabIsPinterest {
                                PinterestExploreMobileView(
                                    store: store,
                                    controller: store.pinterestController,
                                    isTabActive: compactTab == .search && searchTabIsPinterest,
                                    onSwitchToLibrarySearch: {
                                        searchTabIsPinterest = false
                                        searchScopeMode = .all
                                        isBottomSearchExpanded = true
                                    }
                                )
                                .toolbar(.hidden, for: .navigationBar)
                            } else {
                                VisualSearchTabView(
                                    store: store,
                                    isTabActive: compactTab == .search && !searchTabIsPinterest,
                                    zoomNamespace: previewZoomNamespace,
                                    onOpenAsset: { openAsset($0, from: .visualSearch) },
                                    onFindSimilar: { openAsset($0, from: .visualSearch, inspectorTab: .similar, openInspector: true) },
                                    onNavigateToScope: { scope in navigateToScope(scope) },
                                    onOpenBoard: { openBoard($0) },
                                    onOpenPinterestSpace: {
                                        searchScopeMode = .pinterest
                                        searchTabIsPinterest = true
                                    },
                                    externalSearchBarActive: isBottomSearchExpanded,
                                    searchScopeMode: searchScopeMode,
                                    activeFolderScopeTitle: activeFolderScopeTitle,
                                    onClearFolderScope: {
                                        applySearchScopeMode(.all)
                                    },
                                    onSelectFolderScope: { useCurrentFolder in
                                        applySearchScopeMode(useCurrentFolder ? .currentFolder : .all)
                                    }
                                )
                                .navigationTitle("搜图")
                                .navigationBarTitleDisplayMode(.inline)
                            }
                        }
                    }
                }
            }

            if visitedCompactTabs.contains(.settings) {
                compactTabSlot(.settings) {
                    NavigationStack(path: $settingsPath) {
                        MobileSettingsView(store: store, showDoneButton: false)
                    }
                }
            }
            }
            // Full-bleed scroll behind floating glass with automatic bottom clearance for ScrollView / Form / List
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear
                    .frame(height: showsCompactBottomBar ? 74 : 0)
                    .allowsHitTesting(false)
            }
            // Isolate Library / Inbox / Moodboards / Search tab slots from `.keyboard` safe-area
            // resizing so dismissing or presenting the keyboard never triggers a synchronous
            // multi-thousand-card relayout hitch, while Settings forms retain native avoidance.
            .ignoresSafeArea(compactTab == .settings ? [] : .keyboard, edges: .bottom)

            if showsCompactBottomBar {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    CompactKeyboardFloatingDock(dockMinimizeController: dockMinimizeController) {
                        LiquidGlassMorphingTabBar(
                            store: store,
                            dockMinimizeController: dockMinimizeController,
                            activeTab: $compactTab,
                            lastPrimaryTab: $lastPrimaryTab,
                            isSearchExpanded: $isBottomSearchExpanded,
                            searchScopeMode: $searchScopeMode,
                            onOpenDirectoryAndFilters: {
                                isFolderDrawerPresented = true
                            },
                            onSelectSettings: {
                                openCompactSettings(jumpToSync: false)
                            }
                        )
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .zIndex(20)
            }
        }
        .environment(\.mobileDockMinimizeController, dockMinimizeController)
        .animation(MobileMotion.accessible(MobileMotion.enterSm, reduced: reduceMotion), value: showsCompactBottomBar)
        .onChange(of: showsCompactBottomBar) { _, visible in
            if !visible {
                dockMinimizeController.expand()
            }
        }
        .onChange(of: compactTab) { previousTab, next in
            visitedCompactTabs.insert(next)
            dockMinimizeController.expand()
            switch next {
            case .library:
                lastPrimaryTab = .library
                isBottomSearchExpanded = false
                if let restoredScope = savedLibraryScopeBeforeSearch {
                    savedLibraryScopeBeforeSearch = nil
                    if store.scope != restoredScope {
                        store.selectScope(restoredScope)
                    }
                } else if store.scope == .inbox || isMoodboardScope(store.scope) {
                    store.selectScope(.allItems)
                }
            case .inbox:
                lastPrimaryTab = .inbox
                savedLibraryScopeBeforeSearch = nil
                isBottomSearchExpanded = false
            case .moodboards:
                lastPrimaryTab = .moodboards
                savedLibraryScopeBeforeSearch = nil
                isBottomSearchExpanded = false
            case .search:
                if previousTab == .library && savedLibraryScopeBeforeSearch == nil {
                    savedLibraryScopeBeforeSearch = store.scope
                    if case .folder(let folderID) = store.scope {
                        rememberedFolderID = folderID
                    }
                }
                if searchScopeMode == .currentFolder {
                    if let folderID = rememberedFolderID ?? store.activeFolderIDForCapture {
                        if store.scope != .folder(folderID) {
                            store.selectScope(.folder(folderID))
                        }
                    } else {
                        searchScopeMode = .all
                        if store.scope != .allItems {
                            store.selectScope(.allItems)
                        }
                    }
                } else if !searchTabIsPinterest && store.scope != .allItems {
                    // Full-library search must query the entire library instead of silently inheriting
                    // the active folder/tag/smart-folder scope from the Library tab.
                    store.selectScope(.allItems)
                }
            case .settings:
                isBottomSearchExpanded = false
                Task { await store.loadSyncAndStorageState() }
            }
        }
    }

    @ViewBuilder
    private func compactTabSlot<Content: View>(_ tab: CompactTab, @ViewBuilder content: () -> Content) -> some View {
        let isActive = compactTab == tab
        content()
            .opacity(isActive ? 1 : 0)
            .allowsHitTesting(isActive)
            .accessibilityHidden(!isActive)
            .zIndex(isActive ? 1 : 0)
    }

    // MARK: - Navigation & Search Scope Routing

    private func openIPadSettings(jumpToSync: Bool) {
        openIPadSettings(path: jumpToSync ? [.sync] : [])
    }

    private func openIPadSettings(path: [MobileSettingsRoute]) {
        settingsSheetPath = path
        isSettingsSheetPresented = true
    }

    private func openCompactSettings(jumpToSync: Bool) {
        openCompactSettings(path: jumpToSync ? [.sync] : [])
    }

    private func openCompactSettings(path: [MobileSettingsRoute]) {
        visitedCompactTabs.insert(.settings)
        isBottomSearchExpanded = false
        settingsPath = path
        compactTab = .settings
    }

    /// Deep link from a toast action (e.g. 「去设置」 when AI tagging is not configured): closes the preview
    /// first so the settings page is not hidden behind the full-screen cover.
    private func openSettings(at route: MobileSettingsRoute) {
        let open = {
            if horizontalSizeClass == .regular {
                openIPadSettings(path: [route])
            } else {
                store.requestLeaveActiveMoodboard(.openSettingsRoute(route)) {
                    openCompactSettings(path: [route])
                }
            }
        }
        guard detailPresentation != nil else {
            open()
            return
        }
        detailPresentation = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            open()
        }
    }

    private var floatingBaseBottomPadding: CGFloat {
        if store.isMultiSelectMode { return 68 }
        return horizontalSizeClass == .regular ? 24 : (showsCompactBottomBar ? 82 : 24)
    }

    private func applySearchScopeMode(_ mode: MobileSearchScopeMode) {
        searchScopeMode = mode
        switch mode {
        case .all:
            searchTabIsPinterest = false
            if store.scope != .allItems {
                store.selectScope(.allItems)
            }
        case .color:
            searchTabIsPinterest = false
            if store.scope == .inbox || store.scope == .trash || isMoodboardScope(store.scope) {
                store.selectScope(.allItems)
            }
        case .currentFolder:
            searchTabIsPinterest = false
            if let folderID = rememberedFolderID ?? store.activeFolderIDForCapture {
                store.selectScope(.folder(folderID))
            } else {
                store.showToast("请先在「目录与筛选」中选择一个文件夹，当前仍按全库搜图", tone: .info)
            }
        case .pinterest:
            searchTabIsPinterest = true
        }
    }

    private func isMoodboardScope(_ scope: MobileScope) -> Bool {
        switch scope {
        case .moodboardsHome, .moodboard: return true
        default: return false
        }
    }

    private func requestScopeChange(_ next: MobileScope, afterSwitchToast: String? = nil) {
        guard store.scope != next else { return }
        store.requestLeaveActiveMoodboard(.selectScope(next)) {
            store.selectScope(next)
            if let afterSwitchToast {
                store.showToast(afterSwitchToast, tone: .info)
            }
        }
    }

    private func requestPopCompactBoard() {
        store.requestLeaveActiveMoodboard(.popCompactBoard) {
            if !moodboardPath.isEmpty {
                moodboardPath.removeLast()
            }
        }
    }

    private func navigateToScope(_ scope: MobileScope) {
        if horizontalSizeClass == .regular {
            requestScopeChange(scope)
            return
        }
        if case .moodboard(let id) = scope, compactTab == .moodboards, moodboardPath.last == id {
            return
        }
        store.requestLeaveActiveMoodboard(.navigateCompactScope(scope)) {
            performNavigateToScope(scope)
        }
    }

    private func performNavigateToScope(_ scope: MobileScope) {
        switch scope {
        case .inbox:
            compactTab = .inbox
        case .moodboardsHome:
            moodboardPath.removeAll()
            compactTab = .moodboards
        case .moodboard(let id):
            moodboardPath = [id]
            compactTab = .moodboards
        case .pinterest:
            searchScopeMode = .pinterest
            searchTabIsPinterest = true
            isBottomSearchExpanded = true
            compactTab = .search
        default:
            savedLibraryScopeBeforeSearch = nil
            if case .folder(let id) = scope {
                rememberedFolderID = id
            }
            store.selectScope(scope)
            isBottomSearchExpanded = false
            compactTab = .library
        }
    }

    private func openBoard(_ id: UUID) {
        let alreadyShowingBoard = horizontalSizeClass == .regular
            ? store.scope == .moodboard(id)
            : (compactTab == .moodboards && moodboardPath.last == id)
        if alreadyShowingBoard { return }
        store.requestLeaveActiveMoodboard(.openBoard(id)) {
            performOpenBoard(id)
        }
    }

    private func performOpenBoard(_ id: UUID) {
        if horizontalSizeClass == .regular {
            store.selectScope(.moodboard(id))
        } else {
            isBottomSearchExpanded = false
            compactTab = .moodboards
            if moodboardPath.last != id {
                moodboardPath.append(id)
            }
        }
    }

    private func revealAssetInLibrary(_ assetID: UUID, sourceBoardID: UUID? = nil) {
        if let sourceBoardID {
            store.requestLeaveActiveMoodboard(.revealAssetInLibrary(assetID, sourceBoardID)) {
                performRevealAssetInLibrary(assetID, sourceBoardID: sourceBoardID)
            }
        } else {
            performRevealAssetInLibrary(assetID, sourceBoardID: nil)
        }
    }

    private func performRevealAssetInLibrary(_ assetID: UUID, sourceBoardID: UUID?) {
        Task {
            guard let result = await store.revealAssetInLibrary(assetID: assetID) else { return }
            if horizontalSizeClass != .regular {
                isBottomSearchExpanded = false
                compactTab = .library
            }
            if let sourceBoardID {
                store.showToast(
                    "已定位到「\(result.locationLabel)」",
                    tone: .info,
                    actionTitle: "返回情绪板",
                    onAction: {
                        openBoard(sourceBoardID)
                    }
                )
            } else {
                store.showToast("已定位到「\(result.locationLabel)」", tone: .info)
            }
        }
    }

    private func openAsset(
        _ asset: AssetRecord,
        from origin: PreviewZoomOrigin,
        inspectorTab: AssetDetailView.DetailInspectorTab = .info,
        openInspector: Bool = false,
        documentMode: MobileDocumentStageMode = .read,
        diffComparePair: (baseID: UUID, targetID: UUID)? = nil
    ) {
        Task { await store.engine.markAssetOpened(id: asset.id) }
        if !openInspector, documentMode == .read, asset.mobileOpensExternallyOnTap, let url = asset.externalWebURL {
            UIApplication.shared.open(url)
            return
        }
        let repID = store.primaryVersionAsset(for: asset).id
        let contextAssets: [AssetRecord]
        if (origin == .inboxTriage || origin == .inboxGrid),
           store.inboxAssets.contains(where: { $0.id == asset.id || $0.id == repID }) {
            contextAssets = store.inboxAssets.map { ($0.id == repID && $0.id != asset.id) ? asset : $0 }
        } else if store.assets.contains(where: { $0.id == asset.id || $0.id == repID }) {
            contextAssets = store.assets.map { ($0.id == repID && $0.id != asset.id) ? asset : $0 }
        } else {
            contextAssets = [asset]
        }
        detailPresentation = DetailPresentation(
            id: UUID(),
            initialAsset: asset,
            allAssets: contextAssets,
            origin: origin,
            initialInspectorTab: inspectorTab,
            openInspectorImmediately: openInspector,
            initialDocumentMode: documentMode,
            initialDiffComparePair: diffComparePair
        )
    }

    private func openAssetDiff(
        _ asset: AssetRecord,
        baseID: UUID,
        targetID: UUID,
        from origin: PreviewZoomOrigin
    ) {
        let targetAsset = store.liveAsset(id: targetID) ?? asset
        openAsset(
            targetAsset,
            from: origin,
            documentMode: .diff,
            diffComparePair: (baseID: baseID, targetID: targetID)
        )
    }
}

// MARK: - Shared Feedback Overlays

/// The store's toast. Rendered by the shell and again inside the full-screen preview, which would otherwise
/// cover it (and its action, e.g.「撤销」or「去设置」).
private struct ShellToastBanner: View {
    @Bindable var store: MobileAppStore
    let toast: MobileToast

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let iconName: String
        let iconColor: Color
        switch toast.tone {
        case .info:
            iconName = "info.circle.fill"
            iconColor = MobileTheme.accent(for: colorScheme)
        case .success:
            iconName = "checkmark.circle.fill"
            iconColor = MobileTheme.positive(for: colorScheme)
        case .warning:
            iconName = "exclamationmark.triangle.fill"
            iconColor = MobileTheme.warning(for: colorScheme)
        case .error:
            iconName = "xmark.octagon.fill"
            iconColor = MobileTheme.destructive(for: colorScheme)
        }

        return HStack(spacing: MobileTheme.Space.sm) {
            Image(systemName: iconName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(iconColor)
            Text(toast.message)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(toast.lineLimit)
            if let actionTitle = toast.actionTitle, let onAction = toast.onAction {
                Button(actionTitle) {
                    MobileHaptics.light()
                    store.dismissToast()
                    onAction()
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(MobileTheme.accentButtonFill(for: colorScheme), in: Capsule())
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .charkleFloatingCapsule(interactive: toast.actionTitle != nil)
    }
}

/// Batch AI tagging progress with「停止」, visible from every page and inside the full-screen preview.
private struct ShellRetagProgressCapsule: View {
    @Bindable var store: MobileAppStore

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: MobileTheme.Space.sm) {
            ProgressView()
                .controlSize(.small)
            Text("\(store.enrichEngineLabel) \(store.enrichCompletedCount)/\(store.enrichTotalCount)")
                .font(.system(size: 13.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
            Button("停止") {
                MobileHaptics.light()
                store.cancelRetagging()
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(MobileTheme.destructive(for: colorScheme))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(MobileTheme.destructive(for: colorScheme).opacity(0.12), in: Capsule())
            .buttonStyle(.plain)
            .accessibilityLabel("停止 AI 打标")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .charkleFloatingCapsule(interactive: true)
        .accessibilityElement(children: .contain)
    }
}

private struct ShellSubjectCutoutProgressCapsule: View {
    let store: MobileAppStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: MobileTheme.Space.sm) {
            if store.cutoutTotalCount > 0 {
                ProgressView(value: Double(store.cutoutCompletedCount), total: Double(store.cutoutTotalCount))
                    .progressViewStyle(.linear)
                    .frame(width: 32)
                    .accessibilityHidden(true)
                Text("正在提取主体 \(store.cutoutCompletedCount)/\(store.cutoutTotalCount)")
                    .monospacedDigit()
            } else {
                ProgressView().controlSize(.small)
                Text("正在准备提取主体")
            }
            Button("停止") {
                MobileHaptics.light()
                store.cancelSubjectCutouts()
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(MobileTheme.destructive(for: colorScheme))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(MobileTheme.destructive(for: colorScheme).opacity(0.12), in: Capsule())
            .buttonStyle(.plain)
            .disabled(!store.canCancelSubjectCutouts)
            .accessibilityLabel("停止提取主体")
        }
        .font(.system(size: 13.5, weight: .medium))
        .lineLimit(1)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .charkleFloatingCapsule(interactive: true)
        .accessibilityElement(children: .contain)
    }
}

/// Toast and progress for the full-screen preview, below its top bar so the bottom controls stay free.
private struct DetailFeedbackOverlay: View {
    @Bindable var store: MobileAppStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: MobileTheme.Space.sm) {
            if let toast = store.toast {
                ShellToastBanner(store: store, toast: toast)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if store.isEnrichingTags {
                ShellRetagProgressCapsule(store: store)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if store.showsSubjectCutoutProgress {
                ShellSubjectCutoutProgressCapsule(store: store)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, MobileTheme.Space.lg)
        .padding(.top, 60)
        .animation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion), value: store.toast?.id)
        .animation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion), value: store.isEnrichingTags)
        .animation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion), value: store.showsSubjectCutoutProgress)
    }
}

/// Isolates the active preview asset ID inside the presented `fullScreenCover` so swiping
/// left/right in `AssetDetailView` keeps `.navigationTransition(.zoom)` dismissal synced
/// without re-rendering `RootShellView` or the underlying `MasonryGalleryView` on every swipe.
private struct DetailCoverTransitionHost: View {
    @Bindable var store: MobileAppStore
    let initialAsset: AssetRecord
    let allAssets: [AssetRecord]
    let origin: PreviewZoomOrigin
    let initialInspectorTab: AssetDetailView.DetailInspectorTab
    let openInspectorImmediately: Bool
    let initialDocumentMode: MobileDocumentStageMode
    let initialDiffComparePair: (baseID: UUID, targetID: UUID)?
    let zoomNamespace: Namespace.ID
    let onFilterByColor: (String) -> Void
    let onFilterByTag: (String) -> Void

    @State private var activeAssetID: UUID

    init(
        store: MobileAppStore,
        initialAsset: AssetRecord,
        allAssets: [AssetRecord],
        origin: PreviewZoomOrigin,
        initialInspectorTab: AssetDetailView.DetailInspectorTab,
        openInspectorImmediately: Bool,
        initialDocumentMode: MobileDocumentStageMode = .read,
        initialDiffComparePair: (baseID: UUID, targetID: UUID)? = nil,
        zoomNamespace: Namespace.ID,
        onFilterByColor: @escaping (String) -> Void,
        onFilterByTag: @escaping (String) -> Void
    ) {
        self.store = store
        self.initialAsset = initialAsset
        self.allAssets = allAssets
        self.origin = origin
        self.initialInspectorTab = initialInspectorTab
        self.openInspectorImmediately = openInspectorImmediately
        self.initialDocumentMode = initialDocumentMode
        self.initialDiffComparePair = initialDiffComparePair
        self.zoomNamespace = zoomNamespace
        self.onFilterByColor = onFilterByColor
        self.onFilterByTag = onFilterByTag
        _activeAssetID = State(initialValue: initialAsset.id)
    }

    private var zoomAnchorAssetID: UUID {
        if let live = store.liveAsset(id: activeAssetID), live.richMetadata?.versionStack != nil {
            let rep = store.primaryVersionAsset(for: live)
            if store.assets.contains(where: { $0.id == rep.id })
                || store.inboxAssets.contains(where: { $0.id == rep.id }) {
                return rep.id
            }
        }
        return activeAssetID
    }

    var body: some View {
        AssetDetailView(
            store: store,
            initialAsset: initialAsset,
            allAssets: allAssets,
            initialInspectorTab: initialInspectorTab,
            openInspectorImmediately: openInspectorImmediately,
            initialDocumentMode: initialDocumentMode,
            initialDiffComparePair: initialDiffComparePair,
            onCurrentAssetChanged: { nextID in
                if activeAssetID != nextID {
                    activeAssetID = nextID
                }
            },
            onFilterByColor: onFilterByColor,
            onFilterByTag: onFilterByTag
        )
        .navigationTransition(
            .zoom(
                sourceID: PreviewZoomSourceID(origin: origin, assetID: zoomAnchorAssetID),
                in: zoomNamespace
            )
        )
        .overlay(alignment: .top) {
            DetailFeedbackOverlay(store: store)
        }
    }
}

/// Leaf wrapper that owns `MobileKeyboardObserver` so UIKit keyboard frame animations only
/// re-evaluate the floating bottom dock — never `RootShellView` or its mounted tab stacks.
private struct CompactKeyboardFloatingDock<Content: View>: View {
    let dockMinimizeController: MobileDockMinimizeController
    @State private var keyboardObserver = MobileKeyboardObserver()
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(.bottom, keyboardObserver.bottomOverlap)
            .onChange(of: keyboardObserver.isVisible) { _, visible in
                dockMinimizeController.setKeyboardVisible(visible)
            }
    }
}
