import AppKit
@testable import CharkleApp
import CharkleCore
import Foundation
import Synchronization
import Testing

@Suite("Local file import")
struct LocalImportTransferTests {
    @Test func filtersMovableSources() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let temp = try makeDirectory(in: directory, named: "Temporary")
        let caches = try makeDirectory(in: directory, named: "Caches")
        let library = try makeDirectory(in: directory, named: "Library")
        let sync = try makeDirectory(in: directory, named: "Sync")
        let protected = [temp, caches, library, sync]
        let protectedFiles = try protected.map { try makeFile(in: $0, named: "protected.txt") }
        let syncAlias = directory.appendingPathComponent("Sync Alias")
        try FileManager.default.createSymbolicLink(at: syncAlias, withDestinationURL: sync)

        let plain = try makeFile(in: directory, named: "plain.txt")
        let folder = try makeDirectory(in: directory, named: "Sync-Other")
        let appPackage = try makeDirectory(in: directory, named: "Example.app")
        let materialFolder = try makeDirectory(in: directory, named: "Materials")
        _ = try makeFile(in: materialFolder, named: "pack.json", contents: "{}")
        let materialArchive = try makeFile(in: directory, named: "Materials.eaglepack")
        let scene = try makeFile(in: directory, named: "scene.pur")
        let readOnly = try makeDirectory(in: directory, named: "Read Only")
        let lockedFile = try makeFile(in: readOnly, named: "locked.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: readOnly.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: readOnly.path) }

        let paths = [plain, folder, plain, directory, appPackage, materialFolder, materialArchive, scene,
                     lockedFile, directory.appendingPathComponent("missing.txt"),
                     syncAlias.appendingPathComponent("protected.txt")] + protectedFiles
        let web = try #require(URL(string: "https://example.com/image.png"))
        let inputs = paths.map { CaptureInput.fileURL($0) } + [
            .fileURL(web), .webURL(web, title: nil, notes: nil),
            .imageData(Data(), suggestedName: "paste.png", sourceURL: nil),
            .textSnippet(title: "Title", text: "Text", sourceURL: nil)
        ]
        #expect(LocalImportTransfer.movableSources(in: inputs, protectedRoots: protected) == [plain, folder])
        #expect(LocalImportTransfer.linkableSources(in: inputs, protectedRoots: protected) == [plain, folder, lockedFile])

        let mapped = LocalImportTransfer.applyingImportMode(.link, to: [
            .fileURL(plain),
            .fileURL(lockedFile),
            .fileURL(scene),
            .fileURL(protectedFiles[0])
        ], protectedRoots: protected)
        var linkedPaths: [String] = []
        var copiedPaths: [String] = []
        for item in mapped {
            switch item {
            case .linkedFileURL(let u): linkedPaths.append(u.path)
            case .fileURL(let u): copiedPaths.append(u.path)
            default: Issue.record("Unexpected CaptureInput")
            }
        }
        #expect(linkedPaths == [plain.path, lockedFile.path])
        #expect(copiedPaths == [scene.path, protectedFiles[0].path])
    }

    @Test func movesOnlyMatchingFiles() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let matching = try makeFile(in: directory, named: "matching.txt", contents: "abc")
        let different = try makeFile(in: directory, named: "different.txt", contents: "changed")
        let hash = try LocalImportTransfer.sha256Hex(of: matching)
        #expect(hash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

