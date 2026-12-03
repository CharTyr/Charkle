# 技术设计 — Windows 数据安全（R1 · R2 · R4）

> **权威规范**：[Windows 客户端规范](../../spec/windows/index.md) · [Windows Fluent 2 设计规范](../../spec/windows/fluent2-design-system.md) · [跨端共享契约](../../spec/cross-platform/index.md) · [跨层思考指南](../../spec/guides/cross-layer-thinking-guide.md) · [`windows/AGENTS.md`](../../../windows/AGENTS.md)  
> **父任务需求与锁定契约**：[父任务 PRD](../12-03-cross-platform-data-safety-failure-states/prd.md)（D1–D5 · C1–C6） · [本任务 PRD](./prd.md)（交接说明与已定决策）

---

## 1. R1 — 情绪板保存失败不丢稿与全路径离开阻断

### 1.1 状态机与基线一致性（`windows/ui/src/stores/moodboardStore.ts`）

#### 问题根因
1. `persistBoardImmediately`（`:381-398`）在发出 `saveBoard(doc, base)` 前即清空 `pendingSave = null`。
2. `enqueueBoardSave`（`:346-365`）失败后仅弹 Toast 返回 `false`，最新内存文档与最后已落盘基线 `base` 脱离追踪。
3. `openBoard`（`:615-655`）、`createBoard`（`:657-662`）、`curateMoodboard`（`:947-972`）调用 `flushPendingBoardSaves()` 后忽略成败，直接覆盖 `activeBoard`。

#### 持久状态模型
在 `MoodboardState` 中新增只读响应式状态（模块内保留序列化句柄与定时器）：

```ts
export type MoodboardSaveStatus = 'saved' | 'dirty' | 'saving' | 'failed';

export type MoodboardLeaveRequest =
  | { kind: 'destination'; destination: SidebarDestination; opts?: SetDestinationOptions }
  | { kind: 'openBoard'; boardId: string }
  | { kind: 'createBoard'; action: () => Promise<void> }
  | { kind: 'curateBoard'; action: () => Promise<void> }
  | { kind: 'hostExit'; exitKind: 'windowClose' | 'minimalMode' | 'appQuit' }
  | { kind: 'updaterQuit'; action: () => Promise<void> };
```

核心不变量（按 `activeBoard.id` 维护，不做跨板草稿池，严格符合 D2）：
- `lastPersistedDoc: MoodboardDocument | null`：最近一次确认落盘的基准文档（在 `openBoard` / `createBoard` / `curateMoodboard` 成功加载时初始化；仅当 `saveBoard` 成功返回时推进）。
- `editRevision: number`（递增版本号）与 `persistedRevision: number`：每次实质内容变更（`mutateActiveBoard`、`undo`、`redo`、`renameBoard` 对当前板修改）递增 `editRevision`。
- `saveStatus: MoodboardSaveStatus`：
  - `editRevision === persistedRevision` → `'saved'`
  - 处于 220ms 防抖等待 → `'dirty'`
  - RPC 进行中 → `'saving'`（额外维护 `isRetryingAfterFailure: boolean`，普通防抖保存保持静默无闪烁，仅失败态重试时显示「正在重试保存…」）
  - RPC 失败且 `editRevision > persistedRevision` → `'failed'`
- `saveError: string | null`：最近一次失败的可读原因，保存成功后清零。
- `hasUnsavedChanges` 计算条件：`activeBoard !== null && editRevision > persistedRevision`。
- **视口变更静默边界（C2）**：`persistViewportQuietly`（`moodboardStore.ts:441`）仅保存画布镜头平移与缩放，**不递增 `editRevision`**；其保存失败保持静默，不置 `saveStatus = 'failed'`、不显示「未保存」标记，也不触发离开确认。

#### 并发增量基线（`base`）不漂移算法
Rust 侧 `save_board_edit_locally`（`windows/crates/charkle-core/src/db/library_db.rs:3638-3658`）依赖 `BoardChanges::diff(board, Some(base))` 保留并发外部追加：
1. 发起一次保存尝试时，快照 `attemptRev = editRevision`、`attemptDoc = activeBoard`（合并 `latestViewportOverride`）与 `attemptBase = lastPersistedDoc ?? activeBoard`。
2. **保存成功**：
   - `persistedRevision = Math.max(persistedRevision, attemptRev)`；
   - `lastPersistedDoc = attemptDoc`（若无后续编辑且 `editRevision === attemptRev`，则更新为后端返回的 `saved` 文档并刷新 `boards` 摘要；若期间有新编辑 `editRevision > attemptRev`，以 `attemptDoc` 为新基线立即续跑下一次序列化保存，确保两次增量 diff 连续且不覆盖并发外部追加）；
   - 当 `editRevision === persistedRevision` 时：置 `saveStatus = 'saved'`、`saveError = null`、清除自动重试定时器、向宿主同步 `set_moodboard_dirty(false)`。
3. **保存失败（严格对齐 C1）**：
   - **绝不推进 `persistedRevision` 与 `lastPersistedDoc`**，**绝不清空内存 `activeBoard`**；
   - 置 `saveStatus = 'failed'`、`saveError = formatSaveError(err)`；
   - 自动重试失败**绝不重复弹 Toast**，仅静默刷新常驻「未保存」标记与 `saveError` 详情；用户点击「重试」立即执行一次保存；
   - 调度单实例自动重试定时器（退避序列 `3s → 6s → 12s → 30s` 封顶持续重试）；`document.visibilityState === 'hidden'` 时暂停定时，切回 `visible`（回到前台）时若仍为 `'failed'` 立即重试一次（满足 `< 1%` 空闲 CPU 红线；`saveStatus === 'saved'` 时零定时器）。
