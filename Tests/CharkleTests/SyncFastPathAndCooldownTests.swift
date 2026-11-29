import Foundation
import Synchronization
import Testing
@testable import CharkleCore

@Suite("Sync Fast-Path No-Op, Silent Polling & Unified Cooldown Tests")
struct SyncFastPathAndCooldownTests {

    private final class CountingFastPathTransport: DriveTransport, @unchecked Sendable {
        struct Counts: Sendable {
            var accountInfo: Int = 0
            var listFiles: Int = 0
            var listChanges: Int = 0
        }

        let displayName = "Google Drive API v3 (FastPath Spy \(UUID().uuidString.prefix(8)))"
        var supportsGlobalChangeFeedFastPath: Bool { true }

        private let inner: InMemoryDriveTransport
        private let counts = Mutex(Counts())
        let beforeChanges = Mutex<(@Sendable () async throws -> Void)?>(nil)
        let beforeDownload = Mutex<(@Sendable (String) async throws -> Void)?>(nil)

        init(inner: InMemoryDriveTransport) {
            self.inner = inner
        }

        var snapshot: Counts { counts.withLock { $0 } }

        func resetCounts() {
            counts.withLock { $0 = Counts() }
        }

        func accountInfo() async throws -> DriveAccountInfo {
            counts.withLock { $0.accountInfo += 1 }
            let base = await inner.accountInfo()
            return DriveAccountInfo(
                email: base.email,
                displayName: base.displayName,
                storageUsedBytes: base.storageUsedBytes,
                storageLimitBytes: base.storageLimitBytes,
                source: displayName
            )
        }

        func fetchStartPageToken() async throws -> String {
            await inner.fetchStartPageToken()
        }

        func listChanges(pageToken: String) async throws -> DriveChangePage {
            counts.withLock { $0.listChanges += 1 }
            let hook = beforeChanges.withLock { $0 }
            try await hook?()
            return try await inner.listChanges(pageToken: pageToken)
        }

        func findOrCreateFolder(named name: String, parentID: String) async throws -> RemoteDriveFile {
            try await inner.findOrCreateFolder(named: name, parentID: parentID)
        }

        func listFiles(inFolderID folderID: String) async throws -> [RemoteDriveFile] {
            counts.withLock { $0.listFiles += 1 }
            return try await inner.listFiles(inFolderID: folderID)
        }

        func downloadData(fileID: String) async throws -> Data {
            try await inner.downloadData(fileID: fileID)
        }

        func downloadFile(fileID: String, to destinationURL: URL) async throws {
            let hook = beforeDownload.withLock { $0 }
            try await hook?(fileID)
            try await inner.downloadFile(fileID: fileID, to: destinationURL)
        }

        func uploadData(
            _ data: Data,
            name: String,
            mimeType: String,
            parentID: String,
            existingFileID: String?
        ) async throws -> RemoteDriveFile {
            try await inner.uploadData(data, name: name, mimeType: mimeType, parentID: parentID, existingFileID: existingFileID)
        }

        func uploadFile(
            from localURL: URL,
            name: String,
            mimeType: String,
            parentID: String,
            existingFileID: String?
        ) async throws -> RemoteDriveFile {
            try await inner.uploadFile(from: localURL, name: name, mimeType: mimeType, parentID: parentID, existingFileID: existingFileID)
        }

        func moveFile(
            fileID: String,
            fromParentID: String?,
            toParentID: String,
            newName: String?
        ) async throws -> RemoteDriveFile {
            try await inner.moveFile(fileID: fileID, fromParentID: fromParentID, toParentID: toParentID, newName: newName)
        }

        func trashFile(fileID: String) async throws {
            try await inner.trashFile(fileID: fileID)
        }

        func resolveFolder(id: String) async throws -> RemoteDriveFile {
            try await inner.resolveFolder(id: id)
        }

        func listSharedFolders() async throws -> [RemoteDriveFile] {
            try await inner.listSharedFolders()
        }

        func downloadThumbnailData(for file: RemoteDriveFile, maxPixelSize: Int) async throws -> Data? {
            try await inner.downloadThumbnailData(for: file, maxPixelSize: maxPixelSize)
        }
    }

