# Cross-Platform Parity Handoff: Video Studio Enhancements, Non-Destructive Clip Annotations, High-Res Auth/Toolchain, Reclaimable Video Cache & Quick Look Cinema Mode

> **Canonical Reference Implementation (Windows `dev`)**: `windows/crates/charkle-core/`, `windows/src-tauri/`, `windows/ui/`  
> **macOS Implementation (`dev`)**: `Sources/CharkleCore/` (shared Apple Core), `Sources/CharkleApp/` (Quick Look Cinema/Clip Studio/Download Modal/Keychain WebView Login/Settings), `Tests/CharkleTests/VideoStudioClipsAuthCacheTests.swift` (**Completed**)  
> **Remaining Target Platforms**: iOS/iPadOS (`ios/`, already inherits `Sources/CharkleCore` contracts), Android (`android/`, consuming `windows/crates/charkle-core` via UniFFI), Web (`web/`)  
> **Priority**: `P1` | **Status**: `in-progress` (Windows & macOS landed on `dev`; iOS / Android / Web UI parity pending — do not edit `windows/` when implementing other platforms)  
> **Wire Contract Authority**: [`.trellis/spec/cross-platform/index.md`](../../spec/cross-platform/index.md)

---

## 1. Executive Summary & Scope

Windows has landed five closely integrated video workflow and preview capabilities on `dev`:

1. **In-Place Bookmark Video Binding & Reclaimable Temporary Video Cache**: Downloading a video on a `webBookmark` asset (Bilibili, YouTube, Douyin, or video-bearing webpage) binds the local `.mp4`/`.webm`/`.mov` directly onto the existing source bookmark asset instead of spawning a disconnected duplicate. Downloads default to reclaimable temporary cache (`pinnedOffline = false`) and can be released individually or in bulk back to lightweight zero-download online bookmark stubs while preserving cover, tags, notes, rating, and clip annotations.
2. **Non-Destructive Video Clip Annotations (`AssetRichMetadata.videoClipAnnotations`)**: Time-range clip bookmarks (`[startSeconds, endSeconds]`, optional title, note, color tag, optional bounded `<= 480px` keyframe thumbnail) attached to downloaded bookmark videos and standalone local `.video` assets, synced losslessly via `/.charkle/ops/*.jsonl`, indexed into SQLite FTS5 + Pinyin + Smart Folders, and preserved across Smart Deduplication merges.
3. **High-Resolution Video Resolution Picker & Vault-Encrypted Platform Login (`Bilibili` / `YouTube` / `Douyin`)**: Multi-source format probing distinguishing guest/login/VIP/FFmpeg/`yt-dlp` requirements, native WebView login capturing `HttpOnly` session cookies into the OS encrypted secret vault (zero plaintext cookie files on disk), and RAII ephemeral cookie files zeroed and deleted immediately on drop.
4. **Managed High-Res Video Toolchain (`yt-dlp` + `FFmpeg`)**: On-demand HTTPS download from official GitHub Releases (`yt-dlp/yt-dlp` and `yt-dlp/FFmpeg-Builds`) with SHA-256 verification, executable header check, Zip-Slip protection, atomic replacement, and `deno`/`node` JS runtime detection.
5. **Quick Look Enlarged Layout (`fillLeft`), Cinema Mode (`cinema`), Per-Format Rules & Default-Paused Video**: Collapsible hide bar toggling Cinema Mode, global + 8-format override preferences (`videoBookmark`, `localVideo`, `image`, `socialPost`, `webBookmark`, `document`, `audio`, `model3D`), and default-paused video playback (`autoPlayVideo = false` by default) across Quick Look and Filmstrip.

> [!IMPORTANT]
> **Cloud-Sync Compatibility Note (`/.charkle/` Wire Format)**:  
> `AssetRichMetadata.videoClipAnnotations` is omitted on the wire whenever empty (`skip_serializing_if = "Vec::is_empty"`). Older macOS/iOS/Web clients will safely ignore the unknown JSON key on decode, **but will drop `videoClipAnnotations` if they re-encode and overwrite `richMetadata` for an annotated asset** until they adopt the `videoClipAnnotations` struct below. Add lossless `Codable` / `SwiftWireCodec` support first on macOS/iOS and Web!

