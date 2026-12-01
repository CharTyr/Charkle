import Foundation
import Synchronization

package enum OriginalDownloadProgress {
    package typealias Reporter = @Sendable (_ received: Int64, _ expected: Int64?) -> Void

    @TaskLocal package static var reporter: Reporter?

    struct ByteRange: Sendable {
        let offset: Int64
        let total: Int64

        func received(_ bytes: Int64, status: Int) -> Int64? {
            switch status {
            case 206: offset + min(bytes, total - offset)
            case 200: min(bytes, total) // The server may ignore the Range header.
            default: nil
            }
        }
    }

    static func monotonic(_ report: @escaping Reporter) -> Reporter {
        let previous = Mutex<Int64>(-1)
        return { bytes, expected in
            // Serialize emission as well as the comparison so timer and completion samples stay ordered.
            previous.withLock {
                guard bytes > $0 else { return }
                $0 = bytes
                report(bytes, expected)
            }
        }
    }

    static func download(
        _ request: URLRequest,
        using session: URLSession,
        range: ByteRange? = nil
    ) async throws -> (URL, URLResponse) {
        guard let reporter else { return try await session.download(for: request) }
        let report: @Sendable (Int64, URLResponse?) -> Void = { bytes, response in
            if let range {
                guard let http = response as? HTTPURLResponse,
                      let received = range.received(bytes, status: http.statusCode) else { return }
                reporter(received, range.total)
            } else {
                let expected = response?.expectedContentLength ?? -1
                reporter(bytes, expected > 0 ? expected : nil)
            }
        }
        let transfer = Transfer(report: report)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.downloadTask(with: request) { location, response, error in
                    transfer.finish()
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let location, let response else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                        return
                    }
                    do {
                        // Foundation removes the result when its completion handler returns.
                        let saved = FileManager.default.temporaryDirectory.appending(path: "charkle-download-\(UUID())")
                        try FileManager.default.moveItem(at: location, to: saved)
                        if let bytes = try? saved.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                            report(Int64(bytes), response)
                        }
                        continuation.resume(returning: (saved, response))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
                transfer.start(task)
            }
        } onCancel: {
            transfer.cancel()
        }
    }

    private final class Transfer: Sendable {
        private struct State {
            var task: URLSessionDownloadTask?
            var timer: (any DispatchSourceTimer)?
            var cancelled = false
        }

        private let state = Mutex(State())
        private let report: @Sendable (Int64, URLResponse?) -> Void

        init(report: @escaping @Sendable (Int64, URLResponse?) -> Void) {
            self.report = report
        }

        func start(_ task: URLSessionDownloadTask) {
            let shouldStart = state.withLock {
                guard !$0.cancelled else { return false }
                let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100), leeway: .milliseconds(20))
                timer.setEventHandler { [report, weak task] in
                    guard let task else { return }
                    let bytes = task.countOfBytesReceived
                    if bytes > 0 { report(bytes, task.response) }
                }
                $0.task = task
                $0.timer = timer
                timer.activate()
                return true
            }
            if shouldStart { task.resume() } else { task.cancel() }
        }

        func finish() {
            let timer = state.withLock {
                let timer = $0.timer
                $0.task = nil
                $0.timer = nil
                return timer
            }
            timer?.cancel()
        }

        func cancel() {
            let task = state.withLock {
                $0.cancelled = true
                return $0.task
            }
            task?.cancel()
        }
    }
}
