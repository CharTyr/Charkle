import AppKit
import CharkleCore
import SwiftUI

// MARK: - Calm Theme Mapping for Notes & Group Frames

public enum NoteStylePalette {
    public static func colors(for style: NoteStyle) -> (background: Color, foreground: Color, border: Color) {
        switch style {
        case .paper:
            return (Color(charkleHex: "#FFFFFF"), Color(charkleHex: "#1D1F23"), Color.black.opacity(0.09))
        case .ink:
            return (Color(charkleHex: "#1D1F24"), Color(charkleHex: "#F1F2F4"), Color.white.opacity(0.14))
        case .warm:
            return (Color(charkleHex: "#F7F0E4"), Color(charkleHex: "#392F22"), Color(charkleHex: "#C9B79C").opacity(0.45))
        case .sage:
            return (Color(charkleHex: "#E8F0EA"), Color(charkleHex: "#203227"), Color(charkleHex: "#9AB5A3").opacity(0.45))
        case .slate:
            return (Color(charkleHex: "#E9EEF3"), Color(charkleHex: "#1F2B36"), Color(charkleHex: "#9EB0C2").opacity(0.45))
        }
    }

    public static func label(for style: NoteStyle) -> String {
        switch style {
        case .paper: "纸白"
        case .ink: "墨黑"
        case .warm: "暖沙"
        case .sage: "鼠尾草"
        case .slate: "岩灰"
        }
    }
}

public enum GroupTintPalette {
    public static func accent(for tint: GroupTint) -> Color {
        switch tint {
        case .neutral: Color(charkleHex: "#7D838B")
        case .sand: Color(charkleHex: "#B5956B")
        case .sage: Color(charkleHex: "#6B8E76")
        case .slate: Color(charkleHex: "#627A94")
        case .terracotta: Color(charkleHex: "#BA6B55")
        case .ocean: Color(charkleHex: "#4D7E97")
        }
    }

    public static func label(for tint: GroupTint) -> String {
        switch tint {
        case .neutral: "中性灰"
        case .sand: "暖沙"
        case .sage: "青苔"
        case .slate: "板岩"
        case .terracotta: "陶土"
        case .ocean: "深海"
        }
    }
}

// MARK: - Board Palette Strip (Top Editorial Bar)

