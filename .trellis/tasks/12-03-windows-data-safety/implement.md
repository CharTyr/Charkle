# 实施计划 — Windows 数据安全（R1 · R2 · R4）

> **交接实施指引**：本任务所有产品/架构决策与跨端契约（C1–C6）均已锁定，见 [`prd.md`](./prd.md)（含交接说明、已定决策与 C1–C6 对照表）与 [`design.md`](./design.md)。阶段 1 改动共享 Rust 核心 `windows/crates/charkle-core`，**须先合入**，再由 Android 子任务 [`12-03-android-data-safety`](../12-03-android-data-safety/prd.md) 接入 FFI 返回结果。

---

## 执行步骤（按依赖顺序）

### 阶段 1：Rust 核心 R4 回收站守卫（`charkle-types` + `charkle-core`，Android 共用）
- [ ] **1.1 定义返回模型**：在 `windows/crates/charkle-types/src/models/core.rs` 新增 `PermanentDeleteResult`（使用 `upper_uuid_vec` 序列化，不加 `#[must_use]` 以保持 Android FFI 源码兼容），确认 `charkle-core` 重导出。
- [ ] **1.2 数据库事务层守卫**：更新 `windows/crates/charkle-core/src/db/library_db.rs:3533-3632`，新增 `PermanentDeleteScope`（`TrashedOnly` / `AllowNonTrashedForDeduplication`）与 `permanently_delete_assets_locally_with_scope`，在 `BEGIN IMMEDIATE` 事务内核验 `asset.is_trashed` 并准确统计 `deleted_ids`、`skipped_non_trashed_ids` 与 `not_found_count`。
- [ ] **1.3 引擎层隔离与磁盘清理收口**：更新 `windows/crates/charkle-core/src/engine.rs:2701-2741` 与 `:3030-3032`：
  - 公开 `permanently_delete_assets` 默认走 `TrashedOnly` 并返回 `CoreResult<PermanentDeleteResult>`；
  - 磁盘媒体文件删除（`remove_files_for_ids_with_names`）严格仅传入 `result.deleted_ids` 集合，严禁传入原始 `unique_ids`；
  - 私有 `permanently_delete_assets_for_dedup` 专供 `resolve_duplicate_groups`（`PermanentlyDelete`）使用。
- [ ] **1.4 核心与回归测试**：
  - 在 `windows/crates/charkle-core/tests/integration/engine_deletion_board_tests.rs` 新增非回收站跳过、混合批次、磁盘文件保留及去重豁免回归测试；
  - 适配 `sync_engine_tests.rs`（`:250,:813,:972,:1229,:1282`）、`audit_sync_and_clips_regression_tests.rs`（`:106,:194,:824`）、`video_clip_annotations_tests.rs`（`:198`）中测试夹具，删除前先软删入回收站。

### 阶段 2：Tauri R4 IPC 透传 + R2 阻断式恢复态宿主（`windows/src-tauri`）
- [ ] **2.1 R4 IPC 升级**：更新 `windows/src-tauri/src/commands/assets.rs:193-202`，`permanently_delete_assets` 返回 `IpcResult<PermanentDeleteResult>`。
- [ ] **2.2 R2 恢复态架构**：
  - 新增 `windows/src-tauri/src/startup.rs`：定义 `StartupState`、`StartupMode`、`StartupFailureInfo` 与错误中文映射（覆盖 `create_dir_all`、`LibraryDatabase::open`、`MediaPipeline` 初始化失败），以及 `get_startup_state`、`retry_open_library`、`open_library_location`、`quit_from_recovery` 四个无引擎 IPC 命令。
  - 重构 `windows/src-tauri/src/lib.rs:130-578, :784-815`：
    - 抽离全有或全无的 `bootstrap_app_runtime`；失败时不 `app.manage(AppState)`，不启动托盘、悬浮窗、全局快捷键、扩展桥/HTTP MCP、剪贴板/边缘/原件/唤醒监听、自动同步与深链；
    - `charkle-media://`（`:152-212`）与 `single_instance`（`:130-144`）及 `desktop.rs` 关闭/聚焦回调全部改为 `try_state::<AppState>()` 防 panic；
    - 替换 `:785` `.expect(...)` 为写 `crash.log` + Windows `MessageBoxW` 兜底提示后退出。
  - 在 `windows/src-tauri` 补充启动失败分类与恢复态重试单测。
