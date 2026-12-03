import Foundation
import Testing
@testable import CharkleCore

@Suite("Default-app routing and original renaming")
struct OriginalOpenAndRenameTests {
    @Test("Only design files and non-PDF documents open externally on double-click", arguments: [
        ("notes.md", true),
        ("report.docx", true),
        ("budget.xlsx", true),
        ("layout.psd", true),
        ("icon.svg", true),
        ("composition.fig", true),
        ("read-me.PDF", false),
        ("photo.jpg", false),
        ("animation.gif", false),
        ("clip.mp4", false),
        ("voice.mp3", false),
        ("page.webloc", false),
        ("object.usdz", false)
    ])
    func doubleClickRouting(_ sample: (name: String, external: Bool)) {
        let asset = AssetRecord(
            title: sample.name,
            fileName: sample.name,
            mediaKind: MediaKind.detect(fileExtension: (sample.name as NSString).pathExtension)
        )
        #expect(asset.prefersExternalOpenOnDoubleClick == sample.external)
    }

    @Test("Rename updates the readable original, metadata and location operation")
    func renameLocalOriginal() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try BackendFixture.makeEngine(directory)
        let source = directory.appending(path: "Source.docx")
        try Data("document".utf8).write(to: source)
        let asset = try #require(try await engine.ingest(
            [.fileURL(source)], targetFolderID: nil, targetBoardID: nil
        ).first)
        let originalURL = try #require(engine.cachedOriginalURL(for: asset))
        let media = await engine.media

        let renamed = try await engine.renameOriginalFile(assetID: asset.id, toTitle: "首页/终稿")
        let expectedName = "首页-终稿.docx"
        #expect(renamed.title == asset.title)
        #expect(renamed.fileName == expectedName)
        #expect(originalURL.lastPathComponent == "Source.docx")
        #expect(!MediaPipeline.fileExistsFast(originalURL))
        #expect(media.cachedOriginal(for: renamed)?.lastPathComponent == expectedName)
        #expect(media.cachedOriginal(for: renamed)?.deletingLastPathComponent() == media.originalDirectory(for: asset.id))
        #expect(media.recentInternalWrites.contains(asset.id, within: 60))
        #expect(try await engine.fetchAsset(id: asset.id)?.fileName == expectedName)

        let operations = try await engine.database.pendingOps(as: SyncOperation.self, limit: 100)
        let latest = try #require(operations.reversed().compactMap { _, operation -> AssetChanges? in
            guard case .asset(let changes) = operation.change, changes.id == asset.id else { return nil }
            return changes
        }.first)
        #expect(latest.touchesLocation)
        #expect(latest.fields["fileName"] != nil)

        let unchanged = try await engine.renameOriginalFile(assetID: asset.id, toTitle: "首页/终稿")
        #expect(unchanged.fileName == expectedName)
        #expect(try await engine.database.pendingOps(as: SyncOperation.self, limit: 100).count == operations.count)
    }

    @Test("Cloud-only rename changes metadata without creating a local original")
    func renameCloudOnlyOriginal() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = InMemoryDriveTransport()
        let engine = try BackendFixture.makeEngine(directory, transport: transport)
        try await engine.saveSyncConfig(BackendFixture.syncConfig())
        let asset = try #require(try await engine.ingest(
            [.colorSwatch(hex: "#365879", title: "Cloud")], targetFolderID: nil, targetBoardID: nil
        ).first)
        _ = try await engine.syncNow()
        await engine.setCacheBudgetBytes(0)
        _ = try await engine.evictCacheNow()
        let media = await engine.media
        #expect(media.cachedOriginal(for: asset) == nil)

        let renamed = try await engine.renameOriginalFile(assetID: asset.id, toTitle: "Cloud Renamed")
        #expect(renamed.fileName == "Cloud Renamed.png")
        #expect(media.cachedOriginal(for: renamed) == nil)
        #expect(!MediaPipeline.fileExistsFast(media.originalDirectory(for: asset.id)))
        #expect(try await engine.fetchAsset(id: asset.id)?.fileName == "Cloud Renamed.png")

        let downloaded = try await engine.originalURL(for: asset.id)
        #expect(downloaded.lastPathComponent == "Cloud Renamed.png")
        #expect(downloaded.deletingLastPathComponent() == media.originalDirectory(for: asset.id))
    }

    @Test("Extensionless and sanitized names remain stable; bookmarks and title patches do not rename originals")
    func renameBoundaries() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try BackendFixture.makeEngine(directory)
        let source = directory.appending(path: "Source")
        try Data("plain text".utf8).write(to: source)
        let asset = try #require(try await engine.ingest(
            [.fileURL(source)], targetFolderID: nil, targetBoardID: nil
        ).first)
        let renamed = try await engine.renameOriginalFile(assetID: asset.id, toTitle: "...")
        #expect(renamed.fileName == "Original")

        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [asset.id], title: "Different title"))
        #expect(try await engine.fetchAsset(id: asset.id)?.fileName == "Original")

        let bookmark = AssetRecord(
            id: UUID(), title: "Page", fileName: "page.url",
            mediaKind: .webBookmark, sourceURL: "https://example.invalid"
        )
        try await engine.database.upsertAssets([bookmark])
        let unchanged = try await engine.renameOriginalFile(assetID: bookmark.id, toTitle: "New page")
        #expect(unchanged.fileName == "page.url")
        #expect(try await engine.fetchAsset(id: bookmark.id)?.title == "Page")
    }

    @Test("Local rename refuses to replace a different file in the asset directory")
    func renameCollisionDoesNotOverwrite() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try BackendFixture.makeEngine(directory)
        let source = directory.appending(path: "Source.md")
        try Data("original".utf8).write(to: source)
        let asset = try #require(try await engine.ingest(
            [.fileURL(source)], targetFolderID: nil, targetBoardID: nil
        ).first)
        let media = await engine.media
        let collision = media.originalDirectory(for: asset.id).appending(path: "Existing.md")
        try Data("unrelated".utf8).write(to: collision)

        await #expect(throws: CocoaError.self) {
            _ = try await engine.renameOriginalFile(assetID: asset.id, toTitle: "Existing")
        }
        #expect(try await engine.fetchAsset(id: asset.id)?.fileName == "Source.md")
        #expect(media.cachedOriginal(for: asset)?.lastPathComponent == "Source.md")
        #expect(try Data(contentsOf: collision) == Data("unrelated".utf8))
    }
}
