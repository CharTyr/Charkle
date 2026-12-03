# Journal - CharTyr (Part 1)

> AI development session journal
> Started: 2026-11-22

---



## Session 1: Major UX Upgrade, Stability Fixes & Trellis Spec Bootstrap
<!-- trellis-session: v=2 fp=c46415f872d94087 -->

**Date**: 2026-11-23
**Task**: Major UX Upgrade, Stability Fixes & Trellis Spec Bootstrap
**Branch**: `main`

### Summary

Shipped full gallery/notch/folder/rich-media/moodboard upgrade, fixed Swift 6 multi-item drag crash & Vision concurrency deadlock, and populated .trellis/spec/ from the live codebase.

### Main Changes

- Gallery 3 views (Vertical, Justified, Filmstrip), gesture zoom GPU animation, bundled duotone in-app icons (36 SVGs), collapsible sidebar, smart folders, folder customization & recursive parent-folder display.
- Structured Social Post (X/Threads/Bluesky) & GitHub Repo rich viewers in QuickLook + Gallery with standalone photo & video extraction; Moodboard candidate drag & smart frame resize.
- Fixed multi-item drag SIGTRAP (nonisolated isFlipped), bounded VisionConcurrencyGate(limit: 3), cached Notch drag pasteboard & recent activity, and clipped Notch morphing animation.
- Bootstrapped .trellis/spec/{backend,frontend,guides} with executable contracts and archived 00-bootstrap-guidelines.

### Git Commits

| Hash | Message |
|------|---------|
| `ac8f723` | feat: major UX upgrade across gallery, notch shelf, folders, rich media, moodboards, and drag stability |
| `bb32a9e` | docs(trellis): bootstrap backend, frontend, and cross-layer specs from Charkle codebase |

### Testing

- [OK] swift build --build-tests -Xswiftc -warnings-as-errors (0 warnings)
- [OK] swift test --skip-build (75/75 tests in 17 suites passed)
- [OK] node scripts/test-figma-plugin.cjs & ./scripts/build-app.sh release + codesign -v --deep dist/Charkle.app (SIGN_OK)

### Status

[OK] **Completed**


## Session 2: Charkle v1.0.1 Release, Multi-Platform Monorepo Merge & Purity Cleanup
<!-- trellis-session: v=2 fp=dc8499a7925e6dba -->

**Date**: 2026-11-23
**Task**: Charkle v1.0.1 Release, Multi-Platform Monorepo Merge & Purity Cleanup
**Package**: macos
**Branch**: `main`

### Summary

Shipped macOS Charkle v1.0.1 (original long-strip Quick Look, full EXIF + AI prompt extraction, reorderable zero-flicker Inspector, signed arm64 DMG & GitHub Release), unified Charkle-Web into ./web/ via git subtree, reserved ./windows/, removed external inspiration/author mentions while crediting gdirect in README, and refreshed Trellis monorepo specs & task archives.

### Main Changes

- macOS v1.0.1: fixed macOS 15.1 launch crash, added 9-pane Settings & Onboarding, independent MCP/CLI switches, full camera EXIF + AI prompt parser (ImageMetadataExtractor), original full-res & long-strip Quick Look, persisted drag-reorderable Inspector cards with Frame-0 sync cache & loadedAssetID anti-flicker, and signed arm64 DMG packaging (scripts/build-dmg.sh) published as GitHub Release v1.0.1.
- Unified Monorepo: merged Charkle-Web (11 commits, Node/Docker + Cloudflare Workers DO SQLite & R2) into ./web/ via git subtree, reserved ./windows/ for Tauri v2 + Rust Core, unified root README.md (with gdirect acknowledgement) and .gitignore.
- Repo Purity & Trellis Refresh: removed vendored design/icons/ tool, eliminated all external reference/author mentions and local paths across all tracked files, configured Monorepo packages in .trellis/config.yaml, added .trellis/spec/web/ and .trellis/spec/cross-platform/, updated macOS specs with v1.0.1 contracts, and archived completed 11-23-web-* planning tasks.

