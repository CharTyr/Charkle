# Design — readable originals, open-with-default-app, local import mode

## 1. Readable originals layout (`CharkleCore/Media/MediaPipeline.swift`)

### Layout

```
Originals/
  <UUID>/<storageFileName>      ← new (authoritative)
  <UUID>.<ext>                  ← legacy (read-compatible, migrated away)
```

### Contracts (all inside `MediaPipeline`; public signatures unchanged)

| API | New behavior |
|-----|--------------|
| `static storageFileName(for fileName: String) -> String` (new, internal + tested) | Replace `/ : \` and control chars with `-`; trim whitespace; strip leading `.`; keep extension (ASCII alnum ≤ 16, original casing); truncate stem until whole name ≤ 255 UTF-8 bytes; empty → `Original[.ext]`. |
| `originalDirectory(for id: UUID) -> URL` (new) | `originals/<UUID>/` |
| `originalPath(for:)` | `originalDirectory/<storageFileName(asset.fileName)>` |
| `legacyOriginalPath(for:)` (new, private) | Old formula `originals/<UUID>.<safeExt>` |
| `cachedOriginal(for:)` | 1) exact new path; 2) exact legacy path; 3) `originalFile(forID:)` (index / dir scan). Read-only, never renames. |
| `originalFile(forID:)` (new, private) | `OriginalDirectoryIndex.lookup(stem:)` → if result is a directory, resolve inside it with the §5 candidate rules (single `readdir`), else the flat file. |
| `installOriginal(_:for:moveSource:)` | `createDirectory(originalDirectory)`, write/replace destination as today, then remove `previous` (legacy flat file or old-name file inside dir) when it differs. |
| `removeFiles(for:)` | Remove the original file **and** the `<UUID>/` directory; legacy flat file removed as before. |
| `removeOriginalEntry(at:)` (new) | Remove file; if parent is a `<UUID>` dir under `originals`, remove the dir too. Used by cache eviction instead of raw `removeItem`. |
| `originalEntries()` | Flat `<UUID>.<ext>` files as today + `<UUID>/` dirs (url = first visible regular file, bytes = its size). |
| `hasPotentiallyUncheckedAlphaOriginal(for:)` | Uses `originalFile(forID:)`; extension check on the resolved file. Per-asset dir scan only happens on the "not yet probed" path (bounded by `checkedOpaqueAlpha`). |
| `OriginalDirectoryIndex.scanDirectory` | Keep `d_type` so directories map stem→name too; lookup returns the dir URL, caller resolves inside. |

Index invalidation: creating/removing `<UUID>/` changes `Originals/` mtime, so the existing mtime/ctime/size check keeps working; file renames *inside* a per-asset dir don't touch the index (resolved by direct scan).

### Migration

- `MediaPipeline.migrateLegacyOriginals(_ assets: [(id: UUID, fileName: String)]) -> (moved: Int, failed: Int)`: for each asset whose legacy flat file exists (exact legacy path, or index-resolved flat file), `createDirectory` + `moveItem` to `originalPath`. If the destination already exists, the new one wins and the legacy file is removed. Invalidate index at the end.
- `LiveCharkleEngine.migrateOriginalsToReadableLayoutIfNeeded() async -> Int` (protocol method with default `{ 0 }` in the protocol extension + `PlaceholderEngine`): guarded by state `migration.readableOriginalsV1`; reads `(id, fileName)` for all assets incl. trashed; runs the pipeline migration on a `@concurrent` helper; sets the flag only when `failed == 0`.
- macOS `LibraryStore` startup calls it in the same background block that runs `upgradeLegacyXiaohongshuCoversIfNeeded()` (`LibraryStore.swift:~246`); iOS `MobileAppStore` calls it when the library opens (§6).
- Concurrency: renames are atomic on the same volume. A concurrent `installOriginal` for the same asset either wins (migration sees destination exists → drops legacy) or loses (its `previous` removal hits a missing file; `try?`). Open file descriptors (playback) survive a rename.

### Internal drag detection (`CharkleCanvas/CanvasSupport.swift`)

`decodeInternalCacheAssetID(from:)` additionally accepts `…/Originals/<UUID>/<anything>` (parent is a UUID, grandparent is `Originals`).

## 2. Open with default app (`CharkleApp`)

- `LibraryStore.openWithDefaultApp(_ ids: [UUID]) async -> (opened: Int, failed: Int)`: dedupe through `deduplicatedPrimaryAssetIDs`, resolve via existing `resolveOriginalURL(for:)` (engine `originalURL`, downloads on demand), `NSWorkspace.shared.open(url)` each. Never falls back to thumbnails.
- One shared callback shape `onOpenWithDefaultApp: ([UUID]) -> Void` added next to `onRevealInFinder` in `MasonryCallbacks` (`VirtualizedMasonryView`), `GalleryFilmstripView`, `GalleryRingView`, `MoodboardCanvasView`/`MoodboardNodeViews`; `CompactIndexGalleryView`, `InspectorView`, `NotchShelfView` call the store directly like their reveal action does. Wiring in `MainWindowView` passes the selection when the clicked asset is selected (same rule as copy).
- Menu command: `CommandGroup(replacing: .newItem)` gains "用默认应用打开" ⌘O, enabled when the coordinator has a selection, routed through the existing coordinator→main-window action pattern used by "移至废纸篓".
- Toast on failure: "无法打开：原文件不可用".

### Double-click routing (D7)

- `AssetRecord.prefersExternalOpenOnDoubleClick: Bool` (CharkleCore, pure: `mediaKind == .designFile || (mediaKind == .document && ext(fileName) != "pdf")`) — unit-tested, shared so every surface uses one rule.
- Double-click is split from the shared Quick Look callback instead of changing `onOpenQuickLook` (which also backs Space / Return / "速览" menu):
  - `VirtualizedMasonryView`: `MasonryCallbacks.onDoubleClickAsset: (AssetRecord) -> Void`, defaulting to `onOpenQuickLook`; the `clickCount == 2` branch (`:4508`) calls it. Return/Space keep `onOpenQuickLook`.
  - `CompactIndexGalleryView.onDoubleClickCard`, `GalleryFilmstripView` (`:548`), `GalleryRingView` (`:174`), `InspectorView` similar items (`:373`), `MoodboardCanvasView` node (`:864`): call a shared app-level helper instead of `onOpenQuickLook` directly.
- App helper `LibraryStore.activateAssetFromDoubleClick(_ asset:, quickLook: (AssetRecord) -> Void) async`: if `prefersExternalOpenOnDoubleClick` → `openWithDefaultApp([asset.id], preferStackPrimary: <card vs. version row>)`; on failure toast + `quickLook(asset)`. Otherwise `quickLook(asset)`.
- `openWithDefaultApp` gains `preferStackPrimary: Bool = true` (same convention as `copyAssetsToPasteboard`) so a compact-view version row opens that exact version.
- Canvas targets (`CharkleCanvas`) don't depend on `CharkleApp`: they expose the double-click callback; the decision lives in the App wiring (`MainWindowView`, `NotchShelfView`).

## 3. Local import mode

### Shared core (`Sources/CharkleCore/Import/LocalImportTransfer.swift`, new, Foundation-only, used by macOS + iOS)

```swift
public enum LocalImportMode: String, CaseIterable, Codable, Sendable { case ask, copy, move }   // + localized titles
public struct LocalImportMoveReport: Sendable { moved, unverified, failed: Int }