---

## 2. Canonical Cross-Platform Wire & Storage Contracts

### 2.1 `AssetRichMetadata.videoClipAnnotations` (`/.charkle/` Synced)

Reference: `windows/crates/charkle-core/src/models/core.rs` (`VideoClipAnnotation`, `VideoClipAnnotationInput`, `AssetRichMetadata`)

```json
{
  "videoClipAnnotations": [
    {
      "id": "UPPERCASE-RFC4122-UUID",
      "startSeconds": 12.0,
      "endSeconds": 26.0,
      "title": "运镜转场",
      "note": "赛博朋克霓虹打光参考",
      "colorHex": "#2A60E0",
      "hasThumbnail": true,
      "createdAt": 786000000.0,
      "updatedAt": 786000000.0
    }
  ]
}
```

**Field & Behavior Invariants**:
- `id`: Uppercase RFC-4122 UUID string (`String`, strictly UUID-validated to prevent path traversal when resolving local clip thumbnails).
- `startSeconds` / `endSeconds`: Finite `Double` / `f64`, `0 <= startSeconds <= endSeconds`.
- `title`: Optional trimmed non-empty string (`skip_serializing_if = None`).
- `note`: String (default `""`). Reject inputs where both trimmed `title` and trimmed `note` are empty.
- `colorHex`: Optional normalized uppercase `#RRGGBB` string; reject non-hex strings.
- `hasThumbnail`: Boolean (default `false`). Indicates whether a local keyframe thumbnail exists on this device.
- `createdAt` / `updatedAt`: **Cocoa Reference Epoch** floating-point seconds (`978_307_200` offset from Unix epoch), preserving `createdAt` across edits.
- **Canonical Ordering**: Always sort ascending by `(startSeconds, endSeconds, createdAt)`.
- **Wire Omission**: Omit `"videoClipAnnotations"` completely when empty (`[]`) to keep legacy payloads minimal.
- **Local Clip Thumbnail Storage (Never Synced as Inline Base64)**:
  - Stored locally under `<MediaRoot>/ClipThumbnails/<ASSET_UUID>/<CLIP_UUID>.jpg`, resized to `<= 480px` longest side (JPEG).
  - Served over local streaming protocol (`charkle-media://localhost/clip-thumb/<asset_id>/<clip_id>` on Windows).
  - Removed immediately on `delete_video_clip_annotation` and recursively cleaned up on `permanently_delete_assets`.
- **Search, Smart Folders & Deduplication**:
  - Feed every clip's `title` and `note` into SQLite `assets_fts` (`ocrText`, `pinyin`, `initials`) and `SmartFolderRule.descriptionQuery` matching.
  - During Smart Deduplication merge (`resolve_duplicate_groups`), merge non-duplicate clips from discarded assets onto the survivor (dedup by `id` or `|Δstart| < 0.05 && |Δend| < 0.05 && note` match), setting `hasThumbnail = false` on merged copies so no broken thumbnail requests occur.

### 2.2 In-Place Bookmark Video Binding & Reclaimable Temporary Video Cache

Reference: `windows/crates/charkle-core/src/engine.rs` (`attach_video_file_to_bookmark_with_options`, `list_downloaded_video_cache`, `release_bookmark_local_video`, `release_bookmark_local_videos`, `release_all_downloaded_video_cache`), `windows/crates/charkle-core/src/media/pipeline.rs` (`revert_bookmark_video_original_to_stub`), `windows/crates/charkle-core/src/models/media.rs` (`CacheStats`, `DownloadedVideoCacheItem`, `ReleaseLocalVideoReport`)

- **Predicates (`AssetRecord`)**:
  - `hasAttachedVideoFile`: `mimeType` starts with `"video/"` OR `fileName` extension is in `mp4 | mov | m4v | webm | mkv | avi`.
  - `hasLocalVideoOriginal`: `isLocalOriginalCached && hasAttachedVideoFile`.
  - `hasPlayableBoundVideo`: `mediaKind == .webBookmark && hasAttachedVideoFile && (isLocalOriginalCached || driveFileID != nil)`.
