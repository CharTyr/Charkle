import CharkleCanvas
import CharkleCore
import Foundation
import SwiftUI

public enum MoodboardGeneratorEntry: String, CaseIterable, Sendable {
    case prompt
    case seedAssets
    case palette
    case selection

    public var label: String {
        switch self {
        case .prompt: "灵感词"
        case .seedAssets: "种子图"
        case .palette: "配色定调"
        case .selection: "当前框选"
        }
    }
}

public enum ToastTone: Sendable {
    case neutral
    case success
    case warning
    case error
}

public struct CharkleToast: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let message: String
    public let iconName: String
    public let tone: ToastTone
    public let actionTitle: String?
    public let duration: Double
    public var isPaused: Bool

    public init(
        id: UUID = UUID(),
        message: String,
        iconName: String = "checkmark.circle.fill",
        tone: ToastTone = .neutral,
        actionTitle: String? = nil,
        duration: Double = 2.6,
        isPaused: Bool = false
    ) {
        self.id = id
        self.message = message
        self.iconName = iconName
        self.tone = tone
        self.actionTitle = actionTitle
        self.duration = duration
        self.isPaused = isPaused
    }
}

public nonisolated struct PendingMoodboardLeavePrompt: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let boardTitle: String
    public let errorMessage: String
    public var isRetrying: Bool

    public init(
        id: UUID = UUID(),
        boardTitle: String,
        errorMessage: String,
        isRetrying: Bool = false
    ) {
        self.id = id
        self.boardTitle = boardTitle
        self.errorMessage = errorMessage
        self.isRetrying = isRetrying
    }
}

public enum InspectorDetailTab: String, CaseIterable, Sendable {
    case info = "信息"
    case similar = "类似项目"
}

public struct QuickLookSeekRequest: Equatable, Sendable {
    public let nonce: UUID
    public let assetID: UUID
    public let seconds: Double
    public let autoPlay: Bool

    public init(
        nonce: UUID = UUID(),
        assetID: UUID,
        seconds: Double,
        autoPlay: Bool = true
    ) {
        self.nonce = nonce
        self.assetID = assetID
        self.seconds = max(0, seconds)
        self.autoPlay = autoPlay
    }
}

/// Top-level UI coordination store: navigation destination, active moodboard target,
/// Quick Look target/playlist, modal presentations, column density, Notch Shelf preferences, and toast queue.
@Observable
public final class AppCoordinatorStore {
    public var selectedDestination: SidebarDestination = .allItems {
        didSet {
            if case .folder(let folderID) = selectedDestination {
                recordFolderVisit(folderID)
            }
        }
    }
    public var activeMoodboardID: UUID?

    /// Most-recently-opened folder IDs (index 0 = most recent), powering `Ctrl+Tab` rapid bounce.
    public private(set) var recentFolderIDs: [UUID] = [] {
        didSet {
            guard recentFolderIDs != oldValue else { return }
            defaults.set(recentFolderIDs.map(\.uuidString), forKey: Keys.recentFolderIDs)
        }
    }

    /// Live set of expanded parent folder IDs in the left Sidebar, shared with the collapsed-rail hover peek.
    public var sidebarExpandedFolderIDs: Set<UUID> = []

    /// Transient hover state for the collapsed left sidebar folder-names peek flyout.
    public var isHoveringCollapsedFolderRail: Bool = false
    public var isHoveringCollapsedFolderPeek: Bool = false
    public var hoveredCollapsedFolderID: UUID? = nil
    public var collapsedFolderRailMinY: CGFloat = 240
    public var collapsedFolderRailMaxY: CGFloat = 520
    public var isCollapsedFolderPeekPresented: Bool = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var collapsedFolderPeekDismissTask: Task<Void, Never>?

    public var quickLookAssetID: UUID?
    public var quickLookPlaylist: [UUID] = [] {
        didSet {
            var map: [UUID: Int] = Dictionary(minimumCapacity: quickLookPlaylist.count)
            for (idx, id) in quickLookPlaylist.enumerated() where map[id] == nil {
                map[id] = idx
            }
            quickLookPlaylistIndexByID = map
        }
    }
    @ObservationIgnored private var quickLookPlaylistIndexByID: [UUID: Int] = [:]
    public var quickLookSeekRequest: QuickLookSeekRequest? = nil
    public private(set) var quickLookDismissRequestToken: UInt64 = 0
    @ObservationIgnored public var focusedStageAssetID: UUID? = nil
    public var pendingGalleryReveal: MasonryRevealRequest?

    public var isJumpAnywherePresented: Bool = false
    public var isVisualFilterBarPresented: Bool = false
    public var isInspectorVisible: Bool = true
    public var selectedInspectorTab: InspectorDetailTab = .info
    public var isMoodboardGeneratorPresented: Bool = false
    public var generatorInitialEntry: MoodboardGeneratorEntry = .prompt
    public var isSmartFolderEditorPresented: Bool = false
    public var editingSmartFolder: SmartFolderRecord?
    public var isSmartDeduplicationPresented: Bool = false
    public var deduplicationInitialFolderID: UUID? = nil
    public var isPinterestDetailImageExpanded: Bool = false

    /// Centered Settings overlay state & deep-link tab routing.
    public var isSettingsPresented: Bool = false
    public var selectedSettingsTab: CharkleSettingsTab = .general

    /// Blocking D2 leave confirmation when leaving an active moodboard whose save failed.
    public var pendingMoodboardLeavePrompt: PendingMoodboardLeavePrompt? = nil

    /// Weak/unowned-free bridge to the active session's leave guard so views can gate leave paths
    /// without widening every SwiftUI view initializer.
    @ObservationIgnored public weak var moodboardLeaveGuard: MoodboardLeaveGuard? = nil

    /// Broadcast synchronously before evaluating moodboard dirty state so inline editors flush drafts.
    public static let willCheckMoodboardUnsavedChangesNotification = MoodboardCanvasNotifications.willCheckUnsavedChanges

