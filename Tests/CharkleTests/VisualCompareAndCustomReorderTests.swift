import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import CharkleCanvas
@testable import CharkleCore

@Suite("Non-Document Visual Version Compare & Gallery Custom Drag-to-Reorder Tests")
struct VisualCompareAndCustomReorderTests {

    private static func makeAsset(
        id: UUID = UUID(),
        title: String,
        createdOffset: TimeInterval,
        rating: Int = 0,
        bytes: Int64 = 1024
    ) -> AssetRecord {
        let now = Date(timeIntervalSinceReferenceDate: 750_000_000 + createdOffset)
        return AssetRecord(
            id: id,
            title: title,
            fileName: "\(title).png",
            contentHash: id.uuidString,
            mediaKind: .image,
            mimeType: "image/png",
            fileSizeBytes: bytes,
            pixelWidth: 800,
            pixelHeight: 600,
            rating: rating,
            createdAt: now,
            updatedAt: now
        )
    }

    @Test("SortOrder.custom encodes to wire rawValue 'custom' and sorts cleanly in LibraryDatabase")
    func sortOrderCustomWireAndDatabaseContract() async throws {
        let encoded = try JSONEncoder().encode(CharkleCore.SortOrder.custom)
        #expect(String(data: encoded, encoding: .utf8) == "\"custom\"")
        #expect(try JSONDecoder().decode(CharkleCore.SortOrder.self, from: encoded) == .custom)
        #expect(CharkleCore.SortOrder.custom.localizedLabel == "自定义")

        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try LibraryDatabase(path: dir.appending(path: "Library.sqlite3").path)

        let older = Self.makeAsset(title: "older", createdOffset: 10)
        let newer = Self.makeAsset(title: "newer", createdOffset: 50)
        try await db.transaction { store in
            _ = try store.saveAssetLocally(older)
            _ = try store.saveAssetLocally(newer)
        }

        let fetched = try await db.fetchAssets(matching: FilterCriteria(sortBy: .custom))
        #expect(fetched.map(\.id) == [newer.id, older.id])
    }

    @Test("CustomAssetOrderEngine keeps fresh imports on top and preserves saved order for ranked items")
    func applyCustomOrderKeepsUnrankedFreshImportsOnTop() {
        let a = Self.makeAsset(title: "A", createdOffset: 10)
        let b = Self.makeAsset(title: "B", createdOffset: 20)
        let c = Self.makeAsset(title: "C", createdOffset: 30)
        let fresh = Self.makeAsset(title: "Fresh", createdOffset: 100)

        // Incoming list is newest-first: [fresh, c, b, a]
        let ordered = CustomAssetOrderEngine.applyCustomOrder(
            [fresh, c, b, a],
            customOrder: [b.id, a.id, c.id]
        )
        #expect(ordered.map(\.id) == [fresh.id, b.id, a.id, c.id])
    }

    @Test("Filtered folder reorder preserves exact relative order of assets outside the active filter")
    func filteredBaselinePreservesNonVisibleAssets() {
        let f1a = Self.makeAsset(title: "F1-A", createdOffset: 100)
        let f2x = Self.makeAsset(title: "F2-X", createdOffset: 90)
        let f1b = Self.makeAsset(title: "F1-B", createdOffset: 80)
        let f2y = Self.makeAsset(title: "F2-Y", createdOffset: 70)
        let f1c = Self.makeAsset(title: "F1-C", createdOffset: 60)

        let baseline = CustomAssetOrderEngine.buildFullBaselineOrder(
            visibleAssets: [f1a, f1b, f1c],
            allNonTrashedAssets: [f1a, f2x, f1b, f2y, f1c],
            previousSortBy: .newest,
            previousCustomOrder: []
        )
        #expect(baseline == [f1a.id, f2x.id, f1b.id, f2y.id, f1c.id])

        // Move F1-C before F1-A inside Folder 1; Folder 2's relative order (F2-X before F2-Y) stays untouched.
        let moved = CustomAssetOrderEngine.computeReorderedIDs(
            currentOrderedIDs: baseline,
            draggedIDs: [f1c.id],
            targetAssetID: f1a.id,
            zone: .before
        )
        #expect(moved.changed)
        #expect(moved.order == [f1c.id, f1a.id, f2x.id, f1b.id, f2y.id])
    }

