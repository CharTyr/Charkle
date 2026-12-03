import CharkleCore
import Foundation

/// Structured toast descriptor for C5 user-facing guarded permanent-delete feedback.
public struct PermanentDeleteToastPayload: Equatable, Sendable {
    public let message: String
    public let iconName: String
    public let tone: ToastTone

    public init(message: String, iconName: String, tone: ToastTone) {
        self.message = message
        self.iconName = iconName
        self.tone = tone
    }
}

extension LibraryStore {
    /// Builds a C5-compliant toast payload from a guarded permanent-delete outcome.
    /// Counts `missingIDs` into skipped count `M` (`result.skippedCount`) to match cross-platform contract C5.
    public static func permanentDeleteToast(
        for result: PermanentDeleteResult?,
        fallbackError: String?
    ) -> PermanentDeleteToastPayload? {
        guard let result else {
            let trimmed = fallbackError?.trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = (trimmed?.isEmpty == false) ? trimmed! : "未知错误"
            return PermanentDeleteToastPayload(
                message: "彻底删除失败：\(reason)",
                iconName: "exclamationmark.triangle",
                tone: .warning
            )
        }

        let deleted = result.deletedCount
        let skipped = result.skippedCount
        if deleted > 0 && skipped == 0 {
            return PermanentDeleteToastPayload(
                message: "已彻底删除 \(deleted) 项素材",
                iconName: "trash.slash",
                tone: .neutral
            )
        }
        if deleted > 0 && skipped > 0 {
            return PermanentDeleteToastPayload(
                message: "已彻底删除 \(deleted) 项素材，\(skipped) 项已不在回收站，未删除",
                iconName: "exclamationmark.triangle",
                tone: .warning
            )
        }
        if deleted == 0 && skipped > 0 {
            return PermanentDeleteToastPayload(
                message: "所选素材已不在回收站，未删除",
                iconName: "exclamationmark.triangle",
                tone: .warning
            )
        }
        return nil
    }
}

extension AppCoordinatorStore {
    public func showPermanentDeleteToast(
        for result: PermanentDeleteResult?,
        fallbackError: String?
    ) {
        guard let payload = LibraryStore.permanentDeleteToast(
            for: result,
            fallbackError: fallbackError
        ) else {
            return
        }
        showToast(payload.message, icon: payload.iconName, tone: payload.tone)
    }
}
