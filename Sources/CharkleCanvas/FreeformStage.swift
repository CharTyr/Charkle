import AppKit
import CharkleCore
import SwiftUI

// MARK: - Isolated 120fps Freeform Camera, Interaction, Hover State & GPU-Accelerated Leaf Views

/// Non-observable reference box keeping the latest `MoodboardDocument` available to debounced child
/// callbacks (e.g. Sticky Note / Group Frame text flushes) so delayed commits never mutate a stale
/// document snapshot or overwrite a newly switched board.
internal final class LiveMoodboardDocumentRef {
    var document: MoodboardDocument?

    func update(_ doc: MoodboardDocument) {
        document = doc
    }
}

internal enum MoodboardResizeCorner: CaseIterable {
    case topLeading
    case topTrailing
    case bottomLeading
    case bottomTrailing

    var signX: Double {
        switch self {
        case .topLeading, .bottomLeading: -1
        case .topTrailing, .bottomTrailing: 1
        }
    }

    var signY: Double {
        switch self {
        case .topLeading, .topTrailing: -1
        case .bottomLeading, .bottomTrailing: 1
        }
    }
}

/// Hysteresis-bucketed semantic zoom Level-of-Detail tier so world-space node trees
/// never observe continuous `camera.zoom` ticks during 120Hz pinch gestures.
public enum FreeformZoomLOD: Equatable, Sendable {
    case far
    case normal
    case near
}

/// Decoupled `@Observable` live-gesture state so 60-120Hz dragging, resizing, rotating,
/// ink drawing, connector dragging, and marquee selection ONLY invalidate the exact layer
/// that consumes those properties (never `MoodboardCanvasView.body` or toolbars).
@Observable
internal final class FreeformInteractionState {
    var activeNodeDragID: UUID?
    var activeNodeDragDelta: CGSize = .zero
    var activeGroupChildIDs: Set<UUID> = []
    var isOptionDuplicating: Bool = false
    @ObservationIgnored var cachedDragSnapOtherRects: [BoardRect] = []
    var snapGuidesX: [CGFloat] = []
    var snapGuidesY: [CGFloat] = []

    var resizingNodeID: UUID?
    var resizingCorner: MoodboardResizeCorner?
    var resizeStartFrame: BoardRect?
    var liveResizeFrame: BoardRect?
    var liveGroupReflowChildIDs: Set<UUID> = []
    @ObservationIgnored var cachedGroupReflowPlan: EditorialLayoutSolver.GroupReflowPlan?
    var liveGroupReflowFrames: [UUID: BoardRect] = [:]
    var resizingSideEdge: Int = 0 // -1 leading, +1 trailing, 0 corner

    // Multi-select proportional similarity scaling
    var isGroupScaling: Bool = false
    var groupScaleCorner: MoodboardResizeCorner?
    var groupScaleStartBounds: BoardRect?
    var groupScaleAnchor: BoardPoint = .zero
    var groupScaleFactor: Double = 1.0
    var groupScaleMemberIDs: Set<UUID> = []

    var rotatingNodeID: UUID?
    var rotationStartDegrees: Double = 0
    var rotationDragStartAngle: Double = 0
    var liveRotationDegrees: Double?

    var pendingConnectorSource: (nodeID: UUID, anchor: ConnectorAnchor, startWorld: CGPoint)?
    var pendingConnectorCursorWorld: CGPoint = .zero
    var pendingConnectorHoverTargetID: UUID?

    var activeInkPoints: [InkStrokePoint] = []
    var pendingErasedStrokeIDs: Set<UUID> = []
    var pendingErasedConnectorIDs: Set<UUID> = []

    var freeformMarqueeStart: CGPoint?
    var freeformMarqueeCurrent: CGPoint?
    var freeformMarqueeBaseSelection: Set<UUID> = []
    /// Isolated marquee preview candidates — committed to `selectedNodeIDs` once on mouse-up
    /// so 120Hz marquee drags NEVER re-sort `sortedNodes` or animate the bottom dock.
    var marqueeCandidateIDs: Set<UUID> = []

    var isActivelyInteracting: Bool {
        activeNodeDragID != nil
            || resizingNodeID != nil
            || isGroupScaling
            || rotatingNodeID != nil
            || pendingConnectorSource != nil
            || !activeInkPoints.isEmpty
            || !pendingErasedStrokeIDs.isEmpty
            || !pendingErasedConnectorIDs.isEmpty
            || freeformMarqueeStart != nil
    }

    func isNodeActivelyDragged(_ node: BoardNode, selectedNodeIDs: Set<UUID>) -> Bool {
        guard let dragID = activeNodeDragID, !node.isLocked else { return false }
        return node.id == dragID || selectedNodeIDs.contains(node.id) || activeGroupChildIDs.contains(node.id)
    }

    func effectiveFrame(for node: BoardNode, selectedNodeIDs: Set<UUID>) -> BoardRect {
        if isGroupScaling, !node.isLocked, groupScaleMemberIDs.contains(node.id) {
            let s = groupScaleFactor
            let anchor = groupScaleAnchor
            let newMidX = anchor.x + (node.frame.midX - anchor.x) * s
            let newMidY = anchor.y + (node.frame.midY - anchor.y) * s
            let newW = node.frame.width * s
            let newH = node.frame.height * s
            return BoardRect(x: newMidX - newW * 0.5, y: newMidY - newH * 0.5, width: newW, height: newH)
        }
        // Gate `liveResizeFrame` and `liveGroupReflowFrames` behind `resizingNodeID != nil` and
        // `liveGroupReflowChildIDs.contains(node.id)` so 120Hz group resizing ONLY invalidates
        // the resizing group and its enclosed children (zero invalidations for stationary nodes).
        if let resizeID = resizingNodeID {
            if resizeID == node.id, let live = liveResizeFrame {
                return live
            }
            if liveGroupReflowChildIDs.contains(node.id), let reflowed = liveGroupReflowFrames[node.id] {
                return reflowed
            }
        }
        if let dragID = activeNodeDragID,
           !node.isLocked,
           (node.id == dragID || selectedNodeIDs.contains(node.id) || activeGroupChildIDs.contains(node.id)) {
            let delta = activeNodeDragDelta
            return BoardRect(
                x: node.frame.x + Double(delta.width),
                y: node.frame.y + Double(delta.height),
                width: node.frame.width,
                height: node.frame.height
            )
        }
        return node.frame
    }

    func effectiveRotation(for node: BoardNode) -> Double {
        if rotatingNodeID == node.id, let live = liveRotationDegrees {
            return live
        }
        return node.rotationDegrees
    }

