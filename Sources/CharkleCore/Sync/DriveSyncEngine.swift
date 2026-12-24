import CryptoKit
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

public struct SyncExecutionOptions: Sendable {
    public var backendID: UUID?
    public var isPrimaryBackend: Bool
    public var deferOpPruning: Bool
    public var deferProjectionClearing: Bool
    public var progressPrefix: String?
    /// Suppresses intermediate `.scanning` / `.downloading (12%)` status broadcasts during background
    /// probes until actual remote downloads or local uploads begin.
    public var silentUntilActivity: Bool
    /// Allows a single-request `changes.list` no-op check when the transport supports a global Drive
    /// change feed, layout is warm in memory, and local pending queues are empty.
    public var allowFastPathNoOp: Bool
    /// Maximum age (seconds) of a cached layout verification before a background sync runs a full
    /// directory/thumbnail reconciliation safety check (default: 30 minutes).
    public var fastPathFullVerifyIntervalSeconds: TimeInterval

    public init(
        backendID: UUID? = nil,
        isPrimaryBackend: Bool = true,
        deferOpPruning: Bool = false,
        deferProjectionClearing: Bool = false,
        progressPrefix: String? = nil,
        silentUntilActivity: Bool = false,
        allowFastPathNoOp: Bool = false,
        fastPathFullVerifyIntervalSeconds: TimeInterval = 1_800
    ) {
        self.backendID = backendID
        self.isPrimaryBackend = isPrimaryBackend
        self.deferOpPruning = deferOpPruning
        self.deferProjectionClearing = deferProjectionClearing
        self.progressPrefix = progressPrefix
        self.silentUntilActivity = silentUntilActivity
        self.allowFastPathNoOp = allowFastPathNoOp
        self.fastPathFullVerifyIntervalSeconds = fastPathFullVerifyIntervalSeconds
    }
}

struct SecondaryAssetBinding: Codable, Sendable {
    var id: String
    let contentHash: String?

    init(id: String, contentHash: String) {
        self.id = id
        self.contentHash = contentHash
    }

    init(from decoder: Decoder) throws {
        if let legacyID = try? decoder.singleValueContainer().decode(String.self) {
            id = legacyID
            contentHash = nil
        } else {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            contentHash = try fields.decodeIfPresent(String.self, forKey: .contentHash)
        }
    }
}

