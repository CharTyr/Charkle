# iOS / iPadOS 素材库改造调研：真实操作回执、视频筛选一致性与自定义拖拽排序

> 关联任务：`.trellis/tasks/12-01-ios-library-outcomes-filter-sort`
> 目标平台：`ios/CharkleMobile`（共享 `Sources/CharkleCore`）
> 参考基准：macOS v1.6.0（`b520c76` 真实操作回执、`7dbcc18` 自定义拖拽排序）、`.trellis/spec/frontend/index.md`、`.trellis/spec/cross-platform/index.md`

---

## 总览

本调研覆盖三项 iOS / iPadOS 与 macOS v1.6.0 对齐的核心改造：

1. **真实操作回执**：消除移动、加入情绪板、版本栈变更、文档合并自动设主版、软硬删除、打标、评分等路径中的“假成功 Toast / 提前清空选区 / 吞错”。
2. **「视频」类型筛选包含视频书签**：补齐 iOS 内存版本栈主版本替换与收件箱瀑布流筛选断层，全链路统一复用 `AssetRecord.matchesMediaKindFilter(_:)` 与 `FilterCriteria.isCompatibleWithFoldedPrimary(_:allowedFolderSubtreeIDs:)`。
3. **自定义拖拽排序（`SortOrder.custom`）**：接入 `CustomAssetOrderEngine`，补齐 `UserDefaults` 持久化与筛选目录基线保护，并设计一套与“外部文件/URL 拖入叠入版本栈”、长按上下文菜单、横划多选、捏合缩放和平共存的 iPhone 触屏 + iPad 指针重排 UX。

---

## 议题一：真实操作回执（Real Operation Outcomes）

### 1.1 macOS 参考实现（`b520c76`）

| 层次 | 锚点（`file:line`） | 核心契约 |
|---|---|---|
| 资产 Patch | `Sources/CharkleApp/Stores/LibraryStore.swift:2153-2167` | `applyPatch(_:) async -> Bool`：空请求直接设 `lastError = "没有可操作的素材"` 返回 `false`；`engine.updateAssets(patch)` 返回空数组意味着目标已全部被他端删除，设 `lastError`、执行 `await refreshAll()` 清理脏卡片并返回 `false` |
| 版本栈变更 | `Sources/CharkleApp/Stores/LibraryStore.swift:3250-3343` | 私有 `performVersionStackMutation(_:) async -> [AssetRecord]?` 在失败时设 `lastError` 并返回 `nil`；`setPrimaryVersion(_:) -> Bool` 与 `unstackVersion(_:) -> Bool` 基于 `!= nil` 判断成败 |
| 情绪板落盘 | `Sources/CharkleApp/Stores/MoodboardStore.swift:609-619`, `661-708` | `appendAssetsAndPersist(_:at:) -> Bool` 在追加活跃情绪板后强制 `await flushPendingSave()` 并检查 `lastError == nil`；`addAssetsToSpecificBoard(boardID:assets:) -> Bool` 区分读取失败、板不存在、保存失败，全部返回 `false` 并写入 `lastError` |
| 视图回执与防误清 | `Sources/CharkleApp/Views/MainWindowView.swift:160-188`, `736-758`, `1088-1110`, `1203-1215`, `4497-4531` | `placeAssetsOnBoard` 统一分流并透传 `Bool`；移动、拖放归档、加入情绪板、设为主版本、拆分为独立素材均 `guard await ... else { showToast("...失败", tone: .warning); return }`；剪切粘贴失败时保留 `cutAssetIDs` 不清空 |
| 文档合并自动设主版 | `Sources/CharkleApp/Views/QuickLookDocumentStudioView.swift:2758-2777` | `let pinnedAsPrimary = await library.setPrimaryVersion(created.id)`：成功弹 `"已生成 vN 并设为主版本"`；失败弹警告 `"已生成 vN，但设为主版本失败：..."`，同时仍打开新建版本 |

### 1.2 共享 Core 引擎真实返回语义

- **`LiveCharkleEngine.updateAssets(_:)`**（`Sources/CharkleCore/LiveCharkleEngine.swift:2411-2515`）：
  - 若 `folderAssignment == .folder(id)` 且目标文件夹不存在，抛出 `DriveTransportError.fileNotFound`。
  - 若 `patch.assetIDs` 中部分或全部资产在 SQLite 中已不存在（例如已被其他设备同步删除），**不会抛错**，而是 `guard var asset = try store.asset(id: id) else { continue }`，仅返回实际存在并保存的 `[AssetRecord]`。
  - 当 `patch.propagateToVersionStack == true` 且改动涉及 `folderAssignment` 或 `isTrashed` 时，引擎会级联更新同 `versionGroupID` 的其他版本，此时 `updated.count` 可能**大于** `patch.assetIDs.count`；若部分请求 ID 缺失，显式命中集合 `Set(patch.assetIDs).intersection(updated.map(\.id))` 则**小于** `patch.assetIDs.count`。
- **`LiveCharkleEngine.manageVersionStack(_:)`**（`Sources/CharkleCore/LiveCharkleEngine+Documents.swift:221-525`）：
  - `.setPrimary` / `.unstack` / `.join`：找不到目标资产时抛出 `DriveTransportError.fileNotFound`。
  - `.create`：若所有 `assetIDs` 均已不存在，直接 `return []`（**不抛错**，见 `399` 行）。
  - `.unstack`：空数组直接 `return []`（不抛错）。
- **`LiveCharkleEngine.permanentlyDeleteAssets(ids:)`**（`Sources/CharkleCore/LiveCharkleEngine.swift:2545-2615`）：
  - 返回 `Void`；对已不存在的 ID 静默 `continue`，不会抛错。
- **`LiveCharkleEngine.fetchBoard(id:)` / `saveBoard(_:)`**：
  - `fetchBoard` 可能返回 `nil` 或抛错；`saveBoard` 写盘失败抛错。

### 1.3 当前 iOS 全量调用点审计（含误报风险清单）

#### A. Store 层核心写入口（`ios/CharkleMobile/Stores/MobileAppStore.swift`）

