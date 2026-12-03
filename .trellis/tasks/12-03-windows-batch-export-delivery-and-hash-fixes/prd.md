# PRD — Windows 批量导出收口加固（同步 macOS `82d85c2` 审查修复）

> **目标平台** Windows（含 Android 共用 `charkle-core`） · **优先级** P1 · **基线** `dev`（在 `3e26817` 基础上对齐 macOS `82d85c2`）
>
> **完整规范锚点**：[批量原文件导出、云端单次交付与下载活动跨端同步规范](../../../docs/BATCH_ORIGINAL_EXPORT_SYNC_SPEC.md) · [Windows 工程约束](../../spec/windows/index.md)

## 1. 背景与五项审查结论对照

对照 macOS 批量导出审查修复 `82d85c2`，对 `windows/` 现网代码（`3e26817`）逐项核验结果如下：

| 审查项 | Windows 现状 | 本任务动作 |
| :--- | :--- | :--- |
| **1. `[P1 · R3]` 剪贴板拷贝误命中同步目录同名文件** | **已免疫**（`original_downloads.rs:1447` 与 `commands/native.rs:109` 仅读取素材自身 `cached_original_path`，未拼同步目录路径） | 保持现有优先级，补充回归单测与防退化契约（任何同步目录回退候选必须先核验 `SHA-256 == content_hash`）。 |
| **2. `[P1 · R2]` 延迟 `CF_HDROP` 悬停后立即松手 & STA 重入漏交付** | 2a 悬停后立即松手**已免疫**（OLE `IDataObject::GetData` 无消费卸载状态）；**2b 主线程 STA 重入存在缺陷**（`drag_out.rs:265` 用布尔 `is_pumping` 直接拒绝重入并返回 `E_PENDING`） | **必改**：改为 `pump_depth` 深度计数，允许同一次拖放内的重入请求共享同一 45s 截止时间继续安全分片泵消息。 |
| **3. `[P2 · R2/R3]` 主后端按需下载未核对 `content_hash`** | **存在相同缺陷**（`charkle-core/src/sync/engine.rs:2128` 仅校验副后端，`library_db.rs:3019` 仅校验本地待推项，主后端普通下载未做哈希核对） | **必改**：在 `charkle-core` 对主、副后端按需下载统一强校验 `downloaded_hash == current.content_hash`（同时惠及 Android）。 |
| **4. `[P2 · R4]` 下载成功但写入/交付失败或超时时，面板提前收起且混淆失败原因** | **存在同类缺陷**（`original_downloads.rs:1051` 下载完立即移除批次；`drag_out.rs:846` 流失败混入 `Failed` 误报下载失败；`CopyTo`/`Read` 中途写错未上报；`OriginalDownloadActivityPanel.tsx` 无 `交付超时`/`写入失败` 明细） | **必改**：拆分下载（`hasPendingDownloads`）与交付（`awaitingDelivery`）双阶段，新增 `WriteFailed(reason)` 与交付状态展示，保留超时/写入失败卡片供重试或选中。 |
| **5. `[P2 · R2]` 同一次拖动因 2 秒定时器拆成多次失败提示** | **存在相同缺陷**（`original_downloads.rs:1164` 固定 2 秒先弹一批，慢速流在 >2s 失败后于 `:1276` 弹第二批） | **必改**：跟踪活跃流读取/交付计数 `pending_deliveries` 与 `finished` 幂等位，单次拖动生命周期最多只汇总弹窗一次，并同步修正现有单测断言。 |

## 2. 验收标准

1. **主后端与副后端统一哈希核验**：清理本地缓存后篡改主后端远端同 ID 文件字节，`original_path_or_download` 拒绝落盘污染 `Originals/` 并返回 `"原文件内容与素材记录不一致，请同步素材库后重试。"`，`Ctrl+C` 与云端拖出均如实计入失败。
2. **STA 重入不漏交付**：模拟第一个 `GetData(CF_HDROP)` 在 `pump_slice` 期间重入触发第二个 `GetData(CF_HDROP)`，两次调用共享同一截止时间并在下载完成后均拿到真实原件路径（不返回 `E_PENDING`，也不空耗整个超时窗口）。
3. **下载与交付双阶段面板分离**：
   - 拖出批次在原件下载完成但流读取/`CF_HDROP` 尚未结束时保留面板并显示 `正在交付原文件…`（隐藏取消与关闭按钮）；
   - 原件已下载但流传输或目标 `IStream::Write` 失败时，面板保留卡片、明细显示 `写入失败（<原因>）`，汇总提示报 `<N> 项原文件无法写入目标位置`（绝不误报为下载失败）；
   - `CF_HDROP` 45s 超时时，面板保留卡片、明细显示 `交付超时`，支持点击 `重试失败项` 与 `在画廊中选中失败项`。
4. **单次拖放幂等汇总**：同一批拖放中多项相隔 `> 2s` 先后完成或失败时，全程只触发一次汇总 Toast 与一次 `finish_delivery` 面板回填。
5. **工程门禁**：零警告通过 `cargo fmt --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace`（含 `charkle-android-ffi` 编译验证）及 `windows/ui` 类型检查与 Vitest 测试。
