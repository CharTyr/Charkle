import AVFoundation
import AVKit
import CharkleCore
import PDFKit
import SwiftUI
import UIKit
import WebKit

/// Transient non-destructive preview transform state (rotation & mirroring), matching macOS Quick Look.
struct PreviewTransformState: Equatable {
    var rotationDegrees: Double = 0
    var flipHorizontal: Bool = false
    var flipVertical: Bool = false

    var displayRotationDegrees: Int {
        let raw = Int(rotationDegrees.rounded()) % 360
        return raw < 0 ? raw + 360 : raw
    }

    var hasActiveTransform: Bool {
        displayRotationDegrees != 0 || flipHorizontal || flipVertical
    }

    mutating func rotate(by delta: Double) {
        rotationDegrees += delta
    }

    mutating func reset() {
        rotationDegrees = 0
        flipHorizontal = false
        flipVertical = false
    }

    /// Keeps 90°/270° rotated images comfortably inside the stage bounds without edge clipping.
    func quarterTurnFitScale(for imageSize: CGSize, in viewport: CGSize) -> CGFloat {
        guard displayRotationDegrees == 90 || displayRotationDegrees == 270 else { return 1.0 }
        let availW = max(120, viewport.width)
        let availH = max(120, viewport.height)
        let naturalRatio = imageSize.height > 0 ? (imageSize.width / imageSize.height) : 1.0
        let fittedW: CGFloat
        let fittedH: CGFloat
        if availW / availH > naturalRatio {
            fittedH = availH
            fittedW = fittedH * naturalRatio
        } else {
            fittedW = availW
            fittedH = fittedW / naturalRatio
        }
        let scale = min(availW / max(1, fittedH), availH / max(1, fittedW))
        return max(0.25, min(1.0, scale))
    }
}

/// iOS Photos-inspired full-screen Quick Look viewer:
/// - Non-overlapping vertical layout (`top bar` -> `unobstructed media stage` -> `filmstrip scrubber` -> `3-part floating bottom bar`),
///   so controls NEVER cover the bottom of portrait/vertical artwork.
/// - Single-tap toggles immersive edge-to-edge full-screen viewing.
/// - Expandable inline mini-bars for Rating (`★`) and Rotation/Mirroring (`左旋 / 右旋 / 水平翻转 / 上下翻转 / 还原`).
struct AssetDetailView: View {
    enum DetailInspectorTab: String, CaseIterable {
        case info = "信息"
        case similar = "相似素材"
    }

    private enum ActiveUtilityDrawer: Equatable {
        case rating
        case transform
    }

    @Bindable var store: MobileAppStore
    let initialAsset: AssetRecord
    let allAssets: [AssetRecord]
    let initialInspectorTab: DetailInspectorTab
    let openInspectorImmediately: Bool
    let initialDocumentMode: MobileDocumentStageMode
    let initialDiffComparePair: (baseID: UUID, targetID: UUID)?
    let onCurrentAssetChanged: (UUID) -> Void
    let onFilterByColor: (String) -> Void
    let onFilterByTag: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var pageAssets: [AssetRecord]
    @State private var pageIndexByID: [UUID: Int]
    @State private var localHydratedAssets: [UUID: AssetRecord] = [:]
    @State private var currentAssetID: UUID
    @State private var pagedAssetID: UUID?
    @State private var isInspectorVisible: Bool
    @State private var isCompactInspectorPresented: Bool
    @State private var selectedInspectorTab: DetailInspectorTab
    @State private var shareFileURL: URL?
    @State private var isPreparingShare = false
    @State private var isPreparingOpenIn = false
    @State private var openInFileURL: URL?
    @State private var previewTransform = PreviewTransformState()
    @State private var isChromeVisible: Bool = true
    @State private var activeUtilityDrawer: ActiveUtilityDrawer? = nil
    @State private var confirmPermanentDelete: Bool = false
    @State private var isMediaStageZoomed: Bool = false
    @State private var isDocumentInteractionBlockingPaging: Bool = false

    private var isCurrentAssetZoomed: Bool {
        isMediaStageZoomed || isDocumentInteractionBlockingPaging
    }

    /// Compare is live only while the current stack still has two comparable versions; a split or
    /// deleted version drops it everywhere at once (rendering, paging lock, Esc, navigation).
    private var isVisualComparing: Bool {
        visualComparePair != nil
            && MobileVisualVersionCompareView.supportsVisualCompare(
                currentAsset,
                siblingCount: store.stackMembers(for: currentAsset).count
            )
    }

    /// Paging stays locked while comparing versions so a drag on the curtain never flips the page.
    private var isPagingLocked: Bool {
        isCurrentAssetZoomed || isVisualComparing || clipStudio.isScrubbing
    }

    private var currentClipCount: Int {
        currentAsset.videoClipAnnotations.count
    }

    /// The iPad workbench sits under the stage (never in cinema or compare, never over the video).
    private var showsInlineClipStudio: Bool {
        !isCompactLayout && currentAsset.supportsVideoClipStudio && !isVisualComparing && !isCinemaMode
            && (clipStudioPreference ?? (currentClipCount > 0 || clipStudio.isEditing))
    }

