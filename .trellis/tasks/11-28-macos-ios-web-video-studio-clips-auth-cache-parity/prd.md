# Cross-Platform Parity Handoff: Video Studio Enhancements, Non-Destructive Clip Annotations, High-Res Auth/Toolchain, Reclaimable Video Cache & Quick Look Cinema Mode

> **Canonical Reference Implementation (Windows `dev`)**: `windows/crates/charkle-core/`, `windows/src-tauri/`, `windows/ui/`  
> **macOS Implementation (`dev`, Completed & Audited 2026-11-29)**: `Sources/CharkleCore/` (shared Apple Core), `Sources/CharkleApp/` (Quick Look Cinema/Clip Studio/Download Modal/Keychain WebView Login/Settings/Inspector), `Tests/CharkleTests/VideoStudioClipsAuthCacheTests.swift` (**Completed — 0 warnings, 345/345 tests passing across 50 suites**)  
> **Remaining Target Platforms**: iOS/iPadOS UI (`ios/`, already inherits `Sources/CharkleCore` contracts), Android UI (`android/`, consuming `windows/crates/charkle-core` via UniFFI), Web (`web/`)  
> **Priority**: `P1` | **Status**: `in_progress` (Windows & macOS fully landed and audited on `dev`; iOS UI / Android UI / Web parity pending — do not edit `windows/` when implementing other platforms)  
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
1. **Shared `CharkleCore` Wire & DB Parity (Highest Priority — Prevents Sync Drop) — ✅ 已完成落地（`dev` 复核确认）**:
   - [x] Add `VideoClipAnnotation` & `videoClipAnnotations: [VideoClipAnnotation]` (default `[]`, omitted when empty) to `AssetRichMetadata` in `Sources/CharkleCore/Contracts/CoreModels.swift` with Cocoa Reference Epoch dates, uppercase RFC-4122 UUIDs, and `VideoClipAnnotation.parseTimestamp(_:)`.
   - [x] Index clip `title`/`note` into `LibraryDatabase` FTS5 + Pinyin, `SmartFolderRule`, and `SmartDeduplicator` merge (`LiveCharkleEngine.resolveDuplicateGroups`); add `ClipThumbnails/<ASSET_UUID>/<CLIP_UUID>.jpg` bounded `<= 480px` helper & cleanup on delete / permanent delete.
   - [x] Add `attachVideoFileToBookmark`, `revertBookmarkVideoOriginalToStub`, `listDownloadedVideoCache`, `releaseBookmarkLocalVideos`, `releaseAllDownloadedVideoCache`, LRU automatic eviction back to online stubs, and the 4 backward-compatible `CacheStats` fields.
2. **macOS Platform Auth, Toolchain & Video Studio UI — ✅ 已完成落地（`dev` 复核确认）**:
   - [x] Mirror `VideoAuthVaultStore` onto Keychain (`KeychainStore.swift` / `VideoAuthVaultStore.swift`) and build native `WKWebView` + `WKHTTPCookieStore` login sheets (`VideoPlatformLoginSheet.swift`) for Bilibili / YouTube / Douyin with deterministic `WKWebView` teardown (`0%` idle CPU) and zero CAPTCHA bypass.
   - [x] Add `yt-dlp` / `ffmpeg` multi-source probing (`VideoDownloadProber.swift` including Bilibili `qn=127` 8K & YouTube native InnerTube fallback + `yt-dlp -J`) and managed GitHub Releases install (`VideoToolchainManager.swift` under `~/Library/Application Support/Charkle/bin` + `PATH`/Homebrew detection) with SHA-256 + Mach-O/shebang + Zip-Slip verification and RAII `EphemeralCookieFile`.
   - [x] Add NLE direct-manipulation `VideoClipAnnotationPanel` (draggable start/end trim handles with live frame scrubbing, editable `MM:SS` timestamps, bounded `[start, end]` clip playback + A-B loop, keyframe capture/removal), Inspector clip summary with click-to-seek and local-video status/release actions, `VideoDownloadModal` (resolution picker + temporary cache vs. pinned offline), Settings video cache breakdown / toolchain / platform accounts (`LibrarySettingsPane.swift`), and Quick Look unified `fillLeft` ⇄ `cinema` hide-bar + 8-format rules + `autoPlayVideo = false` default across Quick Look & Filmstrip (`QuickLookOverlayView.swift`, `GalleryFilmstripView.swift`, `GeneralSettingsPane.swift`).
