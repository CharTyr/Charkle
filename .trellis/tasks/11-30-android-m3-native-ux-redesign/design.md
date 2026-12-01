# Android Material 3 Native UX & Adaptive UI Redesign — Technical Design

## 1. Architecture & Layer Boundaries

The redesign is strictly scoped to the Android presentation layer (`android/app/src/main/java/com/charkle/android/designsystem/`, `ui/`, `store/CharkleAppStore.kt` UI-tab enum extension, `system/InspirationGlanceWidget.kt`, and `android/app/src/test/`) plus Android documentation (`.trellis/spec/android/`, `android/README.md`).

- **Untouched Core Layers**:
  - `windows/crates/charkle-core/` and `android/rust/charkle-android-ffi/` (UniFFI bindings, Tokio runtime, loopback OAuth, SQLite + FTS5 + Pinyin, `/.charkle/` sync engine).
  - `core/CharkleRepository.kt`, `core/AndroidSecretVaultImpl.kt`, `core/CharkleModels.kt`, `OAuthRedirectActivity.kt`, `system/GoogleOAuthKeepAliveService.kt`, `system/CharkleSyncWorker.kt`, `system/QuickCaptureTileService.kt`.
- **State Layer (`store/CharkleAppStore.kt`)**:
  - Extend `PrimaryTab` with `Browse("browse", "目录")` (`Library`, `Browse`, `Inbox`, `Moodboards`) while keeping `selectScope(...)` auto-switching `activeTab = PrimaryTab.Library` so selecting any folder, smart folder, or tag from `目录` immediately opens its gallery with clean Back return.
  - Keep all existing public state fields, `MediaPathCache`, OAuth PKCE/Loopback state machine, sync cooldowns, and helper functions (`CharkleCoreHardeningTest` invariants) 100% intact.

## 2. Google Material 3 (M3 Expressive + M3 Adaptive) Design System

### 2.1 Theme & Color Architecture (`CharkleM3Theme.kt`)

Built on `MaterialExpressiveTheme` (`androidx.compose.material3:material3:1.5.0`) + `MotionScheme.expressive()`:

- **Studio Neutral Surface Hierarchy (Zone A — `DESIGN.md §2.1`)**:
  - Light: `background / surface = #F5F5F6`, `surfaceContainerLowest = #FFFFFF`, `surfaceContainerLow = #F2F2F4`, `surfaceContainer = #ECECEF`, `surfaceContainerHigh = #E5E6EA`, `surfaceContainerHighest = #DEDFE4`, `onSurface = #18191C`, `onSurfaceVariant = #5C6069`, `outlineVariant = rgba(0,0,0,0.08)`.
  - Dark: `background / surface = #141518`, `surfaceContainerLowest = #0F1013`, `surfaceContainerLow = #18191D`, `surfaceContainer = #1C1D21`, `surfaceContainerHigh = #24262B`, `surfaceContainerHighest = #2D3036`, `onSurface = #F2F3F5`, `onSurfaceVariant = #A1A6B0`, `outlineVariant = rgba(255,255,255,0.09)`.
- **Accent & Optional Dynamic Color Calibration**:
  - Default Primary: Studio Cobalt (`#2A60E0` Light / `#5B8DEF` Dark), zero violet (`OKLCH 270-330 deg`).
  - When `followSystemAccentOnControls == true` (Android 12+): extract primary hue from `dynamicLightColorScheme` / `dynamicDarkColorScheme`, calibrate contrast via pure-Kotlin WCAG `>= 4.5:1` math (`deriveStudioAccentPalette` / `deriveFluentAccentPalette` preserved for compatibility), and map onto `primary`, `onPrimary`, `primaryContainer`, `onPrimaryContainer`, `secondaryContainer` while **never tinting `background` or gallery canvas surfaces**.
  - When `useWallpaperWorkspaceTint == true`: apply ultra-low-saturation tonal shell tint (`deriveWorkspaceTintPalette`) solely to navigation bar / rail / drawer containers, keeping gallery and moodboard canvases strictly neutral.
- **Artwork Ambient Harmony & Color-Proofing (Zone B)**:
  - Single-Asset Preview (`AssetDetailScreen`), Inspector top header (`AssetInspectorPanel`), and Inbox Focus Triage (`InboxTriageScreen`) render subtle radial/vertical ambient glow (`computeAmbientTintAlpha`: `6%/10%` Inspector, `10%/14%` Quick Look) + soft tonal chip containers from `asset.dominantColors.firstOrNull()`.
  - Activating `原色校对` (`colorProofing`) immediately zeroes ambient alpha (`0f`) and locks pure neutral background (`#0D0E10` Dark / `#F5F5F6` Light).

### 2.2 Concentric M3 Shape, Typography & Expressive Primitives (`M3ExpressiveComponents.kt`)