| 方法 | 位置 | 当前行为 | 是否会误报成功 / 缺陷 |
|---|---|---|---|
| `patchAssets(_:successToast:actionTitle:onAction:)` | `MobileAppStore.swift:2122-2167` | 返回 `Void`；未校验 `patch.assetIDs.isEmpty`；未校验 `updated.isEmpty`；直接执行 `showToast(successToast, tone: .success)` | **会误报**：空请求或全部目标已被同步删除（`updated == []`）时仍弹出成功 Toast + 成功触觉，且不触发 `reloadAll()` 清理脏卡 |
| `permanentlyDelete(ids:)` | `MobileAppStore.swift:2185-2202` | `try await engine.permanentlyDeleteAssets(ids: ids)` 后直接用入参 `ids.count` 弹 `"已永久删除 \(ids.count) 项素材"` | **可能误报计数**：若部分/全部 ID 在本地已不存在，仍按请求数播报（建议先核对现存资产或以实际存在数计） |
| `deleteFolder(id:)` | `MobileAppStore.swift:2221-2233` | 仅当 `scope == .folder(current) && current == id` 时跳回 `.allItems` | **子目录残留风险**：若当前位于被删文件夹的**子文件夹**内，删父目录后未切回 `.allItems`（可对照 macOS `LibraryStore.folder(_:isWithinAnyOf:)` 补齐） |
| `importDroppedURLs(_:ontoStackTargetID:targetFolderID:)` | `MobileAppStore.swift:2382-2406` | `created` 为空时未拦截，直接弹 `"已将 0 项归入历史版本"`；循环中忽略 `manageVersionStack(.join)` 返回值 | **会误报**：`created.isEmpty` 弹 0 项成功 |
| `joinVersionStack(...)` | `MobileAppStore.swift:2412-2447` | 返回 `Void`；未检查 `updated.isEmpty` | **部分风险**：调用方无法感知成败（例如多选逐条归入时无法阻止关闭 Sheet 或清空选区） |
| `createVersionStack(...)` | `MobileAppStore.swift:2449-2475` | 返回 `Void`；`_ = try await engine.manageVersionStack(.create(...))` 丢弃返回值，用 `assetIDs.count` 播报 | **会误报**：Core `.create` 在目标全失踪时返回 `[]` 不抛错，iOS 会误报 `"已将 N 项合并为历史版本"` |
| `setPrimaryVersion(assetID:)` | `MobileAppStore.swift:2477-2491` | 返回 `Void`；未校验 `updated` 是否包含 `assetID` | **调用方无法感知失败**：视图端提前触发 `MobileHaptics.success()`（见 `MobileVersionStackViews.swift:554, 710`） |
| `unstackAsset(assetID:)` | `MobileAppStore.swift:2493-2506` | 返回 `Void`；未校验 `updated.isEmpty` | **调用方无法感知失败** |
| `updateVersionStackMetadata(...)` | `MobileAppStore.swift:2508-2533` | 返回 `Void`；未校验 `updated.isEmpty` | **调用方无法感知失败**：编辑器已提前关闭（`MobileVersionStackViews.swift:805`） |
| `addAssets(_:toBoard:)` | `MobileAppStore.swift:2791-2835` | `2832` 行 `_ = await saveBoardDocument(doc, quiet: true)` **完全忽略返回值**，紧接着 `2833-2834` 强制 `MobileHaptics.success()` + `"已加入情绪板"` | **必然误报**：`saveBoardDocument` 失败返回 `nil` 后，错误 Toast 会立刻被紧随其后的绿色成功 Toast 覆盖！另外 `2793` 行 `try?` 吞掉了 `fetchBoard` 的真实 IO 错误 |
| `saveBoardDocument(_:quiet:)` | `MobileAppStore.swift:2740-2761` | 返回 `MoodboardDocument?`，失败弹错误 Toast 返回 `nil` | 本身正确，但所有视图调用点（`MoodboardStudioView.swift:886, 896, 905`、`MoodboardsListView.swift:114`、`MobileAppStore.swift:2832`）全部写成了 `_ = await ...` |

#### B. 视图层全量操作调用点枚举

1. **移动 / 归档（Move / Archive）**：
   - `ios/CharkleMobile/Views/MasonryGalleryView.swift:1563-1579`（批量移动 Sheet）：**高危误报**——① 在 `Task` 启动前就无条件 `store.isMultiSelectMode = false; store.selectedAssetIDs.removeAll()`（失败后选区已丢失）；② `successToast` 硬编码请求数 `ids.count`，若部分资产已被他端删除仍报“已将 N 项归档”，若全部不存在仍报成功。
   - `ios/CharkleMobile/Views/MasonryGalleryView.swift:1590-1602`（单张移动 Sheet）、`2786-2790`（右键移回收件箱）、`2804-2808`（右键移入目录）：受 `patchAssets` 空返回误报影响。
   - `ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift:957-960`（移回收件箱）、`975-978`（移入目录）：传入 `siblings.map(\.id)`，受 `patchAssets` 空返回误报影响。
   - `ios/CharkleMobile/Views/AssetDetailView.swift:292-299`（层级弹窗移动）、`474-478` / `492-496`（顶栏菜单移动）、`3491-3495` / `3509-3513` / `3536-3543`（Inspector 文件夹移动）：均受 `patchAssets` 空返回误报影响。
   - `ios/CharkleMobile/Views/FilterBarView.swift:1090-1096`（搜图 Tab 单张移动 Sheet）：同上。
   - `ios/CharkleMobile/Views/InboxTriageView.swift:465-484`（`fileAsset` 一键归档 + 撤销）：**会误报触觉与索引错位**——`466` 行在 `Task` 之前就触发 `MobileHaptics.success()`；失败时仍执行 `currentIndex` 调整；且受 `patchAssets` 空返回误报影响。

2. **加入情绪板（Add to Board）**：
   - `ios/CharkleMobile/Views/MasonryGalleryView.swift:2824`（单卡菜单）、`3078-3081`（`BatchBoardPickerSheet`）：**高危误报**——底层 `addAssets(_:toBoard:)` 忽略保存结果；且 `BatchBoardPickerSheet` 在 `await store.addAssets(...)` 后无条件调用 `onDone()` 关闭弹窗并清空多选（见 `1612-1616`），失败后用户选区丢失。
   - `ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift:995`（紧凑视图右键）：受 `addAssets` 误报影响。
   - `ios/CharkleMobile/Views/AssetDetailView.swift:460`（详情页菜单）：受 `addAssets` 误报影响。
   - `ios/CharkleMobile/Views/MoodboardStudioView.swift:1063-1068`（画布内追加素材 `appendAssetsToBoard`）：`flushPendingSaveAsync()` 与 `addAssets(...)` 均未检查返回值，若前序防抖保存失败，紧接着 `addAssets` + `loadBoard()` 会静默丢弃用户未落盘的画布编辑！

3. **版本栈与文档合并（Version Stack & Merge）**：
   - `ios/CharkleMobile/Views/MobileDocumentReaderAndDiffView.swift:2410`（内联纸感合并 `synthesizeInlineMerge`）与 `3475`（独立合并 Sheet `synthesizeNow`）：**高危静默吞错**——均写为 `_ = try? await store.engine.manageVersionStack(.setPrimary(assetID: created.id))`，设主版本失败完全无任何提示，仍触发 `MobileHaptics.success()` 并弹 `"已生成 vN"`。
   - `ios/CharkleMobile/Views/AssetDetailView.swift:523` (`setPrimaryVersion`)、`532` (`unstackAsset`)；`MasonryGalleryView.swift:2887, 2904`；`MobileCompactIndexGalleryView.swift:804, 1066, 1085`；`MobileDocumentReaderAndDiffView.swift:324`。
   - `ios/CharkleMobile/Views/MobileVersionStackViews.swift:358-365`（`createVersionStack` 后无条件 `onDone()` 清空多选）、`403-414`（逐条 `joinVersionStack` 忽略结果并连弹多条 Toast + 无条件 `onDone()`）、`554-555` 与 `710-711`（**点击瞬间提前 `MobileHaptics.success()`**，早于异步结果）、`726, 753, 805-813`（编辑备注点击保存瞬间即 `editingVersionID = nil`，失败丢失用户输入）。
   - `ios/CharkleMobile/Views/InboxTriageView.swift:253-269`（收件箱 1-tap 归入版本栈）：`253` 行在 `Task` 前提前 `MobileHaptics.success()`。

4. **删除 / 移入回收站 / 恢复（Delete / Trash / Restore）**：
   - `ios/CharkleMobile/Views/MasonryGalleryView.swift:2447-2455`（批量恢复）、`2466-2483`（批量软删 + 撤销）：**高危误报**——① 均在 `Task` 前提前清空多选态；② Toast 硬编码 `ids.count`；③ 撤销按钮按原始 `ids` 回滚而非实际移动的 ID。
   - `ios/CharkleMobile/Views/MasonryGalleryView.swift:1656-1660`（批量永久删除）：同样提前退出多选；`1676`（单张永久删除）、`2754`（单卡恢复）、`2999-3011`（单卡软删+撤销）。
   - `ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift:924`（恢复）、`1144-1156`（软删+撤销）。
   - `ios/CharkleMobile/Views/AssetDetailView.swift:364-365`（永久删除前即 `dismiss()`）、`780`（恢复）、`797-811`（软删前即 `dismiss()`）、`3952-3971`（Inspector 恢复/软删后无条件 `onDismissDetail()`）。
   - `ios/CharkleMobile/Views/InboxTriageView.swift:418-434`（收件箱软删）：提前触觉，失败仍改 `currentIndex`。
   - `ios/CharkleMobile/Views/FilterBarView.swift:1122`（搜图 Tab 永久删除）。

