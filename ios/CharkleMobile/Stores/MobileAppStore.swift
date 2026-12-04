import CharkleCore
import Foundation
import SwiftUI
import UIKit

enum MobileScope: Hashable, Sendable {
    case allItems
    case inbox
    case moodboardsHome
    case moodboard(UUID)
    case pinterest
    case recent
    case untagged
    case trash
    case folder(UUID)
    case smartFolder(UUID)
    case tag(String)
}

/// Deferred navigation target intercepted when leaving an active moodboard with unsaved edits (R1 / D2 / C3).
enum PendingMoodboardLeaveAction: Equatable {
    case popCompactBoard
    case selectScope(MobileScope)
    case openBoard(UUID)
    case revealAssetInLibrary(UUID, UUID)
    case filterByTag(String)
    case openSettingsRoute(MobileSettingsRoute)
    case navigateCompactScope(MobileScope)
}

/// Owns a single `UIApplication` background task so background moodboard flush and expiration handler
/// end it idempotently at most once (R1 / C3).
private final class MoodboardBackgroundTaskToken {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    func begin() {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "CharkleMoodboardFlush") { [self] in
            end()
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

struct MobileToast: Identifiable, Equatable {
    enum Tone {
        case info
        case success
        case warning
        case error
    }

    let id = UUID()
    let message: String
    let tone: Tone
    let lineLimit: Int?
    let actionTitle: String?
    let onAction: (() -> Void)?

    init(
        message: String,
        tone: Tone = .info,
        lineLimit: Int? = 2,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        self.message = message
        self.tone = tone
        self.lineLimit = lineLimit
        self.actionTitle = actionTitle
        self.onAction = onAction
    }

    static func == (lhs: MobileToast, rhs: MobileToast) -> Bool {
        lhs.id == rhs.id
            && lhs.message == rhs.message
            && lhs.tone == rhs.tone
            && lhs.lineLimit == rhs.lineLimit
            && lhs.actionTitle == rhs.actionTitle
    }
}

/// What a batch edit actually changed. `matchedRequestedIDs` are the requested IDs that still existed
/// (a version stack representative counts once even when its siblings moved with it).
struct AssetPatchOutcome {
    let updatedAssets: [AssetRecord]
    let requestedCount: Int
    let matchedRequestedIDs: [UUID]

    var matchedRequestedCount: Int { matchedRequestedIDs.count }
    var missingCount: Int { max(0, requestedCount - matchedRequestedCount) }
}

struct MobileTitleFileRename {
    let assetID: UUID
    let title: String
    let fileName: String
}

/// Owns the access granted by the picker or drop while the user decides and until the import finishes.
final class MobileLocalImportRequest {
    let fileCount: Int
    private let urls: [URL]
    private var accessedURLs: [URL]
    private var importFiles: (([URL], LocalImportMode) async -> Void)?

    init(urls: [URL], importFiles: @escaping ([URL], LocalImportMode) async -> Void) {
        self.urls = urls
        self.importFiles = importFiles
        fileCount = Set(urls.filter { $0.isFileURL && !PureRefCodec.isPureRefFileURL($0) }).count
        accessedURLs = urls.filter { $0.isFileURL && $0.startAccessingSecurityScopedResource() }
    }

    deinit {
        Self.stopAccessing(accessedURLs)
    }

    func run(_ mode: LocalImportMode) async {
        guard let importFiles else { return }
        self.importFiles = nil
        defer {
            Self.stopAccessing(accessedURLs)
            accessedURLs.removeAll()
        }
        await importFiles(urls, mode)
    }

    private nonisolated static func stopAccessing(_ urls: [URL]) {
        for url in urls {
            url.stopAccessingSecurityScopedResource()
        }
    }
}

/// Unified `@MainActor` store powering both iPadOS (`NavigationSplitView`) and iOS (`TabView`)
/// for Charkle's Capture + Browse/Search + Google Drive Bidirectional Sync MVP.
@Observable
final class MobileAppStore {
    let engine: any CharkleEngineProtocol
    let thumbnails: MobileThumbnailCache
    let pinterestController = PinterestExploreController()
    let quickstartHints = MobileQuickstartHintStore()
    private let authPresenter = GoogleAuthPresenter()

    // MARK: - Navigation & Library State
    var scope: MobileScope = .allItems {
        didSet {
            if case .folder(let folderID) = scope {
                recordFolderVisit(folderID)
            }
        }
    }
    var assets: [AssetRecord] = [] {
        didSet {
            assetsMutationVersion &+= 1
            if !suppressAssetIndexInvalidation {
                cachedVisibleAssetIndexByID = nil
            }
            if !suppressLiveAssetDirty {
                liveAssetIndexDirty = true
            }
        }
    }
    var inboxAssets: [AssetRecord] = [] {
        didSet {
            assetsMutationVersion &+= 1
            inboxMutationVersion &+= 1
            if !suppressAssetIndexInvalidation {
                cachedInboxAssetIndexByID = nil
            }
            if !suppressLiveAssetDirty {
                liveAssetIndexDirty = true
            }
        }
    }
    private(set) var unfoldedAssets: [AssetRecord] = [] {
        didSet {
            if !suppressAssetIndexInvalidation {
                cachedUnfoldedAssetIndexByID = nil
            }
            if !suppressLiveAssetDirty {
                liveAssetIndexDirty = true
            }
        }
    }
    private(set) var unfoldedInboxAssets: [AssetRecord] = [] {
        didSet {
            if !suppressAssetIndexInvalidation {
                cachedUnfoldedInboxIndexByID = nil
            }
            if !suppressLiveAssetDirty {
                liveAssetIndexDirty = true
            }
        }
    }
    private(set) var stackMembersByGroupID: [UUID: [AssetRecord]] = [:] {
        didSet {
            if !suppressLiveAssetDirty {
                liveAssetIndexDirty = true
            }
            if !suppressPrimaryIndexDirty {
                primaryByGroupIndexDirty = true
            }
        }
    }
    var pendingStackPrompts: [MobilePendingStackPrompt] = []
    var defaultGalleryLayoutMode: GalleryLayoutMode = .verticalMasonry
    var scopeLayoutOverrides: [String: GalleryLayoutMode] = [:]
    var compactBentoColumnOverride: Int? = nil
    var accentSource: MobileAccentSource = .studio
    var recentManualTagNames: [String] = []
    var tagUsageFrequency: [String: Int] = [:]
    var hiddenInspectorSections: Set<InspectorInfoSection> = InspectorInfoSection.defaultHiddenSections
    var collapsedInspectorSections: Set<InspectorInfoSection> = InspectorInfoSection.defaultCollapsedSections
    /// Inspector section order (local to this device); upgrades append new sections via `normalizedOrder`.
    var inspectorInfoSectionOrder: [InspectorInfoSection] = InspectorInfoSection.defaultOrder
    /// iPad inspector preview height (104–440 pt); `nil` follows the image's natural ratio.
    var inspectorPreviewHeight: CGFloat? = nil
    /// iPad sidebar group order (local to this device).
    var sidebarSectionOrder: [SidebarSectionID] = SidebarSectionID.defaultOrder
    /// Local custom gallery order (never synced, like macOS / Windows); new imports stay on top.
    var customAssetOrder: [UUID] = [] {
        didSet { customOrderVersion &+= 1 }
    }
    /// Drag-to-reorder mode for the gallery and compact list.
    var isReorderMode: Bool = false
    /// Folded, non-trashed library used as the baseline when reordering inside a filtered view.
    @ObservationIgnored
    var allActiveRepresentatives: [AssetRecord] = [] {
        didSet {
            if !suppressAssetIndexInvalidation {
                cachedActiveRepIndexByID = nil
            }
        }
    }
    /// Criteria the current `assets` were folded with, reused when lists are recomputed after hydration.
    @ObservationIgnored
    private var lastAppliedCriteria: FilterCriteria?
    @ObservationIgnored
    var videoMetadataHydrationAttemptedKeys: Set<String> = []
    @ObservationIgnored
    var videoMetadataHydrationTasks: [UUID: MobileVideoMetadataProbe] = [:]
    private(set) var recentFolderIDs: [UUID] = []
    var folders: [FolderRecord] = [] {
        didSet { rebuildFolderCaches() }
    }
    var smartFolders: [SmartFolderRecord] = []
    var boards: [MoodboardSummary] = []
    var tagCounts: [TagCount] = []
    var inboxCount: Int = 0
    /// Whole-library asset count (including trashed items), unaffected by current scope or search filters.
    private(set) var libraryAssetCount: Int = 0
    var isLoadingLibrary: Bool = false
    var isReloadingAssets: Bool = false
    var hasCompletedInitialLoad: Bool = false
    var hasBootstrapped: Bool = false

    private struct FilteredInboxCacheKey: Equatable {
        let inboxMutationVersion: UInt64
        let criteria: FilterCriteria
        let customOrderVersion: UInt64
    }

    @ObservationIgnored
    var assetsMutationVersion: UInt64 = 0
    @ObservationIgnored
    private var inboxMutationVersion: UInt64 = 0
    @ObservationIgnored
    private var customOrderVersion: UInt64 = 0
    @ObservationIgnored
    private var cachedFolderTree: [FolderHierarchyNode] = []
    @ObservationIgnored
    private var cachedFlattenedFolders: [FolderHierarchyNode] = []
    @ObservationIgnored
    private var cachedFolderByID: [UUID: FolderRecord] = [:]
    @ObservationIgnored
    private var cachedSubtreeIDsByFolderID: [UUID: Set<UUID>] = [:]
    @ObservationIgnored
    private var hasPublishedSharedFoldersSnapshot: Bool = false
    @ObservationIgnored
    private var cachedLiveAssetByID: [UUID: AssetRecord] = [:]
    @ObservationIgnored
    private var liveAssetIndexDirty: Bool = true
    @ObservationIgnored
    private var cachedPrimaryByGroupID: [UUID: AssetRecord] = [:]
    @ObservationIgnored
    private var primaryByGroupIndexDirty: Bool = true
    @ObservationIgnored
    private var cachedVisibleAssetIndexByID: [UUID: Int]? = nil
    @ObservationIgnored
    private var cachedInboxAssetIndexByID: [UUID: Int]? = nil
    @ObservationIgnored
    private var cachedUnfoldedAssetIndexByID: [UUID: Int]? = nil
    @ObservationIgnored
    private var cachedUnfoldedInboxIndexByID: [UUID: Int]? = nil
    @ObservationIgnored
    private var cachedActiveRepIndexByID: [UUID: Int]? = nil
    @ObservationIgnored
    private var suppressAssetIndexInvalidation: Bool = false
    @ObservationIgnored
    private var suppressLiveAssetDirty: Bool = false
    @ObservationIgnored
    private var suppressPrimaryIndexDirty: Bool = false
    @ObservationIgnored
    private var cachedFilteredInboxKey: FilteredInboxCacheKey? = nil
    @ObservationIgnored
    private var cachedFilteredInboxResult: [AssetRecord] = []
    @ObservationIgnored
    private var cacheStatsRefreshTask: Task<Void, Never>? = nil
    @ObservationIgnored
    private var reloadAssetsGeneration: UInt64 = 0
    @ObservationIgnored
    private var lastHandledPasteboardEnvelopeID: UUID? = nil
    @ObservationIgnored
    private var isDrainingShareCaptures: Bool = false
    @ObservationIgnored
    private let shareCaptureRetryPolicy = ShareCaptureRetryPolicy()
    @ObservationIgnored
    private var dismissedStackPromptAssetIDs: Set<UUID> = []

    /// Number of share capture items that reached `ShareCaptureRetryPolicy.maxAutoAttempts` (5)
    /// and remain preserved in place awaiting explicit user Retry / Discard in the gallery banner (D6).
    var exhaustedShareCaptureCount: Int = 0
    var isRetryingExhaustedShareCaptures: Bool = false

    // MARK: - Active Moodboard Save Guard & Leave Interception (R1 / D2 / C1-C3)
    var activeMoodboardID: UUID? = nil
    var activeMoodboardDraft: MoodboardDocument? = nil
    var moodboardSaveGuard = MoodboardSaveGuardState()
    var isMoodboardLeaveConfirmPresented: Bool = false
    var isFlushingMoodboardLeave: Bool = false
    var isManualMoodboardRetryInFlight: Bool = false

    @ObservationIgnored
    var pendingMoodboardLeaveAction: PendingMoodboardLeaveAction? = nil
    @ObservationIgnored
    private var pendingMoodboardLeaveExecutor: (() -> Void)? = nil
    @ObservationIgnored
    private var moodboardSessionToken = UUID()
    @ObservationIgnored
    private var moodboardDebounceTask: Task<Void, Never>? = nil
    @ObservationIgnored
    private var moodboardRetryTask: Task<Void, Never>? = nil
    @ObservationIgnored
    private var moodboardInFlightSaveTask: Task<Bool, Never>? = nil
    @ObservationIgnored
    private var isMoodboardAutoRetryPaused: Bool = false

    private static let defaultLayoutDefaultsKey = "com.charkle.mobile.defaultGalleryLayoutMode"
    private static let scopeLayoutDefaultsKey = "com.charkle.mobile.scopeGalleryLayoutOverrides"
    private static let compactColsDefaultsKey = "com.charkle.mobile.compactBentoColumnOverride"
    private static let accentSourceDefaultsKey = "com.charkle.mobile.accentSource"
    private static let recentTagsDefaultsKey = "com.charkle.mobile.recentManualTagNames"
    private static let tagFrequencyDefaultsKey = "com.charkle.mobile.tagUsageFrequency"
    private static let inspectorHiddenSectionsDefaultsKey = "com.charkle.mobile.inspectorHiddenSections"
    private static let inspectorCollapsedSectionsDefaultsKey = "com.charkle.mobile.inspectorCollapsedSections"
    private static let recentFoldersDefaultsKey = "com.charkle.mobile.recentFolderIDs"
    static let inspectorSectionOrderDefaultsKey = "com.charkle.mobile.inspectorInfoSectionOrder"
    static let inspectorPreviewHeightDefaultsKey = "com.charkle.mobile.inspectorPreviewHeight"
    static let sidebarSectionOrderDefaultsKey = "com.charkle.mobile.sidebarSectionOrder"
    static let customAssetOrderDefaultsKey = "com.charkle.mobile.customAssetOrder.v1"
    static let gallerySortOrderDefaultsKey = "com.charkle.mobile.gallerySortOrder.v1"

    // MARK: - Search & Filter State
    var criteria: FilterCriteria = FilterCriteria(includeSubfolders: true)
    var searchDebounceTask: Task<Void, Never>?
    var isRunningSemanticSearch: Bool = false
    var semanticSearchReport: SemanticSearchReport? = nil
    var quickJumpMatches: [QuickJumpMatch] = []
    var similarResults: [ScoredAsset] = []
    var isLoadingSimilar: Bool = false

    @ObservationIgnored
    private var colorToleranceDebounceTask: Task<Void, Never>?
    @ObservationIgnored
    private var semanticSearchGeneration: UInt64 = 0
    @ObservationIgnored
    private var semanticEnhancementDelayTask: Task<Void, Never>?
    @ObservationIgnored
    private var semanticSearchTask: Task<SemanticSearchReport?, Never>?
    @ObservationIgnored
    private var quickJumpTask: Task<Void, Never>?

    // MARK: - Selection & Detail State
    var selectedAssetID: UUID?
    var pendingRevealAssetID: UUID?
    var highlightedAssetID: UUID?
    var isMultiSelectMode: Bool = false
    var selectedAssetIDs: Set<UUID> = []
    var columnCountOverride: Int? = nil

    @ObservationIgnored
    private var highlightDismissTask: Task<Void, Never>?

    // MARK: - Sync & Storage State
    var syncConfig: DriveSyncConfig = DriveSyncConfig(mode: .directAPIWithGDirect)
    var syncStatus: SyncStatus = SyncStatus()
    var iCloudAvailability: ICloudDriveAvailability = ICloudDriveAvailability()
    var hasGoogleOAuthClient: Bool = false
    var hasWebDAVPassword: Bool = false
    var sharedFolders: [RemoteDriveFile] = []
    var isLoadingSharedFolders: Bool = false
    var isSigningInGoogle: Bool = false
    var isSyncing: Bool = false
    var lastSyncReport: SyncReport?
    var cacheStats: CacheStats = CacheStats()

    // MARK: - Video Playback & Downloaded Video Cache
    /// Shared Quick Look preferences (global mode, 8 per-format rules, auto-play). Local to this device.
    var quickLookPreferences: QuickLookPreviewPreferences = QuickLookPreviewPreferences() {
        didSet {
            guard quickLookPreferences != oldValue else { return }
            persistQuickLookPreferences()
        }
    }
    var downloadedVideoCacheItems: [DownloadedVideoCacheItem] = []
    var isManagingVideoCache: Bool = false
    /// Video platform sign-in state (cookies live only in this device's Keychain).
    var videoAuthStatuses: [VideoPlatformAccountStatus] = []
    var isUpdatingVideoAuth: Bool = false

    // MARK: - AI Tagging (TypeSafe Jev Closed-Set)
    var typeSafeConfig: TypeSafeExperimentalConfig = TypeSafeExperimentalConfig()
    var hasStoredTypeSafeKey: Bool = false
    var typeSafeModels: [TypeSafeModelInfo] = []
    var isTestingTypeSafe: Bool = false
    /// Whether a cloud vision provider is configured (the other path that can tag).
    var isCloudAIProviderEnabled: Bool = false
    var enrichingAssetIDs: Set<UUID> = []
    var enrichCompletedCount: Int = 0
    var enrichTotalCount: Int = 0
    var enrichEngineLabel: String = ""
    /// Set to ask the shell to open Settings at a route (e.g. a「去设置」toast action).
    var requestedSettingsRoute: MobileSettingsRoute?
    @ObservationIgnored
    var retagTask: Task<MobileRetagOutcome, Never>?
    @ObservationIgnored
    var activeRetagBatchID: UUID?
    static let quickLookPreferencesDefaultsKey = "com.charkle.mobile.quickLookPreviewPreferences"

    // MARK: - Subject Cutout
    var cutoutAssetIDs: Set<UUID> = []
    var cutoutCompletedCount = 0
    var cutoutTotalCount = 0
    var showsSubjectCutoutProgress = false
    var canCancelSubjectCutouts = false
    var isExtractingSubjectCutouts: Bool { !cutoutAssetIDs.isEmpty }
    @ObservationIgnored
    var subjectCutoutTask: Task<SubjectCutoutBatchOutcome, Never>?

    // MARK: - Capture & UI Feedback
    enum RenameFileWithTitle: String {
        case ask, always
    }

    private static let localImportModeDefaultsKey = "com.charkle.mobile.localImportMode"
    private static let renameFileWithTitleDefaultsKey = "com.charkle.mobile.renameFileWithTitle"
    private static let contentConflictMessage = "发现同步冲突，已把两个版本都保留在「历史版本」里"

    var localImportMode: LocalImportMode {
        didSet { UserDefaults.standard.set(localImportMode.rawValue, forKey: Self.localImportModeDefaultsKey) }
    }
    var renameFileWithTitle: RenameFileWithTitle {
        didSet { UserDefaults.standard.set(renameFileWithTitle.rawValue, forKey: Self.renameFileWithTitleDefaultsKey) }
    }
    var pendingDroppedImport: MobileLocalImportRequest?
    var pendingTitleFileRename: MobileTitleFileRename?
    var isIngesting: Bool = false
    var isExtractingSocialMedia: Bool = false
    var toast: MobileToast?
    @ObservationIgnored
    private var toastDismissTask: Task<Void, Never>?
    @ObservationIgnored
    private nonisolated(unsafe) var syncStatusObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var progressiveSyncObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var completeSyncObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var contentConflictObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var enrichObserver: NSObjectProtocol?
    @ObservationIgnored
    private var progressiveRefreshTask: Task<Void, Never>?
    @ObservationIgnored
    private static let syncDecoder = JSONDecoder()

