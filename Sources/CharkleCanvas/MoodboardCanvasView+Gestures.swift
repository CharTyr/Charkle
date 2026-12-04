import AppKit
import CharkleCore
import SwiftUI
import UniformTypeIdentifiers

extension MoodboardCanvasView {
    // MARK: - Freeform Interactive Gestures (Click-to-Deselect, Pan, Marquee, Pen, Eraser, Node Drag, Resize, Ports)

    var canvasBackgroundGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let distance = hypot(value.translation.width, value.translation.height)
                switch activeTool {
                case .pan:
                    guard distance >= 2 else { return }
                    hoverState.markPanningActivity()
                    if panStartCenter == nil { panStartCenter = camera.center }
                    if let start = panStartCenter {
                        camera.setCenter(CGPoint(
                            x: start.x - value.translation.width / camera.zoom,
                            y: start.y - value.translation.height / camera.zoom
                        ))
                    }
                case .select:
                    if NSEvent.modifierFlags.contains(.option) || isSpaceKeyPanning {
                        guard distance >= 2 else { return }
                        hoverState.markPanningActivity()
                        if panStartCenter == nil { panStartCenter = camera.center }
                        if let start = panStartCenter {
                            camera.setCenter(CGPoint(
                                x: start.x - value.translation.width / camera.zoom,
                                y: start.y - value.translation.height / camera.zoom
                            ))
                        }
                    } else {
                        guard distance >= 4 else { return }
                        if interaction.freeformMarqueeStart == nil {
                            interaction.freeformMarqueeStart = value.startLocation
                            let mods = NSEvent.modifierFlags
                            interaction.freeformMarqueeBaseSelection = (mods.contains(.shift) || mods.contains(.command))
                                ? selectedNodeIDs
                                : []
                            interaction.marqueeCandidateIDs = interaction.freeformMarqueeBaseSelection
                        }
                        interaction.freeformMarqueeCurrent = value.location
                        if let s = interaction.freeformMarqueeStart {
                            let w1 = screenToWorld(s)
                            let w2 = screenToWorld(value.location)
                            let worldBox = BoardRect(
                                x: min(w1.x, w2.x),
                                y: min(w1.y, w2.y),
                                width: abs(w2.x - w1.x),
                                height: abs(w2.y - w1.y)
                            )
                            var nextCandidates = interaction.freeformMarqueeBaseSelection
                            for node in document.nodes {
                                // Hollow section rule: dragging a marquee INSIDE a group frame only selects
                                // the group frame itself when the marquee fully encloses the group's bounding box.
                                if case .groupFrame = node.kind {
                                    let groupBox = BoardGeometry.rotatedBoundingBox(of: node)
                                    let fullyContained = groupBox.minX >= worldBox.minX
                                        && groupBox.minY >= worldBox.minY
                                        && groupBox.maxX <= worldBox.maxX
                                        && groupBox.maxY <= worldBox.maxY
                                    if fullyContained {
                                        nextCandidates.insert(node.id)
                                    }
                                } else if Self.nodeIntersectsWorldBox(node, worldBox: worldBox) {
                                    nextCandidates.insert(node.id)
                                }
                            }
                            // Only write isolated marquee preview during 120Hz drag; commit once on mouse-up!
                            if nextCandidates != interaction.marqueeCandidateIDs {
                                interaction.marqueeCandidateIDs = nextCandidates
                            }
                        }
                    }
                case .pen:
                    guard distance >= 2 else { return }
                    let worldPt = screenToWorld(value.location)
                    if let last = interaction.activeInkPoints.last {
                        if hypot(worldPt.x - last.x, worldPt.y - last.y) >= 2.0 / camera.zoom {
                            interaction.activeInkPoints.append(InkStrokePoint(x: worldPt.x, y: worldPt.y, pressure: 0.6))
                        }
                    } else {
                        interaction.activeInkPoints = [InkStrokePoint(x: worldPt.x, y: worldPt.y, pressure: 0.6)]
                    }
                case .eraser:
                    markEraseNear(worldPoint: screenToWorld(value.location))
                case .connector:
                    break
                }
            }
            .onEnded { value in
                let distance = hypot(value.translation.width, value.translation.height)
                if panStartCenter != nil {
                    panStartCenter = nil
                    persistCameraViewport()
                }
                let hadMarquee = interaction.freeformMarqueeStart != nil
                let finalMarqueeSelection = interaction.marqueeCandidateIDs
                interaction.freeformMarqueeStart = nil
                interaction.freeformMarqueeCurrent = nil
                interaction.freeformMarqueeBaseSelection = []
                interaction.marqueeCandidateIDs = []

                if hadMarquee {
                    selectedNodeIDs = finalMarqueeSelection
                    if !finalMarqueeSelection.isEmpty {
                        selectedConnectorID = nil
                    }
                    return
                }

                if activeTool == .pen && interaction.activeInkPoints.count >= 2 {
                    var nextDoc = document
                    let stroke = InkStroke(
                        points: interaction.activeInkPoints,
                        colorHex: inkColorHex,
                        lineWidth: inkWidth,
                        opacity: 0.92,
                        zIndex: 1000 + nextDoc.inkStrokes.count
                    )
                    nextDoc.inkStrokes.append(stroke)
                    interaction.activeInkPoints = []
                    commitBoard(nextDoc, actionName: "手绘批注")
                } else if activeTool == .eraser {
                    commitPendingErasures()
                } else {
                    interaction.activeInkPoints = []
                    // Clean click on background: first hit-test connectors (including unlabeled ones), else deselect
                    if distance < 4 {
                        let clickWorld = screenToWorld(value.location)
                        if (activeTool == .select || activeTool == .connector),
                           let hitConnector = hitTestConnector(at: clickWorld) {
                            selectedNodeIDs.removeAll()
                            selectedConnectorID = hitConnector.id
                            connectorLabelDraftInline = hitConnector.label ?? ""
                        } else {
                            clearCanvasSelection()
                        }
                    }
                }
            }
    }

    internal nonisolated static func nodeIntersectsWorldBox(_ node: BoardNode, worldBox: BoardRect) -> Bool {
        let rot = node.rotationDegrees
        guard rot.isFinite, abs(rot) > 0.1 else {
            return node.frame.intersects(worldBox)
        }
        let rect = node.frame.cgRect
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY)
        ].map { ConnectorGeometry.rotatedPoint($0, around: center, degrees: rot) }
        guard let minX = corners.map(\.x).min(),
              let maxX = corners.map(\.x).max(),
              let minY = corners.map(\.y).min(),
              let maxY = corners.map(\.y).max() else {
            return node.frame.intersects(worldBox)
        }
        let rotatedAABB = BoardRect(x: Double(minX), y: Double(minY), width: Double(maxX - minX), height: Double(maxY - minY))
        return rotatedAABB.intersects(worldBox)
    }

    internal nonisolated static func resolveBestSnapDelta(
        movingRect: BoardRect,
        rawDX: Double,
        rawDY: Double,
        otherRects: [BoardRect],
        threshold: Double
    ) -> (dx: Double, dy: Double, guidesX: [CGFloat], guidesY: [CGFloat]) {
        guard threshold > 0, !otherRects.isEmpty else {
            return (rawDX, rawDY, [], [])
        }
        let mMinX = movingRect.minX
        let mMidX = movingRect.midX
        let mMaxX = movingRect.maxX
        let mMinY = movingRect.minY
        let mMidY = movingRect.midY
        let mMaxY = movingRect.maxY

        let candMinX = mMinX + rawDX
        let candMidX = mMidX + rawDX
        let candMaxX = mMaxX + rawDX
        let candMinY = mMinY + rawDY
        let candMidY = mMidY + rawDY
        let candMaxY = mMaxY + rawDY

        var bestDX = rawDX
        var bestXDist = threshold
        var bestGuideX: CGFloat?

        var bestDY = rawDY
        var bestYDist = threshold
        var bestGuideY: CGFloat?

        @inline(__always)
        func testX(_ cand: Double, _ target: Double, _ origin: Double) {
            let d = abs(cand - target)
            if d < bestXDist {
                bestXDist = d
                bestDX = target - origin
                bestGuideX = CGFloat(target)
            }
        }

        @inline(__always)
        func testY(_ cand: Double, _ target: Double, _ origin: Double) {
            let d = abs(cand - target)
            if d < bestYDist {
                bestYDist = d
                bestDY = target - origin
                bestGuideY = CGFloat(target)
            }
        }

        for other in otherRects {
            testX(candMinX, other.minX, mMinX)
            testX(candMidX, other.midX, mMidX)
            testX(candMaxX, other.maxX, mMaxX)
            testX(candMinX, other.maxX, mMinX)
            testX(candMaxX, other.minX, mMaxX)

            testY(candMinY, other.minY, mMinY)
            testY(candMidY, other.midY, mMidY)
            testY(candMaxY, other.maxY, mMaxY)
            testY(candMinY, other.maxY, mMinY)
            testY(candMaxY, other.minY, mMaxY)
        }

        return (
            bestDX,
            bestDY,
            bestGuideX.map { [$0] } ?? [],
            bestGuideY.map { [$0] } ?? []
        )
    }

    func nodeDragGesture(for node: BoardNode) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("charkle-freeform-stage"))
            .onChanged { value in
                guard activeTool == .select, !isSpaceKeyPanning, !node.isLocked,
                      interaction.resizingNodeID == nil, interaction.rotatingNodeID == nil else { return }
                if interaction.activeNodeDragID == nil {
                    interaction.activeNodeDragID = node.id
                    interaction.isOptionDuplicating = NSEvent.modifierFlags.contains(.option)
                    if !selectedNodeIDs.contains(node.id) {
                        selectedNodeIDs = [node.id]
                    }
                    // Capture enclosed unlocked children of ALL selected/dragged groupFrames (rotation-aware)
                    let movingGroups = document.nodes.filter { candidate in
                        guard !candidate.isLocked,
                              (candidate.id == node.id || selectedNodeIDs.contains(candidate.id)) else { return false }
                        if case .groupFrame = candidate.kind { return true }
                        return false
                    }
                    if !movingGroups.isEmpty {
                        var enclosed = Set<UUID>()
                        for group in movingGroups {
                            enclosed.formUnion(BoardGeometry.groupMembers(for: group, in: document.nodes, includeLocked: false))
                        }
                        interaction.activeGroupChildIDs = enclosed
                    } else {
                        interaction.activeGroupChildIDs = []
                    }
                    // Pre-build snap target rects ONCE per drag gesture instead of on every 120Hz tick.
                    let activeChildIDs = interaction.activeGroupChildIDs
                    var snapTargets: [BoardRect] = []
                    snapTargets.reserveCapacity(document.nodes.count)
                    for other in document.nodes {
                        if other.id == node.id
                            || selectedNodeIDs.contains(other.id)
                            || activeChildIDs.contains(other.id) {
                            continue
                        }
                        snapTargets.append(other.frame)
                    }
                    interaction.cachedDragSnapOtherRects = snapTargets
                }
                var dx = value.translation.width / camera.zoom
                var dy = value.translation.height / camera.zoom

                // Smart alignment snap guides (6pt screen threshold, nearest-match across min/mid/max edges; hold ⌘ to bypass)
                if !NSEvent.modifierFlags.contains(.command) {
                    let snapThreshold = 6.0 / Double(camera.zoom)
                    let snapped = Self.resolveBestSnapDelta(
                        movingRect: node.frame,
                        rawDX: Double(dx),
                        rawDY: Double(dy),
                        otherRects: interaction.cachedDragSnapOtherRects,
                        threshold: snapThreshold
                    )
                    dx = CGFloat(snapped.dx)
                    dy = CGFloat(snapped.dy)
                    if interaction.snapGuidesX != snapped.guidesX {
                        interaction.snapGuidesX = snapped.guidesX
                    }
                    if interaction.snapGuidesY != snapped.guidesY {
                        interaction.snapGuidesY = snapped.guidesY
                    }
                } else {
                    if !interaction.snapGuidesX.isEmpty { interaction.snapGuidesX = [] }
                    if !interaction.snapGuidesY.isEmpty { interaction.snapGuidesY = [] }
                }
                interaction.activeNodeDragDelta = CGSize(width: dx, height: dy)
            }
            .onEnded { _ in
                let finalDelta = interaction.activeNodeDragDelta
                let wasOptionDuplicate = interaction.isOptionDuplicating
                let movingSet = selectedNodeIDs.union(interaction.activeGroupChildIDs).union([node.id])
                defer {
                    interaction.activeNodeDragID = nil
                    interaction.activeNodeDragDelta = .zero
                    interaction.activeGroupChildIDs = []
                    interaction.isOptionDuplicating = false
                    interaction.cachedDragSnapOtherRects = []
                    interaction.snapGuidesX = []
                    interaction.snapGuidesY = []
                }
                guard !node.isLocked,
                      abs(finalDelta.width) > 0.5 || abs(finalDelta.height) > 0.5 else { return }

                if wasOptionDuplicate {
                    let offset = BoardPoint(x: Double(finalDelta.width), y: Double(finalDelta.height))
                    // Only duplicate unlocked members so Option-drag never silently unlocks & clones locked nodes
                    let unlockedTargets = Set(document.nodes.compactMap { candidate -> UUID? in
                        guard !candidate.isLocked, (selectedNodeIDs.contains(candidate.id) || candidate.id == node.id) else {
                            return nil
                        }
                        return candidate.id
                    })
                    let (nextDoc, createdIDs) = BoardCommands.duplicate(document, ids: unlockedTargets, offset: offset)
                    if !createdIDs.isEmpty {
                        selectedNodeIDs = createdIDs
                        selectedConnectorID = nil
                        commitBoard(nextDoc, actionName: "拖出副本")
                        if nextDoc.referencedAssetIDs != document.referencedAssetIDs {
                            callbacks.onBoardContentChanged()
                        }
                    }
                    return
                }

                var nextDoc = document
                for idx in nextDoc.nodes.indices where movingSet.contains(nextDoc.nodes[idx].id) && !nextDoc.nodes[idx].isLocked {
                    nextDoc.nodes[idx].frame.x += Double(finalDelta.width)
                    nextDoc.nodes[idx].frame.y += Double(finalDelta.height)
                    nextDoc.nodes[idx].updatedAt = Date()
                }
                commitBoard(nextDoc, actionName: "移动元素")
            }
    }

    func resizeHandlesOverlay(
        node: BoardNode,
        width: CGFloat,
        height: CGFloat,
        currentRotation: Double
    ) -> some View {
        let minSize: (width: Double, height: Double) = switch node.kind {
        case .note: (140, 96)
        case .groupFrame: (180, 120)
        case .paletteStrip: (160, 48)
        case .assetRef: (84, 60)
        }
        let isResizingThis = interaction.resizingNodeID == node.id
        let isGroupFrame: Bool = if case .groupFrame = node.kind { true } else { false }

        return ZStack {
            // Dedicated Left & Right Side Edge Resize Bars (<|>) for Smart Auto-Layout Group Frames
            if isGroupFrame {
                ForEach([-1, 1], id: \.self) { side in
                    let isActiveEdge = isResizingThis && interaction.resizingSideEdge == side
                    ZStack {
                        Capsule(style: .continuous)
                            .fill(isActiveEdge ? Color.accentColor : Color.white)
                            .frame(width: 5, height: 34)
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
                            )
                            .shadow(color: .black.opacity(0.28), radius: 4, y: 1)
                    }
                    .frame(width: 24, height: 52)
                    .contentShape(Rectangle())
                    .offset(x: CGFloat(side) * width * 0.5, y: 0)
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named("charkle-freeform-stage"))
                            .onChanged { value in
                                if interaction.resizingNodeID == nil {
                                    interaction.resizingNodeID = node.id
                                    interaction.resizingSideEdge = side
                                    interaction.resizeStartFrame = node.frame
                                    interaction.cachedGroupReflowPlan = nil
                                    interaction.liveGroupReflowChildIDs = Set(enclosedChildIDs(in: node))
                                }
                                guard let start = interaction.resizeStartFrame else { return }
                                let stageDX = Double(value.translation.width / camera.zoom)
                                let stageDY = Double(value.translation.height / camera.zoom)
                                // Project world drag onto the group frame's local rotated X axis
                                let rad = node.rotationDegrees * .pi / 180.0
                                let cosR = cos(rad)
                                let sinR = sin(rad)
                                let localDX = stageDX * cosR + stageDY * sinR

                                let newW = max(minSize.width, start.width + Double(side) * localDX)
                                let deltaW = newW - start.width
                                let localCenterShiftX = Double(side) * deltaW * 0.5
                                let newCenterX = start.midX + localCenterShiftX * cosR
                                let newCenterY = start.midY + localCenterShiftX * sinR
                                let updatedRect = BoardRect(
                                    x: newCenterX - newW * 0.5,
                                    y: newCenterY - start.height * 0.5,
                                    width: newW,
                                    height: start.height
                                )
                                interaction.liveResizeFrame = updatedRect
                                if abs(node.rotationDegrees) < 0.1 {
                                    updateLiveGroupReflow(for: updatedRect)
                                }
                            }
                            .onEnded { _ in
                                commitResizeWithGroupReflow(for: node.id)
                            }
                    )
                    .charkleTooltip("缩放并重排", group: "moodboard-handles", edge: .top)
                }
            }

            ForEach(MoodboardResizeCorner.allCases, id: \.self) { corner in
                let isActiveCorner = isResizingThis && interaction.resizingSideEdge == 0 && interaction.resizingCorner == corner
                ZStack {
                    Circle()
                        .fill(isActiveCorner ? Color.accentColor : Color.white)
                        .frame(width: isActiveCorner ? 12 : 10, height: isActiveCorner ? 12 : 10)
                        .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2))
                        .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
                }
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
                .overlay(alignment: .bottom) {
                    if isActiveCorner, let live = interaction.liveResizeFrame {
                        Text("\(Int(live.width.rounded())) × \(Int(live.height.rounded()))")
                            .font(CanvasSurface.text(.caption, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.76), in: Capsule(style: .continuous))
                            .rotationEffect(.degrees(-currentRotation))
                            .offset(y: 26)
                            .allowsHitTesting(false)
                    }
                }
                .offset(
                    x: CGFloat(corner.signX) * width * 0.5,
                    y: CGFloat(corner.signY) * height * 0.5
                )
                .highPriorityGesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .named("charkle-freeform-stage"))
                        .onChanged { value in
                            if interaction.resizingNodeID == nil {
                                interaction.resizingNodeID = node.id
                                interaction.resizingSideEdge = 0
                                interaction.resizingCorner = corner
                                interaction.resizeStartFrame = node.frame
                                interaction.cachedGroupReflowPlan = nil
                                if case .groupFrame = node.kind {
                                    interaction.liveGroupReflowChildIDs = Set(enclosedChildIDs(in: node))
                                } else {
                                    interaction.liveGroupReflowChildIDs = []
                                }
                            }
                            guard let start = interaction.resizeStartFrame else { return }
                            let stageDX = Double(value.translation.width / camera.zoom)
                            let stageDY = Double(value.translation.height / camera.zoom)

                            // Project world translation onto node's local rotated axes
                            let rad = node.rotationDegrees * .pi / 180.0
                            let cosR = cos(rad)
                            let sinR = sin(rad)
                            let localDX = stageDX * cosR + stageDY * sinR
                            let localDY = -stageDX * sinR + stageDY * cosR

                            let rawW = max(minSize.width, start.width + corner.signX * localDX)
                            let rawH = max(minSize.height, start.height + corner.signY * localDY)

                            let preserveAspect: Bool = switch node.kind {
                            case .assetRef: !NSEvent.modifierFlags.contains(.shift)
                            case .note, .groupFrame, .paletteStrip: NSEvent.modifierFlags.contains(.shift)
                            }

                            var newW = rawW
                            var newH = rawH
                            if preserveAspect {
                                let aspect = start.width / max(1, start.height)
                                let scaleW = rawW / max(1, start.width)
                                let scaleH = rawH / max(1, start.height)
                                let chosenScale = abs(scaleW - 1) >= abs(scaleH - 1) ? scaleW : scaleH
                                newW = max(minSize.width, start.width * chosenScale)
                                newH = max(minSize.height, newW / aspect)
                                if newH < minSize.height {
                                    newH = minSize.height
                                    newW = max(minSize.width, newH * aspect)
                                }
                            }

                            // Keep the opposite corner pinned in world space (works for both 0° and rotated nodes)
                            let deltaW = newW - start.width
                            let deltaH = newH - start.height
                            let localCenterShiftX = corner.signX * deltaW * 0.5
                            let localCenterShiftY = corner.signY * deltaH * 0.5
                            let worldCenterShiftX = localCenterShiftX * cosR - localCenterShiftY * sinR
                            let worldCenterShiftY = localCenterShiftX * sinR + localCenterShiftY * cosR

                            let newCenterX = start.midX + worldCenterShiftX
                            let newCenterY = start.midY + worldCenterShiftY
                            let updatedRect = BoardRect(
                                x: newCenterX - newW * 0.5,
                                y: newCenterY - newH * 0.5,
                                width: newW,
                                height: newH
                            )
                            interaction.liveResizeFrame = updatedRect
                            if case .groupFrame = node.kind, abs(node.rotationDegrees) < 0.1 {
                                updateLiveGroupReflow(for: updatedRect)
                            }
                        }
                        .onEnded { _ in
                            commitResizeWithGroupReflow(for: node.id)
                        }
                )
                .charkleTooltip("调整尺寸", group: "moodboard-handles", edge: .top)
            }
        }
    }

    func findConnectorTargetNode(at worldPoint: CGPoint, excluding sourceNodeID: UUID, sortedNodes: [BoardNode]) -> BoardNode? {
        let reversed = sortedNodes.reversed()
        return reversed.first(where: { other in
            guard other.id != sourceNodeID else { return false }
            if case .groupFrame = other.kind { return false }
            return ConnectorGeometry.containsPoint(worldPoint, in: other.frame.cgRect, rotationDegrees: other.rotationDegrees)
        }) ?? reversed.first(where: { other in
            other.id != sourceNodeID
                && ConnectorGeometry.containsPoint(worldPoint, in: other.frame.cgRect, rotationDegrees: other.rotationDegrees)
        })
    }

    func connectorPortsOverlay(
        node: BoardNode,
        worldRect: BoardRect,
        width: CGFloat,
        height: CGFloat,
        currentRotation: Double,
        sortedNodes: [BoardNode]
    ) -> some View {
        let rectCG = worldRect.cgRect
        let anchors: [(ConnectorAnchor, CGSize, CGPoint)] = [
            (.top, CGSize(width: 0, height: -height * 0.5), ConnectorGeometry.anchorPoint(for: rectCG, anchor: .top, towards: rectCG, rotationDegrees: currentRotation)),
            (.bottom, CGSize(width: 0, height: height * 0.5), ConnectorGeometry.anchorPoint(for: rectCG, anchor: .bottom, towards: rectCG, rotationDegrees: currentRotation)),
            (.leading, CGSize(width: -width * 0.5, height: 0), ConnectorGeometry.anchorPoint(for: rectCG, anchor: .leading, towards: rectCG, rotationDegrees: currentRotation)),
            (.trailing, CGSize(width: width * 0.5, height: 0), ConnectorGeometry.anchorPoint(for: rectCG, anchor: .trailing, towards: rectCG, rotationDegrees: currentRotation))
        ]
        return ZStack {
            ForEach(anchors, id: \.0) { anchor, offset, startWorld in
                ZStack {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
                }
                .frame(width: 18, height: 18)
                .contentShape(Circle())
                .offset(offset)
                .onHover { hovering in
                    guard !isAnyLocalModalPresented else {
                        hoverState.clearAll()
                        return
                    }
                    hoverState.setPortHovered(node.id, hovering: hovering)
                }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("charkle-freeform-stage"))
                        .onChanged { value in
                            if interaction.pendingConnectorSource == nil {
                                interaction.pendingConnectorSource = (node.id, anchor, startWorld)
                            }
                            let cursorWorld = screenToWorld(value.location)
                            interaction.pendingConnectorCursorWorld = cursorWorld
                            let hoverTargetID = findConnectorTargetNode(
                                at: cursorWorld,
                                excluding: node.id,
                                sortedNodes: sortedNodes
                            )?.id
                            if interaction.pendingConnectorHoverTargetID != hoverTargetID {
                                interaction.pendingConnectorHoverTargetID = hoverTargetID
                            }
                        }
                        .onEnded { _ in
                            defer {
                                interaction.pendingConnectorSource = nil
                                interaction.pendingConnectorHoverTargetID = nil
                            }
                            guard let pending = interaction.pendingConnectorSource else { return }
                            let dropCG = interaction.pendingConnectorCursorWorld
                            if let targetNode = findConnectorTargetNode(
                                at: dropCG,
                                excluding: pending.nodeID,
                                sortedNodes: sortedNodes
                            ) {
                                var nextDoc = liveDocRef.document ?? document
                                let conn = BoardConnector(
                                    fromNodeID: pending.nodeID,
                                    fromAnchor: pending.anchor,
                                    toNodeID: targetNode.id,
                                    toAnchor: .auto,
                                    style: connectorStyle,
                                    dashed: connectorDashed
                                )
                                nextDoc.connectors.append(conn)
                                selectedConnectorID = conn.id
                                selectedNodeIDs.removeAll()
                                connectorLabelDraftInline = ""
                                commitBoard(nextDoc, actionName: "添加连线")
                            }
                        }
                )
            }
        }
    }

    func hitTestConnector(at worldPoint: CGPoint) -> BoardConnector? {
        let hitThreshold = max(10.0, 12.0 / camera.zoom)
        let nodesByID = Dictionary(uniqueKeysWithValues: document.nodes.map { ($0.id, $0) })
        var best: (connector: BoardConnector, distance: CGFloat)?
        for conn in document.connectors {
            guard let fromNode = nodesByID[conn.fromNodeID],
                  let toNode = nodesByID[conn.toNodeID] else { continue }
            let (s, e, c1, c2) = ConnectorGeometry.resolvePathPoints(
                fromRect: fromNode.frame.cgRect,
                fromAnchor: conn.fromAnchor,
                fromNormalizedPoint: conn.fromNormalizedPoint,
                fromRotationDegrees: fromNode.rotationDegrees,
                fromFlipHorizontal: fromNode.flipHorizontal,
                fromFlipVertical: fromNode.flipVertical,
                toRect: toNode.frame.cgRect,
                toAnchor: conn.toAnchor,
                toNormalizedPoint: conn.toNormalizedPoint,
                toRotationDegrees: toNode.rotationDegrees,
                toFlipHorizontal: toNode.flipHorizontal,
                toFlipVertical: toNode.flipVertical,
                style: conn.style
            )
            let dist = ConnectorGeometry.distanceToConnector(point: worldPoint, start: s, end: e, c1: c1, c2: c2, style: conn.style)
            if dist <= hitThreshold {
                if best == nil || dist < best!.distance {
                    best = (conn, dist)
                }
            }
        }
        return best?.connector
    }

    func markEraseNear(worldPoint: CGPoint) {
        let hitRadius = CGFloat(18.0 / Double(camera.zoom))
        for stroke in document.inkStrokes where !interaction.pendingErasedStrokeIDs.contains(stroke.id) {
            let count = stroke.points.count
            guard count > 0 else { continue }
            var hit = false
            if count == 1 {
                let p0 = stroke.points[0]
                hit = hypot(CGFloat(p0.x) - worldPoint.x, CGFloat(p0.y) - worldPoint.y) <= hitRadius
            } else {
                for i in 0..<(count - 1) {
                    let a = stroke.points[i]
                    let b = stroke.points[i + 1]
                    if ConnectorGeometry.distanceFromPoint(
                        worldPoint,
                        toSegment: CGPoint(x: a.x, y: a.y),
                        CGPoint(x: b.x, y: b.y)
                    ) <= hitRadius {
                        hit = true
                        break
                    }
                }
            }
            if hit {
                interaction.pendingErasedStrokeIDs.insert(stroke.id)
            }
        }

        guard !document.connectors.isEmpty else { return }
        let nodesByID = Dictionary(uniqueKeysWithValues: document.nodes.map { ($0.id, $0) })
        for conn in document.connectors where !interaction.pendingErasedConnectorIDs.contains(conn.id) {
            guard let fromNode = nodesByID[conn.fromNodeID],
                  let toNode = nodesByID[conn.toNodeID] else { continue }
            let (s, e, c1, c2) = ConnectorGeometry.resolvePathPoints(
                fromRect: fromNode.frame.cgRect,
                fromAnchor: conn.fromAnchor,
                fromNormalizedPoint: conn.fromNormalizedPoint,
                fromRotationDegrees: fromNode.rotationDegrees,
                fromFlipHorizontal: fromNode.flipHorizontal,
                fromFlipVertical: fromNode.flipVertical,
                toRect: toNode.frame.cgRect,
                toAnchor: conn.toAnchor,
                toNormalizedPoint: conn.toNormalizedPoint,
                toRotationDegrees: toNode.rotationDegrees,
                toFlipHorizontal: toNode.flipHorizontal,
                toFlipVertical: toNode.flipVertical,
                style: conn.style
            )
            if ConnectorGeometry.distanceToConnector(point: worldPoint, start: s, end: e, c1: c1, c2: c2, style: conn.style) <= hitRadius {
                interaction.pendingErasedConnectorIDs.insert(conn.id)
            }
        }
    }

    func commitPendingErasures() {
        let erasedStrokes = interaction.pendingErasedStrokeIDs
        let erasedConnectors = interaction.pendingErasedConnectorIDs
        interaction.pendingErasedStrokeIDs = []
        interaction.pendingErasedConnectorIDs = []
        guard !erasedStrokes.isEmpty || !erasedConnectors.isEmpty else { return }
        var nextDoc = document
        nextDoc.inkStrokes.removeAll { erasedStrokes.contains($0.id) }
        nextDoc.connectors.removeAll { erasedConnectors.contains($0.id) }
        if let selConn = selectedConnectorID, erasedConnectors.contains(selConn) {
            selectedConnectorID = nil
        }
        commitBoard(nextDoc, actionName: "擦除标注")
    }

    func computeGroupChildCounts(nodes: [BoardNode]) -> [UUID: Int] {
        struct GroupBounds {
            let id: UUID
            let rect: CGRect
            let rotation: Double
            let aabb: CGRect
        }
        var groups: [GroupBounds] = []
        for node in nodes {
            if case .groupFrame = node.kind {
                let rect = node.frame.cgRect
                let rot = node.rotationDegrees
                let aabb: CGRect
                if abs(rot.truncatingRemainder(dividingBy: 360.0)) < 0.01 {
                    aabb = rect
                } else {
                    let rad = rot * .pi / 180.0
                    let c = abs(cos(rad))
                    let s = abs(sin(rad))
                    let halfW = (rect.width * c + rect.height * s) * 0.5
                    let halfH = (rect.width * s + rect.height * c) * 0.5
                    aabb = CGRect(x: rect.midX - halfW, y: rect.midY - halfH, width: halfW * 2, height: halfH * 2)
                }
                groups.append(GroupBounds(id: node.id, rect: rect, rotation: rot, aabb: aabb))
            }
        }
        guard !groups.isEmpty else { return [:] }
        var counts: [UUID: Int] = [:]
        counts.reserveCapacity(groups.count)
        for other in nodes where !other.isLocked {
            if case .groupFrame = other.kind { continue }
            let center = CGPoint(x: other.frame.midX, y: other.frame.midY)
            for group in groups {
                guard group.aabb.contains(center) else { continue }
                if abs(group.rotation.truncatingRemainder(dividingBy: 360.0)) < 0.01
                    || ConnectorGeometry.containsPoint(center, in: group.rect, rotationDegrees: group.rotation) {
                    counts[group.id, default: 0] += 1
                }
            }
        }
        return counts
    }
}
