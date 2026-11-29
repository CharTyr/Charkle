import Foundation

/// A single selectable row produced by `TagAutocomplete.suggest(...)`.
public struct TagAutocompleteOption: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// An existing library tag (or an asset's AI-suggested tag with `count == 0` if not yet in the library).
        case existing(count: Int, isAISuggested: Bool)
        /// Explicitly creates a brand-new tag from the user's current typed token.
        case createNew
    }

    public let id: String
    public let name: String
    public let kind: Kind
    public let matchScore: Double

    public init(id: String, name: String, kind: Kind, matchScore: Double) {
        self.id = id
        self.name = name
        self.kind = kind
        self.matchScore = matchScore
    }
}

/// Comma-aware parsed representation of a manual tag input draft (e.g. `"光影, #建"`).
public struct TagAutocompleteParsedInput: Equatable, Sendable {
    public let committedPrefixTags: [String]
    public let activeToken: String
    public let hasTrailingSeparator: Bool

    public init(committedPrefixTags: [String], activeToken: String, hasTrailingSeparator: Bool) {
        self.committedPrefixTags = committedPrefixTags
        self.activeToken = activeToken
        self.hasTrailingSeparator = hasTrailingSeparator
    }
}

/// Output of `TagAutocomplete.suggest(...)` consumed by manual tag input surfaces.
public struct TagAutocompleteResult: Equatable, Sendable {
    public let activeToken: String
    public let committedPrefixTags: [String]
    public let alreadyAppliedExactMatch: String?
    public let options: [TagAutocompleteOption]

    public var isEmptyQuery: Bool { activeToken.isEmpty }

    public init(
        activeToken: String,
        committedPrefixTags: [String],
        alreadyAppliedExactMatch: String?,
        options: [TagAutocompleteOption]
    ) {
        self.activeToken = activeToken
        self.committedPrefixTags = committedPrefixTags
        self.alreadyAppliedExactMatch = alreadyAppliedExactMatch
        self.options = options
    }
}

/// Platform-neutral tag autocomplete and ranking engine backed by `SearchText`
/// (supports exact, prefix, substring, full Mandarin pinyin, pinyin initials,
/// multi-term filtering, comma-separated multi-tag drafts, and recency/frequency tie-breaking).
public enum TagAutocomplete {
    private static let separatorCharacters = CharacterSet(charactersIn: ",，")
    private static let trimCharacters = CharacterSet(charactersIn: "#＃").union(.whitespacesAndNewlines)

    /// Cleans a single raw tag token by stripping leading/trailing `#`/`＃` and whitespace.
    public static func cleanToken(_ raw: String) -> String {
        raw.trimmingCharacters(in: trimCharacters)
    }

    /// Parses comma-separated manual tag input into already-completed prefix tags and the active trailing token.
    public static func parseInput(_ rawInput: String) -> TagAutocompleteParsedInput {
        let segments = rawInput.components(separatedBy: separatorCharacters)
        guard segments.count > 1 else {
            return TagAutocompleteParsedInput(
                committedPrefixTags: [],
                activeToken: cleanToken(rawInput),
                hasTrailingSeparator: false
            )
        }
        var seen = Set<String>()
        var committed: [String] = []
        committed.reserveCapacity(segments.count - 1)
        for segment in segments.dropLast() {
            let cleaned = cleanToken(segment)
            guard !cleaned.isEmpty else { continue }
            let norm = SearchText.normalize(cleaned)
            guard !norm.isEmpty, seen.insert(norm).inserted else { continue }
            committed.append(cleaned)
        }
        let trailing = cleanToken(segments.last ?? "")
        return TagAutocompleteParsedInput(
            committedPrefixTags: committed,
            activeToken: trailing,
            hasTrailingSeparator: true
        )
    }

