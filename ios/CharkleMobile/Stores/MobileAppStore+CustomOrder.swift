import CharkleCore
import Foundation

/// Custom gallery order (macOS `7dbcc18` parity). The order lives only in this device's `UserDefaults`, is
/// applied in memory after the database query (which returns newest-first for `.custom`), and reordering
/// inside a folder or filtered view keeps everything outside that view in its place.
extension MobileAppStore {
    struct CustomReorderOutcome {
        let changed: Bool
        let previousSortBy: CharkleCore.SortOrder
        let previousCustomOrder: [UUID]
    }

    func applyCustomOrderIfNeeded(_ list: [AssetRecord], sortBy: CharkleCore.SortOrder) -> [AssetRecord] {
        guard sortBy == .custom, !customAssetOrder.isEmpty else { return list }
        return CustomAssetOrderEngine.applyCustomOrder(list, customOrder: customAssetOrder)
    }

    /// Single entry point for every sort menu: persists the choice and reloads.
    func setSortOrder(_ order: CharkleCore.SortOrder) async {
        guard criteria.sortBy != order else { return }
        criteria.sortBy = order
        persistSortOrder(order)
        // Choosing 自定义 is an explicit wish to arrange: open reorder mode right away.
        isReorderMode = order == .custom && scope != .trash && !isMultiSelectMode
        await reloadAssets()
    }

    /// Whether the current view can be reordered by dragging.
    func canReorder(_ visible: [AssetRecord]) -> Bool {
        scope != .trash && visible.count >= 2
    }

    /// Moves `draggedIDs` before / after `targetAssetID`, switching to the custom sort if needed. The
    /// baseline is the whole (folded, non-trashed) library so items outside the current view keep their
    /// relative order. Returns the previous state for an undo.
    @discardableResult
    func reorderCustomAssets(
        draggedIDs: [UUID],
        targetAssetID: UUID,
        zone: AssetReorderZone,
        visibleAssets: [AssetRecord]
    ) -> CustomReorderOutcome {
        let previousSortBy = criteria.sortBy
        let previousCustomOrder = customAssetOrder
        guard visibleAssets.count >= 2, !draggedIDs.isEmpty, !draggedIDs.contains(targetAssetID) else {
            return CustomReorderOutcome(changed: false, previousSortBy: previousSortBy, previousCustomOrder: previousCustomOrder)
        }
        let baseline = CustomAssetOrderEngine.buildFullBaselineOrder(
            visibleAssets: visibleAssets,
            allNonTrashedAssets: allActiveRepresentatives.isEmpty ? visibleAssets : allActiveRepresentatives,
            previousSortBy: previousSortBy,
            previousCustomOrder: previousCustomOrder
        )
        let result = CustomAssetOrderEngine.computeReorderedIDs(
            currentOrderedIDs: baseline,
            draggedIDs: draggedIDs,
            targetAssetID: targetAssetID,
            zone: zone
        )
        guard result.changed else {
            return CustomReorderOutcome(changed: false, previousSortBy: previousSortBy, previousCustomOrder: previousCustomOrder)
        }
        customAssetOrder = result.order
        persistCustomAssetOrder(result.order)
        if criteria.sortBy != .custom {
            criteria.sortBy = .custom
        }
        persistSortOrder(.custom)
        // Reorder in place so the gallery never flashes through a reload.
        assets = CustomAssetOrderEngine.applyCustomOrder(assets, customOrder: result.order)
        return CustomReorderOutcome(changed: true, previousSortBy: previousSortBy, previousCustomOrder: previousCustomOrder)
    }

    /// Feedback after a drag: a light tap, plus an undoable notice the first time it switches to 自定义.
    func announceReorder(_ outcome: CustomReorderOutcome) {
        guard outcome.changed else { return }
        MobileHaptics.light()
        guard outcome.previousSortBy != .custom else { return }
        let previousOrder = outcome.previousCustomOrder
        let previousSort = outcome.previousSortBy
        showToast("已切换为自定义排序", tone: .info, actionTitle: "撤销") { [weak self] in
            Task { await self?.restoreCustomSortState(order: previousOrder, sortBy: previousSort) }
        }
    }

    /// Undo for a reorder: restores the previous order and sort.
    func restoreCustomSortState(order: [UUID], sortBy: CharkleCore.SortOrder) async {
        let normalized = CustomAssetOrderEngine.normalize(order)
        customAssetOrder = normalized
        persistCustomAssetOrder(normalized)
        criteria.sortBy = sortBy
        persistSortOrder(sortBy)
        await reloadAssets()
    }

    /// Drops permanently deleted IDs so the saved order does not accumulate dead entries.
    func removeFromCustomOrder(_ ids: Set<UUID>) {
        guard !ids.isEmpty, customAssetOrder.contains(where: ids.contains) else { return }
        customAssetOrder.removeAll(where: ids.contains)
        persistCustomAssetOrder(customAssetOrder)
    }

    /// A new stack primary takes over its stack's slot, so the card does not move. When the old primary had no
    /// saved slot (it sat with the unranked items on top), a stale slot of the new primary is dropped so the
    /// card stays on top instead of jumping to wherever that version was ranked before it joined the stack.
    func replaceInCustomOrder(_ oldID: UUID, with newID: UUID) {
        guard oldID != newID, customAssetOrder.contains(oldID) || customAssetOrder.contains(newID) else { return }
        customAssetOrder.removeAll { $0 == newID }
        if let target = customAssetOrder.firstIndex(of: oldID) {
            customAssetOrder[target] = newID
        }
        persistCustomAssetOrder(customAssetOrder)
    }

    /// When a stack's representative changes outside `setPrimaryVersion` (its primary was deleted or trashed,
    /// or another device changed it), the new representative inherits the old one's slot instead of being
    /// treated as a new item on top. The old ID stays in place so a restore from the trash returns there too.
    func handOffCustomOrderSlots(from previous: [AssetRecord], to current: [AssetRecord]) {
        guard !customAssetOrder.isEmpty, !previous.isEmpty else { return }
        var previousByGroup: [UUID: UUID] = [:]
        for asset in previous {
            if let groupID = asset.richMetadata?.versionStack?.groupID {
                previousByGroup[groupID] = asset.id
            }
        }
        guard !previousByGroup.isEmpty else { return }
        var order = customAssetOrder
        var changed = false
        for asset in current {
            guard let groupID = asset.richMetadata?.versionStack?.groupID,
                  let oldID = previousByGroup[groupID],
                  oldID != asset.id,
                  !order.contains(asset.id),
                  let slot = order.firstIndex(of: oldID) else { continue }
            order.insert(asset.id, at: slot)
            changed = true
        }
        guard changed else { return }
        customAssetOrder = order
        persistCustomAssetOrder(order)
    }

    func persistCustomAssetOrder(_ order: [UUID]) {
        UserDefaults.standard.set(order.map(\.uuidString), forKey: Self.customAssetOrderDefaultsKey)
    }

    func persistSortOrder(_ order: CharkleCore.SortOrder) {
        if order == .newest || order == .relevance {
            UserDefaults.standard.removeObject(forKey: Self.gallerySortOrderDefaultsKey)
        } else {
            UserDefaults.standard.set(order.rawValue, forKey: Self.gallerySortOrderDefaultsKey)
        }
    }
}
