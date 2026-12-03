# Windows 数据安全：情绪板保存、库打不开恢复页与回收站删除竞态

> **父任务**：[跨端数据安全与失败状态打磨](../12-03-cross-platform-data-safety-failure-states/prd.md)（含锁定决策 D1–D5 与跨端统一契约 C1–C6）  
> **目标平台**：Windows（Tauri v2 + Rust Workspace + React 19 UI）；其中 `windows/crates/charkle-core` 为 Android 端共享核心  
> **优先级**：P0 · **基线分支**：`dev`

---

## 交接说明

- **承接人**：Windows 负责人（本目录 `prd.md`、`design.md`、`implement.md` 与[父任务 PRD](../12-03-cross-platform-data-safety-failure-states/prd.md) 自包含，可直接按此实施）。
- **跨端共享核心与合入顺序**：本子任务修改共享 Rust 核心（`windows/crates/charkle-types` + `windows/crates/charkle-core`），Android 端通过 `android/rust/charkle-android-ffi/Cargo.toml:19` 直接依赖构建。**必须先合入本任务的 Rust 核心 R4 守卫**，随后 [`12-03-android-data-safety`](../12-03-android-data-safety/prd.md) 再接入 FFI 返回结果并重新生成 UniFFI 绑定。
- **Android 消费的精确公开 API（不可更名）**：
  - 方法：`charkle_core::engine::LiveCharkleEngine::permanently_delete_assets(&self, ids: &[Uuid]) -> CoreResult<PermanentDeleteResult>`
  - 返回结构：`charkle_core::models::PermanentDeleteResult`（定义于 `charkle_types::models::core`，由 `charkle_core::models` 重导出；**不加 `#[must_use]`**，保证合入前既有 `android/rust/charkle-android-ffi/src/lib.rs:606` 零破坏编译）：
    ```rust
    pub struct PermanentDeleteResult {
        pub deleted_ids: Vec<Uuid>,
        pub deleted_count: usize,
        pub skipped_non_trashed_ids: Vec<Uuid>,
        pub skipped_non_trashed_count: usize,
        pub not_found_count: usize,
    }
    ```

---

## Goal

落地父任务 P0 需求在 Windows 端的完整闭环（R1、R2、R4 UI 竞态）及与 Android 共用的 Rust 核心 R4 守卫：

1. **R1**：情绪板保存失败不丢稿、画布常驻「未保存」状态并自动重试、所有离开/切板/关闭/退出路径均经阻断式三选一确认（决策 D2）。
2. **R2**：素材库目录、数据库或媒体管线无法打开时不再静默 panic 闪退，进入无引擎阻断式恢复页并隔离全部后台写入与常驻服务，允许重试进入正常主界面（决策 D1）。
3. **R4**：在共用 Rust 核心事务内强制校验回收站状态，防止面向用户的「彻底删除 / 清空回收站」误删正常素材（同时保持去重永久删除路径可用，决策 D3），并根除 Windows 切换视图至回收站时的前端竞态。

---

## Requirements

### R1 — 情绪板保存失败不丢稿（Windows UI + Tauri 宿主）

#### 现状锚点（已核验）
- `windows/ui/src/stores/moodboardStore.ts:346-365`：`enqueueBoardSave` 在 `.catch`（`:360-364`）仅弹一次性错误 Toast 并返回 `false`，不保留脏状态，也不安排重试。
- `windows/ui/src/stores/moodboardStore.ts:381-398`：`persistBoardImmediately` 在发起保存前即清空 `pendingSave = null`（`:391-398`）；RPC 失败后待保存文档与增量 diff 基线 `base` 同时丢失。
- `windows/ui/src/stores/moodboardStore.ts:447-486`：`flushPendingBoardSaves` 返回 `Promise<void>` 且忽略失败结果；`beforeunload` / `visibilitychange` 钩子（`:476-485`）为 fire-and-forget。
- `windows/ui/src/stores/moodboardStore.ts:615-655`、`657-662`、`947-972`：`openBoard`（`:618`）、`createBoard`（`:659`）、`curateMoodboard`（`:949`）忽略保存失败并直接用数据库旧内容或新板替换内存中的 `activeBoard`。
- `windows/ui/src/features/moodboard/MoodboardStudioView.tsx:966-984`：画布卸载时仅 `void flushPendingSaves()`（`:982`），无法阻断离开；`App.tsx:414` 在外部文件拖入侧栏当前情绪板时直接 `openBoard(target.id)` 覆盖画布。
- `windows/src-tauri/src/desktop.rs:539-559`（`WindowEvent::CloseRequested`）、`:609-627`（`enter_minimal_mode_session` 直接 `main_win.destroy()`）、`:2189-2191`（`tray:minimal`）、`:2217-2221`（`tray:quit` 直接 `app_handle.exit(0)`）、`windows/src-tauri/src/commands/native.rs:465-466`（`set_minimal_mode`）、`windows/src-tauri/src/commands/updater.rs:408-423`（更新安装后直接 `exit(0)`）：宿主侧关闭窗口、切入极简后台模式或退出应用时均未协商前端未保存状态。

