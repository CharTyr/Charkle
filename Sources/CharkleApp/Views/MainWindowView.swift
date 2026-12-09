import AppKit
import CharkleCanvas
import CharkleCore
import SwiftUI
import UniformTypeIdentifiers

/// Gallery-First primary window shell with restrained Apple Liquid Glass floating islands,
/// soft scroll edge fade, unified inline token search + filter popover, Inbox Triage bar,
/// Moodboards Home, Dual-Mode Moodboard Studio, adaptive Inspector, Quick Look continuity, and Jump Anywhere.
public struct MainWindowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private enum MoodboardsHomeSort: String, CaseIterable {
        case updatedAt
        case title
        case itemCount

        var label: String {
            switch self {
            case .updatedAt: "最近更新"
            case .title: "名称"
            case .itemCount: "内容数量"
            }
        }
    }

    public let coordinator: AppCoordinatorStore
    public let library: LibraryStore
    public let moodboards: MoodboardStore
    public let syncAndAI: SyncAndAIStore
    public let quickstartHints: QuickstartHintStore
    public let onToggleNotch: () -> Void
    public let onCaptureArea: () -> Void
    public let onCollectClipboard: () -> Void
    public let onChooseFiles: () -> Void
    public let onSyncHotkeysEnabled: (Bool) -> Void
    public let onSyncDefaultNotchTarget: (NotchTargetMode) -> Void
    public let onEnterMinimalCaptureMode: () -> Void
    public let onImportMaterialPackage: () -> Void
    public let onImportPureRef: () -> Void
    public let onAppReady: () -> Void

    @Namespace private var heroNamespace

    @State private var searchDraft: String = ""
    @State private var pinterestController = PinterestExploreController()
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var colorToleranceDebounceTask: Task<Void, Never>?
    @State private var isSidebarVisible: Bool = true
    @State private var quickBatchTagDraft: String = ""
    @State private var showBatchTagPopover: Bool = false
    @State private var pendingPermanentDeleteIDs: [UUID] = []
    @State private var pendingPermanentDeleteIsEmptyTrash: Bool = false
    @State private var showCreateSubfolderPopover: Bool = false
    @State private var subfolderNameDraft: String = ""
    @State private var showInboxBatchTriageSheet: Bool = false
    @State private var selectedTriageIDs: Set<UUID> = []
    @State private var galleryViewportWidth: CGFloat = 960
    @State private var multiSelectPillHeight: CGFloat = 44
    @State private var windowContentWidth: CGFloat = 1280
    @State private var windowContentHeight: CGFloat = 800
    @State private var liveDraggedSidebarWidth: CGFloat? = nil
    @State private var sidebarDragStartWidth: CGFloat = AppCoordinatorStore.defaultSidebarWidth
    @State private var sidebarDragStartedCollapsed: Bool = false
    @State private var isSidebarDividerHovered: Bool = false
    @State private var isDraggingSidebarDivider: Bool = false
    @State private var liveDraggedInspectorWidth: CGFloat? = nil
    @State private var inspectorDragStartWidth: CGFloat = AppCoordinatorStore.defaultInspectorWidth
    @State private var isInspectorDividerHovered: Bool = false
    @State private var isDraggingInspectorDivider: Bool = false
    @State private var isInboxTrashHovered: Bool = false
    @State private var moodboardPasteAndMoveRequest: (id: UUID, pasteboardChangeCount: Int, mode: LocalImportMode)?
    @State private var moodboardsHomeSearch: String = ""
    @State private var moodboardsHomeSort: MoodboardsHomeSort = .updatedAt
    @State private var renamingHomeBoard: MoodboardSummary?
    @State private var renameHomeBoardDraft: String = ""
    @State private var pendingDeleteHomeBoard: MoodboardSummary?
    @State private var homeDropTargetedBoardID: UUID?
    @State private var hasShownQuickstartEmptyCardOnce: Bool = false
    @State private var quickstartCardEntranceDelayMs: Int = 0
    @State private var quickstartCardShouldStagger: Bool = true
    @State private var isQuickstartCardOnScreen: Bool = false
    @FocusState private var isSubfolderFieldFocused: Bool

    private var activeAccent: Color {
        CharkleTheme.accent(for: colorScheme, source: coordinator.accentSource)
    }

    private var effectiveExpandedSidebarWidth: CGFloat {
        AppCoordinatorStore.clampedSidebarWidth(
            liveDraggedSidebarWidth ?? coordinator.sidebarWidth,
            windowWidth: windowContentWidth,
            isInspectorVisible: coordinator.isInspectorVisible
                && coordinator.selectedDestination != .pinterest
                && coordinator.selectedDestination != .moodboardsHome,
            inspectorWidth: liveDraggedInspectorWidth ?? coordinator.inspectorWidth
        )
    }

    private var effectiveSidebarTargetWidth: CGFloat {
        coordinator.isSidebarCollapsed
            ? AppCoordinatorStore.collapsedSidebarWidth
            : effectiveExpandedSidebarWidth
    }

    private var effectiveInspectorWidth: CGFloat {
        let sidebarOccupied: CGFloat = isSidebarVisible ? (effectiveSidebarTargetWidth + 1) : 0
        return AppCoordinatorStore.clampedInspectorWidth(
            liveDraggedInspectorWidth ?? coordinator.inspectorWidth,
            windowWidth: windowContentWidth,
            sidebarOccupiedWidth: sidebarOccupied
        )
    }

    private var isMainWorkspaceOverlayPresented: Bool {
        coordinator.isModalOverlayPresented || showInboxBatchTriageSheet
    }

    private var isBottomSelectionToolbarVisible: Bool {
        guard !isMainWorkspaceOverlayPresented else { return false }
        switch coordinator.selectedDestination {
        case .moodboardsHome, .moodboard, .pinterest:
            return false
        default:
            return library.selectedAssetIDs.count >= 2
        }
    }

    private var downloadActivityBottomClearance: CGFloat {
        if isBottomSelectionToolbarVisible {
            // Stack cleanly 12pt above the bottom-center multi-select pill (20pt bottom inset + pill height).
            return 20 + multiSelectPillHeight + 12
        }
        if !isMainWorkspaceOverlayPresented, case .moodboard = coordinator.selectedDestination {
            // Clear the moodboard bottom floating dock (16pt bottom inset + dock height + 12pt gap).
            return 80
        }
        return 16
    }

    private var isQuickstartHintOverlayPaused: Bool {
        isMainWorkspaceOverlayPresented
            || coordinator.isViewingMoodboard
            || coordinator.selectedDestination == .moodboardsHome
            || coordinator.selectedDestination == .pinterest
    }

    private var quickstartHintBottomClearance: CGFloat {
        if !library.originalDownloads.batches.isEmpty {
            return downloadActivityBottomClearance + 56
        }
        if isBottomSelectionToolbarVisible {
            return downloadActivityBottomClearance
        }
        return 20
    }

    /// Resolves the live menu shortcut for "快速跳转…" (including user macOS App Shortcuts overrides),
    /// falling back to `⌘J`.
    static func resolvedJumpAnywhereShortcut() -> String {
        if let mainMenu = NSApp?.mainMenu {
            for topItem in mainMenu.items {
                if let sub = topItem.submenu,
                   let match = sub.items.first(where: { $0.title == "快速跳转…" || $0.title == "快速跳转" }) {
                    let key = match.keyEquivalent.uppercased()
                    if !key.isEmpty {
                        let mods = match.keyEquivalentModifierMask
                        var parts = ""
                        if mods.contains(.control) { parts += "⌃" }
                        if mods.contains(.option) { parts += "⌥" }
                        if mods.contains(.shift) { parts += "⇧" }
                        if mods.contains(.command) { parts += "⌘" }
                        return parts + key
                    }
                }
            }
        }
        return "⌘J"
    }

    /// Identifies asset context menus across all gallery views (Masonry, Ring, Filmstrip, Compact)
    /// without matching main-menu bar, toolbar menus, or empty-canvas paste menus.
    static func isAssetContextMenu(_ menu: NSMenu) -> Bool {
        guard menu !== NSApp?.mainMenu, menu.supermenu == nil else { return false }
        let titles = Set(menu.items.map(\.title))
        let hasPreviewAction = titles.contains("快速预览") || titles.contains("在浏览器中打开")
        let hasOrganizeAction = titles.contains("移动到")
            || titles.contains("加入情绪板")
            || titles.contains("加入情绪板…")
            || titles.contains("移至废纸篓")
            || titles.contains("放回原处")
            || titles.contains("彻底删除")
        return hasPreviewAction && hasOrganizeAction
    }

    public init(
        coordinator: AppCoordinatorStore,
        library: LibraryStore,
        moodboards: MoodboardStore,
        syncAndAI: SyncAndAIStore,
        quickstartHints: QuickstartHintStore = QuickstartHintStore(),
        onToggleNotch: @escaping () -> Void,
        onCaptureArea: @escaping () -> Void,
        onCollectClipboard: @escaping () -> Void,
        onChooseFiles: @escaping () -> Void = {},
        onSyncHotkeysEnabled: @escaping (Bool) -> Void = { _ in },
        onSyncDefaultNotchTarget: @escaping (NotchTargetMode) -> Void = { _ in },
        onEnterMinimalCaptureMode: @escaping () -> Void = {},
        onImportMaterialPackage: @escaping () -> Void = {},
        onImportPureRef: @escaping () -> Void = {},
        onAppReady: @escaping () -> Void = {}
    ) {
        self.coordinator = coordinator
        self.library = library
        self.moodboards = moodboards
        self.syncAndAI = syncAndAI
        self.quickstartHints = quickstartHints
        self.onToggleNotch = onToggleNotch
        self.onCaptureArea = onCaptureArea
        self.onCollectClipboard = onCollectClipboard
        self.onChooseFiles = onChooseFiles
        self.onSyncHotkeysEnabled = onSyncHotkeysEnabled
        self.onSyncDefaultNotchTarget = onSyncDefaultNotchTarget
        self.onEnterMinimalCaptureMode = onEnterMinimalCaptureMode
        self.onImportMaterialPackage = onImportMaterialPackage
        self.onImportPureRef = onImportPureRef
        self.onAppReady = onAppReady
    }

    public var body: some View {
        if coordinator.isMinimalCaptureMode {
            Color.clear
                .frame(width: 1, height: 1)
                .task {
                    onAppReady()
                }
        } else {
            let pasteAndMoveAction: (@MainActor () -> Void)? = canPasteAndMove ? pasteAndMove : nil
            let pasteAndLinkAction: (@MainActor () -> Void)? = canPasteAndMove ? pasteAndLink : nil
            mainWorkspaceBody
                .focusedSceneValue(\.pasteAndMove, pasteAndMoveAction)
                .focusedSceneValue(\.pasteAndLink, pasteAndLinkAction)
        }
    }

    private var mainWorkspaceBody: some View {
        ZStack {
            // Native 3-pane studio layout (avoids macOS 26/27 NavigationSplitView + hiddenTitleBar
            // ScrollView safe-area hit-test vertical offset bug, ensuring 0px-accurate sidebar clicks).
            // Sidebar and Inspector keep deterministic fixed internal widths inside animated width slots
            // so rapid collapse/expand cycles never get stuck half-open or overflow past window bounds.
            HStack(spacing: 0) {
                let sidebarTargetWidth: CGFloat = effectiveSidebarTargetWidth
                SidebarView(
                    coordinator: coordinator,
                    library: library,
                    moodboards: moodboards,
                    expandedWidth: effectiveExpandedSidebarWidth,
                    isDraggingDivider: isDraggingSidebarDivider,
                    onImportMaterialPackage: onImportMaterialPackage,
                    onExportFolderToPureRef: { folder, openInPureRef in
                        exportFolderToPureRef(folder, openInPureRef: openInPureRef)
                    },
                    onOpenSmartDeduplication: { folderID in
                        withAnimation(CharkleMotion.accessible(CharkleMotion.enterMd, reduced: reduceMotion)) {
                            coordinator.presentSmartDeduplication(folderID: folderID)
                        }
                    },
                    onRequestEmptyTrash: {
                        requestEmptyTrash()
                    },
                    onSelectDestination: { dest in
                        navigate(to: dest)
                    },
                    onDropAssetsOntoFolder: { ids, folderID in
                        Task {
                            guard await library.moveAssets(ids, toFolderID: folderID) else {
                                coordinator.showToast(
                                    "移动失败：\(library.lastError ?? "请稍后重试")",
                                    icon: "exclamationmark.triangle",
                                    tone: .warning
                                )
                                return
                            }
                            let targetName = folderID.flatMap { library.folder(byID: $0)?.name } ?? "收件箱"
                            coordinator.showToast("已移动 \(ids.count) 项到「\(targetName)」", icon: "folder")
                        }
                    },
                    onDropExternalOntoFolder: { inputs, folderID, override in
                        handleExternalDrop(inputs, targetFolderID: folderID, override: override)
                    },
                    onDropAssetsOntoBoard: { ids, boardID in
                        let resolved = ids.compactMap { library.allAssetsByID[$0] }
                        Task {
                            guard await moodboards.addAssetsToSpecificBoard(boardID: boardID, assets: resolved) else {
                                coordinator.showToast("加入情绪板失败：\(moodboards.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                return
                            }
                            let title = moodboards.boards.first(where: { $0.id == boardID })?.title ?? "情绪板"
                            coordinator.showToast("已加入情绪板「\(title)」(\(resolved.count) 项)", icon: "rectangle.3.group")
                        }
                    },
                    onDropExternalOntoBoard: handleExternalDropOntoBoard
                )
                .frame(width: sidebarTargetWidth, alignment: .leading)
                .clipped()
                .contentShape(Rectangle())
                .background {
                    CharkleSidebarMaterialBackground()
                }
                .frame(minHeight: 0, maxHeight: .infinity)
                .opacity(isSidebarVisible ? 1 : 0)
                .frame(width: isSidebarVisible ? sidebarTargetWidth : 0, alignment: .trailing)
                .ignoresSafeArea(.container, edges: .top)
                .clipped()
                .contentShape(Rectangle())
                .allowsHitTesting(isSidebarVisible)
                .disabled(!isSidebarVisible)
                .accessibilityHidden(!isSidebarVisible)
                .zIndex(10)
                .layoutPriority(1)

                if isSidebarVisible {
                    sidebarResizeDivider
                        .ignoresSafeArea(.container, edges: .top)
                        .zIndex(20)
                        .layoutPriority(1)
                }

                centerWorkspace
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .background {
                        Color.clear
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                floor(max(240, proxy.size.width))
                            } action: { _, newWidth in
                                if abs(newWidth - galleryViewportWidth) >= 2 {
                                    galleryViewportWidth = newWidth
                                }
                            }
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .clipped()
                    .contentShape(Rectangle())
                    .zIndex(0)
                    .layoutPriority(0)

                let showRightInspector = coordinator.isInspectorVisible
                    && coordinator.selectedDestination != .pinterest
                    && coordinator.selectedDestination != .moodboardsHome
                if showRightInspector {
                    inspectorResizeDivider
                        .ignoresSafeArea(.container, edges: .top)
                        .zIndex(20)
                        .layoutPriority(1)
                }

                InspectorView(
                    coordinator: coordinator,
                    library: library,
                    moodboards: moodboards,
                    isActive: showRightInspector && coordinator.quickLookAssetID == nil,
                    panelWidth: effectiveInspectorWidth,
                    onCopyHex: { copyColorHex($0) },
                    onFilterByColor: { hex in
                        filterLibraryByColorFromCurrentContext(hex)
                    },
                    onOpenQuickLook: { asset in
                        openQuickLook(asset)
                    },
                    onRevealAssetInLibrary: { assetID in
                        revealAssetInLibrary(assetID)
                    },
                    onCopyBoardImage: {
                        copyCurrentBoardImage(options: MoodboardExportOptions(darkAppearance: colorScheme == .dark))
                    },
                    onSaveBoardImage: { fmt in
                        saveCurrentBoardImage(format: fmt, options: MoodboardExportOptions(darkAppearance: colorScheme == .dark))
                    },
                    onExportFigmaBundle: {
                        exportCurrentBoardToFigmaBundle(options: MoodboardExportOptions(darkAppearance: colorScheme == .dark))
                    },
                    onExportPureRef: {
                        exportCurrentBoardToPureRef(openInPureRef: false)
                    },
                    onOpenInPureRef: {
                        exportCurrentBoardToPureRef(openInPureRef: true)
                    },
                    onOpenFigmaPluginGuide: {
                        withAnimation(CharkleMotion.accessible(CharkleMotion.enterMd, reduced: reduceMotion)) {
                            coordinator.openSettings(tab: .extensions)
                        }
                    }
                )
                .frame(width: effectiveInspectorWidth)
                .frame(minHeight: 0, maxHeight: .infinity)
                .opacity(showRightInspector ? 1 : 0)
                .frame(width: showRightInspector ? effectiveInspectorWidth : 0, alignment: .leading)
                .ignoresSafeArea(.container, edges: .top)
                .clipped()
                .contentShape(Rectangle())
                .allowsHitTesting(showRightInspector)
                .disabled(!showRightInspector)
                .accessibilityHidden(!showRightInspector)
                .zIndex(10)
                .layoutPriority(1)
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                CGSize(
                    width: floor(max(640, proxy.size.width)),
                    height: floor(max(420, proxy.size.height))
                )
            } action: { _, newSize in
                if abs(newSize.width - windowContentWidth) >= 2 {
                    windowContentWidth = newSize.width
                }
                if abs(newSize.height - windowContentHeight) >= 2 {
                    windowContentHeight = newSize.height
                }
            }
            .ignoresSafeArea(.container, edges: .top)
            .allowsHitTesting(!isMainWorkspaceOverlayPresented)
            .environment(\.charkleOverlayInteractionSuspended, isMainWorkspaceOverlayPresented)
            .animation(CharkleMotion.accessible(CharkleMotion.drawerEase, reduced: reduceMotion), value: isSidebarVisible)
            .animation(
                isDraggingSidebarDivider ? nil : CharkleMotion.accessible(CharkleMotion.drawerEase, reduced: reduceMotion),
                value: coordinator.isSidebarCollapsed
            )
            .animation(CharkleMotion.accessible(CharkleMotion.drawerEase, reduced: reduceMotion), value: coordinator.isInspectorVisible)

            // Immediate collapsed left-sidebar folder-names peek overlay (unclipped beside the 76pt rail)
            if coordinator.isSidebarCollapsed,
               isSidebarVisible,
               !isMainWorkspaceOverlayPresented,
               !library.folders.isEmpty {
                CollapsedSidebarFolderPeekOverlay(
                    coordinator: coordinator,
                    library: library,
                    viewportHeight: windowContentHeight,
                    isPresented: coordinator.isCollapsedFolderPeekPresented,
                    onSelectFolder: { folderID in
                        withAnimation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion)) {
                            navigate(to: .folder(folderID))
                        }
                    }
                )
                .ignoresSafeArea(.container, edges: .top)
                .zIndex(145)
            }

            // Centered Non-AI Multi-Media Smart Deduplication Studio (zIndex 190 so Quick Look at 200 opens cleanly on top)
            if coordinator.isSmartDeduplicationPresented {
                SmartDeduplicationView(
                    coordinator: coordinator,
                    library: library,
                    moodboards: moodboards,
                    initialFolderID: coordinator.deduplicationInitialFolderID,
                    onOpenQuickLook: { asset in
                        openQuickLook(asset)
                    },
                    onClose: {
                        withAnimation(CharkleMotion.enterExit(false, enter: CharkleMotion.enterMd, exit: CharkleMotion.exitMd, reduced: reduceMotion)) {
                            coordinator.closeSmartDeduplication()
                        }
                    }
                )
                .ignoresSafeArea(.all)
                .zIndex(190)
                .transition(.opacity)
            }

            // Full-Media Quick Look Hero Continuity Overlay
            if let qlID = coordinator.quickLookAssetID,
               let qlAsset = library.allAssetsByID[qlID] ?? library.assets.first(where: { $0.id == qlID }) {
                QuickLookOverlayView(
                    asset: qlAsset,
                    library: library,
                    moodboards: moodboards,
                    coordinator: coordinator,
                    syncAndAI: syncAndAI,
                    heroNamespace: heroNamespace,
                    onClose: {
                        withAnimation(CharkleMotion.accessible(CharkleMotion.exitSm, reduced: reduceMotion)) {
                            coordinator.closeQuickLook()
                        }
                    },
                    onStep: { delta in
                        coordinator.stepQuickLook(delta: delta)
                    },
                    onCopyHex: { copyColorHex($0) },
                    onFilterByColor: { hex in
                        coordinator.guardLeavingActiveMoodboardIfNeeded {
                            Task {
                                coordinator.selectedDestination = .allItems
                                await library.applyDestination(.allItems)
                                await library.filterByColorHex(hex)
                                coordinator.isVisualFilterBarPresented = true
                            }
                        }
                    }
                )
                .ignoresSafeArea(.all)
                .zIndex(200)
                .transition(.opacity)
            }

            if library.isExtractingSubjectCutouts {
                let shownInSelectionBar = isBottomSelectionToolbarVisible
                    && coordinator.selectedDestination != .trash
                    && !isMainWorkspaceOverlayPresented
                let inspectorInset = coordinator.isInspectorVisible && !isMainWorkspaceOverlayPresented
                    && coordinator.selectedDestination != .pinterest
                    && coordinator.selectedDestination != .moodboardsHome ? effectiveInspectorWidth : 0
                SubjectCutoutProgressView(library: library, shownInSelectionBar: shownInSelectionBar)
                    .padding(.trailing, 20 + inspectorInset)
                    .padding(.bottom, coordinator.quickLookAssetID != nil ? 76 : downloadActivityBottomClearance)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .zIndex(225)
            }

            // Contextual One-Time Quickstart Hint Capsule (bottom-center, non-focus-stealing, clears multi-select pill)
            let showHintInspectorChrome = coordinator.isInspectorVisible
                && coordinator.selectedDestination != .pinterest
                && coordinator.selectedDestination != .moodboardsHome
                && !isMainWorkspaceOverlayPresented
            let showHintSidebarChrome = isSidebarVisible && !isMainWorkspaceOverlayPresented
            QuickstartHintCapsuleOverlay(
                activeHint: isQuickstartHintOverlayPaused ? nil : quickstartHints.activeHint,
                jumpAnywhereShortcut: Self.resolvedJumpAnywhereShortcut(),
                bottomClearance: quickstartHintBottomClearance,
                leadingChromeInset: showHintSidebarChrome ? effectiveSidebarTargetWidth + 1 : 0,
                trailingChromeInset: showHintInspectorChrome ? effectiveInspectorWidth + 1 : 0,
                onDismiss: { hint in
                    quickstartHints.dismiss(hint, reason: .acknowledged)
                }
            )
            .zIndex(240)

            // Jump Anywhere Command Palette (⌘J)
            if coordinator.isJumpAnywherePresented {
                JumpAnywhereView(
                    coordinator: coordinator,
                    library: library,
                    onSelectMatch: { match in
                        handleJumpMatch(match)
                    },
                    onTriggerQuickCommand: { cmd in
                        handleQuickCommand(cmd)
                    },
                    onClose: {
                        coordinator.isJumpAnywherePresented = false
                    }
                )
                .zIndex(250)
            }

            // Centered Settings Overlay (⌘, or bottom-left sidebar gear)
            if coordinator.isSettingsPresented {
                SettingsOverlayView(
                    coordinator: coordinator,
                    library: library,
                    syncAndAI: syncAndAI,
                    onToggleNotchPreview: onToggleNotch,
                    onSyncHotkeysEnabled: onSyncHotkeysEnabled,
                    onSyncDefaultNotchTarget: onSyncDefaultNotchTarget,
                    onEnterMinimalCaptureMode: onEnterMinimalCaptureMode,
                    onImportMaterialPackage: onImportMaterialPackage,
                    onOpenSmartDeduplication: {
                        withAnimation(CharkleMotion.accessible(CharkleMotion.enterMd, reduced: reduceMotion)) {
                            coordinator.presentSmartDeduplication()
                        }
                    },
                    onClose: {
                        withAnimation(CharkleMotion.enterExit(false, enter: CharkleMotion.enterMd, exit: CharkleMotion.exitMd, reduced: reduceMotion)) {
                            coordinator.closeSettings()
                        }
                    }
                )
                .zIndex(260)
                .transition(.opacity)
            }

            // First-Launch & Re-Runnable Onboarding Studio (2 screens: Storage & Notch Shelf)
            if coordinator.isOnboardingPresented {
                // Keep full-bleed backdrop pinned edge-to-edge (opacity-only fade) so the centered
                // modal card can scale to 0.98 on exit without pulling the backdrop away from window edges.
                CharkleModalBackdrop()
                    .ignoresSafeArea(.all)
                    .zIndex(279)
                    .transition(.opacity)

                OnboardingView(
                    coordinator: coordinator,
                    syncAndAI: syncAndAI,
                    onToggleNotchPreview: onToggleNotch,
                    onFinish: {
                        withAnimation(CharkleMotion.accessible(CharkleMotion.enterLg, reduced: reduceMotion)) {
                            coordinator.completeOnboarding()
                        }
                    }
                )
                .id(coordinator.onboardingRunID)
                .zIndex(280)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity,
                            removal: .opacity.combined(with: .scale(scale: 0.98))
                        )
                )
            }

            // Interactive Floating Liquid Glass Toasts (Top-Trailing, hover-pause + Undo countdown)
            CharkleToastOverlay(coordinator: coordinator)
                .zIndex(300)

            if !library.originalDownloads.batches.isEmpty {
                let showInspectorChrome = coordinator.isInspectorVisible
                    && coordinator.selectedDestination != .pinterest
                    && coordinator.selectedDestination != .moodboardsHome
                    && !isMainWorkspaceOverlayPresented
                let showSidebarChrome = isSidebarVisible && !isMainWorkspaceOverlayPresented
                OriginalDownloadActivityView(center: library.originalDownloads) { ids in
                    coordinator.guardLeavingActiveMoodboardIfNeeded {
                        coordinator.selectedDestination = .allItems
                        coordinator.applySavedLayoutMode(for: .allItems)
                        searchDebounceTask?.cancel()
                        searchDraft = ""
                        Task {
                            await library.applyDestination(.allItems)
                            guard coordinator.selectedDestination == .allItems else { return }
                            library.selectedAssetIDs = Set(ids)
                            coordinator.focusedStageAssetID = ids.first
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, downloadActivityBottomClearance)
                .padding(.leading, showSidebarChrome ? effectiveSidebarTargetWidth + 1 : 0)
                .padding(.trailing, showInspectorChrome ? effectiveInspectorWidth + 1 : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .animation(
                    CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion),
                    value: downloadActivityBottomClearance
                )
                .zIndex(290)
            }

            if let leavePrompt = coordinator.pendingMoodboardLeavePrompt {
                MoodboardLeaveConfirmationOverlay(
                    prompt: leavePrompt,
                    onRetrySave: {
                        coordinator.moodboardLeaveGuard?.retrySaveFromPrompt()
                    },
                    onDiscardChanges: {
                        coordinator.moodboardLeaveGuard?.discardChangesFromPrompt()
                    },
                    onStay: {
                        coordinator.moodboardLeaveGuard?.stayOnBoardFromPrompt()
                    }
                )
                .zIndex(400)
            }
        }
        .coordinateSpace(name: "mainWorkspace")
        .environment(\.charkleAccentSource, coordinator.accentSource)
        .tint(activeAccent)
        .background {
            ZStack {
                CharkleWindowChromeBridge()
                MainWindowCloseGuardBridge { window, proxy in
                    guard !CharkleRuntime.shared.shouldBypassWindowCloseGuard else { return false }
                    guard let leaveGuard = coordinator.moodboardLeaveGuard else { return false }
                    leaveGuard.flushEditingDraftsSynchronously()
                    guard moodboards.hasUnsavedChanges else { return false }
                    leaveGuard.guardLeavingIfNeeded(
                        onProceed: { [weak window, weak proxy] in
                            proxy?.allowNextCloseWithoutPrompt = true
                            window?.close()
                            proxy?.allowNextCloseWithoutPrompt = false
                        }
                    )
                    return true
                }
                WindowKeyEventBridge { event, hostWindow in
                    handleMainWindowKeyDown(event, in: hostWindow)
                }
            }
            .allowsHitTesting(false)
        }
        .animation(
            CharkleMotion.accessible(CharkleMotion.enterLg, reduced: reduceMotion),
            value: coordinator.isOnboardingPresented
        )
        .animation(
            CharkleMotion.enterExit(
                coordinator.isSmartDeduplicationPresented,
                enter: CharkleMotion.enterMd,
                exit: CharkleMotion.exitMd,
                reduced: reduceMotion
            ),
            value: coordinator.isSmartDeduplicationPresented
        )
        .animation(
            CharkleMotion.enterExit(
                coordinator.isSettingsPresented,
                enter: CharkleMotion.enterMd,
                exit: CharkleMotion.exitMd,
                reduced: reduceMotion
            ),
            value: coordinator.isSettingsPresented
        )
        .sheet(isPresented: Binding(
            get: { coordinator.isMoodboardGeneratorPresented },
            set: { coordinator.isMoodboardGeneratorPresented = $0 }
        )) {
            MoodboardGeneratorSheet(
                coordinator: coordinator,
                library: library,
                moodboards: moodboards,
                syncAndAI: syncAndAI
            )
            .environment(\.charkleAccentSource, coordinator.accentSource)
            .tint(activeAccent)
        }
        .sheet(isPresented: $showInboxBatchTriageSheet) {
            inboxBatchTriageSheet
                .environment(\.charkleAccentSource, coordinator.accentSource)
                .tint(activeAccent)
        }
        .sheet(isPresented: Binding(
            get: { coordinator.isSmartFolderEditorPresented },
            set: { coordinator.isSmartFolderEditorPresented = $0 }
        )) {
            SmartFolderEditorSheet(
                library: library,
                existing: coordinator.editingSmartFolder
            ) { saved in
                Task {
                    await library.saveSmartFolder(saved)
                    coordinator.showToast("已保存智能文件夹「\(saved.name)」", icon: "folder.badge.gearshape")
                    navigate(to: .smartFolder(saved.id))
                }
            }
            .environment(\.charkleAccentSource, coordinator.accentSource)
            .tint(activeAccent)
        }
        .alert(
            (pendingPermanentDeleteIsEmptyTrash || (pendingPermanentDeleteIDs.count == library.assets.count && coordinator.selectedDestination == .trash && pendingPermanentDeleteIDs.count > 1))
                ? "清空废纸篓（共 \(pendingPermanentDeleteIDs.count) 项）？"
                : "彻底删除 \(pendingPermanentDeleteIDs.count) 项素材？",
            isPresented: Binding(
                get: { !pendingPermanentDeleteIDs.isEmpty },
                set: {
                    if !$0 {
                        pendingPermanentDeleteIDs = []
                        pendingPermanentDeleteIsEmptyTrash = false
                    }
                }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingPermanentDeleteIDs = []
                pendingPermanentDeleteIsEmptyTrash = false
            }
            Button("彻底删除", role: .destructive) {
                let ids = pendingPermanentDeleteIDs
                pendingPermanentDeleteIDs = []
                pendingPermanentDeleteIsEmptyTrash = false
                Task {
                    let result = await library.permanentlyDeleteAssets(ids)
                    coordinator.showPermanentDeleteToast(for: result, fallbackError: library.lastError)
                }
            }
        } message: {
            Text("彻底删除后无法恢复。")
        }
        .alert(
            "重命名情绪板",
            isPresented: Binding(
                get: { renamingHomeBoard != nil },
                set: { if !$0 { renamingHomeBoard = nil } }
            )
        ) {
            TextField("情绪板名称", text: $renameHomeBoardDraft)
            Button("取消", role: .cancel) {
                renamingHomeBoard = nil
            }
            Button("保存") {
                guard let target = renamingHomeBoard else { return }
                let trimmed = renameHomeBoardDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                renamingHomeBoard = nil
                guard !trimmed.isEmpty, trimmed != target.title else { return }
                Task {
                    await moodboards.updateBoardHeader(id: target.id, title: trimmed, subtitle: target.subtitle)
                    coordinator.showToast("已重命名为「\(trimmed)」", icon: "pencil")
                }
            }
        }
        .alert(
            "删除情绪板「\(pendingDeleteHomeBoard?.title ?? "")」？",
            isPresented: Binding(
                get: { pendingDeleteHomeBoard != nil },
                set: { if !$0 { pendingDeleteHomeBoard = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingDeleteHomeBoard = nil
            }
            Button("删除情绪板", role: .destructive) {
                guard let target = pendingDeleteHomeBoard else { return }
                pendingDeleteHomeBoard = nil
                Task {
                    await moodboards.deleteBoard(id: target.id)
                    if coordinator.activeMoodboardID == target.id {
                        coordinator.activeMoodboardID = moodboards.boards.first?.id
                    }
                    coordinator.showToast("已删除情绪板「\(target.title)」", icon: "trash")
                }
            }
        } message: {
            Text("情绪板排版与批注将被删除，原始素材仍保留在素材库中。")
        }
        .task {
            onAppReady()
            await library.bootstrap()
            await moodboards.refreshBoards()
            await syncAndAI.loadAll()
            if coordinator.activeMoodboardID == nil {
                coordinator.activeMoodboardID = moodboards.boards.first?.id
            }
            quickstartHints.resolveEligibilityIfNeeded(
                hasCompletedOnboarding: coordinator.hasCompletedOnboarding,
                libraryAssetCount: library.libraryAssetCount
            )
            coordinator.presentOnboardingIfFirstLaunch()
            quickstartHints.setOverlayPaused(isQuickstartHintOverlayPaused)
        }
        .onChange(of: searchDraft) { _, newValue in
            guard newValue != library.filter.searchQuery else { return }
            searchDebounceTask?.cancel()
            library.filter.searchQuery = newValue
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchDebounceTask = Task {
                    await library.clearSemanticSearch()
                }
            } else {
                searchDebounceTask = Task {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled else { return }
                    await library.refreshAssets(semanticEnhancementDelayMs: 300)
                }
            }
        }
        .onChange(of: library.filter.searchQuery) { _, newValue in
            if searchDraft != newValue {
                searchDebounceTask?.cancel()
                searchDraft = newValue
            }
        }
        .onDisappear {
            searchDebounceTask?.cancel()
            searchDebounceTask = nil
            colorToleranceDebounceTask?.cancel()
            colorToleranceDebounceTask = nil
        }
        .onChange(of: isMainWorkspaceOverlayPresented) { _, presented in
            if presented {
                coordinator.dismissCollapsedFolderPeekImmediately()
            }
        }
        .onChange(of: isQuickstartHintOverlayPaused) { _, paused in
            quickstartHints.setOverlayPaused(paused)
        }
        .onChange(of: coordinator.isOnboardingPresented) { wasPresented, isPresented in
            if wasPresented && !isPresented {
                quickstartCardEntranceDelayMs = 120
                quickstartCardShouldStagger = true
            }
        }
        .onChange(of: library.selectedAssetIDs.count) { _, selectedCount in
            quickstartHints.handleSelectionChanged(selectedCount: selectedCount)
        }
        .onChange(of: library.libraryAssetCount) { _, newCount in
            quickstartHints.handleLibraryAssetCountChanged(newCount)
        }
        .onChange(of: coordinator.quickLookAssetID) { _, assetID in
            if assetID != nil {
                quickstartHints.recordActionCompleted(.previewWithSpace)
            }
        }
        .onChange(of: coordinator.isJumpAnywherePresented) { _, presented in
            if presented {
                quickstartHints.recordActionCompleted(.jumpAnywhere)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { notification in
            guard !isQuickstartHintOverlayPaused,
                  library.libraryAssetCount > 0,
                  let menu = notification.object as? NSMenu,
                  Self.isAssetContextMenu(menu) else {
                return
            }
            quickstartHints.recordActionCompleted(.organizeWithContextMenu)
        }
        .onChange(of: isSidebarVisible) { _, visible in
            if !visible {
                coordinator.dismissCollapsedFolderPeekImmediately()
            }
        }
        .onChange(of: coordinator.selectedDestination) { oldDest, newDest in
            if newDest == .allItems && oldDest != .allItems && hasShownQuickstartEmptyCardOnce {
                quickstartCardEntranceDelayMs = 0
                quickstartCardShouldStagger = false
            }
            if case .moodboard(let id) = newDest {
                coordinator.activeMoodboardID = id
                Task { await moodboards.openBoard(id: id) }
            }
        }
        .onChange(of: library.assetsRevision) { _, _ in
            if let qlID = coordinator.quickLookAssetID,
               !library.isLoading,
               library.allAssetsByID[qlID] == nil,
               !library.assets.contains(where: { $0.id == qlID }) {
                coordinator.closeQuickLook()
            }
        }
    }

    // MARK: - Center Workspace Switcher

    @ViewBuilder
    private var centerWorkspace: some View {
        switch coordinator.selectedDestination {
        case .moodboardsHome:
            moodboardsHomeStage
        case .moodboard:
            moodboardStudioStage
        case .pinterest:
            PinterestExploreWorkspaceView(
                controller: pinterestController,
                library: library,
                coordinator: coordinator,
                isSidebarVisible: isSidebarVisible,
                onToggleSidebar: {
                    withAnimation(CharkleMotion.accessible(CharkleMotion.drawerEase, reduced: reduceMotion)) {
                        isSidebarVisible.toggle()
                    }
                }
            )
        default:
            libraryGalleryStage
        }
    }

    // MARK: - 1. Library Gallery Stage (Section Context + 3 Liquid Glass Islands + Virtualized Masonry)

    private var libraryGalleryStage: some View {
        let isInbox = coordinator.selectedDestination == .inbox
        let isTrash = coordinator.selectedDestination == .trash
        let activeFolderID: UUID? = if case .folder(let fid) = coordinator.selectedDestination { fid } else { nil }
        let activeFolderChildren: [FolderRecord] = activeFolderID.map { library.childFolders(of: $0) } ?? []
        let showFolderSubbar = activeFolderID != nil && (!activeFolderChildren.isEmpty || galleryViewportWidth < 680)
        let hasWorkspaceStackPrompt = coordinator.pendingVersionStackPrompt?.source == .mainWorkspace
        let topInset: CGFloat = {
            var base: CGFloat = 62
            if hasWorkspaceStackPrompt { base += 52 }
            if isInbox && !library.assets.isEmpty { base += 50 }
            if isTrash && !library.assets.isEmpty { base += 50 }
            if showFolderSubbar { base += 50 }
            return base
        }()

        let isShowingEmptyState = library.assets.isEmpty && !library.isLoading

        return ZStack(alignment: .top) {
            ZStack {
                if isInbox && isShowingEmptyState && !library.filter.hasActiveVisualFilters && library.filter.searchQuery.isEmpty {
                    inboxZeroCelebrationView
                        .transition(.opacity)
                } else if isShowingEmptyState {
                    emptyLibraryView(topInset: topInset)
                        .transition(
                            !isQuickstartCardOnScreen
                                ? .identity
                                : reduceMotion
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .opacity,
                                        removal: .opacity.combined(with: .scale(scale: 0.97))
                                    )
                        )
                } else {
                    Group {
                        if coordinator.galleryLayoutMode == .ringGallery {
                            GalleryRingView(
                    assets: library.assets,
                    folders: library.folders,
                    boards: moodboards.boards,
                    activeMoodboardID: coordinator.activeMoodboardID,
                    isOverlayPresented: isMainWorkspaceOverlayPresented,
                    loader: library.thumbnailLoader,
                    selectedAssetIDs: Binding(
                        get: { library.selectedAssetIDs },
                        set: { library.selectedAssetIDs = $0 }
                    ),
                    topContentInset: topInset,
                    onOpenQuickLook: { asset in
                        openQuickLook(asset)
                    },
                    onDoubleClickAsset: { asset in activateAssetFromDoubleClick(asset) },
                    onMarkOpened: { id in
                        library.markAssetOpened(id)
                    },
                    onCopyAssets: { ids in
                        Task {
                            await library.copyAssetsWithFeedback(ids)
                        }
                    },
                    onRevealInFinder: { id in
                        Task {
                            let ok = await library.revealInFinder(assetID: id)
                            if !ok {
                                coordinator.showToast("无法定位该素材的本地文件", icon: "exclamationmark.triangle", tone: .warning)
                            }
                        }
                    },
                    onExtractSubjectCutout: extractSubjectCutouts,
                    resolveSubjectCutoutAsset: library.primaryVersionAsset(for:),
                    onOpenWithDefaultApp: { ids in Task { await library.openWithDefaultApp(ids) } },
                    onAddToMoodboard: { ids, boardID in
                        let items = ids.compactMap { library.allAssetsByID[$0] }
                        guard !items.isEmpty else { return }
                        if let targetBoardID = boardID {
                            let boardTitle = moodboards.boards.first(where: { $0.id == targetBoardID })?.title ?? "活跃情绪板"
                            Task {
                                guard await moodboards.addAssetsToSpecificBoard(boardID: targetBoardID, assets: items) else {
                                    coordinator.showToast("加入情绪板失败：\(moodboards.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                    return
                                }
                                coordinator.showToast("已加入情绪板「\(boardTitle)」(\(items.count) 项)", icon: "rectangle.3.group")
                            }
                        } else {
                            library.selectedAssetIDs = Set(ids)
                            coordinator.presentMoodboardGenerator(entry: .selection)
                        }
                    },
                    onMoveToFolder: { ids, folderID in
                        Task {
                            guard await library.moveAssets(ids, toFolderID: folderID) else {
                                coordinator.showToast("移动失败：\(library.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                return
                            }
                            let targetName = folderID.flatMap { fid in library.folders.first(where: { $0.id == fid })?.name } ?? "收件箱"
                            coordinator.showToast("已移动 \(ids.count) 项至「\(targetName)」", icon: "folder")
                        }
                    },
                    onTogglePinOffline: { ids, pinned in
                        Task {
                            await library.togglePinOffline(ids: ids, pinned: pinned)
                            coordinator.showToast(
                                pinned ? "已保留在本地" : "已取消本地保留",
                                icon: pinned ? "arrow.down.circle.fill" : "icloud"
                            )
                        }
                    },
                    onTrashAssets: { ids in
                        let nextID = MasonryLayoutEngine.nextFocusAssetIDAfterDeleting(
                            deletedIDs: Set(ids),
                            in: library.assets.map(\.id)
                        )
                        trashGalleryAssetsWithUndo(ids, nextFocusSelectionID: nextID)
                    },
                    onRestoreAssets: { ids in
                        Task {
                            await library.restoreAssets(ids)
                            coordinator.showToast("已放回原处 (\(ids.count) 项)", icon: "arrow.uturn.backward")
                        }
                    },
                    onFocusedAssetChanged: { focusedID in
                        coordinator.focusedStageAssetID = focusedID
                    },
                    folderIconProvider: { hex, isDark in
                        CharkleIconCache.shared.menuFolderIcon(colorHex: hex, isDark: isDark)
                    },
                    onOpenSourceURL: { url in
                        NSWorkspace.shared.open(url)
                    },
                    onCutAssets: { ids in
                        Task {
                            let count = await library.cutAssets(ids)
                            guard count > 0 else { return }
                            coordinator.showToast("已剪切 \(count) 项素材", icon: "scissors")
                        }
                    },
                    onCreateMoodboardWithAssets: { ids in
                        library.selectedAssetIDs = Set(ids)
                        coordinator.presentMoodboardGenerator(entry: ids.count >= 2 ? .selection : .seedAssets)
                    },
                    onCopyColorHex: { copyColorHex($0) },
                    onRetagAssets: { ids in
                        triggerAIRetagging(for: ids)
                    },
                    onPermanentlyDeleteAssets: { ids in
                        pendingPermanentDeleteIsEmptyTrash = false
                        pendingPermanentDeleteIDs = ids
                    },
                    onOpenInPureRef: { ids in
                        exportAssetsToPureRef(ids, suggestedTitle: nil, openInPureRef: true)
                    },
                    onExportToPureRef: { ids in
                        exportAssetsToPureRef(ids, suggestedTitle: nil, openInPureRef: false)
                    },
                    onOpenVersionDiff: { asset in
                        openVersionDiff(for: asset)
                    },
                    onSetPrimaryVersion: { assetID in
                        setPrimaryVersionWithFeedback(assetID)
                    },
                    onUnstackVersion: { assetID in
                        unstackVersionWithFeedback(assetID)
                    }
                )
            } else if coordinator.galleryLayoutMode == .galleryFilmstrip {
                GalleryFilmstripView(
                    assets: library.assets,
                    folders: library.folders,
                    boards: moodboards.boards,
                    activeMoodboardID: coordinator.activeMoodboardID,
                    isQuickLookPresented: coordinator.isModalOverlayPresented || showInboxBatchTriageSheet,
                    autoPlayVideo: coordinator.autoPlayVideo,
                    loader: library.thumbnailLoader,
                    selectedAssetIDs: Binding(
                        get: { library.selectedAssetIDs },
                        set: { library.selectedAssetIDs = $0 }
                    ),
                    topContentInset: topInset,
                    resolveOriginalURL: { id in
                        try? await library.engine.originalURL(for: id)
                    },
                    beginPlaybackLease: { id in await library.beginPlaybackLease(for: id) },
                    endPlaybackLease: { token in await library.endPlaybackLease(token) },
                    onOpenQuickLook: { asset in openQuickLook(asset) },
                    onDoubleClickAsset: { asset in activateAssetFromDoubleClick(asset) },
                    onMarkOpened: { id in library.markAssetOpened(id) },
                    onSetRating: { ids, rating in
                        Task { await library.setRating(rating, for: ids) }
                    },
                    onCopyAssets: { ids in
                        Task {
                            await library.copyAssetsWithFeedback(ids)
                        }
                    },
                    onCutAssets: { ids in
                        Task {
                            let count = await library.cutAssets(ids)
                            guard count > 0 else { return }
                            coordinator.showToast("已剪切 \(count) 项素材，前往目标文件夹或情绪板按 ⌘V 移动", icon: "scissors")
                        }
                    },
                    onRevealInFinder: { id in
                        Task {
                            let ok = await library.revealInFinder(assetID: id)
                            if !ok {
                                coordinator.showToast("无法定位该素材的本地文件", icon: "exclamationmark.triangle", tone: .warning)
                            }
                        }
                    },
                    onExtractSubjectCutout: extractSubjectCutouts,
                    resolveSubjectCutoutAsset: library.primaryVersionAsset(for:),
                    onOpenWithDefaultApp: { ids in Task { await library.openWithDefaultApp(ids) } },
                    onAddToMoodboard: { ids, boardID in
                        let items = ids.compactMap { library.allAssetsByID[$0] }
                        guard !items.isEmpty else { return }
                        if let targetBoardID = boardID ?? coordinator.activeMoodboardID ?? moodboards.boards.first?.id {
                            let boardTitle = moodboards.boards.first(where: { $0.id == targetBoardID })?.title ?? "活跃情绪板"
                            Task {
                                guard await moodboards.addAssetsToSpecificBoard(boardID: targetBoardID, assets: items) else {
                                    coordinator.showToast("加入情绪板失败：\(moodboards.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                    return
                                }
                                coordinator.showToast("已加入情绪板「\(boardTitle)」(\(items.count) 项)", icon: "rectangle.3.group")
                            }
                        } else {
                            library.selectedAssetIDs = Set(ids)
                            coordinator.presentMoodboardGenerator(entry: .selection)
                        }
                    },
                    onMoveToFolder: { ids, folderID in
                        Task {
                            guard await library.moveAssets(ids, toFolderID: folderID) else {
                                coordinator.showToast("移动失败：\(library.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                return
                            }
                            let targetName = folderID.flatMap { fid in library.folders.first(where: { $0.id == fid })?.name } ?? "收件箱"
                            coordinator.showToast("已移动 \(ids.count) 项至「\(targetName)」", icon: "folder")
                        }
                    },
                    onTogglePinOffline: { ids, pinned in
                        Task {
                            await library.togglePinOffline(ids: ids, pinned: pinned)
                            coordinator.showToast(
                                pinned ? "已保留在本地" : "已取消本地保留",
                                icon: pinned ? "arrow.down.circle.fill" : "icloud"
                            )
                        }
                    },
                    onRetagAssets: { ids in
                        triggerAIRetagging(for: ids)
                    },
                    onTrashAssets: { ids in
                        let nextID = MasonryLayoutEngine.nextFocusAssetIDAfterDeleting(
                            deletedIDs: Set(ids),
                            in: library.assets.map(\.id)
                        )
                        trashGalleryAssetsWithUndo(ids, nextFocusSelectionID: nextID)
                    },
                    onRestoreAssets: { ids in
                        Task {
                            await library.restoreAssets(ids)
                            coordinator.showToast("已放回原处 (\(ids.count) 项)", icon: "arrow.uturn.backward")
                        }
                    },
                    onPermanentlyDeleteAssets: { ids in
                        pendingPermanentDeleteIDs = ids
                    },
                    onExtractSocialMedia: { postAsset, attachment, idx in
                        Task {
                            if let extracted = await library.extractMediaFromSocialPost(
                                postAsset: postAsset,
                                attachment: attachment,
                                index: idx
                            ) {
                                coordinator.showToast("已单独提取「\(extracted.title)」并保留推文来源", icon: "photo.badge.plus")
                            } else if let err = library.lastError {
                                coordinator.showToast(err, icon: "exclamationmark.triangle", tone: .warning)
                            }
                        }
                    },
                    onExtractAllSocialMedia: { postAsset in
                        Task {
                            let extracted = await library.extractAllMediaFromSocialPost(postAsset: postAsset)
                            if !extracted.isEmpty {
                                coordinator.showToast("已提取 \(extracted.count) 项推文媒体为独立素材", icon: "square.and.arrow.down.on.square")
                            } else if let err = library.lastError {
                                coordinator.showToast(err, icon: "exclamationmark.triangle", tone: .warning)
                            }
                        }
                    },
                    onRefreshRichAsset: { id in
                        Task {
                            if await library.refreshRichAsset(id) != nil {
                                coordinator.showToast("已重新拉取最新内容", icon: "arrow.clockwise")
                            }
                        }
                    },
                    onFocusedAssetChanged: { focusedID in
                        coordinator.focusedStageAssetID = focusedID
                    },
                    onOpenSourceURL: { url in
                        NSWorkspace.shared.open(url)
                    },
                    onCreateMoodboardWithAssets: { ids in
                        library.selectedAssetIDs = Set(ids)
                        coordinator.presentMoodboardGenerator(entry: ids.count >= 2 ? .selection : .seedAssets)
                    },
                    onCopyColorHex: { copyColorHex($0) },
                    onOpenInPureRef: { ids in
                        exportAssetsToPureRef(ids, suggestedTitle: nil, openInPureRef: true)
                    },
                    onExportToPureRef: { ids in
                        exportAssetsToPureRef(ids, suggestedTitle: nil, openInPureRef: false)
                    },
                    onMergeIntoVersionStack: { ids, anchorID in
                        mergeSelectedAssetsIntoStack(ids, anchorID: anchorID)
                    },
                    onOpenVersionDiff: { asset in
                        openVersionDiff(for: asset)
                    },
                    onSetPrimaryVersion: { assetID in
                        setPrimaryVersionWithFeedback(assetID)
                    },
                    onUnstackVersion: { assetID in
                        unstackVersionWithFeedback(assetID)
                    },
                    onReorderAssets: coordinator.selectedDestination == .trash ? nil : { draggedIDs, targetAssetID, zone in
                        handleGalleryDragReorder(draggedIDs: draggedIDs, targetAssetID: targetAssetID, zone: zone)
                    }
                )
            } else if coordinator.galleryLayoutMode == .compactList {
                CompactIndexGalleryView(
                    assets: library.assets,
                    coordinator: coordinator,
                    library: library,
                    moodboards: moodboards,
                    topContentInset: topInset,
                    bottomContentInset: library.selectedAssetIDs.count >= 2 ? 104 : 44,
                    viewportWidth: galleryViewportWidth,
                    isOverlayPresented: coordinator.isModalOverlayPresented || showInboxBatchTriageSheet,
                    onOpenQuickLook: { asset in
                        openQuickLook(asset)
                    },
                    onOpenDiff: { representative, baseID, targetID in
                        let playlist = library.assets.map(\.id)
                        withAnimation(CharkleMotion.accessible(CharkleMotion.enterMd, reduced: reduceMotion)) {
                            coordinator.openQuickLookInDiff(
                                assetID: targetID ?? representative.id,
                                baseAssetID: baseID,
                                targetAssetID: targetID,
                                playlist: playlist.isEmpty ? [representative.id] : playlist
                            )
                        }
                    },
                    onDropExternalInputs: { inputs in
                        let override = LocalFileImportCoordinator.modifierOverride()
                        let folderID: UUID? = if case .folder(let id) = coordinator.selectedDestination { id } else { nil }
                        handleExternalDrop(inputs, targetFolderID: folderID, override: override)
                    },
                    onDropFilesOntoAsset: { urls, targetAsset in
                        handleDropFilesOntoAssetForStack(urls: urls, targetAsset: targetAsset)
                    },
                    onMergeIntoVersionStack: { ids, anchorID in
                        mergeSelectedAssetsIntoStack(ids, anchorID: anchorID)
                    },
                    onSetPrimaryVersion: { assetID in
                        setPrimaryVersionWithFeedback(assetID)
                    },
                    onUnstackVersion: { assetID in
                        unstackVersionWithFeedback(assetID)
                    },
                    onExtractSubjectCutout: extractSubjectCutouts,
                    onRetagAssets: { ids in
                        triggerAIRetagging(for: ids)
                    },
                    onRequestPermanentDelete: { ids in
                        pendingPermanentDeleteIDs = ids
                    },
                    onPasteIntoCurrentFolder: {
                        pasteIntoCurrentGalleryFolder()
                    },
                    onOpenSourceURL: { url in
                        NSWorkspace.shared.open(url)
                    },
                    onCopyColorHex: { copyColorHex($0) },
                    onOpenInPureRef: { ids in
                        exportAssetsToPureRef(ids, suggestedTitle: nil, openInPureRef: true)
                    },
                    onExportToPureRef: { ids in
                        exportAssetsToPureRef(ids, suggestedTitle: nil, openInPureRef: false)
                    }
                )
            } else {
                let sideChromeWidth: CGFloat =
                    (isSidebarVisible ? (effectiveSidebarTargetWidth + 1) : 0)
                    + (coordinator.isInspectorVisible ? (effectiveInspectorWidth + 1) : 0)
                VirtualizedMasonryView(
                    assets: library.assets,
                    assetsRevision: library.assetsRevision,
                    folders: library.folders,
                    loader: library.thumbnailLoader,
                    selectedAssetIDs: Binding(
                        get: { library.selectedAssetIDs },
                        set: { library.selectedAssetIDs = $0 }
                    ),
                    cutAssetIDs: library.cutAssetIDs,
                    layoutMode: coordinator.galleryLayoutMode,
                    targetColumnWidth: CGFloat(coordinator.targetColumnWidth),
                    topContentInset: topInset,
                    bottomContentInset: library.selectedAssetIDs.count >= 2 ? 104 : 44,
                    sideChromeWidth: sideChromeWidth,
                    isLivePaneResizing: isDraggingSidebarDivider || isDraggingInspectorDivider,
                    heroNamespace: heroNamespace,
                    activeQuickLookID: coordinator.quickLookAssetID,
                    isOverlayPresented: coordinator.isModalOverlayPresented || showInboxBatchTriageSheet,
                    revealRequest: coordinator.pendingGalleryReveal,
                    moodboardMenuItems: moodboards.boards.map { board in
                        ContextMenuMoodboardItem(
                            id: board.id,
                            title: board.title,
                            isActive: coordinator.activeMoodboardID == board.id
                        )
                    },
                    folderIconProvider: { hex, isDark in
                        CharkleIconCache.shared.menuFolderIcon(colorHex: hex, isDark: isDark)
                    },
                    callbacks: MasonryCallbacks(
                        onOpenQuickLook: { asset in openQuickLook(asset) },
                        onDoubleClickAsset: { asset in activateAssetFromDoubleClick(asset) },
                        onDropExternalInputs: { inputs in
                            let override = LocalFileImportCoordinator.modifierOverride()
                            let folderID: UUID? = if case .folder(let id) = coordinator.selectedDestination { id } else { nil }
                            handleExternalDrop(inputs, targetFolderID: folderID, override: override)
                        },
                        onAddToMoodboard: { ids in
                            if let activeID = coordinator.activeMoodboardID {
                                let items = ids.compactMap { library.allAssetsByID[$0] }
                                Task {
                                    guard await moodboards.addAssetsToSpecificBoard(boardID: activeID, assets: items) else {
                                        coordinator.showToast("加入情绪板失败：\(moodboards.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                        return
                                    }
                                    let title = moodboards.boards.first(where: { $0.id == activeID })?.title ?? "情绪板"
                                    coordinator.showToast("已加入「\(title)」(\(items.count) 项)", icon: "rectangle.3.group")
                                }
                            } else {
                                library.selectedAssetIDs = Set(ids)
                                coordinator.presentMoodboardGenerator(entry: .selection)
                            }
                        },
                        onMoveToFolder: { ids, folderID in
                            Task {
                                guard await library.moveAssets(ids, toFolderID: folderID) else {
                                    coordinator.showToast("移动失败：\(library.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                    return
                                }
                                coordinator.showToast("已归档 \(ids.count) 项素材", icon: "folder")
                            }
                        },
                        onTogglePinOffline: { ids, pinned in
                            Task {
                                await library.togglePinOffline(ids: ids, pinned: pinned)
                                coordinator.showToast(
                                    pinned ? "已保留在本地" : "已取消本地保留",
                                    icon: pinned ? "arrow.down.circle.fill" : "icloud"
                                )
                            }
                        },
                        onCopyColorHex: { copyColorHex($0) },
                        onRevealInFinder: { assetID in
                            Task {
                                let ok = await library.revealInFinder(assetID: assetID)
                                if !ok {
                                    coordinator.showToast("无法定位该素材的本地文件", icon: "exclamationmark.triangle", tone: .warning)
                                }
                            }
                        },
                        onExtractSubjectCutout: extractSubjectCutouts,
                        resolveSubjectCutoutAsset: library.primaryVersionAsset(for:),
                        onOpenWithDefaultApp: { ids in Task { await library.openWithDefaultApp(ids) } },
                        onCopyAssets: { ids in
                            Task {
                                await library.copyAssetsWithFeedback(ids)
                            }
                        },
                        onCutAssets: { ids in
                            Task {
                                let count = await library.cutAssets(ids)
                                guard count > 0 else { return }
                                coordinator.showToast("已剪切 \(count) 项素材，前往目标文件夹按 ⌘V 移动", icon: "scissors")
                            }
                        },
                        onPasteIntoCurrentFolder: {
                            pasteIntoCurrentGalleryFolder()
                        },
                        onExportToPureRef: { ids in
                            exportAssetsToPureRef(ids, suggestedTitle: nil, openInPureRef: false)
                        },
                        onOpenInPureRef: { ids in
                            exportAssetsToPureRef(ids, suggestedTitle: nil, openInPureRef: true)
                        },
                        onRetagAssets: { ids in
                            triggerAIRetagging(for: ids)
                        },
                        onTrashAssets: { ids in
                            let nextID = MasonryLayoutEngine.nextFocusAssetIDAfterDeleting(
                                deletedIDs: Set(ids),
                                in: library.assets.map(\.id)
                            )
                            trashGalleryAssetsWithUndo(ids, nextFocusSelectionID: nextID)
                        },
                        onRestoreAssets: { ids in
                            Task {
                                await library.restoreAssets(ids)
                                coordinator.showToast("已将 \(ids.count) 项放回原处", icon: "arrow.uturn.backward")
                            }
                        },
                        onPermanentlyDeleteAssets: { ids in
                            pendingPermanentDeleteIDs = ids
                        },
                        onZoomColumnWidth: { newWidth in
                            let clamped = Double(max(130, min(420, newWidth)))
                            if abs(coordinator.targetColumnWidth - clamped) >= 0.5 {
                                coordinator.targetColumnWidth = clamped
                            }
                        },
                        onMergeIntoVersionStack: { ids, anchorID in
                            mergeSelectedAssetsIntoStack(ids, anchorID: anchorID)
                        },
                        onSetPrimaryVersion: { assetID in
                            setPrimaryVersionWithFeedback(assetID)
                        },
                        onUnstackVersion: { assetID in
                            unstackVersionWithFeedback(assetID)
                        },
                        onOpenVersionDiff: { asset in
                            openVersionDiff(for: asset)
                        },
                        onOpenSourceURL: { url in
                            NSWorkspace.shared.open(url)
                        },
                        onAddToSpecificMoodboard: { ids, boardID in
                            let items = ids.compactMap { library.allAssetsByID[$0] }
                            guard !items.isEmpty else { return }
                            let title = moodboards.boards.first(where: { $0.id == boardID })?.title ?? "情绪板"
                            Task {
                                guard await moodboards.addAssetsToSpecificBoard(boardID: boardID, assets: items) else {
                                    coordinator.showToast("加入情绪板失败：\(moodboards.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                    return
                                }
                                coordinator.showToast("已加入「\(title)」(\(items.count) 项)", icon: "rectangle.3.group")
                            }
                        },
                        onCreateMoodboardWithAssets: { ids in
                            library.selectedAssetIDs = Set(ids)
                            coordinator.presentMoodboardGenerator(entry: ids.count >= 2 ? .selection : .seedAssets)
                        },
                        onReorderAssets: coordinator.selectedDestination == .trash ? nil : { draggedIDs, targetAssetID, zone in
                            handleGalleryDragReorder(draggedIDs: draggedIDs, targetAssetID: targetAssetID, zone: zone)
                        }
                    ).exportingOriginals(with: library.masonryDragExport)
                )
            }
                    }
                    // Only the quickstart card -> first asset hand-off crossfades. Sidebar navigation
                    // between empty and non-empty destinations is high-frequency and stays instant.
                    .transition(
                        isQuickstartCardOnScreen
                            ? .opacity.animation(
                                CharkleMotion.accessible(CharkleMotion.enterMd.delay(0.08), reduced: reduceMotion)
                            )
                            : .identity
                    )
                }
            }
            .animation(
                isQuickstartCardOnScreen
                    ? CharkleMotion.accessible(CharkleMotion.exitMd, reduced: reduceMotion)
                    : nil,
                value: isShowingEmptyState
            )

            // Floating Liquid Glass Top Control Stack (Section Context + Max 3 Cohesive Islands + On-Demand Subbar)
            VStack(spacing: 8) {
                floatingTopBar(activeFolderID: activeFolderID, showFolderSubbar: showFolderSubbar)
                    .background {
                        CharkleWindowDragArea()
                            .padding(.top, -10)
                            .padding(.horizontal, -18)
                    }

                if let stackPrompt = coordinator.pendingVersionStackPrompt, stackPrompt.source == .mainWorkspace {
                    versionStackDropPromptBanner(stackPrompt)
                        .transition(CharkleMotion.originTransition(anchor: .top, scale: 0.98, reduced: reduceMotion))
                }

                if isInbox && !library.assets.isEmpty {
                    inboxTriageBar
                        .transition(CharkleMotion.originTransition(anchor: .top, scale: 0.98, reduced: reduceMotion))
                }

                if isTrash && !library.assets.isEmpty {
                    trashActionBar
                        .transition(CharkleMotion.originTransition(anchor: .top, scale: 0.98, reduced: reduceMotion))
                }

                if showFolderSubbar, let activeFolderID {
                    folderSubfoldersBar(folderID: activeFolderID, showInlineBreadcrumb: galleryViewportWidth < 680)
                        .transition(CharkleMotion.originTransition(anchor: .top, scale: 0.98, reduced: reduceMotion))
                }
            }
            .padding(.horizontal, galleryViewportWidth < 560 ? 12 : 18)
            .padding(.top, 10)
            .animation(
                CharkleMotion.enterExit(isInbox && !library.assets.isEmpty, reduced: reduceMotion),
                value: isInbox && !library.assets.isEmpty
            )
            .animation(
                CharkleMotion.enterExit(isTrash && !library.assets.isEmpty, reduced: reduceMotion),
                value: isTrash && !library.assets.isEmpty
            )
            .animation(
                CharkleMotion.enterExit(showFolderSubbar, reduced: reduceMotion),
                value: showFolderSubbar
            )

            // Bottom-Center Floating Multi-Select Batch Action Pill (≥2 items selected)
            if library.selectedAssetIDs.count >= 2 {
                VStack {
                    Spacer()
                    multiSelectFloatingActionPill
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            ceil(proxy.size.height)
                        } action: { _, newHeight in
                            if newHeight > 10, abs(newHeight - multiSelectPillHeight) >= 1 {
                                multiSelectPillHeight = newHeight
                            }
                        }
                        .padding(.bottom, 20)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .charkleScrollEdgeSoft(for: .top)
        .animation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion), value: library.selectedAssetIDs.count >= 2)
        .onKeyPress(characters: CharacterSet(charactersIn: "123456789")) { press in
            let primaryMods = press.modifiers.intersection([.command, .option, .control, .shift])
            guard primaryMods.isEmpty,
                  let digit = Int(press.characters),
                  triggerInboxQuickTriage(digit: digit, in: NSApp?.keyWindow) else {
                return .ignored
            }
            return .handled
        }
    }

    // MARK: - Floating Liquid Glass Top Bar (Section Context + Max 3 Cohesive Islands)

    private func floatingTopBar(activeFolderID: UUID?, showFolderSubbar: Bool) -> some View {
        let isUltraCompact = galleryViewportWidth < 600
        let showContextTitle = galleryViewportWidth >= 680
        let supportsDensity = coordinator.galleryLayoutMode == .verticalMasonry || coordinator.galleryLayoutMode == .horizontalJustified
        let showDensitySlider = galleryViewportWidth >= 960 && supportsDensity
        let showFilterText = galleryViewportWidth >= 1180
        let showSortLabel = galleryViewportWidth >= 1320
        let barSpacing: CGFloat = isUltraCompact ? 6 : 8

        return CharkleGlassContainer(spacing: barSpacing) {
            HStack(spacing: barSpacing) {
                if showContextTitle {
                    topContextHeader(
                        activeFolderID: activeFolderID,
                        showInlineSubfolderButton: activeFolderID != nil && !showFolderSubbar
                    )
                    .frame(minWidth: 140, maxWidth: .infinity, alignment: .leading)
                }

                // Island 1: Unified Token Search & Filter Popover
                searchAndFilterIsland(
                    isUltraCompact: isUltraCompact,
                    showFilterText: showFilterText
                )

                // Island 2: View Switcher, Sort & Compact Density
                viewSortDensityIsland(
                    isUltraCompact: isUltraCompact,
                    supportsDensity: supportsDensity,
                    showDensitySlider: showDensitySlider,
                    showSortLabel: showSortLabel
                )

                // Island 3: Moodboard Generator CTA, Fixed-Width Sync Indicator & Inspector Toggle
                actionSyncInspectorIsland(
                    isUltraCompact: isUltraCompact
                )
            }
            .frame(minWidth: 0, maxWidth: .infinity)
        }
    }

    private var currentDestinationTitle: String {
        switch coordinator.selectedDestination {
        case .allItems: "全部素材"
        case .inbox: "收件箱"
        case .untagged: "未打标签"
        case .recent: "最近添加"
        case .trash: "废纸篓"
        case .moodboardsHome: "所有情绪板"
        case .moodboard(let id):
            moodboards.boards.first(where: { $0.id == id })?.title ?? "情绪板"
        case .pinterest: "Pinterest 空间"
        case .folder(let id):
            library.folders.first(where: { $0.id == id })?.name ?? "文件夹"
        case .smartFolder(let id):
            library.smartFolders.first(where: { $0.id == id })?.name ?? "智能文件夹"
        case .tag(let name):
            "#\(name)"
        }
    }

    private var isGalleryFiltered: Bool {
        library.filter.hasActiveVisualFilters
            || !library.filter.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func currentDestinationUnfilteredCount(activeFolderID: UUID?) -> Int? {
        if let folderID = activeFolderID {
            return library.subtreeAssetCount(for: folderID)
        }
        switch coordinator.selectedDestination {
        case .allItems:
            return library.activeAssetCount
        case .inbox:
            return library.inboxCount
        case .untagged:
            return library.untaggedAssetCount
        case .smartFolder(let id):
            return library.smartFolders.first(where: { $0.id == id }).map { library.matchingCount(for: $0) }
        default:
            return nil
        }
    }

    @ViewBuilder
    private func topContextHeader(activeFolderID: UUID?, showInlineSubfolderButton: Bool) -> some View {
        let countLabel = CharkleLibraryCountFormatting.headerCountLabel(
            visibleCount: library.assets.count,
            unfilteredTotal: currentDestinationUnfilteredCount(activeFolderID: activeFolderID),
            isFiltered: isGalleryFiltered
        )

        if let folderID = activeFolderID {
            let crumbs = library.folderBreadcrumbs(for: folderID)

            HStack(spacing: 5) {
                folderBreadcrumbPath(folderID: folderID, crumbs: crumbs)

                Text(countLabel)
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                    .fixedSize(horizontal: true, vertical: false)

                if showInlineSubfolderButton {
                    Button {
                        subfolderNameDraft = ""
                        showCreateSubfolderPopover = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                    }
                    .buttonStyle(CharkleButtonStyle(.subtle, size: .icon, iconDimension: 24))
                    .accessibilityLabel("新建子文件夹")
                    .charkleTooltip("新建子文件夹", group: "topbar-context", edge: .bottom)
                    .popover(isPresented: $showCreateSubfolderPopover, arrowEdge: .bottom) {
                        createSubfolderPopoverContent(parentID: folderID)
                            .environment(\.charkleAccentSource, coordinator.accentSource)
                            .tint(activeAccent)
                    }
                }
            }
            .padding(.leading, 2)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(currentDestinationTitle)
                    .font(CharkleTheme.text(.headline, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(countLabel)
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.leading, 2)
        }
    }

    @ViewBuilder
    private func folderBreadcrumbPath(folderID: UUID, crumbs: [FolderRecord]) -> some View {
        if let current = crumbs.last {
            if crumbs.count == 1 {
                currentFolderCrumbButton(current, fixedFullWidth: false)
            } else {
                let parent = crumbs[crumbs.count - 2]
                let hiddenAncestors = crumbs.count > 2 ? Array(crumbs.dropLast(2)) : []
                let allAncestors = Array(crumbs.dropLast())

                // Adaptive 4-tier breadcrumb: never crushes ancestor folder names down to clipped half-glyphs.
                ViewThatFits(in: .horizontal) {
                    // Tier 0: Fully expanded path (Root > … > Parent > 📁 Current) whenever every ancestor fits
                    if !hiddenAncestors.isEmpty {
                        HStack(spacing: 5) {
                            ForEach(allAncestors) { ancestor in
                                parentFolderCrumbButton(ancestor, maxWidth: nil)
                                    .fixedSize(horizontal: true, vertical: false)
                                breadcrumbChevron
                            }
                            currentFolderCrumbButton(current, fixedFullWidth: true)
                        }
                    }

                    // Tier 1: Untruncated parent + current, deeper ancestors in the clickable `…` menu
                    HStack(spacing: 5) {
                        if !hiddenAncestors.isEmpty {
                            ancestorBreadcrumbMenu(hiddenAncestors)
                            breadcrumbChevron
                        }
                        parentFolderCrumbButton(parent, maxWidth: nil)
                            .fixedSize(horizontal: true, vertical: false)
                        breadcrumbChevron
                        currentFolderCrumbButton(current, fixedFullWidth: true)
                    }

                    // Tier 2: Readable bounded parent (<= 96pt) + generous tail-truncated current folder
                    HStack(spacing: 5) {
                        if !hiddenAncestors.isEmpty {
                            ancestorBreadcrumbMenu(hiddenAncestors)
                            breadcrumbChevron
                        }
                        parentFolderCrumbButton(parent, maxWidth: 96)
                            .layoutPriority(1)
                        breadcrumbChevron
                        currentFolderCrumbButton(current, fixedFullWidth: false)
                            .frame(minWidth: 96, idealWidth: 132, alignment: .leading)
                    }

                    // Tier 3: Narrow fallback — tuck all ancestors into clickable path menu so current title breathes
                    HStack(spacing: 5) {
                        ancestorBreadcrumbMenu(allAncestors)
                        breadcrumbChevron
                        currentFolderCrumbButton(current, fixedFullWidth: false)
                    }
                }
            }
        } else {
            Text(currentDestinationTitle)
                .font(CharkleTheme.text(.headline, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private var breadcrumbChevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(.tertiary)
            .fixedSize()
    }

    private func ancestorBreadcrumbMenu(_ ancestors: [FolderRecord]) -> some View {
        let fullAncestorPath = ancestors.map(\.name).joined(separator: " / ")
        let menuShape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
        return Menu {
            ForEach(ancestors) { ancestor in
                Button(ancestor.name) {
                    navigate(to: .folder(ancestor.id))
                }
            }
        } label: {
            Text("…")
                .font(CharkleTheme.text(.body, weight: .semibold))
                .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                .frame(minWidth: 20, minHeight: 22, maxHeight: 22)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
                    in: menuShape
                )
                .contentShape(menuShape)
        }
        .menuStyle(.button)
        .buttonStyle(CharkleMenuTriggerButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .charkleTooltip(fullAncestorPath, group: "topbar-context", edge: .bottom)
    }

    private func parentFolderCrumbButton(_ crumb: FolderRecord, maxWidth: CGFloat?) -> some View {
        Button {
            navigate(to: .folder(crumb.id))
        } label: {
            Text(crumb.name)
                .font(CharkleTheme.text(.body, weight: .medium))
                .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: maxWidth, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .charkleTooltip(library.folderDisplayPath(for: crumb.id), group: "topbar-context", edge: .bottom)
    }

    private func currentFolderCrumbButton(_ crumb: FolderRecord, fixedFullWidth: Bool) -> some View {
        Button {
            navigate(to: .folder(crumb.id))
        } label: {
            HStack(spacing: 5) {
                CharkleFolderIcon(
                    colorHex: crumb.colorHex,
                    customSymbol: crumb.customSymbol,
                    size: 15,
                    isActive: true
                )
                .fixedSize()
                Text(crumb.name)
                    .font(CharkleTheme.text(.headline, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: fixedFullWidth, vertical: false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .charkleTooltip(library.folderDisplayPath(for: crumb.id), group: "topbar-context", edge: .bottom)
    }

    private var activeFilterTokens: [CharkleFilterToken] {
        var tokens: [CharkleFilterToken] = []
        if let hex = library.filter.selectedColorHex {
            tokens.append(.color(hex))
        }
        for kind in MediaKind.allCases where library.filter.kinds.contains(kind) {
            tokens.append(.mediaKind(kind))
        }
        if let shape = library.filter.shape {
            tokens.append(.orientation(shape))
        }
        if library.filter.minRating > 0 {
            tokens.append(.minRating(library.filter.minRating))
        }
        for tag in library.filter.tags.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
            tokens.append(.tag(tag))
        }
        if library.filter.onlyPinnedOffline {
            tokens.append(.pinnedOffline)
        }
        return tokens
    }

    private var hasActiveVisualPopoverFilters: Bool {
        !library.filter.kinds.isEmpty
            || library.filter.selectedColorHex != nil
            || library.filter.shape != nil
            || library.filter.minRating > 0
            || library.filter.onlyPinnedOffline
    }

    private func removeFilterToken(_ token: CharkleFilterToken) {
        switch token.kind {
        case .color:
            library.filter.selectedColorHex = nil
        case .mediaKind(let kind):
            library.filter.kinds.remove(kind)
        case .orientation:
            library.filter.shape = nil
        case .minRating:
            library.filter.minRating = 0
        case .tag(let name):
            library.filter.tags.remove(name)
            if case .tag(let destTag) = coordinator.selectedDestination,
               destTag.caseInsensitiveCompare(name) == .orderedSame {
                coordinator.selectedDestination = .allItems
            }
        case .pinnedOffline:
            library.filter.onlyPinnedOffline = false
        }
        Task { await library.refreshAssets() }
    }

    private func clearVisualPopoverFilters() {
        library.filter.kinds.removeAll()
        library.filter.selectedColorHex = nil
        library.filter.shape = nil
        library.filter.minRating = 0
        library.filter.onlyPinnedOffline = false
        Task { await library.refreshAssets() }
    }

    private func searchAndFilterIsland(isUltraCompact: Bool, showFilterText: Bool) -> some View {
        let tokens = activeFilterTokens
        let isFilterActive = coordinator.isVisualFilterBarPresented || hasActiveVisualPopoverFilters

        return CharkleTokenSearchField(
            text: $searchDraft,
            tokens: tokens,
            onRemoveToken: removeFilterToken,
            placeholder: isUltraCompact ? "搜索素材…" : "搜索素材、标签或颜色…",
            isRefiningSearch: library.isRunningSemanticSearch,
            compact: galleryViewportWidth < 960,
            wrapsInGlassIsland: true,
            onSubmit: {
                searchDebounceTask?.cancel()
                library.filter.searchQuery = searchDraft
                let trimmed = searchDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                Task {
                    if trimmed.isEmpty {
                        await library.clearSemanticSearch()
                    } else {
                        await library.refreshAssets(semanticEnhancementDelayMs: 0)
                    }
                }
            }
        ) {
            Button {
                coordinator.isVisualFilterBarPresented.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 13.5, weight: .medium))
                        .symbolVariant(isFilterActive ? .fill : .none)
                    if showFilterText {
                        Text("筛选")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(isFilterActive ? activeAccent : CharkleTheme.secondaryInk(for: colorScheme))
                .padding(.horizontal, showFilterText ? 7 : 5)
                .frame(height: 24)
                .background(
                    isFilterActive
                        ? CharkleTheme.accentSoft(for: colorScheme, source: coordinator.accentSource)
                        : Color.clear,
                    in: Capsule(style: .continuous)
                )
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(CharkleTactileButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .charkleTooltip("筛选", shortcut: "⇧⌘S", group: "topbar-search", edge: .bottom)
            .popover(
                isPresented: Binding(
                    get: { coordinator.isVisualFilterBarPresented },
                    set: { coordinator.isVisualFilterBarPresented = $0 }
                ),
                arrowEdge: .bottom
            ) {
                visualFilterPopoverContent
                    .environment(\.charkleAccentSource, coordinator.accentSource)
                    .tint(activeAccent)
            }
        }
        .frame(
            minWidth: isUltraCompact ? 110 : 152,
            idealWidth: tokens.isEmpty
                ? (galleryViewportWidth >= 1280 ? 240 : 196)
                : (galleryViewportWidth >= 1280 ? 310 : 240),
            maxWidth: isUltraCompact
                ? .infinity
                : (tokens.isEmpty
                    ? (galleryViewportWidth >= 1320 ? 272 : 224)
                    : (galleryViewportWidth >= 1320 ? 370 : 290))
        )
    }

    private func viewSortDensityIsland(
        isUltraCompact: Bool,
        supportsDensity: Bool,
        showDensitySlider: Bool,
        showSortLabel: Bool
    ) -> some View {
        HStack(spacing: isUltraCompact ? 4 : 6) {
            if isUltraCompact {
                // Ultra-compact (< 600pt): single menu holding layout modes + density steps
                Menu {
                    ForEach(GalleryLayoutMode.allCases, id: \.self) { mode in
                        Button {
                            withAnimation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion)) {
                                coordinator.selectGalleryLayoutModeForCurrentDestination(mode)
                            }
                        } label: {
                            if coordinator.galleryLayoutMode == mode {
                                Label(mode.localizedLabel, systemImage: "checkmark")
                            } else {
                                Text(mode.localizedLabel)
                            }
                        }
                    }
                    if supportsDensity {
                        Divider()
                        Button("放大卡片") {
                            stepGalleryDensity(direction: 1)
                        }
                        Button("缩小卡片") {
                            stepGalleryDensity(direction: -1)
                        }
                        Button("恢复默认尺寸") {
                            coordinator.targetColumnWidth = 228
                        }
                    }
                } label: {
                    Image(systemName: Self.layoutModeSymbol(for: coordinator.galleryLayoutMode))
                        .font(.system(size: 13, weight: .medium))
                        .symbolVariant(.fill)
                        .foregroundStyle(activeAccent)
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("画廊视图与排版")
                .menuStyle(.button)
                .buttonStyle(CharkleMenuTriggerButtonStyle())
                .menuIndicator(.hidden)
                .fixedSize()
                .charkleTooltip("视图与缩放", group: "topbar-view-modes", edge: .bottom)
            } else {
                CharkleSegmentedControl(
                    selection: Binding(
                        get: { coordinator.galleryLayoutMode },
                        set: { coordinator.selectGalleryLayoutModeForCurrentDestination($0) }
                    ),
                    options: GalleryLayoutMode.allCases,
                    size: .compact,
                    fullWidth: false,
                    useAccentForSelected: true,
                    showsTrack: false,
                    tooltipGroup: "topbar-view-modes",
                    tooltipEdge: .bottom,
                    systemImage: { Self.layoutModeSymbol(for: $0) },
                    helpText: { Self.layoutModeHelpText(for: $0) },
                    shortcut: { Self.layoutModeShortcut(for: $0) }
                )
            }

            CharkleHairlineDivider(axis: .vertical)
                .frame(height: 15)

            // Sort Menu
            Menu {
                ForEach(SortOrder.allCases, id: \.self) { order in
                    Button {
                        Task { await library.setSortOrder(order) }
                    } label: {
                        HStack {
                            Text(order.localizedLabel)
                            if library.filter.sortBy == order {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                if showSortLabel {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                        Text(library.filter.sortBy.localizedLabel)
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.88))
                            .lineLimit(1)
                        CharkleDropdownChevron(size: 8)
                    }
                    .padding(.horizontal, 4)
                    .frame(height: 24)
                    .contentShape(Rectangle())
                } else {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
            }
            .menuStyle(.button)
            .buttonStyle(CharkleMenuTriggerButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .charkleTooltip("排序：\(library.filter.sortBy.localizedLabel)", group: "topbar-view-modes", edge: .bottom)

            // Compact Density Control (inline slider >= 840pt; compact menu on 600..<840pt)
            if supportsDensity && !isUltraCompact {
                CharkleHairlineDivider(axis: .vertical)
                    .frame(height: 15)

                if showDensitySlider {
                    HStack(spacing: 4) {
                        Button {
                            stepGalleryDensity(direction: -1)
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                                .frame(width: 18, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("缩小卡片")
                        .charkleTooltip("缩小卡片", group: "topbar-view-modes", edge: .bottom)

                        Slider(
                            value: Binding(
                                get: { coordinator.targetColumnWidth },
                                set: { coordinator.targetColumnWidth = $0 }
                            ),
                            in: 130...420
                        )
                        .controlSize(.mini)
                        .frame(width: galleryViewportWidth >= 1180 ? 64 : 50)
                        .charkleTooltip("卡片密度", group: "topbar-view-modes", edge: .bottom)

                        Button {
                            stepGalleryDensity(direction: 1)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                                .frame(width: 18, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("放大卡片")
                        .charkleTooltip("放大卡片", group: "topbar-view-modes", edge: .bottom)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                } else {
                    Menu {
                        Button("放大卡片") {
                            stepGalleryDensity(direction: 1)
                        }
                        Button("缩小卡片") {
                            stepGalleryDensity(direction: -1)
                        }
                        Divider()
                        Button("恢复默认尺寸") {
                            coordinator.targetColumnWidth = 228
                        }
                    } label: {
                        Image(systemName: "plus.forwardslash.minus")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(CharkleMenuTriggerButtonStyle())
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("卡片密度")
                    .charkleTooltip("卡片密度", group: "topbar-view-modes", edge: .bottom)
                }
            }
        }
        .padding(.horizontal, isUltraCompact ? 6 : 7)
        .frame(height: 34)
        .charkleLiquidGlass(.regular, in: Capsule(style: .continuous))
        .fixedSize(horizontal: true, vertical: false)
    }

    private func actionSyncInspectorIsland(isUltraCompact: Bool) -> some View {
        let ctaLabel: String? = if galleryViewportWidth >= 1180 {
            "新建情绪板"
        } else if galleryViewportWidth >= 900 {
            "新建"
        } else {
            nil
        }

        return HStack(spacing: isUltraCompact ? 4 : 6) {
            // Rapid Moodboard Generator CTA
            Button {
                coordinator.presentMoodboardGenerator(
                    entry: library.selectedAssetIDs.count >= 2 ? .selection : .prompt
                )
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 13, weight: .medium))
                        .symbolVariant(.fill)
                        .foregroundStyle(activeAccent)
                    if let ctaLabel {
                        Text(ctaLabel)
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                            .foregroundStyle(.primary.opacity(0.90))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, ctaLabel != nil ? 6 : 4)
                .frame(minWidth: 26, minHeight: 24, maxHeight: 24)
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(CharkleTactileButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .charkleTooltip("新建情绪板", shortcut: "⌘N", group: "topbar-actions", edge: .bottom)

            CharkleHairlineDivider(axis: .vertical)
                .frame(height: 15)

            // Isolated fixed-width sync indicator so 20Hz live sync progress updates never re-render
            // MainWindowView or resize the top glass toolbar island
            FloatingSyncStatusPill(
                syncAndAI: syncAndAI,
                embeddedInIsland: true,
                onOpenSettings: {
                    let targetTab: CharkleSettingsTab = syncAndAI.syncConfig.mode == .localOnly ? .library : .sync
                    withAnimation(CharkleMotion.accessible(CharkleMotion.enterMd, reduced: reduceMotion)) {
                        coordinator.openSettings(tab: targetTab)
                    }
                },
                onTriggerManualSync: triggerManualCloudSync
            )

            CharkleHairlineDivider(axis: .vertical)
                .frame(height: 15)

            // Inspector Toggle
            Button {
                coordinator.isInspectorVisible.toggle()
            } label: {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 13.5, weight: .medium))
                    .symbolVariant(coordinator.isInspectorVisible ? .fill : .none)
                    .foregroundStyle(coordinator.isInspectorVisible ? activeAccent : CharkleTheme.secondaryInk(for: colorScheme))
                    .frame(width: 26, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(CharkleTactileButtonStyle())
            .accessibilityLabel("检查器")
            .charkleTooltip("检查器", shortcut: "⌥⌘I", group: "topbar-actions", edge: .bottom)
        }
        .padding(.horizontal, isUltraCompact ? 6 : 8)
        .frame(height: 34)
        .charkleLiquidGlass(.regular, in: Capsule(style: .continuous))
        .fixedSize(horizontal: true, vertical: false)
    }

    private func stepGalleryDensity(direction: Int) {
        coordinator.targetColumnWidth = Double(MasonryLayoutEngine.steppedColumnWidth(
            currentWidth: CGFloat(coordinator.targetColumnWidth),
            direction: direction,
            layoutMode: coordinator.galleryLayoutMode,
            containerWidth: galleryViewportWidth
        ))
    }

    // MARK: - Lightweight Visual & Color Filter Popover (Replaces Heavy 92pt Stacked Strip)

    private var visualFilterPopoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("筛选条件")
                    .font(CharkleTheme.text(.body, weight: .semibold))
                Spacer(minLength: 4)
                if hasActiveVisualPopoverFilters {
                    Button("清除全部") {
                        clearVisualPopoverFilters()
                    }
                    .buttonStyle(CharkleButtonStyle(.subtle, size: .xs))
                }
            }

            CharkleHairlineDivider()

            // Color Filter with 10 studio swatches + native NSColorSampler screen eyedropper + HEX + CIELAB tolerance
            CharkleColorFilterPopover(
                selectedColorHex: Binding(
                    get: { library.filter.selectedColorHex },
                    set: { library.filter.selectedColorHex = $0 }
                ),
                colorTolerance: Binding(
                    get: { library.filter.colorTolerance },
                    set: { library.filter.colorTolerance = $0 }
                ),
                title: "主色调",
                embedded: true,
                onSelectColor: { _ in
                    Task { await library.refreshAssets() }
                },
                onToleranceChange: { _ in
                    colorToleranceDebounceTask?.cancel()
                    colorToleranceDebounceTask = Task {
                        try? await Task.sleep(for: .milliseconds(100))
                        guard !Task.isCancelled else { return }
                        await library.refreshAssets()
                    }
                }
            )

            CharkleHairlineDivider()

            // Media Kinds
            VStack(alignment: .leading, spacing: 7) {
                Text("媒体类型")
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                    .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))

                CharkleFlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(MediaKind.allCases, id: \.self) { kind in
                        let active = library.filter.kinds.contains(kind)
                        Button {
                            if active { library.filter.kinds.remove(kind) }
                            else { library.filter.kinds.insert(kind) }
                            Task { await library.refreshAssets() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: Self.mediaKindSymbol(for: kind))
                                    .font(.system(size: 10.5, weight: .medium))
                                    .symbolVariant(active ? .fill : .none)
                                Text(kind.localizedLabel)
                                    .font(CharkleTheme.text(.caption, weight: active ? .semibold : .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(
                                active
                                    ? CharkleTheme.accentButtonForeground(for: colorScheme, source: coordinator.accentSource)
                                    : Color.primary.opacity(0.84)
                            )
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(
                                active
                                    ? CharkleTheme.accentButtonFill(for: colorScheme, source: coordinator.accentSource)
                                    : CharkleTheme.surfaceSubtle(for: colorScheme),
                                in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                            )
                        }
                        .buttonStyle(CharkleTactileButtonStyle())
                    }
                }
            }

            CharkleHairlineDivider()

            // Aspect Orientation
            VStack(alignment: .leading, spacing: 7) {
                Text("画幅比例")
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                    .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))

                HStack(spacing: 6) {
                    ForEach(AspectShape.allCases, id: \.self) { shape in
                        let active = library.filter.shape == shape
                        Button {
                            library.filter.shape = active ? nil : shape
                            Task { await library.refreshAssets() }
                        } label: {
                            Text(shape.localizedLabel)
                                .font(CharkleTheme.text(.caption, weight: active ? .semibold : .medium))
                                .lineLimit(1)
                                .foregroundStyle(
                                    active
                                        ? CharkleTheme.accentButtonForeground(for: colorScheme, source: coordinator.accentSource)
                                        : Color.primary.opacity(0.84)
                                )
                                .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
                                .background(
                                    active
                                        ? CharkleTheme.accentButtonFill(for: colorScheme, source: coordinator.accentSource)
                                        : CharkleTheme.surfaceSubtle(for: colorScheme),
                                    in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                                )
                        }
                        .buttonStyle(CharkleTactileButtonStyle())
                    }
                }
            }

            CharkleHairlineDivider()

            // Minimum Rating + Local Offline Retention
            HStack(spacing: 8) {
                HStack(spacing: 3) {
                    Text("最低评分")
                        .font(CharkleTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                        .padding(.trailing, 3)

                    ForEach(1...5, id: \.self) { star in
                        let filled = star <= library.filter.minRating
                        Button {
                            library.filter.minRating = (library.filter.minRating == star) ? 0 : star
                            Task { await library.refreshAssets() }
                        } label: {
                            Image(systemName: "star")
                                .font(.system(size: 12.5, weight: .medium))
                                .symbolVariant(filled ? .fill : .none)
                                .foregroundStyle(filled ? Color(charkleHex: "#E5B243") : CharkleTheme.secondaryInk(for: colorScheme).opacity(0.55))
                                .frame(width: 20, height: 22)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(library.filter.minRating == star ? "清除最低评分筛选" : "最低 \(star) 星")
                        .buttonStyle(.plain)
                        .charkleTooltip("\(star) 星及以上", group: "filter-rating", edge: .top)
                    }
                }

                Spacer(minLength: 6)

                Button {
                    library.filter.onlyPinnedOffline.toggle()
                    Task { await library.refreshAssets() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 11, weight: .medium))
                            .symbolVariant(library.filter.onlyPinnedOffline ? .fill : .none)
                        Text("本地保留")
                            .font(CharkleTheme.text(.caption, weight: library.filter.onlyPinnedOffline ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(library.filter.onlyPinnedOffline ? activeAccent : CharkleTheme.secondaryInk(for: colorScheme))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        library.filter.onlyPinnedOffline
                            ? CharkleTheme.accentSoft(for: colorScheme, source: coordinator.accentSource)
                            : CharkleTheme.surfaceSubtle(for: colorScheme),
                        in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                    )
                }
                .buttonStyle(CharkleTactileButtonStyle())
            }
        }
        .padding(14)
        .frame(width: 336)
    }

    private static func layoutModeSymbol(for mode: GalleryLayoutMode) -> String {
        switch mode {
        case .verticalMasonry: "rectangle.split.3x1"
        case .horizontalJustified: "rectangle.split.1x2"
        case .galleryFilmstrip: "film"
        case .ringGallery: "square.stack.3d.forward.dottedline"
        case .compactList: "list.bullet"
        }
    }

    private static func layoutModeHelpText(for mode: GalleryLayoutMode) -> String {
        switch mode {
        case .verticalMasonry: "纵向瀑布流"
        case .horizontalJustified: "横向等高流"
        case .galleryFilmstrip: "画廊胶片"
        case .ringGallery: "环形画廊"
        case .compactList: "紧凑列表"
        }
    }

    private static func layoutModeShortcut(for mode: GalleryLayoutMode) -> String {
        switch mode {
        case .verticalMasonry: "1"
        case .horizontalJustified: "2"
        case .galleryFilmstrip: "3"
        case .ringGallery: "4"
        case .compactList: "5"
        }
    }

    private static func mediaKindSymbol(for kind: MediaKind) -> String {
        switch kind {
        case .image: "photo"
        case .animatedImage: "photo.stack"
        case .video: "video"
        case .webBookmark: "globe"
        case .document: "doc.text"
        case .designFile: "square.on.circle"
        case .audio: "waveform"
        case .model3D: "cube"
        }
    }

    // MARK: - Inbox Batch Triage Sheet

    private func triggerInboxBatchTriage() {
        let targetIDs = library.selectedAssetIDs.isEmpty ? [] : Array(library.selectedAssetIDs)
        Task {
            if let recs = await library.runInboxBatchTriage(assetIDs: targetIDs, maxCount: 24) {
                selectedTriageIDs = Set(
                    recs.filter { $0.recommendedFolderID != nil && $0.confidence >= 0.65 }.map(\.assetID)
                )
                showInboxBatchTriageSheet = true
            } else if let err = library.lastError {
                coordinator.showToast(err, icon: "exclamationmark.triangle", tone: .warning)
            }
        }
    }

    private var inboxBatchTriageSheet: some View {
        let recs = library.inboxTriageRecommendations
        let actionable = recs.filter { $0.recommendedFolderID != nil }
        let selectedRecs = actionable.filter { selectedTriageIDs.contains($0.assetID) }

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(activeAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("智能分拣")
                        .font(CharkleTheme.text(.headline, weight: .semibold))
                    Text("\(actionable.count)/\(recs.count) 项匹配已有文件夹")
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
            }

            if recs.isEmpty {
                Text("暂无可分拣素材")
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 32)
            } else {
                let rowOuterRadius = CharkleTheme.Radius.settingsOuter
                let rowPadding: CGFloat = 8
                let thumbInnerRadius = CharkleTheme.Radius.concentricInner(outer: rowOuterRadius, padding: rowPadding)
                ScrollView(.vertical) {
                    VStack(spacing: 8) {
                        ForEach(recs) { rec in
                            let hasTarget = rec.recommendedFolderID != nil
                            let isChecked = selectedTriageIDs.contains(rec.assetID)
                            HStack(spacing: 10) {
                                Button {
                                    guard hasTarget else { return }
                                    if isChecked { selectedTriageIDs.remove(rec.assetID) }
                                    else { selectedTriageIDs.insert(rec.assetID) }
                                } label: {
                                    Image(systemName: !hasTarget ? "minus.circle" : (isChecked ? "checkmark.circle.fill" : "circle"))
                                        .font(.system(size: 16))
                                        .foregroundStyle(!hasTarget ? Color.secondary.opacity(0.45) : (isChecked ? activeAccent : Color.secondary))
                                }
                                .accessibilityLabel(!hasTarget ? "无推荐目录" : (isChecked ? "取消勾选" : "勾选"))
                                .buttonStyle(.plain)
                                .disabled(!hasTarget)

                                if let asset = library.allAssetsByID[rec.assetID] {
                                    AssetThumbnailSurface(
                                        asset: asset,
                                        loader: library.thumbnailLoader,
                                        tier: .grid520,
                                        cornerRadius: thumbInnerRadius
                                    )
                                    .frame(width: 44, height: 44)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(rec.assetTitle)
                                        .font(CharkleTheme.text(.body, weight: .medium))
                                        .lineLimit(1)
                                    Text(rec.reason)
                                        .font(CharkleTheme.text(.caption))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 8)

                                if let folderName = rec.recommendedFolderName {
                                    HStack(spacing: 5) {
                                        Image(systemName: "folder.fill")
                                            .font(.system(size: 10.5))
                                        Text(folderName)
                                            .font(CharkleTheme.text(.caption, weight: .semibold))
                                        Text("\(Int((rec.confidence * 100).rounded()))%")
                                            .font(CharkleTheme.text(.caption, weight: .medium))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                    .foregroundStyle(rec.confidence >= 0.65 ? activeAccent : Color.primary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(
                                        rec.confidence >= 0.65
                                            ? CharkleTheme.accentSoft(for: colorScheme, source: coordinator.accentSource)
                                            : Color.primary.opacity(0.08),
                                        in: Capsule(style: .continuous)
                                    )
                                } else {
                                    Text("留在收件箱")
                                        .font(CharkleTheme.text(.caption, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.primary.opacity(0.06), in: Capsule(style: .continuous))
                                }
                            }
                            .padding(rowPadding)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: rowOuterRadius, style: .continuous))
                        }
                    }
                    .charkleCleanScrollbars(hidden: false)
                }
                .frame(maxHeight: 360)
            }

            HStack {
                if !actionable.isEmpty {
                    Button(selectedRecs.count == actionable.count ? "取消全选" : "全选") {
                        if selectedRecs.count == actionable.count {
                            selectedTriageIDs.removeAll()
                        } else {
                            selectedTriageIDs = Set(actionable.map(\.assetID))
                        }
                    }
                    .buttonStyle(CharkleButtonStyle(.standard, size: .sm))
                }

                Spacer()

                Button("取消") {
                    showInboxBatchTriageSheet = false
                }
                .buttonStyle(CharkleButtonStyle(.standard, size: .sm))
                .keyboardShortcut(.cancelAction)

                Button("归档 (\(selectedRecs.count))") {
                    let batch = selectedRecs
                    showInboxBatchTriageSheet = false
                    Task {
                        let moved = await library.applyInboxTriageRecommendations(batch)
                        coordinator.showToast("智能分拣完成：已归档 \(moved) 项素材", icon: "checkmark.circle.fill")
                    }
                }
                .buttonStyle(CharkleButtonStyle(.accent, size: .sm))
                .keyboardShortcut(.defaultAction)
                .disabled(selectedRecs.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 600)
    }

    // MARK: - Inbox Triage Bar & Celebratory Empty State

    private var inboxTriageBar: some View {
        let targetIDs: [UUID] = if !library.selectedAssetIDs.isEmpty {
            orderedTargetAssetIDs(from: library.selectedAssetIDs)
        } else if let first = library.assets.first {
            [first.id]
        } else {
            []
        }

        let isNarrowBar = galleryViewportWidth < 620
        let barOuterRadius = CharkleTheme.Radius.cardOuter
        let barVerticalPadding: CGFloat = 6
        let innerChipRadius = CharkleTheme.Radius.concentricInner(outer: barOuterRadius, padding: barVerticalPadding)
        return HStack(spacing: isNarrowBar ? 7 : 10) {
            HStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 13, weight: .medium))
                    .symbolVariant(.fill)
                    .foregroundStyle(activeAccent)
                Text(isNarrowBar ? "\(library.inboxCount) 项" : "待整理 \(library.inboxCount) 项")
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)

            CharkleHairlineDivider(axis: .vertical).frame(height: 15)

            // AI Suggested Folder 1-Click Pill
            if let suggestion = library.suggestedFolder, !targetIDs.isEmpty {
                Button {
                    Task {
                        guard await library.moveAssets(targetIDs, toFolderID: suggestion.folderID) else {
                            coordinator.showToast("移动失败：\(library.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                            return
                        }
                        coordinator.showToast("已采纳 AI 推荐移入「\(suggestion.folderName)」", icon: "sparkles")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10, weight: .semibold))
                        Text("推荐：\(suggestion.folderName)")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(activeAccent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(CharkleTheme.accentSoft(for: colorScheme, source: coordinator.accentSource), in: Capsule(style: .continuous))
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(CharkleTactileButtonStyle())
                .charkleTooltip(suggestion.reason, group: "inbox-triage", edge: .bottom)
            }

            // Batch Inbox Smart Triage
            if !library.folders.isEmpty {
                Button {
                    triggerInboxBatchTriage()
                } label: {
                    HStack(spacing: 4) {
                        if library.isRunningInboxTriage {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        Text(library.isRunningInboxTriage ? "分拣中…" : (isNarrowBar ? "分拣" : "智能分拣"))
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(activeAccent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(CharkleTheme.accentSoft(for: colorScheme, source: coordinator.accentSource), in: Capsule(style: .continuous))
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(CharkleTactileButtonStyle())
                .disabled(library.isRunningInboxTriage)
                .charkleTooltip("智能分拣", group: "inbox-triage", edge: .bottom)
            }

            // Quick 1–9 Folder Archive Chips (in deterministic tree order + full hierarchical menu)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    let orderedNodes = Array(library.flattenedFolderHierarchy.prefix(9))
                    ForEach(Array(orderedNodes.enumerated()), id: \.element.id) { idx, node in
                        let folder = node.folder
                        Button {
                            guard !targetIDs.isEmpty else { return }
                            Task {
                                guard await library.moveAssets(targetIDs, toFolderID: folder.id) else {
                                    coordinator.showToast("移动失败：\(library.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                    return
                                }
                                coordinator.showToast("已归档至「\(library.folderDisplayPath(for: folder.id))」", icon: "folder.fill")
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text("\(idx + 1)")
                                    .font(CharkleTheme.text(.caption, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 16, minHeight: 16, maxHeight: 16)
                                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous))
                                Text(node.depth > 0 ? "↳ \(folder.name)" : folder.name)
                                    .font(CharkleTheme.text(.caption, weight: .medium))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: innerChipRadius, style: .continuous))
                        }
                        .buttonStyle(CharkleTactileButtonStyle())
                        .charkleTooltip(library.folderDisplayPath(for: folder.id), shortcut: "\(idx + 1)", group: "inbox-triage", edge: .bottom)
                    }

                    if !library.folders.isEmpty {
                        Menu {
                            CharkleHierarchicalFolderMenuContent(
                                folders: library.folders,
                                includeInbox: false,
                                parentSelfPrefix: "归档至"
                            ) { folderID in
                                guard !targetIDs.isEmpty, let folderID else { return }
                                Task {
                                    guard await library.moveAssets(targetIDs, toFolderID: folderID) else {
                                        coordinator.showToast("移动失败：\(library.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                        return
                                    }
                                    coordinator.showToast("已归档至「\(library.folderDisplayPath(for: folderID))」", icon: "folder.fill")
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "folder")
                                    .font(.system(size: 10, weight: .medium))
                                Text("全部目录")
                                    .font(CharkleTheme.text(.caption, weight: .medium))
                                    .lineLimit(1)
                                CharkleDropdownChevron(size: 8)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: innerChipRadius, style: .continuous))
                        }
                        .menuStyle(.button)
                        .buttonStyle(CharkleMenuTriggerButtonStyle())
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                }
            }

            Spacer(minLength: 4)

            // 1-Click Send to Moodboard
            Menu {
                ForEach(moodboards.boards) { board in
                    Button(board.title) {
                        let items = targetIDs.compactMap { library.allAssetsByID[$0] }
                        Task {
                            guard await moodboards.addAssetsToSpecificBoard(boardID: board.id, assets: items) else {
                                coordinator.showToast("加入情绪板失败：\(moodboards.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                return
                            }
                            coordinator.showToast("已收入情绪板「\(board.title)」", icon: "rectangle.3.group")
                        }
                    }
                }
                Divider()
                Button("新建情绪板…") {
                    library.selectedAssetIDs = Set(library.assets.prefix(16).map(\.id))
                    coordinator.presentMoodboardGenerator(entry: .selection)
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 12, weight: .medium))
                        .symbolVariant(.fill)
                        .foregroundStyle(activeAccent)
                    Text(isNarrowBar ? "情绪板" : "加入情绪板")
                        .font(CharkleTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.90))
                        .lineLimit(1)
                    CharkleDropdownChevron(size: 8)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.07), in: Capsule(style: .continuous))
            }
            .menuStyle(.button)
            .buttonStyle(CharkleMenuTriggerButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()

            CharkleHairlineDivider(axis: .vertical).frame(height: 15)

            Button(role: .destructive) {
                let nextID = MasonryLayoutEngine.nextFocusAssetIDAfterDeleting(
                    deletedIDs: Set(targetIDs),
                    in: library.assets.map(\.id)
                )
                trashGalleryAssetsWithUndo(
                    targetIDs,
                    nextFocusSelectionID: nextID,
                    selectNextWhenUnselected: !library.selectedAssetIDs.isEmpty
                )
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(
                        isInboxTrashHovered && !targetIDs.isEmpty
                            ? CharkleTheme.destructive(for: colorScheme)
                            : CharkleTheme.secondaryInk(for: colorScheme)
                    )
                    .frame(width: 26, height: 26)
                    .background(
                        isInboxTrashHovered && !targetIDs.isEmpty
                            ? CharkleTheme.destructive(for: colorScheme).opacity(colorScheme == .dark ? 0.16 : 0.10)
                            : Color.primary.opacity(0.06),
                        in: Circle()
                    )
                    .contentShape(Circle())
            }
            .accessibilityLabel("移到废纸篓")
            .buttonStyle(CharkleTactileButtonStyle())
            .disabled(targetIDs.isEmpty)
            .onHover { hovering in
                if isInboxTrashHovered != hovering {
                    isInboxTrashHovered = hovering
                }
            }
            .accessibilityLabel("移至废纸篓")
            .charkleTooltip("移至废纸篓", shortcut: "⌫", group: "inbox-triage", edge: .bottom)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, barVerticalPadding)
        .charkleLiquidGlass(.regular, in: RoundedRectangle(cornerRadius: barOuterRadius, style: .continuous))
    }

    // MARK: - Trash Recovery & Empty Bar

    private var trashActionBar: some View {
        let allIDs = library.assets.map(\.id)
        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "trash")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("废纸篓（\(allIDs.count) 项）")
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                    .monospacedDigit()
            }

            Spacer(minLength: 8)

            Button {
                Task {
                    await library.restoreAssets(allIDs)
                    coordinator.showToast("已将 \(allIDs.count) 项放回原处", icon: "arrow.uturn.backward")
                }
            } label: {
                Label("全部放回", systemImage: "arrow.uturn.backward")
            }
            .buttonStyle(CharkleButtonStyle(.standard, size: .xs, cornerRadius: 999))

            Button(role: .destructive) {
                pendingPermanentDeleteIsEmptyTrash = true
                pendingPermanentDeleteIDs = allIDs
            } label: {
                Label("清空废纸篓…", systemImage: "trash.slash")
            }
            .buttonStyle(CharkleButtonStyle(.destructive, size: .xs, cornerRadius: 999))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .charkleLiquidGlass(.regular, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardOuter, style: .continuous))
    }

    // MARK: - Folder Subfolders Strip + Click-Outside Popover Creator

    private func folderSubfoldersBar(folderID: UUID, showInlineBreadcrumb: Bool) -> some View {
        let crumbs = library.folderBreadcrumbs(for: folderID)
        let children = library.childFolders(of: folderID)

        return HStack(spacing: 10) {
            if showInlineBreadcrumb {
                // Compact breadcrumb path when top context title is hidden on narrow viewports
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(crumbs.enumerated()), id: \.element.id) { index, crumb in
                            if index > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            Button {
                                navigate(to: .folder(crumb.id))
                            } label: {
                                HStack(spacing: 4) {
                                    if index == 0 {
                                        CharkleFolderIcon(colorHex: crumb.colorHex, customSymbol: crumb.customSymbol, size: 15, isActive: true)
                                    }
                                    Text(crumb.name)
                                        .font(CharkleTheme.text(.caption, weight: crumb.id == folderID ? .semibold : .medium))
                                        .foregroundStyle(crumb.id == folderID ? Color.primary : Color.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }

            if !children.isEmpty {
                if showInlineBreadcrumb {
                    CharkleHairlineDivider(axis: .vertical).frame(height: 15)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(children) { child in
                            let childCount = library.subtreeAssetCount(for: child.id)
                            Button {
                                navigate(to: .folder(child.id))
                            } label: {
                                HStack(spacing: 5) {
                                    CharkleFolderIcon(colorHex: child.colorHex, customSymbol: child.customSymbol, size: 14, isActive: false)
                                    Text(child.name)
                                        .font(CharkleTheme.text(.caption, weight: .medium))
                                        .lineLimit(1)
                                    if childCount > 0 {
                                        Text("\(childCount)")
                                            .font(CharkleTheme.text(.caption, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.06), in: Capsule(style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            Button {
                subfolderNameDraft = ""
                showCreateSubfolderPopover = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 11, weight: .medium))
                    Text(galleryViewportWidth < 580 ? "新建" : "新建子文件夹")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(activeAccent)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(CharkleTheme.accentSoft(for: colorScheme, source: coordinator.accentSource), in: Capsule(style: .continuous))
            }
            .buttonStyle(CharkleTactileButtonStyle())
            .popover(isPresented: $showCreateSubfolderPopover, arrowEdge: .bottom) {
                createSubfolderPopoverContent(parentID: folderID)
                    .environment(\.charkleAccentSource, coordinator.accentSource)
                    .tint(activeAccent)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .charkleLiquidGlass(.regular, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardOuter, style: .continuous))
    }

    private func createSubfolderPopoverContent(parentID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("新建子文件夹")
                .font(CharkleTheme.text(.body, weight: .semibold))
            HStack(spacing: 6) {
                TextField("子文件夹名称", text: $subfolderNameDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(CharkleTheme.text(.caption))
                    .frame(width: 190)
                    .focused($isSubfolderFieldFocused)
                    .onSubmit { commitNewSubfolder(parentID: parentID) }
                Button("创建") {
                    commitNewSubfolder(parentID: parentID)
                }
                .buttonStyle(CharkleButtonStyle(.accent, size: .xs))
                .disabled(subfolderNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .onAppear {
            DispatchQueue.main.async {
                isSubfolderFieldFocused = true
            }
        }
    }

    private func triggerAIRetagging(for ids: [UUID]) {
        guard !ids.isEmpty else { return }
        Task {
            let outcome = await library.retagAssetsWithCloudAI(ids: ids)
            switch outcome {
            case .aiDisabled:
                coordinator.showToast("请先在「设置 → AI 智能」中开启 AI 打标", icon: "sparkles", tone: .warning)
            case .cancelled(let completed, let total):
                coordinator.showToast("已停止重新打标（已完成 \(completed)/\(total) 项）", icon: "stop.circle")
            case .finished(let succeeded, let failed, let total, let firstError):
                if succeeded > 0 && failed == 0 {
                    coordinator.showToast(
                        total == 1 ? "已重新生成标签" : "已完成 \(succeeded) 项重新打标",
                        icon: "sparkles"
                    )
                } else if succeeded > 0 && failed > 0 {
                    coordinator.showToast(
                        "已完成 \(succeeded)/\(total) 项重新打标（\(failed) 项失败）",
                        icon: "exclamationmark.triangle",
                        tone: .warning
                    )
                } else {
                    coordinator.showToast(
                        firstError ?? "重新打标失败，请检查 AI 配置",
                        icon: "exclamationmark.triangle",
                        tone: .warning
                    )
                }
            }
        }
    }

    private func commitNewSubfolder(parentID: UUID) {
        let name = subfolderNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        subfolderNameDraft = ""
        showCreateSubfolderPopover = false
        Task {
            if let created = await library.createFolder(name: name, parentID: parentID) {
                coordinator.showToast("已创建子文件夹「\(created.name)」", icon: "folder.badge.plus")
            }
        }
    }

    private var inboxZeroCelebrationView: some View {
        InboxZeroCelebrationView(
            onBrowseAll: { navigate(to: .allItems) },
            onGenerateBoard: { coordinator.presentMoodboardGenerator(entry: .prompt) }
        )
    }

    @ViewBuilder
    private func emptyLibraryView(topInset: CGFloat) -> some View {
        let isAllItems = coordinator.selectedDestination == .allItems
        let isTrash = coordinator.selectedDestination == .trash
        let isFolder: Bool = {
            if case .folder = coordinator.selectedDestination { return true }
            return false
        }()
        let isFiltered = library.filter.hasActiveVisualFilters
            || !library.filter.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if isAllItems && !isFiltered && library.libraryAssetCount == 0 {
            QuickstartEmptyLibraryView(
                library: library,
                viewportWidth: galleryViewportWidth,
                topContentInset: topInset,
                shouldAnimateEntrance: quickstartCardShouldStagger,
                entranceDelayMs: quickstartCardEntranceDelayMs,
                jumpAnywhereShortcut: Self.resolvedJumpAnywhereShortcut(),
                onChooseFiles: onChooseFiles,
                onCollectClipboard: onCollectClipboard,
                onPreviewNotch: onToggleNotch,
                onOpenExtensionsSettings: {
                    withAnimation(CharkleMotion.accessible(CharkleMotion.enterMd, reduced: reduceMotion)) {
                        coordinator.openSettings(tab: .extensions)
                    }
                },
                onDropExternalInputs: { inputs, override in
                    handleExternalDrop(inputs, targetFolderID: nil, override: override)
                }
            )
            .onAppear {
                hasShownQuickstartEmptyCardOnce = true
                isQuickstartCardOnScreen = true
            }
            .onDisappear {
                isQuickstartCardOnScreen = false
            }
        } else {
            VStack(spacing: 14) {
                if isTrash && !isFiltered {
                    CharkleEmptyStateVignette(.emptyTrash)
                    Text("废纸篓为空")
                        .font(CharkleTheme.text(.headline, weight: .semibold))
                } else if isFiltered {
                    CharkleEmptyStateVignette(.noFilterResults)
                    Text("暂无匹配结果")
                        .font(CharkleTheme.text(.headline, weight: .semibold))
                    Button("清除筛选") {
                        searchDebounceTask?.cancel()
                        library.filter.searchQuery = ""
                        searchDraft = ""
                        library.filter.clearVisualFilters()
                        if case .tag = coordinator.selectedDestination {
                            coordinator.selectedDestination = .allItems
                        }
                        Task { await library.refreshAssets(semanticEnhancementDelayMs: nil) }
                    }
                    .buttonStyle(CharkleButtonStyle(.standard, size: .md))
                } else {
                    CharkleEmptyStateVignette(isFolder ? .emptyFolder : .emptyLibrary)
                    Text(isFolder ? "文件夹为空" : "暂无素材")
                        .font(CharkleTheme.text(.headline, weight: .semibold))
                    Button("采集剪贴板") { onCollectClipboard() }
                        .buttonStyle(CharkleButtonStyle(.accent, size: .md))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CharkleTheme.galleryGround(for: colorScheme))
        }
    }

    private func extractSubjectCutouts(_ ids: [UUID], _ mode: SubjectCutoutMode) {
        coordinator.extractSubjectCutouts(ids, mode: mode, library: library)
    }

    // MARK: - Multi-Select Floating Liquid Glass Batch Action Pill

    private var multiSelectFloatingActionPill: some View {
        let ids = Array(library.selectedAssetIDs)
        let selectedAssets = library.selectedAssets
        let isTrashSelection = coordinator.selectedDestination == .trash
            || (!selectedAssets.isEmpty && selectedAssets.allSatisfy(\.isTrashed))
        let allKeptLocally = !selectedAssets.isEmpty && selectedAssets.allSatisfy(\.pinnedOffline)
        let isCompactPill = galleryViewportWidth < 620

        return CharkleGlassContainer(spacing: isCompactPill ? 6 : 8) {
            HStack(spacing: isCompactPill ? 6 : 8) {
                Text("已选 \(ids.count) 项")
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .padding(.leading, 4)

                CharkleHairlineDivider(axis: .vertical).frame(height: 16)

                if isTrashSelection {
                    Button {
                        Task {
                            await library.restoreAssets(ids)
                            coordinator.showToast("已将 \(ids.count) 项放回原处", icon: "arrow.uturn.backward")
                        }
                    } label: {
                        Label("放回原处", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(CharkleButtonStyle(.accent, size: .xs, cornerRadius: 999))

                    Button(role: .destructive) {
                        pendingPermanentDeleteIDs = ids
                    } label: {
                        Label("彻底删除", systemImage: "trash.slash")
                    }
                    .buttonStyle(CharkleButtonStyle(.destructive, size: .xs, cornerRadius: 999))
                } else {
                    Button {
                        coordinator.guardLeavingActiveMoodboardIfNeeded {
                            Task {
                                if let board = await moodboards.createBoardFromSelection(assetIDs: ids, title: "精选情绪板 (\(ids.count))") {
                                    coordinator.openMoodboard(board.id)
                                    coordinator.showToast("已用 \(ids.count) 项生成情绪板", icon: "sparkles.rectangle.stack")
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles.rectangle.stack")
                                .font(.system(size: 11.5, weight: .semibold))
                                .symbolVariant(.fill)
                            Text(isCompactPill ? "情绪板" : "新建情绪板")
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(CharkleButtonStyle(.accent, size: .xs, cornerRadius: 999))

                    Button {
                        mergeSelectedAssetsIntoStack(ids, anchorID: selectedAssets.last?.id)
                    } label: {
                        if isCompactPill {
                            Image(systemName: "square.stack.3d.up")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 26, height: 26)
                        } else {
                            Label("合并版本", systemImage: "square.stack.3d.up")
                                .font(CharkleTheme.text(.caption, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                        }
                    }
                    .buttonStyle(.plain)
                    .charkleTooltip("合并为版本", group: "multi-select-bar", edge: .top)

                    Menu {
                        CharkleHierarchicalFolderMenuContent(
                            folders: library.folders,
                            includeInbox: true,
                            parentSelfPrefix: "放入"
                        ) { folderID in
                            Task {
                                guard await library.moveAssets(ids, toFolderID: folderID) else {
                                    coordinator.showToast("移动失败：\(library.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                    return
                                }
                                let dest = folderID.map { library.folderDisplayPath(for: $0) } ?? "收件箱"
                                coordinator.showToast("已移动到「\(dest)」", icon: "folder")
                            }
                        }
                    } label: {
                        if isCompactPill {
                            Image(systemName: "folder")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 26, height: 26)
                        } else {
                            Label("移动", systemImage: "folder")
                                .font(CharkleTheme.text(.caption, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(CharkleMenuTriggerButtonStyle())
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .charkleTooltip("移动到文件夹", group: "multi-select-bar", edge: .top)

                    Button {
                        showBatchTagPopover.toggle()
                    } label: {
                        if isCompactPill {
                            Image(systemName: "tag")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 26, height: 26)
                        } else {
                            Label("加标签", systemImage: "tag")
                                .font(CharkleTheme.text(.caption, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                        }
                    }
                    .buttonStyle(.plain)
                    .charkleTooltip("添加标签", group: "multi-select-bar", edge: .top)
                    .popover(isPresented: $showBatchTagPopover) {
                        let batchAssets = ids.compactMap { library.allAssetsByID[$0] }
                        let batchTagContext = TagAutocomplete.batchContext(for: batchAssets)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("为 \(ids.count) 项素材添加标签")
                                .font(CharkleTheme.text(.caption, weight: .semibold))
                            CharkleTagAutocompleteField(
                                placeholder: "输入标签回车…",
                                text: $quickBatchTagDraft,
                                libraryTags: library.tagCounts,
                                recentTagNames: library.recentTagNames,
                                tagUsageFrequency: library.tagUsageFrequencies,
                                suggestedAssetTags: batchTagContext.suggestedTags,
                                excludedTags: batchTagContext.excludedTags,
                                autoFocus: true,
                                keepFocusAfterCommit: false,
                                resetID: ids
                            ) { tags in
                                showBatchTagPopover = false
                                let label = tags.map { "#\($0)" }.joined(separator: " ")
                                Task {
                                    await library.addTags(tags, to: ids)
                                    coordinator.showToast("已为 \(ids.count) 项添加标签 \(label)", icon: "tag")
                                }
                            }
                            .frame(width: 248)
                        }
                        .padding(12)
                    }

                    Button {
                        if library.isEnrichingTags {
                            library.cancelRetagging()
                        } else {
                            triggerAIRetagging(for: ids)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if library.isEnrichingTags {
                                ProgressView().controlSize(.mini)
                                let prefix = library.enrichEngineLabel.isEmpty ? "" : "\(library.enrichEngineLabel) "
                                Text("\(prefix)\(library.enrichCompletedCount)/\(max(1, library.enrichTotalCount))")
                                    .monospacedDigit()
                            } else if isCompactPill {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .frame(width: 26, height: 26)
                            } else {
                                Image(systemName: "sparkles")
                                Text("AI 打标")
                            }
                        }
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .padding(.horizontal, isCompactPill && !library.isEnrichingTags ? 0 : 8)
                        .padding(.vertical, isCompactPill && !library.isEnrichingTags ? 0 : 5)
                    }
                    .buttonStyle(.plain)
                    .charkleTooltip(
                        library.isEnrichingTags ? "停止打标" : "AI 重新打标",
                        group: "multi-select-bar",
                        edge: .top
                    )

                    let visibleCutoutTargets = selectedAssets.map(\.id)
                    let remainingCutoutTargets = library.selectedAssetIDs.subtracting(visibleCutoutTargets)
                    let cutoutTargets = visibleCutoutTargets + remainingCutoutTargets.sorted { $0.uuidString < $1.uuidString }
                    let cutout = SubjectCutoutMenu(targetIDs: cutoutTargets, resolveAsset: library.primaryVersionAsset(for:))
                    if library.isExtractingSubjectCutouts {
                        Button(action: library.cancelSubjectCutouts) {
                            SubjectCutoutProgressLabel(library: library)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(.plain)
                        .charkleTooltip("停止提取主体", group: "multi-select-bar", edge: .top)
                    } else if let cutout {
                        Menu {
                            cutout.buttons { extractSubjectCutouts(cutoutTargets, $0) }
                        } label: {
                            if isCompactPill {
                                Image(systemName: SubjectCutoutMenu.symbol)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .frame(width: 26, height: 26)
                            } else {
                                Label(SubjectCutoutMenu.title, systemImage: SubjectCutoutMenu.symbol)
                                    .font(CharkleTheme.text(.caption, weight: .medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                            }
                        }
                        .menuStyle(.button)
                        .buttonStyle(CharkleMenuTriggerButtonStyle())
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel(SubjectCutoutMenu.title)
                        .charkleTooltip(SubjectCutoutMenu.title, group: "multi-select-bar", edge: .top)
                    }

                    let extractableLinkAssets = selectedAssets.filter(\.hasExtractableLinkMedia)
                    if !extractableLinkAssets.isEmpty {
                        Button {
                            let targets = extractableLinkAssets
                            coordinator.showToast(
                                "正在批量提取 \(targets.count) 个链接中的媒体为独立素材…",
                                icon: "square.and.arrow.down.on.square"
                            )
                            Task {
                                let result = await library.extractMediaFromSelectedLinks(targets)
                                if result.extractedCount > 0 {
                                    coordinator.showToast(
                                        "已从 \(result.processedLinkCount) 个链接批量保存 \(result.extractedCount) 项独立素材",
                                        icon: "square.and.arrow.down.on.square",
                                        tone: .success
                                    )
                                } else if let err = library.lastError {
                                    coordinator.showToast(err, icon: "exclamationmark.triangle", tone: .warning)
                                } else {
                                    coordinator.showToast("未能从所选链接提取到媒体文件", icon: "exclamationmark.triangle", tone: .warning)
                                }
                            }
                        } label: {
                            if isCompactPill {
                                Image(systemName: "square.and.arrow.down.on.square")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .frame(width: 26, height: 26)
                            } else {
                                Label("提取媒体(\(extractableLinkAssets.count))", systemImage: "square.and.arrow.down.on.square")
                                    .font(CharkleTheme.text(.caption, weight: .medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                            }
                        }
                        .buttonStyle(.plain)
                        .charkleTooltip("提取链接媒体", group: "multi-select-bar", edge: .top)
                    }

                    Menu {
                        Button {
                            exportAssetsToPureRef(ids, suggestedTitle: nil, openInPureRef: true)
                        } label: {
                            Label("在 PureRef 中打开（\(ids.count) 项）", systemImage: "arrow.up.forward.app")
                        }
                        Button {
                            exportAssetsToPureRef(ids, suggestedTitle: nil, openInPureRef: false)
                        } label: {
                            Label("导出为 .pur…", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        if isCompactPill {
                            Image(systemName: "square.grid.2x2")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 26, height: 26)
                        } else {
                            Label("PureRef", systemImage: "square.grid.2x2")
                                .font(CharkleTheme.text(.caption, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(CharkleMenuTriggerButtonStyle())
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .charkleTooltip("发送到 PureRef", group: "multi-select-bar", edge: .top)

                    Menu {
                        ForEach(1...5, id: \.self) { star in
                            Button(String(repeating: "★", count: star)) {
                                Task { await library.setRating(star, for: ids) }
                            }
                        }
                        Button("清除评分") { Task { await library.setRating(0, for: ids) } }
                    } label: {
                        if isCompactPill {
                            Image(systemName: "star")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 26, height: 26)
                        } else {
                            Label("评分", systemImage: "star")
                                .font(CharkleTheme.text(.caption, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(CharkleMenuTriggerButtonStyle())
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .charkleTooltip("评分", group: "multi-select-bar", edge: .top)

                    Button {
                        let nextPinned = !allKeptLocally
                        Task {
                            await library.togglePinOffline(ids: ids, pinned: nextPinned)
                            coordinator.showToast(
                                nextPinned ? "已将 \(ids.count) 项保留在本地" : "已取消 \(ids.count) 项本地保留",
                                icon: nextPinned ? "arrow.down.circle.fill" : "icloud"
                            )
                        }
                    } label: {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 13, weight: .medium))
                            .symbolVariant(allKeptLocally ? .fill : .none)
                            .foregroundStyle(allKeptLocally ? activeAccent : Color.primary)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(allKeptLocally ? "取消本地保留" : "保留在本地")
                    .charkleTooltip(
                        allKeptLocally ? "取消本地保留" : "保留在本地",
                        group: "multi-select-bar",
                        edge: .top
                    )

                    Button(role: .destructive) {
                        Task {
                            await library.trashAssets(ids)
                            coordinator.showToast(
                                "已移至废纸篓 (\(ids.count) 项)",
                                icon: "trash",
                                actionTitle: "撤销",
                                onAction: {
                                    Task {
                                        await library.restoreAssets(ids)
                                        coordinator.showToast("已放回原处 (\(ids.count) 项)", icon: "arrow.uturn.backward", tone: .success)
                                    }
                                }
                            )
                        }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(CharkleTheme.destructive(for: colorScheme))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("移至废纸篓")
                    .charkleTooltip("移至废纸篓", shortcut: "⌫", group: "multi-select-bar", edge: .top)
                }

                Button {
                    library.selectedAssetIDs.removeAll()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消选择")
                .charkleTooltip("取消选择", shortcut: "Esc", group: "multi-select-bar", edge: .top)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .charkleLiquidGlass(.regular, in: Capsule(style: .continuous))
        }
    }

    // MARK: - 2. Moodboards Home Gallery

    private var filteredMoodboardSummaries: [MoodboardSummary] {
        let query = moodboardsHomeSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base: [MoodboardSummary] = if query.isEmpty {
            moodboards.boards
        } else {
            moodboards.boards.filter {
                $0.title.lowercased().contains(query) || $0.subtitle.lowercased().contains(query)
            }
        }
        switch moodboardsHomeSort {
        case .updatedAt:
            return base.sorted { $0.updatedAt > $1.updatedAt }
        case .title:
            return base.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .itemCount:
            return base.sorted {
                if $0.itemCount != $1.itemCount { return $0.itemCount > $1.itemCount }
                return $0.updatedAt > $1.updatedAt
            }
        }
    }

    private var moodboardsHomeStage: some View {
        let displayedBoards = filteredMoodboardSummaries
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 10) {
                    if !isSidebarVisible {
                        Button {
                            withAnimation(CharkleMotion.accessible(CharkleMotion.drawerEase, reduced: reduceMotion)) {
                                isSidebarVisible = true
                            }
                        } label: {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .buttonStyle(.charkle(.standard, size: .icon, iconDimension: 28))
                        .accessibilityLabel("显示边栏")
                        .charkleTooltip("显示边栏", shortcut: "⌥⌘S", group: "moodboards-home-header", edge: .bottom)
                    }

                    Text("情绪板")
                        .font(CharkleTheme.text(.title, weight: .semibold))
                        .tracking(-0.3)

                    Spacer()

                    if !moodboards.boards.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            TextField("搜索情绪板…", text: $moodboardsHomeSearch)
                                .textFieldStyle(.plain)
                                .font(CharkleTheme.text(.caption))
                            if !moodboardsHomeSearch.isEmpty {
                                Button {
                                    moodboardsHomeSearch = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("清空搜索")
                            }
                        }
                        .padding(.horizontal, 9)
                        .frame(width: 184, height: 28)
                        .background(
                            CharkleTheme.surfaceElevated(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                                .strokeBorder(
                                    CharkleTheme.hairline(for: colorScheme),
                                    lineWidth: reduceTransparency ? 1.0 : CharkleTheme.hairlineWidth
                                )
                        )

                        Menu {
                            ForEach(MoodboardsHomeSort.allCases, id: \.self) { mode in
                                Button {
                                    moodboardsHomeSort = mode
                                } label: {
                                    if moodboardsHomeSort == mode {
                                        Label(mode.label, systemImage: "checkmark")
                                    } else {
                                        Text(mode.label)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.up.arrow.down")
                                    .font(.system(size: 10.5, weight: .medium))
                                Text(moodboardsHomeSort.label)
                                    .font(CharkleTheme.text(.caption, weight: .medium))
                            }
                        }
                        .menuStyle(.button)
                        .buttonStyle(CharkleButtonStyle(.standard, size: .sm))
                        .menuIndicator(.hidden)
                        .charkleTooltip("排序方式", group: "moodboards-home-header", edge: .bottom)
                    }

                    Button {
                        onImportPureRef()
                    } label: {
                        Label("导入 PureRef", systemImage: "square.grid.2x2")
                    }
                    .buttonStyle(CharkleButtonStyle(.standard, size: .sm))
                    .charkleTooltip("导入 PureRef (.pur)", group: "moodboards-home-header", edge: .bottom)

                    Button {
                        coordinator.guardLeavingActiveMoodboardIfNeeded {
                            Task {
                                if let blank = await moodboards.createBlankBoard(title: "新情绪板") {
                                    coordinator.openMoodboard(blank.id)
                                }
                            }
                        }
                    } label: {
                        Text("空白画布")
                    }
                    .buttonStyle(CharkleButtonStyle(.standard, size: .sm))

                    Button {
                        coordinator.presentMoodboardGenerator(entry: .prompt)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles.rectangle.stack")
                                .font(.system(size: 12.5, weight: .semibold))
                                .symbolVariant(.fill)
                            Text("新建情绪板")
                        }
                    }
                    .buttonStyle(CharkleButtonStyle(.accent, size: .sm))
                }

                if moodboards.boards.isEmpty {
                    VStack(spacing: 14) {
                        CharkleEmptyStateVignette(.emptyMoodboard)
                        Text("暂无情绪板")
                            .font(CharkleTheme.text(.headline, weight: .semibold))
                        HStack(spacing: 10) {
                            Button("空白画布") {
                                coordinator.guardLeavingActiveMoodboardIfNeeded {
                                    Task {
                                        if let blank = await moodboards.createBlankBoard(title: "新情绪板") {
                                            coordinator.openMoodboard(blank.id)
                                        }
                                    }
                                }
                            }
                            .buttonStyle(CharkleButtonStyle(.standard, size: .md))

                            Button("新建情绪板") {
                                coordinator.presentMoodboardGenerator(entry: .prompt)
                            }
                            .buttonStyle(CharkleButtonStyle(.accent, size: .md))
                        }
                        .padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 64)
                } else if displayedBoards.isEmpty {
                    VStack(spacing: 10) {
                        CharkleEmptyStateVignette(.noFilterResults, compact: true)
                        Text("未找到匹配的情绪板")
                            .font(CharkleTheme.text(.body, weight: .medium))
                            .foregroundStyle(.secondary)
                        Button("清除搜索") {
                            moodboardsHomeSearch = ""
                        }
                        .buttonStyle(CharkleButtonStyle(.standard, size: .sm))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 56)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 340), spacing: 16)], spacing: 16) {
                        if moodboardsHomeSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            // Quick Generate Card
                            Button {
                                coordinator.presentMoodboardGenerator(entry: .prompt)
                            } label: {
                                let quickCardShape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous)
                                VStack(spacing: 10) {
                                    Image(systemName: "sparkles.rectangle.stack")
                                        .font(.system(size: 28, weight: .medium))
                                        .symbolVariant(.fill)
                                        .foregroundStyle(activeAccent)
                                    Text("新建情绪板")
                                        .font(CharkleTheme.text(.body, weight: .semibold))
                                }
                                .frame(maxWidth: .infinity, minHeight: 220)
                                .padding(18)
                                .background(
                                    CharkleTheme.surfaceElevated(for: colorScheme),
                                    in: quickCardShape
                                )
                                .overlay(
                                    quickCardShape
                                        .strokeBorder(activeAccent.opacity(0.35), style: StrokeStyle(lineWidth: 1.25, dash: [6, 5]))
                                )
                            }
                            .buttonStyle(CharkleTactileButtonStyle())
                        }

                        ForEach(displayedBoards) { board in
                            moodboardSummaryCard(board)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 30)
            .padding(.bottom, 24)
            .charkleCleanScrollbars(hidden: false)
        }
        .overlay(alignment: .top) {
            CharkleWindowDragArea()
                .frame(height: 24)
        }
        .charkleScrollEdgeSoft(for: .top)
        .background(CharkleTheme.galleryGround(for: colorScheme))
    }

    @ViewBuilder
    private func moodboardCardPreviewCollage(for board: MoodboardSummary) -> some View {
        let previewIDs = Array(board.previewAssetIDs.prefix(4))
        switch previewIDs.count {
        case 0:
            ZStack {
                CharkleTheme.surfaceSubtle(for: colorScheme)
                if board.itemCount > 0 {
                    // Calm note/group miniature silhouette when board has notes/groups without photos
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(charkleHex: "#F7F0E4").opacity(colorScheme == .dark ? 0.24 : 0.92))
                            .frame(width: 68, height: 54)
                            .overlay(
                                VStack(alignment: .leading, spacing: 5) {
                                    Capsule().fill(Color.primary.opacity(0.24)).frame(width: 34, height: 4)
                                    Capsule().fill(Color.primary.opacity(0.14)).frame(width: 48, height: 3.5)
                                    Capsule().fill(Color.primary.opacity(0.10)).frame(width: 28, height: 3.5)
                                }
                                .padding(9),
                                alignment: .topLeading
                            )
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.16), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .frame(width: 68, height: 54)
                            .overlay(
                                Image(systemName: "note.text")
                                    .font(.system(size: 16, weight: .light))
                                    .foregroundStyle(.secondary.opacity(0.55))
                            )
                    }
                } else {
                    Image(systemName: "rectangle.3.group")
                        .font(.system(size: 26, weight: .regular))
                        .foregroundStyle(.secondary.opacity(0.45))
                }
            }
        case 1:
            moodboardCollageTile(assetID: previewIDs[0])
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case 2:
            HStack(spacing: 3) {
                moodboardCollageTile(assetID: previewIDs[0])
                moodboardCollageTile(assetID: previewIDs[1])
            }
        case 3:
            HStack(spacing: 3) {
                moodboardCollageTile(assetID: previewIDs[0])
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 3) {
                    moodboardCollageTile(assetID: previewIDs[1])
                    moodboardCollageTile(assetID: previewIDs[2])
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        default:
            VStack(spacing: 3) {
                HStack(spacing: 3) {
                    moodboardCollageTile(assetID: previewIDs[0])
                    moodboardCollageTile(assetID: previewIDs[1])
                }
                HStack(spacing: 3) {
                    moodboardCollageTile(assetID: previewIDs[2])
                    moodboardCollageTile(assetID: previewIDs[3])
                }
            }
        }
    }

    @ViewBuilder
    private func moodboardCollageTile(assetID: UUID) -> some View {
        if let asset = library.allAssetsByID[assetID] {
            AssetThumbnailSurface(
                asset: asset,
                loader: library.thumbnailLoader,
                tier: .grid520,
                cornerRadius: CharkleTheme.Radius.xs
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        } else {
            CharkleTheme.surfaceSubtle(for: colorScheme)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func handleDropOntoHomeBoardCard(providers: [NSItemProvider], boardID: UUID) -> Bool {
        guard !providers.isEmpty else { return false }
        let dropModifiers = NSEvent.modifierFlags.intersection([.command, .option, .control, .shift])
        let resolveCachedID: (URL) -> UUID? = { url in
            CharkleDragIdentifiers.decodeInternalCacheAssetID(from: url).flatMap { library.allAssetsByID[$0]?.id }
        }
        let syncPayload = CharkleDragPasteboardResolver.resolveSynchronously(
            from: NSPasteboard(name: .drag),
            resolveCachedAssetID: resolveCachedID
        )
        if !syncPayload.folderIDs.isEmpty { return false }
        if !syncPayload.assetIDs.isEmpty {
            let resolved = syncPayload.assetIDs.compactMap { library.allAssetsByID[$0] }
            Task {
                guard await moodboards.addAssetsToSpecificBoard(boardID: boardID, assets: resolved) else {
                    coordinator.showToast("加入情绪板失败：\(moodboards.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                    return
                }
                let title = moodboards.boards.first(where: { $0.id == boardID })?.title ?? "情绪板"
                coordinator.showToast("已加入情绪板「\(title)」(\(resolved.count) 项)", icon: "rectangle.3.group")
            }
            return true
        }
        if !syncPayload.externalFileURLs.isEmpty {
            let override = LocalFileImportCoordinator.modifierOverride(for: dropModifiers)
            handleExternalDropOntoBoard(syncPayload.externalFileURLs.map { .fileURL($0) }, boardID: boardID, override: override)
            return true
        }
        Task {
            if let privatePayload = await CharkleDragPasteboardResolver.resolvePrivateProviders(providers),
               !privatePayload.assetIDs.isEmpty {
                let resolved = privatePayload.assetIDs.compactMap { library.allAssetsByID[$0] }
                guard await moodboards.addAssetsToSpecificBoard(boardID: boardID, assets: resolved) else {
                    coordinator.showToast("加入情绪板失败：\(moodboards.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                    return
                }
                let title = moodboards.boards.first(where: { $0.id == boardID })?.title ?? "情绪板"
                coordinator.showToast("已加入情绪板「\(title)」(\(resolved.count) 项)", icon: "rectangle.3.group")
            }
        }
        return true
    }

    private func moodboardSummaryCard(_ board: MoodboardSummary) -> some View {
        let isActive = coordinator.activeMoodboardID == board.id
        let isDropTargeted = homeDropTargetedBoardID == board.id
        let cardOuterRadius = CharkleTheme.Radius.popoverOuter
        let cardPadding: CGFloat = 10
        let mosaicInnerRadius = CharkleTheme.Radius.concentricInner(outer: cardOuterRadius, padding: cardPadding)
        let cardShape = RoundedRectangle(cornerRadius: cardOuterRadius, style: .continuous)
        let modeLabel: String = switch board.mode {
        case .freeform: "自由画布"
        case .autoEditorial: "自动排版"
        }

        return Button {
            navigate(to: .moodboard(board.id))
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                moodboardCardPreviewCollage(for: board)
                    .frame(height: 132)
                    .clipShape(RoundedRectangle(cornerRadius: mosaicInnerRadius, style: .continuous))

                // Palette Bar
                if !board.paletteHexes.isEmpty {
                    HStack(spacing: 3) {
                        ForEach(board.paletteHexes.prefix(6), id: \.self) { hex in
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous)
                                .fill(Color(charkleHex: hex))
                                .frame(height: 8)
                        }
                    }
                }

                // Meta Row
                HStack(alignment: .firstTextBaseline) {
                    Text(board.title)
                        .font(CharkleTheme.text(.body, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    if isActive {
                        let pos = CharkleTheme.positive(for: colorScheme)
                        Text("活跃板")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                            .foregroundStyle(pos)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(pos.opacity(0.12), in: Capsule(style: .continuous))
                    }
                    if board.pinnedOffline {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(activeAccent)
                            .charkleTooltip("已保留在本地", group: "moodboards-home-cards", edge: .top)
                    }
                }

                HStack(spacing: 8) {
                    Text("\(board.itemCount) 项内容")
                        .font(CharkleTheme.text(.caption))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(modeLabel)
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(board.updatedAt.formatted(date: .abbreviated, time: .omitted))
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(cardPadding)
            .background(CharkleTheme.surfaceElevated(for: colorScheme), in: cardShape)
            .overlay(
                cardShape.strokeBorder(
                    isDropTargeted ? activeAccent : CharkleTheme.hairline(for: colorScheme),
                    lineWidth: isDropTargeted ? 2.0 : (reduceTransparency ? 1.0 : CharkleTheme.hairlineWidth)
                )
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.24 : 0.05), radius: 8, y: 3)
        }
        .buttonStyle(CharkleTactileButtonStyle())
        .onDrop(
            of: [CharkleDragIdentifiers.internalDragUTType, .plainText, .fileURL, .url],
            isTargeted: Binding(
                get: { homeDropTargetedBoardID == board.id },
                set: { targeted in
                    homeDropTargetedBoardID = targeted ? board.id : (homeDropTargetedBoardID == board.id ? nil : homeDropTargetedBoardID)
                }
            )
        ) { providers in
            handleDropOntoHomeBoardCard(providers: providers, boardID: board.id)
        }
        .contextMenu {
            Button {
                navigate(to: .moodboard(board.id))
            } label: {
                Label("打开情绪板", systemImage: "arrow.up.right.square")
            }
            Button {
                renamingHomeBoard = board
                renameHomeBoardDraft = board.title
            } label: {
                Label("重命名…", systemImage: "pencil")
            }
            Button {
                Task {
                    if let copy = await moodboards.duplicateBoard(board.id) {
                        navigate(to: .moodboard(copy.id))
                        coordinator.showToast("已复制「\(copy.title)」", icon: "plus.square.on.square")
                    } else {
                        coordinator.showToast("复制失败：\(moodboards.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                    }
                }
            } label: {
                Label("复制副本", systemImage: "plus.square.on.square")
            }
            Divider()
            Button {
                coordinator.activeMoodboardID = board.id
                coordinator.showToast("已设为活跃情绪板「\(board.title)」", icon: "checkmark.circle.fill")
            } label: {
                Label("设为活跃情绪板", systemImage: isActive ? "checkmark" : "star")
            }
            Button {
                let nextPinned = !board.pinnedOffline
                Task {
                    await moodboards.togglePinnedOffline(id: board.id)
                    coordinator.showToast(
                        nextPinned ? "已保留整板在本地" : "已取消整板本地保留",
                        icon: nextPinned ? "arrow.down.circle.fill" : "icloud"
                    )
                }
            } label: {
                Label("保留本地", systemImage: board.pinnedOffline ? "checkmark" : "arrow.down.circle")
            }
            Divider()
            Button(role: .destructive) {
                pendingDeleteHomeBoard = board
            } label: {
                Label("删除情绪板…", systemImage: "trash")
            }
        }
    }

    // MARK: - 3. Dual-Mode Moodboard Studio Stage

    @ViewBuilder
    private var moodboardStudioStage: some View {
        if let board = moodboards.activeBoard {
            MoodboardCanvasView(
                document: board,
                assetsByID: library.allAssetsByID,
                loader: library.thumbnailLoader,
                swappingNodeID: moodboards.swappingNodeID,
                canUndo: moodboards.canUndo,
                canRedo: moodboards.canRedo,
                isOverlayPresented: isMainWorkspaceOverlayPresented,
                showsSaveStatusBanner: moodboards.showsPersistentUnsavedIndicator,
                pasteAndMoveRequest: moodboardPasteAndMoveRequest,
                insertedSelectionRequest: moodboards.lastInsertedSelection,
                heroNamespace: heroNamespace,
                callbacks: MoodboardCanvasCallbacks(
                    onCommitDocument: { nextDoc in
                        moodboards.commitMutation(nextDoc)
                    },
                    onCommitAction: { nextDoc, actionName, coalescingKey in
                        moodboards.commitMutation(nextDoc, actionName: actionName, coalescingKey: coalescingKey)
                    },
                    onCancelEmptyNodeCreation: { cleanedDoc, expectedActionName in
                        moodboards.cancelEmptyNodeCreation(cleanedDoc, expectedActionName: expectedActionName)
                    },
                    onPersistViewport: { center, zoom in
                        moodboards.persistViewportQuietly(center: center, zoom: zoom)
                    },
                    onUndo: { moodboards.undo() },
                    onRedo: { moodboards.redo() },
                    onSelectionChanged: { ids in
                        moodboards.selectedCanvasNodeIDs = ids
                    },
                    onShowNotice: { message, icon in
                        coordinator.showToast(message, icon: icon ?? "info.circle")
                    },
                    onBoardContentChanged: {
                        Task { await moodboards.syncBoardPalette() }
                    },
                    onSelectSwapTarget: { nodeID in
                        if nodeID != nil && !coordinator.isInspectorVisible {
                            coordinator.isInspectorVisible = true
                        }
                        Task { await moodboards.selectSwapTarget(nodeID) }
                    },
                    onOpenQuickLook: { asset in openMoodboardQuickLook(asset, board: board) },
                    onDoubleClickAsset: { asset in
                        Task {
                            await library.activateAssetFromDoubleClick(asset) { openMoodboardQuickLook($0, board: board) }
                        }
                    },
                    onRevealInLibrary: { assetID in
                        revealAssetInLibrary(assetID)
                    },
                    onRevealInFinder: { assetID in
                        Task {
                            let ok = await library.revealInFinder(assetID: assetID)
                            if !ok {
                                coordinator.showToast("无法定位该素材的本地文件", icon: "exclamationmark.triangle", tone: .warning)
                            }
                        }
                    },
                    onOpenWithDefaultApp: { ids in Task { await library.openWithDefaultApp(ids) } },
                    onCopyAssets: { ids in
                        Task {
                            await library.copyAssetsWithFeedback(ids)
                        }
                    },
                    onCopyAssetsWithFragment: { ids, fragmentData in
                        let extras: [(NSPasteboard.PasteboardType, Data)] = fragmentData.map {
                            [(NSPasteboard.PasteboardType(BoardFragment.pasteboardTypeIdentifier), $0)]
                        } ?? []
                        Task {
                            await library.copyAssetsWithFeedback(ids, extraPayloads: extras)
                        }
                    },
                    onCutAssets: { ids in
                        Task {
                            let count = await library.cutAssets(ids)
                            guard count > 0 else { return }
                            coordinator.showToast("已剪切 \(count) 项素材，可按 ⌘V 粘贴到其他情绪板或文件夹", icon: "scissors")
                        }
                    },
                    onCutAssetsWithFragment: { ids, fragmentData in
                        let extras: [(NSPasteboard.PasteboardType, Data)] = fragmentData.map {
                            [(NSPasteboard.PasteboardType(BoardFragment.pasteboardTypeIdentifier), $0)]
                        } ?? []
                        Task {
                            let count = await library.cutAssets(ids, extraPayloads: extras)
                            guard count > 0 else { return }
                            coordinator.showToast("已剪切 \(count) 项素材，可按 ⌘V 粘贴到其他情绪板或文件夹", icon: "scissors")
                        }
                    },
                    onPasteIntoBoard: { dropPoint, importOverride in
                        let targetBoardID = board.id
                        let internalPaste = library.internalPasteboardAssets()
                        let inputs = internalPaste == nil ? ClipboardCollector.extractInputs(from: .general) : []
                        Task {
                            if let internalPaste {
                                let resolved = internalPaste.ids.compactMap { library.allAssetsByID[$0] }
                                guard !resolved.isEmpty else { return }
                                guard await placeAssetsOnBoard(resolved, boardID: targetBoardID, at: dropPoint) else {
                                    // Keep the cut marks so the user can retry the paste without losing the selection.
                                    coordinator.showToast("加入情绪板失败：\(moodboards.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                    return
                                }
                                if internalPaste.isCut {
                                    library.clearCutSelection()
                                }
                                coordinator.showToast("已粘贴 \(resolved.count) 项素材到情绪板", icon: "doc.on.clipboard")
                            } else {
                                guard !inputs.isEmpty else {
                                    coordinator.showToast("剪贴板中没有可粘贴的图片或文件", icon: "doc.on.clipboard", tone: .warning)
                                    return
                                }
                                guard let plan = await LocalFileImportCoordinator.prepare(
                                    inputs, surface: .mainWindow, override: importOverride,
                                    coordinator: coordinator, library: library
                                ) else { return }
                                let created = await library.ingest(plan.inputs, targetFolderID: nil, targetBoardID: nil)
                                guard !created.isEmpty else {
                                    coordinator.showToast(library.lastError ?? "粘贴导入失败", icon: "exclamationmark.triangle", tone: .warning)
                                    return
                                }
                                guard await placeAssetsOnBoard(created, boardID: targetBoardID, at: dropPoint) else {
                                    coordinator.showToast("已导入 \(created.count) 项到收件箱，但加入情绪板失败：\(moodboards.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                    return
                                }
                                let importedSummary = "已粘贴导入并加入情绪板 (\(created.count) 项)"
                                if plan.mode == .copy {
                                    coordinator.showToast(importedSummary, icon: "doc.on.clipboard", tone: .success)
                                }
                                await LocalFileImportCoordinator.finish(
                                    plan,
                                    created: created,
                                    coordinator: coordinator,
                                    importedSummary: importedSummary,
                                    successIcon: "doc.on.clipboard"
                                )
                            }
                        }
                    },
                    onDropExternalInputs: { inputs, dropPoint, dropModifiers in
                        // Single Source of Truth: new files go into /Charkle/Inbox/ (folderID = nil) and place at dropPoint
                        let targetBoardID = board.id
                        let normalizedInputs = Self.normalizeDroppedCaptureInputs(inputs)
                        let override = LocalFileImportCoordinator.modifierOverride(for: dropModifiers)
                        Task {
                            guard let plan = await LocalFileImportCoordinator.prepare(
                                normalizedInputs, surface: .mainWindow, override: override, coordinator: coordinator, library: library
                            ) else { return }
                            let created = await library.ingest(plan.inputs, targetFolderID: nil, targetBoardID: nil)
                            guard !created.isEmpty else {
                                coordinator.showToast(library.lastError ?? "拖入素材导入失败", icon: "exclamationmark.triangle", tone: .warning)
                                return
                            }
                            guard await placeAssetsOnBoard(created, boardID: targetBoardID, at: dropPoint) else {
                                coordinator.showToast("已导入 \(created.count) 项到收件箱，但放置到画布失败：\(moodboards.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                return
                            }
                            let importedSummary = "已入收件箱并放置在画布 (\(created.count) 项)"
                            if plan.mode == .copy {
                                coordinator.showToast(importedSummary, icon: "arrow.down.circle.fill", tone: .success)
                            }
                            await LocalFileImportCoordinator.finish(
                                plan,
                                created: created,
                                coordinator: coordinator,
                                importedSummary: importedSummary
                            )
                        }
                    },
                    onDropLibraryAssetIDs: { ids, dropPoint in
                        let resolved = ids.compactMap { library.allAssetsByID[$0] }
                        Task {
                            guard await moodboards.appendAssetsAndPersist(resolved, at: dropPoint) else {
                                coordinator.showToast("加入情绪板失败：\(moodboards.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                return
                            }
                            coordinator.showToast("已将 \(resolved.count) 项加入画布", icon: "plus.circle.fill")
                        }
                    },
                    onCopyColorHex: { copyColorHex($0) },
                    onSearchByColorHex: { hex in
                        filterLibraryByColorFromCurrentContext(hex)
                    },
                    onCopyExportedImage: { options in
                        copyCurrentBoardImage(options: options)
                    },
                    onSaveExportedImage: { format, options in
                        saveCurrentBoardImage(format: format, options: options)
                    },
                    onExportFigmaBundle: { options in
                        exportCurrentBoardToFigmaBundle(options: options)
                    },
                    onExportPureRef: {
                        exportCurrentBoardToPureRef(openInPureRef: false)
                    },
                    onOpenInPureRef: {
                        exportCurrentBoardToPureRef(openInPureRef: true)
                    },
                    onOpenFigmaPluginGuide: {
                        withAnimation(CharkleMotion.accessible(CharkleMotion.enterMd, reduced: reduceMotion)) {
                            coordinator.openSettings(tab: .extensions)
                        }
                    },
                    onSmartFocusNode: { nodeID, assetID, query in
                        let label = query.map { "正在定位「\($0)」…" } ?? "正在识别画面主体…"
                        coordinator.showToast(label, icon: "viewfinder")
                        Task {
                            switch await moodboards.smartFocusNode(nodeID: nodeID, assetID: assetID, query: query) {
                            case .success(let res):
                                coordinator.showToast(
                                    res.summary,
                                    icon: res.found ? "viewfinder" : "questionmark.circle",
                                    tone: res.found ? .neutral : .warning
                                )
                            case .failure(let error):
                                coordinator.showToast(error.localizedDescription, icon: "exclamationmark.triangle", tone: .warning)
                            }
                        }
                    },
                    onVisualMatchCropNode: { nodeID, targetAssetID, referenceAssetID in
                        coordinator.showToast("正在按参考图定位匹配局部…", icon: "photo.on.rectangle.angled")
                        Task {
                            switch await moodboards.visualMatchCropNode(
                                nodeID: nodeID,
                                targetAssetID: targetAssetID,
                                referenceAssetID: referenceAssetID
                            ) {
                            case .success(let res):
                                coordinator.showToast(
                                    res.summary,
                                    icon: res.found ? "photo.on.rectangle.angled" : "questionmark.circle",
                                    tone: res.found ? .neutral : .warning
                                )
                            case .failure(let error):
                                coordinator.showToast(error.localizedDescription, icon: "exclamationmark.triangle", tone: .warning)
                            }
                        }
                    },
                    onCleanCropNode: { nodeID, assetID in
                        coordinator.showToast("正在检测噪边与核心画面…", icon: "crop")
                        Task {
                            switch await moodboards.cleanCropNode(nodeID: nodeID, assetID: assetID) {
                            case .success(let res):
                                coordinator.showToast(res.summary, icon: res.hasNoise ? "crop" : "checkmark.circle")
                            case .failure(let error):
                                coordinator.showToast(error.localizedDescription, icon: "exclamationmark.triangle", tone: .warning)
                            }
                        }
                    },
                    onPinpointAnnotateNode: { nodeID, assetID, targetQuery, noteText in
                        coordinator.showToast("正在定位「\(targetQuery)」并生成指向批注…", icon: "scope")
                        Task {
                            let res = await moodboards.pinpointAnnotateNode(
                                nodeID: nodeID,
                                assetID: assetID,
                                targetQuery: targetQuery,
                                noteText: noteText,
                                assetsByID: library.allAssetsByID
                            )
                            switch res {
                            case .success(let region):
                                coordinator.showToast(
                                    region.found ? "已添加指向批注：\(region.summary)" : region.summary,
                                    icon: region.found ? "scope" : "questionmark.circle",
                                    tone: region.found ? .neutral : .warning
                                )
                            case .failure(let error):
                                coordinator.showToast(error.localizedDescription, icon: "exclamationmark.triangle", tone: .warning)
                            }
                        }
                    }
                )
            )
            .overlay(alignment: .topLeading) {
                if !isSidebarVisible {
                    Button {
                        withAnimation(CharkleMotion.accessible(CharkleMotion.drawerEase, reduced: reduceMotion)) {
                            isSidebarVisible = true
                        }
                    } label: {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                            .frame(width: 34, height: 34)
                            .charkleLiquidGlass(.regular, in: Circle(), interactive: true)
                    }
                    .buttonStyle(CharkleTactileButtonStyle())
                    .accessibilityLabel("显示边栏")
                    .charkleTooltip("显示边栏", shortcut: "⌥⌘S", group: "topbar-actions", edge: .bottom)
                    .padding(.top, 10)
                    .padding(.leading, 82)
                }
            }
            .overlay(alignment: .topTrailing) {
                CharkleGlassContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        MoodboardUnsavedStatusPill(moodboards: moodboards)

                        Button {
                            coordinator.isInspectorVisible.toggle()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "sidebar.right")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .symbolVariant(coordinator.isInspectorVisible ? .fill : .none)
                                    .foregroundStyle(coordinator.isInspectorVisible ? activeAccent : CharkleTheme.secondaryInk(for: colorScheme))
                                if galleryViewportWidth >= 520 {
                                    Text(coordinator.isInspectorVisible ? "收起面板" : "画板面板")
                                        .font(CharkleTheme.text(.caption, weight: .medium))
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, galleryViewportWidth >= 520 ? 10 : 8)
                            .frame(height: 34)
                            .charkleLiquidGlass(.regular, in: Capsule(style: .continuous), interactive: true)
                        }
                        .buttonStyle(CharkleTactileButtonStyle())
                        .charkleTooltip(
                            coordinator.isInspectorVisible ? "收起面板" : "画板面板",
                            shortcut: "⌥⌘I",
                            group: "topbar-actions",
                            edge: .bottom
                        )
                    }
                }
                .padding(.top, 10)
                .padding(.trailing, 14)
            }
        } else {
            CharkleBoardLoadingSkeleton()
        }
    }

    // MARK: - Actions & Navigation

    private func navigate(to destination: SidebarDestination) {
        let isLeavingCurrentBoard: Bool = {
            guard let activeID = moodboards.activeBoard?.id else { return false }
            if case .moodboard(let destID) = destination, destID == activeID {
                return false
            }
            return true
        }()
        if isLeavingCurrentBoard {
            coordinator.guardLeavingActiveMoodboardIfNeeded {
                performNavigate(to: destination)
            }
        } else {
            performNavigate(to: destination)
        }
    }

    private func performNavigate(to destination: SidebarDestination) {
        let wasSame = coordinator.selectedDestination == destination
        coordinator.selectedDestination = destination
        switch destination {
        case .moodboard(let id):
            coordinator.activeMoodboardID = id
            // `.onChange(of: coordinator.selectedDestination)` triggers `openBoard(id:)` whenever
            // the destination changes; only trigger directly when re-selecting an unloaded board.
            if wasSame && moodboards.activeBoard?.id != id {
                Task { await moodboards.openBoard(id: id) }
            }
        case .moodboardsHome:
            Task { await moodboards.refreshBoards() }
        case .pinterest:
            Task { await pinterestController.bootstrap(engine: library.engine) }
        default:
            coordinator.applySavedLayoutMode(for: destination)
            searchDebounceTask?.cancel()
            if !library.filter.searchQuery.isEmpty {
                library.filter.searchQuery = ""
            }
            if !searchDraft.isEmpty {
                searchDraft = ""
            }
            Task { await library.applyDestination(destination) }
        }
    }

    private func toggleRecentFolder() {
        let validIDs = Set(library.folders.map(\.id))
        guard let targetID = coordinator.nextRecentFolderTarget(validFolderIDs: validIDs),
              let targetFolder = library.folder(byID: targetID) else {
            coordinator.showToast("打开过至少两个文件夹后，可用 ⌃Tab 快速来回切换", icon: "folder")
            return
        }
        coordinator.guardLeavingActiveMoodboardIfNeeded {
            coordinator.dismissCollapsedFolderPeekImmediately()
            withAnimation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion)) {
                performNavigate(to: .folder(targetID))
            }
            coordinator.showToast("已切换到「\(targetFolder.name)」", icon: "folder")
        }
    }

    /// Jumps from a Moodboard asset node straight to that asset's actual location in the Library
    /// (folder / inbox / trash), clears blocking search/visual filters if needed, selects & scrolls
    /// directly to the exact card with a spotlight pulse, and offers a 1-click "返回情绪板" toast CTA.
    private func revealAssetInLibrary(_ assetID: UUID) {
        guard let asset = library.allAssetsByID[assetID] else {
            coordinator.showToast("该素材已不在素材库中", icon: "exclamationmark.triangle", tone: .warning)
            return
        }

        coordinator.guardLeavingActiveMoodboardIfNeeded {
            performRevealAssetInLibrary(asset)
        }
    }

    private func filterLibraryByColorFromCurrentContext(_ hex: String) {
        let sourceBoard = coordinator.isViewingMoodboard ? moodboards.activeBoard : nil
        coordinator.guardLeavingActiveMoodboardIfNeeded {
            Task {
                coordinator.selectedDestination = .allItems
                await library.applyDestination(.allItems)
                await library.filterByColorHex(hex)
                coordinator.isVisualFilterBarPresented = true
                if let sourceBoard {
                    let boardID = sourceBoard.id
                    let boardTitle = sourceBoard.title.isEmpty ? "情绪板" : sourceBoard.title
                    coordinator.showToast(
                        "已按 \(hex.uppercased()) 筛选素材",
                        icon: "line.3.horizontal.decrease.circle",
                        duration: 6.5,
                        actionTitle: "返回「\(boardTitle)」",
                        onAction: {
                            guard moodboards.boards.contains(where: { $0.id == boardID }) else {
                                coordinator.showToast("该情绪板已被删除", icon: "info.circle")
                                return
                            }
                            navigate(to: .moodboard(boardID))
                        }
                    )
                }
            }
        }
    }

    private func performRevealAssetInLibrary(_ asset: AssetRecord) {
        let assetID = asset.id
        let sourceBoardID = moodboards.activeBoard?.id
        let sourceBoardTitle = moodboards.activeBoard?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        coordinator.closeQuickLook()

        let targetDestination: SidebarDestination
        var resolvedLabel: String
        if asset.isTrashed {
            targetDestination = .trash
            resolvedLabel = "废纸篓"
        } else if let folderID = asset.folderID,
                  library.folders.contains(where: { $0.id == folderID }) {
            targetDestination = .folder(folderID)
            resolvedLabel = library.folderDisplayPath(for: folderID)
        } else if asset.folderID == nil {
            targetDestination = .inbox
            resolvedLabel = "收件箱"
        } else {
            targetDestination = .allItems
            resolvedLabel = "全部素材"
        }

        coordinator.selectedDestination = targetDestination
        coordinator.applySavedLayoutMode(for: targetDestination)

        Task {
            await library.applyDestination(targetDestination)
            let visibleID = asset.isTrashed ? assetID : library.primaryVersionAssetID(for: assetID)

            if !library.assets.contains(where: { $0.id == visibleID }) {
                searchDraft = ""
                library.filter.searchQuery = ""
                library.filter.kinds.removeAll()
                library.filter.selectedColorHex = nil
                library.filter.shape = nil
                library.filter.minRating = 0
                library.filter.onlyPinnedOffline = false
                if library.semanticSearchReport != nil || library.isRunningSemanticSearch {
                    await library.clearSemanticSearch()
                }
                await library.applyDestination(targetDestination)
            }

            if !library.assets.contains(where: { $0.id == visibleID }), targetDestination != .allItems {
                coordinator.selectedDestination = .allItems
                coordinator.applySavedLayoutMode(for: .allItems)
                resolvedLabel = "全部素材"
                await library.applyDestination(.allItems)
            }

            library.selectedAssetIDs = [visibleID]
            coordinator.requestRevealAssetInGallery(visibleID)

            if let sourceBoardID {
                let boardLabel = sourceBoardTitle.isEmpty ? "情绪板" : sourceBoardTitle
                coordinator.showToast(
                    "已定位到「\(resolvedLabel)」",
                    icon: "scope",
                    duration: 6.5,
                    actionTitle: "返回「\(boardLabel)」",
                    onAction: {
                        guard moodboards.boards.contains(where: { $0.id == sourceBoardID }) else {
                            coordinator.showToast("该情绪板已被删除", icon: "info.circle")
                            return
                        }
                        navigate(to: .moodboard(sourceBoardID))
                    }
                )
            } else {
                coordinator.showToast("已定位到「\(resolvedLabel)」", icon: "scope")
            }
        }
    }

    private func isEditingText(in window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        return responder is NSTextView || responder is NSTextField || responder is NSText
    }

    private func isComposingIME(in window: NSWindow?) -> Bool {
        guard let textInput = window?.firstResponder as? any NSTextInputClient else { return false }
        return textInput.hasMarkedText()
    }

    private func resignTextFocusIfNeeded() {
        if let keyWindow = NSApp.keyWindow, isEditingText(in: keyWindow) {
            keyWindow.makeFirstResponder(nil)
        }
    }

    /// Top-priority window-level keyboard coordinator for Overlay `Esc`, Filmstrip/Ring `⌘V`,
    /// and Quick Look `Space` open/close across all views.
    /// Runs before nested stage monitors (Moodboard, Filmstrip, Masonry, AVPlayerView) and ignores Caps Lock / Fn flags.
    private func handleMainWindowKeyDown(_ event: NSEvent, in hostWindow: NSWindow) -> NSEvent? {
        guard hostWindow.attachedSheet == nil, NSApp.modalWindow == nil else { return event }

        let primaryModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // 0. Top-down Escape dismissal for ZStack overlays (works even when no SwiftUI descendant has focus)
        if event.keyCode == 53, primaryModifiers.isEmpty, event.window === hostWindow, !isComposingIME(in: hostWindow) {
            if coordinator.pendingMoodboardLeavePrompt != nil {
                if event.isARepeat { return nil }
                coordinator.moodboardLeaveGuard?.stayOnBoardFromPrompt()
                return nil
            }
            if coordinator.isOnboardingPresented {
                if event.isARepeat { return nil }
                resignTextFocusIfNeeded()
                coordinator.showToast("已跳过首次引导，可在「设置 → 通用」重新查看", icon: "forward.end.fill")
                withAnimation(CharkleMotion.accessible(CharkleMotion.enterLg, reduced: reduceMotion)) {
                    coordinator.completeOnboarding()
                }
                return nil
            }
            if coordinator.isSettingsPresented {
                if event.isARepeat { return nil }
                resignTextFocusIfNeeded()
                withAnimation(CharkleMotion.enterExit(false, enter: CharkleMotion.enterMd, exit: CharkleMotion.exitMd, reduced: reduceMotion)) {
                    coordinator.closeSettings()
                }
                return nil
            }
            if coordinator.isJumpAnywherePresented {
                if event.isARepeat { return nil }
                resignTextFocusIfNeeded()
                coordinator.isJumpAnywherePresented = false
                return nil
            }
            if coordinator.isSmartDeduplicationPresented && coordinator.quickLookAssetID == nil {
                if event.isARepeat { return nil }
                resignTextFocusIfNeeded()
                withAnimation(CharkleMotion.enterExit(false, enter: CharkleMotion.enterMd, exit: CharkleMotion.exitMd, reduced: reduceMotion)) {
                    coordinator.closeSmartDeduplication()
                }
                return nil
            }
            if coordinator.selectedDestination == .pinterest, pinterestController.activeDetailPin != nil {
                if event.isARepeat { return nil }
                if coordinator.isPinterestDetailImageExpanded {
                    withAnimation(CharkleMotion.accessible(CharkleMotion.exitSm, reduced: reduceMotion)) {
                        coordinator.isPinterestDetailImageExpanded = false
                    }
                    return nil
                }
                withAnimation(CharkleMotion.accessible(CharkleMotion.exitSm, reduced: reduceMotion)) {
                    pinterestController.closePinDetail()
                }
                return nil
            }
        }

        let isInGalleryStage = !coordinator.isViewingMoodboard
            && coordinator.selectedDestination != .moodboardsHome
            && coordinator.selectedDestination != .pinterest

        // Ctrl+Tab: toggle back and forth between the two most recently opened folders
        if event.keyCode == 48,
           primaryModifiers == [.control],
           event.window === hostWindow,
           !coordinator.isModalOverlayPresented,
           !showInboxBatchTriageSheet,
           !isEditingText(in: hostWindow),
           !isComposingIME(in: hostWindow) {
            if !event.isARepeat {
                toggleRecentFolder()
            }
            return nil
        }

        // Inbox 1-9 rapid folder triage handled at window level so AppKit firstResponders
        // (VirtualizedMasonryView, RingGalleryMTKView) never swallow digit shortcuts.
        if primaryModifiers.isEmpty,
           event.window === hostWindow,
           coordinator.selectedDestination == .inbox,
           let chars = event.charactersIgnoringModifiers,
           chars.count == 1,
           let digit = Int(chars),
           (1...9).contains(digit),
           !isComposingIME(in: hostWindow) {
            if !event.isARepeat, triggerInboxQuickTriage(digit: digit, in: hostWindow) {
                return nil
            }
        }

        // Gallery layout shortcuts 1-5 (unmodified when not in Inbox triage / text editing, or ⌘1-⌘5 anywhere in gallery)
        if (primaryModifiers.isEmpty || primaryModifiers == [.command]),
           event.window === hostWindow,
           isInGalleryStage,
           !coordinator.isModalOverlayPresented,
           !showInboxBatchTriageSheet,
           !isEditingText(in: hostWindow),
           !isComposingIME(in: hostWindow),
           let chars = event.charactersIgnoringModifiers,
           chars.count == 1,
           let digit = Int(chars),
           (1...GalleryLayoutMode.allCases.count).contains(digit) {
            // In Inbox, unmodified 1-9 belong to folder triage when folders exist; ⌘1-⌘5 always switches layout
            let yieldsToInboxTriage = primaryModifiers.isEmpty
                && coordinator.selectedDestination == .inbox
                && !library.folders.isEmpty
            if !yieldsToInboxTriage {
                if !event.isARepeat {
                    let targetMode = GalleryLayoutMode.allCases[digit - 1]
                    withAnimation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion)) {
                        coordinator.selectGalleryLayoutModeForCurrentDestination(targetMode)
                    }
                }
                return nil
            }
        }

        if (primaryModifiers == [.command, .option] || primaryModifiers == [.command, .option, .control]),
           event.charactersIgnoringModifiers?.lowercased() == "v",
           event.window === hostWindow, canPasteAndMove {
            if (isEditingText(in: hostWindow) || isComposingIME(in: hostWindow)),
               let responder = hostWindow.firstResponder {
                // Give the editor first access before AppKit can dispatch the app menu shortcut.
                if !responder.performKeyEquivalent(with: event) { responder.keyDown(with: event) }
            } else if !event.isARepeat {
                if primaryModifiers == [.command, .option, .control] {
                    pasteAndLink()
                } else {
                    pasteAndMove()
                }
            }
            return nil
        }

        // Support ⌘V paste in Gallery Filmstrip & 3D Ring Gallery (Masonry & Moodboard handle ⌘V directly)
        if primaryModifiers == [.command],
           event.charactersIgnoringModifiers?.lowercased() == "v",
           event.window === hostWindow,
           isInGalleryStage,
           (coordinator.galleryLayoutMode == .galleryFilmstrip || coordinator.galleryLayoutMode == .ringGallery),
           !coordinator.isModalOverlayPresented,
           !showInboxBatchTriageSheet,
           !isEditingText(in: hostWindow) {
            if !event.isARepeat {
                pasteIntoCurrentGalleryFolder()
            }
            return nil
        }

        // Window-wide Delete (51), Forward Delete (117), and ⌘Delete (⌘⌫) across Quick Look and Gallery
        if (event.keyCode == 51 || event.keyCode == 117),
           (primaryModifiers.isEmpty || primaryModifiers == [.command]) {
            guard !coordinator.isOnboardingPresented,
                  !coordinator.isSettingsPresented,
                  !coordinator.isJumpAnywherePresented,
                  !coordinator.isMoodboardGeneratorPresented,
                  !coordinator.isSmartFolderEditorPresented,
                  !showInboxBatchTriageSheet,
                  pendingPermanentDeleteIDs.isEmpty else {
                return event
            }

            if coordinator.quickLookAssetID != nil {
                guard !coordinator.isSmartDeduplicationPresented,
                      !isEditingText(in: event.window),
                      !isEditingText(in: hostWindow),
                      !isComposingIME(in: event.window),
                      !isComposingIME(in: hostWindow),
                      let qlID = coordinator.quickLookAssetID,
                      let asset = library.allAssetsByID[qlID] ?? library.assets.first(where: { $0.id == qlID }),
                      !asset.isTrashed else {
                    return event
                }
                if event.isARepeat { return nil }
                trashQuickLookAssetWithUndo(asset)
                return nil
            }

            guard event.window === hostWindow,
                  isInGalleryStage,
                  !coordinator.isModalOverlayPresented,
                  !showInboxBatchTriageSheet,
                  !showBatchTagPopover,
                  !showCreateSubfolderPopover,
                  pendingPermanentDeleteIDs.isEmpty,
                  !isEditingText(in: hostWindow),
                  !isComposingIME(in: hostWindow) else {
                return event
            }

            let targetIDs = orderedTargetAssetIDs(from: library.selectedAssetIDs)
            guard !targetIDs.isEmpty else { return event }
            if event.isARepeat { return nil }

            let targetRecords = targetIDs.compactMap { library.allAssetsByID[$0] }
            if coordinator.selectedDestination == .trash
                || (!targetRecords.isEmpty && targetRecords.allSatisfy(\.isTrashed)) {
                pendingPermanentDeleteIDs = targetIDs
                return nil
            }

            let nextAdjacentID = MasonryLayoutEngine.nextFocusAssetIDAfterDeleting(
                deletedIDs: Set(targetIDs),
                in: library.assets.map(\.id)
            )
            trashGalleryAssetsWithUndo(targetIDs, nextFocusSelectionID: nextAdjacentID)
            return nil
        }

        guard event.keyCode == 49, primaryModifiers.isEmpty else { return event }

        // Never let Space interact with underlying Quick Look or gallery while higher-z overlays are open.
        guard !coordinator.isOnboardingPresented,
              !coordinator.isSettingsPresented,
              !coordinator.isJumpAnywherePresented,
              !coordinator.isMoodboardGeneratorPresented,
              !coordinator.isSmartFolderEditorPresented,
              !showInboxBatchTriageSheet else {
            return event
        }

        // 1. Quick Look is OPEN -> Space requests QuickLookOverlayView.performDismiss() so connected
        //    fly-back motion and delete-popconfirm guards stay intact (even when launched atop Smart Deduplication).
        if coordinator.quickLookAssetID != nil {
            if isEditingText(in: event.window) || isEditingText(in: hostWindow) {
                return event
            }
            if event.isARepeat { return nil }
            coordinator.requestQuickLookDismiss()
            return nil
        }

        // Block Spacebar gallery preview while Smart Deduplication studio covers the gallery.
        guard !coordinator.isSmartDeduplicationPresented else {
            return event
        }

        // 2. Quick Look is CLOSED -> Only handle events targeted directly at the main window (never popovers/panels)
        guard event.window === hostWindow else { return event }
        guard !isEditingText(in: hostWindow) else { return event }

        // Moodboard Canvas owns Space (Hold = Hand Pan, Quick Tap = Quick Look selected node);
        // Moodboards Home is not a gallery asset list.
        if !isInGalleryStage {
            return event
        }

        if event.isARepeat { return nil }

        // Gallery Filmstrip & Ring Gallery: always preview the focused stage asset first
        if coordinator.galleryLayoutMode == .galleryFilmstrip || coordinator.galleryLayoutMode == .ringGallery {
            let target = coordinator.focusedStageAssetID.flatMap { focusedID in
                library.assets.first(where: { $0.id == focusedID })
            }
                ?? library.assets.first(where: { library.selectedAssetIDs.contains($0.id) })
                ?? library.assets.first
            if let asset = target {
                openQuickLook(asset)
                return nil
            }
            return event
        }

        // Vertical Masonry / Horizontal Justified: open Quick Look for selected asset regardless of focus pane
        if !library.selectedAssetIDs.isEmpty {
            let target = library.assets.first(where: { library.selectedAssetIDs.contains($0.id) })
                ?? library.selectedAssetIDs.first.flatMap { library.allAssetsByID[$0] }
            if let asset = target {
                openQuickLook(asset)
                return nil
            }
        }
        return event
    }

    private func orderedTargetAssetIDs(from rawIDs: Set<UUID>) -> [UUID] {
        guard !rawIDs.isEmpty else { return [] }
        let ordered = library.assets.compactMap { rawIDs.contains($0.id) ? $0.id : nil }
        if ordered.count == rawIDs.count {
            return ordered
        }
        let orderedSet = Set(ordered)
        return ordered + rawIDs.filter { !orderedSet.contains($0) }
    }

    private func trashGalleryAssetsWithUndo(
        _ targetIDs: [UUID],
        nextFocusSelectionID: UUID? = nil,
        selectNextWhenUnselected: Bool = false
    ) {
        guard !targetIDs.isEmpty else { return }
        let hadDeletedSelection = !library.selectedAssetIDs.isDisjoint(with: targetIDs)
        Task {
            await library.trashAssets(targetIDs)
            if (hadDeletedSelection || selectNextWhenUnselected),
               library.selectedAssetIDs.isEmpty,
               let nextID = nextFocusSelectionID,
               library.assets.contains(where: { $0.id == nextID }) {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    library.selectedAssetIDs = [nextID]
                    coordinator.focusedStageAssetID = nextID
                }
            }
            coordinator.showToast(
                "已移至废纸篓 (\(targetIDs.count) 项)",
                icon: "trash",
                actionTitle: "撤销",
                onAction: {
                    Task {
                        await library.restoreAssets(targetIDs)
                        coordinator.showToast(
                            targetIDs.count == 1 ? "已放回原处" : "已放回原处 (\(targetIDs.count) 项)",
                            icon: "arrow.uturn.backward",
                            tone: .success
                        )
                    }
                }
            )
        }
    }

    private func trashQuickLookAssetWithUndo(_ asset: AssetRecord) {
        let id = asset.id
        let playlist = coordinator.quickLookPlaylist
        let remainingPlaylist = playlist.filter { $0 != id }
        let nextGalleryFocusID = MasonryLayoutEngine.nextFocusAssetIDAfterDeleting(
            deletedIDs: [id],
            in: library.assets.map(\.id)
        )

        if playlist.count > 1,
           let nextQLID = MasonryLayoutEngine.nextFocusAssetIDAfterDeleting(deletedIDs: [id], in: playlist),
           !remainingPlaylist.isEmpty {
            coordinator.openQuickLook(assetID: nextQLID, playlist: remainingPlaylist)
            library.selectedAssetIDs = [nextQLID]
            coordinator.focusedStageAssetID = nextQLID
        } else {
            withAnimation(CharkleMotion.accessible(CharkleMotion.exitSm, reduced: reduceMotion)) {
                coordinator.closeQuickLook()
            }
        }

        Task {
            await library.trashAssets([id])
            if coordinator.quickLookAssetID == nil,
               library.selectedAssetIDs.isEmpty,
               let nextFocusID = nextGalleryFocusID,
               library.assets.contains(where: { $0.id == nextFocusID }) {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    library.selectedAssetIDs = [nextFocusID]
                    coordinator.focusedStageAssetID = nextFocusID
                }
            }
            coordinator.showToast(
                "已移至废纸篓",
                icon: "trash",
                actionTitle: "撤销",
                onAction: {
                    Task {
                        await library.restoreAssets([id])
                        coordinator.showToast("已放回原处", icon: "arrow.uturn.backward", tone: .success)
                    }
                }
            )
        }
    }

    private func triggerInboxQuickTriage(digit: Int, in window: NSWindow?) -> Bool {
        let orderedFolders = library.flattenedFolderHierarchy.map(\.folder)
        guard coordinator.selectedDestination == .inbox,
              !coordinator.isModalOverlayPresented,
              !showInboxBatchTriageSheet,
              !showBatchTagPopover,
              !showCreateSubfolderPopover,
              !isEditingText(in: window),
              digit >= 1, digit <= orderedFolders.count else {
            return false
        }
        let targetFolder = orderedFolders[digit - 1]
        let targetIDs: [UUID] = if !library.selectedAssetIDs.isEmpty {
            Array(library.selectedAssetIDs)
        } else if let first = library.assets.first {
            [first.id]
        } else {
            []
        }
        guard !targetIDs.isEmpty else { return false }
        Task {
            guard await library.moveAssets(targetIDs, toFolderID: targetFolder.id) else {
                coordinator.showToast("移动失败：\(library.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                return
            }
            coordinator.showToast("已快捷键归档至「\(library.folderDisplayPath(for: targetFolder.id))」", icon: "folder.fill")
        }
        return true
    }

    private var canPasteAndMove: Bool {
        !isMainWorkspaceOverlayPresented
            && coordinator.selectedDestination != .moodboardsHome
            && coordinator.selectedDestination != .pinterest
            && (!coordinator.isViewingMoodboard || moodboards.activeBoard != nil)
    }

    private func pasteAndMove() {
        pasteWithImportOverride(.move)
    }

    private func pasteAndLink() {
        pasteWithImportOverride(.link)
    }

    private func pasteWithImportOverride(_ mode: LocalImportMode) {
        guard canPasteAndMove, let window = NSApp.keyWindow, window.attachedSheet == nil,
              NSApp.modalWindow == nil, !isEditingText(in: window), !isComposingIME(in: window) else { return }
        if coordinator.isViewingMoodboard {
            moodboardPasteAndMoveRequest = (UUID(), NSPasteboard.general.changeCount, mode)
        } else {
            pasteIntoCurrentGalleryFolder(importOverride: mode)
        }
    }

    private func pasteIntoCurrentGalleryFolder(importOverride: LocalImportMode? = nil) {
        let targetFolderID: UUID? = if case .folder(let id) = coordinator.selectedDestination { id } else { nil }
        let internalPaste = library.internalPasteboardAssets()
        if internalPaste?.isCut == true {
            Task {
                let moved = await library.pasteCutAssets(toFolderID: targetFolderID)
                let destName = targetFolderID.map { library.folderDisplayPath(for: $0) } ?? "收件箱"
                coordinator.showToast("已移动 \(moved) 项素材至「\(destName)」", icon: "folder")
            }
        } else {
            let inputs = ClipboardCollector.extractInputs(from: .general)
            guard !inputs.isEmpty else { return }
            let hasWebURL = inputs.contains { if case .webURL = $0 { true } else { false } }
            let override: LocalImportMode? = internalPaste != nil ? .copy : importOverride
            Task {
                guard let plan = await LocalFileImportCoordinator.prepare(
                    inputs, surface: .mainWindow, override: override, coordinator: coordinator, library: library
                ) else { return }
                if hasWebURL {
                    coordinator.showToast("正在解析网页缩略图…", icon: "safari")
                }
                let created = await library.ingestAndDetectStackPrompt(
                    plan.inputs,
                    targetFolderID: targetFolderID,
                    targetBoardID: nil,
                    source: .mainWorkspace,
                    coordinator: coordinator
                )
                guard !created.isEmpty else {
                    coordinator.showToast(library.lastError ?? "粘贴导入失败或素材已存在", icon: "exclamationmark.triangle", tone: .warning)
                    return
                }
                let destLabel = targetFolderID.flatMap { library.folder(byID: $0)?.name } ?? "收件箱"
                let importedSummary = hasWebURL
                    ? "已收藏网页书签至「\(destLabel)」(\(created.count) 项)"
                    : "已粘贴导入「\(destLabel)」(\(created.count) 项)"
                let successIcon = hasWebURL ? "safari" : "doc.on.clipboard"
                if plan.mode == .copy {
                    coordinator.showToast(
                        importedSummary,
                        icon: successIcon,
                        tone: .success
                    )
                }
                await LocalFileImportCoordinator.finish(
                    plan,
                    created: created,
                    coordinator: coordinator,
                    importedSummary: importedSummary,
                    successIcon: successIcon
                )
            }
        }
    }

    private static func normalizeDroppedCaptureInputs(_ inputs: [CaptureInput]) -> [CaptureInput] {
        inputs.map { input in
            guard case .imageData(let data, let suggestedName, let sourceURL) = input else {
                return input
            }
            let ext = detectedImageExtension(for: data)
            let stem = URL(fileURLWithPath: suggestedName).deletingPathExtension().lastPathComponent
            let base = stem.isEmpty ? "CanvasDrop" : stem
            let uniqueName = "\(base)-\(UUID().uuidString.prefix(8)).\(ext)"
            return .imageData(data, suggestedName: uniqueName, sourceURL: sourceURL)
        }
    }

    private static func detectedImageExtension(for data: Data) -> String {
        let bytes = Array(data.prefix(12))
        if bytes.count >= 8, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return "png"
        }
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "jpg"
        }
        if bytes.count >= 6, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46 {
            return "gif"
        }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "webp"
        }
        if bytes.count >= 4,
           ((bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00)
            || (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A)) {
            return "tiff"
        }
        return "png"
    }

    private func activateAssetFromDoubleClick(_ asset: AssetRecord) {
        Task { await library.activateAssetFromDoubleClick(asset, quickLook: openQuickLook) }
    }

    private func openMoodboardQuickLook(_ asset: AssetRecord, board: MoodboardDocument) {
        if asset.isExternalWebLink, let url = asset.externalWebURL {
            library.markAssetOpened(asset.id)
            NSWorkspace.shared.open(url)
            coordinator.showToast(
                "已在默认浏览器中打开 \(asset.sourceDomain ?? url.host() ?? "网页")",
                icon: "safari"
            )
            return
        }
        if coordinator.quickLookAssetID != nil {
            withAnimation(CharkleMotion.accessible(CharkleMotion.exitSm, reduced: reduceMotion)) {
                coordinator.closeQuickLook()
            }
        } else {
            resignTextFocusIfNeeded()
            let playlist = board.referencedAssetIDs
            withAnimation(CharkleMotion.accessible(CharkleMotion.enterMd, reduced: reduceMotion)) {
                coordinator.openQuickLook(assetID: asset.id, playlist: playlist.isEmpty ? [asset.id] : playlist)
            }
        }
    }

    private func openQuickLook(_ asset: AssetRecord) {
        if asset.isExternalWebLink, let url = asset.externalWebURL {
            library.markAssetOpened(asset.id)
            NSWorkspace.shared.open(url)
            coordinator.showToast(
                "已在默认浏览器中打开 \(asset.sourceDomain ?? url.host() ?? "网页")",
                icon: "safari"
            )
            return
        }
        resignTextFocusIfNeeded()
        let playlist = library.assets.map(\.id)
        withAnimation(CharkleMotion.accessible(CharkleMotion.enterMd, reduced: reduceMotion)) {
            coordinator.openQuickLook(assetID: asset.id, playlist: playlist.isEmpty ? [asset.id] : playlist)
        }
    }

    private func copyColorHex(_ hex: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(hex.uppercased(), forType: .string)
        coordinator.showToast("已复制色值 \(hex.uppercased())", icon: "eyedropper")
    }

    private func copyCurrentBoardImage(options: MoodboardExportOptions) {
        // Synchronously flush any debounced note/group drafts before snapshotting the board for export
        NotificationCenter.default.post(name: MoodboardCanvasNotifications.willCheckUnsavedChanges, object: nil)
        guard let board = moodboards.activeBoard else { return }
        let selectedIDs = moodboards.selectedCanvasNodeIDs
        let assetsSnapshot = library.allAssetsByID
        let loader = library.thumbnailLoader
        coordinator.showToast("正在渲染情绪板图像…", icon: "doc.on.clipboard")
        Task {
            if let result = await MoodboardExporter.copyToPasteboardAsync(
                document: board,
                selectedNodeIDs: selectedIDs,
                assetsByID: assetsSnapshot,
                loader: loader,
                options: options
            ) {
                let scaleDesc = result.wasDownscaled
                    ? String(format: "%.1f×（大图自动适配）", result.effectiveScale)
                    : "\(Int(result.effectiveScale.rounded()))×"
                coordinator.showToast(
                    "已复制 \(scaleDesc) 高清情绪板（可直接 ⌘V 粘贴）",
                    icon: "doc.on.clipboard.fill",
                    tone: .success
                )
            } else {
                coordinator.showToast("导出图像失败", icon: "exclamationmark.triangle", tone: .error)
            }
        }
    }

    private func saveCurrentBoardImage(format: MoodboardExportFormat, options: MoodboardExportOptions) {
        NotificationCenter.default.post(name: MoodboardCanvasNotifications.willCheckUnsavedChanges, object: nil)
        guard let board = moodboards.activeBoard else { return }
        let panel = NSSavePanel()
        panel.title = format == .pdf ? "导出情绪板 PDF" : "导出高清情绪板"
        let safeTitle = board.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Charkle情绪板" : board.title
        panel.nameFieldStringValue = "\(safeTitle).\(format.fileExtension)"
        switch format {
        case .png: panel.allowedContentTypes = [.png]
        case .jpeg: panel.allowedContentTypes = [.jpeg]
        case .pdf: panel.allowedContentTypes = [.pdf]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let selectedIDs = moodboards.selectedCanvasNodeIDs
        let assetsSnapshot = library.allAssetsByID
        let loader = library.thumbnailLoader
        coordinator.showToast("正在导出 \(format.displayName)…", icon: "arrow.down.doc")
        Task {
            guard let result = await MoodboardExporter.exportDataAsync(
                document: board,
                selectedNodeIDs: selectedIDs,
                assetsByID: assetsSnapshot,
                loader: loader,
                format: format,
                options: options
            ) else {
                coordinator.showToast("导出失败", icon: "exclamationmark.triangle", tone: .error)
                return
            }
            do {
                try result.data.write(to: url, options: .atomic)
                if format == .pdf {
                    coordinator.showToast("已导出矢量 PDF 至 \(url.lastPathComponent)", icon: "checkmark.circle.fill", tone: .success)
                } else {
                    let scaleDesc = result.wasDownscaled
                        ? String(format: "%.1f×（大图自动适配）", result.effectiveScale)
                        : "\(Int(result.effectiveScale.rounded()))×"
                    coordinator.showToast("已导出 \(scaleDesc) \(format.displayName) 至 \(url.lastPathComponent)", icon: "checkmark.circle.fill", tone: .success)
                }
            } catch {
                coordinator.showToast("导出失败：\(error.localizedDescription)", icon: "exclamationmark.triangle", tone: .error)
            }
        }
    }

    private func exportCurrentBoardToFigmaBundle(options: MoodboardExportOptions) {
        NotificationCenter.default.post(name: MoodboardCanvasNotifications.willCheckUnsavedChanges, object: nil)
        guard let activeBoard = moodboards.activeBoard else { return }
        let selectedIDs = moodboards.selectedCanvasNodeIDs
        let board: MoodboardDocument = if options.exportSelectionOnly && !selectedIDs.isEmpty {
            BoardCommands.exportSubset(activeBoard, ids: selectedIDs)
        } else {
            activeBoard
        }
        let panel = NSSavePanel()
        panel.title = "导出到 Figma / FigJam"
        panel.message = "导出为 .charkleboard 文件，可在 Figma / FigJam 插件中导入。"
        let safeTitle = board.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Charkle情绪板" : board.title
        panel.nameFieldStringValue = "\(safeTitle).charkleboard"
        panel.allowedContentTypes = [UTType(filenameExtension: "charkleboard") ?? .zip]
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let targetURL = url.pathExtension.isEmpty ? url.appendingPathExtension("charkleboard") : url
        let assetsSnapshot = library.allAssetsByID
        let engine = library.engine
        coordinator.showToast("正在打包可编辑 Figma 情绪板…", icon: "square.stack.3d.up")

        Task {
            do {
                let report = try await FigmaBridgeExporter.exportBundle(
                    document: board,
                    assetsByID: assetsSnapshot,
                    options: options,
                    resolveOriginalURL: { id in try? await engine.originalURL(for: id) },
                    resolveThumbnailURL: { id, tier in await engine.thumbnailURL(for: id, tier: tier) },
                    to: targetURL
                )
                NSWorkspace.shared.activateFileViewerSelecting([report.bundleURL])
                let reviewNote = report.reviewCount > 0 ? "（\(report.reviewCount) 项需在 Figma 中复核）" : ""
                coordinator.showToast(
                    "已导出 \(report.objectCount) 个可编辑对象至 \(report.bundleURL.lastPathComponent)\(reviewNote)",
                    icon: report.reviewCount > 0 ? "exclamationmark.circle.fill" : "checkmark.circle.fill",
                    tone: report.reviewCount > 0 ? .neutral : .success
                )
            } catch {
                coordinator.showToast("导出 Figma 包失败：\(error.localizedDescription)", icon: "exclamationmark.triangle", tone: .error)
            }
        }
    }

    private func handleExternalDropOntoBoard(_ inputs: [CaptureInput], boardID: UUID, override: LocalImportMode?) {
        Task {
            guard let plan = await LocalFileImportCoordinator.prepare(
                inputs, surface: .mainWindow, override: override, coordinator: coordinator, library: library
            ) else { return }
            let created = await library.ingest(plan.inputs, targetFolderID: nil, targetBoardID: boardID)
            guard !created.isEmpty else {
                coordinator.showToast(library.lastError ?? "导入失败或素材已存在", icon: "exclamationmark.triangle", tone: .warning)
                return
            }
            await moodboards.reloadActiveBoardIfNeeded(id: boardID)
            await moodboards.refreshBoards()
            let importedSummary = "已收入并上板 (\(created.count) 项)"
            if plan.mode == .copy {
                coordinator.showToast(importedSummary, icon: "sparkles.rectangle.stack", tone: .success)
            }
            await LocalFileImportCoordinator.finish(
                plan,
                created: created,
                coordinator: coordinator,
                importedSummary: importedSummary,
                successIcon: "sparkles.rectangle.stack"
            )
        }
    }

    // MARK: - Bidirectional PureRef (.pur) Actions

    private func handleExternalDrop(_ inputs: [CaptureInput], targetFolderID: UUID?, override: LocalImportMode?) {
        LocalFileImportCoordinator.importExternalInputs(
            inputs,
            targetFolderID: targetFolderID,
            override: override,
            coordinator: coordinator,
            library: library,
            moodboards: moodboards
        )
    }

    private func mergeSelectedAssetsIntoStack(_ ids: [UUID], anchorID: UUID?) {
        guard ids.count >= 2 else { return }
        Task {
            let merged = await library.mergeAssetsIntoVersionStack(ids, targetAssetID: anchorID)
            if !merged.isEmpty {
                coordinator.showToast("已将 \(ids.count) 项合并为历史版本", icon: "square.stack.3d.up.fill", tone: .success)
            }
        }
    }

    /// Places assets on a board and reports whether the placement was actually persisted.
    private func placeAssetsOnBoard(_ assets: [AssetRecord], boardID: UUID, at dropPoint: BoardPoint?) async -> Bool {
        if moodboards.activeBoard?.id == boardID {
            return await moodboards.appendAssetsAndPersist(assets, at: dropPoint)
        }
        return await moodboards.addAssetsToSpecificBoard(boardID: boardID, assets: assets)
    }

    private func setPrimaryVersionWithFeedback(_ assetID: UUID) {
        Task {
            guard await library.setPrimaryVersion(assetID) else {
                coordinator.showToast(
                    "设为主版本失败：\(library.lastError ?? "请稍后重试")",
                    icon: "exclamationmark.triangle",
                    tone: .warning
                )
                return
            }
            let vNum = library.allAssetsByID[assetID]?.richMetadata?.versionStack?.versionNumber ?? 1
            coordinator.showToast("已将 v\(vNum) 设为主版本", icon: "pin.fill", tone: .success)
        }
    }

    private func unstackVersionWithFeedback(_ assetID: UUID) {
        Task {
            guard await library.unstackVersion(assetID) else {
                coordinator.showToast(
                    "拆分为独立素材失败：\(library.lastError ?? "请稍后重试")",
                    icon: "exclamationmark.triangle",
                    tone: .warning
                )
                return
            }
            coordinator.showToast("已拆分为独立素材", icon: "rectangle.portrait.and.arrow.right")
        }
    }

    private func openVersionDiff(for asset: AssetRecord) {
        let siblings = library.versionStackSiblings(for: asset.id)
        let baseID = siblings.count >= 2 ? siblings[siblings.count - 2].id : siblings.first?.id
        let targetID = siblings.last?.id ?? asset.id
        let playlist = library.assets.map(\.id)
        withAnimation(CharkleMotion.accessible(CharkleMotion.enterMd, reduced: reduceMotion)) {
            coordinator.openQuickLookInDiff(
                assetID: targetID,
                baseAssetID: baseID,
                targetAssetID: targetID,
                playlist: playlist
            )
        }
    }

    private func handleGalleryDragReorder(
        draggedIDs: [UUID],
        targetAssetID: UUID,
        zone: AssetReorderZone
    ) {
        let outcome = library.reorderCustomAssets(
            draggedIDs: draggedIDs,
            targetAssetID: targetAssetID,
            zone: zone
        )
        guard outcome.changed else { return }
        if outcome.previousSortBy != .custom {
            let prevOrder = outcome.previousCustomOrder
            let prevSort = outcome.previousSortBy
            coordinator.showToast(
                "已切换为自定义排序",
                icon: "arrow.up.arrow.down",
                actionTitle: "撤销",
                onAction: {
                    Task {
                        await library.restoreCustomSortState(order: prevOrder, sortBy: prevSort)
                    }
                }
            )
        }
    }

    private func requestEmptyTrash() {
        let trashedIDs = library.allAssetsByID.values.filter(\.isTrashed).map(\.id)
        if !trashedIDs.isEmpty {
            pendingPermanentDeleteIsEmptyTrash = true
            pendingPermanentDeleteIDs = trashedIDs
        } else {
            Task {
                let fetched = (try? await library.engine.fetchAssets(matching: FilterCriteria(onlyTrashed: true))) ?? []
                if !fetched.isEmpty {
                    pendingPermanentDeleteIsEmptyTrash = true
                    pendingPermanentDeleteIDs = fetched.map(\.id)
                }
            }
        }
    }

    private func handleDropFilesOntoAssetForStack(urls: [URL], targetAsset: AssetRecord) {
        guard !urls.isEmpty else { return }
        let override = LocalFileImportCoordinator.modifierOverride()
        let inputs = urls.map { CaptureInput.fileURL($0) }
        let destFolderID = targetAsset.folderID
        Task {
            guard let plan = await LocalFileImportCoordinator.prepare(
                inputs, surface: .mainWindow, override: override, coordinator: coordinator, library: library
            ) else { return }
            let created = await library.ingest(
                plan.inputs,
                targetFolderID: destFolderID,
                targetBoardID: nil
            )
            guard !created.isEmpty else {
                coordinator.showToast(library.lastError ?? "导入失败", icon: "exclamationmark.triangle", tone: .warning)
                return
            }
            var idsToMerge = created.map(\.id)
            idsToMerge.append(targetAsset.id)
            _ = await library.mergeAssetsIntoVersionStack(idsToMerge, targetAssetID: targetAsset.id)
            let siblings = library.versionStackSiblings(for: targetAsset.id)
            let siblingIDs = Set(siblings.map(\.id))
            guard created.allSatisfy({ siblingIDs.contains($0.id) }) else {
                coordinator.showToast("已导入 \(created.count) 项素材，但未能全部归入历史版本", icon: "exclamationmark.triangle", tone: .warning)
                return
            }
            let importedSummary = "已归入《\(targetAsset.title)》历史版本（共 \(siblings.count) 版）"
            if plan.mode == .copy {
                coordinator.showToast(
                    importedSummary,
                    icon: "square.stack.3d.up.fill",
                    tone: .success
                )
            }
            await LocalFileImportCoordinator.finish(
                plan,
                created: created,
                coordinator: coordinator,
                importedSummary: importedSummary,
                successIcon: "square.stack.3d.up.fill"
            )
        }
    }

    private func versionStackDropPromptBanner(_ prompt: AppCoordinatorStore.PendingVersionStackPrompt) -> some View {
        let folderHint: String? = prompt.candidate.targetFolderID.flatMap { fid in
            library.folder(byID: fid).map { "归入「\($0.name)」" }
        }
        return HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(activeAccent)

            VStack(alignment: .leading, spacing: 1) {
                Text("归入《\(prompt.candidate.targetTitle)》历史版本 (v\(prompt.candidate.nextVersionNumber))？")
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)

                if let folderHint {
                    Text(folderHint)
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            TextField(
                "修改人",
                text: Binding(
                    get: { coordinator.pendingVersionStackPrompt?.editorNameDraft ?? "" },
                    set: { coordinator.pendingVersionStackPrompt?.editorNameDraft = $0 }
                )
            )
            .textFieldStyle(.plain)
            .font(CharkleTheme.text(.caption))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(width: 84)
            .background(
                CharkleTheme.surfaceSubtle(for: colorScheme),
                in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
            )
            .onSubmit {
                Task { _ = await library.confirmPendingVersionStackPrompt(coordinator: coordinator) }
            }

            TextField(
                "备注（可选）",
                text: Binding(
                    get: { coordinator.pendingVersionStackPrompt?.changeNoteDraft ?? "" },
                    set: { coordinator.pendingVersionStackPrompt?.changeNoteDraft = $0 }
                )
            )
            .textFieldStyle(.plain)
            .font(CharkleTheme.text(.caption))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(minWidth: 112, maxWidth: 200)
            .background(
                CharkleTheme.surfaceSubtle(for: colorScheme),
                in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
            )
            .onSubmit {
                Task { _ = await library.confirmPendingVersionStackPrompt(coordinator: coordinator) }
            }

            Spacer(minLength: 4)

            Button {
                Task { _ = await library.confirmPendingVersionStackPrompt(coordinator: coordinator) }
            } label: {
                Text("归入版本 ↵")
            }
            .buttonStyle(.charkle(.accent, size: .xs))

            Button {
                library.dismissPendingVersionStackPrompt(coordinator: coordinator, announce: true)
            } label: {
                Text("单独保留")
            }
            .buttonStyle(.charkle(.standard, size: .xs))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .charkleLiquidGlass(.regular, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardOuter, style: .continuous))
    }

    private func exportFolderToPureRef(_ folder: FolderRecord, openInPureRef: Bool) {
        Task {
            let criteria = FilterCriteria(folderID: folder.id, includeSubfolders: true)
            let items = (try? await library.engine.fetchAssets(matching: criteria)) ?? []
            guard !items.isEmpty else {
                coordinator.showToast("文件夹「\(folder.name)」中没有可导出的素材", icon: "folder", tone: .warning)
                return
            }
            exportAssetsToPureRef(items.map(\.id), suggestedTitle: folder.name, openInPureRef: openInPureRef)
        }
    }

    private func exportAssetsToPureRef(_ ids: [UUID], suggestedTitle: String?, openInPureRef: Bool) {
        guard !ids.isEmpty else { return }
        let defaultTitle: String = {
            if let suggestedTitle, !suggestedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return suggestedTitle
            }
            if ids.count == 1, let first = library.allAssetsByID[ids[0]], !first.title.isEmpty {
                return first.title
            }
            if case .folder(let fid) = coordinator.selectedDestination,
               let folder = library.folder(byID: fid) {
                return "\(folder.name)-\(ids.count)图"
            }
            return "Charkle精选参考(\(ids.count))"
        }()

        if openInPureRef, let appURL = LibraryStore.installedPureRefAppURL() {
            coordinator.showToast("正在生成 PureRef 参考板（\(ids.count) 项）…", icon: "square.grid.2x2")
            Task {
                do {
                    let stagedURL = try LibraryStore.stagedPureRefExportURL(title: defaultTitle)
                    let report = try await library.exportAssetsToPureRef(
                        assetIDs: ids,
                        title: defaultTitle,
                        to: stagedURL
                    )
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    _ = try await NSWorkspace.shared.open([report.fileURL], withApplicationAt: appURL, configuration: config)
                    coordinator.showToast(
                        "已在 PureRef 中打开 \(report.imageCount) 张素材",
                        icon: "arrow.up.forward.app",
                        tone: .success
                    )
                } catch {
                    coordinator.showToast("发送到 PureRef 失败：\(error.localizedDescription)", icon: "exclamationmark.triangle", tone: .error)
                }
            }
            return
        }

        let panel = NSSavePanel()
        panel.title = openInPureRef ? "未检测到 PureRef，另存为 .pur" : "导出为 PureRef (.pur)"
        panel.message = "将所选 \(ids.count) 项素材导出为 .pur 场景文件。"
        panel.nameFieldStringValue = "\(defaultTitle).pur"
        panel.allowedContentTypes = [UTType(filenameExtension: "pur") ?? .data]
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let targetURL = url.pathExtension.lowercased() == "pur" ? url : url.appendingPathExtension("pur")
        coordinator.showToast("正在生成 PureRef (.pur) 文件…", icon: "square.grid.2x2")
        Task {
            do {
                let report = try await library.exportAssetsToPureRef(
                    assetIDs: ids,
                    title: defaultTitle,
                    to: targetURL
                )
                NSWorkspace.shared.activateFileViewerSelecting([report.fileURL])
                coordinator.showToast(
                    "已导出 \(report.imageCount) 张素材至 \(report.fileURL.lastPathComponent)",
                    icon: "checkmark.circle.fill",
                    tone: .success
                )
            } catch {
                coordinator.showToast("导出 PureRef 失败：\(error.localizedDescription)", icon: "exclamationmark.triangle", tone: .error)
            }
        }
    }

    private func exportCurrentBoardToPureRef(openInPureRef: Bool) {
        guard let board = moodboards.activeBoard else { return }
        let safeTitle = board.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Charkle情绪板"
            : board.title

        if openInPureRef, let appURL = LibraryStore.installedPureRefAppURL() {
            coordinator.showToast("正在按当前画布排版生成 PureRef 场景…", icon: "square.grid.2x2")
            Task {
                do {
                    let stagedURL = try LibraryStore.stagedPureRefExportURL(title: safeTitle)
                    let report = try await library.exportMoodboardToPureRef(board: board, to: stagedURL)
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    _ = try await NSWorkspace.shared.open([report.fileURL], withApplicationAt: appURL, configuration: config)
                    let notePart = report.noteCount > 0 ? "、\(report.noteCount) 条便签" : ""
                    coordinator.showToast(
                        "已在 PureRef 中打开情绪板（\(report.placementCount) 张图\(notePart)）",
                        icon: "arrow.up.forward.app",
                        tone: .success
                    )
                } catch {
                    coordinator.showToast("在 PureRef 中打开失败：\(error.localizedDescription)", icon: "exclamationmark.triangle", tone: .error)
                }
            }
            return
        }

        let panel = NSSavePanel()
        panel.title = openInPureRef ? "未检测到 PureRef，另存为 .pur" : "导出情绪板为 PureRef (.pur)"
        panel.message = "导出当前情绪板为 .pur 场景文件。"
        panel.nameFieldStringValue = "\(safeTitle).pur"
        panel.allowedContentTypes = [UTType(filenameExtension: "pur") ?? .data]
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let targetURL = url.pathExtension.lowercased() == "pur" ? url : url.appendingPathExtension("pur")
        coordinator.showToast("正在导出 PureRef (.pur) 场景…", icon: "square.grid.2x2")
        Task {
            do {
                let report = try await library.exportMoodboardToPureRef(board: board, to: targetURL)
                NSWorkspace.shared.activateFileViewerSelecting([report.fileURL])
                let notePart = report.noteCount > 0 ? "、\(report.noteCount) 条便签" : ""
                coordinator.showToast(
                    "已导出 PureRef 场景（\(report.placementCount) 张图\(notePart)）至 \(report.fileURL.lastPathComponent)",
                    icon: "checkmark.circle.fill",
                    tone: .success
                )
            } catch {
                coordinator.showToast("导出 PureRef 失败：\(error.localizedDescription)", icon: "exclamationmark.triangle", tone: .error)
            }
        }
    }

    private func handleJumpMatch(_ match: QuickJumpMatch) {
        switch match.kind {
        case .moodboard:
            if let id = match.targetUUID { navigate(to: .moodboard(id)) }
        case .folder:
            if let id = match.targetUUID { navigate(to: .folder(id)) }
        case .tag:
            if let tag = match.tagName { navigate(to: .tag(tag)) }
        case .asset:
            if let id = match.targetUUID {
                coordinator.guardLeavingActiveMoodboardIfNeeded {
                    coordinator.selectedDestination = .allItems
                    coordinator.applySavedLayoutMode(for: .allItems)
                    Task {
                        await library.applyDestination(.allItems)
                        let visibleID = library.primaryVersionAssetID(for: id)
                        library.selectedAssetIDs = [visibleID]
                        coordinator.requestRevealAssetInGallery(visibleID)
                        if let asset = library.allAssetsByID[id] ?? library.assets.first(where: { $0.id == visibleID }) {
                            openQuickLook(asset)
                        }
                    }
                }
            }
        }
    }

    private func handleQuickCommand(_ cmd: JumpAnywhereView.QuickCommand) {
        switch cmd {
        case .newMoodboard: coordinator.presentMoodboardGenerator(entry: .prompt)
        case .openInbox: navigate(to: .inbox)
        case .smartDeduplicate:
            withAnimation(CharkleMotion.accessible(CharkleMotion.enterMd, reduced: reduceMotion)) {
                coordinator.presentSmartDeduplication()
            }
        case .toggleNotch: onToggleNotch()
        case .captureArea: onCaptureArea()
        }
    }

    private func triggerManualCloudSync() {
        Task {
            if let report = await syncAndAI.syncNow() {
                await library.refreshAll()
                await moodboards.refreshBoards()
                coordinator.showToast(
                    "同步完成：上传 \(report.uploadedOps) / 拉取 \(report.downloadedOps) / 新发现 \(report.discoveredRemoteAssets)",
                    icon: "checkmark.icloud.fill"
                )
            } else if let err = syncAndAI.errorMessage {
                coordinator.showToast(err, icon: "exclamationmark.icloud", tone: .warning)
            }
        }
    }
}

/// Isolated top-bar sync indicator & progress popover with constant geometry (`26×24pt`) so
/// frequent live sync progress broadcasts never trigger MainWindowView diffs or top-bar width jitter.
private struct FloatingSyncStatusPill: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let syncAndAI: SyncAndAIStore
    var embeddedInIsland: Bool = true
    let onOpenSettings: () -> Void
    let onTriggerManualSync: () -> Void

    @State private var showSyncPopover: Bool = false

    private var activeAccent: Color {
        CharkleTheme.accent(for: colorScheme, source: accentSource)
    }

    var body: some View {
        Button {
            if syncAndAI.syncConfig.mode == .localOnly {
                onOpenSettings()
            } else {
                showSyncPopover.toggle()
                if showSyncPopover {
                    Task { await syncAndAI.refreshSyncStatus() }
                }
            }
        } label: {
            if embeddedInIsland {
                syncIndicatorGlyph
                    .frame(width: 26, height: 24)
                    .contentShape(Circle())
            } else {
                syncIndicatorGlyph
                    .frame(width: 30, height: 30)
                    .charkleLiquidGlass(.regular, in: Circle(), interactive: true)
            }
        }
        .buttonStyle(CharkleTactileButtonStyle())
        .accessibilityLabel(syncPillLabel)
        .popover(isPresented: $showSyncPopover, arrowEdge: .bottom) {
            cloudSyncProgressPopover
                .environment(\.charkleAccentSource, accentSource)
                .tint(activeAccent)
        }
        .contextMenu {
            if syncAndAI.syncConfig.mode != .localOnly {
                Button {
                    onTriggerManualSync()
                } label: {
                    Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                }
                Divider()
            }
            Button {
                onOpenSettings()
            } label: {
                Label("同步设置…", systemImage: "gearshape")
            }
        }
        .charkleTooltip(syncPillLabel, group: "topbar-actions", edge: .bottom)
    }

    @ViewBuilder
    private var syncIndicatorGlyph: some View {
        let status = syncAndAI.syncStatus
        let isSyncing = status.isSyncing || syncAndAI.isBusy
        ZStack {
            if isSyncing {
                if let fraction = status.progressFraction {
                    let clamped = max(0.06, min(1.0, fraction))
                    ZStack {
                        Circle()
                            .stroke(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12), lineWidth: 1.8)
                        Circle()
                            .trim(from: 0, to: clamped)
                            .stroke(activeAccent, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(
                                reduceMotion ? nil : .easeOut(duration: 0.18),
                                value: clamped
                            )
                        Circle()
                            .fill(activeAccent)
                            .frame(width: 4, height: 4)
                    }
                    .frame(width: 15, height: 15)
                } else {
                    ProgressView()
                        .controlSize(.mini)
                }
            } else if case .error = status.phase {
                Image(systemName: "exclamationmark.icloud.fill")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(CharkleTheme.destructive(for: colorScheme))
            } else if syncAndAI.syncConfig.mode == .localOnly {
                Image(systemName: "externaldrive")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
            } else if status.pendingOpCount > 0 {
                Image(systemName: "icloud.and.arrow.up")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(CharkleTheme.warning(for: colorScheme))
            } else {
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: "checkmark.icloud")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                    Circle()
                        .fill(CharkleTheme.positive(for: colorScheme))
                        .frame(width: 5.5, height: 5.5)
                        .offset(x: 2, y: 1)
                }
            }
        }
    }

    private var syncDotColor: Color {
        switch syncAndAI.syncStatus.phase {
        case .error: return CharkleTheme.destructive(for: colorScheme)
        case .scanning, .uploading, .downloading, .merging: return CharkleTheme.warning(for: colorScheme)
        case .idle:
            if syncAndAI.syncConfig.mode == .localOnly { return CharkleTheme.secondaryInk(for: colorScheme) }
            return syncAndAI.syncStatus.pendingOpCount > 0 ? CharkleTheme.warning(for: colorScheme) : CharkleTheme.positive(for: colorScheme)
        }
    }

    private var syncPillLabel: String {
        let status = syncAndAI.syncStatus
        let pctSuffix = status.progressFraction.map { " \(Int(($0 * 100).rounded()))%" } ?? ""
        switch status.phase {
        case .scanning:
            return "扫描中\(pctSuffix)"
        case .uploading(let done, let total):
            return total > 0 ? "上传 \(done)/\(total)" : "上传中\(pctSuffix)"
        case .downloading(let done, let total):
            return total > 0 ? "拉取 \(done)/\(total)" : "拉取中\(pctSuffix)"
        case .merging:
            return "整理中\(pctSuffix)"
        case .error:
            return "同步异常"
        case .idle:
            if syncAndAI.isBusy { return "同步中…" }
            let pendingSuffix = status.pendingOpCount > 0 ? " / 待传 \(status.pendingOpCount)" : ""
            let enabledCount = syncAndAI.syncConfig.enabledBackends.count
            if enabledCount > 1 {
                return "多后端 (\(enabledCount))\(pendingSuffix)"
            }
            switch syncAndAI.syncConfig.mode {
            case .localOnly: return "本地保存"
            case .iCloudDrive: return "iCloud Drive\(pendingSuffix)"
            case .directAPIWithGDirect: return "Google Drive\(pendingSuffix)"
            case .webDAV: return "WebDAV\(pendingSuffix)"
            case .gdirectMount: return "Drive 挂载\(pendingSuffix)"
            }
        }
    }

    private var cloudSyncProgressPopover: some View {
        let status = syncAndAI.syncStatus
        let isSyncing = status.isSyncing || syncAndAI.isBusy
        let percentText = status.progressFraction.map { "\(Int(($0 * 100).rounded()))%" }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if isSyncing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Circle()
                        .fill(syncDotColor)
                        .frame(width: 8, height: 8)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(isSyncing ? status.localizedPhaseTitle : (status.pendingOpCount > 0 ? "有 \(status.pendingOpCount) 项待同步" : "云端存储已连接"))
                            .font(CharkleTheme.text(.body, weight: .semibold))
                        if isSyncing, let percentText {
                            Text(percentText)
                                .font(CharkleTheme.text(.caption, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(activeAccent)
                        }
                    }
                    Text(syncAndAI.syncConfig.activeStorageLocationSummary)
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
            }

            if isSyncing {
                VStack(alignment: .leading, spacing: 6) {
                    if let fraction = status.progressFraction {
                        ProgressView(value: min(1.0, max(0.0, fraction)))
                            .progressViewStyle(.linear)
                            .tint(activeAccent)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .tint(activeAccent)
                    }
                    if let detail = status.currentDetail, !detail.isEmpty {
                        Text(detail)
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            } else if let err = status.lastError, !err.isEmpty {
                let errColor = CharkleTheme.destructive(for: colorScheme)
                Text(err)
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(errColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(errColor.opacity(0.08), in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("上次同步")
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(status.lastSyncedAt.map { formatRelativeSyncTime($0) } ?? "尚未同步")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .monospacedDigit()
                }
                HStack {
                    Text("本地待传队列")
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(status.pendingOpCount > 0 ? "\(status.pendingOpCount) 项" : "已清空")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(status.pendingOpCount > 0 ? CharkleTheme.warning(for: colorScheme) : .secondary)
                }
                if let report = syncAndAI.lastSyncReport {
                    HStack {
                        Text("最近同步结果")
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("↑ \(report.uploadedOps)  ↓ \(report.downloadedOps)  +\(report.discoveredRemoteAssets)")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .monospacedDigit()
                    }
                }
            }
            .padding(9)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous))

            HStack(spacing: 8) {
                Button {
                    onTriggerManualSync()
                } label: {
                    Text(isSyncing ? "同步中…" : "立即同步")
                }
                .buttonStyle(CharkleButtonStyle(.accent, size: .sm, fullWidth: true))
                .disabled(isSyncing)

                Button("存储设置…") {
                    showSyncPopover = false
                    onOpenSettings()
                }
                .buttonStyle(CharkleButtonStyle(.standard, size: .sm))
            }
        }
        .padding(14)
        .frame(width: 296)
    }

    private static let fallbackSyncDateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd HH:mm"
        return fmt
    }()

    private func formatRelativeSyncTime(_ date: Date) -> String {
        let elapsed = max(0, Date().timeIntervalSince(date))
        if elapsed < 15 { return "刚刚" }
        if elapsed < 60 { return "\(Int(elapsed)) 秒前" }
        if elapsed < 3600 { return "\(Int(elapsed / 60)) 分钟前" }
        if elapsed < 86400 { return "\(Int(elapsed / 3600)) 小时前" }
        return Self.fallbackSyncDateFormatter.string(from: date)
    }
}

/// Rare Inbox Zero completion surface (Delight tier): stepped `enterMd` icon scale + `45ms`
/// delayed `settleStrong` copy/CTA reveal, non-blocking and degrading to a 150ms fade under Reduce Motion.
private struct InboxZeroCelebrationView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let onBrowseAll: () -> Void
    let onGenerateBoard: () -> Void

    @State private var appeared: Bool = false

    var body: some View {
        VStack(spacing: 14) {
            CharkleEmptyStateVignette(.inboxZero)
                .scaleEffect(appeared ? 1.0 : (reduceMotion ? 1.0 : 0.94))
                .opacity(appeared ? 1.0 : 0.0)
                .animation(CharkleMotion.accessible(CharkleMotion.enterMd, reduced: reduceMotion), value: appeared)

            VStack(spacing: 14) {
                Text("收件箱已清空")
                    .font(CharkleTheme.text(.title, weight: .semibold))
                    .tracking(-0.2)
                HStack(spacing: 10) {
                    Button("全部素材", action: onBrowseAll)
                        .buttonStyle(CharkleButtonStyle(.standard, size: .md))
                    Button("新建情绪板", action: onGenerateBoard)
                        .buttonStyle(CharkleButtonStyle(.accent, size: .md))
                }
                .padding(.top, 4)
            }
            .offset(y: appeared ? 0 : (reduceMotion ? 0 : 8))
            .opacity(appeared ? 1.0 : 0.0)
            .animation(
                reduceMotion
                    ? CharkleMotion.reducedMotionFade
                    : CharkleMotion.settleStrong.delay(0.045),
                value: appeared
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CharkleTheme.galleryGround(for: colorScheme))
        .onAppear {
            appeared = true
        }
    }
}

private extension MainWindowView {
    var sidebarResizeDivider: some View {
        ZStack {
            Rectangle()
                .fill(CharkleTheme.hairline(for: colorScheme))
                .frame(width: 1)

            if isDraggingSidebarDivider || isSidebarDividerHovered {
                Rectangle()
                    .fill(
                        isDraggingSidebarDivider
                            ? activeAccent.opacity(0.75)
                            : Color.primary.opacity(colorScheme == .dark ? 0.24 : 0.16)
                    )
                    .frame(width: 2)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: 1)
        .frame(minHeight: 0, maxHeight: .infinity)
        .overlay {
            PaneResizeHandleView(
                isCollapsed: coordinator.isSidebarCollapsed,
                isSuspended: isMainWorkspaceOverlayPresented,
                onHoverChanged: { hovering in
                    if isSidebarDividerHovered != hovering {
                        isSidebarDividerHovered = hovering
                    }
                },
                onDragBegan: {
                    isDraggingSidebarDivider = true
                    sidebarDragStartedCollapsed = coordinator.isSidebarCollapsed
                    sidebarDragStartWidth = coordinator.isSidebarCollapsed
                        ? AppCoordinatorStore.collapsedSidebarWidth
                        : effectiveExpandedSidebarWidth
                },
                onDragChanged: { deltaX in
                    let inspectorVisibleForClamp = coordinator.isInspectorVisible && coordinator.selectedDestination != .pinterest && coordinator.selectedDestination != .moodboardsHome
                    if sidebarDragStartedCollapsed {
                        if deltaX >= 40 {
                            if coordinator.isSidebarCollapsed {
                                coordinator.isSidebarCollapsed = false
                            }
                            let raw = AppCoordinatorStore.collapsedSidebarWidth + deltaX
                            liveDraggedSidebarWidth = AppCoordinatorStore.clampedSidebarWidth(
                                raw,
                                windowWidth: windowContentWidth,
                                isInspectorVisible: inspectorVisibleForClamp,
                                inspectorWidth: effectiveInspectorWidth
                            )
                        } else {
                            if !coordinator.isSidebarCollapsed {
                                coordinator.isSidebarCollapsed = true
                            }
                            liveDraggedSidebarWidth = nil
                        }
                        return
                    }
                    let raw = sidebarDragStartWidth + deltaX
                    liveDraggedSidebarWidth = AppCoordinatorStore.clampedSidebarWidth(
                        raw,
                        windowWidth: windowContentWidth,
                        isInspectorVisible: inspectorVisibleForClamp,
                        inspectorWidth: effectiveInspectorWidth
                    )
                },
                onDragEnded: {
                    if !coordinator.isSidebarCollapsed, let finalWidth = liveDraggedSidebarWidth {
                        coordinator.sidebarWidth = finalWidth
                    }
                    liveDraggedSidebarWidth = nil
                    sidebarDragStartedCollapsed = false
                    isDraggingSidebarDivider = false
                },
                onDoubleClick: {
                    guard !coordinator.isSidebarCollapsed else { return }
                    let target = AppCoordinatorStore.clampedSidebarWidth(
                        AppCoordinatorStore.defaultSidebarWidth,
                        windowWidth: windowContentWidth,
                        isInspectorVisible: coordinator.isInspectorVisible && coordinator.selectedDestination != .pinterest,
                        inspectorWidth: effectiveInspectorWidth
                    )
                    withAnimation(CharkleMotion.accessible(CharkleMotion.drawerEase, reduced: reduceMotion)) {
                        liveDraggedSidebarWidth = nil
                        coordinator.sidebarWidth = target
                    }
                }
            )
            .frame(width: 9)
        }
        .animation(CharkleMotion.accessible(CharkleMotion.hoverPress, reduced: reduceMotion), value: isSidebarDividerHovered)
        .animation(CharkleMotion.accessible(CharkleMotion.hoverPress, reduced: reduceMotion), value: isDraggingSidebarDivider)
    }

    var inspectorResizeDivider: some View {
        ZStack {
            Rectangle()
                .fill(CharkleTheme.hairline(for: colorScheme))
                .frame(width: 1)

            if isDraggingInspectorDivider || isInspectorDividerHovered {
                Rectangle()
                    .fill(
                        isDraggingInspectorDivider
                            ? activeAccent.opacity(0.75)
                            : Color.primary.opacity(colorScheme == .dark ? 0.24 : 0.16)
                    )
                    .frame(width: 2)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: 1)
        .frame(minHeight: 0, maxHeight: .infinity)
        .overlay {
            PaneResizeHandleView(
                isSuspended: isMainWorkspaceOverlayPresented,
                onHoverChanged: { hovering in
                    if isInspectorDividerHovered != hovering {
                        isInspectorDividerHovered = hovering
                    }
                },
                onDragBegan: {
                    isDraggingInspectorDivider = true
                    inspectorDragStartWidth = effectiveInspectorWidth
                },
                onDragChanged: { deltaX in
                    let sidebarOccupied: CGFloat = isSidebarVisible ? (effectiveSidebarTargetWidth + 1) : 0
                    let raw = inspectorDragStartWidth - deltaX
                    liveDraggedInspectorWidth = AppCoordinatorStore.clampedInspectorWidth(
                        raw,
                        windowWidth: windowContentWidth,
                        sidebarOccupiedWidth: sidebarOccupied
                    )
                },
                onDragEnded: {
                    if let finalWidth = liveDraggedInspectorWidth {
                        coordinator.inspectorWidth = finalWidth
                    }
                    liveDraggedInspectorWidth = nil
                    isDraggingInspectorDivider = false
                },
                onDoubleClick: {
                    let sidebarOccupied: CGFloat = isSidebarVisible ? (effectiveSidebarTargetWidth + 1) : 0
                    let target = AppCoordinatorStore.clampedInspectorWidth(
                        AppCoordinatorStore.defaultInspectorWidth,
                        windowWidth: windowContentWidth,
                        sidebarOccupiedWidth: sidebarOccupied
                    )
                    withAnimation(CharkleMotion.accessible(CharkleMotion.drawerEase, reduced: reduceMotion)) {
                        liveDraggedInspectorWidth = nil
                        coordinator.inspectorWidth = target
                    }
                }
            )
            .frame(width: 9)
        }
        .animation(CharkleMotion.accessible(CharkleMotion.hoverPress, reduced: reduceMotion), value: isInspectorDividerHovered)
        .animation(CharkleMotion.accessible(CharkleMotion.hoverPress, reduced: reduceMotion), value: isDraggingInspectorDivider)
    }
}

/// Native AppKit split-divider handle providing rock-steady `resizeLeftRight` / `resizeRight` cursor rects,
/// screen-space delta tracking (zero SwiftUI layout-feedback jitter), double-click default reset,
/// and optional drag-right-to-expand from a collapsed icon rail.
struct PaneResizeHandleView: NSViewRepresentable {
    var isCollapsed: Bool = false
    var isSuspended: Bool = false
    let onHoverChanged: (Bool) -> Void
    let onDragBegan: () -> Void
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> PaneResizeHandleNSView {
        let view = PaneResizeHandleNSView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: PaneResizeHandleNSView, context: Context) {
        let collapsedChanged = nsView.isCollapsed != isCollapsed
        let suspendedChanged = nsView.isSuspended != isSuspended
        nsView.isCollapsed = isCollapsed
        nsView.isSuspended = isSuspended
        nsView.onHoverChanged = onHoverChanged
        nsView.onDragBegan = onDragBegan
        nsView.onDragChanged = onDragChanged
        nsView.onDragEnded = onDragEnded
        nsView.onDoubleClick = onDoubleClick
        if suspendedChanged {
            if isSuspended {
                nsView.cancelActiveInteractionForSuspension()
            }
            nsView.updateTrackingAreas()
        }
        if collapsedChanged || suspendedChanged {
            nsView.window?.invalidateCursorRects(for: nsView)
        }
    }
}

final class PaneResizeHandleNSView: NSView {
    var isCollapsed: Bool = false
    var isSuspended: Bool = false
    var onHoverChanged: ((Bool) -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragChanged: ((CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    private var trackingAreaRef: NSTrackingArea?
    private var isDragging = false
    private var dragStartScreenX: CGFloat = 0

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { !isSuspended }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if isSuspended { return nil }
        return super.hitTest(point)
    }

    func cancelActiveInteractionForSuspension() {
        if isDragging {
            isDragging = false
            NSCursor.pop()
            onDragEnded?()
        }
        onHoverChanged?(false)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard !isSuspended else { return }
        addCursorRect(bounds, cursor: isCollapsed ? .resizeRight : .resizeLeftRight)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
            trackingAreaRef = nil
        }
        guard !isSuspended else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isSuspended else { return }
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        if !isDragging {
            onHoverChanged?(false)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard !isSuspended else { return }
        if !isCollapsed && event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        isDragging = true
        dragStartScreenX = NSEvent.mouseLocation.x
        NSCursor.resizeLeftRight.push()
        onDragBegan?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        let deltaX = NSEvent.mouseLocation.x - dragStartScreenX
        onDragChanged?(deltaX)
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        NSCursor.pop()
        onDragEnded?()
        let local = convert(event.locationInWindow, from: nil)
        onHoverChanged?(bounds.contains(local))
        window?.invalidateCursorRects(for: self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && isDragging {
            isDragging = false
            NSCursor.pop()
            onDragEnded?()
        }
        super.viewWillMove(toWindow: newWindow)
    }
}
