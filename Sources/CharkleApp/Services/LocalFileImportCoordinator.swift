import AppKit
import CharkleCore

@MainActor
enum LocalFileImportCoordinator {
    enum Surface { case mainWindow, background }

    struct Plan {
        let mode: LocalImportMode
        let movableSources: [URL]
    }

    static func modifierOverride() -> LocalImportMode? {
        modifierOverride(for: NSEvent.modifierFlags)
    }

    nonisolated static func modifierOverride(for flags: NSEvent.ModifierFlags) -> LocalImportMode? {
        let intent = flags.intersection(.deviceIndependentFlagsMask).intersection([.option, .command])
        if intent == .option { return .copy }
        if intent == .command { return .move }
        return nil
    }

    static func prepare(
        _ inputs: [CaptureInput], surface: Surface, override: LocalImportMode?,
        coordinator: AppCoordinatorStore, library: LibraryStore
    ) async -> Plan? {
        let mode = override ?? coordinator.localImportMode
        guard mode != .copy, mode != .ask || surface == .mainWindow,
              inputs.contains(where: { if case .fileURL = $0 { true } else { false } }) else {
            return Plan(mode: .copy, movableSources: [])
        }
        return await prepare(
            inputs, surface: surface, override: override, coordinator: coordinator,
            protectedRoots: library.localImportProtectedRoots()
        )
    }

    static func prepare(
        _ inputs: [CaptureInput], surface: Surface, override: LocalImportMode?,
        coordinator: AppCoordinatorStore, protectedRoots: [URL]
    ) async -> Plan? {
        let sources = await movableSources(in: inputs, protectedRoots: protectedRoots)
        guard !sources.isEmpty else { return Plan(mode: .copy, movableSources: []) }
        let mode = override ?? coordinator.localImportMode
        guard mode == .ask else { return Plan(mode: mode, movableSources: sources) }
        guard surface == .mainWindow else { return Plan(mode: .copy, movableSources: []) }

        let alert = NSAlert()
        alert.messageText = "要复制还是移动这 \(sources.count) 项？"
        alert.informativeText = "移动会在导入成功并核对一致后，把原文件移到废纸篓。"
        alert.addButton(withTitle: "复制")
        alert.addButton(withTitle: "移动")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "记住我的选择"

        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow, window === NSApp.mainWindow, window.attachedSheet == nil {
            response = await alert.beginSheetModal(for: window)
        } else {
            response = alert.runModal()
        }

        let choice: LocalImportMode
        switch response {
        case .alertFirstButtonReturn: choice = .copy
        case .alertSecondButtonReturn: choice = .move
        default: return nil
        }
        if alert.suppressionButton?.state == .on {
            coordinator.localImportMode = choice
        }
        return Plan(mode: choice, movableSources: sources)
    }

    @concurrent
    private nonisolated static func movableSources(in inputs: [CaptureInput], protectedRoots: [URL]) async -> [URL] {
        LocalImportTransfer.movableSources(in: inputs, protectedRoots: protectedRoots)
    }

    nonisolated static func moveSummary(_ report: LocalImportMoveReport) -> String {
        var parts = ["已把 \(report.moved) 项原文件移到废纸篓"]
        if report.unverified > 0 { parts.append("\(report.unverified) 项与导入内容不一致，已保留原文件") }
        if report.failed > 0 { parts.append("\(report.failed) 项无法移到废纸篓，已保留原文件") }
        return parts.joined(separator: "；")
    }

    @discardableResult
    static func finish(_ plan: Plan, created: [AssetRecord], coordinator: AppCoordinatorStore) async -> String? {
        guard plan.mode == .move, !created.isEmpty else { return nil }
        let report = await LocalImportTransfer.trashVerifiedSources(
            plan.movableSources, importedHashes: Set(created.map(\.contentHash))
        )
        let message = moveSummary(report)
        let hasUnmoved = report.unverified > 0 || report.failed > 0
        coordinator.showToast(message, icon: hasUnmoved ? "exclamationmark.triangle" : "trash", tone: hasUnmoved ? .warning : .success)
        return message
    }
}
