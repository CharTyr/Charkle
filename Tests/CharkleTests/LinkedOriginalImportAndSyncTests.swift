import AppKit
@testable import CharkleApp
@testable import CharkleCore
import Darwin
import Foundation
import Synchronization
import Testing

@Suite("Linked original import and cloud-only sync")
struct LinkedOriginalImportAndSyncTests {
    @Test("Linked import indexes single files and nested folders without copying or moving originals")
    func zeroCopyLinkedFileAndDirectoryImport() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let libraryDir = workspace.appending(path: "LibraryData", directoryHint: .isDirectory)
        let externalRoot = workspace.appending(path: "ExternalCameraRoll", directoryHint: .isDirectory)
        let nestedDir = externalRoot.appending(path: "ReferenceSet/Sub", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let singleImage = externalRoot.appending(path: "poster.png")
        let nestedImage = nestedDir.appending(path: "detail.png")
        let pngA = try BackendFixture.artwork("#D95D48")
        let pngB = try BackendFixture.artwork("#3D6A99")
        try pngA.write(to: singleImage)
        try pngB.write(to: nestedImage)

        let database = try LibraryDatabase()
        let media = try MediaPipeline(directory: libraryDir)
        let engine = LiveCharkleEngine(database: database, media: media)
        let created = try await engine.ingest([
            .linkedFileURL(singleImage),
            .linkedFileURL(externalRoot.appending(path: "ReferenceSet", directoryHint: .isDirectory))
        ], targetFolderID: nil, targetBoardID: nil)

        #expect(created.count == 2)
        #expect(created.allSatisfy { $0.isLinkedOriginal })
        #expect(created.allSatisfy { $0.isLocalOriginalCached })

        // Originals directory inside library must remain completely empty (zero duplicate bytes).
        #expect(media.originalEntries().isEmpty)
        let stats = await engine.cacheStats()
        #expect(stats.cachedOriginalCount == 0)

        // Thumbnails, dimensions, and folder structure are still generated locally.
        let folders = try await engine.fetchFolders()
        #expect(Set(folders.map(\.name)) == ["ReferenceSet", "Sub"])

        for asset in created {
            #expect(media.thumbnailURL(for: asset.id, tier: .grid520) != nil)
            let resolvedSync = try #require(engine.cachedOriginalURL(for: asset))
            let resolvedAsync = try await engine.originalURL(for: asset.id)
            #expect(resolvedSync.standardizedFileURL.path == resolvedAsync.standardizedFileURL.path)
            #expect(!resolvedSync.path.hasPrefix(libraryDir.path))
        }
        #expect(try Data(contentsOf: singleImage) == pngA)
        #expect(try Data(contentsOf: nestedImage) == pngB)
    }