- **Concentric Corner Scale (`M3Radii`)**:
  - `ExtraSmall = 8.dp` (compact badges, inner segmented items)
  - `Small = 12.dp` (masonry media cards, thumbnails; inner = `6.dp`)
  - `Medium = 16.dp` (menus, popovers, inline cards)
  - `Large = 20.dp` (outer segmented card groups, moodboard cards)
  - `ExtraLarge = 28.dp` (`ModalBottomSheet`, `AlertDialog`, expanded `SearchBar`)
  - `Full = CircleShape` (floating toolbars, chips, search bar trigger, connected group outer ends)
- **Core Reusable M3 Components**:
  - `M3FloatingNavBar` + `M3CaptureFab`: Thumb-zone bottom pill navigation bar + morphing primary `+` FAB on Compact screens, supporting scroll-linked vertical slide-out/in.
  - `M3ConnectedButtonGroup` & `M3ConnectedActionButton`: Outer `CircleShape` ends + inner `8.dp` corners that morph to `16.dp` on press/selection via `MotionScheme.expressive().fastSpatialSpec()`.
  - `M3SegmentedCardGroup` & `M3SegmentedRow`: Modern Android 16 grouped list pattern (`top = 20.dp, bottom = 4.dp` for first item, `4.dp` for middle items, `top = 4.dp, bottom = 20.dp` for last item, `20.dp` for single item, separated by `2.dp` spacing).
  - `M3ScopePillHeader`: Tappable scope selector pill (`全部素材 ▾` / `Folder ▾`) + `⇄` Recent-Folder Bounce icon chip.
  - `M3ExpressiveSnackbar`: Floating pill notification banner at bottom clearance with semantic status icon and optional Undo / Action button.
  - `M3SyncStatusIndicator`: Subtle status badge (idle check / wavy syncing indicator / amber pending count / error alert) opening the M3 Sync Diagnostics BottomSheet.

## 3. Screen-by-Screen Information Architecture & Android Operation Logic

### 3.1 Adaptive Root Shell (`ui/shell/AdaptiveRootShell.kt`)

```text
Phone (< 600dp)                                   Tablet / Foldable (>= 600dp)
┌──────────────────────────────────────────┐      ┌──────┬─────────────────────────┬───────────┐
│ [全部素材 ▾] [⇄]        [🔍] [筛选] [⚙] │      │ [+]  │ [面包屑 ▾] [🔍 搜索...] │ 检查器    │
├──────────────────────────────────────────┤      │      ├─────────────────────────┤ [信息|相似]│
│                                          │      │ 素材 │                         │           │
│   Edge-to-Edge Pure Neutral Gallery /    │      │ 目录 │  Pure Neutral Gallery / │ 色板/标签 │
│   Browse Hub / Swipe Inbox / Moodboards  │      │ 收件 │  Inbox / Moodboards     │ 备注/EXIF │
│                                          │      │ 情绪 │                         │           │
│  ╭───────────────────────────╮  ╭─────╮  │      │ ──── │                         │ (320dp    │
│  │ 素材库  目录  收件箱  情绪板 │  │  +  │  │      │ 同步 │                         │  Pane)    │
│  ╰───────────────────────────╯  ╰─────╯  │      │ 设置 │                         │           │
└──────────────────────────────────────────┘      └──────┴─────────────────────────┴───────────┘
```

- **Phone (`< 600dp`)**:
  - **Zero Left-Drawer Gesture Conflict**: Left `ModalNavigationDrawer` is retired on phones. All folder/tag/smart-folder/Pinterest organization lives natively in the **`目录` (Browse)** bottom tab AND via a fast **Scope Jumper `ModalBottomSheet`** when tapping the `[当前目录 ▾]` pill in the Gallery Top Bar.
  - **Scroll-Linked Chrome**: Scrolling down in `MasonryGalleryScreen` smoothly collapses the bottom floating bar + FAB downward (`translationY`) to give 100% full-bleed screen height to artwork; scrolling up or reaching top reveals it immediately.
  - **Clean Back Stack**:
    1. Full-screen overlays (`AssetDetailScreen`, `MoodboardStudioScreen`, `PinterestExploreScreen`, full-screen `SettingsScreen`, full-screen `SearchOverlay`) pop first with Predictive Back.
    2. Multi-select mode exits on Back.
    3. Sub-scope in `Library` (`Folder`, `SmartFolder`, `Tag`, `Recent`, `Untagged`, `Trash`) returns cleanly to `LibraryScope.AllItems` on Back.
    4. Non-Library primary tab (`Browse`, `Inbox`, `Moodboards`) returns to `Library` on Back.
