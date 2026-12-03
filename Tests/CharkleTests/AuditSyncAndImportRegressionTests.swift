import Foundation
import Synchronization
import Testing
@testable import CharkleCore

@Suite("Audit Sync, Secondary Target Isolation, Download Writeback & Import Regressions")
struct AuditSyncAndImportRegressionTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSamplePNG(in dir: URL, name: String) throws -> URL {
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a8b8AAAAASUVORK5CYII="
        let data = Data(base64Encoded: pngBase64)!
        let url = dir.appending(path: name)
        try data.write(to: url)
        return url
    }

    /// Forwarding transport wrapper that invokes a callback right when a remote original is downloaded,
    /// allowing deterministic reproduction of user edits saved concurrently while download is in flight.
    private final actor InterceptingDriveTransport: DriveTransport {
        nonisolated let displayName: String
        nonisolated var supportsGlobalChangeFeedFastPath: Bool { false }
        private let inner: any DriveTransport
        private let onDownload: @Sendable (String) async throws -> Void
        private var fired = false

        init(inner: any DriveTransport, onDownload: @escaping @Sendable (String) async throws -> Void) {
            self.inner = inner
            self.displayName = inner.displayName
            self.onDownload = onDownload
        }

        func accountInfo() async throws -> DriveAccountInfo { try await inner.accountInfo() }
        func fetchStartPageToken() async throws -> String { try await inner.fetchStartPageToken() }
        func listChanges(pageToken: String) async throws -> DriveChangePage { try await inner.listChanges(pageToken: pageToken) }
        func findOrCreateFolder(named name: String, parentID: String) async throws -> RemoteDriveFile {
            try await inner.findOrCreateFolder(named: name, parentID: parentID)
        }
        func listFiles(inFolderID folderID: String) async throws -> [RemoteDriveFile] {
            try await inner.listFiles(inFolderID: folderID)
        }
        func downloadData(fileID: String) async throws -> Data { try await inner.downloadData(fileID: fileID) }
        func downloadFile(fileID: String, to destinationURL: URL) async throws {
            try await inner.downloadFile(fileID: fileID, to: destinationURL)
            if !fired {
                fired = true
                try await onDownload(fileID)
            }
        }
        func downloadFile(_ file: RemoteDriveFile, to destinationURL: URL) async throws {
            try await inner.downloadFile(file, to: destinationURL)
            if !fired {
                fired = true
                try await onDownload(file.id)
            }
        }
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
        func resolveFolder(id: String) async throws -> RemoteDriveFile { try await inner.resolveFolder(id: id) }
        func listSharedFolders() async throws -> [RemoteDriveFile] { try await inner.listSharedFolders() }
        func downloadThumbnailData(for file: RemoteDriveFile, maxPixelSize: Int) async throws -> Data? {
            try await inner.downloadThumbnailData(for: file, maxPixelSize: maxPixelSize)
        }
    }

    @Test func joiningOriginalTransferReceivesPriorAndLiveProgress() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try LibraryDatabase()
        let media = try MediaPipeline(directory: directory)
        let drive = DriveSyncEngine(database: database, media: media)
        let remote = InMemoryDriveTransport()
        let bytes = Data(repeating: 7, count: 10)
        let file = try await remote.uploadData(
            bytes, name: "original.png", mimeType: "image/png", parentID: "root", existingFileID: nil
        )
        let asset = AssetRecord(title: "original", fileName: "original.png", driveFileID: file.id)
        try await database.put(asset)

        let (firstSample, didSendFirst) = AsyncStream<Void>.makeStream()
        let (advance, sendNext) = AsyncStream<Void>.makeStream()
        let (finish, finishTransfer) = AsyncStream<Void>.makeStream()
        defer {
            sendNext.finish()
            finishTransfer.finish()
        }
        let transport = InterceptingDriveTransport(inner: remote) { _ in
            OriginalDownloadProgress.reporter?(3, 10)
            didSendFirst.yield()
            didSendFirst.finish()
            var advance = advance.makeAsyncIterator()
            _ = await advance.next()
            OriginalDownloadProgress.reporter?(7, 10)
            var finish = finish.makeAsyncIterator()
            _ = await finish.next()
        }
        // This first consumer does not install a TaskLocal reporter.
        let initial = Task { try await drive.downloadOriginal(for: asset.id, using: transport) }
        var started = firstSample.makeAsyncIterator()
        _ = await started.next()
        let progress = Mutex<[(Int64, Int64?)]>([])
        let joined = Task {
            try await OriginalDownloadProgress.$reporter.withValue({ bytes, total in
                progress.withLock { $0.append((bytes, total)) }
            }) {
                try await drive.downloadOriginal(for: asset.id, using: transport)
            }
        }
        for _ in 0..<200 where progress.withLock({ $0.isEmpty }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(progress.withLock { $0.map(\.0) } == [3])
        sendNext.yield()
        for _ in 0..<200 where progress.withLock({ $0.count < 2 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(progress.withLock { $0.map(\.0) } == [3, 7])
        #expect(progress.withLock { $0.allSatisfy { $0.1 == 10 } })
        finishTransfer.yield()
        let result = try await initial.value
        #expect(try await joined.value == result)
        #expect(try Data(contentsOf: result) == bytes)
    }

    @Test("An original download rejects stale remote bytes without seeding the cache")
    func originalDownloadRejectsAContentHashMismatch() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let remote = InMemoryDriveTransport()
        let engine = try BackendFixture.makeEngine(directory.appending(path: "Library"), transport: remote)
        try await engine.saveSyncConfig(BackendFixture.syncConfig())
        let asset = try #require(try await engine.ingest(
            [.textSnippet(title: "Draft", text: "Expected original", sourceURL: nil)],
            targetFolderID: nil, targetBoardID: nil
        ).first)
        _ = try await engine.syncNow()
        let bound = try #require(try await engine.fetchAsset(id: asset.id))
        let binding = try #require(bound.driveFileID)
        let original = try await engine.originalURL(for: asset.id)
        let originalBytes = try Data(contentsOf: original)
        let media = await engine.media
        try media.removeOriginalEntry(at: original)

        let root = try await remote.findOrCreateFolder(named: "Charkle", parentID: "root")
        let inbox = try await remote.findOrCreateFolder(named: "Inbox", parentID: root.id)
        _ = try await remote.uploadData(Data("New remote bytes".utf8), name: bound.fileName,
                                        mimeType: bound.mimeType, parentID: inbox.id, existingFileID: binding)
        await #expect(throws: DriveTransportError.self) {
            try await engine.originalURL(for: asset.id)
        }
        #expect(engine.cachedOriginalURL(for: bound) == nil)

        _ = try await remote.uploadData(originalBytes, name: bound.fileName, mimeType: bound.mimeType,
                                        parentID: inbox.id, existingFileID: binding)
        let restored = try await engine.originalURL(for: asset.id)
        #expect(try Data(contentsOf: restored) == originalBytes)
    }

    @Test("P0: Retargeting secondary backend from Dir A to Dir B initializes B and never deletes old originals in A")
    func secondaryBackendRootSwitchPreservesOldRootAndInitializesNewRoot() async throws {
        let root = try makeTempDir("charkle-audit-retarget")
        defer { try? FileManager.default.removeItem(at: root) }

        let appDir = root.appending(path: "App")
        let primaryDir = root.appending(path: "Primary")
        let dirA = root.appending(path: "SecondaryA")
        let dirB = root.appending(path: "SecondaryB")
        let sampleDir = root.appending(path: "Input")
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)

        let engine = try LiveCharkleEngine.make(appSupportDirectory: appDir)
        let primary = SyncBackendProfile(
            id: SyncBackendProfile.legacyPrimaryID,
            name: "主目录",
            mode: .localOnly,
            isEnabled: true,
            isPrimary: true,
            localLibraryPath: primaryDir.path
        )
        let secondaryID = UUID()
        var secondary = SyncBackendProfile(
            id: secondaryID,
            name: "副目录",
            mode: .localOnly,
            isEnabled: true,
            isPrimary: false,
            localLibraryPath: dirA.path
        )
        var config = DriveSyncConfig(
            autoSyncIntervalSeconds: 0,
            syncThumbnails: false,
            syncEmbeddings: false,
            backends: [primary, secondary]
        )
        config.synchronizePrimaryFields()
        try await engine.saveSyncConfig(config)

        let fileURL = sampleDir.appending(path: "hero.txt")
        try Data("RETARGET-SAFE-CONTENT".utf8).write(to: fileURL)
        let asset = try #require(try await engine.ingest([.fileURL(fileURL)], targetFolderID: nil, targetBoardID: nil).first)

        // 1. First sync mirrors into SecondaryA
        _ = try await engine.syncNow()
        let fileInA = dirA.appending(path: "Inbox/hero.txt")
        #expect(FileManager.default.fileExists(atPath: fileInA.path))

        // 2. Retarget the SAME secondary backend ID from SecondaryA -> SecondaryB
        secondary.localLibraryPath = dirB.path
        config.backends = [primary, secondary]
        config.synchronizePrimaryFields()
        try await engine.saveSyncConfig(config)

        _ = try await engine.syncNow()
        let fileInB = dirB.appending(path: "Inbox/hero.txt")
        #expect(FileManager.default.fileExists(atPath: fileInB.path))
        #expect(try Data(contentsOf: fileInB) == Data("RETARGET-SAFE-CONTENT".utf8))
        #expect(FileManager.default.fileExists(atPath: fileInA.path))

        // 3. Permanently delete locally and sync -> SecondaryB removes it, SecondaryA MUST preserve its old copy!
        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [asset.id], isTrashed: true))
        try await engine.permanentlyDeleteAssets(ids: [asset.id])
        _ = try await engine.syncNow()

        #expect(!FileManager.default.fileExists(atPath: fileInB.path))
        #expect(FileManager.default.fileExists(atPath: fileInA.path))
        #expect(try Data(contentsOf: fileInA) == Data("RETARGET-SAFE-CONTENT".utf8))
    }

    @Test("P1: Adding an empty secondary replica after primary ops are pruned bootstraps full metadata, UUIDs, clips, and boards")
    func newEmptySecondaryReplicaRestoresExactUUIDsMetadataAndBoards() async throws {
        let root = try makeTempDir("charkle-audit-bootstrap")
        defer { try? FileManager.default.removeItem(at: root) }

        let primaryAppDir = root.appending(path: "App1")
        let restoreAppDir = root.appending(path: "App2")
        let primaryDir = root.appending(path: "Primary")
        let replicaDir = root.appending(path: "Replica")
        let sampleDir = root.appending(path: "Input")
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)

        let engine1 = try LiveCharkleEngine.make(appSupportDirectory: primaryAppDir)
        let primary = SyncBackendProfile(
            id: SyncBackendProfile.legacyPrimaryID,
            name: "主目录",
            mode: .localOnly,
            isEnabled: true,
            isPrimary: true,
            localLibraryPath: primaryDir.path
        )
        var config1 = DriveSyncConfig(
            autoSyncIntervalSeconds: 0,
            syncThumbnails: true,
            syncEmbeddings: false,
            backends: [primary]
        )
        config1.synchronizePrimaryFields()
        try await engine1.saveSyncConfig(config1)

        let folder = try await engine1.createFolder(name: "Lookdev", parentID: nil)
        let videoURL = sampleDir.appending(path: "clip.mp4")
        try Data("FAKE-MP4-BOOTSTRAP-BYTES".utf8).write(to: videoURL)
        let imported = try #require(try await engine1.ingest([.fileURL(videoURL)], targetFolderID: folder.id, targetBoardID: nil).first)
        _ = try await engine1.updateAssets(AssetBatchPatch(
            assetIDs: [imported.id],
            notes: "重要灯光参考",
            rating: 5,
            addTags: ["霓虹", "参考"]
        ))
        _ = try await engine1.upsertVideoClipAnnotation(
            assetID: imported.id,
            input: VideoClipAnnotationInput(startSeconds: 3.0, endSeconds: 9.5, title: "推镜", note: "镜头节奏")
        )
        let board = try await engine1.saveBoard(MoodboardDocument(
            title: "主视觉板",
            nodes: MoodboardCurator.editorialNodes([imported])
        ))

        // Sync primary alone first -> drains & prunes sync_ops completely!
        _ = try await engine1.syncNow()
        let pendingAfterPrimary = try await engine1.database.pendingOpCount()
        #expect(pendingAfterPrimary == 0)

        // Now add a brand-new empty secondary replica after ops were already pruned
        let replica = SyncBackendProfile(
            name: "空副库",
            mode: .localOnly,
            isEnabled: true,
            isPrimary: false,
            localLibraryPath: replicaDir.path
        )
        config1.backends = [primary, replica]
        config1.synchronizePrimaryFields()
        try await engine1.saveSyncConfig(config1)

        _ = try await engine1.syncNow()
        #expect(FileManager.default.fileExists(atPath: replicaDir.appending(path: "Lookdev/clip.mp4").path))

        // Restore into a completely empty second library pointing ONLY at replicaDir
        let engine2 = try LiveCharkleEngine.make(appSupportDirectory: restoreAppDir)
        let restorePrimary = SyncBackendProfile(
            id: SyncBackendProfile.legacyPrimaryID,
            name: "恢复库",
            mode: .localOnly,
            isEnabled: true,
            isPrimary: true,
            localLibraryPath: replicaDir.path
        )
        var config2 = DriveSyncConfig(
            autoSyncIntervalSeconds: 0,
            syncThumbnails: true,
            syncEmbeddings: false,
            backends: [restorePrimary]
        )
        config2.synchronizePrimaryFields()
        try await engine2.saveSyncConfig(config2)

        _ = try await engine2.syncNow()

        let restoredAssets = try await engine2.fetchAssets(matching: FilterCriteria(includeTrashed: false))
        #expect(restoredAssets.count == 1)
        let restored = try #require(restoredAssets.first)
        #expect(restored.id == imported.id)
        #expect(restored.folderID == folder.id)
        #expect(Set(restored.tags) == Set(["霓虹", "参考"]))
        #expect(restored.notes == "重要灯光参考")
        #expect(restored.rating == 5)
        #expect(restored.videoClipAnnotations.count == 1)
        #expect(restored.videoClipAnnotations.first?.title == "推镜")

        let restoredBoard = try #require(try await engine2.fetchBoard(id: board.id))
        #expect(restoredBoard.referencedAssetIDs.contains(imported.id))
    }

    @Test("P1: Remote original download writeback preserves concurrent clip annotations, notes, and tags")
    func remoteDownloadWritebackPreservesConcurrentEdits() async throws {
        let root = try makeTempDir("charkle-audit-writeback")
        defer { try? FileManager.default.removeItem(at: root) }

        let appDir = root.appending(path: "App")
        let sampleDir = root.appending(path: "Input")
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)

        let engine = try LiveCharkleEngine.make(appSupportDirectory: appDir)
        let cloud = InMemoryDriveTransport()
        let syncConfig = DriveSyncConfig(
            mode: .directAPIWithGDirect,
            rootFolderName: "Charkle",
            autoSyncIntervalSeconds: 0,
            syncThumbnails: false,
            syncEmbeddings: false
        )

        let src = sampleDir.appending(path: "clip-source.mp4")
        try Data("VERSION-ONE-MP4".utf8).write(to: src)
        let asset = try #require(try await engine.ingest([.fileURL(src)], targetFolderID: nil, targetBoardID: nil).first)

        // Initial upload so asset is bound to a real remote file ID in InMemoryDriveTransport
        _ = try await engine.driveSync.sync(using: cloud, config: syncConfig)
        let bound = try #require(try await engine.fetchAsset(id: asset.id))
        let remoteID = try #require(bound.driveFileID)

        // Overwrite the remote file directly in cloud so next sync triggers downloadAndPrepareRemoteFile -> persistRemoteMedia
        let rootFolder = try await cloud.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let inboxFolder = try await cloud.findOrCreateFolder(named: "Inbox", parentID: rootFolder.id)
        _ = try await cloud.uploadData(
            Data("VERSION-TWO-LARGER-MP4-CONTENT".utf8),
            name: "clip-source.mp4",
            mimeType: "video/mp4",
            parentID: inboxFolder.id,
            existingFileID: remoteID
        )

        // While the remote file is downloading, concurrently save a clip annotation, notes, and tag!
        let intercepting = InterceptingDriveTransport(inner: cloud) { _ in
            _ = try await engine.updateAssets(AssetBatchPatch(
                assetIDs: [asset.id],
                notes: "下载中刚保存的备注",
                addTags: ["并发标签"]
            ))
            _ = try await engine.upsertVideoClipAnnotation(
                assetID: asset.id,
                input: VideoClipAnnotationInput(startSeconds: 5.0, endSeconds: 12.0, title: "并发片段", note: "不能丢失")
            )
        }

        _ = try await engine.driveSync.sync(using: intercepting, config: syncConfig)

        let after = try #require(try await engine.fetchAsset(id: asset.id))
        #expect(after.notes == "下载中刚保存的备注")
        #expect(after.tags.contains("并发标签"))
        #expect(after.videoClipAnnotations.count == 1)
        #expect(after.videoClipAnnotations.first?.title == "并发片段")
        let cachedURL = try await engine.originalURL(for: after.id)
        #expect(try Data(contentsOf: cachedURL) == Data("VERSION-TWO-LARGER-MP4-CONTENT".utf8))
    }

    @Test("P1: Post-commit cache eviction failure never fails committed import")
    func postCommitEvictionFailureDoesNotFailImport() async throws {
        let root = try makeTempDir("charkle-audit-evict")
        defer { try? FileManager.default.removeItem(at: root) }

        let appDir = root.appending(path: "App")
        let sampleDir = root.appending(path: "Input")
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)

        let engine = try LiveCharkleEngine.make(appSupportDirectory: appDir)
        // Corrupt `cacheBudgetBytes` so `evict()` throws a JSON decoding error AFTER import transaction commits
        try await engine.database.setState("cacheBudgetBytes", "not-an-integer")

        let fileURL = sampleDir.appending(path: "sketch.txt")
        try Data("COMMITTED-PAYLOAD".utf8).write(to: fileURL)

        let imported = try await engine.ingest([.fileURL(fileURL)], targetFolderID: nil, targetBoardID: nil)
        #expect(imported.count == 1)
        let fetched = try await engine.fetchAssets(matching: FilterCriteria(includeTrashed: false))
        #expect(fetched.count == 1)
        #expect(fetched.first?.id == imported[0].id)
    }

    @Test("P1: Partial secondary failure reports failed backend details and keeps global lastSyncedAt accurate")
    func partialSecondaryFailureReportsFailedBackendDetails() async throws {
        let root = try makeTempDir("charkle-audit-partial")
        defer { try? FileManager.default.removeItem(at: root) }

        let appDir = root.appending(path: "App")
        let primaryDir = root.appending(path: "Primary")
        let sampleDir = root.appending(path: "Input")
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)

        let engine = try LiveCharkleEngine.make(appSupportDirectory: appDir)
        let primary = SyncBackendProfile(
            id: SyncBackendProfile.legacyPrimaryID,
            name: "主目录",
            mode: .localOnly,
            isEnabled: true,
            isPrimary: true,
            localLibraryPath: primaryDir.path
        )
        // Secondary configured with a regular file path (not a directory) so its sync fails deterministically in <1ms
        let blockingFile = root.appending(path: "NotADirectory")
        try Data("block".utf8).write(to: blockingFile)
        let brokenSecondary = SyncBackendProfile(
            name: "离线挂载副库",
            mode: .localOnly,
            isEnabled: true,
            isPrimary: false,
            localLibraryPath: blockingFile.path
        )
        var config = DriveSyncConfig(
            autoSyncIntervalSeconds: 0,
            syncThumbnails: false,
            syncEmbeddings: false,
            backends: [primary, brokenSecondary]
        )
        config.synchronizePrimaryFields()
        try await engine.saveSyncConfig(config)

        let fileURL = sampleDir.appending(path: "ref.txt")
        try Data("PARTIAL-SYNC-TEST".utf8).write(to: fileURL)
        _ = try await engine.ingest([.fileURL(fileURL)], targetFolderID: nil, targetBoardID: nil)

        let report = try await engine.syncNow()
        #expect(report.isPartialSuccess)
        #expect(report.failedBackendNames == ["离线挂载副库"])

        let primaryStatus = try #require(report.backendStatuses.first(where: { $0.backendID == primary.id }))
        let secondaryStatus = try #require(report.backendStatuses.first(where: { $0.backendID == brokenSecondary.id }))
        #expect(primaryStatus.lastSyncedAt != nil)
        #expect(primaryStatus.lastError == nil)
        #expect(secondaryStatus.lastSyncedAt == nil)
        #expect(secondaryStatus.lastError != nil)

        // Global lastSyncedAt must NOT claim full sync completed when secondary failed, and lastError must surface it
        let status = await engine.syncStatus()
        #expect(status.lastSyncedAt == nil)
        #expect(status.lastError?.contains("离线挂载副库") == true)

        // Verify SyncAndAIStore & iOS MobileAppStore both consume `report.isPartialSuccess` for user-facing feedback
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let macStore = try String(contentsOf: repoRoot.appending(path: "Sources/CharkleApp/Stores/SyncAndAIStore.swift"), encoding: .utf8)
        let iosStore = try String(contentsOf: repoRoot.appending(path: "ios/CharkleMobile/Stores/MobileAppStore.swift"), encoding: .utf8)
        #expect(macStore.contains("if report.isPartialSuccess"))
        #expect(macStore.contains("部分同步完成"))
        #expect(iosStore.contains("if report.isPartialSuccess"))
        #expect(iosStore.contains("部分同步完成"))
    }
}