5. **标签 / 评分 / 标题 / 备注 / 离线置顶（Tag / Rating / Metadata Patches）**：
   - 标签：`AssetDetailView.swift:3717, 3749, 3767, 3779, 3805`（其中 `3767` 带 `"已采纳推荐标签"` Toast，若目标已删会误报成功；`3717/3749/3779/3805` 无 `successToast`，但 `patchAssets` 若不检验 `updated.isEmpty` 则不会提示失败也不会刷新去掉脏卡）。
   - 评分：`MasonryGalleryView.swift:2845`（带 `"已评为 N 星"` Toast）、`2861`；`MobileCompactIndexGalleryView.swift:1016`（带 Toast）、`1032`；`AssetDetailView.swift:839, 854, 1101, 3466`。
   - 标题 / 备注 / 置顶：`AssetDetailView.swift:3302, 3835-3841`（`3835` 提前更新 `loadedNotesBaseline = draft`，失败后“保存备注”按钮消失！）、`4259`（`"标题已更新"`）、`547` / `3554` / `MasonryGalleryView.swift:2931` / `MobileCompactIndexGalleryView.swift:1115`（离线置顶 Toast）。
   - 导入后附加打标：`MobileAppStore.swift:897, 1335`（`try?`，属非关键富化，但建议保留静默日志，不阻断导入主流程）。

### 1.4 改造方案与状态归属

1. **统一 `MobileAppStore` 写操作结果契约**（唯一事实来源，视图只按返回值决定 UI 收尾）：
   - 新增轻量结果值类型：
     ```swift
     struct AssetPatchOutcome: Sendable {
         let updatedAssets: [AssetRecord]
         let requestedCount: Int
         let matchedRequestedIDs: [UUID]
         var matchedRequestedCount: Int { matchedRequestedIDs.count }
         var missingCount: Int { max(0, requestedCount - matchedRequestedCount) }
     }
     ```
   - `MobileAppStore.patchAssets` 改造为 `@discardableResult func patchAssets(_ patch: AssetBatchPatch, successToast: ((AssetPatchOutcome) -> String)? = nil, actionTitle: String? = nil, onAction: ((AssetPatchOutcome) -> Void)? = nil) async -> AssetPatchOutcome?`（可提供 `String?` 重载以兼容静态文案）：
     - `guard !patch.assetIDs.isEmpty` → 弹 `"没有可操作的素材"`（`.warning`）并返回 `nil`。
     - `let updated = try await engine.updateAssets(patch)`；`guard !updated.isEmpty` → `MobileHaptics.error()` + `showToast("素材已不存在，可能已在其他设备上删除", tone: .warning)` + `await reloadAll()` + 返回 `nil`。
     - 计算 `matchedRequestedIDs = patch.assetIDs.filter { updatedByID[$0] != nil }`（去重）。当 `matchedRequestedIDs.isEmpty` 时同样按失败处理。
     - 批量操作 Toast 按真实 `outcome.matchedRequestedCount` 生成（若 `outcome.missingCount > 0`，追加 `"（另有 \(outcome.missingCount) 项已不存在）"`）；撤销回调 `onAction` 仅回滚 `outcome.matchedRequestedIDs`。
   - `MobileAppStore.addAssets(_ assetIDs: [UUID], toBoard boardID: UUID) async -> Bool`：
     - 空输入返回 `false`；`fetchBoard` 区分抛错（`"读取情绪板失败：..."`）与 `nil`（`"目标情绪板已不存在"`）。
     - 若所有素材均已在板内：弹 `"所选素材已在该情绪板中"`（`.info`）并返回 `true`（或区分枚举 `.added(Int) / .alreadyPresent / .failed`，便于 `BatchBoardPickerSheet` 正常关闭）。
     - `guard await saveBoardDocument(doc, quiet: true) != nil else { return false }`（失败时不再覆写 `saveBoardDocument` 已弹出的错误 Toast，不触发 `MobileHaptics.success()`）。
     - 保存成功后再触发 `MobileHaptics.success()` + `"已加入情绪板「\(doc.title)」(\(toAdd.count) 项)"` 并返回 `true`。
   - `MobileAppStore` 版本栈方法统一返回 `Bool`（内部收敛到 `performVersionStackMutation(_:) async -> [AssetRecord]?`，对齐 macOS）：
     - `setPrimaryVersion(assetID:showSuccessToast: Bool = true) async -> Bool`：校验 `updated.contains(where: { $0.id == assetID })`。
     - `unstackAsset(assetID:) async -> Bool`、`updateVersionStackMetadata(...) async -> Bool`、`joinVersionStack(...) async -> Bool`、`createVersionStack(...) async -> Bool`：统一校验 `!updated.isEmpty` 才算成功，否则弹 `"操作失败：目标素材已不存在"` + `await reloadAll()` + 返回 `false`。
   - `MobileAppStore.permanentlyDelete(ids:) async -> Bool`：
     - 删除前从 `engine.fetchAssets` 或本地计数确认存在数（或查 `database`），若 0 项存在则刷新并报 `"素材已不存在"` 返回 `false`；存在则按实际删除数量播报。
   - `MobileAppStore.deleteFolder(id:) async -> Bool`：
     - 删除前用 `folderSubtreeIDSet(rootID: id)` 判断当前 `scope` 是否为被删目录或其任意后代；仅删除成功后切回 `.allItems`（或提前计算、失败恢复）。
2. **文档合并自动设主版（两处统一）**：
   - `MobileDocumentReaderAndDiffView.swift:2410` 与 `3475` 均移除 `_ = try? await store.engine.manageVersionStack(...)`，改为：
     ```swift
     let pinned = await store.setPrimaryVersion(assetID: created.id, showSuccessToast: false)
     ```
     （注意 `setPrimaryVersion` 内部会 `reloadAll()` 并写入 `store.lastError`，外部根据 `pinned` 弹 `"已生成 v\(ver) 并设为主版本"`（`.success`）或 `"已生成 v\(ver)，但设为主版本失败：\(store.lastError ?? "请稍后重试")"`（`.warning`））。
3. **视图端停止乐观清空与提前触觉**：
   - `MasonryGalleryView` 批量移动（`1563`）、批量恢复/软删（`2447, 2466`）、批量永久删除（`1656`）、`BatchBoardPickerSheet`（`3078`）、`MergeIntoVersionStackSheet`（`358, 403`）：改为 `await` 成功后再 `store.isMultiSelectMode = false; store.selectedAssetIDs.removeAll()` 与关闭 Sheet；失败保留选区，方便重试。
   - `InboxTriageView`（`253, 418, 466`）、`MobileVersionStackViews`（`554, 710, 805`）：移除点击瞬间的 `MobileHaptics.success()`；仅在成功返回后触发触觉、推进 `currentIndex` 或退出编辑态。
   - `AssetDetailView`：软删/永久删除（`364, 797, 3971`）等待成功后再 `dismiss()`；保存备注（`3835`）成功后再更新 `loadedNotesBaseline`。
   - `MoodboardStudioView.swift:900-906, 1063-1068`：`flushPendingSaveAsync() async -> Bool`；若前序保存失败则中止追加并保留本地脏画布，避免 `loadBoard()` 覆盖未保存修改。

### 1.5 边界情况

