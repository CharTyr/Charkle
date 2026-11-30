import AppKit
import CharkleCanvas
import CharkleCore
import SwiftUI

/// Side-by-Side and Curtain Wipe visual version comparison stage for non-document version stacks
/// (images, design files, animated media, and video/3D covers) inside Quick Look.
public struct QuickLookVisualVersionCompareView: View {
    public enum CompareMode: String, Hashable, CaseIterable {
        case sideBySide
        case curtain
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.charkleAccentSource) private var accentSource

    public let siblings: [AssetRecord]
    public let initialBaseID: UUID
    public let initialTargetID: UUID
    public let library: LibraryStore
    public let onExitCompare: () -> Void

    @State private var baseID: UUID
    @State private var targetID: UUID
    @State private var mode: CompareMode = .sideBySide
    @State private var curtainFraction: CGFloat = 0.50
    @State private var baseImage: NSImage?
    @State private var targetImage: NSImage?
    @State private var isHoveringCurtain: Bool = false

    public init(
        siblings: [AssetRecord],
        initialBaseID: UUID,
        initialTargetID: UUID,
        library: LibraryStore,
        onExitCompare: @escaping () -> Void
    ) {
        self.siblings = siblings
        self.initialBaseID = initialBaseID
        self.initialTargetID = initialTargetID
        self.library = library
        self.onExitCompare = onExitCompare
        self._baseID = State(initialValue: initialBaseID)
        self._targetID = State(initialValue: initialTargetID)
    }

    private var activeAccent: Color {
        CharkleTheme.accent(for: colorScheme, source: accentSource)
    }

    private var primaryAsset: AssetRecord? {
        AssetVersionStackMetadata.resolvePrimaryAsset(in: siblings) ?? siblings.last
    }

    private var baseAsset: AssetRecord? {
        if let exact = siblings.first(where: { $0.id == baseID }) {
            return exact
        }
        return siblings.first(where: { $0.id != targetID }) ?? siblings.first
    }

    private var targetAsset: AssetRecord? {
        if let exact = siblings.first(where: { $0.id == targetID }), exact.id != baseAsset?.id {
            return exact
        }
        return siblings.last(where: { $0.id != baseAsset?.id }) ?? siblings.last
    }

    private var resolvedPairTaskID: String {
        "\(baseAsset?.id.uuidString ?? "none"):\(targetAsset?.id.uuidString ?? "none")"
    }

    private func versionNumber(for asset: AssetRecord) -> Int {
        if let n = asset.richMetadata?.versionStack?.versionNumber, n >= 1 {
            return n
        }
        if let idx = siblings.firstIndex(where: { $0.id == asset.id }) {
            return idx + 1
        }
        return 1
    }

    private func versionMenuLabel(for asset: AssetRecord) -> String {
        let num = versionNumber(for: asset)
        let meta = asset.richMetadata?.versionStack
        let rawDesc = meta?.changeNote ?? meta?.versionLabel ?? meta?.editorName
        let cleanDesc = rawDesc.map(AssetVersionStackMetadata.strippingRedundantVersionPrefix)
            .flatMap { $0.isEmpty ? nil : $0 }
        var parts = ["v\(num)"]
        if let cleanDesc {
            parts.append(cleanDesc)
        }
        if asset.id == primaryAsset?.id {
            parts.append("主版")
        }
        return parts.joined(separator: "  ")
    }

    private func shortTimestamp(_ date: Date) -> String {
        Self.timestampFormatter.string(from: date)
    }

