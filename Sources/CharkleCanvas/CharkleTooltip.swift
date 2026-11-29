import AppKit
import Observation
import QuartzCore
import SwiftUI

// MARK: - Public Tooltip Types

/// Preferred placement edge of a floating `CharkleTooltip` relative to its trigger view.
public nonisolated enum CharkleTooltipEdge: String, CaseIterable, Hashable, Sendable {
    case top
    case bottom
    case leading
    case trailing
}

/// Immutable value snapshot describing one tooltip trigger and its screen-space anchor geometry.
public nonisolated struct CharkleTooltipDescriptor: Equatable, Sendable {
    public let triggerID: UUID
    public let text: String
    public let shortcut: String?
    public let group: String?
    public let edge: CharkleTooltipEdge
    public let anchorScreenRect: CGRect

    public init(
        triggerID: UUID,
        text: String,
        shortcut: String? = nil,
        group: String? = nil,
        edge: CharkleTooltipEdge = .bottom,
        anchorScreenRect: CGRect
    ) {
        self.triggerID = triggerID
        self.text = text
        self.shortcut = shortcut
        self.group = group
        self.edge = edge
        self.anchorScreenRect = anchorScreenRect
    }
}

/// Side-effect instruction emitted by `CharkleTooltipStateMachine` for the coordinator to execute.
public nonisolated enum CharkleTooltipEffect: Equatable, Sendable {
    case none
    case cancelPending
    case scheduleOpen(triggerID: UUID, delayMs: Int, hideCurrent: Bool)
    case show(item: CharkleTooltipDescriptor, animated: Bool)
    case morphInPlace(item: CharkleTooltipDescriptor)
    case hide(animated: Bool)
}

// MARK: - Pure Testable Single-Clock Tooltip State Machine

