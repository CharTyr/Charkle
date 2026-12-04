import Accelerate
import Foundation
import Vision

public nonisolated struct MoodboardCurator: Sendable {
    private let database: LibraryDatabase

    public init(database: LibraryDatabase) { self.database = database }

    public func proposeMoodboard(seed: MoodboardSeed, primaryCount: Int, candidateCount: Int,
                                 provider: (any CloudAIProvider)? = nil) async throws -> MoodboardProposal {
        var prompt = ""
        var seedIDs: [UUID] = []
        var palette: [LabColor] = []
        var tolerance = 28.0
        var manual = false
        switch seed {
        case .prompt(let text): prompt = text
        case .seedAssets(let ids): seedIDs = ids
        case .palette(let colors, let distance): palette = colors; tolerance = max(0, distance)
        case .manualSelection(let ids): seedIDs = ids; manual = true
        case .combined(let text, let ids, let colors): prompt = text ?? ""; seedIDs = ids; palette = colors
        }

        let assets = try await database.fetchAssets(matching: FilterCriteria())
        let snapshot = try await database.preparedVectorSnapshot()
        let normalizedTags = await database.preparedNormalizedTags(for: assets)
        let ranks = try await keywordRanks(prompt)
        var promptVector: [Float]?
        if let provider, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           snapshot.vectors.values.contains(where: { $0.embeddingModel == provider.embeddingIdentity && $0.embedding != nil }) {
            promptVector = try? await provider.embed(prompt)
        }
        return try await Self.computeProposal(
            assets: assets,
            snapshot: snapshot,
            normalizedTags: normalizedTags,
            prompt: prompt,
            seedIDs: seedIDs,
            palette: palette,
            tolerance: tolerance,
            manual: manual,
            ranks: ranks,
            promptVector: promptVector,
            embeddingIdentity: provider?.embeddingIdentity,
            primaryCount: primaryCount,
            candidateCount: candidateCount
        )
    }

    @concurrent
    private static func computeProposal(
        assets: [AssetRecord],
        snapshot: PreparedVectorSnapshot,
        normalizedTags: [UUID: Set<String>],
        prompt: String,
        seedIDs: [UUID],
        palette: [LabColor],
        tolerance: Double,
        manual: Bool,
        ranks: [UUID: Double],
        promptVector: [Float]?,
        embeddingIdentity: String?,
        primaryCount: Int,
        candidateCount: Int
    ) async throws -> MoodboardProposal {
        var indexed: [UUID: AssetRecord] = [:]
        indexed.reserveCapacity(assets.count)
        for asset in assets { indexed[asset.id] = asset }
        let seeds = unique(seedIDs).compactMap { indexed[$0] }
        let seedSet = Set(seedIDs)
        let available = assets.filter { !seedSet.contains($0.id) }
        let evidence = Evidence(
            seeds: seeds,
            colors: palette,
            tolerance: tolerance,
            ranks: ranks,
            queryVector: promptVector,
            embeddingIdentity: embeddingIdentity,
            snapshot: snapshot,
            precomputedNormalizedTags: normalizedTags
        )
        let explicitSeeds = seeds.map { ScoredAsset(asset: $0, score: 1, matchReasons: ["所选素材"]) }
        let primarySeeds = Array(explicitSeeds.prefix(max(0, primaryCount)))
        let needed = manual ? 0 : max(0, primaryCount - primarySeeds.count)
        var scored: [ScoredAsset] = []
        scored.reserveCapacity(available.count)
        for (idx, item) in available.enumerated() {
            if idx & 255 == 0 { try Task.checkCancellation() }
            scored.append(evidence.score(item))
        }
        let ordered = rerank(
            scored,
            evidence: evidence,
            against: seeds,
            limit: min(needed, available.count) + min(max(0, candidateCount), available.count)
        )
        let primary = primarySeeds + ordered.prefix(needed)
        let candidates = Array((explicitSeeds.dropFirst(primarySeeds.count) + ordered.dropFirst(needed)).prefix(max(0, candidateCount)))
        let paletteSource = primary.flatMap(\.asset.dominantColors)
        let extracted = Self.palette(paletteSource.isEmpty ? palette : paletteSource, count: 6)
        let title = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let document = MoodboardDocument(title: title.isEmpty ? "新情绪板" : String(title.prefix(120)),
                                         nodes: Self.editorialNodes(primary.map(\.asset)), extractedPalette: extracted,
                                         candidateAssetIDs: candidates.map(\.id))
        let usedCloud = (primary + candidates).contains { $0.matchReasons.contains(Evidence.cloudReason) }
        return MoodboardProposal(draftDocument: document, primaryMatches: primary, candidatePool: candidates,
                                 extractedPalette: extracted, usedCloudAI: usedCloud)
    }

    public func extractBoardPalette(assetIDs: [UUID], count: Int) async throws -> [LabColor] {
        let orderedIDs = Self.unique(assetIDs)
        guard !orderedIDs.isEmpty else { return [] }
        let assets = try await database.assets(ids: orderedIDs)
        var colors: [LabColor] = []
        colors.reserveCapacity(assets.count * 5)
        for asset in assets {
            colors.append(contentsOf: asset.dominantColors)
        }
        return Self.palette(colors, count: count)
    }

    public func replacementCandidates(for assetID: UUID, excluding: Set<UUID>, boardContext: [UUID],
                                      limit: Int) async throws -> [ScoredAsset] {
        guard limit > 0, let anchor = try await database.asset(id: assetID) else { return [] }
        let assets = try await database.fetchAssets(matching: FilterCriteria())
        let snapshot = try await database.preparedVectorSnapshot()
        let normalizedTags = await database.preparedNormalizedTags(for: assets)
        return try await Self.computeReplacementCandidates(
            anchor: anchor,
            assets: assets,
            snapshot: snapshot,
            normalizedTags: normalizedTags,
            excluding: excluding,
            boardContext: boardContext,
            limit: limit
        )
    }

    @concurrent
    private static func computeReplacementCandidates(
        anchor: AssetRecord,
        assets: [AssetRecord],
        snapshot: PreparedVectorSnapshot,
        normalizedTags: [UUID: Set<String>],
        excluding: Set<UUID>,
        boardContext: [UUID],
        limit: Int
    ) async throws -> [ScoredAsset] {
        let assetID = anchor.id
        let existing = Set(boardContext).union(excluding).union([assetID])
        let context = Set(boardContext).subtracting([assetID])
        var neighborColors: [LabColor] = []
        for asset in assets where context.contains(asset.id) {
            neighborColors.append(contentsOf: asset.dominantColors)
        }
        let evidence = Evidence(
            seeds: [anchor],
            colors: Self.palette(neighborColors, count: 6),
            snapshot: snapshot,
            precomputedNormalizedTags: normalizedTags
        )
        var matches: [ScoredAsset] = []
        for (idx, asset) in assets.enumerated() {
            if idx & 255 == 0 { try Task.checkCancellation() }
            guard !existing.contains(asset.id) else { continue }
            let scored = evidence.score(asset)
            if !scored.matchReasons.isEmpty && scored.score >= 0.24 {
                matches.append(scored)
            }
        }
        return rerank(matches, evidence: evidence, against: [], limit: limit)
    }

    public func similarAssets(to assetID: UUID, limit: Int) async throws -> [ScoredAsset] {
        guard limit > 0, let anchor = try await database.asset(id: assetID) else { return [] }
        let assets = try await database.fetchAssets(matching: FilterCriteria())
        let snapshot = try await database.preparedVectorSnapshot()
        let normalizedTags = await database.preparedNormalizedTags(for: assets)
        return try await Self.computeSimilarAssets(
            anchor: anchor,
            assets: assets,
            snapshot: snapshot,
            normalizedTags: normalizedTags,
            limit: limit
        )
    }

    @concurrent
    private static func computeSimilarAssets(
        anchor: AssetRecord,
        assets: [AssetRecord],
        snapshot: PreparedVectorSnapshot,
        normalizedTags: [UUID: Set<String>],
        limit: Int
    ) async throws -> [ScoredAsset] {
        let assetID = anchor.id
        let evidence = Evidence(
            seeds: [anchor],
            snapshot: snapshot,
            precomputedNormalizedTags: normalizedTags
        )
        var matches: [ScoredAsset] = []
        for (idx, asset) in assets.enumerated() {
            if idx & 255 == 0 { try Task.checkCancellation() }
            guard asset.id != assetID else { continue }
            if let scored = evidence.scoreIfQualified(asset, minScore: 0.26) {
                matches.append(scored)
            }
        }
        return rerank(matches, evidence: evidence, against: [], limit: limit)
    }

    public func suggestFolder(for assetID: UUID) async throws -> FolderSuggestion? {
        try await suggestFolders(for: [assetID])[assetID]
    }

    public func suggestFolders(for assetIDs: [UUID]) async throws -> [UUID: FolderSuggestion] {
        let requested = Self.unique(assetIDs)
        guard !requested.isEmpty else { return [:] }
        let targetAssets = try await database.assets(ids: requested)
        guard !targetAssets.isEmpty else { return [:] }

        let folders = try await database.fetchFolders()
        guard !folders.isEmpty else { return [:] }
        let assets = try await database.fetchAssets(matching: FilterCriteria())
        let snapshot = try await database.preparedVectorSnapshot()
        let normalizedTags = await database.preparedNormalizedTags(for: assets)
        return try await Self.computeSuggestFolders(
            targetAssets: targetAssets,
            folders: folders,
            assets: assets,
            snapshot: snapshot,
            normalizedTags: normalizedTags
        )
    }

    @concurrent
    private static func computeSuggestFolders(
        targetAssets: [AssetRecord],
        folders: [FolderRecord],
        assets: [AssetRecord],
        snapshot: PreparedVectorSnapshot,
        normalizedTags: [UUID: Set<String>]
    ) async throws -> [UUID: FolderSuggestion] {
        // Pre-filter foldered assets once across the entire batch.
        var folderAssets: [AssetRecord] = []
        folderAssets.reserveCapacity(assets.count)
        for asset in assets where asset.folderID != nil {
            folderAssets.append(asset)
        }

        struct TopThreeScores {
            var count = 0
            var s0 = -Double.infinity
            var s1 = -Double.infinity
            var s2 = -Double.infinity

            mutating func insert(_ value: Double) {
                if value > s0 {
                    s2 = s1; s1 = s0; s0 = value
                } else if value > s1 {
                    s2 = s1; s1 = value
                } else if value > s2 {
                    s2 = value
                }
                if count < 3 { count += 1 }
            }

            var average: Double {
                switch count {
                case 0: return 0
                case 1: return s0
                case 2: return (s0 + s1) / 2.0
                default: return (s0 + s1 + s2) / 3.0
                }
            }
        }

        var results: [UUID: FolderSuggestion] = [:]
        results.reserveCapacity(targetAssets.count)

        for asset in targetAssets {
            try Task.checkCancellation()
            let evidence = Evidence(
                seeds: [asset],
                snapshot: snapshot,
                precomputedNormalizedTags: normalizedTags
            )
            // Single O(N) pass aggregating top-3 scores per folderID directly, eliminating O(F * N) filtering
            // and all per-asset ScoredAsset/[String] allocations.
            var topByFolder: [UUID: TopThreeScores] = [:]
            topByFolder.reserveCapacity(min(folders.count, folderAssets.count))
            for (idx, peer) in folderAssets.enumerated() {
                if idx & 255 == 0 { try Task.checkCancellation() }
                guard peer.id != asset.id, let folderID = peer.folderID, folderID != asset.folderID else { continue }
                let scored = evidence.scoreScalar(peer)
                if scored.hasQualifiedReason {
                    topByFolder[folderID, default: TopThreeScores()].insert(scored.score)
                }
            }

            var normalizedKeywords: [String] = []
            if !asset.tags.isEmpty || !asset.suggestedTags.isEmpty {
                var seenKW = Set<String>()
                for raw in asset.tags where seenKW.insert(raw).inserted {
                    let norm = SearchText.normalize(raw)
                    if !norm.isEmpty { normalizedKeywords.append(norm) }
                }
                for raw in asset.suggestedTags where seenKW.insert(raw).inserted {
                    let norm = SearchText.normalize(raw)
                    if !norm.isEmpty { normalizedKeywords.append(norm) }
                }
            }

            var bestSuggestion: FolderSuggestion?
            for folder in folders {
                guard folder.id != asset.folderID else { continue }
                let nameMatch = !normalizedKeywords.isEmpty && normalizedKeywords.contains {
                    SearchText.fuzzyScore(normalizedQuery: $0, candidate: folder.name) != nil
                }
                let top = topByFolder[folder.id]
                let hasScores = (top?.count ?? 0) > 0
                guard nameMatch || hasScores else { continue }
                let affinity = top?.average ?? 0
                let confidence = min(0.99, affinity * 0.8 + (nameMatch ? 0.45 : 0))
                let candidate = FolderSuggestion(
                    folderID: folder.id,
                    folderName: folder.name,
                    confidence: confidence,
                    reason: nameMatch ? "目录名与标签吻合" : "目录内有相近素材"
                )
                if let current = bestSuggestion {
                    if (candidate.confidence, candidate.folderName) > (current.confidence, current.folderName) {
                        bestSuggestion = candidate
                    }
                } else {
                    bestSuggestion = candidate
                }
            }
            if let bestSuggestion {
                results[asset.id] = bestSuggestion
            }
        }
        return results
    }

    private func keywordRanks(_ prompt: String) async throws -> [UUID: Double] {
        var ranks = try await database.searchRanks(prompt)
        let terms = Self.unique(prompt.split(whereSeparator: \.isWhitespace).map(String.init))
        if terms.count > 1 {
            for term in terms.prefix(12) {
                for (id, rank) in try await database.searchRanks(term) {
                    ranks[id] = min(1, (ranks[id] ?? 0) + rank / Double(terms.count))
                }
            }
        }
        return ranks
    }

    private static func unique<T: Hashable>(_ values: [T]) -> [T] {
        var seen = Set<T>()
        return values.filter { seen.insert($0).inserted }
    }

    @inline(__always)
    private static func compareUUIDGreaterThan(_ lhs: UUID, _ rhs: UUID) -> Bool {
        let a = lhs.uuid
        let b = rhs.uuid
        if a.0 != b.0 { return a.0 > b.0 }
        if a.1 != b.1 { return a.1 > b.1 }
        if a.2 != b.2 { return a.2 > b.2 }
        if a.3 != b.3 { return a.3 > b.3 }
        if a.4 != b.4 { return a.4 > b.4 }
        if a.5 != b.5 { return a.5 > b.5 }
        if a.6 != b.6 { return a.6 > b.6 }
        if a.7 != b.7 { return a.7 > b.7 }
        if a.8 != b.8 { return a.8 > b.8 }
        if a.9 != b.9 { return a.9 > b.9 }
        if a.10 != b.10 { return a.10 > b.10 }
        if a.11 != b.11 { return a.11 > b.11 }
        if a.12 != b.12 { return a.12 > b.12 }
        if a.13 != b.13 { return a.13 > b.13 }
        if a.14 != b.14 { return a.14 > b.14 }
        return a.15 > b.15
    }

    private static func rerank(_ matches: [ScoredAsset], evidence: Evidence, against seeds: [AssetRecord], limit: Int) -> [ScoredAsset] {
        var pool = matches.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.asset.rating != $1.asset.rating { return $0.asset.rating > $1.asset.rating }
            return compareUUIDGreaterThan($0.id, $1.id)
        }
        let count = min(max(0, limit), pool.count)
        guard count > 0 else { return [] }
        let poolSize = max(200, count.multipliedReportingOverflow(by: 6).overflow ? pool.count : count * 6)
        if pool.count > poolSize { pool.removeLast(pool.count - poolSize) }

        // Reuse already-unarchived VNFeaturePrintObservation from the versioned snapshot; unarchive only misses.
        var obsCache: [UUID: VNFeaturePrintObservation] = [:]
        obsCache.reserveCapacity(pool.count + seeds.count)
        for item in pool {
            if let box = evidence.snapshot.featurePrints[item.id] {
                obsCache[item.id] = box.observation
            } else if let data = evidence.snapshot.vectors[item.id]?.featurePrint,
                      let obs = VisionAnalyzer.unarchiveFeaturePrint(data) {
                obsCache[item.id] = obs
            }
        }
        for seed in seeds where obsCache[seed.id] == nil {
            if let box = evidence.snapshot.featurePrints[seed.id] {
                obsCache[seed.id] = box.observation
            } else if let data = evidence.snapshot.vectors[seed.id]?.featurePrint,
                      let obs = VisionAnalyzer.unarchiveFeaturePrint(data) {
                obsCache[seed.id] = obs
            }
        }

        var redundancy = pool.map { candidate in
            seeds.map { evidence.redundancy(candidate.asset, $0, featurePrints: obsCache) }.max() ?? 0
        }
        var available = Array(repeating: true, count: pool.count)
        var results: [ScoredAsset] = []
        results.reserveCapacity(count)
        for _ in 0..<count {
            var best: Int?
            var bestRank = -Double.infinity
            for index in pool.indices where available[index] {
                let rank = 0.64 * pool[index].score - 0.36 * redundancy[index]
                if rank > bestRank { best = index; bestRank = rank }
            }
            guard let best else { break }
            available[best] = false
            results.append(pool[best])
            if results.count < count {
                for index in pool.indices where available[index] {
                    redundancy[index] = max(
                        redundancy[index],
                        evidence.redundancy(pool[best].asset, pool[index].asset, featurePrints: obsCache)
                    )
                }
            }
        }
        return results
    }

    static func palette(_ input: [LabColor], count: Int) -> [LabColor] {
        guard count > 0 else { return [] }
        let finiteInput: [LabColor] = input.compactMap { swatch in
            guard swatch.l.isFinite, swatch.a.isFinite, swatch.b.isFinite else { return nil }
            var clean = swatch
            clean.proportion = (swatch.proportion.isFinite && swatch.proportion > 0) ? swatch.proportion : 0
            return clean
        }
        var groups: [LabColor] = []
        for swatch in finiteInput.sorted(by: { ($0.proportion, $0.hex) > ($1.proportion, $1.hex) }) {
            if let index = groups.indices.min(by: {
                groups[$0].deltaE(to: swatch) < groups[$1].deltaE(to: swatch)
            }), groups[index].deltaE2000(to: swatch) < 8 {
                groups[index].proportion += swatch.proportion
            } else { groups.append(swatch) }
        }
        let prominent = Array(groups.sorted { ($0.proportion, $0.hex) > ($1.proportion, $1.hex) }.prefix(count))
        let total = prominent.reduce(0) { $0 + $1.proportion }
        return prominent.sorted { $0.l > $1.l }.map {
            var swatch = $0
            if total > 0 { swatch.proportion /= total }
            return swatch
        }
    }

    static func editorialNodes(_ assets: [AssetRecord]) -> [BoardNode] {
        guard !assets.isEmpty else { return [] }
        var output: [BoardNode] = []
        var y = 0.0
        var lower = 0
        while lower < assets.count {
            let count = min(lower == 0 && assets.count <= 6 ? 3 : 4, assets.count - lower)
            let row = Array(assets[lower..<(lower + count)])
            let ratios = row.map { asset -> Double in
                let raw = asset.aspectRatio
                return (raw.isFinite && raw > 0) ? min(2.1, max(0.6, raw)) : 1.25
            }
            let weight = lower == 0 && count > 1 ? 1.25 : 1.0
            let weights = ratios.enumerated().map { $0.offset == 0 ? $0.element * weight : $0.element }
            let gap = 16.0
            let height = min(470, (1_180 - Double(count - 1) * gap) / weights.reduce(0, +))
            var x = 0.0
            for (index, asset) in row.enumerated() {
                let width = height * weights[index]
                let order = lower + index
                output.append(BoardNode(kind: .assetRef(assetID: asset.id, crop: nil, weight: order == 0 ? 2 : 1,
                                                        autoplayLoop: asset.mediaKind == .animatedImage || asset.mediaKind == .video),
                                        frame: BoardRect(x: x, y: y, width: width, height: height),
                                        zIndex: order, editorialOrder: order))
                x += width + gap
            }
            y += height + gap
            lower += count
        }
        return output
    }
}

