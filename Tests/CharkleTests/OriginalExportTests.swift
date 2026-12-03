import CharkleCore
import Foundation
import Testing

@Suite("Original file export")
struct OriginalExportTests {
    @Test func deduplicatesPrimariesInSelectionOrderWithoutAnItemCap() {
        let ids = (0..<1_000).map { _ in UUID() }
        let draft = UUID()
        let selection = [draft] + ids
        let resolved = OriginalExport.deduplicatedPrimaryIDs(for: selection) { $0 == draft ? ids[0] : $0 }
        #expect(resolved == ids)
    }

    @Test func concurrentCopiesKeepExistingDestinationAndUseReadableSuffixes() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source")
        let proposed = directory.appending(path: "原稿.png")
        try Data([1, 2, 3]).write(to: source)
        try Data([42]).write(to: proposed)
        async let first = OriginalExport.copy(source, to: proposed)
        async let second = OriginalExport.copy(source, to: proposed)
        let urls = try await [first, second]
        #expect(Set(urls.map(\.lastPathComponent)) == ["原稿 2.png", "原稿 3.png"])
        #expect(try Data(contentsOf: proposed) == Data([42]))
        for url in urls { #expect(try Data(contentsOf: url) == Data([1, 2, 3])) }

        let longName = String(repeating: "图", count: 83) + "x.png"
        let suffixed = OriginalExport.destination(for: directory.appending(path: longName), attempt: 2)
        #expect(suffixed.lastPathComponent.utf8.count <= 255)
        #expect(suffixed.lastPathComponent.hasSuffix(" 2.png"))
    }

    @Test func resolutionKeepsOrderAndReportsPartialFailureWithBoundedWork() async throws {
        let ids = (0..<8).map { _ in UUID() }
        let probe = ConcurrentDownloads()
        let cached = URL(fileURLWithPath: "/cached-original")
        var progress: [Int] = []
        let outcome = await OriginalExport.resolve(ids: ids, cached: [ids[2]: cached], parallelism: 3) { id in
            try await probe.download(id, fail: id == ids[4])
        } progress: { completed, total in
            #expect(total == 7)
            progress.append(completed)
        }
        let result = try #require(outcome)
        #expect(result.failed == 1)
        #expect(result.resolved.map(\.id) == ids.filter { $0 != ids[4] })
        #expect(result.resolved[2].url == cached)
        #expect(await probe.peak == 3)
        #expect(progress == Array(0...7))
    }

    @Test func cancelledResolutionDiscardsPartialResultsAndStopsScheduling() async {
        let ids = (0..<8).map { _ in UUID() }
        let (started, continuation) = AsyncStream<Void>.makeStream()
        let task = Task {
            await OriginalExport.resolve(ids: ids, cached: [:], parallelism: 1) { id in
                continuation.yield()
                try await Task.sleep(for: .seconds(20))
                return URL(fileURLWithPath: "/\(id)")
            } progress: { _, _ in }
        }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        task.cancel()
        #expect(await task.value == nil)
        continuation.finish()
        #expect(await iterator.next() == nil)
    }

    private actor ConcurrentDownloads {
        private var active = 0
        private(set) var peak = 0

        func download(_ id: UUID, fail: Bool) async throws -> URL {
            active += 1
            peak = max(peak, active)
            defer { active -= 1 }
            try await Task.sleep(for: .milliseconds(fail ? 5 : 30))
            if fail { throw CocoaError(.fileReadUnknown) }
            return URL(fileURLWithPath: "/\(id)")
        }
    }
}
