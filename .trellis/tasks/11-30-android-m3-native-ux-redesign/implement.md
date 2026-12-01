# Android Material 3 Native UX & Adaptive UI Redesign — Implementation Plan

## 1. Ordered Implementation Checklist

### Step 1: Material 3 Expressive Design System Foundation (`designsystem/`)
- [x] Create `CharkleM3Theme.kt` (and transition/bridge `CharkleFluentTheme.kt` while keeping tested pure-Kotlin WCAG/ambient/palette math functions intact):
  - Configure `MaterialExpressiveTheme` (`ColorScheme`, `Shapes`, `Typography` `>= 12sp` with `tnum`, `MotionScheme.expressive()` + `reduceMotion` safe specs).
  - Enforce Zone A pure neutral surfaces (`#F5F5F6` / `#141518`), Studio Cobalt default accent (`#2A60E0` / `#5B8DEF`), calibrated optional system dynamic control accent, optional subtle shell tint, and Zone B artwork ambient glow + Color-Proofing override.
- [x] Create `M3ExpressiveComponents.kt` (replacing WinUI `FluentComponents.kt` patterns):
  - `M3FloatingNavBar` & `M3CaptureFab` (scroll-aware thumb-zone navigation + primary action).
  - `M3ConnectedButtonGroup` & `M3ConnectedIconButton` (morphing corner radii).
  - `M3SegmentedCardGroup`, `M3SegmentedSettingsRow`, `M3DisclosureCard` (`20dp` outer / `4dp` inner segmented list geometry).
  - `M3ScopePillHeader`, `M3SyncStatusPill`, `M3ExpressiveSnackbar`, and `reduceMotion`-aware `M3SyncProgressIndicator` (`LinearWavyProgressIndicator` / `LoadingIndicator` with linear/circular fallback).
- [x] Verify `CharkleDuotoneIcon.kt` and `MiniatureEmptyState.kt` harmonize seamlessly with the M3 surface and accent tokens.

### Step 2: Store Tab Extension, Adaptive Root Shell & Browse Hub (`store/`, `ui/shell/`, `ui/sidebar/`)
- [x] Add `PrimaryTab.Browse("browse", "目录")` in `CharkleAppStore.kt` while keeping `selectScope(...)` routing smoothly to `PrimaryTab.Library`.
- [x] Rebuild `ui/sidebar/DirectoryDrawerSheet.kt` into native M3 `DirectoryBrowseScreen` (used as the full thumb-friendly `目录` tab on Phone, quick Scope Jumper `ModalBottomSheet` from Gallery Top Bar, and collapsible sidebar on Expanded Tablet):
  - Quick Scopes 2x2 Bento cards + Recent 2-Folder Bounce card + Pinterest Spatial Explore launch card + Segmented Folder Tree (create/rename/color/delete dialogs in M3 `AlertDialog`) + Smart Folders + Popular Tags chips.
- [x] Rebuild `ui/shell/AdaptiveRootShell.kt`:
  - **Phone (`< 600dp`)**: Edge-to-edge content stage (no desktop border frame), scroll-linked M3 `M3FloatingNavBar` (`素材库 / 目录 / 收件箱 / 情绪板`) + `+` `M3CaptureFab`, clean Back stack (`Overlay -> MultiSelect -> SubScope -> Non-Library Tab`), Sync Diagnostics `ModalBottomSheet`, and Batch Move `ModalBottomSheet`.
  - **Tablet / Foldable (`>= 600dp`)**: M3 `NavigationRail` (`600..839dp`) / collapsible `PermanentDrawerSheet` (`>= 840dp`) + edge-to-edge stage + `320dp` right `AssetInspectorPanel` supporting pane (removing desktop `36dp` bottom status bar).

### Step 3: Native Gallery, Contextual Multi-Select & Unified M3 Search (`ui/gallery/`, `ui/search/`)
- [x] Redesign `ui/gallery/MasonryGalleryScreen.kt`:
  - Scroll-linked M3 Top App Bar (`←` Up when in sub-scope, tappable `[当前目录 ▾]` scope pill, `⇄` recent-folder bounce chip, `🔍` Search trigger, `筛选/视图` sheet trigger with badge, Sync status pill, `⚙` Settings trigger).
  - Active Filter Chips strip below top bar when filters are active (`清空筛选`).
  - Contextual Multi-Select TopAppBar (`✕`, `已选 N 项`, `全选/清空`) + floating bottom M3 Connected Batch Action Bar (`移动到`, `加标签`, `分享`, `移至回收站` / `恢复` / `彻底删除`).
  - `12.dp` pure-image `VerticalMasonry` (pinch-to-zoom, drag-select, alpha checkerboard) & M3 `CompactList` rows, Subfolder chips, Trash banner, and Moodboard highlight banner.
- [x] Redesign `ui/search/SearchAndFilterSheet.kt`:
  - Full-screen native M3 Search Overlay uniting `0ms` Quick Jump matches, FTS5/CJK/Pinyin/OCR search, Local Semantic Search, 10 Studio Color Swatches + `#RRGGBB` + CIELAB tolerance slider, and attribute filters.
  - Standalone M3 View & Visual Filter `ModalBottomSheet` (`纵向瀑布流 / 紧凑列表` `SingleChoiceSegmentedButtonRow`, column density control, sort order, color/kind/shape/rating filters).

