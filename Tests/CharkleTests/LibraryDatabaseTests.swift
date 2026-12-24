import Foundation
import SQLite3
import Testing
@testable import CharkleCore

@Suite("SQLite library")
struct LibraryDatabaseTests {
    @Test("FTS5 indexes all library fields, Mandarin syllables, and initials")
    func fullText() async throws {
        let db = try LibraryDatabase()
        let item = AssetRecord(title: "京都雨夜", fileName: "Street-17.png", sourceDomain: "example.org",
                               notes: "indigo reflections", tags: ["城市"], aiDescription: "雾气巷道",
                               ocrText: "North Lantern")
        let other = AssetRecord(title: "京都白昼", fileName: "Street-18.png")
        try await db.upsertAssets([item, other])
        for query in ["京都雨", "京都 城市", "jing du yu", "jingduyu", "jdyy", "street 17", "indigo",
                      "chengshi", "wqx", "north lan", "example org"] {
            let matches = try await db.fetchAssets(matching: FilterCriteria(searchQuery: query, sortBy: .relevance))
            #expect(matches.map(\.id) == [item.id], "query: \(query)")
        }
        #expect(try await db.fetchAssets(matching: FilterCriteria(searchQuery: #"京都" OR nonexistent*"#)).isEmpty)
        var updated = item
        updated.title = "东京夜景"
        try await db.upsertAssets([updated])
        #expect(try await db.fetchAssets(matching: FilterCriteria(searchQuery: "jdyy")).isEmpty)
        #expect(try await db.fetchAssets(matching: FilterCriteria(searchQuery: "dong jing")).map(\.id) == [item.id])
    }

    @Test("Quick Jump spans folders, boards, tags and assets in Chinese and Pinyin")
    func quickJump() async throws {
        let db = try LibraryDatabase()
        let folder = FolderRecord(name: "陶瓷")
        let board = MoodboardDocument(title: "陶瓷釉色")
        let asset = AssetRecord(title: "陶瓷摆件", fileName: "ceramic.png", folderID: folder.id, tags: ["陶瓷"])
        try await db.upsertFolder(folder)
        try await db.upsertBoard(board)
        try await db.upsertAssets([asset])
        for query in ["陶瓷", "tao ci", "taoci", "tc"] {
            let hits = try await db.quickJump(query: query, limit: 10)
            #expect(Set(hits.map(\.kind)) == [.moodboard, .folder, .tag, .asset], "query: \(query)")
        }
        #expect(try await db.quickJump(query: "", limit: 2).count == 2)
        #expect(try await db.fetchTagCounts() == [TagCount(name: "陶瓷", count: 1)])
        #expect(try await db.fetchFolders().first?.assetCount == 1)
    }

