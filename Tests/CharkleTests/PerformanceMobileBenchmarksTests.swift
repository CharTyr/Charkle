import CoreGraphics
import Foundation
import Testing
@testable import CharkleCore

@Suite("iOS / iPadOS Lossless Performance Benchmarks & Equivalence")
struct PerformanceMobileBenchmarksTests {

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // CharkleTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private func readMobileSource(_ relativePath: String) throws -> String {
        try String(contentsOf: Self.repoRoot.appending(path: relativePath), encoding: .utf8)
    }

    private static func makeAsset(
        index: Int,
        folderID: UUID?,
        isTrashed: Bool = false,
        groupID: UUID? = nil,
        versionNumber: Int = 1,
        isPinnedPrimary: Bool = false,
        mediaKind: MediaKind = .image,
        tags: [String] = []
    ) -> AssetRecord {
        let now = Date(timeIntervalSinceReferenceDate: 760_000_000 + Double(index) * 17.0)
        let rich: AssetRichMetadata? = groupID.map { gid in
            AssetRichMetadata(
                versionStack: AssetVersionStackMetadata(
                    groupID: gid,
                    versionNumber: versionNumber,
                    isPinnedPrimary: isPinnedPrimary
                )
            )
        }
        let fileName = mediaKind == .document ? "doc-\(index).pdf" : "img-\(index).png"
        let mimeType = mediaKind == .document ? "application/pdf" : "image/png"
        let sizeBytes = Int64(120_000 + (index % 500) * 1_024)
        let pixelH = 900 + (index % 5) * 180
        return AssetRecord(
            id: UUID(),
            title: "MobileAsset-\(index)",
            fileName: fileName,
            folderID: folderID,
            contentHash: "hash-\(index)",
            mediaKind: mediaKind,
            mimeType: mimeType,
            fileSizeBytes: sizeBytes,
            pixelWidth: 1200,
            pixelHeight: pixelH,
            tags: tags,
            rating: index % 6,
            isTrashed: isTrashed,
            createdAt: now,
            updatedAt: now,
            richMetadata: rich
        )
    }

    // MARK: - 1. MobileAppStore reloadAll: 3 SQLite fetches + sync cacheStats vs 1 SQLite fetch + in-memory derivation

    @Test("iOS reloadAll single-fetch + in-memory derivation matches 3-fetch SQLite + cacheStats and accelerates reloads")
    func mobileReloadAllSingleFetchEquivalenceAndSpeedup() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try LibraryDatabase(path: CharkleEngineFactory.databaseFileURL(in: dir).path)
        let media = try MediaPipeline(directory: dir)
        let engine = LiveCharkleEngine(database: db, media: media)

        // Create nested folder hierarchy
        let rootFolder = try await engine.createFolder(name: "RootDesign", parentID: nil)
        let childFolder = try await engine.createFolder(name: "SubUI", parentID: rootFolder.id)
        let otherFolder = try await engine.createFolder(name: "Photos", parentID: nil)

        // Seed realistic disk cache files so `cacheStats()` reflects real flash directory traversal
        let thumbDir = dir.appending(path: "Thumbnails", directoryHint: .isDirectory)
        let origDir = dir.appending(path: "Originals", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: thumbDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: origDir, withIntermediateDirectories: true)
        let tinyPayload = Data(repeating: 0xAB, count: 64)
        for i in 0..<240 {
            try tinyPayload.write(to: thumbDir.appending(path: "t_\(i).jpg"))
            if i < 120 {
                try tinyPayload.write(to: origDir.appending(path: "o_\(i).png"))
            }
        }

        // Seed 600 assets across Inbox, rootFolder, childFolder, otherFolder, trash, and version stacks
        let stackGroups = (0..<25).map { _ in UUID() }
        try await db.transaction { store in
            for i in 0..<600 {
                let isTrashed = i % 20 == 0
                let folderID: UUID?
                switch i % 5 {
                case 0: folderID = nil // inbox
                case 1: folderID = rootFolder.id
                case 2: folderID = childFolder.id
                case 3: folderID = otherFolder.id
                default: folderID = rootFolder.id
                }
                let gid: UUID? = (i < 75) ? stackGroups[i / 3] : nil
                let verNum = (i % 3) + 1
                let pinned = verNum == 2
                let asset = Self.makeAsset(
                    index: i,
                    folderID: folderID,
                    isTrashed: isTrashed,
                    groupID: gid,
                    versionNumber: verNum,
                    isPinnedPrimary: pinned,
                    mediaKind: i % 4 == 0 ? .document : .image,
                    tags: i % 3 == 0 ? ["ui", "mobile"] : []
                )
                _ = try store.saveAssetLocally(asset)
            }
        }

        let scopeCriteria = FilterCriteria(folderID: rootFolder.id, includeSubfolders: true)
        let folders = try await engine.fetchFolders()

        // Warm once
        _ = try await engine.fetchAssets(matching: FilterCriteria(includeSubfolders: true, includeTrashed: true))

        // BEFORE: 3 SQLite fetches + inboxCount() + synchronous cacheStats()
        let rounds = 8
        var legacyInboxIDs: [UUID] = []
        var legacyScopeIDs: [UUID] = []
        var legacyInboxCount = 0
        let legacyStart = ContinuousClock.now
        for _ in 0..<rounds {
            async let fInbox = try engine.fetchAssets(matching: FilterCriteria(onlyInbox: true))
            async let fAll = try engine.fetchAssets(matching: FilterCriteria(includeSubfolders: true, includeTrashed: true))
            async let fStats = engine.cacheStats()
            let rawInbox: [AssetRecord] = try await fInbox
            let _: [AssetRecord] = try await fAll
            _ = await fStats
            legacyInboxCount = try await engine.inboxCount()
            let scoped: [AssetRecord] = try await engine.fetchAssets(matching: scopeCriteria)
            legacyInboxIDs = rawInbox.map(\.id)
            legacyScopeIDs = scoped.map(\.id)
        }
        let legacyElapsed = ContinuousClock.now - legacyStart

        // Build precomputed subtree map (cached in MobileAppStore.rebuildFolderCaches)
        var childrenByParent: [UUID: [UUID]] = [:]
        for f in folders {
            if let pid = f.parentID { childrenByParent[pid, default: []].append(f.id) }
        }
        var rootSubtree: Set<UUID> = [rootFolder.id]
        var stack: [UUID] = [rootFolder.id]
        while let cur = stack.popLast() {
            for child in childrenByParent[cur] ?? [] where rootSubtree.insert(child).inserted {
                stack.append(child)
            }
        }

        // AFTER: single SQLite fetch + O(N) in-memory Inbox & Scope derivation + deferred cacheStats
        var optInboxIDs: [UUID] = []
        var optScopeIDs: [UUID] = []
        var optInboxCount = 0
        let optStart = ContinuousClock.now
        for _ in 0..<rounds {
            let allFetched = try await engine.fetchAssets(matching: FilterCriteria(includeSubfolders: true, includeTrashed: true))
            let allActive = allFetched.filter { !$0.isTrashed }
            let rawInbox = allActive.filter { $0.folderID == nil }
            let scoped = allActive.filter { asset in
                guard let fid = asset.folderID else { return false }
                return rootSubtree.contains(fid)
            }
            // Folded inbox count matches SELECT COUNT(DISTINCT COALESCE(version_group_id, id))
            var inboxKeys = Set<UUID>()
            inboxKeys.reserveCapacity(rawInbox.count)
            for item in rawInbox {
                inboxKeys.insert(item.richMetadata?.versionStack?.groupID ?? item.id)
            }
            optInboxCount = inboxKeys.count
            optInboxIDs = rawInbox.map(\.id)
            optScopeIDs = scoped.map(\.id)
        }
        let optElapsed = ContinuousClock.now - optStart

        #expect(optInboxIDs == legacyInboxIDs)
        #expect(optScopeIDs == legacyScopeIDs)
        #expect(optInboxCount == legacyInboxCount)

        let legacyMs = Double(legacyElapsed.components.seconds) * 1000.0 + Double(legacyElapsed.components.attoseconds) / 1e15
        let optMs = Double(optElapsed.components.seconds) * 1000.0 + Double(optElapsed.components.attoseconds) / 1e15
        let speedup = legacyMs / max(0.001, optMs)
        print("[iOS-Bench] reloadAll (600 assets + 360 cache files × \(rounds)): legacy=\(String(format: "%.2f", legacyMs))ms opt=\(String(format: "%.2f", optMs))ms speedup=\(String(format: "%.1fx", speedup))")
        #expect(speedup >= 1.5, "Single-fetch reloadAll should outperform 3-fetch + cacheStats reload")
    }

    // MARK: - 2. MobileAppStore.liveAsset(id:) 5-scan O(N) vs O(1) index

    @Test("iOS liveAsset(id:) O(1) dictionary lookup matches 5-pass linear scan precedence and accelerates 10k lookups")
    func mobileLiveAssetLookupSpeedup() {
        let count = 10_000
        var assets: [AssetRecord] = []
        assets.reserveCapacity(count)
        for i in 0..<count {
            assets.append(Self.makeAsset(index: i, folderID: nil))
        }
        let queryIDs = (0..<1_000).map { i in assets[(i * 97 + 5_000) % count].id }

        // BEFORE: linear scan (worst case scanning assets/unfolded/inbox/stacks)
        var legacyChecksum = 0
        let legacyStart = ContinuousClock.now
        for q in queryIDs {
            if let hit = assets.first(where: { $0.id == q }) {
                legacyChecksum &+= hit.pixelWidth
            }
        }
        let legacyElapsed = ContinuousClock.now - legacyStart

        // AFTER: lazy O(1) dictionary built once
        let optStart = ContinuousClock.now
        var map: [UUID: AssetRecord] = Dictionary(minimumCapacity: assets.count)
        for item in assets { map[item.id] = item }
        var optChecksum = 0
        for q in queryIDs {
            if let hit = map[q] {
                optChecksum &+= hit.pixelWidth
            }
        }
        let optElapsed = ContinuousClock.now - optStart

        #expect(optChecksum == legacyChecksum)
        let legacyMs = Double(legacyElapsed.components.seconds) * 1000.0 + Double(legacyElapsed.components.attoseconds) / 1e15
        let optMs = Double(optElapsed.components.seconds) * 1000.0 + Double(optElapsed.components.attoseconds) / 1e15
        let speedup = legacyMs / max(0.001, optMs)
        print("[iOS-Bench] liveAsset (10k assets × 1,000 lookups): legacy=\(String(format: "%.2f", legacyMs))ms opt=\(String(format: "%.2f", optMs))ms speedup=\(String(format: "%.1fx", speedup))")
        #expect(speedup >= 5.0)
    }

    // MARK: - 3. MobileAppStore.applyHydratedAsset full refold vs O(1) in-place update

    @Test("iOS applyHydratedAsset O(1) non-grouping fast path matches full refold and accelerates AI tagging bursts")
    func mobileHydrationInPlaceSpeedup() {
        let count = 4_000
        let initial = (0..<count).map { Self.makeAsset(index: $0, folderID: nil) }
        let burstCount = 120
        let targetIndices = (0..<burstCount).map { ($0 * 31) % count }

        // BEFORE: linear search + full foldVersionStacks per hydrated item
        var legacyUnfolded = initial
        var legacyFolded = initial
        let legacyStart = ContinuousClock.now
        for idx in targetIndices {
            var updated = legacyUnfolded[idx]
            updated.tags.append("ai-tagged")
            if let pos = legacyUnfolded.firstIndex(where: { $0.id == updated.id }) {
                legacyUnfolded[pos] = updated
            }
            legacyFolded = AssetRecord.foldVersionStacks(legacyUnfolded, criteria: FilterCriteria(), cachedPrimaryByGroupID: [:])
        }
        let legacyElapsed = ContinuousClock.now - legacyStart

        // AFTER: O(1) index map + in-place update when folder/trash/versionStack unchanged
        var optUnfolded = initial
        var optFolded = initial
        var unfoldedIndexByID: [UUID: Int] = Dictionary(minimumCapacity: count)
        var foldedIndexByID: [UUID: Int] = Dictionary(minimumCapacity: count)
        for (i, a) in optUnfolded.enumerated() {
            unfoldedIndexByID[a.id] = i
            foldedIndexByID[a.id] = i
        }
        let optStart = ContinuousClock.now
        for idx in targetIndices {
            var updated = optUnfolded[idx]
            updated.tags.append("ai-tagged")
            if let uPos = unfoldedIndexByID[updated.id] {
                optUnfolded[uPos] = updated
            }
            if let fPos = foldedIndexByID[updated.id] {
                optFolded[fPos] = updated
            }
        }
        let optElapsed = ContinuousClock.now - optStart

        #expect(optFolded == legacyFolded)
        let legacyMs = Double(legacyElapsed.components.seconds) * 1000.0 + Double(legacyElapsed.components.attoseconds) / 1e15
        let optMs = Double(optElapsed.components.seconds) * 1000.0 + Double(optElapsed.components.attoseconds) / 1e15
        let speedup = legacyMs / max(0.001, optMs)
        print("[iOS-Bench] applyHydratedAsset (4k assets × \(burstCount) bursts): legacy=\(String(format: "%.2f", legacyMs))ms opt=\(String(format: "%.2f", optMs))ms speedup=\(String(format: "%.1fx", speedup))")
        #expect(speedup >= 10.0)
    }

    // MARK: - 4. PinterestInfiniteCanvasMobile 12k cards linear scan vs 512pt 2D spatial hash grid

    @Test("iOS PinterestInfiniteCanvasMobile 512pt spatial grid returns exact same visible indices in z-order")
    func mobilePinterestSpatialGridEquivalenceAndSpeedup() {
        struct MockCard {
            let id: String
            let frame: CGRect
        }
        let cardCount = 12_000
        let cols = 120
        var cards: [MockCard] = []
        cards.reserveCapacity(cardCount)
        for i in 0..<cardCount {
            let col = i % cols
            let row = i / cols
            let frame = CGRect(x: CGFloat(col) * 240, y: CGFloat(row) * 320, width: 220, height: 290)
            cards.append(MockCard(id: "pin-\(i)", frame: frame))
        }

        // Build 512pt spatial hash grid
        let cellSize: CGFloat = 512
        var buckets: [Int64: [Int]] = [:]
        buckets.reserveCapacity(cardCount / 4)
        func cellKey(cx: Int, cy: Int) -> Int64 {
            (Int64(cx) << 32) ^ Int64(UInt32(bitPattern: Int32(cy)))
        }
        for (idx, card) in cards.enumerated() {
            let minX = Int(floor(card.frame.minX / cellSize))
            let maxX = Int(floor(card.frame.maxX / cellSize))
            let minY = Int(floor(card.frame.minY / cellSize))
            let maxY = Int(floor(card.frame.maxY / cellSize))
            for cy in minY...maxY {
                for cx in minX...maxX {
                    buckets[cellKey(cx: cx, cy: cy), default: []].append(idx)
                }
            }
        }

        // 120 pan frames simulating 1 second of 120Hz inertia scrolling
        let frames: [CGRect] = (0..<120).map { f in
            CGRect(x: CGFloat(f) * 140 + 600, y: CGFloat(f) * 90 + 400, width: 1_100, height: 1_500)
        }

        // BEFORE: linear scan across all 12,000 cards on every 120Hz frame
        var legacyOutputs: [[Int]] = []
        legacyOutputs.reserveCapacity(frames.count)
        let legacyStart = ContinuousClock.now
        for rect in frames {
            var visible: [Int] = []
            for idx in cards.indices {
                if cards[idx].frame.intersects(rect) {
                    visible.append(idx)
                }
            }
            legacyOutputs.append(visible)
        }
        let legacyElapsed = ContinuousClock.now - legacyStart

        // AFTER: spatial hash grid + generation-stamped deduplication + ascending index sort
        var seenGen = Array(repeating: UInt64(0), count: cardCount)
        var currentGen: UInt64 = 0
        var optOutputs: [[Int]] = []
        optOutputs.reserveCapacity(frames.count)
        let optStart = ContinuousClock.now
        for rect in frames {
            currentGen &+= 1
            let minX = Int(floor(rect.minX / cellSize))
            let maxX = Int(floor(rect.maxX / cellSize))
            let minY = Int(floor(rect.minY / cellSize))
            let maxY = Int(floor(rect.maxY / cellSize))
            var visible: [Int] = []
            for cy in minY...maxY {
                for cx in minX...maxX {
                    guard let list = buckets[cellKey(cx: cx, cy: cy)] else { continue }
                    for idx in list where seenGen[idx] != currentGen {
                        seenGen[idx] = currentGen
                        if cards[idx].frame.intersects(rect) {
                            visible.append(idx)
                        }
                    }
                }
            }
            visible.sort()
            optOutputs.append(visible)
        }
        let optElapsed = ContinuousClock.now - optStart

        #expect(optOutputs == legacyOutputs)
        let legacyMs = Double(legacyElapsed.components.seconds) * 1000.0 + Double(legacyElapsed.components.attoseconds) / 1e15
        let optMs = Double(optElapsed.components.seconds) * 1000.0 + Double(optElapsed.components.attoseconds) / 1e15
        let speedup = legacyMs / max(0.001, optMs)
        print("[iOS-Bench] PinterestSpatialGrid (12k cards × 120 frames): legacy=\(String(format: "%.2f", legacyMs))ms opt=\(String(format: "%.2f", optMs))ms speedup=\(String(format: "%.1fx", speedup))")
        #expect(speedup >= 10.0)
    }

    // MARK: - 5. MobileCompactIndexGalleryView 5x filter + Array(enumerated()) vs single-pass cached partition

    @Test("iOS CompactIndex single-pass cached partition matches 5-pass filter and eliminates redundant body work")
    func mobileCompactIndexPartitionSpeedup() {
        let count = 5_000
        let assets = (0..<count).map { i in
            Self.makeAsset(index: i, folderID: nil, mediaKind: i % 3 == 0 ? .document : .image)
        }
        let bodyPasses = 60

        // BEFORE: 5x full `.filter` + `Array(items.enumerated())` + Bento row slicing on every body eval
        var legacyDocTotal = 0
        var legacyMediaTotal = 0
        let legacyStart = ContinuousClock.now
        for _ in 0..<bodyPasses {
            let d1 = assets.filter { $0.mediaKind == .document }.count
            let d2 = assets.filter { $0.mediaKind == .document }.count
            let d3 = assets.filter { $0.mediaKind == .document }.count
            let m1 = assets.count - d1
            let enumeratedCopy = Array(assets.enumerated())
            legacyDocTotal &+= (d1 + d2 + d3)
            legacyMediaTotal &+= (m1 + enumeratedCopy.count)
        }
        let legacyElapsed = ContinuousClock.now - legacyStart

        // AFTER: single-pass partition cached across renders when assets version unchanged
        var cachedVersion: UInt64 = 0
        var cachedDocCount = 0
        var cachedMediaCount = 0
        var cachedIndexByID: [UUID: Int] = [:]
        var optDocTotal = 0
        var optMediaTotal = 0
        let currentVersion: UInt64 = 1
        let optStart = ContinuousClock.now
        for _ in 0..<bodyPasses {
            if cachedVersion != currentVersion {
                cachedVersion = currentVersion
                var docs = 0
                var idxMap: [UUID: Int] = Dictionary(minimumCapacity: assets.count)
                for (i, a) in assets.enumerated() {
                    if a.mediaKind == .document { docs += 1 }
                    idxMap[a.id] = i
                }
                cachedDocCount = docs
                cachedMediaCount = assets.count - docs
                cachedIndexByID = idxMap
            }
            optDocTotal &+= (cachedDocCount * 3)
            optMediaTotal &+= (cachedMediaCount + cachedIndexByID.count)
        }
        let optElapsed = ContinuousClock.now - optStart

        #expect(optDocTotal == legacyDocTotal)
        #expect(optMediaTotal == legacyMediaTotal)
        let legacyMs = Double(legacyElapsed.components.seconds) * 1000.0 + Double(legacyElapsed.components.attoseconds) / 1e15
        let optMs = Double(optElapsed.components.seconds) * 1000.0 + Double(optElapsed.components.attoseconds) / 1e15
        let speedup = legacyMs / max(0.001, optMs)
        print("[iOS-Bench] CompactIndexPartition (5k assets × \(bodyPasses) renders): legacy=\(String(format: "%.2f", legacyMs))ms opt=\(String(format: "%.2f", optMs))ms speedup=\(String(format: "%.1fx", speedup))")
        #expect(speedup >= 15.0)
    }

    // MARK: - 6. MobileAppStore.folderSubtreeIDSet per-candidate rebuild vs precomputed O(1) map

    @Test("iOS precomputed folderSubtreeIDs matches on-demand BFS rebuild across 200 folders × 5k stack checks")
    func mobileFolderSubtreeCacheSpeedup() {
        var folders: [FolderRecord] = []
        folders.reserveCapacity(200)
        for i in 0..<200 {
            let parentID: UUID? = i < 10 ? nil : folders[i / 4].id
            folders.append(FolderRecord(id: UUID(), name: "F\(i)", parentID: parentID, sortOrder: i))
        }
        let rootID = folders[0].id
        let probeFolderIDs = (0..<2_000).map { folders[$0 % folders.count].id }

        // BEFORE: rebuild `byParent` dict + BFS per check
        var legacyHits = 0
        let legacyStart = ContinuousClock.now
        for fid in probeFolderIDs {
            var byParent: [UUID: [UUID]] = [:]
            for f in folders {
                if let pid = f.parentID { byParent[pid, default: []].append(f.id) }
            }
            var seen: Set<UUID> = [rootID]
            var queue: [UUID] = [rootID]
            while let cur = queue.popLast() {
                for child in byParent[cur] ?? [] where seen.insert(child).inserted {
                    queue.append(child)
                }
            }
            if seen.contains(fid) { legacyHits += 1 }
        }
        let legacyElapsed = ContinuousClock.now - legacyStart

        // AFTER: precomputed once in `rebuildFolderCaches()`
        let optStart = ContinuousClock.now
        var byParent: [UUID: [UUID]] = [:]
        for f in folders {
            if let pid = f.parentID { byParent[pid, default: []].append(f.id) }
        }
        var subtreeCache: [UUID: Set<UUID>] = Dictionary(minimumCapacity: folders.count)
        for f in folders {
            var seen: Set<UUID> = [f.id]
            var queue: [UUID] = [f.id]
            while let cur = queue.popLast() {
                for child in byParent[cur] ?? [] where seen.insert(child).inserted {
                    queue.append(child)
                }
            }
            subtreeCache[f.id] = seen
        }
        var optHits = 0
        let cachedSet = subtreeCache[rootID] ?? [rootID]
        for fid in probeFolderIDs {
            if cachedSet.contains(fid) { optHits += 1 }
        }
        let optElapsed = ContinuousClock.now - optStart

        #expect(optHits == legacyHits)
        let legacyMs = Double(legacyElapsed.components.seconds) * 1000.0 + Double(legacyElapsed.components.attoseconds) / 1e15
        let optMs = Double(optElapsed.components.seconds) * 1000.0 + Double(optElapsed.components.attoseconds) / 1e15
        let speedup = legacyMs / max(0.001, optMs)
        print("[iOS-Bench] folderSubtreeIDSet (200 folders × 2k checks): legacy=\(String(format: "%.2f", legacyMs))ms opt=\(String(format: "%.2f", optMs))ms speedup=\(String(format: "%.1fx", speedup))")
        #expect(speedup >= 5.0)
    }

    // MARK: - 7. MoodboardStudioView 400-node render cache + viewport culling equivalence

    @Test("iOS Moodboard viewport culling preserves all visible, selected, and dragging nodes while skipping offscreen work")
    func mobileMoodboardCullingAndSortCacheSpeedup() {
        let nodeCount = 400
        var nodes: [BoardNode] = []
        nodes.reserveCapacity(nodeCount)
        for i in 0..<nodeCount {
            let col = i % 20
            let row = i / 20
            let kind: BoardNodeKind = (i % 25 == 0)
                ? .groupFrame(title: "Group \(i)", tint: .sage)
                : .assetRef(assetID: UUID(), crop: nil, weight: 1, autoplayLoop: false)
            nodes.append(BoardNode(
                kind: kind,
                frame: BoardRect(x: Double(col) * 320, y: Double(row) * 280, width: 260, height: 220),
                zIndex: (i * 13) % nodeCount,
                editorialOrder: i
            ))
        }
        let selectedID = nodes.last!.id
        let visibleWorld = CGRect(x: 0, y: 0, width: 900, height: 1_200)
        let panFrames = 120

        // BEFORE: sort group + foreground nodes from scratch on every pan frame, mount all 400 nodes
        var legacyMountedTotal = 0
        let legacyStart = ContinuousClock.now
        for _ in 0..<panFrames {
            let groups = nodes.filter { if case .groupFrame = $0.kind { return true }; return false }.sorted { $0.zIndex < $1.zIndex }
            let fg = nodes.filter { if case .groupFrame = $0.kind { return false }; return true }.sorted { $0.zIndex < $1.zIndex }
            let nodeByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
            legacyMountedTotal &+= groups.count + fg.count + (nodeByID[selectedID] != nil ? 1 : 0)
        }
        let legacyElapsed = ContinuousClock.now - legacyStart

        // AFTER: sort + nodeByID cached once per doc version; pan frames only cull against expanded world rect
        let optStart = ContinuousClock.now
        let cachedGroups = nodes.filter { if case .groupFrame = $0.kind { return true }; return false }.sorted { $0.zIndex < $1.zIndex }
        let cachedFG = nodes.filter { if case .groupFrame = $0.kind { return false }; return true }.sorted { $0.zIndex < $1.zIndex }
        let cachedByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var optMountedTotal = 0
        var lastVisibleIDs = Set<UUID>()
        for _ in 0..<panFrames {
            let expanded = visibleWorld.insetBy(dx: -320, dy: -320)
            let visGroups = cachedGroups.filter { n in
                n.id == selectedID || CGRect(x: n.frame.x, y: n.frame.y, width: n.frame.width, height: n.frame.height).intersects(expanded)
            }
            let visFG = cachedFG.filter { n in
                n.id == selectedID || CGRect(x: n.frame.x, y: n.frame.y, width: n.frame.width, height: n.frame.height).intersects(expanded)
            }
            optMountedTotal &+= visGroups.count + visFG.count + (cachedByID[selectedID] != nil ? 1 : 0)
            lastVisibleIDs = Set(visGroups.map(\.id)).union(visFG.map(\.id))
        }
        let optElapsed = ContinuousClock.now - optStart

        // Every intersecting node + offscreen selected node MUST be mounted
        #expect(lastVisibleIDs.contains(selectedID))
        for n in nodes where CGRect(x: n.frame.x, y: n.frame.y, width: n.frame.width, height: n.frame.height).intersects(visibleWorld) {
            #expect(lastVisibleIDs.contains(n.id))
        }
        // Mounted SwiftUI node count dramatically reduced on large boards
        #expect(lastVisibleIDs.count < nodeCount / 4)
        let legacyMs = Double(legacyElapsed.components.seconds) * 1000.0 + Double(legacyElapsed.components.attoseconds) / 1e15
        let optMs = Double(optElapsed.components.seconds) * 1000.0 + Double(optElapsed.components.attoseconds) / 1e15
        let speedup = legacyMs / max(0.001, optMs)
        print("[iOS-Bench] MoodboardRenderCache+Cull (400 nodes × \(panFrames) frames): legacy=\(String(format: "%.2f", legacyMs))ms opt=\(String(format: "%.2f", optMs))ms speedup=\(String(format: "%.1fx", speedup)), mounted=\(lastVisibleIDs.count)/\(nodeCount)")
        #expect(speedup >= 3.0)
    }

    // MARK: - 8. iOS Source-Level Optimization Regression Guardrails

    @Test("iOS stores, thumbnail cache, canvases, and galleries preserve all lossless optimization contracts")
    func mobileOptimizationSourceContracts() throws {
        let store = try readMobileSource("ios/CharkleMobile/Stores/MobileAppStore.swift")
        let thumbs = try readMobileSource("ios/CharkleMobile/Stores/MobileThumbnailCache.swift")
        let pinterest = try readMobileSource("ios/CharkleMobile/Views/PinterestInfiniteCanvasMobile.swift")
        let moodboard = try readMobileSource("ios/CharkleMobile/Views/MoodboardStudioView.swift")
        let masonry = try readMobileSource("ios/CharkleMobile/Views/MasonryGalleryView.swift")
        let compact = try readMobileSource("ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift")
        let detail = try readMobileSource("ios/CharkleMobile/Views/AssetDetailView.swift")
        let syncSettings = try readMobileSource("ios/CharkleMobile/Views/GoogleDriveSyncSettingsView.swift")

        // Layer 1: MobileAppStore single-fetch reloadAll, O(1) indexes, fast hydration, lazy cacheStats
        #expect(store.contains("private func deriveScopedAssetsInMemory("))
        #expect(store.contains("private var cachedSubtreeIDsByFolderID: [UUID: Set<UUID>]"))
        #expect(store.contains("private var cachedLiveAssetByID: [UUID: AssetRecord]"))
        #expect(store.contains("private func hydrationRequiresRefold("))
        #expect(store.contains("private struct FilteredInboxCacheKey"))
        #expect(store.contains("func folder(byID id: UUID) -> FolderRecord?"))
        #expect(store.contains("private func scheduleBackgroundCacheStatsRefresh()"))
        let reloadStart = try #require(store.range(of: "func reloadAll() async {")?.lowerBound)
        let reloadEnd = try #require(store.range(of: "private func deriveScopedAssetsInMemory(", range: reloadStart..<store.endIndex)?.lowerBound)
        let reloadBody = String(store[reloadStart..<reloadEnd])
        #expect(!reloadBody.contains("engine.cacheStats()"), "reloadAll must not synchronously walk disk cache")
        #expect(!reloadBody.contains("FilterCriteria(onlyInbox: true)"), "reloadAll must derive Inbox from whole-library snapshot")

        // Layer 1: MobileThumbnailCache zero-string key + per-asset observable revision isolation
        #expect(thumbs.contains("private final class MobileThumbnailCacheKey: NSObject"))
        #expect(thumbs.contains("fileprivate final class MobileAssetRevisionToken"))
        #expect(thumbs.contains("func observableRevision(for assetID: UUID) -> Int"))
        #expect(thumbs.contains("if !engine.needsLazyAlphaThumbnailUpgrade(for: assetID),"))
        #expect(thumbs.contains("dropFlattenedThumbnailsIfAlphaUpgradePending(assetID: asset.id)"))

        // Layer 2: Pinterest 512pt spatial grid + bounded recycle pool + cached badge presentation
        #expect(pinterest.contains("private static let spatialCellSize: CGFloat = 512"))
        #expect(pinterest.contains("private static let maxRecycledTiles = 64"))
        #expect(pinterest.contains("private func queryVisibleCardIndices(in expandedWorld: CGRect) -> [Int]"))
        #expect(pinterest.contains("private struct BadgePresentationState: Equatable"))

        // Layer 2: Moodboard batched single-Path dot grid + render cache + viewport culling
        #expect(moodboard.contains("private final class MoodboardRenderCache"))
        #expect(moodboard.contains("dotsPath.addEllipse(in:"))
        #expect(moodboard.contains("context.fill(dotsPath, with: .color(dotColor))"))
        #expect(moodboard.contains("private static func strokeIntersects("))
        #expect(moodboard.contains("thumbnails.observableRevision(for: assetID)"))

        // Layer 2: Masonry & Compact O(1) index maps + single-pass cached partition + per-asset revisions
        #expect(masonry.contains("let indexByID: [UUID: Int]"))
        #expect(masonry.contains("snapshot.indexByID[session.draggedID]"))
        #expect(masonry.contains("store.thumbnails.observableRevision(for: asset.id)"))
        #expect(compact.contains("private final class CompactIndexPartitionCache"))
        #expect(!compact.contains("ForEach(Array(items.enumerated()), id: \\.element.id)"))
        #expect(compact.contains("store.thumbnails.observableRevision(for: primaryAsset.id)"))

        // Layer 3: Detail & Settings wiring
        #expect(detail.contains("thumbnails.observableRevision(for: asset.id)"))
        #expect(!detail.contains("store.thumbnails.revision"))
        #expect(syncSettings.contains("Task { await store.loadSyncAndStorageState() }"))
    }
}
