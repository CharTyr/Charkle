import Foundation

/// Pure-logic revision-tracked save guard for Moodboard editing (R1 / C1 / C2 / C3).
///
/// - Tracks monotonic content edit revisions (`editRevision` vs `savedRevision`) so older in-flight
///   saves can never clear dirty state when newer edits arrive concurrently.
/// - Excludes pure viewport changes (pan / zoom / fit) by design (C2).
/// - Enforces the C1 cross-platform backoff schedule (`3s -> 6s -> 12s -> 30s`, capped indefinitely).
public struct MoodboardSaveGuardState: Sendable, Equatable {
    public enum SaveStatus: Sendable, Equatable {
        case clean
        case dirtyPending
        case saving(revision: UInt64)
        case failed(error: String, attempt: Int)
    }

    /// C1 unified retry backoff schedule: 3s -> 6s -> 12s -> 30s, capped indefinitely at 30s.
    public static let defaultBackoffIntervals: [Duration] = [
        .seconds(3),
        .seconds(6),
        .seconds(12),
        .seconds(30)
    ]

    public private(set) var editRevision: UInt64 = 0
    public private(set) var savedRevision: UInt64 = 0
    public private(set) var inFlightRevision: UInt64? = nil
    public private(set) var consecutiveFailures: Int = 0
    public private(set) var lastError: String? = nil

    public init() {}

    public var hasUnsavedChanges: Bool {
        editRevision != savedRevision
    }

    public var shouldAttemptSaveBeforeLeaving: Bool {
        hasUnsavedChanges
    }

    public var showsPersistentUnsavedIndicator: Bool {
        hasUnsavedChanges && consecutiveFailures > 0
    }

    public var status: SaveStatus {
        if let rev = inFlightRevision {
            return .saving(revision: rev)
        }
        if hasUnsavedChanges {
            if let error = lastError, consecutiveFailures > 0 {
                return .failed(error: error, attempt: consecutiveFailures)
            }
            return .dirtyPending
        }
        return .clean
    }

    /// Marks a content mutation (node/note/group/connector/ink/layout/title/undo/redo).
    /// Pure viewport mutations (pan/zoom/fit) must NEVER call this method (C2).
    @discardableResult
    public mutating func markEdited() -> UInt64 {
        editRevision &+= 1
        return editRevision
    }

    /// Begins saving the current `editRevision`.
    /// Returns `nil` when there are no unsaved edits or a save is already in flight.
    public mutating func beginSave() -> UInt64? {
        guard hasUnsavedChanges, inFlightRevision == nil else { return nil }
        let targetRevision = editRevision
        inFlightRevision = targetRevision
        return targetRevision
    }

    /// Records a successful save for `revision`.
    /// Returns `true` if newer edits arrived while saving (`editRevision > savedRevision`) so the caller
    /// should immediately kick off a follow-up save for the latest revision.
    @discardableResult
    public mutating func completeSaveSuccess(for revision: UInt64) -> Bool {
        guard inFlightRevision == revision || (inFlightRevision == nil && hasUnsavedChanges) else {
            return false
        }
        if inFlightRevision == revision {
            inFlightRevision = nil
        }
        let clampedRevision = min(revision, editRevision)
        if clampedRevision > savedRevision {
            savedRevision = clampedRevision
        }
        consecutiveFailures = 0
        lastError = nil
        return hasUnsavedChanges
    }

    /// Records a failed save for `revision` and returns the next C1 automatic retry delay.
    @discardableResult
    public mutating func completeSaveFailure(
        for revision: UInt64,
        error: String,
        backoffIntervals: [Duration] = Self.defaultBackoffIntervals
    ) -> Duration {
        guard inFlightRevision == revision || (inFlightRevision == nil && hasUnsavedChanges) else {
            return Self.backoffDelay(forAttempt: max(1, consecutiveFailures), intervals: backoffIntervals)
        }
        if inFlightRevision == revision {
            inFlightRevision = nil
        }
        consecutiveFailures += 1
        let trimmed = error.trimmingCharacters(in: .whitespacesAndNewlines)
        lastError = trimmed.isEmpty ? "保存失败" : trimmed
        return Self.backoffDelay(forAttempt: consecutiveFailures, intervals: backoffIntervals)
    }

    public static func backoffDelay(
        forAttempt attempt: Int,
        intervals: [Duration] = Self.defaultBackoffIntervals
    ) -> Duration {
        guard !intervals.isEmpty else { return .seconds(30) }
        let clampedIndex = max(0, min(attempt - 1, intervals.count - 1))
        return intervals[clampedIndex]
    }

    public mutating func resetForLoadedBoard() {
        editRevision = 0
        savedRevision = 0
        inFlightRevision = nil
        consecutiveFailures = 0
        lastError = nil
    }

    public mutating func discardUnsavedChanges() {
        savedRevision = editRevision
        inFlightRevision = nil
        consecutiveFailures = 0
        lastError = nil
    }
}