    /// Opens the workbench: inline on iPad, as a half-height sheet on iPhone.
    private func revealClipStudio() {
        if isCompactLayout {
            isClipStudioSheetPresented = true
        } else {
            withAnimation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion)) {
                clipStudioPreference = true
            }
        }
    }

    private func handleInspectorClipAction(_ action: MobileInspectorClipAction) {
        switch action {
        case .play(let clip):
            if isCompactLayout { isCompactInspectorPresented = false }
            clipStudio.play(clip, bridge: playbackBridge)
        case .toggleLoop(let clip):
            if isCompactLayout { isCompactInspectorPresented = false }
            clipStudio.toggleLoop(clip, bridge: playbackBridge)
        case .edit(let clip):
            clipStudio.beginEditing(clip)
            presentClipStudioAfterInspector()
        case .create:
            clipStudio.beginNewClip(at: playbackBridge.currentTimeSeconds, duration: playbackBridge.durationSeconds)
            presentClipStudioAfterInspector()
        }
    }

    private func presentClipStudioAfterInspector() {
        guard isCompactLayout, isCompactInspectorPresented else {
            revealClipStudio()
            return
        }
        isCompactInspectorPresented = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            isClipStudioSheetPresented = true
        }
    }
    @State private var documentStageMode: MobileDocumentStageMode
    @State private var externalDiffTrigger: MobileDiffLaunchRequest? = nil
    @State private var isMergeStackSheetPresented: Bool = false
    @State private var isMoveFolderSheetPresented: Bool = false
    @State private var preferLongStripFitWidth: Bool = true
    @State private var isInspectorTextFocused: Bool = false
    /// Playback control for the active page's player (clip tools, frame capture, range playback).
    @State private var playbackBridge = MobileVideoPlaybackBridge()
    /// The page's playback lease: swapped on every page change, released when the detail closes.
    @State private var playbackLeaseToken: UUID?
    @State private var playbackLeaseAssetID: UUID?
    /// Bumped on every lease request and when the detail closes; a lease that returns for an older
    /// generation (or after the detail closed) is handed straight back.
    @State private var playbackLeaseGeneration = 0
    @State private var isDetailOnScreen = false
    /// Set while this page releases its own local video so the stage unmounts the player first.
    @State private var releasingPlaybackAssetID: UUID?
    /// Session-only manual preview mode; kept across pages only while the format rule agrees.
    @State private var quickLookModeOverride: QuickLookPreviewMode?
    @State private var quickLookOverrideBaseline: QuickLookPreviewMode?
    /// Non-document version compare (并排 / 卷帘), kept apart from the document diff mode.
    @State private var visualComparePair: MobileVisualComparePair?
    /// Clip studio state shared by the inline iPad workbench, the iPhone sheet, the inspector and I / O / L.
    @State private var clipStudio = MobileClipStudioModel()
    /// iPad inline workbench: `nil` follows the default (open when the video has clips).
    @State private var clipStudioPreference: Bool?
    @State private var isClipStudioSheetPresented = false
    /// Bookmark whose video is being downloaded through the quality picker.
    @State private var videoDownloadAsset: AssetRecord?

    init(
        store: MobileAppStore,
        initialAsset: AssetRecord,
        allAssets: [AssetRecord],
        initialInspectorTab: DetailInspectorTab = .info,
        openInspectorImmediately: Bool = false,
        initialDocumentMode: MobileDocumentStageMode = .read,
        initialDiffComparePair: (baseID: UUID, targetID: UUID)? = nil,
        onCurrentAssetChanged: @escaping (UUID) -> Void = { _ in },
        onFilterByColor: @escaping (String) -> Void,
        onFilterByTag: @escaping (String) -> Void
    ) {
        self.store = store
        self.initialAsset = initialAsset
        self.allAssets = allAssets
        self.initialInspectorTab = initialInspectorTab
        self.openInspectorImmediately = openInspectorImmediately
        self.initialDocumentMode = initialDocumentMode
        self.initialDiffComparePair = initialDiffComparePair
        self.onCurrentAssetChanged = onCurrentAssetChanged
        self.onFilterByColor = onFilterByColor
        self.onFilterByTag = onFilterByTag
        let seeded = allAssets.isEmpty ? [initialAsset] : allAssets
        var lookup: [UUID: Int] = Dictionary(minimumCapacity: seeded.count)
        for (idx, item) in seeded.enumerated() {
            lookup[item.id] = idx
        }
        _pageAssets = State(initialValue: seeded)
        _pageIndexByID = State(initialValue: lookup)
        _currentAssetID = State(initialValue: initialAsset.id)
        _pagedAssetID = State(initialValue: initialAsset.id)
        _selectedInspectorTab = State(initialValue: initialInspectorTab)
        _isInspectorVisible = State(initialValue: true)
        _isCompactInspectorPresented = State(initialValue: openInspectorImmediately)
        // Gallery「对比版本差异」on a non-document stack opens the visual compare, never the text diff.
        if initialDocumentMode == .diff, initialAsset.mediaKind != .document {
            let siblings = store.stackMembers(for: initialAsset)
            let pair = initialDiffComparePair
                ?? (siblings.count >= 2 ? (siblings[siblings.count - 2].id, siblings[siblings.count - 1].id) : nil)
            _documentStageMode = State(initialValue: .read)
            _visualComparePair = State(initialValue: pair.map {
                MobileVisualComparePair(
                    groupID: initialAsset.richMetadata?.versionStack?.groupID,
                    baseID: $0.baseID,
                    targetID: $0.targetID,
                    launchID: UUID()
                )
            })
        } else {
            _documentStageMode = State(initialValue: initialDocumentMode)
        }
    }

    private var orderedAssets: [AssetRecord] {
        pageAssets
    }

    private var currentAssetIndex: Int? {
        pageIndexByID[currentAssetID]
    }

    private var currentAsset: AssetRecord {
        if let live = store.liveAsset(id: currentAssetID) {
            return live
        }
        if let hydrated = localHydratedAssets[currentAssetID] {
            return hydrated
        }
        if let idx = currentAssetIndex, idx < orderedAssets.count {
            return orderedAssets[idx]
        }
        return initialAsset
    }

    private var isCurrentAssetLongStrip: Bool {
        guard !currentAsset.isGitHubRepo,
              !currentAsset.isSocialPost,
              currentAsset.mediaKind == .image || currentAsset.mediaKind == .designFile,
              currentAsset.pixelWidth > 0,
              currentAsset.pixelHeight >= 1_600 else {
            return false
        }
        return Double(currentAsset.pixelHeight) / Double(currentAsset.pixelWidth) >= 2.2
    }

    private var isCompactLayout: Bool {
        horizontalSizeClass != .regular
    }

    private var ruleQuickLookMode: QuickLookPreviewMode {
        store.quickLookMode(for: currentAsset)
    }

    private var isCinemaMode: Bool {
        (quickLookModeOverride ?? ruleQuickLookMode) == .cinema
    }

    /// iPhone cinema hides the bars entirely; iPad cinema keeps the top bar until it is collapsed.
    private var showsChrome: Bool {
        isChromeVisible && !(isCompactLayout && isCinemaMode)
    }

    private var showsInspectorPane: Bool {
        horizontalSizeClass == .regular && isInspectorVisible && isChromeVisible && !isCinemaMode
    }

    /// Players and web cards swallow taps, so an escape hatch must stay on screen whenever the bars are hidden.
    private var needsFloatingEscape: Bool {
        !showsChrome && (isCinemaMode || !supportsVisualTransform) && !isVisualComparing
    }

    private var supportsVisualTransform: Bool {
        !currentAsset.isGitHubRepo
            && !currentAsset.isSocialPost
            && (currentAsset.mediaKind == .image
                || currentAsset.mediaKind == .designFile
                || currentAsset.mediaKind == .animatedImage)
    }

    var body: some View {
        ZStack {
            (showsChrome && !isCinemaMode ? MobileTheme.galleryGround(for: colorScheme) : Color.black)
                .ignoresSafeArea()
                .animation(MobileMotion.accessible(MobileMotion.enterSm, reduced: reduceMotion), value: showsChrome)
                .animation(MobileMotion.accessible(MobileMotion.enterSm, reduced: reduceMotion), value: isCinemaMode)

            if showsChrome && !isCinemaMode {
                MobileTheme.ambientTint(from: currentAsset.dominantColors.first?.hex, scheme: colorScheme)
                    .ignoresSafeArea()
            }

            HStack(spacing: 0) {
                // Unobstructed iOS Photos-style vertical stack: top bar -> pure media stage -> filmstrip -> bottom 3-part bar
                VStack(spacing: 0) {
                    if showsChrome {
                        topBar
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    mediaPager
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()

                    if showsInlineClipStudio {
                        MobileVideoClipStudioView(
                            store: store,
                            asset: currentAsset,
                            model: clipStudio,
                            bridge: playbackBridge,
                            layout: .inline,
                            onClose: {
                                withAnimation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion)) {
                                    clipStudio.cancelEditing()
                                    clipStudioPreference = false
                                }
                            }
                        )
                        .frame(maxWidth: 760)
                        .padding(.horizontal, 14)
                        .padding(.top, 8)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    if showsChrome && !isCinemaMode {
                        VStack(spacing: 8) {
                            if let drawer = activeUtilityDrawer {
                                utilitySubBar(for: drawer)
                                    .padding(.horizontal, 14)
                                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                            }

                            if orderedAssets.count > 1 && !isVisualComparing {
                                AssetFilmstripScrubber(
                                    assets: orderedAssets,
                                    selectedID: $currentAssetID,
                                    thumbnails: store.thumbnails
                                )
                            }

                            photosBottomBar
                                .padding(.horizontal, 16)
                                .padding(.bottom, 6)
                        }
                        .padding(.top, 6)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .animation(MobileMotion.accessible(MobileMotion.enterSm, reduced: reduceMotion), value: showsChrome)
                .animation(MobileMotion.accessible(MobileMotion.enterSm, reduced: reduceMotion), value: isCinemaMode)
                .animation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion), value: activeUtilityDrawer)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // iPad side-by-side 320pt Inspector (collapsed in cinema mode)
                if showsInspectorPane {
                    Divider()
                    DetailInspectorPanel(
                        store: store,
                        asset: currentAsset,
                        selectedTab: $selectedInspectorTab,
                        isTextFieldFocused: $isInspectorTextFocused,
                        onSelectAsset: { nextID in
                            navigateToAsset(id: nextID)
                        },
                        onOpenDiffPair: { baseID, targetID in
                            openDiffPair(baseID: baseID, targetID: targetID)
                        },
                        onRequestMergeSheet: {
                            isMergeStackSheetPresented = true
                        },
                        onFilterByColor: onFilterByColor,
                        onFilterByTag: onFilterByTag,
                        onDismissDetail: { dismiss() },
                        onTitleSaved: handleSavedTitle,
                        onReleaseLocalVideo: releaseCurrentVideoFromDetail,
                        clipStudio: clipStudio,
                        onClipAction: handleInspectorClipAction,
                        onRequestVideoDownload: { videoDownloadAsset = currentAsset }
                    )
                    .frame(width: 320)
                    .background(MobileTheme.inspectorBackground(for: colorScheme))
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(MobileMotion.accessible(MobileMotion.drawerEase, reduced: reduceMotion), value: showsInspectorPane)
        }
        .overlay(alignment: .top) {
            if needsFloatingEscape {
                floatingEscapeBar
                    .transition(.opacity)
            }
        }
        .background(keyboardShortcutsBridge)
        .statusBarHidden(!showsChrome)
        .interactiveDismissDisabled(isCurrentAssetZoomed)
        .background(ZoomDismissCoordinatorBridge(isZoomedOrZooming: isCurrentAssetZoomed))
        .sheet(isPresented: $isClipStudioSheetPresented, onDismiss: {
            if !clipStudio.isSaving { clipStudio.cancelEditing() }
        }) {
            ScrollView {
                MobileVideoClipStudioView(
                    store: store,
                    asset: currentAsset,
                    model: clipStudio,
                    bridge: playbackBridge,
                    layout: .sheet,
                    onClose: { isClipStudioSheetPresented = false }
                )
            }
            .scrollDismissesKeyboard(.interactively)
            // The video stays visible and playable above the half-height sheet while editing.
            .presentationDetents([.fraction(0.5), .large])
            .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.5)))
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $videoDownloadAsset) { target in
            MobileVideoDownloadSheet(store: store, asset: target)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isMergeStackSheetPresented) {
            NavigationStack {
                MergeIntoVersionStackSheet(
                    store: store,
                    sourceAssets: [currentAsset],
                    onDone: { isMergeStackSheetPresented = false }
                )
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isMoveFolderSheetPresented) {
            NavigationStack {
                HierarchicalFolderPickerSheet(
                    title: "移动到文件夹",
                    folderTree: store.folderTree,
                    currentFolderID: currentAsset.folderID,
                    onPick: { folderID, folderName in
                        let id = currentAsset.id
                        isMoveFolderSheetPresented = false
                        Task {
                            await store.patchAssets(
                                AssetBatchPatch(
                                    assetIDs: [id],
                                    folderAssignment: folderID.map { .folder($0) } ?? .inbox
                                ),
                                successToast: folderID == nil ? "已移回收件箱" : "已归档到「\(folderName)」"
                            )
                        }
                    }
                )
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isCompactInspectorPresented) {
            NavigationStack {
                DetailInspectorPanel(
                    store: store,
                    asset: currentAsset,
                    selectedTab: $selectedInspectorTab,
                    isTextFieldFocused: $isInspectorTextFocused,
                    onSelectAsset: { nextID in
                        isCompactInspectorPresented = false
                        navigateToAsset(id: nextID)
                    },
                    onOpenDiffPair: { baseID, targetID in
                        isCompactInspectorPresented = false
                        openDiffPair(baseID: baseID, targetID: targetID)
                    },
                    onRequestMergeSheet: {
                        isCompactInspectorPresented = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            isMergeStackSheetPresented = true
                        }
                    },
                    onFilterByColor: { hex in
                        isCompactInspectorPresented = false
                        onFilterByColor(hex)
                    },
                    onFilterByTag: { tag in
                        isCompactInspectorPresented = false
                        onFilterByTag(tag)
                    },
                    onDismissDetail: {
                        isCompactInspectorPresented = false
                        dismiss()
                    },
                    onTitleSaved: handleSavedTitle,
                    onReleaseLocalVideo: {
                        isCompactInspectorPresented = false
                        releaseCurrentVideoFromDetail()
                    },
                    clipStudio: clipStudio,
                    onClipAction: handleInspectorClipAction,
                    onRequestVideoDownload: {
                        isCompactInspectorPresented = false
                        let target = currentAsset
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            videoDownloadAsset = target
                        }
                    }
                )
                .navigationTitle("素材信息")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { isCompactInspectorPresented = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .mobileTitleFileRenameConfirmation(
                store: store, enabled: isCompactInspectorPresented, onRenamed: rememberUpdatedAsset
            )
        }
        .sheet(isPresented: Binding(
            get: { shareFileURL != nil },
            set: { if !$0 { shareFileURL = nil } }
        )) {
            if let shareFileURL {
                ActivityShareSheet(items: [shareFileURL])
            }
        }
        .confirmationDialog(
            "永久删除此素材？",
            isPresented: $confirmPermanentDelete,
            titleVisibility: .visible
        ) {
            Button("永久删除", role: .destructive) {
                let id = currentAsset.id
                Task {
                    // Close the detail only once the asset is really gone.
                    if await store.permanentlyDelete(ids: [id]) {
                        dismiss()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("彻底删除后将无法从回收站恢复。")
        }
        .mobileTitleFileRenameConfirmation(
            store: store, enabled: !isCompactInspectorPresented, onRenamed: rememberUpdatedAsset
        )
        .onChange(of: pagedAssetID) { _, nextID in
            if let nextID, nextID != currentAssetID {
                currentAssetID = nextID
            }
        }
        .onChange(of: currentAssetID) { oldID, nextID in
            openInFileURL = nil
            if pagedAssetID != nextID {
                pagedAssetID = nextID
            }
            if previewTransform.hasActiveTransform {
                previewTransform.reset()
            }
            if isMediaStageZoomed {
                isMediaStageZoomed = false
            }
            if isDocumentInteractionBlockingPaging {
                isDocumentInteractionBlockingPaging = false
            }
            let prevGroup = store.liveAsset(id: oldID)?.richMetadata?.versionStack?.groupID
            let nextGroup = store.liveAsset(id: nextID)?.richMetadata?.versionStack?.groupID
            if prevGroup == nil || prevGroup != nextGroup {
                documentStageMode = .read
                visualComparePair = nil
            }
            preferLongStripFitWidth = true
            playbackBridge.cancelPendingCommands()
            clipStudio.reset(for: nextID, bridge: playbackBridge)
            // A manual cinema / standard choice carries over only while the next format's rule agrees.
            if let baseline = quickLookOverrideBaseline, ruleQuickLookMode != baseline {
                quickLookModeOverride = nil
                quickLookOverrideBaseline = nil
            }
            onCurrentAssetChanged(nextID)
            prefetchAdjacentPreviews(around: nextID)
        }
        .onChange(of: isVisualComparing) { _, comparing in
            if !comparing {
                visualComparePair = nil
            }
        }
        .onAppear {
            prefetchAdjacentPreviews(around: currentAssetID)
            clipStudio.reset(for: currentAssetID, bridge: playbackBridge)
            isDetailOnScreen = true
            if playbackLeaseToken == nil {
                let id = currentAssetID
                Task { await swapPlaybackLease(for: id) }
            }
        }
        .onDisappear {
            isDetailOnScreen = false
            endPlaybackLeaseOnExit()
        }
        .task(id: currentAssetID) {
            await swapPlaybackLease(for: currentAssetID)
        }
        .task(id: currentAssetID) {
            // Defer disk/SQLite metadata hydration & similar queries slightly so rapid
            // horizontal swiping stays locked at 120Hz without main-thread contention.
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            if let hydrated = try? await store.engine.hydrateImageMetadataIfNeeded(id: currentAssetID) {
                localHydratedAssets[hydrated.id] = hydrated
                store.applyHydratedAsset(hydrated)
            }

            if selectedInspectorTab == .similar {
                await store.loadSimilarAssets(for: currentAssetID)
            }
        }
        .task(id: "\(currentAssetID.uuidString)|\(currentAsset.contentHash)|\(currentAsset.isLocalOriginalCached)") {
            // Re-runs when the original changes or becomes local; the probe itself outlives paging.
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            await store.hydrateVideoMetadataIfNeeded(for: currentAssetID)
        }
        .onChange(of: selectedInspectorTab) { _, next in
            if next == .similar {
                Task { await store.loadSimilarAssets(for: currentAssetID) }
            }
        }
    }

    // MARK: - Top Bar (iOS Photos Geometry: Back Circle · Title Pill · More Circle)

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 40, height: 40)
                    .charkleFloatingCapsule()
            }
            .buttonStyle(MobileTactileButtonStyle())
            .accessibilityLabel("返回素材库")

            Spacer(minLength: 4)

            VStack(spacing: 1) {
                Text(currentAsset.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitleText)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(maxWidth: horizontalSizeClass == .regular ? 380 : 220)
            .charkleFloatingCapsule()

            Spacer(minLength: 4)

            if isCinemaMode && !isCompactLayout {
                Button {
                    MobileHaptics.light()
                    withAnimation(MobileMotion.accessible(MobileMotion.enterSm, reduced: reduceMotion)) {
                        isChromeVisible = false
                        activeUtilityDrawer = nil
                    }
                } label: {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 40, height: 40)
                        .charkleFloatingCapsule()
                }
                .buttonStyle(MobileTactileButtonStyle())
                .accessibilityLabel("收起控制栏")
            }

            Button {
                toggleCinemaMode()
            } label: {
                Image(systemName: isCinemaMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isCinemaMode ? MobileTheme.accent(for: colorScheme) : .primary)
                    .frame(width: 40, height: 40)
                    .charkleFloatingCapsule()
            }
            .buttonStyle(MobileTactileButtonStyle())
            .accessibilityLabel(isCinemaMode ? "退出影院模式" : "影院模式")

            Menu {
                if currentAsset.mediaKind != .webBookmark || currentAsset.hasPlayableBoundVideo {
                    Button(
                        isPreparingOpenIn ? "正在准备原文件…" : "用其他应用打开",
                        systemImage: "square.and.arrow.up.on.square"
                    ) {
                        let target = currentAsset
                        Task { await openOriginalInOtherApp(target) }
                    }
                    .disabled(isPreparingOpenIn || openInFileURL != nil)
                }

                Menu("加入情绪板", systemImage: "rectangle.3.group") {
                    ForEach(store.boards) { board in
                        Button(board.title) {
                            Task { await store.addAssets([currentAsset.id], toBoard: board.id) }
                        }
                    }
                    if !store.boards.isEmpty { Divider() }
                    Button("新建情绪板并加入", systemImage: "plus") {
                        let id = currentAsset.id
                        let title = currentAsset.title
                        Task { _ = await store.createMoodboard(title: title, seedAssetIDs: [id]) }
                    }
                }

                Menu("移动到文件夹", systemImage: "folder.badge.plus") {
                    Button {
                        Task {
                            await store.patchAssets(
                                AssetBatchPatch(assetIDs: [currentAsset.id], folderAssignment: .inbox),
                                successToast: "已移回收件箱"
                            )
                        }
                    } label: {
                        Label(
                            currentAsset.folderID == nil ? "收件箱  ✓" : "收件箱",
                            systemImage: "tray"
                        )
                    }
                    if !store.folderTree.isEmpty {
                        Divider()
                        HierarchicalFolderMenuContent(
                            nodes: store.folderTree,
                            currentFolderID: currentAsset.folderID
                        ) { folderID, folderName in
                            Task {
                                await store.patchAssets(
                                    AssetBatchPatch(assetIDs: [currentAsset.id], folderAssignment: .folder(folderID)),
                                    successToast: "已归档到「\(folderName)」"
                                )
                            }
                        }
                        Divider()
                        Button {
                            isMoveFolderSheetPresented = true
                        } label: {
                            Label("按层级浏览并搜索…", systemImage: "list.bullet.indent")
                        }
                    }
                }

                Button("拷贝原图", systemImage: "doc.on.doc") {
                    Task { await store.copyAssetToPasteboard(currentAsset) }
                }

                if currentAsset.supportsSubjectCutout && !currentAsset.isTrashed {
                    let sourceID = currentAsset.id
                    MobileSubjectCutoutMenu(store: store, ids: [sourceID], copyPlacement: .first) { outcome in
                        showSubjectCutoutVersion(outcome, from: sourceID)
                    }
                }

                Divider()

                let siblings = store.stackMembers(for: currentAsset)
                let primaryInStack = store.primaryVersionAsset(for: currentAsset)
                if siblings.count >= 2 {
                    Button("对比版本差异", systemImage: "arrow.left.arrow.right") {
                        let lastTwo = Array(siblings.suffix(2))
                        openDiffPair(baseID: lastTwo[0].id, targetID: lastTwo[1].id)
                    }
                    if primaryInStack.id != currentAsset.id {
                        Button("设为主版本（防误发锁定）", systemImage: "checkmark.seal.fill") {
                            let id = currentAsset.id
                            Task { await store.setPrimaryVersion(assetID: id) }
                        }
                        let curVer = currentAsset.richMetadata?.versionStack?.versionNumber ?? 1
                        Button("分享当前查看版本 (v\(curVer))", systemImage: "square.and.arrow.up.trianglebadge.exclamationmark") {
                            Task { await prepareAndShareOriginal(preferExactAsset: true) }
                        }
                    }
                    Button("拆分为独立素材", systemImage: "square.stack.3d.up.slash", role: .destructive) {
                        let id = currentAsset.id
                        Task { await store.unstackAsset(assetID: id) }
                    }
                }
                Button("合并版本…", systemImage: "arrow.triangle.merge") {
                    isMergeStackSheetPresented = true
                }

                Divider()

                Button(
                    currentAsset.pinnedOffline ? "取消始终保留在本地" : "始终保留在本地",
                    systemImage: currentAsset.pinnedOffline ? "icloud" : "arrow.down.circle"
                ) {
                    let next = !currentAsset.pinnedOffline
                    Task {
                        await store.patchAssets(
                            AssetBatchPatch(assetIDs: [currentAsset.id], pinnedOffline: next),
                            successToast: next ? "已置顶离线原图" : "已取消离线置顶"
                        )
                    }
                }

                Button("查找相似素材", systemImage: "sparkle.magnifyingglass") {
                    selectedInspectorTab = .similar
                    if horizontalSizeClass == .regular {
                        isInspectorVisible = true
                    } else {
                        isCompactInspectorPresented = true
                    }
                }

                Button("AI 重新打标", systemImage: "sparkles") {
                    Task { await store.retagAssets([currentAsset.id]) }
                }
                .disabled(store.isEnrichingTags)

                if let post = currentAsset.richMetadata?.socialPost, (!post.effectiveAttachments.isEmpty || post.isZeroDownloadVideoBookmark) {
                    let attachments = post.effectiveAttachments
                    Divider()
                    if post.isZeroDownloadVideoBookmark {
                        bookmarkVideoMenuEntries
                    } else {
                        Button {
                            let target = currentAsset
                            Task { _ = await store.extractAllMediaFromSocialPost(postAsset: target) }
                        } label: {
                            Label("全部提取为独立素材（\(attachments.count) 项）", systemImage: "square.and.arrow.down.on.square")
                        }
                        .disabled(store.isExtractingSocialMedia)
                    }

                    if !post.isZeroDownloadVideoBookmark && attachments.count > 1 {
                        Menu("逐项提取帖子媒体", systemImage: "photo.on.rectangle") {
                            ForEach(Array(attachments.enumerated()), id: \.offset) { idx, attachment in
                                Button {
                                    let target = currentAsset
                                    Task {
                                        _ = await store.extractMediaFromSocialPost(
                                            postAsset: target,
                                            attachment: attachment,
                                            index: idx
                                        )
                                    }
                                } label: {
                                    Label(
                                        "提取第 \(idx + 1) 个\(attachment.kind.localizedLabel)为独立素材",
                                        systemImage: attachment.kind == .photo ? "photo" : "film"
                                    )
                                }
                            }
                        }
                        .disabled(store.isExtractingSocialMedia)
                    }
                } else if let web = currentAsset.richMetadata?.webPage, !web.attachments.isEmpty {
                    Divider()
                    if web.hasVideo {
                        bookmarkVideoMenuEntries
                    } else {
                        Button {
                            let target = currentAsset
                            Task { _ = await store.extractAllMediaFromLinkAsset(target) }
                        } label: {
                            Label("提取网页媒体为独立素材（\(web.attachments.count) 项）", systemImage: "square.and.arrow.down.on.square")
                        }
                        .disabled(store.isExtractingSocialMedia)
                    }
                } else if currentAsset.isReleasableBookmarkVideo {
                    Divider()
                    bookmarkVideoMenuEntries
                }

                if let externalURL = currentAsset.externalWebURL {
                    Button("在浏览器打开", systemImage: "safari") {
                        UIApplication.shared.open(externalURL)
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 40, height: 40)
                    .charkleFloatingCapsule()
            }
            .accessibilityLabel("更多操作")
            .background {
                OriginalOpenInMenu(url: openInFileURL) { presented in
                    openInFileURL = nil
                    if !presented {
                        store.showToast("无法打开：原文件不可用", tone: .warning)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// Top-bar menu entries for the current bookmark's in-place video.
    @ViewBuilder
    private var bookmarkVideoMenuEntries: some View {
        if currentAsset.isReleasableBookmarkVideo {
            Button("释放本地视频缓存", systemImage: "icloud.and.arrow.up") {
                releaseCurrentVideoFromDetail()
            }
            .disabled(store.isManagingVideoCache || releasingPlaybackAssetID != nil)
        } else if !currentAsset.hasPlayableBoundVideo {
            Button("下载视频到本地…", systemImage: "arrow.down.circle") {
                videoDownloadAsset = currentAsset
            }
        }
    }

    // MARK: - Cinema Mode Escape Hatch (Always Reachable While Bars Are Hidden)

    private var floatingEscapeBar: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.black.opacity(0.55), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
            }
            .buttonStyle(MobileTactileButtonStyle())
            .accessibilityLabel("返回素材库")

            Spacer(minLength: 4)

            if !isChromeVisible {
                Button {
                    MobileHaptics.light()
                    withAnimation(MobileMotion.accessible(MobileMotion.enterSm, reduced: reduceMotion)) {
                        isChromeVisible = true
                    }
                } label: {
                    Image(systemName: "eye")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(.black.opacity(0.55), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
                }
                .buttonStyle(MobileTactileButtonStyle())
                .accessibilityLabel("显示控制栏")
            }

            if isCinemaMode {
                Button {
                    toggleCinemaMode()
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(.black.opacity(0.55), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
                }
                .buttonStyle(MobileTactileButtonStyle())
                .accessibilityLabel("退出影院模式")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    private func toggleCinemaMode() {
        MobileHaptics.light()
        let next: QuickLookPreviewMode = isCinemaMode ? .fillLeft : .cinema
        withAnimation(MobileMotion.accessible(MobileMotion.enterSm, reduced: reduceMotion)) {
            quickLookModeOverride = next
            quickLookOverrideBaseline = ruleQuickLookMode
            if next == .fillLeft {
                isChromeVisible = true
            }
            activeUtilityDrawer = nil
        }
    }

    // MARK: - Playback Lease & In-Page Release

    /// Hands back the previous page's lease, then protects the new page's original (videos, audio and
    /// bookmarks, before any cloud pull). A lease that comes back after the user already paged away is
    /// returned immediately so fast swiping never leaks one.
    private func swapPlaybackLease(for assetID: UUID) async {
        playbackLeaseGeneration += 1
        let generation = playbackLeaseGeneration
        if let old = playbackLeaseToken {
            playbackLeaseToken = nil
            playbackLeaseAssetID = nil
            await store.endPlaybackLease(old)
        }
        guard isDetailOnScreen else { return }
        let target = store.liveAsset(id: assetID) ?? (assetID == currentAssetID ? currentAsset : nil)
        guard let target, [.video, .audio, .webBookmark].contains(target.mediaKind) else { return }
        let token = await store.beginPlaybackLease(for: assetID)
        guard !Task.isCancelled,
              isDetailOnScreen,
              generation == playbackLeaseGeneration,
              currentAssetID == assetID,
              playbackLeaseToken == nil else {
            await store.endPlaybackLease(token)
            return
        }
        playbackLeaseToken = token
        playbackLeaseAssetID = assetID
    }

    private func endPlaybackLeaseOnExit() {
        // Invalidate any request still in flight so a late lease is returned, not kept.
        playbackLeaseGeneration += 1
        guard let token = playbackLeaseToken else { return }
        playbackLeaseToken = nil
        playbackLeaseAssetID = nil
        Task { await store.endPlaybackLease(token) }
    }

    /// Releasing the video on screen: stop it and hand back this page's own lease first, otherwise Core
    /// would report it as「正在播放」. Other entry points (settings, batch, automatic) keep the protection.
    private func releaseCurrentVideoFromDetail() {
        let id = currentAsset.id
        guard releasingPlaybackAssetID == nil else { return }
        playbackBridge.pause()
        releasingPlaybackAssetID = id
        Task {
            // Give the stage a beat to unmount its player before the file goes away.
            try? await Task.sleep(for: .milliseconds(120))
            if let token = playbackLeaseToken, playbackLeaseAssetID == id {
                playbackLeaseToken = nil
                playbackLeaseAssetID = nil
                await store.endPlaybackLease(token)
            }
            await store.releaseBookmarkLocalVideos(assetIDs: [id], forcePinned: true)
            releasingPlaybackAssetID = nil
            if isDetailOnScreen, currentAssetID == id, playbackLeaseToken == nil {
                await swapPlaybackLease(for: id)
            }
        }
    }

    // MARK: - iOS Photos-Style 3-Part Bottom Bar (Share Circle · Center Pill · Trash Circle)

    private var photosBottomBar: some View {
        let showsCutoutControl = currentAsset.supportsSubjectCutout && !currentAsset.isTrashed
        let compactCutoutBar = isCompactLayout && showsCutoutControl
        let controlWidth: CGFloat = compactCutoutBar && isCurrentAssetLongStrip ? 38 : 44
        return HStack(spacing: compactCutoutBar ? 2 : 14) {
            // Left circle: Share
            Button {
                Task { await prepareAndShareOriginal() }
            } label: {
                Group {
                    if isPreparingShare {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                }
                .frame(width: 46, height: 46)
                .charkleFloatingCapsule()
            }
            .buttonStyle(MobileTactileButtonStyle())
            .disabled(isPreparingShare)
            .accessibilityLabel("分享原图")

            Spacer(minLength: 4)

            // Center floating capsule: Rating · Info · Rotate/Flip Transform
            HStack(spacing: compactCutoutBar ? 3 : 6) {
                Button {
                    MobileHaptics.light()
                    withAnimation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion)) {
                        activeUtilityDrawer = (activeUtilityDrawer == .rating) ? nil : .rating
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: currentAsset.rating > 0 ? "star.fill" : "star")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(
                                currentAsset.rating > 0
                                    ? MobileTheme.starGold
                                    : (activeUtilityDrawer == .rating ? MobileTheme.accent(for: colorScheme) : .primary)
                            )
                        if currentAsset.rating > 0 {
                            Text("\(currentAsset.rating)")
                                .font(.system(size: 12, weight: .bold).monospacedDigit())
                                .foregroundStyle(MobileTheme.starGold)
                        }
                    }
                    .frame(minWidth: controlWidth, minHeight: 38)
                    .padding(.horizontal, currentAsset.rating > 0 ? 4 : 0)
                    .background(
                        activeUtilityDrawer == .rating ? MobileTheme.accentSoft(for: colorScheme) : .clear,
                        in: Capsule()
                    )
                }
                .buttonStyle(MobileTactileButtonStyle())
                .accessibilityLabel("评分")

                Button {
                    MobileHaptics.light()
                    if horizontalSizeClass == .regular {
                        withAnimation(MobileMotion.accessible(MobileMotion.drawerEase, reduced: reduceMotion)) {
                            isInspectorVisible.toggle()
                        }
                    } else {
                        isCompactInspectorPresented = true
                    }
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(
                            (horizontalSizeClass == .regular && isInspectorVisible)
                                ? MobileTheme.accent(for: colorScheme)
                                : .primary
                        )
                        .frame(width: controlWidth, height: 38)
                        .background(
                            (horizontalSizeClass == .regular && isInspectorVisible)
                                ? MobileTheme.accentSoft(for: colorScheme)
                                : .clear,
                            in: Capsule()
                        )
                }
                .buttonStyle(MobileTactileButtonStyle())
                .accessibilityLabel("素材信息与相似")

                if supportsVisualTransform {
                    Button {
                        MobileHaptics.light()
                        withAnimation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion)) {
                            activeUtilityDrawer = (activeUtilityDrawer == .transform) ? nil : .transform
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(
                                previewTransform.hasActiveTransform || activeUtilityDrawer == .transform
                                    ? MobileTheme.accent(for: colorScheme)
                                    : .primary
                            )
                            .frame(width: controlWidth, height: 38)
                            .background(
                                (previewTransform.hasActiveTransform || activeUtilityDrawer == .transform)
                                    ? MobileTheme.accentSoft(for: colorScheme)
                                    : .clear,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(MobileTactileButtonStyle())
                    .accessibilityLabel("旋转与翻转")
                }

                if showsCutoutControl {
                    let sourceID = currentAsset.id
                    MobileSubjectCutoutMenu(
                        store: store, ids: [sourceID], copyPlacement: .first,
                        onFinished: { showSubjectCutoutVersion($0, from: sourceID) }
                    ) {
                        Image(systemName: "person.and.background.dotted")
                            .font(.system(size: 17, weight: .medium))
                            .frame(width: controlWidth, height: 38)
                    }
                    .foregroundStyle(.primary)
                }

                if currentAsset.supportsVideoClipStudio {
                    Button {
                        MobileHaptics.light()
                        if isCompactLayout {
                            isClipStudioSheetPresented = true
                        } else {
                            withAnimation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion)) {
                                clipStudioPreference = !showsInlineClipStudio
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "film.stack")
                                .font(.system(size: 16, weight: .medium))
                            if currentClipCount > 0 {
                                Text("\(currentClipCount)")
                                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                            }
                        }
                        .foregroundStyle(showsInlineClipStudio ? MobileTheme.accent(for: colorScheme) : .primary)
                        .frame(minWidth: 44, minHeight: 38)
                        .padding(.horizontal, currentClipCount > 0 ? 4 : 0)
                        .background(
                            showsInlineClipStudio ? MobileTheme.accentSoft(for: colorScheme) : .clear,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(MobileTactileButtonStyle())
                    .accessibilityLabel("片段（\(currentClipCount)）")
                }

                if isCurrentAssetLongStrip {
                    Button {
                        MobileHaptics.light()
                        preferLongStripFitWidth.toggle()
                    } label: {
                        Image(systemName: preferLongStripFitWidth ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 15.5, weight: .medium))
                            .foregroundStyle(
                                preferLongStripFitWidth ? MobileTheme.accent(for: colorScheme) : .primary
                            )
                            .frame(width: controlWidth, height: 38)
                            .background(
                                preferLongStripFitWidth ? MobileTheme.accentSoft(for: colorScheme) : .clear,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(MobileTactileButtonStyle())
                    .accessibilityLabel(preferLongStripFitWidth ? "切回适配全屏" : "切回长图全宽滚动")
                }
            }
            .padding(.horizontal, compactCutoutBar ? 8 : 10)
            .padding(.vertical, 4)
            .charkleFloatingCapsule()

            Spacer(minLength: 4)

            // Right circle: Trash or Restore
            if currentAsset.isTrashed {
                Button {
                    let id = currentAsset.id
                    Task {
                        await store.patchAssets(
                            AssetBatchPatch(assetIDs: [id], isTrashed: false),
                            successToast: "已放回原处"
                        )
                    }
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(MobileTheme.accent(for: colorScheme))
                        .frame(width: 46, height: 46)
                        .charkleFloatingCapsule()
                }
                .buttonStyle(MobileTactileButtonStyle())
                .accessibilityLabel("从回收站恢复")
            } else {
                Button {
                    let id = currentAsset.id
                    Task {
                        let outcome = await store.patchAssets(
                            AssetBatchPatch(assetIDs: [id], isTrashed: true),
                            successToast: "已移入回收站",
                            actionTitle: "撤销",
                            onAction: {
                                Task {
                                    await store.patchAssets(
                                        AssetBatchPatch(assetIDs: [id], isTrashed: false),
                                        successToast: "已恢复素材"
                                    )
                                }
                            }
                        )
                        if outcome != nil {
                            dismiss()
                        }
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 46, height: 46)
                        .charkleFloatingCapsule()
                }
                .buttonStyle(MobileTactileButtonStyle())
                .accessibilityLabel("移至回收站")
            }
        }
    }

    // MARK: - Inline Expandable Rating / Rotate & Flip Mini-Bar (Never Overlaps Image!)

    @ViewBuilder
    private func utilitySubBar(for drawer: ActiveUtilityDrawer) -> some View {
        switch drawer {
        case .rating:
            HStack(spacing: 10) {
                ForEach(1...5, id: \.self) { star in
                    let filled = star <= currentAsset.rating
                    Button {
                        let target = currentAsset.rating == star ? 0 : star
                        MobileHaptics.light()
                        Task {
                            await store.patchAssets(AssetBatchPatch(assetIDs: [currentAsset.id], rating: target))
                        }
                    } label: {
                        Image(systemName: filled ? "star.fill" : "star")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(filled ? MobileTheme.starGold : MobileTheme.tertiaryInk(for: colorScheme))
                            .frame(width: 34, height: 34)
                            .scaleEffect(star == currentAsset.rating && !reduceMotion ? 1.12 : 1.0)
                    }
                    .buttonStyle(MobileTactileButtonStyle())
                }
                if currentAsset.rating > 0 {
                    Button("清除") {
                        MobileHaptics.light()
                        Task {
                            await store.patchAssets(AssetBatchPatch(assetIDs: [currentAsset.id], rating: 0))
                        }
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                    .padding(.leading, 4)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .charkleFloatingCapsule()

        case .transform:
            HStack(spacing: 6) {
                hudTransformButton("rotate.left", label: "逆时针旋转 90°", isActive: false) {
                    rotatePreview(by: -90)
                }
                .keyboardShortcut("r", modifiers: [.shift])

                hudTransformButton("rotate.right", label: "顺时针旋转 90°", isActive: false) {
                    rotatePreview(by: 90)
                }
                .keyboardShortcut("r", modifiers: [])

                hudTransformButton(
                    "arrow.left.and.right.righttriangle.left.righttriangle.right",
                    label: "水平翻转",
                    isActive: previewTransform.flipHorizontal
                ) {
                    toggleFlip(horizontal: true)
                }
                .keyboardShortcut("h", modifiers: [.shift])

                hudTransformButton(
                    "arrow.up.and.down.righttriangle.up.righttriangle.down",
                    label: "上下翻转",
                    isActive: previewTransform.flipVertical
                ) {
                    toggleFlip(horizontal: false)
                }
                .keyboardShortcut("v", modifiers: [.shift])

                if previewTransform.hasActiveTransform {
                    Button {
                        resetTransform()
                    } label: {
                        HStack(spacing: 4) {
                            if previewTransform.displayRotationDegrees != 0 {
                                Text("\(previewTransform.displayRotationDegrees)°")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .monospacedDigit()
                            }
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(MobileTheme.accentButtonFill(for: colorScheme), in: Capsule())
                    }
                    .buttonStyle(MobileTactileButtonStyle())
                    .keyboardShortcut("0", modifiers: [])
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .charkleFloatingCapsule()
        }
    }

    private func hudTransformButton(
        _ systemName: String,
        label: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(isActive ? .white : .primary)
                .frame(width: 40, height: 34)
                .background(
                    isActive ? MobileTheme.accentButtonFill(for: colorScheme) : .clear,
                    in: Capsule()
                )
        }
        .buttonStyle(MobileTactileButtonStyle())
        .accessibilityLabel(label)
    }

    private func rotatePreview(by delta: Double) {
        MobileHaptics.light()
        withAnimation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion)) {
            previewTransform.rotate(by: delta)
        }
    }

    private func toggleFlip(horizontal: Bool) {
        MobileHaptics.light()
        withAnimation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion)) {
            if horizontal {
                previewTransform.flipHorizontal.toggle()
            } else {
                previewTransform.flipVertical.toggle()
            }
        }
    }

    private func resetTransform() {
        MobileHaptics.light()
        withAnimation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion)) {
            previewTransform.reset()
        }
    }

    private var subtitleText: String {
        var parts: [String] = []
        if let stack = currentAsset.richMetadata?.versionStack {
            let siblings = store.stackMembers(for: currentAsset)
            let isPrimary = store.primaryVersionAsset(for: currentAsset).id == currentAsset.id
            if siblings.count > 1 {
                parts.append(isPrimary ? "v\(stack.versionNumber) 主版" : "v\(stack.versionNumber)/\(siblings.count)")
            } else {
                parts.append("v\(stack.versionNumber)")
            }
        }
        parts.append(currentAsset.displayTypeLabel)
        if let doc = currentAsset.richMetadata?.document {
            if doc.pageCount > 0 {
                parts.append("\(doc.pageCount) 页")
            } else if !doc.sheetNames.isEmpty {
                parts.append("\(doc.sheetNames.count) 表")
            } else if doc.wordCount > 0 {
                parts.append("\(doc.wordCount) 字")
            }
        } else if currentAsset.pixelWidth > 0 && currentAsset.pixelHeight > 0 {
            parts.append("\(currentAsset.pixelWidth) × \(currentAsset.pixelHeight)")
        }
        if currentAsset.fileSizeBytes > 0 {
            parts.append(MobileFormatters.byteCount(currentAsset.fileSizeBytes))
        }
        return parts.joined(separator: "  ")
    }

    private var mediaPager: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(orderedAssets) { asset in
                    let isActive = asset.id == currentAssetID
                    let liveAsset = isActive ? currentAsset : (store.liveAsset(id: asset.id) ?? asset)
                    AssetStageContentView(
                        store: store,
                        asset: liveAsset,
                        transform: isActive ? previewTransform : PreviewTransformState(),
                        isActivePage: isActive,
                        preferLongStripFitWidth: isActive ? preferLongStripFitWidth : true,
                        documentMode: isActive ? documentStageMode : .read,
                        initialComparePair: isActive ? initialDiffComparePair : nil,
                        externalDiffTrigger: isActive ? externalDiffTrigger : nil,
                        onSelectVersionAsset: { selectedVersion in
                            navigateToAsset(id: selectedVersion.id)
                        },
                        onShareURL: { url in
                            shareFileURL = url
                        },
                        onBlockPagingChanged: { blocked in
                            if asset.id == currentAssetID {
                                isDocumentInteractionBlockingPaging = blocked
                            }
                        },
                        onRequestVisualDiff: { baseID, targetID in
                            openDiffPair(baseID: baseID, targetID: targetID)
                        },
                        onZoomInteractionChanged: { zoomed in
                            if asset.id == currentAssetID {
                                isMediaStageZoomed = zoomed
                            }
                        },
                        onSubjectCutoutFinished: { showSubjectCutoutVersion($0, from: asset.id) },
                        onSingleTap: {
                            if isCompactLayout {
                                // iPhone: a tap on the image flips between standard and cinema (black, bars hidden).
                                toggleCinemaMode()
                                return
                            }
                            withAnimation(MobileMotion.accessible(MobileMotion.enterSm, reduced: reduceMotion)) {
                                isChromeVisible.toggle()
                                if !isChromeVisible {
                                    activeUtilityDrawer = nil
                                }
                            }
                        },
                        playbackBridge: playbackBridge,
                        visualComparePair: isActive && isVisualComparing ? visualComparePair : nil,
                        onExitVisualCompare: { visualComparePair = nil },
                        isCinema: isActive && isCinemaMode,
                        isPlaybackSuspended: releasingPlaybackAssetID == asset.id,
                        onReleaseLocalVideo: releaseCurrentVideoFromDetail,
                        onRequestVideoDownload: { videoDownloadAsset = liveAsset }
                    )
                    .containerRelativeFrame([.horizontal, .vertical])
                    .id(asset.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollDisabled(isPagingLocked)
        .scrollPosition(id: $pagedAssetID)
    }

    private var keyboardShortcutsBridge: some View {
        Group {
            Button("") {
                if isInspectorTextFocused {
                    MobileKeyboard.dismiss()
                } else if isVisualComparing {
                    visualComparePair = nil
                } else {
                    dismiss()
                }
            }
            .keyboardShortcut(.escape, modifiers: [])

            if !isInspectorTextFocused && !isCompactInspectorPresented && !isMoveFolderSheetPresented
                && !clipStudio.isTextInputFocused && !isClipStudioSheetPresented {
                Button("") { dismiss() }
                    .keyboardShortcut(.space, modifiers: [])
                if !isVisualComparing {
                    Button("") { stepCurrentAsset(by: -1) }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                    Button("") { stepCurrentAsset(by: 1) }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                }
                Button("") { toggleCinemaMode() }
                    .keyboardShortcut("c", modifiers: [])
                if currentAsset.supportsVideoClipStudio {
                    Button("") {
                        revealClipStudio()
                        clipStudio.markStart(bridge: playbackBridge)
                    }
                    .keyboardShortcut("i", modifiers: [])
                    Button("") {
                        revealClipStudio()
                        clipStudio.markEnd(bridge: playbackBridge)
                    }
                    .keyboardShortcut("o", modifiers: [])
                    Button("") {
                        clipStudio.toggleLoopForShortcut(
                            clips: VideoClipAnnotation.sortedCanonical(currentAsset.videoClipAnnotations),
                            bridge: playbackBridge
                        )
                    }
                    .keyboardShortcut("l", modifiers: [])
                }
            }
            Button("") {
                if isCinemaMode && horizontalSizeClass == .regular {
                    toggleCinemaMode()
                    isInspectorVisible = true
                } else if horizontalSizeClass == .regular {
                    withAnimation(MobileMotion.accessible(MobileMotion.drawerEase, reduced: reduceMotion)) {
                        isInspectorVisible.toggle()
                    }
                } else {
                    isCompactInspectorPresented.toggle()
                }
            }
            .keyboardShortcut("i", modifiers: .command)

            if supportsVisualTransform {
                Button("") { rotatePreview(by: 90) }
                    .keyboardShortcut("r", modifiers: .command)
                Button("") { rotatePreview(by: -90) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("") { toggleFlip(horizontal: true) }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Button("") { toggleFlip(horizontal: false) }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                Button("") { resetTransform() }
                    .keyboardShortcut("0", modifiers: .command)
            }

            ForEach(1...5, id: \.self) { star in
                Button("") {
                    let id = currentAsset.id
                    let target = currentAsset.rating == star ? 0 : star
                    MobileHaptics.light()
                    Task {
                        await store.patchAssets(AssetBatchPatch(assetIDs: [id], rating: target))
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character("\(star)")), modifiers: .command)
            }
        }
        .labelsHidden()
        .frame(width: 0, height: 0)
        .opacity(0.001)
        .accessibilityHidden(true)
    }

    private func stepCurrentAsset(by delta: Int) {
        guard let idx = currentAssetIndex else { return }
        let next = idx + delta
        guard next >= 0, next < orderedAssets.count else { return }
        currentAssetID = orderedAssets[next].id
    }

    private func navigateToAsset(id nextID: UUID) {
        if pageIndexByID[nextID] != nil {
            currentAssetID = nextID
            return
        }
        if let found = store.similarResults.first(where: { $0.asset.id == nextID })?.asset
            ?? store.liveAsset(id: nextID) {
            navigateToAsset(found)
        } else {
            Task {
                if let fetched = try? await store.engine.fetchAsset(id: nextID) {
                    navigateToAsset(fetched)
                }
            }
        }
    }

    private func navigateToAsset(_ asset: AssetRecord) {
        if pageIndexByID[asset.id] == nil {
            pageIndexByID[asset.id] = pageAssets.count
            pageAssets.append(asset)
        }
        currentAssetID = asset.id
        pagedAssetID = asset.id
    }

    private func showSubjectCutoutVersion(_ outcome: SubjectCutoutBatchOutcome, from sourceID: UUID) {
        guard isDetailOnScreen, currentAssetID == sourceID, let asset = outcome.newPrimaryAsset else { return }
        visualComparePair = nil
        navigateToAsset(asset)
    }

    private func prefetchAdjacentPreviews(around assetID: UUID) {
        guard let idx = pageIndexByID[assetID] else { return }
        let assets = orderedAssets
        var ids: [UUID] = []
        ids.reserveCapacity(5)
        for offset in [1, -1, 2, -2] {
            let target = idx + offset
            if target >= 0 && target < assets.count {
                ids.append(assets[target].id)
            }
        }
        if !ids.isEmpty {
            store.thumbnails.prefetch(assetIDs: ids, tier: .preview1400)
        }
    }

    private func openDiffPair(baseID: UUID, targetID: UUID) {
        let siblings = store.stackMembers(for: currentAsset)
        if MobileVisualVersionCompareView.supportsVisualCompare(currentAsset, siblingCount: siblings.count) {
            activeUtilityDrawer = nil
            visualComparePair = MobileVisualComparePair(
                groupID: currentAsset.richMetadata?.versionStack?.groupID,
                baseID: baseID,
                targetID: targetID,
                launchID: UUID()
            )
            return
        }
        documentStageMode = .diff
        externalDiffTrigger = MobileDiffLaunchRequest(baseAssetID: baseID, targetAssetID: targetID)
    }

    private func prepareAndShareOriginal(preferExactAsset: Bool = false) async {
        isPreparingShare = true
        defer { isPreparingShare = false }
        let primary = store.primaryVersionAsset(for: currentAsset)
        if !preferExactAsset && primary.id != currentAsset.id {
            let pVer = primary.richMetadata?.versionStack?.versionNumber ?? 1
            store.showToast("已按防误发保护为您导出主版本 v\(pVer)", tone: .info)
        }
        if let url = await store.shareableOriginalURL(for: currentAsset, preferExactAsset: preferExactAsset) {
            shareFileURL = url
        } else {
            store.showToast("暂无法获取可分享的文件", tone: .warning)
        }
    }

    private func openOriginalInOtherApp(_ asset: AssetRecord) async {
        guard !isPreparingOpenIn, openInFileURL == nil else { return }
        isPreparingOpenIn = true
        defer { isPreparingOpenIn = false }
        let url = try? await store.resolveOriginalURL(for: asset)
        guard isDetailOnScreen, currentAssetID == asset.id else { return }
        guard let url, FileManager.default.isReadableFile(atPath: url.path) else {
            store.showToast("无法打开：原文件不可用", tone: .warning)
            return
        }
        openInFileURL = url
    }

    private func handleSavedTitle(_ asset: AssetRecord) {
        store.applyHydratedAsset(asset)
        rememberUpdatedAsset(asset)
        guard asset.mediaKind != .webBookmark else { return }
        let fileName = asset.originalFileName(forTitle: asset.title)
        guard fileName != asset.fileName else { return }
        let rename = MobileTitleFileRename(assetID: asset.id, title: asset.title, fileName: fileName)
        if store.renameFileWithTitle == .always {
            Task {
                if let updated = await store.renameOriginalFile(rename) {
                    rememberUpdatedAsset(updated)
                }
            }
        } else {
            store.pendingTitleFileRename = rename
        }
    }

    private func rememberUpdatedAsset(_ asset: AssetRecord) {
        localHydratedAssets[asset.id] = asset
    }
}

extension View {
    func mobileTitleFileRenameConfirmation(
        store: MobileAppStore,
        enabled: Bool,
        onRenamed: @escaping (AssetRecord) -> Void = { _ in }
    ) -> some View {
        confirmationDialog(
            "把文件也改名为「\(store.pendingTitleFileRename?.fileName ?? "")」？",
            isPresented: Binding(
                get: { enabled && store.pendingTitleFileRename != nil },
                set: { if !$0, enabled { store.pendingTitleFileRename = nil } }
            ),
            titleVisibility: .visible,
            presenting: enabled ? store.pendingTitleFileRename : nil
        ) { rename in
            Button("重命名文件") {
                Task {
                    if let updated = await store.renameOriginalFile(rename) { onRenamed(updated) }
                }
            }
            Button("总是重命名") {
                store.renameFileWithTitle = .always
                Task {
                    if let updated = await store.renameOriginalFile(rename) { onRenamed(updated) }
                }
            }
            Button("保持原文件名", role: .cancel) {}
        }
    }
}

private struct OriginalOpenInMenu: UIViewControllerRepresentable {
    let url: URL?
    let onFinished: (Bool) -> Void

    func makeUIViewController(context: Context) -> Controller {
        Controller()
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(url: url, onFinished: onFinished)
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.update(url: nil) { _ in }
    }

    final class Controller: UIViewController, UIDocumentInteractionControllerDelegate {
        private var requestedURL: URL?
        private var interaction: UIDocumentInteractionController?
        private var onFinished: ((Bool) -> Void)?

        func update(url: URL?, onFinished: @escaping (Bool) -> Void) {
            self.onFinished = onFinished
            guard requestedURL != url else { return }
            requestedURL = url
            let previous = interaction
            interaction = nil
            previous?.dismissMenu(animated: false)
            if url != nil {
                // Present after SwiftUI finishes updating the menu's anchor view.
                DispatchQueue.main.async { [weak self] in self?.presentIfReady() }
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            presentIfReady()
        }

        private func presentIfReady() {
            guard let requestedURL, interaction == nil, view.window != nil else { return }
            let controller = UIDocumentInteractionController(url: requestedURL)
            controller.delegate = self
            interaction = controller
            if !controller.presentOpenInMenu(from: view.bounds, in: view, animated: true) {
                onFinished?(false)
            }
        }

        func documentInteractionControllerDidDismissOpenInMenu(_ controller: UIDocumentInteractionController) {
            if interaction === controller {
                onFinished?(true)
            }
        }
    }
}

// MARK: - iOS Photos-Style Bottom Filmstrip Scrubber

private struct AssetFilmstripScrubber: View {
    let assets: [AssetRecord]
    @Binding var selectedID: UUID
    let thumbnails: MobileThumbnailCache

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 4) {
                    ForEach(assets) { item in
                        let isSelected = item.id == selectedID
                        Button {
                            MobileHaptics.light()
                            selectedID = item.id
                        } label: {
                            FilmstripThumbCell(
                                asset: item,
                                thumbnails: thumbnails,
                                isSelected: isSelected
                            )
                            .frame(width: isSelected ? 40 : 24, height: 38)
                            .clipShape(RoundedRectangle(cornerRadius: isSelected ? 6 : 3, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: isSelected ? 6 : 3, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? MobileTheme.accent(for: colorScheme) : .clear,
                                        lineWidth: 2
                                    )
                            )
                            .padding(.horizontal, isSelected ? 4 : 0)
                        }
                        .buttonStyle(.plain)
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 40)
            .onAppear {
                proxy.scrollTo(selectedID, anchor: .center)
            }
            .task(id: selectedID) {
                // Brief coalesce so rapid horizontal swiping doesn't queue conflicting
                // ScrollViewReader animations against the main 120Hz pager deceleration.
                try? await Task.sleep(for: .milliseconds(35))
                guard !Task.isCancelled else { return }
                withAnimation(MobileMotion.settleStrong) {
                    proxy.scrollTo(selectedID, anchor: .center)
                }
            }
        }
    }
}

private struct FilmstripThumbCell: View {
    let asset: AssetRecord
    let thumbnails: MobileThumbnailCache
    let isSelected: Bool
    @State private var image: UIImage?

    var body: some View {
        let displayImage = thumbnails.cachedImage(for: asset.id, tier: .grid520) ?? image
        Color(.secondarySystemFill)
            .overlay {
                if let displayImage {
                    Image(uiImage: displayImage)
                        .resizable()
                        .scaledToFill()
                        .mobileAlphaBackdrop(MobileAlphaTransparencyStage.shouldUseAlphaBackdrop(for: asset, uiImage: displayImage))
                }
            }
            .clipped()
            .task(id: "\(asset.id.uuidString)-\(thumbnails.observableRevision(for: asset.id))") {
                if thumbnails.cachedImage(for: asset.id, tier: .grid520) != nil {
                    return
                }
                image = await thumbnails.loadImage(for: asset.id, tier: .grid520)
            }
    }
}

// MARK: - Media Stage Renderer (Image / Video / PDF / Social / GitHub)

private struct AssetStageContentView: View {
    @Bindable var store: MobileAppStore
    let asset: AssetRecord
    let transform: PreviewTransformState
    let isActivePage: Bool
    var preferLongStripFitWidth: Bool = true
    var documentMode: MobileDocumentStageMode = .read
    var initialComparePair: (baseID: UUID, targetID: UUID)? = nil
    var externalDiffTrigger: MobileDiffLaunchRequest? = nil
    let onSelectVersionAsset: (AssetRecord) -> Void
    let onShareURL: (URL) -> Void
    let onBlockPagingChanged: (Bool) -> Void
    let onRequestVisualDiff: (UUID, UUID) -> Void
    let onZoomInteractionChanged: (Bool) -> Void
    let onSubjectCutoutFinished: (SubjectCutoutBatchOutcome) -> Void
    let onSingleTap: () -> Void
    let playbackBridge: MobileVideoPlaybackBridge
    var visualComparePair: MobileVisualComparePair? = nil
    var onExitVisualCompare: () -> Void = {}
    var isCinema: Bool = false
    /// The detail page is releasing this asset's local video: unmount the player so the file is free.
    var isPlaybackSuspended: Bool = false
    var onReleaseLocalVideo: () -> Void = {}
    /// Opens the quality picker (download back onto this bookmark).
    var onRequestVideoDownload: () -> Void = {}

    private enum LocalVideoState: Equatable {
        case idle
        case resolvingCloud
        case ready(URL)
        case failed(String)
    }

    @Environment(\.colorScheme) private var colorScheme
    @State private var image: UIImage?
    @State private var localVideoState: LocalVideoState = .idle
    @State private var localResolveAttempt = 0
    /// `contentHash` for which the user chose「改用在线播放」; a re-bind or release resets it.
    @State private var onlinePlaybackContentHash: String?

    private var prefersOnlinePlayback: Bool {
        onlinePlaybackContentHash == asset.contentHash
    }

    private var usesBoundLocalVideo: Bool {
        asset.hasPlayableBoundVideo && !prefersOnlinePlayback
    }

    private var localVideoTaskKey: String {
        "\(asset.id.uuidString)-\(isActivePage)-\(asset.contentHash)-\(asset.hasLocalVideoOriginal)-\(asset.hasPlayableBoundVideo)-\(localResolveAttempt)"
    }

    private var resolvedStageImage: UIImage? {
        image ?? store.thumbnails.bestCachedPreviewImage(for: asset.id)
    }

    private var shouldUseLongStripFitWidth: Bool {
        guard preferLongStripFitWidth,
              !asset.isGitHubRepo,
              !asset.isSocialPost,
              asset.mediaKind == .image || asset.mediaKind == .designFile else {
            return false
        }
        if asset.pixelWidth > 0 && asset.pixelHeight >= 1_600 {
            return Double(asset.pixelHeight) / Double(asset.pixelWidth) >= 2.2
        }
        if let display = resolvedStageImage, display.size.width > 0 {
            let pxH = display.size.height * display.scale
            let pxW = display.size.width * display.scale
            return pxH >= 1_600 && (pxH / pxW) >= 2.2
        }
        return false
    }

    var body: some View {
        let displayImage = resolvedStageImage
        let siblings = store.stackMembers(for: asset)
        let showsVersionBar = isActivePage && visualComparePair == nil
            && MobileVisualVersionCompareView.supportsVisualCompare(asset, siblingCount: siblings.count)
        VStack(spacing: 0) {
            // Players and cards get the bar above them (never over video controls); images keep it floating.
            if showsVersionBar && !usesZoomableImageStage {
                visualVersionStackBar(siblings: siblings)
                    .padding(.top, 6)
                    .padding(.horizontal, 14)
            }
            stageBody(displayImage: displayImage)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: isActivePage && visualComparePair != nil) { _, comparing in
            onBlockPagingChanged(comparing)
        }
        .task(id: "\(asset.id.uuidString)-\(store.thumbnails.observableRevision(for: asset.id))") {
            // Fast path: load lightweight preview1400 (or grid520 fallback) for immediate display
            if let cachedOrig = store.thumbnails.cachedOriginalImage(for: asset.id) {
                image = cachedOrig
            } else if let preview = await store.thumbnails.loadImage(for: asset.id, tier: .preview1400) {
                image = preview
            } else if let grid = await store.thumbnails.loadImage(for: asset.id, tier: .grid520) {
                image = grid
            }
        }
        .task(id: "\(asset.id.uuidString)-active-\(isActivePage)-\(store.thumbnails.observableRevision(for: asset.id))") {
            guard isActivePage else { return }
            if asset.mediaKind == .image || asset.mediaKind == .designFile {
                if let cachedOrig = store.thumbnails.cachedOriginalImage(for: asset.id) {
                    image = cachedOrig
                    return
                }
                // Wait briefly for horizontal swipe momentum to settle before decoding 2600px original
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                if let orig = await store.thumbnails.loadOriginalImage(for: asset) {
                    image = orig
                }
            }
        }
        .task(id: localVideoTaskKey) {
            await resolveLocalVideo()
        }
    }

    /// The pinch-zoom image stage (images, design files, animations, 3D covers, plain links).
    private var usesZoomableImageStage: Bool {
        guard asset.mediaKind != .video, asset.mediaKind != .document, !asset.hasPlayableBoundVideo,
              asset.richMetadata?.socialPost == nil, asset.richMetadata?.githubRepo == nil else { return false }
        if let web = asset.richMetadata?.webPage, web.hasRichSummary || !web.attachments.isEmpty {
            return false
        }
        return true
    }

    /// Visual version compare is routed first so video / bookmark stacks are never captured by their
    /// own player branch; documents keep their dedicated reader and diff.
    @ViewBuilder
    private func stageBody(displayImage: UIImage?) -> some View {
        Group {
            if isActivePage, let pair = visualComparePair, store.stackMembers(for: asset).count >= 2 {
                MobileVisualVersionCompareView(
                    store: store,
                    siblings: store.stackMembers(for: asset),
                    initialBaseID: pair.baseID,
                    initialTargetID: pair.targetID,
                    onExitCompare: onExitVisualCompare
                )
                .id(pair.launchID)
            } else if asset.mediaKind == .video {
                localVideoSurface(coverImage: displayImage, embedded: false, onPlayOnline: nil)
                    .padding(isCinema ? 0 : 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if asset.mediaKind == .document {
                if isActivePage {
                    MobileDocumentStageView(
                        store: store,
                        asset: asset,
                        initialMode: documentMode,
                        initialComparePair: initialComparePair,
                        externalDiffTrigger: externalDiffTrigger,
                        onSelectVersionAsset: onSelectVersionAsset,
                        onShareURL: onShareURL,
                        onBlockPagingChanged: onBlockPagingChanged
                    )
                } else {
                    ZStack {
                        if let displayImage {
                            Image(uiImage: displayImage)
                                .resizable()
                                .scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous))
                                .padding(12)
                        } else {
                            Image(systemName: MobileTheme.mediaKindSymbol(for: .document))
                                .font(.system(size: 40, weight: .light))
                                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if let post = asset.richMetadata?.socialPost {
                socialPostStage(post, coverImage: displayImage)
            } else if let web = asset.richMetadata?.webPage, web.hasRichSummary || !web.attachments.isEmpty {
                webPageStage(web, coverImage: displayImage)
            } else if asset.hasPlayableBoundVideo {
                // A plain link bookmark with a bound video (often downloaded on another device).
                localVideoSurface(
                    coverImage: displayImage,
                    embedded: false,
                    onPlayOnline: asset.externalWebURL.map { url in { UIApplication.shared.open(url) } },
                    onlineActionTitle: "在原站打开"
                )
                    .padding(isCinema ? 0 : 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let repo = asset.richMetadata?.githubRepo {
                githubRepoStage(repo, coverImage: displayImage)
            } else {
                ZStack(alignment: .top) {
                    ZStack {
                        if let displayImage {
                            ZoomableImageView(
                                image: displayImage,
                                transform: transform,
                                isActivePage: isActivePage,
                                fitWidthMode: shouldUseLongStripFitWidth,
                                alphaBackdropColor: MobileAlphaTransparencyStage.shouldUseAlphaBackdrop(for: asset, uiImage: displayImage)
                                    ? MobileAlphaTransparencyStage.uiPatternColor(isDark: colorScheme == .dark)
                                    : nil,
                                onZoomInteractionChanged: onZoomInteractionChanged,
                                onSingleTap: onSingleTap
                            )
                            .contextMenu {
                                if isActivePage && !asset.isTrashed && asset.supportsSubjectCutout {
                                    MobileSubjectCutoutMenu(
                                        store: store, ids: [asset.id], copyPlacement: .first,
                                        onFinished: onSubjectCutoutFinished
                                    )
                                }
                            }
                        } else {
                            ProgressView("正在加载高清预览…")
                                .font(.system(size: 13))
                                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    let siblings = store.stackMembers(for: asset)
                    if isActivePage && visualComparePair == nil
                        && MobileVisualVersionCompareView.supportsVisualCompare(asset, siblingCount: siblings.count) {
                        visualVersionStackBar(siblings: siblings)
                            .padding(.top, 6)
                            .padding(.horizontal, 14)
                    }
                }
            }
        }
    }

    // MARK: Local-First Video (Local Originals & Bound Bookmark Videos)

    /// Local copy first (synchronous, zero network, works offline); otherwise pull the original from the
    /// cloud backend, surfacing progress and a retry instead of a silent black stage.
    private func resolveLocalVideo() async {
        guard asset.mediaKind == .video || asset.hasPlayableBoundVideo else {
            localVideoState = .idle
            return
        }
        if let cached = store.cachedOriginalURL(for: asset) {
            localVideoState = .ready(cached)
            return
        }
        guard isActivePage, !prefersOnlinePlayback else { return }
        localVideoState = .resolvingCloud
        do {
            let url = try await store.resolveOriginalURL(for: asset)
            guard !Task.isCancelled else { return }
            localVideoState = .ready(url)
        } catch {
            guard !Task.isCancelled else { return }
            localVideoState = .failed(error.localizedDescription)
        }
    }

    @ViewBuilder
    private func localVideoSurface(
        coverImage: UIImage?,
        embedded: Bool,
        onPlayOnline: (() -> Void)?,
        onlineActionTitle: String = "改用在线播放"
    ) -> some View {
        switch localVideoState {
        case .ready(let url) where isActivePage && !isPlaybackSuspended:
            MobileLocalVideoStageView(
                assetID: asset.id,
                videoURL: url,
                isActivePage: isActivePage,
                autoPlay: store.autoPlayVideo,
                bridge: playbackBridge,
                leaseProvider: MobilePlaybackLeaseProvider(store: store, assetID: asset.id),
                embedsCoverButton: embedded,
                onPlayOnline: onPlayOnline,
                onlineActionTitle: onlineActionTitle,
                onSetCoverFrame: { jpegData, ts in
                    _ = await store.updateAssetCoverImage(
                        assetID: asset.id,
                        imageData: jpegData,
                        timestampSeconds: ts
                    )
                },
                onCaptureFailed: {
                    MobileHaptics.warning()
                    store.showToast("当前视频画面尚未就绪，请播放或定位画面后再试", tone: .warning)
                }
            )
            .id("\(asset.id.uuidString):local:\(url.path)")
        case .failed(let message) where isActivePage:
            videoCoverSurface(coverImage, embedded: embedded)
                .overlay {
                    MobilePlaybackFailureOverlay(
                        title: "原视频拉取失败",
                        message: message,
                        onPrimary: { localResolveAttempt += 1 },
                        secondaryTitle: onPlayOnline == nil ? nil : onlineActionTitle,
                        onSecondary: onPlayOnline
                    )
                    .clipShape(RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous))
                }
        case .resolvingCloud where isActivePage:
            videoCoverSurface(coverImage, embedded: embedded)
                .overlay {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                        Text("正在从云端拉取原视频…")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.68), in: Capsule(style: .continuous))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
                }
        default:
            videoCoverSurface(coverImage, embedded: embedded)
                .overlay {
                    if isActivePage && coverImage == nil && !isPlaybackSuspended {
                        ProgressView("正在加载视频…")
                            .font(.system(size: 13))
                            .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                    }
                }
        }
    }

    private func videoCoverSurface(_ coverImage: UIImage?, embedded: Bool) -> some View {
        ZStack {
            embedded ? Color.black : Color.clear
            if let coverImage {
                Image(uiImage: coverImage)
                    .resizable()
                    .scaledToFit()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Bookmark video status on the post / web card: download (temporary or kept offline) when it is not
    /// on this device, otherwise its storage state, size and「释放」.
    @ViewBuilder
    private func bookmarkVideoActions(canDownload: Bool) -> some View {
        if asset.isReleasableBookmarkVideo {
            HStack(spacing: 8) {
                Label(
                    asset.pinnedOffline ? "本地视频（离线保留）" : "本地视频（临时缓存）",
                    systemImage: "checkmark.circle.fill"
                )
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MobileTheme.positive(for: colorScheme))
                if asset.fileSizeBytes > 0 {
                    Text(MobileFormatters.byteCount(asset.fileSizeBytes))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                }
                Button {
                    MobileHaptics.light()
                    onReleaseLocalVideo()
                } label: {
                    Label("释放", systemImage: "icloud.and.arrow.up")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(MobileTheme.surfaceSubtle(for: colorScheme), in: Capsule())
                }
                .buttonStyle(MobileTactileButtonStyle())
                .disabled(store.isManagingVideoCache)
            }
        } else if asset.hasPlayableBoundVideo {
            Label("原视频在云端，播放时自动拉取", systemImage: "icloud")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
        } else if canDownload {
            Button {
                MobileHaptics.light()
                onRequestVideoDownload()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle")
                    Text("下载到本地…")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(MobileTheme.accentButtonFill(for: colorScheme), in: Capsule())
            }
            .buttonStyle(MobileTactileButtonStyle())
        }
    }

    @ViewBuilder
    private func visualVersionStackBar(siblings: [AssetRecord]) -> some View {
        let primary = store.primaryVersionAsset(for: asset)
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(siblings.enumerated()), id: \.element.id) { idx, member in
                        let vNum = member.richMetadata?.versionStack?.versionNumber ?? (idx + 1)
                        let isSelected = member.id == asset.id
                        let isPrimary = member.id == primary.id
                        Button {
                            MobileHaptics.light()
                            onSelectVersionAsset(member)
                        } label: {
                            HStack(spacing: 3.5) {
                                Text("v\(vNum)")
                                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                                if isPrimary {
                                    Text("主版")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(isSelected ? .white : MobileTheme.positive(for: colorScheme))
                                }
                            }
                            .foregroundStyle(isSelected ? .white : .primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(
                                isSelected
                                    ? MobileTheme.accentButtonFill(for: colorScheme)
                                    : Color.clear,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider().frame(height: 16)

            Button {
                MobileHaptics.light()
                let lastTwo = Array(siblings.suffix(2))
                onRequestVisualDiff(lastTwo[0].id, lastTwo[1].id)
            } label: {
                Label("对比差异", systemImage: "arrow.left.arrow.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MobileTheme.accent(for: colorScheme))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .charkleFloatingCapsule(interactive: true)
    }

    private func socialBadgeColor(for platform: SocialPlatform) -> Color {
        MobileTheme.socialBrandColor(for: platform)
    }

    private func socialPostStage(_ post: SocialPostMetadata, coverImage: UIImage?) -> some View {
        let attachments = post.effectiveAttachments
        let hasInlineStreamVideo = post.isZeroDownloadVideoBookmark
            || (post.hasVideo && attachments.contains(where: { $0.kind == .video || $0.kind == .gif }))
        let canExtractPrimary = !attachments.isEmpty || post.isZeroDownloadVideoBookmark
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if usesBoundLocalVideo {
                    let contentHash = asset.contentHash
                    let localPlayer = localVideoSurface(
                        coverImage: coverImage,
                        embedded: true,
                        onPlayOnline: hasInlineStreamVideo ? { onlinePlaybackContentHash = contentHash } : nil
                    )
                    Group {
                        if post.platform == .douyin {
                            localPlayer
                                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                                .frame(maxWidth: isCinema ? CGFloat.infinity : 460, maxHeight: isCinema ? CGFloat.infinity : 520)
                        } else {
                            localPlayer
                                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                                .frame(maxWidth: isCinema ? CGFloat.infinity : 680)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous))
                    .frame(maxWidth: .infinity)
                } else if hasInlineStreamVideo {
                    let playerView = MobileStreamingVideoPlayerView(
                        playbackKey: "\(asset.id.uuidString):\(post.originalURL)",
                        coverImage: coverImage,
                        durationText: post.formattedVideoDuration,
                        watchURL: URL(string: post.originalURL),
                        openActionLabel: post.platform.openActionLabel,
                        isActivePage: isActivePage,
                        autoPlay: store.autoPlayVideo,
                        bridge: playbackBridge,
                        onSetCoverFrame: { jpegData, ts in
                            _ = await store.updateAssetCoverImage(
                                assetID: asset.id,
                                imageData: jpegData,
                                timestampSeconds: ts
                            )
                        },
                        onCaptureFailed: {
                            MobileHaptics.warning()
                            store.showToast("当前视频画面尚未就绪，请播放或定位画面后再试", tone: .warning)
                        },
                        resolvePlan: {
                            await VideoPlatformResolver.resolvePlaybackPlan(for: post)
                        }
                    )
                    Group {
                        if post.platform == .douyin {
                            playerView
                                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                                .frame(maxWidth: isCinema ? CGFloat.infinity : 460, maxHeight: isCinema ? CGFloat.infinity : 520)
                        } else {
                            playerView
                                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                                .frame(maxWidth: isCinema ? CGFloat.infinity : 680)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous))
                    .frame(maxWidth: .infinity)
                } else if let coverImage {
                    Image(uiImage: coverImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 560)
                        .clipShape(RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous))
                        .frame(maxWidth: .infinity)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(post.platform.displayName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(socialBadgeColor(for: post.platform), in: Capsule())
                        Text(post.displayAuthorName)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        if let handleLine = post.displayHandleLine {
                            Text(handleLine)
                                .font(.system(size: 12))
                                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                                .lineLimit(1)
                        }
                        Spacer()
                        if let dur = post.formattedVideoDuration {
                            Text(dur)
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(MobileTheme.surfaceSubtle(for: colorScheme), in: Capsule())
                        }
                    }

                    if let headline = post.articleTitle, !headline.isEmpty {
                        Text(headline)
                            .font(.system(size: 16, weight: .bold))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if post.hasVideoSummaryContent {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("视频摘要", systemImage: "text.quote")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(MobileTheme.accent(for: colorScheme))

                            if let summary = post.videoSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                                Text(summary)
                                    .font(.system(size: 13.5))
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if !post.videoOutline.isEmpty {
                                VStack(alignment: .leading, spacing: 3) {
                                    ForEach(Array(post.videoOutline.enumerated()), id: \.offset) { _, line in
                                        Text(line)
                                            .font(.system(size: 12))
                                            .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                                            .textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .padding(.top, 2)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            MobileTheme.accentSoft(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }

                    if !post.bodyText.isEmpty {
                        Text(post.bodyText)
                            .font(.system(size: 13.5))
                            .foregroundStyle(post.hasVideoSummaryContent ? MobileTheme.secondaryInk(for: colorScheme) : .primary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 10) {
                        if post.isZeroDownloadVideoBookmark || asset.hasPlayableBoundVideo {
                            bookmarkVideoActions(canDownload: post.isZeroDownloadVideoBookmark)
                        } else if canExtractPrimary {
                            Button {
                                MobileHaptics.light()
                                let target = asset
                                Task { _ = await store.extractAllMediaFromSocialPost(postAsset: target) }
                            } label: {
                                HStack(spacing: 6) {
                                    if store.isExtractingSocialMedia {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .tint(.white)
                                    } else {
                                        Image(systemName: "square.and.arrow.down.on.square")
                                    }
                                    Text(
                                        store.isExtractingSocialMedia
                                            ? "正在提取…"
                                            : "全部提取为独立素材（\(attachments.count)）"
                                    )
                                    .font(.system(size: 13, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(MobileTheme.accentButtonFill(for: colorScheme), in: Capsule())
                            }
                            .buttonStyle(MobileTactileButtonStyle())
                            .disabled(store.isExtractingSocialMedia)
                        }

                        if let url = URL(string: post.originalURL) {
                            Button {
                                UIApplication.shared.open(url)
                            } label: {
                                Label(post.platform.openActionLabel, systemImage: "arrow.up.right.square")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(!canExtractPrimary ? .white : .primary)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 9)
                                    .background(
                                        !canExtractPrimary
                                            ? MobileTheme.accentButtonFill(for: colorScheme)
                                            : MobileTheme.surfaceSubtle(for: colorScheme),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(MobileTactileButtonStyle())
                        }
                    }
                }
                .padding(16)
                .background(
                    MobileTheme.surfaceElevated(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: MobileTheme.Radius.settingsOuter, style: .continuous)
                )

                // Individual Social Post Media Attachments (for photo-notes & non-video multi-media posts)
                if !post.isZeroDownloadVideoBookmark && !attachments.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("\(post.platform.postNoun)内媒体（\(attachments.count) 项）")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                            Spacer()
                            Text("提取后自动保留原帖作者与链接")
                                .font(.system(size: 12))
                                .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                        }

                        if post.platform.isVerticalFeedPlatform && attachments.count > 1 {
                            LazyVGrid(
                                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                                spacing: 10
                            ) {
                                ForEach(Array(attachments.enumerated()), id: \.offset) { idx, attachment in
                                    let previewURLString = attachment.kind == .photo ? attachment.url : (attachment.thumbnailURL ?? attachment.url)
                                    ZStack(alignment: .bottomTrailing) {
                                        Color.clear
                                            .aspectRatio(3.0 / 4.0, contentMode: .fit)
                                            .overlay {
                                                if let previewURL = URL(string: previewURLString) {
                                                    MobileSocialRemoteImageView(
                                                        url: previewURL,
                                                        fallbackSymbol: attachment.kind == .photo ? "photo" : "film"
                                                    )
                                                } else {
                                                    MobileTheme.surfaceSubtle(for: colorScheme)
                                                }
                                            }
                                            .clipped()
                                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: MobileTheme.hairlineWidth)
                                            )

                                        Button {
                                            MobileHaptics.light()
                                            let target = asset
                                            Task {
                                                _ = await store.extractMediaFromSocialPost(
                                                    postAsset: target,
                                                    attachment: attachment,
                                                    index: idx
                                                )
                                            }
                                        } label: {
                                            Label("提取 #\(idx + 1)", systemImage: "photo.badge.plus")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 9)
                                                .padding(.vertical, 5)
                                                .background(.black.opacity(0.72), in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(store.isExtractingSocialMedia)
                                        .padding(8)
                                    }
                                }
                            }
                        } else {
                            ForEach(Array(attachments.enumerated()), id: \.offset) { idx, attachment in
                                let previewURLString = attachment.thumbnailURL ?? attachment.url
                                HStack(spacing: 12) {
                                    ZStack(alignment: .bottomLeading) {
                                        if let previewURL = URL(string: previewURLString) {
                                            MobileSocialRemoteImageView(
                                                url: previewURL,
                                                fallbackSymbol: attachment.kind == .photo ? "photo" : "film"
                                            )
                                        } else {
                                            MobileTheme.surfaceSubtle(for: colorScheme)
                                        }

                                        if attachment.kind != .photo {
                                            Text(attachment.kind == .gif ? "GIF" : "视频")
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(.black.opacity(0.68), in: Capsule())
                                                .padding(4)
                                        }
                                    }
                                    .frame(width: 68, height: 68)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: MobileTheme.hairlineWidth)
                                    )

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("第 \(idx + 1) 项  \(attachment.kind.localizedLabel)")
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        Text("转为独立素材存入当前目录")
                                            .font(.system(size: 12))
                                            .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                                    }

                                    Spacer(minLength: 4)

                                    Button {
                                        MobileHaptics.light()
                                        let target = asset
                                        Task {
                                            _ = await store.extractMediaFromSocialPost(
                                                postAsset: target,
                                                attachment: attachment,
                                                index: idx
                                            )
                                        }
                                    } label: {
                                        Label("转为独立素材", systemImage: "square.and.arrow.down")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(MobileTheme.accent(for: colorScheme))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 7)
                                            .background(MobileTheme.accentSoft(for: colorScheme), in: Capsule())
                                    }
                                    .buttonStyle(MobileTactileButtonStyle())
                                    .disabled(store.isExtractingSocialMedia)
                                }
                                .padding(10)
                                .background(
                                    MobileTheme.surfaceElevated(for: colorScheme),
                                    in: RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                                        .strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: MobileTheme.hairlineWidth)
                                )
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func webPageStage(_ web: WebPageRichMetadata, coverImage: UIImage?) -> some View {
        let attachments = web.attachments
        let externalURL = URL(string: web.canonicalURL) ?? asset.externalWebURL
        let hasStreamableVideo = web.hasVideo
            || attachments.contains(where: { $0.kind == .video })
            || (externalURL.flatMap { VideoPlatformResolver.embedPlayer(for: $0) } != nil)
        let formattedDur: String? = {
            guard let secs = web.durationSeconds ?? asset.durationSeconds, secs > 0 else { return nil }
            let total = Int(secs.rounded())
            let h = total / 3600
            let m = (total % 3600) / 60
            let s = total % 60
            return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
        }()

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if usesBoundLocalVideo {
                    let contentHash = asset.contentHash
                    localVideoSurface(
                        coverImage: coverImage,
                        embedded: true,
                        onPlayOnline: hasStreamableVideo ? { onlinePlaybackContentHash = contentHash } : nil
                    )
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxWidth: isCinema ? CGFloat.infinity : 680)
                    .clipShape(RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous))
                    .frame(maxWidth: .infinity)
                } else if hasStreamableVideo {
                    MobileStreamingVideoPlayerView(
                        playbackKey: "web:\(asset.id.uuidString):\(web.canonicalURL)",
                        coverImage: coverImage,
                        durationText: formattedDur,
                        watchURL: externalURL,
                        openActionLabel: "在浏览器打开",
                        isActivePage: isActivePage,
                        autoPlay: store.autoPlayVideo,
                        bridge: playbackBridge,
                        onSetCoverFrame: { jpegData, ts in
                            _ = await store.updateAssetCoverImage(
                                assetID: asset.id,
                                imageData: jpegData,
                                timestampSeconds: ts
                            )
                        },
                        onCaptureFailed: {
                            MobileHaptics.warning()
                            store.showToast("当前视频画面尚未就绪，请播放或定位画面后再试", tone: .warning)
                        },
                        resolvePlan: {
                            await VideoPlatformResolver.resolveWebPagePlaybackPlan(
                                for: web,
                                fallbackURL: externalURL
                            )
                        }
                    )
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxWidth: isCinema ? CGFloat.infinity : 680)
                    .clipShape(RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous))
                    .frame(maxWidth: .infinity)
                } else if let coverImage {
                    Image(uiImage: coverImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 560)
                        .clipShape(RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous))
                        .frame(maxWidth: .infinity)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(web.siteName ?? asset.sourceDomain ?? "网页")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(MobileTheme.accent(for: colorScheme), in: Capsule())
                        if let author = web.authorName, !author.isEmpty {
                            Text(author)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                                .lineLimit(1)
                        }
                        Spacer()
                    }

                    Text(asset.title)
                        .font(.system(size: 16, weight: .bold))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    if let summary = web.summary, !summary.isEmpty {
                        Text(summary)
                            .font(.system(size: 13.5))
                            .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 10) {
                        if web.hasVideo || asset.hasPlayableBoundVideo {
                            bookmarkVideoActions(canDownload: QuickLookFormatKey.classify(asset) == .videoBookmark)
                        } else if !attachments.isEmpty {
                            Button {
                                MobileHaptics.light()
                                let target = asset
                                Task { _ = await store.extractAllMediaFromLinkAsset(target) }
                            } label: {
                                HStack(spacing: 6) {
                                    if store.isExtractingSocialMedia {
                                        ProgressView().controlSize(.mini).tint(.white)
                                    } else {
                                        Image(systemName: "square.and.arrow.down.on.square")
                                    }
                                    Text(
                                        store.isExtractingSocialMedia
                                            ? "正在提取…"
                                            : "提取网页媒体（\(attachments.count)）"
                                    )
                                    .font(.system(size: 13, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(MobileTheme.accentButtonFill(for: colorScheme), in: Capsule())
                            }
                            .buttonStyle(MobileTactileButtonStyle())
                            .disabled(store.isExtractingSocialMedia)
                        }

                        if let url = URL(string: web.canonicalURL) ?? asset.externalWebURL {
                            Button {
                                UIApplication.shared.open(url)
                            } label: {
                                Label("在浏览器打开", systemImage: "safari")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(attachments.isEmpty ? .white : .primary)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 9)
                                    .background(
                                        attachments.isEmpty
                                            ? MobileTheme.accentButtonFill(for: colorScheme)
                                            : MobileTheme.surfaceSubtle(for: colorScheme),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(MobileTactileButtonStyle())
                        }
                    }
                }
                .padding(16)
                .background(
                    MobileTheme.surfaceElevated(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: MobileTheme.Radius.settingsOuter, style: .continuous)
                )

                if !attachments.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("发现的网页媒体（\(attachments.count) 项）")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))

                        ForEach(Array(attachments.prefix(8).enumerated()), id: \.offset) { idx, attachment in
                            HStack(spacing: 12) {
                                Image(systemName: attachment.kind == .photo ? "photo" : "film")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(MobileTheme.accent(for: colorScheme))
                                    .frame(width: 36, height: 36)
                                    .background(MobileTheme.accentSoft(for: colorScheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("第 \(idx + 1) 项  \(attachment.kind.localizedLabel)")
                                        .font(.system(size: 13.5, weight: .semibold))
                                    Text(attachment.kind == .video ? "下载后绑定到当前书签" : "提取为独立图片素材")
                                        .font(.system(size: 12))
                                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                                }

                                Spacer()

                                Button {
                                    MobileHaptics.light()
                                    let target = asset
                                    Task {
                                        _ = await store.extractMediaFromWebPageAsset(
                                            webAsset: target,
                                            attachment: attachment,
                                            index: idx
                                        )
                                    }
                                } label: {
                                    Text(attachment.kind == .video ? "下载" : "转为独立素材")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(MobileTheme.accent(for: colorScheme))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(MobileTheme.accentSoft(for: colorScheme), in: Capsule())
                                }
                                .buttonStyle(MobileTactileButtonStyle())
                                .disabled(store.isExtractingSocialMedia)
                            }
                            .padding(10)
                            .background(
                                MobileTheme.surfaceElevated(for: colorScheme),
                                in: RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                            )
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func githubRepoStage(_ repo: GitHubRepoMetadata, coverImage: UIImage?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let coverImage {
                    Image(uiImage: coverImage)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(repo.fullName)
                        .font(.system(size: 18, weight: .bold))
                    if let desc = repo.description, !desc.isEmpty {
                        Text(desc)
                            .font(.system(size: 14))
                            .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                    }
                    HStack(spacing: 14) {
                        Label("\(repo.stars)", systemImage: "star")
                        Label("\(repo.forks)", systemImage: "tuningfork")
                        if let lang = repo.language {
                            Label(lang, systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                    }
                    .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))

                    if let url = asset.externalWebURL {
                        Button {
                            UIApplication.shared.open(url)
                        } label: {
                            Label("在 GitHub 打开", systemImage: "arrow.up.right.square")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(MobileTheme.accentButtonFill(for: colorScheme), in: Capsule())
                        }
                        .buttonStyle(MobileTactileButtonStyle())
                    }
                }
                .padding(16)
                .background(
                    MobileTheme.surfaceElevated(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: MobileTheme.Radius.settingsOuter, style: .continuous)
                )
            }
            .padding(16)
        }
    }
}

// MARK: - Zero-Download Streaming & Local Video Players (iOS Preview + Frame-to-Cover Capture)

/// What the shared player loads: a local / downloaded original, or a direct remote stream with headers.
struct MobileVideoSource: Equatable {
    let url: URL
    var httpHeaders: [String: String] = [:]
    var overrideMIMEType: String? = nil

    init(localURL: URL) {
        self.url = localURL
    }

    init(stream: VideoStreamPlaybackPlan.DirectStream) {
        self.url = stream.url
        self.httpHeaders = stream.httpHeaders
        self.overrideMIMEType = stream.overrideMIMEType
    }
}

/// Lets a player hold its own playback lease (Picture in Picture) independent of the detail page's lease.
struct MobilePlaybackLeaseProvider {
    let assetID: UUID
    let begin: @MainActor (UUID) async -> UUID
    let end: @MainActor (UUID) async -> Void

    @MainActor
    init(store: MobileAppStore, assetID: UUID) {
        self.assetID = assetID
        self.begin = { [weak store] id in await store?.beginPlaybackLease(for: id) ?? UUID() }
        self.end = { [weak store] token in await store?.endPlaybackLease(token) }
    }
}

/// Dark overlay with a reason and recovery actions, shared by the local, stream and web players.
struct MobilePlaybackFailureOverlay: View {
    let title: String
    let message: String?
    var primaryTitle: String = "重试"
    var primarySymbol: String = "arrow.clockwise"
    let onPrimary: () -> Void
    var secondaryTitle: String? = nil
    var secondarySymbol: String = "play.rectangle"
    var onSecondary: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Color.black.opacity(0.72)
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                if let message, !message.isEmpty {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .frame(maxWidth: 360)
                }
                HStack(spacing: 8) {
                    Button(action: onPrimary) {
                        Label(primaryTitle, systemImage: primarySymbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(MobileTactileButtonStyle())
                    if let secondaryTitle, let onSecondary {
                        Button(action: onSecondary) {
                            Label(secondaryTitle, systemImage: secondarySymbol)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.white.opacity(0.16), in: Capsule())
                                .overlay(Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.75))
                        }
                        .buttonStyle(MobileTactileButtonStyle())
                    }
                }
                .padding(.top, 4)
            }
            .padding(20)
        }
        .accessibilityElement(children: .contain)
    }
}

/// Black capsule overlay button that captures the current frame as the cover.
private struct MobileCoverFrameCaptureButton: View {
    let bridge: MobileVideoPlaybackBridge
    let onSetCoverFrame: @MainActor (Data, Double?) async -> Void
    var onCaptureFailed: (() -> Void)? = nil
    var style: Style = .overlay

    enum Style {
        case overlay
        case standalone
    }

    @Environment(\.colorScheme) private var colorScheme
    @State private var isCapturingCover = false

    var body: some View {
        switch style {
        case .overlay:
            captureButton.buttonStyle(.plain)
        case .standalone:
            captureButton.buttonStyle(MobileTactileButtonStyle())
        }
    }

    private var captureButton: some View {
        Button {
            guard !isCapturingCover else { return }
            MobileHaptics.light()
            isCapturingCover = true
            Task { @MainActor in
                defer { isCapturingCover = false }
                if let captured = await bridge.captureCurrentFrame() {
                    await onSetCoverFrame(captured.jpegData, captured.timestampSeconds)
                } else {
                    onCaptureFailed?()
                }
            }
        } label: {
            switch style {
            case .overlay:
                HStack(spacing: 4) {
                    if isCapturingCover {
                        ProgressView().controlSize(.mini).tint(.white)
                    } else {
                        Image(systemName: "camera.viewfinder")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    Text("设当前帧为封面")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.black.opacity(0.62), in: Capsule(style: .continuous))
                .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
            case .standalone:
                HStack(spacing: 6) {
                    if isCapturingCover {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "camera.viewfinder")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Text("设当前帧为封面")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(MobileTheme.surfaceElevated(for: colorScheme), in: Capsule())
                .overlay(Capsule().strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: MobileTheme.hairlineWidth))
            }
        }
        .disabled(isCapturingCover || !bridge.hasRegisteredPlayer)
    }
}

/// Local / downloaded original player with in-place recovery (macOS parity): transient failures retry
/// automatically (350 ms / 850 ms) from the last position; unsupported media or exhausted retries show
/// a「重试」overlay (plus「改用在线播放」for a bookmark that also has an online source).
struct MobileLocalVideoStageView: View {
    let assetID: UUID
    let videoURL: URL
    let isActivePage: Bool
    var autoPlay: Bool = false
    let bridge: MobileVideoPlaybackBridge
    var leaseProvider: MobilePlaybackLeaseProvider? = nil
    /// Embedded in a post / web card: the cover button floats over the player instead of below it.
    var embedsCoverButton: Bool = false
    var onPlayOnline: (() -> Void)? = nil
    var onlineActionTitle: String = "改用在线播放"
    let onSetCoverFrame: @MainActor (Data, Double?) async -> Void
    var onCaptureFailed: (() -> Void)? = nil

    @State private var failureMessage: String?
    @State private var manualRetryToken = 0

    var body: some View {
        VStack(spacing: 10) {
            MobileVideoPlayerController(
                source: MobileVideoSource(localURL: videoURL),
                isActive: isActivePage,
                autoPlay: autoPlay,
                bridge: bridge,
                manualRetryToken: manualRetryToken,
                leaseProvider: leaseProvider,
                onUnrecoverableFailure: { message in failureMessage = message },
                onRecovered: { failureMessage = nil }
            )
            .overlay {
                if let failureMessage {
                    MobilePlaybackFailureOverlay(
                        title: "视频暂时无法播放",
                        message: failureMessage,
                        onPrimary: {
                            self.failureMessage = nil
                            manualRetryToken += 1
                        },
                        secondaryTitle: onPlayOnline == nil ? nil : onlineActionTitle,
                        onSecondary: onPlayOnline
                    )
                }
            }
            .overlay(alignment: .topTrailing) {
                if embedsCoverButton && failureMessage == nil && isActivePage {
                    MobileCoverFrameCaptureButton(
                        bridge: bridge,
                        onSetCoverFrame: onSetCoverFrame,
                        onCaptureFailed: onCaptureFailed
                    )
                    .padding(10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous))
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !embedsCoverButton {
                HStack {
                    Spacer()
                    MobileCoverFrameCaptureButton(
                        bridge: bridge,
                        onSetCoverFrame: onSetCoverFrame,
                        onCaptureFailed: onCaptureFailed,
                        style: .standalone
                    )
                    Spacer()
                }
            }
        }
        .onChange(of: videoURL) { _, _ in failureMessage = nil }
    }
}

struct MobileStreamingVideoPlayerView: View {
    let playbackKey: String
    let coverImage: UIImage?
    let durationText: String?
    let watchURL: URL?
    let openActionLabel: String
    let isActivePage: Bool
    var autoPlay: Bool = false
    let bridge: MobileVideoPlaybackBridge
    var onSetCoverFrame: (@MainActor (_ jpegData: Data, _ timestampSeconds: Double?) async -> Void)? = nil
    var onCaptureFailed: (() -> Void)? = nil
    let resolvePlan: () async -> VideoStreamPlaybackPlan

    @State private var plan: VideoStreamPlaybackPlan?
    @State private var resolvedPlaybackKey: String?
    @State private var resolvedAttempt: Int = 0
    @State private var resolveAttempt: Int = 0
    @State private var isResolving: Bool = true
    @State private var directStreamIndex: Int = 0
    @State private var useEmbedMode: Bool = false
    @State private var allDirectStreamsFailed: Bool = false
    @State private var embedReloadToken: Int = 0
    @State private var embedFailureMessage: String?

    private var activeDirectStream: VideoStreamPlaybackPlan.DirectStream? {
        guard isActivePage,
              !useEmbedMode,
              !allDirectStreamsFailed,
              let streams = plan?.directStreams,
              directStreamIndex >= 0,
              directStreamIndex < streams.count else {
            return nil
        }
        return streams[directStreamIndex]
    }

    private var canToggleModes: Bool {
        guard let plan else { return false }
        return !plan.directStreams.isEmpty && !allDirectStreamsFailed && plan.embedPlayer != nil
    }

    private var showsEmbedPlayer: Bool {
        plan?.embedPlayer != nil && (useEmbedMode || allDirectStreamsFailed || (plan?.directStreams.isEmpty == true))
    }

    private var isPlayerMounted: Bool {
        activeDirectStream != nil || showsEmbedPlayer
    }

    /// Every direct candidate failed and there is no web player to fall back to.
    private var isStreamingExhausted: Bool {
        allDirectStreamsFailed && plan?.embedPlayer == nil
    }

    var body: some View {
        ZStack {
            Color.black

            if !isActivePage {
                coverSurface
            } else if let stream = activeDirectStream {
                MobileVideoPlayerController(
                    source: MobileVideoSource(stream: stream),
                    isActive: isActivePage,
                    autoPlay: autoPlay,
                    bridge: bridge,
                    automaticRetryLimit: 1,
                    retriesOnlyAfterReady: true,
                    onUnrecoverableFailure: { _ in handleDirectStreamFailure(failedURL: stream.url) }
                )
                .id(stream.url)
            } else if let embed = plan?.embedPlayer, showsEmbedPlayer {
                MobileEmbedStreamWebView(
                    embed: embed,
                    isActive: isActivePage,
                    autoPlay: autoPlay,
                    bridge: bridge,
                    reloadToken: embedReloadToken,
                    onLoadFailed: { message in embedFailureMessage = message }
                )
                .overlay {
                    if let embedFailureMessage {
                        MobilePlaybackFailureOverlay(
                            title: "网页播放器加载失败",
                            message: embedFailureMessage,
                            onPrimary: {
                                self.embedFailureMessage = nil
                                embedReloadToken += 1
                            },
                            secondaryTitle: watchURL == nil ? nil : openActionLabel,
                            secondarySymbol: "arrow.up.right.square",
                            onSecondary: watchURL.map { url in { UIApplication.shared.open(url) } }
                        )
                    }
                }
            } else {
                coverSurface
            }

            if isActivePage && isResolving {
                coverSurface
                    .overlay {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                            Text("正在连接流式播放…")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.68), in: Capsule(style: .continuous))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
                    }
            } else if isActivePage && (plan?.hasPlayableSource == false || isStreamingExhausted) {
                coverSurface
                    .overlay {
                        MobilePlaybackFailureOverlay(
                            title: isStreamingExhausted ? "视频连接已失效" : "暂无法直接流式播放此视频",
                            message: isStreamingExhausted ? "播放地址可能已过期，点「重试」重新获取" : nil,
                            onPrimary: { resolveAttempt += 1 },
                            secondaryTitle: watchURL == nil ? nil : openActionLabel,
                            secondarySymbol: "arrow.up.right.square",
                            onSecondary: watchURL.map { url in { UIApplication.shared.open(url) } }
                        )
                    }
            }

            if isActivePage && !isResolving && isPlayerMounted && embedFailureMessage == nil
                && (canToggleModes || onSetCoverFrame != nil) {
                VStack {
                    HStack(spacing: 6) {
                        Spacer()
                        if let onSetCoverFrame {
                            MobileCoverFrameCaptureButton(
                                bridge: bridge,
                                onSetCoverFrame: onSetCoverFrame,
                                onCaptureFailed: onCaptureFailed
                            )
                        }
                        if canToggleModes {
                            Button {
                                MobileHaptics.light()
                                useEmbedMode.toggle()
                            } label: {
                                Label(
                                    useEmbedMode ? "原生流式" : "网页播放器",
                                    systemImage: useEmbedMode ? "play.rectangle" : "globe"
                                )
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.black.opacity(0.62), in: Capsule(style: .continuous))
                                .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                    Spacer()
                }
            }
        }
        .task(id: "\(playbackKey):\(isActivePage):\(resolveAttempt)") {
            guard isActivePage else {
                isResolving = false
                return
            }
            if plan != nil && resolvedPlaybackKey == playbackKey && resolvedAttempt == resolveAttempt {
                isResolving = false
                return
            }
            plan = nil
            resolvedPlaybackKey = nil
            isResolving = true
            directStreamIndex = 0
            useEmbedMode = false
            allDirectStreamsFailed = false
            embedFailureMessage = nil

            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }

            let resolved = await resolvePlan()
            guard !Task.isCancelled else { return }

            plan = resolved
            resolvedPlaybackKey = playbackKey
            resolvedAttempt = resolveAttempt
            if resolved.directStreams.isEmpty && resolved.embedPlayer != nil {
                useEmbedMode = true
            }
            isResolving = false
        }
    }

    @ViewBuilder
    private var coverSurface: some View {
        ZStack {
            if let coverImage {
                Image(uiImage: coverImage)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            } else {
                Color.black
            }

            if let durationText {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(durationText)
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .padding(10)
                    }
                }
            }
        }
    }

    private func handleDirectStreamFailure(failedURL: URL) {
        // Ignore a late report from a candidate that is no longer the one on screen.
        guard activeDirectStream?.url == failedURL else { return }
        let count = plan?.directStreams.count ?? 0
        if directStreamIndex + 1 < count {
            directStreamIndex += 1
        } else {
            allDirectStreamsFailed = true
            if plan?.embedPlayer != nil {
                useEmbedMode = true
            }
        }
    }
}

/// Keeps a player alive while Picture in Picture continues after its page or the detail view closed.
@MainActor
private enum MobilePictureInPictureKeeper {
    private static var retained: [ObjectIdentifier: (coordinator: AnyObject, controller: AVPlayerViewController)] = [:]

    static func retain(_ coordinator: AnyObject, controller: AVPlayerViewController) {
        retained[ObjectIdentifier(coordinator)] = (coordinator, controller)
    }

    static func release(_ coordinator: AnyObject) {
        retained.removeValue(forKey: ObjectIdentifier(coordinator))
    }
}

/// One `AVPlayerViewController` for local originals and direct streams. A single `AVPlayer` is reused and
/// items are rebuilt with `replaceCurrentItem` so recovery never tears down Picture in Picture. Playback
/// starts only when `autoPlay` is on; the audio session is activated only while actually playing.
struct MobileVideoPlayerController: UIViewControllerRepresentable {
    let source: MobileVideoSource
    var isActive: Bool = true
    var autoPlay: Bool = false
    var bridge: MobileVideoPlaybackBridge? = nil
    var manualRetryToken: Int = 0
    /// Automatic in-place rebuilds before reporting failure (local originals: 2, a single direct stream: 1).
    var automaticRetryLimit: Int = VideoPlaybackRecovery.automaticRetryDelays.count
    /// Only retry automatically after the item played once (a stream dropping mid-way), not on first load.
    var retriesOnlyAfterReady: Bool = false
    var leaseProvider: MobilePlaybackLeaseProvider? = nil
    var onUnrecoverableFailure: @MainActor (String) -> Void = { _ in }
    var onRecovered: @MainActor () -> Void = {}

    @MainActor
    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        let ownerID = UUID()
        var source: MobileVideoSource?
        var isActive = false
        var autoPlay = false
        weak var bridge: MobileVideoPlaybackBridge?
        weak var controller: AVPlayerViewController?
        var onUnrecoverableFailure: (@MainActor (String) -> Void)?
        var onRecovered: (@MainActor () -> Void)?
        var lastManualRetryToken = 0
        var automaticRetryLimit = VideoPlaybackRecovery.automaticRetryDelays.count
        var retriesOnlyAfterReady = false
        var leaseProvider: MobilePlaybackLeaseProvider?

        private var statusObservation: NSKeyValueObservation?
        private var playIntentObservation: NSKeyValueObservation?
        private var failedToEndObserver: NSObjectProtocol?
        private var timeObserverToken: Any?
        private weak var timeObserverPlayer: AVPlayer?
        private var retryTask: Task<Void, Never>?
        private var automaticRetryCount = 0
        private var lastKnownTime: CMTime = .zero
        private var wasPlaying = false
        private var pendingResume: (time: CMTime, play: Bool)?
        private var isShowingFailure = false
        private var itemHasBeenReady = false
        private var needsRecoveryOnActivate = false
        /// The item whose failure was already handled (retry scheduled or reported); `.failed` status and
        /// `failedToPlayToEndTime` can both fire for one item and must count once.
        private var handledFailureItemID: ObjectIdentifier?
        private(set) var isPictureInPictureActive = false
        private var isDetachedForPictureInPicture = false
        private var pipLeaseToken: UUID?
        private var pipLeaseTask: Task<Void, Never>?

        func attach(source: MobileVideoSource, to controller: AVPlayerViewController) {
            teardown(controller)
            self.source = source
            self.controller = controller
            let audio = MobileAudioSessionCoordinator.shared
            audio.prepareForPlayback()
            audio.registerPauseHandler(ownerID: ownerID) { [weak self] in
                self?.controller?.player?.pause()
            }

            let player = AVPlayer()
            player.automaticallyWaitsToMinimizeStalling = true
            controller.player = player
            installItem(for: source, in: player)
            installTimeObserver(on: player)
            installPlayIntentObserver(on: player)
            if autoPlay && isActive {
                player.play()
            }
        }

        func setActive(_ active: Bool) {
            let wasActive = isActive
            isActive = active
            guard let player = controller?.player else { return }
            if !active {
                player.pause()
                if retryTask != nil {
                    retryTask?.cancel()
                    retryTask = nil
                    needsRecoveryOnActivate = true
                }
            } else if !wasActive, needsRecoveryOnActivate {
                needsRecoveryOnActivate = false
                rebuildItem(resumeAt: lastKnownTime, play: false)
            }
        }

        /// Manual「重试」: always rebuilds the item and resumes from the last known position.
        func retryManually() {
            retryTask?.cancel()
            retryTask = nil
            automaticRetryCount = 0
            rebuildItem(resumeAt: lastKnownTime, play: isActive)
        }

        private func installItem(for source: MobileVideoSource, in player: AVPlayer) {
            statusObservation?.invalidate()
            if let failedToEndObserver {
                NotificationCenter.default.removeObserver(failedToEndObserver)
                self.failedToEndObserver = nil
            }

            var assetOptions: [String: Any] = [:]
            if !source.httpHeaders.isEmpty {
                assetOptions["AVURLAssetHTTPHeaderFieldsKey"] = source.httpHeaders
            }
            if let overrideMIME = source.overrideMIMEType, !overrideMIME.isEmpty {
                assetOptions[AVURLAssetOverrideMIMETypeKey] = overrideMIME
            }
            let asset = AVURLAsset(url: source.url, options: assetOptions.isEmpty ? nil : assetOptions)
            let item = AVPlayerItem(asset: asset)
            if !source.url.isFileURL {
                item.preferredForwardBufferDuration = 12
            }
            let output = VideoFrameCapture.makeVideoOutput()
            item.add(output)
            itemHasBeenReady = false

            let itemID = ObjectIdentifier(item)
            statusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
                let status = observedItem.status
                Task { @MainActor [weak self] in
                    // Ignore late callbacks from an item that has since been replaced by a retry.
                    guard let self, let current = self.controller?.player?.currentItem,
                          ObjectIdentifier(current) == itemID else { return }
                    self.handleItemStatus(status)
                }
            }
            failedToEndObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.failedToPlayToEndTimeNotification,
                object: item,
                queue: .main
            ) { [weak self] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                let message = error?.localizedDescription
                let retryable = VideoPlaybackRecovery.isRetryable(error)
                MainActor.assumeIsolated {
                    guard let self, let current = self.controller?.player?.currentItem,
                          ObjectIdentifier(current) == itemID else { return }
                    self.handleFailure(message: message, retryable: retryable, itemID: itemID)
                }
            }

            player.replaceCurrentItem(with: item)
            bridge?.registerPlayer(player, ownerID: ownerID, videoOutput: output)
        }

        private func installTimeObserver(on player: AVPlayer) {
            let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
            timeObserverPlayer = player
            timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                MainActor.assumeIsolated {
                    guard let self, let player = self.controller?.player,
                          player.currentItem?.status == .readyToPlay else { return }
                    if time.isValid, time.seconds.isFinite, time.seconds > 0 {
                        self.lastKnownTime = time
                    }
                    if player.timeControlStatus == .playing {
                        self.automaticRetryCount = 0
                    }
                }
            }
        }

        /// Tracks real play / pause transitions: drives the audio session and remembers the user's intent,
        /// ignoring the implicit rate drop AVFoundation applies when the item itself fails.
        private func installPlayIntentObserver(on player: AVPlayer) {
            let playerID = ObjectIdentifier(player)
            playIntentObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] observedPlayer, _ in
                let status = observedPlayer.timeControlStatus
                Task { @MainActor [weak self] in
                    // A callback queued before teardown / a source change must not re-claim audio.
                    guard let self, let current = self.controller?.player,
                          ObjectIdentifier(current) == playerID,
                          current.timeControlStatus == status else { return }
                    let audio = MobileAudioSessionCoordinator.shared
                    if status == .playing {
                        audio.playerDidStartPlaying(ownerID: self.ownerID)
                    } else if status == .paused {
                        audio.playerDidStop(ownerID: self.ownerID)
                    }
                    guard let item = self.controller?.player?.currentItem,
                          item.status != .failed, item.error == nil, self.retryTask == nil,
                          self.pendingResume == nil else { return }
                    self.wasPlaying = status != .paused
                }
            }
        }

        private func handleItemStatus(_ status: AVPlayerItem.Status) {
            guard let player = controller?.player else { return }
            switch status {
            case .failed:
                let error = player.currentItem?.error as NSError?
                handleFailure(
                    message: error?.localizedDescription,
                    retryable: VideoPlaybackRecovery.isRetryable(error),
                    itemID: player.currentItem.map(ObjectIdentifier.init)
                )
            case .readyToPlay:
                itemHasBeenReady = true
                if isShowingFailure {
                    isShowingFailure = false
                    onRecovered?()
                }
                if let resume = pendingResume {
                    pendingResume = nil
                    let itemID = player.currentItem.map(ObjectIdentifier.init)
                    player.seek(to: resume.time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                        Task { @MainActor [weak self] in
                            guard finished, resume.play, let self, self.isActive,
                                  let player = self.controller?.player,
                                  player.currentItem.map(ObjectIdentifier.init) == itemID else { return }
                            player.play()
                        }
                    }
                }
            default:
                break
            }
        }

        private func handleFailure(message: String?, retryable: Bool, itemID: ObjectIdentifier?) {
            guard retryTask == nil, controller?.player != nil else { return }
            if let itemID {
                guard handledFailureItemID != itemID else { return }
                handledFailureItemID = itemID
            }
            let resumePlaying = wasPlaying && isActive
            let limit = min(automaticRetryLimit, VideoPlaybackRecovery.automaticRetryDelays.count)
            let mayRetry = retryable
                && isActive
                && automaticRetryCount < limit
                && (!retriesOnlyAfterReady || itemHasBeenReady)
            if mayRetry {
                let delay = VideoPlaybackRecovery.automaticRetryDelays[automaticRetryCount]
                automaticRetryCount += 1
                let resumeTime = lastKnownTime
                retryTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: delay)
                    guard let self, !Task.isCancelled else { return }
                    self.retryTask = nil
                    self.rebuildItem(resumeAt: resumeTime, play: resumePlaying)
                }
                return
            }
            isShowingFailure = true
            onUnrecoverableFailure?(message ?? "无法读取该视频文件")
        }

        private func rebuildItem(resumeAt time: CMTime, play: Bool) {
            guard let source, let player = controller?.player else { return }
            // `installItem` re-registers the same owner with the new output so clip loops survive a retry.
            pendingResume = (time, play)
            installItem(for: source, in: player)
        }

        // MARK: Picture in Picture

        func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
            isPictureInPictureActive = true
            guard pipLeaseToken == nil, pipLeaseTask == nil, let lease = leaseProvider else { return }
            pipLeaseTask = Task { @MainActor [weak self] in
                let token = await lease.begin(lease.assetID)
                guard let self else {
                    await lease.end(token)
                    return
                }
                self.pipLeaseTask = nil
                if self.isPictureInPictureActive && self.pipLeaseToken == nil {
                    self.pipLeaseToken = token
                } else {
                    await lease.end(token)
                }
            }
        }

        func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
            finishPictureInPicture(playerViewController)
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            failedToStartPictureInPictureWithError error: Error
        ) {
            finishPictureInPicture(playerViewController)
        }

        /// Shared by stop and failed start: return the PiP lease and free a player kept alive for PiP.
        private func finishPictureInPicture(_ playerViewController: AVPlayerViewController) {
            isPictureInPictureActive = false
            releasePictureInPictureLease()
            if isDetachedForPictureInPicture {
                isDetachedForPictureInPicture = false
                teardown(playerViewController)
                MobilePictureInPictureKeeper.release(self)
            }
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            completionHandler(!isDetachedForPictureInPicture)
        }

        /// The page went away while PiP keeps playing: stay alive (with the PiP lease) until PiP stops.
        func detachKeepingPictureInPicture(_ controller: AVPlayerViewController) {
            isDetachedForPictureInPicture = true
            bridge?.unregister(ownerID: ownerID)
            bridge = nil
            onUnrecoverableFailure = nil
            onRecovered = nil
            MobilePictureInPictureKeeper.retain(self, controller: controller)
        }

        private func releasePictureInPictureLease() {
            pipLeaseTask?.cancel()
            pipLeaseTask = nil
            guard let token = pipLeaseToken, let lease = leaseProvider else { return }
            pipLeaseToken = nil
            Task { @MainActor in await lease.end(token) }
        }

        func teardown(_ controller: AVPlayerViewController) {
            retryTask?.cancel()
            retryTask = nil
            statusObservation?.invalidate()
            statusObservation = nil
            playIntentObservation?.invalidate()
            playIntentObservation = nil
            if let failedToEndObserver {
                NotificationCenter.default.removeObserver(failedToEndObserver)
                self.failedToEndObserver = nil
            }
            if let timeObserverToken {
                timeObserverPlayer?.removeTimeObserver(timeObserverToken)
                self.timeObserverToken = nil
            }
            timeObserverPlayer = nil
            bridge?.unregister(ownerID: ownerID)
            MobileAudioSessionCoordinator.shared.unregister(ownerID: ownerID)
            releasePictureInPictureLease()
            controller.player?.pause()
            controller.player?.replaceCurrentItem(with: nil)
            controller.player = nil
            source = nil
            automaticRetryCount = 0
            lastKnownTime = .zero
            wasPlaying = false
            pendingResume = nil
            isShowingFailure = false
            itemHasBeenReady = false
            needsRecoveryOnActivate = false
            handledFailureItemID = nil
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.showsPlaybackControls = true
        vc.entersFullScreenWhenPlaybackBegins = false
        vc.allowsPictureInPicturePlayback = true
        vc.view.backgroundColor = .black
        let coordinator = context.coordinator
        vc.delegate = coordinator
        sync(coordinator)
        coordinator.lastManualRetryToken = manualRetryToken
        coordinator.attach(source: source, to: vc)
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        let coordinator = context.coordinator
        sync(coordinator)
        if coordinator.source != source {
            coordinator.lastManualRetryToken = manualRetryToken
            coordinator.attach(source: source, to: uiViewController)
            return
        }
        coordinator.setActive(isActive)
        if coordinator.lastManualRetryToken != manualRetryToken {
            coordinator.lastManualRetryToken = manualRetryToken
            coordinator.retryManually()
        }
    }

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: Coordinator) {
        if coordinator.isPictureInPictureActive {
            coordinator.detachKeepingPictureInPicture(uiViewController)
            return
        }
        coordinator.teardown(uiViewController)
    }

    private func sync(_ coordinator: Coordinator) {
        coordinator.autoPlay = autoPlay
        coordinator.bridge = bridge
        coordinator.onUnrecoverableFailure = onUnrecoverableFailure
        coordinator.onRecovered = onRecovered
        coordinator.automaticRetryLimit = automaticRetryLimit
        coordinator.retriesOnlyAfterReady = retriesOnlyAfterReady
        coordinator.leaseProvider = leaseProvider
        if coordinator.source == nil {
            coordinator.isActive = isActive
        }
    }
}

/// Platform web player fallback. Honors the auto-play preference (no autoplay and user-initiated media
/// by default), reports load failures / web content process termination so the stage can offer「重试」.
struct MobileEmbedStreamWebView: UIViewRepresentable {
    let embed: VideoStreamPlaybackPlan.EmbedPlayer
    let isActive: Bool
    var autoPlay: Bool = false
    let bridge: MobileVideoPlaybackBridge
    var reloadToken: Int = 0
    var onLoadFailed: @MainActor (String) -> Void = { _ in }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let ownerID = UUID()
        var loadedEmbed: VideoStreamPlaybackPlan.EmbedPlayer?
        var loadedAutoPlay = false
        var loadedReloadToken = 0
        weak var bridge: MobileVideoPlaybackBridge?
        var onLoadFailed: (@MainActor (String) -> Void)?

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            report(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            onLoadFailed?("网页播放器已被系统回收，点「重试」重新加载")
        }

        private func report(_ error: Error) {
            let nsError = error as NSError
            guard !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) else { return }
            onLoadFailed?(nsError.localizedDescription)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = autoPlay ? [] : .all
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        if let ua = embed.userAgent {
            webView.customUserAgent = ua
        }
        MobileAudioSessionCoordinator.shared.prepareForPlayback()
        let coordinator = context.coordinator
        MobileAudioSessionCoordinator.shared.webPlayerDidMount(ownerID: coordinator.ownerID)
        webView.navigationDelegate = coordinator
        coordinator.onLoadFailed = onLoadFailed
        coordinator.bridge = bridge
        coordinator.loadedReloadToken = reloadToken
        registerSnapshotBridge(for: webView, coordinator: coordinator)
        loadEmbed(embed, into: webView, coordinator: coordinator)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onLoadFailed = onLoadFailed
        if coordinator.bridge !== bridge {
            coordinator.bridge?.unregister(ownerID: coordinator.ownerID)
            coordinator.bridge = bridge
            registerSnapshotBridge(for: uiView, coordinator: coordinator)
        }
        if coordinator.loadedEmbed != embed || coordinator.loadedReloadToken != reloadToken {
            coordinator.loadedReloadToken = reloadToken
            loadEmbed(embed, into: uiView, coordinator: coordinator)
        }
        if !isActive {
            uiView.pauseAllMediaPlayback(completionHandler: nil)
            uiView.evaluateJavaScript("document.querySelectorAll('video,audio').forEach(e=>e.pause());", completionHandler: nil)
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.bridge?.unregister(ownerID: coordinator.ownerID)
        coordinator.onLoadFailed = nil
        uiView.navigationDelegate = nil
        uiView.pauseAllMediaPlayback(completionHandler: nil)
        uiView.closeAllMediaPresentations(completionHandler: nil)
        uiView.stopLoading()
        uiView.loadHTMLString("<html></html>", baseURL: nil)
        coordinator.loadedEmbed = nil
        MobileAudioSessionCoordinator.shared.webPlayerDidTearDown(ownerID: coordinator.ownerID)
    }

    private func registerSnapshotBridge(for webView: WKWebView, coordinator: Coordinator) {
        bridge.register(ownerID: coordinator.ownerID) { [weak webView] in
            guard let webView else { return nil }
            let config = WKSnapshotConfiguration()
            config.afterScreenUpdates = false
            guard let snapshot = try? await webView.takeSnapshot(configuration: config),
                  let cgImage = snapshot.cgImage,
                  let jpeg = VideoFrameCapture.encodeJPEG(cgImage) else {
                return nil
            }
            return (jpeg, nil)
        }
    }

    private func loadEmbed(
        _ embed: VideoStreamPlaybackPlan.EmbedPlayer,
        into webView: WKWebView,
        coordinator: Coordinator
    ) {
        coordinator.loadedEmbed = embed
        coordinator.loadedAutoPlay = autoPlay
        let (html, baseURL) = VideoPlatformResolver.embedHTML(for: embed, autoPlay: autoPlay)
        webView.loadHTMLString(html, baseURL: baseURL)
    }
}

// MARK: - Native UIScrollView Pinch, Double-Tap, Rotation & Mirror Zoomable Image Canvas

/// Uses a native `UIScrollView` (matching Apple Photos) instead of SwiftUI `MagnificationGesture`
/// so pinch-to-zoom-in / pinch-to-zoom-out, finger-anchored scaling, bounded inertial panning,
/// and `TabView(.page)` horizontal swipes cooperate cleanly without triggering `.navigationTransition(.zoom)`
/// interactive dismissal while shrinking a zoomed-in photo back down to 1.0x.
private struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage
    let transform: PreviewTransformState
    let isActivePage: Bool
    var fitWidthMode: Bool = false
    /// Checkerboard painted on the image view itself, so it covers only the image pixels and follows zoom / rotation.
    var alphaBackdropColor: UIColor? = nil
    let onZoomInteractionChanged: (Bool) -> Void
    let onSingleTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onZoomInteractionChanged: onZoomInteractionChanged,
            onSingleTap: onSingleTap
        )
    }

    func makeUIView(context: Context) -> ZoomablePhotoScrollView {
        let scrollView = ZoomablePhotoScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 6.0
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceHorizontal = false
        scrollView.alwaysBounceVertical = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.decelerationRate = .fast
        scrollView.backgroundColor = .clear

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleSingleTap(_:))
        )
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        context.coordinator.scrollView = scrollView
        scrollView.configure(image: image, transform: transform, fitWidthMode: fitWidthMode)
        scrollView.setAlphaBackdropColor(alphaBackdropColor)
        scrollView.syncPanEnabledForCurrentZoom()
        return scrollView
    }

    func updateUIView(_ scrollView: ZoomablePhotoScrollView, context: Context) {
        context.coordinator.onZoomInteractionChanged = onZoomInteractionChanged
        context.coordinator.onSingleTap = onSingleTap
        scrollView.configure(image: image, transform: transform, fitWidthMode: fitWidthMode)
        scrollView.setAlphaBackdropColor(alphaBackdropColor)
        scrollView.attachPinchPriorityToModalTransitionIfNeeded()

        if !isActivePage && scrollView.zoomScale > 1.01 {
            scrollView.setZoomScale(1.0, animated: false)
            scrollView.centerContent()
            context.coordinator.reportZoomState(false)
        }
        scrollView.syncPanEnabledForCurrentZoom()
        if isActivePage {
            context.coordinator.reportZoomState(scrollView.shouldBlockModalDismiss)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: ZoomablePhotoScrollView?
        var onZoomInteractionChanged: (Bool) -> Void
        var onSingleTap: () -> Void
        private var lastReportedZoomActive = false

        init(
            onZoomInteractionChanged: @escaping (Bool) -> Void,
            onSingleTap: @escaping () -> Void
        ) {
            self.onZoomInteractionChanged = onZoomInteractionChanged
            self.onSingleTap = onSingleTap
        }

        func reportZoomState(_ active: Bool) {
            guard active != lastReportedZoomActive else { return }
            lastReportedZoomActive = active
            onZoomInteractionChanged(active)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? ZoomablePhotoScrollView)?.contentContainerView
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard let photoScroll = scrollView as? ZoomablePhotoScrollView else { return }
            reportZoomState(photoScroll.shouldBlockModalDismiss)
        }

        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
            scrollView.panGestureRecognizer.isEnabled = true
            reportZoomState(true)
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            guard let photoScroll = scrollView as? ZoomablePhotoScrollView else { return }
            photoScroll.centerContent()
            photoScroll.syncPanEnabledForCurrentZoom()
            reportZoomState(photoScroll.shouldBlockModalDismiss)
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            guard let photoScroll = scrollView as? ZoomablePhotoScrollView else { return }
            photoScroll.centerContent()
            if scale <= 1.03 {
                if abs(scrollView.zoomScale - 1.0) > 0.001 {
                    scrollView.setZoomScale(1.0, animated: true)
                }
            }
            photoScroll.syncPanEnabledForCurrentZoom()
            reportZoomState(photoScroll.shouldBlockModalDismiss)
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
                scrollView.syncPanEnabledForCurrentZoom()
                reportZoomState(scrollView.isFitWidthActive && scrollView.contentOffset.y > 6)
            } else {
                let targetScale: CGFloat = min(scrollView.maximumZoomScale, 2.5)
                let tapPoint = gesture.location(in: scrollView.contentContainerView)
                let width = scrollView.bounds.width / targetScale
                let height = scrollView.bounds.height / targetScale
                let rect = CGRect(
                    x: tapPoint.x - width / 2,
                    y: tapPoint.y - height / 2,
                    width: width,
                    height: height
                )
                scrollView.panGestureRecognizer.isEnabled = true
                reportZoomState(true)
                scrollView.zoom(to: rect, animated: true)
            }
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            onSingleTap()
        }
    }
}

