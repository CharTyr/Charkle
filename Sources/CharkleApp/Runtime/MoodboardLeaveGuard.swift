import AppKit
import CharkleCanvas
import Foundation
import SwiftUI

/// Unified leave-interception controller for R1 / C3 / D2.
/// Flushes inline text drafts synchronously, attempts one immediate persistence pass when dirty,
/// proceeds silently on success, and presents the D2 blocking 3-button confirmation on failure.
public final class MoodboardLeaveGuard {
    public let coordinator: AppCoordinatorStore
    public let moodboards: MoodboardStore

    private var isChecking: Bool = false
    private var pendingOnProceed: (@MainActor () -> Void)?
    private var pendingOnStay: (@MainActor () -> Void)?

    public init(coordinator: AppCoordinatorStore, moodboards: MoodboardStore) {
        self.coordinator = coordinator
        self.moodboards = moodboards
    }

    /// Synchronously flushes unfocused/debounced text drafts in canvas notes, group headers,
    /// and inspector board title/subtitle before checking `moodboards.hasUnsavedChanges`.
    public func flushEditingDraftsSynchronously() {
        NotificationCenter.default.post(
            name: AppCoordinatorStore.willCheckMoodboardUnsavedChangesNotification,
            object: nil
        )
        if let keyWindow = NSApp?.keyWindow,
           let responder = keyWindow.firstResponder,
           (responder is NSTextView || responder is NSTextField || responder is NSText) {
            keyWindow.makeFirstResponder(nil)
        }
    }

    public var isLeaveCheckOrPromptActive: Bool {
        isChecking || coordinator.pendingMoodboardLeavePrompt != nil
    }

    public func guardLeavingIfNeeded(
        preferNativeAlertWhenNoVisibleWindow: Bool = false,
        ensureMainWindowVisible: (@MainActor () -> Void)? = nil,
        onPromptWillShow: (@MainActor () -> Void)? = nil,
        onProceed: @escaping @MainActor () -> Void,
        onStay: (@MainActor () -> Void)? = nil
    ) {
        flushEditingDraftsSynchronously()

        guard moodboards.hasUnsavedChanges else {
            onProceed()
            return
        }

        // Prevent re-entrancy while already flushing or presenting a leave confirmation prompt.
        guard !isChecking, coordinator.pendingMoodboardLeavePrompt == nil else {
            onStay?()
            return
        }

        isChecking = true
        Task { @MainActor [weak self] in
            guard let self else {
                onStay?()
                return
            }
            let saved = await self.moodboards.flushPendingSave()
            self.isChecking = false

            if saved || !self.moodboards.hasUnsavedChanges {
                onProceed()
                return
            }

            let rawTitle = self.moodboards.activeBoard?.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = (rawTitle?.isEmpty == false) ? rawTitle! : "未命名情绪板"
            let errorMessage = self.moodboards.saveFailureMessage
                ?? self.moodboards.lastError
                ?? "无法写入素材库数据库"

            if preferNativeAlertWhenNoVisibleWindow {
                ensureMainWindowVisible?()
                let hasVisibleMainWindow = (NSApp?.windows ?? []).contains {
                    !($0 is NSPanel) && $0.canBecomeMain && $0.isVisible && !$0.isMiniaturized
                }
                if !hasVisibleMainWindow && NSApp != nil {
                    onPromptWillShow?()
                    self.presentNativeFallbackAlert(
                        boardTitle: resolvedTitle,
                        errorMessage: errorMessage,
                        onProceed: onProceed,
                        onStay: onStay
                    )
                    return
                }
            }

            onPromptWillShow?()
            self.pendingOnProceed = onProceed
            self.pendingOnStay = onStay
            self.coordinator.pendingMoodboardLeavePrompt = PendingMoodboardLeavePrompt(
                boardTitle: resolvedTitle,
                errorMessage: errorMessage,
                isRetrying: false
            )
        }
    }

    /// Invoked when the user clicks "重试保存" in the D2 leave confirmation dialog.
    public func retrySaveFromPrompt() {
        guard var prompt = coordinator.pendingMoodboardLeavePrompt, !prompt.isRetrying else { return }
        prompt.isRetrying = true
        coordinator.pendingMoodboardLeavePrompt = prompt

        Task { @MainActor [weak self] in
            guard let self else { return }
            let saved = await self.moodboards.retrySaveNow()
            if saved || !self.moodboards.hasUnsavedChanges {
                let proceed = self.pendingOnProceed
                self.clearPromptState()
                proceed?()
            } else if let current = self.coordinator.pendingMoodboardLeavePrompt {
                let nextError = self.moodboards.saveFailureMessage
                    ?? self.moodboards.lastError
                    ?? current.errorMessage
                self.coordinator.pendingMoodboardLeavePrompt = PendingMoodboardLeavePrompt(
                    id: current.id,
                    boardTitle: current.boardTitle,
                    errorMessage: nextError,
                    isRetrying: false
                )
            }
        }
    }

    /// Invoked when the user explicitly chooses "放弃修改" in the D2 leave confirmation dialog.
    public func discardChangesFromPrompt() {
        let proceed = pendingOnProceed
        moodboards.discardUnsavedChanges()
        clearPromptState()
        proceed?()
    }

    /// Invoked when the user chooses "留在此处" or presses Escape in the D2 leave confirmation dialog.
    public func stayOnBoardFromPrompt() {
        guard coordinator.pendingMoodboardLeavePrompt?.isRetrying != true else { return }
        let stay = pendingOnStay
        clearPromptState()
        stay?()
    }

    private func clearPromptState() {
        coordinator.pendingMoodboardLeavePrompt = nil
        pendingOnProceed = nil
        pendingOnStay = nil
    }

