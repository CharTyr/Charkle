# PRD: Windows Parity — Unified Hover, Tooltip & Preview Interaction Standard

> **Package**: `windows` (`windows/ui`, `windows/crates/charkle-platform-win`) · **Priority**: `P1` · **Base Branch**: `dev`  
> **Cross-Platform Design Authority**: [`DESIGN.md`](../../../DESIGN.md) · [`.trellis/spec/cross-platform/index.md`](../../spec/cross-platform/index.md)  
> **Windows Design & Guardrail Authority**: [`.trellis/spec/windows/fluent2-design-system.md`](../../spec/windows/fluent2-design-system.md) · [`.trellis/spec/windows/index.md`](../../spec/windows/index.md) · [`windows/AGENTS.md`](../../../windows/AGENTS.md)  
> **Apple Reference Implementation (`dev`)**: `Sources/CharkleCanvas/CharkleTooltip.swift`, `Sources/CharkleCanvas/HoverIntentClock.swift`, `Sources/CharkleApp/DesignSystem/CharkleControls.swift`, `Sources/CharkleCanvas/HoverMediaPreview.swift`, `Sources/CharkleApp/Notch/NotchShelfController.swift`

---

## 1. Cross-Platform Parity Goal & Locked Decisions (1:1 macOS `dev`)

> **Post-`f42f258`/`f20f238` Structural Note**: Windows chrome evolved after this PRD was drafted: `TopFilterCapsule.tsx` moved the 4-mode layout switcher & card-density slider into a `视图 ▾` popover; `InspectorView.tsx` reorganized into `inspectorCategories.ts` groups + `ResizableAssetPreview.tsx` with a single-row quick-action bar; `SidebarView.tsx` reorganized into `sidebarSections.ts`; and `WorkspaceSearch.tsx` + `WorkspaceStatusBar.tsx` + `WindowCaptionControls.tsx` were added. Re-scan native `title=` sites against current `windows/ui/src/` (including the newly added chrome/preview components) while implementing the locked `500ms` empty-cursor drop-shelf dwell and 3-tier hover timings below.

Establish one deterministic, calm, low-noise **Unified Hover & Tooltip Interaction Standard** on **Charkle for Windows (Tauri v2 + Rust + WebView2 + React 19 + Fluent 2 + `@base-ui/react ^1.9.0`)** matching macOS `dev` millisecond-for-millisecond across all three hover tiers (**Label**, **Card**, **Preview**), while eliminating raw HTML browser `title="..."` tooltips, double-tooltip collisions, squeezed Inspector action buttons, and nested gray tracks inside floating Acrylic capsules.

### Strict Workspace & Dependency Guardrails
1. **Windows-Only Edit Scope**: Keep all code edits strictly inside `windows/ui/` and `windows/crates/charkle-platform-win/`. Do **NOT** modify `Sources/`, `Tests/`, `ios/`, `android/`, `web/`, or `windows/Cargo.toml` workspace members.
2. **ZERO New Dependencies**: Build exclusively on already-installed `@base-ui/react ^1.9.0` (`Tooltip`, `Menu`, `PreviewCard`), `@fluentui/react-icons`, Tailwind CSS v4, and pure TypeScript/Rust helpers.
3. **Single Timer Authority**: Keep `<BaseTooltip.Provider>` as the sole tooltip scheduler — **never** stack hand-rolled `setTimeout` timers beside Base UI's provider.
4. **Idle CPU & Reduced-Motion Compliance**: Zero idle `requestAnimationFrame` or background timers (`< 1%` idle CPU); honor both CSS `(prefers-reduced-motion: reduce)` and Windows `SPI_GETCLIENTAREAANIMATION` (`:root[data-animations="disabled"]`, via `isSystemMotionReduced()` in `windows/ui/src/design-system/security.ts:251`).

### 1.1 Locked Three-Tier Interaction Matrix

| Tier | Windows Surface / Primitive | Open Dwell | Close / Grace | Warm / Sibling Switch | Pointer Velocity Gate | Motion (Standard → Reduced) | Dismissal & A11y / Touch |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **1. Label (Tooltip)** | `Tooltip.tsx` (`@base-ui/react/tooltip`) + `tokens.css` (`.win-tooltip-popup`) | **`500ms`** (`Provider delay={500}`) | **`0ms`** (`closeDelay={0}` + `disableHoverablePopup`) | **`400ms`** warm window (`timeout={400}`); in-group neighbour **`0ms`** in-place move & text swap (`[data-instant]`, **zero** fade out/in) | N/A (500ms dwell filters sweeps) | **`140ms`** fade-in / **`60ms`** fade-out, pure opacity (zero scale jump, zero layout shift; fade-only under reduced motion) | **Press hides immediately & suppresses until pointer leaves**; keyboard `Tab` focus opens immediately + `aria-describedby`; `Esc` closes immediately; touch (`@media (hover: none)`) uses visible text or long-press, never sticky hover |
| **2. Card (Hover Card / Cascading Submenu)** | `Menu.tsx` (`BaseMenu.SubmenuTrigger`) + `HoverCard.tsx` (`@base-ui/react/preview-card`) | **`700ms`** (Hover Card) / **`60ms`** slow-rest (cascading submenu with safe polygon) | **`300ms`** close grace (`closeDelay={300}`) | **`60ms`** slow-rest in-place swap when warm (`<= 0.1px/ms`) | **`90ms`** rolling window; **`> 0.1px/ms`** fast sweep ignored | **`200ms`** fade + `4px` drop in / **`120ms`** fade out (fade-only under reduced motion) | Invisible pointer bridge as wide as card across `sideOffset`; **`Esc` / outside click** instant close |
| **3A. Preview — Drop Shelf (Decision 1A)** | `windows/crates/charkle-platform-win/src/shelf_win.rs` (`ShelfDropGeometry` + edge monitor) | **Drag-to-edge: instant (`0ms`, unchanged)**; **Empty-cursor hover: `500ms`** (was `180ms` at `L1594`) | Unpinned leave grace: **`400ms`** (was `320ms` at `L1689`); keeps **`24 DIP`** outward bridge (`L1656`) + **`8 DIP`** bezel grace (`L1657`) | Cooldown `500ms` after open; active drag-approach `0.45s` grace unchanged | **`90ms`** rolling DIP window; **`<= 0.1 DIP/ms`** (`100 DIP/s`) required to start/hold dwell | Existing `.charkle-shelf-shell` morph (`tokens.css:1158-1181`) | Respects `hoverTriggerEnabled`, fullscreen/Task View yield, pinned/busy/hold states, and `Esc` collapse |
| **3B. Preview — Gallery Video/GIF Card (Decision 2A)** | `windows/ui/src/features/gallery/AssetCard.tsx` + `windows/ui/src/design-system/hoverIntent.ts` | Initial dwell: **`500ms`** (was `140ms` at `L975`) | Normal hover leave: **`140ms`** opacity fade-out before unloading `<video>`/`<img>`; click/drag/scroll/Quick Look: **`0ms`** immediate cancel | Already previewing (within `300ms` warm window): sibling video/GIF swaps after **`60ms`** slow-rest (single active clock & decoder) | **`90ms`** rolling window; **`<= 0.1px/ms`** (`100px/s`) required | **`250ms`** fade-in / **`140ms`** fade-out; **skip live hover playback completely** under `isSystemMotionReduced()` | Cached-only (`cachedOnly: true`, `muted`, `playsInline`), zero black-frame flash, zero concurrent decoders |