    func resetAll() {
        activeNodeDragID = nil
        activeNodeDragDelta = .zero
        activeGroupChildIDs = []
        isOptionDuplicating = false
        cachedDragSnapOtherRects = []
        snapGuidesX = []
        snapGuidesY = []
        resizingNodeID = nil
        resizingCorner = nil
        resizeStartFrame = nil
        liveResizeFrame = nil
        liveGroupReflowChildIDs = []
        cachedGroupReflowPlan = nil
        liveGroupReflowFrames = [:]
        resizingSideEdge = 0
        isGroupScaling = false
        groupScaleCorner = nil
        groupScaleStartBounds = nil
        groupScaleAnchor = .zero
        groupScaleFactor = 1.0
        groupScaleMemberIDs = []
        rotatingNodeID = nil
        rotationStartDegrees = 0
        rotationDragStartAngle = 0
        liveRotationDegrees = nil
        pendingConnectorSource = nil
        pendingConnectorCursorWorld = .zero
        pendingConnectorHoverTargetID = nil
        activeInkPoints = []
        pendingErasedStrokeIDs = []
        pendingErasedConnectorIDs = []
        freeformMarqueeStart = nil
        freeformMarqueeCurrent = nil
        freeformMarqueeBaseSelection = []
        marqueeCandidateIDs = []
    }
}

/// Decoupled `@Observable` camera state so high-frequency trackpad scroll/zoom ticks ONLY update
/// the GPU dot-grid offset and single container transform, leaving toolbars and node views untouched.
@Observable
internal final class FreeformCameraState {
    var center: CGPoint = CGPoint(x: 540, y: 360)
    var zoom: CGFloat = 1.0

    // Quantized culling buckets — only update when crossing 240pt world boundaries or 0.15 zoom steps
    var cullBucketX: Int = 2
    var cullBucketY: Int = 1
    var cullZoomBucket: Int = 6
    /// Hysteresis-bucketed LOD tier (`far < 0.35 / exit >= 0.40`, `near >= 1.8 / exit <= 1.6`).
    var lodTier: FreeformZoomLOD = .normal

    static let minZoom: CGFloat = 0.05
    static let maxZoom: CGFloat = 8.0
    private static let bucketWorldStep: CGFloat = 240
    private static let bucketZoomStep: CGFloat = 0.15
    private static let maxWorldCoord: CGFloat = 1_000_000

    private static func sanitizedPoint(_ point: CGPoint, fallback: CGPoint) -> CGPoint {
        CGPoint(
            x: point.x.isFinite ? max(-maxWorldCoord, min(maxWorldCoord, point.x)) : fallback.x,
            y: point.y.isFinite ? max(-maxWorldCoord, min(maxWorldCoord, point.y)) : fallback.y
        )
    }

    private static func sanitizedZoom(_ value: CGFloat, fallback: CGFloat = 1.0) -> CGFloat {
        guard value.isFinite, value > 0 else { return fallback }
        return max(minZoom, min(maxZoom, value))
    }

    func set(center: CGPoint, zoom: CGFloat) {
        self.center = Self.sanitizedPoint(center, fallback: self.center)
        self.zoom = Self.sanitizedZoom(zoom, fallback: self.zoom)
        refreshCullBucketsIfNeeded()
    }

    func setCenter(_ nextCenter: CGPoint) {
        self.center = Self.sanitizedPoint(nextCenter, fallback: self.center)
        refreshCullBucketsIfNeeded()
    }

    func setZoom(_ nextZoom: CGFloat) {
        self.zoom = Self.sanitizedZoom(nextZoom, fallback: self.zoom)
        refreshCullBucketsIfNeeded()
    }

    func panBy(screenDX: CGFloat, screenDY: CGFloat) {
        guard screenDX.isFinite, screenDY.isFinite, screenDX != 0 || screenDY != 0 else { return }
        setCenter(CGPoint(
            x: center.x - screenDX / zoom,
            y: center.y - screenDY / zoom
        ))
    }

    func applyZoom(factor: CGFloat, anchorScreenPoint: CGPoint, viewportSize: CGSize) {
        guard factor.isFinite, factor > 0, anchorScreenPoint.x.isFinite, anchorScreenPoint.y.isFinite else { return }
        let worldBefore = screenToWorld(anchorScreenPoint, viewportSize: viewportSize)
        let nextZoom = Self.sanitizedZoom(zoom * factor, fallback: zoom)
        zoom = nextZoom
        let worldAfter = screenToWorld(anchorScreenPoint, viewportSize: viewportSize)
        setCenter(CGPoint(
            x: center.x + (worldBefore.x - worldAfter.x),
            y: center.y + (worldBefore.y - worldAfter.y)
        ))
    }

    func worldToScreen(_ pt: CGPoint, viewportSize: CGSize) -> CGPoint {
        CGPoint(
            x: (pt.x - center.x) * zoom + viewportSize.width * 0.5,
            y: (pt.y - center.y) * zoom + viewportSize.height * 0.5
        )
    }

    func screenToWorld(_ pt: CGPoint, viewportSize: CGSize) -> CGPoint {
        CGPoint(
            x: (pt.x - viewportSize.width * 0.5) / zoom + center.x,
            y: (pt.y - viewportSize.height * 0.5) / zoom + center.y
        )
    }

    func visibleWorldRect(viewportSize: CGSize, overscan: CGFloat) -> CGRect {
        let topLeft = screenToWorld(CGPoint(x: -overscan, y: -overscan), viewportSize: viewportSize)
        let bottomRight = screenToWorld(CGPoint(x: viewportSize.width + overscan, y: viewportSize.height + overscan), viewportSize: viewportSize)
        return CGRect(
            x: topLeft.x,
            y: topLeft.y,
            width: max(1, bottomRight.x - topLeft.x),
            height: max(1, bottomRight.y - topLeft.y)
        )
    }

    /// Coarse bucketed rect — depends ONLY on `cullBucketX/Y/Zoom`, NEVER on continuous `center`/`zoom`.
    func bucketedVisibleWorldRect(viewportSize: CGSize, overscan: CGFloat) -> CGRect {
        let approxCenterX = (CGFloat(cullBucketX) + 0.5) * Self.bucketWorldStep
        let approxCenterY = (CGFloat(cullBucketY) + 0.5) * Self.bucketWorldStep
        let approxZoom = max(Self.minZoom, CGFloat(cullZoomBucket) * Self.bucketZoomStep)
        let halfW = (viewportSize.width * 0.5 + overscan) / approxZoom + Self.bucketWorldStep
        let halfH = (viewportSize.height * 0.5 + overscan) / approxZoom + Self.bucketWorldStep
        return CGRect(
            x: approxCenterX - halfW,
            y: approxCenterY - halfH,
            width: halfW * 2,
            height: halfH * 2
        )
    }

    private func refreshCullBucketsIfNeeded() {
        let safeX = center.x.isFinite ? max(-Self.maxWorldCoord, min(Self.maxWorldCoord, center.x)) : 0
        let safeY = center.y.isFinite ? max(-Self.maxWorldCoord, min(Self.maxWorldCoord, center.y)) : 0
        let safeZ = Self.sanitizedZoom(zoom)
        let bx = Int(floor(safeX / Self.bucketWorldStep))
        let by = Int(floor(safeY / Self.bucketWorldStep))
        let bz = max(0, Int(floor(safeZ / Self.bucketZoomStep)))
        if bx != cullBucketX { cullBucketX = bx }
        if by != cullBucketY { cullBucketY = by }
        if bz != cullZoomBucket { cullZoomBucket = bz }

        // Hysteresis LOD transitions so boundary oscillation never causes thrashing
        let nextLOD: FreeformZoomLOD
        switch lodTier {
        case .far:
            if safeZ >= 1.8 { nextLOD = .near }
            else if safeZ >= 0.40 { nextLOD = .normal }
            else { nextLOD = .far }
        case .normal:
            if safeZ < 0.35 { nextLOD = .far }
            else if safeZ >= 1.8 { nextLOD = .near }
            else { nextLOD = .normal }
        case .near:
            if safeZ < 0.35 { nextLOD = .far }
            else if safeZ <= 1.6 { nextLOD = .normal }
            else { nextLOD = .near }
        }
        if nextLOD != lodTier {
            lodTier = nextLOD
        }
    }
}

