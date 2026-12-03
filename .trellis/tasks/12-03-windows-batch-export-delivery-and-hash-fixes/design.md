# 技术设计 — Windows 批量导出收口加固（同步 `82d85c2`）

完整跨端规范参见 [`docs/BATCH_ORIGINAL_EXPORT_SYNC_SPEC.md`](../../../docs/BATCH_ORIGINAL_EXPORT_SYNC_SPEC.md)。以下为 Windows 各模块精确改造锚点：

## 1. 共用 `charkle-core` 主副后端统一按需下载哈希核验

- **文件**：
  - `windows/crates/charkle-core/src/sync/engine.rs:2097-2146`（`download_original_with_override`）
  - `windows/crates/charkle-core/src/db/library_db.rs:2999-3036`（`install_downloaded_original_tx`）
- **改动**：
  1. 在 `transport.download_file(&remote, &staged).await?` 后、进入 SQLite 事务前，无条件计算一次 `let downloaded_hash = MediaPipeline::digests(&staged)?.sha256;`（移除原先 `if has_override` 的单边分支，避免重复读盘算两次 SHA-256）。
  2. 将 `downloaded_hash: &str` 传入 `install_downloaded_original_tx`：
     - 若 `pending_content_asset_ids_conn` 包含该资产：本机已有缓存则直接返回本机缓存；否则要求 `downloaded_hash == current.content_hash`，不符返回 `"待同步的原文件不可用或内容已变化。恢复原文件后请重试同步。"`。
     - 常规路径（含主后端与副后端）：强制校验 `current.content_hash.is_empty() || downloaded_hash == current.content_hash`；若不匹配，**不调用** `install_fn`，直接返回 `Err(CoreError::InvalidPayload("原文件内容与素材记录不一致，请同步素材库后重试。".to_string()))`。

## 2. `charkle-platform-win` 重入安全 `CF_HDROP` 与流写入错误细分

- **文件**：`windows/crates/charkle-platform-win/src/drag_out.rs`
- **改动**：
  1. **`CompositeHdropCoordinator`（`drag_out.rs:199-343`）**：
     - 将 `is_pumping: AtomicBool` 替换为 `pump_depth: AtomicUsize`（保留 `pub fn is_pumping(&self) -> bool { self.pump_depth.load(Ordering::SeqCst) > 0 }` 供外层防嵌套新启 `DoDragDrop` 使用）。
     - 移除 `HdropResolveError::ReentrantPump` 及 `E_PENDING_HR` 分支：重入的 `resolve_hdrop` 递增 `pump_depth`（`Drop` 守卫递减），读取已初始化的同一个 `shared_deadline` 并继续安全执行 `pump_slice`，直至 `resolver.all_settled()` 或到达 `deadline`。
  2. **`OutboundItemOutcome` 与 `LazyOriginalStream`（`drag_out.rs:97-123`、`:815-1016`）**：
     - 扩展 `OutboundItemOutcome`：`Cancelled | TimedOut | Failed | WriteFailed(String) | Delivered | SavedWithDifferentName(String)`（按优先级递增排序）。
     - 在 `OutboundCloudResolver` 增加 `begin_delivery(&self, asset_id: Uuid)` 与 `end_delivery(&self, asset_id: Uuid, outcome: OutboundItemOutcome)`：
       - `LazyOriginalStream` 首次触发读取/拷贝（`ensure_opened`）时调用 `begin_delivery`；
       - 若 `wait_item_blocking` 返回 `Ready(path)`（说明原件已成功下载），后续 `File::open`、`file.read` 或 `CopyTo` 中 `dest.Write` 失败时，一律上报 `OutboundItemOutcome::WriteFailed(reason)`（而非 `Failed`！）；完整读至 EOF 或 `CopyTo` 完成后在流结束/`Drop` 时上报 `Delivered`（确保 `pending_deliveries` 在流生命周期结束时精确归零）。