    @Test("Incremental sync retries an unchanged failed download and only acknowledges published edits")
    func retryAndConcurrentEdit() async throws {
        let root = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let drive = InMemoryDriveTransport()
        let transport = CountingFastPathTransport(inner: drive)
        let engine = try BackendFixture.makeEngine(root, transport: transport)
        var config = BackendFixture.syncConfig()
        config.syncThumbnails = false
        let backendID = UUID()
        let options = SyncExecutionOptions(backendID: backendID, deferOpPruning: true)
        _ = try await engine.driveSync.sync(using: transport, config: config, options: options)
        let folder = try await drive.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let inbox = try await drive.findOrCreateFolder(named: "Inbox", parentID: folder.id)
        let file = try await drive.uploadData(Data("retry".utf8), name: "retry.txt", mimeType: "text/plain",
                                              parentID: inbox.id, existingFileID: nil)
        let attempts = Mutex(0)
        transport.beforeDownload.withLock {
            $0 = { id in
                guard id == file.id else { return }
                let attempt = attempts.withLock { $0 += 1; return $0 }
                if attempt == 1 {
                    _ = try await engine.createFolder(name: "concurrent", parentID: nil)
                    throw DriveTransportError.httpError(statusCode: 503, message: "temporary")
                }
            }
        }

        let first = try await engine.driveSync.sync(using: transport, config: config, options: options)
        let cursor: Int64? = try await engine.database.state("backend.opCursor." + backendID.uuidString)
        #expect(first.uploadedOps == 0)
        #expect(cursor == nil)
        let second = try await engine.driveSync.sync(using: transport, config: config, options: options)
        #expect(attempts.withLock { $0 } == 2)
        #expect(second.discoveredRemoteAssets == 1)
        #expect(second.uploadedOps > 0)
        #expect(try await drive.listFiles(inFolderID: folder.id).contains { $0.name == "concurrent" })
    }

    @Test("A manual sync waits for a background probe, then reconciles edits added during that probe")
    func manualSyncAfterBackgroundProbe() async throws {
        let root = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let drive = InMemoryDriveTransport()
        let spy = CountingFastPathTransport(inner: drive)
        let engine = try BackendFixture.makeEngine(root, transport: spy)
        try await engine.saveSyncConfig(BackendFixture.syncConfig())
        _ = try await engine.syncNow()
        _ = try await engine.syncNow(background: true)

        let (waiting, entered) = AsyncStream<Void>.makeStream()
        let (release, finishProbe) = AsyncStream<Void>.makeStream()
        spy.beforeChanges.withLock {
            $0 = {
                entered.yield(())
                entered.finish()
                for await _ in release { break }
            }
        }
        let probe = Task {
            defer { entered.finish() }
            return try await engine.syncNow(background: true)
        }
        defer { finishProbe.finish() }
        var waitingIterator = waiting.makeAsyncIterator()
        try #require(await waitingIterator.next() != nil)
        _ = try await engine.createFolder(name: "Added during probe", parentID: nil)
        let manual = Task { try await engine.syncNow() }
        await Task.yield()
        spy.beforeChanges.withLock { $0 = nil }
        finishProbe.finish()
        #expect(try await probe.value.uploadedOps == 0)
        #expect(try await manual.value.uploadedOps > 0)
    }

    @Test("Default auto-sync interval is 300s and foreground cooldown scales cleanly while honoring manual-only mode")
    func intervalDefaultsAndForegroundCooldown() {
        let defaults = DriveSyncConfig()
        #expect(defaults.autoSyncIntervalSeconds == 300)
        #expect(DriveSyncConfig.autoSyncIntervalOptions.map(\.seconds) == [120, 300, 600, 1800, 0])

        #expect(DriveSyncConfig.foregroundSyncCooldownSeconds(for: 0) == nil)
        #expect(DriveSyncConfig.foregroundSyncCooldownSeconds(for: 120) == 120)
        #expect(DriveSyncConfig.foregroundSyncCooldownSeconds(for: 300) == 180)
        #expect(DriveSyncConfig.foregroundSyncCooldownSeconds(for: 600) == 300)
        #expect(DriveSyncConfig.foregroundSyncCooldownSeconds(for: 1800) == 600)
    }

    @Test("Background sync uses single-request Drive fast-path no-op without listing directories or flashing busy UI, then breaks out immediately on remote or local changes")
    func fastPathNoOpSilentProbeAndBreakout() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let inner = InMemoryDriveTransport()
        let spy = CountingFastPathTransport(inner: inner)
        let engine = try BackendFixture.makeEngine(dir, transport: spy)
        try await engine.saveSyncConfig(BackendFixture.syncConfig())

        // Seed one asset and run an initial sync to establish layout + startPageToken.
        let artwork = try BackendFixture.artwork("#2A60E0")
        let created = try await engine.ingest(
            [.imageData(artwork, suggestedName: "studio.png", sourceURL: nil)],
            targetFolderID: nil,
            targetBoardID: nil
        )
        #expect(created.count == 1)
        _ = try await engine.syncNow(background: false)

