import AppKit
import CharkleCanvas
import CharkleCore
import SwiftUI
import UniformTypeIdentifiers
import os

private let appLogger = Logger(subsystem: "com.charkle.app", category: "Lifecycle")

/// Central @MainActor runtime container wiring the `CharkleCore` engine facade to the 4 domain stores,
/// MacBook Notch Shelf controller, and Carbon Global Hotkey manager.
@Observable
public final class CharkleRuntime {
    public static let shared = CharkleRuntime()

    public private(set) var state: CharkleRuntimeState
    public private(set) var isRetryingLibraryOpen: Bool = false
    public let coordinator: AppCoordinatorStore
    public let appUpdater: AppUpdateStore

    @ObservationIgnored private let libraryDirectory: URL
    @ObservationIgnored private let engineFactory: @Sendable () throws -> any CharkleEngineProtocol
    @ObservationIgnored private let useIsolatedTestServices: Bool

    public var activeSession: CharkleLiveSession? {
        if case .ready(let session) = state { return session }
        return nil
    }

    public var recoveryFailure: LibraryStartupFailure? {
        if case .recovery(let failure) = state { return failure }
        return nil
    }

    public var isReady: Bool {
        activeSession != nil
    }

    public var shouldBypassWindowCloseGuard: Bool {
        isTerminating || isTransitioningMinimalMode
    }

    public var hasUnsavedMoodboardChanges: Bool {
        guard let session = activeSession else { return false }
        session.leaveGuard.flushEditingDraftsSynchronously()
        return session.moodboards.hasUnsavedChanges
    }

    public func guardLeavingActiveMoodboardIfNeeded(
        onPromptWillShow: (@MainActor () -> Void)? = nil,
        onProceed: @escaping @MainActor () -> Void,
        onStay: (@MainActor () -> Void)? = nil
    ) {
        guard let session = activeSession else {
            onProceed()
            return
        }
        session.leaveGuard.guardLeavingIfNeeded(
            onPromptWillShow: onPromptWillShow,
            onProceed: onProceed,
            onStay: onStay
        )
    }

    public func guardLeavingActiveMoodboardForTermination(sender: NSApplication) {
        guard let session = activeSession else {
            sender.reply(toApplicationShouldTerminate: true)
            return
        }
        var didReply = false
        let replyOnce: @MainActor (Bool) -> Void = { [weak self] shouldTerminate in
            guard !didReply else { return }
            didReply = true
            if shouldTerminate {
                self?.isTerminating = true
            }
            sender.reply(toApplicationShouldTerminate: shouldTerminate)
        }
        session.leaveGuard.guardLeavingIfNeeded(
            preferNativeAlertWhenNoVisibleWindow: true,
            ensureMainWindowVisible: { [weak self] in
                self?.activateMainWindow()
            },
            onProceed: {
                replyOnce(true)
            },
            onStay: {
                replyOnce(false)
            }
        )
    }

    private var notchController: NotchShelfController?
    private let hotkeyManager = GlobalHotkeyManager()
    @ObservationIgnored
    private var hasStartedAppKitServices: Bool = false
    @ObservationIgnored
    private nonisolated(unsafe) var externalRefreshObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var syncCompletedObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var syncConflictObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var syncProgressiveObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var progressiveMetadataRefreshTask: Task<Void, Never>?
    @ObservationIgnored
    private var progressiveMetadataPendingBoards: Bool = false
    @ObservationIgnored
    private var progressiveMetadataNeedsAnotherPass: Bool = false
    @ObservationIgnored
    private nonisolated(unsafe) var appBecomeActiveObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var systemDidWakeObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var onboardingRequestObserver: NSObjectProtocol?
    @ObservationIgnored
    private nonisolated(unsafe) var windowWillCloseObserver: NSObjectProtocol?
    @ObservationIgnored
    private var lastForegroundSyncDate: Date = .distantPast
    @ObservationIgnored
    private var lastSystemWakeDate: Date = .distantPast
    @ObservationIgnored
    public var openMainWindowHandler: (() -> Void)?
    @ObservationIgnored
    private var isTerminating: Bool = false
    @ObservationIgnored
    private var isTransitioningMinimalMode: Bool = false
    @ObservationIgnored
    private nonisolated(unsafe) var externalRefreshDebounceTask: Task<Void, Never>?

