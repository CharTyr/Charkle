# Android M3 Native UX Redesign — Codebase Audit & Architecture Research

## 1. Current State Diagnosis (Windows 11 Fluent 2 Port)

Commit `247b993` migrated the Android client (`android/app/`) to a 1:1 port of the Windows 11 Fluent 2 desktop client:

- **Design System (`android/app/src/main/java/com/charkle/android/designsystem/`)**:
  - `CharkleFluentTheme.kt:55-102` enforces sharp desktop geometry (`4dp` buttons/chips/inputs, `8dp` cards/overlays, `10dp` dialogs) and WinUI linear-feeling deceleration tweens (`83ms` / `167ms` / `250ms`).
  - `FluentComponents.kt` builds WinUI 3 controls (`FluentButton` with `1dp` directional bevel borders, `FluentToggleSwitch` `40x20dp`, `FluentNavItemRow` with `3dp x 16dp` vertical left bar, `FluentDialogShell` ContentDialog with bottom rail, `FluentWorkspaceStatusBar`).
- **Desktop-Biased Navigation & Ergonomics (`ui/shell/AdaptiveRootShell.kt:344-600`)**:
  - **Phone (`< 600dp`)**: Forces a permanent desktop-style top workspace bar (`FluentMobileTopBar` with left hamburger icon, inline `36dp` text box, Quick Jump bolt, `+`, and Settings gear), wraps content inside a bordered `10dp` inset frame, and hides all folder/smart-folder/tag/Pinterest navigation inside a left `ModalNavigationDrawer` (`292dp`) — directly conflicting with Android 10-16 edge-swipe Back navigation and placing high-frequency scope switching in the hardest-to-reach top-left corner.
  - **Tablet / Foldable (`>= 600dp`)**: Replicates a desktop window frame (`FluentDesktopTopBar` + bordered `topStart = 8dp` inner frame + full-width `36dp` bottom `FluentWorkspaceStatusBar`).
  - **Settings (`ui/settings/SettingsSheet.kt:92-180`) & Multi-Backend Sync (`MultiBackendSyncSheet.kt`)**: Presented inside constrained modal bottom sheets / dialogs rather than standard Android full-screen hierarchical settings destinations (or adaptive 2-pane settings on tablets).
  - **Search (`ui/search/SearchAndFilterSheet.kt`)**: Split awkwardly between an inline top text box, a desktop `Ctrl+J` popup modal (`QuickJumpDialog`), and a separate filter sheet, rather than a unified native Android M3 `SearchBar` / full-screen search view + contextual filter sheet.
  - **Inbox (`ui/inbox/InboxTriageScreen.kt:105-180`)**: Focus triage relies solely on small bottom buttons without native Android horizontal card swipe gestures (swipe-right to archive, swipe-left to skip).

## 2. Available Compose Material 3 Capabilities in Repository

Inspecting `android/gradle/libs.versions.toml:7-42` and `android/app/build.gradle.kts:62-97`:

- `androidx.compose:compose-bom:2026.11.01`
- `androidx.compose.material3:material3:1.5.0` — includes official `MaterialExpressiveTheme`, `MotionScheme.expressive()`, `MaterialShapes` (`androidx.graphics.shapes.Morph`), `LinearWavyProgressIndicator`, `LoadingIndicator`, `SearchBar`, `ModalBottomSheet`, `TopAppBar` / `LargeTopAppBar` / `CenterAlignedTopAppBar`, `NavigationBar`, `NavigationRail`, `PermanentDrawerSheet`, `SegmentedButton` (`SingleChoiceSegmentedButtonRow` / `MultiChoiceSegmentedButtonRow`), `FilterChip`, `InputChip`, `Switch`, `Slider`, `SecondaryTabRow`, `SnackbarHost`.
- `androidx.compose.material3:material3-adaptive-navigation-suite:1.5.0` — adaptive navigation primitives across Compact, Medium, and Expanded window widths.
- Pure-Kotlin WCAG & color utilities in `CharkleFluentTheme.kt:233-650` (`parseHexColor`, `deriveFluentAccentPalette`, `deriveWorkspaceTintPalette`, `computeAmbientTintAlpha`, `CharklePaletteTokens`) have zero external library overhead and already pass `CharkleFluentThemeTest.kt`! Keeping and re-exposing this pure-Kotlin color math under the new M3 theme preserves deterministic WCAG >= 4.5:1 calibration, zero-violet guardrails, and lightweight APK size without needing external third-party color libraries.

## 3. Complete Feature & State Contract Inventory (`CharkleAppStore.kt`)

Every capability below MUST remain 100% functional and wired to `CharkleAppStore`:

1. **Primary Destinations & Scopes**:
   - `PrimaryTab`: currently `Library`, `Inbox`, `Moodboards` -> expanding or pairing with a dedicated thumb-zone **Browse / Organize (`目录`)** destination on Phone eliminates the left hamburger drawer conflict while keeping 1-tap access to all scopes!
   - `LibraryScope`: `AllItems`, `Inbox`, `Recent`, `Untagged`, `Trash`, `Folder(id)`, `SmartFolder(id)`, `Tag(tag)`.
   - Recent 2-Folder Quick Bounce (`recentFolderIds`, `toggleRecentTwoFolders()`).