3. **iOS / iPadOS (`ios/CharkleMobile/`) — 📋 待落地（已自动继承 `CharkleCore` 线协议与存储模型）**:
   - [ ] Render synced `videoClipAnnotations` (tap to seek/loop) in `AssetDetailView.swift`, support in-place bookmark video binding & one-tap cache release in Settings, and keep default-paused playback.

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

### macOS & Shared Apple Core (`Sources/`, `Tests/`) — ✅ 全部通过复核（2026-11-29 `dev`）
- [x] **AC-1 (macOS Wire Round-Trip)**: `Tests/CharkleTests/VideoStudioClipsAuthCacheTests.swift` (`clipAnnotationWireContractAndValidation`, `syncFieldsDiffAndMergeRoundTrip`) 验证 `AssetRichMetadata.videoClipAnnotations`（大写 RFC-4122 UUID、Cocoa Reference Epoch 浮点时间戳、空数组省略）经由 `SyncFields.diff` / `SyncFields.merge` 100% 无损往返。
- [x] **AC-2 (macOS Clip Annotations & Cleanup)**: `clipAnnotationCRUDFtsSmartFolderAndDedup` 与 `endToEndDedupMergesClipAnnotations` 端到端覆盖创建、编辑、中文 + 拼音 FTS5 搜索、`SmartFolderRule.descriptionQuery` 命中、真实 `LiveCharkleEngine.resolveDuplicateGroups` 无损合并（合并副本 `hasThumbnail = false`）、删除单条即清缩略图以及永久删除素材级联清理 `ClipThumbnails/<ASSET_UUID>/`（且缩略图严格约束 `<= 480px`）。
- [x] **AC-3 (macOS Temporary Video Cache & Release)**: `inPlaceBookmarkVideoBindingReleaseAndLRUEviction` 验证原位绑定到 `webBookmark`（覆盖/标签/备注/片段/UUID 全保留、默认 `temporaryCache` 且 `pinnedOffline = false`、清理陈旧 `driveFileID`）、支持普通网页视频附件与社媒视频双路径原位绑定、单条/批量释放回轻量 `.md` 书签存根（保留 `videoClipAnnotations` 与 `ClipThumbnails/`），以及超预算 LRU 自动回收未钉选缓存视频。
- [x] **AC-4 (macOS Auth & Toolchain Security)**: `authCookieSanitizationAndEphemeralCookieRAII`、`videoDownloadProberClassificationAndToolchainSafety` 与 `innerTubeQualityProbingAndTimestampParsing` 验证 Keychain 专属密钥存储（零磁盘明文 Cookie）、`\r/\n/\t/\0` 注入拦截、RAII `EphemeralCookieFile` 离开作用域覆零删除、登录 `WKWebView` 关闭即销毁零后台轮询（空载 `0.0%` CPU）、SHA-256 + Mach-O/Shebang + Zip-Slip 校验，以及 B 站 `qn=127` 8K / YouTube `yt-dlp -J` + 原生 InnerTube 多画质探测。
- [x] **AC-5 (macOS Quick Look Preferences)**: `quickLookPreferencesPerFormatRulesAndDefaults` 与 `macOSUIInvariantsAndDefaultPausedPlayback` + `SwarmMacOSAuditTests` + `HoverTooltipStandardTests` 验证统一 `fillLeft` ⇄ `cinema` 隐藏栏切换、8 类格式覆盖规则、Quick Look 与 Filmstrip 双处 `autoPlayVideo = false` 默认暂停，以及 Light/Dark 与减弱动态效果合规。
- [x] **AC-6 (macOS Repo Purity)**: 仓库纯净度审计 0 违规（零个人路径、零密钥/签名证书、零外部参考产品/作者名、零跨平台越界修改）。

### Remaining Cross-Platform Verification (Web / iOS UI / Android UI)
- [ ] **Web AC-1 / AC-2 / AC-5**: `web/packages/shared/tests/swift-codec.test.ts` 验证 Web `SwiftWireCodec` 对 `videoClipAnnotations` 无损往返，并补齐 Web 服务端 FTS5/CRUD 与前端 Quick Look/Inspector UI。
- [ ] **iOS UI AC-2 / AC-3**: `ios/CharkleMobile/` 视图层接入 `videoClipAnnotations` 展示/跳转、原位下载与缓存释放 UI（共享 `CharkleCore` 已就绪）。
- [ ] **Android UI AC-2 / AC-3**: `android/rust/charkle-android-ffi` 暴露片段标注与视频缓存释放 UniFFI 接口并接入 Compose UI。

