# Android Material 3 Native UX & Adaptive UI Redesign

## Goal

Redesign the Charkle Android client (`android/app/`) from a Windows 11 Fluent 2 desktop-window port into an authentic Google Material 3 (M3 Expressive + M3 Adaptive) native Android experience — reorganizing navigation, thumb-zone controls, gestures, sheets, and full-screen pages around Android interaction habits while preserving 100% functional parity with the existing application and adhering to root `DESIGN.md` studio neutrality.

## Confirmed Facts & Codebase Anchors

- **Current Desktop-Port Bottlenecks**:
  - `android/app/src/main/java/com/charkle/android/designsystem/CharkleFluentTheme.kt:55-102` and `FluentComponents.kt` implement WinUI 3 `4dp/8dp/10dp` sharp geometry, directional bevel borders, `40x20dp` desktop switches, and non-spring linear-deceleration tweens.
  - `android/app/src/main/java/com/charkle/android/ui/shell/AdaptiveRootShell.kt:344-600` wraps Android content in desktop window frames, places folder/tag/smart-folder navigation inside a left `ModalNavigationDrawer` (conflicting with Android system edge-swipe Back gestures and requiring top-left reach), and renders a desktop `36dp` bottom status bar on tablets.
  - `android/app/src/main/java/com/charkle/android/ui/settings/SettingsSheet.kt:92-180` and `ui/search/SearchAndFilterSheet.kt` fragment search and settings across desktop-style popup dialogs and cramped modal sheets.
- **Available Dependencies & Shared Core**:
  - `android/gradle/libs.versions.toml:7-42` already provides `androidx.compose:compose-bom:2026.11.01`, `androidx.compose.material3:material3:1.5.0` (`MaterialExpressiveTheme`, `MotionScheme.expressive()`, `SearchBar`, `ModalBottomSheet`, `SegmentedButton`, `LinearWavyProgressIndicator`, `LoadingIndicator`), and `material3-adaptive-navigation-suite:1.5.0`.
  - `android/app/src/main/java/com/charkle/android/store/CharkleAppStore.kt`, `core/CharkleRepository.kt`, `OAuthRedirectActivity.kt`, `system/GoogleOAuthKeepAliveService.kt`, `system/CharkleSyncWorker.kt`, and `android/rust/charkle-android-ffi/` already implement all business logic, lossless `/.charkle/` sync, loopback/PKCE Google OAuth, and lock-free media path caching.
- **Brand & Purity Guardrails (`DESIGN.md` & `AGENTS.md`)**:
  - Main workspace surfaces remain 90-95% high-purity neutral (`#F5F5F6` Light / `#141518` Dark), default accent is Studio Cobalt (`#2A60E0` / `#5B8DEF`), zero violet UI chrome (`OKLCH 270-330 deg`), `>= 12sp` readable typography with `tnum` tabular numerals, and zero middle-dot separators in UI strings or documentation.

## Requirements

- **R1 — Studio-Calibrated Material 3 Expressive Design System**:
  - Replace Windows Fluent 2 styling with a native M3 Expressive design system (`MaterialExpressiveTheme` + `MotionScheme.expressive()` with `reduceMotion` accessibility fallback) while preserving pure-Kotlin WCAG `>= 4.5:1` accent calibration, optional system dynamic accent on controls (`followSystemAccentOnControls`), optional subtle wallpaper shell tint (`useWallpaperWorkspaceTint`), artwork ambient glow (`6%/10%` Inspector, `10%/14%` Quick Look) with 1-tap Color-Proofing (`defaultColorProofing`), concentric M3 corner hierarchy (`8dp / 12dp / 16dp / 20dp / 28dp / Pill`), connected button groups, and M3 segmented card lists (`20dp` outer / `4dp` inner corners).
- **R2 — Thumb-First Phone Navigation & Edge-Back Safe Architecture (`< 600dp`)**:
  - Eliminate the left-edge `ModalNavigationDrawer` conflict on phones by providing a thumb-zone bottom M3 Expressive navigation bar (auto-hiding smoothly on downward gallery scroll and reappearing on upward scroll) with 4 clear destinations — **素材库** (Gallery), **目录** (Folders, Smart Folders, Tags & Pinterest Browse Hub), **收件箱** (Inbox with calm tabular count), and **情绪板** (Moodboards) — paired with a primary **采集 (`+`) FAB**.
  - Support fast in-place scope switching directly from the Gallery top bar via a tappable scope pill (opening a quick folder/scope jumper sheet), a 1-tap Recent 2-Folder Bounce (`⇄`) chip, and a clean Up/Back return to `全部素材` when viewing a sub-scope.