2. **Gallery & Multi-Select (`MasonryGalleryScreen.kt`)**:
   - `GalleryLayoutMode.VerticalMasonry` & `GalleryLayoutMode.CompactList` dual view.
   - Anchor-preserving pinch-to-zoom & manual column count (`1..5` phone / `2..7` tablet).
   - Pull-to-refresh (`PullToRefreshBox` -> `store.syncNow()` / `store.reloadLibrary()`).
   - Subfolder shortcut chips when viewing a parent folder, plus inline child-folder creation.
   - Trash banner (`恢复全部` / `清空回收站` with permanent delete confirmation).
   - Multi-select mode (long-press + drag-select, select all / clear, batch move to folder, batch add tags, batch trash / restore / permanent delete).
   - Highlighted asset pulse & return-to-moodboard banner (`highlightedAssetId`).
3. **Directory, Folders, Smart Folders & Tags (`DirectoryDrawerSheet.kt`)**:
   - Quick filter over folders/tags/boards.
   - Folder CRUD: create root/child folder, rename folder, 8-swatch color picker (`updateFolderColor`), delete folder (keep assets vs move contents to trash).
   - Smart folders list, popular tags with counts, moodboards quick list, Pinterest Spatial Explore entry.
4. **Search, Quick Jump & Visual Filters (`SearchAndFilterSheet.kt`)**:
   - Full-text / CJK / Pinyin / OCR query (`setSearchQuery`).
   - `0ms` Quick Jump (`runQuickJump` across scopes, folders, smart folders, boards, tags, assets).
   - Local Semantic Search (`runLocalSemanticSearch`).
   - 10 Studio Color Swatches + `#RRGGBB` hex input with live validation + CIELAB tolerance slider (`setColorFilter`, `setColorTolerance`).
   - Media kinds (`image`, `video`, `audio`, `pdf`, `webSnap`, `designFile`, `document`), aspect shapes (`landscape`, `portrait`, `square`, `panoramic`), minimum rating (`1..5`), offline-pinned toggle, sort order (`newest`, `oldest`, `nameAsc`, `ratingDesc`, `fileSizeDesc`), `clearAllFilters()`.
5. **Inbox Triage (`InboxTriageScreen.kt`)**:
   - Focus Triage card mode (smart folder suggestion `loadFolderSuggestion`, 1-tap archive to suggested or recent folder, folder picker sheet, star rating, skip, trash, open full detail, 1-tap Color-Proofing) + horizontal swipe gestures!
   - Grid Overview mode with quick-archive folder strip + multi-select.
6. **Single-Asset Preview & Inspector (`AssetDetailScreen.kt` + `RichMediaViewers.kt`)**:
   - HorizontalPager full-screen media viewer (pinch/double-tap zoom, pan, 90-deg rotate, horizontal flip, alpha checkerboard, Media3 ExoPlayer video/audio, multi-page `PdfRenderer`, text/code/markdown, social post & GitHub metadata viewers).
   - Color-Proofing toggle (`defaultColorProofing` + per-session override).
   - Filmstrip scrubber, star rating (`0..5`), offline pin (`toggleOfflinePin`), move to folder, system share (`FileProvider`), trash / restore / permanent delete.
   - `AssetInspectorPanel`: `信息` tab (editable title, editable notes, source URL open in Custom Tabs / copy, clickable color swatches with HEX copy + filter-by-color, interactive tags with tap-to-copy + `x` remove + inline tag autocomplete, collapsible EXIF / AI Prompt / dimensions / file size / dates) & `相似素材` tab (`loadSimilarAssets`).
7. **Capture & System Share (`CaptureSheet.kt`, `ShareReceiveActivity.kt`, `QuickCaptureTileService.kt`)**:
   - Target folder selector (`收件箱` or any folder).
   - Photo Picker (`PickMultipleVisualMedia`), Camera (`TakePicture`), SAF File Picker (`OpenMultipleDocuments`), Clipboard URL/text smart capture, manual Web/Social URL ingest (`ingestWebUrl`, `ingestContentUris`).
   - `ShareReceiveActivity` translucent M3 bottom sheet for `ACTION_SEND` / `ACTION_SEND_MULTIPLE`.
8. **Moodboards & Pinterest (`MoodboardsScreen.kt`, `MoodboardStudioScreen.kt`, `PinterestExploreScreen.kt`)**:
   - Moodboards list (create, rename, offline pin, delete, cover collage + palette strip).
   - Moodboard Studio (Freeform 2D canvas + Auto Editorial solver `balanced/editorial/compact`, asset picker, 5 sticky-note themes, 6 group-frame tones, palette strip node, node connectors, stylus/touch ink strokes, undo stack, lock/z-order/rotate/flip, `在素材库中定位`, PNG & `.charkleboard` export + Android Share).
   - Pinterest 2D Infinite Spatial Canvas (search, board browse, WebView login, quick-select tray, Pin detail + similar Pins, batch import to folder).
9. **Settings, Hardened OAuth & Multi-Backend Sync (`SettingsSheet.kt`, `MultiBackendSyncSheet.kt`)**:
   - Appearance (`System / Light / Dark`, `followSystemAccentOnControls`, `useWallpaperWorkspaceTint`, `defaultColorProofing`).
   - Multi-backend sync (`Google Drive` with `client_secret.json` import / Client ID + Secret, Custom Tabs Loopback + PKCE flow with `GoogleOAuthKeepAliveService` & manual callback fallback, shared folder URL/ID, account quota card, sign-out; `WebDAV` profiles with Keystore password & live connection test; `Local/SAF` directory profiles; background sync interval; sync thumbnails & embeddings toggles).
   - Storage & Cache (`1 / 2 / 4 / 8 GB` budget, breakdown of thumbnails / originals / pinned offline, 1-tap evict non-pinned originals).
   - Glance AppWidget (`InspirationGlanceWidget.kt`) refresh & deep-link (`MainActivity.EXTRA_OPEN_ASSET_ID`).
