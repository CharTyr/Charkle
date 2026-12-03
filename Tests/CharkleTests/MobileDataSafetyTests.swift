import Foundation
import Testing
@testable import CharkleCore

@Suite("iOS Data Safety (R1 / R2 / R3 / R4)")
struct MobileDataSafetyTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // CharkleTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // repo root

    private func readSource(_ relativePath: String) throws -> String {
        try String(contentsOf: Self.repoRoot.appending(path: relativePath), encoding: .utf8)
    }

    // MARK: - R1: MoodboardSaveGuardState (C1 / C2 / C3)

    @Test("R1: MoodboardSaveGuardState tracks monotonic revisions and prevents older saves from clearing newer edits")
    func moodboardSaveGuardConcurrentEditProtection() {
        var guardState = MoodboardSaveGuardState()
        #expect(!guardState.hasUnsavedChanges)
        #expect(guardState.status == .clean)
        #expect(!guardState.shouldAttemptSaveBeforeLeaving)
        #expect(guardState.beginSave() == nil)

        // First content edit
        let rev1 = guardState.markEdited()
        #expect(rev1 == 1)
        #expect(guardState.hasUnsavedChanges)
        #expect(guardState.status == .dirtyPending)
        #expect(guardState.shouldAttemptSaveBeforeLeaving)
        #expect(!guardState.showsPersistentUnsavedIndicator)

        // Start saving rev 1
        let savingRev = guardState.beginSave()
        #expect(savingRev == 1)
        #expect(guardState.status == .saving(revision: 1))
        // Cannot start another concurrent save while rev 1 is in flight
        #expect(guardState.beginSave() == nil)

        // Second content edit arrives while rev 1 is still saving
        let rev2 = guardState.markEdited()
        #expect(rev2 == 2)

        // Rev 1 finishes successfully -> must NOT clear hasUnsavedChanges and MUST request follow-up save
        let needsFollowUp = guardState.completeSaveSuccess(for: 1)
        #expect(needsFollowUp == true)
        #expect(guardState.hasUnsavedChanges == true)
        #expect(guardState.savedRevision == 1)
        #expect(guardState.editRevision == 2)
        #expect(guardState.status == .dirtyPending)

        // Follow-up save for rev 2 succeeds -> now clean
        #expect(guardState.beginSave() == 2)
        #expect(guardState.completeSaveSuccess(for: 2) == false)
        #expect(!guardState.hasUnsavedChanges)
        #expect(guardState.status == .clean)
        #expect(!guardState.showsPersistentUnsavedIndicator)
    }

    @Test("R1 & C1: backoff schedule follows 3s -> 6s -> 12s -> 30s capped indefinitely and resets on success")
    func moodboardSaveGuardBackoffScheduleAndReset() {
        #expect(MoodboardSaveGuardState.defaultBackoffIntervals == [
            .seconds(3),
            .seconds(6),
            .seconds(12),
            .seconds(30)
        ])

        var guardState = MoodboardSaveGuardState()
        _ = guardState.markEdited()

        let expectedDelays: [Duration] = [
            .seconds(3),
            .seconds(6),
            .seconds(12),
            .seconds(30),
            .seconds(30),
            .seconds(30)
        ]

        for (index, expectedDelay) in expectedDelays.enumerated() {
            let rev = guardState.beginSave()
            #expect(rev == 1)
            let delay = guardState.completeSaveFailure(for: 1, error: "SQLite readonly")
            #expect(delay == expectedDelay)
            #expect(guardState.consecutiveFailures == index + 1)
            #expect(guardState.hasUnsavedChanges == true)
            #expect(guardState.showsPersistentUnsavedIndicator == true)
            #expect(guardState.status == .failed(error: "SQLite readonly", attempt: index + 1))
        }

        // Subsequent success clears failures, error, and unsaved status
        #expect(guardState.beginSave() == 1)
        #expect(guardState.completeSaveSuccess(for: 1) == false)
        #expect(guardState.consecutiveFailures == 0)
        #expect(guardState.lastError == nil)
        #expect(!guardState.hasUnsavedChanges)
        #expect(!guardState.showsPersistentUnsavedIndicator)
        #expect(guardState.status == .clean)
    }

    @Test("R1 & C2: discard and reset clear dirty state cleanly and ignore stale completions")
    func moodboardSaveGuardDiscardAndReset() {
        var guardState = MoodboardSaveGuardState()
        // Without calling markEdited() (e.g. pure viewport pan/zoom/fit), board remains clean
        #expect(!guardState.hasUnsavedChanges)
        #expect(!guardState.shouldAttemptSaveBeforeLeaving)

        _ = guardState.markEdited()
        #expect(guardState.beginSave() == 1)
        _ = guardState.completeSaveFailure(for: 1, error: "磁盘满")
        #expect(guardState.showsPersistentUnsavedIndicator)

        // Discard unsaved edits (user picked "放弃修改")
        guardState.discardUnsavedChanges()
        #expect(!guardState.hasUnsavedChanges)
        #expect(guardState.consecutiveFailures == 0)
        #expect(guardState.lastError == nil)
        #expect(guardState.status == .clean)

        // Stale completion after discard must not re-dirty or mark failed
        _ = guardState.completeSaveFailure(for: 1, error: "stale error")
        #expect(!guardState.hasUnsavedChanges)
        #expect(guardState.consecutiveFailures == 0)
        #expect(guardState.status == .clean)

        // Reset for loaded board
        _ = guardState.markEdited()
        guardState.resetForLoadedBoard()
        #expect(guardState.editRevision == 0)
        #expect(guardState.savedRevision == 0)
        #expect(guardState.status == .clean)
    }

    // MARK: - R2: LibraryOpenFailure (C6 / D5)

    @Test("R2 & C6/D5: LibraryOpenFailure classifies schema, permission, disk full, corrupt, and lock errors with redacted diagnostic copy")
    func libraryOpenFailureClassificationAndDiagnosticCopy() {
        let dir = URL(fileURLWithPath: "/tmp/charkle-recovery-test", isDirectory: true)
        let fixedDate = Date(timeIntervalSince1970: 1_764_720_000)

        let schema = LibraryOpenFailure.classify(
            error: LibraryDatabaseError("Library schema 99 requires a newer version of Charkle."),
            libraryDirectory: dir,
            storageKindLabel: "共享容器",
            failedAt: fixedDate
        )
        #expect(schema.title == "无法打开素材库")
        #expect(schema.detail.contains("更新版本"))
        #expect(schema.databaseURL == CharkleEngineFactory.databaseFileURL(in: dir))

        let readonly = LibraryOpenFailure.classify(
            error: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)),
            libraryDirectory: dir,
            failedAt: fixedDate
        )
        #expect(readonly.title == "无法打开素材库")
        #expect(readonly.detail.contains("权限"))

        let diskFull = LibraryOpenFailure.classify(
            error: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)),
            libraryDirectory: dir,
            failedAt: fixedDate
        )
        #expect(diskFull.detail.contains("存储空间不足"))

        let corrupt = LibraryOpenFailure.classify(
            error: LibraryDatabaseError("file is not a database"),
            libraryDirectory: dir,
            failedAt: fixedDate
        )
        #expect(corrupt.detail.contains("损坏"))

        let busy = LibraryOpenFailure.classify(
            error: LibraryDatabaseError("database is locked"),
            libraryDirectory: dir,
            failedAt: fixedDate
        )
        #expect(busy.detail.contains("占用"))

        // Redacts sensitive token-like strings before surfacing in technical details & diagnostic copy
        let leaky = LibraryOpenFailure.classify(
            error: LibraryDatabaseError("failed opening db with Bearer eyJhbGciOiJIUzI1NiJ9.secret and api_key=sk-proj-1234567890abcdef"),
            libraryDirectory: dir,
            storageKindLabel: "本机应用存储",
            failedAt: fixedDate
        )
        #expect(!leaky.technicalDetails.contains("eyJhbGciOiJIUzI1NiJ9"))
        #expect(!leaky.technicalDetails.contains("sk-proj-1234567890abcdef"))
        #expect(leaky.technicalDetails.contains("[REDACTED]"))

        let copyText = leaky.diagnosticCopyText()
        #expect(copyText.contains("无法打开素材库"))
        #expect(copyText.contains("本机应用存储"))
        #expect(copyText.contains(dir.path))
        #expect(copyText.contains(leaky.databaseURL.path))
        #expect(copyText.contains("技术详情："))
        #expect(!copyText.contains("eyJhbGciOiJIUzI1NiJ9"))
    }

    // MARK: - R3: ShareCaptureRetryPolicy & ShareCaptureBatchReport (D4 / D6)

    @Test("R3 & D6: ShareCaptureRetryPolicy enforces 5 automatic attempts, keeps exhausted items in place, and drops permanent errors")
    func shareCaptureRetryPolicyTransitions() {
        let policy = ShareCaptureRetryPolicy()
        #expect(policy.maxAutoAttempts == 5)
        #expect(policy.shouldAutoRetry(attemptCount: 0))
        #expect(policy.shouldAutoRetry(attemptCount: 4))
        #expect(!policy.shouldAutoRetry(attemptCount: 5))
        #expect(!policy.isExhausted(attemptCount: 4))
        #expect(policy.isExhausted(attemptCount: 5))

        // Attempts 1..4 keep in place for auto-retry
        for current in 0..<4 {
            let disposition = policy.evaluateFailure(
                currentAttempts: current,
                failure: .retryable(reason: "网络超时")
            )
            #expect(disposition == .keepForAutoRetry(nextAttemptCount: current + 1, reason: "网络超时"))
        }

        // 5th failure stops auto-retry while keeping item in place (no quarantine, no TTL deletion)
        let fifth = policy.evaluateFailure(
            currentAttempts: 4,
            failure: .retryable(reason: "网络超时")
        )
        #expect(fifth == .stopAutoRetryKeepInPlace(nextAttemptCount: 5, reason: "网络超时"))

        // Permanent unrecoverable failure drops immediately after one-time notice
        let perm = policy.evaluateFailure(
            currentAttempts: 0,
            failure: .permanent(reason: "暂存文件已丢失")
        )
        #expect(perm == .dropPermanent(reason: "暂存文件已丢失"))
    }

    @Test("R3 & D4/D6: ShareCaptureBatchReport formats accurate summary toasts across all batch outcomes")
    func shareCaptureBatchReportToasts() {
        let empty = ShareCaptureBatchReport()
        #expect(empty.summaryToast() == nil)

        let allSuccess = ShareCaptureBatchReport(importedAssetCount: 3, succeededItemCount: 3)
        let allSuccessToast = allSuccess.summaryToast()
        #expect(allSuccessToast?.message == "已接收来自系统分享的 3 项素材")
        #expect(allSuccessToast?.tone == .success)

        let partial = ShareCaptureBatchReport(
            importedAssetCount: 2,
            succeededItemCount: 2,
            retainedAutoRetryCount: 1,
            droppedPermanentCount: 1
        )
        let partialToast = partial.summaryToast()
        #expect(partialToast?.message == "已导入 2 项分享，另有 2 项未能导入")
        #expect(partialToast?.tone == .warning)

        let allRetryable = ShareCaptureBatchReport(
            retainedAutoRetryCount: 2,
            firstErrorMessage: "网络连接已断开"
        )
        let retryToast = allRetryable.summaryToast()
        #expect(retryToast?.message == "2 项分享导入失败，已保留原件并将在下次打开时重试：网络连接已断开")
        #expect(retryToast?.tone == .error)

        let allExhausted = ShareCaptureBatchReport(newlyExhaustedCount: 2)
        let exhaustedToast = allExhausted.summaryToast()
        #expect(exhaustedToast?.message == "2 项分享多次导入失败，已保留原件，可在画廊顶部重试或丢弃")
        #expect(exhaustedToast?.tone == .warning)

        let allPermanent = ShareCaptureBatchReport(
            droppedPermanentCount: 1,
            firstErrorMessage: "暂存文件已丢失"
        )
        let permToast = allPermanent.summaryToast()
        #expect(permToast?.message == "1 项分享内容已失效或无法解析，已移除：暂存文件已丢失")
        #expect(permToast?.tone == .error)
    }

    // MARK: - iOS Source Contract Assertions (R1 / R2 / R3 / R4)

    @Test("R2 iOS contract: CharkleMobileApp removes try!/:memory:/CharkleFallback and MobileLibraryRecoveryView satisfies C6/D5 and pbxproj registration")
    func iosR2RecoveryContracts() throws {
        let app = try readSource("ios/CharkleMobile/App/CharkleMobileApp.swift")
        let recovery = try readSource("ios/CharkleMobile/Views/MobileLibraryRecoveryView.swift")
        let pbxproj = try readSource("ios/CharkleMobile.xcodeproj/project.pbxproj")

        // AC4: No try!, no :memory:, no CharkleFallback
        #expect(!app.contains("try!"))
        #expect(!app.contains(":memory:"))
        #expect(!app.contains("CharkleFallback"))
        #expect(app.contains("MobileLibraryBootstrapper"))
        #expect(app.contains("LibraryOpenFailure.classify("))
        #expect(app.contains("MobileLibraryRecoveryView("))
        #expect(app.contains("bootstrapper.recordBlockedOpenURL()"))
        #expect(app.contains(".id(ObjectIdentifier(store))"))

        // C6 & D5: exact title, collapsible technical details, monospaced path, ONLY 2 buttons
        #expect(recovery.contains("\"无法打开素材库\""))
        #expect(recovery.contains("\"技术详情\""))
        #expect(recovery.contains("failure.databaseURL.path"))
        #expect(recovery.contains("design: .monospaced"))
        #expect(recovery.contains("\"重试\""))
        #expect(recovery.contains("\"复制路径与错误信息\""))
        #expect(recovery.contains("failure.diagnosticCopyText()"))
        #expect(!recovery.contains("导出诊断备份"))
        #expect(!recovery.contains("ActivityShareSheet"))
        #expect(!recovery.contains("exit("))

        // pbxproj registration across all 4 sections
        #expect(pbxproj.contains("/* MobileLibraryRecoveryView.swift in Sources */"))
        #expect(pbxproj.contains("path = MobileLibraryRecoveryView.swift;"))
        let occurrences = pbxproj.components(separatedBy: "MobileLibraryRecoveryView.swift").count - 1
        #expect(occurrences >= 4, "MobileLibraryRecoveryView.swift must be registered in all 4 pbxproj sections")
    }

    @Test("R3 iOS contract: backward-compatible share queue, in-place retry retention, Path B staging, and D6 gallery banner")
    func iosR3ShareCaptureContracts() throws {
        let container = try readSource("ios/CharkleMobile/App/MobileLibraryContainer.swift")
        let store = try readSource("ios/CharkleMobile/Stores/MobileAppStore.swift")
        let gallery = try readSource("ios/CharkleMobile/Views/MasonryGalleryView.swift")

        // Backward-compatible retry fields & helpers (no quarantine / TTL)
        #expect(container.contains("public var attemptCount: Int"))
        #expect(container.contains("public var lastAttemptAt: Date?"))
        #expect(container.contains("public var lastError: String?"))
        #expect(container.contains("try container.decodeIfPresent(Int.self, forKey: .attemptCount) ?? 0"))
        #expect(container.contains("public static func updatePendingCapture("))
        #expect(container.contains("public static func deletePendingCapture("))
        #expect(container.contains("public static func stageFailedDirectPayload("))
        #expect(!container.contains("FailedCaptures"))
        #expect(!container.contains("Quarantine"))

        // Store re-entrancy guard, per-item disposition, Path B staging before pasteboard clear, retry & discard APIs
        #expect(store.contains("private var isDrainingShareCaptures: Bool = false"))
        #expect(store.contains("var exhaustedShareCaptureCount: Int = 0"))
        #expect(store.contains("ShareCaptureRetryPolicy()"))
        #expect(store.contains("case .keepForAutoRetry("))
        #expect(store.contains("case .stopAutoRetryKeepInPlace("))
        #expect(store.contains("case .dropPermanent("))
        #expect(store.contains("MobileLibraryContainer.stageFailedDirectPayload("))
        #expect(store.contains("func retryExhaustedShareCaptures() async"))
        #expect(store.contains("func discardExhaustedShareCaptures() async"))
        #expect(store.contains("presentShareCaptureBatchReport("))

        // Path B stages retryable failures BEFORE clearing pasteboard
        let stageIdx = try #require(store.range(of: "await ingestDirectSharePayloadsLocked(envelope.payloads, embeddedFiles: envelope.files)")?.lowerBound)
        let clearIdx = try #require(store.range(of: "pb.setItems([], options: [:])", range: stageIdx..<store.endIndex)?.lowerBound)
        #expect(stageIdx < clearIdx)

        // D6 persistent gallery top banner + confirmation alert before discard
        #expect(gallery.contains("项分享未能导入"))
        #expect(gallery.contains("store.retryExhaustedShareCaptures()"))
        #expect(gallery.contains("store.discardExhaustedShareCaptures()"))
        #expect(gallery.contains("\"丢弃未能导入的分享？\""))
        #expect(gallery.contains("Button(\"丢弃\", role: .destructive)"))
    }

    @Test("R1 iOS contract: moodboard save guard, C1-C3 retry/background flush, and D2 3-button leave interception across all paths")
    func iosR1MoodboardSafetyContracts() throws {
        let app = try readSource("ios/CharkleMobile/App/CharkleMobileApp.swift")
        let store = try readSource("ios/CharkleMobile/Stores/MobileAppStore.swift")
        let studio = try readSource("ios/CharkleMobile/Views/MoodboardStudioView.swift")
        let root = try readSource("ios/CharkleMobile/Views/RootShellView.swift")

        // App lifecycle -> pause on inactive, beginBackgroundTask flush on background, resume+retry on active
        #expect(app.contains("store.pauseMoodboardAutoRetry()"))
        #expect(app.contains("store.handleEnteredBackground()"))
        #expect(app.contains("await store.handleBecameActive()"))

        // Store guard, background task, detailed save without retry toast spam, leave coordinator
        #expect(store.contains("var moodboardSaveGuard = MoodboardSaveGuardState()"))
        #expect(store.contains("UIApplication.shared.beginBackgroundTask(withName: \"CharkleMoodboardFlush\")"))
        #expect(store.contains("func saveBoardDocumentDetailed("))
        #expect(store.contains("func requestLeaveActiveMoodboard("))
        #expect(store.contains("func retrySaveAndCompletePendingMoodboardLeave() async"))
        #expect(store.contains("func discardChangesAndCompletePendingMoodboardLeave()"))
        #expect(store.contains("func cancelPendingMoodboardLeave()"))
        #expect(store.contains("resumeMoodboardAutoRetryAndRetryIfNeeded()"))

        // Studio view: persistent unsaved banner, back interception, no blind onDisappear flush, draft survival
        #expect(studio.contains("moodboardSaveStatusBanner"))
        #expect(studio.contains("\"未保存\""))
        #expect(studio.contains("store.retryActiveMoodboardSaveNow()"))
        #expect(studio.contains(".navigationBarBackButtonHidden(shouldInterceptCompactBack)"))
        #expect(!studio.contains("private func flushPendingSave()"))
        #expect(!studio.contains(".onDisappear {\n            flushPendingSave()"))

        // C2: viewport gestures and fitCanvasToViewport never call scheduleSave or markActiveMoodboardEdited
        let panStart = try #require(studio.range(of: "private var canvasPanGesture")?.lowerBound)
        let inkStart = try #require(studio.range(of: "private var inkDrawGesture")?.lowerBound)
        let viewportGesturesSlice = String(studio[panStart..<inkStart])
        #expect(!viewportGesturesSlice.contains("scheduleSave("))
        #expect(!viewportGesturesSlice.contains("markActiveMoodboardEdited("))

        let fitStart = try #require(studio.range(of: "private func fitCanvasToViewport")?.lowerBound)
        let exportStart = try #require(studio.range(of: "private func exportHighResPNG")?.lowerBound)
        let fitSlice = String(studio[fitStart..<exportStart])
        #expect(!fitSlice.contains("scheduleSave("))
        #expect(!fitSlice.contains("markActiveMoodboardEdited("))

        // RootShellView: all leave paths intercepted + D2 3-button alert
        #expect(root.contains("onSelectScope: { requestScopeChange($0) }"))
        #expect(root.contains("requestScopeChange(.folder(targetID)"))
        #expect(root.contains("onRequestBack: { requestPopCompactBoard() }"))
        #expect(root.contains("store.requestLeaveActiveMoodboard(.popCompactBoard)"))
        #expect(root.contains("store.requestLeaveActiveMoodboard(.selectScope(next))"))
        #expect(root.contains("store.requestLeaveActiveMoodboard(.openBoard(id))"))
        #expect(root.contains("store.requestLeaveActiveMoodboard(.revealAssetInLibrary(assetID, sourceBoardID))"))
        #expect(root.contains("store.requestLeaveActiveMoodboard(.filterByTag(tag))"))
        #expect(root.contains("store.requestLeaveActiveMoodboard(.openSettingsRoute(route))"))
        #expect(root.contains("store.requestLeaveActiveMoodboard(.navigateCompactScope(scope))"))
        #expect(root.contains(".alert(\"情绪板尚未保存\", isPresented: $store.isMoodboardLeaveConfirmPresented)"))
        #expect(root.contains("Button(\"重试保存\")"))
        #expect(root.contains("Button(\"放弃修改\", role: .destructive)"))
        #expect(root.contains("Button(\"留在此处\", role: .cancel)"))
    }

    @Test("R4 iOS contract: MobileAppStore uses permanentlyDeleteTrashedAssets, evicts only deletedIDs after reloadAll, and uses C5 toast copy")
    func iosR4GuardedPermanentDeleteContracts() throws {
        let store = try readSource("ios/CharkleMobile/Stores/MobileAppStore.swift")
        let gallery = try readSource("ios/CharkleMobile/Views/MasonryGalleryView.swift")

        let fnStart = try #require(store.range(of: "func permanentlyDelete(ids: [UUID]) async -> Bool")?.lowerBound)
        let nextFn = try #require(store.range(of: "func createFolder(", range: fnStart..<store.endIndex)?.lowerBound)
        let permDeleteBody = String(store[fnStart..<nextFn])

        #expect(permDeleteBody.contains("try await engine.permanentlyDeleteTrashedAssets(ids: uniqueIDs)"))
        #expect(!permDeleteBody.contains("engine.fetchAsset(id:"))
        #expect(!permDeleteBody.contains("engine.permanentlyDeleteAssets("))
        #expect(permDeleteBody.contains("let deletedSet = Set(result.deletedIDs)"))
        #expect(permDeleteBody.contains("selectedAssetIDs.subtract(deletedSet)"))
        #expect(permDeleteBody.contains("await reloadAll()\n        removeFromCustomOrder(deletedSet)"))
        #expect(permDeleteBody.contains("showToast(\"已彻底删除 \\(result.deletedCount) 项素材\", tone: .success)"))
        #expect(permDeleteBody.contains("showToast(\"已彻底删除 \\(result.deletedCount) 项素材，\\(result.skippedCount) 项已不在回收站，未删除\", tone: .warning)"))
        #expect(permDeleteBody.contains("showToast(\"所选素材已不在回收站，未删除\", tone: .warning)"))
        #expect(permDeleteBody.contains("guard result.deletedCount > 0 else {"))
        #expect(permDeleteBody.contains("return false"))

        // Multi-select batch permanent delete preserves skipped non-trashed selections if any remain
        #expect(gallery.contains("if await store.permanentlyDelete(ids: ids), store.selectedAssetIDs.isEmpty {"))
    }
}
