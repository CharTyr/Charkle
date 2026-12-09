import AppKit
import CharkleCore
import SwiftUI

// MARK: - AppKit Trackpad Scroll, Option/Cmd Zoom, Middle-Mouse Drag Pan & Hold-Space Drag Pan Bridge

struct FreeformInputBridge: NSViewRepresentable {
    let isSuspended: Bool
    let activeTool: MoodboardTool
    let onPanDelta: (CGFloat, CGFloat) -> Void
    let onPanEnded: () -> Void
    let onZoomDelta: (CGFloat, CGPoint) -> Void
    let onSpacePanStateChanged: (Bool) -> Void
    let onSpaceQuickTap: () -> Void
    let onRightClickAt: (CGPoint) -> Void
    let onKeyCommand: (NSEvent) -> Bool

    func makeNSView(context: Context) -> CanvasInputCatcherView {
        let view = CanvasInputCatcherView()
        view.isSuspended = isSuspended
        view.activeTool = activeTool
        view.onPanDelta = onPanDelta
        view.onPanEnded = onPanEnded
        view.onZoomDelta = onZoomDelta
        view.onSpacePanStateChanged = onSpacePanStateChanged
        view.onSpaceQuickTap = onSpaceQuickTap
        view.onRightClickAt = onRightClickAt
        view.onKeyCommand = onKeyCommand
        return view
    }

    func updateNSView(_ nsView: CanvasInputCatcherView, context: Context) {
        nsView.isSuspended = isSuspended
        nsView.activeTool = activeTool
        nsView.onPanDelta = onPanDelta
        nsView.onPanEnded = onPanEnded
        nsView.onZoomDelta = onZoomDelta
        nsView.onSpacePanStateChanged = onSpacePanStateChanged
        nsView.onSpaceQuickTap = onSpaceQuickTap
        nsView.onRightClickAt = onRightClickAt
        nsView.onKeyCommand = onKeyCommand
    }

    static func dismantleNSView(_ nsView: CanvasInputCatcherView, coordinator: ()) {
        nsView.teardownMonitors()
    }
}

final class CanvasInputCatcherView: NSView {
    var isSuspended: Bool = false {
        didSet {
            if isSuspended && !oldValue {
                resetActivePanState()
            }
        }
    }
    var activeTool: MoodboardTool = .select
    var onPanDelta: ((CGFloat, CGFloat) -> Void)?
    var onPanEnded: (() -> Void)?
    var onZoomDelta: ((CGFloat, CGPoint) -> Void)?
    var onSpacePanStateChanged: ((Bool) -> Void)?
    var onSpaceQuickTap: (() -> Void)?
    var onRightClickAt: ((CGPoint) -> Void)?
    var onKeyCommand: ((NSEvent) -> Bool)?

