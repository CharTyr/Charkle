# Design：iOS 检查器与预览

## 状态与持久化（`MobileAppStore`，`UserDefaults`）

| 属性 | 键 | 默认 |
|---|---|---|
| `inspectorInfoSectionOrder: [InspectorInfoSection]` | `com.charkle.mobile.inspectorInfoSectionOrder` | `defaultOrder`，经 `normalizedOrder(from:)` |
| `inspectorPreviewHeight: CGFloat?` | `com.charkle.mobile.inspectorPreviewHeight` | `nil`，钳制 104…440 |
| `sidebarSectionOrder: [SidebarSectionID]` | `com.charkle.mobile.sidebarSectionOrder` | `SidebarSectionID.defaultOrder` |

视频规格回填：`hydrateVideoMetadataIfNeeded(for:)` 与 macOS `LibraryStore` 同构（`attemptKey = "<id>|<contentHash>"`、`inFlight` 去重、取消不记录、只镜像 `engine.fetchAsset(id:)` 结果）；在 `AssetDetailView` `.task(id: currentAssetID)` 160ms 防抖后调用。

## 组件

- `DetailInspectorPanel.infoTabContent`：`ForEach(orderedVisibleSections)` 分发；新增 `videoSpecsSection`（行与 macOS `singleAssetVideoSpecsSection` 一致，复用 `VideoSpecFormatter`）。
- `MobileInspectorSpecRow`（`MobileControls.swift`）：可选 `copyValue` / `onCopy`。
- `MobileInspectorSection`：可选 `reorderContextMenu`（iPad）。
- `inspectorCustomizationSheet`：`List` + `.onMove` + 显隐/折叠 + 恢复默认。
- 预览调高：仅 `horizontalSizeClass == .regular`；抓手 `highPriorityGesture(DragGesture(minimumDistance: 2))`，20pt 热区。
- `SidebarNavigationView`：6 分组按 `sidebarSectionOrder` 渲染；iPad 拖拽载荷为 `"charkle-sidebar-section:<raw>"` 字符串，与 URL / 资产拖拽隔离。
- `MobileAlphaBackdrop.swift`（新）：`MobileAlphaTransparencyStage`（`supportsAlphaBackdrop` / `shouldUseAlphaBackdrop` 看 `cgImage.alphaInfo`、缓存的图案色）与 `MobileAlphaBackdropView`。UIKit 缩放舞台把图案色设为 `imageView.backgroundColor`，随图片变换。
- `MobileVisualVersionCompareView.swift`（新）：`visualComparePair: (groupKey, baseID, targetID)?` 由 `AssetDetailView` 持有，与文档 `documentMode` 分离；`AssetStageContentView` 第一分支判断；`loadBestImage` 按类型选源；卷帘双平面 `.compositingGroup()` + mask + 棋盘格。

## 取舍

- 侧栏重排只在 iPad 提供拖拽；iPhone 仅按顺序呈现，避免抽屉里的拖拽噪音。
- 视觉对比先做「并排 | 卷帘」两种，与 macOS 一致；文档对比原有「文本/叠层/卷帘」保持不变。
- 棋盘格只在真实含 Alpha 的图片上显示，不透明 PNG/截图不受影响。

## 兼容与回滚

- Core 不改（`InspectorInfoSection`、`SidebarSectionID`、`VideoSpecFormatter`、`needsLazyAlphaThumbnailUpgrade` 已存在）。
- 五块（视频规格 / 检查器定制 / 侧栏 / 透明图 / 视觉对比）分组提交，可独立回退。
