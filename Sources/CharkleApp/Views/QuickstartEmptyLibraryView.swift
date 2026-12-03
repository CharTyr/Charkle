import AppKit
import CharkleCanvas
import CharkleCore
import SwiftUI
import UniformTypeIdentifiers

/// Actionable quickstart card displayed exclusively when viewing "全部素材" with no active filters
/// and an empty library (0 assets across the entire library).
///
/// Serves directly as the empty state rather than a one-time modal: disappears when the first asset
/// arrives, and reappears whenever the library becomes completely empty again.
public struct QuickstartEmptyLibraryView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let library: LibraryStore
    public let viewportWidth: CGFloat
    public let topContentInset: CGFloat
    public let shouldAnimateEntrance: Bool
    public let entranceDelayMs: Int
    public let jumpAnywhereShortcut: String
    public let onChooseFiles: () -> Void
    public let onCollectClipboard: () -> Void
    public let onPreviewNotch: () -> Void
    public let onOpenExtensionsSettings: () -> Void
    public let onDropExternalInputs: ([CaptureInput], LocalImportMode?) -> Void

    @State private var isDropTargeted: Bool = false
    @State private var hasRevealed: Bool = false

    public init(
        library: LibraryStore,
        viewportWidth: CGFloat,
        topContentInset: CGFloat,
        shouldAnimateEntrance: Bool = true,
        entranceDelayMs: Int = 0,
        jumpAnywhereShortcut: String = "⌘J",
        onChooseFiles: @escaping () -> Void,
        onCollectClipboard: @escaping () -> Void,
        onPreviewNotch: @escaping () -> Void,
        onOpenExtensionsSettings: @escaping () -> Void,
        onDropExternalInputs: @escaping ([CaptureInput], LocalImportMode?) -> Void
    ) {
        self.library = library
        self.viewportWidth = viewportWidth
        self.topContentInset = topContentInset
        self.shouldAnimateEntrance = shouldAnimateEntrance
        self.entranceDelayMs = entranceDelayMs
        self.jumpAnywhereShortcut = jumpAnywhereShortcut
        self.onChooseFiles = onChooseFiles
        self.onCollectClipboard = onCollectClipboard
        self.onPreviewNotch = onPreviewNotch
        self.onOpenExtensionsSettings = onOpenExtensionsSettings
        self.onDropExternalInputs = onDropExternalInputs
    }

    private var activeAccent: Color {
        CharkleTheme.accent(for: colorScheme, source: accentSource)
    }

    private var columnCount: Int {
        if viewportWidth >= 620 { return 4 }
        if viewportWidth >= 380 { return 2 }
        return 1
    }

    private var clipboardShortcut: String {
        GlobalHotkeyManager.displayString(for: .collectClipboard, fallback: "⌥⇧V")
    }

    private var notchShortcut: String {
        GlobalHotkeyManager.displayString(for: .toggleNotchShelf, fallback: "⌥⇧S")
    }

    private var cardOuterShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous)
    }

    public var body: some View {
        let dropBackground: Color = isDropTargeted
            ? CharkleTheme.accentSoft(for: colorScheme, source: accentSource)
            : Color.clear
        let dropBorder: Color = isDropTargeted
            ? activeAccent
            : Color.clear

        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                Spacer(minLength: 12)

                VStack(spacing: 22) {
                    // Layer 0: Miniature UI empty-library vignette
                    CharkleEmptyStateVignette(.emptyLibrary)
                        .modifier(StaggerRevealModifier(
                            isVisible: hasRevealed,
                            animateOffset: shouldAnimateEntrance && !reduceMotion,
                            animation: layerAnimation(delayMs: 0)
                        ))

                    // Layer 1: Title & concise explanation
                    VStack(spacing: 6) {
                        Text("把第一张灵感放进来")
                            .font(CharkleTheme.text(.title, weight: .semibold))
                            .tracking(-0.3)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)

                        Text("图片、视频、网页、文档都能收进来，之后随时找到、拿来用。")
                            .font(CharkleTheme.text(.body))
                            .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: 460)
                    .modifier(StaggerRevealModifier(
                        isVisible: hasRevealed,
                        animateOffset: shouldAnimateEntrance && !reduceMotion,
                        animation: layerAnimation(delayMs: 45)
                    ))

                    // Layer 2: Four actionable entry cards (40ms staggered reveal)
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: columnCount),
                        spacing: 10
                    ) {
                        QuickstartEntryCard(
                            title: "拖进来或选择文件",
                            subtitle: "图片、视频、文档或文件夹",
                            shortcut: nil,
                            isProminent: true,
                            icon: {
                                Image(systemName: "plus.rectangle.on.folder")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(activeAccent)
                            },
                            action: onChooseFiles
                        )
                        .modifier(StaggerRevealModifier(
                            isVisible: hasRevealed,
                            animateOffset: shouldAnimateEntrance && !reduceMotion,
                            animation: layerAnimation(delayMs: 90)
                        ))

                        QuickstartEntryCard(
                            title: "收进剪贴板内容",
                            subtitle: "截图、图片或网页链接",
                            shortcut: clipboardShortcut,
                            isProminent: false,
                            icon: {
                                Image(systemName: "doc.on.clipboard")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(.primary)
                            },
                            action: onCollectClipboard
                        )
                        .modifier(StaggerRevealModifier(
                            isVisible: hasRevealed,
                            animateOffset: shouldAnimateEntrance && !reduceMotion,
                            animation: layerAnimation(delayMs: 130)
                        ))

                        QuickstartEntryCard(
                            title: "刘海托盘",
                            subtitle: "移到屏幕顶部随手拖入",
                            shortcut: notchShortcut,
                            isProminent: false,
                            icon: {
                                CharkleIcon("notch", style: .duotone, size: 17)
                            },
                            action: onPreviewNotch
                        )
                        .modifier(StaggerRevealModifier(
                            isVisible: hasRevealed,
                            animateOffset: shouldAnimateEntrance && !reduceMotion,
                            animation: layerAnimation(delayMs: 170)
                        ))

                        QuickstartEntryCard(
                            title: "浏览器扩展",
                            subtitle: "在浏览器中收藏图片与网页",
                            shortcut: nil,
                            isProminent: false,
                            icon: {
                                Image(systemName: "safari")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(.primary)
                            },
                            action: onOpenExtensionsSettings
                        )
                        .modifier(StaggerRevealModifier(
                            isVisible: hasRevealed,
                            animateOffset: shouldAnimateEntrance && !reduceMotion,
                            animation: layerAnimation(delayMs: 210)
                        ))
                    }
                    .frame(maxWidth: columnCount == 4 ? 740 : 540)

                    // Layer 3: Concise everyday shortcut line (live shortcut display, clean hairline dividers)
                    bottomShortcutHintRow
                        .modifier(StaggerRevealModifier(
                            isVisible: hasRevealed,
                            animateOffset: shouldAnimateEntrance && !reduceMotion,
                            animation: layerAnimation(delayMs: 250)
                        ))
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 28)
                .frame(maxWidth: columnCount == 4 ? 788 : 588)
                .background(dropBackground, in: cardOuterShape)
                .overlay(
                    cardOuterShape
                        .strokeBorder(
                            dropBorder,
                            style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : 0, dash: [6, 5])
                        )
                )
                .overlay(alignment: .top) {
                    if isDropTargeted {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.doc")
                                .font(.system(size: 12, weight: .semibold))
                            Text("松手即可放入素材库")
                                .font(CharkleTheme.text(.caption, weight: .semibold))
                        }
                        .foregroundStyle(CharkleTheme.accentButtonForeground(for: colorScheme, source: accentSource))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(
                            CharkleTheme.accentButtonFill(for: colorScheme, source: accentSource),
                            in: Capsule(style: .continuous)
                        )
                        .offset(y: -12)
                        .transition(CharkleMotion.originTransition(anchor: .top, scale: 0.96, reduced: reduceMotion))
                    }
                }
                .scaleEffect(isDropTargeted && !reduceMotion ? 1.01 : 1.0)
                .animation(
                    CharkleMotion.enterExit(
                        isDropTargeted,
                        enter: CharkleMotion.settleStrong,
                        exit: CharkleMotion.exitSm,
                        reduced: reduceMotion
                    ),
                    value: isDropTargeted
                )

                Spacer(minLength: 24)
            }
            .frame(maxWidth: .infinity, minHeight: 460)
            .padding(.top, topContentInset)
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            .charkleCleanScrollbars(hidden: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CharkleTheme.galleryGround(for: colorScheme))
        .onDrop(
            of: [CharkleDragIdentifiers.internalDragUTType, .fileURL, .url, .image, .png, .tiff, .plainText],
            isTargeted: $isDropTargeted
        ) { providers in
            handleCardDrop(providers: providers)
        }
        .task(id: entranceTaskIdentity) {
            await runEntranceChoreography()
        }
    }

    private var entranceTaskIdentity: String {
        "\(shouldAnimateEntrance)-\(entranceDelayMs)-\(reduceMotion)"
    }

    private func layerAnimation(delayMs: Int) -> Animation {
        guard shouldAnimateEntrance else {
            return CharkleMotion.accessible(CharkleMotion.hoverPress, reduced: reduceMotion)
        }
        if reduceMotion {
            return CharkleMotion.reducedMotionFade
        }
        // Single state toggle drives GPU-composited staggered reveals (total span <= 470ms <= 520ms).
        return CharkleMotion.settleStrong.delay(Double(delayMs) / 1000.0)
    }

    private func runEntranceChoreography() async {
        hasRevealed = false
        let waitMs = shouldAnimateEntrance ? max(16, entranceDelayMs) : 16
        try? await Task.sleep(for: .milliseconds(waitMs))
        guard !Task.isCancelled else { return }
        hasRevealed = true
    }

    private var bottomShortcutHintRow: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                shortcutKeycap("空格")
                Text("预览")
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
            }

            CharkleHairlineDivider(axis: .vertical)
                .frame(height: 11)

            HStack(spacing: 6) {
                shortcutKeycap(jumpAnywhereShortcut)
                Text("快速跳转")
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
            }

            if viewportWidth >= 500 {
                CharkleHairlineDivider(axis: .vertical)
                    .frame(height: 11)

                Text("多选后可生成情绪板")
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
            }
        }
        .padding(.top, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("空格 预览，\(jumpAnywhereShortcut) 快速跳转，多选后可生成情绪板")
    }

    private func shortcutKeycap(_ label: String) -> some View {
        Text(label)
            .font(CharkleTheme.text(.caption, weight: .medium, design: .monospaced))
            .foregroundStyle(.primary.opacity(0.82))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                CharkleTheme.surfaceSubtle(for: colorScheme),
                in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                    .strokeBorder(
                        CharkleTheme.hairline(for: colorScheme),
                        lineWidth: reduceTransparency ? 1 : CharkleTheme.hairlineWidth
                    )
            )
    }

    // MARK: - Drag & Drop Import (Reuses Main Gallery External Drop Path)

    private func handleCardDrop(providers: [NSItemProvider]) -> Bool {
        // Capture modifier override synchronously before any async hop (frontend local-import contract).
        let override = LocalFileImportCoordinator.modifierOverride()
        let dragPasteboard = NSPasteboard(name: .drag)

        if CharkleDragPasteboardResolver.isInternalDrag(pasteboard: dragPasteboard)
            || providers.contains(where: { $0.hasItemConformingToTypeIdentifier(CharkleDragIdentifiers.internalDragUTType.identifier) }) {
            return false
        }

        let syncPayload = CharkleDragPasteboardResolver.resolveSynchronously(from: dragPasteboard) { url in
            library.resolveInternalCachedAssetID(for: url)
        }
        if syncPayload.hasInternalPayload {
            return false
        }
        if !syncPayload.externalFileURLs.isEmpty {
            onDropExternalInputs(syncPayload.externalFileURLs.map { .fileURL($0) }, override)
            return true
        }

        let pasteboardInputs = ClipboardCollector.extractInputs(from: dragPasteboard)
        if !pasteboardInputs.isEmpty {
            onDropExternalInputs(pasteboardInputs, override)
            return true
        }

        guard !providers.isEmpty else { return false }
        Task {
            let resolvedInputs = await Self.resolveAsyncProviders(providers)
            guard !resolvedInputs.isEmpty else { return }
            onDropExternalInputs(resolvedInputs, override)
        }
        return true
    }

    private static func resolveAsyncProviders(_ providers: [NSItemProvider]) async -> [CaptureInput] {
        var inputs: [CaptureInput] = []
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
               let url = await loadURL(provider, type: .fileURL),
               url.isFileURL {
                inputs.append(.fileURL(url))
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let url = await loadURL(provider, type: .url) {
                if url.isFileURL {
                    inputs.append(.fileURL(url))
                } else if WebBookmark.isWebURL(url) {
                    inputs.append(.webURL(url, title: nil, notes: nil))
                }
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
               let data = await loadData(provider, type: .image), !data.isEmpty {
                inputs.append(.imageData(data, suggestedName: "QuickstartDrop-\(UUID().uuidString.prefix(8)).png", sourceURL: nil))
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
               let text = await loadText(provider),
               let webURL = SocialPostURLParser.extractPostURL(from: text)
                ?? GitHubRepoURLParser.extractRepoURL(from: text)
                ?? WebURLParser.extractWebURL(from: text) {
                inputs.append(.webURL(webURL, title: nil, notes: nil))
            }
        }
        return inputs
    }

    private static func loadURL(_ provider: NSItemProvider, type: UTType) async -> URL? {
        await withCheckedContinuation { cont in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                if let url = item as? URL { cont.resume(returning: url) }
                else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) { cont.resume(returning: url) }
                else if let str = item as? String, let url = URL(string: str) { cont.resume(returning: url) }
                else { cont.resume(returning: nil) }
            }
        }
    }

    private static func loadData(_ provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { cont in
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                cont.resume(returning: data)
            }
        }
    }

    private static func loadText(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { cont in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let str = item as? String { cont.resume(returning: str) }
                else if let data = item as? Data, let str = String(data: data, encoding: .utf8) { cont.resume(returning: str) }
                else { cont.resume(returning: nil) }
            }
        }
    }
}

