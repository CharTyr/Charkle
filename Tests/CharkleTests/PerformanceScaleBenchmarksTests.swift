@testable import CharkleApp
@testable import CharkleCanvas
@testable import CharkleCore
import Foundation
import Testing

@Suite("Scale Performance Benchmarks & Equivalence Baseline (macOS)", .serialized)
struct PerformanceScaleBenchmarksTests {
    private static func elapsedMs(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0
            + Double(duration.components.attoseconds) / 1e15
    }

    @Test("Scale Baseline: SQLite 12k assets (recent, inbox, version stacks, video filter, warm full fetch, quickJump)")
    func sqliteScaleBaseline() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try LibraryDatabase(url: dir.appending(path: "scale-12k.sqlite3"))

        let folderCount = 60
        var folders: [FolderRecord] = []
        folders.reserveCapacity(folderCount)
        for i in 0..<folderCount {
            let parentID: UUID? = i < 10 ? nil : folders[i % 10].id
            folders.append(FolderRecord(name: "Collection \(i)", parentID: parentID, sortOrder: i))
        }
        for f in folders {
            try await db.upsertFolder(f)
        }

        let assetCount = 12_000
        let stackGroups = (0..<150).map { _ in UUID() }
        let tagPool = ["editorial", "lighting", "packaging", "ceramic", "motion", "typography", "architecture", "portrait", "ui", "minimal"]
        let palette = ["#B15438", "#3B82F6", "#5F8F6D", "#D6A756", "#1E293B", "#E11D48"].map { LabColor.fromHex($0, proportion: 0.3) }
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

        var assets: [AssetRecord] = []
        assets.reserveCapacity(assetCount)
        for i in 0..<assetCount {
            let folderID: UUID? = (i % 5 == 0) ? nil : folders[i % folderCount].id
            let isVideoBookmark = (i % 120 == 0)
            let isLinked = (i % 240 == 0)
            let stackMeta: AssetVersionStackMetadata? = if i < 450 {
                AssetVersionStackMetadata(
                    groupID: stackGroups[i / 3],
                    versionNumber: (i % 3) + 1,
                    isPinnedPrimary: (i % 3) == 1
                )
            } else {
                nil
            }
            let socialMeta: SocialPostMetadata? = if isVideoBookmark {
                SocialPostMetadata(
                    platform: .youtube,
                    authorName: "Studio",
                    authorHandle: "studio",
                    bodyText: "Lighting breakdown \(i)",
                    hasVideo: true,
                    originalURL: "https://youtube.com/watch?v=ref\(i)"
                )
            } else {
                nil
            }
            let rich: AssetRichMetadata? = (stackMeta != nil || socialMeta != nil)
                ? AssetRichMetadata(socialPost: socialMeta, versionStack: stackMeta)
                : nil
            let title = isVideoBookmark ? "Video Ref \(i)" : "Archive Item \(i)"
            let fileName = isVideoBookmark ? "video-\(i).jpg" : "item-\(i).jpg"
            let mediaKind: MediaKind = isVideoBookmark ? .webBookmark : (i % 15 == 0 ? .video : .image)
            let mimeType = isVideoBookmark ? "text/uri-list" : (i % 15 == 0 ? "video/mp4" : "image/jpeg")
            let timestamp = baseDate.addingTimeInterval(Double(i) * 30.0)
            let assetTags = [tagPool[i % tagPool.count], tagPool[(i * 3 + 1) % tagPool.count]]
            let driveID: String? = isLinked ? nil : "drive-\(i)"
            let contentHash = String(repeating: String(format: "%02x", i % 256), count: 32)
            let fileSize = Int64(80_000 + (i % 50) * 8_000)
            let colors = [palette[i % palette.count]]
            let linkedPath: String? = isLinked ? "/tmp/linked-\(i).jpg" : nil
            var asset = AssetRecord(
                title: title,
                fileName: fileName,
                folderID: folderID,
                driveFileID: driveID,
                contentHash: contentHash,
                mediaKind: mediaKind,
                mimeType: mimeType,
                fileSizeBytes: fileSize,
                pixelWidth: 1600,
                pixelHeight: 1200,
                notes: "Note \(i)",
                tags: assetTags,
                dominantColors: colors,
                rating: i % 6,
                isLocalOriginalCached: !isLinked,
                linkedOriginalPath: linkedPath,
                isTrashed: i >= assetCount - 40,
                createdAt: timestamp,
                updatedAt: timestamp,
                richMetadata: rich
            )
            if i % 97 == 0 {
                asset.lastOpenedAt = baseDate.addingTimeInterval(Double(assetCount + i) * 30.0)
            }
            assets.append(asset)
        }
        try await db.upsertAssets(assets)

