import CharkleCore
import Foundation

/// Video playback support for the detail stage, settings and gallery: Quick Look preview preferences,
/// playback leases, local / cloud original resolution and the in-place bookmark video cache.
/// Mirrors macOS `AppCoordinatorStore` (preferences), `LibraryStore` (leases, binding) and
/// `SyncAndAIStore` (release receipts) so both platforms report the same outcomes.
extension MobileAppStore {
    // MARK: - Quick Look Preview Preferences

    var autoPlayVideo: Bool {
        get { quickLookPreferences.autoPlayVideo }
        set { quickLookPreferences.autoPlayVideo = newValue }
    }

    var customizedQuickLookFormatCount: Int {
        quickLookPreferences.formatModes.count
    }

    func quickLookMode(for asset: AssetRecord) -> QuickLookPreviewMode {
        quickLookPreferences.resolvedMode(for: asset)
    }

    func setQuickLookRule(_ rule: QuickLookFormatRule, for format: QuickLookFormatKey) {
        quickLookPreferences.setRule(rule, for: format)
    }

    func resetQuickLookFormatRules() {
        quickLookPreferences.formatModes = [:]
    }

    func persistQuickLookPreferences() {
        guard let data = try? JSONEncoder().encode(quickLookPreferences) else { return }
        UserDefaults.standard.set(data, forKey: Self.quickLookPreferencesDefaultsKey)
    }

    // MARK: - Originals & Playback Leases

    /// Synchronous zero-network hit for an original already on disk.
    func cachedOriginalURL(for asset: AssetRecord) -> URL? {
        engine.cachedOriginalURL(for: asset)
    }

    /// Local original first; otherwise pulls it from the cloud backend and refreshes the in-memory record
    /// so `hasLocalVideoOriginal` and the inspector reflect the download immediately.
    func resolveOriginalURL(for asset: AssetRecord) async throws -> URL {
        if let cached = engine.cachedOriginalURL(for: asset) {
            return cached
        }
        let url = try await engine.originalURL(for: asset.id)
        if let fresh = try? await engine.fetchAsset(id: asset.id),
           fresh.isLocalOriginalCached != asset.isLocalOriginalCached || fresh.contentHash != asset.contentHash {
            applyHydratedAsset(fresh)
        }
        return url
    }

    /// Protects an asset's local original from eviction / release while it is on screen or in PiP.
    func beginPlaybackLease(for assetID: UUID) async -> UUID {
        await engine.beginPlaybackLease(for: assetID)
    }

    func endPlaybackLease(_ token: UUID) async {
        await engine.endPlaybackLease(token)
    }

    // MARK: - In-Place Bookmark Video Binding

    /// Binds a downloaded file back onto its bookmark instead of creating a separate asset.
    func bindVideoFileToBookmark(
        assetID: UUID,
        fileURL: URL,
        storagePolicy: VideoBookmarkStoragePolicy
    ) async throws -> AssetRecord {
        let bound = try await engine.attachVideoFileToBookmark(
            assetID: assetID,
            fileURL: fileURL,
            storagePolicy: storagePolicy
        )
        applyHydratedAsset(bound)
        thumbnails.invalidate(assetIDs: [bound.id])
        await refreshVideoCacheState()
        return bound
    }

    /// Thin wrapper used by the quality picker; `option == nil` downloads the default quality.
    @discardableResult
    func downloadAndBindBookmarkVideo(
        assetID: UUID,
        option: VideoQualityOption?,
        storagePolicy: VideoBookmarkStoragePolicy = .temporaryCache
    ) async throws -> AssetRecord {
        let bound = try await engine.downloadAndBindBookmarkVideo(
            assetID: assetID,
            option: option,
            storagePolicy: storagePolicy
        )
        applyHydratedAsset(bound)
        thumbnails.invalidate(assetIDs: [bound.id])
        await refreshVideoCacheState()
        if hasConnectedCloudBackend {
            Task { await self.syncNow(quiet: true) }
        }
        return bound
    }

    /// Downloads a social / web bookmark's video back onto the bookmark (the detail stage and menus).
    func downloadBookmarkVideoInPlace(_ asset: AssetRecord, storagePolicy: VideoBookmarkStoragePolicy) async {
        if asset.richMetadata?.socialPost != nil {
            _ = await extractAllMediaFromSocialPost(postAsset: asset, videoStoragePolicy: storagePolicy)
        } else {
            _ = await extractAllMediaFromLinkAsset(asset, videoStoragePolicy: storagePolicy)
        }
    }

    static func boundVideoToast(for policy: VideoBookmarkStoragePolicy) -> String {
        switch policy {
        case .temporaryCache: "视频已下载到本地（临时缓存），可在设置中释放"
        case .pinOffline: "视频已下载并离线保留"
        }
    }

    // MARK: - Downloaded Video Cache

    func refreshVideoCacheState() async {
        cacheStats = await engine.cacheStats()
        downloadedVideoCacheItems = (try? await engine.listDownloadedVideoCache()) ?? []
    }

    func downloadedVideoCacheItem(for assetID: UUID) -> DownloadedVideoCacheItem? {
        downloadedVideoCacheItems.first(where: { $0.assetID == assetID })
    }