---

## 6. macOS 落地确认与实现详情（Verified on `dev`, 2026-11-29）

### 6.1 线协议、数据库索引、Smart Deduplication 与关键帧缩略图（`Sources/CharkleCore/`）
- **核心模型与校验** (`Sources/CharkleCore/Contracts/CoreModels.swift`):
  - 新增 `VideoClipAnnotation`（`id` 大写 RFC-4122 UUID、`startSeconds` / `endSeconds` 有限非负且 `start <= end`、`title` 剪枝非空省略、`note` 默认 `""`、`colorHex` 归一化大写 `#RRGGBB`、`hasThumbnail`、`createdAt` / `updatedAt` Cocoa Reference Epoch 浮点秒数）、`VideoClipAnnotationInput`、`VideoClipAnnotation.validated(...)`（统一按 `(startSeconds, endSeconds, createdAt)` 排序）、`VideoClipAnnotation.parseTimestamp(_:)`（支持 `MM:SS`、`HH:MM:SS`、`MM:SS.d` 与纯秒数），并在 `AssetRichMetadata` 中挂载 `videoClipAnnotations: [VideoClipAnnotation]`（空数组编码省略，保持旧端向后兼容与 `SyncFields.diff` / `SyncFields.merge` 无损往返）。
  - 在 `AssetRecord` 新增计算属性 `hasAttachedVideoFile`、`hasLocalVideoOriginal`、`hasPlayableBoundVideo`，完整对齐 Windows 谓词定义。
- **扩展媒体与预览 DTO** (`Sources/CharkleCore/Contracts/MediaModels.swift`):
  - `CacheStats` 向后兼容新增 `downloadedVideoBytes`、`downloadedVideoCount`、`reclaimableVideoBytes`、`reclaimableVideoCount` 4 个可选默认字段。
  - 新增 `BookmarkVideoStoragePolicy`（`.temporaryCache` / `.pinnedOffline`）、`DownloadedVideoCacheItem`、`ReleaseLocalVideoReport`、`VideoAuthPlatform`（`bilibili` / `youtube` / `douyin`）、`VideoAuthCookie`、`VideoAuthSession`、`VideoAuthStatus`、`VideoQualityOption`、`VideoDownloadProbeResult`、`VideoDownloadProgress`、`VideoToolchainStatus`。
  - 新增 `QuickLookPreviewMode`（`.fillLeft` / `.cinema`）、`QuickLookFormatCategory`（8 类格式）、`QuickLookFormatModeOverride`（`.global` / `.fillLeft` / `.cinema`）与 `QuickLookPreviewPreferences`（默认 `globalMode = .fillLeft`、`autoPlayVideo = false`）。
- **数据库 FTS5、Smart Folders 与去重合并** (`Sources/CharkleCore/Database/LibraryDatabase.swift`, `Sources/CharkleCore/SmartFolders/SmartFolderEngine.swift`, `Sources/CharkleCore/LiveCharkleEngine.swift`):
  - `LibraryDatabase` 将每条片段的 `title` 与 `note` 同步馈入 `assets_fts`（全文、拼音、拼音首字母）并保持全链路实时重建。
  - `SmartFolderEngine` 将 `videoClipAnnotations` 纳入 `SmartFolderRule.descriptionQuery` 匹配。
  - `LiveCharkleEngine.resolveDuplicateGroups` 合并重复素材时，将淘汰素材的唯一片段（按 `id` 或 `|Δstart| < 0.05 && |Δend| < 0.05 && note` 去重）无损并入保留素材，强制置 `hasThumbnail = false` 避免跨资产缩略图悬空。
- **局部关键帧缩略图管道** (`Sources/CharkleCore/Media/MediaPipeline.swift`, `Sources/CharkleCore/LiveCharkleEngine.swift`):
  - 统一路径 `<MediaRoot>/ClipThumbnails/<ASSET_UUID>/<CLIP_UUID>.jpg`，UUID 严格白名单校验防路径穿越，JPEG 最长边压缩至 `<= 480px`（不内联同步 Base64）。
  - `upsertVideoClipAnnotation` 单次生成稳定 UUID 保证缩略图文件与数据库记录 1:1 匹配；`deleteVideoClipAnnotation` 即时删图；`permanentlyDeleteAssets` 递归清理整组 `<ASSET_UUID>` 目录。

