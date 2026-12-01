import CharkleCore
import Foundation

/// Inspector section order, iPad preview height, sidebar group order and on-demand video spec hydration.
/// Mirrors macOS `AppCoordinatorStore` / `LibraryStore`; everything here stays local to this device.
extension MobileAppStore {
    // MARK: - Inspector Section Order

    func setInspectorSectionOrder(_ order: [InspectorInfoSection]) {
        let normalized = InspectorInfoSection.normalizedOrder(from: order.map(\.rawValue))
        guard normalized != inspectorInfoSectionOrder else { return }
        inspectorInfoSectionOrder = normalized
        UserDefaults.standard.set(normalized.map(\.rawValue), forKey: Self.inspectorSectionOrderDefaultsKey)
    }

    func moveInspectorSection(_ dragged: InspectorInfoSection, toTarget target: InspectorInfoSection) {
        setInspectorSectionOrder(InspectorInfoSection.moving(dragged, toTarget: target, in: inspectorInfoSectionOrder))
    }

    func moveInspectorSectionToTop(_ section: InspectorInfoSection) {
        setInspectorSectionOrder(InspectorInfoSection.movingToTop(section, in: inspectorInfoSectionOrder))
    }

    func moveInspectorSectionToBottom(_ section: InspectorInfoSection) {
        setInspectorSectionOrder(InspectorInfoSection.movingToBottom(section, in: inspectorInfoSectionOrder))
    }

    /// Up / down past the nearest *visible* neighbor, so hidden conditional sections never swallow a tap.
    func stepInspectorSection(_ section: InspectorInfoSection, delta: Int, visibleSections: [InspectorInfoSection]) {
        setInspectorSectionOrder(
            InspectorInfoSection.stepping(section, delta: delta, visible: visibleSections, in: inspectorInfoSectionOrder)
        )
    }

    /// Applies a `List.onMove` over the subset of sections shown in the customization sheet.
    func moveInspectorSections(_ subset: [InspectorInfoSection], fromOffsets source: IndexSet, toOffset destination: Int) {
        var reordered = subset
        reordered.move(fromOffsets: source, toOffset: destination)
        // Keep sections outside the subset in place; refill the subset's slots in the new order.
        var queue = reordered[...]
        let subsetSet = Set(subset)
        let merged = inspectorInfoSectionOrder.map { section -> InspectorInfoSection in
            guard subsetSet.contains(section), let next = queue.popFirst() else { return section }
            return next
        }
        setInspectorSectionOrder(merged)
    }

    // MARK: - iPad Inspector Preview Height

    static let minInspectorPreviewHeight: CGFloat = 104
    static let maxInspectorPreviewHeight: CGFloat = 440

    static func clampedInspectorPreviewHeight(_ rawHeight: CGFloat) -> CGFloat {
        min(maxInspectorPreviewHeight, max(minInspectorPreviewHeight, rawHeight.rounded()))
    }

    func setInspectorPreviewHeight(_ height: CGFloat?) {
        let next = height.map(Self.clampedInspectorPreviewHeight)
        guard next != inspectorPreviewHeight else { return }
        inspectorPreviewHeight = next
        if let next {
            UserDefaults.standard.set(Double(next), forKey: Self.inspectorPreviewHeightDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.inspectorPreviewHeightDefaultsKey)
        }
    }

    func resetInspectorPreviewHeight() {
        setInspectorPreviewHeight(nil)
    }

    // MARK: - Sidebar Group Order

    var isSidebarOrderCustomized: Bool {
        sidebarSectionOrder != SidebarSectionID.defaultOrder
    }

    func setSidebarSectionOrder(_ order: [SidebarSectionID]) {
        let normalized = SidebarSectionID.normalizedOrder(from: order.map(\.rawValue))
        guard normalized != sidebarSectionOrder else { return }
        sidebarSectionOrder = normalized
        UserDefaults.standard.set(normalized.map(\.rawValue), forKey: Self.sidebarSectionOrderDefaultsKey)
    }

    func moveSidebarSection(_ dragged: SidebarSectionID, toTarget target: SidebarSectionID) {
        setSidebarSectionOrder(SidebarSectionID.moving(dragged, toTarget: target, in: sidebarSectionOrder))
    }

    func stepSidebarSection(_ section: SidebarSectionID, delta: Int, visibleSections: [SidebarSectionID]) {
        setSidebarSectionOrder(SidebarSectionID.stepping(section, delta: delta, visible: visibleSections, in: sidebarSectionOrder))
    }

    func moveSidebarSectionToTop(_ section: SidebarSectionID) {
        setSidebarSectionOrder(SidebarSectionID.movingToTop(section, in: sidebarSectionOrder))
    }

    func moveSidebarSectionToBottom(_ section: SidebarSectionID) {
        setSidebarSectionOrder(SidebarSectionID.movingToBottom(section, in: sidebarSectionOrder))
    }

    func resetSidebarSectionOrder() {
        setSidebarSectionOrder(SidebarSectionID.defaultOrder)
    }

    // MARK: - On-Demand Video Spec Hydration

    /// Fills in `videoMetadata` for a cached local video that has none yet (older imports); the engine probes
    /// during `fetchAsset`. The probe runs in its own task so paging away never abandons it half-way: a later
    /// selection of the same video awaits the running probe instead of skipping, and a new `contentHash`
    /// (re-downloaded or replaced original) allows another attempt.
    func hydrateVideoMetadataIfNeeded(for assetID: UUID) async {
        guard let asset = liveAsset(id: assetID),
              !asset.isTrashed,
              asset.mediaKind == .video || asset.hasAttachedVideoFile,
              asset.isLocalOriginalCached,
              asset.richMetadata?.videoMetadata?.isEmpty != false else {
            return
        }
        let attemptKey = "\(assetID.uuidString)|\(asset.contentHash)"
        guard !videoMetadataHydrationAttemptedKeys.contains(attemptKey) else { return }
        if let running = videoMetadataHydrationTasks[assetID] {
            await running.task.value
            // The original changed while another probe ran: evaluate the live record once more.
            if running.contentHash != asset.contentHash {
                await hydrateVideoMetadataIfNeeded(for: assetID)
            }
            return
        }
        let engine = self.engine
        let probedHash = asset.contentHash
        let probe = Task { @MainActor [weak self] in
            let fetched = try? await engine.fetchAsset(id: assetID)
            guard let self else { return }
            self.videoMetadataHydrationTasks[assetID] = nil
            self.videoMetadataHydrationAttemptedKeys.insert(attemptKey)
            guard let updated = fetched,
                  updated.richMetadata?.videoMetadata?.isEmpty == false,
                  let live = self.liveAsset(id: assetID),
                  live.contentHash == probedHash,
                  updated.contentHash == probedHash else {
                return
            }
            self.applyHydratedAsset(updated)
        }
        videoMetadataHydrationTasks[assetID] = MobileVideoMetadataProbe(contentHash: probedHash, task: probe)
        await probe.value
    }
}

/// An in-flight video spec probe and the original it is probing.
struct MobileVideoMetadataProbe {
    let contentHash: String
    let task: Task<Void, Never>
}
