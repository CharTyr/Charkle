# PRD: Windows Parity — Unified Context Menus, Manual Tag Autocomplete, Fixed-Width Sync Pill & Drive Sync Fast-Path

> **Package**: `windows` (`windows/crates/charkle-core`, `windows/ui`) · **Priority**: `P1` · **Base Branch**: `dev`  
> **Cross-Platform Design Authority**: [`DESIGN.md`](../../../DESIGN.md) · [`.trellis/spec/cross-platform/index.md`](../../spec/cross-platform/index.md)  
> **Windows Design & Guardrail Authority**: [`.trellis/spec/windows/fluent2-design-system.md`](../../spec/windows/fluent2-design-system.md) · [`.trellis/spec/windows/index.md`](../../spec/windows/index.md) · [`windows/AGENTS.md`](../../../windows/AGENTS.md)  
> **macOS Reference Commits (`dev`)**: `b55cbe6`, `cfb61fc`, `8cc3674`

---

## 1. Executive Summary & Scope

Complementing [`11-29-windows-hover-tooltip-standard`](../11-29-windows-hover-tooltip-standard/prd.md), four cohesive UX, interaction, and cloud-sync improvements have landed on macOS `dev` and should be mirrored onto Windows (`windows/crates/charkle-core/` + `windows/ui/`, zero edits to `Sources/`):

1. **Unified Concise Context Menus & Anti-Prose Copy Cleanup (`b55cbe6`)**
2. **Fixed-Width Top-Bar Sync Status Pill (`cfb61fc`)**
3. **Manual Asset Tag Autocomplete with Chinese Pinyin / Initials & Comma-Aware Multi-Tag Input (`cfb61fc`)**
4. **Google Drive Zero-Change Fast-Path No-Op, Silent Background Polling, Unified Cooldown Clock & Auto-Sync Interval Picker (`8cc3674`)**

---

## 2. Detailed Parity Specifications

### 2.1 Unified Concise Context Menus & Anti-Prose Copy (`b55cbe6`)

- **macOS Reference**: `Sources/CharkleCanvas/VirtualizedMasonryView.swift`, `Sources/CharkleApp/Views/CompactIndexGalleryView.swift`, `Sources/CharkleApp/Views/GalleryFilmstripView.swift`, `Sources/CharkleApp/Views/GalleryRingView.swift`, `Sources/CharkleCanvas/MoodboardCanvasView.swift`, `Sources/CharkleApp/Views/SidebarView.swift`, `Tests/CharkleTests/ContextMenuAndAntiSlopTests.swift`.
- **Contracts**:
  - **Gallery Asset Context Menus (All 4/5 Modes Identical)**: Cap top-level items to **7–8 concise actions** (`预览` / `打开`, `拷贝原文件`, `移动到文件夹 ▸`, `加入情绪板 ▸`, `合并版本` when applicable, `更多操作 ▸`, `移至回收站`), folding infrequent utilities (`设为主色筛选`, `在资源管理器中显示`, `离线保留`, `复制链接`, `AI 重新打标`) into `更多操作 ▸`.
  - **Moodboard Canvas & Node Context Menus**: Consolidate bloated 18+ item menus down to **~9 top-level items** by grouping flips, rotations, and alignment under `变换 ▸`.
  - **Sidebar Folder & Trash Menus**: Group secondary folder actions under `外观与颜色 ▸` and `离线与工具 ▸`; provide direct `清空回收站…` on the Trash destination row.
  - **Anti-Prose Copy Discipline**: Replace sentence-long buttons and explanatory walls inside Settings, Inspector, Popovers, and Empty States with short `Verb + Object` labels (`选择文件…`, `立即扫描`, `重新打标`).

### 2.2 Fixed-Width Top-Bar Sync Status Pill (`cfb61fc`)

