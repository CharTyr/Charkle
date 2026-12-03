import Foundation
import Testing
@testable import CharkleCore

@Suite("Readable originals layout")
struct ReadableOriginalsLayoutTests {
    private let contents = Data("original content".utf8)
    private let migrationKey = "migration.readableOriginalsV1"

    @Test("Storage names strip leading dots, replace unsafe characters and preserve case")
    func storageNames() {
        #expect(MediaPipeline.storageFileName(for: "  ..a/b:c\\d\te.PdF  ") == "a-b-c-d-e.PdF")
        #expect(MediaPipeline.storageFileName(for: "  ...  ") == "Original")
        #expect(MediaPipeline.storageFileName(for: "...PDF") == "Original.PDF")
        let longName = String(repeating: "稿", count: 150) + ".PnG"
        let bounded = MediaPipeline.storageFileName(for: longName)
        #expect(bounded.utf8.count <= 255)
        #expect(bounded == String(repeating: "稿", count: 83) + ".PnG")
    }

    @Test("Fallback resolution ignores hidden files, lock files and temporary saves",
          arguments: [".hidden", ".~lock.notes", ".sb-notes", "~$x.docx", "notes~", "notes.TMP", "notes.swp"])
    func ignoredCandidates(_ name: String) {
        #expect(!MediaPipeline.isOriginalCandidate(name: name))
    }

    @Test("File import writes a readable original under its asset ID")
    func importsWithReadableName() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let media = try MediaPipeline(directory: directory.appending(path: "Library"))
        let source = directory.appending(path: "Field Notes.TXT")
        try contents.write(to: source)