/// Decoupled hover + active-panning tracker so cursor crossing cards during trackpad glide
/// never invalidates `MoodboardCanvasView` or triggers connector-port flicker.
@Observable
internal final class FreeformHoverState {
    var hoveredNodeID: UUID?
    var hoveredPortNodeID: UUID?
    var isActivelyPanning: Bool = false
    var isSuspended: Bool = false

    @ObservationIgnored private var panIdleTask: Task<Void, Never>?

    var effectiveHoveredNodeID: UUID? {
        if isSuspended || isActivelyPanning { return nil }
        return hoveredPortNodeID ?? hoveredNodeID
    }

    func setSuspended(_ suspended: Bool) {
        if isSuspended != suspended {
            isSuspended = suspended
        }
        if suspended {
            clearAll()
        }
    }

    func clearAll() {
        if hoveredNodeID != nil { hoveredNodeID = nil }
        if hoveredPortNodeID != nil { hoveredPortNodeID = nil }
    }

    func setNodeHovered(_ id: UUID, hovering: Bool) {
        guard !isSuspended else {
            clearAll()
            return
        }
        if hovering {
            if hoveredNodeID != id { hoveredNodeID = id }
        } else if hoveredNodeID == id {
            hoveredNodeID = nil
        }
    }

    func setPortHovered(_ id: UUID, hovering: Bool) {
        guard !isSuspended else {
            clearAll()
            return
        }
        if hovering {
            if hoveredPortNodeID != id { hoveredPortNodeID = id }
        } else if hoveredPortNodeID == id {
            hoveredPortNodeID = nil
        }
    }

    func markPanningActivity() {
        if !isActivelyPanning {
            isActivelyPanning = true
        }
        panIdleTask?.cancel()
        panIdleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.isActivelyPanning = false
        }
    }
}

/// World-phase-locked whisper-light architectural dot grid: zero zoom drift or 2pt jump,
/// quietly fades out below 35% overview zoom, and respects the user's dot-grid toggle.
struct FreeformDotGridLayer: View {
    @Environment(\.colorScheme) private var colorScheme
    let camera: FreeformCameraState
    let viewportSize: CGSize
    let isVisible: Bool

    var body: some View {
        let zoom = camera.zoom
        if isVisible && zoom >= 0.28 {
            let fadeFactor: CGFloat = min(1.0, max(0.0, (zoom - 0.28) / 0.16))
            let baseAlpha: CGFloat = (colorScheme == .dark ? 0.085 : 0.095) * fadeFactor
            let dotColor = (colorScheme == .dark ? Color.white : Color.black).opacity(baseAlpha)
            let center = camera.center

            Canvas { context, size in
                var worldStep: CGFloat = 28
                while worldStep * zoom < 20 { worldStep *= 2 }
                while worldStep * zoom > 56 { worldStep *= 0.5 }
                let screenStep = worldStep * zoom
                guard screenStep >= 12 else { return }

                let dotRadius: CGFloat = zoom < 0.75 ? 0.9 : (zoom < 1.5 ? 1.1 : 1.35)
                let diameter = dotRadius * 2

                let originX = -center.x * zoom + size.width * 0.5
                let originY = -center.y * zoom + size.height * 0.5
                let startX = positiveMod(originX, screenStep)
                let startY = positiveMod(originY, screenStep)

                var path = Path()
                var y = startY
                while y <= size.height + screenStep {
                    var x = startX
                    while x <= size.width + screenStep {
                        path.addEllipse(in: CGRect(x: x - dotRadius, y: y - dotRadius, width: diameter, height: diameter))
                        x += screenStep
                    }
                    y += screenStep
                }
                context.fill(path, with: .color(dotColor))
            }
            .frame(width: viewportSize.width, height: viewportSize.height)
            .allowsHitTesting(false)
        }
    }

    private func positiveMod(_ a: CGFloat, _ m: CGFloat) -> CGFloat {
        let r = a.truncatingRemainder(dividingBy: m)
        return r < 0 ? r + m : r
    }
}

/// Single GPU transform wrapper: updates ONLY `scaleEffect` + `offset` on the pre-built world stage.
struct FreeformCameraViewport<Content: View>: View {
    let camera: FreeformCameraState
    let viewportSize: CGSize
    let content: Content

    init(camera: FreeformCameraState, viewportSize: CGSize, @ViewBuilder content: () -> Content) {
        self.camera = camera
        self.viewportSize = viewportSize
        self.content = content()
    }

    var body: some View {
        let z = camera.zoom
        let tx = viewportSize.width * 0.5 - camera.center.x * z
        let ty = viewportSize.height * 0.5 - camera.center.y * z
        content
            .frame(width: viewportSize.width, height: viewportSize.height, alignment: .topLeading)
            .scaleEffect(z, anchor: .topLeading)
            .offset(x: tx, y: ty)
    }
}

/// Per-node transform wrapper: isolates 120Hz drag/resize/rotate `@Observable` dependencies
/// strictly to the moving node(s), so stationary nodes and `FreeformWorldNodesLayer` do ZERO
/// work during high-frequency gestures.
private struct FreeformNodeTransformShell<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let node: BoardNode
    let interaction: FreeformInteractionState
    let selectedNodeIDs: Set<UUID>
    let allowNodeHitTesting: Bool
    let onHoverChanged: (UUID, Bool) -> Void
    let content: Content

    var body: some View {
        let worldRect = interaction.effectiveFrame(for: node, selectedNodeIDs: selectedNodeIDs)
        let worldW = max(24, CGFloat(worldRect.width))
        let worldH = max(24, CGFloat(worldRect.height))
        let rot = interaction.effectiveRotation(for: node)
        let isGroup: Bool = if case .groupFrame = node.kind { true } else { false }
        let isDraggingThis = !isGroup && interaction.isNodeActivelyDragged(node, selectedNodeIDs: selectedNodeIDs)

        content
            .frame(width: worldW, height: worldH)
            .scaleEffect(isDraggingThis && !reduceMotion ? 1.010 : 1.0)
            .animation(reduceMotion ? nil : .spring(duration: 0.16, bounce: 0), value: isDraggingThis)
            .onHover { hovering in
                onHoverChanged(node.id, hovering)
            }
            .allowsHitTesting(allowNodeHitTesting)
            .rotationEffect(.degrees(rot))
            .position(x: CGFloat(worldRect.midX), y: CGFloat(worldRect.midY))
    }
}

