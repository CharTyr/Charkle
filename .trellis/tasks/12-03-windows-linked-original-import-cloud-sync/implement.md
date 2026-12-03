# 实施计划 — Windows 连接（索引）式本地素材导入与仅云同步上传

按以下顺序推进实现与验证（详细代码锚点见 [`docs/LINKED_ORIGINAL_IMPORT_SYNC_SPEC.md`](../../../docs/LINKED_ORIGINAL_IMPORT_SYNC_SPEC.md)）：

1. **阶段 1：`charkle-types` 与线协议隔离**
   - [ ] `windows/crates/charkle-types/src/models/media.rs`：新增 `CaptureInput::LinkedFilePath(PathBuf)`。
   - [ ] `windows/crates/charkle-types/src/models/core.rs`：`AssetRecord` 新增 `linked_original_path: Option<String>` 与 `is_linked_original()`；`LocalImportMode` 新增 `Link`（`"link"` / `"连接"`）。
   - [ ] `windows/crates/charkle-types/src/models/sync.rs`：`AssetChanges` 排除字段加入 `"linkedOriginalPath"`；`library_db.rs` 的 `save_asset_locally` 保留本机 `linked_original_path`。
   - [ ] 检查并补齐 `android/rust/charkle-android-ffi/src/lib.rs` 的枚举分支。
2. **阶段 2：`charkle-core` 零复制连接管线与云同步门控**
   - [ ] `windows/crates/charkle-core/src/media/pipeline.rs`：拆分 `stored_original` / `cached_original`，实现 `LinkedOriginals/<UUID>.json` 描述符、Windows `OpenFileById` 同卷寻回、`$Recycle.Bin` 排除、零复制 `ingest` 及 `Originals/` 前缀删除守卫。
   - [ ] `windows/crates/charkle-core/src/import/local_import_transfer.rs`：实现 `linkable_sources`（允许只读文件，排除保护根及 `.pur`/`.eaglepack`/`.library`）与 `resolve_mode` 四态解析。
   - [ ] `windows/crates/charkle-core/src/engine.rs`：支持目录递归连接导入、`original_path_or_download` 路径自愈与离线云端回退。
   - [ ] `windows/crates/charkle-core/src/sync/engine.rs`：`upload_physical` 与 `sync_secondary_backend` 接入 `is_cloud_backed` 门控、`unbound_cloud_linked_asset_ids` 补传、`try_fast_path_no_op` 退出及首次上传摘要同步。
3. **阶段 3：`charkle-platform-win`、Tauri IPC 与 React Fluent 2 UI**
   - [ ] `windows/crates/charkle-platform-win/src/clipboard.rs` & `shelf_win.rs`：`MK_CONTROL | MK_SHIFT` 映射为 `LocalImportMode::Link`，保持 `DROPEFFECT` 安全护栏。
   - [ ] `windows/src-tauri/src/`：扩展候选检查与 `ingest_files` 连接模式、后台货架连接导入、`reveal_in_explorer` 直达源目录及窗口回前台静默复核已打开/选中连接原件。
   - [ ] `windows/ui/src/`：更新 `SettingsPanesFoundation.tsx`、`OnboardingStudio.tsx`、`LocalImportAskModal.tsx`、`libraryStore.ts`、`App.tsx`（`Ctrl+Shift+Alt+V` 粘贴并连接）与 `InspectorView.tsx`（`已连接` 状态展示与改标题免弹改名框）。
4. **阶段 4：全量测试与质量门禁**
   - [ ] 新增 Rust 集成测试与前端 Vitest 用例（覆盖零复制、只读源、移位自愈、回收站拦截、外改即时刷新、`LocalOnly` 不外拷与云同步携带原件且无路径泄露）。
   - [ ] 执行并通过：
     ```powershell
     cargo fmt --manifest-path windows/Cargo.toml --all -- --check
     cargo clippy --manifest-path windows/Cargo.toml --workspace --all-targets -- -D warnings
     cargo test --manifest-path windows/Cargo.toml --workspace
     npm --prefix windows/ui run typecheck
     npm --prefix windows/ui test
     ```
