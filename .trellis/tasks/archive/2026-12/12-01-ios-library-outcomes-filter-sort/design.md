# Design：iOS 素材库回执、筛选与排序

## 契约

- `MobileAppStore.patchAssets(...) async -> AssetPatchOutcome?`：`AssetPatchOutcome { updatedAssets, requestedCount, matchedRequestedIDs }`；`nil` 表示失败（已提示、已刷新）。保留 `String?` 静态文案重载以减小视图改动面。
- `addAssets(_:toBoard:) async -> Bool`；`saveBoardDocument` 失败直接返回 `false`。
- 版本栈：`performVersionStackMutation(_:) async -> [AssetRecord]?` + 各公开方法 `-> Bool`（`@discardableResult`）；`setPrimaryVersion(assetID:showSuccessToast:)` 校验结果包含目标。
- `permanentlyDelete(ids:) -> Bool`、`deleteFolder(id:) -> Bool`。
- 折叠：`applyUnfoldedAssets` 内部改为 `AssetRecord.foldVersionStacks(...)`，以 `FilterCriteria.isCompatibleWithFoldedPrimary` + 作用域谓词（文件夹子树、智能文件夹规则）判定；`recomputeFoldedLists()` / `applyHydratedAsset(_:)` 复用同一 `lastAppliedCriteria`。
- 收件箱：`grid` 模式使用 `filteredInboxAssets`（内存过滤：`matchesMediaKindFilter` + 形状/评分/标签/颜色/搜索 + 排序含 `.custom`）；`triage` 模式保持 `inboxAssets`。
- 排序：`customAssetOrder: [UUID]`（键 `com.charkle.mobile.customAssetOrder.v1`）、`criteria.sortBy` 持久化（键 `com.charkle.mobile.gallerySortOrder.v1`）；`setSortOrder(_:)` 统一入口；`reorderCustomAssets(draggedIDs:targetAssetID:zone:) -> ReorderOutcome`；`restoreCustomSortState(order:sortBy:)` 供撤销；全库基线来自 `reloadAll()` 已拉取的全量非回收站素材折叠结果。

## 交互实现

- 瀑布流重排：`isReorderMode` 下，以 UIKit `UILongPressGestureRecognizer(minimumPressDuration: 0.16)` 桥接到底层 `UIScrollView`（复用 `GalleryScrollPinchBridge` 的查找方式）；顶层渲染抬起代理卡；命中用布局快照 `closestAssetID(to:)` + `CustomAssetOrderEngine.resolveReorderZone`；边缘滚动用 `computeEdgeAutoScrollDelta` + 按需 60Hz `Timer`（松手即停）。
- 冲突隔离：重排态禁用 `.contextMenu`、捏合桥接、滚动与 URL `.dropDestination`（返回 `false`）；与多选互斥。
- iPad 指针：`.onHover` 显示 28pt 抓手，抓手上的拖动直接进入同一重排会话。
- 紧凑视图：排序模式下行尾手柄，单列竖向 / 双列横向判定。
- 核验点：`MasonryLayoutCache.snapshot` 必须以 `assetsMutationVersion` 失效（避免中间两卡互换命中旧快照）。

## 取舍

- 回执契约集中在 Store，视图只按返回值收尾，避免每个视图各自判断。
- 自定义顺序只存本机，与 macOS / Windows 现状一致，不改线协议。
- 重排采用显式模式 + iPad 抓手，而不是常态长按拖动，避免与系统长按菜单和外部拖入冲突。

## 兼容与回滚

- 仅 iOS 侧改动（Core 只加测试）；macOS 不受影响。
- 三块（回执 / 筛选 / 排序）分组提交，可独立回退。
