import Foundation

/// Failure taxonomy for an individual system share capture payload (R3 / D4 / D6).
public enum ShareIngestItemFailureKind: Sendable, Equatable {
    /// Transient / recoverable failure (network resolution, temporary I/O, `engine.ingest` throw or empty result).
    case retryable(reason: String)
    /// Permanent / unrecoverable failure (missing staged file, corrupt queue JSON/payload, empty text or invalid URL).
    case permanent(reason: String)
}

/// Disposition decided by `ShareCaptureRetryPolicy` for a single failed share capture item.
public enum ShareRetryDisposition: Sendable, Equatable {
    /// Keep JSON and staged original file in place for automatic foreground retry.
    case keepForAutoRetry(nextAttemptCount: Int, reason: String)
    /// Reached `maxAutoAttempts`: stop automatic foreground retry, keep JSON and staged original file in place
    /// (no quarantine directory, no TTL auto-deletion) and surface in the persistent gallery top banner.
    case stopAutoRetryKeepInPlace(nextAttemptCount: Int, reason: String)
    /// Permanent unrecoverable failure: emit a one-time user notice and drop the queue entry immediately.
    case dropPermanent(reason: String)
}

public enum ShareBatchToastTone: Sendable, Equatable {
    case success
    case warning
    case error
}

/// Pure-logic retry policy for iOS Share Extension capture draining (D6).
///
/// - Automatically retries retryable failures on foreground return up to `maxAutoAttempts` (default 5).
/// - Never creates a quarantine directory and never auto-deletes exhausted items on a TTL.
/// - Drops only permanent unrecoverable errors after a one-time notice.
public struct ShareCaptureRetryPolicy: Sendable, Equatable {
    public static let defaultMaxAutoAttempts: Int = 5

    public let maxAutoAttempts: Int

    public init(maxAutoAttempts: Int = Self.defaultMaxAutoAttempts) {
        self.maxAutoAttempts = max(1, maxAutoAttempts)
    }

    public func shouldAutoRetry(attemptCount: Int) -> Bool {
        attemptCount < maxAutoAttempts
    }

    public func isExhausted(attemptCount: Int) -> Bool {
        attemptCount >= maxAutoAttempts
    }

    public func evaluateFailure(
        currentAttempts: Int,
        failure: ShareIngestItemFailureKind
    ) -> ShareRetryDisposition {
        switch failure {
        case .permanent(let reason):
            let cleaned = Self.normalizedReason(reason, fallback: "分享内容已失效或无法解析")
            return .dropPermanent(reason: cleaned)
        case .retryable(let reason):
            let cleaned = Self.normalizedReason(reason, fallback: "导入失败")
            let next = max(0, currentAttempts) + 1
            if next < maxAutoAttempts {
                return .keepForAutoRetry(nextAttemptCount: next, reason: cleaned)
            } else {
                return .stopAutoRetryKeepInPlace(nextAttemptCount: next, reason: cleaned)
            }
        }
    }

    private static func normalizedReason(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }
}

/// Aggregated outcome for one share-capture drain batch, producing an accurate single summary toast (D4 / D6).
public struct ShareCaptureBatchReport: Sendable, Equatable {
    public var importedAssetCount: Int
    public var succeededItemCount: Int
    public var retainedAutoRetryCount: Int
    public var newlyExhaustedCount: Int
    public var droppedPermanentCount: Int
    public var firstErrorMessage: String?

    public init(
        importedAssetCount: Int = 0,
        succeededItemCount: Int = 0,
        retainedAutoRetryCount: Int = 0,
        newlyExhaustedCount: Int = 0,
        droppedPermanentCount: Int = 0,
        firstErrorMessage: String? = nil
    ) {
        self.importedAssetCount = importedAssetCount
        self.succeededItemCount = succeededItemCount
        self.retainedAutoRetryCount = retainedAutoRetryCount
        self.newlyExhaustedCount = newlyExhaustedCount
        self.droppedPermanentCount = droppedPermanentCount
        self.firstErrorMessage = firstErrorMessage
    }

    public var totalFailedCount: Int {
        retainedAutoRetryCount + newlyExhaustedCount + droppedPermanentCount
    }

    public mutating func recordFirstError(_ message: String) {
        guard firstErrorMessage == nil else { return }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            firstErrorMessage = trimmed
        }
    }

    public func summaryToast() -> (message: String, tone: ShareBatchToastTone)? {
        if succeededItemCount == 0 && totalFailedCount == 0 {
            return nil
        }

        if succeededItemCount > 0 && totalFailedCount == 0 {
            return ("已接收来自系统分享的 \(importedAssetCount) 项素材", .success)
        }

        if succeededItemCount > 0 && totalFailedCount > 0 {
            return ("已导入 \(importedAssetCount) 项分享，另有 \(totalFailedCount) 项未能导入", .warning)
        }

        // All items failed
        if retainedAutoRetryCount > 0 {
            if let firstError = firstErrorMessage, !firstError.isEmpty {
                return ("\(totalFailedCount) 项分享导入失败，已保留原件并将在下次打开时重试：\(firstError)", .error)
            }
            return ("\(totalFailedCount) 项分享导入失败，已保留原件并将在下次打开时重试", .error)
        }

        if newlyExhaustedCount > 0 {
            if droppedPermanentCount > 0 {
                return ("\(newlyExhaustedCount) 项分享多次导入失败，已保留原件，可在画廊顶部重试或丢弃；另有 \(droppedPermanentCount) 项内容失效已移除", .warning)
            }
            return ("\(newlyExhaustedCount) 项分享多次导入失败，已保留原件，可在画廊顶部重试或丢弃", .warning)
        }

        if droppedPermanentCount > 0 {
            if let firstError = firstErrorMessage, !firstError.isEmpty {
                return ("\(droppedPermanentCount) 项分享内容已失效或无法解析，已移除：\(firstError)", .error)
            }
            return ("\(droppedPermanentCount) 项分享内容已失效或无法解析，已移除", .error)
        }

        return nil
    }
}
