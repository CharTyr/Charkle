import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import CharkleCore

@Suite("Round 3 Sync Safety Regressions (P0-P3)")
struct SyncSafetyRound3RegressionTests {

    // MARK: - P0: iCloud Drive pending `.deleteAsset(id, driveID: path)` same-path reuse

    @Test("P0: iCloud Drive pending .deleteAsset verifies content hash so a new file C at the same path is preserved and discovered")
    func iCloudPendingDeleteVerifiesHashAndPreservesNewFileAtSamePath() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let iCloudBase = workspace.appending(path: "iCloudBase", directoryHint: .isDirectory)
        let inboxDir = iCloudBase.appending(path: "Charkle/Inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)

        let bytesA = Data("icloud original file A".utf8)
        let bytesC = Data("icloud brand new replacement file C".utf8)
        let digestC = try digestOfData(bytesC, in: workspace, name: "icloud-c.txt")
        let targetPath = inboxDir.appending(path: "foo.txt")
        try bytesA.write(to: targetPath)

        let transport = ICloudDriveTransport(baseDirectory: iCloudBase, rootFolderName: "Charkle")
        let engine = try BackendFixture.makeEngine(workspace.appending(path: "MacA"), transport: transport)
        try await engine.saveSyncConfig(DriveSyncConfig(
            mode: .iCloudDrive,
            rootFolderName: "Charkle",
            iCloudFolderName: "Charkle",
            autoSyncIntervalSeconds: 0,
            syncThumbnails: false,
            syncEmbeddings: false
        ))

        // 1. Discover foo.txt (A), trash and permanently delete it (recording pending `.deleteAsset(id, driveID: icloud-path:...)`).
        _ = try await engine.syncNow()
        let assetA = try #require(
            try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true)).first(where: { $0.fileName == "foo.txt" })
        )
        let icloudID = try #require(assetA.driveFileID)
        #expect(icloudID == ICloudDriveTransport.pathIDPrefix + "Charkle/Inbox/foo.txt")

        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [assetA.id], isTrashed: true))
        try await engine.permanentlyDeleteAssets(ids: [assetA.id])

        // 2. BEFORE syncing the pending delete, place brand-new file C at the exact same iCloud path.
        try bytesC.write(to: targetPath)

        _ = try await engine.syncNow()

        // File C MUST survive intact on disk AND be discovered as a new active asset.
        #expect(FileManager.default.fileExists(atPath: targetPath.path))
        #expect(try Data(contentsOf: targetPath) == bytesC)
        let discoveredC = try #require(
            try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true)).first(where: { $0.fileName == "foo.txt" })
        )
        #expect(discoveredC.id != assetA.id)
        #expect(discoveredC.contentHash == digestC.sha256)
        let lingeringMarker: DeletedDriveMarker? = try await engine.database.state("deleted.drive." + icloudID)
        #expect(lingeringMarker == nil)

        // 3. Deleting C normally (without replacing the file on disk) MUST cleanly delete foo.txt on next sync.
        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [discoveredC.id], isTrashed: true))
        try await engine.permanentlyDeleteAssets(ids: [discoveredC.id])
        _ = try await engine.syncNow()
        #expect(!FileManager.default.fileExists(atPath: targetPath.path))
    }

    // MARK: - P0 & P1-A: WebDAV pending `.deleteAsset` same-path reuse, atomic replace, and `.charkle-replace-*.tmp` filtering

    @Test("P0 & P1-A: WebDAV pending .deleteAsset preserves new file C at same path, atomic replace uses Overwrite: T without DELETE, and ignores .charkle-replace-*.tmp")
    func webdavPendingDeleteAndAtomicReplace() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let host = "webdav-r3-\(UUID().uuidString.lowercased()).test"
        let server = Round3WebDAVServer()
        Round3WebDAVURLProtocol.register(server: server, forHost: host)
        defer { Round3WebDAVURLProtocol.unregister(host: host) }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [Round3WebDAVURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)
        let transport = try WebDAVTransport(
            serverURL: "https://\(host)/dav/",
            username: "tester",
            password: "secret",
            remotePath: "/Charkle",
            session: session
        )

        let bytesA = Data("webdav original file A".utf8)
        let bytesC = Data("webdav brand new file C at same path".utf8)
        let bytesD = Data("webdav atomically replaced content D".utf8)
        let digestC = try digestOfData(bytesC, in: workspace, name: "dav-c.txt")
        let digestD = try digestOfData(bytesD, in: workspace, name: "dav-d.txt")

        server.seedFolder("Charkle/Inbox")
        server.seedFile("Charkle/Inbox/foo.txt", data: bytesA)
        // Plant a crash-leftover staged replacement file to verify WebDAV PROPFIND + reconcile ignore it.
        server.seedFile("Charkle/Inbox/.charkle-replace-deadbeef.tmp", data: Data("leftover".utf8))

        let engine = try BackendFixture.makeEngine(workspace.appending(path: "MacA"), transport: transport)
        try await engine.saveSyncConfig(DriveSyncConfig(
            mode: .webDAV,
            rootFolderName: "Charkle",
            autoSyncIntervalSeconds: 0,
            syncThumbnails: false,
            syncEmbeddings: false
        ))

        // 1. Discover foo.txt (A); crash leftover `.charkle-replace-*.tmp` MUST NOT be imported.
        _ = try await engine.syncNow()
        let initialInbox = try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true))
        #expect(initialInbox.map(\.fileName) == ["foo.txt"])
        let assetA = try #require(initialInbox.first)
        #expect(assetA.driveFileID == "Charkle/Inbox/foo.txt")

        // 2. Permanently delete A locally, then BEFORE syncing replace foo.txt on WebDAV with brand-new C.
        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [assetA.id], isTrashed: true))
        try await engine.permanentlyDeleteAssets(ids: [assetA.id])
        server.seedFile("Charkle/Inbox/foo.txt", data: bytesC)

        _ = try await engine.syncNow()

        // New file C MUST survive on WebDAV and be discovered locally.
        #expect(server.fileData("Charkle/Inbox/foo.txt") == bytesC)
        let discoveredC = try #require(
            try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true)).first(where: { $0.fileName == "foo.txt" })
        )
        #expect(discoveredC.id != assetA.id)
        #expect(discoveredC.contentHash == digestC.sha256)

        // 3. Edit C locally to D and sync -> MUST use atomic `.charkle-replace-*.tmp` + `MOVE Overwrite: T`
        //    WITHOUT calling `DELETE` on `Charkle/Inbox/foo.txt`, preserving `driveFileID`.
        let localC = try await engine.originalURL(for: discoveredC.id)
        try bytesD.write(to: localC)
        try await engine.database.transaction { store in
            var edited = try #require(try store.asset(id: discoveredC.id))
            edited.contentHash = digestD.sha256
            edited.fileSizeBytes = digestD.bytes
            _ = try store.saveAssetLocally(edited)
        }
        server.clearRecordedOperations()
        _ = try await engine.syncNow()

        #expect(server.fileData("Charkle/Inbox/foo.txt") == bytesD)
        let afterReplace = try #require(try await engine.fetchAsset(id: discoveredC.id))
        #expect(afterReplace.driveFileID == "Charkle/Inbox/foo.txt")
        #expect(server.recordedDeletes.contains("Charkle/Inbox/foo.txt") == false)
        #expect(server.recordedMoves.contains(where: {
            $0.source.contains(".charkle-replace-") && $0.destination == "Charkle/Inbox/foo.txt" && $0.overwrite == "T"
        }))
        // Still only 1 asset in Inbox (leftover temp file never imported).
        #expect(try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true)).map(\.fileName) == ["foo.txt"])
    }

    // MARK: - P1-A: Path-based `moveFile` `fileAlreadyExists` contract & atomic `replaceOriginal`

    @Test("P1-A: MountedVolume & iCloud moveFile throw fileAlreadyExists on collision, atomic replace preserves driveFileID, and .charkle-replace-*.tmp is ignored")
    func pathBasedMoveContractAndAtomicReplace() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        // 1. MountedVolumeTransport `moveFile` collision -> `.fileAlreadyExists`, case-only rename succeeds.
        let mountRoot = workspace.appending(path: "Mount", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mountRoot.appending(path: "Charkle/Inbox"), withIntermediateDirectories: true)
        let mounted = MountedVolumeTransport(mountPath: mountRoot.path, rootFolderName: "Charkle", requireDedicatedMount: false)
        let mRoot = try await mounted.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let mInbox = try await mounted.findOrCreateFolder(named: "Inbox", parentID: mRoot.id)
        let mA = try await mounted.uploadData(Data("A".utf8), name: "a.txt", mimeType: "text/plain", parentID: mInbox.id, existingFileID: nil)
        let mB = try await mounted.uploadData(Data("B".utf8), name: "b.txt", mimeType: "text/plain", parentID: mInbox.id, existingFileID: nil)
        let mountedCollision = await #expect(throws: DriveTransportError.self) {
            _ = try await mounted.moveFile(fileID: mA.id, fromParentID: mInbox.id, toParentID: mInbox.id, newName: "b.txt")
        }
        if case .fileAlreadyExists(let name) = mountedCollision {
            #expect(name == "b.txt")
        } else {
            Issue.record("Expected .fileAlreadyExists from MountedVolumeTransport.moveFile, got \(String(describing: mountedCollision))")
        }
        #expect(try await mounted.downloadData(fileID: mB.id) == Data("B".utf8))
        let caseRenamed = try await mounted.moveFile(fileID: mA.id, fromParentID: mInbox.id, toParentID: mInbox.id, newName: "A.txt")
        #expect(caseRenamed.name == "A.txt")

        // 2. ICloudDriveTransport `moveFile` collision -> `.fileAlreadyExists` (NEVER silently overwrites target!).
        let iCloudBase = workspace.appending(path: "iCloud", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: iCloudBase.appending(path: "Charkle/Inbox"), withIntermediateDirectories: true)
        let icloud = ICloudDriveTransport(baseDirectory: iCloudBase, rootFolderName: "Charkle")
        let iRoot = try await icloud.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let iInbox = try await icloud.findOrCreateFolder(named: "Inbox", parentID: iRoot.id)
        let iA = try await icloud.uploadData(Data("iA".utf8), name: "a.txt", mimeType: "text/plain", parentID: iInbox.id, existingFileID: nil)
        let iB = try await icloud.uploadData(Data("iB".utf8), name: "b.txt", mimeType: "text/plain", parentID: iInbox.id, existingFileID: nil)
        let iCloudCollision = await #expect(throws: DriveTransportError.self) {
            _ = try await icloud.moveFile(fileID: iA.id, fromParentID: iInbox.id, toParentID: iInbox.id, newName: "b.txt")
        }
        if case .fileAlreadyExists(let name) = iCloudCollision {
            #expect(name == "b.txt")
        } else {
            Issue.record("Expected .fileAlreadyExists from ICloudDriveTransport.moveFile, got \(String(describing: iCloudCollision))")
        }
        #expect(try await icloud.downloadData(fileID: iB.id) == Data("iB".utf8))

        // 3. Atomic path-based replaceOriginal on iCloud preserves driveFileID and ignores `.charkle-replace-*.tmp` leftovers.
        let crashTemp = iCloudBase.appending(path: "Charkle/Inbox/.charkle-replace-crash.tmp")
        try Data("orphan".utf8).write(to: crashTemp)
        try await icloud.trashFile(fileID: iA.id)

        let engine = try BackendFixture.makeEngine(workspace.appending(path: "iCloudLib"), transport: icloud)
        try await engine.saveSyncConfig(DriveSyncConfig(
            mode: .iCloudDrive,
            rootFolderName: "Charkle",
            iCloudFolderName: "Charkle",
            autoSyncIntervalSeconds: 0,
            syncThumbnails: false,
            syncEmbeddings: false
        ))
        _ = try await engine.syncNow()
        let synced = try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true))
        #expect(synced.map(\.fileName) == ["b.txt"])
        let asset = try #require(synced.first)
        let originalDriveID = try #require(asset.driveFileID)

        let updatedBytes = Data("iB atomically replaced v2".utf8)
        let localURL = try await engine.originalURL(for: asset.id)
        try updatedBytes.write(to: localURL)
        let updatedDigest = try MediaPipeline.digests(localURL)
        try await engine.database.transaction { store in
            var edited = try #require(try store.asset(id: asset.id))
            edited.contentHash = updatedDigest.sha256
            edited.fileSizeBytes = updatedDigest.bytes
            _ = try store.saveAssetLocally(edited)
        }
        _ = try await engine.syncNow()

        let after = try #require(try await engine.fetchAsset(id: asset.id))
        #expect(after.driveFileID == originalDriveID)
        #expect(try await icloud.downloadData(fileID: originalDriveID) == updatedBytes)
        #expect(try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true)).map(\.fileName) == ["b.txt"])
    }

    // MARK: - P1-B (1): ID-based `replaceOriginal` keeps old `id1` intact if `pushOps` fails, then cleans up `id1` on retry

    @Test("P1-B: ID-based replaceOriginal keeps old id1 intact until pushOps succeeds, preventing peer soft-trash window and duplicates on retry")
    func idBasedReplaceDefersOldIDTrashUntilAfterPushOps() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let backing = InMemoryDriveTransport(pageSize: 50)
        let hookA = OpsFailHookDriveTransport(wrapping: backing)

        let macA = try BackendFixture.makeEngine(workspace.appending(path: "MacA"), transport: hookA)
        let macB = try BackendFixture.makeEngine(workspace.appending(path: "MacB"), transport: backing)
        try await macA.saveSyncConfig(BackendFixture.syncConfig())
        try await macB.saveSyncConfig(BackendFixture.syncConfig())

        // 1. Initial sync of document A across MacA & MacB -> bound to id1.
        let asset = try #require(
            try await macA.ingest([.textSnippet(title: "Spec", text: "version A", sourceURL: nil)], targetFolderID: nil, targetBoardID: nil).first
        )
        _ = try await macA.syncNow()
        _ = try await macB.syncNow()
        let id1 = try #require(try await macA.fetchAsset(id: asset.id)?.driveFileID)
        let bytesA = try await backing.downloadData(fileID: id1)

        // 2. Edit locally on MacA to B, inject 503 failure on `pushOps` (`.charkle/ops/ops-*.jsonl`).
        let bytesB = Data("version B after edit".utf8)
        let localURL = try await macA.originalURL(for: asset.id)
        try bytesB.write(to: localURL)
        let digestB = try MediaPipeline.digests(localURL)
        try await macA.database.transaction { store in
            var edited = try #require(try store.asset(id: asset.id))
            edited.contentHash = digestB.sha256
            edited.fileSizeBytes = digestB.bytes
            _ = try store.saveAssetLocally(edited)
        }

        await hookA.setFailOpsUpload(true)
        await #expect(throws: DriveTransportError.self) {
            _ = try await macA.syncNow()
        }

        // CRITICAL: `id2` is uploaded and bound locally, yet `id1` MUST STILL EXIST intact on Drive because `pushOps` failed!
        let id2 = try #require(try await macA.fetchAsset(id: asset.id)?.driveFileID)
        #expect(id2 != id1)
        #expect(try await backing.downloadData(fileID: id1) == bytesA)
        #expect(try await backing.downloadData(fileID: id2) == bytesB)

        // 3. Clear `pushOps` failure and retry sync on MacA -> `pushOps` publishes `id2`, THEN `id1` is trashed cleanly
        //    and MacA does NOT re-discover `id1` as a duplicate asset!
        await hookA.setFailOpsUpload(false)
        _ = try await macA.syncNow()

        let root = try await backing.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let inbox = try await backing.findOrCreateFolder(named: "Inbox", parentID: root.id)
        let inboxFiles = try await backing.listFiles(inFolderID: inbox.id)
        #expect(inboxFiles.map(\.id) == [id2])
        #expect(try await macA.fetchAssets(matching: FilterCriteria(includeTrashed: true)).map(\.id) == [asset.id])

        // 4. MacB syncs -> sees `id2` from `pullOps`, updates seamlessly without soft-trashing or duplicating!
        _ = try await macB.syncNow()
        let peerAssets = try await macB.fetchAssets(matching: FilterCriteria(includeTrashed: true))
        #expect(peerAssets.count == 1)
        #expect(peerAssets[0].id == asset.id)
        #expect(peerAssets[0].isTrashed == false)
        #expect(peerAssets[0].driveFileID == id2)
        #expect(peerAssets[0].contentHash == digestB.sha256)
    }

    // MARK: - P1-B (2): Peer on-demand mode (`storedOriginal == nil && !syncThumbnails`) refreshes thumbnail on ID rotation

    @Test("P1-B: on-demand peer with storedOriginal == nil and syncThumbnails == false refreshes thumbnail when driveFileID rotates")
    func onDemandPeerRefreshesThumbnailWhenDriveFileIDRotates() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let transport = InMemoryDriveTransport(pageSize: 50)
        var config = BackendFixture.syncConfig()
        config.syncThumbnails = false

        let macA = try BackendFixture.makeEngine(workspace.appending(path: "MacA"), transport: transport)
        let macB = try BackendFixture.makeEngine(workspace.appending(path: "MacB"), transport: transport)
        try await macA.saveSyncConfig(config)
        try await macB.saveSyncConfig(config)

        // 1. MacA creates red artwork image A and syncs; MacB syncs and evicts its cached original (keeping only thumbnail A).
        let redArtwork = try BackendFixture.artwork("#E03131")
        let blueArtwork = try BackendFixture.artwork("#1971C2")
        let redFile = workspace.appending(path: "art.png")
        try redArtwork.write(to: redFile)

        let asset = try #require(
            try await macA.ingest([.fileURL(redFile)], targetFolderID: nil, targetBoardID: nil).first
        )
        _ = try await macA.syncNow()
        _ = try await macB.syncNow()

        await macB.setCacheBudgetBytes(0)
        let mediaB = await macB.media
        let assetBInitial = try #require(try await macB.fetchAsset(id: asset.id))
        #expect(mediaB.storedOriginal(for: assetBInitial) == nil)
        let thumbURLB = try #require(mediaB.thumbnailURL(for: asset.id, tier: .grid520))
        let thumbDataA = try Data(contentsOf: thumbURLB)

        // 2. MacA replaces the image in-place with blue artwork B and syncs (rotating driveFileID id1 -> id2).
        let localA = try await macA.originalURL(for: asset.id)
        try blueArtwork.write(to: localA)
        let digestB = try MediaPipeline.digests(localA)
        try await macA.database.transaction { store in
            var edited = try #require(try store.asset(id: asset.id))
            edited.contentHash = digestB.sha256
            edited.fileSizeBytes = digestB.bytes
            _ = try store.saveAssetLocally(edited)
        }
        _ = try await macA.syncNow()
        let id2 = try #require(try await macA.fetchAsset(id: asset.id)?.driveFileID)
        #expect(id2 != assetBInitial.driveFileID)

        // 3. MacB syncs with `syncThumbnails == false` and `storedOriginal == nil` -> MUST refresh thumbnail from id2!
        _ = try await macB.syncNow()
        let assetBAfter = try #require(try await macB.fetchAsset(id: asset.id))
        #expect(assetBAfter.driveFileID == id2)
        #expect(assetBAfter.contentHash == digestB.sha256)
        let thumbDataB = try Data(contentsOf: thumbURLB)
        #expect(thumbDataB != thumbDataA)
        let staleMarker: String? = try await macB.database.state("stale.media." + asset.id.uuidString)
        #expect(staleMarker == nil)
    }

    // MARK: - P1-C: `remote == nil && changedContent.contains(id)` with unavailable original never acknowledges `touchesContent`

    @Test("P1-C: remote == nil with missing original withholds touchesContent op instead of publishing/acknowledging zero bytes")
    func remoteNilMissingOriginalWithholdsContentOp() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let externalDir = workspace.appending(path: "LinkedSrc", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        let linkedFile = externalDir.appending(path: "missing-before-sync.txt")
        let bytes = Data("payload waiting for volume reconnect".utf8)
        try bytes.write(to: linkedFile)

        let transport = InMemoryDriveTransport(pageSize: 50)
        let engine = try BackendFixture.makeEngine(workspace.appending(path: "MacA"), transport: transport)
        try await engine.saveSyncConfig(BackendFixture.syncConfig())

        let asset = try #require(
            try await engine.ingest([.linkedFileURL(linkedFile)], targetFolderID: nil, targetBoardID: nil).first
        )
        #expect(asset.driveFileID == nil)

        // Remove the external linked file BEFORE the first sync (simulating unmounted external drive).
        try FileManager.default.removeItem(at: linkedFile)

        _ = try await engine.syncNow()

        // Pending content op MUST NOT be acknowledged or published to `.charkle/ops/`!
        #expect(try await engine.database.pendingContentAssetIDs().contains(asset.id))
        let root = try await transport.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let meta = try await transport.findOrCreateFolder(named: ".charkle", parentID: root.id)
        let ops = try await transport.findOrCreateFolder(named: "ops", parentID: meta.id)
        #expect(try await transport.listFiles(inFolderID: ops.id).isEmpty)

        // Restore the external file -> next sync uploads bytes and publishes/acknowledges cleanly.
        try bytes.write(to: linkedFile)
        _ = try await engine.syncNow()

        let synced = try #require(try await engine.fetchAsset(id: asset.id))
        let remoteID = try #require(synced.driveFileID)
        #expect(try await transport.downloadData(fileID: remoteID) == bytes)
        #expect(try await engine.database.pendingContentAssetIDs().isEmpty)

        // Sub-case 2: `remote == nil` + BOTH move and content edit -> enters `moveJobs` and hits 404 ->
        // MUST still withhold `touchesContent` op instead of acknowledging zero bytes!
        try await transport.trashFile(fileID: remoteID)
        let folder = try await engine.createFolder(name: "MovedTarget", parentID: nil)
        let bytesV2 = Data("v2 edited while remote was gone".utf8)
        try bytesV2.write(to: linkedFile)
        let digestV2 = try MediaPipeline.digests(linkedFile)
        try await engine.database.transaction { store in
            var edited = try #require(try store.asset(id: asset.id))
            edited.folderID = folder.id
            edited.contentHash = digestV2.sha256
            edited.fileSizeBytes = digestV2.bytes
            _ = try store.saveAssetLocally(edited)
        }
        _ = try await engine.syncNow()
        #expect(try await engine.database.pendingContentAssetIDs().contains(asset.id))
    }

    // MARK: - P2-A: Real `permanentlyDeleteTrashedAssets` preserves `verifiedMD5`, triggers Phase 1 `deletedMD5s`, and re-import clears it

    @Test("P2-A: real permanentlyDeleteTrashedAssets preserves verifiedMD5 across SyncOperations.apply, triggers Phase 1 deletedMD5s cleanup, and re-import clears deleted.md5.*")
    func realPermanentDeletePreservesMD5TriggersPhase1AndReimportClears() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let transport = InMemoryDriveTransport(pageSize: 50)
        let engine = try BackendFixture.makeEngine(workspace.appending(path: "MacA"), transport: transport)
        try await engine.saveSyncConfig(BackendFixture.syncConfig())

        let payload = Data("real permanent delete md5 payload".utf8)
        let sourceFile = workspace.appending(path: "sample.txt")
        try payload.write(to: sourceFile)
        let expectedDigest = try MediaPipeline.digests(sourceFile)

        let asset = try #require(
            try await engine.ingest([.fileURL(sourceFile)], targetFolderID: nil, targetBoardID: nil).first
        )
        _ = try await engine.syncNow()

        // Trash and call REAL `permanentlyDeleteTrashedAssets(ids:)` without any manual `setState`.
        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [asset.id], isTrashed: true))
        let deleteResult = try await engine.permanentlyDeleteTrashedAssets(ids: [asset.id])
        #expect(deleteResult.deletedIDs == [asset.id])

        let storedContentFP: DeletedAssetFingerprint = try #require(
            try await engine.database.state("deleted.content." + expectedDigest.sha256)
        )
        #expect(storedContentFP.md5 == expectedDigest.md5)
        let storedMD5FP: DeletedAssetFingerprint = try #require(
            try await engine.database.state("deleted.md5." + expectedDigest.md5)
        )
        #expect(storedMD5FP.sha256 == expectedDigest.sha256)
        #expect(storedMD5FP.md5 == expectedDigest.md5)

        // Sync deletion first, then drop an unbound zombie copy with identical content A into Drive Inbox.
        _ = try await engine.syncNow()
        let root = try await transport.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let inbox = try await transport.findOrCreateFolder(named: "Inbox", parentID: root.id)
        let zombie = try await transport.uploadData(
            payload, name: "zombie-copy.txt", mimeType: "text/plain", parentID: inbox.id, existingFileID: nil
        )

        // Phase 1 `deletedMD5s` (with SHA-256 verification) MUST catch and trash the zombie without importing it.
        _ = try await engine.syncNow()
        #expect(try await transport.listFiles(inFolderID: inbox.id).contains(where: { $0.id == zombie.id }) == false)
        #expect(try await engine.fetchAssets(matching: FilterCriteria(includeTrashed: true)).isEmpty)

        // Re-importing the exact same content MUST clear BOTH `deleted.content.*` and `deleted.md5.*`.
        let reimported = try #require(
            try await engine.ingest([.fileURL(sourceFile)], targetFolderID: nil, targetBoardID: nil).first
        )
        #expect(reimported.contentHash == expectedDigest.sha256)
        let clearedContentFP: DeletedAssetFingerprint? = try await engine.database.state("deleted.content." + expectedDigest.sha256)
        let clearedMD5FP: DeletedAssetFingerprint? = try await engine.database.state("deleted.md5." + expectedDigest.md5)
        #expect(clearedContentFP == nil)
        #expect(clearedMD5FP == nil)
    }

    // MARK: - P2-B: Path-based transport simultaneous parent + child folder rename in one sync round

    @Test("P2-B: path-based transport renaming both parent and child folders in the same sync round moves child cleanly without creating a duplicate empty folder")
    func pathBasedSimultaneousParentAndChildFolderRename() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let iCloudBase = workspace.appending(path: "iCloudFolders", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: iCloudBase, withIntermediateDirectories: true)
        let transport = ICloudDriveTransport(baseDirectory: iCloudBase, rootFolderName: "Charkle")
        let engine = try BackendFixture.makeEngine(workspace.appending(path: "MacA"), transport: transport)
        try await engine.saveSyncConfig(DriveSyncConfig(
            mode: .iCloudDrive,
            rootFolderName: "Charkle",
            iCloudFolderName: "Charkle",
            autoSyncIntervalSeconds: 0,
            syncThumbnails: false,
            syncEmbeddings: false
        ))

        // Create TWO parent+child hierarchies so we exercise both UUID sort orders (parent<child and child<parent).
        let payload = Data("nested folder asset payload".utf8)
        let sample = workspace.appending(path: "nested.txt")
        try payload.write(to: sample)

        let parent1 = try await engine.createFolder(name: "Alpha", parentID: nil)
        let child1 = try await engine.createFolder(name: "SubA", parentID: parent1.id)
        let asset1 = try #require(try await engine.ingest([.fileURL(sample)], targetFolderID: child1.id, targetBoardID: nil).first)

        let parent2 = try await engine.createFolder(name: "Beta", parentID: nil)
        let child2 = try await engine.createFolder(name: "SubB", parentID: parent2.id)
        let sample2 = workspace.appending(path: "nested2.txt")
        try Data("second nested payload".utf8).write(to: sample2)
        let asset2 = try #require(try await engine.ingest([.fileURL(sample2)], targetFolderID: child2.id, targetBoardID: nil).first)

        _ = try await engine.syncNow()

        // Rename BOTH parents AND BOTH children in the SAME sync round!
        _ = try await engine.renameFolder(id: parent1.id, newName: "AlphaRenamed")
        _ = try await engine.renameFolder(id: child1.id, newName: "SubARenamed")
        _ = try await engine.renameFolder(id: child2.id, newName: "SubBRenamed")
        _ = try await engine.renameFolder(id: parent2.id, newName: "BetaRenamed")

        _ = try await engine.syncNow()

        let charkleRoot = iCloudBase.appending(path: "Charkle", directoryHint: .isDirectory)
        #expect(!FileManager.default.fileExists(atPath: charkleRoot.appending(path: "Alpha").path))
        #expect(!FileManager.default.fileExists(atPath: charkleRoot.appending(path: "Beta").path))

        let alphaChildren = try FileManager.default.contentsOfDirectory(atPath: charkleRoot.appending(path: "AlphaRenamed").path)
        #expect(alphaChildren == ["SubARenamed"])
        let betaChildren = try FileManager.default.contentsOfDirectory(atPath: charkleRoot.appending(path: "BetaRenamed").path)
        #expect(betaChildren == ["SubBRenamed"])

        let movedFile1 = charkleRoot.appending(path: "AlphaRenamed/SubARenamed/nested.txt")
        let movedFile2 = charkleRoot.appending(path: "BetaRenamed/SubBRenamed/nested2.txt")
        #expect(try Data(contentsOf: movedFile1) == payload)
        #expect(try Data(contentsOf: movedFile2) == Data("second nested payload".utf8))

        let refreshed1 = try #require(try await engine.fetchAsset(id: asset1.id))
        let refreshed2 = try #require(try await engine.fetchAsset(id: asset2.id))
        #expect(refreshed1.driveFileID == ICloudDriveTransport.pathIDPrefix + "Charkle/AlphaRenamed/SubARenamed/nested.txt")
        #expect(refreshed2.driveFileID == ICloudDriveTransport.pathIDPrefix + "Charkle/BetaRenamed/SubBRenamed/nested2.txt")
    }

    // MARK: - P3: Legacy `deleted.drive.* = false` does not break prefix loading of active tombstones

    @Test("P3: legacy boolean false deleted.drive marker decodes as inactive without aborting active tombstones")
    func legacyFalseDeletedDriveMarkerDoesNotBreakPrefixScan() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let transport = InMemoryDriveTransport(pageSize: 50)
        let engine = try BackendFixture.makeEngine(workspace.appending(path: "MacA"), transport: transport)
        try await engine.saveSyncConfig(BackendFixture.syncConfig())
        _ = try await engine.syncNow()

        let root = try await transport.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let inbox = try await transport.findOrCreateFolder(named: "Inbox", parentID: root.id)
        let keepFile = try await transport.uploadData(
            Data("should stay alive".utf8), name: "keep.txt", mimeType: "text/plain", parentID: inbox.id, existingFileID: nil
        )
        let trashFile = try await transport.uploadData(
            Data("should be trashed".utf8), name: "gone.txt", mimeType: "text/plain", parentID: inbox.id, existingFileID: nil
        )

        // Seed legacy boolean `false` alongside legacy boolean `true` under `deleted.drive.*`.
        try await engine.database.setState("deleted.drive." + keepFile.id, false)
        try await engine.database.setState("deleted.drive." + trashFile.id, true)

        let decoded: [(String, DeletedDriveMarker)] = try await engine.database.states(
            withPrefix: "deleted.drive.",
            as: DeletedDriveMarker.self
        )
        let byKey = Dictionary(uniqueKeysWithValues: decoded)
        #expect(byKey["deleted.drive." + keepFile.id]?.isActive == false)
        #expect(byKey["deleted.drive." + trashFile.id]?.isActive == true)

        // Sync MUST honor `trashFile` (active tombstone) AND preserve + discover `keepFile` (inactive tombstone)!
        _ = try await engine.syncNow()
        let remaining = try await transport.listFiles(inFolderID: inbox.id)
        #expect(remaining.map(\.id) == [keepFile.id])
        let discovered = try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true))
        #expect(discovered.map(\.driveFileID) == [keepFile.id])
    }

    // MARK: - Final Polish 1: `pending.conflictOp.*` crash recovery, `projectLocation: false` guard & fast-path fallback

    @Test("Polish 1: conflict copy survives pushOps failure + background projectLocation:false save, bypasses fast-path, and uploads cleanly on retry")
    func conflictCopySurvivesPushOpsFailureAndBackgroundMetadataSave() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let backing = InMemoryDriveTransport(pageSize: 50)
        let hookA = OpsFailHookDriveTransport(wrapping: backing, supportsFastPath: true)
        let macA = try BackendFixture.makeEngine(workspace.appending(path: "MacA"), transport: hookA)
        let macB = try BackendFixture.makeEngine(workspace.appending(path: "MacB"), transport: backing)
        let config = BackendFixture.syncConfig()
        try await macA.saveSyncConfig(config)
        try await macB.saveSyncConfig(config)

        let asset = try #require(
            try await macA.ingest([.textSnippet(title: "ConflictDoc", text: "initial text", sourceURL: nil)], targetFolderID: nil, targetBoardID: nil).first
        )
        _ = try await macA.syncNow()
        let id1 = try #require(try await macA.fetchAsset(id: asset.id)?.driveFileID)

        // Create concurrent local + remote content edits to trigger `persistConflict`.
        let localBytes = Data("local version after edit".utf8)
        let remoteBytes = Data("remote version edited elsewhere".utf8)
        let localURL = try await macA.originalURL(for: asset.id)
        try localBytes.write(to: localURL)
        let localDigest = try MediaPipeline.digests(localURL)
        try await macA.database.transaction { store in
            var edited = try #require(try store.asset(id: asset.id))
            edited.contentHash = localDigest.sha256
            edited.fileSizeBytes = localDigest.bytes
            _ = try store.saveAssetLocally(edited)
        }
        let root = try await backing.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let inbox = try await backing.findOrCreateFolder(named: "Inbox", parentID: root.id)
        _ = try await backing.uploadData(
            remoteBytes, name: asset.fileName, mimeType: asset.mimeType, parentID: inbox.id, existingFileID: id1
        )

        // Inject 503 during `pushOps` so `persistConflict` commits `copy` + `pending.conflictOp.<copy.id>`,
        // `uploadPhysical` uploads `id2` + records `pendingReplaceTrash(id1)`, and post-`pushOps` sweep does NOT run yet.
        await hookA.setFailOpsUpload(true)
        await #expect(throws: DriveTransportError.self) {
            _ = try await macA.driveSync.sync(using: hookA, config: config)
        }

        let pendingConflicts: [SyncContentConflict] = try #require(
            try await macA.database.state(SyncContentConflict.pendingStateKey)
        )
        let copyID = try #require(pendingConflicts.first?.conflictID)
        #expect(try await macA.database.state("pending.conflictOp." + copyID.uuidString, as: Bool.self) == true)

        // Simulate a background OCR/EXIF task saving `copy` with `projectLocation: false` BEFORE retry sync.
        // It MUST persist the local field update WITHOUT clearing `pending.conflictOp.<copy.id>` or emitting a truncated op!
        try await macA.database.transaction { store in
            var copy = try #require(try store.asset(id: copyID))
            copy.ocrText = "Background enriched OCR"
            _ = try store.saveAssetLocally(copy, projectLocation: false)
        }
        #expect(try await macA.database.state("pending.conflictOp." + copyID.uuidString, as: Bool.self) == true)
        #expect(try await macA.fetchAsset(id: copyID)?.ocrText == "Background enriched OCR")
        let opsBeforeRetry = try await macA.database.pendingOps(as: SyncOperation.self, limit: 100)
        #expect(!opsBeforeRetry.contains(where: { row in
            if case .asset(let delta) = row.1.change { return delta.id == copyID }
            return false
        }))

        // Retry sync after clearing `pushOps` failure:
        // Pass 1 publishes `id2`, trashes `id1`, and sweeps durable `pending.conflictOp.<copyID>` into a full `projectLocation: true` op.
        await hookA.setFailOpsUpload(false)
        _ = try await macA.driveSync.sync(
            using: hookA,
            config: config,
            options: SyncExecutionOptions(allowFastPathNoOp: true)
        )
        #expect(try await macA.database.state("pending.conflictOp." + copyID.uuidString, as: Bool.self) == nil)
        let opsAfterPass1 = try await macA.database.pendingOps(as: SyncOperation.self, limit: 100)
        let copyCreationOp = try #require(opsAfterPass1.first(where: { row in
            if case .asset(let delta) = row.1.change { return delta.id == copyID }
            return false
        }))
        #expect(copyCreationOp.1.projectLocation != false)
        if case .asset(let delta) = copyCreationOp.1.change {
            #expect(delta.fields["contentHash"] != nil)
            #expect(delta.fields["fileName"] != nil)
            #expect(delta.fields["ocrText"] != nil)
        }

        // Pass 2 uploads `copy` to Drive cleanly; peer MacB converges on both versions with enriched OCR.
        _ = try await macA.driveSync.sync(
            using: hookA,
            config: config,
            options: SyncExecutionOptions(allowFastPathNoOp: true)
        )
        let uploadedCopy = try #require(try await macA.fetchAsset(id: copyID))
        let copyDriveID = try #require(uploadedCopy.driveFileID)
        let updatedPrimaryID = try #require(try await macA.fetchAsset(id: asset.id)?.driveFileID)
        #expect(try await backing.downloadData(fileID: copyDriveID) == remoteBytes)
        #expect(try await backing.downloadData(fileID: updatedPrimaryID) == localBytes)
        #expect(Set(try await backing.listFiles(inFolderID: inbox.id).map(\.id)) == Set([updatedPrimaryID, copyDriveID]))

        _ = try await macB.syncNow()
        let peerCopy = try #require(try await macB.fetchAsset(id: copyID))
        #expect(peerCopy.ocrText == "Background enriched OCR")
        #expect(peerCopy.driveFileID == copyDriveID)
    }

    // MARK: - Final Polish 2a: Path-based `replaceOriginal` simultaneous case-only rename + content edit

    @Test("Polish 2a: path-based replaceOriginal handles simultaneous case-only rename (foo.txt -> Foo.txt) and content edit cleanly on APFS")
    func pathBasedReplaceHandlesCaseOnlyRenameAndContentEdit() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        // Test BOTH `MountedVolumeTransport` and `ICloudDriveTransport` on real macOS APFS.
        let mountRoot = workspace.appending(path: "Mount", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mountRoot.appending(path: "Charkle/Inbox"), withIntermediateDirectories: true)
        let bytesA = Data("case-rename initial content A".utf8)
        let bytesB = Data("case-rename updated content B".utf8)
        try bytesA.write(to: mountRoot.appending(path: "Charkle/Inbox/foo.txt"))

        let mounted = MountedVolumeTransport(mountPath: mountRoot.path, rootFolderName: "Charkle", requireDedicatedMount: false)
        let mountedEngine = try BackendFixture.makeEngine(workspace.appending(path: "MountedLib"), transport: mounted)
        try await mountedEngine.saveSyncConfig(DriveSyncConfig(
            mode: .localOnly,
            rootFolderName: "Charkle",
            localLibraryPath: mountRoot.appending(path: "Charkle").path,
            autoSyncIntervalSeconds: 0,
            syncThumbnails: false,
            syncEmbeddings: false
        ))
        _ = try await mountedEngine.syncNow()
        let mAsset = try #require(try await mountedEngine.fetchAssets(matching: FilterCriteria(onlyInbox: true)).first)
        let mLocal = try await mountedEngine.originalURL(for: mAsset.id)
        try bytesB.write(to: mLocal)
        let digestB = try MediaPipeline.digests(mLocal)
        try await mountedEngine.database.transaction { store in
            var edited = try #require(try store.asset(id: mAsset.id))
            edited.fileName = "Foo.txt"
            edited.title = "Foo"
            edited.contentHash = digestB.sha256
            edited.fileSizeBytes = digestB.bytes
            _ = try store.saveAssetLocally(edited)
        }
        try FileManager.default.moveItem(at: mLocal, to: mLocal.deletingLastPathComponent().appending(path: "Foo.txt"))

        _ = try await mountedEngine.syncNow()
        let mAfter = try #require(try await mountedEngine.fetchAsset(id: mAsset.id))
        #expect(mAfter.driveFileID == MountedVolumeTransport.pathIDPrefix + "Charkle/Inbox/Foo.txt")
        let mountedInboxEntries = try FileManager.default.contentsOfDirectory(atPath: mountRoot.appending(path: "Charkle/Inbox").path)
        #expect(mountedInboxEntries == ["Foo.txt"])
        #expect(try Data(contentsOf: mountRoot.appending(path: "Charkle/Inbox/Foo.txt")) == bytesB)

        // iCloudDriveTransport simultaneous `foo.txt -> Foo.txt` + content edit.
        let iCloudBase = workspace.appending(path: "iCloudCase", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: iCloudBase.appending(path: "Charkle/Inbox"), withIntermediateDirectories: true)
        try bytesA.write(to: iCloudBase.appending(path: "Charkle/Inbox/foo.txt"))
        let icloud = ICloudDriveTransport(baseDirectory: iCloudBase, rootFolderName: "Charkle")
        let iCloudEngine = try BackendFixture.makeEngine(workspace.appending(path: "iCloudLib"), transport: icloud)
        try await iCloudEngine.saveSyncConfig(DriveSyncConfig(
            mode: .iCloudDrive,
            rootFolderName: "Charkle",
            iCloudFolderName: "Charkle",
            autoSyncIntervalSeconds: 0,
            syncThumbnails: false,
            syncEmbeddings: false
        ))
        _ = try await iCloudEngine.syncNow()
        let iAsset = try #require(try await iCloudEngine.fetchAssets(matching: FilterCriteria(onlyInbox: true)).first)
        let iLocal = try await iCloudEngine.originalURL(for: iAsset.id)
        try bytesB.write(to: iLocal)
        try await iCloudEngine.database.transaction { store in
            var edited = try #require(try store.asset(id: iAsset.id))
            edited.fileName = "Foo.txt"
            edited.title = "Foo"
            edited.contentHash = digestB.sha256
            edited.fileSizeBytes = digestB.bytes
            _ = try store.saveAssetLocally(edited)
        }
        try FileManager.default.moveItem(at: iLocal, to: iLocal.deletingLastPathComponent().appending(path: "Foo.txt"))

        _ = try await iCloudEngine.syncNow()
        let iAfter = try #require(try await iCloudEngine.fetchAsset(id: iAsset.id))
        #expect(iAfter.driveFileID == ICloudDriveTransport.pathIDPrefix + "Charkle/Inbox/Foo.txt")
        let iCloudInboxEntries = try FileManager.default.contentsOfDirectory(atPath: iCloudBase.appending(path: "Charkle/Inbox").path)
        #expect(iCloudInboxEntries == ["Foo.txt"])
        #expect(try Data(contentsOf: iCloudBase.appending(path: "Charkle/Inbox/Foo.txt")) == bytesB)
    }

    // MARK: - Final Polish 2b: Cross-name path replace interrupted before `pushOps` preserves new file C placed at old path

    @Test("Polish 2b: cross-name path replaceOriginal interrupted before pushOps verifies old-path SHA-256 and preserves new file C placed at old path")
    func crossNamePathReplacePreservesNewFilePlacedAtOldPathDuringRetry() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let host = "webdav-r3-cross-\(UUID().uuidString.lowercased()).test"
        let server = Round3WebDAVServer()
        Round3WebDAVURLProtocol.register(server: server, forHost: host)
        defer { Round3WebDAVURLProtocol.unregister(host: host) }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [Round3WebDAVURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)
        let transport = try WebDAVTransport(
            serverURL: "https://\(host)/dav/",
            username: "tester",
            password: "secret",
            remotePath: "/Charkle",
            session: session
        )

        let bytesA = Data("original content A at old.txt".utf8)
        let bytesB = Data("edited content B moved to renamed.txt".utf8)
        let bytesC = Data("brand new independent file C placed at old.txt".utf8)
        let digestB = try digestOfData(bytesB, in: workspace, name: "cross-b.txt")
        let digestC = try digestOfData(bytesC, in: workspace, name: "cross-c.txt")

        server.seedFolder("Charkle/Inbox")
        server.seedFile("Charkle/Inbox/old.txt", data: bytesA)

        let engine = try BackendFixture.makeEngine(workspace.appending(path: "MacA"), transport: transport)
        try await engine.saveSyncConfig(DriveSyncConfig(
            mode: .webDAV,
            rootFolderName: "Charkle",
            autoSyncIntervalSeconds: 0,
            syncThumbnails: false,
            syncEmbeddings: false
        ))
        _ = try await engine.syncNow()
        let asset = try #require(try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true)).first)
        #expect(asset.driveFileID == "Charkle/Inbox/old.txt")

        // Rename `old.txt` -> `renamed.txt` AND edit content A -> B in the same sync round.
        let localURL = try await engine.originalURL(for: asset.id)
        try bytesB.write(to: localURL)
        try FileManager.default.moveItem(at: localURL, to: localURL.deletingLastPathComponent().appending(path: "renamed.txt"))
        try await engine.database.transaction { store in
            var edited = try #require(try store.asset(id: asset.id))
            edited.fileName = "renamed.txt"
            edited.title = "renamed"
            edited.contentHash = digestB.sha256
            edited.fileSizeBytes = digestB.bytes
            _ = try store.saveAssetLocally(edited)
        }

        // Fail `pushOps` so `renamed.txt` is uploaded and bound, while `old.txt` stays pending deferred cleanup.
        server.setFailOpsUpload(true)
        await #expect(throws: DriveTransportError.self) {
            _ = try await engine.syncNow()
        }
        #expect(server.fileData("Charkle/Inbox/renamed.txt") == bytesB)
        #expect(server.fileData("Charkle/Inbox/old.txt") == bytesA)
        #expect(try await engine.fetchAsset(id: asset.id)?.driveFileID == "Charkle/Inbox/renamed.txt")

        // BEFORE retry sync, place brand-new file C at the old path `Charkle/Inbox/old.txt`.
        server.seedFile("Charkle/Inbox/old.txt", data: bytesC)
        server.setFailOpsUpload(false)
        _ = try await engine.syncNow()

        // Both `renamed.txt` (B) AND brand-new `old.txt` (C) MUST exist intact on WebDAV and in SQLite!
        #expect(server.fileData("Charkle/Inbox/renamed.txt") == bytesB)
        #expect(server.fileData("Charkle/Inbox/old.txt") == bytesC)
        let updatedAsset = try #require(try await engine.fetchAsset(id: asset.id))
        #expect(updatedAsset.fileName == "renamed.txt")
        #expect(updatedAsset.driveFileID == "Charkle/Inbox/renamed.txt")
        #expect(updatedAsset.isTrashed == false)
        #expect(updatedAsset.folderID == nil)
        #expect(updatedAsset.contentHash == digestB.sha256)
        let inboxAssets = try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true))
        let byName = Dictionary(uniqueKeysWithValues: inboxAssets.map { ($0.fileName, $0) })
        #expect(byName["renamed.txt"]?.contentHash == digestB.sha256)
        #expect(byName["old.txt"]?.contentHash == digestC.sha256)
    }

    private func digestOfData(_ data: Data, in directory: URL, name: String) throws -> (sha256: String, md5: String, bytes: Int64) {
        let probe = directory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: probe) }
        try data.write(to: probe)
        return try MediaPipeline.digests(probe)
    }
}