    #if DEBUG
    static func debugAppSupportDirectory(from arguments: [String] = ProcessInfo.processInfo.arguments) -> URL? {
        guard let flagIndex = arguments.firstIndex(of: "-CharkleAppSupportDirectory"),
              arguments.indices.contains(flagIndex + 1) else {
            return nil
        }
        let rawPath = arguments[flagIndex + 1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else { return nil }
        let expanded = (rawPath as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }
    #endif

    public init(
        libraryDirectory: URL? = nil,
        useIsolatedTestServices: Bool = false,
        engineFactory: (@Sendable () throws -> any CharkleEngineProtocol)? = nil
    ) {
        #if DEBUG
        let resolvedDirectory = libraryDirectory ?? Self.debugAppSupportDirectory() ?? CharkleEngineFactory.defaultLibraryDirectory()
        #else
        let resolvedDirectory = libraryDirectory ?? CharkleEngineFactory.defaultLibraryDirectory()
        #endif
        let resolvedFactory: @Sendable () throws -> any CharkleEngineProtocol = engineFactory ?? {
            try CharkleEngineFactory.makeDefault(appSupportDirectory: resolvedDirectory)
        }
        self.libraryDirectory = resolvedDirectory
        self.engineFactory = resolvedFactory
        self.useIsolatedTestServices = useIsolatedTestServices
        let coordinatorStore = AppCoordinatorStore()
        self.coordinator = coordinatorStore
        self.appUpdater = AppUpdateStore()

        do {
            let resolvedEngine = try resolvedFactory()
            self.state = .ready(
                CharkleLiveSession(
                    engine: resolvedEngine,
                    coordinator: coordinatorStore,
                    useIsolatedTestServices: useIsolatedTestServices
                )
            )
        } catch {
            appLogger.error("Default engine init failed (\(error.localizedDescription, privacy: .public)); entering blocking recovery state")
            self.state = .recovery(LibraryStartupFailure.from(error: error, libraryDirectory: resolvedDirectory))
        }

        // IMPORTANT (macOS 15 compatibility):
        // Never instantiate `NSHostingView` / `NSPanel` (NotchShelfController) or touch `NSApp`
        // synchronously inside `init()`. On macOS 15.x, creating an `NSHostingView` during
        // `AppGraph.init` / scene construction clears thread-local `AGSubgraph.current`, causing an
        // immediate `AttributeGraph/Attribute.swift:485: attempting to create attribute with no subgraph`
        // trap. AppKit services are started strictly after launch via `startAppKitServicesIfNeeded()`.
    }

    /// Re-attempts opening the real library engine when in `.recovery` state.
    /// On success, rebuilds a fresh `CharkleLiveSession`, transitions to `.ready`, and starts AppKit services.
    @discardableResult
    public func retryOpenLibrary() async -> Bool {
        if isReady { return true }
        guard !isRetryingLibraryOpen else { return false }
        isRetryingLibraryOpen = true
        defer { isRetryingLibraryOpen = false }

        let factory = self.engineFactory
        let result: Result<any CharkleEngineProtocol, any Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try factory())
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let resolvedEngine):
            let session = CharkleLiveSession(
                engine: resolvedEngine,
                coordinator: coordinator,
                useIsolatedTestServices: useIsolatedTestServices
            )
            state = .ready(session)
            startAppKitServicesIfNeeded()
            return true
        case .failure(let error):
            appLogger.error("Retry library open failed (\(error.localizedDescription, privacy: .public))")
            state = .recovery(LibraryStartupFailure.from(error: error, libraryDirectory: libraryDirectory))
            return false
        }
    }

    deinit {
        if let observer = externalRefreshObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        if let observer = syncCompletedObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = syncConflictObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = syncProgressiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        progressiveMetadataRefreshTask?.cancel()
        if let observer = appBecomeActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = systemDidWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        if let observer = onboardingRequestObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = windowWillCloseObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        externalRefreshDebounceTask?.cancel()
    }

    /// Starts AppKit windows (`NotchShelfController`), Carbon hotkeys, notification observers,
    /// and Dock icon customization strictly after `NSApplication` & `AppGraph` have finished launching.
    /// No-ops while in `.recovery` state so zero background writes or capture hooks can run.
    public func startAppKitServicesIfNeeded() {
        guard !hasStartedAppKitServices else { return }
        guard !useIsolatedTestServices else { return }
        guard let session = activeSession else { return }
        guard NSApp != nil else { return }
        hasStartedAppKitServices = true

        setupNotchAndHotkeys(session: session)
        setupExternalAgentLiveRefresh()
        setupRemoteSyncObservers()
        setupOnboardingFocusObserver()
        setupWindowCloseObserver()
        session.extensionBridge.startIfEnabled()
        CharkleAppIconManager.shared.applyCurrentIcon(updateBundleFileIcon: false)
        if coordinator.isMinimalCaptureMode || coordinator.launchInMinimalCaptureMode {
            applyMinimalCaptureMode(announce: false)
        }
        appUpdater.checkForUpdatesIfDueOnLaunch { [weak self] update in
            guard let self, self.isReady else { return }
            self.coordinator.showToast(
                "发现新版本 \(update.tagName)",
                icon: "arrow.down.circle.fill",
                tone: .neutral,
                duration: 6.5,
                actionTitle: "查看更新"
            ) { [weak self] in
                self?.activateMainWindow()
                self?.appUpdater.isUpdateSheetPresented = true
            }
        }
    }

    public func markTerminating() {
        isTerminating = true
        if let session = activeSession {
            session.library.stopOriginalsWatcherForTermination()
            session.moodboards.triggerImmediateSaveFlush()
            session.extensionBridge.stop()
        }
        appUpdater.cancelBackgroundWorkForTermination()
    }

    private func isMainWorkspaceWindow(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel) else { return false }
        guard window.canBecomeMain else { return false }
        let identifier = window.identifier?.rawValue.lowercased() ?? ""
        if identifier.contains("statusbar") || identifier.contains("menubar") || identifier.contains("settings") {
            return false
        }
        return true
    }

    private func setupWindowCloseObserver() {
        windowWillCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(60))
                guard let self, !self.isTerminating, !self.isTransitioningMinimalMode else { return }
                guard self.coordinator.enterMinimalModeOnWindowClose,
                      !self.coordinator.isMinimalCaptureMode else { return }
                let hasRemainingMain = (NSApp?.windows ?? []).contains {
                    ($0.isVisible || $0.isMiniaturized) && self.isMainWorkspaceWindow($0)
                }
                if !hasRemainingMain {
                    self.enterMinimalCaptureMode()
                }
            }
        }
    }

    public func enterMinimalCaptureMode() {
        guard isReady else { return }
        startAppKitServicesIfNeeded()
        guardLeavingActiveMoodboardIfNeeded { [weak self] in
            self?.applyMinimalCaptureMode(announce: true)
        }
    }

    private func applyMinimalCaptureMode(announce: Bool) {
        guard let session = activeSession else { return }
        if !coordinator.notchShelfEnabled {
            coordinator.notchShelfEnabled = true
        }
        coordinator.isMinimalCaptureMode = true
        coordinator.closeQuickLook()
        coordinator.closeSettings()
        coordinator.isJumpAnywherePresented = false
        coordinator.isMoodboardGeneratorPresented = false
        coordinator.isSmartFolderEditorPresented = false
        coordinator.closeSmartDeduplication()

        notchController?.setMinimalCaptureMode(true)
        session.library.enterMinimalCaptureMode()
        session.moodboards.enterMinimalCaptureMode()
        RemoteImageMemoryCache.shared.clearAll()
        URLCache.shared.removeAllCachedResponses()

        if let app = NSApp {
            isTransitioningMinimalMode = true
            for window in app.windows where isMainWorkspaceWindow(window) {
                window.orderOut(nil)
                window.close()
            }
            isTransitioningMinimalMode = false
            app.setActivationPolicy(.accessory)
        }

        Task { @MainActor [weak self] in
            guard let self, let currentSession = self.activeSession else { return }
            await currentSession.library.refreshMinimalMetadataOnly()
            await currentSession.moodboards.refreshBoards()
        }

        if announce {
            notchController?.flashConfirmation("已切换至极简刘海模式，保留顶部采集与最近素材")
        }
    }

    public func exitMinimalCaptureMode(openMainWindow: Bool = true) {
        guard let session = activeSession else { return }
        let wasMinimal = coordinator.isMinimalCaptureMode
        coordinator.isMinimalCaptureMode = false
        notchController?.setMinimalCaptureMode(false)
        session.library.exitMinimalCaptureMode()

        if let app = NSApp {
            if app.activationPolicy() != .regular {
                app.setActivationPolicy(.regular)
                CharkleAppIconManager.shared.applyCurrentIcon(updateBundleFileIcon: false)
            }
            app.activate(ignoringOtherApps: true)
        }

        if openMainWindow {
            bringOrOpenMainWindow()
        }

        if wasMinimal {
            Task { @MainActor [weak self] in
                guard let self, let currentSession = self.activeSession else { return }
                await currentSession.library.refreshAll()
                await currentSession.moodboards.refreshBoards()
                await currentSession.syncAndAI.loadAll()
                if self.coordinator.activeMoodboardID == nil {
                    self.coordinator.activeMoodboardID = currentSession.moodboards.boards.first?.id
                }
            }
        }
    }

    public func toggleMinimalCaptureMode() {
        guard isReady else { return }
        startAppKitServicesIfNeeded()
        if coordinator.isMinimalCaptureMode {
            exitMinimalCaptureMode(openMainWindow: true)
        } else {
            enterMinimalCaptureMode()
        }
    }

    private func setupOnboardingFocusObserver() {
        onboardingRequestObserver = NotificationCenter.default.addObserver(
            forName: AppCoordinatorStore.didRequestOnboardingPresentationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.focusMainWindowForOnboarding()
            }
        }
    }

    public func rerunOnboarding() {
        guard isReady else { return }
        startAppKitServicesIfNeeded()
        coordinator.presentOnboarding()
    }

    private func focusMainWindowForOnboarding() {
        coordinator.closeSettings()
        guard let app = NSApp else { return }
        for window in app.windows {
            let identifier = window.identifier?.rawValue.lowercased() ?? ""
            let title = window.title.lowercased()
            let isSettingsWindow = identifier.contains("settings")
                || title == "settings"
                || title == "设置"
                || title.contains("偏好设置")
                || title.contains("charkle 设置")
            if isSettingsWindow {
                window.close()
            }
        }
        activateMainWindow()
    }

    private func setupRemoteSyncObservers() {
        syncProgressiveObserver = NotificationCenter.default.addObserver(
            forName: CharkleSyncNotifications.didSyncProgressively,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let kind = notification.userInfo?[CharkleSyncNotifications.progressKindKey] as? String
            let thumbnailIDs = notification.userInfo?[CharkleSyncNotifications.thumbnailAssetIDsKey] as? [UUID]
            let hasBoards = notification.userInfo?[CharkleSyncNotifications.hasBoardsKey] as? Bool ?? false
            MainActor.assumeIsolated {
                guard let self, let session = self.activeSession else { return }
                if kind == CharkleSyncNotifications.progressKindThumbnails, let thumbnailIDs, !thumbnailIDs.isEmpty {
                    session.library.thumbnailLoader.invalidate(assetIDs: thumbnailIDs)
                    return
                }
                if kind == CharkleSyncNotifications.progressKindMetadata {
                    if hasBoards {
                        self.progressiveMetadataPendingBoards = true
                    }
                    if self.progressiveMetadataRefreshTask != nil {
                        self.progressiveMetadataNeedsAnotherPass = true
                        return
                    }
                    self.progressiveMetadataRefreshTask = Task { @MainActor [weak self] in
                        defer { self?.progressiveMetadataRefreshTask = nil }
                        while let self, !Task.isCancelled, let currentSession = self.activeSession {
                            self.progressiveMetadataNeedsAnotherPass = false
                            let refreshBoards = self.progressiveMetadataPendingBoards
                            self.progressiveMetadataPendingBoards = false
                            if self.coordinator.isMinimalCaptureMode {
                                await currentSession.library.refreshMinimalMetadataOnly()
                                if refreshBoards {
                                    await currentSession.moodboards.refreshBoards()
                                }
                            } else {
                                await currentSession.library.refreshAll()
                                if refreshBoards {
                                    await currentSession.moodboards.refreshBoards()
                                    if let activeBoardID = currentSession.moodboards.activeBoard?.id {
                                        await currentSession.moodboards.reloadActiveBoardIfNeeded(id: activeBoardID)
                                    }
                                }
                            }
                            if !self.progressiveMetadataNeedsAnotherPass {
                                break
                            }
                        }
                    }
                }
            }
        }

        syncCompletedObserver = NotificationCenter.default.addObserver(
            forName: CharkleSyncNotifications.didCompleteSync,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let discovered = notification.userInfo?[CharkleSyncNotifications.discoveredCountKey] as? Int ?? 0
            let downloaded = notification.userInfo?[CharkleSyncNotifications.downloadedOpsKey] as? Int ?? 0
            let renames = notification.userInfo?[CharkleSyncNotifications.reconciledRenamesKey] as? Int ?? 0
            let boards = notification.userInfo?[CharkleSyncNotifications.updatedBoardsKey] as? Int ?? 0
            Task { @MainActor [weak self] in
                guard let self, let session = self.activeSession else { return }
                if self.coordinator.isMinimalCaptureMode {
                    await session.library.refreshMinimalMetadataOnly()
                    await session.moodboards.refreshBoards()
                    return
                }
                await session.library.refreshAll()
                await session.moodboards.refreshBoards()
                if let activeBoardID = session.moodboards.activeBoard?.id {
                    await session.moodboards.reloadActiveBoardIfNeeded(id: activeBoardID)
                }
                await session.syncAndAI.refreshSyncStatus()
                if discovered > 0 {
                    self.coordinator.showToast("从云端目录发现并导入 \(discovered) 项新素材", icon: "icloud.and.arrow.down.fill", tone: .success)
                } else if downloaded > 0 || boards > 0 || renames > 0 {
                    self.coordinator.showToast("已同步云端最新变更", icon: "checkmark.icloud.fill")
                }
            }
        }

        syncConflictObserver = NotificationCenter.default.addObserver(
            forName: CharkleSyncNotifications.didResolveContentConflicts,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let session = self.activeSession, !self.coordinator.isMinimalCaptureMode else { return }
                await session.library.refreshAll()
                self.coordinator.showToast(
                    "发现同步冲突，已把两个版本都保留在「历史版本」里",
                    icon: "square.stack.3d.up.fill",
                    tone: .warning,
                    duration: 4.8
                )
            }
        }

        systemDidWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.lastSystemWakeDate = Date()
            }
        }

        appBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let session = self.activeSession, !self.coordinator.isMinimalCaptureMode else { return }
                let now = Date()
                // Avoid poking network/NFS mounts immediately upon Mac sleep wake
                guard now.timeIntervalSince(self.lastSystemWakeDate) >= 15 else { return }
                guard let cooldown = DriveSyncConfig.foregroundSyncCooldownSeconds(
                    for: session.syncAndAI.syncConfig.autoSyncIntervalSeconds
                ) else { return }
                // Share a single cooldown clock with background and manual sync completions.
                let lastSync = max(
                    self.lastForegroundSyncDate,
                    session.syncAndAI.syncStatus.lastSyncedAt ?? .distantPast
                )
                guard now.timeIntervalSince(lastSync) >= cooldown else { return }
                self.lastForegroundSyncDate = now
                _ = await session.syncAndAI.syncQuietlyIfReady()
            }
        }

        // Trigger one quiet initial scan shortly after launch so files dropped in Google Drive while
        // Charkle was closed are automatically ingested without blocking first-paint.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard let self, let session = self.activeSession, !self.coordinator.isMinimalCaptureMode else { return }
            self.lastForegroundSyncDate = Date()
            _ = await session.syncAndAI.syncQuietlyIfReady()
        }
    }

    private func setupExternalAgentLiveRefresh() {
        externalRefreshObserver = DistributedNotificationCenter.default().addObserver(
            forName: ExternalAgentNotifier.libraryChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let info = notification.userInfo
            let boardIDString = info?["boardID"] as? String
            let summary = info?["summary"] as? String
            let boardID = boardIDString.flatMap(UUID.init(uuidString:))
            Task { @MainActor [weak self] in
                guard let self, self.isReady else { return }
                self.externalRefreshDebounceTask?.cancel()
                self.externalRefreshDebounceTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled, let self, let session = self.activeSession else { return }
                    self.externalRefreshDebounceTask = nil
                    if self.coordinator.isMinimalCaptureMode {
                        await session.library.refreshMinimalMetadataOnly()
                        await session.moodboards.refreshBoards()
                        return
                    }
                    await session.library.refreshAll()
                    await session.moodboards.refreshBoards()
                    if let boardID {
                        await session.moodboards.reloadActiveBoardIfNeeded(id: boardID)
                    }
                    if let summary, !summary.isEmpty {
                        self.coordinator.showToast(summary, icon: "bolt.horizontal.circle.fill")
                    }
                }
            }
        }
    }

    private func setupNotchAndHotkeys(session: CharkleLiveSession) {
        notchController = NotchShelfController(
            coordinator: coordinator,
            library: session.library,
            moodboards: session.moodboards,
            onCaptureArea: { [weak self] in
                self?.captureRegionScreenshot()
            },
            onCollectClipboard: { [weak self] in
                self?.collectClipboard()
            },
            onOpenMainWindow: { [weak self] in
                self?.activateMainWindow()
            }
        )

        session.library.originalDownloads.onBackgroundStatus = { [weak self] message, isActive in
            guard let self, let currentSession = self.activeSession else { return }
            if !isActive {
                guard !currentSession.library.originalDownloads.batches.contains(where: \.isActive) else { return }
                notchController?.clearOriginalDownloadProcessing()
            }
            guard coordinator.notchShelfEnabled,
                  !NSApplication.shared.windows.contains(where: {
                      isMainWorkspaceWindow($0) && !$0.isMiniaturized && $0.occlusionState.contains(.visible)
                  }) else {
                // Main window became visible or shelf was disabled while downloading: clear any stuck shelf spinner.
                notchController?.clearOriginalDownloadProcessing()
                return
            }
            if isActive {
                notchController?.showOriginalDownloadProcessing(message)
            } else {
                notchController?.flashConfirmation(message)
            }
        }
        syncHotkeys(enabled: coordinator.globalHotkeysEnabled)
    }

    public func syncHotkeys(enabled: Bool) {
        if enabled && isReady {
            hotkeyManager.register { [weak self] action in
                guard let self, self.isReady else { return }
                switch action {
                case .captureArea:
                    self.captureRegionScreenshot()
                case .toggleNotchShelf:
                    self.toggleNotchShelf()
                case .quickPasteClipboard:
                    self.collectClipboard()
                }
            }
        } else {
            hotkeyManager.unregister()
        }
    }

    public func toggleNotchShelf() {
        guard isReady else { return }
        startAppKitServicesIfNeeded()
        notchController?.toggle()
    }

    public func syncDefaultNotchTarget(_ mode: NotchTargetMode) {
        notchController?.shelfState.targetMode = mode
    }

    public func activateMainWindow() {
        startAppKitServicesIfNeeded()
        if isReady && coordinator.isMinimalCaptureMode {
            exitMinimalCaptureMode(openMainWindow: true)
            return
        }
        guard let app = NSApp else { return }
        if app.activationPolicy() != .regular {
            app.setActivationPolicy(.regular)
            CharkleAppIconManager.shared.applyCurrentIcon(updateBundleFileIcon: false)
        }
        app.activate(ignoringOtherApps: true)
        bringOrOpenMainWindow()
    }

    private func bringOrOpenMainWindow() {
        guard let app = NSApp else { return }
        if let window = app.windows.first(where: { isMainWorkspaceWindow($0) && !$0.isMiniaturized }) {
            window.makeKeyAndOrderFront(nil)
        } else if let miniaturized = app.windows.first(where: { isMainWorkspaceWindow($0) && $0.isMiniaturized }) {
            miniaturized.deminiaturize(nil)
            miniaturized.makeKeyAndOrderFront(nil)
        } else {
            openMainWindowHandler?()
            Task { @MainActor [weak self] in
                guard let self, let app = NSApp else { return }
                app.activate(ignoringOtherApps: true)
                app.windows.first(where: { self.isMainWorkspaceWindow($0) })?.makeKeyAndOrderFront(nil)
            }
        }
    }

    public func captureRegionScreenshot() {
        guard let session = activeSession else { return }
        Task {
            guard let url = await ScreenshotCapturer.capture(mode: .area) else { return }
            let (folderID, boardID, destLabel) = currentCaptureTarget(session: session)
            let created = await session.library.ingest([.fileURL(url)], targetFolderID: folderID, targetBoardID: boardID)
            if let boardID, !created.isEmpty {
                if !coordinator.isMinimalCaptureMode {
                    await session.moodboards.reloadActiveBoardIfNeeded(id: boardID)
                }
                await session.moodboards.refreshBoards()
            }
            try? FileManager.default.removeItem(at: url)
            guard !created.isEmpty else {
                let errMsg = session.library.lastError ?? "截图保存失败"
                coordinator.showToast(errMsg, icon: "exclamationmark.triangle", tone: .warning)
                notchController?.flashConfirmation(errMsg)
                return
            }
            let msg = "截图已存入「\(destLabel)」(\(created.count) 项)"
            coordinator.showToast(msg, icon: "camera.viewfinder", tone: .success)
            notchController?.flashConfirmation(msg)
        }
    }

    public func collectClipboard() {
        guard let session = activeSession else { return }
        let inputs = ClipboardCollector.extractInputs(from: .general)
        guard !inputs.isEmpty else {
            coordinator.showToast("剪贴板暂无可收藏的图片、链接或文本", icon: "doc.on.clipboard", tone: .warning)
            return
        }
        let override: LocalImportMode? = session.library.internalPasteboardAssets() == nil ? nil : .copy
        let hasSocialPost = inputs.contains { input in
            if case .webURL(let url, _, _) = input { return SocialPostURLParser.parse(url) != nil }
            return false
        }
        let hasGitHubRepo = inputs.contains { input in
            if case .webURL(let url, _, _) = input { return GitHubRepoURLParser.parse(url) != nil }
            return false
        }
        let hasGenericWebURL = inputs.contains { input in
            if case .webURL(let url, _, _) = input {
                return SocialPostURLParser.parse(url) == nil && GitHubRepoURLParser.parse(url) == nil
            }
            return false
        }
        let (folderID, boardID, destLabel) = currentCaptureTarget(session: session)
        if hasSocialPost {
            notchController?.showProcessing("正在保存推文及媒体…")
        } else if hasGitHubRepo {
            notchController?.showProcessing("正在解析 GitHub 仓库…")
        } else if hasGenericWebURL {
            notchController?.showProcessing("正在解析网页缩略图…")
            coordinator.showToast("正在解析网页缩略图…", icon: "safari")
        }
        Task {
            guard let plan = await LocalFileImportCoordinator.prepare(
                inputs, surface: .background, override: override, coordinator: coordinator, library: session.library
            ) else { return }
            let created = await session.library.ingest(plan.inputs, targetFolderID: folderID, targetBoardID: boardID)
            if let boardID, !created.isEmpty {
                if !coordinator.isMinimalCaptureMode {
                    await session.moodboards.reloadActiveBoardIfNeeded(id: boardID)
                }
                await session.moodboards.refreshBoards()
            }
            guard !created.isEmpty else {
                let errMsg = session.library.lastError ?? "收藏失败或该素材已存在"
                coordinator.showToast(errMsg, icon: "exclamationmark.triangle", tone: .warning)
                notchController?.flashConfirmation(errMsg)
                return
            }
            let count = created.count
            let msg: String
            let icon: String
            if hasSocialPost {
                msg = "已保存推文及媒体至「\(destLabel)」(\(count) 项)"
                icon = "checkmark.circle.fill"
            } else if hasGitHubRepo {
                msg = "已收藏 GitHub 仓库至「\(destLabel)」(\(count) 项)"
                icon = "checkmark.circle.fill"
            } else if hasGenericWebURL {
                msg = "已收藏网页书签至「\(destLabel)」(\(count) 项)"
                icon = "safari"
            } else {
                msg = "剪贴板已收入「\(destLabel)」(\(count) 项)"
                icon = "doc.on.clipboard.fill"
            }
            if let completionSummary = await LocalFileImportCoordinator.finish(
                plan,
                created: created,
                coordinator: coordinator,
                importedSummary: msg,
                successIcon: icon
            ) {
                notchController?.flashConfirmation(completionSummary)
            } else {
                coordinator.showToast(msg, icon: icon, tone: .success)
                notchController?.flashConfirmation(msg)
            }
        }
    }

    /// Presents a general multi-select file/folder open panel and routes chosen URLs through
    /// the exact same main-window import pipeline used by gallery drag-and-drop.
    public func presentFileImportPanel(targetFolderID: UUID? = nil) {
        guard let session = activeSession else { return }
        activateMainWindow()
        let panel = NSOpenPanel()
        panel.title = "选择要导入的素材"
        panel.message = "选择一个或多个图片、视频、文档或文件夹。"
        panel.prompt = "导入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let resolvedFolderID: UUID? = {
            if let targetFolderID { return targetFolderID }
            if case .folder(let currentID) = coordinator.selectedDestination {
                return currentID
            }
            return nil
        }()
        let inputs = panel.urls.map { CaptureInput.fileURL($0) }
        LocalFileImportCoordinator.importExternalInputs(
            inputs,
            targetFolderID: resolvedFolderID,
            override: nil,
            coordinator: coordinator,
            library: session.library,
            moodboards: session.moodboards
        )
    }

    public func presentMaterialPackageImportPanel(targetFolderID: UUID? = nil) {
        guard let session = activeSession else { return }
        activateMainWindow()
        let panel = NSOpenPanel()
        panel.title = "导入素材包 / PureRef 场景（.eaglepack / .library / .pur）"
        panel.message = "选择一个或多个 .pur PureRef 场景、.eaglepack 素材包、.library 素材库或 .zip 包，将自动解析素材、目录层级与情绪板排版。"
        panel.prompt = "导入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        var allowed: [UTType] = [.zip, .folder]
        if let purType = UTType(filenameExtension: "pur") {
            allowed.insert(purType, at: 0)
        }
        if let packType = UTType(filenameExtension: "eaglepack") {
            allowed.insert(packType, at: 0)
        }
        if let libType = UTType(filenameExtension: "library") {
            allowed.insert(libType, at: 1)
        }
        panel.allowedContentTypes = allowed

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let selectedURLs = panel.urls
        let resolvedFolderID: UUID? = {
            if let targetFolderID { return targetFolderID }
            if case .folder(let currentID) = coordinator.selectedDestination {
                return currentID
            }
            return nil
        }()

        let pureRefURLs = selectedURLs.filter { PureRefCodec.isPureRefFileURL($0) }
        let packageURLs = selectedURLs.filter { !PureRefCodec.isPureRefFileURL($0) }
        if !pureRefURLs.isEmpty && packageURLs.isEmpty {
            importPureRefURLs(pureRefURLs, targetFolderID: resolvedFolderID)
            return
        }

        coordinator.showToast(
            selectedURLs.count == 1
                ? "正在解析并导入「\(selectedURLs[0].lastPathComponent)」…"
                : "正在解析并导入 \(selectedURLs.count) 个文件…",
            icon: "shippingbox"
        )

        Task {
            let purResults = pureRefURLs.isEmpty
                ? []
                : await session.library.importPureRefScenes(urls: pureRefURLs, targetFolderID: resolvedFolderID, createMoodboard: true)
            if !purResults.isEmpty {
                await session.moodboards.refreshBoards()
            }
            let results = packageURLs.isEmpty
                ? []
                : await session.library.importMaterialPackages(
                    urls: packageURLs,
                    targetFolderID: resolvedFolderID
                )
            let totalAssets = results.reduce(0) { $0 + $1.importedAssets.count }
                + purResults.reduce(0) { $0 + $1.importedAssets.count }
            let totalFolders = results.reduce(0) { $0 + $1.createdFolderCount } + purResults.count
            guard (!results.isEmpty || !purResults.isEmpty), (totalAssets > 0 || totalFolders > 0) else {
                let err = session.library.lastError ?? "未在所选文件中发现可导入的素材内容"
                coordinator.showToast(err, icon: "exclamationmark.triangle", tone: .warning)
                return
            }

            if results.count == 1 && purResults.isEmpty, let rootID = results[0].rootFolderID {
                guardLeavingActiveMoodboardIfNeeded { [weak runtime = self] in
                    guard let runtime, let currentSession = runtime.activeSession else { return }
                    runtime.coordinator.selectedDestination = .folder(rootID)
                    Task { await currentSession.library.applyDestination(.folder(rootID)) }
                }
            }
            let summary: String
            if results.count == 1 && purResults.isEmpty {
                let name = results[0].packageName
                summary = totalFolders > 0
                    ? "已导入「\(name)」：新建 \(totalFolders) 个文件夹，收入 \(totalAssets) 项素材"
                    : "已导入「\(name)」：收入 \(totalAssets) 项素材"
            } else {
                summary = totalFolders > 0
                    ? "已完成导入：新建 \(totalFolders) 个文件夹，收入 \(totalAssets) 项素材"
                    : "已完成导入：收入 \(totalAssets) 项素材"
            }
            coordinator.showToast(summary, icon: "shippingbox.fill", tone: .success)
        }
    }

    public func presentPureRefImportPanel(targetFolderID: UUID? = nil) {
        guard isReady else { return }
        activateMainWindow()
        let panel = NSOpenPanel()
        panel.title = "导入 PureRef 场景（.pur）"
        panel.message = "选择 .pur 场景文件，将自动提取全部图片导入独立文件夹，并按原画布排版与便签生成 Charkle 情绪板。"
        panel.prompt = "导入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if let purType = UTType(filenameExtension: "pur") {
            panel.allowedContentTypes = [purType]
        } else {
            panel.allowedContentTypes = [.data]
        }

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let resolvedFolderID: UUID? = {
            if let targetFolderID { return targetFolderID }
            if case .folder(let currentID) = coordinator.selectedDestination {
                return currentID
            }
            return nil
        }()
        importPureRefURLs(panel.urls, targetFolderID: resolvedFolderID)
    }

    private func importPureRefURLs(_ urls: [URL], targetFolderID: UUID?) {
        guard let session = activeSession else { return }
        coordinator.showToast(
            urls.count == 1
                ? "正在解析 PureRef「\(urls[0].deletingPathExtension().lastPathComponent)」…"
                : "正在解析 \(urls.count) 个 PureRef 场景…",
            icon: "square.grid.2x2"
        )
        Task {
            let results = await session.library.importPureRefScenes(
                urls: urls,
                targetFolderID: targetFolderID,
                createMoodboard: true
            )
            await session.moodboards.refreshBoards()

            let totalAssets = results.reduce(0) { $0 + $1.importedAssets.count }
            let totalNotes = results.reduce(0) { $0 + $1.importedNoteCount }
            guard !results.isEmpty, (totalAssets > 0 || totalNotes > 0) else {
                coordinator.showToast(
                    session.library.lastError ?? "未能从所选 .pur 文件中提取到有效图片或便签",
                    icon: "exclamationmark.triangle",
                    tone: .warning
                )
                return
            }

            if results.count == 1, let first = results.first {
                let notePart = first.importedNoteCount > 0 ? "、\(first.importedNoteCount) 条便签" : ""
                let msg = "已导入 PureRef「\(first.sceneName)」：\(first.importedAssets.count) 张图\(notePart)"
                if let boardID = first.createdBoardID {
                    coordinator.showToast(
                        msg,
                        icon: "square.grid.2x2.fill",
                        tone: .success,
                        actionTitle: "打开情绪板",
                        onAction: { [weak runtime = self] in
                            runtime?.guardLeavingActiveMoodboardIfNeeded { [weak runtime] in
                                runtime?.coordinator.openMoodboard(boardID)
                            }
                        }
                    )
                } else {
                    coordinator.showToast(msg, icon: "square.grid.2x2.fill", tone: .success)
                }
                if let rootID = first.rootFolderID {
                    guardLeavingActiveMoodboardIfNeeded { [weak runtime = self] in
                        guard let runtime, let currentSession = runtime.activeSession else { return }
                        runtime.coordinator.selectedDestination = .folder(rootID)
                        Task { await currentSession.library.applyDestination(.folder(rootID)) }
                    }
                }
            } else {
                coordinator.showToast(
                    "已导入 \(results.count) 个 PureRef 场景：共收入 \(totalAssets) 张素材并生成情绪板",
                    icon: "square.grid.2x2.fill",
                    tone: .success
                )
            }
        }
    }

    public func syncNowFromMenuBar() {
        guard let session = activeSession else { return }
        Task {
            if let report = await session.syncAndAI.syncNow() {
                if coordinator.isMinimalCaptureMode {
                    await session.library.refreshMinimalMetadataOnly()
                } else {
                    await session.library.refreshAll()
                }
                await session.moodboards.refreshBoards()
                let msg = "同步完成：上传 \(report.uploadedOps) / 拉取 \(report.downloadedOps) / 新发现 \(report.discoveredRemoteAssets)"
                coordinator.showToast(msg, icon: "checkmark.icloud.fill", tone: .success)
                if coordinator.isMinimalCaptureMode {
                    notchController?.flashConfirmation("云端同步完成")
                }
            } else {
                let err = session.syncAndAI.errorMessage ?? "同步未完成，请检查存储与同步设置"
                coordinator.showToast(err, icon: "exclamationmark.icloud", tone: .warning)
                if coordinator.isMinimalCaptureMode {
                    notchController?.flashConfirmation(err)
                }
            }
        }
    }

    private func currentCaptureTarget(session: CharkleLiveSession) -> (folderID: UUID?, boardID: UUID?, label: String) {
        guard let state = notchController?.shelfState else {
            return (nil, nil, "收件箱")
        }
        switch state.targetMode {
        case .inbox:
            return (nil, nil, "收件箱")
        case .folder:
            let fid = state.selectedFolderID
                ?? session.library.folderHierarchyRoots.first?.folder.id
                ?? session.library.folders.first?.id
            let name = fid.flatMap { session.library.folder(byID: $0)?.name } ?? "收件箱"
            return (fid, nil, name)
        case .activeMoodboard:
            let bid = coordinator.activeMoodboardID ?? session.moodboards.boards.first?.id
            let name = session.moodboards.boards.first(where: { $0.id == bid })?.title ?? "活跃情绪板"
            return (nil, bid, name)
        }
    }
}