public final actor DriveSyncEngine {
    private struct CachedFastPathSession {
        let account: DriveAccountInfo
        let layout: Layout
        let scope: String
        var lastFullVerifyAt: Date
    }

    private let database: LibraryDatabase
    private let media: MediaPipeline
    private let intelligence: IntelligenceEngine
    private let statusEncoder = JSONEncoder()
    private let canonicalEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
    private var currentStatus = SyncStatus()
    private var activeProgressPrefix: String? = nil
    private var running = false
    private var suppressProgressBroadcasts = false
    private var cachedFastPathSessions: [String: CachedFastPathSession] = [:]
    private struct OriginalTransfer {
        let id: UUID
        let task: Task<URL, Error>
        let progress: OriginalTransferProgress
        var consumers: Set<UUID>
    }

    private final class OriginalTransferProgress: Sendable {
        private struct State {
            var latest: (received: Int64, expected: Int64?)?
            var subscribers: [UUID: OriginalDownloadProgress.Reporter] = [:]
        }

        private let state = Mutex(State())

        func subscribe(_ id: UUID, reporter: OriginalDownloadProgress.Reporter?) {
            guard let reporter else { return }
            state.withLock {
                $0.subscribers[id] = reporter
                if let latest = $0.latest { reporter(latest.received, latest.expected) }
            }
        }

        func unsubscribe(_ id: UUID) {
            state.withLock { _ = $0.subscribers.removeValue(forKey: id) }
        }

        func report(_ received: Int64, _ expected: Int64?) {
            state.withLock {
                guard received > ($0.latest?.received ?? -1) else { return }
                $0.latest = (received, expected)
                // Reporters enqueue their own work. Keep replay and live samples in order.
                for reporter in $0.subscribers.values { reporter(received, expected) }
            }
        }
    }

    private var originalDownloads: [UUID: OriginalTransfer] = [:]
    private var lastStatusBroadcastAt: ContinuousClock.Instant?

    public init(database: LibraryDatabase, media: MediaPipeline, intelligence: IntelligenceEngine = IntelligenceEngine()) {
        self.database = database
        self.media = media
        self.intelligence = intelligence
    }

    private func revealProgressIfSilent() {
        suppressProgressBroadcasts = false
    }

    func resetFastPathCache() {
        cachedFastPathSessions.removeAll()
    }

    private func updateProgress(
        phase: SyncPhase? = nil,
        detail: String? = nil,
        progress: Double? = nil,
        forceBroadcast: Bool = false
    ) {
        guard !suppressProgressBroadcasts else { return }
        let phaseChanged = phase.map { $0 != currentStatus.phase } ?? false
        if let phase { currentStatus.phase = phase }
        if let prefix = activeProgressPrefix, let detail, !detail.isEmpty {
            currentStatus.currentDetail = "\(prefix) \(detail)"
        } else {
            currentStatus.currentDetail = detail
        }
        currentStatus.progressFraction = progress.map { min(1.0, max(0.0, $0)) }

        let now = ContinuousClock.now
        let elapsedEnough = lastStatusBroadcastAt.map { $0.duration(to: now) >= .milliseconds(50) } ?? true
        guard forceBroadcast || phaseChanged || elapsedEnough else { return }
        lastStatusBroadcastAt = now
        broadcastCurrentStatus()
    }

    private func broadcastCurrentStatus() {
        guard let data = try? statusEncoder.encode(currentStatus) else { return }
        NotificationCenter.default.post(
            name: CharkleSyncNotifications.didUpdateSyncStatus,
            object: nil,
            userInfo: [CharkleSyncNotifications.statusDataKey: data]
        )
    }

    private func notifyProgressiveMetadata(hasBoards: Bool) {
        NotificationCenter.default.post(
            name: CharkleSyncNotifications.didSyncProgressively,
            object: self,
            userInfo: [
                CharkleSyncNotifications.progressKindKey: CharkleSyncNotifications.progressKindMetadata,
                CharkleSyncNotifications.hasBoardsKey: hasBoards
            ]
        )
    }

    private func notifyProgressiveThumbnails(_ assetIDs: [UUID]) {
        guard !assetIDs.isEmpty else { return }
        NotificationCenter.default.post(
            name: CharkleSyncNotifications.didSyncProgressively,
            object: self,
            userInfo: [
                CharkleSyncNotifications.progressKindKey: CharkleSyncNotifications.progressKindThumbnails,
                CharkleSyncNotifications.thumbnailAssetIDsKey: assetIDs
            ]
        )
    }

    public func status() async -> SyncStatus {
        var status = currentStatus
        status.pendingOpCount = (try? await database.pendingOpCount()) ?? status.pendingOpCount
        return status
    }

    func restoreStatus(_ status: SyncStatus) {
        if !running { currentStatus = status }
    }

    func updateSignedInAccount(_ account: DriveAccountInfo?, activeMode: DriveTransportMode) async {
        currentStatus.account = account
        currentStatus.activeMode = activeMode
        if account != nil {
            currentStatus.lastError = nil
            if case .error = currentStatus.phase {
                currentStatus.phase = .idle
            }
        } else {
            currentStatus.lastSyncedAt = nil
            currentStatus.phase = .idle
            cachedFastPathSessions.removeAll()
        }
        try? await database.setState("lastSyncStatus", currentStatus)
    }

    func updateBackendStatuses(
        _ statuses: [SyncBackendStatus],
        activeMode: DriveTransportMode? = nil,
        phase: SyncPhase? = nil,
        detail: String? = nil,
        progress: Double? = nil,
        lastError: String?? = nil,
        markSyncedNow: Bool = false,
        lastSyncedAtOverride: Date?? = nil
    ) async {
        currentStatus.backendStatuses = statuses
        if let activeMode { currentStatus.activeMode = activeMode }
        if let phase { currentStatus.phase = phase }
        if let detail { currentStatus.currentDetail = detail }
        if let progress { currentStatus.progressFraction = min(1.0, max(0.0, progress)) }
        if let lastError { currentStatus.lastError = lastError }
        if markSyncedNow {
            currentStatus.lastSyncedAt = Date()
        } else if let lastSyncedAtOverride {
            currentStatus.lastSyncedAt = lastSyncedAtOverride
        }
        currentStatus.pendingOpCount = (try? await database.pendingOpCount()) ?? currentStatus.pendingOpCount
        try? await database.setState("lastSyncStatus", currentStatus)
        broadcastCurrentStatus()
    }

    public func sync(
        using transport: any DriveTransport,
        config: DriveSyncConfig,
        allowLocalFolderSync: Bool = false,
        quietErrors: Bool = false,
        options: SyncExecutionOptions = .init()
    ) async throws -> SyncReport {
        if config.mode == .localOnly && !allowLocalFolderSync { return SyncReport() }
        guard !running else { throw DriveTransportError.notConfigured("当前已有同步任务正在运行，请稍候。") }
        running = true
        activeProgressPrefix = options.progressPrefix
        suppressProgressBroadcasts = options.silentUntilActivity
        defer {
            running = false
            activeProgressPrefix = nil
            suppressProgressBroadcasts = false
        }

        if !options.isPrimaryBackend {
            return try await syncSecondaryBackend(
                using: transport,
                config: config,
                options: options,
                quietErrors: quietErrors
            )
        }

        currentStatus.activeMode = config.mode
        currentStatus.lastError = nil
        let start = ContinuousClock.now
        let opCursorKey = options.backendID.map { "backend.opCursor.\($0.uuidString)" }
        let sharedRootID = config.mode == .directAPIWithGDirect ? config.resolvedSharedFolderID : nil
        let rootPath = Self.resolvedRootPath(for: config)
        let fastPathKey = "\(options.backendID?.uuidString ?? "primary"):\(config.mode.rawValue):\(transport.displayName):\(rootPath):\(sharedRootID ?? "")"
        let cached = cachedFastPathSessions[fastPathKey]
        let verifyInventory = cached.map {
            Date().timeIntervalSince($0.lastFullVerifyAt) >= options.fastPathFullVerifyIntervalSeconds
        } ?? false

        do {
            if options.allowFastPathNoOp,
               sharedRootID == nil,
               transport.supportsGlobalChangeFeedFastPath,
               let cached, !verifyInventory,
               let noOpReport = try await tryFastPathNoOp(
                   cached: cached,
                   fastPathKey: fastPathKey,
                   transport: transport,
                   config: config,
                   options: options,
                   opCursorKey: opCursorKey,
                   start: start
               ) {
                return noOpReport
            }

            updateProgress(phase: .scanning, detail: "正在连接\(config.mode.localizedLabel)…", progress: 0.04, forceBroadcast: true)
            updateProgress(phase: .scanning, detail: "正在连接\(config.mode.localizedLabel)并检查目录…", progress: 0.06, forceBroadcast: true)
            async let accountTask = transport.accountInfo()
            async let layoutTask = makeLayout(using: transport, rootPath: rootPath, sharedRootID: sharedRootID)
            let (account, layoutResult) = try await (accountTask, layoutTask)
            currentStatus.account = account
            let layout = layoutResult.layout
            let scopePrefix: String = {
                if let bid = options.backendID, bid != SyncBackendProfile.legacyPrimaryID {
                    return "remote.backend.\(bid.uuidString)."
                }
                return "remote."
            }()
            let scope = scopePrefix + DriveFiles.stableUUID("\(transport.displayName):\(account.email):\(layout.root)").uuidString

            var report = SyncReport()
            updateProgress(phase: .downloading(completed: 0, total: 0), detail: "正在并行拉取元数据与目录结构…", progress: 0.12, forceBroadcast: true)

            async let manifestTask: Void = updateManifest(layout, existingManifest: layoutResult.manifestFile, scope: scope, transport: transport)
            async let remoteThumbnailsTask: [String: RemoteDriveFile] = {
                guard config.syncThumbnails else { return [:] }
                return Self.keyedByNameStatic(try await transport.listFiles(inFolderID: layout.thumbnails))
            }()
            async let inventoryTask = fetchInventory(
                layout,
                transport: transport,
                scope: scope,
                forceFullCrawl: sharedRootID != nil || verifyInventory
            )

            var pulled = try await pullOps(layout, from: transport, scope: scope, syncEmbeddings: config.syncEmbeddings)
            report.downloadedOps += pulled.count
            var changedBoards = pulled.boards
            if pulled.count > 0 {
                notifyProgressiveMetadata(hasBoards: !changedBoards.isEmpty)
            }

            try await manifestTask
            let remoteThumbnails = try await remoteThumbnailsTask

            var prefetchedThumbnailStamps: [String: String]?
            if config.syncThumbnails && !remoteThumbnails.isEmpty {
                prefetchedThumbnailStamps = try await downloadMissingRemoteThumbnails(
                    files: remoteThumbnails,
                    dirty: nil,
                    scope: scope,
                    transport: transport,
                    progressStart: 0.22,
                    progressSpan: 0.22
                )
            }

            let cursorSeq: Int64 = if options.deferOpPruning, let opCursorKey {
                (try? await database.state(opCursorKey, as: Int64.self)) ?? 0
            } else {
                0
            }
            let pending = options.deferOpPruning
                ? try await database.pendingOps(afterSeq: cursorSeq, as: SyncOperation.self, limit: 10_000)
                : try await database.pendingOps(as: SyncOperation.self, limit: 10_000)
            currentStatus.pendingOpCount = pending.count
            updateProgress(phase: .scanning, detail: "正在比对云端与本地目录…", progress: 0.46, forceBroadcast: true)
            let inventory = try await inventoryTask
            let conflictCheckpointKey = scope + ".capturedConflicts"
            let capturedConflicts: [String: RemoteDriveFile] = try await database.state(conflictCheckpointKey) ?? [:]
            let reconciled = try await reconcile(
                inventory,
                layout: layout,
                transport: transport,
                config: config,
                scope: scope,
                pending: pending,
                afterContentSeq: cursorSeq,
                capturedConflicts: capturedConflicts,
                conflictCheckpointKey: conflictCheckpointKey,
                remoteThumbnails: remoteThumbnails
            )
            report.discoveredRemoteAssets = reconciled.discovered
            report.discoveredAssetIDs = reconciled.discoveredIDs
            report.reconciledRenames = reconciled.renames
            report.contentConflicts = reconciled.conflicts
            var savedFiles = inventory.current.files
            for removedID in reconciled.removedFileIDs {
                savedFiles.removeValue(forKey: removedID)
            }
            var state = inventory.current
            state.files = savedFiles
            state.deferredFileIDs = reconciled.deferredFileIDs
            let inventoryUnchanged = inventory.previousStartPageToken == inventory.current.startPageToken
                && savedFiles == inventory.previous
                && state.deferredFileIDs == inventory.current.deferredFileIDs
            if !inventoryUnchanged || !capturedConflicts.isEmpty || !reconciled.conflicts.isEmpty {
                let reconciledInventory = state
                try await database.transaction { store in
                    try store.setState(scope + ".inventory", reconciledInventory)
                    try store.setState(conflictCheckpointKey, Optional<[String: RemoteDriveFile]>.none)
                }
            }

            let unboundLinkedIDs: Set<UUID> = config.mode.isCloudBacked
                ? (try await unboundCloudLinkedAssetIDs(
                    for: transport,
                    inventoryFiles: savedFiles,
                    layoutRoot: layout.root
                ))
                : []
            var unprojectedContentAssetIDs = Set<UUID>()
            if !pending.isEmpty || !unboundLinkedIDs.isEmpty {
                revealProgressIfSilent()
                let totalUploadWork = max(pending.count, unboundLinkedIDs.count)
                updateProgress(phase: .uploading(completed: 0, total: totalUploadWork), detail: "准备上传本地新增与变更…", progress: 0.68, forceBroadcast: true)
                let uploadResult = try await uploadPhysical(
                    for: pending.map { $0.1 },
                    extraAssetIDs: unboundLinkedIDs,
                    isCloudBacked: config.mode.isCloudBacked,
                    layout: layout,
                    transport: transport,
                    scope: scope
                )
                unprojectedContentAssetIDs = uploadResult.unprojectedContentAssetIDs
                var inventoryMutated = false
                if !uploadResult.removedFiles.isEmpty {
                    for removedID in uploadResult.removedFiles {
                        savedFiles.removeValue(forKey: removedID)
                    }
                    inventoryMutated = true
                }
                if !uploadResult.removedFolders.isEmpty {
                    for removedFolderID in uploadResult.removedFolders {
                        savedFiles.removeValue(forKey: removedFolderID)
                    }
                    inventoryMutated = true
                }
                if !uploadResult.renamedPrefixes.isEmpty {
                    savedFiles = Self.applyingRenamedPrefixes(uploadResult.renamedPrefixes, to: savedFiles)
                    inventoryMutated = true
                }
                for (oldID, file) in uploadResult.movedFiles {
                    savedFiles.removeValue(forKey: oldID)
                    savedFiles[file.id] = file
                    inventoryMutated = true
                }
                if inventoryMutated {
                    state.files = savedFiles
                    try await database.setState(scope + ".inventory", state)
                }
            }
            // `uploadPhysical` skips every `projectLocation == false` operation (such as reconcile
            // metadata/location updates, Drive identity bindings, and AI/OCR/EXIF enrichment), and
            // `.board` / `.deleteBoard` / `.vector` ops never require `uploadPhysical` projection
            // (`writeBoards` runs after `pushOps` using `changedBoards`). Only projecting `.asset` /
            // `.folder` mutations (`projectLocation != false`) and physical deletes must stop past
            // `cutoff` so their files/folders are projected first on a follow-up sync pass before
            // `acknowledgeOps` prunes `sync_ops <= endSeq`.
            let ready = options.deferOpPruning
                ? try await database.pendingOps(afterSeq: cursorSeq, as: SyncOperation.self, limit: 10_000)
                : try await database.pendingOps(as: SyncOperation.self, limit: 10_000)
            var publishable: [(Int64, SyncOperation)] = []
            let cutoff = pending.last?.0 ?? 0
            for row in ready {
                if row.0 > cutoff {
                    let isSafeWithoutPhysicalProjection: Bool
                    switch row.1.change {
                    case .asset, .folder:
                        isSafeWithoutPhysicalProjection = row.1.projectLocation == false
                    case .board, .deleteBoard, .vector:
                        isSafeWithoutPhysicalProjection = true
                    case .deleteAsset, .deleteFolder:
                        isSafeWithoutPhysicalProjection = false
                    }
                    guard isSafeWithoutPhysicalProjection else { break }
                }
                if case .asset(let delta) = row.1.change,
                   delta.touchesContent,
                   row.1.projectLocation != false,
                   unprojectedContentAssetIDs.contains(delta.id) {
                    // Never publish or acknowledge a content op whose physical bytes were not projected.
                    break
                }
                publishable.append(row)
                switch row.1.change {
                case .board(let delta): changedBoards.insert(delta.id)
                case .deleteBoard(let id): changedBoards.insert(id)
                default: break
                }
            }
            if !publishable.isEmpty {
                revealProgressIfSilent()
                updateProgress(phase: .uploading(completed: 0, total: publishable.count), detail: "正在上传同步日志…", progress: 0.82, forceBroadcast: true)
                report.uploadedOps = try await pushOps(
                    publishable,
                    to: transport,
                    layout: layout,
                    syncEmbeddings: config.syncEmbeddings,
                    deferOpPruning: options.deferOpPruning,
                    cursorKey: opCursorKey
                )
                pulled = try await pullOps(layout, from: transport, scope: scope, syncEmbeddings: config.syncEmbeddings)
                report.downloadedOps += pulled.count
                changedBoards.formUnion(pulled.boards)
            }

            // Only after `pushOps` durably publishes new `driveFileID` bindings, trash any superseded
            // remote IDs left behind by ID-based `replaceOriginal` (and clear their durable trackers).
            let pendingReplacePrefix = scope + ".pendingReplaceTrash."
            let pendingReplaces: [(String, PendingReplacedRemoteCleanup)] = (try? await database.states(
                withPrefix: pendingReplacePrefix,
                as: PendingReplacedRemoteCleanup.self
            )) ?? []
            if !pendingReplaces.isEmpty {
                let currentCursorSeq: Int64 = if options.deferOpPruning, let opCursorKey {
                    (try? await database.state(opCursorKey, as: Int64.self)) ?? cursorSeq
                } else {
                    0
                }
                let remainingOps = options.deferOpPruning
                    ? try await database.pendingOps(afterSeq: currentCursorSeq, as: SyncOperation.self, limit: 10_000)
                    : try await database.pendingOps(as: SyncOperation.self, limit: 10_000)
                let unpushedIdentityOrContentAssetIDs = Set(remainingOps.compactMap { row -> UUID? in
                    if case .asset(let delta) = row.1.change,
                       delta.touchesContent || delta.fields["driveFileID"] != nil {
                        return delta.id
                    }
                    return nil
                })
                var clearedReplaceKeys: [String] = []
                var trashedReplacedIDs: [String] = []
                let isPathTransport = Self.isPathBasedTransport(transport)
                for (stateKey, entry) in pendingReplaces {
                    guard !unpushedIdentityOrContentAssetIDs.contains(entry.assetID),
                          !unprojectedContentAssetIDs.contains(entry.assetID) else { continue }
                    let boundLiveAsset = try await database.asset(driveID: entry.replacedRemoteID)
                    guard boundLiveAsset == nil else {
                        clearedReplaceKeys.append(stateKey)
                        continue
                    }
                    guard Self.isRemoteIDCompatible(entry.replacedRemoteID, with: transport) else {
                        clearedReplaceKeys.append(stateKey)
                        continue
                    }
                    do {
                        if isPathTransport {
                            if let expectedSHA = entry.expectedSHA256, !expectedSHA.isEmpty {
                                let trashedOrAbsent = try await Self.trashPathBoundRemoteFile(
                                    remoteID: entry.replacedRemoteID,
                                    expectedSHA256s: [expectedSHA],
                                    transport: transport,
                                    staging: media.staging
                                )
                                clearedReplaceKeys.append(stateKey)
                                if trashedOrAbsent {
                                    trashedReplacedIDs.append(entry.replacedRemoteID)
                                }
                            } else {
                                // Without content identity on a path-based transport, never blindly delete by path.
                                clearedReplaceKeys.append(stateKey)
                            }
                        } else {
                            try await Self.trashIfPresentStatic(entry.replacedRemoteID, transport: transport)
                            clearedReplaceKeys.append(stateKey)
                            trashedReplacedIDs.append(entry.replacedRemoteID)
                        }
                    } catch {
                        if Self.isFatalSyncError(error) { throw error }
                    }
                }
                if !clearedReplaceKeys.isEmpty {
                    let toClear = clearedReplaceKeys
                    try? await database.transaction { store in
                        for key in toClear {
                            try store.setState(key, Optional<PendingReplacedRemoteCleanup>.none)
                        }
                    }
                }
                if !trashedReplacedIDs.isEmpty {
                    for id in trashedReplacedIDs {
                        savedFiles.removeValue(forKey: id)
                    }
                    state.files = savedFiles
                    try await database.setState(scope + ".inventory", state)
                }
            }

            // Enqueue projecting sync ops for any conflict copies captured during `reconcile` as well as
            // any durable `pending.conflictOp.*` markers left by a prior interrupted/failed `pushOps`,
            // strictly AFTER `pushOps` + deferred old-ID cleanup so `copy` never blocks `driveFileID` binds.
            let persistedConflictOps: [(String, Bool)] = (try? await database.states(
                withPrefix: "pending.conflictOp.",
                as: Bool.self
            )) ?? []
            var conflictCopyIDs = Set(reconciled.conflicts.map(\.conflictID))
            var orphanConflictOpKeys: [String] = []
            for (key, active) in persistedConflictOps {
                let rawID = String(key.dropFirst("pending.conflictOp.".count))
                if active, let uuid = UUID(uuidString: rawID) {
                    conflictCopyIDs.insert(uuid)
                } else {
                    orphanConflictOpKeys.append(key)
                }
            }
            if !conflictCopyIDs.isEmpty || !orphanConflictOpKeys.isEmpty {
                let idsToEnqueue = Array(conflictCopyIDs).sorted { $0.uuidString < $1.uuidString }
                let keysToClean = orphanConflictOpKeys
                try await database.transaction { store in
                    for key in keysToClean {
                        try store.setState(key, Optional<Bool>.none)
                    }
                    for copyID in idsToEnqueue {
                        let stateKey = "pending.conflictOp." + copyID.uuidString
                        guard let copy = try store.asset(id: copyID) else {
                            try store.setState(stateKey, Optional<Bool>.none)
                            continue
                        }
                        if (try store.state(stateKey, as: Bool.self)) == true {
                            _ = try store.saveAssetLocally(copy, projectLocation: true)
                        }
                    }
                }
            }

            updateProgress(phase: .merging, detail: "正在同步情绪板与缩略图…", progress: 0.88, forceBroadcast: true)
            try await writeBoards(
                layout,
                transport: transport,
                scope: scope,
                changedBoards: changedBoards,
                deferProjectionClearing: options.deferProjectionClearing
            )
            if config.syncThumbnails {
                try await syncThumbnails(
                    layout,
                    transport: transport,
                    scope: scope,
                    prefetchedRemoteFiles: remoteThumbnails,
                    knownStamps: prefetchedThumbnailStamps,
                    deferProjectionClearing: options.deferProjectionClearing
                )
            }
            if config.syncEmbeddings {
                updateProgress(phase: .merging, detail: "正在同步智能搜索索引…", progress: 0.94)
                try await writeEmbeddings(
                    layout,
                    transport: transport,
                    deferProjectionClearing: options.deferProjectionClearing
                )
            }
            if report.discoveredRemoteAssets > 0 || report.reconciledRenames > 0 || !changedBoards.isEmpty {
                notifyProgressiveMetadata(hasBoards: !changedBoards.isEmpty)
            }
            try await fetchPinnedOriginals(using: transport)
            try await database.removeDeletedMedia(using: media)
            report.updatedBoards = changedBoards.count
            let duration = start.duration(to: .now).components
            report.durationSeconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
            currentStatus.lastSyncedAt = Date()
            currentStatus.lastError = nil
            currentStatus.pendingOpCount = (try? await database.pendingOpCount()) ?? 0
            currentStatus.phase = .idle
            currentStatus.currentDetail = nil
            currentStatus.progressFraction = nil
            if sharedRootID == nil && transport.supportsGlobalChangeFeedFastPath {
                cachedFastPathSessions[fastPathKey] = CachedFastPathSession(
                    account: account,
                    layout: layout,
                    scope: scope,
                    lastFullVerifyAt: Date()
                )
            }
            try await database.setState("lastSyncStatus", currentStatus)
            broadcastCurrentStatus()
            return report
        } catch {
            if error is CancellationError || quietErrors {
                currentStatus.pendingOpCount = (try? await database.pendingOpCount()) ?? currentStatus.pendingOpCount
                currentStatus.phase = .idle
                currentStatus.currentDetail = nil
                currentStatus.progressFraction = nil
            } else {
                currentStatus.phase = .error(error.localizedDescription)
                currentStatus.lastError = error.localizedDescription
                currentStatus.currentDetail = error.localizedDescription
                currentStatus.progressFraction = nil
            }
            broadcastCurrentStatus()
            throw error
        }
    }

    nonisolated static func activeScopeStateKey(for backendID: UUID) -> String {
        "backend.activeScope.\(backendID.uuidString)"
    }

    nonisolated static func scopedOpCursorKey(for scope: String) -> String {
        "backend.opCursor.\(scope)"
    }

    nonisolated static func scopedRemoteAssetsKey(for scope: String) -> String {
        "backend.remoteAssets.\(scope)"
    }

    nonisolated static func scopedRemoteFoldersKey(for scope: String) -> String {
        "backend.remoteFolders.\(scope)"
    }

    nonisolated static func scopedInitializedKey(for scope: String) -> String {
        "backend.initialized.\(scope)"
    }

    /// Ensures a remote ID belongs strictly within the active target root for path-based transports
    /// (preventing cross-root deletions when a secondary backend is retargeted from directory A to B).
    nonisolated static func isRemoteIDWithinTargetRoot(
        _ id: String,
        layoutRoot: String,
        transport: any DriveTransport
    ) -> Bool {
        guard isRemoteIDCompatible(id, with: transport) else { return false }
        guard !id.split(separator: "/").contains("..") else { return false }
        if transport is MountedVolumeTransport {
            let trimmedRoot = layoutRoot.hasSuffix("/") ? String(layoutRoot.dropLast()) : layoutRoot
            guard !trimmedRoot.isEmpty else { return false }
            return id.hasPrefix(trimmedRoot + "/")
        }
        if transport is ICloudDriveTransport {
            if layoutRoot == ICloudDriveTransport.pathIDPrefix {
                return id.hasPrefix(ICloudDriveTransport.pathIDPrefix)
                    && id.count > ICloudDriveTransport.pathIDPrefix.count
            }
            let trimmedRoot = layoutRoot.hasSuffix("/") ? String(layoutRoot.dropLast()) : layoutRoot
            return id.hasPrefix(trimmedRoot + "/")
        }
        if transport is WebDAVTransport {
            let trimmedRoot = layoutRoot.hasSuffix("/") ? String(layoutRoot.dropLast()) : layoutRoot
            if trimmedRoot.isEmpty || trimmedRoot == "/" {
                return id.hasPrefix("/") && id.count > 1
            }
            return id.hasPrefix(trimmedRoot + "/")
        }
        return true
    }

    /// Non-clobbering bidirectional mirror sync for simultaneously connected secondary backends
    /// (e.g. iCloud Drive or WebDAV running alongside primary Google Drive).
    /// Keeps its own per-scope remote folder/asset ID maps and op cursor so primary `driveFileID` bindings
    /// are never overwritten, retargeting A -> B never touches old directory A, and fresh replicas bootstrap cleanly.
    private func syncSecondaryBackend(
        using transport: any DriveTransport,
        config: DriveSyncConfig,
        options: SyncExecutionOptions,
        quietErrors: Bool
    ) async throws -> SyncReport {
        let backendID = options.backendID ?? UUID()
        let start = ContinuousClock.now
        let activeScopeKey = Self.activeScopeStateKey(for: backendID)
        let legacyOpCursorKey = "backend.opCursor.\(backendID.uuidString)"
        let legacyRemoteAssetsKey = "backend.remoteAssets.\(backendID.uuidString)"
        let legacyRemoteFoldersKey = "backend.remoteFolders.\(backendID.uuidString)"

        updateProgress(phase: .scanning, detail: "正在连接\(config.mode.localizedLabel)…", progress: 0.08, forceBroadcast: true)
        do {
            let sharedRootID = config.mode == .directAPIWithGDirect ? config.resolvedSharedFolderID : nil
            let rootPath = Self.resolvedRootPath(for: config)
            async let accountTask = transport.accountInfo()
            async let layoutTask = makeLayout(using: transport, rootPath: rootPath, sharedRootID: sharedRootID)
            let (account, layoutResult) = try await (accountTask, layoutTask)
            let layout = layoutResult.layout
            let scope = "remote.backend.\(backendID.uuidString)." + DriveFiles.stableUUID("\(transport.displayName):\(account.email):\(layout.root)").uuidString
            let opCursorKey = Self.scopedOpCursorKey(for: scope)
            let remoteAssetsKey = Self.scopedRemoteAssetsKey(for: scope)
            let remoteFoldersKey = Self.scopedRemoteFoldersKey(for: scope)
            let initializedKey = Self.scopedInitializedKey(for: scope)
            let previousActiveScope: String? = try? await database.state(activeScopeKey)

            var report = SyncReport()
            try await updateManifest(layout, existingManifest: layoutResult.manifestFile, scope: scope, transport: transport)

            // 1. Pull remote metadata ops & missing thumbnails from this secondary backend
            updateProgress(phase: .downloading(completed: 0, total: 0), detail: "拉取增量元数据与缩略图…", progress: 0.20, forceBroadcast: true)
            var pulled = try await pullOps(layout, from: transport, scope: scope, syncEmbeddings: config.syncEmbeddings)
            report.downloadedOps += pulled.count
            var changedBoards = pulled.boards
            if pulled.count > 0 {
                notifyProgressiveMetadata(hasBoards: !changedBoards.isEmpty)
            }

            let remoteThumbnails: [String: RemoteDriveFile] = if config.syncThumbnails {
                Self.keyedByNameStatic(try await transport.listFiles(inFolderID: layout.thumbnails))
            } else { [:] }
            var prefetchedThumbnailStamps: [String: String]?
            if config.syncThumbnails && !remoteThumbnails.isEmpty {
                prefetchedThumbnailStamps = try await downloadMissingRemoteThumbnails(
                    files: remoteThumbnails,
                    dirty: nil,
                    scope: scope,
                    transport: transport,
                    progressStart: 0.25,
                    progressSpan: 0.15
                )
            }

            // 2. Load scope-isolated secondary bindings; only absorb legacy unscoped keys when upgrading
            // the exact same target root (NEVER across a root switch A -> B).
            var remoteFolders: [String: String] = (try? await database.state(remoteFoldersKey)) ?? [:]
            var remoteAssets: [String: SecondaryAssetBinding] = try await database.state(remoteAssetsKey) ?? [:]
            let sameOrFirstScope = previousActiveScope == nil || previousActiveScope == scope
            var absorbedLegacyForScope = false
            if sameOrFirstScope {
                if let legacyFolders: [String: String] = try? await database.state(legacyRemoteFoldersKey),
                   !legacyFolders.isEmpty {
                    for (folderIDStr, remoteFolderID) in legacyFolders
                    where Self.isRemoteIDWithinTargetRoot(remoteFolderID, layoutRoot: layout.root, transport: transport) {
                        remoteFolders[folderIDStr] = remoteFolderID
                        absorbedLegacyForScope = true
                    }
                    try await database.setState(legacyRemoteFoldersKey, Optional<[String: String]>.none)
                }
                if let legacyAssets: [String: SecondaryAssetBinding] = try await database.state(legacyRemoteAssetsKey),
                   !legacyAssets.isEmpty {
                    for (assetIDStr, binding) in legacyAssets
                    where Self.isRemoteIDWithinTargetRoot(binding.id, layoutRoot: layout.root, transport: transport) {
                        remoteAssets[assetIDStr] = binding
                        absorbedLegacyForScope = true
                    }
                    try await database.setState(legacyRemoteAssetsKey, Optional<[String: SecondaryAssetBinding]>.none)
                }
            }
            // Drop any persisted binding outside the active target root before deletion or mirroring.
            remoteFolders = remoteFolders.filter {
                Self.isRemoteIDWithinTargetRoot($0.value, layoutRoot: layout.root, transport: transport)
            }
            remoteAssets = remoteAssets.filter {
                Self.isRemoteIDWithinTargetRoot($0.value.id, layoutRoot: layout.root, transport: transport)
            }
            try await database.setState(activeScopeKey, scope)

            let allFolders = try await database.fetchFolders()
            let foldersByID = Dictionary(uniqueKeysWithValues: allFolders.map { ($0.id, $0) })
            let existingAssetIDs = try await database.existingAssetIDs()
            var cursorSeq: Int64 = try await database.state(opCursorKey) ?? 0
            if cursorSeq == 0, sameOrFirstScope, absorbedLegacyForScope,
               let legacyCursor: Int64 = try? await database.state(legacyOpCursorKey), legacyCursor > 0 {
                cursorSeq = legacyCursor
                try await database.setState(opCursorKey, cursorSeq)
                try await database.setState(legacyOpCursorKey, Optional<Int64>.none)
            }
            let isScopeInitialized: Bool = (try? await database.state(initializedKey)) ?? false
            let pending = try await database.pendingOps(afterSeq: cursorSeq, as: SyncOperation.self, limit: 10_000)
            var changedFolders = Set<UUID>()
            var changedContent = Set<UUID>()
            for (_, op) in pending where op.projectLocation != false {
                switch op.change {
                case .folder(let folder): changedFolders.insert(folder.id)
                case .asset(let delta) where delta.touchesContent: changedContent.insert(delta.id)
                default: break
                }
            }

            // 2a. Propagate permanent asset deletions to this secondary backend so deleted files never linger or resurrect
            let staleSecondaryAssetKeys = remoteAssets.filter { key, _ in
                UUID(uuidString: key).map { !existingAssetIDs.contains($0) } ?? true
            }
            if !staleSecondaryAssetKeys.isEmpty {
                let fingerprints = try await database.states(withPrefix: "deleted.content.", as: DeletedAssetFingerprint.self)
                let hashesByAsset = Dictionary(grouping: fingerprints.map(\.1), by: \.assetID)
                for (key, binding) in staleSecondaryAssetKeys {
                    if let id = UUID(uuidString: key),
                       try await database.isTombstoned("asset", id: id),
                       let hash = binding.contentHash ?? hashesByAsset[id]?.max(by: { $0.deletedAt < $1.deletedAt })?.sha256,
                       Self.isRemoteIDWithinTargetRoot(binding.id, layoutRoot: layout.root, transport: transport) {
                        do {
                            if try await remoteFileMatchesHash(fileID: binding.id, expectedSHA256: hash, transport: transport) {
                                try await transport.trashFile(fileID: binding.id)
                            }
                        } catch DriveTransportError.fileNotFound {
                        } catch DriveTransportError.httpError(statusCode: 404, message: _) {
                        }
                    }
                    remoteAssets.removeValue(forKey: key)
                }
            }

            // 2b. Propagate deleted folders to this secondary backend (deepest-first, only when empty)
            var staleSecondaryFolderKeys: [(key: String, remoteID: String)] = []
            for (folderIDStr, remoteFolderID) in remoteFolders {
                guard let uuid = UUID(uuidString: folderIDStr), foldersByID[uuid] != nil else {
                    staleSecondaryFolderKeys.append((folderIDStr, remoteFolderID))
                    continue
                }
            }
            if !staleSecondaryFolderKeys.isEmpty {
                let compatibleFolderIDs = staleSecondaryFolderKeys
                    .map(\.remoteID)
                    .filter { Self.isRemoteIDWithinTargetRoot($0, layoutRoot: layout.root, transport: transport) }
                _ = try await Self.trashEmptyFoldersDeepestFirst(
                    compatibleFolderIDs,
                    inventoryFiles: [:],
                    transport: transport
                )
                for item in staleSecondaryFolderKeys {
                    remoteFolders.removeValue(forKey: item.key)
                }
            }

            var unprojectedSecondaryContentAssetIDs = Set<UUID>()
            let pendingSecondaryReplaceTrashKey = scope + ".pendingReplaceTrash"
            var deferredSecondaryTrash: [PendingSecondaryReplacedRemoteCleanup] = (try? await database.state(pendingSecondaryReplaceTrashKey)) ?? []
            do {
                updateProgress(phase: .uploading(completed: 0, total: allFolders.count), detail: "同步目录结构…", progress: 0.45, forceBroadcast: true)
                for folder in allFolders {
                    _ = try await ensureSecondaryFolder(
                        folder.id,
                        foldersByID: foldersByID,
                        layoutRoot: layout.root,
                        transport: transport,
                        remoteFolders: &remoteFolders,
                        remoteAssets: &remoteAssets,
                        changedFolders: &changedFolders
                    )
                }

                // 3. Mirror locally cached active assets onto this secondary backend without clobbering primary driveFileID
                let activeAssets = try await database.fetchAssets(matching: FilterCriteria(includeTrashed: false))
                var parentListingCache: [String: [RemoteDriveFile]] = [:]
                var boundRemoteIDs = Set(remoteAssets.values.map(\.id))
                let unmappedCached = activeAssets.filter { asset in
                    if !config.mode.isCloudBacked, asset.isLinkedOriginal, !media.hasStoredOriginal(for: asset) {
                        return false
                    }
                    // Without a local original there is nothing to mirror. Skip this asset rather than
                    // failing the whole backend; the remote copy keeps its previous content.
                    guard media.cachedOriginal(for: asset) != nil else {
                        if changedContent.contains(asset.id) {
                            unprojectedSecondaryContentAssetIDs.insert(asset.id)
                        }
                        return false
                    }
                    return remoteAssets[asset.id.uuidString]?.contentHash == nil || changedContent.contains(asset.id)
                }
                if !unmappedCached.isEmpty {
                    let secondarySnapshotDir = media.staging.appending(
                        path: "secondary-upload-\(UUID().uuidString)",
                        directoryHint: .isDirectory
                    )
                    try FileManager.default.createDirectory(at: secondarySnapshotDir, withIntermediateDirectories: true)
                    defer { try? FileManager.default.removeItem(at: secondarySnapshotDir) }

                    let total = unmappedCached.count
                    var uploadsSinceCheckpoint = 0
                    var takenNamesByParent: [String: Set<String>] = [:]
                    for (index, asset) in unmappedCached.enumerated() {
                        guard let localURL = media.cachedOriginal(for: asset) else {
                            if changedContent.contains(asset.id) {
                                unprojectedSecondaryContentAssetIDs.insert(asset.id)
                            }
                            continue
                        }
                        let snapshot = try MediaPipeline.createDigestedSnapshot(from: localURL, in: secondarySnapshotDir)
                        defer { snapshot.cleanup() }
                        let targetParentID = asset.folderID.flatMap { remoteFolders[$0.uuidString] } ?? layout.inbox
                        let existingFiles: [RemoteDriveFile]
                        if let cached = parentListingCache[targetParentID] {
                            existingFiles = cached
                        } else {
                            let listed = try await transport.listFiles(inFolderID: targetParentID)
                            parentListingCache[targetParentID] = listed
                            takenNamesByParent[targetParentID] = Set(listed.map { $0.name.lowercased() })
                            existingFiles = listed
                        }

                        let safeName = DriveFiles.sanitizedFileName(asset.fileName)
                        let shortID = String(asset.id.uuidString.lowercased().prefix(8))
                        // The file changed again after its content op. The next refresh records a newer op
                        // that a later sync mirrors; skipping keeps one asset from blocking the backend.
                        if changedContent.contains(asset.id), snapshot.sha256 != asset.contentHash {
                            unprojectedSecondaryContentAssetIDs.insert(asset.id)
                            continue
                        }
                        let assetKey = asset.id.uuidString
                        if let binding = remoteAssets[assetKey] {
                            let remoteID = binding.id
                            if binding.contentHash == snapshot.sha256 { continue }
                            if let remote = existingFiles.first(where: { $0.id == remoteID }) {
                                let remoteHash = try await remoteFileHash(fileID: remoteID, transport: transport)
                                if remoteHash == snapshot.sha256 {
                                    remoteAssets[assetKey] = SecondaryAssetBinding(id: remoteID, contentHash: snapshot.sha256)
                                    continue
                                }
                                if remoteHash == binding.contentHash {
                                    let replaced = try await replaceOriginal(
                                        asset,
                                        snapshot: snapshot,
                                        replacing: remote,
                                        parent: targetParentID,
                                        transport: transport,
                                        expectedOldSHA256: binding.contentHash
                                    )
                                    let uploaded = replaced.uploaded
                                    boundRemoteIDs.remove(remoteID)
                                    boundRemoteIDs.insert(uploaded.id)
                                    remoteAssets[assetKey] = SecondaryAssetBinding(id: uploaded.id, contentHash: snapshot.sha256)
                                    if let deferredID = replaced.deferredTrashRemoteID,
                                       !deferredSecondaryTrash.contains(where: { $0.remoteID == deferredID }) {
                                        deferredSecondaryTrash.append(PendingSecondaryReplacedRemoteCleanup(
                                            remoteID: deferredID,
                                            expectedSHA256: replaced.deferredTrashExpectedSHA256 ?? binding.contentHash
                                        ))
                                    }
                                    parentListingCache[targetParentID] = nil
                                    takenNamesByParent[targetParentID] = nil
                                    continue
                                }
                            }
                            boundRemoteIDs.remove(remoteID)
                            remoteAssets.removeValue(forKey: assetKey)
                        }

                        let alternative = Self.nextAvailableFileName(
                            preferred: safeName, shortID: shortID,
                            takenLowercasedNames: [safeName.lowercased()], startIndex: 1
                        )
                        var match: RemoteDriveFile?
                        for candidate in existingFiles where !candidate.isFolder && !boundRemoteIDs.contains(candidate.id) {
                            guard candidate.name.caseInsensitiveCompare(safeName) == .orderedSame
                                    || candidate.name.caseInsensitiveCompare(alternative) == .orderedSame else { continue }
                            if let md5 = candidate.md5Checksum {
                                guard md5.caseInsensitiveCompare(snapshot.md5) == .orderedSame else { continue }
                            } else {
                                guard candidate.size == nil || candidate.size == snapshot.bytes,
                                      try await remoteFileMatchesHash(fileID: candidate.id, expectedSHA256: snapshot.sha256, transport: transport) else { continue }
                            }
                            match = candidate
                            break
                        }

                        let takenNames: Set<String>
                        if let cachedTaken = takenNamesByParent[targetParentID] {
                            takenNames = cachedTaken
                        } else {
                            let computed = Set(existingFiles.map { $0.name.lowercased() })
                            takenNamesByParent[targetParentID] = computed
                            takenNames = computed
                        }
                        let uploadedName = Self.nextAvailableFileName(
                            preferred: safeName,
                            shortID: shortID,
                            takenLowercasedNames: takenNames,
                            startIndex: 0
                        )

                        let uploaded: RemoteDriveFile
                        if let match {
                            uploaded = match
                        } else {
                            let created = try await Self.uploadWithConflictRetry(
                                localURL: snapshot.url, preferredName: safeName, reservedName: uploadedName,
                                shortID: shortID, mimeType: asset.mimeType, parentID: targetParentID,
                                initialTaken: takenNames, transport: transport
                            )
                            do {
                                try Self.verifyUploadedChecksum(
                                    created,
                                    expectedMD5: snapshot.md5,
                                    fileName: asset.fileName
                                )
                            } catch {
                                if Self.isRemoteIDCompatible(created.id, with: transport) {
                                    try? await Self.trashIfPresentStatic(created.id, transport: transport)
                                }
                                throw error
                            }
                            uploaded = created
                        }
                        remoteAssets[assetKey] = SecondaryAssetBinding(id: uploaded.id, contentHash: snapshot.sha256)
                        boundRemoteIDs.insert(uploaded.id)
                        if match == nil {
                            parentListingCache[targetParentID, default: []].append(uploaded)
                            takenNamesByParent[targetParentID, default: []].insert(uploaded.name.lowercased())
                        }
                        uploadsSinceCheckpoint += 1
                        if uploadsSinceCheckpoint >= 20 {
                            uploadsSinceCheckpoint = 0
                            try await database.setState(remoteFoldersKey, remoteFolders)
                            try await database.setState(remoteAssetsKey, remoteAssets)
                            if !deferredSecondaryTrash.isEmpty {
                                try await database.setState(pendingSecondaryReplaceTrashKey, deferredSecondaryTrash)
                            }
                        }

                        let frac = 0.50 + 0.25 * (Double(index + 1) / Double(max(1, total)))
                        updateProgress(
                            phase: .uploading(completed: index + 1, total: total),
                            detail: "镜像素材 (\(index + 1)/\(total))",
                            progress: frac
                        )
                    }
                }
            } catch {
                try? await database.setState(remoteFoldersKey, remoteFolders)
                try? await database.setState(remoteAssetsKey, remoteAssets)
                if !deferredSecondaryTrash.isEmpty {
                    try? await database.setState(pendingSecondaryReplaceTrashKey, deferredSecondaryTrash)
                }
                throw error
            }

            try await database.setState(remoteFoldersKey, remoteFolders)
            try await database.setState(remoteAssetsKey, remoteAssets)
            if !deferredSecondaryTrash.isEmpty {
                try await database.setState(pendingSecondaryReplaceTrashKey, deferredSecondaryTrash)
            }

            // 4. Bootstrap full metadata snapshot for a newly initialized secondary target scope
            // so an empty library restoring from this replica preserves exact UUIDs, folders, tags, notes, clips, and boards.
            if !isScopeInitialized {
                let bootstrapUploaded = try await publishSecondaryBootstrapSnapshot(
                    to: transport,
                    layout: layout,
                    scope: scope,
                    folders: allFolders
                )
                report.uploadedOps += bootstrapUploaded
            }

            // 4b. Push local metadata/board ops after this backend's cursor (excluding primary-only driveFileID bindings)
            var publishableSecondaryPending: [(Int64, SyncOperation)] = []
            for row in pending {
                if case .asset(let delta) = row.1.change,
                   delta.touchesContent,
                   row.1.projectLocation != false,
                   unprojectedSecondaryContentAssetIDs.contains(delta.id) {
                    break
                }
                publishableSecondaryPending.append(row)
            }
            let secondaryOps = publishableSecondaryPending.filter { row in
                switch row.1.change {
                case .asset(let delta):
                    let isPrimaryBindingOnly = row.1.projectLocation == false
                        && delta.fields["driveFileID"] != nil
                        && delta.fields.keys.allSatisfy { $0 == "driveFileID" || $0 == "fileName" }
                        && delta.tagsAdded.isEmpty
                        && delta.tagsRemoved.isEmpty
                        && (delta.videoClipAnnotations?.isEmpty ?? true)
                    return !isPrimaryBindingOnly
                case .folder:
                    return row.1.projectLocation != false
                default:
                    return true
                }
            }
            if !secondaryOps.isEmpty {
                revealProgressIfSilent()
                updateProgress(phase: .uploading(completed: 0, total: secondaryOps.count), detail: "上传同步日志…", progress: 0.78, forceBroadcast: true)
                report.uploadedOps += try await pushOps(
                    secondaryOps,
                    to: transport,
                    layout: layout,
                    syncEmbeddings: config.syncEmbeddings,
                    deferOpPruning: true,
                    cursorKey: opCursorKey
                )
                pulled = try await pullOps(layout, from: transport, scope: scope, syncEmbeddings: config.syncEmbeddings)
                report.downloadedOps += pulled.count
                changedBoards.formUnion(pulled.boards)
            }
            if let lastSeq = publishableSecondaryPending.last?.0, lastSeq > cursorSeq {
                try await database.setState(opCursorKey, lastSeq)
            }

            // Trash superseded secondary remote IDs only after new bindings + bootstrap/ops are durably persisted.
            if !deferredSecondaryTrash.isEmpty {
                let isPathTransport = Self.isPathBasedTransport(transport)
                let activeRemoteIDs = Set(remoteAssets.values.map(\.id))
                var remainingSecondaryTrash: [PendingSecondaryReplacedRemoteCleanup] = []
                for item in deferredSecondaryTrash {
                    guard !activeRemoteIDs.contains(item.remoteID),
                          Self.isRemoteIDWithinTargetRoot(item.remoteID, layoutRoot: layout.root, transport: transport) else {
                        continue
                    }
                    do {
                        if isPathTransport {
                            if let expectedSHA = item.expectedSHA256, !expectedSHA.isEmpty {
                                _ = try await Self.trashPathBoundRemoteFile(
                                    remoteID: item.remoteID,
                                    expectedSHA256s: [expectedSHA],
                                    transport: transport,
                                    staging: media.staging
                                )
                            }
                        } else {
                            try await Self.trashIfPresentStatic(item.remoteID, transport: transport)
                        }
                    } catch {
                        if Self.isFatalSyncError(error) { throw error }
                        remainingSecondaryTrash.append(item)
                    }
                }
                try? await database.setState(
                    pendingSecondaryReplaceTrashKey,
                    remainingSecondaryTrash.isEmpty ? Optional<[PendingSecondaryReplacedRemoteCleanup]>.none : remainingSecondaryTrash
                )
            }

            // 5. Mirror boards, thumbnails, and search embeddings
            updateProgress(phase: .merging, detail: "同步情绪板与缩略图…", progress: 0.88, forceBroadcast: true)
            try await writeBoards(
                layout,
                transport: transport,
                scope: scope,
                changedBoards: changedBoards,
                deferProjectionClearing: options.deferProjectionClearing
            )
            if config.syncThumbnails {
                try await syncThumbnails(
                    layout,
                    transport: transport,
                    scope: scope,
                    prefetchedRemoteFiles: remoteThumbnails,
                    knownStamps: prefetchedThumbnailStamps,
                    deferProjectionClearing: options.deferProjectionClearing,
                    uploadAllMissing: !isScopeInitialized
                )
            }
            if config.syncEmbeddings {
                try await writeEmbeddings(
                    layout,
                    transport: transport,
                    deferProjectionClearing: options.deferProjectionClearing
                )
            }
            if !isScopeInitialized {
                try await database.setState(initializedKey, true)
            }

            report.updatedBoards = changedBoards.count
            let duration = start.duration(to: .now).components
            report.durationSeconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
            return report
        } catch {
            if !quietErrors, !(error is CancellationError) {
                updateProgress(phase: .error(error.localizedDescription), detail: error.localizedDescription, progress: nil, forceBroadcast: true)
            }
            throw error
        }
    }

    private func ensureSecondaryFolder(
        _ folderID: UUID,
        foldersByID: [UUID: FolderRecord],
        layoutRoot: String,
        transport: any DriveTransport,
        remoteFolders: inout [String: String],
        remoteAssets: inout [String: SecondaryAssetBinding],
        changedFolders: inout Set<UUID>,
        visited: Set<UUID> = []
    ) async throws -> String {
        let key = folderID.uuidString
        if let cached = remoteFolders[key], !changedFolders.contains(folderID) { return cached }
        guard !visited.contains(folderID), let folder = foldersByID[folderID] else { return layoutRoot }
        let parent: String
        if let parentID = folder.parentID {
            parent = try await ensureSecondaryFolder(
                parentID, foldersByID: foldersByID, layoutRoot: layoutRoot, transport: transport,
                remoteFolders: &remoteFolders, remoteAssets: &remoteAssets,
                changedFolders: &changedFolders, visited: visited.union([folderID])
            )
        } else {
            parent = layoutRoot
        }
        let name = DriveFiles.sanitizedFileName(folder.name)
        let remote: RemoteDriveFile
        if let known = remoteFolders[key],
           Self.isRemoteIDWithinTargetRoot(known, layoutRoot: layoutRoot, transport: transport) {
            do {
                remote = try await transport.moveFile(fileID: known, fromParentID: nil, toParentID: parent, newName: name)
            } catch DriveTransportError.fileNotFound {
                remote = try await transport.findOrCreateFolder(named: name, parentID: parent)
            } catch DriveTransportError.httpError(statusCode: 404, message: _) {
                remote = try await transport.findOrCreateFolder(named: name, parentID: parent)
            }
            if known != remote.id, Self.isPathBasedTransport(transport) {
                remoteFolders = remoteFolders.mapValues { Self.replacingPathPrefix($0, old: known, new: remote.id) }
                remoteAssets = remoteAssets.mapValues { binding in
                    var updated = binding
                    updated.id = Self.replacingPathPrefix(binding.id, old: known, new: remote.id)
                    return updated
                }
            }
        } else {
            remote = try await transport.findOrCreateFolder(named: name, parentID: parent)
        }
        remoteFolders[key] = remote.id
        changedFolders.remove(folderID)
        return remote.id
    }

    public func downloadOriginal(
        for assetID: UUID,
        using transport: any DriveTransport,
        remoteFileIDOverride: String? = nil
    ) async throws -> URL {
        while let transfer = originalDownloads[assetID], transfer.task.isCancelled {
            _ = await transfer.task.result
            if originalDownloads[assetID]?.id == transfer.id {
                originalDownloads.removeValue(forKey: assetID)
            }
        }
        try Task.checkCancellation()
        let consumer = UUID()
        let transfer: OriginalTransfer
        if var existing = originalDownloads[assetID] {
            existing.consumers.insert(consumer)
            transfer = existing
        } else {
            let progress = OriginalTransferProgress()
            let task = Task {
                try await OriginalDownloadProgress.$reporter.withValue(progress.report) {
                    try await copyOriginal(for: assetID, using: transport, remoteFileIDOverride: remoteFileIDOverride)
                }
            }
            transfer = OriginalTransfer(id: UUID(), task: task, progress: progress, consumers: [consumer])
        }
        transfer.progress.subscribe(consumer, reporter: OriginalDownloadProgress.reporter)
        originalDownloads[assetID] = transfer
        defer { finishOriginalTransfer(assetID, transferID: transfer.id, consumer: consumer, cancel: false) }
        return try await withTaskCancellationHandler {
            let url = try await transfer.task.value
            try Task.checkCancellation()
            return url
        } onCancel: {
            Task { await self.finishOriginalTransfer(assetID, transferID: transfer.id, consumer: consumer, cancel: true) }
        }
    }

    private func finishOriginalTransfer(_ assetID: UUID, transferID: UUID, consumer: UUID, cancel: Bool) {
        guard var transfer = originalDownloads[assetID], transfer.id == transferID else { return }
        transfer.consumers.remove(consumer)
        transfer.progress.unsubscribe(consumer)
        if transfer.consumers.isEmpty {
            if cancel {
                transfer.task.cancel()
            } else {
                originalDownloads.removeValue(forKey: assetID)
                return
            }
        }
        originalDownloads[assetID] = transfer
    }

    private func copyOriginal(
        for assetID: UUID,
        using transport: any DriveTransport,
        remoteFileIDOverride: String? = nil
    ) async throws -> URL {
        guard let asset = try await database.asset(id: assetID),
              let remote = remoteFileIDOverride ?? asset.driveFileID else {
            throw DriveTransportError.fileNotFound(assetID.uuidString)
        }
        let target = media.staging.appending(path: "original-" + assetID.uuidString)
        defer { try? FileManager.default.removeItem(at: target) }
        try await transport.downloadFile(fileID: remote, to: target)
        try Task.checkCancellation()
        let downloadedHash = try await Self.downloadedOriginalHash(target)
        try Task.checkCancellation()
        return try await database.transaction { [media] store in
            guard var current = try store.asset(id: assetID),
                  (remoteFileIDOverride != nil || current.driveFileID == remote) else {
                throw DriveTransportError.fileNotFound(assetID.uuidString)
            }
            if try store.pendingContentAssetIDs(matching: assetID).contains(assetID) {
                if let cached = media.cachedOriginal(for: current) { return cached }
                guard downloadedHash == current.contentHash else {
                    throw Self.missingPendingOriginal
                }
            }
            guard current.contentHash.isEmpty || downloadedHash == current.contentHash else {
                throw DriveTransportError.invalidResponse("原文件内容与素材记录不一致，请同步素材库后重试。")
            }
            let url = try media.installOriginal(target, for: current)
            current.isLocalOriginalCached = true
            try store.put(current)
            try store.touchOriginal(assetID)
            return url
        }
    }

    @concurrent
    private static func downloadedOriginalHash(_ file: URL) async throws -> String {
        try MediaPipeline.digests(file).sha256
    }

    /// Executes a single-request Google Drive `changes.list` check when the transport supports a global
    /// change feed, layout/scope is warm in memory, and all local upload queues & pinned originals are clean.
    /// Returns an empty `SyncReport` on a confirmed zero-change no-op; returns `nil` to fall back to full sync.
    private func tryFastPathNoOp(
        cached: CachedFastPathSession,
        fastPathKey: String,
        transport: any DriveTransport,
        config: DriveSyncConfig,
        options: SyncExecutionOptions,
        opCursorKey: String?,
        start: ContinuousClock.Instant
    ) async throws -> SyncReport? {
        guard var previous: SavedInventory = try await database.state(cached.scope + ".inventory"),
              previous.deferredFileIDs?.isEmpty == true else {
            return nil
        }
        guard (try await database.state(cached.scope + ".boardsSynced", as: Bool.self) ?? false) else {
            return nil
        }
        let cursorSeq: Int64 = if options.deferOpPruning, let opCursorKey {
            (try? await database.state(opCursorKey, as: Int64.self)) ?? 0
        } else {
            0
        }
        let pending = options.deferOpPruning
            ? try await database.pendingOps(afterSeq: cursorSeq, as: SyncOperation.self, limit: 1)
            : try await database.pendingOps(as: SyncOperation.self, limit: 1)
        guard pending.isEmpty else { return nil }

        let pendingConflictOps: [(String, Bool)] = (try? await database.states(
            withPrefix: "pending.conflictOp.",
            as: Bool.self
        )) ?? []
        guard !pendingConflictOps.contains(where: \.1) else { return nil }
        let pendingReplaceTrashes: [(String, PendingReplacedRemoteCleanup)] = (try? await database.states(
            withPrefix: cached.scope + ".pendingReplaceTrash.",
            as: PendingReplacedRemoteCleanup.self
        )) ?? []
        guard pendingReplaceTrashes.isEmpty else { return nil }

        let dirtyBoards: [String: String] = (try? await database.projection("boards")) ?? [:]
        guard dirtyBoards.isEmpty else { return nil }
        if config.syncThumbnails {
            let dirtyThumbs: [String: String] = (try? await database.projection("thumbnails")) ?? [:]
            guard dirtyThumbs.isEmpty else { return nil }
        }
        if config.syncEmbeddings {
            let dirtyEmbeddings: [String: String] = (try? await database.projection("embeddings")) ?? [:]
            guard dirtyEmbeddings.isEmpty else { return nil }
        }
        guard !(try await hasMissingPinnedOriginals()) else { return nil }
        if config.mode.isCloudBacked,
           !(try await unboundCloudLinkedAssetIDs(
               for: transport,
               inventoryFiles: previous.files,
               layoutRoot: cached.layout.root
           ).isEmpty) {
            return nil
        }

        let page: DriveChangePage
        do {
            page = try await transport.listChanges(pageToken: previous.startPageToken)
        } catch DriveTransportError.httpError(statusCode: 410, message: _) {
            cachedFastPathSessions.removeValue(forKey: fastPathKey)
            return nil
        } catch {
            cachedFastPathSessions.removeValue(forKey: fastPathKey)
            throw error
        }

        let layout = cached.layout
        let directories = Set([layout.root, layout.inbox, layout.metadata, layout.ops, layout.boards,
                               layout.thumbnails, layout.embeddings])
        guard page.nextPageToken == nil, let newToken = page.newStartPageToken,
              page.changes.allSatisfy({ change in
                  guard let file = change.file, !file.parents.isEmpty,
                        !directories.contains(change.fileID), previous.files[change.fileID] == nil else {
                      return false
                  }
                  return file.parents.allSatisfy { !directories.contains($0) && previous.files[$0] == nil }
              }) else {
            return nil
        }

        if newToken != previous.startPageToken {
            previous.startPageToken = newToken
            try await database.setState(cached.scope + ".inventory", previous)
        }

        var report = SyncReport()
        let duration = start.duration(to: .now).components
        report.durationSeconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        currentStatus.account = cached.account
        currentStatus.lastSyncedAt = Date()
        currentStatus.lastError = nil
        currentStatus.pendingOpCount = 0
        currentStatus.phase = .idle
        currentStatus.currentDetail = nil
        currentStatus.progressFraction = nil
        try await database.setState("lastSyncStatus", currentStatus)
        broadcastCurrentStatus()
        return report
    }

    private func hasMissingPinnedOriginals() async throws -> Bool {
        for id in try await database.protectedAssetIDs() {
            if let asset = try await database.asset(id: id),
               asset.driveFileID != nil,
               media.cachedOriginal(for: asset) == nil {
                return true
            }
        }
        return false
    }

    private func fetchPinnedOriginals(using transport: any DriveTransport) async throws {
        var missing: [UUID] = []
        for id in try await database.protectedAssetIDs() {
            guard let asset = try await database.asset(id: id), asset.driveFileID != nil,
                  media.cachedOriginal(for: asset) == nil else { continue }
            missing.append(id)
        }
        guard !missing.isEmpty else { return }
        revealProgressIfSilent()
        let limit = Self.concurrencyLimit(for: transport, directDefault: 4)
        let total = missing.count
        var done = 0
        updateProgress(
            phase: .downloading(completed: 0, total: total),
            detail: "下载常驻本地原图 (0/\(total))",
            progress: 0.97,
            forceBroadcast: true
        )
        try await withThrowingTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            while nextIndex < min(limit, missing.count) {
                let id = missing[nextIndex]
                nextIndex += 1
                group.addTask { _ = try await self.downloadOriginal(for: id, using: transport) }
            }
            while try await group.next() != nil {
                done += 1
                updateProgress(
                    phase: .downloading(completed: done, total: total),
                    detail: "下载常驻本地原图 (\(done)/\(total))",
                    progress: 0.97 + 0.02 * (Double(done) / Double(max(1, total)))
                )
                if nextIndex < missing.count {
                    let id = missing[nextIndex]
                    nextIndex += 1
                    group.addTask { _ = try await self.downloadOriginal(for: id, using: transport) }
                }
            }
        }
    }

    private struct Layout: Sendable {
        let root: String
        let inbox: String
        let metadata: String
        let ops: String
        let boards: String
        let embeddings: String
        let thumbnails: String
    }

    private struct Manifest: Codable {
        let version: Int
        let rootFolderID: String?
        let directories: [String: String]?
    }

    private static func resolvedRootPath(for config: DriveSyncConfig) -> String {
        switch config.mode {
        case .webDAV:
            return config.webDAVRemotePath
        case .iCloudDrive:
            let custom = config.iCloudCustomFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !custom.isEmpty {
                let url = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
                return url.lastPathComponent.isEmpty ? "Charkle" : url.lastPathComponent
            }
            let cleaned = config.iCloudFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? "Charkle" : cleaned
        case .localOnly:
            let url = URL(fileURLWithPath: (config.localLibraryPath as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
            return url.lastPathComponent.isEmpty ? "Charkle" : url.lastPathComponent
        case .directAPIWithGDirect, .gdirectMount:
            return config.rootFolderName
        }
    }

    private func makeLayout(
        using transport: any DriveTransport,
        rootPath: String,
        sharedRootID: String? = nil
    ) async throws -> (layout: Layout, manifestFile: RemoteDriveFile?) {
        let root: RemoteDriveFile
        if let sharedRootID, !sharedRootID.isEmpty {
            root = try await transport.resolveFolder(id: sharedRootID)
        } else {
            let segments = rootPath
                .split(separator: "/")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
            let finalSegments = segments.isEmpty ? ["Charkle"] : segments
            var currentParentID = DriveFiles.rootID
            var rootFile: RemoteDriveFile?
            for segment in finalSegments {
                try DriveFiles.validateName(segment)
                let created = try await transport.findOrCreateFolder(named: segment, parentID: currentParentID)
                currentParentID = created.id
                rootFile = created
            }
            guard let resolvedRoot = rootFile else {
                throw DriveTransportError.notConfigured("请指定有效的素材库保存路径。")
            }
            root = resolvedRoot
        }

        // Single directory listing for root resolves both `Inbox` and `.charkle` without 2 separate queries
        let rootChildren = try await transport.listFiles(inFolderID: root.id)
        let existingInbox = Self.oldestSubfolder(named: "Inbox", in: rootChildren)
        let existingMeta = Self.oldestSubfolder(named: ".charkle", in: rootChildren)

        async let inboxFolder: RemoteDriveFile = {
            if let existingInbox { return existingInbox }
            return try await transport.findOrCreateFolder(named: "Inbox", parentID: root.id)
        }()
        let metadata: RemoteDriveFile = if let existingMeta {
            existingMeta
        } else {
            try await transport.findOrCreateFolder(named: ".charkle", parentID: root.id)
        }

        // Single directory listing for `.charkle` resolves all 4 system subfolders AND `manifest.json`
        let metaChildren = try await transport.listFiles(inFolderID: metadata.id)
        let existingOps = Self.oldestSubfolder(named: "ops", in: metaChildren)
        let existingBoards = Self.oldestSubfolder(named: "boards", in: metaChildren)
        let existingEmbeddings = Self.oldestSubfolder(named: "embeddings", in: metaChildren)
        let existingThumbnails = Self.oldestSubfolder(named: "thumbnails", in: metaChildren)
        let manifestFile = metaChildren.first(where: { !$0.isFolder && $0.name == "manifest.json" })

        async let ops: RemoteDriveFile = {
            if let existingOps { return existingOps }
            return try await transport.findOrCreateFolder(named: "ops", parentID: metadata.id)
        }()
        async let boards: RemoteDriveFile = {
            if let existingBoards { return existingBoards }
            return try await transport.findOrCreateFolder(named: "boards", parentID: metadata.id)
        }()
        async let embeddings: RemoteDriveFile = {
            if let existingEmbeddings { return existingEmbeddings }
            return try await transport.findOrCreateFolder(named: "embeddings", parentID: metadata.id)
        }()
        async let thumbnails: RemoteDriveFile = {
            if let existingThumbnails { return existingThumbnails }
            return try await transport.findOrCreateFolder(named: "thumbnails", parentID: metadata.id)
        }()
        let layout = try await Layout(
            root: root.id,
            inbox: inboxFolder.id,
            metadata: metadata.id,
            ops: ops.id,
            boards: boards.id,
            embeddings: embeddings.id,
            thumbnails: thumbnails.id
        )
        return (layout, manifestFile)
    }

    private static func oldestSubfolder(named name: String, in files: [RemoteDriveFile]) -> RemoteDriveFile? {
        files
            .filter { $0.isFolder && $0.name == name }
            .min { ($0.modifiedTime ?? .distantPast, $0.id) < ($1.modifiedTime ?? .distantPast, $1.id) }
    }

    private func updateManifest(
        _ layout: Layout,
        existingManifest: RemoteDriveFile?,
        scope: String,
        transport: any DriveTransport
    ) async throws {
        if let known = existingManifest {
            let stamp = known.id + ":" + (known.md5Checksum ?? String(known.modifiedTime?.timeIntervalSince1970 ?? 0))
            if try await database.state(scope + ".manifestVerified", as: String.self) == stamp {
                return
            }
            let data = try await transport.downloadData(fileID: known.id)
            let manifest = try JSONDecoder().decode(Manifest.self, from: data)
            guard manifest.version == 1 else {
                throw DriveTransportError.invalidResponse("Unsupported Charkle sync protocol \(manifest.version).")
            }
            try await database.setState(scope + ".manifestVerified", stamp)
            return
        }
        let mounted = transport is MountedVolumeTransport
        let manifest = Manifest(version: 1, rootFolderID: mounted ? nil : layout.root, directories: mounted ? nil : [
            "Inbox": layout.inbox, "ops": layout.ops, "boards": layout.boards,
            "embeddings": layout.embeddings, "thumbnails": layout.thumbnails
        ])
        let data = try encoded(manifest)
        let uploaded = try await write(data, name: "manifest.json", mime: "application/json", parent: layout.metadata,
                                       existing: nil, transport: transport)
        let stamp = uploaded.id + ":" + (uploaded.md5Checksum ?? String(uploaded.modifiedTime?.timeIntervalSince1970 ?? 0))
        try await database.setState(scope + ".manifestVerified", stamp)
    }

    private struct LogLine: Codable, Sendable {
        let seq: Int64
        let operation: SyncOperation
    }

    private struct LogFile: Sendable {
        let file: RemoteDriveFile
        let device: String
        let end: Int64

        init?(_ file: RemoteDriveFile) {
            guard !file.isFolder, file.name.hasPrefix("ops-"), file.name.hasSuffix(".jsonl") else { return nil }
            let parts = file.name.dropFirst(4).dropLast(6).split(separator: "-")
            guard parts.count == 2, let sequence = Int64(parts[1]), sequence > 0,
                  parts[0].count == 32, parts[0].allSatisfy(\.isHexDigit) else { return nil }
            self.file = file
            device = String(parts[0])
            end = sequence
        }
    }

    private func pullOps(_ layout: Layout, from transport: any DriveTransport, scope: String,
                         syncEmbeddings: Bool) async throws -> (count: Int, boards: Set<UUID>) {
        let device = try await database.deviceID()
        let rawFiles = try await transport.listFiles(inFolderID: layout.ops).compactMap(LogFile.init)
            .filter { $0.device != device }
        var cursors: [String: Int64] = try await database.state(scope + ".deviceCursors") ?? [:]

        // Keep each device's shards strictly ascending by `end`, while interleaving across devices
        // in chronological `modifiedTime` order so multi-device create/delete logs replay causally.
        let groupedByDevice = Dictionary(grouping: rawFiles.filter { $0.end > (cursors[$0.device] ?? 0) }, by: \.device)
        let queues: [[LogFile]] = groupedByDevice.keys.sorted().map { dev in
            groupedByDevice[dev, default: []].sorted { ($0.end, $0.file.id) < ($1.end, $1.file.id) }
        }
        var queueOffsets = Array(repeating: 0, count: queues.count)
        var pendingEntries: [LogFile] = []
        pendingEntries.reserveCapacity(rawFiles.count)
        while true {
            var bestQueue: Int?
            var bestKey: (Date, String, Int64, String)?
            for i in queues.indices {
                let offset = queueOffsets[i]
                guard offset < queues[i].count else { continue }
                let candidate = queues[i][offset]
                let key = (candidate.file.modifiedTime ?? .distantPast, candidate.device, candidate.end, candidate.file.id)
                if let currentBest = bestKey {
                    if key < currentBest {
                        bestKey = key
                        bestQueue = i
                    }
                } else {
                    bestKey = key
                    bestQueue = i
                }
            }
            guard let chosen = bestQueue else { break }
            pendingEntries.append(queues[chosen][queueOffsets[chosen]])
            queueOffsets[chosen] += 1
        }

        var downloaded = 0
        var boards = Set<UUID>()

        if !pendingEntries.isEmpty {
            revealProgressIfSilent()
            let concurrency = Self.concurrencyLimit(for: transport, directDefault: 10)
            let totalShards = pendingEntries.count
            updateProgress(
                phase: .downloading(completed: 0, total: totalShards),
                detail: "正在拉取增量元数据…",
                progress: 0.16,
                forceBroadcast: true
            )
            var completedShards = 0
            // Download unseen op shards in bounded parallel chunks, then sort operations by global
            // HLC `(stamp.time, stamp.device, seq)` and commit each chunk + cursor update atomically.
            let chunkSize = 40
            for chunkStart in stride(from: 0, to: totalShards, by: chunkSize) {
                try Task.checkCancellation()
                let chunkEnd = min(totalShards, chunkStart + chunkSize)
                let indexedSlice = (chunkStart..<chunkEnd).map { (index: $0, entry: pendingEntries[$0]) }

                struct DownloadedShard: Sendable {
                    let index: Int
                    let entry: LogFile
                    let lines: [LogLine]
                }

                let downloadedChunk = try await Self.runBounded(items: indexedSlice, maxConcurrent: concurrency) { item -> DownloadedShard in
                    try Task.checkCancellation()
                    let data = try await transport.downloadData(fileID: item.entry.file.id)
                    let decoder = JSONDecoder()
                    let lines = try data.split(separator: 0x0A).map { try decoder.decode(LogLine.self, from: Data($0)) }
                    guard !lines.isEmpty,
                          lines.last?.seq == item.entry.end,
                          lines.allSatisfy({ $0.operation.stamp.device == item.entry.device }),
                          zip(lines, lines.dropFirst()).allSatisfy({ $0.seq < $1.seq }) else {
                        throw DriveTransportError.invalidResponse("Malformed sync operation shard \(item.entry.file.name).")
                    }
                    return DownloadedShard(index: item.index, entry: item.entry, lines: lines)
                }.sorted { $0.index < $1.index }

                var pendingBatch: [(device: String, line: LogLine)] = []
                pendingBatch.reserveCapacity(512)
                var chunkBoards = Set<UUID>()

                for shard in downloadedChunk {
                    let previous = cursors[shard.entry.device] ?? 0
                    let unseen = shard.lines.filter { $0.seq > previous }
                    cursors[shard.entry.device] = max(previous, shard.entry.end)
                    for line in unseen {
                        pendingBatch.append((device: shard.entry.device, line: line))
                        switch line.operation.change {
                        case .board(let delta):
                            boards.insert(delta.id)
                            chunkBoards.insert(delta.id)
                        case .deleteBoard(let id):
                            boards.insert(id)
                            chunkBoards.insert(id)
                        default: break
                        }
                    }
                    downloaded += unseen.count
                    completedShards += 1
                }

                // Apply cross-device ops in global causal HLC order inside ONE atomic transaction
                // together with the chunk's updated cursors so a crash never skips unapplied ops.
                pendingBatch.sort { lhs, rhs in
                    let lStamp = lhs.line.operation.stamp
                    let rStamp = rhs.line.operation.stamp
                    if lStamp != rStamp { return lStamp < rStamp }
                    return (lhs.device, lhs.line.seq) < (rhs.device, rhs.line.seq)
                }

                if pendingBatch.isEmpty {
                    let updatedCursors = cursors
                    try await database.setState(scope + ".deviceCursors", updatedCursors)
                } else {
                    let batch = pendingBatch
                    let updatedCursors = cursors
                    let updatedAssetIDs = Set(batch.compactMap { Self.contentAssetID(for: $0.line.operation) })
                    try await database.transaction { store in
                        var beforeContentHashes: [UUID: String] = [:]
                        beforeContentHashes.reserveCapacity(updatedAssetIDs.count)
                        for id in updatedAssetIDs {
                            if let before = try store.asset(id: id) {
                                beforeContentHashes[id] = before.contentHash
                            }
                        }
                        let protectedIDs = updatedAssetIDs.isEmpty
                            ? [] : try store.pendingContentAssetIDs().intersection(updatedAssetIDs)
                        let localContent = try protectedIDs.compactMap { try store.asset(id: $0) }
                        for item in batch {
                            if case .vector = item.line.operation.change, !syncEmbeddings {
                                try store.setState("disabled.vector.\(item.device).\(item.line.seq)", item.line.operation)
                            } else {
                                try store.apply(item.line.operation)
                            }
                        }
                        // A newer remote HLC must not publish stale technical metadata for a queued local file.
                        // Apply the other device's user fields normally and re-stamp the local content fields.
                        for local in localContent {
                            guard var current = try store.asset(id: local.id), current.contentHash != local.contentHash else { continue }
                            current.contentHash = local.contentHash
                            current.fileSizeBytes = local.fileSizeBytes
                            current.mimeType = local.mimeType
                            current.mediaKind = local.mediaKind
                            current.pixelWidth = local.pixelWidth
                            current.pixelHeight = local.pixelHeight
                            current.durationSeconds = local.durationSeconds
                            current.waveformPeaks = local.waveformPeaks
                            current.dominantColors = local.dominantColors
                            if let technical = local.richMetadata {
                                current.richMetadata = Self.mergeRefreshedRichMetadata(incoming: technical, into: current.richMetadata)
                            }
                            _ = try store.saveAssetLocally(current)
                        }
                        for id in updatedAssetIDs where !protectedIDs.contains(id) {
                            guard let beforeHash = beforeContentHashes[id],
                                  let after = try store.asset(id: id),
                                  !after.isTrashed,
                                  !after.contentHash.isEmpty,
                                  after.contentHash != beforeHash else { continue }
                            try store.setState("stale.media." + id.uuidString, after.contentHash)
                        }
                        try store.setState(scope + ".deviceCursors", updatedCursors)
                    }
                }
                let ratio = 0.12 + 0.10 * (Double(completedShards) / Double(max(1, totalShards)))
                updateProgress(
                    phase: .downloading(completed: completedShards, total: totalShards),
                    detail: "拉取素材元数据 (\(completedShards)/\(totalShards))",
                    progress: ratio
                )
                if totalShards > chunkSize && chunkEnd < totalShards {
                    notifyProgressiveMetadata(hasBoards: !chunkBoards.isEmpty)
                }
            }
        }
        if syncEmbeddings {
            try await database.transaction { store in
                for (key, operation) in try store.states(withPrefix: "disabled.vector.", as: SyncOperation.self) {
                    try store.apply(operation)
                    try store.setState(key, Optional<SyncOperation>.none)
                }
            }
        }
        return (downloaded, boards)
    }

    private nonisolated static func contentAssetID(for operation: SyncOperation) -> UUID? {
        guard case .asset(let delta) = operation.change, delta.touchesContent else { return nil }
        return delta.id
    }

    private func pushOps(
        _ operations: [(Int64, SyncOperation)],
        to transport: any DriveTransport,
        layout: Layout,
        syncEmbeddings: Bool,
        deferOpPruning: Bool = false,
        cursorKey: String? = nil
    ) async throws -> Int {
        guard !operations.isEmpty else { return 0 }
        let device = try await database.deviceID()
        let known = keyedByName(try await transport.listFiles(inFolderID: layout.ops))
        var uploaded = 0
        for start in stride(from: 0, to: operations.count, by: 200) {
            let rows = operations[start..<min(operations.count, start + 200)]
            guard let end = rows.last?.0 else { continue }
            var bytes = Data()
            for (seq, op) in rows {
                if case .vector = op.change, !syncEmbeddings { continue }
                bytes.append(try encoded(LogLine(seq: seq, operation: op)))
                bytes.append(0x0A)
            }
            let lastIncluded = rows.last { row in
                if case .vector = row.1.change { return syncEmbeddings }
                return true
            }?.0
            if let lastIncluded {
                let name = "ops-\(device)-\(lastIncluded).jsonl"
                if let file = known[name] {
                    let remote = try await transport.downloadData(fileID: file.id)
                    guard remote == bytes else { throw DriveTransportError.invalidResponse("Conflicting operation shard \(name).") }
                } else {
                    do {
                        _ = try await transport.uploadData(bytes, name: name, mimeType: "application/x-ndjson",
                                                           parentID: layout.ops, existingFileID: nil)
                    } catch DriveTransportError.fileAlreadyExists {
                        if let existing = try await transport.listFiles(inFolderID: layout.ops).first(where: { $0.name == name }) {
                            let remote = try await transport.downloadData(fileID: existing.id)
                            guard remote == bytes else {
                                throw DriveTransportError.invalidResponse("Conflicting operation shard \(name).")
                            }
                        } else {
                            throw DriveTransportError.fileAlreadyExists(name)
                        }
                    }
                }
                uploaded += bytes.split(separator: 0x0A).count
            }
            if deferOpPruning, let cursorKey {
                try await database.setState(cursorKey, end)
            } else {
                try await database.acknowledgeOps(through: end)
            }
            let doneOps = min(operations.count, start + 200)
            let opRatio = 0.82 + 0.05 * (Double(doneOps) / Double(max(1, operations.count)))
            updateProgress(
                phase: .uploading(completed: doneOps, total: operations.count),
                detail: "同步变更日志 (\(doneOps)/\(operations.count))",
                progress: opRatio
            )
        }
        return uploaded
    }

    /// Publishes a deterministic bootstrap metadata snapshot (`ops-<bootstrapDevice>-<seq>.jsonl`)
    /// when a secondary backend target scope is initialized for the first time, ensuring an empty
    /// library restoring from that replica recovers exact UUIDs, folders, tags, notes, clips, and boards
    /// even if primary sync had already pruned local `sync_ops`.
    private func publishSecondaryBootstrapSnapshot(
        to transport: any DriveTransport,
        layout: Layout,
        scope: String,
        folders: [FolderRecord]
    ) async throws -> Int {
        let localDevice = try await database.deviceID()
        let bootstrapDevice = DriveFiles.stableUUID("bootstrap:\(localDevice):\(scope)")
            .uuidString
            .replacingOccurrences(of: "-", with: "")
            .lowercased()

        let allAssets = try await database.fetchAssets(matching: FilterCriteria(includeTrashed: true))
        let allBoards = try await database.fetchBoards()

        var ops: [SyncOperation] = []
        ops.reserveCapacity(folders.count + allAssets.count + allBoards.count)

        for folder in folders.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            let hlc = max(Int64(1), Int64(max(1.0, folder.createdAt.timeIntervalSince1970) * 1_000) * 1_024)
            ops.append(SyncOperation(
                stamp: SyncStamp(time: hlc, device: bootstrapDevice),
                change: .folder(folder),
                projectLocation: false
            ))
        }

        for asset in allAssets.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            var copy = asset
            copy.driveFileID = nil
            let delta = try AssetChanges(copy, diff: nil)
            guard !delta.isEmpty else { continue }
            let fallbackHLC = Int64(max(1.0, asset.updatedAt.timeIntervalSince1970) * 1_000) * 1_024
            let hlc = max(Int64(1), asset.updatedHLC > 0 ? asset.updatedHLC : fallbackHLC)
            ops.append(SyncOperation(
                stamp: SyncStamp(time: hlc, device: bootstrapDevice),
                change: .asset(delta),
                projectLocation: false
            ))
        }

        for board in allBoards.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            let delta = try BoardChanges(board, diff: nil)
            guard !delta.isEmpty else { continue }
            let hlc = max(Int64(1), Int64(max(1.0, board.updatedAt.timeIntervalSince1970) * 1_000) * 1_024)
            ops.append(SyncOperation(
                stamp: SyncStamp(time: hlc, device: bootstrapDevice),
                change: .board(delta),
                projectLocation: false
            ))
        }

        guard !ops.isEmpty else { return 0 }

        let known = keyedByName(try await transport.listFiles(inFolderID: layout.ops))
        let existingBootstrapMaxSeq: Int64 = known.values
            .compactMap(LogFile.init)
            .filter { $0.device == bootstrapDevice }
            .map(\.end)
            .max() ?? 0
        var nextSeq = existingBootstrapMaxSeq + 1
        var uploaded = 0
        for start in stride(from: 0, to: ops.count, by: 200) {
            let slice = ops[start..<min(ops.count, start + 200)]
            var bytes = Data()
            var endSeq: Int64 = nextSeq - 1
            for op in slice {
                endSeq = nextSeq
                bytes.append(try encoded(LogLine(seq: nextSeq, operation: op)))
                bytes.append(0x0A)
                nextSeq += 1
            }
            guard !bytes.isEmpty else { continue }
            let name = "ops-\(bootstrapDevice)-\(endSeq).jsonl"
            if let file = known[name] {
                let remote = try await transport.downloadData(fileID: file.id)
                if remote != bytes {
                    _ = try await transport.uploadData(
                        bytes,
                        name: name,
                        mimeType: "application/x-ndjson",
                        parentID: layout.ops,
                        existingFileID: file.id
                    )
                }
            } else {
                _ = try await transport.uploadData(
                    bytes,
                    name: name,
                    mimeType: "application/x-ndjson",
                    parentID: layout.ops,
                    existingFileID: nil
                )
            }
            uploaded += slice.count
        }

        var cursors: [String: Int64] = try await database.state(scope + ".deviceCursors") ?? [:]
        cursors[bootstrapDevice] = max(cursors[bootstrapDevice] ?? 0, nextSeq - 1)
        try await database.setState(scope + ".deviceCursors", cursors)
        return uploaded
    }

    private func writeBoards(
        _ layout: Layout,
        transport: any DriveTransport,
        scope: String,
        changedBoards: Set<UUID>,
        deferProjectionClearing: Bool = false
    ) async throws {
        let dirty: [String: String] = try await database.projection("boards")
        let initialized = try await database.state(scope + ".boardsSynced", as: Bool.self) ?? false
        guard !dirty.isEmpty || !changedBoards.isEmpty || !initialized else { return }
        if !dirty.isEmpty || !changedBoards.isEmpty {
            revealProgressIfSilent()
        }

        let files = keyedByName(try await transport.listFiles(inFolderID: layout.boards))
        let documents = try await database.fetchBoards()
        // Check the full file checksum so another device's last write cannot leave a stale board projection.
        let concurrency = Self.concurrencyLimit(for: transport, directDefault: 4)
        var writeJobs: [(id: String, name: String, data: Data, existing: RemoteDriveFile?, mark: String?)] = []
        writeJobs.reserveCapacity(documents.count)
        for document in documents {
            let id = document.id.uuidString
            let name = id.lowercased() + ".json"
            let data = try encoded(document)
            writeJobs.append((id: id, name: name, data: data, existing: files[name], mark: dirty[id]))
        }

        let clearedMarks = try await Self.runBounded(items: writeJobs, maxConcurrent: concurrency) { job -> (String, String)? in
            _ = try await Self.writeBlob(
                job.data,
                name: job.name,
                mime: "application/json",
                parent: layout.boards,
                existing: job.existing,
                transport: transport,
                allowOverwriteExisting: true
            )
            return job.mark.map { (job.id, $0) }
        }
        let active = Set(documents.map { $0.id.uuidString })
        var deletions: [(id: String, version: String, remoteID: String?)] = []
        for (id, version) in dirty where !active.contains(id) {
            deletions.append((id: id, version: version, remoteID: files[id.lowercased() + ".json"]?.id))
        }
        if !deletions.isEmpty {
            _ = try await Self.runBounded(items: deletions, maxConcurrent: concurrency) { item in
                if let remoteID = item.remoteID {
                    try await Self.trashIfPresentStatic(remoteID, transport: transport)
                }
            }
        }
        let deletionsToClear = deletions
        try await database.transaction { store in
            if !deferProjectionClearing {
                for pair in clearedMarks.compactMap({ $0 }) {
                    try store.clearProjection("boards", id: pair.0, ifVersion: pair.1)
                }
                for item in deletionsToClear {
                    try store.clearProjection("boards", id: item.id, ifVersion: item.version)
                }
            }
            try store.setState(scope + ".boardsSynced", true)
        }
    }

    private struct EmbeddingBlob: Codable {
        let feature: Data?
        let semantic: Data?
        let precision: EmbeddingPrecision
        let model: String?
    }

    private func writeEmbeddings(
        _ layout: Layout,
        transport: any DriveTransport,
        deferProjectionClearing: Bool = false
    ) async throws {
        let dirty: [String: String] = try await database.projection("embeddings")
        guard !dirty.isEmpty else { return }
        revealProgressIfSilent()
        let files = keyedByName(try await transport.listFiles(inFolderID: layout.embeddings))
        let grouped = Dictionary(grouping: dirty.keys) { String($0.lowercased().prefix(2)) }
        let concurrency = Self.concurrencyLimit(for: transport, directDefault: 6)

        struct ShardJob: Sendable {
            let name: String
            let existing: RemoteDriveFile?
            let touched: [(id: String, version: String)]
            let removedIDs: [String]
            let entries: [String: EmbeddingBlob]
        }

        var jobs: [ShardJob] = []
        jobs.reserveCapacity(grouped.count)
        for (prefix, touchedKeys) in grouped.sorted(by: { $0.key < $1.key }) {
            let name = "shard-\(prefix).bin"
            let shardRows = try await database.rawVectors(forHexPrefix: prefix)
            var entries: [String: EmbeddingBlob] = [:]
            entries.reserveCapacity(shardRows.count)
            var presentIDs = Set<UUID>()
            presentIDs.reserveCapacity(shardRows.count)
            for row in shardRows {
                presentIDs.insert(row.id)
                entries[row.id.uuidString] = EmbeddingBlob(
                    feature: row.featurePrint,
                    semantic: row.embeddingBlob,
                    precision: row.precision,
                    model: row.embeddingModel
                )
            }
            let removed = touchedKeys.filter { UUID(uuidString: $0).map { !presentIDs.contains($0) } == true }
            let touchedPairs = touchedKeys.compactMap { id -> (String, String)? in
                dirty[id].map { (id, $0) }
            }
            jobs.append(ShardJob(
                name: name,
                existing: files[name],
                touched: touchedPairs,
                removedIDs: removed,
                entries: entries
            ))
        }

        let total = jobs.count
        var completed = 0
        var clearedBatch: [(String, String)] = []
        updateProgress(
            phase: .merging,
            detail: "同步智能搜索索引 (0/\(total))",
            progress: 0.94,
            forceBroadcast: true
        )
        try await withThrowingTaskGroup(of: [(String, String)].self) { group in
            var nextIndex = 0
            let enqueue: (inout ThrowingTaskGroup<[(String, String)], Error>) -> Void = { grp in
                guard nextIndex < total else { return }
                let job = jobs[nextIndex]
                nextIndex += 1
                grp.addTask {
                    var shard: [String: EmbeddingBlob] = [:]
                    if let existing = job.existing {
                        let data = try await transport.downloadData(fileID: existing.id)
                        if !data.isEmpty,
                           let decoded = try? PropertyListDecoder().decode([String: EmbeddingBlob].self, from: data) {
                            shard = decoded
                        }
                    }
                    for (key, value) in job.entries {
                        shard[key] = value
                    }
                    for id in job.removedIDs {
                        shard.removeValue(forKey: id)
                    }
                    let encoder = PropertyListEncoder()
                    encoder.outputFormat = .binary
                    _ = try await Self.writeBlob(
                        encoder.encode(shard),
                        name: job.name,
                        mime: "application/octet-stream",
                        parent: layout.embeddings,
                        existing: job.existing,
                        transport: transport,
                        allowOverwriteExisting: true
                    )
                    return job.touched
                }
            }
            for _ in 0..<min(concurrency, total) { enqueue(&group) }
            while let touched = try await group.next() {
                enqueue(&group)
                if !deferProjectionClearing {
                    clearedBatch.append(contentsOf: touched)
                }
                completed += 1
                if !deferProjectionClearing && clearedBatch.count >= 25 {
                    let flush = clearedBatch
                    clearedBatch.removeAll(keepingCapacity: true)
                    try await database.transaction { store in
                        for (id, version) in flush {
                            try store.clearProjection("embeddings", id: id, ifVersion: version)
                        }
                    }
                }
                updateProgress(
                    phase: .merging,
                    detail: "同步智能搜索索引 (\(completed)/\(total))",
                    progress: 0.94 + 0.03 * (Double(completed) / Double(max(1, total)))
                )
            }
        }
        if !deferProjectionClearing && !clearedBatch.isEmpty {
            let flush = clearedBatch
            try await database.transaction { store in
                for (id, version) in flush {
                    try store.clearProjection("embeddings", id: id, ifVersion: version)
                }
            }
        }
    }

    private func syncThumbnails(
        _ layout: Layout,
        transport: any DriveTransport,
        scope: String,
        prefetchedRemoteFiles: [String: RemoteDriveFile]? = nil,
        knownStamps: [String: String]? = nil,
        deferProjectionClearing: Bool = false,
        uploadAllMissing: Bool = false
    ) async throws {
        let files: [String: RemoteDriveFile]
        if let prefetchedRemoteFiles {
            files = prefetchedRemoteFiles
        } else {
            files = keyedByName(try await transport.listFiles(inFolderID: layout.thumbnails))
        }
        let dirty: [String: String] = try await database.projection("thumbnails")
        let concurrency = Self.concurrencyLimit(for: transport, directDefault: 8)

        let existingAssetIDs = try await database.existingAssetIDs()

        // 1. Upload or delete dirty local thumbnails in bounded parallel (with live progress)
        struct ThumbUploadJob: Sendable {
            let id: String
            let version: String
            let name: String
            let assetExists: Bool
            let localURL: URL?
            let existing: RemoteDriveFile?
        }
        var uploadJobs: [ThumbUploadJob] = []
        uploadJobs.reserveCapacity(dirty.count + (uploadAllMissing ? existingAssetIDs.count : 0))
        var enqueuedIDs = Set<String>()
        for (id, version) in dirty {
            guard let uuid = UUID(uuidString: id) else { continue }
            let name = id.lowercased() + ".jpg"
            let assetExists = existingAssetIDs.contains(uuid)
            let localURL = assetExists ? media.thumbnailURL(for: uuid, tier: .grid520) : nil
            enqueuedIDs.insert(id)
            uploadJobs.append(ThumbUploadJob(
                id: id,
                version: version,
                name: name,
                assetExists: assetExists,
                localURL: localURL,
                existing: files[name]
            ))
        }
        if uploadAllMissing {
            for uuid in existingAssetIDs {
                let id = uuid.uuidString
                guard !enqueuedIDs.contains(id) else { continue }
                let name = id.lowercased() + ".jpg"
                guard files[name] == nil, let localURL = media.thumbnailURL(for: uuid, tier: .grid520) else { continue }
                uploadJobs.append(ThumbUploadJob(
                    id: id,
                    version: "",
                    name: name,
                    assetExists: true,
                    localURL: localURL,
                    existing: nil
                ))
            }
        }
        if !uploadJobs.isEmpty {
            revealProgressIfSilent()
            let totalUploads = uploadJobs.count
            var completedUploads = 0
            var clearedBatch: [(String, String)] = []
            clearedBatch.reserveCapacity(32)
            updateProgress(
                phase: .uploading(completed: 0, total: totalUploads),
                detail: "同步缩略图 (0/\(totalUploads))",
                progress: 0.88,
                forceBroadcast: true
            )
            try await withThrowingTaskGroup(of: (String, String).self) { group in
                var nextIndex = 0
                let enqueue: (inout ThrowingTaskGroup<(String, String), Error>) -> Void = { grp in
                    guard nextIndex < totalUploads else { return }
                    let job = uploadJobs[nextIndex]
                    nextIndex += 1
                    grp.addTask {
                        if let localURL = job.localURL {
                            let data = try Data(contentsOf: localURL)
                            _ = try await Self.writeBlob(
                                data,
                                name: job.name,
                                mime: "image/jpeg",
                                parent: layout.thumbnails,
                                existing: job.existing,
                                transport: transport,
                                allowOverwriteExisting: true
                            )
                        } else if !job.assetExists, let existing = job.existing {
                            try await Self.trashIfPresentStatic(existing.id, transport: transport)
                        }
                        return (job.id, job.version)
                    }
                }
                for _ in 0..<min(concurrency, totalUploads) { enqueue(&group) }
                while let done = try await group.next() {
                    enqueue(&group)
                    if !deferProjectionClearing && !done.1.isEmpty {
                        clearedBatch.append(done)
                    }
                    completedUploads += 1
                    if !deferProjectionClearing && clearedBatch.count >= 25 {
                        let flush = clearedBatch
                        clearedBatch.removeAll(keepingCapacity: true)
                        try await database.transaction { store in
                            for (id, version) in flush {
                                try store.clearProjection("thumbnails", id: id, ifVersion: version)
                            }
                        }
                    }
                    let ratio = 0.88 + 0.03 * (Double(completedUploads) / Double(max(1, totalUploads)))
                    updateProgress(
                        phase: .uploading(completed: completedUploads, total: totalUploads),
                        detail: "上传缩略图 (\(completedUploads)/\(totalUploads))",
                        progress: ratio
                    )
                }
            }
            if !deferProjectionClearing && !clearedBatch.isEmpty {
                let flush = clearedBatch
                try await database.transaction { store in
                    for (id, version) in flush {
                        try store.clearProjection("thumbnails", id: id, ifVersion: version)
                    }
                }
            }
        }

        // 2. Download any remaining missing or updated remote thumbnails (stragglers discovered after Stage 2)
        _ = try await downloadMissingRemoteThumbnails(
            files: files,
            dirty: dirty,
            scope: scope,
            transport: transport,
            progressStart: 0.91,
            progressSpan: 0.03,
            initialStamps: knownStamps
        )
    }

    /// Downloads missing or updated `.grid520` remote thumbnails in newest-first (`created_at DESC`)
    /// priority order with high HTTP/2 concurrency and progressive UI painting notifications so a fresh
    /// install displays crisp top-of-gallery thumbnails within seconds.
    @discardableResult
    private func downloadMissingRemoteThumbnails(
        files: [String: RemoteDriveFile],
        dirty: [String: String]?,
        scope: String,
        transport: any DriveTransport,
        progressStart: Double,
        progressSpan: Double,
        initialStamps: [String: String]? = nil
    ) async throws -> [String: String] {
        let dirtyMap: [String: String]
        if let dirty {
            dirtyMap = dirty
        } else {
            dirtyMap = try await database.projection("thumbnails")
        }
        let createdAtByID = try await database.assetCreatedAtByID()
        var stamps: [String: String]
        if let initialStamps {
            stamps = initialStamps
        } else {
            stamps = try await database.state(scope + ".thumbnails") ?? [:]
        }
        var stampsDirty = false

        struct ThumbDownloadJob: Sendable {
            let id: UUID
            let key: String
            let stamp: String
            let remoteID: String
            let destination: URL
            let previewPath: URL
            let createdAt: Double
        }

        var downloadJobs: [ThumbDownloadJob] = []
        downloadJobs.reserveCapacity(min(files.count, createdAtByID.count))
        for (name, file) in files where name.hasSuffix(".jpg") && !file.isFolder {
            guard let id = UUID(uuidString: String(name.dropLast(4))) else { continue }
            guard let createdAt = createdAtByID[id] else { continue }
            let key = id.uuidString
            guard dirtyMap[key] == nil else { continue }
            let stamp = file.md5Checksum ?? (file.id + String(file.modifiedTime?.timeIntervalSince1970 ?? 0))
            if let existingLocal = media.thumbnailURL(for: id, tier: .grid520) {
                if stamps[key] == stamp { continue }
                if let remoteMD5 = file.md5Checksum,
                   let localData = try? Data(contentsOf: existingLocal),
                   MediaPipeline.hex(Insecure.MD5.hash(data: localData)) == remoteMD5 {
                    stamps[key] = stamp
                    stampsDirty = true
                    continue
                }
            }
            downloadJobs.append(ThumbDownloadJob(
                id: id,
                key: key,
                stamp: stamp,
                remoteID: file.id,
                destination: media.thumbnailPath(id),
                previewPath: media.thumbnailPath(id, tier: .preview1400),
                createdAt: createdAt
            ))
        }

        // Prioritize newest / first-screen assets first so the top viewport becomes visually complete immediately.
        downloadJobs.sort {
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.key < $1.key
        }

        if !downloadJobs.isEmpty {
            revealProgressIfSilent()
            let concurrency = Self.concurrencyLimit(for: transport, directDefault: 12)
            let totalDownloads = downloadJobs.count
            var completedDownloads = 0
            var unsavedCount = 0
            var pendingNotifyIDs: [UUID] = []
            pendingNotifyIDs.reserveCapacity(32)
            var didInitialPaintFlush = false
            var lastNotifyAt = ContinuousClock.now

            updateProgress(
                phase: .downloading(completed: 0, total: totalDownloads),
                detail: "优先拉取缩略图 (0/\(totalDownloads))",
                progress: progressStart,
                forceBroadcast: true
            )
            try await withThrowingTaskGroup(of: (UUID, String, String).self) { group in
                var nextIndex = 0
                let enqueue: (inout ThrowingTaskGroup<(UUID, String, String), Error>) -> Void = { grp in
                    guard nextIndex < totalDownloads else { return }
                    let job = downloadJobs[nextIndex]
                    nextIndex += 1
                    grp.addTask {
                        let data = try await transport.downloadData(fileID: job.remoteID)
                        try data.write(to: job.destination, options: .atomic)
                        // Invalidate any stale higher-resolution preview so cover replacements show immediately in Quick Look.
                        try? FileManager.default.removeItem(at: job.previewPath)
                        return (job.id, job.key, job.stamp)
                    }
                }
                for _ in 0..<min(concurrency, totalDownloads) { enqueue(&group) }
                while let (assetID, key, stamp) = try await group.next() {
                    enqueue(&group)
                    stamps[key] = stamp
                    stampsDirty = true
                    completedDownloads += 1
                    unsavedCount += 1
                    pendingNotifyIDs.append(assetID)

                    let now = ContinuousClock.now
                    let flushThreshold = didInitialPaintFlush ? 32 : 12
                    let elapsedEnough = lastNotifyAt.duration(to: now) >= .milliseconds(500)
                    if pendingNotifyIDs.count >= flushThreshold || (elapsedEnough && !pendingNotifyIDs.isEmpty) {
                        let batch = pendingNotifyIDs
                        pendingNotifyIDs.removeAll(keepingCapacity: true)
                        didInitialPaintFlush = true
                        lastNotifyAt = now
                        notifyProgressiveThumbnails(batch)
                    }

                    if unsavedCount >= 150 {
                        unsavedCount = 0
                        try await database.setState(scope + ".thumbnails", stamps)
                    }
                    let ratio = progressStart + progressSpan * (Double(completedDownloads) / Double(max(1, totalDownloads)))
                    updateProgress(
                        phase: .downloading(completed: completedDownloads, total: totalDownloads),
                        detail: "拉取缩略图 (\(completedDownloads)/\(totalDownloads))",
                        progress: ratio
                    )
                }
            }
            if !pendingNotifyIDs.isEmpty {
                notifyProgressiveThumbnails(pendingNotifyIDs)
            }
        }
        if stampsDirty {
            try await database.setState(scope + ".thumbnails", stamps)
        }
        return stamps
    }

    private func write(_ data: Data, name: String, mime: String, parent: String, existing: RemoteDriveFile?,
                       transport: any DriveTransport, allowOverwriteExisting: Bool = false) async throws -> RemoteDriveFile {
        try await Self.writeBlob(
            data,
            name: name,
            mime: mime,
            parent: parent,
            existing: existing,
            transport: transport,
            allowOverwriteExisting: allowOverwriteExisting
        )
    }

    private nonisolated static func writeBlob(
        _ data: Data,
        name: String,
        mime: String,
        parent: String,
        existing: RemoteDriveFile?,
        transport: any DriveTransport,
        allowOverwriteExisting: Bool = false
    ) async throws -> RemoteDriveFile {
        if let existing {
            if let checksum = existing.md5Checksum {
                if MediaPipeline.hex(Insecure.MD5.hash(data: data)) == checksum { return existing }
            } else if try await transport.downloadData(fileID: existing.id) == data {
                return existing
            }
        }
        do {
            return try await transport.uploadData(data, name: name, mimeType: mime, parentID: parent, existingFileID: existing?.id)
        } catch {
            // Mounted volumes enforce unique names and may have a stale directory listing cache.
            if existing == nil,
               let concurrent = try? await transport.listFiles(inFolderID: parent).first(where: {
                   $0.name == name || $0.name.caseInsensitiveCompare(name) == .orderedSame
               }) {
                if let current = try? await transport.downloadData(fileID: concurrent.id), current == data {
                    return concurrent
                }
                if allowOverwriteExisting {
                    return try await transport.uploadData(
                        data,
                        name: concurrent.name,
                        mimeType: mime,
                        parentID: parent,
                        existingFileID: concurrent.id
                    )
                }
            }
            throw error
        }
    }

    private nonisolated static func trashIfPresentStatic(_ id: String, transport: any DriveTransport) async throws {
        do { try await transport.trashFile(fileID: id) }
        catch DriveTransportError.fileNotFound { }
        catch DriveTransportError.httpError(statusCode: 404, message: _) { }
        catch DriveTransportError.httpError(statusCode: 403, message: _) { }
    }

    private nonisolated static func isPathBasedTransport(_ transport: any DriveTransport) -> Bool {
        (transport is MountedVolumeTransport)
            || (transport is ICloudDriveTransport)
            || (transport is WebDAVTransport)
    }

    /// Ensures a remote file/folder identifier belongs to the active transport before issuing
    /// remote move/trash API calls (prevents cross-backend path IDs from hitting Google Drive API v3).
    private nonisolated static func isRemoteIDCompatible(_ id: String, with transport: any DriveTransport) -> Bool {
        guard !id.isEmpty else { return false }
        if transport is MountedVolumeTransport {
            return id.hasPrefix("mounted-")
        }
        if transport is ICloudDriveTransport {
            return id.hasPrefix(ICloudDriveTransport.pathIDPrefix)
        }
        if transport is WebDAVTransport {
            return !id.hasPrefix("mounted-") && !id.hasPrefix(ICloudDriveTransport.pathIDPrefix)
        }
        return !id.hasPrefix("mounted-")
            && !id.hasPrefix(ICloudDriveTransport.pathIDPrefix)
            && !id.contains("/")
    }

    /// Trashes empty remote folders deepest-child-first across multiple passes so deleting nested
    /// folder trees cleanly removes children before their parents without ever deleting non-empty folders.
    private nonisolated static func trashEmptyFoldersDeepestFirst(
        _ folderIDs: [String],
        inventoryFiles: [String: RemoteDriveFile],
        transport: any DriveTransport
    ) async throws -> Set<String> {
        let unique = Array(Set(folderIDs)).filter { isRemoteIDCompatible($0, with: transport) }
        guard !unique.isEmpty else { return [] }

        func depth(of id: String) -> Int {
            var count = 0
            var cursor = id
            var visited = Set<String>()
            while visited.insert(cursor).inserted,
                  let parent = inventoryFiles[cursor]?.parents.first,
                  !parent.isEmpty {
                count += 1
                cursor = parent
            }
            if count == 0 {
                count = id.split(separator: "/").count
            }
            return count
        }

        var remaining = unique.sorted { lhs, rhs in
            let ld = depth(of: lhs)
            let rd = depth(of: rhs)
            if ld != rd { return ld > rd }
            return lhs > rhs
        }

        var trashed = Set<String>()
        let maxPasses = min(12, max(1, remaining.count))
        for _ in 0..<maxPasses where !remaining.isEmpty {
            var nextRemaining: [String] = []
            var progress = false
            for id in remaining {
                try Task.checkCancellation()
                do {
                    let children = try await transport.listFiles(inFolderID: id)
                    if children.isEmpty {
                        try await trashIfPresentStatic(id, transport: transport)
                        trashed.insert(id)
                        progress = true
                    } else {
                        nextRemaining.append(id)
                    }
                } catch DriveTransportError.fileNotFound {
                    trashed.insert(id)
                    progress = true
                } catch DriveTransportError.httpError(statusCode: 404, message: _) {
                    trashed.insert(id)
                    progress = true
                } catch DriveTransportError.httpError(statusCode: 403, message: _) {
                    // Shared folder without delete permission: skip cleanly without aborting sync.
                }
            }
            remaining = nextRemaining
            if !progress { break }
        }
        return trashed
    }

    private nonisolated static func concurrencyLimit(for transport: any DriveTransport, directDefault: Int) -> Int {
        if transport is MountedVolumeTransport || transport is ICloudDriveTransport { return 2 }
        if transport is WebDAVTransport { return min(3, directDefault) }
        return directDefault
    }

    private nonisolated static func replacingPathPrefix(_ value: String, old: String, new: String) -> String {
        if value == old { return new }
        if value.hasPrefix(old + "/") { return new + "/" + value.dropFirst(old.count + 1) }
        return value
    }

    private nonisolated static func applyingRenamedPrefixes(
        _ prefixes: [(old: String, new: String)],
        to files: [String: RemoteDriveFile]
    ) -> [String: RemoteDriveFile] {
        guard !prefixes.isEmpty else { return files }
        func rewrite(_ value: String) -> String {
            var current = value
            for (old, new) in prefixes where old != new {
                current = replacingPathPrefix(current, old: old, new: new)
            }
            return current
        }
        var updated: [String: RemoteDriveFile] = [:]
        updated.reserveCapacity(files.count)
        for (_, file) in files {
            let newID = rewrite(file.id)
            let newParents = file.parents.map(rewrite)
            let newName = newID == file.id ? file.name : (newID as NSString).lastPathComponent
            updated[newID] = RemoteDriveFile(
                id: newID,
                name: newName,
                mimeType: file.mimeType,
                size: file.size,
                modifiedTime: file.modifiedTime,
                md5Checksum: file.md5Checksum,
                parents: newParents,
                trashed: file.trashed,
                webViewLink: file.webViewLink
            )
        }
        return updated
    }

    /// Executes `work` over `items` with a bounded sliding window of concurrent child tasks.
    private nonisolated static func runBounded<Item: Sendable, Output: Sendable>(
        items: [Item],
        maxConcurrent: Int,
        work: @escaping @Sendable (Item) async throws -> Output
    ) async throws -> [Output] {
        guard !items.isEmpty else { return [] }
        let limit = max(1, min(maxConcurrent, items.count))
        var results: [Output] = []
        results.reserveCapacity(items.count)
        try await withThrowingTaskGroup(of: Output.self) { group in
            var nextIndex = 0
            while nextIndex < limit {
                let item = items[nextIndex]
                nextIndex += 1
                group.addTask { try await work(item) }
            }
            while let value = try await group.next() {
                results.append(value)
                if nextIndex < items.count {
                    let item = items[nextIndex]
                    nextIndex += 1
                    group.addTask { try await work(item) }
                }
            }
        }
        return results
    }

    private func encoded<T: Encodable>(_ value: T) throws -> Data {
        try canonicalEncoder.encode(value)
    }

    private func keyedByName(_ files: [RemoteDriveFile]) -> [String: RemoteDriveFile] {
        Self.keyedByNameStatic(files)
    }

    private nonisolated static func keyedByNameStatic(_ files: [RemoteDriveFile]) -> [String: RemoteDriveFile] {
        Dictionary(files.filter { !$0.isFolder }.sorted {
            ($0.modifiedTime ?? .distantPast, $0.id) > ($1.modifiedTime ?? .distantPast, $1.id)
        }.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Validates raw image bytes returned by a server-side thumbnail endpoint and normalizes them
    /// into a compact `<= 520px` JPEG suitable for `.grid520` caching without touching the full original.
    private nonisolated static func normalizedThumbnailJPEG(from data: Data, maxPixel: Int = 520) -> Data? {
        autoreleasepool {
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary),
                  CGImageSourceGetCount(source) > 0 else {
                return nil
            }
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceThumbnailMaxPixelSize: max(200, maxPixel)
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                return nil
            }
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
                return nil
            }
            CGImageDestinationAddImage(
                destination,
                cgImage,
                [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary
            )
            guard CGImageDestinationFinalize(destination), output.length > 0 else {
                return nil
            }
            return output as Data
        }
    }

}

