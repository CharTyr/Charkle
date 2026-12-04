import AppKit
import CharkleCanvas
import CharkleCore
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

private let libraryStoreLogger = Logger(subsystem: "com.charkle.app", category: "LibraryStore")

/// Domain store for the visual reference library, inbox triage, folders, tags, filtering,
/// multi-selection, batch editing, and asset ingestion.
@Observable
public final class LibraryStore {
    public let engine: any CharkleEngineProtocol
    public let thumbnailLoader: ThumbnailImageLoader
    let originalDownloads: OriginalDownloadCenter
    @ObservationIgnored private weak var coordinator: AppCoordinatorStore?

    public var assets: [AssetRecord] = [] {
        didSet {
            if !isUpdatingAssetsInPlace {
                rebuildVisibleAssetIndex()
            }
            if !suppressAssetsRevisionIncrement {
                assetsRevision &+= 1
            }
        }
    }
    public private(set) var assetsRevision: Int = 0
    public var allAssetsByID: [UUID: AssetRecord] = [:] {
        didSet {
            if !isBatchUpdating && !suppressDerivedAssetRebuild {
                rebuildAssetDerivedCaches()
            }
        }
    }
    public private(set) var cachedRecentActivityAssets: [AssetRecord] = []
    public private(set) var activeAssetCount: Int = 0
    public private(set) var untaggedAssetCount: Int = 0
    public private(set) var trashedAssetCount: Int = 0

    /// Total number of assets stored across the entire library (including trashed items),
    /// unaffected by current destination or search/visual filters.
    public var libraryAssetCount: Int { allAssetsByID.count }
    public var folders: [FolderRecord] = [] {
        didSet {
            if !isBatchUpdating {
                rebuildFolderDerivedCaches()
                rebuildFolderAssetRollupCaches()
            }
        }
    }
    public var smartFolders: [SmartFolderRecord] = [] {
        didSet {
            if !isBatchUpdating {
                rebuildSmartFolderCountCaches()
            }
        }
    }
    public var activeSmartFolderID: UUID?
    public var tagCounts: [TagCount] = [] {
        didSet {
            if !isBatchUpdating {
                rebuildSidebarTagCaches()
            }
        }
    }
    public var inboxCount: Int = 0

    // Precomputed observable derived caches (O(1) reads during SwiftUI view body passes)
    private var cachedSubtreeAssetCounts: [UUID: Int] = [:]
    private var cachedSubtreePinnedOffline: [UUID: Bool] = [:]
    private var cachedSmartFolderCounts: [UUID: Int] = [:]
    private var cachedFolderByID: [UUID: FolderRecord] = [:]
    private var cachedChildFoldersByParent: [UUID?: [FolderRecord]] = [:]
    private var cachedFolderHierarchyRoots: [FolderHierarchyNode] = []
    private var cachedFlattenedFolderHierarchy: [FolderHierarchyNode] = []
    private var cachedFolderBreadcrumbs: [UUID: [FolderRecord]] = [:]
    private var cachedFolderDisplayPaths: [UUID: String] = [:]
    private var cachedTopTenSidebarTags: [TagCount] = []
    private var cachedRecentFrequentSidebarTags: [TagCount] = []
    private var cachedStackSiblingsByGroupID: [UUID: [AssetRecord]] = [:]
    private var cachedPrimaryAssetByGroupID: [UUID: AssetRecord] = [:]

    public var filter: FilterCriteria = FilterCriteria()
    public var selectedAssetIDs: Set<UUID> = []
    public var cutAssetIDs: Set<UUID> = []
    public var copiedAssetIDs: [UUID] = []
    @ObservationIgnored private var lastInternalPasteboardChangeCount: Int?
    @ObservationIgnored private var pasteboardPreparation: Task<PreparedPasteboardFiles?, Never>?
    @ObservationIgnored private var pasteboardPreparationID: UUID?
    @ObservationIgnored private var pasteboardLease: OriginalCacheLease?
    @ObservationIgnored private var pasteboardLeaseMonitor: Task<Void, Never>?

    public var similarAssets: [ScoredAsset] = []
    public var isLoadingSimilarAssets: Bool = false
    public var suggestedFolder: FolderSuggestion?

    // Phase 2: Unified Hybrid Semantic Search & Inbox Smart Batch Triage
    public var isRunningSemanticSearch: Bool = false
    public var semanticSearchReport: SemanticSearchReport?
    public var isRunningInboxTriage: Bool = false
    public var inboxTriageRecommendations: [InboxTriageRecommendation] = []

    public enum RetagBatchOutcome: Sendable {
        case aiDisabled
        case cancelled(completed: Int, total: Int)
        case finished(succeeded: Int, failed: Int, total: Int, firstError: String?)
    }

    public var isLoading: Bool = false
    public private(set) var isMinimalCaptureMode: Bool = false
    public var enrichingAssetIDs: Set<UUID> = []
    public var enrichCompletedCount: Int = 0
    public var enrichTotalCount: Int = 0
    public var enrichEngineLabel: String = ""
    public var isEnrichingTags: Bool { !enrichingAssetIDs.isEmpty }

    public var cutoutAssetIDs: Set<UUID> = []
    public var cutoutCompletedCount: Int = 0
    public var cutoutTotalCount: Int = 0
    public var isExtractingSubjectCutouts: Bool { !cutoutAssetIDs.isEmpty }
    @ObservationIgnored var subjectCutoutTask: Task<SubjectCutoutBatchOutcome, Never>?
    @ObservationIgnored var subjectCutoutDownload: OriginalDownloadCenter.Request?
    public var lastError: String?

    @ObservationIgnored private var inspectorContextTask: Task<Void, Never>?
    @ObservationIgnored private var inspectorContextAssetID: UUID?
    @ObservationIgnored private var inspectorContextLoaded: Bool = false
    @ObservationIgnored private var metadataHydrationAttemptedIDs: Set<UUID> = []
    /// `"<assetID>|<contentHash>"` keys: a replaced original earns a fresh attempt; cancelled attempts are not recorded.
    @ObservationIgnored private var videoMetadataHydrationAttemptedKeys: Set<String> = []
    @ObservationIgnored private var videoMetadataHydrationInFlightIDs: Set<UUID> = []
    @ObservationIgnored private var imageMetadataCache: [UUID: ExtractedImageMetadata] = [:]
    @ObservationIgnored private var retagTask: Task<RetagBatchOutcome, Never>?
    @ObservationIgnored private var activeRetagBatchID: UUID?
    @ObservationIgnored private var assetsRequestGeneration: UInt64 = 0
    @ObservationIgnored private(set) var fullRefreshGeneration: UInt64 = 0
    @ObservationIgnored private var minimalRefreshGeneration: UInt64 = 0
    @ObservationIgnored private var semanticSearchGeneration: UInt64 = 0
    @ObservationIgnored private var semanticEnhancementDelayTask: Task<Void, Never>?
    @ObservationIgnored private var semanticSearchTask: Task<SemanticSearchReport?, Never>?
    @ObservationIgnored private var hasBootstrapped: Bool = false
    @ObservationIgnored private var activeRefreshAllTask: Task<Void, Never>?
    @ObservationIgnored private var activeRefreshAssetsTask: Task<Void, Never>?
    @ObservationIgnored private var enrichmentDebounceTask: Task<Void, Never>?
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored let cutoutPasteboard: NSPasteboard
    @ObservationIgnored private var enrichmentObserver: NSObjectProtocol?
    @ObservationIgnored private var appDidBecomeActiveObserver: NSObjectProtocol?
    @ObservationIgnored private var linkedOriginalRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var externallyOpenedLinkedAssetIDs: Set<UUID> = []
    @ObservationIgnored private var originalsWatcher: OriginalsEditWatcher?
    @ObservationIgnored private var originalsWatcherStartup: Task<Void, Never>?
    @ObservationIgnored private var visibleAssetIndexByID: [UUID: Int] = [:]
    @ObservationIgnored private var cachedDirectActiveCountByFolder: [UUID: Int] = [:]
    @ObservationIgnored private var cachedDirectUnpinnedCountByFolder: [UUID: Int] = [:]
    @ObservationIgnored private var cachedDescendantFolderIDsPostOrder: [UUID: [UUID]] = [:]
    @ObservationIgnored private var cachedSmartFolderRulesByID: [UUID: SmartFolderRule] = [:]
    @ObservationIgnored private var isBatchUpdating: Bool = false
    @ObservationIgnored private var isUpdatingAssetsInPlace: Bool = false
    @ObservationIgnored private var suppressAssetsRevisionIncrement: Bool = false
    @ObservationIgnored private var suppressDerivedAssetRebuild: Bool = false
    @ObservationIgnored private var hasBuiltFolderDerivedCaches: Bool = false
    @ObservationIgnored private var assetDerivedCachesDirty: Bool = true
    @ObservationIgnored private var recentActivityCacheDirty: Bool = true
    @ObservationIgnored private var sidebarTagCachesDirty: Bool = true
    @ObservationIgnored private var savedSortByBeforeRecent: CharkleCore.SortOrder? = nil
    private static let recentTagsDefaultsKey = "com.charkle.recentlyTouchedTags"
    private static let tagUsageFreqDefaultsKey = "com.charkle.tagUsageFrequency"
    private static let customAssetOrderDefaultsKey = "com.charkle.customAssetOrder.v1"
    private static let gallerySortOrderDefaultsKey = "com.charkle.gallerySortOrder.v1"
    @ObservationIgnored private var recentlyTouchedTags: [String] = []
    @ObservationIgnored private var tagUsageFrequency: [String: Int] = [:]
    public private(set) var customAssetOrder: [UUID] = []

    /// Most-recently-used manual/accepted tag names (most recent first) for autocomplete ranking.
    public var recentTagNames: [String] { recentlyTouchedTags }

    /// Accumulated manual/accepted tag usage frequency keyed by lowercased tag name.
    public var tagUsageFrequencies: [String: Int] { tagUsageFrequency }