/// Static world-space node stage: NEVER reads continuous `camera.center` / `camera.zoom`
/// or per-tick `interaction.activeNodeDragDelta` / `liveResizeFrame` / `liveRotationDegrees`.
struct FreeformWorldNodesLayer<NodeView: View>: View {
    let camera: FreeformCameraState
    let interaction: FreeformInteractionState
    let viewportSize: CGSize
    let sortedNodes: [BoardNode]
    let selectedNodeIDs: Set<UUID>
    let allowNodeHitTesting: Bool
    let onHoverChanged: (UUID, Bool) -> Void
    @ViewBuilder let nodeBuilder: (BoardNode) -> NodeView

    var body: some View {
        let visibleNodes: [BoardNode] = {
            if sortedNodes.count <= 12 {
                return sortedNodes
            }
            let visibleWorld = camera.bucketedVisibleWorldRect(viewportSize: viewportSize, overscan: 600)
            let dragID = interaction.activeNodeDragID
            let resizeID = interaction.resizingNodeID
            let rotateID = interaction.rotatingNodeID
            return sortedNodes.filter { node in
                node.frame.cgRect.intersects(visibleWorld)
                    || node.id == dragID
                    || node.id == resizeID
                    || node.id == rotateID
            }
        }()

        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: viewportSize.width, height: viewportSize.height)
                .allowsHitTesting(false)

            ForEach(visibleNodes) { node in
                FreeformNodeTransformShell(
                    node: node,
                    interaction: interaction,
                    selectedNodeIDs: selectedNodeIDs,
                    allowNodeHitTesting: allowNodeHitTesting,
                    onHoverChanged: onHoverChanged,
                    content: nodeBuilder(node)
                )
            }
        }
    }
}

/// Screen-space constant-size handles for ONLY visible selected/hovered nodes (culled in connector mode).
struct FreeformSelectionHandlesLayer<HandleContent: View>: View {
    let camera: FreeformCameraState
    let hoverState: FreeformHoverState
    let interaction: FreeformInteractionState
    let viewportSize: CGSize
    let sortedNodes: [BoardNode]
    let selectedNodeIDs: Set<UUID>
    let editingNoteID: UUID?
    let activeTool: MoodboardTool
    let isSpaceKeyPanning: Bool
    @ViewBuilder let overlayBuilder: (BoardNode, BoardRect, CGPoint, CGFloat, CGFloat, Double, Bool, Bool) -> HandleContent

    var body: some View {
        let isMidHandleGesture = interaction.resizingNodeID != nil || interaction.rotatingNodeID != nil
        if !isMidHandleGesture && (activeTool == .pen || activeTool == .eraser || activeTool == .pan || isSpaceKeyPanning) {
            EmptyView()
        } else {
            let hovered = hoverState.effectiveHoveredNodeID
            let activeConnectorNodeID = interaction.pendingConnectorSource?.nodeID
            let activeResizeNodeID = interaction.resizingNodeID
            let activeRotateNodeID = interaction.rotatingNodeID
            let activeNodes: [BoardNode] = {
                if activeTool == .connector {
                    let visibleWorld = camera.bucketedVisibleWorldRect(viewportSize: viewportSize, overscan: 240)
                    return sortedNodes.filter { node in
                        if node.id == activeConnectorNodeID { return true }
                        let rect = interaction.effectiveFrame(for: node, selectedNodeIDs: selectedNodeIDs)
                        return rect.cgRect.intersects(visibleWorld)
                    }
                }
                if selectedNodeIDs.isEmpty
                    && hovered == nil
                    && activeConnectorNodeID == nil
                    && activeResizeNodeID == nil
                    && activeRotateNodeID == nil {
                    return []
                }
                // Always keep an actively dragged connector-source / resizing / rotating / hovered node mounted
                // so leaving hover bounds mid-drag NEVER destroys the gesture host; viewport-cull passive
                // offscreen selected nodes (e.g. after Cmd+A on 200+ node boards).
                let visibleWorld = camera.bucketedVisibleWorldRect(viewportSize: viewportSize, overscan: 240)
                let activeDragID = interaction.activeNodeDragID
                return sortedNodes.filter { node in
                    if node.id == hovered
                        || node.id == activeDragID
                        || node.id == activeConnectorNodeID
                        || node.id == activeResizeNodeID
                        || node.id == activeRotateNodeID {
                        return true
                    }
                    guard selectedNodeIDs.contains(node.id) else { return false }
                    let rect = interaction.effectiveFrame(for: node, selectedNodeIDs: selectedNodeIDs)
                    return rect.cgRect.intersects(visibleWorld)
                }
            }()

            if !activeNodes.isEmpty {
                let zoom = camera.zoom
                ZStack {
                    ForEach(activeNodes) { node in
                        let worldRect = interaction.effectiveFrame(for: node, selectedNodeIDs: selectedNodeIDs)
                        let screenCenter = camera.worldToScreen(CGPoint(x: worldRect.midX, y: worldRect.midY), viewportSize: viewportSize)
                        let screenW = max(24, CGFloat(worldRect.width) * zoom)
                        let screenH = max(24, CGFloat(worldRect.height) * zoom)
                        let isSelected = selectedNodeIDs.contains(node.id)
                        let isHovered = hovered == node.id
                        let rot = interaction.effectiveRotation(for: node)
                        let isMultiSelection = selectedNodeIDs.count >= 2 && isSelected

                        ZStack {
                            // Constant-width screen-space selection border (crisp at 5% and 800% zoom)
                            if isSelected && node.id != editingNoteID {
                                RoundedRectangle(cornerRadius: max(4, CanvasSurface.Radius.cardOuter * min(1.0, zoom)), style: .continuous)
                                    .strokeBorder(
                                        Color.accentColor.opacity(isMultiSelection ? 0.55 : 0.95),
                                        lineWidth: isMultiSelection ? 1.0 : 1.75
                                    )
                                    .frame(width: screenW, height: screenH)
                                    .allowsHitTesting(false)
                            }
                            if !isMultiSelection {
                                overlayBuilder(node, worldRect, screenCenter, screenW, screenH, rot, isSelected, isHovered)
                            }
                        }
                        .frame(width: screenW + 44, height: screenH + 88)
                        .rotationEffect(.degrees(rot))
                        .position(screenCenter)
                    }
                }
            }
        }
    }
}

/// Vector overlay for snap guides, connectors, and ink strokes — isolated from MoodboardCanvasView.body.
struct FreeformVectorOverlay: View {
    let camera: FreeformCameraState
    let interaction: FreeformInteractionState
    let viewportSize: CGSize
    let nodesByID: [UUID: BoardNode]
    let selectedNodeIDs: Set<UUID>
    let connectors: [BoardConnector]
    let inkStrokes: [InkStroke]
    let inkColorHex: String
    let inkWidth: Double
    let pendingConnectorStyle: ConnectorStyle
    let pendingConnectorDashed: Bool
    let selectedConnectorID: UUID?

