import AppKit
import CharkleCore
import SwiftUI
import UniformTypeIdentifiers

extension MoodboardCanvasView {
    // MARK: - Selection Transform Helpers & Interactive Rotation Handle

    var selectedUnlockedNodes: [BoardNode] {
        document.nodes.filter { selectedNodeIDs.contains($0.id) && !$0.isLocked }
    }

    func prefetchBoardThumbnails() {
        // Prefetch ONLY the tier each board node actually renders (`weight >= 2` -> `.preview1400`,
        // standard cards -> `.grid520`), capped to the initial visible batch so opening a board
        // never decodes dozens of unused 5.8 MB `.preview1400` bitmaps.
        var gridIDs: [UUID] = []
        var heroIDs: [UUID] = []
        var seenGrid = Set<UUID>()
        var seenHero = Set<UUID>()
        for node in document.nodes {
            guard case .assetRef(let assetID, _, let weight, _) = node.kind else { continue }
            if weight >= 2 {
                if heroIDs.count < 8, seenHero.insert(assetID).inserted {
                    heroIDs.append(assetID)
                }
            } else {
                if gridIDs.count < 24, seenGrid.insert(assetID).inserted {
                    gridIDs.append(assetID)
                }
            }
            if gridIDs.count >= 24 && heroIDs.count >= 8 { break }
        }
        if !gridIDs.isEmpty {
            loader.prefetch(assetIDs: gridIDs, tier: .grid520)
        }
        if !heroIDs.isEmpty {
            for heroID in heroIDs where loader.cachedImage(for: heroID, tier: .preview1400) == nil {
                Task(priority: .utility) {
                    _ = await loader.loadCGImage(for: heroID, tier: .preview1400)
                }
            }
        }
    }

    func handleEscapeKey() -> Bool {
        if editingNoteID != nil {
            NotificationCenter.default.post(name: MoodboardCanvasNotifications.willCheckUnsavedChanges, object: nil)
            editingNoteID = nil
            isNewlyCreatedEditingNote = false
            NSApp.keyWindow?.makeFirstResponder(nil)
            return true
        }
        if interaction.pendingConnectorSource != nil {
            interaction.pendingConnectorSource = nil
            interaction.pendingConnectorHoverTargetID = nil
            return true
        }
        if interaction.freeformMarqueeStart != nil {
            interaction.freeformMarqueeStart = nil
            interaction.freeformMarqueeCurrent = nil
            interaction.freeformMarqueeBaseSelection = []
            interaction.marqueeCandidateIDs = []
            return true
        }
        if activeTool != .select {
            activeTool = .select
            return true
        }
        if !selectedNodeIDs.isEmpty || selectedConnectorID != nil || swappingNodeID != nil {
            selectedNodeIDs.removeAll()
            selectedConnectorID = nil
            callbacks.onSelectSwapTarget(nil)
            return true
        }
        return false
    }

