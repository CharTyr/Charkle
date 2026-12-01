# Implementation plan

Pre-flight (every build): `git ls-files --others --exclude-standard | grep ' 2\.'` must be empty (iCloud duplicate copies break builds).

Commits: one per stage below, each green on its gate. Order matters — later stages depend on earlier ones.

## Stage 1 — Core: readable originals layout + migration (R1)

- [ ] `MediaPipeline`: `storageFileName(for:)`, `originalDirectory(for:)`, new `originalPath`, `legacyOriginalPath`, `isOriginalCandidate(name:)`, `originalFile(forID:)`, `cachedOriginal`, `installOriginal`, `removeFiles`, `removeOriginalEntry(at:)`, `originalEntries`, `hasPotentiallyUncheckedAlphaOriginal`; index scan keeps directories; `recentInternalWrites` registry stamped by install/remove/stub writes.
- [ ] `MediaPipeline+Cache.swift`: eviction uses `removeOriginalEntry(at:)`.
- [ ] `MediaPipeline.migrateLegacyOriginals(_:)`; `LiveCharkleEngine.migrateOriginalsToReadableLayoutIfNeeded()`; protocol default + `PlaceholderEngine` stub.
- [ ] `CanvasSupport.decodeInternalCacheAssetID` accepts `Originals/<UUID>/<name>`.
- [ ] macOS `LibraryStore` startup triggers migration.
- [ ] Tests `ReadableOriginalsLayoutTests`: sanitizing (slash/colon/leading dot/long CJK/empty), import lands in `<UUID>/<name>`, legacy resolves, migration moves + idempotent + partial-failure keeps flag unset, renamed-in-dir fallback, `~$` lock file ignored, removeFiles/eviction remove dir, `originalEntries` counts both layouts, drag decode new path.
- Gate: `swift build --build-tests -Xswiftc -warnings-as-errors` + `swift test --skip-build --filter "MediaPipeline|ReadableOriginals|DragDrop|PerformanceCore|DriveSync"`.
- Rollback point A.

## Stage 2 — macOS: open with default app, double-click, rename with title (R2, R2b, R4b)

- [ ] `LibraryStore.openWithDefaultApp(_:preferStackPrimary:)`, `activateAssetFromDoubleClick`.
- [ ] `AssetRecord.prefersExternalOpenOnDoubleClick` (Core) + test (true: md/docx/xlsx/psd/svg/fig; false: pdf/jpg/gif/mp4/mp3/webloc/usdz).
- [ ] Context menus (masonry, compact, filmstrip, ring, moodboard node), inspector quick action, notch; `MasonryCallbacks.onOpenWithDefaultApp` + `onDoubleClickAsset`; rewire double-click sites; ⌘O command. Verify SF Symbols exist.
- [ ] Rename-with-title (R4b, design §8): Core `renameOriginalFile`, push rename collision handling, macOS preference + settings row + inspector Popconfirm.
- [ ] Tests: engine rename updates `fileName` + disk name + records `touchesLocation` op; cloud-only rename metadata-only; sanitizing; push renames remote (fake transport) with collision suffix; agent/batch title patches do not rename.
- Gate: build + `swift test --skip-build --filter "ContextMenu|CompactGallery|DragDrop|Notch|Rename|DriveSync"`.

## Stage 3 — Core sync: content upload + conflict → version stack (R4 sync part)

- [ ] `DriveSyncEngine`: drop webBookmark guard at `:729`, `:2915` (pending guard), `:3479` (push) for content replacement.
- [ ] Conflict branch in `reconcile`: new asset from remote content, `sync.pendingConflictStacks` state, report field.
- [ ] `LiveCharkleEngine`: drain pending conflicts after sync + at launch (`.join` → `.setPrimary` newer → `.updateMeta` note on the other); notification + toast hook.
- [ ] Tests (fake transport): non-bookmark content op → `replaceOriginal`; pending op + unchanged remote → no overwrite; pending op + changed remote → conflict asset + 2-member stack, primary by time (both orders), notes; next push uploads conflict asset as new file; bookmark behavior unchanged; existing `DriveSyncTests` / `MultiBackend*` / `SyncFastPath*` green.
- Gate: build + `swift test --skip-build --filter "DriveSync|MultiBackend|SyncFastPath|FastInitialSync|DocumentCoreAndVersionStack|ExternalEdit"`.
- Rollback point B (three guards + conflict branch are isolated).