/// Native `UIScrollView` container that computes pixel-accurate aspect-fit (or long-strip fit-width)
/// layout (including 90°/270° rotation and horizontal/vertical mirror transforms) and ensures modal
/// zoom-transition pinch recognizers defer to photo zooming.
private final class ZoomablePhotoScrollView: UIScrollView {
    let contentContainerView = UIView()
    private let imageView = UIImageView()

    private var lastBoundsSize: CGSize = .zero
    private var lastImageSize: CGSize = .zero
    private var currentTransform = PreviewTransformState()
    private var requestedFitWidthMode = false
    private(set) var isFitWidthActive = false
    private var configuredTransitionGestures = NSHashTable<UIGestureRecognizer>.weakObjects()
    private var didAttachModalPinchPriority = false

    var shouldBlockModalDismiss: Bool {
        if zoomScale > 1.01 || isZooming || isZoomBouncing {
            return true
        }
        return isFitWidthActive && contentContainerView.frame.height > bounds.height + 1 && contentOffset.y > 6
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentContainerView.backgroundColor = .clear
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = false
        contentContainerView.addSubview(imageView)
        addSubview(contentContainerView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            attachPinchPriorityToModalTransitionIfNeeded()
        } else {
            didAttachModalPinchPriority = false
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1, bounds.height > 1 else { return }
        if lastBoundsSize != bounds.size {
            lastBoundsSize = bounds.size
            if zoomScale <= 1.01 {
                updateFittedLayout()
            } else {
                centerContent()
            }
        } else {
            centerContent()
        }
    }

    func setAlphaBackdropColor(_ color: UIColor?) {
        let next = color ?? .clear
        if imageView.backgroundColor != next {
            imageView.backgroundColor = next
        }
    }

    func configure(image: UIImage, transform: PreviewTransformState, fitWidthMode: Bool = false) {
        let imageChanged = imageView.image !== image
        let imageSizeChanged = lastImageSize != image.size
        let transformChanged = currentTransform != transform
        let fitModeChanged = requestedFitWidthMode != fitWidthMode

        if imageChanged {
            imageView.image = image
            lastImageSize = image.size
        }
        currentTransform = transform
        requestedFitWidthMode = fitWidthMode

        if imageSizeChanged || transformChanged || fitModeChanged || contentContainerView.bounds.size == .zero {
            if zoomScale > 1.01 && (transformChanged || fitModeChanged) {
                setZoomScale(1.0, animated: false)
            }
            if zoomScale <= 1.01 {
                updateFittedLayout()
            } else {
                applyImageTransformOnly()
                centerContent()
            }
        }
    }

    func updateFittedLayout() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let rawSize = imageView.image?.size ?? CGSize(width: 1, height: 1)
        let isQuarterTurn = currentTransform.displayRotationDegrees == 90 || currentTransform.displayRotationDegrees == 270
        let visualAspect = isQuarterTurn
            ? (rawSize.width > 0 ? rawSize.height / rawSize.width : 1.0)
            : (rawSize.height > 0 ? rawSize.width / rawSize.height : 1.0)

        let availW = bounds.width
        let availH = bounds.height
        let useFitWidth = requestedFitWidthMode && !isQuarterTurn && (availW / availH > visualAspect)
        isFitWidthActive = useFitWidth

        let fittedSize: CGSize
        if useFitWidth {
            fittedSize = CGSize(width: availW, height: availW / max(0.0001, visualAspect))
        } else if availW / availH > visualAspect {
            fittedSize = CGSize(width: availH * visualAspect, height: availH)
        } else {
            fittedSize = CGSize(width: availW, height: availW / max(0.0001, visualAspect))
        }

        let imageScale = imageView.image?.scale ?? 1.0
        let pixelLong = max(rawSize.width * imageScale, rawSize.height * imageScale)
        let fitLong = max(1, max(fittedSize.width, fittedSize.height))
        maximumZoomScale = min(16.0, max(6.0, (pixelLong / fitLong) * 3.0))

        contentContainerView.transform = .identity
        contentContainerView.frame = CGRect(origin: .zero, size: fittedSize)
        contentSize = fittedSize
        applyImageTransformOnly()
        centerContent()
        if useFitWidth {
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
        }
        syncPanEnabledForCurrentZoom()
    }