- **版本栈级联传播时的计数语义**：移动 1 个折叠版本栈（含 3 个版本）时，Core 返回 `updated.count == 3`，但用户选择的是 1 项代表。Toast 必须以 `matchedRequestedCount`（1 项）为准，不可误报“已移动 3 项”。
- **部分成功**：批量选 5 项移动，其中 2 项已被他端同步删除，`engine.updateAssets` 返回 3 项。应提示 `"已将 3 项归档到「X」（另有 2 项已不存在）"`，且撤销按钮只恢复这 3 项。
- **并发防重入**：批量操作 Sheet（移动 / 加情绪板 / 合并）在 `await` 期间应禁用提交按钮，防止双击重复提交。

---

## 议题二：「视频」筛选包含视频书签（全链路 `matchesMediaKindFilter`）

### 2.1 共享 Core 契约与 macOS 参考

- **跨端硬规范**（`.trellis/spec/cross-platform/index.md:256`）：选中 `.video` 时必须同时匹配 `webBookmark` 中 `socialPost.hasVideo == true`、`socialPost.platform` 为 `youtube` / `bilibili`（不区分大小写）或 `webPage.hasVideo == true` 的素材；所有 Apple 端 SQL、内存筛选、智能文件夹与版本栈折叠必须统一复用同一判定。
- **Core API**：
  - `AssetRecord.isVideoBookmark`（`Sources/CharkleCore/Contracts/CoreModels.swift:2776-2782`）
  - `AssetRecord.matchesMediaKindFilter(_:)`（`Sources/CharkleCore/Contracts/CoreModels.swift:2784-2786`）
  - `FilterCriteria.isCompatibleWithFoldedPrimary(_:allowedFolderSubtreeIDs:)`（`Sources/CharkleCore/Contracts/CoreModels.swift:2744-2771`，第 `2763` 行已调用 `candidate.matchesMediaKindFilter(kinds)`）
  - `AssetRecord.foldVersionStacks(_:onlyTrashed:criteria:cachedPrimaryByGroupID:allowedFolderSubtreeIDs:additionalCompatibilityPredicate:)`（`Sources/CharkleCore/Contracts/CoreModels.swift:2791-2850`）
  - `SmartFolderRule.matches`（`Sources/CharkleCore/Contracts/CoreModels.swift:2409`，已调用 `asset.matchesMediaKindFilter(mediaKinds)`）
  - `LibraryDatabase.fetchAssets` SQL（`Sources/CharkleCore/Database/LibraryDatabase.swift:651-671`，已正确包含视频书签）
- **macOS 参考**：
  - `Sources/CharkleApp/Stores/LibraryStore.swift:474`：内存重筛明确使用 `asset.matchesMediaKindFilter(criteria.kinds)`。
  - `Sources/CharkleApp/Stores/LibraryStore.swift:567-571`, `639-643`：版本栈折叠统一委托给 Core 的 `AssetRecord.foldVersionStacks(..., criteria: requestedFilter, cachedPrimaryByGroupID: ..., allowedFolderSubtreeIDs: ...)`。

### 2.2 全量盘点 iOS 媒体类型过滤与内存集合路径

经全量扫描 `ios/CharkleMobile/` 所有 `mediaKind` / `criteria.kinds` / `inboxAssets` / `FilterCriteria` 引用，共识别出以下 5 条相关路径：

| # | 文件与行号 | 当前实现 | 问题诊断 |
|---|---|---|---|
| 1 | `ios/CharkleMobile/Stores/MobileAppStore.swift:445-495` (`isCompatibleWithActiveScope` + `applyUnfoldedAssets`) | 折叠 `raw` 后，用 `stackMembersByGroupID[gid]` 的全局主版本替换代表时，仅校验 `isCompatibleWithActiveScope(primary)`（只看 `scope`：回收站/收件箱/文件夹/未标记/智能文件夹），**完全未检查 `criteria.kinds`、`shape`、`minRating`、`tags`、`onlyPinnedOffline`** | **高危漏洞**：筛选「视频」时，若某版本栈的全局主版本是 `.image` 而次版本是 `.video`（或视频书签），SQL 正确查出了次版本，但内存折叠会将其强行替换成不满足「视频」条件的 `.image` 主版本；反向若后续任何内存重筛不走 `matchesMediaKindFilter` 也会把视频书签丢掉 |
| 2 | `ios/CharkleMobile/Views/InboxTriageView.swift:31-33, 74-90` + `MobileAppStore.swift:1188, 497-514` + `MasonryGalleryView.swift:957-959, 1212-1219` | `store.inboxAssets` 始终由无筛选的 `FilterCriteria(onlyInbox: true)` 拉取；`InboxTriageView` 在 `mode == .grid` 时把 `assetsOverride: store.inboxAssets` 传给 `MasonryGalleryView` 并设置 `showPhotosFloatingHeader: false`，于是渲染了 `FilterBarView(store: store, ...)` | **高危断层**：用户在收件箱瀑布流点击 `FilterBarView` 筛选「视频」（或搜词、颜色、评分、排序）时，虽然改写了 `store.criteria` 并触发 `reloadAssets()`，但 `MasonryGalleryView.displayedAssets` 因 `assetsOverride != nil` 始终返回未过滤的 `store.inboxAssets`，导致「视频」筛选在收件箱瀑布流完全失效！且注意 iPhone 底部 Tab 切到 `.inbox` 时 `store.scope` 仍是素材库 Tab 的 scope（`RootShellView.swift:425-452`），iPad 则切到 `store.scope = .inbox`（`RootShellView.swift:248`） |
| 3 | `ios/CharkleMobile/Stores/MobileAppStore.swift:1059-1068`, `1134-1141`（语义搜索合并） | `engine.semanticSearch(query:criteria:)` 复用 `snapshotCriteria`，但合并后的 `merged` 经过 `applyUnfoldedAssets(merged)` | 间接受路径 #1 影响；修复 #1 时需把 `snapshotCriteria` 透传给 `applyUnfoldedAssets(_:criteria:)` |
| 4 | `ios/CharkleMobile/Views/FilterBarView.swift:818-823`, `1296-1320`（`VisualSearchTabView`） | 写入 `store.criteria.kinds` → `store.reloadAssets()` → 展示 `store.assets` | SQL 路径已支持视频书签，内存折叠间接受 #1 影响 |
| 5 | `ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift:68-89`（紧凑视图 `全部 / 文档 / 媒体`） | `documentCount` 按 `mediaKind == .document`，`media` 按 `mediaKind != .document` | **无缺陷**：视频书签 `mediaKind == .webBookmark != .document`，自动归入「媒体」；无需改动，测试覆盖即可 |

（其余 `mediaKind ==` 均位于 `AssetDetailView.swift` / `MasonryGalleryView.swift` / `MobileCompactIndexGalleryView.swift` / `MobileDocumentReaderAndDiffView.swift` 的媒体渲染器选择、封面角标、图标映射与本地视频提取能力分支，不属于筛选路径。）

### 2.3 改造方案与状态归属

1. **版本栈折叠全面切齐 Core 权威实现（`MobileAppStore.swift`）**：
   - 将 `applyUnfoldedAssets(_ raw: [AssetRecord], criteria activeCriteria: FilterCriteria? = nil, mergeIntoStackLookup: Bool = true)` 改造为直接调用 Core 的 `AssetRecord.foldVersionStacks`：
     - 构造 `let effective = activeCriteria ?? effectiveCriteria()`。
     - 预计算 `cachedPrimaryByGroupID: [UUID: AssetRecord]`（从 `stackMembersByGroupID` 用 `AssetVersionStackMetadata.resolvePrimaryAsset` 解析）。
     - 若 `case .folder(let rootID) = scope`，传入 `allowedFolderSubtreeIDs = folderSubtreeIDSet(rootID: rootID)`。
     - 若 `case .smartFolder(let smartID) = scope`，通过 `additionalCompatibilityPredicate` 校验 `smart.rule.matches($0)`。
     - 补充 `effective.minRating`、`effective.shape`、`effective.tags`（若 `FilterCriteria.isCompatibleWithFoldedPrimary` 未涵盖 `shape`/`minRating`/`tags`，一并在 `additionalCompatibilityPredicate` 或扩展 `isCompatibleWithFoldedPrimary` 中校验；`effective.kinds` 已由 `CoreModels.swift:2763` 的 `candidate.matchesMediaKindFilter(kinds)` 原生覆盖！）。
   - 同时保留 `lastAppliedCriteria`（或 `effectiveCriteria()`），确保 `recomputeFoldedLists()` 与 `applyHydratedAsset(_:)` 重算折叠时同样遵守当前 `criteria.kinds` 等筛选条件。
