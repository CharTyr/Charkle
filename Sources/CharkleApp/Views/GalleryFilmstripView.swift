import AppKit
import CharkleCanvas
import CharkleCore
import SwiftUI
import UniformTypeIdentifiers

/// macOS Finder-inspired Gallery / Filmstrip View with full Quick Look parity:
/// - Live preview for all media kinds (images, GIF, video, audio, PDF, 3D, Markdown, GitHub, Social Posts, bookmarks)
/// - Direct scroll-wheel zoom, trackpad pinch zoom, pan when zoomed, double-click 100%↔200%
/// - Always-visible preview transform controls (zoom ±/reset, ±90° rotate, horizontal/vertical flip, star rating)
/// - Complete right-click context menu on both the preview stage and every filmstrip thumbnail
/// - Normal vertical scroll wheel scrolls the bottom filmstrip horizontally (no Shift required)
public struct GalleryFilmstripView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let assets: [AssetRecord]
    public let folders: [FolderRecord]
    public let boards: [MoodboardSummary]
    public let activeMoodboardID: UUID?
    public let isQuickLookPresented: Bool
    public let autoPlayVideo: Bool
    public let loader: ThumbnailImageLoader
    @Binding public var selectedAssetIDs: Set<UUID>
    public let topContentInset: CGFloat
    public let resolveOriginalURL: (UUID) async -> URL?
    /// Cache-eviction lease hooks so a playing original is never evicted underneath the preview.
    public let beginPlaybackLease: (UUID) async -> UUID?
    public let endPlaybackLease: (UUID) async -> Void
    public let onOpenQuickLook: (AssetRecord) -> Void
    public let onDoubleClickAsset: (AssetRecord) -> Void
    public let onMarkOpened: (UUID) -> Void
    public let onSetRating: ([UUID], Int) -> Void
    public let onCopyAssets: ([UUID]) -> Void
    public let onCutAssets: ([UUID]) -> Void
    public let onRevealInFinder: (UUID) -> Void
    public let onExtractSubjectCutout: ([UUID], SubjectCutoutMode) -> Void
    public let resolveSubjectCutoutAsset: ((UUID) -> AssetRecord?)?
    public let onOpenWithDefaultApp: ([UUID]) -> Void
    public let onAddToMoodboard: ([UUID], UUID?) -> Void
    public let onMoveToFolder: ([UUID], UUID?) -> Void
    public let onTogglePinOffline: ([UUID], Bool) -> Void
    public let onRetagAssets: ([UUID]) -> Void
    public let onTrashAssets: ([UUID]) -> Void
    public let onRestoreAssets: ([UUID]) -> Void
    public let onPermanentlyDeleteAssets: ([UUID]) -> Void
    public let onExtractSocialMedia: (AssetRecord, SocialMediaAttachment, Int) -> Void
    public let onExtractAllSocialMedia: (AssetRecord) -> Void
    public let onRefreshRichAsset: (UUID) -> Void
    public let onFocusedAssetChanged: ((UUID?) -> Void)?
    public let onOpenSourceURL: ((URL) -> Void)?
    public let onCreateMoodboardWithAssets: (([UUID]) -> Void)?
    public let onCopyColorHex: ((String) -> Void)?
    public let onOpenInPureRef: (([UUID]) -> Void)?
    public let onExportToPureRef: (([UUID]) -> Void)?
    public let onMergeIntoVersionStack: (([UUID], UUID?) -> Void)?
    public let onOpenVersionDiff: ((AssetRecord) -> Void)?
    public let onSetPrimaryVersion: ((UUID) -> Void)?
    public let onUnstackVersion: ((UUID) -> Void)?
    public let onReorderAssets: (([UUID], UUID, AssetReorderZone) -> Void)?

    private struct AssetsIndexKey: Equatable {
        let count: Int
        let firstID: UUID?
        let lastID: UUID?
        let bufferAddress: UInt
    }

    @State private var focusedAssetID: UUID?
    @State private var cachedIndexKey: AssetsIndexKey?
    @State private var cachedAssetIndexByID: [UUID: Int] = [:]
    @State private var previewImage: NSImage?
    @State private var previewImageAssetID: UUID?
    @State private var activeOriginalURL: URL?
    @State private var previewLoadTask: Task<Void, Never>?
    @State private var playbackLeaseToken: UUID?

    // Interactive Preview Transform State (1:1 parity with QuickLookOverlayView)
    @State private var zoomScale: CGFloat = 1.0
    @State private var gestureStartScale: CGFloat?
    @State private var panOffset: CGSize = .zero
    @State private var panStartOffset: CGSize = .zero
    @State private var rotationDegrees: Double = 0
    @State private var flipHorizontal: Bool = false
    @State private var flipVertical: Bool = false
    @State private var stageViewportSize: CGSize = CGSize(width: 900, height: 540)

    public init(
        assets: [AssetRecord],
        folders: [FolderRecord] = [],
        boards: [MoodboardSummary] = [],
        activeMoodboardID: UUID? = nil,
        isQuickLookPresented: Bool = false,
        autoPlayVideo: Bool = false,
        loader: ThumbnailImageLoader,
        selectedAssetIDs: Binding<Set<UUID>>,
        topContentInset: CGFloat = 76,
        resolveOriginalURL: @escaping (UUID) async -> URL? = { _ in nil },
        beginPlaybackLease: @escaping (UUID) async -> UUID? = { _ in nil },
        endPlaybackLease: @escaping (UUID) async -> Void = { _ in },
        onOpenQuickLook: @escaping (AssetRecord) -> Void,
        onDoubleClickAsset: ((AssetRecord) -> Void)? = nil,
        onMarkOpened: @escaping (UUID) -> Void,
        onSetRating: @escaping ([UUID], Int) -> Void,
        onCopyAssets: @escaping ([UUID]) -> Void = { _ in },
        onCutAssets: @escaping ([UUID]) -> Void = { _ in },
        onRevealInFinder: @escaping (UUID) -> Void = { _ in },
        onExtractSubjectCutout: @escaping ([UUID], SubjectCutoutMode) -> Void = { _, _ in },
        resolveSubjectCutoutAsset: ((UUID) -> AssetRecord?)? = nil,
        onOpenWithDefaultApp: @escaping ([UUID]) -> Void = { _ in },
        onAddToMoodboard: @escaping ([UUID], UUID?) -> Void = { _, _ in },
        onMoveToFolder: @escaping ([UUID], UUID?) -> Void = { _, _ in },
        onTogglePinOffline: @escaping ([UUID], Bool) -> Void = { _, _ in },
        onRetagAssets: @escaping ([UUID]) -> Void = { _ in },
        onTrashAssets: @escaping ([UUID]) -> Void = { _ in },
        onRestoreAssets: @escaping ([UUID]) -> Void = { _ in },
        onPermanentlyDeleteAssets: @escaping ([UUID]) -> Void = { _ in },
        onExtractSocialMedia: @escaping (AssetRecord, SocialMediaAttachment, Int) -> Void = { _, _, _ in },
        onExtractAllSocialMedia: @escaping (AssetRecord) -> Void = { _ in },
        onRefreshRichAsset: @escaping (UUID) -> Void = { _ in },
        onFocusedAssetChanged: ((UUID?) -> Void)? = nil,
        onOpenSourceURL: ((URL) -> Void)? = nil,
        onCreateMoodboardWithAssets: (([UUID]) -> Void)? = nil,
        onCopyColorHex: ((String) -> Void)? = nil,
        onOpenInPureRef: (([UUID]) -> Void)? = nil,
        onExportToPureRef: (([UUID]) -> Void)? = nil,
        onMergeIntoVersionStack: (([UUID], UUID?) -> Void)? = nil,
        onOpenVersionDiff: ((AssetRecord) -> Void)? = nil,
        onSetPrimaryVersion: ((UUID) -> Void)? = nil,
        onUnstackVersion: ((UUID) -> Void)? = nil,
        onReorderAssets: (([UUID], UUID, AssetReorderZone) -> Void)? = nil
    ) {
        self.assets = assets
        self.folders = folders
        self.boards = boards
        self.activeMoodboardID = activeMoodboardID
        self.isQuickLookPresented = isQuickLookPresented
        self.autoPlayVideo = autoPlayVideo
        self.loader = loader
        self._selectedAssetIDs = selectedAssetIDs
        self.topContentInset = topContentInset
        self.resolveOriginalURL = resolveOriginalURL
        self.beginPlaybackLease = beginPlaybackLease
        self.endPlaybackLease = endPlaybackLease
        self.onOpenQuickLook = onOpenQuickLook
        self.onDoubleClickAsset = onDoubleClickAsset ?? onOpenQuickLook
        self.onMarkOpened = onMarkOpened
        self.onSetRating = onSetRating
        self.onCopyAssets = onCopyAssets
        self.onCutAssets = onCutAssets
        self.onRevealInFinder = onRevealInFinder
        self.onExtractSubjectCutout = onExtractSubjectCutout
        self.resolveSubjectCutoutAsset = resolveSubjectCutoutAsset
        self.onOpenWithDefaultApp = onOpenWithDefaultApp
        self.onAddToMoodboard = onAddToMoodboard
        self.onMoveToFolder = onMoveToFolder
        self.onTogglePinOffline = onTogglePinOffline
        self.onRetagAssets = onRetagAssets
        self.onTrashAssets = onTrashAssets
        self.onRestoreAssets = onRestoreAssets
        self.onPermanentlyDeleteAssets = onPermanentlyDeleteAssets
        self.onExtractSocialMedia = onExtractSocialMedia
        self.onExtractAllSocialMedia = onExtractAllSocialMedia
        self.onRefreshRichAsset = onRefreshRichAsset
        self.onFocusedAssetChanged = onFocusedAssetChanged
        self.onOpenSourceURL = onOpenSourceURL
        self.onCreateMoodboardWithAssets = onCreateMoodboardWithAssets
        self.onCopyColorHex = onCopyColorHex
        self.onOpenInPureRef = onOpenInPureRef
        self.onExportToPureRef = onExportToPureRef
        self.onMergeIntoVersionStack = onMergeIntoVersionStack
        self.onOpenVersionDiff = onOpenVersionDiff
        self.onSetPrimaryVersion = onSetPrimaryVersion
        self.onUnstackVersion = onUnstackVersion
        self.onReorderAssets = onReorderAssets
    }

    private var currentAssetsIndexKey: AssetsIndexKey {
        let addr: UInt = assets.withUnsafeBufferPointer { buf in
            buf.baseAddress.map { UInt(bitPattern: $0) } ?? 0
        }
        return AssetsIndexKey(
            count: assets.count,
            firstID: assets.first?.id,
            lastID: assets.last?.id,
            bufferAddress: addr
        )
    }

    private func buildAssetIndexByID() -> [UUID: Int] {
        var map: [UUID: Int] = Dictionary(minimumCapacity: assets.count)
        for (idx, asset) in assets.enumerated() {
            map[asset.id] = idx
        }
        return map
    }

    private func indexOfAsset(id: UUID) -> Int? {
        if let idx = cachedAssetIndexByID[id], idx < assets.count, assets[idx].id == id {
            return idx
        }
        return assets.firstIndex(where: { $0.id == id })
    }

    private func resolveActiveSelection() -> (asset: AssetRecord, index: Int)? {
        if let id = focusedAssetID, let idx = indexOfAsset(id: id) {
            return (assets[idx], idx)
        }
        if let firstSelected = selectedAssetIDs.first, let idx = indexOfAsset(id: firstSelected) {
            return (assets[idx], idx)
        }
        guard let first = assets.first else { return nil }
        return (first, 0)
    }

    private var activeAsset: AssetRecord? {
        resolveActiveSelection()?.asset
    }

    private var activeIndex: Int? {
        resolveActiveSelection()?.index
    }

    private func supportsVisualTransform(for asset: AssetRecord) -> Bool {
        !asset.isGitHubRepo && !asset.isSocialPost
            && (asset.mediaKind == .image || asset.mediaKind == .designFile || asset.mediaKind == .animatedImage)
    }

    private var supportsVisualTransform: Bool {
        guard let asset = activeAsset else { return false }
        return supportsVisualTransform(for: asset)
    }

    private var displayRotationDegrees: Int {
        let raw = Int(rotationDegrees.rounded()) % 360
        return raw < 0 ? raw + 360 : raw
    }

    private var hasActiveVisualTransform: Bool {
        displayRotationDegrees != 0 || flipHorizontal || flipVertical
    }

    private var hasAnyTransformOrZoom: Bool {
        hasActiveVisualTransform || abs(zoomScale - 1.0) > 0.01 || panOffset != .zero
    }

    /// Keeps ±90° rotated landscape/portrait media cleanly fitted inside the gallery preview stage.
    private var quarterTurnFitScale: CGFloat {
        guard let asset = activeAsset, displayRotationDegrees == 90 || displayRotationDegrees == 270 else {
            return 1.0
        }
        let availW = max(120, stageViewportSize.width)
        let availH = max(120, stageViewportSize.height)
        let naturalRatio: CGFloat = {
            if let img = previewImage ?? loader.cachedImage(for: asset.id, tier: .grid520), img.size.height > 0 {
                return img.size.width / img.size.height
            }
            return CGFloat(max(0.2, asset.aspectRatio))
        }()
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

    public var body: some View {
        let resolved = resolveActiveSelection()
        let currentAsset = resolved?.asset
        let currentIndex = resolved?.index
        let currentAssetID = currentAsset?.id
        let canTransformCurrent = currentAsset.map(supportsVisualTransform(for:)) ?? false

        VStack(spacing: 0) {
            Spacer().frame(height: topContentInset)

            // Large Centered Interactive Preview Stage
            ZStack {
                if let asset = currentAsset {
                    VStack(spacing: 10) {
                        ZStack {
                            stageMediaContent(for: asset)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .contentShape(Rectangle())
                        .background {
                            Color.clear
                                .onGeometryChange(for: CGSize.self) { proxy in
                                    CGSize(width: floor(max(0, proxy.size.width)), height: floor(max(0, proxy.size.height)))
                                } action: { _, newSize in
                                    if newSize.width > 80, newSize.height > 80,
                                       (abs(newSize.width - stageViewportSize.width) >= 2 || abs(newSize.height - stageViewportSize.height) >= 2) {
                                        stageViewportSize = newSize
                                    }
                                }
                        }
                        .overlay {
                            StageInteractiveBridge(
                                isWheelZoomEnabled: canTransformCurrent && !isQuickLookPresented,
                                onWheelZoom: { factor in
                                    applyWheelZoom(factor: factor)
                                },
                                onKeyDown: { event in
                                    handleStageKeyDown(event)
                                }
                            )
                            .allowsHitTesting(false)
                        }
                        .padding(.horizontal, 44)
                        .padding(.top, 10)
                        .contextMenu {
                            assetContextMenu(for: asset)
                        }

                        // Preview Controls Bar + Metadata Strip
                        previewControlAndMetadataBar(for: asset, activeIndex: currentIndex, supportsTransform: canTransformCurrent)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 10)
                    }

                    // Subtle Left / Right Stepping Chevrons
                    if assets.count > 1 {
                        HStack {
                            Button {
                                step(by: -1)
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.primary.opacity(0.8))
                                    .frame(width: 34, height: 34)
                                    .charkleLiquidGlass(.regular, in: Circle(), interactive: true)
                            }
                            .accessibilityLabel("上一张")
                            .buttonStyle(CharkleTactileButtonStyle())
                            .opacity((currentIndex ?? 0) > 0 ? 1 : 0.25)
                            .disabled((currentIndex ?? 0) == 0)

                            Spacer()

                            Button {
                                step(by: 1)
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.primary.opacity(0.8))
                                    .frame(width: 34, height: 34)
                                    .charkleLiquidGlass(.regular, in: Circle(), interactive: true)
                            }
                            .accessibilityLabel("下一张")
                            .buttonStyle(CharkleTactileButtonStyle())
                            .opacity((currentIndex ?? assets.count) < assets.count - 1 ? 1 : 0.25)
                            .disabled((currentIndex ?? assets.count) >= assets.count - 1)
                        }
                        .padding(.horizontal, 14)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // Bottom Horizontal Filmstrip Scrubber (isolated from zoom/pan/rotation stage state)
            FilmstripScrubberBar(
                assets: assets,
                assetIndexByID: cachedAssetIndexByID,
                activeAssetID: currentAssetID,
                selectedAssetIDs: selectedAssetIDs,
                loader: loader,
                isQuickLookPresented: isQuickLookPresented,
                onSelectItem: { item in
                    selectFilmstripItem(item)
                },
                onDoubleClickItem: { item in
                    selectFilmstripItem(item)
                    if item.prefersExternalOpenOnDoubleClick {
                        onDoubleClickAsset(item)
                    }
                },
                effectiveTargetIDs: { item in
                    effectiveTargetIDs(for: item)
                },
                onReorderAssets: onReorderAssets,
                contextMenuBuilder: { item in
                    assetContextMenu(for: item)
                }
            )
            .onChange(of: selectedAssetIDs) { _, newSelection in
                if newSelection.count == 1, let target = newSelection.first, focusedAssetID != target {
                    focusedAssetID = target
                }
            }
            .onChange(of: currentAssetID) { _, newID in
                resetViewTransform(animated: false)
                onFocusedAssetChanged?(newID)
                if let newID {
                    loadPreview(for: newID)
                    onMarkOpened(newID)
                } else {
                    previewLoadTask?.cancel()
                    previewLoadTask = nil
                    releasePlaybackLease()
                    previewImage = nil
                    previewImageAssetID = nil
                    activeOriginalURL = nil
                }
            }
            .onChange(of: currentAssetsIndexKey) { _, newKey in
                cachedIndexKey = newKey
                cachedAssetIndexByID = buildAssetIndexByID()
            }
            .onAppear {
                let key = currentAssetsIndexKey
                if cachedIndexKey != key {
                    cachedIndexKey = key
                    cachedAssetIndexByID = buildAssetIndexByID()
                }
                if let first = currentAsset {
                    focusedAssetID = first.id
                    onFocusedAssetChanged?(first.id)
                    if selectedAssetIDs.isEmpty {
                        selectedAssetIDs = [first.id]
                    }
                    loadPreview(for: first.id)
                }
            }
            .onDisappear {
                previewLoadTask?.cancel()
                previewLoadTask = nil
                releasePlaybackLease()
                previewImage = nil
                previewImageAssetID = nil
                activeOriginalURL = nil
                onFocusedAssetChanged?(nil)
            }
        }
        .background(CanvasSurface.ground(for: colorScheme))
    }

    // MARK: - Rich Multi-Format Preview Stage

    @ViewBuilder
    private func stageMediaContent(for asset: AssetRecord) -> some View {
        if let repo = asset.richMetadata?.githubRepo {
            QuickLookGitHubRepoCard(asset: asset, repo: repo) {
                onRefreshRichAsset(asset.id)
            }
            .id(asset.id)
            .padding(.vertical, 6)
        } else if let post = asset.richMetadata?.socialPost {
            QuickLookSocialPostCard(
                asset: asset,
                post: post,
                originalURL: activeOriginalURL,
                onExtractMedia: { attachment, idx in
                    onExtractSocialMedia(asset, attachment, idx)
                },
                onExtractAllMedia: {
                    onExtractAllSocialMedia(asset)
                },
                onRetryFetch: {
                    onRefreshRichAsset(asset.id)
                },
                fallbackCoverImage: (previewImageAssetID == asset.id ? previewImage : nil)
                    ?? loader.cachedImage(for: asset.id, tier: .preview1400)
                    ?? loader.cachedImage(for: asset.id, tier: .grid520),
                autoPlayVideo: autoPlayVideo && !isQuickLookPresented,
                isPlaybackSuspended: isQuickLookPresented
            )
            .id(asset.id)
            .padding(.vertical, 6)
        } else {
            switch asset.mediaKind {
            case .image, .designFile:
                zoomableVisualStage(for: asset)
            case .animatedImage:
                if let url = activeOriginalURL {
                    interactiveTransformContainer(for: asset) {
                        AnimatedGIFPlayerView(url: url)
                            .id(asset.id)
                            .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardOuter, style: .continuous))
                    }
                } else {
                    zoomableVisualStage(for: asset)
                }
            case .video:
                if let url = activeOriginalURL {
                    QuickLookVideoPlayerView(
                        url: url,
                        autoPlay: autoPlayVideo && !isQuickLookPresented,
                        isPlaybackSuspended: isQuickLookPresented
                    )
                        .id(asset.id)
                        .frame(maxWidth: 980, maxHeight: 560)
                        .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous))
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.14), radius: 22, y: 8)
                } else {
                    zoomableVisualStage(for: asset)
                }
            case .audio:
                QuickLookAudioStudioCard(
                    asset: asset,
                    fileURL: activeOriginalURL,
                    isPlaybackSuspended: isQuickLookPresented
                )
                    .id(asset.id)
                    .frame(maxWidth: 560)
            case .model3D:
                QuickLookModel3DViewer(asset: asset, originalURL: activeOriginalURL)
                    .id(asset.id)
                    .padding(.vertical, 6)
            case .document:
                if let url = activeOriginalURL, url.pathExtension.lowercased() == "pdf" {
                    QuickLookPDFView(url: url)
                        .id(asset.id)
                        .frame(maxWidth: 840, maxHeight: 620)
                        .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardOuter, style: .continuous))
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.10), radius: 20, y: 8)
                } else if asset.fileName.lowercased().hasSuffix(".swatch") {
                    ProceduralMediaFallbackCard(asset: asset)
                        .frame(width: 380, height: 380)
                        .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous))
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.38 : 0.12), radius: 22, y: 8)
                        .onTapGesture(count: 2) { onDoubleClickAsset(asset) }
                } else {
                    QuickLookMarkdownReaderCard(asset: asset, originalURL: activeOriginalURL)
                        .id(asset.id)
                        .padding(.vertical, 6)
                        .simultaneousGesture(TapGesture(count: 2).onEnded { onDoubleClickAsset(asset) })
                }
            case .webBookmark:
                webBookmarkStageCard(for: asset)
            }
        }
    }

    @ViewBuilder
    private func zoomableVisualStage(for asset: AssetRecord) -> some View {
        let activePreview = (previewImageAssetID == asset.id) ? previewImage : nil
        interactiveTransformContainer(for: asset) {
            Group {
                if let img = activePreview {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardOuter, style: .continuous))
                } else {
                    AssetThumbnailSurface(
                        asset: asset,
                        loader: loader,
                        tier: .preview1400,
                        cornerRadius: CharkleTheme.Radius.cardOuter,
                        contentMode: .fit,
                        enableHoverPlayback: false
                    )
                }
            }
        }
    }

    private func interactiveTransformContainer<Content: View>(
        for asset: AssetRecord,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .rotationEffect(.degrees(rotationDegrees))
            .scaleEffect(x: flipHorizontal ? -1 : 1, y: flipVertical ? -1 : 1)
            .scaleEffect(zoomScale * quarterTurnFitScale)
            .offset(panOffset)
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.12), radius: 20, y: 8)
            .contentShape(Rectangle())
            .gesture(
                MagnifyGesture()
                    .onChanged { val in
                        if gestureStartScale == nil { gestureStartScale = zoomScale }
                        let next = max(0.5, min(maxZoomLimit, (gestureStartScale ?? 1.0) * val.magnification))
                        zoomScale = next
                        if next <= 1.01 {
                            panOffset = .zero
                            panStartOffset = .zero
                        }
                    }
                    .onEnded { _ in
                        gestureStartScale = nil
                        if zoomScale > 0.94 && zoomScale < 1.06 {
                            withAnimation(CharkleMotion.accessible(CharkleMotion.uiSpring, reduced: reduceMotion)) {
                                zoomScale = 1.0
                                panOffset = .zero
                                panStartOffset = .zero
                            }
                        }
                    }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { val in
                        guard zoomScale > 1.01 else { return }
                        panOffset = CGSize(
                            width: panStartOffset.width + val.translation.width,
                            height: panStartOffset.height + val.translation.height
                        )
                    }
                    .onEnded { _ in
                        guard zoomScale > 1.01 else { return }
                        panStartOffset = panOffset
                    }
            )
            .onTapGesture(count: 2) {
                if asset.prefersExternalOpenOnDoubleClick {
                    onDoubleClickAsset(asset)
                    return
                }
                withAnimation(CharkleMotion.accessible(CharkleMotion.uiSpring, reduced: reduceMotion)) {
                    if zoomScale > 1.1 {
                        zoomScale = 1.0
                        panOffset = .zero
                        panStartOffset = .zero
                    } else {
                        zoomScale = 2.0
                    }
                }
            }
    }

    private func webBookmarkStageCard(for asset: AssetRecord) -> some View {
        let activePreview = (previewImageAssetID == asset.id) ? previewImage : nil
        let webMeta = asset.richMetadata?.webPage
        let externalURL = asset.externalWebURL
        let hasStreamableVideo: Bool = {
            if let webMeta {
                if webMeta.hasVideo || webMeta.attachments.contains(where: { $0.kind == .video }) {
                    return true
                }
            }
            if let externalURL, VideoPlatformResolver.embedPlayer(for: externalURL) != nil {
                return true
            }
            return false
        }()

        return VStack(spacing: 0) {
            if hasStreamableVideo {
                let thumbURL = webMeta?.attachments.first(where: { $0.kind == .video })?.thumbnailURL.flatMap(URL.init(string:))
                    ?? webMeta?.attachments.first(where: { $0.kind == .photo }).flatMap { URL(string: $0.url) }
                let formattedDur: String? = {
                    guard let secs = webMeta?.durationSeconds ?? asset.durationSeconds, secs > 0 else { return nil }
                    let total = Int(secs.rounded())
                    let h = total / 3600
                    let m = (total % 3600) / 60
                    let s = total % 60
                    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
                }()
                QuickLookStreamingVideoView(
                    playbackKey: "filmstrip-web:\(asset.id.uuidString):\(asset.sourceURL ?? "")",
                    coverURL: thumbURL,
                    fallbackCoverImage: activePreview
                        ?? loader.cachedImage(for: asset.id, tier: .preview1400)
                        ?? loader.cachedImage(for: asset.id, tier: .grid520),
                    durationText: formattedDur,
                    watchURL: externalURL,
                    openActionLabel: "在浏览器中打开",
                    autoPlay: autoPlayVideo && !isQuickLookPresented,
                    isPlaybackSuspended: isQuickLookPresented,
                    resolvePlan: {
                        if let webMeta {
                            return await VideoPlatformResolver.resolveWebPagePlaybackPlan(
                                for: webMeta,
                                fallbackURL: externalURL
                            )
                        }
                        let embed = externalURL.flatMap { VideoPlatformResolver.embedPlayer(for: $0) }
                        return VideoStreamPlaybackPlan(directStreams: [], embedPlayer: embed, watchURL: externalURL)
                    }
                )
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .frame(maxWidth: 780)
            } else {
                ZStack(alignment: .bottomTrailing) {
                    Group {
                        if let img = activePreview {
                            Image(nsImage: img)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                        } else {
                            AssetThumbnailSurface(
                                asset: asset,
                                loader: loader,
                                tier: .preview1400,
                                cornerRadius: 0,
                                contentMode: .fit,
                                enableHoverPlayback: false
                            )
                        }
                    }
                    .frame(maxWidth: 780, maxHeight: 440)
                    .background(CharkleTheme.surfaceElevated(for: colorScheme))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onOpenQuickLook(asset)
                    }

                    if externalURL != nil {
                        Button {
                            onOpenQuickLook(asset)
                        } label: {
                            Label("在浏览器中打开", systemImage: "safari")
                                .font(CharkleTheme.text(.caption, weight: .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .padding(14)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color(charkleHex: asset.dominantColors.first?.hex ?? "#5C6B73"))
                        .frame(width: 9, height: 9)
                    Text(asset.sourceDomain ?? "网页书签")
                        .font(CharkleTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let urlStr = asset.sourceURL {
                        Text(urlStr)
                            .font(CharkleTheme.text(.caption, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Text(asset.title)
                    .font(CharkleTheme.text(.headline, weight: .semibold))
                    .lineLimit(2)
                if !asset.notes.isEmpty {
                    Text(asset.notes)
                        .font(CharkleTheme.text(.body))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(maxWidth: 780, alignment: .leading)
            .background(CharkleTheme.surfaceElevated(for: colorScheme))
        }
        .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous)
                .strokeBorder(CharkleTheme.hairline(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.34 : 0.10), radius: 20, y: 8)
    }

    // MARK: - Preview Controls & Metadata Bar

    private func previewControlAndMetadataBar(
        for asset: AssetRecord,
        activeIndex: Int?,
        supportsTransform: Bool
    ) -> some View {
        VStack(spacing: 8) {
            // Direct Preview Controls Pill (Zoom, Rotate, Flip, Reset, QuickLook)
            if supportsTransform {
                CharkleGlassContainer(spacing: 8) {
                    HStack(spacing: 6) {
                        // Zoom Controls
                        HStack(spacing: 2) {
                            controlIconButton("minus.magnifyingglass", help: "缩小") {
                                stepZoom(by: 0.8)
                            }
                            Button {
                                resetViewTransform(animated: true)
                            } label: {
                                Text("\(Int((zoomScale * 100).rounded()))%")
                                    .font(CharkleTheme.text(.caption, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(.primary.opacity(0.88))
                                    .frame(minWidth: 42)
                                    .padding(.vertical, 4)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .charkleTooltip("重置缩放", group: "filmstrip-hud", edge: .top)

                            controlIconButton("plus.magnifyingglass", help: "放大") {
                                stepZoom(by: 1.25)
                            }
                            controlIconButton("1.magnifyingglass", help: "重置视图") {
                                resetViewTransform(animated: true)
                            }
                        }

                        controlDivider

                        // Rotate & Flip Controls
                        HStack(spacing: 2) {
                            controlIconButton("rotate.left", help: "逆时针旋转 90°") {
                                rotatePreview(by: -90)
                            }
                            controlIconButton("rotate.right", help: "顺时针旋转 90°") {
                                rotatePreview(by: 90)
                            }
                            controlIconButton(
                                "arrow.left.and.right.righttriangle.left.righttriangle.right",
                                help: "水平翻转",
                                isActive: flipHorizontal
                            ) {
                                toggleFlip(horizontal: true)
                            }
                            controlIconButton(
                                "arrow.up.and.down.righttriangle.up.righttriangle.down",
                                help: "垂直翻转",
                                isActive: flipVertical
                            ) {
                                toggleFlip(horizontal: false)
                            }

                            if hasAnyTransformOrZoom {
                                Button {
                                    resetViewTransform(animated: true)
                                } label: {
                                    HStack(spacing: 3) {
                                        if displayRotationDegrees != 0 {
                                            Text("\(displayRotationDegrees)°")
                                                .font(CharkleTheme.text(.caption, weight: .semibold))
                                                .monospacedDigit()
                                        }
                                        Image(systemName: "arrow.uturn.backward")
                                            .font(.system(size: 9.5, weight: .semibold))
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous))
                                }
                                .buttonStyle(CharkleTactileButtonStyle())
                                .charkleTooltip("重置视图", group: "filmstrip-hud", edge: .top)
                                .transition(CharkleMotion.originTransition(anchor: .trailing, scale: 0.94, reduced: reduceMotion))
                            }
                        }
                        .animation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion), value: hasAnyTransformOrZoom)

                        controlDivider

                        Button {
                            onOpenQuickLook(asset)
                        } label: {
                            HStack(spacing: 4) {
                                CharkleIcon("quicklook", style: .duotone, size: 13.5)
                                Text("快速预览")
                                    .font(CharkleTheme.text(.caption, weight: .medium))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(CharkleTactileButtonStyle())
                        .charkleTooltip("快速预览", shortcut: "Space", group: "filmstrip-hud", edge: .top)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .charkleLiquidGlass(.regular, in: Capsule(style: .continuous))
                }
            }

            // Compact Metadata & Star Rating Strip
            HStack(spacing: 12) {
                Text(asset.title)
                    .font(CharkleTheme.text(.body, weight: .semibold))
                    .lineLimit(1)

                if asset.pixelWidth > 0 && asset.pixelHeight > 0 {
                    Text("\(asset.pixelWidth) × \(asset.pixelHeight)")
                        .font(CharkleTheme.text(.caption))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                if let idx = activeIndex {
                    Text("\(idx + 1) / \(assets.count)")
                        .font(CharkleTheme.text(.caption, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule(style: .continuous))
                }

                // Quick 1-5 Star Rating
                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            let next = asset.rating == star ? 0 : star
                            onSetRating([asset.id], next)
                        } label: {
                            Image(systemName: star <= asset.rating ? "star.fill" : "star")
                                .font(.system(size: 11))
                                .foregroundStyle(star <= asset.rating ? Color.orange : Color.secondary.opacity(0.5))
                                .scaleEffect(star == asset.rating && !reduceMotion ? 1.08 : 1.0)
                                .animation(CharkleMotion.accessible(CharkleMotion.microOvershoot, reduced: reduceMotion), value: asset.rating)
                        }
                        .accessibilityLabel("\(star) 星")
                        .buttonStyle(.plain)
                    }
                }

                if !supportsVisualTransform {
                    Button {
                        onOpenQuickLook(asset)
                    } label: {
                        HStack(spacing: 4) {
                            CharkleIcon("quicklook", style: .duotone, size: 13.5)
                            Text("快速预览")
                                .font(CharkleTheme.text(.caption, weight: .medium))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.06), in: Capsule(style: .continuous))
                    }
                    .buttonStyle(CharkleTactileButtonStyle())
                }
            }
        }
    }

    private func controlIconButton(
        _ systemName: String,
        help: String,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isActive ? Color.white : Color.primary.opacity(0.84))
                .frame(width: 26, height: 26)
                .background(
                    isActive ? Color.accentColor : Color.clear,
                    in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous))
        }
        .buttonStyle(CharkleTactileButtonStyle())
        .accessibilityLabel(help)
        .charkleTooltip(help, group: "filmstrip-hud", edge: .top)
    }

    private var controlDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.14))
            .frame(width: 1, height: 15)
            .padding(.horizontal, 2)
    }

    // MARK: - Full Right-Click Context Menu

    private func effectiveTargetIDs(for item: AssetRecord) -> [UUID] {
        guard selectedAssetIDs.contains(item.id), !selectedAssetIDs.isEmpty else {
            return [item.id]
        }
        var ordered: [UUID] = [item.id]
        ordered.reserveCapacity(selectedAssetIDs.count)
        for asset in assets where asset.id != item.id && selectedAssetIDs.contains(asset.id) {
            ordered.append(asset.id)
        }
        return ordered
    }

    @ViewBuilder
    private func assetContextMenu(for item: AssetRecord) -> some View {
        let targetIDs = effectiveTargetIDs(for: item)
        let isMulti = targetIDs.count > 1

        // 1. Primary Viewing Group
        if item.isExternalWebLink {
            Button {
                onOpenQuickLook(item)
            } label: {
                Label("在浏览器中打开", systemImage: "safari")
            }
        } else {
            Button {
                onOpenQuickLook(item)
            } label: {
                Label("快速预览", systemImage: "eye")
            }

            if let rawURL = item.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawURL.isEmpty,
               let webURL = URL(string: rawURL),
               webURL.scheme != nil {
                Button {
                    if let onOpenSourceURL {
                        onOpenSourceURL(webURL)
                    } else {
                        NSWorkspace.shared.open(webURL)
                    }
                } label: {
                    Label("打开来源网页", systemImage: "safari")
                }
            }
        }

        Button {
            onRevealInFinder(item.id)
        } label: {
            Label("在访达中显示", systemImage: "folder")
        }

        Button {
            onOpenWithDefaultApp(targetIDs)
        } label: {
            Label("用默认应用打开", systemImage: "arrow.up.right.square")
        }

        // 2. Trashed vs Active Operations
        if item.isTrashed {
            Divider()

            Button {
                onRestoreAssets(targetIDs)
            } label: {
                Label(
                    isMulti ? "放回原处（\(targetIDs.count) 项）" : "放回原处",
                    systemImage: "arrow.uturn.backward"
                )
            }

            Button(role: .destructive) {
                onPermanentlyDeleteAssets(targetIDs)
            } label: {
                Label(
                    isMulti ? "彻底删除（\(targetIDs.count) 项）…" : "彻底删除…",
                    systemImage: "trash.slash"
                )
            }
        } else {
            // Clipboard Group
            Divider()

            Button {
                onCopyAssets(targetIDs)
            } label: {
                Label(isMulti ? "拷贝 \(targetIDs.count) 项" : "拷贝", systemImage: "doc.on.doc")
            }

            Button {
                onCutAssets(targetIDs)
            } label: {
                Label(isMulti ? "剪切 \(targetIDs.count) 项" : "剪切", systemImage: "scissors")
            }

            // Organization & Actions Group
            Divider()

            Menu {
                CharkleHierarchicalFolderMenuContent(
                    folders: folders,
                    includeInbox: true,
                    selectedFolderID: targetIDs.count == 1 ? item.folderID : nil,
                    highlightSelection: targetIDs.count == 1,
                    parentSelfPrefix: "放入"
                ) { folderID in
                    onMoveToFolder(targetIDs, folderID)
                }
            } label: {
                Label("移动到", systemImage: "folder.badge.plus")
            }

            Menu {
                let activeBoard = activeMoodboardID.flatMap { activeID in
                    boards.first(where: { $0.id == activeID })
                }
                let otherBoards = boards.filter { $0.id != activeBoard?.id }
                if let activeBoard {
                    Button {
                        onAddToMoodboard(targetIDs, activeBoard.id)
                    } label: {
                        Label(activeBoard.title, systemImage: "star.fill")
                    }
                }
                ForEach(otherBoards) { board in
                    Button(board.title) {
                        onAddToMoodboard(targetIDs, board.id)
                    }
                }
                if !boards.isEmpty {
                    Divider()
                }
                Button {
                    if let onCreateMoodboardWithAssets {
                        onCreateMoodboardWithAssets(targetIDs)
                    } else {
                        onAddToMoodboard(targetIDs, nil)
                    }
                } label: {
                    Label("新建情绪板…", systemImage: "plus")
                }
            } label: {
                Label("加入情绪板", systemImage: "rectangle.3.group")
            }

            if targetIDs.count >= 2, let onMergeIntoVersionStack {
                Menu {
                    Button {
                        onMergeIntoVersionStack(targetIDs, item.id)
                    } label: {
                        Label("合并版本（\(targetIDs.count) 项）", systemImage: "square.stack.3d.up")
                    }
                } label: {
                    Label("版本", systemImage: "square.stack.3d.up")
                }
            } else if targetIDs.count == 1,
                      let stack = item.richMetadata?.versionStack,
                      (onOpenVersionDiff != nil || onSetPrimaryVersion != nil || onUnstackVersion != nil) {
                Menu {
                    if let onOpenVersionDiff {
                        Button {
                            onOpenVersionDiff(item)
                        } label: {
                            Label("对比差异", systemImage: "arrow.left.arrow.right")
                        }
                    }
                    if let onSetPrimaryVersion {
                        if stack.isPinnedPrimary {
                            // Status row (not a disabled command) so "already primary" never reads as "unavailable".
                            Label("当前主版本", systemImage: "checkmark")
                        } else {
                            Button {
                                onSetPrimaryVersion(item.id)
                            } label: {
                                Label("设为主版本", systemImage: "pin")
                            }
                        }
                    }
                    if let onUnstackVersion {
                        Button {
                            onUnstackVersion(item.id)
                        } label: {
                            Label("拆分为独立素材", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                } label: {
                    Label("版本", systemImage: "square.stack.3d.up")
                }
            }

            let resolveCutout = resolveSubjectCutoutAsset ?? { id in
                id == item.id ? item : assets.first { $0.id == id }
            }
            let cutout = SubjectCutoutMenu(targetIDs: targetIDs, resolveAsset: resolveCutout)
            if let cutout {
                Menu {
                    cutout.buttons { onExtractSubjectCutout(targetIDs, $0) }
                } label: {
                    Label(SubjectCutoutMenu.title, systemImage: SubjectCutoutMenu.symbol)
                }
            }

            Menu {
                Button {
                    onRetagAssets(targetIDs)
                } label: {
                    Label(
                        isMulti ? "AI 重新打标（\(targetIDs.count) 项）" : "AI 重新打标",
                        systemImage: "sparkles"
                    )
                }

                if let rawHex = item.dominantColors.first?.hex.uppercased(), !rawHex.isEmpty {
                    let displayHex = rawHex.hasPrefix("#") ? rawHex : "#\(rawHex)"
                    Button {
                        if let onCopyColorHex {
                            onCopyColorHex(displayHex)
                        } else {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(displayHex, forType: .string)
                        }
                    } label: {
                        Label("复制主色 \(displayHex)", systemImage: "paintpalette")
                    }
                }

                Button {
                    onTogglePinOffline(targetIDs, !item.pinnedOffline)
                } label: {
                    Label(
                        item.pinnedOffline ? "取消保留在本地" : "保留在本地",
                        systemImage: item.pinnedOffline ? "icloud" : "arrow.down.circle"
                    )
                }

                if onOpenInPureRef != nil || onExportToPureRef != nil {
                    Menu {
                        if let onOpenInPureRef {
                            Button {
                                onOpenInPureRef(targetIDs)
                            } label: {
                                Label("在 PureRef 中打开", systemImage: "arrow.up.forward.app")
                            }
                        }
                        if let onExportToPureRef {
                            Button {
                                onExportToPureRef(targetIDs)
                            } label: {
                                Label("导出为 .pur…", systemImage: "square.and.arrow.up")
                            }
                        }
                    } label: {
                        Label("发送到 PureRef", systemImage: "square.grid.2x2")
                    }
                }
            } label: {
                Label("更多操作", systemImage: "ellipsis.circle")
            }

            Divider()

            Button(role: .destructive) {
                onTrashAssets(targetIDs)
            } label: {
                Label(
                    isMulti ? "移至废纸篓（\(targetIDs.count) 项）" : "移至废纸篓",
                    systemImage: "trash"
                )
            }
        }
    }

    // MARK: - Transform, Zoom & Keyboard Actions

    private func applyWheelZoom(factor: CGFloat) {
        guard supportsVisualTransform else { return }
        let ceiling = maxZoomLimit
        let next = max(0.5, min(ceiling, zoomScale * factor))
        zoomScale = next
        if next <= 1.01 {
            panOffset = .zero
            panStartOffset = .zero
        }
    }

    private var maxZoomLimit: CGFloat {
        guard let asset = activeAsset else { return 6.0 }
        let longest = max(asset.pixelWidth, asset.pixelHeight)
        return max(6.0, min(16.0, CGFloat(longest) / 550.0))
    }

    private func stepZoom(by factor: CGFloat) {
        guard supportsVisualTransform else { return }
        let ceiling = maxZoomLimit
        withAnimation(CharkleMotion.accessible(CharkleMotion.uiSpring, reduced: reduceMotion)) {
            let next = max(0.5, min(ceiling, zoomScale * factor))
            zoomScale = next
            if next <= 1.01 {
                panOffset = .zero
                panStartOffset = .zero
            }
        }
    }

    private func rotatePreview(by screenDelta: Double) {
        guard supportsVisualTransform else { return }
        // Screen-space flip wraps inner rotation: R(Δ) * S * R(θ) = S * R(θ + sx*sy*Δ)
        let parity: Double = (flipHorizontal != flipVertical) ? -1.0 : 1.0
        withAnimation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion)) {
            rotationDegrees += screenDelta * parity
        }
    }

    private func toggleFlip(horizontal: Bool) {
        guard supportsVisualTransform else { return }
        withAnimation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion)) {
            if horizontal {
                flipHorizontal.toggle()
            } else {
                flipVertical.toggle()
            }
        }
    }

    private func resetViewTransform(animated: Bool) {
        let apply = {
            zoomScale = 1.0
            panOffset = .zero
            panStartOffset = .zero
            rotationDegrees = 0
            flipHorizontal = false
            flipVertical = false
        }
        if animated {
            withAnimation(CharkleMotion.accessible(CharkleMotion.uiSpring, reduced: reduceMotion)) {
                apply()
            }
        } else {
            apply()
        }
    }

    private func handleStageKeyDown(_ event: NSEvent) -> NSEvent? {
        guard !isQuickLookPresented else { return event }
        if let window = event.window {
            if window.attachedSheet != nil || NSApp.modalWindow != nil { return event }
            if let responder = window.firstResponder,
               responder is NSTextView || responder is NSTextField || responder is NSText {
                return event
            }
        }
        // Explicitly ignore Caps Lock, NumPad, and Function flags so arrows and Space always respond.
        let primaryModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let isUnmodified = primaryModifiers.isEmpty
        let isShiftOnly = primaryModifiers == .shift

        if isUnmodified {
            switch event.keyCode {
            case 49: // Space -> open Quick Look for active filmstrip asset
                if event.isARepeat { return nil }
                if let asset = activeAsset {
                    onOpenQuickLook(asset)
                    return nil
                }
            case 123: // Left Arrow
                step(by: -1)
                return nil
            case 124: // Right Arrow
                step(by: 1)
                return nil
            default:
                break
            }
        }

        if supportsVisualTransform, let chars = event.charactersIgnoringModifiers?.lowercased() {
            if isUnmodified && chars == "r" {
                rotatePreview(by: 90)
                return nil
            }
            if isShiftOnly && chars == "r" {
                rotatePreview(by: -90)
                return nil
            }
            if isShiftOnly && chars == "h" {
                toggleFlip(horizontal: true)
                return nil
            }
            if isShiftOnly && chars == "v" {
                toggleFlip(horizontal: false)
                return nil
            }
            if isUnmodified && chars == "0" {
                resetViewTransform(animated: true)
                return nil
            }
            if (isUnmodified || isShiftOnly) && (chars == "+" || chars == "=") {
                stepZoom(by: 1.25)
                return nil
            }
            if isUnmodified && chars == "-" {
                stepZoom(by: 0.8)
                return nil
            }
        }
        return event
    }

    private func selectFilmstripItem(_ item: AssetRecord) {
        let mods = NSEvent.modifierFlags
        // Capture anchor BEFORE updating `focusedAssetID` (which `activeIndex` reads!)
        let previousAnchor = activeIndex
        focusedAssetID = item.id
        if mods.contains(.command) {
            if selectedAssetIDs.contains(item.id) {
                selectedAssetIDs.remove(item.id)
            } else {
                selectedAssetIDs.insert(item.id)
            }
        } else if mods.contains(.shift), let anchor = previousAnchor, let target = indexOfAsset(id: item.id) {
            let lo = min(anchor, target)
            let hi = max(anchor, target)
            for idx in lo...hi {
                selectedAssetIDs.insert(assets[idx].id)
            }
        } else {
            selectedAssetIDs = [item.id]
        }
    }

    private func step(by delta: Int) {
        guard let currentIdx = activeIndex, !assets.isEmpty else { return }
        let nextIdx = max(0, min(assets.count - 1, currentIdx + delta))
        guard nextIdx != currentIdx else { return }
        let target = assets[nextIdx]
        focusedAssetID = target.id
        selectedAssetIDs = [target.id]
    }

    private func releasePlaybackLease() {
        guard let token = playbackLeaseToken else { return }
        playbackLeaseToken = nil
        let end = endPlaybackLease
        Task { await end(token) }
    }

    private func loadPreview(for id: UUID) {
        previewLoadTask?.cancel()
        releasePlaybackLease()
        activeOriginalURL = nil
        if let cachedOrig = loader.cachedOriginalImage(for: id) {
            previewImageAssetID = id
            previewImage = cachedOrig
        } else if let cached = loader.cachedImage(for: id, tier: .preview1400) ?? loader.cachedImage(for: id, tier: .grid520) {
            previewImageAssetID = id
            previewImage = cached
        } else {
            previewImageAssetID = nil
            previewImage = nil
        }
        let targetIdx = indexOfAsset(id: id)
        let targetAsset = targetIdx.map { assets[$0] }
        if let center = targetIdx {
            let lo = max(0, center - 6)
            let hi = min(assets.count - 1, center + 6)
            if lo <= hi {
                let neighborIDs = (lo...hi).compactMap { idx -> UUID? in
                    let candidate = assets[idx].id
                    return candidate == id ? nil : candidate
                }
                if !neighborIDs.isEmpty {
                    loader.prefetch(assetIDs: neighborIDs, tier: .grid520)
                }
            }
        }
        let wantsPlaybackLease = targetAsset.map {
            $0.mediaKind == .video || $0.mediaKind == .audio || $0.mediaKind == .webBookmark
        } ?? false
        previewLoadTask = Task {
            if wantsPlaybackLease, let token = await beginPlaybackLease(id) {
                guard !Task.isCancelled else {
                    await endPlaybackLease(token)
                    return
                }
                playbackLeaseToken = token
            }
            let orig = await resolveOriginalURL(id)
            guard !Task.isCancelled else { return }
            activeOriginalURL = orig

            let wantsOriginalRaster = targetAsset.map {
                !$0.isGitHubRepo && !$0.isSocialPost && ($0.mediaKind == .image || $0.mediaKind == .designFile)
            } ?? true

            if wantsOriginalRaster, let orig,
               let fullImage = await loader.loadOriginalImage(for: id, url: orig) {
                guard !Task.isCancelled else { return }
                previewImageAssetID = id
                previewImage = fullImage
                return
            }

            if let img = await loader.loadImage(for: id, tier: .preview1400) {
                guard !Task.isCancelled else { return }
                previewImageAssetID = id
                previewImage = img
            }
        }
    }
}

/// Isolated bottom filmstrip scrubber so stage zoom/pan/rotation ticks never re-evaluate
/// the horizontal `LazyHStack` cells and each cell performs an O(1) `activeAssetID == item.id` check.
private struct FilmstripScrubberBar<ContextMenuContent: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let assets: [AssetRecord]
    let assetIndexByID: [UUID: Int]
    let activeAssetID: UUID?
    let selectedAssetIDs: Set<UUID>
    let loader: ThumbnailImageLoader
    let isQuickLookPresented: Bool
    let onSelectItem: (AssetRecord) -> Void
    let onDoubleClickItem: (AssetRecord) -> Void
    let effectiveTargetIDs: (AssetRecord) -> [UUID]
    let onReorderAssets: (([UUID], UUID, AssetReorderZone) -> Void)?
    @ViewBuilder let contextMenuBuilder: (AssetRecord) -> ContextMenuContent

    @State private var activeDragSession: FilmstripDragSession? = nil
    @State private var dropIndicator: (targetID: UUID, zone: AssetReorderZone)? = nil

    private var dropUTTypes: [UTType] {
        [CharkleDragIdentifiers.internalDragUTType, .plainText]
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(assets) { item in
                        let idx: Int = {
                            if let cached = assetIndexByID[item.id], cached < assets.count, assets[cached].id == item.id {
                                return cached
                            }
                            return assets.firstIndex(where: { $0.id == item.id }) ?? 0
                        }()
                        cell(for: item, index: idx)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
            .background(HorizontalWheelScrollRedirector())
            .frame(height: 96)
            .background(CharkleTheme.surfaceElevated(for: colorScheme).opacity(0.86))
            .onChange(of: activeAssetID) { _, newID in
                guard let newID else { return }
                withAnimation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion)) {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
    }

    private func cell(for item: AssetRecord, index: Int) -> some View {
        let isFocused = activeAssetID == item.id
        let isSelected = selectedAssetIDs.contains(item.id)
        let thumbW: CGFloat = max(46, min(116, 68 * CGFloat(max(0.6, min(1.75, item.aspectRatio)))))
        let thumbRadius = CharkleTheme.Radius.concentricInner(outer: CharkleTheme.Radius.popoverOuter, padding: 8)
        let activeZone: AssetReorderZone? = (dropIndicator?.targetID == item.id) ? dropIndicator?.zone : nil

        return AssetThumbnailSurface(
            asset: item,
            loader: loader,
            tier: .grid520,
            cornerRadius: thumbRadius,
            contentMode: .fill,
            enableHoverPlayback: !isQuickLookPresented
        )
        .frame(width: thumbW, height: 68)
        .overlay(
            RoundedRectangle(cornerRadius: thumbRadius, style: .continuous)
                .strokeBorder(
                    isFocused ? Color.accentColor : (isSelected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.12)),
                    lineWidth: isFocused ? 2.5 : (isSelected ? 1.5 : CharkleTheme.hairlineWidth)
                )
        )
        .overlay(alignment: .leading) {
            if activeZone == .before {
                Capsule(style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: 2.5, height: 64)
                    .offset(x: -5.5)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .trailing) {
            if activeZone == .after {
                Capsule(style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: 2.5, height: 64)
                    .offset(x: 5.5)
                    .allowsHitTesting(false)
            }
        }
        .scaleEffect(isFocused && !reduceMotion ? 1.04 : 1.0)
        .animation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion), value: isFocused)
        .contentShape(RoundedRectangle(cornerRadius: thumbRadius, style: .continuous))
        .onTapGesture(count: 2) {
            onDoubleClickItem(item)
        }
        .onTapGesture {
            onSelectItem(item)
        }
        .contextMenu {
            contextMenuBuilder(item)
        }
        .id(item.id)
        .onDrag {
            let ids = effectiveTargetIDs(item)
            activeDragSession = FilmstripDragSession(ids: ids, boundChangeCount: nil)
            let provider = NSItemProvider()
            let encoded = CharkleDragIdentifiers.encode(assetIDs: ids)
            provider.registerDataRepresentation(forTypeIdentifier: CharkleDragIdentifiers.internalPasteboardType.rawValue, visibility: .ownProcess) { completion in
                completion(Data(encoded.utf8), nil)
                return nil
            }
            provider.registerDataRepresentation(forTypeIdentifier: UTType.plainText.identifier, visibility: .all) { completion in
                completion(Data(encoded.utf8), nil)
                return nil
            }
            // Use data representation for UTType.fileURL (avoid registerFileRepresentation(.fileURL) which
            // triggers nil URL bridging SIGTRAP inside SwiftUI PasteboardUtility.loadFileSystemItem on macOS 26/27).
            if let fileURL = loader.cachedDragFileURL(for: item),
               fileURL.isFileURL,
               FileManager.default.fileExists(atPath: fileURL.path) {
                provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
                    completion(fileURL.dataRepresentation, nil)
                    return nil
                }
            }
            return provider
        }
        .onDrop(
            of: dropUTTypes,
            delegate: FilmstripCardDropDelegate(
                targetItemID: item.id,
                targetIndex: index,
                cardWidth: thumbW,
                assets: assets,
                assetIndexByID: assetIndexByID,
                activeDragSession: $activeDragSession,
                dropIndicator: $dropIndicator,
                onReorderAssets: onReorderAssets
            )
        )
    }
}

