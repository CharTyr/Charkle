import AppKit
import ImageIO
import Testing
@testable import CharkleApp
@testable import CharkleCanvas
@testable import CharkleCore

@MainActor
@Suite(.serialized)
struct SubjectCutoutUITests {
    @Test func menuSymbolsExist() throws {
        let photo = AssetRecord(title: "图像", fileName: "photo.png")
        let menu = try #require(SubjectCutoutMenu(targetIDs: [photo.id]) { _ in photo })
        let symbols = [SubjectCutoutMenu.symbol] + menu.actions.map(\.symbol)
        #expect(symbols == ["person.and.background.dotted", "plus.square.on.square", "doc.on.doc", "square.stack.3d.up", "crop"])
        for symbol in symbols {
            #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "Missing symbol \(symbol)")
        }
    }

    @Test func menuVisibilityLabelsAndOrder() throws {
        let photo = AssetRecord(title: "图片", fileName: "a.png")
        let photo2 = AssetRecord(title: "图片", fileName: "b.jpg")
        let video = AssetRecord(title: "视频", fileName: "clip.mp4", mediaKind: .video)
        let trash = AssetRecord(title: "废纸篓", fileName: "photo.png", isTrashed: true)
        let assets = Dictionary(uniqueKeysWithValues: [photo, photo2, video, trash].map { ($0.id, $0) })
        func menu(_ targets: [AssetRecord], copyFirst: Bool = false) -> SubjectCutoutMenu? {
            SubjectCutoutMenu(targetIDs: targets.map(\.id), copyFirst: copyFirst) { assets[$0] }
        }

        let single = try #require(menu([photo]))
        let nativeMenu = single.appKitItem(makeItem: { title, _, _ in
            NSMenuItem(title: title, action: nil, keyEquivalent: "")
        }, perform: { _ in })
        let entries = try #require(nativeMenu.submenu?.items)
        #expect(nativeMenu.title == "提取主体")
        #expect(entries.map { $0.isSeparatorItem ? "分隔线" : $0.title } == [
            "存为新素材", "拷贝透明主体", "分隔线", "存为新版本", "存为新素材（保留原画幅）"
        ])
        #expect(menu([photo], copyFirst: true)?.actions.map(\.mode) == [
            .copyToPasteboard, .standaloneTrimmed, .newVersion, .standaloneFullCanvas
        ])

        let allPhotos = try #require(menu([photo, photo2]))
        #expect(allPhotos.eligibleIDs == [photo.id, photo2.id])
        #expect(allPhotos.actions.map(\.title) == ["存为新素材（2 项）", "存为新版本（2 项）", "存为新素材（保留原画幅，2 项）"])
        let mixed = try #require(menu([video, photo]))
        #expect(mixed.eligibleIDs == [photo.id])
        #expect(mixed.actions.map(\.title) == ["存为新素材（1 张图片）", "存为新版本（1 张图片）", "存为新素材（保留原画幅，1 张图片）"])
        #expect(menu([video]) == nil)
        #expect(menu([trash]) == nil)
        #expect(menu([video, trash]) == nil)
        #expect(([nativeMenu.title] + [single, allPhotos, mixed].flatMap { $0.actions.map(\.title) }).allSatisfy { !$0.contains("·") })
    }

    @Test func assetContextMenuKeepsRecognitionWithCutoutSubmenu() throws {
        let photo = AssetRecord(title: "图片", fileName: "photo.png")
        let cutout = try #require(SubjectCutoutMenu(targetIDs: [photo.id]) { _ in photo })
        let cutoutItem = cutout.appKitItem(makeItem: { title, _, _ in
            NSMenuItem(title: title, action: nil, keyEquivalent: "")
        }, perform: { _ in })
        let stageMenu = NSMenu()
        stageMenu.addItem(cutoutItem)
        #expect(!MainWindowView.isAssetContextMenu(stageMenu))

        let galleryMenu = NSMenu()
        for title in ["快速预览", "加入情绪板", "版本", "更多操作"] {
            galleryMenu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }
        stageMenu.removeItem(cutoutItem)
        galleryMenu.insertItem(cutoutItem, at: 3)
        #expect(MainWindowView.isAssetContextMenu(galleryMenu))
        let submenu = try #require(cutoutItem.submenu)
        #expect(!MainWindowView.isAssetContextMenu(submenu))
    }

    @Test func clipboardWritesTransparentPNGWithoutRefreshing() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = try await fixture.install(Self.picture(), name: "mug.png")
        let other = try await fixture.install(Self.picture(solid: true), name: "solid.png")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let store = await fixture.library(pasteboard: pasteboard)
        let generation = store.fullRefreshGeneration

        let outcome = await store.extractSubjectCutouts(ids: [source.id], mode: .copyToPasteboard)
        #expect(outcome.succeededCount == 1 && outcome.createdAssets.isEmpty)
        #expect(outcome.toast.message == "已拷贝透明主体" && outcome.toast.tone == .success)
        #expect(store.fullRefreshGeneration == generation)
        #expect(Set(store.allAssetsByID.keys) == [source.id, other.id])
        let items = try #require(pasteboard.pasteboardItems)
        #expect(items.count == 1 && items.first?.types == [.png])
        let bytes = try #require(pasteboard.data(forType: .png))
        let decoder = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(decoder, 0, nil))
        #expect(MediaArtwork.hasTransparency(image))
        #expect(!store.isExtractingSubjectCutouts)
    }

    @Test func mixedBatchRefreshesOnceAndInsertsAfterSourcesInCustomOrder() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let picture = try Self.picture()
        let first = try await fixture.install(picture, name: "first.png")
        let second = try await fixture.install(picture, name: "second.png")
        let video = AssetRecord(title: "视频", fileName: "clip.mov", mediaKind: .video)
        try await fixture.database.put(video)
        let keys = ["com.charkle.customAssetOrder.v1", "com.charkle.gallerySortOrder.v1"]
        let oldDefaults = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, oldDefaults) { UserDefaults.standard.set(value, forKey: key) }
        }
        let store = await fixture.library()
        await store.restoreCustomSortState(order: [first.id, video.id, second.id], sortBy: .custom)
        let generation = store.fullRefreshGeneration

        let outcome = await store.extractSubjectCutouts(ids: [second.id, video.id, first.id], mode: .standaloneTrimmed)
        #expect(outcome.totalRequested == 3 && outcome.eligibleCount == 2 && outcome.skippedUnsupportedCount == 1)
        #expect(outcome.succeededCount == 2 && outcome.failedCount == 0)
        #expect(outcome.toast.message == "已提取 2 项透明主体（已跳过 1 项非静态图片）")
        #expect(outcome.toast.tone == .success)
        #expect(store.fullRefreshGeneration == generation + 1)
        let createdSecond = try #require(outcome.createdAssets.first)
        let createdFirst = try #require(outcome.createdAssets.last)
        #expect(createdSecond.title == second.title + "（主体）")
        #expect(createdFirst.title == first.title + "（主体）")
        #expect(store.assets.map(\.id) == [first.id, createdFirst.id, video.id, second.id, createdSecond.id])
        #expect(!store.isExtractingSubjectCutouts)
    }

    @Test func solidImageAndUnavailableOriginalHaveSeparateCounts() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let solid = try await fixture.install(Self.picture(solid: true), name: "solid.png")
        let missing = AssetRecord(title: "原文件缺失", fileName: "missing.png")
        let video = AssetRecord(title: "视频", fileName: "clip.mp4", mediaKind: .video)
        try await fixture.database.put(missing)
        try await fixture.database.put(video)
        let store = await fixture.library()
        let generation = store.fullRefreshGeneration

        let single = await store.extractSubjectCutouts(ids: [solid.id], mode: .standaloneFullCanvas)
        #expect(single.noSubjectCount == 1 && single.succeededCount == 0 && single.failedCount == 0)
        #expect(single.toast.message == "未识别到清晰主体，未生成新素材" && single.toast.tone == .warning)
        let batch = await store.extractSubjectCutouts(ids: [solid.id, missing.id, video.id], mode: .standaloneFullCanvas)
        #expect(batch.noSubjectCount == 1 && batch.sourceUnavailableCount == 1 && batch.skippedUnsupportedCount == 1)
        #expect(batch.failedCount == 0 && batch.createdAssets.isEmpty)
        #expect(batch.toast.message == "已提取 0 项透明主体；1 项未识别到清晰主体；1 项原文件不可用；已跳过 1 项非静态图片")
        #expect(batch.toast.tone == .warning)
        #expect(![single.toast.message, batch.toast.message].contains { $0.contains("·") })
        #expect(store.fullRefreshGeneration == generation)
        #expect(store.originalDownloads.batches.last?.items.first?.canRetryDownload == true)
    }

    @Test func cloudCutoutsStreamAndCancellationRefreshesOnlyCommittedWork() async throws {
        let remote = InMemoryDriveTransport()
        let png = try Self.picture()
        let readyRemote = try await remote.uploadData(png, name: "ready.png", mimeType: "image/png", parentID: "root", existingFileID: nil)
        let blockedRemote = try await remote.uploadData(png, name: "waiting.png", mimeType: "image/png", parentID: "root", existingFileID: nil)
        let (gate, releaseGate) = AsyncStream<Void>.makeStream()
        defer { releaseGate.finish() }
        let fixture = try Fixture(transport: SuspendedOriginalTransport(inner: remote, blockedID: blockedRemote.id, gate: gate))
        defer { fixture.remove() }
        try await fixture.engine.saveSyncConfig(BackendFixture.syncConfig())
        let local = try await fixture.install(png, name: "local.png")
        let ready = try await fixture.install(png, name: "ready.png", remoteID: readyRemote.id)
        let blocked = try await fixture.install(png, name: "waiting.png", remoteID: blockedRemote.id)
        let store = await fixture.library()
        let generation = store.fullRefreshGeneration
        let task = Task { await store.extractSubjectCutouts(ids: [blocked.id, local.id, ready.id], mode: .standaloneFullCanvas) }
        defer { task.cancel() }

        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while store.cutoutCompletedCount < 2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(store.cutoutCompletedCount == 2)
        #expect(store.cutoutTotalCount == 3 && store.fullRefreshGeneration == generation)
        let request = try #require(store.subjectCutoutDownload)
        let waitingTicket = try #require(request.tickets[blocked.id])
        #expect(store.originalDownloads.batches.first?.source == .subjectCutout)
        #expect(request.tickets[ready.id]?.downloadState == .completed)
        #expect(waitingTicket.downloadState == .inProgress)
        let busy = await store.extractSubjectCutouts(ids: [local.id], mode: .standaloneTrimmed)
        #expect(busy.toast.message == "正在提取主体，请等待当前任务完成")

        store.cancelSubjectCutouts()
        #expect(waitingTicket.downloadState == .cancelled)
        let outcome = await task.value
        #expect(outcome.cancelled && outcome.succeededCount == 2 && outcome.failedCount == 0)
        #expect(outcome.createdAssets.map(\.title) == [local.title + "（主体）", ready.title + "（主体）"])
        #expect(outcome.toast.message == "已停止提取主体（已完成 2/3 项）")
        #expect(store.fullRefreshGeneration == generation + 1)
        #expect(!store.isExtractingSubjectCutouts && store.cutoutAssetIDs.isEmpty)
        #expect(store.cutoutCompletedCount == 0 && store.cutoutTotalCount == 0)
        #expect(store.subjectCutoutTask == nil && store.subjectCutoutDownload == nil)
    }

    @Test(arguments: [false, true])
    func quickLookShowsNewVersionUnlessPrimaryIsPinned(pinned: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = try await fixture.install(Self.picture(), name: "preview.png")
        if pinned {
            _ = try await fixture.engine.manageVersionStack(.create(assetIDs: [source.id], primaryAssetID: source.id))
        }
        let store = await fixture.library()
        let suiteName = "SubjectCutoutUITests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let coordinator = AppCoordinatorStore(defaults: defaults)
        coordinator.openQuickLook(assetID: source.id, playlist: [source.id])
        store.selectedAssetIDs = [source.id]
        var previewAdvances = 0

        await coordinator.extractSubjectCutouts([source.id], mode: .newVersion, library: store, previewing: source.id) {
            previewAdvances += 1
        }.value

        let created = try #require(store.allAssetsByID.values.first { $0.id != source.id })
        #expect(created.versionStack?.versionNumber == 2)
        let expectedID = pinned ? source.id : created.id
        #expect(coordinator.quickLookAssetID == expectedID && coordinator.quickLookPlaylist == [expectedID])
        #expect(store.selectedAssetIDs == [expectedID])
        #expect(previewAdvances == (pinned ? 0 : 1))
        let message = pinned ? "已存为新版本 (v2)（主版本保持锁定）" : "已将透明主体存为新版本 (v2)"
        #expect(coordinator.toasts.last?.message == message && coordinator.toasts.last?.tone == .success)

        let cutout = await store.extractSubjectCutouts(ids: [source.id, created.id, source.id], mode: .standaloneTrimmed)
        #expect(cutout.eligibleCount == 1 && cutout.skippedUnsupportedCount == 0 && cutout.succeededCount == 1)
    }

    private struct Fixture {
        let root: URL
        let database: LibraryDatabase
        let media: MediaPipeline
        let engine: LiveCharkleEngine

        init(transport: (any DriveTransport)? = nil) throws {
            root = try BackendFixture.directory()
            database = try LibraryDatabase()
            media = try MediaPipeline(directory: root)
            engine = LiveCharkleEngine(database: database, media: media, transport: transport)
        }

        func install(_ data: Data, name: String, remoteID: String? = nil) async throws -> AssetRecord {
            var asset = try await media.ingest(.imageData(data, suggestedName: name, sourceURL: nil), folderID: nil).asset
            if let remoteID {
                asset.driveFileID = remoteID
                asset.isLocalOriginalCached = false
                let original = try #require(media.cachedOriginal(for: asset))
                try media.removeOriginalEntry(at: original)
            }
            try await database.put(asset)
            return asset
        }

        @MainActor func library(pasteboard: NSPasteboard = .general) async -> LibraryStore {
            let store = LibraryStore(
                engine: engine,
                notificationCenter: NotificationCenter(),
                cutoutPasteboard: pasteboard
            )
            await store.refreshAll()
            return store
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    private static func picture(solid: Bool = false) throws -> Data {
        let context = try #require(MediaArtwork.context(width: 440, height: 360))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 440, height: 360))
        if !solid {
            let red = CGColor(red: 0.84, green: 0.08, blue: 0.13, alpha: 1)
            context.setStrokeColor(red)
            context.setLineWidth(20)
            context.strokeEllipse(in: CGRect(x: 237, y: 139, width: 67, height: 83))
            context.setFillColor(red)
            context.fill(CGRect(x: 119, y: 119, width: 142, height: 130))
            context.fillEllipse(in: CGRect(x: 119, y: 102, width: 142, height: 39))
            context.setFillColor(CGColor(red: 0.98, green: 0.28, blue: 0.29, alpha: 1))
            context.fillEllipse(in: CGRect(x: 119, y: 228, width: 142, height: 39))
            context.setFillColor(CGColor(red: 0.62, green: 0.09, blue: 0.12, alpha: 1))
            context.fillEllipse(in: CGRect(x: 129, y: 233, width: 122, height: 26))
        }
        let image = try #require(context.makeImage())
        return try #require(MediaArtwork.encode(image, type: .png))
    }
}

private struct SuspendedOriginalTransport: DriveTransport {
    let inner: InMemoryDriveTransport
    let blockedID: String
    let gate: AsyncStream<Void>
    var displayName: String { inner.displayName }

    func downloadFile(fileID: String, to destinationURL: URL) async throws {
        if fileID == blockedID {
            var iterator = gate.makeAsyncIterator()
            _ = await iterator.next()
        }
        try Task.checkCancellation()
        try await inner.downloadFile(fileID: fileID, to: destinationURL)
    }

    func accountInfo() async throws -> DriveAccountInfo { await inner.accountInfo() }
    func fetchStartPageToken() async throws -> String { await inner.fetchStartPageToken() }
    func listChanges(pageToken: String) async throws -> DriveChangePage { try await inner.listChanges(pageToken: pageToken) }
    func findOrCreateFolder(named name: String, parentID: String) async throws -> RemoteDriveFile {
        try await inner.findOrCreateFolder(named: name, parentID: parentID)
    }
    func listFiles(inFolderID folderID: String) async throws -> [RemoteDriveFile] { try await inner.listFiles(inFolderID: folderID) }
    func downloadData(fileID: String) async throws -> Data { try await inner.downloadData(fileID: fileID) }
    func uploadData(_ data: Data, name: String, mimeType: String, parentID: String, existingFileID: String?) async throws -> RemoteDriveFile {
        try await inner.uploadData(data, name: name, mimeType: mimeType, parentID: parentID, existingFileID: existingFileID)
    }
    func uploadFile(from localURL: URL, name: String, mimeType: String, parentID: String, existingFileID: String?) async throws -> RemoteDriveFile {
        try await inner.uploadFile(from: localURL, name: name, mimeType: mimeType, parentID: parentID, existingFileID: existingFileID)
    }
    func moveFile(fileID: String, fromParentID: String?, toParentID: String, newName: String?) async throws -> RemoteDriveFile {
        try await inner.moveFile(fileID: fileID, fromParentID: fromParentID, toParentID: toParentID, newName: newName)
    }
    func trashFile(fileID: String) async throws { try await inner.trashFile(fileID: fileID) }
}