- **In-Place Video Binding**:
  - Downloading a video from a `webBookmark` replaces its `.md`/`.url` stub original on disk with `originals/<UUID>.<video_ext>` while keeping the same asset UUID, folder, tags, notes, `sourceURL`, `richMetadata`, cover artwork (only generating cover if absent), and `videoClipAnnotations`.
  - Clears stale remote stub bindings (`driveFileID`, etc.) so cloud sync uploads the real video rather than renaming the old stub.
  - Default storage policy is `temporaryCache` (`pinnedOffline = false`), unless user explicitly sets `pinOffline = true` (`pinnedOffline`).
- **Release Back to Zero-Download Bookmark Stub**:
  - `revert_bookmark_video_original_to_stub` deletes the local `.mp4`/`.webm`/`.mov` original, writes back a lightweight `.md`/`.url` stub, sets `isLocalOriginalCached` / `fileName` / `mimeType` / `fileSizeBytes` back to stub values, clears stale remote `.mp4` binding so cloud sync does not re-download the video, and **preserves** cover, tags, notes, rating, `richMetadata` (including `videoClipAnnotations`), and `ClipThumbnails/`.
  - LRU cache eviction treats unpinned downloaded bookmark videos (`webBookmark && hasLocalVideoOriginal && !pinnedOffline`) as reclaimable temporary cache, reverting them cleanly to online bookmark stubs when over budget.
- **Extended `CacheStats` (Backward-Compatible Optional Fields)**:
  - `downloadedVideoBytes: Int64` (default `0`)
  - `downloadedVideoCount: Int` (default `0`)
  - `reclaimableVideoBytes: Int64` (default `0`)
  - `reclaimableVideoCount: Int` (default `0`)

### 2.3 High-Resolution Probing, Platform Auth & Toolchain DTOs

Reference: `windows/crates/charkle-core/src/media/video_auth.rs`, `video_tools.rs`, `video_platform.rs`, `windows/src-tauri/src/video_auth_bridge.rs`, `commands/video.rs`

- **Vault Keys (`SecretVault` / macOS Keychain / Windows DPAPI)**:
  - `video.auth.session.bilibili.v1`
  - `video.auth.session.youtube.v1`
  - `video.auth.session.douyin.v1`
- **Security Invariants**:
  - Persist cookies **only** inside OS encrypted secret storage (macOS Keychain / Windows Credential Manager + DPAPI) — never store permanent plaintext cookie files on disk.
  - Sanitize cookie names/values against `\r`, `\n`, `\t`, `\0` before generating HTTP `Cookie` headers or Netscape cookie files.
  - When invoking `yt-dlp --cookies <path>`, use an RAII ephemeral cookie file that zeroes and deletes the file immediately on completion/error/drop.
  - Never run background cookie polling when the login window is closed (`0%` idle CPU).
  - Never bypass CAPTCHAs or anti-bot walls: present the official login page in a native WebView so the user signs in directly (QR / passkey / 2FA).
- **Resolution Probe Rules (`VideoDownloadProbeResult` / `VideoQualityOption`)**:
  - Bilibili `playurl`: mark `qn >= 80` (1080P) `requiresLogin` for guests, `qn >= 112` (1080P+/60/4K) `requiresVip` when unentitled, prefer H.264 over AV1 at equal resolution, and flag DASH streams with `requiresFfmpeg = true`.
  - YouTube InnerTube & `yt-dlp -J`: deduplicate height buckets (`2160` / `1440` / `1080` / `720` / `480` / `360`), sum video + audio stream sizes, and flag adaptive streams with `requiresYtDlp = true` / `requiresFfmpeg = true`.

### 2.4 Quick Look Preview Preferences & Cinema Mode

Reference: `windows/ui/src/types/domain.ts:2337-2529`, `windows/ui/src/stores/coordinatorStore.ts`, `windows/ui/src/features/quicklook/QuickLookOverlay.tsx`, `SettingsPanesFoundation.tsx`