struct FilmstripDragSession: Equatable, Sendable {
    var ids: [UUID]
    var boundChangeCount: Int?

    /// Resolves dragged asset IDs strictly for the current drag pasteboard session, clearing stale
    /// cancelled/ended sessions whenever `changeCount` advances or non-Charkle text is dragged.
    static func resolveLiveIDs(
        session: inout FilmstripDragSession?,
        pasteboardChangeCount: Int,
        pasteboardRawString: String?,
        hasInternalPasteboardType: Bool
    ) -> [UUID] {
        if let pasteboardRawString {
            if let decoded = CharkleDragIdentifiers.decodeAssetIDs(from: pasteboardRawString), !decoded.isEmpty {
                session = FilmstripDragSession(ids: decoded, boundChangeCount: pasteboardChangeCount)
                return decoded
            } else {
                // Current drag pasteboard carries plain text or foreign content -> invalidate any prior session.
                session = nil
                return []
            }
        }

        guard var current = session else {
            return []
        }

        if let bound = current.boundChangeCount {
            guard bound == pasteboardChangeCount, hasInternalPasteboardType else {
                session = nil
                return []
            }
            return current.ids
        } else {
            guard hasInternalPasteboardType else {
                session = nil
                return []
            }
            current.boundChangeCount = pasteboardChangeCount
            session = current
            return current.ids
        }
    }
}