- [ ] **2.3 R1 宿主退出协商**：
  - 在 `AppState`（`windows/src-tauri/src/commands/mod.rs`）增加 `moodboard_dirty`、`allow_unsaved_exit` 与回执序号；
  - 注册 `set_moodboard_dirty`、`complete_guarded_exit`、`ack_leave_check`；
  - 更新 `windows/src-tauri/src/desktop.rs`（`:539-559` `CloseRequested`、`:609-657` 极简模式、`:2189-2191` `tray:minimal`、`:2217-2221` `tray:quit`）与 `commands/native.rs:465`：仅当主窗存活且 `moodboard_dirty == true` 时拦截并发送 `app:request-leave-check`。

### 阶段 3：Windows UI 改造（R2 恢复页 · R1 未保存守卫 · R4 竞态修复）
- [ ] **3.1 Transport 与领域类型**：更新 `windows/ui/src/types/domain.ts` 与 `windows/ui/src/api/transport.ts`（`TauriTransport` + `InMemoryMockTransport`），接入 `PermanentDeleteResult`（Mock 同步实现 `isTrashed` 校验）、R2 4 个恢复命令、R1 宿主退出协商命令与 `app:request-leave-check` 事件订阅。
- [ ] **3.2 R2 阻断式恢复页（C6 / D5）**：新增 `windows/ui/src/features/recovery/LibraryRecoveryView.tsx`（Fluent 2 样式、标题「无法打开素材库」、平实中文原因、等宽只读路径与一键复制、可展开「技术详情」、桌面端按钮「重试 / 打开所在位置 / 退出」）并在 `windows/ui/src/main.tsx` 首帧按 `getStartupState()` 阻断式分流，确保恢复态零挂载 `<App />`。
- [ ] **3.3 R1 情绪板保存状态机与全路径拦截（C1–C3 / D2）**：
  - 改造 `windows/ui/src/stores/moodboardStore.ts`：引入 `lastPersistedDoc`、`editRevision`/`persistedRevision`、`saveStatus`、`saveError`、失败保留草稿与 `3s → 6s → 12s → 30s` 封顶自动重试（窗口隐藏暂停、回到前台立即重试一次、自动重试失败不重复弹 Toast，C1）、`persistViewportQuietly`（`:441`）失败保持静默（C2）、内联草稿提交钩子、`discardUnsavedChanges`、`requestGuardedLeave`（离开前先尝试保存一次，成功直通、失败才弹确认框，C3）及与宿主 `setMoodboardDirty` 同步。
  - 更新 `windows/ui/src/stores/coordinatorStore.ts:1278`（`setDestination` 守卫）、收敛 `SidebarView.tsx:595-597` / `InspectorView.tsx:4883-4884` / `JumpAnywhereModal.tsx:342-343` / `App.tsx:414,:696-697` / `SettingsPanesCaptureSystem.tsx:370` / `AppUpdateModal` 离开路径。
  - 在 `MoodboardStudioView.tsx:2666` 增加 Fluent 2 常驻「未保存」指示器与手动重试；新增 `MoodboardUnsavedGuardModal`（`「重试保存 / 放弃修改 / 留在此处」`）并挂载于 `App.tsx` 监听 `app:request-leave-check`。
- [ ] **3.4 R4 UI 竞态修复与 C5 文案**：
  - 更新 `windows/ui/src/stores/libraryStore.ts:1090-1128, :1341-1381`：导出 `getDestinationKey`，追踪 `assetsDestinationKey` 与 `refreshingAssets`，切入回收站时不残留旧视图素材，`permanentlyDeleteAssets` 消费 `PermanentDeleteResult`（仅按 `deletedIds` 清理排序与缓存，C4）并严格按 C5 文案弹 Toast（全部成功「已彻底删除 N 项素材」/ 部分跳过「已彻底删除 N 项素材，M 项已不在回收站，未删除」/ 全部跳过 warning「所选素材已不在回收站，未删除」）。
  - 更新 `GalleryView.tsx:301-304,:452-539,:647-676`、`App.tsx:1182-1219,:1633-1661`、`SidebarView.tsx:1044,:2241`、`GalleryAssetContextMenu.tsx:150`、`BatchActionPill.tsx:125`、`CompactIndexGalleryView.tsx:659`、`InspectorView.tsx:4811`。
- [ ] **3.5 UI 回归测试**：新增 `windows/ui/src/__tests__/windows-data-safety.test.tsx` 覆盖 AC1、AC1b、AC3、AC7 及 C1–C6 契约细节，并核对既有 `round7-removal-and-glass.test.tsx` / `review-fixes-regression.test.tsx` / `m4-moodboard-studio.test.tsx` 无退化。

### 阶段 4：全量验证门禁
- [ ] 执行下方全部校验命令（零警告、全绿）。
- [ ] 核查仓库纯净度（无本机绝对路径、无外部参考产品/作者名、无遗留临时文件）。

