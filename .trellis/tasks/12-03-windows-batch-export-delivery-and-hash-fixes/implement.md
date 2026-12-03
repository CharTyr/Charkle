# 实施计划 — Windows 批量导出收口加固（同步 `82d85c2`）

1. **阶段 1：`charkle-core` 主副后端统一按需下载哈希核验**
   - [ ] 更新 `windows/crates/charkle-core/src/sync/engine.rs`（`download_original_with_override`）与 `library_db.rs`（`install_downloaded_original_tx`），对主、副后端统一核验 `downloaded_hash == current.content_hash`。
   - [ ] 在 `windows/crates/charkle-core/tests/` 新增主后端远端文件被外部替换后按需下载拒绝脏字节且不污染 `Originals/` 的集成测试。
2. **阶段 2：`charkle-platform-win` 可重入 STA 等待与流交付状态**
   - [ ] 更新 `windows/crates/charkle-platform-win/src/drag_out.rs`：将 `CompositeHdropCoordinator` 的布尔 `is_pumping` 升级为 `pump_depth` 计数，消除重入 `E_PENDING` 漏交付；扩展 `OutboundItemOutcome::WriteFailed(String)` 与 `begin_delivery` / `end_delivery` 回调。
   - [ ] 更新 `drag_out.rs` 单测：新增「悬停后立即松手交付」与「主线程 STA 重入请求在共享截止时间内双双成功交付」测试。
3. **阶段 3：`windows/src-tauri` 与 `windows/ui` 双阶段面板及单次汇总**
   - [ ] 更新 `windows/src-tauri/src/original_downloads.rs`：接入 `awaiting_delivery`、`finish_delivery`、`DragIncompleteReport::write_failed` 及 `OutboundDragBridge` 单次幂等 `finish_if_ready` 状态机；同步调整旧分段提示单测断言。
   - [ ] 更新 `windows/ui/src/types/domain.ts`、`OriginalDownloadActivityPanel.tsx` 与 `batch-original-export-and-download-activity.test.tsx`，覆盖 `正在交付原文件…`、`写入失败（…）`、`交付超时` 与可重试按钮显隐。
4. **阶段 4：全量验证门禁**
   - [ ] 执行并通过：
     ```powershell
     cargo fmt --manifest-path windows/Cargo.toml --all -- --check
     cargo clippy --manifest-path windows/Cargo.toml --workspace --all-targets -- -D warnings
     cargo test --manifest-path windows/Cargo.toml --workspace
     npm --prefix windows/ui run typecheck
     npm --prefix windows/ui test
     ```
