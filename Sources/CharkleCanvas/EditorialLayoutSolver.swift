import CharkleCore
import CoreGraphics
import Foundation

/// Output of the deterministic Auto Editorial layout solver.
public nonisolated struct EditorialLayoutResult: Sendable, Equatable {
    public let frames: [UUID: BoardRect]
    public let orderedNodeIDs: [UUID]
    public let contentSize: CGSize
    public let columnWidth: Double
    public let columnCount: Int

    public init(
        frames: [UUID: BoardRect],
        orderedNodeIDs: [UUID],
        contentSize: CGSize,
        columnWidth: Double,
        columnCount: Int
    ) {
        self.frames = frames
        self.orderedNodeIDs = orderedNodeIDs
        self.contentSize = contentSize
        self.columnWidth = columnWidth
        self.columnCount = columnCount
    }
}

/// Deterministic O(N) auto-editorial Bento / Masonry layout solver supporting
/// `.balanced`, `.magazine` (Hero 2× span), and `.compact` editorial styles,
/// plus zero-jump freezing from `.autoEditorial` into `.freeform`.
public nonisolated enum EditorialLayoutSolver {
    public static func solve(
        nodes: [BoardNode],
        config: AutoLayoutConfig,
        containerWidth: Double,
        assetsByID: [UUID: AssetRecord],
        padding: Double = 28
    ) -> EditorialLayoutResult {
        let effectivePadding: Double = switch config.style {
        case .magazine: max(36, padding + 10)
        case .balanced: max(22, padding)
        case .compact: max(12, min(padding, 14))
        }
        let usableWidth = max(320, containerWidth - effectivePadding * 2)
        let styleSpacing: Double = switch config.style {
        case .magazine: max(26, config.spacing + 10)
        case .balanced: max(15, config.spacing)
        case .compact: 6
        }

        let cols: Int = switch config.style {
        case .magazine:
            max(2, min(3, Int((usableWidth + styleSpacing) / 280.0)))
        case .balanced:
            max(3, min(4, Int((usableWidth + styleSpacing) / 220.0)))
        case .compact:
            max(5, min(7, Int((usableWidth + styleSpacing) / 142.0)))
        }

        let colWidth = (usableWidth - styleSpacing * Double(cols - 1)) / Double(cols)
        let sortedNodes = nodes.sorted { lhs, rhs in
            if lhs.editorialOrder != rhs.editorialOrder {
                return lhs.editorialOrder < rhs.editorialOrder
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        var columnHeights = Array(repeating: effectivePadding, count: cols)
        var frames: [UUID: BoardRect] = [:]
        frames.reserveCapacity(sortedNodes.count)

        var heroQuota = config.style == .magazine ? 3 : 0
        var magazineHeroAssigned = false

        for (index, node) in sortedNodes.enumerated() {
            switch node.kind {
            case .groupFrame:
                let maxY = columnHeights.max() ?? effectivePadding
                let headerHeight = max(54.0, min(86.0, node.frame.height > 0 ? node.frame.height : 60.0))
                let rect = BoardRect(x: effectivePadding, y: maxY, width: usableWidth, height: headerHeight)
                frames[node.id] = rect
                let nextY = maxY + headerHeight + styleSpacing
                for c in 0..<cols { columnHeights[c] = nextY }

            case .paletteStrip:
                let maxY = columnHeights.max() ?? effectivePadding
                let stripHeight = config.style == .compact ? 56.0 : 76.0
                let rect = BoardRect(x: effectivePadding, y: maxY, width: usableWidth, height: stripHeight)
                frames[node.id] = rect
                let nextY = maxY + stripHeight + styleSpacing
                for c in 0..<cols { columnHeights[c] = nextY }

            case .note(_, let text, _, let fontSize):
                let col = shortestColumnIndex(in: columnHeights)
                let x = effectivePadding + Double(col) * (colWidth + styleSpacing)
                let y = columnHeights[col]
                let estimatedLines = max(3, min(10, Int(Double(text.count) / 18.0) + 2))
                let height = max(124.0, Double(estimatedLines) * max(18.0, fontSize * 1.45) + 42.0)
                let rect = BoardRect(x: x, y: y, width: colWidth, height: height)
                frames[node.id] = rect
                columnHeights[col] = y + height + styleSpacing

            case .assetRef(let assetID, let crop, let weight, _):
                let aspect = resolvedAspectRatio(for: assetID, crop: crop, assetsByID: assetsByID, style: config.style)
                let wantsHero: Bool
                if config.style == .magazine && cols >= 3 && heroQuota > 0 {
                    if !magazineHeroAssigned && index == 0 {
                        wantsHero = true
                    } else if weight >= 2 {
                        wantsHero = true
                    } else if index > 0 && index % 5 == 0 {
                        wantsHero = true
                    } else {
                        wantsHero = false
                    }
                } else {
                    wantsHero = false
                }

                if wantsHero, let spanStart = bestTwoColumnSpanStart(in: columnHeights) {
                    heroQuota -= 1
                    magazineHeroAssigned = true
                    let spanWidth = colWidth * 2 + styleSpacing
                    let clampedAspect = max(0.85, min(1.85, aspect))
                    let height = spanWidth / clampedAspect
                    let y = max(columnHeights[spanStart], columnHeights[spanStart + 1])
                    let x = effectivePadding + Double(spanStart) * (colWidth + styleSpacing)
                    let rect = BoardRect(x: x, y: y, width: spanWidth, height: height)
                    frames[node.id] = rect
                    let nextY = y + height + styleSpacing
                    columnHeights[spanStart] = nextY
                    columnHeights[spanStart + 1] = nextY
                } else {
                    let col = shortestColumnIndex(in: columnHeights)
                    let x = effectivePadding + Double(col) * (colWidth + styleSpacing)
                    let y = columnHeights[col]
                    let height = colWidth / aspect
                    let rect = BoardRect(x: x, y: y, width: colWidth, height: height)
                    frames[node.id] = rect
                    columnHeights[col] = y + height + styleSpacing
                }
            }
        }

        let maxHeight = (columnHeights.max() ?? effectivePadding) + effectivePadding + 88.0
        return EditorialLayoutResult(
            frames: frames,
            orderedNodeIDs: sortedNodes.map(\.id),
            contentSize: CGSize(width: containerWidth, height: max(480, maxHeight)),
            columnWidth: colWidth,
            columnCount: cols
        )
    }

    @inline(__always)
    private static func compareUUIDLessThan(_ lhs: UUID, _ rhs: UUID) -> Bool {
        let a = lhs.uuid
        let b = rhs.uuid
        if a.0 != b.0 { return a.0 < b.0 }
        if a.1 != b.1 { return a.1 < b.1 }
        if a.2 != b.2 { return a.2 < b.2 }
        if a.3 != b.3 { return a.3 < b.3 }
        if a.4 != b.4 { return a.4 < b.4 }
        if a.5 != b.5 { return a.5 < b.5 }
        if a.6 != b.6 { return a.6 < b.6 }
        if a.7 != b.7 { return a.7 < b.7 }
        if a.8 != b.8 { return a.8 < b.8 }
        if a.9 != b.9 { return a.9 < b.9 }
        if a.10 != b.10 { return a.10 < b.10 }
        if a.11 != b.11 { return a.11 < b.11 }
        if a.12 != b.12 { return a.12 < b.12 }
        if a.13 != b.13 { return a.13 < b.13 }
        if a.14 != b.14 { return a.14 < b.14 }
        return a.15 < b.15
    }

    /// Precomputed sorted node IDs and resolved aspect ratios for a group frame resize session,
    /// eliminating per-frame sorting and `assetsByID` dictionary lookups during 120Hz live drags.
    public nonisolated struct GroupReflowPlan: Sendable {
        public let orderedIDs: [UUID]
        public let ratios: [Double]
        public let totalRatio: Double

        public var isEmpty: Bool { orderedIDs.isEmpty }

        public func reflow(
            in groupRect: BoardRect,
            headerHeight: Double = 38,
            padding: Double = 12,
            spacing: Double = 10
        ) -> [UUID: BoardRect] {
            let n = orderedIDs.count
            guard n > 0 else { return [:] }
            let innerX = groupRect.x + padding
            let innerY = groupRect.y + headerHeight + padding * 0.6
            let innerW = max(80, groupRect.width - padding * 2)
            let innerH = max(60, groupRect.height - headerHeight - padding * 1.6)

            let maxRows = min(n, 16)
            var rowStarts = [Int](repeating: 0, count: maxRows)
            var rowEnds = [Int](repeating: 0, count: maxRows)
            var rowRatioSums = [Double](repeating: 0, count: maxRows)
            var naturalRowHeights = [Double](repeating: 0, count: maxRows)

            var bestRowStarts = [Int](repeating: 0, count: maxRows)
            var bestRowEnds = [Int](repeating: 0, count: maxRows)
            var bestRowRatioSums = [Double](repeating: 0, count: maxRows)
            var bestNaturalRowHeights = [Double](repeating: 0, count: maxRows)
            var bestActualRows = 0
            var bestVerticalScale = 1.0
            var bestScore = -Double.greatestFiniteMagnitude
            let rightLimit = innerX + innerW
            let bottomLimit = innerY + innerH

            for rowCount in 1...maxRows {
                let totalGapsY = spacing * Double(rowCount - 1)
                let availH = max(32, innerH - totalGapsY)
                let targetRowRatio = totalRatio / Double(rowCount)

                var actualRows = 0
                var currentStart = 0
                var currentSum = 0.0
                for idx in 0..<n {
                    currentSum += ratios[idx]
                    let remainingRows = rowCount - actualRows - 1
                    let remainingItems = n - idx - 1
                    if remainingRows > 0 && (remainingItems == remainingRows || currentSum >= targetRowRatio * 0.88) {
                        rowStarts[actualRows] = currentStart
                        rowEnds[actualRows] = idx + 1
                        rowRatioSums[actualRows] = currentSum
                        actualRows += 1
                        currentStart = idx + 1
                        currentSum = 0
                    }
                }
                if currentStart < n {
                    rowStarts[actualRows] = currentStart
                    rowEnds[actualRows] = n
                    rowRatioSums[actualRows] = currentSum
                    actualRows += 1
                }

                var sumNaturalH = 0.0
                for r in 0..<actualRows {
                    let count = rowEnds[r] - rowStarts[r]
                    let gapsX = spacing * Double(max(0, count - 1))
                    let rowH = max(24, (innerW - gapsX) / max(0.1, rowRatioSums[r]))
                    naturalRowHeights[r] = rowH
                    sumNaturalH += rowH
                }

                let verticalScale = sumNaturalH > availH ? (availH / sumNaturalH) : 1.0
                var totalPaintedArea = 0.0
                var overflowPenalty = 0.0
                var cursorY = innerY

                for r in 0..<actualRows {
                    let start = rowStarts[r]
                    let end = rowEnds[r]
                    let count = end - start
                    let rowH = max(20, naturalRowHeights[r] * verticalScale)
                    let gapsX = spacing * Double(max(0, count - 1))
                    let rawRowW = rowRatioSums[r] * rowH + gapsX
                    let horizScale = rawRowW > innerW ? ((innerW - gapsX) / max(1, rawRowW - gapsX)) : 1.0
                    let effectiveH = max(20, rowH * horizScale)

                    var cursorX = innerX
                    let maxY = cursorY + effectiveH
                    for itemIdx in start..<end {
                        let w = max(20, ratios[itemIdx] * effectiveH)
                        let maxX = cursorX + w
                        totalPaintedArea += w * effectiveH
                        if maxX > rightLimit + 1 {
                            overflowPenalty += (maxX - rightLimit) * effectiveH * 4
                        }
                        if maxY > bottomLimit + 1 {
                            overflowPenalty += (maxY - bottomLimit) * w * 4
                        }
                        cursorX = maxX + spacing
                    }
                    cursorY = maxY + spacing
                }

                let score = totalPaintedArea - overflowPenalty
                if score > bestScore {
                    bestScore = score
                    bestActualRows = actualRows
                    bestVerticalScale = verticalScale
                    for r in 0..<actualRows {
                        bestRowStarts[r] = rowStarts[r]
                        bestRowEnds[r] = rowEnds[r]
                        bestRowRatioSums[r] = rowRatioSums[r]
                        bestNaturalRowHeights[r] = naturalRowHeights[r]
                    }
                }
            }

            var rawFrames = [BoardRect](repeating: BoardRect(x: 0, y: 0, width: 0, height: 0), count: n)
            var maxChildX = -Double.greatestFiniteMagnitude
            var maxChildY = -Double.greatestFiniteMagnitude
            var cursorY = innerY
            for r in 0..<bestActualRows {
                let start = bestRowStarts[r]
                let end = bestRowEnds[r]
                let count = end - start
                let rowH = max(20, bestNaturalRowHeights[r] * bestVerticalScale)
                let gapsX = spacing * Double(max(0, count - 1))
                let rawRowW = bestRowRatioSums[r] * rowH + gapsX
                let horizScale = rawRowW > innerW ? ((innerW - gapsX) / max(1, rawRowW - gapsX)) : 1.0
                let effectiveH = max(20, rowH * horizScale)

                var cursorX = innerX
                let rowMaxY = cursorY + effectiveH
                if rowMaxY > maxChildY { maxChildY = rowMaxY }
                for itemIdx in start..<end {
                    let w = max(20, ratios[itemIdx] * effectiveH)
                    let rect = BoardRect(x: cursorX, y: cursorY, width: w, height: effectiveH)
                    rawFrames[itemIdx] = rect
                    if rect.maxX > maxChildX { maxChildX = rect.maxX }
                    cursorX += w + spacing
                }
                cursorY = rowMaxY + spacing
            }

            let usedW = max(1, maxChildX - innerX)
            let usedH = max(1, maxChildY - innerY)
            let fitScale = min(1.0, min(innerW / usedW, innerH / usedH))

            var result: [UUID: BoardRect] = Dictionary(minimumCapacity: n)
            if fitScale < 0.999 {
                for i in 0..<n {
                    let rect = rawFrames[i]
                    result[orderedIDs[i]] = BoardRect(
                        x: innerX + (rect.x - innerX) * fitScale,
                        y: innerY + (rect.y - innerY) * fitScale,
                        width: max(8, rect.width * fitScale),
                        height: max(8, rect.height * fitScale)
                    )
                }
            } else {
                for i in 0..<n {
                    result[orderedIDs[i]] = rawFrames[i]
                }
            }
            return result
        }
    }

    public static func prepareGroupReflowPlan(
        childNodes: [BoardNode],
        assetsByID: [UUID: AssetRecord]
    ) -> GroupReflowPlan {
        guard !childNodes.isEmpty else {
            return GroupReflowPlan(orderedIDs: [], ratios: [], totalRatio: 0)
        }
        // Bucketed row/column ordering guarantees a strict weak ordering (transitive, cycle-free).
        let ordered = childNodes.sorted { lhs, rhs in
            let lRow = lhs.frame.minY.isFinite ? Int((lhs.frame.minY / 24.0).rounded()) : 0
            let rRow = rhs.frame.minY.isFinite ? Int((rhs.frame.minY / 24.0).rounded()) : 0
            if lRow != rRow { return lRow < rRow }
            let lCol = lhs.frame.minX.isFinite ? Int((lhs.frame.minX / 12.0).rounded()) : 0
            let rCol = rhs.frame.minX.isFinite ? Int((rhs.frame.minX / 12.0).rounded()) : 0
            if lCol != rCol { return lCol < rCol }
            if lhs.editorialOrder != rhs.editorialOrder { return lhs.editorialOrder < rhs.editorialOrder }
            return compareUUIDLessThan(lhs.id, rhs.id)
        }

        let n = ordered.count
        var orderedIDs: [UUID] = []
        orderedIDs.reserveCapacity(n)
        var ratios = [Double](repeating: 1.0, count: n)
        var totalRatio = 0.0
        for i in 0..<n {
            let node = ordered[i]
            orderedIDs.append(node.id)
            let ratio: Double
            switch node.kind {
            case .assetRef(let assetID, let crop, _, _):
                ratio = resolvedAspectRatio(for: assetID, crop: crop, assetsByID: assetsByID, style: .balanced)
            default:
                let raw = (node.frame.width.isFinite && node.frame.height.isFinite && node.frame.height > 0)
                    ? (node.frame.width / max(1, node.frame.height))
                    : 1.25
                ratio = max(0.65, min(2.2, raw))
            }
            ratios[i] = ratio
            totalRatio += ratio
        }
        return GroupReflowPlan(orderedIDs: orderedIDs, ratios: ratios, totalRatio: totalRatio)
    }

    /// Smart Auto-Layout Frame reflow: packs all enclosed nodes cleanly inside `groupRect`
    /// using justified rows and proportionally scales them so every child stays strictly within
    /// the resized frame bounds in real time.
    public static func reflowNodesInsideGroupFrame(
        groupRect: BoardRect,
        childNodes: [BoardNode],
        assetsByID: [UUID: AssetRecord],
        headerHeight: Double = 38,
        padding: Double = 12,
        spacing: Double = 10
    ) -> [UUID: BoardRect] {
        prepareGroupReflowPlan(childNodes: childNodes, assetsByID: assetsByID).reflow(
            in: groupRect,
            headerHeight: headerHeight,
            padding: padding,
            spacing: spacing
        )
    }

    /// Freezes the exact computed Auto Editorial visual frames directly into every node's `frame`
    /// and switches the document to `.freeform` so nothing visually jumps!
    public static func freezeIntoFreeform(
        document: MoodboardDocument,
        containerWidth: Double,
        assetsByID: [UUID: AssetRecord]
    ) -> MoodboardDocument {
        var copy = document
        let config: AutoLayoutConfig = switch document.mode {
        case .autoEditorial(let cfg): cfg
        case .freeform: AutoLayoutConfig()
        }
        let solved = solve(
            nodes: document.nodes,
            config: config,
            containerWidth: containerWidth,
            assetsByID: assetsByID
        )
        for idx in copy.nodes.indices {
            let id = copy.nodes[idx].id
            if let rect = solved.frames[id] {
                copy.nodes[idx].frame = rect
            }
        }
        copy.mode = .freeform
        copy.viewportZoom = 1.0
        copy.viewportCenter = BoardPoint(
            x: solved.contentSize.width * 0.5,
            y: min(solved.contentSize.height * 0.5, 420)
        )
        return copy
    }

    /// Re-tidies either the selected unlocked nodes (around their bounding box origin) or all unlocked nodes
    /// into crisp editorial alignment while remaining in Freeform mode (zero cumulative drift).
    public static func tidyNodesInFreeform(
        document: MoodboardDocument,
        selectedNodeIDs: Set<UUID>,
        assetsByID: [UUID: AssetRecord]
    ) -> MoodboardDocument {
        var copy = document
        let unlockedSelection = copy.nodes.filter { selectedNodeIDs.contains($0.id) && !$0.isLocked }
        let targetNodes: [BoardNode] = selectedNodeIDs.count >= 2
            ? unlockedSelection
            : copy.nodes.filter { !$0.isLocked }
        guard !targetNodes.isEmpty else { return copy }

        let minX = targetNodes.map(\.frame.minX).filter(\.isFinite).min() ?? 40
        let minY = targetNodes.map(\.frame.minY).filter(\.isFinite).min() ?? 40
        let maxX = targetNodes.map(\.frame.maxX).filter(\.isFinite).max() ?? 1080
        let width = max(760, min(1440, maxX - minX + 56))

        let solved = solve(
            nodes: targetNodes,
            config: AutoLayoutConfig(columns: 4, spacing: 16, style: .balanced),
            containerWidth: width,
            assetsByID: assetsByID,
            padding: 0
        )

        let solvedOriginX = solved.frames.values.map(\.minX).min() ?? 0
        let solvedOriginY = solved.frames.values.map(\.minY).min() ?? 0

        for idx in copy.nodes.indices where !copy.nodes[idx].isLocked {
            let id = copy.nodes[idx].id
            if let rect = solved.frames[id] {
                copy.nodes[idx].frame = BoardRect(
                    x: minX + (rect.x - solvedOriginX),
                    y: minY + (rect.y - solvedOriginY),
                    width: rect.width,
                    height: rect.height
                )
            }
        }
        return copy
    }

    private static func resolvedAspectRatio(
        for assetID: UUID,
        crop: NormalizedCropRect?,
        assetsByID: [UUID: AssetRecord],
        style: EditorialStyle
    ) -> Double {
        let rawRatio = assetsByID[assetID]?.aspectRatio ?? 1.25
        var ratio = (rawRatio.isFinite && rawRatio > 0) ? rawRatio : 1.25
        if let crop, crop.width.isFinite, crop.height.isFinite, crop.width > 0.05, crop.height > 0.05 {
            ratio = ratio * (crop.width / crop.height)
        }
        guard ratio.isFinite && ratio > 0 else { return 1.25 }
        switch style {
        case .compact:
            return max(0.80, min(1.32, ratio))
        case .magazine:
            return max(0.56, min(2.15, ratio))
        case .balanced:
            return max(0.64, min(1.85, ratio))
        }
    }

    private static func shortestColumnIndex(in heights: [Double]) -> Int {
        var bestIdx = 0
        var bestVal = heights[0]
        for i in 1..<heights.count {
            if heights[i] < bestVal - 1.0 {
                bestVal = heights[i]
                bestIdx = i
            }
        }
        return bestIdx
    }

    private static func bestTwoColumnSpanStart(in heights: [Double]) -> Int? {
        guard heights.count >= 2 else { return nil }
        var bestStart = 0
        var bestMax = max(heights[0], heights[1])
        for i in 1..<(heights.count - 1) {
            let pairMax = max(heights[i], heights[i + 1])
            if pairMax < bestMax - 1.0 {
                bestMax = pairMax
                bestStart = i
            }
        }
        return bestStart
    }
}