#### 需求约束（承接决策 D2 与契约 C1–C3）
1. **保留最新内存画布与编辑基线（C2）**：保存失败后，画布保留用户最新编辑内容与最近一次已落盘的 `base` 基线，不得被数据库旧内容覆盖，且不破坏并发增量合并（`save_board_edit_locally`）。仅画布实质内容变更触发未保存态；纯视口平移/缩放（`persistViewportQuietly`，`moodboardStore.ts:441`）保存失败保持静默，不触发「未保存」标记和离开确认。
2. **常驻「未保存」状态与自动重试（C1）**：留在画布时，在情绪板顶栏持续展示 Fluent 2 风格「未保存」状态芯片与手动「重试」按钮（非一次性 Toast）。后台按 `3s → 6s → 12s → 30s`（30s 封顶）持续自动重试；窗口隐藏时暂停，回到前台立即重试一次；自动重试失败不重复弹 Toast，只刷新常驻「未保存」标记；用户点「重试」立即执行。成功后状态立即消失，重启后内容为最新编辑。
3. **全路径离开先存再确认（C3 / D2）**：当存在未保存内容时，任一离开路径（切板、返回情绪板列表、跳转其他侧栏视图/搜索/随处跳转/定位素材、新建或策展新板、关闭主窗口 `CloseRequested`、进入会销毁主窗的极简后台模式、托盘 `tray:quit` 退出、应用内更新重启）必须先尝试立即保存一次；成功则直接离开，仍失败才阻断离开并弹出唯一 Fluent 2 `ContentDialog`：**「重试保存 / 放弃修改 / 留在此处」**。不做跨板后台草稿池。

---

### R2 — 素材库打不开时不接受临时写入且不无声闪退（Windows Tauri + UI）

#### 现状锚点（已核验）
- `windows/src-tauri/src/lib.rs:213-240`：`.setup` 中 `std::fs::create_dir_all(&data_dir)?`（`:215`）、`LibraryDatabase::open(&data_dir.join("Library.sqlite3"))`（`:218-221`）、`MediaPipeline::with_shell_thumbnail_provider(&data_dir, shell_thumbs)`（`:224-228`）任一步骤失败都会经 `.setup` 返回 `Err`。
- `windows/src-tauri/src/lib.rs:784-785`：`.build(tauri::generate_context!()).expect("error while building Charkle desktop application")` 直接 panic。
- `windows/src-tauri/src/main.rs:1`：`#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]`，Release 构建无控制台，用户只看到应用双击后无声闪退。
- `windows/crates/charkle-core/src/db/library_db.rs:147-174`：涵盖文件只读、损坏、锁超时、高版本 schema（`version > SCHEMA_VERSION`）等打开错误；`windows/crates/charkle-core/src/media/pipeline.rs:141-160`：目录不可创建/不可写错误。
- `windows/crates/charkle-cli/src/main.rs:152-182`：独立进程 `charkle-cli.exe`（`doctor` / `mcp`）启动时调 `LiveCharkleEngine::open(&data_dir)`，失败即写 stderr 并 `exit(1)`，不回退内存库。