public struct BoardPaletteHeaderStrip: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let colors: [LabColor]
    public let onCopyHex: (String) -> Void
    public let onSearchColor: (String) -> Void

    @State private var copiedHex: String?
    @State private var copyResetTask: Task<Void, Never>?

    public init(
        colors: [LabColor],
        onCopyHex: @escaping (String) -> Void,
        onSearchColor: @escaping (String) -> Void
    ) {
        self.colors = colors
        self.onCopyHex = onCopyHex
        self.onSearchColor = onSearchColor
    }

    public var body: some View {
        if !colors.isEmpty {
            let chipRadius = CanvasSurface.Radius.chip
            let swatchRadius = CanvasSurface.Radius.concentricInner(outer: chipRadius, padding: 5)
            HStack(spacing: 6) {
                Text("板内色卡")
                    .font(CanvasSurface.text(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 2)

                ForEach(Array(colors.prefix(7).enumerated()), id: \.offset) { _, swatch in
                    let hex = swatch.hex.uppercased()
                    let isLight = Color.charkleIsLightHex(hex)
                    Button {
                        onCopyHex(hex)
                        withAnimation(CanvasMotion.accessible(CanvasMotion.microOvershoot, reduced: reduceMotion)) {
                            copiedHex = hex
                        }
                        copyResetTask?.cancel()
                        copyResetTask = Task {
                            try? await Task.sleep(for: .seconds(1.2))
                            guard !Task.isCancelled else { return }
                            if copiedHex == hex {
                                withAnimation(CanvasMotion.accessible(CanvasMotion.exitSm, reduced: reduceMotion)) {
                                    copiedHex = nil
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: swatchRadius, style: .continuous)
                                .fill(Color(charkleHex: hex))
                                .frame(width: 14, height: 14)
                                .overlay(
                                    RoundedRectangle(cornerRadius: swatchRadius, style: .continuous)
                                        .strokeBorder(
                                            isLight ? Color.black.opacity(0.14) : Color.white.opacity(0.22),
                                            lineWidth: CanvasSurface.hairlineWidth
                                        )
                                )
                            Text(copiedHex == hex ? "已复制" : hex)
                                .font(CanvasSurface.text(.caption, weight: .medium, design: .monospaced))
                                .foregroundStyle(.primary.opacity(0.84))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            CanvasSurface.elevated(for: colorScheme).opacity(0.88),
                            in: RoundedRectangle(cornerRadius: chipRadius, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: chipRadius, style: .continuous)
                                .strokeBorder(CanvasSurface.hairline(for: colorScheme), lineWidth: CanvasSurface.hairlineWidth)
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            onCopyHex(hex)
                        } label: {
                            Label("复制 \(hex)", systemImage: "doc.on.doc")
                        }
                        Button {
                            onSearchColor(hex)
                        } label: {
                            Label("按此色筛选", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                    .charkleTooltip("复制 \(hex)", group: "moodboard-palette", edge: .bottom)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .canvasLiquidGlass(in: Capsule(style: .continuous))
            .onDisappear {
                copyResetTask?.cancel()
                copyResetTask = nil
            }
        }
    }
}

// MARK: - Asset Node Card (Auto Editorial & Freeform)

struct BoardAssetNodeView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.charkleOverlayInteractionSuspended) private var isOverlayInteractionSuspended

    let node: BoardNode
    let asset: AssetRecord?
    let loader: ThumbnailImageLoader
    let isSelected: Bool
    let isSwapTarget: Bool
    let isAutoEditorial: Bool
    let isHoverSuspended: Bool
    let heroNamespace: Namespace.ID
    let onToggleHero: () -> Void
    let onTriggerSwap: () -> Void
    let onOpenQuickLook: () -> Void
    let onDoubleClick: () -> Void
    let onRevealInLibrary: () -> Void
    let onRevealInFinder: () -> Void
    let onOpenWithDefaultApp: () -> Void
    let onCopy: () -> Void
    let onCut: () -> Void
    let onPaste: () -> Void
    let onRotateBy: (Double) -> Void
    let onResetRotation: () -> Void
    let onFlipHorizontal: () -> Void
    let onFlipVertical: () -> Void
    let onSmartFocusSubject: () -> Void
    let onSemanticCropPrompt: () -> Void
    let onVisualMatchCrop: () -> Void
    let onCleanContentCrop: () -> Void
    let onPinpointAnnotate: () -> Void
    let onResetCrop: () -> Void
    let onToggleLock: () -> Void
    let onDelete: () -> Void

    @State private var isHovered: Bool = false

    private var weight: Int {
        if case .assetRef(_, _, let w, _) = node.kind { return w }
        return 1
    }

    private var crop: NormalizedCropRect? {
        if case .assetRef(_, let c, _, _) = node.kind { return c }
        return nil
    }

    private let outerRadius: CGFloat = CanvasSurface.Radius.cardOuter
    private let badgeInset: CGFloat = 6
    private var innerBadgeRadius: CGFloat {
        CanvasSurface.Radius.concentricInner(outer: outerRadius, padding: badgeInset)
    }

    private var hoverDisabled: Bool {
        isHoverSuspended || isOverlayInteractionSuspended
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
        let effectiveHovered = isHovered && !hoverDisabled
        ZStack {
            if let asset {
                AssetThumbnailSurface(
                    asset: asset,
                    loader: loader,
                    tier: weight >= 2 ? .preview1400 : .grid520,
                    cornerRadius: outerRadius,
                    isHovered: effectiveHovered,
                    crop: crop,
                    enableHoverPlayback: !hoverDisabled
                )
                .scaleEffect(
                    x: node.flipHorizontal ? -1 : 1,
                    y: node.flipVertical ? -1 : 1
                )
                .matchedGeometryEffect(id: "board-\(node.id.uuidString)", in: heroNamespace)
                .onTapGesture(count: 2, perform: onDoubleClick)
            } else {
                ZStack {
                    CanvasSurface.subtleCard(for: colorScheme)
                    VStack(spacing: 6) {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.system(size: 18))
                            .foregroundStyle(.secondary)
                        Text("素材不可用")
                            .font(CanvasSurface.text(.caption))
                            .foregroundStyle(.secondary)
                    }
                }
                .clipShape(shape)
            }

            // Hover quick controls (clean, restrained, never permanent clutter)
            if effectiveHovered || isSwapTarget {
                VStack {
                    HStack(spacing: 6) {
                        if weight >= 2 || isAutoEditorial {
                            Button(action: onToggleHero) {
                                HStack(spacing: 3) {
                                    Image(systemName: weight >= 2 ? "star.fill" : "star")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text(weight >= 2 ? "主图 2×" : "设为主图")
                                        .font(CanvasSurface.text(.caption, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(
                                    weight >= 2 ? Color.accentColor : Color.black.opacity(0.58),
                                    in: RoundedRectangle(cornerRadius: innerBadgeRadius, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                            .charkleTooltip("主图 2× 权重", group: "moodboard-node-actions", edge: .top)
                        }

                        Spacer(minLength: 4)

                        Button(action: onTriggerSwap) {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("替换")
                                    .font(CanvasSurface.text(.caption, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(
                                isSwapTarget ? Color.accentColor : Color.black.opacity(0.58),
                                in: RoundedRectangle(cornerRadius: innerBadgeRadius, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .charkleTooltip("替换素材", group: "moodboard-node-actions", edge: .top)
                    }
                    .padding(badgeInset)

                    Spacer()

                    HStack {
                        if node.isLocked {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .padding(5)
                                .background(Color.black.opacity(0.52), in: Circle())
                        }
                        if let crop, crop != .full {
                            Button(action: onResetCrop) {
                                HStack(spacing: 3) {
                                    Image(systemName: "viewfinder")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text("还原取景")
                                        .font(CanvasSurface.text(.caption, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.58), in: RoundedRectangle(cornerRadius: innerBadgeRadius, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .charkleTooltip("还原完整画面", group: "moodboard-node-actions", edge: .top)
                        }
                        Spacer()
                        if asset != nil {
                            Button(action: onOpenQuickLook) {
                                Image(systemName: asset?.isExternalWebLink == true ? "safari" : "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(5)
                                    .background(Color.black.opacity(0.54), in: RoundedRectangle(cornerRadius: innerBadgeRadius, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(asset?.isExternalWebLink == true ? "在浏览器中打开" : "快速预览")
                            .charkleTooltip(
                                asset?.isExternalWebLink == true ? "在浏览器中打开" : "快速预览",
                                group: "moodboard-node-actions",
                                edge: .top
                            )
                        }
                    }
                    .padding(badgeInset)
                }
                .transition(.opacity)
            }
        }
        .background(CanvasSurface.subtleCard(for: colorScheme), in: shape)
        .overlay {
            if isSwapTarget {
                shape.strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [6, 4]))
            } else if isSelected {
                shape.strokeBorder(Color.accentColor, lineWidth: 2.5)
            } else {
                shape.strokeBorder(CanvasSurface.hairline(for: colorScheme), lineWidth: CanvasSurface.hairlineWidth)
            }
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.26 : 0.075),
            radius: isSelected ? 10 : 4,
            y: isSelected ? 4 : 2
        )
        .contentShape(shape)
        .onHover { hovering in
            let next = hoverDisabled ? false : hovering
            guard isHovered != next else { return }
            withAnimation(CanvasMotion.accessible(CanvasMotion.hoverPress, reduced: reduceMotion)) {
                isHovered = next
            }
        }
        .onChange(of: hoverDisabled) { _, disabled in
            if disabled && isHovered {
                isHovered = false
            }
        }
        .contextMenu {
            if let asset {
                Button {
                    onOpenQuickLook()
                } label: {
                    Label(
                        asset.isExternalWebLink ? "在浏览器中打开" : "快速预览",
                        systemImage: asset.isExternalWebLink ? "safari" : "eye"
                    )
                }
                Button {
                    onRevealInLibrary()
                } label: {
                    Label("在素材库中定位", systemImage: "scope")
                }
                Button {
                    onRevealInFinder()
                } label: {
                    Label("在访达中显示", systemImage: "folder")
                }
                Button(action: onOpenWithDefaultApp) {
                    Label("用默认应用打开", systemImage: "arrow.up.right.square")
                }
                Divider()
            }

            Button {
                onTriggerSwap()
            } label: {
                Label("替换素材…", systemImage: "arrow.triangle.2.circlepath")
            }

            if asset != nil {
                Menu {
                    Button {
                        onSmartFocusSubject()
                    } label: {
                        Label("聚焦主体", systemImage: "viewfinder")
                    }
                    Button {
                        onSemanticCropPrompt()
                    } label: {
                        Label("语义裁切…", systemImage: "text.viewfinder")
                    }
                    Button {
                        onVisualMatchCrop()
                    } label: {
                        Label("按参考图裁切…", systemImage: "photo.on.rectangle.angled")
                    }
                    Button {
                        onCleanContentCrop()
                    } label: {
                        Label("自动裁净", systemImage: "crop")
                    }
                    Divider()
                    Button {
                        onPinpointAnnotate()
                    } label: {
                        Label("指向批注…", systemImage: "scope")
                    }
                    if let crop, crop != .full {
                        Divider()
                        Button {
                            onResetCrop()
                        } label: {
                            Label("还原完整画面", systemImage: "arrow.uturn.backward")
                        }
                    }
                } label: {
                    Label("智能取景与标注", systemImage: "viewfinder.circle")
                }
            }

            Menu {
                Button {
                    onRotateBy(90)
                } label: {
                    Label("顺时针旋转 90°", systemImage: "rotate.right")
                }
                Button {
                    onRotateBy(-90)
                } label: {
                    Label("逆时针旋转 90°", systemImage: "rotate.left")
                }
                if abs(node.rotationDegrees) > 0.1 {
                    Button {
                        onResetRotation()
                    } label: {
                        Label("重置角度", systemImage: "arrow.counterclockwise")
                    }
                }
                Divider()
                Button {
                    onFlipHorizontal()
                } label: {
                    Label(
                        "水平翻转",
                        systemImage: node.flipHorizontal
                            ? "checkmark"
                            : "arrow.left.and.right.righttriangle.left.righttriangle.right"
                    )
                }
                Button {
                    onFlipVertical()
                } label: {
                    Label(
                        "垂直翻转",
                        systemImage: node.flipVertical
                            ? "checkmark"
                            : "arrow.up.and.down.righttriangle.up.righttriangle.down"
                    )
                }
            } label: {
                Label("变换", systemImage: "rotate.right")
            }

            Divider()

            if asset != nil {
                Button {
                    onCopy()
                } label: {
                    Label("拷贝", systemImage: "doc.on.doc")
                }
                Button {
                    onCut()
                } label: {
                    Label("剪切", systemImage: "scissors")
                }
            }
            Button {
                onPaste()
            } label: {
                Label("粘贴", systemImage: "doc.on.clipboard")
            }

            Divider()

            Button {
                onToggleHero()
            } label: {
                Label("主图 2× 权重", systemImage: weight >= 2 ? "checkmark" : "star")
            }
            Button {
                onToggleLock()
            } label: {
                Label(node.isLocked ? "解锁位置" : "锁定位置", systemImage: node.isLocked ? "lock.open" : "lock")
            }

            Divider()

            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("从情绪板移除", systemImage: "trash")
            }
        }
    }
}

// MARK: - Editable Note Card Node (5 Calm Themes)

struct BoardNoteNodeView: View {
    private enum FocusField: Hashable {
        case title
        case body
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.charkleOverlayInteractionSuspended) private var isOverlayInteractionSuspended

    let node: BoardNode
    let title: String?
    let text: String
    let style: NoteStyle
    let fontSize: Double
    let isSelected: Bool
    let isHoverSuspended: Bool
    let onUpdate: (String?, String, NoteStyle, Double) -> Void
    let onDelete: () -> Void

    private var hoverDisabled: Bool {
        isHoverSuspended || isOverlayInteractionSuspended
    }

    @State private var draftTitle: String = ""
    @State private var draftText: String = ""
    @State private var lastCommittedTitle: String? = nil
    @State private var lastCommittedText: String? = nil
    @State private var isHovered: Bool = false
    @State private var commitTask: Task<Void, Never>?
    @FocusState private var focusedField: FocusField?

    private func scheduleTextCommit() {
        commitTask?.cancel()
        commitTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            flushDraftIfDirty()
        }
    }

    private func flushDraftIfDirty() {
        commitTask?.cancel()
        commitTask = nil
        let normalizedTitle = draftTitle.isEmpty ? nil : draftTitle
        if normalizedTitle != title || draftText != text {
            lastCommittedTitle = normalizedTitle
            lastCommittedText = draftText
            onUpdate(normalizedTitle, draftText, style, fontSize)
        }
    }

    private func commitStyleChange(style nextStyle: NoteStyle, fontSize nextSize: Double) {
        commitTask?.cancel()
        commitTask = nil
        let normalizedTitle = draftTitle.isEmpty ? nil : draftTitle
        lastCommittedTitle = normalizedTitle
        lastCommittedText = draftText
        onUpdate(normalizedTitle, draftText, nextStyle, nextSize)
    }

    var body: some View {
        let palette = NoteStylePalette.colors(for: style)
        let shape = RoundedRectangle(cornerRadius: CanvasSurface.Radius.cardOuter, style: .continuous)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("标题", text: $draftTitle)
                    .textFieldStyle(.plain)
                    .focused($focusedField, equals: .title)
                    .font(.system(size: max(13, fontSize), weight: .semibold))
                    .foregroundStyle(palette.foreground)
                    .frame(minWidth: 64)
                    .layoutPriority(1)
                    .onChange(of: draftTitle) { _, newValue in
                        if newValue != (title ?? "") {
                            scheduleTextCommit()
                        }
                    }

                if (isHovered && !hoverDisabled) || isSelected {
                    HStack(spacing: 3) {
                        ForEach(NoteStyle.allCases, id: \.self) { candidate in
                            let c = NoteStylePalette.colors(for: candidate)
                            Button {
                                commitStyleChange(style: candidate, fontSize: fontSize)
                            } label: {
                                Circle()
                                    .fill(c.background)
                                    .frame(width: 10, height: 10)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(
                                                candidate == style ? Color.accentColor : c.foreground.opacity(0.3),
                                                lineWidth: candidate == style ? 1.5 : CanvasSurface.hairlineWidth
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(NoteStylePalette.label(for: candidate))
                            .charkleTooltip(NoteStylePalette.label(for: candidate), group: "moodboard-note-style", edge: .top)
                        }
                    }
                    .fixedSize()
                    .transition(.opacity)
                }
            }

            Divider()
                .overlay(palette.foreground.opacity(0.10))

            TextEditor(text: $draftText)
                .focused($focusedField, equals: .body)
                .font(.system(size: max(11, fontSize - 1)))
                .foregroundStyle(palette.foreground.opacity(0.90))
                .scrollContentBackground(.hidden)
                .scrollIndicators(.hidden)
                .background(Color.clear)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: draftText) { _, newValue in
                    if newValue != text {
                        scheduleTextCommit()
                    }
                }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.background, in: shape)
        .overlay(
            shape.strokeBorder(
                isSelected ? Color.accentColor : palette.border,
                lineWidth: isSelected ? 2 : CanvasSurface.hairlineWidth
            )
        )
        .shadow(color: Color.black.opacity(0.08), radius: 8, y: 3)
        .onAppear {
            draftTitle = title ?? ""
            draftText = text
            lastCommittedTitle = title
            lastCommittedText = text
        }
        .onDisappear {
            flushDraftIfDirty()
        }
        .onReceive(NotificationCenter.default.publisher(for: MoodboardCanvasNotifications.willCheckUnsavedChanges)) { _ in
            flushDraftIfDirty()
        }
        .onChange(of: focusedField) { _, nextFocus in
            if nextFocus == nil {
                flushDraftIfDirty()
            }
        }
        .onChange(of: title) { _, newVal in
            let target = newVal ?? ""
            if newVal != lastCommittedTitle {
                // External mutation (Undo/Redo/reload): cancel any pending stale debounce commit
                commitTask?.cancel()
                commitTask = nil
                lastCommittedTitle = newVal
                if draftTitle != target { draftTitle = target }
            } else if commitTask == nil && draftTitle != target {
                draftTitle = target
            }
        }
        .onChange(of: text) { _, newVal in
            if newVal != lastCommittedText {
                // External mutation (Undo/Redo/reload): cancel any pending stale debounce commit
                commitTask?.cancel()
                commitTask = nil
                lastCommittedText = newVal
                if draftText != newVal { draftText = newVal }
            } else if commitTask == nil && draftText != newVal {
                draftText = newVal
            }
        }
        .onHover { hovering in
            let next = hoverDisabled ? false : hovering
            guard isHovered != next else { return }
            withAnimation(CanvasMotion.accessible(CanvasMotion.hoverPress, reduced: reduceMotion)) {
                isHovered = next
            }
        }
        .onChange(of: hoverDisabled) { _, disabled in
            if disabled && isHovered {
                isHovered = false
            }
        }
        .contextMenu {
            Menu {
                ForEach(NoteStyle.allCases, id: \.self) { s in
                    Button {
                        commitStyleChange(style: s, fontSize: fontSize)
                    } label: {
                        if s == style {
                            Label(NoteStylePalette.label(for: s), systemImage: "checkmark")
                        } else {
                            Text(NoteStylePalette.label(for: s))
                        }
                    }
                }
            } label: {
                Label("主题", systemImage: "paintpalette")
            }
            Menu {
                ForEach([12.0, 14.0, 16.0, 20.0], id: \.self) { size in
                    Button {
                        commitStyleChange(style: style, fontSize: size)
                    } label: {
                        if abs(fontSize - size) < 0.5 {
                            Label("\(Int(size)) pt", systemImage: "checkmark")
                        } else {
                            Text("\(Int(size)) pt")
                        }
                    }
                }
            } label: {
                Label("字号", systemImage: "textformat.size")
            }
            Divider()
            Button(role: .destructive) {
                commitTask?.cancel()
                commitTask = nil
                onDelete()
            } label: {
                Label("删除便签", systemImage: "trash")
            }
        }
    }
}

// MARK: - Smart Auto-Layout Group Frame Node

struct BoardGroupFrameView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.charkleOverlayInteractionSuspended) private var isOverlayInteractionSuspended

    let title: String
    let tint: GroupTint
    let itemCount: Int
    let isSelected: Bool
    let isHoverSuspended: Bool
    let onUpdate: (String, GroupTint) -> Void
    let onReflowInside: () -> Void
    let onDelete: () -> Void

    private var hoverDisabled: Bool {
        isHoverSuspended || isOverlayInteractionSuspended
    }

    @State private var draftTitle: String = ""
    @State private var lastCommittedTitle: String? = nil
    @State private var isHovered: Bool = false
    @State private var commitTask: Task<Void, Never>?
    @FocusState private var isEditingTitle: Bool

    private func scheduleTitleCommit() {
        commitTask?.cancel()
        commitTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            flushTitleIfDirty()
        }
    }

    private func flushTitleIfDirty() {
        commitTask?.cancel()
        commitTask = nil
        if draftTitle != title {
            lastCommittedTitle = draftTitle
            onUpdate(draftTitle, tint)
        }
    }

    private func commitTintChange(_ nextTint: GroupTint) {
        commitTask?.cancel()
        commitTask = nil
        lastCommittedTitle = draftTitle
        onUpdate(draftTitle, nextTint)
    }

    var body: some View {
        let accent = GroupTintPalette.accent(for: tint)
        let shape = RoundedRectangle(cornerRadius: CanvasSurface.Radius.cardOuter, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(accent)

                if itemCount > 0 {
                    Text("\(itemCount)")
                        .font(CanvasSurface.text(.caption, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .padding(.trailing, 2)
                }

                TextField("分组名称", text: $draftTitle)
                    .textFieldStyle(.plain)
                    .focused($isEditingTitle)
                    .font(CanvasSurface.text(.caption, weight: .semibold))
                    .foregroundStyle(accent.opacity(colorScheme == .dark ? 0.96 : 0.92))
                    .onChange(of: draftTitle) { _, newValue in
                        if newValue != title {
                            scheduleTitleCommit()
                        }
                    }

                Spacer()

                if (isHovered && !hoverDisabled) || isSelected {
                    HStack(spacing: 6) {
                        if itemCount > 0 {
                            Button(action: onReflowInside) {
                                HStack(spacing: 3) {
                                    Image(systemName: "rectangle.3.group")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text("整理")
                                        .font(CanvasSurface.text(.caption, weight: .semibold))
                                }
                                .foregroundStyle(accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(accent.opacity(0.14), in: Capsule(style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .charkleTooltip("整理框内素材", group: "moodboard-group-actions", edge: .top)
                        }

                        HStack(spacing: 4) {
                            ForEach(GroupTint.allCases, id: \.self) { candidate in
                                Button {
                                    commitTintChange(candidate)
                                } label: {
                                    Circle()
                                        .fill(GroupTintPalette.accent(for: candidate))
                                        .frame(width: 9, height: 9)
                                        .overlay(
                                            Circle().strokeBorder(Color.white.opacity(candidate == tint ? 0.9 : 0.0), lineWidth: 1.5)
                                        )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(GroupTintPalette.label(for: candidate))
                                .charkleTooltip(GroupTintPalette.label(for: candidate), group: "moodboard-group-actions", edge: .top)
                            }
                        }
                    }
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(accent.opacity(colorScheme == .dark ? 0.12 : 0.07))

            Spacer()
        }
        .background(accent.opacity(colorScheme == .dark ? 0.05 : 0.03), in: shape)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                isSelected ? Color.accentColor : accent.opacity(0.62),
                lineWidth: isSelected ? 1.8 : 1.15
            )
        )
        .onAppear {
            draftTitle = title
            lastCommittedTitle = title
        }
        .onDisappear { flushTitleIfDirty() }
        .onReceive(NotificationCenter.default.publisher(for: MoodboardCanvasNotifications.willCheckUnsavedChanges)) { _ in
            flushTitleIfDirty()
        }
        .onChange(of: isEditingTitle) { _, editing in
            if !editing { flushTitleIfDirty() }
        }
        .onChange(of: title) { _, newVal in
            if newVal != lastCommittedTitle {
                commitTask?.cancel()
                commitTask = nil
                lastCommittedTitle = newVal
                if draftTitle != newVal { draftTitle = newVal }
            } else if commitTask == nil && draftTitle != newVal {
                draftTitle = newVal
            }
        }
        .onHover { hovering in
            let next = hoverDisabled ? false : hovering
            guard isHovered != next else { return }
            withAnimation(CanvasMotion.accessible(CanvasMotion.hoverPress, reduced: reduceMotion)) {
                isHovered = next
            }
        }
        .onChange(of: hoverDisabled) { _, disabled in
            if disabled && isHovered {
                isHovered = false
            }
        }
        .contextMenu {
            if itemCount > 0 {
                Button {
                    onReflowInside()
                } label: {
                    Label("整理框内素材", systemImage: "rectangle.3.group")
                }
            }
            Menu {
                ForEach(GroupTint.allCases, id: \.self) { t in
                    Button {
                        commitTintChange(t)
                    } label: {
                        if t == tint {
                            Label(GroupTintPalette.label(for: t), systemImage: "checkmark")
                        } else {
                            Text(GroupTintPalette.label(for: t))
                        }
                    }
                }
            } label: {
                Label("分组颜色", systemImage: "paintpalette")
            }
            Divider()
            Button(role: .destructive) {
                commitTask?.cancel()
                commitTask = nil
                onDelete()
            } label: {
                Label("解散分组框", systemImage: "trash")
            }
        }
    }
}

// MARK: - On-Canvas Palette Strip Node

struct BoardPaletteStripNodeView: View {
    @Environment(\.colorScheme) private var colorScheme

    let colors: [LabColor]
    let autoSync: Bool
    let isSelected: Bool
    let onCopyHex: (String) -> Void
    let onSearchColor: (String) -> Void
    let onToggleAutoSync: () -> Void
    let onDelete: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CanvasSurface.Radius.cardOuter, style: .continuous)
        let swatches = colors.isEmpty ? [LabColor.fromHex("#8B95A1"), LabColor.fromHex("#C8B8A6"), LabColor.fromHex("#4F5D6B")] : colors

        HStack(spacing: 0) {
            ForEach(Array(swatches.enumerated()), id: \.offset) { _, swatch in
                let hex = swatch.hex.uppercased()
                let isLight = Color.charkleIsLightHex(hex)
                Button {
                    onCopyHex(hex)
                } label: {
                    ZStack(alignment: .bottomLeading) {
                        Color(charkleHex: hex)
                        Text(hex)
                            .font(CanvasSurface.text(.caption, weight: .semibold, design: .monospaced))
                            .foregroundStyle(isLight ? Color.black.opacity(0.76) : Color.white.opacity(0.88))
                            .padding(8)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        onCopyHex(hex)
                    } label: {
                        Label("复制 \(hex)", systemImage: "doc.on.doc")
                    }
                    Button {
                        onSearchColor(hex)
                    } label: {
                        Label("按此色筛选", systemImage: "line.3.horizontal.decrease.circle")
                    }
                    Divider()
                    Button {
                        onToggleAutoSync()
                    } label: {
                        if autoSync {
                            Label("自动同步画板配色", systemImage: "checkmark")
                        } else {
                            Text("自动同步画板配色")
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Label("移除色卡条", systemImage: "trash")
                    }
                }
                .charkleTooltip("复制 \(hex)", group: "moodboard-palette", edge: .top)
            }
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                isSelected ? Color.accentColor : CanvasSurface.hairline(for: colorScheme),
                lineWidth: isSelected ? 2.5 : CanvasSurface.hairlineWidth
            )
        )
        .shadow(color: Color.black.opacity(0.08), radius: 8, y: 3)
        .contextMenu {
            Button {
                onToggleAutoSync()
            } label: {
                if autoSync {
                    Label("自动同步画板配色", systemImage: "checkmark")
                } else {
                    Text("自动同步画板配色")
                }
            }
            Divider()
            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("移除色卡条", systemImage: "trash")
            }
        }
    }
}