---

## 验证命令

```bash
# 1. Rust 核心定向测试（R4 守卫 + 去重 + 同步墓碑）
cargo test --manifest-path windows/Cargo.toml -p charkle-core --test integration engine_deletion_board_tests
cargo test --manifest-path windows/Cargo.toml -p charkle-core --test integration sync_engine_tests
cargo test --manifest-path windows/Cargo.toml -p charkle-core --test integration video_clip_annotations_tests
cargo test --manifest-path windows/Cargo.toml -p charkle-core --test audit_sync_and_clips_regression_tests
cargo test --manifest-path windows/Cargo.toml -p charkle-core --lib resolve_duplicate_groups

# 2. Windows Rust 工作区全量门禁（fmt / clippy / test，含 src-tauri 启动恢复单测）
cargo fmt --manifest-path windows/Cargo.toml --all -- --check
cargo clippy --manifest-path windows/Cargo.toml --workspace --all-targets -- -D warnings
cargo test --manifest-path windows/Cargo.toml --workspace

# 3. Android 共享核心编译兼容性检查（确认未破坏 android/rust/charkle-android-ffi）
cargo check --manifest-path android/rust/charkle-android-ffi/Cargo.toml

# 4. Windows UI 类型检查、定向与全量 Vitest 测试、生产构建
npm --prefix windows/ui run typecheck
npm --prefix windows/ui test -- src/__tests__/windows-data-safety.test.tsx
npm --prefix windows/ui test
npm --prefix windows/ui run build
```

*(在 Windows 实机发布验证阶段，可进一步运行 `pwsh -NoProfile -ExecutionPolicy Bypass -File windows/scripts/verify-windows.ps1`。)*

---

## 高风险文件与注意事项

| 文件 | 风险点 | 防护要点 |
| :--- | :--- | :--- |
| `windows/crates/charkle-core/src/engine.rs` & `db/library_db.rs` | 被 Windows 与 Android 双端共用；磁盘媒体清理若误用 `unique_ids` 将导致跳过素材的原件丢失；改动签名可能影响 `android/rust/charkle-android-ffi` | 仅按事务返回的 `deleted_ids` 删磁盘文件；`PermanentDeleteResult` 不加 `#[must_use]` 并跑 `cargo check` 验证 Android crate |
| `windows/src-tauri/src/lib.rs` & `desktop.rs` | 恢复态下 `AppState` 未注册，任何遗留的 `.state::<AppState>()` 调用（`charkle-media://`、`single_instance`、`CloseRequested`、`show_or_focus_main_window`）都会导致 panic | 逐行审查 `lib.rs` 与 `desktop.rs` 中所有 `.state::<AppState>()`，入口处统一切换为 `try_state::<AppState>()` |
| `windows/ui/src/stores/moodboardStore.ts` | 并发编辑增量 diff 基线 `base` 极易在失败重试后错位，破坏 `review-fixes-regression.test.tsx` 的并发外部追加合并 | 严格遵循 `lastPersistedDoc` 仅在保存成功时推进的规则，并用现有并发追加回归测试验证 |
| `windows/ui/src/stores/coordinatorStore.ts` & `App.tsx` | 拦截 `setDestination` 需确保不破坏现有大量同步单测调用；`App.tsx` 同时承载快捷键与全局确认框 | 仅在当前确为 `moodboard` 且 `hasUnsavedChangesFor(id)` 为真时拦截；普通导航保持 100% 同步无开销 |
| `windows/ui/src/stores/libraryStore.ts` & `GalleryView.tsx` | 切视图刷新若误清普通文件夹列表可能引入闪烁或破坏 `folder-delete-no-flash.test.tsx` | 仅在目标为 `trash` 且 `assetsDestinationKey !== 'trash'` 时屏蔽旧列表与操作栏，普通文件夹保持现有无闪烁策略 |

---

## 回滚点

三个需求模块边界清晰，支持按阶段独立回滚，且**零 SQLite Schema 变更**（数据库完全向后兼容）：
1. **阶段 1 回滚点（R4 Rust Core）**：还原 `charkle-types`、`charkle-core` 对应提交即可回退至无守卫删除，不影响磁盘数据格式与同步协议。
2. **阶段 2 回滚点（R2 宿主恢复态 + R1 宿主退出协议）**：还原 `src-tauri` 改动（`startup.rs`、`lib.rs`、`desktop.rs`、`commands/*`）即可恢复原有 `.setup` 启动与直接关闭逻辑。
3. **阶段 3 回滚点（UI 层 R1/R2/R4）**：还原 `windows/ui` 改动即可独立回退前端状态机与界面组件，不影响已保存素材库数据。
