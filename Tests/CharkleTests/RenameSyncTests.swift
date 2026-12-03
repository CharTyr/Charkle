import Foundation
import Testing
@testable import CharkleCore

@Suite("Rename sync")
struct RenameSyncTests {
    @Test("Mounted push renames files and reserves distinct names for colliding parallel moves", arguments: [
        "Same Name", String(repeating: "a", count: 251)
    ])
    func mountedRenameAndCollision(title: String) async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let mount = directory.appending(path: "Remote", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        let engine = try BackendFixture.makeEngine(directory.appending(path: "Library"))
        let remoteLibrary = mount.appending(path: "Charkle", directoryHint: .isDirectory)
        let config = DriveSyncConfig(
            mode: .localOnly,
            localLibraryPath: remoteLibrary.path,
            autoSyncIntervalSeconds: 0,
            syncThumbnails: false,
            syncEmbeddings: false
        )
        try await engine.saveSyncConfig(config)

        let assets = try await engine.ingest([
            .colorSwatch(hex: "#365879", title: "First"),
            .colorSwatch(hex: "#6C8759", title: "Second"),
            .colorSwatch(hex: "#87596C", title: "Third")
        ], targetFolderID: nil, targetBoardID: nil)
        try #require(assets.count == 3)
        _ = try await engine.syncNow()
        let media = await engine.media
        let remoteRoot = remoteLibrary.appending(path: "Inbox", directoryHint: .isDirectory)

        let preferredName = title + ".png"
        _ = try await engine.renameOriginalFile(assetID: assets[0].id, toTitle: title)
        _ = try await engine.syncNow()
        let firstRename = try #require(try await engine.fetchAsset(id: assets[0].id))
        #expect(firstRename.fileName == preferredName)
        #expect(firstRename.driveFileID?.hasSuffix("/" + preferredName) == true)
        #expect(media.cachedOriginal(for: firstRename)?.lastPathComponent == preferredName)
        #expect(FileManager.default.fileExists(atPath: remoteRoot.appending(path: "Second.png").path))

        for asset in assets.dropFirst() {
            _ = try await engine.renameOriginalFile(assetID: asset.id, toTitle: title)
        }
        let thirdShortID = assets[2].id.uuidString.lowercased().prefix(8)
        let sibling = media.originalDirectory(for: assets[2].id)
            .appending(path: "\(title.prefix(242))-\(thirdShortID).png")
        let siblingData = Data("Unrelated local file".utf8)
        try siblingData.write(to: sibling)

        _ = try await engine.syncNow()
        var expectedNames = [assets[0].id: preferredName]
        for asset in assets.dropFirst() {
            let collision = try #require(try await engine.fetchAsset(id: asset.id))
            let shortID = asset.id.uuidString.lowercased().prefix(8)
            let expectedCollisionName = if asset.id == assets[2].id {
                "\(title.prefix(240))-\(shortID)-2.png"
            } else {
                "\(title.prefix(242))-\(shortID).png"
            }
            expectedNames[asset.id] = expectedCollisionName
            #expect(collision.fileName == expectedCollisionName)
            let cached = try #require(media.cachedOriginal(for: collision))
            #expect(cached.lastPathComponent == expectedCollisionName)
            #expect(try MediaPipeline.digests(cached).sha256 == asset.contentHash)
        }
        #expect(try Data(contentsOf: sibling) == siblingData)

        let remoteNames = try FileManager.default.contentsOfDirectory(atPath: remoteRoot.path)
        #expect(Set(remoteNames.filter { $0.hasSuffix(".png") }) == Set(expectedNames.values))

        _ = try await engine.syncNow()
        for (id, name) in expectedNames {
            #expect(try await engine.fetchAsset(id: id)?.fileName == name)
        }
    }

    @Test("Push renames an in-memory remote file in place")
    func inMemoryRename() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = InMemoryDriveTransport()
        let engine = try BackendFixture.makeEngine(directory, transport: transport)
        var config = BackendFixture.syncConfig()
        config.syncThumbnails = false
        try await engine.saveSyncConfig(config)
        let asset = try #require(try await engine.ingest(
            [.colorSwatch(hex: "#365879", title: "Before")], targetFolderID: nil, targetBoardID: nil
        ).first)
        _ = try await engine.syncNow()
        let remoteID = try #require(try await engine.fetchAsset(id: asset.id)?.driveFileID)

        _ = try await engine.renameOriginalFile(assetID: asset.id, toTitle: "After")
        _ = try await engine.syncNow()
        let renamed = try #require(try await engine.fetchAsset(id: asset.id))
        #expect(renamed.driveFileID == remoteID)
        #expect(renamed.fileName == "After.png")
        let root = try await transport.findOrCreateFolder(named: "Charkle", parentID: "root")
        let inbox = try await transport.findOrCreateFolder(named: "Inbox", parentID: root.id)
        let files = try await transport.listFiles(inFolderID: inbox.id)
        #expect(files.filter { $0.id == remoteID }.map(\.name) == ["After.png"])
        #expect(!files.contains { $0.name == "Before.png" })
    }
}