4. **放弃修改（`discardUnsavedChanges`）**：
   - 清除防抖与自动重试定时器，取消在途重试意愿，将 `editRevision = persistedRevision`、`saveStatus = 'saved'`、`saveError = null`，通知宿主 `set_moodboard_dirty(false)`；若后续动作留在列表或切换他板，直接放行，不再写回脏数据。
5. **内联草稿提交钩子**：
   - `MoodboardStudioView`（`:877-927`、`:2619-2634`）在挂载时向 `moodboardStore` 注册 `registerActiveDraftCommitter(() => { commitTitleDraft(); commitGroupTitleDraft(); commitNoteDraft(); commitCropDraft(); })`，卸载时注销。所有离开检查与宿主退出检查在 `flushPendingSaves()` 之前先同步调用该钩子，确保正在输入的标题/便签/分组名/裁剪框不会漏存。

### 1.2 全部离开与退出路径清单及统一拦截

| 类别 | 具体入口（已核验锚点） | 拦截层与行为 |
| :--- | :--- | :--- |
| **离开工作室 / 返回列表** | `MoodboardStudioView.tsx:2613`（顶栏返回）、`Titlebar.tsx:235`（融合顶栏面包屑）、`MoodboardStudioView.tsx:2395`（色板搜色）、`:2468`（在素材库中定位）、`CandidatePoolPanel.tsx:402`、`WorkspaceSearch.tsx:20`（顶栏输入搜索跳库） | 统一经由 `coordinatorStore.setDestination` 守卫（见下） |
| **切板 / 建板 / 策展** | `SidebarView.tsx:595-597`、`MoodboardsHome.tsx:167/:226/:303-304/:387`、`JumpAnywhereModal.tsx:312-351`、`InspectorView.tsx:1741/:1748/:4883-4884`、`moodboardStore.ts:615/:657/:947`、`OriginalDownloadActivityPanel.tsx:341`、`materialPackageImport.ts:55` | 双层守卫：`setDestination` 拦截导航，且 `openBoard`/`createBoard`/`curateMoodboard` 在未清脏前拒绝替换 `activeBoard` |
| **外部文件拖入侧栏当前板** | `App.tsx:414`（拖放文件至侧栏中恰好是当前 `activeBoard` 的条目后调用 `openBoard(target.id)`） | 若 `activeBoard.id === target.id && hasUnsavedChanges`：不直接 `openBoard` 覆盖内存画布，改为将新导入素材通过 `addAssetNodeAt` 追加进当前内存画布并触发保存 |
| **深链 / 悬浮窗回主窗跳转** | `App.tsx:669/:685/:693/:696-697`（`onMainOpenAsset`、`onDeepLinkNavigate`） | 同样经过 `setDestination` 守卫；若需阻断则前置确认框，待保存成功或用户放弃后再执行目标跳转 |
| **关闭主窗口（X / `Alt+F4`）** | `WindowCaptionControls.tsx:178` → `commands/window.rs:145` → `desktop.rs:539-559`（`WindowEvent::CloseRequested`） | Rust 检查 `AppState.moodboard_dirty`；为真时 `api.prevent_close()`、聚焦主窗并发送 `app:request-leave-check`（`windowClose` 或 `minimalMode`） |
| **进入极简后台模式（销毁主窗）** | `desktop.rs:547-549`（关闭自动极简）、`desktop.rs:2189-2191`（`tray:minimal`）、`SettingsPanesCaptureSystem.tsx:370` → `commands/native.rs:465`（`set_minimal_mode`） | `enter_minimal_mode_session`（`desktop.rs:620`）会调用 `main_win.destroy()` 导致画布丢失；`moodboard_dirty` 为真时先拦截并唤起主窗发 `app:request-leave-check`（`minimalMode`），严禁静默销毁 |
| **托盘退出应用** | `desktop.rs:2217-2221`（`tray:quit` 当前直接 `app_handle.exit(0)`） | 若主窗存在且 `moodboard_dirty` 为真，改为 `show_or_focus_main_window` 并发送 `app:request-leave-check`（`appQuit`）；若主窗已销毁（已处于极简模式无画布），直接 `exit(0)` |
| **悬浮窗入口** | `TopEdgeDropShelf.tsx:1691/:1972`（已核验当前无独立退出按钮，仅有恢复/打开主窗） | 无需新增退出按钮；若后续新增退出入口，须统一复用 `request_app_quit` 宿主函数 |
| **应用内更新安装重启** | `commands/updater.rs:408-423`（`install_and_relaunch_update` 触发 `exit(0)`） | `AppUpdateModal` 发起安装前走同一 `requestLeaveActiveBoard` 守卫，保存成功或放弃修改后再启动安装程序 |
| **删除当前板（豁免）** | `moodboardStore.ts:767-815`（`deleteBoard`） | 用户已显式确认删除整板，直接清理该板脏状态与定时器后执行删除 |