## 3. `windows/src-tauri` 双阶段面板与单次幂等汇总（`original_downloads.rs`）

- **文件**：`windows/src-tauri/src/original_downloads.rs`
- **改动**：
  1. **`BatchState` 与 `BatchItemState`（`:81-163`、`:328-380`、`:1022-1071`）**：
     - `BatchState` 增加 `awaiting_delivery: bool`（拖出批次且挂载了外部拖放桥时传 `true`），`has_pending_downloads(&self) -> bool`，`is_active(&self) -> bool { self.awaiting_delivery || self.has_pending_downloads() }`。
     - `BatchItemState` 增加 `delivery: Option<OutboundDeliverySnapshot>`，导出快照包含 `delivery_status`、`can_retry_download`（下载 `Failed` 或交付 `TimedOut` 为 `true`）与 `has_issue`（`can_retry_download || matches!(delivery, WriteFailed(_) | SavedWithDifferentName(_))`）。
     - 当下载全部结束但 `batch.awaiting_delivery == true` 时，**不移除** `batch`，向后台状态条发送 `正在交付原文件…`。
     - 新增 `finish_delivery(batch_id: Uuid, outcomes: &HashMap<Uuid, OutboundItemOutcome>)`：将 `awaiting_delivery` 置为 `false`、写入各项 `delivery` 结果；若全部无异常（`failed_items.is_empty()` 且全部完成），移除批次并按 `delivered > 0` 发送 `已导出 <N> 项原文件`；若有异常项则保留批次供面板展示重试或选中。
     - `retry(batch_id)`：仅提取 `can_retry_download == true` 的项发起重试；若原批次仍含纯 `WriteFailed` 项，仅从原批次移除已转入新批次的可重试项，保留纯写入失败项供用户核查。
  2. **`OutboundDragBridge` 单次幂等收口（`:1098-1287`）**：
     - 移除 `reported` / `unrequested_reported` 差集多次上报逻辑，改为 `pending_deliveries: usize`、`drag_ended: bool`、`accepted_by_target: bool`、`request_window_closed: bool`、`finished: bool`。
     - `drag_ended(dropped_in_app, accepted_by_target)`：
       - 先尝试立即 `finish_if_ready()`；
       - 若未完成且 `!accepted_by_target`，2 秒后调用 `finish_if_ready(close_if_idle: true)`；
       - 启动 45 秒兜底定时器调用 `finish_if_ready(force_close_window: true)`。
     - `finish_if_ready` 仅在 `drag_ended && !finished && pending_deliveries == 0 && (dropped_in_app || request_window_closed || outcomes.len() == tickets.len())` 时将 `finished = true`，调用一次 `downloads.finish_delivery(...)` 并在 `!report.is_empty()` 时发出**唯一一次** `DragIncompleteReport` Toast（含 `write_failed` -> `"{N} 项原文件无法写入目标位置"`）。

## 4. `windows/ui` 下载活动面板渲染更新

- **文件**：
  - `windows/ui/src/types/domain.ts`（扩展 `OriginalDownloadBatchSnapshot` / `OriginalDownloadItemSnapshot` 字段）
  - `windows/ui/src/features/downloads/OriginalDownloadActivityPanel.tsx:25-160`
- **改动**：
  - 右上角仅在 `batch.hasPendingDownloads` 为真时显示 `取消`，在 `!batch.isActive` 时显示关闭按钮；当 `batch.awaitingDelivery && !batch.hasPendingDownloads` 时右侧速率位置显示 `正在交付原文件…`。
  - 明细行状态优先渲染交付态：`写入失败（…）`、`目标位置已有同名文件，已另存为「…」`、`交付超时`、`已取消`、`已交付`；无交付态时 `completed` 显示为 `已下载`。
  - `failedItems` 改为 `batch.items.filter((i) => i.hasIssue)`，`重试失败项` 按钮仅在 `failedItems.some((i) => i.canRetryDownload)` 时渲染。
