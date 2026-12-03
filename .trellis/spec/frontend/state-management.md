# Frontend State Management

> `@Observable` domain store boundaries, precomputed view caches, isolated canvas interaction state, and observer cleanup in Swift 6.2.

---

## Store Topology (`Sources/CharkleApp/Stores/` & `Runtime/`)

`AppCoordinatorStore` and `AppUpdateStore` live on `CharkleRuntime`. The three data-backed domain stores (`LibraryStore`, `MoodboardStore`, `SyncAndAIStore`), plus `ExtensionBridgeController` and `MoodboardLeaveGuard`, live strictly inside [`CharkleLiveSession`](../../../Sources/CharkleApp/Runtime/CharkleRuntimeSession.swift#L8) and are constructed **only** when `CharkleRuntime.state` is `.ready(session)` (never in `.recovery`):

| Store | Owns | Must NOT Own |
|-------|------|--------------|
| `AppCoordinatorStore` | Selected destination, `isSidebarCollapsed`, `galleryLayoutMode`, `galleryColumnWidth`, active sheet/popover flags, QuickLook playlist, active moodboard ID, toasts, `pendingMoodboardLeavePrompt` | Asset records or SQLite queries |
| `LibraryStore` | `assets` (+ `assetsRevision`), `allAssetsByID`, `cachedRecentActivityAssets`, `folders`, `smartFolders`, `tagCounts`, `inboxCount`, `filter`, `selectedAssetIDs`, `similarAssets`, social media extraction | UI modal flags or canvas camera |
| `MoodboardStore` | `boards`, `activeBoard`, `saveState`, `hasUnsavedChanges`, `candidatePool`, undo/redo stacks, `swappingNodeID`, AI agent step stream | Library filter state |
| `SyncAndAIStore` | `syncStatus`, `syncConfig`, `aiConfig`, `typeSafeConfig`, `cacheStats`, `cloudUsage` | Gallery selection state |

---

## Mandatory Performance Patterns

### 1. Never Sort or Filter Full Library Inside SwiftUI `body`
- **Problem prevented**: Calling `allAssetsByID.values.filter(...).sorted(...)` inside `NotchShelfView.body` ran O(N log N) sorting twice per frame on the main thread during drag highlights and hover updates.
- **Required pattern**: Maintain precomputed derived arrays inside `LibraryStore` (e.g., `cachedRecentActivityAssets`, rebuilt inside `rebuildRecentActivityCache()` on `refreshAll()` / `refreshRichAsset()`, and updated O(1) in `markAssetOpened(_:)`). Views read the cached array directly.

### 2. Isolate High-Frequency Canvas Camera & Hover State (`MoodboardCanvasView.swift`)
- Keep 60–120 Hz trackpad pan/zoom/hover mutations in dedicated `@Observable` sub-objects (`FreeformCameraState`, `FreeformHoverState`) so continuous pointer motion never invalidates `MoodboardCanvasView.body` or re-renders toolbars.

### 3. `@Observable` + `NotificationCenter` Observer Cleanup (Swift 6.2)
- Store `NSObjectProtocol` tokens with `@ObservationIgnored` and tear them down in `isolated deinit` (see `LibraryStore.swift` observing `CharkleCoreNotifications.libraryDidEnrichInBackground`):
  ```swift
  @ObservationIgnored private var enrichmentObserver: NSObjectProtocol?

  isolated deinit {
      if let token = enrichmentObserver {
          NotificationCenter.default.removeObserver(token)
      }
  }
  ```

### 4. Incremental Masonry Invalidation
- `LibraryStore.assets` increments `assetsRevision &+= 1` in `didSet`. Pass `assetsRevision` into `VirtualizedMasonryView` so `AppKitMasonryRepresentable` can compare a lightweight `MasonryAssetsSignature` in O(1) instead of diffing thousands of `AssetRecord` structs on every SwiftUI update.

---

## Runtime Startup State Machine & Blocking Recovery (R2)

- **No Production Stub Fallback**: [`CharkleRuntime`](../../../Sources/CharkleApp/CharkleAppEntry.swift#L13) models startup as a mutually exclusive [`CharkleRuntimeState`](../../../Sources/CharkleApp/Runtime/CharkleRuntimeSession.swift#L146): `.ready(CharkleLiveSession)` or `.recovery(LibraryStartupFailure)`. Production code MUST NEVER fall back to `PlaceholderCharkleEngine()`.
- **Structural Zero-Write Isolation in `.recovery`**:
  - `activeSession == nil`: `LibraryStore`, `MoodboardStore`, `SyncAndAIStore`, `ExtensionBridgeController`, `NotchShelfController`, `GlobalHotkeyManager`, `OriginalsEditWatcher`, cloud sync listeners, and HTTP MCP server are never instantiated or started.
  - `CharkleAppDelegate.applicationWillFinishLaunching` forces `.regular` activation policy in recovery (even when `launchInMinimalCaptureMode` is enabled) so [`LibraryRecoveryView`](../../../Sources/CharkleApp/Views/LibraryRecoveryView.swift#L8) appears immediately.
  - `MenuBarExtra` shows read-only recovery actions (`显示恢复窗口` / `退出 Charkle`), and `.commands` disables all library/capture/settings shortcuts.
  - Settings panes (`ExtensionsSettingsPane`, `ExternalAgentsSettingsPane`) consume `@Environment(\.charkleExtensionBridge)` with a safe optional fallback to `CharkleRuntime.shared.activeSession?.extensionBridge`.
- **In-Place Recovery Retry (`retryOpenLibrary()`)**:
  - [`CharkleRuntime.retryOpenLibrary()`](../../../Sources/CharkleApp/CharkleAppEntry.swift#L172) runs the injected `engineFactory` off the main thread; on success it constructs a fresh `CharkleLiveSession`, transitions `state = .ready(session)` (re-keying `MainWindowView.id(session.id)`), and boots AppKit services.
  - Unit tests MUST pass `useIsolatedTestServices: true` to `CharkleRuntime` / `CharkleLiveSession` (skipping production `KeychainStore()` and AppKit background services) to avoid macOS Keychain ACL hangs.

---

## Moodboard Draft Retention, Auto-Retry & Leave Interception (R1)

- **Revision-Based Draft Retention (`MoodboardStore`)**:
  - Track `documentEditRevision`, `lastPersistedRevision`, and `editSessionToken` (`@ObservationIgnored`); `hasUnsavedChanges` is `activeBoard != nil && documentEditRevision > lastPersistedRevision`.
  - Serialize writes through `inFlightSaveTask` (`flushPendingSaveImpl(forceRetryIfInFlightFailed:)`, `MoodboardStore.swift:338`), never clearing dirty state before `engine.saveBoard(snapshot)` succeeds.
  - **C1 Auto-Retry Backoff**: On save failure, retain `activeBoard` in memory, transition `saveState` to `.failed(message:retryAttempt:nextRetryAt:)`, and retry indefinitely along `[3s, 6s, 12s, 30s]` (30s capped). Pause auto-retry on `didResignActive` / `didHide`, trigger one immediate retry on `didBecomeActive` / `didUnhide`, and **never** spam transient error toasts on retry failures.
  - **C2 Silent Viewport Persistence**: [`persistViewportQuietly(center:zoom:)`](../../../Sources/CharkleApp/Stores/MoodboardStore.swift#L722) never increments `documentEditRevision`, skips independent writes while `hasUnsavedChanges` is true (merged into the main save instead), never flips `saveState` to `.failed`, and never blocks leaving.
  - **Overwrite & Switch Protection**: `reloadActiveBoardIfNeeded(id:)` checks `!hasUnsavedChanges` both before and after `await engine.fetchBoard(id: id)`. `openBoard`, `createBlankBoard`, `createBoardFromSelection`, and `confirmProposal` defensively run `flushPendingSave()` first and abort without mutating `activeBoard` if persistence fails.
- **Unified Leave Guard & AppKit Hooks (`MoodboardLeaveGuard`)**:
  - [`MoodboardLeaveGuard`](../../../Sources/CharkleApp/Runtime/MoodboardLeaveGuard.swift#L9) posts `MoodboardCanvasNotifications.willCheckUnsavedChanges` (flushing active note/group/inspector drafts) and resigns first responder synchronously, returns immediately when `!hasUnsavedChanges`, otherwise attempts one C3 save (`flushPendingSave()`), and on failure presents the D2 3-button modal (`重试保存` / `放弃修改` / `留在此处`, with native `NSAlert` fallback when no main window is visible).
  - Window close interception uses standalone `MainWindowCloseGuardBridge` + [`MainWindowCloseGuardDelegate`](../../../Sources/CharkleApp/Runtime/MoodboardLeaveGuard.swift#L210), which preserves and forwards all non-close `NSWindowDelegate` methods via `responds(to:)` / `forwardingTarget(for:)`.
  - [`CharkleAppDelegate.applicationShouldTerminate(_:)`](../../../Sources/CharkleApp/CharkleAppEntry.swift#L1065) returns `.terminateLater` when unsaved changes exist, invokes the leave guard, and guarantees a single `NSApp.reply(toApplicationShouldTerminate:)` call; menu-bar quit must call `NSApp.terminate(nil)` directly without calling `markTerminating()` prematurely.
