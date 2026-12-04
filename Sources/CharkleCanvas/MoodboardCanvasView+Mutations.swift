import AppKit
import CharkleCore
import SwiftUI
import UniformTypeIdentifiers

extension MoodboardCanvasView {
    // MARK: - Camera & Coordinate Helpers

    func commitBoard(_ nextDoc: MoodboardDocument, actionName: String? = nil, coalescingKey: String? = nil) {
        if let onCommitAction = callbacks.onCommitAction {
            onCommitAction(nextDoc, actionName, coalescingKey)
        } else {
            callbacks.onCommitDocument(nextDoc)
        }
    }

    func screenToWorld(_ pt: CGPoint) -> CGPoint {
        camera.screenToWorld(pt, viewportSize: viewportSize)
    }

    func enclosedChildIDs(in groupNode: BoardNode) -> [UUID] {
        BoardGeometry.groupMembers(for: groupNode, in: document.nodes, includeLocked: false)
    }

    func updateLiveGroupReflow(for groupRect: BoardRect) {
        guard !interaction.liveGroupReflowChildIDs.isEmpty else {
            interaction.liveGroupReflowFrames = [:]
            return
        }
        let plan: EditorialLayoutSolver.GroupReflowPlan
        if let cached = interaction.cachedGroupReflowPlan {
            plan = cached
        } else {
            let idSet = interaction.liveGroupReflowChildIDs
            let children = document.nodes.filter { idSet.contains($0.id) }
            let prepared = EditorialLayoutSolver.prepareGroupReflowPlan(childNodes: children, assetsByID: assetsByID)
            interaction.cachedGroupReflowPlan = prepared
            plan = prepared
        }
        interaction.liveGroupReflowFrames = plan.reflow(in: groupRect)
    }

    func commitResizeWithGroupReflow(for nodeID: UUID) {
        let finalRect = interaction.liveResizeFrame
        let finalChildren = interaction.liveGroupReflowFrames
        interaction.resizingNodeID = nil
        interaction.resizingCorner = nil
        interaction.resizingSideEdge = 0
        interaction.resizeStartFrame = nil
        interaction.liveResizeFrame = nil
        interaction.liveGroupReflowChildIDs = []
        interaction.cachedGroupReflowPlan = nil
        interaction.liveGroupReflowFrames = [:]

        guard let finalRect else { return }
        var nextDoc = document
        let now = Date()
        if finalChildren.isEmpty {
            if let idx = nextDoc.nodes.firstIndex(where: { $0.id == nodeID }) {
                nextDoc.nodes[idx].frame = finalRect
                nextDoc.nodes[idx].updatedAt = now
            }
        } else {
            for idx in nextDoc.nodes.indices {
                let id = nextDoc.nodes[idx].id
                if id == nodeID {
                    nextDoc.nodes[idx].frame = finalRect
                    nextDoc.nodes[idx].updatedAt = now
                } else if let childRect = finalChildren[id] {
                    nextDoc.nodes[idx].frame = childRect
                    nextDoc.nodes[idx].updatedAt = now
                }
            }
        }
        commitBoard(nextDoc, actionName: "调整尺寸")
    }

    func reflowGroupFrameNow(nodeID: UUID) {
        guard let group = document.nodes.first(where: { $0.id == nodeID }) else { return }
        let ids = Set(enclosedChildIDs(in: group))
        let children = document.nodes.filter { ids.contains($0.id) }
        guard !children.isEmpty else { return }
        let reflowed = EditorialLayoutSolver.reflowNodesInsideGroupFrame(
            groupRect: group.frame,
            childNodes: children,
            assetsByID: assetsByID
        )
        var nextDoc = document
        for (cid, rect) in reflowed {
            if let idx = nextDoc.nodes.firstIndex(where: { $0.id == cid }) {
                nextDoc.nodes[idx].frame = rect
                nextDoc.nodes[idx].updatedAt = Date()
            }
        }
        withAnimation(CanvasMotion.accessible(CanvasMotion.gestureSpring, reduced: reduceMotion)) {
            commitBoard(nextDoc, actionName: "整理框内素材")
        }
    }

