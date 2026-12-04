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
        if interaction.pendingConnectorSource != nil {
            interaction.pendingConnectorSource = nil
            interaction.pendingConnectorHoverTargetID = nil
            return true
        }
        if interaction.freeformMarqueeStart != nil {
            interaction.freeformMarqueeStart = nil
            interaction.freeformMarqueeCurrent = nil
            interaction.freeformMarqueeBaseSelection = []
            return true
        }
        if editingConnectorLabelID != nil {
            editingConnectorLabelID = nil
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
            callbacks.onCopyAssets(assetIDs)
            // Attach full-fidelity BoardFragment onto the pasteboard alongside asset clipboard data
            // after async `onCopyAssets` finishes writing so pasting inside Moodboard restores all nodes & transforms.
            if let encoded {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(80))
                    let pb = NSPasteboard.general
                    pb.addTypes([Self.boardFragmentPasteboardType], owner: nil)
                    pb.setData(encoded, forType: Self.boardFragmentPasteboardType)
                }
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
                callbacks.onCommitDocument(nextDoc)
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
                callbacks.onCommitDocument(nextDoc)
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
                callbacks.onCommitDocument(nextDoc)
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
                                callbacks.onCommitDocument(nextDoc)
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

    /// Floating Liquid Glass Transform Pill (Rotate ±90°, Reset Angle, Flip Horizontal / Vertical)
    /// shown cleanly above the bottom tool dock whenever ≥1 unlocked node is selected.
    var selectedTransformBar: some View {
        let targets = selectedUnlockedNodes
        let single = targets.count == 1 ? targets.first : nil
        let anyFlippedH = targets.contains(where: \.flipHorizontal)
        let anyFlippedV = targets.contains(where: \.flipVertical)

        return HStack(spacing: 4) {
            if targets.count > 1 {
                Text("已选 \(targets.count) 项")
                    .font(CanvasSurface.text(.caption, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                Divider().frame(height: 16)
            }

            transformPillButton(icon: "rotate.left", label: "逆时针旋转 90°") {
                rotateSelectedNodes(by: -90)
            }
            transformPillButton(icon: "rotate.right", label: "顺时针旋转 90°") {
                rotateSelectedNodes(by: 90)
            }

            if let single, abs(single.rotationDegrees) > 0.1 {
                Button {
                    resetRotation(for: Set(targets.map(\.id)))
                } label: {
                    HStack(spacing: 3) {
                        Text("\(Int(single.rotationDegrees.rounded()))°")
                            .font(CanvasSurface.text(.caption, weight: .semibold))
                            .monospacedDigit()
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: CanvasSurface.Radius.chip, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重置角度")
                .charkleTooltip("重置角度", group: "moodboard-transform", edge: .top)
            } else if targets.count > 1 && targets.contains(where: { abs($0.rotationDegrees) > 0.1 }) {
                Button {
                    resetRotation(for: Set(targets.map(\.id)))
                } label: {
                    HStack(spacing: 3) {
                        Text("归零")
                            .font(CanvasSurface.text(.caption, weight: .semibold))
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: CanvasSurface.Radius.chip, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("全部角度归零")
                .charkleTooltip("全部角度归零", group: "moodboard-transform", edge: .top)
            }

            Divider().frame(height: 16).padding(.horizontal, 2)

            transformPillButton(
                icon: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                label: "水平翻转",
                isActive: anyFlippedH
            ) {
                flipSelectedNodes(horizontal: true)
            }

            transformPillButton(
                icon: "arrow.up.and.down.righttriangle.up.righttriangle.down",
                label: "垂直翻转",
                isActive: anyFlippedV
            ) {
                flipSelectedNodes(horizontal: false)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .canvasLiquidGlass(in: Capsule(style: .continuous))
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
            callbacks.onCutAssets(assetIDs)
            if let encoded {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(80))
                    let pb = NSPasteboard.general
                    pb.addTypes([Self.boardFragmentPasteboardType], owner: nil)
                    pb.setData(encoded, forType: Self.boardFragmentPasteboardType)
                }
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
        selectedNodeIDs.removeAll()
        selectedConnectorID = nil
        editingConnectorLabelID = nil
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