    private var eventMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    private var isMiddleDragging = false
    private var isSpaceHeld = false
    private var isSpaceLeftDragging = false
    private var didDragDuringSpace = false
    private var isWheelZoomMomentumSuppressed = false
    private var spaceDownTimestamp: TimeInterval = 0
    private var lastWindowPoint: NSPoint = .zero

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        teardownMonitors()
        guard let hostWindow = window else { return }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: hostWindow,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resetActivePanState()
            }
        }

        let mask: NSEvent.EventTypeMask = [
            .scrollWheel,
            .magnify,
            .otherMouseDown,
            .otherMouseDragged,
            .otherMouseUp,
            .rightMouseDown,
            .keyDown,
            .keyUp,
            .leftMouseDown,
            .leftMouseDragged,
            .leftMouseUp
        ]

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, let win = self.window, event.window === win else { return event }
            return self.handleLocalEvent(event, in: win)
        }
    }

    private func isEditingText(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder else { return false }
        if responder is NSTextView || responder is NSTextField || responder is NSText {
            return true
        }
        if let client = responder as? NSTextInputClient, client.hasMarkedText() {
            return true
        }
        return false
    }

    /// Avoids hijacking Backspace/Cmd+A/C/X/V when keyboard focus is inside a Sidebar outline/table
    /// or Inspector list rather than the Moodboard canvas.
    private func isResponderInExternalListControl(in window: NSWindow) -> Bool {
        guard let view = window.firstResponder as? NSView else { return false }
        var cursor: NSView? = view
        while let cur = cursor {
            if cur === self { return false }
            if cur is NSOutlineView || cur is NSTableView || cur is NSCollectionView {
                return true
            }
            cursor = cur.superview
        }
        return false
    }

    private func isPointInsideActiveTextView(_ windowPoint: NSPoint, in window: NSWindow) -> Bool {
        guard let textView = window.firstResponder as? NSView,
              textView is NSTextView || textView is NSTextField || textView is NSText else {
            return false
        }
        let targetFrame = textView.enclosingScrollView?.convert(textView.enclosingScrollView?.bounds ?? .zero, to: nil)
            ?? textView.convert(textView.bounds, to: nil)
        return targetFrame.contains(windowPoint)
    }

    internal func isPointInsideEmbeddedScrollView(_ windowPoint: NSPoint, in window: NSWindow) -> Bool {
        guard let hitView = window.contentView?.hitTest(windowPoint) else { return false }
        var cursor: NSView? = hitView
        while let cur = cursor {
            if cur === self { return false }
            if let sv = cur as? NSScrollView, sv.documentView != nil, !self.isDescendant(of: sv) {
                // Allow embedded or floating scroll views above the canvas (e.g. compact dock strip,
                // active Note editor, or collapsed sidebar folder peek overlay) to handle input natively.
                return true
            }
            cursor = cur.superview
        }
        return false
    }

    private func isPointInsideCanvas(_ windowPoint: NSPoint) -> Bool {
        guard !isHiddenOrHasHiddenAncestor, bounds.width > 0, bounds.height > 0 else { return false }
        let local = convert(windowPoint, from: nil)
        return bounds.contains(local)
    }

    internal func handleLocalEvent(_ event: NSEvent, in window: NSWindow) -> NSEvent? {
        guard !isSuspended, !isHiddenOrHasHiddenAncestor else { return event }
        switch event.type {
        case .magnify:
            guard window.attachedSheet == nil && NSApp?.modalWindow == nil else { return event }
            guard isPointInsideCanvas(event.locationInWindow),
                  !isPointInsideEmbeddedScrollView(event.locationInWindow, in: window) else { return event }
            let locInView = convert(event.locationInWindow, from: nil)
            let swiftUIPoint = CGPoint(x: locInView.x, y: bounds.height - locInView.y)
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                onPanEnded?()
                return nil
            }
            let factor = max(0.75, min(1.35, 1.0 + event.magnification))
            if abs(factor - 1.0) > 0.0002 {
                onZoomDelta?(factor, swiftUIPoint)
            }
            return nil

        case .scrollWheel:
            guard window.attachedSheet == nil && NSApp?.modalWindow == nil else { return event }
            guard isPointInsideCanvas(event.locationInWindow) else { return event }
            // Let scroll wheel scroll inside an actively edited Sticky Note TextEditor, compact HUD strip,
            // or floating overlay scroll view (such as the collapsed sidebar folder peek panel).
            if isPointInsideEmbeddedScrollView(event.locationInWindow, in: window) {
                return event
            }
            if !event.modifierFlags.contains(.option)
                && !event.modifierFlags.contains(.command)
                && isPointInsideActiveTextView(event.locationInWindow, in: window) {
                return event
            }
            let locInView = convert(event.locationInWindow, from: nil)
            let swiftUIPoint = CGPoint(x: locInView.x, y: bounds.height - locInView.y)
            if event.modifierFlags.contains(.option) || event.modifierFlags.contains(.command) {
                // Ignore trailing trackpad momentum during wheel zoom so zoom halts crisply on finger lift
                if !event.momentumPhase.isEmpty {
                    isWheelZoomMomentumSuppressed = (event.momentumPhase != .ended && event.momentumPhase != .cancelled)
                    if !isWheelZoomMomentumSuppressed {
                        onPanEnded?()
                    }
                    return nil
                }
                isWheelZoomMomentumSuppressed = !(event.phase.isEmpty || event.phase == .ended || event.phase == .cancelled)
                let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.008 : 0.08
                let factor = max(0.82, min(1.22, 1.0 + event.scrollingDeltaY * sensitivity))
                onZoomDelta?(factor, swiftUIPoint)
            } else {
                // If user released Cmd/Option mid-inertia after wheel zoom, swallow leftover zoom momentum
                // instead of abruptly flinging the canvas into a wild pan.
                if !event.momentumPhase.isEmpty && isWheelZoomMomentumSuppressed {
                    if event.momentumPhase == .ended || event.momentumPhase == .cancelled {
                        isWheelZoomMomentumSuppressed = false
                        onPanEnded?()
                    }
                    return nil
                }
                isWheelZoomMomentumSuppressed = false
                let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
                onPanDelta?(event.scrollingDeltaX * scale, event.scrollingDeltaY * scale)
            }
            let isDiscreteWheel = event.phase.isEmpty && event.momentumPhase.isEmpty
            if event.momentumPhase == .ended || (event.phase == .ended && event.momentumPhase.isEmpty) || isDiscreteWheel {
                onPanEnded?()
            }
            return nil

        case .otherMouseDown:
            // Middle mouse button (buttonNumber == 2) pans from anywhere over the canvas
            guard window.attachedSheet == nil && NSApp?.modalWindow == nil else { return event }
            guard event.buttonNumber == 2,
                  isPointInsideCanvas(event.locationInWindow),
                  !isPointInsideEmbeddedScrollView(event.locationInWindow, in: window) else { return event }
            isMiddleDragging = true
            lastWindowPoint = event.locationInWindow
            NSCursor.closedHand.set()
            return nil

        case .otherMouseDragged:
            guard isMiddleDragging else { return event }
            let cur = event.locationInWindow
            let dx = cur.x - lastWindowPoint.x
            let dy = -(cur.y - lastWindowPoint.y)
            lastWindowPoint = cur
            onPanDelta?(dx, dy)
            return nil

        case .otherMouseUp:
            guard isMiddleDragging else { return event }
            isMiddleDragging = false
            (isSpaceHeld ? NSCursor.openHand : NSCursor.arrow).set()
            onPanEnded?()
            return nil

        case .rightMouseDown:
            guard window.attachedSheet == nil && NSApp?.modalWindow == nil else { return event }
            if isPointInsideCanvas(event.locationInWindow),
               !isPointInsideEmbeddedScrollView(event.locationInWindow, in: window) {
                let locInView = convert(event.locationInWindow, from: nil)
                let swiftUIPoint = CGPoint(x: locInView.x, y: bounds.height - locInView.y)
                onRightClickAt?(swiftUIPoint)
            }
            return event

        case .keyDown:
            guard window.attachedSheet == nil && NSApp?.modalWindow == nil else { return event }
            guard !isEditingText(in: window), !isResponderInExternalListControl(in: window) else { return event }
            let hasPressedMouseButton = NSEvent.pressedMouseButtons != 0
            if event.keyCode == 49 { // Spacebar
                guard !hasPressedMouseButton else { return event }
                guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return event }
                if !isSpaceHeld {
                    isSpaceHeld = true
                    didDragDuringSpace = false
                    spaceDownTimestamp = event.timestamp
                    onSpacePanStateChanged?(true)
                    NSCursor.openHand.set()
                }
                return nil
            }
            if hasPressedMouseButton && event.keyCode != 53 {
                // Never switch tools or run shortcuts while an active mouse drag/resize/rotate is in progress
                return event
            }
            if event.isARepeat {
                // Allow continuous arrow-key micro-nudging (`123...126`) to pass through cleanly (coalesced in Undo)
                if (123...126).contains(event.keyCode) {
                    if onKeyCommand?(event) == true {
                        return nil
                    }
                    return event
                }
                let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
                if event.keyCode == 51 || event.keyCode == 117 || event.keyCode == 53 {
                    return nil
                }
                if let lower = event.charactersIgnoringModifiers?.lowercased(),
                   lower.count == 1,
                   "acxvdglhper[]".contains(lower),
                   mods.isEmpty || mods == [.command] || mods == [.shift] || mods == [.command, .shift] || mods == [.command, .option] {
                    return nil
                }
                return event
            }
            if onKeyCommand?(event) == true {
                return nil
            }
            return event

        case .keyUp:
            guard event.keyCode == 49, isSpaceHeld else { return event }
            let holdDuration = max(0, event.timestamp - spaceDownTimestamp)
            let shouldQuickTap = !didDragDuringSpace && holdDuration < 0.45
            let wasDragging = isSpaceLeftDragging
            isSpaceHeld = false
            isSpaceLeftDragging = false
            didDragDuringSpace = false
            onSpacePanStateChanged?(false)
            NSCursor.arrow.set()
            if wasDragging {
                onPanEnded?()
            } else if shouldQuickTap {
                onSpaceQuickTap?()
            }
            return nil

        case .leftMouseDown:
            if event.modifierFlags.contains(.control), window.attachedSheet == nil, NSApp?.modalWindow == nil {
                if isPointInsideCanvas(event.locationInWindow),
                   !isPointInsideEmbeddedScrollView(event.locationInWindow, in: window) {
                    let locInView = convert(event.locationInWindow, from: nil)
                    onRightClickAt?(CGPoint(x: locInView.x, y: bounds.height - locInView.y))
                }
            }
            guard isSpaceHeld,
                  isPointInsideCanvas(event.locationInWindow),
                  !isPointInsideEmbeddedScrollView(event.locationInWindow, in: window) else { return event }
            isSpaceLeftDragging = true
            didDragDuringSpace = true
            lastWindowPoint = event.locationInWindow
            NSCursor.closedHand.set()
            return nil

        case .leftMouseDragged:
            guard isSpaceLeftDragging else { return event }
            let cur = event.locationInWindow
            let dx = cur.x - lastWindowPoint.x
            let dy = -(cur.y - lastWindowPoint.y)
            lastWindowPoint = cur
            onPanDelta?(dx, dy)
            return nil

        case .leftMouseUp:
            guard isSpaceLeftDragging else { return event }
            isSpaceLeftDragging = false
            (isSpaceHeld ? NSCursor.openHand : NSCursor.arrow).set()
            onPanEnded?()
            return nil

        default:
            return event
        }
    }

    private func resetActivePanState() {
        let hadPan = isMiddleDragging || isSpaceLeftDragging
        let wasSpaceHeld = isSpaceHeld
        isMiddleDragging = false
        isSpaceLeftDragging = false
        if isSpaceHeld {
            isSpaceHeld = false
            didDragDuringSpace = false
            onSpacePanStateChanged?(false)
        }
        if hadPan || wasSpaceHeld {
            NSCursor.arrow.set()
        }
        if hadPan {
            onPanEnded?()
        }
    }

    func teardownMonitors() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
        isWheelZoomMomentumSuppressed = false
        resetActivePanState()
    }

    isolated deinit {
        teardownMonitors()
    }
}