// MARK: - Test Support: Ops-Failure Hook Transport

private actor OpsFailHookDriveTransport: DriveTransport {
    nonisolated let displayName = "In-memory Drive"
    nonisolated let supportsGlobalChangeFeedFastPath: Bool
    private let wrapped: InMemoryDriveTransport
    private var failOpsUpload = false

    init(wrapping wrapped: InMemoryDriveTransport, supportsFastPath: Bool = false) {
        self.wrapped = wrapped
        self.supportsGlobalChangeFeedFastPath = supportsFastPath
    }

    func setFailOpsUpload(_ fail: Bool) {
        failOpsUpload = fail
    }

    func accountInfo() async throws -> DriveAccountInfo { await wrapped.accountInfo() }
    func fetchStartPageToken() async throws -> String { await wrapped.fetchStartPageToken() }
    func listChanges(pageToken: String) async throws -> DriveChangePage { try await wrapped.listChanges(pageToken: pageToken) }
    func findOrCreateFolder(named name: String, parentID: String) async throws -> RemoteDriveFile {
        try await wrapped.findOrCreateFolder(named: name, parentID: parentID)
    }
    func listFiles(inFolderID folderID: String) async throws -> [RemoteDriveFile] {
        try await wrapped.listFiles(inFolderID: folderID)
    }
    func downloadData(fileID: String) async throws -> Data { try await wrapped.downloadData(fileID: fileID) }
    func downloadFile(fileID: String, to destinationURL: URL) async throws {
        try await wrapped.downloadFile(fileID: fileID, to: destinationURL)
    }
    func uploadData(
        _ data: Data,
        name: String,
        mimeType: String,
        parentID: String,
        existingFileID: String?
    ) async throws -> RemoteDriveFile {
        if failOpsUpload && name.hasPrefix("ops-") && name.hasSuffix(".jsonl") {
            throw DriveTransportError.httpError(statusCode: 503, message: "Injected pushOps failure")
        }
        return try await wrapped.uploadData(
            data, name: name, mimeType: mimeType, parentID: parentID, existingFileID: existingFileID
        )
    }
    func uploadFile(
        from localURL: URL,
        name: String,
        mimeType: String,
        parentID: String,
        existingFileID: String?
    ) async throws -> RemoteDriveFile {
        try await wrapped.uploadFile(
            from: localURL, name: name, mimeType: mimeType, parentID: parentID, existingFileID: existingFileID
        )
    }
    func moveFile(
        fileID: String,
        fromParentID: String?,
        toParentID: String,
        newName: String?
    ) async throws -> RemoteDriveFile {
        try await wrapped.moveFile(fileID: fileID, fromParentID: fromParentID, toParentID: toParentID, newName: newName)
    }
    func trashFile(fileID: String) async throws { try await wrapped.trashFile(fileID: fileID) }
    func resolveFolder(id: String) async throws -> RemoteDriveFile { try await wrapped.resolveFolder(id: id) }
    func listSharedFolders() async throws -> [RemoteDriveFile] { try await wrapped.listSharedFolders() }
}

