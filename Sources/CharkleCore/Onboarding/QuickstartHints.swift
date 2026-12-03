import Foundation

/// Identifiers for lightweight, one-time contextual quickstart hints shared across Apple platforms.
public enum QuickstartHintID: String, CaseIterable, Hashable, Sendable {
    /// Desktop H1: triggered the first time an asset is selected.
    case previewWithSpace = "h1.previewWithSpace"
    /// Desktop H2: triggered the first time any asset enters the library.
    case organizeWithContextMenu = "h2.contextMenu"
    /// Desktop H3: triggered the first time the library reaches 20 assets.
    case jumpAnywhere = "h3.jumpAnywhere"
    /// Mobile H1: triggered the first time the mobile gallery has assets (used by iOS).
    case longPressActions = "m1.longPress"
}

/// Persistent ledger governing one-time quickstart hint eligibility and seen state.
///
/// Eligibility is resolved at most once on startup (`charkle.quickstart.eligibility`) so upgrading
/// existing users never see first-run contextual hints. Individual hint dismissals and completed
/// actions are persisted in `charkle.quickstart.seenHints`.
public struct QuickstartHintLedger {
    public enum Eligibility: String, Equatable, Sendable {
        case eligible
        case ineligible
    }

    public static let eligibilityDefaultsKey = "charkle.quickstart.eligibility"
    public static let seenHintsDefaultsKey = "charkle.quickstart.seenHints"

    private let defaults: UserDefaults
    private var inMemoryEligibility: Eligibility?
    private var inMemorySeenHints: Set<QuickstartHintID> = []

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Current resolved eligibility, or `nil` if not yet resolved.
    public var eligibility: Eligibility? {
        if let raw = defaults.string(forKey: Self.eligibilityDefaultsKey),
           let parsed = Eligibility(rawValue: raw) {
            return parsed
        }
        return inMemoryEligibility
    }

    /// Resolves and persists eligibility once. Subsequent calls are no-ops.
    public mutating func resolveEligibilityIfNeeded(isFreshUser: Bool) {
        guard eligibility == nil else { return }
        let resolved: Eligibility = isFreshUser ? .eligible : .ineligible
        inMemoryEligibility = resolved
        defaults.set(resolved.rawValue, forKey: Self.eligibilityDefaultsKey)
    }

    /// Set of hints already dismissed, timed out, or satisfied by performing the corresponding action.
    public var seenHints: Set<QuickstartHintID> {
        let rawList = defaults.stringArray(forKey: Self.seenHintsDefaultsKey) ?? []
        return inMemorySeenHints.union(rawList.compactMap(QuickstartHintID.init(rawValue:)))
    }

    /// Returns `true` only when the user is eligible and has not yet seen the given hint.
    public func shouldOffer(_ id: QuickstartHintID) -> Bool {
        guard eligibility == .eligible else { return false }
        return !seenHints.contains(id)
    }

    /// Marks the given hint as permanently seen.
    public mutating func markSeen(_ id: QuickstartHintID) {
        inMemorySeenHints.insert(id)
        var current = defaults.stringArray(forKey: Self.seenHintsDefaultsKey) ?? []
        if !current.contains(id.rawValue) {
            current.append(id.rawValue)
            defaults.set(current, forKey: Self.seenHintsDefaultsKey)
        }
    }
}