    @Test("resolveReorderZone flips adjacent single-card no-op edges and respects center drag direction")
    func resolveReorderZoneAdjacentSwapAndCenterDirection() {
        let cardRect = CGRect(x: 100, y: 200, width: 200, height: 160)

        // Dragging card 0 onto the leading rim of adjacent card 1 must flip from .before to .after so they swap
        let adjacentForward = CustomAssetOrderEngine.resolveReorderZone(
            point: CGPoint(x: 110, y: 280),
            rect: cardRect,
            axis: .masonry,
            sourceIndex: 0,
            targetIndex: 1,
            isSingleDrag: true
        )
        #expect(adjacentForward == .after)

        // Dragging card 2 onto the trailing rim of adjacent card 1 must flip from .after to .before so they swap
        let adjacentBackward = CustomAssetOrderEngine.resolveReorderZone(
            point: CGPoint(x: 290, y: 280),
            rect: cardRect,
            axis: .horizontal,
            sourceIndex: 2,
            targetIndex: 1,
            isSingleDrag: true
        )
        #expect(adjacentBackward == .before)

        // Non-adjacent center drop follows drag direction
        let centerForward = CustomAssetOrderEngine.resolveReorderZone(
            point: CGPoint(x: 200, y: 280),
            rect: cardRect,
            axis: .masonry,
            sourceIndex: 0,
            targetIndex: 4,
            isSingleDrag: true
        )
        #expect(centerForward == .after)

        let centerBackward = CustomAssetOrderEngine.resolveReorderZone(
            point: CGPoint(x: 200, y: 280),
            rect: cardRect,
            axis: .horizontal,
            sourceIndex: 4,
            targetIndex: 1,
            isSingleDrag: true
        )
        #expect(centerBackward == .before)
    }

    @Test("computeReorderedIDs preserves multi-select relative order and flips contiguous adjacent no-op drops")
    func multiSelectRelativeOrderAndBoundaryFlip() {
        let ids = (0..<5).map { _ in UUID() }

        // Drag [ids[3], ids[1]] (passed out-of-order) after ids[4] -> preserves visual order [ids[1], ids[3]]
        let multi = CustomAssetOrderEngine.computeReorderedIDs(
            currentOrderedIDs: ids,
            draggedIDs: [ids[3], ids[1]],
            targetAssetID: ids[4],
            zone: .after
        )
        #expect(multi.changed)
        #expect(multi.order == [ids[0], ids[2], ids[4], ids[1], ids[3]])

        // Contiguous [ids[0], ids[1]] dragged onto leading rim of ids[2]:
        // 1. Preview zone flips to .after so indicator and commit match 1:1
        let previewZone = CustomAssetOrderEngine.resolveReorderZone(
            point: CGPoint(x: 108, y: 280),
            rect: CGRect(x: 100, y: 200, width: 200, height: 160),
            axis: .horizontal,
            sourceIndex: 0,
            targetIndex: 2,
            isSingleDrag: false,
            sourceIndices: [0, 1]
        )
        #expect(previewZone == .after)

        let contiguousCommitted = CustomAssetOrderEngine.computeReorderedIDs(
            currentOrderedIDs: ids,
            draggedIDs: [ids[0], ids[1]],
            targetAssetID: ids[2],
            zone: previewZone
        )
        #expect(contiguousCommitted.changed)
        #expect(contiguousCommitted.order == [ids[2], ids[0], ids[1], ids[3], ids[4]])

        // 2. Direct commit with .before does NOT secretly flip behind the preview's back
        let rawBeforeNoOp = CustomAssetOrderEngine.computeReorderedIDs(
            currentOrderedIDs: ids,
            draggedIDs: [ids[0], ids[1]],
            targetAssetID: ids[2],
            zone: .before
        )
        #expect(!rawBeforeNoOp.changed)
        #expect(rawBeforeNoOp.order == ids)

        // Dropping onto one of the dragged IDs is a safe no-op
        let selfDrop = CustomAssetOrderEngine.computeReorderedIDs(
            currentOrderedIDs: ids,
            draggedIDs: [ids[1]],
            targetAssetID: ids[1],
            zone: .after
        )
        #expect(!selfDrop.changed)
        #expect(selfDrop.order == ids)
    }