#### 跨层导航与宿主协作细节
1. **前端统一守卫入口**：
   - 在 `coordinatorStore.setDestination(dest, opts)`（`coordinatorStore.ts:1278`）顶部检测：若当前 `s.destination.type === 'moodboard'`、目标 `dest` 实际离开当前板，且 `useMoodboardStore.getState().hasUnsavedChangesFor(s.destination.id)` 为真（且非 `opts?.bypassUnsavedGuard`）：
     - 立即拦截，**不修改 `destination`**，不卸载 `MoodboardStudioView`；
     - 委派给 `useMoodboardStore.getState().requestGuardedLeave({ kind: 'destination', destination: dest, opts })`。
   - 同步修正 `SidebarView.tsx:595-597`、`InspectorView.tsx:4883-4884`、`JumpAnywhereModal.tsx:342-343`、`App.tsx:696-697`：切换他板时统一仅调 `setDestination({ type: 'moodboard', id })`（由 `MoodboardsHome.tsx:163-170` 统一打开目标板），避免在 `setDestination` 被拦截后紧接着的 `openBoard(otherId)` 绕过守卫；同时 `openBoard` 自身也增加兜底检查（若存在其他板的未保存脏状态且非内部放行调用，转交守卫而不覆盖 `activeBoard`）。
   - **`requestGuardedLeave` 统一执行流（C3 / D2）**：
     1. 内建单活去重：若正在尝试保存或已弹出确认框，更新/合并挂起请求而不叠加多个弹窗；
     2. 先同步执行内联草稿提交钩子，再立即尝试保存一次（`flushPendingSaves()`）；
     3. **若保存成功**：直接放行并继续原定导航/切板/退出动作，**不弹确认框**；
     4. **仅当保存仍失败**：阻断离开，弹出 `MoodboardUnsavedGuardModal`（`「重试保存 / 放弃修改 / 留在此处」`）。
2. **Rust ↔ WebView 退出协商协议**：
   - `AppState` 新增 `pub moodboard_dirty: Arc<AtomicBool>` 与 `pub allow_unsaved_exit: Arc<AtomicBool>`。
   - 新增 Tauri 命令（仅在正常态 `AppState` 存在时可用）：
     - `set_moodboard_dirty(state: State<'_, AppState>, dirty: bool)`：前端仅在 `dirty` 布尔值翻转时调用一次（低频零开销）；当 `moodboard_dirty == false` 时关闭窗口与退出 0ms 直通。
     - `complete_guarded_exit(app: AppHandle, state: State<'_, AppState>, kind: GuardedExitKind)`：前端在保存成功或用户点击「放弃修改」后调用，重置 `moodboard_dirty = false`、置位 `allow_unsaved_exit = true`，再按 `kind` 执行对应关闭/极简/退出动作。
     - `ack_leave_check(state: State<'_, AppState>, nonce: u64)`：前端收到 `app:request-leave-check` 后立即回执；若 Rust 发出事件后 2 秒内未收到回执（极端情况下 WebView2 进程假死），防死锁兜底允许再次触发退出。

### 1.3 Fluent 2 界面设计（对齐 `fluent2-design-system.md`）

1. **画布常驻「未保存」指示器**（嵌入 `MoodboardStudioView.tsx:2605-2732` 48px 工作室顶栏，位于右侧撤销按钮左侧）：
   - `saveStatus === 'saved'`（及常规静默 220ms 防抖态）：不占位显示，画布保持 90–95% 中性克制。
   - `saveStatus === 'failed'`：常驻语义琥珀警示芯片（`data-testid="moodboard-unsaved-indicator"`，`role="status"`，`aria-live="polite"`）：
     - 样式：圆角 `var(--win-radius-control)`（`4px`），`1px` 细描边，语义警示浅底（Light 暖琥珀微底 + 深琥珀字，Dark 柔和琥珀透底 + 亮琥珀字，在 `solidFallback` 与 `prefers-reduced-transparency: reduce` 下自动保持高对比实色，严禁紫罗兰色值）。
     - 内容：警示图标（`@fluentui/react-icons` `Warning16Regular`）+ `未保存`（`12px / 500`）+ 内嵌紧凑 `重试` 按钮（`Button variant="subtle" size="xs"`，点击调 `retrySaveNow()`）；悬停 `Tooltip` 展示 `saveError` 详情与自动重试状态。
   - `saveStatus === 'saving' && isRetryingAfterFailure`：芯片平滑切换为 `正在重试保存…` 并禁用重试按钮防止连点。
2. **阻断式离开确认弹窗**（`MoodboardUnsavedGuardModal`，挂载在 `App.tsx` 根层，`ModalShell width="sm" closeOnBackdrop={false} zIndexBase={220}`）：
   - 标题：`当前情绪板尚未保存`
   - 正文：`「{boardTitle}」的最新修改未能写入素材库。离开后将丢失这些未保存的修改。` + 次级单行/折叠错误原因说明（`text-[12px] text-[var(--text-secondary)]`）。
   - 底栏（严格按 D2 三个选项，WinUI 3 `ContentDialog` 布局）：
     - 左侧危险操作：`Button variant="danger"` → **`放弃修改`**
     - 右侧次按钮：`Button variant="standard"` → **`留在此处`**（绑定 `Esc` 与弹窗关闭）
     - 右侧主按钮：`Button variant="accent"` → **`重试保存`**（重试中显示加载态，成功即关闭弹窗并续行挂起动作；失败则保留弹窗并更新错误说明）

---

## 2. R2 — 启动失败阻断式恢复页与后台服务隔离

### 2.1 启动失败面全景（已核验）
`windows/src-tauri/src/lib.rs:213-240` 中任意一步均可能因只读权限、磁盘损坏、SQLite 锁冲突、高版本 schema 或同名文件占位失败：
1. `std::fs::create_dir_all(&data_dir)`（`:215`）
2. `LibraryDatabase::open(&data_dir.join("Library.sqlite3"))`（`:218-221`；含 `PRAGMA journal_mode = WAL`、`BEGIN IMMEDIATE`、`version > SCHEMA_VERSION` 校验，见 `library_db.rs:163-220`）
3. `MediaPipeline::with_shell_thumbnail_provider(&data_dir, shell_thumbs)`（`:224-228`；含创建 `Originals`/`Thumbnails`/`Previews`/`ClipThumbnails`/`Staging` 五个子目录，见 `pipeline.rs:141-160`）

当前 `.setup` 返回 `Err` 后由 `lib.rs:785` `.expect(...)` 直接 panic；在 Release 构建 `windows_subsystem = "windows"`（`main.rs:1`）下表现为用户双击后无声闪退。