    init(engine: any CharkleEngineProtocol) {
        self.engine = engine
        self.thumbnails = MobileThumbnailCache(engine: engine)
        let defaults = UserDefaults.standard
        self.localImportMode = defaults.string(forKey: Self.localImportModeDefaultsKey)
            .flatMap(LocalImportMode.init(rawValue:)) ?? .ask
        self.renameFileWithTitle = defaults.string(forKey: Self.renameFileWithTitleDefaultsKey)
            .flatMap(RenameFileWithTitle.init(rawValue:)) ?? .ask
        if let rawDefault = defaults.string(forKey: Self.defaultLayoutDefaultsKey),
           let parsed = GalleryLayoutMode(rawValue: rawDefault) {
            self.defaultGalleryLayoutMode = Self.normalizedMobileLayout(parsed)
        }
        if let rawDict = defaults.dictionary(forKey: Self.scopeLayoutDefaultsKey) as? [String: String] {
            var restored: [String: GalleryLayoutMode] = [:]
            for (k, v) in rawDict {
                if let parsed = GalleryLayoutMode(rawValue: v) {
                    restored[k] = Self.normalizedMobileLayout(parsed)
                }
            }
            self.scopeLayoutOverrides = restored
        }
        let savedCols = defaults.integer(forKey: Self.compactColsDefaultsKey)
        if savedCols == 1 || savedCols == 2 {
            self.compactBentoColumnOverride = savedCols
        }
        if let rawAccent = defaults.string(forKey: Self.accentSourceDefaultsKey),
           let parsedAccent = MobileAccentSource(rawValue: rawAccent) {
            self.accentSource = parsedAccent
        }
        if let savedRecent = defaults.stringArray(forKey: Self.recentTagsDefaultsKey) {
            self.recentManualTagNames = savedRecent
        }
        if let savedFreq = defaults.dictionary(forKey: Self.tagFrequencyDefaultsKey) as? [String: Int] {
            self.tagUsageFrequency = savedFreq
        }
        if let savedHidden = defaults.stringArray(forKey: Self.inspectorHiddenSectionsDefaultsKey) {
            self.hiddenInspectorSections = InspectorInfoSection.normalizedSectionSet(from: savedHidden)
        }
        if let savedCollapsed = defaults.stringArray(forKey: Self.inspectorCollapsedSectionsDefaultsKey) {
            self.collapsedInspectorSections = InspectorInfoSection.normalizedSectionSet(from: savedCollapsed)
        } else {
            self.collapsedInspectorSections = InspectorInfoSection.defaultCollapsedSections
        }
        if let savedRecentFolders = defaults.stringArray(forKey: Self.recentFoldersDefaultsKey) {
            self.recentFolderIDs = savedRecentFolders.compactMap(UUID.init(uuidString:))
        }
        if let savedOrder = defaults.stringArray(forKey: Self.inspectorSectionOrderDefaultsKey) {
            self.inspectorInfoSectionOrder = InspectorInfoSection.normalizedOrder(from: savedOrder)
        }
        if let savedHeight = defaults.object(forKey: Self.inspectorPreviewHeightDefaultsKey) as? Double {
            self.inspectorPreviewHeight = Self.clampedInspectorPreviewHeight(CGFloat(savedHeight))
        }
        if let savedOrder = defaults.stringArray(forKey: Self.customAssetOrderDefaultsKey) {
            self.customAssetOrder = CustomAssetOrderEngine.normalize(savedOrder.compactMap(UUID.init(uuidString:)))
        }
        if let rawSort = defaults.string(forKey: Self.gallerySortOrderDefaultsKey),
           let savedSort = CharkleCore.SortOrder(rawValue: rawSort), savedSort != .relevance {
            self.criteria.sortBy = savedSort
        }
        if let savedSidebar = defaults.stringArray(forKey: Self.sidebarSectionOrderDefaultsKey) {
            self.sidebarSectionOrder = SidebarSectionID.normalizedOrder(from: savedSidebar)
        }
        if let data = defaults.data(forKey: Self.quickLookPreferencesDefaultsKey),
           let decoded = try? JSONDecoder().decode(QuickLookPreviewPreferences.self, from: data) {
            self.quickLookPreferences = decoded
        }
        registerNotifications()
    }

    deinit {
        for observer in [syncStatusObserver, progressiveSyncObserver, completeSyncObserver, contentConflictObserver, enrichObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Derived Helpers

    var folderTree: [FolderHierarchyNode] {
        _ = folders
        return cachedFolderTree
    }

    var flattenedFolders: [FolderHierarchyNode] {
        _ = folders
        return cachedFlattenedFolders
    }

    func folder(byID id: UUID) -> FolderRecord? {
        _ = folders
        return cachedFolderByID[id]
    }

    private func rebuildFolderCaches() {
        let tree = FolderHierarchyNode.buildTree(from: folders)
        cachedFolderTree = tree
        var flat: [FolderHierarchyNode] = []
        flat.reserveCapacity(folders.count)
        func append(_ nodes: [FolderHierarchyNode]) {
            for node in nodes {
                flat.append(node)
                if !node.children.isEmpty {
                    append(node.children)
                }
            }
        }
        append(tree)
        cachedFlattenedFolders = flat

        var byID: [UUID: FolderRecord] = Dictionary(minimumCapacity: folders.count)
        var byParent: [UUID: [UUID]] = [:]
        for folder in folders {
            byID[folder.id] = folder
            if let pid = folder.parentID {
                byParent[pid, default: []].append(folder.id)
            }
        }
        cachedFolderByID = byID

        var subtrees: [UUID: Set<UUID>] = Dictionary(minimumCapacity: folders.count)
        for folder in folders {
            var seen: Set<UUID> = [folder.id]
            var queue: [UUID] = [folder.id]
            while let current = queue.popLast() {
                for child in byParent[current] ?? [] where seen.insert(child).inserted {
                    queue.append(child)
                }
            }
            subtrees[folder.id] = seen
        }
        cachedSubtreeIDsByFolderID = subtrees
    }

    private func ensureLiveAssetIndex() {
        guard liveAssetIndexDirty else { return }
        let estimated = max(assets.count, unfoldedAssets.count) + inboxAssets.count
        var map: [UUID: AssetRecord] = Dictionary(minimumCapacity: estimated)
        // Reverse precedence so `assets` > `unfoldedAssets` > `inboxAssets` > `unfoldedInboxAssets` > `stackMembersByGroupID`
        // matches the exact resolution order of the previous 5 sequential scans.
        for members in stackMembersByGroupID.values {
            for item in members {
                map[item.id] = item
            }
        }
        for item in unfoldedInboxAssets {
            map[item.id] = item
        }
        for item in inboxAssets {
            map[item.id] = item
        }
        for item in unfoldedAssets {
            map[item.id] = item
        }
        for item in assets {
            map[item.id] = item
        }
        cachedLiveAssetByID = map
        liveAssetIndexDirty = false
    }

    private func ensurePrimaryByGroupID() -> [UUID: AssetRecord] {
        guard primaryByGroupIndexDirty else { return cachedPrimaryByGroupID }
        var map: [UUID: AssetRecord] = Dictionary(minimumCapacity: stackMembersByGroupID.count)
        for (gid, members) in stackMembersByGroupID {
            if let primary = AssetVersionStackMetadata.resolvePrimaryAsset(in: members) {
                map[gid] = primary
            }
        }
        cachedPrimaryByGroupID = map
        primaryByGroupIndexDirty = false
        return map
    }

    private func visibleAssetIndex(for id: UUID) -> Int? {
        if cachedVisibleAssetIndexByID == nil {
            var map: [UUID: Int] = Dictionary(minimumCapacity: assets.count)
            for (idx, item) in assets.enumerated() where map[item.id] == nil {
                map[item.id] = idx
            }
            cachedVisibleAssetIndexByID = map
        }
        return cachedVisibleAssetIndexByID?[id]
    }

    private func inboxAssetIndex(for id: UUID) -> Int? {
        if cachedInboxAssetIndexByID == nil {
            var map: [UUID: Int] = Dictionary(minimumCapacity: inboxAssets.count)
            for (idx, item) in inboxAssets.enumerated() where map[item.id] == nil {
                map[item.id] = idx
            }
            cachedInboxAssetIndexByID = map
        }
        return cachedInboxAssetIndexByID?[id]
    }

    private func unfoldedAssetIndex(for id: UUID) -> Int? {
        if cachedUnfoldedAssetIndexByID == nil {
            var map: [UUID: Int] = Dictionary(minimumCapacity: unfoldedAssets.count)
            for (idx, item) in unfoldedAssets.enumerated() where map[item.id] == nil {
                map[item.id] = idx
            }
            cachedUnfoldedAssetIndexByID = map
        }
        return cachedUnfoldedAssetIndexByID?[id]
    }

    private func unfoldedInboxIndex(for id: UUID) -> Int? {
        if cachedUnfoldedInboxIndexByID == nil {
            var map: [UUID: Int] = Dictionary(minimumCapacity: unfoldedInboxAssets.count)
            for (idx, item) in unfoldedInboxAssets.enumerated() where map[item.id] == nil {
                map[item.id] = idx
            }
            cachedUnfoldedInboxIndexByID = map
        }
        return cachedUnfoldedInboxIndexByID?[id]
    }

    private func activeRepIndex(for id: UUID) -> Int? {
        if cachedActiveRepIndexByID == nil {
            var map: [UUID: Int] = Dictionary(minimumCapacity: allActiveRepresentatives.count)
            for (idx, item) in allActiveRepresentatives.enumerated() where map[item.id] == nil {
                map[item.id] = idx
            }
            cachedActiveRepIndexByID = map
        }
        return cachedActiveRepIndexByID?[id]
    }

    /// Instant O(1) live asset lookup across current library scope, Inbox, and all folded Version Stack siblings
    /// so Quick Look, Document Diff, and Inspector never display stale snapshots.
    func liveAsset(id: UUID) -> AssetRecord? {
        ensureLiveAssetIndex()
        return cachedLiveAssetByID[id]
    }

    private func hydrationRequiresRefold(previous: AssetRecord?, updated: AssetRecord) -> Bool {
        guard let previous else { return true }
        if previous.isTrashed != updated.isTrashed { return true }
        if previous.folderID != updated.folderID { return true }
        if previous.richMetadata?.versionStack != updated.richMetadata?.versionStack { return true }
        if case .smartFolder = scope { return true }
        let effective = lastAppliedCriteria ?? effectiveCriteria()
        if effective.minRating > 0 && previous.rating != updated.rating { return true }
        if effective.onlyPinnedOffline && previous.pinnedOffline != updated.pinnedOffline { return true }
        if (effective.onlyUntagged || !effective.tags.isEmpty) && previous.tags != updated.tags { return true }
        if let shape = effective.shape, previous.aspectShape != shape || updated.aspectShape != shape {
            if previous.aspectShape != updated.aspectShape { return true }
        }
        switch effective.sortBy {
        case .nameAsc:
            if previous.title != updated.title { return true }
        case .ratingDesc:
            if previous.rating != updated.rating { return true }
        case .fileSizeDesc:
            if previous.fileSizeBytes != updated.fileSizeBytes { return true }
        case .newest, .oldest, .custom, .relevance:
            if previous.createdAt != updated.createdAt { return true }
        }
        return false
    }

    func applyHydratedAsset(_ updated: AssetRecord) {
        let previous = liveAsset(id: updated.id)
        let needsRefold = hydrationRequiresRefold(previous: previous, updated: updated)

        suppressAssetIndexInvalidation = true
        suppressLiveAssetDirty = true
        defer {
            suppressAssetIndexInvalidation = false
            suppressLiveAssetDirty = false
        }

        var touchedUnfolded = false
        if let idx = unfoldedAssetIndex(for: updated.id), unfoldedAssets.indices.contains(idx) {
            unfoldedAssets[idx] = updated
            touchedUnfolded = true
        }
        if let idx = unfoldedInboxIndex(for: updated.id), unfoldedInboxAssets.indices.contains(idx) {
            unfoldedInboxAssets[idx] = updated
            touchedUnfolded = true
        }
        if let gid = updated.richMetadata?.versionStack?.groupID,
           var members = stackMembersByGroupID[gid],
           let mIdx = members.firstIndex(where: { $0.id == updated.id }) {
            members[mIdx] = updated
            let sorted = needsRefold ? AssetVersionStackMetadata.sortedVersions(members) : members
            suppressPrimaryIndexDirty = !needsRefold
            stackMembersByGroupID[gid] = sorted
            suppressPrimaryIndexDirty = false
            if !needsRefold, !primaryByGroupIndexDirty, cachedPrimaryByGroupID[gid]?.id == updated.id {
                cachedPrimaryByGroupID[gid] = updated
            }
        }
        if let idx = activeRepIndex(for: updated.id), allActiveRepresentatives.indices.contains(idx) {
            allActiveRepresentatives[idx] = updated
        }

        if touchedUnfolded && needsRefold {
            suppressAssetIndexInvalidation = false
            suppressLiveAssetDirty = false
            recomputeFoldedLists()
        } else {
            if let idx = visibleAssetIndex(for: updated.id), assets.indices.contains(idx) {
                assets[idx] = updated
            }
            if let idx = inboxAssetIndex(for: updated.id), inboxAssets.indices.contains(idx) {
                inboxAssets[idx] = updated
            }
            if !liveAssetIndexDirty {
                cachedLiveAssetByID[updated.id] = updated
            }
        }
    }

    // MARK: - Per-Destination Gallery Layout Memory & Version Stack Helpers

    static func normalizedMobileLayout(_ mode: GalleryLayoutMode) -> GalleryLayoutMode {
        mode == .compactList ? .compactList : .verticalMasonry
    }

    func scopeLayoutStorageKey(for targetScope: MobileScope) -> String? {
        switch targetScope {
        case .allItems: "allItems"
        case .inbox: "inbox"
        case .recent: "recent"
        case .untagged: "untagged"
        case .trash: "trash"
        case .folder(let id): "folder:\(id.uuidString)"
        case .smartFolder(let id): "smartFolder:\(id.uuidString)"
        case .tag(let tag): "tag:\(tag.lowercased())"
        case .moodboardsHome, .moodboard, .pinterest: nil
        }
    }

    var activeGalleryLayoutMode: GalleryLayoutMode {
        if let key = scopeLayoutStorageKey(for: scope),
           let override = scopeLayoutOverrides[key] {
            return Self.normalizedMobileLayout(override)
        }
        return Self.normalizedMobileLayout(defaultGalleryLayoutMode)
    }

    var hasScopeSpecificLayoutOverride: Bool {
        guard let key = scopeLayoutStorageKey(for: scope) else { return false }
        return scopeLayoutOverrides[key] != nil
    }

    func setGalleryLayoutMode(_ mode: GalleryLayoutMode, rememberForCurrentScope: Bool = true) {
        let normalized = Self.normalizedMobileLayout(mode)
        if rememberForCurrentScope, let key = scopeLayoutStorageKey(for: scope) {
            scopeLayoutOverrides[key] = normalized
            persistScopeLayoutOverrides()
        } else {
            defaultGalleryLayoutMode = normalized
            UserDefaults.standard.set(normalized.rawValue, forKey: Self.defaultLayoutDefaultsKey)
        }
    }

    func setDefaultGalleryLayoutMode(_ mode: GalleryLayoutMode) {
        let normalized = Self.normalizedMobileLayout(mode)
        defaultGalleryLayoutMode = normalized
        UserDefaults.standard.set(normalized.rawValue, forKey: Self.defaultLayoutDefaultsKey)
    }

    func resetPerFolderLayoutMemory() {
        scopeLayoutOverrides.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.scopeLayoutDefaultsKey)
        MobileHaptics.light()
        showToast("已重置各文件夹的独立视图记忆", tone: .info)
    }

    func setCompactBentoColumnOverride(_ cols: Int?) {
        let valid = (cols == 1 || cols == 2) ? cols : nil
        compactBentoColumnOverride = valid
        if let valid {
            UserDefaults.standard.set(valid, forKey: Self.compactColsDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.compactColsDefaultsKey)
        }
    }

    private func persistScopeLayoutOverrides() {
        let raw = scopeLayoutOverrides.mapValues(\.rawValue)
        UserDefaults.standard.set(raw, forKey: Self.scopeLayoutDefaultsKey)
    }

    /// Collapses assets sharing `richMetadata.versionStack.groupID` into a single displayed representative
    /// (`AssetVersionStackMetadata.resolvePrimaryAsset`, preferring `isPinnedPrimary`), preserving list sort order.
    static func foldVersionStacks(_ raw: [AssetRecord]) -> (folded: [AssetRecord], groups: [UUID: [AssetRecord]]) {
        guard !raw.isEmpty else { return ([], [:]) }
        var membersByGroup: [UUID: [AssetRecord]] = [:]
        for item in raw {
            if let gid = item.richMetadata?.versionStack?.groupID {
                membersByGroup[gid, default: []].append(item)
            }
        }
        guard !membersByGroup.isEmpty else { return (raw, [:]) }

        var sortedGroups: [UUID: [AssetRecord]] = [:]
        var representativeByGroup: [UUID: AssetRecord] = [:]
        for (gid, list) in membersByGroup {
            let sorted = AssetVersionStackMetadata.sortedVersions(list)
            sortedGroups[gid] = sorted
            if let primary = AssetVersionStackMetadata.resolvePrimaryAsset(in: sorted) {
                representativeByGroup[gid] = primary
            }
        }

        var emittedGroups = Set<UUID>()
        var folded: [AssetRecord] = []
        folded.reserveCapacity(raw.count)
        for item in raw {
            if let gid = item.richMetadata?.versionStack?.groupID {
                if emittedGroups.insert(gid).inserted, let rep = representativeByGroup[gid] {
                    folded.append(rep)
                }
            } else {
                folded.append(item)
            }
        }
        return (folded, sortedGroups)
    }

    private static func groupVersionStacks(_ raw: [AssetRecord]) -> [UUID: [AssetRecord]] {
        guard !raw.isEmpty else { return [:] }
        var membersByGroup: [UUID: [AssetRecord]] = [:]
        for item in raw {
            if let gid = item.richMetadata?.versionStack?.groupID {
                membersByGroup[gid, default: []].append(item)
            }
        }
        guard !membersByGroup.isEmpty else { return [:] }
        var sortedGroups: [UUID: [AssetRecord]] = Dictionary(minimumCapacity: membersByGroup.count)
        for (gid, list) in membersByGroup {
            sortedGroups[gid] = AssetVersionStackMetadata.sortedVersions(list)
        }
        return sortedGroups
    }

    private func folderSubtreeIDSet(rootID: UUID) -> Set<UUID> {
        cachedSubtreeIDsByFolderID[rootID] ?? [rootID]
    }

    private func isCompatibleWithActiveScope(_ candidate: AssetRecord) -> Bool {
        switch scope {
        case .trash:
            return candidate.isTrashed
        case .inbox:
            return !candidate.isTrashed && candidate.folderID == nil
        case .folder(let rootID):
            guard !candidate.isTrashed, let fid = candidate.folderID else { return false }
            return folderSubtreeIDSet(rootID: rootID).contains(fid)
        case .untagged:
            return !candidate.isTrashed && candidate.tags.allSatisfy(\.isEmpty)
        case .smartFolder(let smartID):
            guard !candidate.isTrashed,
                  let smart = smartFolders.first(where: { $0.id == smartID }) else { return false }
            return smart.rule.matches(candidate)
        case .allItems, .recent, .tag, .moodboardsHome, .moodboard, .pinterest:
            return !candidate.isTrashed
        }
    }

    /// Folds version stacks for display through Core's `AssetRecord.foldVersionStacks`, so a stack's global
    /// primary replaces the in-list version only when it also satisfies the active filters (a 视频 filter
    /// keeps the video-bookmark version instead of swapping in an image primary), then applies custom order.
    private func applyUnfoldedAssets(
        _ raw: [AssetRecord],
        criteria activeCriteria: FilterCriteria? = nil,
        appliesCustomOrder: Bool = true,
        mergeIntoStackLookup: Bool = true
    ) {
        unfoldedAssets = raw
        let effective = activeCriteria ?? lastAppliedCriteria ?? effectiveCriteria()
        lastAppliedCriteria = effective

        let resolvedFolded: [AssetRecord]
        if scope == .trash {
            let (folded, groups) = Self.foldVersionStacks(raw)
            if mergeIntoStackLookup && !groups.isEmpty {
                for (gid, members) in groups {
                    if let existing = stackMembersByGroupID[gid], existing.count > members.count {
                        var combinedByID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
                        for m in members { combinedByID[m.id] = m }
                        stackMembersByGroupID[gid] = AssetVersionStackMetadata.sortedVersions(Array(combinedByID.values))
                    } else {
                        stackMembersByGroupID[gid] = members
                    }
                }
            }
            resolvedFolded = folded
        } else {
            if mergeIntoStackLookup {
                let groups = Self.groupVersionStacks(raw)
                if !groups.isEmpty {
                    for (gid, members) in groups {
                        if let existing = stackMembersByGroupID[gid], existing.count > members.count {
                            var combinedByID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
                            for m in members { combinedByID[m.id] = m }
                            let merged = AssetVersionStackMetadata.sortedVersions(Array(combinedByID.values.filter { !$0.isTrashed }))
                            stackMembersByGroupID[gid] = merged
                        } else {
                            stackMembersByGroupID[gid] = members
                        }
                    }
                }
            }
            let cachedPrimaryByGroupID = ensurePrimaryByGroupID()
            let subtree: Set<UUID>? = {
                if case .folder(let rootID) = scope { return folderSubtreeIDSet(rootID: rootID) }
                return nil
            }()
            resolvedFolded = AssetRecord.foldVersionStacks(
                raw,
                criteria: effective,
                cachedPrimaryByGroupID: cachedPrimaryByGroupID,
                allowedFolderSubtreeIDs: subtree,
                additionalCompatibilityPredicate: { [weak self] candidate in
                    guard let self else { return true }
                    return self.isCompatibleWithActiveScope(candidate)
                        && Self.matchesInMemoryFilters(candidate, criteria: effective)
                }
            )
        }
        let ordered = appliesCustomOrder ? applyCustomOrderIfNeeded(resolvedFolded, sortBy: effective.sortBy) : resolvedFolded
        if assets != ordered {
            assets = ordered
        }
    }

    /// Filters Core's folded-primary check does not cover (rating, shape, tags, recency, pinned).
    static func matchesInMemoryFilters(_ candidate: AssetRecord, criteria: FilterCriteria) -> Bool {
        if criteria.minRating > 0 && candidate.rating < criteria.minRating { return false }
        if let shape = criteria.shape, candidate.aspectShape != shape { return false }
        if !criteria.tags.isEmpty && !criteria.tags.isSubset(of: Set(candidate.tags)) { return false }
        if criteria.onlyPinnedOffline && !candidate.pinnedOffline { return false }
        if let days = criteria.onlyRecentDays,
           candidate.createdAt < Date().addingTimeInterval(-Double(days) * 86_400) {
            return false
        }
        return true
    }

    /// Inbox grid: the unfiltered inbox narrowed by the current filters and sort (triage mode keeps the
    /// full inbox so the remaining count stays stable). Media kinds use `matchesMediaKindFilter`, so
    /// video bookmarks count as video exactly like the database query.
    var filteredInboxAssets: [AssetRecord] {
        _ = inboxAssets
        _ = customAssetOrder
        let filter = criteria
        let cacheKey = FilteredInboxCacheKey(
            inboxMutationVersion: inboxMutationVersion,
            criteria: filter,
            customOrderVersion: customOrderVersion
        )
        if filter.onlyRecentDays == nil, cachedFilteredInboxKey == cacheKey {
            return cachedFilteredInboxResult
        }

        let query = filter.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let colorTarget = filter.selectedColorHex.flatMap { hex -> LabColor? in
            let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : LabColor.fromHex(trimmed)
        }
        let tolerance = max(4.0, filter.colorTolerance)
        let narrowed = inboxAssets.filter { asset in
            if !filter.kinds.isEmpty && !asset.matchesMediaKindFilter(filter.kinds) { return false }
            guard Self.matchesInMemoryFilters(asset, criteria: filter) else { return false }
            if let colorTarget, !asset.dominantColors.contains(where: { $0.deltaE(to: colorTarget) <= tolerance }) {
                return false
            }
            if !query.isEmpty {
                let haystacks = [asset.title, asset.fileName, asset.notes, asset.ocrText ?? ""] + asset.tags
                guard haystacks.contains(where: { $0.localizedCaseInsensitiveContains(query) }) else { return false }
            }
            return true
        }
        let result: [AssetRecord]
        switch filter.sortBy {
        case .custom:
            result = applyCustomOrderIfNeeded(narrowed, sortBy: .custom)
        case .newest, .relevance:
            result = narrowed
        default:
            result = CustomAssetOrderEngine.sortByBuiltInOrder(narrowed, sortBy: filter.sortBy)
        }
        if filter.onlyRecentDays == nil {
            cachedFilteredInboxKey = cacheKey
            cachedFilteredInboxResult = result
        }
        return result
    }

    private func applyUnfoldedInboxAssets(_ raw: [AssetRecord], mergeIntoStackLookup: Bool = true) {
        unfoldedInboxAssets = raw
        let (folded, groups) = Self.foldVersionStacks(raw)
        if mergeIntoStackLookup && !groups.isEmpty {
            for (gid, members) in groups {
                if let existing = stackMembersByGroupID[gid] {
                    var combinedByID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
                    for m in members { combinedByID[m.id] = m }
                    stackMembersByGroupID[gid] = AssetVersionStackMetadata.sortedVersions(
                        Array(combinedByID.values.filter { !$0.isTrashed })
                    )
                } else {
                    stackMembersByGroupID[gid] = members
                }
            }
        }
        if inboxAssets != folded {
            inboxAssets = folded
        }
    }

    private func recomputeFoldedLists() {
        applyUnfoldedInboxAssets(unfoldedInboxAssets)
        applyUnfoldedAssets(unfoldedAssets)
    }

    func stackMembers(for asset: AssetRecord) -> [AssetRecord] {
        guard let gid = asset.richMetadata?.versionStack?.groupID else {
            return [asset]
        }
        if let members = stackMembersByGroupID[gid], !members.isEmpty {
            if members.contains(where: { $0.id == asset.id }) {
                return members
            }
            return AssetVersionStackMetadata.sortedVersions(members + [asset])
        }
        return [asset]
    }

    func stackMembers(groupID: UUID) -> [AssetRecord] {
        stackMembersByGroupID[groupID] ?? []
    }

    func primaryVersionAsset(for asset: AssetRecord) -> AssetRecord {
        let members = stackMembers(for: asset)
        return AssetVersionStackMetadata.resolvePrimaryAsset(in: members) ?? asset
    }

    func newerThanPrimaryCount(for asset: AssetRecord) -> Int {
        AssetVersionStackMetadata.newerThanPrimaryCount(in: stackMembers(for: asset))
    }

    /// Anti-Mis-Send Guarantee: resolves the canonical `isPinnedPrimary` version's original file URL
    /// (with clean human-readable `fileName` staging so sharing to WeChat iOS never sends an unreviewed draft
    /// or an opaque hash filename). Pass `preferExactAsset: true` ONLY when explicitly exporting a specific version.
    func shareableOriginalURL(for asset: AssetRecord, preferExactAsset: Bool = false) async -> URL? {
        let target = preferExactAsset ? asset : primaryVersionAsset(for: asset)
        let pendingNewer = preferExactAsset ? 0 : newerThanPrimaryCount(for: asset)

        let rawURL: URL?
        if let orig = try? await engine.originalURL(for: target.id) {
            rawURL = orig
        } else {
            rawURL = await engine.thumbnailURL(for: target.id, tier: .preview1400)
        }
        guard let sourceURL = rawURL else { return nil }

        let exportURL = Self.stageHumanReadableExportURL(sourceURL: sourceURL, desiredFileName: target.fileName) ?? sourceURL
        if pendingNewer > 0, let verTag = target.richMetadata?.versionStack?.displayVersionTag {
            showToast("已锁定发送主版本 \(verTag)（自动防误发未审草稿）", tone: .info)
        }
        return exportURL
    }

    nonisolated static func stageHumanReadableExportURL(sourceURL: URL, desiredFileName: String) -> URL? {
        let trimmed = desiredFileName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sourceURL }
        let ext = sourceURL.pathExtension
        let finalName: String
        if (trimmed as NSString).pathExtension.isEmpty && !ext.isEmpty {
            finalName = "\(trimmed).\(ext)"
        } else {
            finalName = trimmed
        }
        if sourceURL.lastPathComponent == finalName {
            return sourceURL
        }
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "CharkleShareExport", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appending(path: finalName, directoryHint: .notDirectory)
        try? FileManager.default.removeItem(at: dest)
        if (try? FileManager.default.linkItem(at: sourceURL, to: dest)) != nil {
            return dest
        }
        if (try? FileManager.default.copyItem(at: sourceURL, to: dest)) != nil {
            return dest
        }
        return sourceURL
    }

