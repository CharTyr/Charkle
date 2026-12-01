# Implement：iOS 检查器与预览

## 步骤

1. **透明图基础**：新建 `MobileAlphaBackdrop.swift`（登记 pbxproj）；修复 `MobileThumbnailCache` 快路径门控。
2. **透明图接入**：瀑布流卡片、紧凑视图、缩放舞台、胶片条。
3. **视频规格**：`MobileAppStore.hydrateVideoMetadataIfNeeded`；`MobileInspectorSpecRow` 可复制；`DetailInspectorPanel` `.videoSpecs` 板块与「详细信息」修正；详情页 `.task` 接入回填。
4. **检查器定制**：顺序与预览高度持久化；动态顺序渲染；自定义面板 `.onMove`；iPad 板块菜单；iPad 预览调高。
5. **侧栏分组**：`sidebarSectionOrder` 持久化；拆分 Pinterest 分组；iPad 拖拽 / 菜单 / 排序面板。
6. **视觉对比**：新建 `MobileVisualVersionCompareView.swift`（登记 pbxproj）；`AssetDetailView` 路由前置与入口补齐；`Esc` 优先退出；`MobileDocumentReaderAndDiffView` 非文档入口改走新视图。
7. **测试**：扩展 `VideoSpecInspectorTests`、`SidebarAndInspectorCustomizationTests`、`VisualCompareAndCustomReorderTests`（源码契约）。
8. **验证**：清理 iCloud `* 2.*` → macOS 严格构建 + 全量测试 → iOS 模拟器构建（`-derivedDataPath /tmp/charkle-ios-inspector`）。

## 审查门

- 第 3–4 步后、第 6 步后各做一次只读委派审查。

## 回滚点

- 1–2、3、4、5、6 各为独立提交组。
