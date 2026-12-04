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
        case .warm: "暖米"
        case .sage: "鼠尾草"
        case .slate: "石板蓝"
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
        case .sand: "砂岩"
        case .sage: "苔绿"
        case .slate: "石青"
        case .terracotta: "陶土"
        case .ocean: "海蓝"
        }
    }
}

// MARK: - FigJam-Style Hollow Section Hit Shape (Header + Border Ring Only)

/// Even-odd hit shape covering the group frame's top header strip and outer border band,
/// leaving the interior empty so users can start marquee selections right inside a group frame.
nonisolated struct GroupFrameHitShape: Shape {
    var headerHeight: CGFloat = 38
    var borderWidth: CGFloat = 12

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        let innerX = rect.minX + borderWidth
        let innerY = rect.minY + headerHeight
        let innerW = rect.width - borderWidth * 2
        let innerH = rect.height - headerHeight - borderWidth
        if innerW > 4, innerH > 4 {
            path.addRect(CGRect(x: innerX, y: innerY, width: innerW, height: innerH))
        }
        return path
    }
}

// MARK: - Board Palette Strip (Top Editorial Bar)

public struct BoardPaletteHeaderStrip: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let colors: [LabColor]
    public let maxVisibleCount: Int
    public let onCopyHex: (String) -> Void
    public let onSearchColor: (String) -> Void

    @State private var copiedHex: String?
    @State private var copyResetTask: Task<Void, Never>?

    public init(
        colors: [LabColor],
        maxVisibleCount: Int = 7,
        onCopyHex: @escaping (String) -> Void,
        onSearchColor: @escaping (String) -> Void
    ) {
        self.colors = colors
        self.maxVisibleCount = maxVisibleCount
        self.onCopyHex = onCopyHex
        self.onSearchColor = onSearchColor
    }

    public var body: some View {
        let visibleSwatches = Array(colors.prefix(max(0, maxVisibleCount)))
        if !visibleSwatches.isEmpty {
            let chipRadius = CanvasSurface.Radius.chip
            let swatchRadius = CanvasSurface.Radius.concentricInner(outer: chipRadius, padding: 5)
            HStack(spacing: 6) {
                Text("板内色卡")
                    .font(CanvasSurface.text(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 2)

                ForEach(Array(visibleSwatches.enumerated()), id: \.offset) { _, swatch in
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
                                .lineLimit(1)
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
            .padding(.vertical, 5)
            .canvasLiquidGlass(in: Capsule(style: .continuous))
            .onDisappear {
                copyResetTask?.cancel()
                copyResetTask = nil
            }
        }
    }
}

// MARK: - Asset Node Card (Tactile Photo Sheet with Calm Hover Etiquette & Semantic LOD)

struct BoardAssetNodeView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.charkleOverlayInteractionSuspended) private var isOverlayInteractionSuspended

    let node: BoardNode
    let asset: AssetRecord?
    let loader: ThumbnailImageLoader
    let isSelected: Bool
    let isSwapTarget: Bool
    let isHoverSuspended: Bool
    let lodTier: FreeformZoomLOD
    let hoverState: FreeformHoverState
    let heroNamespace: Namespace.ID
    let onTriggerSwap: () -> Void
    let onOpenQuickLook: () -> Void
    let onDoubleClick: () -> Void
    let onRevealInLibrary: () -> Void
    let onRevealInFinder: () -> Void
    let onOpenWithDefaultApp: () -> Void
    let onCopy: () -> Void
    let onCut: () -> Void
    let onPaste: () -> Void
    let onDuplicate: () -> Void
    let onGroupSelection: () -> Void
    let onMoveLayer: (BoardLayerMove) -> Void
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
    @State private var hoverDwellTask: Task<Void, Never>?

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
        isHoverSuspended || isOverlayInteractionSuspended || hoverState.isActivelyPanning || lodTier == .far
    }

    private var resolvedTier: ThumbnailTier {
        // Request `.preview1400` when zoomed in or when Retina screen long-edge exceeds `520 * 1.15`
        let longSide = max(node.frame.width, node.frame.height)
        let retinaPixels = longSide * (lodTier == .near ? 3.6 : 2.0)
        if weight >= 2 || lodTier == .near || retinaPixels > 598 {
            return .preview1400
        }
        return .grid520
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
        let effectiveHovered = isHovered && !hoverDisabled
        let contactAlpha = colorScheme == .dark ? 0.36 : 0.09
        let ambientAlpha = colorScheme == .dark ? (isSelected ? 0.38 : 0.24) : (isSelected ? 0.13 : 0.065)

        ZStack {
            if let asset {
                AssetThumbnailSurface(
                    asset: asset,
                    loader: loader,
                    tier: resolvedTier,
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

            // Quiet persistent lock mark (hidden only in far overview LOD)
            if node.isLocked && lodTier != .far && !effectiveHovered && !isSwapTarget {
                VStack {
                    Spacer()
                    HStack {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(5)
                            .background(Color.black.opacity(0.46), in: Circle())
                        Spacer()
                    }
                    .padding(badgeInset)
                }
                .allowsHitTesting(false)
            }

            // Calm dwell hover controls (never flash during pan or fast cursor sweeps)
            if effectiveHovered || isSwapTarget {
                VStack {
                    HStack(spacing: 6) {
                        Spacer(minLength: 4)
                        Button(action: onTriggerSwap) {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 10, weight: .semibold))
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
                        .accessibilityLabel("替换素材")
                        .charkleTooltip("替换素材", group: "moodboard-node-actions", edge: .top)
                    }
                    .padding(badgeInset)

                    Spacer()

                    HStack {
                        if node.isLocked {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(5)
                                .background(Color.black.opacity(0.54), in: Circle())
                        }
                        if let crop, crop != .full {
                            Button(action: onResetCrop) {
                                HStack(spacing: 3) {
                                    Image(systemName: "viewfinder")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text("还原取景")
                                        .font(CanvasSurface.text(.caption, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.58), in: RoundedRectangle(cornerRadius: innerBadgeRadius, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("还原完整画面")
                            .charkleTooltip("还原完整画面", group: "moodboard-node-actions", edge: .top)
                        }
                        Spacer()
                        if asset != nil {
                            Button(action: onOpenQuickLook) {
                                Image(systemName: asset?.isExternalWebLink == true ? "safari" : "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 10, weight: .semibold))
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
        .background {
            // Dual paper shadow placed strictly on the backing shape (ambient layer dropped in far LOD for 120Hz)
            shape
                .fill(CanvasSurface.subtleCard(for: colorScheme))
                .shadow(color: Color.black.opacity(contactAlpha), radius: 1.5, y: 0.75)
                .shadow(
                    color: lodTier == .far ? .clear : Color.black.opacity(ambientAlpha),
                    radius: isSelected ? 12 : 6,
                    y: isSelected ? 5 : 2.5
                )
        }
        .overlay {
            if isSwapTarget {
                shape.strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            } else if !isSelected {
                shape.strokeBorder(CanvasSurface.hairline(for: colorScheme), lineWidth: CanvasSurface.hairlineWidth)
            }
        }
        .contentShape(shape)
        .onHover { hovering in
            hoverDwellTask?.cancel()
            hoverDwellTask = nil
            if !hovering || hoverDisabled {
                if isHovered {
                    withAnimation(CanvasMotion.accessible(CanvasMotion.exitSm, reduced: reduceMotion)) {
                        isHovered = false
                    }
                }
                return
            }
            // Brief 130ms dwell so briskly sweeping the pointer across the board never flashes badges
            hoverDwellTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(130))
                guard !Task.isCancelled, !hoverDisabled else { return }
                withAnimation(CanvasMotion.accessible(CanvasMotion.hoverPress, reduced: reduceMotion)) {
                    isHovered = true
                }
            }
        }
        .onChange(of: hoverDisabled) { _, disabled in
            if disabled {
                hoverDwellTask?.cancel()
                hoverDwellTask = nil
                if isHovered { isHovered = false }
            }
        }
        .onDisappear {
            hoverDwellTask?.cancel()
            hoverDwellTask = nil
        }
        .contextMenu {
            if let asset {
                Button(action: onOpenQuickLook) {
                    Label(
                        asset.isExternalWebLink ? "在浏览器中打开" : "快速预览",
                        systemImage: asset.isExternalWebLink ? "safari" : "eye"
                    )
                }
                Button(action: onRevealInLibrary) {
                    Label("在素材库中定位", systemImage: "scope")
                }
                Button(action: onRevealInFinder) {
                    Label("在访达中显示", systemImage: "folder")
                }
                Button(action: onOpenWithDefaultApp) {
                    Label("用默认应用打开", systemImage: "arrow.up.right.square")
                }
                Divider()
            }

            Button(action: onTriggerSwap) {
                Label("替换素材…", systemImage: "arrow.triangle.2.circlepath")
            }

            if asset != nil {
                Menu {
                    Button(action: onSmartFocusSubject) {
                        Label("聚焦主体", systemImage: "viewfinder")
                    }
                    Button(action: onSemanticCropPrompt) {
                        Label("语义裁切…", systemImage: "text.viewfinder")
                    }
                    Button(action: onVisualMatchCrop) {
                        Label("按参考图裁切…", systemImage: "photo.on.rectangle.angled")
                    }
                    Button(action: onCleanContentCrop) {
                        Label("自动裁净", systemImage: "crop")
                    }
                    Divider()
                    Button(action: onPinpointAnnotate) {
                        Label("指向批注…", systemImage: "scope")
                    }
                    if let crop, crop != .full {
                        Divider()
                        Button(action: onResetCrop) {
                            Label("还原完整画面", systemImage: "arrow.uturn.backward")
                        }
                    }
                } label: {
                    Label("智能取景与标注", systemImage: "viewfinder.circle")
                }
            }

            Menu {
                Button { onRotateBy(90) } label: {
                    Label("顺时针旋转 90°", systemImage: "rotate.right")
                }
                Button { onRotateBy(-90) } label: {
                    Label("逆时针旋转 90°", systemImage: "rotate.left")
                }
                if abs(node.rotationDegrees) > 0.1 {
                    Button(action: onResetRotation) {
                        Label("重置角度", systemImage: "arrow.counterclockwise")
                    }
                }
                Divider()
                Button(action: onFlipHorizontal) {
                    Label(
                        "水平翻转",
                        systemImage: node.flipHorizontal
                            ? "checkmark"
                            : "arrow.left.and.right.righttriangle.left.righttriangle.right"
                    )
                }
                Button(action: onFlipVertical) {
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

            Menu {
                Button { onMoveLayer(.front) } label: { Label("置于顶层", systemImage: "square.3.layers.3d.top.filled") }
                Button { onMoveLayer(.forward) } label: { Label("上移一层", systemImage: "chevron.up.square") }
                Button { onMoveLayer(.backward) } label: { Label("下移一层", systemImage: "chevron.down.square") }
                Button { onMoveLayer(.back) } label: { Label("置于底层", systemImage: "square.3.layers.3d.bottom.filled") }
            } label: {
                Label("图层层级", systemImage: "square.3.layers.3d")
            }

            Divider()

            Button(action: onCopy) {
                Label("拷贝", systemImage: "doc.on.doc")
            }
            Button(action: onCut) {
                Label("剪切", systemImage: "scissors")
            }
            Button(action: onDuplicate) {
                Label("复制副本", systemImage: "plus.square.on.square")
            }
            Button(action: onPaste) {
                Label("粘贴", systemImage: "doc.on.clipboard")
            }

            Divider()

            Button(action: onGroupSelection) {
                Label("编组分框", systemImage: "rectangle.dashed")
            }
            Button(action: onToggleLock) {
                Label(node.isLocked ? "解锁位置" : "锁定位置", systemImage: node.isLocked ? "lock.open" : "lock")
            }

            Divider()

            Button(role: .destructive, action: onDelete) {
                Label("从情绪板移除", systemImage: "trash")
            }
            .disabled(node.isLocked)
        }
    }
}

// MARK: - Object-First Note Card Node (Pure Vector Text at Rest, Screen-Space Overlay on Edit)

struct BoardNoteNodeView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.charkleOverlayInteractionSuspended) private var isOverlayInteractionSuspended

    let node: BoardNode
    let title: String?
    let text: String
    let style: NoteStyle
    let fontSize: Double
    let isSelected: Bool
    let isBeingEdited: Bool
    let isHoverSuspended: Bool
    let lodTier: FreeformZoomLOD
    let hoverState: FreeformHoverState
    let onBeginEditing: () -> Void
    let onUpdateStyle: (NoteStyle, Double) -> Void
    let onCopy: () -> Void
    let onCut: () -> Void
    let onDuplicate: () -> Void
    let onMoveLayer: (BoardLayerMove) -> Void
    let onToggleLock: () -> Void
    let onDelete: () -> Void

    @State private var isHovered: Bool = false

    private var hoverDisabled: Bool {
        isHoverSuspended || isOverlayInteractionSuspended || hoverState.isActivelyPanning || lodTier == .far
    }

    var body: some View {
        let palette = NoteStylePalette.colors(for: style)
        let shape = RoundedRectangle(cornerRadius: CanvasSurface.Radius.cardOuter, style: .continuous)
        let safeBodyFont = max(12.0, fontSize)
        let safeTitleFont = max(13.0, fontSize + 1)
        let trimmedTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isEmpty = trimmedTitle.isEmpty && trimmedText.isEmpty
        let contactAlpha = colorScheme == .dark ? 0.34 : 0.08
        let ambientAlpha = colorScheme == .dark ? 0.28 : 0.08

        VStack(alignment: .leading, spacing: 8) {
            if !trimmedTitle.isEmpty || ((isHovered && !hoverDisabled) || isSelected) {
                HStack(spacing: 6) {
                    if !trimmedTitle.isEmpty {
                        Text(trimmedTitle)
                            .font(.system(size: safeTitleFont, weight: .semibold))
                            .foregroundStyle(palette.foreground)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Spacer(minLength: 0)
                    }

                    if node.isLocked && lodTier != .far {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.foreground.opacity(0.55))
                    }

                    if ((isHovered && !hoverDisabled) || isSelected) && !node.isLocked {
                        HStack(spacing: 1) {
                            ForEach(NoteStyle.allCases, id: \.self) { candidate in
                                let c = NoteStylePalette.colors(for: candidate)
                                Button {
                                    onUpdateStyle(candidate, safeBodyFont)
                                } label: {
                                    ZStack {
                                        Circle()
                                            .fill(c.background)
                                            .frame(width: 11, height: 11)
                                            .overlay(
                                                Circle()
                                                    .strokeBorder(
                                                        candidate == style ? Color.accentColor : c.foreground.opacity(0.32),
                                                        lineWidth: candidate == style ? 1.5 : CanvasSurface.hairlineWidth
                                                    )
                                            )
                                    }
                                    .frame(width: 18, height: 18)
                                    .contentShape(Circle())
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
            }

            if !trimmedTitle.isEmpty {
                Divider()
                    .overlay(palette.foreground.opacity(0.10))
            }

            if isEmpty {
                Text("双击输入")
                    .font(.system(size: safeBodyFont))
                    .foregroundStyle(palette.foreground.opacity(0.38))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                Text(text)
                    .font(.system(size: safeBodyFont))
                    .lineSpacing(safeBodyFont * 0.28)
                    .foregroundStyle(palette.foreground.opacity(0.90))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .clipped()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(isBeingEdited ? 0.08 : 1.0)
        .background {
            shape
                .fill(palette.background)
                .shadow(color: Color.black.opacity(contactAlpha), radius: 1.5, y: 0.75)
                .shadow(color: lodTier == .far ? .clear : Color.black.opacity(ambientAlpha), radius: 8, y: 3)
        }
        .overlay {
            if !isSelected {
                shape.strokeBorder(palette.border, lineWidth: CanvasSurface.hairlineWidth)
            }
        }
        .contentShape(shape)
        .onTapGesture(count: 2) {
            guard !node.isLocked else { return }
            onBeginEditing()
        }
        .onHover { hovering in
            let next = hoverDisabled ? false : hovering
            guard isHovered != next else { return }
            withAnimation(CanvasMotion.accessible(CanvasMotion.hoverPress, reduced: reduceMotion)) {
                isHovered = next
            }
        }
        .onChange(of: hoverDisabled) { _, disabled in
            if disabled && isHovered { isHovered = false }
        }
        .contextMenu {
            if !node.isLocked {
                Button(action: onBeginEditing) {
                    Label("编辑便签", systemImage: "pencil")
                }
                Menu {
                    ForEach(NoteStyle.allCases, id: \.self) { s in
                        Button {
                            onUpdateStyle(s, safeBodyFont)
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
                            onUpdateStyle(style, size)
                        } label: {
                            if abs(safeBodyFont - size) < 0.5 {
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
            }

            Menu {
                Button { onMoveLayer(.front) } label: { Label("置于顶层", systemImage: "square.3.layers.3d.top.filled") }
                Button { onMoveLayer(.forward) } label: { Label("上移一层", systemImage: "chevron.up.square") }
                Button { onMoveLayer(.backward) } label: { Label("下移一层", systemImage: "chevron.down.square") }
                Button { onMoveLayer(.back) } label: { Label("置于底层", systemImage: "square.3.layers.3d.bottom.filled") }
            } label: {
                Label("图层层级", systemImage: "square.3.layers.3d")
            }

            Button(action: onCopy) { Label("拷贝", systemImage: "doc.on.doc") }
            Button(action: onCut) { Label("剪切", systemImage: "scissors") }
            Button(action: onDuplicate) { Label("复制副本", systemImage: "plus.square.on.square") }

            Divider()

            Button(action: onToggleLock) {
                Label(node.isLocked ? "解锁位置" : "锁定位置", systemImage: node.isLocked ? "lock.open" : "lock")
            }

            Divider()

            Button(role: .destructive, action: onDelete) {
                Label("删除便签", systemImage: "trash")
            }
            .disabled(node.isLocked)
        }
    }
}

// MARK: - Smart Auto-Layout Group Frame Node (FigJam Section Hit Zone)

struct BoardGroupFrameView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.charkleOverlayInteractionSuspended) private var isOverlayInteractionSuspended

    let title: String
    let tint: GroupTint
    let itemCount: Int
    let isLocked: Bool
    let isSelected: Bool
    let isHoverSuspended: Bool
    let lodTier: FreeformZoomLOD
    let hoverState: FreeformHoverState
    let onUpdate: (String, GroupTint) -> Void
    let onReflowInside: () -> Void
    let onCopy: () -> Void
    let onDuplicate: () -> Void
    let onMoveLayer: (BoardLayerMove) -> Void
    let onToggleLock: () -> Void
    let onUngroup: () -> Void

    private var hoverDisabled: Bool {
        isHoverSuspended || isOverlayInteractionSuspended || hoverState.isActivelyPanning || lodTier == .far
    }

    @State private var draftTitle: String = ""
    @State private var lastCommittedTitle: String? = nil
    @State private var isHovered: Bool = false
    @State private var commitTask: Task<Void, Never>?
    @FocusState private var isEditingTitle: Bool

    private func hasActiveIME() -> Bool {
        if let client = NSApp.keyWindow?.firstResponder as? NSTextInputClient {
            return client.hasMarkedText()
        }
        return false
    }

    private func scheduleTitleCommit() {
        commitTask?.cancel()
        commitTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, !hasActiveIME() else { return }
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
                Image(systemName: isLocked ? "lock.fill" : "square.grid.2x2")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(accent)

                if itemCount > 0 {
                    Text("\(itemCount)")
                        .font(CanvasSurface.text(.caption, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .padding(.trailing, 2)
                }

                if isLocked {
                    Text(title.isEmpty ? "分组" : title)
                        .font(CanvasSurface.text(.caption, weight: .semibold))
                        .foregroundStyle(accent.opacity(colorScheme == .dark ? 0.96 : 0.92))
                        .lineLimit(1)
                } else {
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
                }

                Spacer()

                if ((isHovered && !hoverDisabled) || isSelected) && !isLocked {
                    HStack(spacing: 4) {
                        if itemCount > 0 {
                            Button(action: onReflowInside) {
                                HStack(spacing: 3) {
                                    Image(systemName: "rectangle.3.group")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text("整理")
                                        .font(CanvasSurface.text(.caption, weight: .semibold))
                                }
                                .foregroundStyle(accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(accent.opacity(0.14), in: Capsule(style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("整理框内素材")
                            .charkleTooltip("整理框内素材", group: "moodboard-group-actions", edge: .top)
                        }

                        HStack(spacing: 1) {
                            ForEach(GroupTint.allCases, id: \.self) { candidate in
                                Button {
                                    commitTintChange(candidate)
                                } label: {
                                    ZStack {
                                        Circle()
                                            .fill(GroupTintPalette.accent(for: candidate))
                                            .frame(width: 10, height: 10)
                                            .overlay(
                                                Circle().strokeBorder(Color.white.opacity(candidate == tint ? 0.9 : 0.0), lineWidth: 1.5)
                                            )
                                    }
                                    .frame(width: 18, height: 18)
                                    .contentShape(Circle())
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
            .frame(height: 36)
            .background(accent.opacity(colorScheme == .dark ? 0.12 : 0.07))

            Spacer()
        }
        .background(accent.opacity(colorScheme == .dark ? 0.05 : 0.03), in: shape)
        .clipShape(shape)
        .overlay {
            if !isSelected {
                shape.strokeBorder(accent.opacity(0.62), lineWidth: 1.15)
                    .allowsHitTesting(false)
            }
        }
        // Hollow interior hit-testing: header + outer border drag/select the group;
        // empty interior passes drags cleanly through to start canvas marquee selection!
        .contentShape(GroupFrameHitShape(headerHeight: 38, borderWidth: 12), eoFill: true)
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
            if disabled && isHovered { isHovered = false }
        }
        .contextMenu {
            if itemCount > 0 && !isLocked {
                Button(action: onReflowInside) {
                    Label("整理框内素材", systemImage: "rectangle.3.group")
                }
            }
            if !isLocked {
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
            }

            Menu {
                Button { onMoveLayer(.front) } label: { Label("置于分组顶层", systemImage: "square.3.layers.3d.top.filled") }
                Button { onMoveLayer(.forward) } label: { Label("上移一层", systemImage: "chevron.up.square") }
                Button { onMoveLayer(.backward) } label: { Label("下移一层", systemImage: "chevron.down.square") }
                Button { onMoveLayer(.back) } label: { Label("置于分组底层", systemImage: "square.3.layers.3d.bottom.filled") }
            } label: {
                Label("分组层级", systemImage: "square.3.layers.3d")
            }

            Divider()

            Button(action: onCopy) { Label("拷贝分组", systemImage: "doc.on.doc") }
            Button(action: onDuplicate) { Label("复制分组副本", systemImage: "plus.square.on.square") }
            Button(action: onToggleLock) {
                Label(isLocked ? "解锁分组" : "锁定分组", systemImage: isLocked ? "lock.open" : "lock")
            }

            Divider()

            Button(role: .destructive) {
                commitTask?.cancel()
                commitTask = nil
                onUngroup()
            } label: {
                Label("解散分组框", systemImage: "rectangle.on.rectangle.slash")
            }
            .disabled(isLocked)
        }
    }
}

// MARK: - On-Canvas Palette Strip Node

struct BoardPaletteStripNodeView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let nodeWidth: Double
    let colors: [LabColor]
    let autoSync: Bool
    let isLocked: Bool
    let isSelected: Bool
    let lodTier: FreeformZoomLOD
    let onCopyHex: (String) -> Void
    let onSearchColor: (String) -> Void
    let onToggleAutoSync: () -> Void
    let onCopy: () -> Void
    let onDuplicate: () -> Void
    let onMoveLayer: (BoardLayerMove) -> Void
    let onToggleLock: () -> Void
    let onDelete: () -> Void

    @State private var copiedHex: String?
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CanvasSurface.Radius.cardOuter, style: .continuous)
        let swatches = colors.isEmpty ? [LabColor.fromHex("#C8B8A6"), LabColor.fromHex("#5C6B73"), LabColor.fromHex("#253237"), LabColor.fromHex("#E0D6CC")] : colors
        let perSwatchWidth = nodeWidth / Double(max(1, swatches.count))
        let showHexLabels = perSwatchWidth >= 66 && lodTier != .far
        let contactAlpha = colorScheme == .dark ? 0.34 : 0.08
        let ambientAlpha = colorScheme == .dark ? 0.26 : 0.08

        HStack(spacing: 0) {
            ForEach(Array(swatches.enumerated()), id: \.offset) { _, swatch in
                let hex = swatch.hex.uppercased()
                let isLight = Color.charkleIsLightHex(hex)
                Button {
                    onCopyHex(hex)
                    withAnimation(CanvasMotion.accessible(CanvasMotion.hoverPress, reduced: reduceMotion)) {
                        copiedHex = hex
                    }
                    resetTask?.cancel()
                    resetTask = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.2))
                        guard !Task.isCancelled else { return }
                        if copiedHex == hex { copiedHex = nil }
                    }
                } label: {
                    ZStack(alignment: .bottomLeading) {
                        Color(charkleHex: hex)
                        if showHexLabels {
                            Text(copiedHex == hex ? "已复制" : hex)
                                .font(CanvasSurface.text(.caption, weight: .semibold, design: .monospaced))
                                .foregroundStyle(isLight ? Color.black.opacity(0.76) : Color.white.opacity(0.88))
                                .lineLimit(1)
                                .padding(8)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button { onCopyHex(hex) } label: { Label("复制 \(hex)", systemImage: "doc.on.doc") }
                    Button { onSearchColor(hex) } label: { Label("按此色筛选", systemImage: "line.3.horizontal.decrease.circle") }
                    Divider()
                    Button(action: onToggleAutoSync) {
                        if autoSync { Label("自动同步画板配色", systemImage: "checkmark") }
                        else { Text("自动同步画板配色") }
                    }
                    Divider()
                    Button(action: onToggleLock) {
                        Label(isLocked ? "解锁位置" : "锁定位置", systemImage: isLocked ? "lock.open" : "lock")
                    }
                    Button(role: .destructive, action: onDelete) {
                        Label("移除色卡条", systemImage: "trash")
                    }
                    .disabled(isLocked)
                }
                .charkleTooltip("复制 \(hex)", group: "moodboard-palette", edge: .top)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isLocked && lodTier != .far {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(Color.black.opacity(0.45), in: Circle())
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .background {
            shape
                .fill(CanvasSurface.elevated(for: colorScheme))
                .shadow(color: Color.black.opacity(contactAlpha), radius: 1.5, y: 0.75)
                .shadow(color: lodTier == .far ? .clear : Color.black.opacity(ambientAlpha), radius: 8, y: 3)
        }
        .overlay {
            if !isSelected {
                shape.strokeBorder(CanvasSurface.hairline(for: colorScheme), lineWidth: CanvasSurface.hairlineWidth)
            }
        }
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
        }
        .contextMenu {
            Button(action: onToggleAutoSync) {
                if autoSync { Label("自动同步画板配色", systemImage: "checkmark") }
                else { Text("自动同步画板配色") }
            }
            Menu {
                Button { onMoveLayer(.front) } label: { Label("置于顶层", systemImage: "square.3.layers.3d.top.filled") }
                Button { onMoveLayer(.forward) } label: { Label("上移一层", systemImage: "chevron.up.square") }
                Button { onMoveLayer(.backward) } label: { Label("下移一层", systemImage: "chevron.down.square") }
                Button { onMoveLayer(.back) } label: { Label("置于底层", systemImage: "square.3.layers.3d.bottom.filled") }
            } label: {
                Label("图层层级", systemImage: "square.3.layers.3d")
            }
            Divider()
            Button(action: onCopy) { Label("拷贝", systemImage: "doc.on.doc") }
            Button(action: onDuplicate) { Label("复制副本", systemImage: "plus.square.on.square") }
            Button(action: onToggleLock) {
                Label(isLocked ? "解锁位置" : "锁定位置", systemImage: isLocked ? "lock.open" : "lock")
            }
            Divider()
            Button(role: .destructive, action: onDelete) {
                Label("移除色卡条", systemImage: "trash")
            }
            .disabled(isLocked)
        }
    }
}
