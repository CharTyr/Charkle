import CharkleCore
import Foundation

/// `@MainActor` `@Observable` coordinator for one-time contextual quickstart hints on macOS.
///
/// Guarantees:
/// - At most one hint visible at a time, with a quiet ~1.5s gap before showing the next queued hint.
/// - Paused whenever full-window overlays (onboarding, settings, Quick Look, Jump Anywhere,
///   moodboard studio, deduplication, etc.) are presented.
/// - Auto-dismisses after ~8s, and any dismissal or completed action marks the hint permanently seen.
@Observable
public final class QuickstartHintStore {
    public enum DismissReason: Sendable {
        case acknowledged
        case actionCompleted
        case autoTimeout
    }

    public private(set) var activeHint: QuickstartHintID?
    public private(set) var isPausedForOverlay: Bool = false

    @ObservationIgnored private var ledger: QuickstartHintLedger
    @ObservationIgnored private var pendingQueue: [QuickstartHintID] = []
    @ObservationIgnored private var autoDismissTask: Task<Void, Never>?
    @ObservationIgnored private var nextHintDelayTask: Task<Void, Never>?
    @ObservationIgnored private var hasResolvedInitialCount: Bool = false
    @ObservationIgnored private var lastObservedLibraryAssetCount: Int = 0
    @ObservationIgnored private var lastSelectionWasEmpty: Bool = true
    @ObservationIgnored private let autoDismissDuration: Duration
    @ObservationIgnored private let interHintGapDuration: Duration

    public init(
        defaults: UserDefaults = .standard,
        autoDismissDuration: Duration = .seconds(8),
        interHintGapDuration: Duration = .milliseconds(1500)
    ) {
        self.ledger = QuickstartHintLedger(defaults: defaults)
        self.autoDismissDuration = autoDismissDuration
        self.interHintGapDuration = interHintGapDuration
    }

    isolated deinit {
        autoDismissTask?.cancel()
        nextHintDelayTask?.cancel()
    }

    public var eligibility: QuickstartHintLedger.Eligibility? {
        ledger.eligibility
    }

    public func shouldOffer(_ id: QuickstartHintID) -> Bool {
        ledger.shouldOffer(id)
    }

    /// Resolves one-time hint eligibility before first-launch onboarding runs.
    /// Existing users (completed onboarding or non-empty library) are permanently marked ineligible.
    public func resolveEligibilityIfNeeded(hasCompletedOnboarding: Bool, libraryAssetCount: Int) {
        let isFreshUser = !hasCompletedOnboarding && libraryAssetCount == 0
        ledger.resolveEligibilityIfNeeded(isFreshUser: isFreshUser)
        lastObservedLibraryAssetCount = libraryAssetCount
        hasResolvedInitialCount = true
    }

    /// Pauses or resumes hint presentation around modal overlays and full-screen studios.
    public func setOverlayPaused(_ paused: Bool) {
        guard isPausedForOverlay != paused else { return }
        isPausedForOverlay = paused

        if paused {
            autoDismissTask?.cancel()
            autoDismissTask = nil
            nextHintDelayTask?.cancel()
            nextHintDelayTask = nil
            if let current = activeHint {
                activeHint = nil
                if ledger.shouldOffer(current) && !pendingQueue.contains(current) {
                    pendingQueue.insert(current, at: 0)
                }
            }
        } else {
            pruneSeenFromQueue()
            if activeHint == nil && !pendingQueue.isEmpty {
                scheduleNextPendingIfNeeded()
            }
        }
    }

    /// Offers a contextual hint if the user is eligible and has not seen it yet.
    public func offer(_ id: QuickstartHintID) {
        guard ledger.shouldOffer(id) else { return }
        guard activeHint != id, !pendingQueue.contains(id) else { return }

        if isPausedForOverlay || activeHint != nil || nextHintDelayTask != nil {
            pendingQueue.append(id)
        } else {
            presentNow(id)
        }
    }

    /// Dismisses a hint and permanently marks it seen regardless of reason.
    public func dismiss(_ id: QuickstartHintID, reason: DismissReason = .acknowledged) {
        _ = reason
        ledger.markSeen(id)
        pendingQueue.removeAll { $0 == id }

        if activeHint == id {
            autoDismissTask?.cancel()
            autoDismissTask = nil
            activeHint = nil
            scheduleNextPendingIfNeeded()
        }
    }

    /// Records that the user performed the hinted action (marks seen even if the hint never showed).
    public func recordActionCompleted(_ id: QuickstartHintID) {
        dismiss(id, reason: .actionCompleted)
    }

    /// Tracks selection empty -> non-empty transitions to trigger H1 (`previewWithSpace`).
    public func handleSelectionChanged(selectedCount: Int) {
        let isEmpty = selectedCount == 0
        if lastSelectionWasEmpty && !isEmpty {
            offer(.previewWithSpace)
        }
        lastSelectionWasEmpty = isEmpty
    }

    /// Tracks whole-library count transitions to trigger H2 (`0 -> >=1`) and H3 (`<20 -> >=20`).
    public func handleLibraryAssetCountChanged(_ newCount: Int) {
        guard hasResolvedInitialCount else {
            lastObservedLibraryAssetCount = newCount
            return
        }
        let previous = lastObservedLibraryAssetCount
        lastObservedLibraryAssetCount = newCount

        if previous == 0 && newCount >= 1 {
            offer(.organizeWithContextMenu)
        }
        if previous < 20 && newCount >= 20 {
            offer(.jumpAnywhere)
        }
    }

    // MARK: - Scheduling Internals

    private func presentNow(_ id: QuickstartHintID) {
        guard !isPausedForOverlay, ledger.shouldOffer(id) else {
            scheduleNextPendingIfNeeded()
            return
        }
        activeHint = id
        autoDismissTask?.cancel()
        autoDismissTask = Task { @MainActor [weak self, autoDismissDuration] in
            try? await Task.sleep(for: autoDismissDuration)
            guard !Task.isCancelled, let self, self.activeHint == id else { return }
            self.dismiss(id, reason: .autoTimeout)
        }
    }

    private func scheduleNextPendingIfNeeded() {
        nextHintDelayTask?.cancel()
        nextHintDelayTask = nil
        pruneSeenFromQueue()
        guard !isPausedForOverlay, activeHint == nil, !pendingQueue.isEmpty else { return }

        nextHintDelayTask = Task { @MainActor [weak self, interHintGapDuration] in
            try? await Task.sleep(for: interHintGapDuration)
            guard !Task.isCancelled, let self else { return }
            self.nextHintDelayTask = nil
            guard !self.isPausedForOverlay, self.activeHint == nil else { return }
            while !self.pendingQueue.isEmpty {
                let candidate = self.pendingQueue.removeFirst()
                if self.ledger.shouldOffer(candidate) {
                    self.presentNow(candidate)
                    return
                }
            }
        }
    }

    private func pruneSeenFromQueue() {
        pendingQueue.removeAll { !ledger.shouldOffer($0) }
    }
}
