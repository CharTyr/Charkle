import AppKit
import CharkleCanvas
import CharkleCore
import SwiftUI

/// Interactive 3D Outside Ring Gallery powered by Metal (`RingGalleryMetalSurface`) with:
/// - Eye-level curved 22-card ring, per-pixel zero-shimmer depth-of-field blur, superellipse-4 corners & far fade
/// - 1:1 pointer drag + inertial glide, click-to-center (760ms), press feedback (0.95), arrow stepping & Quick Look
/// - Collapsible live tuning panel tucked behind a bottom-trailing toggle button (Perspective, Depth blur, Far fade, Corner)
public struct GalleryRingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let assets: [AssetRecord]
    public let folders: [FolderRecord]
    public let boards: [MoodboardSummary]
    public let activeMoodboardID: UUID?
    public let isOverlayPresented: Bool
    public let loader: ThumbnailImageLoader
    @Binding public var selectedAssetIDs: Set<UUID>
    public let topContentInset: CGFloat
    public let onOpenQuickLook: (AssetRecord) -> Void
    public let onDoubleClickAsset: (AssetRecord) -> Void
    public let onMarkOpened: (UUID) -> Void
    public let onCopyAssets: ([UUID]) -> Void
    public let onRevealInFinder: (UUID) -> Void
    public let onExtractSubjectCutout: ([UUID], SubjectCutoutMode) -> Void
    public let resolveSubjectCutoutAsset: ((UUID) -> AssetRecord?)?
    public let onOpenWithDefaultApp: ([UUID]) -> Void
    public let onAddToMoodboard: ([UUID], UUID?) -> Void
    public let onMoveToFolder: ([UUID], UUID?) -> Void
    public let onTogglePinOffline: ([UUID], Bool) -> Void
    public let onTrashAssets: ([UUID]) -> Void
    public let onRestoreAssets: ([UUID]) -> Void
    public let onFocusedAssetChanged: ((UUID?) -> Void)?
    public let folderIconProvider: ((String?, Bool) -> NSImage)?
    public let onOpenSourceURL: ((URL) -> Void)?
    public let onCutAssets: (([UUID]) -> Void)?
    public let onCreateMoodboardWithAssets: (([UUID]) -> Void)?
    public let onCopyColorHex: ((String) -> Void)?
    public let onRetagAssets: (([UUID]) -> Void)?
    public let onPermanentlyDeleteAssets: (([UUID]) -> Void)?
    public let onOpenInPureRef: (([UUID]) -> Void)?
    public let onExportToPureRef: (([UUID]) -> Void)?
    public let onOpenVersionDiff: ((AssetRecord) -> Void)?
    public let onSetPrimaryVersion: ((UUID) -> Void)?
    public let onUnstackVersion: ((UUID) -> Void)?

    @State private var params: RingGalleryParameters = .default
    @State private var isTuningPanelExpanded: Bool = false
    @State private var frontAsset: AssetRecord?
    @State private var stepTrigger: Int = 0
    @State private var stepDirection: Int = 0
    @State private var markOpenedTask: Task<Void, Never>?

    private func resolveActiveSelection() -> (asset: AssetRecord, index: Int)? {
        if let frontAsset, let idx = assets.firstIndex(where: { $0.id == frontAsset.id }) {
            return (assets[idx], idx)
        }
        if let selectedID = selectedAssetIDs.first,
           let idx = assets.firstIndex(where: { $0.id == selectedID }) {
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

    public init(
        assets: [AssetRecord],
        folders: [FolderRecord],
        boards: [MoodboardSummary],
        activeMoodboardID: UUID?,
        isOverlayPresented: Bool,
        loader: ThumbnailImageLoader,
        selectedAssetIDs: Binding<Set<UUID>>,
        topContentInset: CGFloat,
        onOpenQuickLook: @escaping (AssetRecord) -> Void,
        onDoubleClickAsset: ((AssetRecord) -> Void)? = nil,
        onMarkOpened: @escaping (UUID) -> Void,
        onCopyAssets: @escaping ([UUID]) -> Void,
        onRevealInFinder: @escaping (UUID) -> Void,
        onExtractSubjectCutout: @escaping ([UUID], SubjectCutoutMode) -> Void = { _, _ in },
        resolveSubjectCutoutAsset: ((UUID) -> AssetRecord?)? = nil,
        onOpenWithDefaultApp: @escaping ([UUID]) -> Void = { _ in },
        onAddToMoodboard: @escaping ([UUID], UUID?) -> Void,
        onMoveToFolder: @escaping ([UUID], UUID?) -> Void,
        onTogglePinOffline: @escaping ([UUID], Bool) -> Void,
        onTrashAssets: @escaping ([UUID]) -> Void,
        onRestoreAssets: @escaping ([UUID]) -> Void,
        onFocusedAssetChanged: ((UUID?) -> Void)? = nil,
        folderIconProvider: ((String?, Bool) -> NSImage)? = nil,
        onOpenSourceURL: ((URL) -> Void)? = nil,
        onCutAssets: (([UUID]) -> Void)? = nil,
        onCreateMoodboardWithAssets: (([UUID]) -> Void)? = nil,
        onCopyColorHex: ((String) -> Void)? = nil,
        onRetagAssets: (([UUID]) -> Void)? = nil,
        onPermanentlyDeleteAssets: (([UUID]) -> Void)? = nil,
        onOpenInPureRef: (([UUID]) -> Void)? = nil,
        onExportToPureRef: (([UUID]) -> Void)? = nil,
        onOpenVersionDiff: ((AssetRecord) -> Void)? = nil,
        onSetPrimaryVersion: ((UUID) -> Void)? = nil,
        onUnstackVersion: ((UUID) -> Void)? = nil
    ) {
        self.assets = assets
        self.folders = folders
        self.boards = boards
        self.activeMoodboardID = activeMoodboardID
        self.isOverlayPresented = isOverlayPresented
        self.loader = loader
        self._selectedAssetIDs = selectedAssetIDs
        self.topContentInset = topContentInset
        self.onOpenQuickLook = onOpenQuickLook
        self.onDoubleClickAsset = onDoubleClickAsset ?? onOpenQuickLook
        self.onMarkOpened = onMarkOpened
        self.onCopyAssets = onCopyAssets
        self.onRevealInFinder = onRevealInFinder
        self.onExtractSubjectCutout = onExtractSubjectCutout
        self.resolveSubjectCutoutAsset = resolveSubjectCutoutAsset
        self.onOpenWithDefaultApp = onOpenWithDefaultApp
        self.onAddToMoodboard = onAddToMoodboard
        self.onMoveToFolder = onMoveToFolder
        self.onTogglePinOffline = onTogglePinOffline
        self.onTrashAssets = onTrashAssets
        self.onRestoreAssets = onRestoreAssets
        self.onFocusedAssetChanged = onFocusedAssetChanged
        self.folderIconProvider = folderIconProvider
        self.onOpenSourceURL = onOpenSourceURL
        self.onCutAssets = onCutAssets
        self.onCreateMoodboardWithAssets = onCreateMoodboardWithAssets
        self.onCopyColorHex = onCopyColorHex
        self.onRetagAssets = onRetagAssets
        self.onPermanentlyDeleteAssets = onPermanentlyDeleteAssets
        self.onOpenInPureRef = onOpenInPureRef
        self.onExportToPureRef = onExportToPureRef
        self.onOpenVersionDiff = onOpenVersionDiff
        self.onSetPrimaryVersion = onSetPrimaryVersion
        self.onUnstackVersion = onUnstackVersion
    }

    public var body: some View {
        ZStack {
            CharkleTheme.galleryGround(for: colorScheme)
                .ignoresSafeArea()

            let invalidationVersion = loader.invalidationVersion
            RingGalleryMetalSurface(
                assets: assets,
                selectedAssetID: selectedAssetIDs.first,
                loader: loader,
                loaderInvalidationVersion: invalidationVersion,
                params: params,
                isDarkMode: colorScheme == .dark,
                reduceMotion: reduceMotion,
                isOverlayPresented: isOverlayPresented,
                topSafeInset: topContentInset,
                stepTrigger: stepTrigger,
                stepDirection: stepDirection,
                callbacks: RingGalleryInteractionCallbacks(
                    onFrontAssetChanged: { asset in
                        frontAsset = asset
                        onFocusedAssetChanged?(asset?.id)
                        if let asset {
                            if selectedAssetIDs != [asset.id] {
                                selectedAssetIDs = [asset.id]
                            }
                            let targetID = asset.id
                            markOpenedTask?.cancel()
                            markOpenedTask = Task {
                                try? await Task.sleep(for: .milliseconds(220))
                                guard !Task.isCancelled else { return }
                                onMarkOpened(targetID)
                            }
                        } else {
                            markOpenedTask?.cancel()
                            markOpenedTask = nil
                        }
                    },
                    onOpenQuickLook: { asset in
                        selectedAssetIDs = [asset.id]
                        onDoubleClickAsset(asset)
                    },
                    onContextMenuRequest: { asset, hostView, point in
                        if !selectedAssetIDs.contains(asset.id) {
                            selectedAssetIDs = [asset.id]
                        }
                        presentContextMenu(for: asset, in: hostView, at: point)
                    }
                )
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                onFocusedAssetChanged?(resolveActiveSelection()?.asset.id)
            }
            .onDisappear {
                markOpenedTask?.cancel()
                markOpenedTask = nil
                onFocusedAssetChanged?(nil)
            }

            // Bottom Navigation Capsule & Collapsible Tuning Control
            let resolvedActive = resolveActiveSelection()
            VStack {
                Spacer()
                ZStack(alignment: .bottomTrailing) {
                    if let resolvedActive {
                        bottomNavigationCapsule(asset: resolvedActive.asset, activeIndex: resolvedActive.index)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }

                    VStack(alignment: .trailing, spacing: 10) {
                        if isTuningPanelExpanded {
                            tuningPanelCard
                                .transition(
                                    CharkleMotion.originTransition(
                                        anchor: .bottomTrailing,
                                        scale: 0.95,
                                        reduced: reduceMotion
                                    )
                                )
                        }

                        Button {
                            withAnimation(
                                CharkleMotion.enterExit(
                                    !isTuningPanelExpanded,
                                    enter: CharkleMotion.popoverEnter,
                                    exit: CharkleMotion.popoverExit,
                                    reduced: reduceMotion
                                )
                            ) {
                                isTuningPanelExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 12, weight: .semibold))
                                if isTuningPanelExpanded {
                                    Text("收起")
                                        .font(CharkleTheme.text(.caption, weight: .medium))
                                }
                            }
                            .foregroundStyle(isTuningPanelExpanded ? Color.accentColor : .primary.opacity(0.84))
                            .padding(.horizontal, isTuningPanelExpanded ? 11 : 0)
                            .frame(minWidth: 34, minHeight: 34)
                            .charkleLiquidGlass(.regular, in: Capsule(style: .continuous), interactive: true)
                        }
                        .buttonStyle(CharkleTactileButtonStyle())
                        .accessibilityLabel("视图参数")
                        .charkleTooltip("视图参数", group: "ring-hud", edge: .top)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
            }
            .animation(
                CharkleMotion.enterExit(
                    isTuningPanelExpanded,
                    enter: CharkleMotion.popoverEnter,
                    exit: CharkleMotion.popoverExit,
                    reduced: reduceMotion
                ),
                value: isTuningPanelExpanded
            )
        }
        .overlay {
            if isTuningPanelExpanded {
                WindowKeyEventBridge { event, hostWindow in
                    let primaryModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
                    guard event.keyCode == 53,
                          primaryModifiers.isEmpty,
                          event.window === hostWindow,
                          !isOverlayPresented else {
                        return event
                    }
                    withAnimation(CharkleMotion.accessible(CharkleMotion.popoverExit, reduced: reduceMotion)) {
                        isTuningPanelExpanded = false
                    }
                    return nil
                }
                .allowsHitTesting(false)
            }
        }
        .onKeyPress(.escape) {
            guard isTuningPanelExpanded else { return .ignored }
            withAnimation(CharkleMotion.accessible(CharkleMotion.popoverExit, reduced: reduceMotion)) {
                isTuningPanelExpanded = false
            }
            return .handled
        }
    }

    // MARK: - Bottom Center Minimal Navigation Pill

    private func bottomNavigationCapsule(asset: AssetRecord, activeIndex: Int?) -> some View {
        HStack(spacing: 8) {
            Button {
                triggerStep(-1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.8))
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(CharkleTactileButtonStyle())
            .disabled(assets.count <= 1)
            .accessibilityLabel("上一张")
            .charkleTooltip("上一张", shortcut: "←", group: "ring-hud", edge: .top)

            VStack(spacing: 1) {
                Text(asset.title)
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 200)
                if let idx = activeIndex {
                    Text("\(idx + 1) / \(assets.count)")
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Button {
                triggerStep(1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.8))
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(CharkleTactileButtonStyle())
            .disabled(assets.count <= 1)
            .accessibilityLabel("下一张")
            .charkleTooltip("下一张", shortcut: "→", group: "ring-hud", edge: .top)

            Rectangle()
                .fill(CharkleTheme.hairline(for: colorScheme))
                .frame(width: 1, height: 16)

            Button {
                onOpenQuickLook(asset)
            } label: {
                HStack(spacing: 4) {
                    if asset.isExternalWebLink {
                        Image(systemName: "safari")
                            .font(.system(size: 12, weight: .medium))
                        Text("浏览器打开")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .lineLimit(1)
                    } else {
                        CharkleIcon("quicklook", style: .duotone, size: 13)
                        Text("快速预览")
                            .font(CharkleTheme.text(.caption, weight: .medium))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Capsule())
            }
            .buttonStyle(CharkleTactileButtonStyle())
            .charkleTooltip(
                asset.isExternalWebLink ? "在浏览器中打开" : "快速预览",
                shortcut: asset.isExternalWebLink ? nil : "Space",
                group: "ring-hud",
                edge: .top
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .charkleLiquidGlass(.regular, in: Capsule(style: .continuous))
    }

    // MARK: - Collapsible Live Tuning Panel (Outside Defaults + Reset)

    private var tuningPanelCard: some View {
        let isModified = params != .default
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("视图参数")
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Button("重置") {
                    params = .default
                }
                .font(CharkleTheme.text(.caption, weight: .medium))
                .foregroundStyle(isModified ? Color.accentColor : .secondary)
                .buttonStyle(.plain)
                .disabled(!isModified)
            }

            Rectangle()
                .fill(CharkleTheme.hairline(for: colorScheme))
                .frame(height: CharkleTheme.hairlineWidth)

            sliderRow(
                title: "透视距离",
                valueText: "\(Int(params.perspective.rounded()))px",
                value: Binding(
                    get: { params.perspective },
                    set: { params.perspective = $0 }
                ),
                range: 900...2400,
                step: 10
            )

            sliderRow(
                title: "景深模糊",
                valueText: "\(Int(params.depthBlur.rounded()))px",
                value: Binding(
                    get: { params.depthBlur },
                    set: { params.depthBlur = $0 }
                ),
                range: 0...30,
                step: 1
            )

            sliderRow(
                title: "远端淡出",
                valueText: "\(Int((params.farFade * 100).rounded()))%",
                value: Binding(
                    get: { params.farFade * 100 },
                    set: { params.farFade = $0 / 100.0 }
                ),
                range: 0...100,
                step: 1
            )

            sliderRow(
                title: "卡片圆角",
                valueText: "\(Int(params.cornerRadius.rounded()))px",
                value: Binding(
                    get: { params.cornerRadius },
                    set: { params.cornerRadius = $0 }
                ),
                range: 0...60,
                step: 1
            )
        }
        .padding(14)
        .frame(width: 276)
        .charkleLiquidGlass(.regular, in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous))
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(CharkleTheme.text(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(valueText)
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
            Slider(value: value, in: range, step: step)
                .controlSize(.small)
        }
    }

    private func triggerStep(_ delta: Int) {
        stepDirection = delta
        stepTrigger &+= 1
    }

    // MARK: - Native Right-Click Context Menu for Any Card in the Ring

    private func presentContextMenu(for asset: AssetRecord, in view: NSView, at point: NSPoint) {
        let menu = NSMenu()
        let isDark = colorScheme == .dark
        let targets = [asset.id]
        let openAssets = selectedAssetIDs.contains(asset.id)
            ? assets.filter { selectedAssetIDs.contains($0.id) }
            : [asset]
        let openTargets = openAssets.map(\.id)

        let addActionImage: (String, NSImage?, @escaping () -> Void) -> NSMenuItem = { title, image, handler in
            let target = RingMenuActionTarget(handler: handler)
            let item = NSMenuItem(title: title, action: #selector(RingMenuActionTarget.invokeHandler), keyEquivalent: "")
            item.target = target
            item.representedObject = target
            item.image = image
            return item
        }
        let addAction: (String, String?, @escaping () -> Void) -> NSMenuItem = { title, symbol, handler in
            let img = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            return addActionImage(title, img, handler)
        }

        // 1. Primary Viewing Group
        if asset.isExternalWebLink {
            menu.addItem(addAction("在浏览器中打开", "safari") {
                onOpenQuickLook(asset)
            })
        } else {
            menu.addItem(addAction("快速预览", "eye") {
                onOpenQuickLook(asset)
            })
            if let rawURL = asset.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawURL.isEmpty,
               let webURL = URL(string: rawURL),
               webURL.scheme != nil {
                menu.addItem(addAction("打开来源网页", "safari") {
                    if let onOpenSourceURL {
                        onOpenSourceURL(webURL)
                    } else {
                        NSWorkspace.shared.open(webURL)
                    }
                })
            }
        }
        menu.addItem(addAction("在访达中显示", "folder") {
            onRevealInFinder(asset.id)
        })
        menu.addItem(addAction("用默认应用打开", "arrow.up.right.square") {
            onOpenWithDefaultApp(openTargets)
        })

        // 2. Trashed vs Active Operations
        if asset.isTrashed {
            menu.addItem(.separator())
            menu.addItem(addAction("放回原处", "arrow.uturn.backward") {
                onRestoreAssets(targets)
            })
            if let onPermanentlyDeleteAssets {
                menu.addItem(addAction("彻底删除…", "trash.slash") {
                    onPermanentlyDeleteAssets(targets)
                })
            }
        } else {
            // Clipboard Group
            menu.addItem(.separator())
            menu.addItem(addAction("拷贝", "doc.on.doc") {
                onCopyAssets(targets)
            })
            if let onCutAssets {
                menu.addItem(addAction("剪切", "scissors") {
                    onCutAssets(targets)
                })
            }

            // Organization & Actions Group
            menu.addItem(.separator())

            // 移动到 ▸
            let folderItem = NSMenuItem(title: "移动到", action: nil, keyEquivalent: "")
            folderItem.image = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: nil)
            let folderSub = NSMenu()
            CharkleAppKitFolderMenuBuilder.populate(
                folderSub,
                folders: folders,
                currentFolderID: asset.folderID,
                highlightCurrent: true,
                isDark: isDark,
                iconProvider: folderIconProvider,
                makeActionItem: addActionImage,
                onSelectFolder: { folderID in
                    onMoveToFolder(targets, folderID)
                }
            )
            folderItem.submenu = folderSub
            menu.addItem(folderItem)

            // 加入情绪板 ▸
            let boardItem = NSMenuItem(title: "加入情绪板", action: nil, keyEquivalent: "")
            boardItem.image = NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: nil)
            let boardSub = NSMenu()
            let activeBoard = activeMoodboardID.flatMap { activeID in
                boards.first(where: { $0.id == activeID })
            }
            let otherBoards = boards.filter { $0.id != activeBoard?.id }
            if let activeBoard {
                boardSub.addItem(addAction(activeBoard.title, "star.fill") {
                    onAddToMoodboard(targets, activeBoard.id)
                })
            }
            for board in otherBoards {
                boardSub.addItem(addAction(board.title, nil) {
                    onAddToMoodboard(targets, board.id)
                })
            }
            if !boards.isEmpty {
                boardSub.addItem(.separator())
            }
            boardSub.addItem(addAction("新建情绪板…", "plus") {
                if let onCreateMoodboardWithAssets {
                    onCreateMoodboardWithAssets(targets)
                } else {
                    onAddToMoodboard(targets, nil)
                }
            })
            boardItem.submenu = boardSub
            menu.addItem(boardItem)

            // 版本 ▸ (only when asset is in a version stack and callbacks are available)
            if let stack = asset.richMetadata?.versionStack,
               (onOpenVersionDiff != nil || onSetPrimaryVersion != nil || onUnstackVersion != nil) {
                let versionItem = NSMenuItem(title: "版本", action: nil, keyEquivalent: "")
                versionItem.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)
                let versionSub = NSMenu()
                if let onOpenVersionDiff {
                    versionSub.addItem(addAction("对比差异", "arrow.left.arrow.right") {
                        onOpenVersionDiff(asset)
                    })
                }
                if let onSetPrimaryVersion {
                    if stack.isPinnedPrimary {
                        let primaryItem = NSMenuItem(title: "当前主版本", action: nil, keyEquivalent: "")
                        primaryItem.state = .on
                        primaryItem.isEnabled = false
                        versionSub.addItem(primaryItem)
                    } else {
                        versionSub.addItem(addAction("设为主版本", "pin") {
                            onSetPrimaryVersion(asset.id)
                        })
                    }
                }
                if let onUnstackVersion {
                    versionSub.addItem(addAction("拆分为独立素材", "rectangle.portrait.and.arrow.right") {
                        onUnstackVersion(asset.id)
                    })
                }
                versionItem.submenu = versionSub
                menu.addItem(versionItem)
            }

            let cutoutAssets = resolveSubjectCutoutAsset == nil ? Dictionary(uniqueKeysWithValues: openAssets.map { ($0.id, $0) }) : [:]
            if let cutout = SubjectCutoutMenu(targetIDs: openTargets, resolveAsset: resolveSubjectCutoutAsset ?? { cutoutAssets[$0] }) {
                menu.addItem(cutout.appKitItem(makeItem: { title, symbol, action in
                    addAction(title, symbol, action)
                }) { mode in
                    onExtractSubjectCutout(openTargets, mode)
                })
            }

            // 更多操作 ▸
            let moreItem = NSMenuItem(title: "更多操作", action: nil, keyEquivalent: "")
            moreItem.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
            let moreSub = NSMenu()

            if let onRetagAssets {
                moreSub.addItem(addAction("AI 重新打标", "sparkles") {
                    onRetagAssets(targets)
                })
            }

            if let rawHex = asset.dominantColors.first?.hex.uppercased(), !rawHex.isEmpty {
                let displayHex = rawHex.hasPrefix("#") ? rawHex : "#\(rawHex)"
                moreSub.addItem(addAction("复制主色 \(displayHex)", "paintpalette") {
                    if let onCopyColorHex {
                        onCopyColorHex(displayHex)
                    } else {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(displayHex, forType: .string)
                    }
                })
            }

            moreSub.addItem(addAction(
                asset.pinnedOffline ? "取消保留在本地" : "保留在本地",
                asset.pinnedOffline ? "icloud" : "arrow.down.circle"
            ) {
                onTogglePinOffline(targets, !asset.pinnedOffline)
            })

            if onOpenInPureRef != nil || onExportToPureRef != nil {
                let pureRefItem = NSMenuItem(title: "发送到 PureRef", action: nil, keyEquivalent: "")
                pureRefItem.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil)
                let pureRefSub = NSMenu()
                if let onOpenInPureRef {
                    pureRefSub.addItem(addAction("在 PureRef 中打开", "arrow.up.forward.app") {
                        onOpenInPureRef(targets)
                    })
                }
                if let onExportToPureRef {
                    pureRefSub.addItem(addAction("导出为 .pur…", "square.and.arrow.up") {
                        onExportToPureRef(targets)
                    })
                }
                pureRefItem.submenu = pureRefSub
                moreSub.addItem(pureRefItem)
            }

            moreItem.submenu = moreSub
            menu.addItem(moreItem)

            // Destructive Group
            menu.addItem(.separator())
            menu.addItem(addAction("移至废纸篓", "trash") {
                onTrashAssets(targets)
            })
        }

        menu.popUp(positioning: nil, at: point, in: view)
    }
}

@MainActor
private final class RingMenuActionTarget: NSObject {
    private let handler: () -> Void

    init(handler: @escaping () -> Void) {
        self.handler = handler
        super.init()
    }

    @objc func invokeHandler() {
        handler()
    }
}