// MARK: - Test Support: Stateful In-Memory WebDAV Server & URLProtocol

private final class Round3WebDAVServer: @unchecked Sendable {
    struct MoveRecord: Sendable {
        let source: String
        let destination: String
        let overwrite: String?
    }

    private struct FileEntry {
        var data: Data
        var modified: Date
    }

    private let lock = NSLock()
    private var folders: Set<String> = [""]
    private var files: [String: FileEntry] = [:]
    private var deletes: [String] = []
    private var moves: [MoveRecord] = []
    private var failOpsUpload = false

    var recordedDeletes: [String] { lock.withLock { deletes } }
    var recordedMoves: [MoveRecord] { lock.withLock { moves } }

    func setFailOpsUpload(_ fail: Bool) {
        lock.withLock { failOpsUpload = fail }
    }

    func clearRecordedOperations() {
        lock.withLock {
            deletes.removeAll()
            moves.removeAll()
        }
    }

    func seedFolder(_ relPath: String) {
        lock.withLock {
            var cursor = ""
            for seg in relPath.split(separator: "/").map(String.init) where !seg.isEmpty {
                cursor = cursor.isEmpty ? seg : "\(cursor)/\(seg)"
                folders.insert(cursor)
            }
        }
    }

    func seedFile(_ relPath: String, data: Data) {
        lock.withLock {
            let clean = normalize(relPath)
            let parent = parentOf(clean)
            var cursor = ""
            for seg in parent.split(separator: "/").map(String.init) where !seg.isEmpty {
                cursor = cursor.isEmpty ? seg : "\(cursor)/\(seg)"
                folders.insert(cursor)
            }
            files[clean] = FileEntry(data: data, modified: Date())
        }
    }