#### 需求约束（承接决策 D1 / D5 与契约 C6）
1. **阻断式恢复页**：当数据目录创建、`LibraryDatabase::open` 或 `MediaPipeline` 初始化任一步骤失败时，不 panic 退出，不进入主界面，不回退内存临时库或只读浏览，进入 Tauri 最小恢复态展示无引擎 Fluent 2 阻断式恢复页；若 `.build()` 本身失败则以 Win32 `MessageBoxW` 兜底提示。
2. **恢复页文案与操作（C6 / D5）**：标题固定为「无法打开素材库」；正文为平实中文原因；底层错误放入可展开的「技术详情」；完整素材库路径以等宽字体只读展示；桌面端操作按钮固定为：**「重试」**、**「打开所在位置」**、**「退出」**。问题排除后点击「重试」可直接完成启动并进入正常主界面。
3. **恢复态严格零写入隔离**：处于恢复态期间，禁止注册或启动 `AppState`、系统托盘、Top-Edge Drop Shelf、全局快捷键、剪贴板监听、外部文件编辑监听、浏览器扩展桥与 Streamable HTTP MCP、后台自动同步、`charkle://` 深链写操作及 `charkle-media://` 引擎访问；独立 `charkle-cli.exe` 同步遵守无法打开库即退出、拒绝写入的约束。

---

### R4 — 「彻底删除」核心层回收站守卫（Rust Core，Windows + Android 共用）与 Windows UI 竞态修复

#### 现状锚点（已核验）
- **核心事务未校验**：`windows/crates/charkle-core/src/db/library_db.rs:3533-3632`（遍历位于 `:3546`）在 `permanently_delete_assets_locally` 中未校验 `asset.is_trashed`，直接写墓碑并删除任意传入 ID。
- **引擎层及磁盘文件删库风险**：`windows/crates/charkle-core/src/engine.rs:2701-2741` 调用 `permanently_delete_assets_locally`（`:2731`），并在 `:2733-2735` 将调用方传入的全部 `unique_ids`（而非实际被删除的 ID 集合）交给 `media.remove_files_for_ids_with_names` 清理原件与缩略图——若不按实际删除集合过滤，即使 DB 跳过非回收站素材，磁盘原件仍会被误删。
- **调用方分布**：
  - Windows Tauri IPC：`windows/src-tauri/src/commands/assets.rs:193-202`（`:200`）
  - Android FFI：`android/rust/charkle-android-ffi/src/lib.rs:601-608`（`:606`）
  - 去重永久删除：`windows/crates/charkle-core/src/engine.rs:3020-3057`（`:3032`，`DuplicateDisposalMode::PermanentlyDelete`）
  - MCP / 扩展桥：`windows/crates/charkle-core/src/agent/service.rs:3166, :4336, :4479` 与 `bridge.rs:1354, :3897` 均仅软删，无永久删除调用。
  - 同步墓碑收敛：`windows/crates/charkle-core/src/db/library_db.rs:3076-3086, :4487-4544` 与 `sync/engine.rs:1361-1405` 直接处理 `SyncOperationChange::DeleteAsset`，不受用户删除守卫阻断。
- **Windows UI 竞态**：
  - `windows/ui/src/stores/libraryStore.ts:1090-1128`：`refreshAssets` 切视图时未记录 `assets` 归属目的地且不清空旧列表。
  - `windows/ui/src/features/gallery/GalleryView.tsx:301-304`、`:499-539`（`:532`）：切入回收站后、新查询返回前，操作栏立即可点且 `setEmptyTrashIds(assets.map((a) => a.id))` 会把上一视图的正常素材列入清空名单；`:514` 全部放回原处及 `:452-479` 卡片渲染亦存在同样错配。
  - `windows/ui/src/App.tsx:1182-1219` & `:1633-1661`：切进回收站但查询未返回时按 `Ctrl+A`（`:1184`）再按 `Delete`（`:1209-1210`）会把上一视图素材送入彻底删除确认框。
  - `windows/ui/src/features/sidebar/SidebarView.tsx:1048-1049`、`:2245-2246`：已从 `allAssets.filter((a) => a.isTrashed)` 组装名单（无切视图串料问题），但仍应与核心守卫及初始 `bootstrapped` 门禁配合。
  - `GalleryAssetContextMenu.tsx:150`、`BatchActionPill.tsx:125`、`CompactIndexGalleryView.tsx:659`、`InspectorView.tsx:4811`：均以 `destination.type === 'trash' || ...` 判定彻底删除上下文，应改为核验目标素材本身 `isTrashed === true` 且结果与当前视图一致。

