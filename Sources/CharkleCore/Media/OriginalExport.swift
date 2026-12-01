import Foundation

package enum OriginalExport {
    package static func deduplicatedPrimaryIDs(for ids: [UUID], primaryID: (UUID) -> UUID) -> [UUID] {
        var seen = Set<UUID>(minimumCapacity: ids.count)
        return ids.map(primaryID).filter { seen.insert($0).inserted }
    }

    package struct Resolution: Sendable {
        package let resolved: [(id: UUID, url: URL)]
        package let failed: Int
    }

    /// Starts another download only after a slot is freed and returns URLs in selection order.
    /// Cancellation discards the entire batch, including any results already received.
    package static func resolve(
        ids: [UUID],
        cached: [UUID: URL],
        parallelism: Int = 4,
        download: @escaping @Sendable (UUID) async throws -> URL,
        progress: (Int, Int) -> Void
    ) async -> Resolution? {
        guard !Task.isCancelled else { return nil }
        let missing = ids.enumerated().filter { cached[$0.element] == nil }
        var urls = ids.map { cached[$0] }
        return await withTaskGroup(of: (Int, URL?).self) { group in
            var outstanding = missing.makeIterator()
            if !missing.isEmpty { progress(0, missing.count) }
            for _ in 0..<min(max(1, parallelism), missing.count) {
                guard let entry = outstanding.next() else { break }
                _ = group.addTaskUnlessCancelled { (entry.offset, try? await download(entry.element)) }
            }
            var completed = 0
            while let (index, url) = await group.next() {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    return nil
                }
                urls[index] = url
                completed += 1
                progress(completed, missing.count)
                if let entry = outstanding.next() {
                    _ = group.addTaskUnlessCancelled { (entry.offset, try? await download(entry.element)) }
                }
            }
            guard !Task.isCancelled else { return nil }
            let resolved = zip(ids, urls).compactMap { id, url in url.map { (id, $0) } }
            return Resolution(resolved: resolved, failed: ids.count - resolved.count)
        }
    }

    #if os(macOS)
    /// The callback receives the proposed filename. Keep it when possible and add a suffix on collision.
    package static func destination(for proposedURL: URL, attempt: Int) -> URL {
        guard attempt > 1 else { return proposedURL }
        let (stem, extensionSuffix) = MediaPipeline.storageNameParts(proposedURL.lastPathComponent)
        let suffix = " \(attempt)" + extensionSuffix
        var bytesLeft = 255 - suffix.utf8.count
        let bounded = stem.prefix {
            bytesLeft -= String($0).utf8.count
            return bytesLeft >= 0
        }
        return proposedURL.deletingLastPathComponent().appending(path: String(bounded) + suffix)
    }

    /// Stage on the destination volume so publication is atomic and can never replace an existing entry.
    @discardableResult
    package static func copy(_ source: URL, to proposedURL: URL, isCancelled: () -> Bool = { false }) throws -> URL {
        let directory = proposedURL.deletingLastPathComponent()
        let staging = directory.appending(path: ".charkle-export-\(UUID())", directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let staged = staging.appending(path: "original")
        defer {
            staged.withUnsafeFileSystemRepresentation { if let path = $0 { _ = unlink(path) } }
            staging.withUnsafeFileSystemRepresentation { if let path = $0 { _ = rmdir(path) } }
        }
        try manager.copyItem(at: source, to: staged)
        var attempt = 1
        while true {
            guard !isCancelled() else { throw CancellationError() }
            let target = destination(for: proposedURL, attempt: attempt)
            let code = staged.withUnsafeFileSystemRepresentation { from in
                target.withUnsafeFileSystemRepresentation { to in
                    guard let from, let to else { return EINVAL }
                    return renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
                }
            }
            if code == 0 { return target }
            guard code == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            attempt += 1
        }
    }
    #endif
}
