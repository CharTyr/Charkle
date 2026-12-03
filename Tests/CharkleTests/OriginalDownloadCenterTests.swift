import AppKit
@testable import CharkleApp
@testable import CharkleCanvas
import CharkleCore
import Foundation
import Synchronization
import Testing
import UniformTypeIdentifiers

@MainActor
@Suite("Original download activity")
struct OriginalDownloadCenterTests {
    @Test func promiseSubclassOffersFilePromiseLazyFileURLAndPrivateIDsAndDeliversOriginal() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "cached-source")
        let destination = folder.appending(path: "drop-target", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let originalBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try originalBytes.write(to: source)

        let asset = AssetRecord(title: "原稿", fileName: "原稿.png", fileSizeBytes: Int64(originalBytes.count))
        let secondAsset = AssetRecord(title: "原稿2", fileName: "原稿2.png")
        let ids = [asset.id, secondAsset.id]
        let payload = CharkleDragIdentifiers.encode(assetIDs: ids)
        let ticket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        ticket.finish(.success(source))
        let feedback = MasonryDragFeedback(tickets: [asset.id: ticket]) { _ in }
        let writer = MasonryOriginalFilePromise(
            asset: asset,
            ticket: ticket,
            internalIDs: payload,
            feedback: feedback,
            isMouseDown: { false }
        )
        let secondaryWriter = MasonryOriginalFilePromise(
            asset: secondAsset,
            ticket: ticket,
            internalIDs: nil,
            feedback: feedback,
            isMouseDown: { false }
        )
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        // Must be a direct NSFilePromiseProvider subclass so AppKit routes promise writes to it.
        let promiseProvider: NSFilePromiseProvider = writer
        let types = writer.writableTypes(for: pasteboard)
        #expect(types.contains(NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData")))
        #expect(types.contains(NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type")))
        #expect(types.contains(.fileURL))
        #expect(types.contains(CharkleDragIdentifiers.internalPasteboardType))
        #expect(!types.contains(.string))
        #expect(writer.writingOptions(forType: .fileURL, pasteboard: pasteboard) == .promised)
        #expect(writer.writingOptions(forType: CharkleDragIdentifiers.internalPasteboardType, pasteboard: pasteboard).isEmpty)

        let secondaryTypes = secondaryWriter.writableTypes(for: pasteboard)
        #expect(secondaryTypes.contains(.fileURL))
        #expect(!secondaryTypes.contains(CharkleDragIdentifiers.internalPasteboardType))
        #expect(!secondaryTypes.contains(.string))

        #expect(pasteboard.writeObjects([writer]))
        #expect(pasteboard.pasteboardItems?.count == 1)
        #expect(pasteboard.pasteboardItems?.first?.types.contains(.fileURL) == true)
        #expect(pasteboard.pasteboardItems?.first?.types.contains(.string) == false)
        #expect(CharkleDragPasteboardResolver.resolveSynchronously(from: pasteboard).assetIDs == ids)

        // `NSFilePromiseReceiver.receivePromisedFiles` may only run inside a real drag operation,
        // so drive the provider delegate the way AppKit does for a drop target.
        let receivers = try #require(pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver])
        #expect(receivers.count == 1)
        let delegate = try #require(promiseProvider.delegate)
        #expect(delegate.filePromiseProvider(promiseProvider, fileNameForType: UTType.png.identifier) == "原稿.png")
        let deliveredURL = destination.appending(path: "原稿.png")
        let deliveryError = Mutex<(any Error)?>(nil)
        delegate.filePromiseProvider(promiseProvider, writePromiseTo: deliveredURL) { completion in
            deliveryError.withLock { $0 = completion }
        }
        #expect(deliveryError.withLock { $0 } == nil)
        #expect(try Data(contentsOf: deliveredURL) == originalBytes)
    }

    @Test func hoverFileURLRequestReturnsNilImmediatelyAndRearmsForDrop() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "original.png")
        try Data([1, 2, 3]).write(to: source)

        let asset = AssetRecord(title: "云端图", fileName: "云端图.png")
        let ticket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        let mouseDown = Mutex(true)
        var reports: [MasonryDragReport] = []
        let feedback = MasonryDragFeedback(tickets: [asset.id: ticket], settleDelay: .milliseconds(40)) {
            reports.append($0)
        }
        let waiter = MasonryDragFileURLWaiter(timeout: 5)
        let writer = MasonryOriginalFilePromise(
            asset: asset,
            ticket: ticket,
            internalIDs: nil,
            feedback: feedback,
            waiter: waiter,
            isMouseDown: { mouseDown.withLock { $0 } }
        )

        // Direct property-list query while mouse is down must return nil immediately without waiting.
        let hoverStart = ContinuousClock.now
        #expect(writer.pasteboardPropertyList(forType: .fileURL) == nil)
        #expect(ContinuousClock.now - hoverStart < .milliseconds(100))

        // Full NSPasteboard hover -> mouse-up drop flow: hover probe returns nil without consuming
        // the lazy `.fileURL` promise, then drop after mouse-up resolves the real local original URL.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(pasteboard.writeObjects([writer]))
        MasonryOriginalFilePromise.attachLazyFileURLProviders(to: pasteboard, for: [writer])

        let pbHoverStart = ContinuousClock.now
        #expect(pasteboard.string(forType: .fileURL) == nil)
        #expect(ContinuousClock.now - pbHoverStart < .milliseconds(100))

        // Mouse-up and download completion can arrive before the queued rearm gets a turn.
        mouseDown.withLock { $0 = false }
        ticket.finish(.success(source))

        let resolvedString = pasteboard.string(forType: .fileURL)
        #expect(resolvedString == source.absoluteString)
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(urls == [source])
        feedback.dragEnded(droppedInApp: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(reports.isEmpty)

        // Hover-only probe without a real drop must NOT mark the item requested, so dragEnded still reports downloading.
        let hoverOnlyAsset = AssetRecord(title: "悬停未放手", fileName: "悬停未放手.png")
        let hoverOnlyTicket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        var hoverOnlyReports: [MasonryDragReport] = []
        let hoverOnlyFeedback = MasonryDragFeedback(
            tickets: [hoverOnlyAsset.id: hoverOnlyTicket],
            settleDelay: .milliseconds(40)
        ) { hoverOnlyReports.append($0) }
        let hoverOnlyWriter = MasonryOriginalFilePromise(
            asset: hoverOnlyAsset,
            ticket: hoverOnlyTicket,
            internalIDs: nil,
            feedback: hoverOnlyFeedback,
            waiter: MasonryDragFileURLWaiter(timeout: 2),
            isMouseDown: { true }
        )
        #expect(hoverOnlyWriter.pasteboardPropertyList(forType: .fileURL) == nil)
        hoverOnlyFeedback.dragEnded(droppedInApp: false)
        try await waitUntil { !hoverOnlyReports.isEmpty }
        #expect(hoverOnlyReports == [MasonryDragReport(downloading: 1)])
    }

    @Test func dropTimeFileURLRequestWaitsViaRunLoopPumpWithoutDeadlock() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "downloaded.png")
        try Data([9, 8, 7]).write(to: source)

        let asset = AssetRecord(title: "慢下载", fileName: "慢下载.png")
        let ticket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        var reports: [MasonryDragReport] = []
        let feedback = MasonryDragFeedback(tickets: [asset.id: ticket], settleDelay: .milliseconds(40)) {
            reports.append($0)
        }
        let waiter = MasonryDragFileURLWaiter(timeout: 5)
        let writer = MasonryOriginalFilePromise(
            asset: asset,
            ticket: ticket,
            internalIDs: nil,
            feedback: feedback,
            waiter: waiter,
            isMouseDown: { false }
        )

        let runLoopPumped = Mutex(false)
        let sawMainWaitDuringPump = Mutex(false)
        let background = Task.detached {
            try? await Task.sleep(for: .milliseconds(40))
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                runLoopPumped.withLock { $0 = true }
                sawMainWaitDuringPump.withLock {
                    $0 = waiter.isPumping && MasonryDragFileURLWaiter.isWaitingOnMainThread
                }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
            try? await Task.sleep(for: .milliseconds(100))
            ticket.finish(.success(source))
        }

        // Run synchronously on MainActor while the background task completes the download and posts
        // common-mode run-loop work — proves the run-loop pump neither deadlocks nor blocks the main loop.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(pasteboard.writeObjects([writer]))
        MasonryOriginalFilePromise.attachLazyFileURLProviders(to: pasteboard, for: [writer])

        let delivered = pasteboard.string(forType: .fileURL)
        await background.value

        #expect(delivered == source.absoluteString)
        #expect(runLoopPumped.withLock { $0 } == true)
        #expect(sawMainWaitDuringPump.withLock { $0 } == true)
        #expect(!MasonryDragFileURLWaiter.isWaitingOnMainThread)
        feedback.dragEnded(droppedInApp: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(reports.isEmpty)
    }

    @Test func dropTimeFileURLTimeoutSharesDeadlineAndReportsTimeoutOnce() async throws {
        let firstAsset = AssetRecord(title: "超时1", fileName: "超时1.png")
        let secondAsset = AssetRecord(title: "超时2", fileName: "超时2.png")
        let firstTicket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        let secondTicket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        var reports: [MasonryDragReport] = []
        let feedback = MasonryDragFeedback(
            tickets: [firstAsset.id: firstTicket, secondAsset.id: secondTicket],
            settleDelay: .milliseconds(40)
        ) { reports.append($0) }
        let sharedWaiter = MasonryDragFileURLWaiter(timeout: 0.12)
        let firstWriter = MasonryOriginalFilePromise(
            asset: firstAsset,
            ticket: firstTicket,
            internalIDs: nil,
            feedback: feedback,
            waiter: sharedWaiter,
            isMouseDown: { false }
        )
        let secondWriter = MasonryOriginalFilePromise(
            asset: secondAsset,
            ticket: secondTicket,
            internalIDs: nil,
            feedback: feedback,
            waiter: sharedWaiter,
            isMouseDown: { false }
        )

        #expect(firstWriter.pasteboardPropertyList(forType: .fileURL) == nil)
        // Second item shares the already-expired session deadline and returns right away.
        let secondStart = ContinuousClock.now
        #expect(secondWriter.pasteboardPropertyList(forType: .fileURL) == nil)
        #expect(ContinuousClock.now - secondStart < .milliseconds(80))

        feedback.dragEnded(droppedInApp: false)
        try await waitUntil { !reports.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        #expect(reports == [MasonryDragReport(timedOut: 2)])
        let toast = try #require(LibraryStore.dragIncompleteToast(for: reports[0]))
        #expect(toast.message == "2 项原文件还在下载，下载完成后再拖一次即可")
        #expect(toast.tone == .warning)
    }

    @Test func dropTimeFileURLFailureAndReentrancyGuardWorkWithoutDoubleReport() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fileA = folder.appending(path: "a.png")
        let fileB = folder.appending(path: "b.png")
        try Data([1]).write(to: fileA)
        try Data([2]).write(to: fileB)

        // 1. Failure via drop-time `.fileURL` returns nil and produces one failure report.
        let failingAsset = AssetRecord(title: "失败图", fileName: "失败图.png")
        let failingTicket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        failingTicket.finish(.failure(CocoaError(.fileReadUnknown)))
        var failureReports: [MasonryDragReport] = []
        let failureFeedback = MasonryDragFeedback(
            tickets: [failingAsset.id: failingTicket],
            settleDelay: .milliseconds(40)
        ) { failureReports.append($0) }
        let failingWriter = MasonryOriginalFilePromise(
            asset: failingAsset,
            ticket: failingTicket,
            internalIDs: nil,
            feedback: failureFeedback,
            waiter: MasonryDragFileURLWaiter(timeout: 2),
            isMouseDown: { false }
        )
        #expect(failingWriter.pasteboardPropertyList(forType: .fileURL) == nil)
        failureFeedback.dragEnded(droppedInApp: false)
        try await waitUntil { !failureReports.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        #expect(failureReports == [MasonryDragReport(failed: 1)])
        let failureToast = try #require(LibraryStore.dragIncompleteToast(for: failureReports[0]))
        #expect(failureToast.message == "1 项原文件下载失败，未导出")
        #expect(failureToast.tone == .warning)

        // The nested request must service main-run-loop work under the shared deadline.
        let assetA = AssetRecord(title: "A", fileName: "a.png")
        let assetB = AssetRecord(title: "B", fileName: "b.png")
        let ticketA = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        let ticketB = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        var reentrantReports: [MasonryDragReport] = []
        let reentrantFeedback = MasonryDragFeedback(
            tickets: [assetA.id: ticketA, assetB.id: ticketB],
            settleDelay: .milliseconds(40)
        ) { reentrantReports.append($0) }
        let sharedWaiter = MasonryDragFileURLWaiter(timeout: 1)
        let writerA = MasonryOriginalFilePromise(
            asset: assetA,
            ticket: ticketA,
            internalIDs: nil,
            feedback: reentrantFeedback,
            waiter: sharedWaiter,
            isMouseDown: { false }
        )
        let writerB = MasonryOriginalFilePromise(
            asset: assetB,
            ticket: ticketB,
            internalIDs: nil,
            feedback: reentrantFeedback,
            waiter: sharedWaiter,
            isMouseDown: { false }
        )

        let nestedResult = Mutex<String?>(nil)
        let sawPumping = Mutex(false)
        // Schedule via CFRunLoopPerformBlock (matching how CFPasteboard delivers fulfill callbacks
        // on the main run loop) so it fires re-entrantly inside writerA's run-loop pump.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            sawPumping.withLock { $0 = sharedWaiter.isPumping && MasonryDragFileURLWaiter.isWaitingOnMainThread }
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                ticketB.finish(.success(fileB))
                ticketA.finish(.success(fileA))
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
            let resolvedB = writerB.pasteboardPropertyList(forType: .fileURL) as? String
            nestedResult.withLock { $0 = resolvedB }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())

        let resolvedA = writerA.pasteboardPropertyList(forType: .fileURL) as? String

        #expect(sawPumping.withLock { $0 } == true)
        #expect(!MasonryDragFileURLWaiter.isWaitingOnMainThread)
        #expect(resolvedA == fileA.absoluteString)
        #expect(nestedResult.withLock { $0 } == fileB.absoluteString)
        reentrantFeedback.dragEnded(droppedInApp: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(reentrantReports.isEmpty)

        // 3. Dual-representation deduplication: once delivered via `.fileURL`, a subsequent promise failure
        // (or vice versa) must not double-report or emit a failure toast.
        let dualID = UUID()
        let dualTicket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        dualTicket.finish(.success(fileA))
        var dualReports: [MasonryDragReport] = []
        let dualFeedback = MasonryDragFeedback(
            tickets: [dualID: dualTicket],
            settleDelay: .milliseconds(40)
        ) { dualReports.append($0) }
        dualFeedback.begin(dualID)
        dualFeedback.end(dualID, outcome: .delivered)
        dualFeedback.begin(dualID)
        dualFeedback.end(dualID, outcome: .failed)
        dualFeedback.dragEnded(droppedInApp: false)
        try await Task.sleep(for: .milliseconds(120))
        #expect(dualReports.isEmpty)
    }

    @Test func collisionReportsPromiseErrorAndPreservesBothFiles() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appending(path: "source")
        let promised = folder.appending(path: "原稿.png")
        let renamed = folder.appending(path: "原稿 2.png")
        try Data([1]).write(to: original)
        try Data([2]).write(to: promised)
        let asset = AssetRecord(title: "原稿", fileName: "原稿.png")
        let ticket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        ticket.finish(.success(original))
        var reports: [MasonryDragReport] = []
        let feedback = MasonryDragFeedback(tickets: [asset.id: ticket]) { report in
            reports.append(report)
        }
        let writer = MasonryOriginalFilePromise(asset: asset, ticket: ticket, internalIDs: nil, feedback: feedback)
        let delegate = try #require(writer.delegate)
        let error = Mutex<(any Error)?>(nil)
        delegate.filePromiseProvider(writer, writePromiseTo: promised) { completion in
            error.withLock { $0 = completion }
        }
        #expect(error.withLock { ($0 as? CocoaError)?.code } == .fileWriteFileExists)
        #expect(try Data(contentsOf: promised) == Data([2]))
        #expect(try Data(contentsOf: renamed) == Data([1]))
        feedback.dragEnded()
        try await waitUntil { !reports.isEmpty }
        #expect(reports == [MasonryDragReport(
            failed: 1,
            renamed: ["目标位置已有同名文件，已另存为「原稿 2.png」"]
        )])
        let toast = try #require(LibraryStore.dragIncompleteToast(for: reports[0]))
        #expect(toast.message == "目标位置已有同名文件，已另存为「原稿 2.png」")
        #expect(toast.tone == .warning)
    }

    @Test func waitsForQueuedAndSequentialPromisesBeforeReportingFailuresOnce() async throws {
        let first = UUID()
        let second = UUID()
        let third = UUID()
        let ticket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        var reports: [MasonryDragReport] = []
        let feedback = MasonryDragFeedback(
            tickets: [first: ticket, second: ticket, third: ticket],
            settleDelay: .milliseconds(20),
            requestWindow: .seconds(15)
        ) { reports.append($0) }

        feedback.begin(first)
        feedback.end(first, outcome: .failed)
        feedback.markRequested(second)
        feedback.dragEnded()
        try await Task.sleep(for: .milliseconds(50))
        #expect(reports.isEmpty)

        feedback.begin(second, promise: true)
        feedback.end(second, outcome: .failed)
        try await Task.sleep(for: .milliseconds(50))
        #expect(reports.isEmpty)

        feedback.begin(third)
        feedback.end(third, outcome: .failed)
        try await waitUntil { reports.count == 1 }
        #expect(reports == [MasonryDragReport(failed: 3)])
    }

    @Test func acceptedDropWaitsForTheFirstDelayedRequest() async throws {
        let id = UUID()
        let ticket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        var reports: [MasonryDragReport] = []
        let feedback = MasonryDragFeedback(
            tickets: [id: ticket], settleDelay: .milliseconds(20), requestWindow: .seconds(10)
        ) { reports.append($0) }

        feedback.dragEnded(acceptedByTarget: true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(reports.isEmpty)
        feedback.begin(id)
        feedback.end(id, outcome: .failed)
        try await waitUntil { reports.count == 1 }
        #expect(reports == [MasonryDragReport(failed: 1)])
    }

    @Test func activityKeepsDeliveryTimeoutAfterDownloadCompletes() async throws {
        let id = UUID()
        let (ready, completion) = AsyncStream<Void>.makeStream()
        defer { completion.finish() }
        let center = OriginalDownloadCenter { _ in
            var iterator = ready.makeAsyncIterator()
            _ = await iterator.next()
            return URL(fileURLWithPath: "/unused/charkle-original")
        }
        let request = center.start(
            [OriginalDownloadCenter.File(id: id, asset: nil)], source: .drag, awaitingDelivery: true
        )
        center.finishDelivery(request.id, outcomes: [id: .timedOut])
        #expect(center.batches.first?.failedItems.first?.delivery == .timedOut)
        #expect(center.batches.first?.hasPendingDownloads == true)

        completion.yield()
        try await waitUntil { center.batches.first?.isActive == false }
        #expect(center.batches.first?.completed == 1)
        #expect(center.batches.first?.failedItems.first?.delivery == .timedOut)
    }

    @Test func holdsDownloadActivityUntilDeliveryAndRetainsWriteFailure() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appending(path: "original.png")
        try Data([1, 2, 3]).write(to: original)
        let asset = AssetRecord(title: "Original", fileName: "original.png")
        let center = OriginalDownloadCenter { _ in original }
        var summaries: [String] = []
        var reports: [MasonryDragReport] = []
        center.onSummary = { summaries.append($0) }
        let request = center.start(
            [OriginalDownloadCenter.File(id: asset.id, asset: asset)], source: .drag, awaitingDelivery: true
        )
        let ticket = try #require(request.tickets[asset.id])
        _ = try await ticket.value()
        try await waitUntil { center.batches.first?.completed == 1 }
        #expect(center.batches.first?.isActive == true)
        #expect(summaries.isEmpty)

        let feedback = MasonryDragFeedback(tickets: request.tickets, onDelivery: { outcomes in
            center.finishDelivery(request.id, outcomes: outcomes)
        }, onIncomplete: { reports.append($0) })
        let writer = MasonryOriginalFilePromise(asset: asset, ticket: ticket, internalIDs: nil, feedback: feedback)
        let delegate = try #require(writer.delegate)
        let destination = folder.appending(path: "missing-parent/original.png")
        let error = Mutex<(any Error)?>(nil)
        delegate.filePromiseProvider(writer, writePromiseTo: destination) { completion in
            error.withLock { $0 = completion }
        }
        feedback.dragEnded()
        try await waitUntil { !reports.isEmpty }

        #expect(error.withLock { $0 != nil })
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(summaries.isEmpty)
        #expect(reports == [MasonryDragReport(writeFailed: 1)])
        let batch = try #require(center.batches.first)
        let item = try #require(batch.failedItems.first)
        #expect(!batch.isActive)
        #expect(item.id == asset.id)
        #expect(!item.canRetryDownload)
        guard case .writeFailed(let reason) = item.delivery else {
            Issue.record("Expected a delivery write failure")
            return
        }
        #expect(!reason.isEmpty)
    }

    @Test func clipboardPreparationPrefersSelectedCacheAndValidatesSyncFallback() async throws {
        let folder = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "Cover.txt")
        let synced = folder.appending(path: "Sync/Inbox/Cover.txt")
        try FileManager.default.createDirectory(at: synced.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("selected original".utf8).write(to: source)
        try Data("unrelated contents".utf8).write(to: synced)
        let engine = try BackendFixture.makeEngine(folder.appending(path: "Library"))
        let imported = try await engine.ingest([.fileURL(source)], targetFolderID: nil, targetBoardID: nil)
        let asset = try #require(imported.first)
        let original = try #require(engine.cachedOriginalURL(for: asset))

        let (cached, touched) = await LibraryStore.cachedPasteboardFiles([(asset, [synced])], engine: engine)
        #expect(cached[asset.id] == original)
        #expect(touched == [asset.id])

        try FileManager.default.removeItem(at: original)
        let (rejected, _) = await LibraryStore.cachedPasteboardFiles([(asset, [synced])], engine: engine)
        #expect(rejected.isEmpty)

        try FileManager.default.copyItem(at: source, to: synced.deletingLastPathComponent().appending(path: "verified.txt"))
        let verified = synced.deletingLastPathComponent().appending(path: "verified.txt")
        let (accepted, cacheHits) = await LibraryStore.cachedPasteboardFiles([(asset, [synced, verified])], engine: engine)
        #expect(accepted[asset.id] == verified)
        #expect(cacheHits.isEmpty)
    }

    @Test func unrequestedCloudDragReportsDownloadingOrDownloadedOnce() async throws {
        // 1. Unrequested item still downloading after external drag ends -> one downloading toast.
        let downloadingID = UUID()
        let downloadingTicket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        var downloadingReports: [MasonryDragReport] = []
        let downloadingFeedback = MasonryDragFeedback(
            tickets: [downloadingID: downloadingTicket],
            settleDelay: .milliseconds(40)
        ) { downloadingReports.append($0) }
        downloadingFeedback.dragEnded(droppedInApp: false)
        try await waitUntil { !downloadingReports.isEmpty }
        #expect(downloadingReports == [MasonryDragReport(downloading: 1)])
        let downloadingToast = try #require(LibraryStore.dragIncompleteToast(for: downloadingReports[0]))
        #expect(downloadingToast.message == "1 项原文件正在下载，下载完成后再拖一次即可")
        #expect(downloadingToast.tone == .neutral)

        // 2. Unrequested item already finished downloading -> one downloaded toast.
        let downloadedID = UUID()
        let downloadedTicket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        downloadedTicket.finish(.success(URL(fileURLWithPath: "/cached/a.png")))
        var downloadedReports: [MasonryDragReport] = []
        let downloadedFeedback = MasonryDragFeedback(
            tickets: [downloadedID: downloadedTicket],
            settleDelay: .milliseconds(40)
        ) { downloadedReports.append($0) }
        downloadedFeedback.dragEnded(droppedInApp: false)
        try await waitUntil { !downloadedReports.isEmpty }
        #expect(downloadedReports == [MasonryDragReport(downloaded: 1)])
        let downloadedToast = try #require(LibraryStore.dragIncompleteToast(for: downloadedReports[0]))
        #expect(downloadedToast.message == "1 项原文件已下载，再拖一次即可")

        // 3. Failed or cancelled unrequested items are NOT reported as downloading/downloaded.
        let failedID = UUID()
        let cancelledID = UUID()
        let failedTicket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        failedTicket.finish(.failure(CocoaError(.fileReadUnknown)))
        let cancelledTicket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        cancelledTicket.cancel()
        var ignoredReports: [MasonryDragReport] = []
        let ignoredFeedback = MasonryDragFeedback(
            tickets: [failedID: failedTicket, cancelledID: cancelledTicket],
            settleDelay: .milliseconds(40)
        ) { ignoredReports.append($0) }
        ignoredFeedback.dragEnded(droppedInApp: false)
        try await Task.sleep(for: .milliseconds(120))
        #expect(ignoredReports.isEmpty)

        // 4. Drops inside Charkle itself do not emit the "drag again" toast.
        let internalID = UUID()
        let internalTicket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        var internalReports: [MasonryDragReport] = []
        let internalFeedback = MasonryDragFeedback(
            tickets: [internalID: internalTicket],
            settleDelay: .milliseconds(40)
        ) { internalReports.append($0) }
        internalFeedback.dragEnded(droppedInApp: true)
        try await Task.sleep(for: .milliseconds(120))
        #expect(internalReports.isEmpty)

        // 5. Queued promise (operationQueue(for:) called) is marked requested and never misreported.
        let queuedAsset = AssetRecord(title: "Queued", fileName: "queued.png")
        let queuedTicket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        var queuedReports: [MasonryDragReport] = []
        let queuedFeedback = MasonryDragFeedback(
            tickets: [queuedAsset.id: queuedTicket],
            settleDelay: .milliseconds(40)
        ) { queuedReports.append($0) }
        let queuedWriter = MasonryOriginalFilePromise(
            asset: queuedAsset, ticket: queuedTicket, internalIDs: nil, feedback: queuedFeedback
        )
        _ = queuedWriter.delegate?.operationQueue?(for: queuedWriter)
        queuedFeedback.dragEnded(droppedInApp: false)
        try await Task.sleep(for: .milliseconds(120))
        #expect(queuedReports.isEmpty)

        // 6. Promise failure + unrequested downloading item share one combined toast with no duplicate.
        let brokenID = UUID()
        let waitingID = UUID()
        let brokenTicket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        let waitingTicket = OriginalDownloadTicket(lease: nil, didUpdate: { _ in }, didCancel: {})
        var combinedReports: [MasonryDragReport] = []
        let combinedFeedback = MasonryDragFeedback(
            tickets: [brokenID: brokenTicket, waitingID: waitingTicket],
            requestWindow: .milliseconds(60)
        ) { combinedReports.append($0) }
        combinedFeedback.begin(brokenID)
        combinedFeedback.end(brokenID, outcome: .failed)
        combinedFeedback.dragEnded(droppedInApp: false)
        try await waitUntil { !combinedReports.isEmpty }
        try await Task.sleep(for: .milliseconds(120))
        #expect(combinedReports == [MasonryDragReport(failed: 1, downloading: 1)])
        let combinedToast = try #require(LibraryStore.dragIncompleteToast(for: combinedReports[0]))
        #expect(combinedToast.message == "1 项原文件下载失败，未导出；1 项原文件正在下载，下载完成后再拖一次即可")
        #expect(combinedToast.tone == .warning)
    }

    @Test func originalCacheLeaseProtectsExportedOriginalsFromEvictionUntilReleased() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine: any CharkleEngineProtocol = try BackendFixture.makeEngine(directory, transport: InMemoryDriveTransport())
        try await engine.saveSyncConfig(BackendFixture.syncConfig())
        let assets = try await engine.ingest([
            .colorSwatch(hex: "#546F84", title: "Exported"),
            .colorSwatch(hex: "#C49750", title: "Other")
        ], targetFolderID: nil, targetBoardID: nil)
        let exportedAsset = assets[0]
        let otherAsset = assets[1]
        _ = try await engine.syncNow()
        let exportedURL = try await engine.originalURL(for: exportedAsset.id)
        let otherURL = try await engine.originalURL(for: otherAsset.id)

        var lease = engine.leaseOriginals(for: [exportedAsset.id])
        #expect(lease != nil)
        await engine.setCacheBudgetBytes(0)
        #expect(FileManager.default.fileExists(atPath: exportedURL.path))
        #expect(!FileManager.default.fileExists(atPath: otherURL.path))

        lease = nil
        _ = try await engine.evictCacheNow()
        #expect(!FileManager.default.fileExists(atPath: exportedURL.path))
    }

    @Test func privateItemProviderResolvesAllIDsBeforeFileImport() async throws {
        let ids = [UUID(), UUID()]
        let identifiers = NSItemProvider()
        let raw = CharkleDragIdentifiers.encode(assetIDs: ids)
        let type = CharkleDragIdentifiers.internalDragUTType.identifier
        identifiers.registerDataRepresentation(forTypeIdentifier: type, visibility: .ownProcess) { complete in
            complete(Data(raw.utf8), nil)
            return nil
        }
        let external = NSItemProvider(object: URL(fileURLWithPath: "/external") as NSURL)
        let result = try #require(await CharkleDragPasteboardResolver.resolvePrivateProviders([external, identifiers]))
        #expect(type == CharkleDragIdentifiers.internalPasteboardType.rawValue)
        #expect(result.assetIDs == ids)
        #expect(result.externalFileURLs.isEmpty)
    }

    @Test func activityDurationFormatsInChineseIndependentOfLocale() {
        #expect(OriginalDownloadActivityView.formatDuration(-5) == "0 秒")
        #expect(OriginalDownloadActivityView.formatDuration(.nan) == "0 秒")
        #expect(OriginalDownloadActivityView.formatDuration(0) == "0 秒")
        #expect(OriginalDownloadActivityView.formatDuration(0.9) == "0 秒")
        #expect(OriginalDownloadActivityView.formatDuration(5) == "5 秒")
        #expect(OriginalDownloadActivityView.formatDuration(59) == "59 秒")
        #expect(OriginalDownloadActivityView.formatDuration(60) == "1 分")
        #expect(OriginalDownloadActivityView.formatDuration(65) == "1 分 5 秒")
        #expect(OriginalDownloadActivityView.formatDuration(3600) == "1 小时")
        #expect(OriginalDownloadActivityView.formatDuration(3605) == "1 小时 5 秒")
        #expect(OriginalDownloadActivityView.formatDuration(3665) == "1 小时 1 分")
    }

    @Test func sharesSameAssetAcrossBatchesAndCancelsOnlyTheRequestedConsumer() async throws {
        let id = UUID()
        let original = URL(fileURLWithPath: "/original")
        let transfer = TransferGate(result: original)
        let center = OriginalDownloadCenter { _ in try await transfer.download() }
        let first = center.start([.init(id: id, asset: nil)], source: .drag)
        let second = center.start([.init(id: id, asset: nil)], source: .copy)
        try await waitUntil {
            center.batches.count == 2 && center.batches.allSatisfy { $0.activeItems.count == 1 }
        }
        #expect(await transfer.attempts == 1)
        center.cancel(first.id)
        let firstTicket = try #require(first.tickets[id])
        let secondTicket = try #require(second.tickets[id])
        await #expect(throws: CancellationError.self) { try await firstTicket.value() }
        try await waitUntil { center.batches.contains(where: { $0.id == first.id && !$0.isActive }) }
        await transfer.release()
        #expect(try await secondTicket.value() == original)
        try await waitUntil { !center.batches.contains(where: { $0.id == second.id }) }
        #expect(await transfer.attempts == 1)
    }

    @Test func retriesOnlyFailedAssetsAndCollapsesTheCompletedBatch() async throws {
        let first = UUID()
        let second = UUID()
        let probe = RetryProbe(failsOnce: second)
        let center = OriginalDownloadCenter { try await probe.download($0) }
        let initial = center.start([.init(id: first, asset: nil), .init(id: second, asset: nil)], source: .copy)
        _ = try await #require(initial.tickets[first]).value()
        let failedTicket = try #require(initial.tickets[second])
        await #expect(throws: CocoaError.self) { try await failedTicket.value() }
        try await waitUntil { center.batches.first?.isActive == false }
        #expect(center.batches.first?.failedItems.map(\.id) == [second])
        let retry = try #require(center.retry(initial.id))
        #expect(Set(retry.tickets.keys) == [second])
        _ = try await #require(retry.tickets[second]).value()
        try await waitUntil { center.batches.isEmpty }
        #expect(await probe.attempts == [first: 1, second: 2])
    }

    @Test func closingLastTicketCancelsItsTransfer() async throws {
        let id = UUID()
        let (observations, continuation) = AsyncStream<Bool>.makeStream()
        let center = OriginalDownloadCenter { _ in
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                continuation.yield(true)
                throw error
            }
            continuation.yield(false)
            return URL(fileURLWithPath: "/unexpected")
        }
        let request = center.start([.init(id: id, asset: nil)], source: .cut)
        try await waitUntil { center.batches.first?.activeItems.count == 1 }
        center.cancel(request.id)
        var iterator = observations.makeAsyncIterator()
        #expect(await iterator.next() == true)
        continuation.finish()
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<500 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(predicate())
    }

    private actor TransferGate {
        let result: URL
        private(set) var attempts = 0
        private var continuation: CheckedContinuation<URL, Never>?

        init(result: URL) { self.result = result }

        func download() async throws -> URL {
            attempts += 1
            return await withCheckedContinuation { continuation = $0 }
        }

        func release() {
            continuation?.resume(returning: result)
            continuation = nil
        }
    }

    private actor RetryProbe {
        let failsOnce: UUID
        private(set) var attempts: [UUID: Int] = [:]

        init(failsOnce: UUID) { self.failsOnce = failsOnce }

        func download(_ id: UUID) throws -> URL {
            attempts[id, default: 0] += 1
            if id == failsOnce && attempts[id] == 1 { throw CocoaError(.fileReadUnknown) }
            return URL(fileURLWithPath: "/\(id)")
        }
    }
}