2. **收件箱内存筛选闭环与统一辅助函数（`MobileAppStore.swift` + `InboxTriageView.swift`）**：
   - 在 `MobileAppStore` 提供纯函数/计算接口 `filteredAssets(_ source: [AssetRecord], matching filter: FilterCriteria) -> [AssetRecord]`（或直接在 `MobileAppStore` 维护 `inboxCriteria` / `filteredInboxAssets`），规则如下：
     - **媒体类型筛选必须调用 `asset.matchesMediaKindFilter(filter.kinds)`**（与 Core SQL 1:1 一致，覆盖本地 `.video`、抖音/X/小红书等 `socialPost.hasVideo`、YouTube/B站不区分大小写、`webPage.hasVideo`）。
     - 同时处理 `shape`、`minRating`、`onlyPinnedOffline`、`tags`、`selectedColorHex`（基于 `dominantColors` CIELAB 容差 `colorTolerance`）、`searchQuery`（标题/文件名/备注/标签/OCR 匹配）以及 `sortBy`（含 `.custom` 走 `CustomAssetOrderEngine.applyCustomOrder`）。
   - **iPhone 与 iPad 收件箱状态隔离**：
     - 推荐方案：当 `InboxTriageView` 处于 `mode == .grid` 时，有两种洁净实现：
       - **方案 2A（推荐，最小心智负担 + 零 Tab 污染）**：为收件箱瀑布流使用 `store.filteredInboxAssets`（或 `InboxTriageView` 在 iPad `scope == .inbox` 时直接不传 `assetsOverride` 复用 `store.assets`；在 iPhone `.inbox` Tab 时由 `store.filteredInboxAssets(using: store.criteria)` 经过同一 `matchesMediaKindFilter` 过滤并在 `InboxTriageView` 头部显示活跃筛选计数）。更进一步，若 `store.filteredInboxAssets` 对收件箱走 `engine.fetchAssets(matching: inboxEffectiveCriteria)`（带 `onlyInbox = true` + 当前 `criteria`），则 FTS5/拼音/CIELAB/视频书签 SQL 语义与主库 **100% 字节级一致**，且折叠时经由 `AssetRecord.foldVersionStacks(..., criteria: inboxEffectiveCriteria, ...)`，既彻底根除 `InboxTriageView` 筛选失效，又不破坏 iPhone 切回素材库 Tab 时主库的 `store.assets`！
       - **方案 2B（纯内存兜底）**：若保留 `store.inboxAssets` 全量缓存供 `triage` 逐张归档不受筛选干扰，则在 `mode == .grid` 中当 `store.hasActiveFilters || store.criteria.sortBy != .newest` 时对 `store.inboxAssets` 应用内存筛选/排序——**必须调用 `asset.matchesMediaKindFilter(store.criteria.kinds)`** 且走 `CustomAssetOrderEngine.applyCustomOrder`。
     - 推荐**组合落地**：`triage` 模式始终看未筛选的 `store.inboxAssets`（保证待整理总数稳定），`grid` 模式按 `inboxQuery = store.criteria`（强制 `onlyInbox = true`）查询或内存过滤（均通过 `matchesMediaKindFilter` + `foldVersionStacks` + `applyCustomOrder`），并确保在收件箱内点选 `FilterBarView` 立即刷新收件箱网格。

### 2.4 边界情况

- **视频书签子版本 + 图片主版本栈**：勾选「视频」后，列表保留视频书签代表，不得被替换回图片主版本；取消勾选「视频」后恢复显示图片主版本。
- **空 `kinds` 集合**：`criteria.kinds.isEmpty` 时不过滤类型。
- **组合筛选**：同时勾选「视频」+「文档」时，应命中 `.video`、所有 `isVideoBookmark == true` 的 `.webBookmark`，以及 `.document`。
- **同步增量更新**：`applyHydratedAsset(_:)` 或 `recomputeFoldedLists()` 在同步回包刷新列表时，不得让已过滤的「视频」列表重新漏入非视频主版本或丢失视频书签。

---

## 议题三：自定义拖拽排序（Custom Drag-to-Reorder Sort）

### 3.1 当前 iOS 状态与 macOS 参考（`7dbcc18`）

- **当前 iOS 缺口**：
  - 4 处 UI 菜单已暴露 `SortOrder.custom`（`「自定义」`），但全部直接写 `store.criteria.sortBy = next; Task { await store.reloadAssets() }`，无任何自定义排序逻辑、也未持久化 `sortBy`：
    1. `ios/CharkleMobile/Views/MasonryGalleryView.swift:2045-2055`（iPad 顶栏 `…` 菜单）
    2. `ios/CharkleMobile/Views/FilterBarView.swift:522-532`（`FilterBarView` 菜单）
    3. `ios/CharkleMobile/Views/FilterBarView.swift:706-716`（`FilterOptionsSheet`）
    4. `ios/CharkleMobile/Views/FilterBarView.swift:1259-1273`（`VisualSearchTabView` 快捷排序菜单）
  - Core SQL（`Sources/CharkleCore/Database/LibraryDatabase.swift:717-718`）对 `.custom` 返回 `a.created DESC`（故意把自定义排序交由客户端内存应用 `CustomAssetOrderEngine.applyCustomOrder`）。
  - `MobileAppStore.swift` 目前既无 `customAssetOrder: [UUID]`，也未持久缓存 `allNonTrashedAssets`（但 `reloadAll()` 在 `1189` 行已经拉取了 `fetchedAllForStacks = FilterCriteria(includeSubfolders: true)`，可直接顺手缓存为 `allNonTrashedAssets`！）。
  - 卡片现有拖放语义：
    - `MasonryGalleryView.swift:1441-1445`（画廊背景 `.dropDestination(for: URL.self)` → 导入外部文件/URL）
    - `MasonryGalleryView.swift:2716-2725`（卡片 `.dropDestination(for: URL.self)` → 导入并叠入版本栈）
    - `MasonryGalleryView.swift:2711-2715`（卡片 `.contextMenu` → 长按上下文菜单）
    - `MasonryGalleryView.swift:1446-1449`（多选横划扫选 `dragMultiSelectGesture`）
    - `MobileCompactIndexGalleryView.swift:292-296, 700-722`（紧凑视图 `.onDrag` 导出原文件 + `.dropDestination(for: URL.self)` 导入叠入版本栈）
- **macOS 参考（`7dbcc18`）**：
  - `Sources/CharkleApp/Stores/LibraryStore.swift:143-166`, `685-780`：
    - `UserDefaults` 双键：`com.charkle.customAssetOrder.v1`、`com.charkle.gallerySortOrder.v1`。
    - `applyCustomOrderIfNeeded(_:sortBy:)` 仅在 `sortBy == .custom && !customAssetOrder.isEmpty` 时应用 `CustomAssetOrderEngine.applyCustomOrder`。
    - `reorderCustomAssets(draggedIDs:targetAssetID:zone:) -> CustomReorderOutcome`：基于全库非回收站资产构建基线 → 计算重排 → 立即更新 `customAssetOrder`、落盘、切 `.custom`、就地重排 `assets`（0 闪烁），并返回 `(changed, previousSortBy, previousCustomOrder)` 供撤销。
    - `restoreCustomSortState(order:sortBy:)` 支持一键撤销。
  - `Sources/CharkleApp/Views/MainWindowView.swift:983, 1217, 4548-4573`：回收站禁用重排；首次从非 `.custom` 排序拖拽时弹出 `"已切换为自定义排序"` + `"撤销"` Toast。
  - `Sources/CharkleCanvas/VirtualizedMasonryView.swift:4685-4875`：内部拖拽缓存 ID、3pt accent 插入指示线、需求驱动 60Hz `RunLoop.common` 边缘自动滚动。