    private func applyImageTransformOnly() {
        let baseSize = contentContainerView.bounds.size
        let isQuarterTurn = currentTransform.displayRotationDegrees == 90 || currentTransform.displayRotationDegrees == 270
        let imageBoundsSize = isQuarterTurn
            ? CGSize(width: baseSize.height, height: baseSize.width)
            : baseSize

        imageView.transform = .identity
        imageView.bounds = CGRect(origin: .zero, size: imageBoundsSize)
        imageView.center = CGPoint(x: baseSize.width / 2, y: baseSize.height / 2)

        let radians = CGFloat(currentTransform.rotationDegrees) * .pi / 180.0
        let flipX: CGFloat = currentTransform.flipHorizontal ? -1 : 1
        let flipY: CGFloat = currentTransform.flipVertical ? -1 : 1
        imageView.transform = CGAffineTransform(rotationAngle: radians)
            .concatenating(CGAffineTransform(scaleX: flipX, y: flipY))
    }

    func syncPanEnabledForCurrentZoom() {
        let canScrollLongStrip = isFitWidthActive && contentContainerView.frame.height > bounds.height + 1
        let shouldPan = zoomScale > 1.01 || isZooming || isZoomBouncing || canScrollLongStrip
        if panGestureRecognizer.isEnabled != shouldPan {
            panGestureRecognizer.isEnabled = shouldPan
        }
    }