### 6.2 视频书签原位绑定、可回收临时缓存与 LRU 自动回收
- **原位绑定与释放回存根** (`Sources/CharkleCore/LiveCharkleEngine.swift`, `Sources/CharkleCore/Media/MediaPipeline.swift`):
  - `attachVideoFileToBookmark(assetID:videoFileURL:suggestedFileName:storagePolicy:)` 原位替换 `webBookmark` 原件为 `originals/<UUID>.<ext>`，保留原 UUID、目录、标签、备注、`sourceURL`、`richMetadata`、封面（仅无封面时补生成）与 `videoClipAnnotations`，清理陈旧 `driveFileID` 以确保云同步上传真视频，默认 `storagePolicy = .temporaryCache`（`pinnedOffline = false`）。
  - `revertBookmarkVideoOriginalToStub` 与 `releaseBookmarkLocalVideos` / `releaseAllDownloadedVideoCache` 安全删除本地视频原件、写回轻量 `.md` 存根、复位 `fileName` / `mimeType` / `fileSizeBytes`、清空 `driveFileID`，完整保留封面、标签、备注、评分、`videoClipAnnotations` 与 `ClipThumbnails/`；正确跳过已钉选素材并在报告中精准计入 `skippedPinnedCount`。
  - `evictCacheIfNeeded` 将未钉选已下载书签视频纳入可回收缓存池，超容量预算时按 LRU 自动释放回轻量在线书签存根。
- **双路径统一原位绑定** (`Sources/CharkleApp/Stores/LibraryStore.swift`, `Sources/CharkleApp/Views/InspectorView.swift`):
  - `extractMediaFromSocialPostAsset` 与 `extractMediaFromWebPageAsset` 在源素材为 `webBookmark` 且目标附件为 `.video` 时均优先调用 `attachVideoFileToBookmark(..., storagePolicy: .temporaryCache)` 原位绑定，彻底杜绝重复书签。
  - `InspectorView` 在社媒区与网页提取区统一判断 `asset.hasLocalVideoOriginal`，已缓存时展示「本地视频（临时缓存 / 离线保留）」状态胶囊与「释放缓存」按钮。

### 6.3 高清多源探测、Keychain 加密认证与托管工具链
- **Keychain 会话与 RAII 临时 Cookie** (`Sources/CharkleCore/Media/VideoAuthVaultStore.swift`, `Sources/CharkleApp/Views/Video/VideoPlatformLoginSheet.swift`):
  - 复用 `KeychainStore` 专属槽位 `video.auth.session.{bilibili,youtube,douyin}.v1`，零明文 Cookie 落盘。
  - 严格过滤 Cookie 名称/值中的 `\r`、`\n`、`\t`、`\0` 防注入；`EphemeralCookieFile` 在 `deinit` / 作用域结束时先覆零再删除，文件权限 `0600`。
  - `VideoPlatformLoginSheet` 使用原生 `WKWebView` + `WKHTTPCookieStore` 承载官方登录页（支持扫码/通行密钥/2FA，零 CAPTCHA 绕过），关闭弹窗即卸载 `WKWebView` 与导航代理，空载 `0.0%` CPU。
- **多源分辨率探测与下载** (`Sources/CharkleCore/Media/VideoDownloadProber.swift`, `Sources/CharkleCore/Media/VideoPlatformResolver.swift`):
  - **Bilibili**: 探测 `playurl` 覆盖至 `qn=127`（8K HDR / 杜比视界 / 4K / 1080P60 / 1080P+ / 1080P / 720P / 480P / 360P），精准标注游客 `requiresLogin`（`qn >= 80`）、大会员 `requiresVip`（`qn >= 112`）、DASH `requiresFFmpeg = true` 及同画质 H.264 优先策略。
  - **YouTube**: Tier 1 `yt-dlp -J` 多流解析 + Tier 2 原生 InnerTube 降级（`fetchYouTubeInnerTubePlayerPayload` 探测 `[.ios, .android, .tvEmbedded]` + `buildYouTubeInnerTubeQualityOptions` 按 `2160/1440/1080/720/480/360` 去重合并音视频体积、保留渐进式 `directVideoURL` 并标记自适应流 `requiresYtDlp` / `requiresFFmpeg`）。
  - **Douyin & 通用视频页**: 直链流 + `yt-dlp` 清晰度探测与原位落盘。