    var currentScopeTitle: String {
        switch scope {
        case .allItems: "全部素材"
        case .inbox: "收件箱"
        case .moodboardsHome: "情绪板"
        case .moodboard(let id): boards.first(where: { $0.id == id })?.title ?? "情绪板"
        case .pinterest: "Pinterest 空间"
        case .recent: "最近"
        case .untagged: "未打标"
        case .trash: "回收站"
        case .folder(let id): folder(byID: id)?.name ?? "文件夹"
        case .smartFolder(let id): smartFolders.first(where: { $0.id == id })?.name ?? "智能文件夹"
        case .tag(let tag): "#\(tag)"
        }
    }

    var activeFolderIDForCapture: UUID? {
        if case .folder(let id) = scope { return id }
        return nil
    }

    var isGoogleDriveSignedIn: Bool {
        if let acc = syncStatus.account,
           acc.source != "iCloud Drive",
           acc.source != "WebDAV",
           acc.source != "本地文件夹" {
            return true
        }
        return syncStatus.backendStatuses.contains {
            ($0.mode == .directAPIWithGDirect || $0.mode == .gdirectMount) && $0.account != nil
        }
    }

    var isGoogleDriveConnected: Bool {
        isGoogleDriveSignedIn && syncConfig.enabledBackends.contains {
            $0.mode == .directAPIWithGDirect || $0.mode == .gdirectMount
        }
    }

    var hasConnectedCloudBackend: Bool {
        for profile in syncConfig.enabledCloudBackends {
            switch profile.mode {
            case .directAPIWithGDirect, .gdirectMount:
                if isGoogleDriveSignedIn { return true }
            case .iCloudDrive:
                if !profile.iCloudCustomFolderPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || iCloudAvailability.hasAutomaticPath {
                    return true
                }
            case .webDAV:
                if !profile.webDAVServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
            case .localOnly:
                break
            }
        }
        return false
    }

    var hasActiveFilters: Bool {
        !criteria.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || criteria.hasActiveVisualFilters
            || !criteria.tags.isEmpty
    }

    // MARK: - Lifecycle & Pending Share Queue

    func bootstrap() async {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        await reloadAll()
        if let liveEngine = engine as? LiveCharkleEngine {
            Task(priority: .utility) { [weak self] in
                if await liveEngine.migrateOriginalsToReadableLayoutIfNeeded() > 0 {
                    await self?.reloadAll()
                }
            }
        }
        await loadSyncAndStorageState()
        await drainPendingShareCaptures()
        await drainPasteboardShareEnvelopeIfPresent()
        refreshExhaustedShareCaptureCount()

        if hasConnectedCloudBackend {
            await syncNow(quiet: true)
        }
    }

    func handleBecameActive() async {
        resumeMoodboardAutoRetryAndRetryIfNeeded()
        await drainPendingShareCaptures()
        await drainPasteboardShareEnvelopeIfPresent()
        refreshExhaustedShareCaptureCount()
        await refreshSyncStatus()
        if hasConnectedCloudBackend, !syncStatus.isSyncing {
            if let last = syncStatus.lastSyncedAt {
                if Date().timeIntervalSince(last) > 45 {
                    await syncNow(quiet: true)
                }
            } else {
                await syncNow(quiet: true)
            }
        }
    }

    func handleEnteredBackground() {
        flushActiveMoodboardForBackground()
    }

    func handleIncomingURL(_ url: URL) async {
        if url.isFileURL {
            if !hasBootstrapped {
                await bootstrap()
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            let tempDir = FileManager.default.temporaryDirectory
                .appending(path: "charkle-openin-\(UUID().uuidString)", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let cleanName = url.lastPathComponent.isEmpty ? "导入文档.bin" : url.lastPathComponent
            let stagedURL = tempDir.appending(path: cleanName)
            if (try? FileManager.default.copyItem(at: url, to: stagedURL)) != nil {
                _ = await ingestInputs([.fileURL(stagedURL)], targetFolderID: activeFolderIDForCapture)
            } else if let data = try? Data(contentsOf: url),
                      (try? data.write(to: stagedURL, options: .atomic)) != nil {
                _ = await ingestInputs([.fileURL(stagedURL)], targetFolderID: activeFolderIDForCapture)
            } else {
                showToast("无法读取外部传入的文件", tone: .error)
            }
            return
        }

        guard url.scheme?.lowercased() == MobileLibraryContainer.deepLinkScheme else { return }
        if !hasBootstrapped {
            await loadSyncAndStorageState()
        }
        let hasInlinePayloadParam = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .contains(where: { $0.name == "payload" }) == true
        if hasInlinePayloadParam {
            if let directPayloads = MobileLibraryContainer.decodeDeepLinkImportPayloads(from: url), !directPayloads.isEmpty {
                await ingestDirectSharePayloads(directPayloads, embeddedFiles: [:])
            } else {
                var report = ShareCaptureBatchReport(droppedPermanentCount: 1)
                report.recordFirstError("分享链接载荷无法解析")
                presentShareCaptureBatchReport(report)
            }
            return
        }
        if MobileLibraryContainer.deepLinkImportSource(from: url) == "pasteboard" {
            await drainPasteboardShareEnvelopeIfPresent()
        }
        await drainPendingShareCaptures()
        await reloadAll()
    }

    private enum SingleShareIngestResult {
        case succeeded([AssetRecord])
        case failed(ShareIngestItemFailureKind)
    }

    func refreshExhaustedShareCaptureCount() {
        let files = MobileLibraryContainer.listPendingCaptureFiles()
        var count = 0
        let decoder = JSONDecoder()
        for fileURL in files {
            guard let data = try? Data(contentsOf: fileURL),
                  let payload = try? decoder.decode(PendingSharePayload.self, from: data) else {
                continue
            }
            if shareCaptureRetryPolicy.isExhausted(attemptCount: payload.attemptCount) {
                count += 1
            }
        }
        exhaustedShareCaptureCount = count
    }

    private func drainPasteboardShareEnvelopeIfPresent() async {
        guard !isDrainingShareCaptures else { return }
        let pb = UIPasteboard.general
        let uti = MobileLibraryContainer.pasteboardShareTypeIdentifier
        // Inspect UTI metadata first without reading contents so resuming from other apps
        // never triggers a spurious iOS "Charkle would like to paste" permission banner.
        guard pb.contains(pasteboardTypes: [uti]),
              let rawData = pb.data(forPasteboardType: uti) else {
            return
        }
        guard let envelope = try? JSONDecoder().decode(PasteboardShareEnvelope.self, from: rawData) else {
            pb.setItems([], options: [:])
            var report = ShareCaptureBatchReport(droppedPermanentCount: 1)
            report.recordFirstError("剪贴板分享载荷已损坏或无法解析")
            presentShareCaptureBatchReport(report)
            return
        }
        guard envelope.id != lastHandledPasteboardEnvelopeID else { return }

        isDrainingShareCaptures = true
        defer { isDrainingShareCaptures = false }
        lastHandledPasteboardEnvelopeID = envelope.id

        // Stage retryable failures into local PendingCaptures/ before clearing the pasteboard.
        await ingestDirectSharePayloadsLocked(envelope.payloads, embeddedFiles: envelope.files)
        pb.setItems([], options: [:])
    }

    func drainPendingShareCaptures(includeExhausted: Bool = false) async {
        guard !isDrainingShareCaptures else { return }
        isDrainingShareCaptures = true
        defer { isDrainingShareCaptures = false }
        await drainPendingShareCapturesLocked(includeExhausted: includeExhausted)
    }

    private func drainPendingShareCapturesLocked(includeExhausted: Bool) async {
        let files = MobileLibraryContainer.listPendingCaptureFiles()
        guard !files.isEmpty else {
            exhaustedShareCaptureCount = 0
            return
        }

        let decoder = JSONDecoder()
        var report = ShareCaptureBatchReport()
        var runnableEntries: [(payload: PendingSharePayload, fileURL: URL, dir: URL)] = []

        for fileURL in files {
            let data: Data
            do {
                data = try Data(contentsOf: fileURL)
            } catch {
                // Transient read error: preserve file in place for next foreground retry.
                report.retainedAutoRetryCount += 1
                report.recordFirstError(error.localizedDescription)
                continue
            }

            let payload: PendingSharePayload
            do {
                payload = try decoder.decode(PendingSharePayload.self, from: data)
            } catch {
                // Corrupt queue JSON is permanent and unrecoverable: remove once and notify.
                MobileLibraryContainer.deletePendingCapture(fileURL: fileURL, stagedFileName: nil)
                report.droppedPermanentCount += 1
                report.recordFirstError("队列记录已损坏")
                continue
            }

            if !includeExhausted && shareCaptureRetryPolicy.isExhausted(attemptCount: payload.attemptCount) {
                // Exhausted items stay in place untouched until user taps Retry or Discard in the gallery banner.
                continue
            }
            runnableEntries.append((payload, fileURL, fileURL.deletingLastPathComponent()))
        }

        var allImported: [AssetRecord] = []
        if !runnableEntries.isEmpty {
            isIngesting = true
            showToast("正在导入系统分享内容…", tone: .info)
            defer { isIngesting = false }

            for entry in runnableEntries {
                let outcome = await ingestSingleSharePayload(
                    entry.payload,
                    stagedFilesDirectory: entry.dir,
                    embeddedFiles: [:]
                )
                switch outcome {
                case .succeeded(let created):
                    allImported.append(contentsOf: created)
                    report.succeededItemCount += 1
                    report.importedAssetCount += created.count
                    MobileLibraryContainer.deletePendingCapture(
                        fileURL: entry.fileURL,
                        stagedFileName: entry.payload.stagedFileName
                    )

                case .failed(let failureKind):
                    let disposition = shareCaptureRetryPolicy.evaluateFailure(
                        currentAttempts: entry.payload.attemptCount,
                        failure: failureKind
                    )
                    switch disposition {
                    case .keepForAutoRetry(let nextAttemptCount, let reason):
                        var updated = entry.payload
                        updated.attemptCount = nextAttemptCount
                        updated.lastAttemptAt = Date()
                        updated.lastError = reason
                        try? MobileLibraryContainer.updatePendingCapture(updated, at: entry.fileURL)
                        report.retainedAutoRetryCount += 1
                        report.recordFirstError(reason)

                    case .stopAutoRetryKeepInPlace(let nextAttemptCount, let reason):
                        var updated = entry.payload
                        updated.attemptCount = nextAttemptCount
                        updated.lastAttemptAt = Date()
                        updated.lastError = reason
                        try? MobileLibraryContainer.updatePendingCapture(updated, at: entry.fileURL)
                        report.newlyExhaustedCount += 1
                        report.recordFirstError(reason)

                    case .dropPermanent(let reason):
                        MobileLibraryContainer.deletePendingCapture(
                            fileURL: entry.fileURL,
                            stagedFileName: entry.payload.stagedFileName
                        )
                        report.droppedPermanentCount += 1
                        report.recordFirstError(reason)
                    }
                }
            }

            if !allImported.isEmpty {
                await reloadAll()
                await evaluateStackCandidates(for: allImported)
                if hasConnectedCloudBackend {
                    Task { await self.syncNow(quiet: true) }
                }
            }
        }

        refreshExhaustedShareCaptureCount()
        presentShareCaptureBatchReport(report)
    }

    private func ingestDirectSharePayloads(
        _ payloads: [PendingSharePayload],
        embeddedFiles: [String: Data]
    ) async {
        guard !payloads.isEmpty else { return }
        if isDrainingShareCaptures {
            // Avoid concurrent ingest collision: persist payloads to local PendingCaptures/ so they drain safely.
            for payload in payloads {
                let data = payload.stagedFileName.flatMap { embeddedFiles[$0] }
                _ = try? MobileLibraryContainer.stageFailedDirectPayload(payload, embeddedFileData: data)
            }
            return
        }
        isDrainingShareCaptures = true
        defer { isDrainingShareCaptures = false }
        await ingestDirectSharePayloadsLocked(payloads, embeddedFiles: embeddedFiles)
    }

    private func ingestDirectSharePayloadsLocked(
        _ payloads: [PendingSharePayload],
        embeddedFiles: [String: Data]
    ) async {
        guard !payloads.isEmpty else { return }
        isIngesting = true
        showToast("正在解析并导入分享内容…", tone: .info)
        defer { isIngesting = false }

        var report = ShareCaptureBatchReport()
        var allImported: [AssetRecord] = []

        for payload in payloads {
            let outcome = await ingestSingleSharePayload(
                payload,
                stagedFilesDirectory: nil,
                embeddedFiles: embeddedFiles
            )
            switch outcome {
            case .succeeded(let created):
                allImported.append(contentsOf: created)
                report.succeededItemCount += 1
                report.importedAssetCount += created.count

            case .failed(let failureKind):
                let disposition = shareCaptureRetryPolicy.evaluateFailure(
                    currentAttempts: payload.attemptCount,
                    failure: failureKind
                )
                switch disposition {
                case .keepForAutoRetry(let nextAttemptCount, let reason):
                    var updated = payload
                    updated.attemptCount = nextAttemptCount
                    updated.lastAttemptAt = Date()
                    updated.lastError = reason
                    let mediaData = payload.stagedFileName.flatMap { embeddedFiles[$0] }
                    _ = try? MobileLibraryContainer.stageFailedDirectPayload(updated, embeddedFileData: mediaData)
                    report.retainedAutoRetryCount += 1
                    report.recordFirstError(reason)

                case .stopAutoRetryKeepInPlace(let nextAttemptCount, let reason):
                    var updated = payload
                    updated.attemptCount = nextAttemptCount
                    updated.lastAttemptAt = Date()
                    updated.lastError = reason
                    let mediaData = payload.stagedFileName.flatMap { embeddedFiles[$0] }
                    _ = try? MobileLibraryContainer.stageFailedDirectPayload(updated, embeddedFileData: mediaData)
                    report.newlyExhaustedCount += 1
                    report.recordFirstError(reason)

                case .dropPermanent(let reason):
                    report.droppedPermanentCount += 1
                    report.recordFirstError(reason)
                }
            }
        }

        if !allImported.isEmpty {
            await reloadAll()
            await evaluateStackCandidates(for: allImported)
            if hasConnectedCloudBackend {
                Task { await self.syncNow(quiet: true) }
            }
        }

        refreshExhaustedShareCaptureCount()
        presentShareCaptureBatchReport(report)
    }

    func retryExhaustedShareCaptures() async {
        guard !isRetryingExhaustedShareCaptures, !isDrainingShareCaptures else { return }
        isRetryingExhaustedShareCaptures = true
        isDrainingShareCaptures = true
        defer {
            isDrainingShareCaptures = false
            isRetryingExhaustedShareCaptures = false
        }

        let files = MobileLibraryContainer.listPendingCaptureFiles()
        let decoder = JSONDecoder()
        for fileURL in files {
            guard let data = try? Data(contentsOf: fileURL),
                  var payload = try? decoder.decode(PendingSharePayload.self, from: data),
                  shareCaptureRetryPolicy.isExhausted(attemptCount: payload.attemptCount) else {
                continue
            }
            payload.attemptCount = 0
            payload.lastError = nil
            try? MobileLibraryContainer.updatePendingCapture(payload, at: fileURL)
        }

        await drainPendingShareCapturesLocked(includeExhausted: false)
    }

    func discardExhaustedShareCaptures() async {
        guard !isDrainingShareCaptures else { return }
        isDrainingShareCaptures = true
        defer { isDrainingShareCaptures = false }

        let files = MobileLibraryContainer.listPendingCaptureFiles()
        let decoder = JSONDecoder()
        var discardedCount = 0
        for fileURL in files {
            guard let data = try? Data(contentsOf: fileURL),
                  let payload = try? decoder.decode(PendingSharePayload.self, from: data),
                  shareCaptureRetryPolicy.isExhausted(attemptCount: payload.attemptCount) else {
                continue
            }
            MobileLibraryContainer.deletePendingCapture(
                fileURL: fileURL,
                stagedFileName: payload.stagedFileName
            )
            discardedCount += 1
        }

        refreshExhaustedShareCaptureCount()
        if discardedCount > 0 {
            MobileHaptics.light()
            showToast("已丢弃 \(discardedCount) 项未能导入的分享", tone: .info)
        }
    }

    private func presentShareCaptureBatchReport(_ report: ShareCaptureBatchReport) {
        guard let summary = report.summaryToast() else { return }
        switch summary.tone {
        case .success:
            MobileHaptics.success()
            showToast(summary.message, tone: .success, lineLimit: 3)
        case .warning:
            MobileHaptics.warning()
            showToast(summary.message, tone: .warning, lineLimit: 3)
        case .error:
            MobileHaptics.error()
            showToast(summary.message, tone: .error, lineLimit: 3)
        }
    }

    private func ingestSingleSharePayload(
        _ payload: PendingSharePayload,
        stagedFilesDirectory: URL?,
        embeddedFiles: [String: Data]
    ) async -> SingleShareIngestResult {
        var input: CaptureInput?
        var tempDirToCleanup: URL?
        defer {
            if let tempDirToCleanup {
                try? FileManager.default.removeItem(at: tempDirToCleanup)
            }
        }

        switch payload.kind {
        case .file:
            guard let name = payload.stagedFileName, !name.isEmpty else {
                return .failed(.permanent(reason: "暂存文件已丢失"))
            }
            let desiredFileName: String = {
                if let orig = payload.originalFileName?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !orig.isEmpty {
                    return orig.replacingOccurrences(of: "/", with: "-")
                }
                return name
            }()
            let tempSubdir = FileManager.default.temporaryDirectory
                .appending(path: "share-import-\(UUID().uuidString)", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: tempSubdir, withIntermediateDirectories: true)
            tempDirToCleanup = tempSubdir

            if let dir = stagedFilesDirectory {
                let candidate = dir.appending(path: name)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    let namedCopy = tempSubdir.appending(path: desiredFileName)
                    if (try? FileManager.default.copyItem(at: candidate, to: namedCopy)) != nil {
                        input = .fileURL(namedCopy)
                    } else {
                        input = .fileURL(candidate)
                    }
                }
            }
            if input == nil, let bytes = embeddedFiles[name] {
                let namedTempURL = tempSubdir.appending(path: desiredFileName)
                do {
                    try bytes.write(to: namedTempURL, options: .atomic)
                    input = .fileURL(namedTempURL)
                } catch {
                    return .failed(.retryable(reason: error.localizedDescription))
                }
            }
            if input == nil {
                return .failed(.permanent(reason: "暂存文件已丢失"))
            }

        case .webURL:
            guard let raw = payload.urlString?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  let parsed = WebURLParser.parse(raw) ?? URL(string: raw),
                  let scheme = parsed.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                return .failed(.permanent(reason: "分享内容为空或无法解析"))
            }
            input = .webURL(parsed, title: payload.title, notes: payload.notes)

        case .text:
            guard let text = payload.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                return .failed(.permanent(reason: "分享内容为空或无法解析"))
            }
            if let extracted = WebURLParser.extractWebURL(from: text) {
                input = .webURL(extracted, title: payload.title, notes: payload.notes ?? text)
            } else {
                input = .textSnippet(
                    title: payload.title ?? String(text.prefix(48)),
                    text: text,
                    sourceURL: payload.urlString
                )
            }
        }

