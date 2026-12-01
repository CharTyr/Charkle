import CharkleCore
import SwiftUI
import UIKit

/// One drag-to-reorder gesture in the gallery: the lifted card, where the finger is (content coordinates),
/// and where it would land.
struct GalleryReorderSession: Equatable {
    let draggedID: UUID
    var contentPoint: CGPoint
    /// Finger offset inside the lifted card, so the proxy card stays under the finger.
    let grabOffset: CGSize
    let cardSize: CGSize
    var targetID: UUID?
    var zone: AssetReorderZone?
}

/// Long-press (0.16 s) on the gallery's own `UIScrollView` that lifts a card in reorder mode. A quick swipe
/// still scrolls (the press fails after 10 pt of movement); once lifted, scrolling pauses and the finger
/// near the top or bottom edge auto-scrolls at 60 Hz, stopping as soon as it leaves the edge or lifts.
struct GalleryReorderBridge: UIViewRepresentable {
    let isEnabled: Bool
    /// Return `true` to start a session for the card under the point (content coordinates).
    let onBegan: (CGPoint) -> Bool
    let onChanged: (CGPoint) -> Void
    /// `committed` is `false` when the gesture was cancelled.
    let onEnded: (CGPoint, Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.isHidden = true
        view.isUserInteractionEnabled = false
        view.onHierarchyChange = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.attachIfNeeded(from: view)
        }
        return view
    }

    func updateUIView(_ uiView: BridgeView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isEnabled = isEnabled
        coordinator.onBegan = onBegan
        coordinator.onChanged = onChanged
        coordinator.onEnded = onEnded
        coordinator.attachIfNeeded(from: uiView)
        if !isEnabled {
            coordinator.cancelActiveGesture()
        }
    }

    static func dismantleUIView(_ uiView: BridgeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class BridgeView: UIView {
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
        var isEnabled = false
        var onBegan: ((CGPoint) -> Bool)?
        var onChanged: ((CGPoint) -> Void)?
        var onEnded: ((CGPoint, Bool) -> Void)?

        private weak var scrollView: UIScrollView?
        private var recognizer: UILongPressGestureRecognizer?
        private var isSessionActive = false
        private var autoScrollTimer: Timer?

        func attachIfNeeded(from view: UIView) {
            var cursor = view.superview
            var found: UIScrollView?
            while let current = cursor {
                if let candidate = current as? UIScrollView {
                    found = candidate
                    break
                }
                cursor = current.superview
            }
            guard let found, found !== scrollView else { return }
            detach()
            scrollView = found
            let press = UILongPressGestureRecognizer(target: self, action: #selector(handlePress(_:)))
            press.minimumPressDuration = 0.16
            press.allowableMovement = 10
            press.delegate = self
            found.addGestureRecognizer(press)
            recognizer = press
        }

        func detach() {
            stopAutoScroll()
            if let scrollView, let recognizer {
                scrollView.removeGestureRecognizer(recognizer)
                scrollView.isScrollEnabled = true
            }
            recognizer = nil
            scrollView = nil
            isSessionActive = false
        }

        func cancelActiveGesture() {
            guard isSessionActive, let recognizer else { return }
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            isEnabled
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Waiting for the hold must not block the scroll view's pan (a quick swipe still scrolls).
            otherGestureRecognizer === scrollView?.panGestureRecognizer
        }

        @objc private func handlePress(_ press: UILongPressGestureRecognizer) {
            guard let scrollView else { return }
            let point = press.location(in: scrollView)
            switch press.state {
            case .began:
                guard isEnabled, onBegan?(point) == true else {
                    press.isEnabled = false
                    press.isEnabled = true
                    return
                }
                isSessionActive = true
                // Stop any coasting and pause scrolling while the card is lifted.
                scrollView.setContentOffset(scrollView.contentOffset, animated: false)
                scrollView.isScrollEnabled = false
            case .changed:
                guard isSessionActive else { return }
                onChanged?(point)
                updateAutoScroll(viewportY: point.y - scrollView.bounds.minY)
            case .ended, .cancelled, .failed:
                guard isSessionActive else { return }
                isSessionActive = false
                stopAutoScroll()
                scrollView.isScrollEnabled = true
                onEnded?(point, press.state == .ended)
            default:
                break
            }
        }

        private func edgeDelta(viewportY: CGFloat) -> CGFloat {
            guard let scrollView else { return 0 }
            return CustomAssetOrderEngine.computeEdgeAutoScrollDelta(
                pointerY: viewportY,
                topBoundary: scrollView.adjustedContentInset.top,
                bottomBoundary: scrollView.bounds.height - scrollView.adjustedContentInset.bottom
            )
        }

        private func updateAutoScroll(viewportY: CGFloat) {
            if edgeDelta(viewportY: viewportY) == 0 {
                stopAutoScroll()
                return
            }
            guard autoScrollTimer == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.autoScrollTick()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            autoScrollTimer = timer
        }

        private func autoScrollTick() {
            guard isSessionActive, let scrollView, let recognizer else {
                stopAutoScroll()
                return
            }
            let pointInView = recognizer.location(in: scrollView)
            let delta = edgeDelta(viewportY: pointInView.y - scrollView.bounds.minY)
            guard delta != 0 else {
                stopAutoScroll()
                return
            }
            let minY = -scrollView.adjustedContentInset.top
            let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
            let nextY = min(maxY, max(minY, scrollView.contentOffset.y + delta))
            guard nextY != scrollView.contentOffset.y else { return }
            scrollView.contentOffset.y = nextY
            onChanged?(recognizer.location(in: scrollView))
        }

        private func stopAutoScroll() {
            autoScrollTimer?.invalidate()
            autoScrollTimer = nil
        }
    }
}

/// Insertion marker: a 3 pt accent capsule before / after the target card (horizontal in a single column,
/// vertical beside the card in multi-column layouts), with small end dots.
struct GalleryReorderIndicator: View {
    let rect: CGRect
    let zone: AssetReorderZone
    let isSingleColumn: Bool
    let spacing: CGFloat
    let color: Color

    var body: some View {
        if isSingleColumn {
            let y = zone == .before ? rect.minY - spacing / 2 : rect.maxY + spacing / 2
            capsule(length: rect.width, vertical: false)
                .position(x: rect.midX, y: y)
        } else {
            let x = zone == .before ? rect.minX - max(2, spacing / 2) : rect.maxX + max(2, spacing / 2)
            capsule(length: rect.height, vertical: true)
                .position(x: x, y: rect.midY)
        }
    }

    private func capsule(length: CGFloat, vertical: Bool) -> some View {
        ZStack {
            Capsule()
                .fill(color)
                .frame(width: vertical ? 3 : length, height: vertical ? length : 3)
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .offset(x: vertical ? 0 : -length / 2, y: vertical ? -length / 2 : 0)
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .offset(x: vertical ? 0 : length / 2, y: vertical ? length / 2 : 0)
        }
        .allowsHitTesting(false)
    }
}

/// Banner shown while reorder mode is on.
struct GalleryReorderModeBanner: View {
    let onDone: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(MobileTheme.accent(for: colorScheme))
            Text("按住卡片拖动调整顺序")
                .font(.system(size: 13, weight: .semibold))
            Button("完成", action: onDone)
                .font(.system(size: 13, weight: .semibold))
                .buttonStyle(MobileButtonStyle(.accent, size: .xs))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .charkleFloatingCapsule()
    }
}