        let recorder = TrashRecorder()
        let report = await LocalImportTransfer.trashVerifiedSources([matching, different], importedHashes: [hash], trash: recorder.record)
        #expect(report.moved == 1)
        #expect(report.unverified == 1)
        #expect(report.failed == 0)
        #expect(recorder.urls == [matching])
        #expect(FileManager.default.fileExists(atPath: different.path))
    }

    @Test func movesVerifiedFolderOnceIgnoringSystemFiles() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let nested = try makeDirectory(in: directory, named: "Nested")
        let image = try makeFile(in: directory, named: "one.png", contents: "one")
        let document = try makeFile(in: nested, named: "two.txt", contents: "two")
        for junk in [".DS_Store", "._two.txt", "Icon\r", ".localized"] {
            _ = try makeFile(in: nested, named: junk)
        }
        let hashes = try Set([image, document].map(LocalImportTransfer.sha256Hex))
        let recorder = TrashRecorder()
        let report = await LocalImportTransfer.trashVerifiedSources([directory], importedHashes: hashes, trash: recorder.record)
        #expect(report.moved == 1)
        #expect(report.unverified == 0)
        #expect(report.failed == 0)
        #expect(recorder.urls == [directory])
    }

    @Test func movesOnlyVerifiedFilesInPartialFolder() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let nested = try makeDirectory(in: directory, named: "Nested")
        let matching = try makeFile(in: nested, named: "matching.txt", contents: "saved")
        let different = try makeFile(in: directory, named: "different.txt", contents: "changed")
        let hidden = try makeFile(in: directory, named: ".hidden", contents: "saved")
        let link = directory.appendingPathComponent("linked.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: matching)

        let recorder = TrashRecorder()
        let hash = try LocalImportTransfer.sha256Hex(of: matching)
        let report = await LocalImportTransfer.trashVerifiedSources([directory], importedHashes: [hash], trash: recorder.record)
        #expect(report.moved == 1)
        #expect(report.unverified == 3)
        #expect(report.failed == 0)
        #expect(recorder.urls.map { $0.resolvingSymlinksInPath().path } == [matching.resolvingSymlinksInPath().path])
        #expect(FileManager.default.fileExists(atPath: different.path))
        #expect(FileManager.default.fileExists(atPath: hidden.path))
    }

    @Test func reportsTrashFailureAndLeavesFileInPlace() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try makeFile(in: directory, named: "source.txt")
        let hash = try LocalImportTransfer.sha256Hex(of: source)
        let recorder = TrashRecorder()
        let report = await LocalImportTransfer.trashVerifiedSources([source], importedHashes: [hash]) { url in
            recorder.record(url)
            throw CocoaError(.fileWriteNoPermission)
        }
        #expect(report.moved == 0)
        #expect(report.unverified == 0)
        #expect(report.failed == 1)
        #expect(recorder.urls == [source])
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test @MainActor func preferenceDefaultsAndPersists() throws {
        let suite = "charkle.local-import-tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = AppCoordinatorStore(defaults: defaults)
        #expect(coordinator.localImportMode == .ask)
        coordinator.localImportMode = .move
        #expect(AppCoordinatorStore(defaults: defaults).localImportMode == .move)
        coordinator.localImportMode = .link
        #expect(AppCoordinatorStore(defaults: defaults).localImportMode == .link)
        coordinator.localImportMode = .copy
        #expect(AppCoordinatorStore(defaults: defaults).localImportMode == .copy)
        #expect(LocalImportMode.allCases.map(\.localizedTitle) == ["每次询问", "复制", "移动", "连接"])
    }

    @Test func mapsOnlyOptionAndCommand() {
        #expect(LocalFileImportCoordinator.modifierOverride(for: .option) == .copy)
        #expect(LocalFileImportCoordinator.modifierOverride(for: .command) == .move)
        #expect(LocalFileImportCoordinator.modifierOverride(for: [.command, .option]) == .link)
        #expect(LocalFileImportCoordinator.modifierOverride(for: []) == nil)
        #expect(LocalFileImportCoordinator.modifierOverride(for: [.shift, .capsLock, .function]) == nil)
        #expect(LocalFileImportCoordinator.modifierOverride(for: [.option, .shift, .numericPad]) == .copy)
        #expect(LocalFileImportCoordinator.modifierOverride(for: [.command, .shift, .control]) == .move)
        #expect(LocalFileImportCoordinator.modifierOverride(for: [.command, .option, .shift]) == .link)
    }

    @Test @MainActor func backgroundAskCopiesAndOverridesWin() async throws {
        let suite = "charkle.local-import-tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = AppCoordinatorStore(defaults: defaults)
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try makeFile(in: directory, named: "source.txt")
        let inputs: [CaptureInput] = [.fileURL(source)]

        let ask = await LocalFileImportCoordinator.prepare(
            inputs, surface: .background, override: nil, coordinator: coordinator, protectedRoots: []
        )
        #expect(ask?.mode == .copy)
        let forceMove = await LocalFileImportCoordinator.prepare(
            inputs, surface: .background, override: .move, coordinator: coordinator, protectedRoots: []
        )
        #expect(forceMove?.mode == .move)
        #expect(forceMove?.movableSources == [source])

        let forceLink = await LocalFileImportCoordinator.prepare(
            inputs, surface: .background, override: .link, coordinator: coordinator, protectedRoots: []
        )
        #expect(forceLink?.mode == .link)
        #expect(forceLink?.linkableSources == [source])
        if let first = forceLink?.inputs.first, case .linkedFileURL(let linkedURL) = first {
            #expect(linkedURL == source)
        } else {
            Issue.record("Expected .linkedFileURL input when mode == .link")
        }

        let protected = await LocalFileImportCoordinator.prepare(
            inputs, surface: .background, override: .move, coordinator: coordinator, protectedRoots: [directory]
        )
        #expect(protected?.mode == .copy)
        let protectedLink = await LocalFileImportCoordinator.prepare(
            inputs, surface: .background, override: .link, coordinator: coordinator, protectedRoots: [directory]
        )
        #expect(protectedLink?.mode == .copy)

        coordinator.localImportMode = .link
        let defaultLink = await LocalFileImportCoordinator.prepare(
            inputs, surface: .background, override: nil, coordinator: coordinator, protectedRoots: []
        )
        #expect(defaultLink?.mode == .link)

        coordinator.localImportMode = .move
        let forceCopy = await LocalFileImportCoordinator.prepare(
            inputs, surface: .background, override: .copy, coordinator: coordinator, protectedRoots: []
        )
        #expect(forceCopy?.mode == .copy)
    }

    @Test func routesNotchAndClipboardThroughBackgroundSurface() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func read(_ file: String) throws -> String {
            try String(contentsOf: root.appending(path: file), encoding: .utf8)
        }

        let notchView = try read("Sources/CharkleApp/Notch/NotchShelfView.swift")
        let externalDrop = try #require(notchView.range(of: "onDropExternalInputs:"))
        let nextCallback = try #require(notchView.range(of: "onAddToMoodboard:", range: externalDrop.upperBound..<notchView.endIndex))
        #expect(notchView[externalDrop.lowerBound..<nextCallback.lowerBound].contains("surface: .background"))
        #expect(notchView[externalDrop.lowerBound..<nextCallback.lowerBound].contains("plan.inputs"))
        #expect(notchView[externalDrop.lowerBound..<nextCallback.lowerBound].contains("importedSummary:"))

        let notchController = try read("Sources/CharkleApp/Notch/NotchShelfController.swift")
        let appKitDrop = try #require(notchController.range(of: "private func handleAppKitDrop"))
        let promises = try #require(notchController.range(of: "// 2. File promises", range: appKitDrop.upperBound..<notchController.endIndex))
        #expect(notchController[appKitDrop.lowerBound..<promises.lowerBound].contains("surface: .background"))
        #expect(notchController[appKitDrop.lowerBound..<promises.lowerBound].contains("plan.inputs"))
        #expect(notchController[appKitDrop.lowerBound..<promises.lowerBound].contains("importedSummary: message"))

        let app = try read("Sources/CharkleApp/CharkleAppEntry.swift")
        let collect = try #require(app.range(of: "public func collectClipboard()"))
        let nextMethod = try #require(app.range(of: "\n    public func ", range: collect.upperBound..<app.endIndex))
        #expect(app[collect.lowerBound..<nextMethod.lowerBound].contains("surface: .background"))
        #expect(app[collect.lowerBound..<nextMethod.lowerBound].contains("plan.inputs"))
        #expect(app[collect.lowerBound..<nextMethod.lowerBound].contains("importedSummary: msg"))
        #expect(app.contains("Button(\"粘贴并移动\")"))
        #expect(app.contains("Button(\"粘贴并连接\")"))
    }

    @Test func formatsMoveAndLinkSummariesWithDestination() {
        #expect(
            LocalFileImportCoordinator.moveSummary(
                LocalImportMoveReport(moved: 1),
                importedSummary: "已收入「收件箱」(1 项)"
            ) == "已收入「收件箱」(1 项)，原文件已移至系统废纸篓"
        )
        #expect(
            LocalFileImportCoordinator.moveSummary(
                LocalImportMoveReport(moved: 2),
                importedSummary: nil
            ) == "已导入素材，2 项原文件已移至系统废纸篓"
        )
        #expect(
            LocalFileImportCoordinator.moveSummary(
                LocalImportMoveReport(moved: 1, unverified: 1, failed: 2),
                importedSummary: "已收入「灵感」(4 项)"
            ) == "已收入「灵感」(4 项)；1 项原文件已移至系统废纸篓；1 项与导入内容不一致，已保留原文件；2 项无法移至系统废纸篓，已保留原文件"
        )
        #expect(
            LocalFileImportCoordinator.moveSummary(
                LocalImportMoveReport(moved: 0, unverified: 0, failed: 1),
                importedSummary: "已收入「收件箱」(1 项)"
            ) == "已收入「收件箱」(1 项)；1 项无法移至系统废纸篓，已保留原文件"
        )
        #expect(
            LocalFileImportCoordinator.linkSummary(
                linkedCount: 1,
                copiedCount: 0,
                importedSummary: "已收入「收件箱」(1 项)"
            ) == "已收入「收件箱」(1 项)，已连接原文件"
        )
        #expect(
            LocalFileImportCoordinator.linkSummary(
                linkedCount: 2,
                copiedCount: 1,
                importedSummary: "已收入「参考图」(3 项)"
            ) == "已收入「参考图」(3 项)（2 项已连接，1 项已复制）"
        )
        #expect(
            LocalFileImportCoordinator.linkSummary(linkedCount: 2, copiedCount: 0)
                == "已连接导入 2 项素材，原文件保留在原目录"
        )
    }

    @Test @MainActor func finishPreservesDestinationAndAvoidsTrashIcon() async throws {
        let suite = "charkle.local-import-finish-tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = AppCoordinatorStore(defaults: defaults)

        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try makeFile(in: directory, named: "drop.png", contents: "pixel-data")
        let hash = try LocalImportTransfer.sha256Hex(of: source)
        let created = [AssetRecord(title: "drop", fileName: "drop.png", contentHash: hash)]

        let movePlan = LocalFileImportCoordinator.Plan(
            mode: .move,
            inputs: [.fileURL(source)],
            movableSources: [source],
            linkableSources: []
        )
        let recorder = TrashRecorder()
        let moveText = await LocalFileImportCoordinator.finish(
            movePlan,
            created: created,
            coordinator: coordinator,
            importedSummary: "已收入「收件箱」(1 项)",
            trash: recorder.record
        )
        #expect(recorder.urls == [source])
        #expect(moveText == "已收入「收件箱」(1 项)，原文件已移至系统废纸篓")
        let successToast = try #require(coordinator.toasts.last)
        #expect(successToast.message == moveText)
        #expect(successToast.iconName == "arrow.down.circle.fill")
        #expect(successToast.iconName != "trash")
        #expect(successToast.tone == .success)

        let failedText = await LocalFileImportCoordinator.finish(
            movePlan,
            created: created,
            coordinator: coordinator,
            importedSummary: "已收入「收件箱」(1 项)"
        ) { _ in
            throw CocoaError(.fileWriteNoPermission)
        }
        #expect(failedText == "已收入「收件箱」(1 项)；1 项无法移至系统废纸篓，已保留原文件")
        let warningToast = try #require(coordinator.toasts.last)
        #expect(warningToast.message == failedText)
        #expect(warningToast.iconName == "exclamationmark.triangle")
        #expect(warningToast.tone == .warning)

        let linkedCreated = [
            AssetRecord(
                title: "drop",
                fileName: "drop.png",
                contentHash: hash,
                linkedOriginalPath: source.path
            )
        ]
        let linkPlan = LocalFileImportCoordinator.Plan(
            mode: .link,
            inputs: [.linkedFileURL(source)],
            movableSources: [],
            linkableSources: [source]
        )
        let linkText = await LocalFileImportCoordinator.finish(
            linkPlan,
            created: linkedCreated,
            coordinator: coordinator,
            importedSummary: "已收入「收件箱」(1 项)"
        )
        #expect(linkText == "已收入「收件箱」(1 项)，已连接原文件")
        let linkToast = try #require(coordinator.toasts.last)
        #expect(linkToast.message == linkText)
        #expect(linkToast.iconName == "link")
        #expect(linkToast.tone == .success)
    }

    private func makeDirectory(in parent: URL = FileManager.default.temporaryDirectory, named name: String = UUID().uuidString) throws -> URL {
        let directory = parent.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private func makeFile(in directory: URL, named name: String, contents: String = "fixture") throws -> URL {
        let file = directory.appending(path: name, directoryHint: .notDirectory)
        try Data(contents.utf8).write(to: file)
        return file
    }
}

private final class TrashRecorder: Sendable {
    private let recorded = Mutex<[URL]>([])

    var urls: [URL] { recorded.withLock { $0 } }

    func record(_ url: URL) {
        recorded.withLock { $0.append(url) }
    }
}