- **托管高画质工具链** (`Sources/CharkleCore/Media/VideoToolchainManager.swift`):
  - 支持自动探测 `~/Library/Application Support/Charkle/bin`、Homebrew（`/opt/homebrew/bin`、`/usr/local/bin`）与 `PATH` 中的 `yt-dlp`、`ffmpeg`、`deno`/`node`。
  - 托管下载严格限定官方 GitHub Releases HTTPS（`yt-dlp/yt-dlp` 与 `yt-dlp/FFmpeg-Builds` / macOS 架构匹配包），执行 SHA-256 校验、Mach-O / Shebang 可执行头校验、Zip-Slip 路径穿越防护与原子替换。

### 6.4 Quick Look 统一 `fillLeft` ⇄ `cinema` 隐藏栏、8 类格式规则与默认暂停
- **统一影院模式与隐藏栏** (`Sources/CharkleApp/Views/QuickLookOverlayView.swift`, `Sources/CharkleApp/Stores/AppCoordinatorStore.swift`, `Sources/CharkleApp/Views/Settings/GeneralSettingsPane.swift`):
  - 将检查器切换（`⌥⌘I`）与影院模式（`C`）统一收口到单一 `fillLeft` ⇄ `cinema` 状态机（`quickLookInspectorOverride`、`hasExplicitQuickLookModePref`、`showsInspectorPane`、`isCinemaMode`、`toggleQuickLookHideBar()`），消除顶栏冲突按钮；影院模式加深暗幕（`0.90`）、显示「影院模式」胶囊状态并支持可选「收起控制栏」（`eye.slash`）。
  - 支持全局默认模式 + 8 类格式覆盖规则（`videoBookmark`、`localVideo`、`image`、`socialPost`、`webBookmark`、`document`、`audio`、`model3D`）。
  - `QuickLookPreviewPreferences.autoPlayVideo` 默认 `false`，全链路透传至 `QuickLookOverlayView`、`QuickLookRichViewers`、`GalleryFilmstripView`（且 Quick Look 展开时自动压制胶片条后台播放）与 `GeneralSettingsPane`。

### 6.5 NLE 直接操控片段工作室、检查器双向联动与设置页
- **NLE 片段打点面板** (`Sources/CharkleApp/Views/Video/VideoClipAnnotationPanel.swift`, `Sources/CharkleApp/Views/QuickLookRichViewers.swift`):
  - 时间轴支持直接拖拽入点/出点手柄与平移整段选区（拖拽中实时 `seek(to:, autoPlay: false)` 预览视频帧），支持 `I` / `O` 快捷键设点、双向可编辑 `MM:SS` 起止时间输入框、点击片段执行区间限定播放 `[startSeconds, endSeconds]`（`StreamingFrameCaptureBridge.playBoundedRange` 到点自动暂停或 A-B 循环）、关键帧抓取与编辑态「移除关键帧」开关。
  - 修复已有片段素材在底栏点击「片段 N」无法折叠收起面板的边界问题，并保持打开带片段素材时默认自动展开。
- **下载弹窗与设置中心** (`Sources/CharkleApp/Views/Video/VideoDownloadModal.swift`, `Sources/CharkleApp/Views/Settings/LibrarySettingsPane.swift`, `Sources/CharkleApp/Views/InspectorView.swift`):
  - `VideoDownloadModal` 提供画质卡片选择、缺失账号/工具链行内引导以及「临时缓存（可随时释放）」vs「离线永久保留」切换。
  - `LibrarySettingsPane` 新增视频缓存明细（已下载数量/占用/可回收容量、按条释出与批量释放）、平台账号登录状态管理（B 站 / YouTube / 抖音）与托管工具链检测安装。
  - `InspectorView` 展示「视频片段」摘要列表，支持直接点击定位播放（未开 Quick Look 时打开并自动队列跳转，已开 Quick Look 时实时跳转）。

### 6.6 自动化测试与发布验证记录
- **严格零警告构建**: `swift build --build-tests -Xswiftc -warnings-as-errors` 通过（0 warnings）。
- **全量单元测试**: `swift test --skip-build` 全部 **345 / 345 tests（50 suites）** 通过，其中 `Tests/CharkleTests/VideoStudioClipsAuthCacheTests.swift` 包含 12 项专项端到端与安全单测，且 `SwarmMacOSAuditTests`、`HoverTooltipStandardTests`、`DouyinSyncParityTests` 均 100% 通过。
- **签名发布包与空载能耗**: `./scripts/build-app.sh release` 打包并通过 `/tmp` 干净副本 `codesign --verify --deep --strict --verbose=2`（`Charkle.app` 与 `CharkleSafariExtension.appex`），独立拉起后静置空载 CPU `< 1%`。