- **Modes**: `fillLeft` (enlarged left-stage layout with Inspector) vs. `cinema` (distraction-free full-stage cinema view, toggleable via collapsible hide bar).
- **Per-Format Rules**: `globalMode: 'fillLeft' | 'cinema'` + `formatModes` map over `videoBookmark | localVideo | image | socialPost | webBookmark | document | audio | model3D` (each `'global' | 'fillLeft' | 'cinema'`).
- **Default-Paused Playback**: `autoPlayVideo: false` by default across Quick Look and Filmstrip (opt-in toggle in Settings).

---

## 3. Platform-Specific Implementation Checklist

### 3.1 macOS & iOS/iPadOS (`Sources/CharkleCore/`, `Sources/CharkleApp/`, `ios/`)
1. **Shared `CharkleCore` Wire & DB Parity (Highest Priority — Prevents Sync Drop)**:
   - Add `VideoClipAnnotation` & `videoClipAnnotations: [VideoClipAnnotation]` (default `[]`, omitted when empty) to `AssetRichMetadata` in `Sources/CharkleCore/Contracts/CoreModels.swift` with Cocoa Reference Epoch dates and uppercase UUIDs.
   - Index clip `title`/`note` into `LibraryDatabase` FTS5 + Pinyin, `SmartFolderRule`, and `SmartDeduplicator` merge; add `ClipThumbnails/<ASSET_UUID>/<CLIP_UUID>.jpg` bounded `<= 480px` helper & cleanup on permanent delete.
   - Add `attachVideoFileToBookmark`, `revertBookmarkVideoOriginalToStub`, `listDownloadedVideoCache`, `releaseBookmarkLocalVideos`, `releaseAllDownloadedVideoCache`, and the 4 optional `CacheStats` fields.
2. **macOS Platform Auth, Toolchain & Video Studio UI**:
   - Mirror `VideoAuthVaultStore` onto Keychain (`KeychainStore.swift`) and build native `WKWebView` + `WKHTTPCookieStore` login sheets for Bilibili / YouTube / Douyin (remember `WKWebView` `0%` idle teardown on close).
   - Add `yt-dlp` / `ffmpeg` probing & optional Homebrew/GitHub Releases guided install (`~/Library/Application Support/Charkle/bin` or `PATH`) with SHA-256 verification and RAII ephemeral cookie files.
   - Add `VideoClipAnnotationPanel`, Inspector clip summary with click-to-seek, `VideoDownloadModal` (resolution picker + temporary cache vs. pinned offline), Settings video cache breakdown & one-click release, and Quick Look `fillLeft` / `cinema` + per-format rules + `autoPlayVideo = false` default.
3. **iOS / iPadOS (`ios/CharkleMobile/`)**:
   - Render synced `videoClipAnnotations` (tap to seek/loop) in `AssetDetailView.swift`, support in-place bookmark video binding & one-tap cache release in Settings, and keep default-paused playback.

### 3.2 Web / Cloudflare Workers (`web/`)
1. **Lossless `SwiftWireCodec` Parity (`web/packages/shared/`)**:
   - Add `VideoClipAnnotation` and `videoClipAnnotations?: VideoClipAnnotation[]` to `AssetRichMetadata` in `web/packages/shared/src/models/core.ts` and preserve it verbatim (with Cocoa epoch seconds and uppercase UUIDs) in `web/packages/shared/src/sync/swift-codec.ts`.
2. **Server & Client (`web/packages/server/`, `web/packages/client/`)**:
   - Index `videoClipAnnotations` into FTS5 + SmartFolder matching; add CRUD routes for clip annotations and display clip markers/seek controls in Web Quick Look + Inspector.
   - Adopt Quick Look `fillLeft`/`cinema` mode rules and `autoPlayVideo = false` default.