### 1.2 macOS ↔ Windows Architectural Counterparts

| Concern | macOS `dev` Authority | Windows Target Implementation |
| :--- | :--- | :--- |
| Tooltip Engine & Group Timing | `Sources/CharkleCanvas/CharkleTooltip.swift` | `windows/ui/src/design-system/Tooltip.tsx` + `windows/ui/src/design-system/tokens.css` |
| Pointer Velocity & Single Preview Clock | `Sources/CharkleCanvas/HoverIntentClock.swift` (`PointerVelocityTracker`) + `HoverMediaPreviewLayerController` | `windows/ui/src/design-system/hoverIntent.ts` |
| Gallery Video/GIF Hover Preview | `Sources/CharkleCanvas/HoverMediaPreview.swift` + `VirtualizedMasonryView.swift` | `windows/ui/src/features/gallery/AssetCard.tsx` |
| Screen-Edge Drop Shelf Hover & Leave Grace | `Sources/CharkleApp/Notch/NotchShelfController.swift` | `windows/crates/charkle-platform-win/src/shelf_win.rs` |
| Segmented View Switcher & Trackless Option | `Sources/CharkleApp/DesignSystem/CharkleControls.swift` (`showsTrack: false`) | `windows/ui/src/design-system/SegmentedControl.tsx` + `windows/ui/src/features/gallery/TopFilterCapsule.tsx` |
| Inspector Quick Actions Craft | `Sources/CharkleApp/Views/InspectorView.swift` (4-icon action bar) | `windows/ui/src/features/inspector/InspectorView.tsx` (`L1224-1337`) |

### 1.3 UI Craft Parity (Matching macOS Visual Audit Fixes)

1. **Inspector Quick-Action Row (`windows/ui/src/features/inspector/InspectorView.tsx:1247-1337`)**:
   - **Verified Current Defect**: Inside the `300px` Inspector (`252px` inner card width), `section === 'quickActions'` currently squeezes three text+icon buttons `[定位文件] [拷贝] [剪切]` onto one narrow row (`L1247-1298`), places the OLE drag handle below (`L1301-1321`), and dedicates an entire loud full-width red bar (`bg-[var(--danger-soft)] text-[var(--danger)]`) to `移至回收站` (`L1323-1336`). Moreover, `InspectorView.tsx` has **0** `<Tooltip>` usages and **16** bare HTML `title=` attributes.
   - **Required Parity Fix**: Consolidate Row 2 (`定位文件` / `拷贝` / `剪切`) and Row 4 (`移至回收站`) into **one equal-width 4-button icon-only action strip** (`grid grid-cols-4 gap-1.5`), each `h-[28px]` centered `16px` Fluent icon (`FolderOpen16Regular`, `Copy16Regular`, `Cut16Regular`, `Delete16Regular`), keeping the Trash icon **calm monochrome (`text-[var(--text-secondary)]`) at rest** and tinting destructive `--danger` + `--danger-soft` **only on hover**. Give every button a full `aria-label` and wrap all four in `<Tooltip side="top">` (`在资源管理器中显示`, `拷贝` + `shortcut="Ctrl+C"`, `剪切` + `shortcut="Ctrl+X"`, `移至回收站` + `shortcut="Delete"`). Keep the full-width OLE drag-out handle (`按住拖出到其他应用`) cleanly beneath it.