/// Pure, deterministic state machine governing Charkle's grouped macOS tooltips:
/// - Single app-wide timer clock (`500ms` cold open; moving before open restarts the `500ms` wait).
/// - In-group warm handoff: gliding between siblings in the same `group` moves the same tooltip
///   in place with `0ms` wait and zero fade-out/fade-in flicker.
/// - Leaving a group hides immediately (`0ms` close delay, `60ms` fade-out) and opens a `400ms`
///   warm window (`warmGroupID` / `warmUntil`) for `0ms` re-entry before resetting to `500ms`.
/// - Mouse press hides immediately and suppresses that trigger until the pointer leaves it.
/// - Keyboard focus shows at `0ms`; Escape hides immediately.
public nonisolated struct CharkleTooltipStateMachine: Sendable, Equatable {
    public let openDelayMs: Int
    public let warmWindowSeconds: TimeInterval
    public let gapMorphToleranceSeconds: TimeInterval

    public private(set) var visibleItem: CharkleTooltipDescriptor?
    public private(set) var pendingItem: CharkleTooltipDescriptor?
    public private(set) var hoveredTriggerID: UUID?
    public private(set) var suppressedTriggerID: UUID?
    public private(set) var warmGroupID: String?
    public private(set) var warmUntil: TimeInterval?
    public private(set) var isShownForKeyboardFocus: Bool = false

    private var fadingOutGroupID: String?
    private var fadingOutUntil: TimeInterval?

    public init(
        openDelayMs: Int = CharkleHoverTimings.labelOpenDelayMs,
        warmWindowSeconds: TimeInterval = CharkleHoverTimings.labelWarmWindowSeconds,
        gapMorphToleranceSeconds: TimeInterval = CharkleHoverTimings.labelGroupGapToleranceSeconds
    ) {
        self.openDelayMs = max(0, openDelayMs)
        self.warmWindowSeconds = max(0, warmWindowSeconds)
        self.gapMorphToleranceSeconds = max(0, gapMorphToleranceSeconds)
    }

    public var isArmedOrVisible: Bool {
        visibleItem != nil || pendingItem != nil
    }

    public mutating func pointerEntered(
        _ item: CharkleTooltipDescriptor,
        at now: TimeInterval
    ) -> CharkleTooltipEffect {
        hoveredTriggerID = item.triggerID

        // Press suppression keeps the tooltip hidden on the pressed trigger until pointer leaves.
        if suppressedTriggerID == item.triggerID {
            return .none
        }
        suppressedTriggerID = nil
        isShownForKeyboardFocus = false

        // Same trigger already visible (e.g. dynamic text/frame refresh) -> update in place.
        if let current = visibleItem, current.triggerID == item.triggerID {
            visibleItem = item
            pendingItem = nil
            return .morphInPlace(item: item)
        }

        // Moving directly to a neighbour in the SAME open group -> 0ms in-place move & text swap.
        if let current = visibleItem,
           let group = item.group, !group.isEmpty,
           current.group == group {
            pendingItem = nil
            visibleItem = item
            warmGroupID = group
            warmUntil = nil
            fadingOutGroupID = nil
            fadingOutUntil = nil
            return .morphInPlace(item: item)
        }

        let hadDifferentVisible = (visibleItem != nil)
        if let previous = visibleItem, let previousGroup = previous.group, !previousGroup.isEmpty {
            warmGroupID = previousGroup
            warmUntil = now + warmWindowSeconds
        }
        visibleItem = nil

        // Entering a trigger in a group whose warm window is still active -> 0ms instant open
        // (or seamless in-place morph if still crossing the brief gap while fading out).
        if let group = item.group, !group.isEmpty,
           warmGroupID == group,
           let warmUntil, now <= warmUntil + 1e-9 {
            pendingItem = nil
            visibleItem = item
            self.warmUntil = nil
            let stillInGapMorph = (fadingOutGroupID == group)
                && (fadingOutUntil.map { now <= $0 + 1e-9 } ?? false)
            fadingOutGroupID = nil
            fadingOutUntil = nil
            return stillInGapMorph ? .morphInPlace(item: item) : .show(item: item, animated: true)
        }

        // Cold open (or moved to a different group after leaving): start/restart the single 500ms clock.
        pendingItem = item
        fadingOutGroupID = nil
        fadingOutUntil = nil
        return .scheduleOpen(
            triggerID: item.triggerID,
            delayMs: openDelayMs,
            hideCurrent: hadDifferentVisible
        )
    }

    public mutating func openTimerFired(
        for triggerID: UUID,
        at now: TimeInterval
    ) -> CharkleTooltipEffect {
        guard let pending = pendingItem,
              pending.triggerID == triggerID,
              hoveredTriggerID == triggerID,
              suppressedTriggerID != triggerID else {
            return .none
        }
        pendingItem = nil
        visibleItem = pending
        isShownForKeyboardFocus = false
        if let group = pending.group, !group.isEmpty {
            warmGroupID = group
        } else {
            warmGroupID = nil
        }
        warmUntil = nil
        fadingOutGroupID = nil
        fadingOutUntil = nil
        return .show(item: pending, animated: true)
    }

    public mutating func pointerExited(
        triggerID: UUID,
        at now: TimeInterval
    ) -> CharkleTooltipEffect {
        if suppressedTriggerID == triggerID {
            suppressedTriggerID = nil
        }
        if hoveredTriggerID == triggerID {
            hoveredTriggerID = nil
        }

        if pendingItem?.triggerID == triggerID {
            pendingItem = nil
            return .cancelPending
        }

        guard let current = visibleItem, current.triggerID == triggerID else {
            // Stale exit after SwiftUI already delivered enter on an adjacent sibling -> ignore.
            return .none
        }

        if let group = current.group, !group.isEmpty {
            warmGroupID = group
            warmUntil = now + warmWindowSeconds
            fadingOutGroupID = group
            fadingOutUntil = now + gapMorphToleranceSeconds
        } else {
            warmGroupID = nil
            warmUntil = nil
            fadingOutGroupID = nil
            fadingOutUntil = nil
        }

        visibleItem = nil
        isShownForKeyboardFocus = false
        return .hide(animated: true)
    }

    public mutating func pointerPressed(
        triggerID: UUID? = nil,
        at now: TimeInterval
    ) -> CharkleTooltipEffect {
        let target = triggerID ?? hoveredTriggerID ?? visibleItem?.triggerID ?? pendingItem?.triggerID
        suppressedTriggerID = target
        pendingItem = nil
        warmGroupID = nil
        warmUntil = nil
        fadingOutGroupID = nil
        fadingOutUntil = nil
        isShownForKeyboardFocus = false

        if visibleItem != nil {
            visibleItem = nil
            return .hide(animated: false)
        }
        return .cancelPending
    }

    public mutating func keyboardFocused(
        _ item: CharkleTooltipDescriptor,
        at now: TimeInterval
    ) -> CharkleTooltipEffect {
        pendingItem = nil
        suppressedTriggerID = nil
        isShownForKeyboardFocus = true

        let sameOpenGroup: Bool = {
            guard let current = visibleItem, let group = item.group, !group.isEmpty else { return false }
            return current.group == group
        }()

        visibleItem = item
        warmGroupID = item.group
        warmUntil = nil
        fadingOutGroupID = nil
        fadingOutUntil = nil
        return sameOpenGroup ? .morphInPlace(item: item) : .show(item: item, animated: true)
    }

    public mutating func keyboardUnfocused(
        triggerID: UUID,
        at now: TimeInterval
    ) -> CharkleTooltipEffect {
        guard isShownForKeyboardFocus, visibleItem?.triggerID == triggerID else {
            return .none
        }
        visibleItem = nil
        isShownForKeyboardFocus = false
        warmGroupID = nil
        warmUntil = nil
        fadingOutGroupID = nil
        fadingOutUntil = nil
        return .hide(animated: true)
    }

    public mutating func escapePressed(at now: TimeInterval) -> CharkleTooltipEffect {
        dismissAll(animated: false)
    }

    public mutating func updateIfMatching(_ item: CharkleTooltipDescriptor) -> CharkleTooltipEffect {
        if visibleItem?.triggerID == item.triggerID {
            visibleItem = item
            return .morphInPlace(item: item)
        }
        if pendingItem?.triggerID == item.triggerID {
            pendingItem = item
        }
        return .none
    }

    public mutating func triggerDisappeared(triggerID: UUID) -> CharkleTooltipEffect {
        if suppressedTriggerID == triggerID {
            suppressedTriggerID = nil
        }
        if hoveredTriggerID == triggerID {
            hoveredTriggerID = nil
        }
        if pendingItem?.triggerID == triggerID {
            pendingItem = nil
            return .cancelPending
        }
        if visibleItem?.triggerID == triggerID {
            visibleItem = nil
            isShownForKeyboardFocus = false
            return .hide(animated: false)
        }
        return .none
    }

    public mutating func dismissAll(animated: Bool = false) -> CharkleTooltipEffect {
        pendingItem = nil
        hoveredTriggerID = nil
        suppressedTriggerID = nil
        warmGroupID = nil
        warmUntil = nil
        fadingOutGroupID = nil
        fadingOutUntil = nil
        isShownForKeyboardFocus = false
        if visibleItem != nil {
            visibleItem = nil
            return .hide(animated: animated)
        }
        return .cancelPending
    }
}

// MARK: - Pure Testable Screen-Space Placement & Edge-Flip Geometry

