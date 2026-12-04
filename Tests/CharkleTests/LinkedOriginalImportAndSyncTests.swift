import AppKit
@testable import CharkleApp
@testable import CharkleCore
import Foundation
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
}
