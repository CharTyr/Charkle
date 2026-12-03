import AppKit
import CharkleCore
import SwiftUI

package struct SubjectCutoutMenu {
    package struct Action: Identifiable {
        package let mode: SubjectCutoutMode
        package let title: String
        package let symbol: String
        package var id: SubjectCutoutMode { mode }
    }

    package static let title = "提取主体"
    package static let symbol = "person.and.background.dotted"

    package let eligibleIDs: [UUID]
    package let actions: [Action]

    package init?(
        targetIDs: [UUID], copyFirst: Bool = false, resolveAsset: (UUID) -> AssetRecord?
    ) {
        var seen = Set<UUID>()
        let eligible = targetIDs.compactMap(resolveAsset).filter {
            $0.supportsSubjectCutout && seen.insert($0.id).inserted
        }
        guard !eligible.isEmpty else { return nil }
        eligibleIDs = eligible.map(\.id)
        let isMulti = targetIDs.count > 1
        let count = "\(eligible.count) \(eligible.count == targetIDs.count ? "项" : "张图片")"
        let suffix = isMulti ? "（\(count)）" : ""
        let standalone = Action(mode: .standaloneTrimmed, title: "存为新素材\(suffix)", symbol: "plus.square.on.square")
        let copy = Action(mode: .copyToPasteboard, title: "拷贝透明主体", symbol: "doc.on.doc")
        let fullCanvas = isMulti ? "存为新素材（保留原画幅，\(count)）" : "存为新素材（保留原画幅）"
        actions = (isMulti ? [standalone] : (copyFirst ? [copy, standalone] : [standalone, copy])) + [
            Action(mode: .newVersion, title: "存为新版本\(suffix)", symbol: "square.stack.3d.up"),
            Action(mode: .standaloneFullCanvas, title: fullCanvas, symbol: "crop")
        ]
    }

    package func appKitItem(
        makeItem: (String, String, @escaping () -> Void) -> NSMenuItem,
        perform: @escaping (SubjectCutoutMode) -> Void
    ) -> NSMenuItem {
        let item = NSMenuItem(title: Self.title, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: Self.symbol, accessibilityDescription: nil)
        let submenu = NSMenu()
        for action in actions {
            if action.mode == .newVersion { submenu.addItem(.separator()) }
            submenu.addItem(makeItem(action.title, action.symbol) { perform(action.mode) })
        }
        item.submenu = submenu
        return item
    }

    package func buttons(perform: @escaping (SubjectCutoutMode) -> Void) -> some View {
        ForEach(actions) { action in
            if action.mode == .newVersion { Divider() }
            Button {
                perform(action.mode)
            } label: {
                Label(action.title, systemImage: action.symbol)
            }
        }
    }
}