### 3.2 Core 可直接复用的纯引擎 API

全部位于 `Sources/CharkleCore/Contracts/CustomAssetOrder.swift`（零 AppKit 依赖，已支持 iOS 直接编译使用）：

- `CustomAssetOrderEngine.normalize(_ ids: [UUID]) -> [UUID]`
- `CustomAssetOrderEngine.applyCustomOrder(_ assets: [AssetRecord], customOrder: [UUID]) -> [AssetRecord]`
- `CustomAssetOrderEngine.sortByBuiltInOrder(_ assets: [AssetRecord], sortBy: SortOrder) -> [AssetRecord]`
- `CustomAssetOrderEngine.buildFullBaselineOrder(visibleAssets:allNonTrashedAssets:previousSortBy:previousCustomOrder:) -> [UUID]`
- `CustomAssetOrderEngine.resolveReorderZone(point:rect:axis:sourceIndex:targetIndex:isSingleDrag:sourceIndices:) -> AssetReorderZone`
- `CustomAssetOrderEngine.computeReorderedIDs(currentOrderedIDs:draggedIDs:targetAssetID:zone:) -> (order: [UUID], changed: Bool)`
- `CustomAssetOrderEngine.computeEdgeAutoScrollDelta(pointerY:topBoundary:bottomBoundary:) -> CGFloat`

### 3.3 触屏 + iPad 指针重排 UX 设计（与导入/叠入/菜单/扫选零冲突）

#### 手势与交互冲突矩阵

| 现有交互 | 冲突原因 | 共存隔离策略 |
|---|---|---|
| 卡片 `.contextMenu`（长按） | 触屏长按默认先触发预览菜单，直接叠 `LongPressGesture` 会互相打断或卡死 | 提供显式**「排序模式」（`isReorderMode`）**（暂停 `.contextMenu`）+ 长按菜单入口「调整顺序」；iPad 指针模式通过悬停抓手/直接拖拽触发，无需长按 |
| 卡片 `.dropDestination(for: URL.self)`（导入/叠入版本栈） | 若内部重排使用 `URL` 拖拽载体，会误触发 `importDroppedURLs(ontoStackTargetID:)` 造成重复导入或误叠版本栈 | **物理隔离**：① 瀑布流内部重排采用自有手势/UIKit 桥接（不走 `URL` drop）；② 若结合系统 Drag & Drop（iPad 跨分屏场景），使用私有 `UTType`（`com.charkle.internal-asset-reorder`）或会话标记 `isInternalReorderActive`，`.dropDestination(for: URL.self)` 在内部重排态直接 `return false` |
| 多选横划扫选（`dragMultiSelectGesture`） | 多选态下手指水平拖动用于连选 | `isReorderMode` 与 `isMultiSelectMode` 互斥；或允许在多选态下通过“进入排序 / 拖动选中项”显式切换，绝不在同一手势里混用扫选与重排 |
| 两指无极捏合缩放（`GalleryScrollPinchBridge`） | 拖拽期间双指可能误触发缩放 | 当 `activeReorderSession != nil` 时禁用 `GalleryScrollPinchBridge`（`isEnabled: ... && !isActivelyReordering`）与 `ScrollView` 手指滚动（`.scrollDisabled(isActivelyReordering)`），仅由边缘自动滚动驱动 `UIScrollView` |
| 紧凑视图 `.onDrag` 导出原文件 | 常态拖动行向外分享原文件（含 `fileURL`）可能误落到自身另一行的 `.dropDestination(for: URL.self)` | 常态下记录本地外拖会话标志防自我回落；排序模式下禁用外部 `.onDrag`、行尾显示标准 `line.3.horizontal` 拖动手柄 |

#### 推荐分形态交互设计

1. **通用触屏主力流（iPhone + iPad 均支持）：「调整顺序」编辑排序模式（`store.isReorderMode`）**
   - **进入入口（3 处低门槛入口，回收站不可用）**：
     - 在排序菜单选择「自定义」时，顶部浮动提示条（或顶栏胶囊）出现 `调整顺序` / `完成` 按钮；
     - 在画廊 `…` 菜单（iPad 顶栏 / `FilterBarView`）增加「调整顺序」（`arrow.up.arrow.down`）切换项；
     - 在卡片 `.contextMenu`「更多操作」中增加「调整顺序」（点按即进入排序模式并高亮提示当前卡片，自动允许在任意排序下发起重排）。
   - **排序模式视觉态**：
     - 顶栏固定显示紧凑 Liquid Glass 胶囊提示（`拖动调整顺序` + `完成` 按钮，同时禁用顶栏自动回缩 `shouldPinFloatingHeader`）。
     - 每张卡片左上/右上角显示克制的 4pt 圆角抓手徽章（或极轻边框提示，不加廉价抖动动画；严格遵守 `MobileUIParityRegressionTests` 字体 `>= 12pt`、零 `·`、对齐圆角栅格）。
   - **触屏抬起与落位反馈（基于现有 `VirtualizedMasonrySnapshot` 精确几何）**：
     - **零延迟抬起**：在 `isReorderMode == true` 时，利用挂载到 `ScrollView` 底层 `UIScrollView` 的轻量 UIKit 手势桥接（复用 `GalleryScrollPinchBridge` 已有的 `enclosingScrollView` 查找模式），绑定 `UILongPressGestureRecognizer(minimumPressDuration: 0.16)`（确保短划仍能正常顺滑滚动瀑布流，按住 `0.16s` 即进入抬起态并 `MobileHaptics.medium()`）。
     - **悬浮拖拽代理卡**：在 `ZStack` 最顶层渲染 1 张跟随手指坐标的半透明抬起缩略图代理（`scaleEffect(1.04)` + 柔和投影），原卡片位置降低不透明度至 `0.28` 作为占位。
     - **精确目标命中与 3pt 插入指示线**：
       - 手指位置转内容坐标 `contentPoint = CGPoint(x: viewportPt.x, y: viewportPt.y + liveScrollY)`。
       - 用 `snapshot.closestAssetID(to: contentPoint)` 找到最近目标卡及其 `rect`。
       - 调用 `CustomAssetOrderEngine.resolveReorderZone(point: contentPoint, rect: targetRect, axis: .masonry, sourceIndex: srcIdx, targetIndex: tgtIdx, isSingleDrag: draggedIDs.count == 1, sourceIndices: srcIndices)` 算出 `.before` / `.after`。
       - 在目标卡左侧（`.before`）或右侧（`.after`）绘制 `3pt` 宽、`MobileTheme.accent(for: colorScheme)` 垂直胶囊指示线（两端带小圆点，与 macOS `VirtualizedMasonryView` 视觉一致）；若单列模式（`colCount == 1`）则改为上边（`.before`）/ 下边（`.after`）水平指示线！
     - **需求驱动 60Hz 边缘自动滚动**：
       - 手指靠近顶部/底部 `52pt` 热区时，由 `CustomAssetOrderEngine.computeEdgeAutoScrollDelta(pointerY:topBoundary:bottomBoundary:)` 计算每帧步进，通过 60Hz `Timer`（`RunLoop.main, .common`）直接驱动 `UIScrollView.contentOffset.y`，同步更新 `scrollTracker.liveScrollY`、`viewportBucket` 与当前命中目标；手指离开热区或松手时立即 `invalidate()`（闲置 0% CPU）。
     - **松手提交与撤销**：
       - 松手调用 `store.reorderCustomAssets(draggedIDs:targetAssetID:zone:)`。
       - 仅当 `outcome.changed == true` 时触发 `MobileHaptics.light()` 并以平滑 spring（遵守 `reduceMotion`）落位；若 `outcome.previousSortBy != .custom`，弹出带 `"撤销"` 按钮的 Toast：`"已切换为自定义排序"`（点击调用 `store.restoreCustomSortState(order:sortBy:)`）。