### Git Commits

| Hash | Message |
|------|---------|
| `4527bb6` | fix(app): resolve macOS 15.1 launch crash and keep hotkey Notch Shelf pinned |
| `8e388f4` | feat(settings,onboarding): redesign 9-pane Settings overlay and add skippable Onboarding Studio |
| `7a730c9` | feat(agent): support independent MCP and CLI service toggles with v1.0.0 migration |
| `b7f046d` | feat(core): add folder tree, GitHub OG/README parser, X avatars, and EXIF/AI prompt extraction |
| `283bbfe` | feat(ui): hierarchical folder menus, reorderable Inspector cards, original long-strip QuickLook & animation polish |
| `ce09814` | chore(release): bump version to 1.0.1 (build 2) and add DMG packaging script |
| `729c15e` | feat(web): merge Charkle-Web into ./web/ monorepo workspace |
| `08e26ed` | chore(monorepo): unify README, gitignore, Windows workspace placeholder, and sanitize Web paths |
| `5d8b768` | docs(trellis): add Windows client (Tauri v2 + Rust Core) parent and M1-M5 planning tasks |
| `4777a8e` | chore: remove external inspiration/author references, drop vendored icon tool, and credit gdirect in README |
| `1f3e135` | chore(trellis): clean external reference mentions from Windows planning tasks |

### Testing

- [OK] macOS: swift test passed 81/81 tests in 18 suites; swift build --build-tests -Xswiftc -warnings-as-errors passed with 0 warnings; DMG verified with codesign -v --deep --strict.
- [OK] Web & Extension: npm run typecheck clean across 4 workspaces; 94/94 tests passed (shared 23, server 50, worker 11, extension 10).
- [OK] Full Python audit across all tracked files confirmed 0 external inspiration/author mentions and 0 personal path leaks.

### Status

[OK] **Completed**

### Next Steps

- Begin Windows client M1 (11-23-windows-m1-core-db-media-sync) on Windows x64 machine following .trellis/spec/cross-platform/index.md.
- Keep macOS and Web feature/wire parity aligned via .trellis/spec/cross-platform/index.md.


## Session 3: Cross-Platform Audit Defect Fixes (M1–M5, R1–R2, W1–W6), PR #3–#11 Main Merge & Signed macOS Relaunch
<!-- trellis-session: v=2 fp=fca78ddc0fe34d20 -->

**Date**: 2026-11-29
**Task**: Cross-Platform Audit Defect Fixes (M1–M5, R1–R2, W1–W6), PR #3–#11 Main Merge & Signed macOS Relaunch
**Package**: macos
**Branch**: `main`

### Summary

Consolidated dev milestones into main via PR #3–#10, verified and fixed all 13 cross-platform sync/concurrency/ingest defects (M1–M5, R1–R2, W1–W6) plus 88 duplicate workspace conflict files, merged PR #11 into main, codified invariants in cross-platform spec, and rebuilt/relaunched signed Release Charkle.app.

### Main Changes

