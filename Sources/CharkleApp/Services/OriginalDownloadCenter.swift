import CharkleCanvas
import CharkleCore
import Foundation
import Observation
import os

private nonisolated let originalDownloadLogger = Logger(subsystem: "com.charkle.app", category: "OriginalDownload")

@Observable
final class OriginalDownloadCenter {
    enum Source: String {
        case drag = "拖出到其他应用"
        case copy = "拷贝到剪贴板"
        case cut = "剪切到剪贴板"
    }

    nonisolated struct File: Sendable, Identifiable {
        let id: UUID
        let name: String
        let size: Int64

        init(id: UUID, asset: AssetRecord?) {
            self.id = id
            name = asset?.fileName ?? id.uuidString
            size = max(0, asset?.fileSizeBytes ?? 0)
        }
    }

    struct Item: Identifiable {
        enum Status {
            case waiting, downloading, completed, cancelled
            case failed(String)

            var isActive: Bool {
                switch self {
                case .waiting, .downloading: true
                default: false
                }
            }
        }

        let file: File
        var status = Status.waiting
        var startedAt: Date?
        var bytes: Int64 = 0
        var expected: Int64?
        var receivedByteProgress = false
        var id: UUID { file.id }
        var totalBytes: Int64 { expected ?? file.size }
    }

    struct Batch: Identifiable {
        let id: UUID
        let source: Source
        let showsSuccessSummary: Bool
        let startedAt = Date()
        var items: [Item]
        var isActive: Bool { items.contains { $0.status.isActive } }
        var activeItems: [Item] { items.filter { if case .downloading = $0.status { true } else { false } } }
        var failedItems: [Item] { items.filter { if case .failed = $0.status { true } else { false } } }
        var completed: Int { items.count(where: { if case .completed = $0.status { true } else { false } }) }
    }

    struct Request: Sendable {
        let id: UUID
        let tickets: [UUID: OriginalDownloadTicket]

        nonisolated func cancel() { for ticket in tickets.values { ticket.cancel() } }
    }

    private(set) var batches: [Batch] = []
    @ObservationIgnored var onSummary: ((String) -> Void)?
    @ObservationIgnored var onBackgroundStatus: ((_ message: String, _ isActive: Bool) -> Void)?
    @ObservationIgnored private var lastBackgroundUpdate = Date.distantPast
    @ObservationIgnored private var requests: [UUID: Request] = [:]
    @ObservationIgnored private let work: OriginalDownloadWork
    @ObservationIgnored private let lease: @Sendable (Set<UUID>) -> OriginalCacheLease?

    init(
        parallelism: Int = 4,
        lease: @escaping @Sendable (Set<UUID>) -> OriginalCacheLease? = { _ in nil },
        download: @escaping @Sendable (UUID) async throws -> URL
    ) {
        self.lease = lease
        work = OriginalDownloadWork(parallelism: max(1, parallelism), download: download)
    }

    func start(_ files: [File], source: Source, showsSuccessSummary: Bool = false) -> Request {
        var seen = Set<UUID>()
        let files = files.filter { seen.insert($0.id).inserted }
        let id = UUID()
        let cacheLease = lease(seen)
        let work = self.work
        let submissions = files.map { file in
            let ticket = OriginalDownloadTicket(lease: cacheLease) { [weak self] event in
                Task { @MainActor [weak self] in self?.update(event, batchID: id, fileID: file.id) }
            } didCancel: {
                Task { await work.withdraw(batchID: id, fileID: file.id) }
            }
            return (file, ticket)
        }
        let request = Request(id: id, tickets: Dictionary(uniqueKeysWithValues: submissions.map { ($0.0.id, $0.1) }))
        guard !files.isEmpty else { return request }
        batches.append(Batch(
            id: id, source: source, showsSuccessSummary: showsSuccessSummary || source == .drag,
            items: files.map { Item(file: $0) }
        ))
        requests[id] = request
        Task.detached { await work.submit(submissions, batchID: id) }
        return request
    }

    func cancel(_ id: UUID) { requests[id]?.cancel() }

    @discardableResult
    func retry(_ id: UUID) -> Request? {
        guard let batch = batches.first(where: { $0.id == id }), !batch.isActive, !batch.failedItems.isEmpty else {
            return nil
        }
        dismiss(id)
        return start(batch.failedItems.map(\.file), source: batch.source, showsSuccessSummary: true)
    }

    func dismiss(_ id: UUID) {
        batches.removeAll { $0.id == id && !$0.isActive }
    }