2. **iPad 外接鼠标 / 触控板指针增强（无需先切排序模式）**：
   - 借助 `.onHover`（iPadOS 18+ 原生支持指针悬停）：当指针悬停在非回收站卡片上时，卡片右上角浮现一个轻量化 28×28 拖拽抓手图标（`line.3.horizontal`）。
   - 用户直接按住该抓手拖动（或 `isReorderMode` 下拖动卡片任意区域）即可触发同一套内部重排引擎，无需打开菜单即可随时重排；而在卡片主体上按住拖往其他 App 或接收外部 `URL` 拖入叠入版本栈均不受任何干扰。
3. **紧凑视图（`MobileCompactIndexGalleryView`）重排**：
   - 在 `isReorderMode == true` 时：
     - 隐藏/禁用外部 `.onDrag` 导出，行尾展示 `line.3.horizontal` 拖动手柄。
     - 单列模式（`columns == 1`）按竖向 `before`/`after` 指示横线，双列 Bento 模式（`columns == 2`）复用 `resolveReorderZone(..., axis: .horizontal)` 左右指示竖线，共享同一套 `store.reorderCustomAssets` 与 `UserDefaults` 持久化。

### 3.4 持久化、同步策略与筛选目录基线规则

1. **持久化（对齐 macOS / Windows，本地优先、不动线协议）**：
   - 键名遵循 `MobileAppStore.swift:115-123` 命名风格：
     - `com.charkle.mobile.customAssetOrder.v1`（`[String]`，规范化去重后的大写 UUID 字符串数组）
     - `com.charkle.mobile.gallerySortOrder.v1`（`String`，`SortOrder.rawValue`，`.newest` 时移除键）
   - `MobileAppStore.init` 启动恢复 `customAssetOrder` 与 `criteria.sortBy`；提供统一 `setSortOrder(_ order: SortOrder) async`（替换全代码 4 处裸写 `store.criteria.sortBy = next`）。
   - `permanentlyDelete(ids:)` 成功后同步从 `customAssetOrder` 剔除已删除 UUID 并写回 `UserDefaults`（对齐 Windows `libraryStore.ts:1338`），避免持久化数组长期累积僵尸 ID。
   - **同步边界**：macOS 与 Windows 均未将 `customAssetOrder` 写入 `/.charkle/` 同步协议（仅本机持久）。本任务严守 `.trellis/spec/cross-platform/index.md` §1 契约，**不修改 `/.charkle/` 线协议**；若后续需要跨设备同步自定义排序，另立跨五端协议任务。
2. **筛选目录基线规则（Filtered-Folder Baseline Rules）**：
   - **全库缓存来源（零额外 SQL 开销）**：`MobileAppStore.reloadAll()` 第 `1189` 行已经执行 `engine.fetchAssets(matching: FilterCriteria(includeSubfolders: true))` 拉取了全库非回收站素材 `allActive`。将其持久化为 `private(set) var allNonTrashedAssets: [AssetRecord] = []`（并在 `patchAssets` / `permanentlyDelete` / `applyHydratedAsset` 中同步更新/剔除）。
   - **折叠后的全库基线**：因为画廊展示的是折叠版本栈后的代表资产，传入 `CustomAssetOrderEngine.buildFullBaselineOrder` 时，需将 `allNonTrashedAssets` 按同样的版本栈折叠规则（`AssetRecord.foldVersionStacks(allNonTrashedAssets)`）得到全库代表集合，确保 `visibleAssets` 中的每个 `id` 都能在 `allNonTrashedAssets` 中稳定对应槽位。
   - **精确保护筛选外顺序**：
     - 在目录 A（或标签/颜色/视频筛选）中拖动卡片时，`buildFullBaselineOrder` 先按 `previousSortBy`（若原本就是 `.custom` 则按 `previousCustomOrder`）排全库，再把当前 `visibleAssets` 的视觉顺序精准回填到它们原有槽位，最后仅对被拖卡片做 `computeReorderedIDs`。
     - 结果：目录 B、收件箱、其他筛选外素材的相对顺序 **100% 保持原位**，绝不会被打散或沉底。
   - **新导入素材浮顶**：新入库素材尚未出现在 `customAssetOrder` 中，`CustomAssetOrderEngine.applyCustomOrder` 会让它们自然停留在最顶部（按最新添加倒序），用户立即可见。
   - **版本栈切换主版本后的顺序稳定性**：若栈内 `v1` 在 `customAssetOrder` 中排第 3 位，用户后来把 `v2` 设为主版本，为避免该栈卡片突然跳到顶部（因为 `v2.id` 不在 `customAssetOrder`），可在 `setPrimaryVersion` 成功时把 `customAssetOrder` 中同栈旧代表 ID 就地替换为新主版本 ID（或去重合并）！这是一个非常高价值的细节优化。

### 3.5 边界情况

- **回收站 / 搜图相关性 / 空或单项列表**：`scope == .trash` 或 `displayedAssets.count < 2` 时隐藏/禁用排序模式入口与重排回调；在 `selectScope(.trash)` 或切换到其他 Scope/Tab 时自动退出 `isReorderMode`。
- **`MasonryLayoutCache` 缓存失效**：`MobileAppStore.assets` 赋值会递增 `assetsMutationVersion`，但 `QuickArrayStamp`（`MasonryGalleryView.swift:199-205`）仅采样首/中/尾 ID，**如果仅交换中间两个非首/中/尾的相邻卡片且指针地址复用，可能命中过期快照**！由于 `assetsMutationVersion` 是递增 `UInt64` 且 `snapshot(...)` 校验 `lastAssetsVersion`，只要重排修改 `store.assets` 就会递增 `assetsMutationVersion` 并强制失效缓存——但务必确认 `MasonryLayoutCache.snapshot` 确实优先比较 `assetsVersion != lastAssetsVersion`（实现阶段需核验 `MasonryGalleryView.swift:240-290`）。
- **单列模式（iPhone 1 列）指示线方向**：1 列瀑布流卡片上下排列，`.before` / `.after` 应渲染在目标卡顶部/底部水平线，而不是左右竖线；多列（`>= 2`）渲染左右竖线。
- **拖拽中途 App 退后台 / 旋转屏幕 / 视图消失**：在 `onDisappear`、`onChange(of: proxy.size.width)`、`onChange(of: isTabActive)` 时强制取消活动拖拽会话并停止自动滚动 Timer。

---

## 测试与验证策略

### 1. Core 单元测试（`swift test`）

在 `Tests/CharkleTests/VisualCompareAndCustomReorderTests.swift`（及 `Tests/CharkleTests/LibraryDatabaseTests.swift`）补充纯 Core 自动化用例：
- **视频书签折叠兼容性**：构造包含 `.image`（`isPinnedPrimary: true`）与 `.webBookmark`（抖音 `hasVideo: true` / YouTube / Bilibili / `webPage.hasVideo: true`）的版本栈，验证 `AssetRecord.foldVersionStacks(..., criteria: FilterCriteria(kinds: [.video]), cachedPrimaryByGroupID: ...)` **不会**用图片主版本替换掉视频书签。
- **`LiveCharkleEngine.updateAssets` 真实命中计数**：验证传入 `[existingID, vanishedID]` 返回 1 项、`[vanishedID]` 返回 `[]`；传入折叠栈主版本移动文件夹时 `updated.count == stackSize` 而显式命中 `matchedRequestedIDs.count == 1`。
- **`CustomAssetOrderEngine` iOS 场景**：验证版本栈主版本 ID 替换后的顺序保位、收件箱子集重排不打乱已归档文件夹顺序、以及永久删除清理僵尸 ID 后的幂等性。

