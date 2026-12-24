import Foundation

nonisolated struct SyncStamp: Codable, Hashable, Comparable, Sendable {
    let time: Int64
    let device: String

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.time, lhs.device) < (rhs.time, rhs.device)
    }
}

nonisolated struct SyncOperation: Codable, Sendable {
    enum Change: Codable, Sendable {
        case asset(AssetChanges)
        case board(BoardChanges)
        case folder(FolderRecord)
        case deleteAsset(UUID, driveID: String?)
        case deleteBoard(UUID)
        case deleteFolder(UUID, driveID: String?)
        case vector(UUID, AssetVector)
    }

    let stamp: SyncStamp
    let change: Change
    var projectLocation: Bool? = nil
}

nonisolated struct AssetChanges: Codable, Sendable {
    let id: UUID
    let fields: [String: Data]
    let tagsAdded: [String]
    let tagsRemoved: [String]
    let videoClipAnnotations: CollectionChanges<VideoClipAnnotation>?

    init(_ value: AssetRecord, diff previous: AssetRecord?) throws {
        id = value.id
        fields = try SyncFields.diff(value, previous, excluding: Self.excluded)
        videoClipAnnotations = fields["richMetadata"] != nil
            ? CollectionChanges(value.videoClipAnnotations, diff: previous?.videoClipAnnotations ?? [])
            : nil
        let old = tagMap(previous?.tags ?? [])
        let new = tagMap(value.tags)
        tagsAdded = new.keys.sorted().compactMap { old[$0] == new[$0] ? nil : new[$0] }
        tagsRemoved = old.keys.sorted().filter { new[$0] == nil }
    }

    static let excluded: Set<String> = [
        "id", "tags", "isLocalOriginalCached", "linkedOriginalPath", "updatedAt", "updatedHLC"
    ]
    var isEmpty: Bool { fields.isEmpty && tagsAdded.isEmpty && tagsRemoved.isEmpty }
    var touchesLocation: Bool { fields.keys.contains("folderID") || fields.keys.contains("fileName") }
    var touchesContent: Bool { fields["contentHash"] != nil }
}

nonisolated struct BoardChanges: Codable, Sendable {
    let id: UUID
    let fields: [String: Data]
    let nodes: CollectionChanges<BoardNode>
    let connectors: CollectionChanges<BoardConnector>
    let strokes: CollectionChanges<InkStroke>

    init(_ value: MoodboardDocument, diff previous: MoodboardDocument?) throws {
        id = value.id
        fields = try SyncFields.diff(value, previous, excluding: Self.excluded)
        nodes = CollectionChanges(value.nodes, diff: previous?.nodes ?? [])
        connectors = CollectionChanges(value.connectors, diff: previous?.connectors ?? [])
        strokes = CollectionChanges(value.inkStrokes, diff: previous?.inkStrokes ?? [])
    }

    static let localOnly: Set<String> = ["viewportCenter", "viewportZoom"]
    static let excluded = localOnly.union(["id", "nodes", "connectors", "inkStrokes", "updatedAt", "updatedHLC"])
    var isEmpty: Bool { fields.isEmpty && nodes.isEmpty && connectors.isEmpty && strokes.isEmpty }
}