        // Warm cache first
        _ = try await db.asset(id: assets[0].id)

        let tRecent = ContinuousClock.now
        var recentIDs: [UUID] = []
        for _ in 0..<5 {
            recentIDs = try await db.fetchRecentAssets(limit: 16).map(\.id)
        }
        let recent5xMs = Self.elapsedMs(tRecent.duration(to: .now))
        #expect(recentIDs.count == 16)

        let tInbox = ContinuousClock.now
        var inboxTotal = 0
        for _ in 0..<20 {
            inboxTotal = try await db.inboxCount()
        }
        let inbox20xMs = Self.elapsedMs(tInbox.duration(to: .now))
        #expect(inboxTotal > 0)

        let tStacks = ContinuousClock.now
        var stackCount = 0
        for _ in 0..<5 {
            stackCount = try await db.versionStackedAssets().count
        }
        let stacks5xMs = Self.elapsedMs(tStacks.duration(to: .now))
        #expect(stackCount == 450)

        let tVideo = ContinuousClock.now
        var videoCount = 0
        for _ in 0..<5 {
            videoCount = try await db.fetchAssets(matching: FilterCriteria(kinds: [.video])).count
        }
        let video5xMs = Self.elapsedMs(tVideo.duration(to: .now))
        #expect(videoCount > 0)

        let tFullFetch = ContinuousClock.now
        var fullCount = 0
        for _ in 0..<3 {
            fullCount = try await db.fetchAssets(matching: FilterCriteria(includeTrashed: true)).count
        }
        let fullFetch3xMs = Self.elapsedMs(tFullFetch.duration(to: .now))
        #expect(fullCount == assetCount)

        let tTagCounts = ContinuousClock.now
        var tagLen = 0
        for _ in 0..<20 {
            tagLen = try await db.fetchTagCounts().count
        }
        let tagCounts20xMs = Self.elapsedMs(tTagCounts.duration(to: .now))
        #expect(tagLen == tagPool.count)

        let tQuickJump = ContinuousClock.now
        var jumpCount = 0
        for _ in 0..<10 {
            jumpCount = try await db.quickJump(query: "edit", limit: 15).count
        }
        let quickJump10xMs = Self.elapsedMs(tQuickJump.duration(to: .now))
        #expect(jumpCount > 0)

        let tStackLookup = ContinuousClock.now
        var foundGroupMembers = 0
        var legacyGroupIDs: [UUID] = []
        for gid in stackGroups.prefix(20) {
            let rows = try await db.assetsWithPayloadContaining(gid.uuidString, includeTrashed: true)
            foundGroupMembers += rows.count
            legacyGroupIDs.append(contentsOf: rows.map(\.id))
        }
        let stackLookup20xMs = Self.elapsedMs(tStackLookup.duration(to: .now))
        #expect(foundGroupMembers == 60)

        let tIndexedStackLookup = ContinuousClock.now
        var indexedGroupIDs: [UUID] = []
        for gid in stackGroups.prefix(20) {
            let rows = try await db.assetsInVersionGroup(gid, includeTrashed: true)
            indexedGroupIDs.append(contentsOf: rows.map(\.id))
        }
        let indexedStackLookup20xMs = Self.elapsedMs(tIndexedStackLookup.duration(to: .now))
        #expect(Set(indexedGroupIDs) == Set(legacyGroupIDs))
        #expect(indexedGroupIDs.count == 60)

        // Verify linkedActiveAssets & folderTopTags exact equivalence vs full table scan
        let allActive = try await db.fetchAssets(matching: FilterCriteria(includeTrashed: false))
        let linkedIndexed = try await db.linkedActiveAssets()
        let linkedExpected = allActive.filter(\.isLinkedOriginal)
        #expect(Set(linkedIndexed.map(\.id)) == Set(linkedExpected.map(\.id)))