@MainActor
private final class FilmstripReorderCallbackBox {
    let handler: ([UUID], UUID, AssetReorderZone) -> Void
    init(_ handler: @escaping ([UUID], UUID, AssetReorderZone) -> Void) {
        self.handler = handler
    }
}

private struct FilmstripCardDropDelegate: DropDelegate {
    let targetItemID: UUID
    let targetIndex: Int
    let cardWidth: CGFloat
    let assets: [AssetRecord]
    let assetIndexByID: [UUID: Int]
    @Binding var activeDragSession: FilmstripDragSession?
    @Binding var dropIndicator: (targetID: UUID, zone: AssetReorderZone)?
    let onReorderAssets: (([UUID], UUID, AssetReorderZone) -> Void)?

    private func currentSessionIDs(info: DropInfo) -> [UUID] {
        let dragPB = NSPasteboard(name: .drag)
        let raw = dragPB.string(forType: CharkleDragIdentifiers.internalPasteboardType)
            ?? dragPB.pasteboardItems?.first?.string(forType: CharkleDragIdentifiers.internalPasteboardType)
            ?? dragPB.string(forType: .string)
        let hasInternalType = (dragPB.types?.contains(CharkleDragIdentifiers.internalPasteboardType) == true)
            || info.hasItemsConforming(to: [CharkleDragIdentifiers.internalDragUTType])
        return FilmstripDragSession.resolveLiveIDs(
            session: &activeDragSession,
            pasteboardChangeCount: dragPB.changeCount,
            pasteboardRawString: raw,
            hasInternalPasteboardType: hasInternalType
        )
    }