public nonisolated enum CharkleTooltipLayout: Sendable {
    public nonisolated struct Placement: Equatable, Sendable {
        public let pillFrame: CGRect
        public let resolvedEdge: CharkleTooltipEdge

        public init(pillFrame: CGRect, resolvedEdge: CharkleTooltipEdge) {
            self.pillFrame = pillFrame
            self.resolvedEdge = resolvedEdge
        }
    }

    /// Computes the clamped screen-space rect for the visible tooltip pill (AppKit screen coordinates,
    /// `+Y` upward), flipping `preferredEdge` automatically if too close to the screen boundary.
    public static func place(
        anchorRect: CGRect,
        pillSize: CGSize,
        preferredEdge: CharkleTooltipEdge,
        visibleScreenFrame: CGRect,
        fullScreenFrame: CGRect? = nil,
        gap: CGFloat = 6.0,
        screenInset: CGFloat = 8.0
    ) -> Placement {
        guard visibleScreenFrame.width > 0, visibleScreenFrame.height > 0 else {
            let origin = candidateOrigin(
                anchorRect: anchorRect,
                pillSize: pillSize,
                edge: preferredEdge,
                gap: gap
            )
            return Placement(pillFrame: CGRect(origin: origin, size: pillSize), resolvedEdge: preferredEdge)
        }

        // Allow top-bezel floating panels (e.g. Notch Shelf) whose anchors live above `visibleFrame.maxY`
        // to resolve cleanly against the full display frame's top edge while keeping normal windows inside `visibleFrame`.
        var bounds = visibleScreenFrame.insetBy(dx: screenInset, dy: screenInset)
        if let fullScreenFrame, anchorRect.maxY > visibleScreenFrame.maxY {
            let extendedMaxY = max(bounds.maxY, fullScreenFrame.maxY - screenInset)
            bounds = CGRect(
                x: bounds.minX,
                y: bounds.minY,
                width: bounds.width,
                height: max(0, extendedMaxY - bounds.minY)
            )
        }

        let primaryOrigin = candidateOrigin(anchorRect: anchorRect, pillSize: pillSize, edge: preferredEdge, gap: gap)
        let primaryRect = CGRect(origin: primaryOrigin, size: pillSize)

        let opposite = oppositeEdge(of: preferredEdge)
        let resolvedEdge: CharkleTooltipEdge
        let chosenRect: CGRect

        if fitsPrimaryAxis(rect: primaryRect, edge: preferredEdge, in: bounds) {
            resolvedEdge = preferredEdge
            chosenRect = primaryRect
        } else {
            let flippedOrigin = candidateOrigin(anchorRect: anchorRect, pillSize: pillSize, edge: opposite, gap: gap)
            let flippedRect = CGRect(origin: flippedOrigin, size: pillSize)
            if fitsPrimaryAxis(rect: flippedRect, edge: opposite, in: bounds) {
                resolvedEdge = opposite
                chosenRect = flippedRect
            } else {
                // Both edges tight — pick whichever overflows less on its primary axis.
                let primaryOverflow = primaryAxisOverflow(rect: primaryRect, edge: preferredEdge, in: bounds)
                let flippedOverflow = primaryAxisOverflow(rect: flippedRect, edge: opposite, in: bounds)
                if flippedOverflow < primaryOverflow {
                    resolvedEdge = opposite
                    chosenRect = flippedRect
                } else {
                    resolvedEdge = preferredEdge
                    chosenRect = primaryRect
                }
            }
        }

        let maxX = max(bounds.minX, bounds.maxX - pillSize.width)
        let maxY = max(bounds.minY, bounds.maxY - pillSize.height)
        let clampedX = min(max(chosenRect.minX, bounds.minX), maxX)
        let clampedY = min(max(chosenRect.minY, bounds.minY), maxY)
        return Placement(
            pillFrame: CGRect(x: clampedX.rounded(), y: clampedY.rounded(), width: pillSize.width, height: pillSize.height),
            resolvedEdge: resolvedEdge
        )
    }

    private static func oppositeEdge(of edge: CharkleTooltipEdge) -> CharkleTooltipEdge {
        switch edge {
        case .top: .bottom
        case .bottom: .top
        case .leading: .trailing
        case .trailing: .leading
        }
    }

    private static func candidateOrigin(
        anchorRect: CGRect,
        pillSize: CGSize,
        edge: CharkleTooltipEdge,
        gap: CGFloat
    ) -> CGPoint {
        switch edge {
        case .top:
            CGPoint(
                x: anchorRect.midX - pillSize.width * 0.5,
                y: anchorRect.maxY + gap
            )
        case .bottom:
            CGPoint(
                x: anchorRect.midX - pillSize.width * 0.5,
                y: anchorRect.minY - gap - pillSize.height
            )
        case .leading:
            CGPoint(
                x: anchorRect.minX - gap - pillSize.width,
                y: anchorRect.midY - pillSize.height * 0.5
            )
        case .trailing:
            CGPoint(
                x: anchorRect.maxX + gap,
                y: anchorRect.midY - pillSize.height * 0.5
            )
        }
    }

    private static func fitsPrimaryAxis(rect: CGRect, edge: CharkleTooltipEdge, in bounds: CGRect) -> Bool {
        switch edge {
        case .top: rect.maxY <= bounds.maxY
        case .bottom: rect.minY >= bounds.minY
        case .leading: rect.minX >= bounds.minX
        case .trailing: rect.maxX <= bounds.maxX
        }
    }

    private static func primaryAxisOverflow(rect: CGRect, edge: CharkleTooltipEdge, in bounds: CGRect) -> CGFloat {
        switch edge {
        case .top: max(0, rect.maxY - bounds.maxY)
        case .bottom: max(0, bounds.minY - rect.minY)
        case .leading: max(0, bounds.minX - rect.minX)
        case .trailing: max(0, rect.maxX - bounds.maxX)
        }
    }
}

// MARK: - App-Wide Single-Clock Tooltip Coordinator & Lazy Floating NSPanel