extension DriveSyncEngine {
    private struct Inventory: Sendable {
        var files: [String: RemoteDriveFile] = [:]
        var startPageToken: String
    }

    private struct InventoryUpdate: Sendable {
        let previous: [String: RemoteDriveFile]
        let previousStartPageToken: String?
        let current: SavedInventory
        let orderedFolders: [RemoteDriveFile]
    }

    private struct SavedInventory: Codable, Sendable {
        var files: [String: RemoteDriveFile]
        var startPageToken: String
        // nil decodes inventories written before retries were persisted.
        var deferredFileIDs: Set<String>? = nil
    }

    private func fetchInventory(
        _ layout: Layout,
        transport: any DriveTransport,
        scope: String,
        forceFullCrawl: Bool = false
    ) async throws -> InventoryUpdate {
        let previous: SavedInventory? = try await database.state(scope + ".inventory")
        var inventory: Inventory
        let needsCrawl = forceFullCrawl || previous?.deferredFileIDs == nil
        if needsCrawl {
            // Rebuild legacy inventories once to recover files previously dropped after a download failure.
            // Shared folders also need a crawl because their collaborators' writes can be absent from the feed.
            inventory = try await crawl(layout: layout, transport: transport)
        } else if let previous {
            do {
                inventory = try await readChanges(previous, transport: transport)
            } catch DriveTransportError.httpError(statusCode: 410, message: _) {
                inventory = try await crawl(layout: layout, transport: transport)
            }
        } else {
            inventory = try await crawl(layout: layout, transport: transport)
        }
        let known = previous?.files ?? [:]
        var visible = reachable(inventory.files, layout: layout)
        let newFolders = visible.folders.filter { known[$0.id] == nil }
        if !needsCrawl {
            // Drive changes can report only the ancestor when a whole folder is moved into Charkle.
            for folder in newFolders where folder.id != layout.inbox {
                try await collectChildren(of: folder.id, into: &inventory.files, layout: layout, transport: transport)
            }
            visible = reachable(inventory.files, layout: layout)
        }
        let current = SavedInventory(
            files: visible.files,
            startPageToken: inventory.startPageToken,
            deferredFileIDs: previous?.deferredFileIDs
        )
        return InventoryUpdate(
            previous: known,
            previousStartPageToken: previous?.startPageToken,
            current: current,
            orderedFolders: visible.folders
        )
    }