    var downloadedVideoCacheSummary: String {
        guard cacheStats.downloadedVideoCount > 0 else {
            return "暂无已下载的视频"
        }
        let total = ByteCountFormatter.string(fromByteCount: cacheStats.downloadedVideoBytes, countStyle: .file)
        let reclaimable = ByteCountFormatter.string(fromByteCount: cacheStats.reclaimableVideoBytes, countStyle: .file)
        return "\(cacheStats.downloadedVideoCount) 个，共 \(total)；可回收 \(cacheStats.reclaimableVideoCount) 个（\(reclaimable)）"
    }

    /// Releases bound bookmark videos back to online bookmarks. Callers releasing the video that is
    /// currently on screen must stop playback and hand back their lease first, otherwise Core reports
    /// it as「正在播放」and skips it.
    @discardableResult
    func releaseBookmarkLocalVideos(
        assetIDs: [UUID],
        forcePinned: Bool = false
    ) async -> ReleaseLocalVideoReport? {
        guard !assetIDs.isEmpty else { return nil }
        isManagingVideoCache = true
        defer { isManagingVideoCache = false }
        do {
            let report = try await engine.releaseBookmarkLocalVideos(assetIDs: assetIDs, forcePinned: forcePinned)
            await rehydrateAssets(report.releasedAssetIDs)
            await refreshVideoCacheState()
            if report.releasedCount > 0 {
                let freed = ByteCountFormatter.string(fromByteCount: report.freedBytes, countStyle: .file)
                MobileHaptics.success()
                showToast(
                    "已释放 \(report.releasedCount) 个视频本地缓存（\(freed)），已还原为在线书签"
                        + Self.skippedSuffix(report),
                    tone: .success
                )
            } else if report.skippedPlayingCount > 0 {
                showToast("\(report.skippedPlayingCount) 个视频正在播放，稍后再释放", tone: .warning)
            } else {
                showToast("没有可释放的视频缓存（离线保留项未改动）", tone: .info)
            }
            return report
        } catch {
            MobileHaptics.error()
            showToast("释放失败：\(error.localizedDescription)", tone: .error)
            return nil
        }
    }

    @discardableResult
    func releaseAllDownloadedVideoCache(includePinned: Bool = false) async -> ReleaseLocalVideoReport? {
        isManagingVideoCache = true
        defer { isManagingVideoCache = false }
        do {
            let report = try await engine.releaseAllDownloadedVideoCache(includePinned: includePinned)
            await rehydrateAssets(report.releasedAssetIDs)
            await refreshVideoCacheState()
            if report.releasedCount > 0 {
                let freed = ByteCountFormatter.string(fromByteCount: report.freedBytes, countStyle: .file)
                MobileHaptics.success()
                showToast(
                    "已释放 \(report.releasedCount) 个已下载视频缓存（共 \(freed)）" + Self.skippedSuffix(report),
                    tone: .success
                )
            } else if report.skippedPlayingCount > 0 {
                showToast(
                    "\(report.skippedPlayingCount) 个视频正在播放，稍后再释放" + Self.skippedPinnedSuffix(report),
                    tone: .warning
                )
            } else if report.skippedPinnedCount > 0 {
                showToast("当前没有可回收的已下载视频缓存（\(report.skippedPinnedCount) 个离线保留项未改动）", tone: .info)
            } else {
                showToast("当前没有可回收的已下载视频缓存", tone: .info)
            }
            return report
        } catch {
            MobileHaptics.error()
            showToast("释放失败：\(error.localizedDescription)", tone: .error)
            return nil
        }
    }

    /// Flips a downloaded bookmark video between the reclaimable cache and offline retention.
    func setDownloadedVideoPinnedOffline(assetID: UUID, pinned: Bool) async {
        await patchAssets(
            AssetBatchPatch(assetIDs: [assetID], pinnedOffline: pinned),
            successToast: pinned ? "已设为离线保留，不会被自动回收" : "已改为临时缓存，空间不足时可回收"
        )
        await refreshVideoCacheState()
    }

    func rehydrateAssets(_ ids: [UUID]) async {
        guard !ids.isEmpty else { return }
        for id in ids {
            if let fresh = try? await engine.fetchAsset(id: id) {
                applyHydratedAsset(fresh)
            }
        }
        thumbnails.invalidate(assetIDs: ids)
    }

    private static func skippedSuffix(_ report: ReleaseLocalVideoReport) -> String {
        (report.skippedPlayingCount > 0 ? "；\(report.skippedPlayingCount) 个正在播放的视频已跳过" : "")
            + skippedPinnedSuffix(report)
    }

    private static func skippedPinnedSuffix(_ report: ReleaseLocalVideoReport) -> String {
        report.skippedPinnedCount > 0 ? "；\(report.skippedPinnedCount) 个离线保留项未改动" : ""
    }
}

extension AssetRecord {
    /// Tapping hands off to Safari only for plain web links with nothing richer to show in-app.
    /// A bookmark with a bound (local or cloud) video always opens the in-app player.
    var mobileOpensExternallyOnTap: Bool {
        isExternalWebLink
            && !hasPlayableBoundVideo
            && !hasExtractableLinkMedia
            && richMetadata?.webPage?.hasRichSummary != true
    }

    /// A bookmark whose bound video file is on this device and can be released back to an online bookmark.
    var isReleasableBookmarkVideo: Bool {
        mediaKind == .webBookmark && hasLocalVideoOriginal
    }
}