final class CharkleAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        if CharkleRuntime.shared.isReady,
           UserDefaults.standard.bool(forKey: "charkle.launchInMinimalCaptureMode") {
            NSApp.setActivationPolicy(.accessory)
        } else {
            NSApp.setActivationPolicy(.regular)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Defer Notch NSPanel / NSHostingView & Dock icon setup until the next MainActor turn,
        // strictly outside SwiftUI's AppGraph / AttributeGraph scene bootstrap transaction.
        Task { @MainActor in
            CharkleRuntime.shared.startAppKitServicesIfNeeded()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Task { @MainActor in
            CharkleRuntime.shared.activateMainWindow()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let runtime = CharkleRuntime.shared
        guard runtime.hasUnsavedMoodboardChanges else {
            return .terminateNow
        }
        runtime.guardLeavingActiveMoodboardForTermination(sender: sender)
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        CharkleRuntime.shared.markTerminating()
    }
}

private struct MainWindowSceneHost: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    let runtime: CharkleRuntime

    var body: some View {
        let accentSource = runtime.coordinator.accentSource
        Group {
            switch runtime.state {
            case .recovery(let failure):
                LibraryRecoveryView(
                    failure: failure,
                    isRetrying: runtime.isRetryingLibraryOpen,
                    onRetry: {
                        Task { await runtime.retryOpenLibrary() }
                    },
                    onRevealLocation: {
                        LibraryRecoveryActions.revealLibraryLocation(for: failure)
                    },
                    onQuit: {
                        NSApplication.shared.terminate(nil)
                    }
                )
            case .ready(let session):
                MainWindowView(
                    coordinator: runtime.coordinator,
                    library: session.library,
                    moodboards: session.moodboards,
                    syncAndAI: session.syncAndAI,
                    quickstartHints: session.quickstartHints,
                    onToggleNotch: { runtime.toggleNotchShelf() },
                    onCaptureArea: { runtime.captureRegionScreenshot() },
                    onCollectClipboard: { runtime.collectClipboard() },
                    onChooseFiles: { runtime.presentFileImportPanel() },
                    onSyncHotkeysEnabled: { runtime.syncHotkeys(enabled: $0) },
                    onSyncDefaultNotchTarget: { runtime.syncDefaultNotchTarget($0) },
                    onEnterMinimalCaptureMode: { runtime.enterMinimalCaptureMode() },
                    onImportMaterialPackage: { runtime.presentMaterialPackageImportPanel() },
                    onImportPureRef: { runtime.presentPureRefImportPanel() },
                    onAppReady: { runtime.startAppKitServicesIfNeeded() }
                )
                .id(session.id)
                .environment(\.charkleExtensionBridge, session.extensionBridge)
                .sheet(
                    isPresented: Binding(
                        get: { runtime.appUpdater.isUpdateSheetPresented },
                        set: { runtime.appUpdater.isUpdateSheetPresented = $0 }
                    )
                ) {
                    AppUpdateSheetView(
                        appUpdater: runtime.appUpdater,
                        onPrepareQuitForUpdate: { runtime.markTerminating() }
                    )
                    .environment(\.charkleAccentSource, accentSource)
                    .tint(CharkleTheme.accent(for: colorScheme, source: accentSource))
                }
            }
        }
        .environment(\.charkleAccentSource, accentSource)
        .environment(\.charkleAppUpdater, runtime.appUpdater)
        .tint(CharkleTheme.accent(for: colorScheme, source: accentSource))
        .onAppear {
            runtime.openMainWindowHandler = {
                openWindow(id: "main")
            }
        }
    }
}

