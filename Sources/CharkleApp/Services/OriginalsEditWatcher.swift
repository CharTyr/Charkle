import CharkleCore
import CoreServices
import CryptoKit
import Darwin
import Foundation
import os

private let originalsWatcherLogger = Logger(subsystem: "com.charkle.app", category: "OriginalsEditWatcher")

@MainActor
final class OriginalsEditWatcher {
    private nonisolated struct EventBatch: Sendable {
        let assetIDs: Set<UUID>
        let lastEventID: UInt64?
        let eventIDsWrapped: Bool
    }

    private nonisolated final class EventReceiver: Sendable {
        let originalsPath: String
        let continuation: AsyncStream<EventBatch>.Continuation

        init(originalsPath: String, continuation: AsyncStream<EventBatch>.Continuation) {
            self.originalsPath = originalsPath
            self.continuation = continuation
        }

        func receive(
            paths: [String], flags: UnsafePointer<FSEventStreamEventFlags>, ids: UnsafePointer<FSEventStreamEventId>
        ) {
            var assetIDs: Set<UUID> = []
            var lastEventID: UInt64?
            var eventIDsWrapped = false
            for (index, path) in paths.enumerated() {
                let flag = flags[index]
                if flag & UInt32(kFSEventStreamEventFlagEventIdsWrapped) != 0 {
                    eventIDsWrapped = true
                    lastEventID = nil
                }
                if flag & UInt32(kFSEventStreamEventFlagHistoryDone) == 0,
                   ids[index] != UInt64(kFSEventStreamEventIdSinceNow) {
                    lastEventID = max(lastEventID ?? 0, ids[index])
                }
                // Gaps advance the cursor without enumerating the library.
                guard flag & UInt32(kFSEventStreamEventFlagMustScanSubDirs) == 0,
                      flag & UInt32(kFSEventStreamEventFlagItemIsFile) != 0,
                      let id = MediaPipeline.originalEditAssetID(forPath: path, in: originalsPath) else { continue }
                assetIDs.insert(id)
            }
            continuation.yield(EventBatch(assetIDs: assetIDs, lastEventID: lastEventID, eventIDsWrapped: eventIDsWrapped))
        }
    }

    private let engine: any CharkleEngineProtocol
    private let onRefresh: (AssetRecord) -> Void
    private let defaultsKey: String
    private let receiver: EventReceiver
    private let queue = DispatchQueue(label: "com.charkle.app.originals-events", qos: .utility)
    private var stream: FSEventStreamRef?
    private var eventsTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var pending: [UUID: ContinuousClock.Instant] = [:]
    private var active: [UUID: Task<Void, Never>] = [:]
    private var receivedEventID: UInt64?
    private var savedEventID: UInt64?

    @concurrent
    static func resolvedOriginalsPath(_ directory: URL) async -> String {
        directory.withUnsafeFileSystemRepresentation { path in
            // Match the kernel event path, including aliases such as /var -> /private/var.
            guard let path, let resolved = realpath(path, nil) else { return directory.standardizedFileURL.path }
            defer { free(resolved) }
            return String(cString: resolved)
        }
    }

    init?(originalsPath: String, engine: any CharkleEngineProtocol, onRefresh: @escaping (AssetRecord) -> Void) {
        self.engine = engine
        self.onRefresh = onRefresh
        let hash = SHA256.hash(data: Data(originalsPath.utf8)).map { String(format: "%02x", $0) }.joined()
        defaultsKey = "originalsWatcher.lastEventID." + hash
        let (events, continuation) = AsyncStream.makeStream(of: EventBatch.self)
        receiver = EventReceiver(originalsPath: originalsPath, continuation: continuation)

        let currentEventID = FSEventsGetCurrentEventId()
        let previousID = UserDefaults.standard.string(forKey: defaultsKey)
            .flatMap(UInt64.init).flatMap { $0 > 0 && $0 <= currentEventID ? $0 : nil }
        guard let stream = Self.startStream(
            originalsPath: originalsPath, since: previousID ?? UInt64(kFSEventStreamEventIdSinceNow),
            receiver: receiver, queue: queue
        ) else { return nil }
        self.stream = stream
        savedEventID = previousID
        if previousID == nil, currentEventID > 0 {
            // Establish a checkpoint even when the first session sees no file events.
            receivedEventID = currentEventID
            checkpointIfDrained()
        }
        eventsTask = Task { [weak self] in
            for await batch in events {
                guard !Task.isCancelled, let self else { return }
                self.receive(batch)
            }
        }
    }

