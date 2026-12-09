import AppKit
import AVKit
import CharkleCanvas
import CharkleCore
import PDFKit
import SwiftUI

/// Full-Media Quick Look (`Space` to open/close) with continuous card-to-overlay hero zoom,
/// soft blurred low-saturation ambient backdrop, floating Apple Liquid Glass bottom HUD controls,
/// and dedicated playback/inspection for all 7 `MediaKind`s.
public struct QuickLookOverlayView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let asset: AssetRecord
    public let library: LibraryStore
    public let moodboards: MoodboardStore
    public let coordinator: AppCoordinatorStore
    public let syncAndAI: SyncAndAIStore?
    public let heroNamespace: Namespace.ID
    public let onClose: () -> Void
    public let onStep: (Int) -> Void
    public let onCopyHex: (String) -> Void
    public let onFilterByColor: (String) -> Void

    @State private var originalURL: URL?
    @State private var highResImage: NSImage?
    @State private var previewAssetID: UUID?
    @State private var isLoadingOriginalImage: Bool = false
    @State private var isLongStripScrollMode: Bool = false
    @State private var stageAppeared: Bool = false
    @State private var backdropVisible: Bool = false
    @State private var isDismissing: Bool = false
    @State private var connectedSourceRect: CGRect?
    @State private var dismissTargetRect: CGRect?
    @State private var dismissTask: Task<Void, Never>?
    @State private var zoomScale: CGFloat = 1.0
    @State private var gestureStartScale: CGFloat?
    @State private var panOffset: CGSize = .zero
    @State private var panStartOffset: CGSize = .zero
    @State private var rotationDegrees: Double = 0
    @State private var flipHorizontal: Bool = false
    @State private var flipVertical: Bool = false
    @State private var stageViewportSize: CGSize = CGSize(width: 960, height: 640)
    @State private var stageCenterInWindow: CGPoint = .zero
    @State private var showSecondaryControls: Bool = false
    @State private var confirmPermanentDelete: Bool = false
    @State private var overlayWidth: CGFloat = 1280
    @State private var liveDraggedInspectorWidth: CGFloat? = nil
    @State private var inspectorDragStartWidth: CGFloat = AppCoordinatorStore.defaultInspectorWidth
    @State private var isInspectorDividerHovered: Bool = false
    @State private var isDraggingInspectorDivider: Bool = false
    @State private var localVideoCaptureBridge = StreamingFrameCaptureBridge()
    @State private var isCapturingCoverFrame: Bool = false
    @State private var quickLookInspectorOverride: Bool? = nil
    /// Rule-resolved inspector default captured when the user manually overrode it. The override keeps
    /// applying to subsequent items for this Quick Look session while their rule default is unchanged.
    @State private var quickLookOverrideBaseline: Bool? = nil
    /// Cache-eviction lease held while a playable original (video / audio / downloaded bookmark video) is on stage.
    @State private var playbackLeaseToken: UUID? = nil
    @State private var isCinemaControlsCollapsed: Bool = false
    @State private var showClipStudio: Bool = false
    @State private var isClipComposerExpanded: Bool = false
    @State private var clipInPointToken: Int = 0
    @State private var clipOutPointToken: Int = 0
    @State private var showVideoDownloadModal: Bool = false
    @State private var isReleasingLocalVideo: Bool = false
    @State private var visualComparePair: VisualComparePair? = nil

    private struct VisualComparePair: Equatable {
        let groupKey: UUID
        let baseID: UUID
        let targetID: UUID
    }

    private var activeVersionSiblings: [AssetRecord] {
        guard !asset.isTrashed else { return [] }
        return library.versionStackSiblings(for: asset.id)
    }

    private var activeVersionGroupKey: UUID {
        asset.richMetadata?.versionStack?.groupID ?? asset.id
    }

    private var supportsVisualVersionCompare: Bool {
        asset.mediaKind != .document && activeVersionSiblings.count >= 2
    }

    private var isVisualComparing: Bool {
        supportsVisualVersionCompare && visualComparePair?.groupKey == activeVersionGroupKey
    }

    private var activeVersionNumber: Int {
        if let n = asset.richMetadata?.versionStack?.versionNumber, n >= 1 {
            return n
        }
        if let idx = activeVersionSiblings.firstIndex(where: { $0.id == asset.id }) {
            return idx + 1
        }
        return 1
    }

    private func toggleVisualVersionCompare() {
        guard supportsVisualVersionCompare else { return }
        if isVisualComparing {
            visualComparePair = nil
            return
        }
        let siblings = activeVersionSiblings
        let primary = library.primaryVersionAsset(for: asset.id) ?? siblings.last ?? asset
        let baseID: UUID
        let targetID: UUID
        if asset.id != primary.id {
            baseID = primary.id
            targetID = asset.id
        } else {
            baseID = siblings[siblings.count - 2].id
            targetID = siblings[siblings.count - 1].id
        }
        visualComparePair = VisualComparePair(
            groupKey: activeVersionGroupKey,
            baseID: baseID,
            targetID: targetID
        )
    }

    private func consumeVisualDiffRequestIfNeeded() {
        guard let req = coordinator.quickLookDiffRequest, asset.mediaKind != .document else { return }
        let siblings = activeVersionSiblings
        guard siblings.count >= 2 else {
            coordinator.quickLookDiffRequest = nil
            return
        }
        let baseID = req.baseAssetID.flatMap { id in siblings.contains(where: { $0.id == id }) ? id : nil }
            ?? siblings[siblings.count - 2].id
        let targetID = req.targetAssetID.flatMap { id in siblings.contains(where: { $0.id == id }) ? id : nil }
            ?? siblings[siblings.count - 1].id
        visualComparePair = VisualComparePair(
            groupKey: activeVersionGroupKey,
            baseID: baseID,
            targetID: targetID
        )
        coordinator.quickLookDiffRequest = nil
    }

    private var activeAccent: Color {
        CharkleTheme.accent(for: colorScheme, source: accentSource)
    }

    private var hasExplicitQuickLookModePref: Bool {
        let format = QuickLookFormatKey.classify(asset)
        return coordinator.quickLookPreferences.rule(for: format) != .global
            || coordinator.quickLookPreferences.globalMode == .cinema
    }

    private func swapPlaybackLease(for asset: AssetRecord) async {
        if let previous = playbackLeaseToken {
            playbackLeaseToken = nil
            await library.endPlaybackLease(previous)
        }
        guard asset.mediaKind == .video || asset.mediaKind == .audio || asset.mediaKind == .webBookmark else { return }
        let token = await library.beginPlaybackLease(for: asset.id)
        // The item may have changed or Quick Look closed while acquiring; never strand a lease.
        guard !Task.isCancelled, coordinator.quickLookAssetID == asset.id else {
            await library.endPlaybackLease(token)
            return
        }
        playbackLeaseToken = token
    }

    private var ruleDefaultShowsInspector: Bool {
        coordinator.resolvedQuickLookMode(for: asset) == .fillLeft
    }

    private var showsInspectorPane: Bool {
        if let override = quickLookInspectorOverride {
            return override
        }
        if hasExplicitQuickLookModePref {
            return ruleDefaultShowsInspector
        }
        return coordinator.isInspectorVisible
    }

    private var isCinemaMode: Bool {
        !showsInspectorPane
    }

    private func toggleQuickLookHideBar() {
        withAnimation(CharkleMotion.accessible(CharkleMotion.drawerEase, reduced: reduceMotion)) {
            let nextShowInspector = !showsInspectorPane
            if hasExplicitQuickLookModePref {
                quickLookInspectorOverride = nextShowInspector
                quickLookOverrideBaseline = ruleDefaultShowsInspector
            } else {
                quickLookInspectorOverride = nil
                quickLookOverrideBaseline = nil
                coordinator.isInspectorVisible = nextShowInspector
            }
            if nextShowInspector {
                isCinemaControlsCollapsed = false
            }
        }
    }

    private var hasStreamableWebVideo: Bool {
        guard asset.mediaKind == .webBookmark else { return false }
        if let webMeta = asset.richMetadata?.webPage,
           webMeta.hasVideo || webMeta.attachments.contains(where: { $0.kind == .video }) {
            return true
        }
        if let externalURL = asset.externalWebURL, VideoPlatformResolver.embedPlayer(for: externalURL) != nil {
            return true
        }
        return false
    }

    private var isBoundBookmarkLocalVideo: Bool {
        asset.mediaKind == .webBookmark && asset.hasLocalVideoOriginal && originalURL != nil
    }

    private var isVideoBookmarkEligibleForDownload: Bool {
        guard asset.mediaKind == .webBookmark && !isBoundBookmarkLocalVideo else { return false }
        if asset.richMetadata?.socialPost?.isZeroDownloadVideoBookmark == true {
            return true
        }
        return hasStreamableWebVideo
    }

    private var supportsVideoClipStudio: Bool {
        asset.mediaKind == .video
            || isBoundBookmarkLocalVideo
            || (asset.richMetadata?.socialPost?.isZeroDownloadVideoBookmark == true)
            || hasStreamableWebVideo
    }

    private var effectiveInspectorWidth: CGFloat {
        AppCoordinatorStore.clampedInspectorWidth(
            liveDraggedInspectorWidth ?? coordinator.inspectorWidth,
            windowWidth: overlayWidth,
            sidebarOccupiedWidth: 0
        )
    }

    private var supportsVisualTransform: Bool {
        !isVisualComparing
            && !asset.isGitHubRepo && !asset.isSocialPost
            && (asset.mediaKind == .image || asset.mediaKind == .designFile || asset.mediaKind == .animatedImage)
    }

    private var isTallStripImage: Bool {
        guard !asset.isGitHubRepo && !asset.isSocialPost,
              asset.mediaKind == .image || asset.mediaKind == .designFile,
              asset.pixelWidth > 0, asset.pixelHeight >= 1600 else {
            return false
        }
        return Double(asset.pixelHeight) / Double(asset.pixelWidth) >= 2.2
    }

    private var maxZoomLimit: CGFloat {
        let longest = max(asset.pixelWidth, asset.pixelHeight)
        return max(6.0, min(16.0, CGFloat(longest) / 550.0))
    }

    private var displayRotationDegrees: Int {
        let raw = Int(rotationDegrees.rounded()) % 360
        return raw < 0 ? raw + 360 : raw
    }

    private var hasActiveVisualTransform: Bool {
        displayRotationDegrees != 0 || flipHorizontal || flipVertical
    }

    /// Ensures a landscape/portrait image rotated ±90° scales smoothly to stay within the stage bounds.
    private var quarterTurnFitScale: CGFloat {
        guard displayRotationDegrees == 90 || displayRotationDegrees == 270 else { return 1.0 }
        let availW = max(120, stageViewportSize.width)
        let availH = max(120, stageViewportSize.height)
        let naturalRatio: CGFloat = {
            if let img = highResImage ?? library.thumbnailLoader.cachedImage(for: asset.id, tier: .grid520),
               img.size.height > 0 {
                return img.size.width / img.size.height
            }
            return CGFloat(max(0.2, asset.aspectRatio))
        }()
        // Unrotated fitted size inside (availW, availH)
        let fittedW: CGFloat
        let fittedH: CGFloat
        if availW / availH > naturalRatio {
            fittedH = availH
            fittedW = fittedH * naturalRatio
        } else {
            fittedW = availW
            fittedH = fittedW / naturalRatio
        }
        // After 90° rotation, bounding box becomes (fittedH, fittedW)
        let scale = min(availW / max(1, fittedH), availH / max(1, fittedW))
        return max(0.25, min(1.0, scale))
    }

    public init(
        asset: AssetRecord,
        library: LibraryStore,
        moodboards: MoodboardStore,
        coordinator: AppCoordinatorStore,
        syncAndAI: SyncAndAIStore? = nil,
        heroNamespace: Namespace.ID,
        onClose: @escaping () -> Void,
        onStep: @escaping (Int) -> Void,
        onCopyHex: @escaping (String) -> Void = { _ in },
        onFilterByColor: @escaping (String) -> Void = { _ in }
    ) {
        self.asset = asset
        self.library = library
        self.moodboards = moodboards
        self.coordinator = coordinator
        self.syncAndAI = syncAndAI
        self.heroNamespace = heroNamespace
        self.onClose = onClose
        self.onStep = onStep
        self.onCopyHex = onCopyHex
        self.onFilterByColor = onFilterByColor
        _connectedSourceRect = State(
            initialValue: MasonryCardGeometryRegistry.shared.visibleCardRectInWindow(for: asset.id)
        )
        _showClipStudio = State(initialValue: !asset.videoClipAnnotations.isEmpty)
    }

    private var quickLookInspectorResizeDivider: some View {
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
                    let raw = inspectorDragStartWidth - deltaX
                    liveDraggedInspectorWidth = AppCoordinatorStore.clampedInspectorWidth(
                        raw,
                        windowWidth: overlayWidth,
                        sidebarOccupiedWidth: 0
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
                    let target = AppCoordinatorStore.clampedInspectorWidth(
                        AppCoordinatorStore.defaultInspectorWidth,
                        windowWidth: overlayWidth,
                        sidebarOccupiedWidth: 0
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

    private var activeConnectedRect: CGRect? {
        isDismissing ? dismissTargetRect : connectedSourceRect
    }

    private func estimatedFittedStageSize() -> CGSize {
        let availW = max(160, stageViewportSize.width - (coordinator.isInspectorVisible ? 56 : 96))
        let availH = max(160, stageViewportSize.height)
        if isVisualComparing {
            return CGSize(width: min(1160, availW), height: min(740, availH))
        }
        if asset.mediaKind == .document && !asset.fileName.lowercased().hasSuffix(".swatch") {
            return CGSize(width: min(1020, availW), height: min(740, availH))
        }
        if asset.isGitHubRepo || asset.isSocialPost {
            return CGSize(width: min(740, availW), height: min(640, availH))
        }
        let ratio = CGFloat(max(0.25, min(4.0, asset.aspectRatio)))
        if availW / availH > ratio {
            return CGSize(width: availH * ratio, height: availH)
        } else {
            return CGSize(width: availW, height: availW / ratio)
        }
    }

    private func resolvedStageCenter() -> CGPoint {
        if stageCenterInWindow.x > 40, stageCenterInWindow.y > 40 {
            return stageCenterInWindow
        }
        if let bounds = NSApp.keyWindow?.contentView?.bounds, bounds.width > 0, bounds.height > 0 {
            let stageWidth = max(200, bounds.width - (coordinator.isInspectorVisible ? (effectiveInspectorWidth + 1) : 0))
            return CGPoint(x: stageWidth * 0.5, y: bounds.height * 0.5)
        }
        return CGPoint(x: stageViewportSize.width * 0.5, y: stageViewportSize.height * 0.5)
    }

    private var collapsedStageScale: CGFloat {
        guard !reduceMotion else { return 1.0 }
        guard let rect = activeConnectedRect, rect.width > 24, rect.height > 24 else {
            return 0.94
        }
        let fitted = estimatedFittedStageSize()
        let rawScale = min(rect.width / max(1, fitted.width), rect.height / max(1, fitted.height))
        return max(0.36, min(0.94, rawScale))
    }

    private var collapsedStageOffset: CGSize {
        guard !reduceMotion, let rect = activeConnectedRect, rect.width > 24, rect.height > 24 else {
            return .zero
        }
        let center = resolvedStageCenter()
        return CGSize(
            width: rect.midX - center.x,
            height: rect.midY - center.y
        )
    }

    private func performDismiss() {
        guard !isDismissing else { return }
        isDismissing = true
        dismissTask?.cancel()

        if reduceMotion {
            onClose()
            return
        }

        let canFlyBack = zoomScale <= 1.05 && !hasActiveVisualTransform && !isLongStripScrollMode
        dismissTargetRect = canFlyBack
            ? MasonryCardGeometryRegistry.shared.visibleCardRectInWindow(for: asset.id)
            : nil

        withAnimation(CharkleMotion.exitSm) {
            stageAppeared = false
            showSecondaryControls = false
            backdropVisible = false
        }

        dismissTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(125))
            guard !Task.isCancelled else { return }
            onClose()
        }
    }

    public var body: some View {
        HStack(spacing: 0) {
            ZStack {
                // Soft blurred neutral ambient backdrop (zero visual color distortion)
                ZStack {
                    if isCinemaMode {
                        Color.black.opacity(0.90)
                    } else {
                        (colorScheme == .dark ? Color.black.opacity(0.76) : Color(charkleHex: "#151619").opacity(0.68))
                    }
                    CharkleTheme.ambientTint(from: asset.dominantColors.first?.hex, scheme: .dark)
                }
                .opacity(backdropVisible ? 1.0 : 0.0)
                .ignoresSafeArea()
                .onTapGesture { performDismiss() }

                // Hero Media Stage
                VStack(spacing: 0) {
                    // Top minimal title bar (clears macOS window traffic lights on the leading edge
                    // and aligns vertically with Quick Look's right-hand Inspector header)
                    if !(isCinemaMode && isCinemaControlsCollapsed) {
                        HStack(spacing: 10) {
                            Text(asset.title)
                                .font(CharkleTheme.text(.body, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.94))
                                .lineLimit(1)
                                .truncationMode(.middle)

                            if activeVersionSiblings.count >= 2 {
                                Text("v\(activeVersionNumber)/\(activeVersionSiblings.count)")
                                    .font(CharkleTheme.text(.caption, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(CharkleTheme.accent(for: .dark, source: accentSource))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(
                                        CharkleTheme.accent(for: .dark, source: accentSource).opacity(0.18),
                                        in: Capsule(style: .continuous)
                                    )
                                    .fixedSize()
                            }

                            HStack(spacing: 8) {
                                if asset.pixelWidth > 0 && asset.pixelHeight > 0 {
                                    Text("\(asset.pixelWidth) × \(asset.pixelHeight)")
                                        .monospacedDigit()
                                }
                                Text(asset.mediaKind.localizedLabel)
                            }
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .foregroundStyle(.white.opacity(0.62))
                            .fixedSize(horizontal: true, vertical: false)

                            Spacer(minLength: 12)

                            if supportsVisualVersionCompare {
                                Button(action: toggleVisualVersionCompare) {
                                    HStack(spacing: 5) {
                                        Image(systemName: isVisualComparing ? "arrow.left" : "arrow.left.arrow.right")
                                            .font(.system(size: 11, weight: .semibold))
                                        Text(isVisualComparing ? "返回单图" : "对比差异")
                                            .font(CharkleTheme.text(.caption, weight: .semibold))
                                    }
                                    .foregroundStyle(
                                        isVisualComparing
                                            ? CharkleTheme.accent(for: .dark, source: accentSource)
                                            : .white.opacity(0.90)
                                    )
                                    .padding(.horizontal, 10)
                                    .frame(height: 28)
                                    .charkleLiquidGlass(.darkNotch, in: Capsule(style: .continuous), interactive: true)
                                }
                                .buttonStyle(CharkleTactileButtonStyle())
                                .fixedSize()
                                .accessibilityLabel(isVisualComparing ? "退出视觉版本对比" : "并排或卷帘对比历史版本")
                                .charkleTooltip(
                                    isVisualComparing ? "返回单图预览" : "并排 / 卷帘对比历史版本",
                                    group: "quicklook-top",
                                    edge: .bottom
                                )
                            }

                            if isCinemaMode {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(CharkleTheme.accent(for: .dark, source: accentSource))
                                        .frame(width: 6, height: 6)
                                    Text("影院模式")
                                        .font(CharkleTheme.text(.caption, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.90))
                                }
                                .padding(.horizontal, 9)
                                .frame(height: 28)
                                .charkleLiquidGlass(.darkNotch, in: Capsule(style: .continuous))

                                Button {
                                    withAnimation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion)) {
                                        isCinemaControlsCollapsed = true
                                    }
                                } label: {
                                    Image(systemName: "eye.slash")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.84))
                                        .frame(width: 28, height: 28)
                                        .charkleLiquidGlass(.darkNotch, in: Circle(), interactive: true)
                                }
                                .buttonStyle(CharkleTactileButtonStyle())
                                .accessibilityLabel("收起影院控制栏")
                                .charkleTooltip("收起控制栏", group: "quicklook-top", edge: .bottom)
                            }

                            Button(action: toggleQuickLookHideBar) {
                                Image(systemName: "sidebar.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(
                                        showsInspectorPane
                                            ? CharkleTheme.accent(for: .dark, source: accentSource)
                                            : .white.opacity(0.86)
                                    )
                                    .frame(width: 28, height: 28)
                                    .charkleLiquidGlass(.darkNotch, in: Circle(), interactive: true)
                            }
                            .buttonStyle(CharkleTactileButtonStyle())
                            .accessibilityLabel(showsInspectorPane ? "隐藏详情栏并进入影院模式" : "展开详情栏，左侧放大预览")
                            .charkleTooltip(
                                showsInspectorPane ? "隐藏详情栏并进入影院模式" : "展开详情栏，左侧放大预览",
                                shortcut: "⌥⌘I / C",
                                group: "quicklook-top",
                                edge: .bottom
                            )

                            Button(action: performDismiss) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.86))
                                    .frame(width: 28, height: 28)
                                    .charkleLiquidGlass(.darkNotch, in: Circle(), interactive: true)
                            }
                            .buttonStyle(CharkleTactileButtonStyle())
                            .accessibilityLabel("关闭")
                            .charkleTooltip("关闭", shortcut: "Space", group: "quicklook-top", edge: .bottom)
                        }
                        .padding(.leading, 88)
                        .padding(.trailing, 20)
                        .padding(.top, 10)
                        .frame(minHeight: 44)
                        .background {
                            CharkleWindowDragArea()
                        }
                        .opacity(showSecondaryControls ? 1 : 0)
                        .zIndex(10)
                    } else {
                        // Minimal cinema reveal strip when controls are collapsed
                        HStack {
                            Spacer()
                            Button {
                                withAnimation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion)) {
                                    isCinemaControlsCollapsed = false
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 10, weight: .bold))
                                    Text("显示控制栏")
                                        .font(CharkleTheme.text(.caption, weight: .medium))
                                }
                                .foregroundStyle(.white.opacity(0.82))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .charkleLiquidGlass(.darkNotch, in: Capsule(style: .continuous), interactive: true)
                            }
                            .buttonStyle(CharkleTactileButtonStyle())
                        }
                        .padding(.leading, 88)
                        .padding(.trailing, 20)
                        .padding(.top, 10)
                        .frame(minHeight: 36)
                        .background {
                            CharkleWindowDragArea()
                        }
                        .zIndex(10)
                    }

                    Spacer(minLength: 12)

                    // Center Media Surface (connected physical spring entrance + fast ease-out exit)
                    mediaStage
                        .scaleEffect(stageAppeared ? 1.0 : collapsedStageScale)
                        .offset(stageAppeared ? .zero : collapsedStageOffset)
                        .opacity(stageAppeared ? 1.0 : 0.0)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            Color.clear
                                .onGeometryChange(for: CGRect.self) { proxy in
                                    let f = proxy.frame(in: .global)
                                    return CGRect(
                                        x: floor(f.origin.x),
                                        y: floor(f.origin.y),
                                        width: floor(max(0, f.size.width)),
                                        height: floor(max(0, f.size.height))
                                    )
                                } action: { _, newFrame in
                                    if newFrame.width > 80, newFrame.height > 80 {
                                        if abs(newFrame.width - stageViewportSize.width) >= 2
                                            || abs(newFrame.height - stageViewportSize.height) >= 2 {
                                            stageViewportSize = newFrame.size
                                        }
                                        let newCenter = CGPoint(x: newFrame.midX, y: newFrame.midY)
                                        if abs(newCenter.x - stageCenterInWindow.x) >= 2
                                            || abs(newCenter.y - stageCenterInWindow.y) >= 2 {
                                            stageCenterInWindow = newCenter
                                        }
                                    }
                                }
                        }
                        .overlay {
                            StageInteractiveBridge(
                                isWheelZoomEnabled: supportsVisualTransform && !isLongStripScrollMode && !confirmPermanentDelete,
                                onWheelZoom: { factor in
                                    let next = max(0.5, min(maxZoomLimit, zoomScale * factor))
                                    zoomScale = next
                                    if next <= 1.01 {
                                        panOffset = .zero
                                        panStartOffset = .zero
                                    }
                                },
                                onKeyDown: { event in
                                    handleQuickLookKeyDown(event)
                                }
                            )
                            .allowsHitTesting(false)
                        }
                        .padding(.horizontal, isCinemaMode ? 18 : (showsInspectorPane ? 24 : 44))

                    Spacer(minLength: isCinemaMode ? 6 : 12)

                    if supportsVideoClipStudio && showClipStudio && !(isCinemaMode && isCinemaControlsCollapsed) {
                        VideoClipAnnotationPanel(
                            asset: asset,
                            library: library,
                            coordinator: coordinator,
                            bridge: localVideoCaptureBridge,
                            isComposerExpanded: $isClipComposerExpanded,
                            inPointTriggerToken: clipInPointToken,
                            outPointTriggerToken: clipOutPointToken
                        )
                        .frame(maxWidth: isCinemaMode ? 1160 : 980)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 8)
                        .opacity(showSecondaryControls ? 1 : 0)
                        .zIndex(10)
                    }

                    // Floating Liquid Glass Bottom HUD Controls
                    if !(isCinemaMode && isCinemaControlsCollapsed) {
                        floatingBottomHUD
                            .padding(.bottom, isCinemaMode ? 14 : 22)
                            .opacity(showSecondaryControls ? 1 : 0)
                            .scaleEffect(showSecondaryControls ? 1.0 : (reduceMotion ? 1.0 : 0.96), anchor: .bottom)
                            .zIndex(10)
                    }
                }

                // Left / Right gallery stepping chevrons
                if coordinator.quickLookPlaylist.count > 1 && showSecondaryControls && !(isCinemaMode && isCinemaControlsCollapsed) {
                    HStack {
                        stepChevronButton(systemName: "chevron.left", delta: -1)
                        Spacer()
                        stepChevronButton(systemName: "chevron.right", delta: 1)
                    }
                    .padding(.horizontal, 18)
                    .transition(.opacity)
                    .zIndex(10)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .top)
            .clipped()
            .contentShape(Rectangle())
            .zIndex(0)
            .layoutPriority(0)

            if showsInspectorPane {
                quickLookInspectorResizeDivider
                    .ignoresSafeArea(.container, edges: .top)
                    .zIndex(20)
                    .layoutPriority(1)
            }

            // Full-Height Resizable Inspector (1:1 parity in width, top alignment, cards, editing, and Similar tab with main window InspectorView)
            InspectorView(
                coordinator: coordinator,
                library: library,
                moodboards: moodboards,
                pinnedAsset: asset,
                isQuickLookHosted: true,
                isActive: showsInspectorPane,
                panelWidth: effectiveInspectorWidth,
                onCopyHex: onCopyHex,
                onFilterByColor: { hex in
                    onClose()
                    onFilterByColor(hex)
                },
                onOpenQuickLook: { target in
                    library.selectedAssetIDs = [target.id]
                    let playlist = coordinator.quickLookPlaylist.contains(target.id)
                        ? coordinator.quickLookPlaylist
                        : coordinator.quickLookPlaylist + [target.id]
                    coordinator.openQuickLook(assetID: target.id, playlist: playlist)
                },
                onRequestCloseQuickLook: performDismiss,
                onExtractSubjectCutout: extractSubjectCutout
            )
            .frame(width: effectiveInspectorWidth)
            .frame(maxHeight: .infinity)
            .opacity(showsInspectorPane ? 1 : 0)
            .frame(width: showsInspectorPane ? effectiveInspectorWidth : 0, alignment: .leading)
            .ignoresSafeArea(.container, edges: .top)
            .clipped()
            .contentShape(Rectangle())
            .allowsHitTesting(showsInspectorPane)
            .disabled(!showsInspectorPane)
            .accessibilityHidden(!showsInspectorPane)
            .zIndex(10)
            .layoutPriority(1)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            floor(max(640, proxy.size.width))
        } action: { _, newWidth in
            if abs(newWidth - overlayWidth) >= 2 {
                overlayWidth = newWidth
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .animation(CharkleMotion.accessible(CharkleMotion.drawerEase, reduced: reduceMotion), value: showsInspectorPane)
        .sheet(isPresented: $showVideoDownloadModal) {
            if let syncAndAI {
                VideoDownloadModal(
                    asset: asset,
                    library: library,
                    syncAndAI: syncAndAI,
                    coordinator: coordinator
                ) { updated in
                    Task {
                        originalURL = await library.resolveOriginalURL(for: updated.id)
                    }
                }
            }
        }
        .onChange(of: coordinator.quickLookSeekRequest) { _, req in
            guard let req, req.assetID == asset.id else { return }
            localVideoCaptureBridge.seek(to: req.seconds, autoPlay: req.autoPlay)
            coordinator.quickLookSeekRequest = nil
        }
        .onChange(of: coordinator.quickLookDiffRequest) { _, _ in
            consumeVisualDiffRequestIfNeeded()
        }
        .task(id: "\(asset.id.uuidString)|\(asset.contentHash)") {
            let assetID = asset.id
            let switchedAsset = previewAssetID != assetID
            let isRichWebCard = asset.isGitHubRepo || asset.isSocialPost
            let wantsOriginalRaster = !isRichWebCard && (asset.mediaKind == .image || asset.mediaKind == .designFile)

            if switchedAsset {
                await swapPlaybackLease(for: asset)
                guard !Task.isCancelled else { return }
                previewAssetID = assetID
                preparePreviewForAssetSwitch()
            }

            if wantsOriginalRaster {
                highResImage = library.thumbnailLoader.cachedOriginalImage(for: assetID)
                    ?? library.thumbnailLoader.cachedImage(for: assetID, tier: .preview1400)
                    ?? library.thumbnailLoader.cachedImage(for: assetID, tier: .grid520)
                    ?? highResImage
                isLoadingOriginalImage = (library.thumbnailLoader.cachedOriginalImage(for: assetID) == nil)
            } else {
                isLoadingOriginalImage = false
            }

            let resolvedURL = await library.resolveOriginalURL(for: assetID)
            guard !Task.isCancelled else { return }
            originalURL = resolvedURL

            if wantsOriginalRaster {
                if let resolvedURL,
                   let originalImg = await library.thumbnailLoader.loadOriginalImage(for: assetID, url: resolvedURL) {
                    guard !Task.isCancelled else { return }
                    highResImage = originalImg
                    isLoadingOriginalImage = false
                } else if let fallbackPreview = await library.thumbnailLoader.loadImage(for: assetID, tier: .preview1400) {
                    guard !Task.isCancelled else { return }
                    highResImage = fallbackPreview
                    isLoadingOriginalImage = false
                } else {
                    isLoadingOriginalImage = false
                }
            } else if !isRichWebCard && asset.mediaKind != .video && asset.mediaKind != .audio && asset.mediaKind != .model3D {
                if let previewImg = await library.thumbnailLoader.loadImage(for: assetID, tier: .preview1400) {
                    guard !Task.isCancelled else { return }
                    highResImage = previewImg
                }
            }

            // Defer non-critical background bookkeeping so opening animations never contend with DB/vector work.
            guard switchedAsset else { return }
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            library.markAssetOpened(assetID)
            library.refreshInspectorContext(for: assetID)
        }
        .onAppear {
            // Prevent newly mounted Inspector TextFields from stealing firstResponder and blocking Spacebar dismiss.
            if let keyWindow = NSApp.keyWindow, isEditingText(in: keyWindow) {
                keyWindow.makeFirstResponder(nil)
            }
            if connectedSourceRect == nil {
                connectedSourceRect = MasonryCardGeometryRegistry.shared.visibleCardRectInWindow(for: asset.id)
            }
            withAnimation(CharkleMotion.accessible(CharkleMotion.enterSm, reduced: reduceMotion)) {
                backdropVisible = true
            }
            withAnimation(CharkleMotion.accessible(CharkleMotion.gestureSpring, reduced: reduceMotion)) {
                stageAppeared = true
            }
            if reduceMotion {
                showSecondaryControls = true
            } else {
                withAnimation(CharkleMotion.enterSm.delay(0.05)) {
                    showSecondaryControls = true
                }
            }
        }
        .onChange(of: coordinator.quickLookDismissRequestToken) { _, _ in
            guard coordinator.quickLookAssetID != nil else { return }
            if confirmPermanentDelete {
                confirmPermanentDelete = false
                return
            }
            performDismiss()
        }
        .onDisappear {
            dismissTask?.cancel()
            dismissTask = nil
            highResImage = nil
            previewAssetID = nil
            originalURL = nil
            isLoadingOriginalImage = false
            visualComparePair = nil
            if let token = playbackLeaseToken {
                playbackLeaseToken = nil
                Task { await library.endPlaybackLease(token) }
            }
        }
    }

    // MARK: - Rich Multi-Format Media Stage

    @ViewBuilder
    private var mediaStage: some View {
        if isVisualComparing, let pair = visualComparePair {
            QuickLookVisualVersionCompareView(
                siblings: activeVersionSiblings,
                initialBaseID: pair.baseID,
                initialTargetID: pair.targetID,
                library: library,
                onExitCompare: {
                    visualComparePair = nil
                }
            )
            .id(activeVersionGroupKey)
        } else if isBoundBookmarkLocalVideo, let url = originalURL {
            QuickLookVideoPlayerView(
                url: url,
                autoPlay: coordinator.autoPlayVideo,
                captureBridge: localVideoCaptureBridge
            )
            .id("\(asset.id.uuidString):bound:\(url.path)")
            .frame(maxWidth: isCinemaMode ? .infinity : 1120, maxHeight: isCinemaMode ? .infinity : 680)
            .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous))
            .shadow(color: .black.opacity(0.45), radius: 28, y: 12)
        } else if let repo = asset.richMetadata?.githubRepo {
            QuickLookGitHubRepoCard(asset: asset, repo: repo) {
                Task {
                    if await library.refreshRichAsset(asset.id) != nil {
                        coordinator.showToast("已刷新 GitHub 仓库信息与 README", icon: "arrow.clockwise")
                    }
                }
            }
            .id(asset.id)
        } else if let post = asset.richMetadata?.socialPost {
            QuickLookSocialPostCard(
                asset: asset,
                post: post,
                originalURL: originalURL,
                onExtractMedia: { attachment, idx in
                    Task {
                        if let extracted = await library.extractMediaFromSocialPost(
                            postAsset: asset,
                            attachment: attachment,
                            index: idx
                        ) {
                            coordinator.showToast("已提取「\(extracted.title)」并保留推文来源", icon: "photo.badge.plus")
                        } else if let err = library.lastError {
                            coordinator.showToast(err, icon: "exclamationmark.triangle", tone: .warning)
                        }
                    }
                },
                onExtractAllMedia: {
                    Task {
                        let extracted = await library.extractAllMediaFromSocialPost(postAsset: asset)
                        if !extracted.isEmpty {
                            coordinator.showToast("已提取 \(extracted.count) 项推文媒体为独立素材", icon: "square.and.arrow.down.on.square")
                        } else if let err = library.lastError {
                            coordinator.showToast(err, icon: "exclamationmark.triangle", tone: .warning)
                        }
                    }
                },
                onRetryFetch: {
                    Task {
                        if await library.refreshRichAsset(asset.id) != nil {
                            coordinator.showToast("已重新获取推文媒体", icon: "arrow.clockwise")
                        }
                    }
                },
                onSetCoverFrame: { jpegData, timestampSeconds in
                    await applyCapturedCoverFrame(jpegData: jpegData, timestampSeconds: timestampSeconds)
                },
                onCaptureCoverFailed: {
                    coordinator.showToast("视频尚未就绪，请稍后再截取封面", icon: "exclamationmark.triangle", tone: .warning)
                },
                onOpenDownloadModal: (syncAndAI != nil && post.isZeroDownloadVideoBookmark) ? {
                    showVideoDownloadModal = true
                } : nil,
                fallbackCoverImage: highResImage
                    ?? library.thumbnailLoader.cachedImage(for: asset.id, tier: .preview1400)
                    ?? library.thumbnailLoader.cachedImage(for: asset.id, tier: .grid520),
                autoPlayVideo: coordinator.autoPlayVideo,
                externalCaptureBridge: localVideoCaptureBridge
            )
            .id(asset.id)
        } else {
            switch asset.mediaKind {
            case .image, .designFile:
                zoomableImageStage
                    .contextMenu {
                        if let subjectCutoutMenu {
                            Menu {
                                subjectCutoutMenu.buttons(perform: extractSubjectCutout)
                            } label: {
                                Label(SubjectCutoutMenu.title, systemImage: SubjectCutoutMenu.symbol)
                            }
                        }
                    }
            case .animatedImage:
                if let url = originalURL {
                    interactiveTransformedSurface {
                        AnimatedGIFPlayerView(url: url)
                            .id(asset.id)
                            .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous))
                    }
                } else {
                    zoomableImageStage
                }
            case .video:
                if let url = originalURL {
                    QuickLookVideoPlayerView(
                        url: url,
                        autoPlay: coordinator.autoPlayVideo,
                        captureBridge: localVideoCaptureBridge
                    )
                        .id(asset.id)
                        .frame(maxWidth: isCinemaMode ? .infinity : 1120, maxHeight: isCinemaMode ? .infinity : 680)
                        .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous))
                        .shadow(color: .black.opacity(0.45), radius: 28, y: 12)
                } else {
                    zoomableImageStage
                }
            case .audio:
                QuickLookAudioStudioCard(asset: asset, fileURL: originalURL)
                    .id(asset.id)
                    .frame(maxWidth: 580)
            case .model3D:
                QuickLookModel3DViewer(asset: asset, originalURL: originalURL)
                    .id(asset.id)
            case .document:
                if asset.fileName.lowercased().hasSuffix(".swatch") {
                    ProceduralMediaFallbackCard(asset: asset)
                        .frame(width: 420, height: 420)
                        .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.dockOuter, style: .continuous))
                        .shadow(color: .black.opacity(0.40), radius: 28, y: 12)
                } else {
                    QuickLookDocumentStudioView(
                        asset: asset,
                        originalURL: originalURL,
                        library: library,
                        coordinator: coordinator
                    )
                    .id(asset.richMetadata?.versionStack?.groupID ?? asset.id)
                }
            case .webBookmark:
                webBookmarkDetailCard
            }
        }
    }

    private var subjectCutoutMenu: SubjectCutoutMenu? {
        SubjectCutoutMenu(targetIDs: [asset.id], copyFirst: true, resolveAsset: { _ in asset })
    }

    private func extractSubjectCutout(_ mode: SubjectCutoutMode) {
        coordinator.extractSubjectCutouts([asset.id], mode: mode, library: library, previewing: asset.id) {
            visualComparePair = nil
        }
    }

    @ViewBuilder
    private var zoomableImageStage: some View {
        let shape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
        let activeImage = highResImage ?? library.thumbnailLoader.cachedImage(for: asset.id, tier: .grid520)

        if isLongStripScrollMode && !hasActiveVisualTransform && zoomScale <= 1.01, let image = activeImage {
            let backingScale = NSScreen.main?.backingScaleFactor ?? 2.0
            let naturalWidthPt = CGFloat(max(asset.pixelWidth, Int(image.size.width))) / max(1.0, backingScale)
            let targetWidth = min(
                max(520, naturalWidthPt),
                max(360, stageViewportSize.width * 0.84),
                1040
            )
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: targetWidth)
                        .background {
                            if AlphaTransparencyStage.shouldUseAlphaBackdrop(for: asset, nsImage: image) {
                                CharkleAlphaBackdropView()
                            }
                        }
                        .clipShape(shape)
                        .overlay(
                            shape.strokeBorder(Color.white.opacity(0.10), lineWidth: CharkleTheme.hairlineWidth)
                        )
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .charkleCleanScrollbars(hidden: false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            interactiveTransformedSurface {
                ZStack {
                    if let image = activeImage {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .background {
                                if AlphaTransparencyStage.shouldUseAlphaBackdrop(for: asset, nsImage: image) {
                                    CharkleAlphaBackdropView()
                                }
                            }
                            .clipShape(shape)
                    } else {
                        ProceduralMediaFallbackCard(asset: asset)
                            .aspectRatio(max(0.65, min(1.85, asset.aspectRatio)), contentMode: .fit)
                            .frame(maxWidth: 720, maxHeight: 540)
                            .clipShape(shape)
                    }
                }
            }
        }
    }

    private func interactiveTransformedSurface<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .rotationEffect(.degrees(rotationDegrees))
            .scaleEffect(x: flipHorizontal ? -1 : 1, y: flipVertical ? -1 : 1)
            .scaleEffect(zoomScale * quarterTurnFitScale)
            .offset(panOffset)
            .shadow(color: .black.opacity(0.38), radius: 24, y: 10)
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
                        if zoomScale < 1.02 {
                            withAnimation(CharkleMotion.accessible(CharkleMotion.uiSpring, reduced: reduceMotion)) {
                                zoomScale = 1.0
                                panOffset = .zero
                                panStartOffset = .zero
                            }
                        }
                    }
            )
            .simultaneousGesture(
                DragGesture()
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

    private var webBookmarkDetailCard: some View {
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
                    playbackKey: "web:\(asset.id.uuidString):\(asset.sourceURL ?? "")",
                    coverURL: thumbURL,
                    fallbackCoverImage: highResImage
                        ?? library.thumbnailLoader.cachedImage(for: asset.id, tier: .preview1400)
                        ?? library.thumbnailLoader.cachedImage(for: asset.id, tier: .grid520),
                    durationText: formattedDur,
                    watchURL: externalURL,
                    openActionLabel: "在默认浏览器中打开",
                    autoPlay: coordinator.autoPlayVideo,
                    externalCaptureBridge: localVideoCaptureBridge,
                    onSetCoverFrame: { jpegData, timestampSeconds in
                        await applyCapturedCoverFrame(jpegData: jpegData, timestampSeconds: timestampSeconds)
                    },
                    onCaptureCoverFailed: {
                        coordinator.showToast("视频尚未就绪，请稍后再截取封面", icon: "exclamationmark.triangle", tone: .warning)
                    },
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
                        if let img = highResImage ?? library.thumbnailLoader.cachedImage(for: asset.id, tier: .grid520) {
                            Image(nsImage: img)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                        } else {
                            AssetThumbnailSurface(
                                asset: asset,
                                loader: library.thumbnailLoader,
                                tier: .preview1400,
                                cornerRadius: 0,
                                contentMode: .fit,
                                enableHoverPlayback: false
                            )
                        }
                    }
                    .frame(maxWidth: 780, maxHeight: 460)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let url = externalURL {
                            NSWorkspace.shared.open(url)
                        }
                    }

                    if let url = externalURL {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            Label("在浏览器中打开", systemImage: "safari")
                        }
                        .buttonStyle(.charkle(.accent, size: .sm))
                        .padding(16)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color(charkleHex: asset.dominantColors.first?.hex ?? "#5C6B73"))
                        .frame(width: 10, height: 10)
                    Text(webMeta?.siteName ?? asset.sourceDomain ?? "网页书签")
                        .font(CharkleTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if let author = webMeta?.authorName, !author.isEmpty {
                        Text(author)
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if hasStreamableVideo {
                        if syncAndAI != nil {
                            Button {
                                showVideoDownloadModal = true
                            } label: {
                                Label("下载到本地…", systemImage: "arrow.down.circle")
                            }
                            .buttonStyle(.charkle(.accent, size: .sm))
                        } else if let webMeta, !webMeta.attachments.isEmpty {
                            Button {
                                let target = asset
                                Task {
                                    let extracted = await library.extractAllMediaFromLinkAsset(target)
                                    if !extracted.isEmpty {
                                        coordinator.showToast("已保存到本地", icon: "film.stack")
                                    } else if let err = library.lastError {
                                        coordinator.showToast(err, icon: "exclamationmark.triangle", tone: .warning)
                                    }
                                }
                            } label: {
                                Label("保存到本地", systemImage: "film.stack")
                            }
                            .buttonStyle(.charkle(.accent, size: .sm))
                        }
                    }
                    if hasStreamableVideo, let url = externalURL {
                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            Label("在浏览器中打开", systemImage: "safari")
                        }
                        .buttonStyle(.charkle(.standard, size: .sm))
                    }
                }
                Text(asset.title)
                    .font(CharkleTheme.text(.title, weight: .semibold))
                if let summary = webMeta?.summary, !summary.isEmpty {
                    Text(summary)
                        .font(CharkleTheme.text(.body))
                        .foregroundStyle(.secondary)
                        .lineSpacing(4)
                        .lineLimit(4)
                        .textSelection(.enabled)
                } else if !asset.notes.isEmpty {
                    Text(asset.notes)
                        .font(CharkleTheme.text(.body))
                        .foregroundStyle(.secondary)
                        .lineSpacing(4)
                        .lineLimit(4)
                }
                if let urlStr = asset.sourceURL {
                    Text(urlStr)
                        .font(CharkleTheme.text(.caption, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
            .padding(22)
            .frame(maxWidth: 780, alignment: .leading)
            .background(CharkleTheme.surfaceElevated(for: colorScheme))
        }
        .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous))
        .shadow(color: .black.opacity(0.38), radius: 26, y: 12)
    }

    // MARK: - Floating Liquid Glass Bottom HUD

    private var floatingBottomHUD: some View {
        CharkleGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                if supportsVisualTransform {
                    if isTallStripImage {
                        Button {
                            withAnimation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion)) {
                                isLongStripScrollMode.toggle()
                                if isLongStripScrollMode {
                                    zoomScale = 1.0
                                    panOffset = .zero
                                    panStartOffset = .zero
                                    rotationDegrees = 0
                                    flipHorizontal = false
                                    flipVertical = false
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: isLongStripScrollMode ? "arrow.up.and.down.text.horizontal" : "rectangle.arrowtriangle.2.inward")
                                    .font(.system(size: 11, weight: .semibold))
                                Text(isLongStripScrollMode ? "长图滚动" : "适应窗口")
                                    .font(CharkleTheme.text(.caption, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                isLongStripScrollMode
                                    ? CharkleTheme.accent(for: .dark, source: accentSource).opacity(0.82)
                                    : Color.white.opacity(0.14),
                                in: Capsule(style: .continuous)
                            )
                        }
                        .buttonStyle(CharkleTactileButtonStyle())
                        .charkleTooltip("长图滚动 / 适应窗口", group: "quicklook-hud", edge: .top)

                        hudDivider
                    }

                    HStack(spacing: 4) {
                        hudIconButton("minus.magnifyingglass", help: "缩小", shortcut: "-") {
                            stepZoom(by: 0.8)
                        }
                        Text("\(Int((zoomScale * 100).rounded()))%")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.88))
                            .frame(minWidth: 42)
                        hudIconButton("plus.magnifyingglass", help: "放大", shortcut: "+") {
                            stepZoom(by: 1.25)
                        }
                        hudIconButton("1.magnifyingglass", help: "重置缩放", shortcut: "0") {
                            resetViewTransform()
                        }
                    }

                    hudDivider

                    HStack(spacing: 2) {
                        hudIconButton("rotate.left", help: "左旋 90°", shortcut: "⇧R") {
                            rotatePreview(by: -90)
                        }
                        hudIconButton("rotate.right", help: "右旋 90°", shortcut: "R") {
                            rotatePreview(by: 90)
                        }
                        hudIconButton(
                            "arrow.left.and.right.righttriangle.left.righttriangle.right",
                            help: "水平翻转",
                            shortcut: "⇧H",
                            isActive: flipHorizontal
                        ) {
                            toggleFlip(horizontal: true)
                        }
                        hudIconButton(
                            "arrow.up.and.down.righttriangle.up.righttriangle.down",
                            help: "上下翻转",
                            shortcut: "⇧V",
                            isActive: flipVertical
                        ) {
                            toggleFlip(horizontal: false)
                        }

                        if hasActiveVisualTransform {
                            Button {
                                resetViewTransform(resetZoom: false)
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
                                .background(
                                    CharkleTheme.accent(for: .dark, source: accentSource).opacity(0.78),
                                    in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                                )
                            }
                            .buttonStyle(CharkleTactileButtonStyle())
                            .charkleTooltip("还原变换", group: "quicklook-hud", edge: .top)
                            .transition(CharkleMotion.originTransition(anchor: .trailing, scale: 0.94, reduced: reduceMotion))
                        }
                    }
                    .animation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion), value: hasActiveVisualTransform)

                    hudDivider
                }

                if (asset.mediaKind == .video && !asset.isSocialPost) || isBoundBookmarkLocalVideo {
                    Button {
                        guard !isCapturingCoverFrame else { return }
                        isCapturingCoverFrame = true
                        Task { @MainActor in
                            defer { isCapturingCoverFrame = false }
                            if let captured = await localVideoCaptureBridge.captureCurrentFrame() {
                                await applyCapturedCoverFrame(
                                    jpegData: captured.jpegData,
                                    timestampSeconds: captured.timestampSeconds
                                )
                            } else {
                                coordinator.showToast("视频尚未就绪，请稍后再试", icon: "exclamationmark.triangle", tone: .warning)
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if isCapturingCoverFrame {
                                ProgressView().controlSize(.mini).tint(.white)
                            } else {
                                Image(systemName: "camera.viewfinder")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            Text("设当前帧为封面")
                                .font(CharkleTheme.text(.caption, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Color.white.opacity(0.14), in: Capsule(style: .continuous))
                    }
                    .buttonStyle(CharkleTactileButtonStyle())
                    .disabled(isCapturingCoverFrame)
                    .charkleTooltip("设当前帧为封面", group: "quicklook-hud", edge: .top)

                    hudDivider
                }

                if supportsVideoClipStudio {
                    let clipCount = asset.videoClipAnnotations.count
                    Button {
                        withAnimation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion)) {
                            showClipStudio.toggle()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "bookmark")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(clipCount > 0 ? "片段 \(clipCount)" : "片段标注")
                                .font(CharkleTheme.text(.caption, weight: .semibold))
                                .monospacedDigit()
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(
                            showClipStudio
                                ? CharkleTheme.accent(for: .dark, source: accentSource).opacity(0.76)
                                : Color.white.opacity(0.14),
                            in: Capsule(style: .continuous)
                        )
                    }
                    .buttonStyle(CharkleTactileButtonStyle())
                    .charkleTooltip("展开或收起视频片段标注面板", shortcut: "I / O", group: "quicklook-hud", edge: .top)

                    if isVideoBookmarkEligibleForDownload, syncAndAI != nil {
                        Button {
                            showVideoDownloadModal = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("下载到本地")
                                    .font(CharkleTheme.text(.caption, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(Color.white.opacity(0.14), in: Capsule(style: .continuous))
                        }
                        .buttonStyle(CharkleTactileButtonStyle())
                        .charkleTooltip("探测高清清晰度并原位绑定到当前书签", group: "quicklook-hud", edge: .top)
                    } else if isBoundBookmarkLocalVideo {
                        Button {
                            guard !isReleasingLocalVideo else { return }
                            isReleasingLocalVideo = true
                            let id = asset.id
                            Task {
                                defer { isReleasingLocalVideo = false }
                                if let report = await library.releaseBookmarkLocalVideos(assetIDs: [id], forcePinned: true),
                                   report.releasedCount > 0 {
                                    originalURL = await library.resolveOriginalURL(for: id)
                                    await syncAndAI?.refreshVideoManagementState()
                                    coordinator.showToast("已释放本地视频缓存并还原为在线书签", icon: "icloud")
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if isReleasingLocalVideo {
                                    ProgressView().controlSize(.mini).tint(.white)
                                } else {
                                    Image(systemName: "icloud.and.arrow.up")
                                        .font(.system(size: 11.5, weight: .semibold))
                                }
                                Text("释放本地缓存")
                                    .font(CharkleTheme.text(.caption, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(Color.white.opacity(0.14), in: Capsule(style: .continuous))
                        }
                        .buttonStyle(CharkleTactileButtonStyle())
                        .disabled(isReleasingLocalVideo)
                        .charkleTooltip("释放原位视频文件并保留标签、封面与片段标注", group: "quicklook-hud", edge: .top)
                    }

                    hudDivider
                }

                // Rating stars (matching InspectorView microOvershoot)
                HStack(spacing: 3) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            let target = asset.rating == star ? 0 : star
                            Task { await library.setRating(target, for: [asset.id]) }
                        } label: {
                            Image(systemName: star <= asset.rating ? "star.fill" : "star")
                                .font(.system(size: 12))
                                .foregroundStyle(star <= asset.rating ? Color(charkleHex: "#F2C14E") : .white.opacity(0.45))
                                .scaleEffect(star == asset.rating && !reduceMotion ? 1.08 : 1.0)
                                .animation(CharkleMotion.accessible(CharkleMotion.microOvershoot, reduced: reduceMotion), value: asset.rating)
                        }
                        .accessibilityLabel("\(star) 星")
                        .buttonStyle(CharkleTactileButtonStyle())
                    }
                }

                hudDivider

                if asset.isTrashed {
                    Button {
                        let id = asset.id
                        onClose()
                        Task {
                            await library.restoreAssets([id])
                            coordinator.showToast("已放回原处", icon: "arrow.uturn.backward")
                        }
                    } label: {
                        Label("放回原处", systemImage: "arrow.uturn.backward")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(CharkleTactileButtonStyle())

                    Button(role: .destructive) {
                        confirmPermanentDelete = true
                    } label: {
                        Label("彻底删除", systemImage: "trash.slash")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                            .foregroundStyle(Color(charkleHex: "#FF6B6B"))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(CharkleTactileButtonStyle())
                    .charklePopconfirm(
                        isPresented: $confirmPermanentDelete,
                        title: "彻底删除此素材？",
                        message: "彻底删除后将无法从废纸篓恢复。",
                        confirmTitle: "彻底删除",
                        arrowEdge: .top
                    ) {
                        let id = asset.id
                        Task {
                            let result = await library.permanentlyDeleteAssets([id])
                            if result?.deletedIDs.contains(id) == true {
                                onClose()
                            }
                            coordinator.showPermanentDeleteToast(for: result, fallbackError: library.lastError)
                        }
                    }
                } else {
                    hudIconButton(
                        asset.pinnedOffline ? "arrow.down.circle.fill" : "arrow.down.circle",
                        help: asset.pinnedOffline ? "取消保留本地" : "保留在本地"
                    ) {
                        let nextPinned = !asset.pinnedOffline
                        Task {
                            await library.togglePinOffline(ids: [asset.id], pinned: nextPinned)
                            coordinator.showToast(
                                nextPinned ? "已保留在本地" : "已取消保留本地",
                                icon: nextPinned ? "arrow.down.circle.fill" : "icloud"
                            )
                        }
                    }

                    Menu {
                        ForEach(moodboards.boards) { board in
                            Button(board.title) {
                                Task {
                                    guard await moodboards.addAssetsToSpecificBoard(boardID: board.id, assets: [asset]) else {
                                        coordinator.showToast("加入情绪板失败：\(moodboards.lastError ?? "请稍后重试")", icon: "exclamationmark.triangle", tone: .warning)
                                        return
                                    }
                                    coordinator.showToast("已加入「\(board.title)」", icon: "rectangle.3.group")
                                }
                            }
                        }
                        if moodboards.boards.isEmpty {
                            Button("新建情绪板…") {
                                library.selectedAssetIDs = [asset.id]
                                onClose()
                                coordinator.presentMoodboardGenerator(entry: .selection)
                            }
                        }
                    } label: {
                        Image(systemName: "rectangle.3.group")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 28, height: 28)
                            .contentShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous))
                    }
                    .menuStyle(.button)
                    .buttonStyle(CharkleMenuTriggerButtonStyle())
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("加入情绪板")
                    .charkleTooltip("加入情绪板", group: "quicklook-hud", edge: .top)

                    if let subjectCutoutMenu {
                        Menu {
                            subjectCutoutMenu.buttons(perform: extractSubjectCutout)
                        } label: {
                            Image(systemName: SubjectCutoutMenu.symbol)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 28, height: 28)
                        }
                        .menuStyle(.button)
                        .buttonStyle(CharkleMenuTriggerButtonStyle())
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel(SubjectCutoutMenu.title)
                        .charkleTooltip(SubjectCutoutMenu.title, group: "quicklook-hud", edge: .top)
                    }
                }

                if originalURL != nil {
                    hudIconButton("folder", help: "在访达中显示") {
                        Task { _ = await library.revealInFinder(assetID: asset.id) }
                    }
                    if !asset.isTrashed {
                        hudIconButton("doc.on.doc", help: "拷贝", shortcut: "⌘C") {
                            Task {
                                await library.copyAssetsWithFeedback([asset.id])
                            }
                        }
                    }
                    hudIconButton("arrow.up.forward.app", help: "默认应用打开") {
                        if let url = originalURL { NSWorkspace.shared.open(url) }
                    }
                } else if let urlStr = asset.sourceURL, let webURL = URL(string: urlStr) {
                    hudIconButton("safari", help: "打开来源网页") {
                        NSWorkspace.shared.open(webURL)
                    }
                }

                if !asset.isTrashed {
                    hudDivider

                    hudIconButton("trash", help: "移至废纸篓", shortcut: "⌫") {
                        trashCurrentQuickLookAsset()
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .charkleLiquidGlass(.darkNotch, in: Capsule(style: .continuous))
        }
    }

    private func trashCurrentQuickLookAsset() {
        guard !asset.isTrashed, !isDismissing else { return }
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
            onClose()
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

    private func stepZoom(by factor: CGFloat) {
        guard supportsVisualTransform else { return }
        isLongStripScrollMode = false
        withAnimation(CharkleMotion.accessible(CharkleMotion.uiSpring, reduced: reduceMotion)) {
            let next = max(0.5, min(maxZoomLimit, zoomScale * factor))
            zoomScale = next
            if next <= 1.01 {
                panOffset = .zero
                panStartOffset = .zero
            }
        }
    }

    private func rotatePreview(by screenDelta: Double) {
        guard supportsVisualTransform else { return }
        // Because screen-space flip wraps inner rotation: R(Δ) * S * R(θ) = S * R(θ + sx*sy*Δ)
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

    private func resetViewTransform(resetZoom: Bool = true) {
        withAnimation(CharkleMotion.accessible(CharkleMotion.uiSpring, reduced: reduceMotion)) {
            if resetZoom {
                zoomScale = 1.0
                panOffset = .zero
                panStartOffset = .zero
            }
            rotationDegrees = 0
            flipHorizontal = false
            flipVertical = false
        }
    }

    private func isEditingText(in window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        return responder is NSTextView || responder is NSTextField || responder is NSText
    }

    private func handleQuickLookKeyDown(_ event: NSEvent) -> NSEvent? {
        if isDismissing { return nil }
        if confirmPermanentDelete { return event }
        if event.window?.attachedSheet != nil || NSApp.modalWindow != nil { return event }

        // Explicitly ignore Caps Lock, NumPad, and Function flags so Space, Esc, and Arrow keys never fail.
        let primaryModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let isUnmodified = primaryModifiers.isEmpty
        let isShiftOnly = primaryModifiers == .shift

        // ⌘⌥I toggles the docked Inspector / Cinema Mode hide-bar seamlessly
        if primaryModifiers == [.command, .option],
           event.charactersIgnoringModifiers?.lowercased() == "i" {
            toggleQuickLookHideBar()
            return nil
        }

        // Respect active text editing inside Quick Look's docked InspectorView (title, tags, notes)
        if isEditingText(in: event.window) {
            if isUnmodified && event.keyCode == 53 { // Escape exits field focus first
                event.window?.makeFirstResponder(nil)
                return nil
            }
            return event
        }
        if let textInput = event.window?.firstResponder as? any NSTextInputClient,
           textInput.hasMarkedText() {
            return event
        }

        if (isUnmodified || primaryModifiers == [.command]) && (event.keyCode == 51 || event.keyCode == 117) {
            if event.isARepeat { return nil }
            if asset.isTrashed {
                confirmPermanentDelete = true
            } else {
                trashCurrentQuickLookAsset()
            }
            return nil
        }

        if isUnmodified {
            switch event.keyCode {
            case 53: // Escape -> exit visual compare first, otherwise close Quick Look
                if event.isARepeat { return nil }
                if isVisualComparing {
                    visualComparePair = nil
                    return nil
                }
                performDismiss()
                return nil
            case 49: // Space -> close Quick Look immediately
                if event.isARepeat { return nil }
                performDismiss()
                return nil
            case 123: // Left Arrow
                onStep(-1)
                return nil
            case 124: // Right Arrow
                onStep(1)
                return nil
            default:
                break
            }
        }

        if isUnmodified, let chars = event.charactersIgnoringModifiers?.lowercased() {
            if chars == "c" {
                toggleQuickLookHideBar()
                return nil
            }
            if supportsVideoClipStudio {
                if chars == "i" {
                    showClipStudio = true
                    clipInPointToken &+= 1
                    return nil
                }
                if chars == "o" {
                    showClipStudio = true
                    clipOutPointToken &+= 1
                    return nil
                }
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
                resetViewTransform()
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

    private func hudIconButton(
        _ systemName: String,
        help: String,
        shortcut: String? = nil,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isActive ? Color.white : .white.opacity(0.9))
                .frame(width: 28, height: 28)
                .background(
                    isActive ? CharkleTheme.accent(for: .dark, source: accentSource).opacity(0.82) : Color.clear,
                    in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                )
        }
        .buttonStyle(CharkleTactileButtonStyle())
        .accessibilityLabel(help)
        .charkleTooltip(help, shortcut: shortcut, group: "quicklook-hud", edge: .top)
    }

    private var hudDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.16))
            .frame(width: 1, height: 16)
    }

    private func preparePreviewForAssetSwitch() {
        if visualComparePair?.groupKey != activeVersionGroupKey {
            visualComparePair = nil
        }
        consumeVisualDiffRequestIfNeeded()

        // Keep a manual inspector choice across items only while the rule-resolved default stays the same.
        if quickLookInspectorOverride != nil,
           !hasExplicitQuickLookModePref || quickLookOverrideBaseline != ruleDefaultShowsInspector {
            quickLookInspectorOverride = nil
            quickLookOverrideBaseline = nil
        }
        isCinemaControlsCollapsed = false
        showClipStudio = !asset.videoClipAnnotations.isEmpty
        isClipComposerExpanded = false
        zoomScale = 1.0
        panOffset = .zero
        panStartOffset = .zero
        rotationDegrees = 0
        flipHorizontal = false
        flipVertical = false
        isLongStripScrollMode = isTallStripImage
        originalURL = nil
        highResImage = nil

        if let pendingSeek = coordinator.quickLookSeekRequest, pendingSeek.assetID == asset.id {
            localVideoCaptureBridge.seek(to: pendingSeek.seconds, autoPlay: pendingSeek.autoPlay)
            coordinator.quickLookSeekRequest = nil
        }
    }

    @MainActor
    private func applyCapturedCoverFrame(jpegData: Data, timestampSeconds: Double?) async {
        let targetAssetID = asset.id
        if await library.updateAssetCoverImage(assetID: targetAssetID, imageData: jpegData) != nil {
            if coordinator.quickLookAssetID == targetAssetID,
               asset.id == targetAssetID,
               let fresh = NSImage(data: jpegData) {
                highResImage = fresh
            }
            if let ts = timestampSeconds, ts > 0 {
                coordinator.showToast(
                    "已将 \(VideoFrameCapture.formattedTimestamp(ts)) 画面设为素材封面",
                    icon: "photo.badge.checkmark"
                )
            } else {
                coordinator.showToast("已将当前画面设为素材封面", icon: "photo.badge.checkmark")
            }
        } else if let err = library.lastError {
            coordinator.showToast(err, icon: "exclamationmark.triangle", tone: .warning)
        }
    }

    private func stepChevronButton(systemName: String, delta: Int) -> some View {
        Button {
            onStep(delta)
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 36, height: 36)
                .charkleLiquidGlass(.darkNotch, in: Circle(), interactive: true)
        }
        .accessibilityLabel(delta < 0 ? "上一项" : "下一项")
        .buttonStyle(CharkleTactileButtonStyle())
    }
}

// MARK: - Native AppKit / AVKit / PDFKit Quick Look Media Bridges

struct AnimatedGIFPlayerView: NSViewRepresentable {
    let url: URL

    final class Coordinator {
        var currentURL: URL?
        var loadTask: Task<Void, Never>?

        func load(url: URL, into view: NSImageView) {
            loadTask?.cancel()
            currentURL = url
            loadTask = Task { @MainActor [weak view] in
                let data = await AnimatedGIFPlayerView.readDataOffMain(url: url)
                guard !Task.isCancelled, let view, let data, let image = NSImage(data: data) else { return }
                view.image = image
                view.animates = true
            }
        }

        func teardown(_ view: NSImageView) {
            loadTask?.cancel()
            loadTask = nil
            currentURL = nil
            view.animates = false
            view.image = nil
        }
    }

    @concurrent
    private static func readDataOffMain(url: URL) async -> Data? {
        guard !Task.isCancelled else { return nil }
        return try? Data(contentsOf: url)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.animates = true
        view.imageScaling = .scaleProportionallyDown
        context.coordinator.load(url: url, into: view)
        return view
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {
        guard context.coordinator.currentURL != url else { return }
        context.coordinator.load(url: url, into: nsView)
    }

    static func dismantleNSView(_ nsView: NSImageView, coordinator: Coordinator) {
        coordinator.teardown(nsView)
    }
}

/// Quick Look player for local / downloaded originals with in-place recovery: transient failures are
/// retried automatically (350 ms / 850 ms) from the last position and play state; once retries are
/// exhausted (or the media is genuinely unsupported) an inline「重试」state is shown instead of a dead stage.
struct QuickLookVideoPlayerView: View {
    let url: URL
    var autoPlay: Bool = false
    var isPlaybackSuspended: Bool = false
    var captureBridge: StreamingFrameCaptureBridge? = nil

    @State private var failureMessage: String?
    @State private var manualRetryToken = 0

    var body: some View {
        QuickLookAVPlayerRepresentable(
            url: url,
            autoPlay: autoPlay,
            isPlaybackSuspended: isPlaybackSuspended,
            captureBridge: captureBridge,
            manualRetryToken: manualRetryToken,
            onUnrecoverableFailure: { message in failureMessage = message },
            onRecovered: { failureMessage = nil }
        )
        .overlay {
            if let failureMessage {
                ZStack {
                    Color.black.opacity(0.72)
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .accessibilityHidden(true)
                        Text("视频暂时无法播放")
                            .font(CharkleTheme.text(.headline, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(failureMessage)
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(.white.opacity(0.7))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .frame(maxWidth: 360)
                        Button {
                            self.failureMessage = nil
                            manualRetryToken += 1
                        } label: {
                            Label("重试", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.charkle(.standard, size: .sm))
                        .fixedSize()
                        .padding(.top, 4)
                    }
                    .padding(24)
                }
                .accessibilityElement(children: .contain)
            }
        }
        .onChange(of: url) { _, _ in failureMessage = nil }
    }
}

struct QuickLookAVPlayerRepresentable: NSViewRepresentable {
    let url: URL
    var autoPlay: Bool = false
    var isPlaybackSuspended: Bool = false
    var captureBridge: StreamingFrameCaptureBridge? = nil
    var manualRetryToken: Int = 0
    var onUnrecoverableFailure: @MainActor (String) -> Void = { _ in }
    var onRecovered: @MainActor () -> Void = {}

    @MainActor
    final class Coordinator {
        let bridgeOwnerID = UUID()
        var currentURL: URL?
        var wasSuspended: Bool = false
        var videoOutput: AVPlayerItemVideoOutput?
        weak var captureBridge: StreamingFrameCaptureBridge?
        weak var playerView: AVPlayerView?
        var onUnrecoverableFailure: (@MainActor (String) -> Void)?
        var onRecovered: (@MainActor () -> Void)?
        var lastManualRetryToken = 0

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

        func attach(url: URL, to view: AVPlayerView, autoPlay: Bool, isSuspended: Bool, captureBridge: StreamingFrameCaptureBridge?) {
            teardown(view)
            currentURL = url
            wasSuspended = isSuspended
            playerView = view
            self.captureBridge = captureBridge

            let player = AVPlayer()
            view.player = player
            installItem(for: url, in: player)
            installTimeObserver(on: player)
            installPlayIntentObserver(on: player)
            if autoPlay && !isSuspended {
                player.play()
            }
        }

        /// Manual「重试」: always rebuilds the item and resumes playback from the last known position.
        func retryManually() {
            retryTask?.cancel()
            retryTask = nil
            automaticRetryCount = 0
            rebuildItem(resumeAt: lastKnownTime, play: !wasSuspended)
        }

        private func installItem(for url: URL, in player: AVPlayer) {
            statusObservation?.invalidate()
            if let failedToEndObserver { NotificationCenter.default.removeObserver(failedToEndObserver) }

            let item = AVPlayerItem(url: url)
            let output = VideoFrameCapture.makeVideoOutput()
            item.add(output)
            videoOutput = output

            let itemID = ObjectIdentifier(item)
            statusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
                let status = observedItem.status
                Task { @MainActor [weak self] in
                    // Ignore late callbacks from an item that has since been replaced by a retry.
                    guard let self, let current = self.playerView?.player?.currentItem,
                          ObjectIdentifier(current) == itemID else { return }
                    self.handleItemStatus(status)
                }
            }
            failedToEndObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.failedToPlayToEndTimeNotification,
                object: item,
                queue: .main
            ) { [weak self] note in
                let message = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)?.localizedDescription
                let retryable = VideoPlaybackRecovery.isRetryable(note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)
                MainActor.assumeIsolated {
                    guard let self, let current = self.playerView?.player?.currentItem,
                          ObjectIdentifier(current) == itemID else { return }
                    self.handleFailure(message: message, retryable: retryable)
                }
            }

            player.replaceCurrentItem(with: item)
            captureBridge?.registerPlayer(player, ownerID: bridgeOwnerID, videoOutput: output)
        }

        private func installTimeObserver(on player: AVPlayer) {
            let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
            timeObserverPlayer = player
            timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                MainActor.assumeIsolated {
                    guard let self, let player = self.playerView?.player,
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

        /// Tracks the user's play / pause intent as it changes (not on a 250 ms sample), ignoring the
        /// implicit rate drop AVFoundation applies when the item itself fails.
        private func installPlayIntentObserver(on player: AVPlayer) {
            playIntentObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] observedPlayer, _ in
                let isPaused = observedPlayer.timeControlStatus == .paused
                Task { @MainActor [weak self] in
                    guard let self, let item = self.playerView?.player?.currentItem,
                          item.status != .failed, item.error == nil, self.retryTask == nil,
                          self.pendingResume == nil else { return }
                    self.wasPlaying = !isPaused
                }
            }
        }

        private func handleItemStatus(_ status: AVPlayerItem.Status) {
            guard let player = playerView?.player else { return }
            switch status {
            case .failed:
                let error = player.currentItem?.error as NSError?
                handleFailure(message: error?.localizedDescription, retryable: VideoPlaybackRecovery.isRetryable(error))
            case .readyToPlay:
                if isShowingFailure {
                    isShowingFailure = false
                    onRecovered?()
                }
                if let resume = pendingResume {
                    pendingResume = nil
                    let itemID = player.currentItem.map(ObjectIdentifier.init)
                    player.seek(to: resume.time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                        Task { @MainActor [weak self] in
                            guard finished, resume.play, let self, !self.wasSuspended,
                                  let player = self.playerView?.player,
                                  player.currentItem.map(ObjectIdentifier.init) == itemID else { return }
                            player.play()
                        }
                    }
                }
            default:
                break
            }
        }

        private func handleFailure(message: String?, retryable: Bool) {
            guard retryTask == nil, playerView?.player != nil else { return }
            let resumePlaying = wasPlaying && !wasSuspended
            if retryable, automaticRetryCount < VideoPlaybackRecovery.automaticRetryDelays.count {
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
            guard let url = currentURL, let player = playerView?.player else { return }
            // `installItem` re-registers the same owner with the new output; skipping `unregister` keeps
            // the clip panel's A–B loop / bounded stop for this asset intact across the retry.
            pendingResume = (time, play)
            installItem(for: url, in: player)
        }

        func teardown(_ view: AVPlayerView) {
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
            captureBridge?.unregister(ownerID: bridgeOwnerID)
            videoOutput = nil
            view.player?.pause()
            view.player?.replaceCurrentItem(with: nil)
            view.player = nil
            currentURL = nil
            automaticRetryCount = 0
            lastKnownTime = .zero
            wasPlaying = false
            pendingResume = nil
            isShowingFailure = false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        let coordinator = context.coordinator
        coordinator.onUnrecoverableFailure = onUnrecoverableFailure
        coordinator.onRecovered = onRecovered
        coordinator.lastManualRetryToken = manualRetryToken
        coordinator.attach(
            url: url,
            to: view,
            autoPlay: autoPlay,
            isSuspended: isPlaybackSuspended,
            captureBridge: captureBridge
        )
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onUnrecoverableFailure = onUnrecoverableFailure
        coordinator.onRecovered = onRecovered
        if coordinator.currentURL != url {
            coordinator.lastManualRetryToken = manualRetryToken
            coordinator.attach(
                url: url,
                to: nsView,
                autoPlay: autoPlay,
                isSuspended: isPlaybackSuspended,
                captureBridge: captureBridge
            )
            return
        }
        if coordinator.lastManualRetryToken != manualRetryToken {
            coordinator.lastManualRetryToken = manualRetryToken
            coordinator.retryManually()
        }
        if coordinator.wasSuspended != isPlaybackSuspended {
            coordinator.wasSuspended = isPlaybackSuspended
            if isPlaybackSuspended {
                nsView.player?.pause()
            }
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: Coordinator) {
        coordinator.teardown(nsView)
    }
}

private nonisolated final class PDFDocumentBox: @unchecked Sendable {
    let document: PDFDocument
    init(_ document: PDFDocument) { self.document = document }
}

struct QuickLookPDFView: NSViewRepresentable {
    let url: URL

    final class Coordinator {
        var currentURL: URL?
        var loadTask: Task<Void, Never>?

        func load(url: URL, into view: PDFView) {
            loadTask?.cancel()
            currentURL = url
            loadTask = Task { @MainActor [weak view] in
                let box = await QuickLookPDFView.loadDocumentOffMain(url: url)
                guard !Task.isCancelled, let view else { return }
                view.document = box?.document
            }
        }

        func teardown(_ view: PDFView) {
            loadTask?.cancel()
            loadTask = nil
            currentURL = nil
            view.document = nil
        }
    }

    @concurrent
    private static func loadDocumentOffMain(url: URL) async -> PDFDocumentBox? {
        guard !Task.isCancelled, let doc = PDFDocument(url: url) else { return nil }
        return PDFDocumentBox(doc)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        context.coordinator.load(url: url, into: view)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if context.coordinator.currentURL != url {
            context.coordinator.load(url: url, into: nsView)
        }
    }

    static func dismantleNSView(_ nsView: PDFView, coordinator: Coordinator) {
        coordinator.teardown(nsView)
    }
}

@Observable
private final class QuickLookAudioPlaybackController {
    var isPlaying: Bool = false
    var progress: Double = 0
    var isScrubbing: Bool = false

    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var currentURL: URL?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var fallbackDuration: Double?

    func configure(fileURL: URL?, fallbackDuration: Double?) {
        self.fallbackDuration = fallbackDuration
        if currentURL != fileURL {
            stop()
            currentURL = fileURL
        }
    }

    func suspendIfNeeded(_ suspended: Bool) {
        guard suspended, isPlaying else { return }
        player?.pause()
        isPlaying = false
    }

    func togglePlayback(fileURL: URL?) {
        guard let fileURL else { return }
        if currentURL != fileURL {
            stop()
            currentURL = fileURL
        }
        if player == nil {
            let item = AVPlayerItem(url: fileURL)
            let newPlayer = AVPlayer(playerItem: item)
            player = newPlayer

            let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
            timeObserver = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                MainActor.assumeIsolated {
                    guard let self, !self.isScrubbing else { return }
                    let duration = self.effectiveDuration()
                    guard duration > 0 else { return }
                    let current = time.seconds
                    if current.isFinite && current >= 0 {
                        self.progress = max(0, min(1, current / duration))
                    }
                }
            }
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isPlaying = false
                    self.progress = 1.0
                }
            }

            if progress > 0 && progress < 0.99 {
                let dur = effectiveDuration()
                if dur > 0 {
                    newPlayer.seek(to: CMTime(seconds: dur * progress, preferredTimescale: 600))
                }
            }
        }

        if isPlaying {
            player?.pause()
            isPlaying = false
        } else {
            if progress >= 0.99 {
                progress = 0
                player?.seek(to: .zero)
            }
            player?.play()
            isPlaying = true
        }
    }

    func seek(to ratio: Double) {
        let clamped = max(0, min(1, ratio))
        progress = clamped
        let duration = effectiveDuration()
        if duration > 0, let player {
            let target = CMTime(seconds: duration * clamped, preferredTimescale: 600)
            player.seek(to: target)
        }
    }

    func stop() {
        if let token = timeObserver, let player {
            player.removeTimeObserver(token)
        }
        timeObserver = nil
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        endObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPlaying = false
        progress = 0
        isScrubbing = false
    }

    private func effectiveDuration() -> Double {
        if let itemDur = player?.currentItem?.duration.seconds, itemDur.isFinite, itemDur > 0 {
            return itemDur
        }
        if let fallback = fallbackDuration, fallback.isFinite, fallback > 0 {
            return fallback
        }
        return 0
    }

    isolated deinit {
        stop()
    }
}

struct QuickLookAudioStudioCard: View {
    @Environment(\.colorScheme) private var colorScheme

    let asset: AssetRecord
    let fileURL: URL?
    var isPlaybackSuspended: Bool = false

    @State private var playback = QuickLookAudioPlaybackController()

    var body: some View {
        let peaks = asset.waveformPeaks.isEmpty
            ? (0..<48).map { i -> Float in Float(0.25 + 0.65 * abs(sin(Double(i) * 0.35))) }
            : asset.waveformPeaks
        let accent = Color(charkleHex: asset.dominantColors.first?.hex ?? "#3D5A80")

        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Button {
                    playback.togglePlayback(fileURL: fileURL)
                } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(accent, in: Circle())
                }
                .accessibilityLabel(playback.isPlaying ? "暂停" : "播放")
                .buttonStyle(CharkleTactileButtonStyle())
                .disabled(fileURL == nil)

                VStack(alignment: .leading, spacing: 3) {
                    Text(asset.title)
                        .font(CharkleTheme.text(.headline, weight: .semibold))
                    Text(fileURL != nil ? "点击波形跳转" : "波形预览（待下载）")
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(CanvasFormatters.durationString(asset.durationSeconds))
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                HStack(alignment: .center, spacing: 3) {
                    ForEach(Array(peaks.prefix(64).enumerated()), id: \.offset) { idx, peak in
                        let frac = Double(idx) / Double(max(1, min(peaks.count, 64) - 1))
                        Capsule(style: .continuous)
                            .fill(frac <= playback.progress ? accent : Color.primary.opacity(0.18))
                            .frame(height: max(6, geo.size.height * CGFloat(max(0.15, min(1.0, peak)))))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            playback.isScrubbing = true
                            let ratio = max(0, min(1, Double(value.location.x / max(1, geo.size.width))))
                            playback.seek(to: ratio)
                        }
                        .onEnded { _ in
                            playback.isScrubbing = false
                        }
                )
            }
            .frame(height: 76)
        }
        .padding(24)
        .background(
            CharkleTheme.surfaceElevated(for: colorScheme),
            in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous)
        )
        .shadow(color: .black.opacity(0.36), radius: 24, y: 10)
        .onAppear {
            playback.configure(fileURL: fileURL, fallbackDuration: asset.durationSeconds)
        }
        .onChange(of: fileURL) { _, newURL in
            playback.configure(fileURL: newURL, fallbackDuration: asset.durationSeconds)
        }
        .onChange(of: isPlaybackSuspended) { _, suspended in
            playback.suspendIfNeeded(suspended)
        }
        .onDisappear {
            playback.stop()
        }
    }
}