### Step 4: Gesture Single-Asset Viewer, Two-Stage Inspector & Swipe Inbox (`ui/detail/`, `ui/inbox/`)
- [x] Redesign `ui/detail/AssetDetailScreen.kt` & `RichMediaViewers.kt`:
  - Vertical drag-down-to-dismiss gesture (at `1x` zoom) + Predictive Back support.
  - Floating M3 top bar (Back, title/index, `原色校对` chip, Rotate/Flip, Share) & bottom floating dock (filmstrip + Connected Action Bar).
  - Two-stage (`PartiallyExpanded` / `Expanded`) `28dp` M3 `ModalBottomSheet` Inspector on Phone and `320dp` pane on Tablet (`信息` & `相似素材` `SecondaryTabRow`, M3 segmented metadata cards, color swatches, tag chips with autocomplete, collapsible EXIF/AI Prompt).
- [x] Redesign `ui/inbox/InboxTriageScreen.kt`:
  - Horizontal card swipe gestures in Focus Triage mode (swipe-right to archive to suggested/recent folder with visual pill cue + Undo snackbar; swipe-left to skip) + thumb-zone M3 triage dock + `聚焦分拣 / 网格总览` `SingleChoiceSegmentedButtonRow` + Grid quick-archive folder strip.

### Step 5: Full-Screen Native Settings, Capture, Share, Moodboards, Pinterest & Widget (`ui/settings/`, `ui/capture/`, `ui/moodboard/`, `ui/pinterest/`, `system/`)
- [x] Redesign `ui/settings/SettingsSheet.kt` & `MultiBackendSyncSheet.kt` into a full-screen native Android Settings experience (collapsing M3 `LargeTopAppBar` + M3 Segmented Card Groups + full-screen `MultiBackendSyncScreen` subpage on Phone; 2-pane List-Detail on Tablet `>= 600dp`), keeping all OAuth/WebDAV/SAF/Cache logic and unit-tested helper signatures intact.
- [x] Restyle `ui/capture/CaptureSheet.kt` and `ui/capture/ShareReceiveActivity.kt` with `28dp` M3 `ModalBottomSheet`, M3 Expressive 2x2 capture tiles, segmented media/link selector, and wavy ingest progress.
- [x] Restyle `ui/moodboard/MoodboardsScreen.kt` (`20dp` collage cards + Extended FAB), `MoodboardStudioScreen.kt` (floating M3 pill top/bottom bars + `28dp` node inspector sheet), `ui/pinterest/PinterestExploreScreen.kt` (floating M3 search/tray pills + M3 sheets), and `system/InspirationGlanceWidget.kt` (Glance M3 studio tokens).

### Step 6: Unit Tests, Spec Sync & Purity Verification
- [x] Update and expand `CharkleFluentThemeTest.kt` (plus add M3 theme / gesture / navigation state unit tests) while keeping `CharkleCoreHardeningTest.kt` and `CharkleModelsTest.kt` 100% green.
- [x] Update `.trellis/spec/android/m3-expressive-design-system.md`, `.trellis/spec/android/index.md`, `.trellis/spec/android/fluent2-design-system.md` (deprecation pointer), and `android/README.md`.
- [x] Run full verification gates and purity checks.

## 2. Validation Commands

```bash
# 1. Rust FFI crate unit tests (workspace-decoupled)
cargo test --manifest-path android/rust/charkle-android-ffi/Cargo.toml

# 2. Android Kotlin unit tests & Debug APK compilation
(cd android && ./gradlew :app:testDebugUnitTest :app:assembleDebug --no-configuration-cache)

# 3. UI & Docs Purity Audit (zero middle-dot separator, zero forbidden violet hex, zero personal paths)
grep -rn $'\xc2\xb7' android/app/src/ .trellis/spec/android/ android/README.md
git status --porcelain
```

## 3. Risky Files & Rollback Points

- **`ui/settings/MultiBackendSyncSheet.kt` (2,300+ lines)**: Contains hardened Google OAuth Loopback/PKCE session controls, `client_secret.json` import, manual redirect URI paste fallback, and WebDAV Keystore test flows, plus unit-tested top-level functions (`validateGoogleClientId`, `resolveGoogleSharedFolderId`, `formatDriveQuotaBytes`). Refactor its visual containers and navigation wrapper carefully without altering any OAuth/sync state callbacks or top-level helper signatures.
- **`ui/moodboard/MoodboardStudioScreen.kt` & `ui/detail/AssetDetailScreen.kt` Gesture Nesting**: Ensure `AssetDetailScreen` vertical drag-to-dismiss only activates when `zoom <= 1.02f` and single pointer is active with `abs(dy) > abs(dx) * 1.25f`, so HorizontalPager swiping and 2-finger pinch-zoom never conflict.
- **`ui/inbox/InboxTriageScreen.kt` Horizontal Swipe**: Trigger archive/skip only past explicit horizontal threshold (`96.dp`) with smooth spring snap-back below threshold.

## 4. Pre-Start Checklist

- [x] `prd.md` converged with explicit `R1..R10` and testable `AC1..AC9`
- [x] `design.md` documents architecture, M3 Expressive + Adaptive tokens, screen layouts, and compatibility contracts
- [x] `implement.md` defines ordered implementation steps, validation commands, and gesture/OAuth risk guards
- [x] User reviews and approves the final planning summary before running `task.py start`
