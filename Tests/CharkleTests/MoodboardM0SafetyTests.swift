@testable import CharkleApp
@testable import CharkleCore
import Foundation
import Testing

@Suite("Moodboard M0 safety")
struct MoodboardM0SafetyTests {
    private func card(_ id: UUID) -> BoardNode {
        BoardNode(kind: .assetRef(assetID: id, crop: nil, weight: 1, autoplayLoop: false),
                  frame: BoardRect(x: 12, y: 20, width: 160, height: 100))
    }

    @MainActor
    private func makeStore(_ engine: any CharkleEngineProtocol = PlaceholderCharkleEngine()) -> MoodboardStore {
        MoodboardStore(engine: engine, saveDebounceDuration: .seconds(60), observeAppLifecycle: false)
    }

    @Test("A viewport-only save updates SQLite without a sync operation or content timestamp")
    func viewportOnlySave() async throws {
        let db = try LibraryDatabase()
        let saved = try await db.saveBoardLocally(MoodboardDocument(title: "素材板", mode: .freeform))
        let before = try await db.pendingOpCount()
        var pan = saved
        pan.viewportCenter = BoardPoint(x: -130, y: 400)
        pan.viewportZoom = 2
        pan.updatedAt = .distantFuture
        pan.updatedHLC += 100
        let result = try await db.saveBoardLocally(pan)
        let stored = try #require(await db.board(id: saved.id))
        #expect(stored == result)
        #expect(stored.viewportCenter == pan.viewportCenter)
        #expect(stored.viewportZoom == pan.viewportZoom)
        #expect(stored.updatedAt == saved.updatedAt)
        #expect(stored.updatedHLC == saved.updatedHLC)
        #expect(try await db.pendingOpCount() == before)
    }

    @Test("Legacy remote camera fields are ignored while other fields from the same operation merge")
    func legacyRemoteViewport() async throws {
        let db = try LibraryDatabase()
        let local = try await db.saveBoardLocally(MoodboardDocument(
            title: "本地", mode: .freeform, viewportCenter: BoardPoint(x: 18, y: 29), viewportZoom: 1.7
        ))
        let encoder = JSONEncoder()
        let fields = [
            "title": try encoder.encode("同步标题").base64EncodedString(),
            "viewportCenter": try encoder.encode(BoardPoint(x: 900, y: 800)).base64EncodedString(),
            "viewportZoom": try encoder.encode(3.0).base64EncodedString()
        ]
        let empty: [String: [String]] = ["removed": [], "updated": []]
        let wire: [String: Any] = [
            "id": local.id.uuidString, "fields": fields, "nodes": empty, "connectors": empty, "strokes": empty
        ]
        let delta = try JSONDecoder().decode(BoardChanges.self, from: JSONSerialization.data(withJSONObject: wire))
        let op = SyncOperation(stamp: SyncStamp(time: local.updatedHLC + 1, device: "legacy"), change: .board(delta))
        try await db.apply(op)
        let merged = try #require(await db.board(id: local.id))
        #expect(merged.title == "同步标题")
        #expect(merged.viewportCenter == local.viewportCenter)
        #expect(merged.viewportZoom == local.viewportZoom)
    }