@MainActor
@Observable
public final class CharkleTooltipCoordinator {
    public static let shared = CharkleTooltipCoordinator()

    public private(set) var visibleItem: CharkleTooltipDescriptor?

    @ObservationIgnored private var stateMachine = CharkleTooltipStateMachine()
    @ObservationIgnored private var openTask: Task<Void, Never>?
    @ObservationIgnored private var panel: CharkleTooltipPanel?
    @ObservationIgnored private var pillView: CharkleTooltipContentView?
    @ObservationIgnored private weak var currentHostWindow: NSWindow?
    @ObservationIgnored private var animationGeneration: UInt64 = 0
    @ObservationIgnored private var localEventMonitor: Any?
    @ObservationIgnored private var lifecycleObservers: [NSObjectProtocol] = []

    /// Strictly zero AppKit window/monitor work in `init()` (honors macOS 15 AttributeGraph guard
    /// and ensures 0.0% idle CPU before the first tooltip is ever requested).
    public init() {}

    // MARK: - Trigger Events

    public func pointerEntered(
        triggerID: UUID,
        text: String,
        shortcut: String? = nil,
        group: String? = nil,
        edge: CharkleTooltipEdge = .bottom,
        anchorScreenRect: CGRect,
        hostWindow: NSWindow?
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, anchorScreenRect.width > 0.5, anchorScreenRect.height > 0.5 else {
            return
        }
        guard canPresent(in: hostWindow) else {
            dismissAll(animated: false)
            return
        }

        let item = CharkleTooltipDescriptor(
            triggerID: triggerID,
            text: trimmed,
            shortcut: normalizedShortcut(shortcut),
            group: normalizedGroup(group),
            edge: edge,
            anchorScreenRect: anchorScreenRect
        )
        currentHostWindow = hostWindow
        let effect = stateMachine.pointerEntered(item, at: ProcessInfo.processInfo.systemUptime)
        apply(effect, hostWindow: hostWindow)
    }

    public func pointerExited(triggerID: UUID) {
        let effect = stateMachine.pointerExited(triggerID: triggerID, at: ProcessInfo.processInfo.systemUptime)
        apply(effect, hostWindow: currentHostWindow)
    }

    public func suppressForPress(triggerID: UUID? = nil) {
        let effect = stateMachine.pointerPressed(triggerID: triggerID, at: ProcessInfo.processInfo.systemUptime)
        apply(effect, hostWindow: currentHostWindow)
    }

    public func showForKeyboardFocus(
        _ item: CharkleTooltipDescriptor,
        hostWindow: NSWindow? = nil
    ) {
        let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, item.anchorScreenRect.width > 0.5, item.anchorScreenRect.height > 0.5 else {
            return
        }
        let resolvedWindow = hostWindow ?? NSApp?.keyWindow
        guard canPresent(in: resolvedWindow) else { return }

        let normalized = CharkleTooltipDescriptor(
            triggerID: item.triggerID,
            text: trimmed,
            shortcut: normalizedShortcut(item.shortcut),
            group: normalizedGroup(item.group),
            edge: item.edge,
            anchorScreenRect: item.anchorScreenRect
        )
        currentHostWindow = resolvedWindow
        let effect = stateMachine.keyboardFocused(normalized, at: ProcessInfo.processInfo.systemUptime)
        apply(effect, hostWindow: resolvedWindow)
    }

    public func showForKeyboardFocus(
        triggerID: UUID,
        text: String,
        shortcut: String? = nil,
        group: String? = nil,
        edge: CharkleTooltipEdge = .bottom,
        anchorScreenRect: CGRect,
        hostWindow: NSWindow? = nil
    ) {
        showForKeyboardFocus(
            CharkleTooltipDescriptor(
                triggerID: triggerID,
                text: text,
                shortcut: shortcut,
                group: group,
                edge: edge,
                anchorScreenRect: anchorScreenRect
            ),
            hostWindow: hostWindow
        )
    }

    public func clearKeyboardFocus(triggerID: UUID) {
        let effect = stateMachine.keyboardUnfocused(triggerID: triggerID, at: ProcessInfo.processInfo.systemUptime)
        apply(effect, hostWindow: currentHostWindow)
    }