    func applyZoom(factor: CGFloat, anchorScreenPoint: CGPoint) {
        camera.applyZoom(factor: factor, anchorScreenPoint: anchorScreenPoint, viewportSize: viewportSize)
    }

    func setZoomPreset(_ preset: CGFloat) {
        withAnimation(CanvasMotion.accessible(CanvasMotion.uiSpring, reduced: reduceMotion)) {
            camera.setZoom(preset)
        }
        persistCameraViewport()
    }

    func fitBoardToScreen() {
        guard let bounds = BoardGeometry.contentBoundingBox(of: document) else {
            camera.set(
                center: CGPoint(x: viewportSize.width * 0.5, y: viewportSize.height * 0.5),
                zoom: 1.0
            )
            persistCameraViewport()
            return
        }
        fitWorldBoundsToScreen(bounds)
    }

    func fitSelectionToScreen() {
        let selectedNodes = document.nodes.filter { selectedNodeIDs.contains($0.id) }
        guard let bounds = BoardGeometry.unionBoundingBox(of: selectedNodes) else {
            fitBoardToScreen()
            return
        }
        fitWorldBoundsToScreen(bounds)
    }

    func fitWorldBoundsToScreen(_ bounds: BoardRect) {
        let w = max(160, bounds.width)
        let h = max(160, bounds.height)
        let fitZoom = min(
            max(120, viewportSize.width - 120) / CGFloat(w),
            max(120, viewportSize.height - 160) / CGFloat(h)
        )
        withAnimation(CanvasMotion.accessible(CanvasMotion.uiSpring, reduced: reduceMotion)) {
            camera.set(
                center: CGPoint(x: bounds.midX, y: bounds.midY),
                zoom: max(0.08, min(2.4, fitZoom))
            )
        }
        persistCameraViewport()
    }

    func syncCameraFromDocument() {
        let rawZoom = (document.viewportZoom.isFinite && document.viewportZoom > 0) ? document.viewportZoom : 1.0
        let initialZoom = max(FreeformCameraState.minZoom, min(FreeformCameraState.maxZoom, CGFloat(rawZoom)))
        let initialCenter: CGPoint
        let hasFiniteStoredCenter = document.viewportCenter.x.isFinite && document.viewportCenter.y.isFinite
        if (!hasFiniteStoredCenter || document.viewportCenter == .zero),
           let contentBounds = BoardGeometry.contentBoundingBox(of: document) {
            initialCenter = CGPoint(x: contentBounds.midX, y: min(contentBounds.midY, 420))
        } else if hasFiniteStoredCenter {
            initialCenter = document.viewportCenter.cgPoint
        } else {
            initialCenter = CGPoint(x: viewportSize.width * 0.5, y: viewportSize.height * 0.5)
        }
        camera.set(center: initialCenter, zoom: initialZoom)
    }

    func persistCameraViewport() {
        callbacks.onPersistViewport(BoardPoint(camera.center), Double(camera.zoom))
    }

    // MARK: - Document Mutations

    /// Silently upgrades any legacy `.autoEditorial` board into `.freeform` on open so all boards
    /// live natively on the unified freeform canvas without losing existing placement.
    func ensureFreeformModeIfLegacy() {
        guard document.mode.isAutoEditorial else { return }
        let frozen = EditorialLayoutSolver.freezeIntoFreeform(
            document: document,
            containerWidth: Double(max(640, viewportSize.width)),
            assetsByID: assetsByID
        )
        camera.set(center: frozen.viewportCenter.cgPoint, zoom: CGFloat(frozen.viewportZoom))
        callbacks.onCommitDocument(frozen)
    }

    func tidyFreeformNodes() {
        let tidied = EditorialLayoutSolver.tidyNodesInFreeform(
            document: document,
            selectedNodeIDs: selectedNodeIDs,
            assetsByID: assetsByID
        )
        guard tidied != document else { return }
        withAnimation(CanvasMotion.accessible(CanvasMotion.gestureSpring, reduced: reduceMotion)) {
            commitBoard(tidied, actionName: "整理排版")
        }
    }