    var body: some View {
        let activeInkPoints = interaction.activeInkPoints
        let pendingConnectorSource = interaction.pendingConnectorSource
        let pendingConnectorCursorWorld = interaction.pendingConnectorCursorWorld
        let pendingConnectorHoverTargetID = interaction.pendingConnectorHoverTargetID
        let snapGuidesX = interaction.snapGuidesX
        let snapGuidesY = interaction.snapGuidesY
        let erasedStrokes = interaction.pendingErasedStrokeIDs
        let erasedConnectors = interaction.pendingErasedConnectorIDs

        let hasVectors = !connectors.isEmpty
            || !inkStrokes.isEmpty
            || activeInkPoints.count >= 2
            || pendingConnectorSource != nil
            || !snapGuidesX.isEmpty
            || !snapGuidesY.isEmpty

        if hasVectors {
            let center = camera.center
            let zoom = camera.zoom
            let visibleWorld = camera.visibleWorldRect(viewportSize: viewportSize, overscan: 240)

            Canvas { context, size in
                let toScreen: (CGPoint) -> CGPoint = { pt in
                    CGPoint(
                        x: (pt.x - center.x) * zoom + size.width * 0.5,
                        y: (pt.y - center.y) * zoom + size.height * 0.5
                    )
                }

                // 1. Snap alignment guides
                if !snapGuidesX.isEmpty || !snapGuidesY.isEmpty {
                    let guideColor = Color.accentColor.opacity(0.65)
                    for wx in snapGuidesX {
                        let sx = toScreen(CGPoint(x: wx, y: 0)).x
                        var path = Path()
                        path.move(to: CGPoint(x: sx, y: 0))
                        path.addLine(to: CGPoint(x: sx, y: size.height))
                        context.stroke(path, with: .color(guideColor), style: StrokeStyle(lineWidth: CanvasSurface.hairlineWidth, dash: [4, 4]))
                    }
                    for wy in snapGuidesY {
                        let sy = toScreen(CGPoint(x: 0, y: wy)).y
                        var path = Path()
                        path.move(to: CGPoint(x: 0, y: sy))
                        path.addLine(to: CGPoint(x: size.width, y: sy))
                        context.stroke(path, with: .color(guideColor), style: StrokeStyle(lineWidth: CanvasSurface.hairlineWidth, dash: [4, 4]))
                    }
                }

                // 2. Connectors & pending connector drag preview
                for connector in connectors where !erasedConnectors.contains(connector.id) {
                    guard let fromNode = nodesByID[connector.fromNodeID],
                          let toNode = nodesByID[connector.toNodeID] else { continue }
                    let fromR = interaction.effectiveFrame(for: fromNode, selectedNodeIDs: selectedNodeIDs)
                    let toR = interaction.effectiveFrame(for: toNode, selectedNodeIDs: selectedNodeIDs)
                    let bounds = fromR.cgRect.union(toR.cgRect).insetBy(dx: -120, dy: -120)
                    guard bounds.intersects(visibleWorld) else { continue }

                    let (startW, endW, c1W, c2W) = ConnectorGeometry.resolvePathPoints(
                        fromRect: fromR.cgRect,
                        fromAnchor: connector.fromAnchor,
                        fromNormalizedPoint: connector.fromNormalizedPoint,
                        fromRotationDegrees: interaction.effectiveRotation(for: fromNode),
                        fromFlipHorizontal: fromNode.flipHorizontal,
                        fromFlipVertical: fromNode.flipVertical,
                        toRect: toR.cgRect,
                        toAnchor: connector.toAnchor,
                        toNormalizedPoint: connector.toNormalizedPoint,
                        toRotationDegrees: interaction.effectiveRotation(for: toNode),
                        toFlipHorizontal: toNode.flipHorizontal,
                        toFlipVertical: toNode.flipVertical,
                        style: connector.style
                    )
                    let start = toScreen(startW)
                    let end = toScreen(endW)
                    let c1 = toScreen(c1W)
                    let c2 = toScreen(c2W)

                    let isSel = selectedConnectorID == connector.id
                    let strokeColor = isSel ? Color.accentColor : Color(charkleHex: connector.colorHex)
                    var path = Path()
                    path.move(to: start)
                    switch connector.style {
                    case .curved:
                        path.addCurve(to: end, control1: c1, control2: c2)
                    case .elbow:
                        let midX = (start.x + end.x) * 0.5
                        path.addLine(to: CGPoint(x: midX, y: start.y))
                        path.addLine(to: CGPoint(x: midX, y: end.y))
                        path.addLine(to: end)
                    case .straight:
                        path.addLine(to: end)
                    }

                    let style = StrokeStyle(
                        lineWidth: max(1.5, (isSel ? 2.6 : 2.0) * zoom),
                        lineCap: .round,
                        lineJoin: .round,
                        dash: connector.dashed ? [7 * zoom, 5 * zoom] : []
                    )
                    context.stroke(path, with: .color(strokeColor), style: style)

                    let tangentSrc: CGPoint = switch connector.style {
                    case .curved: c2
                    case .elbow: CGPoint(x: (start.x + end.x) * 0.5, y: end.y)
                    case .straight: start
                    }
                    let angle = atan2(end.y - tangentSrc.y, end.x - tangentSrc.x)
                    let arrowLen = max(7, 10 * zoom)
                    let spread: CGFloat = .pi / 6.5
                    var head = Path()
                    head.move(to: CGPoint(x: end.x - arrowLen * cos(angle - spread), y: end.y - arrowLen * sin(angle - spread)))
                    head.addLine(to: end)
                    head.addLine(to: CGPoint(x: end.x - arrowLen * cos(angle + spread), y: end.y - arrowLen * sin(angle + spread)))
                    context.stroke(head, with: .color(strokeColor), style: StrokeStyle(lineWidth: max(1.5, 2.0 * zoom), lineCap: .round, lineJoin: .round))

                    if connector.toNormalizedPoint != nil {
                        let haloRadius = max(6.0, 9.0 * zoom)
                        let haloRect = CGRect(
                            x: end.x - haloRadius,
                            y: end.y - haloRadius,
                            width: haloRadius * 2,
                            height: haloRadius * 2
                        )
                        context.fill(Path(ellipseIn: haloRect), with: .color(strokeColor.opacity(0.22)))

                        let dotRadius = max(2.8, 3.6 * zoom)
                        let dotRect = CGRect(
                            x: end.x - dotRadius,
                            y: end.y - dotRadius,
                            width: dotRadius * 2,
                            height: dotRadius * 2
                        )
                        context.fill(Path(ellipseIn: dotRect), with: .color(strokeColor))
                        context.stroke(
                            Path(ellipseIn: dotRect),
                            with: .color(Color.white.opacity(0.92)),
                            style: StrokeStyle(lineWidth: max(1.1, 1.4 * zoom))
                        )
                    }
                }

                if let pending = pendingConnectorSource {
                    if let targetID = pendingConnectorHoverTargetID, let targetNode = nodesByID[targetID] {
                        let targetFrame = interaction.effectiveFrame(for: targetNode, selectedNodeIDs: selectedNodeIDs)
                        let topLeft = toScreen(CGPoint(x: targetFrame.minX, y: targetFrame.minY))
                        let targetScreenRect = CGRect(
                            x: topLeft.x,
                            y: topLeft.y,
                            width: CGFloat(targetFrame.width) * zoom,
                            height: CGFloat(targetFrame.height) * zoom
                        ).insetBy(dx: -3, dy: -3)
                        let highlightPath = Path(
                            roundedRect: targetScreenRect,
                            cornerRadius: max(CanvasSurface.Radius.chip, CanvasSurface.Radius.settingsOuter * zoom),
                            style: .continuous
                        )
                        context.stroke(
                            highlightPath,
                            with: .color(Color.accentColor.opacity(0.85)),
                            style: StrokeStyle(lineWidth: 2.2)
                        )
                    }
                    let s = toScreen(pending.startWorld)
                    let e = toScreen(pendingConnectorCursorWorld)
                    let dist = max(36, hypot(e.x - s.x, e.y - s.y) * 0.42)
                    let c1: CGPoint = switch pending.anchor {
                    case .top: CGPoint(x: s.x, y: s.y - dist)
                    case .bottom: CGPoint(x: s.x, y: s.y + dist)
                    case .leading: CGPoint(x: s.x - dist, y: s.y)
                    case .trailing: CGPoint(x: s.x + dist, y: s.y)
                    case .auto: CGPoint(x: s.x + (e.x - s.x) * 0.35, y: s.y)
                    }
                    let c2 = CGPoint(x: e.x - (e.x - c1.x) * 0.35, y: e.y - (e.y - c1.y) * 0.35)
                    var p = Path()
                    p.move(to: s)
                    let tangentSrc: CGPoint
                    switch pendingConnectorStyle {
                    case .curved:
                        p.addCurve(to: e, control1: c1, control2: c2)
                        tangentSrc = c2
                    case .elbow:
                        let midX = (s.x + e.x) * 0.5
                        p.addLine(to: CGPoint(x: midX, y: s.y))
                        p.addLine(to: CGPoint(x: midX, y: e.y))
                        p.addLine(to: e)
                        tangentSrc = CGPoint(x: midX, y: e.y)
                    case .straight:
                        p.addLine(to: e)
                        tangentSrc = s
                    }
                    context.stroke(
                        p,
                        with: .color(Color.accentColor.opacity(0.88)),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: pendingConnectorDashed ? [6, 4] : [])
                    )
                    let angle = atan2(e.y - tangentSrc.y, e.x - tangentSrc.x)
                    let arrowLen: CGFloat = 9
                    let spread: CGFloat = .pi / 6.5
                    var head = Path()
                    head.move(to: CGPoint(x: e.x - arrowLen * cos(angle - spread), y: e.y - arrowLen * sin(angle - spread)))
                    head.addLine(to: e)
                    head.addLine(to: CGPoint(x: e.x - arrowLen * cos(angle + spread), y: e.y - arrowLen * sin(angle + spread)))
                    context.stroke(head, with: .color(Color.accentColor.opacity(0.88)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }

                // 3. Ink strokes (zero per-frame array allocations: streams directly into Path)
                for stroke in inkStrokes where !erasedStrokes.contains(stroke.id) {
                    Self.drawInkPoints(
                        stroke.points,
                        colorHex: stroke.colorHex,
                        lineWidth: stroke.lineWidth,
                        opacity: stroke.opacity,
                        visibleWorld: visibleWorld,
                        center: center,
                        zoom: zoom,
                        canvasSize: size,
                        into: &context
                    )
                }
                if activeInkPoints.count >= 2 {
                    Self.drawInkPoints(
                        activeInkPoints,
                        colorHex: inkColorHex,
                        lineWidth: inkWidth,
                        opacity: 0.92,
                        visibleWorld: visibleWorld,
                        center: center,
                        zoom: zoom,
                        canvasSize: size,
                        into: &context
                    )
                }
            }
            .allowsHitTesting(false)
        }
    }

    private static func drawInkPoints(
        _ points: [InkStrokePoint],
        colorHex: String,
        lineWidth: Double,
        opacity: Double,
        visibleWorld: CGRect,
        center: CGPoint,
        zoom: CGFloat,
        canvasSize: CGSize,
        into context: inout GraphicsContext
    ) {
        guard points.count >= 2 else { return }
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        for pt in points where pt.x.isFinite && pt.y.isFinite {
            if pt.x < minX { minX = pt.x }
            if pt.y < minY { minY = pt.y }
            if pt.x > maxX { maxX = pt.x }
            if pt.y > maxY { maxY = pt.y }
        }
        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite else { return }
        let box = CGRect(x: minX - 12, y: minY - 12, width: (maxX - minX) + 24, height: (maxY - minY) + 24)
        guard box.intersects(visibleWorld) else { return }

        let halfW = canvasSize.width * 0.5
        let halfH = canvasSize.height * 0.5
        var path = Path()
        var prevPt: CGPoint?
        var validCount = 0
        for raw in points where raw.x.isFinite && raw.y.isFinite {
            let screenPt = CGPoint(
                x: (CGFloat(raw.x) - center.x) * zoom + halfW,
                y: (CGFloat(raw.y) - center.y) * zoom + halfH
            )
            if validCount == 0 {
                path.move(to: screenPt)
            } else if validCount >= 2, let prev = prevPt {
                let mid = CGPoint(x: (prev.x + screenPt.x) * 0.5, y: (prev.y + screenPt.y) * 0.5)
                path.addQuadCurve(to: mid, control: prev)
            }
            prevPt = screenPt
            validCount += 1
        }
        guard validCount >= 2, let lastPt = prevPt else { return }
        path.addLine(to: lastPt)

        context.stroke(
            path,
            with: .color(Color(charkleHex: colorHex).opacity(opacity)),
            style: StrokeStyle(
                lineWidth: max(1.2, CGFloat(lineWidth) * zoom),
                lineCap: .round,
                lineJoin: .round
            )
        )
    }
}

struct FreeformConnectorLabelsLayer: View {
    @Environment(\.colorScheme) private var colorScheme
    let camera: FreeformCameraState
    let interaction: FreeformInteractionState
    let viewportSize: CGSize
    let nodesByID: [UUID: BoardNode]
    let selectedNodeIDs: Set<UUID>
    let connectors: [BoardConnector]
    let selectedConnectorID: UUID?
    let activeTool: MoodboardTool
    let onSelectConnector: (BoardConnector) -> Void