private struct CharkleMenuBarContentView: View {
    @Environment(\.openWindow) private var openWindow
    let runtime: CharkleRuntime

    private func menuBarSyncLabel(session: CharkleLiveSession) -> String {
        let enabled = session.syncAndAI.syncConfig.enabledBackends
        if enabled.count > 1 {
            return "立即同步全部后端（\(enabled.count)）"
        }
        switch session.syncAndAI.syncConfig.mode {
        case .localOnly: return "立即扫描本地素材库"
        case .iCloudDrive: return "立即同步 iCloud Drive"
        case .webDAV: return "立即同步 WebDAV"
        case .directAPIWithGDirect, .gdirectMount: return "立即同步 Google Drive"
        }
    }

    private func registerWindowOpener() {
        runtime.openMainWindowHandler = {
            openWindow(id: "main")
        }
    }

    var body: some View {
        if let session = runtime.activeSession {
            if runtime.coordinator.isMinimalCaptureMode {
                Button("恢复 Charkle 主窗口（退出极简模式）") {
                    registerWindowOpener()
                    runtime.exitMinimalCaptureMode(openMainWindow: true)
                }
                Text("极简刘海模式运行中（低资源占用）")
            } else {
                Button("打开 Charkle 主窗口") {
                    registerWindowOpener()
                    runtime.activateMainWindow()
                }
                Button("切换至极简刘海模式（仅保留刘海采集）") {
                    registerWindowOpener()
                    runtime.enterMinimalCaptureMode()
                }
            }
            Divider()
            Button("展开 / 收起刘海浮窗 (⌥⇧S)") {
                runtime.toggleNotchShelf()
            }
            Button("区域截图采集 (⌥⇧A)") {
                runtime.captureRegionScreenshot()
            }
            Button("收藏当前剪贴板 (⌥⇧V)") {
                runtime.collectClipboard()
            }
            Divider()
            Button("快速生成情绪板…") {
                registerWindowOpener()
                runtime.activateMainWindow()
                runtime.coordinator.presentMoodboardGenerator(entry: .prompt)
            }
            Button(menuBarSyncLabel(session: session)) {
                runtime.syncNowFromMenuBar()
            }
            Button("重新运行首次引导…") {
                registerWindowOpener()
                runtime.activateMainWindow()
                runtime.rerunOnboarding()
            }
            Button("检查更新…") {
                registerWindowOpener()
                runtime.activateMainWindow()
                runtime.appUpdater.checkForUpdatesManually(presentSheet: true)
            }
            Button("设置…") {
                registerWindowOpener()
                runtime.activateMainWindow()
                runtime.coordinator.openSettings()
            }
            Divider()
            Button("退出 Charkle") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        } else {
            Text("素材库无法打开")
            Button("显示恢复窗口") {
                registerWindowOpener()
                runtime.activateMainWindow()
            }
            Divider()
            Button("退出 Charkle") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }
    }
}

