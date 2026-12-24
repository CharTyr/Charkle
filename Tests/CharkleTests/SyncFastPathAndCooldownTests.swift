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

    @Test("A failed conflict download blocks replacement until the remote bytes are recovered")
    func conflictDownloadRetry() async throws {
        let root = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let drive = InMemoryDriveTransport()
        let transport = CountingFastPathTransport(inner: drive)
        let engine = try BackendFixture.makeEngine(root, transport: transport)
        let config = BackendFixture.syncConfig()
        try await engine.saveSyncConfig(config)
        let asset = try #require(try await engine.ingest(
            [.textSnippet(title: "Draft", text: "Original text", sourceURL: nil)], targetFolderID: nil, targetBoardID: nil
        ).first)
        _ = try await engine.syncNow()
        let binding = try #require(try await engine.database.asset(id: asset.id)?.driveFileID)
        let folder = try await drive.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let inbox = try await drive.findOrCreateFolder(named: "Inbox", parentID: folder.id)
        let original = try await engine.originalURL(for: asset.id)
        let localBytes = Data("Local copy".utf8)
        try localBytes.write(to: original)
        let digest = try MediaPipeline.digests(original)
        try await engine.database.transaction { store in
            var edited = try #require(try store.asset(id: asset.id))
            edited.contentHash = digest.sha256
            edited.fileSizeBytes = digest.bytes
            _ = try store.saveAssetLocally(edited)
        }
        let remoteBytes = Data("Remote copy".utf8)
        _ = try await drive.uploadData(
            remoteBytes, name: asset.fileName, mimeType: asset.mimeType, parentID: inbox.id, existingFileID: binding
        )
        transport.beforeDownload.withLock {
            $0 = { id in
                if id == binding { throw DriveTransportError.httpError(statusCode: 503, message: "temporary") }
            }
        }

        await #expect(throws: LibraryDatabaseError.self) { try await engine.syncNow() }
        #expect(try await drive.downloadData(fileID: binding) == remoteBytes)
        #expect(try Data(contentsOf: original) == localBytes)
        #expect(try await engine.database.pendingContentAssetIDs() == [asset.id])

        transport.beforeDownload.withLock { $0 = nil }
        let retry = try await engine.syncNow()
        let conflict = try #require(retry.contentConflicts.first)
        let copy = try #require(try await engine.database.asset(id: conflict.conflictID))
        let copyDriveID = try #require(copy.driveFileID)
        let updatedPrimaryID = try #require(try await engine.database.asset(id: asset.id)?.driveFileID)
        #expect(try await drive.downloadData(fileID: copyDriveID) == remoteBytes)
        #expect(try await drive.downloadData(fileID: updatedPrimaryID) == localBytes)
        #expect(try await drive.listFiles(inFolderID: inbox.id).count == 2)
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
        #expect(appEntry.contains("syncAndAI.syncStatus.lastSyncedAt"))
    }

    @Test("Reconcile non-projecting ops do not truncate publishable tail or strand upload bindings")
    func reconcileNonProjectingOpsDoNotTruncatePublishableTailOrStrandBindings() async throws {
        let cloud = InMemoryDriveTransport()
        let dirA = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dirA) }
        let engineA = try BackendFixture.makeEngine(dirA, transport: cloud)
        let cfg = BackendFixture.syncConfig()
        try await engineA.saveSyncConfig(cfg)

        // 1. Seed one already-synced asset so we can rename it remotely in Google Drive.
        let existingArt = try BackendFixture.artwork("#0A141E")
        let existing = try await engineA.ingest(
            [.imageData(existingArt, suggestedName: "existing.png", sourceURL: nil)],
            targetFolderID: nil,
            targetBoardID: nil
        )[0]
        _ = try await engineA.syncNow()
        #expect(try await engineA.database.pendingOpCount() == 0)
        let existingBound = try await engineA.database.asset(id: existing.id)
        let existingDriveID = try #require(existingBound?.driveFileID)

        // 2. Simultaneously create 6 pending local assets AND mutate remote Drive directly:
        //    - Rename `existing.png` -> `renamed_remote.png` (reconcile `projectLocation: false`)
        //    - Drop 3 brand-new remote images into `Charkle/Inbox/` (reconcile `projectLocation: false`)
        //    Both append `projectLocation == false` ops AFTER `cutoff` and BEFORE `uploadPhysical`
        //    writes the 6 new assets' `driveFileID` bindings.
        var localIDs: [UUID] = []
        let palette = ["#32508C", "#46508C", "#5A508C", "#6E508C", "#82508C", "#96508C"]
        for (idx, hex) in palette.enumerated() {
            let art = try BackendFixture.artwork(hex)
            let created = try await engineA.ingest(
                [.imageData(art, suggestedName: "local_\(idx).png", sourceURL: nil)],
                targetFolderID: nil,
                targetBoardID: nil
            )[0]
            localIDs.append(created.id)
        }
        #expect(try await engineA.database.pendingOpCount() >= 6)

        let root = try await cloud.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let inbox = try await cloud.findOrCreateFolder(named: "Inbox", parentID: root.id)
        _ = try await cloud.moveFile(
            fileID: existingDriveID,
            fromParentID: inbox.id,
            toParentID: inbox.id,
            newName: "renamed_remote.png"
        )
        for (idx, hex) in ["#C8283C", "#C8463C", "#C8643C"].enumerated() {
            let art = try BackendFixture.artwork(hex)
            _ = try await cloud.uploadData(
                art,
                name: "remote_new_\(idx).png",
                mimeType: "image/png",
                parentID: inbox.id,
                existingFileID: nil
            )
        }

        // 3. A single `syncNow()` must drain EVERY original op, EVERY reconcile op, AND EVERY upload binding.
        let report = try await engineA.syncNow()
        #expect(report.discoveredRemoteAssets == 3)
        #expect(try await engineA.database.pendingOpCount() == 0)
        #expect(await engineA.syncStatus().pendingOpCount == 0)

        for id in localIDs {
            let fetched = try await engineA.database.asset(id: id)
            #expect(fetched?.driveFileID != nil)
        }

        // 4. A fresh second device syncing from the same cloud sees all 10 assets cleanly.
        let dirB = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dirB) }
        let engineB = try BackendFixture.makeEngine(dirB, transport: cloud)
        try await engineB.saveSyncConfig(cfg)
        _ = try await engineB.syncNow()

        let allB = try await engineB.fetchAssets(matching: FilterCriteria())
        #expect(allB.count == 10)
        #expect(try await engineB.database.pendingOpCount() == 0)
    }

    private final class MidUploadInjectingTransport: DriveTransport, @unchecked Sendable {
        let displayName = "Google Drive API v3 (MidUpload Spy)"
        var supportsGlobalChangeFeedFastPath: Bool { true }

        private let inner: InMemoryDriveTransport
        private let state = Mutex<(didInject: Bool, engine: LiveCharkleEngine?)>((false, nil))

        init(inner: InMemoryDriveTransport) {
            self.inner = inner
        }

        func attach(engine: LiveCharkleEngine?) {
            state.withLock { $0.engine = engine }
        }

        func accountInfo() async throws -> DriveAccountInfo { await inner.accountInfo() }
        func fetchStartPageToken() async throws -> String { await inner.fetchStartPageToken() }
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
        }
        func uploadData(_ data: Data, name: String, mimeType: String, parentID: String, existingFileID: String?) async throws -> RemoteDriveFile {
            try await inner.uploadData(data, name: name, mimeType: mimeType, parentID: parentID, existingFileID: existingFileID)
        }
        func uploadFile(from localURL: URL, name: String, mimeType: String, parentID: String, existingFileID: String?) async throws -> RemoteDriveFile {
            let uploaded = try await inner.uploadFile(from: localURL, name: name, mimeType: mimeType, parentID: parentID, existingFileID: existingFileID)
            let targetEngine: LiveCharkleEngine? = state.withLock { s in
                guard !s.didInject else { return nil }
                s.didInject = true
                return s.engine
            }
            if let engine = targetEngine {
                let art = try BackendFixture.artwork("#0CDC5A")
                _ = try await engine.ingest(
                    [.imageData(art, suggestedName: "concurrent_mid_upload.png", sourceURL: nil)],
                    targetFolderID: nil,
                    targetBoardID: nil
                )
            }
            return uploaded
        }
        func moveFile(fileID: String, fromParentID: String?, toParentID: String, newName: String?) async throws -> RemoteDriveFile {
            try await inner.moveFile(fileID: fileID, fromParentID: fromParentID, toParentID: toParentID, newName: newName)
        }
        func trashFile(fileID: String) async throws { try await inner.trashFile(fileID: fileID) }
    }

    @Test("Follow-up drain pass uploads concurrent projecting asset recorded mid-upload")
    func followUpDrainUploadsConcurrentProjectingAssetRecordedMidUpload() async throws {
        let cloud = InMemoryDriveTransport()
        let spy = MidUploadInjectingTransport(inner: cloud)
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = try BackendFixture.makeEngine(dir, transport: spy)
        spy.attach(engine: engine)
        defer { spy.attach(engine: nil) }

        try await engine.saveSyncConfig(BackendFixture.syncConfig())

        let art = try BackendFixture.artwork("#5A28C8")
        _ = try await engine.ingest(
            [.imageData(art, suggestedName: "initial_before_sync.png", sourceURL: nil)],
            targetFolderID: nil,
            targetBoardID: nil
        )

        // A single `syncNow()` must run a bounded follow-up pass so the mid-upload import
        // is also uploaded and `pendingOpCount` converges cleanly to 0.
        _ = try await engine.syncNow()
        #expect(try await engine.database.pendingOpCount() == 0)
        let assets = try await engine.fetchAssets(matching: FilterCriteria())
        #expect(assets.count == 2)
        #expect(assets.allSatisfy { $0.driveFileID != nil })
    }

    private struct OfflineFailingTransport: DriveTransport {
        let displayName = "Offline Transport"
        func accountInfo() async throws -> DriveAccountInfo { throw DriveTransportError.httpError(statusCode: 503, message: "simulated offline") }
        func fetchStartPageToken() async throws -> String { throw DriveTransportError.httpError(statusCode: 503, message: "simulated offline") }
        func listChanges(pageToken: String) async throws -> DriveChangePage { throw DriveTransportError.httpError(statusCode: 503, message: "simulated offline") }
        func findOrCreateFolder(named name: String, parentID: String) async throws -> RemoteDriveFile { throw DriveTransportError.httpError(statusCode: 503, message: "simulated offline") }
        func listFiles(inFolderID folderID: String) async throws -> [RemoteDriveFile] { throw DriveTransportError.httpError(statusCode: 503, message: "simulated offline") }
        func downloadData(fileID: String) async throws -> Data { throw DriveTransportError.httpError(statusCode: 503, message: "simulated offline") }
        func downloadFile(fileID: String, to destinationURL: URL) async throws { throw DriveTransportError.httpError(statusCode: 503, message: "simulated offline") }
        func uploadData(_ data: Data, name: String, mimeType: String, parentID: String, existingFileID: String?) async throws -> RemoteDriveFile { throw DriveTransportError.httpError(statusCode: 503, message: "simulated offline") }
        func uploadFile(from localURL: URL, name: String, mimeType: String, parentID: String, existingFileID: String?) async throws -> RemoteDriveFile { throw DriveTransportError.httpError(statusCode: 503, message: "simulated offline") }
        func moveFile(fileID: String, fromParentID: String?, toParentID: String, newName: String?) async throws -> RemoteDriveFile { throw DriveTransportError.httpError(statusCode: 503, message: "simulated offline") }
        func trashFile(fileID: String) async throws { throw DriveTransportError.httpError(statusCode: 503, message: "simulated offline") }
    }

    @Test("Quiet background sync errors preserve idle phase without overwriting lastError")
    func quietBackgroundSyncErrorsPreserveIdlePhaseWithoutOverwritingLastError() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = try BackendFixture.makeEngine(dir, transport: OfflineFailingTransport())
        try await engine.saveSyncConfig(BackendFixture.syncConfig())

        let art = try BackendFixture.artwork("#336699")
        _ = try await engine.ingest(
            [.imageData(art, suggestedName: "offline_pending.png", sourceURL: nil)],
            targetFolderID: nil,
            targetBoardID: nil
        )

        var didThrow = false
        do {
            _ = try await engine.syncNow(background: true)
        } catch {
            didThrow = true
        }
        #expect(didThrow)
        let status = await engine.syncStatus()
        #expect(status.phase == .idle)
        #expect(status.lastError == nil)
        #expect(status.pendingOpCount == 1)
    }
}