- Apple Core / macOS / iOS (M1–M5): secondary target scope isolation, empty replica bootstrap, transactional download writeback, best-effort post-commit eviction, partial sync failure status reporting
- Rust Core / Windows / Android (R1–R2): SecondaryAssetBinding hash/root verification before claim/delete, empty replica bootstrap, and AssetChanges videoClipAnnotations HLC merge parity
- Web / Node & Cloudflare Workers (W1–W6): transactional post-await writebacks, monotonic upload/ack prefix boundary, download retry preservation, safe activeSyncScope root retargeting, SwiftWireCodec videoClipAnnotations & extraFields parity, and atomic 2-phase batch ingest/upload
- Documentation & Spec: consolidated root/platform docs (PR #10) and codified sync/concurrency/ingest invariants in .trellis/spec/cross-platform/index.md

### Git Commits

| Hash | Message |
|------|---------|
| `57332d4` | Merge pull request #10 from CharTyr/docs/post-merge-documentation-sync |
| `b5755cf` | fix(apple,sync): isolate secondary targets, preserve concurrent edits, and report partial sync failures |
| `e6a1251` | fix(rust-core,sync): verify secondary hashes/roots and add videoClipAnnotations HLC sync |
| `e0194d4` | fix(web,sync,api): harden sync concurrency/retargeting, clip HLC parity, and atomic batch ingest |
| `fe3db8f` | Merge pull request #11 from CharTyr/dev |

### Testing

- [OK] Swift/macOS strict build (-warnings-as-errors) & tests: 51 suites, 358 tests passed (including 5 new M1–M5 regression tests)
- [OK] Rust charkle-core: cargo fmt --check, cargo clippy --all-targets -- -D warnings (0 issues), cargo test: 15 suites, 169 tests passed (including 3 new R1–R2 regression tests)
- [OK] Web: npm run typecheck, npm test (23 files, 121 tests passed including 6 new W1–W6 regression tests), npm run build, npm run cf:dry-run
- [OK] macOS Release Charkle.app & CharkleSafariExtension.appex passed /tmp strict codesign verify; relaunched PID 47441 settled at 0.0% idle CPU

### Status

[OK] **Completed**

### Next Steps

- When cutting the next versioned release, build DMG via ./scripts/build-dmg.sh --rebuild and coordinate with Windows installer upload


## Session 4: iOS 1.6.0 跟进 macOS 并发版
<!-- trellis-session: v=2 fp=47120dc0240385ea -->

**Date**: 2026-12-01
**Task**: iOS 1.6.0 跟进 macOS 并发版
**Package**: macos
**Branch**: `dev`

### Summary

补齐 iOS 与 macOS v1.6.0 的 16 项差距：视频本地优先播放、播放租约、失败恢复与影院模式；视频工作台（片段标注、平台登录、画质下载）；检查器视频规格、iPad 板块与侧栏重排、透明图暗色底、非文档版本并排/卷帘对比；真实操作回执与防重复提交、视频筛选含书签、自定义拖拽排序；AI 闭集打标设置与批量入口。iOS 升版 1.6.0/Build 14，经 kimi-k31 审查修复全部中高问题，合并协作者的 Windows/Android 提交，PR #23 合入 main，未签名 IPA 与 iOS 说明追加到 v1.6.0 Release。新增 .trellis/spec/ios/index.md 并更新平台文档。

### Main Changes

- 新增 iOS 工程契约规范 .trellis/spec/ios/index.md
- iOS 版本号 6 处统一并由 MobileVersionConsistencyTests 守卫

### Git Commits

| Hash | Message |
|------|---------|
| `cf985a5` | docs(trellis): plan iOS 1.6.0 parity (playback, inspector, studio, library, tagging, release) |
| `364653a` | refactor(core,macos): share video playback recovery policy |
| `f27611c` | feat(ios): reliable video playback with bound local videos, leases and cinema mode |
| `9271699` | fix(ios): close playback lease, PiP and audio session gaps found in review |
| `56529f4` | feat(ios): dark-safe checkerboard for transparent images and lazy alpha thumbnails |
| `84595fb` | feat(ios): video specs inspector section, ordered inspector and iPad preview height |
| `2a34abf` | feat(ios): reorderable iPad sidebar groups |
| `e8ce419` | feat(ios): side-by-side and curtain compare for non-document version stacks |
| `3f26679` | fix(ios): harden version compare, sidebar drops and spec hydration from review |
| `8f3efb6` | feat(core): iOS-native video quality probing and download |
| `b51c344` | fix(core): validate iOS video downloads and tighten credential and probe safety |
| `951ed5b` | feat(ios): video studio with clip editing, platform sign-in and quality picker |
| `ce8adf3` | feat(ios): real operation outcomes, video filter folding and custom drag order |
| `c2dabaa` | feat(ios): AI closed-set tagging settings, batch tagging and progress |
| `2807dc5` | chore(ios): bump to 1.6.0 (Build 14) and update platform docs |
| `412914c` | fix(ios): keep stack cards in custom order and block duplicate submits |
| `7aa31d5` | fix(ios): show feedback in the preview and keep selection on rejected tagging |
| `3ea2740` | fix(ios): make AI tagging stop immediately and report only real changes |
| `e379e55` | docs(trellis): record iOS 1.6.0 validation and review results |
| `2c1a7f0` | docs(trellis): record iOS 1.6.0 release and merge |
| `d15b40d` | docs(spec,ios): add iOS engineering contracts and refresh platform baselines |

### Testing

- [OK] swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build（443 项通过）
- [OK] iOS 模拟器构建与未签名 Release 真机构建通过；扩展 25 项与 Figma 插件测试通过

### Status

[OK] **Completed**

### Next Steps

- ARCHITECTURE/PLATFORM_MATRIX 中 Windows 的功能矩阵单元格可能需要按 5dfc475 更新（由 Windows 负责人确认）


## Session 5: 素材库原名存放、默认应用打开、外部编辑同步与本地导入复制/移动（macOS + iOS）
<!-- trellis-session: v=2 fp=fda86a30d154ed6d -->

**Date**: 2026-12-01
**Task**: 素材库原名存放、默认应用打开、外部编辑同步与本地导入复制/移动（macOS + iOS）
**Package**: macos
**Branch**: `dev`

### Summary

Originals stored as Originals/<UUID>/<name> with a one-time migration (real library: 2571 moved, 0 lost); open with default app, ⌘O and double-click routing; rename file with title; sync uploads edited originals for every kind and keeps both sides of a conflict in the version stack; FSEvents external-edit refresh with eviction/Save-As protections; local import copy/move (settings, onboarding, ⌥/⌘ drag, ⌘⌥V) with hash-verified trash; iOS parity; cross-platform spec doc plus Windows/Android planning tasks; GUI smoke test on the real library, which found and fixed a stuck-disabled 粘贴并移动 menu item.

### Git Commits

| Hash | Message |
|------|---------|
| `0608db7` | chore(task): plan readable originals, open/edit sync and local import mode |
| `7d65a03` | feat(core): store originals under their readable file names |
| `7a9e174` | feat(macos): open originals in the default app and rename files with titles |
| `6914644` | feat(sync): upload edited originals and keep both sides of a content conflict |
| `a461f37` | feat(macos): refresh originals edited in other apps and protect Save As copies |
| `fa43308` | feat(macos): let local file imports copy or move the originals |
| `32adee3` | feat(ios): readable originals, open in another app, import copy/move and rename with title |
| `a53c83d` | docs: specify readable originals, external edits and local import for every client |
| `9a1de9a` | docs(spec): record originals, sync conflict and local import contracts |
| `8c8287c` | fix(macos): keep Edit > 粘贴并移动 enabled outside text fields |

### Status

[OK] **Completed**


## Session 6: macOS 批量原件导出审查修复
<!-- trellis-session: v=2 fp=ec08a6180b7049e9 -->

**Date**: 2026-12-03
**Task**: macOS 批量原件导出审查修复
**Package**: macos
**Branch**: `dev`

### Summary

修复批量拷贝、云端拖放和交付状态的五项审查发现。

### Main Changes

- ⌘C 优先使用所选素材的缓存原件。同步目录候选和按需下载核验 SHA-256，拒绝交付错误版本。
- 云端文件地址在悬停后重新挂载，重入请求共享同一等待期限。活动面板保留交付失败和超时，按拖动批次汇总。

### Git Commits

| Hash | Message |
|------|---------|
| `82d85c2` | fix(macos): verify batch originals and track drag delivery |

### Testing

- [OK] 严格编译通过，macOS 517 项测试通过，iOS 模拟器 Debug 构建和 Figma/FigJam 插件测试通过。
- [OK] 隔离验证读回 1,000 个文件地址。40 项混合拷贝交付 38 项、报告 2 项失败，全部失败时保留原剪贴板。

### Status

[OK] **Completed**

### Next Steps

- Finder 实际落盘、进度显示和取消联动尚待实机验收。后台自动化未能完成拖放。


## Session 7: macOS 连接（索引）式本地素材导入与仅云同步上传
<!-- trellis-session: v=2 fp=766df5685346e7ce -->

**Date**: 2026-12-03
**Task**: macOS 连接（索引）式本地素材导入与仅云同步上传
**Package**: macos
**Branch**: `dev`

### Summary

为 macOS 本地导入新增连接（索引）模式（零复制/零移动、APFS 书签自愈、外部原件零破坏边界、localOnly 跳过外拷而云同步携带原件上传、⌘⌥ 拖拽与 ⌃⌥⌘V 粘贴并连接、访达直达源目录与前台外改刷新），全量 521 项测试零警告通过并补充跨端同步规范与 Windows 跟进任务。

### Git Commits

| Hash | Message |
|------|---------|
| `bd03982` | feat(macos): add linked local file import and cloud-only original upload |
| `d30510e` | docs(cross-platform): add Windows linked local import parity task |

### Status

[OK] **Completed**


## Session 8: 跨端同步规范补全：Windows 连接导入规格与批量导出收口加固（对齐 82d85c2）
<!-- trellis-session: v=2 fp=030b4dee7d702bbe -->

**Date**: 2026-12-03
**Task**: 跨端同步规范补全：Windows 连接导入规格与批量导出收口加固（对齐 82d85c2）
**Package**: macos
**Branch**: `dev`

### Summary

编写 docs/LINKED_ORIGINAL_IMPORT_SYNC_SPEC.md 完整定义 Windows/Rust Core 连接（索引）导入与仅云同步上传映射；逐项核查 Windows 批量导出代码（3e26817）对照 macOS 82d85c2 的 5 项审查问题，确认剪贴板同名隔离与悬停重挂载已免疫，补充主后端按需下载哈希强校验、STA 重入 CF_HDROP 深度计数、下载/交付双阶段面板与单次拖放幂等汇总到 BATCH_ORIGINAL_EXPORT_SYNC_SPEC.md 并建立 12-03-windows-batch-export-delivery-and-hash-fixes 任务单。

### Git Commits

| Hash | Message |
|------|---------|
| `f837ce7` | docs(cross-platform): specify Windows linked local import and cloud-only sync |
| `ee78d8f` | docs(cross-platform): sync batch export hash, reentrancy and delivery fixes for Windows |

### Status

[OK] **Completed**


## Session 9: macOS & iOS 首次启动轻量引导落地与移除内置示例种子
<!-- trellis-session: v=2 fp=77f5cef412e46415 -->

**Date**: 2026-12-03
**Task**: macOS & iOS 首次启动轻量引导落地与移除内置示例种子
**Package**: macos
**Branch**: `dev`

### Summary

完成 macOS 两屏精简首启向导（存储 + 刘海托盘单次演示）、空库上手卡片与 H1–H3 一次性情境胶囊（含隔离实机验证与测试宿主默认钥匙串内存隔离），完成 iOS 空库上手卡片、相册/链接采集焦点直达与长按轻提示，并彻底移除 Swift 核心内置示例种子与迁移测试夹具切换；Windows 与 Android 保留纯需求任务交接。

### Git Commits

| Hash | Message |
|------|---------|
| `9abf9bd` | feat(macos,core): slim first-run onboarding, stop sample seeding and add quickstart hints |
| `3b4f758` | refactor(core,ios,tests): retire sample library seeder and migrate storage tests to fixture |
| `d3077b2` | feat(ios): add empty-library quickstart card, capture focus routing and long-press hint |

### Status

[OK] **Completed**


## Session 10: P0 数据安全与故障态落地（macOS + iOS + Swift Core）
<!-- trellis-session: v=2 fp=8f0dee2eff25daf8 -->

**Date**: 2026-12-03
**Task**: P0 数据安全与故障态落地（macOS + iOS + Swift Core）
**Package**: macos
**Branch**: `dev`

### Summary

完成跨端 P0 数据安全父任务中的 Swift Core、macOS 与 iOS 子任务并归档：落地事务级 permanentlyDeleteTrashedAssets 守卫与 C5 文案（R4），移除 macOS/iOS 生产态内存临时库回退并引入零写入阻断式恢复页（R2），实现 iOS 分享入库按项原位保留、5 次自动重试上限与画廊顶部接管条（R3），以及双端情绪板单调修订号保稿、C1 退避重试、C2 纯视口静默与 C3/D2 全路径离开阻断确认（R1）；全量 558 项测试（72 套件）与 iOS Simulator 构建通过。

### Git Commits

| Hash | Message |
|------|---------|
| `b7759df` | fix(macos,core): guard permanent delete to trashed assets |
| `9ef82d4` | feat(macos): add blocking recovery page and moodboard unsaved draft guard |
| `83a8f97` | test(macos,core): add R1/R2/R4 data safety tests and adapt trash-guard suites |
| `e989613` | docs(spec,macos): record R1/R2/R4 data safety contracts and platform status |
| `bda7f0c` | chore(macos,core): merge dev quickstart changes and align R1/R2 import guards |
| `01c3a58` | feat(core): add shared pure-logic guards for iOS data safety (R1/R2/R3) |
| `546da2a` | feat(ios): add blocking library recovery view and remove in-memory fallback (R2) |
| `70907f2` | feat(ios): retain failed share captures with 5-attempt retry and gallery banner (R3) |
| `4ea1c62` | feat(ios): add moodboard unsaved guard, backoff retry, and leave interception (R1) |
| `e2b0c1c` | feat(ios): adopt guarded permanent delete and add mobile data-safety contract tests (R4) |
| `04bab60` | docs(ios): sync data safety specs and platform matrix (R1-R4) |
| `28bc248` | docs(cross-platform): sync data-safety matrix, architecture tree and parent references |

### Status

[OK] **Completed**


## Session 11: Release Charkle v1.6.1 (macOS + iOS) & macOS DMG Hot-Replace
<!-- trellis-session: v=2 fp=6b557acfb7b6a531 -->

**Date**: 2026-12-03
**Task**: Release Charkle v1.6.1 (macOS + iOS) & macOS DMG Hot-Replace
**Package**: macos
**Branch**: `dev`

### Summary

Published shared GitHub Release v1.6.1 (Build 15) with macOS signed DMG and iOS unsigned IPA, then hot-replaced macOS DMG and updated tag v1.6.1 to 6091146 after onboarding animation rollback.

### Main Changes

- Bumped macOS and iOS version/build metadata and baseline docs to v1.6.1 (Build 15) in 81b81ac, synced main/dev/tag v1.6.1, and published Charkle v1.6.1 GitHub Release with Windows placeholder section.
- Rebuilt signed macOS Release DMG on 6091146 (onboarding looping notch demo rollback), moved tag v1.6.1 to 6091146, hot-replaced Charkle-1.6.1-arm64.dmg via --clobber, and surgically updated macOS checksum and notes while preserving iOS/Windows sections.

### Git Commits

| Hash | Message |
|------|---------|
| `81b81ac` | chore(release): bump macOS and iOS to v1.6.1 (Build 15) |
| `6091146` | fix(macos): restore looping notch demo animation in onboarding |

### Testing

- [OK] swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build (0 warnings, 558 tests / 72 suites passed); BrowserExtension 25/25 & Figma plugin tests passed.
- [OK] iOS Simulator & Release (CODE_SIGNING_ALLOWED=NO) builds succeeded; clean /tmp strict codesign verified Charkle.app and CharkleSafariExtension.appex; relaunched macOS app settled at 0.0% idle CPU.

### Status

[OK] **Completed**

### Next Steps

- Windows developer appends Charkle_1.6.1_x64-setup.exe to v1.6.1 Release via --clobber and updates only the Windows section in Release Notes.