    func toggleHeroWeight(nodeID: UUID) {
        var nextDoc = document
        guard let idx = nextDoc.nodes.firstIndex(where: { $0.id == nodeID }),
              case .assetRef(let assetID, let crop, let weight, let autoplay) = nextDoc.nodes[idx].kind else { return }
        nextDoc.nodes[idx].kind = .assetRef(assetID: assetID, crop: crop, weight: weight >= 2 ? 1 : 2, autoplayLoop: autoplay)
        nextDoc.nodes[idx].updatedAt = Date()
        withAnimation(CanvasMotion.accessible(CanvasMotion.moveOnScreen, reduced: reduceMotion)) {
            commitBoard(nextDoc, actionName: "切换主图权重")
        }
    }

    func resetNodeCrop(nodeID: UUID) {
        var nextDoc = document
        guard let idx = nextDoc.nodes.firstIndex(where: { $0.id == nodeID }),
              case .assetRef(let assetID, _, let weight, let autoplay) = nextDoc.nodes[idx].kind else { return }
        nextDoc.nodes[idx].kind = .assetRef(assetID: assetID, crop: nil, weight: weight, autoplayLoop: autoplay)
        nextDoc.nodes[idx].updatedAt = Date()
        withAnimation(CanvasMotion.accessible(CanvasMotion.moveOnScreen, reduced: reduceMotion)) {
            commitBoard(nextDoc, actionName: "还原完整画面")
        }
    }