    /// Window-level shortcut dispatcher routed via `CanvasInputCatcherView` so keyboard shortcuts
    /// keep working reliably regardless of Caps Lock (macOS IME switch) or SwiftUI firstResponder drift.
    func handleWindowKeyCommand(_ event: NSEvent) -> Bool {
        guard !isAnyLocalModalPresented else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // Return (36 / 76): enter screen-space editing when a single unlocked note is selected
        if (event.keyCode == 36 || event.keyCode == 76) && mods.isEmpty {
            if editingNoteID == nil,
               selectedNodeIDs.count == 1,
               let onlyID = selectedNodeIDs.first,
               let node = document.nodes.first(where: { $0.id == onlyID }),
               !node.isLocked,
               case .note = node.kind {
                editingNoteID = node.id
                isNewlyCreatedEditingNote = false
                return true
            }
            return false
        }

        // Backspace (51) or Forward Delete (117)
        if (event.keyCode == 51 || event.keyCode == 117) && mods.isEmpty {
            guard !selectedNodeIDs.isEmpty || selectedConnectorID != nil else { return false }
            deleteCurrentSelection()
            return true
        }

        // Escape (53)
        if event.keyCode == 53 && mods.isEmpty {
            return handleEscapeKey()
        }

        // Arrow-key micro-nudge (0ms, zero animation; Shift = 10pt, plain = 1pt)
        if !selectedNodeIDs.isEmpty && (mods.isEmpty || mods == [.shift]) {
            let step = mods.contains(.shift) ? 10.0 : 1.0
            switch event.keyCode {
            case 123: // Left
                return nudgeSelection(dx: -step, dy: 0)
            case 124: // Right
                return nudgeSelection(dx: step, dy: 0)
            case 125: // Down
                return nudgeSelection(dx: 0, dy: step)
            case 126: // Up
                return nudgeSelection(dx: 0, dy: -step)
            default:
                break
            }
        }

        // Zoom & Fit shortcuts via physical keyCodes (IME-layout independent)
        if mods == [.command] {
            switch event.keyCode {
            case 24, 69: // = / +
                applyZoom(factor: 1.25, anchorScreenPoint: CGPoint(x: viewportSize.width * 0.5, y: viewportSize.height * 0.5))
                persistCameraViewport()
                return true
            case 27, 78: // -
                applyZoom(factor: 0.80, anchorScreenPoint: CGPoint(x: viewportSize.width * 0.5, y: viewportSize.height * 0.5))
                persistCameraViewport()
                return true
            case 29, 82: // 0
                setZoomPreset(1.0)
                return true
            default:
                break
            }
        }
        if mods == [.shift] {
            if event.keyCode == 18 || event.keyCode == 83 { // Shift+1
                fitBoardToScreen()
                return true
            }
            if event.keyCode == 19 || event.keyCode == 84 { // Shift+2
                fitSelectionToScreen()
                return true
            }
        }

        // Layer ordering via physical keyCodes `[` (33) and `]` (30) so non-Latin layouts also work
        if !selectedNodeIDs.isEmpty {
            if mods == [.command] {
                if event.keyCode == 30 { return moveSelectionLayer(.forward) }
                if event.keyCode == 33 { return moveSelectionLayer(.backward) }
            } else if mods == [.command, .option] {
                if event.keyCode == 30 { return moveSelectionLayer(.front) }
                if event.keyCode == 33 { return moveSelectionLayer(.back) }
            }
        }

        guard let lower = event.charactersIgnoringModifiers?.lowercased(), lower.count == 1 else {
            return false
        }

        if mods == [.command] {
            switch lower {
            case "a":
                selectedNodeIDs = Set(document.nodes.map(\.id))
                selectedConnectorID = nil
                return true
            case "c":
                return copySelectedNodes()
            case "x":
                guard !selectedNodeIDs.isEmpty else { return false }
                cutBoardNodes(selectedNodeIDs)
                return true
            case "v":
                pasteIntoBoard(at: defaultPasteLocation(), importMode: nil)
                return true
            case "d":
                return duplicateSelection()
            case "g":
                return groupSelection()
            case "l":
                return toggleLockSelection()
            case "]":
                return moveSelectionLayer(.forward)
            case "[":
                return moveSelectionLayer(.backward)
            default:
                return false
            }
        }

        if mods == [.command, .shift], lower == "g" {
            return ungroupSelection()
        }

        if mods == [.command, .option] {
            if lower == "]" { return moveSelectionLayer(.front) }
            if lower == "[" { return moveSelectionLayer(.back) }
        }

        if !selectedUnlockedNodes.isEmpty {
            if lower == "r" && mods.isEmpty {
                rotateSelectedNodes(by: 90)
                return true
            }
            if lower == "r" && mods == [.shift] {
                rotateSelectedNodes(by: -90)
                return true
            }
            if lower == "h" && mods == [.shift] {
                flipSelectedNodes(horizontal: true)
                return true
            }
            if lower == "v" && mods == [.shift] {
                flipSelectedNodes(horizontal: false)
                return true
            }
        }

        guard mods.isEmpty else { return false }
        switch lower {
        case "v": activeTool = .select; return true
        case "h": activeTool = .pan; return true
        case "c": activeTool = .connector; return true
        case "p": activeTool = .pen; return true
        case "e": activeTool = .eraser; return true
        default: return false
        }
    }

    // MARK: - BoardCommands Canvas Bridges

    static let boardFragmentPasteboardType = NSPasteboard.PasteboardType(BoardFragment.pasteboardTypeIdentifier)

    @discardableResult
    func alignSelection(to alignment: BoardAlignment) -> Bool {
        let next = BoardCommands.align(document, ids: selectedNodeIDs, to: alignment)
        guard next != document else { return false }
        withAnimation(CanvasMotion.accessible(CanvasMotion.moveOnScreen, reduced: reduceMotion)) {
            commitBoard(next, actionName: "对齐元素")
        }
        return true
    }

    @discardableResult
    func distributeSelection(axis: BoardAxis) -> Bool {
        let next = BoardCommands.distribute(document, ids: selectedNodeIDs, axis: axis)
        guard next != document else { return false }
        withAnimation(CanvasMotion.accessible(CanvasMotion.moveOnScreen, reduced: reduceMotion)) {
            commitBoard(next, actionName: axis == .horizontal ? "水平等距分布" : "垂直等距分布")
        }
        return true
    }

    @discardableResult
    func moveSelectionLayer(_ move: BoardLayerMove, ids overrideIDs: Set<UUID>? = nil) -> Bool {
        let targetIDs = overrideIDs ?? selectedNodeIDs
        let next = BoardCommands.moveLayer(document, ids: targetIDs, move)
        guard next != document else { return false }
        let label: String = switch move {
        case .front: "置于顶层"
        case .forward: "上移一层"
        case .backward: "下移一层"
        case .back: "置于底层"
        }
        commitBoard(next, actionName: label)
        return true
    }

    @discardableResult
    func nudgeSelection(dx: Double, dy: Double) -> Bool {
        let next = BoardCommands.nudge(document, ids: selectedNodeIDs, dx: dx, dy: dy)
        guard next != document else { return false }
        // High-frequency keyboard micro-nudge MUST stay 0ms with zero animation.
        commitBoard(next, actionName: "微调位置", coalescingKey: "canvas-nudge")
        return true
    }

    @discardableResult
    func duplicateSelection(ids overrideIDs: Set<UUID>? = nil, offset: BoardPoint = BoardPoint(x: 24, y: 24)) -> Bool {
        let targetIDs = overrideIDs ?? selectedNodeIDs
        let (next, createdIDs) = BoardCommands.duplicate(document, ids: targetIDs, offset: offset)
        guard !createdIDs.isEmpty else { return false }
        selectedNodeIDs = createdIDs
        selectedConnectorID = nil
        commitBoard(next, actionName: "复制元素")
        if next.referencedAssetIDs != document.referencedAssetIDs {
            callbacks.onBoardContentChanged()
        }
        return true
    }

