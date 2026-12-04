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

/// Decoupled `@Observable` live-gesture state so 60-120Hz dragging, resizing, rotating,
/// ink drawing, connector dragging, and marquee selection ONLY invalidate the exact layer
/// that consumes those properties (never `MoodboardCanvasView.body` or toolbars).
@Observable
internal final class FreeformInteractionState {
    var activeNodeDragID: UUID?
    var activeNodeDragDelta: CGSize = .zero
    var activeGroupChildIDs: Set<UUID> = []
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

    func effectiveFrame(for node: BoardNode, selectedNodeIDs: Set<UUID>) -> BoardRect {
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
        return max(0.2, min(3.0, value))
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
        let approxZoom = max(0.2, CGFloat(cullZoomBucket) * Self.bucketZoomStep)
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
        let bz = max(1, Int(floor(safeZ / Self.bucketZoomStep)))
        if bx != cullBucketX { cullBucketX = bx }
        if by != cullBucketY { cullBucketY = by }
        if bz != cullZoomBucket { cullZoomBucket = bz }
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

private final class DotGridTileCache {
    private final class TileBox {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    static let shared = DotGridTileCache()
    private let cache: NSCache<NSNumber, TileBox> = {
        let c = NSCache<NSNumber, TileBox>()
        c.countLimit = 64
        c.totalCostLimit = 4 * 1024 * 1024
        return c
    }()

    private init() {}

    func tile(step: CGFloat, isDark: Bool, isDimmed: Bool, dotRadius: CGFloat) -> CGImage? {
        let stepKey = Int((step * 2).rounded()) & 0xFFFF
        let radiusKey = Int((dotRadius * 10).rounded()) & 0xFF
        let flags = (isDark ? 1 : 0) | (isDimmed ? 2 : 0)
        let packedKey = NSNumber(value: (stepKey << 10) | (radiusKey << 2) | flags)
        if let existing = cache.object(forKey: packedKey) {
            return existing.image
        }

        let scale: CGFloat = 2.0
        let pixelSize = max(16, Int((step * scale).rounded()))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let alpha: CGFloat = isDimmed ? 0.05 : 0.10
        let shade: CGFloat = isDark ? 1.0 : 0.0
        ctx.setFillColor(CGColor(red: shade, green: shade, blue: shade, alpha: alpha))

        let logicalSize = CGFloat(pixelSize) / scale
        let center = logicalSize * 0.5
        let dotRect = CGRect(
            x: center - dotRadius,
            y: center - dotRadius,
            width: dotRadius * 2,
            height: dotRadius * 2
        )
        ctx.fillEllipse(in: dotRect)

        guard let img = ctx.makeImage() else { return nil }
        let cost = max(1, max(img.bytesPerRow * img.height, img.width * img.height * 4))
        cache.setObject(TileBox(img), forKey: packedKey, cost: cost)
        return img
    }
}

/// GPU-tiled dot grid: 1 cached CGImage tile + 1 GPU offset instead of 2,000+ per-frame Path fills.
struct FreeformDotGridLayer: View {
    @Environment(\.colorScheme) private var colorScheme
    let camera: FreeformCameraState
    let viewportSize: CGSize

    var body: some View {
        let zoom = camera.zoom
        let quantizedStep: CGFloat = {
            var worldStep: CGFloat = 28
            while worldStep * zoom < 16 { worldStep *= 2 }
            while worldStep * zoom > 56 { worldStep *= 0.5 }
            // Quantize to 2pt buckets so smooth zoom gestures maintain ~100% DotGridTileCache hit rate
            return max(16, min(64, ((worldStep * zoom) / 2).rounded() * 2))
        }()
        let dotRadius: CGFloat = zoom < 0.7 ? 0.9 : (zoom < 1.3 ? 1.15 : 1.4)

        let originX = -camera.center.x * zoom + viewportSize.width * 0.5
        let originY = -camera.center.y * zoom + viewportSize.height * 0.5
        let phaseX = positiveMod(originX, quantizedStep)
        let phaseY = positiveMod(originY, quantizedStep)

        if let cgTile = DotGridTileCache.shared.tile(
            step: quantizedStep,
            isDark: colorScheme == .dark,
            isDimmed: zoom < 0.35,
            dotRadius: dotRadius
        ) {
            Image(decorative: cgTile, scale: 2.0)
                .resizable(resizingMode: .tile)
                .frame(
                    width: viewportSize.width + quantizedStep * 3,
                    height: viewportSize.height + quantizedStep * 3
                )
                .offset(
                    x: phaseX - quantizedStep * 1.5,
                    y: phaseY - quantizedStep * 1.5
                )
                .frame(width: viewportSize.width, height: viewportSize.height, alignment: .topLeading)
                .clipped()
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

        content
            .frame(width: worldW, height: worldH)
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
    let activeTool: MoodboardTool
    let isSpaceKeyPanning: Bool
    @ViewBuilder let overlayBuilder: (BoardNode, BoardRect, CGPoint, CGFloat, CGFloat, Double, Bool, Bool) -> HandleContent

    var body: some View {
        if activeTool == .pen || activeTool == .eraser || activeTool == .pan || isSpaceKeyPanning {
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

                        overlayBuilder(node, worldRect, screenCenter, screenW, screenH, rot, isSelected, isHovered)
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
                    p.addCurve(to: e, control1: c1, control2: c2)
                    context.stroke(
                        p,
                        with: .color(Color.accentColor.opacity(0.85)),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 4])
                    )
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
        if !erasedConnectors.contains(connector.id),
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
                            .font(.system(size: max(9, 11 * min(1.2, zoom)), weight: .medium))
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
                            .frame(width: 14, height: 14)
                            .overlay(
                                Image(systemName: "tag")
                                    .font(.system(size: 7))
                                    .foregroundStyle(.secondary)
                            )
                            .overlay(Circle().strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1))
                    }
                }
                .buttonStyle(.plain)
                .position(midScreen)
                .allowsHitTesting(activeTool == .select || activeTool == .connector)
            }
        }
    }
}