    @Test("Relocated linked file self-heals via bookmark, rejects Trash, and survives cache eviction and permanent delete")
    func bookmarkRelocationAndExternalFileSafety() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let libraryDir = workspace.appending(path: "LibraryData", directoryHint: .isDirectory)
        let sourceDir = workspace.appending(path: "StudioAssets", directoryHint: .isDirectory)
        let movedDir = workspace.appending(path: "ArchivedAssets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: movedDir, withIntermediateDirectories: true)

        let originalFile = sourceDir.appending(path: "hero.png")
        let png = try BackendFixture.artwork("#4D7C5F")
        try png.write(to: originalFile)

        let database = try LibraryDatabase()
        let media = try MediaPipeline(directory: libraryDir)
        let engine = LiveCharkleEngine(database: database, media: media)
        let imported = try #require(try await engine.ingest([.linkedFileURL(originalFile)], targetFolderID: nil, targetBoardID: nil).first)
        #expect(imported.linkedOriginalPath == originalFile.standardizedFileURL.resolvingSymlinksInPath().path)
        let descriptorURL = libraryDir.appending(path: "LinkedOriginals/\(imported.id.uuidString).json")
        #expect(FileManager.default.fileExists(atPath: descriptorURL.path))

        // 1. Move & rename the user's file in another folder -> APFS bookmark resolves & heals SQLite path.
        let relocatedFile = movedDir.appending(path: "hero-renamed.png")
        try FileManager.default.moveItem(at: originalFile, to: relocatedFile)
        let healedURL = try await engine.originalURL(for: imported.id)
        #expect(healedURL.standardizedFileURL.resolvingSymlinksInPath().path == relocatedFile.standardizedFileURL.resolvingSymlinksInPath().path)
        let reloaded = try #require(try await engine.fetchAsset(id: imported.id))
        #expect(reloaded.linkedOriginalPath == relocatedFile.standardizedFileURL.resolvingSymlinksInPath().path)

        // 2. Cache eviction must never delete or touch the user's external file.
        _ = try await engine.evictCacheNow()
        #expect(FileManager.default.fileExists(atPath: relocatedFile.path))

        // 3. Moving the external file into a .Trash directory marks it unavailable instead of resolving trashed bytes.
        let fakeTrash = workspace.appending(path: ".Trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
        let trashedExternal = fakeTrash.appending(path: "hero-renamed.png")
        try FileManager.default.moveItem(at: relocatedFile, to: trashedExternal)
        let freshRecord = try #require(try await engine.fetchAsset(id: imported.id))
        #expect(engine.cachedOriginalURL(for: freshRecord) == nil)
        await #expect(throws: (any Error).self) {
            _ = try await engine.originalURL(for: imported.id)
        }

        // Move back out of .Trash, then permanently delete the asset in Charkle -> external file MUST survive untouched.
        try FileManager.default.moveItem(at: trashedExternal, to: relocatedFile)
        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [imported.id], isTrashed: true))
        try await engine.permanentlyDeleteAssets(ids: [imported.id])
        #expect(try await engine.fetchAsset(id: imported.id) == nil)
        #expect(FileManager.default.fileExists(atPath: relocatedFile.path))
        #expect(try Data(contentsOf: relocatedFile) == png)
        #expect(!FileManager.default.fileExists(atPath: descriptorURL.path))
    }

    @Test("Finder reveal targets the external linked file and external edits refresh hash without copying into Originals")
    @MainActor
    func finderRevealAndExternalEditRefresh() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let libraryDir = workspace.appending(path: "LibraryData", directoryHint: .isDirectory)
        let sourceDir = workspace.appending(path: "ExternalFolder", directoryHint: .isDirectory)
        let localMirrorDir = workspace.appending(path: "LocalMirror", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localMirrorDir, withIntermediateDirectories: true)

        let sourceFile = sourceDir.appending(path: "concept.png")
        try BackendFixture.artwork("#C7933B").write(to: sourceFile)

        let database = try LibraryDatabase()
        let media = try MediaPipeline(directory: libraryDir)
        let engine = LiveCharkleEngine(database: database, media: media)
        try await engine.saveSyncConfig(DriveSyncConfig(mode: .localOnly, localLibraryPath: localMirrorDir.path))
        let store = LibraryStore(engine: engine)
        let created = await store.ingest([.linkedFileURL(sourceFile)], targetFolderID: nil, targetBoardID: nil)
        let asset = try #require(created.first)

        let finderURL = try #require(await store.resolveFinderFileURL(for: asset.id))
        #expect(finderURL.standardizedFileURL.resolvingSymlinksInPath().path == sourceFile.standardizedFileURL.resolvingSymlinksInPath().path)

        // Modify external file in place and trigger refresh -> contentHash updates, Originals/ stays empty.
        let updatedPNG = try BackendFixture.artwork("#2C3038")
        try updatedPNG.write(to: sourceFile)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: sourceFile.path)

        let refreshed = try #require(try await engine.refreshOriginalAfterExternalEdit(assetID: asset.id))
        #expect(refreshed.contentHash != asset.contentHash)
        #expect(refreshed.isLinkedOriginal)
        #expect(media.originalEntries().isEmpty)
    }

    @Test("Compact drag does not export a thumbnail when the linked original is unavailable")
    @MainActor
    func compactDragRequiresOriginal() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let source = workspace.appending(path: "source.png")
        try BackendFixture.artwork("#C7933B").write(to: source)
        let database = try LibraryDatabase()
        let media = try MediaPipeline(directory: workspace.appending(path: "LibraryData"))
        let engine = LiveCharkleEngine(database: database, media: media)
        let store = LibraryStore(engine: engine)
        let asset = try #require(await store.ingest([.linkedFileURL(source)], targetFolderID: nil, targetBoardID: nil).first)
        #expect(store.cachedPrimaryDragFileURL(for: asset.id) != nil)
        try FileManager.default.removeItem(at: source)
        #expect(engine.cachedThumbnailURL(for: asset.id, tier: .grid520) != nil)
        #expect(store.cachedPrimaryDragFileURL(for: asset.id) == nil)
    }

    @Test("Local-only sync keeps linked originals in source folder; cloud sync uploads originals without leaking local path")
    func localOnlySkipsCopyWhileCloudSyncUploadsOriginal() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let macADir = workspace.appending(path: "MacA", directoryHint: .isDirectory)
        let macBDir = workspace.appending(path: "MacB", directoryHint: .isDirectory)
        let externalSourceDir = workspace.appending(path: "UserDesignFolder", directoryHint: .isDirectory)
        let localOnlyRoot = workspace.appending(path: "LocalScanFolder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: externalSourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localOnlyRoot, withIntermediateDirectories: true)

        let externalFile = externalSourceDir.appending(path: "key-visual.png")
        let initialBytes = try BackendFixture.artwork("#D95D48")
        try initialBytes.write(to: externalFile)

        // Phase 1: Mac A imports in Linked mode and runs localOnly sync.
        let macADB = try LibraryDatabase()
        let macAMedia = try MediaPipeline(directory: macADir)
        let localEngine = LiveCharkleEngine(database: macADB, media: macAMedia)
        try await localEngine.saveSyncConfig(DriveSyncConfig(
            mode: .localOnly,
            localLibraryPath: localOnlyRoot.path,
            autoSyncIntervalSeconds: 0,
            syncThumbnails: true,
            syncEmbeddings: false
        ))
        let linked = try #require(try await localEngine.ingest([.linkedFileURL(externalFile)], targetFolderID: nil, targetBoardID: nil).first)
        _ = try await localEngine.syncNow()

        // Verify localOnly did NOT copy the original into LocalScanFolder/Inbox or MacA/Originals.
        let localInbox = localOnlyRoot.appending(path: "Inbox", directoryHint: .isDirectory)
        let inboxFiles = (try? FileManager.default.contentsOfDirectory(atPath: localInbox.path)) ?? []
        #expect(inboxFiles.isEmpty)
        #expect(macAMedia.originalEntries().isEmpty)
        #expect(FileManager.default.fileExists(atPath: externalFile.path))

        // Simulate an in-place edit on the external file before enabling Cloud Sync.
        let cloudBytes = try BackendFixture.artwork("#3D6A99")
        try cloudBytes.write(to: externalFile)

        // Phase 2: Switch Mac A (reusing the same SQLite database + MediaPipeline where sync_ops was already drained!)
        // to a Cloud backend and sync with Mac B.
        let cloudTransport = InMemoryDriveTransport(pageSize: 10)
        let cloudMacA = LiveCharkleEngine(database: macADB, media: macAMedia, transport: cloudTransport)
        let cloudMacB = try BackendFixture.makeEngine(macBDir, transport: cloudTransport)
        try await cloudMacA.saveSyncConfig(BackendFixture.syncConfig())
        try await cloudMacB.saveSyncConfig(BackendFixture.syncConfig())

        _ = try await cloudMacA.syncNow()
        let syncedOnA = try #require(try await cloudMacA.fetchAsset(id: linked.id))
        #expect(syncedOnA.driveFileID != nil)
        #expect(syncedOnA.isLinkedOriginal)
        // Mac A still keeps zero duplicate original inside Originals/!
        #expect(macAMedia.originalEntries().isEmpty)

        // Verify wire privacy: zero `linkedOriginalPath` or external path string in /.charkle/ops/*.jsonl
        let rootFolder = try await cloudTransport.findOrCreateFolder(named: "Charkle", parentID: "root")
        let metaFolder = try await cloudTransport.findOrCreateFolder(named: ".charkle", parentID: rootFolder.id)
        let opsFolder = try await cloudTransport.findOrCreateFolder(named: "ops", parentID: metaFolder.id)
        let opFiles = try await cloudTransport.listFiles(inFolderID: opsFolder.id)
        #expect(!opFiles.isEmpty)
        for opFile in opFiles {
            let opData = try await cloudTransport.downloadData(fileID: opFile.id)
            let raw = String(decoding: opData, as: UTF8.self)
            #expect(!raw.contains("linkedOriginalPath"))
            #expect(!raw.contains("UserDesignFolder"))
        }

        // Mac B pulls metadata and downloads the exact original uploaded from Mac A's linked source folder!
        _ = try await cloudMacB.syncNow()
        let syncedOnB = try #require(try await cloudMacB.fetchAsset(id: linked.id))
        #expect(!syncedOnB.isLinkedOriginal)
        let downloadedOnB = try await cloudMacB.originalURL(for: linked.id)
        #expect(try Data(contentsOf: downloadedOnB) == cloudBytes)
    }

    @Test("P0: permanently deleting an externally modified linked original writes no mismatched MD5 tombstone and preserves unrelated cloud files")
    func permanentDeleteOfExternallyModifiedLinkedOriginalPreservesUnrelatedCloudFile() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let macADir = workspace.appending(path: "MacA", directoryHint: .isDirectory)
        let macBDir = workspace.appending(path: "MacB", directoryHint: .isDirectory)
        let externalDir = workspace.appending(path: "ExternalSource", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)

        let bytesA = try BackendFixture.artwork("#D95D48")
        let bytesB = try BackendFixture.artwork("#2E6F95")
        let digestA = try digestOfData(bytesA, in: workspace, name: "probe-a.png")
        let digestB = try digestOfData(bytesB, in: workspace, name: "probe-b.png")
        #expect(digestA.sha256 != digestB.sha256)
        #expect(digestA.md5 != digestB.md5)

        let externalFile = externalDir.appending(path: "linked-edit.png")
        try bytesA.write(to: externalFile)

        let transport = InMemoryDriveTransport(pageSize: 50)
        let macA = try BackendFixture.makeEngine(macADir, transport: transport)
        let macB = try BackendFixture.makeEngine(macBDir, transport: transport)
        try await macA.saveSyncConfig(BackendFixture.syncConfig())
        try await macB.saveSyncConfig(BackendFixture.syncConfig())

        // 1. Mac B uploads an independent asset with bytes B, and Drive also holds an unbound
        //    independent cloud file with bytes B (the exact `existing == nil` target `deletedMD5s` scans).
        let independentB = try #require(
            try await macB.ingest(
                [.imageData(bytesB, suggestedName: "independent-b.png", sourceURL: nil)],
                targetFolderID: nil,
                targetBoardID: nil
            ).first
        )
        _ = try await macB.syncNow()
        let independentBRemoteID = try #require(try await macB.fetchAsset(id: independentB.id)?.driveFileID)

        let rootFolder = try await transport.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let inboxFolder = try await transport.findOrCreateFolder(named: "Inbox", parentID: rootFolder.id)
        let unboundRemoteB = try await transport.uploadData(
            bytesB,
            name: "unbound-cloud-b.png",
            mimeType: "image/png",
            parentID: inboxFolder.id,
            existingFileID: nil
        )

        // 2. Mac A imports linked file with content A -> external file is modified in-place to B
        //    -> Mac A moves the linked asset to Trash and permanently deletes it.
        let linkedA = try #require(
            try await macA.ingest([.linkedFileURL(externalFile)], targetFolderID: nil, targetBoardID: nil).first
        )
        #expect(linkedA.contentHash == digestA.sha256)
        try bytesB.write(to: externalFile)

        _ = try await macA.updateAssets(AssetBatchPatch(assetIDs: [linkedA.id], isTrashed: true))
        let deleteResult = try await macA.permanentlyDeleteTrashedAssets(ids: [linkedA.id])
        #expect(deleteResult.deletedIDs == [linkedA.id])

        // Verify tombstone integrity: content tombstone records SHA256(A) with `md5 == nil`,
        // and NO `deleted.md5.<MD5(B)>` tombstone is ever written!
        let contentFP: DeletedAssetFingerprint? = try await macA.database.state("deleted.content." + digestA.sha256)
        #expect(contentFP?.sha256 == digestA.sha256)
        #expect(contentFP?.md5 == nil)
        let mismatchedMD5FP: DeletedAssetFingerprint? = try await macA.database.state("deleted.md5." + digestB.md5)
        #expect(mismatchedMD5FP == nil)

        // 3. Run sync on Mac A and Mac B: unrelated cloud files containing B MUST remain completely intact,
        //    and the external source file B on Mac A's disk MUST remain untouched.
        _ = try await macA.syncNow()
        _ = try await macB.syncNow()

        let inboxFilesAfter = try await transport.listFiles(inFolderID: inboxFolder.id)
        #expect(inboxFilesAfter.contains(where: { $0.id == independentBRemoteID }))
        #expect(inboxFilesAfter.contains(where: { $0.id == unboundRemoteB.id }))
        #expect(try await transport.downloadData(fileID: independentBRemoteID) == bytesB)
        #expect(try await transport.downloadData(fileID: unboundRemoteB.id) == bytesB)

        // Mac B's independent asset and Mac A's synced copy both survive intact.
        #expect(try await macB.fetchAsset(id: independentB.id)?.isTrashed == false)
        #expect(try await macA.fetchAsset(id: independentB.id)?.isTrashed == false)
        #expect(FileManager.default.fileExists(atPath: externalFile.path))
        #expect(try Data(contentsOf: externalFile) == bytesB)

        // 4. Deduplication `.permanentlyDelete` path must enforce the identical SHA-256 verification.
        let dedupKeep = try #require(
            try await macA.ingest(
                [.imageData(bytesA, suggestedName: "dedup-keep.png", sourceURL: nil)],
                targetFolderID: nil,
                targetBoardID: nil
            ).first
        )
        let dedupLinkedFile = externalDir.appending(path: "dedup-linked.png")
        try bytesA.write(to: dedupLinkedFile)
        let dedupDrop = try #require(
            try await macA.ingest([.linkedFileURL(dedupLinkedFile)], targetFolderID: nil, targetBoardID: nil).first
        )
        try bytesB.write(to: dedupLinkedFile)
        _ = try await macA.resolveDuplicateGroups(
            [DeduplicationResolutionPlan(keepAssetID: dedupKeep.id, removeAssetIDs: [dedupDrop.id])],
            disposal: .permanentlyDelete,
            mergeMetadata: false
        )
        let dedupMismatchedMD5FP: DeletedAssetFingerprint? = try await macA.database.state("deleted.md5." + digestB.md5)
        #expect(dedupMismatchedMD5FP == nil)
        #expect(try Data(contentsOf: dedupLinkedFile) == bytesB)
    }

    @Test("P0 defense-in-depth: legacy poisoned deleted.md5 tombstone self-heals instead of trashing unrelated cloud file")
    func legacyPoisonedMD5TombstoneSelfHealsAndPreservesUnrelatedFile() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let bytesA = try BackendFixture.artwork("#C8553D")
        let bytesB = try BackendFixture.artwork("#4A7C59")
        let digestA = try digestOfData(bytesA, in: workspace, name: "legacy-a.png")
        let digestB = try digestOfData(bytesB, in: workspace, name: "legacy-b.png")

        let transport = InMemoryDriveTransport(pageSize: 50)
        let rootFolder = try await transport.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let inboxFolder = try await transport.findOrCreateFolder(named: "Inbox", parentID: rootFolder.id)
        let unrelatedRemoteB = try await transport.uploadData(
            bytesB,
            name: "unrelated-b.png",
            mimeType: "image/png",
            parentID: inboxFolder.id,
            existingFileID: nil
        )

        let engine = try BackendFixture.makeEngine(workspace.appending(path: "MacA"), transport: transport)
        try await engine.saveSyncConfig(BackendFixture.syncConfig())

        // Simulate a poisoned tombstone written by an older version before the fix:
        // `sha256` belongs to A while `md5` belongs to B.
        let poisoned = DeletedAssetFingerprint(
            assetID: UUID(),
            sha256: digestA.sha256,
            md5: digestB.md5,
            fileName: "old-linked.png",
            deletedAt: Date()
        )
        try await engine.database.setState("deleted.content." + digestA.sha256, poisoned)
        try await engine.database.setState("deleted.md5." + digestB.md5, poisoned)

        _ = try await engine.syncNow()

        // Unrelated remote file B MUST remain intact on Drive (not trashed) and be safely discovered.
        let inboxFiles = try await transport.listFiles(inFolderID: inboxFolder.id)
        #expect(inboxFiles.contains(where: { $0.id == unrelatedRemoteB.id }))
        #expect(try await transport.downloadData(fileID: unrelatedRemoteB.id) == bytesB)

        // Poisoned legacy `deleted.md5.*` entry is self-healed out of SQLite state.
        let remainingMD5FP: DeletedAssetFingerprint? = try await engine.database.state("deleted.md5." + digestB.md5)
        #expect(remainingMD5FP == nil)
        let healedContentFP: DeletedAssetFingerprint? = try await engine.database.state("deleted.content." + digestA.sha256)
        #expect(healedContentFP?.md5 == nil)
    }

    @Test("P1: concurrent external edit during upload uses immutable snapshot so remote bytes, contentHash, sync ops, and second-device SHA-256 download match 100%")
    func concurrentExternalEditDuringUploadPreservesHashIntegrityAcrossDevicesAndSecondaryBackend() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let macADir = workspace.appending(path: "MacA", directoryHint: .isDirectory)
        let macBDir = workspace.appending(path: "MacB", directoryHint: .isDirectory)
        let externalDir = workspace.appending(path: "ExternalWorkingDir", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)

        let bytesA = try BackendFixture.artwork("#D95D48")
        let bytesB = try BackendFixture.artwork("#3D6A99")
        let bytesC = try BackendFixture.artwork("#4D7C5F")
        let bytesD = try BackendFixture.artwork("#8E5EA2")
        let digestB = try digestOfData(bytesB, in: workspace, name: "toctou-b.png")
        let digestC = try digestOfData(bytesC, in: workspace, name: "toctou-c.png")
        let digestD = try digestOfData(bytesD, in: workspace, name: "toctou-d.png")

        let externalFile = externalDir.appending(path: "keyframe.png")
        try bytesA.write(to: externalFile)

        let backingTransport = InMemoryDriveTransport(pageSize: 50)
        let hookTransport = UploadHookDriveTransport(wrapping: backingTransport)
        let macADB = try LibraryDatabase()
        let macAMedia = try MediaPipeline(directory: macADir)
        let macA = LiveCharkleEngine(database: macADB, media: macAMedia, transport: hookTransport)
        let macB = try BackendFixture.makeEngine(macBDir, transport: backingTransport)
        try await macA.saveSyncConfig(BackendFixture.syncConfig())
        try await macB.saveSyncConfig(BackendFixture.syncConfig())

        // 1. Initial upload TOCTOU: import with A, edit external file to B before sync,
        //    then mutate external file to C inside `uploadFile` before transport reads `localURL`.
        let linked = try #require(
            try await macA.ingest([.linkedFileURL(externalFile)], targetFolderID: nil, targetBoardID: nil).first
        )
        try bytesB.write(to: externalFile)

        let externalStandardPath = externalFile.resolvingSymlinksInPath().standardizedFileURL.path
        await hookTransport.configureBeforeUploadFile { localURL, name in
            guard name.hasSuffix(".png") else { return }
            #expect(localURL.resolvingSymlinksInPath().standardizedFileURL.path != externalStandardPath)
            try bytesC.write(to: externalFile)
        }

        _ = try await macA.syncNow()

        let uploadedOnA = try #require(try await macA.fetchAsset(id: linked.id))
        let remoteID = try #require(uploadedOnA.driveFileID)
        #expect(uploadedOnA.contentHash == digestB.sha256)
        #expect(uploadedOnA.fileSizeBytes == digestB.bytes)
        #expect(try await backingTransport.downloadData(fileID: remoteID) == bytesB)
        #expect(try Data(contentsOf: externalFile) == bytesC)

        // Verify published sync ops advertise the exact uploaded digest B (no torn SHA-256).
        struct PublishedOpLine: Decodable {
            let seq: Int64
            let operation: SyncOperation
        }
        let rootFolder = try await backingTransport.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let metaFolder = try await backingTransport.findOrCreateFolder(named: ".charkle", parentID: rootFolder.id)
        let opsFolder = try await backingTransport.findOrCreateFolder(named: "ops", parentID: metaFolder.id)
        let opFiles = try await backingTransport.listFiles(inFolderID: opsFolder.id)
        let decoder = JSONDecoder()
        var publishedHashes: [String] = []
        var publishedSizes: [Int64] = []
        for opFile in opFiles {
            let opData = try await backingTransport.downloadData(fileID: opFile.id)
            for rawLine in String(decoding: opData, as: UTF8.self).split(separator: "\n") where !rawLine.isEmpty {
                let entry = try decoder.decode(PublishedOpLine.self, from: Data(rawLine.utf8))
                if case .asset(let delta) = entry.operation.change, delta.id == linked.id {
                    if let hashField = delta.fields["contentHash"],
                       let decodedHash = try? decoder.decode(String.self, from: hashField) {
                        publishedHashes.append(decodedHash)
                    }
                    if let sizeField = delta.fields["fileSizeBytes"],
                       let decodedSize = try? decoder.decode(Int64.self, from: sizeField) {
                        publishedSizes.append(decodedSize)
                    }
                }
            }
        }
        #expect(publishedHashes.last == digestB.sha256)
        #expect(publishedSizes.last == digestB.bytes)
        #expect(!publishedHashes.contains(digestC.sha256))

        // Verify staging snapshot directory was fully cleaned up.
        let stagingLeftovers = (try? FileManager.default.contentsOfDirectory(atPath: macAMedia.staging.path)) ?? []
        #expect(!stagingLeftovers.contains(where: { $0.hasPrefix("upload-batch-") || $0.hasPrefix("upload-snapshot-") }))

        // Mac B syncs and fetches on-demand original -> strict SHA-256 verification succeeds with exact bytes B.
        _ = try await macB.syncNow()
        let syncedOnB = try #require(try await macB.fetchAsset(id: linked.id))
        #expect(syncedOnB.contentHash == digestB.sha256)
        #expect(syncedOnB.fileSizeBytes == digestB.bytes)
        let downloadedOnB = try await macB.originalURL(for: linked.id)
        #expect(try Data(contentsOf: downloadedOnB) == bytesB)

        // 2. In-place replaceOriginal TOCTOU: refresh external edit C into SQLite, then mutate external file to D
        //    inside `uploadFile` during replacement upload.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(20)], ofItemAtPath: externalFile.path)
        let refreshedC = try #require(try await macA.refreshOriginalAfterExternalEdit(assetID: linked.id))
        #expect(refreshedC.contentHash == digestC.sha256)

        await hookTransport.configureBeforeUploadFile { localURL, name in
            guard name.hasSuffix(".png") else { return }
            #expect(localURL.resolvingSymlinksInPath().standardizedFileURL.path != externalStandardPath)
            try bytesD.write(to: externalFile)
        }
        _ = try await macA.syncNow()

        let replacedOnA = try #require(try await macA.fetchAsset(id: linked.id))
        let replacedRemoteID = try #require(replacedOnA.driveFileID)
        #expect(replacedOnA.contentHash == digestC.sha256)
        #expect(replacedOnA.fileSizeBytes == digestC.bytes)
        #expect(try await backingTransport.downloadData(fileID: replacedRemoteID) == bytesC)
        #expect(try Data(contentsOf: externalFile) == bytesD)
        let inboxAfterReplace = try await backingTransport.listFiles(inFolderID: try await backingTransport.findOrCreateFolder(named: "Inbox", parentID: rootFolder.id).id)
        #expect(inboxAfterReplace.map(\.id) == [replacedRemoteID])

        _ = try await macB.syncNow()
        let refreshedOnB = try #require(try await macB.fetchAsset(id: linked.id))
        #expect(refreshedOnB.contentHash == digestC.sha256)
        let downloadedCOnB = try await macB.originalURL(for: linked.id)
        #expect(try Data(contentsOf: downloadedCOnB) == bytesC)

        // 3. Secondary backend mirror TOCTOU: external file currently holds D; mutate it back to A during
        //    secondary mirror upload -> secondary backend must upload exact snapshot D and bind `SHA256(D)`.
        let secondaryBacking = InMemoryDriveTransport(pageSize: 50)
        let secondaryHook = UploadHookDriveTransport(wrapping: secondaryBacking)
        await secondaryHook.configureBeforeUploadFile { localURL, name in
            guard name.hasSuffix(".png") else { return }
            #expect(localURL.resolvingSymlinksInPath().standardizedFileURL.path != externalStandardPath)
            try bytesA.write(to: externalFile)
        }
        let secondaryBackendID = UUID()
        let secondarySync = DriveSyncEngine(database: macADB, media: macAMedia, intelligence: IntelligenceEngine())
        _ = try await secondarySync.sync(
            using: secondaryHook,
            config: BackendFixture.syncConfig(),
            options: SyncExecutionOptions(
                backendID: secondaryBackendID,
                isPrimaryBackend: false,
                deferOpPruning: true,
                deferProjectionClearing: true
            )
        )
        let secondaryRoot = try await secondaryBacking.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let secondaryInbox = try await secondaryBacking.findOrCreateFolder(named: "Inbox", parentID: secondaryRoot.id)
        let secondaryFiles = try await secondaryBacking.listFiles(inFolderID: secondaryInbox.id)
        let mirroredFile = try #require(secondaryFiles.first(where: { $0.name.hasSuffix(".png") }))
        #expect(try await secondaryBacking.downloadData(fileID: mirroredFile.id) == bytesD)
        let secondaryScope = "remote.backend.\(secondaryBackendID.uuidString)." + DriveFiles.stableUUID(
            "\(secondaryHook.displayName):charkle@example.invalid:\(secondaryRoot.id)"
        ).uuidString
        let secondaryBindings: [String: SecondaryAssetBinding] = try await macADB.state(
            DriveSyncEngine.scopedRemoteAssetsKey(for: secondaryScope)
        ) ?? [:]
        #expect(secondaryBindings[linked.id.uuidString]?.contentHash == digestD.sha256)
        let stagingAfterSecondary = (try? FileManager.default.contentsOfDirectory(atPath: macAMedia.staging.path)) ?? []
        #expect(!stagingAfterSecondary.contains(where: { $0.hasPrefix("secondary-upload-") || $0.hasPrefix("upload-snapshot-") }))
    }

    @Test("P1: remote MD5 mismatch after upload aborts binding and cleans up mismatched remote file")
    func remoteMD5MismatchAbortsBinding() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let externalFile = workspace.appending(path: "integrity.png")
        let bytesA = try BackendFixture.artwork("#249A4B")
        try bytesA.write(to: externalFile)

        let backingTransport = InMemoryDriveTransport(pageSize: 50)
        let hookTransport = UploadHookDriveTransport(wrapping: backingTransport)
        await hookTransport.setTamperedMD5ForAssetUploads("00000000000000000000000000000000")

        let engine = try BackendFixture.makeEngine(workspace.appending(path: "MacA"), transport: hookTransport)
        try await engine.saveSyncConfig(BackendFixture.syncConfig())
        let linked = try #require(
            try await engine.ingest([.linkedFileURL(externalFile)], targetFolderID: nil, targetBoardID: nil).first
        )

        await #expect(throws: DriveTransportError.self) {
            _ = try await engine.syncNow()
        }

        // Asset must stay unbound with its original contentHash, and the orphaned remote file must be trashed.
        let afterFailure = try #require(try await engine.fetchAsset(id: linked.id))
        #expect(afterFailure.driveFileID == nil)
        #expect(afterFailure.contentHash == linked.contentHash)

        let rootFolder = try await backingTransport.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let inboxFolder = try await backingTransport.findOrCreateFolder(named: "Inbox", parentID: rootFolder.id)
        let remainingInboxFiles = try await backingTransport.listFiles(inFolderID: inboxFolder.id)
        #expect(remainingInboxFiles.isEmpty)
    }

    @Test("P1: snapshot staging uses short UUID name (long extensions succeed) and snapshot failure never publishes or acknowledges content ops")
    func snapshotShortNameAndFailurePreservesPendingContentOp() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let externalDir = workspace.appending(path: "LongExtSource", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)

        // 1. Verify an extreme 225-char extension still snapshots and syncs cleanly without APFS ENAMETOOLONG.
        let longExtension = String(repeating: "x", count: 225)
        let longExtFile = externalDir.appending(path: "a.\(longExtension)")
        let bytesA = Data("initial long extension content A".utf8)
        let bytesB = Data("updated long extension content B".utf8)
        try bytesA.write(to: longExtFile)

        let transport = InMemoryDriveTransport(pageSize: 50)
        let engine = try BackendFixture.makeEngine(workspace.appending(path: "MacA"), transport: transport)
        try await engine.saveSyncConfig(BackendFixture.syncConfig())

        let linked = try #require(
            try await engine.ingest([.linkedFileURL(longExtFile)], targetFolderID: nil, targetBoardID: nil).first
        )
        _ = try await engine.syncNow()
        let syncedInitial = try #require(try await engine.fetchAsset(id: linked.id))
        let initialRemoteID = try #require(syncedInitial.driveFileID)
        #expect(try await transport.downloadData(fileID: initialRemoteID) == bytesA)

        // 2. Edit externally, refresh content op for B, then make the file unreadable (chmod 0o000) so
        //    createDigestedSnapshot fails with EACCES during replaceOriginal.
        try bytesB.write(to: longExtFile)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(20)], ofItemAtPath: longExtFile.path)
        let refreshedB = try #require(try await engine.refreshOriginalAfterExternalEdit(assetID: linked.id))
        let digestB = try digestOfData(bytesB, in: workspace, name: "longext-b.bin")
        #expect(refreshedB.contentHash == digestB.sha256)

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: longExtFile.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: longExtFile.path)
        }

        await #expect(throws: (any Error).self) {
            _ = try await engine.syncNow()
        }

        // Pending content op MUST remain unacknowledged, remote MUST still hold A, and ops/ MUST NOT publish B's hash.
        #expect(try await engine.database.pendingContentAssetIDs().contains(linked.id))
        #expect(try await transport.downloadData(fileID: initialRemoteID) == bytesA)
        let rootFolder = try await transport.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let metaFolder = try await transport.findOrCreateFolder(named: ".charkle", parentID: rootFolder.id)
        let opsFolder = try await transport.findOrCreateFolder(named: "ops", parentID: metaFolder.id)
        let publishedHashesBeforeRestore = try await decodePublishedContentHashes(for: linked.id, opsFolderID: opsFolder.id, transport: transport)
        #expect(!publishedHashesBeforeRestore.contains(digestB.sha256))

        // 3. Restore read permission -> next sync uploads B cleanly and publishes B's hash.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: longExtFile.path)
        _ = try await engine.syncNow()
        let finalAsset = try #require(try await engine.fetchAsset(id: linked.id))
        let finalRemoteID = try #require(finalAsset.driveFileID)
        #expect(try await transport.downloadData(fileID: finalRemoteID) == bytesB)
        #expect(try await engine.database.pendingContentAssetIDs().isEmpty)
        let publishedHashesAfterRestore = try await decodePublishedContentHashes(for: linked.id, opsFolderID: opsFolder.id, transport: transport)
        #expect(publishedHashesAfterRestore.last == digestB.sha256)
    }

    @Test("P1: primary and secondary replaceOriginal checksum failure preserves original remote bytes and leaves zero garbage copies")
    func replaceOriginalChecksumFailurePreservesOriginalRemoteOnPrimaryAndSecondary() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let externalFile = workspace.appending(path: "replace-guard.png")
        let bytesA = try BackendFixture.artwork("#D95D48")
        let bytesB = try BackendFixture.artwork("#2E6F95")
        try bytesA.write(to: externalFile)

        // --- Primary backend ---
        let primaryBacking = InMemoryDriveTransport(pageSize: 50)
        let primaryHook = UploadHookDriveTransport(wrapping: primaryBacking)
        let macADB = try LibraryDatabase()
        let macAMedia = try MediaPipeline(directory: workspace.appending(path: "MacA"))
        let engine = LiveCharkleEngine(database: macADB, media: macAMedia, transport: primaryHook)
        try await engine.saveSyncConfig(BackendFixture.syncConfig())

        let asset = try #require(
            try await engine.ingest([.linkedFileURL(externalFile)], targetFolderID: nil, targetBoardID: nil).first
        )
        _ = try await engine.syncNow()
        let initialPrimary = try #require(try await engine.fetchAsset(id: asset.id))
        let initialPrimaryID = try #require(initialPrimary.driveFileID)
        let primaryRoot = try await primaryBacking.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let primaryInbox = try await primaryBacking.findOrCreateFolder(named: "Inbox", parentID: primaryRoot.id)
        #expect(try await primaryBacking.downloadData(fileID: initialPrimaryID) == bytesA)

        // --- Secondary backend initial mirror of A ---
        let secondaryBacking = InMemoryDriveTransport(pageSize: 50)
        let secondaryHook = UploadHookDriveTransport(wrapping: secondaryBacking)
        let secondaryBackendID = UUID()
        let secondarySync = DriveSyncEngine(database: macADB, media: macAMedia, intelligence: IntelligenceEngine())
        _ = try await secondarySync.sync(
            using: secondaryHook,
            config: BackendFixture.syncConfig(),
            options: SyncExecutionOptions(
                backendID: secondaryBackendID,
                isPrimaryBackend: false,
                deferOpPruning: true,
                deferProjectionClearing: true
            )
        )
        let secondaryRoot = try await secondaryBacking.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let secondaryInbox = try await secondaryBacking.findOrCreateFolder(named: "Inbox", parentID: secondaryRoot.id)
        let initialSecondaryFile = try #require(try await secondaryBacking.listFiles(inFolderID: secondaryInbox.id).first)
        #expect(try await secondaryBacking.downloadData(fileID: initialSecondaryFile.id) == bytesA)

        // Now edit external file to B and refresh content op.
        try bytesB.write(to: externalFile)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(20)], ofItemAtPath: externalFile.path)
        _ = try await engine.refreshOriginalAfterExternalEdit(assetID: asset.id)

        // 1. Inject wire corruption on primary replaceOriginal -> MUST fail, preserve A at initialPrimaryID, leave ZERO bad copies.
        await primaryHook.setCorruptPayloadForAssetUploads(Data("corrupt-primary-bytes".utf8))
        await #expect(throws: DriveTransportError.self) {
            _ = try await engine.syncNow()
        }
        let primaryFilesAfterFailure = try await primaryBacking.listFiles(inFolderID: primaryInbox.id)
        #expect(primaryFilesAfterFailure.map(\.id) == [initialPrimaryID])
        #expect(try await primaryBacking.downloadData(fileID: initialPrimaryID) == bytesA)
        #expect(try await engine.fetchAsset(id: asset.id)?.driveFileID == initialPrimaryID)

        // 2. Inject wire corruption on secondary replaceOriginal -> MUST fail, preserve A at initialSecondaryFile.id, leave ZERO bad copies.
        await secondaryHook.setCorruptPayloadForAssetUploads(Data("corrupt-secondary-bytes".utf8))
        await #expect(throws: DriveTransportError.self) {
            _ = try await secondarySync.sync(
                using: secondaryHook,
                config: BackendFixture.syncConfig(),
                options: SyncExecutionOptions(
                    backendID: secondaryBackendID,
                    isPrimaryBackend: false,
                    deferOpPruning: true,
                    deferProjectionClearing: true
                )
            )
        }
        let secondaryFilesAfterFailure = try await secondaryBacking.listFiles(inFolderID: secondaryInbox.id)
        #expect(secondaryFilesAfterFailure.map(\.id) == [initialSecondaryFile.id])
        #expect(try await secondaryBacking.downloadData(fileID: initialSecondaryFile.id) == bytesA)

        // 3. Clear corruption on both transports -> retry succeeds cleanly with ONLY 1 clean file containing B in each Inbox!
        await primaryHook.setCorruptPayloadForAssetUploads(nil)
        await secondaryHook.setCorruptPayloadForAssetUploads(nil)
        _ = try await secondarySync.sync(
            using: secondaryHook,
            config: BackendFixture.syncConfig(),
            options: SyncExecutionOptions(
                backendID: secondaryBackendID,
                isPrimaryBackend: false,
                deferOpPruning: true,
                deferProjectionClearing: true
            )
        )
        _ = try await engine.syncNow()

        let primaryFilesAfterRetry = try await primaryBacking.listFiles(inFolderID: primaryInbox.id)
        #expect(primaryFilesAfterRetry.count == 1)
        #expect(primaryFilesAfterRetry[0].name == asset.fileName)
        #expect(try await primaryBacking.downloadData(fileID: primaryFilesAfterRetry[0].id) == bytesB)

        let secondaryFilesAfterRetry = try await secondaryBacking.listFiles(inFolderID: secondaryInbox.id)
        #expect(secondaryFilesAfterRetry.count == 1)
        #expect(secondaryFilesAfterRetry[0].name == asset.fileName)
        #expect(try await secondaryBacking.downloadData(fileID: secondaryFilesAfterRetry[0].id) == bytesB)
    }

    @Test("P0: MountedVolume path-based tombstone verifies content identity so a brand-new file at the same path is never mis-deleted")
    func mountedVolumePathTombstonePreservesNewFileAtSamePath() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let mountRoot = workspace.appending(path: "Mount", directoryHint: .isDirectory)
        let inboxDir = mountRoot.appending(path: "Charkle/Inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)

        let bytesA = Data("original mounted file content A".utf8)
        let bytesB = Data("brand new replacement file content B".utf8)
        let bytesC = Data("third file placed before delete sync C".utf8)
        let digestA = try digestOfData(bytesA, in: workspace, name: "mnt-a.txt")
        let targetPath = inboxDir.appending(path: "foo.txt")
        try bytesA.write(to: targetPath)

        let transport = MountedVolumeTransport(mountPath: mountRoot.path, rootFolderName: "Charkle", requireDedicatedMount: false)
        let appSupport = workspace.appending(path: "AppSupport", directoryHint: .isDirectory)
        let media = try MediaPipeline(directory: appSupport)
        let db = try LibraryDatabase(url: appSupport.appending(path: "Library.sqlite3"))
        let engine = LiveCharkleEngine(database: db, media: media, transport: transport)
        try await engine.saveSyncConfig(DriveSyncConfig(
            mode: .localOnly,
            rootFolderName: "Charkle",
            localLibraryPath: mountRoot.appending(path: "Charkle").path,
            autoSyncIntervalSeconds: 0,
            syncThumbnails: false,
            syncEmbeddings: false
        ))

        // 1. Discover foo.txt (A), trash and permanently delete it, then sync to remove A.
        _ = try await engine.syncNow()
        let firstAsset = try #require(try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true)).first(where: { $0.fileName == "foo.txt" }))
        let mountedID = try #require(firstAsset.driveFileID)
        #expect(mountedID == MountedVolumeTransport.pathIDPrefix + "Charkle/Inbox/foo.txt")

        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [firstAsset.id], isTrashed: true))
        try await engine.permanentlyDeleteAssets(ids: [firstAsset.id])
        _ = try await engine.syncNow()
        #expect(!FileManager.default.fileExists(atPath: targetPath.path))

        // 2. Even if a lingering `deleted.drive.mounted-path:...` tombstone (both content-bound OR legacy Bool)
        //    exists when a brand-new file B arrives at the exact same path, sync MUST preserve and discover B!
        try bytesB.write(to: targetPath)
        try await db.setState(
            "deleted.drive." + mountedID,
            DeletedDriveMarker(sha256: digestA.sha256, fileSizeBytes: digestA.bytes)
        )
        _ = try await engine.syncNow()
        #expect(FileManager.default.fileExists(atPath: targetPath.path))
        #expect(try Data(contentsOf: targetPath) == bytesB)
        let rediscoveredB = try #require(try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true)).first(where: { $0.fileName == "foo.txt" }))
        #expect(rediscoveredB.contentHash == (try digestOfData(bytesB, in: workspace, name: "mnt-b.txt")).sha256)

        // 3. Permanently delete B locally, then BEFORE delete sync runs, another user/device puts C at the exact
        //    same path -> sync MUST NOT delete C, MUST clear stale `local.delete.asset.*`, and MUST discover C!
        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [rediscoveredB.id], isTrashed: true))
        try await engine.permanentlyDeleteAssets(ids: [rediscoveredB.id])
        try bytesC.write(to: targetPath)

        _ = try await engine.syncNow()
        #expect(FileManager.default.fileExists(atPath: targetPath.path))
        #expect(try Data(contentsOf: targetPath) == bytesC)
        let rediscoveredC = try #require(try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true)).first(where: { $0.fileName == "foo.txt" }))
        #expect(rediscoveredC.contentHash == (try digestOfData(bytesC, in: workspace, name: "mnt-c.txt")).sha256)
        let lingeringLocalDelete: LocalMountedDeleteTarget? = try await db.state("local.delete.asset." + rediscoveredB.id.uuidString)
        #expect(lingeringLocalDelete == nil)
    }

    @Test("P0: concurrent remote overwrite between content-tombstone hash check and trashFile preserves new content B")
    func concurrentRemoteOverwriteAfterTombstoneHashCheckPreservesNewContent() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let bytesA = try BackendFixture.artwork("#C8553D")
        let bytesB = try BackendFixture.artwork("#2E6F95")
        let digestA = try digestOfData(bytesA, in: workspace, name: "race-a.png")
        let digestB = try digestOfData(bytesB, in: workspace, name: "race-b.png")

        // Case 1: Phase 1 `deletedMD5s` path (remote overwritten A -> B right after `remoteFileMatchesHash` downloads A).
        do {
            let backing = InMemoryDriveTransport(pageSize: 50)
            let hook = UploadHookDriveTransport(wrapping: backing)
            let root = try await backing.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
            let inbox = try await backing.findOrCreateFolder(named: "Inbox", parentID: root.id)
            let remoteFile = try await backing.uploadData(
                bytesA,
                name: "raced.png",
                mimeType: "image/png",
                parentID: inbox.id,
                existingFileID: nil
            )

            let engine = try BackendFixture.makeEngine(workspace.appending(path: "RacePhase1"), transport: hook)
            try await engine.saveSyncConfig(BackendFixture.syncConfig())
            let fp = DeletedAssetFingerprint(
                assetID: UUID(),
                sha256: digestA.sha256,
                md5: digestA.md5,
                fileName: "raced.png",
                deletedAt: Date()
            )
            try await engine.database.setState("deleted.content." + digestA.sha256, fp)
            try await engine.database.setState("deleted.md5." + digestA.md5, fp)

            let mutatedOnce = Mutex(false)
            await hook.configureAfterDownloadFile { downloadedID in
                guard downloadedID == remoteFile.id else { return }
                let shouldMutate = mutatedOnce.withLock { done in
                    if done { return false }
                    done = true
                    return true
                }
                if shouldMutate {
                    _ = try await backing.uploadData(
                        bytesB,
                        name: "raced.png",
                        mimeType: "image/png",
                        parentID: inbox.id,
                        existingFileID: remoteFile.id
                    )
                }
            }

            _ = try await engine.syncNow()

            // Remote file MUST NOT be trashed and MUST keep bytes B; no permanent `deleted.drive.<id>` written!
            #expect(try await backing.downloadData(fileID: remoteFile.id) == bytesB)
            let marker: DeletedDriveMarker? = try await engine.database.state("deleted.drive." + remoteFile.id)
            #expect(marker == nil)

            // Subsequent sync reconciles the deferred updated file B cleanly.
            _ = try await engine.syncNow()
            let discovered = try #require(try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true)).first(where: { $0.driveFileID == remoteFile.id }))
            #expect(discovered.contentHash == digestB.sha256)
        }

        // Case 2: Phase 2 `.deletedLocally` path (only `deleted.content.*`, remote overwritten A -> B during Phase 2 download).
        do {
            let backing = InMemoryDriveTransport(pageSize: 50)
            let hook = UploadHookDriveTransport(wrapping: backing)
            let root = try await backing.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
            let inbox = try await backing.findOrCreateFolder(named: "Inbox", parentID: root.id)
            let remoteFile = try await backing.uploadData(
                bytesA,
                name: "raced-phase2.png",
                mimeType: "image/png",
                parentID: inbox.id,
                existingFileID: nil
            )

            let engine = try BackendFixture.makeEngine(workspace.appending(path: "RacePhase2"), transport: hook)
            try await engine.saveSyncConfig(BackendFixture.syncConfig())
            let fp = DeletedAssetFingerprint(
                assetID: UUID(),
                sha256: digestA.sha256,
                md5: nil,
                fileName: "raced-phase2.png",
                deletedAt: Date()
            )
            try await engine.database.setState("deleted.content." + digestA.sha256, fp)

            let mutatedOnce = Mutex(false)
            await hook.configureAfterDownloadFile { downloadedID in
                guard downloadedID == remoteFile.id else { return }
                let shouldMutate = mutatedOnce.withLock { done in
                    if done { return false }
                    done = true
                    return true
                }
                if shouldMutate {
                    _ = try await backing.uploadData(
                        bytesB,
                        name: "raced-phase2.png",
                        mimeType: "image/png",
                        parentID: inbox.id,
                        existingFileID: remoteFile.id
                    )
                }
            }

            _ = try await engine.syncNow()
            #expect(try await backing.downloadData(fileID: remoteFile.id) == bytesB)
            let marker: DeletedDriveMarker? = try await engine.database.state("deleted.drive." + remoteFile.id)
            #expect(marker == nil)

            _ = try await engine.syncNow()
            let discovered = try #require(try await engine.fetchAssets(matching: FilterCriteria(onlyInbox: true)).first(where: { $0.driveFileID == remoteFile.id }))
            #expect(discovered.contentHash == digestB.sha256)
        }
    }

    @Test("P2: UF_APPEND source skips clonefile so staging snapshot stays removable, and batch uploads bound concurrent snapshots")
    func ufAppendSnapshotIsRemovableAndBatchSnapshotsStayBounded() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        // 1. UF_APPEND file must fall back to streaming copy so the staging snapshot does not inherit UF_APPEND.
        let appendSource = workspace.appending(path: "append-only.bin")
        let payload = Data("append-only protected payload".utf8)
        try payload.write(to: appendSource)
        #expect(chflags(appendSource.path, UInt32(UF_APPEND)) == 0)
        defer { _ = chflags(appendSource.path, 0) }

        let stagingDir = workspace.appending(path: "StagingTest", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let snapshot = try MediaPipeline.createDigestedSnapshot(from: appendSource, in: stagingDir)
        #expect(snapshot.url.lastPathComponent.hasSuffix(".snapshot"))
        #expect(snapshot.bytes == Int64(payload.count))
        #expect(FileManager.default.fileExists(atPath: snapshot.url.path))
        // `removeItem` MUST succeed (would fail with EPERM if `clonefile` had copied `UF_APPEND`).
        try FileManager.default.removeItem(at: snapshot.url)
        #expect(!FileManager.default.fileExists(atPath: snapshot.url.path))

        // 2. Batch upload of 12 linked files must bound peak concurrent `.snapshot` files to uploadConcurrency (<= 5).
        let batchDir = workspace.appending(path: "BatchOriginals", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)
        var inputs: [CaptureInput] = []
        for idx in 0..<12 {
            let fileURL = batchDir.appending(path: "batch-\(idx).txt")
            try Data("batch-item-\(idx)-\(UUID().uuidString)".utf8).write(to: fileURL)
            inputs.append(.linkedFileURL(fileURL))
        }

        let backing = InMemoryDriveTransport(pageSize: 50)
        let hook = UploadHookDriveTransport(wrapping: backing)
        let db = try LibraryDatabase()
        let media = try MediaPipeline(directory: workspace.appending(path: "BatchLibrary"))
        let engine = LiveCharkleEngine(database: db, media: media, transport: hook)
        try await engine.saveSyncConfig(BackendFixture.syncConfig())

        let created = try await engine.ingest(inputs, targetFolderID: nil, targetBoardID: nil)
        #expect(created.count == 12)

        let peakSnapshots = Mutex(0)
        let stagingPath = media.staging.path
        await hook.configureBeforeUploadFile { _, name in
            guard name.hasSuffix(".txt") else { return }
            let batchDirs = (try? FileManager.default.contentsOfDirectory(atPath: stagingPath)) ?? []
            var count = 0
            for dirName in batchDirs where dirName.hasPrefix("upload-batch-") {
                let dirPath = (stagingPath as NSString).appendingPathComponent(dirName)
                let files = (try? FileManager.default.contentsOfDirectory(atPath: dirPath)) ?? []
                count += files.filter { $0.hasSuffix(".snapshot") }.count
            }
            peakSnapshots.withLock { current in
                if count > current { current = count }
            }
        }

        _ = try await engine.syncNow()

        let observedPeak = peakSnapshots.withLock { $0 }
        #expect(observedPeak >= 1)
        #expect(observedPeak <= 5)
        let stagingAfter = (try? FileManager.default.contentsOfDirectory(atPath: media.staging.path)) ?? []
        #expect(!stagingAfter.contains(where: { $0.hasPrefix("upload-batch-") || $0.hasSuffix(".snapshot") }))
    }

    @Test("Switching cloud account or root folder on the same protocol re-uploads linked originals missing from the new remote")
    func sameProtocolAccountOrRootSwitchReuploadsLinkedOriginals() async throws {
        let workspace = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let externalDir = workspace.appending(path: "LinkedSource", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        let externalFile = externalDir.appending(path: "switch-target.png")
        let payload = try BackendFixture.artwork("#3B7A9E")
        try payload.write(to: externalFile)

        let macADB = try LibraryDatabase()
        let macAMedia = try MediaPipeline(directory: workspace.appending(path: "MacA"))

        // 1. Sync linked asset (inside a subfolder) to Cloud Account A under root "Charkle".
        let accountA = InMemoryDriveTransport(email: "account-a@example.invalid", pageSize: 50)
        let engineA = LiveCharkleEngine(database: macADB, media: macAMedia, transport: accountA)
        try await engineA.saveSyncConfig(BackendFixture.syncConfig())
        let folder = try await engineA.createFolder(name: "Refs", parentID: nil)
        let linked = try #require(
            try await engineA.ingest([.linkedFileURL(externalFile)], targetFolderID: folder.id, targetBoardID: nil).first
        )
        _ = try await engineA.syncNow()
        let boundOnA = try #require(try await engineA.fetchAsset(id: linked.id))
        let remoteIDOnA = try #require(boundOnA.driveFileID)
        #expect(try await accountA.downloadData(fileID: remoteIDOnA) == payload)

        // 2. Switch to a DIFFERENT root folder ("Charkle-V2") on the SAME account/protocol without wiping SQLite:
        //    linked asset's old driveFileID is absent from Charkle-V2's inventory -> MUST upload into Charkle-V2
        //    and MUST NOT steal the "Refs" folder out of old root "Charkle"!
        var rootV2Config = BackendFixture.syncConfig()
        rootV2Config.rootFolderName = "Charkle-V2"
        try await engineA.saveSyncConfig(rootV2Config)
        _ = try await engineA.syncNow()

        let boundOnV2 = try #require(try await engineA.fetchAsset(id: linked.id))
        let remoteIDOnV2 = try #require(boundOnV2.driveFileID)
        #expect(remoteIDOnV2 != remoteIDOnA)
        #expect(try await accountA.downloadData(fileID: remoteIDOnV2) == payload)
        // Old root "Charkle" still keeps its own original "Refs" folder and file untouched.
        let oldRoot = try await accountA.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let oldChildren = try await accountA.listFiles(inFolderID: oldRoot.id)
        #expect(oldChildren.contains(where: { $0.name == "Refs" }))
        #expect(try await accountA.downloadData(fileID: remoteIDOnA) == payload)

        // 3. Switch to a DIFFERENT account (Account B) on the SAME protocol -> linked asset MUST upload to Account B,
        //    and a second device syncing from Account B MUST download exact bytes passing strict SHA-256 verification!
        let accountB = InMemoryDriveTransport(email: "account-b@example.invalid", pageSize: 50)
        let engineOnB = LiveCharkleEngine(database: macADB, media: macAMedia, transport: accountB)
        try await engineOnB.saveSyncConfig(BackendFixture.syncConfig())
        _ = try await engineOnB.syncNow()

        let boundOnB = try #require(try await engineOnB.fetchAsset(id: linked.id))
        let remoteIDOnB = try #require(boundOnB.driveFileID)
        #expect(try await accountB.downloadData(fileID: remoteIDOnB) == payload)
        #expect(macAMedia.originalEntries().isEmpty)

        let peerMacB = try BackendFixture.makeEngine(workspace.appending(path: "PeerMacB"), transport: accountB)
        try await peerMacB.saveSyncConfig(BackendFixture.syncConfig())
        _ = try await peerMacB.syncNow()
        let peerAsset = try #require(try await peerMacB.fetchAssets(matching: FilterCriteria(includeTrashed: false)).first)
        let downloadedOnPeer = try await peerMacB.originalURL(for: peerAsset.id)
        #expect(try Data(contentsOf: downloadedOnPeer) == payload)
    }

    private func decodePublishedContentHashes(
        for assetID: UUID,
        opsFolderID: String,
        transport: InMemoryDriveTransport
    ) async throws -> [String] {
        struct PublishedOpLine: Decodable {
            let seq: Int64
            let operation: SyncOperation
        }
        let opFiles = try await transport.listFiles(inFolderID: opsFolderID)
        let decoder = JSONDecoder()
        var hashes: [String] = []
        for opFile in opFiles {
            let opData = try await transport.downloadData(fileID: opFile.id)
            for rawLine in String(decoding: opData, as: UTF8.self).split(separator: "\n") where !rawLine.isEmpty {
                let entry = try decoder.decode(PublishedOpLine.self, from: Data(rawLine.utf8))
                if case .asset(let delta) = entry.operation.change, delta.id == assetID,
                   let hashField = delta.fields["contentHash"],
                   let decodedHash = try? decoder.decode(String.self, from: hashField) {
                    hashes.append(decodedHash)
                }
            }
        }
        return hashes
    }

    private func digestOfData(_ data: Data, in directory: URL, name: String) throws -> (sha256: String, md5: String, bytes: Int64) {
        let probe = directory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: probe) }
        try data.write(to: probe)
        return try MediaPipeline.digests(probe)
    }
}

