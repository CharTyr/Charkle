import AppKit
@testable import CharkleApp
@testable import CharkleCanvas
@testable import CharkleCore
import Foundation
import SwiftUI
import Testing

@MainActor
@Suite("Moodboard & Preview Viewport Hit-Test Containment Regressions", .serialized)
struct MoodboardViewportHitTestRegressionTests {
    private static func makeIsolatedCoordinator(suite: String) -> (AppCoordinatorStore, UserDefaults) {
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let coordinator = AppCoordinatorStore(defaults: defaults)
        coordinator.hasCompletedOnboarding = true
        coordinator.isOnboardingPresented = false
        coordinator.isInspectorVisible = false
        coordinator.isSidebarCollapsed = false
        return (coordinator, defaults)
    }

    private static func makeZoomedOverflowBoard(asset: AssetRecord) -> MoodboardDocument {
        // Place an asset node and a group frame (with editable title TextField) to the left of the
        // viewport center so that at 400% zoom, both views transform well into x < 0 (overlapping
        // the entire SidebarView when hit-testing is not clipped to canvas bounds).
        // With canvas width ~968 and viewportCenter = (520, 260) at zoom 4.0:
        //   screenX = (worldX - 520) * 4 + 484
        //   worldX = 360..440 -> screenX = -156..+164 (covers BOTH sidebar x < 0 and left edge of canvas!)
        //   screenY = (worldY - 260) * 4 + 360
        //   worldY = 170..260 -> screenY = 0..360 (covers sidebar "全部素材" at y ~ 115..145 AND canvas!)
        let assetNode = BoardNode(
            kind: .assetRef(assetID: asset.id, crop: nil, weight: 1, autoplayLoop: false),
            frame: BoardRect(x: 340, y: 185, width: 120, height: 100),
            zIndex: 2
        )
        let groupNode = BoardNode(
            kind: .groupFrame(title: "Overflow Group", tint: .slate),
            frame: BoardRect(x: 320, y: 170, width: 150, height: 140),
            zIndex: 1
        )
        return MoodboardDocument(
            title: "Zoom Overflow Board",
            mode: .freeform,
            nodes: [groupNode, assetNode],
            viewportCenter: BoardPoint(x: 520, y: 260),
            viewportZoom: 4.0
        )
    }