    /// Computes ranked tag suggestions for the active token in `input`.
    public static func suggest(
        input: String,
        libraryTags: [TagCount],
        recentTagNames: [String] = [],
        tagUsageFrequency: [String: Int] = [:],
        suggestedAssetTags: [String] = [],
        excludedTags: [String] = [],
        allowCreateNew: Bool = true,
        limit: Int = 8,
        emptyQueryLimit: Int = 6
    ) -> TagAutocompleteResult {
        let parsed = parseInput(input)

        var excludedDisplayByNorm: [String: String] = [:]
        excludedDisplayByNorm.reserveCapacity(excludedTags.count + parsed.committedPrefixTags.count)
        for tag in excludedTags {
            let cleaned = cleanToken(tag)
            let norm = SearchText.normalize(cleaned)
            if !norm.isEmpty, excludedDisplayByNorm[norm] == nil {
                excludedDisplayByNorm[norm] = cleaned
            }
        }
        for tag in parsed.committedPrefixTags {
            let norm = SearchText.normalize(tag)
            if !norm.isEmpty, excludedDisplayByNorm[norm] == nil {
                excludedDisplayByNorm[norm] = tag
            }
        }

        var recentRankByNorm: [String: Int] = [:]
        recentRankByNorm.reserveCapacity(recentTagNames.count)
        for (idx, name) in recentTagNames.enumerated() {
            let norm = SearchText.normalize(cleanToken(name))
            if !norm.isEmpty, recentRankByNorm[norm] == nil {
                recentRankByNorm[norm] = idx
            }
        }

        var freqByNorm: [String: Int] = [:]
        freqByNorm.reserveCapacity(tagUsageFrequency.count)
        for (name, count) in tagUsageFrequency where count > 0 {
            let norm = SearchText.normalize(cleanToken(name))
            if !norm.isEmpty {
                freqByNorm[norm] = max(freqByNorm[norm] ?? 0, count)
            }
        }

        var suggestedSet = Set<String>()
        var cleanedSuggestedTags: [String] = []
        for raw in suggestedAssetTags {
            let cleaned = cleanToken(raw)
            let norm = SearchText.normalize(cleaned)
            guard !norm.isEmpty, suggestedSet.insert(norm).inserted else { continue }
            cleanedSuggestedTags.append(cleaned)
        }

        struct Candidate {
            let name: String
            let norm: String
            let count: Int
            let isAISuggested: Bool
        }

        var candidatesByNorm: [String: Candidate] = [:]
        candidatesByNorm.reserveCapacity(libraryTags.count + cleanedSuggestedTags.count)
        for tagCount in libraryTags {
            let cleaned = cleanToken(tagCount.name)
            let norm = SearchText.normalize(cleaned)
            guard !norm.isEmpty else { continue }
            if let existing = candidatesByNorm[norm] {
                if tagCount.count > existing.count {
                    candidatesByNorm[norm] = Candidate(
                        name: cleaned,
                        norm: norm,
                        count: tagCount.count,
                        isAISuggested: existing.isAISuggested || suggestedSet.contains(norm)
                    )
                }
            } else {
                candidatesByNorm[norm] = Candidate(
                    name: cleaned,
                    norm: norm,
                    count: tagCount.count,
                    isAISuggested: suggestedSet.contains(norm)
                )
            }
        }
        for suggested in cleanedSuggestedTags {
            let norm = SearchText.normalize(suggested)
            if candidatesByNorm[norm] == nil {
                candidatesByNorm[norm] = Candidate(
                    name: suggested,
                    norm: norm,
                    count: 0,
                    isAISuggested: true
                )
            }
        }

        let candidates = candidatesByNorm.values.filter { excludedDisplayByNorm[$0.norm] == nil }

        // Empty active token: show recent & frequently used library tags for one-click tagging.
        if parsed.activeToken.isEmpty {
            let ranked = candidates.compactMap { candidate -> (Candidate, Double)? in
                let recencyScore: Double = {
                    guard let rank = recentRankByNorm[candidate.norm] else { return 0 }
                    let freq = min(freqByNorm[candidate.norm] ?? 1, 50)
                    return 200.0 + Double(max(0, 60 - rank)) * 2.0 + Double(freq) * 3.0
                }()
                let libraryScore: Double = candidate.count > 0
                    ? (20.0 + log2(1.0 + Double(candidate.count)) * 10.0)
                    : 0.0
                let aiScore: Double = candidate.isAISuggested ? 8.0 : 0.0
                let total = recencyScore + libraryScore + aiScore
                guard total > 0 else { return nil }
                return (candidate, total)
            }
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                if lhs.0.count != rhs.0.count { return lhs.0.count > rhs.0.count }
                return lhs.0.name.localizedStandardCompare(rhs.0.name) == .orderedAscending
            }
            .prefix(max(0, emptyQueryLimit))
            .map { candidate, score in
                TagAutocompleteOption(
                    id: "tag:\(candidate.norm)",
                    name: candidate.name,
                    kind: .existing(count: candidate.count, isAISuggested: candidate.isAISuggested),
                    matchScore: score
                )
            }

            return TagAutocompleteResult(
                activeToken: "",
                committedPrefixTags: parsed.committedPrefixTags,
                alreadyAppliedExactMatch: nil,
                options: ranked
            )
        }

