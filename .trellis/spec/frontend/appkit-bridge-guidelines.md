# AppKit Bridge, Drag-and-Drop & High-FPS Canvas Guidelines

> Hard-won macOS SwiftUI ↔ AppKit contracts preventing crashes, swallowed drags, duplicate imports, and frame drops.

---

## Scenario 1: Never Wrap macOS `.onDrag` Views Inside a SwiftUI `Button`

### 1. Scope / Trigger
- Trigger: Any SwiftUI view on macOS that supports both click and `.onDrag` (Sidebar folder tree rows, Moodboard Candidate Pool cards, Quick Add cards, Gallery Filmstrip thumbnails).

### 2. Why It Fails
- On macOS SwiftUI, `Button` runs an internal mouse-down tracking loop (`DragGesture(minimumDistance: 0)` equivalent) that claims mouse events and **completely blocks `.onDrag`**.
- Putting a `Button` on the row body or chevron leaves zero draggable pixels on parent folders and breaks drag-out from Candidate Pool / Quick Add.

### 3. Wrong vs Correct
```swift
// WRONG: Button swallows mouseDragged — .onDrag will never fire on macOS!
Button {
    handleClick(item)
} label: {
    ThumbnailCard(item)
}
.buttonStyle(.plain)
.onDrag { makeProvider(item) }

// CORRECT: Use .onTapGesture + .contentShape + .onDrag with crisp preview
ThumbnailCard(item)
    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .onTapGesture {
        handleClick(item)
    }
    .onDrag {
        makeProvider(item)
    } preview: {
        DragPreviewPill(item)
    }
```

- Reference implementations: `SidebarView.folderTreeRow`, `InspectorView.swift` (Candidate Pool, Quick Add, Similar Items), `GalleryFilmstripView.swift` (filmstrip cards).

---

## Scenario 2: `override nonisolated var isFlipped: Bool { true }` (CRITICAL SWIFT 6 CRASH GUARD)

### 1. Scope / Trigger
- Trigger: Selecting many items (e.g., `⌘A` in Inbox) and dragging them out of `MasonryDocumentView` (`VirtualizedMasonryView.swift`) triggered `EXC_BREAKPOINT (SIGTRAP)` in `_dispatch_assert_queue_fail` -> `_swift_task_checkIsolatedSwift` -> `@objc MasonryDocumentView.isFlipped.getter` on Thread 11 (`com.apple.root.user-interactive-qos`).

### 2. Root Cause & Contract
- When `NSView.beginDraggingSession(with:event:source:)` receives many `NSDraggingItem`s, AppKit invokes `-[NSView convertRect:toView:]` concurrently via `dispatch_apply` on background worker threads, which calls `isFlipped`.
- Under Swift 6 with `.defaultIsolation(MainActor.self)`, a plain `override var isFlipped: Bool { true }` emits a MainActor executor assertion that crashes the app immediately on that worker thread.
- **Rule**: Every flipped `NSView` subclass in `CharkleCanvas` and `CharkleApp` MUST declare:
  ```swift
  override nonisolated var isFlipped: Bool { true }
  ```

---

## Scenario 3: Multi-Item Internal Drag & Duplicate-Import Prevention

### 1. Scope / Trigger
- Trigger: Dragging 2–1,000+ selected assets from `VirtualizedMasonryView` into a Sidebar folder, Moodboard canvas, or external app (Finder/Figma).

