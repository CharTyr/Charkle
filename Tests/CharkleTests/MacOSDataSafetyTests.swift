import AppKit
import CharkleApp
import CharkleCanvas
@testable import CharkleCore
import Foundation
import Testing

@Suite("macOS Data Safety (R1 / R2 / R4)")
struct MacOSDataSafetyTests {

    // MARK: - R4: Swift Core Guarded Permanent Delete & C5 Toast Formatting

    @Test("R4: permanentlyDeleteTrashedAssets skips active assets, preserves files, and writes no deletion tombstones")
    func activeAssetIsSkippedOnPermanentDelete() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = try LiveCharkleEngine.make(appSupportDirectory: dir, startAutoSync: false)
        let png = try BackendFixture.artwork("#2A60E0")
        let active = try #require(
            try await engine.ingest(
                [.imageData(png, suggestedName: "active-guard.png", sourceURL: nil)],
                targetFolderID: nil,
                targetBoardID: nil
            ).first
        )

        let originalURLBefore = try #require(engine.cachedOriginalURL(for: active))
        let thumbURLBefore = try #require(engine.cachedThumbnailURL(for: active.id, tier: .grid520))
        #expect(FileManager.default.fileExists(atPath: originalURLBefore.path))
        #expect(FileManager.default.fileExists(atPath: thumbURLBefore.path))

        let result = try await engine.permanentlyDeleteTrashedAssets(ids: [active.id])
        #expect(result == PermanentDeleteResult(deletedIDs: [], skippedNonTrashedIDs: [active.id], missingIDs: []))
        #expect(result.deletedCount == 0)
        #expect(result.skippedNonTrashedCount == 1)
        #expect(result.missingCount == 0)
        #expect(result.skippedCount == 1)

        // Record and disk artifacts remain untouched
        let reloaded = try await engine.fetchAsset(id: active.id)
        #expect(reloaded != nil)
        #expect(reloaded?.isTrashed == false)
        #expect(FileManager.default.fileExists(atPath: originalURLBefore.path))
        #expect(FileManager.default.fileExists(atPath: thumbURLBefore.path))

        // No deletion suppression fingerprint written for skipped active asset
        let deletedFP: DeletedAssetFingerprint? = try await engine.database.state("deleted.content." + active.contentHash)
        #expect(deletedFP == nil)
    }

    @Test("R4: mixed permanent delete batch deletes only trashed assets, deduplicates IDs, and reports missing IDs")
    func mixedBatchDeletesOnlyTrashedAndPreservesActiveFiles() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = try LiveCharkleEngine.make(appSupportDirectory: dir, startAutoSync: false)
        let trashedPNG = try BackendFixture.artwork("#D93B30")
        let activePNG = try BackendFixture.artwork("#249A4B")

        let trashed = try #require(
            try await engine.ingest(
                [.imageData(trashedPNG, suggestedName: "trashed.png", sourceURL: nil)],
                targetFolderID: nil,
                targetBoardID: nil
            ).first
        )
        let active = try #require(
            try await engine.ingest(
                [.imageData(activePNG, suggestedName: "active.png", sourceURL: nil)],
                targetFolderID: nil,
                targetBoardID: nil
            ).first
        )
        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [trashed.id], isTrashed: true))

        let trashedFile = try #require(engine.cachedOriginalURL(for: trashed))
        let activeFile = try #require(engine.cachedOriginalURL(for: active))
        let missingID = UUID()

        let result = try await engine.permanentlyDeleteTrashedAssets(
            ids: [trashed.id, active.id, missingID, trashed.id]
        )
        #expect(result.deletedIDs == [trashed.id])
        #expect(result.skippedNonTrashedIDs == [active.id])
        #expect(result.missingIDs == [missingID])
        #expect(result.deletedCount == 1)
        #expect(result.skippedCount == 2)

        #expect(try await engine.fetchAsset(id: trashed.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: trashedFile.path))

        #expect(try await engine.fetchAsset(id: active.id) != nil)
        #expect(FileManager.default.fileExists(atPath: activeFile.path))
    }

    @Test("R4: legacy permanentlyDeleteAssets(ids:) delegates to the trash guard")
    func legacyPermanentlyDeleteAssetsEnforcesTrashGuard() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = try LiveCharkleEngine.make(appSupportDirectory: dir, startAutoSync: false)
        let active = try #require(
            try await engine.ingest(
                [.imageData(try BackendFixture.artwork("#C98212"), suggestedName: "legacy-guard.png", sourceURL: nil)],
                targetFolderID: nil,
                targetBoardID: nil
            ).first
        )

        try await engine.permanentlyDeleteAssets(ids: [active.id])
        #expect(try await engine.fetchAsset(id: active.id) != nil)
    }

    @Test("R4: deduplication .permanentlyDelete exemption still removes untrashed duplicate copies and merges metadata")
    func deduplicationPermanentlyDeleteRemovesUntrashedDuplicates() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = try LiveCharkleEngine.make(appSupportDirectory: dir, startAutoSync: false)
        let png1 = try BackendFixture.artwork("#3D6A99")
        let png2 = try BackendFixture.artwork("#3E6B9A")

        let first = try #require(
            try await engine.ingest(
                [.imageData(png1, suggestedName: "dup-a.png", sourceURL: nil)],
                targetFolderID: nil,
                targetBoardID: nil
            ).first
        )
        let second = try #require(
            try await engine.ingest(
                [.imageData(png2, suggestedName: "dup-b.png", sourceURL: nil)],
                targetFolderID: nil,
                targetBoardID: nil
            ).first
        )
        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [second.id], addTags: ["dedup-merged"]))

        let plan = DeduplicationResolutionPlan(
            keepAssetID: first.id,
            removeAssetIDs: [second.id]
        )
        let report = try await engine.resolveDuplicateGroups(
            [plan],
            disposal: .permanentlyDelete,
            mergeMetadata: true
        )
        #expect(report.resolvedGroupCount == 1)
        #expect(report.removedAssetCount == 1)
        #expect(try await engine.fetchAsset(id: second.id) == nil)
        let survivor = try #require(try await engine.fetchAsset(id: first.id))
        #expect(survivor.tags.contains("dedup-merged"))
    }

    @Test("R4: PlaceholderCharkleEngine enforces identical trash guard semantics")
    func placeholderEngineEnforcesTrashGuard() async throws {
        let engine = PlaceholderCharkleEngine()
        let active = try #require(
            try await engine.ingest([.textSnippet(title: "A", text: "active", sourceURL: nil)], targetFolderID: nil, targetBoardID: nil).first
        )
        let trashed = try #require(
            try await engine.ingest([.textSnippet(title: "T", text: "trashed", sourceURL: nil)], targetFolderID: nil, targetBoardID: nil).first
        )
        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [trashed.id], isTrashed: true))
        let missing = UUID()

        let result = try await engine.permanentlyDeleteTrashedAssets(ids: [active.id, trashed.id, missing])
        #expect(result.deletedIDs == [trashed.id])
        #expect(result.skippedNonTrashedIDs == [active.id])
        #expect(result.missingIDs == [missing])
        #expect(try await engine.fetchAsset(id: active.id) != nil)
        #expect(try await engine.fetchAsset(id: trashed.id) == nil)

        try await engine.permanentlyDeleteAssets(ids: [active.id])
        #expect(try await engine.fetchAsset(id: active.id) != nil)
    }

    @Test("R4 & C5: LibraryStore evicts only actually deleted IDs and formats C5 toast copy accurately")
    @MainActor
    func libraryStoreGuardAndC5Toasts() async throws {
        let engine = PlaceholderCharkleEngine()
        let active = try #require(
            try await engine.ingest([.textSnippet(title: "Active", text: "active", sourceURL: nil)], targetFolderID: nil, targetBoardID: nil).first
        )
        let trashed = try #require(
            try await engine.ingest([.textSnippet(title: "Trashed", text: "trashed", sourceURL: nil)], targetFolderID: nil, targetBoardID: nil).first
        )
        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [trashed.id], isTrashed: true))
        let missingID = UUID()

        let coordinator = AppCoordinatorStore()
        let store = LibraryStore(engine: engine, coordinator: coordinator)
        await store.refreshAll()
        store.selectedAssetIDs = [active.id, trashed.id]

        let result = try #require(await store.permanentlyDeleteAssets([trashed.id, active.id, missingID]))
        #expect(result.deletedIDs == [trashed.id])
        #expect(result.skippedNonTrashedIDs == [active.id])
        #expect(result.missingIDs == [missingID])
        #expect(store.allAssetsByID[active.id] != nil)
        #expect(store.allAssetsByID[trashed.id] == nil)
        #expect(store.selectedAssetIDs == [active.id])

        // Verify all C5 toast variants (including missingIDs rolled into M)
        let allDeleted = LibraryStore.permanentDeleteToast(
            for: PermanentDeleteResult(deletedIDs: [UUID(), UUID()]),
            fallbackError: nil
        )
        #expect(allDeleted == PermanentDeleteToastPayload(
            message: "已彻底删除 2 项素材",
            iconName: "trash.slash",
            tone: .neutral
        ))

        let partialSkipped = LibraryStore.permanentDeleteToast(
            for: PermanentDeleteResult(deletedIDs: [UUID()], skippedNonTrashedIDs: [UUID()], missingIDs: [UUID()]),
            fallbackError: nil
        )
        #expect(partialSkipped == PermanentDeleteToastPayload(
            message: "已彻底删除 1 项素材，2 项已不在回收站，未删除",
            iconName: "exclamationmark.triangle",
            tone: .warning
        ))

        let partialMissingOnly = LibraryStore.permanentDeleteToast(
            for: PermanentDeleteResult(deletedIDs: [UUID()], missingIDs: [UUID()]),
            fallbackError: nil
        )
        #expect(partialMissingOnly == PermanentDeleteToastPayload(
            message: "已彻底删除 1 项素材，1 项已不在回收站，未删除",
            iconName: "exclamationmark.triangle",
            tone: .warning
        ))

        let allSkipped = LibraryStore.permanentDeleteToast(
            for: PermanentDeleteResult(skippedNonTrashedIDs: [UUID()]),
            fallbackError: nil
        )
        #expect(allSkipped == PermanentDeleteToastPayload(
            message: "所选素材已不在回收站，未删除",
            iconName: "exclamationmark.triangle",
            tone: .warning
        ))

        let allMissing = LibraryStore.permanentDeleteToast(
            for: PermanentDeleteResult(missingIDs: [UUID()]),
            fallbackError: nil
        )
        #expect(allMissing == PermanentDeleteToastPayload(
            message: "所选素材已不在回收站，未删除",
            iconName: "exclamationmark.triangle",
            tone: .warning
        ))

        let emptyInput = LibraryStore.permanentDeleteToast(
            for: PermanentDeleteResult(),
            fallbackError: nil
        )
        #expect(emptyInput == nil)

        let errorToast = LibraryStore.permanentDeleteToast(
            for: nil,
            fallbackError: "磁盘已满"
        )
        #expect(errorToast == PermanentDeleteToastPayload(
            message: "彻底删除失败：磁盘已满",
            iconName: "exclamationmark.triangle",
            tone: .warning
        ))
    }

    // MARK: - R1: Moodboard Save Failure Draft Retention, C1 Backoff, C2 Viewport Silence, C3/D2 Leave Guard

    @Test("R1: save failure retains latest in-memory draft and blocks reloadActiveBoardIfNeeded overwrite")
    @MainActor
    func moodboardSaveFailureRetainsDraftAndBlocksReload() async throws {
        let engine = FailingMoodboardTestEngine()
        let board = try await engine.seedBoard(title: "原始画板")
        let store = MoodboardStore(
            engine: engine,
            saveDebounceDuration: .milliseconds(15),
            retryBackoffSchedule: [.seconds(60)],
            isAppActiveForAutoRetry: { true },
            observeAppLifecycle: false
        )

        #expect(await store.openBoard(id: board.id) == true)
        await engine.setSaveBehavior(shouldFail: true, errorMessage: "磁盘只读")

        var edited = try #require(store.activeBoard)
        edited.title = "未落盘的新标题"
        edited.nodes.append(
            BoardNode(
                kind: .note(title: "灵感", text: "不能丢失", style: .warm, fontSize: 14),
                frame: BoardRect(x: 80, y: 80, width: 200, height: 140)
            )
        )
        store.commitMutation(edited)

        try await waitUntil {
            if case .failed = store.saveState { return true }
            return false
        }

        #expect(store.hasUnsavedChanges == true)
        #expect(store.showsPersistentUnsavedIndicator == true)
        #expect(store.saveFailureMessage == "磁盘只读")
        #expect(store.activeBoard?.title == "未落盘的新标题")
        #expect(store.activeBoard?.nodes.count == 1)

        // Simulate external sync / MCP refresh trying to reload stale board from DB
        await store.reloadActiveBoardIfNeeded(id: board.id)
        #expect(store.activeBoard?.title == "未落盘的新标题")
        #expect(store.activeBoard?.nodes.count == 1)
        #expect(store.hasUnsavedChanges == true)
    }

    @Test("R1: concurrent edit while save is in flight triggers a follow-up save with latest revision")
    @MainActor
    func moodboardConcurrentEditPersistsLatestRevision() async throws {
        let engine = FailingMoodboardTestEngine()
        let board = try await engine.seedBoard(title: "V0")
        let store = MoodboardStore(
            engine: engine,
            saveDebounceDuration: .milliseconds(10),
            retryBackoffSchedule: [.seconds(60)],
            isAppActiveForAutoRetry: { true },
            observeAppLifecycle: false
        )

        #expect(await store.openBoard(id: board.id) == true)
        await engine.pauseNextSave()

        var v1 = try #require(store.activeBoard)
        v1.title = "V1"
        store.commitMutation(v1)

        // Wait until V1 save enters engine.saveBoard
        try await waitUntil { await engine.isPausedInSave() }
        #expect(store.saveState == .saving)

        // Commit V2 while V1 save is still in flight
        var v2 = try #require(store.activeBoard)
        v2.title = "V2"
        store.commitMutation(v2)

        // Release V1 save; serialized loop must immediately save V2 too
        await engine.resumePausedSave()
        try await waitUntil { !store.hasUnsavedChanges && store.saveState == .saved }

        let persisted = try #require(try await engine.fetchBoard(id: board.id))
        #expect(persisted.title == "V2")
        #expect(await engine.getSaveCallCount() >= 2)
    }

    @Test("R1 & C1: backoff schedule 3s->6s->12s->30s capped, auto-retry, pause on inactive, immediate retry on foreground, manual retry")
    @MainActor
    func moodboardC1BackoffLifecycleAndManualRetry() async throws {
        // 1. Default C1 schedule check (capped at 30s indefinitely)
        let defaultStore = MoodboardStore(engine: PlaceholderCharkleEngine(), observeAppLifecycle: false)
        #expect(MoodboardStore.defaultRetryBackoffSchedule == [.seconds(3), .seconds(6), .seconds(12), .seconds(30)])
        #expect(defaultStore.retryDelay(forAttempt: 1) == .seconds(3))
        #expect(defaultStore.retryDelay(forAttempt: 2) == .seconds(6))
        #expect(defaultStore.retryDelay(forAttempt: 3) == .seconds(12))
        #expect(defaultStore.retryDelay(forAttempt: 4) == .seconds(30))
        #expect(defaultStore.retryDelay(forAttempt: 10) == .seconds(30))

        // 2. Live auto-retry recovery with short test schedule
        @MainActor final class ActiveStateBox { var isActive = true }
        let engine = FailingMoodboardTestEngine()
        let board = try await engine.seedBoard(title: "退避测试")
        let appActiveBox = ActiveStateBox()
        let store = MoodboardStore(
            engine: engine,
            saveDebounceDuration: .milliseconds(10),
            retryBackoffSchedule: [.milliseconds(25), .milliseconds(45), .milliseconds(60), .milliseconds(80)],
            isAppActiveForAutoRetry: { appActiveBox.isActive },
            observeAppLifecycle: false
        )
        #expect(await store.openBoard(id: board.id) == true)
        await engine.setSaveBehavior(shouldFail: true, errorMessage: "临时繁忙")

        var edit1 = try #require(store.activeBoard)
        edit1.title = "自动重试成功"
        store.commitMutation(edit1)

        try await waitUntil { await engine.getSaveCallCount() >= 2 }
        #expect(store.hasUnsavedChanges == true)

        await engine.setSaveBehavior(shouldFail: false)
        try await waitUntil { store.saveState == .saved && !store.hasUnsavedChanges }
        #expect(store.showsPersistentUnsavedIndicator == false)
        #expect((try await engine.fetchBoard(id: board.id))?.title == "自动重试成功")

        // 3. Pause on resign active / hide, then immediate retry once on return to foreground
        await engine.setSaveBehavior(shouldFail: true, errorMessage: "离线")
        var edit2 = try #require(store.activeBoard)
        edit2.title = "回到前台重试"
        store.commitMutation(edit2)
        try await waitUntil {
            if case .failed = store.saveState { return true }
            return false
        }

        appActiveBox.isActive = false
        store.handleApplicationDidPauseAutoRetry()
        if case .failed(_, _, let nextRetryAt) = store.saveState {
            #expect(nextRetryAt == nil)
        } else {
            Issue.record("Expected paused .failed state with nextRetryAt == nil")
        }
        let countWhilePaused = await engine.getSaveCallCount()
        try await Task.sleep(for: .milliseconds(140))
        #expect(await engine.getSaveCallCount() == countWhilePaused)

        // Return to foreground -> immediate retry succeeds
        await engine.setSaveBehavior(shouldFail: false)
        appActiveBox.isActive = true
        store.handleApplicationDidResumeAutoRetry()
        try await waitUntil { store.saveState == .saved && !store.hasUnsavedChanges }
        #expect((try await engine.fetchBoard(id: board.id))?.title == "回到前台重试")

        // 4. Manual retrySaveNow()
        await engine.setSaveBehavior(shouldFail: true, errorMessage: "手动重试前失败")
        var edit3 = try #require(store.activeBoard)
        edit3.title = "手动重试成功"
        store.commitMutation(edit3)
        try await waitUntil {
            if case .failed = store.saveState { return true }
            return false
        }
        await engine.setSaveBehavior(shouldFail: false)
        let manualOK = await store.retrySaveNow()
        #expect(manualOK == true)
        #expect(store.saveState == .saved)
        #expect(!store.hasUnsavedChanges)
        #expect((try await engine.fetchBoard(id: board.id))?.title == "手动重试成功")
    }

    @Test("R1 & C2: viewport-only save failure stays silent and never triggers unsaved state or blocks leaving")
    @MainActor
    func moodboardC2ViewportFailureIsSilent() async throws {
        let engine = FailingMoodboardTestEngine()
        let boardA = try await engine.seedBoard(title: "板 A")
        let boardB = try await engine.seedBoard(title: "板 B")
        let store = MoodboardStore(
            engine: engine,
            saveDebounceDuration: .milliseconds(10),
            retryBackoffSchedule: [.milliseconds(50)],
            isAppActiveForAutoRetry: { true },
            observeAppLifecycle: false
        )
        #expect(await store.openBoard(id: boardA.id) == true)

        await engine.setSaveBehavior(shouldFail: true, errorMessage: "写盘失败")
        store.persistViewportQuietly(center: BoardPoint(x: 320, y: 240), zoom: 1.75)

        #expect(store.hasUnsavedChanges == false)
        #expect(store.saveState == .saved)
        #expect(store.showsPersistentUnsavedIndicator == false)

        // Flushing and switching board must succeed without blocking even while saveBoard fails
        #expect(await store.flushPendingSave() == true)
        #expect(store.hasUnsavedChanges == false)
        #expect(store.saveState == .saved)
        #expect(await store.openBoard(id: boardB.id) == true)
        #expect(store.activeBoard?.id == boardB.id)
    }

    @Test("R1 & C3/D2: leaving dirty board flushes once, blocks on failure, and supports stay / retry / discard")
    @MainActor
    func moodboardC3AndD2LeaveGuardFlows() async throws {
        let engine = FailingMoodboardTestEngine()
        let boardA = try await engine.seedBoard(title: "灵感板 A")
        let boardB = try await engine.seedBoard(title: "灵感板 B")
        let coordinator = AppCoordinatorStore()
        let store = MoodboardStore(
            engine: engine,
            saveDebounceDuration: .seconds(10),
            retryBackoffSchedule: [.seconds(60)],
            isAppActiveForAutoRetry: { true },
            observeAppLifecycle: false
        )
        let leaveGuard = MoodboardLeaveGuard(coordinator: coordinator, moodboards: store)
        coordinator.moodboardLeaveGuard = leaveGuard

        #expect(await store.openBoard(id: boardA.id) == true)
        await engine.setSaveBehavior(shouldFail: true, errorMessage: "磁盘权限不足")

        var edited = try #require(store.activeBoard)
        edited.title = "未保存的修改"
        store.commitMutation(edited)

        // Direct store openBoard / createBlankBoard refuse switching when save fails
        #expect(await store.openBoard(id: boardB.id) == false)
        #expect(store.activeBoard?.id == boardA.id)
        #expect(store.activeBoard?.title == "未保存的修改")
        #expect(await store.createBlankBoard(title: "新板") == nil)
        #expect(store.activeBoard?.id == boardA.id)

        // 1. Trigger leave guard -> attempts save once, fails -> shows D2 prompt -> choose "留在此处"
        let countBeforeGuard = await engine.getSaveCallCount()
        var proceededCount = 0
        var stayedCount = 0
        leaveGuard.guardLeavingIfNeeded(
            onProceed: { proceededCount += 1 },
            onStay: { stayedCount += 1 }
        )
        try await waitUntil { coordinator.pendingMoodboardLeavePrompt != nil }
        #expect(await engine.getSaveCallCount() == countBeforeGuard + 1)
        #expect(coordinator.pendingMoodboardLeavePrompt?.boardTitle == "未保存的修改")
        #expect(coordinator.pendingMoodboardLeavePrompt?.errorMessage == "磁盘权限不足")
        #expect(coordinator.isModalOverlayPresented == true)

        leaveGuard.stayOnBoardFromPrompt()
        #expect(coordinator.pendingMoodboardLeavePrompt == nil)
        #expect(stayedCount == 1)
        #expect(proceededCount == 0)
        #expect(store.activeBoard?.title == "未保存的修改")
        #expect(store.hasUnsavedChanges == true)

        // 2. Trigger again -> fix storage -> choose "重试保存" -> succeeds & proceeds
        leaveGuard.guardLeavingIfNeeded(
            onProceed: { proceededCount += 1 },
            onStay: { stayedCount += 1 }
        )
        try await waitUntil { coordinator.pendingMoodboardLeavePrompt != nil }

        await engine.setSaveBehavior(shouldFail: false)
        leaveGuard.retrySaveFromPrompt()
        try await waitUntil { proceededCount == 1 }
        #expect(coordinator.pendingMoodboardLeavePrompt == nil)
        #expect(store.hasUnsavedChanges == false)
        #expect((try await engine.fetchBoard(id: boardA.id))?.title == "未保存的修改")

        // 3. Edit again while failing -> trigger leave guard -> choose "放弃修改" -> clears dirty & switches board
        await engine.setSaveBehavior(shouldFail: true, errorMessage: "再次失败")
        var edited2 = try #require(store.activeBoard)
        edited2.title = "准备放弃的修改"
        store.commitMutation(edited2)

        leaveGuard.guardLeavingIfNeeded(
            onProceed: { proceededCount += 1 },
            onStay: { stayedCount += 1 }
        )
        try await waitUntil { coordinator.pendingMoodboardLeavePrompt != nil }

        leaveGuard.discardChangesFromPrompt()
        #expect(coordinator.pendingMoodboardLeavePrompt == nil)
        #expect(proceededCount == 2)
        #expect(store.hasUnsavedChanges == false)
        #expect(await store.openBoard(id: boardB.id) == true)
        #expect(store.activeBoard?.id == boardB.id)
    }

    @Test("R1: MainWindowCloseGuardDelegate forwards unrelated NSWindowDelegate callbacks and supports bypass")
    @MainActor
    func windowCloseGuardDelegateChaining() {
        final class RecordingDelegate: NSObject, NSWindowDelegate {
            var didResizeCount = 0
            var shouldCloseCount = 0
            func windowDidResize(_ notification: Notification) { didResizeCount += 1 }
            func windowShouldClose(_ sender: NSWindow) -> Bool {
                shouldCloseCount += 1
                return true
            }
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        let original = RecordingDelegate()
        let proxy = MainWindowCloseGuardDelegate(originalDelegate: original)
        var interceptCount = 0
        proxy.onAttemptClose = { _, _ in
            interceptCount += 1
            return true
        }

        #expect(proxy.responds(to: #selector(NSWindowDelegate.windowDidResize(_:))))
        #expect((proxy.forwardingTarget(for: #selector(NSWindowDelegate.windowDidResize(_:))) as AnyObject?) === original)
        #expect(proxy.windowShouldClose(window) == false)
        #expect(interceptCount == 1)
        #expect(original.shouldCloseCount == 0)

        proxy.allowNextCloseWithoutPrompt = true
        #expect(proxy.windowShouldClose(window) == true)
        #expect(original.shouldCloseCount == 1)
        #expect(proxy.allowNextCloseWithoutPrompt == false)
    }

    // MARK: - R2: Blocking Recovery State, Zero-Write Isolation & In-Place Retry Rebuild

    @Test("R2: CharkleRuntime enters blocking .recovery with zero-write isolation and rebuilds cleanly on retryOpenLibrary()")
    @MainActor
    func runtimeRecoveryAndRetryRebuild() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }

        final class SwitchableFactory: @unchecked Sendable {
            private let lock = NSLock()
            private var shouldFail = true
            let directory: URL

            init(directory: URL) {
                self.directory = directory
            }

            func allowSuccess() {
                lock.withLock { shouldFail = false }
            }

            func makeEngine() throws -> any CharkleEngineProtocol {
                let fail = lock.withLock { shouldFail }
                if fail {
                    throw LibraryDatabaseError("file is not a database")
                }
                return try LiveCharkleEngine.make(appSupportDirectory: directory, startAutoSync: false)
            }
        }

        let factory = SwitchableFactory(directory: dir)
        let runtime = CharkleRuntime(libraryDirectory: dir, useIsolatedTestServices: true) {
            try factory.makeEngine()
        }

        #expect(runtime.isReady == false)
        #expect(runtime.activeSession == nil)
        let failure = try #require(runtime.recoveryFailure)
        #expect(failure.libraryDirectory == dir)
        #expect(failure.databaseFileURL == CharkleEngineFactory.databaseFileURL(in: dir))
        #expect(failure.rawErrorMessage.contains("not a database"))
        #expect(failure.summary.contains("损坏"))

        // Zero-write isolation: starting services or retrying while still broken stays in .recovery
        runtime.startAppKitServicesIfNeeded()
        #expect(runtime.isReady == false)
        #expect(runtime.activeSession == nil)
        #expect(await runtime.retryOpenLibrary() == false)
        #expect(runtime.isReady == false)
        #expect(runtime.activeSession == nil)

        // Fix underlying library -> retryOpenLibrary rebuilds live session and enters .ready
        factory.allowSuccess()
        let recovered = await runtime.retryOpenLibrary()
        #expect(recovered == true)
        #expect(runtime.isReady == true)
        #expect(runtime.recoveryFailure == nil)
        let session = try #require(runtime.activeSession)

        // Verify newly constructed session operates against real SQLite engine
        let png = try BackendFixture.artwork("#2A60E0")
        let created = await session.library.ingest([.imageData(png, suggestedName: "recovered.png", sourceURL: nil)], targetFolderID: nil)
        #expect(created.count == 1)
    }

    @Test("R2: corrupt and read-only library directories fail CharkleEngineFactory.makeDefault and classify clearly")
    func corruptAndReadOnlyLibraryStartupFailureClassification() throws {
        // 1. Corrupt Library.sqlite3
        let corruptDir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: corruptDir) }
        let corruptDB = CharkleEngineFactory.databaseFileURL(in: corruptDir)
        try Data("NOT-A-VALID-SQLITE-HEADER-BYTES".utf8).write(to: corruptDB, options: .atomic)

        var corruptError: (any Error)?
        do {
            _ = try CharkleEngineFactory.makeDefault(appSupportDirectory: corruptDir)
        } catch {
            corruptError = error
        }
        let caughtCorrupt = try #require(corruptError)
        let corruptFailure = LibraryStartupFailure.from(error: caughtCorrupt, libraryDirectory: corruptDir)
        #expect(corruptFailure.summary.contains("损坏"))
        #expect(!corruptFailure.rawErrorMessage.isEmpty)

        // 2. Read-only directory
        let readOnlyDir = try BackendFixture.directory()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path)
            try? FileManager.default.removeItem(at: readOnlyDir)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)

        var roError: (any Error)?
        do {
            _ = try CharkleEngineFactory.makeDefault(appSupportDirectory: readOnlyDir)
        } catch {
            roError = error
        }
        let caughtRO = try #require(roError)
        let roFailure = LibraryStartupFailure.from(error: caughtRO, libraryDirectory: readOnlyDir)
        #expect(roFailure.summary.contains("权限") || roFailure.summary.contains("只读"))

        // 3. Newer schema version classification
        let schemaFailure = LibraryStartupFailure.from(
            error: LibraryDatabaseError("Library schema 99 requires a newer version of Charkle."),
            libraryDirectory: corruptDir
        )
        #expect(schemaFailure.summary.contains("更新版本"))
    }
}