- **R3 — Native M3 Adaptive Tablet & Foldable Layout (`>= 600dp`)**:
  - Remove the desktop window border frame and `36dp` bottom status bar; adopt M3 Adaptive navigation (`NavigationRail` on Medium `600..839dp` and collapsible `PermanentNavigationDrawer` sidebar on Expanded `>= 840dp` with integrated primary Capture FAB and subtle sync status pill) plus a `320dp` right Supporting Pane for `AssetInspectorPanel` (and multi-select inspector summary).
- **R4 — Unified Native Android Search & Visual Filter Experience**:
  - Consolidate keyword search (FTS5 / CJK / Pinyin / OCR), `0ms` Quick Jump (folders, smart folders, boards, tags, assets), and Local Semantic Search into a single native Android full-screen M3 `SearchBar` / Search View triggered from the top bar, alongside an M3 Filter & View BottomSheet / inline filter chip strip covering all 10 Studio Color Swatches, `#RRGGBB` input, CIELAB tolerance slider, media kinds, aspect ratios, star ratings, offline-pinned filter, sort order, Masonry vs Compact List toggle, and column density.
- **R5 — Native Contextual Multi-Select & Gallery Ergonomics**:
  - Preserve pure-image `VerticalMasonry` and `CompactList` views, anchor-preserving pinch-to-zoom (`1..5` phone / `2..7` tablet columns), pull-to-refresh sync, subfolder shortcut strip, Trash recovery/empty strip, and moodboard-locate highlight banner.
  - Long-press (with haptic feedback) and drag-select transition the top bar into a native Android **Contextual Selection TopAppBar** (`✕` exit, `已选 N 项`, `全选/反选`) and present a floating bottom M3 Connected Batch Action Bar (`移动到`, `标签`, `离线缓存`, `分享`, `移至回收站` / `恢复` / `彻底删除`), cleanly dismissed via system Back.
- **R6 — Gesture-Driven Single-Asset Preview & Two-Stage Inspector**:
  - Upgrade `AssetDetailScreen` with edge-to-edge M3 floating top/bottom controls, **vertical swipe-down-to-dismiss** (at `1x` zoom), Android **Predictive Back** support, 1-tap Color-Proofing chip, filmstrip scrubber, M3 Connected Action Group, and all `RichMediaViewers` (zoomable image with alpha checkerboard, ExoPlayer video/audio with wavy progress, multi-page PDF, text/code/markdown, social & GitHub cards).
  - Present `AssetInspectorPanel` (`信息` & `相似素材` M3 tabs, editable title/notes/URL, clickable color palette swatches, copy/remove/autocomplete tag chips, collapsible EXIF & AI Prompt metadata) as a swipe-up 2-stage (`PartiallyExpanded` / `Expanded`) M3 `ModalBottomSheet` (`28dp` corners) on phones and a docked `320dp` supporting pane on tablets.
- **R7 — Swipe-Card & Grid Dual-Mode Inbox Triage**:
  - Add native **horizontal card swipe gestures** in Focus Triage mode (swipe right with visual target-folder cue to archive into recommended/recent folder; swipe left to skip to next item) alongside ergonomic thumb-zone M3 triage actions, Color-Proofing toggle, progress indicator, and Grid Overview mode with sticky quick-archive folder chips.
- **R8 — Full-Screen Native Settings & Hardened Multi-Backend Sync**:
  - Promote Settings from a constrained popup modal to a full-screen native Android Settings page (single-column M3 segmented card groups with subpage navigation and Predictive Back on phones; 2-pane List-Detail layout on tablets `>= 600dp`), keeping 100% of Appearance, Multi-Backend Sync (Google Drive Loopback/PKCE OAuth + `GoogleOAuthKeepAliveService` + manual fallback, WebDAV with live test, Local/SAF folder sync, background interval, sync flags), Storage/Cache budget & eviction, Sync Diagnostics sheet, and About details intact.