- **Medium (`600..839dp`) & Expanded (`>= 840dp`)**:
  - Medium uses an `80.dp` M3 `NavigationRail` (top primary `+` Capture FAB, 4 destinations, Pinterest shortcut, bottom Sync & Settings icons; tapping `目录` shows the full Browse view or toggles an expandable folder pane).
  - Expanded (`>= 840dp`) offers a toggleable `268.dp` M3 `PermanentDrawerSheet` sidebar (`DirectoryBrowserContent`) + main canvas + `320.dp` right `AssetInspectorPanel` supporting pane.

### 3.2 Browse / Directory Hub (`ui/sidebar/DirectoryDrawerSheet.kt` -> `DirectoryBrowseScreen` + Tablet Sidebar)

- Serves both as the dedicated **`目录`** screen on Phone and the Expanded sidebar on Tablet:
  1. **Inline Filter Pill** (`搜索文件夹、标签或情绪板`).
  2. **Quick Scopes 2x2 Expressive Bento Grid**: `全部素材`, `最近浏览`, `未打标签`, `回收站` + 1-tap **Recent 2-Folder Bounce** banner when available.
  3. **Pinterest Spatial Explore Feature Card**: 1-tap launch into 2D spatial discovery.
  4. **Hierarchical Folder Tree (M3 Segmented Card Group)**: Expand/collapse chevrons, custom folder duotone colors, item counts, `+ 新建` button, per-folder overflow menu (`新建子文件夹`, `重命名`, `设置颜色` 8 swatches, `删除文件夹` M3 AlertDialog with keep-assets vs trash-contents options).
  5. **Smart Folders Section** & **Popular Tags FlowRow** (`InputChip` / `FilterChip` with tabular counts).

### 3.3 Gallery & Contextual Multi-Select (`ui/gallery/MasonryGalleryScreen.kt`)

- **Normal Mode Top App Bar**:
  - Leading: If in sub-scope (`Folder` / `Tag` / `SmartFolder` / `Trash`), shows `←` Up button back to `全部素材`; Tappable Scope Title Pill (`当前范围 ▾` -> opens quick Scope Jumper BottomSheet) + `⇄` Recent-Folder Bounce icon chip.
  - Trailing: `🔍` (opens Unified Search Overlay), `筛选/视图` icon with active filter badge (opens M3 Filter & View BottomSheet, plus optional active filter chips row right below the top bar with 1-tap clear!), Sync indicator, and `⚙` Settings icon.
- **Contextual Multi-Select Mode**:
  - Triggered via long-press (`HapticFeedbackType.LongPress`) or drag-select across grid items.
  - Top bar morphs into M3 Contextual Selection Bar (`✕` exit, `已选 N 项`, `全选` / `清空`).
  - Bottom bar morphs into M3 Floating **Connected Batch Action Bar**: `移动到` (Folder Picker BottomSheet), `加标签` (Batch Tag Dialog/Sheet), `移至回收站` (or in Trash: `恢复` + `彻底删除`).
- **Grid Stage**:
  - `PullToRefreshBox` with M3 indicator.
  - Subfolder horizontal `AssistChip` strip + `+ 子文件夹` chip when inside a folder.
  - Trash banner card (`恢复全部` / `清空回收站`) when in `LibraryScope.Trash`.
  - `12.dp` pure-image masonry cards (`LazyVerticalStaggeredGrid`) with anchor-locked pinch-to-zoom (`1..5` phone / `2..7` tablet) and `CompactList` Tactile Studio rows (`LazyColumn`).

### 3.4 Unified Search & Visual Filter (`ui/search/SearchAndFilterSheet.kt`)

- **Full-Screen Native M3 Search Overlay**:
  - Top M3 `SearchBar` input (`搜索标题、备注、拼音、OCR 文字或快速跳转…`) + Clear & Voice/Semantic trigger.
  - When query is non-empty:
    1. **Instant `0ms` Quick Jump Matches** (`QuickJumpMatchDto` chips/rows for instant jump to Folders, Smart Folders, Moodboards, Tags, or Assets).
    2. **Apply Keyword Filter to Gallery** primary action row + **Local Semantic Search (`语义近似检索`)** expandable result grid.
  - Below / When query is empty:
    - **Studio Color Search Card**: 10 calibrated swatches + `#RRGGBB` live-validated input + CIELAB tolerance M3 `Slider` (`极近 / 相近 / 宽泛`).
    - **Quick Filter Chips**: Media Kinds, Aspect Shapes, Star Rating (`1★+..5★`), Offline Pinned toggle, Sort Order.
- **Gallery View & Filter BottomSheet**:
  - Accessible directly from the Gallery top bar without opening keyboard: `纵向瀑布流 / 紧凑列表` `SingleChoiceSegmentedButtonRow`, Column Density `- / +` stepper & slider, Sort chips, and Color/Kind/Shape/Rating filters.

### 3.5 Single-Asset Immersive Preview & Inspector (`ui/detail/AssetDetailScreen.kt`)

