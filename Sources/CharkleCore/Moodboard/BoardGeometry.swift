import CoreGraphics
import Foundation

/// Pure value-type size in moodboard world coordinates.
public nonisolated struct BoardSize: Hashable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

public nonisolated enum BoardAlignment: String, Hashable, Sendable, CaseIterable {
    case left
    case centerX
    case right
    case top
    case centerY
    case bottom
}

public nonisolated enum BoardAxis: String, Hashable, Sendable, CaseIterable {
    case horizontal
    case vertical
}

public nonisolated enum BoardLayerMove: String, Hashable, Sendable, CaseIterable {
    case front
    case forward
    case backward
    case back
}

/// Shared pure geometry helpers for rotated bounding boxes, group membership,
/// content extents (including ink strokes), and non-overlapping cluster placement.
public nonisolated enum BoardGeometry {
    public static func rotatedCorners(of rect: BoardRect, degrees: Double) -> [BoardPoint] {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let raw: [CGPoint] = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY)
        ]
        return raw.map { corner in
            let rotated = ConnectorGeometry.rotatedPoint(corner, around: center, degrees: degrees)
            return BoardPoint(x: Double(rotated.x), y: Double(rotated.y))
        }
    }

    public static func rotatedBoundingBox(of rect: BoardRect, degrees: Double) -> BoardRect {
        guard rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite else {
            return BoardRect(x: 0, y: 0, width: 0, height: 0)
        }
        guard degrees.isFinite, abs(degrees) > 0.0001 else {
            return rect
        }
        let corners = rotatedCorners(of: rect, degrees: degrees)
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        for pt in corners {
            if pt.x < minX { minX = pt.x }
            if pt.y < minY { minY = pt.y }
            if pt.x > maxX { maxX = pt.x }
            if pt.y > maxY { maxY = pt.y }
        }
        return BoardRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    public static func rotatedBoundingBox(of node: BoardNode) -> BoardRect {
        rotatedBoundingBox(of: node.frame, degrees: node.rotationDegrees)
    }

    public static func unionBoundingBox(of nodes: some Sequence<BoardNode>) -> BoardRect? {
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        var found = false

        for node in nodes {
            guard node.frame.x.isFinite, node.frame.y.isFinite,
                  node.frame.width.isFinite, node.frame.height.isFinite else { continue }
            let box = rotatedBoundingBox(of: node)
            if box.minX < minX { minX = box.minX }
            if box.minY < minY { minY = box.minY }
            if box.maxX > maxX { maxX = box.maxX }
            if box.maxY > maxY { maxY = box.maxY }
            found = true
        }
        guard found else { return nil }
        return BoardRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    public static func unionBoundingBox(of rects: some Sequence<BoardRect>) -> BoardRect? {
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        var found = false

        for rect in rects {
            guard rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite else { continue }
            if rect.minX < minX { minX = rect.minX }
            if rect.minY < minY { minY = rect.minY }
            if rect.maxX > maxX { maxX = rect.maxX }
            if rect.maxY > maxY { maxY = rect.maxY }
            found = true
        }
        guard found else { return nil }
        return BoardRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    public static func strokeBoundingBox(of stroke: InkStroke) -> BoardRect? {
        guard !stroke.points.isEmpty else { return nil }
        let pad = max(2.0, stroke.lineWidth * 0.5)
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        var found = false
        for pt in stroke.points where pt.x.isFinite && pt.y.isFinite {
            if pt.x < minX { minX = pt.x }
            if pt.y < minY { minY = pt.y }
            if pt.x > maxX { maxX = pt.x }
            if pt.y > maxY { maxY = pt.y }
            found = true
        }
        guard found else { return nil }
        return BoardRect(
            x: minX - pad,
            y: minY - pad,
            width: max(0, maxX - minX) + pad * 2,
            height: max(0, maxY - minY) + pad * 2
        )
    }

    /// Full document visual extents including rotated nodes AND freehand ink strokes.
    public static func contentBoundingBox(of document: MoodboardDocument) -> BoardRect? {
        var rects: [BoardRect] = []
        rects.reserveCapacity(document.nodes.count + document.inkStrokes.count)
        for node in document.nodes {
            guard node.frame.x.isFinite, node.frame.y.isFinite,
                  node.frame.width.isFinite, node.frame.height.isFinite else { continue }
            rects.append(rotatedBoundingBox(of: node))
        }
        for stroke in document.inkStrokes {
            if let box = strokeBoundingBox(of: stroke) {
                rects.append(box)
            }
        }
        return unionBoundingBox(of: rects)
    }

    /// Single source of truth for geometric group-frame membership.
    /// Non-group nodes whose frame centers fall inside the (possibly rotated) group frame belong to it.
    public static func groupMembers(
        for group: BoardNode,
        in nodes: [BoardNode],
        includeLocked: Bool = false
    ) -> [UUID] {
        guard case .groupFrame = group.kind else { return [] }
        return nodes.compactMap { other -> UUID? in
            guard other.id != group.id else { return nil }
            if !includeLocked && other.isLocked { return nil }
            if case .groupFrame = other.kind { return nil }
            let center = CGPoint(x: other.frame.midX, y: other.frame.midY)
            let groupRect = CGRect(x: group.frame.x, y: group.frame.y, width: group.frame.width, height: group.frame.height)
            guard ConnectorGeometry.containsPoint(
                center,
                in: groupRect,
                rotationDegrees: group.rotationDegrees
            ) else { return nil }
            return other.id
        }
    }

    public static func intersects(_ a: BoardRect, _ b: BoardRect, margin: Double = 0) -> Bool {
        !(a.maxX + margin <= b.minX
            || b.maxX + margin <= a.minX
            || a.maxY + margin <= b.minY
            || b.maxY + margin <= a.minY)
    }

    /// Arranges one or more newly inserted items around `center` in a natural aspect-preserving
    /// cluster while avoiding overlap with `occupied` rectangles.
    public static func dealFrames(
        sizes: [BoardSize],
        around center: BoardPoint,
        avoiding occupied: [BoardRect],
        gap: Double = 24
    ) -> [BoardRect] {
        guard !sizes.isEmpty else { return [] }
        let safeSizes = sizes.map { s in
            BoardSize(
                width: (s.width.isFinite && s.width > 16) ? s.width : 240,
                height: (s.height.isFinite && s.height > 16) ? s.height : 180
            )
        }
        let safeCenter = BoardPoint(
            x: center.x.isFinite ? center.x : 540,
            y: center.y.isFinite ? center.y : 360
        )

        // Step 1: Lay out items in balanced rows around origin (0, 0)
        let localRects: [BoardRect]
        if safeSizes.count == 1 {
            let s = safeSizes[0]
            localRects = [BoardRect(x: -s.width * 0.5, y: -s.height * 0.5, width: s.width, height: s.height)]
        } else {
            let totalArea = safeSizes.reduce(0.0) { $0 + $1.width * $1.height }
            let maxItemW = safeSizes.map(\.width).max() ?? 260
            let targetRowW = max(maxItemW, min(1080, max(540, sqrt(totalArea) * 1.42)))

            var rows: [[(index: Int, size: BoardSize)]] = []
            var currentRow: [(index: Int, size: BoardSize)] = []
            var currentW = 0.0
            for (idx, s) in safeSizes.enumerated() {
                let needed = currentRow.isEmpty ? s.width : (currentW + gap + s.width)
                if !currentRow.isEmpty && needed > targetRowW {
                    rows.append(currentRow)
                    currentRow = [(idx, s)]
                    currentW = s.width
                } else {
                    currentRow.append((idx, s))
                    currentW = needed
                }
            }
            if !currentRow.isEmpty {
                rows.append(currentRow)
            }

            var placed = Array(repeating: BoardRect(x: 0, y: 0, width: 0, height: 0), count: safeSizes.count)
            var cursorY = 0.0
            for row in rows {
                let rowW = row.reduce(0.0) { $0 + $1.size.width } + gap * Double(max(0, row.count - 1))
                let rowH = row.map(\.size.height).max() ?? 180
                var cursorX = -rowW * 0.5
                for entry in row {
                    let yOffset = (rowH - entry.size.height) * 0.5
                    placed[entry.index] = BoardRect(
                        x: cursorX,
                        y: cursorY + yOffset,
                        width: entry.size.width,
                        height: entry.size.height
                    )
                    cursorX += entry.size.width + gap
                }
                cursorY += rowH + gap
            }
            if let bounds = unionBoundingBox(of: placed) {
                let cx = bounds.midX
                let cy = bounds.midY
                localRects = placed.map {
                    BoardRect(x: $0.x - cx, y: $0.y - cy, width: $0.width, height: $0.height)
                }
            } else {
                localRects = placed
            }
        }

        // Step 2: Position cluster centered at `safeCenter` and resolve collision against `occupied`
        func translate(_ rects: [BoardRect], dx: Double, dy: Double) -> [BoardRect] {
            rects.map { BoardRect(x: $0.x + dx, y: $0.y + dy, width: $0.width, height: $0.height) }
        }

        let initial = translate(localRects, dx: safeCenter.x, dy: safeCenter.y)
        guard !occupied.isEmpty, let clusterBox = unionBoundingBox(of: initial) else {
            return initial
        }

        func isClear(_ candidate: BoardRect) -> Bool {
            for occ in occupied {
                if intersects(candidate, occ, margin: max(8, gap * 0.5)) {
                    return false
                }
            }
            return true
        }

        if isClear(clusterBox) {
            return initial
        }

        // Gather occupied bounding box around colliding neighbors first
        let colliding = occupied.filter { intersects(clusterBox, $0, margin: gap) }
        var candidateOffsets: [(Double, Double)] = []
        if let blocker = unionBoundingBox(of: colliding) {
            // Try placing neatly right, below, left, above the colliding cluster
            candidateOffsets.append((blocker.maxX + gap - clusterBox.minX, 0))
            candidateOffsets.append((0, blocker.maxY + gap - clusterBox.minY))
            candidateOffsets.append((blocker.minX - gap - clusterBox.maxX, 0))
            candidateOffsets.append((0, blocker.minY - gap - clusterBox.maxY))
        }

        // Outward spiral fallback around center
        let stepX = max(120, clusterBox.width * 0.6 + gap)
        let stepY = max(120, clusterBox.height * 0.6 + gap)
        for ring in 1...6 {
            let r = Double(ring)
            candidateOffsets.append((r * stepX, 0))
            candidateOffsets.append((0, r * stepY))
            candidateOffsets.append((-r * stepX, 0))
            candidateOffsets.append((0, -r * stepY))
            candidateOffsets.append((r * stepX, r * stepY))
            candidateOffsets.append((-r * stepX, r * stepY))
            candidateOffsets.append((r * stepX, -r * stepY))
            candidateOffsets.append((-r * stepX, -r * stepY))
        }

        // Prefer the nearest clear position to the desired center
        let sortedCandidates = candidateOffsets.sorted { a, b in
            (a.0 * a.0 + a.1 * a.1) < (b.0 * b.0 + b.1 * b.1)
        }
        for (dx, dy) in sortedCandidates {
            let shiftedBox = BoardRect(
                x: clusterBox.x + dx,
                y: clusterBox.y + dy,
                width: clusterBox.width,
                height: clusterBox.height
            )
            if isClear(shiftedBox) {
                return translate(initial, dx: dx, dy: dy)
            }
        }

        // Final fallback: place cleanly below all occupied content
        if let allBounds = unionBoundingBox(of: occupied) {
            let dy = allBounds.maxY + gap - clusterBox.minY
            return translate(initial, dx: 0, dy: dy)
        }
        return initial
    }
}