nonisolated struct CollectionChanges<Element: Codable & Hashable & Identifiable & Sendable>: Codable, Sendable where Element.ID: Codable & Comparable & Sendable {
    let updated: [Element]
    let removed: [Element.ID]

    init(_ values: [Element], diff previous: [Element]) {
        let before = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let after = Dictionary(values.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        updated = after.values.filter { before[$0.id] != $0 }.sorted { $0.id < $1.id }
        removed = before.keys.filter { after[$0] == nil }.sorted()
    }

    var isEmpty: Bool { updated.isEmpty && removed.isEmpty }

    func apply(to values: [Element], component: String, stamp: SyncStamp, clocks: inout SyncClocks) -> [Element] {
        var indexed = Dictionary(values.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for id in removed where clocks.accept(stamp, key: component + String(describing: id)) { indexed.removeValue(forKey: id) }
        for item in updated where clocks.accept(stamp, key: component + String(describing: item.id)) { indexed[item.id] = item }
        return indexed.values.sorted { $0.id < $1.id }
    }
}

struct DeletedAssetFingerprint: Codable, Hashable, Sendable {
    let assetID: UUID
    let sha256: String
    let md5: String?
    let fileName: String
    let deletedAt: Date
}

/// Content-bound tombstone for `deleted.drive.<remoteID>` entries. Decodes legacy boolean `true`/`false`
/// values seamlessly so existing databases remain compatible (without failing prefix scans on `false`)
/// while path-based transports can verify that a remote path still holds the deleted content before removing it.
struct DeletedDriveMarker: Codable, Hashable, Sendable {
    let sha256: String?
    let fileSizeBytes: Int64?
    let deletedAt: Date?
    let isActive: Bool

    init(
        sha256: String? = nil,
        fileSizeBytes: Int64? = nil,
        deletedAt: Date? = Date(),
        isActive: Bool = true
    ) {
        self.sha256 = sha256?.isEmpty == false ? sha256 : nil
        self.fileSizeBytes = fileSizeBytes.flatMap { $0 > 0 ? $0 : nil }
        self.deletedAt = deletedAt
        self.isActive = isActive
    }

    private enum CodingKeys: String, CodingKey {
        case sha256
        case fileSizeBytes
        case deletedAt
        case isActive
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let flag = try? single.decode(Bool.self) {
            self.sha256 = nil
            self.fileSizeBytes = nil
            self.deletedAt = nil
            self.isActive = flag
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawSHA = try c.decodeIfPresent(String.self, forKey: .sha256)
        self.sha256 = rawSHA?.isEmpty == false ? rawSHA : nil
        let rawSize = try c.decodeIfPresent(Int64.self, forKey: .fileSizeBytes)
        self.fileSizeBytes = rawSize.flatMap { $0 > 0 ? $0 : nil }
        self.deletedAt = try c.decodeIfPresent(Date.self, forKey: .deletedAt)
        self.isActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(sha256, forKey: .sha256)
        try c.encodeIfPresent(fileSizeBytes, forKey: .fileSizeBytes)
        try c.encodeIfPresent(deletedAt, forKey: .deletedAt)
        if !isActive {
            try c.encode(false, forKey: .isActive)
        }
    }
}

/// Durable tracker for a superseded remote file ID during non-destructive ID-based replacement.
/// Kept in SQLite from the moment the new `replacementRemoteID` is bound until AFTER `pushOps`
/// (or secondary replica persistence) publishes it, so peers never see the old ID vanish first and
/// an interrupted sync never re-discovers the superseded file as a duplicate.
struct PendingReplacedRemoteCleanup: Codable, Hashable, Sendable {
    let assetID: UUID
    let replacedRemoteID: String
    let replacementRemoteID: String
    let expectedSHA256: String?

    init(
        assetID: UUID,
        replacedRemoteID: String,
        replacementRemoteID: String,
        expectedSHA256: String? = nil
    ) {
        self.assetID = assetID
        self.replacedRemoteID = replacedRemoteID
        self.replacementRemoteID = replacementRemoteID
        self.expectedSHA256 = expectedSHA256?.isEmpty == false ? expectedSHA256 : nil
    }
}

/// Durable tracker for a superseded remote file ID on a secondary backend replica.
/// Decodes legacy plain-string IDs seamlessly while carrying optional `expectedSHA256`
/// so path-based secondary backends verify content before trashing superseded paths.
struct PendingSecondaryReplacedRemoteCleanup: Codable, Hashable, Sendable {
    let remoteID: String
    let expectedSHA256: String?

    init(remoteID: String, expectedSHA256: String? = nil) {
        self.remoteID = remoteID
        self.expectedSHA256 = expectedSHA256?.isEmpty == false ? expectedSHA256 : nil
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let legacyID = try? single.decode(String.self) {
            self.remoteID = legacyID
            self.expectedSHA256 = nil
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.remoteID = try c.decode(String.self, forKey: .remoteID)
        let rawSHA = try c.decodeIfPresent(String.self, forKey: .expectedSHA256)
        self.expectedSHA256 = rawSHA?.isEmpty == false ? rawSHA : nil
    }
}

/// Content-bound local delete target for `local.delete.asset.<uuid>` entries on `MountedVolumeTransport`.
/// Decodes legacy plain-string path values for backwards compatibility.
struct LocalMountedDeleteTarget: Codable, Hashable, Sendable {
    let remoteID: String
    let sha256: String?
    let fileSizeBytes: Int64?

    init(remoteID: String, sha256: String? = nil, fileSizeBytes: Int64? = nil) {
        self.remoteID = remoteID
        self.sha256 = sha256?.isEmpty == false ? sha256 : nil
        self.fileSizeBytes = fileSizeBytes.flatMap { $0 > 0 ? $0 : nil }
    }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let legacyPath = try? single.decode(String.self) {
            self.remoteID = legacyPath
            self.sha256 = nil
            self.fileSizeBytes = nil
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.remoteID = try c.decode(String.self, forKey: .remoteID)
        let rawSHA = try c.decodeIfPresent(String.self, forKey: .sha256)
        self.sha256 = rawSHA?.isEmpty == false ? rawSHA : nil
        let rawSize = try c.decodeIfPresent(Int64.self, forKey: .fileSizeBytes)
        self.fileSizeBytes = rawSize.flatMap { $0 > 0 ? $0 : nil }
    }
}

struct DeletedFolderFingerprint: Codable, Hashable, Sendable {
    let folderID: UUID
    let normalizedPath: String
    let deletedAt: Date
}

nonisolated struct SyncClocks: Codable, Sendable {
    private var clocks: [String: SyncStamp] = [:]

    mutating func accept(_ stamp: SyncStamp, key: String) -> Bool {
        if let current = clocks[key], current >= stamp { return false }
        clocks[key] = stamp
        return true
    }

    func contains(_ key: String) -> Bool { clocks[key] != nil }

    var deleted: Bool { contains("deleted") }
}

nonisolated enum SyncFields {
    private static let jsonOptions: JSONSerialization.WritingOptions = [.fragmentsAllowed, .sortedKeys]

    private static func isIdenticalJSONScalar(_ lhs: Any, _ rhs: Any) -> Bool {
        if let ls = lhs as? NSString, let rs = rhs as? NSString {
            return ls.isEqual(to: rs as String)
        }
        if lhs is NSNull && rhs is NSNull {
            return true
        }
        if let ln = lhs as? NSNumber, let rn = rhs as? NSNumber {
            // Distinguish CFBoolean from numeric 0/1 before checking NSNumber equality.
            guard CFGetTypeID(ln) == CFGetTypeID(rn) else { return false }
            return ln.isEqual(to: rn)
        }
        return false
    }

    static func diff<T: Encodable>(_ value: T, _ previous: T?, excluding: Set<String>) throws -> [String: Data] {
        let fields = try object(value)
        let old: [String: Any] = if let previous { try object(previous) } else { [:] }
        var changes: [String: Data] = [:]
        changes.reserveCapacity(fields.count)
        let allKeys: Set<String> = old.isEmpty ? Set(fields.keys) : Set(fields.keys).union(old.keys)
        for key in allKeys where !excluding.contains(key) {
            let rawNew = fields[key]
            let rawOld = old[key]
            if let rawNew, let rawOld, isIdenticalJSONScalar(rawNew, rawOld) {
                continue
            }
            let newValue = try JSONSerialization.data(withJSONObject: rawNew ?? NSNull(), options: jsonOptions)
            let oldValue = try rawOld.map { try JSONSerialization.data(withJSONObject: $0, options: jsonOptions) }
            if newValue != oldValue { changes[key] = newValue }
        }
        return changes
    }

    static func merge<T: Codable>(_ delta: [String: Data], into original: T, excluding: Set<String>,
                                   stamp: SyncStamp, clocks: inout SyncClocks) throws -> T {
        var fields = try object(original)
        for (field, data) in delta where !excluding.contains(field) && clocks.accept(stamp, key: "field:" + field) {
            let value = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            fields[field] = value is NSNull ? nil : value
        }
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private static func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DriveTransportError.invalidResponse("Invalid sync payload.")
        }
        return fields
    }
}

nonisolated func tagMap(_ tags: [String]) -> [String: String] {
    var result: [String: String] = [:]
    for tag in tags {
        let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = SearchText.normalize(clean)
        if !key.isEmpty { result[key] = clean }
    }
    return result
}

private nonisolated struct LocalAssetApplyOverrides: Sendable {
    let isLocalOriginalCached: Bool
    let linkedOriginalPath: String?
    let driveFileID: String?
}

extension LibraryDatabase {
    func deviceID() throws -> String {
        try cachedDeviceIdentifier()
    }

    func record(_ change: SyncOperation.Change, projectLocation: Bool = true) throws {
        try record(change, projectLocation: projectLocation, localAssetOverrides: nil)
    }

    private func record(
        _ change: SyncOperation.Change,
        projectLocation: Bool,
        localAssetOverrides: LocalAssetApplyOverrides?
    ) throws {
        let previous: Int64 = try state("hlc") ?? 0
        let now = Int64(Date().timeIntervalSince1970 * 1_000) * 1_024
        let stamp = SyncStamp(time: max(now, previous + 1), device: try deviceID())
        let op = SyncOperation(stamp: stamp, change: change, projectLocation: projectLocation ? nil : false)
        try apply(op, localAssetOverrides: localAssetOverrides)
        try appendOp(op)
    }

    func saveAssetLocally(_ value: AssetRecord, projectLocation: Bool = true) throws -> AssetRecord {
        guard try !isTombstoned("asset", id: value.id) else {
            throw DriveTransportError.fileNotFound(value.id.uuidString)
        }
        let existing = try asset(id: value.id)
        var asset = value
        let pendingConflictOpKey = "pending.conflictOp." + value.id.uuidString
        let isDeferredConflictCreation = (try state(pendingConflictOpKey, as: Bool.self)) == true
        if isDeferredConflictCreation && !projectLocation {
            // Preserve `pending.conflictOp.<id>` when background metadata/EXIF enrichment updates
            // the local row before the initial `projectLocation: true` creation op is emitted.
            try put(value)
            return value
        }
        var prior = isDeferredConflictCreation ? nil : existing
        // Inodes identify files within one mounted filesystem view.
        if asset.driveFileID?.hasPrefix("mounted-") == true { asset.driveFileID = prior?.driveFileID }
        if prior?.driveFileID?.hasPrefix("mounted-") == true {
            prior?.driveFileID = nil
            if asset.driveFileID?.hasPrefix("mounted-") == true { asset.driveFileID = nil }
        }
        let delta = try AssetChanges(asset, diff: prior)
        let overrides = LocalAssetApplyOverrides(
            isLocalOriginalCached: value.isLocalOriginalCached,
            linkedOriginalPath: value.linkedOriginalPath,
            driveFileID: value.driveFileID
        )
        if !delta.isEmpty {
            try record(.asset(delta), projectLocation: projectLocation, localAssetOverrides: overrides)
        }
        if isDeferredConflictCreation {
            try setState(pendingConflictOpKey, Optional<Bool>.none)
        }
        var saved = try self.asset(id: value.id) ?? value
        let needsLocalMetadataWrite = (delta.isEmpty && existing == nil)
            || saved.isLocalOriginalCached != value.isLocalOriginalCached
            || saved.linkedOriginalPath != value.linkedOriginalPath
            || saved.driveFileID != value.driveFileID
        if needsLocalMetadataWrite {
            saved.isLocalOriginalCached = value.isLocalOriginalCached
            saved.linkedOriginalPath = value.linkedOriginalPath
            saved.driveFileID = value.driveFileID
            try put(saved)
        }
        return saved
    }

    func saveBoardLocally(_ board: MoodboardDocument) throws -> MoodboardDocument {
        guard try !isTombstoned("board", id: board.id) else {
            throw DriveTransportError.fileNotFound(board.id.uuidString)
        }
        let delta = try BoardChanges(board, diff: self.board(id: board.id))
        if !delta.isEmpty { try record(.board(delta)) }
        var stored = try self.board(id: board.id) ?? board
        if stored.viewportCenter != board.viewportCenter || stored.viewportZoom != board.viewportZoom {
            stored.viewportCenter = board.viewportCenter
            stored.viewportZoom = board.viewportZoom
            try put(stored)
        }
        return stored
    }

    /// Rebuilds the sync operation queue cleanly from the authoritative local library state when
    /// migrating between storage backends (e.g. Local Folder <-> Google Drive <-> WebDAV) or changing root path.
    func requeueLibraryForBackendMigration(
        syncThumbnails: Bool,
        syncEmbeddings: Bool
    ) throws -> (assets: Int, folders: Int, boards: Int) {
        // Clear old backend sync state and stale remote bindings
        try clearMigrationSyncState()

        // Re-queue folders in parent-before-child topological order
        let existingFolders = try fetchFolders()
        let folderByID = Dictionary(uniqueKeysWithValues: existingFolders.map { ($0.id, $0) })
        var orderedFolders: [FolderRecord] = []
        var visited = Set<UUID>()
        func visitFolder(_ f: FolderRecord) {
            guard visited.insert(f.id).inserted else { return }
            if let parentID = f.parentID, let parent = folderByID[parentID] {
                visitFolder(parent)
            }
            orderedFolders.append(f)
        }
        for f in existingFolders { visitFolder(f) }

        for var folder in orderedFolders {
            folder.driveFolderID = nil
            try put(folder)
            try record(.folder(folder))
        }

        // Clear stale old-backend remote IDs on trashed assets too so restoring from Trash later
        // never attempts to fetch an ID belonging to the retired storage backend.
        let trashedAssets = try fetchAssets(matching: FilterCriteria(onlyTrashed: true))
        for var trashed in trashedAssets where trashed.driveFileID != nil {
            trashed.driveFileID = nil
            try put(trashed)
        }

        // Re-queue all non-trashed assets with clean unbound remote IDs
        let allAssets = try fetchAssets(matching: FilterCriteria(includeTrashed: false))
        let allVectors = try vectors()
        for var asset in allAssets {
            asset.driveFileID = nil
            try put(asset)
            let delta = try AssetChanges(asset, diff: nil)
            if !delta.isEmpty {
                try record(.asset(delta))
            }
            if syncThumbnails {
                try markProjection("thumbnails", id: asset.id)
            }
            if syncEmbeddings, let vector = allVectors[asset.id] {
                try record(.vector(asset.id, vector))
            }
        }

        // Re-queue all moodboards
        let allBoards = try fetchBoards()
        for board in allBoards {
            let delta = try BoardChanges(board, diff: nil)
            if !delta.isEmpty {
                try record(.board(delta))
            }
            try markProjection("boards", id: board.id)
        }

        return (allAssets.count, orderedFolders.count, allBoards.count)
    }

    func apply(_ op: SyncOperation) throws {
        try apply(op, localAssetOverrides: nil)
    }

    private func apply(_ op: SyncOperation, localAssetOverrides: LocalAssetApplyOverrides?) throws {
        let stamp = op.stamp
        guard stamp.time > 0, stamp.time < Int64.max - 1 else {
            throw DriveTransportError.invalidResponse("Invalid sync clock.")
        }
        let observed: Int64 = try state("hlc") ?? 0
        if observed < stamp.time { try setState("hlc", stamp.time) }
        let date = Date(timeIntervalSince1970: Double(stamp.time / 1_024) / 1_000)
        switch op.change {
        case .asset(let delta):
            let key = "clock.asset." + delta.id.uuidString
            var clocks: SyncClocks = try state(key) ?? SyncClocks()
            if clocks.deleted {
                // Even when a delete op arrived before an older create/bind op from another device,
                // harvest its driveFileID and contentHash so reconciliation never resurrects a deleted file.
                let harvestedHash = Self.decodeNonEmptyStringField(delta.fields["contentHash"])
                let harvestedSize: Int64? = delta.fields["fileSizeBytes"].flatMap {
                    try? JSONDecoder().decode(Int64.self, from: $0)
                }
                if let driveID = Self.decodeNonEmptyStringField(delta.fields["driveFileID"]) {
                    try setState(
                        "deleted.drive." + driveID,
                        DeletedDriveMarker(sha256: harvestedHash, fileSizeBytes: harvestedSize, deletedAt: date)
                    )
                }
                if let hash = harvestedHash,
                   try state("deleted.content." + hash, as: DeletedAssetFingerprint.self) == nil {
                    let deletedName = Self.decodeNonEmptyStringField(delta.fields["fileName"]) ?? ""
                    let fp = DeletedAssetFingerprint(
                        assetID: delta.id,
                        sha256: hash,
                        md5: nil,
                        fileName: deletedName,
                        deletedAt: date
                    )
                    try setState("deleted.content." + hash, fp)
                }
                return
            }
            let current = try asset(id: delta.id) ?? AssetRecord(
                id: delta.id, title: "", fileName: "", isLocalOriginalCached: false, createdAt: date, updatedAt: date
            )
            let excluded = current.driveFileID?.hasPrefix("mounted-") == true
                ? AssetChanges.excluded.union(["driveFileID"]) : AssetChanges.excluded
            var merged = try SyncFields.merge(delta.fields, into: current, excluding: excluded,
                                              stamp: stamp, clocks: &clocks)
            let clipKey = "videoClipAnnotations:"
            let legacyClips = merged.videoClipAnnotations
            if let changes = delta.videoClipAnnotations {
                if !changes.isEmpty { _ = clocks.accept(stamp, key: clipKey) }
                let clips = changes.apply(to: current.videoClipAnnotations, component: clipKey, stamp: stamp, clocks: &clocks)
                if !clips.isEmpty || merged.richMetadata != nil {
                    var rich = merged.richMetadata ?? AssetRichMetadata()
                    rich.videoClipAnnotations = VideoClipAnnotation.sortedCanonical(clips)
                    merged.richMetadata = rich
                }
            } else if delta.fields["richMetadata"] != nil, clocks.contains(clipKey) {
                // A legacy snapshot cannot distinguish a deleted clip from a concurrent addition it never saw.
                var clips = Dictionary(current.videoClipAnnotations.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
                for clip in legacyClips {
                    if let existing = clips[clip.id], clip.updatedAt <= existing.updatedAt { continue }
                    if clips[clip.id] == nil, clocks.contains(clipKey + clip.id) { continue }
                    if clocks.accept(stamp, key: clipKey + clip.id) { clips[clip.id] = clip }
                }
                if !clips.isEmpty || merged.richMetadata != nil {
                    var rich = merged.richMetadata ?? AssetRichMetadata()
                    rich.videoClipAnnotations = VideoClipAnnotation.sortedCanonical(Array(clips.values))
                    merged.richMetadata = rich
                }
            }
            var tags = tagMap(current.tags)
            for tag in delta.tagsRemoved where clocks.accept(stamp, key: "tag:" + tag) {
                tags.removeValue(forKey: tag)
            }
            for tag in delta.tagsAdded {
                let normalized = SearchText.normalize(tag)
                if !normalized.isEmpty, clocks.accept(stamp, key: "tag:" + normalized) { tags[normalized] = tag }
            }
            merged.tags = tags.values.sorted()
            if current.updatedHLC <= stamp.time {
                merged.updatedHLC = stamp.time
                merged.updatedAt = date
            }
            if let driveID = merged.driveFileID, let duplicate = try asset(driveID: driveID), duplicate.id != delta.id {
                // The original can become visible on Drive just before its creation operation.
                if duplicate.id == DriveFiles.stableUUID("asset:" + driveID) {
                    try remapDiscoveredAsset(duplicate, to: delta.id)
                } else {
                    merged.driveFileID = current.driveFileID
                }
            }
            if let localAssetOverrides {
                merged.isLocalOriginalCached = localAssetOverrides.isLocalOriginalCached
                merged.linkedOriginalPath = localAssetOverrides.linkedOriginalPath
                if localAssetOverrides.driveFileID?.hasPrefix("mounted-") == true {
                    merged.driveFileID = localAssetOverrides.driveFileID
                }
            }
            try put(merged)
            try setState(key, clocks)
        case .board(let delta):
            let key = "clock.board." + delta.id.uuidString
            var clocks: SyncClocks = try state(key) ?? SyncClocks()
            guard !clocks.deleted else { return }
            let current = try board(id: delta.id) ?? MoodboardDocument(id: delta.id, title: "", createdAt: date, updatedAt: date)
            var merged = try SyncFields.merge(delta.fields, into: current, excluding: BoardChanges.excluded,
                                              stamp: stamp, clocks: &clocks)
            merged.nodes = delta.nodes.apply(to: current.nodes, component: "node:", stamp: stamp, clocks: &clocks)
                .sorted { ($0.editorialOrder, $0.zIndex, $0.id.uuidString) < ($1.editorialOrder, $1.zIndex, $1.id.uuidString) }
            merged.connectors = delta.connectors.apply(to: current.connectors, component: "connector:", stamp: stamp, clocks: &clocks)
            merged.inkStrokes = delta.strokes.apply(to: current.inkStrokes, component: "stroke:", stamp: stamp, clocks: &clocks)
                .sorted { ($0.zIndex, $0.createdAt, $0.id.uuidString) < ($1.zIndex, $1.createdAt, $1.id.uuidString) }
            if current.updatedHLC <= stamp.time {
                merged.updatedHLC = stamp.time
                merged.updatedAt = date
            }
            merged = try resolvingAssetAliases(in: merged)
            try put(merged)
            try setState(key, clocks)
            try markProjection("boards", id: delta.id)
        case .folder(var folder):
            let key = "clock.folder." + folder.id.uuidString
            var clocks: SyncClocks = try state(key) ?? SyncClocks()
            if clocks.deleted {
                // Harvest remote folder ID even if `.deleteFolder` replayed before `.folder`.
                if let driveID = folder.driveFolderID, !driveID.isEmpty {
                    try setState("deleted.folder.drive." + driveID, true)
                }
                if let normPath = try? normalizedFolderPath(for: folder), !normPath.isEmpty,
                   try state("deleted.folder.path." + normPath, as: DeletedFolderFingerprint.self) == nil {
                    let fp = DeletedFolderFingerprint(folderID: folder.id, normalizedPath: normPath, deletedAt: date)
                    try setState("deleted.folder.path." + normPath, fp)
                }
                return
            }
            guard clocks.accept(stamp, key: "value") else { return }
            let current = try self.folder(id: folder.id)
            if folder.driveFolderID?.hasPrefix("mounted-") == true { folder.driveFolderID = current?.driveFolderID }
            if folder.driveFolderID == nil { folder.driveFolderID = current?.driveFolderID }
            folder.assetCount = 0
            try put(folder)
            try setState(key, clocks)
            if let normPath = try? normalizedFolderPath(for: folder), !normPath.isEmpty,
               let priorDeleted = try state("deleted.folder.path." + normPath, as: DeletedFolderFingerprint.self),
               priorDeleted.deletedAt <= date {
                try setState("deleted.folder.path." + normPath, Optional<DeletedFolderFingerprint>.none)
            }
        case .deleteAsset(let id, let driveID):
            let existingAsset = try asset(id: id)
            let marker = DeletedDriveMarker(
                sha256: existingAsset?.contentHash,
                fileSizeBytes: existingAsset?.fileSizeBytes,
                deletedAt: date
            )
            if let existingRemote = existingAsset?.driveFileID, !existingRemote.isEmpty {
                try setState("deleted.drive." + existingRemote, marker)
            }
            if let driveID, !driveID.isEmpty {
                try setState("deleted.drive." + driveID, marker)
            }
            if let existingAsset, !existingAsset.contentHash.isEmpty {
                let existingFP = try state(
                    "deleted.content." + existingAsset.contentHash,
                    as: DeletedAssetFingerprint.self
                )
                let preservedMD5 = (existingFP?.sha256 == existingAsset.contentHash) ? existingFP?.md5 : nil
                let fp = DeletedAssetFingerprint(
                    assetID: id,
                    sha256: existingAsset.contentHash,
                    md5: preservedMD5,
                    fileName: existingAsset.fileName,
                    deletedAt: date
                )
                try setState("deleted.content." + existingAsset.contentHash, fp)
            }
            try tombstone("asset", id: id, stamp: stamp)
            try removeAsset(id)
            try setState("pending.conflictOp." + id.uuidString, Optional<Bool>.none)
            try setState("media.cleanup." + id.uuidString, existingAsset.map { JSONValue.string($0.fileName) } ?? .bool(true))
            try setState("deferred.vector." + id.uuidString, Optional<[SyncOperation]>.none)
            try markProjection("thumbnails", id: id)
            try markProjection("embeddings", id: id)
        case .deleteBoard(let id):
            try tombstone("board", id: id, stamp: stamp)
            try removeBoard(id)
            try markProjection("boards", id: id)
        case .deleteFolder(let id, let driveID):
            let existingFolder = try folder(id: id)
            if let existingRemote = existingFolder?.driveFolderID, !existingRemote.isEmpty {
                try setState("deleted.folder.drive." + existingRemote, true)
            }
            if let driveID, !driveID.isEmpty {
                try setState("deleted.folder.drive." + driveID, true)
            }
            if let existingFolder, let normPath = try? normalizedFolderPath(for: existingFolder), !normPath.isEmpty {
                let fp = DeletedFolderFingerprint(folderID: id, normalizedPath: normPath, deletedAt: date)
                try setState("deleted.folder.path." + normPath, fp)
            }
            try tombstone("folder", id: id, stamp: stamp)
            try removeFolder(id)
        case .vector(let id, let vector):
            let key = "clock.vector." + id.uuidString
            var clocks: SyncClocks = try state(key) ?? SyncClocks()
            guard try asset(id: id) != nil else {
                if try !isTombstoned("asset", id: id) { try storeDeferredVector(vector, id: id, stamp: stamp) }
                return
            }
            let feature = vector.featurePrint.flatMap { clocks.accept(stamp, key: "feature") ? $0 : nil }
            let embedding = vector.embedding.flatMap { clocks.accept(stamp, key: "embedding") ? $0 : nil }
            if feature != nil || embedding != nil {
                try saveVector(AssetVector(featurePrint: feature, embedding: embedding, embeddingModel: vector.embeddingModel,
                                           precision: vector.precision), for: id)
                try setState(key, clocks)
                try markProjection("embeddings", id: id)
            }
        }
        if case .asset(let delta) = op.change {
            let key = "deferred.vector." + delta.id.uuidString
            if let operations: [SyncOperation] = try state(key) {
                for operation in operations { try apply(operation) }
                try setState(key, Optional<[SyncOperation]>.none)
            }
        }
    }

    private static func decodeNonEmptyStringField(_ data: Data?) -> String? {
        guard let data,
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let text = obj as? String,
              !text.isEmpty else {
            return nil
        }
        return text
    }

    private func normalizedFolderPath(for folder: FolderRecord) throws -> String {
        var parts: [String] = []
        var cursor: FolderRecord? = folder
        var visited = Set<UUID>()
        while let current = cursor, visited.insert(current.id).inserted {
            let trimmed = current.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty { parts.append(trimmed) }
            if let pid = current.parentID {
                cursor = try self.folder(id: pid)
            } else {
                cursor = nil
            }
        }
        return parts.reversed().joined(separator: "/")
    }

    private func storeDeferredVector(_ vector: AssetVector, id: UUID, stamp: SyncStamp) throws {
        let key = "deferred.vector." + id.uuidString
        var pending: [SyncOperation] = try state(key) ?? []
        pending.removeAll {
            guard $0.stamp <= stamp, case .vector(_, let prior) = $0.change else { return false }
            return (prior.embedding == nil || vector.embedding != nil) && (prior.featurePrint == nil || vector.featurePrint != nil)
        }
        pending.append(SyncOperation(stamp: stamp, change: .vector(id, vector)))
        try setState(key, pending)
    }

    func projection(_ name: String) throws -> [String: String] {
        let key = "projection." + name
        var dirty: [String: String] = try state(key) ?? [:]
        let prefix = key + "."
        let rows: [(String, String)] = try states(withPrefix: prefix, as: String.self)
        for (key, version) in rows {
            dirty[String(key.dropFirst(prefix.count))] = version
        }
        return dirty
    }

    func markProjection(_ name: String, id: UUID) throws {
        let key = try migrateProjection(name)
        try setState(key + "." + id.uuidString, UUID().uuidString)
    }

    func clearProjection(_ name: String, id: String, ifVersion version: String) throws {
        let key = try migrateProjection(name) + "." + id
        if try state(key, as: String.self) == version {
            try setState(key, Optional<String>.none)
        }
    }

    private func migrateProjection(_ name: String) throws -> String {
        let key = "projection." + name
        if isProjectionMigrated(name) { return key }
        guard let legacy: [String: String] = try state(key) else {
            markProjectionMigrated(name)
            return key
        }
        for (id, version) in legacy {
            let entry = key + "." + id
            if try state(entry, as: String.self) == nil { try setState(entry, version) }
        }
        try setState(key, Optional<[String: String]>.none)
        markProjectionMigrated(name)
        return key
    }

    func isTombstoned(_ entity: String, id: UUID) throws -> Bool {
        try state("clock." + entity + "." + id.uuidString, as: SyncClocks.self)?.deleted == true
    }

    private func tombstone(_ entity: String, id: UUID, stamp: SyncStamp) throws {
        let key = "clock." + entity + "." + id.uuidString
        var clocks: SyncClocks = try state(key) ?? SyncClocks()
        if clocks.accept(stamp, key: "deleted") { try setState(key, clocks) }
    }

    private func remapDiscoveredAsset(_ asset: AssetRecord, to id: UUID) throws {
        try setState("alias.asset." + asset.id.uuidString, id)
        for board in try fetchBoards() where board.referencedAssetIDs.contains(asset.id) || board.candidateAssetIDs.contains(asset.id) {
            try put(resolvingAssetAliases(in: board))
            try markProjection("boards", id: board.id)
        }
        try removeAsset(asset.id)
        try setState("media.cleanup." + asset.id.uuidString, asset.fileName)
    }

    private func resolvingAssetAliases(in document: MoodboardDocument) throws -> MoodboardDocument {
        var board = document
        for index in board.nodes.indices {
            if case .assetRef(let id, let crop, let weight, let loop) = board.nodes[index].kind,
               let canonical: UUID = try state("alias.asset." + id.uuidString) {
                board.nodes[index].kind = .assetRef(assetID: canonical, crop: crop, weight: weight, autoplayLoop: loop)
            }
        }
        board.candidateAssetIDs = try board.candidateAssetIDs.map { id in
            try state("alias.asset." + id.uuidString, as: UUID.self) ?? id
        }
        return board
    }

    func removeDeletedMedia(using media: MediaPipeline) throws {
        let removals = try states(withPrefix: "media.cleanup.", as: JSONValue.self)
        guard !removals.isEmpty else { return }
        var ids = Set<UUID>()
        var fileNames: [UUID: String] = [:]
        for (key, value) in removals {
            guard let id = UUID(uuidString: String(key.dropFirst("media.cleanup.".count))) else { continue }
            ids.insert(id)
            if case .string(let fileName) = value { fileNames[id] = fileName }
        }
        try media.removeFiles(forIDs: ids, fileNames: fileNames)
        for (key, _) in removals { try setState(key, Optional<JSONValue>.none) }
    }
}