        let needle = SearchText.normalize(parsed.activeToken)
        let alreadyApplied = excludedDisplayByNorm[needle]
        let queryParts = needle.split(separator: " ").map(String.init)
        let hasMultiParts = queryParts.count >= 2

        var matched: [(candidate: Candidate, primaryScore: Double, tieBreaker: Double)] = []
        matched.reserveCapacity(min(candidates.count, 32))

        for candidate in candidates {
            if Task.isCancelled {
                return TagAutocompleteResult(activeToken: parsed.activeToken, committedPrefixTags: parsed.committedPrefixTags,
                                             alreadyAppliedExactMatch: alreadyApplied, options: [])
            }
            let primaryScore: Double?
            if let direct = SearchText.fuzzyScore(normalizedQuery: needle, candidate: candidate.name) {
                primaryScore = direct
            } else if hasMultiParts,
                      queryParts.allSatisfy({ SearchText.fuzzyScore(normalizedQuery: $0, candidate: candidate.name) != nil }) {
                primaryScore = 0.60
            } else {
                primaryScore = nil
            }
            guard let primaryScore else { continue }

            let aiBonus: Double = candidate.isAISuggested ? 25.0 : 0.0
            let recentBonus: Double = {
                guard let rank = recentRankByNorm[candidate.norm], rank < 60 else { return 0 }
                return Double(60 - rank) * 0.6
            }()
            let countBonus = log2(1.0 + Double(max(0, candidate.count))) * 4.0
            // Slightly prefer concise tags on exact tier ties (e.g. "#建筑" ahead of "#建筑空间光影").
            let brevityBonus = max(0.0, 4.0 - Double(candidate.name.count) * 0.15)
            let tieBreaker = aiBonus + recentBonus + countBonus + brevityBonus
            matched.append((candidate, primaryScore, tieBreaker))
        }

        matched.sort { lhs, rhs in
            if lhs.primaryScore != rhs.primaryScore { return lhs.primaryScore > rhs.primaryScore }
            if lhs.tieBreaker != rhs.tieBreaker { return lhs.tieBreaker > rhs.tieBreaker }
            if lhs.candidate.count != rhs.candidate.count { return lhs.candidate.count > rhs.candidate.count }
            return lhs.candidate.name.localizedStandardCompare(rhs.candidate.name) == .orderedAscending
        }

        let hasExactExistingCandidate = candidatesByNorm[needle] != nil
        var options: [TagAutocompleteOption] = matched.prefix(max(0, limit)).map { item in
            TagAutocompleteOption(
                id: "tag:\(item.candidate.norm)",
                name: item.candidate.name,
                kind: .existing(count: item.candidate.count, isAISuggested: item.candidate.isAISuggested),
                matchScore: item.primaryScore
            )
        }

        if allowCreateNew, alreadyApplied == nil, !hasExactExistingCandidate, !needle.isEmpty {
            options.append(
                TagAutocompleteOption(
                    id: "create:\(needle)",
                    name: parsed.activeToken,
                    kind: .createNew,
                    matchScore: 0
                )
            )
        }

