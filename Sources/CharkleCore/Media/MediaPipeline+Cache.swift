import Foundation
import Synchronization

/// Keeps a group of originals available until its consumer releases the lease.
public final class OriginalCacheLease: Sendable {
    private let release: @Sendable () -> Void

    init(release: @escaping @Sendable () -> Void) {
        self.release = release
    }

    deinit { release() }
}

final class PlaybackLeases: Sendable {
    private let leases = Mutex<[UUID: Set<UUID>]>([:])

    var assetIDs: Set<UUID> {
        leases.withLock { $0.values.reduce(into: Set<UUID>()) { $0.formUnion($1) } }
    }

    func begin(for assetID: UUID) -> UUID {
        begin(for: [assetID])
    }

    func begin(for assetIDs: Set<UUID>) -> UUID {
        let token = UUID()
        leases.withLock { $0[token] = assetIDs }
        return token
    }

    func end(_ token: UUID) {
        leases.withLock { _ = $0.removeValue(forKey: token) }
    }

    func evictIfUnleased(_ assetID: UUID, perform: () throws -> Bool) rethrows -> Bool {
        try withUnleasedAsset(assetID, perform: perform) ?? false
    }

    func withUnleasedAsset<T>(_ assetID: UUID, perform: () throws -> T) rethrows -> T? {
        try leases.withLock { active in
            guard !active.values.contains(where: { $0.contains(assetID) }) else { return nil }
            return try perform()
        }
    }
}

extension MediaPipeline {
    private struct EvictionCandidate: Sendable {
        let id: UUID
        let url: URL
        let bytes: Int64
        let isBookmarkVideo: Bool
    }

    private struct EvictionPlan: Sendable {
        let candidatesToRemove: [EvictionCandidate]
        let budget: Int64
        let initialSize: Int64
        let initialCount: Int
        let pinnedOfflineBytes: Int64
        let pinnedAssetCount: Int
        let bookmarkVideoIDs: Set<UUID>
        let pinnedIDs: Set<UUID>
    }

    /// An external save becomes a pending content op only after its refresh commits. Until then the file
    /// on disk may be the only copy of the edit, so keep originals whose size no longer matches the record
    /// or that were modified after Charkle last installed, opened or refreshed them (`original_cache`).
    static func mayHoldUnrefreshedEdit(_ file: URL, asset: AssetRecord, lastTouched: Date?) -> Bool {
        // Read attributes directly: URL resource values are cached per URL instance.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path) else { return true }
        if let size = (attributes[.size] as? NSNumber)?.int64Value, asset.fileSizeBytes > 0,
           size != asset.fileSizeBytes { return true }
        if let lastTouched, let modified = attributes[.modificationDate] as? Date,
           modified.timeIntervalSince(lastTouched) > 2 { return true }
        return false
    }

    private static func contentProtectedFromEviction(
        in store: isolated LibraryDatabase, config: DriveSyncConfig?, bound: Set<UUID>
    ) throws -> Set<UUID> {
        let pending = try store.pendingContentAssetIDs()
        let hasSyncDestination = config?.enabledBackends.contains {
            $0.mode != .localOnly || !$0.localLibraryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } ?? false
        // Local-only bookmark videos without a remote binding can still revert to their online stub.
        return hasSyncDestination ? pending : pending.intersection(bound)
    }