    @discardableResult
    func groupSelection(ids overrideIDs: Set<UUID>? = nil) -> Bool {
        let targetIDs = overrideIDs ?? selectedNodeIDs
        guard !targetIDs.isEmpty else { return false }
        let hasGroup = document.nodes.contains { node in
            guard targetIDs.contains(node.id) else { return false }
            if case .groupFrame = node.kind { return true }
            return false
        }
        if hasGroup {
            callbacks.onShowNotice("分组暂不支持嵌套", "square.dashed")
            return true
        }
        guard let (next, groupID) = BoardCommands.group(document, ids: targetIDs) else { return false }
        selectedNodeIDs = [groupID]
        selectedConnectorID = nil
        commitBoard(next, actionName: "编组分框")
        return true
    }

    @discardableResult
    func ungroupSelection(ids overrideIDs: Set<UUID>? = nil) -> Bool {
        let targetIDs = overrideIDs ?? selectedNodeIDs
        let groupIDs = document.nodes.compactMap { node -> UUID? in
            guard targetIDs.contains(node.id), !node.isLocked else { return nil }
            if case .groupFrame = node.kind { return node.id }
            return nil
        }
        guard !groupIDs.isEmpty else { return false }
        var next = document
        for gid in groupIDs {
            next = BoardCommands.ungroup(next, groupID: gid)
        }
        guard next != document else { return false }
        selectedNodeIDs.subtract(groupIDs)
        commitBoard(next, actionName: "解散分组")
        return true
    }

    @discardableResult
    func toggleLockSelection(ids overrideIDs: Set<UUID>? = nil) -> Bool {
        let targetIDs = overrideIDs ?? selectedNodeIDs
        let targets = document.nodes.filter { targetIDs.contains($0.id) }
        guard !targets.isEmpty else { return false }
        let shouldLock = targets.contains { !$0.isLocked }
        let next = BoardCommands.setLocked(document, ids: targetIDs, shouldLock)
        guard next != document else { return false }
        commitBoard(next, actionName: shouldLock ? "锁定元素" : "解锁元素")
        return true
    }

    @discardableResult
    func copySelectedNodes(ids overrideIDs: Set<UUID>? = nil) -> Bool {
        let targetIDs = overrideIDs ?? selectedNodeIDs
        let frag = BoardCommands.fragment(from: document, ids: targetIDs)
        guard !frag.isEmpty else { return false }

        let assetIDs: [UUID] = {
            var seen = Set<UUID>()
            return frag.nodes.compactMap { node in
                guard let id = node.referencedAssetID, seen.insert(id).inserted else { return nil }
                return id
            }
        }()

        let encoded = frag.encodeData()
        if !assetIDs.isEmpty {
            if let atomicCopy = callbacks.onCopyAssetsWithFragment {
                atomicCopy(assetIDs, encoded)
            } else {
                callbacks.onCopyAssets(assetIDs)
            }
        } else if let encoded {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.declareTypes([Self.boardFragmentPasteboardType], owner: nil)
            pb.setData(encoded, forType: Self.boardFragmentPasteboardType)
            callbacks.onShowNotice("已拷贝 \(frag.nodes.count) 项画布元素", "doc.on.doc")
        }
        return true
    }

    func pasteIntoBoard(at worldPoint: BoardPoint?, importMode: LocalImportMode?) {
        // When no explicit file-move/link import override is requested, prefer our full-fidelity
        // BoardFragment payload so notes, groups, palette strips, crops, rotations, and connectors restore cleanly.
        if importMode == nil,
           let data = NSPasteboard.general.data(forType: Self.boardFragmentPasteboardType),
           let frag = BoardFragment.decodeData(data),
           !frag.isEmpty {
            let anchor = worldPoint ?? defaultPasteLocation() ?? BoardPoint(x: 540, y: 360)
            let (next, pastedIDs) = BoardCommands.paste(frag, into: document, around: anchor)
            guard !pastedIDs.isEmpty else { return }
            selectedNodeIDs = pastedIDs
            selectedConnectorID = nil
            commitBoard(next, actionName: "粘贴元素")
            if next.referencedAssetIDs != document.referencedAssetIDs {
                callbacks.onBoardContentChanged()
            }
            return
        }
        callbacks.onPasteIntoBoard(worldPoint ?? defaultPasteLocation(), importMode)
    }

    @discardableResult
    func reverseSelectedConnector() -> Bool {
        guard let connID = selectedConnectorID else { return false }
        let next = BoardCommands.reverseConnector(document, id: connID)
        guard next != document else { return false }
        commitBoard(next, actionName: "调换连线方向")
        return true
    }

    @discardableResult
    func updateSelectedConnector(actionName: String = "编辑连线", _ mutate: (inout BoardConnector) -> Void) -> Bool {
        guard let connID = selectedConnectorID else { return false }
        let next = BoardCommands.updateConnector(document, id: connID, mutate)
        guard next != document else { return false }
        commitBoard(next, actionName: actionName)
        return true
    }

    func commitGroupScale(factor: Double, anchor: BoardPoint) {
        let next = BoardCommands.scale(document, ids: selectedNodeIDs, factor: factor, anchor: anchor)
        guard next != document else { return }
        commitBoard(next, actionName: "等比缩放")
    }

    func normalizeDegrees(_ degrees: Double) -> Double {
        var d = degrees.truncatingRemainder(dividingBy: 360.0)
        if d > 180.0 { d -= 360.0 }
        if d <= -180.0 { d += 360.0 }
        if abs(d) < 0.05 { d = 0 }
        return d
    }

