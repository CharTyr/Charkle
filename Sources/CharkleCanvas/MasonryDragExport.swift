import AppKit
import CharkleCore
import os
import Synchronization
import UniformTypeIdentifiers

private nonisolated let originalDragLogger = Logger(subsystem: "com.charkle.app", category: "OriginalDownload")

package nonisolated struct MasonryDragReport: Equatable, Sendable {
    package var failed: Int
    package var writeFailed: Int
    package var timedOut: Int
    package var renamed: [String]
    package var downloading: Int
    package var downloaded: Int

    package init(
        failed: Int = 0,
        writeFailed: Int = 0,
        timedOut: Int = 0,
        renamed: [String] = [],
        downloading: Int = 0,
        downloaded: Int = 0
    ) {
        self.failed = failed
        self.writeFailed = writeFailed
        self.timedOut = timedOut
        self.renamed = renamed
        self.downloading = downloading
        self.downloaded = downloaded
    }

    package var isEmpty: Bool {
        failed == 0 && writeFailed == 0 && timedOut == 0 && renamed.isEmpty && downloading == 0 && downloaded == 0
    }
}

package struct MasonryDragExport {
    package var primaryID: (UUID) -> UUID
    package var asset: (UUID) -> AssetRecord?
    package var leaseOriginals: (Set<UUID>) -> OriginalCacheLease?
    package var cachedOriginal: (AssetRecord) -> URL?
    package var prepareCloudDrag: ([AssetRecord]) -> MasonryDragFeedback?

    package init(
        primaryID: @escaping (UUID) -> UUID,
        asset: @escaping (UUID) -> AssetRecord?,
        leaseOriginals: @escaping (Set<UUID>) -> OriginalCacheLease?,
        cachedOriginal: @escaping (AssetRecord) -> URL?,
        prepareCloudDrag: @escaping ([AssetRecord]) -> MasonryDragFeedback?
    ) {
        self.primaryID = primaryID
        self.asset = asset
        self.leaseOriginals = leaseOriginals
        self.cachedOriginal = cachedOriginal
        self.prepareCloudDrag = prepareCloudDrag
    }
}

