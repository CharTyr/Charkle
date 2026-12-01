# Implement：iOS 素材库回执、筛选与排序

## 步骤

1. **Store 回执契约**：`patchAssets -> AssetPatchOutcome?`、`addAssets(_:toBoard:) -> Bool`、版本栈方法 `-> Bool`、`permanentlyDelete -> Bool`、`deleteFolder` 后代判断。
2. **视图收尾**：`MasonryGalleryView`（批量移动/恢复/软删/硬删、`BatchBoardPickerSheet`、`MergeIntoVersionStackSheet`）、`MobileDocumentReaderAndDiffView` 两处自动设主版、`InboxTriageView`、`MobileVersionStackViews`、`AssetDetailView`（删除后 dismiss、备注基线）、`MoodboardStudioView`（`flushPendingSaveAsync -> Bool`）。
3. **视频筛选**：`applyUnfoldedAssets` 改用 `foldVersionStacks`；`filteredInboxAssets` 与 `InboxTriageView` grid 接入。
4. **排序状态**：`customAssetOrder` / `sortBy` 持久化、`setSortOrder` 替换 4 处裸写、`reorderCustomAssets`、`restoreCustomSortState`、删除清理、换主版保位。
5. **重排交互**：瀑布流排序模式与手势桥接、代理卡、插入线、边缘滚动、iPad 抓手、紧凑视图手柄；冲突隔离；核验 `MasonryLayoutCache` 失效条件。
6. **测试**：新增 `Tests/CharkleTests/MobileLibraryOutcomesFilterSortTests.swift`；扩展 `VisualCompareAndCustomReorderTests`。
7. **验证**：清理 iCloud `* 2.*` → macOS 严格构建 + 全量测试 → iOS 模拟器构建（`-derivedDataPath /tmp/charkle-ios-library`）。

## 审查门

- 第 1–3 步完成后做一次只读委派审查（计数语义、部分成功、筛选一致性）；第 5 步完成后再审手势冲突。

## 回滚点

- 回执（1–2）、筛选（3）、排序（4–5）三组独立。
