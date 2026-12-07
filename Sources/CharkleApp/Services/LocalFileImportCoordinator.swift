import AppKit
import CharkleCore

@MainActor
enum LocalFileImportCoordinator {
    enum Surface { case mainWindow, background }

    struct Plan {
        let mode: LocalImportMode
        let inputs: [CaptureInput]
        let movableSources: [URL]
        let linkableSources: [URL]
    }

    static func modifierOverride() -> LocalImportMode? {
        modifierOverride(for: NSEvent.modifierFlags)
    }

    nonisolated static func modifierOverride(for flags: NSEvent.ModifierFlags) -> LocalImportMode? {
        let intent = flags.intersection(.deviceIndependentFlagsMask).intersection([.option, .command])
        if intent == [.command, .option] { return .link }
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
            return Plan(mode: .copy, inputs: inputs, movableSources: [], linkableSources: [])
        }
        return await prepare(
            inputs, surface: surface, override: override, coordinator: coordinator,
            protectedRoots: await library.localImportProtectedRoots()
        )
    }

    static func prepare(
        _ inputs: [CaptureInput], surface: Surface, override: LocalImportMode?,
        coordinator: AppCoordinatorStore, protectedRoots: [URL]
    ) async -> Plan? {
        let inspected = await inspectSources(in: inputs, protectedRoots: protectedRoots)
        let mode = override ?? coordinator.localImportMode
        switch mode {
        case .copy:
            return Plan(mode: .copy, inputs: inputs, movableSources: [], linkableSources: [])
        case .move:
            guard !inspected.movable.isEmpty else {
                return Plan(mode: .copy, inputs: inputs, movableSources: [], linkableSources: [])
            }
            return Plan(mode: .move, inputs: inputs, movableSources: inspected.movable, linkableSources: [])
        case .link:
            guard !inspected.linkable.isEmpty else {
                return Plan(mode: .copy, inputs: inputs, movableSources: [], linkableSources: [])
            }
            return Plan(mode: .link, inputs: inspected.linkedInputs, movableSources: [], linkableSources: inspected.linkable)
        case .ask:
            guard surface == .mainWindow, (!inspected.movable.isEmpty || !inspected.linkable.isEmpty) else {
                return Plan(mode: .copy, inputs: inputs, movableSources: [], linkableSources: [])
            }

            let itemCount = max(inspected.linkable.count, inspected.movable.count)
            let alert = NSAlert()
            alert.messageText = "要如何导入这 \(itemCount) 项本地素材？"
            alert.informativeText = "移动会在导入并核对一致后把原文件移至系统废纸篓；连接会将原文件保留在原目录，仅在云同步时上传原件。"
            alert.addButton(withTitle: "复制")
            let moveButton = alert.addButton(withTitle: "移动")
            moveButton.isEnabled = !inspected.movable.isEmpty
            let linkButton = alert.addButton(withTitle: "连接")
            linkButton.isEnabled = !inspected.linkable.isEmpty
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
            case .alertThirdButtonReturn: choice = .link
            default: return nil
            }
            if alert.suppressionButton?.state == .on {
                coordinator.localImportMode = choice
            }
            switch choice {
            case .copy:
                return Plan(mode: .copy, inputs: inputs, movableSources: [], linkableSources: [])
            case .move:
                guard !inspected.movable.isEmpty else {
                    return Plan(mode: .copy, inputs: inputs, movableSources: [], linkableSources: [])
                }
                return Plan(mode: .move, inputs: inputs, movableSources: inspected.movable, linkableSources: [])
            case .link:
                guard !inspected.linkable.isEmpty else {
                    return Plan(mode: .copy, inputs: inputs, movableSources: [], linkableSources: [])
                }
                return Plan(mode: .link, inputs: inspected.linkedInputs, movableSources: [], linkableSources: inspected.linkable)
            case .ask:
                return Plan(mode: .copy, inputs: inputs, movableSources: [], linkableSources: [])
            }
        }
    }

    @concurrent
    private nonisolated static func inspectSources(
        in inputs: [CaptureInput], protectedRoots: [URL]
    ) async -> (movable: [URL], linkable: [URL], linkedInputs: [CaptureInput]) {
        let movable = LocalImportTransfer.movableSources(in: inputs, protectedRoots: protectedRoots)
        let linkable = LocalImportTransfer.linkableSources(in: inputs, protectedRoots: protectedRoots)
        let linkedInputs = linkable.isEmpty
            ? inputs
            : LocalImportTransfer.applyingImportMode(.link, to: inputs, protectedRoots: protectedRoots)
        return (movable, linkable, linkedInputs)
    }

    nonisolated static func moveSummary(
        _ report: LocalImportMoveReport,
        importedSummary: String? = nil
    ) -> String {
        let prefix = importedSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasPrefix = prefix.map { !$0.isEmpty } ?? false
        let hasUnmoved = report.unverified > 0 || report.failed > 0

        if !hasUnmoved {
            if report.moved > 0 {
                if let prefix, hasPrefix {
                    return "\(prefix)，原文件已移至系统废纸篓"
                }
                return "已导入素材，\(report.moved) 项原文件已移至系统废纸篓"
            }
            return hasPrefix ? prefix! : "已导入素材"
        }

        var details: [String] = []
        if report.moved > 0 {
            details.append("\(report.moved) 项原文件已移至系统废纸篓")
        }
        if report.unverified > 0 {
            details.append("\(report.unverified) 项与导入内容不一致，已保留原文件")
        }
        if report.failed > 0 {
            details.append("\(report.failed) 项无法移至系统废纸篓，已保留原文件")
        }
        let detailText = details.joined(separator: "；")
        if let prefix, hasPrefix {
            return "\(prefix)；\(detailText)"
        }
        return "已导入素材；\(detailText)"
    }

    nonisolated static func linkSummary(
        linkedCount: Int,
        copiedCount: Int,
        importedSummary: String? = nil
    ) -> String {
        let prefix = importedSummary?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let prefix, !prefix.isEmpty {
            if linkedCount > 0 && copiedCount == 0 {
                return "\(prefix)，已连接原文件"
            } else if linkedCount > 0 {
                return "\(prefix)（\(linkedCount) 项已连接，\(copiedCount) 项已复制）"
            } else {
                return prefix
            }
        }
        if linkedCount > 0 && copiedCount == 0 {
            return "已连接导入 \(linkedCount) 项素材，原文件保留在原目录"
        } else if linkedCount > 0 {
            return "已连接导入 \(linkedCount) 项素材，其余 \(copiedCount) 项已复制入库"
        } else {
            return "已导入 \(copiedCount) 项素材"
        }
    }

    @discardableResult
    static func finish(
        _ plan: Plan,
        created: [AssetRecord],
        coordinator: AppCoordinatorStore,
        importedSummary: String? = nil,
        successIcon: String = "arrow.down.circle.fill",
        trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) async -> String? {
        guard !created.isEmpty else { return nil }
        switch plan.mode {
        case .move:
            let report = await LocalImportTransfer.trashVerifiedSources(
                plan.movableSources,
                importedHashes: Set(created.map(\.contentHash)),
                trash: trash
            )
            let message = moveSummary(report, importedSummary: importedSummary)
            let hasUnmoved = report.unverified > 0 || report.failed > 0
            coordinator.showToast(
                message,
                icon: hasUnmoved ? "exclamationmark.triangle" : successIcon,
                tone: hasUnmoved ? .warning : .success
            )
            return message
        case .link:
            let linkedCount = created.filter(\.isLinkedOriginal).count
            let copiedCount = max(0, created.count - linkedCount)
            let message = linkSummary(
                linkedCount: linkedCount,
                copiedCount: copiedCount,
                importedSummary: importedSummary
            )
            coordinator.showToast(message, icon: "link", tone: .success)
            return message
        case .copy, .ask:
            return nil
        }
    }

    /// Canonical main-window external file/URL/image import path shared by gallery drag-and-drop,
    /// the empty-library quickstart card drop target, and the general file import panel (`NSOpenPanel`).
    /// Always honors the active `localImportMode` preference and optional modifier override.
    static func importExternalInputs(
        _ inputs: [CaptureInput],
        targetFolderID: UUID?,
        override: LocalImportMode?,
        coordinator: AppCoordinatorStore,
        library: LibraryStore,
        moodboards: MoodboardStore
    ) {
        var pureRefURLs: [URL] = []
        var regularInputs: [CaptureInput] = []
        for input in inputs {
            if case .fileURL(let url) = input, PureRefCodec.isPureRefFileURL(url) {
                pureRefURLs.append(url)
            } else {
                regularInputs.append(input)
            }
        }

        if !pureRefURLs.isEmpty {
            coordinator.showToast(
                pureRefURLs.count == 1
                    ? "正在解析 PureRef「\(pureRefURLs[0].deletingPathExtension().lastPathComponent)」…"
                    : "正在解析 \(pureRefURLs.count) 个 PureRef 场景…",
                icon: "square.grid.2x2"
            )
            Task {
                let results = await library.importPureRefScenes(
                    urls: pureRefURLs,
                    targetFolderID: targetFolderID,
                    createMoodboard: true
                )
                await moodboards.refreshBoards()

                let totalAssets = results.reduce(0) { $0 + $1.importedAssets.count }
                guard !results.isEmpty, totalAssets > 0 || results.contains(where: { $0.importedNoteCount > 0 }) else {
                    coordinator.showToast(
                        library.lastError ?? "未能解析拖入的 .pur 场景文件",
                        icon: "exclamationmark.triangle",
                        tone: .warning
                    )
                    return
                }
                if results.count == 1, let first = results.first {
                    let notePart = first.importedNoteCount > 0 ? "、\(first.importedNoteCount) 条便签" : ""
                    let msg = "已导入 PureRef「\(first.sceneName)」：\(first.importedAssets.count) 张图\(notePart)"
                    if let boardID = first.createdBoardID {
                        coordinator.showToast(
                            msg,
                            icon: "square.grid.2x2.fill",
                            tone: .success,
                            actionTitle: "打开情绪板",
                            onAction: {
                                coordinator.guardLeavingActiveMoodboardIfNeeded {
                                    coordinator.openMoodboard(boardID)
                                }
                            }
                        )
                    } else {
                        coordinator.showToast(msg, icon: "square.grid.2x2.fill", tone: .success)
                    }
                } else {
                    coordinator.showToast(
                        "已导入 \(results.count) 个 PureRef 场景（共 \(totalAssets) 张素材）",
                        icon: "square.grid.2x2.fill",
                        tone: .success
                    )
                }
            }
        }

        guard !regularInputs.isEmpty else { return }
        Task {
            guard let plan = await prepare(
                regularInputs,
                surface: .mainWindow,
                override: override,
                coordinator: coordinator,
                library: library
            ) else { return }
            if regularInputs.contains(where: { if case .webURL = $0 { true } else { false } }) {
                coordinator.showToast("正在解析网页缩略图…", icon: "safari")
            }
            let created = await library.ingestAndDetectStackPrompt(
                plan.inputs,
                targetFolderID: targetFolderID,
                targetBoardID: nil,
                source: .mainWorkspace,
                coordinator: coordinator
            )
            if created.isEmpty {
                coordinator.showToast(library.lastError ?? "导入失败或素材已存在", icon: "exclamationmark.triangle", tone: .warning)
                return
            }
            let destLabel = targetFolderID.flatMap { library.folder(byID: $0)?.name } ?? "收件箱"
            let importedSummary = "已导入「\(destLabel)」(\(created.count) 项)"
            if plan.mode == .copy, coordinator.pendingVersionStackPrompt == nil {
                coordinator.showToast(importedSummary, icon: "arrow.down.circle.fill", tone: .success)
            }
            await finish(
                plan,
                created: created,
                coordinator: coordinator,
                importedSummary: importedSummary
            )
        }
    }
}