    func rotateSelectedNodes(by delta: Double) {
        rotateNodes(Set(selectedUnlockedNodes.map(\.id)), by: delta)
    }

    func rotateNodes(_ ids: Set<UUID>, by delta: Double) {
        guard !ids.isEmpty else { return }
        var nextDoc = document
        var changed = false
        for idx in nextDoc.nodes.indices where ids.contains(nextDoc.nodes[idx].id) && !nextDoc.nodes[idx].isLocked {
            nextDoc.nodes[idx].rotationDegrees = normalizeDegrees(nextDoc.nodes[idx].rotationDegrees + delta)
            nextDoc.nodes[idx].updatedAt = Date()
            changed = true
        }
        if changed {
            withAnimation(CanvasMotion.accessible(CanvasMotion.settleStrong, reduced: reduceMotion)) {
                commitBoard(nextDoc, actionName: "旋转元素")
            }
        }
    }

    func resetRotation(for ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        var nextDoc = document
        var changed = false
        for idx in nextDoc.nodes.indices where ids.contains(nextDoc.nodes[idx].id) && !nextDoc.nodes[idx].isLocked {
            if abs(nextDoc.nodes[idx].rotationDegrees) > 0.01 {
                nextDoc.nodes[idx].rotationDegrees = 0
                nextDoc.nodes[idx].updatedAt = Date()
                changed = true
            }
        }
        if changed {
            withAnimation(CanvasMotion.accessible(CanvasMotion.settleStrong, reduced: reduceMotion)) {
                commitBoard(nextDoc, actionName: "重置角度")
            }
        }
    }

    func flipSelectedNodes(horizontal: Bool) {
        flipNodes(Set(selectedUnlockedNodes.map(\.id)), horizontal: horizontal)
    }

    func flipNodes(_ ids: Set<UUID>, horizontal: Bool) {
        guard !ids.isEmpty else { return }
        var nextDoc = document
        var changed = false
        for idx in nextDoc.nodes.indices where ids.contains(nextDoc.nodes[idx].id) && !nextDoc.nodes[idx].isLocked {
            if horizontal {
                nextDoc.nodes[idx].flipHorizontal.toggle()
            } else {
                nextDoc.nodes[idx].flipVertical.toggle()
            }
            nextDoc.nodes[idx].updatedAt = Date()
            changed = true
        }
        if changed {
            withAnimation(CanvasMotion.accessible(CanvasMotion.settleStrong, reduced: reduceMotion)) {
                commitBoard(nextDoc, actionName: horizontal ? "水平翻转" : "垂直翻转")
            }
        }
    }

