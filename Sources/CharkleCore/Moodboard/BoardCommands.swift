import Foundation

/// Clipboard-only interchange payload for full-fidelity moodboard copy/paste
/// (preserving all 4 node kinds, crops, rotations, flips, styles, and internal connectors).
/// Never persisted inside `MoodboardDocument`.
public nonisolated struct BoardFragment: Codable, Equatable, Sendable {
    public var nodes: [BoardNode]
    public var connectors: [BoardConnector]

    public static let pasteboardTypeIdentifier = "com.charkle.board-fragment"

    public init(nodes: [BoardNode], connectors: [BoardConnector]) {
        self.nodes = nodes
        self.connectors = connectors
    }

    public var isEmpty: Bool { nodes.isEmpty }

    public func encodeData() -> Data? {
        try? JSONEncoder().encode(self)
    }

    public static func decodeData(_ data: Data) -> BoardFragment? {
        try? JSONDecoder().decode(BoardFragment.self, from: data)
    }
}

/// Pure, deterministic moodboard command layer shared across Core, Canvas, and App.
/// Every command respects `isLocked`, avoids modifying untouched nodes' `updatedAt`,
/// and never introduces persisted schema changes.
public nonisolated enum BoardCommands {

    // MARK: - Selection Expansion Helpers

    private static func isGroupFrame(_ node: BoardNode) -> Bool {
        if case .groupFrame = node.kind { return true }
        return false
    }

    /// Expands a set of selected node IDs to include unlocked members enclosed by any
    /// selected unlocked group frame so moving/scaling/aligning a group keeps its contents intact.
    private static func expandedMovableIDs(
        for selectedIDs: Set<UUID>,
        in nodes: [BoardNode]
    ) -> Set<UUID> {
        var result = Set<UUID>()
        for node in nodes where selectedIDs.contains(node.id) && !node.isLocked {
            result.insert(node.id)
            if isGroupFrame(node) {
                for memberID in BoardGeometry.groupMembers(for: node, in: nodes, includeLocked: false) {
                    result.insert(memberID)
                }
            }
        }
        return result
    }

    /// Top-level selected units: removes children that are already enclosed inside a selected group frame
    /// so align/distribute treats the group + its members as one cohesive unit.
    private static func topLevelSelectionUnits(
        for selectedIDs: Set<UUID>,
        in nodes: [BoardNode]
    ) -> [(root: BoardNode, memberIDs: Set<UUID>)] {
        let selectedGroups = nodes.filter { selectedIDs.contains($0.id) && isGroupFrame($0) }
        var coveredBySelectedGroup = Set<UUID>()
        var groupChildrenMap: [UUID: Set<UUID>] = [:]
        for group in selectedGroups {
            let members = Set(BoardGeometry.groupMembers(for: group, in: nodes, includeLocked: false))
            groupChildrenMap[group.id] = members
            coveredBySelectedGroup.formUnion(members)
        }

        var units: [(root: BoardNode, memberIDs: Set<UUID>)] = []
        for node in nodes where selectedIDs.contains(node.id) {
            if !isGroupFrame(node) && coveredBySelectedGroup.contains(node.id) {
                continue
            }
            let members = isGroupFrame(node) ? (groupChildrenMap[node.id] ?? []) : []
            units.append((root: node, memberIDs: members))
        }
        return units
    }

    // MARK: - Align & Distribute

    public static func align(
        _ document: MoodboardDocument,
        ids: Set<UUID>,
        to alignment: BoardAlignment,
        now: Date = Date()
    ) -> MoodboardDocument {
        let units = topLevelSelectionUnits(for: ids, in: document.nodes)
        guard units.count >= 2 else { return document }

        let unitBoxes = units.map { BoardGeometry.rotatedBoundingBox(of: $0.root) }
        guard let refBounds = BoardGeometry.unionBoundingBox(of: unitBoxes) else { return document }

        var deltas: [UUID: (dx: Double, dy: Double)] = [:]
        for (unit, box) in zip(units, unitBoxes) {
            guard !unit.root.isLocked else { continue }
            var dx = 0.0
            var dy = 0.0
            switch alignment {
            case .left:
                dx = refBounds.minX - box.minX
            case .centerX:
                dx = refBounds.midX - box.midX
            case .right:
                dx = refBounds.maxX - box.maxX
            case .top:
                dy = refBounds.minY - box.minY
            case .centerY:
                dy = refBounds.midY - box.midY
            case .bottom:
                dy = refBounds.maxY - box.maxY
            }
            guard abs(dx) > 1e-6 || abs(dy) > 1e-6 else { continue }
            deltas[unit.root.id] = (dx, dy)
            for memberID in unit.memberIDs {
                deltas[memberID] = (dx, dy)
            }
        }

        guard !deltas.isEmpty else { return document }
        var next = document
        for idx in next.nodes.indices {
            guard let delta = deltas[next.nodes[idx].id], !next.nodes[idx].isLocked else { continue }
            next.nodes[idx].frame.x += delta.dx
            next.nodes[idx].frame.y += delta.dy
            next.nodes[idx].updatedAt = now
        }
        return next
    }

    public static func distribute(
        _ document: MoodboardDocument,
        ids: Set<UUID>,
        axis: BoardAxis,
        now: Date = Date()
    ) -> MoodboardDocument {
        let units = topLevelSelectionUnits(for: ids, in: document.nodes)
        guard units.count >= 3 else { return document }

        let indexed = units.map { (unit: $0, box: BoardGeometry.rotatedBoundingBox(of: $0.root)) }
            .sorted { lhs, rhs in
                let la = axis == .horizontal ? lhs.box.minX : lhs.box.minY
                let ra = axis == .horizontal ? rhs.box.minX : rhs.box.minY
                if abs(la - ra) > 1e-6 { return la < ra }
                return lhs.unit.root.id.uuidString < rhs.unit.root.id.uuidString
            }

        guard let first = indexed.first, let last = indexed.last else { return document }
        let totalSpan: Double
        let totalSize: Double
        switch axis {
        case .horizontal:
            totalSpan = last.box.maxX - first.box.minX
            totalSize = indexed.reduce(0.0) { $0 + $1.box.width }
        case .vertical:
            totalSpan = last.box.maxY - first.box.minY
            totalSize = indexed.reduce(0.0) { $0 + $1.box.height }
        }
        let gap = (totalSpan - totalSize) / Double(indexed.count - 1)

        var cursor = (axis == .horizontal ? first.box.maxX : first.box.maxY) + gap
        var deltas: [UUID: (dx: Double, dy: Double)] = [:]

        for entry in indexed.dropFirst().dropLast() {
            let size = axis == .horizontal ? entry.box.width : entry.box.height
            if !entry.unit.root.isLocked {
                let currentStart = axis == .horizontal ? entry.box.minX : entry.box.minY
                let shift = cursor - currentStart
                if abs(shift) > 1e-6 {
                    let delta = axis == .horizontal ? (shift, 0.0) : (0.0, shift)
                    deltas[entry.unit.root.id] = delta
                    for memberID in entry.unit.memberIDs {
                        deltas[memberID] = delta
                    }
                }
            }
            cursor += size + gap
        }

        guard !deltas.isEmpty else { return document }
        var next = document
        for idx in next.nodes.indices {
            guard let delta = deltas[next.nodes[idx].id], !next.nodes[idx].isLocked else { continue }
            next.nodes[idx].frame.x += delta.dx
            next.nodes[idx].frame.y += delta.dy
            next.nodes[idx].updatedAt = now
        }
        return next
    }

    // MARK: - Layer Order (Z-Index, Minimal Sync Churn)

    /// Adjusts `zIndex` within the node's visual stratum (group frames vs non-group cards),
    /// mutating only the minimal affected nodes' `updatedAt` timestamps.
    public static func moveLayer(
        _ document: MoodboardDocument,
        ids: Set<UUID>,
        _ move: BoardLayerMove,
        now: Date = Date()
    ) -> MoodboardDocument {
        let unlockedTargets = document.nodes.filter { ids.contains($0.id) && !$0.isLocked }
        guard !unlockedTargets.isEmpty else { return document }

        var next = document
        var changedIDs = Set<UUID>()

        func applyForStratum(isGroup: Bool) {
            let stratumIndices = next.nodes.indices.filter { isGroupFrame(next.nodes[$0]) == isGroup }
                .sorted { lhs, rhs in
                    let a = next.nodes[lhs]
                    let b = next.nodes[rhs]
                    if a.zIndex != b.zIndex { return a.zIndex < b.zIndex }
                    return a.id.uuidString < b.id.uuidString
                }
            guard stratumIndices.count >= 2 else { return }

            let targetIndices = stratumIndices.filter { ids.contains(next.nodes[$0].id) && !next.nodes[$0].isLocked }
            guard !targetIndices.isEmpty else { return }

            switch move {
            case .front:
                let nonTargetMax = stratumIndices
                    .filter { !ids.contains(next.nodes[$0].id) || next.nodes[$0].isLocked }
                    .map { next.nodes[$0].zIndex }
                    .max()
                guard let baseMax = nonTargetMax else { return }
                var nextZ = baseMax + 1
                // Skip if all targets are already strictly above all non-targets in order
                let alreadyFront = targetIndices.allSatisfy { next.nodes[$0].zIndex > baseMax }
                guard !alreadyFront else { return }
                for idx in targetIndices {
                    if next.nodes[idx].zIndex != nextZ {
                        next.nodes[idx].zIndex = nextZ
                        changedIDs.insert(next.nodes[idx].id)
                    }
                    nextZ += 1
                }

            case .back:
                let nonTargetMin = stratumIndices
                    .filter { !ids.contains(next.nodes[$0].id) || next.nodes[$0].isLocked }
                    .map { next.nodes[$0].zIndex }
                    .min()
                guard let baseMin = nonTargetMin else { return }
                let alreadyBack = targetIndices.allSatisfy { next.nodes[$0].zIndex < baseMin }
                guard !alreadyBack else { return }
                var nextZ = baseMin - targetIndices.count
                for idx in targetIndices {
                    if next.nodes[idx].zIndex != nextZ {
                        next.nodes[idx].zIndex = nextZ
                        changedIDs.insert(next.nodes[idx].id)
                    }
                    nextZ += 1
                }

            case .forward:
                var ordered = stratumIndices
                let targetSet = Set(targetIndices)
                // Iterate from top to bottom so multi-select moves cleanly as a block
                for pos in stride(from: ordered.count - 2, through: 0, by: -1) {
                    let curIdx = ordered[pos]
                    let aboveIdx = ordered[pos + 1]
                    guard targetSet.contains(curIdx), !targetSet.contains(aboveIdx) else { continue }
                    let curZ = next.nodes[curIdx].zIndex
                    let aboveZ = next.nodes[aboveIdx].zIndex
                    if curZ < aboveZ {
                        next.nodes[curIdx].zIndex = aboveZ
                        next.nodes[aboveIdx].zIndex = curZ
                        changedIDs.insert(next.nodes[curIdx].id)
                        changedIDs.insert(next.nodes[aboveIdx].id)
                    } else {
                        // Equal zIndex tie: bump target minimally above neighbor
                        next.nodes[curIdx].zIndex = aboveZ + 1
                        changedIDs.insert(next.nodes[curIdx].id)
                    }
                    ordered.swapAt(pos, pos + 1)
                }

            case .backward:
                var ordered = stratumIndices
                let targetSet = Set(targetIndices)
                for pos in 1..<ordered.count {
                    let curIdx = ordered[pos]
                    let belowIdx = ordered[pos - 1]
                    guard targetSet.contains(curIdx), !targetSet.contains(belowIdx) else { continue }
                    let curZ = next.nodes[curIdx].zIndex
                    let belowZ = next.nodes[belowIdx].zIndex
                    if curZ > belowZ {
                        next.nodes[curIdx].zIndex = belowZ
                        next.nodes[belowIdx].zIndex = curZ
                        changedIDs.insert(next.nodes[curIdx].id)
                        changedIDs.insert(next.nodes[belowIdx].id)
                    } else {
                        next.nodes[curIdx].zIndex = belowZ - 1
                        changedIDs.insert(next.nodes[curIdx].id)
                    }
                    ordered.swapAt(pos, pos - 1)
                }
            }
        }

        applyForStratum(isGroup: false)
        applyForStratum(isGroup: true)

        guard !changedIDs.isEmpty else { return document }
        for idx in next.nodes.indices where changedIDs.contains(next.nodes[idx].id) {
            next.nodes[idx].updatedAt = now
        }
        return next
    }

    // MARK: - Lock, Nudge & Proportional Similarity Scale

    public static func setLocked(
        _ document: MoodboardDocument,
        ids: Set<UUID>,
        _ locked: Bool,
        now: Date = Date()
    ) -> MoodboardDocument {
        guard !ids.isEmpty else { return document }
        var next = document
        var changed = false
        for idx in next.nodes.indices where ids.contains(next.nodes[idx].id) {
            if next.nodes[idx].isLocked != locked {
                next.nodes[idx].isLocked = locked
                next.nodes[idx].updatedAt = now
                changed = true
            }
        }
        return changed ? next : document
    }

    public static func nudge(
        _ document: MoodboardDocument,
        ids: Set<UUID>,
        dx: Double,
        dy: Double,
        now: Date = Date()
    ) -> MoodboardDocument {
        guard dx.isFinite, dy.isFinite, abs(dx) > 1e-9 || abs(dy) > 1e-9 else { return document }
        let movable = expandedMovableIDs(for: ids, in: document.nodes)
        guard !movable.isEmpty else { return document }

        var next = document
        for idx in next.nodes.indices where movable.contains(next.nodes[idx].id) {
            next.nodes[idx].frame.x += dx
            next.nodes[idx].frame.y += dy
            next.nodes[idx].updatedAt = now
        }
        return next
    }

    /// Strict similarity transform around `anchor` so rotated multi-select nodes scale cleanly
    /// with zero shear distortion (`< 1e-9` corner error).
    public static func scale(
        _ document: MoodboardDocument,
        ids: Set<UUID>,
        factor: Double,
        anchor: BoardPoint,
        minSide: Double = 24,
        now: Date = Date()
    ) -> MoodboardDocument {
        guard factor.isFinite, factor > 0, anchor.x.isFinite, anchor.y.isFinite else { return document }
        let movable = expandedMovableIDs(for: ids, in: document.nodes)
        guard !movable.isEmpty else { return document }

        var minAllowedFactor = 0.0
        for node in document.nodes where movable.contains(node.id) {
            let w = max(1e-6, node.frame.width)
            let h = max(1e-6, node.frame.height)
            let (kindMinW, kindMinH): (Double, Double) = switch node.kind {
            case .note: (max(minSide, 140), max(minSide, 96))
            case .groupFrame: (max(minSide, 180), max(minSide, 120))
            case .paletteStrip: (max(minSide, 160), max(minSide, 48))
            case .assetRef: (max(minSide, 64), max(minSide, 48))
            }
            // Cap per-node minimum requirement at 1.0 so shrinking a legacy small node never forces upscaling.
            let needed = min(1.0, max(kindMinW / w, kindMinH / h))
            if needed > minAllowedFactor { minAllowedFactor = needed }
        }
        let effectiveFactor = max(factor, minAllowedFactor)
        guard effectiveFactor.isFinite, effectiveFactor > 0, abs(effectiveFactor - 1.0) > 1e-9 else {
            return document
        }

        var next = document
        for idx in next.nodes.indices where movable.contains(next.nodes[idx].id) {
            let old = next.nodes[idx].frame
            let newMidX = anchor.x + (old.midX - anchor.x) * effectiveFactor
            let newMidY = anchor.y + (old.midY - anchor.y) * effectiveFactor
            let newW = old.width * effectiveFactor
            let newH = old.height * effectiveFactor
            next.nodes[idx].frame = BoardRect(
                x: newMidX - newW * 0.5,
                y: newMidY - newH * 0.5,
                width: newW,
                height: newH
            )
            if case .note(let title, let text, let style, let fontSize) = next.nodes[idx].kind {
                let scaledFont = min(96.0, max(12.0, ((fontSize * effectiveFactor) * 2.0).rounded() / 2.0))
                next.nodes[idx].kind = .note(title: title, text: text, style: style, fontSize: scaledFont)
            }
            next.nodes[idx].updatedAt = now
        }
        return next
    }

    // MARK: - Duplicate, Clipboard Fragment & Paste

    private static func collectCopyGraph(
        from document: MoodboardDocument,
        ids: Set<UUID>
    ) -> (nodes: [BoardNode], connectors: [BoardConnector]) {
        var includedIDs = ids
        for node in document.nodes where ids.contains(node.id) && isGroupFrame(node) {
            for memberID in BoardGeometry.groupMembers(for: node, in: document.nodes, includeLocked: true) {
                includedIDs.insert(memberID)
            }
        }
        let copiedNodes = document.nodes.filter { includedIDs.contains($0.id) }
        let copiedIDSet = Set(copiedNodes.map(\.id))
        let internalConnectors = document.connectors.filter {
            copiedIDSet.contains($0.fromNodeID) && copiedIDSet.contains($0.toNodeID)
        }
        return (copiedNodes, internalConnectors)
    }

    public static func fragment(from document: MoodboardDocument, ids: Set<UUID>) -> BoardFragment {
        let (nodes, connectors) = collectCopyGraph(from: document, ids: ids)
        return BoardFragment(nodes: nodes, connectors: connectors)
    }

    public static func duplicate(
        _ document: MoodboardDocument,
        ids: Set<UUID>,
        offset: BoardPoint = BoardPoint(x: 24, y: 24),
        now: Date = Date(),
        makeID: () -> UUID = UUID.init
    ) -> (MoodboardDocument, Set<UUID>) {
        let graph = collectCopyGraph(from: document, ids: ids)
        guard !graph.nodes.isEmpty else { return (document, []) }

        var next = document
        let maxCardZ = next.nodes.filter { !isGroupFrame($0) }.map(\.zIndex).max() ?? 0
        let maxGroupZ = next.nodes.filter { isGroupFrame($0) }.map(\.zIndex).max() ?? -11
        var nextCardZ = maxCardZ + 1
        var nextGroupZ = min(maxGroupZ + 1, -1)
        var idMap: [UUID: UUID] = [:]
        var newIDs = Set<UUID>()

        let sortedSource = graph.nodes.sorted { lhs, rhs in
            if lhs.zIndex != rhs.zIndex { return lhs.zIndex < rhs.zIndex }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        for src in sortedSource {
            let newID = makeID()
            idMap[src.id] = newID
            newIDs.insert(newID)
            let z: Int
            if isGroupFrame(src) {
                z = nextGroupZ
                nextGroupZ += 1
            } else {
                z = nextCardZ
                nextCardZ += 1
            }
            let copy = BoardNode(
                id: newID,
                kind: src.kind,
                frame: BoardRect(
                    x: src.frame.x + offset.x,
                    y: src.frame.y + offset.y,
                    width: src.frame.width,
                    height: src.frame.height
                ),
                zIndex: z,
                rotationDegrees: src.rotationDegrees,
                flipHorizontal: src.flipHorizontal,
                flipVertical: src.flipVertical,
                isLocked: false,
                editorialOrder: next.nodes.count,
                updatedAt: now
            )
            next.nodes.append(copy)
        }

        for conn in graph.connectors {
            guard let from = idMap[conn.fromNodeID], let to = idMap[conn.toNodeID] else { continue }
            next.connectors.append(
                BoardConnector(
                    id: makeID(),
                    fromNodeID: from,
                    fromAnchor: conn.fromAnchor,
                    fromNormalizedPoint: conn.fromNormalizedPoint,
                    toNodeID: to,
                    toAnchor: conn.toAnchor,
                    toNormalizedPoint: conn.toNormalizedPoint,
                    label: conn.label,
                    colorHex: conn.colorHex,
                    style: conn.style,
                    dashed: conn.dashed,
                    updatedAt: now
                )
            )
        }

        return (next, newIDs)
    }

    public static func paste(
        _ fragment: BoardFragment,
        into document: MoodboardDocument,
        around center: BoardPoint,
        now: Date = Date(),
        makeID: () -> UUID = UUID.init
    ) -> (MoodboardDocument, Set<UUID>) {
        guard !fragment.nodes.isEmpty else { return (document, []) }
        guard let fragBounds = BoardGeometry.unionBoundingBox(of: fragment.nodes) else {
            return (document, [])
        }
        let targetCenter = BoardPoint(
            x: center.x.isFinite ? center.x : fragBounds.midX + 24,
            y: center.y.isFinite ? center.y : fragBounds.midY + 24
        )
        var dx = targetCenter.x - fragBounds.midX
        var dy = targetCenter.y - fragBounds.midY

        // If pasting directly onto an existing identical node position, gently cascade by (+24, +24)
        var cascadeSteps = 0
        while cascadeSteps < 8 {
            let testRect = BoardRect(
                x: fragment.nodes[0].frame.x + dx,
                y: fragment.nodes[0].frame.y + dy,
                width: fragment.nodes[0].frame.width,
                height: fragment.nodes[0].frame.height
            )
            let exactCollision = document.nodes.contains { existing in
                abs(existing.frame.x - testRect.x) < 4
                    && abs(existing.frame.y - testRect.y) < 4
                    && abs(existing.frame.width - testRect.width) < 4
                    && abs(existing.frame.height - testRect.height) < 4
            }
            if !exactCollision { break }
            dx += 24
            dy += 24
            cascadeSteps += 1
        }

        var next = document
        let maxCardZ = next.nodes.filter { !isGroupFrame($0) }.map(\.zIndex).max() ?? 0
        let maxGroupZ = next.nodes.filter { isGroupFrame($0) }.map(\.zIndex).max() ?? -11
        var nextCardZ = maxCardZ + 1
        var nextGroupZ = min(maxGroupZ + 1, -1)
        var idMap: [UUID: UUID] = [:]
        var pastedIDs = Set<UUID>()

        let sortedSource = fragment.nodes.sorted { lhs, rhs in
            if lhs.zIndex != rhs.zIndex { return lhs.zIndex < rhs.zIndex }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        for src in sortedSource {
            let newID = makeID()
            idMap[src.id] = newID
            pastedIDs.insert(newID)
            let z: Int
            if isGroupFrame(src) {
                z = nextGroupZ
                nextGroupZ += 1
            } else {
                z = nextCardZ
                nextCardZ += 1
            }
            next.nodes.append(
                BoardNode(
                    id: newID,
                    kind: src.kind,
                    frame: BoardRect(
                        x: src.frame.x + dx,
                        y: src.frame.y + dy,
                        width: src.frame.width,
                        height: src.frame.height
                    ),
                    zIndex: z,
                    rotationDegrees: src.rotationDegrees,
                    flipHorizontal: src.flipHorizontal,
                    flipVertical: src.flipVertical,
                    isLocked: false,
                    editorialOrder: next.nodes.count,
                    updatedAt: now
                )
            )
        }

        for conn in fragment.connectors {
            guard let from = idMap[conn.fromNodeID], let to = idMap[conn.toNodeID] else { continue }
            next.connectors.append(
                BoardConnector(
                    id: makeID(),
                    fromNodeID: from,
                    fromAnchor: conn.fromAnchor,
                    fromNormalizedPoint: conn.fromNormalizedPoint,
                    toNodeID: to,
                    toAnchor: conn.toAnchor,
                    toNormalizedPoint: conn.toNormalizedPoint,
                    label: conn.label,
                    colorHex: conn.colorHex,
                    style: conn.style,
                    dashed: conn.dashed,
                    updatedAt: now
                )
            )
        }

        return (next, pastedIDs)
    }

    // MARK: - Delete, Group & Ungroup

    /// Deletes only unlocked nodes in `ids` plus explicit `connectorIDs`, pruning all dangling connectors atomically.
    public static func delete(
        _ document: MoodboardDocument,
        ids: Set<UUID>,
        connectorIDs: Set<UUID> = []
    ) -> MoodboardDocument {
        let removableNodeIDs = Set(
            document.nodes
                .filter { ids.contains($0.id) && !$0.isLocked }
                .map(\.id)
        )
        var next = document
        var changed = false

        if !removableNodeIDs.isEmpty {
            next.nodes.removeAll { removableNodeIDs.contains($0.id) }
            next.connectors.removeAll {
                removableNodeIDs.contains($0.fromNodeID) || removableNodeIDs.contains($0.toNodeID)
            }
            changed = true
        }
        if !connectorIDs.isEmpty {
            let before = next.connectors.count
            next.connectors.removeAll { connectorIDs.contains($0.id) }
            if next.connectors.count != before {
                changed = true
            }
        }
        return changed ? next : document
    }

    /// Wraps selected non-group nodes inside a new `.groupFrame` (`⌘G`).
    /// Returns `nil` if selection is empty or already contains a `.groupFrame` (nesting disallowed).
    public static func group(
        _ document: MoodboardDocument,
        ids: Set<UUID>,
        title: String = "分组",
        tint: GroupTint = .sand,
        now: Date = Date(),
        makeID: () -> UUID = UUID.init
    ) -> (MoodboardDocument, UUID)? {
        let targets = document.nodes.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return nil }
        guard !targets.contains(where: { isGroupFrame($0) }) else { return nil }
        guard let bounds = BoardGeometry.unionBoundingBox(of: targets) else { return nil }

        let padding = 24.0
        let headerHeight = 36.0
        let minTargetZ = targets.map(\.zIndex).min() ?? 0
        let minExistingGroupZ = document.nodes.filter { isGroupFrame($0) }.map(\.zIndex).max() ?? -11
        let groupZ = min(minTargetZ - 1, min(minExistingGroupZ + 1, -1))
        let groupID = makeID()

        let groupNode = BoardNode(
            id: groupID,
            kind: .groupFrame(title: title, tint: tint),
            frame: BoardRect(
                x: bounds.minX - padding,
                y: bounds.minY - padding - headerHeight,
                width: max(220, bounds.width + padding * 2),
                height: max(140, bounds.height + padding * 2 + headerHeight)
            ),
            zIndex: groupZ,
            editorialOrder: document.nodes.count,
            updatedAt: now
        )

        var next = document
        next.nodes.append(groupNode)
        return (next, groupID)
    }

    /// Removes ONLY the unlocked `.groupFrame` (and connectors directly bound to the frame itself),
    /// keeping every enclosed content card intact.
    public static func ungroup(
        _ document: MoodboardDocument,
        groupID: UUID
    ) -> MoodboardDocument {
        guard let group = document.nodes.first(where: { $0.id == groupID }),
              isGroupFrame(group),
              !group.isLocked else {
            return document
        }
        return delete(document, ids: [groupID])
    }

    // MARK: - Connector Editing

    public static func reverseConnector(
        _ document: MoodboardDocument,
        id: UUID,
        now: Date = Date()
    ) -> MoodboardDocument {
        guard let idx = document.connectors.firstIndex(where: { $0.id == id }) else { return document }
        var next = document
        let c = next.connectors[idx]
        next.connectors[idx].fromNodeID = c.toNodeID
        next.connectors[idx].toNodeID = c.fromNodeID
        next.connectors[idx].fromAnchor = c.toAnchor
        next.connectors[idx].toAnchor = c.fromAnchor
        next.connectors[idx].fromNormalizedPoint = c.toNormalizedPoint
        next.connectors[idx].toNormalizedPoint = c.fromNormalizedPoint
        next.connectors[idx].updatedAt = now
        return next
    }

    public static func updateConnector(
        _ document: MoodboardDocument,
        id: UUID,
        now: Date = Date(),
        _ mutate: (inout BoardConnector) -> Void
    ) -> MoodboardDocument {
        guard let idx = document.connectors.firstIndex(where: { $0.id == id }) else { return document }
        var next = document
        let original = next.connectors[idx]
        mutate(&next.connectors[idx])
        guard next.connectors[idx] != original else { return document }
        next.connectors[idx].updatedAt = now
        return next
    }

    // MARK: - Selection Export Subset

    /// Builds a self-contained sub-document for selection-only export:
    /// selected nodes (plus members of selected groups), internal connectors,
    /// and ink strokes whose bounds intersect the selection union bounding box.
    public static func exportSubset(
        _ document: MoodboardDocument,
        ids: Set<UUID>
    ) -> MoodboardDocument {
        let graph = collectCopyGraph(from: document, ids: ids)
        guard !graph.nodes.isEmpty else { return document }
        let subsetBounds = BoardGeometry.unionBoundingBox(of: graph.nodes)
        let keptStrokes: [InkStroke]
        if let bounds = subsetBounds {
            keptStrokes = document.inkStrokes.filter { stroke in
                guard let sBox = BoardGeometry.strokeBoundingBox(of: stroke) else { return false }
                return BoardGeometry.intersects(bounds, sBox, margin: 4)
            }
        } else {
            keptStrokes = []
        }

        var subset = document
        subset.nodes = graph.nodes
        subset.connectors = graph.connectors
        subset.inkStrokes = keptStrokes
        return subset
    }
}
