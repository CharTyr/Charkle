# Backend Development Guidelines (`CharkleCore` & `CharkleCLI`)

> Executable contracts and coding conventions for Charkle's nonisolated Swift 6.2 core library, SQLite database, media pipeline, sync engine, AI/Vision intelligence, and CLI/MCP helper.

---

## Architecture Summary

- **Targets**: `Sources/CharkleCore/` (library, `nonisolated`, links `sqlite3`) and `Sources/CharkleCLI/` (CLI + stdio MCP server executable `charkle-cli`, bundled at `Contents/Helpers/charkle`).
- **Toolchain**: Swift 6.2 (`swift-tools-version: 6.2`), macOS 15+, `NonisolatedNonsendingByDefault`, `InferIsolatedConformances`.
- **Zero UI Coupling**: `CharkleCore` must never import `SwiftUI`. Only AppKit/CoreGraphics/ImageIO/AVFoundation/SceneKit/QuickLookThumbnailing/Vision headless APIs are permitted inside `Media/` and `Intelligence/`.

---

## Guidelines Index

| Guide | Description | Status |
|-------|-------------|--------|
| [Directory Structure](./directory-structure.md) | Target layout, module seams, protocol-first boundaries | Active |
| [Database Guidelines](./database-guidelines.md) | SQLite WAL/FTS5, JSON payload storage, recursive folder queries, backward-compatible `Codable` | Active |
| [Error Handling](./error-handling.md) | Typed errors, cancellation, partial-ingest rollback, cycle & deletion guards | Active |
| [Logging Guidelines](./logging-guidelines.md) | `os.Logger` categories, `.private` redaction, credential & PII zero-leak policy | Active |
| [Quality Guidelines](./quality-guidelines.md) | Swift 6 concurrency gates, Vision throttling, rich media contracts, verification & Release signing | Active |

---

## Pre-Development Checklist

Before editing `Sources/CharkleCore/` or `Sources/CharkleCLI/`:

- [ ] Read `Sources/CharkleCore/Contracts/CoreModels.swift` and `CoreServiceProtocols.swift` before changing cross-layer models or engine methods.
- [ ] Verify whether new `Codable` fields need backward-compatible `init(from:)` defaults for existing user SQLite payloads.
- [ ] Keep `PlaceholderEngine.swift` in sync whenever `CharkleEngineProtocol` or `FilterCriteria` changes.
- [ ] Route all Apple Vision requests through `IntelligenceEngine.analyze(...)` (`VisionConcurrencyGate`), never directly onto an unbounded concurrent queue.
- [ ] Never log or commit `Resources/GoogleOAuthClient.json`, API keys, OAuth tokens, Keychain payloads, or signing certificate identities.

---

## Scenario: Original Files, Content Sync & Local Import

### 1. Scope / Trigger

Apply these rules when changing Apple Core original access, edited-file sync, manual file renaming, or local import cleanup. The [shared specification](../../../docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md) defines the wire behavior, naming rules, and platform mappings.

### 2. Signatures