- **Immersive Gestures**:
  - `HorizontalPager` for swipe left/right across assets.
  - **Vertical Drag-to-Dismiss**: When zoom `<= 1.02f`, vertical drag translates and scales (`0.84f..1f`) the stage with proportional backdrop alpha fade; releasing past `110.dp` or fling velocity dismisses cleanly, otherwise springs back via `MotionScheme.expressive().defaultSpatialSpec()`.
  - **Predictive Back**: `BackHandler` / edge back cleanly exits Inspector sheet first (if open), then dismisses detail viewer.
- **Floating M3 HUD**:
  - Top Floating Bar: Back icon button, title + `index / total` (`tnum`), `原色校对` toggle chip, Rotate/Flip menu, System Share button.
  - Bottom Floating Dock: Compact `8.dp` filmstrip + M3 **Connected Action Bar** (`评分 ★`, `移动`, `详情 ↑`, `离线`, `删除`).
- **Two-Stage Inspector (`ModalBottomSheet` on Phone, `320.dp` Pane on Tablet)**:
  - `SecondaryTabRow` (`信息` / `相似素材`), ambient top header gradient (`6%/10%`), M3 Segmented Cards for Title/Notes/Source URL, clickable Dominant Color Swatches (copy HEX / filter gallery by color), Tag `InputChip` flow with tap-to-copy + `×` delete + inline autocomplete suggestions, and collapsible EXIF / AI Prompt / Technical Metadata rows.

### 3.6 Swipe-Card Inbox Triage (`ui/inbox/InboxTriageScreen.kt`)

- **Top Header**: Pending count badge + M3 `LinearWavyProgressIndicator` (session progress) + `聚焦分拣 / 网格总览` `SingleChoiceSegmentedButtonRow` + `原色校对` icon toggle.
- **Focus Triage Card Stage**:
  - Interactive horizontal `pointerInput` drag on the active artwork card:
    - **Swipe Right (`> +96.dp`)**: Card tilts slightly (`<= 4 deg`) with primary container pill `"归档至 <推荐目录 / 最近目录>"` -> archives asset via `store.moveAssetsToFolder(...)` (or opens Folder Picker if no target folder exists yet) with Undo snackbar!
    - **Swipe Left (`< -96.dp`)**: Card shows neutral pill `"跳过下一张"` -> advances focus index cleanly.
  - Bottom Thumb-Zone Dock: Primary filled button `"归档至 <推荐目录>"` + `"选目录…"` tonal button + Connected secondary actions (`移至回收站`, `★ 标星`, `查看详情`, `跳过`).
- **Grid Overview Mode**: Sticky M3 quick-archive folder `AssistChip` row + multi-select masonry grid.

### 3.7 Full-Screen Native Settings & Multi-Backend Sync (`ui/settings/SettingsSheet.kt`, `MultiBackendSyncSheet.kt`)

- Presented as a full-screen edge-to-edge M3 Settings screen (`BackHandler` returns from subpage -> root settings -> workspace):
  - **Phone (`< 600dp`)**: Collapsing M3 `LargeTopAppBar` ("设置") + scrollable M3 Segmented Card Groups (`云端与多后端同步`, `外观与显示`, `存储与离线缓存`, `关于`). Tapping `配置多后端与账号` navigates smoothly to the full-screen `MultiBackendSyncScreen` subpage.
  - **Tablet (`>= 600dp`)**: 2-pane List-Detail layout (`240.dp` left M3 category list + right scrollable detail pane).
  - Preserves 100% of `MultiBackendSyncSheet.kt` logic and helpers (`validateGoogleClientId`, `resolveGoogleSharedFolderId`, `formatDriveQuotaBytes`, Google OAuth `client_secret.json` picker, Client ID/Secret entry, Loopback/PKCE sign-in, manual callback fallback card, WebDAV profile editor & connection test, SAF local directory picker).

## 4. Compatibility, Trade-Offs & Rollback Strategy

- **Why keep `CharkleFluentTheme.kt` pure-Kotlin color math helpers**: `CharkleFluentThemeTest.kt` and `CharkleCoreHardeningTest.kt` directly validate `deriveFluentAccentPalette`, `deriveWorkspaceTintPalette`, `computeAmbientTintAlpha`, `validateGoogleClientId`, `resolveGoogleSharedFolderId`, `formatDriveQuotaBytes`, and `resolveSyncSummary`. Keeping these pure functions intact (with clean M3 aliases where appropriate) guarantees zero regression in WCAG contrast, OAuth validation, and unit tests.
- **Rollback Safety**: Because `CharkleAppStore`, `CharkleRepository`, and `charkle-android-ffi` data contracts are untouched, any individual screen can be adjusted independently without risking local database or sync state corruption.