#### 需求约束（承接决策 D3 与契约 C4 / C5）
1. **核心层事务级守卫（C4）**：面向用户的彻底删除 API 在 `BEGIN IMMEDIATE` SQLite 事务内重新检查每条记录的 `is_trashed == true`，仅删除仍在回收站的素材并仅清理这些实际删除项（`result.deleted_ids`）的本地磁盘媒体文件（修复 `engine.rs:2733`）、自定义排序与缓存；非回收站素材被跳过，返回精确结构的 `PermanentDeleteResult { deleted_ids, deleted_count, skipped_non_trashed_ids, skipped_non_trashed_count, not_found_count }`。
2. **去重路径豁免**：`resolve_duplicate_groups` 在 `DuplicateDisposalMode::PermanentlyDelete` 下走内部专用路径，继续允许直接彻底删除未进回收站的重复项。
3. **Android 共享核心兼容**：`android/rust/charkle-android-ffi/Cargo.toml:19` 直接通过 `path = "../../../windows/crates/charkle-core"` 依赖本核心。改动必须保持 `android/rust/charkle-android-ffi/src/lib.rs:601-608` 零破坏编译，使 Android 子任务 [`12-03-android-data-safety`](../12-03-android-data-safety/prd.md) 可在合入后立即消费 `PermanentDeleteResult`。
4. **Windows 回收站视图一致性与诚实反馈（C5）**：`libraryStore` 追踪 `assets` 所属目的地标识；回收站操作栏（清空回收站 / 全部放回原处）及回收站内 `Ctrl+A` / `Delete` / 右键 / 批量条彻底删除在结果与当前视图一致前不可用，且只允许操作 `isTrashed === true` 的素材；前端 Toast 严格按 C5 文案汇报：全部成功「已彻底删除 N 项素材」、部分跳过「已彻底删除 N 项素材，M 项已不在回收站，未删除」、全部跳过（warning）「所选素材已不在回收站，未删除」。

---

## Acceptance Criteria（映射至父任务 AC ID）

- [ ] **AC1（R1）**：在 Windows 情绪板注入一次保存失败后，画布内容保持为最新编辑（不被 DB 旧内容回滚）；工作室顶栏持续显示 Fluent 2「未保存」状态与「重试」入口；手动重试或自动重试成功后「未保存」状态消失，重新打开/重启后为最新编辑。
- [ ] **AC1b（R1）**：情绪板保存持续失败时，执行切板、返回列表、切换侧栏视图、通过 `CloseRequested` 关闭窗口、切入极简后台模式或点击托盘「退出 Charkle」，均会阻断离开并弹出「重试保存 / 放弃修改 / 留在此处」确认框；选「留在此处」不丢编辑且不关闭，选「放弃修改」才丢弃未保存内容并继续原动作。
- [ ] **AC3（R2）**：在数据库文件只读、损坏、schema 过高或媒体子目录不可创建时启动 Windows 客户端，不会 panic 或无声闪退，不进入主界面，展示阻断式恢复页（含中文原因、素材库路径及「重试」「打开所在位置」「退出」）；恢复态下托盘、悬浮窗、快捷键、扩展桥、HTTP MCP、同步均未启动；排除故障后点击「重试」直接进入正常主界面。
- [ ] **AC6（R4）**：`charkle-core` 集成测试覆盖：对正常素材及「回收站 + 正常素材混合批次」调用面向用户的 `permanently_delete_assets`，正常素材的数据库记录、FTS、画板关联及磁盘原件/缩略图全部完好保留，返回值准确报告 `deleted_count` 与 `skipped_non_trashed_count`；`resolve_duplicate_groups(..., PermanentlyDelete)` 与同步墓碑既有测试全部保持通过。
- [ ] **AC7（R4）**：Windows UI 回归测试验证：从普通文件夹切到回收站、新查询尚未返回时，回收站操作栏不可点击且不渲染上一视图卡片；即使触发 `清空回收站…` 或 `Ctrl+A` + `Delete`，也不会将上一视图的非回收站素材列入待删名单。
- [ ] **AC8（全量门禁）**：Windows 既有及新增 Rust 测试（`cargo fmt --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace`）、`android/rust/charkle-android-ffi` 编译校验，以及 `windows/ui` 类型检查、Vitest 套件与生产构建全部通过。

---

## Out of Scope