// MARK: - Staggered Reveal Helper

private struct StaggerRevealModifier: ViewModifier {
    let isVisible: Bool
    let animateOffset: Bool
    let animation: Animation

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1.0 : 0.0)
            .offset(y: (isVisible || !animateOffset) ? 0 : 8)
            .animation(animation, value: isVisible)
    }
}

// MARK: - Actionable Quickstart Entry Tile

private struct QuickstartEntryCard<Icon: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let title: String
    let subtitle: String
    let shortcut: String?
    let isProminent: Bool
    @ViewBuilder let icon: () -> Icon
    let action: () -> Void

    @State private var isHovered: Bool = false

    private var activeAccent: Color {
        CharkleTheme.accent(for: colorScheme, source: accentSource)
    }

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsOuter, style: .continuous)
        let iconShape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)

        let surfaceFill: Color = {
            if isHovered {
                return colorScheme == .dark
                    ? CharkleTheme.surfaceSubtleHover(for: colorScheme)
                    : CharkleTheme.surfaceElevated(for: colorScheme)
            }
            return CharkleTheme.surfaceElevated(for: colorScheme)
        }()

        let borderColor: Color = {
            if isHovered {
                return isProminent
                    ? CharkleTheme.accentBorder(for: colorScheme, source: accentSource)
                    : (colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.14))
            }
            if isProminent {
                return CharkleTheme.accentBorder(for: colorScheme, source: accentSource)
            }
            return colorScheme == .dark ? Color.white.opacity(0.085) : Color.black.opacity(0.08)
        }()

        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    ZStack {
                        iconShape
                            .fill(
                                isProminent
                                    ? CharkleTheme.accentSoft(for: colorScheme, source: accentSource)
                                    : CharkleTheme.surfaceSubtle(for: colorScheme)
                            )
                            .frame(width: 32, height: 32)
                        icon()
                    }

                    Spacer(minLength: 4)

                    if let shortcut, !shortcut.isEmpty {
                        Text(shortcut)
                            .font(CharkleTheme.text(.caption, weight: .medium, design: .monospaced))
                            .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                CharkleTheme.surfaceSubtle(for: colorScheme),
                                in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                            )
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(CharkleTheme.text(.body, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(subtitle)
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
            .background(surfaceFill, in: cardShape)
            .overlay(
                cardShape.strokeBorder(
                    borderColor,
                    lineWidth: (isHovered || reduceTransparency) ? 1.0 : CharkleTheme.hairlineWidth
                )
            )
            .shadow(
                color: Color.black.opacity(isHovered ? (colorScheme == .dark ? 0.24 : 0.08) : (colorScheme == .dark ? 0.14 : 0.03)),
                radius: isHovered ? 10 : 4,
                y: isHovered ? 4 : 2
            )
            .contentShape(cardShape)
        }
        .buttonStyle(CharkleTactileButtonStyle())
        .onHover { hovering in
            withAnimation(CharkleMotion.accessible(CharkleMotion.hoverPress, reduced: reduceMotion)) {
                isHovered = hovering
            }
        }
    }
}