- **macOS Reference**: `Sources/CharkleApp/Views/MainWindowView.swift` (`FloatingSyncStatusPill`), `Tests/CharkleTests/HoverTooltipStandardTests.swift` (`floatingSyncStatusPillFixedWidthContract`).
- **Contract**:
  - The top floating bar's sync indicator MUST occupy a **constant fixed-width icon/progress-ring slot** (`26×24px`) in every sync state (`idle`, `scanning`, `downloading`, `uploading`, `merging`, `error`, `pending`), showing live percentage/phase detail solely inside its `<Tooltip>` / popover rather than expanding inline text like `"拉取中 12%"` that shifts neighboring top-bar pills horizontally.

### 2.3 Manual Asset Tag Autocomplete (`cfb61fc`)

- **macOS Reference**:
  - Core: `Sources/CharkleCore/Database/TagAutocomplete.swift`
  - UI: `Sources/CharkleApp/DesignSystem/CharkleTagAutocompleteField.swift`
  - Call Sites: `InspectorView.swift` (single asset + Quick Look + multi-select batch), `MainWindowView.swift` (batch action bar tag popover), `SmartFolderEditorSheet.swift`
  - Tests: `Tests/CharkleTests/TagAutocompleteTests.swift`
- **Matching & Ranking Rules**:
  - Split drafts on `,` and `，` (`committedPrefixTags` + `activeToken`), stripping leading `#`/`＃` and whitespace. Autocomplete operates strictly on `activeToken` and excludes `committedPrefixTags`.
  - Match tiers (descending): **exact (`1.0`) > prefix (`0.9`) > substring (`0.8`) > full Mandarin pinyin (`0.75`) > pinyin initials (`0.65`) > multi-word all-terms (`0.60`)**.
  - Tie-breakers within same tier: current asset AI-suggested tag boost > recent manual tag rank > library asset usage count (`log2(1 + count)`) > shorter concise name > alphabetical.
  - Exclude tags already applied to the asset (in batch mode, exclude only tags present on **every** selected asset via `batchContext`). When `activeToken` exact-matches an already-applied tag, show a muted `"#<tag> 已添加"` indicator without offering duplicate creation, while keeping longer prefix matches selectable.
  - Canonicalize exact case-insensitive matches against `libraryTags` on commit (`"ui"` → `"UI"`), and auto-dismiss matching entries from `asset.suggestedTags` when manually added.
  - When focused with an empty query, show up to 6 recent + frequent library tags for 1-click tagging (hitting `Enter` on empty without arrow navigation must NOT accidentally apply the first row).
- **Keyboard, IME & Dismissal Rules**:
  - Inline attached suggestion tray beneath the input (zero `ScrollView`/Popover clipping, exact natural height capped at ~204px).
  - Respect IME composition (`isComposing` / `keyCode === 229`) before handling `ArrowUp`, `ArrowDown`, `Tab`, `Enter`, or `Escape`.
  - Clicking outside the input + tray immediately collapses the tray and blurs the field (without swallowing clicks onto gallery cards or other inputs); `Esc` collapses the tray (and blurs on empty / second press); `Tab` completes the active token in-place.

### 2.4 Google Drive Zero-Change Fast-Path, Silent Background Polling & Unified Cooldown (`8cc3674`) — **✅ 已全部落地（`fcf2e81` + `77ca01bc`）**

> **完成注记（`fcf2e81` + `77ca01bc`）**：本节 4 项均已在 Windows 落地并附回归测试——单请求 Google Drive 零变更快速短路（`try_fast_path_no_op`）、后台静默巡检与瞬态错误静默（`silent_until_activity` / `quiet_errors` / `reveal_progress_if_silent`）、前后台共享冷却时钟（`foreground_sync_cooldown_seconds` + `last_sync_completed_at` + `refresh_auto_sync` / `App.tsx` 焦点冷却），以及设置页 `自动同步间隔` 选择器（含「仅手动」）。本任务单剩余待落地范围收口为 **§2.1（右键精简与文案规范）、§2.2（固定宽顶部/状态栏同步指示）与 §2.3（手打标签实时联想）**。