    func fileData(_ relPath: String) -> Data? {
        lock.withLock { files[normalize(relPath)]?.data }
    }

    func handle(_ request: URLRequest) -> (status: Int, headers: [String: String], body: Data) {
        guard let url = request.url else { return (400, [:], Data()) }
        let method = request.httpMethod ?? "GET"
        let rel = relativePath(from: url)

        return lock.withLock {
            switch method {
            case "MKCOL":
                if folders.contains(rel) {
                    return (405, [:], Data())
                }
                if files[rel] != nil {
                    return (409, [:], Data())
                }
                var cursor = ""
                for seg in rel.split(separator: "/").map(String.init) where !seg.isEmpty {
                    cursor = cursor.isEmpty ? seg : "\(cursor)/\(seg)"
                    folders.insert(cursor)
                }
                return (201, [:], Data())

            case "PROPFIND":
                let depth = request.value(forHTTPHeaderField: "Depth") ?? "1"
                guard folders.contains(rel) || files[rel] != nil else {
                    return (404, [:], Data())
                }
                var responses: [String] = []
                if folders.contains(rel) {
                    responses.append(propfindXMLResponse(rel: rel, isCollection: true, size: nil, modified: Date()))
                    if depth != "0" {
                        for folder in folders.sorted() where !folder.isEmpty && parentOf(folder) == rel {
                            responses.append(propfindXMLResponse(rel: folder, isCollection: true, size: nil, modified: Date()))
                        }
                        for (path, entry) in files.sorted(by: { $0.key < $1.key }) where parentOf(path) == rel {
                            responses.append(propfindXMLResponse(rel: path, isCollection: false, size: Int64(entry.data.count), modified: entry.modified))
                        }
                    }
                } else if let entry = files[rel] {
                    responses.append(propfindXMLResponse(rel: rel, isCollection: false, size: Int64(entry.data.count), modified: entry.modified))
                }
                let xml = """
                <?xml version="1.0" encoding="utf-8"?>
                <D:multistatus xmlns:D="DAV:">
                \(responses.joined(separator: "\n"))
                </D:multistatus>
                """
                return (207, ["Content-Type": "application/xml; charset=utf-8"], Data(xml.utf8))

            case "GET":
                guard let entry = files[rel] else { return (404, [:], Data()) }
                return (200, ["Content-Type": "application/octet-stream"], entry.data)

            case "PUT":
                if failOpsUpload && rel.contains("/.charkle/ops/ops-") && rel.hasSuffix(".jsonl") {
                    return (503, [:], Data())
                }
                if request.value(forHTTPHeaderField: "If-None-Match") == "*", files[rel] != nil {
                    return (412, [:], Data())
                }
                let body = readBody(from: request)
                let parent = parentOf(rel)
                if !parent.isEmpty && !folders.contains(parent) {
                    return (409, [:], Data())
                }
                files[rel] = FileEntry(data: body, modified: Date())
                return (201, [:], Data())

            case "MOVE":
                guard let destHeader = request.value(forHTTPHeaderField: "Destination"),
                      let destURL = URL(string: destHeader) else {
                    return (400, [:], Data())
                }
                let destRel = relativePath(from: destURL)
                let overwrite = request.value(forHTTPHeaderField: "Overwrite") ?? "T"
                moves.append(MoveRecord(source: rel, destination: destRel, overwrite: overwrite))

                if let entry = files[rel] {
                    if overwrite.uppercased() == "F", (files[destRel] != nil || folders.contains(destRel)) {
                        return (412, [:], Data())
                    }
                    files.removeValue(forKey: rel)
                    files[destRel] = entry
                    return (204, [:], Data())
                }
                if folders.contains(rel) {
                    if overwrite.uppercased() == "F", (folders.contains(destRel) || files[destRel] != nil) {
                        return (412, [:], Data())
                    }
                    let oldPrefix = rel + "/"
                    let newPrefix = destRel + "/"
                    folders = Set(folders.map { f in
                        if f == rel { return destRel }
                        if f.hasPrefix(oldPrefix) { return newPrefix + f.dropFirst(oldPrefix.count) }
                        return f
                    })
                    var updatedFiles: [String: FileEntry] = [:]
                    for (k, v) in files {
                        if k.hasPrefix(oldPrefix) {
                            updatedFiles[newPrefix + k.dropFirst(oldPrefix.count)] = v
                        } else {
                            updatedFiles[k] = v
                        }
                    }
                    files = updatedFiles
                    return (204, [:], Data())
                }
                return (404, [:], Data())

            case "DELETE":
                deletes.append(rel)
                if files.removeValue(forKey: rel) != nil {
                    return (204, [:], Data())
                }
                if folders.contains(rel) {
                    let prefix = rel + "/"
                    folders.remove(rel)
                    folders = folders.filter { !$0.hasPrefix(prefix) }
                    files = files.filter { !$0.key.hasPrefix(prefix) }
                    return (204, [:], Data())
                }
                return (404, [:], Data())

            default:
                return (405, [:], Data())
            }
        }
    }