### 2.2 已定架构选型（含备选对比）

| 评估维度 | 备选方案 1：启动 Tauri 前原生 Win32 `TaskDialogIndirect` / `MessageBoxW` 循环 | 已定方案 2：Tauri 最小恢复态启动 + 无引擎 Fluent 2 恢复路由（配 `.build()` 失败 `MessageBoxW` 兜底） |
| :--- | :--- | :--- |
| **隔离强度** | 天然强隔离（Tauri 尚未构建，零 WebView 与后台服务） | **同等强隔离**：失败时不 `app.manage(AppState)`，所有后台子系统不创建、不注册；所有业务 IPC 依赖 `State<'_, AppState>` 在类型层被拒绝 |
| **路径权威性与单实例** | **劣势**：`resolve_data_dir(app)` 依赖 `app.path().app_data_dir()`（`%APPDATA%\app.charkle.windows`），手写前置解析有漂移风险；且 `single_instance` 尚未生效，恢复期间再次双击会叠加多个进程与弹窗 | **优势**：复用唯一 `resolve_data_dir(app)` 与 `tauri_plugin_single_instance`，恢复态再次双击直接聚焦恢复窗，杜绝双实例竞争 |
| **视觉与跨端一致性（D1 / D5 / C6）** | **劣势**：旧版 Win32 对话框不支持暗色模式/Mica Alt；若缺 ComCtl32 v6 manifest 将退回 `MessageBoxW` 且无法自定义三个中文按钮，与四端「恢复页」体验割裂 | **优势**：完整复用 Win11 Mica Alt / 暗色模式 / Fluent 2 排版与标题栏三键，严格贴合 D1「阻断式恢复页」与 C6 跨端文案契约 |
| **重试切换主界面（AC3）** | 重试成功后跳出循环继续 `Builder::build`，可行但切换有二次冷启动窗口闪烁 | `retry_open_library` 成功后同窗就地热切换挂载 `<App />`，无进程重启、无闪烁 |
| **可测试性** | 强依赖 Win32 `unsafe` 阻塞弹窗，前端 Vitest 与非 Windows 环境无法自动化测试 | Rust 启动状态机与重试逻辑可单测；前端 `<LibraryRecoveryView />` 可通过 Vitest + Testing Library 完整测试 |
| **WebView2 极端损坏兜底** | 不依赖 WebView2 | 将 `lib.rs:785` `.expect(...)` 改为捕获 `.build()` 错误并弹一次原生 `MessageBoxW` 即可覆盖极端 WebView2 损坏 |

**已定方案**：采用 **方案 2（Tauri 最小恢复态 + 无引擎 Fluent 2 阻断式恢复页）+ `.build()` 自身失败时的 Win32 `MessageBoxW` 兜底**。

### 2.3 恢复态核心架构与子系统隔离矩阵

#### Rust 侧状态分离（`windows/src-tauri/src/startup.rs` + `lib.rs`）
1. 新增始终注册的轻量状态 `StartupState`（独立于 `AppState`）：
   ```rust
   #[derive(Debug, Clone, Serialize)]
   #[serde(rename_all = "camelCase")]
   pub struct StartupFailureInfo {
       pub stage: String,            // "dataDir" | "database" | "mediaPipeline"
       pub reason_code: String,      // "readOnly" | "corrupted" | "schemaTooNew" | "locked" | "diskFull" | "ioError" | "unknown"
       pub title: String,            // 平实中文标题，如 "无法打开素材库"
       pub summary: String,          // 平实中文原因说明（不含堆栈）
       pub technical_detail: String, // 可折叠展示的原始错误摘要
       pub library_dir: String,      // 数据目录路径
       pub database_path: String,    // Library.sqlite3 完整路径
   }
   ```
   - `StartupState` 内部持 `data_dir: PathBuf`、`mode: Mutex<StartupMode>`（`Ready` / `Recovery(StartupFailureInfo)`）与 `retry_lock: Mutex<()>`（防止并发连点「重试」）。
2. 将 `lib.rs:215-575` 抽为幂等函数 `bootstrap_app_runtime(app: &AppHandle, data_dir: &Path) -> Result<(), StartupFailureInfo>`：
   - **严格顺序（全有或全无）**：
     1. `std::fs::create_dir_all(data_dir)`（失败归类 `stage = "dataDir"`）
     2. `LibraryDatabase::open(&data_dir.join("Library.sqlite3"))`（失败归类 `stage = "database"`，根据 `CoreError::Database` / `rusqlite::ErrorCode` / `io::ErrorKind` 映射友好中文原因）
     3. `MediaPipeline::with_shell_thumbnail_provider(data_dir, shell_thumbs)`（失败归类 `stage = "mediaPipeline"`；注意此处不提前启动任何后台任务，失败直接丢弃 `db` 释放文件句柄！）
     4. 仅当以上三步全部成功后，才构造 `LiveCharkleEngine`、`AppState`、`app.manage(AppState)` 并依次启动：事件桥、`originals_watcher`、自动同步、扩展桥/HTTP MCP、XHS 升级任务、Drop Shelf、系统托盘、全局快捷键、`deep_link` 监听。
   - **重入安全**：若恢复态点击「重试」成功，再一次性执行步骤 4，确保主窗口切换至 `<App />` 时全部桌面能力与正常冷启动完全一致。
3. **恢复态隔离矩阵（逐项验证零运行、零写入）**：

