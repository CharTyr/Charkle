import CharkleCore
import Foundation
import Synchronization

/// Shared by the App's download coordinator and AppKit file promise export.
package nonisolated final class OriginalDownloadTicket: Sendable {
    package enum DownloadState: Equatable, Sendable {
        case inProgress
        case completed
        case failed
        case cancelled
    }

    package enum Event: Sendable {
        case downloading
        case progress(Int64, Int64?)
        case completed(Int64)
        case failed(String)
        case cancelled
    }

    private struct State {
        var result: Result<URL, Error>?
        var waiters: [CheckedContinuation<URL, Error>] = []
        var completionObservers: [@Sendable () -> Void] = []
        var bytes: Int64 = 0
        var expected: Int64?
        var progress: Progress?
    }

    private let state = Mutex(State())
    private let pending = DispatchGroup()
    private let lease: OriginalCacheLease?
    private let didUpdate: @Sendable (Event) -> Void
    private let didCancel: @Sendable () -> Void

    package init(
        lease: OriginalCacheLease?,
        didUpdate: @escaping @Sendable (Event) -> Void,
        didCancel: @escaping @Sendable () -> Void
    ) {
        self.lease = lease
        self.didUpdate = didUpdate
        self.didCancel = didCancel
        pending.enter()
    }

    package var isCancelled: Bool {
        state.withLock { if case .failure(is CancellationError) = $0.result { true } else { false } }
    }

    var currentResult: Result<URL, Error>? {
        state.withLock { $0.result }
    }

    package var downloadState: DownloadState {
        state.withLock {
            switch $0.result {
            case nil: .inProgress
            case .success: .completed
            case .failure(is CancellationError): .cancelled
            case .failure: .failed
            }
        }
    }

    package func started() { didUpdate(.downloading) }

    package func report(bytes: Int64, expected: Int64?) {
        let progress = state.withLock { state -> Progress? in
            guard state.result == nil else { return nil }
            state.bytes = bytes
            state.expected = expected
            return state.progress
        }
        if let progress {
            if let expected { progress.totalUnitCount = expected }
            if progress.totalUnitCount > 0 { progress.completedUnitCount = min(bytes, progress.totalUnitCount) }
        }
        didUpdate(.progress(bytes, expected))
    }

    func attach(_ progress: Progress) {
        let (bytes, expected) = state.withLock {
            $0.progress = progress
            return ($0.bytes, $0.expected)
        }
        if let expected { progress.totalUnitCount = expected }
        if progress.totalUnitCount > 0 { progress.completedUnitCount = min(bytes, progress.totalUnitCount) }
    }

    func detachProgress() { state.withLock { $0.progress = nil } }

    @discardableResult
    package func finish(_ result: Result<URL, Error>, bytes: Int64 = 0) -> Bool {
        let listeners = state.withLock { state -> ([CheckedContinuation<URL, Error>], [@Sendable () -> Void])? in
            guard state.result == nil else { return nil }
            state.result = result
            let listeners = (state.waiters, state.completionObservers)
            state.waiters.removeAll()
            state.completionObservers.removeAll()
            return listeners
        }
        guard let (waiters, observers) = listeners else { return false }
        switch result {
        case .success: didUpdate(.completed(bytes))
        case .failure(is CancellationError): didUpdate(.cancelled)
        case .failure(let error): didUpdate(.failed(error.localizedDescription))
        }
        pending.leave()
        CFRunLoopWakeUp(CFRunLoopGetMain())
        for waiter in waiters { waiter.resume(with: result) }
        for observer in observers { observer() }
        return true
    }

    func observeCompletion(_ observer: @escaping @Sendable () -> Void) {
        let completed = state.withLock {
            guard $0.result == nil else { return true }
            $0.completionObservers.append(observer)
            return false
        }
        if completed { observer() }
    }

    package func cancel() {
        if finish(.failure(CancellationError())) { didCancel() }
    }

    package func value() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let existing = state.withLock { state -> Result<URL, Error>? in
                if let result = state.result { return result }
                state.waiters.append(continuation)
                return nil
            }
            if let existing { continuation.resume(with: existing) }
        }
    }

    /// Blocks only the calling file-promise background worker queue until the download settles.
    func wait() -> Result<URL, Error>? {
        pending.wait()
        return state.withLock { $0.result }
    }

    /// Timed wait used by background callers and when the main loop has no event sources.
    func wait(until deadline: Date) -> Result<URL, Error>? {
        if let existing = currentResult { return existing }
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { return currentResult }
        _ = pending.wait(timeout: .now() + remaining)
        return state.withLock { $0.result }
    }
}