### 2. Contract (`VirtualizedMasonryView.startCardDragSession`, `SidebarView.handleDrop`, `MoodboardCanvasView.handleCanvasDrop`)
- **Source (`startCardDragSession`)**:
  - Item `0` ALWAYS carries `CharkleDragIdentifiers.encode(assetIDs: ids)` for all selected IDs on the private `internalPasteboardType`. Register that type at internal destinations. The private payload prevents Finder from interpreting an ID-only item or a cloud file promise as a text clipping.
  - Export every distinct Version Stack primary in selection order. Use real thumbnail images only for the top 4 stacked previews and a shared 2×2 placeholder for the rest. Keep `session.draggingFormation = ids.count > 1 ? .pile : .default`.
  - Publish an immediate `.fileURL` for a locally cached original. For a cloud-only original, `MasonryOriginalFilePromise` MUST be a direct `NSFilePromiseProvider` subclass passed straight to `NSDraggingItem(pasteboardWriter:)` — never wrap `NSFilePromiseProvider` inside a separate `NSPasteboardWriting` object, because AppKit's drag machinery only routes `filePromiseProvider(_:writePromiseTo:completionHandler:)` writes to an `NSFilePromiseProvider` that is itself the dragging item's pasteboard writer. Override `writableTypes(for:)`, `writingOptions(forType:pasteboard:)`, and `pasteboardPropertyList(forType:)` to offer the built-in file promise types first, plus a lazy (`.promised`) `.fileURL` and the eager (`[]`) private `internalPasteboardType` on item `0`. Because `NSFilePromiseProvider`'s internal `_dataProviderForType:` drops `.promised` extra types during `writeObjects`, attach an `NSPasteboardItemDataProvider` for `.fileURL` onto each cloud `NSPasteboardItem` in `session.draggingPasteboard` right after `beginDraggingSession` (rearm an empty promise in the common run-loop modes and again when its download settles).
  - **Lazy `.fileURL` hover vs. drop contract**: While the left mouse button is still down (`NSEvent.pressedMouseButtons & 1 != 0`: hover/validation — macOS Finder reads `public.file-url` during hover), return `nil` immediately and never wait. After mouse-up (real drop), return the local original URL immediately if already finished; otherwise wait up to a single drag-session-shared deadline (~45 s from the first drop-time wait) by pumping the main run loop in short slices (`RunLoop.current.run(mode: .modalPanel, before: ...)`, keeping `DispatchQueue.main` / `MainActor` / `.common` timers / Core Animation commits alive so the download activity UI stays responsive while blocking user input and preventing nested drag sessions; off-main threads use a plain timed wait, and reentrant main-thread requests continue processing the run loop under the same deadline). Never publish thumbnail or preview URLs as originals.
  - Start background prefetch at drag start through `OriginalDownloadCenter` (shared per asset, bounded concurrency, visible in the activity panel). Promise writes run on a bounded background `OperationQueue`, publish Finder file `Progress`, and never overwrite an existing file. Track queued promises from `operationQueue(for:)` separately from active writers and post-mouse-up URL reads. Merge both representations by asset ID and summarize once after the drag ends and the requested deliveries settle. Use a short grace period for unaccepted drops with no requests. For accepted drops or receivers that request only a subset, close the request window after 45 seconds and wait for queued and active deliveries. Keep download completion separate from delivery. Preserve write failures and delivery timeouts in the activity panel even when the download succeeds.
  - Acquire an in-memory cache lease (`OriginalCacheLease`) for ALL exported primary IDs (both locally cached and cloud) before looking up cached files, without writing the DB at drag start. Retain the lease until 60 seconds after the drag ends. If a file promise destination is already occupied, save to a unique numeric sibling (`名称 2.ext`), complete the promise with `CocoaError(.fileWriteFileExists)` so receivers never read the placeholder, and count it as failed with the actual saved filename.
- **Receivers (`SidebarView.handleDrop`, `MoodboardCanvasView.handleCanvasDrop`)**:
  - Register `CharkleDragIdentifiers.internalDragUTType` for SwiftUI destinations. Inspect the private drag type first, followed by `.plainText` from other drag sources, for `CharkleDragIdentifiers.decodeFolderIDs` / `decodeAssetIDs`.
  - **CRITICAL**: Once `!internalIDs.isEmpty` or `!draggedFolderIDs.isEmpty`, skip all remaining `.fileURL` / `.url` / `.image` providers and NEVER execute `onDropExternalOntoFolder` / `onDropExternalInputs`. This prevents duplicate imports and avoids synchronous waits for external file URLs on an internal drop.

---

## Scenario 4: Zero Pasteboard IPC in High-Frequency Drag & Poll Loops (`NotchShelfController.swift`)