    @Test("A new board retains its initial camera even after reopening the database")
    func initialViewport() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "Library.sqlite3")
        let db = try LibraryDatabase(url: file)
        let board = MoodboardDocument(title: "新板", viewportCenter: BoardPoint(x: -7, y: 82), viewportZoom: 0.6)
        _ = try await db.saveBoardLocally(board)
        let reader = try LibraryDatabase(url: file)
        let stored = try #require(await reader.board(id: board.id))
        #expect(stored.viewportCenter == board.viewportCenter)
        #expect(stored.viewportZoom == board.viewportZoom)
        let ops = try await db.pendingOps(as: SyncOperation.self, limit: 10)
        #expect(ops.count == 1)
        guard case .board(let change) = try #require(ops.first).1.change else {
            Issue.record("Expected a board creation operation")
            return
        }
        #expect(change.fields.keys.contains("title"))
        #expect(change.fields["viewportZoom"] == nil)
        #expect(change.fields["viewportCenter"] == nil)
    }

    @Test @MainActor func undoProtectsCurrentMetadataAndCamera() async throws {
        let store = makeStore()
        var edited = try #require(await store.createBlankBoard(title: "初稿"))
        edited.title = "新版"
        store.commitMutation(edited, actionName: "编辑标题")
        await store.togglePinnedOffline(id: edited.id)
        let candidate = UUID()
        store.activeBoard?.candidateAssetIDs = [candidate]
        store.activeBoard?.updatedHLC = 75
        let center = BoardPoint(x: 422, y: -17)
        store.persistViewportQuietly(center: center, zoom: 2)
        store.undo()
        #expect(store.activeBoard?.title == "初稿")
        #expect(store.redoActionName == "编辑标题")
        #expect(store.activeBoard?.pinnedOffline == true)
        #expect(store.activeBoard?.candidateAssetIDs == [candidate])
        #expect(store.activeBoard?.updatedHLC == 75)
        #expect(store.activeBoard?.viewportCenter == center)
        #expect(store.activeBoard?.viewportZoom == 2)
        await store.togglePinnedOffline(id: edited.id)
        let nextCenter = BoardPoint(x: 10, y: 33)
        store.persistViewportQuietly(center: nextCenter, zoom: 1.5)
        store.redo()
        #expect(store.activeBoard?.title == "新版")
        #expect(store.activeBoard?.pinnedOffline == false)
        #expect(store.activeBoard?.candidateAssetIDs == [candidate])
        #expect(store.activeBoard?.updatedHLC == 75)
        #expect(store.activeBoard?.viewportCenter == nextCenter)
        #expect(store.activeBoard?.viewportZoom == 1.5)
    }

    @Test @MainActor func undoMergesSameKeyAndKeepsFirstSnapshot() async throws {
        let store = makeStore()
        var board = try #require(await store.createBlankBoard(title: "初稿"))
        for title in ["初稿一", "初稿一版", "初稿一版完成"] {
            board.title = title
            store.commitMutation(board, actionName: "编辑标题", coalescingKey: "title")
        }
        board.subtitle = "副标题"
        store.commitMutation(board, actionName: "编辑副标题", coalescingKey: "subtitle")
        #expect(store.undoStack.count == 2)
        store.undo()
        #expect(store.undoActionName == "编辑标题")
        #expect(store.activeBoard?.title == "初稿一版完成")
        store.undo()
        #expect(!store.canUndo)
        #expect(store.activeBoard?.title == "初稿")
        store.redo()
        #expect(store.activeBoard?.title == "初稿一版完成")
        #expect(store.redoActionName == "编辑副标题")
    }

    @Test @MainActor func undoCoalescingExpiresAndHistoryIsBounded() async throws {
        let store = makeStore()
        var board = try #require(await store.createBlankBoard())
        board.title = "第一次"
        store.commitMutation(board, coalescingKey: "title")
        try await Task.sleep(for: .milliseconds(1250))
        board.title = "第二次"
        store.commitMutation(board, coalescingKey: "title")
        #expect(store.undoStack.count == 2)
        for index in 1...81 {
            board.title = String(index)
            store.commitMutation(board)
        }
        #expect(store.undoStack.count == 80)
        for _ in 0..<80 { store.undo() }
        #expect(store.activeBoard?.title == "1")
        #expect(!store.canUndo)
    }

    @Test @MainActor func reloadInvalidatesContentHistoryAndFreezesSilently() async throws {
        let engine = PlaceholderCharkleEngine()
        let store = makeStore(engine)
        var board = try #require(await store.createBlankBoard(title: "本地"))
        board.title = "版本一"
        store.commitMutation(board)
        board.title = "版本二"
        store.commitMutation(board)
        store.undo()
        #expect(await store.flushPendingSave())
        var external = try #require(await engine.fetchBoard(id: board.id))
        external.pinnedOffline = true
        _ = try await engine.saveBoard(external)
        await store.reloadActiveBoardIfNeeded(id: board.id)
        #expect(store.canUndo && store.canRedo)
        external.mode = .autoEditorial(AutoLayoutConfig())
        external.nodes.append(card(UUID()))
        _ = try await engine.saveBoard(external)
        await store.reloadActiveBoardIfNeeded(id: board.id)
        #expect(store.activeBoard?.mode == .freeform)
        #expect(store.activeBoard?.referencedAssetIDs == external.referencedAssetIDs)
        #expect(try await engine.fetchBoard(id: board.id)?.mode == .freeform)
        #expect(!store.canUndo && !store.canRedo)
        #expect(store.saveState == .saved && !store.hasUnsavedChanges)
    }

    @Test @MainActor func reloadingBeforeCameraDebounceStillFlushesCameraOnLeave() async throws {
        let engine = PlaceholderCharkleEngine()
        let store = makeStore(engine)
        let original = try #require(await store.createBlankBoard())
        let center = BoardPoint(x: -610, y: 578)
        store.persistViewportQuietly(center: center, zoom: 2.5)
        await store.reloadActiveBoardIfNeeded(id: original.id)
        #expect(!store.hasUnsavedChanges && !store.canUndo)
        _ = try #require(await store.createBlankBoard(title: "下一张"))
        let saved = try #require(await engine.fetchBoard(id: original.id))
        #expect(saved.viewportCenter == center && saved.viewportZoom == 2.5)
    }

    @Test @MainActor func paletteExtractionSkipsIdenticalColorsButUpdatesStaleStrip() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try LibraryDatabase()
        let engine = LiveCharkleEngine(database: db, media: try MediaPipeline(directory: dir))
        let store = makeStore(engine)
        var asset = AssetRecord(title: "红色", fileName: "red.png", mediaKind: .image)
        asset.dominantColors = [LabColor.fromHex("#613128")]
        try await db.put(asset)
        let colors = try await engine.extractBoardPalette(assetIDs: [asset.id], count: 6)
        #expect(!colors.isEmpty)
        let image = card(asset.id)
        let strip = BoardNode(kind: .paletteStrip(colors: [], autoSyncWithBoard: true), frame: image.frame)
        let fixed = BoardNode(kind: .paletteStrip(colors: [], autoSyncWithBoard: false), frame: image.frame)
        let board = try await engine.saveBoard(MoodboardDocument(
            title: "色板", mode: .freeform, nodes: [image, strip, fixed], extractedPalette: colors
        ))
        #expect(await store.openBoard(id: board.id))
        await store.syncBoardPalette(recordUndo: true)
        #expect(store.undoActionName == "重新提取色板")
        #expect(store.activeBoard?.nodes.first { $0.id == strip.id }?.kind == .paletteStrip(colors: colors, autoSyncWithBoard: true))
        #expect(store.activeBoard?.nodes.first { $0.id == fixed.id }?.kind == fixed.kind)
        #expect(await store.flushPendingSave())
        let before = try await db.pendingOpCount()
        let prior = store.activeBoard
        await store.syncBoardPalette(recordUndo: true)
        #expect(store.activeBoard == prior)
        #expect(store.saveState == .saved && !store.hasUnsavedChanges)
        #expect(store.undoStack.count == 1)
        #expect(try await db.pendingOpCount() == before)
        store.undo()
        #expect(store.activeBoard?.nodes.first { $0.id == strip.id }?.kind == strip.kind)
    }

    @Test @MainActor func duplicateRemapsGraphAndIncludesPendingEdits() async throws {
        let engine = PlaceholderCharkleEngine()
        let store = makeStore(engine)
        var image = card(UUID())
        image.isLocked = true
        image.rotationDegrees = 28
        image.flipHorizontal = true
        let note = BoardNode(kind: .note(title: "标注", text: "观察光线", style: .warm, fontSize: 14), frame: image.frame)
        let point = BoardPoint(x: 0.2, y: 0.7)
        let link = BoardConnector(fromNodeID: note.id, fromAnchor: .leading, toNodeID: image.id, toNormalizedPoint: point,
                                  label: "细节", colorHex: "#335577", style: .elbow, dashed: true)
        let ink = InkStroke(points: [.init(x: 2, y: 3, pressure: 0.8)], colorHex: "#222222", lineWidth: 7)
        let source = try await engine.saveBoard(MoodboardDocument(
            title: "原板", mode: .freeform, nodes: [image, note], connectors: [link], inkStrokes: [ink],
            extractedPalette: [.fromHex("#112233")], candidateAssetIDs: [UUID()], pinnedOffline: true,
            createdAt: .distantPast
        ))
        #expect(await store.openBoard(id: source.id))
        var draft = source
        draft.subtitle = "正在编辑的说明"
        store.commitMutation(draft)
        let center = BoardPoint(x: 73, y: 50)
        store.persistViewportQuietly(center: center, zoom: 1.3)
        let copy = try #require(await store.duplicateBoard(source.id))
        #expect(copy.id != source.id && copy.title == "原板 副本")
        #expect(copy.createdAt > source.createdAt && copy.updatedAt >= copy.createdAt)
        #expect(copy.mode == source.mode && copy.subtitle == draft.subtitle)
        #expect(copy.extractedPalette == source.extractedPalette && copy.candidateAssetIDs == source.candidateAssetIDs)
        #expect(copy.pinnedOffline && copy.viewportCenter == center && copy.viewportZoom == 1.3)
        #expect(copy.nodes.count == 2)
        #expect(Set(copy.nodes.map(\.id)).isDisjoint(with: source.nodes.map(\.id)))
        let newImage = try #require(copy.nodes.first { $0.kind == image.kind })
        let newNote = try #require(copy.nodes.first { $0.kind == note.kind })
        #expect(newImage.isLocked && newImage.rotationDegrees == 28 && newImage.flipHorizontal)
        #expect(newImage.frame == image.frame && newNote.frame == note.frame)
        let newLink = try #require(copy.connectors.first)
        #expect(newLink.id != link.id && newLink.fromNodeID == newNote.id && newLink.toNodeID == newImage.id)
        #expect(newLink.toNormalizedPoint == point && newLink.fromAnchor == link.fromAnchor)
        #expect(newLink.label == link.label && newLink.colorHex == link.colorHex && newLink.dashed && newLink.style == .elbow)
        let newInk = try #require(copy.inkStrokes.first)
        #expect(newInk.id != ink.id && newInk.points == ink.points)
        #expect(newInk.lineWidth == ink.lineWidth && newInk.colorHex == ink.colorHex && newInk.opacity == ink.opacity)
        #expect(try await engine.fetchBoard(id: copy.id) == copy)
        #expect(store.boards.contains { $0.id == copy.id })
        #expect(try await engine.fetchBoard(id: source.id) == source)
        #expect(store.activeBoard?.id == source.id && store.hasUnsavedChanges)
    }

    @Test("A late model response cannot edit a cancelled or reopened board", arguments: [false, true])
    @MainActor func lateRefinement(reopen: Bool) async throws {
        let store = makeStore()
        let board = try #require(await store.createBlankBoard())
        let (started, signal) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        let run = Task {
            await store.refineActiveBoard(instruction: "整理排版") { request, onStep in
                // Simulate a provider that finishes even after the transport receives cancellation.
                await withCheckedContinuation { signal.yield($0) }
                let step = MoodboardAgentStep(phase: .completed, title: "过期结果", detail: "", status: .done)
                await onStep?(step)
                var draft = try #require(request.existingBoard)
                draft.title = "过期结果"
                draft.nodes = [card(UUID())]
                return MoodboardProposal(draftDocument: draft, primaryMatches: [], candidatePool: [],
                                         extractedPalette: [], usedCloudAI: false, curatedSummary: "过期结果", agentTrace: [step])
            }
        }
        var iterator = started.makeAsyncIterator()
        let resume = try #require(await iterator.next())
        #expect(store.isRefiningActiveBoard)
        if reopen {
            #expect(await store.openBoard(id: board.id))
        } else {
            store.cancelRefinement()
        }
        #expect(!store.isRefiningActiveBoard)
        resume.resume()
        signal.finish()
        #expect(await run.value == nil)
        #expect(store.activeBoard == board)
        #expect(store.activeBoardAgentTrace.isEmpty && !store.canUndo && !store.hasUnsavedChanges)
        #expect(store.activeBoardLastSummary == nil)
    }

    @Test("Refinement preserves custom titles and locked frames; section frames enclose their own rows")
    func refinementGeometry() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tools = CharkleAgentTools(database: try LibraryDatabase(), media: try MediaPipeline(directory: dir))
        let assets = (1...7).map { AssetRecord(title: "参考\($0)", fileName: "\($0).png", mediaKind: .image) }
        var locked = card(assets[0].id)
        locked.isLocked = true
        locked.frame = BoardRect(x: -51, y: 123, width: 197, height: 89)
        locked.rotationDegrees = 11
        locked.flipVertical = true
        let crop = NormalizedCropRect(x: 0.1, y: 0.2, width: 0.5, height: 0.5)
        locked.kind = .assetRef(assetID: assets[0].id, crop: crop, weight: 1, autoplayLoop: false)
        let existing = MoodboardDocument(title: "  我选择的名字  ", mode: .freeform, nodes: [locked])
        let plan = AgentBoardPlan(
            boardTitle: "模型建议", boardSubtitle: "", curatorNote: nil, recommendedLayout: .balanced,
            sections: [
                .init(title: "光影", tint: .sage, rationale: "暖光", picks: (1...6).map { .init(slot: $0, weight: 1, reason: "") }),
                .init(title: "色彩", tint: .sand, rationale: "配色", picks: [.init(slot: 7, weight: 1, reason: "")])
            ], candidatePicks: [], rejectedNote: nil, visualInsights: []
        )
        let recall = AgentRecallResult(eligibleTotal: assets.count, candidates: assets, scoresByID: [:], folderPathByID: [:])
        let slots = Dictionary(uniqueKeysWithValues: zip(1...assets.count, assets))
        for freeform in [false, true] {
            let result = try await tools.compileAndVerifyBoard(
                plan: plan, slotToAsset: slots,
                request: MoodboardCurationRequest(useFreeformLayout: freeform, existingBoard: existing), recall: recall
            )
            let doc = result.document
            #expect(doc.title == existing.title)
            let kept = try #require(doc.nodes.first { $0.id == locked.id })
            #expect(kept.frame == locked.frame && kept.isLocked && kept.flipVertical && kept.rotationDegrees == 11)
            guard case .assetRef(_, let retainedCrop, _, _) = kept.kind else {
                Issue.record("Missing locked asset")
                return
            }
            #expect(retainedCrop == crop)
            if freeform {
                for section in result.sections {
                    let group = try #require(doc.nodes.first { $0.kind == .groupFrame(title: section.title, tint: section.tint) })
                    let members = doc.nodes.filter { $0.referencedAssetID.map(section.assetIDs.contains) == true }
                    #expect(members.count == section.assetIDs.count)
                    let minX = try #require(members.map(\.frame.minX).min())
                    let minY = try #require(members.map(\.frame.minY).min())
                    let maxX = try #require(members.map(\.frame.maxX).max())
                    let maxY = try #require(members.map(\.frame.maxY).max())
                    #expect(abs(group.frame.minX - (minX - 24)) < 0.001)
                    #expect(abs(group.frame.minY - (minY - 60)) < 0.001)
                    #expect(abs(group.frame.maxX - (maxX + 24)) < 0.001)
                    #expect(abs(group.frame.maxY - (maxY + 24)) < 0.001)
                    #expect(members.allSatisfy { group.zIndex < $0.zIndex })
                }
            }
        }
    }

    @Test @MainActor func annotationUsesOnlyUserText() async throws {
        let store = makeStore()
        let assetID = UUID()
        let node = card(assetID)
        store.activeBoard = MoodboardDocument(title: "构图", mode: .freeform, nodes: [node])
        for (query, expected) in [("  台灯  ", "台灯"), (" ", "重点参考区域")] {
            _ = try await store.pinpointAnnotateNode(
                nodeID: node.id, assetID: assetID, targetQuery: query, noteText: " ", assetsByID: [:]
            ).get()
            guard case .note(_, let text, _, _) = store.activeBoard?.nodes.last?.kind else {
                Issue.record("Missing annotation")
                return
            }
            #expect(text == expected)
        }
    }

    @Test func modelSignaturesStayOutOfBoardText() throws {
        let raw = """
        {"boardTitle":"暖色 · 手作","boardSubtitle":"光线柔和。由 Jev 生成。",
         "curatorNote":{"title":"TypeSafe Jev","text":"留意边缘的过渡。Jev视觉编排。"},
         "sections":[{"title":"TypeSafe 精选","slots":[1]}]}
        """
        let plan = try MoodboardAgentHarness.parseBoardPlan(from: raw, fallbackLayout: .balanced)
        #expect(plan.boardTitle == "暖色，手作")
        #expect(plan.boardSubtitle == "光线柔和。")
        #expect(plan.curatorNote?.title == "视觉定调说明")
        #expect(plan.curatorNote?.text == "留意边缘的过渡。")
        #expect(plan.sections.first?.title == "精选参考")
    }

    @Test func userFacingCurationAndGroundingCopy() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try LibraryDatabase()
        let harness = MoodboardAgentHarness(database: db, media: try MediaPipeline(directory: dir))
        let asset = AssetRecord(title: "自然光", fileName: "自然光.png", mediaKind: .image)
        try await db.put(asset)
        let proposal = try await harness.curate(
            request: MoodboardCurationRequest(seedAssetIDs: [asset.id], useFreeformLayout: true), provider: nil
        )
        let doc = proposal.draftDocument
        #expect(doc.title == "视觉情绪板")
        #expect(proposal.sections.first?.title == "精选参考")
        var copy = [doc.title, doc.subtitle, proposal.curatedSummary]
        copy += proposal.agentTrace.flatMap { [$0.title, $0.detail] }
        copy += doc.nodes.flatMap { node -> [String] in
            switch node.kind {
            case .note(let title, let body, _, _): [title ?? "", body]
            case .groupFrame(let title, _): [title]
            default: []
            }
        }
        let grounding = VisualGroundingEngine()
        do {
            _ = try await grounding.locateRegion(query: "花", imageData: Data(), cgImage: nil, config: .init(), apiKey: nil)
            Issue.record("Expected configuration guidance")
        } catch {
            #expect(error.localizedDescription.contains("「设置 → AI 智能」"))
            copy.append(error.localizedDescription)
        }
        // Check the UI literals for optional cloud paths as well. Provider identifiers in code,
        // model IDs and strings supplied by the user are outside this copy contract.
        for file in ["MoodboardAgentHarness", "VisualGroundingEngine", "CharkleAgentTools"] {
            let source = try readSource("Sources/CharkleCore/Intelligence/\(file).swift")
            for line in source.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                for match in line.matches(of: /"([^"\\]|\\.)*"/) where match.output.0.unicodeScalars.contains(where: { $0.properties.isIdeographic }) {
                    copy.append(String(match.output.0))
                }
            }
        }
        for forbidden in ["TypeSafe", "Jev", "智能与搜索", "编号接地", "联系表", "顺手沉淀", "0–3", "·"] {
            #expect(!copy.contains { $0.contains(forbidden) }, "Unexpected UI copy containing \(forbidden)")
        }
    }

    @Test func galleryCommandsAreGatedAtBothMenuAndAction() throws {
        let source = try readSource("Sources/CharkleApp/CharkleAppEntry.swift")
        func block(_ start: String, until end: String) throws -> Substring {
            let from = try #require(source.range(of: start))
            let to = try #require(source[from.upperBound...].range(of: end))
            return source[from.lowerBound..<to.lowerBound]
        }
        let destinations = try block("private var isMoodboardDestination:", until: "private var gallerySelectionUnavailable:")
        #expect(destinations.contains("isViewingMoodboard || runtime.coordinator.selectedDestination == .moodboardsHome"))
        let unavailable = try block("private var gallerySelectionUnavailable:", until: "private var boardUndoStore:")
        #expect(unavailable.contains("isMoodboardDestination || runtime.coordinator.selectedDestination == .pinterest"))
        let open = try block(#"Button("用默认应用打开")"#, until: #"Button("导入素材包"#)
        #expect(open.contains("guard !gallerySelectionUnavailable") && open.contains(".disabled(gallerySelectionUnavailable)"))
        #expect(open.contains(#".keyboardShortcut("o", modifiers: .command)"#))
        let trash = try block(#"Button("移至废纸篓")"#, until: #"CommandMenu("灵感采集")"#)
        #expect(trash.contains("guard !gallerySelectionUnavailable"))
        let disabled = try #require(trash.range(of: ".disabled("))
        #expect(trash[disabled.upperBound...].contains("|| gallerySelectionUnavailable"))
        #expect(trash[disabled.upperBound...].contains("selectedDestination == .trash"))
        #expect(trash.contains(".keyboardShortcut(.delete, modifiers: .command)"))
        let save = try block(#"Button("保存情绪板")"#, until: #"Button("用默认应用打开")"#)
        #expect(save.contains("moodboards.retrySaveNow()") && save.contains(#".keyboardShortcut("s", modifiers: .command)"#))
        #expect(save.contains(".disabled(!runtime.coordinator.isViewingMoodboard"))
        let history = try block("CommandGroup(replacing: .undoRedo)", until: "CommandGroup(after: .pasteboard)")
        #expect(history.contains("boardUndoStore?.undoActionName") && history.contains(".disabled(boardUndoStore?.canUndo == false)"))
        #expect(history.contains("boardUndoStore?.redoActionName") && history.contains(".disabled(boardUndoStore?.canRedo == false)"))
        let historyRoute = try block("private var boardUndoStore:", until: "var body: some Scene")
        #expect(historyRoute.contains("!textEditorHasFocus"))
        let filter = try block(#"Button("显示 / 隐藏筛选面板")"#, until: #"Button("显示 / 隐藏右侧检查器")"#)
        let layout = try block(#"Menu("画廊视图排布")"#, until: "Divider()")
        #expect(filter.contains(".disabled(!runtime.isReady || isMoodboardDestination"))
        #expect(layout.contains(".disabled(!runtime.isReady || isMoodboardDestination"))
    }

    private func readSource(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }
}