        // Capture status activity broadcasts strictly belonging to this isolated spy transport.
        let spySource = spy.displayName
        let capturedActiveFlags = Mutex<[Bool]>([])
        let decoder = JSONDecoder()
        let observer = NotificationCenter.default.addObserver(
            forName: CharkleSyncNotifications.didUpdateSyncStatus,
            object: nil,
            queue: nil
        ) { note in
            guard let data = note.userInfo?[CharkleSyncNotifications.statusDataKey] as? Data,
                  let status = try? decoder.decode(SyncStatus.self, from: data),
                  status.account?.source == spySource else { return }
            capturedActiveFlags.withLock { $0.append(status.isSyncing) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // 0. Post-upload settle pass: drains our own Sync-1 upload events from Drive's change feed
        //    to advance `startPageToken`, remaining completely silent in the UI.
        capturedActiveFlags.withLock { $0.removeAll() }
        let settleReport = try await engine.syncNow(background: true)
        let settleActiveFlags = capturedActiveFlags.withLock { $0 }
        #expect(settleReport.uploadedOps == 0)
        #expect(settleReport.downloadedOps == 0)
        #expect(settleReport.discoveredRemoteAssets == 0)
        #expect(settleActiveFlags.allSatisfy { !$0 })

        // 1. Steady-state zero-change background poll -> strictly 1 listChanges call, 0 listFiles,
        //    0 accountInfo, and 0 busy UI phases!
        spy.resetCounts()
        capturedActiveFlags.withLock { $0.removeAll() }
        let noOpReport = try await engine.syncNow(background: true)
        let noOpCounts = spy.snapshot
        let noOpActiveFlags = capturedActiveFlags.withLock { $0 }

        #expect(noOpReport.uploadedOps == 0)
        #expect(noOpReport.downloadedOps == 0)
        #expect(noOpReport.discoveredRemoteAssets == 0)
        #expect(noOpCounts.listChanges == 1)
        #expect(noOpCounts.listFiles == 0)
        #expect(noOpCounts.accountInfo == 0)
        #expect(noOpActiveFlags.allSatisfy { !$0 })

        let unrelated = try await inner.findOrCreateFolder(named: "Unrelated", parentID: DriveFiles.rootID)
        _ = try await inner.uploadData(Data("outside".utf8), name: "outside.txt", mimeType: "text/plain",
                                       parentID: unrelated.id, existingFileID: nil)
        spy.resetCounts()
        let outsideReport = try await engine.syncNow(background: true)
        #expect(outsideReport.discoveredRemoteAssets == 0)
        #expect(spy.snapshot.listChanges == 1)
        #expect(spy.snapshot.listFiles == 0)

        // 2. Remote change appears in Drive -> background poll detects change via listChanges, breaks out,
        //    ingests the new remote file, and reveals live progress.
        let rootFolder = try await inner.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let inboxFolder = try await inner.findOrCreateFolder(named: "Inbox", parentID: rootFolder.id)
        let remoteArt = try BackendFixture.artwork("#E06A2A")
        _ = try await inner.uploadData(remoteArt, name: "remote-drop.png", mimeType: "image/png", parentID: inboxFolder.id, existingFileID: nil)

        spy.resetCounts()
        capturedActiveFlags.withLock { $0.removeAll() }
        let remoteReport = try await engine.syncNow(background: true)
        let remoteActiveFlags = capturedActiveFlags.withLock { $0 }

        #expect(remoteReport.discoveredRemoteAssets == 1)
        #expect(remoteActiveFlags.contains(true))

        // 3. Local mutation (pending op) -> background poll bypasses no-op, uploads op, reveals progress.
        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [created[0].id], addTags: ["fastpath"]))
        spy.resetCounts()
        capturedActiveFlags.withLock { $0.removeAll() }
        let uploadReport = try await engine.syncNow(background: true)
        let uploadActiveFlags = capturedActiveFlags.withLock { $0 }

        #expect(uploadReport.uploadedOps > 0)
        #expect(uploadActiveFlags.contains(true))

        // 4. Subsequent manual sync (`background: false`) still runs full verification & shows live progress.
        spy.resetCounts()
        capturedActiveFlags.withLock { $0.removeAll() }
        _ = try await engine.syncNow(background: false)
        let manualCounts = spy.snapshot
        let manualActiveFlags = capturedActiveFlags.withLock { $0 }

        #expect(manualCounts.listFiles > 0)
        #expect(manualActiveFlags.contains(true))
    }

    @Test("Settings pane exposes auto-sync interval options and CharkleAppEntry shares unified foreground cooldown")
    func settingsAndForegroundWiringContract() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let settings = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/CharkleApp/Views/Settings/SyncSettingsPane.swift"),
            encoding: .utf8
        )
        #expect(settings.contains("自动同步间隔"))
        #expect(settings.contains("DriveSyncConfig.autoSyncIntervalOptions"))

        let appEntry = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/CharkleApp/CharkleAppEntry.swift"),
            encoding: .utf8
        )
        #expect(appEntry.contains("DriveSyncConfig.foregroundSyncCooldownSeconds"))
        #expect(appEntry.contains("self.syncAndAI.syncStatus.lastSyncedAt"))
    }
}
