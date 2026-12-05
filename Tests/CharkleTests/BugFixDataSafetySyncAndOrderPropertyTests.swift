@testable import CharkleCanvas
@testable import CharkleCore
import CoreGraphics
import Foundation
import Testing

@Suite("Bug-Fix Property Tests — Data Safety, Sync, Gallery & Custom Reorder")
struct BugFixDataSafetySyncAndOrderPropertyTests {

    // MARK: - 1. R4 Guarded Permanent Delete Partition Invariant

    @Test("Property: R4 permanentlyDeleteTrashedAssets partitions arbitrary mixed/duplicate ID batches and never deletes active assets")
    func r4PermanentDeletePartitionInvariant() async throws {
        try await PropertyRunner.checkAsync("R4 permanent delete partition", iterations: 35, seed: 0xDA7A_0001) { rng, iter in
            let engine = PlaceholderCharkleEngine()
            let totalAssets = rng.nextInt(in: 3...12)
            var activeIDs: Set<UUID> = []
            var trashedIDs: Set<UUID> = []

            for i in 0..<totalAssets {
                let asset = try #require(
                    try await engine.ingest(
                        [.textSnippet(title: "Asset-\(iter)-\(i)", text: "Body-\(i)", sourceURL: nil)],
                        targetFolderID: nil,
                        targetBoardID: nil
                    ).first
                )
                if rng.nextBool() {
                    _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [asset.id], isTrashed: true))
                    trashedIDs.insert(asset.id)
                } else {
                    activeIDs.insert(asset.id)
                }
            }

            let missingIDs = Set((0..<rng.nextInt(in: 1...4)).map { _ in rng.nextUUID() })
            let universe = Array(activeIDs) + Array(trashedIDs) + Array(missingIDs)

            // Build a random batch with duplicates and random ordering
            var batch: [UUID] = []
            let batchLen = rng.nextInt(in: 1...(universe.count * 2))
            for _ in 0..<batchLen {
                batch.append(rng.pick(universe))
            }
            let uniqueBatch = Set(batch)

            let result = try await engine.permanentlyDeleteTrashedAssets(ids: batch)
            let deletedSet = Set(result.deletedIDs)
            let skippedSet = Set(result.skippedNonTrashedIDs)
            let missingSet = Set(result.missingIDs)

            // Exact partition invariants
            #expect(deletedSet == uniqueBatch.intersection(trashedIDs), "Deleted set mismatch on iter=\(iter)")
            #expect(skippedSet == uniqueBatch.intersection(activeIDs), "Skipped active set mismatch on iter=\(iter)")
            #expect(missingSet == uniqueBatch.intersection(missingIDs), "Missing set mismatch on iter=\(iter)")
            #expect(deletedSet.isDisjoint(with: skippedSet) && deletedSet.isDisjoint(with: missingSet) && skippedSet.isDisjoint(with: missingSet))
            #expect(deletedSet.union(skippedSet).union(missingSet) == uniqueBatch)

            // No active asset may EVER be deleted
            for activeID in activeIDs {
                let stillThere = try await engine.fetchAsset(id: activeID)
                #expect(stillThere != nil && stillThere?.isTrashed == false, "Active asset lost on iter=\(iter)")
            }
            for deletedID in deletedSet {
                #expect(try await engine.fetchAsset(id: deletedID) == nil, "Deleted trashed asset survived on iter=\(iter)")
            }
        }
    }

    // MARK: - 2. FilterCriteria onlyTrashed / includeTrashed Partition Parity

    @Test("Property: FilterCriteria onlyTrashed and default active queries partition active vs trashed assets strictly")
    func filterCriteriaTrashPartitionProperty() async throws {
        let tagPool = ["design", "ref", "wip", "hero"]
        try await PropertyRunner.checkAsync("FilterCriteria trash partition", iterations: 25, seed: 0xF117_0002) { rng, iter in
            let engine = PlaceholderCharkleEngine()
            let count = rng.nextInt(in: 4...12)
            for i in 0..<count {
                let asset = try #require(
                    try await engine.ingest(
                        [.textSnippet(title: "T\(i)", text: "B\(i)", sourceURL: nil)],
                        targetFolderID: nil,
                        targetBoardID: nil
                    ).first
                )
                let chosenTag = rng.pick(tagPool)
                let isTrashed = rng.nextBool()
                _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [asset.id], addTags: [chosenTag], isTrashed: isTrashed))
            }

            let filterTag = rng.pick(tagPool)
            let activeOnly = try await engine.fetchAssets(matching: FilterCriteria(tags: [filterTag]))
            let trashedOnly = try await engine.fetchAssets(matching: FilterCriteria(tags: [filterTag], onlyTrashed: true))
            let combined = try await engine.fetchAssets(matching: FilterCriteria(tags: [filterTag], includeTrashed: true))

            #expect(activeOnly.allSatisfy { !$0.isTrashed }, "Active query leaked trashed asset on iter=\(iter)")
            #expect(trashedOnly.allSatisfy { $0.isTrashed }, "onlyTrashed leaked active asset on iter=\(iter)")
            let activeIDs = Set(activeOnly.map(\.id))
            let trashedIDs = Set(trashedOnly.map(\.id))
            #expect(activeIDs.isDisjoint(with: trashedIDs))
            #expect(activeIDs.union(trashedIDs) == Set(combined.map(\.id)), "active U trashed != includeTrashed on iter=\(iter)")
        }
    }

    // MARK: - 3. CustomAssetOrderEngine Bijection, Filtered Stability & Fresh-On-Top

    @Test("Property: CustomAssetOrderEngine.computeReorderedIDs is always a bijection and preserves relative order of non-dragged items")
    func customAssetReorderBijectionAndStability() {
        PropertyRunner.check("CustomAssetOrderEngine bijection", iterations: 200, seed: 0x08DE_0003) { rng, iter in
            let n = rng.nextInt(in: 2...20)
            let ids = (0..<n).map { _ in rng.nextUUID() }
            let dragCount = rng.nextInt(in: 1...max(1, n - 1))
            let dragged = Array(rng.shuffled(ids).prefix(dragCount))
            let target = rng.pick(ids)
            let result = CustomAssetOrderEngine.computeReorderedIDs(
                currentOrderedIDs: ids,
                draggedIDs: dragged,
                targetAssetID: target,
                zone: rng.nextBool() ? .before : .after
            )

            // 1. Always a bijection (exact same elements, zero duplicates, zero drops)
            #expect(result.order.count == ids.count, "Count changed on iter=\(iter)")
            #expect(Set(result.order) == Set(ids), "Elements changed on iter=\(iter)")

            // 2. `changed` flag matches actual order difference
            #expect(result.changed == (result.order != ids), "`changed` flag lied on iter=\(iter)")

            // 3. Relative order of all non-dragged elements is strictly preserved
            let draggedSet = Set(dragged)
            let beforeOthers = ids.filter { !draggedSet.contains($0) }
            let afterOthers = result.order.filter { !draggedSet.contains($0) }
            #expect(beforeOthers == afterOthers, "Non-dragged relative order corrupted on iter=\(iter)")

            // 4. Relative order of dragged elements matches their original visual order when changed
            if result.changed {
                let expectedDraggedVisual = ids.filter { draggedSet.contains($0) }
                let actualDraggedVisual = result.order.filter { draggedSet.contains($0) }
                #expect(actualDraggedVisual == expectedDraggedVisual, "Multi-select relative order lost on iter=\(iter)")
            }
        }
    }

    @Test("Property: CustomAssetOrderEngine.applyCustomOrder always places unranked fresh imports ahead of ranked items")
    func customAssetOrderFreshImportsOnTop() {
        PropertyRunner.check("Fresh imports on top", iterations: 150, seed: 0x08DE_0004) { rng, iter in
            let n = rng.nextInt(in: 2...15)
            let assets = (0..<n).map { i in
                AssetRecord(
                    id: rng.nextUUID(),
                    title: "A\(i)",
                    fileName: "a\(i).png",
                    createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(i * 10))
                )
            }
            let rankedCount = rng.nextInt(in: 0...n)
            let rankedIDs = Array(rng.shuffled(assets.map(\.id)).prefix(rankedCount))
            let rankedSet = Set(rankedIDs)

            let ordered = CustomAssetOrderEngine.applyCustomOrder(assets, customOrder: rankedIDs)
            #expect(ordered.count == assets.count)
            #expect(Set(ordered.map(\.id)) == Set(assets.map(\.id)))

            let unrankedCount = n - rankedCount
            let prefixIDs = ordered.prefix(unrankedCount).map(\.id)
            let suffixIDs = ordered.dropFirst(unrankedCount).map(\.id)
            #expect(prefixIDs.allSatisfy { !rankedSet.contains($0) }, "Ranked item leaked ahead of fresh import on iter=\(iter)")
            #expect(Array(suffixIDs) == rankedIDs, "Ranked suffix order mismatch on iter=\(iter)")
        }
    }

    @Test("Property: Edge auto-scroll is strictly zero in the center, negative near top, positive near bottom, and bounded")
    func edgeAutoScrollMonotonicityProperty() {
        PropertyRunner.check("Edge auto-scroll math", iterations: 200, seed: 0x08DE_0005) { rng, iter in
            let top = CGFloat(rng.nextDouble(in: 20...120))
            let height = CGFloat(rng.nextDouble(in: 400...1200))
            let bottom = top + height

            // Center point is ALWAYS 0
            let centerY = (top + bottom) * 0.5
            #expect(CustomAssetOrderEngine.computeEdgeAutoScrollDelta(
                pointerY: centerY,
                topBoundary: top,
                bottomBoundary: bottom
            ) == 0, "Non-zero scroll at center on iter=\(iter)")

            // Near top hot zone -> <= 0; near bottom hot zone -> >= 0
            let nearTop = top + CGFloat(rng.nextDouble(in: 0...15))
            let nearBottom = bottom - CGFloat(rng.nextDouble(in: 0...15))
            let topDelta = CustomAssetOrderEngine.computeEdgeAutoScrollDelta(pointerY: nearTop, topBoundary: top, bottomBoundary: bottom)
            let botDelta = CustomAssetOrderEngine.computeEdgeAutoScrollDelta(pointerY: nearBottom, topBoundary: top, bottomBoundary: bottom)
            #expect(topDelta.isFinite && topDelta <= 0, "Top hot zone scrolled down on iter=\(iter)")
            #expect(botDelta.isFinite && botDelta >= 0, "Bottom hot zone scrolled up on iter=\(iter)")
        }
    }

    // MARK: - 4. CharkleDragIdentifiers Disjointness & Exact Order Preservation

    @Test("Property: CharkleDragIdentifiers round-trips arbitrary UUID sequences in exact order and keeps asset/folder namespaces strictly disjoint")
    @MainActor
    func dragIdentifiersDisjointnessAndOrderProperty() {
        PropertyRunner.check("CharkleDragIdentifiers disjointness", iterations: 150, seed: 0xD8A6_0006) { rng, iter in
            let count = rng.nextInt(in: 1...12)
            let ids = (0..<count).map { _ in rng.nextUUID() }

            let assetPayload = CharkleDragIdentifiers.encode(assetIDs: ids)
            #expect(CharkleDragIdentifiers.decodeAssetIDs(from: assetPayload) == ids, "Asset drag order lost on iter=\(iter)")
            #expect(CharkleDragIdentifiers.decodeFolderIDs(from: assetPayload) == nil, "Asset payload decoded as folder on iter=\(iter)")

            let folderPayload = CharkleDragIdentifiers.encode(folderIDs: ids)
            #expect(CharkleDragIdentifiers.decodeFolderIDs(from: folderPayload) == ids, "Folder drag order lost on iter=\(iter)")
            #expect(CharkleDragIdentifiers.decodeAssetIDs(from: folderPayload) == nil, "Folder payload decoded as asset on iter=\(iter)")
        }
    }

    // MARK: - 5. MasonryLayoutEngine paneTransitionScrollY Top-Pin & Clamped Bounds

    @Test("Property: MasonryLayoutEngine.paneTransitionScrollY always preserves scrollY=0 at top and stays finite & clamped when scrolled")
    func masonryPaneTransitionScrollYProperty() {
        PropertyRunner.check("Masonry paneTransitionScrollY", iterations: 150, seed: 0x0A50_0007) { rng, iter in
            let totalHeight = CGFloat(rng.nextDouble(in: 800...8000))
            let viewportHeight = CGFloat(rng.nextDouble(in: 400...1200))
            let topInset = CGFloat(rng.nextDouble(in: 40...120))
            let oldRect = CGRect(x: 20, y: rng.nextDouble(in: 150...3000), width: 220, height: 260)
            let newRect = CGRect(x: 20, y: rng.nextDouble(in: 150...3000), width: 200, height: 240)

            // At top (oldScrollY == 0), result MUST always be 0
            let atTop = MasonryLayoutEngine.paneTransitionScrollY(
                oldScrollY: 0,
                oldAnchorRect: oldRect,
                newAnchorRect: newRect,
                anchorNormV: 0.5,
                anchorScreenY: oldRect.midY,
                topInset: topInset,
                totalHeight: totalHeight,
                viewportHeight: viewportHeight
            )
            #expect(atTop == 0, "Top scroll drifted to \(atTop) on iter=\(iter)")

            // When scrolled down, result MUST be finite and within [0, max(0, totalHeight - viewportHeight)]
            let oldScrollY = CGFloat(rng.nextDouble(in: 50...2000))
            let scrolled = MasonryLayoutEngine.paneTransitionScrollY(
                oldScrollY: oldScrollY,
                oldAnchorRect: oldRect,
                newAnchorRect: newRect,
                anchorNormV: CGFloat(rng.nextDouble(in: 0...1)),
                anchorScreenY: oldRect.midY - oldScrollY,
                topInset: topInset,
                totalHeight: totalHeight,
                viewportHeight: viewportHeight
            )
            let maxScroll = max(0, totalHeight - viewportHeight)
            #expect(scrolled.isFinite && scrolled >= -0.001 && scrolled <= maxScroll + 0.001,
                    "Scrolled Y \(scrolled) out of [0, \(maxScroll)] on iter=\(iter)")
        }
    }

    // MARK: - 6. LibraryDatabase Viewport-Only Local Save & Legacy Remote Camera Isolation

    @Test("Property: Viewport-only saves emit zero sync ops and legacy remote ops never overwrite local camera")
    func viewportLocalIsolationAndRemoteCameraStripping() async throws {
        let db = try LibraryDatabase()
        let saved = try await db.saveBoardLocally(MoodboardDocument(title: "Init", mode: .freeform))
        let encoder = JSONEncoder()

        try await PropertyRunner.checkAsync("Viewport local sync isolation", iterations: 40, seed: 0x514C_0008) { rng, iter in
            var current = try #require(await db.board(id: saved.id))
            let pendingBefore = try await db.pendingOpCount()

            // 1. Arbitrary viewport-only local save must emit 0 sync ops
            current.viewportCenter = BoardPoint(x: rng.nextDouble(in: -5000...5000), y: rng.nextDouble(in: -5000...5000))
            current.viewportZoom = rng.nextDouble(in: 0.05...8.0)
            let persisted = try await db.saveBoardLocally(current)
            #expect(try await db.pendingOpCount() == pendingBefore, "Viewport save emitted sync op on iter=\(iter)")

            // 2. Legacy remote op containing viewportCenter/viewportZoom + new title must update title but preserve local camera
            let remoteTitle = "Remote-\(iter)-" + rng.nextASCIIString(lengthRange: 3...10)
            let fields = [
                "title": try encoder.encode(remoteTitle).base64EncodedString(),
                "viewportCenter": try encoder.encode(BoardPoint(x: 99999, y: -99999)).base64EncodedString(),
                "viewportZoom": try encoder.encode(4.2).base64EncodedString()
            ]
            let empty: [String: [String]] = ["removed": [], "updated": []]
            let wire: [String: Any] = [
                "id": saved.id.uuidString,
                "fields": fields,
                "nodes": empty,
                "connectors": empty,
                "strokes": empty
            ]
            let delta = try JSONDecoder().decode(BoardChanges.self, from: JSONSerialization.data(withJSONObject: wire))
            let op = SyncOperation(
                stamp: SyncStamp(time: persisted.updatedHLC + Int64(iter + 1), device: "legacy-peer"),
                change: .board(delta)
            )
            try await db.apply(op)

            let merged = try #require(await db.board(id: saved.id))
            #expect(merged.title == remoteTitle, "Non-camera field not merged on iter=\(iter)")
            #expect(merged.viewportCenter == persisted.viewportCenter, "Remote op overwrote local viewportCenter on iter=\(iter)")
            #expect(merged.viewportZoom == persisted.viewportZoom, "Remote op overwrote local viewportZoom on iter=\(iter)")
        }
    }

    // MARK: - 7. SyncFields.diff / merge Lossless Round-Trip for VideoClipAnnotations

    @Test("Property: SyncFields.diff + SyncFields.merge round-trips arbitrary videoClipAnnotations losslessly with uppercase UUIDs")
    func syncFieldsVideoClipAnnotationsRoundTrip() throws {
        try PropertyRunner.check("SyncFields clip annotations round-trip", iterations: 80, seed: 0x514C_0009) { rng, iter in
            let base = AssetRecord(
                id: rng.nextUUID(),
                title: "Video",
                fileName: "video.webloc",
                mediaKind: .webBookmark,
                sourceURL: "https://www.bilibili.com/video/BV1xx411c7mD"
            )
            var annotated = base
            var rich = AssetRichMetadata()
            let clipCount = rng.nextInt(in: 1...6)
            var expectedClips: [VideoClipAnnotation] = []
            for i in 0..<clipCount {
                let start = rng.nextDouble(in: 0...1000).rounded()
                let end = start + rng.nextDouble(in: 1...120).rounded()
                let t = Date(timeIntervalSinceReferenceDate: Double(786_000_000 + i * 100))
                let clipID = rng.nextUUID()
                expectedClips.append(VideoClipAnnotation(
                    id: clipID.uuidString.lowercased(),
                    startSeconds: start,
                    endSeconds: end,
                    title: "Clip-\(i)-" + rng.nextASCIIString(lengthRange: 2...10),
                    note: "Note-\(i)",
                    colorHex: "#2A60E0",
                    hasThumbnail: rng.nextBool(),
                    createdAt: t,
                    updatedAt: t
                ))
            }
            rich.videoClipAnnotations = expectedClips
            annotated.richMetadata = rich

            let delta = try SyncFields.diff(annotated, base, excluding: AssetChanges.excluded)
            var clocks = SyncClocks()
            let merged = try SyncFields.merge(
                delta,
                into: base,
                excluding: AssetChanges.excluded,
                stamp: SyncStamp(time: Int64(1000 + iter), device: "peer-dev"),
                clocks: &clocks
            )

            #expect(merged.videoClipAnnotations.count == expectedClips.count, "Clip count mismatch on iter=\(iter)")
            let gotByID = Dictionary(uniqueKeysWithValues: merged.videoClipAnnotations.map { ($0.id, $0) })
            for want in expectedClips {
                let canonicalID = want.id.uppercased()
                let got = try #require(gotByID[canonicalID], "Missing canonical uppercase clip UUID \(canonicalID) on iter=\(iter)")
                #expect(got.startSeconds == want.startSeconds && got.endSeconds == want.endSeconds)
                #expect(got.title == want.title && got.note == want.note)
            }
        }
    }

    // MARK: - 8. Unicode Case-Variant Tag Folding Never Traps

    @Test("Property: LibraryDatabase.fetchTagCounts folds non-ASCII case variants cleanly without duplicate lowercased keys")
    func unicodeTagFoldingNoDuplicateKeys() async throws {
        let variantGroups = [
            ["Über", "über", "ÜBER"],
            ["Café", "café", "CAFÉ"],
            ["Naïve", "naïve"],
            ["Design", "design", "DESIGN"],
            ["素材", "素材"]
        ]
        try await PropertyRunner.checkAsync("Unicode tag folding", iterations: 25, seed: 0x041C_000A) { rng, iter in
            let db = try LibraryDatabase()
            var assets: [AssetRecord] = []
            for i in 0..<rng.nextInt(in: 3...10) {
                let group = rng.pick(variantGroups)
                let variant = rng.pick(group)
                assets.append(AssetRecord(
                    id: rng.nextUUID(),
                    title: "TagAsset-\(i)",
                    fileName: "t\(i).png",
                    tags: [variant]
                ))
            }
            try await db.upsertAssets(assets)
            let counts = try await db.fetchTagCounts()
            let lowerKeys = counts.map { $0.name.lowercased() }
            #expect(Set(lowerKeys).count == lowerKeys.count, "Duplicate lowercased tag keys returned on iter=\(iter): \(lowerKeys)")
            #expect(counts.reduce(0) { $0 + $1.count } == assets.count, "Total tag count mismatch on iter=\(iter)")
        }
    }
}