        return TagAutocompleteResult(
            activeToken: parsed.activeToken,
            committedPrefixTags: parsed.committedPrefixTags,
            alreadyAppliedExactMatch: alreadyApplied,
            options: options
        )
    }

    /// Resolves the final deduplicated list of tags to commit when the user selects `option` (or submits raw input).
    /// Canonicalizes exact case-insensitive matches against `libraryTags` to prevent tag casing drift.
    public static func commitTags(
        selecting option: TagAutocompleteOption?,
        rawInput: String,
        libraryTags: [TagCount] = []
    ) -> [String] {
        let parsed = parseInput(rawInput)
        var canonicalByNorm: [String: String] = [:]
        canonicalByNorm.reserveCapacity(libraryTags.count)
        for item in libraryTags {
            let cleaned = cleanToken(item.name)
            let norm = SearchText.normalize(cleaned)
            if !norm.isEmpty, canonicalByNorm[norm] == nil {
                canonicalByNorm[norm] = cleaned
            }
        }

        var rawList = parsed.committedPrefixTags
        if let option {
            rawList.append(option.name)
        } else if !parsed.activeToken.isEmpty {
            rawList.append(parsed.activeToken)
        }

        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(rawList.count)
        for item in rawList {
            let cleaned = cleanToken(item)
            let norm = SearchText.normalize(cleaned)
            guard !norm.isEmpty, seen.insert(norm).inserted else { continue }
            result.append(canonicalByNorm[norm] ?? cleaned)
        }
        return result
    }

    /// Replaces the active trailing token with `option.name` for `Tab` completion while keeping prior comma-separated tags.
    public static func tabCompletedInput(selecting option: TagAutocompleteOption, rawInput: String) -> String {
        let parsed = parseInput(rawInput)
        if parsed.committedPrefixTags.isEmpty {
            return option.name
        }
        return (parsed.committedPrefixTags + [option.name]).joined(separator: ", ")
    }

    /// Computes batch tagging autocomplete context for a multi-asset selection:
    /// - `excludedTags`: tags already present on **every** selected asset (case-insensitively), so partial tags
    ///   remain selectable to finish tagging the rest of the selection.
    /// - `suggestedTags`: deduplicated union of unapplied AI suggested tags across the selection.
    public static func batchContext(for assets: [AssetRecord]) -> (excludedTags: [String], suggestedTags: [String]) {
        guard !assets.isEmpty else { return ([], []) }

        var tagCountsAcrossSelection: [String: (display: String, count: Int)] = [:]
        var seenSuggested = Set<String>()
        var suggested: [String] = []

        for asset in assets {
            var assetTagNorms = Set<String>()
            for raw in asset.tags {
                let cleaned = cleanToken(raw)
                let norm = SearchText.normalize(cleaned)
                guard !norm.isEmpty, assetTagNorms.insert(norm).inserted else { continue }
                if let existing = tagCountsAcrossSelection[norm] {
                    tagCountsAcrossSelection[norm] = (existing.display, existing.count + 1)
                } else {
                    tagCountsAcrossSelection[norm] = (cleaned, 1)
                }
            }
            for raw in asset.suggestedTags {
                let cleaned = cleanToken(raw)
                let norm = SearchText.normalize(cleaned)
                guard !norm.isEmpty, seenSuggested.insert(norm).inserted else { continue }
                suggested.append(cleaned)
            }
        }

        let total = assets.count
        let excluded = tagCountsAcrossSelection.values
            .filter { $0.count == total }
            .map(\.display)
        return (excluded, suggested)
    }

    /// Returns the first case/diacritic/width-insensitive substring range of `token` in `candidate` for UI emphasis.
    public static func matchedRange(in candidate: String, for token: String) -> Range<String.Index>? {
        let cleaned = cleanToken(token)
        guard !cleaned.isEmpty else { return nil }
        return candidate.range(
            of: cleaned,
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        )
    }
}
