import CoreGraphics
import Foundation

/// Insertion side when dragging gallery card(s) onto a target card.
public enum AssetReorderZone: String, Codable, Hashable, Sendable {
    case before
    case after
}

/// Spatial layout axis used when interpreting leading/trailing drop zones on a card.
public enum AssetReorderAxis: String, Codable, Hashable, Sendable {
    case masonry
    case horizontal
}

/// Pure, cross-platform custom gallery ordering, drag-target zone resolution,
/// and demand-driven edge auto-scroll math (1:1 contract parity with Windows `customAssetOrder.ts`).
public enum CustomAssetOrderEngine {
    public static let autoScrollHotZonePoints: CGFloat = 52
    public static let autoScrollMinStepPoints: CGFloat = 2.5
    public static let autoScrollMaxExtraPoints: CGFloat = 10.0

    /// Removes duplicate asset IDs while preserving first-seen order.
    public static func normalize(_ ids: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        seen.reserveCapacity(ids.count)
        var out: [UUID] = []
        out.reserveCapacity(ids.count)
        for id in ids where seen.insert(id).inserted {
            out.append(id)
        }
        return out
    }

    /// Applies a saved custom ID sequence to any fetched asset list:
    /// - Newly imported assets not yet present in `customOrder` stay at the top in their
    ///   original (newest-first) order so fresh imports remain immediately visible.
    /// - Assets present in `customOrder` follow in their exact custom sequence.
    public static func applyCustomOrder(
        _ assets: [AssetRecord],
        customOrder: [UUID]
    ) -> [AssetRecord] {
        guard assets.count > 1, !customOrder.isEmpty else { return assets }

        var rankByID: [UUID: Int] = Dictionary(minimumCapacity: customOrder.count)
        for (idx, id) in customOrder.enumerated() where rankByID[id] == nil {
            rankByID[id] = idx
        }

        var unranked: [AssetRecord] = []
        var ranked: [(asset: AssetRecord, rank: Int)] = []
        ranked.reserveCapacity(assets.count)

        for asset in assets {
            if let rank = rankByID[asset.id] {
                ranked.append((asset, rank))
            } else {
                unranked.append(asset)
            }
        }

        if ranked.count <= 1 && unranked.isEmpty {
            return assets
        }

        ranked.sort { $0.rank < $1.rank }
        var out: [AssetRecord] = []
        out.reserveCapacity(assets.count)
        out.append(contentsOf: unranked)
        for entry in ranked {
            out.append(entry.asset)
        }
        return out
    }