- **Problem prevented**: Reading `pasteboard.string(forType: .string)` or `pasteboard.pasteboardItems` on every `draggingUpdated` (60–120 Hz) or 100ms timer tick triggers synchronous XPC IPC to macOS `pboard`, causing severe drag stutter.
- **Required pattern**:
  1. Key cached inspection state (`isInternal`, `itemCount`, `hasDroppable`) strictly on `pasteboard.changeCount` (O(1) integer check).
  2. In `NotchDropHostingView.draggingUpdated`, fire `onDragEntered` / `onDragExited` ONLY on hit-rect edge transitions (`lastReportedInsideCard` flip), never on every mouse move pixel.
  3. Keep drag arrival zone (`NotchDropGeometry.isPointInDragTriggerZone`, relaxed band below the physical notch to avoid Mission Control / Spaces conflict) strictly separated from drop acceptance (`NotchDropGeometry.strictCardRect`).

---

## Scenario 5: High-FPS AppKit Masonry & Interruptible GPU Zoom (`VirtualizedMasonryView.swift`)

- **Live scroll (`isLiveScrolling == true`)**: ZERO animations (`stripLayoutAnimations()`), pure `CALayer` recycling from `reusePool`, O(log N) binary-search `visibleItems(minY:maxY:)`.
- **Zoom (`magnify(with:)`, `⌘ + scrollWheel`, toolbar slider) & Layout Switch**:
  - Always pass `animate: !reduceMotion` in `handleInteractiveZoom` (never gate on `abs(scaleFactor - 1.0) > 0.04`, which suppresses `⌘ + scroll` animations!).
  - Chain interruptible GPU `CABasicAnimation`s (`MasonryTileLayer.animateFrameTransition`) starting from `layer.presentation()?.frame ?? oldRect` with ease-out `CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)`.
  - Guard `updateNSView` round-trips with `isRecentPinch = (CFAbsoluteTimeGetCurrent() - lastInteractiveZoomAt) < 0.26` so syncing `callbacks.onZoomColumnWidth` back to SwiftUI never cancels the active GPU animation.

---

## Scenario 6: Fixed Max-Size Notch `NSPanel`, Event Bridges & Hover Muted Preview

- **Never call `panel.setFrame` during Notch expand / collapse / compact↔full-gallery morph (`NotchShelfController.swift`, `NotchShelfState.swift`)**:
  - Size the fixed transparent `NSPanel` ONCE per screen to `maxPanelShapeWidth × maxPanelCardHeight` (plus shadow margins) and keep `activeWindowRectProvider` strictly in **unflipped AppKit window coordinates** (`y = 0` at bottom, `maxY` at top bezel). NEVER compare `NSHostingView`'s flipped `convert(sender.draggingLocation, from: nil)` (`y = 0` at top) against an unflipped `strictCardRect`, or compact-mode drags inside a taller fixed panel will completely miss the visible black capsule!
  - **Stale `NSPasteboard(.drag)` guard**: macOS never clears `NSPasteboard(name: .drag)` after a drag ends; always track `baselineDragChangeCount` when `NSEvent.pressedMouseButtons == 0` and only trigger proactive drag-open when `currentDragChangeCount != baselineDragChangeCount`. Always debounce hover-to-open (~`240ms` continuous dwell) so casual sweeps past the menu bar never pop the Notch Shelf open.
  - Pin compact and full-gallery sub-views to their own settled inner dimensions inside `.clipShape(NotchShellShape)` and put the drop shadow strictly on the pure-black background shape layer rather than the full clipped subtree.
- **Always-fresh SwiftUI → AppKit event bridges (`StageInteractiveBridge`, `HorizontalWheelScrollRedirector` in `CanvasSupport.swift`)**:
  - Never install an `NSEvent.addLocalMonitorForEvents` closure once in SwiftUI `.onAppear` that captures `struct View` `let` properties (`assets`, `isQuickLookPresented`, `asset`) — they go stale on view updates. Inject fresh closures on every `updateNSView` and tear down in both `dismantleNSView` and `isolated deinit`.
  - Attach `HorizontalWheelScrollRedirector()` to horizontal thumbnail strips (`NotchShelfView`, `GalleryFilmstripView`) so standard vertical wheel scrolls horizontally without requiring `Shift` while preserving native trackpad horizontal gestures.