### 3.3 Android (`android/`)
- `android/rust/charkle-android-ffi` already compiles directly against `windows/crates/charkle-core`, so Rust models, FTS5 indexing, dedup preservation, and video cache release APIs are immediately available. Expose `upsert_video_clip_annotation`, `delete_video_clip_annotation`, `list_downloaded_video_cache`, and `release_bookmark_local_videos` over UniFFI when wiring Android Quick Look / Settings video management.

---

## 4. Windows Continuation Checklist (Remaining Windows Parity Items on `dev`)

For the next Windows developer / session picking up from this commit on `dev`:

1. **[P1 · Quick Win] Drop Shelf 3-Mode Presentation & 2 Streaming Cover Fixes**:
   - Complete Part 1 & Part 3.2 of [`.trellis/tasks/11-27-windows-shelf-presentation-modes-and-core-hardening/prd.md`](../11-27-windows-shelf-presentation-modes-and-core-hardening/prd.md):
     - Add `ShelfPresentationMode` (`alwaysShowRecent` / `dropOnlyOnDrag` / `alwaysDropOnlyUntilExpanded`), slim collection capsule, Win32 frame-0 slim `HitRect`, and `"托盘展开形态"` control in `DropShelfSettingsPane`.
     - Prioritize local custom cover thumbnail over remote CDN `coverURL` in `windows/ui/src/features/quicklook/SocialPostViewer.tsx` (`videoCoverSrc`) and emit a warning toast when frame capture returns empty in `QuickLookStreamingVideoView.tsx`.
2. **[P1 · Major Epic] Document Version History, Multi-Modal Diff, Scheme B Merge, 5th Gallery Mode (`compactList`) & Pure Neutral Palette**:
   - Implement [`.trellis/tasks/11-28-windows-document-stack-diff-and-compact-view-parity/prd.md`](../11-28-windows-document-stack-diff-and-compact-view-parity/prd.md) following [`docs/WINDOWS_DOCUMENT_SYNC_SPEC.md`](../../../docs/WINDOWS_DOCUMENT_SYNC_SPEC.md) (including `3f6e31d` version-stack Inbox/Trash atomicity and `3fddbb9` pure neutral `#F5F5F6`/`#FFFFFF`/`#141518`/`#1C1D20` `tokens.css` update).
3. **[Optional Polish]**:
   - Evaluate whether to align macOS bottom-right 2.5D Toast Deck (`c2cad1f`) and sidebar continuous gliding hover pill (`8b9764b`) with Windows Fluent 2 conventions.

---

## 5. Verification & Acceptance Criteria

- [ ] **AC-1 (Wire Round-Trip)**: macOS (`Tests/CharkleTests/`) and Web (`web/packages/shared/tests/swift-codec.test.ts`) verify lossless encode/decode of `AssetRichMetadata.videoClipAnnotations` (uppercase UUID, Cocoa epoch timestamps, omitted when empty) through `SyncFields.diff` / `SyncFields.merge`.
- [ ] **AC-2 (Clip Annotations & Cleanup)**: Creating, editing, searching (Chinese + Pinyin + SmartFolder), dedup-merging, and deleting clips behave identically to `windows/crates/charkle-core/tests/video_clip_annotations_tests.rs`, with bounded `<= 480px` local thumbnails cleaned up on deletion.
- [ ] **AC-3 (Temporary Video Cache & Release)**: Bookmark video downloads bind in-place, default to reclaimable temporary cache (`pinnedOffline = false`), and release back to lightweight online stubs without losing cover, tags, notes, or clip annotations.
- [ ] **AC-4 (Auth & Toolchain Security)**: Zero plaintext cookies on disk, newline/CRLF cookie injection sanitized, RAII ephemeral cookie file wiped on drop, `0%` idle CPU after closing login window, and SHA-256 + Zip-Slip verification on managed downloads.
- [ ] **AC-5 (Quick Look Preferences)**: `fillLeft`/`cinema` toggle, 8-format override rules, and default-paused video playback (`autoPlayVideo = false`) pass UI regression tests with Light/Dark and Reduced Motion compliance.
- [ ] **AC-6 (Repo Purity)**: Zero personal paths, secrets, signing identities, or external competitor/author references.