- **R9 — M3 Expressive Capture, System Share, Moodboard Studio, Pinterest & Widget Parity**:
  - Restyle `CaptureSheet`, `ShareReceiveActivity` (`28dp` M3 translucent bottom sheet), `MoodboardsScreen` (collage cards + Extended FAB), `MoodboardStudioScreen` (floating M3 pill bars + bottom sheet node inspector + `.png`/`.charkleboard` export), `PinterestExploreScreen` (floating M3 search/tray pills + Pin/Board sheets), and `InspirationGlanceWidget` to the unified M3 design language with zero functional regression.
- **R10 — Documentation, Spec Sync & Automated Verification**:
  - Update `android/README.md`, `.trellis/spec/android/index.md`, and `.trellis/spec/android/m3-expressive-design-system.md` (deprecating/superseding `fluent2-design-system.md` on Android) to reflect the new native M3 architecture, and keep all unit tests (`CharkleCoreHardeningTest`, `CharkleModelsTest`, and updated M3 theme/navigation unit tests) plus Debug APK compilation green.

## Acceptance Criteria

- [x] **AC1 (R1)**: All Android UI screens render through the new M3 Expressive theme and component primitives with zero remaining WinUI `4dp` bevel chrome; main gallery and board canvases stay strictly neutral (`#F5F5F6` / `#141518`), tokens pass the zero-violet (`OKLCH 270-330 deg`) and WCAG `>= 4.5:1` unit tests, and zero UI strings or docs contain the middle-dot character.
- [x] **AC2 (R2, R3)**: Phone (`< 600dp`) uses the 4-destination bottom navigation (`素材库 / 目录 / 收件箱 / 情绪板`) + primary `+` Capture FAB with scroll-linked hide/reveal and zero left-edge drawer gesture conflict; Tablet/Foldable (`>= 600dp`) uses M3 `NavigationRail` / collapsible sidebar + `320dp` right Inspector Supporting Pane with no bottom desktop status bar.
- [x] **AC3 (R2, R4)**: Users can switch folders, smart folders, tags, recent-2-folder bounce, and Pinterest Explore from the `目录` hub or Gallery top scope jumper, and open the unified full-screen M3 Search View (`0ms` Quick Jump + FTS5/Pinyin/OCR + Semantic Search + Color/Tolerance/Attribute filters).
- [x] **AC4 (R5)**: Gallery supports both `VerticalMasonry` and `CompactList`, pinch-to-zoom column density, pull-to-refresh, subfolder chips, and Trash actions; long-press/drag-select activates the Contextual Selection TopAppBar + bottom M3 Connected Batch Action Bar and exits cleanly via system Back.
- [x] **AC5 (R6)**: `AssetDetailScreen` supports vertical swipe-down-to-dismiss, Predictive Back, 1-tap Color-Proofing, all rich media viewers, and 2-stage M3 `ModalBottomSheet` Inspector (`信息` + `相似素材`) with full metadata editing, tag autocomplete, and color filter jump.
- [x] **AC6 (R7)**: `InboxTriageScreen` supports horizontal swipe-right (archive to suggested/target folder) and swipe-left (skip) card gestures with visual cues, plus full parity in Grid Overview batch triage.
- [x] **AC7 (R8)**: Settings opens as a full-screen native Android route (2-pane List-Detail on `>= 600dp`) with full Predictive Back support and 100% parity across Appearance, Google Drive Loopback/PKCE OAuth, WebDAV, Local/SAF sync, Storage/Cache eviction, and Sync Diagnostics.
- [x] **AC8 (R9)**: `CaptureSheet`, `ShareReceiveActivity`, `MoodboardsScreen`, `MoodboardStudioScreen` (freeform/editorial layout, notes, frames, connectors, ink, locate-in-library, `.png`/`.charkleboard` export), `PinterestExploreScreen`, Quick Settings Tile, and Glance Widget operate without regression.
- [x] **AC9 (R10)**: `./gradlew :app:testDebugUnitTest :app:assembleDebug` (and Rust `charkle-android-ffi` unit tests) pass with zero errors, and `.trellis/spec/android/` + `android/README.md` accurately document the M3 native architecture.

## Out of Scope

- Modifying Windows (`windows/`), macOS (`Sources/`), iOS (`ios/`), or Web (`web/`) UI or adding `charkle-android-ffi` to `windows/Cargo.toml` workspace members.
- Changing the `/.charkle/` sync wire format, `.charkleboard` ZIP schema, SQLite schema, or UniFFI Rust surface (`android/rust/charkle-android-ffi/`).
- Introducing third-party UI frameworks, external navigation libraries with heavy annotation processors, or remote analytics dependencies.