// MARK: - Test Helpers

@MainActor
private func waitUntil(
    timeout: Duration = .seconds(3),
    condition: @MainActor () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Timed out waiting for test condition")
}

/// Controllable fake engine wrapping `PlaceholderCharkleEngine` to inject deterministic `saveBoard`
/// failures, pauses, and call-count observations for R1 tests.
private actor FailingMoodboardTestEngine: CharkleEngineProtocol {
    private let backing = PlaceholderCharkleEngine()
    private var shouldFailSave = false
    private var saveErrorMessage = "Simulated saveBoard error"
    private var saveCallCount = 0
    private var shouldPauseNextSave = false
    private var pausedContinuation: CheckedContinuation<Void, Never>?

    func seedBoard(title: String) async throws -> MoodboardDocument {
        let doc = MoodboardDocument(title: title, subtitle: "", mode: .freeform)
        return try await backing.saveBoard(doc)
    }

    func setSaveBehavior(shouldFail: Bool, errorMessage: String = "Simulated saveBoard error") {
        self.shouldFailSave = shouldFail
        self.saveErrorMessage = errorMessage
    }

    func getSaveCallCount() -> Int {
        saveCallCount
    }

    func pauseNextSave() {
        shouldPauseNextSave = true
    }

    func isPausedInSave() -> Bool {
        pausedContinuation != nil
    }

    func resumePausedSave() {
        let cont = pausedContinuation
        pausedContinuation = nil
        cont?.resume()
    }

    func saveBoard(_ document: MoodboardDocument) async throws -> MoodboardDocument {
        saveCallCount += 1
        if shouldPauseNextSave {
            shouldPauseNextSave = false
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                pausedContinuation = cont
            }
        }
        if shouldFailSave {
            throw LibraryDatabaseError(saveErrorMessage)
        }
        return try await backing.saveBoard(document)
    }

    // MARK: - Forwarding to PlaceholderCharkleEngine

    func fetchAssets(matching criteria: FilterCriteria) async throws -> [AssetRecord] { try await backing.fetchAssets(matching: criteria) }
    func fetchRecentAssets(limit: Int) async throws -> [AssetRecord] { try await backing.fetchRecentAssets(limit: limit) }
    func fetchAsset(id: UUID) async throws -> AssetRecord? { try await backing.fetchAsset(id: id) }
    func fetchFolders() async throws -> [FolderRecord] { try await backing.fetchFolders() }
    func fetchTagCounts() async throws -> [TagCount] { try await backing.fetchTagCounts() }
    func inboxCount() async throws -> Int { try await backing.inboxCount() }
    func createFolder(name: String, parentID: UUID?) async throws -> FolderRecord { try await backing.createFolder(name: name, parentID: parentID) }
    func renameFolder(id: UUID, newName: String) async throws -> FolderRecord { try await backing.renameFolder(id: id, newName: newName) }
    func deleteFolder(id: UUID) async throws { try await backing.deleteFolder(id: id) }
    func moveFolder(id: UUID, newParentID: UUID?, insertAtIndex: Int?) async throws -> [FolderRecord] { try await backing.moveFolder(id: id, newParentID: newParentID, insertAtIndex: insertAtIndex) }
    func updateFolderAppearance(id: UUID, colorHex: String?, customSymbol: String?) async throws -> FolderRecord { try await backing.updateFolderAppearance(id: id, colorHex: colorHex, customSymbol: customSymbol) }
    func fetchSmartFolders() async throws -> [SmartFolderRecord] { try await backing.fetchSmartFolders() }
    func saveSmartFolder(_ folder: SmartFolderRecord) async throws -> [SmartFolderRecord] { try await backing.saveSmartFolder(folder) }
    func deleteSmartFolder(id: UUID) async throws -> [SmartFolderRecord] { try await backing.deleteSmartFolder(id: id) }
    func ingest(_ inputs: [CaptureInput], targetFolderID: UUID?, targetBoardID: UUID?) async throws -> [AssetRecord] { try await backing.ingest(inputs, targetFolderID: targetFolderID, targetBoardID: targetBoardID) }
    func importMaterialPackage(at url: URL, targetFolderID: UUID?, targetBoardID: UUID?) async throws -> MaterialPackageImportResult { try await backing.importMaterialPackage(at: url, targetFolderID: targetFolderID, targetBoardID: targetBoardID) }
    func importPureRefScene(at url: URL, targetFolderID: UUID?, createMoodboard: Bool) async throws -> PureRefImportResult { try await backing.importPureRefScene(at: url, targetFolderID: targetFolderID, createMoodboard: createMoodboard) }
    func exportAssetsToPureRef(assetIDs: [UUID], title: String, to destinationURL: URL) async throws -> PureRefExportReport { try await backing.exportAssetsToPureRef(assetIDs: assetIDs, title: title, to: destinationURL) }
    func exportMoodboardToPureRef(board: MoodboardDocument, to destinationURL: URL) async throws -> PureRefExportReport { try await backing.exportMoodboardToPureRef(board: board, to: destinationURL) }
    func updateAssets(_ patch: AssetBatchPatch) async throws -> [AssetRecord] { try await backing.updateAssets(patch) }
    func permanentlyDeleteTrashedAssets(ids: [UUID]) async throws -> PermanentDeleteResult { try await backing.permanentlyDeleteTrashedAssets(ids: ids) }
    func scanDuplicateImages(scope: DeduplicationScanScope, sensitivity: DeduplicationSensitivity, mediaKinds: Set<MediaKind>?, onProgress: (@Sendable (DeduplicationScanProgress) async -> Void)?) async throws -> DeduplicationScanReport { try await backing.scanDuplicateImages(scope: scope, sensitivity: sensitivity, mediaKinds: mediaKinds, onProgress: onProgress) }
    func resolveDuplicateGroups(_ plans: [DeduplicationResolutionPlan], disposal: DuplicateDisposalMode, mergeMetadata: Bool) async throws -> DeduplicationCleanupResult { try await backing.resolveDuplicateGroups(plans, disposal: disposal, mergeMetadata: mergeMetadata) }
    func markAssetOpened(id: UUID) async { await backing.markAssetOpened(id: id) }
    func refreshRichAsset(id: UUID) async throws -> AssetRecord { try await backing.refreshRichAsset(id: id) }
    func updateAssetCoverImage(id: UUID, imageData: Data) async throws -> AssetRecord { try await backing.updateAssetCoverImage(id: id, imageData: imageData) }
    func upsertVideoClipAnnotation(assetID: UUID, input: VideoClipAnnotationInput, thumbnailData: Data?) async throws -> AssetRecord { try await backing.upsertVideoClipAnnotation(assetID: assetID, input: input, thumbnailData: thumbnailData) }
    func deleteVideoClipAnnotation(assetID: UUID, clipID: UUID) async throws -> AssetRecord { try await backing.deleteVideoClipAnnotation(assetID: assetID, clipID: clipID) }
    func clipThumbnailURL(assetID: UUID, clipID: UUID) async -> URL? { await backing.clipThumbnailURL(assetID: assetID, clipID: clipID) }
    func attachVideoFileToBookmark(assetID: UUID, fileURL: URL, storagePolicy: VideoBookmarkStoragePolicy) async throws -> AssetRecord { try await backing.attachVideoFileToBookmark(assetID: assetID, fileURL: fileURL, storagePolicy: storagePolicy) }
    func listDownloadedVideoCache() async throws -> [DownloadedVideoCacheItem] { try await backing.listDownloadedVideoCache() }
    func releaseBookmarkLocalVideos(assetIDs: [UUID], forcePinned: Bool) async throws -> ReleaseLocalVideoReport { try await backing.releaseBookmarkLocalVideos(assetIDs: assetIDs, forcePinned: forcePinned) }
    func releaseAllDownloadedVideoCache(includePinned: Bool) async throws -> ReleaseLocalVideoReport { try await backing.releaseAllDownloadedVideoCache(includePinned: includePinned) }
    func videoAuthStatuses() async -> [VideoPlatformAccountStatus] { await backing.videoAuthStatuses() }
    func saveVideoPlatformSession(platform: VideoAuthPlatform, cookies: [VideoCookieEntry]) async throws -> VideoPlatformAccountStatus { try await backing.saveVideoPlatformSession(platform: platform, cookies: cookies) }
    func signOutVideoPlatform(_ platform: VideoAuthPlatform) async throws -> VideoPlatformAccountStatus { try await backing.signOutVideoPlatform(platform) }
    func probeVideoToolchain() async -> VideoDownloadToolchainStatus { await backing.probeVideoToolchain() }
    func installVideoToolchain(installYtDlp: Bool, installFFmpeg: Bool) async throws -> VideoToolsInstallResult { try await backing.installVideoToolchain(installYtDlp: installYtDlp, installFFmpeg: installFFmpeg) }
    func probeBookmarkVideoDownloadOptions(assetID: UUID) async throws -> VideoDownloadProbeResult { try await backing.probeBookmarkVideoDownloadOptions(assetID: assetID) }
    func downloadAndBindBookmarkVideo(assetID: UUID, option: VideoQualityOption?, storagePolicy: VideoBookmarkStoragePolicy) async throws -> AssetRecord { try await backing.downloadAndBindBookmarkVideo(assetID: assetID, option: option, storagePolicy: storagePolicy) }
    func migrateOriginalsToReadableLayoutIfNeeded() async -> Int { await backing.migrateOriginalsToReadableLayoutIfNeeded() }
    func upgradeLegacyXiaohongshuCoversIfNeeded() async -> [UUID] { await backing.upgradeLegacyXiaohongshuCoversIfNeeded() }
    func upgradeLegacyOfficeDocumentThumbnailsIfNeeded() async -> [UUID] { await backing.upgradeLegacyOfficeDocumentThumbnailsIfNeeded() }
    func quickJump(query: String, limit: Int) async throws -> [QuickJumpMatch] { try await backing.quickJump(query: query, limit: limit) }
    func similarAssets(to assetID: UUID, limit: Int) async throws -> [ScoredAsset] { try await backing.similarAssets(to: assetID, limit: limit) }
    func suggestFolder(for assetID: UUID) async throws -> FolderSuggestion? { try await backing.suggestFolder(for: assetID) }
    nonisolated func cachedThumbnailURL(for assetID: UUID, tier: ThumbnailTier) -> URL? { backing.cachedThumbnailURL(for: assetID, tier: tier) }
    nonisolated func needsLazyAlphaThumbnailUpgrade(for assetID: UUID) -> Bool { backing.needsLazyAlphaThumbnailUpgrade(for: assetID) }
    nonisolated func cachedOriginalURL(for asset: AssetRecord) -> URL? { backing.cachedOriginalURL(for: asset) }
    nonisolated func leaseOriginals(for assetIDs: Set<UUID>) -> OriginalCacheLease? { backing.leaseOriginals(for: assetIDs) }
    func touchCachedOriginals(_ assetIDs: [UUID]) async throws { try await backing.touchCachedOriginals(assetIDs) }
    func thumbnailURL(for assetID: UUID, tier: ThumbnailTier) async -> URL? { await backing.thumbnailURL(for: assetID, tier: tier) }
    func originalURL(for assetID: UUID) async throws -> URL { try await backing.originalURL(for: assetID) }
    func refreshOriginalAfterExternalEdit(assetID: UUID) async throws -> AssetRecord? { try await backing.refreshOriginalAfterExternalEdit(assetID: assetID) }
    func renameOriginalFile(assetID: UUID, toTitle: String) async throws -> AssetRecord { try await backing.renameOriginalFile(assetID: assetID, toTitle: toTitle) }
    func beginPlaybackLease(for assetID: UUID) async -> UUID { await backing.beginPlaybackLease(for: assetID) }
    func endPlaybackLease(_ token: UUID) async { await backing.endPlaybackLease(token) }
    func cacheStats() async -> CacheStats { await backing.cacheStats() }
    func setCacheBudgetBytes(_ bytes: Int64) async { await backing.setCacheBudgetBytes(bytes) }
    func evictCacheNow() async throws -> CacheStats { try await backing.evictCacheNow() }
    func fetchBoards() async throws -> [MoodboardSummary] { try await backing.fetchBoards() }
    func fetchBoard(id: UUID) async throws -> MoodboardDocument? { try await backing.fetchBoard(id: id) }
    func proposeMoodboard(seed: MoodboardSeed, primaryCount: Int, candidateCount: Int) async throws -> MoodboardProposal { try await backing.proposeMoodboard(seed: seed, primaryCount: primaryCount, candidateCount: candidateCount) }
    func curateMoodboard(_ request: MoodboardCurationRequest, onStep: (@Sendable (MoodboardAgentStep) async -> Void)?) async throws -> MoodboardProposal { try await backing.curateMoodboard(request, onStep: onStep) }
    func deleteBoard(id: UUID) async throws { try await backing.deleteBoard(id: id) }
    func setBoardPinnedOffline(id: UUID, pinned: Bool) async throws { try await backing.setBoardPinnedOffline(id: id, pinned: pinned) }
    func extractBoardPalette(assetIDs: [UUID], count: Int) async throws -> [LabColor] { try await backing.extractBoardPalette(assetIDs: assetIDs, count: count) }
    func replacementCandidates(for assetID: UUID, excluding: Set<UUID>, boardContext: [UUID], limit: Int) async throws -> [ScoredAsset] { try await backing.replacementCandidates(for: assetID, excluding: excluding, boardContext: boardContext, limit: limit) }
    func analyzeAssetsLocally(ids: [UUID]) async throws -> [AssetRecord] { try await backing.analyzeAssetsLocally(ids: ids) }
    func hydrateImageMetadataIfNeeded(id: UUID) async throws -> AssetRecord? { try await backing.hydrateImageMetadataIfNeeded(id: id) }
    func enrichAssetsWithCloudAI(ids: [UUID]) async throws -> [AssetRecord] { try await backing.enrichAssetsWithCloudAI(ids: ids) }
    func aiConfig() async -> AIProviderConfig { await backing.aiConfig() }
    func saveAIConfig(_ config: AIProviderConfig, apiKey: String?) async throws { try await backing.saveAIConfig(config, apiKey: apiKey) }
    func hasStoredAIKey(for provider: CloudAIProviderKind) async -> Bool { await backing.hasStoredAIKey(for: provider) }
    func testAIConnection(config: AIProviderConfig, apiKey: String?) async throws -> String { try await backing.testAIConnection(config: config, apiKey: apiKey) }
    func chatGPTSession() async -> ChatGPTAccountSession { await backing.chatGPTSession() }
    func signInWithChatGPT(reconsent: Bool, switchAccount: Bool) async throws -> ChatGPTAccountSession { try await backing.signInWithChatGPT(reconsent: reconsent, switchAccount: switchAccount) }
    func disconnectChatGPT(resetRegistration: Bool) async throws { try await backing.disconnectChatGPT(resetRegistration: resetRegistration) }
    func listChatGPTModels() async throws -> [ChatGPTModelInfo] { try await backing.listChatGPTModels() }
    func typeSafeConfig() async -> TypeSafeExperimentalConfig { await backing.typeSafeConfig() }
    func saveTypeSafeConfig(_ config: TypeSafeExperimentalConfig, apiKey: String?) async throws { try await backing.saveTypeSafeConfig(config, apiKey: apiKey) }
    func hasStoredTypeSafeKey() async -> Bool { await backing.hasStoredTypeSafeKey() }
    func testTypeSafeConnection(config: TypeSafeExperimentalConfig, apiKey: String?) async throws -> [TypeSafeModelInfo] { try await backing.testTypeSafeConnection(config: config, apiKey: apiKey) }
    func locateVisualRegion(assetID: UUID, query: String?) async throws -> VisualRegionResult { try await backing.locateVisualRegion(assetID: assetID, query: query) }
    func locateVisualMatch(referenceAssetID: UUID, in targetAssetID: UUID) async throws -> VisualRegionResult { try await backing.locateVisualMatch(referenceAssetID: referenceAssetID, in: targetAssetID) }
    func detectCleanContentBounds(assetID: UUID) async throws -> CleanBoundsResult { try await backing.detectCleanContentBounds(assetID: assetID) }
    func extractSubjectPalette(assetID: UUID, query: String?) async throws -> SubjectPaletteResult { try await backing.extractSubjectPalette(assetID: assetID, query: query) }
    func semanticSearch(query: String, criteria: FilterCriteria, limit: Int) async throws -> SemanticSearchReport { try await backing.semanticSearch(query: query, criteria: criteria, limit: limit) }
    func batchTriageInbox(assetIDs: [UUID], maxCount: Int) async throws -> [InboxTriageRecommendation] { try await backing.batchTriageInbox(assetIDs: assetIDs, maxCount: maxCount) }
    func syncConfig() async -> DriveSyncConfig { await backing.syncConfig() }
    func saveSyncConfig(_ config: DriveSyncConfig) async throws { try await backing.saveSyncConfig(config) }
    func syncStatus() async -> SyncStatus { await backing.syncStatus() }
    func probeGDirectEnvironment() async -> GDirectEnvironmentSnapshot { await backing.probeGDirectEnvironment() }
    func runGDirectScan() async throws -> GDirectEnvironmentSnapshot { try await backing.runGDirectScan() }
    func runGDirectMount(path: String?) async throws -> GDirectEnvironmentSnapshot { try await backing.runGDirectMount(path: path) }
    func runGDirectUnmount() async throws -> GDirectEnvironmentSnapshot { try await backing.runGDirectUnmount() }
    func importGoogleOAuthSecret(from url: URL) async throws { try await backing.importGoogleOAuthSecret(from: url) }
    func importGoogleOAuthData(_ data: Data) async throws { try await backing.importGoogleOAuthData(data) }
    func importGoogleOAuthFromGDirect() async throws { try await backing.importGoogleOAuthFromGDirect() }
    func hasGoogleOAuthClientConfig() async -> Bool { await backing.hasGoogleOAuthClientConfig() }
    func saveGoogleOAuthClientConfig(clientID: String, clientSecret: String) async throws { try await backing.saveGoogleOAuthClientConfig(clientID: clientID, clientSecret: clientSecret) }
    func signInGoogleDrive() async throws -> DriveAccountInfo { try await backing.signInGoogleDrive() }
    func signInGoogleDrive(presentAuthSession: @Sendable (URL, String) async throws -> URL) async throws -> DriveAccountInfo { try await backing.signInGoogleDrive(presentAuthSession: presentAuthSession) }
    func signOutGoogleDrive() async throws { try await backing.signOutGoogleDrive() }
    func hasWebDAVPassword() async -> Bool { await backing.hasWebDAVPassword() }
    func saveWebDAVPassword(_ password: String) async throws { try await backing.saveWebDAVPassword(password) }
    func testWebDAVConnection(config: DriveSyncConfig, password: String?) async throws -> DriveAccountInfo { try await backing.testWebDAVConnection(config: config, password: password) }
    func migrateLibraryStorage(to targetConfig: DriveSyncConfig, webDAVPassword: String?) async throws -> StorageMigrationReport { try await backing.migrateLibraryStorage(to: targetConfig, webDAVPassword: webDAVPassword) }
    func listGoogleDriveSharedFolders() async throws -> [RemoteDriveFile] { try await backing.listGoogleDriveSharedFolders() }
    func syncNow() async throws -> SyncReport { try await backing.syncNow() }
    func seedSampleLibraryIfEmpty() async throws -> Bool { false }
}