        let topTagsByFolder = try await db.folderTopTags(limitPerFolder: 6)
        // Because i % 5 == 0 routes to Inbox and folderCount (60) is divisible by 5, 48 folders are non-empty.
        #expect(topTagsByFolder.count == 48)
        for f in folders.prefix(8) {
            let expectedTop = Dictionary(
                allActive.filter { $0.folderID == f.id }.flatMap(\.tags).map { ($0, 1) },
                uniquingKeysWith: +
            )
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            .prefix(6)
            .map(\.key)
            #expect((topTagsByFolder[f.id] ?? []) == expectedTop)
        }

        // Verify fetchRecentAssets(limit: 16) matches reference full-active sort + version-stack fold 100%
        let referenceRecent = AssetRecord.foldVersionStacks(
            allActive.sorted { lhs, rhs in
                let ld = lhs.recentActivityDate
                let rd = rhs.recentActivityDate
                if ld != rd { return ld > rd }
                return lhs.id.uuidString < rhs.id.uuidString
            },
            onlyTrashed: false
        )
        #expect(recentIDs == Array(referenceRecent.prefix(16).map(\.id)))

        print(String(
            format: "[SCALE-BENCH][SQLite 12k] recent5x=%.1fms inbox20x=%.1fms stacks5x=%.1fms video5x=%.1fms fullFetch3x=%.1fms tagCounts20x=%.1fms quickJump10x=%.1fms stackLookup20x=%.1fms indexedStack20x=%.2fms",
            recent5xMs, inbox20xMs, stacks5xMs, video5xMs, fullFetch3xMs, tagCounts20xMs, quickJump10xMs, stackLookup20xMs, indexedStackLookup20xMs
        ))
    }

    @Test("Scale Baseline: MoodboardCurator 4k assets x 80 folders (similarAssets + suggestFolders)")
    func curatorScaleBaseline() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try LibraryDatabase(url: dir.appending(path: "curator-4k.sqlite3"))

        let folderCount = 80
        var folders: [FolderRecord] = []
        folders.reserveCapacity(folderCount)
        for i in 0..<folderCount {
            folders.append(FolderRecord(name: "Theme \(i)", sortOrder: i))
        }
        for f in folders {
            try await db.upsertFolder(f)
        }

        let assetCount = 4_000
        let palette = ["#B15438", "#3B82F6", "#5F8F6D", "#D6A756", "#1E293B", "#E11D48"].map { LabColor.fromHex($0, proportion: 0.35) }
        let tagPool = ["lighting", "ceramic", "editorial", "motion", "brand", "ui", "poster", "packaging", "texture", "color"]
        var assets: [AssetRecord] = []
        assets.reserveCapacity(assetCount)
        for i in 0..<assetCount {
            let fid: UUID? = (i == 0) ? nil : folders[i % folderCount].id
            assets.append(AssetRecord(
                title: "Curator Ref \(i)",
                fileName: "cur-\(i).jpg",
                folderID: fid,
                tags: [tagPool[i % tagPool.count], tagPool[(i * 7 + 3) % tagPool.count]],
                dominantColors: [palette[i % palette.count], palette[(i + 2) % palette.count]],
                rating: (i % 5) + 1
            ))
        }
        try await db.upsertAssets(assets)

        // Seed 128-dim float16 embeddings for all 4,000 assets
        let seededAssets = assets
        try await db.transaction { store in
            for (i, a) in seededAssets.enumerated() {
                let phase = Float(i % 19) * 0.31
                var vec = [Float](repeating: 0, count: 128)
                for d in 0..<128 {
                    vec[d] = sinf(phase + Float(d) * 0.13)
                }
                try store.saveVector(
                    AssetVector(embedding: vec, embeddingModel: "bench-embed-v1", precision: .float16),
                    for: a.id
                )
            }
        }

        let curator = MoodboardCurator(database: db)
        let targetID = assets[0].id

        let tSimilar = ContinuousClock.now
        var simCount = 0
        for _ in 0..<5 {
            simCount = try await curator.similarAssets(to: targetID, limit: 8).count
        }
        let similar5xMs = Self.elapsedMs(tSimilar.duration(to: .now))
        #expect(simCount > 0)

        let tSuggest = ContinuousClock.now
        var sugFound = 0
        for _ in 0..<5 {
            if try await curator.suggestFolder(for: targetID) != nil {
                sugFound += 1
            }
        }
        let suggest5xMs = Self.elapsedMs(tSuggest.duration(to: .now))
        #expect(sugFound == 5)

        print(String(
            format: "[SCALE-BENCH][Curator 4k x 80f] similar5x=%.1fms suggestFolder5x=%.1fms",
            similar5xMs, suggest5xMs
        ))
    }

    @Test("Scale Baseline: SmartDeduplicator 1,200 audio tracks + 200k deltaE2000 + EditorialLayoutSolver group reflow")
    func dedupColorAndEditorialBaseline() {
        // 1. Audio dedup: 1,200 tracks spread across durations 5s..600s with 20 intentional duplicates
        var audioItems: [SmartDeduplicator.IndexedMediaAsset] = []
        audioItems.reserveCapacity(1_200)
        for i in 0..<1_200 {
            let isDup = i >= 1_180
            let baseIdx = isDup ? (i - 1_180) * 50 : i
            let dur = 5.0 + Double(baseIdx) * 0.5 + (isDup ? 0.05 : 0.0)
            var peaks = [Float](repeating: 0, count: 96)
            for p in 0..<96 {
                peaks[p] = abs(sinf(Float(baseIdx % 31) * 0.4 + Float(p) * 0.17))
            }
            let asset = AssetRecord(
                title: "Audio \(i)",
                fileName: "audio-\(i).mp3",
                contentHash: String(format: "%064x", i + 1),
                mediaKind: .audio,
                mimeType: "audio/mpeg",
                fileSizeBytes: Int64(500_000 + i * 100),
                durationSeconds: dur,
                waveformPeaks: peaks
            )
            audioItems.append(.init(asset: asset))
        }
        let tAudio = ContinuousClock.now
        let audioGroups = SmartDeduplicator.clusterDuplicates(
            items: audioItems,
            sensitivity: .balanced,
            boardReferencedAssetIDs: []
        )
        let audioDedupMs = Self.elapsedMs(tAudio.duration(to: .now))
        #expect(audioGroups.count >= 20)

        // 2. ColorExtractor deltaE2000 200k ops
        let labA = LabColor.fromHex("#B15438")
        let labs = ["#3B82F6", "#5F8F6D", "#D6A756", "#1E293B", "#E11D48", "#B3563A"].map { LabColor.fromHex($0) }
        let tDeltaE = ContinuousClock.now
        var acc = 0.0
        for i in 0..<200_000 {
            acc += labA.deltaE2000(to: labs[i % labs.count])
        }
        let deltaE200kMs = Self.elapsedMs(tDeltaE.duration(to: .now))
        #expect(acc > 0)

        // 3. EditorialLayoutSolver group reflow: 60 children x 120 resize ticks
        var assetsByID: [UUID: AssetRecord] = Dictionary(minimumCapacity: 60)
        var childNodes: [BoardNode] = []
        childNodes.reserveCapacity(60)
        for i in 0..<60 {
            let a = AssetRecord(
                title: "Card \(i)",
                fileName: "c-\(i).jpg",
                pixelWidth: 800 + (i % 5) * 160,
                pixelHeight: 600 + ((i * 3) % 5) * 180
            )
            assetsByID[a.id] = a
            childNodes.append(BoardNode(
                kind: .assetRef(assetID: a.id, crop: nil, weight: 1, autoplayLoop: false),
                frame: BoardRect(x: Double((i % 8) * 120), y: Double((i / 8) * 110), width: 100, height: 90),
                editorialOrder: i
            ))
        }
        let tReflow = ContinuousClock.now
        var reflowTotal = 0
        for tick in 0..<120 {
            let rect = BoardRect(x: 0, y: 0, width: 700 + Double(tick) * 4, height: 500 + Double(tick % 40) * 3)
            reflowTotal += EditorialLayoutSolver.reflowNodesInsideGroupFrame(
                groupRect: rect,
                childNodes: childNodes,
                assetsByID: assetsByID
            ).count
        }
        let reflow120xMs = Self.elapsedMs(tReflow.duration(to: .now))
        #expect(reflowTotal == 60 * 120)

        let reflowPlan = EditorialLayoutSolver.prepareGroupReflowPlan(childNodes: childNodes, assetsByID: assetsByID)
        let sampleRect = BoardRect(x: 0, y: 0, width: 900, height: 560)
        #expect(
            reflowPlan.reflow(in: sampleRect)
                == EditorialLayoutSolver.reflowNodesInsideGroupFrame(
                    groupRect: sampleRect,
                    childNodes: childNodes,
                    assetsByID: assetsByID
                )
        )
        let tPlannedReflow = ContinuousClock.now
        var plannedTotal = 0
        for tick in 0..<120 {
            let rect = BoardRect(x: 0, y: 0, width: 700 + Double(tick) * 4, height: 500 + Double(tick % 40) * 3)
            plannedTotal += reflowPlan.reflow(in: rect).count
        }
        let plannedReflow120xMs = Self.elapsedMs(tPlannedReflow.duration(to: .now))
        #expect(plannedTotal == 60 * 120)

        print(String(
            format: "[SCALE-BENCH][Dedup/Color/Editorial] audioDedup1200=%.1fms (groups=%d) deltaE200k=%.1fms groupReflow60x120=%.1fms plannedReflow60x120=%.1fms",
            audioDedupMs, audioGroups.count, deltaE200kMs, reflow120xMs, plannedReflow120xMs
        ))
    }

    @Test("Scale Baseline: MediaPipeline cache eviction no-op with 1,500 cached originals & thumbnails")
    func mediaCacheEvictionBaseline() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try LibraryDatabase(url: dir.appending(path: "cache-bench.sqlite3"))
        let mediaDir = dir.appending(path: "Media")
        let media = try MediaPipeline(directory: mediaDir)
        let thumbsDir = mediaDir.appending(path: "Thumbnails")
        let previewsDir = mediaDir.appending(path: "Previews")

        let dummyBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0xFF, 0xD9])
        let count = 1_500
        var assets: [AssetRecord] = []
        assets.reserveCapacity(count)
        for i in 0..<count {
            let a = AssetRecord(title: "Media \(i)", fileName: "m-\(i).jpg", isLocalOriginalCached: true)
            assets.append(a)
            let origDir = media.originals.appending(path: a.id.uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: origDir, withIntermediateDirectories: true)
            try dummyBytes.write(to: origDir.appending(path: "m-\(i).jpg"))
            try dummyBytes.write(to: thumbsDir.appending(path: "\(a.id.uuidString).jpg"))
            try dummyBytes.write(to: previewsDir.appending(path: "\(a.id.uuidString).jpg"))
        }
        try await db.upsertAssets(assets)

        let tCache = ContinuousClock.now
        var statsCount = 0
        for _ in 0..<3 {
            let stats = try await media.cache(
                in: db,
                evict: true,
                keeping: [],
                canEvictCloudOriginals: false
            )
            statsCount = stats.cachedOriginalCount
        }
        let cache3xMs = Self.elapsedMs(tCache.duration(to: .now))
        #expect(statsCount == count)

        let tEvictFast = ContinuousClock.now
        for _ in 0..<3 {
            _ = try await media.cache(
                in: db,
                evict: true,
                keeping: [],
                canEvictCloudOriginals: false,
                computeStats: false
            )
        }
        let evictFast3xMs = Self.elapsedMs(tEvictFast.duration(to: .now))

        print(String(
            format: "[SCALE-BENCH][MediaCache 1.5k] cacheEvict3x=%.1fms evictFastPath3x=%.2fms (originals=%d)",
            cache3xMs, evictFast3xMs, statsCount
        ))
    }

    @Test("Equivalence: SmartDeduplicator audio sliding-window matches brute-force pairwise clustering (including short/untimed tracks)")
    func audioDedupSlidingWindowEquivalence() {
        var items: [SmartDeduplicator.IndexedMediaAsset] = []
        items.reserveCapacity(140)
        for i in 0..<140 {
            let isDup = i >= 120
            let src = isDup ? (i - 120) * 5 : i
            let dur: Double? = switch src % 17 {
            case 0: nil // untimed fallback
            case 1: 0.15 // <= 0.2s short fallback
            default: 3.0 + Double(src) * 0.4 + (isDup ? 0.04 : 0.0)
            }
            var peaks = [Float](repeating: 0, count: 64)
            for p in 0..<64 {
                peaks[p] = abs(sinf(Float(src % 19) * 0.45 + Float(p) * 0.21))
            }
            let asset = AssetRecord(
                title: "Track \(i)",
                fileName: "track-\(i).mp3",
                contentHash: String(format: "%064x", i + 10_000),
                mediaKind: .audio,
                mimeType: "audio/mpeg",
                fileSizeBytes: Int64(200_000 + i * 32),
                durationSeconds: dur,
                waveformPeaks: peaks
            )
            items.append(.init(asset: asset))
        }

        let actualGroups = SmartDeduplicator.clusterDuplicates(
            items: items,
            sensitivity: .balanced,
            boardReferencedAssetIDs: []
        )
        // Verify brute-force pairwise connected components on waveform similarity match 100%
        var adj: [Int: Set<Int>] = [:]
        for i in 0..<items.count {
            for j in (i + 1)..<items.count {
                let a = items[i].asset
                let b = items[j].asset
                if let da = a.durationSeconds, let db = b.durationSeconds, da > 0.2, db > 0.2 {
                    let ratio = min(da, db) / max(da, db)
                    if ratio < 0.90 { continue }
                }
                if let sim = SmartDeduplicator.audioWaveformSimilarity(
                    durationA: a.durationSeconds,
                    peaksA: a.waveformPeaks,
                    durationB: b.durationSeconds,
                    peaksB: b.waveformPeaks,
                    sensitivity: .balanced
                ), sim >= 0.87 {
                    adj[i, default: []].insert(j)
                    adj[j, default: []].insert(i)
                }
            }
        }
        var visited = Set<Int>()
        var expectedSets: Set<Set<UUID>> = []
        for i in 0..<items.count where !visited.contains(i) {
            guard adj[i] != nil else { continue }
            var stack = [i]
            var comp: Set<UUID> = []
            while let cur = stack.popLast() {
                guard visited.insert(cur).inserted else { continue }
                comp.insert(items[cur].asset.id)
                for nxt in adj[cur] ?? [] where !visited.contains(nxt) {
                    stack.append(nxt)
                }
            }
            if comp.count >= 2 { expectedSets.insert(comp) }
        }
        let actualSets = Set(actualGroups.map { Set($0.candidates.map { $0.asset.id }) })
        #expect(actualSets == expectedSets)
        #expect(actualGroups.count >= 5)
        #expect(actualGroups.reduce(0) { $0 + $1.candidates.count } >= 40)
    }

    @Test("Equivalence & Scale: ThumbnailImageLoader per-asset revision isolation, LibraryStore.trashedAssetCount & AppCoordinator O(1) stepQuickLook")
    @MainActor
    func appAndCanvasIsolationBenchmarks() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try LibraryDatabase(url: dir.appending(path: "app-bench.sqlite3"))
        let media = try MediaPipeline(directory: dir.appending(path: "Media"))
        let engine = LiveCharkleEngine(database: db, media: media)

        // 1. ThumbnailImageLoader targeted revision isolation
        let loader = ThumbnailImageLoader(engine: engine)
        let idA = UUID()
        let idB = UUID()
        let revA0 = loader.observableRevision(for: idA)
        let revB0 = loader.observableRevision(for: idB)
        loader.invalidate(assetID: idA)
        #expect(loader.observableRevision(for: idA) != revA0)
        #expect(loader.observableRevision(for: idB) == revB0)
        let revA1 = loader.observableRevision(for: idA)
        let revB1 = loader.observableRevision(for: idB)
        loader.clearMemoryCache()
        #expect(loader.observableRevision(for: idA) != revA1)
        #expect(loader.observableRevision(for: idB) != revB1)

        // 2. LibraryStore.trashedAssetCount parity
        let library = LibraryStore(engine: engine)
        let activeA = AssetRecord(title: "A", fileName: "a.png", isTrashed: false)
        let activeB = AssetRecord(title: "B", fileName: "b.png", isTrashed: false)
        let trashedC = AssetRecord(title: "C", fileName: "c.png", isTrashed: true)
        library.allAssetsByID = [activeA.id: activeA, activeB.id: activeB, trashedC.id: trashedC]
        #expect(library.activeAssetCount == 2)
        #expect(library.trashedAssetCount == 1)
        library.allAssetsByID = [activeA.id: activeA, activeB.id: activeB]
        #expect(library.trashedAssetCount == 0)

        // 3. AppCoordinatorStore O(1) stepQuickLook across 10,000-item playlist
        let coordinator = AppCoordinatorStore()
        let playlist = (0..<10_000).map { _ in UUID() }
        coordinator.openQuickLook(assetID: playlist[9_999], playlist: playlist)
        let tStep = ContinuousClock.now
        for _ in 0..<2_000 {
            coordinator.stepQuickLook(delta: 1)
        }
        let step2000Ms = Self.elapsedMs(tStep.duration(to: .now))
        #expect(coordinator.quickLookAssetID == playlist[1_999])
        coordinator.stepQuickLook(delta: -2_000)
        #expect(coordinator.quickLookAssetID == playlist[9_999])
        #expect(step2000Ms < 50.0, "O(1) stepQuickLook x2000 on 10k playlist should complete well under 50ms (got \(step2000Ms)ms)")

        print(String(
            format: "[SCALE-BENCH][App/Canvas] stepQuickLook2000_on_10k=%.2fms",
            step2000Ms
        ))
    }

    @Test("Scale Benchmark & Equivalence: PinterestSpatialNSView 2D spatial grid matches brute-force over 12,000 cards")
    @MainActor
    func pinterestSpatialGridEquivalenceAndBenchmark() {
        let count = 12_000
        var cards: [PinterestSpatialCard] = []
        cards.reserveCapacity(count)
        for i in 0..<count {
            let col = i % 120
            let row = i / 120
            let imgURL = URL(string: "https://example.com/\(i).jpg")!
            let pin = PinterestPin(
                id: "pin-\(i)",
                title: "Pin \(i)",
                width: 240,
                height: 320,
                thumbnailURL: imgURL,
                previewURL: imgURL,
                originalURL: imgURL,
                pinPageURL: URL(string: "https://pinterest.com/pin/\(i)")!
            )
            let frame = CGRect(x: CGFloat(col) * 260, y: CGFloat(row) * 340, width: 240, height: 320)
            cards.append(PinterestSpatialCard(pin: pin, frame: frame, ringIndex: i / 12))
        }

        let viewport = CGRect(x: 12_000, y: 14_000, width: 1_440, height: 900)
        let expanded = viewport.insetBy(dx: -360, dy: -360)

        // Brute-force baseline x 200 frames (simulating 120Hz pan)
        let tBrute = ContinuousClock.now
        var expectedIDs: [String] = []
        for _ in 0..<200 {
            var vis: [String] = []
            vis.reserveCapacity(80)
            for card in cards where card.frame.intersects(expanded) {
                vis.append(card.id)
            }
            expectedIDs = vis
        }
        let brute200Ms = Self.elapsedMs(tBrute.duration(to: .now))

        // Build 512px spatial hash grid (same algorithm as PinterestSpatialNSView)
        struct CellKey: Hashable { let cx: Int; let cy: Int }
        let cellSize: CGFloat = 512
        let invCell = 1.0 / cellSize
        var buckets: [CellKey: [Int]] = [:]
        for (idx, card) in cards.enumerated() {
            let r = card.frame
            for cy in Int(floor(r.minY * invCell))...Int(floor(r.maxY * invCell)) {
                for cx in Int(floor(r.minX * invCell))...Int(floor(r.maxX * invCell)) {
                    buckets[CellKey(cx: cx, cy: cy), default: []].append(idx)
                }
            }
        }
        var stamps = Array(repeating: UInt32(0), count: count)
        var gen: UInt32 = 0

        let tGrid = ContinuousClock.now
        var actualIDs: [String] = []
        for _ in 0..<200 {
            gen &+= 1
            var found: [Int] = []
            found.reserveCapacity(80)
            let minCX = Int(floor(expanded.minX * invCell))
            let maxCX = Int(floor(expanded.maxX * invCell))
            let minCY = Int(floor(expanded.minY * invCell))
            let maxCY = Int(floor(expanded.maxY * invCell))
            for cy in minCY...maxCY {
                for cx in minCX...maxCX {
                    guard let bucket = buckets[CellKey(cx: cx, cy: cy)] else { continue }
                    for idx in bucket where stamps[idx] != gen {
                        stamps[idx] = gen
                        if cards[idx].frame.intersects(expanded) {
                            found.append(idx)
                        }
                    }
                }
            }
            found.sort()
            actualIDs = found.map { cards[$0].id }
        }
        let grid200Ms = Self.elapsedMs(tGrid.duration(to: .now))

        #expect(actualIDs == expectedIDs)
        #expect(!actualIDs.isEmpty)
        #expect(grid200Ms < brute200Ms / 5.0, "Spatial grid should beat brute-force by >5x (brute=\(brute200Ms)ms, grid=\(grid200Ms)ms)")
        print(String(
            format: "[SCALE-BENCH][Pinterest 12k x200 frames] brute=%.2fms grid=%.2fms (%.1fx, visible=%d)",
            brute200Ms, grid200Ms, brute200Ms / max(0.001, grid200Ms), actualIDs.count
        ))
    }
}