    func centerContent() {
        let boundsSize = bounds.size
        let contentFrame = contentContainerView.frame
        let horizontalInset = max(0, (boundsSize.width - contentFrame.width) * 0.5)
        let verticalInset = max(0, (boundsSize.height - contentFrame.height) * 0.5)
        let targetInset = UIEdgeInsets(
            top: verticalInset,
            left: horizontalInset,
            bottom: verticalInset,
            right: horizontalInset
        )
        if contentInset != targetInset {
            contentInset = targetInset
        }
    }

    /// Ensures any pinch-to-dismiss gesture attached to the presented `.navigationTransition(.zoom)`
    /// modal defers to `UIScrollView.pinchGestureRecognizer` whenever two fingers are pinching a photo.
    func attachPinchPriorityToModalTransitionIfNeeded() {
        guard !didAttachModalPinchPriority,
              let scrollPinch = pinchGestureRecognizer,
              let modalVC = ZoomDismissTransitionLookup.presentedModalViewController(from: self) else {
            return
        }
        let recognizers = ZoomDismissTransitionLookup.modalTransitionDismissRecognizers(for: modalVC)
        for recognizer in recognizers {
            guard !configuredTransitionGestures.contains(recognizer) else { continue }
            let typeName = String(describing: type(of: recognizer))
            if recognizer is UIPinchGestureRecognizer
                || typeName.localizedCaseInsensitiveContains("Pinch")
                || (typeName.localizedCaseInsensitiveContains("Zoom") && !(recognizer is UIPanGestureRecognizer)) {
                recognizer.require(toFail: scrollPinch)
                configuredTransitionGestures.add(recognizer)
            }
        }
        if !recognizers.isEmpty {
            didAttachModalPinchPriority = true
        }
    }
}