| 子系统 / 入口 | 恢复态下状态与防护手段 |
| :--- | :--- |
| **`AppState` 与全部业务 IPC 命令** | 未执行 `app.manage(AppState)`；所有接收 `State<'_, AppState>` 的命令（资产、文件夹、情绪板、同步、设置、原生采集等）均无法执行 |
| **系统托盘（`setup_system_tray`）** | 不调用、不创建托盘图标与菜单 |
| **顶部悬浮窗（`ensure_shelf_window` + `top_edge_monitor`）** | 不预热窗口、不启动顶部边缘监听线程 |
| **全局快捷键（`register_configured_hotkeys`）** | 不注册 `Alt+Shift+A/S/V` |
| **浏览器扩展桥 & Streamable HTTP MCP（`LocalExtensionBridgeServer`）** | 不创建、不监听 `127.0.0.1:41937..=41946` 或远程 HTTP MCP 端口 |
| **独立 stdio MCP（`charkle-cli.exe`）** | 独立进程启动即调 `LiveCharkleEngine::open(&data_dir)`（`charkle-cli/src/main.rs:153,:173`），同一套 `LibraryDatabase::open` + `MediaPipeline::new` 失败校验，直接打印错误至 stderr 并 `exit(1)`，不进入 MCP 循环、不写入任何数据 |
| **自动同步 / 静默同步 / 原件编辑监听 / 剪贴板监听 / CLI 唤醒监听** | 全部位于步骤 4，恢复态零线程、零定时、零网络请求 |
| **`charkle-media://` 协议（`lib.rs:152-212`）** | 将 `app.state::<AppState>()`（`:155,:167,:189,:203`）统一改为 `try_state::<AppState>()`；`None` 时一律返回 HTTP `503 Service Unavailable`，绝不 panic |
| **`tauri_plugin_single_instance`（`lib.rs:130-144`）与 `deep_link`** | 回调中检查 `app.try_state::<AppState>().is_none()`：处于恢复态时仅将 `"main"` 窗口 `unminimize/show/set_focus`，忽略所有 `charkle://` 深链动作，且 `show_or_focus_main_window` 不再假定 `AppState` 存在 |
| **窗口关闭（`desktop.rs:539-559`）** | `CloseRequested` 改为 `try_state::<AppState>()`；恢复态无 `AppState`，直接允许关闭并退出进程 |
| **极简兜底（`.build()` 失败，`lib.rs:784-785`）** | 替换 `.expect(...)` 为错误分支：写入 `crash.log`，在 Windows 下调用 Win32 `MessageBoxW`（`MB_OK | MB_ICONERROR`）展示失败信息后以非零码退出 |

#### 恢复态专用无引擎 IPC（4 个，依赖 `State<'_, StartupState>`）
- `get_startup_state`：返回 `{ mode: 'ready' } | { mode: 'recovery', failure: StartupFailureInfo }`。
- `retry_open_library`：加锁尝试 `bootstrap_app_runtime`；成功切换 `StartupMode::Ready` 并返回 `{ mode: 'ready' }`；失败更新最新 `StartupFailureInfo` 返回 `{ mode: 'recovery', failure }`（避免只读/占用已修复但新错误未刷新）。
- `open_library_location`：复用 `commands/media.rs` 的路径合法性校验与 `spawn_explorer_select`（`:144-152`）：若 `Library.sqlite3` 存在则 `explorer.exe /select,"<db_path>"`，否则若 `data_dir` 存在则直接打开 `data_dir`，否则向上找最近存在的父目录打开（支持在父目录权限出错时也能打开定位）。
- `quit_from_recovery`：调用 `app.exit(0)` 干净退出。

#### 前端恢复态引导（`windows/ui/src/main.tsx` + `LibraryRecoveryView.tsx`）
- `MainRoot`（`main.tsx:8-27`）在 Tauri 运行时先请求 `getTransport().getStartupState()`（非 Tauri / Vitest 默认 `InMemoryMockTransport` 直接返回 `{ mode: 'ready' }`，零影响现有 40+ 组 UI 单测！）：
  - `mode === 'recovery'`：仅渲染独立的 `<LibraryRecoveryView failure={...} onRecovered={...} />`，**完全不挂载 `<App />`、`useLibraryStore`、`useMoodboardStore` 或任何采集/同步事件监听**。
  - `LibraryRecoveryView` 外观遵循 Fluent 2 与跨端文案契约 C6 / D5：顶部 40px 透明拖拽栏 + `WindowCaptionControls`（支持正常拖动、缩放、最小化、关闭），主体居中卡片（`max-w-[520px]`、`--bg-elevated`、`--win-radius-dialog`、`1px` 细描边）展示：
    - 状态图标 + 标题（固定为 `无法打开素材库`）+ 平实中文失败原因正文；
    - 素材库位置只读等宽展示框（`"Cascadia Code", Consolas, monospace`，`overflow-wrap: anywhere`，附带一键复制路径图标）；
    - 可展开的「技术详情」（复用 `CharkleDisclosureGroup`，标题严格为 `技术详情`，展开后展示底层错误 `technical_detail`）；
    - 桌面端三个明确操作按钮（D5）：**「重试」**（`variant="accent"`，带 loading 状态）、**「打开所在位置」**（`variant="standard"`）、**「退出」**（`variant="subtle"`）。
  - 「重试」返回 `mode === 'ready'` 后，切换到正式 `<App />` 完成正常初始化。

---

## 3. R4 — 「彻底删除」核心层回收站守卫与 Windows UI 竞态修复

### 3.1 Rust 核心守卫设计（`charkle-types` + `charkle-core`，Windows & Android 共用）

#### 数据模型（`windows/crates/charkle-types/src/models/core.rs`，由 `charkle-core` 重导出）
复用既有 `crate::wire::swift_codec::upper_uuid_vec`（见 `core.rs:2464`），确保跨端 UUID 大写规范一致：