private actor UploadHookDriveTransport: DriveTransport {
    nonisolated let displayName = "In-memory Drive"
    private let wrapped: InMemoryDriveTransport
    private var beforeUploadFile: (@Sendable (URL, String) throws -> Void)?
    private var afterDownloadFile: (@Sendable (String) async throws -> Void)?
    private var tamperedMD5ForAssetUploads: String?
    private var corruptPayloadForAssetUploads: Data?

    init(wrapping wrapped: InMemoryDriveTransport) {
        self.wrapped = wrapped
    }

    func configureBeforeUploadFile(_ hook: (@Sendable (URL, String) throws -> Void)?) {
        beforeUploadFile = hook
    }

    func configureAfterDownloadFile(_ hook: (@Sendable (String) async throws -> Void)?) {
        afterDownloadFile = hook
    }

    func setTamperedMD5ForAssetUploads(_ md5: String?) {
        tamperedMD5ForAssetUploads = md5
    }

    func setCorruptPayloadForAssetUploads(_ data: Data?) {
        corruptPayloadForAssetUploads = data
    }

    func accountInfo() async throws -> DriveAccountInfo {
        await wrapped.accountInfo()
    }

    func fetchStartPageToken() async throws -> String {
        await wrapped.fetchStartPageToken()
    }

    func listChanges(pageToken: String) async throws -> DriveChangePage {
        try await wrapped.listChanges(pageToken: pageToken)
    }

    func findOrCreateFolder(named name: String, parentID: String) async throws -> RemoteDriveFile {
        try await wrapped.findOrCreateFolder(named: name, parentID: parentID)
    }

    func listFiles(inFolderID folderID: String) async throws -> [RemoteDriveFile] {
        try await wrapped.listFiles(inFolderID: folderID)
    }

    func downloadData(fileID: String) async throws -> Data {
        try await wrapped.downloadData(fileID: fileID)
    }

    func downloadFile(fileID: String, to destinationURL: URL) async throws {
        try await wrapped.downloadFile(fileID: fileID, to: destinationURL)
        if let afterDownloadFile {
            try await afterDownloadFile(fileID)
        }
    }

    func uploadData(
        _ data: Data,
        name: String,
        mimeType: String,
        parentID: String,
        existingFileID: String?
    ) async throws -> RemoteDriveFile {
        try await wrapped.uploadData(
            data,
            name: name,
            mimeType: mimeType,
            parentID: parentID,
            existingFileID: existingFileID
        )
    }

    func uploadFile(
        from localURL: URL,
        name: String,
        mimeType: String,
        parentID: String,
        existingFileID: String?
    ) async throws -> RemoteDriveFile {
        if let beforeUploadFile {
            try beforeUploadFile(localURL, name)
        }
        var uploaded: RemoteDriveFile
        if let corruptPayloadForAssetUploads, name.hasSuffix(".png") {
            uploaded = try await wrapped.uploadData(
                corruptPayloadForAssetUploads,
                name: name,
                mimeType: mimeType,
                parentID: parentID,
                existingFileID: existingFileID
            )
        } else {
            uploaded = try await wrapped.uploadFile(
                from: localURL,
                name: name,
                mimeType: mimeType,
                parentID: parentID,
                existingFileID: existingFileID
            )
        }
        if let tamperedMD5ForAssetUploads, name.hasSuffix(".png") {
            uploaded = RemoteDriveFile(
                id: uploaded.id,
                name: uploaded.name,
                mimeType: uploaded.mimeType,
                size: uploaded.size,
                modifiedTime: uploaded.modifiedTime,
                md5Checksum: tamperedMD5ForAssetUploads,
                parents: uploaded.parents,
                trashed: uploaded.trashed,
                thumbnailLink: uploaded.thumbnailLink
            )
        }
        return uploaded
    }

    func moveFile(
        fileID: String,
        fromParentID: String?,
        toParentID: String,
        newName: String?
    ) async throws -> RemoteDriveFile {
        try await wrapped.moveFile(
            fileID: fileID,
            fromParentID: fromParentID,
            toParentID: toParentID,
            newName: newName
        )
    }

    func trashFile(fileID: String) async throws {
        try await wrapped.trashFile(fileID: fileID)
    }

    func resolveFolder(id: String) async throws -> RemoteDriveFile {
        try await wrapped.resolveFolder(id: id)
    }

    func listSharedFolders() async throws -> [RemoteDriveFile] {
        try await wrapped.listSharedFolders()
    }
}