2. **Floating Capsule Nested Gray Tray & Double-Tooltip Bug (`SegmentedControl.tsx:49-100`, `TopFilterCapsule.tsx:230-260, 403-470`)**:
   - **Verified Current Defects**:
     - `SegmentedControl.tsx:70` unconditionally emits native `<button title={opt.title ?? opt.label}>`, causing **all 4 icon-only view switcher buttons** in `TopFilterCapsule.tsx:403-426` (plus all 20 `<SegmentedControl>` instances across the app!) to display ugly native WebView2 OS tooltips.
     - `TopFilterCapsule.tsx:431` sets raw HTML `title="支持按住 Ctrl + 滚轮缩放"` on the density container `<div>` that **wraps two `<Tooltip>` buttons** (`L434` & `L457`), creating a live **double-tooltip collision** where both the Base UI tooltip and the native browser tooltip render together.
     - `SegmentedControl.tsx:55` hardcodes `bg-[var(--bg-subtle)] border border-[var(--win-stroke-control)]` with `p-[2px]`, which produces a nested opaque gray tray whenever placed inside a floating `.win-acrylic` / `.win-acrylic-bar` / `.win-acrylic-dark` capsule.
   - **Required Parity Fix**:
     - Add `showsTrack?: boolean` (default `true`) to `SegmentedControlProps`; when `false`, render `bg-transparent border-transparent p-0` so floating Acrylic toolbars never nest a gray tray inside a translucent capsule.
     - Replace `SegmentedOption.title` with `tooltip?: string; shortcut?: string` (and `ariaLabel?: string`), wrapping the `<button>` in `<Tooltip content={opt.tooltip} shortcut={opt.shortcut}>` **only when `opt.tooltip` is provided**, and removing raw HTML `title=` completely.
     - Update `TopFilterCapsule.tsx:230-260` to pass crisp `tooltip` + `shortcut` (`Ctrl+1`..`Ctrl+4`, plus `Ctrl+5` when `compactList` lands) to `SegmentedControl`, and remove `title="支持按住 Ctrl + 滚轮缩放"` from the wrapper `<div>` at `L431` (moving the zoom hint solely onto the slider's `<Tooltip>` or existing `−`/`+` `<Tooltip shortcut="Ctrl+滚轮">`).
3. **Zero Raw HTML `title="..."` Across Interactive UI**:
   - Migrate all **161** real native-tooltip `title=` sites across **29** files (Section 2.6) onto `<Tooltip>` (or remove redundant echo tooltips on self-explanatory labeled buttons), keeping only the single semantic accessibility `<iframe title={coverAlt}>` at `QuickLookStreamingVideoView.tsx:347`.

---

## 2. Library-First Implementation Plan (`@base-ui/react ^1.9.0`, ZERO New Dependencies)

### 2.1 Label Tier — `Tooltip.tsx`, `tokens.css` & Primitive Ref Hygiene

#### A. `windows/ui/src/design-system/Tooltip.tsx` (`L1-92`)
- **Keep Existing Provider Defaults** (`L14-23`): `<BaseTooltip.Provider delay={500} closeDelay={0} timeout={400}>` already wraps both `windows/ui/src/main.tsx:14` and `windows/ui/src/shelf-main.tsx:10`. Do **not** change these numbers or add custom `setTimeout` timers alongside Base UI.
- **Add `disableHoverablePopup` on `<BaseTooltip.Root>` (`L59`)**:
  - `BaseTooltip.Positioner` already has `pointer-events-none` (`L68`), so setting `<BaseTooltip.Root disableHoverablePopup>` guarantees the popup closes immediately at `0ms` the instant the pointer leaves the trigger rather than lingering for hoverable-popup checks.
- **Press-Suppress-Until-Leave Invariant (Zero Timers)**:
  - Verify Base UI's `trigger-press` dismissal hides the tooltip immediately on `pointerdown` / `click`.
  - To guarantee toggle buttons (e.g., Pin, Flip, Filter, Star) never re-open a tooltip while the pointer remains stationary or jitters slightly inside the trigger after pressing, track a lightweight `suppressedUntilLeaveRef = useRef(false)` via controlled/monitored `onOpenChange` + merged trigger `onPointerDown` (sets `true`, closes immediately) and `onPointerLeave` / `onBlur` (resets `false`). Zero timers, zero React state churn while idle.
- **Keyboard & Touch Contracts**:
  - Keep `BaseTooltip.Trigger` rendering via `render={children}` so Base UI automatically wires `aria-describedby` to `BaseTooltip.Popup` and opens immediately on keyboard focus (`focus-visible`), dismissing instantaneously on `Escape`.
  - Guard hover opening against coarse touch inputs (`pointerType === 'touch'`) so Surface / Windows 2-in-1 taps never leave a stuck tooltip; touch users see either visible button text or long-press / keyboard focus labels.

#### B. `windows/ui/src/design-system/tokens.css` (`L404`, `L640-703`, `L881-898`, `L1219-1221`, `L1309-1311`, `L1373`)
1. **Update `.win-tooltip-popup` (`L881-898`)** — exact `140ms` fade-in / `60ms` fade-out, pure opacity (zero scale jump, zero layout shift), and **`0ms` instant neighbour switch** via Base UI's automatic `[data-instant]` attribute:
   ```css
   .win-tooltip-popup {
     opacity: 1;
     transition: opacity 140ms var(--win-ease-out);
   }

   .win-tooltip-popup[data-starting-style],
   .win-tooltip-popup[data-ending-style] {
     opacity: 0;
   }

   .win-tooltip-popup[data-ending-style] {
     transition-duration: 60ms;
   }

   /* Base UI stamps data-instant when switching between sibling triggers inside
      Provider's 400ms warm window or on keyboard focus -> 0ms move & text swap, zero flicker. */
   .win-tooltip-popup[data-instant] {
     transition-duration: 0ms;
   }
   ```
   - Update `@media (prefers-reduced-motion: reduce)` (`L1219-1221`) and `:root[data-animations="disabled"]` (`L1309-1311`) so `.win-tooltip-popup` remains pure opacity fade (`140ms` in / `60ms` out, `0ms` on `[data-instant]`, `transform: none`).
2. **Wrap ALL 8 Unwrapped `:hover` Rules in `tokens.css` Inside `@media (hover: hover)`**:
   - Already gated (`L806`, `L1023`): `.win-slider-*:hover` and `.group:hover .charkle-media-zoom`.
   - Tailwind CSS v4 (`@tailwindcss/vite ^4.0.9`) already wraps `hover:*` utility classes in `@media (hover: hover)` automatically.
   - **Wrap the remaining 8 hand-written `:hover` rules in `tokens.css`**:
     - `L404-406`: `.win-input-elevation:hover:not(:focus-within):not(:focus)`
     - `L640-642`: `.win-switch:hover:not([data-disabled]):not([data-checked])`
     - `L649-652`: `.win-switch[data-checked]:hover:not([data-disabled])`
     - `L678-681`: `.win-switch:hover:not([data-disabled]) .win-switch-thumb`
     - `L683-686`: `.win-switch[data-size="sm"]:hover:not([data-disabled]) .win-switch-thumb`
     - `L697-699`: `.win-switch[data-checked]:hover:not([data-disabled]) .win-switch-thumb`
     - `L701-703`: `.win-switch[data-size="sm"][data-checked]:hover:not([data-disabled]) .win-switch-thumb`
     - `L1373-1377`: `.charkle-scroll::-webkit-scrollbar-thumb:hover`
   - Keep reduced-motion reset selectors (`L1211`, `L1240-1241`, `L1301`, `L1332-1333`) intact so hover transforms stay neutralized when motion is reduced.

#### C. Design-System Primitive Hygiene
- **`windows/ui/src/design-system/Slider.tsx` (`L17`, `L37`, `L87`)**: Convert `CharkleSlider` to `React.forwardRef<HTMLDivElement, CharkleSliderProps>` (so `<Tooltip><CharkleSlider .../></Tooltip>` merges `ref` and `aria-describedby` cleanly) and remove raw `title` passthrough to `<BaseSlider.Root title={title}>`.
- **`windows/ui/src/features/settings/SettingsChrome.tsx` (`L306-342`)**: Forward `ref` on `SettingsButton` (wrapping `<Button>`) and remove raw `title={title}` forwarding at `L336`; callers needing hints wrap `<SettingsButton>` in `<Tooltip>`.

---

### 2.2 Pointer-Velocity & Single-Clock Preview Engine — `windows/ui/src/design-system/hoverIntent.ts`

Create a pure, zero-dependency module `windows/ui/src/design-system/hoverIntent.ts` (exported from `windows/ui/src/design-system/index.ts`) shared by **Decision 2A (`AssetCard.tsx`)** and **Tier 2 (`HoverCard.tsx`)**:

```ts
export const HOVER_TIMINGS = {
  // Tier 1: Label (enforced via BaseTooltip.Provider + tokens.css)
  tooltipOpenMs: 500,
  tooltipCloseMs: 0,
  tooltipWarmWindowMs: 400,
  tooltipEnterFadeMs: 140,
  tooltipExitFadeMs: 60,

  // Tier 2: Card (Hover Card / Submenu)
  hoverCardOpenMs: 700,
  hoverCardCloseGraceMs: 300,
  hoverCardEnterMs: 200,
  hoverCardExitMs: 120,
  submenuSlowRestMs: 60,

  // Tier 3B: Gallery Video/GIF Hover Preview (Decision 2A)
  previewOpenMs: 500,
  previewWarmWindowMs: 300,
  previewSiblingSlowRestMs: 60,
  previewFadeInMs: 250,
  previewFadeOutMs: 140,

  // Shared Pointer Velocity Gate
  velocityWindowMs: 90,
  maxRestSpeedPxPerMs: 0.1, // <= 0.1 px/ms (100 px/s)
} as const;
```

**Core Primitives in `hoverIntent.ts`**:
1. **`PointerVelocityTracker`**:
   - Ring/pruned array of `{ x: number; y: number; t: number }` samples within the trailing **`90ms`** (`velocityWindowMs`).
   - `record(x: number, y: number, now = clock())`: appends sample and prunes entries older than `now - 90`.
   - `speedPxPerMs(now = clock()): number`:
     - If no samples or `now - latest.t > velocityWindowMs`, returns `0` (stationary).
     - Computes `Math.hypot(latest.x - earliest.x, latest.y - earliest.y) / Math.max(1, latest.t - earliest.t)` across the `90ms` window (or returns `0` when only 1 sample exists).
   - `isSlowRest(now = clock()): boolean`: returns `speedPxPerMs(now) <= HOVER_TIMINGS.maxRestSpeedPxPerMs` (`<= 0.1 px/ms`).
   - `reset()`: clears samples on drag, scroll, blur, or pointer leave.
2. **`HoverPreviewCoordinator` (Single-Clock Shared Gallery Preview Manager)**:
   - Maintains **one** module-level singleton (`galleryHoverPreviewCoordinator`) — plus a `createHoverPreviewCoordinator(clock)` factory for deterministic Vitest testing!
   - State:
     - `activeId: string | null` (the **only** card currently allowed to mount/play a `<video>` or animated GIF)
     - `pendingId: string | null` + `pendingTimer: number | null`
     - `lastActiveEndedAt: number` (tracks the `300ms` warm window so moving from Video A → adjacent Video B triggers **`60ms` slow-rest** instead of re-waiting `500ms`)
     - `tracker: PointerVelocityTracker`
   - Methods:
     - `enter(id, x, y, onActivate, onDeactivate)`:
       - If `isSystemMotionReduced()` is `true`, returns immediately (zero playback, zero timers).
       - Records `(x, y)` into `tracker`.
       - Computes required dwell: `isWarm ? 60ms : 500ms` (where `isWarm = activeId !== null || (now - lastActiveEndedAt <= 300)`).
       - Schedules a single timer (`pendingTimer`); when it fires, re-checks `tracker.isSlowRest()`. If still sweeping (`> 0.1px/ms`), does **not** activate — waits for subsequent slow `move()` to re-arm. When slow-rest passes, deactivates any previous `activeId` (enforcing strictly **1 active decoder** across the entire gallery) and calls `onActivate()`.
     - `move(id, x, y)`:
       - Records `(x, y)` into `tracker`.
       - If `id === pendingId` and `!tracker.isSlowRest()`, cancels and re-arms the pending timer (`60ms` if warm, `500ms` if cold) so fast sweeps across cards spawn **zero** video decoders!
     - `leave(id)`:
       - Clears `pendingTimer` if `pendingId === id`.
       - If `activeId === id`, clears `activeId`, stamps `lastActiveEndedAt = now()`, and triggers `onDeactivate('leave')` (allowing `140ms` smooth fade-out before unloading `<video>`).
     - `cancelAll(reason: 'press' | 'drag' | 'scroll' | 'quicklook' | 'contextmenu')`:
       - Immediately cancels `pendingTimer`, clears `activeId`, resets `lastActiveEndedAt = 0` (cold reset), resets `tracker`, and invokes `onDeactivate('instant')` (`0ms` teardown).

---

### 2.3 Card Tier — `Menu.tsx` Submenus & `HoverCard.tsx` (`@base-ui/react/preview-card`)

1. **`windows/ui/src/design-system/Menu.tsx` (`L345-395`, `MenuSub`)**:
   - Configure `<BaseMenu.SubmenuTrigger delay={60} closeDelay={300} ...>` so cascading submenus open after `60ms` slow-rest with Base UI's native safe-polygon pointer tracking and `300ms` close grace, keeping `sideOffset={2}` as an unbroken hover corridor.
   - Add an invisible bridge pseudo-element (or padding bridge) on `.win-submenu-popup` covering the `2px` gap across the full popup height so horizontal cursor movement never dips through the gap.
2. **Standard Hover Card Primitive — `windows/ui/src/design-system/HoverCard.tsx`** (built on `@base-ui/react/preview-card`, already bundled in `@base-ui/react ^1.9.0`):
   - Trigger timing: `<PreviewCard.Trigger delay={700} closeDelay={300} render={children} />` gated by `PointerVelocityTracker` (`90ms` window, `> 0.1px/ms` fast sweep cancels/re-arms; sibling warm swap at `60ms` slow-rest).
   - Invisible bridge: CSS `::before` on `.win-hovercard-popup` spanning `width: 100%` (as wide as the card) and height equal to `sideOffset` (e.g., `8px`) along the facing edge (`[data-side="bottom"]::before`, `[data-side="top"]::before`, etc.).
   - CSS in `tokens.css`:
     ```css
     .win-hovercard-popup {
       opacity: 1;
       transform: translateY(0);
       transition:
         opacity 200ms var(--win-ease-out),
         transform 200ms var(--win-ease-out);
     }
     .win-hovercard-popup[data-starting-style] {
       opacity: 0;
       transform: translateY(-4px);
     }
     .win-hovercard-popup[data-ending-style] {
       opacity: 0;
       transform: translateY(-2px);
       transition-duration: 120ms;
     }
     ```
     (Add `.win-hovercard-popup` to the `transform: none !important` fade-only lists in `@media (prefers-reduced-motion: reduce)` and `:root[data-animations="disabled"]`.)
   - Dismissal: `Escape` and outside pointer press close instantaneously (`0ms` grace override).

---

### 2.4 Preview Tier — Decision 1A: Windows Drop Shelf (`shelf_win.rs`)

**Target File**: `windows/crates/charkle-platform-win/src/shelf_win.rs` (plus Settings copy sync in `SettingsPanesCaptureSystem.tsx:183`).

#### Verified Current State (`shelf_win.rs`)
- `L1293`: Doc comment cites `~180ms` hover dwell.
- `L1343` & `L1458-1481`: `motion_samples: Vec<ShelfDragMotionSample>` is populated **ONLY** during `external_drag_active` and explicitly cleared (`motion_samples.clear()`) whenever `!any_drag_button_down` (`L1462`).
- `L1349-1352`: Monitor loop sleeps `16ms` when `external_drag_active || is_expanded || hover_since.is_some()`, else `45ms`.
- `L1526-1567`: 3-tier predictive upward drag approach (`Top`) and edge-strip drag trigger (`Left`/`Right`) — **STAYS INSTANT (`0ms`), DO NOT ALTER**.
- `L1569-1605`: Empty-cursor docked-edge hover dwell currently fires at **`Duration::from_millis(180)` (`L1594`)** with **NO** pointer velocity check.
- `L1653-1694`: Unpinned leave auto-collapse keeps `24.0 DIP` outward margin (`L1656`) + `8.0 DIP` docked bezel grace (`L1657`), then collapses at **`Duration::from_millis(320)` (`L1689`)**.

#### Required Rust Changes (`shelf_win.rs`)
1. **Add Pure Cross-Platform Constants & `ShelfHoverIntentTracker` (Outside `#[cfg(target_os = "windows")]` so `cargo test` verifies every edge case on all hosts)**:
   ```rust
   impl ShelfDropGeometry {
       pub const HOVER_TRIGGER_DWELL_MS: u64 = 500;
       pub const HOVER_VELOCITY_WINDOW_SECS: f64 = 0.090;
       pub const HOVER_MAX_REST_SPEED_DIP_PER_MS: f64 = 0.10; // 100.0 DIP/s
       pub const UNPINNED_LEAVE_GRACE_MS: u64 = 400;
       pub const UNPINNED_BRIDGE_MARGIN_DIP: f64 = 24.0;
       pub const UNPINNED_BEZEL_GRACE_DIP: f64 = 8.0;
   }
   ```
   - Implement a pure deterministic struct `pub struct ShelfHoverIntentTracker` holding `samples: Vec<ShelfDragMotionSample>` (pruned to trailing `0.090s`), `hover_started_secs: Option<f64>`, and `outside_started_secs: Option<f64>`:
     - `record_cursor_dip(&mut self, pt_dip: (f64, f64), now_secs: f64)` — appends DIP sample and trims entries older than `now_secs - Self::HOVER_VELOCITY_WINDOW_SECS` (cap 16).
     - `recent_speed_dip_per_ms(&self, now_secs: f64) -> f64` — computes Euclidean distance `(dx.hypot(dy)) / (dt_ms)` across the `90ms` window (`0.0` if stale `> 0.090s` or `< 2` samples).
     - `evaluate_hover_open(&mut self, in_hover_strip: bool, pt_dip: (f64, f64), now_secs: f64) -> bool`:
       - Always records `(pt_dip, now_secs)` when `in_hover_strip` (or resets `hover_started_secs = None` if `!in_hover_strip`).
       - If `!in_hover_strip`: resets `hover_started_secs = None`, returns `false`.
       - If `recent_speed_dip_per_ms(now_secs) > ShelfDropGeometry::HOVER_MAX_REST_SPEED_DIP_PER_MS`: resets `hover_started_secs = None` (fast sweep across top/side screen edge **never** starts or fires dwell!), returns `false`.
       - Otherwise starts/keeps `hover_started_secs` and returns `(now_secs - started) * 1000.0 >= ShelfDropGeometry::HOVER_TRIGGER_DWELL_MS as f64` (`>= 500ms`).
     - `evaluate_unpinned_leave(&mut self, inside_capsule_with_bridge: bool, now_secs: f64) -> bool`:
       - If `inside_capsule_with_bridge`: resets `outside_started_secs = None`, returns `false`.
       - Otherwise starts/keeps `outside_started_secs` and returns `(now_secs - started) * 1000.0 >= ShelfDropGeometry::UNPINNED_LEAVE_GRACE_MS as f64` (`>= 400ms`).
2. **Wire `ShelfHoverIntentTracker` Into `start_top_edge_monitor_with_yield` (`L1337-1695`)**:
   - Track `let mut hover_strip_active = false;` and include `hover_strip_active` in `active_sampling` (`L1349-1352`) so entering the `3 DIP` hotstrip switches polling to `16ms` (~60Hz), yielding 5–6 accurate DIP samples inside the `90ms` velocity window!
   - Maintain `hover_tracker.record_cursor_dip(pt_dip, now_secs)` independently of `motion_samples` (which remains dedicated to external drag gestures).
   - Replace `Duration::from_millis(180)` (`L1594`) with `hover_tracker.evaluate_hover_open(in_hover_strip, pt_dip, now_secs)` (preserving `open_cooldown_until` `500ms` guard).
   - Replace `Duration::from_millis(320)` (`L1689`) with `hover_tracker.evaluate_unpinned_leave(inside_capsule, now_secs)` while keeping `24.0 DIP` bridge margin (`L1656`), `8.0 DIP` bezel grace (`L1657`), and drag-approach grace (`L1634-1651`) intact.
   - Reset `hover_tracker` on disabled config (`L1354`), monitor DPI change (`L1405`), system Task View / fullscreen yield (`L1491`), and expand/collapse transitions.
3. **Copy Alignment (`windows/ui/src/features/settings/SettingsPanesCaptureSystem.tsx:183`)**:
   - Change `"鼠标移至屏幕${activeEdgeZone}时轻滑唤出浮窗，快速查看最近素材或拖出使用"` → `"鼠标在屏幕${activeEdgeZone}停留片刻后自动展开，快速查看最近素材或拖出使用"` (removes misleading `"轻滑"` wording that contradicts the `500ms` calm-rest gate).

---

### 2.5 Preview Tier — Decision 2A: Gallery Video/GIF Card Hover (`AssetCard.tsx`)

**Target File**: `windows/ui/src/features/gallery/AssetCard.tsx` (`L117-152`, `L601`, `L621-670`, `L709-720`, `L954-999`, `L1322-1353`).

#### Verified Current State (`AssetCard.tsx`)
- `L621`: Local per-card `hoverDwellTimerRef` with hardcoded **`140ms`** timeout (`L975`), no velocity tracking, no shared single-clock coordination across sibling cards, and no `isSystemMotionReduced()` check.
- `L147` & `L1349`: `transition-opacity duration-150` on `<video>` and animated `<img>`, and on `onMouseLeave` (`L978-982`), `canHoverLivePreview` immediately flips `false`, **unmounting the `<video>` / `<img>` in 0ms** with no fade-out!
- `L1399`: `<span title="已始终保留在本地">` inside `pointer-events-none` badge container (convert to `aria-label` or clean tooltip trigger if interactive; remove bare `title=`).

#### Required Changes (`AssetCard.tsx`)
1. **Wire `galleryHoverPreviewCoordinator` (from `hoverIntent.ts`)**:
   - Replace `hoverDwellTimerRef` (`L621`, `L655-670`, `L964-982`) with `onPointerEnter`, `onPointerMove`, and `onPointerLeave` feeding `galleryHoverPreviewCoordinator`:
     - Only invoke for `e.pointerType !== 'touch'` and `supportsHoverPlayback && !isSystemMotionReduced()`.
     - On `onPointerEnter`: `galleryHoverPreviewCoordinator.enter(asset.id, e.clientX, e.clientY, activate, deactivate)`.
     - On `onPointerMove`: when hovered & not yet active (or while tracking), call `galleryHoverPreviewCoordinator.move(asset.id, e.clientX, e.clientY)`.
     - On `onPointerLeave`: `galleryHoverPreviewCoordinator.leave(asset.id)`.
     - On `onPointerDown`, `onContextMenu`, `handleOpenQuickLook`: call `galleryHoverPreviewCoordinator.cancelAll(...)` for **`0ms` instant teardown**.
   - Wire gallery scroll start in `VerticalMasonryView.tsx` / `HorizontalJustifiedView.tsx` (where live scroll is tracked) to call `galleryHoverPreviewCoordinator.cancelAll('scroll')` so scrolling cancels pending/active previews immediately.
2. **Exact `250ms` Fade-In & `140ms` Fade-Out Lifecycle**:
   - Track `previewPhase: 'idle' | 'active' | 'exiting'` (instead of immediate boolean unmount):
     - `activate()`: clears any exit timer, sets `previewPhase = 'active'`. `<video>` / animated `<img>` mounts at `opacity-0`, then transitions to `opacity-100` with **`duration-[250ms] ease-[var(--win-ease-out)]`** once `hoverMediaReady` is true (zero black-frame flash preserved!).
     - `deactivate('leave')`: sets `previewPhase = 'exiting'` (flips opacity to `opacity-0` with **`duration-[140ms] ease-[var(--win-ease-out)]`**), pauses `<video>`, and unmounts/releases `src` after `140ms`!
     - `deactivate('instant')`: immediately clears exit timer and sets `previewPhase = 'idle'` (`0ms` unmount & `src` cleanup).
   - Update `HoverVideoPreview` (`L147`) and animated GIF overlay (`L1349`) classes to:
     ```tsx
     className={[
       'absolute inset-0 w-full h-full object-cover transition-opacity ease-[var(--win-ease-out)]',
       showOverlay ? 'opacity-100 duration-[250ms]' : 'opacity-0 duration-[140ms]',
     ].join(' ')}
     ```

---

### 2.6 Complete Reconciled `title=` → `<Tooltip>` Migration Audit (`windows/ui/src/`)

#### Exact Codebase Audit Reconciliation
Scanning all `windows/ui/src/**/*.tsx` files yields **44 existing `<Tooltip>` usages** across **6 files** (`SidebarView.tsx` 22, `Titlebar.tsx` 6, `PinterestWorkspace.tsx` 5, `TopFilterCapsule.tsx` 4, `QuickLookOverlay.tsx` 4, `BatchActionPill.tsx` 3) and **376 JSX `title=` attributes + 1 test DOM selector (`= 377`)** (plus 5 JS `const title =` / prop-destructuring defaults = 382 raw text hits):

| Audit Bucket | Exact Count | Files | Action Required |
| :--- | :---: | :---: | :--- |
| **A. Raw HTML DOM `title=` (`<button>`, `<div>`, `<span>`, `<label>`)** | **144** | 23 | **Migrate to `<Tooltip>`** (or delete if redundant on clearly labeled controls / convert dead `pointer-events-none` hint to `aria-label`) |
| **B. DOM-Forwarding Component `title=` (`<Button>`, `<SettingsButton>`, `<CharkleSlider>`, `<BaseSlider.Root>`, `<LockClosed12Regular>`)** | **17** | 10 | **Migrate to `<Tooltip>`** and remove `title` passthrough on `Slider.tsx:87` & `SettingsChrome.tsx:336` |
| **C. Semantic Accessibility `<iframe title={coverAlt}>`** | **1** | 1 | **KEEP AS-IS** (`QuickLookStreamingVideoView.tsx:347`, WCAG required frame title, NOT a hover tooltip) |
| **D. Structural React Heading `title=` Props (`SettingsRow`, `SettingsSection`, `SettingsGuideStep`, `InlineGuideDisclosure`, `ModalShell`, `InspectorSectionCard`, `ErrorBoundary`, `SettingsSubModal`, `RadioChoiceCard`, `SectionCard`, `StepHeading`, `Popconfirm`, `SettingsDisclosureGroup`, `UsageBucketCard`)** | **214** | 21 | **DO NOT TOUCH** — these are visible card/modal/row heading props, **not** HTML tooltips |
| **E. Test Selector Coupled to `title=`** | **1** | 1 | **Update test selector** (`full-parity-regressions.test.tsx:1239` `span[title="双击重命名分组"]` → `data-testid="group-frame-title"` when migrating `MoodboardStudioView.tsx:3158`) |
| **TOTAL Reconciled (`A + B + C + D + E`)** | **377** | **41** | **161 real native-tooltip targets across 29 files** (+ 20 `<SegmentedControl>` call sites automatically fixed via `SegmentedControl.tsx:70`!) |

#### Priority P0 — Design-System Primitives, Core Toolbars & Floating HUDs (`63` targets across `9` files)

| File | Existing `<Tooltip>` | Native `title=` (`HTML` + `Fwd`) | Exact Verified Lines & Migration Plan |
| :--- | :---: | :---: | :--- |
| `windows/ui/src/design-system/SegmentedControl.tsx` | 0 | **1** (`1+0`) | `L70`: Remove `title={opt.title ?? opt.label}` on `<button>`; add optional `tooltip?: string; shortcut?: string` wired to `<Tooltip>` + `showsTrack?: boolean` (`false` for floating Acrylic bars). Fixes all **20** `<SegmentedControl>` call sites at once! |
| `windows/ui/src/design-system/Slider.tsx` | 0 | **1** (`0+1`) | `L87`: Remove `title={title}` on `<BaseSlider.Root>` and wrap `CharkleSlider` with `React.forwardRef` so callers wrap in `<Tooltip>`. |
| `windows/ui/src/features/gallery/TopFilterCapsule.tsx` | 4 | **4** (`3+1`) + 4 `SegmentedOption.title` | `L239,245,251,257`: Convert 4 layout switcher `title` strings to `SegmentedOption` `tooltip` + `shortcut` (`Ctrl+1`..`Ctrl+4`). `L431`: **Delete** wrapper `<div title="支持按住 Ctrl + 滚轮缩放">` (fixes live double-tooltip over `L434`/`L457`!). `L589`: 10 preset color swatches → `<Tooltip content={hex}>`. `L606`: custom color `<label>` → `<Tooltip content="自定义颜色筛选">`. `L637`: `<CharkleSlider title=...>` → wrap in `<Tooltip content="色彩匹配容差">`. |
| `windows/ui/src/features/quicklook/QuickLookOverlay.tsx` | 4 | **16** (`16+0`) | `L1214,1237,1252,1264,1277,1286,1295,1312,1330,1371,1467,1494,1504,1518,1539,1553`: Migrate all 16 bottom-HUD zoom/rotate/flip/cover/pin/board/reveal/copy/source/trash controls to `<Tooltip side="top">` with split `shortcut` badges (`-`, `+`, `0`, `Shift+R`, `R`, `Shift+H`, `Shift+V`). Keep `"设当前帧为封面"` label intact! |
| `windows/ui/src/features/gallery/GalleryFilmstripView.tsx` | 0 | **11** (`11+0`) | `L971,980,988,1003,1012,1021,1036,1053,1067`: Migrate all 9 stage HUD icon controls to `<Tooltip side="top">` with `shortcut` badges (`-`, `0`, `+`, `Shift+R`, `R`, `Shift+H`, `Shift+V`, `Space`). `L732` (stage title/open hint) & `L1222` (filmstrip thumb title) → `<Tooltip side="top">` (truncated label). |
| `windows/ui/src/features/gallery/GalleryRingView.tsx` | 0 | **4** (`4+0`) | `L520,542,554,696`: Migrate prev/next/preview/settings icon buttons to `<Tooltip side="top">` with `shortcut` (`←`, `→`, `Space`). |
| `windows/ui/src/features/gallery/InboxTriageBar.tsx` | 0 | **5** (`3+2`) | `L295,309,338,362,376`: Migrate AI reason chip, batch classify button, numbered folder shortcuts (`shortcut={String(index + 1)}`), expand folders `<Button>`, and add-to-moodboard `<Button>` to `<Tooltip side="bottom">`. |
| `windows/ui/src/features/gallery/BatchActionPill.tsx` | 3 | **1** (`0+1`) | `L231`: Migrate batch AI tag `<Button title=...>` to `<Tooltip side="top">` (aligning with the 3 existing `<Tooltip>` items in the same pill). |
| `windows/ui/src/features/shelf/TopEdgeDropShelf.tsx` | 0 | **20** (`20+0`) | `L1301,1412,1436,1446,1468,1479,1490,1602,1613,1648,1667,1708,1719,1730,1839,1850,1899,1918,2173,2189`: Migrate all wing icons (Pin, Open Main, Close), quick capture actions (`Alt+Shift+A`, `Alt+Shift+V`), compact/waterfall switchers, and card hover copy/open buttons to `<Tooltip>` (already inside `shelf-main.tsx`'s `<TooltipProvider>`!). Ensure `side="bottom"` for top-docked wings and `side="right"`/`side="left"` for side-docked wings so popups stay inside the shelf hit rect. |

> **Already Clean Surfaces**: `windows/ui/src/features/chrome/Titlebar.tsx` (6 `<Tooltip>`, 0 `title=`) and `windows/ui/src/features/pinterest/PinterestWorkspace.tsx` (5 `<Tooltip>`, 0 `title=`) already use `<Tooltip>` exclusively — verify `0ms` sibling switch and press suppression under the updated provider & CSS rules.

#### Priority P1 — Inspector, Moodboard Studio & Sidebar (`78` targets across `6` files)

| File | Existing `<Tooltip>` | Native `title=` (`HTML` + `Fwd`) | Exact Verified Lines & Migration Plan |
| :--- | :---: | :---: | :--- |
| `windows/ui/src/features/moodboard/MoodboardStudioView.tsx` | 0 | **44** (`38+6`) | Header `<Button>`s (`L2616,2677,2688,2699,2711,2725` with `Ctrl+Z`, `Ctrl+Shift+Z`, `Ctrl+I`), bottom tool dock (`L4163,4182,4198,4217,4236,4269,4283,4297,4312,4340,4353,4365,4380` with `V`, `H`, `C`, `P`, `E`), transform bar (`L4436,4445,4455,4472,4486,4510,4525,4540,4572` with `Shift+R`, `R`, `Shift+H`, `Shift+V`), canvas node/palette/group controls (`L3158,3179,3189,3318,3344,3374,3395,3505,3610,3812,3839,3871,3923,3999,4052,4080`) → migrate all 44 to `<Tooltip>`. **Test coupling**: add `data-testid="group-frame-title"` on `L3158` and update `windows/ui/src/__tests__/full-parity-regressions.test.tsx:1239`. |
| `windows/ui/src/features/inspector/InspectorView.tsx` | 0 | **16** (`16+0`) | **Craft parity**: Convert `L1247-1336` into 4-icon row (`FolderOpen`, `Copy` `Ctrl+C`, `Cut` `Ctrl+X`, `Delete` `Delete`) with `<Tooltip side="top">`. Migrate remaining 15 hits: card reorder grip (`L305`), preview (`L974`), offline pin (`L1094`), refresh thumb (`L1194`), folder path (`L1238`), OLE drag handle (`L1304`), swatches (`L1369`), AI tag engine (`L1412`), dismiss/accept suggested tags (`L1499,1533`), copy seed (`L1698`), map link (`L1891`), refresh metadata (`L1954`), batch tag remove (`L2604`), similar asset cards (`L2949`) → `<Tooltip>`. |
| `windows/ui/src/features/moodboard/CandidatePoolPanel.tsx` | 0 | **10** (`10+0`) | `L591,621,648,814,874,899,939,980,993,1005`: Migrate pin, undo (`Ctrl+Z`), AI refine, match reason badge, palette refresh, swatches, candidate asset cards, and Figma/PureRef export hints to `<Tooltip side="left">`. |
| `windows/ui/src/features/sidebar/FolderTree.tsx` | 0 | **4** (`4+0`) | `L366,393,556,570`: Migrate offline pin indicator, new subfolder hover action, reset default color, and color preset swatches to `<Tooltip>`. |
| `windows/ui/src/features/sidebar/FolderCustomizationPopover.tsx` | 0 | **3** (`3+0`) | `L186,204,218`: Migrate reset color button, preset swatches, and custom color `<label>` to `<Tooltip side="top">`. |
| `windows/ui/src/features/sidebar/SidebarView.tsx` | 22 | **1** (`1+0`) | `L200`: Migrate active moodboard green dot `<span title="当前活跃情绪板（悬浮窗直投目标）">` to `<Tooltip content="当前活跃情绪板" side="right">` (concise copy matching macOS cleanup). |

*(Subtotal P1 above: `44+16+10+4+3+1 = 78` targets across `6` files.)*

#### Priority P2 — Secondary Views, Truncated Labels, Modals & Settings (`20` targets across `14` files)

| File | Existing `<Tooltip>` | Native `title=` (`HTML` + `Fwd`) | Exact Verified Lines & Migration Plan |
| :--- | :---: | :---: | :--- |
| `windows/ui/src/features/moodboard/MoodboardsHome.tsx` | 0 | **3** (`3+0`) | `L472,484,511`: Card hover icon buttons (Rename, Set Active Board, Pin Offline) → `<Tooltip side="top">`. |
| `windows/ui/src/features/moodboard/MoodboardGeneratorModal.tsx` | 0 | **2** (`2+0`) | `L126` (truncated template/title button) & `L726` (visual grounding toggle `<label>`) → `<Tooltip>`. |
| `windows/ui/src/features/onboarding/OnboardingStudio.tsx` | 0 | **2** (`1+1`) | `L850` (skip onboarding `<button>`, `shortcut="Esc"`) & `L1961` (`<SettingsButton title=...>`) → `<Tooltip>`. |
| `windows/ui/src/features/quicklook/SocialPostViewer.tsx` | 0 | **2** (`2+0`) | `L616` (extract media button) & `L697` (re-parse post button) → `<Tooltip side="top">`. |
| `windows/ui/src/features/settings/SettingsOverlay.tsx` | 0 | **2** (`0+2`) | `L272,283`: Close / Return-to-onboarding `<Button>`s → `<Tooltip side="bottom" shortcut="Esc">`. |
| `windows/ui/src/features/chrome/PaneResizeDivider.tsx` | 0 | **1** (`1+0`) | `L212`: Resize divider `<div>` (`双击重置宽度`) → `<Tooltip>` (or clean `aria-label` so dragging the splitter never spawns a browser tooltip). |
| `windows/ui/src/features/dedup/SmartDeduplicationModal.tsx` | 0 | **1** (`1+0`) | `L696`: Truncated candidate title `<div>` → `<Tooltip content={cand.asset.title}>`. |
| `windows/ui/src/features/gallery/AssetCard.tsx` | 0 | **1** (`1+0`) | `L1399`: Offline pin badge inside `pointer-events-none` container → remove unreachable `title=` and use `aria-label="已始终保留在本地"`. |
| `windows/ui/src/features/pinterest/PinterestBoardImportModal.tsx` | 0 | **1** (`0+1`) | `L263`: `<LockClosed12Regular title="私密画板">` → wrap in `<Tooltip content="私密画板">` with `aria-label`. |
| `windows/ui/src/features/pinterest/PinterestInfiniteCanvas.tsx` | 0 | **1** (`1+0`) | `L489`: In-library badge `<span>` → `<Tooltip content="已在 Charkle 素材库中">`. |
| `windows/ui/src/features/quicklook/GitHubRepoViewer.tsx` | 0 | **1** (`0+1`) | `L99`: Sync repo `<Button title=...>` → `<Tooltip content="重新同步仓库星标与 README">`. |
| `windows/ui/src/features/quicklook/QuickLookStreamingVideoView.tsx` | 0 | **1** (`1+0`) *(+1 keep `<iframe>`)* | `L402`: Capture frame `<button>` → `<Tooltip content="设当前帧为封面">`. **Keep `L347` `<iframe title={coverAlt}>` unchanged!** |
| `windows/ui/src/features/settings/SettingsChrome.tsx` | 0 | **1** (`0+1`) | `L336`: Remove `title={title}` passthrough on `SettingsButton`; forward `ref` instead. |
| `windows/ui/src/features/sidebar/SmartFolderEditorModal.tsx` | 0 | **1** (`1+0`) | `L425`: Color swatch `<button title={hex}>` → `<Tooltip content={hex}>`. |

*(Total migration targets verified: `63 (P0) + 78 (P1) + 20 (P2) = 161` across `29` files.)*

#### Explicit Non-Tooltip `title=` Props (DO NOT Migrate — `214` Structural Headings)
To prevent accidental breakage when implementing or writing static lint checks, the remaining `214` JSX `title=` attributes are **visible UI heading props** on React layout components and MUST stay unchanged:
- Settings structure (`162`): `SettingsPanesFoundation.tsx` (63), `SettingsPanesCaptureSystem.tsx` (55), `SettingsPanesIntelligence.tsx` (44) — `SettingsRow` (65), `SettingsSection` (35), `SettingsGuideStep` (33), `InlineGuideDisclosure` (17), `SettingsSubModal` (8), `SettingsDisclosureGroup` (2), `UsageBucketCard` (2).
- Modals, Cards & Error Boundaries (`52`): `InspectorSectionCard` (`InspectorView.tsx`, 12), `StepHeading` + `RadioChoiceCard` (`OnboardingStudio.tsx`, 10), `ErrorBoundary` (`App.tsx` 5, `capture-main.tsx` 1, `shelf-main.tsx` 1, `full-parity-regressions.test.tsx` 1), `ModalShell` (15 across `App.tsx`, `AssetCard.tsx`, `BatchActionPill.tsx`, `FolderTree.tsx`, `GalleryFilmstripView.tsx`, `GalleryRingView.tsx`, `GalleryView.tsx`, `InboxTriageBar.tsx`, `MoodboardGeneratorModal.tsx`, `MoodboardsHome.tsx` ×2, `QuickCaptureModal.tsx`, `SettingsChrome.tsx`, `SmartDeduplicationModal.tsx`, `SmartFolderEditorModal.tsx`), `SectionCard` (`CandidatePoolPanel.tsx`, 5), `Popconfirm` (`MoodboardsHome.tsx` 1, `SidebarView.tsx` 1).

---

## 3. Verification & Acceptance Checklist

### 3.1 Behavioral & Unit Tests — Frontend (`windows/ui/src/__tests__/hover-tooltip-standard.test.tsx`)

1. **Label (Tooltip) Timing & State Machine**:
   - **Fast toolbar sweep (`< 500ms`)**: Pointer enters button A (`t=0`), leaves (`t=120`), enters button B (`t=150`), leaves (`t=300`) → **0** tooltip popups open.
   - **Calm rest (`500ms`)**: Pointer enters button A (`t=0`) → still hidden at `t=499ms`; visible at `t=500ms` with `aria-describedby` linked from trigger to popup.
   - **In-group sibling glide (`0ms` instant swap)**: While button A's tooltip is open, pointer moves to button B within `400ms` → button B's tooltip opens at `0ms` with `data-instant` present (zero fade out/in flicker).
   - **Warm window expiry (`> 400ms`)**: Pointer leaves button B; after `401ms`, pointer enters button C → full `500ms` dwell resets (still hidden at `t+499ms`, opens at `t+500ms`).
   - **Press suppression**: While tooltip is open on a button, `pointerDown` / `click` hides it at `0ms`, and subsequent `pointerMove` inside the same button keeps it hidden until `pointerLeave` + fresh hover.
   - **Keyboard accessibility**: `Tab` focusing a `<Tooltip>` trigger opens the label immediately with `aria-describedby`; `Escape` dismisses immediately.
2. **CSS & Touch Contract Verification (Static Assertion on `tokens.css`)**:
   - `.win-tooltip-popup` uses `140ms` enter, `60ms` exit, pure opacity (zero `scale`), and `[data-instant] { transition-duration: 0ms; }`.
   - Zero unwrapped `:hover` rules remain in `windows/ui/src/design-system/tokens.css` (every interactive `:hover` selector is inside `@media (hover: hover)`, excluding reduced-motion reset blocks).
   - `@media (hover: none)` coarse-pointer events do not trigger stuck tooltips or hover-only traps.
3. **Preview 2A — `hoverIntent.ts` & `AssetCard.tsx` Single-Clock Video/GIF Tests**:
   - Fast pointer sweep (`> 0.1px/ms` over `90ms`, e.g., `25px` in `90ms` = `0.28px/ms`) across 3 cached video cards → **0** `<video>` elements mounted.
   - Calm rest (`<= 0.1px/ms`) on Video Card A: still no `<video>` at `499ms`; `<video>` mounts at `500ms` with `duration-[250ms]` opacity reveal.
   - Glide to sibling Video Card B while warm (`<= 300ms` since Video A active) at slow rest (`<= 0.1px/ms`): Video A terminates immediately (strictly **1** active `<video>`), Video B starts after **`60ms`** slow-rest.
   - Normal `pointerLeave` transitions opacity with `duration-[140ms]` and unmounts/releases `src` after `140ms`; `pointerDown` / `contextMenu` / drag / scroll cancels in **`0ms`**.
   - With `document.documentElement.dataset.animations = 'disabled'` or mocked `prefers-reduced-motion: reduce`, hovering a cached video card for `1000ms` mounts **0** `<video>` elements.
4. **UI Craft & Zero Raw `title=` Static Regression Guard**:
   - `InspectorView` quick-action row renders 4 icon-only buttons (`在资源管理器中显示`, `拷贝`, `剪切`, `移至回收站`) with monochrome Trash at rest and zero bare `title=`.
   - `TopFilterCapsule` has **0** raw `title=` attributes (eliminating the `L431` double-tooltip bug) and `<SegmentedControl showsTrack={false} />` renders zero opaque gray track classes.
   - Static TSX scan asserts **0** raw HTML DOM `title=` attributes (excluding `<iframe title=...>`) and **0** DOM-forwarding `<Button title=>` / `<SettingsButton title=>` / `<CharkleSlider title=>` across `windows/ui/src/`.
   - `windows/ui/src/__tests__/full-parity-regressions.test.tsx:1239` passes with updated `data-testid="group-frame-title"` selector.

### 3.2 Native Rust Unit Tests (`windows/crates/charkle-platform-win/src/shelf_win.rs`)

Add cross-platform deterministic unit tests inside `#[cfg(test)] mod tests` in `shelf_win.rs`:
1. `hover_trigger_rejects_fast_sweep_and_requires_500ms_slow_rest`:
   - Moving across the top/left/right hotstrip at `0.30 DIP/ms` (`> 0.10 DIP/ms`) over `1.2s` never opens the shelf.
   - Slowing to `<= 0.10 DIP/ms` inside the hotstrip stays closed at `499ms` and opens at `500ms` across `Top`, `Left`, and `Right` dock edges.
2. `unpinned_leave_grace_holds_400ms_and_resets_inside_24dip_bridge`:
   - Cursor inside the `24 DIP` outward bridge resets leave timer (`false` indefinitely).
   - Leaving beyond `24 DIP` stays open at `399ms` and triggers auto-collapse at `400ms`.
3. `predictive_top_approach_covers_three_tiers_and_suppresses_false_positives` (existing `L3093`) continues passing unchanged, confirming drag-to-edge stays instant (`0ms`).

### 3.3 Mandatory Build, Lint, Packaging & Purity Gates

```powershell
# 1. Windows Frontend (from windows/ui/)
npm run typecheck
npm test
npm run build

# 2. Windows Rust Workspace (from windows/)
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace

# 3. Android UniFFI Compatibility Check (from android/rust/charkle-android-ffi/)
cargo check

# 4. Repository Purity Audit
# - Zero external competitor/reference product names or author names
# - Zero personal absolute paths or secrets
# - Zero transition: all; zero violet hexes (OKLCH 270°-330°)
```
