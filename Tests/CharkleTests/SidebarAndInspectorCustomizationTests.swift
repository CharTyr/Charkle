import AppKit
import CharkleCanvas
@testable import CharkleCore
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("Inspector Customization, Click-to-Copy Tags & Collapsed Sidebar Folder Navigation Tests")
struct SidebarAndInspectorCustomizationTests {

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // CharkleTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private func readSource(_ relativePath: String) throws -> String {
        try String(contentsOf: Self.repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    @Test("InspectorInfoSection defaults collapse mediaSpecs ('详细信息') and safely normalizes persisted sets")
    func inspectorSectionDefaultsAndNormalization() {
        #expect(InspectorInfoSection.mediaSpecs.defaultTitle == "详细信息")
        #expect(InspectorInfoSection.defaultCollapsedSections == [.mediaSpecs])
        #expect(InspectorInfoSection.defaultHiddenSections.isEmpty)
        #expect(!InspectorInfoSection.mediaSpecs.isConditional)
        #expect(InspectorInfoSection.photoExif.isConditional)

        let decoded = InspectorInfoSection.normalizedSectionSet(from: [
            "mediaSpecs",
            "notesAndOCR",
            "unknownLegacyKey",
            "mediaSpecs"
        ])
        #expect(decoded == [.mediaSpecs, .notesAndOCR])
        #expect(InspectorInfoSection.normalizedSectionSet(from: []).isEmpty)
    }

    @Test("RecentFolderHistory powers Ctrl+Tab bouncing between the two most recently opened valid folders")
    func recentFolderHistoryCtrlTabBounce() {
        var history = RecentFolderHistory()
        let folderA = UUID()
        let folderB = UUID()
        let folderC = UUID()
        let validAll: Set<UUID> = [folderA, folderB, folderC]

        #expect(history.nextToggleTarget(activeFolderID: nil, validFolderIDs: validAll) == nil)

        // Open A then B -> MRU is [B, A]
        history.recordVisit(folderA)
        history.recordVisit(folderB)
        #expect(history.folderIDs == [folderB, folderA])

        // Press Ctrl+Tab while in B -> jumps to A
        let firstJump = history.nextToggleTarget(activeFolderID: folderB, validFolderIDs: validAll)
        #expect(firstJump == folderA)
        history.recordVisit(folderA)
        #expect(history.folderIDs == [folderA, folderB])

        // Press Ctrl+Tab while in A -> bounces right back to B
        let secondJump = history.nextToggleTarget(activeFolderID: folderA, validFolderIDs: validAll)
        #expect(secondJump == folderB)

        // When outside folders (e.g. Inbox / All Items), jumps to most recently visited folder (A)
        #expect(history.nextToggleTarget(activeFolderID: nil, validFolderIDs: validAll) == folderA)

        // Deleted folder in MRU is skipped cleanly
        history.recordVisit(folderC) // MRU: [C, A, B]
        let validWithoutA: Set<UUID> = [folderB, folderC]
        #expect(history.nextToggleTarget(activeFolderID: folderC, validFolderIDs: validWithoutA) == folderB)

        // Visiting the same folder again is a no-op
        history.recordVisit(folderC)
        #expect(history.folderIDs == [folderC, folderA, folderB])
    }

    @Test("macOS and iOS sources wire Inspector customization, default-collapsed 详细信息, click-to-copy tags, collapsed folder peek, and Ctrl+Tab")
    func crossPlatformSourceContracts() throws {
        let macCoordinator = try readSource("Sources/CharkleApp/Stores/AppCoordinatorStore.swift")
        let macControls = try readSource("Sources/CharkleApp/DesignSystem/CharkleControls.swift")
        let macInspector = try readSource("Sources/CharkleApp/Views/InspectorView.swift")
        let macSidebar = try readSource("Sources/CharkleApp/Views/SidebarView.swift")
        let macMain = try readSource("Sources/CharkleApp/Views/MainWindowView.swift")
        let iosDetail = try readSource("ios/CharkleMobile/Views/AssetDetailView.swift")
        let iosStore = try readSource("ios/CharkleMobile/Stores/MobileAppStore.swift")
        let iosShell = try readSource("ios/CharkleMobile/Views/RootShellView.swift")
        let designDoc = try readSource("DESIGN.md")

        // macOS coordinator & controls
        #expect(macCoordinator.contains("InspectorInfoSection.defaultCollapsedSections"))
        #expect(macCoordinator.contains("func resetInspectorCustomization()"))
        #expect(macCoordinator.contains("func beginHoveringCollapsedFolderRail("))
        #expect(macCoordinator.contains("func nextRecentFolderTarget("))
        #expect(macControls.contains("隐藏此板块"))
        #expect(macControls.contains("折叠此板块"))

        // macOS Inspector customization + default-collapsed 详细信息 + click-to-copy tag text
        #expect(macInspector.contains("自定义检查器板块"))
        #expect(macInspector.contains("InspectorTagChipView"))
        #expect(macInspector.contains("已复制标签「"))
        #expect(macInspector.contains("sectionExpandedBinding(for: .mediaSpecs)"))
        #expect(macInspector.contains("\"详细信息\""))

        // macOS collapsed sidebar immediate folder peek + Ctrl+Tab
        #expect(macSidebar.contains("struct CollapsedSidebarFolderPeekOverlay"))
        #expect(macSidebar.contains("beginHoveringCollapsedFolderRail"))
        #expect(macSidebar.contains("sidebarExpandedFolderIDs"))
        #expect(macMain.contains("CollapsedSidebarFolderPeekOverlay("))
        #expect(macMain.contains("event.keyCode == 48"))
        #expect(macMain.contains("primaryModifiers == [.control]"))
        #expect(macMain.contains("toggleRecentFolder()"))

        // iOS / iPadOS parity
        #expect(iosDetail.contains("自定义检查器板块"))
        #expect(iosDetail.contains("sectionExpandedBinding(for: .mediaSpecs)"))
        #expect(iosDetail.contains("\"详细信息\""))
        #expect(iosDetail.contains("copyTagText(tag"))
        #expect(iosStore.contains("InspectorInfoSection.defaultCollapsedSections"))
        #expect(iosStore.contains("func nextRecentFolderTarget()"))
        #expect(iosShell.contains(".keyboardShortcut(.tab, modifiers: .control)"))

        // DESIGN.md synchronized
        #expect(designDoc.contains("详细信息"))
        #expect(designDoc.contains("⌃Tab"))
        #expect(designDoc.contains("低焦虑收件箱计数"))

        // Calm Inbox counts: zero unread-style solid accent bubbles or persistent notification dots
        let iosTabBar = try readSource("ios/CharkleMobile/Views/LiquidGlassMorphingTabBar.swift")
        let iosSidebar = try readSource("ios/CharkleMobile/Views/SidebarNavigationView.swift")
        #expect(!macSidebar.contains("emphasizeBadge"))
        #expect(!macSidebar.contains("showDot:"))
        #expect(!iosTabBar.contains("store.inboxCount"))
        #expect(!iosSidebar.contains("background(MobileTheme.accent(for: colorScheme), in: Capsule())"))
    }

    @Test("SidebarSectionID normalization, drag reorder, step/top/bottom helpers, and CharkleDragIdentifiers isolation")
    @MainActor
    func sidebarSectionReorderingHelpersAndDragIsolation() throws {
        // Pure SidebarSectionID helpers
        let normalized = SidebarSectionID.normalizedOrder(from: ["folders", "unknown-id", "folders", "library"])
        #expect(normalized == [.folders, .library, .exploration, .moodboards, .smartFolders, .tags])

        let moved = SidebarSectionID.moving(.tags, toTarget: .library, in: SidebarSectionID.defaultOrder)
        #expect(moved.first == .tags)
        #expect(moved.count == SidebarSectionID.defaultOrder.count)

        let stepped = SidebarSectionID.stepping(.folders, delta: -1, visible: [.library, .folders, .tags], in: [.library, .exploration, .moodboards, .smartFolders, .folders, .tags])
        #expect(stepped.first == .folders)

        #expect(SidebarSectionID.movingToBottom(.library, in: SidebarSectionID.defaultOrder).last == .library)
        #expect(SidebarSectionID.movingToTop(.tags, in: SidebarSectionID.defaultOrder).first == .tags)

        // CharkleDragIdentifiers sidebar section isolation
        let encoded = CharkleDragIdentifiers.encodeSidebarSection(SidebarSectionID.folders.rawValue)
        #expect(CharkleDragIdentifiers.decodeSidebarSection(from: encoded) == "folders")
        #expect(CharkleDragIdentifiers.isInternalDrag(encoded))
        #expect(CharkleDragIdentifiers.decodeAssetIDs(from: encoded) == nil)
        #expect(CharkleDragIdentifiers.decodeFolderIDs(from: encoded) == nil)

        // AppCoordinatorStore persistence & clamping contracts
        let macCoordinator = try readSource("Sources/CharkleApp/Stores/AppCoordinatorStore.swift")
        #expect(macCoordinator.contains("static let inspectorPreviewHeight = \"charkle.inspectorPreviewHeight\""))
        #expect(macCoordinator.contains("static let sidebarSectionOrder = \"charkle.sidebarSectionOrder\""))
        #expect(macCoordinator.contains("clampedInspectorPreviewHeight"))
        #expect(macCoordinator.contains("func resetInspectorPreviewHeight()"))
        #expect(macCoordinator.contains("func moveSidebarSection("))
        #expect(macCoordinator.contains("func resetSidebarSectionOrder()"))
    }

    @Test("Dark-safe alpha-PNG sidecars preserve transparency on import, skip opaque PNGs, and lazily upgrade legacy assets")
    func alphaPNGSidecarGenerationAndLazyUpgrade() async throws {
        let dir = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = try BackendFixture.makeEngine(dir)

        func makeTestPNG(transparentCorner: Bool) throws -> Data {
            let w = 120, h = 120
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                throw CocoaError(.fileWriteUnknown)
            }
            if transparentCorner {
                ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 30, y: 30, width: 60, height: 60))
            } else {
                ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            }
            guard let cg = ctx.makeImage(),
                  let data = MediaArtwork.encode(cg, type: .png) else {
                throw CocoaError(.fileWriteUnknown)
            }
            return data
        }

        // 1. Transparent PNG writes both wire-compatible .jpg and alpha-preserving .png display sidecar
        let transparentData = try makeTestPNG(transparentCorner: true)
        let transparentAssets = try await engine.ingest(
            [.imageData(transparentData, suggestedName: "logo-sticker.png", sourceURL: nil)],
            targetFolderID: nil,
            targetBoardID: nil
        )
        let transparentAsset = try #require(transparentAssets.first)

        let displayURL = try #require(engine.cachedThumbnailURL(for: transparentAsset.id, tier: .grid520))
        #expect(displayURL.pathExtension.lowercased() == "png")
        let jpgURL = displayURL.deletingPathExtension().appendingPathExtension("jpg")
        #expect(FileManager.default.fileExists(atPath: jpgURL.path), "Wire-compatible .jpg thumbnail must still exist")

        // Decode .png sidecar and verify genuine transparency is preserved (not baked white!)
        let src = try #require(CGImageSourceCreateWithURL(displayURL as CFURL, nil))
        let thumbCG = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(MediaArtwork.hasTransparency(thumbCG))
        #expect(AlphaTransparencyStage.shouldUseAlphaBackdrop(for: transparentAsset, cgImage: thumbCG))

        // 2. Opaque PNG does NOT write a redundant .png sidecar
        let opaqueData = try makeTestPNG(transparentCorner: false)
        let opaqueAssets = try await engine.ingest(
            [.imageData(opaqueData, suggestedName: "solid-card.png", sourceURL: nil)],
            targetFolderID: nil,
            targetBoardID: nil
        )
        let opaqueAsset = try #require(opaqueAssets.first)
        let opaqueThumbURL = try #require(engine.cachedThumbnailURL(for: opaqueAsset.id, tier: .grid520))
        #expect(opaqueThumbURL.pathExtension.lowercased() == "jpg")
        #expect(!engine.needsLazyAlphaThumbnailUpgrade(for: opaqueAsset.id))

        // 3. Simulating a legacy imported transparent PNG (only .jpg exists): lazy upgrade restores .png
        try FileManager.default.removeItem(at: displayURL)
        #expect(engine.needsLazyAlphaThumbnailUpgrade(for: transparentAsset.id))
        let upgradedURL = try #require(await engine.thumbnailURL(for: transparentAsset.id, tier: .grid520))
        #expect(upgradedURL.pathExtension.lowercased() == "png")
        #expect(!engine.needsLazyAlphaThumbnailUpgrade(for: transparentAsset.id))
    }

    @Test("macOS Inspector preview resize, Sidebar section reorder, and dark-safe alpha stage UI wiring contracts")
    func macOSThreeParityEnhancementsUIContracts() throws {
        let macInspector = try readSource("Sources/CharkleApp/Views/InspectorView.swift")
        let macSidebar = try readSource("Sources/CharkleApp/Views/SidebarView.swift")
        let macMasonry = try readSource("Sources/CharkleCanvas/VirtualizedMasonryView.swift")
        let macQuickLook = try readSource("Sources/CharkleApp/Views/QuickLookOverlayView.swift")

        // Resizable Inspector preview
        #expect(macInspector.contains("inspectorPreviewHeight"))
        #expect(macInspector.contains("NSCursor.resizeUpDown"))
        #expect(macInspector.contains("拖动调整预览图高度"))
        #expect(macInspector.contains("resetInspectorPreviewHeight"))

        // Drag-reorderable Sidebar sections (both expanded and collapsed)
        #expect(macSidebar.contains("coordinator.sidebarSectionOrder"))
        #expect(macSidebar.contains("SidebarSectionDropDelegate"))
        #expect(macSidebar.contains("CharkleDragIdentifiers.encodeSidebarSection"))
        #expect(macSidebar.contains("恢复默认侧栏顺序"))

        // Dark-safe alpha checkerboard wiring
        #expect(macMasonry.contains("AlphaTransparencyStage.cgPatternColor(isDark: isDark)"))
        #expect(macQuickLook.contains("CharkleAlphaBackdropView()"))
    }

    @Test("iOS persists inspector order, iPad preview height and sidebar order, and gates the alpha fast path")
    func iosInspectorSidebarAndAlphaContracts() throws {
        let store = try readSource("ios/CharkleMobile/Stores/MobileAppStore.swift")
        let layout = try readSource("ios/CharkleMobile/Stores/MobileAppStore+InspectorLayout.swift")
        let detail = try readSource("ios/CharkleMobile/Views/AssetDetailView.swift")
        let sidebar = try readSource("ios/CharkleMobile/Views/SidebarNavigationView.swift")
        let controls = try readSource("ios/CharkleMobile/DesignSystem/MobileControls.swift")
        let cache = try readSource("ios/CharkleMobile/Stores/MobileThumbnailCache.swift")
        let backdrop = try readSource("ios/CharkleMobile/DesignSystem/MobileAlphaBackdrop.swift")
        let masonry = try readSource("ios/CharkleMobile/Views/MasonryGalleryView.swift")
        let compact = try readSource("ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift")

        // Persistence keys and Core normalization / stepping helpers.
        #expect(store.contains("\"com.charkle.mobile.inspectorInfoSectionOrder\""))
        #expect(store.contains("\"com.charkle.mobile.inspectorPreviewHeight\""))
        #expect(store.contains("\"com.charkle.mobile.sidebarSectionOrder\""))
        #expect(store.contains("InspectorInfoSection.normalizedOrder(from: savedOrder)"))
        #expect(store.contains("SidebarSectionID.normalizedOrder(from: savedSidebar)"))
        #expect(layout.contains("static let minInspectorPreviewHeight: CGFloat = 104"))
        #expect(layout.contains("static let maxInspectorPreviewHeight: CGFloat = 440"))
        #expect(layout.contains("InspectorInfoSection.stepping(section, delta: delta, visible: visibleSections"))
        #expect(layout.contains("SidebarSectionID.stepping(section, delta: delta, visible: visibleSections"))
        let reset = try #require(store.range(of: "func resetInspectorCustomization()"))
        let resetBody = store[reset.upperBound...].prefix(400)
        #expect(resetBody.contains("setInspectorSectionOrder(InspectorInfoSection.defaultOrder)"))
        #expect(resetBody.contains("setInspectorPreviewHeight(nil)"))

        // Ordered inspector rendering, reorder sheet, iPad header menu and resizable preview.
        #expect(detail.contains("ForEach(Array(visibleSections.enumerated()), id: \\.element)"))
        #expect(detail.contains(".onMove { source, destination in"))
        #expect(detail.contains("store.moveInspectorSections(customizableSections"))
        #expect(detail.contains(".environment(\\.mobileInspectorSectionMenu, sectionMenuActions(for: section"))
        #expect(detail.contains(".environment(\\.mobileInspectorSectionMenu, nil)"))
        #expect(controls.contains("Button(\"隐藏此板块\""))
        #expect(detail.contains("DragGesture(minimumDistance: 2, coordinateSpace: .global)"))
        #expect(detail.contains("if horizontalSizeClass == .regular {\n                resizableInspectorPreview"))

        // Sidebar groups follow the saved order with isolated drag payloads on iPad.
        #expect(sidebar.contains("store.sidebarSectionOrder.filter(isSidebarSectionVisible)"))
        #expect(sidebar.contains("static let sectionDragPrefix = \"charkle-sidebar-section:\""))
        #expect(sidebar.contains(".dropDestination(for: String.self)"))
        #expect(sidebar.contains("payload.hasPrefix(Self.sectionDragPrefix)"))
        #expect(sidebar.contains("store.resetSidebarSectionOrder()"))
        #expect(sidebar.contains("case .exploration:"))

        // Lazy alpha upgrade + dark-safe checkerboard on every image surface.
        #expect(cache.contains("if !engine.needsLazyAlphaThumbnailUpgrade(for: assetID),"))
        #expect(cache.contains("dropFlattenedThumbnailsIfAlphaUpgradePending(assetID: asset.id)"))
        #expect(backdrop.contains("red: 0.114, green: 0.122, blue: 0.141"))
        #expect(backdrop.contains("red: 0.949, green: 0.953, blue: 0.961"))
        #expect(backdrop.contains("case .none, .noneSkipFirst, .noneSkipLast:"))
        #expect(masonry.contains("MobileAlphaTransparencyStage.shouldUseAlphaBackdrop(for: asset, uiImage: displayImage)"))
        #expect(compact.contains("MobileAlphaBackdropView()"))
        #expect(detail.contains("alphaBackdropColor: MobileAlphaTransparencyStage.shouldUseAlphaBackdrop"))
        #expect(detail.contains("imageView.backgroundColor = next"))
    }
}