> 运行命令（禁止污染默认 `.build` 时可指定临时目录）：
> ```bash
> swift test --scratch-path /tmp/charkle-ios-test --filter "VisualCompareAndCustomReorderTests|MobileUIParityRegressionTests|MobileLibraryOutcomesFilterSortTests"
> ```

### 2. iOS 源码静态断言回归测试（`Tests/CharkleTests/MobileLibraryOutcomesFilterSortTests.swift`）

遵循 `Tests/CharkleTests/MobileUIParityRegressionTests.swift` 的源码读取模式（`#filePath` 定位仓库根目录），补充以下高信号契约测试：
- **真实操作回执**：
  - `MobileAppStore.swift`：`patchAssets` 检查 `!patch.assetIDs.isEmpty` 与 `!updated.isEmpty` 并刷新；`addAssets(_:toBoard:)` 返回 `Bool` 且检查 `saveBoardDocument` 非 `nil`；`setPrimaryVersion` / `unstackAsset` / `createVersionStack` / `joinVersionStack` 返回 `Bool` 并校验非空。
  - `MobileDocumentReaderAndDiffView.swift`：不再出现 `try? await store.engine.manageVersionStack(.setPrimary`；两处合并均区分设主版成功/失败文案。
  - `MasonryGalleryView.swift`：批量移动/软删/恢复 Toast 使用真实命中数而非提前清空选区 + `ids.count`；`BatchBoardPickerSheet` 等待 `addAssets` 返回 `true` 才 `onDone()`。
- **视频筛选一致性**：
  - `MobileAppStore.swift`：折叠替换复用 `AssetRecord.foldVersionStacks` / `matchesMediaKindFilter`；全 `ios/CharkleMobile/` 不存在裸写 `criteria.kinds.contains(.*mediaKind)`。
  - `InboxTriageView.swift`：瀑布流模式不再绕过 `criteria` 硬传未过滤 `store.inboxAssets`。
- **自定义拖拽排序与 UI 卫生**：
  - `MobileAppStore.swift`：引入 `CustomAssetOrderEngine`、`com.charkle.mobile.customAssetOrder.v1` / `com.charkle.mobile.gallerySortOrder.v1`、`setSortOrder(_:)`、`reorderCustomAssets`、`restoreCustomSortState`，以及永久删除时清理 `customAssetOrder`。
  - 4 处排序菜单（`MasonryGalleryView.swift` + `FilterBarView.swift` ×3）全部走 `store.setSortOrder`，无裸写 `store.criteria.sortBy =`。
  - `MasonryGalleryView.swift` 保留 `.dropDestination(for: URL.self)` 导入/叠入版本栈路径并在内部排序态隔离；且全量通过既有 `MobileUIParityRegressionTests`（零 `·`、字体 `>= 12pt`、圆角栅格、无禁用紫/暖纸色）。

### 3. iOS Simulator 编译门禁

```bash
xcodebuild -project ios/CharkleMobile.xcodeproj \
  -scheme CharkleMobile \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/charkle-ios-sim-dd \
  CODE_SIGNING_ALLOWED=NO \
  build
```

### 4. 手动模拟器 / 真机验收要点（iPhone Compact + iPad Regular）

1. **回执**：构造已删除目标或保存失败，确认不弹绿色成功 Toast、不丢多选区；文档合并后设主版失败时提示警告且新版本仍可阅读。
2. **视频筛选**：在主库、子文件夹、搜图 Tab、收件箱瀑布流分别勾选「视频」，确认本地视频 + YouTube/B站/抖音视频/含视频网页书签全部保留，刷新与折叠版本栈后不丢失。
3. **自定义排序**：在子文件夹拖拽两张卡片，验证弹出“已切换为自定义排序 + 撤销”；切回“全库素材”确认其他文件夹相对顺序未乱；重启 App 后顺序与排序方式持久保留；在常态下向卡片拖入外部文件仍正常归入历史版本。

---

## 有序实施清单（含规模评估 S / M / L）

| 步骤 | 任务 | 主要涉及文件 | 规模 | 依赖 |
|---|---|---|---|---|
| 1 | **重构 `MobileAppStore` 真实操作回执契约**：升级 `patchAssets -> AssetPatchOutcome?`、`addAssets(_:toBoard:) -> Bool`、`performVersionStackMutation` + `setPrimaryVersion/unstackAsset/joinVersionStack/createVersionStack/updateVersionStackMetadata -> Bool`、`permanentlyDelete -> Bool`、`deleteFolder` 后代目录判断 | `ios/CharkleMobile/Stores/MobileAppStore.swift` | **M** | 无 |
| 2 | **接入全部视图层真实回执与取消乐观清空**：修复 `MasonryGalleryView`（批量移动/恢复/软删/硬删/`BatchBoardPickerSheet`）、`MobileDocumentReaderAndDiffView`（消除两处 `try?` 设主版）、`InboxTriageView`、`MobileVersionStackViews`、`AssetDetailView`、`MoodboardStudioView` | `MasonryGalleryView.swift`, `MobileDocumentReaderAndDiffView.swift`, `InboxTriageView.swift`, `MobileVersionStackViews.swift`, `AssetDetailView.swift`, `MoodboardStudioView.swift` | **M** | 步骤 1 |
| 3 | **补齐「视频」筛选与版本栈折叠一致性**：`MobileAppStore.applyUnfoldedAssets` 改用 Core `AssetRecord.foldVersionStacks` + `isCompatibleWithFoldedPrimary`（含 `matchesMediaKindFilter`）；修通 `InboxTriageView` 瀑布流筛选与排序（保证 iPhone/iPad Tab 隔离且复用 `matchesMediaKindFilter`） | `MobileAppStore.swift`, `InboxTriageView.swift` | **M** | 步骤 1 |
| 4 | **`MobileAppStore` 接入 `CustomAssetOrderEngine` 与持久化**：缓存 `allNonTrashedAssets`、`customAssetOrder` + `sortBy` 读写 `UserDefaults`、实现 `setSortOrder` / `reorderCustomAssets` / `restoreCustomSortState`、永久删除清理僵尸 ID、切换主版本同步保位，并统一 4 处排序菜单调用 `setSortOrder` | `MobileAppStore.swift`, `MasonryGalleryView.swift`, `FilterBarView.swift` | **M** | 步骤 3 |
| 5 | **实现瀑布流与紧凑视图触屏 + iPad 指针拖拽重排 UX**：新增 `isReorderMode` 状态与入口、UIKit 抬起手势桥接 + 悬浮代理卡 + 3pt 插入指示线（单列横线/多列竖线）+ 60Hz 边缘自动滚动 + 首次切换自定义排序撤销 Toast；隔离外部 `URL` 叠入版本栈与紧凑视图拖动手柄 | `MasonryGalleryView.swift`, `MobileCompactIndexGalleryView.swift`, `FilterBarView.swift` | **L** | 步骤 4 |
| 6 | **补齐 Core 测试、iOS 源码断言回归测试与双端编译验证**：新增 `MobileLibraryOutcomesFilterSortTests.swift`、扩展 `VisualCompareAndCustomReorderTests.swift`，跑通 `swift test` 与 `xcodebuild` iOS Simulator 零警告构建 | `Tests/CharkleTests/MobileLibraryOutcomesFilterSortTests.swift`, `Tests/CharkleTests/VisualCompareAndCustomReorderTests.swift` | **S** | 步骤 1–5 |