    private func normalize(_ path: String) -> String {
        path.split(separator: "/").map(String.init).filter { !$0.isEmpty }.joined(separator: "/")
    }

    private func relativePath(from url: URL) -> String {
        var path = url.path
        if path.hasPrefix("/dav/") {
            path = String(path.dropFirst("/dav/".count))
        } else if path == "/dav" {
            path = ""
        }
        return normalize(path)
    }

    private func parentOf(_ rel: String) -> String {
        guard let slash = rel.lastIndex(of: "/") else { return "" }
        return String(rel[..<slash])
    }

    private func readBody(from request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var out = Data()
        let bufferSize = 65_536
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: bufferSize)
            if count > 0 { out.append(buffer, count: count) }
            else { break }
        }
        return out
    }

    private func propfindXMLResponse(rel: String, isCollection: Bool, size: Int64?, modified: Date) -> String {
        let encodedSegments = rel.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }
        let hrefPath = encodedSegments.isEmpty ? "/dav/" : "/dav/" + encodedSegments.joined(separator: "/") + (isCollection ? "/" : "")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let lastModified = formatter.string(from: modified)
        let typeXML = isCollection ? "<D:resourcetype><D:collection/></D:resourcetype>" : "<D:resourcetype/>"
        let lenXML = size.map { "<D:getcontentlength>\($0)</D:getcontentlength>" } ?? ""
        return """
        <D:response>
          <D:href>\(hrefPath)</D:href>
          <D:propstat>
            <D:prop>
              \(typeXML)
              \(lenXML)
              <D:getlastmodified>\(lastModified)</D:getlastmodified>
            </D:prop>
            <D:status>HTTP/1.1 200 OK</D:status>
          </D:propstat>
        </D:response>
        """
    }
}

private final class Round3WebDAVURLProtocol: URLProtocol, @unchecked Sendable {
    private static let registry = Mutex<[String: Round3WebDAVServer]>([:])

    static func register(server: Round3WebDAVServer, forHost host: String) {
        registry.withLock { $0[host] = server }
    }

    static func unregister(host: String) {
        _ = registry.withLock { $0.removeValue(forKey: host) }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host() else { return false }
        return registry.withLock { $0[host] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url,
              let host = url.host(),
              let server = Self.registry.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let (status, headers, body) = server.handle(request)
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty {
            client?.urlProtocol(self, didLoad: body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}