private nonisolated struct PasteAndMoveKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

private nonisolated struct PasteAndLinkKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

extension FocusedValues {
    var pasteAndMove: (@MainActor () -> Void)? {
        get { self[PasteAndMoveKey.self] }
        set { self[PasteAndMoveKey.self] = newValue }
    }

    var pasteAndLink: (@MainActor () -> Void)? {
        get { self[PasteAndLinkKey.self] }
        set { self[PasteAndLinkKey.self] = newValue }
    }
}

@main
struct CharkleApp: App {
    @NSApplicationDelegateAdaptor(CharkleAppDelegate.self) private var appDelegate
    @FocusedValue(\.pasteAndMove) private var pasteAndMove
    @FocusedValue(\.pasteAndLink) private var pasteAndLink
    private let runtime = CharkleRuntime.shared

    @State private var textEditorHasFocus = false

    private var isMoodboardDestination: Bool {
        runtime.coordinator.isViewingMoodboard || runtime.coordinator.selectedDestination == .moodboardsHome
    }

    private var gallerySelectionUnavailable: Bool {
        isMoodboardDestination || runtime.coordinator.selectedDestination == .pinterest
            || (runtime.activeSession?.library.selectedAssetIDs.isEmpty ?? true)
    }

    private var boardUndoStore: MoodboardStore? {
        guard runtime.coordinator.isViewingMoodboard, !runtime.coordinator.isModalOverlayPresented,
              !textEditorHasFocus else { return nil }
        return runtime.activeSession?.moodboards
    }

