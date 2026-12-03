import Foundation

public nonisolated enum MoodboardCanvasNotifications {
    /// Posted synchronously on the main actor right before checking whether the active moodboard
    /// has unsaved edits, allowing inline text editors (notes, group titles, inspector headers)
    /// to flush uncommitted drafts into `MoodboardStore`.
    public static let willCheckUnsavedChanges = Notification.Name("com.charkle.willCheckMoodboardUnsavedChanges")
}
