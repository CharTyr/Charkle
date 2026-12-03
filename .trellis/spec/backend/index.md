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
- [ ] Keep `PlaceholderEngine.swift` in sync whenever `CharkleEngineProtocol` or `FilterCriteria` changes — and remember `PlaceholderCharkleEngine` is strictly for tests/previews, NEVER a production startup fallback.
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

## Scenario: Guarded Permanent Delete & Canonical Library Paths (R4)

### 1. Scope / Trigger

Apply these rules when modifying asset deletion, duplicate resolution, Trash emptying, or library initialization path lookup in `Sources/CharkleCore` (shared by macOS and iOS).

### 2. Signatures

- [`PermanentDeleteResult`](../../../Sources/CharkleCore/Contracts/CoreModels.swift#L2934): `{ deletedIDs: [UUID], skippedNonTrashedIDs: [UUID], missingIDs: [UUID] }` with `deletedCount`, `skippedNonTrashedCount`, `missingCount`, and `skippedCount` (`skippedNonTrashedCount + missingCount`).
- [`CharkleEngineProtocol`](../../../Sources/CharkleCore/Contracts/CoreServiceProtocols.swift#L53): `permanentlyDeleteTrashedAssets(ids: [UUID]) async throws -> PermanentDeleteResult`. Default protocol extension delegates `permanentlyDeleteAssets(ids:)` (`CoreServiceProtocols.swift:583`) to `permanentlyDeleteTrashedAssets(ids:)`.
- [`CharkleEngineFactory`](../../../Sources/CharkleCore/Contracts/CoreServiceProtocols.swift#L590): `defaultLibraryDirectory() -> URL` and `databaseFileURL(in:) -> URL` (pure Foundation, zero AppKit/UIKit dependency).
- [`LiveCharkleEngine.performPermanentDelete`](../../../Sources/CharkleCore/LiveCharkleEngine.swift#L2806): `private func performPermanentDelete(ids: [UUID], requireTrashed: Bool) async throws -> PermanentDeleteResult`.

### 3. Contracts

- Partition unique requested IDs inside `database.transaction` before any destructive write: only assets with `isTrashed == true` enter `deletedIDs` when `requireTrashed == true`.
- Never compute MD5, persist `deleted.*` tombstones, append `deleteAsset` sync ops, or call `media.removeFiles(for:)` / remove clip thumbnails for `skippedNonTrashedIDs` or `missingIDs`.
- Only [`resolveDuplicateGroups(..., disposal: .permanentlyDelete)`](../../../Sources/CharkleCore/LiveCharkleEngine.swift#L3191) may pass `requireTrashed: false` internally after merging metadata/board references onto the survivor.
- Keep [`PlaceholderCharkleEngine`](../../../Sources/CharkleCore/Stubs/PlaceholderEngine.swift) behaviorally aligned with `permanentlyDeleteTrashedAssets(ids:)`.

### 4. Validation & Error Matrix

| Condition | Required result |
| --- | --- |
| All IDs are active (`isTrashed == false`) | `deletedIDs == []`, `skippedNonTrashedIDs == ids`, zero DB/file/tombstone mutations, no throw. |
| Mixed batch (trashed + active + nonexistent) | Delete only trashed IDs; return exact 3 partitions; leave active DB row and local files intact. |
| Smart deduplication with `.permanentlyDelete` | Internal `requireTrashed: false` deletes duplicate copies while keeping merged survivor intact. |
| Empty `ids` | Return empty `PermanentDeleteResult()` with zero DB work. |

### 5. Good / Base / Bad Cases

- **Good** — UI calls `permanentlyDeleteTrashedAssets(ids:)`, evicts only `result.deletedIDs` from store caches, and shows C5 toast feedback if `result.skippedCount > 0`.
- **Base** — Legacy callers invoking `permanentlyDeleteAssets(ids:)` (including iOS callers before shell adoption) automatically inherit the trash-only guard.
- **Bad (prevented)** — Accepting arbitrary asset IDs without verifying `isTrashed == true` inside the transaction, or deleting local files for skipped items before checking DB state.

### 6. Tests Required

See [Data Safety & Keychain Test Isolation Regression Tests](./quality-guidelines.md#data-safety--keychain-test-isolation-regression-tests).

### 7. Wrong vs Correct

Call `permanentlyDeleteTrashedAssets(ids:)` and trust `result.deletedIDs` for UI state cleanup. Never expose `requireTrashed` on `CharkleEngineProtocol`, and never pre-evict requested IDs from UI caches before inspecting `PermanentDeleteResult`.

---

## Quality Check (Run Before Finish)

```bash
swift build --build-tests -Xswiftc -warnings-as-errors
swift test --skip-build
node scripts/test-figma-plugin.cjs
```