    private func crawl(layout: Layout, transport: any DriveTransport) async throws -> Inventory {
        if let webdav = transport as? WebDAVTransport {
            let (snapshot, token) = try await webdav.crawlSnapshotWithToken()
            let visible = snapshot.filter { isVisible($0.value, layout: layout) }
            return Inventory(files: visible, startPageToken: token)
        }
        let token = try await transport.fetchStartPageToken()
        var files: [String: RemoteDriveFile] = [:]
        try await collectChildren(of: layout.root, into: &files, layout: layout, transport: transport)
        return Inventory(files: files, startPageToken: token)
    }

    private func collectChildren(of root: String, into files: inout [String: RemoteDriveFile], layout: Layout,
                                 transport: any DriveTransport) async throws {
        let concurrency = Self.concurrencyLimit(for: transport, directDefault: 6)
        var frontier = [root]
        var seen = Set<String>()
        while !frontier.isEmpty {
            let wave = frontier.filter { seen.insert($0).inserted }
            frontier.removeAll(keepingCapacity: true)
            guard !wave.isEmpty else { break }

            let listedBatches = try await Self.runBounded(items: wave, maxConcurrent: concurrency) { folder in
                try await transport.listFiles(inFolderID: folder)
            }
            for batch in listedBatches {
                for file in batch where isVisible(file, layout: layout) {
                    files[file.id] = file
                    if file.isFolder {
                        frontier.append(file.id)
                    }
                }
            }
        }
    }