    /// Client-side comparator matching built-in `SortOrder` modes, used when snapshotting
    /// full library baseline order on the first drag-reorder while viewing a filtered subset.
    public static func sortByBuiltInOrder(
        _ assets: [AssetRecord],
        sortBy: SortOrder
    ) -> [AssetRecord] {
        switch sortBy {
        case .oldest:
            return assets.sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }
        case .nameAsc:
            return assets.sorted {
                let cmp = $0.title.localizedCaseInsensitiveCompare($1.title)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return $0.id.uuidString < $1.id.uuidString
            }
        case .ratingDesc:
            return assets.sorted {
                if $0.rating != $1.rating { return $0.rating > $1.rating }
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }
        case .fileSizeDesc:
            return assets.sorted {
                if $0.fileSizeBytes != $1.fileSizeBytes { return $0.fileSizeBytes > $1.fileSizeBytes }
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }
        case .newest, .custom, .relevance:
            return assets.sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }
        }
    }

    /// Builds a full-library baseline ID order that preserves the exact visual positions of
    /// `visibleAssets` inside `allNonTrashedAssets` so reordering inside a filtered Folder/Tag
    /// never scrambles items outside that filter.
    public static func buildFullBaselineOrder(
        visibleAssets: [AssetRecord],
        allNonTrashedAssets: [AssetRecord],
        previousSortBy: SortOrder,
        previousCustomOrder: [UUID]
    ) -> [UUID] {
        let visibleIDs = visibleAssets.map(\.id)
        guard allNonTrashedAssets.count > visibleAssets.count else {
            return normalize(visibleIDs)
        }
        let visibleSet = Set(visibleIDs)
        let sortedAll = previousSortBy == .custom
            ? applyCustomOrder(allNonTrashedAssets, customOrder: previousCustomOrder)
            : sortByBuiltInOrder(allNonTrashedAssets, sortBy: previousSortBy)

        var merged: [UUID] = []
        merged.reserveCapacity(max(sortedAll.count, visibleIDs.count))
        var visCursor = 0
        for item in sortedAll {
            if visibleSet.contains(item.id) {
                if visCursor < visibleIDs.count {
                    merged.append(visibleIDs[visCursor])
                    visCursor += 1
                }
            } else {
                merged.append(item.id)
            }
        }
        while visCursor < visibleIDs.count {
            merged.append(visibleIDs[visCursor])
            visCursor += 1
        }
        return normalize(merged)
    }

    /// Resolves `.before` / `.after` for dropping dragged card(s) onto a target gallery card:
    /// - Explicit leading/trailing edge zones allow precise placement before or after non-adjacent cards.
    /// - Center drops follow drag direction (forward -> `.after`, backward -> `.before`) so dropping
    ///   onto any card naturally takes that card's slot.
    /// - For adjacent single-card or contiguous multi-card drops where the raw edge would be a no-op
    ///   (e.g. `[A, B]` dropped on the left rim of `C`), flips in preview itself so the drop indicator
    ///   and committed order always share the exact same effective zone.
    public static func resolveReorderZone(
        point: CGPoint,
        rect: CGRect,
        axis: AssetReorderAxis,
        sourceIndex: Int,
        targetIndex: Int,
        isSingleDrag: Bool = true,
        sourceIndices: [Int]? = nil
    ) -> AssetReorderZone {
        let safeW = max(1, rect.width)
        let safeH = max(1, rect.height)
        let relX = max(0, min(1, (point.x - rect.minX) / safeW))
        let relY = max(0, min(1, (point.y - rect.minY) / safeH))

        let resolvedIndices: [Int] = {
            if let sourceIndices {
                return Array(Set(sourceIndices.filter { $0 >= 0 })).sorted()
            }
            if isSingleDrag && sourceIndex >= 0 {
                return [sourceIndex]
            }
            return []
        }()
        let anchorSourceIndex = resolvedIndices.first ?? sourceIndex

        let zone: AssetReorderZone
        switch axis {
        case .horizontal:
            if relX < 0.28 {
                zone = .before
            } else if relX > 0.72 {
                zone = .after
            } else if anchorSourceIndex >= 0 && targetIndex >= 0 && anchorSourceIndex != targetIndex {
                zone = anchorSourceIndex < targetIndex ? .after : .before
            } else {
                zone = relX < 0.5 ? .before : .after
            }
        case .masonry:
            let nearLeading = relX < 0.25 || (relY < 0.20 && relX < 0.75)
            let nearTrailing = relX > 0.75 || (relY > 0.80 && relX > 0.25)
            if nearLeading && !nearTrailing {
                zone = .before
            } else if nearTrailing && !nearLeading {
                zone = .after
            } else if anchorSourceIndex >= 0 && targetIndex >= 0 && anchorSourceIndex != targetIndex {
                zone = anchorSourceIndex < targetIndex ? .after : .before
            } else {
                zone = (relX + relY) < 1.0 ? .before : .after
            }
        }

        // Prevent silent no-op (and preview-vs-commit mismatch) when dragging a single card or
        // a contiguous multi-selection onto the immediate boundary of its adjacent neighbor.
        let count = resolvedIndices.count
        if count >= 1, targetIndex >= 0, !resolvedIndices.contains(targetIndex) {
            let minIdx = resolvedIndices[0]
            let maxIdx = resolvedIndices[count - 1]
            if zone == .before && minIdx == targetIndex - count && maxIdx == targetIndex - 1 {
                return .after
            }
            if zone == .after && minIdx == targetIndex + 1 && maxIdx == targetIndex + count {
                return .before
            }
        }

        return zone
    }

    /// Moves one or more dragged asset IDs (preserving their relative visual order in `currentOrderedIDs`)
    /// immediately before or after `targetAssetID`. Strictly executes `zone` without flipping direction
    /// so preview indicators and committed drops never diverge. Returns `(order, changed)`.
    public static func computeReorderedIDs(
        currentOrderedIDs: [UUID],
        draggedIDs: [UUID],
        targetAssetID: UUID,
        zone: AssetReorderZone
    ) -> (order: [UUID], changed: Bool) {
        let uniqueOrdered = normalize(currentOrderedIDs)
        guard uniqueOrdered.count >= 2, !draggedIDs.isEmpty else {
            return (uniqueOrdered, false)
        }

        let draggedSet = Set(draggedIDs)
        guard !draggedSet.contains(targetAssetID), uniqueOrdered.contains(targetAssetID) else {
            return (uniqueOrdered, false)
        }

        // Preserve current visual relative order of multi-selected items
        let moving = uniqueOrdered.filter { draggedSet.contains($0) }
        guard !moving.isEmpty else {
            return (uniqueOrdered, false)
        }

        let remaining = uniqueOrdered.filter { !draggedSet.contains($0) }
        guard let targetIdx = remaining.firstIndex(of: targetAssetID) else {
            return (uniqueOrdered, false)
        }

        let insertIdx = zone == .before ? targetIdx : targetIdx + 1
        var candidate = remaining
        candidate.insert(contentsOf: moving, at: insertIdx)
        guard candidate != uniqueOrdered else {
            return (uniqueOrdered, false)
        }
        return (candidate, true)
    }

    /// Computes vertical scroll delta (pt per ~60Hz frame) when pointer enters the top or bottom
    /// edge hot zone of a flipped gallery viewport (`0` outside the hot zones).
    public static func computeEdgeAutoScrollDelta(
        pointerY: CGFloat,
        topBoundary: CGFloat,
        bottomBoundary: CGFloat
    ) -> CGFloat {
        guard bottomBoundary > topBoundary else { return 0 }

        // Top edge hot zone (includes the sticky header band above topBoundary)
        let distFromTop = pointerY - topBoundary
        if distFromTop < autoScrollHotZonePoints && distFromTop > -72 {
            let clampedDist = max(0, distFromTop)
            let ratio = 1.0 - clampedDist / autoScrollHotZonePoints
            return -((autoScrollMinStepPoints + ratio * autoScrollMaxExtraPoints) * 10).rounded() / 10
        }

        // Bottom edge hot zone
        let distFromBottom = bottomBoundary - pointerY
        if distFromBottom >= 0 && distFromBottom < autoScrollHotZonePoints {
            let ratio = 1.0 - distFromBottom / autoScrollHotZonePoints
            return ((autoScrollMinStepPoints + ratio * autoScrollMaxExtraPoints) * 10).rounded() / 10
        }

        return 0
    }
}