```rust
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PermanentDeleteResult {
    #[serde(default, with = "crate::wire::swift_codec::upper_uuid_vec")]
    pub deleted_ids: Vec<Uuid>,
    pub deleted_count: usize,
    #[serde(default, with = "crate::wire::swift_codec::upper_uuid_vec")]
    pub skipped_non_trashed_ids: Vec<Uuid>,
    pub skipped_non_trashed_count: usize,
    pub not_found_count: usize,
}
```

#### 数据库事务层（`windows/crates/charkle-core/src/db/library_db.rs:3533-3632`）
引入显式删除范围枚举（`pub(crate)` 或 `pub` 均仅由显式语义构造，禁止布尔参数误传）：

```rust
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PermanentDeleteScope {
    /// 面向用户的彻底删除 / 清空回收站：仅允许删除事务内 `is_trashed == true` 的记录。
    TrashedOnly,
    /// 智能去重（DuplicateDisposalMode::PermanentlyDelete）专用：允许删除未进回收站的重复项。
    AllowNonTrashedForDeduplication,
}
```

在 `permanently_delete_assets_locally_with_scope(..., scope: PermanentDeleteScope) -> CoreResult<PermanentDeleteResult>` 的 `BEGIN IMMEDIATE` 事务内：
1. 去重遍历 `ids`；
2. `let Some(asset) = Self::asset_by_id_conn(conn, id)? else { not_found_count += 1; continue; };`
3. **核心守卫检查（原子事务内二次核验）**：
   ```rust
   if scope == PermanentDeleteScope::TrashedOnly && !asset.is_trashed {
       skipped_non_trashed_ids.push(id);
       continue;
   }
   ```
4. 仅对通过校验的素材写入 `local.delete.asset.*` / `deleted.drive.*` / `deleted.content.*` / `deleted.md5.*` 防复活标记与 `SyncOperationChange::DeleteAsset` 墓碑操作，并记入 `deleted_ids`。
5. 既有 `permanently_delete_assets_locally` 签名可改为默认走 `PermanentDeleteScope::TrashedOnly` 并返回 `CoreResult<PermanentDeleteResult>`（防误用兜底）。

#### 引擎层磁盘文件清理修复（`windows/crates/charkle-core/src/engine.rs:2701-2741`）
- **公开用户路径（默认受守卫保护）**：
  `pub fn permanently_delete_assets(&self, ids: &[Uuid]) -> CoreResult<PermanentDeleteResult>`
  内部调用 `self.permanently_delete_assets_internal(ids, PermanentDeleteScope::TrashedOnly)`。
- **私有去重豁免路径（不向外部 crate 暴露）**：
  `fn permanently_delete_assets_for_dedup(&self, ids: &[Uuid]) -> CoreResult<PermanentDeleteResult>`
  仅由 `resolve_duplicate_groups`（`engine.rs:3032`）在 `disposal == DuplicateDisposalMode::PermanentlyDelete` 时调用，走 `PermanentDeleteScope::AllowNonTrashedForDeduplication`。
- **关键缺陷防回归（`engine.rs:2733-2739`）**：
  - 事务返回 `result` 后，构造 `let deleted_set: HashSet<Uuid> = result.deleted_ids.iter().copied().collect();`；
  - 仅在 `!deleted_set.is_empty()` 时调用 `self.media.remove_files_for_ids_with_names(&deleted_set, Some(&precomputed_names))`、`self.media.cleanup_deleted_media(&self.db)` 与 `self.emit(EngineEvent::LibraryChanged)`！
  - **严禁**再将入参全集 `unique_ids` 传入 `remove_files_for_ids_with_names`，避免被跳过的正常素材遭磁盘误删。

### 3.2 全量调用方核查与分类

| 调用方 | 代码位置（已核验） | 分类 | 改造动作 |
| :--- | :--- | :--- | :--- |
| Windows Tauri IPC | `windows/src-tauri/src/commands/assets.rs:193-202` | 用户彻底删除 / 清空回收站（**受守卫**） | 返回 `IpcResult<PermanentDeleteResult>`，前端如实消费 |
| Android UniFFI | `android/rust/charkle-android-ffi/src/lib.rs:601-608`（依赖 `../../../windows/crates/charkle-core`） | 用户彻底删除 / 清空回收站（**受守卫**） | `self.engine.permanently_delete_assets(&ids)?;` 保持源码零破坏兼容并自动继承守卫；不给 `PermanentDeleteResult` 加 `#[must_use]` 避免触发 Android crate 告警。后续 Android 子任务可按需扩展 FFI 返回结果 |
| 智能去重永久删除 | `windows/crates/charkle-core/src/engine.rs:3030-3032`、`library_db.rs:3949-3974` | 显式去重处置（**豁免，D3**） | 改为调用私有 `permanently_delete_assets_for_dedup(&permanent_delete_ids)` |
| Pure MCP v2 (`charkle-cli` & HTTP MCP) | `windows/crates/charkle-core/src/agent/service.rs:3166, :4333-4336, :4479` | **无永久删除入口**（仅软删 `is_trashed: true` 与 `MoveToTrash`） | 保持不变（满足 `cross-platform/index.md` §3 安全红线） |
| 浏览器扩展桥 | `windows/crates/charkle-core/src/bridge.rs:1354, :3897` | **无永久删除入口**（仅软删） | 保持不变 |
| 云同步远端墓碑应用与上传竞态补偿 | `windows/crates/charkle-core/src/db/library_db.rs:4487-4544`（`apply_op_conn`）、`:3076-3086`（`bind_uploaded_asset_with_rename_tx`）、`sync/engine.rs:1361-1405` | **跨端同步墓碑收敛（不经过用户守卫）** | 保持不变；远端合法 `DeleteAsset` 墓碑必须无论本地 `is_trashed` 状态直接收敛，防止死灰复燃 |
| 既有 Rust 集成测试（同步 / 副后端 / 视频片段） | `sync_engine_tests.rs:250,:813,:972,:1229,:1282`、`audit_sync_and_clips_regression_tests.rs:106,:194,:824`、`video_clip_annotations_tests.rs:198` | 测试夹具（当前对非回收站素材直接调 `permanently_delete_assets`） | 更新这 8 处测试夹具：在调用 `permanently_delete_assets` 前先用 `update_assets(is_trashed: Some(true))` 移入回收站，确保测试反映真实用户路径且全套保持绿灯 |