- [`MediaPipeline`](../../../Sources/CharkleCore/Media/MediaPipeline.swift#L516) owns paths and mutations. Use `cachedOriginal(for:)` to read the current file (falling back to external linked originals via `<LibraryDataDir>/LinkedOriginals/<UUID>.json`), `storedOriginal(for:)` / `hasStoredOriginal(for:)` when mutating or inspecting strictly library-managed `Originals/<UUID>/` files, `originalPath(for:)` for the expected destination, `installOriginal(_:for:moveSource:)` to install bytes, `removeOriginalEntry(at:)` for eviction, and `removeFiles(for:)` for asset deletion.
- [`CharkleEngineProtocol`](../../../Sources/CharkleCore/Contracts/CoreServiceProtocols.swift#L103) exposes `migrateOriginalsToReadableLayoutIfNeeded() async -> Int`, `refreshOriginalAfterExternalEdit(assetID:) async throws -> AssetRecord?`, and `renameOriginalFile(assetID:toTitle:) async throws -> AssetRecord`. Keep [`PlaceholderEngine`](../../../Sources/CharkleCore/Stubs/PlaceholderEngine.swift) in sync when extending the protocol, including methods with defaults.
- [`LocalImportTransfer`](../../../Sources/CharkleCore/Import/LocalImportTransfer.swift#L21) uses `movableSources(in:protectedRoots:)` / `linkableSources(in:protectedRoots:)` / `applyingImportMode(_:to:protectedRoots:)` to select candidates or map `.fileURL` to `.linkedFileURL`, and `trashVerifiedSources(_:importedHashes:)` to return a `LocalImportMoveReport` with `moved`, `unverified`, and `failed` counts.

### 3. Contracts

- Store library-managed originals at `Originals/<UUID>/<storage name>`, and store linked-import descriptors at `LinkedOriginals/<UUID>.json` (`AssetRecord.linkedOriginalPath` MUST stay in `AssetChanges.excluded` so local paths never enter `SyncOperation` logs). Never let `installOriginal`, `renameCachedOriginal`, `evict`, or `removeFiles` modify or delete an external linked source file. During sync projection, skip linked-only originals when `!config.mode.isCloudBacked` (`localOnly`) and upload them directly from their linked source path when `config.mode.isCloudBacked == true` (including unbound linked assets queued before cloud sync was enabled). Resolve legacy or stale-name paths through `cachedOriginal(for:)` even when the expected path is known. Stamp `recentInternalWrites` by asset ID for internal mutations inside the pipeline, including install, migration, rename, removal, and bookmark stub writes. [External refresh](../../../Sources/CharkleCore/LiveCharkleEngine.swift#L830) checks the 15-second stamp at entry and at commit.
- [Eviction](../../../Sources/CharkleCore/Media/MediaPipeline+Cache.swift#L55) must recheck pending content operations and the resolved path in the writeback transaction. Unuploaded conflict copies are protected by their pending operation and absence of a recoverable remote binding. Skip when `mayHoldUnrefreshedEdit` finds unreadable attributes, a size mismatch against a positive recorded size, or mtime more than two seconds after the last `original_cache` touch. Evict with `removeOriginalEntry(at:)` so Save As siblings survive and their names are excluded from resolution by `.charkle-preserved-siblings`.
- On-demand original downloads verify the staged SHA-256 against the current asset record before installing it, for both primary and secondary backends. Keep the pending local original if already present. Reject a known hash mismatch and leave the cache untouched so the caller can sync or try another backend.
- [Content projection](../../../Sources/CharkleCore/Sync/DriveSyncEngine.swift#L3571) can replace the existing remote original for every media kind. For replacement, require a remote binding and a cached SHA-256 that matches the record. Save ordinary pulled media and remote binding writebacks with `projectLocation: false`. The [new conflict asset](../../../Sources/CharkleCore/Sync/DriveSyncEngine.swift#L3521) is a separate local projection and is saved with `projectLocation: true`.
- Persist `[SyncContentConflict]` in `sync.pendingConflictStacks` in the transaction that saves the conflict copy. Call [`resolvePendingContentConflicts()`](../../../Sources/CharkleCore/LiveCharkleEngine.swift#L712) after startup stack repair and before auto-sync, and after `driveSync.sync` succeeds or throws. Reuse `manageVersionStack` with `.join` (`adoptTargetFolder: false`, skip if already joined), `.setPrimary`, then `.updateMeta` on the non-primary member. Use the [specified conflict `changeNote` strings](../../../docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md#13-版本堆叠主版本与上传顺序).
- [Refresh writeback](../../../Sources/CharkleCore/LiveCharkleEngine.swift#L887) uses size and mtime to skip hashing only for file state already verified in the current process. In the transaction it re-reads the current record and revalidates the original. It owns `contentHash`, `fileSizeBytes`, `mimeType`, `pixelWidth`, `pixelHeight`, `durationSeconds`, `waveformPeaks`, `dominantColors`, and the technical fields handled by `mergeRefreshedRichMetadata`. Preserve title, filename, folder, media kind, all user edits, and unknown metadata. Save the local content delta with `projectLocation: true`.
- Call [`renameOriginalFile`](../../../Sources/CharkleCore/LiveCharkleEngine.swift#L3526) only after a successful manual single-asset title edit and the user's rename choice or saved preference. Automated, agent, sync, and batch title updates use the title patch path.

### 4. Validation & Error Matrix

| Condition | Required result |
| --- | --- |
| A pending content op's original is missing, unreadable, or hashes differently after another edit | Skip content replacement for that asset. Independent location changes and other assets can still sync. |
| Stack mutation fails with both assets present | Keep the conflict queued for retry. |
| A conflict member no longer exists | Remove the pending entry by `conflictID`. |
| Refresh cannot render a file with an existing grid preview | Keep the existing record, preview, and sync queue. A stable file without a grid preview may commit only its new hash and size. |
| Import returned no created records, the source failed verification, or Trash refused it | Keep the source. Report verification and Trash failures separately. |

### 5. Good / Base / Bad Cases

- **Good** — A fully verified directory can go to Trash after a matching rescan. In a partial directory, trash only verified files whose snapshots still match.
- **Base** — With a pending local edit and an unchanged remote original, preserve local bytes on pull and replace the bound original on push.
- **Bad (prevented)** — A failed Trash call followed by permanent deletion would lose the only recoverable source. `LocalImportTransfer` permits only recoverable Trash for import sources.

### 6. Tests Required

See [Original Files, Content Sync & Local Import Regression Tests](./quality-guidelines.md#original-files-content-sync--local-import-regression-tests).

### 7. Wrong vs Correct

Use `media.cachedOriginal(for: asset)` for an existing file. Using `media.originalPath(for: asset)` to read would miss a legacy or stale-name original. Use `media.removeOriginalEntry(at: url)` for eviction so preserved sibling names are recorded before removal.

---

## Quality Check (Run Before Finish)

```bash
swift build --build-tests -Xswiftc -warnings-as-errors
swift test --skip-build
node scripts/test-figma-plugin.cjs
```