    // Define the C callbacks outside MainActor isolation. FSEvents calls them on its dispatch queue.
    private nonisolated static func startStream(
        originalsPath: String, since: UInt64, receiver: EventReceiver, queue: DispatchQueue
    ) -> FSEventStreamRef? {
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(receiver).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                return UnsafeRawPointer(Unmanaged<EventReceiver>.fromOpaque(info).retain().toOpaque())
            },
            release: { info in
                if let info { Unmanaged<EventReceiver>.fromOpaque(info).release() }
            },
            copyDescription: nil
        )
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(
            nil, { _, info, count, paths, flags, ids in
                guard let info else { return }
                let receiver = Unmanaged<EventReceiver>.fromOpaque(info).takeUnretainedValue()
                let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue()
                guard let strings = array as? [String], strings.count == count else { return }
                receiver.receive(paths: strings, flags: flags, ids: ids)
            }, &context, [originalsPath] as CFArray, since, 1, flags
        ) else { return nil }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        return stream
    }

    isolated deinit {
        stop()
    }

    func stop() {
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        receiver.continuation.finish()
        eventsTask?.cancel()
        debounceTask?.cancel()
        for task in active.values { task.cancel() }
        active.removeAll()
        pending.removeAll()
    }

    private func receive(_ batch: EventBatch) {
        if batch.eventIDsWrapped {
            savedEventID = nil
            receivedEventID = nil
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        }
        if let eventID = batch.lastEventID {
            receivedEventID = max(receivedEventID ?? 0, eventID)
        }
        let deadline = ContinuousClock.now + .seconds(2)
        for id in batch.assetIDs { pending[id] = deadline }
        scheduleRefreshes()
    }

    private func scheduleRefreshes() {
        debounceTask?.cancel()
        debounceTask = nil
        let now = ContinuousClock.now
        while active.count < 2,
              let next = pending.lazy.filter({ self.active[$0.key] == nil }).min(by: { $0.value < $1.value }) {
            if next.value > now {
                debounceTask = Task { [weak self] in
                    try? await Task.sleep(until: next.value, clock: .continuous)
                    guard !Task.isCancelled else { return }
                    self?.scheduleRefreshes()
                }
                return
            }
            let id = next.key
            pending.removeValue(forKey: id)
            active[id] = Task(priority: .utility) { [weak self, engine] in
                do {
                    let refreshed = try await engine.refreshOriginalAfterExternalEdit(assetID: id)
                    if let refreshed, !Task.isCancelled { self?.onRefresh(refreshed) }
                } catch {
                    if !Task.isCancelled {
                        originalsWatcherLogger.error("External original refresh failed: \(error.localizedDescription, privacy: .private)")
                    }
                }
                guard !Task.isCancelled, let self else { return }
                self.active.removeValue(forKey: id)
                self.scheduleRefreshes()
            }
        }
        checkpointIfDrained()
    }

    private func checkpointIfDrained() {
        // Preserve queued edits across shutdown, including writes still in the quiet period.
        guard pending.isEmpty, active.isEmpty, let receivedEventID, receivedEventID != savedEventID else { return }
        UserDefaults.standard.set(String(receivedEventID), forKey: defaultsKey)
        savedEventID = receivedEventID
    }
}
