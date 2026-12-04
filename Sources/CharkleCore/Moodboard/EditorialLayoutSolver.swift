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
    /// into crisp spatial alignment while remaining in Freeform mode:
    /// - Preserves 2D spatial reading order (row-band clustering + left-to-right; never touches `editorialOrder`).
    /// - Treats unlocked `.groupFrame` nodes as atomic containers (reflowing their interior unlocked children
    ///   and translating frame + children together, never flattening groups into 60pt strips).
    /// - Treats locked nodes as immovable obstacles and keeps output anchored at original origin (zero drift).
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

        let targetIDSet = Set(targetNodes.map(\.id))

        // 1. Identify unlocked group frames in target set and their enclosed unlocked children.
        let targetGroups = targetNodes.filter {
            if case .groupFrame = $0.kind { return true }
            return false
        }
        var ownedByGroup = Set<UUID>()
        var groupChildrenMap: [UUID: [BoardNode]] = [:]
        for group in targetGroups {
            let memberIDs = Set(BoardGeometry.groupMembers(for: group, in: copy.nodes, includeLocked: false))
            let children = copy.nodes.filter { memberIDs.contains($0.id) && !ownedByGroup.contains($0.id) }
            groupChildrenMap[group.id] = children
            for child in children { ownedByGroup.insert(child.id) }
        }

        // Top-level blocks = unlocked target groupFrames + unlocked target non-grouped nodes
        let topLevelNodes = targetNodes.filter { node in
            if case .groupFrame = node.kind { return true }
            return !ownedByGroup.contains(node.id)
        }
        guard !topLevelNodes.isEmpty else { return copy }

        let anchorOriginX = topLevelNodes.map(\.frame.minX).filter(\.isFinite).min() ?? 40
        let anchorOriginY = topLevelNodes.map(\.frame.minY).filter(\.isFinite).min() ?? 40
        let originalMaxX = topLevelNodes.map(\.frame.maxX).filter(\.isFinite).max() ?? (anchorOriginX + 960)
        let targetSpanW = max(560, min(1440, originalMaxX - anchorOriginX))

        // 2. Spatial row-band sorting (strict weak order, never reads/writes `editorialOrder`)
        func sortSpatially(_ items: [BoardNode]) -> [BoardNode] {
            guard items.count > 1 else { return items }
            let heights = items.map(\.frame.height).filter { $0.isFinite && $0 > 0 }
            let avgH = heights.isEmpty ? 180.0 : (heights.reduce(0, +) / Double(heights.count))
            let yBand = max(48.0, avgH * 0.5)

            // Cluster by sorted minY into deterministic bands so comparison is strictly transitive
            let byY = items.sorted { lhs, rhs in
                if abs(lhs.frame.minY - rhs.frame.minY) > 1e-6 { return lhs.frame.minY < rhs.frame.minY }
                if abs(lhs.frame.minX - rhs.frame.minX) > 1e-6 { return lhs.frame.minX < rhs.frame.minX }
                return compareUUIDLessThan(lhs.id, rhs.id)
            }
            var bands: [[BoardNode]] = []
            for item in byY {
                if var last = bands.last, let bandAnchorY = last.first?.frame.minY,
                   abs(item.frame.minY - bandAnchorY) <= yBand {
                    last.append(item)
                    bands[bands.count - 1] = last
                } else {
                    bands.append([item])
                }
            }
            return bands.flatMap { band in
                band.sorted { lhs, rhs in
                    if abs(lhs.frame.minX - rhs.frame.minX) > 1e-6 { return lhs.frame.minX < rhs.frame.minX }
                    if abs(lhs.frame.minY - rhs.frame.minY) > 1e-6 { return lhs.frame.minY < rhs.frame.minY }
                    return compareUUIDLessThan(lhs.id, rhs.id)
                }
            }
        }

        // 3. Prepare atomic blocks: reflow inside each group frame first so groups never flatten
        struct TidyBlock {
            let rootID: UUID
            let isGroup: Bool
            var width: Double
            var height: Double
            var childLocalFrames: [UUID: BoardRect] // relative to block origin (0, 0)
        }

        let orderedTopLevel = sortSpatially(topLevelNodes)
        let gap = 18.0
        var blocks: [TidyBlock] = []
        blocks.reserveCapacity(orderedTopLevel.count)

        for node in orderedTopLevel {
            if case .groupFrame = node.kind {
                let children = groupChildrenMap[node.id] ?? []
                let groupW = max(320, min(980, node.frame.width.isFinite ? node.frame.width : 480))
                let headerH = 38.0
                let pad = 16.0
                let childSpacing = 12.0

                if children.isEmpty {
                    let groupH = max(180, node.frame.height.isFinite ? node.frame.height : 240)
                    blocks.append(TidyBlock(rootID: node.id, isGroup: true, width: groupW, height: groupH, childLocalFrames: [:]))
                } else {
                    let sortedChildren = sortSpatially(children)
                    let innerW = max(180, groupW - pad * 2)
                    var localChildren: [UUID: BoardRect] = [:]
                    var curX = pad
                    var curY = headerH + pad * 0.75
                    var rowH = 0.0

                    for child in sortedChildren {
                        let cw = max(80, min(innerW, child.frame.width.isFinite ? child.frame.width : 200))
                        let ch = max(60, child.frame.height.isFinite ? child.frame.height : 160)
                        if curX > pad && curX + cw > pad + innerW + 1 {
                            curX = pad
                            curY += rowH + childSpacing
                            rowH = 0
                        }
                        localChildren[child.id] = BoardRect(x: curX, y: curY, width: cw, height: ch)
                        curX += cw + childSpacing
                        rowH = max(rowH, ch)
                    }
                    let totalH = max(180, curY + rowH + pad)
                    blocks.append(TidyBlock(rootID: node.id, isGroup: true, width: groupW, height: totalH, childLocalFrames: localChildren))
                }
            } else {
                let w = max(80, node.frame.width.isFinite ? node.frame.width : 220)
                let h = max(60, node.frame.height.isFinite ? node.frame.height : 160)
                blocks.append(TidyBlock(rootID: node.id, isGroup: false, width: w, height: h, childLocalFrames: [:]))
            }
        }

        // 4. Arrange top-level blocks into clean horizontal rows anchored at (anchorOriginX, anchorOriginY),
        //    stepping clear of locked obstacle bounding boxes.
        let lockedObstacles: [BoardRect] = copy.nodes
            .filter { $0.isLocked && !targetIDSet.contains($0.id) }
            .map { BoardGeometry.rotatedBoundingBox(of: $0) }

        let maxRowW = max(targetSpanW, blocks.map(\.width).max() ?? 560)
        var cursorX = anchorOriginX
        var cursorY = anchorOriginY
        var currentRowH = 0.0
        var finalFrames: [UUID: BoardRect] = [:]

        for block in blocks {
            if cursorX > anchorOriginX && cursorX + block.width > anchorOriginX + maxRowW + 1 {
                cursorX = anchorOriginX
                cursorY += currentRowH + gap
                currentRowH = 0
            }

            var candidate = BoardRect(x: cursorX, y: cursorY, width: block.width, height: block.height)
            // Keep nudging clear if colliding with any immovable locked obstacle
            var guardPasses = 0
            while guardPasses < 16 {
                guard let hit = lockedObstacles.first(where: { BoardGeometry.intersects(candidate, $0, margin: 12) }) else {
                    break
                }
                if cursorX == anchorOriginX {
                    // Try shifting right of obstacle if it fits in row, otherwise drop below obstacle
                    let rightCandidate = BoardRect(x: hit.maxX + gap, y: candidate.y, width: candidate.width, height: candidate.height)
                    if rightCandidate.maxX <= anchorOriginX + maxRowW + 1
                        && !lockedObstacles.contains(where: { BoardGeometry.intersects(rightCandidate, $0, margin: 12) }) {
                        candidate = rightCandidate
                    } else {
                        candidate.x = anchorOriginX
                        candidate.y = hit.maxY + gap
                        cursorY = candidate.y
                        currentRowH = 0
                    }
                } else {
                    cursorX = anchorOriginX
                    cursorY = max(cursorY + currentRowH + gap, hit.maxY + gap)
                    currentRowH = 0
                    candidate.x = cursorX
                    candidate.y = cursorY
                }
                guardPasses += 1
            }

            finalFrames[block.rootID] = candidate
            for (childID, localRect) in block.childLocalFrames {
                finalFrames[childID] = BoardRect(
                    x: candidate.x + localRect.x,
                    y: candidate.y + localRect.y,
                    width: localRect.width,
                    height: localRect.height
                )
            }

            cursorX = candidate.maxX + gap
            currentRowH = max(currentRowH, candidate.height)
        }

        let now = Date()
        for idx in copy.nodes.indices where !copy.nodes[idx].isLocked {
            let id = copy.nodes[idx].id
            if let rect = finalFrames[id], copy.nodes[idx].frame != rect {
                copy.nodes[idx].frame = rect
                copy.nodes[idx].updatedAt = now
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
