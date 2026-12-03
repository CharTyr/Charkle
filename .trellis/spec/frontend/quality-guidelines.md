# Frontend Quality Guidelines

> Motion discipline, accessibility, visual consistency, performance budgets, and pre-release UI verification for Charkle.

---

## Motion & Performance Budgets

1. **Motion Craft Tokens (`CharkleMotion.swift` / `CanvasMotion` in `CanvasSupport.swift`)**:
   - Always wrap SwiftUI animations with `CharkleMotion.accessible(..., reduced: reduceMotion)` using `@Environment(\.accessibilityReduceMotion)`.
   - Never use `ease-in` for UI exits (`exitSm`/`exitMd`/`popoverExit` use strong `ease-out (0.23, 1, 0.32, 1)` shorter than enter); use `drawerEase (0.32, 0.72, 0, 1)` for sidebar/inspector/QuickLook drawers, `notchMorphSpring (0.42s, bounce: 0.08)` for MacBook Notch morphs, and zero-delay snap for high-frequency `⌘J` command palette (`JumpAnywhereView`).
   - Never animate during live scroll (`VirtualizedMasonryView.isLiveScrolling == true`); use interruptible GPU `CABasicAnimation` (`cubic-bezier(0.22, 1, 0.36, 1)`) only for discrete layout changes, zoom, and mode switches.
2. **Idle CPU Budget**:
   - Settled idle CPU of `dist/Charkle.app` MUST stay `< 1%`.
   - Never attach continuous `TimelineView` / high-frequency `Timer` loops when the window or Notch Shelf is idle. The Notch cursor watcher (`0.10s`, `tolerance = 0.04`) exits immediately when collapsed with no button pressed and hover-open disabled, and caches screen/pasteboard metrics by `changeCount` and screen frame.
3. **Masonry O(log N) Parity**:
   - Both `.verticalMasonry` and `.horizontalJustified` snapshots MUST keep `visibleItems(minY:maxY:)` and `intersectingIDs(in:)` strictly consistent with brute-force bounds checks under `50 ms` across 10,000 items (`PerformanceAndNotchTests`, `UpgradeFeaturesTests`).

---

## Visual & Appearance Parity

- Every new view, popover, sheet, and rich reader card MUST look balanced in both **Light** and **Dark** macOS appearances:
  - Use `CharkleTheme.surfaceElevated(for: colorScheme)`, `CharkleTheme.hairline(for: colorScheme)`, `CanvasSurface.ground(for: colorScheme)`, and adaptive shadow opacities (`colorScheme == .dark ? 0.42 : 0.14`).
  - Keep Liquid Glass (`charkleLiquidGlass`) restrained to floating toolbars, pills, and navigation controls — never glass-wash primary image content.
- Keep `NotchShelfView` strictly `.preferredColorScheme(.dark)` on pure `Color.black` so it merges seamlessly into the physical MacBook camera housing.

---

## Pre-Release Verification Checklist

1. Compile with strict warnings-as-errors: `swift build --build-tests -Xswiftc -warnings-as-errors`
2. Pass all Swift Testing suites (`swift test --skip-build`) and Figma plugin tests (`node scripts/test-figma-plugin.cjs`).
3. Build signed Release bundle via `./scripts/build-app.sh release` and verify `codesign -v --deep dist/Charkle.app`.
4. Relaunch `dist/Charkle.app` and verify settled idle CPU `< 1%` via `ps -axo pid,pcpu,rss,comm | grep Charkle`.
5. Spot-check interactive flows touched by your change:
   - Folder click (recursive subtree assets) & drag-to-reorder (any part of row + top-level parent folders)
   - Multi-select drag (`⌘A` -> drag into folder, no crash, no duplicates)
   - Gallery 3-mode switch + `⌘ + scroll` / pinch zoom animation
   - Moodboard Candidate Pool drag-to-canvas & Smart Group Frame `<|>` resize
   - Notch Shelf open/close morph (zero overflow), external drag smoothness, and recent-assets drag-out
   - Social post native reader (selectable text, playable video, photo/video standalone extraction)

---

## Isolated GUI Verification (Fresh-User / First-Run Flows)

Never verify first-run or empty-library behavior against the developer's real library, preferences, keychain, or cloud account.

1. **Never launch the bare SwiftPM binary** (`.build/debug/Charkle`) while the installed app's secrets exist: its new code signature hits the login keychain item `com.charkle.app.secrets`, blocks app init on a SecurityAgent prompt, and `KeychainStore.save` deletes and re-adds items on `errSecAuthFailed`, which can silently replace the installed app's tokens.
2. Wrap the DEBUG binary in a throwaway bundle **outside iCloud-synced `~/Documents`** (e.g. `/tmp/<name>/CharkleQS.app`) with its own `CFBundleIdentifier` (separate UserDefaults domain), copy `.build/debug/*.bundle` into `Contents/Resources`, and ad-hoc sign it.
3. Launch with `-CharkleAppSupportDirectory <tmp dir>` (DEBUG only). This also switches `KeychainStore.defaultService` to `com.charkle.app.secrets.debug-isolated` (automated `swift test` / XCTest runs similarly isolate `KeychainStore.defaultService` to an in-memory store so engine tests never block on `SecurityAgent` prompts against `com.charkle.app.secrets`).
4. New installs default to the Google Drive transport and auto-detect an already signed-in gdirect account, so **before the first launch** pre-create the temp library and set `sync_state.driveConfig` to `{"mode":"localOnly","autoSyncIntervalSeconds":0}` (launch once, quit, write the row, relaunch). Otherwise the temp library can sync against the developer's real Drive library.
5. To add assets without touching the clipboard or typing into the front app, use `charkle mcp --library-dir <tmp dir>` with an `external-agent.json` in that directory granting `inboxAndEnrich`, then call `ingest_assets` with `file_paths`.
6. Clean up afterwards: quit the instance, `security delete-generic-password -s com.charkle.app.secrets.debug-isolated` until it fails, `defaults delete <test bundle id>`, and remove the temp directories.