public enum LocalImportTransfer {
  public static func movableSources(in inputs: [CaptureInput], protectedRoots: [URL], fileManager: FileManager = .default) -> [URL]   // pure
  @concurrent public static func trashVerifiedSources(_ sources: [URL], importedHashes: Set<String>) async -> LocalImportMoveReport
  public static func sha256Hex(of url: URL) throws -> String        // same streaming digest as MediaPipeline.digests
}
```

- `movableSources`: `.fileURL` inputs whose resolved path exists, is a regular file or non-package directory, is not a PureRef scene / recognized material package, is `isDeletableFile`, and is not under any protected root. Comparison on standardized, symlink-resolved paths with a trailing `/`. Callers pass roots: library data dir, `FileManager.temporaryDirectory`, caches dir, and on macOS `/private/var/folders`, `/private/tmp`, sync roots from `DriveSyncConfig` (`localLibraryPath`, iCloud folder/custom path, gdirect `mountPath`); on iOS the app container.
- `trashVerifiedSources`: files → SHA-256 ∈ hashes → `FileManager.trashItem` (macOS Trash / iOS Recently Deleted). Directories → enumerate (skip `.DS_Store`, `._*`, `Icon\r`, `.localized`); every remaining entry a verified regular file → trash the directory once; otherwise trash only verified files. Trash failure (provider unsupported, no permission) → counted as `failed`, source untouched. Never `removeItem`.

### macOS (`Sources/CharkleApp/Services/LocalFileImportCoordinator.swift`, new)

```swift
enum Surface { case mainWindow, background }          // background = notch shelf + global clipboard hotkey
static func modifierOverride() -> LocalImportMode?     // read synchronously in the drop/paste handler: ⌥ → .copy, ⌘ → .move, both/neither → nil
@MainActor static func prepare(_ inputs: [CaptureInput], surface: Surface, override: LocalImportMode?, coordinator: AppCoordinatorStore, protectedRoots: [URL]) async -> Plan?   // nil = cancelled
@MainActor static func finish(_ plan: Plan, created: [AssetRecord], coordinator: AppCoordinatorStore) async
```

- Preference: `AppCoordinatorStore.localImportMode` (UserDefaults `Keys.localImportMode`, default `.ask`); settings and onboarding bind to it.
- `prepare`: no movable sources → copy. `override` wins (no prompt). Else `.copy` / `.move` → that. `.ask` → `.background` resolves to copy; `.mainWindow` shows an `NSAlert` sheet on the key main window (fallback app-modal): "要复制还是移动这 N 项？" / "移动会在导入成功并核对一致后，把原文件移到废纸篓。", buttons 复制（默认）/ 移动 / 取消, suppression checkbox "记住我的选择" → writes the preference.
- `finish`: only when the plan is move and `created` is non-empty → `LocalImportTransfer.trashVerifiedSources(plan.movableSources, importedHashes: Set(created.map(\.contentHash)))` → one toast with counts. Empty `created` (ingest failed) → nothing touched.
- `LibraryStore.localImportProtectedRoots() async -> [URL]` builds the macOS root list.

Call-site pattern (drop and paste):

```swift
let override = LocalFileImportCoordinator.modifierOverride()        // synchronous, before any Task hop
Task {
  guard let plan = await LocalFileImportCoordinator.prepare(inputs, surface: .mainWindow, override: override, ...) else { return }
  let created = await library.ingest(...)                           // unchanged
  await LocalFileImportCoordinator.finish(plan, created: created, coordinator: coordinator)
}
```

Drop sites: `MainWindowView.handleExternalDrop` (regular inputs; PureRef branch untouched), moodboard canvas drop (`MainWindowView.swift:3551`), `SidebarView` external drops (`:2446`, `:2528`), compact view / filmstrip external drops, notch (`NotchShelfView.swift:671`, `NotchShelfController` Finder-fileURL path — not the file-promise temp path) with `.background`.

Paste:
- `MainWindowView.pasteIntoCurrentGalleryFolder(forceMove: Bool = false)` and the moodboard `onPasteIntoBoard` non-internal branch: wrap the `ClipboardCollector.extractInputs` result with the pattern above (`override: forceMove ? .move : nil`). Internal copy/cut branches unchanged.
- ⌘⌥V: handled next to the existing ⌘V route in the main window key monitor (`MainWindowView.swift:~3971`), plus a hidden-shortcut menu item "粘贴并移动" in `CommandGroup(after: .pasteboard)`; text-editing first responders keep their own ⌘⌥V.
- `CharkleAppEntry.collectClipboard` uses `.background`.

## 4. Settings & onboarding UI

- `LibrarySettingsPane` "导入与整理" section always renders; first row "本地文件导入方式" with a 3-segment picker (`CharkleControls` segmented primitive if one exists, else native `.segmented`), subtitle "移动：导入成功后原文件移到废纸篓". Existing package-import / dedup rows keep their conditions.
- `OnboardingView.storageStep`: a card row "拖入本地文件时" with the same picker under the location chooser.

## 5. External edit refresh (R4)

### Which file is "the original" inside `<UUID>/`

`MediaPipeline.isOriginalCandidate(name:)` (pure, tested) rejects: hidden (`.`-prefixed incl. `.~lock*`, `.sb-*`), `~$*` (Office lock), names ending `~`, `*.tmp`, `*.swp`. Resolution order inside the dir: exact `storageFileName(asset.fileName)` → otherwise the single remaining candidate; with several candidates and no exact match, the most recently modified one. Used by `cachedOriginal`, `originalEntries`, migration and the watcher. Extra files in the dir are never imported and are removed with the dir on delete/eviction.

### Watcher (`CharkleApp/Services/OriginalsEditWatcher.swift`, macOS only)

- `FSEventStream` on `Originals/` with `kFSEventStreamCreateFlagFileEvents | UseCFTypes | NoDefer`, latency 1 s, `sinceWhen` = last processed event ID persisted in UserDefaults (`originalsWatcher.lastEventID`, per library directory) so edits made while Charkle was closed are replayed at launch. On `kFSEventStreamEventFlagMustScanSubDirs` / history gaps it does nothing extra (no full rescan) and just resumes.
- Maps event paths `Originals/<UUID>/<name>` → asset ID (ignores legacy flat files and non-candidate names), coalesces per ID with a 2 s quiet-period debounce, then calls `engine.refreshOriginalAfterExternalEdit(assetID:)`; on a non-nil result invalidates `thumbnailLoader` for the ID and refreshes the record in `LibraryStore`.
- Lifecycle: started by `LibraryStore` after the engine is live (after the layout migration finishes), stopped on deinit / library switch.

### Engine (`LiveCharkleEngine`, platform-neutral Core)

`refreshOriginalAfterExternalEdit(assetID:) async throws -> AssetRecord?` (protocol + default `nil`, `PlaceholderEngine` stub):

1. Skip when `media.recentInternalWrites.contains(id, within: 15 s)` — a lock-protected registry stamped by `installOriginal`, `removeFiles`, migration and bookmark stub writes (covers import, sync download, migration).
2. Load asset; skip if trashed or no `cachedOriginal`. Cheap prefilter: skip when file size == `fileSizeBytes` and mtime ≤ `updatedAt` (covers replayed history for files Charkle itself wrote last session).
3. `MediaPipeline.digests(file)`; equal to `contentHash` → nil.
4. `media.refreshed(asset, from: file)` (re-renders thumbnails/preview, dims, duration, rich metadata) + local colour/feature-print analysis via the same path `persistRemoteMedia` uses; documents re-parse through the existing document parser into `document_content_cache`.
5. Transaction: re-read latest record, apply only original-refresh-owned fields (`contentHash`, `fileSizeBytes`, `mimeType`, dims, duration, colours, `mergeRefreshedRichMetadata`) — never user fields (`notes`, `tags`, `rating`, `versionStack`, `pinnedOffline`, `isTrashed`, `videoClipAnnotations`), per the cross-platform spec rule — and `saveAssetLocally(..., projectLocation: true)` so the delta `touchesContent`; save vector.
6. Post `libraryDidEnrichInBackground`.

Render failure → throw, nothing saved (retried on the next event).

### Sync generalization (`DriveSyncEngine`)

- Push (`uploadPhysical`, `:3479`): `replacesOriginal = changedContent.contains(id)` for every media kind (was webBookmark-only) → existing `replaceOriginal` + `bindUploadedAsset`.
- Pull (`:2915`): skip remote content for any asset with a pending local content op (was webBookmark-only), so an unpushed edit is never overwritten.
- Secondary backend mirror (`:729`): same generalization for `replacement`.
- Safety: pulls persist with `projectLocation: false` and are excluded from push (`:3427`), so downloads never re-upload. Existing bookmark tests must keep passing; new test: a non-bookmark local content op triggers `replaceOriginal` on a fake transport and a pending one blocks the pull overwrite.

### Conflict → version stack (D10, D13)

- Detection in `reconcile` (pull), at the existing pending-content guard (`:2915`): `existing` has a pending local content op **and** `Self.contentChanged(before: previous, after: file, existing:)` is true → conflict. (Pending but remote unchanged → keep the guard's `continue`. Web bookmarks → unchanged behavior, no conflict copy.)
- Conflict branch: download the remote file to staging with the same transport download helper the pull already uses, create a **new** asset from it (new UUID, same `folderID`, `driveFileID = nil`, title/fileName from the remote name, thumbnails rendered via the normal ingest pipeline), commit with `projectLocation: true` so it uploads as a new remote file in this cycle's push. The existing asset keeps its `driveFileID` and its local edit is pushed by `replaceOriginal` → identity stays stable on every device (other devices receive the local edit on the same asset ID and the remote edit as the new asset).
- Record `{existingID, conflictID, localModifiedAt (original mtime), remoteModifiedAt (RemoteDriveFile.modifiedTime)}` in DB state `sync.pendingConflictStacks` (survives a crash/quit) and in the sync report.
- After the sync call returns (and at launch for leftovers), `LiveCharkleEngine` drains the list: `manageVersionStack(.join, assetIDs: [conflictID], targetAssetOrGroupID: existing group or ID)`, then `.setPrimary` on the newer one (`remoteModifiedAt > localModifiedAt` → conflict asset; ties → local), then `.updateMeta` on the other with `changeNote` `"同步冲突 · 另一台设备于 yyyy-MM-dd HH:mm 保存"` (conflict asset) or `"同步冲突 · 本机于 yyyy-MM-dd HH:mm 保存"` (existing). Stack metadata then syncs like any user stack edit. Post `libraryDidEnrichInBackground` + toast hook "发现同步冲突，已把两个版本都保留在「历史版本」里".
- Known gap (documented): a remote change landing between the inventory fetch and the push is still overwritten by `replaceOriginal`; conditional upload is out of scope.
- Tests (fake transport, `DriveSyncTests` style): conflict creates the new asset + pending record; drain produces a 2-member stack with correct primary and note for both time orderings; next push uploads the new asset as a new file and replaces the original; bookmark keeps old behavior.

## 6. iOS (`ios/CharkleMobile`, no new source files → no pbxproj changes)

- `MobileAppStore`: on library open call `engine.migrateOriginalsToReadableLayoutIfNeeded()`; `localImportMode` stored in UserDefaults (default `.ask`).
- `MobileSettingsView` "采集与快捷使用" section: picker 每次询问 / 复制 / 移动 with footnote "移动：导入成功后，原文件移到「最近删除」".
- `CaptureSheetView.importFiles` and iPad `.dropDestination(for: URL.self)` handlers (`MasonryGalleryView.swift:2995` and stack drop `:1569`, `MobileCompactIndexGalleryView.swift:339/845`): resolve mode → `.ask` presents `.confirmationDialog` (复制 / 移动 / 取消) → ingest → if move, `LocalImportTransfer.trashVerifiedSources` while the security scopes are still held → toast "已移动 N 项；M 项来源不支持移动，已保留原文件". Protected roots = app container.
- `AssetDetailView`: menu action "用其他应用打开" → resolve original via the store (download on demand) → `UIDocumentInteractionController(url:)` `presentOpenInMenu` via a small representable inside `AssetDetailView.swift` (named original from R1).
- Conflict stacking and content upload come from shared `CharkleCore` sync; the mobile store reloads on the existing post-sync notification.

## 7. Cross-platform documentation

- `docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md` mirroring `docs/WINDOWS_DOCUMENT_SYNC_SPEC.md`: §1 wire behavior (content replace for all kinds, pending-content guard, conflict detection → new asset + version stack join, newest-primary rule, `changeNote` strings, upload order, race caveat); §2 local original layout + sanitizing + migration + candidate-file filter; §3 external-edit detection (self-write exclusion, debounce, hash compare, refresh fields); §4 open/double-click rule and rename-file-with-title rule; §5 local import copy/move (movable rules, hash verify, trash/recycle, modifiers, paste); §6 platform mapping (Windows: `SHFileOperation`/`IFileOperation` recycle bin, `ShellExecute` default app, `ReadDirectoryChangesW`; Android: SAF `DocumentsContract.deleteDocument` when supported, `Intent.ACTION_VIEW` + `FileProvider`, no in-place external edit → document why); §7 required tests per platform.
- `.trellis/spec/cross-platform/index.md`: new section "Readable Originals, External Edits & Local Import" with the binding rules and a link.
- `task.py create` follow-ups: `windows-readable-originals-edit-sync-import-mode` and `android-readable-originals-edit-sync-import-mode` (planning), PRDs pointing at the doc and listing parity acceptance.

## 8. Rename file with title (R4b)

- Core `LiveCharkleEngine.renameOriginalFile(assetID:toTitle:) async throws -> AssetRecord` (+ protocol default, `PlaceholderEngine` stub): `newFileName = MediaPipeline.storageFileName(for: title + "." + currentExt)`; same as current → return unchanged. Transaction: re-read latest, set `fileName` (records an op whose delta `touchesLocation`, so the next push renames the remote file via the existing move/rename job at `DriveSyncEngine.swift:~3486`). On disk: if a local original exists, `moveItem` inside `<UUID>/` to the new name (stamp `recentInternalWrites`); cloud-only → metadata only.
- Remote name collisions: the push rename job must go through `nextAvailableFileName` (already used by `replaceOriginal`) for every transport; add it there if the move path lacks it. Test with the mounted-volume/local transport fake.
- `MediaPipeline.cachedOriginal` already tolerates a name mismatch inside `<UUID>/`, so a crash between DB update and disk rename self-heals on the next install/migration pass.
- Preference `renameFileWithTitle: ask | always` (macOS `AppCoordinatorStore`, iOS `MobileAppStore`; UserDefaults, default `ask`). Settings row in `LibrarySettingsPane` "导入与整理" and iOS `MobileSettingsView`.
- macOS UI: `InspectorView.commitSingleAssetTitle` → after `applyPatch` succeeds, if the derived file name differs and the asset is not a web bookmark: `always` → call rename; `ask` → `CharklePopconfirm` anchored to the title field: "把文件也改名为「…」？", 重命名文件 / 保持原文件名, plus a "以后都这样" toggle (small accessory added to `CharklePopconfirmCard` if it has none). iOS: `AssetDetailView.saveTitle` / title+notes sheet → `.confirmationDialog` with 重命名文件 / 总是重命名 / 保持原文件名.
- Only these two user-driven entry points call rename; AI tagging, MCP agents, batch patches never do.

## Compatibility & rollback

- Sync generalization changes remote behavior for every backend: a local content change now overwrites the remote file (previously only bookmarks). Other platforms see a normal remote content change and re-download. Rollback = restore the webBookmark guard (three conditions).

- On-disk format change is local-only (sync wire, `.charkle/` remote layout, thumbnails unchanged). Older builds would not find migrated originals and would re-download them from cloud (or show missing for local-only libraries) → rollback = ship a build that keeps reading the new layout. No DB schema change; one new state key.
- Windows / Android / Web code unaffected by this task (they follow later via `docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md`). iOS shares the Core code and runs the same migration.

## As built (deviations from this design)

The shipped behaviour is recorded in `docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md`; §7.4 there lists every place it differs from this design. The main ones:

- Eviction removes only the resolved original and keeps Save As siblings (recorded in `.charkle-preserved-siblings` so they never resolve as the original); macOS asset deletion sends siblings to the Trash, iOS removes them (no in-place opening there).
- Eviction also skips originals with a pending content op, un-uploaded conflict copies, and files whose size differs from the record or that changed after the last `original_cache` touch.
- External-edit prefilter trusts only size/mtime verified in the current process (not `updatedAt`). A file that rendered before and now fails is left alone; a format that never had a preview records hash and size only.
- A content op whose original is missing or changed again is skipped for that asset instead of failing the sync.
- A conflict copy is persisted during pull and uploads on the next push; the original's remote file may be replaced in the current cycle.
- Move import never touches ancestors of protected roots, rescans a folder before trashing it whole, and reports unverified and untrashable sources separately.