### 3.3 Windows UI 竞态修复与前后端联防

#### 1. `libraryStore` 目的地一致性追踪（`windows/ui/src/stores/libraryStore.ts`）
- 导出唯一键函数 `getDestinationKey(dest: SidebarDestination): string`（与 `GalleryView.tsx:135-143` 统一，消除键格式漂移）。
- 在 `LibraryState` 中新增：
  - `assetsDestinationKey: string | null`（初始 `null`）
  - `refreshingAssets: boolean`（初始 `false`）
- 在 `refreshAssets(destination)`（`:1090-1128`）：
  - 开始查询时：置 `refreshingAssets: true`；若 `destination.type === 'trash'` 且当前 `assetsDestinationKey !== 'trash'`，立即清空旧 `assets`（或由 `GalleryView` 按 `assetsMatchDestination` 彻底屏蔽旧列表与操作栏），杜绝回收站视图闪烁上一文件夹的正常图片。
  - 查询成功且 `seq === fetchSeq`：原子写入 `{ assets: fetched, assetsDestinationKey: getDestinationKey(destination), loading: false, refreshingAssets: false }`。
  - 查询失败且 `seq === fetchSeq`：仅置 `{ loading: false, refreshingAssets: false, error }`，**不更新 `assetsDestinationKey`**。
- 在 `permanentlyDeleteAssets(ids, destination)`（`:1341-1381`）：
  - 乐观移除仅过滤 `a.isTrashed === true` 的目标项，绝不乐观隐藏非回收站素材；
  - 读取 `const result = await getTransport().permanentlyDeleteAssets(ids)`（`CharkleTransport`、`TauriTransport` 与 `InMemoryMockTransport` 同步返回 `PermanentDeleteResult`，且 `InMemoryMockTransport` 镜像实现 `a.isTrashed` 校验）；
  - 仅按 `result.deletedIds` 清理 `customAssetOrder` 与 `cardFrameOverrides`；
  - Toast 诚实汇报（严格对齐跨端文案契约 C5）：
    - `deletedCount > 0 && skippedNonTrashedCount === 0`：`已彻底删除 ${deletedCount} 项素材`（`success`）
    - `deletedCount > 0 && skippedNonTrashedCount > 0`：`已彻底删除 ${deletedCount} 项素材，${skippedNonTrashedCount} 项已不在回收站，未删除`（`warning`）
    - `deletedCount === 0 && skippedNonTrashedCount > 0`：`所选素材已不在回收站，未删除`（`warning`）

#### 2. `GalleryView` / `SidebarView` / `App.tsx` 与其余彻底删除入口收敛
- **`GalleryView.tsx:301-304`, `:452-479`, `:499-539`, `:647-676`**：
  - `const assetsMatchDestination = assetsDestinationKey === destinationTransitionKey;`
  - `const trashedViewAssets = useMemo(() => (isTrash && assetsMatchDestination ? assets.filter((a) => a.isTrashed) : []), [isTrash, assetsMatchDestination, assets]);`
  - 当 `isTrash && !assetsMatchDestination` 时：不渲染上一视图卡片（渲染中性加载/占位舞台），且回收站操作条（`trash-action-bar`）不激活或按钮严格 `disabled`（`:510` 全部放回原处、`:529` 清空回收站…）。
  - `:532` 清空回收站点击时仅采集 `trashedViewAssets.map((a) => a.id)`（双重守卫：`assetsMatchDestination && a.isTrashed`）；且监听 `destination.type !== 'trash'` 自动重置 `emptyTrashIds = null`。
- **`App.tsx:1182-1219` & `:1633-1661`**：
  - `Ctrl+A`（`:1184`）：若 `lib.assetsDestinationKey !== getDestinationKey(coord.destination)` 则直接忽略，防止切入回收站瞬间全选上一视图素材。
  - `Delete` / `Backspace`（`:1209-1210`）：在回收站视图下要求 `lib.assetsDestinationKey === getDestinationKey(coord.destination)`，并按当前已知资产表过滤出 `isTrashed === true` 的 ID 子集后才打开 `setPendingTrashDeleteIds(trashedIds)`。
- **`SidebarView.tsx:1044-1050` & `:2241-2247`**：
  - 已从 `allAssets.filter((a) => a.isTrashed).map((a) => a.id)` 收集 ID（不读取视图级 `assets`）；补充 `disabled={trashCount === 0 || !bootstrapped}`，避免初始化未完成时误点。
- **其余上下文彻底删除入口**：
  - `GalleryAssetContextMenu.tsx:150`：`isTrashContext` 改为 `Boolean(asset.isTrashed)`（不再仅凭 `destination.type === 'trash'` 误判非回收站卡片）。
  - `CompactIndexGalleryView.tsx:659`：仅当目标素材满足 `isTrashed === true` 时才进入彻底删除弹窗。
  - `BatchActionPill.tsx:125` 与 `InspectorView.tsx:4811`：`isTrashSelection` 改为 `selectedAssets.length > 0 && selectedAssets.every((a) => a.isTrashed)`（不再用 `destination.type === 'trash' || ...` 兜底）。

---

## 4. 测试策略（映射 AC1 / AC1b / AC3 / AC6 / AC7 / AC8）

