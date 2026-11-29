import CharkleCore
import Foundation
import Testing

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
}