    public func updateTriggerContentIfActive(
        triggerID: UUID,
        text: String?,
        shortcut: String? = nil,
        group: String? = nil,
        edge: CharkleTooltipEdge = .bottom,
        anchorScreenRect: CGRect?,
        hostWindow: NSWindow?
    ) {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            triggerDisappeared(triggerID: triggerID)
            return
        }
        guard let anchorScreenRect, anchorScreenRect.width > 0.5, anchorScreenRect.height > 0.5 else {
            return
        }
        let item = CharkleTooltipDescriptor(
            triggerID: triggerID,
            text: trimmed,
            shortcut: normalizedShortcut(shortcut),
            group: normalizedGroup(group),
            edge: edge,
            anchorScreenRect: anchorScreenRect
        )
        let effect = stateMachine.updateIfMatching(item)
        if effect != .none {
            apply(effect, hostWindow: hostWindow ?? currentHostWindow)
        }
    }

    public func triggerDisappeared(triggerID: UUID) {
        let effect = stateMachine.triggerDisappeared(triggerID: triggerID)
        apply(effect, hostWindow: currentHostWindow)
    }

    public func dismissAll(animated: Bool = false) {
        let effect = stateMachine.dismissAll(animated: animated)
        apply(effect, hostWindow: currentHostWindow)
    }

    // MARK: - Effect Execution

    private func apply(_ effect: CharkleTooltipEffect, hostWindow: NSWindow?) {
        visibleItem = stateMachine.visibleItem

        switch effect {
        case .none:
            return

        case .cancelPending:
            cancelOpenTimer()
            tearDownTransientMonitorsIfIdle()

        case .scheduleOpen(let triggerID, let delayMs, let hideCurrent):
            if hideCurrent {
                hidePanel(animated: true)
            }
            installTransientMonitors(for: hostWindow)
            scheduleSingleOpenTimer(triggerID: triggerID, delayMs: delayMs, hostWindow: hostWindow)

        case .show(let item, let animated):
            cancelOpenTimer()
            installTransientMonitors(for: hostWindow)
            presentPanel(for: item, hostWindow: hostWindow, isMorph: false, animated: animated)

        case .morphInPlace(let item):
            cancelOpenTimer()
            installTransientMonitors(for: hostWindow)
            presentPanel(for: item, hostWindow: hostWindow, isMorph: true, animated: true)

        case .hide(let animated):
            cancelOpenTimer()
            hidePanel(animated: animated)
        }
    }

    private func scheduleSingleOpenTimer(triggerID: UUID, delayMs: Int, hostWindow: NSWindow?) {
        cancelOpenTimer()
        openTask = Task { @MainActor [weak self, weak hostWindow] in
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
            guard let self, !Task.isCancelled else { return }
            guard self.canPresent(in: hostWindow) else {
                self.dismissAll(animated: false)
                return
            }
            let effect = self.stateMachine.openTimerFired(
                for: triggerID,
                at: ProcessInfo.processInfo.systemUptime
            )
            self.apply(effect, hostWindow: hostWindow)
        }
    }

    private func cancelOpenTimer() {
        openTask?.cancel()
        openTask = nil
    }

    // MARK: - Lazy Floating NSPanel Presentation

    private func ensurePanel() -> (CharkleTooltipPanel, CharkleTooltipContentView) {
        if let panel, let pillView {
            return (panel, pillView)
        }
        let content = CharkleTooltipContentView()
        let created = CharkleTooltipPanel(contentView: content)
        self.panel = created
        self.pillView = content
        return (created, content)
    }

    private func presentPanel(
        for item: CharkleTooltipDescriptor,
        hostWindow: NSWindow?,
        isMorph: Bool,
        animated: Bool
    ) {
        let (panel, contentView) = ensurePanel()
        animationGeneration &+= 1

        // Match host window appearance so Dark Notch Shelf always gets dark tooltips even in Light Mode.
        if let appearance = hostWindow?.effectiveAppearance ?? NSApp?.effectiveAppearance {
            panel.appearance = appearance
            contentView.appearance = appearance
        }

        // Keep strictly above the host window (supports main windows, popovers, sheets, and Notch Shelf).
        let baseLevel = NSWindow.Level.popUpMenu.rawValue
        let hostLevel = (hostWindow?.level.rawValue ?? 0) + 1
        panel.level = NSWindow.Level(rawValue: max(baseLevel, hostLevel))

        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        let pillSize = contentView.configure(
            text: item.text,
            shortcut: item.shortcut,
            reduceTransparency: reduceTransparency
        )

        let screen = screenContaining(rect: item.anchorScreenRect, hostWindow: hostWindow)
        let visibleFrame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let fullFrame = screen?.frame
        let placement = CharkleTooltipLayout.place(
            anchorRect: item.anchorScreenRect,
            pillSize: pillSize,
            preferredEdge: item.edge,
            visibleScreenFrame: visibleFrame,
            fullScreenFrame: fullFrame
        )

        let targetPanelFrame = contentView.expandedPanelFrame(forPillFrame: placement.pillFrame)

        if isMorph && panel.isVisible {
            let previousFrame = panel.frame
            let jumpDistance = hypot(
                targetPanelFrame.midX - previousFrame.midX,
                targetPanelFrame.midY - previousFrame.midY
            )
            let shouldGlidePosition = !reduceMotion && jumpDistance > 0.5 && jumpDistance < 380

            panel.orderFront(nil)

            if shouldGlidePosition {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.11
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
                    ctx.allowsImplicitAnimation = true
                    panel.animator().setFrame(targetPanelFrame, display: true)
                    if panel.alphaValue < 0.99 {
                        panel.animator().alphaValue = 1.0
                    }
                }
            } else {
                panel.setFrame(targetPanelFrame, display: true)
                if panel.alphaValue < 0.99 {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.08
                        ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
                        panel.animator().alphaValue = 1.0
                    }
                } else {
                    panel.alphaValue = 1.0
                }
            }
            return
        }

        // Fresh entrance: position synchronously first, then pure opacity fade-in (140ms easeOut).
        panel.setFrame(targetPanelFrame, display: true)
        if animated {
            panel.alphaValue = 0.0
            panel.orderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = CharkleHoverTimings.labelFadeInSeconds
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
                panel.animator().alphaValue = 1.0
            }
        } else {
            panel.alphaValue = 1.0
            panel.orderFront(nil)
        }
    }

    private func hidePanel(animated: Bool) {
        animationGeneration &+= 1
        let gen = animationGeneration

        guard let panel, panel.isVisible else {
            tearDownTransientMonitorsIfIdle()
            return
        }

        guard animated else {
            panel.alphaValue = 0.0
            panel.orderOut(nil)
            tearDownTransientMonitorsIfIdle()
            return
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = CharkleHoverTimings.labelFadeOutSeconds
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
            panel.animator().alphaValue = 0.0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.animationGeneration == gen else { return }
                self.panel?.orderOut(nil)
                self.tearDownTransientMonitorsIfIdle()
            }
        }
    }

    // MARK: - Active-Only Event & Lifecycle Monitors (0.0% Idle Overhead)

    private func installTransientMonitors(for hostWindow: NSWindow?) {
        if localEventMonitor == nil {
            let mask: NSEvent.EventTypeMask = [
                .leftMouseDown,
                .rightMouseDown,
                .otherMouseDown,
                .keyDown,
                .scrollWheel
            ]
            localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                guard let self else { return event }
                switch event.type {
                case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                    self.suppressForPress(triggerID: nil)
                case .keyDown:
                    if event.keyCode == 53 { // Escape
                        let effect = self.stateMachine.escapePressed(at: ProcessInfo.processInfo.systemUptime)
                        self.apply(effect, hostWindow: self.currentHostWindow)
                    }
                case .scrollWheel:
                    if abs(event.scrollingDeltaY) > 0.5 || abs(event.scrollingDeltaX) > 0.5 {
                        self.dismissAll(animated: true)
                    }
                default:
                    break
                }
                return event
            }
        }

        removeLifecycleObservers()
        let nc = NotificationCenter.default
        if let hostWindow {
            let dismissNames: [Notification.Name] = [
                NSWindow.didResignKeyNotification,
                NSWindow.willCloseNotification,
                NSWindow.didMoveNotification,
                NSWindow.didResizeNotification
            ]
            for name in dismissNames {
                lifecycleObservers.append(
                    nc.addObserver(forName: name, object: hostWindow, queue: nil) { [weak self] _ in
                        Task { @MainActor [weak self] in
                            self?.dismissAll(animated: false)
                        }
                    }
                )
            }
        }
        lifecycleObservers.append(
            nc.addObserver(forName: NSApplication.didResignActiveNotification, object: NSApp, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    // Keep tooltips working on floating non-activating panels (e.g. Notch Shelf) while app is inactive.
                    if let panel = self.currentHostWindow as? NSPanel, panel.isFloatingPanel {
                        return
                    }
                    self.dismissAll(animated: false)
                }
            }
        )
        lifecycleObservers.append(
            nc.addObserver(forName: NSApplication.didHideNotification, object: NSApp, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.dismissAll(animated: false)
                }
            }
        )
    }

    private func tearDownTransientMonitorsIfIdle() {
        guard !stateMachine.isArmedOrVisible, panel?.isVisible != true else { return }
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
        removeLifecycleObservers()
        currentHostWindow = nil
    }

    private func removeLifecycleObservers() {
        for token in lifecycleObservers {
            NotificationCenter.default.removeObserver(token)
        }
        lifecycleObservers.removeAll(keepingCapacity: true)
    }

    // MARK: - Helpers

    private func canPresent(in hostWindow: NSWindow?) -> Bool {
        guard NSApp?.isHidden != true else { return false }
        guard let hostWindow else { return true }
        guard hostWindow.isVisible, hostWindow.occlusionState.contains(.visible) else { return false }
        if let panel = hostWindow as? NSPanel, panel.isFloatingPanel {
            return true
        }
        return NSApp?.isActive == true
    }

    private func screenContaining(rect: CGRect, hostWindow: NSWindow?) -> NSScreen? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.first(where: { $0.frame.contains(center) })
            ?? hostWindow?.screen
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func normalizedShortcut(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func normalizedGroup(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

// MARK: - Native Non-Activating Floating Tooltip NSPanel & Pill View

private final class CharkleTooltipPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentView: NSView) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.contentView = contentView
        self.isOpaque = false
        self.backgroundColor = .clear
        self.ignoresMouseEvents = true
        self.hasShadow = false
        self.level = .popUpMenu
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        self.hidesOnDeactivate = false
        self.isReleasedWhenClosed = false
        self.animationBehavior = .none
    }
}

