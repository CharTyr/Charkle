import Foundation
import Testing
@testable import CharkleCore

@Suite("iOS Data Safety (R1 / R2 / R3 / R4)")
struct MobileDataSafetyTests {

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
}