package nonisolated final class MasonryDragFeedback: Sendable {
    package enum Outcome: Equatable, Sendable {
        case cancelled
        case timedOut
        case failed
        case writeFailed(String)
        case delivered
        case savedWithDifferentName(String)

        var priority: Int {
            switch self {
            case .cancelled: 0
            case .timedOut: 1
            case .failed: 2
            case .writeFailed: 3
            case .delivered: 4
            case .savedWithDifferentName: 5
            }
        }
    }

    private struct State {
        var pending = 0
        var queuedPromises: Set<UUID> = []
        var outcomes: [UUID: Outcome] = [:]
        var dragEnded = false
        var droppedInApp = false
        var requestWindowClosed = false
        var finished = false
    }

    private let state = Mutex(State())
    package let tickets: [UUID: OriginalDownloadTicket]
    private let settleDelay: DispatchTimeInterval
    private let requestWindow: DispatchTimeInterval
    private let onDelivery: @MainActor @Sendable ([UUID: Outcome]) -> Void
    private let onIncomplete: @MainActor @Sendable (MasonryDragReport) -> Void

    package init(
        tickets: [UUID: OriginalDownloadTicket],
        settleDelay: DispatchTimeInterval = .seconds(2),
        requestWindow: DispatchTimeInterval = .seconds(45),
        onDelivery: @escaping @MainActor @Sendable ([UUID: Outcome]) -> Void = { _ in },
        onIncomplete: @escaping @MainActor @Sendable (MasonryDragReport) -> Void
    ) {
        self.tickets = tickets
        self.settleDelay = settleDelay
        self.requestWindow = requestWindow
        self.onDelivery = onDelivery
        self.onIncomplete = onIncomplete
    }

    func markRequested(_ id: UUID) {
        state.withLock { _ = $0.queuedPromises.insert(id) }
    }

    func begin(_ id: UUID, promise: Bool = false) {
        state.withLock {
            if promise { $0.queuedPromises.remove(id) }
            $0.pending += 1
        }
    }

    func end(_ id: UUID, outcome: Outcome) {
        state.withLock {
            $0.pending -= 1
            if $0.outcomes[id].map({ $0.priority < outcome.priority }) ?? true {
                $0.outcomes[id] = outcome
            }
        }
        finishIfReady()
    }

    func dragEnded(droppedInApp: Bool = false, acceptedByTarget: Bool = false) {
        state.withLock {
            $0.dragEnded = true
            $0.droppedInApp = droppedInApp
        }
        finishIfReady()
        guard !state.withLock({ $0.finished }) else { return }
        // AppKit does not announce the last request. Give a target that accepted the drag
        // time to start reading. An unaccepted drop with no outstanding request can settle earlier.
        if !acceptedByTarget {
            DispatchQueue.global().asyncAfter(deadline: .now() + settleDelay) {
                self.finishIfReady(closeWindowIfIdle: true)
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + requestWindow) {
            self.finishIfReady(closeWindow: true)
        }
    }

    private func finishIfReady(closeWindow: Bool = false, closeWindowIfIdle: Bool = false) {
        let completion = state.withLock { state -> (MasonryDragReport, [UUID: Outcome])? in
            guard state.dragEnded, !state.finished else { return nil }
            if closeWindow || (closeWindowIfIdle && state.outcomes.isEmpty && state.pending == 0 && state.queuedPromises.isEmpty) {
                state.requestWindowClosed = true
            }
            guard state.pending == 0, state.queuedPromises.isEmpty,
                  state.droppedInApp || state.requestWindowClosed || state.outcomes.count == tickets.count else { return nil }
            state.finished = true
            guard !state.droppedInApp else { return (MasonryDragReport(), [:]) }

            var report = MasonryDragReport()
            for outcome in state.outcomes.values {
                switch outcome {
                case .timedOut:
                    report.timedOut += 1
                case .failed:
                    report.failed += 1
                case .writeFailed:
                    report.writeFailed += 1
                case .savedWithDifferentName(let reason):
                    report.failed += 1
                    report.renamed.append(reason)
                case .delivered, .cancelled:
                    break
                }
            }
            report.renamed.sort()
            for (id, ticket) in tickets where state.outcomes[id] == nil {
                switch ticket.downloadState {
                case .inProgress: report.downloading += 1
                case .completed: report.downloaded += 1
                case .failed, .cancelled: break
                }
            }
            return (report, state.outcomes)
        }
        guard let (report, outcomes) = completion else { return }
        Task { @MainActor in
            self.onDelivery(outcomes)
            if !report.isEmpty { self.onIncomplete(report) }
        }
    }
}

/// Coordinates drop-time `.fileURL` waits across all cloud items in one drag session.
/// Shares a single deadline starting from the first drop-time wait, pumps the main run loop in
/// `.modalPanel` mode so UI/progress stays responsive without dequeuing user input.
/// Reentrant pasteboard requests keep pumping under the same deadline.
nonisolated final class MasonryDragFileURLWaiter: Sendable {
    enum WaitResult: Sendable {
        case finished(Result<URL, Error>)
        case timedOut
    }

    private struct State {
        var deadline: Date?
        var pumpDepth = 0
    }

    private static let mainThreadWaitDepth = Mutex(0)

    /// True while any drag session is pumping the main run loop for a drop-time `.fileURL` wait.
    static var isWaitingOnMainThread: Bool {
        mainThreadWaitDepth.withLock { $0 > 0 }
    }

    private let timeout: TimeInterval
    private let state = Mutex(State())

    init(timeout: TimeInterval = 45) {
        self.timeout = max(0, timeout)
    }

    var isPumping: Bool {
        state.withLock { $0.pumpDepth > 0 }
    }

    func wait(for ticket: OriginalDownloadTicket) -> WaitResult {
        if let existing = ticket.currentResult {
            return .finished(existing)
        }
        let deadline = state.withLock { state -> Date in
            if let existing = state.deadline { return existing }
            let computed = Date().addingTimeInterval(timeout)
            state.deadline = computed
            return computed
        }
        guard Thread.isMainThread else {
            if let result = ticket.wait(until: deadline) {
                return .finished(result)
            }
            return .timedOut
        }
        // AppKit can fulfill the next item while the first is still on the stack.
        // Keep processing main-run-loop work, since the nested request may need it to finish.
        state.withLock { $0.pumpDepth += 1 }
        Self.mainThreadWaitDepth.withLock { $0 += 1 }
        defer {
            Self.mainThreadWaitDepth.withLock { $0 -= 1 }
            state.withLock { $0.pumpDepth -= 1 }
        }

        while true {
            if let result = ticket.currentResult {
                return .finished(result)
            }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else {
                return ticket.currentResult.map(WaitResult.finished) ?? .timedOut
            }
            let sliceEnd = Date().addingTimeInterval(min(0.05, remaining))
            // `.modalPanel` is part of `NSApplication`'s common run-loop modes, servicing
            // `DispatchQueue.main`, `MainActor` jobs, `.common` timers, and Core Animation commits
            // (so the download activity UI stays live) without processing regular user input.
            let ran = RunLoop.current.run(mode: .modalPanel, before: sliceEnd)
            if !ran, ticket.currentResult == nil {
                // Headless test process where `NSApplication.shared` has not registered `.modalPanel`
                // sources yet: fall back to `.default` so MainActor / main-queue work still drains.
                let beforeDefault = Date()
                let ranDefault = RunLoop.current.run(mode: .default, before: sliceEnd)
                if !ranDefault, ticket.currentResult == nil, Date().timeIntervalSince(beforeDefault) < 0.005 {
                    _ = ticket.wait(until: sliceEnd)
                }
            }
        }
    }
}

/// Cloud-only drag export item: direct `NSFilePromiseProvider` subclass (AppKit's drag machinery
/// only routes promise writes to an `NSFilePromiseProvider` that is itself the dragging item's
/// pasteboard writer) that also offers the private internal drag payload on item 0 and a lazy
/// `.fileURL` for drop targets without file-promise support.
nonisolated final class MasonryOriginalFilePromise: NSFilePromiseProvider {
    private let internalIDs: String?
    private let resolver: LazyFileURLResolver
    private let export: Delegate

    init(
        asset: AssetRecord,
        ticket: OriginalDownloadTicket,
        internalIDs: String?,
        feedback: MasonryDragFeedback,
        waiter: MasonryDragFileURLWaiter = MasonryDragFileURLWaiter(),
        isMouseDown: @escaping @Sendable () -> Bool = { (NSEvent.pressedMouseButtons & 1) != 0 }
    ) {
        let name = asset.originalStorageFileName
        let delegate = Delegate(id: asset.id, name: name, size: asset.fileSizeBytes, ticket: ticket, feedback: feedback)
        self.internalIDs = internalIDs
        self.resolver = LazyFileURLResolver(
            id: asset.id,
            name: name,
            ticket: ticket,
            feedback: feedback,
            waiter: waiter,
            isMouseDown: isMouseDown
        )
        self.export = delegate
        let ext = (name as NSString).pathExtension
        let type = ext.isEmpty ? UTType.data : UTType(filenameExtension: ext, conformingTo: .data) ?? .data
        super.init()
        self.fileType = type.identifier
        self.delegate = delegate
        self.userInfo = delegate
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        var types = super.writableTypes(for: pasteboard)
        if !types.contains(.fileURL) { types.append(.fileURL) }
        if internalIDs != nil { types.append(CharkleDragIdentifiers.internalPasteboardType) }
        return types
    }

    override func writingOptions(
        forType type: NSPasteboard.PasteboardType,
        pasteboard: NSPasteboard
    ) -> NSPasteboard.WritingOptions {
        if type == CharkleDragIdentifiers.internalPasteboardType { return [] }
        if type == .fileURL { return .promised }
        return super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == CharkleDragIdentifiers.internalPasteboardType { return internalIDs }
        if type == .fileURL { return resolver.resolveForDrop()?.absoluteString }
        return super.pasteboardPropertyList(forType: type)
    }

    /// Attaches a real `NSPasteboardItemDataProvider` for `.fileURL` onto each cloud item already
    /// written to `pasteboard` (e.g. `session.draggingPasteboard` right after `beginDraggingSession`).
    /// `NSFilePromiseProvider`'s internal `_dataProviderForType:` only recognizes its built-in
    /// promise types and drops `.promised` extra types added by subclasses; attaching a data
    /// provider onto the written `NSPasteboardItem` enables real lazy `.fileURL` delivery and lets
    /// hover probes return immediately without permanently consuming the drop-time promise.
    static func attachLazyFileURLProviders(
        to pasteboard: NSPasteboard,
        for writers: [any NSPasteboardWriting]
    ) {
        guard let items = pasteboard.pasteboardItems, items.count == writers.count else { return }
        let expectedChangeCount = pasteboard.changeCount
        for (item, writer) in zip(items, writers) {
            guard let promise = writer as? MasonryOriginalFilePromise else { continue }
            let provider = LazyFileURLDataProvider(resolver: promise.resolver, expectedChangeCount: expectedChangeCount)
            _ = item.setDataProvider(provider, forTypes: [.fileURL])
        }
    }

    private nonisolated struct UncheckedSendableBox<Value>: @unchecked Sendable {
        let value: Value
    }

    private nonisolated final class WeakPasteboardBox: @unchecked Sendable {
        weak var pasteboard: NSPasteboard?
        init(_ pasteboard: NSPasteboard?) { self.pasteboard = pasteboard }
    }

    private nonisolated final class LazyFileURLResolver: Sendable {
        let id: UUID
        let name: String
        let ticket: OriginalDownloadTicket
        let feedback: MasonryDragFeedback
        let waiter: MasonryDragFileURLWaiter
        let isMouseDown: @Sendable () -> Bool

        init(
            id: UUID,
            name: String,
            ticket: OriginalDownloadTicket,
            feedback: MasonryDragFeedback,
            waiter: MasonryDragFileURLWaiter,
            isMouseDown: @escaping @Sendable () -> Bool
        ) {
            self.id = id
            self.name = name
            self.ticket = ticket
            self.feedback = feedback
            self.waiter = waiter
            self.isMouseDown = isMouseDown
        }

        func resolveForDrop() -> URL? {
            // Hover / validation while the left mouse button is still down: never wait.
            if isMouseDown() { return nil }
            feedback.begin(id)
            switch waiter.wait(for: ticket) {
            case .finished(.success(let url)):
                feedback.end(id, outcome: .delivered)
                return url
            case .finished(.failure(is CancellationError)):
                feedback.end(id, outcome: .cancelled)
                return nil
            case .finished(.failure):
                feedback.end(id, outcome: .failed)
                return nil
            case .timedOut:
                originalDragLogger.notice("Timed out waiting for original file URL: \(self.name, privacy: .private)")
                feedback.end(id, outcome: .timedOut)
                return nil
            }
        }
    }

    private nonisolated final class LazyFileURLDataProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
        private let resolver: LazyFileURLResolver
        private let expectedChangeCount: Int
        private struct State {
            var resolved = false
            var observingCompletion = false
        }

        private let state = Mutex(State())

        init(resolver: LazyFileURLResolver, expectedChangeCount: Int) {
            self.resolver = resolver
            self.expectedChangeCount = expectedChangeCount
        }

        func pasteboard(
            _ pasteboard: NSPasteboard?,
            item: NSPasteboardItem,
            provideDataForType type: NSPasteboard.PasteboardType
        ) {
            guard type == .fileURL else { return }
            if resolver.isMouseDown() {
                // AppKit consumes an empty promise after this callback returns. Rearm in the
                // common modes so the drag tracking loop can service it before the next request.
                guard let pasteboard, pasteboard.changeCount == expectedChangeCount else { return }
                let pasteboardRef = WeakPasteboardBox(pasteboard)
                let itemRef = UncheckedSendableBox(value: item)
                let rearm: @Sendable () -> Void = { [weak self] in
                    guard let self, !self.state.withLock({ $0.resolved }),
                          let pasteboard = pasteboardRef.pasteboard,
                          pasteboard.changeCount == self.expectedChangeCount else { return }
                    _ = itemRef.value.setDataProvider(self, forTypes: [.fileURL])
                }
                CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue, rearm)
                CFRunLoopWakeUp(CFRunLoopGetMain())

                // A download can finish after the hover read but before a queued main-loop block runs.
                let observeCompletion = state.withLock {
                    guard !$0.observingCompletion else { return false }
                    $0.observingCompletion = true
                    return true
                }
                if observeCompletion { resolver.ticket.observeCompletion(rearm) }
                return
            }
            state.withLock { $0.resolved = true }
            if let url = resolver.resolveForDrop() {
                item.setString(url.absoluteString, forType: type)
            }
        }
    }

    private nonisolated final class Delegate: NSObject, NSFilePromiseProviderDelegate, Sendable {
        private static let queue: OperationQueue = {
            let queue = OperationQueue()
            queue.name = "com.charkle.original-file-promises"
            queue.maxConcurrentOperationCount = 4
            queue.qualityOfService = .userInitiated
            return queue
        }()

        let id: UUID
        let name: String
        let size: Int64
        let ticket: OriginalDownloadTicket
        let feedback: MasonryDragFeedback

        init(id: UUID, name: String, size: Int64, ticket: OriginalDownloadTicket, feedback: MasonryDragFeedback) {
            self.id = id
            self.name = name
            self.size = size
            self.ticket = ticket
            self.feedback = feedback
        }

        func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
            name
        }

        func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
            feedback.markRequested(id)
            return Self.queue
        }

        func filePromiseProvider(
            _ filePromiseProvider: NSFilePromiseProvider,
            writePromiseTo url: URL,
            completionHandler: @escaping (Error?) -> Void
        ) {
            feedback.begin(id, promise: true)
            let progress = Progress(totalUnitCount: size > 0 ? size : -1)
            progress.kind = .file
            progress.fileURL = url
            progress.fileOperationKind = .downloading
            progress.isCancellable = true
            progress.cancellationHandler = { [ticket] in ticket.cancel() }
            ticket.attach(progress)
            progress.publish()
            defer {
                progress.unpublish()
                ticket.detachProgress()
            }

            var downloaded = false
            do {
                guard let result = ticket.wait() else { throw CocoaError(.fileReadUnknown) }
                let original = try result.get()
                downloaded = true
                guard !progress.isCancelled else { throw CancellationError() }
                let writtenURL = try OriginalExport.copy(original, to: url) { progress.isCancelled }
                guard writtenURL == url else {
                    let reason = "目标位置已有同名文件，已另存为「\(writtenURL.lastPathComponent)」"
                    feedback.end(id, outcome: .savedWithDifferentName(reason))
                    completionHandler(CocoaError(.fileWriteFileExists, userInfo: [
                        NSFilePathErrorKey: url.path,
                        NSLocalizedDescriptionKey: reason
                    ]))
                    return
                }
                if progress.totalUnitCount > 0 { progress.completedUnitCount = progress.totalUnitCount }
                feedback.end(id, outcome: .delivered)
                completionHandler(nil)
            } catch {
                let outcome: MasonryDragFeedback.Outcome
                if error is CancellationError {
                    outcome = .cancelled
                } else if downloaded {
                    outcome = .writeFailed(error.localizedDescription)
                } else {
                    outcome = .failed
                }
                feedback.end(id, outcome: outcome)
                completionHandler(error)
            }
        }
    }
}