    var body: some Scene {
        WindowGroup("Charkle", id: "main") {
            MainWindowSceneHost(runtime: runtime)
                .frame(minWidth: 800, minHeight: 620)
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didUpdateNotification)) { note in
                    guard (note.object as? NSWindow)?.isKeyWindow == true else { return }
                    let editing = Self.isEditingTextInKeyWindow()
                    if textEditorHasFocus != editing { textEditorHasFocus = editing }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 860)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    guard runtime.isReady else { return }
                    runtime.activateMainWindow()
                    runtime.appUpdater.checkForUpdatesManually(presentSheet: true)
                }
                .disabled(!runtime.isReady)
            }

            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    guard runtime.isReady else { return }
                    runtime.activateMainWindow()
                    runtime.coordinator.openSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(!runtime.isReady)
            }

            CommandGroup(after: .help) {
                Button("重新运行首次使用引导…") {
                    guard runtime.isReady else { return }
                    runtime.activateMainWindow()
                    runtime.rerunOnboarding()
                }
                .disabled(!runtime.isReady)
            }

            CommandGroup(replacing: .newItem) {
                Button("快速生成情绪板…") {
                    guard runtime.isReady else { return }
                    runtime.activateMainWindow()
                    runtime.coordinator.presentMoodboardGenerator(entry: .prompt)
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(!runtime.isReady)

                Button("新建空白情绪板") {
                    guard runtime.isReady else { return }
                    runtime.activateMainWindow()
                    runtime.guardLeavingActiveMoodboardIfNeeded {
                        guard let session = runtime.activeSession else { return }
                        Task {
                            if let doc = await session.moodboards.createBlankBoard(title: "未命名情绪板") {
                                runtime.coordinator.openMoodboard(doc.id)
                            }
                        }
                    }
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!runtime.isReady)

                Divider()

                Button("保存情绪板") {
                    guard runtime.coordinator.isViewingMoodboard, let session = runtime.activeSession else { return }
                    NotificationCenter.default.post(name: AppCoordinatorStore.willCheckMoodboardUnsavedChangesNotification, object: nil)
                    Task { await session.moodboards.retrySaveNow() }
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!runtime.coordinator.isViewingMoodboard || runtime.activeSession == nil)

                Button("用默认应用打开") {
                    guard !gallerySelectionUnavailable, let session = runtime.activeSession else { return }
                    let selection = session.library.selectedAssetIDs
                    let ordered = session.library.assets.compactMap { selection.contains($0.id) ? $0.id : nil }
                    let ids = ordered.count == selection.count ? ordered : Array(selection)
                    Task { await session.library.openWithDefaultApp(ids) }
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(gallerySelectionUnavailable)

                Button("导入素材包（.eaglepack / .library / .pur）…") {
                    runtime.presentMaterialPackageImportPanel()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(!runtime.isReady)

                Button("导入 PureRef 场景（.pur）…") {
                    runtime.presentPureRefImportPanel()
                }
                .disabled(!runtime.isReady)

                Button("智能去重（全媒体，保留最高质量）…") {
                    guard runtime.isReady else { return }
                    runtime.activateMainWindow()
                    runtime.coordinator.presentSmartDeduplication()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!runtime.isReady)
            }

            CommandGroup(replacing: .undoRedo) {
                Button(boardUndoStore?.undoActionName.map { "撤销「\($0)」" } ?? "撤销") {
                    if Self.isEditingTextInKeyWindow() {
                        _ = NSApp?.sendAction(Selector(("undo:")), to: nil, from: nil)
                    } else if let session = runtime.activeSession,
                        runtime.coordinator.isViewingMoodboard
                        && !runtime.coordinator.isModalOverlayPresented {
                        session.moodboards.undo()
                    } else {
                        _ = NSApp?.sendAction(Selector(("undo:")), to: nil, from: nil)
                    }
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(boardUndoStore?.canUndo == false)

                Button(boardUndoStore?.redoActionName.map { "重做「\($0)」" } ?? "重做") {
                    if Self.isEditingTextInKeyWindow() {
                        _ = NSApp?.sendAction(Selector(("redo:")), to: nil, from: nil)
                    } else if let session = runtime.activeSession,
                        runtime.coordinator.isViewingMoodboard
                        && !runtime.coordinator.isModalOverlayPresented {
                        session.moodboards.redo()
                    } else {
                        _ = NSApp?.sendAction(Selector(("redo:")), to: nil, from: nil)
                    }
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(boardUndoStore?.canRedo == false)
            }

            CommandGroup(after: .pasteboard) {
                Button("粘贴并移动") {
                    guard runtime.isReady else { return }
                    pasteAndMove?()
                }
                .keyboardShortcut("v", modifiers: [.command, .option])
                // Not gated on the first responder: commands are not re-evaluated when focus leaves a
                // text field, so that check would leave the item stuck disabled. pasteAndMove() itself
                // ignores the request while text is being edited, and the main window's key monitor
                // consumes ⌘⌥V before this menu shortcut can fire twice.
                .disabled(!runtime.isReady || pasteAndMove == nil)

                Button("粘贴并连接") {
                    guard runtime.isReady else { return }
                    pasteAndLink?()
                }
                .keyboardShortcut("v", modifiers: [.command, .option, .control])
                .disabled(!runtime.isReady || pasteAndLink == nil)

                Button("移至废纸篓") {
                    if Self.isEditingTextInKeyWindow() {
                        _ = NSApp?.sendAction(#selector(NSResponder.deleteToBeginningOfLine(_:)), to: nil, from: nil)
                        return
                    }
                    guard !gallerySelectionUnavailable, runtime.coordinator.selectedDestination != .trash,
                          !runtime.coordinator.isModalOverlayPresented, let session = runtime.activeSession else { return }
                    let selectedSet = session.library.selectedAssetIDs
                    let ordered = session.library.assets.compactMap { selectedSet.contains($0.id) ? $0.id : nil }
                    let ids = ordered.count == selectedSet.count ? ordered : Array(selectedSet)
                    guard !ids.isEmpty else { return }
                    let nextFocusID = MasonryLayoutEngine.nextFocusAssetIDAfterDeleting(
                        deletedIDs: Set(ids),
                        in: session.library.assets.map(\.id)
                    )
                    Task {
                        await session.library.trashAssets(ids)
                        if session.library.selectedAssetIDs.isEmpty,
                           let nextID = nextFocusID,
                           session.library.assets.contains(where: { $0.id == nextID }) {
                            var transaction = Transaction(animation: nil)
                            transaction.disablesAnimations = true
                            withTransaction(transaction) {
                                session.library.selectedAssetIDs = [nextID]
                                runtime.coordinator.focusedStageAssetID = nextID
                            }
                        }
                        runtime.coordinator.showToast(
                            "已移至废纸篓 (\(ids.count) 项)",
                            icon: "trash",
                            actionTitle: "撤销",
                            onAction: {
                                Task {
                                    await session.library.restoreAssets(ids)
                                    runtime.coordinator.showToast(
                                        ids.count == 1 ? "已放回原处" : "已放回原处 (\(ids.count) 项)",
                                        icon: "arrow.uturn.backward",
                                        tone: .success
                                    )
                                }
                            }
                        )
                    }
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(
                    !runtime.isReady
                        || gallerySelectionUnavailable
                        || runtime.coordinator.selectedDestination == .trash
                        || runtime.coordinator.isModalOverlayPresented
                )
            }

            CommandMenu("灵感采集") {
                Button("快速跳转…") {
                    guard runtime.isReady, !runtime.coordinator.isOnboardingPresented else { return }
                    let willOpen = !runtime.coordinator.isJumpAnywherePresented
                    if willOpen {
                        runtime.coordinator.closeQuickLook()
                        runtime.coordinator.closeSettings()
                        runtime.coordinator.closeSmartDeduplication()
                    }
                    runtime.coordinator.isJumpAnywherePresented = willOpen
                }
                .keyboardShortcut("j", modifiers: .command)
                .disabled(!runtime.isReady)

                Button("显示 / 隐藏筛选面板") {
                    guard runtime.isReady,
                          !runtime.coordinator.isViewingMoodboard,
                          runtime.coordinator.selectedDestination != .moodboardsHome,
                          runtime.coordinator.selectedDestination != .pinterest,
                          !runtime.coordinator.isModalOverlayPresented else {
                        return
                    }
                    runtime.coordinator.isVisualFilterBarPresented.toggle()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!runtime.isReady || isMoodboardDestination || runtime.coordinator.selectedDestination == .pinterest
                    || runtime.coordinator.isModalOverlayPresented)

                Button("显示 / 隐藏右侧检查器") {
                    guard runtime.isReady else { return }
                    runtime.coordinator.isInspectorVisible.toggle()
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(!runtime.isReady)

                Button("收起 / 展开侧边栏为仅图标") {
                    guard runtime.isReady else { return }
                    runtime.coordinator.isSidebarCollapsed.toggle()
                }
                .keyboardShortcut("\\", modifiers: .command)
                .disabled(!runtime.isReady)

                Menu("画廊视图排布") {
                    ForEach(Array(GalleryLayoutMode.allCases.enumerated()), id: \.element) { idx, mode in
                        Button {
                            guard runtime.isReady else { return }
                            runtime.activateMainWindow()
                            runtime.coordinator.selectGalleryLayoutModeForCurrentDestination(mode)
                        } label: {
                            if runtime.coordinator.galleryLayoutMode == mode {
                                Label("\(mode.localizedLabel) (\(idx + 1))", systemImage: "checkmark")
                            } else {
                                Text("\(mode.localizedLabel) (\(idx + 1))")
                            }
                        }
                    }
                }
                .disabled(!runtime.isReady || isMoodboardDestination)

                Divider()

                // Global capture shortcuts are handled exclusively by `GlobalHotkeyManager` (`KeyboardShortcuts`)
                // so frontmost keypresses never double-trigger and user-customized bindings stay authoritative.
                Button("区域截图采集 (\(GlobalHotkeyManager.displayString(for: .captureArea, fallback: "⌥⇧A")))") {
                    runtime.captureRegionScreenshot()
                }
                .disabled(!runtime.isReady)

                Button("采集剪贴板内容 (\(GlobalHotkeyManager.displayString(for: .collectClipboard, fallback: "⌥⇧V")))") {
                    runtime.collectClipboard()
                }
                .disabled(!runtime.isReady)

                Button("展开 / 收起刘海浮窗 (\(GlobalHotkeyManager.displayString(for: .toggleNotchShelf, fallback: "⌥⇧S")))") {
                    runtime.toggleNotchShelf()
                }
                .disabled(!runtime.isReady)

                Divider()

                Button(runtime.coordinator.isMinimalCaptureMode ? "恢复完整主窗口" : "切换至极简刘海模式（最低占用）") {
                    runtime.toggleMinimalCaptureMode()
                }
                .keyboardShortcut("m", modifiers: [.option, .shift])
                .disabled(!runtime.isReady)
            }
        }

        MenuBarExtra {
            CharkleMenuBarContentView(runtime: runtime)
        } label: {
            Image(nsImage: CharkleMenuBarIcon.templateImage())
        }
    }

    private static func isEditingTextInKeyWindow() -> Bool {
        guard let responder = NSApp?.keyWindow?.firstResponder else { return false }
        return responder is NSTextView || responder is NSTextField || responder is NSText
    }
}