private final class CharkleTooltipContentView: NSView {
    private static let shadowInsetLeft: CGFloat = 10
    private static let shadowInsetRight: CGFloat = 10
    private static let shadowInsetTop: CGFloat = 8
    private static let shadowInsetBottom: CGFloat = 12

    private static let pillCornerRadius: CGFloat = 7
    private static let maxPillWidth: CGFloat = 280
    private static let horizontalPaddingLeading: CGFloat = 9
    private static let horizontalPaddingTrailingNoShortcut: CGFloat = 9
    private static let horizontalPaddingTrailingWithShortcut: CGFloat = 6
    private static let verticalPadding: CGFloat = 5
    private static let labelShortcutGap: CGFloat = 6
    private static let shortcutHorizontalPadding: CGFloat = 4.5
    private static let shortcutVerticalPadding: CGFloat = 1.5

    private let shadowHostLayer = CALayer()
    private let pillLayer = CALayer()
    private let titleField = NSTextField(labelWithString: "")
    private let shortcutBadgeLayer = CALayer()
    private let shortcutField = NSTextField(labelWithString: "")

    private static let noImplicitActions: [String: CAAction] = [
        "bounds": NSNull(),
        "position": NSNull(),
        "frame": NSNull(),
        "backgroundColor": NSNull(),
        "borderColor": NSNull(),
        "borderWidth": NSNull(),
        "shadowColor": NSNull(),
        "shadowOpacity": NSNull(),
        "shadowRadius": NSNull(),
        "shadowOffset": NSNull(),
        "shadowPath": NSNull(),
        "hidden": NSNull()
    ]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        shadowHostLayer.actions = Self.noImplicitActions
        shadowHostLayer.masksToBounds = false

        pillLayer.actions = Self.noImplicitActions
        pillLayer.cornerRadius = Self.pillCornerRadius
        pillLayer.cornerCurve = .continuous
        pillLayer.masksToBounds = true

        shortcutBadgeLayer.actions = Self.noImplicitActions
        shortcutBadgeLayer.cornerRadius = 4
        shortcutBadgeLayer.cornerCurve = .continuous
        shortcutBadgeLayer.masksToBounds = true

        titleField.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 1
        titleField.isBezeled = false
        titleField.drawsBackground = false
        titleField.isEditable = false
        titleField.isSelectable = false

