import AppKit
import CharkleCanvas
import CharkleCore
import Foundation
import os

private nonisolated let boardStoreLogger = Logger(subsystem: "com.charkle.app", category: "MoodboardStore")

public nonisolated enum MoodboardSaveState: Equatable, Sendable {
    case saved
    case pendingDebounce
    case saving
    case failed(message: String, retryAttempt: Int, nextRetryAt: Date?)
}

/// Domain store for Moodboards: board list, active `MoodboardDocument`, full value-type Undo/Redo stack,
/// revision-tracked persistence with C1 backoff auto-retry, candidate swap pool, rapid 4-entry generator,
/// and 2× Retina export.
@Observable
public final class MoodboardStore {
    public static let defaultRetryBackoffSchedule: [Duration] = [
        .seconds(3),
        .seconds(6),
        .seconds(12),
        .seconds(30)
    ]

    public let engine: any CharkleEngineProtocol

    public var boards: [MoodboardSummary] = []
    public var activeBoard: MoodboardDocument?
    public var candidatePool: [ScoredAsset] = []
    public var swappingNodeID: UUID?
    public var selectedCanvasNodeIDs: Set<UUID> = []
    public var lastInsertedSelection: (id: UUID, nodeIDs: Set<UUID>)?

    public struct UndoEntry {
        public let snapshot: MoodboardDocument
        public let actionName: String?
        public let coalescingKey: String?
        public fileprivate(set) var timestamp: Date
    }

    public private(set) var undoStack: [UndoEntry] = []
    public private(set) var redoStack: [UndoEntry] = []

    public var proposal: MoodboardProposal?
    public var agentTrace: [MoodboardAgentStep] = []
    public var isGeneratingProposal: Bool = false
    public var isRefiningActiveBoard: Bool = false
    public var activeBoardAgentTrace: [MoodboardAgentStep] = []
    public var activeBoardLastSummary: String?
    public var isSaving: Bool = false
    public var lastError: String?
    public private(set) var saveState: MoodboardSaveState = .saved
    public private(set) var hasFailedSaveInCurrentSession: Bool = false

    @ObservationIgnored private var saveDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var viewportSaveTask: Task<Void, Never>?
    @ObservationIgnored private var inFlightSaveTask: Task<Bool, Never>?
    @ObservationIgnored private var inFlightAttemptedRevision: UInt64 = 0
    @ObservationIgnored private var autoRetryTask: Task<Void, Never>?
    @ObservationIgnored private var documentEditRevision: UInt64 = 0
    @ObservationIgnored private var lastPersistedRevision: UInt64 = 0
    @ObservationIgnored private var editSessionToken: UInt64 = 0
    @ObservationIgnored private var retryAttemptCount: Int = 0
    @ObservationIgnored private let saveDebounceDuration: Duration
    @ObservationIgnored private let retryBackoffSchedule: [Duration]
    @ObservationIgnored private let isAppActiveForAutoRetry: @MainActor () -> Bool
    @ObservationIgnored private nonisolated(unsafe) var appLifecycleObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var latestViewportOverride: (boardID: UUID, center: BoardPoint, zoom: Double)?
    @ObservationIgnored private var openRequestGeneration: UInt64 = 0
    @ObservationIgnored private var reloadGeneration: UInt64 = 0
    @ObservationIgnored private var curateRequestGeneration: UInt64 = 0
    @ObservationIgnored private var candidateRequestGeneration: UInt64 = 0
    @ObservationIgnored private var candidateRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var activeRefinementTask: Task<Void, Never>?
    @ObservationIgnored private var refinementGeneration: UInt64 = 0
    private let maxUndoDepth = 80

    public init(
        engine: any CharkleEngineProtocol,
        saveDebounceDuration: Duration = .milliseconds(220),
        retryBackoffSchedule: [Duration] = MoodboardStore.defaultRetryBackoffSchedule,
        isAppActiveForAutoRetry: (@MainActor () -> Bool)? = nil,
        observeAppLifecycle: Bool = true
    ) {
        self.engine = engine
        self.saveDebounceDuration = saveDebounceDuration
        self.retryBackoffSchedule = retryBackoffSchedule.isEmpty ? Self.defaultRetryBackoffSchedule : retryBackoffSchedule
        self.isAppActiveForAutoRetry = isAppActiveForAutoRetry ?? {
            guard let app = NSApp else { return true }
            return app.isActive && !app.isHidden
        }
        if observeAppLifecycle {
            registerAppLifecycleObservers()
        }
    }