- **macOS Reference**:
  - `Sources/CharkleCore/Contracts/SyncModels.swift` (`defaultAutoSyncIntervalSeconds = 300`, `autoSyncIntervalOptions`, `foregroundSyncCooldownSeconds(for:)`, `DriveTransport.supportsGlobalChangeFeedFastPath`)
  - `Sources/CharkleCore/Sync/DirectAPITransport.swift` (`supportsGlobalChangeFeedFastPath = true`)
  - `Sources/CharkleCore/Sync/DriveSyncEngine.swift` (`SyncExecutionOptions.silentUntilActivity`, `allowFastPathNoOp`, `fastPathFullVerifyIntervalSeconds = 1800`, `tryFastPathNoOp`, `revealProgressIfSilent`)
  - `Sources/CharkleCore/LiveCharkleEngine.swift` (`syncNow(background:)`, unified `lastSyncCompletedAt` cooldown)
  - `Sources/CharkleApp/CharkleAppEntry.swift`, `Sources/CharkleApp/Stores/SyncAndAIStore.swift`, `Sources/CharkleApp/Views/Settings/SyncSettingsPane.swift`
  - Tests: `Tests/CharkleTests/SyncFastPathAndCooldownTests.swift`
- **Contracts**:
  1. **Single-Request Drive Fast-Path No-Op**: On background polls for non-shared Google Drive (`DirectAPITransport`) with a warm in-memory layout (`< 30 min` since last full verify), valid `startPageToken`, `boardsSynced == true`, empty `pendingOps`, empty dirty projections (`boards`/`thumbnails`/`embeddings`), and no missing pinned originals: issue **one** `changes.list(pageToken:)` request. If `changes` is empty and `nextPageToken == nil`, advance `startPageToken` if changed, update `lastSyncedAt`, and return immediately without listing `.charkle/ops` or paginating thousands of `.charkle/thumbnails` entries. Fall back to full sync immediately on any remote change, `410` expired token, local dirty state, 30-minute safety expiry, or manual sync.
  2. **Silent Background Probes**: Suppress `.scanning` / `.downloading (12%)` status broadcasts during background probes until real remote downloads or local uploads actually begin (`revealProgressIfSilent()`), keeping the top bar serene on zero-change polls.
  3. **Unified Cooldown Clock & Settings Interval Picker**:
     - Default `autoSyncIntervalSeconds = 300` (5 min); Settings (`SyncSettingsPane`) exposes presets: `120` (`每 2 分钟`), `300` (`每 5 分钟`), `600` (`每 10 分钟`), `1800` (`每 30 分钟`), `0` (`仅手动`).
     - Foreground window-activation cooldown (`foregroundSyncCooldownSeconds`): `0` → disabled (`None`), `<= 180` → `interval`, `> 180` → `clamp(interval / 2, 180, 600)` (e.g., `300s` → `180s`).
     - Background timer and foreground activation share one `lastSyncedAt` completion timestamp so manual, foreground, and background syncs never fire back-to-back.

---

## 3. Acceptance Criteria

- [ ] **AC-1**: Gallery, Moodboard, and Sidebar context menus match the consolidated macOS structure with concise copy.
- [ ] **AC-2**: Top bar sync status indicator maintains constant width across all sync phases (zero horizontal layout jitter).
- [ ] **AC-3**: Manual tag autocomplete works in Inspector (single + Quick Look + batch), multi-select tag popover, and Smart Folder rules with Pinyin/initials, comma multi-tag parsing, IME guard, click-outside dismissal, and `Esc`/`↑`/`↓`/`Tab`.
- [x] **AC-4**: Background Google Drive no-op polls make strictly `1` `changes.list` call (`0` `listFiles` calls), emit `0` busy status phases, break out immediately on remote/local changes, share one foreground/background cooldown clock, and honor the Settings auto-sync interval picker (including `仅手动`). *(Landed in `fcf2e81` + `77ca01bc`)*