    public init(
        engine: any CharkleEngineProtocol,
        coordinator: AppCoordinatorStore? = nil,
        notificationCenter: NotificationCenter = .default,
        cutoutPasteboard: NSPasteboard = .general
    ) {
        self.coordinator = coordinator
        self.engine = engine
        self.notificationCenter = notificationCenter
        self.cutoutPasteboard = cutoutPasteboard
        self.thumbnailLoader = ThumbnailImageLoader(engine: engine)
        self.originalDownloads = OriginalDownloadCenter(lease: { engine.leaseOriginals(for: $0) }) {
            try await engine.originalURL(for: $0)
        }
        self.originalDownloads.onSummary = { [weak coordinator] message in
            coordinator?.showToast(message, icon: "arrow.down.circle")
        }
        self.recentlyTouchedTags = UserDefaults.standard.stringArray(forKey: Self.recentTagsDefaultsKey) ?? []
        self.tagUsageFrequency = UserDefaults.standard.dictionary(forKey: Self.tagUsageFreqDefaultsKey) as? [String: Int] ?? [:]
        if let rawOrder = UserDefaults.standard.stringArray(forKey: Self.customAssetOrderDefaultsKey) {
            self.customAssetOrder = CustomAssetOrderEngine.normalize(rawOrder.compactMap(UUID.init(uuidString:)))
        }
        if let rawSort = UserDefaults.standard.string(forKey: Self.gallerySortOrderDefaultsKey),
           let restoredSort = CharkleCore.SortOrder(rawValue: rawSort) {
            self.filter.sortBy = restoredSort
        }
        self.enrichmentObserver = notificationCenter.addObserver(
            forName: CharkleCoreNotifications.libraryDidEnrichInBackground,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isMinimalCaptureMode else { return }
                self.scheduleCoalescedEnrichmentRefresh()
            }
        }
        self.appDidBecomeActiveObserver = notificationCenter.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshTrackedLinkedOriginalsOnForeground()
            }
        }
    }

    isolated deinit {
        inspectorContextTask?.cancel()
        retagTask?.cancel()
        semanticEnhancementDelayTask?.cancel()
        semanticSearchTask?.cancel()
        activeRefreshAllTask?.cancel()
        activeRefreshAssetsTask?.cancel()
        enrichmentDebounceTask?.cancel()
        linkedOriginalRefreshTask?.cancel()
        pasteboardPreparation?.cancel()
        pasteboardLeaseMonitor?.cancel()
        cancelSubjectCutouts()
        stopOriginalsWatcherForTermination()
        if let observer = enrichmentObserver {
            notificationCenter.removeObserver(observer)
        }
        if let activeObserver = appDidBecomeActiveObserver {
            notificationCenter.removeObserver(activeObserver)
        }
    }

    private func scheduleCoalescedEnrichmentRefresh() {
        enrichmentDebounceTask?.cancel()
        enrichmentDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, !self.isMinimalCaptureMode else { return }
            self.enrichmentDebounceTask = nil
            await self.refreshAll()
        }
    }

    public var primarySelectedAsset: AssetRecord? {
        guard selectedAssetIDs.count == 1, let id = selectedAssetIDs.first else { return nil }
        let list = assets
        if let idx = visibleAssetIndexByID[id], idx < list.count, list[idx].id == id {
            return list[idx]
        }
        return allAssetsByID[id]
    }

    public var selectedAssets: [AssetRecord] {
        guard !selectedAssetIDs.isEmpty else { return [] }
        let list = assets
        if selectedAssetIDs.count < list.count / 4 {
            var indexed: [(Int, AssetRecord)] = []
            indexed.reserveCapacity(selectedAssetIDs.count)
            for id in selectedAssetIDs {
                if let idx = visibleAssetIndexByID[id], idx < list.count, list[idx].id == id {
                    indexed.append((idx, list[idx]))
                }
            }
            indexed.sort { $0.0 < $1.0 }
            return indexed.map(\.1)
        }
        return list.filter { selectedAssetIDs.contains($0.id) }
    }

    public func bootstrap() async {
        guard !isMinimalCaptureMode else {
            // Minimal Capture Mode only needs tiny folder metadata for the Notch target picker.
            await refreshMinimalMetadataOnly()
            return
        }
        if hasBootstrapped && !allAssetsByID.isEmpty {
            startOriginalsWatcherIfNeeded()
            await refreshAll()
            return
        }
        isLoading = true
        defer { isLoading = false }
        await refreshAll()
        hasBootstrapped = true
        startOriginalsWatcherIfNeeded()
        Task { [weak self, engine, originalsWatcherStartup] in
            await originalsWatcherStartup?.value
            let upgradedXHS = await engine.upgradeLegacyXiaohongshuCoversIfNeeded()
            let upgradedDocs = await engine.upgradeLegacyOfficeDocumentThumbnailsIfNeeded()
            let upgradedIDs = upgradedXHS + upgradedDocs
            guard !upgradedIDs.isEmpty, let self else { return }
            self.thumbnailLoader.invalidate(assetIDs: upgradedIDs)
            await self.refreshAll()
        }
    }

    private func startOriginalsWatcherIfNeeded() {
        guard !isMinimalCaptureMode, originalsWatcher == nil, originalsWatcherStartup == nil,
              let liveEngine = engine as? LiveCharkleEngine else { return }
        originalsWatcherStartup = Task { [weak self] in
            _ = await liveEngine.migrateOriginalsToReadableLayoutIfNeeded()
            let path = await OriginalsEditWatcher.resolvedOriginalsPath(liveEngine.originalsDirectory)
            guard !Task.isCancelled, let self else { return }
            self.originalsWatcherStartup = nil
            guard !self.isMinimalCaptureMode else { return }
            self.originalsWatcher = OriginalsEditWatcher(originalsPath: path, engine: liveEngine) { [weak self] updated in
                self?.publishUpdatedAssetThumbnail(updated)
            }
            if self.originalsWatcher == nil {
                libraryStoreLogger.error("Could not start watching originals for external edits.")
            }
        }
    }

    func stopOriginalsWatcherForTermination() {
        originalsWatcherStartup?.cancel()
        originalsWatcherStartup = nil
        originalsWatcher?.stop()
        originalsWatcher = nil
    }

    private static let minimalRecentLimit: Int = 16

    /// Drops heavy in-memory full-library asset lists, search results, metadata caches, and decoded image buffers
    /// while keeping only the latest 16 recent items + folder titles so Notch Shelf capture & quick drag-out
    /// remain instant at minimal RAM.
    public func enterMinimalCaptureMode() {
        isMinimalCaptureMode = true
        cancelSubjectCutouts()
        linkedOriginalRefreshTask?.cancel()
        linkedOriginalRefreshTask = nil
        originalsWatcher?.stop()
        originalsWatcher = nil
        assetsRequestGeneration &+= 1
        fullRefreshGeneration &+= 1
        semanticSearchGeneration &+= 1
        activeRefreshAllTask?.cancel()
        activeRefreshAllTask = nil
        activeRefreshAssetsTask?.cancel()
        activeRefreshAssetsTask = nil
        enrichmentDebounceTask?.cancel()
        enrichmentDebounceTask = nil
        semanticEnhancementDelayTask?.cancel()
        semanticEnhancementDelayTask = nil
        semanticSearchTask?.cancel()
        semanticSearchTask = nil
        isRunningSemanticSearch = false
        inspectorContextTask?.cancel()
        inspectorContextTask = nil
        inspectorContextAssetID = nil
        inspectorContextLoaded = false
        retagTask?.cancel()
        retagTask = nil
        activeRetagBatchID = nil

        let recentSnapshot = Array(recentActivityAssets(limit: Self.minimalRecentLimit))
        isBatchUpdating = true
        assets = []
        allAssetsByID = Dictionary(uniqueKeysWithValues: recentSnapshot.map { ($0.id, $0) })
        cachedRecentActivityAssets = recentSnapshot
        smartFolders = []
        tagCounts = []
        isBatchUpdating = false
        rebuildAssetDerivedCaches()
        rebuildSidebarTagCaches()

        selectedAssetIDs = []
        cutAssetIDs = []
        copiedAssetIDs = []
        similarAssets = []
        isLoadingSimilarAssets = false
        suggestedFolder = nil
        semanticSearchReport = nil
        inboxTriageRecommendations = []
        imageMetadataCache.removeAll()
        metadataHydrationAttemptedIDs.removeAll()
        videoMetadataHydrationAttemptedKeys.removeAll()
        thumbnailLoader.setLowResourceMode(true)
    }

    /// Restores full cache budget synchronously when returning to the main studio window.
    /// Call `await refreshAll()` right after to repopulate in-memory asset collections.
    public func exitMinimalCaptureMode() {
        isMinimalCaptureMode = false
        minimalRefreshGeneration &+= 1
        assetDerivedCachesDirty = true
        recentActivityCacheDirty = true
        sidebarTagCachesDirty = true
        thumbnailLoader.setLowResourceMode(false)
        if hasBootstrapped { startOriginalsWatcherIfNeeded() }
    }

    /// Lightweight metadata refresh used in Minimal Capture Mode (folders, inbox count, and latest 16 recent items only).
    public func refreshMinimalMetadataOnly() async {
        minimalRefreshGeneration &+= 1
        let gen = minimalRefreshGeneration
        do {
            async let folderList = engine.fetchFolders()
            async let inbox = engine.inboxCount()
            async let recent = engine.fetchRecentAssets(limit: Self.minimalRecentLimit)
            let (f, i, topRecent) = try await (folderList, inbox, recent)
            guard gen == minimalRefreshGeneration, isMinimalCaptureMode else { return }
            isBatchUpdating = true
            folders = f
            inboxCount = i
            cachedRecentActivityAssets = topRecent
            allAssetsByID = Dictionary(uniqueKeysWithValues: topRecent.map { ($0.id, $0) })
            isBatchUpdating = false
            rebuildFolderDerivedCaches()
            rebuildAssetDerivedCaches()
        } catch {
            if gen == minimalRefreshGeneration {
                lastError = error.localizedDescription
            }
        }
    }

    public func applyDestination(_ destination: SidebarDestination, clearSearch: Bool = true) async {
        semanticSearchGeneration &+= 1
        semanticEnhancementDelayTask?.cancel()
        semanticEnhancementDelayTask = nil
        semanticSearchTask?.cancel()
        semanticSearchTask = nil
        semanticSearchReport = nil
        isRunningSemanticSearch = false

        let wasRecent = (filter.onlyRecentDays != nil)
        var nextFilter = filter
        if destination != .recent, wasRecent, let restoredSort = savedSortByBeforeRecent {
            nextFilter.sortBy = restoredSort
            savedSortByBeforeRecent = nil
        }
        nextFilter.folderID = nil
        nextFilter.includeSubfolders = false
        nextFilter.onlyInbox = false
        nextFilter.onlyUntagged = false
        nextFilter.onlyRecentDays = nil
        nextFilter.onlyTrashed = false
        nextFilter.includeTrashed = false
        nextFilter.tags.removeAll()
        if clearSearch {
            nextFilter.searchQuery = ""
        }
        if activeSmartFolderID != nil {
            activeSmartFolderID = nil
        }

        switch destination {
        case .allItems:
            break
        case .inbox:
            nextFilter.onlyInbox = true
        case .untagged:
            nextFilter.onlyUntagged = true
        case .recent:
            if !wasRecent {
                savedSortByBeforeRecent = filter.sortBy
            }
            nextFilter.onlyRecentDays = 14
            nextFilter.sortBy = .newest
        case .trash:
            nextFilter.onlyTrashed = true
            nextFilter.includeTrashed = true
        case .folder(let folderID):
            nextFilter.folderID = folderID
            nextFilter.includeSubfolders = true
        case .smartFolder(let smartFolderID):
            activeSmartFolderID = smartFolderID
        case .tag(let tagName):
            nextFilter.tags = [tagName]
            recordRecentlyTouchedTags([tagName])
            tagCounts = sortTagCounts(tagCounts)
        case .moodboardsHome, .moodboard, .pinterest:
            if filter != nextFilter {
                filter = nextFilter
            }
            assetsRequestGeneration &+= 1
            return
        }

        if filter != nextFilter {
            filter = nextFilter
        }
        if !selectedAssetIDs.isEmpty {
            selectedAssetIDs.removeAll()
        }
        await refreshAssets()
    }

    private static func canDeriveVisibleAssetsInMemory(for criteria: FilterCriteria) -> Bool {
        criteria.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && criteria.selectedColorHex == nil
    }

    private static func filterAssetsInMemory(
        _ all: [AssetRecord],
        matching criteria: FilterCriteria,
        folders: [FolderRecord]
    ) -> [AssetRecord] {
        let folderSubtreeSet: Set<UUID>? = {
            guard let folderID = criteria.folderID else { return nil }
            if !criteria.includeSubfolders { return [folderID] }
            var byParent: [UUID: [UUID]] = [:]
            for folder in folders {
                if let parentID = folder.parentID {
                    byParent[parentID, default: []].append(folder.id)
                }
            }
            var seen: Set<UUID> = [folderID]
            var stack: [UUID] = [folderID]
            while let current = stack.popLast() {
                for childID in byParent[current] ?? [] where seen.insert(childID).inserted {
                    stack.append(childID)
                }
            }
            return seen
        }()
        let recentCutoff: TimeInterval? = criteria.onlyRecentDays.map { days in
            Date().timeIntervalSince1970 - Double(max(0, days)) * 86_400
        }
        return all.filter { asset in
            if criteria.onlyTrashed {
                if !asset.isTrashed { return false }
            } else if !criteria.includeTrashed {
                if asset.isTrashed { return false }
            }
            if criteria.onlyInbox && (asset.folderID != nil || asset.isTrashed) {
                return false
            }
            if let allowedFolders = folderSubtreeSet {
                guard let fid = asset.folderID, allowedFolders.contains(fid) else { return false }
            }
            if let shape = criteria.shape, asset.aspectShape != shape {
                return false
            }
            if criteria.minRating > 0 && asset.rating < criteria.minRating {
                return false
            }
            if criteria.onlyPinnedOffline && !asset.pinnedOffline {
                return false
            }
            if let cutoff = recentCutoff, asset.createdAt.timeIntervalSince1970 < cutoff {
                return false
            }
            // Shared with SQL / smart folders so 视频 keeps video bookmarks after an in-memory refresh.
            if !criteria.kinds.isEmpty && !asset.matchesMediaKindFilter(criteria.kinds) {
                return false
            }
            if criteria.onlyUntagged && asset.tags.contains(where: { !$0.isEmpty }) {
                return false
            }
            if !criteria.tags.isEmpty {
                for tag in criteria.tags where !asset.tags.contains(tag) {
                    return false
                }
            }
            return true
        }
    }

    public func refreshAll() async {
        activeRefreshAllTask?.cancel()
        activeRefreshAssetsTask?.cancel()
        fullRefreshGeneration &+= 1
        let fullGen = fullRefreshGeneration
        assetsRequestGeneration &+= 1
        let assetsGen = assetsRequestGeneration
        let requestedFilter = filter
        let requestedSmartID = activeSmartFolderID
        let deriveInMemory = Self.canDeriveVisibleAssetsInMemory(for: requestedFilter)
        let engine = self.engine

        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            do {
                let visible: [AssetRecord]
                let all: [AssetRecord]
                let folderList: [FolderRecord]
                let smartList: [SmartFolderRecord]
                let tags: [TagCount]
                let inbox: Int

                if deriveInMemory {
                    async let fetchedAll = engine.fetchAssets(matching: FilterCriteria(includeTrashed: true, sortBy: requestedFilter.sortBy))
                    async let fetchedFolders = engine.fetchFolders()
                    async let fetchedSmartFolders = engine.fetchSmartFolders()
                    async let fetchedTags = engine.fetchTagCounts()
                    async let fetchedInbox = engine.inboxCount()

                    (all, folderList, smartList, tags, inbox) = try await (
                        fetchedAll, fetchedFolders, fetchedSmartFolders, fetchedTags, fetchedInbox
                    )
                    visible = Self.filterAssetsInMemory(all, matching: requestedFilter, folders: folderList)
                } else {
                    async let fetchedAssets = engine.fetchAssets(matching: requestedFilter)
                    async let fetchedAll = engine.fetchAssets(matching: FilterCriteria(includeTrashed: true))
                    async let fetchedFolders = engine.fetchFolders()
                    async let fetchedSmartFolders = engine.fetchSmartFolders()
                    async let fetchedTags = engine.fetchTagCounts()
                    async let fetchedInbox = engine.inboxCount()

                    (visible, all, folderList, smartList, tags, inbox) = try await (
                        fetchedAssets, fetchedAll, fetchedFolders, fetchedSmartFolders, fetchedTags, fetchedInbox
                    )
                }

                guard !Task.isCancelled, !self.isMinimalCaptureMode else { return }
                if fullGen == self.fullRefreshGeneration {
                    let prevAll = self.allAssetsByID
                    var nextAllByID: [UUID: AssetRecord] = Dictionary(minimumCapacity: all.count)
                    for item in all {
                        if let existing = prevAll[item.id], existing == item {
                            nextAllByID[item.id] = existing
                        } else {
                            nextAllByID[item.id] = item
                        }
                    }

                    let smartFoldersChanged = self.smartFolders != smartList
                    let allAssetsChanged = self.allAssetsByID != nextAllByID
                    let foldersChanged = self.folders != folderList
                    let sortedTags = self.sortTagCounts(tags)
                    let tagsChanged = self.tagCounts != sortedTags

                    self.isBatchUpdating = true
                    if smartFoldersChanged { self.smartFolders = smartList }
                    if allAssetsChanged { self.allAssetsByID = nextAllByID }
                    if foldersChanged { self.folders = folderList }
                    if tagsChanged { self.tagCounts = sortedTags }
                    if self.inboxCount != inbox { self.inboxCount = inbox }
                    self.isBatchUpdating = false

                    let hadDirtyAssets = allAssetsChanged || self.assetDerivedCachesDirty
                    if foldersChanged || !self.hasBuiltFolderDerivedCaches {
                        self.rebuildFolderDerivedCaches()
                    }
                    if hadDirtyAssets {
                        self.rebuildAssetDerivedCaches()
                    } else {
                        if foldersChanged {
                            self.rebuildFolderAssetRollupCaches()
                        }
                        if smartFoldersChanged {
                            self.rebuildSmartFolderCountCaches()
                        }
                    }
                    if tagsChanged || self.sidebarTagCachesDirty {
                        self.rebuildSidebarTagCaches()
                    }
                    if allAssetsChanged || self.recentActivityCacheDirty {
                        self.rebuildRecentActivityCache()
                    }
                    if hadDirtyAssets {
                        self.invalidateInspectorContext()
                    }
                }
                if assetsGen == self.assetsRequestGeneration,
                   self.filter == requestedFilter,
                   self.activeSmartFolderID == requestedSmartID {
                    let filtered = self.applyActiveSmartFolderIfNeeded(visible)
                    let folded = self.foldVersionStacks(
                        filtered,
                        onlyTrashed: requestedFilter.onlyTrashed,
                        criteria: requestedFilter
                    )
                    let canonical = self.canonicalizeAssetsAgainstCache(folded)
                    let ordered = self.applyCustomOrderIfNeeded(canonical, sortBy: requestedFilter.sortBy)
                    self.assets = ordered
                    let trimmedQuery = requestedFilter.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedQuery.isEmpty {
                        self.scheduleUnifiedSemanticEnhancement(
                            query: trimmedQuery,
                            requestedFilter: requestedFilter,
                            requestedSmartID: requestedSmartID,
                            assetsGen: assetsGen,
                            literalAssets: ordered,
                            delayMilliseconds: 250
                        )
                    }
                }
            } catch {
                if !(error is CancellationError) && fullGen == self.fullRefreshGeneration {
                    self.lastError = error.localizedDescription
                    libraryStoreLogger.error("refreshAll failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        activeRefreshAllTask = task
        await task.value
    }

    public func refreshAssets(semanticEnhancementDelayMs: Int? = 300) async {
        activeRefreshAssetsTask?.cancel()
        semanticEnhancementDelayTask?.cancel()
        semanticEnhancementDelayTask = nil
        semanticSearchTask?.cancel()
        semanticSearchTask = nil
        semanticSearchGeneration &+= 1
        isRunningSemanticSearch = false
        semanticSearchReport = nil

        assetsRequestGeneration &+= 1
        let gen = assetsRequestGeneration
        let requestedFilter = filter
        let requestedSmartID = activeSmartFolderID
        let engine = self.engine

        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            do {
                let fetched = try await engine.fetchAssets(matching: requestedFilter)
                guard !Task.isCancelled,
                      gen == self.assetsRequestGeneration,
                      !self.isMinimalCaptureMode,
                      self.filter == requestedFilter,
                      self.activeSmartFolderID == requestedSmartID else {
                    return
                }
                let filtered = self.applyActiveSmartFolderIfNeeded(fetched)
                var nextByID = self.allAssetsByID
                var changedAny = false
                for asset in filtered {
                    if let existing = nextByID[asset.id], existing == asset {
                        continue
                    } else {
                        nextByID[asset.id] = asset
                        changedAny = true
                    }
                }
                if changedAny {
                    self.allAssetsByID = nextByID
                }
                let folded = self.foldVersionStacks(
                    filtered,
                    onlyTrashed: requestedFilter.onlyTrashed,
                    criteria: requestedFilter
                )
                let canonical = self.canonicalizeAssetsAgainstCache(folded)
                let ordered = self.applyCustomOrderIfNeeded(canonical, sortBy: requestedFilter.sortBy)
                self.assets = ordered

                let trimmedQuery = requestedFilter.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedQuery.isEmpty, let delayMs = semanticEnhancementDelayMs {
                    self.scheduleUnifiedSemanticEnhancement(
                        query: trimmedQuery,
                        requestedFilter: requestedFilter,
                        requestedSmartID: requestedSmartID,
                        assetsGen: gen,
                        literalAssets: ordered,
                        delayMilliseconds: delayMs
                    )
                }
            } catch {
                if !(error is CancellationError) && gen == self.assetsRequestGeneration {
                    self.lastError = error.localizedDescription
                }
            }
        }
        activeRefreshAssetsTask = task
        await task.value
    }

    private func canonicalizeAssetsAgainstCache(_ list: [AssetRecord]) -> [AssetRecord] {
        list.map { item in
            if let existing = allAssetsByID[item.id], existing == item {
                return existing
            }
            return item
        }
    }

    // MARK: - Gallery Sort & Custom Drag-to-Reorder

    public struct CustomReorderOutcome: Sendable, Equatable {
        public let changed: Bool
        public let previousSortBy: CharkleCore.SortOrder
        public let previousCustomOrder: [UUID]
    }

    private func applyCustomOrderIfNeeded(_ list: [AssetRecord], sortBy: CharkleCore.SortOrder) -> [AssetRecord] {
        guard sortBy == .custom, !customAssetOrder.isEmpty else { return list }
        return CustomAssetOrderEngine.applyCustomOrder(list, customOrder: customAssetOrder)
    }

    private func persistCustomAssetOrder(_ order: [UUID]) {
        let normalized = CustomAssetOrderEngine.normalize(order)
        if normalized.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.customAssetOrderDefaultsKey)
        } else {
            UserDefaults.standard.set(normalized.map(\.uuidString), forKey: Self.customAssetOrderDefaultsKey)
        }
    }

    func placeSubjectCutoutsAfterSources(_ outputs: [SubjectCutoutOutput]) {
        guard !isMinimalCaptureMode, filter.sortBy == .custom else { return }
        let baseline = CustomAssetOrderEngine.buildFullBaselineOrder(
            visibleAssets: assets,
            allNonTrashedAssets: allAssetsByID.values.filter { !$0.isTrashed },
            previousSortBy: .custom,
            previousCustomOrder: customAssetOrder
        )
        var creationsBySource: [UUID: [UUID]] = [:]
        for output in outputs {
            guard let created = output.createdAsset else { continue }
            creationsBySource[primaryVersionAssetID(for: output.sourceAssetID), default: []].append(created.id)
        }
        customAssetOrder = baseline.flatMap { [$0] + (creationsBySource[$0] ?? []) }
        persistCustomAssetOrder(customAssetOrder)
    }

    private func persistSortOrder(_ sortBy: CharkleCore.SortOrder) {
        if sortBy == .newest {
            UserDefaults.standard.removeObject(forKey: Self.gallerySortOrderDefaultsKey)
        } else {
            UserDefaults.standard.set(sortBy.rawValue, forKey: Self.gallerySortOrderDefaultsKey)
        }
    }

    public func setSortOrder(_ order: CharkleCore.SortOrder) async {
        savedSortByBeforeRecent = nil
        filter.sortBy = order
        persistSortOrder(order)
        await refreshAssets()
    }

    /// Reorders one or more dragged gallery cards before or after `targetAssetID`,
    /// preserving non-visible library ordering, persisting to UserDefaults, and switching to `.custom`.
    @discardableResult
    public func reorderCustomAssets(
        draggedIDs: [UUID],
        targetAssetID: UUID,
        zone: AssetReorderZone
    ) -> CustomReorderOutcome {
        let previousSortBy = filter.sortBy
        let previousCustomOrder = customAssetOrder
        let visibleAssets = assets
        guard visibleAssets.count >= 2, !draggedIDs.isEmpty else {
            return CustomReorderOutcome(
                changed: false,
                previousSortBy: previousSortBy,
                previousCustomOrder: previousCustomOrder
            )
        }

        let nonTrashedAll = Array(allAssetsByID.values.filter { !$0.isTrashed })
        let fullBaselineIDs = CustomAssetOrderEngine.buildFullBaselineOrder(
            visibleAssets: visibleAssets,
            allNonTrashedAssets: nonTrashedAll,
            previousSortBy: previousSortBy,
            previousCustomOrder: previousCustomOrder
        )

        let result = CustomAssetOrderEngine.computeReorderedIDs(
            currentOrderedIDs: fullBaselineIDs,
            draggedIDs: draggedIDs,
            targetAssetID: targetAssetID,
            zone: zone
        )
        guard result.changed else {
            return CustomReorderOutcome(
                changed: false,
                previousSortBy: previousSortBy,
                previousCustomOrder: previousCustomOrder
            )
        }

        let nextVisible = CustomAssetOrderEngine.applyCustomOrder(visibleAssets, customOrder: result.order)
        customAssetOrder = result.order
        persistCustomAssetOrder(result.order)
        savedSortByBeforeRecent = nil
        if filter.sortBy != .custom {
            filter.sortBy = .custom
        }
        persistSortOrder(.custom)
        assets = nextVisible

        return CustomReorderOutcome(
            changed: true,
            previousSortBy: previousSortBy,
            previousCustomOrder: previousCustomOrder
        )
    }

    public func restoreCustomSortState(order: [UUID], sortBy: CharkleCore.SortOrder) async {
        let normalized = CustomAssetOrderEngine.normalize(order)
        customAssetOrder = normalized
        persistCustomAssetOrder(normalized)
        savedSortByBeforeRecent = nil
        filter.sortBy = sortBy
        persistSortOrder(sortBy)
        await refreshAssets()
    }

    private func applyActiveSmartFolderIfNeeded(_ list: [AssetRecord]) -> [AssetRecord] {
        guard let smartID = activeSmartFolderID,
              let smart = smartFolders.first(where: { $0.id == smartID }) else {
            return list
        }
        return list.filter { smart.rule.matches($0) }
    }

    public func matchingCount(for smartFolder: SmartFolderRecord) -> Int {
        if let cachedRule = cachedSmartFolderRulesByID[smartFolder.id], cachedRule == smartFolder.rule {
            return cachedSmartFolderCounts[smartFolder.id] ?? 0
        }
        return matchingCount(for: smartFolder.rule)
    }

    public func matchingCount(for rule: SmartFolderRule) -> Int {
        allAssetsByID.values.reduce(into: 0) { count, asset in
            if rule.matches(asset) { count += 1 }
        }
    }

    /// Top 10 tags strictly by asset count for Sidebar quick access (O(1) cached read).
    public var topTenSidebarTags: [TagCount] {
        cachedTopTenSidebarTags
    }

    /// Up to 5 recently & frequently used tags for Sidebar quick access (O(1) cached read).
    public var recentFrequentSidebarTags: [TagCount] {
        cachedRecentFrequentSidebarTags
    }

    @inline(__always)
    private static func compareUUIDLessThan(_ lhs: UUID, _ rhs: UUID) -> Bool {
        let a = lhs.uuid
        let b = rhs.uuid
        if a.0 != b.0 { return a.0 < b.0 }
        if a.1 != b.1 { return a.1 < b.1 }
        if a.2 != b.2 { return a.2 < b.2 }
        if a.3 != b.3 { return a.3 < b.3 }
        if a.4 != b.4 { return a.4 < b.4 }
        if a.5 != b.5 { return a.5 < b.5 }
        if a.6 != b.6 { return a.6 < b.6 }
        if a.7 != b.7 { return a.7 < b.7 }
        if a.8 != b.8 { return a.8 < b.8 }
        if a.9 != b.9 { return a.9 < b.9 }
        if a.10 != b.10 { return a.10 < b.10 }
        if a.11 != b.11 { return a.11 < b.11 }
        if a.12 != b.12 { return a.12 < b.12 }
        if a.13 != b.13 { return a.13 < b.13 }
        if a.14 != b.14 { return a.14 < b.14 }
        return a.15 < b.15
    }

    /// O(1) index lookup into the currently displayed `assets` slice.
    public func visibleAssetIndex(for id: UUID) -> Int? {
        if let idx = visibleAssetIndexByID[id], idx < assets.count, assets[idx].id == id {
            return idx
        }
        return nil
    }

    private func stageAllAssetsForUpcomingRefresh(_ mutate: () -> Void) {
        suppressDerivedAssetRebuild = true
        mutate()
        suppressDerivedAssetRebuild = false
        assetDerivedCachesDirty = true
        recentActivityCacheDirty = true
    }

    private func canSkipDerivedRebuildForInPlaceUpdate(_ updated: AssetRecord, previous: AssetRecord?) -> Bool {
        smartFolders.isEmpty
            && previous?.folderID == updated.folderID
            && previous?.isTrashed == updated.isTrashed
            && previous?.tags == updated.tags
            && previous?.pinnedOffline == updated.pinnedOffline
            && previous?.richMetadata?.versionStack == updated.richMetadata?.versionStack
    }

    private func syncVisibleAndRecentInPlace(_ updated: AssetRecord, previous: AssetRecord?) {
        if let idx = visibleAssetIndexByID[updated.id], idx < assets.count, assets[idx].id == updated.id {
            isUpdatingAssetsInPlace = true
            assets[idx] = updated
            isUpdatingAssetsInPlace = false
        }
        if !cachedRecentActivityAssets.isEmpty,
           previous?.isTrashed == updated.isTrashed,
           previous?.recentActivityDate == updated.recentActivityDate,
           previous?.richMetadata?.versionStack == updated.richMetadata?.versionStack {
            if let recentIdx = cachedRecentActivityAssets.firstIndex(where: { $0.id == updated.id }) {
                var nextRecent = cachedRecentActivityAssets
                nextRecent[recentIdx] = updated
                cachedRecentActivityAssets = nextRecent
            }
        } else {
            rebuildRecentActivityCache()
        }
    }

    private func replaceSingleAssetInPlace(
        _ updated: AssetRecord,
        preserveDerivedCachesIfUnchanged: Bool
    ) {
        let previous = allAssetsByID[updated.id]
        let canSkipDerived = preserveDerivedCachesIfUnchanged
            && canSkipDerivedRebuildForInPlaceUpdate(updated, previous: previous)
        if canSkipDerived { suppressDerivedAssetRebuild = true }
        allAssetsByID[updated.id] = updated
        if canSkipDerived { suppressDerivedAssetRebuild = false }
        syncVisibleAndRecentInPlace(updated, previous: previous)
    }

    /// Rebuilds the cached recent-activity list (called on data mutations, never inside SwiftUI view body).
    private func rebuildRecentActivityCache() {
        let sortedActive = allAssetsByID.values
            .filter { !$0.isTrashed }
            .sorted { lhs, rhs in
                let ld = lhs.recentActivityDate
                let rd = rhs.recentActivityDate
                if ld != rd { return ld > rd }
                return Self.compareUUIDLessThan(lhs.id, rhs.id)
            }
        cachedRecentActivityAssets = foldVersionStacks(sortedActive, onlyTrashed: false)
        recentActivityCacheDirty = false
    }

    /// Recent assets ranked by most recent save or open activity (for the Notch Shelf filmstrip & waterfall),
    /// collapsing Version Stacks onto their Primary Version representative.
    public func recentActivityAssets(limit: Int? = nil) -> [AssetRecord] {
        let source = cachedRecentActivityAssets.isEmpty && !allAssetsByID.isEmpty
            ? foldVersionStacks(
                allAssetsByID.values.filter { !$0.isTrashed }.sorted {
                    let ld = $0.recentActivityDate
                    let rd = $1.recentActivityDate
                    if ld != rd { return ld > rd }
                    return Self.compareUUIDLessThan($0.id, $1.id)
                },
                onlyTrashed: false
            )
            : cachedRecentActivityAssets
        if let limit {
            return Array(source.prefix(max(0, limit)))
        }
        return source
    }

    public func markAssetOpened(_ id: UUID) {
        let now = Date()
        var openedAsset: AssetRecord?
        if var existing = allAssetsByID[id] {
            existing.lastOpenedAt = now
            openedAsset = existing
            suppressDerivedAssetRebuild = true
            allAssetsByID[id] = existing
            suppressDerivedAssetRebuild = false
        }
        if let idx = visibleAssetIndexByID[id], idx < assets.count, assets[idx].id == id {
            isUpdatingAssetsInPlace = true
            suppressAssetsRevisionIncrement = true
            assets[idx].lastOpenedAt = now
            suppressAssetsRevisionIncrement = false
            isUpdatingAssetsInPlace = false
            if openedAsset == nil {
                openedAsset = assets[idx]
            }
        }
        if let existing = openedAsset, !existing.isTrashed {
            var nextRecent = cachedRecentActivityAssets
            if let existingIdx = nextRecent.firstIndex(where: { $0.id == id }) {
                nextRecent.remove(at: existingIdx)
            }
            nextRecent.insert(existing, at: 0)
            cachedRecentActivityAssets = nextRecent
        }
        Task {
            await engine.markAssetOpened(id: id)
        }
    }

    @discardableResult
    public func refreshRichAsset(_ id: UUID) async -> AssetRecord? {
        do {
            let updated = try await engine.refreshRichAsset(id: id)
            publishUpdatedAssetThumbnail(updated)
            return updated
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    private func publishUpdatedAssetThumbnail(_ updated: AssetRecord) {
        thumbnailLoader.invalidate(assetID: updated.id)
        replaceSingleAssetInPlace(updated, preserveDerivedCachesIfUnchanged: true)
    }

    @discardableResult
    public func updateAssetCoverImage(assetID: UUID, imageData: Data) async -> AssetRecord? {
        do {
            let updated = try await engine.updateAssetCoverImage(id: assetID, imageData: imageData)
            // Invalidate targeted thumbnail caches BEFORE publishing the updated AssetRecord so Masonry,
            // Filmstrip, Ring, Inspector, and Quick Look never decode or retain stale cover images.
            thumbnailLoader.invalidate(assetID: updated.id)
            let previous = allAssetsByID[updated.id]
            let canSkipDerived = canSkipDerivedRebuildForInPlaceUpdate(updated, previous: previous)
            if canSkipDerived { suppressDerivedAssetRebuild = true }
            allAssetsByID[updated.id] = updated
            if canSkipDerived { suppressDerivedAssetRebuild = false }
            syncVisibleAndRecentInPlace(updated, previous: previous)
            return updated
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    /// Extracts a single photo, video, or GIF from a saved social post (X / Threads / Bluesky)
    /// into a standalone media asset while preserving full originating post author, text, and link.
    @discardableResult
    public func extractMediaFromSocialPost(
        postAsset: AssetRecord,
        attachment: SocialMediaAttachment,
        index: Int
    ) async -> AssetRecord? {
        guard let post = postAsset.richMetadata?.socialPost else { return nil }
        do {
            let tempDir = FileManager.default.temporaryDirectory
                .appending(path: "charkle-social-extract-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let kindTag: String = switch attachment.kind {
            case .photo: "img"
            case .video: "video"
            case .gif: "gif"
            }
            let baseName = "\(post.platform.displayName)-\(post.authorHandle)-\(kindTag)\(index + 1)"

            let created: [AssetRecord]
            if post.isZeroDownloadVideoBookmark {
                let videoFile = try await VideoPlatformResolver.downloadVideo(
                    for: post,
                    to: tempDir,
                    baseName: post.articleTitle ?? baseName
                )
                let bound = try await engine.attachVideoFileToBookmark(
                    assetID: postAsset.id,
                    fileURL: videoFile,
                    storagePolicy: .temporaryCache
                )
                allAssetsByID[bound.id] = bound
                await refreshAll()
                return bound
            } else if attachment.kind == .video || attachment.kind == .gif {
                guard let mediaURL = URL(string: attachment.url) else { return nil }
                var localVideoFile: URL?
                if index == 0,
                   let cached = try? await engine.originalURL(for: postAsset.id),
                   ["mp4", "mov", "m4v", "webm"].contains(cached.pathExtension.lowercased()) {
                    let copied = tempDir.appending(path: "\(baseName).\(cached.pathExtension.lowercased())")
                    try? FileManager.default.copyItem(at: cached, to: copied)
                    if FileManager.default.fileExists(atPath: copied.path) {
                        localVideoFile = copied
                    }
                }
                if localVideoFile == nil {
                    let xKind: XPostMedia.Kind = attachment.kind == .gif ? .gif : .video
                    let mediaItem = XPostMedia(
                        kind: xKind,
                        url: mediaURL,
                        thumbnailURL: attachment.thumbnailURL.flatMap(URL.init(string:))
                    )
                    localVideoFile = await XPostResolver.downloadMedia(mediaItem, to: tempDir, baseName: baseName)
                }
                guard let videoFile = localVideoFile else {
                    lastError = "无法下载该推文视频，请检查网络或点击原链接观看。"
                    return nil
                }
                created = try await engine.ingest(
                    [.fileURL(videoFile)],
                    targetFolderID: postAsset.folderID,
                    targetBoardID: nil
                )
            } else {
                guard let mediaURL = URL(string: attachment.url) else { return nil }
                let mediaItem = XPostMedia(kind: .photo, url: mediaURL)
                guard let localFile = await XPostResolver.downloadMedia(mediaItem, to: tempDir, baseName: baseName),
                      let imageData = try? Data(contentsOf: localFile) else {
                    lastError = "无法下载该推文图片，请检查网络或点击原链接查看。"
                    return nil
                }
                created = try await engine.ingest(
                    [.imageData(imageData, suggestedName: localFile.lastPathComponent, sourceURL: post.originalURL)],
                    targetFolderID: postAsset.folderID,
                    targetBoardID: nil
                )
            }

            guard let standalone = created.first else { return nil }

            let authorAttribution: String = {
                if let handleLine = post.displayHandleLine {
                    return "\(post.displayAuthorName) (\(handleLine))"
                }
                return post.displayAuthorName
            }()
            var noteParts: [String] = [
                "来源\(post.platform.postNoun)：\(authorAttribution)（\(post.platform.displayName)）"
            ]
            if let summary = post.videoSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                noteParts.append("视频摘要：\n\(summary)")
            }
            if !post.videoOutline.isEmpty {
                noteParts.append("章节要点：\n" + post.videoOutline.joined(separator: "\n"))
            }
            let bodyTrimmed = post.bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !bodyTrimmed.isEmpty {
                noteParts.append(bodyTrimmed)
            }
            noteParts.append("原链接：\(post.originalURL)")
            let attributionNotes = noteParts.joined(separator: "\n\n")

            let extractedTitle: String = {
                if post.isZeroDownloadVideoBookmark,
                   let article = post.articleTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !article.isEmpty {
                    return article
                }
                let titleAuthor = (post.platform.isVerticalFeedPlatform || post.platform.isVideoPlatform)
                    ? post.displayAuthorName
                    : "@\(post.authorHandle)"
                return "\(titleAuthor) \(attachment.kind.localizedLabel) #\(index + 1)"
            }()
            var extractedTags = [post.platform.displayName]
            if post.platform == .douyin {
                extractedTags.append(DouyinURLParser.classificationTag(hasVideo: post.hasVideo))
            }
            let patched = try await engine.updateAssets(
                AssetBatchPatch(
                    assetIDs: [standalone.id],
                    title: extractedTitle,
                    notes: attributionNotes,
                    sourceURL: post.originalURL,
                    addTags: extractedTags
                )
            )
            let finalAsset = patched.first ?? standalone
            allAssetsByID[finalAsset.id] = finalAsset
            await refreshAll()
            return finalAsset
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    /// Extracts all photo & video attachments from a social post into standalone assets with tweet provenance.
    @discardableResult
    public func extractAllMediaFromSocialPost(postAsset: AssetRecord) async -> [AssetRecord] {
        guard let post = postAsset.richMetadata?.socialPost else { return [] }
        let items: [SocialMediaAttachment] = {
            let existing = post.effectiveAttachments
            if !existing.isEmpty { return existing }
            if post.isZeroDownloadVideoBookmark {
                return [SocialMediaAttachment(kind: .video, url: post.videoURL ?? post.originalURL, thumbnailURL: post.mediaThumbnailURLs.first)]
            }
            return []
        }()
        guard !items.isEmpty else { return [] }
        var extracted: [AssetRecord] = []
        for (idx, attachment) in items.enumerated() {
            if let asset = await extractMediaFromSocialPost(postAsset: postAsset, attachment: attachment, index: idx) {
                extracted.append(asset)
            }
        }
        return extracted
    }

    /// Extracts a single embedded attachment from a saved webpage bookmark (`WebPageRichMetadata`) into a standalone asset.
    @discardableResult
    public func extractMediaFromWebPageAsset(
        webAsset: AssetRecord,
        attachment: SocialMediaAttachment,
        index: Int
    ) async -> AssetRecord? {
        guard let web = webAsset.richMetadata?.webPage else { return nil }
        do {
            let tempDir = FileManager.default.temporaryDirectory
                .appending(path: "charkle-web-extract-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let pageURL = web.canonicalURL.isEmpty ? (webAsset.sourceURL ?? "") : web.canonicalURL
            let baseName = webAsset.title.isEmpty ? "WebMedia-\(index + 1)" : "\(webAsset.title)-\(index + 1)"
            let created: [AssetRecord]

            if attachment.kind == .video || attachment.kind == .gif {
                let videoFile = try await VideoPlatformResolver.downloadGenericWebVideo(
                    pageURL: pageURL,
                    directStreamURL: URL(string: attachment.url),
                    to: tempDir,
                    baseName: baseName
                )
                if webAsset.mediaKind == .webBookmark && attachment.kind == .video {
                    let bound = try await engine.attachVideoFileToBookmark(
                        assetID: webAsset.id,
                        fileURL: videoFile,
                        storagePolicy: .temporaryCache
                    )
                    allAssetsByID[bound.id] = bound
                    if let idx = assets.firstIndex(where: { $0.id == bound.id }) {
                        assets[idx] = bound
                    }
                    thumbnailLoader.invalidate(assetIDs: [bound.id])
                    await refreshAll()
                    return bound
                }
                created = try await engine.ingest(
                    [.fileURL(videoFile)],
                    targetFolderID: webAsset.folderID,
                    targetBoardID: nil
                )
            } else {
                guard let mediaURL = URL(string: attachment.url) else { return nil }
                let mediaItem = XPostMedia(kind: .photo, url: mediaURL)
                guard let localFile = await XPostResolver.downloadMedia(
                    mediaItem,
                    to: tempDir,
                    baseName: baseName,
                    referer: URL(string: pageURL)
                ),
                let imageData = try? Data(contentsOf: localFile) else {
                    lastError = "无法下载该网页图片，请检查网络或打开原网页查看。"
                    return nil
                }
                created = try await engine.ingest(
                    [.imageData(imageData, suggestedName: localFile.lastPathComponent, sourceURL: pageURL)],
                    targetFolderID: webAsset.folderID,
                    targetBoardID: nil
                )
            }

            guard let standalone = created.first else { return nil }
            var notesParts: [String] = []
            if let site = web.siteName, !site.isEmpty {
                notesParts.append("来源网页：\(site)")
            }
            if let summary = web.summary, !summary.isEmpty {
                notesParts.append(summary)
            }
            if !pageURL.isEmpty {
                notesParts.append("原链接：\(pageURL)")
            }
            let title = attachment.kind == .video
                ? webAsset.title
                : "\(webAsset.title) \(attachment.kind.localizedLabel) #\(index + 1)"
            let tags = web.siteName.map { [$0] } ?? []
            let patched = try await engine.updateAssets(
                AssetBatchPatch(
                    assetIDs: [standalone.id],
                    title: title,
                    notes: notesParts.joined(separator: "\n\n"),
                    sourceURL: pageURL.isEmpty ? nil : pageURL,
                    addTags: tags
                )
            )
            let finalAsset = patched.first ?? standalone
            allAssetsByID[finalAsset.id] = finalAsset
            await refreshAll()
            return finalAsset
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    /// Extracts all attachments from any saved social post, YouTube/Bilibili video, or rich webpage bookmark.
    @discardableResult
    public func extractAllMediaFromLinkAsset(_ asset: AssetRecord) async -> [AssetRecord] {
        if asset.richMetadata?.socialPost != nil {
            return await extractAllMediaFromSocialPost(postAsset: asset)
        }
        guard let web = asset.richMetadata?.webPage, !web.attachments.isEmpty else { return [] }
        // For generic webpages, prioritize videos if present; otherwise extract up to 8 hero images
        let targets: [SocialMediaAttachment] = {
            let vids = web.attachments.filter { $0.kind == .video || $0.kind == .gif }
            return !vids.isEmpty ? vids : Array(web.attachments.prefix(8))
        }()
        var extracted: [AssetRecord] = []
        for (idx, att) in targets.enumerated() {
            if let item = await extractMediaFromWebPageAsset(webAsset: asset, attachment: att, index: idx) {
                extracted.append(item)
            }
        }
        return extracted
    }

    /// Batch extracts media from multiple selected links (YouTube, Bilibili, X, Xiaohongshu, Threads, Bluesky, Pixiv, Instagram, or rich webpages).
    @discardableResult
    public func extractMediaFromSelectedLinks(_ targetAssets: [AssetRecord]) async -> (extractedCount: Int, processedLinkCount: Int) {
        let candidates = targetAssets.filter(\.hasExtractableLinkMedia)
        guard !candidates.isEmpty else { return (0, 0) }
        var totalExtracted = 0
        var processed = 0
        for asset in candidates {
            let items = await extractAllMediaFromLinkAsset(asset)
            if !items.isEmpty {
                totalExtracted += items.count
                processed += 1
            }
        }
        return (totalExtracted, processed)
    }

    /// Extracts a single embedded image from a saved social post into a standalone image asset,
    /// preserving full originating post attribution (author, handle, post excerpt, and original post URL).
    @discardableResult
    public func extractImageFromSocialPost(
        postAsset: AssetRecord,
        mediaURLString: String,
        index: Int
    ) async -> AssetRecord? {
        let attachment = SocialMediaAttachment(kind: .photo, url: mediaURLString, thumbnailURL: mediaURLString)
        return await extractMediaFromSocialPost(postAsset: postAsset, attachment: attachment, index: index)
    }

    public func refreshSidebarMetadata() async {
        do {
            async let fetchedFolders = engine.fetchFolders()
            async let fetchedSmartFolders = engine.fetchSmartFolders()
            async let fetchedTags = engine.fetchTagCounts()
            async let fetchedInbox = engine.inboxCount()
            let (folderList, smartList, tags, inbox) = try await (fetchedFolders, fetchedSmartFolders, fetchedTags, fetchedInbox)
            let sortedTags = sortTagCounts(tags)
            let foldersChanged = folders != folderList
            let smartFoldersChanged = smartFolders != smartList
            let tagsChanged = tagCounts != sortedTags
            isBatchUpdating = true
            if foldersChanged { folders = folderList }
            if smartFoldersChanged { smartFolders = smartList }
            if tagsChanged { tagCounts = sortedTags }
            if inboxCount != inbox { inboxCount = inbox }
            isBatchUpdating = false
            if foldersChanged || !hasBuiltFolderDerivedCaches {
                rebuildFolderDerivedCaches()
                rebuildFolderAssetRollupCaches()
            }
            if smartFoldersChanged {
                rebuildSmartFolderCountCaches()
            }
            if tagsChanged || sidebarTagCachesDirty {
                rebuildSidebarTagCaches()
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Smart Folders CRUD

    public func saveSmartFolder(_ folder: SmartFolderRecord) async {
        do {
            smartFolders = try await engine.saveSmartFolder(folder)
            if activeSmartFolderID == folder.id {
                await refreshAssets()
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func deleteSmartFolder(id: UUID) async {
        do {
            smartFolders = try await engine.deleteSmartFolder(id: id)
            if activeSmartFolderID == id {
                activeSmartFolderID = nil
                await refreshAssets()
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func moveFolder(id: UUID, newParentID: UUID?, insertAtIndex: Int? = nil) async -> Bool {
        do {
            folders = try await engine.moveFolder(id: id, newParentID: newParentID, insertAtIndex: insertAtIndex)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    public func updateFolderAppearance(id: UUID, colorHex: String?, customSymbol: String?) async {
        do {
            _ = try await engine.updateFolderAppearance(id: id, colorHex: colorHex, customSymbol: customSymbol)
            await refreshSidebarMetadata()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func isFolderSubtreePinnedOffline(_ folderID: UUID) -> Bool {
        cachedSubtreePinnedOffline[folderID] ?? false
    }

    @discardableResult
    public func setFoldersPinnedOffline(_ folderIDs: [UUID], pinned: Bool) async -> Int {
        var subtreeSet = Set<UUID>()
        for fid in folderIDs {
            subtreeSet.formUnion(descendantFolderIDsPostOrder(rootID: fid))
        }
        let targetAssetIDs = allAssetsByID.values
            .filter { !$0.isTrashed && $0.folderID.map { subtreeSet.contains($0) } == true }
            .map(\.id)
        guard !targetAssetIDs.isEmpty else { return 0 }
        let ok = await applyPatch(AssetBatchPatch(assetIDs: targetAssetIDs, pinnedOffline: pinned))
        return ok ? targetAssetIDs.count : 0
    }

    // MARK: - Folder CRUD

    @discardableResult
    public func createFolder(name: String, parentID: UUID? = nil) async -> FolderRecord? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let folder = try await engine.createFolder(name: trimmed, parentID: parentID)
            await refreshSidebarMetadata()
            return folder
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    public func renameFolder(id: UUID, newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            _ = try await engine.renameFolder(id: id, newName: trimmed)
            await refreshSidebarMetadata()
        } catch {
            lastError = error.localizedDescription
        }
    }

    @discardableResult
    public func deleteFolder(id: UUID, trashContents: Bool = false) async -> Int {
        do {
            if !trashContents {
                try await engine.deleteFolder(id: id)
                await refreshAll()
                return 0
            }

            // Collect this folder and all descendant subfolders (children before parents)
            let subtreeIDs = descendantFolderIDsPostOrder(rootID: id)
            let subtreeSet = Set(subtreeIDs)
            let assetIDsToTrash = allAssetsByID.values
                .filter { !$0.isTrashed && $0.folderID.map { subtreeSet.contains($0) } == true }
                .map(\.id)

            if !assetIDsToTrash.isEmpty {
                _ = try await engine.updateAssets(AssetBatchPatch(
                    assetIDs: assetIDsToTrash,
                    folderAssignment: .inbox,
                    isTrashed: true
                ))
                selectedAssetIDs.subtract(assetIDsToTrash)
            }
            for folderID in subtreeIDs {
                try await engine.deleteFolder(id: folderID)
            }
            await refreshAll()
            return assetIDsToTrash.count
        } catch {
            lastError = error.localizedDescription
            return 0
        }
    }

    public func subtreeAssetCount(for folderID: UUID) -> Int {
        cachedSubtreeAssetCounts[folderID] ?? 0
    }

    /// `true` when `folderID` is one of `rootIDs` or nested anywhere beneath them. Used to navigate
    /// away from a folder *before* it is deleted so the gallery never flashes an empty intermediate frame.
    public func folder(_ folderID: UUID, isWithinAnyOf rootIDs: [UUID]) -> Bool {
        rootIDs.contains { descendantFolderIDsPostOrder(rootID: $0).contains(folderID) }
    }

    private func descendantFolderIDsPostOrder(rootID: UUID) -> [UUID] {
        if let cached = cachedDescendantFolderIDsPostOrder[rootID] {
            return cached
        }
        return [rootID]
    }

    // MARK: - Finder Reveal, Copy, Cut & Paste Move

    /// Resolves the best local file URL to reveal in Finder: for linked originals, prefers the source file in
    /// its own original folder; otherwise prefers the human-readable file in the configured local library folder,
    /// falling back to the cached original file.
    public func resolveFinderFileURL(for assetID: UUID) async -> URL? {
        let syncCfg = await engine.syncConfig()
        if let asset = allAssetsByID[assetID] {
            if asset.isLinkedOriginal,
               let linkedURL = engine.cachedOriginalURL(for: asset),
               let existingLinked = await Self.firstExistingFinderFile([linkedURL]) {
                return existingLinked
            }
            let candidates = finderFileCandidates(for: asset, syncCfg: syncCfg)
            if let url = await Self.firstExistingFinderFile(candidates) { return url }
        }
        return await resolveOriginalURL(for: assetID)
    }

    private func finderFileCandidates(for asset: AssetRecord, syncCfg: DriveSyncConfig) -> [URL] {
        let root: URL
        var candidates: [URL] = []
        switch syncCfg.mode {
        case .iCloudDrive:
            let custom = syncCfg.iCloudCustomFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !custom.isEmpty {
                root = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
            } else if let cloudDocs = ICloudDriveTransport.macOSCloudDocsURL() {
                let folder = syncCfg.iCloudFolderName
                root = cloudDocs.appending(
                    path: folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Charkle" : folder,
                    directoryHint: .isDirectory
                )
            } else {
                return []
            }
        case .localOnly:
            let rawRoot = syncCfg.localLibraryPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawRoot.isEmpty else { return [] }
            root = URL(fileURLWithPath: (rawRoot as NSString).expandingTildeInPath, isDirectory: true)
        case .gdirectMount, .directAPIWithGDirect:
            let mountPath = (syncCfg.mountPath as NSString).expandingTildeInPath
            guard GDirectIntegration.isMountActive(at: mountPath) else { return [] }
            let mount = URL(fileURLWithPath: mountPath, isDirectory: true)
            if let driveID = asset.driveFileID, driveID.hasPrefix("mounted-path:") {
                candidates.append(mount.appending(path: String(driveID.dropFirst("mounted-path:".count))))
            }
            let segments = syncCfg.rootFolderName.split(separator: "/")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
            root = (segments.isEmpty ? ["Charkle"] : segments).reduce(mount) {
                $0.appending(path: $1, directoryHint: .isDirectory)
            }
        default:
            return []
        }
        let segments = asset.folderID.map { folderBreadcrumbs(for: $0).map(\.name) } ?? ["Inbox"]
        let folder = segments.reduce(root) { $0.appending(path: $1, directoryHint: .isDirectory) }
        candidates.append(folder.appending(path: asset.fileName))
        return candidates
    }

    @concurrent
    private static func firstExistingFinderFile(_ candidates: [URL]) async -> URL? {
        candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    @discardableResult
    public func revealInFinder(assetID: UUID) async -> Bool {
        guard let url = await resolveFinderFileURL(for: assetID) else { return false }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return true
    }

    @discardableResult
    public func openWithDefaultApp(_ ids: [UUID], preferStackPrimary: Bool = true) async -> (opened: Int, failed: Int) {
        var seen = Set<UUID>()
        let resolvedIDs = preferStackPrimary ? deduplicatedPrimaryAssetIDs(for: ids) : ids.filter { seen.insert($0).inserted }
        var opened = 0
        for id in resolvedIDs {
            if let url = await resolveOriginalURL(for: id), NSWorkspace.shared.open(url) {
                if allAssetsByID[id]?.isLinkedOriginal == true {
                    externallyOpenedLinkedAssetIDs.insert(id)
                }
                opened += 1
            }
        }
        let failed = resolvedIDs.count - opened
        if failed > 0 {
            coordinator?.showToast("无法打开：原文件不可用", icon: "exclamationmark.triangle", tone: .warning)
        }
        return (opened, failed)
    }

    public func activateAssetFromDoubleClick(
        _ asset: AssetRecord,
        preferStackPrimary: Bool = true,
        quickLook: (AssetRecord) -> Void
    ) async {
        if asset.prefersExternalOpenOnDoubleClick {
            let result = await openWithDefaultApp([asset.id], preferStackPrimary: preferStackPrimary)
            if result.opened > 0 { return }
        }
        quickLook(asset)
    }

    private func refreshTrackedLinkedOriginalsOnForeground() {
        guard !isMinimalCaptureMode else { return }
        var candidateIDs = externallyOpenedLinkedAssetIDs
        for id in selectedAssetIDs where allAssetsByID[id]?.isLinkedOriginal == true {
            candidateIDs.insert(id)
        }
        guard !candidateIDs.isEmpty else { return }
        linkedOriginalRefreshTask?.cancel()
        linkedOriginalRefreshTask = Task(priority: .utility) { [weak self, engine] in
            for id in candidateIDs {
                guard !Task.isCancelled else { return }
                if let refreshed = try? await engine.refreshOriginalAfterExternalEdit(assetID: id),
                   !Task.isCancelled, let self {
                    self.publishUpdatedAssetThumbnail(refreshed)
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.linkedOriginalRefreshTask = nil
        }
    }

    public struct PasteboardCopyResult: Sendable {
        public let copied: Int
        public let failed: Int
        public let cancelled: Bool
    }

    @discardableResult
    public func copyAssetsToPasteboard(
        _ ids: [UUID],
        preferStackPrimary: Bool = true,
        extraPayloads: [(NSPasteboard.PasteboardType, Data)] = []
    ) async -> PasteboardCopyResult {
        guard !ids.isEmpty else { return PasteboardCopyResult(copied: 0, failed: 0, cancelled: false) }
        let resolvedIDs = preferStackPrimary ? deduplicatedPrimaryAssetIDs(for: ids) : ids
        let (requestID, changeCount, task) = startPasteboardPreparation(for: resolvedIDs, source: .copy)
        guard let prepared = await finishPasteboardPreparation(requestID, task: task),
              requestID == pasteboardPreparationID, !Task.isCancelled,
              NSPasteboard.general.changeCount == changeCount else {
            return PasteboardCopyResult(copied: 0, failed: 0, cancelled: true)
        }
        let resolution = prepared.resolution
        let result = PasteboardCopyResult(copied: resolution.resolved.count, failed: resolution.failed, cancelled: false)
        if result.copied > 0 {
            writeFilesToGeneralPasteboard(prepared, extraPayloads: extraPayloads)
            copiedAssetIDs = resolution.resolved.map(\.id)
            cutAssetIDs.removeAll()
        } else if !extraPayloads.isEmpty {
            // Even if cloud-only originals couldn't download, still write the Moodboard fragment so in-board paste works.
            writeExtraPayloadsOnlyToGeneralPasteboard(extraPayloads)
        }
        return result
    }

    @discardableResult
    func copyAssetsWithFeedback(
        _ ids: [UUID],
        preferStackPrimary: Bool = true,
        extraPayloads: [(NSPasteboard.PasteboardType, Data)] = []
    ) async -> Int {
        let result = await copyAssetsToPasteboard(ids, preferStackPrimary: preferStackPrimary, extraPayloads: extraPayloads)
        guard !result.cancelled else { return 0 }
        if result.copied == 0, result.failed > 0 {
            if !extraPayloads.isEmpty {
                coordinator?.showToast("已拷贝画布元素（原文件暂未下载）", icon: "doc.on.doc")
            } else {
                coordinator?.showToast("原文件下载失败，没有拷贝任何素材", icon: "exclamationmark.triangle", tone: .warning)
            }
        } else if result.failed > 0 {
            coordinator?.showToast(
                "已拷贝 \(result.copied) 项素材到剪贴板；\(result.failed) 项原文件下载失败，未拷贝",
                icon: "exclamationmark.triangle",
                tone: .warning
            )
        } else if result.copied > 0 {
            coordinator?.showToast("已拷贝 \(result.copied) 项素材到剪贴板", icon: "doc.on.doc")
        }
        return result.copied
    }

    /// Synchronously resolves the local file URL for the compact SwiftUI drag sources,
    /// strictly enforcing the Version Stack's `isPinnedPrimary` (or latest) file so unreviewed drafts are never mis-sent.
    public func cachedPrimaryDragFileURL(for assetID: UUID) -> URL? {
        let effectiveID = primaryVersionAssetID(for: assetID)
        if let asset = allAssetsByID[effectiveID],
           let origURL = engine.cachedOriginalURL(for: asset) {
            return origURL
        }
        return nil
    }

    var masonryDragExport: MasonryDragExport {
        MasonryDragExport(
            primaryID: { [weak self] id in self?.primaryVersionAssetID(for: id) ?? id },
            asset: { [weak self] id in self?.allAssetsByID[id] },
            leaseOriginals: { [engine] ids in engine.leaseOriginals(for: ids) },
            cachedOriginal: { [engine] asset in engine.cachedOriginalURL(for: asset) },
            prepareCloudDrag: { [weak self] assets in
                guard let self else { return nil }
                let files = assets.map { OriginalDownloadCenter.File(id: $0.id, asset: $0) }
                let request = originalDownloads.start(files, source: .drag, awaitingDelivery: true)
                return MasonryDragFeedback(tickets: request.tickets, onDelivery: { [weak self] outcomes in
                    self?.originalDownloads.finishDelivery(request.id, outcomes: outcomes)
                }, onIncomplete: { [weak coordinator] report in
                    guard let toast = Self.dragIncompleteToast(for: report) else { return }
                    coordinator?.showToast(toast.message, icon: toast.icon, tone: toast.tone)
                })
            }
        )
    }

    static func dragIncompleteToast(for report: MasonryDragReport) -> (message: String, icon: String, tone: ToastTone)? {
        var messages: [String] = []
        let downloadFailures = max(0, report.failed - report.renamed.count)
        if downloadFailures > 0 { messages.append("\(downloadFailures) 项原文件下载失败，未导出") }
        if report.writeFailed > 0 { messages.append("\(report.writeFailed) 项原文件无法写入目标位置") }
        if report.timedOut > 0 { messages.append("\(report.timedOut) 项原文件还在下载，下载完成后再拖一次即可") }
        messages.append(contentsOf: report.renamed)
        if report.downloading > 0, report.downloaded > 0 {
            messages.append("\(report.downloading) 项原文件正在下载，\(report.downloaded) 项已下载，下载完成后再拖一次即可")
        } else if report.downloading > 0 {
            messages.append("\(report.downloading) 项原文件正在下载，下载完成后再拖一次即可")
        } else if report.downloaded > 0 {
            messages.append("\(report.downloaded) 项原文件已下载，再拖一次即可")
        }
        guard !messages.isEmpty else { return nil }
        let isWarning = report.failed > 0 || report.writeFailed > 0 || report.timedOut > 0 || !report.renamed.isEmpty
        return (
            message: messages.joined(separator: "；"),
            icon: isWarning ? "exclamationmark.triangle" : "arrow.down.circle",
            tone: isWarning ? .warning : .neutral
        )
    }

    func deduplicatedPrimaryAssetIDs(for ids: [UUID]) -> [UUID] {
        OriginalExport.deduplicatedPrimaryIDs(for: ids, primaryID: primaryVersionAssetID(for:))
    }

    @discardableResult
    public func cutAssets(
        _ ids: [UUID],
        extraPayloads: [(NSPasteboard.PasteboardType, Data)] = []
    ) async -> Int {
        guard !ids.isEmpty else { return 0 }
        let (requestID, changeCount, task) = startPasteboardPreparation(for: ids, source: .cut)
        guard let prepared = await finishPasteboardPreparation(requestID, task: task),
              requestID == pasteboardPreparationID, !Task.isCancelled,
              NSPasteboard.general.changeCount == changeCount else { return 0 }
        if !prepared.resolution.resolved.isEmpty {
            writeFilesToGeneralPasteboard(prepared, extraPayloads: extraPayloads)
        } else if !extraPayloads.isEmpty {
            writeExtraPayloadsOnlyToGeneralPasteboard(extraPayloads)
        }
        cutAssetIDs = Set(ids)
        copiedAssetIDs.removeAll()
        lastInternalPasteboardChangeCount = NSPasteboard.general.changeCount
        return ids.count
    }

    /// Returns internally copied/cut Charkle asset IDs if the system pasteboard has not been overwritten
    /// externally since the last copy/cut inside Charkle.
    public func internalPasteboardAssets() -> (ids: [UUID], isCut: Bool)? {
        guard let expectedCount = lastInternalPasteboardChangeCount,
              NSPasteboard.general.changeCount == expectedCount else {
            return nil
        }
        if !cutAssetIDs.isEmpty {
            return (Array(cutAssetIDs), true)
        }
        if !copiedAssetIDs.isEmpty {
            return (copiedAssetIDs, false)
        }
        return nil
    }

    @discardableResult
    public func pasteCutAssets(toFolderID folderID: UUID?) async -> Int {
        let ids = Array(cutAssetIDs)
        guard !ids.isEmpty else { return 0 }
        let ok = await moveAssets(ids, toFolderID: folderID)
        guard ok else { return 0 }
        cutAssetIDs.subtract(ids)
        if cutAssetIDs.isEmpty && copiedAssetIDs.isEmpty {
            lastInternalPasteboardChangeCount = nil
        }
        return ids.count
    }

    public func clearCutSelection() {
        cutAssetIDs.removeAll()
        if copiedAssetIDs.isEmpty {
            lastInternalPasteboardChangeCount = nil
        }
    }

    private struct PreparedPasteboardFiles: Sendable {
        let resolution: OriginalExport.Resolution
        let image: (data: Data, isPNG: Bool)?
        let lease: OriginalCacheLease?
    }

    private func startPasteboardPreparation(
        for ids: [UUID], source: OriginalDownloadCenter.Source
    ) -> (UUID, Int, Task<PreparedPasteboardFiles?, Never>) {
        pasteboardPreparation?.cancel()
        let requestID = UUID()
        pasteboardPreparationID = requestID
        let task = Task { await preparePasteboardFiles(ids, source: source) }
        pasteboardPreparation = task
        return (requestID, NSPasteboard.general.changeCount, task)
    }

    private func finishPasteboardPreparation(
        _ requestID: UUID,
        task: Task<PreparedPasteboardFiles?, Never>
    ) async -> PreparedPasteboardFiles? {
        let prepared = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard requestID == pasteboardPreparationID else { return nil }
        pasteboardPreparation = nil
        return prepared
    }

    private func preparePasteboardFiles(
        _ ids: [UUID], source: OriginalDownloadCenter.Source
    ) async -> PreparedPasteboardFiles? {
        guard !Task.isCancelled else { return nil }
        let lease = engine.leaseOriginals(for: Set(ids))
        let syncCfg = await engine.syncConfig()
        guard !Task.isCancelled else { return nil }
        let candidates = ids.compactMap { id in
            allAssetsByID[id].map { ($0, finderFileCandidates(for: $0, syncCfg: syncCfg)) }
        }
        let (cached, cacheEntries) = await Self.cachedPasteboardFiles(candidates, engine: engine)
        guard !Task.isCancelled else { return nil }
        do {
            try await engine.touchCachedOriginals(cacheEntries)
        } catch {
            libraryStoreLogger.warning("Could not refresh original cache access times: \(error.localizedDescription, privacy: .private)")
        }
        guard !Task.isCancelled else { return nil }
        let missing = ids.filter { cached[$0] == nil }.map {
            OriginalDownloadCenter.File(id: $0, asset: allAssetsByID[$0])
        }
        let request = originalDownloads.start(missing, source: source)
        let resolution = await withTaskCancellationHandler {
            await OriginalExport.resolve(ids: ids, cached: cached, download: { id in
                guard let ticket = request.tickets[id] else { throw CocoaError(.fileNoSuchFile) }
                return try await ticket.value()
            }, progress: { _, _ in })
        } onCancel: {
            request.cancel()
        }
        guard let resolution, !request.tickets.values.contains(where: \.isCancelled) else { return nil }
        // Decode and encode a single image before entering the synchronous pasteboard commit.
        let image = if resolution.resolved.count == 1, let single = resolution.resolved.first {
            await Self.prepareSinglePasteboardImagePayload(for: single.url)
        } else {
            nil as (data: Data, isPNG: Bool)?
        }
        return PreparedPasteboardFiles(resolution: resolution, image: image, lease: lease)
    }

    @concurrent
    static func cachedPasteboardFiles(
        _ candidates: [(AssetRecord, [URL])],
        engine: any CharkleEngineProtocol
    ) async -> ([UUID: URL], [UUID]) {
        var urls: [UUID: URL] = [:]
        var cachedIDs: [UUID] = []
        for (asset, syncFiles) in candidates {
            guard !Task.isCancelled else { break }
            if let original = engine.cachedOriginalURL(for: asset) {
                urls[asset.id] = original
                cachedIDs.append(asset.id)
            } else if !asset.contentHash.isEmpty, let syncFile = syncFiles.first(where: { url in
                !Task.isCancelled
                    && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                    && (try? LocalImportTransfer.sha256Hex(of: url)) == asset.contentHash
            }) {
                urls[asset.id] = syncFile
            }
        }
        return (urls, cachedIDs)
    }

    private func writeExtraPayloadsOnlyToGeneralPasteboard(_ extraPayloads: [(NSPasteboard.PasteboardType, Data)]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        for (type, data) in extraPayloads {
            item.setData(data, forType: type)
        }
        pb.writeObjects([item])
        lastInternalPasteboardChangeCount = pb.changeCount
    }

    private func writeFilesToGeneralPasteboard(
        _ prepared: PreparedPasteboardFiles,
        extraPayloads: [(NSPasteboard.PasteboardType, Data)] = []
    ) {
        let urls = prepared.resolution.resolved.map(\.url)
        let pb = NSPasteboard.general
        pb.clearContents()
        var items: [NSPasteboardItem] = []
        items.reserveCapacity(urls.count)
        for (idx, url) in urls.enumerated() {
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            if idx == 0 {
                // Keep fileURL, image pixels, and optional Moodboard fragment atomically on the first item
                // so external apps paste exact file counts while Moodboard restores full node transforms.
                if urls.count == 1, let preparedImage = prepared.image {
                    item.setData(preparedImage.data, forType: preparedImage.isPNG ? .png : .tiff)
                }
                for (type, data) in extraPayloads {
                    item.setData(data, forType: type)
                }
            }
            items.append(item)
        }
        pb.writeObjects(items)
        let changeCount = pb.changeCount
        lastInternalPasteboardChangeCount = changeCount
        pasteboardLeaseMonitor?.cancel()
        pasteboardLease = prepared.lease
        guard pasteboardLease != nil else { return }
        // File URLs need to remain readable for as long as this copy occupies the clipboard.
        pasteboardLeaseMonitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                if NSPasteboard.general.changeCount != changeCount {
                    self.pasteboardLease = nil
                    self.pasteboardLeaseMonitor = nil
                    return
                }
            }
        }
    }

    @concurrent
    private static func prepareSinglePasteboardImagePayload(for url: URL) async -> (data: Data, isPNG: Bool)? {
        let ext = url.pathExtension.lowercased()
        if ext == "png" {
            if let rawPNG = try? Data(contentsOf: url), !rawPNG.isEmpty {
                return (rawPNG, true)
            }
            return nil
        }
        let imageExtensions: Set<String> = ["jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "bmp", "gif", "avif", "jxl", "icns"]
        guard imageExtensions.contains(ext) else { return nil }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, UTType.tiff.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest), outData.length > 0 else {
            return nil
        }
        return (outData as Data, false)
    }

    public func folder(byID folderID: UUID) -> FolderRecord? {
        cachedFolderByID[folderID]
    }

    public func childFolders(of parentID: UUID?) -> [FolderRecord] {
        cachedChildFoldersByParent[parentID] ?? []
    }

    public var folderHierarchyRoots: [FolderHierarchyNode] {
        cachedFolderHierarchyRoots
    }

    public var flattenedFolderHierarchy: [FolderHierarchyNode] {
        cachedFlattenedFolderHierarchy
    }

    public func folderBreadcrumbs(for folderID: UUID) -> [FolderRecord] {
        cachedFolderBreadcrumbs[folderID] ?? []
    }

    public func folderDisplayPath(for folderID: UUID) -> String {
        cachedFolderDisplayPaths[folderID] ?? "文件夹"
    }

    // MARK: - Derived Index Builders

    private func rebuildVisibleAssetIndex() {
        var index: [UUID: Int] = Dictionary(minimumCapacity: assets.count)
        for (idx, asset) in assets.enumerated() {
            index[asset.id] = idx
        }
        visibleAssetIndexByID = index
    }

    private static func flattenHierarchyNodes(_ roots: [FolderHierarchyNode]) -> [FolderHierarchyNode] {
        var result: [FolderHierarchyNode] = []
        func visit(_ list: [FolderHierarchyNode]) {
            for node in list {
                result.append(node)
                visit(node.children)
            }
        }
        visit(roots)
        return result
    }

    private func rebuildFolderDerivedCaches() {
        var byID: [UUID: FolderRecord] = Dictionary(minimumCapacity: folders.count)
        var byParentRaw: [UUID?: [FolderRecord]] = [:]
        for folder in folders {
            byID[folder.id] = folder
            byParentRaw[folder.parentID, default: []].append(folder)
        }
        var byParentSorted: [UUID?: [FolderRecord]] = Dictionary(minimumCapacity: byParentRaw.count)
        for (parentID, children) in byParentRaw {
            byParentSorted[parentID] = FolderHierarchyNode.sortedSiblings(children)
        }
        let roots = FolderHierarchyNode.buildTree(from: folders)
        let flattened = Self.flattenHierarchyNodes(roots)

        var breadcrumbs: [UUID: [FolderRecord]] = Dictionary(minimumCapacity: folders.count)
        var displayPaths: [UUID: String] = Dictionary(minimumCapacity: folders.count)
        var descendants: [UUID: [UUID]] = Dictionary(minimumCapacity: folders.count)

        for folder in folders {
            var chain: [FolderRecord] = []
            var visited = Set<UUID>()
            var cursor: UUID? = folder.id
            while let id = cursor, visited.insert(id).inserted, let node = byID[id] {
                chain.append(node)
                cursor = node.parentID
            }
            let ordered = Array(chain.reversed())
            breadcrumbs[folder.id] = ordered
            displayPaths[folder.id] = ordered.isEmpty ? "文件夹" : ordered.map(\.name).joined(separator: " / ")

            var postOrder: [UUID] = []
            var subVisited = Set<UUID>()
            func visitSubtree(_ id: UUID) {
                guard subVisited.insert(id).inserted else { return }
                for child in byParentSorted[id] ?? [] {
                    visitSubtree(child.id)
                }
                postOrder.append(id)
            }
            visitSubtree(folder.id)
            descendants[folder.id] = postOrder
        }

        cachedDescendantFolderIDsPostOrder = descendants
        if cachedFolderByID != byID { cachedFolderByID = byID }
        if cachedChildFoldersByParent != byParentSorted { cachedChildFoldersByParent = byParentSorted }
        if cachedFolderHierarchyRoots != roots { cachedFolderHierarchyRoots = roots }
        if cachedFlattenedFolderHierarchy != flattened { cachedFlattenedFolderHierarchy = flattened }
        if cachedFolderBreadcrumbs != breadcrumbs { cachedFolderBreadcrumbs = breadcrumbs }
        if cachedFolderDisplayPaths != displayPaths { cachedFolderDisplayPaths = displayPaths }
        hasBuiltFolderDerivedCaches = true
    }

    private func rebuildAssetDerivedCaches() {
        var rawGroups: [UUID: [AssetRecord]] = [:]
        for asset in allAssetsByID.values where !asset.isTrashed {
            if let gid = asset.richMetadata?.versionStack?.groupID {
                rawGroups[gid, default: []].append(asset)
            }
        }
        var sortedByGroup: [UUID: [AssetRecord]] = Dictionary(minimumCapacity: rawGroups.count)
        var primaryByGroup: [UUID: AssetRecord] = Dictionary(minimumCapacity: rawGroups.count)
        for (gid, members) in rawGroups {
            let ordered = AssetVersionStackMetadata.sortedVersions(members)
            sortedByGroup[gid] = ordered
            if let primary = AssetVersionStackMetadata.resolvePrimaryAsset(in: ordered) {
                primaryByGroup[gid] = primary
            }
        }
        if cachedStackSiblingsByGroupID != sortedByGroup { cachedStackSiblingsByGroupID = sortedByGroup }
        if cachedPrimaryAssetByGroupID != primaryByGroup { cachedPrimaryAssetByGroupID = primaryByGroup }

        var nextActive = 0
        var nextUntagged = 0
        var nextTrashed = 0
        var directActive: [UUID: Int] = [:]
        var directUnpinned: [UUID: Int] = [:]
        let currentSmartFolders = smartFolders
        var smartCounts: [UUID: Int] = Dictionary(minimumCapacity: currentSmartFolders.count)
        var smartRules: [UUID: SmartFolderRule] = Dictionary(minimumCapacity: currentSmartFolders.count)
        for sf in currentSmartFolders {
            smartCounts[sf.id] = 0
            smartRules[sf.id] = sf.rule
        }

        for asset in allAssetsByID.values {
            if !asset.isTrashed {
                // Count each Version Stack once via its Primary Version representative so Sidebar & Header counts
                // match the collapsed Gallery / Compact View card count 1:1.
                if let gid = asset.richMetadata?.versionStack?.groupID,
                   let primary = primaryByGroup[gid],
                   primary.id != asset.id {
                    continue
                }
                nextActive += 1
                if asset.tags.isEmpty {
                    nextUntagged += 1
                }
                if let fid = asset.folderID {
                    directActive[fid, default: 0] += 1
                    if !asset.pinnedOffline {
                        directUnpinned[fid, default: 0] += 1
                    }
                }
            } else {
                nextTrashed += 1
            }
            if !currentSmartFolders.isEmpty {
                for sf in currentSmartFolders where sf.rule.matches(asset) {
                    smartCounts[sf.id, default: 0] += 1
                }
            }
        }

        cachedDirectActiveCountByFolder = directActive
        cachedDirectUnpinnedCountByFolder = directUnpinned
        cachedSmartFolderRulesByID = smartRules

        if activeAssetCount != nextActive { activeAssetCount = nextActive }
        if untaggedAssetCount != nextUntagged { untaggedAssetCount = nextUntagged }
        if trashedAssetCount != nextTrashed { trashedAssetCount = nextTrashed }
        if cachedSmartFolderCounts != smartCounts { cachedSmartFolderCounts = smartCounts }
        assetDerivedCachesDirty = false
        rebuildFolderAssetRollupCaches()
    }

    /// Collapses non-trashed assets sharing `versionStack.groupID` into a single displayed representative
    /// (always preferring `isPinnedPrimary == true`, or highest `versionNumber` if none is pinned),
    /// guarding that `cachedPrimaryAssetByGroupID` is only substituted when compatible with the active scope.
    public func foldVersionStacks(
        _ list: [AssetRecord],
        onlyTrashed: Bool = false,
        criteria: FilterCriteria? = nil
    ) -> [AssetRecord] {
        guard !onlyTrashed, !list.isEmpty else { return list }
        let allowedSubtree: Set<UUID>? = {
            guard let fid = criteria?.folderID, criteria?.includeSubfolders == true else { return nil }
            return Set(descendantFolderIDsPostOrder(rootID: fid))
        }()
        let smartRule: SmartFolderRule? = activeSmartFolderID.flatMap { smartID in
            smartFolders.first(where: { $0.id == smartID })?.rule
        }
        return AssetRecord.foldVersionStacks(
            list,
            onlyTrashed: onlyTrashed,
            criteria: criteria,
            cachedPrimaryByGroupID: cachedPrimaryAssetByGroupID,
            allowedFolderSubtreeIDs: allowedSubtree,
            additionalCompatibilityPredicate: smartRule.map { rule in
                { candidate in rule.matches(candidate) }
            }
        )
    }

    /// Ordered non-trashed siblings belonging to the same Version Stack as `assetID` (or `[asset]` if standalone).
    public func versionStackSiblings(for assetID: UUID) -> [AssetRecord] {
        guard let asset = allAssetsByID[assetID] else { return [] }
        guard !asset.isTrashed, let gid = asset.richMetadata?.versionStack?.groupID else {
            return [asset]
        }
        if let cached = cachedStackSiblingsByGroupID[gid], !cached.isEmpty {
            return cached
        }
        let matching = allAssetsByID.values.filter { !$0.isTrashed && $0.richMetadata?.versionStack?.groupID == gid }
        return matching.isEmpty ? [asset] : AssetVersionStackMetadata.sortedVersions(matching)
    }

    /// Resolves the canonical Primary Version `AssetRecord` for `assetID` (itself if unstacked).
    public func primaryVersionAsset(for assetID: UUID) -> AssetRecord? {
        guard let asset = allAssetsByID[assetID] else { return nil }
        guard !asset.isTrashed, let gid = asset.richMetadata?.versionStack?.groupID else {
            return asset
        }
        if let primary = cachedPrimaryAssetByGroupID[gid] {
            return primary
        }
        return AssetVersionStackMetadata.resolvePrimaryAsset(in: versionStackSiblings(for: assetID)) ?? asset
    }

    public func primaryVersionAssetID(for assetID: UUID) -> UUID {
        primaryVersionAsset(for: assetID)?.id ?? assetID
    }

    public func newerThanPrimaryCount(for assetID: UUID) -> Int {
        let siblings = versionStackSiblings(for: assetID)
        guard siblings.count > 1 else { return 0 }
        return AssetVersionStackMetadata.newerThanPrimaryCount(in: siblings)
    }

    private func rebuildFolderAssetRollupCaches() {
        var nextCounts: [UUID: Int] = Dictionary(minimumCapacity: folders.count)
        var nextPinned: [UUID: Bool] = Dictionary(minimumCapacity: folders.count)
        var memoCount: [UUID: Int] = Dictionary(minimumCapacity: folders.count)
        var memoUnpinned: [UUID: Int] = Dictionary(minimumCapacity: folders.count)
        var visiting = Set<UUID>()

        func compute(_ id: UUID) -> (count: Int, unpinned: Int) {
            if let c = memoCount[id], let u = memoUnpinned[id] {
                return (c, u)
            }
            guard visiting.insert(id).inserted else {
                return (0, 0)
            }
            var totalCount = cachedDirectActiveCountByFolder[id] ?? 0
            var totalUnpinned = cachedDirectUnpinnedCountByFolder[id] ?? 0
            if let children = cachedChildFoldersByParent[id] {
                for child in children {
                    let sub = compute(child.id)
                    totalCount += sub.count
                    totalUnpinned += sub.unpinned
                }
            }
            visiting.remove(id)
            memoCount[id] = totalCount
            memoUnpinned[id] = totalUnpinned
            return (totalCount, totalUnpinned)
        }

        for folder in folders {
            let (count, unpinned) = compute(folder.id)
            nextCounts[folder.id] = count
            nextPinned[folder.id] = count > 0 && unpinned == 0
        }
        for (fid, count) in cachedDirectActiveCountByFolder where nextCounts[fid] == nil {
            let unpinned = cachedDirectUnpinnedCountByFolder[fid] ?? 0
            nextCounts[fid] = count
            nextPinned[fid] = count > 0 && unpinned == 0
        }

        if cachedSubtreeAssetCounts != nextCounts { cachedSubtreeAssetCounts = nextCounts }
        if cachedSubtreePinnedOffline != nextPinned { cachedSubtreePinnedOffline = nextPinned }
    }

    private func rebuildSmartFolderCountCaches() {
        let currentSmartFolders = smartFolders
        var smartCounts: [UUID: Int] = Dictionary(minimumCapacity: currentSmartFolders.count)
        var smartRules: [UUID: SmartFolderRule] = Dictionary(minimumCapacity: currentSmartFolders.count)
        for sf in currentSmartFolders {
            smartCounts[sf.id] = 0
            smartRules[sf.id] = sf.rule
        }
        if !currentSmartFolders.isEmpty {
            for asset in allAssetsByID.values {
                for sf in currentSmartFolders where sf.rule.matches(asset) {
                    smartCounts[sf.id, default: 0] += 1
                }
            }
        }
        cachedSmartFolderRulesByID = smartRules
        if cachedSmartFolderCounts != smartCounts { cachedSmartFolderCounts = smartCounts }
    }

    private func rebuildSidebarTagCaches() {
        let nextTopTen = Array(tagCounts.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }.prefix(10))

        let byLower = Dictionary(
            tagCounts.map { ($0.name.lowercased(), $0) },
            uniquingKeysWith: { lhs, rhs in lhs.count >= rhs.count ? lhs : rhs }
        )
        let ranked = recentlyTouchedTags.enumerated().compactMap { index, name -> (TagCount, Double)? in
            guard let item = byLower[name.lowercased()] else { return nil }
            let recencyBonus = Double(max(0, 60 - index)) * 1.5
            let freqBonus = Double(tagUsageFrequency[name.lowercased()] ?? 1) * 4.0
            return (item, recencyBonus + freqBonus)
        }
        var seen = Set<String>()
        var nextRecentFrequent: [TagCount] = []
        for (item, _) in ranked.sorted(by: { $0.1 > $1.1 }) {
            if seen.insert(item.name.lowercased()).inserted {
                nextRecentFrequent.append(item)
                if nextRecentFrequent.count >= 5 { break }
            }
        }

        if cachedTopTenSidebarTags != nextTopTen { cachedTopTenSidebarTags = nextTopTen }
        if cachedRecentFrequentSidebarTags != nextRecentFrequent { cachedRecentFrequentSidebarTags = nextRecentFrequent }
        sidebarTagCachesDirty = false
    }

    // MARK: - Ingestion (Single Source of Truth)

    public func localImportProtectedRoots() async -> [URL] {
        let dataDirectory = (engine as? LiveCharkleEngine)?.libraryDataDirectory
        return await Self.resolveLocalImportProtectedRoots(dataDirectory: dataDirectory, config: engine.syncConfig())
    }

    @concurrent
    private nonisolated static func resolveLocalImportProtectedRoots(dataDirectory: URL?, config: DriveSyncConfig) async -> [URL] {
        let fileManager = FileManager.default
        var roots = [
            fileManager.temporaryDirectory,
            URL(fileURLWithPath: "/private/var/folders", isDirectory: true),
            URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        ]
        roots += fileManager.urls(for: .cachesDirectory, in: .userDomainMask)
        if let dataDirectory {
            roots.append(dataDirectory)
        }

        let profiles = config.resolvedBackends
        var configuredPaths = [config.localLibraryPath, config.iCloudCustomFolderPath, config.mountPath]
        for profile in profiles {
            configuredPaths += [profile.localLibraryPath, profile.iCloudCustomFolderPath, profile.mountPath]
        }
        for rawPath in configuredPaths {
            let path = (rawPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            if path.hasPrefix("/") { roots.append(URL(fileURLWithPath: path, isDirectory: true)) }
        }
        let cloudDocs = ICloudDriveTransport.macOSCloudDocsURL()
        for profile in profiles {
            let container = profile.iCloudContainerIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = cloudDocs ?? (profile.mode == .iCloudDrive
                ? fileManager.url(forUbiquityContainerIdentifier: container.isEmpty ? nil : container)?
                    .appending(path: "Documents", directoryHint: .isDirectory)
                : nil)
            guard let base else { continue }
            let segments = profile.iCloudFolderName.split(separator: "/")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
            roots.append(base.appending(path: segments.isEmpty ? "Charkle" : segments.joined(separator: "/"), directoryHint: .isDirectory))
        }
        return roots
    }

    @discardableResult
    public func ingest(
        _ inputs: [CaptureInput],
        targetFolderID: UUID?,
        targetBoardID: UUID? = nil
    ) async -> [AssetRecord] {
        guard !inputs.isEmpty else { return [] }
        do {
            let created = try await engine.ingest(inputs, targetFolderID: targetFolderID, targetBoardID: targetBoardID)
            if isMinimalCaptureMode {
                // Stay strictly lightweight: prepend newly captured items into the bounded 16-item recent cache
                // and refresh inbox count without hydrating the full library into RAM.
                var nextRecent = created.filter { !$0.isTrashed }
                let createdIDs = Set(nextRecent.map(\.id))
                nextRecent.append(contentsOf: cachedRecentActivityAssets.filter { !createdIDs.contains($0.id) })
                let trimmed = Array(nextRecent.prefix(Self.minimalRecentLimit))
                cachedRecentActivityAssets = trimmed
                allAssetsByID = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.id, $0) })
                inboxCount = (try? await engine.inboxCount()) ?? inboxCount
                return created
            }
            stageAllAssetsForUpcomingRefresh {
                for item in created {
                    allAssetsByID[item.id] = item
                }
            }
            await refreshAll()
            return created
        } catch {
            lastError = error.localizedDescription
            libraryStoreLogger.error("Ingest failed: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    @discardableResult
    public func importMaterialPackages(
        urls: [URL],
        targetFolderID: UUID? = nil,
        targetBoardID: UUID? = nil
    ) async -> [MaterialPackageImportResult] {
        guard !urls.isEmpty else { return [] }
        lastError = nil
        var results: [MaterialPackageImportResult] = []
        results.reserveCapacity(urls.count)
        var anyImported = false

        for url in urls {
            do {
                let result = try await engine.importMaterialPackage(
                    at: url,
                    targetFolderID: targetFolderID,
                    targetBoardID: targetBoardID
                )
                results.append(result)
                anyImported = anyImported || !result.importedAssets.isEmpty || result.createdFolderCount > 0
                if !isMinimalCaptureMode {
                    stageAllAssetsForUpcomingRefresh {
                        for item in result.importedAssets {
                            allAssetsByID[item.id] = item
                        }
                    }
                }
            } catch {
                lastError = error.localizedDescription
                libraryStoreLogger.error("Material package import failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        if anyImported {
            if isMinimalCaptureMode {
                await refreshMinimalMetadataOnly()
            } else {
                await refreshAll()
            }
        }
        return results
    }

    // MARK: - Bidirectional PureRef (.pur) Import & Export

    @discardableResult
    public func importPureRefScenes(
        urls: [URL],
        targetFolderID: UUID? = nil,
        createMoodboard: Bool = true
    ) async -> [PureRefImportResult] {
        guard !urls.isEmpty else { return [] }
        lastError = nil
        var results: [PureRefImportResult] = []
        results.reserveCapacity(urls.count)
        var anyImported = false

        for url in urls {
            do {
                let result = try await engine.importPureRefScene(
                    at: url,
                    targetFolderID: targetFolderID,
                    createMoodboard: createMoodboard
                )
                results.append(result)
                anyImported = anyImported || !result.importedAssets.isEmpty || result.createdBoardID != nil
                if !isMinimalCaptureMode {
                    stageAllAssetsForUpcomingRefresh {
                        for item in result.importedAssets {
                            allAssetsByID[item.id] = item
                        }
                    }
                }
            } catch {
                lastError = error.localizedDescription
                libraryStoreLogger.error("PureRef import failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        if anyImported {
            if isMinimalCaptureMode {
                await refreshMinimalMetadataOnly()
            } else {
                await refreshAll()
            }
        }
        return results
    }

    public func exportAssetsToPureRef(
        assetIDs: [UUID],
        title: String,
        to destinationURL: URL
    ) async throws -> PureRefExportReport {
        try await engine.exportAssetsToPureRef(assetIDs: assetIDs, title: title, to: destinationURL)
    }

    public func exportMoodboardToPureRef(
        board: MoodboardDocument,
        to destinationURL: URL
    ) async throws -> PureRefExportReport {
        try await engine.exportMoodboardToPureRef(board: board, to: destinationURL)
    }

    /// Resolves installed PureRef.app on macOS if available (checks bundle ID, `.pur` handler, and standard Applications folders).
    public static func installedPureRefAppURL() -> URL? {
        let standardPaths = [
            "/Applications/PureRef.app",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications/PureRef.app")
        ]
        for path in standardPaths where FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        for bundleID in ["com.pureref.PureRef", "com.idyllicpixel.PureRef", "com.pureref.app"] {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return url
            }
        }
        let probeURL = FileManager.default.temporaryDirectory.appending(path: "charkle-pur-probe.pur")
        if let appURL = NSWorkspace.shared.urlForApplication(toOpen: probeURL),
           appURL.deletingPathExtension().lastPathComponent.localizedCaseInsensitiveContains("pureref") {
            return appURL
        }
        return nil
    }

    /// Returns a clean temporary export URL inside Charkle's cache directory for one-click "Open in PureRef".
    public static func stagedPureRefExportURL(title: String) throws -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = caches.appending(path: "Charkle/PureRefExports", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let sanitized = title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let stem = sanitized.isEmpty ? "Charkle-References" : String(sanitized.prefix(64))
        let stamp = Int(Date().timeIntervalSince1970)
        return dir.appending(path: "\(stem)-\(stamp).pur")
    }

    // MARK: - Asset Patching & Batch Operations

    private func canApplyPatchInMemory(_ patch: AssetBatchPatch) -> Bool {
        guard !isMinimalCaptureMode else { return false }
        guard patch.folderAssignment == .unchanged else { return false }
        guard patch.isTrashed == nil else { return false }
        guard patch.addTags.isEmpty && patch.removeTags.isEmpty && !patch.acceptSuggestedTags else { return false }
        if patch.pinnedOffline != nil && filter.onlyPinnedOffline { return false }
        if !filter.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if activeSmartFolderID != nil { return false }
        if patch.rating != nil && (filter.minRating > 0 || filter.sortBy == .ratingDesc) { return false }
        if patch.title != nil && filter.sortBy == .nameAsc { return false }
        return true
    }

    @discardableResult
    public func applyPatch(_ patch: AssetBatchPatch) async -> Bool {
        guard !patch.assetIDs.isEmpty else {
            lastError = "没有可操作的素材"
            return false
        }
        do {
            let updated = try await engine.updateAssets(patch)
            // The engine returns every target that still exists, so an empty result means all of them
            // vanished (e.g. removed by another device's sync) — report failure and drop stale cards.
            guard !updated.isEmpty else {
                lastError = "素材已不存在，可能已在其他设备上删除"
                await refreshAll()
                return false
            }

            if canApplyPatchInMemory(patch) {
                let updatedByID = Dictionary(uniqueKeysWithValues: updated.map { ($0.id, $0) })
                let needsDerivedAssetRebuild = patch.pinnedOffline != nil || !smartFolders.isEmpty
                var nextAll = allAssetsByID
                for item in updated {
                    nextAll[item.id] = item
                }
                if !needsDerivedAssetRebuild {
                    suppressDerivedAssetRebuild = true
                }
                allAssetsByID = nextAll
                if !needsDerivedAssetRebuild {
                    suppressDerivedAssetRebuild = false
                }

                let affectsGalleryCardVisuals = patch.title != nil
                    || patch.rating != nil
                    || patch.pinnedOffline != nil
                    || patch.sourceURL != nil
                var nextAssets = assets
                var visibleChanged = false
                for item in updated {
                    if let idx = visibleAssetIndexByID[item.id], idx < nextAssets.count, nextAssets[idx].id == item.id {
                        if nextAssets[idx] != item {
                            nextAssets[idx] = item
                            visibleChanged = true
                        }
                    }
                }
                if visibleChanged {
                    isUpdatingAssetsInPlace = true
                    if !affectsGalleryCardVisuals {
                        suppressAssetsRevisionIncrement = true
                    }
                    assets = nextAssets
                    if !affectsGalleryCardVisuals {
                        suppressAssetsRevisionIncrement = false
                    }
                    isUpdatingAssetsInPlace = false
                }

                if !cachedRecentActivityAssets.isEmpty {
                    var nextRecent = cachedRecentActivityAssets
                    var recentChanged = false
                    for idx in nextRecent.indices {
                        if let replacement = updatedByID[nextRecent[idx].id], nextRecent[idx] != replacement {
                            nextRecent[idx] = replacement
                            recentChanged = true
                        }
                    }
                    if recentChanged {
                        cachedRecentActivityAssets = nextRecent
                    }
                }

                if let activeID = inspectorContextAssetID, updatedByID[activeID] != nil {
                    invalidateInspectorContext()
                }
                return true
            }

            if isMinimalCaptureMode {
                var nextAll = allAssetsByID
                let updatedByID = Dictionary(uniqueKeysWithValues: updated.map { ($0.id, $0) })
                for item in updated {
                    if nextAll[item.id] != nil {
                        nextAll[item.id] = item
                    }
                }
                allAssetsByID = nextAll
                var nextRecent = cachedRecentActivityAssets
                for idx in nextRecent.indices {
                    if let replacement = updatedByID[nextRecent[idx].id] {
                        nextRecent[idx] = replacement
                    }
                }
                cachedRecentActivityAssets = nextRecent.filter { !$0.isTrashed }
                return true
            }

            var nextAll = allAssetsByID
            for item in updated {
                nextAll[item.id] = item
            }
            stageAllAssetsForUpcomingRefresh {
                allAssetsByID = nextAll
            }
            await refreshAll()
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    public func moveAssets(_ ids: [UUID], toFolderID folderID: UUID?) async -> Bool {
        let assignment: FolderAssignment = folderID.map { .folder($0) } ?? .inbox
        return await applyPatch(AssetBatchPatch(assetIDs: ids, folderAssignment: assignment))
    }

    public func setRating(_ rating: Int, for ids: [UUID]) async {
        await applyPatch(AssetBatchPatch(assetIDs: ids, rating: max(0, min(5, rating))))
    }

    public func addTags(_ tags: [String], to ids: [UUID]) async {
        let splitSeparators = CharacterSet(charactersIn: ",，")
        let trimSet = CharacterSet(charactersIn: "#＃").union(.whitespacesAndNewlines)
        let cleaned = tags
            .flatMap { $0.components(separatedBy: splitSeparators) }
            .map { $0.trimmingCharacters(in: trimSet) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        recordRecentlyTouchedTags(cleaned)
        await applyPatch(AssetBatchPatch(assetIDs: ids, addTags: cleaned, dismissSuggestedTags: cleaned))
    }

    public func removeTag(_ tag: String, from ids: [UUID]) async {
        await applyPatch(AssetBatchPatch(assetIDs: ids, removeTags: [tag]))
    }

    // MARK: - Video Clip Annotations & In-Place Bookmark Video Binding

    @discardableResult
    public func upsertVideoClipAnnotation(
        assetID: UUID,
        input: VideoClipAnnotationInput,
        thumbnailData: Data? = nil
    ) async -> AssetRecord? {
        do {
            let updated = try await engine.upsertVideoClipAnnotation(
                assetID: assetID,
                input: input,
                thumbnailData: thumbnailData
            )
            replaceSingleAssetInPlace(updated, preserveDerivedCachesIfUnchanged: true)
            return updated
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    public func deleteVideoClipAnnotation(assetID: UUID, clipID: UUID) async -> AssetRecord? {
        do {
            let updated = try await engine.deleteVideoClipAnnotation(assetID: assetID, clipID: clipID)
            replaceSingleAssetInPlace(updated, preserveDerivedCachesIfUnchanged: true)
            return updated
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    public func clipThumbnailURL(assetID: UUID, clipID: UUID) async -> URL? {
        await engine.clipThumbnailURL(assetID: assetID, clipID: clipID)
    }

    @discardableResult
    public func attachVideoFileToBookmark(
        assetID: UUID,
        fileURL: URL,
        storagePolicy: VideoBookmarkStoragePolicy = .temporaryCache
    ) async -> AssetRecord? {
        do {
            let updated = try await engine.attachVideoFileToBookmark(
                assetID: assetID,
                fileURL: fileURL,
                storagePolicy: storagePolicy
            )
            replaceSingleAssetInPlace(updated, preserveDerivedCachesIfUnchanged: true)
            thumbnailLoader.invalidate(assetIDs: [assetID])
            return updated
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    public func listDownloadedVideoCache() async -> [DownloadedVideoCacheItem] {
        (try? await engine.listDownloadedVideoCache()) ?? []
    }

    @discardableResult
    public func releaseBookmarkLocalVideos(
        assetIDs: [UUID],
        forcePinned: Bool = false
    ) async -> ReleaseLocalVideoReport? {
        do {
            let report = try await engine.releaseBookmarkLocalVideos(assetIDs: assetIDs, forcePinned: forcePinned)
            for id in report.releasedAssetIDs {
                if let fresh = try? await engine.fetchAsset(id: id) {
                    replaceSingleAssetInPlace(fresh, preserveDerivedCachesIfUnchanged: true)
                }
            }
            return report
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    public func releaseAllDownloadedVideoCache(includePinned: Bool = false) async -> ReleaseLocalVideoReport? {
        do {
            let report = try await engine.releaseAllDownloadedVideoCache(includePinned: includePinned)
            for id in report.releasedAssetIDs {
                if let fresh = try? await engine.fetchAsset(id: id) {
                    replaceSingleAssetInPlace(fresh, preserveDerivedCachesIfUnchanged: true)
                }
            }
            return report
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    public func probeBookmarkVideoDownloadOptions(assetID: UUID) async throws -> VideoDownloadProbeResult {
        try await engine.probeBookmarkVideoDownloadOptions(assetID: assetID)
    }

    @discardableResult
    public func downloadAndBindBookmarkVideo(
        assetID: UUID,
        option: VideoQualityOption? = nil,
        storagePolicy: VideoBookmarkStoragePolicy = .temporaryCache
    ) async throws -> AssetRecord {
        let updated = try await engine.downloadAndBindBookmarkVideo(
            assetID: assetID,
            option: option,
            storagePolicy: storagePolicy
        )
        replaceSingleAssetInPlace(updated, preserveDerivedCachesIfUnchanged: true)
        thumbnailLoader.invalidate(assetIDs: [assetID])
        return updated
    }

    public func acceptSuggestedTag(_ tag: String, for assetID: UUID) async {
        recordRecentlyTouchedTags([tag])
        await applyPatch(AssetBatchPatch(assetIDs: [assetID], addTags: [tag], dismissSuggestedTags: [tag]))
    }

    public func dismissSuggestedTag(_ tag: String, for assetID: UUID) async {
        await applyPatch(AssetBatchPatch(assetIDs: [assetID], dismissSuggestedTags: [tag]))
    }

    public func clearSuggestedTags(for ids: [UUID]) async {
        let allSuggestions = Array(Set(ids.compactMap { allAssetsByID[$0] }.flatMap(\.suggestedTags)))
        guard !allSuggestions.isEmpty else { return }
        await applyPatch(AssetBatchPatch(assetIDs: ids, dismissSuggestedTags: allSuggestions))
    }

    public func acceptAllSuggestedTags(for ids: [UUID]) async {
        let accepted = ids.compactMap { allAssetsByID[$0] }.flatMap(\.suggestedTags)
        if !accepted.isEmpty {
            recordRecentlyTouchedTags(accepted)
        }
        await applyPatch(AssetBatchPatch(assetIDs: ids, acceptSuggestedTags: true))
    }

    private func recordRecentlyTouchedTags(_ tags: [String]) {
        var next = recentlyTouchedTags
        var freq = tagUsageFrequency
        for raw in tags.reversed() {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            next.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
            next.insert(trimmed, at: 0)
            freq[trimmed.lowercased(), default: 0] += 1
        }
        if next.count > 60 {
            next = Array(next.prefix(60))
        }
        recentlyTouchedTags = next
        tagUsageFrequency = freq
        UserDefaults.standard.set(next, forKey: Self.recentTagsDefaultsKey)
        UserDefaults.standard.set(freq, forKey: Self.tagUsageFreqDefaultsKey)
        rebuildSidebarTagCaches()
    }

    private func sortTagCounts(_ tags: [TagCount]) -> [TagCount] {
        var recentRank: [String: Int] = [:]
        for (idx, tag) in recentlyTouchedTags.enumerated() {
            let key = tag.lowercased()
            if recentRank[key] == nil {
                recentRank[key] = idx
            }
        }
        return tags.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            let lr = recentRank[lhs.name.lowercased()]
            let rr = recentRank[rhs.name.lowercased()]
            switch (lr, rr) {
            case (let a?, let b?) where a != b:
                return a < b
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }

    public func togglePinOffline(ids: [UUID], pinned: Bool) async {
        await applyPatch(AssetBatchPatch(assetIDs: ids, pinnedOffline: pinned))
    }

    private func expandedStackAndTargetIDs(for ids: [UUID]) -> Set<UUID> {
        var expanded = Set(ids)
        var groupIDs = Set<UUID>()
        for id in ids {
            if let gid = allAssetsByID[id]?.richMetadata?.versionStack?.groupID {
                groupIDs.insert(gid)
            }
        }
        guard !groupIDs.isEmpty else { return expanded }
        for gid in groupIDs {
            if let siblings = cachedStackSiblingsByGroupID[gid] {
                for sibling in siblings {
                    expanded.insert(sibling.id)
                }
            }
        }
        if trashedAssetCount > 0 || assetDerivedCachesDirty {
            for asset in allAssetsByID.values {
                if let gid = asset.richMetadata?.versionStack?.groupID, groupIDs.contains(gid) {
                    expanded.insert(asset.id)
                }
            }
        }
        return expanded
    }

    public func trashAssets(_ ids: [UUID]) async {
        let preAffected = expandedStackAndTargetIDs(for: ids)
        guard await applyPatch(AssetBatchPatch(assetIDs: ids, isTrashed: true)) else { return }
        let allAffected = preAffected.union(expandedStackAndTargetIDs(for: ids))
        selectedAssetIDs.subtract(allAffected)
        cutAssetIDs.subtract(allAffected)
        copiedAssetIDs.removeAll { allAffected.contains($0) }
    }

    public func restoreAssets(_ ids: [UUID]) async {
        let preAffected = expandedStackAndTargetIDs(for: ids)
        guard await applyPatch(AssetBatchPatch(assetIDs: ids, isTrashed: false)) else { return }
        let allAffected = preAffected.union(expandedStackAndTargetIDs(for: ids))
        selectedAssetIDs.subtract(allAffected)
        cutAssetIDs.subtract(allAffected)
        copiedAssetIDs.removeAll { allAffected.contains($0) }
    }

    @discardableResult
    public func permanentlyDeleteAssets(_ ids: [UUID]) async -> PermanentDeleteResult? {
        guard !ids.isEmpty else { return PermanentDeleteResult() }
        do {
            let result = try await engine.permanentlyDeleteTrashedAssets(ids: ids)
            let deletedSet = Set(result.deletedIDs)
            if !deletedSet.isEmpty {
                stageAllAssetsForUpcomingRefresh {
                    for id in deletedSet {
                        allAssetsByID.removeValue(forKey: id)
                    }
                }
                thumbnailLoader.invalidate(assetIDs: Array(deletedSet))
                selectedAssetIDs.subtract(deletedSet)
                cutAssetIDs.subtract(deletedSet)
                copiedAssetIDs.removeAll { deletedSet.contains($0) }
            }
            if !deletedSet.isEmpty || result.skippedCount > 0 {
                await refreshAll()
            }
            return result
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    // MARK: - Inspector Intelligence & Quick Jump

    public func invalidateInspectorContext() {
        inspectorContextLoaded = false
    }

    public func refreshInspectorContext(for assetID: UUID?) {
        guard let assetID else {
            inspectorContextTask?.cancel()
            inspectorContextTask = nil
            inspectorContextAssetID = nil
            inspectorContextLoaded = false
            if !similarAssets.isEmpty { similarAssets = [] }
            if isLoadingSimilarAssets { isLoadingSimilarAssets = false }
            if suggestedFolder != nil { suggestedFolder = nil }
            return
        }
        if inspectorContextAssetID == assetID && (inspectorContextLoaded || isLoadingSimilarAssets) {
            return
        }
        inspectorContextTask?.cancel()
        inspectorContextAssetID = assetID
        inspectorContextLoaded = false
        isLoadingSimilarAssets = true
        inspectorContextTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled && self.inspectorContextAssetID == assetID {
                    self.isLoadingSimilarAssets = false
                }
            }
            do {
                // Coalesce rapid arrow-key / click scrubbing so we don't fire curator full-library scans per tap.
                try await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, self.inspectorContextAssetID == assetID else { return }
                async let sim = self.engine.similarAssets(to: assetID, limit: 8)
                async let suggestion = self.engine.suggestFolder(for: assetID)
                let (simRes, folderRes) = try await (sim, suggestion)
                guard !Task.isCancelled, self.inspectorContextAssetID == assetID else { return }
                if self.similarAssets != simRes {
                    self.similarAssets = simRes
                }
                if self.suggestedFolder != folderRes {
                    self.suggestedFolder = folderRes
                }
                self.inspectorContextLoaded = true
            } catch {
                // Non-fatal in inspector context
            }
        }
    }

    /// Resolves a dropped local file URL back to its existing `AssetRecord.id` if it points directly to
    /// Charkle's own `Originals/` or `Thumbnails/` cache file on disk, preventing accidental duplication.
    public func resolveInternalCachedAssetID(for url: URL) -> UUID? {
        guard let candidateID = CharkleDragIdentifiers.decodeInternalCacheAssetID(from: url),
              let asset = allAssetsByID[candidateID] else {
            return nil
        }
        let targetPath = url.standardizedFileURL.path
        if let orig = engine.cachedOriginalURL(for: asset)?.standardizedFileURL.path, orig == targetPath {
            return asset.id
        }
        for tier in [ThumbnailTier.preview1400, .grid520] {
            if let thumb = engine.cachedThumbnailURL(for: asset.id, tier: tier)?.standardizedFileURL.path, thumb == targetPath {
                return asset.id
            }
        }
        return nil
    }

    /// Synchronously resolves EXIF & AI generation metadata on Frame 0 (from DB, memory cache,
    /// or fast local file header read) so switching assets in the Inspector NEVER flashes or shifts cards.
    public func resolvedImageMetadata(for asset: AssetRecord) -> ExtractedImageMetadata {
        if asset.richMetadata?.photoExif != nil || asset.richMetadata?.aiGeneration != nil {
            return ExtractedImageMetadata(
                photoExif: asset.richMetadata?.photoExif,
                aiGeneration: asset.richMetadata?.aiGeneration
            )
        }
        if let cached = imageMetadataCache[asset.id] {
            return cached
        }
        guard asset.mediaKind == .image || asset.mediaKind == .animatedImage || asset.mediaKind == .designFile,
              asset.isLocalOriginalCached,
              let orig = engine.cachedOriginalURL(for: asset) else {
            return ExtractedImageMetadata()
        }
        let extracted = ImageMetadataExtractor.extract(from: orig)
        if imageMetadataCache.count >= 512 {
            imageMetadataCache.removeAll(keepingCapacity: true)
        }
        imageMetadataCache[asset.id] = extracted
        return extracted
    }

    /// Quietly persists already-extracted EXIF & AI prompt metadata into SQLite + FTS in the background
    /// without mutating visible UI arrays or causing layout shifts.
    public func hydrateImageMetadataIfNeeded(for assetID: UUID) async {
        guard metadataHydrationAttemptedIDs.insert(assetID).inserted else { return }
        guard let asset = allAssetsByID[assetID],
              asset.mediaKind == .image || asset.mediaKind == .animatedImage || asset.mediaKind == .designFile,
              asset.richMetadata?.photoExif == nil && asset.richMetadata?.aiGeneration == nil,
              asset.isLocalOriginalCached else {
            return
        }
        if let updated = try? await engine.hydrateImageMetadataIfNeeded(id: assetID) {
            imageMetadataCache[updated.id] = ExtractedImageMetadata(
                photoExif: updated.richMetadata?.photoExif,
                aiGeneration: updated.richMetadata?.aiGeneration
            )
            // EXIF/AI prompt hydration never alters folder counts, tags, or smart-folder rules.
            suppressDerivedAssetRebuild = true
            allAssetsByID[updated.id] = updated
            suppressDerivedAssetRebuild = false
        }
    }

    /// Lazily extracts `richMetadata.videoMetadata` for a selected legacy local video (or bookmark with a
    /// cached bound video) that predates spec extraction. `engine.fetchAsset(id:)` performs the AVFoundation
    /// probe off the main actor and persists the result once; this only mirrors it into the in-memory index.
    public func hydrateVideoMetadataIfNeeded(for assetID: UUID) async {
        guard let asset = allAssetsByID[assetID],
              !asset.isTrashed,
              asset.mediaKind == .video || asset.hasAttachedVideoFile,
              asset.isLocalOriginalCached,
              asset.richMetadata?.videoMetadata?.isEmpty != false else {
            return
        }
        let attemptKey = "\(assetID.uuidString)|\(asset.contentHash)"
        guard !videoMetadataHydrationAttemptedKeys.contains(attemptKey),
              videoMetadataHydrationInFlightIDs.insert(assetID).inserted else {
            return
        }
        defer { videoMetadataHydrationInFlightIDs.remove(assetID) }
        let fetched = try? await engine.fetchAsset(id: assetID)
        // A selection change cancels the inspector task before the engine persists anything; let the
        // next selection retry instead of marking this original as done for the whole session.
        guard !Task.isCancelled else { return }
        videoMetadataHydrationAttemptedKeys.insert(attemptKey)
        guard let updated = fetched,
              updated.richMetadata?.videoMetadata?.isEmpty == false,
              allAssetsByID[assetID] != nil else {
            return
        }
        // Spec hydration never alters folder counts, tags, or smart-folder rules.
        suppressDerivedAssetRebuild = true
        allAssetsByID[updated.id] = updated
        suppressDerivedAssetRebuild = false
    }

    public func analyzeLocally(ids: [UUID]) async {
        guard !ids.isEmpty else { return }
        do {
            let updated = try await engine.analyzeAssetsLocally(ids: ids)
            stageAllAssetsForUpcomingRefresh {
                for item in updated { allAssetsByID[item.id] = item }
            }
            await refreshAll()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func enrichWithCloudAI(ids: [UUID]) async {
        _ = await retagAssetsWithCloudAI(ids: ids)
    }

    public func cancelRetagging() {
        retagTask?.cancel()
        retagTask = nil
    }

    /// Re-runs Cloud AI tagging for the selected assets using the current monolingual language format
    /// and existing-tag merging rules, replacing old unaccepted `suggestedTags` while preserving confirmed `tags`.
    @discardableResult
    public func retagAssetsWithCloudAI(ids: [UUID]) async -> RetagBatchOutcome {
        var seen = Set<UUID>()
        let targets = ids.filter { id in
            guard seen.insert(id).inserted else { return false }
            return allAssetsByID[id]?.isTrashed != true
        }
        guard !targets.isEmpty else {
            return .finished(succeeded: 0, failed: 0, total: 0, firstError: nil)
        }

        let aiConfig = await engine.aiConfig()
        let tsConfig = await engine.typeSafeConfig()
        let hasTSKey = await engine.hasStoredTypeSafeKey()
        let canUseJevClosedSet = tsConfig.enabled && tsConfig.enableClosedSetTagging && hasTSKey
        guard aiConfig.provider != .disabled || canUseJevClosedSet else {
            return .aiDisabled
        }

        let needsAnyVLMDescription = aiConfig.provider != .disabled && targets.contains { id in
            let desc = allAssetsByID[id]?.aiDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return desc.isEmpty
        }
        let resolvedEngineLabel: String = {
            if canUseJevClosedSet {
                return needsAnyVLMDescription ? "Jev 闭集 + 云端描述" : "Jev 闭集打标"
            }
            return "云端 AI 打标"
        }()

        retagTask?.cancel()
        let batchID = UUID()
        activeRetagBatchID = batchID
        let task = Task<RetagBatchOutcome, Never> { @MainActor in
            let total = targets.count
            enrichingAssetIDs = Set(targets)
            enrichCompletedCount = 0
            enrichTotalCount = total
            enrichEngineLabel = resolvedEngineLabel
            defer {
                if activeRetagBatchID == batchID {
                    enrichingAssetIDs.removeAll()
                    enrichCompletedCount = 0
                    enrichTotalCount = 0
                    enrichEngineLabel = ""
                    retagTask = nil
                    activeRetagBatchID = nil
                }
            }

            let engine = self.engine
            // Jev System One closed-set decisions are lightweight and handle higher concurrency cleanly.
            let concurrency = min(canUseJevClosedSet ? 6 : 3, total)
            var succeeded = 0
            var failed = 0
            var firstError: String?

            await withTaskGroup(of: (UUID, Result<[AssetRecord], Error>).self) { group in
                var nextIndex = 0
                func enqueueNext() {
                    guard !Task.isCancelled, nextIndex < total else { return }
                    let assetID = targets[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        do {
                            let updated = try await engine.enrichAssetsWithCloudAI(ids: [assetID])
                            return (assetID, .success(updated))
                        } catch {
                            return (assetID, .failure(error))
                        }
                    }
                }

                for _ in 0..<concurrency {
                    enqueueNext()
                }

                while let (assetID, outcome) = await group.next() {
                    if activeRetagBatchID == batchID {
                        enrichingAssetIDs.remove(assetID)
                        enrichCompletedCount += 1
                    }
                    switch outcome {
                    case .success(let updated):
                        if !updated.isEmpty {
                            succeeded += updated.count
                            var nextAll = allAssetsByID
                            for item in updated {
                                nextAll[item.id] = item
                                if let idx = visibleAssetIndexByID[item.id], idx < assets.count, assets[idx].id == item.id {
                                    isUpdatingAssetsInPlace = true
                                    assets[idx] = item
                                    isUpdatingAssetsInPlace = false
                                }
                            }
                            stageAllAssetsForUpcomingRefresh {
                                allAssetsByID = nextAll
                            }
                        } else {
                            failed += 1
                        }
                    case .failure(let error):
                        if !(error is CancellationError) {
                            failed += 1
                            if firstError == nil {
                                firstError = error.localizedDescription
                            }
                            lastError = error.localizedDescription
                        }
                    }
                    enqueueNext()
                }
            }

            await refreshAll()

            if Task.isCancelled {
                return .cancelled(completed: succeeded, total: total)
            }
            return .finished(succeeded: succeeded, failed: failed, total: total, firstError: firstError)
        }
        retagTask = task
        return await task.value
    }

    public func extractSubjectPalette(for assetID: UUID, query: String? = nil) async -> Result<SubjectPaletteResult, Error> {
        do {
            let result = try await engine.extractSubjectPalette(assetID: assetID, query: query)
            allAssetsByID[result.updatedAsset.id] = result.updatedAsset
            await refreshAssets()
            return .success(result)
        } catch {
            lastError = error.localizedDescription
            return .failure(error)
        }
    }

    public func detectCleanContentBounds(for assetID: UUID) async -> Result<CleanBoundsResult, Error> {
        do {
            let result = try await engine.detectCleanContentBounds(assetID: assetID)
            return .success(result)
        } catch {
            lastError = error.localizedDescription
            return .failure(error)
        }
    }

    // MARK: - Unified Hybrid Semantic Search

    private func scheduleUnifiedSemanticEnhancement(
        query: String,
        requestedFilter: FilterCriteria,
        requestedSmartID: UUID?,
        assetsGen: UInt64,
        literalAssets: [AssetRecord],
        delayMilliseconds: Int
    ) {
        semanticEnhancementDelayTask?.cancel()
        semanticEnhancementDelayTask = nil
        semanticSearchTask?.cancel()
        semanticSearchTask = nil
        semanticSearchGeneration &+= 1
        let semGen = semanticSearchGeneration

        let runEnhancement: @MainActor () -> Void = { [weak self] in
            guard let self,
                  semGen == self.semanticSearchGeneration,
                  assetsGen == self.assetsRequestGeneration,
                  !self.isMinimalCaptureMode,
                  self.filter == requestedFilter,
                  self.activeSmartFolderID == requestedSmartID else {
                return
            }
            let task = Task<SemanticSearchReport?, Never> { @MainActor [weak self] in
                guard let self else { return nil }
                // Delay indicator slightly so fast local-only semantic fusion (~5ms) never flashes a 1-frame spinner.
                let spinnerTask = Task<Void, Never> { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(140))
                    guard !Task.isCancelled, let self, semGen == self.semanticSearchGeneration else { return }
                    self.isRunningSemanticSearch = true
                }
                defer {
                    spinnerTask.cancel()
                    if semGen == self.semanticSearchGeneration {
                        self.isRunningSemanticSearch = false
                        self.semanticSearchTask = nil
                    }
                }
                do {
                    let report = try await self.engine.semanticSearch(query: query, criteria: requestedFilter, limit: 80)
                    guard !Task.isCancelled,
                          semGen == self.semanticSearchGeneration,
                          assetsGen == self.assetsRequestGeneration,
                          !self.isMinimalCaptureMode,
                          self.filter == requestedFilter,
                          self.activeSmartFolderID == requestedSmartID else {
                        return nil
                    }
                    self.semanticSearchReport = report
                    let scopedSemantic = self.applyActiveSmartFolderIfNeeded(report.hits.map(\.asset))
                    let merged = SemanticSearchReport.mergeUnifiedAssets(
                        literal: literalAssets,
                        semantic: scopedSemantic,
                        prioritizeSemantic: report.usedTypeSafeJev || report.usedCloudEmbedding
                    )
                    self.applyCanonicalAssetsIfChanged(merged)
                    return report
                } catch {
                    if !Task.isCancelled && semGen == self.semanticSearchGeneration {
                        libraryStoreLogger.debug("Background semantic fusion skipped: \(error.localizedDescription, privacy: .public)")
                    }
                    return nil
                }
            }
            self.semanticSearchTask = task
        }

        if delayMilliseconds > 0 {
            semanticEnhancementDelayTask = Task<Void, Never> { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(delayMilliseconds))
                guard !Task.isCancelled, let self else { return }
                self.semanticEnhancementDelayTask = nil
                runEnhancement()
            }
        } else {
            runEnhancement()
        }
    }

    private func applyCanonicalAssetsIfChanged(_ list: [AssetRecord]) {
        var nextByID = allAssetsByID
        var changedAny = false
        for asset in list {
            if let existing = nextByID[asset.id], existing == asset {
                continue
            } else {
                nextByID[asset.id] = asset
                changedAny = true
            }
        }
        if changedAny {
            allAssetsByID = nextByID
        }
        let folded = foldVersionStacks(list, onlyTrashed: filter.onlyTrashed, criteria: filter)
        let canonical = canonicalizeAssetsAgainstCache(folded)
        if assets != canonical {
            assets = canonical
        }
    }

    @discardableResult
    public func runSemanticSearch(query: String? = nil) async -> SemanticSearchReport? {
        let resolvedQuery = (query ?? filter.searchQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolvedQuery.isEmpty else {
            await clearSemanticSearch()
            return nil
        }
        semanticEnhancementDelayTask?.cancel()
        semanticEnhancementDelayTask = nil
        semanticSearchTask?.cancel()
        semanticSearchGeneration &+= 1
        assetsRequestGeneration &+= 1
        let semGen = semanticSearchGeneration
        let assetsGen = assetsRequestGeneration
        var draftFilter = filter
        draftFilter.searchQuery = resolvedQuery
        let snapshotFilter = draftFilter
        let requestedSmartID = activeSmartFolderID
        let engine = self.engine

        isRunningSemanticSearch = true
        lastError = nil

        let task = Task<SemanticSearchReport?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            defer {
                if semGen == self.semanticSearchGeneration {
                    self.isRunningSemanticSearch = false
                    self.semanticSearchTask = nil
                }
            }
            do {
                async let literalFetched = (try? engine.fetchAssets(matching: snapshotFilter)) ?? []
                async let semanticReport = engine.semanticSearch(query: resolvedQuery, criteria: snapshotFilter, limit: 80)
                let (rawLiteral, report) = try await (literalFetched, semanticReport)
                guard !Task.isCancelled,
                      semGen == self.semanticSearchGeneration,
                      assetsGen == self.assetsRequestGeneration,
                      !self.isMinimalCaptureMode,
                      self.activeSmartFolderID == requestedSmartID else {
                    return nil
                }
                self.semanticSearchReport = report
                let scopedLiteral = self.applyActiveSmartFolderIfNeeded(rawLiteral)
                let scopedSemantic = self.applyActiveSmartFolderIfNeeded(report.hits.map(\.asset))
                let merged = SemanticSearchReport.mergeUnifiedAssets(
                    literal: scopedLiteral,
                    semantic: scopedSemantic,
                    prioritizeSemantic: report.usedTypeSafeJev || report.usedCloudEmbedding
                )
                self.applyCanonicalAssetsIfChanged(merged)
                return report
            } catch {
                if !Task.isCancelled && semGen == self.semanticSearchGeneration {
                    self.lastError = error.localizedDescription
                }
                return nil
            }
        }
        semanticSearchTask = task
        return await task.value
    }

    public func clearSemanticSearch() async {
        semanticSearchGeneration &+= 1
        semanticEnhancementDelayTask?.cancel()
        semanticEnhancementDelayTask = nil
        semanticSearchTask?.cancel()
        semanticSearchTask = nil
        isRunningSemanticSearch = false
        semanticSearchReport = nil
        await refreshAssets(semanticEnhancementDelayMs: nil)
    }

    // MARK: - Inbox Smart Batch Triage

    @discardableResult
    public func runInboxBatchTriage(assetIDs: [UUID] = [], maxCount: Int = 24) async -> [InboxTriageRecommendation]? {
        isRunningInboxTriage = true
        lastError = nil
        defer { isRunningInboxTriage = false }
        do {
            let recs = try await engine.batchTriageInbox(assetIDs: assetIDs, maxCount: maxCount)
            inboxTriageRecommendations = recs
            return recs
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    public func applyInboxTriageRecommendations(_ selected: [InboxTriageRecommendation]) async -> Int {
        var moved = 0
        var succeededIDs = Set<UUID>()
        var byFolder: [UUID: [UUID]] = [:]
        for rec in selected {
            guard let fid = rec.recommendedFolderID else { continue }
            byFolder[fid, default: []].append(rec.assetID)
        }
        for (folderID, ids) in byFolder {
            if await moveAssets(ids, toFolderID: folderID) {
                moved += ids.count
                succeededIDs.formUnion(ids)
            }
        }
        if !succeededIDs.isEmpty {
            inboxTriageRecommendations.removeAll { succeededIDs.contains($0.assetID) }
        }
        return moved
    }

    public func quickJump(query: String, limit: Int = 24) async -> [QuickJumpMatch] {
        (try? await engine.quickJump(query: query, limit: limit)) ?? []
    }

    public func resolveOriginalURL(for assetID: UUID) async -> URL? {
        try? await engine.originalURL(for: assetID)
    }

    /// Protects an asset's local original from cache eviction while it is being played.
    public func beginPlaybackLease(for assetID: UUID) async -> UUID {
        await engine.beginPlaybackLease(for: assetID)
    }

    public func endPlaybackLease(_ token: UUID) async {
        await engine.endPlaybackLease(token)
    }

    public func filterByColorHex(_ hex: String) async {
        filter.selectedColorHex = hex.uppercased()
        await refreshAssets()
    }

    // MARK: - Non-AI Multi-Media Smart Deduplication

    public func scanDuplicateAssets(
        scope: DeduplicationScanScope = .allActive,
        sensitivity: DeduplicationSensitivity = .balanced,
        mediaKinds: Set<MediaKind>? = nil,
        onProgress: (@Sendable (DeduplicationScanProgress) async -> Void)? = nil
    ) async -> DeduplicationScanReport? {
        lastError = nil
        do {
            return try await engine.scanDuplicateImages(
                scope: scope,
                sensitivity: sensitivity,
                mediaKinds: mediaKinds,
                onProgress: onProgress
            )
        } catch {
            lastError = error.localizedDescription
            libraryStoreLogger.error("Smart deduplication scan failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    public func resolveDuplicateGroups(
        _ plans: [DeduplicationResolutionPlan],
        disposal: DuplicateDisposalMode = .moveToTrash,
        mergeMetadata: Bool = true
    ) async -> DeduplicationCleanupResult? {
        guard !plans.isEmpty else { return nil }
        lastError = nil
        do {
            let result = try await engine.resolveDuplicateGroups(
                plans,
                disposal: disposal,
                mergeMetadata: mergeMetadata
            )
            let removedIDs = Set(plans.flatMap(\.removeAssetIDs))
            selectedAssetIDs.subtract(removedIDs)
            cutAssetIDs.subtract(removedIDs)
            if disposal == .permanentlyDelete {
                for id in removedIDs {
                    thumbnailLoader.invalidate(assetID: id)
                }
            }
            await refreshAll()
            return result
        } catch {
            lastError = error.localizedDescription
            libraryStoreLogger.error("Smart deduplication cleanup failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - Documents & Version Stack Operations

    /// Ingests external inputs while running `<150ms` Version Stack candidate detection on file drops;
    /// when matched, populates `coordinator.pendingVersionStackPrompt` without blocking ingestion.
    @discardableResult
    public func ingestAndDetectStackPrompt(
        _ inputs: [CaptureInput],
        targetFolderID: UUID?,
        targetBoardID: UUID? = nil,
        source: AppCoordinatorStore.PendingVersionStackPrompt.SourceSurface,
        coordinator: AppCoordinatorStore
    ) async -> [AssetRecord] {
        var preDetectedCandidate: VersionStackCandidate? = nil
        for input in inputs.reversed() {
            if case .fileURL(let url) = input,
               let cand = await detectVersionStackCandidate(for: url, targetFolderID: targetFolderID) {
                preDetectedCandidate = cand
                break
            }
        }

        let created = await ingest(inputs, targetFolderID: targetFolderID, targetBoardID: targetBoardID)
        guard let latestAsset = created.last else { return created }

        let postCandidate = await detectVersionStackCandidate(forAssetID: latestAsset.id)
        if let candidate = postCandidate ?? preDetectedCandidate,
           candidate.targetAssetID != latestAsset.id {
            coordinator.pendingVersionStackPrompt = AppCoordinatorStore.PendingVersionStackPrompt(
                ingestedAssetID: latestAsset.id,
                candidate: candidate,
                source: source
            )
        }
        return created
    }

    @discardableResult
    public func confirmPendingVersionStackPrompt(coordinator: AppCoordinatorStore) async -> Bool {
        guard let prompt = coordinator.pendingVersionStackPrompt else { return false }
        coordinator.pendingVersionStackPrompt = nil

        let editor = prompt.editorNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = prompt.changeNoteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetRef = prompt.candidate.existingStackExists
            ? prompt.candidate.targetGroupID
            : prompt.candidate.targetAssetID

        let updated = await manageVersionStack(
            .join(
                assetID: prompt.ingestedAssetID,
                targetAssetOrGroupID: targetRef,
                editorName: editor.isEmpty ? nil : editor,
                changeNote: note.isEmpty ? nil : note,
                versionLabel: prompt.candidate.suggestedVersionLabel,
                pinAsPrimary: false,
                adoptTargetFolder: true
            )
        )

        if let destFolderID = prompt.candidate.targetFolderID,
           allAssetsByID[prompt.ingestedAssetID]?.folderID != destFolderID {
            _ = await moveAssets([prompt.ingestedAssetID], toFolderID: destFolderID)
        }

        let folderSuffix: String = {
            if let fid = prompt.candidate.targetFolderID, let f = folder(byID: fid) {
                return "，已归入「\(f.name)」"
            }
            return ""
        }()
        coordinator.showToast(
            "已归入《\(prompt.candidate.targetTitle)》历史版本 (v\(prompt.candidate.nextVersionNumber))\(folderSuffix)",
            icon: "square.stack.3d.up.fill",
            tone: .success
        )
        return !updated.isEmpty || allAssetsByID[prompt.ingestedAssetID] != nil
    }

    public func dismissPendingVersionStackPrompt(coordinator: AppCoordinatorStore, announce: Bool = false) {
        guard coordinator.pendingVersionStackPrompt != nil else { return }
        coordinator.pendingVersionStackPrompt = nil
        if announce {
            coordinator.showToast("已作为独立素材保留", icon: "doc.badge.plus")
        }
    }

    public func detectVersionStackCandidate(for fileURL: URL, targetFolderID: UUID?) async -> VersionStackCandidate? {
        try? await engine.detectVersionStackCandidate(for: fileURL, targetFolderID: targetFolderID)
    }

    public func detectVersionStackCandidate(forAssetID assetID: UUID) async -> VersionStackCandidate? {
        try? await engine.detectVersionStackCandidate(forAssetID: assetID)
    }

    @discardableResult
    public func manageVersionStack(_ mutation: VersionStackMutation) async -> [AssetRecord] {
        await performVersionStackMutation(mutation) ?? []
    }

    /// Returns `nil` when the engine rejected the mutation (`lastError` is populated), so callers can
    /// distinguish a genuine failure from a successful no-op and never surface a false success toast.
    private func performVersionStackMutation(_ mutation: VersionStackMutation) async -> [AssetRecord]? {
        lastError = nil
        do {
            let updated = try await engine.manageVersionStack(mutation)
            if !updated.isEmpty {
                stageAllAssetsForUpcomingRefresh {
                    for item in updated {
                        allAssetsByID[item.id] = item
                    }
                }
            }
            await refreshAll()
            return updated
        } catch {
            lastError = error.localizedDescription
            libraryStoreLogger.error("manageVersionStack failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    @discardableResult
    public func mergeAssetsIntoVersionStack(
        _ ids: [UUID],
        targetAssetID: UUID? = nil,
        editorName: String? = nil,
        changeNote: String? = nil
    ) async -> [AssetRecord] {
        var uniqueIDs: [UUID] = []
        var seen = Set<UUID>()
        for id in ids where seen.insert(id).inserted {
            uniqueIDs.append(id)
        }
        guard uniqueIDs.count >= 2 else { return [] }

        if let targetID = targetAssetID,
           let existingGroupID = allAssetsByID[targetID]?.richMetadata?.versionStack?.groupID {
            var latestUpdated: [AssetRecord] = []
            for id in uniqueIDs where id != targetID {
                let res = await manageVersionStack(
                    .join(
                        assetID: id,
                        targetAssetOrGroupID: existingGroupID,
                        editorName: editorName,
                        changeNote: changeNote,
                        adoptTargetFolder: true
                    )
                )
                if !res.isEmpty { latestUpdated = res }
            }
            if let newPrimaryID = primaryVersionAsset(for: targetID)?.id {
                selectedAssetIDs = [newPrimaryID]
            }
            return latestUpdated
        }

        let res = await manageVersionStack(
            .create(
                assetIDs: uniqueIDs,
                primaryAssetID: targetAssetID,
                editorName: editorName,
                changeNote: changeNote
            )
        )
        if let anchorID = targetAssetID ?? uniqueIDs.last {
            let primaryID = primaryVersionAssetID(for: anchorID)
            selectedAssetIDs = [primaryID]
        }
        return res
    }

    /// Returns `false` when the engine failed; `lastError` then carries the reason for the failure toast.
    @discardableResult
    public func setPrimaryVersion(_ assetID: UUID) async -> Bool {
        let oldSiblings = Set(versionStackSiblings(for: assetID).map(\.id))
        let wasStackSelected = !selectedAssetIDs.isDisjoint(with: oldSiblings)
        guard await performVersionStackMutation(.setPrimary(assetID: assetID)) != nil else { return false }
        if wasStackSelected {
            selectedAssetIDs.subtract(oldSiblings)
            selectedAssetIDs.insert(assetID)
        }
        return true
    }

    /// Returns `false` when the engine failed; `lastError` then carries the reason for the failure toast.
    @discardableResult
    public func unstackVersion(_ assetID: UUID) async -> Bool {
        await performVersionStackMutation(.unstack(assetID: assetID)) != nil
    }

    @discardableResult
    public func updateVersionMetadata(
        assetID: UUID,
        versionLabel: String? = nil,
        editorName: String? = nil,
        changeNote: String? = nil
    ) async -> [AssetRecord] {
        await manageVersionStack(
            .updateMeta(
                assetID: assetID,
                versionLabel: versionLabel,
                editorName: editorName,
                changeNote: changeNote
            )
        )
    }

    public func readStructuredDocument(assetID: UUID) async throws -> StructuredDocumentPayload {
        try await engine.readStructuredDocument(assetID: assetID)
    }

    public func compareDocumentVersions(
        baseAssetID: UUID,
        targetAssetID: UUID,
        sheetName: String? = nil,
        primaryKeyCol: Int? = nil,
        useOCRIfScanned: Bool = false
    ) async throws -> DocumentComparisonReport {
        try await engine.compareDocumentVersions(
            baseAssetID: baseAssetID,
            targetAssetID: targetAssetID,
            sheetName: sheetName,
            primaryKeyCol: primaryKeyCol,
            useOCRIfScanned: useOCRIfScanned
        )
    }

    public func synthesizeDocumentVersion(
        baseAssetID: UUID,
        targetAssetID: UUID,
        preferTargetAsTemplate: Bool = true,
        decisions: [DocumentMergeDecision],
        editorName: String? = nil,
        changeNote: String? = nil
    ) async throws -> AssetRecord {
        let created = try await engine.synthesizeDocumentVersion(
            baseAssetID: baseAssetID,
            targetAssetID: targetAssetID,
            preferTargetAsTemplate: preferTargetAsTemplate,
            decisions: decisions,
            editorName: editorName,
            changeNote: changeNote
        )
        allAssetsByID[created.id] = created
        await refreshAll()
        return allAssetsByID[created.id] ?? created
    }
}