- **Hover-to-play muted video & GIF preview (`HoverMediaPreview.swift`)**:
  - Enforce a `140ms` dwell debounce, single active preview, strict local-cache-only lookup (`ThumbnailImageLoader.resolveLocalCachedOriginalURL` -> `engine.cachedOriginalURL`, never triggering cloud downloads), `AVQueuePlayer.isMuted = true`, off-main-thread `CGImageSource` GIF frame decoding, and immediate teardown on live scroll, pointer down, Quick Look open, or exit.

---

## Scenario 7: Viewport Hit-Test Clipping, Explicit Pane Z-Order & Floating ScrollView Yielding

### 1. Scope / Trigger
- Trigger: Any macOS SwiftUI container that scales, translates, positions, or scrolls interactive subviews beyond its layout bounds (`MoodboardCanvasView` / `FreeformCameraViewport` / `FreeformSelectionHandlesLayer` / `FreeformMultiSelectionBoxOverlay` / `FreeformConnectorLabelsLayer`, `GalleryFilmstripView`, `QuickLookOverlayView`, `MainWindowView` 3-pane `HStack`, `SidebarView` `ScrollView`), plus AppKit `NSEvent.addLocalMonitorForEvents` bridges (`CanvasInputCatcherView` in `FreeformInputBridge.swift`, `StageInteractiveBridge.BridgeNSView` in `CanvasSupport.swift`).