    private func resolvedZone(for location: CGPoint, draggedIDs: [UUID]) -> AssetReorderZone {
        let sourceIndices = draggedIDs.compactMap { id -> Int? in
            if let cached = assetIndexByID[id], cached < assets.count, assets[cached].id == id {
                return cached
            }
            return assets.firstIndex(where: { $0.id == id })
        }
        let sourceIdx = sourceIndices.min() ?? -1
        return CustomAssetOrderEngine.resolveReorderZone(
            point: location,
            rect: CGRect(x: 0, y: 0, width: max(1, cardWidth), height: 68),
            axis: .horizontal,
            sourceIndex: sourceIdx,
            targetIndex: targetIndex,
            isSingleDrag: draggedIDs.count <= 1,
            sourceIndices: sourceIndices
        )
    }

    func validateDrop(info: DropInfo) -> Bool {
        guard onReorderAssets != nil, assets.count >= 2 else { return false }
        let liveIDs = currentSessionIDs(info: info)
        if !liveIDs.isEmpty {
            return !liveIDs.contains(targetItemID)
        }
        return info.hasItemsConforming(to: [CharkleDragIdentifiers.internalDragUTType])
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let liveIDs = currentSessionIDs(info: info)
        let canAccept: Bool
        if onReorderAssets == nil || assets.count < 2 {
            canAccept = false
        } else if !liveIDs.isEmpty {
            canAccept = !liveIDs.contains(targetItemID)
        } else {
            canAccept = info.hasItemsConforming(to: [CharkleDragIdentifiers.internalDragUTType])
        }
        guard canAccept else {
            if dropIndicator?.targetID == targetItemID {
                dropIndicator = nil
            }
            return DropProposal(operation: .forbidden)
        }
        dropIndicator = (targetID: targetItemID, zone: resolvedZone(for: info.location, draggedIDs: liveIDs))
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if dropIndicator?.targetID == targetItemID {
            dropIndicator = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let liveIDs = currentSessionIDs(info: info)
        let fallbackZone = resolvedZone(for: info.location, draggedIDs: liveIDs)
        let zone = dropIndicator?.targetID == targetItemID
            ? (dropIndicator?.zone ?? fallbackZone)
            : fallbackZone
        dropIndicator = nil
        activeDragSession = nil
        guard let onReorderAssets else { return false }

        if !liveIDs.isEmpty {
            guard !liveIDs.contains(targetItemID) else { return false }
            onReorderAssets(liveIDs, targetItemID, zone)
            return true
        }

        let customUT = CharkleDragIdentifiers.internalDragUTType
        let targetID = targetItemID
        let currentAssets = assets
        let dropLocation = info.location
        let width = cardWidth
        let tgtIndex = targetIndex
        let callbackBox = FilmstripReorderCallbackBox(onReorderAssets)
        for provider in info.itemProviders(for: [customUT]) {
            provider.loadDataRepresentation(forTypeIdentifier: customUT.identifier) { data, _ in
                guard let data, let raw = String(data: data, encoding: .utf8) else { return }
                Task { @MainActor in
                    guard let ids = CharkleDragIdentifiers.decodeAssetIDs(from: raw),
                          !ids.isEmpty,
                          !ids.contains(targetID) else { return }
                    let srcIndices = ids.compactMap { id in currentAssets.firstIndex(where: { $0.id == id }) }
                    let effectiveZone = CustomAssetOrderEngine.resolveReorderZone(
                        point: dropLocation,
                        rect: CGRect(x: 0, y: 0, width: max(1, width), height: 68),
                        axis: .horizontal,
                        sourceIndex: srcIndices.min() ?? -1,
                        targetIndex: tgtIndex,
                        isSingleDrag: ids.count <= 1,
                        sourceIndices: srcIndices
                    )
                    callbackBox.handler(ids, targetID, effectiveZone)
                }
            }
            return true
        }
        return false
    }
}