    private func update(_ event: OriginalDownloadTicket.Event, batchID: UUID, fileID: UUID) {
        guard let batchIndex = batches.firstIndex(where: { $0.id == batchID }),
              let index = batches[batchIndex].items.firstIndex(where: { $0.id == fileID }),
              batches[batchIndex].items[index].status.isActive else { return }
        var item = batches[batchIndex].items[index]
        switch event {
        case .downloading:
            item.status = .downloading
            item.startedAt = item.startedAt ?? Date()
        case .progress(let bytes, let expected):
            item.status = .downloading
            item.startedAt = item.startedAt ?? Date()
            item.bytes = bytes
            item.expected = expected
            item.receivedByteProgress = true
        case .completed(let bytes):
            item.status = .completed
            item.bytes = bytes
            if bytes > 0 { item.expected = bytes }
        case .failed(let reason):
            item.status = .failed(reason)
        case .cancelled:
            item.status = .cancelled
        }
        batches[batchIndex].items[index] = item
        let batch = batches[batchIndex]
        if batch.isActive {
            if Date().timeIntervalSince(lastBackgroundUpdate) >= 1 {
                lastBackgroundUpdate = Date()
                onBackgroundStatus?("正在准备原文件 \(batch.completed)/\(batch.items.count)…", true)
            }
            return
        }
        requests.removeValue(forKey: batchID)
        if !batch.failedItems.isEmpty {
            onBackgroundStatus?("\(batch.failedItems.count) 项原文件下载失败", false)
        } else if batch.completed == batch.items.count {
            batches.remove(at: batchIndex)
            let message = "已下载 \(batch.completed) 项原文件"
            if batch.showsSuccessSummary { onSummary?(message) }
            onBackgroundStatus?(message, false)
        } else {
            onBackgroundStatus?("已取消原文件下载", false)
        }
    }
}

private actor OriginalDownloadWork {
    private struct Entry {
        let file: OriginalDownloadCenter.File
        var tickets: [UUID: OriginalDownloadTicket]
        var task: Task<Void, Never>?
        var transferID: UUID?
        var bytes: Int64 = 0
        var expected: Int64?
    }

    private let parallelism: Int
    private let download: @Sendable (UUID) async throws -> URL
    private var entries: [UUID: Entry] = [:]
    private var waiting: ArraySlice<UUID> = []
    private var running = 0

    init(parallelism: Int, download: @escaping @Sendable (UUID) async throws -> URL) {
        self.parallelism = parallelism
        self.download = download
    }

    func submit(_ files: [(OriginalDownloadCenter.File, OriginalDownloadTicket)], batchID: UUID) {
        for (file, ticket) in files where !ticket.isCancelled {
            if var entry = entries[file.id] {
                entry.tickets[batchID] = ticket
                entries[file.id] = entry
                if let task = entry.task, !task.isCancelled {
                    ticket.started()
                    if entry.bytes > 0 { ticket.report(bytes: entry.bytes, expected: entry.expected) }
                }
            } else {
                entries[file.id] = Entry(file: file, tickets: [batchID: ticket])
                waiting.append(file.id)
            }
        }
        drain()
    }

    func withdraw(batchID: UUID, fileID: UUID) {
        guard var entry = entries[fileID], entry.tickets.removeValue(forKey: batchID) != nil else { return }
        originalDownloadLogger.notice("Cancelled original: \(entry.file.name, privacy: .private)")
        if entry.tickets.isEmpty {
            if let task = entry.task {
                task.cancel()
            } else {
                entries.removeValue(forKey: fileID)
                return
            }
        }
        entries[fileID] = entry
    }

    private func drain() {
        while running < parallelism, let id = waiting.popFirst() {
            guard var entry = entries[id], entry.task == nil else { continue }
            running += 1
            for ticket in entry.tickets.values { ticket.started() }
            let file = entry.file
            let transferID = UUID()
            entry.transferID = transferID
            entry.task = Task { [download] in
                let start = ContinuousClock.now
                originalDownloadLogger.info("Starting original: \(file.name, privacy: .private)")
                do {
                    let url = try await OriginalDownloadProgress.$reporter.withValue({ bytes, expected in
                        Task { await self.report(id, transferID: transferID, bytes: bytes, expected: expected) }
                    }) {
                        try await download(id)
                    }
                    try Task.checkCancellation()
                    let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? file.size
                    originalDownloadLogger.info(
                        "Finished original: \(file.name, privacy: .private), \(bytes) bytes in \(String(describing: ContinuousClock.now - start))"
                    )
                    finish(id, with: .success(url), bytes: bytes)
                } catch {
                    if !Task.isCancelled {
                        originalDownloadLogger.error(
                            "Failed original: \(file.name, privacy: .private), \(error.localizedDescription, privacy: .private)"
                        )
                    }
                    finish(id, with: .failure(error), cancelled: Task.isCancelled)
                }
            }
            entries[id] = entry
        }
        if waiting.isEmpty { waiting = [] }
    }

    private func report(_ id: UUID, transferID: UUID, bytes: Int64, expected: Int64?) {
        guard var entry = entries[id], entry.transferID == transferID,
              let task = entry.task, !task.isCancelled else { return }
        entry.bytes = bytes
        entry.expected = expected
        entries[id] = entry
        for ticket in entry.tickets.values { ticket.report(bytes: bytes, expected: expected) }
    }

    private func finish(_ id: UUID, with result: Result<URL, Error>, bytes: Int64 = 0, cancelled: Bool = false) {
        running -= 1
        if let entry = entries.removeValue(forKey: id) {
            let remaining = entry.tickets.filter { !$0.value.isCancelled }
            if cancelled && !remaining.isEmpty {
                // A new consumer arrived after the previous consumer cancelled the underlying transfer.
                entries[id] = Entry(file: entry.file, tickets: remaining)
                waiting.append(id)
            } else {
                for ticket in remaining.values { ticket.finish(result, bytes: bytes) }
            }
        }
        drain()
    }
}
