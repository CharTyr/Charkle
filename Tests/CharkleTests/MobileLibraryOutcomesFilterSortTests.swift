import Foundation
import Testing
@testable import CharkleCore

@Suite("iOS library: real outcomes, video filter folding and custom drag order")
struct MobileLibraryOutcomesFilterSortTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func readSource(_ relativePath: String) throws -> String {
        try String(contentsOf: Self.repoRoot.appending(path: relativePath), encoding: .utf8)
    }

    // MARK: - Core behavior the iOS store relies on

    @Test("A 视频 filter keeps a stack's video-bookmark version instead of its image primary")
    func videoFilterKeepsVideoBookmarkVersion() {
        let groupID = UUID()
        let imagePrimary = AssetRecord(
            title: "Poster", fileName: "poster.png", mediaKind: .image, mimeType: "image/png",
            richMetadata: AssetRichMetadata(versionStack: AssetVersionStackMetadata(
                groupID: groupID, versionNumber: 1, isPinnedPrimary: true
            ))
        )
        let videoBookmark = AssetRecord(
            title: "Trailer", fileName: "trailer.webloc", mediaKind: .webBookmark,
            richMetadata: AssetRichMetadata(
                webPage: WebPageRichMetadata(hasVideo: true, canonicalURL: "https://example.com/trailer"),
                versionStack: AssetVersionStackMetadata(groupID: groupID, versionNumber: 2)
            )
        )
        #expect(videoBookmark.matchesMediaKindFilter([MediaKind.video]))
        #expect(!imagePrimary.matchesMediaKindFilter([MediaKind.video]))

        // The database returns only the video version; the cached global primary is the image.
        let videoOnly = AssetRecord.foldVersionStacks(
            [videoBookmark],
            criteria: FilterCriteria(kinds: [.video]),
            cachedPrimaryByGroupID: [groupID: imagePrimary]
        )
        #expect(videoOnly.map { $0.id } == [videoBookmark.id])

        // Without a kind filter the pinned image primary represents the stack again.
        let unfiltered = AssetRecord.foldVersionStacks(
            [videoBookmark],
            criteria: FilterCriteria(),
            cachedPrimaryByGroupID: [groupID: imagePrimary]
        )
        #expect(unfiltered.map { $0.id } == [imagePrimary.id])
    }

    @Test("Reordering inside a filtered view keeps everything outside it in place")
    func filteredReorderPreservesOutsideOrder() {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let assets = (0..<6).map { idx in
            AssetRecord(
                title: "A\(idx)", fileName: "a\(idx).png", mediaKind: .image,
                createdAt: base.addingTimeInterval(Double(idx) * 60)
            )
        }
        // Newest first: A5 A4 A3 A2 A1 A0. The folder view shows A4 and A1 only.
        let newestFirst = CustomAssetOrderEngine.sortByBuiltInOrder(assets, sortBy: .newest)
        let visible = [assets[4], assets[1]]
        let baseline = CustomAssetOrderEngine.buildFullBaselineOrder(
            visibleAssets: visible,
            allNonTrashedAssets: assets,
            previousSortBy: .newest,
            previousCustomOrder: []
        )
        #expect(baseline == newestFirst.map(\.id))

        let result = CustomAssetOrderEngine.computeReorderedIDs(
            currentOrderedIDs: baseline,
            draggedIDs: [assets[1].id],
            targetAssetID: assets[4].id,
            zone: .before
        )
        #expect(result.changed)
        let outside = Set([assets[5].id, assets[3].id, assets[2].id, assets[0].id])
        #expect(result.order.filter(outside.contains) == baseline.filter(outside.contains))
        let reorderedVisible = CustomAssetOrderEngine.applyCustomOrder(visible, customOrder: result.order)
        #expect(reorderedVisible.map(\.id) == [assets[1].id, assets[4].id])

        // A new import (not in the saved order) stays on top.
        let fresh = AssetRecord(title: "New", fileName: "new.png", mediaKind: .image, createdAt: base.addingTimeInterval(9_999))
        let withFresh = CustomAssetOrderEngine.applyCustomOrder([assets[4], fresh, assets[1]], customOrder: result.order)
        #expect(withFresh.first?.id == fresh.id)
    }

    // MARK: - iOS source contracts

    @Test("Store writes report real outcomes and views finish only after success")
    func outcomesAreReportedAndHonored() throws {
        let store = try readSource("ios/CharkleMobile/Stores/MobileAppStore.swift")
        let gallery = try readSource("ios/CharkleMobile/Views/MasonryGalleryView.swift")
        let documents = try readSource("ios/CharkleMobile/Views/MobileDocumentReaderAndDiffView.swift")
        let detail = try readSource("ios/CharkleMobile/Views/AssetDetailView.swift")
        let inbox = try readSource("ios/CharkleMobile/Views/InboxTriageView.swift")
        let versions = try readSource("ios/CharkleMobile/Views/MobileVersionStackViews.swift")
        let moodboard = try readSource("ios/CharkleMobile/Views/MoodboardStudioView.swift")

        #expect(store.contains("struct AssetPatchOutcome"))
        #expect(store.contains("showToast(\"没有可操作的素材\", tone: .warning)"))
        #expect(store.contains("showToast(\"素材已不存在，可能已在其他设备上删除\", tone: .warning)"))
        #expect(store.contains("message += \"（另有 \\(outcome.missingCount) 项已不存在）\""))
        #expect(store.contains("func addAssets(_ assetIDs: [UUID], toBoard boardID: UUID) async -> Bool"))
        #expect(store.contains("guard await saveBoardDocument(doc, quiet: true) != nil else {"))
        #expect(store.contains("private func performVersionStackMutation("))
        #expect(store.contains("func setPrimaryVersion(assetID: UUID, showSuccessToast: Bool = true) async -> Bool"))
        #expect(store.contains("func permanentlyDelete(ids: [UUID]) async -> Bool"))
        #expect(store.contains("if case .folder(let current) = scope, removedSubtree.contains(current) {"))

        #expect(!documents.contains("try? await store.engine.manageVersionStack(.setPrimary"))
        #expect(documents.contains("但设为主版本失败"))

        // Batch actions keep the selection until the operation succeeded.
        #expect(gallery.contains("successMessage: { \"已将 \\($0.matchedRequestedCount) 项移入回收站\" }"))
        #expect(gallery.contains("let moved = outcome.matchedRequestedIDs"))
        #expect(gallery.contains("if added { onDone() }"))
        #expect(!gallery.contains("""
                        store.isMultiSelectMode = false
                        store.selectedAssetIDs.removeAll()
                        Task {
                            await store.patchAssets(
"""))
        #expect(detail.contains("if await store.permanentlyDelete(ids: [id]) {\n                        dismiss()"))
        #expect(detail.contains("if outcome != nil, loadedAssetID == targetID {"))
        #expect(inbox.contains("if joined {"))
        #expect(versions.contains("if created { onDone() }"))
        #expect(versions.contains("if saved && editingVersionID == id {"))
        #expect(moodboard.contains("guard await flushPendingSaveAsync() else {"))

        // One write at a time: repeated taps cannot submit the same action twice.
        #expect(detail.contains("guard !isSavingNotes else { return }"))
        #expect(detail.contains(".disabled(isSavingNotes)"))
        #expect(inbox.contains("guard !isFilingAsset else { return }"))
        #expect(inbox.contains(".disabled(isFilingAsset)"))
        #expect(gallery.contains("guard !isBatchWriteInFlight else { return }"))
        #expect(gallery.contains(".disabled(store.selectedAssetIDs.isEmpty || isBatchWriteInFlight)"))
    }

    @Test("Folding reuses Core rules and the inbox grid follows the filters")
    func foldingAndInboxFiltering() throws {
        let store = try readSource("ios/CharkleMobile/Stores/MobileAppStore.swift")
        let inbox = try readSource("ios/CharkleMobile/Views/InboxTriageView.swift")
        #expect(store.contains("resolvedFolded = AssetRecord.foldVersionStacks("))
        #expect(store.contains("var filteredInboxAssets: [AssetRecord]"))
        #expect(store.contains("!asset.matchesMediaKindFilter(filter.kinds)"))
        #expect(inbox.contains("assetsOverride: store.filteredInboxAssets,"))
        #expect(inbox.contains("store.inboxAssets"))
    }

    @Test("Custom order is local, persisted and reorderable without colliding with drops or menus")
    func customOrderAndReorderInteraction() throws {
        let store = try readSource("ios/CharkleMobile/Stores/MobileAppStore.swift")
        let order = try readSource("ios/CharkleMobile/Stores/MobileAppStore+CustomOrder.swift")
        let gallery = try readSource("ios/CharkleMobile/Views/MasonryGalleryView.swift")
        let compact = try readSource("ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift")
        let bridge = try readSource("ios/CharkleMobile/Views/MobileGalleryReorder.swift")
        let filterBar = try readSource("ios/CharkleMobile/Views/FilterBarView.swift")
        let project = try readSource("ios/CharkleMobile.xcodeproj/project.pbxproj")

        #expect(store.contains("\"com.charkle.mobile.customAssetOrder.v1\""))
        #expect(store.contains("\"com.charkle.mobile.gallerySortOrder.v1\""))
        #expect(order.contains("func reorderCustomAssets("))
        #expect(order.contains("CustomAssetOrderEngine.buildFullBaselineOrder("))
        #expect(order.contains("func restoreCustomSortState(order: [UUID], sortBy: CharkleCore.SortOrder) async"))
        #expect(order.contains("func removeFromCustomOrder(_ ids: Set<UUID>)"))
        #expect(order.contains("func replaceInCustomOrder(_ oldID: UUID, with newID: UUID)"))
        // A stack's new representative inherits the old one's slot (delete, trash, other devices).
        #expect(order.contains("func handOffCustomOrderSlots(from previous: [AssetRecord], to current: [AssetRecord])"))
        #expect(store.contains("handOffCustomOrderSlots(from: allActiveRepresentatives, to: globalFolded)"))
        #expect(store.contains("await reloadAll()\n        removeFromCustomOrder(Set(existingIDs))"))
        #expect(order.contains("showToast(\"已切换为自定义排序\", tone: .info, actionTitle: \"撤销\")"))
        for source in [gallery, filterBar] {
            #expect(!source.contains("store.criteria.sortBy = "))
        }
        #expect(gallery.contains("store.setSortOrder("))

        // Gesture: 0.16 s long press on the scroll view, edge auto-scroll, insertion marker, lifted card.
        #expect(bridge.contains("press.minimumPressDuration = 0.16"))
        #expect(bridge.contains("CustomAssetOrderEngine.computeEdgeAutoScrollDelta("))
        #expect(bridge.contains("RunLoop.main.add(timer, forMode: .common)"))
        #expect(bridge.contains(".frame(width: vertical ? 3 : length, height: vertical ? length : 3)"))
        #expect(gallery.contains("GalleryReorderBridge("))
        #expect(gallery.contains("reorderProxyCard(session: session"))
        // Drops, menus and pinch stay out of the way while reordering.
        #expect(gallery.contains("guard !urls.isEmpty, reorderSession == nil else { return false }"))
        #expect(gallery.contains("guard !urls.isEmpty, !isReorderMode else { return false }"))
        #expect(gallery.contains("if !isMorphing && !isReorderMode {"))
        #expect(gallery.contains("&& reorderSession == nil,"))
        #expect(gallery.contains("offersPointerReorderHandle: !isCompact && canReorderGallery"))
        #expect(compact.contains("compactExportDrag(enabled: !isReorderMode)"))
        #expect(compact.contains("CompactCellFramesKey"))
        #expect(project.contains("/* MobileGalleryReorder.swift in Sources */"))
        #expect(project.contains("/* MobileAppStore+CustomOrder.swift in Sources */"))
    }
}
