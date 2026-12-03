import CharkleCore
import Foundation
import Observation

/// `@MainActor` `@Observable` coordinator for the single one-time mobile quickstart hint
/// (`QuickstartHintID.longPressActions`).
///
/// Behavior aligned with `12-03-ios-first-run-quickstart`:
/// - Eligibility is resolved once after the first library load (`isFreshUser = (libraryAssetCount == 0)`),
///   so upgrading users who already have assets never receive hints.
/// - Triggered the first time whole-library asset count transitions `0 -> >= 1`.
/// - Paused whenever sheets, full-screen detail previews, or non-gallery tabs cover the gallery.
/// - Permanently marked seen when acknowledged, swiped away, auto-timed out (~8s), or when the user
///   performs a long-press on any gallery card.
@Observable
final class MobileQuickstartHintStore {
    enum DismissReason: Sendable {
        case acknowledged
        case swiped
        case actionCompleted
        case autoTimeout
    }

    private(set) var activeHint: QuickstartHintID?
    private(set) var isPausedForOverlay: Bool = true

    @ObservationIgnored private var ledger: QuickstartHintLedger
    @ObservationIgnored private var pendingLongPressHint: Bool = false
    @ObservationIgnored private var hasResolvedInitialCount: Bool = false
    @ObservationIgnored private var lastObservedLibraryAssetCount: Int = 0
    @ObservationIgnored private var autoDismissTask: Task<Void, Never>?
    @ObservationIgnored private var resumeDelayTask: Task<Void, Never>?
    @ObservationIgnored private let autoDismissDuration: Duration
    @ObservationIgnored private let resumeSettleDuration: Duration

    init(
        defaults: UserDefaults = .standard,
        autoDismissDuration: Duration = .seconds(8),
        resumeSettleDuration: Duration = .milliseconds(350)
    ) {
        self.ledger = QuickstartHintLedger(defaults: defaults)
        self.autoDismissDuration = autoDismissDuration
        self.resumeSettleDuration = resumeSettleDuration
    }

    isolated deinit {
        autoDismissTask?.cancel()
        resumeDelayTask?.cancel()
    }

    var shouldObserveLongPress: Bool {
        ledger.shouldOffer(.longPressActions)
    }

    func observeLibraryAssetCount(_ newCount: Int) {
        if !hasResolvedInitialCount {
            ledger.resolveEligibilityIfNeeded(isFreshUser: newCount == 0)
            lastObservedLibraryAssetCount = newCount
            hasResolvedInitialCount = true
            return
        }

        let previous = lastObservedLibraryAssetCount
        lastObservedLibraryAssetCount = newCount
        if previous == 0 && newCount >= 1 {
            offerLongPressHint()
        }
    }

    func setOverlayPaused(_ paused: Bool) {
        guard isPausedForOverlay != paused else { return }
        isPausedForOverlay = paused

        if paused {
            autoDismissTask?.cancel()
            autoDismissTask = nil
            resumeDelayTask?.cancel()
            resumeDelayTask = nil
            if activeHint != nil {
                activeHint = nil
                if ledger.shouldOffer(.longPressActions) {
                    pendingLongPressHint = true
                }
            }
        } else if pendingLongPressHint, ledger.shouldOffer(.longPressActions) {
            schedulePendingPresentation()
        }
    }

    func offerLongPressHint() {
        guard ledger.shouldOffer(.longPressActions) else { return }
        guard activeHint == nil else { return }

        if isPausedForOverlay {
            pendingLongPressHint = true
        } else {
            presentNow()
        }
    }

    func dismiss(reason: DismissReason = .acknowledged) {
        _ = reason
        ledger.markSeen(.longPressActions)
        pendingLongPressHint = false
        autoDismissTask?.cancel()
        autoDismissTask = nil
        resumeDelayTask?.cancel()
        resumeDelayTask = nil
        activeHint = nil
    }

    func recordLongPressActionCompleted() {
        guard ledger.shouldOffer(.longPressActions) || activeHint != nil || pendingLongPressHint else {
            return
        }
        dismiss(reason: .actionCompleted)
    }

    private func presentNow() {
        guard !isPausedForOverlay, ledger.shouldOffer(.longPressActions) else { return }
        pendingLongPressHint = false
        activeHint = .longPressActions
        autoDismissTask?.cancel()
        autoDismissTask = Task { @MainActor [weak self, autoDismissDuration] in
            try? await Task.sleep(for: autoDismissDuration)
            guard !Task.isCancelled, let self, self.activeHint == .longPressActions else { return }
            self.dismiss(reason: .autoTimeout)
        }
    }

    private func schedulePendingPresentation() {
        resumeDelayTask?.cancel()
        resumeDelayTask = Task { @MainActor [weak self, resumeSettleDuration] in
            try? await Task.sleep(for: resumeSettleDuration)
            guard !Task.isCancelled, let self else { return }
            self.resumeDelayTask = nil
            guard !self.isPausedForOverlay, self.activeHint == nil, self.pendingLongPressHint else { return }
            self.presentNow()
        }
    }
}