    @Test("Combined filters and ordering remain transactional")
    func combinedFilters() async throws {
        let db = try LibraryDatabase()
        let folder = FolderRecord(name: "Editorial")
        let terracotta = LabColor.fromHex("#B15438")
        let a = AssetRecord(title: "A", fileName: "a.png", folderID: folder.id, fileSizeBytes: 20,
                            pixelWidth: 1_100, pixelHeight: 1_600, tags: ["paper", "glaze"],
                            dominantColors: [terracotta], rating: 4, pinnedOffline: true)
        let b = AssetRecord(title: "B", fileName: "b.png", folderID: folder.id, fileSizeBytes: 120,
                            pixelWidth: 1_100, pixelHeight: 1_600, tags: ["paper"],
                            dominantColors: [.fromHex("#A34D36")], rating: 5)
        let c = AssetRecord(title: "C", fileName: "c.mov", mediaKind: .video, dominantColors: [.fromHex("#172AB5")],
                            rating: 5, isTrashed: true)
        let d = AssetRecord(title: "D", fileName: "d.md", mediaKind: .document, createdAt: .distantPast)
        try await db.upsertFolder(folder)
        try await db.upsertAssets([a, b, c, d])
        let exact = FilterCriteria(kinds: [.image], selectedColorHex: terracotta.hex, colorTolerance: 10,
                                   shape: .portrait, minRating: 4, tags: ["paper", "glaze"], folderID: folder.id,
                                   onlyRecentDays: 2, onlyPinnedOffline: true, sortBy: .fileSizeDesc)
        #expect(try await db.fetchAssets(matching: exact).map(\.id) == [a.id])
        #expect(try await db.fetchAssets(matching: FilterCriteria(folderID: folder.id, sortBy: .fileSizeDesc)).map(\.id)
                == [b.id, a.id])
        #expect(try await db.fetchAssets(matching: FilterCriteria(onlyInbox: true, onlyUntagged: true)).map(\.id) == [d.id])
        #expect(try await db.fetchAssets(matching: FilterCriteria(onlyTrashed: true)).map(\.id) == [c.id])
        #expect(try await db.fetchAssets(matching: FilterCriteria(includeTrashed: true, sortBy: .nameAsc)).map(\.id)
                == [a.id, b.id, c.id, d.id])
        #expect(try await db.fetchAssets(matching: FilterCriteria(sortBy: .oldest)).first?.id == d.id)

        struct Rollback: Error {}
        await #expect(throws: Rollback.self) {
            try await db.transaction { store in
                try store.removeAsset(a.id)
                throw Rollback()
            }
        }
        #expect(try await db.asset(id: a.id) != nil)
    }

    @Test("FTS and palette filters over 5,000 assets complete in under 100 ms")
    func queryPerformance() async throws {
        let db = try LibraryDatabase()
        let rows = (0..<5_000).map { index in
            AssetRecord(title: index.isMultiple(of: 100) ? "京都雨夜 \(index)" : "Reference \(index)",
                        fileName: "item-\(index).jpg", tags: ["reference"], dominantColors: [.fromHex("#AAC37A")])
        }
        try await db.upsertAssets(rows)
        let filter = FilterCriteria(searchQuery: "jdyy", selectedColorHex: "#ACC67D", colorTolerance: 8,
                                    tags: ["reference"], sortBy: .relevance)
        let start = ContinuousClock.now
        let result = try await db.fetchAssets(matching: filter)
        let elapsed = start.duration(to: .now)
        #expect(result.count == 50)
        #expect(elapsed < .milliseconds(100), "5,000-asset query took \(elapsed)")
    }

    @Test("Embedding BLOB round trip", arguments: [EmbeddingPrecision.float16, .float32])
    func vectors(_ precision: EmbeddingPrecision) async throws {
        let db = try LibraryDatabase()
        let asset = AssetRecord(title: "Test", fileName: "test.png")
        let values: [Float] = [0.5, -0.25, 0.03125, 1.625]
        try await db.upsertAssets([asset])
        try await db.saveVector(AssetVector(embedding: values, embeddingModel: "test", precision: precision), for: asset.id)
        try await db.saveVector(AssetVector(featurePrint: Data([8, 2])), for: asset.id)
        let vector = try #require(try await db.vector(for: asset.id))
        #expect(vector.featurePrint == Data([8, 2]))
        #expect(vector.embedding == values)
        #expect(vector.precision == precision)
        #expect(vector.embeddingModel == "test")
    }

    @Test("Disk persistence and schema migration retain library records")
    func reopen() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "library.sqlite3")
        let id = UUID()
        do {
            let db = try LibraryDatabase(url: url)
            try await db.upsertAssets([AssetRecord(id: id, title: "Paper", fileName: "paper.png")])
            try await db.setState("roundTrip", 7)
        }
        let reopened = try LibraryDatabase(url: url)
        #expect(try await reopened.asset(id: id)?.title == "Paper")
        #expect(try await reopened.state("roundTrip", as: Int.self) == 7)
        #expect(try await reopened.fetchAssets(matching: FilterCriteria(searchQuery: "pap")).map(\.id) == [id])
    }

    @Test("Rejecting a newer-schema database performs zero writes and preserves delete journal mode")
    func schemaTooNewLeavesDiskJournalModeUntouched() throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "future-schema.sqlite3")

        // Seed a rollback-journal (`delete` mode) SQLite database with a future schema version.
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        let opened = try #require(db)
        #expect(
            sqlite3_exec(
                opened,
                """
                PRAGMA journal_mode = DELETE;
                CREATE TABLE future_marker (v INTEGER);
                INSERT INTO future_marker VALUES (42);
                PRAGMA user_version = 99;
                """,
                nil,
                nil,
                nil
            ) == SQLITE_OK
        )
        #expect(sqlite3_close_v2(opened) == SQLITE_OK)

        let bytesBefore = try Data(contentsOf: url)
        #expect(bytesBefore.count >= 100)
        // SQLite header offsets 18 and 19 store file format write/read versions: 1 = legacy rollback, 2 = WAL.
        #expect(bytesBefore[18] == 1)
        #expect(bytesBefore[19] == 1)
        #expect(!FileManager.default.fileExists(atPath: url.path + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: url.path + "-shm"))

        var caughtError: (any Error)?
        do {
            _ = try LibraryDatabase(url: url)
        } catch {
            caughtError = error
        }
        let schemaError = try #require(caughtError as? LibraryDatabaseError)
        #expect(schemaError.localizedDescription.contains("Library schema 99"))

        // Zero-write guarantee: database bytes, SQLite header journal mode, and absence of WAL sidecars remain identical.
        let bytesAfter = try Data(contentsOf: url)
        #expect(bytesAfter == bytesBefore)
        #expect(bytesAfter[18] == 1)
        #expect(bytesAfter[19] == 1)
        #expect(!FileManager.default.fileExists(atPath: url.path + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: url.path + "-shm"))

        // Verify via a raw read-only SQLite connection that PRAGMA journal_mode is still `delete` and user_version is 99.
        var verifyDB: OpaquePointer?
        #expect(sqlite3_open_v2(url.path, &verifyDB, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        let ro = try #require(verifyDB)
        defer { sqlite3_close_v2(ro) }

        var stmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(ro, "PRAGMA journal_mode;", -1, &stmt, nil) == SQLITE_OK)
        let modeStmt = try #require(stmt)
        defer { sqlite3_finalize(modeStmt) }
        #expect(sqlite3_step(modeStmt) == SQLITE_ROW)
        let mode = sqlite3_column_text(modeStmt, 0).map { String(cString: $0).lowercased() }
        #expect(mode == "delete")

        var versionStmtPtr: OpaquePointer?
        #expect(sqlite3_prepare_v2(ro, "PRAGMA user_version;", -1, &versionStmtPtr, nil) == SQLITE_OK)
        let versionStmt = try #require(versionStmtPtr)
        defer { sqlite3_finalize(versionStmt) }
        #expect(sqlite3_step(versionStmt) == SQLITE_ROW)
        #expect(sqlite3_column_int64(versionStmt, 0) == 99)
    }

    @Test("Single-file copy of a checkpointed WAL database without -wal/-shm sidecars opens cleanly")
    func singleFileWALBackupWithoutSidecarsOpensCleanly() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appending(path: "source-library.sqlite3")
        let assetID = UUID()

        // Create and populate a real WAL-mode schema v5 database, then close it cleanly (checkpointed).
        do {
            let db = try LibraryDatabase(url: sourceURL)
            try await db.upsertAssets([AssetRecord(id: assetID, title: "WAL Copy", fileName: "wal-copy.png")])
            try await db.setState("backupProbe", "ok")
        }

        // Copy ONLY the main `.sqlite3` file (strictly excluding `-wal` and `-shm`) into a fresh writable folder.
        let backupDir = directory.appending(path: "SingleFileCopy", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let copiedURL = backupDir.appending(path: "library.sqlite3")
        try FileManager.default.copyItem(at: sourceURL, to: copiedURL)
        #expect(!FileManager.default.fileExists(atPath: copiedURL.path + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: copiedURL.path + "-shm"))

        // Confirm header really marks WAL mode (`[18, 19] == [2, 2]`).
        let copiedBytes = try Data(contentsOf: copiedURL)
        #expect(copiedBytes[18] == 2)
        #expect(copiedBytes[19] == 2)

        // Opening the single-file WAL copy MUST succeed (regression test against SQLITE_OPEN_READONLY).
        let reopened = try LibraryDatabase(url: copiedURL)
        #expect(try await reopened.asset(id: assetID)?.title == "WAL Copy")
        #expect(try await reopened.state("backupProbe", as: String.self) == "ok")
    }

    @Test("WAL database with newer user_version only in uncheckpointed -wal is rejected without checkpointing main file or -wal")
    func uncheckpointedWALNewerSchemaIsRejected() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "wal-future.sqlite3")

        // 1. Seed a normal schema v5 WAL database so main file header holds user_version == 5.
        do {
            let db = try LibraryDatabase(url: url)
            try await db.setState("seed", 1)
        }

        // 2. Open a raw writer with autocheckpoint disabled and bump user_version to 99 inside `-wal`
        //    without checkpointing back to the main file header.
        var rawWriter: OpaquePointer?
        #expect(sqlite3_open_v2(url.path, &rawWriter, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        let writer = try #require(rawWriter)
        #expect(sqlite3_exec(writer, "PRAGMA wal_autocheckpoint = 0; PRAGMA user_version = 99;", nil, nil, nil) == SQLITE_OK)

        // Snapshot two isolated copies with NO active writer connection (so a buggy read-write close
        // would otherwise trigger SQLite's passive checkpoint and flush 99 into main + delete -wal!):
        // (a) with both `-wal` and `-shm`; (b) with `-wal` only (no `-shm`).
        let withShmDir = directory.appending(path: "IsolatedWithShm", directoryHint: .isDirectory)
        let walOnlyDir = directory.appending(path: "IsolatedWalOnly", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: withShmDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: walOnlyDir, withIntermediateDirectories: true)

        let withShmDB = withShmDir.appending(path: "library.sqlite3")
        let walOnlyDB = walOnlyDir.appending(path: "library.sqlite3")
        try FileManager.default.copyItem(at: url, to: withShmDB)
        try FileManager.default.copyItem(atPath: url.path + "-wal", toPath: withShmDB.path + "-wal")
        try FileManager.default.copyItem(atPath: url.path + "-shm", toPath: withShmDB.path + "-shm")
        try FileManager.default.copyItem(at: url, to: walOnlyDB)
        try FileManager.default.copyItem(atPath: url.path + "-wal", toPath: walOnlyDB.path + "-wal")

        // Close the raw writer now so neither isolated copy has any open SQLite handle.
        sqlite3_close_v2(writer)

        for (label, targetURL, expectShmPresent) in [
            ("wal+shm", withShmDB, true),
            ("wal-only", walOnlyDB, false)
        ] {
            let mainBefore = try Data(contentsOf: targetURL)
            let walBefore = try Data(contentsOf: URL(fileURLWithPath: targetURL.path + "-wal"))
            let headerVersionBefore = (UInt32(mainBefore[60]) << 24)
                | (UInt32(mainBefore[61]) << 16)
                | (UInt32(mainBefore[62]) << 8)
                | UInt32(mainBefore[63])
            #expect(headerVersionBefore == 5, "\(label): main header should still be v5 before open")
            #expect(!walBefore.isEmpty, "\(label): -wal must be non-empty before open")
            #expect(FileManager.default.fileExists(atPath: targetURL.path + "-shm") == expectShmPresent)

            var caughtError: (any Error)?
            do {
                _ = try LibraryDatabase(url: targetURL)
            } catch {
                caughtError = error
            }
            let schemaError = try #require(caughtError as? LibraryDatabaseError, "\(label): expected schemaTooNew error")
            #expect(schemaError.localizedDescription.contains("Library schema 99"), "\(label)")

            // Strict zero-checkpoint guarantee: neither main DB nor -wal was mutated or deleted!
            #expect(FileManager.default.fileExists(atPath: targetURL.path + "-wal"), "\(label): -wal must survive uncheckpointed")
            #expect(try Data(contentsOf: targetURL) == mainBefore, "\(label): main file bytes must not be modified by checkpoint")
            #expect(try Data(contentsOf: URL(fileURLWithPath: targetURL.path + "-wal")) == walBefore, "\(label): -wal bytes must remain unchanged")
            #expect(FileManager.default.fileExists(atPath: targetURL.path + "-shm") == expectShmPresent, "\(label): -shm presence must remain unchanged")
        }
    }
}