    private func readChanges(_ previous: SavedInventory, transport: any DriveTransport) async throws -> Inventory {
        var files = previous.files
        var token = previous.startPageToken
        var visited = Set<String>()
        while visited.insert(token).inserted {
            try Task.checkCancellation()
            let page = try await transport.listChanges(pageToken: token)
            for change in page.changes {
                if change.removed || change.file?.trashed == true { files.removeValue(forKey: change.fileID) }
                else if let file = change.file { files[file.id] = file }
            }
            if let next = page.nextPageToken {
                token = next
            } else if let final = page.newStartPageToken {
                return Inventory(files: files, startPageToken: final)
            } else { break }
        }
        throw DriveTransportError.invalidResponse("Incomplete Drive change cursor chain.")
    }

    private func reachable(_ files: [String: RemoteDriveFile], layout: Layout) -> (files: [String: RemoteDriveFile], folders: [RemoteDriveFile]) {
        let children = Dictionary(grouping: files.values.filter { isVisible($0, layout: layout) }) { $0.parents.first ?? "" }
        var reachable: [String: RemoteDriveFile] = [:]
        var folders: [RemoteDriveFile] = []
        var queue = [layout.root]
        var index = 0
        while index < queue.count {
            let parent = queue[index]
            index += 1
            let entries = children[parent, default: []].sorted { ($0.name, $0.id) < ($1.name, $1.id) }
            for file in entries where reachable[file.id] == nil && file.id != layout.root {
                reachable[file.id] = file
                if file.isFolder { queue.append(file.id); folders.append(file) }
            }
        }
        return (reachable, folders)
    }

    private static let nonExportableGoogleMimeTypes: Set<String> = [
        "application/vnd.google-apps.shortcut",
        "application/vnd.google-apps.form",
        "application/vnd.google-apps.site",
        "application/vnd.google-apps.map",
        "application/vnd.google-apps.script",
        "application/vnd.google-apps.jam",
        "application/vnd.google-apps.fusiontable",
        "application/vnd.google-apps.drive-sdk"
    ]

    private static let ignoredJunkFileNames: Set<String> = [
        "thumbs.db", "desktop.ini", "icon\r"
    ]

    private static let ignoredTempExtensions: Set<String> = [
        "crdownload", "part", "download", "tmp", "partial"
    ]