    var body: some View {
        let erasedConnectors = interaction.pendingErasedConnectorIDs
        let hasAnyRenderableBadge = activeTool == .connector
            || selectedConnectorID != nil
            || connectors.contains { conn in
                !erasedConnectors.contains(conn.id) && !(conn.label ?? "").isEmpty
            }

        if hasAnyRenderableBadge {
            connectorLabelsContent(erasedConnectors: erasedConnectors)
        }
    }

    @ViewBuilder
    private func connectorLabelsContent(erasedConnectors: Set<UUID>) -> some View {
        let visibleWorld = camera.visibleWorldRect(viewportSize: viewportSize, overscan: 120)
        let zoom = camera.zoom

        ZStack {
            ForEach(connectors) { connector in
                connectorBadgeView(
                    connector: connector,
                    erasedConnectors: erasedConnectors,
                    visibleWorld: visibleWorld,
                    zoom: zoom
                )
            }
        }
    }

    @ViewBuilder
    private func connectorBadgeView(
        connector: BoardConnector,
        erasedConnectors: Set<UUID>,
        visibleWorld: CGRect,
        zoom: CGFloat
    ) -> some View {
        let isSel = selectedConnectorID == connector.id
        let hasLabel = !(connector.label ?? "").isEmpty
        let hiddenByFarLOD = camera.lodTier == .far && !isSel && activeTool != .connector
        if !hiddenByFarLOD,
           !erasedConnectors.contains(connector.id),
           (hasLabel || isSel || activeTool == .connector),
           let fromNode = nodesByID[connector.fromNodeID],
           let toNode = nodesByID[connector.toNodeID] {
            let fromR = interaction.effectiveFrame(for: fromNode, selectedNodeIDs: selectedNodeIDs)
            let toR = interaction.effectiveFrame(for: toNode, selectedNodeIDs: selectedNodeIDs)
            let (start, end, c1, c2) = ConnectorGeometry.resolvePathPoints(
                fromRect: fromR.cgRect,
                fromAnchor: connector.fromAnchor,
                fromNormalizedPoint: connector.fromNormalizedPoint,
                fromRotationDegrees: interaction.effectiveRotation(for: fromNode),
                fromFlipHorizontal: fromNode.flipHorizontal,
                fromFlipVertical: fromNode.flipVertical,
                toRect: toR.cgRect,
                toAnchor: connector.toAnchor,
                toNormalizedPoint: connector.toNormalizedPoint,
                toRotationDegrees: interaction.effectiveRotation(for: toNode),
                toFlipHorizontal: toNode.flipHorizontal,
                toFlipVertical: toNode.flipVertical,
                style: connector.style
            )
            let midWorld = ConnectorGeometry.midpoint(start: start, end: end, c1: c1, c2: c2, style: connector.style)
            if visibleWorld.contains(midWorld) {
                let midScreen = camera.worldToScreen(midWorld, viewportSize: viewportSize)
                Button {
                    onSelectConnector(connector)
                } label: {
                    if let label = connector.label, !label.isEmpty {
                        Text(label)
                            .font(CanvasSurface.text(.caption, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(CanvasSurface.elevated(for: colorScheme), in: Capsule(style: .continuous))
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(
                                        isSel ? Color.accentColor : CanvasSurface.hairline(for: colorScheme),
                                        lineWidth: isSel ? 1.5 : CanvasSurface.hairlineWidth
                                    )
                            )
                    } else {
                        Circle()
                            .fill(CanvasSurface.elevated(for: colorScheme))
                            .frame(width: 18, height: 18)
                            .overlay(
                                Image(systemName: "tag")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(isSel ? Color.accentColor : .secondary)
                            )
                            .overlay(Circle().strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1))
                    }
                }
                .buttonStyle(.plain)
                .position(midScreen)
                .allowsHitTesting(activeTool == .select || activeTool == .connector)
            }
        }
    }
}

/// Isolated marquee selection box + screen-space candidate outlines so dragging a marquee
/// NEVER re-evaluates MoodboardCanvasView.body or re-sorts `sortedNodes`.
struct FreeformMarqueeOverlay: View {
    let camera: FreeformCameraState
    let interaction: FreeformInteractionState
    let viewportSize: CGSize
    let nodesByID: [UUID: BoardNode]