    /// First-launch & re-runnable onboarding guide presentation state.
    public var isOnboardingPresented: Bool = false
    public var onboardingRunID: UUID = UUID()
    public var hasCompletedOnboarding: Bool {
        didSet { UserDefaults.standard.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding) }
    }

    public static let collapsedSidebarWidth: CGFloat = SidebarResizeGeometry.collapsedWidth
    public static let defaultSidebarWidth: CGFloat = SidebarResizeGeometry.defaultWidth
    public static let minSidebarWidth: CGFloat = SidebarResizeGeometry.minWidth
    public static let maxSidebarWidth: CGFloat = SidebarResizeGeometry.maxWidth
    public static let defaultInspectorWidth: CGFloat = SidebarResizeGeometry.defaultInspectorWidth
    public static let minInspectorWidth: CGFloat = SidebarResizeGeometry.minInspectorWidth
    public static let maxInspectorWidth: CGFloat = SidebarResizeGeometry.maxInspectorWidth
    public static let minCenterWorkspaceWidth: CGFloat = SidebarResizeGeometry.minCenterWorkspaceWidth

    /// Clamps a requested sidebar width to safe visual bounds (`188...420pt`) while guaranteeing
    /// the center workspace always retains at least `minCenterWorkspaceWidth` when the window narrows.
    public static func clampedSidebarWidth(
        _ rawWidth: CGFloat,
        windowWidth: CGFloat? = nil,
        isInspectorVisible: Bool = false,
        inspectorWidth: CGFloat = defaultInspectorWidth
    ) -> CGFloat {
        SidebarResizeGeometry.clampedWidth(
            rawWidth,
            windowWidth: windowWidth,
            isInspectorVisible: isInspectorVisible,
            inspectorWidth: inspectorWidth
        )
    }

    /// Clamps a requested right Inspector width to safe visual bounds (`260...480pt`) while preserving
    /// center workspace / Quick Look stage headroom.
    public static func clampedInspectorWidth(
        _ rawWidth: CGFloat,
        windowWidth: CGFloat? = nil,
        sidebarOccupiedWidth: CGFloat = 0
    ) -> CGFloat {
        SidebarResizeGeometry.clampedInspectorWidth(
            rawWidth,
            windowWidth: windowWidth,
            sidebarOccupiedWidth: sidebarOccupiedWidth
        )
    }

    /// Collapsible icon-only sidebar rail (⌘\).
    public var isSidebarCollapsed: Bool {
        didSet {
            UserDefaults.standard.set(isSidebarCollapsed, forKey: Keys.sidebarCollapsed)
            if !isSidebarCollapsed {
                dismissCollapsedFolderPeekImmediately()
            }
        }
    }

    /// Persisted user-adjusted expanded sidebar width (`188...420pt`, default `232pt`).
    public var sidebarWidth: CGFloat {
        didSet {
            let clamped = Self.clampedSidebarWidth(sidebarWidth)
            if abs(clamped - sidebarWidth) > 0.01 {
                sidebarWidth = clamped
                return
            }
            UserDefaults.standard.set(Double(clamped), forKey: Keys.sidebarWidth)
        }
    }

    /// Persisted user-adjusted right Inspector width (`260...480pt`, default `300pt`),
    /// shared 1:1 between the main workspace and Quick Look overlay.
    public var inspectorWidth: CGFloat {
        didSet {
            let clamped = Self.clampedInspectorWidth(inspectorWidth)
            if abs(clamped - inspectorWidth) > 0.01 {
                inspectorWidth = clamped
                return
            }
            UserDefaults.standard.set(Double(clamped), forKey: Keys.inspectorWidth)
        }
    }

    /// Gallery layout mode: vertical masonry, justified rows, filmstrip, ring, or compact index view.
    public var galleryLayoutMode: GalleryLayoutMode {
        didSet { defaults.set(galleryLayoutMode.rawValue, forKey: Keys.galleryLayoutMode) }
    }

    /// Global sticky gallery layout mode shared across all folders and sidebar destinations.
    public var defaultGalleryLayoutMode: GalleryLayoutMode {
        didSet { defaults.set(defaultGalleryLayoutMode.rawValue, forKey: Keys.defaultGalleryLayoutMode) }
    }

    /// Legacy per-destination layout override dictionary (cleared whenever the user selects a layout mode
    /// so switching folders never unexpectedly reverts to an outdated view).
    public var destinationLayoutOverrides: [String: String] {
        didSet { defaults.set(destinationLayoutOverrides, forKey: Keys.destinationLayoutOverrides) }
    }

    /// Sub-mode for `GalleryLayoutMode.compactList`: `2` = 2-Column Tactile Index Grid (default), `1` = 1-Column Folio Strip.
    public var compactViewColumnMode: Int {
        didSet {
            let clamped = compactViewColumnMode == 1 ? 1 : 2
            if compactViewColumnMode != clamped {
                compactViewColumnMode = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Keys.compactViewColumnMode)
        }
    }

    /// Deep-link launch request when opening Quick Look directly into Version Diff or Scheme B 2-Way Merge.
    public struct QuickLookDiffLaunchRequest: Equatable, Sendable {
        public let nonce: UUID
        public let baseAssetID: UUID?
        public let targetAssetID: UUID?
        public let openMergePanel: Bool

        public init(
            nonce: UUID = UUID(),
            baseAssetID: UUID? = nil,
            targetAssetID: UUID? = nil,
            openMergePanel: Bool = false
        ) {
            self.nonce = nonce
            self.baseAssetID = baseAssetID
            self.targetAssetID = targetAssetID
            self.openMergePanel = openMergePanel
        }
    }

    public var quickLookDiffRequest: QuickLookDiffLaunchRequest? = nil

    /// Lightweight non-blocking prompt presented when dropping a file matches an existing asset / Version Stack.
    public struct PendingVersionStackPrompt: Identifiable, Equatable, Sendable {
        public enum SourceSurface: String, Equatable, Sendable {
            case mainWorkspace
            case notchShelf
        }

        public let id: UUID
        public let ingestedAssetID: UUID
        public let candidate: VersionStackCandidate
        public var editorNameDraft: String
        public var changeNoteDraft: String
        public let source: SourceSurface

        public init(
            id: UUID = UUID(),
            ingestedAssetID: UUID,
            candidate: VersionStackCandidate,
            editorNameDraft: String? = nil,
            changeNoteDraft: String = "",
            source: SourceSurface = .mainWorkspace
        ) {
            self.id = id
            self.ingestedAssetID = ingestedAssetID
            self.candidate = candidate
            self.editorNameDraft = editorNameDraft ?? candidate.suggestedEditorName ?? ""
            self.changeNoteDraft = changeNoteDraft
            self.source = source
        }
    }

    public var pendingVersionStackPrompt: PendingVersionStackPrompt? = nil

    /// Dual accent source preference: studio cobalt (default) or live macOS system accent.
    public var accentSource: CharkleAccentSource {
        didSet { UserDefaults.standard.set(accentSource.rawValue, forKey: Keys.accentSource) }
    }

    /// Target card width in masonry grid (130pt dense – 420pt editorial).
    public var targetColumnWidth: Double = 228

    /// User-configurable Notch Shelf & Global Hotkey toggles persisted in UserDefaults.
    public var notchShelfEnabled: Bool {
        didSet { UserDefaults.standard.set(notchShelfEnabled, forKey: Keys.notchShelfEnabled) }
    }

    public var notchHoverTriggerEnabled: Bool {
        didSet { UserDefaults.standard.set(notchHoverTriggerEnabled, forKey: Keys.notchHoverTriggerEnabled) }
    }

    public var notchPresentationMode: NotchShelfPresentationMode {
        didSet { UserDefaults.standard.set(notchPresentationMode.rawValue, forKey: Keys.notchPresentationMode) }
    }

    public var globalHotkeysEnabled: Bool {
        didSet { UserDefaults.standard.set(globalHotkeysEnabled, forKey: Keys.globalHotkeysEnabled) }
    }

    public var defaultNotchTargetMode: NotchTargetMode {
        didSet { UserDefaults.standard.set(defaultNotchTargetMode.rawValue, forKey: Keys.defaultNotchTargetMode) }
    }

    /// Runtime flag for Ultra-Low-Resource Minimal Capture Mode (closes main workspace, purges decoded
    /// caches, hides Dock icon, and keeps only the top Notch Shelf capture + Menu Bar icon alive).
    public var isMinimalCaptureMode: Bool = false

    /// Persisted preference: launch directly into Minimal Capture Mode on startup.
    public var launchInMinimalCaptureMode: Bool {
        didSet { UserDefaults.standard.set(launchInMinimalCaptureMode, forKey: Keys.launchInMinimalCaptureMode) }
    }

    /// Persisted preference: closing the main window automatically transitions to Minimal Capture Mode.
    public var enterMinimalModeOnWindowClose: Bool {
        didSet { UserDefaults.standard.set(enterMinimalModeOnWindowClose, forKey: Keys.enterMinimalModeOnWindowClose) }
    }

    /// User-customizable order of cards in the Single-Asset Inspector info tab.
    public var inspectorInfoSectionOrder: [InspectorInfoSection] {
        didSet {
            defaults.set(
                inspectorInfoSectionOrder.map(\.rawValue),
                forKey: Keys.inspectorInfoSectionOrder
            )
        }
    }

    /// Sections explicitly hidden by the user from the right Inspector rail.
    public var hiddenInspectorSections: Set<InspectorInfoSection> {
        didSet {
            guard hiddenInspectorSections != oldValue else { return }
            defaults.set(
                hiddenInspectorSections.map(\.rawValue).sorted(),
                forKey: Keys.inspectorHiddenSections
            )
        }
    }

    /// Sections currently folded in the right Inspector rail (defaults to `[.mediaSpecs]` to reduce information density).
    public var collapsedInspectorSections: Set<InspectorInfoSection> {
        didSet {
            guard collapsedInspectorSections != oldValue else { return }
            defaults.set(
                collapsedInspectorSections.map(\.rawValue).sorted(),
                forKey: Keys.inspectorCollapsedSections
            )
        }
    }

    public static let minInspectorPreviewHeight: CGFloat = 104
    public static let maxInspectorPreviewHeight: CGFloat = 440

    public static func clampedInspectorPreviewHeight(_ rawHeight: CGFloat) -> CGFloat {
        min(maxInspectorPreviewHeight, max(minInspectorPreviewHeight, rawHeight.rounded()))
    }

    /// Optional user-resized preview card height in the right Inspector (`nil` = automatic natural ratio fit).
    public var inspectorPreviewHeight: CGFloat? {
        didSet {
            if let height = inspectorPreviewHeight {
                let clamped = Self.clampedInspectorPreviewHeight(height)
                if abs(clamped - height) > 0.01 {
                    inspectorPreviewHeight = clamped
                    return
                }
                defaults.set(Double(clamped), forKey: Keys.inspectorPreviewHeight)
            } else {
                defaults.removeObject(forKey: Keys.inspectorPreviewHeight)
            }
        }
    }

    /// Persistent user-reordered left Sidebar major section sequence (`library`, `exploration`, `moodboards`, `smartFolders`, `folders`, `tags`).
    public var sidebarSectionOrder: [SidebarSectionID] {
        didSet {
            guard sidebarSectionOrder != oldValue else { return }
            defaults.set(sidebarSectionOrder.map(\.rawValue), forKey: Keys.sidebarSectionOrder)
        }
    }

    public var isSidebarSectionOrderCustomized: Bool {
        sidebarSectionOrder != SidebarSectionID.defaultOrder
    }

    /// Quick Look preview layout (`fillLeft` / `cinema`), per-format rules, and default-paused video preference.
    public var quickLookPreferences: QuickLookPreviewPreferences {
        didSet {
            guard quickLookPreferences != oldValue else { return }
            if let encoded = try? JSONEncoder().encode(quickLookPreferences) {
                UserDefaults.standard.set(encoded, forKey: Keys.quickLookPreviewPreferences)
            }
        }
    }

    public var autoPlayVideo: Bool {
        get { quickLookPreferences.autoPlayVideo }
        set { quickLookPreferences.autoPlayVideo = newValue }
    }

    public func resolvedQuickLookMode(for asset: AssetRecord) -> QuickLookPreviewMode {
        quickLookPreferences.resolvedMode(for: asset)
    }

    public var isInspectorSectionOrderCustomized: Bool {
        inspectorInfoSectionOrder != InspectorInfoSection.defaultOrder
    }

    public var isInspectorVisibilityOrOrderCustomized: Bool {
        isInspectorSectionOrderCustomized || hiddenInspectorSections != InspectorInfoSection.defaultHiddenSections
    }

    public var isInspectorLayoutCustomized: Bool {
        isInspectorVisibilityOrOrderCustomized
            || collapsedInspectorSections != InspectorInfoSection.defaultCollapsedSections
            || inspectorPreviewHeight != nil
    }

    public var toasts: [CharkleToast] = []

    private struct ToastTimerRecord {
        var task: Task<Void, Never>?
        var remaining: Double
        var startedAt: Date?
    }

    public static let maxQueuedToasts: Int = 24

    @ObservationIgnored private var toastTimers: [UUID: ToastTimerRecord] = [:]
    @ObservationIgnored private var toastActions: [UUID: @MainActor () -> Void] = [:]
    @ObservationIgnored private var isToastStackPaused: Bool = false

    public enum RenameFileWithTitle: String, Sendable {
        case ask
        case always
    }

    public var renameFileWithTitle: RenameFileWithTitle {
        didSet { defaults.set(renameFileWithTitle.rawValue, forKey: Keys.renameFileWithTitle) }
    }

    public var localImportMode: LocalImportMode {
        didSet { defaults.set(localImportMode.rawValue, forKey: Keys.localImportMode) }
    }

    private enum Keys {
        static let renameFileWithTitle = "charkle.renameFileWithTitle"
        static let localImportMode = "charkle.localImportMode"
        static let notchShelfEnabled = "charkle.notchShelfEnabled"
        static let notchHoverTriggerEnabled = "charkle.notchHoverTriggerEnabled"
        static let notchPresentationMode = "charkle.notchPresentationMode"
        static let globalHotkeysEnabled = "charkle.globalHotkeysEnabled"
        static let defaultNotchTargetMode = "charkle.defaultNotchTargetMode"
        static let launchInMinimalCaptureMode = "charkle.launchInMinimalCaptureMode"
        static let enterMinimalModeOnWindowClose = "charkle.enterMinimalModeOnWindowClose"
        static let sidebarCollapsed = "charkle.sidebarCollapsed"
        static let sidebarWidth = "charkle.sidebarWidth"
        static let inspectorWidth = "charkle.inspectorWidth"
        static let galleryLayoutMode = "charkle.galleryLayoutMode"
        static let defaultGalleryLayoutMode = "charkle.defaultGalleryLayoutMode"
        static let destinationLayoutOverrides = "charkle.destinationLayoutOverrides"
        static let didMigrateUnifiedGalleryLayout = "charkle.didMigrateUnifiedGalleryLayout"
        static let compactViewColumnMode = "charkle.compactViewColumnMode"
        static let accentSource = "charkle.accentSource"
        static let hasCompletedOnboarding = "charkle.hasCompletedOnboarding"
        static let inspectorInfoSectionOrder = "charkle.inspectorInfoSectionOrder"
        static let inspectorHiddenSections = "charkle.inspectorHiddenSections"
        static let inspectorCollapsedSections = "charkle.inspectorCollapsedSections"
        static let inspectorPreviewHeight = "charkle.inspectorPreviewHeight"
        static let sidebarSectionOrder = "charkle.sidebarSectionOrder"
        static let recentFolderIDs = "charkle.recentFolderIDs"
        static let quickLookPreviewPreferences = "charkle.quickLookPreviewPreferences"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.renameFileWithTitle = defaults.string(forKey: Keys.renameFileWithTitle)
            .flatMap(RenameFileWithTitle.init(rawValue:)) ?? .ask
        self.localImportMode = defaults.string(forKey: Keys.localImportMode)
            .flatMap(LocalImportMode.init(rawValue:)) ?? .ask
        self.notchShelfEnabled = defaults.object(forKey: Keys.notchShelfEnabled) as? Bool ?? true
        self.notchHoverTriggerEnabled = defaults.object(forKey: Keys.notchHoverTriggerEnabled) as? Bool ?? true
        self.notchPresentationMode = defaults.string(forKey: Keys.notchPresentationMode)
            .flatMap(NotchShelfPresentationMode.init(rawValue:)) ?? .alwaysShowRecent
        self.globalHotkeysEnabled = defaults.object(forKey: Keys.globalHotkeysEnabled) as? Bool ?? true
        self.defaultNotchTargetMode = defaults.string(forKey: Keys.defaultNotchTargetMode)
            .flatMap(NotchTargetMode.init(rawValue:)) ?? .inbox
        let launchMinimal = defaults.object(forKey: Keys.launchInMinimalCaptureMode) as? Bool ?? false
        self.launchInMinimalCaptureMode = launchMinimal
        self.enterMinimalModeOnWindowClose = defaults.object(forKey: Keys.enterMinimalModeOnWindowClose) as? Bool ?? false
        self.isMinimalCaptureMode = launchMinimal
        self.isSidebarCollapsed = defaults.object(forKey: Keys.sidebarCollapsed) as? Bool ?? false
        let storedSidebarWidth = defaults.object(forKey: Keys.sidebarWidth) as? Double
        self.sidebarWidth = storedSidebarWidth.map { Self.clampedSidebarWidth(CGFloat($0)) } ?? Self.defaultSidebarWidth
        let storedInspectorWidth = defaults.object(forKey: Keys.inspectorWidth) as? Double
        self.inspectorWidth = storedInspectorWidth.map { Self.clampedInspectorWidth(CGFloat($0)) } ?? Self.defaultInspectorWidth
        let storedOverrides = (defaults.dictionary(forKey: Keys.destinationLayoutOverrides) as? [String: String]) ?? [:]
        let storedDefaultLayout = defaults.string(forKey: Keys.defaultGalleryLayoutMode)
            .flatMap(GalleryLayoutMode.init(rawValue:))
        let storedCurrentLayout = defaults.string(forKey: Keys.galleryLayoutMode)
            .flatMap(GalleryLayoutMode.init(rawValue:))
        let migratedAllItemsLayout = storedOverrides["allItems"]
            .flatMap(GalleryLayoutMode.init(rawValue:))
        let didMigrateUnifiedLayout = defaults.bool(forKey: Keys.didMigrateUnifiedGalleryLayout)
        let resolvedLayout: GalleryLayoutMode
        if didMigrateUnifiedLayout {
            resolvedLayout = storedDefaultLayout ?? storedCurrentLayout ?? .verticalMasonry
        } else {
            // One-time migration from legacy per-destination preferences to sticky global layout:
            // 1. Honor the user's explicit choice on `allItems` (primary workspace) if recorded,
            //    even when Settings's `defaultGalleryLayoutMode` still sat at `.verticalMasonry`.
            // 2. When no per-destination overrides exist, honor the user's active `galleryLayoutMode`
            //    ahead of untouched defaults.
            // 3. Otherwise fall back to `storedDefaultLayout` -> `storedCurrentLayout` -> `.verticalMasonry`.
            if let migratedAllItemsLayout {
                resolvedLayout = migratedAllItemsLayout
            } else if storedOverrides.isEmpty {
                resolvedLayout = storedCurrentLayout ?? storedDefaultLayout ?? .verticalMasonry
            } else {
                resolvedLayout = storedDefaultLayout ?? storedCurrentLayout ?? .verticalMasonry
            }
            defaults.set(true, forKey: Keys.didMigrateUnifiedGalleryLayout)
        }
        self.galleryLayoutMode = resolvedLayout
        self.defaultGalleryLayoutMode = resolvedLayout
        self.destinationLayoutOverrides = [:]
        if !storedOverrides.isEmpty {
            defaults.set([String: String](), forKey: Keys.destinationLayoutOverrides)
        }
        if storedDefaultLayout != resolvedLayout {
            defaults.set(resolvedLayout.rawValue, forKey: Keys.defaultGalleryLayoutMode)
        }
        if storedCurrentLayout != resolvedLayout {
            defaults.set(resolvedLayout.rawValue, forKey: Keys.galleryLayoutMode)
        }
        let storedCompactCols = defaults.object(forKey: Keys.compactViewColumnMode) as? Int
        self.compactViewColumnMode = (storedCompactCols == 1) ? 1 : 2
        self.accentSource = defaults.string(forKey: Keys.accentSource)
            .flatMap(CharkleAccentSource.init(rawValue:)) ?? .studio
        self.hasCompletedOnboarding = defaults.object(forKey: Keys.hasCompletedOnboarding) as? Bool ?? false
        let storedOrder = defaults.stringArray(forKey: Keys.inspectorInfoSectionOrder) ?? []
        self.inspectorInfoSectionOrder = InspectorInfoSection.normalizedOrder(from: storedOrder)
        let storedHidden = defaults.stringArray(forKey: Keys.inspectorHiddenSections) ?? []
        self.hiddenInspectorSections = InspectorInfoSection.normalizedSectionSet(from: storedHidden)
        if let storedCollapsed = defaults.stringArray(forKey: Keys.inspectorCollapsedSections) {
            self.collapsedInspectorSections = InspectorInfoSection.normalizedSectionSet(from: storedCollapsed)
        } else {
            self.collapsedInspectorSections = InspectorInfoSection.defaultCollapsedSections
        }
        if let storedPreviewHeight = defaults.object(forKey: Keys.inspectorPreviewHeight) as? Double,
           storedPreviewHeight.isFinite, storedPreviewHeight > 0 {
            self.inspectorPreviewHeight = Self.clampedInspectorPreviewHeight(CGFloat(storedPreviewHeight))
        } else {
            self.inspectorPreviewHeight = nil
        }
        let storedSidebarSections = defaults.stringArray(forKey: Keys.sidebarSectionOrder) ?? []
        self.sidebarSectionOrder = SidebarSectionID.normalizedOrder(from: storedSidebarSections)
        let storedRecentFolders = defaults.stringArray(forKey: Keys.recentFolderIDs) ?? []
        self.recentFolderIDs = storedRecentFolders.compactMap(UUID.init(uuidString:))
        if let rawPrefs = defaults.data(forKey: Keys.quickLookPreviewPreferences),
           let decodedPrefs = try? JSONDecoder().decode(QuickLookPreviewPreferences.self, from: rawPrefs) {
            self.quickLookPreferences = decodedPrefs
        } else {
            self.quickLookPreferences = QuickLookPreviewPreferences()
        }
    }

    public static func layoutDestinationKey(for destination: SidebarDestination) -> String? {
        switch destination {
        case .allItems:
            "allItems"
        case .inbox:
            "inbox"
        case .untagged:
            "untagged"
        case .recent:
            "recent"
        case .trash:
            "trash"
        case .folder(let id):
            "folder:\(id.uuidString)"
        case .smartFolder(let id):
            "smartFolder:\(id.uuidString)"
        case .tag(let name):
            "tag:\(name.lowercased())"
        case .moodboardsHome, .moodboard, .pinterest:
            nil
        }
    }

    /// Updates the gallery layout mode globally so every folder and sidebar destination stays fixed
    /// on the user's chosen view instead of snapping back to stale per-folder overrides.
    public func selectGalleryLayoutModeForCurrentDestination(_ mode: GalleryLayoutMode) {
        if galleryLayoutMode != mode {
            galleryLayoutMode = mode
        }
        if defaultGalleryLayoutMode != mode {
            defaultGalleryLayoutMode = mode
        }
        if !destinationLayoutOverrides.isEmpty {
            destinationLayoutOverrides = [:]
        }
    }

    /// Keeps gallery layout mode aligned with the user's sticky global choice when switching destinations.
    public func applySavedLayoutMode(for destination: SidebarDestination) {
        guard Self.layoutDestinationKey(for: destination) != nil else { return }
        if galleryLayoutMode != defaultGalleryLayoutMode {
            galleryLayoutMode = defaultGalleryLayoutMode
        }
    }

    /// Updates the global gallery layout mode (from Settings / Onboarding) and applies it across all destinations.
    public func setDefaultGalleryLayoutMode(_ mode: GalleryLayoutMode) {
        if defaultGalleryLayoutMode != mode {
            defaultGalleryLayoutMode = mode
        }
        if !destinationLayoutOverrides.isEmpty {
            destinationLayoutOverrides = [:]
        }
        if galleryLayoutMode != mode {
            galleryLayoutMode = mode
        }
    }

    public func moveInspectorSection(_ dragged: InspectorInfoSection, toTarget target: InspectorInfoSection) {
        let updated = InspectorInfoSection.moving(dragged, toTarget: target, in: inspectorInfoSectionOrder)
        if updated != inspectorInfoSectionOrder {
            inspectorInfoSectionOrder = updated
        }
    }

    public func moveInspectorSectionToTop(_ section: InspectorInfoSection) {
        let updated = InspectorInfoSection.movingToTop(section, in: inspectorInfoSectionOrder)
        if updated != inspectorInfoSectionOrder {
            inspectorInfoSectionOrder = updated
        }
    }

    public func moveInspectorSectionToBottom(_ section: InspectorInfoSection) {
        let updated = InspectorInfoSection.movingToBottom(section, in: inspectorInfoSectionOrder)
        if updated != inspectorInfoSectionOrder {
            inspectorInfoSectionOrder = updated
        }
    }

    public func stepInspectorSection(_ section: InspectorInfoSection, delta: Int, visibleSections: [InspectorInfoSection]) {
        let updated = InspectorInfoSection.stepping(section, delta: delta, visible: visibleSections, in: inspectorInfoSectionOrder)
        if updated != inspectorInfoSectionOrder {
            inspectorInfoSectionOrder = updated
        }
    }

    public func resetInspectorSectionOrder() {
        if inspectorInfoSectionOrder != InspectorInfoSection.defaultOrder {
            inspectorInfoSectionOrder = InspectorInfoSection.defaultOrder
        }
    }

    public func isInspectorSectionHidden(_ section: InspectorInfoSection) -> Bool {
        hiddenInspectorSections.contains(section)
    }

    public func setInspectorSectionHidden(_ section: InspectorInfoSection, hidden: Bool) {
        var next = hiddenInspectorSections
        if hidden {
            next.insert(section)
        } else {
            next.remove(section)
        }
        if next != hiddenInspectorSections {
            hiddenInspectorSections = next
        }
    }

    public func toggleInspectorSectionHidden(_ section: InspectorInfoSection) {
        setInspectorSectionHidden(section, hidden: !isInspectorSectionHidden(section))
    }

    public func isInspectorSectionCollapsed(_ section: InspectorInfoSection) -> Bool {
        collapsedInspectorSections.contains(section)
    }

    public func setInspectorSectionCollapsed(_ section: InspectorInfoSection, collapsed: Bool) {
        var next = collapsedInspectorSections
        if collapsed {
            next.insert(section)
        } else {
            next.remove(section)
        }
        if next != collapsedInspectorSections {
            collapsedInspectorSections = next
        }
    }

    public func toggleInspectorSectionCollapsed(_ section: InspectorInfoSection) {
        setInspectorSectionCollapsed(section, collapsed: !isInspectorSectionCollapsed(section))
    }

    public func expandAllInspectorSections() {
        if !collapsedInspectorSections.isEmpty {
            collapsedInspectorSections = []
        }
    }

    public func resetInspectorCustomization() {
        if inspectorInfoSectionOrder != InspectorInfoSection.defaultOrder {
            inspectorInfoSectionOrder = InspectorInfoSection.defaultOrder
        }
        if hiddenInspectorSections != InspectorInfoSection.defaultHiddenSections {
            hiddenInspectorSections = InspectorInfoSection.defaultHiddenSections
        }
        if collapsedInspectorSections != InspectorInfoSection.defaultCollapsedSections {
            collapsedInspectorSections = InspectorInfoSection.defaultCollapsedSections
        }
        if inspectorPreviewHeight != nil {
            inspectorPreviewHeight = nil
        }
    }

    public func setInspectorPreviewHeight(_ height: CGFloat?) {
        if let height {
            let clamped = Self.clampedInspectorPreviewHeight(height)
            if inspectorPreviewHeight != clamped {
                inspectorPreviewHeight = clamped
            }
        } else if inspectorPreviewHeight != nil {
            inspectorPreviewHeight = nil
        }
    }

    public func resetInspectorPreviewHeight() {
        setInspectorPreviewHeight(nil)
    }

    public func moveSidebarSection(_ dragged: SidebarSectionID, toTarget target: SidebarSectionID) {
        let updated = SidebarSectionID.moving(dragged, toTarget: target, in: sidebarSectionOrder)
        if updated != sidebarSectionOrder {
            sidebarSectionOrder = updated
        }
    }

    public func stepSidebarSection(_ section: SidebarSectionID, delta: Int, visibleSections: [SidebarSectionID]) {
        let updated = SidebarSectionID.stepping(section, delta: delta, visible: visibleSections, in: sidebarSectionOrder)
        if updated != sidebarSectionOrder {
            sidebarSectionOrder = updated
        }
    }

    public func moveSidebarSectionToTop(_ section: SidebarSectionID) {
        let updated = SidebarSectionID.movingToTop(section, in: sidebarSectionOrder)
        if updated != sidebarSectionOrder {
            sidebarSectionOrder = updated
        }
    }

    public func moveSidebarSectionToBottom(_ section: SidebarSectionID) {
        let updated = SidebarSectionID.movingToBottom(section, in: sidebarSectionOrder)
        if updated != sidebarSectionOrder {
            sidebarSectionOrder = updated
        }
    }

    public func resetSidebarSectionOrder() {
        if sidebarSectionOrder != SidebarSectionID.defaultOrder {
            sidebarSectionOrder = SidebarSectionID.defaultOrder
        }
    }

    /// Records a folder visit at the front of the MRU stack (`Ctrl+Tab` bounces between the top two).
    public func recordFolderVisit(_ folderID: UUID) {
        var history = RecentFolderHistory(folderIDs: recentFolderIDs)
        history.recordVisit(folderID)
        if history.folderIDs != recentFolderIDs {
            recentFolderIDs = history.folderIDs
        }
    }

    /// Resolves the target folder for `Ctrl+Tab`: bounces between the two most recently opened valid folders,
    /// or returns the most recent valid folder when currently viewing a non-folder destination.
    public func nextRecentFolderTarget(validFolderIDs: Set<UUID>) -> UUID? {
        let activeFolderID: UUID? = if case .folder(let currentID) = selectedDestination { currentID } else { nil }
        return RecentFolderHistory(folderIDs: recentFolderIDs)
            .nextToggleTarget(activeFolderID: activeFolderID, validFolderIDs: validFolderIDs)
    }

    // MARK: - Collapsed Left Sidebar Immediate Folder Peek

    public func beginHoveringCollapsedFolderRail(folderID: UUID?) {
        collapsedFolderPeekDismissTask?.cancel()
        collapsedFolderPeekDismissTask = nil
        isHoveringCollapsedFolderRail = true
        if let folderID {
            hoveredCollapsedFolderID = folderID
        }
        if !isCollapsedFolderPeekPresented {
            isCollapsedFolderPeekPresented = true
        }
    }

    public func endHoveringCollapsedFolderRail() {
        isHoveringCollapsedFolderRail = false
        scheduleCollapsedFolderPeekDismissIfNeeded()
    }

    public func setHoveringCollapsedFolderPeek(_ hovering: Bool) {
        if hovering {
            collapsedFolderPeekDismissTask?.cancel()
            collapsedFolderPeekDismissTask = nil
            isHoveringCollapsedFolderPeek = true
        } else {
            isHoveringCollapsedFolderPeek = false
            scheduleCollapsedFolderPeekDismissIfNeeded()
        }
    }

    public func dismissCollapsedFolderPeekImmediately() {
        collapsedFolderPeekDismissTask?.cancel()
        collapsedFolderPeekDismissTask = nil
        isHoveringCollapsedFolderRail = false
        isHoveringCollapsedFolderPeek = false
        hoveredCollapsedFolderID = nil
        if isCollapsedFolderPeekPresented {
            isCollapsedFolderPeekPresented = false
        }
    }

    private func scheduleCollapsedFolderPeekDismissIfNeeded() {
        collapsedFolderPeekDismissTask?.cancel()
        collapsedFolderPeekDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard let self, !Task.isCancelled else { return }
            if !self.isHoveringCollapsedFolderRail && !self.isHoveringCollapsedFolderPeek {
                self.isCollapsedFolderPeekPresented = false
                self.hoveredCollapsedFolderID = nil
            }
        }
    }

    public var isModalOverlayPresented: Bool {
        quickLookAssetID != nil
            || isSettingsPresented
            || isJumpAnywherePresented
            || isOnboardingPresented
            || isMoodboardGeneratorPresented
            || isSmartFolderEditorPresented
            || isSmartDeduplicationPresented
            || pendingMoodboardLeavePrompt != nil
    }

    public func guardLeavingActiveMoodboardIfNeeded(
        onPromptWillShow: (@MainActor () -> Void)? = nil,
        onProceed: @escaping @MainActor () -> Void,
        onStay: (@MainActor () -> Void)? = nil
    ) {
        guard let guarder = moodboardLeaveGuard else {
            onProceed()
            return
        }
        guarder.guardLeavingIfNeeded(
            onPromptWillShow: onPromptWillShow,
            onProceed: onProceed,
            onStay: onStay
        )
    }

    public func presentSmartDeduplication(folderID: UUID? = nil) {
        deduplicationInitialFolderID = folderID
        closeQuickLook()
        closeSettings()
        if isJumpAnywherePresented { isJumpAnywherePresented = false }
        if isOnboardingPresented { isOnboardingPresented = false }
        isSmartDeduplicationPresented = true
    }

    public func closeSmartDeduplication() {
        if isSmartDeduplicationPresented {
            isSmartDeduplicationPresented = false
        }
        deduplicationInitialFolderID = nil
    }

    public func openSettings(tab: CharkleSettingsTab? = nil) {
        if let tab, selectedSettingsTab != tab {
            selectedSettingsTab = tab
        }
        closeQuickLook()
        closeSmartDeduplication()
        if isJumpAnywherePresented { isJumpAnywherePresented = false }
        if isOnboardingPresented { isOnboardingPresented = false }
        if !isSettingsPresented { isSettingsPresented = true }
    }

    public func closeSettings() {
        if isSettingsPresented { isSettingsPresented = false }
    }

    public static let didRequestOnboardingPresentationNotification = Notification.Name("com.charkle.didRequestOnboardingPresentation")

    public func presentOnboardingIfFirstLaunch() {
        guard !hasCompletedOnboarding, !isOnboardingPresented else { return }
        onboardingRunID = UUID()
        isOnboardingPresented = true
    }

    public func presentOnboarding() {
        onboardingRunID = UUID()
        isOnboardingPresented = true
        NotificationCenter.default.post(name: Self.didRequestOnboardingPresentationNotification, object: nil)
    }

    public func completeOnboarding() {
        hasCompletedOnboarding = true
        isOnboardingPresented = false
    }

    public var isViewingMoodboard: Bool {
        if case .moodboard = selectedDestination { return true }
        return false
    }

    public func openMoodboard(_ id: UUID) {
        activeMoodboardID = id
        selectedDestination = .moodboard(id)
    }

    public func presentMoodboardGenerator(entry: MoodboardGeneratorEntry = .prompt) {
        generatorInitialEntry = entry
        isMoodboardGeneratorPresented = true
    }

    public func openQuickLook(
        assetID: UUID,
        playlist: [UUID],
        seekToSeconds: Double? = nil,
        autoPlayOnSeek: Bool = true
    ) {
        if let seekToSeconds {
            quickLookSeekRequest = QuickLookSeekRequest(
                assetID: assetID,
                seconds: seekToSeconds,
                autoPlay: autoPlayOnSeek
            )
        } else {
            quickLookSeekRequest = nil
        }
        quickLookPlaylist = playlist
        quickLookAssetID = assetID
    }

    public func requestQuickLookSeek(assetID: UUID, seconds: Double, autoPlay: Bool = true) {
        quickLookSeekRequest = QuickLookSeekRequest(
            assetID: assetID,
            seconds: seconds,
            autoPlay: autoPlay
        )
    }

    public func openQuickLookInDiff(
        assetID: UUID,
        baseAssetID: UUID? = nil,
        targetAssetID: UUID? = nil,
        openMergePanel: Bool = false,
        playlist: [UUID]
    ) {
        quickLookDiffRequest = QuickLookDiffLaunchRequest(
            baseAssetID: baseAssetID,
            targetAssetID: targetAssetID,
            openMergePanel: openMergePanel
        )
        openQuickLook(assetID: assetID, playlist: playlist.isEmpty ? [assetID] : playlist)
    }

    public func requestQuickLookDismiss() {
        guard quickLookAssetID != nil else { return }
        quickLookDismissRequestToken &+= 1
    }

    public func closeQuickLook() {
        if quickLookAssetID != nil {
            quickLookAssetID = nil
        }
        if !quickLookPlaylist.isEmpty {
            quickLookPlaylist.removeAll()
        }
        quickLookDiffRequest = nil
        quickLookSeekRequest = nil
    }

    public func requestRevealAssetInGallery(_ assetID: UUID) {
        pendingGalleryReveal = MasonryRevealRequest(assetID: assetID)
    }

    public func stepQuickLook(delta: Int) {
        guard let current = quickLookAssetID,
              !quickLookPlaylist.isEmpty else { return }
        let idx: Int
        if let cached = quickLookPlaylistIndexByID[current],
           cached < quickLookPlaylist.count,
           quickLookPlaylist[cached] == current {
            idx = cached
        } else if let linear = quickLookPlaylist.firstIndex(of: current) {
            idx = linear
        } else {
            return
        }
        let count = quickLookPlaylist.count
        let nextIdx = ((idx + delta) % count + count) % count
        quickLookAssetID = quickLookPlaylist[nextIdx]
    }

    @discardableResult
    public func showToast(
        _ message: String,
        icon: String = "checkmark.circle.fill",
        tone: ToastTone = .neutral,
        duration: Double? = nil,
        actionTitle: String? = nil,
        onAction: (@MainActor () -> Void)? = nil
    ) -> UUID {
        let resolvedDuration = duration ?? (actionTitle != nil ? 4.8 : 2.6)
        let toast = CharkleToast(
            message: message,
            iconName: icon,
            tone: tone,
            actionTitle: actionTitle,
            duration: resolvedDuration,
            isPaused: isToastStackPaused
        )
        toasts.append(toast)
        if let onAction {
            toastActions[toast.id] = onAction
        }
        while toasts.count > Self.maxQueuedToasts {
            let evicted = toasts.removeFirst()
            cleanupToastResources(evicted.id)
        }
        if isToastStackPaused {
            toastTimers[toast.id] = ToastTimerRecord(task: nil, remaining: resolvedDuration, startedAt: nil)
        } else {
            scheduleToastDismiss(id: toast.id, remaining: resolvedDuration)
        }
        return toast.id
    }

    public func pauseToast(_ id: UUID) {
        guard let idx = toasts.firstIndex(where: { $0.id == id }), !toasts[idx].isPaused else { return }
        toasts[idx].isPaused = true
        if var record = toastTimers[id] {
            record.task?.cancel()
            record.task = nil
            if let startedAt = record.startedAt {
                record.remaining = max(0.35, record.remaining - Date().timeIntervalSince(startedAt))
                record.startedAt = nil
            }
            toastTimers[id] = record
        }
    }

    public func resumeToast(_ id: UUID) {
        guard let idx = toasts.firstIndex(where: { $0.id == id }), toasts[idx].isPaused else { return }
        toasts[idx].isPaused = false
        let remaining = toastTimers[id]?.remaining ?? toasts[idx].duration
        scheduleToastDismiss(id: id, remaining: remaining)
    }

    public func pauseAllToasts() {
        isToastStackPaused = true
        for toast in toasts {
            pauseToast(toast.id)
        }
    }

    public func resumeAllToasts() {
        isToastStackPaused = false
        for toast in toasts {
            resumeToast(toast.id)
        }
    }

    public func dismissAllToasts() {
        isToastStackPaused = false
        for toast in toasts {
            cleanupToastResources(toast.id)
        }
        toasts.removeAll()
    }

    public func triggerToastAction(_ id: UUID) {
        let action = toastActions.removeValue(forKey: id)
        dismissToast(id)
        action?()
    }

    public func dismissToast(_ id: UUID) {
        cleanupToastResources(id)
        toasts.removeAll { $0.id == id }
        if toasts.isEmpty {
            isToastStackPaused = false
        }
    }

    private func scheduleToastDismiss(id: UUID, remaining: Double) {
        guard remaining > 0 else { return }
        toastTimers[id]?.task?.cancel()
        let task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled, let self else { return }
            self.dismissToast(id)
        }
        toastTimers[id] = ToastTimerRecord(task: task, remaining: remaining, startedAt: Date())
    }

    private func cleanupToastResources(_ id: UUID) {
        toastTimers[id]?.task?.cancel()
        toastTimers.removeValue(forKey: id)
        toastActions.removeValue(forKey: id)
    }
}