    @Test("Edge auto-scroll ramps smoothly in top/bottom hot zones and stays zero in the center")
    func edgeAutoScrollMathContract() {
        let topBoundary: CGFloat = 64
        let bottomBoundary: CGFloat = 800

        // Center viewport -> 0 scroll
        #expect(CustomAssetOrderEngine.computeEdgeAutoScrollDelta(
            pointerY: 420,
            topBoundary: topBoundary,
            bottomBoundary: bottomBoundary
        ) == 0)

        // Near top edge -> negative scroll, faster closer to edge
        let topOuter = CustomAssetOrderEngine.computeEdgeAutoScrollDelta(
            pointerY: topBoundary + 45,
            topBoundary: topBoundary,
            bottomBoundary: bottomBoundary
        )
        let topInner = CustomAssetOrderEngine.computeEdgeAutoScrollDelta(
            pointerY: topBoundary + 2,
            topBoundary: topBoundary,
            bottomBoundary: bottomBoundary
        )
        #expect(topOuter < 0)
        #expect(topInner < topOuter)

        // Header band slightly above topBoundary still scrolls upward smoothly
        let headerBand = CustomAssetOrderEngine.computeEdgeAutoScrollDelta(
            pointerY: topBoundary - 24,
            topBoundary: topBoundary,
            bottomBoundary: bottomBoundary
        )
        #expect(headerBand <= topInner)

        // Near bottom edge -> positive scroll, faster closer to bottom
        let bottomOuter = CustomAssetOrderEngine.computeEdgeAutoScrollDelta(
            pointerY: bottomBoundary - 45,
            topBoundary: topBoundary,
            bottomBoundary: bottomBoundary
        )
        let bottomInner = CustomAssetOrderEngine.computeEdgeAutoScrollDelta(
            pointerY: bottomBoundary - 2,
            topBoundary: topBoundary,
            bottomBoundary: bottomBoundary
        )
        #expect(bottomOuter > 0)
        #expect(bottomInner > bottomOuter)
    }

    @Test("Visual compare & gallery drag-reorder UI sources honor macOS native contracts and valid SF Symbols")
    func macOSVisualCompareAndDragReorderContracts() throws {
        // Verify every SF Symbol used in the new visual compare & reorder controls exists on macOS
        for symbol in ["arrow.left", "arrow.left.arrow.right", "arrow.left.and.right", "chevron.down", "checkmark", "arrow.up.arrow.down"] {
            #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil)
        }

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let visualCompareSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/CharkleApp/Views/QuickLookVisualVersionCompareView.swift"),
            encoding: .utf8
        )
        #expect(visualCompareSource.contains(".menuIndicator(.hidden)"))
        #expect(visualCompareSource.contains(".fixedSize()"))
        #expect(visualCompareSource.contains("CharkleAlphaBackdropView"))
        #expect(visualCompareSource.contains("NSCursor.resizeLeftRight"))
        #expect(visualCompareSource.contains("title: \"并排\""))
        #expect(visualCompareSource.contains("title: \"卷帘\""))
        #expect(visualCompareSource.contains(".task(id: resolvedPairTaskID)"))
        #expect(visualCompareSource.contains(".onChange(of: siblings.map(\\.id))"))
        #expect(visualCompareSource.contains("curtainVersionPlane("))
        #expect(visualCompareSource.contains(".mask(alignment: .trailing)"))

        let filmstripSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/CharkleApp/Views/GalleryFilmstripView.swift"),
            encoding: .utf8
        )
        #expect(filmstripSource.contains("struct FilmstripDragSession"))
        #expect(filmstripSource.contains("resolveLiveIDs("))
        #expect(!filmstripSource.contains("@State private var activeDraggedIDs"))

        let libraryStoreSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/CharkleApp/Stores/LibraryStore.swift"),
            encoding: .utf8
        )
        #expect(libraryStoreSource.contains("savedSortByBeforeRecent"))

        let quickLookSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/CharkleApp/Views/QuickLookOverlayView.swift"),
            encoding: .utf8
        )
        #expect(quickLookSource.contains("QuickLookVisualVersionCompareView"))
        #expect(quickLookSource.contains("consumeVisualDiffRequestIfNeeded"))
        #expect(quickLookSource.contains("if isVisualComparing"))

        let masonrySource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/CharkleCanvas/VirtualizedMasonryView.swift"),
            encoding: .utf8
        )
        #expect(masonrySource.contains("CharkleDragIdentifiers.internalPasteboardType"))
        #expect(masonrySource.contains("CustomAssetOrderEngine.computeEdgeAutoScrollDelta"))
        #expect(masonrySource.contains("RunLoop.main.add(timer, forMode: .common)"))
        #expect(masonrySource.contains("clearDragReorderState()"))
    }

    @Test("iOS non-document version stacks compare side by side or by curtain, routed before the video branch")
    func iosVisualVersionCompareContract() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        func read(_ path: String) throws -> String {
            try String(contentsOf: repoRoot.appendingPathComponent(path), encoding: .utf8)
        }
        let compare = try read("ios/CharkleMobile/Views/MobileVisualVersionCompareView.swift")
        let detail = try read("ios/CharkleMobile/Views/AssetDetailView.swift")
        let project = try read("ios/CharkleMobile.xcodeproj/project.pbxproj")

        #expect(compare.contains("case .sideBySide: \"并排\""))
        #expect(compare.contains("case .curtain: \"卷帘\""))
        #expect(compare.contains("@State private var mode: CompareMode = .sideBySide"))
        #expect(compare.contains(".compositingGroup()"))
        #expect(compare.contains(".mask(alignment: .leading)"))
        #expect(compare.contains(".mask(alignment: .trailing)"))
        #expect(compare.contains("MobileAlphaBackdropView()"))
        #expect(compare.contains("asset.mediaKind != .document && asset.mediaKind != .audio && siblingCount >= 2"))
        #expect(compare.contains("&& (asset.mediaKind == .image || asset.mediaKind == .designFile)"))
        #expect(compare.contains("horizontalSizeClass != .regular && geo.size.height > geo.size.width"))
        #expect(compare.contains("guard nextIDs.count >= 2 else {"))
        #expect(project.contains("/* MobileVisualVersionCompareView.swift in Sources */"))

        // Compare is the first stage branch, ahead of the video player that used to capture video stacks.
        let stage = try #require(detail.range(of: "private func stageBody(displayImage: UIImage?)"))
        let stageText = detail[stage.upperBound...]
        let compareBranch = try #require(stageText.range(of: "if isActivePage, let pair = visualComparePair"))
        let videoBranch = try #require(stageText.range(of: "} else if asset.mediaKind == .video {"))
        #expect(compareBranch.lowerBound < videoBranch.lowerBound)
        #expect(stageText.contains("} else if asset.mediaKind == .document {"))
        #expect(!detail.contains("documentMode == .diff && store.stackMembers(for: asset).count >= 2"))

        // Esc leaves compare before closing the detail; paging is locked while comparing.
        #expect(detail.contains("} else if isVisualComparing {\n                    visualComparePair = nil"))
        #expect(detail.contains("if orderedAssets.count > 1 && !isVisualComparing {"))
        #expect(detail.contains(".id(pair.launchID)"))
        #expect(detail.contains(".scrollDisabled(isPagingLocked)"))
        #expect(detail.contains("MobileVisualVersionCompareView.supportsVisualCompare(currentAsset, siblingCount: siblings.count)"))
    }
}
