import Foundation
import Testing
@testable import CharkleCore

@Suite("PlaceholderCharkleEngine filter parity with LiveCharkleEngine")
struct PlaceholderFilterParityTests {

    private func seed(_ engine: any CharkleEngineProtocol) async throws -> (trashedTagged: UUID, trashedPlain: UUID, activeTagged: UUID) {
        func make(_ title: String) async throws -> AssetRecord {
            try #require(try await engine.ingest([.textSnippet(title: title, text: title, sourceURL: nil)],
                                                 targetFolderID: nil, targetBoardID: nil).first)
        }
        let trashedTagged = try await make("trashed-tagged")
        let trashedPlain = try await make("trashed-plain")
        let activeTagged = try await make("active-tagged")
        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [trashedTagged.id, activeTagged.id], addTags: ["keep"]))
        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [trashedTagged.id, trashedPlain.id], isTrashed: true))
        return (trashedTagged.id, trashedPlain.id, activeTagged.id)
    }

    private func ids(_ engine: any CharkleEngineProtocol, _ criteria: FilterCriteria) async throws -> Set<UUID> {
        Set(try await engine.fetchAssets(matching: criteria).map(\.id))
    }

    @Test("onlyTrashed combines with the other predicates in both engines")
    func onlyTrashedCombinesWithOtherFilters() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let engines: [any CharkleEngineProtocol] = [PlaceholderCharkleEngine(), try BackendFixture.makeEngine(dir)]

        for engine in engines {
            let seeded = try await seed(engine)
            let label = String(describing: type(of: engine))
            #expect(try await ids(engine, FilterCriteria(tags: ["keep"], onlyTrashed: true)) == [seeded.trashedTagged], "\(label)")
            #expect(try await ids(engine, FilterCriteria(onlyTrashed: true)) == [seeded.trashedTagged, seeded.trashedPlain], "\(label)")
            #expect(try await ids(engine, FilterCriteria(tags: ["keep"])) == [seeded.activeTagged], "\(label)")
            #expect(try await ids(engine, FilterCriteria(tags: ["keep"], includeTrashed: true)) == [seeded.trashedTagged, seeded.activeTagged], "\(label)")
        }
    }
}