/// Shared modal zoom-transition recognizer discovery helper. Strictly scopes to the presented
/// `fullScreenCover` view controller and its own presentation container, never touching
/// SwiftUI's internal button/hosting recognizers or child `UIScrollView`s.
@MainActor
private enum ZoomDismissTransitionLookup {
    static func presentedModalViewController(from responder: UIResponder) -> UIViewController? {
        var current: UIResponder? = responder
        var foundVC: UIViewController?
        while let next = current {
            if let vc = next as? UIViewController {
                foundVC = vc
                break
            }
            current = next.next
        }
        guard var vc = foundVC else { return nil }
        while let parent = vc.parent, vc.presentingViewController == nil {
            vc = parent
        }
        return vc.presentingViewController != nil ? vc : nil
    }

    static func modalTransitionDismissRecognizers(for modalVC: UIViewController) -> [UIGestureRecognizer] {
        let excludedView = modalVC.presentingViewController?.view
        var hostViews: [UIView] = []
        var seenViews = Set<ObjectIdentifier>()

        for candidate in [modalVC.view, modalVC.view?.superview, modalVC.presentationController?.containerView] {
            guard let view = candidate, view !== excludedView else { continue }
            if seenViews.insert(ObjectIdentifier(view)).inserted {
                hostViews.append(view)
            }
        }

        var matches: [UIGestureRecognizer] = []
        var seenRecognizers = Set<ObjectIdentifier>()
        for view in hostViews {
            for recognizer in view.gestureRecognizers ?? [] {
                guard seenRecognizers.insert(ObjectIdentifier(recognizer)).inserted else { continue }
                if isZoomTransitionDismissRecognizer(recognizer) {
                    matches.append(recognizer)
                }
            }
        }
        return matches
    }

    private static func isZoomTransitionDismissRecognizer(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer.view is UIScrollView { return false }
        if recognizer is UITapGestureRecognizer || recognizer is UILongPressGestureRecognizer {
            return false
        }
        let typeName = String(describing: type(of: recognizer))
        // Never disable SwiftUI's own hosting gesture recognizers (buttons, menus, taps).
        if typeName.contains("SwiftUI") { return false }
        if recognizer is UIPinchGestureRecognizer || recognizer is UIPanGestureRecognizer {
            return true
        }
        return typeName.localizedCaseInsensitiveContains("Zoom")
            || typeName.localizedCaseInsensitiveContains("Dismiss")
            || typeName.localizedCaseInsensitiveContains("Transition")
    }
}

/// Temporarily disables `.navigationTransition(.zoom)`'s interactive dismiss recognizers while the
/// currently displayed photo is zoomed in (`zoomScale > 1.01`) or actively pinching/bouncing back
/// to `1.0x`, restoring them immediately once settled back at `1.0x` so swipe-down-to-dismiss
/// remains effortless at resting scale.
private struct ZoomDismissCoordinatorBridge: UIViewControllerRepresentable {
    let isZoomedOrZooming: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let vc = UIViewController()
        vc.view.isUserInteractionEnabled = false
        vc.view.backgroundColor = .clear
        return vc
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        context.coordinator.apply(isZoomedOrZooming: isZoomedOrZooming, from: uiViewController)
    }

    static func dismantleUIViewController(_ uiViewController: UIViewController, coordinator: Coordinator) {
        coordinator.restoreAll()
    }

    @MainActor
    final class Coordinator {
        private var disabledRecognizers: [WeakGestureBox] = []

        private final class WeakGestureBox {
            weak var recognizer: UIGestureRecognizer?
            init(_ recognizer: UIGestureRecognizer) {
                self.recognizer = recognizer
            }
        }

        func apply(isZoomedOrZooming: Bool, from viewController: UIViewController) {
            if isZoomedOrZooming {
                guard let modalVC = ZoomDismissTransitionLookup.presentedModalViewController(from: viewController) else {
                    return
                }
                for recognizer in ZoomDismissTransitionLookup.modalTransitionDismissRecognizers(for: modalVC) {
                    guard recognizer.isEnabled else { continue }
                    recognizer.isEnabled = false
                    disabledRecognizers.append(WeakGestureBox(recognizer))
                }
            } else {
                restoreAll()
            }
        }

        func restoreAll() {
            for box in disabledRecognizers {
                box.recognizer?.isEnabled = true
            }
            disabledRecognizers.removeAll()
        }
    }
}

// MARK: - Full 2-Tab Detail Inspector (Info | Similar Assets)

private struct DetailInspectorPanel: View {
    private enum FocusField: Hashable {
        case title
        case tag
        case notes
    }

