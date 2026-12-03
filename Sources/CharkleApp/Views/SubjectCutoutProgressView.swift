import SwiftUI

struct SubjectCutoutProgressLabel: View {
    let library: LibraryStore

    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text("提取主体 \(library.cutoutCompletedCount)/\(max(1, library.cutoutTotalCount))")
                .font(CharkleTheme.text(.caption, weight: .medium))
                .monospacedDigit()
                .fixedSize()
        }
    }
}

struct SubjectCutoutProgressView: View {
    let library: LibraryStore
    let shownInSelectionBar: Bool
    @State private var singleItemDelayElapsed = false

    private var showsCapsule: Bool {
        !shownInSelectionBar && (library.cutoutTotalCount > 1 || singleItemDelayElapsed)
    }

    var body: some View {
        ZStack {
            if showsCapsule {
                HStack(spacing: 8) {
                    SubjectCutoutProgressLabel(library: library)
                    Button("取消", action: library.cancelSubjectCutouts)
                        .buttonStyle(CharkleButtonStyle(.subtle, size: .xs, cornerRadius: 999))
                        .accessibilityLabel("停止提取主体")
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
                .padding(.vertical, 4)
                .charkleLiquidGlass(in: Capsule(), interactive: true)
            }
        }
        .allowsHitTesting(showsCapsule)
        .task {
            guard library.cutoutTotalCount == 1 else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            singleItemDelayElapsed = true
        }
    }
}