## Stage 4 — macOS: external edit refresh (R4 local part)

- [ ] Core `refreshOriginalAfterExternalEdit(assetID:)` (+ protocol default, stub): internal-write window, size/mtime prefilter, hash compare, `media.refreshed`, document re-parse, vector + colours, field-scoped merge, `projectLocation: true`.
- [ ] App `OriginalsEditWatcher` (FSEvents, persisted `sinceWhen`, 2 s per-asset debounce) started after migration; thumbnail invalidation + record refresh.
- [ ] Tests: refresh updates hash/size/thumbnail and records `touchesContent` op; internal write ignored; equal hash no-op; user fields preserved under concurrent edit; candidate filter.
- Gate: build + `swift test --skip-build --filter "ExternalEdit|ReadableOriginals|VideoSpecInspector|VideoTechnicalMetadata"`.

## Stage 5 — Local import copy/move (R3) — Core + macOS

- [ ] Core `LocalImportTransfer` (`LocalImportMode`, `movableSources`, `trashVerifiedSources`, `sha256Hex`).
- [ ] macOS `LocalFileImportCoordinator` (surfaces, modifier override, NSAlert + suppression, finish toast), `AppCoordinatorStore.localImportMode`, `LibraryStore.localImportProtectedRoots()`.
- [ ] Wire drop sites (main window + notch), paste (`pasteIntoCurrentGalleryFolder(forceMove:)`, board paste, ⌘⌥V, menu item), `collectClipboard` background surface.
- [ ] Settings row (`LibrarySettingsPane`, section always visible) + onboarding storage-step row.
- [ ] Tests `LocalImportTransferTests`: movable filter (temp/data/sync roots/packages/PureRef/non-file/undeletable), verify+trash (match, mismatch, folder all-verified, folder partial), preference default/persistence, modifier mapping (⌥ copy, ⌘ move, both → nil).
- Gate: build + `swift test --skip-build --filter "LocalImport|DragDrop|NativeRedesign|Onboarding"`.

## Stage 6 — iOS (R5)

- [ ] `MobileAppStore`: migration call, `localImportMode`, open-in-other-app helper (download on demand).
- [ ] `MobileSettingsView` picker; `CaptureSheetView.importFiles` + iPad drop handlers with confirmation dialog and `LocalImportTransfer.trashVerifiedSources` inside security scope.
- [ ] `AssetDetailView` title save → rename prompt (`.confirmationDialog`), `MobileSettingsView` rename preference.
- [ ] `AssetDetailView` "用其他应用打开" (`UIDocumentInteractionController` representable inside the file).
- [ ] No new iOS source files (else register in `project.pbxproj`).
- Gate: `xcodebuild -project ios/CharkleMobile.xcodeproj -scheme CharkleMobile -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/charkle-ios-sim build` (exact flags from `.trellis/spec/ios/index.md:218`) + `swift test --skip-build --filter "Mobile"`.

## Stage 7 — Cross-platform docs + follow-up tasks (R6)

- [ ] `docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md` (structure in design §7), written from the implemented code (file:line anchors, exact strings, test names).
- [ ] `.trellis/spec/cross-platform/index.md` new section + link.
- [ ] `task.py create` Windows + Android follow-ups (planning) with PRDs referencing the doc and parity acceptance lists.
- [ ] Repository purity check: no external product names, no personal absolute paths in tracked files.

## Stage 8 — Verification & finish

- [ ] Full gate: `swift build --build-tests -Xswiftc -warnings-as-errors`, `swift test --skip-build`, `node scripts/test-figma-plugin.cjs`, iOS simulator build.
- [ ] Manual smoke on the real library (record `ls Originals | wc -l` before migration): migration result; drag in under each mode + ⌥/⌘; ⌘V / ⌘⌥V from Finder; drag out to Finder; ⌘O; double-click psd/docx/pdf/jpg; edit a psd in its default app → thumbnail + next sync uploads.
- [ ] Phase 3: spec updates (`backend` media layout + sync content/conflict rules; `frontend` import/open contracts), commits per stage, journal.

Risky files: `MediaPipeline.swift`, `MediaPipeline+Cache.swift` (data loss if removal paths are wrong), `DriveSyncEngine.swift` (remote overwrite/conflict), `LocalImportTransfer.swift` (trashing user files). Each has dedicated tests before UI wiring.