    /// Fallback native `NSAlert` used only when `.terminateLater` fires with no visible main window
    /// so application termination can never deadlock waiting on an offscreen SwiftUI modal.
    private func presentNativeFallbackAlert(
        boardTitle: String,
        errorMessage: String,
        onProceed: @escaping @MainActor () -> Void,
        onStay: (@MainActor () -> Void)?
    ) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "当前情绪板有未保存的修改"
        alert.informativeText = "「\(boardTitle)」尚未保存到素材库（\(errorMessage)）。现在离开可能会丢失未保存的修改。"
        alert.addButton(withTitle: "重试保存")
        alert.addButton(withTitle: "放弃修改")
        alert.addButton(withTitle: "留在此处")
        if alert.buttons.count > 1 {
            alert.buttons[1].hasDestructiveAction = true
        }

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            Task { @MainActor [weak self] in
                guard let self else {
                    onStay?()
                    return
                }
                let saved = await self.moodboards.retrySaveNow()
                if saved || !self.moodboards.hasUnsavedChanges {
                    onProceed()
                } else {
                    let nextError = self.moodboards.saveFailureMessage
                        ?? self.moodboards.lastError
                        ?? errorMessage
                    self.presentNativeFallbackAlert(
                        boardTitle: boardTitle,
                        errorMessage: nextError,
                        onProceed: onProceed,
                        onStay: onStay
                    )
                }
            }
        case .alertSecondButtonReturn:
            moodboards.discardUnsavedChanges()
            onProceed()
        default:
            onStay?()
        }
    }
}

/// Chained `NSWindowDelegate` proxy that intercepts `windowShouldClose(_:)` to guard unsaved
/// moodboard edits while forwarding all other delegate callbacks verbatim to SwiftUI's native delegate.
public final class MainWindowCloseGuardDelegate: NSObject, NSWindowDelegate {
    private nonisolated(unsafe) weak var originalDelegate: (any NSWindowDelegate)?
    public var allowNextCloseWithoutPrompt: Bool = false
    /// Returns `true` when the close was intercepted asynchronously and should be deferred;
    /// returns `false` when the window may close immediately.
    public var onAttemptClose: (@MainActor (NSWindow, MainWindowCloseGuardDelegate) -> Bool)?

    public init(originalDelegate: (any NSWindowDelegate)?) {
        self.originalDelegate = originalDelegate
        super.init()
    }

    public func unwrapOriginalDelegate() -> (any NSWindowDelegate)? {
        originalDelegate
    }

    public nonisolated override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) {
            return true
        }
        if let orig = originalDelegate, orig.responds(to: aSelector) {
            return true
        }
        return false
    }

    public nonisolated override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let orig = originalDelegate, orig.responds(to: aSelector) {
            return orig
        }
        return super.forwardingTarget(for: aSelector)
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowNextCloseWithoutPrompt {
            allowNextCloseWithoutPrompt = false
            return originalDelegate?.windowShouldClose?(sender) ?? true
        }
        if let onAttemptClose, onAttemptClose(sender, self) {
            return false
        }
        return originalDelegate?.windowShouldClose?(sender) ?? true
    }
}

/// Installs `MainWindowCloseGuardDelegate` on the hosting `NSWindow` without displacing
/// SwiftUI's underlying `NSWindowDelegate`.
public struct MainWindowCloseGuardBridge: NSViewRepresentable {
    public let onAttemptClose: @MainActor (NSWindow, MainWindowCloseGuardDelegate) -> Bool

    public init(onAttemptClose: @escaping @MainActor (NSWindow, MainWindowCloseGuardDelegate) -> Bool) {
        self.onAttemptClose = onAttemptClose
    }

    public func makeNSView(context: Context) -> CloseGuardHostNSView {
        let view = CloseGuardHostNSView()
        view.onAttemptClose = onAttemptClose
        return view
    }

    public func updateNSView(_ nsView: CloseGuardHostNSView, context: Context) {
        nsView.onAttemptClose = onAttemptClose
        nsView.installIfNeeded()
    }

    public static func dismantleNSView(_ nsView: CloseGuardHostNSView, coordinator: ()) {
        nsView.detachFromWindow()
    }

    public final class CloseGuardHostNSView: NSView {
        var onAttemptClose: (@MainActor (NSWindow, MainWindowCloseGuardDelegate) -> Bool)?
        private weak var attachedWindow: NSWindow?
        private var installedProxy: MainWindowCloseGuardDelegate?

        public override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            installIfNeeded()
        }

        public override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                detachFromWindow()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        func installIfNeeded() {
            guard let window else { return }
            if attachedWindow === window, let proxy = installedProxy {
                proxy.onAttemptClose = onAttemptClose
                if window.delegate !== proxy {
                    let nextProxy = MainWindowCloseGuardDelegate(originalDelegate: window.delegate)
                    nextProxy.onAttemptClose = onAttemptClose
                    installedProxy = nextProxy
                    window.delegate = nextProxy
                }
                return
            }
            detachFromWindow()
            let existing = window.delegate
            if let existingProxy = existing as? MainWindowCloseGuardDelegate {
                existingProxy.onAttemptClose = onAttemptClose
                attachedWindow = window
                installedProxy = existingProxy
                return
            }
            let proxy = MainWindowCloseGuardDelegate(originalDelegate: existing)
            proxy.onAttemptClose = onAttemptClose
            attachedWindow = window
            installedProxy = proxy
            window.delegate = proxy
        }

        func detachFromWindow() {
            guard let window = attachedWindow, let proxy = installedProxy else { return }
            if window.delegate === proxy {
                window.delegate = proxy.unwrapOriginalDelegate()
            }
            proxy.onAttemptClose = nil
            installedProxy = nil
            attachedWindow = nil
        }
    }
}