    private static func pumpMainRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private static func sendClick(in window: NSWindow, at windowPoint: NSPoint) {
        let t = ProcessInfo.processInfo.systemUptime
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: windowPoint,
            modifierFlags: [],
            timestamp: t,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        )!
        let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: windowPoint,
            modifierFlags: [],
            timestamp: t + 0.02,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 0
        )!
        window.sendEvent(down)
        window.sendEvent(up)
        pumpMainRunLoop(0.06)
    }

    private static func contextMenuTitles(in window: NSWindow, hosting: NSView, at windowPoint: NSPoint) -> [String] {
        let t = ProcessInfo.processInfo.systemUptime
        let rightDown = NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: windowPoint,
            modifierFlags: [],
            timestamp: t,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 3,
            clickCount: 1,
            pressure: 1
        )!
        guard let hitView = hosting.hitTest(windowPoint),
              let menu = hitView.menu(for: rightDown) else {
            return []
        }
        return menu.items.map(\.title)
    }

    private struct BareSideBySideMoodboardHarness: View {
        @Namespace private var heroNamespace
        let board: MoodboardDocument
        let asset: AssetRecord
        let loader: ThumbnailImageLoader
        let onTapSidebarAllItems: () -> Void
        let onCanvasSelectionChanged: (Set<UUID>) -> Void

        var body: some View {
            // Intentionally keep the left sidebar at default zIndex(0) before MoodboardCanvasView
            // so this test proves MoodboardCanvasView ITSELF clips its zoomed subtree hit-testing.
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Button("全部素材") {
                        onTapSidebarAllItems()
                    }
                    .buttonStyle(.plain)
                    .frame(width: 180, height: 36)
                    .contentShape(Rectangle())
                    .padding(.top, 110)
                    .padding(.leading, 16)

                    Spacer()
                }
                .frame(width: 232, height: 720, alignment: .topLeading)

                MoodboardCanvasView(
                    document: board,
                    assetsByID: [asset.id: asset],
                    loader: loader,
                    swappingNodeID: nil,
                    canUndo: false,
                    canRedo: false,
                    heroNamespace: heroNamespace,
                    callbacks: MoodboardCanvasCallbacks(
                        onSelectionChanged: onCanvasSelectionChanged
                    )
                )
                .frame(width: 968, height: 720)
            }
            .frame(width: 1200, height: 720)
        }
    }

    @Test("MoodboardCanvasView clips zoomed nodes, group TextField, and context menus to its own bounds")
    func moodboardCanvasClipsZoomedHitTestingEvenWithoutSidebarZIndex() {
        let engine = PlaceholderCharkleEngine()
        let loader = ThumbnailImageLoader(engine: engine)
        let asset = AssetRecord(title: "Zoomed Hero", fileName: "hero.png", mediaKind: .image)
        let board = Self.makeZoomedOverflowBoard(asset: asset)

        var sidebarTappedCount = 0
        var latestCanvasSelection: Set<UUID> = []

        let harness = BareSideBySideMoodboardHarness(
            board: board,
            asset: asset,
            loader: loader,
            onTapSidebarAllItems: { sidebarTappedCount += 1 },
            onCanvasSelectionChanged: { latestCanvasSelection = $0 }
        )

        let hosting = NSHostingView(rootView: harness)
        hosting.frame = NSRect(x: 0, y: 0, width: 1200, height: 720)
        let window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 1200, height: 720),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.10))
        defer { window.orderOut(nil) }

        // 1. Clicking sidebar "全部素材" (SwiftUI x=100, y=128 -> AppKit y=720-128=592) must hit the
        //    sidebar button, NEVER select the zoomed moodboard asset or focus the group TextField.
        let sidebarAllItemsPt = NSPoint(x: 100, y: 720 - 128)
        let hitAtSidebar = hosting.hitTest(sidebarAllItemsPt)
        #expect(!(hitAtSidebar is NSTextField))
        Self.sendClick(in: window, at: sidebarAllItemsPt)
        #expect(sidebarTappedCount == 1)
        #expect(latestCanvasSelection.isEmpty)

        // 2. Right-clicking sidebar blank area covered by the zoomed asset node must NOT open the
        //    moodboard asset context menu.
        let sidebarBlankOverNodePt = NSPoint(x: 110, y: 720 - 240)
        let sidebarMenuTitles = Self.contextMenuTitles(in: window, hosting: hosting, at: sidebarBlankOverNodePt)
        #expect(!sidebarMenuTitles.contains("从情绪板移除"))
        #expect(!sidebarMenuTitles.contains("替换素材…"))

        // 3. Right-clicking the visible portion of the same zoomed node INSIDE the canvas must still
        //    resolve the moodboard asset context menu (canvas interaction remains intact).
        let insideCanvasNodePt = NSPoint(x: 232 + 90, y: 720 - 240)
        let canvasMenuTitles = Self.contextMenuTitles(in: window, hosting: hosting, at: insideCanvasNodePt)
        #expect(canvasMenuTitles.contains("从情绪板移除"))
    }

    @Test("MainWindowView sidebar All Items works in both expanded and collapsed modes when moodboard is zoomed in")
    func mainWindowSidebarNavigationNotHijackedByZoomedMoodboard() async {
        let suite = "com.charkle.tests.moodboard-hitclip.\(UUID().uuidString)"
        let (coordinator, defaults) = Self.makeIsolatedCoordinator(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let engine = PlaceholderCharkleEngine()
        let library = LibraryStore(engine: engine, coordinator: coordinator)
        let moodboards = MoodboardStore(engine: engine, saveDebounceDuration: .seconds(60), observeAppLifecycle: false)
        let syncAndAI = SyncAndAIStore(engine: engine)

        let asset = AssetRecord(title: "Board Card", fileName: "card.png", mediaKind: .image)
        library.allAssetsByID[asset.id] = asset
        let board = Self.makeZoomedOverflowBoard(asset: asset)
        _ = try? await engine.saveBoard(board)
        moodboards.activeBoard = board
        coordinator.activeMoodboardID = board.id
        coordinator.selectedDestination = .moodboard(board.id)

        let rootView = MainWindowView(
            coordinator: coordinator,
            library: library,
            moodboards: moodboards,
            syncAndAI: syncAndAI,
            onToggleNotch: {},
            onCaptureArea: {},
            onCollectClipboard: {}
        )
        .frame(width: 1200, height: 720)

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(x: 0, y: 0, width: 1200, height: 720)
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 1200, height: 720),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(150))
        defer { window.orderOut(nil) }

        // Ensure board stayed active after initial layout
        moodboards.activeBoard = board
        coordinator.selectedDestination = .moodboard(board.id)
        try? await Task.sleep(for: .milliseconds(80))

        // 1. Expanded sidebar: "全部素材" sits near y ~ 95..145 in SwiftUI coords (x ~ 110).
        //    Sweep a vertical column across the "全部素材" row and confirm clicking navigates
        //    to .allItems without selecting any moodboard node.
        var navigatedExpanded = false
        for swiftUIY in stride(from: 90.0, through: 150.0, by: 10.0) {
            let pt = NSPoint(x: 110, y: 720 - swiftUIY)
            #expect(!(hosting.hitTest(pt) is NSTextField))
            Self.sendClick(in: window, at: pt)
            if coordinator.selectedDestination == .allItems {
                navigatedExpanded = true
                break
            }
        }
        #expect(navigatedExpanded)
        #expect(moodboards.selectedCanvasNodeIDs.isEmpty)

        // 2. Return to the zoomed moodboard and collapse sidebar into the 76pt icon rail.
        coordinator.isSidebarCollapsed = true
        moodboards.activeBoard = board
        coordinator.selectedDestination = .moodboard(board.id)
        try? await Task.sleep(for: .milliseconds(150))

        // Collapsed rail "全部素材" icon sits near x = 38, y ~ 125..160 in SwiftUI coords.
        var navigatedCollapsed = false
        for swiftUIY in stride(from: 118.0, through: 168.0, by: 8.0) {
            let pt = NSPoint(x: 38, y: 720 - swiftUIY)
            #expect(!(hosting.hitTest(pt) is NSTextField))
            Self.sendClick(in: window, at: pt)
            if coordinator.selectedDestination == .allItems {
                navigatedCollapsed = true
                break
            }
        }
        #expect(navigatedCollapsed)
        #expect(moodboards.selectedCanvasNodeIDs.isEmpty)
    }

    @Test("CanvasInputCatcherView yields scroll/mouse events to tall floating overlay NSScrollViews and ignores hidden state")
    func freeformInputBridgeYieldsToFloatingScrollOverlay() throws {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let catcher = CanvasInputCatcherView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        var panCalls = 0
        var zoomCalls = 0
        catcher.onPanDelta = { _, _ in panCalls += 1 }
        catcher.onZoomDelta = { _, _ in zoomCalls += 1 }
        container.addSubview(catcher)

        // Simulate CollapsedSidebarFolderPeekOverlay: a 240x460 scroll view (> 45% of 600pt canvas height)
        // floating directly over the leading edge of the Moodboard canvas.
        let overlayScroll = NSScrollView(frame: NSRect(x: 0, y: 70, width: 240, height: 460))
        overlayScroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 1200))
        container.addSubview(overlayScroll)

        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 800, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        // 1. Floating tall NSScrollView (> 45% of canvas height) is recognized as an overlay scroll view
        //    so scrollWheel / magnify / middle-drag / Space-drag yield to it instead of hijacking canvas pan/zoom.
        #expect(catcher.isPointInsideEmbeddedScrollView(NSPoint(x: 120, y: 300), in: window))
        #expect(!catcher.isPointInsideEmbeddedScrollView(NSPoint(x: 500, y: 300), in: window))

        // Synthesize a real CGEvent scrollWheel event located over the overlay vs uncovered canvas.
        func makeScrollEvent(at windowPoint: NSPoint, deltaY: Int32 = 24) -> NSEvent? {
            guard let screen = window.screen ?? NSScreen.main else { return nil }
            let screenPt = window.convertPoint(toScreen: windowPoint)
            // CGEvent screen coordinates have origin at top-left of primary screen
            let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
            let cgPt = CGPoint(x: screenPt.x, y: primaryHeight - screenPt.y)
            guard let cg = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 2,
                wheel1: deltaY,
                wheel2: 0,
                wheel3: 0
            ) else { return nil }
            cg.location = cgPt
            return NSEvent(cgEvent: cg)
        }

        // 2. Over the tall floating NSScrollView -> scrollWheel must pass through (not consumed, no pan/zoom)
        let overlayScrollEvent = try #require(makeScrollEvent(at: NSPoint(x: 120, y: 300)))
        let overlayResult = catcher.handleLocalEvent(overlayScrollEvent, in: window)
        #expect(overlayResult != nil)
        #expect(panCalls == 0)
        #expect(zoomCalls == 0)

        // 3. Over uncovered canvas -> scrollWheel is consumed and pans the canvas
        let canvasScrollEvent = try #require(makeScrollEvent(at: NSPoint(x: 500, y: 300)))
        let canvasResult = catcher.handleLocalEvent(canvasScrollEvent, in: window)
        #expect(canvasResult == nil)
        #expect(panCalls > 0)

        // 4. When hidden -> must ignore events completely and pass them through untouched
        let countBeforeHide = panCalls
        catcher.isHidden = true
        let hiddenScrollEvent = try #require(makeScrollEvent(at: NSPoint(x: 500, y: 300)))
        let hiddenResult = catcher.handleLocalEvent(hiddenScrollEvent, in: window)
        #expect(hiddenResult != nil)
        #expect(panCalls == countBeforeHide)

        // 5. StageInteractiveBridge (used by GalleryFilmstripView & QuickLookOverlayView) likewise yields
        //    scroll wheel events to unrelated floating scroll overlays above the preview stage.
        catcher.isHidden = true
        let stageBridge = StageInteractiveBridge.BridgeNSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        container.addSubview(stageBridge, positioned: .below, relativeTo: overlayScroll)
        #expect(stageBridge.isPointInsideUnrelatedScrollView(NSPoint(x: 120, y: 300), in: window))
        #expect(!stageBridge.isPointInsideUnrelatedScrollView(NSPoint(x: 500, y: 300), in: window))
    }

    private static func findSubview<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
        if let match = root as? T { return match }
        for sub in root.subviews {
            if let found = findSubview(ofType: type, in: sub) {
                return found
            }
        }
        return nil
    }

    @Test("QuickLookOverlayView keeps top close button clickable even when media is zoomed to 400%")
    func quickLookTopCloseButtonStaysAboveZoomedStage() async throws {
        let suite = "com.charkle.tests.quicklook-zorder.\(UUID().uuidString)"
        let (coordinator, defaults) = Self.makeIsolatedCoordinator(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let engine = PlaceholderCharkleEngine()
        let library = LibraryStore(engine: engine, coordinator: coordinator)
        let moodboards = MoodboardStore(engine: engine, saveDebounceDuration: .seconds(60), observeAppLifecycle: false)
        let asset = AssetRecord(title: "Wide Poster", fileName: "poster.png", mediaKind: .image, pixelWidth: 1600, pixelHeight: 1200)
        library.allAssetsByID[asset.id] = asset
        coordinator.quickLookAssetID = asset.id
        coordinator.isInspectorVisible = false

        var closeCount = 0

        struct QuickLookHost: View {
            @Namespace private var ns
            let asset: AssetRecord
            let library: LibraryStore
            let moodboards: MoodboardStore
            let coordinator: AppCoordinatorStore
            let onClose: () -> Void

            var body: some View {
                QuickLookOverlayView(
                    asset: asset,
                    library: library,
                    moodboards: moodboards,
                    coordinator: coordinator,
                    syncAndAI: nil,
                    heroNamespace: ns,
                    onClose: onClose,
                    onStep: { _ in },
                    onCopyHex: { _ in },
                    onFilterByColor: { _ in }
                )
                .ignoresSafeArea(.all)
            }
        }

        let hosting = NSHostingView(
            rootView: QuickLookHost(
                asset: asset,
                library: library,
                moodboards: moodboards,
                coordinator: coordinator,
                onClose: { closeCount += 1 }
            )
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 900, height: 640)
        let window = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 900, height: 640),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(250))
        defer { window.orderOut(nil) }

        // Drive Quick Look's real StageInteractiveBridge to zoom the preview image to 400%
        // so the scaled surface extends behind the top bar and edges.
        let bridge = try #require(Self.findSubview(ofType: StageInteractiveBridge.BridgeNSView.self, in: hosting))
        bridge.onWheelZoom?(4.0)
        try? await Task.sleep(for: .milliseconds(80))

        // Top-trailing close button ("xmark", 28x28) sits at trailing 20pt (x ~ 866) inside the top bar.
        // performDismiss() waits 125ms in a MainActor Task before invoking onClose().
        for swiftUIY in [24.0, 32.0, 40.0] {
            Self.sendClick(in: window, at: NSPoint(x: 866, y: 640 - swiftUIY))
            try? await Task.sleep(for: .milliseconds(220))
            if closeCount > 0 { break }
        }
        #expect(closeCount == 1)
    }

    @Test("GalleryFilmstripView clips 400% zoomed preview stage so sidebar clicks and menus are never hijacked")
    func galleryFilmstripClipsZoomedPreviewStageFromSidebar() async throws {
        let engine = PlaceholderCharkleEngine()
        let loader = ThumbnailImageLoader(engine: engine)
        let asset = AssetRecord(title: "Filmstrip Hero", fileName: "filmstrip.png", mediaKind: .image, pixelWidth: 1600, pixelHeight: 1200)

        var sidebarTappedCount = 0

        struct FilmstripSideBySideHarness: View {
            let asset: AssetRecord
            let loader: ThumbnailImageLoader
            let onTapSidebar: () -> Void
            @State var selection: Set<UUID>

            var body: some View {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        Button("全部素材") {
                            onTapSidebar()
                        }
                        .buttonStyle(.plain)
                        .frame(width: 180, height: 40)
                        .contentShape(Rectangle())
                        .padding(.top, 220)
                        .padding(.leading, 16)
                        Spacer()
                    }
                    .frame(width: 232, height: 640, alignment: .topLeading)

                    GalleryFilmstripView(
                        assets: [asset],
                        folders: [],
                        boards: [],
                        activeMoodboardID: nil,
                        isQuickLookPresented: false,
                        autoPlayVideo: false,
                        loader: loader,
                        selectedAssetIDs: $selection,
                        topContentInset: 62,
                        resolveOriginalURL: { _ in nil },
                        onOpenQuickLook: { _ in },
                        onMarkOpened: { _ in },
                        onSetRating: { _, _ in },
                        onCopyAssets: { _ in },
                        onCutAssets: { _ in },
                        onRevealInFinder: { _ in },
                        onAddToMoodboard: { _, _ in },
                        onMoveToFolder: { _, _ in },
                        onTogglePinOffline: { _, _ in },
                        onTrashAssets: { _ in },
                        onRestoreAssets: { _ in }
                    )
                    .frame(width: 868, height: 640)
                }
                .frame(width: 1100, height: 640)
            }
        }

        let hosting = NSHostingView(
            rootView: FilmstripSideBySideHarness(
                asset: asset,
                loader: loader,
                onTapSidebar: { sidebarTappedCount += 1 },
                selection: [asset.id]
            )
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 1100, height: 640)
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 1100, height: 640),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(150))
        defer { window.orderOut(nil) }

        // Zoom the filmstrip stage to 400% so its transformed media extends far into the sidebar area.
        let bridge = try #require(Self.findSubview(ofType: StageInteractiveBridge.BridgeNSView.self, in: hosting))
        bridge.onWheelZoom?(4.0)
        try? await Task.sleep(for: .milliseconds(80))

        // Sidebar button placed directly adjacent to the zoomed stage must still click cleanly,
        // and right-clicking sidebar blank area must NOT open the filmstrip asset context menu.
        Self.sendClick(in: window, at: NSPoint(x: 100, y: 640 - 240))
        #expect(sidebarTappedCount == 1)

        let sidebarMenu = Self.contextMenuTitles(in: window, hosting: hosting, at: NSPoint(x: 100, y: 640 - 300))
        #expect(!sidebarMenu.contains("快速预览"))
        #expect(!sidebarMenu.contains("移至废纸篓"))
    }
}