        shortcutField.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
        shortcutField.alignment = .center
        shortcutField.lineBreakMode = .byClipping
        shortcutField.maximumNumberOfLines = 1
        shortcutField.isBezeled = false
        shortcutField.drawsBackground = false
        shortcutField.isEditable = false
        shortcutField.isSelectable = false

        layer?.addSublayer(shadowHostLayer)
        shadowHostLayer.addSublayer(pillLayer)
        pillLayer.addSublayer(shortcutBadgeLayer)
        addSubview(titleField)
        addSubview(shortcutField)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func expandedPanelFrame(forPillFrame pillFrame: CGRect) -> CGRect {
        CGRect(
            x: pillFrame.minX - Self.shadowInsetLeft,
            y: pillFrame.minY - Self.shadowInsetBottom,
            width: pillFrame.width + Self.shadowInsetLeft + Self.shadowInsetRight,
            height: pillFrame.height + Self.shadowInsetTop + Self.shadowInsetBottom
        )
    }

    @discardableResult
    func configure(text: String, shortcut: String?, reduceTransparency: Bool) -> CGSize {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let hasShortcut = (shortcut != nil && !(shortcut?.isEmpty ?? true))

        titleField.stringValue = text
        titleField.textColor = isDark
            ? NSColor(srgbRed: 0.957, green: 0.961, blue: 0.969, alpha: 0.96)
            : NSColor(srgbRed: 0.114, green: 0.122, blue: 0.137, alpha: 0.96)

        if let shortcut, hasShortcut {
            shortcutField.stringValue = shortcut
            shortcutField.isHidden = false
            shortcutField.textColor = isDark
                ? NSColor(srgbRed: 0.690, green: 0.714, blue: 0.753, alpha: 0.95)
                : NSColor(srgbRed: 0.349, green: 0.373, blue: 0.412, alpha: 0.95)
        } else {
            shortcutField.stringValue = ""
            shortcutField.isHidden = true
        }

        let shortcutTextSize = hasShortcut ? shortcutField.sizeThatFits(NSSize(width: 120, height: 20)) : .zero
        let shortcutBadgeWidth = hasShortcut
            ? ceil(shortcutTextSize.width + Self.shortcutHorizontalPadding * 2)
            : 0
        let shortcutBadgeHeight = hasShortcut
            ? ceil(shortcutTextSize.height + Self.shortcutVerticalPadding * 2)
            : 0

        let trailingPad = hasShortcut
            ? Self.horizontalPaddingTrailingWithShortcut
            : Self.horizontalPaddingTrailingNoShortcut
        let reservedForShortcut = hasShortcut ? (Self.labelShortcutGap + shortcutBadgeWidth) : 0
        let maxTitleWidth = max(40, Self.maxPillWidth - Self.horizontalPaddingLeading - trailingPad - reservedForShortcut)

        let rawTitleSize = titleField.sizeThatFits(NSSize(width: maxTitleWidth, height: 20))
        let titleWidth = min(maxTitleWidth, ceil(rawTitleSize.width))
        let titleHeight = ceil(rawTitleSize.height)

        let contentHeight = max(titleHeight, shortcutBadgeHeight)
        let pillWidth = ceil(Self.horizontalPaddingLeading + titleWidth + reservedForShortcut + trailingPad)
        let pillHeight = ceil(contentHeight + Self.verticalPadding * 2)

        let pillOriginX = Self.shadowInsetLeft
        let pillOriginY = Self.shadowInsetBottom
        let pillRect = CGRect(x: pillOriginX, y: pillOriginY, width: pillWidth, height: pillHeight)

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        shadowHostLayer.frame = pillRect
        shadowHostLayer.contentsScale = scale
        shadowHostLayer.shadowColor = NSColor.black.cgColor
        shadowHostLayer.shadowOpacity = isDark ? 0.38 : 0.14
        shadowHostLayer.shadowRadius = 6
        shadowHostLayer.shadowOffset = CGSize(width: 0, height: -2)
        shadowHostLayer.shadowPath = CGPath(
            roundedRect: CGRect(origin: .zero, size: pillRect.size),
            cornerWidth: Self.pillCornerRadius,
            cornerHeight: Self.pillCornerRadius,
            transform: nil
        )

        pillLayer.frame = CGRect(origin: .zero, size: pillRect.size)
        pillLayer.contentsScale = scale
        if isDark {
            pillLayer.backgroundColor = reduceTransparency
                ? NSColor(srgbRed: 0.102, green: 0.110, blue: 0.125, alpha: 1.0).cgColor
                : NSColor(srgbRed: 0.125, green: 0.133, blue: 0.153, alpha: 0.95).cgColor
            pillLayer.borderColor = NSColor.white.withAlphaComponent(reduceTransparency ? 0.26 : 0.14).cgColor
        } else {
            pillLayer.backgroundColor = reduceTransparency
                ? NSColor.white.cgColor
                : NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.97).cgColor
            pillLayer.borderColor = NSColor.black.withAlphaComponent(reduceTransparency ? 0.24 : 0.11).cgColor
        }
        pillLayer.borderWidth = reduceTransparency ? 1.0 : 0.5

        let titleX = pillOriginX + Self.horizontalPaddingLeading
        let titleY = pillOriginY + ((pillHeight - titleHeight) * 0.5).rounded()
        titleField.frame = CGRect(x: titleX, y: titleY, width: titleWidth, height: titleHeight)

