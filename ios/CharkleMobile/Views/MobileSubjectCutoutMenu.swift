import CharkleCore
import SwiftUI

struct MobileSubjectCutoutMenu<Trigger: View>: View {
    enum CopyPlacement {
        case first, afterSave, hidden
    }

    let store: MobileAppStore
    let ids: [UUID]
    var copyPlacement: CopyPlacement = .afterSave
    var eligibleCount: Int? = nil
    var onFinished: (SubjectCutoutBatchOutcome) -> Void = { _ in }
    @ViewBuilder let trigger: () -> Trigger

    var body: some View {
        Menu {
            if copyPlacement == .first {
                action("拷贝透明主体", symbol: "doc.on.doc", mode: .copyToPasteboard)
            }
            action("存为新素材\(imageCountSuffix)", symbol: "plus.square.on.square", mode: .standaloneTrimmed)
            if copyPlacement == .afterSave {
                action("拷贝透明主体", symbol: "doc.on.doc", mode: .copyToPasteboard)
            }
            Divider()
            action("存为新版本\(imageCountSuffix)", symbol: "square.stack.3d.up", mode: .newVersion)
            action(fullCanvasTitle, symbol: "crop", mode: .standaloneFullCanvas)
        } label: {
            trigger()
        }
        .menuOrder(.fixed)
        .disabled(store.isExtractingSubjectCutouts)
        .accessibilityLabel("提取主体")
    }

    private var countLabel: String? {
        guard ids.count > 1 else { return nil }
        let eligible = eligibleCount ?? ids.count
        guard eligible > 0 else { return nil }
        return eligible < ids.count ? "\(eligible) 张图片" : "\(eligible) 项"
    }

    private var imageCountSuffix: String {
        countLabel.map { "（\($0)）" } ?? ""
    }

    private var fullCanvasTitle: String {
        countLabel.map { "存为新素材（保留原画幅，\($0)）" } ?? "存为新素材（保留原画幅）"
    }

    private func action(_ title: String, symbol: String, mode: SubjectCutoutMode) -> some View {
        Button(title, systemImage: symbol) {
            Task {
                let outcome = await store.extractSubjectCutouts(ids: ids, mode: mode)
                onFinished(outcome)
            }
        }
    }
}

extension MobileSubjectCutoutMenu where Trigger == Label<Text, Image> {
    init(
        store: MobileAppStore,
        ids: [UUID],
        copyPlacement: CopyPlacement = .afterSave,
        onFinished: @escaping (SubjectCutoutBatchOutcome) -> Void = { _ in }
    ) {
        self.init(store: store, ids: ids, copyPlacement: copyPlacement, onFinished: onFinished) {
            Label("提取主体", systemImage: "person.and.background.dotted")
        }
    }
}