### 4.1 Rust 核心与 Tauri 宿主测试
1. **`windows/crates/charkle-core/tests/integration/engine_deletion_board_tests.rs`**（AC6）：
   - `permanently_delete_assets_skips_non_trashed_assets_and_preserves_media_files`：对未进回收站的正常素材调用 `engine.permanently_delete_assets(&[active_id])`，断言 `deleted_count == 0`、`skipped_non_trashed_count == 1`、`skipped_non_trashed_ids == vec![active_id]`、DB 记录仍在、非 tombstone、FTS 可检索、`board_assets` 仍在、磁盘原件与缩略图文件仍存在。
   - `permanently_delete_assets_mixed_batch_deletes_only_trashed_and_skips_active`：混合 `[trashed_a, active_b, trashed_c, missing_d]`，断言 `deleted_count == 2`、`skipped_non_trashed_count == 1`、`not_found_count == 1`；仅 `trashed_a`/`trashed_c` 被删除并清理磁盘文件，`active_b` 及其原件/缩略图完好无损。
   - `resolve_duplicate_groups_permanently_delete_still_removes_non_trashed_duplicates`：显式验证去重 `DuplicateDisposalMode::PermanentlyDelete` 在新守卫下仍能直接永久删除非回收站重复项（同时保持 `engine.rs:9509` 既有去重测试绿灯）。
2. **既有同步 / 视频片段测试适配**（AC6 / AC8）：
   - 更新 `sync_engine_tests.rs`（5 处）、`audit_sync_and_clips_regression_tests.rs`（3 处）、`video_clip_annotations_tests.rs`（1 处），在 `permanently_delete_assets` 前先移入回收站，保持全量同步墓碑与防复活测试通过。
3. **`windows/src-tauri` 单元测试**（AC3）：
   - 测试 `StartupFailureInfo` 对只读 DB / 损坏文件 / schema 过高 / `MediaPipeline` 子目录被普通文件占用 4 种失败场景的中文分类与路径报告。
   - 测试 `bootstrap_core_for_recovery_test`：先注入只读/阻塞条件验证进入 `Recovery` 模式；移除障碍后调用重试逻辑成功打开库并切入 `Ready` 模式。
4. **Android FFI 源码兼容校验**（AC8）：
   - 验证 `android/rust/charkle-android-ffi` 在不修改其 Cargo workspace 成员的情况下通过 `cargo check`。

### 4.2 Windows UI 回归测试（Vitest + jsdom + Testing Library）
运行器确认：`windows/ui/vite.config.ts:25-33`（`vitest`、`jsdom`、匹配 `src/**/*.test.{ts,tsx}`），命令见 `windows/ui/package.json:10-11`。新增专用回归测试文件 `windows/ui/src/__tests__/windows-data-safety.test.tsx`：
1. **R1 保存失败、自动重试与视口静默（AC1 · C1 / C2）**：
   - Mock `saveBoard` 首次抛错 → 断言 `activeBoard` 保留最新编辑、`saveStatus === 'failed'`、顶栏常驻渲染 `moodboard-unsaved-indicator`（含「未保存」与「重试」）；
   - 验证自动重试遵循 `3s → 6s → 12s → 30s` 退避且失败时不重复弹 Toast；`visibilityState = 'hidden'` 时暂停定时、切回 `'visible'` 立即重试一次；手动点击「重试」或自动重试成功后指示器消失且持久化内容为最新编辑（含失败期间继续编辑产生的增量不丢失、并发外部追加保留）；
   - 验证纯视口平移/缩放（`persistViewportQuietly`）保存失败不触发「未保存」标记，也不触发离开确认（C2）。
2. **R1 全路径离开先存再确认（AC1b · C3 / D2）**：
   - 有未保存修改且离开时首次 `flushPendingSaves` 恢复成功 → 断言直接放行离开且**不弹确认框**（C3）；
   - 保存持续失败时，分别触发：点顶栏返回列表、切到另一块情绪板、切到侧栏文件夹、触发宿主 `app:request-leave-check`（`windowClose` / `minimalMode` / `appQuit`）→ 均先尝试保存一次并在失败后弹出「重试保存 / 放弃修改 / 留在此处」；
   - 选「留在此处」：停留在当前板、编辑完好、未调 `completeGuardedExit`；
   - 选「重试保存」（Mock 恢复成功）：保存落盘、弹窗关闭并自动完成原定切板或退出；
   - 选「放弃修改」：丢弃脏状态并执行原定导航或 `completeGuardedExit`。
3. **R2 阻断式恢复页（AC3 · C6 / D5）**：
   - Mock `getStartupState` 返回 `recovery` → 断言渲染 `<LibraryRecoveryView />` 显示标题「无法打开素材库」、中文原因、等宽只读素材库路径、可展开「技术详情」与「重试 / 打开所在位置 / 退出」按钮，且主界面未挂载、`fetchAssets`/`bootstrap` 零调用；
   - 点击「打开所在位置」调用 `openLibraryLocation`；点击「退出」调用 `quitFromRecovery`；
   - 模拟首次「重试」仍失败（刷新错误文案）、第二次「重试」成功返回 `ready` → 顺利切换挂载主界面。
4. **R4 回收站视图切换竞态与 C5 文案（AC7 · C4 / C5）**：
   - 初始位于普通文件夹（含正常素材 A、B），模拟 `fetchAssets({ onlyTrashed: true })` 延迟挂起；
   - 切换到回收站 → 断言查询返回前不渲染 A/B、回收站操作栏不可用；即使触发 `Ctrl+A` + `Delete` 也不会将 A/B 加入 `pendingTrashDeleteIds`；
   - 查询返回真实回收站素材 T1 后，操作栏可用且点击「清空回收站…」仅包含 `[T1]`；验证全部成功、部分跳过与全部跳过三种返回下 Toast 严格匹配 C5 文案。