    var body: some View {
        if let s = interaction.freeformMarqueeStart, let c = interaction.freeformMarqueeCurrent {
            let rect = CGRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(c.x - s.x), height: abs(c.y - s.y))
            ZStack {
                if !interaction.marqueeCandidateIDs.isEmpty {
                    let zoom = camera.zoom
                    ForEach(Array(interaction.marqueeCandidateIDs), id: \.self) { id in
                        if let node = nodesByID[id] {
                            let screenCenter = camera.worldToScreen(CGPoint(x: node.frame.midX, y: node.frame.midY), viewportSize: viewportSize)
                            let w = max(12, CGFloat(node.frame.width) * zoom)
                            let h = max(12, CGFloat(node.frame.height) * zoom)
                            RoundedRectangle(cornerRadius: max(4, CanvasSurface.Radius.cardOuter * min(1, zoom)), style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.85), lineWidth: 1.75)
                                .frame(width: w, height: h)
                                .rotationEffect(.degrees(node.rotationDegrees))
                                .position(screenCenter)
                                .allowsHitTesting(false)
                        }
                    }
                }
                if rect.width > 3 || rect.height > 3 {
                    RoundedRectangle(cornerRadius: CanvasSurface.Radius.xs, style: .continuous)
                        .fill(Color.accentColor.opacity(0.11))
                        .overlay(
                            RoundedRectangle(cornerRadius: CanvasSurface.Radius.xs, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.68), lineWidth: 1)
                        )
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

/// Unified screen-space bounding box for multi-select (`>= 2` nodes) with proportional similarity
/// corner handles (hold ⌥ to scale around center; default anchors opposite corner).
struct FreeformMultiSelectionBoxOverlay: View {
    let camera: FreeformCameraState
    let interaction: FreeformInteractionState
    let viewportSize: CGSize
    let selectedNodes: [BoardNode]
    let selectedNodeIDs: Set<UUID>
    let allNodes: [BoardNode]
    let onCommitGroupScale: (Double, BoardPoint) -> Void

    var body: some View {
        let liveSelected: [BoardNode] = selectedNodes.map { node in
            var copy = node
            copy.frame = interaction.effectiveFrame(for: node, selectedNodeIDs: selectedNodeIDs)
            copy.rotationDegrees = interaction.effectiveRotation(for: node)
            return copy
        }
        let hasUnlocked = selectedNodes.contains { !$0.isLocked }
        if let union = BoardGeometry.unionBoundingBox(of: liveSelected) {
            let zoom = camera.zoom
            let screenCenter = camera.worldToScreen(CGPoint(x: union.midX, y: union.midY), viewportSize: viewportSize)
            let screenW = max(24, CGFloat(union.width) * zoom)
            let screenH = max(24, CGFloat(union.height) * zoom)

            ZStack {
                // Constant-width screen-space bounding outline
                RoundedRectangle(cornerRadius: CanvasSurface.Radius.xs, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.9), lineWidth: 1.5)
                    .frame(width: screenW, height: screenH)
                    .allowsHitTesting(false)

                if hasUnlocked && !interaction.isActivelyInteracting || interaction.isGroupScaling {
                    ForEach(MoodboardResizeCorner.allCases, id: \.self) { corner in
                        let isActive = interaction.isGroupScaling && interaction.groupScaleCorner == corner
                        ZStack {
                            Circle()
                                .fill(isActive ? Color.accentColor : Color.white)
                                .frame(width: isActive ? 12 : 10, height: isActive ? 12 : 10)
                                .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 1.75))
                                .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
                        }
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if isActive {
                                Text("\(Int(union.width.rounded())) × \(Int(union.height.rounded()))")
                                    .font(CanvasSurface.text(.caption, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.black.opacity(0.76), in: Capsule(style: .continuous))
                                    .offset(y: 26)
                                    .allowsHitTesting(false)
                            }
                        }
                        .offset(
                            x: CGFloat(corner.signX) * screenW * 0.5,
                            y: CGFloat(corner.signY) * screenH * 0.5
                        )
                        .highPriorityGesture(
                            DragGesture(minimumDistance: 1, coordinateSpace: .named("charkle-freeform-stage"))
                                .onChanged { value in
                                    if !interaction.isGroupScaling {
                                        guard let startBounds = BoardGeometry.unionBoundingBox(of: selectedNodes) else { return }
                                        var members = Set(selectedNodes.filter { !$0.isLocked }.map(\.id))
                                        for node in selectedNodes where !node.isLocked {
                                            if case .groupFrame = node.kind {
                                                members.formUnion(BoardGeometry.groupMembers(for: node, in: allNodes, includeLocked: false))
                                            }
                                        }
                                        interaction.isGroupScaling = true
                                        interaction.groupScaleCorner = corner
                                        interaction.groupScaleStartBounds = startBounds
                                        interaction.groupScaleMemberIDs = members
                                    }
                                    guard let start = interaction.groupScaleStartBounds else { return }
                                    let optionCenter = NSEvent.modifierFlags.contains(.option)
                                    let anchor: BoardPoint
                                    if optionCenter {
                                        anchor = BoardPoint(x: start.midX, y: start.midY)
                                    } else {
                                        anchor = BoardPoint(
                                            x: corner.signX > 0 ? start.minX : start.maxX,
                                            y: corner.signY > 0 ? start.minY : start.maxY
                                        )
                                    }
                                    let startCorner = BoardPoint(
                                        x: corner.signX > 0 ? start.maxX : start.minX,
                                        y: corner.signY > 0 ? start.maxY : start.minY
                                    )
                                    let cursorWorld = camera.screenToWorld(value.location, viewportSize: viewportSize)
                                    let baseDX = startCorner.x - anchor.x
                                    let baseDY = startCorner.y - anchor.y
                                    let curDX = Double(cursorWorld.x) - anchor.x
                                    let curDY = Double(cursorWorld.y) - anchor.y
                                    let denom = baseDX * baseDX + baseDY * baseDY
                                    let rawFactor = denom > 1e-6 ? ((curDX * baseDX + curDY * baseDY) / denom) : 1.0

                                    // Uniform minimum factor across all scaling members (per-kind minimums, capped <= 1.0)
                                    var minFactor = 0.05
                                    for node in allNodes where interaction.groupScaleMemberIDs.contains(node.id) {
                                        let (minW, minH): (Double, Double) = switch node.kind {
                                        case .note: (140, 96)
                                        case .groupFrame: (180, 120)
                                        case .paletteStrip: (160, 48)
                                        case .assetRef: (64, 48)
                                        }
                                        let req = min(1.0, max(minW / max(1, node.frame.width), minH / max(1, node.frame.height)))
                                        if req > minFactor { minFactor = req }
                                    }
                                    interaction.groupScaleAnchor = anchor
                                    interaction.groupScaleFactor = max(minFactor, min(12.0, rawFactor))
                                }
                                .onEnded { _ in
                                    let factor = interaction.groupScaleFactor
                                    let anchor = interaction.groupScaleAnchor
                                    interaction.isGroupScaling = false
                                    interaction.groupScaleCorner = nil
                                    interaction.groupScaleStartBounds = nil
                                    interaction.groupScaleMemberIDs = []
                                    interaction.groupScaleFactor = 1.0
                                    if abs(factor - 1.0) > 1e-4 {
                                        onCommitGroupScale(factor, anchor)
                                    }
                                }
                        )
                        .charkleTooltip("等比缩放选区（按住 ⌥ 居中）", group: "moodboard-handles", edge: .top)
                    }
                }
            }
            .position(screenCenter)
        }
    }
}