    private static let timestampFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "MM/dd HH:mm"
        return fmt
    }()

    private static let byteFormatter: ByteCountFormatter = {
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        return fmt
    }()

    private func formattedFileSize(_ bytes: Int64) -> String {
        Self.byteFormatter.string(fromByteCount: max(0, bytes))
    }

    private func cachedBestImage(for asset: AssetRecord) -> NSImage? {
        library.thumbnailLoader.cachedOriginalImage(for: asset.id)
            ?? library.thumbnailLoader.cachedImage(for: asset.id, tier: .preview1400)
            ?? library.thumbnailLoader.cachedImage(for: asset.id, tier: .grid520)
    }

    private func loadBestImage(for asset: AssetRecord) async -> NSImage? {
        let wantsOriginal = !asset.isGitHubRepo && !asset.isSocialPost
            && (asset.mediaKind == .image || asset.mediaKind == .designFile)
        if wantsOriginal,
           let url = await library.resolveOriginalURL(for: asset.id),
           let full = await library.thumbnailLoader.loadOriginalImage(for: asset.id, url: url) {
            return full
        }
        if let preview = await library.thumbnailLoader.loadImage(for: asset.id, tier: .preview1400) {
            return preview
        }
        return await library.thumbnailLoader.loadImage(for: asset.id, tier: .grid520)
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous)

        VStack(spacing: 0) {
            headerBar

            Divider()
                .overlay(CharkleTheme.hairline(for: colorScheme))

            if let base = baseAsset, let target = targetAsset {
                Group {
                    switch mode {
                    case .sideBySide:
                        sideBySideStage(base: base, target: target)
                    case .curtain:
                        curtainStage(base: base, target: target)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CharkleTheme.galleryGround(for: colorScheme))
            }
        }
        .frame(maxWidth: 1280, maxHeight: .infinity)
        .background(CharkleTheme.surfaceElevated(for: colorScheme))
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(CharkleTheme.hairline(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.24), radius: 28, y: 12)
        .task(id: resolvedPairTaskID) {
            guard let base = baseAsset, let target = targetAsset else {
                baseImage = nil
                targetImage = nil
                return
            }
            let expectedBaseID = base.id
            let expectedTargetID = target.id
            baseImage = cachedBestImage(for: base)
            targetImage = cachedBestImage(for: target)

            async let loadedBase = loadBestImage(for: base)
            async let loadedTarget = loadBestImage(for: target)
            let (resolvedBase, resolvedTarget) = await (loadedBase, loadedTarget)
            guard !Task.isCancelled else { return }
            if baseAsset?.id == expectedBaseID {
                baseImage = resolvedBase
            }
            if targetAsset?.id == expectedTargetID {
                targetImage = resolvedTarget
            }
        }
        .onChange(of: siblings.map(\.id)) { _, nextIDs in
            guard nextIDs.count >= 2 else {
                onExitCompare()
                return
            }
            if let resolvedBase = baseAsset?.id, resolvedBase != baseID {
                baseID = resolvedBase
            }
            if let resolvedTarget = targetAsset?.id, resolvedTarget != targetID {
                targetID = resolvedTarget
            }
        }
        .onChange(of: initialBaseID) { _, newValue in
            baseID = newValue
        }
        .onChange(of: initialTargetID) { _, newValue in
            targetID = newValue
        }
        .onDisappear {
            if isHoveringCurtain {
                isHoveringCurtain = false
                NSCursor.pop()
            }
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 10) {
            Button(action: onExitCompare) {
                Label("返回单图", systemImage: "arrow.left")
            }
            .buttonStyle(.charkle(.subtle, size: .xs))

            CharkleHairlineDivider(axis: .vertical)
                .frame(height: 14)

            if let base = baseAsset, let target = targetAsset {
                versionPickerMenu(selected: base, disabledID: target.id) { chosen in
                    baseID = chosen
                }

                Button {
                    let prevBase = baseID
                    baseID = targetID
                    targetID = prevBase
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CharkleTactileButtonStyle())
                .accessibilityLabel("交换对比版本")
                .charkleTooltip("交换旧版与新版", group: "visual-compare-header", edge: .bottom)

                versionPickerMenu(selected: target, disabledID: base.id) { chosen in
                    targetID = chosen
                }
            }

            Spacer(minLength: 12)

            CharkleSegmentedControl(
                selection: $mode,
                items: [
                    .init(.sideBySide, title: "并排"),
                    .init(.curtain, title: "卷帘")
                ],
                size: .compact,
                fullWidth: false
            )
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .background(CharkleTheme.surfaceElevated(for: colorScheme))
    }

    private func versionPickerMenu(
        selected: AssetRecord,
        disabledID: UUID,
        onSelect: @escaping (UUID) -> Void
    ) -> some View {
        Menu {
            ForEach(siblings) { ver in
                Button {
                    onSelect(ver.id)
                } label: {
                    HStack {
                        Text(versionMenuLabel(for: ver))
                        if ver.id == selected.id {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                .disabled(ver.id == disabledID)
            }
        } label: {
            HStack(spacing: 4) {
                Text("v\(versionNumber(for: selected))")
                    .font(CharkleTheme.text(.caption, weight: .semibold))
                    .monospacedDigit()
                CharkleDropdownChevron(size: 8)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                CharkleTheme.surfaceSubtle(for: colorScheme),
                in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                    .strokeBorder(CharkleTheme.hairline(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
            )
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(CharkleMenuTriggerButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
    }

    // MARK: - Side-by-Side Mode

    private func sideBySideStage(base: AssetRecord, target: AssetRecord) -> some View {
        HStack(spacing: 0) {
            sideBySideCard(asset: base, image: baseImage, roleLabel: "旧版")

            Rectangle()
                .fill(CharkleTheme.hairline(for: colorScheme))
                .frame(width: CharkleTheme.hairlineWidth)

            sideBySideCard(asset: target, image: targetImage, roleLabel: "新版")
        }
    }

    private func sideBySideCard(asset: AssetRecord, image: NSImage?, roleLabel: String) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip + 2, style: .continuous)

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Text("v\(versionNumber(for: asset))")
                        .font(CharkleTheme.text(.caption, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text(roleLabel)
                        .font(CharkleTheme.text(.caption, weight: .medium))
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    if asset.pixelWidth > 0 && asset.pixelHeight > 0 {
                        Text("\(asset.pixelWidth) × \(asset.pixelHeight)")
                    }
                    Text(formattedFileSize(asset.fileSizeBytes))
                    Text(shortTimestamp(asset.updatedAt))
                }
                .font(CharkleTheme.text(.caption, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                .lineLimit(1)
            }

            ZStack {
                if let img = image {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .background {
                            if AlphaTransparencyStage.shouldUseAlphaBackdrop(for: asset, nsImage: img) {
                                CharkleAlphaBackdropView()
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous))
                } else {
                    ProceduralMediaFallbackCard(asset: asset)
                        .aspectRatio(max(0.65, min(1.85, asset.aspectRatio)), contentMode: .fit)
                        .frame(maxWidth: 420, maxHeight: 360)
                        .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous))
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CharkleTheme.surfaceElevated(for: colorScheme), in: cardShape)
            .overlay(
                cardShape.strokeBorder(CharkleTheme.hairline(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
            )
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Curtain Wipe Mode

    private func curtainStage(base: AssetRecord, target: AssetRecord) -> some View {
        let stageShape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip + 2, style: .continuous)

        return GeometryReader { geo in
            let availW = max(120, geo.size.width - 28)
            let availH = max(120, geo.size.height - 28)
            let targetRatio: CGFloat = {
                if let img = targetImage ?? baseImage, img.size.height > 0 {
                    return max(0.25, min(4.0, img.size.width / img.size.height))
                }
                return CGFloat(max(0.25, min(4.0, target.aspectRatio)))
            }()
            let fittedSize: CGSize = {
                if availW / availH > targetRatio {
                    return CGSize(width: availH * targetRatio, height: availH)
                } else {
                    return CGSize(width: availW, height: availW / targetRatio)
                }
            }()
            let splitX = fittedSize.width * max(0.02, min(0.98, curtainFraction))
            let baseHasAlpha = baseImage.map {
                AlphaTransparencyStage.shouldUseAlphaBackdrop(for: base, nsImage: $0)
            } ?? false
            let targetHasAlpha = targetImage.map {
                AlphaTransparencyStage.shouldUseAlphaBackdrop(for: target, nsImage: $0)
            } ?? false
            let needsAlphaBackdrop = baseHasAlpha || targetHasAlpha

            ZStack(alignment: .leading) {
                // Left half [0 ..< splitX]: composite Base version + its own backdrop BEFORE masking
                // so transparent areas of Base never leak Target pixels from behind.
                curtainVersionPlane(
                    image: baseImage,
                    needsAlphaBackdrop: needsAlphaBackdrop,
                    size: fittedSize
                )
                .mask(alignment: .leading) {
                    Rectangle()
                        .frame(width: splitX, height: fittedSize.height)
                }

                // Right half [splitX ..< width]: composite Target version + its own backdrop independently.
                curtainVersionPlane(
                    image: targetImage,
                    needsAlphaBackdrop: needsAlphaBackdrop,
                    size: fittedSize
                )
                .mask(alignment: .trailing) {
                    Rectangle()
                        .frame(width: max(0, fittedSize.width - splitX), height: fittedSize.height)
                }

                // Version pills anchored at top-left / top-right
                VStack {
                    HStack {
                        Text("v\(versionNumber(for: base))")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.64), in: Capsule(style: .continuous))

                        Spacer()

                        Text("v\(versionNumber(for: target))")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(activeAccent.opacity(0.88), in: Capsule(style: .continuous))
                    }
                    .padding(12)
                    Spacer()
                }
                .frame(width: fittedSize.width, height: fittedSize.height)
                .allowsHitTesting(false)

                // Interactive split handle
                ZStack {
                    Rectangle()
                        .fill(activeAccent)
                        .frame(width: 2, height: fittedSize.height)
                        .shadow(color: .black.opacity(0.32), radius: 2)

                    Circle()
                        .fill(Color.white)
                        .frame(width: 28, height: 28)
                        .shadow(color: .black.opacity(0.28), radius: 5, y: 1)
                        .overlay {
                            Image(systemName: "arrow.left.and.right")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(activeAccent)
                        }
                }
                .offset(x: splitX - 14)
                .allowsHitTesting(false)
            }
            .frame(width: fittedSize.width, height: fittedSize.height)
            .clipShape(stageShape)
            .overlay(
                stageShape.strokeBorder(CharkleTheme.hairline(for: colorScheme), lineWidth: CharkleTheme.hairlineWidth)
            )
            .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { val in
                        curtainFraction = max(0.02, min(0.98, val.location.x / max(1, fittedSize.width)))
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(CharkleMotion.accessible(CharkleMotion.uiSpring, reduced: reduceMotion)) {
                    curtainFraction = 0.50
                }
            }
            .onHover { hovering in
                if hovering != isHoveringCurtain {
                    isHoveringCurtain = hovering
                    if hovering {
                        NSCursor.resizeLeftRight.push()
                    } else {
                        NSCursor.pop()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func curtainVersionPlane(
        image: NSImage?,
        needsAlphaBackdrop: Bool,
        size: CGSize
    ) -> some View {
        ZStack {
            if needsAlphaBackdrop {
                CharkleAlphaBackdropView()
                    .frame(width: size.width, height: size.height)
            } else {
                CharkleTheme.surfaceElevated(for: colorScheme)
                    .frame(width: size.width, height: size.height)
            }

            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .compositingGroup()
    }
}