    func cache(
        in database: LibraryDatabase,
        evict: Bool,
        keeping: Set<UUID>,
        canEvictCloudOriginals: Bool = true,
        playbackLeases: PlaybackLeases = PlaybackLeases(),
        computeStats: Bool = true
    ) async throws -> CacheStats {
        try await database.removeDeletedMedia(using: self)

        if evict && !computeStats {
            let needsScan = try await database.transaction { store -> Bool in
                let syncCfg: DriveSyncConfig? = try store.state("driveConfig")
                let hasCloudBackend = syncCfg.map { !$0.enabledCloudBackends.isEmpty } ?? false
                if canEvictCloudOriginals && hasCloudBackend {
                    return true
                }
                let bookmarks = try store.fetchAssets(matching: FilterCriteria(kinds: [.webBookmark]))
                return bookmarks.contains(where: \.hasAttachedVideoFile)
            }
            if !needsScan {
                return CacheStats()
            }
        }

        // Enumerate Originals/ outside SQLite write lock so filesystem I/O never holds BEGIN IMMEDIATE.
        let files = try await originalEntries(in: database)
        let totalSize = files.reduce(Int64(0)) { $0 + $1.bytes }

        let plan = try await database.transaction { store -> EvictionPlan in
            let originalBudget = CacheStats().budgetBytes
            let budget: Int64 = try store.state("cacheBudgetBytes") ?? originalBudget
            let syncCfg: DriveSyncConfig? = try store.state("driveConfig")
            let pinned = try store.protectedAssetIDs()
            let pinnedFiles = files.filter { pinned.contains($0.id) }
            let pinnedBytes = pinnedFiles.reduce(Int64(0)) { $0 + $1.bytes }

            let bookmarks = try store.fetchAssets(matching: FilterCriteria(kinds: [.webBookmark]))
            let bookmarkVideoIDs = Set(bookmarks.lazy.filter(\.hasAttachedVideoFile).map(\.id))

            // Never evict local cloud originals in pure local mode or when cloud recovery is unavailable.
            // Unpinned downloaded bookmark videos remain reclaimable because they revert cleanly to online stubs.
            let hasCloudBackend = syncCfg.map { !$0.enabledCloudBackends.isEmpty } ?? false
            let cloudEvictionAllowed = canEvictCloudOriginals && hasCloudBackend
            var toRemove: [EvictionCandidate] = []
            if evict && totalSize > budget {
                let bound = Set(try store.assetDriveBindings().map { $0.1 })
                let pendingContent = try Self.contentProtectedFromEviction(in: store, config: syncCfg, bound: bound)
                let recoverable = cloudEvictionAllowed ? bound : []
                let access = try store.originalAccessTimes()
                let candidates = files.filter { entry in
                    guard !pinned.contains(entry.id), !keeping.contains(entry.id),
                          !pendingContent.contains(entry.id) else { return false }
                    return recoverable.contains(entry.id) || bookmarkVideoIDs.contains(entry.id)
                }
                .sorted { (access[$0.id] ?? .distantPast, $0.id.uuidString) < (access[$1.id] ?? .distantPast, $1.id.uuidString) }

                var projectedSize = totalSize
                for entry in candidates where projectedSize > budget {
                    toRemove.append(EvictionCandidate(
                        id: entry.id,
                        url: entry.url,
                        bytes: entry.bytes,
                        isBookmarkVideo: bookmarkVideoIDs.contains(entry.id)
                    ))
                    projectedSize -= entry.bytes
                }
            }

            return EvictionPlan(
                candidatesToRemove: toRemove,
                budget: budget,
                initialSize: totalSize,
                initialCount: files.count,
                pinnedOfflineBytes: pinnedBytes,
                pinnedAssetCount: pinned.count,
                bookmarkVideoIDs: bookmarkVideoIDs,
                pinnedIDs: pinned
            )
        }

        var remainingBookmarkVideoIDs = plan.bookmarkVideoIDs

        if !plan.candidatesToRemove.isEmpty {
            let revertedBookmarks = try await database.transaction { store -> Set<UUID> in
                // Keep the pending-content check and removal in the same transaction as writeback.
                let pendingContent = try Self.contentProtectedFromEviction(
                    in: store, config: store.state("driveConfig"), bound: Set(store.assetDriveBindings().map { $0.1 })
                )
                let lastTouched = try store.originalAccessTimes()
                var reverted = Set<UUID>()
                var uncached: [UUID] = []
                for entry in plan.candidatesToRemove {
                    guard !pendingContent.contains(entry.id), var asset = try store.asset(id: entry.id),
                          try !store.isProtectedAsset(entry.id),
                          let current = storedOriginal(for: asset),
                          current.resolvingSymlinksInPath().path == entry.url.resolvingSymlinksInPath().path,
                          !Self.mayHoldUnrefreshedEdit(current, asset: asset, lastTouched: lastTouched[entry.id]) else { continue }
                    if entry.isBookmarkVideo {
                        guard !asset.isTrashed, asset.hasAttachedVideoFile else { continue }
                        let didRevert = try? playbackLeases.evictIfUnleased(entry.id) {
                            _ = try revertBookmarkVideoOriginalToStub(for: asset) { _ = try store.saveAssetLocally($0) }
                            return true
                        }
                        if didRevert == true { reverted.insert(entry.id) }
                    } else {
                        guard asset.driveFileID != nil else { continue }
                        let removed = try? playbackLeases.evictIfUnleased(entry.id) {
                            try removeOriginalEntry(at: entry.url)
                            return true
                        }
                        guard removed == true || storedOriginal(for: asset) == nil else { continue }
                        asset.isLocalOriginalCached = cachedOriginal(for: asset) != nil
                        try store.put(asset)
                        if !asset.isLocalOriginalCached {
                            uncached.append(entry.id)
                        }
                    }
                }
                try store.removeOriginalCacheEntries(uncached)
                return reverted
            }
            remainingBookmarkVideoIDs.subtract(revertedBookmarks)
        }

        guard computeStats else {
            return CacheStats(budgetBytes: plan.budget)
        }

        let liveFiles = plan.candidatesToRemove.isEmpty ? files : try await originalEntries(in: database)
        let liveTotalBytes = liveFiles.reduce(Int64(0)) { $0 + $1.bytes }
        let livePinnedBytes = liveFiles
            .filter { plan.pinnedIDs.contains($0.id) }
            .reduce(Int64(0)) { $0 + $1.bytes }

        var downloadedVideoBytes: Int64 = 0
        var downloadedVideoCount = 0
        var reclaimableVideoBytes: Int64 = 0
        var reclaimableVideoCount = 0
        for entry in liveFiles where remainingBookmarkVideoIDs.contains(entry.id) {
            downloadedVideoBytes += entry.bytes
            downloadedVideoCount += 1
            if !plan.pinnedIDs.contains(entry.id) {
                reclaimableVideoBytes += entry.bytes
                reclaimableVideoCount += 1
            }
        }

        return CacheStats(
            thumbnailBytes: thumbnailBytes(),
            originalCacheBytes: liveTotalBytes,
            pinnedOfflineBytes: livePinnedBytes,
            budgetBytes: plan.budget,
            cachedOriginalCount: liveFiles.count,
            pinnedAssetCount: plan.pinnedAssetCount,
            downloadedVideoBytes: downloadedVideoBytes,
            downloadedVideoCount: downloadedVideoCount,
            reclaimableVideoBytes: reclaimableVideoBytes,
            reclaimableVideoCount: reclaimableVideoCount
        )
    }
}