/// Responsive layout tiers for the Moodboard bottom dock and zoom pill.
public nonisolated enum MoodboardDockLayoutTier: Equatable, Sendable {
    case wide
    case medium
    case compact

    public static func resolve(forWidth width: CGFloat) -> MoodboardDockLayoutTier {
        if width >= 820 { return .wide }
        if width >= 560 { return .medium }
        return .compact
    }
}

struct FreeformZoomControlsPill: View {
    @Environment(\.colorScheme) private var colorScheme
    let camera: FreeformCameraState
    let reduceMotion: Bool
    var compact: Bool = false
    let showDotGrid: Bool
    let hasSelection: Bool
    let onZoomStep: (CGFloat) -> Void
    let onSetZoomPreset: (CGFloat) -> Void
    let onFitBoard: () -> Void
    let onFitSelection: () -> Void
    let onToggleDotGrid: () -> Void

    var body: some View {
        let btnSide: CGFloat = compact ? 24 : 26
        let fixedWidth = compact ? MoodboardHUDMetrics.zoomPillCompactWidth : MoodboardHUDMetrics.zoomPillFullWidth
        HStack(spacing: compact ? 2 : 4) {
            Button {
                onZoomStep(0.80)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                    .frame(width: btnSide, height: btnSide)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("缩小")
            .charkleTooltip("缩小", shortcut: "⌘-", group: "moodboard-dock", edge: .top)

            Menu {
                Button("25%") { onSetZoomPreset(0.25) }
                Button("50%") { onSetZoomPreset(0.50) }
                Button("100%（实际大小）") { onSetZoomPreset(1.0) }
                Button("200%") { onSetZoomPreset(2.0) }
                Divider()
                Button("适合全部内容（⇧1）") { onFitBoard() }
                Button("适合选中内容（⇧2）") { onFitSelection() }
                    .disabled(!hasSelection)
                Divider()
                Toggle("显示网格点阵", isOn: Binding(get: { showDotGrid }, set: { _ in onToggleDotGrid() }))
            } label: {
                Text("\(Int((camera.zoom * 100).rounded()))%")
                    .font(CanvasSurface.text(.caption, weight: .semibold))
                    .monospacedDigit()
                    .frame(minWidth: compact ? 38 : 44)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel("缩放预设与网格")
            .charkleTooltip("缩放比例与网格", shortcut: "⌘0", group: "moodboard-dock", edge: .top)

            Button {
                onZoomStep(1.25)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                    .frame(width: btnSide, height: btnSide)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("放大")
            .charkleTooltip("放大", shortcut: "⌘+", group: "moodboard-dock", edge: .top)

            Rectangle()
                .fill(CanvasSurface.hairline(for: colorScheme))
                .frame(width: CanvasSurface.hairlineWidth, height: compact ? 12 : 14)

            Button {
                onFitBoard()
            } label: {
                Image(systemName: "arrow.up.left.and.down.right.magnifyingglass")
                    .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                    .frame(width: btnSide, height: btnSide)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("适合画布")
            .charkleTooltip("适合全部内容", shortcut: "⇧1", group: "moodboard-dock", edge: .top)
        }
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, 4)
        .frame(width: fixedWidth)
        .canvasLiquidGlass(in: Capsule(style: .continuous))
    }
}
