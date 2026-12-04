# PRD: Windows Parity — Calm Inbox Counts, Click-to-Copy Tags, Collapsed Folder Hover Peek & Ctrl+Tab

> **Package**: `windows` (`windows/ui/`) | **Priority**: `P1` | **Base Branch**: `dev` (post-`f20f238`)  
> **Cross-Platform Design Authority**: [`DESIGN.md`](../../../DESIGN.md) | [`.trellis/spec/cross-platform/index.md`](../../spec/cross-platform/index.md)  
> **Windows Design & Guardrail Authority**: [`.trellis/spec/windows/fluent2-design-system.md`](../../spec/windows/fluent2-design-system.md) | [`.trellis/spec/windows/index.md`](../../spec/windows/index.md) | [`windows/AGENTS.md`](../../../windows/AGENTS.md)  
> **Apple Reference Commits (`main`)**: `d2df118` (PR #12), `5312599` (PR #12), `f09ee2c` (PR #13)

---

## 1. Executive Summary & Post-`f20f238` Reconciliation

> **Already Landed on Both Windows (`f20f238`) & macOS**: Right Inspector category visibility/collapse customization and default-collapsed details (`inspectorCategories.ts` → `specsAndParams` containing `mediaSpecs`, `photoExif`, `aiGeneration` with `defaultExpanded: false`), resizable Inspector asset preview (`ResizableAssetPreview.tsx` / macOS `inspectorPreviewHeight`), drag-reorderable Sidebar sections (`sidebarSections.ts` / macOS `SidebarSectionID`), and dark-safe alpha-PNG sidecar previews (`MediaPipeline` + neutral checkerboard stage) are **already implemented on both platforms**. Do **NOT** re-implement or regress those.

Four focused ergonomics and calm-UI items from macOS & iOS/iPadOS (PR #12 / PR #13) remain for 1:1 Windows Fluent 2 parity (all frontend-only inside `windows/ui/`, zero new dependencies, zero `/.charkle/` wire changes):

1. **Calm / Low-Anxiety Inbox Counts** (`DESIGN.md` §7.7 item 4): remove bright solid accent bubbles and collapsed notification dots on Inbox; render counts as quiet neutral tabular numerals.
2. **Click-to-Copy Tag Text**: clicking any applied tag chip's label text in Inspector copies the clean tag string (without `#`) to the clipboard with calm inline/toast feedback while keeping the `×` remove hit target isolated.
3. **Collapsed Left Sidebar Immediate Folder-Names Hover Peek**: hovering over the folder rail section while the left sidebar is collapsed immediately opens a smooth (`160ms` enter / `110ms` exit) Acrylic flyout listing all currently visible/expanded folder names with counts, colors, active state, and one-click navigation.
4. **`Ctrl+Tab` Recent-Two-Folders Quick Bounce**: pressing `Ctrl+Tab` toggles cleanly back and forth between the two most recently opened folders.

### Guardrails
- **Scope**: Edit strictly inside `windows/ui/src/` (do NOT edit `Sources/`, `ios/`, `android/`, `web/`, or `windows/Cargo.toml`).
- **Preserve `f20f238` Work**: Keep `inspectorCategories.ts`, `sidebarSections.ts`, Mica Alt tinting, and `ResizableAssetPreview.tsx` intact; if any folding/hover helper also exists in an uncommitted local Windows working tree, reconcile and keep it wherever it satisfies the acceptance criteria below.
- **Zero New Dependencies**: Use existing Zustand stores, `@base-ui/react ^1.9.0`, `@fluentui/react-icons`, Tailwind CSS v4, and `navigator.clipboard.writeText` (with fallback).
- **Reduced Motion & Idle CPU**: Honor `isSystemMotionReduced()` (CSS `prefers-reduced-motion` + Windows `SPI_GETCLIENTAREAANIMATION`), zero idle timers, zero `transition: all`.

---

## 2. Verified Post-`f20f238` Anchor Points & Detailed Specifications

### 2.1 Calm / Low-Anxiety Inbox Counts (`SidebarView.tsx`)

- **macOS / iOS Reference**: `Sources/CharkleApp/Views/SidebarView.swift`, `ios/CharkleMobile/Views/LiquidGlassMorphingTabBar.swift`, `ios/CharkleMobile/Views/SidebarNavigationView.swift`, `DESIGN.md` §7.7.
- **Verified Current Windows State (`windows/ui/src/features/sidebar/SidebarView.tsx`)**:
  - `L590-592`: Collapsed Inbox rail button renders `<span className="absolute top-1.5 right-1.5 w-[6px] h-[6px] rounded-full bg-[var(--accent)]" />` when `inboxCount > 0`.
  - `L1021-1022`: Expanded Inbox `<NavRow>` passes `badge={inboxCount}` and `highlightBadge={inboxCount > 0}`, rendering a loud solid accent pill via `L162-164` (`bg-[var(--accent)] text-[var(--accent-text)] font-semibold`).
- **Required Change**:
  - Remove the collapsed accent notification dot at `L590-592` (retain the calm hover `<Tooltip content={inboxCount > 0 ? \`收件箱 (\${inboxCount})\` : '收件箱'} />`).
  - Remove `highlightBadge={inboxCount > 0}` at `L1022` (and retire the solid accent pill branch in `NavRow` at `L162-164` if unused elsewhere), rendering `inboxCount` with the same calm neutral tabular numeral style (`text-[var(--text-tertiary)] charkle-tabular`) used by `全部素材` / `未打标签`.

---

### 2.2 Click-to-Copy Tag Text (`InspectorView.tsx`)

- **macOS / iOS Reference**: `Sources/CharkleApp/Views/InspectorView.swift` (`copyTagText`), `ios/CharkleMobile/Views/AssetDetailView.swift`.
- **Verified Current Windows State (`windows/ui/src/features/inspector/InspectorView.tsx`)**:
  - `L2121-2135`: Single-asset applied tag chips render `<span>#{tag}</span>` + remove `<button>`. Clicking the tag text does nothing.
  - `L4188-4200`: Multi-select batch tag chips likewise render plain `<span>#{tag}</span>` without click-to-copy.
- **Required Changes**:
  - Make the tag label part of each applied tag chip an accessible `<button type="button">` (`aria-label={`复制标签 ${tag}`}`), clicking it copies the raw tag name `tag` (without leading `#`) via `navigator.clipboard.writeText(tag)` (with safe fallback), shows brief calm copied feedback (subtle checkmark / toast `"已复制标签 #${tag}"`), and keeps the trailing `×` remove button strictly isolated (`e.stopPropagation()`).
  - Apply consistently to single-asset Inspector, Quick Look embedded Inspector, and multi-select batch tags.

---

### 2.3 Collapsed Left Sidebar Immediate Folder-Names Hover Peek (`SidebarView.tsx`)

- **macOS Reference**: `Sources/CharkleApp/Views/SidebarView.swift` (`collapsedFolderPeekVisible`, `CharkleMotion.popoverIn` `160ms` / `popoverOut` `110ms` cubic-bezier `(0.23, 1, 0.32, 1)`).
- **Verified Current Windows State (`windows/ui/src/features/sidebar/SidebarView.tsx:718-755`)**:
  - `case 'folders':` (`data-collapsed-section-id="folders"`) renders only `topFolders` icon buttons with individual `<Tooltip content={`${folder.name} (${folder.assetCount})`} side="right">` popups; users cannot see nested expanded subfolders or scan all folder names at once without expanding the entire sidebar.
- **Required Changes**:
  - Read the folder tree's current expanded-folder visibility state (respecting which parent folders are expanded in the sidebar).
  - While `sidebarCollapsed === true`: hovering the `data-collapsed-section-id="folders"` rail section immediately opens a single floating `.win-acrylic` flyout panel docked cleanly to the right edge of the collapsed rail (`left: railWidth + 4px`, `z-index` above gallery canvas), listing **every currently visible/expanded folder** (preserving parent/child indentation, folder color icon, full folder name, neutral tabular count, and active selection highlight).
  - **Pointer Bridge & Dismissal**: Include a continuous invisible pointer bridge between the collapsed folder rail and the flyout panel so moving from the rail icons into the list never collapses it; leaving both the rail and the flyout dismisses cleanly after a brief ~120ms bridge grace; clicking any folder immediately navigates to that folder and closes the flyout.
  - **Animation**: `160ms` enter (`opacity 0 -> 1`, `translateX(-4px -> 0)`, `scale(0.98 -> 1)` with `cubic-bezier(0.23, 1, 0.32, 1)`) and `110ms` exit; degrade to opacity-only or instant under `isSystemMotionReduced()`.
  - Suppress redundant per-folder `<Tooltip>` popups while the folder peek flyout is open so tooltips never collide on top of the flyout.

---

### 2.4 `Ctrl+Tab` Recent-Two-Folders Quick Bounce (`coordinatorStore.ts` + `App.tsx`)

- **macOS Reference**: `Sources/CharkleApp/State/AppCoordinatorStore.swift` (`recentFolderHistory`, `recordFolderVisit`, `switchToPreviousRecentFolder`), `Sources/CharkleApp/App/WindowKeyEventBridge.swift` (`Ctrl+Tab`).
- **Required Changes**:
  1. **`coordinatorStore.ts`**:
     - Track `recentFolderIds: string[]` (up to the 2 most recently visited distinct folder IDs: `[currentFolderId, previousFolderId]`).
     - Whenever `setDestination({ type: 'folder', id })` is called, update `recentFolderIds` so `id` moves to index 0 and the prior index 0 shifts to index 1 (deduplicated; visiting a non-folder destination such as `inbox` / `allItems` preserves the last 2 folders so `Ctrl+Tab` can jump straight back into the most recent folder, or when already in `recentFolderIds[0]`, bounces to `recentFolderIds[1]`).
     - Prune any folder IDs that no longer exist in `libraryStore.folders` before navigating.
     - Add action `toggleRecentTwoFolders(validFolderIds: Set<string>): boolean`:
       - If currently viewing `recentFolderIds[0]` and `recentFolderIds[1]` exists → navigate to `recentFolderIds[1]`.
       - Otherwise if `recentFolderIds[0]` exists → navigate to `recentFolderIds[0]`.
  2. **`App.tsx` global keydown handler**:
     - Intercept `e.ctrlKey && !e.altKey && !e.metaKey && !e.shiftKey && e.key === 'Tab'` (when no modal/dialog/Quick Look overlay is open and not composing IME or editing inside `<input>`/`<textarea>`/`contentEditable`).
     - Call `e.preventDefault()` and `toggleRecentTwoFolders(...)`.
     - Verify repeatedly pressing `Ctrl+Tab` alternates deterministically `A → B → A → B`.

---

## 3. Verification & Acceptance Checklist

1. **Vitest Unit & UI Regression Tests** (`windows/ui/src/__tests__/sidebar-inspector-calm-inbox-parity.test.tsx`):
   - **Calm Inbox**: When `inboxCount = 12`, collapsed rail renders zero accent notification dot and expanded Inbox row renders `12` without solid accent capsule classes.
   - **Click-to-Copy Tags**: Clicking `#配色` calls `navigator.clipboard.writeText('配色')` without removing the tag; clicking `×` removes the tag without triggering copy.
   - **Collapsed Folder Hover Peek**: Hovering a collapsed folder icon opens the flyout listing visible expanded folders (respecting hierarchy), clicking a row navigates to that folder, and per-icon tooltips stay suppressed while open.
   - **`Ctrl+Tab` Bounce**: Visiting Folder A → Folder B → pressing `Ctrl+Tab` switches to A → pressing `Ctrl+Tab` again switches back to B; deleted folders are safely skipped; suppressed while typing in search input or when a modal is open.
2. **Mandatory Build Gates**:
   - `cd windows/ui && npm run typecheck && npm test && npm run build`
   - Repository purity audit (zero external competitor/author names, zero personal paths, zero violet hexes).