        if hasShortcut {
            let badgeLocalX = Self.horizontalPaddingLeading + titleWidth + Self.labelShortcutGap
            let badgeLocalY = ((pillHeight - shortcutBadgeHeight) * 0.5).rounded()
            shortcutBadgeLayer.isHidden = false
            shortcutBadgeLayer.frame = CGRect(
                x: badgeLocalX,
                y: badgeLocalY,
                width: shortcutBadgeWidth,
                height: shortcutBadgeHeight
            )
            shortcutBadgeLayer.contentsScale = scale
            shortcutBadgeLayer.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(reduceTransparency ? 0.16 : 0.10).cgColor
                : NSColor.black.withAlphaComponent(reduceTransparency ? 0.11 : 0.06).cgColor

            shortcutField.frame = CGRect(
                x: pillOriginX + badgeLocalX + Self.shortcutHorizontalPadding,
                y: pillOriginY + badgeLocalY + ((shortcutBadgeHeight - ceil(shortcutTextSize.height)) * 0.5).rounded(),
                width: ceil(shortcutTextSize.width),
                height: ceil(shortcutTextSize.height)
            )
        } else {
            shortcutBadgeLayer.isHidden = true
        }

        CATransaction.commit()

        return CGSize(width: pillWidth, height: pillHeight)
    }
}

// MARK: - Zero-Hit-Test Anchor Bridge & SwiftUI Modifier

private final class CharkleTooltipAnchorNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    func screenRectAndWindow() -> (rect: CGRect, window: NSWindow)? {
        guard let window else { return nil }
        let rectInWindow = convert(bounds, to: nil)
        guard rectInWindow.width > 0.5, rectInWindow.height > 0.5 else { return nil }
        let screenRect = window.convertToScreen(rectInWindow)
        return (screenRect, window)
    }
}

@MainActor
private final class CharkleTooltipAnchorBox {
    weak var view: CharkleTooltipAnchorNSView?
}

private struct CharkleTooltipAnchorRepresentable: NSViewRepresentable {
    let box: CharkleTooltipAnchorBox

    func makeNSView(context: Context) -> CharkleTooltipAnchorNSView {
        let view = CharkleTooltipAnchorNSView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: CharkleTooltipAnchorNSView, context: Context) {
        box.view = nsView
    }
}

private struct CharkleTooltipModifier: ViewModifier {
    @Environment(\.charkleOverlayInteractionSuspended) private var isOverlayInteractionSuspended

    let text: String?
    let shortcut: String?
    let group: String?
    let edge: CharkleTooltipEdge

    @State private var triggerID = UUID()
    @State private var anchorBox = CharkleTooltipAnchorBox()
    @State private var isHovered: Bool = false

    private var normalizedText: String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private var accessibilityHintText: String {
        guard let normalizedText else { return "" }
        if let shortcut, !shortcut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(normalizedText) (\(shortcut))"
        }
        return normalizedText
    }

    func body(content: Content) -> some View {
        content
            .background {
                if normalizedText != nil {
                    CharkleTooltipAnchorRepresentable(box: anchorBox)
                        .allowsHitTesting(false)
                }
            }
            .onHover { hovering in
                isHovered = hovering
                guard let normalizedText else { return }
                if !hovering || isOverlayInteractionSuspended {
                    CharkleTooltipCoordinator.shared.pointerExited(triggerID: triggerID)
                    return
                }
                guard let anchor = anchorBox.view?.screenRectAndWindow() else { return }
                CharkleTooltipCoordinator.shared.pointerEntered(
                    triggerID: triggerID,
                    text: normalizedText,
                    shortcut: shortcut,
                    group: group,
                    edge: edge,
                    anchorScreenRect: anchor.rect,
                    hostWindow: anchor.window
                )
            }
            .onChange(of: isOverlayInteractionSuspended) { _, suspended in
                if suspended {
                    isHovered = false
                    CharkleTooltipCoordinator.shared.triggerDisappeared(triggerID: triggerID)
                }
            }
            .onChange(of: normalizedText) { _, newValue in
                guard isHovered else { return }
                let anchor = anchorBox.view?.screenRectAndWindow()
                CharkleTooltipCoordinator.shared.updateTriggerContentIfActive(
                    triggerID: triggerID,
                    text: newValue,
                    shortcut: shortcut,
                    group: group,
                    edge: edge,
                    anchorScreenRect: anchor?.rect,
                    hostWindow: anchor?.window
                )
            }
            .onChange(of: shortcut) { _, newShortcut in
                guard isHovered else { return }
                let anchor = anchorBox.view?.screenRectAndWindow()
                CharkleTooltipCoordinator.shared.updateTriggerContentIfActive(
                    triggerID: triggerID,
                    text: normalizedText,
                    shortcut: newShortcut,
                    group: group,
                    edge: edge,
                    anchorScreenRect: anchor?.rect,
                    hostWindow: anchor?.window
                )
            }
            .onDisappear {
                isHovered = false
                CharkleTooltipCoordinator.shared.triggerDisappeared(triggerID: triggerID)
            }
            .accessibilityHint(accessibilityHintText)
    }
}

public extension View {
    /// Attaches a unified non-clipping macOS floating tooltip governed by `CharkleTooltipCoordinator`.
    ///
    /// - Parameters:
    ///   - text: Concise tooltip label; passing `nil` or empty string disables the tooltip cleanly.
    ///   - shortcut: Optional right-aligned monospaced shortcut badge (e.g. `"⌘C"`, `"⌫"`, `"1"`).
    ///   - group: Optional group identifier; sibling controls sharing one group morph in place at `0ms`
    ///     once open and keep a `400ms` warm re-entry window after leaving.
    ///   - edge: Preferred edge relative to the trigger (automatically flips if near the screen edge).
    func charkleTooltip(
        _ text: String?,
        shortcut: String? = nil,
        group: String? = nil,
        edge: CharkleTooltipEdge = .bottom
    ) -> some View {
        modifier(
            CharkleTooltipModifier(
                text: text,
                shortcut: shortcut,
                group: group,
                edge: edge
            )
        )
    }
}