        guard let input else {
            return .failed(.permanent(reason: "分享内容为空或无法解析"))
        }
        do {
            var imported = try await engine.ingest([input], targetFolderID: payload.targetFolderID, targetBoardID: nil)
            guard !imported.isEmpty else {
                return .failed(.retryable(reason: "未生成可入库的素材记录"))
            }
            if !payload.tags.isEmpty {
                // Asset is already committed; best-effort tag attachment must not fail the queue item or create duplicates.
                if let patched = try? await engine.updateAssets(
                    AssetBatchPatch(assetIDs: imported.map(\.id), addTags: payload.tags)
                ) {
                    imported = patched
                }
            }
            return .succeeded(imported)
        } catch {
            return .failed(.retryable(reason: error.localizedDescription))
        }
    }

    // MARK: - Reload & Filtering

    func selectScope(_ next: MobileScope) {
        guard scope != next else { return }
        scope = next
        isReloadingAssets = true
        semanticSearchGeneration &+= 1
        semanticEnhancementDelayTask?.cancel()
        semanticEnhancementDelayTask = nil
        semanticSearchTask?.cancel()
        semanticSearchTask = nil
        semanticSearchReport = nil
        isRunningSemanticSearch = false
        if isMultiSelectMode {
            isMultiSelectMode = false
            selectedAssetIDs.removeAll()
        }
        Task { await reloadAssets() }
    }

    func updateSearchQuery(_ query: String) {
        criteria.searchQuery = query
        searchDebounceTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        refreshQuickJump(for: trimmed)

        if trimmed.isEmpty {
            Task { await clearSemanticSearch() }
            return
        }

        // Stage 1: instant local FTS/tag/OCR/color results; Stage 2 automatically fuses hybrid semantic hits after a brief pause.
        searchDebounceTask = Task {
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            await reloadAssets(semanticEnhancementDelayMs: 300)
        }
    }

    func submitSearch() {
        searchDebounceTask?.cancel()
        let trimmed = criteria.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            if trimmed.isEmpty {
                await clearSemanticSearch()
            } else {
                await reloadAssets(semanticEnhancementDelayMs: 0)
            }
        }
    }

    func clearFilters() {
        criteria.searchQuery = ""
        criteria.clearVisualFilters()
        criteria.tags.removeAll()
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
        semanticSearchGeneration &+= 1
        semanticEnhancementDelayTask?.cancel()
        semanticEnhancementDelayTask = nil
        semanticSearchTask?.cancel()
        semanticSearchTask = nil
        semanticSearchReport = nil
        isRunningSemanticSearch = false
        quickJumpTask?.cancel()
        quickJumpMatches = []
        Task { await reloadAssets(semanticEnhancementDelayMs: nil) }
    }

    func toggleColorFilter(_ hex: String) {
        let normalized = MobileTheme.normalizedHex(hex) ?? hex.uppercased()
        if criteria.selectedColorHex?.caseInsensitiveCompare(normalized) == .orderedSame {
            setColorFilter(nil)
        } else {
            setColorFilter(normalized)
        }
    }

    func setColorFilter(_ hex: String?) {
        let normalized = hex.flatMap { MobileTheme.normalizedHex($0) ?? $0.uppercased() }
        guard criteria.selectedColorHex?.caseInsensitiveCompare(normalized ?? "") != .orderedSame || (criteria.selectedColorHex == nil) != (normalized == nil) else {
            return
        }
        criteria.selectedColorHex = normalized
        MobileHaptics.light()
        Task { await reloadAssets() }
    }

    func updateColorTolerance(_ value: Double) {
        let clamped = max(10, min(55, value))
        criteria.colorTolerance = clamped
        colorToleranceDebounceTask?.cancel()
        colorToleranceDebounceTask = Task {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            await reloadAssets()
        }
    }

    private func scheduleUnifiedSemanticEnhancement(
        query: String,
        snapshotCriteria: FilterCriteria,
        requestedScope: MobileScope,
        reloadGen: UInt64,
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
                  reloadGen == self.reloadAssetsGeneration,
                  self.scope == requestedScope else {
                return
            }
            let task = Task<SemanticSearchReport?, Never> { @MainActor [weak self] in
                guard let self else { return nil }
                // Avoid a 1-frame spinner blink on fast local-only bilingual/CIELAB fusion.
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
                    let report = try await self.engine.semanticSearch(
                        query: query,
                        criteria: snapshotCriteria,
                        limit: 80
                    )
                    guard !Task.isCancelled,
                          semGen == self.semanticSearchGeneration,
                          reloadGen == self.reloadAssetsGeneration,
                          self.scope == requestedScope else {
                        return nil
                    }
                    self.semanticSearchReport = report
                    let scopedSemantic = self.applyScopeSmartFolderIfNeeded(
                        report.hits.map(\.asset),
                        scope: requestedScope
                    )
                    let merged = SemanticSearchReport.mergeUnifiedAssets(
                        literal: literalAssets,
                        semantic: scopedSemantic,
                        prioritizeSemantic: report.usedTypeSafeJev || report.usedCloudEmbedding
                    )
                    self.applyUnfoldedAssets(merged, criteria: snapshotCriteria, appliesCustomOrder: false)
                    return report
                } catch {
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

    private func applyScopeSmartFolderIfNeeded(_ list: [AssetRecord], scope: MobileScope) -> [AssetRecord] {
        guard case .smartFolder(let smartID) = scope else { return list }
        guard let smart = smartFolders.first(where: { $0.id == smartID }) else { return [] }
        return list.filter { smart.rule.matches($0) }
    }

    @discardableResult
    func runSemanticSearch(query: String? = nil) async -> SemanticSearchReport? {
        let resolvedQuery = (query ?? criteria.searchQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolvedQuery.isEmpty else {
            await clearSemanticSearch()
            return nil
        }
        semanticEnhancementDelayTask?.cancel()
        semanticEnhancementDelayTask = nil
        semanticSearchTask?.cancel()
        semanticSearchGeneration &+= 1
        let semGen = semanticSearchGeneration
        var draftCriteria = effectiveCriteria()
        draftCriteria.searchQuery = resolvedQuery
        let snapshotCriteria = draftCriteria
        let requestedScope = scope
        let engine = self.engine

        isRunningSemanticSearch = true
        let task = Task<SemanticSearchReport?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            defer {
                if semGen == self.semanticSearchGeneration {
                    self.isRunningSemanticSearch = false
                    self.semanticSearchTask = nil
                }
            }
            do {
                async let literalFetched = (try? engine.fetchAssets(matching: snapshotCriteria)) ?? []
                async let semanticReport = engine.semanticSearch(
                    query: resolvedQuery,
                    criteria: snapshotCriteria,
                    limit: 80
                )
                let (rawLiteral, report) = try await (literalFetched, semanticReport)
                guard !Task.isCancelled, semGen == self.semanticSearchGeneration, self.scope == requestedScope else {
                    return nil
                }
                self.semanticSearchReport = report
                let scopedLiteral = self.applyScopeSmartFolderIfNeeded(rawLiteral, scope: requestedScope)
                let scopedSemantic = self.applyScopeSmartFolderIfNeeded(report.hits.map(\.asset), scope: requestedScope)
                let merged = SemanticSearchReport.mergeUnifiedAssets(
                    literal: scopedLiteral,
                    semantic: scopedSemantic,
                    prioritizeSemantic: report.usedTypeSafeJev || report.usedCloudEmbedding
                )
                self.applyUnfoldedAssets(merged, criteria: snapshotCriteria, appliesCustomOrder: false)
                return report
            } catch {
                return nil
            }
        }
        semanticSearchTask = task
        return await task.value
    }

    func clearSemanticSearch() async {
        semanticSearchGeneration &+= 1
        semanticEnhancementDelayTask?.cancel()
        semanticEnhancementDelayTask = nil
        semanticSearchTask?.cancel()
        semanticSearchTask = nil
        isRunningSemanticSearch = false
        semanticSearchReport = nil
        await reloadAssets(semanticEnhancementDelayMs: nil)
    }

    private func refreshQuickJump(for trimmedQuery: String) {
        quickJumpTask?.cancel()
        guard !trimmedQuery.isEmpty else {
            quickJumpMatches = []
            return
        }
        quickJumpTask = Task {
            try? await Task.sleep(for: .milliseconds(130))
            guard !Task.isCancelled else { return }
            let matches = (try? await engine.quickJump(query: trimmedQuery, limit: 12)) ?? []
            guard !Task.isCancelled else { return }
            // Keep folder, moodboard, and tag jump shortcuts (assets are already rendered in the masonry results)
            quickJumpMatches = matches.filter { $0.kind != .asset }
        }
    }

    func reloadAll() async {
        isLoadingLibrary = true
        defer {
            isLoadingLibrary = false
            hasCompletedInitialLoad = true
        }
        async let fetchedFolders = (try? engine.fetchFolders()) ?? []
        async let fetchedSmart = (try? engine.fetchSmartFolders()) ?? []
        async let fetchedBoards = (try? engine.fetchBoards()) ?? []
        async let fetchedTags = (try? engine.fetchTagCounts()) ?? []
        async let fetchedAllWithTrashed = (try? engine.fetchAssets(matching: FilterCriteria(includeSubfolders: true, includeTrashed: true))) ?? []

        let nextFolders = await fetchedFolders
        let foldersChanged = nextFolders != folders
        if foldersChanged {
            folders = nextFolders
        }
        let nextSmart = await fetchedSmart
        if nextSmart != smartFolders {
            smartFolders = nextSmart
        }
        let nextBoards = await fetchedBoards
        if nextBoards != boards {
            boards = nextBoards
        }
        let nextTags = await fetchedTags
        if nextTags != tagCounts {
            tagCounts = nextTags
        }

        let allFetched = await fetchedAllWithTrashed
        if libraryAssetCount != allFetched.count {
            libraryAssetCount = allFetched.count
        }
        quickstartHints.observeLibraryAssetCount(allFetched.count)

        let allActive = allFetched.filter { !$0.isTrashed }
        let (globalFolded, globalGroups) = Self.foldVersionStacks(allActive)
        stackMembersByGroupID = globalGroups
        handOffCustomOrderSlots(from: allActiveRepresentatives, to: globalFolded)
        allActiveRepresentatives = globalFolded

        // Derive Inbox directly from `allActive` (identical `createdAt DESC` order as `onlyInbox: true`),
        // skipping a second full SQLite fetch and a separate `inboxCount()` round-trip.
        let rawInbox = allActive.filter { $0.folderID == nil }
        applyUnfoldedInboxAssets(rawInbox, mergeIntoStackLookup: false)
        let nextInboxCount = inboxAssets.count
        if inboxCount != nextInboxCount {
            inboxCount = nextInboxCount
        }

        if foldersChanged || !hasPublishedSharedFoldersSnapshot {
            hasPublishedSharedFoldersSnapshot = true
            publishSharedFoldersSnapshot()
        }

        let requestedScope = scope
        let query = effectiveCriteria()
        if let derived = deriveScopedAssetsInMemory(from: allFetched, scope: requestedScope, criteria: query) {
            semanticEnhancementDelayTask?.cancel()
            semanticEnhancementDelayTask = nil
            semanticSearchTask?.cancel()
            semanticSearchTask = nil
            semanticSearchGeneration &+= 1
            isRunningSemanticSearch = false
            semanticSearchReport = nil
            reloadAssetsGeneration &+= 1
            applyUnfoldedAssets(
                derived,
                criteria: query,
                mergeIntoStackLookup: requestedScope == .trash
            )
        } else {
            await reloadAssets()
        }
    }

    /// Derives the active scope's unfolded asset list directly from the whole-library snapshot when neither
    /// full-text search nor Lab ΔE color matching is active, eliminating a redundant SQLite round-trip.
    private func deriveScopedAssetsInMemory(
        from allFetched: [AssetRecord],
        scope requestedScope: MobileScope,
        criteria query: FilterCriteria
    ) -> [AssetRecord]? {
        guard query.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              query.selectedColorHex == nil else {
            return nil
        }

        let allowedSubtree: Set<UUID>?
        if let folderID = query.folderID {
            allowedSubtree = query.includeSubfolders ? folderSubtreeIDSet(rootID: folderID) : [folderID]
        } else {
            allowedSubtree = nil
        }
        let recentCutoff: Date? = query.onlyRecentDays.map { days in
            Date().addingTimeInterval(-Double(max(0, days)) * 86_400)
        }

        var filtered: [AssetRecord] = []
        filtered.reserveCapacity(allFetched.count)
        for asset in allFetched {
            if query.onlyTrashed {
                guard asset.isTrashed else { continue }
            } else if !query.includeTrashed {
                guard !asset.isTrashed else { continue }
            }
            if query.onlyInbox {
                guard asset.folderID == nil && !asset.isTrashed else { continue }
            }
            if let allowedSubtree {
                guard let fid = asset.folderID, allowedSubtree.contains(fid) else { continue }
            }
            if let shape = query.shape, asset.aspectShape != shape { continue }
            if query.minRating > 0 && asset.rating < query.minRating { continue }
            if query.onlyPinnedOffline && !asset.pinnedOffline { continue }
            if let recentCutoff, asset.createdAt < recentCutoff { continue }
            if !query.kinds.isEmpty && !asset.matchesMediaKindFilter(query.kinds) { continue }
            if query.onlyUntagged && !asset.tags.allSatisfy(\.isEmpty) { continue }
            if !query.tags.isEmpty && !query.tags.isSubset(of: Set(asset.tags)) { continue }
            filtered.append(asset)
        }

        if case .smartFolder = requestedScope {
            filtered = applyScopeSmartFolderIfNeeded(filtered, scope: requestedScope)
        }

        switch query.sortBy {
        case .newest, .custom, .relevance:
            // `allFetched` is already ordered `createdAt DESC` by SQLite.
            return filtered
        case .oldest, .nameAsc, .ratingDesc, .fileSizeDesc:
            return CustomAssetOrderEngine.sortByBuiltInOrder(filtered, sortBy: query.sortBy)
        }
    }

    private func scheduleBackgroundCacheStatsRefresh() {
        cacheStatsRefreshTask?.cancel()
        cacheStatsRefreshTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let stats = await self.engine.cacheStats()
            guard !Task.isCancelled else { return }
            self.cacheStats = stats
        }
    }

    func reloadAssets(semanticEnhancementDelayMs: Int? = 300) async {
        semanticEnhancementDelayTask?.cancel()
        semanticEnhancementDelayTask = nil
        semanticSearchTask?.cancel()
        semanticSearchTask = nil
        semanticSearchGeneration &+= 1
        isRunningSemanticSearch = false
        semanticSearchReport = nil

        reloadAssetsGeneration &+= 1
        let gen = reloadAssetsGeneration
        let requestedScope = scope
        isReloadingAssets = true
        defer {
            if gen == reloadAssetsGeneration {
                isReloadingAssets = false
            }
        }
        var query = effectiveCriteria()
        let loaded: [AssetRecord]
        if case .smartFolder = requestedScope {
            query.folderID = nil
            query.onlyInbox = false
            query.onlyTrashed = false
            query.includeTrashed = false
            let all = (try? await engine.fetchAssets(matching: query)) ?? []
            loaded = applyScopeSmartFolderIfNeeded(all, scope: requestedScope)
        } else {
            loaded = (try? await engine.fetchAssets(matching: query)) ?? []
        }
        guard gen == reloadAssetsGeneration else { return }
        applyUnfoldedAssets(loaded, criteria: query)

        let trimmedQuery = query.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty, let delayMs = semanticEnhancementDelayMs {
            scheduleUnifiedSemanticEnhancement(
                query: trimmedQuery,
                snapshotCriteria: query,
                requestedScope: requestedScope,
                reloadGen: gen,
                literalAssets: loaded,
                delayMilliseconds: delayMs
            )
        }
    }

    private func effectiveCriteria() -> FilterCriteria {
        var c = criteria
        c.folderID = nil
        c.onlyInbox = false
        c.onlyUntagged = false
        c.onlyRecentDays = nil
        c.onlyTrashed = false
        c.includeTrashed = false

        switch scope {
        case .allItems, .moodboardsHome, .moodboard, .pinterest:
            break
        case .inbox:
            c.onlyInbox = true
        case .recent:
            c.onlyRecentDays = 14
        case .untagged:
            c.onlyUntagged = true
        case .trash:
            c.onlyTrashed = true
            c.includeTrashed = true
        case .folder(let id):
            c.folderID = id
            c.includeSubfolders = true
        case .smartFolder:
            break
        case .tag(let tag):
            c.tags.insert(tag)
        }
        return c
    }

    private func publishSharedFoldersSnapshot() {
        let summaries = flattenedFolders.map { node in
            SharedFolderSummary(
                id: node.folder.id,
                name: node.folder.name,
                depth: node.depth,
                colorHex: node.folder.colorHex
            )
        }
        Task(priority: .utility) {
            await Self.writeSharedFoldersSnapshotOffMain(summaries)
        }
    }

    @concurrent
    private static func writeSharedFoldersSnapshotOffMain(_ summaries: [SharedFolderSummary]) async {
        MobileLibraryContainer.saveSharedFoldersSnapshot(summaries)
    }

    // MARK: - Visual Similarity Search

    func loadSimilarAssets(for assetID: UUID) async {
        isLoadingSimilar = true
        defer { isLoadingSimilar = false }
        similarResults = (try? await engine.similarAssets(to: assetID, limit: 18)) ?? []
    }

    // MARK: - Capture (Photos / Files / URLs / Clipboard / Demo)

    func ingestInputs(
        _ inputs: [CaptureInput],
        targetFolderID: UUID? = nil,
        tags: [String] = [],
        autoExtractSocialMedia: Bool = false
    ) async -> [AssetRecord] {
        guard !inputs.isEmpty else { return [] }
        isIngesting = true
        let hasWebInput = inputs.contains {
            if case .webURL = $0 { return true }
            return false
        }
        if hasWebInput {
            showToast("正在解析并收藏链接…", tone: .info)
        }
        defer { isIngesting = false }

        do {
            let folder = targetFolderID ?? activeFolderIDForCapture
            let imported = try await engine.ingest(inputs, targetFolderID: folder, targetBoardID: nil)
            if !tags.isEmpty, !imported.isEmpty {
                _ = try? await engine.updateAssets(AssetBatchPatch(assetIDs: imported.map(\.id), addTags: tags))
            }

            let socialPostsWithMedia = imported.filter { asset in
                guard let post = asset.richMetadata?.socialPost else { return false }
                return !post.effectiveAttachments.isEmpty
            }
            // Never auto-download YouTube/Bilibili/Douyin videos on default bookmark (strictly on-demand when user taps save video)
            let autoExtractablePosts = socialPostsWithMedia.filter {
                !($0.richMetadata?.socialPost?.isZeroDownloadVideoBookmark ?? false)
            }

            if autoExtractSocialMedia && !autoExtractablePosts.isEmpty {
                var extractedTotal = 0
                for postAsset in autoExtractablePosts {
                    let extracted = await extractAllMediaFromSocialPost(postAsset: postAsset, quiet: true)
                    extractedTotal += extracted.count
                }
                await reloadAll()
                MobileHaptics.success()
                if extractedTotal > 0 {
                    showToast("已收藏社媒帖子并拆出 \(extractedTotal) 项独立素材", tone: .success)
                } else {
                    showToast("已收藏 \(imported.count) 项素材", tone: .success)
                }
            } else {
                await reloadAll()
                MobileHaptics.success()
                if imported.count == 1,
                   let firstSocial = imported.first,
                   let post = firstSocial.richMetadata?.socialPost,
                   (!post.effectiveAttachments.isEmpty || post.isZeroDownloadVideoBookmark) {
                    if post.isZeroDownloadVideoBookmark {
                        let summarySuffix = post.hasVideoSummaryContent ? "与摘要" : ""
                        showToast(
                            "已收藏\(post.platform.displayName)视频（含封面\(summarySuffix)）",
                            tone: .success,
                            actionTitle: "下载视频",
                            onAction: { [weak self] in
                                guard let self else { return }
                                Task {
                                    _ = await self.extractAllMediaFromSocialPost(postAsset: firstSocial)
                                }
                            }
                        )
                    } else {
                        let count = post.effectiveAttachments.count
                        showToast(
                            "已解析\(post.platform.displayName)\(post.platform.postNoun)（含 \(count) 项媒体）",
                            tone: .success,
                            actionTitle: "拆为独立素材",
                            onAction: { [weak self] in
                                guard let self else { return }
                                Task {
                                    _ = await self.extractAllMediaFromSocialPost(postAsset: firstSocial)
                                }
                            }
                        )
                    }
                } else if imported.count == 1,
                          let firstWeb = imported.first,
                          let web = firstWeb.richMetadata?.webPage,
                          !web.attachments.isEmpty {
                    showToast(
                        "已解析网页（含 \(web.attachments.count) 项可提取媒体）",
                        tone: .success,
                        actionTitle: "提取媒体",
                        onAction: { [weak self] in
                            guard let self else { return }
                            Task {
                                _ = await self.extractAllMediaFromLinkAsset(firstWeb)
                            }
                        }
                    )
                } else {
                    showToast("已收藏 \(imported.count) 项素材", tone: .success)
                }
            }

            await evaluateStackCandidates(for: imported)

            if hasConnectedCloudBackend {
                Task { await self.syncNow(quiet: true) }
            }
            return imported
        } catch {
            MobileHaptics.error()
            showToast("收藏失败：\(error.localizedDescription)", tone: .error)
            return []
        }
    }

    func captureFromPasteboard(targetFolderID: UUID? = nil) async -> Bool {
        let pb = UIPasteboard.general
        // Check non-prompting `has*` flags before reading values to avoid Universal Clipboard stalls
        // and duplicate iOS paste permission alerts when the clipboard holds only a URL/text string.
        if pb.hasImages, let image = pb.image, let data = image.jpegData(compressionQuality: 0.92) {
            let name = "剪贴板图片-\(Int(Date().timeIntervalSince1970)).jpg"
            let imported = await ingestInputs([.imageData(data, suggestedName: name, sourceURL: nil)], targetFolderID: targetFolderID)
            return !imported.isEmpty
        }
        if pb.hasURLs, let url = pb.url {
            let imported = await ingestInputs([.webURL(url, title: nil, notes: nil)], targetFolderID: targetFolderID)
            return !imported.isEmpty
        }
        if pb.hasStrings, let text = pb.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            if let extracted = WebURLParser.extractWebURL(from: text) {
                let extraNotes = text == extracted.absoluteString ? nil : text
                let imported = await ingestInputs([.webURL(extracted, title: nil, notes: extraNotes)], targetFolderID: targetFolderID)
                return !imported.isEmpty
            }
            let title = String(text.prefix(48))
            let imported = await ingestInputs([.textSnippet(title: title, text: text, sourceURL: nil)], targetFolderID: targetFolderID)
            return !imported.isEmpty
        }
        showToast("剪贴板里暂时没有图片或链接", tone: .warning)
        return false
    }

