import Accelerate
import Darwin
import Foundation
import Vision

nonisolated struct UncheckedFeaturePrintBox: @unchecked Sendable {
    let observation: VNFeaturePrintObservation
}

nonisolated struct PreparedUnitEmbedding: Sendable {
    let model: String?
    let unit: [Float]
}

nonisolated struct EmbeddingMatrixKey: Hashable, Sendable {
    let model: String?
    let dimension: Int
}

nonisolated struct PreparedEmbeddingMatrix: Sendable {
    let model: String?
    let dimension: Int
    let ids: [UUID]
    let idToRow: [UUID: Int]
    /// Contiguous row-major L2-normalized Float32 vectors (`ids.count * dimension`),
    /// ready for single-call hardware `vDSP_mmul` batch cosine scoring.
    let rowMajorUnits: [Float]
}

nonisolated struct PreparedVectorSnapshot: Sendable {
    let revision: UInt64
    let vectors: [UUID: AssetVector]
    let unitEmbeddings: [UUID: PreparedUnitEmbedding]
    let featurePrints: [UUID: UncheckedFeaturePrintBox]
    let embeddingMatrices: [EmbeddingMatrixKey: PreparedEmbeddingMatrix]
}

public final actor LibraryDatabase {
    private final class CachedAssetBox: NSObject {
        let record: AssetRecord
        init(_ record: AssetRecord) { self.record = record }
    }

    private let connection: SQLiteConnection
    private let isMemoryDatabase: Bool
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let assetCache: NSCache<NSString, CachedAssetBox>
    private var hasWarmAssetCache = false
    private var cachedFolderChildren: [UUID: [UUID]]?
    private var cachedTagCounts: [TagCount]?
    private var cachedInboxCount: Int?
    private var cachedDeviceID: String?
    private var migratedProjections: Set<String> = []
    private struct FullScanCacheKey: Hashable {
        let includeTrashed: Bool
        let sortBy: SortOrder
    }

    private var knownAssetRowCount: Int?
    private var assetCacheRevision: UInt64 = 0
    private var vectorCacheRevision: UInt64 = 0
    private var cachedVectorSnapshot: PreparedVectorSnapshot?
    private var cachedFullScanAssets: [FullScanCacheKey: (revision: UInt64, assets: [AssetRecord])] = [:]
    private var cachedRecentAssets: (revision: UInt64, limit: Int, assets: [AssetRecord])?
    private var cachedVersionStackedAssets: (revision: UInt64, assets: [AssetRecord])?
    private var cachedNormalizedAssetTags: (revision: UInt64, map: [UUID: Set<String>])?
    private var lastDataVersion: Int64 = 0
    private var transactionDepth = 0

    public init(path: String = ":memory:") throws {
        let isMemory = (path == ":memory:")
        // Validate schema version purely read-only BEFORE opening a read-write SQLite connection
        // (which could trigger a passive WAL checkpoint on close or write `journal_mode = WAL`):
        // 1. When no non-empty `-wal` exists, read the 100-byte SQLite header via POSIX O_RDONLY
        //    (safe for both `DELETE` mode and single-file `WAL` backups without `-wal`/`-shm`,
        //    which `SQLITE_OPEN_READONLY` rejects).
        // 2. When a non-empty `-wal` exists alongside `-shm`, probe `PRAGMA user_version` via
        //    `SQLITE_OPEN_READONLY` (reads uncheckpointed WAL frames without checkpointing on close).
        // 3. When a non-empty `-wal` exists WITHOUT `-shm`, parse committed WAL page-1 frames
        //    purely read-only via POSIX O_RDONLY without creating `-shm` or checkpointing `-wal`.
        if !isMemory && !path.isEmpty {
            if let precheckedVersion = Self.probeUserVersionReadOnly(atPath: path),
               precheckedVersion > Self.schemaVersion {
                throw LibraryDatabaseError("Library schema \(precheckedVersion) requires a newer version of Charkle.")
            }
        }
        let connection = try SQLiteConnection(path: path)
        // Always validate `PRAGMA user_version` BEFORE executing `PRAGMA journal_mode = WAL` or any
        // other write-side PRAGMA so rejecting a newer-schema database never alters journal mode.
        let initialVersion = try connection.query("PRAGMA user_version") { $0.integer(0) }.first ?? 0
        guard initialVersion <= Self.schemaVersion else {
            throw LibraryDatabaseError("Library schema \(initialVersion) requires a newer version of Charkle.")
        }
        try connection.script("PRAGMA foreign_keys = ON; PRAGMA synchronous = NORMAL; PRAGMA temp_store = MEMORY; PRAGMA journal_size_limit = 16777216;")
        if !isMemory {
            let journalMode = (try? connection.query("PRAGMA journal_mode") { $0.text(0) }.first)?.lowercased()
            if journalMode != "wal" {
                try connection.script("PRAGMA journal_mode = WAL;")
            }
            try? connection.script("PRAGMA mmap_size = 134217728; PRAGMA cache_size = -32000;")
        }
        if initialVersion < Self.schemaVersion {
            try connection.script("BEGIN IMMEDIATE")
            do {
                let version = try connection.query("PRAGMA user_version") { $0.integer(0) }.first ?? 0
                guard version <= Self.schemaVersion else {
                    throw LibraryDatabaseError("Library schema \(version) requires a newer version of Charkle.")
                }
                if version == 0 { try connection.script(Self.initialSchema) }
                if version < 2 {
                    try connection.script("""
                        CREATE INDEX IF NOT EXISTS assets_hash ON assets(content_hash) WHERE content_hash <> '';
                        PRAGMA user_version = 2;
                        """)
                }
                if version < 3 {
                    try connection.script("""
                        CREATE INDEX IF NOT EXISTS assets_folder_recency ON assets(trashed, folder_id, created DESC);
                        CREATE INDEX IF NOT EXISTS assets_kind_recency ON assets(trashed, kind, created DESC);
                        CREATE INDEX IF NOT EXISTS assets_pinned ON assets(id) WHERE pinned = 1;
                        CREATE INDEX IF NOT EXISTS asset_colors_lab ON asset_colors(l, a, b, asset_id);
                        PRAGMA user_version = 3;
                        """)
                }
                if version < 4 {
                    try connection.script("""
                        CREATE TABLE IF NOT EXISTS document_content_cache (
                            asset_id TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
                            content_hash TEXT NOT NULL,
                            schema_version INTEGER NOT NULL DEFAULT 1,
                            structured_json BLOB NOT NULL,
                            plain_text TEXT NOT NULL,
                            simhash64 INTEGER NOT NULL DEFAULT 0,
                            updated_at REAL NOT NULL
                        );
                        CREATE INDEX IF NOT EXISTS document_content_cache_hash ON document_content_cache(content_hash);
                        PRAGMA user_version = 4;
                        """)
                }
                if version < 5 {
                    try connection.script("""
                        ALTER TABLE assets ADD COLUMN version_group_id TEXT;
                        ALTER TABLE assets ADD COLUMN version_pinned INTEGER NOT NULL DEFAULT 0;
                        ALTER TABLE assets ADD COLUMN version_number INTEGER NOT NULL DEFAULT 1;
                        ALTER TABLE assets ADD COLUMN last_opened REAL;
                        ALTER TABLE assets ADD COLUMN activity_time REAL NOT NULL DEFAULT 0;
                        ALTER TABLE assets ADD COLUMN is_video_bookmark INTEGER NOT NULL DEFAULT 0;
                        ALTER TABLE assets ADD COLUMN is_linked_original INTEGER NOT NULL DEFAULT 0;
                        UPDATE assets SET
                            version_group_id = json_extract(CAST(payload AS TEXT), '$.richMetadata.versionStack.groupID'),
                            version_pinned = COALESCE(json_extract(CAST(payload AS TEXT), '$.richMetadata.versionStack.isPinnedPrimary'), 0),
                            version_number = COALESCE(json_extract(CAST(payload AS TEXT), '$.richMetadata.versionStack.versionNumber'), 1),
                            last_opened = json_extract(CAST(payload AS TEXT), '$.lastOpenedAt'),
                            activity_time = MAX(created - 978307200.0, COALESCE(json_extract(CAST(payload AS TEXT), '$.lastOpenedAt'), created - 978307200.0)),
                            is_video_bookmark = CASE
                                WHEN kind = 'webBookmark' AND (
                                    json_extract(CAST(payload AS TEXT), '$.richMetadata.socialPost.hasVideo') = 1
                                    OR lower(coalesce(json_extract(CAST(payload AS TEXT), '$.richMetadata.socialPost.platform'), '')) IN ('youtube', 'bilibili')
                                    OR json_extract(CAST(payload AS TEXT), '$.richMetadata.webPage.hasVideo') = 1
                                ) THEN 1 ELSE 0 END,
                            is_linked_original = CASE
                                WHEN COALESCE(json_extract(CAST(payload AS TEXT), '$.linkedOriginalPath'), '') <> '' THEN 1 ELSE 0 END;
                        CREATE INDEX IF NOT EXISTS assets_version_group ON assets(version_group_id, trashed) WHERE version_group_id IS NOT NULL;
                        CREATE INDEX IF NOT EXISTS assets_activity_active ON assets(activity_time DESC, id) WHERE trashed = 0;
                        CREATE INDEX IF NOT EXISTS assets_inbox_group ON assets(version_group_id, id) WHERE folder_id IS NULL AND trashed = 0;
                        CREATE INDEX IF NOT EXISTS assets_video_bookmark ON assets(created DESC, id) WHERE is_video_bookmark = 1 AND trashed = 0;
                        CREATE INDEX IF NOT EXISTS assets_linked_active ON assets(id) WHERE is_linked_original = 1 AND trashed = 0;
                        CREATE INDEX IF NOT EXISTS asset_vectors_model ON asset_vectors(embedding_model, asset_id) WHERE embedding IS NOT NULL;
                        ALTER TABLE sync_ops ADD COLUMN asset_id TEXT;
                        ALTER TABLE sync_ops ADD COLUMN touches_content INTEGER NOT NULL DEFAULT 0;
                        ALTER TABLE sync_ops ADD COLUMN project_location INTEGER NOT NULL DEFAULT 1;
                        UPDATE sync_ops SET
                            asset_id = json_extract(CAST(payload AS TEXT), '$.change.asset._0.id'),
                            touches_content = CASE WHEN json_type(CAST(payload AS TEXT), '$.change.asset._0.fields.contentHash') IS NOT NULL THEN 1 ELSE 0 END,
                            project_location = CASE WHEN COALESCE(json_extract(CAST(payload AS TEXT), '$.projectLocation'), 1) != 0 THEN 1 ELSE 0 END;
                        CREATE INDEX IF NOT EXISTS sync_ops_pending_content ON sync_ops(asset_id, seq) WHERE touches_content = 1 AND project_location != 0;
                        PRAGMA user_version = 5;
                        """)
                }
                try connection.script("COMMIT")
            } catch {
                try? connection.script("ROLLBACK")
                throw error
            }
            connection.clearStatementCache()
        }
        let cache = NSCache<NSString, CachedAssetBox>()
        cache.countLimit = 16_000
        cache.totalCostLimit = 32 * 1024 * 1024
        self.assetCache = cache
        self.isMemoryDatabase = isMemory
        self.connection = connection
        if !isMemory {
            self.lastDataVersion = (try? connection.query("PRAGMA data_version") { $0.integer(0) }.first) ?? 0
        }
    }

    public init(url: URL) throws { try self.init(path: url.path) }

    /// Determines the authoritative `user_version` of an on-disk SQLite database without performing
    /// any write, creating `-shm`/`-wal`, or triggering a WAL checkpoint on close.
    private static func probeUserVersionReadOnly(atPath path: String) -> Int64? {
        let walPath = path + "-wal"
        var walStat = stat()
        let hasNonEmptyWAL = (stat(walPath, &walStat) == 0 && walStat.st_size > 0)
        if !hasNonEmptyWAL {
            return readMainHeaderUserVersion(atPath: path)
        }
        let shmPath = path + "-shm"
        var shmStat = stat()
        if stat(shmPath, &shmStat) == 0,
           let ro = try? SQLiteConnection(path: path, readOnly: true),
           let version = try? ro.query("PRAGMA user_version", read: { $0.integer(0) }).first {
            return version
        }
        if let walVersion = readCommittedWALPage1UserVersion(walPath: walPath) {
            return walVersion
        }
        return readMainHeaderUserVersion(atPath: path)
    }

    private static func readMainHeaderUserVersion(atPath path: String) -> Int64? {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var header = [UInt8](repeating: 0, count: 100)
        var totalRead = 0
        let targetCount = header.count
        while totalRead < targetCount {
            let count = header.withUnsafeMutableBytes { buf -> Int in
                guard let base = buf.baseAddress else { return -1 }
                return read(fd, base.advanced(by: totalRead), buf.count - totalRead)
            }
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if count == 0 { break }
            totalRead += count
        }
        guard totalRead == 100 else { return nil }
        let magic: [UInt8] = Array("SQLite format 3\0".utf8)
        guard header.starts(with: magic) else { return nil }
        return header.withUnsafeBytes { decodeBEInt32($0, offset: 60) }
    }

    /// Reads committed Page 1 frames from a SQLite `-wal` file purely read-only (verifying magic,
    /// format version, header checksum, per-frame salts, and cumulative frame checksums per SQLite
    /// WAL format specification) so uncheckpointed `user_version` bumps without `-shm` are detected
    /// without opening a read-write handle or triggering a close-time checkpoint.
    private static func readCommittedWALPage1UserVersion(walPath: String) -> Int64? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: walPath), options: [.mappedIfSafe]),
              data.count >= 32 else {
            return nil
        }
        return data.withUnsafeBytes { bytes -> Int64? in
            let magic = decodeBEUInt32(bytes, offset: 0)
            let bigEndianChecksum: Bool
            switch magic {
            case 0x377F_0682: bigEndianChecksum = false
            case 0x377F_0683: bigEndianChecksum = true
            default: return nil
            }
            guard decodeBEUInt32(bytes, offset: 4) == 3_007_000 else { return nil }
            let pageSize = Int(decodeBEUInt32(bytes, offset: 8))
            guard pageSize >= 512, pageSize <= 65_536, (pageSize & (pageSize - 1)) == 0 else { return nil }

            let salt1 = decodeBEUInt32(bytes, offset: 16)
            let salt2 = decodeBEUInt32(bytes, offset: 20)
            let expectedHeaderS0 = decodeBEUInt32(bytes, offset: 24)
            let expectedHeaderS1 = decodeBEUInt32(bytes, offset: 28)

            var s0: UInt32 = 0
            var s1: UInt32 = 0
            updateWALChecksum(bytes, range: 0..<24, bigEndian: bigEndianChecksum, s0: &s0, s1: &s1)
            guard s0 == expectedHeaderS0 && s1 == expectedHeaderS1 else { return nil }

            let sqliteMagic: [UInt8] = Array("SQLite format 3\0".utf8)
            let frameSize = 24 + pageSize
            var offset = 32
            var pendingPage1Version: Int64?
            var committedPage1Version: Int64?

            while offset + frameSize <= bytes.count {
                let pageNumber = decodeBEUInt32(bytes, offset: offset)
                let dbSizeAfterCommit = decodeBEUInt32(bytes, offset: offset + 4)
                let frameSalt1 = decodeBEUInt32(bytes, offset: offset + 8)
                let frameSalt2 = decodeBEUInt32(bytes, offset: offset + 12)
                guard frameSalt1 == salt1 && frameSalt2 == salt2 else { break }

                let expectedFrameS0 = decodeBEUInt32(bytes, offset: offset + 16)
                let expectedFrameS1 = decodeBEUInt32(bytes, offset: offset + 20)
                updateWALChecksum(bytes, range: offset..<(offset + 8), bigEndian: bigEndianChecksum, s0: &s0, s1: &s1)
                updateWALChecksum(bytes, range: (offset + 24)..<(offset + frameSize), bigEndian: bigEndianChecksum, s0: &s0, s1: &s1)
                guard s0 == expectedFrameS0 && s1 == expectedFrameS1 else { break }

                if pageNumber == 1 {
                    let pageStart = offset + 24
                    if bytes[pageStart..<(pageStart + 16)].elementsEqual(sqliteMagic) {
                        pendingPage1Version = decodeBEInt32(bytes, offset: pageStart + 60)
                    }
                }
                if dbSizeAfterCommit > 0 {
                    if let pending = pendingPage1Version {
                        committedPage1Version = pending
                        pendingPage1Version = nil
                    }
                }
                offset += frameSize
            }
            return committedPage1Version
        }
    }

    private static func decodeBEUInt32(_ bytes: UnsafeRawBufferPointer, offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func decodeLEUInt32(_ bytes: UnsafeRawBufferPointer, offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func decodeBEInt32(_ bytes: UnsafeRawBufferPointer, offset: Int) -> Int64 {
        Int64(Int32(bitPattern: decodeBEUInt32(bytes, offset: offset)))
    }

    private static func updateWALChecksum(
        _ bytes: UnsafeRawBufferPointer,
        range: Range<Int>,
        bigEndian: Bool,
        s0: inout UInt32,
        s1: inout UInt32
    ) {
        var idx = range.lowerBound
        while idx + 8 <= range.upperBound {
            let x0 = bigEndian ? decodeBEUInt32(bytes, offset: idx) : decodeLEUInt32(bytes, offset: idx)
            let x1 = bigEndian ? decodeBEUInt32(bytes, offset: idx + 4) : decodeLEUInt32(bytes, offset: idx + 4)
            s0 = s0 &+ x0 &+ s1
            s1 = s1 &+ x1 &+ s0
            idx += 8
        }
    }

    private static let schemaVersion = 5

    private static let initialSchema = """
        CREATE TABLE assets (
            id TEXT PRIMARY KEY, drive_id TEXT UNIQUE, content_hash TEXT NOT NULL,
            folder_id TEXT, kind TEXT NOT NULL, shape TEXT NOT NULL, title TEXT NOT NULL,
            rating INTEGER NOT NULL, size INTEGER NOT NULL, created REAL NOT NULL,
            pinned INTEGER NOT NULL, trashed INTEGER NOT NULL, payload BLOB NOT NULL
        );
        CREATE INDEX assets_folder ON assets(folder_id, trashed);
        CREATE INDEX assets_recency ON assets(trashed, created DESC);
        CREATE VIRTUAL TABLE assets_fts USING fts5(
            title, fileName, notes, tags, ocrText, aiDescription, sourceDomain, pinyin, initials,
            tokenize='unicode61 remove_diacritics 2', prefix='2 3 4'
        );
        CREATE TABLE asset_tags (
            asset_id TEXT REFERENCES assets(id) ON DELETE CASCADE,
            tag TEXT NOT NULL COLLATE NOCASE, PRIMARY KEY(asset_id, tag)
        );
        CREATE INDEX asset_tags_lookup ON asset_tags(tag, asset_id);
        CREATE TABLE asset_colors (
            asset_id TEXT REFERENCES assets(id) ON DELETE CASCADE,
            l REAL NOT NULL, a REAL NOT NULL, b REAL NOT NULL
        );
        CREATE INDEX asset_colors_asset ON asset_colors(asset_id);
        CREATE TABLE asset_vectors (
            asset_id TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
            feature_print BLOB, embedding BLOB, precision INTEGER, embedding_model TEXT
        );
        CREATE TABLE folders (id TEXT PRIMARY KEY, drive_id TEXT, payload BLOB NOT NULL);
        CREATE TABLE boards (id TEXT PRIMARY KEY, pinned INTEGER NOT NULL, payload BLOB NOT NULL);
        CREATE TABLE board_assets (
            board_id TEXT REFERENCES boards(id) ON DELETE CASCADE,
            asset_id TEXT NOT NULL, PRIMARY KEY(board_id, asset_id)
        );
        CREATE TABLE sync_ops (seq INTEGER PRIMARY KEY AUTOINCREMENT, payload BLOB NOT NULL);
        CREATE TABLE sync_state (key TEXT PRIMARY KEY, payload BLOB NOT NULL);
        CREATE TABLE original_cache (
            asset_id TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
            accessed_at REAL NOT NULL
        );
        CREATE TABLE document_content_cache (
            asset_id TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
            content_hash TEXT NOT NULL,
            schema_version INTEGER NOT NULL DEFAULT 1,
            structured_json BLOB NOT NULL,
            plain_text TEXT NOT NULL,
            simhash64 INTEGER NOT NULL DEFAULT 0,
            updated_at REAL NOT NULL
        );
        CREATE INDEX document_content_cache_hash ON document_content_cache(content_hash);
        PRAGMA user_version = 1;
        """

    private func invalidateCaches() {
        assetCache.removeAllObjects()
        hasWarmAssetCache = false
        cachedFolderChildren = nil
        cachedTagCounts = nil
        cachedInboxCount = nil
        cachedDeviceID = nil
        migratedProjections.removeAll(keepingCapacity: true)
        knownAssetRowCount = nil
        cachedVectorSnapshot = nil
        cachedFullScanAssets.removeAll(keepingCapacity: true)
        cachedRecentAssets = nil
        cachedVersionStackedAssets = nil
        cachedNormalizedAssetTags = nil
        assetCacheRevision &+= 1
        vectorCacheRevision &+= 1
    }

    func currentCacheRevisions() -> (assets: UInt64, vectors: UInt64) {
        syncExternalDataVersionIfNeeded()
        return (assetCacheRevision, vectorCacheRevision)
    }

    func cachedDeviceIdentifier() throws -> String {
        syncExternalDataVersionIfNeeded()
        if let cachedDeviceID { return cachedDeviceID }
        if let id: String = try state("deviceID") {
            cachedDeviceID = id
            return id
        }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        try setState("deviceID", id)
        cachedDeviceID = id
        return id
    }

    func isProjectionMigrated(_ name: String) -> Bool {
        syncExternalDataVersionIfNeeded()
        return migratedProjections.contains(name)
    }

    func markProjectionMigrated(_ name: String) {
        migratedProjections.insert(name)
    }

    private func syncExternalDataVersionIfNeeded() {
        guard !isMemoryDatabase, transactionDepth == 0 else { return }
        if let current = try? connection.query("PRAGMA data_version", read: { $0.integer(0) }).first,
           current != lastDataVersion {
            invalidateCaches()
            lastDataVersion = current
        }
    }

    func transaction<T: Sendable>(_ work: @Sendable (isolated LibraryDatabase) throws -> T) throws -> T {
        try connection.script("BEGIN IMMEDIATE")
        syncExternalDataVersionIfNeeded()
        transactionDepth += 1
        do {
            let result = try work(self)
            try connection.script("COMMIT")
            transactionDepth -= 1
            return result
        } catch {
            try? connection.script("ROLLBACK")
            transactionDepth -= 1
            invalidateCaches()
            throw error
        }
    }

    public func upsertAssets(_ assets: [AssetRecord]) throws {
        try transaction { db in
            for asset in assets { try db.put(asset) }
        }
    }

    func put(_ asset: AssetRecord) throws {
        syncExternalDataVersionIfNeeded()
        let id = asset.id.uuidString
        let old = try self.asset(id: asset.id)
        let encodedPayload: Data = try autoreleasepool { try encoder.encode(asset) }
        let versionStack = asset.richMetadata?.versionStack
        let createdRef = asset.createdAt.timeIntervalSinceReferenceDate
        let lastOpenedRef = asset.lastOpenedAt?.timeIntervalSinceReferenceDate
        let activityRef = max(createdRef, lastOpenedRef ?? createdRef)
        try connection.execute("""
            INSERT INTO assets (
                id, drive_id, content_hash, folder_id, kind, shape, title, rating, size,
                created, pinned, trashed, payload,
                version_group_id, version_pinned, version_number, last_opened, activity_time,
                is_video_bookmark, is_linked_original
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET drive_id=excluded.drive_id, content_hash=excluded.content_hash,
                folder_id=excluded.folder_id, kind=excluded.kind, shape=excluded.shape, title=excluded.title,
                rating=excluded.rating, size=excluded.size, created=excluded.created, pinned=excluded.pinned,
                trashed=excluded.trashed, payload=excluded.payload,
                version_group_id=excluded.version_group_id, version_pinned=excluded.version_pinned,
                version_number=excluded.version_number, last_opened=excluded.last_opened,
                activity_time=excluded.activity_time, is_video_bookmark=excluded.is_video_bookmark,
                is_linked_original=excluded.is_linked_original
            """, [.text(id), SQLValue(asset.driveFileID), .text(asset.contentHash),
                  SQLValue(asset.folderID?.uuidString), .text(asset.mediaKind.rawValue), .text(asset.aspectShape.rawValue),
                  .text(asset.title), .integer(Int64(asset.rating)), .integer(asset.fileSizeBytes),
                  .real(asset.createdAt.timeIntervalSince1970), .integer(asset.pinnedOffline ? 1 : 0),
                  .integer(asset.isTrashed ? 1 : 0), .blob(encodedPayload),
                  SQLValue(versionStack?.groupID.uuidString), .integer(versionStack?.isPinnedPrimary == true ? 1 : 0),
                  .integer(Int64(versionStack?.versionNumber ?? 1)),
                  lastOpenedRef.map(SQLValue.real) ?? .null, .real(activityRef),
                  .integer(asset.isVideoBookmark ? 1 : 0), .integer(asset.isLinkedOriginal ? 1 : 0)])

        if old?.tags != asset.tags {
            try connection.execute("DELETE FROM asset_tags WHERE asset_id=?", [.text(id)])
            for tag in asset.tags where !tag.isEmpty {
                try connection.execute("INSERT OR IGNORE INTO asset_tags VALUES (?, ?)", [.text(id), .text(tag)])
            }
        }
        if old?.dominantColors != asset.dominantColors {
            try connection.execute("DELETE FROM asset_colors WHERE asset_id=?", [.text(id)])
            for color in asset.dominantColors where color.l.isFinite && color.a.isFinite && color.b.isFinite {
                try connection.execute("INSERT INTO asset_colors VALUES (?, ?, ?, ?)", [.text(id), .real(color.l), .real(color.a), .real(color.b)])
            }
        }
        let cachedDocText = asset.mediaKind == .document ? try cachedDocumentPlainText(for: asset.id, contentHash: asset.contentHash) : nil
        let fields = Self.searchFields(asset, cachedDocumentText: cachedDocText)
        let oldFields = old.map { Self.searchFields($0, cachedDocumentText: cachedDocText) }
        if oldFields != fields {
            try rebuildFTSRow(forAssetID: id, fields: fields, hadExistingRow: old != nil)
        }
        if old == nil {
            if let count = knownAssetRowCount { knownAssetRowCount = count + 1 }
            cachedTagCounts = nil
            cachedInboxCount = nil
        } else {
            if old?.tags != asset.tags || old?.isTrashed != asset.isTrashed {
                cachedTagCounts = nil
            }
            if old?.folderID != asset.folderID || old?.isTrashed != asset.isTrashed || old?.versionGroupID != asset.versionGroupID {
                cachedInboxCount = nil
            }
        }
        assetCacheRevision &+= 1
        assetCache.setObject(CachedAssetBox(asset), forKey: id as NSString, cost: max(256, encodedPayload.count))
        hasWarmAssetCache = true
    }

    private func rebuildFTSRow(forAssetID id: String, fields: [String], hadExistingRow: Bool) throws {
        guard let rowID = try connection.query("SELECT rowid FROM assets WHERE id=?", [.text(id)], read: { $0.integer(0) }).first else {
            return
        }
        let tokens: [String] = autoreleasepool {
            let pinyin = fields.map { field in
                // Bound Pinyin phonetic expansion on multi-hundred-page documents while preserving full token indexing.
                field.count > 16_000 ? SearchText.pinyin(String(field.prefix(16_000))) : SearchText.pinyin(field)
            }
            return fields.map { field in
                field.count > 200_000 ? SearchText.index(String(field.prefix(200_000))) : SearchText.index(field)
            } + [
                pinyin.map(\.full).joined(separator: " "), pinyin.map(\.initials).joined(separator: " ")
            ]
        }
        if hadExistingRow { try connection.execute("DELETE FROM assets_fts WHERE rowid=?", [.integer(rowID)]) }
        try connection.execute(
            "INSERT INTO assets_fts(rowid,title,fileName,notes,tags,ocrText,aiDescription,sourceDomain,pinyin,initials) VALUES (?,?,?,?,?,?,?,?,?,?)",
            [.integer(rowID)] + tokens.map(SQLValue.text)
        )
    }

    private static func searchFields(_ asset: AssetRecord, cachedDocumentText: String? = nil) -> [String] {
        // The content-hash-scoped document cache supersedes excerpts from earlier file versions.
        var extraOCR = cachedDocumentText ?? asset.ocrText ?? ""
        if let stack = asset.richMetadata?.versionStack {
            let stackText = [
                stack.versionLabel ?? "",
                stack.editorName ?? "",
                stack.changeNote ?? ""
            ].filter { !$0.isEmpty }.joined(separator: " ")
            if !stackText.isEmpty {
                extraOCR = extraOCR.isEmpty ? stackText : (extraOCR + "\n" + stackText)
            }
        }
        if let doc = asset.richMetadata?.document, !doc.sheetNames.isEmpty {
            let sheetsText = doc.sheetNames.joined(separator: " ")
            extraOCR = extraOCR.isEmpty ? sheetsText : (extraOCR + "\n" + sheetsText)
        }
        if let clips = asset.richMetadata?.videoClipAnnotations, !clips.isEmpty {
            let clipText = clips
                .flatMap { [$0.title ?? "", $0.note] }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !clipText.isEmpty {
                extraOCR = extraOCR.isEmpty ? clipText : (extraOCR + "\n" + clipText)
            }
        }
        if let repo = asset.richMetadata?.githubRepo {
            let repoText = [
                repo.fullName,
                repo.description ?? "",
                repo.language ?? "",
                repo.topics.joined(separator: " "),
                String((repo.readmeMarkdown ?? "").prefix(4000))
            ].filter { !$0.isEmpty }.joined(separator: "\n")
            if !repoText.isEmpty {
                extraOCR = extraOCR.isEmpty ? repoText : (extraOCR + "\n" + repoText)
            }
        }
        if let post = asset.richMetadata?.socialPost {
            let postText = [
                post.platform.displayName,
                post.authorName,
                "@\(post.authorHandle)",
                post.articleTitle ?? "",
                post.bodyText,
                post.quotedText ?? ""
            ].filter { !$0.isEmpty }.joined(separator: "\n")
            if !postText.isEmpty {
                extraOCR = extraOCR.isEmpty ? postText : (extraOCR + "\n" + postText)
            }
        }
        if let exif = asset.richMetadata?.photoExif {
            let exifText = [
                exif.cameraDisplayName ?? "",
                exif.lensModel ?? "",
                exif.exposureSummary ?? "",
                exif.software ?? "",
                exif.artist ?? ""
            ].filter { !$0.isEmpty }.joined(separator: " ")
            if !exifText.isEmpty {
                extraOCR = extraOCR.isEmpty ? exifText : (extraOCR + "\n" + exifText)
            }
        }
        if let ai = asset.richMetadata?.aiGeneration {
            let aiText = [
                ai.generator ?? "",
                ai.modelName ?? "",
                ai.sampler ?? "",
                ai.loras.joined(separator: " "),
                String((ai.prompt ?? "").prefix(2000)),
                String((ai.negativePrompt ?? "").prefix(600))
            ].filter { !$0.isEmpty }.joined(separator: "\n")
            if !aiText.isEmpty {
                extraOCR = extraOCR.isEmpty ? aiText : (extraOCR + "\n" + aiText)
            }
        }
        return [asset.title, asset.fileName, asset.notes, asset.tags.joined(separator: " "),
                extraOCR, asset.aiDescription ?? "", asset.sourceDomain ?? ""]
    }

    public func asset(id: UUID) throws -> AssetRecord? {
        syncExternalDataVersionIfNeeded()
        let key = id.uuidString
        if let hit = assetCache.object(forKey: key as NSString) {
            return hit.record
        }
        let rows = try connection.query("SELECT payload FROM assets WHERE id=?", [.text(key)]) { row -> (AssetRecord, Int) in
            try decodeWithSize(AssetRecord.self, row)
        }
        guard let (record, size) = rows.first else { return nil }
        assetCache.setObject(CachedAssetBox(record), forKey: key as NSString, cost: max(256, size))
        hasWarmAssetCache = true
        return record
    }

    func assetExists(id: UUID) throws -> Bool {
        syncExternalDataVersionIfNeeded()
        let key = id.uuidString
        if assetCache.object(forKey: key as NSString) != nil {
            return true
        }
        return try !connection.query("SELECT 1 FROM assets WHERE id=? LIMIT 1", [.text(key)]) { $0.integer(0) }.isEmpty
    }

    func existingAssetIDs() throws -> Set<UUID> {
        let ids = try connection.query("SELECT id FROM assets") { UUID(uuidString: $0.text(0)) }
        var set = Set<UUID>()
        set.reserveCapacity(ids.count)
        for id in ids {
            if let id { set.insert(id) }
        }
        return set
    }

    /// Sub-millisecond primary-key range scan resolving an uppercase UUID prefix (8+ chars) to matching asset UUIDs.
    public func assetIDs(matchingPrefix prefix: String, limit: Int = 5) throws -> [UUID] {
        syncExternalDataVersionIfNeeded()
        let upper = prefix.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard upper.count >= 8 else { return [] }
        return try connection.query(
            "SELECT id FROM assets WHERE id >= ? AND id < ? LIMIT ?",
            [.text(upper), .text(upper + "\u{FFFF}"), .integer(Int64(max(1, limit)))]
        ) { UUID(uuidString: $0.text(0)) }.compactMap { $0 }
    }

    /// Lightweight SQLite projection returning `(assetID -> created)` without decoding JSON payloads,
    /// enabling thumbnail sync to prioritize newest / first-screen gallery cards first.
    func assetCreatedAtByID() throws -> [UUID: Double] {
        let rows = try connection.query("SELECT id, created FROM assets") { row in
            (UUID(uuidString: row.text(0)), row.real(1))
        }
        var map: [UUID: Double] = [:]
        map.reserveCapacity(rows.count)
        for (id, createdAt) in rows {
            if let id { map[id] = createdAt }
        }
        return map
    }

    public func assets(ids: [UUID]) throws -> [AssetRecord] {
        syncExternalDataVersionIfNeeded()
        return try hydrateAssets(forOrderedIDs: ids.map(\.uuidString))
    }

    func assetsWithPayloadContaining(
        _ literal: String,
        kind: MediaKind? = nil,
        includeTrashed: Bool = true
    ) throws -> [AssetRecord] {
        syncExternalDataVersionIfNeeded()
        var conditions: [String] = []
        var args: [SQLValue] = []
        if let kind {
            conditions.append("kind=?")
            args.append(.text(kind.rawValue))
        }
        if !includeTrashed {
            conditions.append("trashed=0")
        }
        conditions.append("instr(CAST(payload AS TEXT), ?) > 0")
        args.append(.text(literal))
        let sql = "SELECT id FROM assets WHERE \(conditions.joined(separator: " AND "))"
        let ids = try connection.query(sql, args) { $0.text(0) }
        return try hydrateAssets(forOrderedIDs: ids)
    }

    /// Returns all assets carrying a non-null `richMetadata.versionStack.groupID` in SQLite.
    func versionStackedAssets() throws -> [AssetRecord] {
        syncExternalDataVersionIfNeeded()
        if let cached = cachedVersionStackedAssets, cached.revision == assetCacheRevision {
            return cached.assets
        }
        let ids = try connection.query("""
            SELECT id FROM assets
            WHERE version_group_id IS NOT NULL
            """) { $0.text(0) }
        let hydrated = try hydrateAssets(forOrderedIDs: ids)
        cachedVersionStackedAssets = (assetCacheRevision, hydrated)
        return hydrated
    }

    /// Indexed lookup returning all assets in a specific version stack group without full-table JSON scans.
    func assetsInVersionGroup(_ groupID: UUID, includeTrashed: Bool = true) throws -> [AssetRecord] {
        syncExternalDataVersionIfNeeded()
        let sql = includeTrashed
            ? "SELECT id FROM assets WHERE version_group_id=?"
            : "SELECT id FROM assets WHERE version_group_id=? AND trashed=0"
        let ids = try connection.query(sql, [.text(groupID.uuidString)]) { $0.text(0) }
        return try hydrateAssets(forOrderedIDs: ids)
    }

    /// Indexed lookup returning active assets backed by external linked originals.
    func linkedActiveAssets() throws -> [AssetRecord] {
        syncExternalDataVersionIfNeeded()
        let ids = try connection.query(
            "SELECT id FROM assets WHERE is_linked_original = 1 AND trashed = 0"
        ) { $0.text(0) }
        return try hydrateAssets(forOrderedIDs: ids)
    }

    /// Lightweight SQLite JSON projection returning only source URLs & media kinds without decoding full `AssetRecord` payloads.
    func fetchAssetSourceKeys(includeTrashed: Bool = false) throws -> [(sourceURL: String?, socialOriginalURL: String?, mediaKind: MediaKind)] {
        syncExternalDataVersionIfNeeded()
        let whereClause = includeTrashed ? "" : "WHERE trashed=0 "
        let sql = """
            SELECT kind,
                   json_extract(CAST(payload AS TEXT), '$.sourceURL'),
                   json_extract(CAST(payload AS TEXT), '$.richMetadata.socialPost.originalURL')
            FROM assets
            \(whereClause)
            """
        return try connection.query(sql) { row -> (String?, String?, MediaKind)? in
            let rawSrc = row.text(1)
            let rawOrig = row.text(2)
            let src: String? = rawSrc.isEmpty ? nil : rawSrc
            let orig: String? = rawOrig.isEmpty ? nil : rawOrig
            guard src != nil || orig != nil else { return nil }
            let kind = MediaKind(rawValue: row.text(0)) ?? .image
            return (src, orig, kind)
        }.compactMap { $0 }
    }

    func asset(driveID: String) throws -> AssetRecord? {
        syncExternalDataVersionIfNeeded()
        return try asset(where: "drive_id=?", equals: driveID)
    }

    func assetDriveBindings() throws -> [(String, UUID)] {
        try connection.query("SELECT drive_id,id FROM assets WHERE drive_id IS NOT NULL") { row in
            (row.text(0), UUID(uuidString: row.text(1)))
        }.compactMap { driveID, id in id.map { (driveID, $0) } }
    }

    func assets(contentHash: String) throws -> [AssetRecord] {
        syncExternalDataVersionIfNeeded()
        let ids = try connection.query("SELECT id FROM assets WHERE content_hash=?", [.text(contentHash)]) { $0.text(0) }
        return try hydrateAssets(forOrderedIDs: ids)
    }

    private func asset(where clause: String, equals value: String) throws -> AssetRecord? {
        try connection.query("SELECT id, payload FROM assets WHERE \(clause)", [.text(value)]) { row -> AssetRecord in
            let id = row.text(0)
            if let hit = assetCache.object(forKey: id as NSString) {
                return hit.record
            }
            let (record, size) = try decodeWithSize(AssetRecord.self, row, column: 1)
            assetCache.setObject(CachedAssetBox(record), forKey: id as NSString, cost: max(256, size))
            hasWarmAssetCache = true
            return record
        }.first
    }

    func removeAsset(_ id: UUID) throws {
        syncExternalDataVersionIfNeeded()
        let key = id.uuidString
        let parameters: [SQLValue] = [.text(key)]
        try connection.execute("DELETE FROM assets_fts WHERE rowid IN (SELECT rowid FROM assets WHERE id=?)", parameters)
        try connection.execute("DELETE FROM assets WHERE id=?", parameters)
        assetCache.removeObject(forKey: key as NSString)
        cachedTagCounts = nil
        cachedInboxCount = nil
        knownAssetRowCount = nil
        cachedVectorSnapshot = nil
        cachedFullScanAssets.removeAll(keepingCapacity: true)
        cachedRecentAssets = nil
        cachedVersionStackedAssets = nil
        cachedNormalizedAssetTags = nil
        assetCacheRevision &+= 1
        vectorCacheRevision &+= 1
    }

    public func fetchAssets(matching criteria: FilterCriteria, limit: Int? = nil) throws -> [AssetRecord] {
        syncExternalDataVersionIfNeeded()
        let isUnboundedFullScan = limit == nil
            && criteria.folderID == nil
            && criteria.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && criteria.selectedColorHex == nil
            && !criteria.onlyInbox
            && !criteria.onlyTrashed
            && !criteria.onlyPinnedOffline
            && !criteria.onlyUntagged
            && criteria.onlyRecentDays == nil
            && criteria.kinds.isEmpty
            && criteria.tags.isEmpty
            && criteria.shape == nil
            && criteria.minRating <= 0
        if isUnboundedFullScan {
            let scanKey = FullScanCacheKey(includeTrashed: criteria.includeTrashed, sortBy: criteria.sortBy)
            if let cached = cachedFullScanAssets[scanKey], cached.revision == assetCacheRevision {
                return cached.assets
            }
        }
        let exceedsCacheCapacity = (knownAssetRowCount ?? 0) > assetCache.countLimit

        if hasWarmAssetCache && !(isUnboundedFullScan && exceedsCacheCapacity) {
            let ids = try assetQuery(criteria, limit: limit, projection: "a.id") { $0.text(0) }
            if isUnboundedFullScan && criteria.includeTrashed {
                knownAssetRowCount = ids.count
            }
            if ids.count <= assetCache.countLimit || !isUnboundedFullScan {
                let hydrated = try hydrateAssets(forOrderedIDs: ids)
                if isUnboundedFullScan {
                    let scanKey = FullScanCacheKey(includeTrashed: criteria.includeTrashed, sortBy: criteria.sortBy)
                    if cachedFullScanAssets.count >= 4 { cachedFullScanAssets.removeAll(keepingCapacity: true) }
                    cachedFullScanAssets[scanKey] = (assetCacheRevision, hydrated)
                }
                return hydrated
            }
        }

        let populateCache = !(isUnboundedFullScan && exceedsCacheCapacity)
        let decoded = try assetQuery(criteria, limit: limit, projection: "a.id, a.payload") { row -> AssetRecord in
            let id = row.text(0)
            if let hit = assetCache.object(forKey: id as NSString) {
                return hit.record
            }
            let (record, size) = try decodeWithSize(AssetRecord.self, row, column: 1)
            if populateCache {
                assetCache.setObject(CachedAssetBox(record), forKey: id as NSString, cost: max(256, size))
            }
            return record
        }
        if isUnboundedFullScan {
            if criteria.includeTrashed {
                knownAssetRowCount = decoded.count
            }
            let scanKey = FullScanCacheKey(includeTrashed: criteria.includeTrashed, sortBy: criteria.sortBy)
            if cachedFullScanAssets.count >= 4 { cachedFullScanAssets.removeAll(keepingCapacity: true) }
            cachedFullScanAssets[scanKey] = (assetCacheRevision, decoded)
        }
        if !decoded.isEmpty && populateCache {
            hasWarmAssetCache = true
        }
        return decoded
    }

    public func fetchRecentAssets(limit: Int) throws -> [AssetRecord] {
        guard limit > 0 else { return [] }
        syncExternalDataVersionIfNeeded()
        if let cached = cachedRecentAssets,
           cached.revision == assetCacheRevision,
           cached.limit >= limit {
            return cached.assets.count <= limit ? cached.assets : Array(cached.assets.prefix(limit))
        }
        var pickedIDs: [String] = []
        pickedIDs.reserveCapacity(limit)
        var primaryByGroup: [String: String] = [:]
        var cursor: (activity: Double, id: String)?
        var batchSize = min(max(limit * 2, 32), 256)

        while pickedIDs.count < limit {
            let rows: [(id: String, activity: Double, groupID: String)]
            if let cursor {
                rows = try connection.query("""
                    SELECT id, activity_time, version_group_id
                    FROM assets
                    WHERE trashed = 0
                      AND (activity_time < ?1 OR (activity_time = ?1 AND id > ?2))
                    ORDER BY activity_time DESC, id ASC
                    LIMIT ?3
                    """, [.real(cursor.activity), .text(cursor.id), .integer(Int64(batchSize))]) { row in
                    (row.text(0), row.real(1), row.text(2))
                }
            } else {
                rows = try connection.query("""
                    SELECT id, activity_time, version_group_id
                    FROM assets
                    WHERE trashed = 0
                    ORDER BY activity_time DESC, id ASC
                    LIMIT ?1
                    """, [.integer(Int64(batchSize))]) { row in
                    (row.text(0), row.real(1), row.text(2))
                }
            }
            if rows.isEmpty { break }

            for (id, _, groupID) in rows {
                if groupID.isEmpty {
                    pickedIDs.append(id)
                } else {
                    let primaryID: String
                    if let cached = primaryByGroup[groupID] {
                        primaryID = cached
                    } else {
                        let resolved = try connection.query("""
                            SELECT id FROM assets
                            WHERE version_group_id = ?1 AND trashed = 0
                            ORDER BY version_pinned DESC, version_number DESC, created DESC, id DESC
                            LIMIT 1
                            """, [.text(groupID)]) { $0.text(0) }.first ?? id
                        primaryByGroup[groupID] = resolved
                        primaryID = resolved
                    }
                    if id == primaryID {
                        pickedIDs.append(id)
                    }
                }
                if pickedIDs.count == limit { break }
            }

            if pickedIDs.count == limit || rows.count < batchSize {
                break
            }
            if let last = rows.last {
                cursor = (last.activity, last.id)
            }
            batchSize = min(batchSize * 2, 1_024)
        }
        let hydrated = try hydrateAssets(forOrderedIDs: pickedIDs)
        cachedRecentAssets = (assetCacheRevision, limit, hydrated)
        return hydrated
    }

    private func hydrateAssets(forOrderedIDs ids: [String]) throws -> [AssetRecord] {
        guard !ids.isEmpty else { return [] }
        var resolved: [AssetRecord?] = Array(repeating: nil, count: ids.count)
        var missingIndicesByID: [String: [Int]] = [:]
        var missingUniqueIDs: [String] = []
        for (idx, id) in ids.enumerated() {
            if let hit = assetCache.object(forKey: id as NSString) {
                resolved[idx] = hit.record
            } else {
                if missingIndicesByID[id] == nil {
                    missingUniqueIDs.append(id)
                }
                missingIndicesByID[id, default: []].append(idx)
            }
        }
        if !missingUniqueIDs.isEmpty {
            let chunkSize = 400
            for start in stride(from: 0, to: missingUniqueIDs.count, by: chunkSize) {
                let slice = missingUniqueIDs[start..<min(missingUniqueIDs.count, start + chunkSize)]
                let sql = "SELECT id, payload FROM assets WHERE id IN (\(Self.placeholders(slice.count)))"
                let args = slice.map(SQLValue.text)
                let rows = try connection.query(sql, args, cacheStatement: slice.count <= 4) { row -> (String, AssetRecord, Int) in
                    let id = row.text(0)
                    let (record, size) = try decodeWithSize(AssetRecord.self, row, column: 1)
                    return (id, record, size)
                }
                for (id, record, size) in rows {
                    assetCache.setObject(CachedAssetBox(record), forKey: id as NSString, cost: max(256, size))
                    if let positions = missingIndicesByID[id] {
                        for pos in positions {
                            resolved[pos] = record
                        }
                    }
                }
            }
            hasWarmAssetCache = true
        }
        var out: [AssetRecord] = []
        out.reserveCapacity(ids.count)
        for item in resolved {
            if let item { out.append(item) }
        }
        return out
    }

    func searchRanks(_ query: String) throws -> [UUID: Double] {
        guard !SearchText.ftsQuery(query).isEmpty else { return [:] }
        let criteria = FilterCriteria(searchQuery: query, sortBy: .relevance)
        let matches = try assetQuery(criteria, projection: "a.id") { UUID(uuidString: $0.text(0)) }.compactMap { $0 }
        return Dictionary(uniqueKeysWithValues: matches.enumerated().map {
            ($0.element, 1 / (1 + Double($0.offset) / Double(max(8, matches.count / 4))))
        })
    }

    private func folderChildrenMap() throws -> [UUID: [UUID]] {
        syncExternalDataVersionIfNeeded()
        if let cached = cachedFolderChildren {
            return cached
        }
        let rows = try connection.query(
            "SELECT id, json_extract(CAST(payload AS TEXT), '$.parentID') FROM folders"
        ) { row -> (UUID?, UUID?) in
            let id = UUID(uuidString: row.text(0))
            let parentText = row.text(1)
            let parentID = parentText.isEmpty ? nil : UUID(uuidString: parentText)
            return (id, parentID)
        }
        var childrenByParent: [UUID: [UUID]] = [:]
        for (id, parentID) in rows {
            if let id, let parentID {
                childrenByParent[parentID, default: []].append(id)
            }
        }
        cachedFolderChildren = childrenByParent
        return childrenByParent
    }

    private func folderSubtreeIDs(rootID: UUID) throws -> [UUID] {
        let childrenByParent = try folderChildrenMap()
        var result: [UUID] = [rootID]
        var seen: Set<UUID> = [rootID]
        var queue: [UUID] = [rootID]
        while let current = queue.popLast() {
            for childID in childrenByParent[current] ?? [] where seen.insert(childID).inserted {
                result.append(childID)
                queue.append(childID)
            }
        }
        return result
    }

    private func assetQuery<T>(
        _ filters: FilterCriteria, limit: Int? = nil, projection: String = "a.payload", read: (SQLRow) throws -> T
    ) throws -> [T] {
        var clauses: [String] = []
        var args: [SQLValue] = []
        var hasDynamicList = false
        func constrain(_ predicate: String, _ values: SQLValue...) {
            clauses.append(predicate)
            args.append(contentsOf: values)
        }

        if filters.onlyTrashed { constrain("a.trashed=1") }
        else if !filters.includeTrashed { constrain("a.trashed=0") }
        if filters.onlyInbox { constrain("a.folder_id IS NULL AND a.trashed=0") }
        if let folder = filters.folderID {
            if filters.includeSubfolders {
                let subtreeIDs = try folderSubtreeIDs(rootID: folder)
                if subtreeIDs.count == 1 {
                    constrain("a.folder_id=?", .text(subtreeIDs[0].uuidString))
                } else {
                    if subtreeIDs.count > 4 { hasDynamicList = true }
                    clauses.append("a.folder_id IN (\(Self.placeholders(subtreeIDs.count)))")
                    args += subtreeIDs.map { SQLValue.text($0.uuidString) }
                }
            } else {
                constrain("a.folder_id=?", .text(folder.uuidString))
            }
        }
        if let shape = filters.shape { constrain("a.shape=?", .text(shape.rawValue)) }
        if filters.minRating > 0 { constrain("a.rating>=?", .integer(Int64(filters.minRating))) }
        if filters.onlyPinnedOffline { constrain("a.pinned=1") }
        if let days = filters.onlyRecentDays {
            constrain("a.created>=?", .real(Date().timeIntervalSince1970 - Double(max(0, days)) * 86_400))
        }
        if !filters.kinds.isEmpty {
            let kinds = filters.kinds.map(\.rawValue).sorted()
            let includesVideo = filters.kinds.contains(.video)
            if kinds.count == 1 && !includesVideo {
                constrain("a.kind=?", .text(kinds[0]))
            } else {
                if kinds.count > 4 { hasDynamicList = true }
                let matchKind = "a.kind IN (\(Self.placeholders(kinds.count)))"
                if includesVideo {
                    clauses.append("(\(matchKind) OR a.is_video_bookmark = 1)")
                } else {
                    clauses.append(matchKind)
                }
                args += kinds.map(SQLValue.text)
            }
        }
        if filters.onlyUntagged { constrain("NOT EXISTS (SELECT 1 FROM asset_tags WHERE asset_id=a.id)") }
        for tag in filters.tags.sorted() {
            constrain("EXISTS (SELECT 1 FROM asset_tags WHERE asset_id=a.id AND tag=?)", .text(tag))
        }
        if let hex = filters.selectedColorHex {
            let color = LabColor.fromHex(hex)
            let tolerance = max(0, filters.colorTolerance)
            let tolSq = tolerance * tolerance
            constrain("""
                a.id IN (SELECT c.asset_id FROM asset_colors c
                    WHERE c.l BETWEEN ? AND ? AND c.a BETWEEN ? AND ? AND c.b BETWEEN ? AND ?
                      AND (c.l-?)*(c.l-?)+(c.a-?)*(c.a-?)+(c.b-?)*(c.b-?)<=?)
                """,
                .real(color.l - tolerance), .real(color.l + tolerance),
                .real(color.a - tolerance), .real(color.a + tolerance),
                .real(color.b - tolerance), .real(color.b + tolerance),
                .real(color.l), .real(color.l),
                .real(color.a), .real(color.a),
                .real(color.b), .real(color.b),
                .real(tolSq)
            )
        }
        let trimmedSearch = filters.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = SearchText.ftsQuery(trimmedSearch)
        if !query.isEmpty {
            constrain("assets_fts MATCH ?", .text(query))
        } else if !trimmedSearch.isEmpty {
            // Emoji / punctuation / symbol-only search terms have no FTS5 tokens; fall back to
            // literal substring matching against user-facing fields instead of returning every asset.
            let escaped = trimmedSearch
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            let pattern = SQLValue.text("%\(escaped)%")
            constrain("""
                (a.title LIKE ? ESCAPE '\\'
                 OR COALESCE(json_extract(CAST(a.payload AS TEXT), '$.notes'), '') LIKE ? ESCAPE '\\'
                 OR COALESCE(json_extract(CAST(a.payload AS TEXT), '$.fileName'), '') LIKE ? ESCAPE '\\'
                 OR COALESCE(
                     (SELECT dc.plain_text FROM document_content_cache dc
                      WHERE dc.asset_id=a.id AND dc.content_hash=json_extract(CAST(a.payload AS TEXT), '$.contentHash')),
                     json_extract(CAST(a.payload AS TEXT), '$.ocrText'), ''
                 ) LIKE ? ESCAPE '\\'
                 OR COALESCE(json_extract(CAST(a.payload AS TEXT), '$.aiDescription'), '') LIKE ? ESCAPE '\\'
                 OR EXISTS (SELECT 1 FROM asset_tags t WHERE t.asset_id=a.id AND t.tag LIKE ? ESCAPE '\\'))
                """, pattern, pattern, pattern, pattern, pattern, pattern)
        }
        let source = query.isEmpty ? "assets a" : "assets_fts JOIN assets a ON a.rowid=assets_fts.rowid"
        let order = switch filters.sortBy {
        case .newest, .custom: "a.created DESC"
        case .oldest: "a.created"
        case .nameAsc: "a.title COLLATE NOCASE"
        case .ratingDesc: "a.rating DESC, a.created DESC"
        case .fileSizeDesc: "a.size DESC, a.created DESC"
        case .relevance:
            query.isEmpty ? "a.created DESC" : "bm25(assets_fts, 8, 3, 1, 5, 2, 2, 1, 3, 2), a.created DESC"
        }
        let filter = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let page: String
        if let limit {
            page = " LIMIT ?"
            args.append(.integer(Int64(max(0, limit))))
        } else {
            page = ""
        }
        return try connection.query(
            "SELECT \(projection) FROM \(source)\(filter) ORDER BY \(order), a.id\(page)",
            args,
            cacheStatement: !hasDynamicList,
            read: read
        )
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }

    public func fetchFolders() throws -> [FolderRecord] {
        var countsByFolderID: [String: Int] = [:]
        _ = try connection.query("""
            SELECT folder_id, COUNT(*)
            FROM assets
            WHERE trashed = 0 AND folder_id IS NOT NULL
            GROUP BY folder_id
            """) { row in
            countsByFolderID[row.text(0)] = Int(row.integer(1))
        }
        return try connection.query("SELECT id, payload FROM folders") { row in
            let id = row.text(0)
            var folder = try decode(FolderRecord.self, row, column: 1)
            folder.assetCount = countsByFolderID[id] ?? 0
            return folder
        }.sorted { ($0.sortOrder, $0.name, $0.id.uuidString) < ($1.sortOrder, $1.name, $1.id.uuidString) }
    }

    public func folder(id: UUID) throws -> FolderRecord? {
        try connection.query("SELECT payload FROM folders WHERE id=?", [.text(id.uuidString)]) {
            try decode(FolderRecord.self, $0)
        }.first
    }

    public func upsertFolder(_ folder: FolderRecord) throws { try put(folder) }

    func put(_ folder: FolderRecord) throws {
        syncExternalDataVersionIfNeeded()
        try connection.execute("""
            INSERT INTO folders VALUES (?,?,?) ON CONFLICT(id) DO UPDATE SET drive_id=excluded.drive_id, payload=excluded.payload
            """, [.text(folder.id.uuidString), SQLValue(folder.driveFolderID), .blob(try encoder.encode(folder))])
        cachedFolderChildren = nil
    }

    func removeFolder(_ id: UUID) throws {
        syncExternalDataVersionIfNeeded()
        try connection.execute("DELETE FROM folders WHERE id=?", [.text(id.uuidString)])
        cachedFolderChildren = nil
    }

    public func fetchTagCounts() throws -> [TagCount] {
        syncExternalDataVersionIfNeeded()
        if let cachedTagCounts {
            return cachedTagCounts
        }
        let rows = try connection.query("""
            SELECT tag, COUNT(*) n FROM asset_tags t JOIN assets a ON t.asset_id=a.id
            WHERE a.trashed=0 GROUP BY tag ORDER BY n DESC, tag
            """) { TagCount(name: $0.text(0), count: Int($0.integer(1))) }
        // SQLite COLLATE NOCASE only folds ASCII A-Z; merge non-ASCII case variants (e.g. "Über"/"über")
        // so downstream lowercased dictionaries never collide on duplicate keys.
        var merged: [String: (name: String, bestCount: Int, total: Int)] = [:]
        var keyOrder: [String] = []
        for row in rows {
            let key = row.name.lowercased()
            if var existing = merged[key] {
                existing.total += row.count
                if row.count > existing.bestCount {
                    existing.name = row.name
                    existing.bestCount = row.count
                }
                merged[key] = existing
            } else {
                merged[key] = (row.name, row.count, row.count)
                keyOrder.append(key)
            }
        }
        let result = keyOrder.compactMap { merged[$0] }
            .map { TagCount(name: $0.name, count: $0.total) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        cachedTagCounts = result
        return result
    }

    public func inboxCount() throws -> Int {
        syncExternalDataVersionIfNeeded()
        if let cachedInboxCount {
            return cachedInboxCount
        }
        let count = Int(try connection.query(
            "SELECT COUNT(DISTINCT COALESCE(version_group_id, id)) FROM assets WHERE folder_id IS NULL AND trashed=0"
        ) {
            $0.integer(0)
        }.first ?? 0)
        cachedInboxCount = count
        return count
    }

    /// Lightweight SQL aggregation returning the top tags per folder without decoding `AssetRecord` JSON payloads.
    func folderTopTags(limitPerFolder: Int = 6) throws -> [UUID: [String]] {
        syncExternalDataVersionIfNeeded()
        guard limitPerFolder > 0 else { return [:] }
        let rows = try connection.query("""
            SELECT a.folder_id, t.tag, COUNT(*) AS n
            FROM assets a
            JOIN asset_tags t ON t.asset_id = a.id
            WHERE a.trashed = 0 AND a.folder_id IS NOT NULL
            GROUP BY a.folder_id, t.tag
            ORDER BY a.folder_id, n DESC, t.tag
            """) { (UUID(uuidString: $0.text(0)), $0.text(1)) }
        var out: [UUID: [String]] = [:]
        for (folderID, tag) in rows {
            guard let folderID else { continue }
            var tags = out[folderID] ?? []
            if tags.count < limitPerFolder {
                tags.append(tag)
                out[folderID] = tags
            }
        }
        return out
    }

    func isEmpty() throws -> Bool {
        try connection.query("SELECT 1 FROM assets UNION ALL SELECT 1 FROM boards UNION ALL SELECT 1 FROM folders LIMIT 1") {
            $0.integer(0)
        }.isEmpty
    }

    public func fetchBoards() throws -> [MoodboardDocument] {
        try connection.query("SELECT payload FROM boards") { try decode(MoodboardDocument.self, $0) }
            .sorted { ($0.updatedAt, $0.id.uuidString) > ($1.updatedAt, $1.id.uuidString) }
    }

    public func board(id: UUID) throws -> MoodboardDocument? {
        try connection.query("SELECT payload FROM boards WHERE id=?", [.text(id.uuidString)]) {
            try decode(MoodboardDocument.self, $0)
        }.first
    }

    public func upsertBoard(_ board: MoodboardDocument) throws {
        try transaction { db in try db.put(board) }
    }

    func put(_ board: MoodboardDocument) throws {
        let id = SQLValue.text(board.id.uuidString)
        try connection.execute("""
            INSERT INTO boards VALUES (?,?,?) ON CONFLICT(id) DO UPDATE SET pinned=excluded.pinned, payload=excluded.payload
            """, [id, .integer(board.pinnedOffline ? 1 : 0), .blob(try encoder.encode(board))])
        try connection.execute("DELETE FROM board_assets WHERE board_id=?", [id])
        for asset in Set(board.referencedAssetIDs) {
            try connection.execute("INSERT INTO board_assets VALUES (?,?)", [id, .text(asset.uuidString)])
        }
    }

    func removeBoard(_ id: UUID) throws {
        try connection.execute("DELETE FROM boards WHERE id=?", [.text(id.uuidString)])
    }

    func protectedAssetIDs() throws -> Set<UUID> {
        try Set(connection.query("""
            SELECT id FROM assets WHERE pinned=1
            UNION SELECT asset_id FROM board_assets a JOIN boards b ON a.board_id=b.id WHERE b.pinned=1
            """) { UUID(uuidString: $0.text(0)) }.compactMap { $0 })
    }

    func isProtectedAsset(_ id: UUID) throws -> Bool {
        try !connection.query("""
            SELECT 1 FROM assets WHERE id = ?1 AND pinned = 1
            UNION ALL
            SELECT 1 FROM board_assets a JOIN boards b ON a.board_id = b.id
            WHERE a.asset_id = ?1 AND b.pinned = 1
            LIMIT 1
            """, [.text(id.uuidString)]) { _ in true }.isEmpty
    }

    public func quickJump(query: String, limit: Int) throws -> [QuickJumpMatch] {
        guard limit > 0 else { return [] }
        let normalizedQuery = SearchText.normalize(query)
        var matches: [QuickJumpMatch] = []
        func add(_ title: String, _ kind: QuickJumpKind, _ subtitle: String, _ uuid: UUID?, _ tag: String? = nil) {
            guard let score = SearchText.fuzzyScore(normalizedQuery: normalizedQuery, candidate: title) else { return }
            matches.append(QuickJumpMatch(id: kind.rawValue + "-" + (uuid?.uuidString ?? title), kind: kind,
                                          title: title, subtitle: subtitle, targetUUID: uuid, tagName: tag, score: score))
        }
        let boardRows = try connection.query("""
            SELECT id,
                   COALESCE(json_extract(CAST(payload AS TEXT), '$.title'), ''),
                   COALESCE(json_array_length(CAST(payload AS TEXT), '$.nodes'), 0)
            FROM boards
            """) { row in
            (UUID(uuidString: row.text(0)), row.text(1), Int(row.integer(2)))
        }
        for (id, title, nodeCount) in boardRows {
            if let id { add(title, .moodboard, "情绪板，\(nodeCount) 项", id) }
        }
        let folderRows = try connection.query(
            "SELECT id, COALESCE(json_extract(CAST(payload AS TEXT), '$.name'), '') FROM folders"
        ) { row in
            (UUID(uuidString: row.text(0)), row.text(1))
        }
        for (id, name) in folderRows {
            if let id { add(name, .folder, "文件夹", id) }
        }
        for tag in try fetchTagCounts() { add(tag.name, .tag, "标签，\(tag.count) 项", nil, tag.name) }
        let filters = FilterCriteria(searchQuery: query, sortBy: .relevance)
        let assetHits = try assetQuery(
            filters,
            limit: max(60, limit),
            projection: "a.id, a.title, a.kind"
        ) { row -> (UUID?, String, MediaKind) in
            (UUID(uuidString: row.text(0)), row.text(1), MediaKind(rawValue: row.text(2)) ?? .image)
        }
        for (id, title, kind) in assetHits {
            guard let id else { continue }
            let score = SearchText.fuzzyScore(normalizedQuery: normalizedQuery, candidate: title) ?? 0.55
            matches.append(QuickJumpMatch(id: "asset-\(id)", kind: .asset, title: title,
                                          subtitle: kind.localizedLabel, targetUUID: id, score: score))
        }
        return Array(matches.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return ($0.title, $0.id) < ($1.title, $1.id)
        }.prefix(limit))
    }

    private func decode<T: Decodable>(_ type: T.Type, _ row: SQLRow, column: Int32 = 0) throws -> T {
        try row.withBlobBytes(column) { data in
            guard let data else { throw LibraryDatabaseError("Missing persisted \(type) payload.") }
            return try decoder.decode(type, from: data)
        }
    }

    private func decodeWithSize<T: Decodable>(_ type: T.Type, _ row: SQLRow, column: Int32 = 0) throws -> (T, Int) {
        try row.withBlobBytes(column) { data in
            guard let data else { throw LibraryDatabaseError("Missing persisted \(type) payload.") }
            return (try decoder.decode(type, from: data), data.count)
        }
    }

    func state<T: Decodable>(_ key: String, as type: T.Type = T.self) throws -> T? {
        try connection.query("SELECT payload FROM sync_state WHERE key=?", [.text(key)]) { try decode(type, $0) }.first
    }

    private static func binaryPrefixUpperBound(_ prefix: String) -> String? {
        var bytes = Array(prefix.utf8)
        while let last = bytes.last {
            if last < 0xFF {
                bytes[bytes.count - 1] = last &+ 1
                return String(bytes: bytes, encoding: .utf8)
            }
            bytes.removeLast()
        }
        return nil
    }

    func states<T: Decodable>(withPrefix prefix: String, as type: T.Type) throws -> [(String, T)] {
        if prefix.isEmpty {
            return try connection.query("SELECT key,payload FROM sync_state") {
                try ($0.text(0), decode(type, $0, column: 1))
            }
        }
        if let upperBound = Self.binaryPrefixUpperBound(prefix) {
            return try connection.query(
                "SELECT key,payload FROM sync_state WHERE key >= ? AND key < ?",
                [.text(prefix), .text(upperBound)]
            ) {
                try ($0.text(0), decode(type, $0, column: 1))
            }
        }
        return try connection.query("SELECT key,payload FROM sync_state WHERE substr(key,1,length(?1))=?1", [.text(prefix)]) {
            try ($0.text(0), decode(type, $0, column: 1))
        }
    }

    func setState<T: Encodable>(_ key: String, _ value: T?) throws {
        if key == "deviceID" {
            cachedDeviceID = nil
        } else if key.hasPrefix("projection."), !key.dropFirst("projection.".count).contains(".") {
            let name = String(key.dropFirst("projection.".count))
            migratedProjections.remove(name)
        }
        if let value {
            try connection.execute("INSERT OR REPLACE INTO sync_state VALUES (?,?)", [.text(key), .blob(try encoder.encode(value))])
        } else {
            try connection.execute("DELETE FROM sync_state WHERE key=?", [.text(key)])
        }
    }

    func appendOp<T: Encodable>(_ value: T) throws {
        let encoded = try encoder.encode(value)
        if let syncOp = value as? SyncOperation {
            let assetID: String?
            let touchesContent: Int64
            if case .asset(let changes) = syncOp.change {
                assetID = changes.id.uuidString
                touchesContent = changes.touchesContent ? 1 : 0
            } else {
                assetID = nil
                touchesContent = 0
            }
            let projectLocation: Int64 = (syncOp.projectLocation ?? true) ? 1 : 0
            try connection.execute(
                "INSERT INTO sync_ops(payload, asset_id, touches_content, project_location) VALUES (?, ?, ?, ?)",
                [.blob(encoded), SQLValue(assetID), .integer(touchesContent), .integer(projectLocation)]
            )
        } else {
            try connection.execute("INSERT INTO sync_ops(payload) VALUES (?)", [.blob(encoded)])
        }
    }

    func pendingOps<T: Decodable>(as type: T.Type, limit: Int) throws -> [(Int64, T)] {
        try connection.query("SELECT seq,payload FROM sync_ops ORDER BY seq LIMIT ?", [.integer(Int64(limit))]) {
            try ($0.integer(0), decode(type, $0, column: 1))
        }
    }

    func pendingOps<T: Decodable>(afterSeq: Int64, as type: T.Type, limit: Int) throws -> [(Int64, T)] {
        try connection.query(
            "SELECT seq,payload FROM sync_ops WHERE seq>? ORDER BY seq LIMIT ?",
            [.integer(afterSeq), .integer(Int64(limit))]
        ) {
            try ($0.integer(0), decode(type, $0, column: 1))
        }
    }

    func pendingContentAssetIDs(afterSeq: Int64 = 0, matching assetID: UUID? = nil) throws -> Set<UUID> {
        let rows = try connection.query("""
            SELECT DISTINCT asset_id
            FROM sync_ops
            WHERE touches_content = 1
              AND project_location != 0
              AND seq > ?1
              AND (?2 IS NULL OR asset_id = ?2)
              AND asset_id IS NOT NULL
            """, [.integer(afterSeq), assetID.map { .text($0.uuidString) } ?? .null]) { $0.text(0) }
        return Set(rows.compactMap(UUID.init(uuidString:)))
    }

    func acknowledgeOps(through seq: Int64) throws {
        try connection.execute("DELETE FROM sync_ops WHERE seq<=?", [.integer(seq)])
    }

    func pendingOpCount() throws -> Int {
        Int(try connection.query("SELECT COUNT(*) FROM sync_ops") { $0.integer(0) }.first ?? 0)
    }

    func pendingOpCount(afterSeq: Int64) throws -> Int {
        Int(try connection.query("SELECT COUNT(*) FROM sync_ops WHERE seq>?", [.integer(afterSeq)]) { $0.integer(0) }.first ?? 0)
    }

    func maxPendingOpSeq() throws -> Int64 {
        try connection.query("SELECT COALESCE(MAX(seq), 0) FROM sync_ops") { $0.integer(0) }.first ?? 0
    }

    func clearMigrationSyncState() throws {
        migratedProjections.removeAll(keepingCapacity: true)
        try connection.execute("DELETE FROM sync_ops")
        try connection.execute("""
            DELETE FROM sync_state
            WHERE key LIKE 'remote.%'
               OR key LIKE 'local.delete.%'
               OR key LIKE 'deleted.drive.%'
               OR key LIKE 'deleted.folder.%'
               OR key LIKE 'clock.%'
               OR key LIKE 'projection.%'
            """)
        // Ensure trashed assets also drop stale old-backend drive bindings during backend migration.
        for var trashed in try fetchAssets(matching: FilterCriteria(onlyTrashed: true)) where trashed.driveFileID != nil {
            trashed.driveFileID = nil
            try put(trashed)
        }
    }

    func removeOriginalCacheEntries(_ ids: [UUID]) throws {
        for id in ids {
            try connection.execute("DELETE FROM original_cache WHERE asset_id=?", [.text(id.uuidString)])
        }
    }

    func touchOriginal(_ id: UUID, now: Date = Date()) throws {
        try connection.execute("INSERT OR REPLACE INTO original_cache VALUES (?,?)", [
            .text(id.uuidString), .real(now.timeIntervalSince1970)
        ])
    }

    func originalAccessTimes() throws -> [UUID: Date] {
        let entries = try connection.query("SELECT asset_id,accessed_at FROM original_cache") {
            (UUID(uuidString: $0.text(0)), Date(timeIntervalSince1970: $0.real(1)))
        }
        return Dictionary(uniqueKeysWithValues: entries.compactMap { id, date in id.map { ($0, date) } })
    }

    public func saveVector(_ vector: AssetVector, for id: UUID) throws {
        let current = try self.vector(for: id)
        let feature = vector.featurePrint ?? current?.featurePrint
        let embedding = vector.embedding ?? current?.embedding
        let model = vector.embedding == nil ? current?.embeddingModel : vector.embeddingModel
        let precision = vector.embedding == nil ? current?.precision ?? .float16 : vector.precision
        try connection.execute(
            "INSERT OR REPLACE INTO asset_vectors VALUES (?,?,?,?,?)",
            [.text(id.uuidString), SQLValue(feature), SQLValue(embedding.map { precision.encode($0) }),
             .integer(Int64(precision.rawValue)), SQLValue(model)]
        )
        cachedVectorSnapshot = nil
        vectorCacheRevision &+= 1
    }

    /// Returns a revision-validated in-memory snapshot of asset vectors with pre-L2-normalized
    /// Float32 embeddings (for hardware `vDSP_dotpr` cosine) and bounded pre-unarchived
    /// `VNFeaturePrintObservation` instances, invalidated automatically on vector writes,
    /// transaction rollbacks, and external SQLite `PRAGMA data_version` changes.
    func preparedVectorSnapshot() throws -> PreparedVectorSnapshot {
        syncExternalDataVersionIfNeeded()
        if let cachedVectorSnapshot, cachedVectorSnapshot.revision == vectorCacheRevision {
            return cachedVectorSnapshot
        }
        let allVectors = try vectors()
        let maxUnitCache = 32_000
        let maxFeaturePrintCache = 16_000
        var unitEmbeddings: [UUID: PreparedUnitEmbedding] = [:]
        unitEmbeddings.reserveCapacity(min(allVectors.count, maxUnitCache))
        var featurePrints: [UUID: UncheckedFeaturePrintBox] = [:]
        featurePrints.reserveCapacity(min(allVectors.count, maxFeaturePrintCache))
        var matrixBuilders: [EmbeddingMatrixKey: (ids: [UUID], idToRow: [UUID: Int], flat: [Float])] = [:]

        for (id, vec) in allVectors {
            if unitEmbeddings.count < maxUnitCache, let emb = vec.embedding, !emb.isEmpty {
                var sumSq: Float = 0
                vDSP_svesq(emb, 1, &sumSq, vDSP_Length(emb.count))
                if sumSq > 0, sumSq.isFinite {
                    var norm = sqrtf(sumSq)
                    var unit = [Float](repeating: 0, count: emb.count)
                    vDSP_vsdiv(emb, 1, &norm, &unit, 1, vDSP_Length(emb.count))
                    unitEmbeddings[id] = PreparedUnitEmbedding(model: vec.embeddingModel, unit: unit)
                    let key = EmbeddingMatrixKey(model: vec.embeddingModel, dimension: emb.count)
                    var builder = matrixBuilders[key] ?? ([], [:], [])
                    let rowIndex = builder.ids.count
                    builder.ids.append(id)
                    builder.idToRow[id] = rowIndex
                    builder.flat.append(contentsOf: unit)
                    matrixBuilders[key] = builder
                }
            }
            if featurePrints.count < maxFeaturePrintCache, let fpData = vec.featurePrint, !fpData.isEmpty {
                let obs: VNFeaturePrintObservation? = autoreleasepool {
                    VisionAnalyzer.unarchiveFeaturePrint(fpData)
                }
                if let obs {
                    featurePrints[id] = UncheckedFeaturePrintBox(observation: obs)
                }
            }
        }
        var embeddingMatrices: [EmbeddingMatrixKey: PreparedEmbeddingMatrix] = [:]
        embeddingMatrices.reserveCapacity(matrixBuilders.count)
        for (key, builder) in matrixBuilders {
            embeddingMatrices[key] = PreparedEmbeddingMatrix(
                model: key.model,
                dimension: key.dimension,
                ids: builder.ids,
                idToRow: builder.idToRow,
                rowMajorUnits: builder.flat
            )
        }
        let snapshot = PreparedVectorSnapshot(
            revision: vectorCacheRevision,
            vectors: allVectors,
            unitEmbeddings: unitEmbeddings,
            featurePrints: featurePrints,
            embeddingMatrices: embeddingMatrices
        )
        cachedVectorSnapshot = snapshot
        return snapshot
    }

    /// Returns a revision-validated map of normalized manual+suggested tag sets for all active assets,
    /// eliminating repeated `SearchText.normalize` + `Set<String>` allocations on curator queries.
    func preparedNormalizedTags(for activeAssets: [AssetRecord]) -> [UUID: Set<String>] {
        syncExternalDataVersionIfNeeded()
        if let cached = cachedNormalizedAssetTags, cached.revision == assetCacheRevision {
            return cached.map
        }
        var tagMap: [UUID: Set<String>] = [:]
        tagMap.reserveCapacity(activeAssets.count)
        for asset in activeAssets where !asset.tags.isEmpty || !asset.suggestedTags.isEmpty {
            var set = Set<String>()
            for t in asset.tags {
                let n = SearchText.normalize(t)
                if !n.isEmpty { set.insert(n) }
            }
            for t in asset.suggestedTags {
                let n = SearchText.normalize(t)
                if !n.isEmpty { set.insert(n) }
            }
            if !set.isEmpty {
                tagMap[asset.id] = set
            }
        }
        cachedNormalizedAssetTags = (assetCacheRevision, tagMap)
        return tagMap
    }

    struct RawVectorRow: Sendable {
        let id: UUID
        let featurePrint: Data?
        let embeddingBlob: Data?
        let precision: EmbeddingPrecision
        let embeddingModel: String?
    }

    /// Reads raw binary vector blobs for a 2-hex UUID shard prefix without decoding or re-encoding Float16 arrays.
    func rawVectors(forHexPrefix prefix: String) throws -> [RawVectorRow] {
        syncExternalDataVersionIfNeeded()
        let upper = prefix.uppercased()
        guard !upper.isEmpty, let upperBound = Self.binaryPrefixUpperBound(upper) else { return [] }
        return try connection.query(
            "SELECT asset_id, feature_print, embedding, precision, embedding_model FROM asset_vectors WHERE asset_id >= ? AND asset_id < ?",
            [.text(upper), .text(upperBound)]
        ) { row -> RawVectorRow? in
            guard let id = UUID(uuidString: row.text(0)) else { return nil }
            let precision = EmbeddingPrecision(rawValue: Int(row.integer(3))) ?? .float16
            let model = row.text(4)
            return RawVectorRow(
                id: id,
                featurePrint: row.blob(1),
                embeddingBlob: row.blob(2),
                precision: precision,
                embeddingModel: model.isEmpty ? nil : model
            )
        }.compactMap { $0 }
    }

    public func vector(for id: UUID) throws -> AssetVector? {
        try connection.query("SELECT feature_print,embedding,precision,embedding_model FROM asset_vectors WHERE asset_id=?", [
            .text(id.uuidString)
        ], read: Self.readVector).first
    }

    func vectors() throws -> [UUID: AssetVector] {
        let values = try connection.query("SELECT feature_print,embedding,precision,embedding_model,asset_id FROM asset_vectors") {
            (UUID(uuidString: $0.text(4)), Self.readVector($0))
        }
        return Dictionary(uniqueKeysWithValues: values.compactMap { id, vector in id.map { ($0, vector) } })
    }

    /// Lightweight projection loading ONLY serialized Apple Vision `feature_print` blobs without decoding semantic embedding vectors.
    func featurePrints() throws -> [UUID: Data] {
        let rows = try connection.query(
            "SELECT asset_id, feature_print FROM asset_vectors WHERE feature_print IS NOT NULL"
        ) { row -> (UUID, Data)? in
            guard let id = UUID(uuidString: row.text(0)),
                  let fp = row.blob(1), !fp.isEmpty else { return nil }
            return (id, fp)
        }
        var out: [UUID: Data] = [:]
        out.reserveCapacity(rows.count)
        for item in rows {
            if let (id, fp) = item { out[id] = fp }
        }
        return out
    }

    func embeddings(forModel model: String) throws -> [UUID: [Float]] {
        let rows = try connection.query(
            "SELECT asset_id, embedding, precision FROM asset_vectors WHERE embedding_model=? AND embedding IS NOT NULL",
            [.text(model)]
        ) { row -> (UUID, [Float])? in
            guard let id = UUID(uuidString: row.text(0)) else { return nil }
            let precision = EmbeddingPrecision(rawValue: Int(row.integer(2))) ?? .float16
            guard let values = row.withBlobBytes(1, { $0.map(precision.decode) }) else { return nil }
            return (id, values)
        }
        var out: [UUID: [Float]] = [:]
        out.reserveCapacity(rows.count)
        for item in rows {
            if let (id, vec) = item { out[id] = vec }
        }
        return out
    }

    private static func readVector(_ row: SQLRow) -> AssetVector {
        let precision = EmbeddingPrecision(rawValue: Int(row.integer(2))) ?? .float16
        let model = row.text(3)
        let embedding = row.withBlobBytes(1) { $0.map(precision.decode) }
        return AssetVector(featurePrint: row.blob(0), embedding: embedding,
                           embeddingModel: model.isEmpty ? nil : model, precision: precision)
    }

    // MARK: - Local Derived Document Content Cache (`document_content_cache`)

    private static let documentCacheSchemaVersion: Int64 = 1

    public func upsertDocumentContentCache(
        assetID: UUID,
        contentHash: String,
        payload: StructuredDocumentPayload,
        simhash64: Int64,
        now: Date = Date()
    ) throws {
        let id = assetID.uuidString
        let encoded = try encoder.encode(payload)
        try connection.execute(
            """
            INSERT INTO document_content_cache(asset_id, content_hash, schema_version, structured_json, plain_text, simhash64, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(asset_id) DO UPDATE SET
                content_hash=excluded.content_hash,
                schema_version=excluded.schema_version,
                structured_json=excluded.structured_json,
                plain_text=excluded.plain_text,
                simhash64=excluded.simhash64,
                updated_at=excluded.updated_at
            """,
            [
                .text(id),
                .text(contentHash),
                .integer(Self.documentCacheSchemaVersion),
                .blob(encoded),
                .text(payload.plainText),
                .integer(simhash64),
                .real(now.timeIntervalSince1970)
            ]
        )
        if let currentAsset = try asset(id: assetID) {
            let fields = Self.searchFields(currentAsset, cachedDocumentText: payload.plainText)
            try rebuildFTSRow(forAssetID: id, fields: fields, hadExistingRow: true)
        }
    }

    public func cachedStructuredDocument(
        assetID: UUID,
        expectedContentHash: String
    ) throws -> (payload: StructuredDocumentPayload, simhash64: Int64)? {
        let rows = try connection.query(
            """
            SELECT content_hash, schema_version, structured_json, simhash64
            FROM document_content_cache
            WHERE asset_id = ?
            """,
            [.text(assetID.uuidString)]
        ) { row -> (String, Int64, StructuredDocumentPayload, Int64)? in
            let hash = row.text(0)
            let ver = row.integer(1)
            guard ver == Self.documentCacheSchemaVersion else { return nil }
            let payload = try decode(StructuredDocumentPayload.self, row, column: 2)
            let simhash = row.integer(3)
            return (hash, ver, payload, simhash)
        }
        guard let first = rows.first, let entry = first else { return nil }
        if !expectedContentHash.isEmpty && entry.0 != expectedContentHash {
            return nil
        }
        return (entry.2, entry.3)
    }

    func cachedDocumentPlainText(for assetID: UUID, contentHash: String) throws -> String? {
        let rows = try connection.query(
            "SELECT content_hash, plain_text FROM document_content_cache WHERE asset_id=?",
            [.text(assetID.uuidString)]
        ) { ($0.text(0), $0.text(1)) }
        guard let (storedHash, text) = rows.first else { return nil }
        if !contentHash.isEmpty && storedHash != contentHash {
            return nil
        }
        return text
    }

    public func documentSimHashes(excludingAssetID: UUID? = nil) throws -> [UUID: Int64] {
        let rows = try connection.query(
            """
            SELECT c.asset_id, c.simhash64
            FROM document_content_cache c
            JOIN assets a ON a.id = c.asset_id
            WHERE a.trashed = 0 AND c.simhash64 <> 0
            """
        ) { row -> (UUID, Int64)? in
            guard let id = UUID(uuidString: row.text(0)) else { return nil }
            return (id, row.integer(1))
        }
        var map: [UUID: Int64] = [:]
        map.reserveCapacity(rows.count)
        for item in rows {
            if let (id, sh) = item, id != excludingAssetID {
                map[id] = sh
            }
        }
        return map
    }
}
