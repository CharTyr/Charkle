import CharkleCore
import SwiftUI
import UIKit

/// The two versions being compared inside the detail page (non-document version stacks only).
struct MobileVisualComparePair: Equatable {
    let groupID: UUID?
    var baseID: UUID
    var targetID: UUID
    /// New for every「对比差异」request so the compare view always starts from the requested pair.
    var launchID = UUID()
}

/// Side-by-side and curtain comparison for image, design, animated, video, 3D and bookmark version stacks
/// (macOS `QuickLookVisualVersionCompareView` parity). Documents keep their own text / overlay diff.
struct MobileVisualVersionCompareView: View {
    enum CompareMode: String, Hashable, CaseIterable {
        case sideBySide
        case curtain

        var title: String {
            switch self {
            case .sideBySide: "并排"
            case .curtain: "卷帘"
            }
        }
    }

    @Bindable var store: MobileAppStore
    let siblings: [AssetRecord]
    let initialBaseID: UUID
    let initialTargetID: UUID
    let onExitCompare: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mobileAccentSource) private var accentSource

    @State private var baseID: UUID
    @State private var targetID: UUID
    @State private var mode: CompareMode = .sideBySide
    @State private var curtainFraction: CGFloat = 0.5
    @State private var baseImage: UIImage?
    @State private var targetImage: UIImage?

    init(
        store: MobileAppStore,
        siblings: [AssetRecord],
        initialBaseID: UUID,
        initialTargetID: UUID,
        onExitCompare: @escaping () -> Void
    ) {
        self.store = store
        self.siblings = siblings
        self.initialBaseID = initialBaseID
        self.initialTargetID = initialTargetID
        self.onExitCompare = onExitCompare
        _baseID = State(initialValue: initialBaseID)
        _targetID = State(initialValue: initialTargetID)
    }

    /// Stacks that can be compared visually: anything with a picture or cover except documents and audio.
    static func supportsVisualCompare(_ asset: AssetRecord, siblingCount: Int) -> Bool {
        !asset.isTrashed && asset.mediaKind != .document && asset.mediaKind != .audio && siblingCount >= 2
    }

    private var activeAccent: Color {
        MobileTheme.accent(for: colorScheme, source: accentSource)
    }

    private var primaryAsset: AssetRecord? {
        AssetVersionStackMetadata.resolvePrimaryAsset(in: siblings) ?? siblings.last
    }

    /// Falls back to a valid pair when a compared version leaves the stack.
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
        let baseRev = baseAsset.map { store.thumbnails.observableRevision(for: $0.id) } ?? 0
        let targetRev = targetAsset.map { store.thumbnails.observableRevision(for: $0.id) } ?? 0
        return "\(baseAsset?.id.uuidString ?? "none"):\(baseRev):\(targetAsset?.id.uuidString ?? "none"):\(targetRev)"
    }

    private func versionNumber(for asset: AssetRecord) -> Int {
        if let number = asset.richMetadata?.versionStack?.versionNumber, number >= 1 {
            return number
        }
        if let index = siblings.firstIndex(where: { $0.id == asset.id }) {
            return index + 1
        }
        return 1
    }

    private func versionMenuLabel(for asset: AssetRecord) -> String {
        let meta = asset.richMetadata?.versionStack
        let rawDesc = meta?.changeNote ?? meta?.versionLabel ?? meta?.editorName
        let cleanDesc = rawDesc.map(AssetVersionStackMetadata.strippingRedundantVersionPrefix)
            .flatMap { $0.isEmpty ? nil : $0 }
        var parts = ["v\(versionNumber(for: asset))"]
        if let cleanDesc {
            parts.append(cleanDesc)
        }
        if asset.id == primaryAsset?.id {
            parts.append("主版")
        }
        return parts.joined(separator: "  ")
    }

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd HH:mm"
        return formatter
    }()

    /// Originals only for images and design files; videos, bookmarks, 3D and posts use their cover.
    private func wantsOriginal(_ asset: AssetRecord) -> Bool {
        !asset.isGitHubRepo && !asset.isSocialPost && (asset.mediaKind == .image || asset.mediaKind == .designFile)
    }

    private func cachedBestImage(for asset: AssetRecord) -> UIImage? {
        (wantsOriginal(asset) ? store.thumbnails.cachedOriginalImage(for: asset.id) : nil)
            ?? store.thumbnails.cachedImage(for: asset.id, tier: .preview1400)
            ?? store.thumbnails.cachedImage(for: asset.id, tier: .grid520)
    }

    private func loadBestImage(for asset: AssetRecord) async -> UIImage? {
        if wantsOriginal(asset), let full = await store.thumbnails.loadOriginalImage(for: asset) {
            return full
        }
        if let preview = await store.thumbnails.loadImage(for: asset.id, tier: .preview1400) {
            return preview
        }
        return await store.thumbnails.loadImage(for: asset.id, tier: .grid520)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(MobileTheme.hairline(for: colorScheme))
                .frame(height: MobileTheme.hairlineWidth)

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
            }
        }
        .background(MobileTheme.galleryGround(for: colorScheme))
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
            if baseAsset?.id == expectedBaseID, let resolvedBase {
                baseImage = resolvedBase
            }
            if targetAsset?.id == expectedTargetID, let resolvedTarget {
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
        .onChange(of: initialBaseID) { _, newValue in baseID = newValue }
        .onChange(of: initialTargetID) { _, newValue in targetID = newValue }
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        if horizontalSizeClass == .regular {
            HStack(spacing: 10) {
                exitButton
                Rectangle()
                    .fill(MobileTheme.hairline(for: colorScheme))
                    .frame(width: MobileTheme.hairlineWidth, height: 16)
                versionPickers
                Spacer(minLength: 12)
                modePicker
                    .frame(width: 160)
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
        } else {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    exitButton
                    Spacer(minLength: 8)
                    modePicker
                        .frame(width: 150)
                }
                HStack(spacing: 8) {
                    versionPickers
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private var exitButton: some View {
        Button {
            MobileHaptics.light()
            onExitCompare()
        } label: {
            Label("返回单图", systemImage: "chevron.backward")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(MobileTheme.surfaceSubtle(for: colorScheme), in: Capsule())
        }
        .buttonStyle(MobileTactileButtonStyle())
        .accessibilityHint("外接键盘按 Esc 也可退出对比")
    }

    private var modePicker: some View {
        Picker("对比方式", selection: $mode) {
            ForEach(CompareMode.allCases, id: \.self) { item in
                Text(item.title).tag(item)
            }
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder
    private var versionPickers: some View {
        if let base = baseAsset, let target = targetAsset {
            HStack(spacing: 6) {
                versionPickerMenu(selected: base, disabledID: target.id) { chosen in
                    baseID = chosen
                }
                Button {
                    MobileHaptics.light()
                    let previousBase = baseID
                    baseID = targetID
                    targetID = previousBase
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MobileTactileButtonStyle())
                .accessibilityLabel("交换对比版本")
                versionPickerMenu(selected: target, disabledID: base.id) { chosen in
                    targetID = chosen
                }
            }
        }
    }

    private func versionPickerMenu(
        selected: AssetRecord,
        disabledID: UUID,
        onSelect: @escaping (UUID) -> Void
    ) -> some View {
        Menu {
            ForEach(siblings) { version in
                Button {
                    onSelect(version.id)
                } label: {
                    if version.id == selected.id {
                        Label(versionMenuLabel(for: version), systemImage: "checkmark")
                    } else {
                        Text(versionMenuLabel(for: version))
                    }
                }
                .disabled(version.id == disabledID)
            }
        } label: {
            HStack(spacing: 4) {
                Text("v\(versionNumber(for: selected))")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                MobileTheme.surfaceSubtle(for: colorScheme),
                in: RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
            )
        }
        .accessibilityLabel("选择版本，当前 v\(versionNumber(for: selected))")
    }

    // MARK: - Side by Side

    private func sideBySideStage(base: AssetRecord, target: AssetRecord) -> some View {
        GeometryReader { geo in
            // iPhone portrait stacks the versions; landscape and iPad put them side by side.
            let stacksVertically = horizontalSizeClass != .regular && geo.size.height > geo.size.width
            Group {
                if stacksVertically {
                    VStack(spacing: 0) {
                        compareCard(asset: base, image: baseImage, roleLabel: "旧版")
                        Rectangle()
                            .fill(MobileTheme.hairline(for: colorScheme))
                            .frame(height: MobileTheme.hairlineWidth)
                        compareCard(asset: target, image: targetImage, roleLabel: "新版")
                    }
                } else {
                    HStack(spacing: 0) {
                        compareCard(asset: base, image: baseImage, roleLabel: "旧版")
                        Rectangle()
                            .fill(MobileTheme.hairline(for: colorScheme))
                            .frame(width: MobileTheme.hairlineWidth)
                        compareCard(asset: target, image: targetImage, roleLabel: "新版")
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func compareCard(asset: AssetRecord, image: UIImage?, roleLabel: String) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Text("v\(versionNumber(for: asset))")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                    Text(roleLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                }
                Spacer(minLength: 6)
                HStack(spacing: 8) {
                    if asset.pixelWidth > 0 && asset.pixelHeight > 0 {
                        Text("\(asset.pixelWidth) × \(asset.pixelHeight)")
                    }
                    Text(MobileFormatters.byteCount(asset.fileSizeBytes))
                    Text(Self.timestampFormatter.string(from: asset.updatedAt))
                }
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }

            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .mobileAlphaBackdrop(MobileAlphaTransparencyStage.shouldUseAlphaBackdrop(for: asset, uiImage: image))
                        .clipShape(RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous))
                } else {
                    missingImageCard(for: asset)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                MobileTheme.surfaceElevated(for: colorScheme),
                in: RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                    .strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: MobileTheme.hairlineWidth)
            )
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func missingImageCard(for asset: AssetRecord) -> some View {
        VStack(spacing: 8) {
            Image(systemName: MobileTheme.mediaKindSymbol(for: asset.mediaKind))
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
            Text(asset.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Curtain

    private func curtainStage(base: AssetRecord, target: AssetRecord) -> some View {
        GeometryReader { geo in
            let availableWidth = max(120, geo.size.width - 28)
            let availableHeight = max(120, geo.size.height - 28)
            let ratio: CGFloat = {
                if let image = targetImage ?? baseImage, image.size.height > 0 {
                    return max(0.25, min(4.0, image.size.width / image.size.height))
                }
                return CGFloat(max(0.25, min(4.0, target.aspectRatio)))
            }()
            let fitted: CGSize = availableWidth / availableHeight > ratio
                ? CGSize(width: availableHeight * ratio, height: availableHeight)
                : CGSize(width: availableWidth, height: availableWidth / ratio)
            let splitX = fitted.width * max(0.02, min(0.98, curtainFraction))
            let baseHasAlpha = MobileAlphaTransparencyStage.shouldUseAlphaBackdrop(for: base, uiImage: baseImage)
            let targetHasAlpha = MobileAlphaTransparencyStage.shouldUseAlphaBackdrop(for: target, uiImage: targetImage)
            let needsAlphaBackdrop = baseHasAlpha || targetHasAlpha

            ZStack(alignment: .leading) {
                // Each half composites its own version over its own backdrop before masking, so transparent
                // pixels of one version never show the other version through.
                curtainPlane(image: baseImage, needsAlphaBackdrop: needsAlphaBackdrop, size: fitted)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: splitX, height: fitted.height)
                    }
                curtainPlane(image: targetImage, needsAlphaBackdrop: needsAlphaBackdrop, size: fitted)
                    .mask(alignment: .trailing) {
                        Rectangle().frame(width: max(0, fitted.width - splitX), height: fitted.height)
                    }

                VStack {
                    HStack {
                        Text("v\(versionNumber(for: base))")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.64), in: Capsule(style: .continuous))
                        Spacer()
                        Text("v\(versionNumber(for: target))")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(activeAccent.opacity(0.88), in: Capsule(style: .continuous))
                    }
                    .padding(12)
                    Spacer()
                }
                .frame(width: fitted.width, height: fitted.height)
                .allowsHitTesting(false)

                ZStack {
                    Rectangle()
                        .fill(activeAccent)
                        .frame(width: 2, height: fitted.height)
                        .shadow(color: .black.opacity(0.32), radius: 2)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 32, height: 32)
                        .shadow(color: .black.opacity(0.28), radius: 5, y: 1)
                        .overlay {
                            Image(systemName: "arrow.left.and.right")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(activeAccent)
                        }
                }
                .offset(x: splitX - 16)
                .allowsHitTesting(false)
            }
            .frame(width: fitted.width, height: fitted.height)
            .clipShape(RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                    .strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: MobileTheme.hairlineWidth)
            )
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        curtainFraction = max(0.02, min(0.98, value.location.x / max(1, fitted.width)))
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(MobileMotion.accessible(MobileMotion.settleStrong, reduced: reduceMotion)) {
                    curtainFraction = 0.5
                }
            }
            .accessibilityElement()
            .accessibilityLabel("卷帘对比")
            .accessibilityValue("分割位置 \(Int((curtainFraction * 100).rounded()))%")
            .accessibilityAdjustableAction { direction in
                let step: CGFloat = direction == .increment ? 0.05 : -0.05
                curtainFraction = max(0.02, min(0.98, curtainFraction + step))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func curtainPlane(image: UIImage?, needsAlphaBackdrop: Bool, size: CGSize) -> some View {
        ZStack {
            if needsAlphaBackdrop {
                MobileAlphaBackdropView()
            } else {
                MobileTheme.surfaceElevated(for: colorScheme)
            }
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: size.width, height: size.height)
        .compositingGroup()
    }
}