    func captureURLOrShareText(
        _ rawText: String,
        notes: String = "",
        tags: [String] = [],
        targetFolderID: UUID? = nil,
        autoExtractSocialMedia: Bool = false
    ) async -> Bool {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast("请先输入网页、小红书、抖音、X 或 GitHub 链接", tone: .warning)
            return false
        }
        let cleanedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let input: CaptureInput
        if let url = WebURLParser.parse(trimmed) ?? WebURLParser.extractWebURL(from: trimmed) {
            let extraNotes = cleanedNotes.isEmpty ? (trimmed == url.absoluteString ? nil : trimmed) : cleanedNotes
            input = .webURL(url, title: nil, notes: extraNotes)
        } else {
            input = .textSnippet(title: String(trimmed.prefix(48)), text: trimmed, sourceURL: nil)
        }
        let imported = await ingestInputs(
            [input],
            targetFolderID: targetFolderID,
            tags: tags,
            autoExtractSocialMedia: autoExtractSocialMedia
        )
        return !imported.isEmpty
    }

    // MARK: - Social Post Media Extraction (1:1 macOS Parity)

    /// Extracts a single photo/video/GIF attachment from a saved social post into a standalone library asset,
    /// preserving full originating post provenance (author, handle, body excerpt, platform tag, and source URL).
    /// Zero-download video bookmarks are bound back onto the bookmark itself (in-place), matching macOS.
    @discardableResult
    func extractMediaFromSocialPost(
        postAsset: AssetRecord,
        attachment: SocialMediaAttachment,
        index: Int,
        quiet: Bool = false,
        storagePolicy: VideoBookmarkStoragePolicy = .temporaryCache
    ) async -> AssetRecord? {
        guard let post = postAsset.richMetadata?.socialPost else {
            if !quiet {
                showToast("该媒体缺少有效的来源信息", tone: .warning)
            }
            return nil
        }

        let startedStandalone = !isExtractingSocialMedia
        if startedStandalone {
            isExtractingSocialMedia = true
        }
        defer {
            if startedStandalone {
                isExtractingSocialMedia = false
            }
        }

        if !quiet {
            if post.isZeroDownloadVideoBookmark {
                showToast("正在从\(post.platform.displayName)下载视频到本地…", tone: .info)
            } else {
                showToast("正在提取第 \(index + 1) 项\(attachment.kind.localizedLabel)…", tone: .info)
            }
        }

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
            let safeHandle = post.authorHandle.isEmpty ? "post" : post.authorHandle
            let baseName = "\(post.platform.displayName)-\(safeHandle)-\(kindTag)\(index + 1)"

            let created: [AssetRecord]
            if post.isZeroDownloadVideoBookmark {
                let videoFile = try await VideoPlatformResolver.downloadVideo(
                    for: post,
                    to: tempDir,
                    baseName: post.articleTitle ?? baseName
                )
                let bound = try await bindVideoFileToBookmark(
                    assetID: postAsset.id,
                    fileURL: videoFile,
                    storagePolicy: storagePolicy
                )
                if !quiet {
                    MobileHaptics.success()
                    showToast(Self.boundVideoToast(for: storagePolicy), tone: .success)
                    if hasConnectedCloudBackend {
                        Task { await self.syncNow(quiet: true) }
                    }
                }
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
                    if !quiet {
                        MobileHaptics.error()
                        showToast("无法下载该社媒视频，请检查网络或打开原链接查看", tone: .error)
                    }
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
                    if !quiet {
                        MobileHaptics.error()
                        showToast("无法下载该社媒图片，请检查网络或打开原链接查看", tone: .error)
                    }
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
                    : (post.authorHandle.hasPrefix("@") ? post.authorHandle : "@\(post.authorHandle)")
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

            if !quiet {
                await reloadAll()
                MobileHaptics.success()
                showToast("已保存为独立素材「\(finalAsset.title)」", tone: .success)
                if hasConnectedCloudBackend {
                    Task { await self.syncNow(quiet: true) }
                }
            }
            return finalAsset
        } catch {
            if !quiet {
                MobileHaptics.error()
                showToast(error.localizedDescription, tone: .error)
            }
            return nil
        }
    }

    /// Web bookmark videos are bound back onto the bookmark (in-place); images, GIFs and extra videos
    /// beyond the first are still extracted as standalone assets.
    @discardableResult
    func extractMediaFromWebPageAsset(
        webAsset: AssetRecord,
        attachment: SocialMediaAttachment,
        index: Int,
        quiet: Bool = false,
        bindVideoToBookmark: Bool = true,
        storagePolicy: VideoBookmarkStoragePolicy = .temporaryCache
    ) async -> AssetRecord? {
        guard let web = webAsset.richMetadata?.webPage else { return nil }
        let startedStandalone = !isExtractingSocialMedia
        if startedStandalone { isExtractingSocialMedia = true }
        defer { if startedStandalone { isExtractingSocialMedia = false } }

        if !quiet {
            showToast(attachment.kind == .video ? "正在下载网页视频…" : "正在提取网页图片…", tone: .info)
        }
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
                if bindVideoToBookmark && webAsset.mediaKind == .webBookmark && attachment.kind == .video {
                    let bound = try await bindVideoFileToBookmark(
                        assetID: webAsset.id,
                        fileURL: videoFile,
                        storagePolicy: storagePolicy
                    )
                    if !quiet {
                        MobileHaptics.success()
                        showToast(Self.boundVideoToast(for: storagePolicy), tone: .success)
                        if hasConnectedCloudBackend {
                            Task { await self.syncNow(quiet: true) }
                        }
                    }
                    return bound
                }
                created = try await engine.ingest([.fileURL(videoFile)], targetFolderID: webAsset.folderID, targetBoardID: nil)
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
                    if !quiet {
                        MobileHaptics.error()
                        showToast("无法下载该网页图片", tone: .error)
                    }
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
            if let site = web.siteName, !site.isEmpty { notesParts.append("来源网页：\(site)") }
            if let summary = web.summary, !summary.isEmpty { notesParts.append(summary) }
            if !pageURL.isEmpty { notesParts.append("原链接：\(pageURL)") }
            let title = attachment.kind == .video
                ? webAsset.title
                : "\(webAsset.title) \(attachment.kind.localizedLabel) #\(index + 1)"
            let patched = try await engine.updateAssets(
                AssetBatchPatch(
                    assetIDs: [standalone.id],
                    title: title,
                    notes: notesParts.joined(separator: "\n\n"),
                    sourceURL: pageURL.isEmpty ? nil : pageURL,
                    addTags: web.siteName.map { [$0] } ?? []
                )
            )
            let finalAsset = patched.first ?? standalone
            if !quiet {
                await reloadAll()
                MobileHaptics.success()
                showToast("已保存为独立素材「\(finalAsset.title)」", tone: .success)
                if hasConnectedCloudBackend {
                    Task { await self.syncNow(quiet: true) }
                }
            }
            return finalAsset
        } catch {
            if !quiet {
                MobileHaptics.error()
                showToast(error.localizedDescription, tone: .error)
            }
            return nil
        }
    }

    @discardableResult
    func updateAssetCoverImage(assetID: UUID, imageData: Data, timestampSeconds: Double? = nil) async -> AssetRecord? {
        do {
            let updated = try await engine.updateAssetCoverImage(id: assetID, imageData: imageData)
            if let idx = assets.firstIndex(where: { $0.id == updated.id }) {
                assets[idx] = updated
            }
            if let idx = inboxAssets.firstIndex(where: { $0.id == updated.id }) {
                inboxAssets[idx] = updated
            }
            thumbnails.invalidate(assetIDs: [updated.id])
            if let ts = timestampSeconds, ts > 0 {
                showToast("已将 \(VideoFrameCapture.formattedTimestamp(ts)) 画面设为素材封面", tone: .success)
            } else {
                showToast("已将当前画面设为素材封面", tone: .success)
            }
            if hasConnectedCloudBackend {
                Task { await self.syncNow(quiet: true) }
            }
            return updated
        } catch {
            showToast("更新封面失败：\(error.localizedDescription)", tone: .error)
            return nil
        }
    }

    @discardableResult
    func extractAllMediaFromLinkAsset(
        _ asset: AssetRecord,
        quiet: Bool = false,
        videoStoragePolicy: VideoBookmarkStoragePolicy = .temporaryCache
    ) async -> [AssetRecord] {
        if asset.richMetadata?.socialPost != nil {
            return await extractAllMediaFromSocialPost(postAsset: asset, quiet: quiet, videoStoragePolicy: videoStoragePolicy)
        }
        guard let web = asset.richMetadata?.webPage, !web.attachments.isEmpty else { return [] }
        let targets: [SocialMediaAttachment] = {
            let vids = web.attachments.filter { $0.kind == .video || $0.kind == .gif }
            return !vids.isEmpty ? vids : Array(web.attachments.prefix(8))
        }()
        let startedStandalone = !isExtractingSocialMedia
        if startedStandalone { isExtractingSocialMedia = true }
        defer { if startedStandalone { isExtractingSocialMedia = false } }
        if !quiet {
            showToast("正在提取 \(targets.count) 项网页媒体…", tone: .info)
        }
        var extracted: [AssetRecord] = []
        let bindIndex = asset.mediaKind == .webBookmark ? targets.firstIndex(where: { $0.kind == .video }) : nil
        for (idx, att) in targets.enumerated() {
            if let item = await extractMediaFromWebPageAsset(
                webAsset: asset,
                attachment: att,
                index: idx,
                quiet: true,
                bindVideoToBookmark: idx == bindIndex,
                storagePolicy: videoStoragePolicy
            ) {
                extracted.append(item)
            }
        }
        if !quiet {
            await reloadAll()
            if !extracted.isEmpty {
                MobileHaptics.success()
                showToast(
                    Self.extractionSummary(extracted, sourceID: asset.id, noun: "网页媒体", policy: videoStoragePolicy),
                    tone: .success
                )
                if hasConnectedCloudBackend {
                    Task { await self.syncNow(quiet: true) }
                }
            } else {
                MobileHaptics.error()
                showToast("未能从该网页提取到媒体文件", tone: .error)
            }
        }
        return extracted
    }

    /// Batch extracts media from multiple selected saved links (YouTube, Bilibili, X, Xiaohongshu, and rich webpages).
    @discardableResult
    func extractMediaFromSelectedLinks(_ ids: Set<UUID>) async -> Int {
        let lookup = Dictionary(uniqueKeysWithValues: (assets + inboxAssets).map { ($0.id, $0) })
        let targets = ids.compactMap { lookup[$0] }.filter(\.hasExtractableLinkMedia)
        guard !targets.isEmpty else {
            showToast("所选项目中没有可提取媒体的链接", tone: .warning)
            return 0
        }

        isExtractingSocialMedia = true
        defer { isExtractingSocialMedia = false }
        showToast("正在批量提取 \(targets.count) 个链接中的媒体…", tone: .info)

        var totalExtracted = 0
        var boundCount = 0
        var succeededLinks = 0
        for target in targets {
            let items = await extractAllMediaFromLinkAsset(target, quiet: true)
            if !items.isEmpty {
                let bound = items.filter { $0.id == target.id }.count
                boundCount += bound
                totalExtracted += items.count - bound
                succeededLinks += 1
            }
        }

        await reloadAll()
        if totalExtracted + boundCount > 0 {
            MobileHaptics.success()
            var parts: [String] = []
            if boundCount > 0 { parts.append("\(boundCount) 个视频已下载到原书签") }
            if totalExtracted > 0 { parts.append("\(totalExtracted) 项媒体保存为独立素材") }
            showToast("已处理 \(succeededLinks) 个链接：" + parts.joined(separator: "，"), tone: .success)
            if hasConnectedCloudBackend {
                Task { await self.syncNow(quiet: true) }
            }
        } else {
            MobileHaptics.error()
            showToast("未能从所选链接提取到媒体，请检查网络或平台限制", tone: .error)
        }
        return totalExtracted
    }

    /// Extracts all photo & video attachments from a saved social post into standalone assets.
    @discardableResult
    func extractAllMediaFromSocialPost(
        postAsset: AssetRecord,
        quiet: Bool = false,
        videoStoragePolicy: VideoBookmarkStoragePolicy = .temporaryCache
    ) async -> [AssetRecord] {
        guard let post = postAsset.richMetadata?.socialPost else { return [] }
        let items: [SocialMediaAttachment] = {
            let existing = post.effectiveAttachments
            if !existing.isEmpty { return existing }
            if post.isZeroDownloadVideoBookmark {
                return [SocialMediaAttachment(kind: .video, url: post.videoURL ?? post.originalURL, thumbnailURL: post.mediaThumbnailURLs.first)]
            }
            return []
        }()
        guard !items.isEmpty else {
            if !quiet {
                showToast("该社媒帖子没有可提取的图片或视频", tone: .warning)
            }
            return []
        }

        isExtractingSocialMedia = true
        defer { isExtractingSocialMedia = false }

        if !quiet {
            if post.isZeroDownloadVideoBookmark {
                showToast("正在从\(post.platform.displayName)下载视频到本地…", tone: .info)
            } else {
                showToast("正在提取 \(items.count) 项帖子媒体…", tone: .info)
            }
        }

        var extracted: [AssetRecord] = []
        for (idx, attachment) in items.enumerated() {
            if let asset = await extractMediaFromSocialPost(
                postAsset: postAsset,
                attachment: attachment,
                index: idx,
                quiet: true,
                storagePolicy: videoStoragePolicy
            ) {
                extracted.append(asset)
            }
        }

        if !quiet {
            await reloadAll()
            if !extracted.isEmpty {
                MobileHaptics.success()
                showToast(
                    post.isZeroDownloadVideoBookmark
                        ? Self.boundVideoToast(for: videoStoragePolicy)
                        : Self.extractionSummary(extracted, sourceID: postAsset.id, noun: "帖子媒体", policy: videoStoragePolicy),
                    tone: .success
                )
                if hasConnectedCloudBackend {
                    Task { await self.syncNow(quiet: true) }
                }
            } else {
                MobileHaptics.error()
                showToast("未能下载帖子媒体，请检查网络或打开原链接", tone: .error)
            }
        }
        return extracted
    }

    /// Receipt for a batch where the first video may have been bound in place and the rest extracted.
    static func extractionSummary(
        _ items: [AssetRecord],
        sourceID: UUID,
        noun: String,
        policy: VideoBookmarkStoragePolicy = .temporaryCache
    ) -> String {
        let bound = items.contains(where: { $0.id == sourceID })
        let standalone = items.count - (bound ? 1 : 0)
        switch (bound, standalone) {
        case (true, 0): return boundVideoToast(for: policy)
        case (true, _): return "视频已下载到原书签，另提取 \(standalone) 项\(noun)为独立素材"
        default: return "已提取 \(standalone) 项\(noun)为独立素材"
        }
    }

    // MARK: - Appearance, Tag Autocomplete History & Video Clips

    func setAccentSource(_ source: MobileAccentSource) {
        guard accentSource != source else { return }
        accentSource = source
        UserDefaults.standard.set(source.rawValue, forKey: Self.accentSourceDefaultsKey)
        MobileHaptics.selection()
    }

    var isInspectorVisibilityCustomized: Bool {
        hiddenInspectorSections != InspectorInfoSection.defaultHiddenSections
    }

    var isInspectorLayoutCustomized: Bool {
        isInspectorVisibilityCustomized
            || collapsedInspectorSections != InspectorInfoSection.defaultCollapsedSections
            || inspectorInfoSectionOrder != InspectorInfoSection.defaultOrder
            || inspectorPreviewHeight != nil
    }

    func isInspectorSectionHidden(_ section: InspectorInfoSection) -> Bool {
        hiddenInspectorSections.contains(section)
    }

    func setInspectorSectionHidden(_ section: InspectorInfoSection, hidden: Bool) {
        var next = hiddenInspectorSections
        if hidden {
            next.insert(section)
        } else {
            next.remove(section)
        }
        guard next != hiddenInspectorSections else { return }
        hiddenInspectorSections = next
        UserDefaults.standard.set(
            next.map(\.rawValue).sorted(),
            forKey: Self.inspectorHiddenSectionsDefaultsKey
        )
    }

    func toggleInspectorSectionHidden(_ section: InspectorInfoSection) {
        setInspectorSectionHidden(section, hidden: !isInspectorSectionHidden(section))
    }

    func isInspectorSectionCollapsed(_ section: InspectorInfoSection) -> Bool {
        collapsedInspectorSections.contains(section)
    }

    func setInspectorSectionCollapsed(_ section: InspectorInfoSection, collapsed: Bool) {
        var next = collapsedInspectorSections
        if collapsed {
            next.insert(section)
        } else {
            next.remove(section)
        }
        guard next != collapsedInspectorSections else { return }
        collapsedInspectorSections = next
        UserDefaults.standard.set(
            next.map(\.rawValue).sorted(),
            forKey: Self.inspectorCollapsedSectionsDefaultsKey
        )
    }

    func toggleInspectorSectionCollapsed(_ section: InspectorInfoSection) {
        setInspectorSectionCollapsed(section, collapsed: !isInspectorSectionCollapsed(section))
    }

    func expandAllInspectorSections() {
        guard !collapsedInspectorSections.isEmpty else { return }
        collapsedInspectorSections = []
        UserDefaults.standard.set([String](), forKey: Self.inspectorCollapsedSectionsDefaultsKey)
    }

    /// Restores order, visibility, collapse state and preview height together.
    func resetInspectorCustomization() {
        setInspectorSectionOrder(InspectorInfoSection.defaultOrder)
        setInspectorPreviewHeight(nil)
        hiddenInspectorSections = InspectorInfoSection.defaultHiddenSections
        collapsedInspectorSections = InspectorInfoSection.defaultCollapsedSections
        UserDefaults.standard.set(
            hiddenInspectorSections.map(\.rawValue).sorted(),
            forKey: Self.inspectorHiddenSectionsDefaultsKey
        )
        UserDefaults.standard.set(
            collapsedInspectorSections.map(\.rawValue).sorted(),
            forKey: Self.inspectorCollapsedSectionsDefaultsKey
        )
    }

    func recordFolderVisit(_ folderID: UUID) {
        var history = RecentFolderHistory(folderIDs: recentFolderIDs)
        history.recordVisit(folderID)
        guard history.folderIDs != recentFolderIDs else { return }
        recentFolderIDs = history.folderIDs
        UserDefaults.standard.set(history.folderIDs.map(\.uuidString), forKey: Self.recentFoldersDefaultsKey)
    }

    func nextRecentFolderTarget() -> UUID? {
        let validIDs = Set(folders.map(\.id))
        let activeFolderID: UUID? = if case .folder(let currentID) = scope { currentID } else { nil }
        return RecentFolderHistory(folderIDs: recentFolderIDs)
            .nextToggleTarget(activeFolderID: activeFolderID, validFolderIDs: validIDs)
    }

    private static func normalizedTagHistoryKey(_ raw: String) -> String {
        TagAutocomplete.cleanToken(raw)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func recordManualTagUsage(_ tags: [String]) {
        guard !tags.isEmpty else { return }
        var recent = recentManualTagNames
        var freq = tagUsageFrequency
        for raw in tags {
            let cleaned = TagAutocomplete.cleanToken(raw)
            guard !cleaned.isEmpty else { continue }
            let key = Self.normalizedTagHistoryKey(cleaned)
            guard !key.isEmpty else { continue }
            recent.removeAll { Self.normalizedTagHistoryKey($0) == key }
            recent.insert(cleaned, at: 0)
            freq[key, default: 0] += 1
        }
        if recent.count > 40 {
            recent = Array(recent.prefix(40))
        }
        recentManualTagNames = recent
        tagUsageFrequency = freq
        UserDefaults.standard.set(recent, forKey: Self.recentTagsDefaultsKey)
        UserDefaults.standard.set(freq, forKey: Self.tagFrequencyDefaultsKey)
    }

    @discardableResult
    func upsertVideoClipAnnotation(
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
            replaceCachedAsset(updated)
            MobileHaptics.success()
            showToast(input.id == nil ? "已添加视频片段标注" : "已更新片段标注", tone: .success)
            if hasConnectedCloudBackend {
                Task { await self.syncNow(quiet: true) }
            }
            return updated
        } catch {
            MobileHaptics.error()
            showToast("保存片段失败：\(error.localizedDescription)", tone: .error)
            return nil
        }
    }

    @discardableResult
    func deleteVideoClipAnnotation(assetID: UUID, clipID: UUID) async -> AssetRecord? {
        do {
            let updated = try await engine.deleteVideoClipAnnotation(assetID: assetID, clipID: clipID)
            replaceCachedAsset(updated)
            MobileHaptics.light()
            showToast("已删除片段标注", tone: .info)
            if hasConnectedCloudBackend {
                Task { await self.syncNow(quiet: true) }
            }
            return updated
        } catch {
            MobileHaptics.error()
            showToast("删除片段失败：\(error.localizedDescription)", tone: .error)
            return nil
        }
    }

    private func replaceCachedAsset(_ fresh: AssetRecord) {
        suppressAssetIndexInvalidation = true
        suppressLiveAssetDirty = true
        defer {
            suppressAssetIndexInvalidation = false
            suppressLiveAssetDirty = false
        }
        if let idx = visibleAssetIndex(for: fresh.id), assets.indices.contains(idx) {
            assets[idx] = fresh
        }
        if let idx = unfoldedAssetIndex(for: fresh.id), unfoldedAssets.indices.contains(idx) {
            unfoldedAssets[idx] = fresh
        }
        if let idx = inboxAssetIndex(for: fresh.id), inboxAssets.indices.contains(idx) {
            inboxAssets[idx] = fresh
        }
        if let idx = unfoldedInboxIndex(for: fresh.id), unfoldedInboxAssets.indices.contains(idx) {
            unfoldedInboxAssets[idx] = fresh
        }
        if let idx = activeRepIndex(for: fresh.id), allActiveRepresentatives.indices.contains(idx) {
            allActiveRepresentatives[idx] = fresh
        }
        if !liveAssetIndexDirty {
            cachedLiveAssetByID[fresh.id] = fresh
        }
    }

    // MARK: - Organize & Edit

    /// Static-message variant; see `patchAssets(_:successMessage:actionTitle:undo:)`.
    @discardableResult
    func patchAssets(
        _ patch: AssetBatchPatch,
        successToast: String? = nil,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) async -> AssetPatchOutcome? {
        await patchAssets(
            patch,
            successMessage: successToast.map { message in { _ in message } },
            actionTitle: actionTitle,
            undo: onAction.map { action in { _ in action() } }
        )
    }

    /// Applies a batch edit and reports what really happened (macOS `applyPatch` parity): an empty request
    /// or a result with none of the requested assets (deleted on another device) is a failure that refreshes
    /// the library; partial results are reported with the missing count, and undo receives only the IDs that
    /// were actually changed. Counts are per requested item, so moving one version stack counts as one.
    @discardableResult
    func patchAssets(
        _ patch: AssetBatchPatch,
        successMessage: ((AssetPatchOutcome) -> String)?,
        actionTitle: String? = nil,
        undo: ((AssetPatchOutcome) -> Void)? = nil
    ) async -> AssetPatchOutcome? {
        guard !patch.assetIDs.isEmpty else {
            showToast("没有可操作的素材", tone: .warning)
            return nil
        }
        let updated: [AssetRecord]
        do {
            updated = try await engine.updateAssets(patch)
        } catch {
            MobileHaptics.error()
            showToast("更新失败：\(error.localizedDescription)", tone: .error)
            return nil
        }
        let updatedByID = Dictionary(updated.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        var seenRequested = Set<UUID>()
        let matchedRequestedIDs = patch.assetIDs.filter { updatedByID[$0] != nil && seenRequested.insert($0).inserted }
        let outcome = AssetPatchOutcome(
            updatedAssets: updated,
            requestedCount: Set(patch.assetIDs).count,
            matchedRequestedIDs: matchedRequestedIDs
        )
        guard !matchedRequestedIDs.isEmpty else {
            MobileHaptics.error()
            showToast("素材已不存在，可能已在其他设备上删除", tone: .warning)
            await reloadAll()
            return nil
        }

        if !patch.addTags.isEmpty {
            recordManualTagUsage(patch.addTags)
        }
        if patch.isTrashed != nil {
            let affectedIDs = Set(updated.map(\.id)).union(patch.assetIDs)
            selectedAssetIDs.subtract(affectedIDs)
            if patch.isTrashed == true, let sel = selectedAssetID, affectedIDs.contains(sel) {
                selectedAssetID = nil
            }
        }
        for fresh in updatedByID.values {
            replaceCachedAsset(fresh)
        }
        if requiresFullReload(for: patch) || outcome.missingCount > 0 {
            await reloadAll()
        } else if patch.pinnedOffline != nil {
            scheduleBackgroundCacheStatsRefresh()
        }
        if let successMessage {
            var message = successMessage(outcome)
            if outcome.missingCount > 0 {
                message += "（另有 \(outcome.missingCount) 项已不存在）"
            }
            MobileHaptics.light()
            showToast(
                message,
                tone: .success,
                actionTitle: undo == nil ? nil : actionTitle,
                onAction: undo.map { handler in { handler(outcome) } }
            )
        }
        if hasConnectedCloudBackend {
            Task { await self.syncNow(quiet: true) }
        }
        return outcome
    }

    func renameOriginalFile(_ rename: MobileTitleFileRename) async -> AssetRecord? {
        do {
            guard let current = try await engine.fetchAsset(id: rename.assetID), current.title == rename.title else {
                return nil
            }
            let updated = try await engine.renameOriginalFile(assetID: rename.assetID, toTitle: rename.title)
            applyHydratedAsset(updated)
            if hasConnectedCloudBackend {
                Task { await self.syncNow(quiet: true) }
            }
            return updated
        } catch {
            showToast("无法重命名文件：\(error.localizedDescription)", tone: .warning)
            return nil
        }
    }

    private func requiresFullReload(for patch: AssetBatchPatch) -> Bool {
        if patch.folderAssignment != .unchanged { return true }
        if patch.isTrashed != nil { return true }
        if !patch.addTags.isEmpty || !patch.removeTags.isEmpty || patch.acceptSuggestedTags { return true }
        if case .smartFolder = scope { return true }
        if patch.rating != nil && (criteria.minRating > 0 || criteria.sortBy == .ratingDesc) { return true }
        if patch.pinnedOffline != nil && criteria.onlyPinnedOffline { return true }
        if patch.title != nil && (criteria.sortBy == .nameAsc || !criteria.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            return true
        }
        if patch.notes != nil && !criteria.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }

    /// Permanently deletes trashed assets through the Core trash-only guard and reports real C4/C5 outcomes.
    @discardableResult
    func permanentlyDelete(ids: [UUID]) async -> Bool {
        var seen = Set<UUID>()
        let uniqueIDs = ids.filter { seen.insert($0).inserted }
        guard !uniqueIDs.isEmpty else {
            showToast("没有可删除的素材", tone: .warning)
            return false
        }
        let result: PermanentDeleteResult
        do {
            result = try await engine.permanentlyDeleteTrashedAssets(ids: uniqueIDs)
        } catch {
            MobileHaptics.error()
            showToast("彻底删除失败：\(error.localizedDescription)", tone: .error)
            return false
        }
        guard result.deletedCount > 0 else {
            if result.skippedCount > 0 {
                showToast("所选素材已不在回收站，未删除", tone: .warning)
            }
            await reloadAll()
            return false
        }
        let deletedSet = Set(result.deletedIDs)
        selectedAssetIDs.subtract(deletedSet)
        if let sel = selectedAssetID, deletedSet.contains(sel) {
            selectedAssetID = nil
        }
        // Reload first so a deleted stack primary hands its slot to the surviving version, then drop only deleted IDs.
        await reloadAll()
        removeFromCustomOrder(deletedSet)
        MobileHaptics.warning()
        if result.skippedCount > 0 {
            showToast("已彻底删除 \(result.deletedCount) 项素材，\(result.skippedCount) 项已不在回收站，未删除", tone: .warning)
        } else {
            showToast("已彻底删除 \(result.deletedCount) 项素材", tone: .success)
        }
        if hasConnectedCloudBackend {
            Task { await self.syncNow(quiet: true) }
        }
        return true
    }

    func createFolder(name: String, parentID: UUID? = nil, colorHex: String? = nil) async {
        do {
            let folder = try await engine.createFolder(name: name, parentID: parentID)
            if let colorHex {
                _ = try? await engine.updateFolderAppearance(id: folder.id, colorHex: colorHex, customSymbol: nil)
            }
            await reloadAll()
            MobileHaptics.success()
            showToast("已创建文件夹「\(folder.name)」", tone: .success)
            if hasConnectedCloudBackend {
                Task { await self.syncNow(quiet: true) }
            }
        } catch {
            showToast("创建文件夹失败：\(error.localizedDescription)", tone: .error)
        }
    }

    /// Leaves the deleted folder (or any of its subfolders) only after the delete succeeded.
    @discardableResult
    func deleteFolder(id: UUID) async -> Bool {
        let removedSubtree = folderSubtreeIDSet(rootID: id)
        do {
            try await engine.deleteFolder(id: id)
        } catch {
            MobileHaptics.error()
            showToast("删除文件夹失败：\(error.localizedDescription)", tone: .error)
            return false
        }
        if case .folder(let current) = scope, removedSubtree.contains(current) {
            scope = .allItems
        }
        await reloadAll()
        showToast("已删除文件夹，素材已移回收件箱", tone: .info)
        if hasConnectedCloudBackend {
            Task { await self.syncNow(quiet: true) }
        }
        return true
    }

    func analyzeLocally(assetID: UUID) async {
        do {
            _ = try await engine.analyzeAssetsLocally(ids: [assetID])
            await reloadAll()
            await loadSimilarAssets(for: assetID)
            showToast("已完成本机视觉特征与文字提取", tone: .success)
        } catch {
            showToast("本地分析失败：\(error.localizedDescription)", tone: .error)
        }
    }

    func refreshRichMetadata(assetID: UUID) async {
        do {
            _ = try await engine.refreshRichAsset(id: assetID)
            thumbnails.invalidate(assetIDs: [assetID])
            await reloadAll()
            showToast("已刷新网页与社交卡片元数据", tone: .success)
        } catch {
            showToast("刷新失败：\(error.localizedDescription)", tone: .error)
        }
    }

    func copyAssetToPasteboard(_ asset: AssetRecord) async {
        let target = primaryVersionAsset(for: asset)
        if target.isExternalWebLink, let url = target.externalWebURL {
            UIPasteboard.general.url = url
            MobileHaptics.light()
            showToast("已拷贝网页链接", tone: .success)
            return
        }
        if target.mediaKind == .document,
           let fileURL = await shareableOriginalURL(for: target, preferExactAsset: true) {
            UIPasteboard.general.url = fileURL
            MobileHaptics.light()
            let verSuffix = target.richMetadata?.versionStack.map { "（主版 \($0.displayVersionTag)）" } ?? ""
            showToast("已拷贝文档「\(target.title)」\(verSuffix)", tone: .success)
            return
        }
        if let image = await thumbnails.loadOriginalImage(for: target) {
            UIPasteboard.general.image = image
            MobileHaptics.light()
            let verSuffix = target.richMetadata?.versionStack.map { "（主版 \($0.displayVersionTag)）" } ?? ""
            showToast("已拷贝图片\(verSuffix)到剪贴板", tone: .success)
        } else if let fileURL = await shareableOriginalURL(for: target, preferExactAsset: true) {
            UIPasteboard.general.url = fileURL
            MobileHaptics.light()
            showToast("已拷贝文件到剪贴板", tone: .success)
        } else if let urlStr = target.sourceURL, let url = URL(string: urlStr) {
            UIPasteboard.general.url = url
            MobileHaptics.light()
            showToast("已拷贝来源链接", tone: .success)
        } else {
            showToast("暂无法拷贝该素材", tone: .warning)
        }
    }

    // MARK: - Version Stack Candidate Detection & Mutations

    func evaluateStackCandidates(for importedAssets: [AssetRecord]) async {
        for item in importedAssets {
            guard item.richMetadata?.versionStack == nil,
                  !dismissedStackPromptAssetIDs.contains(item.id),
                  !pendingStackPrompts.contains(where: { $0.id == item.id }) else {
                continue
            }
            if let candidate = try? await engine.detectVersionStackCandidate(forAssetID: item.id) {
                withAnimation(MobileMotion.enterSm) {
                    if !pendingStackPrompts.contains(where: { $0.id == item.id }) {
                        pendingStackPrompts.append(
                            MobilePendingStackPrompt(importedAsset: item, candidate: candidate)
                        )
                    }
                }
                MobileHaptics.selection()
            }
        }
    }

    func dismissStackPrompt(_ promptID: UUID) {
        dismissedStackPromptAssetIDs.insert(promptID)
        withAnimation(MobileMotion.exitSm) {
            pendingStackPrompts.removeAll { $0.id == promptID }
        }
    }

    func confirmStackPrompt(
        _ prompt: MobilePendingStackPrompt,
        editorName: String?,
        changeNote: String?,
        pinAsPrimary: Bool = false
    ) async {
        withAnimation(MobileMotion.exitSm) {
            pendingStackPrompts.removeAll { $0.id == prompt.id }
        }
        await joinVersionStack(
            assetID: prompt.importedAsset.id,
            targetAssetOrGroupID: prompt.candidate.existingStackExists
                ? prompt.candidate.targetGroupID
                : prompt.candidate.targetAssetID,
            editorName: editorName,
            changeNote: changeNote,
            pinAsPrimary: pinAsPrimary,
            adoptTargetFolder: true
        )
    }

    func requestLocalImport(
        _ urls: [URL],
        present: (MobileLocalImportRequest) -> Void,
        importFiles: @escaping ([URL], LocalImportMode) async -> Void
    ) {
        guard !urls.isEmpty else { return }
        let request = MobileLocalImportRequest(urls: urls, importFiles: importFiles)
        let mode = request.fileCount == 0 ? .copy : localImportMode
        if mode == .ask {
            present(request)
        } else {
            Task { await request.run(mode) }
        }
    }

    func requestDroppedImport(
        _ urls: [URL],
        ontoStackTargetID: UUID? = nil,
        targetFolderID: UUID? = nil
    ) -> Bool {
        guard !urls.isEmpty, pendingDroppedImport == nil, !isIngesting else { return false }
        let folderID = targetFolderID ?? activeFolderIDForCapture
        requestLocalImport(urls) { request in
            pendingDroppedImport = request
        } importFiles: { [weak self] urls, mode in
            await self?.importDroppedURLs(urls, mode: mode, ontoStackTargetID: ontoStackTargetID, targetFolderID: folderID)
        }
        return true
    }

    private func importDroppedURLs(
        _ urls: [URL],
        mode: LocalImportMode,
        ontoStackTargetID: UUID?,
        targetFolderID: UUID?
    ) async {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "charkle-drop-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var inputs: [CaptureInput] = []
        for url in urls {
            if url.isFileURL {
                let copyDest = tempDir.appending(path: url.lastPathComponent)
                if (try? FileManager.default.copyItem(at: url, to: copyDest)) != nil {
                    inputs.append(.fileURL(copyDest))
                } else {
                    inputs.append(.fileURL(url))
                }
            } else {
                inputs.append(.webURL(url, title: nil, notes: nil))
            }
        }
        guard !inputs.isEmpty else { return }

        guard let ontoStackTargetID else {
            let created = await ingestInputs(inputs, targetFolderID: targetFolderID)
            if let move = await moveImportedFiles(urls, mode: mode, created: created) {
                showToast(move.message, tone: move.tone, lineLimit: nil)
            }
            return
        }

        isIngesting = true
        defer { isIngesting = false }
        let created: [AssetRecord]
        do {
            created = try await engine.ingest(inputs, targetFolderID: targetFolderID, targetBoardID: nil)
        } catch {
            MobileHaptics.error()
            showToast("归入历史版本失败：\(error.localizedDescription)", tone: .error)
            return
        }
        guard !created.isEmpty else {
            showToast("没有可导入的文件", tone: .warning)
            return
        }

        var joinedCount = 0
        var joinError: Error?
        do {
            for item in created {
                dismissedStackPromptAssetIDs.insert(item.id)
                let joined = try await engine.manageVersionStack(
                    .join(assetID: item.id, targetAssetOrGroupID: ontoStackTargetID, adoptTargetFolder: true)
                )
                if joined.contains(where: { $0.id == item.id }) {
                    joinedCount += 1
                }
            }
        } catch {
            joinError = error
        }
        let move = await moveImportedFiles(urls, mode: mode, created: created)
        await reloadAll()
        let result: (message: String, tone: MobileToast.Tone)
        if let joinError {
            MobileHaptics.error()
            result = ("已导入 \(created.count) 项，归入历史版本失败：\(joinError.localizedDescription)", .error)
        } else if joinedCount == 0 {
            MobileHaptics.error()
            result = ("已导入 \(created.count) 项，但目标版本栈已不存在", .warning)
        } else if joinedCount < created.count {
            result = ("已导入 \(created.count) 项，其中 \(joinedCount) 项归入历史版本", .warning)
        } else {
            MobileHaptics.success()
            result = ("已将 \(joinedCount) 项归入历史版本", move?.tone ?? .success)
        }
        let message = [result.message, move?.message].compactMap { $0 }.joined(separator: "；")
        showToast(message, tone: result.tone, lineLimit: move == nil ? 2 : nil)
        if hasConnectedCloudBackend {
            Task { await self.syncNow(quiet: true) }
        }
    }

    func moveImportedFiles(
        _ urls: [URL], mode: LocalImportMode, created: [AssetRecord]
    ) async -> (message: String, tone: MobileToast.Tone)? {
        guard mode == .move, !created.isEmpty else { return nil }
        let sources = await Self.localMoveSources(for: urls)
        guard sources.requestedCount > 0 else { return nil }
        let report = await LocalImportTransfer.trashVerifiedSources(
            sources.movable, importedHashes: Set(created.map(\.contentHash))
        )
        let failed = report.failed + sources.requestedCount - sources.movable.count
        var parts = ["已把 \(report.moved) 项原文件移到「最近删除」"]
        if report.unverified > 0 { parts.append("\(report.unverified) 项与导入内容不一致，已保留原文件") }
        if failed > 0 { parts.append("\(failed) 项无法移到「最近删除」，已保留原文件") }
        return (parts.joined(separator: "；"), failed > 0 || report.unverified > 0 ? .warning : .success)
    }

    @concurrent
    private nonisolated static func localMoveSources(for urls: [URL]) async -> (requestedCount: Int, movable: [URL]) {
        let fm = FileManager.default
        let roots = [
            URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
            fm.temporaryDirectory,
            MobileLibraryContainer.rootDirectory(),
        ] + fm.urls(for: .cachesDirectory, in: .userDomainMask)
            + [MobileLibraryContainer.sharedAppGroupContainerURL()].compactMap { $0 }
        var seenPaths = Set<String>()
        let requested = urls.filter {
            $0.isFileURL && !PureRefCodec.isPureRefFileURL($0) && seenPaths.insert($0.standardizedFileURL.path).inserted
        }
        let movable = LocalImportTransfer.movableSources(in: requested.map(CaptureInput.fileURL), protectedRoots: roots)
        return (requested.count, movable)
    }

    /// Runs a version stack change; an empty result (targets deleted elsewhere) counts as a failure.
    private func performVersionStackMutation(
        _ mutation: VersionStackMutation,
        failurePrefix: String
    ) async -> [AssetRecord]? {
        do {
            let updated = try await engine.manageVersionStack(mutation)
            guard !updated.isEmpty else {
                MobileHaptics.error()
                showToast("\(failurePrefix)：目标素材已不存在", tone: .warning)
                await reloadAll()
                return nil
            }
            return updated
        } catch {
            MobileHaptics.error()
            showToast("\(failurePrefix)：\(error.localizedDescription)", tone: .error)
            await reloadAll()
            return nil
        }
    }

    private func syncAfterVersionStackChange() {
        if hasConnectedCloudBackend {
            Task { await self.syncNow(quiet: true) }
        }
    }

    @discardableResult
    func joinVersionStack(
        assetID: UUID,
        targetAssetOrGroupID: UUID,
        editorName: String? = nil,
        changeNote: String? = nil,
        pinAsPrimary: Bool = false,
        adoptTargetFolder: Bool = true,
        showSuccessToast: Bool = true
    ) async -> Bool {
        guard let updated = await performVersionStackMutation(
            .join(
                assetID: assetID,
                targetAssetOrGroupID: targetAssetOrGroupID,
                editorName: editorName,
                changeNote: changeNote,
                pinAsPrimary: pinAsPrimary,
                adoptTargetFolder: adoptTargetFolder
            ),
            failurePrefix: "合并版本失败"
        ), updated.contains(where: { $0.id == assetID }) else {
            return false
        }
        await reloadAll()
        if showSuccessToast {
            MobileHaptics.success()
            let joinedVer = updated.first(where: { $0.id == assetID })?.richMetadata?.versionStack?.displayVersionTag ?? "新版"
            showToast(
                pinAsPrimary
                    ? "已归入历史版本 (\(joinedVer)) 并设为主版本"
                    : "已归入历史版本 (\(joinedVer))（原主版本锁定不变）",
                tone: .success
            )
        }
        syncAfterVersionStackChange()
        return true
    }

    @discardableResult
    func createVersionStack(
        assetIDs: [UUID],
        primaryAssetID: UUID? = nil,
        editorName: String? = nil,
        changeNote: String? = nil
    ) async -> Bool {
        guard assetIDs.count >= 2 else {
            showToast("至少需要 2 项素材才能合并版本", tone: .warning)
            return false
        }
        guard let updated = await performVersionStackMutation(
            .create(
                assetIDs: assetIDs,
                primaryAssetID: primaryAssetID,
                editorName: editorName,
                changeNote: changeNote
            ),
            failurePrefix: "合并版本失败"
        ) else {
            return false
        }
        await reloadAll()
        let merged = Set(assetIDs).intersection(updated.map(\.id)).count
        MobileHaptics.success()
        showToast("已将 \(merged) 项合并为历史版本", tone: .success)
        syncAfterVersionStackChange()
        return true
    }

    /// `showSuccessToast: false` lets callers (document merge) report a combined outcome themselves.
    @discardableResult
    func setPrimaryVersion(assetID: UUID, showSuccessToast: Bool = true) async -> Bool {
        let previousPrimaryID = liveAsset(id: assetID).map { primaryVersionAsset(for: $0).id }
        guard let updated = await performVersionStackMutation(
            .setPrimary(assetID: assetID),
            failurePrefix: "设置主版本失败"
        ), updated.contains(where: { $0.id == assetID }) else {
            return false
        }
        if let previousPrimaryID, previousPrimaryID != assetID {
            replaceInCustomOrder(previousPrimaryID, with: assetID)
        }
        await reloadAll()
        if showSuccessToast {
            MobileHaptics.success()
            let verTag = updated.first(where: { $0.id == assetID })?.richMetadata?.versionStack?.displayVersionTag ?? "当前版"
            showToast("已将 \(verTag) 锁定为对外主版本（分享与导出均指向此版）", tone: .success)
        }
        syncAfterVersionStackChange()
        return true
    }

    @discardableResult
    func unstackAsset(assetID: UUID) async -> Bool {
        guard await performVersionStackMutation(.unstack(assetID: assetID), failurePrefix: "拆分为独立素材失败") != nil else {
            return false
        }
        await reloadAll()
        MobileHaptics.light()
        showToast("已拆分为独立素材", tone: .info)
        syncAfterVersionStackChange()
        return true
    }

    @discardableResult
    func updateVersionStackMetadata(
        assetID: UUID,
        versionLabel: String?,
        editorName: String?,
        changeNote: String?
    ) async -> Bool {
        guard await performVersionStackMutation(
            .updateMeta(
                assetID: assetID,
                versionLabel: versionLabel,
                editorName: editorName,
                changeNote: changeNote
            ),
            failurePrefix: "更新版本信息失败"
        ) != nil else {
            return false
        }
        await reloadAll()
        MobileHaptics.success()
        showToast("已更新版本信息", tone: .success)
        syncAfterVersionStackChange()
        return true
    }

    struct RevealResult {
        let asset: AssetRecord
        let scope: MobileScope
        let locationLabel: String
    }

    func revealAssetInLibrary(assetID: UUID) async -> RevealResult? {
        guard let asset = try? await engine.fetchAsset(id: assetID) else {
            showToast("该素材已不在素材库中", tone: .warning)
            return nil
        }

        let targetScope: MobileScope
        var label: String
        if asset.isTrashed {
            targetScope = .trash
            label = "回收站"
        } else if let fid = asset.folderID, let folder = folder(byID: fid) {
            targetScope = .folder(fid)
            label = folder.name
        } else {
            targetScope = .allItems
            label = "全部素材"
        }

        scope = targetScope
        await reloadAssets()

        let targetGroupID = asset.richMetadata?.versionStack?.groupID
        let matchesTarget: (AssetRecord) -> Bool = { item in
            if item.id == assetID { return true }
            if let targetGroupID, item.richMetadata?.versionStack?.groupID == targetGroupID {
                return true
            }
            return false
        }

        if !assets.contains(where: matchesTarget) {
            criteria.searchQuery = ""
            criteria.clearVisualFilters()
            criteria.tags.removeAll()
            semanticSearchGeneration &+= 1
            semanticEnhancementDelayTask?.cancel()
            semanticEnhancementDelayTask = nil
            semanticSearchTask?.cancel()
            semanticSearchTask = nil
            isRunningSemanticSearch = false
            semanticSearchReport = nil
            await reloadAssets(semanticEnhancementDelayMs: nil)
        }

        if !assets.contains(where: matchesTarget), targetScope != .allItems {
            scope = .allItems
            label = "全部素材"
            await reloadAssets()
        }

        let visibleCardID = assets.first(where: matchesTarget)?.id ?? assetID
        selectedAssetID = visibleCardID
        pendingRevealAssetID = visibleCardID
        highlightedAssetID = visibleCardID
        highlightDismissTask?.cancel()
        highlightDismissTask = Task {
            try? await Task.sleep(for: .milliseconds(2600))
            guard !Task.isCancelled else { return }
            withAnimation(MobileMotion.exitSm) {
                if self.highlightedAssetID == visibleCardID {
                    self.highlightedAssetID = nil
                }
            }
        }
        return RevealResult(asset: asset, scope: scope, locationLabel: label)
    }

    // MARK: - Moodboards (1:1 Bidirectional /.charkle/boards/ Sync + R1 Save Guard)

    enum MoodboardSaveTrigger {
        case debounced
        case autoRetry
        case manualRetry
        case leaveFlush
        case backgroundFlush
    }

    var hasUnsavedActiveMoodboard: Bool {
        activeMoodboardID != nil && moodboardSaveGuard.hasUnsavedChanges
    }

    var moodboardLeaveErrorSummary: String {
        moodboardSaveGuard.lastError ?? "无法写入素材库"
    }

    func isActiveMoodboardUnsaved(_ boardID: UUID) -> Bool {
        activeMoodboardID == boardID && moodboardSaveGuard.hasUnsavedChanges
    }

    func shouldShowMoodboardSaveBanner(for boardID: UUID) -> Bool {
        guard activeMoodboardID == boardID else { return false }
        switch moodboardSaveGuard.status {
        case .failed:
            return true
        case .saving:
            return moodboardSaveGuard.consecutiveFailures > 0 || isManualMoodboardRetryInFlight
        case .clean, .dirtyPending:
            return moodboardSaveGuard.showsPersistentUnsavedIndicator
        }
    }

    func activateMoodboardSession(boardID: UUID, document: MoodboardDocument) {
        moodboardDebounceTask?.cancel()
        moodboardDebounceTask = nil
        moodboardRetryTask?.cancel()
        moodboardRetryTask = nil
        moodboardSessionToken = UUID()
        activeMoodboardID = boardID
        activeMoodboardDraft = document
        moodboardSaveGuard.resetForLoadedBoard()
        isManualMoodboardRetryInFlight = false
    }

    func deactivateMoodboardSessionIfClean() {
        guard !moodboardSaveGuard.hasUnsavedChanges else { return }
        moodboardDebounceTask?.cancel()
        moodboardDebounceTask = nil
        moodboardRetryTask?.cancel()
        moodboardRetryTask = nil
        moodboardSessionToken = UUID()
        activeMoodboardID = nil
        activeMoodboardDraft = nil
        moodboardSaveGuard.resetForLoadedBoard()
        isManualMoodboardRetryInFlight = false
    }

    func discardUnsavedMoodboardDraft() {
        moodboardDebounceTask?.cancel()
        moodboardDebounceTask = nil
        moodboardRetryTask?.cancel()
        moodboardRetryTask = nil
        moodboardSessionToken = UUID()
        moodboardSaveGuard.discardUnsavedChanges()
        activeMoodboardID = nil
        activeMoodboardDraft = nil
        isManualMoodboardRetryInFlight = false
    }

    /// Marks content edits on the active moodboard and schedules a debounced save.
    /// Pure viewport operations (pan/zoom/fit) must NEVER call this method (C2).
    func markActiveMoodboardEdited(_ document: MoodboardDocument) {
        if activeMoodboardID != document.id {
            moodboardSessionToken = UUID()
            activeMoodboardID = document.id
            moodboardSaveGuard.resetForLoadedBoard()
        }
        activeMoodboardDraft = document
        _ = moodboardSaveGuard.markEdited()
        moodboardRetryTask?.cancel()
        moodboardRetryTask = nil
        moodboardDebounceTask?.cancel()

        let token = moodboardSessionToken
        moodboardDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled, let self, self.moodboardSessionToken == token else { return }
            _ = await self.persistActiveMoodboard(trigger: .debounced)
        }
    }

    @discardableResult
    func flushActiveMoodboardNow() async -> Bool {
        await persistActiveMoodboard(trigger: .leaveFlush)
    }

    @discardableResult
    func retryActiveMoodboardSaveNow() async -> Bool {
        await persistActiveMoodboard(trigger: .manualRetry)
    }

    func pauseMoodboardAutoRetry() {
        isMoodboardAutoRetryPaused = true
        moodboardRetryTask?.cancel()
        moodboardRetryTask = nil
        moodboardDebounceTask?.cancel()
        moodboardDebounceTask = nil
    }

    func resumeMoodboardAutoRetryAndRetryIfNeeded() {
        isMoodboardAutoRetryPaused = false
        guard moodboardSaveGuard.hasUnsavedChanges else { return }
        let token = moodboardSessionToken
        Task { [weak self] in
            guard let self, self.moodboardSessionToken == token, !self.isMoodboardAutoRetryPaused else { return }
            _ = await self.persistActiveMoodboard(trigger: .autoRetry)
        }
    }

    /// Attempts one immediate save under `UIApplication.beginBackgroundTask` when entering `.background` (C3).
    /// If saving still fails, the latest draft stays intact in memory until foreground return.
    func flushActiveMoodboardForBackground() {
        pauseMoodboardAutoRetry()
        guard moodboardSaveGuard.hasUnsavedChanges else { return }
        let backgroundToken = MoodboardBackgroundTaskToken()
        backgroundToken.begin()
        Task { [weak self] in
            defer { backgroundToken.end() }
            guard let self else { return }
            _ = await self.persistActiveMoodboard(trigger: .backgroundFlush)
        }
    }

    /// Unified C3 + D2 leave gate: if the active moodboard has unsaved edits, attempts one synchronous save
    /// before leaving; proceeds immediately on success, or blocks and presents the 3-button confirmation alert on failure.
    func requestLeaveActiveMoodboard(
        _ action: PendingMoodboardLeaveAction,
        perform: @escaping () -> Void
    ) {
        guard hasUnsavedActiveMoodboard else {
            deactivateMoodboardSessionIfClean()
            perform()
            return
        }
        guard !isFlushingMoodboardLeave else { return }
        isFlushingMoodboardLeave = true

        Task { [weak self] in
            guard let self else { return }
            defer { self.isFlushingMoodboardLeave = false }
            let saved = await self.flushActiveMoodboardNow()
            if saved {
                self.deactivateMoodboardSessionIfClean()
                perform()
            } else {
                self.pendingMoodboardLeaveAction = action
                self.pendingMoodboardLeaveExecutor = perform
                MobileHaptics.warning()
                self.isMoodboardLeaveConfirmPresented = true
            }
        }
    }

    func retrySaveAndCompletePendingMoodboardLeave() async {
        guard !isFlushingMoodboardLeave else { return }
        isFlushingMoodboardLeave = true
        defer { isFlushingMoodboardLeave = false }

        let saved = await flushActiveMoodboardNow()
        if saved {
            let executor = pendingMoodboardLeaveExecutor
            pendingMoodboardLeaveAction = nil
            pendingMoodboardLeaveExecutor = nil
            isMoodboardLeaveConfirmPresented = false
            deactivateMoodboardSessionIfClean()
            MobileHaptics.success()
            executor?()
        } else {
            MobileHaptics.error()
            // SwiftUI dismissed the alert on button tap; yield one turn so re-presenting it renders reliably.
            await Task.yield()
            if pendingMoodboardLeaveAction != nil {
                isMoodboardLeaveConfirmPresented = true
            }
        }
    }

    func discardChangesAndCompletePendingMoodboardLeave() {
        let executor = pendingMoodboardLeaveExecutor
        pendingMoodboardLeaveAction = nil
        pendingMoodboardLeaveExecutor = nil
        isMoodboardLeaveConfirmPresented = false
        discardUnsavedMoodboardDraft()
        executor?()
    }

    func cancelPendingMoodboardLeave() {
        pendingMoodboardLeaveAction = nil
        pendingMoodboardLeaveExecutor = nil
        isMoodboardLeaveConfirmPresented = false
    }

    private func persistActiveMoodboard(trigger: MoodboardSaveTrigger) async -> Bool {
        moodboardDebounceTask?.cancel()
        moodboardDebounceTask = nil
        moodboardRetryTask?.cancel()
        moodboardRetryTask = nil

        if let existingTask = moodboardInFlightSaveTask {
            _ = await existingTask.value
            if !moodboardSaveGuard.hasUnsavedChanges {
                return true
            }
        }

        guard moodboardSaveGuard.hasUnsavedChanges else { return true }
        let token = moodboardSessionToken
        if trigger == .manualRetry {
            isManualMoodboardRetryInFlight = true
        }

        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            defer {
                if self.moodboardSessionToken == token {
                    self.moodboardInFlightSaveTask = nil
                    self.isManualMoodboardRetryInFlight = false
                }
            }

            while self.moodboardSessionToken == token {
                guard let revision = self.moodboardSaveGuard.beginSave(),
                      let snapshot = self.activeMoodboardDraft else {
                    return !self.moodboardSaveGuard.hasUnsavedChanges
                }
                let wasAlreadyFailed = self.moodboardSaveGuard.consecutiveFailures > 0
                let result = await self.saveBoardDocumentDetailed(snapshot, quiet: true, showErrorToast: false)
                guard self.moodboardSessionToken == token else { return false }

                switch result {
                case .success(let saved):
                    if self.activeMoodboardID == saved.id && self.moodboardSaveGuard.editRevision == revision {
                        self.activeMoodboardDraft?.extractedPalette = saved.extractedPalette
                        self.activeMoodboardDraft?.updatedAt = saved.updatedAt
                    }
                    let needsFollowUp = self.moodboardSaveGuard.completeSaveSuccess(for: revision)
                    if needsFollowUp {
                        continue
                    }
                    if trigger == .manualRetry {
                        MobileHaptics.success()
                    }
                    return true

                case .failure(let error):
                    let delay = self.moodboardSaveGuard.completeSaveFailure(
                        for: revision,
                        error: error.localizedDescription
                    )
                    // C1: automatic retries never spam repeated error toasts; only update persistent unsaved UI.
                    if trigger == .debounced && !wasAlreadyFailed {
                        self.showToast("情绪板保存失败，将自动重试：\(error.localizedDescription)", tone: .error)
                    } else if trigger == .manualRetry {
                        MobileHaptics.error()
                        self.showToast("保存情绪板失败：\(error.localizedDescription)", tone: .error)
                    }
                    if !self.isMoodboardAutoRetryPaused {
                        self.scheduleMoodboardAutoRetry(after: delay, sessionToken: token)
                    }
                    return false
                }
            }
            return false
        }

        moodboardInFlightSaveTask = task
        return await task.value
    }

    private func scheduleMoodboardAutoRetry(after delay: Duration, sessionToken: UUID) {
        moodboardRetryTask?.cancel()
        guard !isMoodboardAutoRetryPaused, moodboardSaveGuard.hasUnsavedChanges else { return }
        moodboardRetryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            guard self.moodboardSessionToken == sessionToken,
                  !self.isMoodboardAutoRetryPaused,
                  self.moodboardSaveGuard.hasUnsavedChanges else { return }
            _ = await self.persistActiveMoodboard(trigger: .autoRetry)
        }
    }

    func fetchBoardDocument(id: UUID) async -> MoodboardDocument? {
        try? await engine.fetchBoard(id: id)
    }

    func fetchAssetsByID(_ ids: [UUID]) async -> [UUID: AssetRecord] {
        var result: [UUID: AssetRecord] = Dictionary(minimumCapacity: ids.count)
        for id in ids {
            if let hit = liveAsset(id: id) {
                result[id] = hit
            } else if let fetched = try? await engine.fetchAsset(id: id) {
                result[id] = fetched
            }
        }
        return result
    }

    func createMoodboard(
        title: String,
        subtitle: String = "",
        seedAssetIDs: [UUID] = [],
        useFreeform: Bool = true
    ) async -> MoodboardDocument? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmed.isEmpty ? "新建情绪板" : trimmed

        do {
            let doc: MoodboardDocument
            if !seedAssetIDs.isEmpty {
                let assetMap = await fetchAssetsByID(seedAssetIDs)
                var nodes: [BoardNode] = []
                var cursorX: Double = 40
                var cursorY: Double = 40
                var rowMaxH: Double = 0
                for (index, id) in seedAssetIDs.enumerated() {
                    let ratio = max(0.55, min(1.9, assetMap[id]?.aspectRatio ?? 1.2))
                    let w: Double = 260
                    let h: Double = w / ratio
                    if cursorX + w > 960 && index > 0 {
                        cursorX = 40
                        cursorY += rowMaxH + 24
                        rowMaxH = 0
                    }
                    nodes.append(BoardNode(
                        kind: .assetRef(assetID: id, crop: nil, weight: index == 0 ? 2 : 1, autoplayLoop: true),
                        frame: BoardRect(x: cursorX, y: cursorY, width: w, height: h),
                        zIndex: index,
                        editorialOrder: index
                    ))
                    cursorX += w + 24
                    rowMaxH = max(rowMaxH, h)
                }
                let palette = (try? await engine.extractBoardPalette(assetIDs: seedAssetIDs, count: 6)) ?? []
                doc = MoodboardDocument(
                    title: finalTitle,
                    subtitle: subtitle,
                    mode: useFreeform ? .freeform : .autoEditorial(AutoLayoutConfig()),
                    nodes: nodes,
                    extractedPalette: palette
                )
            } else {
                doc = MoodboardDocument(
                    title: finalTitle,
                    subtitle: subtitle,
                    mode: useFreeform ? .freeform : .autoEditorial(AutoLayoutConfig())
                )
            }
            let saved = try await engine.saveBoard(doc)
            await reloadAll()
            MobileHaptics.success()
            showToast("已创建情绪板「\(saved.title)」", tone: .success)
            if hasConnectedCloudBackend {
                Task { await self.syncNow(quiet: true) }
            }
            return saved
        } catch {
            showToast("创建情绪板失败：\(error.localizedDescription)", tone: .error)
            return nil
        }
    }

    func proposeMoodboard(prompt: String, seedAssetIDs: [UUID] = []) async -> MoodboardDocument? {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let seed: MoodboardSeed
            if !seedAssetIDs.isEmpty && !trimmed.isEmpty {
                seed = .combined(prompt: trimmed, seedAssetIDs: seedAssetIDs, palette: [])
            } else if !seedAssetIDs.isEmpty {
                seed = .seedAssets(seedAssetIDs)
            } else {
                seed = .prompt(trimmed.isEmpty ? "精选视觉灵感" : trimmed)
            }
            let proposal = try await engine.proposeMoodboard(seed: seed, primaryCount: 10, candidateCount: 18)
            var draft = proposal.draftDocument
            if !trimmed.isEmpty {
                draft.title = trimmed
            }
            let saved = try await engine.saveBoard(draft)
            await reloadAll()
            MobileHaptics.success()
            showToast("已智能生成情绪板「\(saved.title)」", tone: .success)
            if hasConnectedCloudBackend {
                Task { await self.syncNow(quiet: true) }
            }
            return saved
        } catch {
            showToast("生成情绪板失败：\(error.localizedDescription)", tone: .error)
            return nil
        }
    }

    @discardableResult
    func saveBoardDocument(_ document: MoodboardDocument, quiet: Bool = true) async -> MoodboardDocument? {
        switch await saveBoardDocumentDetailed(document, quiet: quiet, showErrorToast: true) {
        case .success(let saved):
            return saved
        case .failure:
            return nil
        }
    }

    func saveBoardDocumentDetailed(
        _ document: MoodboardDocument,
        quiet: Bool = true,
        showErrorToast: Bool
    ) async -> Result<MoodboardDocument, any Error> {
        do {
            var next = document
            let ids = next.referencedAssetIDs
            if !ids.isEmpty, let palette = try? await engine.extractBoardPalette(assetIDs: ids, count: 6) {
                next.extractedPalette = palette
            }
            next.updatedAt = Date()
            let saved = try await engine.saveBoard(next)
            boards = (try? await engine.fetchBoards()) ?? boards
            if !quiet {
                showToast("情绪板已保存", tone: .success)
            }
            if hasConnectedCloudBackend {
                Task { await self.syncNow(quiet: true) }
            }
            return .success(saved)
        } catch {
            if showErrorToast {
                showToast("保存情绪板失败：\(error.localizedDescription)", tone: .error)
            }
            return .failure(error)
        }
    }

    func deleteBoard(id: UUID) async {
        do {
            try await engine.deleteBoard(id: id)
            if activeMoodboardID == id {
                discardUnsavedMoodboardDraft()
            }
            if case .moodboard(let current) = scope, current == id {
                scope = .moodboardsHome
            }
            await reloadAll()
            MobileHaptics.warning()
            showToast("已删除情绪板", tone: .info)
            if hasConnectedCloudBackend {
                Task { await self.syncNow(quiet: true) }
            }
        } catch {
            showToast("删除情绪板失败：\(error.localizedDescription)", tone: .error)
        }
    }

    func setBoardPinnedOffline(id: UUID, pinned: Bool) async {
        do {
            try await engine.setBoardPinnedOffline(id: id, pinned: pinned)
            await reloadAll()
            MobileHaptics.light()
            showToast(pinned ? "已将情绪板置顶离线" : "已取消情绪板离线置顶", tone: .success)
        } catch {
            showToast("更新离线状态失败：\(error.localizedDescription)", tone: .error)
        }
    }

    /// Adds assets to a board and reports the real outcome: read failure, board gone, already present
    /// (still `true`, nothing to do) or saved. Success feedback only after the board was saved.
    @discardableResult
    func addAssets(_ assetIDs: [UUID], toBoard boardID: UUID) async -> Bool {
        guard !assetIDs.isEmpty else {
            showToast("没有可加入的素材", tone: .warning)
            return false
        }
        let fetched: MoodboardDocument?
        do {
            fetched = try await engine.fetchBoard(id: boardID)
        } catch {
            MobileHaptics.error()
            showToast("读取情绪板失败：\(error.localizedDescription)", tone: .error)
            return false
        }
        guard var doc = fetched else {
            MobileHaptics.error()
            showToast("情绪板已不存在，可能已在其他设备上删除", tone: .warning)
            boards = (try? await engine.fetchBoards()) ?? boards
            return false
        }
        let existingIDs = Set(doc.referencedAssetIDs)
        let toAdd = assetIDs.filter { !existingIDs.contains($0) }
        guard !toAdd.isEmpty else {
            showToast("所选素材已在该情绪板中", tone: .info)
            return true
        }

        let assetMap = await fetchAssetsByID(toAdd)
        let maxY = doc.nodes.map(\.frame.maxY).max() ?? 16
        let startZ = (doc.nodes.map(\.zIndex).max() ?? -1) + 1
        let startOrder = (doc.nodes.map(\.editorialOrder).max() ?? -1) + 1

        var cursorX: Double = 40
        var cursorY: Double = doc.nodes.isEmpty ? 40 : (maxY + 28)
        var rowMaxH: Double = 0

        for (idx, assetID) in toAdd.enumerated() {
            let ratio = max(0.55, min(1.9, assetMap[assetID]?.aspectRatio ?? 1.2))
            let w: Double = 260
            let h: Double = w / ratio
            if cursorX + w > 960 && idx > 0 {
                cursorX = 40
                cursorY += rowMaxH + 24
                rowMaxH = 0
            }
            doc.nodes.append(BoardNode(
                kind: .assetRef(assetID: assetID, crop: nil, weight: 1, autoplayLoop: true),
                frame: BoardRect(x: cursorX, y: cursorY, width: w, height: h),
                zIndex: startZ + idx,
                editorialOrder: startOrder + idx
            ))
            cursorX += w + 24
            rowMaxH = max(rowMaxH, h)
        }

        guard await saveBoardDocument(doc, quiet: true) != nil else {
            MobileHaptics.error()
            return false
        }
        MobileHaptics.success()
        showToast("已加入情绪板「\(doc.title)」（\(toAdd.count) 项）", tone: .success)
        return true
    }

    func exportBoardPNGURL(document: MoodboardDocument, darkAppearance: Bool) async -> URL? {
        let ids = document.referencedAssetIDs
        let assetsByID = await fetchAssetsByID(ids)
        let engine = self.engine
        var thumbMap: [UUID: URL] = [:]
        for id in ids {
            if let preview = await engine.thumbnailURL(for: id, tier: .preview1400)
                ?? engine.cachedThumbnailURL(for: id, tier: .grid520) {
                thumbMap[id] = preview
            }
        }
        let options = BoardImageRenderer.RenderOptions(
            canvasWidth: 1680,
            padding: 44,
            darkAppearance: darkAppearance
        )
        let safeTitle = document.title
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = (safeTitle.isEmpty ? "Charkle-Moodboard" : safeTitle) + ".png"
        let outURL = FileManager.default.temporaryDirectory.appending(path: fileName)
        let result = await Self.renderBoardPNGOffMain(
            document: document,
            assetsByID: assetsByID,
            thumbMap: thumbMap,
            options: options,
            outURL: outURL
        )
        switch result {
        case .success(let url):
            return url
        case .failure(let error):
            showToast(error.localizedDescription, tone: .error)
            return nil
        }
    }

    @concurrent
    private static func renderBoardPNGOffMain(
        document: MoodboardDocument,
        assetsByID: [UUID: AssetRecord],
        thumbMap: [UUID: URL],
        options: BoardImageRenderer.RenderOptions,
        outURL: URL
    ) async -> Result<URL, Error> {
        guard let pngData = BoardImageRenderer.renderPNG(
            document: document,
            assetsByID: assetsByID,
            thumbnailURL: { thumbMap[$0] },
            options: options
        ) else {
            return .failure(NSError(
                domain: "com.charkle.mobile.board",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "导出情绪板图片失败"]
            ))
        }
        do {
            try pngData.write(to: outURL, options: .atomic)
            return .success(outURL)
        } catch {
            return .failure(NSError(
                domain: "com.charkle.mobile.board",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "写入导出文件失败：\(error.localizedDescription)"]
            ))
        }
    }

    // MARK: - Bidirectional PureRef (.pur) Import & Export

    @discardableResult
    func importPureRefScenes(urls: [URL], targetFolderID: UUID?) async -> [PureRefImportResult] {
        guard !urls.isEmpty else { return [] }
        isIngesting = true
        defer { isIngesting = false }

        var results: [PureRefImportResult] = []
        for url in urls {
            do {
                let res = try await engine.importPureRefScene(
                    at: url,
                    targetFolderID: targetFolderID,
                    createMoodboard: true
                )
                results.append(res)
            } catch {
                showToast("导入 PureRef 失败：\(error.localizedDescription)", tone: .error)
            }
        }
        guard !results.isEmpty else { return [] }
        await reloadAll()
        let totalImages = results.reduce(0) { $0 + $1.importedAssets.count }
        let totalNotes = results.reduce(0) { $0 + $1.importedNoteCount }
        MobileHaptics.success()
        if results.count == 1, let first = results.first {
            let notePart = first.importedNoteCount > 0 ? "、\(first.importedNoteCount) 条便签" : ""
            showToast("已导入 PureRef「\(first.sceneName)」：\(first.importedAssets.count) 张图\(notePart)并生成情绪板", tone: .success)
        } else {
            let notePart = totalNotes > 0 ? "、\(totalNotes) 条便签" : ""
            showToast("已导入 \(results.count) 个 PureRef 场景（\(totalImages) 张图\(notePart)）", tone: .success)
        }
        return results
    }

    func exportAssetsPureRefURL(assetIDs: [UUID], title: String) async -> URL? {
        guard !assetIDs.isEmpty else { return nil }
        let safeTitle = title
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = (safeTitle.isEmpty ? "Charkle-References" : safeTitle) + ".pur"
        let outURL = FileManager.default.temporaryDirectory.appending(path: fileName)
        do {
            let report = try await engine.exportAssetsToPureRef(assetIDs: assetIDs, title: title, to: outURL)
            MobileHaptics.success()
            showToast("已打包 \(report.imageCount) 张素材为 PureRef (.pur)", tone: .success)
            return report.fileURL
        } catch {
            showToast("导出 PureRef 失败：\(error.localizedDescription)", tone: .error)
            return nil
        }
    }

    func exportBoardPureRefURL(document: MoodboardDocument) async -> URL? {
        let safeTitle = document.title
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = (safeTitle.isEmpty ? "Charkle-Moodboard" : safeTitle) + ".pur"
        let outURL = FileManager.default.temporaryDirectory.appending(path: fileName)
        do {
            let report = try await engine.exportMoodboardToPureRef(board: document, to: outURL)
            MobileHaptics.success()
            showToast("已导出情绪板为 PureRef (.pur)", tone: .success)
            return report.fileURL
        } catch {
            showToast("导出 PureRef 失败：\(error.localizedDescription)", tone: .error)
            return nil
        }
    }

    // MARK: - Google Drive Bidirectional Sync

    func loadSyncAndStorageState() async {
        async let cfg = engine.syncConfig()
        async let status = engine.syncStatus()
        async let icloud = engine.probeICloudDriveAvailability()
        async let googleClient = engine.hasGoogleOAuthClientConfig()
        async let webdavPwd = engine.hasWebDAVPassword()
        async let stats = engine.cacheStats()
        async let videoItems = (try? engine.listDownloadedVideoCache()) ?? []
        async let authStatuses = engine.videoAuthStatuses()
        async let tsConfig = engine.typeSafeConfig()
        async let tsKey = engine.hasStoredTypeSafeKey()
        async let aiCfg = engine.aiConfig()

        let nextCfg = await cfg
        if syncConfig != nextCfg { syncConfig = nextCfg }
        let nextStatus = await status
        if syncStatus != nextStatus { syncStatus = nextStatus }
        let nextICloud = await icloud
        if iCloudAvailability != nextICloud { iCloudAvailability = nextICloud }
        let nextGoogleClient = await googleClient
        if hasGoogleOAuthClient != nextGoogleClient { hasGoogleOAuthClient = nextGoogleClient }
        let nextWebDAVPwd = await webdavPwd
        if hasWebDAVPassword != nextWebDAVPwd { hasWebDAVPassword = nextWebDAVPwd }
        cacheStats = await stats
        downloadedVideoCacheItems = await videoItems
        videoAuthStatuses = await authStatuses
        typeSafeConfig = await tsConfig
        hasStoredTypeSafeKey = await tsKey
        isCloudAIProviderEnabled = (await aiCfg).provider != .disabled
    }

    func refreshSyncStatus() async {
        syncStatus = await engine.syncStatus()
        hasGoogleOAuthClient = await engine.hasGoogleOAuthClientConfig()
    }

    func saveGoogleOAuthClientID(_ rawClientID: String) async {
        let trimmed = rawClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast("请输入有效的 Google iOS OAuth Client ID", tone: .warning)
            return
        }
        do {
            try await engine.saveGoogleOAuthClientConfig(clientID: trimmed, clientSecret: "")
            hasGoogleOAuthClient = await engine.hasGoogleOAuthClientConfig()
            MobileHaptics.success()
            showToast("已保存 Google OAuth Client ID", tone: .success)
        } catch {
            showToast("保存失败：\(error.localizedDescription)", tone: .error)
        }
    }

    func importGoogleOAuthCredentialFile(from url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            try await engine.importGoogleOAuthData(data)
            hasGoogleOAuthClient = await engine.hasGoogleOAuthClientConfig()
            MobileHaptics.success()
            showToast("已导入 Google OAuth 凭据", tone: .success)
        } catch {
            showToast("导入凭据失败：\(error.localizedDescription)", tone: .error)
        }
    }

    func signInGoogleDrive() async {
        guard !isSigningInGoogle else { return }
        isSigningInGoogle = true
        defer { isSigningInGoogle = false }

        do {
            let presenter = self.authPresenter
            let account = try await engine.signInGoogleDrive { authURL, callbackScheme in
                try await presenter.present(authURL: authURL, callbackScheme: callbackScheme)
            }
            await loadSyncAndStorageState()
            MobileHaptics.success()
            showToast("已连接 Google Drive（\(account.email)）", tone: .success)
            await syncNow(quiet: false)
        } catch {
            MobileHaptics.error()
            showToast(error.localizedDescription, tone: .error)
        }
    }

    func signOutGoogleDrive() async {
        do {
            try await engine.signOutGoogleDrive()
            sharedFolders = []
            await loadSyncAndStorageState()
            showToast("已断开 Google Drive 登录", tone: .info)
        } catch {
            showToast("退出登录失败：\(error.localizedDescription)", tone: .error)
        }
    }

    func saveSyncConfiguration(_ config: DriveSyncConfig, webDAVPassword: String? = nil) async {
        do {
            if let webDAVPassword, !webDAVPassword.isEmpty {
                try await engine.saveWebDAVPassword(webDAVPassword)
            }
            try await engine.saveSyncConfig(config)
            await loadSyncAndStorageState()
            MobileHaptics.success()
            showToast("同步设置已保存", tone: .success)
        } catch {
            showToast("保存同步设置失败：\(error.localizedDescription)", tone: .error)
        }
    }

    // MARK: - Simultaneous Multi-Backend & iCloud Drive Management

    @discardableResult
    func upsertBackend(
        _ profile: SyncBackendProfile,
        webDAVPassword: String? = nil,
        iCloudBookmarkData: Data? = nil
    ) async -> Bool {
        do {
            var next = syncConfig
            var list = next.resolvedBackends
            if let idx = list.firstIndex(where: { $0.id == profile.id }) {
                list[idx] = profile
            } else {
                var added = profile
                if list.isEmpty || (list.count == 1 && list[0].mode == .localOnly && profile.mode.isCloudBacked) {
                    added.isPrimary = true
                    for i in list.indices { list[i].isPrimary = false }
                }
                list.append(added)
            }
            next.backends = list
            next.synchronizePrimaryFields()
            if profile.mode == .webDAV, let webDAVPassword, !webDAVPassword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try await engine.saveBackendWebDAVPassword(webDAVPassword, for: profile.id)
            }
            if profile.mode == .iCloudDrive, let iCloudBookmarkData {
                try await engine.saveICloudBookmark(iCloudBookmarkData, displayPath: profile.iCloudCustomFolderPath, for: profile.id)
            }
            try await engine.saveSyncConfig(next)
            await loadSyncAndStorageState()
            MobileHaptics.success()
            showToast("已保存同步后端「\(profile.name)」", tone: .success)
            return true
        } catch {
            MobileHaptics.error()
            showToast("保存后端失败：\(error.localizedDescription)", tone: .error)
            return false
        }
    }

    func removeBackend(id: UUID) async {
        var next = syncConfig
        var list = next.resolvedBackends
        guard list.count > 1 else {
            showToast("至少需要保留一个存储后端", tone: .warning)
            return
        }
        list.removeAll { $0.id == id }
        next.backends = list
        next.synchronizePrimaryFields()
        await saveSyncConfiguration(next)
    }

    func setBackendEnabled(id: UUID, enabled: Bool) async {
        var next = syncConfig
        var list = next.resolvedBackends
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        list[idx].isEnabled = enabled
        next.backends = list
        next.synchronizePrimaryFields()
        do {
            try await engine.saveSyncConfig(next)
            await loadSyncAndStorageState()
        } catch {
            showToast("更新后端状态失败：\(error.localizedDescription)", tone: .error)
        }
    }

    func setPrimaryBackend(id: UUID) async {
        var next = syncConfig
        var list = next.resolvedBackends
        guard list.contains(where: { $0.id == id }) else { return }
        for idx in list.indices {
            list[idx].isPrimary = (list[idx].id == id)
            if list[idx].id == id { list[idx].isEnabled = true }
        }
        next.backends = list
        next.synchronizePrimaryFields()
        await saveSyncConfiguration(next)
    }

    func assignGoogleSharedFolder(_ folderID: String) async {
        var next = syncConfig
        var list = next.resolvedBackends
        if let idx = list.firstIndex(where: { $0.mode == .directAPIWithGDirect || $0.mode == .gdirectMount }) {
            list[idx].sharedFolderURLOrID = folderID
            next.backends = list
            next.synchronizePrimaryFields()
            await saveSyncConfiguration(next)
        }
    }

    @discardableResult
    func testBackendConnection(_ profile: SyncBackendProfile, webDAVPassword: String? = nil) async -> Bool {
        do {
            let info = try await engine.testBackendConnection(profile, webDAVPassword: webDAVPassword)
            MobileHaptics.success()
            showToast("连接正常：\(info.email)", tone: .success)
            return true
        } catch {
            MobileHaptics.error()
            showToast("连接失败：\(error.localizedDescription)", tone: .error)
            return false
        }
    }

    func syncBackend(id: UUID) async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let report = try await engine.syncBackend(id: id)
            lastSyncReport = report
            await loadSyncAndStorageState()
            if report.hasVisibleLibraryChanges {
                thumbnails.invalidate(assetIDs: report.discoveredAssetIDs)
                await reloadAll()
            }
            MobileHaptics.success()
            showToast("后端同步完成（↑ \(report.uploadedOps) / ↓ \(report.downloadedOps)）", tone: .success)
        } catch {
            await refreshSyncStatus()
            MobileHaptics.error()
            showToast("同步失败：\(error.localizedDescription)", tone: .error)
        }
    }

    func loadSharedDriveFolders() async {
        guard !isLoadingSharedFolders else { return }
        isLoadingSharedFolders = true
        defer { isLoadingSharedFolders = false }
        do {
            sharedFolders = try await engine.listGoogleDriveSharedFolders()
        } catch {
            showToast("读取共享目录失败：\(error.localizedDescription)", tone: .error)
        }
    }

    func syncNow(quiet: Bool = false) async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        do {
            let report = try await engine.syncNow()
            lastSyncReport = report
            await loadSyncAndStorageState()
            if report.hasVisibleLibraryChanges {
                thumbnails.invalidate(assetIDs: report.discoveredAssetIDs)
                await reloadAll()
            }
            if !quiet {
                if report.isPartialSuccess {
                    MobileHaptics.error()
                    let failed = report.failedBackendNames.joined(separator: "、")
                    showToast("部分同步完成：\(failed) 同步失败，请重试", tone: .warning)
                } else if report.contentConflicts.isEmpty {
                    MobileHaptics.success()
                    let summary: String
                    if report.discoveredRemoteAssets > 0 || report.uploadedOps > 0 || report.downloadedOps > 0 {
                        summary = "同步完成，拉取 \(report.discoveredRemoteAssets) 项，变更 \(report.uploadedOps + report.downloadedOps) 条"
                    } else {
                        summary = "已是最新状态"
                    }
                    showToast(summary, tone: .success)
                }
            }
        } catch {
            await refreshSyncStatus()
            if !quiet {
                MobileHaptics.error()
                showToast("同步失败：\(error.localizedDescription)", tone: .error)
            }
        }
    }

    func updateCacheBudget(gigabytes: Double) async {
        let bytes = Int64(max(0.5, gigabytes) * 1_073_741_824.0)
        await engine.setCacheBudgetBytes(bytes)
        cacheStats = await engine.cacheStats()
    }

    func evictCacheNow() async {
        do {
            let previouslyDownloaded = Set(downloadedVideoCacheItems.map(\.assetID))
            cacheStats = try await engine.evictCacheNow()
            thumbnails.invalidate(assetIDs: [])
            await refreshVideoCacheState()
            let stillDownloaded = Set(downloadedVideoCacheItems.map(\.assetID))
            await rehydrateAssets(Array(previouslyDownloaded.subtracting(stillDownloaded)))
            MobileHaptics.success()
            showToast("已清理可回收缓存（保留已离线置顶原图）", tone: .success)
        } catch {
            showToast("清理缓存失败：\(error.localizedDescription)", tone: .error)
        }
    }

    // MARK: - Toast

    func showToast(
        _ message: String,
        tone: MobileToast.Tone = .info,
        lineLimit: Int? = 2,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        toastDismissTask?.cancel()
        withAnimation(MobileMotion.enterSm) {
            toast = MobileToast(
                message: message, tone: tone, lineLimit: lineLimit, actionTitle: actionTitle, onAction: onAction
            )
        }
        let durationSeconds: Double = actionTitle != nil || lineLimit == nil ? 5.2 : 3.0
        toastDismissTask = Task {
            try? await Task.sleep(for: .seconds(durationSeconds))
            guard !Task.isCancelled else { return }
            withAnimation(MobileMotion.exitSm) {
                toast = nil
            }
        }
    }

    func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        withAnimation(MobileMotion.exitSm) {
            toast = nil
        }
    }

    // MARK: - Notifications

    private func registerNotifications() {
        let center = NotificationCenter.default

        syncStatusObserver = center.addObserver(
            forName: CharkleSyncNotifications.didUpdateSyncStatus,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let data = note.userInfo?[CharkleSyncNotifications.statusDataKey] as? Data else { return }
            MainActor.assumeIsolated {
                guard let self,
                      let decoded = try? Self.syncDecoder.decode(SyncStatus.self, from: data) else { return }
                if self.syncStatus != decoded {
                    self.syncStatus = decoded
                }
            }
        }

        progressiveSyncObserver = center.addObserver(
            forName: CharkleSyncNotifications.didSyncProgressively,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let ids = (note.userInfo?[CharkleSyncNotifications.thumbnailAssetIDsKey] as? [String] ?? [])
                .compactMap(UUID.init(uuidString:))
            MainActor.assumeIsolated {
                guard let self else { return }
                if !ids.isEmpty {
                    self.thumbnails.invalidate(assetIDs: ids)
                }
                self.scheduleProgressiveReload()
            }
        }

        completeSyncObserver = center.addObserver(
            forName: CharkleSyncNotifications.didCompleteSync,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scheduleProgressiveReload()
            }
        }

        contentConflictObserver = center.addObserver(
            forName: CharkleSyncNotifications.didResolveContentConflicts,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scheduleProgressiveReload()
                self.showToast(Self.contentConflictMessage, tone: .warning)
            }
        }

        enrichObserver = center.addObserver(
            forName: CharkleCoreNotifications.libraryDidEnrichInBackground,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scheduleProgressiveReload()
            }
        }
    }

    private func scheduleProgressiveReload() {
        progressiveRefreshTask?.cancel()
        progressiveRefreshTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await reloadAll()
        }
    }
}
