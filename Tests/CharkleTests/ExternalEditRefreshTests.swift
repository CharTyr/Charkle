import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import CharkleCore

@Suite("External original edits")
struct ExternalEditRefreshTests {
    @Test("An external image save regenerates its thumbnail, technical fields and pending content op")
    func refreshesEditedImage() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try await fixture(in: folder, name: "card.png", bytes: image(width: 28, height: 40))
        let id = fixture.imported.asset.id
        let thumbnail = fixture.media.thumbnailPath(id)
        let oldThumbnail = try Data(contentsOf: thumbnail)
        try await fixture.engine.saveSyncConfig(BackendFixture.syncConfig())

        let replacement = try image(width: 110, height: 44)
        try replacement.write(to: fixture.imported.original, options: .atomic)
        let digest = try MediaPipeline.digests(fixture.imported.original)
        let updated = try #require(try await fixture.engine.refreshOriginalAfterExternalEdit(assetID: id))

        #expect(updated.contentHash == digest.sha256)
        #expect(updated.fileSizeBytes == Int64(replacement.count))
        #expect(updated.fileSizeBytes != fixture.imported.asset.fileSizeBytes)
        #expect(updated.pixelWidth == 110 && updated.pixelHeight == 44)
        #expect(!updated.dominantColors.isEmpty)
        #expect(try Data(contentsOf: thumbnail) != oldThumbnail)
        #expect(try await fixture.database.pendingContentAssetIDs().contains(id))
        #expect(try await fixture.database.vector(for: id)?.featurePrint != nil)
        #expect(try await fixture.database.projection("thumbnails")[id.uuidString] != nil)
    }

    @Test("An internally stamped write is ignored even if the file bytes are different")
    func ignoresRecentInternalWrites() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try await fixture(in: folder, name: "card.png", bytes: image(width: 28, height: 40))
        let id = fixture.imported.asset.id
        fixture.media.recentInternalWrites.stamp(id)
        try image(width: 110, height: 44).write(to: fixture.imported.original)

        #expect(try await fixture.engine.refreshOriginalAfterExternalEdit(assetID: id) == nil)
        #expect(try await fixture.database.pendingContentAssetIDs().isEmpty)
    }

    @Test("An equal hash records a verification and unchanged size and mtime skip hashing")
    func memoizesVerifiedState() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try await fixture(in: folder, name: "Notes.txt", bytes: Data("first".utf8))
        let id = fixture.imported.asset.id
        let original = fixture.imported.original
        let fm = FileManager.default
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100_000)], ofItemAtPath: original.path)
        let state = try LiveCharkleEngine.OriginalFileState(original)
        #expect(try await fixture.engine.refreshOriginalAfterExternalEdit(assetID: id) == nil)
        #expect(try await fixture.database.pendingContentAssetIDs().isEmpty)

        try Data("other".utf8).write(to: original, options: .atomic)
        try fm.setAttributes([.modificationDate: state.modificationDate], ofItemAtPath: original.path)
        #expect(try LiveCharkleEngine.OriginalFileState(original) == state)
        #expect(try await fixture.engine.refreshOriginalAfterExternalEdit(assetID: id) == nil)
        #expect(try await fixture.database.pendingContentAssetIDs().isEmpty)

        // A new engine must hash an unverified file, even with an mtime older than the record.
        let reopened = LiveCharkleEngine(database: fixture.database, media: fixture.media)
        let updated = try #require(try await reopened.refreshOriginalAfterExternalEdit(assetID: id))
        #expect(updated.contentHash == (try MediaPipeline.digests(original).sha256))
    }

    @Test("The refresh transaction preserves user edits committed after rendering began")
    func mergesAfterConcurrentUserEdits() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try await fixture(in: folder, name: "Notes.txt", bytes: Data("obsolete draft §".utf8))
        let previous = fixture.imported.asset
        let original = fixture.imported.original
        try Data("revised document ¶".utf8).write(to: original, options: .atomic)
        let fileState = try LiveCharkleEngine.OriginalFileState(original)
        let digest = try MediaPipeline.digests(original)
        var edited = previous
        edited.contentHash = digest.sha256
        edited.fileSizeBytes = digest.bytes
        let staged = try MediaPipeline(directory: folder.appending(path: "Render"))
        let render = try await staged.refreshed(edited, from: original, requiringValidSource: true)

        var changed = previous
        changed.title = "User title"
        changed.notes = "User notes"
        changed.tags = ["reviewed"]
        changed.rating = 4
        changed.pinnedOffline = true
        let stack = AssetVersionStackMetadata(groupID: UUID(), versionNumber: 2)
        changed.richMetadata = AssetRichMetadata(versionStack: stack)
        try await fixture.database.upsertAssets([changed])

        let updated = try #require(try await LiveCharkleEngine.persistExternalOriginalRefresh(
            render, analysis: LocalAnalysisResult(), previous: previous, fileState: fileState,
            staged: staged, media: fixture.media, in: fixture.database
        ))
        #expect(updated.title == changed.title)
        #expect(updated.notes == changed.notes)
        #expect(updated.tags == changed.tags)
        #expect(updated.rating == changed.rating)
        #expect(updated.pinnedOffline)
        #expect(updated.richMetadata?.versionStack == stack)
        #expect(updated.richMetadata?.textExcerpt == "revised document ¶")
        let cached = try await fixture.database.cachedStructuredDocument(assetID: updated.id, expectedContentHash: digest.sha256)
        #expect(cached?.payload.title == changed.title)
        #expect(cached?.payload.plainText == "revised document ¶")
        for query in ["revised", "¶"] {
            let matches = try await fixture.database.fetchAssets(matching: FilterCriteria(searchQuery: query))
            #expect(matches.map(\.id) == [updated.id])
        }
        for query in ["obsolete", "§"] {
            #expect(try await fixture.database.fetchAssets(matching: FilterCriteria(searchQuery: query)).isEmpty)
        }
    }

    @Test("A half-written image leaves the original thumbnail, asset and sync queue intact")
    func keepsPreviousStateOnRenderFailure() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try await fixture(in: folder, name: "card.png", bytes: image(width: 28, height: 40))
        let asset = fixture.imported.asset
        let thumbnail = fixture.media.thumbnailPath(asset.id)
        let oldThumbnail = try Data(contentsOf: thumbnail)
        try Data("incomplete".utf8).write(to: fixture.imported.original, options: .atomic)

        await #expect(throws: LibraryDatabaseError.self) {
            try await fixture.engine.refreshOriginalAfterExternalEdit(assetID: asset.id)
        }
        #expect(try await fixture.database.asset(id: asset.id) == asset)
        #expect(try await fixture.database.pendingContentAssetIDs().isEmpty)
        #expect(try Data(contentsOf: thumbnail) == oldThumbnail)
    }

    @Test("A format that never had a preview still records its new bytes for sync")
    func recordsHashForPreviewlessFormat() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try await fixture(in: folder, name: "card.png", bytes: image(width: 28, height: 40))
        let id = fixture.imported.asset.id
        let thumbnail = fixture.media.thumbnailPath(id)
        // Model a format with no preview: nothing was ever rendered for it.
        try FileManager.default.removeItem(at: thumbnail)
        try Data("bytes only its own app can read".utf8).write(to: fixture.imported.original, options: .atomic)
        let digest = try MediaPipeline.digests(fixture.imported.original)

        let updated = try #require(try await fixture.engine.refreshOriginalAfterExternalEdit(assetID: id))
        #expect(updated.contentHash == digest.sha256)
        #expect(updated.fileSizeBytes == digest.bytes)
        #expect(try await fixture.database.pendingContentAssetIDs().contains(id))
        #expect(!FileManager.default.fileExists(atPath: thumbnail.path))
    }

    @Test("Eviction keeps an original that changed after Charkle last touched it")
    func evictionKeepsUnrefreshedEdit() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = try BackendFixture.makeEngine(folder, transport: InMemoryDriveTransport())
        let media = await engine.media
        try await engine.saveSyncConfig(BackendFixture.syncConfig())
        let asset = try #require(try await engine.ingest(
            [.colorSwatch(hex: "#365879", title: "Original")], targetFolderID: nil, targetBoardID: nil
        ).first)
        _ = try await engine.syncNow()
        let original = try #require(media.cachedOriginal(for: asset))
        let current = try #require(try await engine.database.asset(id: asset.id))

        // Same size, newer than the last touch: an edit whose refresh has not committed yet.
        let touched = Date().addingTimeInterval(-60)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: original.path)
        #expect(MediaPipeline.mayHoldUnrefreshedEdit(original, asset: current, lastTouched: touched))
        try FileManager.default.setAttributes([.modificationDate: touched.addingTimeInterval(-60)], ofItemAtPath: original.path)
        #expect(!MediaPipeline.mayHoldUnrefreshedEdit(original, asset: current, lastTouched: touched))

        // A different size is protected through a real eviction pass.
        try Data(repeating: 7, count: Int(current.fileSizeBytes) + 1).write(to: original)
        await engine.setCacheBudgetBytes(0)
        _ = try await engine.evictCacheNow()
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test("Trashed assets, bookmarks, missing originals and missing assets are ignored")
    func ignoresUnrefreshableAssets() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try await fixture(in: folder, name: "Notes.txt", bytes: Data("first draft".utf8))
        var asset = fixture.imported.asset
        try Data("second draft".utf8).write(to: fixture.imported.original)
        asset.isTrashed = true
        try await fixture.database.upsertAssets([asset])
        #expect(try await fixture.engine.refreshOriginalAfterExternalEdit(assetID: asset.id) == nil)

        asset.isTrashed = false
        let originalKind = asset.mediaKind
        asset.mediaKind = .webBookmark
        try await fixture.database.upsertAssets([asset])
        #expect(try await fixture.engine.refreshOriginalAfterExternalEdit(assetID: asset.id) == nil)

        asset.mediaKind = originalKind
        try await fixture.database.upsertAssets([asset])
        try FileManager.default.removeItem(at: fixture.imported.original)
        #expect(try await fixture.engine.refreshOriginalAfterExternalEdit(assetID: asset.id) == nil)
        #expect(try await fixture.engine.refreshOriginalAfterExternalEdit(assetID: UUID()) == nil)
        #expect(try await fixture.database.pendingContentAssetIDs().isEmpty)
    }

    @Test("Watcher path mapping accepts only a direct candidate in an asset directory")
    func mapsWatcherPaths() {
        let id = UUID()
        let originals = "/Library/Originals"
        let assetDirectory = originals + "/" + id.uuidString
        #expect(MediaPipeline.originalEditAssetID(forPath: assetDirectory + "/Notes.docx", in: originals) == id)
        let ignored = [
            originals, assetDirectory, assetDirectory + ".docx", assetDirectory + "/",
            assetDirectory + "/subfolder/Notes.docx", originals + "/bogus/Notes.docx",
            assetDirectory + "/~$Notes.docx", assetDirectory + "/.~lock.Notes.docx",
            assetDirectory + "/.sb-Notes.docx", assetDirectory + "/Notes.docx.sb-6b7f1446-t2Wdhu",
            assetDirectory + "/Notes.TMP",
            assetDirectory + "/Notes.swp", assetDirectory + "/Notes~",
            "/Other" + assetDirectory + "/Notes.docx"
        ]
        for path in ignored {
            #expect(MediaPipeline.originalEditAssetID(forPath: path, in: originals) == nil)
        }
    }

    @Test("Eviction retains a newer Save As sibling without ever resolving it as the cached original")
    func evictionKeepsSavedCopy() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = try BackendFixture.makeEngine(folder, transport: InMemoryDriveTransport())
        let media = await engine.media
        let fm = FileManager.default
        try await engine.saveSyncConfig(BackendFixture.syncConfig())
        let assets = try await engine.ingest([.colorSwatch(hex: "#365879", title: "Original")],
                                             targetFolderID: nil, targetBoardID: nil)
        let asset = try #require(assets.first)
        _ = try await engine.syncNow()
        let original = try #require(media.cachedOriginal(for: asset))
        let assetDirectory = original.deletingLastPathComponent()
        let saveAs = assetDirectory.appending(path: "Save As.png")
        let siblingData = try image(width: 60, height: 32)
        try siblingData.write(to: saveAs)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: saveAs.path)
        #expect(media.cachedOriginal(for: asset)?.path == original.path)

        await engine.setCacheBudgetBytes(0)
        #expect(try await engine.evictCacheNow().cachedOriginalCount == 0)
        #expect(!fm.fileExists(atPath: original.path))
        #expect(fm.fileExists(atPath: assetDirectory.path))
        #expect(try Data(contentsOf: saveAs) == siblingData)
        let reopened = try MediaPipeline(directory: folder)
        #expect(reopened.cachedOriginal(for: asset) == nil)
        #expect(reopened.originalEntries().isEmpty)

        let reloaded = try await engine.originalURL(for: asset.id)
        #expect(reloaded.path == original.path)
        #expect(try MediaPipeline.digests(reloaded).sha256 == asset.contentHash)
        #expect(try Data(contentsOf: saveAs) == siblingData)
    }

    @Test("Deletion sends the Save As sibling to Trash and cleans the asset directory")
    func deletionTrashesSavedCopy() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try await fixture(in: folder, name: "Notes.txt", bytes: Data("first draft".utf8))
        let fm = FileManager.default
        let assetDirectory = fixture.imported.original.deletingLastPathComponent()
        let saveAs = assetDirectory.appending(path: "Save As.txt")
        let trash = folder.appending(path: "Trash", directoryHint: .isDirectory)
        try fm.createDirectory(at: trash, withIntermediateDirectories: false)
        let savedCopy = Data("user file".utf8)
        try savedCopy.write(to: saveAs)
        try Data().write(to: assetDirectory.appending(path: ".DS_Store"))

        fixture.media.removeFiles(for: fixture.imported.asset) { url in
            #expect(url.lastPathComponent == saveAs.lastPathComponent)
            try fm.moveItem(at: url, to: trash.appending(path: url.lastPathComponent))
        }
        #expect(!fm.fileExists(atPath: assetDirectory.path))
        #expect(try Data(contentsOf: trash.appending(path: saveAs.lastPathComponent)) == savedCopy)
    }

    @Test("If Trash rejects a saved copy, the copy and directory survive")
    func failedTrashKeepsSavedCopy() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try await fixture(in: folder, name: "Notes.txt", bytes: Data("first draft".utf8))
        let assetDirectory = fixture.imported.original.deletingLastPathComponent()
        let saveAs = assetDirectory.appending(path: "Save As.txt")
        let savedCopy = Data("user file".utf8)
        try savedCopy.write(to: saveAs)

        fixture.media.removeFiles(for: fixture.imported.asset) { _ in
            throw CocoaError(.fileWriteNoPermission)
        }
        #expect(try Data(contentsOf: saveAs) == savedCopy)
        #expect(FileManager.default.fileExists(atPath: assetDirectory.path))
    }

    @Test("Eviction removes directories containing only editor junk")
    func evictsJunkOnlyDirectory() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try await fixture(in: folder, name: "Notes.txt", bytes: Data("first draft".utf8))
        let assetDirectory = fixture.imported.original.deletingLastPathComponent()
        try Data().write(to: assetDirectory.appending(path: ".DS_Store"))
        try Data().write(to: assetDirectory.appending(path: "~$Notes.txt"))

        try fixture.media.removeOriginalEntry(at: fixture.imported.original)
        #expect(!FileManager.default.fileExists(atPath: assetDirectory.path))
    }

    private func fixture(
        in folder: URL, name: String, bytes: Data
    ) async throws -> (engine: LiveCharkleEngine, media: MediaPipeline, database: LibraryDatabase, imported: MediaPipeline.Import) {
        let source = folder.appending(path: name)
        try bytes.write(to: source)
        let library = folder.appending(path: "Library", directoryHint: .isDirectory)
        let importer = try MediaPipeline(directory: library)
        let imported = try await importer.ingest(.fileURL(source), folderID: nil)
        // A fresh media pipeline models the next app session, without the import's in-memory write stamp.
        let engine = try BackendFixture.makeEngine(library)
        let database = await engine.database
        try await database.upsertAssets([imported.asset])
        return (engine, await engine.media, database, imported)
    }

    private func image(width: Int, height: Int) throws -> Data {
        let bitmap = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        bitmap.setFillColor(red: width > 60 ? 0.8 : 0.2, green: 0.5, blue: 0.15, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(bitmap.makeImage())
        return try #require(MediaArtwork.encode(image, type: .png))
    }
}