- Web 端所有功能与失败状态；macOS / iOS / Android 的前端与宿主 UI 改造（Android 消费本任务 Rust 核心守卫，其 Kotlin/FFI 扩展由 [`12-03-android-data-safety`](../12-03-android-data-safety/prd.md) 负责）。
- 空库自动写入示例素材移除（由独立任务 [`12-03-first-run-quickstart-remove-sample-seed`](../12-03-first-run-quickstart-remove-sample-seed/prd.md) 负责，本任务不改动 `seed_sample_library_if_empty`）。
- 父任务 Out of Scope 中列出的 P1 / P2 事项（画廊读取失败伪装空库、同步状态展示、英文网络错误本地化、无障碍增强、情绪板拖动整板重渲染、超大文件拆分等）。

---

## 已定决策

以下 3 项产品与架构决策均已最终拍板（无遗留待决项），实现须严格遵照执行：

1. **纯视口平移/缩放保存失败保持静默（C2）**：`persistViewportQuietly`（`moodboardStore.ts:441`）仅保存画布镜头中心与缩放比例；其保存失败不触发常驻「未保存」标记，也不触发离开阻断确认，保持静默。仅画布实质内容修改（节点、连线、笔迹、标题、模式、色板、撤销/重做及未提交内联草稿）触发未保存态与离开确认。
2. **情绪板自动重试退避策略（C1）**：保存失败后按 `3s → 6s → 12s → 30s` 退避，30s 封顶持续重试；窗口隐藏时暂停，回到前台立即重试一次；自动重试失败不重复弹 Toast，只刷新常驻「未保存」标记；用户点击「重试」立即执行。
3. **R2 恢复页架构选型**：采用 **Tauri 最小恢复态 + 无引擎 Fluent 2 恢复页**，并叠加 `lib.rs:785` `.build()` 自身失败时的 Win32 `MessageBoxW` 兜底（不采用纯 Win32 `TaskDialog` 弹窗循环）。桌面端恢复页按钮按父任务 D5 固定为「重试 / 打开所在位置 / 退出」。

---

## 跨端契约对照（C1–C6）

| 契约 | 跨端统一要求 | `design.md` 落地位置 |
| :--- | :--- | :--- |
| **C1** | 自动重试退避 `3s → 6s → 12s → 30s` 封顶；窗口隐藏暂停、回到前台立即重试；自动重试失败不重复弹 Toast，只刷新常驻「未保存」标记；手动「重试」立即执行 | [`design.md`](./design.md) §1.1（保存失败分支与定时器控制）、§1.3（顶栏「未保存」芯片与手动重试） |
| **C2** | 仅改变视口（平移、缩放）的保存失败不触发「未保存」标记与离开确认，保持静默 | [`design.md`](./design.md) §1.1（`persistViewportQuietly` 静默边界） |
| **C3** | 离开有未保存内容的情绪板前先同步尝试保存一次；成功直接离开，仍失败才弹 D2 三选一确认 | [`design.md`](./design.md) §1.2（`requestGuardedLeave` 流程与全路径表）、§1.3（`MoodboardUnsavedGuardModal`） |
| **C4** | Rust 返回 `PermanentDeleteResult { deleted_ids, deleted_count, skipped_non_trashed_ids, skipped_non_trashed_count, not_found_count }`；只清理实际删除项的磁盘文件、自定义排序和缓存 | [`design.md`](./design.md) §3.1（`PermanentDeleteResult`、`PermanentDeleteScope`、`engine.rs:2733` 按 `deleted_ids` 清理磁盘）、§3.3（前端按 `deletedIds` 清理排序与缓存） |
| **C5** | 彻底删除 Toast 精确文案：全部成功「已彻底删除 N 项素材」；部分跳过「已彻底删除 N 项素材，M 项已不在回收站，未删除」；全部跳过（warning）「所选素材已不在回收站，未删除」 | [`design.md`](./design.md) §3.3（`permanentlyDeleteAssets` Toast 分支） |
| **C6** | 恢复页标题「无法打开素材库」、平实中文原因、可展开「技术详情」、等宽只读路径；桌面端按钮保持「重试 / 打开所在位置 / 退出」（D5） | [`design.md`](./design.md) §2.3（`StartupFailureInfo` 与 `<LibraryRecoveryView />`） |