        let result = try await media.ingest(.fileURL(source), folderID: nil)
        #expect(result.original.lastPathComponent == "Field Notes.TXT")
        #expect(result.original.deletingLastPathComponent().lastPathComponent == result.asset.id.uuidString)
        #expect(result.original.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Originals")
        #expect(media.cachedOriginal(for: result.asset) == result.original)
        #expect(try Data(contentsOf: result.original) == contents)
        #expect(media.recentInternalWrites.contains(result.asset.id, within: 60))
    }

    @Test("Legacy files resolve without renaming and count alongside readable originals")
    func readsBothLayouts() throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let media = try MediaPipeline(directory: directory)
        let legacyAsset = AssetRecord(title: "Legacy", fileName: "Legacy.TXT")
        let legacy = legacyPath(for: legacyAsset, ext: "txt", media: media)
        try contents.write(to: legacy)
        let newAsset = AssetRecord(title: "Readable", fileName: "Readable.txt")
        let readable = try media.installOriginal(legacy, for: newAsset)

        #expect(media.cachedOriginal(for: legacyAsset)?.path == legacy.path)
        #expect(!MediaPipeline.fileExistsFast(media.originalDirectory(for: legacyAsset.id)))
        let entries = media.originalEntries()
        #expect(entries.count == 2)
        #expect(Set(entries.map { $0.url.resolvingSymlinksInPath().path })
                == Set([legacy, readable].map { $0.resolvingSymlinksInPath().path }))
        #expect(entries.allSatisfy { $0.bytes == Int64(contents.count) })
    }

    @Test("Read resolution prefers exact paths and uses the newest valid file after a rename")
    func resolvesRenamedOriginal() throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let media = try MediaPipeline(directory: directory)
        let fm = FileManager.default
        let asset = AssetRecord(title: "Notes", fileName: "Notes.docx")
        let folder = media.originalDirectory(for: asset.id)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let original = folder.appending(path: "Notes.docx")
        let older = folder.appending(path: "Older.docx")
        let newer = folder.appending(path: "Newer.docx")
        let lock = folder.appending(path: "~$x.docx")
        for (index, url) in [original, older, newer, lock].enumerated() {
            try contents.write(to: url)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(index + 1) * 60_000)],
                                 ofItemAtPath: url.path)
        }

        #expect(media.cachedOriginal(for: asset)?.path == original.path)
        try fm.removeItem(at: original)
        let legacy = legacyPath(for: asset, ext: "docx", media: media)
        try contents.write(to: legacy)
        #expect(media.cachedOriginal(for: asset)?.path == legacy.path)
        try fm.removeItem(at: legacy)
        #expect(media.cachedOriginal(for: asset)?.resolvingSymlinksInPath() == newer.resolvingSymlinksInPath())
        try fm.removeItem(at: older)
        #expect(media.cachedOriginal(for: asset)?.resolvingSymlinksInPath() == newer.resolvingSymlinksInPath())
        try fm.removeItem(at: newer)
        #expect(media.cachedOriginal(for: asset) == nil)
    }

    @Test("Cache statistics prefer the recorded filename over a newer sidecar")
    func cacheStatsUseExactStorageName() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try BackendFixture.makeEngine(directory)
        let media = await engine.media
        let database = await engine.database
        let asset = AssetRecord(title: "Notes", fileName: "Notes.docx")
        let folder = media.originalDirectory(for: asset.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try contents.write(to: media.originalPath(for: asset))
        let extra = folder.appending(path: "Another file.docx")
        try Data("Extra content with a different size".utf8).write(to: extra)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: extra.path)
        try await database.upsertAssets([asset])

        let entries = try await media.originalEntries(in: database)
        #expect(entries.count == 1)
        #expect(entries.first?.url.lastPathComponent == asset.fileName)
        #expect(entries.first?.bytes == Int64(contents.count))
    }

    @Test("Migration retries failed items, including trashed records, and marks completion once")
    func migrationRetriesPartialFailure() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try BackendFixture.makeEngine(directory)
        let media = await engine.media
        let database = await engine.database
        let fm = FileManager.default
        let alternate = AssetRecord(title: "Notes", fileName: "Notes.md")
        let blocked = AssetRecord(title: "Trashed", fileName: "Trashed.txt", isTrashed: true)
        let legacyAlternate = legacyPath(for: alternate, ext: "txt", media: media)
        let legacyBlocked = legacyPath(for: blocked, ext: "txt", media: media)
        for url in [legacyAlternate, legacyBlocked] { try contents.write(to: url) }
        let collision = media.originalPath(for: blocked)
        try fm.createDirectory(at: collision, withIntermediateDirectories: true)
        try await database.upsertAssets([alternate, blocked])
        let assets = [alternate, blocked].map { ($0.id, $0.fileName) }

        let firstPass = media.migrateLegacyOriginals(assets)
        #expect(firstPass.moved == 1 && firstPass.failed == 1)
        #expect(!MediaPipeline.fileExistsFast(legacyAlternate))
        #expect(try Data(contentsOf: media.originalPath(for: alternate)) == contents)
        #expect(await engine.migrateOriginalsToReadableLayoutIfNeeded() == 0)
        #expect(try await database.state(migrationKey, as: Bool.self) == nil)
        #expect(try Data(contentsOf: legacyBlocked) == contents)

        try fm.removeItem(at: collision)
        #expect(await engine.migrateOriginalsToReadableLayoutIfNeeded() == 1)
        #expect(try await database.state(migrationKey, as: Bool.self) == true)
        #expect(try Data(contentsOf: collision) == contents)
        #expect(await engine.migrateOriginalsToReadableLayoutIfNeeded() == 0)
        let rerun = media.migrateLegacyOriginals(assets)
        #expect(rerun.moved == 0 && rerun.failed == 0)
    }

    @Test("Migration handles extensionless flat originals and keeps an existing readable file")
    func migratesExtensionlessAndPrefersNew() throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let media = try MediaPipeline(directory: directory)
        let extensionless = AssetRecord(title: "Notes", fileName: "Notes.md")
        let oldExtensionless = legacyPath(for: extensionless, media: media)
        try contents.write(to: oldExtensionless)
        let duplicate = AssetRecord(title: "Other notes", fileName: "Other notes.txt")
        let oldDuplicate = legacyPath(for: duplicate, ext: "txt", media: media)
        let readableDuplicate = media.originalPath(for: duplicate)
        try FileManager.default.createDirectory(at: media.originalDirectory(for: duplicate.id), withIntermediateDirectories: false)
        let updatedContents = Data("new content".utf8)
        try updatedContents.write(to: readableDuplicate)
        try contents.write(to: oldDuplicate)

        let result = media.migrateLegacyOriginals([extensionless, duplicate].map { ($0.id, $0.fileName) })
        #expect(result.moved == 1 && result.failed == 0)
        #expect(try Data(contentsOf: media.originalPath(for: extensionless)) == contents)
        #expect(!MediaPipeline.fileExistsFast(oldDuplicate))
        #expect(try Data(contentsOf: readableDuplicate) == updatedContents)
        #expect(media.originalEntries().count == 2)
    }

    @Test("Installation removes replaced originals and deletion clears both layouts")
    func replacesAndRemovesOriginals() throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let media = try MediaPipeline(directory: directory)
        var asset = AssetRecord(title: "Asset", fileName: "Before.txt")
        let legacy = legacyPath(for: asset, ext: "txt", media: media)
        let source = directory.appending(path: "Input.txt")
        try contents.write(to: source)
        try contents.write(to: legacy)

        let before = try media.installOriginal(source, for: asset)
        #expect(!MediaPipeline.fileExistsFast(legacy))
        asset.fileName = "After.txt"
        let after = try media.installOriginal(source, for: asset)
        #expect(!MediaPipeline.fileExistsFast(before))
        #expect(try Data(contentsOf: after) == contents)

        try contents.write(to: legacy)
        media.removeFiles(for: asset)
        #expect(!MediaPipeline.fileExistsFast(legacy))
        #expect(!MediaPipeline.fileExistsFast(media.originalDirectory(for: asset.id)))
        #expect(media.cachedOriginal(for: asset) == nil)
    }

    @Test("Eviction cleans the asset directory and sidecars for a recoverable original")
    func evictionRemovesOriginalDirectory() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = InMemoryDriveTransport()
        let engine = try BackendFixture.makeEngine(directory, transport: transport)
        let media = await engine.media
        try await engine.saveSyncConfig(BackendFixture.syncConfig())
        let assets = try await engine.ingest([.colorSwatch(hex: "#365879", title: "Evictable")],
                                             targetFolderID: nil, targetBoardID: nil)
        let asset = try #require(assets.first)
        #expect(try await engine.syncNow().uploadedOps > 0)
        let originalDirectory = media.originalDirectory(for: asset.id)
        let sidecar = originalDirectory.appending(path: "~$lock.txt")
        try contents.write(to: sidecar)

        await engine.setCacheBudgetBytes(0)
        let stats = try await engine.evictCacheNow()
        #expect(stats.cachedOriginalCount == 0)
        #expect(!MediaPipeline.fileExistsFast(originalDirectory))
        #expect(try await engine.fetchAsset(id: asset.id)?.isLocalOriginalCached == false)
    }

    private func legacyPath(for asset: AssetRecord, ext: String? = nil, media: MediaPipeline) -> URL {
        media.originals.appending(path: asset.id.uuidString + (ext.map { "." + $0 } ?? ""), directoryHint: .notDirectory)
    }
}
