import CharkleCore
import SwiftUI
import UIKit

/// Actionable empty-library quickstart card shown exclusively on "全部素材" when the whole
/// library has 0 assets and no filters are active.
///
/// Serves directly as the empty state: disappears smoothly when the first asset enters the library,
/// and reappears if the library becomes completely empty again.
struct MobileQuickstartEmptyView: View {
    let hasConnectedCloudBackend: Bool
    let shouldAnimateEntrance: Bool
    let onOpenCapturePhotos: () -> Void
    let onOpenCaptureLink: () -> Void
    let onOpenSyncSettings: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mobileAccentSource) private var accentSource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var hasRevealed: Bool = false

    private var activeAccent: Color {
        MobileTheme.accent(for: colorScheme, source: accentSource)
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: MobileTheme.Space.xl) {
                // Layer 0: Shared miniature empty-library vignette
                MobileEmptyStateVignette(kind: .emptyLibrary)
                    .frame(width: 160, height: 120)
                    .accessibilityHidden(true)
                    .modifier(MobileQuickstartRevealModifier(
                        isVisible: hasRevealed,
                        animateOffset: shouldAnimateEntrance && !reduceMotion,
                        animation: layerAnimation(delayMs: 0)
                    ))

                // Layer 1: Title & clear one-sentence value proposition
                VStack(spacing: 6) {
                    Text("开始建立你的随身视觉库")
                        .font(MobileTheme.text(.title, weight: .semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)

                    Text("图片、视频、网页链接和文档都能收进来，随时翻找或拼成情绪板。")
                        .font(MobileTheme.text(.body))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 420)
                .modifier(MobileQuickstartRevealModifier(
                    isVisible: hasRevealed,
                    animateOffset: shouldAnimateEntrance && !reduceMotion,
                    animation: layerAnimation(delayMs: 40)
                ))

                // Layer 2: Actionable capture & sync entries
                VStack(spacing: MobileTheme.Space.sm) {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: MobileTheme.Space.sm, alignment: .top),
                            GridItem(.flexible(), spacing: MobileTheme.Space.sm, alignment: .top)
                        ],
                        spacing: MobileTheme.Space.sm
                    ) {
                        MobileQuickstartEntryTile(
                            icon: "photo.on.rectangle.angled",
                            title: "从相册添加",
                            subtitle: "导入图片与视频",
                            isProminent: true,
                            action: onOpenCapturePhotos
                        )
                        .modifier(MobileQuickstartRevealModifier(
                            isVisible: hasRevealed,
                            animateOffset: shouldAnimateEntrance && !reduceMotion,
                            animation: layerAnimation(delayMs: 80)
                        ))

                        MobileQuickstartEntryTile(
                            icon: "link.badge.plus",
                            title: "粘贴链接",
                            subtitle: "网页、小红书、B站或 X",
                            isProminent: false,
                            action: onOpenCaptureLink
                        )
                        .modifier(MobileQuickstartRevealModifier(
                            isVisible: hasRevealed,
                            animateOffset: shouldAnimateEntrance && !reduceMotion,
                            animation: layerAnimation(delayMs: 120)
                        ))
                    }

                    syncEntryRow
                        .modifier(MobileQuickstartRevealModifier(
                            isVisible: hasRevealed,
                            animateOffset: shouldAnimateEntrance && !reduceMotion,
                            animation: layerAnimation(delayMs: 160)
                        ))

                    shareSheetHintRow
                        .modifier(MobileQuickstartRevealModifier(
                            isVisible: hasRevealed,
                            animateOffset: shouldAnimateEntrance && !reduceMotion,
                            animation: layerAnimation(delayMs: 200)
                        ))
                }
                .frame(maxWidth: 480)
            }
            .padding(.horizontal, MobileTheme.Space.lg)
            .padding(.top, MobileTheme.Space.md)
            .padding(.bottom, MobileTheme.Space.xxl)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(shouldAnimateEntrance)-\(reduceMotion)") {
            guard shouldAnimateEntrance else {
                hasRevealed = true
                return
            }
            hasRevealed = false
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            hasRevealed = true
        }
    }

    @ViewBuilder
    private var syncEntryRow: some View {
        let shape = RoundedRectangle(cornerRadius: MobileTheme.Radius.settingsOuter, style: .continuous)
        let strokeWidth = MobileTheme.resolvedHairlineWidth(reduceTransparency: reduceTransparency)

        if hasConnectedCloudBackend {
            HStack(spacing: MobileTheme.Space.md) {
                Image(systemName: "checkmark.icloud.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(MobileTheme.positive(for: colorScheme))
                    .frame(width: 32, height: 32)
                    .background(
                        MobileTheme.positive(for: colorScheme).opacity(colorScheme == .dark ? 0.16 : 0.10),
                        in: RoundedRectangle(cornerRadius: MobileTheme.Radius.settingsInner, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text("已连接云端同步")
                        .font(MobileTheme.text(.body, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("桌面端新增的素材与文件夹会自动同步到这里")
                        .font(MobileTheme.text(.caption))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                }
                Spacer(minLength: 0)
            }
            .padding(MobileTheme.Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MobileTheme.surfaceElevated(for: colorScheme), in: shape)
            .overlay(shape.strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: strokeWidth))
        } else {
            Button(action: onOpenSyncSettings) {
                HStack(spacing: MobileTheme.Space.md) {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(activeAccent)
                        .frame(width: 32, height: 32)
                        .background(
                            MobileTheme.accentSoft(for: colorScheme, source: accentSource),
                            in: RoundedRectangle(cornerRadius: MobileTheme.Radius.settingsInner, style: .continuous)
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text("同步桌面素材库")
                            .font(MobileTheme.text(.body, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("连接 iCloud、Google Drive 或 WebDAV")
                            .font(MobileTheme.text(.caption))
                            .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                }
                .padding(MobileTheme.Space.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MobileTheme.surfaceElevated(for: colorScheme), in: shape)
                .overlay(shape.strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: strokeWidth))
                .contentShape(shape)
            }
            .buttonStyle(MobileTactileButtonStyle())
        }
    }

    private var shareSheetHintRow: some View {
        HStack(spacing: MobileTheme.Space.sm) {
            Image(systemName: "square.and.arrow.up")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
            Text("在其他 App 里点分享 → 存到 Charkle")
                .font(MobileTheme.text(.caption))
                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                .multilineTextAlignment(.leading)
        }
        .padding(.top, MobileTheme.Space.xs)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func layerAnimation(delayMs: Int) -> Animation {
        if !shouldAnimateEntrance || reduceMotion {
            return MobileMotion.reducedFade
        }
        return MobileMotion.settleStrong.delay(Double(delayMs) / 1000.0)
    }
}

private struct MobileQuickstartRevealModifier: ViewModifier {
    let isVisible: Bool
    let animateOffset: Bool
    let animation: Animation

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1.0 : 0.0)
            .offset(y: (isVisible || !animateOffset) ? 0 : 10)
            .animation(animation, value: isVisible)
    }
}

private struct MobileQuickstartEntryTile: View {
    let icon: String
    let title: String
    let subtitle: String
    let isProminent: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mobileAccentSource) private var accentSource
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let outerShape = RoundedRectangle(cornerRadius: MobileTheme.Radius.settingsOuter, style: .continuous)
        let innerShape = RoundedRectangle(cornerRadius: MobileTheme.Radius.settingsInner, style: .continuous)
        let accent = MobileTheme.accent(for: colorScheme, source: accentSource)
        let strokeColor = isProminent
            ? MobileTheme.accentBorder(for: colorScheme, source: accentSource)
            : MobileTheme.hairline(for: colorScheme)
        let strokeWidth = isProminent ? 1.0 : MobileTheme.resolvedHairlineWidth(reduceTransparency: reduceTransparency)

        Button(action: action) {
            VStack(alignment: .leading, spacing: MobileTheme.Space.sm) {
                ZStack {
                    innerShape
                        .fill(
                            isProminent
                                ? MobileTheme.accentSoft(for: colorScheme, source: accentSource)
                                : MobileTheme.surfaceSubtle(for: colorScheme)
                        )
                        .frame(width: 32, height: 32)

                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(isProminent ? accent : .primary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(MobileTheme.text(.body, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(subtitle)
                        .font(MobileTheme.text(.caption))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(MobileTheme.Space.md)
            .frame(maxWidth: .infinity, minHeight: 100, alignment: .topLeading)
            .background(MobileTheme.surfaceElevated(for: colorScheme), in: outerShape)
            .overlay(outerShape.strokeBorder(strokeColor, lineWidth: strokeWidth))
            .contentShape(outerShape)
        }
        .buttonStyle(MobileTactileButtonStyle())
    }
}

// MARK: - One-Time Contextual Hint Capsule (Above Tab Bar, Swipe-to-Dismiss)

struct MobileQuickstartHintCapsule: View {
    let hint: QuickstartHintID
    let onAcknowledge: () -> Void
    let onSwipeDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mobileAccentSource) private var accentSource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var dragOffsetY: CGFloat = 0

    var body: some View {
        HStack(spacing: MobileTheme.Space.sm) {
            Image(systemName: "hand.tap")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(MobileTheme.accent(for: colorScheme, source: accentSource))

            Text("长按素材可以整理、分享或加入情绪板")
                .font(MobileTheme.text(.body, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)

            Button {
                MobileHaptics.light()
                onAcknowledge()
            } label: {
                Text("知道了")
                    .font(MobileTheme.text(.caption, weight: .semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(MobileTheme.surfaceSubtle(for: colorScheme), in: Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .charkleFloatingCapsule(interactive: true)
        .offset(y: reduceMotion ? 0 : dragOffsetY)
        .opacity(reduceMotion ? 1.0 : max(0.35, 1.0 - Double(dragOffsetY) / 90.0))
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { value in
                    guard !reduceMotion else { return }
                    dragOffsetY = max(0, value.translation.height)
                }
                .onEnded { value in
                    let shouldDismiss = value.translation.height > 20 || value.predictedEndTranslation.height > 44
                    if shouldDismiss {
                        onSwipeDismiss()
                    } else if !reduceMotion {
                        withAnimation(MobileMotion.gestureSpring) {
                            dragOffsetY = 0
                        }
                    }
                }
        )
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Passive Long-Press Observer on Gallery ScrollView (Zero Interference)

/// Observes a single long-press gesture on the enclosing `UIScrollView` while the mobile
/// long-press quickstart hint is still un-seen, detaching immediately once satisfied.
struct QuickstartLongPressObserverBridge: UIViewRepresentable {
    let isEnabled: Bool
    let onLongPressRecognized: (CGPoint) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> ObserverHostView {
        let view = ObserverHostView()
        view.isHidden = true
        view.isUserInteractionEnabled = false
        view.onHierarchyChange = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.syncAttachment(from: view)
        }
        return view
    }

    func updateUIView(_ uiView: ObserverHostView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isEnabled = isEnabled
        coordinator.onLongPressRecognized = onLongPressRecognized
        coordinator.syncAttachment(from: uiView)
    }

    static func dismantleUIView(_ uiView: ObserverHostView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class ObserverHostView: UIView {
        var onHierarchyChange: (() -> Void)?

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            onHierarchyChange?()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onHierarchyChange?()
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool = false
        var onLongPressRecognized: ((CGPoint) -> Void)?

        private weak var scrollView: UIScrollView?
        private var recognizer: UILongPressGestureRecognizer?

        func syncAttachment(from view: UIView) {
            guard isEnabled else {
                detach()
                return
            }
            var cursor = view.superview
            var found: UIScrollView?
            while let current = cursor {
                if let candidate = current as? UIScrollView {
                    found = candidate
                    break
                }
                cursor = current.superview
            }
            guard let target = found else {
                detach()
                return
            }
            if scrollView === target, recognizer != nil { return }
            detach()

            let press = UILongPressGestureRecognizer(target: self, action: #selector(handlePress(_:)))
            press.minimumPressDuration = 0.42
            press.allowableMovement = 14
            press.cancelsTouchesInView = false
            press.delaysTouchesBegan = false
            press.delaysTouchesEnded = false
            press.delegate = self
            target.addGestureRecognizer(press)
            scrollView = target
            recognizer = press
        }

        func detach() {
            if let recognizer, let scrollView {
                scrollView.removeGestureRecognizer(recognizer)
            }
            recognizer = nil
            scrollView = nil
        }

        @objc private func handlePress(_ gesture: UILongPressGestureRecognizer) {
            guard isEnabled, gesture.state == .began, let scrollView else { return }
            let point = gesture.location(in: scrollView)
            onLongPressRecognized?(point)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