private nonisolated struct Evidence {
    static let cloudReason = "语义接近"
    let seeds: [AssetRecord]
    let colors: [LabColor]
    let tolerance: Double
    let ranks: [UUID: Double]
    let queryUnitVector: [Float]?
    let queryVector: [Float]?
    let embeddingIdentity: String?
    let snapshot: PreparedVectorSnapshot
    private let precomputedNormalizedTags: [UUID: Set<String>]?
    private let seedFeaturePrints: [VNFeaturePrintObservation]
    private let seedEmbeddings: [(model: String?, values: [Float], unit: [Float]?)]
    private let seedTagSets: [Set<String>]
    private let hasNonEmptySeedTags: Bool
    private let precomputedTargetColors: [LabColor]
    /// Hardware-accelerated `vDSP_mmul` batch cosine scores per embedding matrix (zero per-asset dot loops).
    private let batchMatrixScores: [(matrix: PreparedEmbeddingMatrix, scores: [Float])]

    init(
        seeds: [AssetRecord],
        colors: [LabColor] = [],
        tolerance: Double = 28,
        ranks: [UUID: Double] = [:],
        queryVector: [Float]? = nil,
        embeddingIdentity: String? = nil,
        snapshot: PreparedVectorSnapshot,
        precomputedNormalizedTags: [UUID: Set<String>]? = nil
    ) {
        self.seeds = seeds
        self.colors = colors
        self.tolerance = tolerance
        self.ranks = ranks
        self.queryVector = queryVector
        self.queryUnitVector = queryVector.flatMap(Self.normalizeUnit)
        self.embeddingIdentity = embeddingIdentity
        self.snapshot = snapshot
        self.precomputedNormalizedTags = precomputedNormalizedTags
        self.seedFeaturePrints = seeds.compactMap { seed in
            snapshot.featurePrints[seed.id]?.observation
                ?? snapshot.vectors[seed.id]?.featurePrint.flatMap(VisionAnalyzer.unarchiveFeaturePrint)
        }
        self.seedEmbeddings = seeds.compactMap { seed in
            if let unit = snapshot.unitEmbeddings[seed.id] {
                return (unit.model, snapshot.vectors[seed.id]?.embedding ?? unit.unit, unit.unit)
            }
            guard let vec = snapshot.vectors[seed.id], let values = vec.embedding else { return nil }
            return (vec.embeddingModel, values, Self.normalizeUnit(values))
        }
        let sets: [Set<String>] = seeds.map { seed in
            var set = Set<String>()
            for t in seed.tags {
                let n = SearchText.normalize(t)
                if !n.isEmpty { set.insert(n) }
            }
            for t in seed.suggestedTags {
                let n = SearchText.normalize(t)
                if !n.isEmpty { set.insert(n) }
            }
            return set
        }
        self.seedTagSets = sets
        self.hasNonEmptySeedTags = sets.contains { !$0.isEmpty }
        if colors.isEmpty {
            self.precomputedTargetColors = Self.significantSwatches(seeds.flatMap { $0.dominantColors.prefix(3) }, maxCount: 4)
        } else {
            self.precomputedTargetColors = colors.filter { $0.l.isFinite && $0.a.isFinite && $0.b.isFinite }
        }
        self.batchMatrixScores = Self.computeBatchMatrixScores(
            queryUnitVector: self.queryUnitVector,
            embeddingIdentity: embeddingIdentity,
            seedEmbeddings: self.seedEmbeddings,
            snapshot: snapshot
        )
    }

    private static func computeBatchMatrixScores(
        queryUnitVector: [Float]?,
        embeddingIdentity: String?,
        seedEmbeddings: [(model: String?, values: [Float], unit: [Float]?)],
        snapshot: PreparedVectorSnapshot
    ) -> [(matrix: PreparedEmbeddingMatrix, scores: [Float])] {
        guard !snapshot.embeddingMatrices.isEmpty else { return [] }
        var queriesByKey: [EmbeddingMatrixKey: [[Float]]] = [:]
        if let q = queryUnitVector, !q.isEmpty {
            let key = EmbeddingMatrixKey(model: embeddingIdentity, dimension: q.count)
            if snapshot.embeddingMatrices[key] != nil {
                queriesByKey[key, default: []].append(q)
            }
        }
        for seed in seedEmbeddings {
            if let u = seed.unit, !u.isEmpty {
                let key = EmbeddingMatrixKey(model: seed.model, dimension: u.count)
                if snapshot.embeddingMatrices[key] != nil {
                    queriesByKey[key, default: []].append(u)
                }
            }
        }
        guard !queriesByKey.isEmpty else { return [] }
        var results: [(matrix: PreparedEmbeddingMatrix, scores: [Float])] = []
        results.reserveCapacity(queriesByKey.count)
        for (key, queries) in queriesByKey {
            guard let matrix = snapshot.embeddingMatrices[key] else { continue }
            let m = matrix.ids.count
            let p = matrix.dimension
            guard m > 0, p > 0 else { continue }
            var dots = [Float](repeating: 0, count: m)
            if queries.count == 1 {
                vDSP_mmul(
                    matrix.rowMajorUnits, 1,
                    queries[0], 1,
                    &dots, 1,
                    vDSP_Length(m), 1, vDSP_Length(p)
                )
                for i in 0..<m {
                    let d = dots[i]
                    dots[i] = d.isFinite ? min(1.0, max(0.0, d)) : 0.0
                }
                results.append((matrix, dots))
            } else {
                var best = [Float](repeating: -.greatestFiniteMagnitude, count: m)
                for q in queries {
                    vDSP_mmul(
                        matrix.rowMajorUnits, 1,
                        q, 1,
                        &dots, 1,
                        vDSP_Length(m), 1, vDSP_Length(p)
                    )
                    for i in 0..<m {
                        let d = dots[i]
                        let clamped: Float = d.isFinite ? min(1.0, max(0.0, d)) : 0.0
                        if clamped > best[i] { best[i] = clamped }
                    }
                }
                results.append((matrix, best))
            }
        }
        return results
    }

    @inline(__always)
    private func cloudSimilarity(for assetID: UUID) -> Double? {
        guard queryUnitVector != nil || !seedEmbeddings.isEmpty else { return nil }
        if !batchMatrixScores.isEmpty {
            var bestBatch: Double?
            for entry in batchMatrixScores {
                if let row = entry.matrix.idToRow[assetID] {
                    let s = Double(entry.scores[row])
                    if let cur = bestBatch {
                        if s > cur { bestBatch = s }
                    } else {
                        bestBatch = s
                    }
                }
            }
            if let bestBatch {
                return bestBatch
            }
        }
        if let candidateUnit = snapshot.unitEmbeddings[assetID] {
            var bestCloud: Double?
            if let queryUnitVector, candidateUnit.model == embeddingIdentity {
                bestCloud = Self.unitDotCosine(candidateUnit.unit, queryUnitVector)
            }
            for seedEmb in seedEmbeddings where seedEmb.model == candidateUnit.model {
                let c = if let seedUnit = seedEmb.unit {
                    Self.unitDotCosine(candidateUnit.unit, seedUnit)
                } else {
                    Self.cosine(candidateUnit.unit, seedEmb.values)
                }
                if let current = bestCloud {
                    if c > current { bestCloud = c }
                } else {
                    bestCloud = c
                }
            }
            return bestCloud
        } else if let vector = snapshot.vectors[assetID], let embedding = vector.embedding {
            var bestCloud: Double?
            if let queryVector, vector.embeddingModel == embeddingIdentity {
                bestCloud = Self.cosine(embedding, queryVector)
            }
            for seedEmb in seedEmbeddings where seedEmb.model == vector.embeddingModel {
                let c = Self.cosine(embedding, seedEmb.values)
                if let current = bestCloud {
                    if c > current { bestCloud = c }
                } else {
                    bestCloud = c
                }
            }
            return bestCloud
        }
        return nil
    }

    @inline(__always)
    private func visualFeatureSimilarity(for assetID: UUID) -> Double? {
        guard !seedFeaturePrints.isEmpty else { return nil }
        return autoreleasepool {
            let candidateObs: VNFeaturePrintObservation?
            if let box = snapshot.featurePrints[assetID] {
                candidateObs = box.observation
            } else if let printData = snapshot.vectors[assetID]?.featurePrint {
                candidateObs = VisionAnalyzer.unarchiveFeaturePrint(printData)
            } else {
                candidateObs = nil
            }
            guard let candidateObs else { return nil }
            var best: Double?
            for seedObs in seedFeaturePrints {
                if let dist = VisionAnalyzer.visualDistance(between: candidateObs, and: seedObs) {
                    let sim = VisionAnalyzer.visualSimilarity(forDistance: dist)
                    if let current = best {
                        if sim > current { best = sim }
                    } else {
                        best = sim
                    }
                }
            }
            return best
        }
    }

    @inline(__always)
    private func colorSimilarity(for asset: AssetRecord) -> Double {
        if colors.isEmpty {
            if let avgDelta = Self.weightedPaletteDistancePrepared(asset.dominantColors, precomputedTargetColors) {
                if avgDelta <= 6.0 {
                    return 1.0
                } else if avgDelta < 22.0 {
                    return pow((22.0 - avgDelta) / 16.0, 1.1)
                } else {
                    return 0.0
                }
            }
            return 0.0
        } else {
            let distance = Self.significantSwatchDistancePrepared(asset.dominantColors, precomputedTargetColors)
            return distance.map { d in
                if d <= tolerance { return 1.0 - d / max(1.0, tolerance) * 0.35 }
                let cutoff = max(tolerance * 1.6, tolerance + 14.0)
                guard d < cutoff else { return 0.0 }
                return 0.30 * ((cutoff - d) / max(1.0, cutoff - tolerance))
            } ?? 0.0
        }
    }

    @inline(__always)
    private func tagOverlap(for asset: AssetRecord) -> Double {
        guard hasNonEmptySeedTags, !(asset.tags.isEmpty && asset.suggestedTags.isEmpty) else { return 0 }
        let tags: Set<String>
        if let precomputed = precomputedNormalizedTags {
            guard let hit = precomputed[asset.id] else { return 0 }
            tags = hit
        } else {
            var built = Set<String>()
            built.reserveCapacity(asset.tags.count + asset.suggestedTags.count)
            for t in asset.tags {
                let n = SearchText.normalize(t)
                if !n.isEmpty { built.insert(n) }
            }
            for t in asset.suggestedTags {
                let n = SearchText.normalize(t)
                if !n.isEmpty { built.insert(n) }
            }
            tags = built
        }
        guard !tags.isEmpty else { return 0 }
        var maxOverlap = 0.0
        for peers in seedTagSets where !peers.isEmpty {
            var inter = 0
            if peers.count <= tags.count {
                for tag in peers where tags.contains(tag) { inter += 1 }
            } else {
                for tag in tags where peers.contains(tag) { inter += 1 }
            }
            if inter > 0 {
                let unionCount = peers.count + tags.count - inter
                let jaccard = Double(inter) / Double(max(1, unionCount))
                if jaccard > maxOverlap { maxOverlap = jaccard }
            }
        }
        return maxOverlap
    }

    /// Zero-allocation scalar scoring path mathematically identical to `score(_:)`,
    /// used when only `(score, hasQualifiedReason)` is needed (e.g., `suggestFolders` & pre-filtering `similarAssets`).
    func scoreScalar(_ asset: AssetRecord) -> (score: Double, hasQualifiedReason: Bool) {
        var sum = 0.0
        var weightTotal = 0.0
        var hasQualified = false
        if !ranks.isEmpty {
            let v = ranks[asset.id] ?? 0
            sum += v * 0.48
            weightTotal += 0.48
            if v >= 0.15 { hasQualified = true }
        }
        if let best = cloudSimilarity(for: asset.id) {
            sum += best * 0.40
            weightTotal += 0.40
            if best >= 0.45 { hasQualified = true }
        }
        if let best = visualFeatureSimilarity(for: asset.id) {
            sum += best * 0.36
            weightTotal += 0.36
            if best >= 0.22 { hasQualified = true }
        }
        if !precomputedTargetColors.isEmpty {
            let sim = colorSimilarity(for: asset)
            let w = colors.isEmpty ? 0.24 : 0.44
            sum += sim * w
            weightTotal += w
            if sim >= 0.35 { hasQualified = true }
        }
        if !seedTagSets.isEmpty {
            let overlap = tagOverlap(for: asset)
            sum += overlap * 0.18
            weightTotal += 0.18
            if overlap >= 0.20 { hasQualified = true }
        }
        let signalCapacity = max(0.35, weightTotal)
        let baseScore = sum / signalCapacity
        if !hasQualified {
            return (baseScore, false)
        }
        let rating = Double(min(5, max(0, asset.rating))) / 5.0
        return (min(1, 0.06 * rating + 0.94 * baseScore), true)
    }

    /// Single-pass zero-waste scorer that computes every signal once and only allocates
    /// `ScoredAsset` + `matchReasons` when `hasQualified && finalScore >= minScore`.
    func scoreIfQualified(_ asset: AssetRecord, minScore: Double) -> ScoredAsset? {
        var sum = 0.0
        var weightTotal = 0.0
        var r0 = 0.0; var q0 = false
        var r1 = 0.0; var q1 = false
        var r2 = 0.0; var q2 = false
        var r3 = 0.0; var q3 = false
        var r4 = 0.0; var q4 = false

        if !ranks.isEmpty {
            let v = ranks[asset.id] ?? 0
            let wv = v * 0.48
            sum += wv
            weightTotal += 0.48
            if v >= 0.15 { r0 = wv; q0 = true }
        }
        if let best = cloudSimilarity(for: asset.id) {
            let wv = best * 0.40
            sum += wv
            weightTotal += 0.40
            if best >= 0.45 { r1 = wv; q1 = true }
        }
        if let best = visualFeatureSimilarity(for: asset.id) {
            let wv = best * 0.36
            sum += wv
            weightTotal += 0.36
            if best >= 0.22 { r2 = wv; q2 = true }
        }
        if !precomputedTargetColors.isEmpty {
            let sim = colorSimilarity(for: asset)
            let w = colors.isEmpty ? 0.24 : 0.44
            let wv = sim * w
            sum += wv
            weightTotal += w
            if sim >= 0.35 { r3 = wv; q3 = true }
        }
        if !seedTagSets.isEmpty {
            let overlap = tagOverlap(for: asset)
            let wv = overlap * 0.18
            sum += wv
            weightTotal += 0.18
            if overlap >= 0.20 { r4 = wv; q4 = true }
        }
        guard q0 || q1 || q2 || q3 || q4 else { return nil }
        let signalCapacity = max(0.35, weightTotal)
        let baseScore = sum / signalCapacity
        let rating = Double(min(5, max(0, asset.rating))) / 5.0
        let finalScore = min(1, 0.06 * rating + 0.94 * baseScore)
        guard finalScore >= minScore else { return nil }

        var qualified: [(weighted: Double, reason: String)] = []
        qualified.reserveCapacity(5)
        if q0 { qualified.append((r0, "关键词匹配")) }
        if q1 { qualified.append((r1, Self.cloudReason)) }
        if q2 { qualified.append((r2, "图像特征接近")) }
        if q3 { qualified.append((r3, "配色相近")) }
        if q4 { qualified.append((r4, "相同标签")) }
        if qualified.count > 1 {
            qualified.sort { $0.weighted > $1.weighted }
        }
        return ScoredAsset(asset: asset, score: finalScore, matchReasons: qualified.map(\.reason))
    }

    private static func normalizeUnit(_ values: [Float]) -> [Float]? {
        guard !values.isEmpty else { return nil }
        var sumSq: Float = 0
        vDSP_svesq(values, 1, &sumSq, vDSP_Length(values.count))
        guard sumSq > 0, sumSq.isFinite else { return nil }
        var norm = sqrtf(sumSq)
        var unit = [Float](repeating: 0, count: values.count)
        vDSP_vsdiv(values, 1, &norm, &unit, 1, vDSP_Length(values.count))
        return unit
    }

    @inline(__always)
    private static func unitDotCosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(a.count))
        guard dot.isFinite else { return 0 }
        return min(1.0, max(0.0, Double(dot)))
    }

    func score(_ asset: AssetRecord) -> ScoredAsset {
        var signals: [(value: Double, weight: Double, threshold: Double, reason: String)] = []
        signals.reserveCapacity(5)
        if !ranks.isEmpty {
            signals.append((ranks[asset.id] ?? 0, 0.48, 0.15, "关键词匹配"))
        }
        if let best = cloudSimilarity(for: asset.id) {
            signals.append((best, 0.40, 0.45, Self.cloudReason))
        }
        if let best = visualFeatureSimilarity(for: asset.id) {
            signals.append((best, 0.36, 0.22, "图像特征接近"))
        }
        if !precomputedTargetColors.isEmpty {
            signals.append((colorSimilarity(for: asset), colors.isEmpty ? 0.24 : 0.44, 0.35, "配色相近"))
        }
        if !seedTagSets.isEmpty {
            signals.append((tagOverlap(for: asset), 0.18, 0.20, "相同标签"))
        }
        var sum = 0.0
        var weightTotal = 0.0
        for s in signals {
            sum += s.value * s.weight
            weightTotal += s.weight
        }
        let signalCapacity = max(0.35, weightTotal)
        let rating = Double(min(5, max(0, asset.rating))) / 5.0
        var qualified: [(weighted: Double, reason: String)] = []
        qualified.reserveCapacity(signals.count)
        for s in signals where s.value >= s.threshold {
            qualified.append((s.value * s.weight, s.reason))
        }
        if qualified.count > 1 {
            qualified.sort { $0.weighted > $1.weighted }
        }
        let qualifiedReasons = qualified.map(\.reason)
        let baseScore = sum / signalCapacity
        let finalScore = qualifiedReasons.isEmpty ? baseScore : min(1, 0.06 * rating + 0.94 * baseScore)
        return ScoredAsset(asset: asset, score: finalScore, matchReasons: qualifiedReasons)
    }

    func redundancy(
        _ lhs: AssetRecord,
        _ rhs: AssetRecord,
        featurePrints: [UUID: VNFeaturePrintObservation] = [:]
    ) -> Double {
        if !lhs.contentHash.isEmpty, lhs.contentHash == rhs.contentHash { return 1 }
        var result = 0.0
        if let uA = snapshot.unitEmbeddings[lhs.id], let uB = snapshot.unitEmbeddings[rhs.id], uA.model == uB.model {
            result = max(result, Self.unitDotCosine(uA.unit, uB.unit) * 0.92)
        } else {
            let l = snapshot.vectors[lhs.id]
            let r = snapshot.vectors[rhs.id]
            if let a = l?.embedding, let b = r?.embedding, l?.embeddingModel == r?.embeddingModel {
                result = max(result, Self.cosine(a, b) * 0.92)
            }
        }
        if let obsA = featurePrints[lhs.id], let obsB = featurePrints[rhs.id],
           let distance = VisionAnalyzer.visualDistance(between: obsA, and: obsB) {
            result = max(result, VisionAnalyzer.visualSimilarity(forDistance: distance))
        } else if featurePrints.isEmpty,
                  let a = snapshot.vectors[lhs.id]?.featurePrint,
                  let b = snapshot.vectors[rhs.id]?.featurePrint,
                  let distance = VisionAnalyzer.visualDistance(between: a, and: b) {
            result = max(result, VisionAnalyzer.visualSimilarity(forDistance: distance))
        }
        if let distance = Self.weightedPaletteDistance(Array(lhs.dominantColors.prefix(2)), Array(rhs.dominantColors.prefix(2))) {
            result = max(result, 0.55 * exp(-distance / 17))
        }
        return result
    }

    private static func significantSwatches(_ colors: [LabColor], maxCount: Int) -> [LabColor] {
        let valid = colors.filter { $0.l.isFinite && $0.a.isFinite && $0.b.isFinite }
        let hasProportions = valid.contains { $0.proportion > 0.001 }
        if hasProportions {
            let major = valid.filter { $0.proportion >= 0.08 }
            if !major.isEmpty { return Array(major.prefix(maxCount)) }
        }
        return Array(valid.prefix(maxCount))
    }

    /// Zero-allocation iterator matching `significantSwatches(_:maxCount:)` 100% identically.
    @inline(__always)
    private static func forEachSignificantSwatch(
        in colors: [LabColor],
        maxCount: Int,
        _ body: (LabColor) -> Void
    ) {
        guard !colors.isEmpty, maxCount > 0 else { return }
        var hasProportions = false
        var hasMajor = false
        for c in colors where c.l.isFinite && c.a.isFinite && c.b.isFinite {
            if c.proportion > 0.001 {
                hasProportions = true
                if c.proportion >= 0.08 {
                    hasMajor = true
                    break
                }
            }
        }
        let requireMajor = hasProportions && hasMajor
        var emitted = 0
        for c in colors where c.l.isFinite && c.a.isFinite && c.b.isFinite {
            if requireMajor && c.proportion < 0.08 { continue }
            body(c)
            emitted += 1
            if emitted == maxCount { break }
        }
    }

    /// Proportion-weighted average minimum CIEDE2000 from candidate's top dominant swatches to target palette.
    private static func weightedPaletteDistance(_ candidate: [LabColor], _ target: [LabColor]) -> Double? {
        let b = significantSwatches(target, maxCount: 4)
        return weightedPaletteDistancePrepared(candidate, b)
    }

    private static func weightedPaletteDistancePrepared(_ candidate: [LabColor], _ preparedTarget: [LabColor]) -> Double? {
        guard !candidate.isEmpty, !preparedTarget.isEmpty else { return nil }
        var weightedSum = 0.0
        var totalWeight = 0.0
        forEachSignificantSwatch(in: candidate, maxCount: 3) { swatch in
            var nearest = Double.infinity
            for targetSwatch in preparedTarget {
                let d = swatch.deltaE2000(to: targetSwatch)
                if d.isFinite && d < nearest { nearest = d }
            }
            guard nearest.isFinite else { return }
            let w = swatch.proportion > 0.001 ? swatch.proportion : 1.0
            weightedSum += nearest * w
            totalWeight += w
        }
        guard totalWeight > 0 else { return nil }
        return weightedSum / totalWeight
    }

    private static func significantSwatchDistancePrepared(_ candidate: [LabColor], _ preparedTarget: [LabColor]) -> Double? {
        guard !candidate.isEmpty, !preparedTarget.isEmpty else { return nil }
        var best = Double.infinity
        forEachSignificantSwatch(in: candidate, maxCount: 5) { lhs in
            for rhs in preparedTarget {
                let d = lhs.deltaE2000(to: rhs)
                if d.isFinite && d < best { best = d }
            }
        }
        return best.isFinite ? best : nil
    }

    private static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        var aa: Float = 0
        var bb: Float = 0
        let count = vDSP_Length(a.count)
        vDSP_dotpr(a, 1, b, 1, &dot, count)
        vDSP_svesq(a, 1, &aa, count)
        vDSP_svesq(b, 1, &bb, count)
        guard aa > 0, bb > 0, dot.isFinite else { return 0 }
        return min(1.0, max(0.0, Double(dot) / sqrt(Double(aa) * Double(bb))))
    }
}
