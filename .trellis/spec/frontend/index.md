# Frontend Development Guidelines (`CharkleApp` & `CharkleCanvas`)

> Executable contracts and macOS SwiftUI + AppKit UI conventions for Charkle's desktop app, high-FPS virtualized masonry canvas, freeform moodboard studio, gallery/Quick Look preview parity, hover muted playback, and hardware Notch Shelf.

---

## Architecture Summary

- **Targets**:
  - `Sources/CharkleCanvas/` (`@MainActor` default isolation): High-FPS AppKit-backed `VirtualizedMasonryView`, freeform `MoodboardCanvasView`, `EditorialLayoutSolver`, `FigmaBridgeExporter`, `ThumbnailImageLoader`, `HoverMediaPreview`, `CanvasSupport` (`HorizontalWheelScrollRedirector`, `StageInteractiveBridge`).
  - `Sources/CharkleApp/` (`@MainActor` default isolation): SwiftUI desktop shell, collapsible sidebar, Gallery Filmstrip view, Inspector, Quick Look rich viewers, hardware MacBook Notch Shelf, `@Observable` domain stores, bundled duotone icon system & motion tokens.
- **Platform**: macOS 15+ (Swift 6.2, Apple Silicon). Restrained Apple Liquid Glass (`charkleLiquidGlass`), gallery-first visual hierarchy, 120 FPS interaction discipline.

---

## Guidelines Index

| Guide | Description | Status |
|-------|-------------|--------|
| [macOS Native Design & Component Spec](../macos/native-design-system.md) | Canonical macOS 15–26/27 native shell, anti-slop geometry, `CharkleControls` primitives, AppKit bridges, SwiftPM UI selections, and 120fps zero-flicker motion contracts | Active |
| [Directory Structure](./directory-structure.md) | `CharkleCanvas` and `CharkleApp` layout, resource bundling, component placement | Active |
| [Component Guidelines](./component-guidelines.md) | SwiftUI composition, duotone SVG icons, macOS menu color swatches, Notch morphing clip contract, rich viewers | Active |
| [AppKit Bridge Guidelines](./appkit-bridge-guidelines.md) | SwiftUI↔AppKit drag/drop rules, `nonisolated isFlipped`, multi-item drag, pasteboard caching, GPU zoom animations, viewport hit-test clipping & floating ScrollView yielding | Active |
| [State Management](./state-management.md) | `@Observable` domain stores, derived caches, `@ObservationIgnored` + `isolated deinit`, isolated canvas camera state | Active |
| [Type Safety](./type-safety.md) | Swift 6 `@MainActor` isolation, typed drag envelopes (`CharkleDragIdentifiers`), exhaustive enums | Active |
| [Quality Guidelines](./quality-guidelines.md) | Motion discipline, Reduce Motion, Light/Dark parity, idle CPU `< 1%`, verification gates | Active |

---

## Pre-Development Checklist

Before editing `Sources/CharkleApp/` or `Sources/CharkleCanvas/`:

- [ ] Never attach `.onDrag` onto a macOS SwiftUI `Button` (use `.onTapGesture` + `.onDrag { ... } preview: { ... }`).
- [ ] Mark `override nonisolated var isFlipped: Bool { true }` on any flipped AppKit `NSView` that calls `beginDraggingSession`.
- [ ] In internal multi-item drops (`SidebarView.handleDrop`, `MoodboardCanvasView.handleCanvasDrop`), short-circuit `.fileURL` providers once internal IDs are decoded so files are never re-imported as duplicates.
- [ ] Never sort `allAssetsByID.values` inside a SwiftUI `View.body` — read precomputed store caches (`library.cachedRecentActivityAssets`).
- [ ] For macOS `.contextMenu` color icons, render `NSImage` with `isTemplate = false` (`CharkleIconCache.shared.menuFolderIcon`).
- [ ] Keep Notch Shelf content at its fixed final target width inside `.clipShape(shape)` with `animatableData` on both shell and rim paths.
- [ ] In `InspectorView`, resolve image metadata synchronously via `library.resolvedImageMetadata(for:)` and keep `AssetThumbnailSurface` gated by `loadedAssetID == asset.id` so switching assets never flickers.
- [ ] Never rely on `.clipped()` alone for hit-test containment on zoomed/panned stages or scrollable panes — always pair `.clipped().contentShape(Rectangle())` (before `.allowsHitTesting(isVisible)` on collapsible panes), keep explicit `.zIndex` layering (`centerWorkspace` `0`, `SidebarView` / `InspectorView` / Quick Look chrome `10`, resize dividers `20`), and yield AppKit local event monitors to unrelated overlay `NSScrollView`s (`!self.isDescendant(of: sv)`).

---

## Original Open, Local Import & External Edits

See the [shared specification](../../../docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md) for the user-facing behavior and file lifecycle.

### Open and rename