### 2. Why It Fails
- **`.clipped()` and `.clipShape(...)` clip visuals ONLY on macOS SwiftUI** — they do **not** clip descendant hit-testing for `Button` clicks, `TapGesture` / `DragGesture`, `.contextMenu`, `.onHover`, or embedded AppKit `NSTextField` controls (such as `BoardGroupFrameView`'s title field).
- In `MainWindowView`'s 3-pane `HStack`, `centerWorkspace` follows `SidebarView` at default `zIndex(0)`. When a user zooms into a Moodboard (or Gallery Filmstrip) and a transformed node, group `TextField`, resize/rotate handle, or connector label extends into `x < 0`, clicking sidebar buttons like **全部素材** or right-clicking sidebar blank space hits the visually clipped canvas node instead of the sidebar.
- Placing `.contentShape(Rectangle())` **after** `.allowsHitTesting(isVisible)` on an animated collapsible drawer (`SidebarView` / `InspectorView`) allows hit-testing to remain active while the drawer animates closed.
- In `QuickLookOverlayView`, placing the top bar before `mediaStage` in a `VStack` at equal `zIndex(0)` lets a zoomed image paint over and intercept clicks on the close button (`xmark`) and top controls.
- In `CanvasInputCatcherView` / `StageInteractiveBridge`, gating local event monitors solely on `bounds.contains(localPoint)` (or restricting embedded scroll detection to `< 45%` of canvas height) steals scroll-wheel, magnify, middle-drag, and Space-drag events from tall floating overlay `NSScrollView`s mounted above the stage (such as `CollapsedSidebarFolderPeekOverlay`).

### 3. Executable Contracts
- **Hit-test containment**: Every clipped zoomed/panned/scrollable viewport container MUST pair `.clipped()` with `.contentShape(Rectangle())`:
  - `MoodboardCanvasView`: `freeformInfiniteStage` (both inner return and root mount) and the outer overlay `ZStack`, plus `.onHover { if !$0 { hoverState.clearAll() } }` on `freeformInfiniteStage` to clear hover ports immediately when the pointer exits the canvas.
  - `MainWindowView`: `SidebarView` inner frame + animated width slot, `centerWorkspace`, and `InspectorView` animated width slot.
  - `SidebarView`: both collapsed and expanded `.scrollIndicators(.hidden)` `ScrollView`s.
  - `GalleryFilmstripView`: zoomed `stageMediaContent` container `ZStack`.
  - `QuickLookOverlayView`: left media stage `ZStack` and right `InspectorView` animated width slot.
- **Modifier order on collapsible panes**: Always apply `.clipped().contentShape(Rectangle())` **before** `.allowsHitTesting(isVisible)` / `.disabled(!isVisible)`.
- **Explicit z-index hierarchy**:
  - `MainWindowView` 3-pane `HStack`: `centerWorkspace` = `0`, `SidebarView` & `InspectorView` = `10`, `sidebarResizeDivider` & `inspectorResizeDivider` = `20`, floating `CollapsedSidebarFolderPeekOverlay` = `145`.
  - `QuickLookOverlayView`: left stage = `0`, right `InspectorView` = `10`, `quickLookInspectorResizeDivider` = `20`; inside the left stage, top title bar (normal & collapsed cinema reveal strip), `VideoClipAnnotationPanel`, `floatingBottomHUD`, and stepping chevrons = `10` above `mediaStage`.
- **AppKit local event monitor overlay yielding**:
  - `CanvasInputCatcherView` (`FreeformInputBridge.swift`) and `StageInteractiveBridge.BridgeNSView` (`CanvasSupport.swift`) MUST guard against `isHiddenOrHasHiddenAncestor` and empty `bounds`, and yield when `window.contentView?.hitTest(windowPoint)` walks up to an `NSScrollView` with `sv.documentView != nil && !self.isDescendant(of: sv)` (no arbitrary height-ratio threshold).

### 4. Wrong vs Correct
```swift
// WRONG: .clipped() leaves zoomed canvas nodes & NSTextField intercepting SidebarView clicks/menus,
// and .allowsHitTesting before .contentShape leaks hits during hide animations.
HStack(spacing: 0) {
    SidebarView(...)
        .allowsHitTesting(isSidebarVisible)
        .frame(width: isSidebarVisible ? sidebarWidth : 0)
        .clipped()
    centerWorkspace
        .clipped()
}

// CORRECT: Clip hit-testing to viewport bounds before .allowsHitTesting and enforce explicit pane zIndex.
HStack(spacing: 0) {
    SidebarView(...)
        .frame(width: isSidebarVisible ? sidebarWidth : 0)
        .clipped()
        .contentShape(Rectangle())
        .allowsHitTesting(isSidebarVisible)
        .zIndex(10)
    sidebarResizeDivider.zIndex(20)
    centerWorkspace
        .clipped()
        .contentShape(Rectangle())
        .zIndex(0)
}
```

### 5. Tests Required
- `Tests/CharkleTests/MoodboardViewportHitTestRegressionTests.swift` (real `NSWindow` + `NSHostingView` event dispatch):
  1. `moodboardCanvasClipsZoomedHitTestingEvenWithoutSidebarZIndex`: 400% zoomed node + group `TextField` cannot intercept adjacent sidebar button clicks, `hitTest`, or sidebar blank-area context menus, while inside-canvas node context menu still resolves.
  2. `mainWindowSidebarNavigationNotHijackedByZoomedMoodboard`: real `MainWindowView` clicks on **全部素材** in both expanded and collapsed (`76pt`) sidebar navigate to `.allItems` with empty `moodboards.selectedCanvasNodeIDs`.
  3. `freeformInputBridgeYieldsToFloatingScrollOverlay`: tall (`> 45%` height) floating `NSScrollView` receives scroll/mouse input instead of panning/zooming `CanvasInputCatcherView` or `StageInteractiveBridge`, uncovered canvas still pans, and hidden bridge ignores events.
  4. `quickLookTopCloseButtonStaysAboveZoomedStage`: driving `StageInteractiveBridge.onWheelZoom?(4.0)` to 400% zoom still lets the top-trailing close button invoke `onClose`.
  5. `galleryFilmstripClipsZoomedPreviewStageFromSidebar`: 400% zoomed `GalleryFilmstripView` never hijacks adjacent sidebar clicks or context menus.