/// Isolated marquee selection box so dragging a selection rectangle never re-evaluates MoodboardCanvasView.body.
struct FreeformMarqueeOverlay: View {
    let interaction: FreeformInteractionState

    var body: some View {
        if let s = interaction.freeformMarqueeStart, let c = interaction.freeformMarqueeCurrent {
            let rect = CGRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(c.x - s.x), height: abs(c.y - s.y))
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
    let onZoomStep: (CGFloat) -> Void
    let onResetZoom: () -> Void
    let onFitBoard: () -> Void

    var body: some View {
        let btnSide: CGFloat = compact ? 22 : 24
        HStack(spacing: compact ? 2 : 4) {
            Button {
                onZoomStep(0.82)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .frame(width: btnSide, height: btnSide)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("缩小")
            .charkleTooltip("缩小", group: "moodboard-dock", edge: .top)

            Button {
                onResetZoom()
            } label: {
                Text("\(Int((camera.zoom * 100).rounded()))%")
                    .font(CanvasSurface.text(.caption, weight: .semibold))
                    .monospacedDigit()
                    .frame(minWidth: compact ? 36 : 42)
            }
            .buttonStyle(.plain)
            .charkleTooltip("重置缩放", group: "moodboard-dock", edge: .top)

            Button {
                onZoomStep(1.22)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .frame(width: btnSide, height: btnSide)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("放大")
            .charkleTooltip("放大", group: "moodboard-dock", edge: .top)

            Rectangle()
                .fill(CanvasSurface.hairline(for: colorScheme))
                .frame(width: 1, height: compact ? 12 : 14)

            Button {
                onFitBoard()
            } label: {
                Image(systemName: "arrow.up.left.and.down.right.magnifyingglass")
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .frame(width: btnSide, height: btnSide)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("适合画布")
            .charkleTooltip("适合画布", group: "moodboard-dock", edge: .top)
        }
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 4 : 5)
        .canvasLiquidGlass(in: Capsule(style: .continuous))
    }
}