- Route **用默认应用打开** from the masonry, filmstrip, ring and compact galleries, inspector, moodboard, and Notch Shelf through [`LibraryStore.openWithDefaultApp(_:preferStackPrimary:)`](../../../Sources/CharkleApp/Stores/LibraryStore.swift#L1527). Use the selection when the clicked item is selected. Cards use the stack primary and deduplicate IDs. A specific version row passes `preferStackPrimary: false`. [⌘O](../../../Sources/CharkleApp/CharkleAppEntry.swift#L1123) invokes the same action for the current selection and is disabled without one.
- Wire `onDoubleClickAsset` to `LibraryStore.activateAssetFromDoubleClick`. It uses [`prefersExternalOpenOnDoubleClick`](../../../Sources/CharkleCore/Contracts/CoreModels.swift#L2775) for design files and non-PDF documents, then falls back to Quick Look if opening fails. Keep Space, Return, and the explicit preview action wired to `onOpenQuickLook`.
- [`AppCoordinatorStore.renameFileWithTitle`](../../../Sources/CharkleApp/Stores/AppCoordinatorStore.swift#L469) stores `ask | always` under the local defaults key `charkle.renameFileWithTitle` (default `ask`). [`InspectorView.commitSingleAssetTitle`](../../../Sources/CharkleApp/Views/InspectorView.swift#L3408) saves the title first, then prompts or renames according to the preference.

### Local import

- Capture [`LocalFileImportCoordinator.modifierOverride()`](../../../Sources/CharkleApp/Services/LocalFileImportCoordinator.swift#L13) synchronously in the drop handler before any `Task` hop. If the drop callback supplies a captured modifier snapshot, pass it to `modifierOverride(for:)`. Option (`⌥`) selects copy, Command (`⌘`) selects move, Command+Option (`⌘⌥`) selects link, and no modifier uses the saved preference.
- Run `prepare` → ingest(`plan.inputs`) → `finish(plan, created: created, coordinator: coordinator)`. A `nil` plan cancels ingest. Pass `plan.inputs` to ingest so `.link` maps eligible external files/folders to `.linkedFileURL`, and pass the returned created records to `finish` so only verified hashes authorize a move (or summarize linked imports). Use `.mainWindow` for external file import into the main gallery, compact view, sidebar folders and inbox, and moodboard, including ordinary paste. Keep internal reordering on its own path. Use `.background` for Notch Shelf and global clipboard capture, where `.ask` resolves to copy while `.link`/`.move` preferences and modifier overrides are honored.
- [⌘⌥V / 粘贴并移动](../../../Sources/CharkleApp/CharkleAppEntry.swift#L1197) specifies `.move` and `⌃⌥⌘V / 粘贴并连接` specifies `.link` for eligible external files in the main window. Preserve text editing and the existing internal copy and cut routes. [`AppCoordinatorStore.localImportMode`](../../../Sources/CharkleApp/Stores/AppCoordinatorStore.swift#L473) stores `ask | copy | move | link` on macOS under the local defaults key `charkle.localImportMode` (default `ask`). Settings and onboarding bind to that same preference.
- For linked originals (`asset.isLinkedOriginal`), [`LibraryStore.resolveFinderFileURL(for:)`](../../../Sources/CharkleApp/Stores/LibraryStore.swift#L1465) reveals the external source file directly, [`InspectorView`](../../../Sources/CharkleApp/Views/InspectorView.swift#L1790) displays `已连接` (or `云端（原路径未就绪）` / `原文件未找到`) without prompting to rename the external source file on title edits, and `LibraryStore` refreshes externally opened or selected linked originals on `NSApplication.didBecomeActiveNotification` instead of holding persistent `FSEventStream`s on external volumes.

### Watcher lifecycle

- [`LibraryStore.startOriginalsWatcherIfNeeded()`](../../../Sources/CharkleApp/Stores/LibraryStore.swift#L266) awaits the readable layout migration before starting `OriginalsEditWatcher` for the live engine. Stop the watcher in minimal capture mode and restart it on return to the full library. On termination or store teardown, cancel pending startup and stop the active watcher.

---

## Data Safety, Recovery & Unsaved Moodboard Guards (R1 / R2 / R4)

See [State Management](./state-management.md#runtime-startup-state-machine--blocking-recovery-r2) for full state-machine and AppKit delegate contracts:

- **R4 Permanent Delete Feedback (C5)**: [`LibraryStore.permanentlyDeleteAssets(_:)`](../../../Sources/CharkleApp/Stores/LibraryStore.swift#L2835) calls `permanentlyDeleteTrashedAssets(ids:)`, evicts only `result.deletedIDs`, and formats toasts via [`LibraryStore.permanentDeleteToast(for:fallbackError:)`](../../../Sources/CharkleApp/Stores/LibraryStore+PermanentDeleteToast.swift#L20) (counting both `skippedNonTrashedIDs` and `missingIDs` into skipped count `M`). Quick Look must dismiss/advance only when `result.deletedIDs.contains(id)`.
- **R2 Blocking Recovery Page (C6 / D1 / D5)**: [`LibraryRecoveryView`](../../../Sources/CharkleApp/Views/LibraryRecoveryView.swift#L8) renders full-bleed with `.ignoresSafeArea(.all)`, `CharkleWindowDragArea()` (`88pt` leading traffic-light clearance), `CharkleDisclosureGroup` for expandable technical details, `CharkleTheme.text(.title)` (`20pt`) / `CharkleTheme.text(.caption, design: .monospaced)` (`12pt`) adhering to the 4-step typography audit, and the 3 desktop actions (`重试` / `打开所在位置` / `退出`).
- **R1 Moodboard Unsaved Surfaces & Leave Paths**: [`MoodboardUnsavedGuardViews.swift`](../../../Sources/CharkleApp/Views/MoodboardUnsavedGuardViews.swift) renders the persistent top-right unsaved glass pill (`未保存 | 重试`), the Inspector hairline failure row, and the D2 blocking modal (`zIndex(400)` + `Escape` = `留在此处`), with `showsSaveStatusBanner` passed to `MoodboardCanvasView` for narrow-width palette-strip clearance. All 5 leave paths (switch/create board, leave moodboard destination, enter minimal Notch mode, close main window via `MainWindowCloseGuardBridge`, quit / update relaunch) MUST route through `MoodboardLeaveGuard`.

---

## Quality Check (Run Before Finish)

```bash
swift build --build-tests -Xswiftc -warnings-as-errors
swift test --skip-build
./scripts/build-dmg.sh --rebuild
```