    /// Top-center interactive rotation knob attached to a selected unlocked node in Freeform mode.
    /// Drag freely to rotate (hold Shift for 15° steps; magnetic snap near 0°/±90°/180°); double-click resets to 0°.
    func rotationHandleOverlay(
        node: BoardNode,
        screenCenter: CGPoint,
        height: CGFloat,
        currentRotation: Double
    ) -> some View {
        let isDraggingThis = interaction.rotatingNodeID == node.id
        return VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(isDraggingThis ? Color.accentColor : Color.white)
                    .frame(width: 22, height: 22)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.accentColor, lineWidth: 1.5)
                    )
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 1)

                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isDraggingThis ? .white : Color.accentColor)
            }
            .overlay(alignment: .top) {
                if isDraggingThis {
                    Text("\(Int(currentRotation.rounded()))°")
                        .font(CanvasSurface.text(.caption, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.76), in: Capsule(style: .continuous))
                        .rotationEffect(.degrees(-currentRotation))
                        .offset(y: -28)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Circle().inset(by: -6))
            .onTapGesture(count: 2) {
                resetRotation(for: [node.id])
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("charkle-freeform-stage"))
                    .onChanged { value in
                        let angleNow = atan2(
                            Double(value.location.y - screenCenter.y),
                            Double(value.location.x - screenCenter.x)
                        ) * 180.0 / .pi
                        if interaction.rotatingNodeID == nil {
                            interaction.rotatingNodeID = node.id
                            interaction.rotationStartDegrees = node.rotationDegrees
                            interaction.rotationDragStartAngle = angleNow
                        }
                        var raw = normalizeDegrees(interaction.rotationStartDegrees + (angleNow - interaction.rotationDragStartAngle))
                        if NSEvent.modifierFlags.contains(.shift) {
                            raw = normalizeDegrees((raw / 15.0).rounded() * 15.0)
                        } else {
                            // Soft magnetic snap near cardinal angles (0°, ±90°, 180°)
                            let cardinals: [Double] = [0, 90, -90, 180, -180]
                            for target in cardinals where abs(raw - target) <= 3.0 {
                                raw = target == -180 ? 180 : target
                                break
                            }
                        }
                        interaction.liveRotationDegrees = raw
                    }
                    .onEnded { _ in
                        let finalAngle = interaction.liveRotationDegrees
                        interaction.rotatingNodeID = nil
                        interaction.liveRotationDegrees = nil
                        if let finalAngle, abs(finalAngle - node.rotationDegrees) > 0.05 {
                            var nextDoc = document
                            if let idx = nextDoc.nodes.firstIndex(where: { $0.id == node.id }) {
                                nextDoc.nodes[idx].rotationDegrees = normalizeDegrees(finalAngle)
                                nextDoc.nodes[idx].updatedAt = Date()
                                commitBoard(nextDoc, actionName: "旋转元素")
                            }
                        }
                    }
            )
            .charkleTooltip("拖拽旋转", group: "moodboard-handles", edge: .top)

            Rectangle()
                .fill(Color.accentColor.opacity(0.75))
                .frame(width: 1.5, height: 14)
                .allowsHitTesting(false)
        }
        .offset(y: -(height * 0.5 + 18))
    }

    /// Quiet, context-sensitive bottom action bar (strictly ≤5 top-level slots, zero card-top clutter).
    /// Replaces both the old transform-only bar and the drifting root connector popover.
    @ViewBuilder
    func contextualSelectionHUD(compactConnectorBar: Bool) -> some View {
        if let connID = selectedConnectorID,
           let connector = document.connectors.first(where: { $0.id == connID }) {
            selectedConnectorContextualBar(connector: connector, compact: compactConnectorBar)
        } else if selectedNodeIDs.count >= 2 {
            multiSelectContextualBar
        } else if let onlyID = selectedNodeIDs.first,
                  let node = document.nodes.first(where: { $0.id == onlyID }) {
            singleNodeContextualBar(node: node)
        }
    }

    private var hudHairlineDivider: some View {
        Rectangle()
            .fill(CanvasSurface.hairline(for: colorScheme))
            .frame(width: CanvasSurface.hairlineWidth, height: 15)
            .padding(.horizontal, 2)
    }

    private var multiSelectContextualBar: some View {
        let targets = document.nodes.filter { selectedNodeIDs.contains($0.id) }
        let unlocked = targets.filter { !$0.isLocked }
        let anyUnlocked = !unlocked.isEmpty
        let allLocked = !targets.isEmpty && unlocked.isEmpty

        return HStack(spacing: 4) {
            Text("已选 \(targets.count) 项")
                .font(CanvasSurface.text(.caption, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)

            hudHairlineDivider

            // Slot 1: Align & Distribute menu
            Menu {
                Button { _ = alignSelection(to: .left) } label: { Label("左对齐", systemImage: "align.horizontal.left") }
                Button { _ = alignSelection(to: .centerX) } label: { Label("水平居中", systemImage: "align.horizontal.center") }
                Button { _ = alignSelection(to: .right) } label: { Label("右对齐", systemImage: "align.horizontal.right") }
                Divider()
                Button { _ = alignSelection(to: .top) } label: { Label("顶部对齐", systemImage: "align.vertical.top") }
                Button { _ = alignSelection(to: .centerY) } label: { Label("垂直居中", systemImage: "align.vertical.center") }
                Button { _ = alignSelection(to: .bottom) } label: { Label("底部对齐", systemImage: "align.vertical.bottom") }
                if unlocked.count >= 3 {
                    Divider()
                    Button { _ = distributeSelection(axis: .horizontal) } label: { Label("水平等距分布", systemImage: "distribute.horizontal.center") }
                    Button { _ = distributeSelection(axis: .vertical) } label: { Label("垂直等距分布", systemImage: "distribute.vertical.center") }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "align.horizontal.left")
                        .font(.system(size: 11.5, weight: .medium))
                    Text("对齐")
                        .font(CanvasSurface.text(.caption, weight: .medium))
                }
                .foregroundStyle(anyUnlocked ? .primary : .secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .disabled(!anyUnlocked)
            .charkleTooltip("对齐与等距分布", group: "moodboard-transform", edge: .top)

            // Slot 2: Group
            transformPillButton(icon: "rectangle.dashed", label: "编组分框 (⌘G)") {
                _ = groupSelection()
            }

            // Slot 3: Tidy selected
            transformPillButton(icon: "sparkles.rectangle.stack", label: "整理所选元素") {
                tidyFreeformNodes()
            }

            // Slot 4: Lock / Unlock
            transformPillButton(
                icon: allLocked ? "lock.open" : "lock",
                label: allLocked ? "解锁所选 (⌘L)" : "锁定所选 (⌘L)",
                isActive: allLocked
            ) {
                _ = toggleLockSelection()
            }

            // Slot 5: Overflow (Rotate / Flip / Layer / Duplicate / Delete)
            selectionMoreMenu(nodes: targets)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .canvasLiquidGlass(in: Capsule(style: .continuous))
    }

    @ViewBuilder
    private func singleNodeContextualBar(node: BoardNode) -> some View {
        switch node.kind {
        case .assetRef(let assetID, _, _, _):
            HStack(spacing: 4) {
                transformPillButton(
                    icon: node.isLocked ? "lock.open" : "lock",
                    label: node.isLocked ? "解锁位置 (⌘L)" : "锁定位置 (⌘L)",
                    isActive: node.isLocked
                ) {
                    toggleLock(nodeID: node.id)
                }

                transformPillButton(icon: "scope", label: "在素材库中定位") {
                    callbacks.onRevealInLibrary(assetID)
                }

                transformPillButton(
                    icon: "arrow.triangle.2.circlepath",
                    label: "替换素材",
                    isActive: swappingNodeID == node.id
                ) {
                    callbacks.onSelectSwapTarget(swappingNodeID == node.id ? nil : node.id)
                }

                if abs(node.rotationDegrees) > 0.1 && !node.isLocked {
                    Button {
                        resetRotation(for: [node.id])
                    } label: {
                        HStack(spacing: 3) {
                            Text("\(Int(node.rotationDegrees.rounded()))°")
                                .font(CanvasSurface.text(.caption, weight: .semibold))
                                .monospacedDigit()
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.12), in: Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .charkleTooltip("重置角度", group: "moodboard-transform", edge: .top)
                }

                selectionMoreMenu(nodes: [node])
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .canvasLiquidGlass(in: Capsule(style: .continuous))

        case .note(let title, let text, let style, let fontSize):
            HStack(spacing: 4) {
                if !node.isLocked {
                    HStack(spacing: 2) {
                        ForEach(NoteStyle.allCases, id: \.self) { candidate in
                            let c = NoteStylePalette.colors(for: candidate)
                            Button {
                                updateNote(
                                    boardID: document.id,
                                    nodeID: node.id,
                                    title: title,
                                    text: text,
                                    style: candidate,
                                    fontSize: fontSize,
                                    actionName: "更改便签主题"
                                )
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(c.background)
                                        .frame(width: 12, height: 12)
                                        .overlay(
                                            Circle().strokeBorder(
                                                candidate == style ? Color.accentColor : c.foreground.opacity(0.32),
                                                lineWidth: candidate == style ? 1.6 : CanvasSurface.hairlineWidth
                                            )
                                        )
                                }
                                .frame(width: 18, height: 18)
                                .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(NoteStylePalette.label(for: candidate))
                            .charkleTooltip(NoteStylePalette.label(for: candidate), group: "moodboard-transform", edge: .top)
                        }
                    }
                    .padding(.horizontal, 2)

                    hudHairlineDivider

                    transformPillButton(icon: "pencil", label: "编辑便签 (Return)") {
                        editingNoteID = node.id
                        isNewlyCreatedEditingNote = false
                    }
                }

                transformPillButton(
                    icon: node.isLocked ? "lock.open" : "lock",
                    label: node.isLocked ? "解锁位置 (⌘L)" : "锁定位置 (⌘L)",
                    isActive: node.isLocked
                ) {
                    toggleLock(nodeID: node.id)
                }

                selectionMoreMenu(nodes: [node])
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .canvasLiquidGlass(in: Capsule(style: .continuous))

        case .groupFrame(let title, let tint):
            HStack(spacing: 4) {
                if !node.isLocked {
                    HStack(spacing: 2) {
                        ForEach(GroupTint.allCases, id: \.self) { candidate in
                            Button {
                                updateGroupFrame(boardID: document.id, nodeID: node.id, title: title, tint: candidate)
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(GroupTintPalette.accent(for: candidate))
                                        .frame(width: 11, height: 11)
                                        .overlay(
                                            Circle().strokeBorder(
                                                candidate == tint ? Color.accentColor : Color.clear,
                                                lineWidth: 1.6
                                            )
                                        )
                                }
                                .frame(width: 18, height: 18)
                                .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(GroupTintPalette.label(for: candidate))
                            .charkleTooltip(GroupTintPalette.label(for: candidate), group: "moodboard-transform", edge: .top)
                        }
                    }
                    .padding(.horizontal, 2)

                    hudHairlineDivider

                    transformPillButton(icon: "rectangle.3.group", label: "整理框内素材") {
                        reflowGroupFrameNow(nodeID: node.id)
                    }
                }

                transformPillButton(
                    icon: node.isLocked ? "lock.open" : "lock",
                    label: node.isLocked ? "解锁分组 (⌘L)" : "锁定分组 (⌘L)",
                    isActive: node.isLocked
                ) {
                    toggleLock(nodeID: node.id)
                }

                selectionMoreMenu(nodes: [node])
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .canvasLiquidGlass(in: Capsule(style: .continuous))

        case .paletteStrip(_, let autoSync):
            HStack(spacing: 4) {
                transformPillButton(
                    icon: "arrow.triangle.2.circlepath",
                    label: autoSync ? "已自动同步画板配色" : "开启自动同步画板配色",
                    isActive: autoSync
                ) {
                    togglePaletteAutoSync(nodeID: node.id)
                }

                transformPillButton(
                    icon: node.isLocked ? "lock.open" : "lock",
                    label: node.isLocked ? "解锁位置 (⌘L)" : "锁定位置 (⌘L)",
                    isActive: node.isLocked
                ) {
                    toggleLock(nodeID: node.id)
                }

                selectionMoreMenu(nodes: [node])
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .canvasLiquidGlass(in: Capsule(style: .continuous))
        }
    }

    private func selectionMoreMenu(nodes: [BoardNode]) -> some View {
        let ids = Set(nodes.map(\.id))
        let hasUnlocked = nodes.contains { !$0.isLocked }
        let singleGroup: Bool = nodes.count == 1 && {
            if case .groupFrame = nodes[0].kind { return true }
            return false
        }()

        return Menu {
            if hasUnlocked {
                Button { rotateNodes(ids, by: 90) } label: { Label("顺时针旋转 90°", systemImage: "rotate.right") }
                Button { rotateNodes(ids, by: -90) } label: { Label("逆时针旋转 90°", systemImage: "rotate.left") }
                if nodes.contains(where: { abs($0.rotationDegrees) > 0.1 }) {
                    Button { resetRotation(for: ids) } label: { Label("重置角度", systemImage: "arrow.uturn.backward") }
                }
                Button { flipNodes(ids, horizontal: true) } label: { Label("水平翻转", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                Button { flipNodes(ids, horizontal: false) } label: { Label("垂直翻转", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") }
                Divider()
            }

            Button { _ = moveSelectionLayer(.front, ids: ids) } label: { Label("置于顶层", systemImage: "square.3.layers.3d.top.filled") }
            Button { _ = moveSelectionLayer(.forward, ids: ids) } label: { Label("上移一层", systemImage: "chevron.up.square") }
            Button { _ = moveSelectionLayer(.backward, ids: ids) } label: { Label("下移一层", systemImage: "chevron.down.square") }
            Button { _ = moveSelectionLayer(.back, ids: ids) } label: { Label("置于底层", systemImage: "square.3.layers.3d.bottom.filled") }

            Divider()

            Button { _ = duplicateSelection(ids: ids) } label: { Label("复制副本", systemImage: "plus.square.on.square") }
            if singleGroup {
                Button { _ = ungroupSelection(ids: ids) } label: { Label("解散分组框", systemImage: "rectangle.on.rectangle.slash") }
                    .disabled(!hasUnlocked)
            } else {
                Button { _ = groupSelection(ids: ids) } label: { Label("编组分框", systemImage: "rectangle.dashed") }
            }

            Divider()

            Button(role: .destructive) {
                deleteCurrentSelection()
            } label: {
                Label("移除所选", systemImage: "trash")
            }
            .disabled(!hasUnlocked)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.84))
                .frame(width: 28, height: 26)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("更多操作")
        .charkleTooltip("更多操作", group: "moodboard-transform", edge: .top)
    }

    private func selectedConnectorContextualBar(connector: BoardConnector, compact: Bool) -> some View {
        let styleBinding = Binding<ConnectorStyle>(
            get: { connector.style },
            set: { nextStyle in
                _ = updateSelectedConnector(actionName: "更改连线样式") { $0.style = nextStyle }
            }
        )

        return HStack(spacing: compact ? 4 : 6) {
            if compact {
                Menu {
                    Button { _ = updateSelectedConnector(actionName: "更改连线样式") { $0.style = .curved } } label: {
                        connector.style == .curved ? AnyView(Label("曲线", systemImage: "checkmark")) : AnyView(Text("曲线"))
                    }
                    Button { _ = updateSelectedConnector(actionName: "更改连线样式") { $0.style = .elbow } } label: {
                        connector.style == .elbow ? AnyView(Label("折线", systemImage: "checkmark")) : AnyView(Text("折线"))
                    }
                    Button { _ = updateSelectedConnector(actionName: "更改连线样式") { $0.style = .straight } } label: {
                        connector.style == .straight ? AnyView(Label("直线", systemImage: "checkmark")) : AnyView(Text("直线"))
                    }
                    Divider()
                    Button { _ = updateSelectedConnector(actionName: "切换虚线") { $0.dashed.toggle() } } label: {
                        connector.dashed ? AnyView(Label("虚线", systemImage: "checkmark")) : AnyView(Text("虚线"))
                    }
                } label: {
                    Image(systemName: "scribble.variable")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 26, height: 24)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .charkleTooltip("线型与虚线", group: "moodboard-connector", edge: .top)
            } else {
                Picker("", selection: styleBinding) {
                    Text("曲线").tag(ConnectorStyle.curved)
                    Text("折线").tag(ConnectorStyle.elbow)
                    Text("直线").tag(ConnectorStyle.straight)
                }
                .pickerStyle(.segmented)
                .frame(width: 112)

                Button {
                    _ = updateSelectedConnector(actionName: "切换虚线") { $0.dashed.toggle() }
                } label: {
                    Text("虚线")
                        .font(CanvasSurface.text(.caption, weight: .medium))
                        .foregroundStyle(connector.dashed ? Color.accentColor : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            connector.dashed ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: CanvasSurface.Radius.chip, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .charkleTooltip("虚线", group: "moodboard-connector", edge: .top)
            }

            hudHairlineDivider

            if compact {
                Menu {
                    ForEach(Self.connectorColorSwatches, id: \.hex) { swatch in
                        let active = connector.colorHex.caseInsensitiveCompare(swatch.hex) == .orderedSame
                        Button {
                            _ = updateSelectedConnector(actionName: "更改连线颜色") { $0.colorHex = swatch.hex }
                        } label: {
                            if active { Label(swatch.name, systemImage: "checkmark") }
                            else { Text(swatch.name) }
                        }
                    }
                } label: {
                    Circle()
                        .fill(Color(charkleHex: connector.colorHex))
                        .frame(width: 14, height: 14)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: CanvasSurface.hairlineWidth))
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .charkleTooltip("连线颜色", group: "moodboard-connector", edge: .top)
            } else {
                HStack(spacing: 2) {
                    ForEach(Self.connectorColorSwatches, id: \.hex) { swatch in
                        let active = connector.colorHex.caseInsensitiveCompare(swatch.hex) == .orderedSame
                        Button {
                            _ = updateSelectedConnector(actionName: "更改连线颜色") { $0.colorHex = swatch.hex }
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color(charkleHex: swatch.hex))
                                    .frame(width: 12, height: 12)
                                    .overlay(
                                        Circle().strokeBorder(
                                            active ? Color.accentColor : Color.white.opacity(0.35),
                                            lineWidth: active ? 1.8 : CanvasSurface.hairlineWidth
                                        )
                                    )
                            }
                            .frame(width: 18, height: 18)
                            .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(swatch.name)
                        .charkleTooltip(swatch.name, group: "moodboard-connector", edge: .top)
                    }
                }
            }

            hudHairlineDivider

            transformPillButton(icon: "arrow.left.arrow.right", label: "调换箭头方向") {
                _ = reverseSelectedConnector()
            }

            TextField("连线标签…", text: $connectorLabelDraftInline)
                .textFieldStyle(.plain)
                .focused($isConnectorLabelFocused)
                .font(CanvasSurface.text(.caption))
                .frame(width: compact ? 72 : 96)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: CanvasSurface.Radius.chip, style: .continuous))
                .onSubmit {
                    commitConnectorInlineLabel(for: connector.id, clearFocus: true)
                }
                .onExitCommand {
                    connectorLabelDraftInline = connector.label ?? ""
                    isConnectorLabelFocused = false
                    NSApp.keyWindow?.makeFirstResponder(nil)
                }

            transformPillButton(icon: "trash", label: "删除连线") {
                deleteCurrentSelection()
            }
        }
        .padding(.horizontal, compact ? 7 : 9)
        .padding(.vertical, 5)
        .canvasLiquidGlass(in: Capsule(style: .continuous))
    }

    func commitConnectorInlineLabel(for connID: UUID? = nil, clearFocus: Bool = true) {
        guard let targetID = connID ?? selectedConnectorID,
              let baseDoc = liveDocRef.document ?? Optional(document),
              let existing = baseDoc.connectors.first(where: { $0.id == targetID }) else {
            return
        }
        let trimmed = connectorLabelDraftInline.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.isEmpty ? nil : trimmed
        if existing.label != normalized {
            let next = BoardCommands.updateConnector(baseDoc, id: targetID) {
                $0.label = normalized
            }
            if next != baseDoc {
                commitBoard(next, actionName: "编辑连线标签")
            }
        }
        if clearFocus {
            isConnectorLabelFocused = false
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }

    func transformPillButton(
        icon: String,
        label: String,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : .primary)
                .frame(width: 28, height: 26)
                .background(
                    isActive ? Color.accentColor.opacity(0.14) : Color.clear,
                    in: RoundedRectangle(cornerRadius: CanvasSurface.Radius.chip, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .charkleTooltip(label, group: "moodboard-transform", edge: .top)
    }

    // MARK: - Selection & Quick Look Helpers

    var isEditingTextInWindow: Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        return responder is NSTextView || responder is NSTextField || responder is NSText
    }

    func defaultPasteLocation() -> BoardPoint? {
        BoardPoint(camera.center)
    }

    func effectiveNodeIDs(including anchorNodeID: UUID) -> Set<UUID> {
        if selectedNodeIDs.contains(anchorNodeID) {
            return selectedNodeIDs
        }
        return [anchorNodeID]
    }

    func selectedAssetIDs() -> [UUID] {
        var seen = Set<UUID>()
        var result: [UUID] = []
        for node in document.nodes where selectedNodeIDs.contains(node.id) {
            if let assetID = node.referencedAssetID, seen.insert(assetID).inserted {
                result.append(assetID)
            }
        }
        return result
    }

    func effectiveAssetIDs(including anchorNodeID: UUID, fallbackAssetID: UUID) -> [UUID] {
        if selectedNodeIDs.contains(anchorNodeID) {
            let ids = selectedAssetIDs()
            if !ids.isEmpty { return ids }
        }
        return [fallbackAssetID]
    }

    func cutBoardNodes(_ nodeIDs: Set<UUID>) {
        guard !nodeIDs.isEmpty else { return }
        let frag = BoardCommands.fragment(from: document, ids: nodeIDs)
        guard !frag.isEmpty else { return }

        let assetIDs: [UUID] = {
            var seen = Set<UUID>()
            return frag.nodes.compactMap { node in
                guard let id = node.referencedAssetID, seen.insert(id).inserted else { return nil }
                return id
            }
        }()

        let encoded = frag.encodeData()
        if !assetIDs.isEmpty {
            if let atomicCut = callbacks.onCutAssetsWithFragment {
                atomicCut(assetIDs, encoded)
            } else {
                callbacks.onCutAssets(assetIDs)
            }
        } else if let encoded {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.declareTypes([Self.boardFragmentPasteboardType], owner: nil)
            pb.setData(encoded, forType: Self.boardFragmentPasteboardType)
            callbacks.onShowNotice("已剪切 \(frag.nodes.count) 项画布元素", "scissors")
        }

        let nextDoc = BoardCommands.delete(document, ids: nodeIDs)
        guard nextDoc != document else { return }
        let remainingIDs = Set(nextDoc.nodes.map(\.id))
        let removedIDs = selectedNodeIDs.subtracting(remainingIDs)
        selectedNodeIDs.subtract(removedIDs)
        if let swapID = swappingNodeID, !remainingIDs.contains(swapID) {
            callbacks.onSelectSwapTarget(nil)
        }
        commitBoard(nextDoc, actionName: "剪切元素")
        if nextDoc.referencedAssetIDs != document.referencedAssetIDs {
            callbacks.onBoardContentChanged()
        }
    }

    func clearCanvasSelection() {
        if editingNoteID != nil {
            NotificationCenter.default.post(name: MoodboardCanvasNotifications.willCheckUnsavedChanges, object: nil)
            editingNoteID = nil
            isNewlyCreatedEditingNote = false
        }
        selectedNodeIDs.removeAll()
        selectedConnectorID = nil
        callbacks.onSelectSwapTarget(nil)
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    func openQuickLookForSelectedNode() -> Bool {
        guard let node = document.nodes.first(where: { selectedNodeIDs.contains($0.id) && $0.referencedAssetID != nil }),
              let assetID = node.referencedAssetID,
              let asset = assetsByID[assetID] else {
            return false
        }
        callbacks.onOpenQuickLook(asset)
        return true
    }
}