    isolated deinit {
        saveDebounceTask?.cancel()
        viewportSaveTask?.cancel()
        inFlightSaveTask?.cancel()
        autoRetryTask?.cancel()
        candidateRefreshTask?.cancel()
        activeRefinementTask?.cancel()
        for observer in appLifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public var undoActionName: String? { undoStack.last?.actionName }
    public var redoActionName: String? { redoStack.last?.actionName }

    public var hasUnsavedChanges: Bool {
        _ = saveState
        return activeBoard != nil && documentEditRevision > lastPersistedRevision
    }

    public var unsavedBoardID: UUID? {
        hasUnsavedChanges ? activeBoard?.id : nil
    }

    public var saveFailureMessage: String? {
        if case .failed(let message, _, _) = saveState {
            return message
        }
        return nil
    }

    /// True once a save failure has occurred for the currently dirty edits, staying true through
    /// automatic/manual retries until persistence succeeds so the canvas pill never flickers.
    public var showsPersistentUnsavedIndicator: Bool {
        guard hasUnsavedChanges else { return false }
        if case .failed = saveState { return true }
        return hasFailedSaveInCurrentSession
    }

    /// Returns the C1 backoff delay for 1-based retry attempt `attempt`, capped at the final schedule entry (30s).
    public func retryDelay(forAttempt attempt: Int) -> Duration {
        let index = max(0, min(attempt - 1, retryBackoffSchedule.count - 1))
        return retryBackoffSchedule[index]
    }

    private func registerAppLifecycleObservers() {
        let center = NotificationCenter.default
        let pauseNames: [Notification.Name] = [
            NSApplication.didResignActiveNotification,
            NSApplication.didHideNotification
        ]
        for name in pauseNames {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleApplicationDidPauseAutoRetry()
                }
            }
            appLifecycleObservers.append(token)
        }
        let resumeNames: [Notification.Name] = [
            NSApplication.didBecomeActiveNotification,
            NSApplication.didUnhideNotification
        ]
        for name in resumeNames {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleApplicationDidResumeAutoRetry()
                }
            }
            appLifecycleObservers.append(token)
        }
    }

    /// Pauses scheduled automatic retries while the application is inactive or hidden (C1).
    public func handleApplicationDidPauseAutoRetry() {
        autoRetryTask?.cancel()
        autoRetryTask = nil
        if case .failed(let message, let attempt, _) = saveState {
            saveState = .failed(message: message, retryAttempt: attempt, nextRetryAt: nil)
        }
    }

    /// Immediately attempts one save retry when returning to the foreground with unsaved failed edits (C1).
    public func handleApplicationDidResumeAutoRetry() {
        guard hasUnsavedChanges, isAppActiveForAutoRetry() else { return }
        guard inFlightSaveTask == nil else { return }
        guard case .failed = saveState else { return }
        autoRetryTask?.cancel()
        autoRetryTask = nil
        _ = startSerializedSaveTask()
    }

    public func refreshBoards() async {
        do {
            let fetched = try await engine.fetchBoards()
            if fetched != boards {
                boards = fetched
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func viewportOnlySnapshotIfDirty() -> MoodboardDocument? {
        guard let override = latestViewportOverride,
              var current = activeBoard,
              current.id == override.boardID,
              (current.viewportCenter != override.center || abs(current.viewportZoom - override.zoom) > 0.0001) else {
            return nil
        }
        current.viewportCenter = override.center
        current.viewportZoom = override.zoom
        return current
    }

    private func resetPersistenceStateForBoardTransition() {
        cancelRefinement()
        editSessionToken &+= 1
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        autoRetryTask?.cancel()
        autoRetryTask = nil
        viewportSaveTask?.cancel()
        viewportSaveTask = nil
        latestViewportOverride = nil
        selectedCanvasNodeIDs.removeAll()
        documentEditRevision = 0
        lastPersistedRevision = 0
        inFlightAttemptedRevision = 0
        retryAttemptCount = 0
        hasFailedSaveInCurrentSession = false
        saveState = .saved
        lastError = nil
    }

    private static func timeInterval(from duration: Duration) -> TimeInterval {
        let components = duration.components
        return TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }

    private func scheduleAutoRetryAfterFailure(message: String, sessionToken: UInt64) {
        autoRetryTask?.cancel()
        autoRetryTask = nil

        guard isAppActiveForAutoRetry() else {
            saveState = .failed(message: message, retryAttempt: retryAttemptCount, nextRetryAt: nil)
            return
        }

        let delay = retryDelay(forAttempt: retryAttemptCount)
        let nextRetryAt = Date().addingTimeInterval(Self.timeInterval(from: delay))
        saveState = .failed(message: message, retryAttempt: retryAttemptCount, nextRetryAt: nextRetryAt)

        autoRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            guard self.editSessionToken == sessionToken, self.hasUnsavedChanges else { return }
            guard self.isAppActiveForAutoRetry() else {
                if case .failed(let msg, let attempt, _) = self.saveState {
                    self.saveState = .failed(message: msg, retryAttempt: attempt, nextRetryAt: nil)
                }
                return
            }
            let task = self.startSerializedSaveTask()
            _ = await task.value
        }
    }

    private func startSerializedSaveTask() -> Task<Bool, Never> {
        autoRetryTask?.cancel()
        autoRetryTask = nil
        if let existing = inFlightSaveTask {
            return existing
        }

        let task = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            defer {
                self.inFlightSaveTask = nil
                self.isSaving = false
            }

            while true {
                let sessionToken = self.editSessionToken
                guard let board = self.activeBoard,
                      self.documentEditRevision > self.lastPersistedRevision else {
                    if self.documentEditRevision <= self.lastPersistedRevision {
                        self.saveState = .saved
                        self.hasFailedSaveInCurrentSession = false
                        self.retryAttemptCount = 0
                        self.lastError = nil
                    }
                    return true
                }

                let targetBoardID = board.id
                let snapshotRevision = self.documentEditRevision
                var snapshot = board
                if let override = self.latestViewportOverride, override.boardID == targetBoardID {
                    snapshot.viewportCenter = override.center
                    snapshot.viewportZoom = override.zoom
                }

                self.inFlightAttemptedRevision = snapshotRevision
                self.isSaving = true
                self.saveState = .saving

                do {
                    let saved = try await self.engine.saveBoard(snapshot)
                    guard self.editSessionToken == sessionToken,
                          self.activeBoard?.id == targetBoardID else {
                        return true
                    }
                    self.lastPersistedRevision = max(self.lastPersistedRevision, snapshotRevision)
                    await self.syncSavedBoardSummaryIfNeeded(for: saved)

                    guard self.editSessionToken == sessionToken,
                          self.activeBoard?.id == targetBoardID else {
                        return true
                    }

                    if self.documentEditRevision > self.lastPersistedRevision {
                        continue
                    }

                    self.saveState = .saved
                    self.hasFailedSaveInCurrentSession = false
                    self.retryAttemptCount = 0
                    self.lastError = nil
                    self.autoRetryTask?.cancel()
                    self.autoRetryTask = nil
                    return true
                } catch {
                    guard self.editSessionToken == sessionToken,
                          self.activeBoard?.id == targetBoardID,
                          self.documentEditRevision > self.lastPersistedRevision else {
                        return false
                    }
                    let message = error.localizedDescription
                    self.lastError = message
                    self.hasFailedSaveInCurrentSession = true
                    self.retryAttemptCount += 1
                    boardStoreLogger.error("saveBoard failed (attempt \(self.retryAttemptCount)): \(message, privacy: .public)")
                    self.scheduleAutoRetryAfterFailure(message: message, sessionToken: sessionToken)
                    return false
                }
            }
        }
        inFlightSaveTask = task
        return task
    }

    @MainActor
    private func flushPendingSaveImpl(forceRetryIfInFlightFailed: Bool) async -> Bool {
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        autoRetryTask?.cancel()
        autoRetryTask = nil

        if !hasUnsavedChanges {
            // C2: Quietly flush viewport-only drift without ever marking the board unsaved or blocking leave.
            viewportSaveTask?.cancel()
            viewportSaveTask = nil
            if let doc = viewportOnlySnapshotIfDirty() {
                do {
                    _ = try await engine.saveBoard(doc)
                } catch {
                    boardStoreLogger.error("flushPendingSave viewport-only write failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            return true
        }

        if let existing = inFlightSaveTask {
            let targetRevision = documentEditRevision
            let succeeded = await existing.value
            if !hasUnsavedChanges {
                return true
            }
            if !succeeded && !forceRetryIfInFlightFailed
                && inFlightAttemptedRevision >= targetRevision
                && documentEditRevision == targetRevision {
                return false
            }
        }

        guard hasUnsavedChanges else { return true }
        let task = startSerializedSaveTask()
        return await task.value
    }

    /// Immediately attempts to persist the latest `activeBoard` in serialized order.
    /// Returns `true` only when persistence succeeds through the latest `documentEditRevision`
    /// (or when there are no unsaved content edits).
    @discardableResult
    @MainActor
    public func flushPendingSave() async -> Bool {
        await flushPendingSaveImpl(forceRetryIfInFlightFailed: false)
    }

    /// Invoked by the user clicking the persistent canvas "重试" control or the D2 "重试保存" button.
    /// Resets backoff and executes an immediate save pass.
    @discardableResult
    @MainActor
    public func retrySaveNow() async -> Bool {
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        autoRetryTask?.cancel()
        autoRetryTask = nil
        retryAttemptCount = 0
        return await flushPendingSaveImpl(forceRetryIfInFlightFailed: true)
    }

    /// Invoked when the user explicitly chooses "放弃修改" or deletes the active board.
    /// Cancels debounce/retry tasks and clears dirty state without writing to disk.
    @MainActor
    public func discardUnsavedChanges() {
        cancelRefinement()
        editSessionToken &+= 1
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        autoRetryTask?.cancel()
        autoRetryTask = nil
        viewportSaveTask?.cancel()
        viewportSaveTask = nil
        latestViewportOverride = nil
        documentEditRevision = lastPersistedRevision
        inFlightAttemptedRevision = lastPersistedRevision
        retryAttemptCount = 0
        hasFailedSaveInCurrentSession = false
        saveState = .saved
        lastError = nil
    }

    /// Cancels pending debounce timers and dispatches an immediate save flush.
    /// When `waitForCompletion` is `true` (default, used by `applicationWillTerminate`), waits up to
    /// 1.5s for SQLite persistence to finish before process teardown without re-entering MainActor.
    @MainActor
    public func triggerImmediateSaveFlush(waitForCompletion: Bool = true) {
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        autoRetryTask?.cancel()
        autoRetryTask = nil
        viewportSaveTask?.cancel()
        viewportSaveTask = nil

        let docToSave: MoodboardDocument?
        if hasUnsavedChanges, var current = activeBoard {
            if let override = latestViewportOverride, override.boardID == current.id {
                current.viewportCenter = override.center
                current.viewportZoom = override.zoom
            }
            docToSave = current
        } else {
            docToSave = viewportOnlySnapshotIfDirty()
        }
        guard let doc = docToSave else { return }
        let targetEngine = engine
        if waitForCompletion {
            let semaphore = DispatchSemaphore(value: 0)
            Task.detached(priority: .userInitiated) {
                defer { semaphore.signal() }
                do {
                    _ = try await targetEngine.saveBoard(doc)
                } catch {
                    boardStoreLogger.error("triggerImmediateSaveFlush failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            _ = semaphore.wait(timeout: .now() + 1.5)
        } else {
            Task.detached(priority: .userInitiated) {
                do {
                    _ = try await targetEngine.saveBoard(doc)
                } catch {
                    boardStoreLogger.error("triggerImmediateSaveFlush failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    /// Releases the loaded board document, undo/redo history, and candidate pool while retaining tiny
    /// board summaries so Notch Shelf "Active Moodboard" capture remains functional in Minimal Mode.
    public func enterMinimalCaptureMode() {
        triggerImmediateSaveFlush(waitForCompletion: false)
        resetPersistenceStateForBoardTransition()
        openRequestGeneration &+= 1
        activeBoard = nil
        candidatePool = []
        swappingNodeID = nil
        undoStack = []
        redoStack = []
        proposal = nil
        agentTrace = []
        activeBoardAgentTrace = []
        activeBoardLastSummary = nil
    }

    @discardableResult
    public func openBoard(id: UUID) async -> Bool {
        cancelRefinement()
        if hasUnsavedChanges {
            guard await flushPendingSave() else { return false }
        } else {
            _ = await flushPendingSave()
        }
        latestViewportOverride = nil
        openRequestGeneration &+= 1
        let requestGen = openRequestGeneration
        do {
            if let fetched = try await engine.fetchBoard(id: id),
               let doc = await freezeLegacyBoardIfNeeded(fetched, while: { self.openRequestGeneration == requestGen }) {
                guard openRequestGeneration == requestGen else { return false }
                resetPersistenceStateForBoardTransition()
                activeBoard = doc
                undoStack.removeAll()
                redoStack.removeAll()
                swappingNodeID = nil
                activeBoardAgentTrace = []
                activeBoardLastSummary = nil
                await refreshCandidates(for: nil)
                return true
            }
            return false
        } catch {
            guard openRequestGeneration == requestGen else { return false }
            lastError = error.localizedDescription
            return false
        }
    }

    /// Publish legacy boards in canvas coordinates without creating an editing revision.
    private func freezeLegacyBoardIfNeeded(
        _ document: MoodboardDocument, preserveViewport: Bool = false, while isCurrent: () -> Bool
    ) async -> MoodboardDocument? {
        guard isCurrent() else { return nil }
        guard document.mode.isAutoEditorial else { return document }
        var assetsByID: [UUID: AssetRecord] = [:]
        for id in Set(document.referencedAssetIDs) {
            assetsByID[id] = try? await engine.fetchAsset(id: id)
        }
        guard isCurrent() else { return nil }
        var frozen = EditorialLayoutSolver.freezeIntoFreeform(document: document, containerWidth: 1080, assetsByID: assetsByID)
        if preserveViewport {
            frozen.viewportCenter = document.viewportCenter
            frozen.viewportZoom = document.viewportZoom
        }
        var snapshot = frozen
        if let camera = latestViewportOverride, camera.boardID == document.id {
            snapshot.viewportCenter = camera.center
            snapshot.viewportZoom = camera.zoom
        }
        return (try? await engine.saveBoard(snapshot)) ?? frozen
    }

    public func reloadActiveBoardIfNeeded(id: UUID) async {
        guard activeBoard?.id == id, !hasUnsavedChanges else { return }
        let session = editSessionToken
        let revision = documentEditRevision
        reloadGeneration &+= 1
        let generation = reloadGeneration
        func isCurrent() -> Bool {
            reloadGeneration == generation && activeBoard?.id == id && editSessionToken == session
                && documentEditRevision == revision && !hasUnsavedChanges
        }
        guard let fetched = try? await engine.fetchBoard(id: id),
              let fresh = await freezeLegacyBoardIfNeeded(fetched, preserveViewport: true, while: isCurrent),
              isCurrent(), let current = activeBoard else { return }
        if current.nodes != fresh.nodes || current.connectors != fresh.connectors || current.inkStrokes != fresh.inkStrokes
            || current.title != fresh.title || current.subtitle != fresh.subtitle {
            cancelRefinement()
            undoStack.removeAll()
            redoStack.removeAll()
        }
        // Keep the durable camera here. A newer pan remains in latestViewportOverride until C2 writes it.
        activeBoard = fresh
        await refreshBoards()
    }

    @discardableResult
    public func createBlankBoard(title: String = "未命名情绪板") async -> MoodboardDocument? {
        cancelRefinement()
        if hasUnsavedChanges {
            guard await flushPendingSave() else { return nil }
        } else {
            _ = await flushPendingSave()
        }
        let doc = MoodboardDocument(
            title: title,
            subtitle: "",
            mode: .freeform
        )
        do {
            let saved = try await engine.saveBoard(doc)
            openRequestGeneration &+= 1
            resetPersistenceStateForBoardTransition()
            activeBoard = saved
            undoStack.removeAll()
            redoStack.removeAll()
            await refreshBoards()
            await refreshCandidates(for: nil)
            return saved
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    public func createBoardFromSelection(assetIDs: [UUID], title: String = "精选情绪板") async -> MoodboardDocument? {
        cancelRefinement()
        guard !assetIDs.isEmpty else { return await createBlankBoard(title: title) }
        if hasUnsavedChanges {
            guard await flushPendingSave() else { return nil }
        } else {
            _ = await flushPendingSave()
        }
        do {
            let prop = try await engine.proposeMoodboard(
                seed: .manualSelection(assetIDs),
                primaryCount: min(max(assetIDs.count, 12), 24),
                candidateCount: 30
            )
            var doc = prop.draftDocument
            doc.title = title
            if doc.mode.isAutoEditorial {
                let assetsMap = Dictionary(uniqueKeysWithValues: prop.primaryMatches.map { ($0.asset.id, $0.asset) })
                doc = EditorialLayoutSolver.freezeIntoFreeform(
                    document: doc,
                    containerWidth: 1080,
                    assetsByID: assetsMap
                )
            }
            let saved = try await engine.saveBoard(doc)
            openRequestGeneration &+= 1
            resetPersistenceStateForBoardTransition()
            activeBoard = saved
            candidatePool = prop.candidatePool
            undoStack.removeAll()
            redoStack.removeAll()
            await refreshBoards()
            return saved
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    public func duplicateBoard(_ boardID: UUID) async -> MoodboardDocument? {
        do {
            let source: MoodboardDocument
            if let current = activeBoard, current.id == boardID {
                source = viewportOnlySnapshotIfDirty() ?? current
            } else if let fetched = try await engine.fetchBoard(id: boardID) {
                source = fetched
            } else {
                lastError = "找不到要复制的情绪板"
                return nil
            }
            let now = Date()
            var nodeIDs: [UUID: UUID] = [:]
            let nodes = source.nodes.map { node in
                let copy = BoardNode(kind: node.kind, frame: node.frame, zIndex: node.zIndex,
                                     rotationDegrees: node.rotationDegrees, flipHorizontal: node.flipHorizontal,
                                     flipVertical: node.flipVertical, isLocked: node.isLocked,
                                     editorialOrder: node.editorialOrder, updatedAt: now)
                nodeIDs[node.id] = copy.id
                return copy
            }
            var connectors: [BoardConnector] = []
            for link in source.connectors {
                guard let from = nodeIDs[link.fromNodeID], let to = nodeIDs[link.toNodeID] else {
                    continue
                }
                connectors.append(BoardConnector(fromNodeID: from, fromAnchor: link.fromAnchor, fromNormalizedPoint: link.fromNormalizedPoint,
                                      toNodeID: to, toAnchor: link.toAnchor, toNormalizedPoint: link.toNormalizedPoint,
                                      label: link.label, colorHex: link.colorHex, style: link.style, dashed: link.dashed, updatedAt: now))
            }
            let strokes = source.inkStrokes.map { stroke in
                InkStroke(points: stroke.points, colorHex: stroke.colorHex, lineWidth: stroke.lineWidth,
                          opacity: stroke.opacity, zIndex: stroke.zIndex, createdAt: now)
            }
            let duplicateTitle = Self.nextDuplicateTitle(for: source.title, existingTitles: boards.map(\.title))
            let copy = MoodboardDocument(
                title: duplicateTitle, subtitle: source.subtitle, mode: source.mode,
                nodes: nodes, connectors: connectors, inkStrokes: strokes,
                extractedPalette: source.extractedPalette, candidateAssetIDs: source.candidateAssetIDs,
                pinnedOffline: source.pinnedOffline, viewportCenter: source.viewportCenter, viewportZoom: source.viewportZoom,
                createdAt: now, updatedAt: now
            )
            let saved = try await engine.saveBoard(copy)
            await refreshBoards()
            return saved
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    private static func nextDuplicateTitle(for sourceTitle: String, existingTitles: [String]) -> String {
        let trimmed = sourceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: String = {
            if let range = trimmed.range(of: #" 副本(?: \d+)?$"#, options: .regularExpression) {
                let stripped = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                return stripped.isEmpty ? trimmed : stripped
            }
            return trimmed.isEmpty ? "未命名情绪板" : trimmed
        }()
        let existingSet = Set(existingTitles)
        let first = "\(base) 副本"
        if !existingSet.contains(first) { return first }
        var index = 2
        while existingSet.contains("\(base) 副本 \(index)") {
            index += 1
        }
        return "\(base) 副本 \(index)"
    }

    public func deleteBoard(id: UUID) async {
        // Explicit user deletion of the active board discards any unsaved edits first so pending
        // saves never race with the deletion tombstone or trigger leave prompts.
        if activeBoard?.id == id {
            discardUnsavedChanges()
        } else if latestViewportOverride?.boardID == id {
            viewportSaveTask?.cancel()
            viewportSaveTask = nil
            latestViewportOverride = nil
        }
        do {
            try await engine.deleteBoard(id: id)
            if activeBoard?.id == id {
                openRequestGeneration &+= 1
                activeBoard = nil
                undoStack.removeAll()
                redoStack.removeAll()
                candidatePool.removeAll()
                swappingNodeID = nil
                activeBoardAgentTrace = []
                activeBoardLastSummary = nil
            }
            await refreshBoards()
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func togglePinnedOffline(id: UUID) async {
        let currentPinned: Bool
        if activeBoard?.id == id {
            currentPinned = activeBoard?.pinnedOffline ?? false
        } else {
            currentPinned = boards.first(where: { $0.id == id })?.pinnedOffline ?? false
        }
        let target = !currentPinned
        do {
            try await engine.setBoardPinnedOffline(id: id, pinned: target)
            if activeBoard?.id == id {
                activeBoard?.pinnedOffline = target
            }
            await refreshBoards()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Persists a moodboard title/subtitle edit safely whether `id` is still active or the user
    /// has already switched to another board (avoiding cross-board overwrites via `commitMutation`).
    public func updateBoardHeader(id: UUID, title: String, subtitle: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if var active = activeBoard, active.id == id {
            let nextTitle = trimmed.isEmpty ? active.title : trimmed
            guard nextTitle != active.title || subtitle != active.subtitle else { return }
            active.title = nextTitle
            active.subtitle = subtitle
            commitMutation(active, actionName: "编辑画板信息", coalescingKey: "boardHeader")
            return
        }
        do {
            guard var doc = try await engine.fetchBoard(id: id) else { return }
            let nextTitle = trimmed.isEmpty ? doc.title : trimmed
            guard nextTitle != doc.title || subtitle != doc.subtitle else { return }
            doc.title = nextTitle
            doc.subtitle = subtitle
            doc.updatedAt = Date()
            let saved = try await engine.saveBoard(doc)
            await syncSavedBoardSummaryIfNeeded(for: saved)
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Value-Type Undo / Redo & Debounced Save

    public func commitMutation(
        _ nextDoc: MoodboardDocument, recordUndo: Bool = true, actionName: String? = nil, coalescingKey: String? = nil
    ) {
        // Guard against stale async flushes (e.g. debounced note/group edits firing onDisappear
        // after switching to another board) overwriting the newly active moodboard.
        guard let currentActive = activeBoard, currentActive.id == nextDoc.id else { return }
        viewportSaveTask?.cancel()
        viewportSaveTask = nil
        if recordUndo, currentActive != nextDoc {
            let now = Date()
            if let key = coalescingKey, let last = undoStack.last, last.coalescingKey == key,
               now.timeIntervalSince(last.timestamp) <= 1.2 {
                undoStack[undoStack.count - 1].timestamp = now
            } else {
                undoStack.append(UndoEntry(snapshot: currentActive, actionName: actionName, coalescingKey: coalescingKey, timestamp: now))
                if undoStack.count > maxUndoDepth { undoStack.removeFirst() }
            }
            redoStack.removeAll()
        }
        var stamped = nextDoc
        if let override = latestViewportOverride,
           override.boardID == nextDoc.id,
           nextDoc.viewportCenter == currentActive.viewportCenter,
           nextDoc.viewportZoom == currentActive.viewportZoom {
            stamped.viewportCenter = override.center
            stamped.viewportZoom = override.zoom
        } else {
            let safeCenter = BoardPoint(
                x: nextDoc.viewportCenter.x.isFinite ? nextDoc.viewportCenter.x : 0,
                y: nextDoc.viewportCenter.y.isFinite ? nextDoc.viewportCenter.y : 0
            )
            let safeZoom = (nextDoc.viewportZoom.isFinite && nextDoc.viewportZoom > 0) ? nextDoc.viewportZoom : 1.0
            stamped.viewportCenter = safeCenter
            stamped.viewportZoom = safeZoom
            latestViewportOverride = (nextDoc.id, safeCenter, safeZoom)
        }
        stamped.updatedAt = Date()
        recordDocumentMutation(stamped)
    }

    /// Removes a freshly created empty node without leaving a ghost create/delete pair on the Undo stack.
    public func cancelEmptyNodeCreation(_ cleanedDoc: MoodboardDocument, expectedActionName: String) {
        guard let currentActive = activeBoard, currentActive.id == cleanedDoc.id else { return }
        if undoStack.last?.actionName == expectedActionName {
            undoStack.removeLast()
        }
        commitMutation(cleanedDoc, recordUndo: false)
    }

    /// Persists freeform camera pan/zoom quietly to disk without pushing onto the Undo stack,
    /// bumping content edit revision, or triggering unsaved/leave-guard warnings (C2).
    public func persistViewportQuietly(center: BoardPoint, zoom: Double) {
        guard let currentID = activeBoard?.id else { return }
        guard center.x.isFinite, center.y.isFinite, zoom.isFinite, zoom > 0 else { return }
        let safeZoom = max(0.05, min(8.0, zoom))
        latestViewportOverride = (currentID, center, safeZoom)
        viewportSaveTask?.cancel()
        viewportSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, var snapshot = self.activeBoard, snapshot.id == currentID else { return }
            // Avoid clobbering a pending document edit save; it already merges latestViewportOverride.
            guard !self.hasUnsavedChanges else { return }
            snapshot.viewportCenter = center
            snapshot.viewportZoom = safeZoom
            do {
                _ = try await self.engine.saveBoard(snapshot)
            } catch {
                boardStoreLogger.error("persistViewportQuietly failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    public func undo() {
        guard let current = activeBoard, let entry = undoStack.last, entry.snapshot.id == current.id else { return }
        undoStack.removeLast()
        redoStack.append(UndoEntry(snapshot: current, actionName: entry.actionName, coalescingKey: nil, timestamp: Date()))
        restore(entry.snapshot, preserving: current)
    }

    public func redo() {
        guard let current = activeBoard, let entry = redoStack.last, entry.snapshot.id == current.id else { return }
        redoStack.removeLast()
        undoStack.append(UndoEntry(snapshot: current, actionName: entry.actionName, coalescingKey: nil, timestamp: Date()))
        restore(entry.snapshot, preserving: current)
    }

    private func restore(_ snapshot: MoodboardDocument, preserving current: MoodboardDocument) {
        viewportSaveTask?.cancel()
        viewportSaveTask = nil
        var restored = snapshot
        restored.pinnedOffline = current.pinnedOffline
        restored.candidateAssetIDs = current.candidateAssetIDs
        restored.updatedHLC = current.updatedHLC
        restored.viewportCenter = current.viewportCenter
        restored.viewportZoom = current.viewportZoom
        if let viewport = latestViewportOverride, viewport.boardID == current.id {
            restored.viewportCenter = viewport.center
            restored.viewportZoom = viewport.zoom
        }
        restored.updatedAt = Date()
        recordDocumentMutation(restored)
    }

    private func recordDocumentMutation(_ stamped: MoodboardDocument) {
        activeBoard = stamped
        documentEditRevision &+= 1
        autoRetryTask?.cancel()
        autoRetryTask = nil
        retryAttemptCount = 0
        if inFlightSaveTask == nil {
            saveState = .pendingDebounce
        }
        scheduleDebouncedSave()
    }

    private func scheduleDebouncedSave() {
        let sessionToken = editSessionToken
        saveDebounceTask?.cancel()
        saveDebounceTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.saveDebounceDuration)
            guard !Task.isCancelled,
                  self.editSessionToken == sessionToken,
                  self.hasUnsavedChanges else { return }
            let task = self.startSerializedSaveTask()
            _ = await task.value
        }
    }

    /// Updates the matching `MoodboardSummary` in-place when visible summary fields changed,
    /// avoiding a full `refreshBoards()` SQLite query & Sidebar invalidation on every 220ms node drag.
    private func syncSavedBoardSummaryIfNeeded(for doc: MoodboardDocument) async {
        guard let idx = boards.firstIndex(where: { $0.id == doc.id }) else {
            await refreshBoards()
            return
        }
        let existing = boards[idx]
        let previewIDs = Array(doc.referencedAssetIDs.prefix(4))
        let paletteHexes = Array(doc.extractedPalette.prefix(6).map(\.hex))
        let itemCount = doc.nodes.count
        let visibleChanged = existing.title != doc.title
            || existing.subtitle != doc.subtitle
            || existing.mode != doc.mode
            || existing.itemCount != itemCount
            || existing.previewAssetIDs != previewIDs
            || existing.paletteHexes != paletteHexes
            || existing.pinnedOffline != doc.pinnedOffline
        guard visibleChanged else { return }
        var updated = existing
        updated.title = doc.title
        updated.subtitle = doc.subtitle
        updated.mode = doc.mode
        updated.itemCount = itemCount
        updated.previewAssetIDs = previewIDs
        updated.paletteHexes = paletteHexes
        updated.pinnedOffline = doc.pinnedOffline
        updated.updatedAt = doc.updatedAt
        boards[idx] = updated
    }

    // MARK: - Candidate Swap Pool & Board Composition

    public func selectSwapTarget(_ nodeID: UUID?) async {
        swappingNodeID = nodeID
        await refreshCandidates(for: nodeID)
    }

    public func refreshCandidates(for nodeID: UUID?) async {
        candidateRefreshTask?.cancel()
        candidateRequestGeneration &+= 1
        let gen = candidateRequestGeneration
        guard let board = activeBoard else {
            if !candidatePool.isEmpty {
                candidatePool = []
            }
            return
        }
        let boardID = board.id
        let boardAssetIDs = board.referencedAssetIDs
        let boardAssetSet = Set(boardAssetIDs)
        let candidateAssetIDs = board.candidateAssetIDs
        let targetAssetID: UUID? = {
            if let nodeID, let node = board.nodes.first(where: { $0.id == nodeID }) {
                return node.referencedAssetID
            }
            return boardAssetIDs.first
        }()
        let engine = self.engine

        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            // When browsing the board generally (not actively swapping a specific card) and the AI curator
            // saved a curated candidate pool on the document, preserve those curated candidates first
            // instead of overwriting them with loose fallback matches.
            if nodeID == nil, !candidateAssetIDs.isEmpty {
                var curated: [ScoredAsset] = []
                for cid in candidateAssetIDs where !boardAssetSet.contains(cid) {
                    if Task.isCancelled || self.candidateRequestGeneration != gen { return }
                    if let asset = try? await engine.fetchAsset(id: cid), !asset.isTrashed {
                        curated.append(ScoredAsset(asset: asset, score: 0.78, matchReasons: ["策展备选"]))
                    }
                }
                guard !Task.isCancelled,
                      self.candidateRequestGeneration == gen,
                      self.activeBoard?.id == boardID else { return }
                if !curated.isEmpty {
                    if self.candidatePool != curated {
                        self.candidatePool = curated
                    }
                    return
                }
            }

            guard let anchorID = targetAssetID else {
                // Board empty: pull recent library items with a bounded SQL limit instead of fetching the whole library.
                if let recent = try? await engine.fetchRecentAssets(limit: 24) {
                    guard !Task.isCancelled,
                          self.candidateRequestGeneration == gen,
                          self.activeBoard?.id == boardID else { return }
                    let nextPool = recent.map {
                        ScoredAsset(asset: $0, score: 0.7, matchReasons: ["素材库推荐"])
                    }
                    if self.candidatePool != nextPool {
                        self.candidatePool = nextPool
                    }
                }
                return
            }

            do {
                let fetched = try await engine.replacementCandidates(
                    for: anchorID,
                    excluding: boardAssetSet,
                    boardContext: boardAssetIDs,
                    limit: 32
                )
                guard !Task.isCancelled,
                      self.candidateRequestGeneration == gen,
                      self.activeBoard?.id == boardID else { return }
                if self.candidatePool != fetched {
                    self.candidatePool = fetched
                }
            } catch {
                if !Task.isCancelled && self.candidateRequestGeneration == gen {
                    self.lastError = error.localizedDescription
                }
            }
        }
        candidateRefreshTask = task
        await task.value
    }

    public func swapNode(nodeID: UUID, with asset: AssetRecord) async {
        guard var board = activeBoard,
              let idx = board.nodes.firstIndex(where: { $0.id == nodeID }),
              case .assetRef(_, _, let weight, _) = board.nodes[idx].kind else { return }

        // Reset `crop` to nil so a previous image's detail crop never clips the replacement asset.
        board.nodes[idx].kind = .assetRef(
            assetID: asset.id,
            crop: nil,
            weight: weight,
            autoplayLoop: asset.mediaKind == .animatedImage || asset.mediaKind == .video
        )
        board.nodes[idx].updatedAt = Date()
        commitMutation(board, actionName: "替换素材")
        swappingNodeID = nil
        await syncBoardPalette()
        await refreshCandidates(for: nil)
    }

    /// Appends to the active board and immediately flushes the debounced save, returning whether the
    /// write actually reached disk so callers only report success for persisted placements.
    public func appendAssetsAndPersist(_ assets: [AssetRecord], at worldPoint: BoardPoint? = nil) async -> Bool {
        guard !assets.isEmpty else { return true }
        guard activeBoard != nil else {
            lastError = "当前没有打开的情绪板"
            return false
        }
        await appendAssets(assets, at: worldPoint)
        return await flushPendingSave()
    }

    public var currentViewportCenter: BoardPoint {
        guard let board = activeBoard else { return BoardPoint(x: 540, y: 360) }
        if let override = latestViewportOverride, override.boardID == board.id,
           override.center.x.isFinite, override.center.y.isFinite {
            return override.center
        }
        if board.viewportCenter.x.isFinite, board.viewportCenter.y.isFinite, board.viewportCenter != .zero {
            return board.viewportCenter
        }
        if let content = BoardGeometry.contentBoundingBox(of: board) {
            return BoardPoint(x: content.midX, y: content.midY)
        }
        return BoardPoint(x: 540, y: 360)
    }

    public func appendAssets(_ assets: [AssetRecord], at worldPoint: BoardPoint? = nil) async {
        guard var board = activeBoard, !assets.isEmpty else { return }
        let existingMaxZ = board.nodes.filter {
            if case .groupFrame = $0.kind { return false }
            return true
        }.map(\.zIndex).max() ?? 0

        let sizes: [BoardSize] = assets.map { asset in
            let ratio = max(0.60, min(1.90, asset.aspectRatio.isFinite && asset.aspectRatio > 0 ? asset.aspectRatio : 1.25))
            let width = 240.0
            return BoardSize(width: width, height: width / ratio)
        }
        let anchor = worldPoint ?? currentViewportCenter
        let occupied: [BoardRect] = board.nodes.compactMap { node in
            if case .groupFrame = node.kind { return nil }
            return BoardGeometry.rotatedBoundingBox(of: node)
        }
        let placedFrames = BoardGeometry.dealFrames(sizes: sizes, around: anchor, avoiding: occupied, gap: 20)

        var insertedIDs = Set<UUID>()
        for (offset, asset) in assets.enumerated() {
            let rect = placedFrames[offset]
            let node = BoardNode(
                kind: .assetRef(
                    assetID: asset.id,
                    crop: nil,
                    weight: 1,
                    autoplayLoop: asset.mediaKind == .animatedImage || asset.mediaKind == .video
                ),
                frame: rect,
                zIndex: existingMaxZ + offset + 1,
                editorialOrder: board.nodes.count
            )
            insertedIDs.insert(node.id)
            board.nodes.append(node)
        }

        commitMutation(board, actionName: "添加素材")
        lastInsertedSelection = (UUID(), insertedIDs)
        await syncBoardPalette()
        await refreshCandidates(for: swappingNodeID)
    }

    /// Returns `false` (with `lastError` populated) when the target board could not be read or saved,
    /// so callers never surface a success toast for assets that never reached the board.
    @discardableResult
    public func addAssetsToSpecificBoard(boardID: UUID, assets: [AssetRecord]) async -> Bool {
        guard !assets.isEmpty else { return true }
        if activeBoard?.id == boardID {
            return await appendAssetsAndPersist(assets, at: nil)
        }
        lastError = nil
        let fetched: MoodboardDocument?
        do {
            fetched = try await engine.fetchBoard(id: boardID)
        } catch {
            lastError = error.localizedDescription
            return false
        }
        guard var doc = fetched else {
            lastError = "目标情绪板已不存在"
            return false
        }
        let baseZ = doc.nodes.filter {
            if case .groupFrame = $0.kind { return false }
            return true
        }.map(\.zIndex).max() ?? 0
        let sizes: [BoardSize] = assets.map { asset in
            let ratio = max(0.60, min(1.90, asset.aspectRatio.isFinite && asset.aspectRatio > 0 ? asset.aspectRatio : 1.25))
            let width = 240.0
            return BoardSize(width: width, height: width / ratio)
        }
        let anchor: BoardPoint = {
            if doc.viewportCenter.x.isFinite, doc.viewportCenter.y.isFinite, doc.viewportCenter != .zero {
                return doc.viewportCenter
            }
            if let bounds = BoardGeometry.contentBoundingBox(of: doc) {
                return BoardPoint(x: bounds.midX, y: bounds.midY)
            }
            return BoardPoint(x: 540, y: 360)
        }()
        let occupied: [BoardRect] = doc.nodes.compactMap { node in
            if case .groupFrame = node.kind { return nil }
            return BoardGeometry.rotatedBoundingBox(of: node)
        }
        let placedFrames = BoardGeometry.dealFrames(sizes: sizes, around: anchor, avoiding: occupied, gap: 20)
        for (idx, asset) in assets.enumerated() {
            let n = doc.nodes.count
            let node = BoardNode(
                kind: .assetRef(
                    assetID: asset.id,
                    crop: nil,
                    weight: 1,
                    autoplayLoop: asset.mediaKind == .animatedImage || asset.mediaKind == .video
                ),
                frame: placedFrames[idx],
                zIndex: baseZ + idx + 1,
                editorialOrder: n
            )
            doc.nodes.append(node)
        }
        if let palette = try? await engine.extractBoardPalette(assetIDs: doc.referencedAssetIDs, count: 6), !palette.isEmpty {
            doc.extractedPalette = palette
        }
        do {
            _ = try await engine.saveBoard(doc)
        } catch {
            lastError = error.localizedDescription
            return false
        }
        await refreshBoards()
        return true
    }

    public func syncBoardPalette(recordUndo: Bool = false) async {
        guard let initialBoard = activeBoard else { return }
        let ids = initialBoard.referencedAssetIDs
        let session = editSessionToken
        guard !ids.isEmpty, let palette = try? await engine.extractBoardPalette(assetIDs: ids, count: 6), !palette.isEmpty,
              var board = activeBoard, board.id == initialBoard.id, editSessionToken == session,
              board.referencedAssetIDs == ids else { return }
        var changed = board.extractedPalette != palette
        board.extractedPalette = palette
        for idx in board.nodes.indices {
            if case .paletteStrip(let colors, true) = board.nodes[idx].kind, colors != palette {
                board.nodes[idx].kind = .paletteStrip(colors: palette, autoSyncWithBoard: true)
                changed = true
            }
        }
        guard changed else { return }
        commitMutation(board, recordUndo: recordUndo, actionName: "重新提取色板")
    }

    // MARK: - Moodboard Curator Agent Harness (Draft Workbench + In-Canvas Refinement)

    public func generateProposal(
        seed: MoodboardSeed,
        primaryCount: Int = 16,
        candidateCount: Int = 28
    ) async {
        isGeneratingProposal = true
        defer { isGeneratingProposal = false }
        do {
            proposal = try await engine.proposeMoodboard(
                seed: seed,
                primaryCount: primaryCount,
                candidateCount: candidateCount
            )
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func curateProposal(_ request: MoodboardCurationRequest) async {
        curateRequestGeneration &+= 1
        let requestGen = curateRequestGeneration
        isGeneratingProposal = true
        lastError = nil
        agentTrace = []
        defer {
            if curateRequestGeneration == requestGen {
                isGeneratingProposal = false
            }
        }
        do {
            let result = try await engine.curateMoodboard(request) { [weak self] step in
                await MainActor.run {
                    guard let self, self.curateRequestGeneration == requestGen else { return }
                    if let idx = self.agentTrace.firstIndex(where: { $0.id == step.id }) {
                        self.agentTrace[idx] = step
                    } else if let idx = self.agentTrace.lastIndex(where: { $0.phase == step.phase && $0.status == .running }) {
                        self.agentTrace[idx] = step
                    } else {
                        self.agentTrace.append(step)
                    }
                }
            }
            guard curateRequestGeneration == requestGen else { return }
            proposal = result
            agentTrace = result.agentTrace
        } catch {
            guard curateRequestGeneration == requestGen else { return }
            if !(error is CancellationError) {
                lastError = error.localizedDescription
            }
        }
    }

    /// Runs the Moodboard Curator Agent Harness on the currently open `activeBoard` with full ⌘Z Undo support.
    @discardableResult
    public func refineActiveBoard(
        instruction: String,
        scopeFolderIDs: [UUID] = []
    ) async -> MoodboardProposal? {
        await refineActiveBoard(instruction: instruction, scopeFolderIDs: scopeFolderIDs, using: engine.curateMoodboard)
    }

    func refineActiveBoard(
        instruction: String, scopeFolderIDs: [UUID] = [],
        using curate: @escaping @Sendable (
            MoodboardCurationRequest, (@Sendable (MoodboardAgentStep) async -> Void)?
        ) async throws -> MoodboardProposal
    ) async -> MoodboardProposal? {
        guard !Task.isCancelled, let currentBoard = activeBoard else { return nil }
        let targetBoardID = currentBoard.id
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        cancelRefinement()
        let generation = refinementGeneration
        let sessionToken = editSessionToken
        let startEditRevision = documentEditRevision
        isRefiningActiveBoard = true
        lastError = nil
        activeBoardAgentTrace = []
        activeBoardLastSummary = nil

        let currentStyle: EditorialStyle
        switch currentBoard.mode {
        case .autoEditorial(let cfg):
            currentStyle = cfg.style
        case .freeform:
            currentStyle = .magazine
        }

        let lockedIDs = currentBoard.nodes.compactMap { node -> UUID? in
            node.isLocked ? node.referencedAssetID : nil
        }

        let req = MoodboardCurationRequest(
            prompt: currentBoard.subtitle.isEmpty ? currentBoard.title : "\(currentBoard.title)：\(currentBoard.subtitle)",
            seedAssetIDs: [],
            scopeFolderIDs: scopeFolderIDs,
            preferredCount: max(8, min(20, max(12, currentBoard.referencedAssetIDs.count + 4))),
            candidateCount: 28,
            layoutStyle: currentStyle,
            useFreeformLayout: true,
            includeCuratorNotes: true,
            lockedAssetIDs: lockedIDs,
            existingBoard: currentBoard,
            refinementInstruction: trimmed
        )

        var proposal: MoodboardProposal?
        let task = Task<Void, Never> { [self] in
            guard !Task.isCancelled else { return }
            do {
                let result = try await curate(req) { [weak self] step in
                    await MainActor.run {
                        guard let self, self.refinementGeneration == generation, self.editSessionToken == sessionToken,
                              self.activeBoard?.id == targetBoardID else { return }
                        if let idx = self.activeBoardAgentTrace.firstIndex(where: { $0.id == step.id }) {
                            self.activeBoardAgentTrace[idx] = step
                        } else if let idx = self.activeBoardAgentTrace.lastIndex(where: { $0.phase == step.phase && $0.status == .running }) {
                            self.activeBoardAgentTrace[idx] = step
                        } else {
                            self.activeBoardAgentTrace.append(step)
                        }
                    }
                }
                guard !Task.isCancelled, let current = activeBoard, current.id == targetBoardID,
                      editSessionToken == sessionToken else { return }
                if documentEditRevision != startEditRevision {
                    lastError = "精修期间画布已有新改动，已跳过覆盖以保护你的修改"
                    return
                }
                activeBoardAgentTrace = result.agentTrace
                activeBoardLastSummary = result.curatedSummary
                if !result.draftDocument.nodes.isEmpty {
                    var draft = result.draftDocument
                    draft.pinnedOffline = current.pinnedOffline
                    draft.viewportCenter = current.viewportCenter
                    draft.viewportZoom = current.viewportZoom
                    draft.updatedHLC = current.updatedHLC
                    commitMutation(draft, actionName: "智能编排")
                }
                candidatePool = result.candidatePool
                proposal = result
            } catch {
                guard !Task.isCancelled, activeBoard?.id == targetBoardID, editSessionToken == sessionToken,
                      !(error is CancellationError) else { return }
                lastError = error.localizedDescription
            }
        }
        activeRefinementTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard refinementGeneration == generation else { return nil }
        activeRefinementTask = nil
        isRefiningActiveBoard = false
        return proposal
    }

    public func cancelRefinement() {
        refinementGeneration &+= 1
        activeRefinementTask?.cancel()
        activeRefinementTask = nil
        isRefiningActiveBoard = false
    }

    @discardableResult
    public func confirmProposal(title: String, subtitle: String = "") async -> MoodboardDocument? {
        guard let prop = proposal else { return nil }
        if hasUnsavedChanges {
            guard await flushPendingSave() else { return nil }
        } else {
            _ = await flushPendingSave()
        }
        var doc = prop.draftDocument
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty { doc.title = cleaned }
        let cleanSubtitle = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSubtitle.isEmpty { doc.subtitle = cleanSubtitle }
        if doc.mode.isAutoEditorial {
            let assetsMap = Dictionary(uniqueKeysWithValues: prop.primaryMatches.map { ($0.asset.id, $0.asset) })
            doc = EditorialLayoutSolver.freezeIntoFreeform(
                document: doc,
                containerWidth: 1080,
                assetsByID: assetsMap
            )
        }
        do {
            let saved = try await engine.saveBoard(doc)
            openRequestGeneration &+= 1
            resetPersistenceStateForBoardTransition()
            activeBoard = saved
            candidatePool = prop.candidatePool
            activeBoardLastSummary = prop.curatedSummary
            proposal = nil
            agentTrace = []
            undoStack.removeAll()
            redoStack.removeAll()
            await refreshBoards()
            return saved
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    // MARK: - Experimental TypeSafe (Jev Box) Grounding & Pinpoint Annotations

    public func smartFocusNode(
        nodeID: UUID,
        assetID: UUID,
        query: String?
    ) async -> Result<VisualRegionResult, Error> {
        let targetBoardID = activeBoard?.id
        do {
            let result = try await engine.locateVisualRegion(assetID: assetID, query: query)
            if result.found, let targetBoardID, var board = activeBoard, board.id == targetBoardID,
               let idx = board.nodes.firstIndex(where: { $0.id == nodeID }),
               case .assetRef(let refAssetID, _, let weight, let autoplay) = board.nodes[idx].kind {
                board.nodes[idx].kind = .assetRef(
                    assetID: refAssetID,
                    crop: result.crop,
                    weight: weight,
                    autoplayLoop: autoplay
                )
                board.nodes[idx].updatedAt = Date()
                commitMutation(board, actionName: "聚焦主体")
            }
            return .success(result)
        } catch {
            lastError = error.localizedDescription
            return .failure(error)
        }
    }

    public func visualMatchCropNode(
        nodeID: UUID,
        targetAssetID: UUID,
        referenceAssetID: UUID
    ) async -> Result<VisualRegionResult, Error> {
        let targetBoardID = activeBoard?.id
        do {
            let result = try await engine.locateVisualMatch(referenceAssetID: referenceAssetID, in: targetAssetID)
            if result.found, let targetBoardID, var board = activeBoard, board.id == targetBoardID,
               let idx = board.nodes.firstIndex(where: { $0.id == nodeID }),
               case .assetRef(let refAssetID, _, let weight, let autoplay) = board.nodes[idx].kind {
                board.nodes[idx].kind = .assetRef(
                    assetID: refAssetID,
                    crop: result.crop,
                    weight: weight,
                    autoplayLoop: autoplay
                )
                board.nodes[idx].updatedAt = Date()
                commitMutation(board, actionName: "以图定位")
            }
            return .success(result)
        } catch {
            lastError = error.localizedDescription
            return .failure(error)
        }
    }

    public func cleanCropNode(
        nodeID: UUID,
        assetID: UUID
    ) async -> Result<CleanBoundsResult, Error> {
        let targetBoardID = activeBoard?.id
        do {
            let result = try await engine.detectCleanContentBounds(assetID: assetID)
            if let recommended = result.recommendedCrop, let targetBoardID, var board = activeBoard, board.id == targetBoardID,
               let idx = board.nodes.firstIndex(where: { $0.id == nodeID }),
               case .assetRef(let refAssetID, _, let weight, let autoplay) = board.nodes[idx].kind {
                board.nodes[idx].kind = .assetRef(
                    assetID: refAssetID,
                    crop: recommended,
                    weight: weight,
                    autoplayLoop: autoplay
                )
                board.nodes[idx].updatedAt = Date()
                commitMutation(board, actionName: "裁去边缘")
            }
            return .success(result)
        } catch {
            lastError = error.localizedDescription
            return .failure(error)
        }
    }

    public func pinpointAnnotateNode(
        nodeID: UUID,
        assetID: UUID,
        targetQuery: String,
        noteText: String,
        assetsByID: [UUID: AssetRecord]
    ) async -> Result<VisualRegionResult, Error> {
        let targetBoardID = activeBoard?.id
        do {
            let result = try await engine.locateVisualRegion(assetID: assetID, query: targetQuery)
            guard result.found, let targetBoardID, var board = activeBoard, board.id == targetBoardID else {
                return .success(result)
            }

            if case .autoEditorial = board.mode {
                board = EditorialLayoutSolver.freezeIntoFreeform(
                    document: board,
                    containerWidth: 1080,
                    assetsByID: assetsByID
                )
            }

            guard let targetNode = board.nodes.first(where: { $0.id == nodeID }) else {
                return .success(result)
            }

            let visiblePoint: BoardPoint = {
                if case .assetRef(_, let existingCrop?, _, _) = targetNode.kind, existingCrop != .full {
                    return existingCrop.mappingImagePointToVisible(result.rawBox.centerPoint)
                }
                return result.rawBox.centerPoint
            }()

            let placeOnRight = visiblePoint.x >= 0.48
            let noteWidth = 216.0
            let noteHeight = 124.0
            let gap = 42.0
            let targetWorldY = targetNode.frame.y + targetNode.frame.height * visiblePoint.y
            let noteX = placeOnRight
                ? targetNode.frame.maxX + gap
                : targetNode.frame.minX - gap - noteWidth
            let noteY = targetWorldY - noteHeight * 0.5

            let trimmedQuery = targetQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedNote = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = trimmedNote.isEmpty ? (trimmedQuery.isEmpty ? "重点参考区域" : trimmedQuery) : trimmedNote

            let noteNode = BoardNode(
                kind: .note(title: trimmedQuery, text: body, style: .warm, fontSize: 13.5),
                frame: BoardRect(x: noteX, y: noteY, width: noteWidth, height: noteHeight),
                zIndex: (board.nodes.map(\.zIndex).max() ?? 0) + 1,
                editorialOrder: board.nodes.count
            )
            let connector = BoardConnector(
                fromNodeID: noteNode.id,
                fromAnchor: placeOnRight ? .leading : .trailing,
                toNodeID: nodeID,
                toAnchor: .auto,
                toNormalizedPoint: visiblePoint,
                label: nil,
                colorHex: "#D95D48",
                style: .curved,
                dashed: false
            )
            board.nodes.append(noteNode)
            board.connectors.append(connector)
            commitMutation(board, actionName: "添加指向批注")
            return .success(result)
        } catch {
            lastError = error.localizedDescription
            return .failure(error)
        }
    }
}