    private static let binaryMediaExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "avif", "tif", "tiff", "bmp",
        "mp4", "mov", "m4v", "webm", "mkv", "avi",
        "mp3", "m4a", "wav", "flac", "aac", "ogg",
        "pdf", "psd", "psb", "ai", "eps", "fig", "sketch", "xd", "blend", "zip"
    ]

    private func isVisible(_ file: RemoteDriveFile, layout: Layout) -> Bool {
        guard !file.trashed, file.id != layout.metadata, !file.name.hasPrefix(".") else { return false }
        if Self.nonExportableGoogleMimeTypes.contains(file.mimeType) { return false }
        let lowerName = file.name.lowercased()
        if Self.ignoredJunkFileNames.contains(lowerName) { return false }
        if !file.isFolder {
            let ext = (lowerName as NSString).pathExtension
            if Self.ignoredTempExtensions.contains(ext) { return false }
        }
        return true
    }

    private static func isLikelyIncompleteZeroByteMedia(_ file: RemoteDriveFile) -> Bool {
        guard !file.isFolder, let size = file.size, size == 0 else { return false }
        let ext = (file.name.lowercased() as NSString).pathExtension
        return binaryMediaExtensions.contains(ext)
    }

    private static func isFatalSyncError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if error is URLError { return true }
        if let transportError = error as? DriveTransportError {
            switch transportError {
            case .authenticationRequired, .mountPathUnavailable, .gdirectNotFound, .notConfigured:
                return true
            default:
                return false
            }
        }
        return false
    }

    private struct RemoteDownloadJob: Sendable {
        let file: RemoteDriveFile
        let folderID: UUID?
        let existing: AssetRecord?
        var isConflict = false
    }

    private struct PreparedRemoteAsset: Sendable {
        let file: RemoteDriveFile
        let existing: AssetRecord?
        let matching: AssetRecord?
        let folderURL: URL
        let temporaryURL: URL
        let rendered: AssetRecord
        let analysis: LocalAnalysisResult
        let isConflict: Bool
    }

    private struct ContentVerifiedTrashCandidate: Sendable {
        let file: RemoteDriveFile
        let expectedSHA256: String
        let expectedMD5: String?
    }

    private enum RemoteDownloadOutcome: Sendable {
        case prepared(PreparedRemoteAsset)
        case skipped(fileName: String)
        case deferred(fileID: String, fileName: String)
        case deletedLocally(file: RemoteDriveFile, sha256: String, md5: String)
    }

    private struct PendingPathDeleteTarget: Sendable {
        let remoteID: String
        let assetID: UUID
        let localStateKey: String?
        let explicitSHA256: String?
    }

    private func reconcile(
        _ update: InventoryUpdate,
        layout: Layout,
        transport: any DriveTransport,
        config: DriveSyncConfig,
        scope: String,
        pending: [(Int64, SyncOperation)],
        afterContentSeq: Int64,
        capturedConflicts: [String: RemoteDriveFile],
        conflictCheckpointKey: String,
        remoteThumbnails: [String: RemoteDriveFile]? = nil
    ) async throws -> (
        discovered: Int, discoveredIDs: [UUID], renames: Int, deferredFileIDs: Set<String>,
        removedFileIDs: Set<String>, conflicts: [SyncContentConflict]
    ) {
        let isMountedTransport = transport is MountedVolumeTransport
        let isPathTransport = Self.isPathBasedTransport(transport)
        var pendingMoves = Set<UUID>()
        let pendingContent = try await database.pendingContentAssetIDs(afterSeq: afterContentSeq)
        var pendingFolders = Set<UUID>()
        var pendingDeletedDriveIDs = Set<String>()
        var pendingDeletedPathTargets: [String: [PendingPathDeleteTarget]] = [:]
        var pendingDeletedFolderDriveIDs = Set<String>()
        for (_, op) in pending {
            switch op.change {
            case .asset(let delta) where op.projectLocation != false:
                if delta.touchesLocation { pendingMoves.insert(delta.id) }
            case .folder(let folder) where op.projectLocation != false:
                pendingFolders.insert(folder.id)
            case .deleteAsset(let id, let driveID):
                if isPathTransport {
                    if let driveID, !driveID.isEmpty, Self.isRemoteIDCompatible(driveID, with: transport) {
                        pendingDeletedPathTargets[driveID, default: []].append(
                            PendingPathDeleteTarget(remoteID: driveID, assetID: id, localStateKey: nil, explicitSHA256: nil)
                        )
                    } else if let driveID, !driveID.isEmpty {
                        pendingDeletedDriveIDs.insert(driveID)
                    }
                    if isMountedTransport {
                        let stateKey = "local.delete.asset." + id.uuidString
                        if let target = try? await database.state(stateKey, as: LocalMountedDeleteTarget.self) {
                            pendingDeletedPathTargets[target.remoteID, default: []].append(
                                PendingPathDeleteTarget(
                                    remoteID: target.remoteID,
                                    assetID: id,
                                    localStateKey: stateKey,
                                    explicitSHA256: target.sha256
                                )
                            )
                        }
                    }
                } else if let driveID, !driveID.isEmpty {
                    pendingDeletedDriveIDs.insert(driveID)
                }
            case .deleteFolder(let id, let driveID):
                if let driveID, !driveID.isEmpty {
                    pendingDeletedFolderDriveIDs.insert(driveID)
                }
                if isMountedTransport,
                   let local = try? await database.state("local.delete.folder." + id.uuidString, as: String.self) {
                    pendingDeletedFolderDriveIDs.insert(local)
                }
            default: break
            }
        }

        // Clear stale path-based deletion markers when actively syncing MountedVolume / iCloud Drive / WebDAV
        // and the item is confirmed absent from the active remote root (and not pending deletion).
        if isPathTransport {
            let activeFileIDs = Set(update.current.files.keys)
            let deletedPrefix: String
            let deletedFolderPrefix: String
            if transport is MountedVolumeTransport {
                deletedPrefix = "deleted.drive." + MountedVolumeTransport.pathIDPrefix
                deletedFolderPrefix = "deleted.folder.drive." + MountedVolumeTransport.pathIDPrefix
            } else if transport is ICloudDriveTransport {
                deletedPrefix = "deleted.drive." + ICloudDriveTransport.pathIDPrefix
                deletedFolderPrefix = "deleted.folder.drive." + ICloudDriveTransport.pathIDPrefix
            } else {
                deletedPrefix = "deleted.drive."
                deletedFolderPrefix = "deleted.folder.drive."
            }
            let belongsToCurrentPathRoot: (String) -> Bool = { remoteID in
                if transport is MountedVolumeTransport {
                    return remoteID.hasPrefix(MountedVolumeTransport.pathIDPrefix)
                }
                if transport is ICloudDriveTransport {
                    return remoteID.hasPrefix(ICloudDriveTransport.pathIDPrefix)
                }
                if transport is WebDAVTransport {
                    guard Self.isRemoteIDCompatible(remoteID, with: transport) else { return false }
                    if !layout.root.isEmpty && layout.root != DriveFiles.rootID {
                        return remoteID == layout.root || remoteID.hasPrefix(layout.root + "/")
                    }
                    return remoteID.contains("/")
                }
                return false
            }
            let deletedMarkers: [(String, DeletedDriveMarker)] = (try? await database.states(withPrefix: deletedPrefix, as: DeletedDriveMarker.self)) ?? []
            let deletedFolderMarkers: [(String, Bool)] = (try? await database.states(withPrefix: deletedFolderPrefix, as: Bool.self)) ?? []
            var markersToClear: [String] = []
            for (key, marker) in deletedMarkers {
                let remoteID = String(key.dropFirst("deleted.drive.".count))
                guard belongsToCurrentPathRoot(remoteID) else { continue }
                if !marker.isActive
                    || (!activeFileIDs.contains(remoteID)
                        && !pendingDeletedDriveIDs.contains(remoteID)
                        && pendingDeletedPathTargets[remoteID] == nil) {
                    markersToClear.append(key)
                }
            }
            for (key, _) in deletedFolderMarkers {
                let remoteID = String(key.dropFirst("deleted.folder.drive.".count))
                guard belongsToCurrentPathRoot(remoteID) else { continue }
                if !activeFileIDs.contains(remoteID), !pendingDeletedFolderDriveIDs.contains(remoteID) {
                    markersToClear.append(key)
                }
            }
            if isMountedTransport {
                let localDeleteEntries: [(String, LocalMountedDeleteTarget)] = (try? await database.states(
                    withPrefix: "local.delete.asset.",
                    as: LocalMountedDeleteTarget.self
                )) ?? []
                let pendingKeys = Set(pendingDeletedPathTargets.values.flatMap { $0.compactMap(\.localStateKey) })
                for (key, target) in localDeleteEntries {
                    if !activeFileIDs.contains(target.remoteID), !pendingKeys.contains(key) {
                        markersToClear.append(key)
                    }
                }
            }
            if !markersToClear.isEmpty {
                let toClear = markersToClear
                try? await database.transaction { store in
                    for key in toClear {
                        try store.setState(key, Optional<DeletedDriveMarker>.none)
                    }
                }
            }
        }

        let deletedFolderDriveEntries: [(String, Bool)] = (try? await database.states(withPrefix: "deleted.folder.drive.", as: Bool.self)) ?? []
        var deletedFolderDriveIDs = Set<String>()
        for (key, value) in deletedFolderDriveEntries where value {
            deletedFolderDriveIDs.insert(String(key.dropFirst("deleted.folder.drive.".count)))
        }
        let deletedFolderPathEntries: [(String, DeletedFolderFingerprint)] = (try? await database.states(withPrefix: "deleted.folder.path.", as: DeletedFolderFingerprint.self)) ?? []
        var deletedFolderPaths: [String: DeletedFolderFingerprint] = [:]
        deletedFolderPaths.reserveCapacity(deletedFolderPathEntries.count)
        for (key, fp) in deletedFolderPathEntries {
            deletedFolderPaths[String(key.dropFirst("deleted.folder.path.".count))] = fp
        }

        var removedFileIDs = Set<String>()
        var deletedRemoteFoldersToClean: [(id: String, persistMarker: Bool)] = []

        // Batch all remote folder reconciliations into a single SQLite transaction (instead of 1 transaction per folder),
        // skipping any folder previously deleted in Charkle so a fresh install never resurrects deleted folders.
        let folderReconcileResult: (map: [String: UUID], skippedPending: [String], skippedDeleted: [(id: String, persistMarker: Bool)]) = try await database.transaction { [pendingFolders, pendingDeletedFolderDriveIDs, deletedFolderDriveIDs, deletedFolderPaths, layout] store in
            var map: [String: UUID] = [:]
            var remotePathByID: [String: String] = [:]
            var skippedPending: [String] = []
            var skippedDeleted: [(id: String, persistMarker: Bool)] = []
            var folders = try store.fetchFolders()
            map.reserveCapacity(update.orderedFolders.count)
            for file in update.orderedFolders where file.id != layout.inbox {
                let parentRemoteID = file.parents.first
                let normalizedName = file.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let remoteNormPath: String = {
                    if let pid = parentRemoteID, let parentPath = remotePathByID[pid], !parentPath.isEmpty {
                        return parentPath + "/" + normalizedName
                    }
                    return normalizedName
                }()
                remotePathByID[file.id] = remoteNormPath

                if pendingDeletedFolderDriveIDs.contains(file.id) {
                    skippedPending.append(file.id)
                    continue
                }
                if deletedFolderDriveIDs.contains(file.id) {
                    skippedDeleted.append((file.id, false))
                    continue
                }
                let parent = parentRemoteID.flatMap { map[$0] }
                let found = folders.firstIndex(where: { $0.driveFolderID == file.id })
                    ?? folders.firstIndex(where: { $0.parentID == parent && $0.name == file.name })
                if found == nil,
                   let deletedPathFP = deletedFolderPaths[remoteNormPath],
                   deletedPathFP.deletedAt >= (file.modifiedTime ?? .distantPast).addingTimeInterval(-5) {
                    skippedDeleted.append((file.id, true))
                    continue
                }
                let id = found.map { folders[$0].id } ?? DriveFiles.stableUUID("folder:" + file.id)
                if try store.isTombstoned("folder", id: id) {
                    skippedDeleted.append((file.id, true))
                    continue
                }
                let sortOrder = folders.count
                var folder = try store.folder(id: id) ?? FolderRecord(id: id, name: file.name, parentID: parent, sortOrder: sortOrder)
                let before = folder
                let prev = update.previous[file.id]
                let changedMetadata = prev?.name != file.name || prev?.parents != file.parents
                if !pendingFolders.contains(id), changedMetadata {
                    folder.name = file.name
                    folder.parentID = parent
                }
                let driveBindingChanged = folder.driveFolderID != file.id
                folder.driveFolderID = file.id
                let needsRecord = before.name != folder.name || before.parentID != folder.parentID || found == nil
                if needsRecord {
                    folder.updatedAt = file.modifiedTime ?? .now
                    try store.record(.folder(folder), projectLocation: false)
                    if let stored = try store.folder(id: id) {
                        folder = stored
                        folder.driveFolderID = file.id
                    }
                    try store.put(folder)
                } else if driveBindingChanged {
                    try store.put(folder)
                }
                map[file.id] = folder.id
                if let found { folders[found] = folder } else { folders.append(folder) }
            }
            return (map, skippedPending, skippedDeleted)
        }
        let folderIDs = folderReconcileResult.map
        for id in folderReconcileResult.skippedPending {
            removedFileIDs.insert(id)
        }
        for item in folderReconcileResult.skippedDeleted {
            removedFileIDs.insert(item.id)
            if Self.isRemoteIDCompatible(item.id, with: transport) {
                deletedRemoteFoldersToClean.append(item)
            }
        }

        let thumbnails: [String: RemoteDriveFile]
        if let remoteThumbnails {
            thumbnails = remoteThumbnails
        } else {
            thumbnails = config.syncThumbnails ? keyedByName(try await transport.listFiles(inFolderID: layout.thumbnails)) : [:]
        }
        var discovered = 0
        var discoveredIDs: [UUID] = []
        var renames = 0
        var deferredFileIDs = Set<String>()
        var conflicts: [SyncContentConflict] = []
        var conflictDownloadIDs = Set<String>()

        // Preload bindings, assets, and deletion/hidden marker prefixes in bulk reads
        // instead of issuing O(N) individual SQLite queries during fresh-install reconciliation.
        let bindings = try await database.assetDriveBindings()
        var linked = Dictionary(uniqueKeysWithValues: bindings)
        let staleMediaEntries: [(String, String)] = (try? await database.states(withPrefix: "stale.media.", as: String.self)) ?? []
        var staleMediaByAssetID: [UUID: String] = [:]
        staleMediaByAssetID.reserveCapacity(staleMediaEntries.count)
        for (key, hash) in staleMediaEntries {
            if let assetID = UUID(uuidString: String(key.dropFirst("stale.media.".count))) {
                staleMediaByAssetID[assetID] = hash
            }
        }
        let pendingReplaceEntries: [(String, PendingReplacedRemoteCleanup)] = (try? await database.states(
            withPrefix: scope + ".pendingReplaceTrash.",
            as: PendingReplacedRemoteCleanup.self
        )) ?? []
        var pendingReplaceByRemoteID: [String: (storageKey: String, entry: PendingReplacedRemoteCleanup)] = [:]
        pendingReplaceByRemoteID.reserveCapacity(pendingReplaceEntries.count)
        for (key, entry) in pendingReplaceEntries {
            pendingReplaceByRemoteID[entry.replacedRemoteID] = (key, entry)
        }
        let visible = update.current.files.values.filter { file in
            guard !file.isFolder else { return false }
            guard !DriveFiles.isReplacementArtifact(file.name) else { return false }
            if update.current.deferredFileIDs?.contains(file.id) == true || update.previous[file.id] != file { return true }
            guard let id = linked[file.id] else { return true }
            if staleMediaByAssetID[id] != nil { return true }
            return media.thumbnailURL(for: id, tier: .grid520) == nil
        }.sorted { $0.id < $1.id }

        let linkedVisibleIDs = Array(Set(visible.compactMap { linked[$0.id] }))
        let fetchedLocalAssets = linkedVisibleIDs.isEmpty ? [] : try await database.assets(ids: linkedVisibleIDs)
        var assetsByID: [UUID: AssetRecord] = [:]
        assetsByID.reserveCapacity(fetchedLocalAssets.count)
        for asset in fetchedLocalAssets { assetsByID[asset.id] = asset }

        let deletedDriveEntries: [(String, DeletedDriveMarker)] = (try? await database.states(withPrefix: "deleted.drive.", as: DeletedDriveMarker.self)) ?? []
        var deletedDriveMarkers: [String: (storageKey: String, marker: DeletedDriveMarker)] = [:]
        deletedDriveMarkers.reserveCapacity(deletedDriveEntries.count)
        for (key, marker) in deletedDriveEntries where marker.isActive {
            deletedDriveMarkers[String(key.dropFirst("deleted.drive.".count))] = (key, marker)
        }
        let deletedContentEntries: [(String, DeletedAssetFingerprint)] = (try? await database.states(withPrefix: "deleted.content.", as: DeletedAssetFingerprint.self)) ?? []
        let deletedHashesByAssetID: [UUID: Set<String>] = Dictionary(
            grouping: deletedContentEntries.map(\.1),
            by: \.assetID
        ).mapValues { Set($0.map(\.sha256).filter { !$0.isEmpty }) }
        let deletedMD5Entries: [(String, DeletedAssetFingerprint)] = (try? await database.states(withPrefix: "deleted.md5.", as: DeletedAssetFingerprint.self)) ?? []
        var deletedMD5s: [String: (storageKey: String, fingerprint: DeletedAssetFingerprint)] = [:]
        deletedMD5s.reserveCapacity(deletedMD5Entries.count)
        for (key, fp) in deletedMD5Entries {
            let normalizedKey = String(key.dropFirst("deleted.md5.".count)).lowercased()
            guard !normalizedKey.isEmpty,
                  !fp.sha256.isEmpty,
                  fp.md5?.lowercased() == normalizedKey else { continue }
            deletedMD5s[normalizedKey] = (key, fp)
        }
        let remoteHiddenEntries: [(String, Bool)] = (try? await database.states(withPrefix: "remote.hidden.", as: Bool.self)) ?? []
        var remoteHiddenIDs = Set<String>()
        for (key, value) in remoteHiddenEntries where value {
            remoteHiddenIDs.insert(String(key.dropFirst("remote.hidden.".count)))
        }

        struct PendingLocationUpdate: Sendable {
            let assetID: UUID
            let file: RemoteDriveFile
            let previous: RemoteDriveFile?
            let folderID: UUID?
        }
        struct ThumbnailLinkFallbackJob: Sendable {
            let file: RemoteDriveFile
            let existing: AssetRecord
            let folderID: UUID?
        }

        // Phase 1: fast local metadata reconciliation & filter out assets that don't require remote bytes
        var downloadJobs: [RemoteDownloadJob] = []
        downloadJobs.reserveCapacity(visible.count)
        var locationUpdates: [PendingLocationUpdate] = []
        var thumbnailLinkJobs: [ThumbnailLinkFallbackJob] = []
        var explicitRemoteTrashes: [String] = []
        var contentVerifiedRemoteTrashes: [(candidate: ContentVerifiedTrashCandidate, clearStateKey: String?)] = []
        var staleMediaKeysToClear: [String] = []

        for file in visible {
            try Task.checkCancellation()
            let existing = linked[file.id].flatMap { assetsByID[$0] }
            if let pendingReplace = pendingReplaceByRemoteID[file.id], existing == nil {
                if isPathTransport {
                    if let expectedSHA = pendingReplace.entry.expectedSHA256, !expectedSHA.isEmpty {
                        let liveHash: String?
                        do {
                            liveHash = try await remoteFileHash(fileID: file.id, transport: transport)
                        } catch DriveTransportError.fileNotFound {
                            try? await database.setState(pendingReplace.storageKey, Optional<PendingReplacedRemoteCleanup>.none)
                            removedFileIDs.insert(file.id)
                            continue
                        } catch DriveTransportError.httpError(statusCode: 404, message: _) {
                            try? await database.setState(pendingReplace.storageKey, Optional<PendingReplacedRemoteCleanup>.none)
                            removedFileIDs.insert(file.id)
                            continue
                        } catch {
                            if Self.isFatalSyncError(error) { throw error }
                            deferredFileIDs.insert(file.id)
                            continue
                        }
                        if liveHash == expectedSHA {
                            // Old superseded path still holds the superseded bytes awaiting post-`pushOps` cleanup.
                            continue
                        }
                    }
                    // Path now holds a brand-new file C (or has no content identity): clear stale tracker
                    // immediately so C is preserved and discovered cleanly instead of suppressed or deleted.
                    pendingReplaceByRemoteID.removeValue(forKey: file.id)
                    try? await database.setState(pendingReplace.storageKey, Optional<PendingReplacedRemoteCleanup>.none)
                } else {
                    // Superseded ID from an interrupted ID-based replaceOriginal awaiting `pushOps` before deferred trash.
                    continue
                }
            }
            if pendingDeletedDriveIDs.contains(file.id) {
                removedFileIDs.insert(file.id)
                continue
            }
            if isPathTransport, let pendingTargets = pendingDeletedPathTargets[file.id], existing == nil {
                var expectedHashes = Set<String>()
                for item in pendingTargets {
                    if let sha = item.explicitSHA256, !sha.isEmpty {
                        expectedHashes.insert(sha)
                    }
                    if let fallbackHashes = deletedHashesByAssetID[item.assetID] {
                        expectedHashes.formUnion(fallbackHashes)
                    }
                }
                if let driveMarkerSHA = deletedDriveMarkers[file.id]?.marker.sha256, !driveMarkerSHA.isEmpty {
                    expectedHashes.insert(driveMarkerSHA)
                }
                if !expectedHashes.isEmpty {
                    let liveHash: String?
                    do {
                        liveHash = try await remoteFileHash(fileID: file.id, transport: transport)
                    } catch DriveTransportError.fileNotFound {
                        removedFileIDs.insert(file.id)
                        continue
                    } catch DriveTransportError.httpError(statusCode: 404, message: _) {
                        removedFileIDs.insert(file.id)
                        continue
                    } catch {
                        if Self.isFatalSyncError(error) { throw error }
                        deferredFileIDs.insert(file.id)
                        continue
                    }
                    if let liveHash, expectedHashes.contains(liveHash) {
                        removedFileIDs.insert(file.id)
                        continue
                    }
                }
                // Path now holds different content (or lacks content identity): clear stale pending path tombstones
                // so the new file at this path is preserved and discovered cleanly instead of deleted.
                let staleKeys = pendingTargets.compactMap(\.localStateKey) + ["deleted.drive." + file.id]
                deletedDriveMarkers.removeValue(forKey: file.id)
                try? await database.transaction { store in
                    for key in staleKeys {
                        try store.setState(key, Optional<DeletedDriveMarker>.none)
                    }
                }
            }
            if let driveEntry = deletedDriveMarkers[file.id], existing == nil {
                if isPathTransport {
                    if let expectedSHA256 = driveEntry.marker.sha256, !expectedSHA256.isEmpty {
                        let matchesDeletedPathContent: Bool
                        do {
                            matchesDeletedPathContent = try await remoteFileMatchesHash(
                                fileID: file.id,
                                expectedSHA256: expectedSHA256,
                                transport: transport
                            )
                        } catch DriveTransportError.fileNotFound {
                            try? await database.setState(driveEntry.storageKey, Optional<DeletedDriveMarker>.none)
                            removedFileIDs.insert(file.id)
                            continue
                        } catch DriveTransportError.httpError(statusCode: 404, message: _) {
                            try? await database.setState(driveEntry.storageKey, Optional<DeletedDriveMarker>.none)
                            removedFileIDs.insert(file.id)
                            continue
                        } catch {
                            if Self.isFatalSyncError(error) { throw error }
                            deferredFileIDs.insert(file.id)
                            continue
                        }
                        if matchesDeletedPathContent {
                            if Self.isRemoteIDCompatible(file.id, with: transport) {
                                contentVerifiedRemoteTrashes.append((
                                    ContentVerifiedTrashCandidate(
                                        file: file,
                                        expectedSHA256: expectedSHA256,
                                        expectedMD5: file.md5Checksum
                                    ),
                                    clearStateKey: driveEntry.storageKey
                                ))
                            }
                            continue
                        }
                    }
                    // Path holds new content or only had a legacy contentless boolean marker: clear the
                    // path marker and let normal content reconciliation (`deleted.content.*`) decide safely.
                    deletedDriveMarkers.removeValue(forKey: file.id)
                    try? await database.setState(driveEntry.storageKey, Optional<DeletedDriveMarker>.none)
                } else {
                    if Self.isRemoteIDCompatible(file.id, with: transport) {
                        explicitRemoteTrashes.append(file.id)
                    }
                    removedFileIDs.insert(file.id)
                    continue
                }
            }
            if Self.isLikelyIncompleteZeroByteMedia(file) {
                deferredFileIDs.insert(file.id)
                continue
            }
            let previous = update.previous[file.id]
            let folderID = file.parents.first.flatMap { folderIDs[$0] }
            // Keep the queued local original. A changed remote file (including a peer-rotated remote ID
            // where `previous == nil`) becomes a separate version if its SHA-256 differs.
            if let existing, pendingContent.contains(existing.id) {
                if existing.mediaKind != .webBookmark,
                   (previous == nil || Self.contentChanged(before: previous, after: file, existing: existing)),
                   capturedConflicts[file.id].map({ Self.contentChanged(before: $0, after: file) }) ?? true {
                    conflictDownloadIDs.insert(file.id)
                    downloadJobs.append(RemoteDownloadJob(file: file, folderID: existing.folderID, existing: existing, isConflict: true))
                }
                continue
            }
            if existing == nil,
               linked[file.id] == nil,
               let rawMD5 = file.md5Checksum, !rawMD5.isEmpty {
                let normalizedMD5 = rawMD5.lowercased()
                if let entry = deletedMD5s[normalizedMD5] {
                    let deleted = entry.fingerprint
                    let activeContentFP = try await database.state(
                        "deleted.content." + deleted.sha256,
                        as: DeletedAssetFingerprint.self
                    )
                    if activeContentFP?.md5?.lowercased() == normalizedMD5,
                       (try await database.assets(contentHash: deleted.sha256)).isEmpty,
                       (try await database.asset(driveID: file.id)) == nil {
                        // Verify the remote file's SHA-256 matches `deleted.sha256` before trashing an
                        // unbound file via MD5 tombstone, preventing legacy poisoned `deleted.md5.*`
                        // entries or MD5 collisions from deleting unrelated cloud files.
                        let matchesDeletedContent: Bool
                        do {
                            matchesDeletedContent = try await remoteFileMatchesHash(
                                fileID: file.id,
                                expectedSHA256: deleted.sha256,
                                transport: transport
                            )
                        } catch DriveTransportError.fileNotFound {
                            removedFileIDs.insert(file.id)
                            continue
                        } catch DriveTransportError.httpError(statusCode: 404, message: _) {
                            removedFileIDs.insert(file.id)
                            continue
                        } catch {
                            if Self.isFatalSyncError(error) { throw error }
                            deferredFileIDs.insert(file.id)
                            continue
                        }
                        if matchesDeletedContent {
                            if Self.isRemoteIDCompatible(file.id, with: transport) {
                                contentVerifiedRemoteTrashes.append((
                                    ContentVerifiedTrashCandidate(
                                        file: file,
                                        expectedSHA256: deleted.sha256,
                                        expectedMD5: normalizedMD5
                                    ),
                                    clearStateKey: nil
                                ))
                            }
                            continue
                        } else {
                            // Self-heal mismatched legacy MD5 tombstone so it cannot match again.
                            deletedMD5s.removeValue(forKey: normalizedMD5)
                            try? await database.transaction { store in
                                try store.setState(entry.storageKey, Optional<DeletedAssetFingerprint>.none)
                                if let stored = try store.state(
                                    "deleted.content." + deleted.sha256,
                                    as: DeletedAssetFingerprint.self
                                ), stored.md5?.lowercased() == normalizedMD5 {
                                    let healed = DeletedAssetFingerprint(
                                        assetID: stored.assetID,
                                        sha256: stored.sha256,
                                        md5: nil,
                                        fileName: stored.fileName,
                                        deletedAt: stored.deletedAt
                                    )
                                    try store.setState("deleted.content." + deleted.sha256, healed)
                                }
                            }
                        }
                    }
                }
            }
            let retry = update.current.deferredFileIDs?.contains(file.id) == true
            let staleCachedOriginal: Bool = if let existing, previous == nil, !existing.isTrashed,
                                               !existing.contentHash.isEmpty,
                                               let stored = media.storedOriginal(for: existing) {
                (try? MediaPipeline.digests(stored).sha256) != existing.contentHash
            } else {
                false
            }
            let hasFreshSyncedThumbnail = config.syncThumbnails
                && existing.map {
                    thumbnails[$0.id.uuidString.lowercased() + ".jpg"] != nil
                        && media.thumbnailURL(for: $0.id, tier: .grid520) != nil
                } == true
            let staleRemoteMedia: Bool = if let existing, !existing.isTrashed,
                                            !existing.contentHash.isEmpty,
                                            staleMediaByAssetID[existing.id] == existing.contentHash {
                !hasFreshSyncedThumbnail
            } else {
                false
            }
            if let existing, staleMediaByAssetID[existing.id] != nil,
               existing.isTrashed || staleMediaByAssetID[existing.id] != existing.contentHash || hasFreshSyncedThumbnail {
                staleMediaKeysToClear.append("stale.media." + existing.id.uuidString)
            }
            let changedContent = retry || staleCachedOriginal || staleRemoteMedia
                || Self.contentChanged(before: previous, after: file, existing: existing)
            if let existing, !changedContent {
                // Only enqueue a SQLite location update if a genuinely newer Drive-side rename/move
                // or hidden-trash restoration occurred. On a fresh install (`previous == nil`), trust
                // authoritative `.charkle/ops/` metadata instead of reverting trashed/moved items.
                if !pendingMoves.contains(existing.id) {
                    let remoteName = Self.originalName(file)
                    let unhideNeedsUpdate = remoteHiddenIDs.contains(file.id)
                    let nameNeedsUpdate: Bool
                    let folderNeedsUpdate: Bool
                    if let previous {
                        nameNeedsUpdate = previous.name != file.name && existing.fileName != remoteName
                        folderNeedsUpdate = previous.parents != file.parents && existing.folderID != folderID
                    } else if !existing.isTrashed,
                              let remoteModified = file.modifiedTime,
                              remoteModified > existing.updatedAt.addingTimeInterval(2) {
                        nameNeedsUpdate = existing.fileName != remoteName
                        folderNeedsUpdate = existing.folderID != folderID && (folderID != nil || existing.folderID == nil)
                    } else {
                        nameNeedsUpdate = false
                        folderNeedsUpdate = false
                    }
                    if nameNeedsUpdate || folderNeedsUpdate || unhideNeedsUpdate {
                        locationUpdates.append(PendingLocationUpdate(
                            assetID: existing.id,
                            file: file,
                            previous: previous,
                            folderID: folderID
                        ))
                    }
                }
                // Trashed records keep their metadata and permanent thumbnail without fetching bytes.
                if existing.isTrashed || media.thumbnailURL(for: existing.id, tier: .grid520) != nil
                    || thumbnails[existing.id.uuidString.lowercased() + ".jpg"] != nil { continue }
                if let cached = media.cachedOriginal(for: existing) {
                    let rendered = try await media.refreshed(existing, from: cached)
                    let analysis = await Self.analyzeRenderedMedia(rendered, media: media, intelligence: intelligence)
                    _ = try await persistRemoteMedia(rendered, matching: existing, temporary: nil, analysis: analysis, config: config, afterContentSeq: afterContentSeq)
                    continue
                }
                // Fast-path for already-synced Charkle assets missing `.charkle/thumbnails/<uuid>.jpg`:
                // fetch Google Drive's server-generated thumbnail (~40ms) instead of pulling the multi-MB original.
                if file.thumbnailLink != nil {
                    thumbnailLinkJobs.append(ThumbnailLinkFallbackJob(file: file, existing: existing, folderID: folderID))
                    continue
                }
            }
            downloadJobs.append(RemoteDownloadJob(file: file, folderID: folderID, existing: existing))
        }

        if !staleMediaKeysToClear.isEmpty {
            let toClear = staleMediaKeysToClear
            try? await database.transaction { store in
                for key in toClear {
                    try store.setState(key, Optional<String>.none)
                }
            }
        }

        if !explicitRemoteTrashes.isEmpty {
            let trashConcurrency = Self.concurrencyLimit(for: transport, directDefault: 6)
            _ = try await Self.runBounded(items: explicitRemoteTrashes, maxConcurrent: trashConcurrency) { fileID -> String in
                try await Self.trashIfPresentStatic(fileID, transport: transport)
                return fileID
            }
        }
        if !contentVerifiedRemoteTrashes.isEmpty {
            let trashConcurrency = Self.concurrencyLimit(for: transport, directDefault: 6)
            let staging = media.staging
            let results = try await Self.runBounded(
                items: contentVerifiedRemoteTrashes,
                maxConcurrent: trashConcurrency
            ) { item -> (fileID: String, trashed: Bool, clearStateKey: String?) in
                let trashed = try await Self.trashContentVerifiedRemoteFile(
                    item.candidate,
                    transport: transport,
                    staging: staging
                )
                return (item.candidate.file.id, trashed, item.clearStateKey)
            }
            var keysToClear: [String] = []
            for res in results {
                if res.trashed {
                    removedFileIDs.insert(res.fileID)
                    if let key = res.clearStateKey {
                        keysToClear.append(key)
                    }
                } else {
                    // Remote file changed concurrently after hash verification: keep it alive and defer
                    // reconciliation instead of trashing or writing a permanent ID tombstone.
                    deferredFileIDs.insert(res.fileID)
                    if let key = res.clearStateKey {
                        keysToClear.append(key)
                    }
                }
            }
            if !keysToClear.isEmpty {
                let toClear = keysToClear
                try? await database.transaction { store in
                    for key in toClear {
                        try store.setState(key, Optional<DeletedDriveMarker>.none)
                    }
                }
            }
        }

        // Apply all genuine location/rename reconciliations in ONE batched SQLite transaction.
        if !locationUpdates.isEmpty {
            let updates = locationUpdates
            let appliedRenames = try await database.transaction { store -> Int in
                var count = 0
                for item in updates {
                    guard var current = try store.asset(id: item.assetID), current.driveFileID == item.file.id else { continue }
                    let before = current
                    let filename = Self.originalName(item.file)
                    if item.previous?.name != item.file.name, current.fileName != filename {
                        if current.title == (current.fileName as NSString).deletingPathExtension {
                            current.title = (filename as NSString).deletingPathExtension
                        }
                        current.fileName = filename
                    }
                    if item.previous?.parents != item.file.parents {
                        current.folderID = item.folderID
                    }
                    let hiddenKey = "remote.hidden." + item.file.id
                    if try store.state(hiddenKey, as: Bool.self) == true {
                        current.isTrashed = false
                        try store.setState(hiddenKey, Optional<Bool>.none)
                    }
                    if current != before {
                        _ = try store.saveAssetLocally(current, projectLocation: false)
                        count += 1
                    }
                }
                return count
            }
            renames += appliedRenames
        }

        // Phase 1.5: fast parallel Google Drive `thumbnailLink` hydration for synced assets lacking `.charkle/thumbnails/<uuid>.jpg`.
        if !thumbnailLinkJobs.isEmpty {
            revealProgressIfSilent()
            let thumbConcurrency = Self.concurrencyLimit(for: transport, directDefault: 12)
            let media = self.media
            let fallbackResults = try await Self.runBounded(items: thumbnailLinkJobs, maxConcurrent: thumbConcurrency) { job -> (ThumbnailLinkFallbackJob, Bool) in
                if let rawData = try? await transport.downloadThumbnailData(for: job.file, maxPixelSize: 640),
                   let jpeg = Self.normalizedThumbnailJPEG(from: rawData, maxPixel: 520) {
                    try jpeg.write(to: media.thumbnailPath(job.existing.id), options: .atomic)
                    return (job, true)
                }
                return (job, false)
            }
            var hydratedIDs: [UUID] = []
            hydratedIDs.reserveCapacity(fallbackResults.count)
            for (job, ok) in fallbackResults {
                if ok {
                    hydratedIDs.append(job.existing.id)
                } else {
                    downloadJobs.append(RemoteDownloadJob(file: job.file, folderID: job.folderID, existing: job.existing))
                }
            }
            if !hydratedIDs.isEmpty {
                notifyProgressiveThumbnails(hydratedIDs)
            }
        }

        // Phase 2: bounded parallel remote download + thumbnail rendering + Apple Vision analysis
        if !downloadJobs.isEmpty {
            revealProgressIfSilent()
            let concurrency = Self.concurrencyLimit(for: transport, directDefault: 6)
            let totalDownloads = downloadJobs.count
            var completedDownloads = 0
            var unpreservedConflictName: String?
            var sinceLastProgressiveNotify = 0
            var lastProgressiveNotifyAt = ContinuousClock.now
            let database = self.database
            let media = self.media
            let intelligence = self.intelligence
            let currentInventory = update.current

            updateProgress(
                phase: .downloading(completed: 0, total: totalDownloads),
                detail: "并行拉取 \(totalDownloads) 项素材…",
                progress: 0.48,
                forceBroadcast: true
            )

            try await withThrowingTaskGroup(of: RemoteDownloadOutcome.self) { group in
                var nextIndex = 0
                let launchNext: (inout ThrowingTaskGroup<RemoteDownloadOutcome, Error>) -> Void = { grp in
                    guard nextIndex < totalDownloads else { return }
                    let job = downloadJobs[nextIndex]
                    nextIndex += 1
                    grp.addTask {
                        try await Self.downloadAndPrepareRemoteAsset(
                            job: job,
                            current: currentInventory,
                            transport: transport,
                            database: database,
                            media: media,
                            intelligence: intelligence
                        )
                    }
                }

                for _ in 0..<min(concurrency, totalDownloads) {
                    launchNext(&group)
                }

                while let outcome = try await group.next() {
                    launchNext(&group)
                    completedDownloads += 1
                    let ratio = 0.48 + 0.18 * (Double(completedDownloads) / Double(max(1, totalDownloads)))
                    switch outcome {
                    case .prepared(let prepared):
                        defer { try? FileManager.default.removeItem(at: prepared.folderURL) }
                        if prepared.isConflict {
                            if let conflict = try await persistConflict(prepared, config: config, checkpointKey: conflictCheckpointKey) {
                                conflicts.append(conflict)
                            }
                            updateProgress(
                                phase: .downloading(completed: completedDownloads, total: totalDownloads),
                                detail: "保留冲突版本：\(prepared.file.name)",
                                progress: ratio
                            )
                            continue
                        }
                        let saved = try await persistRemoteMedia(
                            prepared.rendered,
                            matching: prepared.matching,
                            temporary: prepared.temporaryURL,
                            analysis: prepared.analysis,
                            config: config,
                            afterContentSeq: afterContentSeq,
                            moveTemporary: true
                        )
                        if let saved {
                            linked[prepared.file.id] = saved.id
                            if prepared.existing == nil && (saved.id == DriveFiles.stableUUID("asset:" + prepared.file.id) || Self.isPathBasedTransport(transport)) {
                                discovered += 1
                                discoveredIDs.append(saved.id)
                            }
                            if let existing = prepared.existing, existing.fileName != saved.fileName || existing.folderID != saved.folderID {
                                renames += 1
                            }
                            sinceLastProgressiveNotify += 1
                            let now = ContinuousClock.now
                            if sinceLastProgressiveNotify >= 12 || lastProgressiveNotifyAt.duration(to: now) >= .milliseconds(800) {
                                sinceLastProgressiveNotify = 0
                                lastProgressiveNotifyAt = now
                                notifyProgressiveMetadata(hasBoards: false)
                            }
                        }
                        updateProgress(
                            phase: .downloading(completed: completedDownloads, total: totalDownloads),
                            detail: "拉取：\(prepared.file.name)",
                            progress: ratio
                        )
                    case .skipped(let fileName):
                        updateProgress(
                            phase: .downloading(completed: completedDownloads, total: totalDownloads),
                            detail: "跳过：\(fileName)",
                            progress: ratio
                        )
                    case .deferred(let fileID, let fileName):
                        // Leave the pre-conflict inventory and local ops intact until the remote bytes are saved.
                        if conflictDownloadIDs.contains(fileID) {
                            unpreservedConflictName = unpreservedConflictName ?? fileName
                        }
                        deferredFileIDs.insert(fileID)
                        updateProgress(
                            phase: .downloading(completed: completedDownloads, total: totalDownloads),
                            detail: "延后处理：\(fileName)",
                            progress: ratio
                        )
                    case .deletedLocally(let file, let sha256, let md5):
                        let trashed = try await Self.trashContentVerifiedRemoteFile(
                            ContentVerifiedTrashCandidate(
                                file: file,
                                expectedSHA256: sha256,
                                expectedMD5: md5
                            ),
                            transport: transport,
                            staging: media.staging
                        )
                        if trashed {
                            removedFileIDs.insert(file.id)
                            updateProgress(
                                phase: .downloading(completed: completedDownloads, total: totalDownloads),
                                detail: "同步删除：\(file.name)",
                                progress: ratio
                            )
                        } else {
                            deferredFileIDs.insert(file.id)
                            updateProgress(
                                phase: .downloading(completed: completedDownloads, total: totalDownloads),
                                detail: "延后处理：\(file.name)",
                                progress: ratio
                            )
                        }
                    }
                }
            }
            if let unpreservedConflictName {
                throw LibraryDatabaseError("无法保留「\(unpreservedConflictName)」的云端冲突版本。请重试同步。")
            }
            if sinceLastProgressiveNotify > 0 {
                notifyProgressiveMetadata(hasBoards: false)
            }
        }

        // After both Phase 1 and Phase 2 have trashed any deleted remote files, safely clean up
        // leftover deleted remote folders (deepest-first, strictly only when empty).
        if !deletedRemoteFoldersToClean.isEmpty {
            let trashedFolderIDs = try await Self.trashEmptyFoldersDeepestFirst(
                deletedRemoteFoldersToClean.map(\.id),
                inventoryFiles: update.current.files,
                transport: transport
            )
            let persistIDs = deletedRemoteFoldersToClean
                .filter { $0.persistMarker && trashedFolderIDs.contains($0.id) }
                .map(\.id)
            if !persistIDs.isEmpty {
                try? await database.transaction { store in
                    for folderID in persistIDs {
                        try store.setState("deleted.folder.drive." + folderID, true)
                    }
                }
            }
            for folderID in trashedFolderIDs {
                removedFileIDs.insert(folderID)
            }
        }

        for (id, gone) in update.previous where update.current.files[id] == nil && !gone.isFolder {
            guard let assetID = linked[id], !pendingMoves.contains(assetID) else { continue }
            try await database.transaction { store in
                guard var asset = try store.asset(id: assetID), asset.driveFileID == id, !asset.isTrashed else { return }
                asset.isTrashed = true
                try store.setState("remote.hidden." + id, true)
                _ = try store.saveAssetLocally(asset, projectLocation: false)
            }
        }
        return (discovered, discoveredIDs, renames, deferredFileIDs, removedFileIDs, conflicts)
    }

    private static func contentChanged(before: RemoteDriveFile?, after: RemoteDriveFile, existing: AssetRecord? = nil) -> Bool {
        if let before {
            guard before != after else { return false }
            if let a = before.md5Checksum, let b = after.md5Checksum { return a != b }
            if let a = before.size, let b = after.size, a != b { return true }
            return before.name == after.name && before.parents == after.parents && before.modifiedTime != after.modifiedTime
        }
        if let existing,
           !after.mimeType.hasPrefix("application/vnd.google-apps."),
           let remoteSize = after.size,
           remoteSize > 0,
           existing.fileSizeBytes > 0,
           remoteSize != existing.fileSizeBytes {
            return true
        }
        return false
    }

    private static func originalName(_ file: RemoteDriveFile) -> String {
        if file.mimeType.hasPrefix("application/vnd.google-apps."), !file.name.lowercased().hasSuffix(".pdf") {
            return file.name + ".pdf"
        }
        return file.name
    }

    /// Runs off-actor so multiple workers execute network download, digesting, thumbnail generation,
    /// and Apple Vision analysis concurrently across network sockets, CPU cores, and Neural Engine.
    private nonisolated static func downloadAndPrepareRemoteAsset(
        job: RemoteDownloadJob,
        current: SavedInventory,
        transport: any DriveTransport,
        database: LibraryDatabase,
        media: MediaPipeline,
        intelligence: IntelligenceEngine
    ) async throws -> RemoteDownloadOutcome {
        let file = job.file
        let folder = media.staging.appending(
            path: "remote-" + DriveFiles.stableUUID(file.id).uuidString + "-" + UUID().uuidString.prefix(8),
            directoryHint: .isDirectory
        )
        do {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let isGoogleDocument = file.mimeType.hasPrefix("application/vnd.google-apps.")
            let filename = Self.originalName(file)
            let ext = (filename as NSString).pathExtension.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
            let temporary = folder.appending(path: ext.isEmpty ? "content" : "content." + ext)

            try await transport.downloadFile(file, to: temporary)
            let hash = try MediaPipeline.digests(temporary)
            let matching: AssetRecord?
            if job.isConflict {
                if hash.sha256 == job.existing?.contentHash {
                    try? FileManager.default.removeItem(at: folder)
                    return .skipped(fileName: file.name)
                }
                matching = nil
            } else if let existing = job.existing {
                matching = existing
            } else {
                let sameHashAssets = try await database.assets(contentHash: hash.sha256)
                let primaryMatches = sameHashAssets.filter {
                    ($0.driveFileID == nil && $0.fileName == filename && $0.folderID == job.folderID)
                        || ($0.driveFileID.map { current.files[$0] == nil } == true)
                }
                if primaryMatches.count == 1 {
                    matching = primaryMatches.first
                } else {
                    let exactLocation = primaryMatches.filter { $0.fileName == filename && $0.folderID == job.folderID }
                    if exactLocation.count == 1 {
                        matching = exactLocation.first
                    } else {
                        // Also bind unbound local records (e.g., synced via gdirectMount or soft-trashed when a
                        // folder was deleted) whose fileName or conflict-suffixed name matches, so a fresh install
                        // never resurrects a soft-trashed asset as a brand-new live copy.
                        let unbound = sameHashAssets.filter { $0.driveFileID == nil }
                        let byNameOrConflict = unbound.filter { candidate in
                            if candidate.fileName.caseInsensitiveCompare(filename) == .orderedSame { return true }
                            let short = String(candidate.id.uuidString.prefix(8)).lowercased()
                            let stem = (candidate.fileName as NSString).deletingPathExtension
                            let candidateExt = (candidate.fileName as NSString).pathExtension
                            let alt = candidateExt.isEmpty ? "\(stem)-\(short)" : "\(stem)-\(short).\(candidateExt)"
                            return alt.caseInsensitiveCompare(filename) == .orderedSame
                        }
                        if byNameOrConflict.count == 1 {
                            matching = byNameOrConflict.first
                        } else {
                            let unboundTrashed = unbound.filter(\.isTrashed)
                            matching = unboundTrashed.count == 1 ? unboundTrashed.first : nil
                        }
                    }
                }
            }
            if !job.isConflict, matching == nil,
               (try await database.asset(driveID: file.id)) == nil,
               try await database.state("deleted.content." + hash.sha256, as: DeletedAssetFingerprint.self) != nil,
               (try await database.assets(contentHash: hash.sha256)).isEmpty {
                try? FileManager.default.removeItem(at: folder)
                return .deletedLocally(file: file, sha256: hash.sha256, md5: hash.md5)
            }
            var id = job.isConflict ? UUID() : (matching?.id ?? DriveFiles.stableUUID("asset:" + file.id))
            if matching == nil, Self.isPathBasedTransport(transport) {
                // On path-based transports (`MountedVolume`, `ICloudDrive`, `WebDAV`), a previously
                // discovered asset keeps its original `stableUUID("asset:<oldPath>")` even after being
                // renamed, moved, or deleted. When a brand-new unrelated file later occupies `<oldPath>`,
                // allocate a fresh UUID instead of colliding with a tombstoned OR live relocated asset.
                if try await database.isTombstoned("asset", id: id) {
                    id = UUID()
                } else if (try await database.asset(id: id)) != nil {
                    id = UUID()
                }
            } else if try await database.isTombstoned("asset", id: id) {
                try? FileManager.default.removeItem(at: folder)
                return .skipped(fileName: file.name)
            }

            let mime = isGoogleDocument ? "application/pdf" : file.mimeType
            let naturalTitle = (filename as NSString).deletingPathExtension
            var asset = matching ?? AssetRecord(id: id, title: naturalTitle, fileName: filename,
                                                createdAt: file.modifiedTime ?? .now)
            if asset.title == (asset.fileName as NSString).deletingPathExtension { asset.title = naturalTitle }
            asset.fileName = filename
            asset.foldRemote(fileID: file.id, folderID: job.folderID, kind: MediaKind.detect(fileExtension: ext, mimeType: mime),
                             mime: mime, hash: hash.sha256, size: hash.bytes)
            if job.isConflict { asset.driveFileID = nil }
            let rendered = try await media.refreshed(asset, from: temporary)
            let analysis = await Self.analyzeRenderedMedia(rendered, media: media, intelligence: intelligence)
            return .prepared(PreparedRemoteAsset(
                file: file,
                existing: job.existing,
                matching: matching,
                folderURL: folder,
                temporaryURL: temporary,
                rendered: rendered,
                analysis: analysis,
                isConflict: job.isConflict
            ))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            if Self.isFatalSyncError(error) { throw error }
            return .deferred(fileID: file.id, fileName: file.name)
        }
    }

    nonisolated static func analyzeRenderedMedia(
        _ asset: AssetRecord, media: MediaPipeline, intelligence: IntelligenceEngine, includeOCR: Bool = true
    ) async -> LocalAnalysisResult {
        guard asset.mediaKind != .audio, let thumbnail = media.thumbnailURL(for: asset.id, tier: .grid520) else {
            return LocalAnalysisResult()
        }
        // Rendering already extracts dominant colors from the grid image.
        return await intelligence.analyze(thumbnailURL: thumbnail, includeColors: false, includeOCR: includeOCR)
    }

    nonisolated static func mergeRefreshedRichMetadata(
        incoming: AssetRichMetadata,
        into current: AssetRichMetadata?
    ) -> AssetRichMetadata {
        var merged = current ?? AssetRichMetadata()
        if let exif = incoming.photoExif { merged.photoExif = exif }
        if let aiGen = incoming.aiGeneration { merged.aiGeneration = aiGen }
        if let excerpt = incoming.textExcerpt { merged.textExcerpt = excerpt }
        if incoming.isMarkdown { merged.isMarkdown = true }
        if let format = incoming.model3DFormat { merged.model3DFormat = format }
        if let video = incoming.videoMetadata { merged.videoMetadata = video }
        if var doc = incoming.document {
            if doc.diffSummary == nil, let existingSummary = current?.document?.diffSummary {
                doc.diffSummary = existingSummary
            }
            merged.document = doc
        }
        return merged
    }

    private func persistRemoteMedia(
        _ rendered: AssetRecord,
        matching: AssetRecord?,
        temporary: URL?,
        analysis: LocalAnalysisResult,
        config: DriveSyncConfig,
        afterContentSeq: Int64,
        moveTemporary: Bool = false
    ) async throws -> AssetRecord? {
        try await database.transaction { [media] store in
            guard try !store.isTombstoned("asset", id: rendered.id) else { return nil }
            var result: AssetRecord
            if let current = try store.asset(id: rendered.id) {
                // Guard against two parallel identical-content remote files claiming the same local record,
                // or an unmatched discovery colliding with a live asset bound to a different remote path/ID.
                if let matching, current.driveFileID != matching.driveFileID {
                    return nil
                }
                if matching == nil,
                   let currentDriveID = current.driveFileID,
                   !currentDriveID.isEmpty,
                   currentDriveID != rendered.driveFileID {
                    return nil
                }
                if matching?.driveFileID != nil,
                   rendered.contentHash != current.contentHash,
                   try store.pendingContentAssetIDs(afterSeq: afterContentSeq, matching: current.id).contains(current.id) {
                    throw LibraryDatabaseError("本机原文件在同步期间有新改动。请重试同步。")
                }
                // Start from the latest committed record inside the transaction and apply ONLY
                // original-refresh-owned technical fields so concurrent user edits (videoClipAnnotations,
                // notes, tags, rating, sourceURL, versionStack, pinnedOffline, etc.) are never overwritten.
                result = current
                result.driveFileID = rendered.driveFileID
                result.contentHash = rendered.contentHash
                result.fileSizeBytes = rendered.fileSizeBytes
                result.mimeType = rendered.mimeType
                if current.mediaKind != .webBookmark
                    || (current.pixelWidth == matching?.pixelWidth && current.pixelHeight == matching?.pixelHeight) {
                    result.pixelWidth = rendered.pixelWidth
                    result.pixelHeight = rendered.pixelHeight
                }
                if let duration = rendered.durationSeconds { result.durationSeconds = duration }
                if !rendered.waveformPeaks.isEmpty { result.waveformPeaks = rendered.waveformPeaks }
                if current.mediaKind != .webBookmark { result.mediaKind = rendered.mediaKind }
                if !rendered.dominantColors.isEmpty { result.dominantColors = rendered.dominantColors }
                if matching == nil || current.title == matching?.title { result.title = rendered.title }
                if matching == nil || current.fileName == matching?.fileName { result.fileName = rendered.fileName }
                if !current.isTrashed && (matching == nil || current.folderID == matching?.folderID) {
                    result.folderID = rendered.folderID
                }
                if let incomingMeta = rendered.richMetadata {
                    result.richMetadata = Self.mergeRefreshedRichMetadata(
                        incoming: incomingMeta,
                        into: current.richMetadata
                    )
                }
            } else {
                result = rendered
            }
            result.ocrText = result.ocrText ?? rendered.ocrText ?? analysis.ocrText
            if let temporary {
                _ = try media.installOriginal(temporary, for: result, moveSource: moveTemporary)
                result.isLocalOriginalCached = true
            }
            let saved = try store.saveAssetLocally(result, projectLocation: false)
            try store.setState("stale.media." + result.id.uuidString, Optional<String>.none)
            if result.isLocalOriginalCached { try store.touchOriginal(result.id) }
            if let print = analysis.featurePrintData {
                let vector = AssetVector(featurePrint: print)
                if config.syncEmbeddings { try store.record(.vector(result.id, vector)) }
                else { try store.saveVector(vector, for: result.id) }
            }
            if config.syncThumbnails { try store.markProjection("thumbnails", id: result.id) }
            return saved
        }
    }

    private func persistConflict(
        _ prepared: PreparedRemoteAsset, config: DriveSyncConfig, checkpointKey: String
    ) async throws -> SyncContentConflict? {
        guard let existing = prepared.existing else { return nil }
        do {
            let conflict = try await database.transaction { [media] store -> SyncContentConflict? in
                guard let latest = try store.asset(id: existing.id), latest.driveFileID == prepared.file.id else { return nil }
                var copy = prepared.rendered
                copy.folderID = latest.folderID
                _ = try media.installOriginal(prepared.temporaryURL, for: copy, moveSource: true)
                copy.isLocalOriginalCached = true
                copy.ocrText = copy.ocrText ?? prepared.analysis.ocrText
                // Persist `copy` durably in SQLite now for crash recovery, but defer recording its
                // projecting `sync_op` until after this round's `uploadPhysical` + `pushOps` so it
                // never blocks `bindUploadedAsset`'s `driveFileID` op behind `cutoff`.
                try store.put(copy)
                try store.setState("pending.conflictOp." + copy.id.uuidString, true)
                try store.touchOriginal(copy.id)
                if let print = prepared.analysis.featurePrintData {
                    let vector = AssetVector(featurePrint: print)
                    if config.syncEmbeddings { try store.record(.vector(copy.id, vector)) }
                    else { try store.saveVector(vector, for: copy.id) }
                }
                if config.syncThumbnails { try store.markProjection("thumbnails", id: copy.id) }

                let localModifiedAt = media.cachedOriginal(for: latest).flatMap {
                    try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                } ?? latest.updatedAt
                let conflict = SyncContentConflict(
                    existingID: latest.id, conflictID: copy.id,
                    localModifiedAt: localModifiedAt, remoteModifiedAt: prepared.file.modifiedTime
                )
                var pending: [SyncContentConflict] = try store.state(SyncContentConflict.pendingStateKey) ?? []
                pending.append(conflict)
                try store.setState(SyncContentConflict.pendingStateKey, pending)

                // A crash before the full inventory is committed must not capture these bytes twice.
                var captured: [String: RemoteDriveFile] = try store.state(checkpointKey) ?? [:]
                captured[prepared.file.id] = prepared.file
                try store.setState(checkpointKey, captured)
                return conflict
            }
            if conflict == nil { media.removeFiles(for: prepared.rendered) }
            return conflict
        } catch {
            media.removeFiles(for: prepared.rendered)
            throw error
        }
    }

    private nonisolated static var missingPendingOriginal: LibraryDatabaseError {
        LibraryDatabaseError("待同步的原文件不可用或内容已变化。恢复原文件后请重试同步。")
    }

    private func unboundCloudLinkedAssetIDs(
        for transport: any DriveTransport,
        inventoryFiles: [String: RemoteDriveFile],
        layoutRoot: String
    ) async throws -> Set<UUID> {
        let linkedActive = try await database.linkedActiveAssets()
        var result = Set<UUID>()
        for asset in linkedActive where asset.isLinkedOriginal {
            let needsUpload: Bool
            if let driveID = asset.driveFileID, !driveID.isEmpty {
                let withinRoot = Self.isRemoteIDWithinTargetRoot(driveID, layoutRoot: layoutRoot, transport: transport)
                let presentInInventory = inventoryFiles[driveID] != nil
                needsUpload = !withinRoot || !presentInInventory
            } else {
                needsUpload = true
            }
            if needsUpload, media.cachedOriginal(for: asset) != nil {
                result.insert(asset.id)
            }
        }
        return result
    }

    private func uploadPhysical(
        for operations: [SyncOperation],
        extraAssetIDs: Set<UUID> = [],
        isCloudBacked: Bool = true,
        layout: Layout,
        transport: any DriveTransport,
        scope: String
    ) async throws -> (
        removedFiles: Set<String>,
        removedFolders: Set<String>,
        renamedPrefixes: [(old: String, new: String)],
        movedFiles: [(oldID: String, file: RemoteDriveFile)],
        unprojectedContentAssetIDs: Set<UUID>
    ) {
        var changedFolders = Set<UUID>()
        var movedAssets = Set<UUID>()
        var changedContent = Set<UUID>()
        var visitedAssets = extraAssetIDs
        var removedFiles = Set<String>()
        var pathDeletes: [(stateKey: String?, assetID: UUID, remoteID: String, explicitSHA256: String?)] = []
        var removedFolders = Set<String>()
        var renamedPrefixes: [(old: String, new: String)] = []
        var movedFiles: [(oldID: String, file: RemoteDriveFile)] = []
        var unprojectedContentAssetIDs = Set<UUID>()
        var projectedContentAssetIDs = Set<UUID>()
        var intentionallyLocalOnlyContentAssetIDs = Set<UUID>()
        let isPathTransport = Self.isPathBasedTransport(transport)
        var seenPathDeletePairs = Set<String>()
        for operation in operations where operation.projectLocation != false {
            switch operation.change {
            case .folder(let value): changedFolders.insert(value.id)
            case .asset(let delta):
                visitedAssets.insert(delta.id)
                if delta.touchesLocation { movedAssets.insert(delta.id) }
                if delta.touchesContent { changedContent.insert(delta.id) }
            case .deleteAsset(let id, let driveID):
                if isPathTransport {
                    if transport is MountedVolumeTransport {
                        let stateKey = "local.delete.asset." + id.uuidString
                        if let target = try await database.state(stateKey, as: LocalMountedDeleteTarget.self),
                           seenPathDeletePairs.insert("\(id.uuidString):\(target.remoteID)").inserted {
                            pathDeletes.append((stateKey, id, target.remoteID, target.sha256))
                        }
                    }
                    if let driveID, !driveID.isEmpty,
                       Self.isRemoteIDCompatible(driveID, with: transport),
                       seenPathDeletePairs.insert("\(id.uuidString):\(driveID)").inserted {
                        pathDeletes.append((nil, id, driveID, nil))
                    }
                } else if let driveID {
                    removedFiles.insert(driveID)
                }
            case .deleteFolder(let id, let driveID):
                if let driveID { removedFolders.insert(driveID) }
                else if transport is MountedVolumeTransport,
                        let local = try await database.state("local.delete.folder." + id.uuidString, as: String.self) {
                    removedFolders.insert(local)
                }
            default: break
            }
        }
        let inventory: SavedInventory? = try await database.state(scope + ".inventory")
        var currentInventoryFiles = inventory?.files ?? [:]
        var parents: [UUID: String] = [:]
        for id in changedFolders.sorted(by: { $0.uuidString < $1.uuidString }) {
            if try await database.folder(id: id) != nil {
                _ = try await resolveFolder(
                    id,
                    layout: layout,
                    transport: transport,
                    inventoryFiles: &currentInventoryFiles,
                    path: [],
                    resolved: &parents,
                    renamedPrefixes: &renamedPrefixes
                )
            }
        }
        let orderedAssets = visitedAssets.sorted(by: { $0.uuidString < $1.uuidString })

        struct MoveJob: Sendable {
            let asset: AssetRecord
            let remoteID: String
            let oldParent: String?
            let newParent: String
            let preferredName: String
        }
        struct PendingUploadAsset: Sendable {
            let asset: AssetRecord
            let parent: String
            let localURL: URL
        }

        var moveJobs: [MoveJob] = []
        var pendingUploads: [PendingUploadAsset] = []
        var parentsToList = Set<String>()
        var uploadSnapshotDir: URL?
        defer {
            if let uploadSnapshotDir {
                try? FileManager.default.removeItem(at: uploadSnapshotDir)
            }
        }
        func ensureUploadSnapshotDir() throws -> URL {
            if let existing = uploadSnapshotDir { return existing }
            let dir = media.staging.appending(
                path: "upload-batch-\(UUID().uuidString)",
                directoryHint: .isDirectory
            )
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            uploadSnapshotDir = dir
            return dir
        }

        for id in orderedAssets {
            guard let asset = try await database.asset(id: id) else { continue }
            // Linked-only originals stay strictly in their own original directory until cloud sync runs.
            if !isCloudBacked, asset.isLinkedOriginal, !media.hasStoredOriginal(for: asset) {
                intentionallyLocalOnlyContentAssetIDs.insert(id)
                continue
            }
            let remote = asset.driveFileID.flatMap { currentInventoryFiles[$0] }
            var replacementSnapshot: MediaPipeline.DigestedSnapshot?
            if remote != nil, changedContent.contains(id) {
                // Upload only the exact bytes the content op describes. A missing original or one that
                // changed again is skipped (and its content op is NOT published/acknowledged); any real
                // snapshot I/O error MUST throw so the content op is never acknowledged unuploaded.
                if let url = media.cachedOriginal(for: asset) {
                    let snapshotDir = try ensureUploadSnapshotDir()
                    do {
                        let snapshot = try MediaPipeline.createDigestedSnapshot(from: url, in: snapshotDir)
                        if snapshot.sha256 == asset.contentHash {
                            if remote?.md5Checksum?.caseInsensitiveCompare(snapshot.md5) == .orderedSame {
                                // Remote already holds the exact bytes (e.g., bound during reconcile); skip redundant replace.
                                projectedContentAssetIDs.insert(id)
                                snapshot.cleanup()
                            } else {
                                replacementSnapshot = snapshot
                            }
                        } else {
                            snapshot.cleanup()
                            unprojectedContentAssetIDs.insert(id)
                        }
                    } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                        unprojectedContentAssetIDs.insert(id)
                    } catch let error as POSIXError where error.code == .ENOENT {
                        unprojectedContentAssetIDs.insert(id)
                    }
                } else {
                    unprojectedContentAssetIDs.insert(id)
                }
            }
            let replacesOriginal = replacementSnapshot != nil
            if remote != nil, !movedAssets.contains(id), !replacesOriginal { continue }
            let parent = if let folder = asset.folderID {
                try await resolveFolder(
                    folder,
                    layout: layout,
                    transport: transport,
                    inventoryFiles: &currentInventoryFiles,
                    path: [],
                    resolved: &parents,
                    renamedPrefixes: &renamedPrefixes
                )
            } else { layout.inbox }
            if let remote, let snapshot = replacementSnapshot {
                defer { snapshot.cleanup() }
                let replaced = try await replaceOriginal(
                    asset,
                    snapshot: snapshot,
                    replacing: remote,
                    parent: parent,
                    transport: transport
                )
                let deleted = try await bindUploadedAsset(
                    asset: asset,
                    uploaded: replaced.uploaded,
                    transport: transport,
                    uploadedDigest: (snapshot.sha256, snapshot.bytes),
                    pendingReplaceTrash: replaced.deferredTrashRemoteID.map {
                        (scope: scope, replacedRemoteID: $0, expectedSHA256: replaced.deferredTrashExpectedSHA256)
                    }
                )
                projectedContentAssetIDs.insert(id)
                if !deleted {
                    if replaced.deferredTrashRemoteID != nil {
                        // Keep the old remote ID in `savedFiles` until it is trashed after `pushOps`.
                        movedFiles.append((replaced.uploaded.id, replaced.uploaded))
                    } else {
                        movedFiles.append((remote.id, replaced.uploaded))
                    }
                }
                continue
            }
            if let remote {
                let rename = Self.originalName(remote) == asset.fileName ? nil : asset.fileName
                if remote.parents.first != parent || rename != nil {
                    moveJobs.append(MoveJob(
                        asset: asset,
                        remoteID: remote.id,
                        oldParent: remote.parents.first,
                        newParent: parent,
                        preferredName: rename ?? remote.name
                    ))
                }
                continue
            }
            if movedAssets.contains(id),
               let remoteID = asset.driveFileID,
               Self.isRemoteIDCompatible(remoteID, with: transport) {
                moveJobs.append(MoveJob(
                    asset: asset,
                    remoteID: remoteID,
                    oldParent: nil,
                    newParent: parent,
                    preferredName: asset.fileName
                ))
                continue
            }
            let isUnboundLinkedReupload = extraAssetIDs.contains(id) && asset.isLinkedOriginal && remote == nil
            guard isUnboundLinkedReupload
                    || asset.driveFileID == nil
                    || asset.driveFileID?.hasPrefix("mounted-") == true
                    || asset.driveFileID?.hasPrefix(ICloudDriveTransport.pathIDPrefix) == true,
                  let url = media.cachedOriginal(for: asset) else { continue }
            pendingUploads.append(PendingUploadAsset(asset: asset, parent: parent, localURL: url))
            parentsToList.insert(parent)
        }

        let apiConcurrency = Self.concurrencyLimit(for: transport, directDefault: 6)

        // Reserve names before starting parallel moves so jobs targeting one parent cannot collide.
        if !moveJobs.isEmpty {
            let targetParents = Set(moveJobs.map(\.newParent))
            let listingPairs = try await Self.runBounded(items: Array(targetParents), maxConcurrent: apiConcurrency) { parentID in
                (parentID, try await transport.listFiles(inFolderID: parentID))
            }
            let listings = Dictionary(uniqueKeysWithValues: listingPairs)
            var takenNamesByParent = listings.mapValues { Set($0.map { $0.name.lowercased() }) }
            let uniqueNamesByID = listings.mapValues { files in
                let byName = Dictionary(grouping: files) { $0.name.lowercased() }
                return Dictionary(uniqueKeysWithValues: byName.compactMap { name, entries in
                    entries.count == 1 ? (entries[0].id, name) : nil
                })
            }
            let plannedMoves = moveJobs.map { job in
                // The source may keep its own name, including when only its case changes.
                let ownName = uniqueNamesByID[job.newParent]?[job.remoteID]
                if let ownName { takenNamesByParent[job.newParent, default: []].remove(ownName) }
                let name = Self.nextAvailableFileName(
                    preferred: job.preferredName,
                    shortID: String(job.asset.id.uuidString.lowercased().prefix(8)),
                    takenLowercasedNames: takenNamesByParent[job.newParent, default: []]
                        .union(media.originalSiblingNames(for: job.asset)),
                    startIndex: 0
                )
                if let ownName { takenNamesByParent[job.newParent, default: []].insert(ownName) }
                takenNamesByParent[job.newParent, default: []].insert(name.lowercased())
                return (job, name)
            }
            let movedResults = try await Self.runBounded(items: plannedMoves, maxConcurrent: apiConcurrency) {
                (job, name) -> (MoveJob, Result<RemoteDriveFile?, any Error>) in
                do {
                    let moved = try await transport.moveFile(
                        fileID: job.remoteID,
                        fromParentID: job.oldParent,
                        toParentID: job.newParent,
                        newName: name
                    )
                    return (job, .success(moved))
                } catch DriveTransportError.fileNotFound {
                    return (job, .success(nil))
                } catch DriveTransportError.httpError(statusCode: 404, message: _) {
                    return (job, .success(nil))
                } catch {
                    return (job, .failure(error))
                }
            }
            var moveError: (any Error)?
            for (job, result) in movedResults {
                switch result {
                case .success(let file?):
                    do {
                        let deleted = try await bindUploadedAsset(
                            asset: job.asset, uploaded: file, transport: transport, renameCachedOriginal: true
                        )
                        if !deleted { movedFiles.append((job.remoteID, file)) }
                    } catch {
                        if moveError == nil { moveError = error }
                    }
                case .success(nil):
                    break
                case .failure(let error):
                    if moveError == nil { moveError = error }
                }
            }
            if let moveError { throw moveError }
        }

        // 2. Fetch distinct parent listings, then stream snapshot + dedup + upload with bounded concurrency
        // so at most `uploadConcurrency` snapshots exist on disk at once and each is released immediately.
        if !pendingUploads.isEmpty {
            let listingPairs = try await Self.runBounded(items: Array(parentsToList), maxConcurrent: apiConcurrency) { parentID -> (String, [RemoteDriveFile]) in
                (parentID, try await transport.listFiles(inFolderID: parentID))
            }
            var listings = Dictionary(uniqueKeysWithValues: listingPairs)
            var takenNamesByParent: [String: Set<String>] = listings.mapValues { Set($0.map { $0.name.lowercased() }) }

            let snapshotDir = try ensureUploadSnapshotDir()
            let uploadConcurrency = Self.concurrencyLimit(for: transport, directDefault: 5)
            let totalWork = pendingUploads.count
            var completed = 0
            let claimedCandidateIDs = Mutex(Set<String>())
            let pendingReplaceEntries: [(String, PendingReplacedRemoteCleanup)] = (try? await database.states(
                withPrefix: scope + ".pendingReplaceTrash.",
                as: PendingReplacedRemoteCleanup.self
            )) ?? []
            let pendingReplacedIDs = Set(pendingReplaceEntries.map(\.1.replacedRemoteID))
            let database = self.database
            let staging = self.media.staging

            struct UploadSlotResult: Sendable {
                let asset: AssetRecord
                let uploaded: RemoteDriveFile
                let sha256: String
                let bytes: Int64
                let matchedExisting: Bool
            }

            try await withThrowingTaskGroup(of: UploadSlotResult.self) { group in
                var nextIndex = 0
                let enqueue: (inout ThrowingTaskGroup<UploadSlotResult, Error>) -> Void = { grp in
                    guard nextIndex < pendingUploads.count else { return }
                    let item = pendingUploads[nextIndex]
                    nextIndex += 1
                    let parentChoices = listings[item.parent] ?? []
                    let short = String(item.asset.id.uuidString.prefix(8)).lowercased()
                    var taken = takenNamesByParent[item.parent] ?? []
                    let reservedName = Self.nextAvailableFileName(
                        preferred: item.asset.fileName,
                        shortID: short,
                        takenLowercasedNames: taken,
                        startIndex: 0
                    )
                    taken.insert(reservedName.lowercased())
                    takenNamesByParent[item.parent] = taken
                    let initialTaken = taken

                    grp.addTask {
                        let snapshot = try MediaPipeline.createDigestedSnapshot(from: item.localURL, in: snapshotDir)
                        defer { snapshot.cleanup() }
                        let name = item.asset.fileName
                        let ext = (name as NSString).pathExtension
                        let suffix = ext.isEmpty ? "" : "." + ext
                        let alternative = (name as NSString).deletingPathExtension + "-" + short + suffix

                        var matchedCandidate: RemoteDriveFile?
                        for choice in parentChoices where !choice.isFolder && !pendingReplacedIDs.contains(choice.id) {
                            guard choice.name.caseInsensitiveCompare(name) == .orderedSame
                                || choice.name.caseInsensitiveCompare(alternative) == .orderedSame else { continue }
                            if let remoteMD5 = choice.md5Checksum, !remoteMD5.isEmpty {
                                guard remoteMD5.caseInsensitiveCompare(snapshot.md5) == .orderedSame else { continue }
                            } else {
                                guard choice.size == snapshot.bytes && snapshot.bytes > 0 else { continue }
                                let remoteHash = try await Self.remoteFileHashStatic(
                                    fileID: choice.id,
                                    transport: transport,
                                    staging: staging
                                )
                                guard remoteHash == snapshot.sha256 else { continue }
                            }
                            guard try await database.asset(driveID: choice.id) == nil else { continue }
                            if claimedCandidateIDs.withLock({ $0.insert(choice.id).inserted }) {
                                matchedCandidate = choice
                                break
                            }
                        }

                        if let candidate = matchedCandidate {
                            return UploadSlotResult(
                                asset: item.asset,
                                uploaded: candidate,
                                sha256: snapshot.sha256,
                                bytes: snapshot.bytes,
                                matchedExisting: true
                            )
                        }

                        let uploaded = try await Self.uploadWithConflictRetry(
                            localURL: snapshot.url,
                            preferredName: item.asset.fileName,
                            reservedName: reservedName,
                            shortID: short,
                            mimeType: item.asset.mimeType,
                            parentID: item.parent,
                            initialTaken: initialTaken,
                            transport: transport
                        )
                        do {
                            try Self.verifyUploadedChecksum(
                                uploaded,
                                expectedMD5: snapshot.md5,
                                fileName: item.asset.fileName
                            )
                        } catch {
                            if Self.isRemoteIDCompatible(uploaded.id, with: transport) {
                                try? await Self.trashIfPresentStatic(uploaded.id, transport: transport)
                            }
                            throw error
                        }
                        return UploadSlotResult(
                            asset: item.asset,
                            uploaded: uploaded,
                            sha256: snapshot.sha256,
                            bytes: snapshot.bytes,
                            matchedExisting: false
                        )
                    }
                }

                for _ in 0..<min(uploadConcurrency, pendingUploads.count) {
                    enqueue(&group)
                }

                while let slot = try await group.next() {
                    enqueue(&group)
                    let deletedInFlight = try await bindUploadedAsset(
                        asset: slot.asset,
                        uploaded: slot.uploaded,
                        transport: transport,
                        uploadedDigest: (slot.sha256, slot.bytes)
                    )
                    projectedContentAssetIDs.insert(slot.asset.id)
                    if !deletedInFlight {
                        if !slot.matchedExisting {
                            listings[slot.uploaded.parents.first ?? layout.inbox, default: []].append(slot.uploaded)
                        }
                        movedFiles.append((slot.uploaded.id, slot.uploaded))
                    }
                    completed += 1
                    let uploadRatio = 0.62 + 0.19 * (Double(completed) / Double(max(1, totalWork)))
                    updateProgress(
                        phase: .uploading(completed: completed, total: totalWork),
                        detail: "上传：\(slot.asset.fileName)",
                        progress: uploadRatio
                    )
                }
            }
        }

        // Enforce strict content-projection invariant: any live `changedContent` asset that was neither
        // replaced nor uploaded (e.g. `remote == nil` with missing original, 404 moveJob, or stale ID)
        // must be withheld from `pushOps` so `touchesContent` ops are never acknowledged with 0 bytes uploaded.
        for id in changedContent
        where !projectedContentAssetIDs.contains(id) && !intentionallyLocalOnlyContentAssetIDs.contains(id) {
            if (try await database.asset(id: id)) != nil {
                unprojectedContentAssetIDs.insert(id)
            }
        }

        var compatibleRemovedFiles = removedFiles.filter { Self.isRemoteIDCompatible($0, with: transport) }
        if !compatibleRemovedFiles.isEmpty {
            _ = try await Self.runBounded(items: Array(compatibleRemovedFiles), maxConcurrent: apiConcurrency) { id -> String in
                try await Self.trashIfPresentStatic(id, transport: transport)
                return id
            }
        }
        if !pathDeletes.isEmpty {
            let deletedContentEntries: [(String, DeletedAssetFingerprint)] = (try? await database.states(
                withPrefix: "deleted.content.",
                as: DeletedAssetFingerprint.self
            )) ?? []
            let fallbackHashesByAssetID: [UUID: Set<String>] = Dictionary(
                grouping: deletedContentEntries.map(\.1),
                by: \.assetID
            ).mapValues { Set($0.map(\.sha256).filter { !$0.isEmpty }) }
            var keysToClear: [String] = []
            for item in pathDeletes {
                let remoteID = item.remoteID
                guard Self.isRemoteIDCompatible(remoteID, with: transport) else { continue }
                var expectedHashes = Set<String>()
                if let sha = item.explicitSHA256, !sha.isEmpty {
                    expectedHashes.insert(sha)
                }
                if let driveMarker = try? await database.state("deleted.drive." + remoteID, as: DeletedDriveMarker.self),
                   driveMarker.isActive,
                   let sha = driveMarker.sha256, !sha.isEmpty {
                    expectedHashes.insert(sha)
                }
                if let fallback = fallbackHashesByAssetID[item.assetID] {
                    expectedHashes.formUnion(fallback)
                }
                let liveBound = try await database.asset(driveID: remoteID)
                let occupiedByDifferentLiveAsset = liveBound.map { !expectedHashes.contains($0.contentHash) } ?? false
                if !occupiedByDifferentLiveAsset, !expectedHashes.isEmpty {
                    let trashedOrAbsent = try await Self.trashPathBoundRemoteFile(
                        remoteID: remoteID,
                        expectedSHA256s: expectedHashes,
                        transport: transport,
                        staging: media.staging
                    )
                    if trashedOrAbsent {
                        compatibleRemovedFiles.insert(remoteID)
                    }
                }
                if let stateKey = item.stateKey {
                    keysToClear.append(stateKey)
                }
                keysToClear.append("deleted.drive." + remoteID)
            }
            if !keysToClear.isEmpty {
                let toClear = keysToClear
                try? await database.transaction { store in
                    for key in toClear {
                        try store.setState(key, Optional<DeletedDriveMarker>.none)
                    }
                }
            }
        }
        let trashedFolders = try await Self.trashEmptyFoldersDeepestFirst(
            Array(removedFolders),
            inventoryFiles: currentInventoryFiles,
            transport: transport
        )
        return (compatibleRemovedFiles, trashedFolders, renamedPrefixes, movedFiles, unprojectedContentAssetIDs)
    }

    private struct ReplaceOriginalResult: Sendable {
        let uploaded: RemoteDriveFile
        /// Superseded remote ID to trash ONLY AFTER `pushOps` (primary) or `remoteAssets` persistence
        /// (secondary) has durably published `uploaded.id`. Always `nil` for in-place atomic path swaps.
        let deferredTrashRemoteID: String?
        /// Content SHA-256 of the superseded path at the moment of replacement, used by path-based
        /// transports to verify the old path still holds the superseded bytes before deferred deletion.
        let deferredTrashExpectedSHA256: String?
    }

    /// Replaces a remote original non-destructively:
    /// - Path-based transports (`MountedVolume`, `ICloudDrive`, `WebDAV`): stage `.charkle-replace-<uuid>.tmp`,
    ///   verify checksum/size, verify the target path was not concurrently overwritten by an unknown third version,
    ///   and atomically swap onto `remote.id` (zero disappearance window, preserving `driveFileID`).
    /// - ID-based transports (Google Drive, `InMemory`): upload a new object `id2` with a clean target name,
    ///   verify MD5 (on failure trash ONLY `id2` leaving `id1` intact), and return `id1` as `deferredTrashRemoteID`
    ///   so `id1` is trashed ONLY AFTER `pushOps` / secondary persistence publishes `id2`.
    private func replaceOriginal(
        _ asset: AssetRecord,
        snapshot: MediaPipeline.DigestedSnapshot,
        replacing remote: RemoteDriveFile,
        parent: String,
        transport: any DriveTransport,
        expectedOldSHA256: String? = nil
    ) async throws -> ReplaceOriginalResult {
        let shortID = String(asset.id.uuidString.lowercased().prefix(8))
        let safePreferred = DriveFiles.sanitizedFileName(asset.fileName)

        if Self.isPathBasedTransport(transport), let atomicTransport = transport as? any AtomicStagedReplaceTransport {
            let stagedName = ".charkle-replace-\(UUID().uuidString).tmp"
            let staged = try await transport.uploadFile(
                from: snapshot.url,
                name: stagedName,
                mimeType: asset.mimeType,
                parentID: parent,
                existingFileID: nil
            )
            do {
                try Self.verifyUploadedChecksum(
                    staged,
                    expectedMD5: snapshot.md5,
                    fileName: asset.fileName
                )
                if staged.md5Checksum == nil, let remoteSize = staged.size, remoteSize != snapshot.bytes {
                    throw DriveTransportError.invalidResponse(
                        "上传校验失败：「\(asset.fileName)」云端大小(\(remoteSize))与本地快照(\(snapshot.bytes))不一致，请重试同步。"
                    )
                }
            } catch {
                if Self.isRemoteIDCompatible(staged.id, with: transport) {
                    try? await Self.trashIfPresentStatic(staged.id, transport: transport)
                }
                throw error
            }

            let parentSiblings: [RemoteDriveFile]
            let remoteParent = remote.parents.first ?? parent
            let remoteSiblings: [RemoteDriveFile]
            do {
                parentSiblings = try await transport.listFiles(inFolderID: parent)
                remoteSiblings = (remoteParent == parent)
                    ? parentSiblings
                    : (try await transport.listFiles(inFolderID: remoteParent))
            } catch {
                if Self.isRemoteIDCompatible(staged.id, with: transport) {
                    try? await Self.trashIfPresentStatic(staged.id, transport: transport)
                }
                throw error
            }

            // Guard against overwriting an unknown concurrent third version written to `remote.id`.
            if let freshRemote = remoteSiblings.first(where: { $0.id == remote.id }) {
                let sizeChanged = remote.size != nil && freshRemote.size != nil && freshRemote.size != remote.size
                let md5Changed = remote.md5Checksum != nil && freshRemote.md5Checksum != nil
                    && freshRemote.md5Checksum?.caseInsensitiveCompare(remote.md5Checksum ?? "") != .orderedSame
                let mtimeChanged: Bool = if let oldM = remote.modifiedTime, let newM = freshRemote.modifiedTime {
                    abs(newM.timeIntervalSince(oldM)) > 0.001
                } else {
                    false
                }
                if sizeChanged || md5Changed || mtimeChanged {
                    let liveHash = try? await remoteFileHash(fileID: remote.id, transport: transport)
                    if liveHash == snapshot.sha256 {
                        if Self.isRemoteIDCompatible(staged.id, with: transport) {
                            try? await Self.trashIfPresentStatic(staged.id, transport: transport)
                        }
                        return ReplaceOriginalResult(
                            uploaded: freshRemote,
                            deferredTrashRemoteID: nil,
                            deferredTrashExpectedSHA256: nil
                        )
                    }
                    if Self.isRemoteIDCompatible(staged.id, with: transport) {
                        try? await Self.trashIfPresentStatic(staged.id, transport: transport)
                    }
                    throw DriveTransportError.invalidResponse(
                        "远端文件「\(asset.fileName)」在替换期间已被修改，已中止覆盖以保护远端内容，请重试同步。"
                    )
                } else if let expectedOldSHA256, !expectedOldSHA256.isEmpty {
                    let liveHash: String
                    do {
                        liveHash = try await remoteFileHash(fileID: remote.id, transport: transport)
                    } catch {
                        if Self.isRemoteIDCompatible(staged.id, with: transport) {
                            try? await Self.trashIfPresentStatic(staged.id, transport: transport)
                        }
                        throw error
                    }
                    if liveHash == snapshot.sha256 {
                        if Self.isRemoteIDCompatible(staged.id, with: transport) {
                            try? await Self.trashIfPresentStatic(staged.id, transport: transport)
                        }
                        return ReplaceOriginalResult(
                            uploaded: freshRemote,
                            deferredTrashRemoteID: nil,
                            deferredTrashExpectedSHA256: nil
                        )
                    }
                    if liveHash != expectedOldSHA256 {
                        if Self.isRemoteIDCompatible(staged.id, with: transport) {
                            try? await Self.trashIfPresentStatic(staged.id, transport: transport)
                        }
                        throw DriveTransportError.invalidResponse(
                            "远端文件「\(asset.fileName)」在替换期间已被修改，已中止覆盖以保护远端内容，请重试同步。"
                        )
                    }
                }
            }

            let takenExcludingOldAndStaged = Set(
                parentSiblings
                    .filter { $0.id != remote.id && $0.id != staged.id }
                    .map { $0.name.lowercased() }
            )
            let desiredName = Self.nextAvailableFileName(
                preferred: safePreferred,
                shortID: shortID,
                takenLowercasedNames: takenExcludingOldAndStaged,
                startIndex: 0
            )
            func normalizedSize(_ file: RemoteDriveFile) -> RemoteDriveFile {
                guard file.size == nil else { return file }
                return RemoteDriveFile(
                    id: file.id,
                    name: file.name,
                    mimeType: file.mimeType,
                    size: snapshot.bytes,
                    modifiedTime: file.modifiedTime,
                    md5Checksum: file.md5Checksum,
                    parents: file.parents,
                    trashed: file.trashed,
                    webViewLink: file.webViewLink,
                    thumbnailLink: file.thumbnailLink
                )
            }
            if remote.parents.first == parent && desiredName.caseInsensitiveCompare(remote.name) == .orderedSame {
                do {
                    var replaced = try await atomicTransport.replaceFileAtomically(
                        stagedFileID: staged.id,
                        toParentID: parent,
                        targetName: remote.name
                    )
                    if desiredName != remote.name {
                        // Case-only rename in the same directory (e.g. `foo.txt` -> `Foo.txt` on
                        // case-insensitive APFS): atomically overwrite `remote.name` first, then
                        // apply the case-only rename via `moveFile`.
                        replaced = try await transport.moveFile(
                            fileID: replaced.id,
                            fromParentID: parent,
                            toParentID: parent,
                            newName: desiredName
                        )
                    }
                    return ReplaceOriginalResult(
                        uploaded: normalizedSize(replaced),
                        deferredTrashRemoteID: nil,
                        deferredTrashExpectedSHA256: nil
                    )
                } catch {
                    if Self.isRemoteIDCompatible(staged.id, with: transport) {
                        try? await Self.trashIfPresentStatic(staged.id, transport: transport)
                    }
                    throw error
                }
            } else {
                // Cross-directory or different-filename replacement: capture the superseded path's
                // exact SHA-256 before swapping so deferred cleanup verifies the old path still holds
                // that superseded version and never deletes a new file C placed at the old path.
                let oldPathExpectedSHA256: String?
                if let expectedOldSHA256, !expectedOldSHA256.isEmpty {
                    oldPathExpectedSHA256 = expectedOldSHA256
                } else {
                    oldPathExpectedSHA256 = try? await remoteFileHash(fileID: remote.id, transport: transport)
                }
                do {
                    let moved = try await transport.moveFile(
                        fileID: staged.id,
                        fromParentID: parent,
                        toParentID: parent,
                        newName: desiredName
                    )
                    let oldToTrash = (moved.id != remote.id && Self.isRemoteIDCompatible(remote.id, with: transport))
                        ? remote.id : nil
                    return ReplaceOriginalResult(
                        uploaded: normalizedSize(moved),
                        deferredTrashRemoteID: oldToTrash,
                        deferredTrashExpectedSHA256: oldToTrash != nil ? oldPathExpectedSHA256 : nil
                    )
                } catch {
                    if Self.isRemoteIDCompatible(staged.id, with: transport) {
                        try? await Self.trashIfPresentStatic(staged.id, transport: transport)
                    }
                    throw error
                }
            }
        }

        // ID-based transport (Google Drive / InMemory): upload a new object with the clean target name
        // (same-directory duplicate names are permitted on ID-based drives), verify checksum, and defer
        // trashing `remote.id` until AFTER `pushOps` / secondary persistence publishes the new ID.
        let siblings = try await transport.listFiles(inFolderID: parent)
        let takenExcludingOld = Set(
            siblings
                .filter { $0.id != remote.id }
                .map { $0.name.lowercased() }
        )
        let desiredName = Self.nextAvailableFileName(
            preferred: safePreferred,
            shortID: shortID,
            takenLowercasedNames: takenExcludingOld,
            startIndex: 0
        )
        var initialTaken = takenExcludingOld
        initialTaken.insert(desiredName.lowercased())

        let staged = try await Self.uploadWithConflictRetry(
            localURL: snapshot.url,
            preferredName: safePreferred,
            reservedName: desiredName,
            shortID: shortID,
            mimeType: asset.mimeType,
            parentID: parent,
            initialTaken: initialTaken,
            transport: transport
        )
        do {
            try Self.verifyUploadedChecksum(
                staged,
                expectedMD5: snapshot.md5,
                fileName: asset.fileName
            )
        } catch {
            if Self.isRemoteIDCompatible(staged.id, with: transport) {
                try? await Self.trashIfPresentStatic(staged.id, transport: transport)
            }
            throw error
        }

        let finalFile: RemoteDriveFile
        if staged.name != desiredName {
            do {
                finalFile = try await transport.moveFile(
                    fileID: staged.id,
                    fromParentID: parent,
                    toParentID: parent,
                    newName: desiredName
                )
            } catch DriveTransportError.fileAlreadyExists {
                finalFile = staged
            }
        } else {
            finalFile = staged
        }

        let deferredOldID = (finalFile.id != remote.id && Self.isRemoteIDCompatible(remote.id, with: transport))
            ? remote.id : nil
        return ReplaceOriginalResult(
            uploaded: finalFile,
            deferredTrashRemoteID: deferredOldID,
            deferredTrashExpectedSHA256: nil
        )
    }

    @discardableResult
    private func bindUploadedAsset(
        asset: AssetRecord,
        uploaded: RemoteDriveFile,
        transport: any DriveTransport,
        renameCachedOriginal: Bool = false,
        uploadedDigest: (sha256: String, bytes: Int64)? = nil,
        pendingReplaceTrash: (scope: String, replacedRemoteID: String, expectedSHA256: String?)? = nil
    ) async throws -> Bool {
        let (deletedInFlight, cacheRenameError): (Bool, (any Error)?) = try await database.transaction { [media] store in
            guard var current = try store.asset(id: asset.id) else {
                // An in-flight deletion must trash the uploaded original and prevent resurrection.
                try store.setState(
                    "deleted.drive." + uploaded.id,
                    DeletedDriveMarker(
                        sha256: uploadedDigest?.sha256 ?? asset.contentHash,
                        fileSizeBytes: uploadedDigest?.bytes ?? asset.fileSizeBytes
                    )
                )
                try store.record(.deleteAsset(asset.id, driveID: uploaded.id))
                return (true, nil)
            }
            let before = current
            current.driveFileID = uploaded.id
            if let uploadedDigest, current.contentHash == asset.contentHash {
                current.contentHash = uploadedDigest.sha256
                current.fileSizeBytes = uploadedDigest.bytes
            }
            if current.fileName == asset.fileName {
                current.fileName = renameCachedOriginal ? Self.originalName(uploaded) : uploaded.name
            }
            if let pendingReplaceTrash, pendingReplaceTrash.replacedRemoteID != uploaded.id {
                try store.setState(
                    pendingReplaceTrash.scope + ".pendingReplaceTrash." + pendingReplaceTrash.replacedRemoteID,
                    PendingReplacedRemoteCleanup(
                        assetID: asset.id,
                        replacedRemoteID: pendingReplaceTrash.replacedRemoteID,
                        replacementRemoteID: uploaded.id,
                        expectedSHA256: pendingReplaceTrash.expectedSHA256
                    )
                )
            }
            guard current != before else { return (false, nil) }
            var cacheRenameError: (any Error)?
            if renameCachedOriginal, current.fileName != before.fileName {
                do {
                    try media.renameCachedOriginal(from: before, to: current)
                } catch {
                    // Keep the new remote identity and old local name so another push can retry.
                    current.fileName = before.fileName
                    cacheRenameError = error
                }
            }
            _ = try store.saveAssetLocally(current, projectLocation: false)
            return (false, cacheRenameError)
        }
        if deletedInFlight, Self.isRemoteIDCompatible(uploaded.id, with: transport) {
            try? await Self.trashIfPresentStatic(uploaded.id, transport: transport)
        }
        if let cacheRenameError { throw cacheRenameError }
        return deletedInFlight
    }

    private nonisolated static func verifyUploadedChecksum(
        _ uploaded: RemoteDriveFile,
        expectedMD5: String,
        fileName: String
    ) throws {
        if let remoteMD5 = uploaded.md5Checksum, !remoteMD5.isEmpty,
           remoteMD5.caseInsensitiveCompare(expectedMD5) != .orderedSame {
            throw DriveTransportError.invalidResponse(
                "上传校验失败：「\(fileName)」云端校验值与本地快照不一致，请重试同步。"
            )
        }
    }

    private nonisolated static func uploadWithConflictRetry(
        localURL: URL,
        preferredName: String,
        reservedName: String,
        shortID: String,
        mimeType: String,
        parentID: String,
        initialTaken: Set<String>,
        transport: any DriveTransport
    ) async throws -> RemoteDriveFile {
        var takenNames = initialTaken
        for attempt in 0..<8 {
            let remoteName = attempt == 0
                ? reservedName
                : Self.nextAvailableFileName(
                    preferred: preferredName,
                    shortID: shortID,
                    takenLowercasedNames: takenNames,
                    startIndex: attempt
                )
            do {
                return try await transport.uploadFile(
                    from: localURL,
                    name: remoteName,
                    mimeType: mimeType,
                    parentID: parentID,
                    existingFileID: nil
                )
            } catch DriveTransportError.fileAlreadyExists {
                takenNames.insert(remoteName.lowercased())
                let fresh = try await transport.listFiles(inFolderID: parentID)
                for item in fresh { takenNames.insert(item.name.lowercased()) }
            }
        }
        throw DriveTransportError.fileAlreadyExists(preferredName)
    }

    private func resolveFolder(
        _ id: UUID,
        layout: Layout,
        transport: any DriveTransport,
        inventoryFiles: inout [String: RemoteDriveFile],
        path: Set<UUID>,
        resolved: inout [UUID: String],
        renamedPrefixes: inout [(old: String, new: String)]
    ) async throws -> String {
        if let result = resolved[id] { return result }
        guard !path.contains(id) else { throw DriveTransportError.invalidResponse("Folder hierarchy contains a cycle.") }
        guard let initialFolder = try await database.folder(id: id) else { return layout.inbox }
        let parent = if let parentID = initialFolder.parentID {
            try await resolveFolder(
                parentID,
                layout: layout,
                transport: transport,
                inventoryFiles: &inventoryFiles,
                path: path.union([id]),
                resolved: &resolved,
                renamedPrefixes: &renamedPrefixes
            )
        } else { layout.root }
        // Re-fetch after resolving parent because a path-based ancestor rename cascades `driveFolderID`
        // in SQLite and updates `inventoryFiles` in place.
        guard let folder = try await database.folder(id: id) else { return layout.inbox }
        let result: RemoteDriveFile
        var movedFromKnown: String?
        if let known = folder.driveFolderID,
           Self.isRemoteIDWithinTargetRoot(known, layoutRoot: layout.root, transport: transport),
           inventoryFiles[known] != nil {
            do {
                result = try await transport.moveFile(fileID: known, fromParentID: nil, toParentID: parent, newName: folder.name)
                if result.id != known {
                    movedFromKnown = known
                }
            } catch DriveTransportError.fileNotFound {
                result = try await transport.findOrCreateFolder(named: folder.name, parentID: parent)
            } catch DriveTransportError.httpError(statusCode: 404, message: _) {
                result = try await transport.findOrCreateFolder(named: folder.name, parentID: parent)
            }
        } else {
            result = try await transport.findOrCreateFolder(named: folder.name, parentID: parent)
        }
        let isPathBasedTransport = Self.isPathBasedTransport(transport)
        let renamedPrefix: (old: String, new: String)? = isPathBasedTransport ? movedFromKnown.map { ($0, result.id) } : nil
        try await database.transaction { store in
            if var current = try store.folder(id: id), current.driveFolderID != result.id {
                current.driveFolderID = result.id
                if !result.id.hasPrefix("mounted-") { try store.record(.folder(current), projectLocation: false) }
                try store.put(current)
            }
            if let prefix = renamedPrefix {
                let oldSlash = prefix.old + "/"
                let newSlash = prefix.new + "/"
                for var descendant in try store.fetchFolders() where descendant.id != id {
                    guard let existingID = descendant.driveFolderID, existingID.hasPrefix(oldSlash) else { continue }
                    let newDescendantID = newSlash + existingID.dropFirst(oldSlash.count)
                    descendant.driveFolderID = newDescendantID
                    if !newDescendantID.hasPrefix("mounted-") {
                        try store.record(.folder(descendant), projectLocation: false)
                    }
                    try store.put(descendant)
                }
                for var childAsset in try store.fetchAssets(matching: FilterCriteria(includeTrashed: true)) {
                    guard let existingID = childAsset.driveFileID, existingID.hasPrefix(oldSlash) else { continue }
                    let newAssetRemoteID = newSlash + existingID.dropFirst(oldSlash.count)
                    childAsset.driveFileID = newAssetRemoteID
                    if newAssetRemoteID.hasPrefix("mounted-") {
                        try store.put(childAsset)
                    } else if try !store.isTombstoned("asset", id: childAsset.id) {
                        _ = try store.saveAssetLocally(childAsset, projectLocation: false)
                    }
                }
            }
        }
        if let renamedPrefix {
            renamedPrefixes.append(renamedPrefix)
            inventoryFiles = Self.applyingRenamedPrefixes([renamedPrefix], to: inventoryFiles)
        }
        resolved[id] = result.id
        return result.id
    }

    private func remoteFileMatchesHash(
        fileID: String,
        expectedSHA256: String,
        transport: any DriveTransport
    ) async throws -> Bool {
        try await remoteFileHash(fileID: fileID, transport: transport) == expectedSHA256
    }

    private func remoteFileHash(fileID: String, transport: any DriveTransport) async throws -> String {
        try await Self.remoteFileHashStatic(fileID: fileID, transport: transport, staging: media.staging)
    }

    private nonisolated static func remoteFileHashStatic(
        fileID: String,
        transport: any DriveTransport,
        staging: URL
    ) async throws -> String {
        let probe = staging.appending(path: "verify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: probe) }
        try await transport.downloadFile(fileID: fileID, to: probe)
        return try MediaPipeline.digests(probe).sha256
    }

    /// Re-verifies fresh remote metadata (and live SHA-256 on transports without `md5Checksum`)
    /// immediately before trashing a content-tombstone candidate so a concurrent overwrite between
    /// initial verification and trash never destroys new bytes. Returns `true` if trashed/absent,
    /// `false` if the remote object changed concurrently and must be preserved.
    private nonisolated static func trashContentVerifiedRemoteFile(
        _ candidate: ContentVerifiedTrashCandidate,
        transport: any DriveTransport,
        staging: URL
    ) async throws -> Bool {
        let file = candidate.file
        var verifiedFreshMD5 = false
        if let parentID = file.parents.first, !parentID.isEmpty {
            let siblings: [RemoteDriveFile]
            do {
                siblings = try await transport.listFiles(inFolderID: parentID)
            } catch DriveTransportError.fileNotFound {
                return true
            } catch DriveTransportError.httpError(statusCode: 404, message: _) {
                return true
            }
            guard let fresh = siblings.first(where: { $0.id == file.id }) else {
                // Either already gone or moved concurrently; never blindly trash by ID.
                return false
            }
            if let expectedMD5 = candidate.expectedMD5, !expectedMD5.isEmpty {
                if let freshMD5 = fresh.md5Checksum, !freshMD5.isEmpty {
                    guard freshMD5.caseInsensitiveCompare(expectedMD5) == .orderedSame else { return false }
                    verifiedFreshMD5 = true
                }
            } else if let priorMD5 = file.md5Checksum, !priorMD5.isEmpty,
                      let freshMD5 = fresh.md5Checksum, !freshMD5.isEmpty {
                guard freshMD5.caseInsensitiveCompare(priorMD5) == .orderedSame else { return false }
                verifiedFreshMD5 = true
            }
            if let priorSize = file.size, let freshSize = fresh.size, priorSize != freshSize {
                return false
            }
            if let priorMod = file.modifiedTime, let freshMod = fresh.modifiedTime, priorMod != freshMod {
                return false
            }
        }
        if !verifiedFreshMD5 {
            let liveHash: String
            do {
                liveHash = try await remoteFileHashStatic(fileID: file.id, transport: transport, staging: staging)
            } catch DriveTransportError.fileNotFound {
                return true
            } catch DriveTransportError.httpError(statusCode: 404, message: _) {
                return true
            }
            guard liveHash == candidate.expectedSHA256 else { return false }
        }
        try await trashIfPresentStatic(file.id, transport: transport)
        return true
    }

    /// Verifies that a path-addressed remote entry (`mounted-path:`, etc.) still matches one of the
    /// deleted content SHA-256 digests immediately before trashing it. Returns `true` if trashed or
    /// already absent, `false` if a brand-new file now occupies that path.
    private nonisolated static func trashPathBoundRemoteFile(
        remoteID: String,
        expectedSHA256s: Set<String>,
        transport: any DriveTransport,
        staging: URL
    ) async throws -> Bool {
        let liveHash: String
        do {
            liveHash = try await remoteFileHashStatic(fileID: remoteID, transport: transport, staging: staging)
        } catch DriveTransportError.fileNotFound {
            return true
        } catch DriveTransportError.httpError(statusCode: 404, message: _) {
            return true
        }
        guard expectedSHA256s.contains(liveHash) else { return false }
        try await trashIfPresentStatic(remoteID, transport: transport)
        return true
    }

    private static func nextAvailableFileName(
        preferred: String,
        shortID: String,
        takenLowercasedNames: Set<String>,
        startIndex: Int
    ) -> String {
        let stem = (preferred as NSString).deletingPathExtension
        let ext = (preferred as NSString).pathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        if startIndex == 0 && !takenLowercasedNames.contains(preferred.lowercased()) {
            return preferred
        }
        func addingSuffix(_ collisionSuffix: String) -> String {
            var remaining = 255 - collisionSuffix.utf8.count - suffix.utf8.count
            let boundedStem = stem.prefix { character in
                remaining -= String(character).utf8.count
                return remaining >= 0
            }
            return boundedStem + collisionSuffix + suffix
        }
        let firstAlt = addingSuffix("-" + shortID)
        if startIndex <= 1 && !takenLowercasedNames.contains(firstAlt.lowercased()) {
            return firstAlt
        }
        var counter = max(2, startIndex)
        while counter < 10_000 {
            let candidate = addingSuffix("-\(shortID)-\(counter)")
            if !takenLowercasedNames.contains(candidate.lowercased()) {
                return candidate
            }
            counter += 1
        }
        return addingSuffix("-" + UUID().uuidString.prefix(8).lowercased())
    }
}

private extension AssetRecord {
    mutating func foldRemote(fileID: String, folderID: UUID?, kind: MediaKind, mime: String, hash: String, size: Int64) {
        driveFileID = fileID
        self.folderID = folderID
        if mediaKind != .webBookmark { mediaKind = kind }
        mimeType = mime
        contentHash = hash
        fileSizeBytes = size
    }
}

private extension Optional {
    func mapAsync<T>(_ transform: (Wrapped) async throws -> T) async rethrows -> T? {
        guard let value = self else { return nil }
        return try await transform(value)
    }
}