    var semanticCropSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "text.viewfinder")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("语义裁切")
                    .font(CanvasSurface.text(.body, weight: .semibold))
            }

            TextField("输入要聚焦的元素…", text: $semanticCropQuery)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    submitSemanticCrop()
                }

            HStack {
                Button("取消") {
                    semanticCropTarget = nil
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("裁切") {
                    submitSemanticCrop()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(semanticCropQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    func submitSemanticCrop() {
        let query = semanticCropQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let target = semanticCropTarget else { return }
        semanticCropTarget = nil
        callbacks.onSmartFocusNode(target.nodeID, target.assetID, query)
    }

    var visualMatchPickerSheet: some View {
        let targetAssetID = visualMatchTarget?.assetID
        let boardOtherIDs = document.referencedAssetIDs.filter { $0 != targetAssetID }
        var seen = Set<UUID>()
        var candidates: [AssetRecord] = []
        for id in boardOtherIDs where seen.insert(id).inserted {
            if let asset = assetsByID[id], !asset.isTrashed, asset.mediaKind == .image || asset.mediaKind == .webBookmark {
                candidates.append(asset)
            }
        }
        let remainingSlots = max(0, 24 - candidates.count)
        if remainingSlots > 0 {
            // Single-pass O(N) top-K selection avoids an O(N log N) full-library sort inside SwiftUI `body`
            var topRecent: [AssetRecord] = []
            topRecent.reserveCapacity(remainingSlots)
            for asset in assetsByID.values {
                guard asset.id != targetAssetID,
                      !asset.isTrashed,
                      asset.mediaKind == .image || asset.mediaKind == .webBookmark,
                      !seen.contains(asset.id) else { continue }
                if topRecent.count < remainingSlots {
                    let insertIdx = topRecent.firstIndex(where: { asset.updatedAt > $0.updatedAt }) ?? topRecent.endIndex
                    topRecent.insert(asset, at: insertIdx)
                } else if let oldest = topRecent.last, asset.updatedAt > oldest.updatedAt {
                    let insertIdx = topRecent.firstIndex(where: { asset.updatedAt > $0.updatedAt }) ?? topRecent.endIndex
                    topRecent.insert(asset, at: insertIdx)
                    topRecent.removeLast()
                }
            }
            for asset in topRecent where seen.insert(asset.id).inserted {
                candidates.append(asset)
            }
        }

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("按参考图裁切")
                    .font(CanvasSurface.text(.body, weight: .semibold))
            }

            if candidates.isEmpty {
                Text("暂无可选参考图")
                    .font(CanvasSurface.text(.caption))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 24)
            } else {
                ScrollView(.vertical) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 100), spacing: 10)], spacing: 10) {
                        ForEach(candidates) { refAsset in
                            Button {
                                guard let target = visualMatchTarget else { return }
                                visualMatchTarget = nil
                                callbacks.onVisualMatchCropNode(target.nodeID, target.assetID, refAsset.id)
                            } label: {
                                VStack(spacing: 4) {
                                    AssetThumbnailSurface(
                                        asset: refAsset,
                                        loader: loader,
                                        tier: .grid520,
                                        cornerRadius: CanvasSurface.Radius.chip
                                    )
                                    .frame(height: 76)
                                    Text(refAsset.title)
                                        .font(CanvasSurface.text(.caption))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 280)
            }

            HStack {
                Spacer()
                Button("取消") {
                    visualMatchTarget = nil
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    var pinpointAnnotateSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "scope")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("指向批注")
                    .font(CanvasSurface.text(.body, weight: .semibold))
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("目标元素")
                    .font(CanvasSurface.text(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("输入画面元素…", text: $pinpointTargetQuery)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("批注内容")
                    .font(CanvasSurface.text(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("可选说明…", text: $pinpointNoteDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        submitPinpointAnnotate()
                    }
            }

            HStack {
                Button("取消") {
                    pinpointAnnotateTarget = nil
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button("添加批注") {
                    submitPinpointAnnotate()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(pinpointTargetQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    func submitPinpointAnnotate() {
        let query = pinpointTargetQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let target = pinpointAnnotateTarget else { return }
        let note = pinpointNoteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        pinpointAnnotateTarget = nil
        callbacks.onPinpointAnnotateNode(target.nodeID, target.assetID, query, note)
    }

    func toggleLock(nodeID: UUID) {
        let ids = effectiveNodeIDs(including: nodeID)
        _ = toggleLockSelection(ids: ids)
    }

    func addNoteNode(at worldPoint: BoardPoint? = nil) {
        var nextDoc = document
        let spawn = worldPoint ?? BoardPoint(camera.center)
        let occupied = nextDoc.nodes.compactMap { node -> BoardRect? in
            if case .groupFrame = node.kind { return nil }
            return BoardGeometry.rotatedBoundingBox(of: node)
        }
        let placed = BoardGeometry.dealFrames(
            sizes: [BoardSize(width: 260, height: 180)],
            around: spawn,
            avoiding: worldPoint == nil ? occupied : [],
            gap: 20
        ).first ?? BoardRect(x: spawn.x - 130, y: spawn.y - 90, width: 260, height: 180)
        let node = BoardNode(
            kind: .note(title: "", text: "", style: .warm, fontSize: 14),
            frame: placed,
            zIndex: (nextDoc.nodes.map(\.zIndex).max() ?? 0) + 1,
            editorialOrder: nextDoc.nodes.count
        )
        nextDoc.nodes.append(node)
        selectedNodeIDs = [node.id]
        selectedConnectorID = nil
        editingNoteID = node.id
        isNewlyCreatedEditingNote = true
        commitBoard(nextDoc, actionName: "新建便签")
    }

    func finishNoteEditing(
        nodeID: UUID,
        finalTitle: String?,
        finalText: String,
        style: NoteStyle,
        fontSize: Double,
        deleteIfEmpty: Bool
    ) {
        let wasActiveEditor = (editingNoteID == nodeID)
        if wasActiveEditor {
            editingNoteID = nil
            isNewlyCreatedEditingNote = false
        }
        guard var latest = liveDocRef.document, latest.id == document.id else { return }
        if deleteIfEmpty {
            let cleaned = BoardCommands.delete(latest, ids: [nodeID])
            if cleaned != latest {
                selectedNodeIDs.remove(nodeID)
                if let cancelEmpty = callbacks.onCancelEmptyNodeCreation {
                    cancelEmpty(cleaned, "新建便签")
                } else {
                    commitBoard(cleaned, actionName: "取消空白便签")
                }
            }
            return
        }
        guard let idx = latest.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        let clampedFont = max(12.0, min(96.0, fontSize))
        let nextKind = BoardNodeKind.note(title: finalTitle, text: finalText, style: style, fontSize: clampedFont)
        if latest.nodes[idx].kind != nextKind {
            latest.nodes[idx].kind = nextKind
            latest.nodes[idx].updatedAt = Date()
            commitBoard(latest, actionName: "编辑便签", coalescingKey: "note-\(nodeID.uuidString)")
        }
        if wasActiveEditor {
            selectedNodeIDs = [nodeID]
        }
    }

    func addGroupFrameNode(at worldPoint: BoardPoint? = nil) {
        var nextDoc = document
        let spawn = worldPoint ?? BoardPoint(camera.center)
        let minGroupZ = nextDoc.nodes.compactMap { node -> Int? in
            if case .groupFrame = node.kind { return node.zIndex }
            return nil
        }.max() ?? -11
        let node = BoardNode(
            kind: .groupFrame(title: "分组", tint: .sand),
            frame: BoardRect(x: spawn.x - 220, y: spawn.y - 160, width: 440, height: 320),
            zIndex: min(minGroupZ + 1, -1),
            editorialOrder: nextDoc.nodes.count
        )
        nextDoc.nodes.append(node)
        selectedNodeIDs = [node.id]
        selectedConnectorID = nil
        commitBoard(nextDoc, actionName: "新建分组框")
    }

    func addPaletteStripNode(at worldPoint: BoardPoint? = nil) {
        var nextDoc = document
        let spawn = worldPoint ?? BoardPoint(camera.center)
        let colors = nextDoc.extractedPalette.isEmpty
            ? [LabColor.fromHex("#C8B8A6"), LabColor.fromHex("#5C6B73"), LabColor.fromHex("#253237"), LabColor.fromHex("#E0D6CC")]
            : nextDoc.extractedPalette
        let occupied = nextDoc.nodes.compactMap { node -> BoardRect? in
            if case .groupFrame = node.kind { return nil }
            return BoardGeometry.rotatedBoundingBox(of: node)
        }
        let placed = BoardGeometry.dealFrames(
            sizes: [BoardSize(width: 420, height: 84)],
            around: spawn,
            avoiding: worldPoint == nil ? occupied : [],
            gap: 20
        ).first ?? BoardRect(x: spawn.x - 210, y: spawn.y - 42, width: 420, height: 84)
        let node = BoardNode(
            kind: .paletteStrip(colors: colors, autoSyncWithBoard: true),
            frame: placed,
            zIndex: (nextDoc.nodes.map(\.zIndex).max() ?? 0) + 1,
            editorialOrder: nextDoc.nodes.count
        )
        nextDoc.nodes.append(node)
        selectedNodeIDs = [node.id]
        selectedConnectorID = nil
        commitBoard(nextDoc, actionName: "添加色卡条")
    }

    func updateNote(boardID: UUID, nodeID: UUID, title: String?, text: String, style: NoteStyle, fontSize: Double, actionName: String = "编辑便签", coalescingKey: String? = nil) {
        // Always read the latest live document from `liveDocRef` and verify board identity so
        // debounced note flushes never overwrite concurrent drags/Undos or a newly switched board.
        guard var nextDoc = liveDocRef.document, nextDoc.id == boardID else { return }
        guard let idx = nextDoc.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        let clampedFont = max(12.0, min(96.0, fontSize))
        let nextKind = BoardNodeKind.note(title: title, text: text, style: style, fontSize: clampedFont)
        guard nextDoc.nodes[idx].kind != nextKind else { return }
        nextDoc.nodes[idx].kind = nextKind
        nextDoc.nodes[idx].updatedAt = Date()
        commitBoard(nextDoc, actionName: actionName, coalescingKey: coalescingKey ?? "note-\(nodeID.uuidString)")
    }

    func updateGroupFrame(boardID: UUID, nodeID: UUID, title: String, tint: GroupTint) {
        guard var nextDoc = liveDocRef.document, nextDoc.id == boardID else { return }
        guard let idx = nextDoc.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        let nextKind = BoardNodeKind.groupFrame(title: title, tint: tint)
        guard nextDoc.nodes[idx].kind != nextKind else { return }
        nextDoc.nodes[idx].kind = nextKind
        nextDoc.nodes[idx].updatedAt = Date()
        commitBoard(nextDoc, actionName: "编辑分组框", coalescingKey: "group-\(nodeID.uuidString)")
    }

    func togglePaletteAutoSync(nodeID: UUID) {
        var nextDoc = document
        guard let idx = nextDoc.nodes.firstIndex(where: { $0.id == nodeID }),
              case .paletteStrip(let colors, let autoSync) = nextDoc.nodes[idx].kind else { return }
        nextDoc.nodes[idx].kind = .paletteStrip(colors: colors, autoSyncWithBoard: !autoSync)
        nextDoc.nodes[idx].updatedAt = Date()
        commitBoard(nextDoc, actionName: autoSync ? "固定色卡" : "同步全板色板")
    }

    func removeNode(id: UUID) {
        let targets = effectiveNodeIDs(including: id)
        let nextDoc = BoardCommands.delete(document, ids: targets)
        guard nextDoc != document else { return }
        let remainingIDs = Set(nextDoc.nodes.map(\.id))
        selectedNodeIDs = selectedNodeIDs.intersection(remainingIDs)
        if let swapID = swappingNodeID, !remainingIDs.contains(swapID) {
            callbacks.onSelectSwapTarget(nil)
        }
        commitBoard(nextDoc, actionName: "移除元素")
        if nextDoc.referencedAssetIDs != document.referencedAssetIDs {
            callbacks.onBoardContentChanged()
        }
    }

    func deleteCurrentSelection() {
        let connSet: Set<UUID> = selectedConnectorID.map { [$0] } ?? []
        let nextDoc = BoardCommands.delete(document, ids: selectedNodeIDs, connectorIDs: connSet)
        guard nextDoc != document else { return }
        let remainingIDs = Set(nextDoc.nodes.map(\.id))
        selectedNodeIDs = selectedNodeIDs.intersection(remainingIDs)
        if let connID = selectedConnectorID, !nextDoc.connectors.contains(where: { $0.id == connID }) {
            selectedConnectorID = nil
        }
        if let swapID = swappingNodeID, !remainingIDs.contains(swapID) {
            callbacks.onSelectSwapTarget(nil)
        }
        commitBoard(nextDoc, actionName: "删除选中元素")
        if nextDoc.referencedAssetIDs != document.referencedAssetIDs {
            callbacks.onBoardContentChanged()
        }
    }

    var currentExportOptions: MoodboardExportOptions {
        MoodboardExportOptions(
            scale: exportScale,
            includeAnnotations: exportIncludeAnnotations,
            includePaletteStrip: exportIncludePalette,
            darkAppearance: colorScheme == .dark,
            background: exportBackground,
            exportSelectionOnly: exportSelectionOnly && !selectedNodeIDs.isEmpty
        )
    }

    func toolIcon(_ tool: MoodboardTool) -> String {
        switch tool {
        case .select: "cursorarrow"
        case .pan: "hand.raised"
        case .connector: "arrow.up.right"
        case .pen: "pencil.tip"
        case .eraser: "eraser"
        }
    }

    // MARK: - Live Drop-In (External Files/URLs OR Internal Charkle Assets)

    func handleCanvasDrop(providers: [NSItemProvider], screenLocation: CGPoint) -> Bool {
        guard !providers.isEmpty else { return false }
        let dropModifiers = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let dropPoint: BoardPoint? = BoardPoint(screenToWorld(screenLocation))
        let resolveCachedID: (URL) -> UUID? = { url in
            CharkleDragIdentifiers.decodeInternalCacheAssetID(from: url).flatMap { assetsByID[$0]?.id }
        }
        let syncPayload = CharkleDragPasteboardResolver.resolveSynchronously(
            from: NSPasteboard(name: .drag),
            resolveCachedAssetID: resolveCachedID
        )
        if !syncPayload.folderIDs.isEmpty {
            return false
        }
        if !syncPayload.assetIDs.isEmpty {
            callbacks.onDropLibraryAssetIDs(syncPayload.assetIDs, dropPoint)
            return true
        }
        if !syncPayload.externalFileURLs.isEmpty {
            callbacks.onDropExternalInputs(syncPayload.externalFileURLs.map { .fileURL($0) }, dropPoint, dropModifiers)
            return true
        }

        Task {
            if let privatePayload = await CharkleDragPasteboardResolver.resolvePrivateProviders(providers) {
                if !privatePayload.assetIDs.isEmpty {
                    callbacks.onDropLibraryAssetIDs(privatePayload.assetIDs, dropPoint)
                }
                return
            }
            var internalIDs: [UUID] = []
            var externalInputs: [CaptureInput] = []

            for provider in providers {
                var plainTextCandidate: String?
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                   let str = await loadPlainString(provider: provider) {
                    if let decoded = CharkleDragIdentifiers.decodeAssetIDs(from: str) {
                        internalIDs.append(contentsOf: decoded)
                        continue
                    }
                    plainTextCandidate = str
                }
                // Never treat secondary `.fileURL` items from an internal multi-asset drag as external file drops.
                guard internalIDs.isEmpty else { continue }
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                   let url = await loadURL(provider: provider, type: UTType.fileURL) {
                    if let cachedID = resolveCachedID(url) {
                        internalIDs.append(cachedID)
                    } else {
                        externalInputs.append(.fileURL(url))
                    }
                    continue
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let url = await loadURL(provider: provider, type: UTType.url) {
                    if url.isFileURL {
                        if let cachedID = resolveCachedID(url) {
                            internalIDs.append(cachedID)
                        } else {
                            externalInputs.append(.fileURL(url))
                        }
                    } else if WebBookmark.isWebURL(url) {
                        externalInputs.append(.webURL(url, title: nil, notes: nil))
                    }
                    continue
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                   let data = await loadData(provider: provider, type: UTType.image) {
                    let ext = Self.sniffImageFileExtension(data)
                    let uniqueSuffix = UUID().uuidString.prefix(8)
                    externalInputs.append(.imageData(data, suggestedName: "BoardDrop-\(uniqueSuffix).\(ext)", sourceURL: nil))
                    continue
                }
                if let text = plainTextCandidate,
                   let webURL = SocialPostURLParser.extractPostURL(from: text)
                    ?? GitHubRepoURLParser.extractRepoURL(from: text)
                    ?? WebURLParser.extractWebURL(from: text) {
                    externalInputs.append(.webURL(webURL, title: nil, notes: nil))
                }
            }

            if !internalIDs.isEmpty {
                callbacks.onDropLibraryAssetIDs(internalIDs, dropPoint)
            } else if !externalInputs.isEmpty {
                callbacks.onDropExternalInputs(externalInputs, dropPoint, dropModifiers)
            }
        }
        return true
    }

    func loadPlainString(provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let str = item as? String { continuation.resume(returning: str) }
                else if let data = item as? Data, let str = String(data: data, encoding: .utf8) { continuation.resume(returning: str) }
                else { continuation.resume(returning: nil) }
            }
        }
    }

    func loadURL(provider: NSItemProvider, type: UTType) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                if let url = item as? URL { continuation.resume(returning: url) }
                else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) { continuation.resume(returning: url) }
                else if let str = item as? String, let url = URL(string: str) { continuation.resume(returning: url) }
                else { continuation.resume(returning: nil) }
            }
        }
    }

    func loadData(provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    static func sniffImageFileExtension(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
            return "png"
        }
        if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return "jpg"
        }
        if bytes.count >= 6 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 {
            return "gif"
        }
        if bytes.count >= 12 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
            && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
            return "webp"
        }
        if bytes.count >= 4 && ((bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00)
            || (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A)) {
            return "tiff"
        }
        if bytes.count >= 12 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
            return "heic"
        }
        return "png"
    }
}