    @Bindable var store: MobileAppStore
    let asset: AssetRecord
    @Binding var selectedTab: AssetDetailView.DetailInspectorTab
    @Binding var isTextFieldFocused: Bool
    let onSelectAsset: (UUID) -> Void
    let onOpenDiffPair: (UUID, UUID) -> Void
    let onRequestMergeSheet: () -> Void
    let onFilterByColor: (String) -> Void
    let onFilterByTag: (String) -> Void
    let onDismissDetail: () -> Void
    let onTitleSaved: (AssetRecord) -> Void
    var onReleaseLocalVideo: (() -> Void)? = nil
    var clipStudio: MobileClipStudioModel? = nil
    var onClipAction: ((MobileInspectorClipAction) -> Void)? = nil
    var onRequestVideoDownload: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.mobileAccentSource) private var accentSource
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState private var focusedField: FocusField?
    @State private var titleDraft: String = ""
    @State private var notesDraft: String = ""
    @State private var loadedAssetID: UUID? = nil
    @State private var loadedTitleBaseline: String = ""
    @State private var loadedNotesBaseline: String = ""
    @State private var isSavingNotes = false
    @State private var newTagText: String = ""
    @State private var isTagAutocompleteFocused: Bool = false
    @State private var isInspectorFolderPickerPresented: Bool = false
    @State private var isInspectorCustomizePresented: Bool = false
    /// Loaded preview with the asset and thumbnail revision it belongs to; never shown for another asset.
    @State private var inspectorPreviewImage: (assetID: UUID, revision: Int, image: UIImage)?
    @State private var inspectorCustomizeEditMode: EditMode = .inactive
    /// Live drag translation; `@GestureState` resets itself if the drag is cancelled.
    @GestureState private var inspectorPreviewDragTranslation: CGFloat?
    @State private var inspectorPreviewDragStartHeight: CGFloat?

    private var liveInspectorPreviewHeight: CGFloat? {
        guard let translation = inspectorPreviewDragTranslation, let start = inspectorPreviewDragStartHeight else {
            return nil
        }
        return MobileAppStore.clampedInspectorPreviewHeight(start + translation)
    }

    private static let customizableSections: [InspectorInfoSection] = [
        .previewIdentity,
        .colorsAndTags,
        .notesAndOCR,
        .mediaSpecs,
        .aiGeneration,
        .photoExif,
        .socialMediaExtract,
    ]

    private func sectionExpandedBinding(for section: InspectorInfoSection) -> Binding<Bool> {
        Binding(
            get: { !store.isInspectorSectionCollapsed(section) },
            set: { expanded in
                store.setInspectorSectionCollapsed(section, collapsed: !expanded)
            }
        )
    }

    private func copyTagText(_ text: String, toast: String) {
        UIPasteboard.general.string = text
        MobileHaptics.light()
        store.showToast(toast, tone: .info)
    }

    private var activeAccent: Color {
        MobileTheme.accent(for: colorScheme, source: accentSource)
    }

    /// Storage state of a bookmark's bound video, with release (via the detail page so its own player
    /// and lease step aside first) or in-place download.
    @ViewBuilder
    private var inspectorBookmarkVideoControls: some View {
        if asset.isReleasableBookmarkVideo {
            HStack(spacing: 8) {
                Label(
                    asset.pinnedOffline ? "本地视频（离线保留）" : "本地视频（临时缓存）",
                    systemImage: "checkmark.circle.fill"
                )
                .font(MobileTheme.text(.body, weight: .medium))
                .foregroundStyle(MobileTheme.positive(for: colorScheme))
                Spacer(minLength: 4)
                if asset.fileSizeBytes > 0 {
                    Text(MobileFormatters.byteCount(asset.fileSizeBytes))
                        .font(MobileTheme.text(.caption).monospacedDigit())
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                }
            }
            Button {
                MobileHaptics.light()
                if let onReleaseLocalVideo {
                    onReleaseLocalVideo()
                } else {
                    let id = asset.id
                    Task { await store.releaseBookmarkLocalVideos(assetIDs: [id], forcePinned: true) }
                }
            } label: {
                Label("释放本地缓存，还原为在线书签", systemImage: "icloud.and.arrow.up")
            }
            .buttonStyle(MobileButtonStyle(.standard, size: .sm, fullWidth: true))
            .disabled(store.isManagingVideoCache)
        } else if asset.hasPlayableBoundVideo {
            Label("原视频在云端，播放时自动拉取", systemImage: "icloud")
                .font(MobileTheme.text(.body))
                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
        } else {
            Button {
                MobileHaptics.light()
                if let onRequestVideoDownload {
                    onRequestVideoDownload()
                } else {
                    let target = asset
                    Task { await store.downloadBookmarkVideoInPlace(target, storagePolicy: .temporaryCache) }
                }
            } label: {
                Label("下载到本地…", systemImage: "arrow.down.circle")
            }
            .buttonStyle(MobileButtonStyle(.accent, size: .sm, fullWidth: true))
        }
    }

    private var supportsVideoClips: Bool {
        asset.supportsVideoClipStudio
    }

    var body: some View {
        ZStack(alignment: .top) {
            MobileTheme.inspectorBackground(for: colorScheme)
                .ignoresSafeArea()

            // Subtle ambient top wash echoing the active asset's dominant swatch (DESIGN.md §2.3)
            if let primaryHex = asset.dominantColors.first?.hex {
                LinearGradient(
                    colors: [
                        MobileTheme.ambientTint(from: primaryHex, scheme: colorScheme),
                        .clear
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 180)
                .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Picker("检查器", selection: $selectedTab) {
                        ForEach(AssetDetailView.DetailInspectorTab.allCases, id: \.self) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)

                    if selectedTab == .info {
                        Button {
                            MobileHaptics.light()
                            isInspectorCustomizePresented = true
                        } label: {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(
                                        store.isInspectorVisibilityCustomized
                                            ? activeAccent
                                            : MobileTheme.secondaryInk(for: colorScheme)
                                    )
                                if store.isInspectorVisibilityCustomized {
                                    Circle()
                                        .fill(activeAccent)
                                        .frame(width: 6, height: 6)
                                        .offset(x: 3, y: -3)
                                }
                            }
                        }
                        .buttonStyle(MobileButtonStyle(.subtle, size: .icon, iconDimension: 32))
                        .accessibilityLabel("自定义检查器板块")
                        .sheet(isPresented: $isInspectorCustomizePresented) {
                            inspectorCustomizationSheet
                                .presentationDetents([.medium, .large])
                                .presentationDragIndicator(.visible)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Rectangle()
                    .fill(MobileTheme.hairline(for: colorScheme))
                    .frame(height: MobileTheme.resolvedHairlineWidth(reduceTransparency: reduceTransparency))

                if selectedTab == .info {
                    infoTabContent
                } else {
                    similarTabContent
                }
            }
        }
        .onAppear { syncDrafts() }
        .onChange(of: focusedField) { _, newValue in
            isTextFieldFocused = (newValue != nil) || isTagAutocompleteFocused
        }
        .onChange(of: isTagAutocompleteFocused) { _, focused in
            isTextFieldFocused = focused || (focusedField != nil)
        }
        .onChange(of: asset.id) { _, _ in
            flushPendingDrafts()
            syncDrafts()
        }
        .onChange(of: asset.title) { _, newValue in
            if loadedAssetID == asset.id && titleDraft == loadedTitleBaseline {
                titleDraft = newValue
                loadedTitleBaseline = newValue
            }
        }
        .onChange(of: asset.notes) { _, newValue in
            if loadedAssetID == asset.id && notesDraft == loadedNotesBaseline {
                notesDraft = newValue
                loadedNotesBaseline = newValue
            }
        }
        .onDisappear {
            isTextFieldFocused = false
            flushPendingDrafts()
        }
    }

    private func syncDrafts() {
        loadedAssetID = asset.id
        titleDraft = asset.title
        notesDraft = asset.notes
        loadedTitleBaseline = asset.title
        loadedNotesBaseline = asset.notes
    }

    private func flushPendingDrafts() {
        guard let targetID = loadedAssetID else { return }
        let trimmedTitle = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleChanged = !trimmedTitle.isEmpty && trimmedTitle != loadedTitleBaseline
        let notesChanged = notesDraft != loadedNotesBaseline
        guard titleChanged || notesChanged else { return }

        let nextTitle: String? = titleChanged ? trimmedTitle : nil
        let nextNotes: String? = notesChanged ? notesDraft : nil
        if titleChanged { loadedTitleBaseline = trimmedTitle }
        if notesChanged { loadedNotesBaseline = notesDraft }
        saveDrafts(assetID: targetID, title: nextTitle, notes: nextNotes)
    }

    private var inspectorCustomizationSheet: some View {
        let hasCollapsedVisible = customizableSections.contains {
            !store.isInspectorSectionHidden($0) && store.isInspectorSectionCollapsed($0)
        }
        return NavigationStack {
            List {
                Section {
                    ForEach(customizableSections) { section in
                        let isHidden = store.isInspectorSectionHidden(section)
                        let isCollapsed = store.isInspectorSectionCollapsed(section)
                        HStack(spacing: 12) {
                            Button {
                                MobileHaptics.light()
                                store.toggleInspectorSectionHidden(section)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: isHidden ? "eye.slash" : "eye")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(isHidden ? MobileTheme.tertiaryInk(for: colorScheme) : activeAccent)
                                        .frame(width: 22)
                                    Text(section.defaultTitle)
                                        .font(MobileTheme.text(.body, weight: isHidden ? .regular : .medium))
                                        .foregroundStyle(isHidden ? MobileTheme.tertiaryInk(for: colorScheme) : .primary)
                                        .strikethrough(isHidden, color: MobileTheme.tertiaryInk(for: colorScheme))
                                    Spacer(minLength: 4)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                MobileHaptics.light()
                                store.toggleInspectorSectionCollapsed(section)
                            } label: {
                                Text(isCollapsed ? "已折叠" : "展开")
                                    .font(MobileTheme.text(.caption, weight: .medium))
                                    .foregroundStyle(
                                        isHidden
                                            ? MobileTheme.tertiaryInk(for: colorScheme).opacity(0.45)
                                            : (isCollapsed ? MobileTheme.secondaryInk(for: colorScheme) : activeAccent)
                                    )
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(
                                        isHidden
                                            ? Color.clear
                                            : (isCollapsed
                                                ? MobileTheme.surfaceSubtle(for: colorScheme)
                                                : MobileTheme.accentSoft(for: colorScheme, source: accentSource)),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(isHidden)
                        }
                        .padding(.vertical, 2)
                    }
                    .onMove { source, destination in
                        MobileHaptics.light()
                        store.moveInspectorSections(customizableSections, fromOffsets: source, toOffset: destination)
                    }
                } header: {
                    Text("顺序、显示与折叠")
                } footer: {
                    Text(horizontalSizeClass == .regular
                         ? "点「排序」后拖动调整板块顺序；也可长按检查器里的板块标题上移、下移或隐藏。详细信息默认折叠。"
                         : "点「排序」后拖动调整板块顺序。详细信息默认折叠，也可在检查器中轻点板块标题展开或收起。")
                }

                Section {
                    if hasCollapsedVisible {
                        Button("全部展开") {
                            MobileHaptics.light()
                            store.expandAllInspectorSections()
                        }
                    }
                    if store.isInspectorLayoutCustomized {
                        Button("恢复默认设置") {
                            MobileHaptics.light()
                            store.resetInspectorCustomization()
                            store.showToast("已恢复检查器默认设置", tone: .info)
                        }
                    }
                }
            }
            .environment(\.editMode, $inspectorCustomizeEditMode)
            .navigationTitle("自定义检查器板块")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(inspectorCustomizeEditMode.isEditing ? "结束排序" : "排序") {
                        withAnimation {
                            inspectorCustomizeEditMode = inspectorCustomizeEditMode.isEditing ? .inactive : .active
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        inspectorCustomizeEditMode = .inactive
                        isInspectorCustomizePresented = false
                    }
                }
            }
        }
    }

    /// Sections the iOS inspector can render (no quick-actions or GitHub cards here).
    private static let supportedSections: Set<InspectorInfoSection> = [
        .previewIdentity, .colorsAndTags, .notesAndOCR, .aiGeneration,
        .photoExif, .videoSpecs, .mediaSpecs, .socialMediaExtract
    ]

    /// Online-only video bookmark: nothing bound or downloaded, playback streams from the site.
    private var isOnlineOnlyVideoBookmark: Bool {
        asset.isVideoBookmark && !asset.hasAttachedVideoFile
    }

    /// `视频规格` appears for any asset with displayable `videoMetadata`, and for online-only video
    /// bookmarks (to say the original is not downloaded); never as an empty section.
    private var showsVideoSpecs: Bool {
        VideoSpecFormatter.hasDisplayableSpecs(asset.richMetadata?.videoMetadata) || isOnlineOnlyVideoBookmark
    }

    private var socialSectionApplies: Bool {
        if asset.mediaKind == .webBookmark,
           asset.hasPlayableBoundVideo || asset.richMetadata?.socialPost?.isZeroDownloadVideoBookmark == true
            || asset.richMetadata?.webPage?.attachments.contains(where: { $0.kind == .video }) == true {
            return true
        }
        return asset.richMetadata?.socialPost.map { !$0.effectiveAttachments.isEmpty } ?? false
    }

    private func sectionHasContent(_ section: InspectorInfoSection) -> Bool {
        switch section {
        case .previewIdentity, .colorsAndTags, .notesAndOCR, .mediaSpecs:
            return true
        case .aiGeneration:
            return asset.richMetadata?.aiGeneration?.isEmpty == false
        case .photoExif:
            return asset.richMetadata?.photoExif?.hasMeaningfulCameraExif == true
        case .videoSpecs:
            return showsVideoSpecs
        case .socialMediaExtract:
            return socialSectionApplies
        case .quickActions, .githubRepo:
            return false
        }
    }

    /// Sections in the saved order, minus hidden ones and conditional ones without data for this asset.
    private var orderedVisibleSections: [InspectorInfoSection] {
        store.inspectorInfoSectionOrder.filter {
            Self.supportedSections.contains($0) && !store.isInspectorSectionHidden($0) && sectionHasContent($0)
        }
    }

    private var customizableSections: [InspectorInfoSection] {
        store.inspectorInfoSectionOrder.filter { Self.supportedSections.contains($0) }
    }

    private func sectionMenuActions(
        for section: InspectorInfoSection,
        visibleSections: [InspectorInfoSection]
    ) -> MobileInspectorSectionMenuActions? {
        guard horizontalSizeClass == .regular else { return nil }
        let index = visibleSections.firstIndex(of: section)
        return MobileInspectorSectionMenuActions(
            canMoveUp: index.map { $0 > 0 } ?? false,
            canMoveDown: index.map { $0 < visibleSections.count - 1 } ?? false,
            isCollapsed: store.isInspectorSectionCollapsed(section),
            isCustomized: store.isInspectorLayoutCustomized,
            onMoveUp: { store.stepInspectorSection(section, delta: -1, visibleSections: visibleSections) },
            onMoveDown: { store.stepInspectorSection(section, delta: 1, visibleSections: visibleSections) },
            onMoveToTop: { store.moveInspectorSectionToTop(section) },
            onMoveToBottom: { store.moveInspectorSectionToBottom(section) },
            onToggleCollapse: { store.toggleInspectorSectionCollapsed(section) },
            onHide: {
                store.setInspectorSectionHidden(section, hidden: true)
                store.showToast(
                    "已隐藏「\(section.defaultTitle)」板块",
                    tone: .info,
                    actionTitle: "撤销",
                    onAction: { store.setInspectorSectionHidden(section, hidden: false) }
                )
            },
            onReset: {
                store.resetInspectorCustomization()
                store.showToast("已恢复检查器默认设置", tone: .info)
            }
        )
    }

    private var infoTabContent: some View {
        let strokeWidth = MobileTheme.resolvedHairlineWidth(reduceTransparency: reduceTransparency)
        let visibleSections = orderedVisibleSections

        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if visibleSections.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                        Text("已隐藏全部检查器板块")
                            .font(MobileTheme.text(.body, weight: .medium))
                            .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        Button {
                            MobileHaptics.light()
                            store.resetInspectorCustomization()
                            store.showToast("已恢复检查器默认设置", tone: .info)
                        } label: {
                            Label("恢复默认板块", systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(MobileButtonStyle(.accent, size: .sm))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                    .padding(.horizontal, 16)
                }

                ForEach(Array(visibleSections.enumerated()), id: \.element) { index, section in
                    inspectorSection(section, showsTopDivider: index > 0, strokeWidth: strokeWidth)
                        .environment(\.mobileInspectorSectionMenu, sectionMenuActions(for: section, visibleSections: visibleSections))
                }

                VStack(spacing: 0) {
                    Rectangle()
                        .fill(MobileTheme.hairline(for: colorScheme))
                        .frame(height: strokeWidth)

                    Button {
                        let targetID = asset.id
                        let wasTrashed = asset.isTrashed
                        Task {
                            let outcome: AssetPatchOutcome?
                            if wasTrashed {
                                outcome = await store.patchAssets(
                                    AssetBatchPatch(assetIDs: [targetID], isTrashed: false),
                                    successToast: "已恢复素材"
                                )
                            } else {
                                outcome = await store.patchAssets(
                                    AssetBatchPatch(assetIDs: [targetID], isTrashed: true),
                                    successToast: "已移入回收站",
                                    actionTitle: "撤销",
                                    onAction: {
                                        Task {
                                            await store.patchAssets(
                                                AssetBatchPatch(assetIDs: [targetID], isTrashed: false),
                                                successToast: "已撤销移入回收站"
                                            )
                                        }
                                    }
                                )
                            }
                            if outcome != nil {
                                onDismissDetail()
                            }
                        }
                    } label: {
                        Label(
                            asset.isTrashed ? "从回收站恢复" : "移至回收站",
                            systemImage: asset.isTrashed ? "arrow.uturn.backward" : "trash"
                        )
                    }
                    .buttonStyle(MobileButtonStyle(asset.isTrashed ? .standard : .destructive, size: .sm, fullWidth: true))
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                }
            }
            .padding(.bottom, 20)
        }
        .charkleDismissKeyboardOnScroll()
    }

    /// Version stack follows the overview section and clip annotations follow notes (macOS parity).
    @ViewBuilder
    private func inspectorSection(_ section: InspectorInfoSection, showsTopDivider: Bool, strokeWidth: CGFloat) -> some View {
        switch section {
        case .previewIdentity:
            VStack(alignment: .leading, spacing: 0) {
                previewIdentitySection(showsTopDivider: showsTopDivider, strokeWidth: strokeWidth)
                InspectorVersionStackCard(
                    store: store,
                    asset: asset,
                    onSelectVersion: { member in
                        onSelectAsset(member.id)
                    },
                    onOpenDiff: { baseID, targetID in
                        onOpenDiffPair(baseID, targetID)
                    },
                    onRequestMergeSheet: onRequestMergeSheet
                )
                .environment(\.mobileInspectorSectionMenu, nil)
            }
        case .colorsAndTags:
            colorsAndTagsSection(showsTopDivider: showsTopDivider, strokeWidth: strokeWidth)
        case .notesAndOCR:
            VStack(alignment: .leading, spacing: 0) {
                notesSection(showsTopDivider: showsTopDivider, strokeWidth: strokeWidth)
                if supportsVideoClips {
                    videoClipAnnotationsSection
                        .environment(\.mobileInspectorSectionMenu, nil)
                }
            }
        case .aiGeneration:
            aiGenerationSection(showsTopDivider: showsTopDivider)
        case .photoExif:
            photoExifSection(showsTopDivider: showsTopDivider)
        case .videoSpecs:
            videoSpecsSection(showsTopDivider: showsTopDivider)
        case .mediaSpecs:
            mediaSpecsSection(showsTopDivider: showsTopDivider)
        case .socialMediaExtract:
            socialMediaSection(showsTopDivider: showsTopDivider)
        case .quickActions, .githubRepo:
            EmptyView()
        }
    }

    @ViewBuilder
    private func previewIdentitySection(showsTopDivider: Bool, strokeWidth: CGFloat) -> some View {
        MobileInspectorSection(
            "基本信息",
            showsTopDivider: showsTopDivider,
            isExpanded: sectionExpandedBinding(for: .previewIdentity)
        ) {
            if horizontalSizeClass == .regular {
                resizableInspectorPreview
            }
            TextField("标题", text: $titleDraft)
                .focused($focusedField, equals: .title)
                .font(MobileTheme.text(.body, weight: .semibold))
                .onSubmit { saveTitle() }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(
                    MobileTheme.inspectorFieldSurface(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
                        .strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: strokeWidth)
                )

            HStack {
                Text("评分")
                    .font(MobileTheme.text(.body))
                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                Spacer()
                HStack(spacing: 4) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            let next = asset.rating == star ? 0 : star
                            Task {
                                await store.patchAssets(AssetBatchPatch(assetIDs: [asset.id], rating: next))
                            }
                        } label: {
                            Image(systemName: star <= asset.rating ? "star.fill" : "star")
                                .font(.system(size: 16))
                                .foregroundStyle(
                                    star <= asset.rating
                                        ? MobileTheme.starGold
                                        : MobileTheme.tertiaryInk(for: colorScheme)
                                )
                                .frame(width: 26, height: 26)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack {
                Text("文件夹")
                    .font(MobileTheme.text(.body))
                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                Spacer()
                Menu {
                    Button {
                        Task {
                            await store.patchAssets(
                                AssetBatchPatch(assetIDs: [asset.id], folderAssignment: .inbox),
                                successToast: "已移回收件箱"
                            )
                        }
                    } label: {
                        Label(
                            asset.folderID == nil ? "收件箱  ✓" : "收件箱",
                            systemImage: "tray"
                        )
                    }
                    if !store.folderTree.isEmpty {
                        Divider()
                        HierarchicalFolderMenuContent(
                            nodes: store.folderTree,
                            currentFolderID: asset.folderID
                        ) { folderID, folderName in
                            Task {
                                await store.patchAssets(
                                    AssetBatchPatch(assetIDs: [asset.id], folderAssignment: .folder(folderID)),
                                    successToast: "已归档到「\(folderName)」"
                                )
                            }
                        }
                        Divider()
                        Button {
                            isInspectorFolderPickerPresented = true
                        } label: {
                            Label("按层级浏览并搜索…", systemImage: "list.bullet.indent")
                        }
                    }
                } label: {
                    MobileMenuTriggerLabel(title: folderName)
                }
            }
            .sheet(isPresented: $isInspectorFolderPickerPresented) {
                NavigationStack {
                    HierarchicalFolderPickerSheet(
                        title: "选择文件夹",
                        folderTree: store.folderTree,
                        currentFolderID: asset.folderID,
                        onPick: { folderID, pickedName in
                            let id = asset.id
                            isInspectorFolderPickerPresented = false
                            Task {
                                await store.patchAssets(
                                    AssetBatchPatch(
                                        assetIDs: [id],
                                        folderAssignment: folderID.map { .folder($0) } ?? .inbox
                                    ),
                                    successToast: folderID == nil ? "已移回收件箱" : "已归档到「\(pickedName)」"
                                )
                            }
                        }
                    )
                }
                .presentationDetents([.medium, .large])
            }

            Toggle(asset.isReleasableBookmarkVideo ? "离线保留原视频" : "离线置顶原图", isOn: Binding(
                get: { asset.pinnedOffline },
                set: { next in
                    if asset.isReleasableBookmarkVideo {
                        let id = asset.id
                        Task { await store.setDownloadedVideoPinnedOffline(assetID: id, pinned: next) }
                        return
                    }
                    Task {
                        await store.patchAssets(
                            AssetBatchPatch(assetIDs: [asset.id], pinnedOffline: next),
                            successToast: next ? "已置顶离线原图" : "已取消离线置顶"
                        )
                    }
                }
            ))
            .font(MobileTheme.text(.body))
            .tint(activeAccent)
        }
    }

    @ViewBuilder
    private func colorsAndTagsSection(showsTopDivider: Bool, strokeWidth: CGFloat) -> some View {
        if !asset.dominantColors.isEmpty {
            MobileInspectorSection(
                "主色板",
                showsTopDivider: showsTopDivider,
                isExpanded: sectionExpandedBinding(for: .colorsAndTags)
            ) {
                HStack(spacing: 8) {
                    ForEach(asset.dominantColors.prefix(6), id: \.hex) { swatch in
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
                                .fill(Color(charkleHex: swatch.hex))
                                .frame(height: 36)
                                .overlay(
                                    RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
                                        .strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: strokeWidth)
                                )
                                .onTapGesture {
                                    UIPasteboard.general.string = swatch.hex
                                    MobileHaptics.light()
                                    store.showToast("已复制色值 \(swatch.hex)", tone: .info)
                                }
                                .contextMenu {
                                    Button("复制色值 \(swatch.hex)", systemImage: "doc.on.doc") {
                                        UIPasteboard.general.string = swatch.hex
                                    }
                                    Button("按此颜色筛图", systemImage: "paintpalette") {
                                        onFilterByColor(swatch.hex)
                                    }
                                }
                            Text(swatch.hex.replacingOccurrences(of: "#", with: ""))
                                .font(MobileTheme.text(.caption, design: .monospaced))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                        }
                    }
                }
            }
        }

        MobileInspectorSection(
            "标签",
            showsTopDivider: asset.dominantColors.isEmpty ? showsTopDivider : true,
            isExpanded: sectionExpandedBinding(for: .colorsAndTags),
            headerTrailing: {
                if asset.tags.count >= 2 {
                    Button {
                        copyTagText(
                            asset.tags.joined(separator: ", "),
                            toast: "已复制全部 \(asset.tags.count) 个标签"
                        )
                    } label: {
                        Label("复制全部", systemImage: "doc.on.doc")
                            .font(MobileTheme.text(.caption, weight: .medium))
                            .foregroundStyle(activeAccent)
                    }
                    .buttonStyle(.plain)
                }
            }
        ) {
            if !asset.tags.isEmpty {
                FlowTagGrid(tags: asset.tags) { tag in
                    HStack(spacing: 4) {
                        Button("#\(tag)") {
                            copyTagText(tag, toast: "已复制标签「\(tag)」")
                        }
                        .font(MobileTheme.text(.caption, weight: .medium))
                        .buttonStyle(.plain)
                        .accessibilityHint("轻点复制标签文字")
                        Button {
                            Task {
                                await store.patchAssets(AssetBatchPatch(assetIDs: [asset.id], removeTags: [tag]))
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(MobileTheme.text(.caption, weight: .semibold))
                                .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("移除标签 \(tag)")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(MobileTheme.inspectorFieldSurface(for: colorScheme), in: Capsule())
                    .contextMenu {
                        Button {
                            copyTagText(tag, toast: "已复制标签「\(tag)」")
                        } label: {
                            Label("复制标签文字", systemImage: "doc.on.doc")
                        }
                        Button {
                            copyTagText("#\(tag)", toast: "已复制标签「#\(tag)」")
                        } label: {
                            Label("复制 #\(tag)", systemImage: "number")
                        }
                        Button {
                            onFilterByTag(tag)
                        } label: {
                            Label("按此标签筛选", systemImage: "line.3.horizontal.decrease.circle")
                        }
                        Divider()
                        Button(role: .destructive) {
                            Task {
                                await store.patchAssets(AssetBatchPatch(assetIDs: [asset.id], removeTags: [tag]))
                            }
                        } label: {
                            Label("移除标签", systemImage: "trash")
                        }
                    }
                }
            }

            if !asset.suggestedTags.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("推荐标签")
                            .font(MobileTheme.text(.caption, weight: .medium))
                            .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        Spacer()
                        Button("全部采纳") {
                            Task {
                                await store.patchAssets(
                                    AssetBatchPatch(assetIDs: [asset.id], acceptSuggestedTags: true),
                                    successToast: "已采纳推荐标签"
                                )
                            }
                        }
                        .font(MobileTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(activeAccent)
                    }
                    FlowTagGrid(tags: asset.suggestedTags) { tag in
                        Button {
                            Task {
                                await store.patchAssets(AssetBatchPatch(assetIDs: [asset.id], addTags: [tag]))
                            }
                        } label: {
                            Text("+ \(tag)")
                                .font(MobileTheme.text(.caption, weight: .medium))
                                .foregroundStyle(activeAccent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(MobileTheme.accentSoft(for: colorScheme, source: accentSource), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !asset.isTrashed {
                inspectorAITaggingControl
            }

            MobileTagAutocompleteField(
                placeholder: "添加标签…",
                text: $newTagText,
                libraryTags: store.tagCounts,
                recentTagNames: store.recentManualTagNames,
                tagUsageFrequency: store.tagUsageFrequency,
                suggestedAssetTags: asset.suggestedTags,
                excludedTags: asset.tags,
                isInputFocused: $isTagAutocompleteFocused,
                onCommitTags: { committed in
                    Task {
                        await store.patchAssets(AssetBatchPatch(assetIDs: [asset.id], addTags: committed))
                    }
                }
            )
        }
    }

    /// AI 闭集打标 for this asset; while a batch runs it shows the engine, progress and「停止」.
    @ViewBuilder
    private var inspectorAITaggingControl: some View {
        if store.isEnrichingTags {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("\(store.enrichEngineLabel) \(store.enrichCompletedCount)/\(store.enrichTotalCount)")
                    .font(MobileTheme.text(.caption, weight: .medium).monospacedDigit())
                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("停止") {
                    MobileHaptics.light()
                    store.cancelRetagging()
                }
                .font(MobileTheme.text(.caption, weight: .semibold))
                .foregroundStyle(MobileTheme.destructive(for: colorScheme))
            }
        } else {
            Button {
                MobileHaptics.light()
                let id = asset.id
                Task { await store.retagAssets([id]) }
            } label: {
                Label("AI 闭集打标", systemImage: "sparkles")
            }
            .buttonStyle(MobileButtonStyle(.standard, size: .xs, fullWidth: true))
        }
    }

    @ViewBuilder
    private func notesSection(showsTopDivider: Bool, strokeWidth: CGFloat) -> some View {
        MobileInspectorSection(
            "备注与识别文本",
            showsTopDivider: showsTopDivider,
            isExpanded: sectionExpandedBinding(for: .notesAndOCR)
        ) {
            TextField("写下说明或用途备注…", text: $notesDraft, axis: .vertical)
                .focused($focusedField, equals: .notes)
                .lineLimit(3...6)
                .font(MobileTheme.text(.body))
                .padding(10)
                .background(
                    MobileTheme.inspectorFieldSurface(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
                        .strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: strokeWidth)
                )

            if notesDraft != asset.notes {
                Button(isSavingNotes ? "保存中…" : "保存备注") {
                    guard !isSavingNotes else { return }
                    isSavingNotes = true
                    let targetID = asset.id
                    let draft = notesDraft
                    Task {
                        defer { isSavingNotes = false }
                        // Move the baseline only after the save, so a failure keeps「保存备注」available.
                        let outcome = await store.patchAssets(
                            AssetBatchPatch(assetIDs: [targetID], notes: draft),
                            successToast: "备注已保存"
                        )
                        if outcome != nil, loadedAssetID == targetID {
                            loadedNotesBaseline = draft
                        }
                    }
                }
                .buttonStyle(MobileButtonStyle(.accent, size: .xs))
                .disabled(isSavingNotes)
            }

            if let ocr = asset.ocrText, !ocr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("画面识别文字")
                        .font(MobileTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                    Text(ocr)
                        .font(MobileTheme.text(.caption))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        .textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private func aiGenerationSection(showsTopDivider: Bool) -> some View {
        if let ai = asset.richMetadata?.aiGeneration, !ai.isEmpty {
            MobileInspectorSection(
                "AI 生图参数",
                showsTopDivider: showsTopDivider,
                isExpanded: sectionExpandedBinding(for: .aiGeneration)
            ) {
                if let prompt = ai.prompt, !prompt.isEmpty {
                    Text(prompt)
                        .font(MobileTheme.text(.caption))
                        .textSelection(.enabled)
                    Button("复制提示词") {
                        UIPasteboard.general.string = prompt
                        store.showToast("已复制提示词", tone: .info)
                    }
                    .buttonStyle(MobileButtonStyle(.standard, size: .xs))
                }
                if let model = ai.modelName { MobileInspectorSpecRow(label: "模型", value: model) }
                if let sampler = ai.sampler { MobileInspectorSpecRow(label: "采样器", value: sampler) }
                if let steps = ai.steps { MobileInspectorSpecRow(label: "步数", value: "\(steps)") }
                if let seed = ai.seed { MobileInspectorSpecRow(label: "种子", value: seed, isTechnicalValue: true) }
            }
        }
    }

    @ViewBuilder
    private func photoExifSection(showsTopDivider: Bool) -> some View {
        if let exif = asset.richMetadata?.photoExif, exif.hasMeaningfulCameraExif {
            MobileInspectorSection(
                "拍摄参数",
                showsTopDivider: showsTopDivider,
                isExpanded: sectionExpandedBinding(for: .photoExif)
            ) {
                if let camera = exif.cameraDisplayName { MobileInspectorSpecRow(label: "相机", value: camera) }
                if let lens = exif.lensModel { MobileInspectorSpecRow(label: "镜头", value: lens) }
                if let exposure = exif.exposureSummary { MobileInspectorSpecRow(label: "曝光", value: exposure) }
            }
        }
    }

    /// 视频规格 (macOS v1.6.0 parity): rows, wording and order match the desktop inspector.
    @ViewBuilder
    private func videoSpecsSection(showsTopDivider: Bool) -> some View {
        let meta = asset.richMetadata?.videoMetadata.flatMap { VideoSpecFormatter.hasDisplayableSpecs($0) ? $0 : nil }
        let isOnlineOnly = isOnlineOnlyVideoBookmark
        let duration = meta?.durationSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            ?? asset.durationSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let primaryBitrate = VideoSpecFormatter.bitrate(meta?.videoBitrateBps)
            ?? VideoSpecFormatter.bitrate(meta?.overallBitrateBps)
        let overallBitrate = VideoSpecFormatter.showsSeparateOverallBitrate(meta)
            ? VideoSpecFormatter.bitrate(meta?.overallBitrateBps)
            : nil
        let pixelCopyValue: String? = {
            guard let width = meta?.width, let height = meta?.height, width > 0, height > 0 else { return nil }
            return "\(width)×\(height)"
        }()

        MobileInspectorSection(
            "视频规格",
            showsTopDivider: showsTopDivider,
            isExpanded: sectionExpandedBinding(for: .videoSpecs),
            headerTrailing: {
                if isOnlineOnly {
                    Label("未下载", systemImage: "icloud")
                        .font(MobileTheme.text(.caption))
                        .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityLabel("原片未下载，在线播放")
                }
            }
        ) {
            if let quality = VideoSpecFormatter.text(meta?.qualityLabel) {
                MobileInspectorSpecRow(label: "画质", value: quality)
            }
            if let resolution = VideoSpecFormatter.resolution(meta) {
                MobileInspectorSpecRow(
                    label: "视频分辨率",
                    value: resolution,
                    copyValue: pixelCopyValue,
                    onCopy: { copied in store.showToast("已复制视频分辨率 \(copied)", tone: .info) }
                )
            }
            if let container = VideoSpecFormatter.text(meta?.containerFormat) {
                MobileInspectorSpecRow(label: "视频格式", value: container)
            }
            if let codec = VideoSpecFormatter.videoCodecSummary(meta) {
                MobileInspectorSpecRow(label: "视频编码", value: codec)
            }
            if let primaryBitrate {
                MobileInspectorSpecRow(label: "视频码率", value: primaryBitrate)
            }
            if let overallBitrate {
                MobileInspectorSpecRow(label: "总码率", value: overallBitrate)
            }
            if let frameRate = VideoSpecFormatter.frameRate(meta?.frameRate) {
                MobileInspectorSpecRow(label: "帧率", value: frameRate)
            }
            if let audio = VideoSpecFormatter.audioSummary(meta) {
                MobileInspectorSpecRow(label: "音频", value: audio, lineLimit: 2)
            }
            if let colorSpace = VideoSpecFormatter.text(meta?.colorSpace) {
                MobileInspectorSpecRow(label: "色彩空间", value: colorSpace)
            }
            if isOnlineOnly, let size = meta?.fileSizeBytes, size > 0 {
                MobileInspectorSpecRow(label: "大小", value: "\(MobileFormatters.byteCount(size))（在线流）")
            }
            if let duration {
                MobileInspectorSpecRow(label: "时长", value: MobileFormatters.duration(duration))
            }
            if isOnlineOnly && meta == nil {
                Text("原片未下载，下载后可查看编码、码率等完整规格。")
                    .font(MobileTheme.text(.caption))
                    .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: iPad Resizable Inspector Preview

    private var resolvedInspectorPreviewImage: UIImage? {
        if let loaded = inspectorPreviewImage,
           loaded.assetID == asset.id,
           loaded.revision == store.thumbnails.observableRevision(for: asset.id) {
            return loaded.image
        }
        return store.thumbnails.cachedImage(for: asset.id, tier: .preview1400)
            ?? store.thumbnails.cachedImage(for: asset.id, tier: .grid520)
    }

    /// Preview at the top of the overview section on iPad: drag the grip to set 104–440 pt (HUD while
    /// dragging, saved on release), double-tap the grip or use the menu to return to the natural height.
    private var resizableInspectorPreview: some View {
        let image = resolvedInspectorPreviewImage
        let naturalHeight: CGFloat = {
            guard let image, image.size.width > 0 else { return 180 }
            return min(220, max(MobileAppStore.minInspectorPreviewHeight, 288 * image.size.height / image.size.width))
        }()
        let height = liveInspectorPreviewHeight ?? store.inspectorPreviewHeight ?? naturalHeight

        return VStack(spacing: 0) {
            ZStack {
                MobileTheme.surfaceSubtle(for: colorScheme)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .mobileAlphaBackdrop(MobileAlphaTransparencyStage.shouldUseAlphaBackdrop(for: asset, uiImage: image))
                } else {
                    Image(systemName: MobileTheme.mediaKindSymbol(for: asset.mediaKind))
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous))
            .overlay(alignment: .bottom) {
                if let live = liveInspectorPreviewHeight {
                    Text("\(Int(live)) pt")
                        .font(MobileTheme.text(.caption, design: .monospaced).weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.62), in: Capsule())
                        .padding(.bottom, 8)
                }
            }
            .contextMenu {
                if store.inspectorPreviewHeight != nil {
                    Button("恢复默认预览高度", systemImage: "arrow.counterclockwise") {
                        store.resetInspectorPreviewHeight()
                    }
                }
            }

            Capsule()
                .fill(MobileTheme.tertiaryInk(for: colorScheme).opacity(0.6))
                .frame(width: 36, height: 4)
                .frame(maxWidth: .infinity)
                .frame(height: 20)
                .contentShape(Rectangle())
                .highPriorityGesture(
                    // Global space: the grip moves as the preview grows, so local translation would drift.
                    DragGesture(minimumDistance: 2, coordinateSpace: .global)
                        .updating($inspectorPreviewDragTranslation) { value, state, _ in
                            state = value.translation.height
                        }
                        .onChanged { _ in
                            if inspectorPreviewDragStartHeight == nil {
                                inspectorPreviewDragStartHeight = height
                                MobileHaptics.light()
                            }
                        }
                        .onEnded { value in
                            let start = inspectorPreviewDragStartHeight ?? height
                            store.setInspectorPreviewHeight(start + value.translation.height)
                            inspectorPreviewDragStartHeight = nil
                        }
                )
                .onTapGesture(count: 2) {
                    MobileHaptics.light()
                    store.resetInspectorPreviewHeight()
                }
                .accessibilityElement()
                .accessibilityLabel("预览高度")
                .accessibilityValue("\(Int(height)) pt")
                .accessibilityAdjustableAction { direction in
                    let step: CGFloat = direction == .increment ? 24 : -24
                    store.setInspectorPreviewHeight(height + step)
                }
        }
        .task(id: "\(asset.id.uuidString)-\(store.thumbnails.observableRevision(for: asset.id))") {
            let assetID = asset.id
            let revision = store.thumbnails.observableRevision(for: assetID)
            let loaded = await store.thumbnails.loadImage(for: assetID, tier: .preview1400)
            guard !Task.isCancelled, let loaded, asset.id == assetID else { return }
            inspectorPreviewImage = (assetID, revision, loaded)
        }
        .onDisappear {
            inspectorPreviewDragStartHeight = nil
        }
    }

    @ViewBuilder
    private func mediaSpecsSection(showsTopDivider: Bool) -> some View {
        MobileInspectorSection(
            "详细信息",
            showsTopDivider: showsTopDivider,
            isExpanded: sectionExpandedBinding(for: .mediaSpecs)
        ) {
            MobileInspectorSpecRow(label: "文件名", value: asset.fileName)
            if let doc = asset.richMetadata?.document {
                MobileInspectorSpecRow(label: "文档格式", value: doc.parsedFormatFamily.badgeLabel)
                if doc.pageCount > 0 {
                    MobileInspectorSpecRow(label: "页数", value: "\(doc.pageCount) 页")
                }
                if doc.wordCount > 0 {
                    MobileInspectorSpecRow(label: "字数", value: "\(doc.wordCount) 字")
                }
                if !doc.sheetNames.isEmpty {
                    MobileInspectorSpecRow(label: "工作表", value: doc.sheetNames.joined(separator: "、"))
                }
                if doc.hasNativeRevisions {
                    MobileInspectorSpecRow(label: "修订痕迹", value: "包含原生修订 / 批注")
                }
                if doc.parsedFormatFamily == .pdf && !doc.hasTextLayer {
                    MobileInspectorSpecRow(label: "文本层", value: "扫描件（支持本地 OCR）")
                }
            }
            if asset.mediaKind != .document && asset.pixelWidth > 0 && asset.pixelHeight > 0 {
                MobileInspectorSpecRow(
                    label: asset.isVideoBookmark ? "封面尺寸" : "尺寸",
                    value: "\(asset.pixelWidth) × \(asset.pixelHeight)",
                    copyValue: "\(asset.pixelWidth)×\(asset.pixelHeight)",
                    onCopy: { copied in store.showToast("已复制尺寸 \(copied)", tone: .info) }
                )
            }
            if asset.fileSizeBytes > 0 {
                MobileInspectorSpecRow(label: "大小", value: MobileFormatters.byteCount(asset.fileSizeBytes))
            }
            if let duration = asset.durationSeconds, duration.isFinite, duration > 0 {
                MobileInspectorSpecRow(label: "时长", value: MobileFormatters.duration(duration))
            }
            if let domain = asset.sourceDomain, !domain.isEmpty {
                MobileInspectorSpecRow(label: "来源", value: domain)
            }
            HStack(spacing: 8) {
                Button("重提视觉特征") {
                    Task { await store.analyzeLocally(assetID: asset.id) }
                }
                .buttonStyle(MobileButtonStyle(.standard, size: .xs))

                if asset.sourceURL != nil {
                    Button("刷新来源") {
                        Task { await store.refreshRichMetadata(assetID: asset.id) }
                    }
                    .buttonStyle(MobileButtonStyle(.standard, size: .xs))
                }
            }
        }
    }

    @ViewBuilder
    private func socialMediaSection(showsTopDivider: Bool) -> some View {
        if asset.mediaKind == .webBookmark,
           asset.hasPlayableBoundVideo || asset.richMetadata?.socialPost?.isZeroDownloadVideoBookmark == true
            || asset.richMetadata?.webPage?.attachments.contains(where: { $0.kind == .video }) == true {
            MobileInspectorSection(
                "本地视频",
                showsTopDivider: showsTopDivider,
                isExpanded: sectionExpandedBinding(for: .socialMediaExtract)
            ) {
                inspectorBookmarkVideoControls
            }
        } else if let post = asset.richMetadata?.socialPost, !post.effectiveAttachments.isEmpty {
            let attachments = post.effectiveAttachments
            MobileInspectorSection(
                "帖子媒体（\(attachments.count) 项）",
                showsTopDivider: showsTopDivider,
                isExpanded: sectionExpandedBinding(for: .socialMediaExtract)
            ) {
                Button {
                    MobileHaptics.light()
                    let target = asset
                    Task { _ = await store.extractAllMediaFromSocialPost(postAsset: target) }
                } label: {
                    HStack(spacing: 6) {
                        if store.isExtractingSocialMedia {
                            ProgressView().controlSize(.mini).tint(.white)
                        } else {
                            Image(systemName: "square.and.arrow.down.on.square")
                        }
                        Text(
                            store.isExtractingSocialMedia
                                ? "正在提取…"
                                : "全部提取为独立素材（\(attachments.count) 项）"
                        )
                    }
                }
                .buttonStyle(MobileButtonStyle(.accent, size: .sm, fullWidth: true))
                .disabled(store.isExtractingSocialMedia)

                if !post.isZeroDownloadVideoBookmark {
                    ForEach(Array(attachments.enumerated()), id: \.offset) { idx, attachment in
                        Button {
                            MobileHaptics.light()
                            let target = asset
                            Task {
                                _ = await store.extractMediaFromSocialPost(
                                    postAsset: target,
                                    attachment: attachment,
                                    index: idx
                                )
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: attachment.kind == .photo ? "photo" : "film")
                                    .font(MobileTheme.text(.caption, weight: .medium))
                                    .foregroundStyle(activeAccent)
                                Text("提取第 \(idx + 1) 个\(attachment.kind.localizedLabel)")
                                    .font(MobileTheme.text(.body, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "square.and.arrow.down")
                                    .font(MobileTheme.text(.caption, weight: .semibold))
                                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isExtractingSocialMedia)
                    }
                }
            }
        }
    }

    /// Clip list linked to the studio: tap plays the range, loop / edit / delete per row, keyframes shown
    /// when this device has them. Editing happens in the workbench (inline on iPad, sheet on iPhone).
    @ViewBuilder
    private var videoClipAnnotationsSection: some View {
        let clips = VideoClipAnnotation.sortedCanonical(asset.videoClipAnnotations)

        MobileInspectorSection(
            clips.isEmpty ? "视频片段标注" : "视频片段标注（\(clips.count)）",
            headerTrailing: {
                if onClipAction != nil {
                    Button {
                        MobileHaptics.light()
                        onClipAction?(.create)
                    } label: {
                        Label("添加片段", systemImage: "plus")
                            .font(MobileTheme.text(.caption, weight: .semibold))
                            .foregroundStyle(activeAccent)
                    }
                    .buttonStyle(.plain)
                }
            }
        ) {
            if clips.isEmpty {
                Text("暂无片段标注，可在片段工作台播放到想要的位置后标记")
                    .font(MobileTheme.text(.caption))
                    .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(clips) { clip in
                        inspectorClipRow(clip)
                    }
                }
            }
        }
        .task(id: "\(asset.id.uuidString)-\(asset.videoClipAnnotations.count)") {
            clipStudio?.loadThumbnails(for: asset, store: store)
        }
    }

    private func inspectorClipRow(_ clip: VideoClipAnnotation) -> some View {
        let tint = clip.colorHex.map { Color(charkleHex: $0) } ?? activeAccent
        let isLooping = clipStudio?.loopingClipID == clip.id
        return HStack(alignment: .center, spacing: 8) {
            ZStack {
                MobileTheme.inspectorFieldSurface(for: colorScheme)
                if let thumbnail = clipStudio?.thumbnails[clip.id] {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    Circle()
                        .fill(tint)
                        .frame(width: 8, height: 8)
                }
            }
            .frame(width: 56, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text("\(formatClipTime(clip.startSeconds)) – \(formatClipTime(clip.endSeconds))")
                    .font(MobileTheme.text(.caption, weight: .semibold).monospacedDigit())
                    .foregroundStyle(tint)
                if let title = clip.title, !title.isEmpty {
                    Text(title)
                        .font(MobileTheme.text(.body, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                if !clip.note.isEmpty {
                    Text(clip.note)
                        .font(MobileTheme.text(.caption))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 4)

            if onClipAction != nil {
                Button {
                    onClipAction?(.toggleLoop(clip))
                } label: {
                    Image(systemName: "repeat")
                        .font(MobileTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(isLooping ? .white : MobileTheme.secondaryInk(for: colorScheme))
                        .frame(width: 28, height: 26)
                        .background(isLooping ? tint : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isLooping ? "停止循环" : "循环播放片段")
            }

            Menu {
                if onClipAction != nil {
                    Button("编辑片段", systemImage: "pencil") {
                        onClipAction?(.edit(clip))
                    }
                }
                if let clipUUID = UUID(uuidString: clip.id) {
                    Button("删除片段", systemImage: "trash", role: .destructive) {
                        let assetID = asset.id
                        Task { await store.deleteVideoClipAnnotation(assetID: assetID, clipID: clipUUID) }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(MobileTheme.text(.caption, weight: .semibold))
                    .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                    .frame(width: 28, height: 26)
            }
            .accessibilityLabel("片段操作")
        }
        .padding(8)
        .background(
            MobileTheme.inspectorFieldSurface(for: colorScheme),
            in: RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onClipAction?(.play(clip))
        }
        .accessibilityAddTraits(.isButton)
    }

    private func formatClipTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    private var similarTabContent: some View {
        ScrollView {
            if store.isLoadingSimilar {
                ProgressView("正在按本机视觉特征匹配…")
                    .font(.system(size: 13))
                    .padding(.top, 48)
            } else if store.similarResults.isEmpty {
                VStack(spacing: 12) {
                    Text("暂未找到视觉相似素材")
                        .font(.system(size: 14, weight: .semibold))
                    Text("可先对当前素材执行本机视觉特征提取，或同步更多素材后再试。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        .multilineTextAlignment(.center)
                    Button("立即提取视觉特征") {
                        Task { await store.analyzeLocally(assetID: asset.id) }
                    }
                    .font(.system(size: 13, weight: .semibold))
                }
                .padding(28)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(store.similarResults) { scored in
                        Button {
                            onSelectAsset(scored.asset.id)
                        } label: {
                            ZStack(alignment: .bottomLeading) {
                                SimilarThumbTile(asset: scored.asset, thumbnails: store.thumbnails)
                                Text("\(Int((scored.score * 100).rounded()))%")
                                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(.black.opacity(0.60), in: Capsule())
                                    .padding(6)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(MobileTactileButtonStyle())
                    }
                }
                .padding(12)
            }
        }
    }

    private var folderName: String {
        guard let fid = asset.folderID else { return "收件箱" }
        return FolderHierarchyNode.breadcrumbPath(for: fid, in: store.folderTree)
            ?? store.folder(byID: fid)?.name
            ?? "文件夹"
    }

    private func saveTitle() {
        let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != asset.title else { return }
        loadedTitleBaseline = trimmed
        saveDrafts(assetID: asset.id, title: trimmed, notes: nil, successToast: "标题已更新")
    }

    private func saveDrafts(assetID: UUID, title: String?, notes: String?, successToast: String? = nil) {
        if title != nil, store.pendingTitleFileRename?.assetID == assetID {
            store.pendingTitleFileRename = nil
        }
        Task {
            let outcome = await store.patchAssets(
                AssetBatchPatch(assetIDs: [assetID], title: title, notes: notes),
                successToast: successToast
            )
            if let title, let updated = outcome?.updatedAssets.first(where: { $0.id == assetID }), updated.title == title {
                onTitleSaved(updated)
            }
        }
    }
}

private struct SimilarThumbTile: View {
    let asset: AssetRecord
    let thumbnails: MobileThumbnailCache
    @State private var image: UIImage?

    var body: some View {
        Color(.secondarySystemFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .task(id: asset.id) {
                image = await thumbnails.loadImage(for: asset.id, tier: .grid520)
            }
    }
}

private struct FlowTagGrid<Item: Hashable, Content: View>: View {
    let tags: [Item]
    let content: (Item) -> Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(tags, id: \.self) { tag in
                content(tag)
            }
        }
    }
}

private nonisolated struct UncheckedPDFDocumentBox: @unchecked Sendable {
    let document: PDFDocument?
}

private struct PDFDocumentPreview: View {
    let url: URL
    @State private var document: PDFDocument?
    @State private var isLoading = true

    var body: some View {
        ZStack {
            if let document {
                PDFKitRepresentable(document: document)
            } else if isLoading {
                ProgressView("正在解析 PDF…")
                    .font(.system(size: 13))
            } else {
                Text("无法打开此 PDF 文档")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            isLoading = true
            let box = await Self.loadDocumentOffMain(url: url)
            guard !Task.isCancelled else { return }
            document = box.document
            isLoading = false
        }
    }

    @concurrent
    private static func loadDocumentOffMain(url: URL) async -> UncheckedPDFDocumentBox {
        UncheckedPDFDocumentBox(document: PDFDocument(url: url))
    }
}

private struct PDFKitRepresentable: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = document
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document !== document {
            uiView.document = document
        }
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// Referer-aware remote image loader for social post attachments (Douyin, Xiaohongshu, Bilibili CDNs).
private struct MobileSocialRemoteImageView: View {
    let url: URL
    let fallbackSymbol: String

    @Environment(\.colorScheme) private var colorScheme
    @State private var loadedImage: UIImage?
    @State private var loadedURL: URL?

    var body: some View {
        Group {
            if let img = (loadedURL == url ? loadedImage : nil) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                MobileTheme.surfaceSubtle(for: colorScheme)
                    .overlay {
                        Image(systemName: fallbackSymbol)
                            .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                    }
            }
        }
        .task(id: url) {
            if loadedURL == url, loadedImage != nil { return }
            let target = url
            if let data = await Self.fetchImageDataOffMain(url: target),
               !Task.isCancelled,
               let image = UIImage(data: data) {
                loadedImage = image
                loadedURL = target
            }
        }
    }

    @concurrent
    private static func fetchImageDataOffMain(url targetURL: URL) async -> Data? {
        guard !Task.isCancelled, WebBookmark.isSafeRemoteFetchURL(targetURL) else { return nil }
        var req = URLRequest(url: targetURL, timeoutInterval: 10)
        let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        if DouyinURLParser.isDouyinMediaHost(targetURL.host()) {
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            req.setValue(DouyinURLParser.referer, forHTTPHeaderField: "Referer")
        } else if XiaohongshuURLParser.isXiaohongshuMediaHost(targetURL.host()) {
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            req.setValue("https://www.xiaohongshu.com/", forHTTPHeaderField: "Referer")
        } else if VideoPlatformURLParser.isBilibiliMediaHost(targetURL.host()) {
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        } else {
            req.setValue("Charkle/1.0 (+https://charkle.app)", forHTTPHeaderField: "User-Agent")
        }
        req.setValue("image/avif,image/webp,image/png,image/jpeg,image/*", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              !Task.isCancelled,
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty,
              data.count <= 20 * 1024 * 1024 else {
            return nil
        }
        return data
    }
}

/// Inspector clip row actions handled by the detail page (it owns the player bridge and the studio).
enum MobileInspectorClipAction {
    case play(VideoClipAnnotation)
    case toggleLoop(VideoClipAnnotation)
    case edit(VideoClipAnnotation)
    case create
}
