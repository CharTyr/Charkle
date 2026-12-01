# iOS / iPadOS 检查器与预览桌面端对齐调研报告

> 对应任务：`.trellis/tasks/12-01-ios-inspector-preview-parity`  
> 目标范围：`ios/CharkleMobile/`（复用 `Sources/CharkleCore/`），对齐 macOS 端四个核心能力：  
> (a)「视频规格」板块、封面尺寸与按需回填；  
> (b) iPad 检查器板块重排、预览调高与侧栏分组重排；  
> (c) 旧透明图惰性升级与暗色安全棋盘格底纹；  
> (d) 非文档版本栈并排/卷帘视觉对比与多类型入口补齐。

---

## 0. 全局约束与 iOS 端固有红线（实施前必读）

在修改 `ios/CharkleMobile/**/*.swift` 前，必须同时满足以下两类测试与设计规范约束：

1. **`MobileUIParityRegressionTests.swift`（`Tests/CharkleTests/MobileUIParityRegressionTests.swift:35-95`）自动源码门禁**：
   - **禁止中点分隔符 `·`**：`ios/CharkleMobile/` 任意非注释代码行中严禁出现字面量 `·`（行 56）。注意：`VideoSpecFormatter` 位于 `Sources/CharkleCore/`，运行时返回的格式化字符串不受此源码扫描影响，但 iOS 视图层拼接标签/副标题时必须使用双空格 `"  "` 或 `" / "`，不可写 `·`。
   - **禁止紫罗兰/旧暖纸色值**：严禁 `Color.purple` / `Color.indigo` 及旧暖纸/紫罗兰十六进制色（行 40-62）。
   - **可读正文底线 `>= 12pt`**：非纯图标的 `.font(.system(size: ...))` 必须 `>= 12.0`（行 65-80）；建议统一使用 `MobileTheme.text(...)`。
   - **同心圆角网格**：非 `MobileEmptyStateView.swift` 中的 `cornerRadius:` 必须落在 `[0, 1, 2, 3, 4, 6, 8, 10, 12, 14, 16, 18, 20, 24, 28, 32]`（行 46, 83-91），**不要出现 `6.5` / `3.5` 等半像素圆角**。
2. **macOS / 跨端检查器契约（`.trellis/spec/macos/native-design-system.md` §3.2、`.trellis/spec/cross-platform/index.md` §6.8）**：
   - 检查器继续保持去卡片套壳（`0.5pt` Hairline 分区 `MobileInspectorSection`），不新增圆角白卡套娃。
   - 保持 `AssetRecord.richMetadata.videoMetadata` 在 Core 层与 Windows/macOS 完全一致的格式和显隐判定，绝不在空规格时渲染空板块。

---

## 1. 模块 A：「视频规格」板块、封面尺寸与按需回填

### 1.1 iOS 现状（`file:line`）

- **缺少 `.videoSpecs` 板块与显隐自定义**：
  - `ios/CharkleMobile/Views/AssetDetailView.swift:3140-3148`：`DetailInspectorPanel.customizableSections` 仅列出 7 项（`.previewIdentity, .colorsAndTags, .notesAndOCR, .mediaSpecs, .aiGeneration, .photoExif, .socialMediaExtract`），未包含 `.videoSpecs`。
  - `ios/CharkleMobile/Views/AssetDetailView.swift:3399-3409`：`infoTabContent` 未计算 `showsVideoSpecs`，也未渲染「视频规格」分区。
- **「详细信息」将视频书签封面尺寸误标为「尺寸」**：
  - `ios/CharkleMobile/Views/AssetDetailView.swift:3893-3940`：`MobileInspectorSection("详细信息")` 中，第 3917-3919 行直接写死 `label: "尺寸"`，未区分 `asset.isVideoBookmark ? "封面尺寸" : "尺寸"`，且对 `.document` 未隐藏像素尺寸（若文档有缩略图宽高则仍会展示）。
  - 同一区块也缺少 `asset.durationSeconds` 时长行（纯音频/视频在详细信息中不展示时长）。
- **缺少旧视频原片 `videoMetadata` 惰性回填**：
  - `ios/CharkleMobile/Views/AssetDetailView.swift:401-413`：切换 `currentAssetID` 后（160ms 防抖后）仅调用 `store.engine.hydrateImageMetadataIfNeeded(id: currentAssetID)`，未触发 `videoMetadata` 回填。
  - `ios/CharkleMobile/Stores/MobileAppStore.swift` 中尚无 `hydrateVideoMetadataIfNeeded(for:)`，也没有 `attemptKey` / `inFlight` 去重保护；但已有 `applyHydratedAsset(_:)`（`ios/CharkleMobile/Stores/MobileAppStore.swift:291-317`）可同步更新 `unfoldedAssets`、`unfoldedInboxAssets`、`stackMembersByGroupID` 及折叠后的列表。

### 1.2 macOS 参考实现（`file:line`）

- **条件显隐与在线书签判定**：`Sources/CharkleApp/Views/InspectorView.swift:1597-1605`
  - `isOnlineOnlyVideoBookmark(_ asset:)`: `asset.isVideoBookmark && !asset.hasAttachedVideoFile`
  - `showsVideoSpecs(for asset:)`: `VideoSpecFormatter.hasDisplayableSpecs(asset.richMetadata?.videoMetadata) || isOnlineOnlyVideoBookmark(asset)`
- **「视频规格」板块内容与行顺序**：`Sources/CharkleApp/Views/InspectorView.swift:1607-1696`
  - 标题 `"视频规格"`，当 `isOnlineOnly` 时 `headerTrailing` 显示文字图标徽标 `Label("未下载", systemImage: "icloud")`（无胶囊外壳）。
  - 按固定顺序按需渲染以下行：
    1. `画质`（`VideoSpecFormatter.text(meta?.qualityLabel)`）
    2. `视频分辨率`（`VideoSpecFormatter.resolution(meta)`，支持点击复制原始 `"{width}×{height}"`）
    3. `视频格式`（`VideoSpecFormatter.text(meta?.containerFormat)`）
    4. `视频编码`（`VideoSpecFormatter.videoCodecSummary(meta)`）
    5. `视频码率`（`VideoSpecFormatter.bitrate(meta?.videoBitrateBps) ?? VideoSpecFormatter.bitrate(meta?.overallBitrateBps)`）
    6. `总码率`（仅当 `VideoSpecFormatter.showsSeparateOverallBitrate(meta)` 为真，即总码率 > 视频码率 5% 时）
    7. `帧率`（`VideoSpecFormatter.frameRate(meta?.frameRate)`）
    8. `音频`（`VideoSpecFormatter.audioSummary(meta)`，最多 2 行）
    9. `色彩空间`（`VideoSpecFormatter.text(meta?.colorSpace)`）
    10. `大小`（仅当 `isOnlineOnly` 且 `meta?.fileSizeBytes > 0`，显示 `"{bytes}（在线流）"`）
    11. `时长`（`meta?.durationSeconds` 回退 `asset.durationSeconds`）
    12. 若 `isOnlineOnly && meta == nil`：显示弱提示文案 `"原片未下载，下载后可查看编码、码率等完整规格。"`
- **「详细信息」封面尺寸标签**：`Sources/CharkleApp/Views/InspectorView.swift:1715-1728`
  - `.document` 展示篇幅；非文档展示 `asset.isVideoBookmark ? "封面尺寸" : "尺寸"`，并附带方向比例与点击复制。
- **按需回填 Store 逻辑**：`Sources/CharkleApp/Stores/LibraryStore.swift:2665-2693` & `InspectorView.swift:691-695`
  - 前置过滤：`!asset.isTrashed && (asset.mediaKind == .video || asset.hasAttachedVideoFile) && asset.isLocalOriginalCached && asset.richMetadata?.videoMetadata?.isEmpty != false`。
  - 去重键：`attemptKey = "\(assetID.uuidString)|\(asset.contentHash)"`，配对 `videoMetadataHydrationInFlightIDs: Set<UUID>`。
  - 调用 `try? await engine.fetchAsset(id: assetID)`；若 `Task.isCancelled` 则**不写入** `attemptedKeys`（允许下次选中重试），否则标记已尝试并回写内存缓存。

### 1.3 共享 Core API

- `InspectorInfoSection.videoSpecs`（`Sources/CharkleCore/Contracts/CoreModels.swift:2042, 2057, 2067, 2081`）：
  - `defaultTitle == "视频规格"`，`isConditional == true`，默认排在 `.mediaSpecs` 之前，默认**不折叠**（`defaultCollapsedSections` 仅含 `.mediaSpecs`）。
- `VideoSpecFormatter`（`Sources/CharkleCore/Contracts/VideoSpecFormatter.swift:7-161`）：
  - `bitrate(_:)`, `frameRate(_:)`, `audioSummary(_:)`, `resolutionTier(width:height:)`, `aspectLabel(width:height:)`, `resolution(_:)`, `videoCodecSummary(_:)`, `showsSeparateOverallBitrate(_:)`, `text(_:)`, `hasDisplayableSpecs(_:)`。
- `LiveCharkleEngine.fetchAsset(id:)`（`Sources/CharkleCore/LiveCharkleEngine.swift:72-102`）：
  - `backfillVideoMetadataIfNeeded(for:)` 在后台使用 AVFoundation（`VideoTechnicalMetadataExtractor`）提取规格，事务内校验 `contentHash` 与原片路径一致后落库一次并发送 `libraryDidEnrichInBackground` 通知，完全支持 iOS/iPadOS。

### 1.4 iPhone vs iPad UI 方案

- **共用的 `DetailInspectorPanel`（「信息」Tab）**：
  - 复用 `MobileInspectorSection("视频规格", isExpanded: sectionExpandedBinding(for: .videoSpecs), headerTrailing: ...)`。
  - `headerTrailing` 在 `isOnlineOnly` 时渲染 `Label("未下载", systemImage: "icloud")`（`MobileTheme.text(.caption)` + `tertiaryInk`，不套胶囊，符合 macOS 规范）。
  - 为 `MobileInspectorSpecRow`（`ios/CharkleMobile/DesignSystem/MobileControls.swift:341-366`）增加可选 `copyValue: String?` 与 `onCopy: ((String) -> Void)?` 回调（点击复制并触发 `MobileHaptics.light()` + Toast），让「视频分辨率」与「尺寸/封面尺寸」在 iPhone/iPad 上都能一键复制像素值。
  - **iPad（320pt 侧栏）**：音频汇总行设置 `.lineLimit(2)` 与 `.fixedSize(horizontal: false, vertical: true)`，避免长音频字符串（如 `AAC · 128 kbps · 48 kHz · 立体声`）被截断。
  - **iPhone（`.sheet` 抽屉）**：半高 `.medium` 态下用户通常优先看基本信息与视频规格；由于 `.videoSpecs` 默认展开且位于 `.mediaSpecs`（默认折叠）之前，上滑即可直接读取，无需二次展开。
- **「详细信息」修正**：
  - 非 `.document` 且宽高 > 0 时，label 改为 `asset.isVideoBookmark ? "封面尺寸" : "尺寸"`。
  - 补充 `if let duration = asset.durationSeconds, duration.isFinite, duration > 0` 展示时长（避免普通视频在隐藏 `.videoSpecs` 时丢失时长）。

### 1.5 持久化与边界情况

- **持久化**：复用既有 `com.charkle.mobile.inspectorHiddenSections` 与 `com.charkle.mobile.inspectorCollapsedSections`（均通过 `InspectorInfoSection.normalizedSectionSet` 解码），以及模块 B 新增的顺序键；无需迁移。
- **边界情况**：
  1. **快速左右滑切图取消任务**：在 `AssetDetailView.swift:401-413` 的 `.task(id: currentAssetID)` 中于 160ms 防抖之后执行 `await store.hydrateVideoMetadataIfNeeded(for: currentAssetID)`；取消时绝不记录 `attemptedKeys`。
  2. **仅含不可展示字段的 `VideoTechnicalMetadata`**（如仅有 `bitDepth` / `fileSizeBytes`）：严格以 `VideoSpecFormatter.hasDisplayableSpecs` 门控，防止渲染空板块。
  3. **视频书签原片已下载 vs 释放回在线**：通过 `asset.hasAttachedVideoFile` 自动切换；释放后 `videoMetadata` 清空，板块保留并显示 `未下载` + 提示文案。
  4. **同步后旧缓存刷新**：`hydrateVideoMetadataIfNeeded` 的 `attemptKey` 包含 `asset.contentHash`，重新下载或替换原片后自动允许再次探测。
  5. **未缓存原片的云端视频**：`asset.isLocalOriginalCached == false` 时不调用 `fetchAsset` 触发无意义磁盘检查，但若云端同步带来了 `richMetadata.videoMetadata`，仍可直接渲染全部规格行。

---

## 2. 模块 B：iPad 检查器板块重排、预览调高与侧栏分组重排

### 2.1 iOS / iPadOS 现状（`file:line`）

- **检查器与侧栏的宿主位置**：
  - **iPad 侧栏**：`ios/CharkleMobile/Views/RootShellView.swift:232-244` 在 `horizontalSizeClass == .regular` 下使用 2 栏 `NavigationSplitView`，左侧渲染 `SidebarNavigationView(store: store, isCompactSheet: false, ...)`（宽 268–340pt，理想 296pt）。iPhone 端无常驻侧栏，而是通过底栏上滑/复点触发的 `isFolderDrawerPresented` sheet 渲染 `SidebarNavigationView(isCompactSheet: true)`（`RootShellView.swift:141-184`）。
  - **iPad 检查器**：`ios/CharkleMobile/Views/AssetDetailView.swift:241-265` 在 `AssetDetailView` 全屏预览右侧固定停靠 `320pt` 宽的 `DetailInspectorPanel`；iPhone 端以 `.sheet` 弹出同一 `DetailInspectorPanel`（`AssetDetailView.swift:305-348`）。**注意**：iPad 主画廊（`MasonryGalleryView`）目前没有类似 macOS 主窗口的常驻右侧检查器，检查器仅存在于 `AssetDetailView` 中。
- **检查器板块顺序硬编码**：
  - `ios/CharkleMobile/Stores/MobileAppStore.swift:87-88, 121-122, 219-226, 1944-2016` 仅持久化 `hiddenInspectorSections` 和 `collapsedInspectorSections`，**未存储 `inspectorInfoSectionOrder` 与 `inspectorPreviewHeight`**。
  - `ios/CharkleMobile/Views/AssetDetailView.swift:3435-3940` 的 `infoTabContent` 按写死顺序依次堆叠 `if showsBasic ... InspectorVersionStackCard ... videoClipAnnotationsSection ... if showsSocial ... if showsColorsAndTags ... if showsNotes ... if showsAI ... if showsExif ... if showsDetails`，而非按 `store.inspectorInfoSectionOrder` 动态遍历。
  - `DetailInspectorPanel` 的 `.previewIdentity`（`AssetDetailView.swift:3435-3564`）当前标题写为 `"基本信息"`，且**不包含缩略图预览卡**（macOS 在主窗口检查器显示可调高预览图，在 Quick Look 内通过 `hideRedundantThumbnail = isQuickLookHosted` 隐藏缩略图，见 `InspectorView.swift:813`）。
- **侧栏分组顺序硬编码**：
  - `ios/CharkleMobile/Views/SidebarNavigationView.swift:139-162` 写死顺序：`1. quickScopesPanel`（内含「素材库」+「Pinterest 空间」+「回收站」）→ `2. foldersPanel` → `3. smartFoldersPanel` → `4. tagsPanel` → `5. moodboardsPanel`。
  - `MobileAppStore` 尚未持有或持久化 `sidebarSectionOrder: [SidebarSectionID]`。

### 2.2 macOS 参考实现（`file:line`）

- **Store 持久化与边界钳制**：`Sources/CharkleApp/Stores/AppCoordinatorStore.swift:350-415, 436-448, 482-486, 554-569, 638-755`
  - `inspectorInfoSectionOrder`: `UserDefaults` key `charkle.inspectorInfoSectionOrder`，启动经 `InspectorInfoSection.normalizedOrder(from:)` 恢复。
  - `inspectorPreviewHeight: CGFloat?`: `104...440pt`（`minInspectorPreviewHeight = 104`, `maxInspectorPreviewHeight = 440`），`nil` 表示自动自然比例适配，key `charkle.inspectorPreviewHeight`。
  - `sidebarSectionOrder: [SidebarSectionID]`: key `charkle.sidebarSectionOrder`，经 `SidebarSectionID.normalizedOrder(from:)` 恢复。
  - 变更方法：`moveInspectorSection(_:toTarget:)`, `moveInspectorSectionToTop`, `moveInspectorSectionToBottom`, `stepInspectorSection(_:delta:visibleSections:)`, `resetInspectorCustomization()`, `setInspectorPreviewHeight(_:)`, `resetInspectorPreviewHeight()`, `moveSidebarSection(...)`, `resetSidebarSectionOrder()`。
- **检查器预览调高交互**：`Sources/CharkleApp/Views/InspectorView.swift:824-956`
  - 预览图下方放 12pt 高胶囊抓手，拖拽实时更新 `livePreviewResizeHeight` 并在预览底部叠加等宽 `"{N} pt"` HUD，松手写入持久化高度；双击抓手或右键菜单「恢复默认预览高度」重置为 `nil`。
- **侧栏分组重排**：`Sources/CharkleApp/Views/SidebarView.swift:410-425, 796, 2993`
  - 遍历 `coordinator.sidebarSectionOrder`，每个分组支持标题拖拽与右键菜单（上移 / 下移 / 置顶 / 置底 / 恢复默认侧栏顺序）。

### 2.3 共享 Core API

- `InspectorInfoSection`（`Sources/CharkleCore/Contracts/CoreModels.swift:2035-2106, 2251-2320`）：
  - `defaultOrder`, `defaultCollapsedSections`, `defaultHiddenSections`, `normalizedOrder(from:)`, `normalizedSectionSet(from:)`, `moving(_:toTarget:in:)`, `movingToTop(_:in:)`, `movingToBottom(_:in:)`, `stepping(_:delta:visible:in:)`。
- `SidebarSectionID`（`Sources/CharkleCore/Contracts/CoreModels.swift:2110-2211`）：
  - 6 个枚举值：`.library`（素材库）、`.exploration`（灵感发现）、`.moodboards`（情绪板）、`.smartFolders`（智能文件夹）、`.folders`（文件夹）、`.tags`（标签）。
  - 完整辅助方法：`defaultOrder`, `normalizedOrder(from:)`, `moving(_:toTarget:in:)`, `stepping(_:delta:visible:in:)`, `movingToTop(_:in:)`, `movingToBottom(_:in:)`。

### 2.4 iPhone vs iPad UI 方案

1. **检查器板块重排（iPad + iPhone 共用顺序，iPad 额外增强快捷交互）**：
   - 将 `DetailInspectorPanel.infoTabContent` 改为基于 `orderedVisibleSections`（过滤 `store.inspectorInfoSectionOrder` 中未隐藏且满足条件的数据板块）的 `ForEach` 动态分发；`InspectorVersionStackCard` 跟随 `.previewIdentity`，`videoClipAnnotationsSection` 跟随 `.notesAndOCR`（与 macOS `InspectorView.swift:753-770` 完全一致）。
   - `customizableSections` 改为直接基于 `store.inspectorInfoSectionOrder` 过滤 iOS 支持的 8 个板块（`.previewIdentity, .colorsAndTags, .notesAndOCR, .aiGeneration, .photoExif, .videoSpecs, .mediaSpecs, .socialMediaExtract`；若未来补充 `.githubRepo` 板块可直接并入）。
   - **自定义面板 `inspectorCustomizationSheet`**（iPhone 与 iPad 均可用）：在 `List` 中启用 `.onMove { source, destination in ... }` + 工具栏「排序 / 完成」或常驻 `EditMode.active` 拖拽三横线句柄，同时保留单行显隐眼睛按钮与折叠胶囊；底部操作区保留「全部展开」与「恢复默认设置」（同时重置顺序、显隐、折叠与预览高度）。
   - **iPad 专属快捷操作**：给 `MobileInspectorSection` 增加可选 `reorderContextMenu`（长按或右键板块标题弹出：上移、下移、移至顶部、移至底部、折叠/展开、隐藏此板块、恢复默认设置），并用 `MobileHaptics.selection()` 反馈。
2. **检查器预览高度可调（重点处理 iPad 架构差异）**：
   - **架构差异与推荐策略**：在 macOS 上 `InspectorView` 既停靠在主画廊旁也出现在 Quick Look 中，在 Quick Look 内会主动隐藏预览缩略图避免重复。而在当前 iOS/iPadOS 架构中，`DetailInspectorPanel` 仅出现在 `AssetDetailView` 中。为满足任务目标「iPad 检查器预览调高（104–440pt）」且不破坏视觉简洁度：
     - **推荐方案（在 `.previewIdentity` 顶部提供紧凑缩略图 + 底部拖动手柄，iPad Regular 宽度显示）**：
       - 在 `horizontalSizeClass == .regular` 时，`.previewIdentity` 板块顶部渲染可调高资产缩略图（带透明棋盘格底纹，默认自适应高度 `min(220, max(104, ...))`，支持用户自定义 `store.inspectorPreviewHeight` 钳制在 `104...440pt`）；
       - 预览图底部提供 `16pt` 高（视觉 3pt 胶囊、热区 20pt 适合触控与 Apple Pencil/触控板）调高抓手：垂直 `DragGesture` 实时更新 `livePreviewResizeHeight`，预览底部叠加 `"{N} pt"` 等宽 HUD，松手持久化；双击抓手或长按/右键预览图「恢复默认预览高度」重置为 `nil`。
       - 若用户在全屏预览中希望进一步精简，可把缩略图折叠随 `.previewIdentity` 折叠，或同步提供右键菜单「恢复默认预览高度」。
       - **iPhone Compact 宽度**：默认不渲染重复预览卡（避免在 `.medium` 半高 sheet 中挤占标题/标签/规格首屏空间），但保留 `store.inspectorPreviewHeight` 与重置逻辑统一管理。
3. **侧栏分组重排（iPad `NavigationSplitView` 侧栏核心 + iPhone 目录抽屉同步）**：
   - 将 `SidebarNavigationView` 的 6 个主分组对齐 `SidebarSectionID`：
     - `.library`：「全部素材 / 收件箱 / 最近 14 天 / 未打标 / 回收站」
     - `.exploration`：「Pinterest 空间」（从原 `quickScopesPanel` 拆出独立分组，保持与 Core `SidebarSectionID.exploration` 1:1 映射）
     - `.folders`：层级文件夹树
     - `.smartFolders`：智能文件夹
     - `.moodboards`：情绪板
     - `.tags`：热门标签云
   - **iPad（`isCompactSheet == false`）**：
     - 侧栏内容区按 `store.sidebarSectionOrder` 遍历渲染（过滤搜索态 `isFiltering` 时保留匹配分组）。
     - 在侧栏顶部 `quickFilterHeader` 右侧（或底部 dock 旁）提供紧凑 `slider.horizontal.3`「排序侧栏」按钮弹出轻量排序 Sheet（SwiftUI `List` `.onMove` + 恢复默认顺序），**同时**在每个分组标题行支持 `.contextMenu`（上移 / 下移 / 置顶 / 置底 / 恢复默认侧栏顺序）与 `.draggable` / `.dropDestination`（纯 `String` 载荷 `"charkle-sidebar-section:\(section.rawValue)"`，与文件 URL / 资产拖拽隔离）。
   - **iPhone（`isCompactSheet == true`）**：
     - 保持顶部 2 列紧凑 `quickScopesPanel` 的高密度网格，其余分组（文件夹 / 智能文件夹 / 标签 / 情绪板）自动遵循 `store.sidebarSectionOrder` 的相对顺序，不额外增加复杂拖拽噪音。

### 2.5 持久化设计

在 `ios/CharkleMobile/Stores/MobileAppStore.swift` 新增 3 个 `UserDefaults.standard` 键（延续 `com.charkle.mobile.*` 命名约定）：

| 属性 | 类型 | UserDefaults Key | 默认值 / 钳制 |
| :--- | :--- | :--- | :--- |
| `inspectorInfoSectionOrder` | `[InspectorInfoSection]` | `com.charkle.mobile.inspectorInfoSectionOrder` | `InspectorInfoSection.defaultOrder`，启动经 `normalizedOrder(from:)` 恢复 |
| `inspectorPreviewHeight` | `CGFloat?` | `com.charkle.mobile.inspectorPreviewHeight` | `nil`（自动适配），范围 `104...440pt`（`clampedInspectorPreviewHeight`） |
| `sidebarSectionOrder` | `[SidebarSectionID]` | `com.charkle.mobile.sidebarSectionOrder` | `SidebarSectionID.defaultOrder`（注意：若要延续 iOS 既有视觉习惯或严格对齐 macOS 默认序，推荐直接使用 `SidebarSectionID.defaultOrder` 保持与 Core 测试断言 100% 一致） |

### 2.6 边界情况

1. **老版本已持久化顺序升级**：升级引入 `.videoSpecs` 后，`InspectorInfoSection.normalizedOrder(from:)` 自动去重并将缺失新板块追加到末尾，永不丢板块。
2. **条件板块不可见时的上下微调**：必须调用 `InspectorInfoSection.stepping(_:delta:visible:in:)` 传入当前真实可见列表 `visibleSections`，避免点「上移/下移」落在隐藏条件板块上变成无效点击。
3. **iPad 侧栏与文件夹拖放隔离**：侧栏文件夹行已有或未来会有 `.dropDestination(for: URL.self)`；分组拖拽必须使用独立前缀字符串或 `Transferable` 类型，避免误将分组拖拽识别为文件导入。
4. **预览调高与 ScrollView 滚动手势冲突**：抓手使用 `.highPriorityGesture(DragGesture(minimumDistance: 2))` 或在 `ScrollView` 内明确限制抓手高度（20pt）+ 触觉反馈，避免微拖触发外层 `ScrollView` 抢手势。
5. **iPad 横竖屏 / Split View 切窄（Regular ↔ Compact）**：`inspectorPreviewHeight` 持久化值不因临时切到 Slide Over 而丢失，切回 Regular 后自动恢复。

---

## 3. 模块 C：旧透明图惰性升级与暗色安全棋盘格底纹

### 3.1 iOS 现状（`file:line`）

- **快路径绕过 Core 惰性 Alpha 升级（核心 Bug）**：
  - `ios/CharkleMobile/Stores/MobileThumbnailCache.swift:432-447`：
    ```swift
    if let fastURL = engine.cachedThumbnailURL(for: assetID, tier: tier) {
        localURL = fastURL
    } else {
        ...
        let fetched = await engine.thumbnailURL(for: assetID, tier: tier)
    ```
  - 当旧版已导入的透明 PNG/SVG/WebP/GIF 已存在 `.jpg` 缩略图、尚未生成 `.png` 透明旁路文件时，`engine.cachedThumbnailURL` 会直接返回旧 `.jpg` 路径，导致 **永远不会进入 `else` 分支调用 `engine.thumbnailURL`**，惰性升级完全失效！
  - 对比 macOS `Sources/CharkleCanvas/ThumbnailImageLoader.swift:669-673`：先检查 `if !engine.needsLazyAlphaThumbnailUpgrade(for: key.assetID)` 才走 `cachedThumbnailURL` 快路径，否则释放并发门并走 `await engine.thumbnailURL(...)`。
- **全端缺少暗色安全透明棋盘格底纹**：
  - `ios/CharkleMobile/Views/MasonryGalleryView.swift:2609-2633`：`MasonryAssetTile` 在 `Color.clear` 上直接绘制 `Image(uiImage: displayImage)`，暗色模式下透明背景直接透出 `#141518`，深色图标/线稿 PNG 完全不可见。
  - `ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift:620-733`：紧凑视图 1 列/2 列缩略图无棋盘格底纹。
  - `ios/CharkleMobile/Views/AssetDetailView.swift:1385, 2808`：`ZoomableImageView` / `ZoomablePhotoScrollView` 中 `contentContainerView.backgroundColor = .clear`、`imageView` 无棋盘格底纹，沉浸黑底（`Color.black`）或暗色画布（`#141518`）下深色透明素材糊成一团。
  - `ios/CharkleMobile/Views/AssetDetailView.swift:1248`（底栏胶片条 `FilmstripThumbCell`）、`MobileDocumentReaderAndDiffView.swift:2816-2829`（版本对比舞台）、`MoodboardStudioView.swift`（情绪板贴图节点）均无透明底纹。

### 3.2 macOS 参考实现（`file:line`）

- **透明判定与低对比中性棋盘格**：`Sources/CharkleCanvas/CanvasSupport.swift:12-91`
  - `AlphaTransparencyStage.supportsAlphaBackdrop(for asset:)`：排除 `.swatch`，仅限 `.image | .animatedImage | .designFile`，且满足 `MediaPipeline.mayHaveAlphaExtension(fileName:)`（`png, svg, webp, gif, apng, ico, tif, tiff`）。
  - `cgImageHasAlphaChannel(_:)`：检查 `image.alphaInfo` 非 `.none / .noneSkipFirst / .noneSkipLast`。
  - `shouldUseAlphaBackdrop(for:cgImage:)`: 两者同时为真才渲染棋盘格（避免不透明 PNG 或普通 JPG 误铺棋盘格）。
  - 棋盘格标定色值（7pt 方格，低对比高纯度中性灰，无刺眼反差）：
    - Dark Mode: `#1D1F24`（`0.114, 0.122, 0.141`）与 `#25282E`（`0.145, 0.157, 0.180`）
    - Light Mode: `#F2F3F5`（`0.949, 0.953, 0.961`）与 `#E6E8EC`（`0.902, 0.910, 0.925`）
  - SwiftUI 封装：`CharkleAlphaBackdropView`（`CanvasSupport.swift:83-91`）。
- **加载器惰性升级守卫**：`Sources/CharkleCanvas/ThumbnailImageLoader.swift:669-673`
  - `!engine.needsLazyAlphaThumbnailUpgrade(for: assetID)` 为真时才走同步 `cachedThumbnailURL`。

### 3.3 共享 Core API

- `MediaPipeline.mayHaveAlphaExtension(fileName:)`（`Sources/CharkleCore/Media/MediaPipeline.swift:184-192`）：已 `public`，iOS 可直接调用。
- `CharkleEngineProtocol.needsLazyAlphaThumbnailUpgrade(for assetID: UUID) -> Bool`（`Sources/CharkleCore/Contracts/CoreServiceProtocols.swift:112`, `LiveCharkleEngine.swift:3209-3211`）：O(1) 内存检查，对 JPEG 和已确认不透明的 PNG 无磁盘/DB 开销。
- `CharkleEngineProtocol.thumbnailURL(for assetID: UUID, tier: ThumbnailTier) async -> URL?`（`LiveCharkleEngine.swift:3226-3237`）：在后台线程自动执行 `ensureAlphaThumbnailOffActor`（限制原片 <= 20 MB，生成 520px / 1400px `.png` 旁路文件同时保留 `.jpg` 同步线缆缩略图），不透明原片自动记录到 `checkedOpaqueAlpha` 避免重复探测。

### 3.4 iPhone vs iPad UI 与渲染方案

1. **修复 `MobileThumbnailCache` 惰性升级路径**：
   - 修改 `ios/CharkleMobile/Stores/MobileThumbnailCache.swift:432-447`：
     ```swift
     if !engine.needsLazyAlphaThumbnailUpgrade(for: assetID),
        let fastURL = engine.cachedThumbnailURL(for: assetID, tier: tier) {
         localURL = fastURL
     } else {
         holding = false
         await gate.release()
         let fetched = await engine.thumbnailURL(for: assetID, tier: tier)
         ...
     ```
   - 注意：`resolveAndDecodeThumbnail` 先 `await gate.release()` 再调用 `await engine.thumbnailURL(...)`，因此旧透明原片解码升级不会阻塞其它卡片的缩略图并发槽位。
2. **新增 UIKit + SwiftUI 共享棋盘格原语**（放入 `ios/CharkleMobile/DesignSystem/MobileTheme.swift` 或新建 `MobileAlphaBackdrop.swift`）：
   - `MobileAlphaTransparencyStage`：
     - `supportsAlphaBackdrop(for asset: AssetRecord) -> Bool`（复用 `MediaPipeline.mayHaveAlphaExtension`）
     - `shouldUseAlphaBackdrop(for asset: AssetRecord, uiImage: UIImage?) -> Bool`（检查 `uiImage?.cgImage?.alphaInfo` 非 `.none/.noneSkipFirst/.noneSkipLast`）
     - 进程级缓存两张 `14×14pt`（按 `@MainActor` `UIGraphicsImageRenderer` 按屏幕 scale 绘制，7pt 方格）平铺 `UIColor(patternImage:)`：
       - Dark: `#1D1F24` + `#25282E`
       - Light: `#F2F3F5` + `#E6E8EC`
   - `MobileAlphaBackdropView: View`：根据 `@Environment(\.colorScheme)` 渲染 `Color(uiColor: MobileAlphaTransparencyStage.uiPatternColor(isDark: colorScheme == .dark))`（零 Canvas 每帧重绘开销，GPU 平铺纹理，滚动 120Hz 零掉帧）。
3. **接入点覆盖（iPhone 与 iPad 一致）**：
   - **瀑布流卡片**（`MasonryGalleryView.swift:2609-2633`）：当 `MobileAlphaTransparencyStage.shouldUseAlphaBackdrop(for: asset, uiImage: displayImage)` 时，在 `Image(uiImage: displayImage)` 下层叠加 `MobileAlphaBackdropView()`。
   - **紧凑视图缩略图**（`MobileCompactIndexGalleryView.swift`）：1 列/2 列缩略图容器同上接入。
   - **全屏可缩放详情舞台**（`AssetDetailView.swift:1385, 2634-2868`）：给 `ZoomableImageView` / `ZoomablePhotoScrollView` 传入 `showsAlphaBackdrop: Bool` 与 `isDark: Bool`，设置 `imageView.backgroundColor = showsAlphaBackdrop ? MobileAlphaTransparencyStage.uiPatternColor(isDark: isDark) : .clear`（**挂在 `imageView` 或与 `imageView` 同框的底图层上**，确保仅覆盖图片实际像素区域且跟随旋转/镜像/缩放同步变换，绝不铺满整个屏幕黑边！）。
   - **iPad 检查器预览图**（模块 B）与 **版本对比舞台**（模块 D）：统一接入 `MobileAlphaBackdropView()`。

### 3.5 持久化与边界情况

- **磁盘旁路持久化**：完全由 Core `MediaPipeline` 管理（`Thumbnails/<UUID>.png` 与 `Previews/<UUID>.png`），不修改 `/.charkle/` 同步协议，旧版 `.jpg` 仍原样保留。
- **边界情况**：
  1. **`UIImage.preparingForDisplay()` 与 Alpha 通道**：实测需确认 `MobileThumbnailCache.swift:503` 的 `raw.preparingForDisplay()` 不会将含 Alpha 的 PNG 解码转为 `.noneSkipLast`；若某设备/格式下 `cgImage.alphaInfo` 改变，应记录或以原始 `cgImage` 的 `alphaInfo` 为准（必要时把 `hasAlpha` 随缓存结果或仅对透明图直接保留 `UIImage(cgImage:)`）。
  2. **同步下载的新素材仅有云端 `.jpg` 缩略图、无本地原片**：`hasPotentiallyUncheckedAlphaOriginal` 会返回 `false`（因为 `originals` 中无原片），不阻塞滚动；当用户打开详情拉取原片（`originalURL`）后，下次查看或原片加载即可显示真透明 + 棋盘格。
  3. **iOS 沉浸模式（`isChromeVisible == false`，背景纯黑）**：棋盘格仅铺在图片矩形内部，周围留白维持纯黑，深色透明素材依然清晰可辨。
  4. **不透明 PNG**：`MediaPipeline.writeAlphaSidecars` 不写 `.png` 旁路，只保留 `.jpg`（`alphaInfo == .noneSkipLast`），因此 `shouldUseAlphaBackdrop` 返回 `false`，不会对普通截图错误铺设棋盘格。

---

## 4. 模块 D：非文档版本栈视觉对比（并排模式 + 多类型入口补齐）

### 4.1 iOS 现状与已发现缺陷（`file:line`）

经逐行排查，iOS 端在非文档版本对比上存在 **5 处明确缺口/缺陷**：

1. **缺少「并排」对比模式**：
   - `ios/CharkleMobile/Views/MobileDocumentReaderAndDiffView.swift:102-106`：`PDFDiffSubMode` 仅有 `textOrOCR = "文本"`、`redCyan = "叠层"`、`splitCurtain = "卷帘"`，没有 macOS 默认的 `并排` 模式。
2. **非文档进入对比时默认落入 `.textOrOCR` 并误调文档 Diff**：
   - `MobileDocumentReaderAndDiffView.swift:91, 1160, 2708-2733`：`pdfDiffSubMode` 默认初始化为 `.textOrOCR`，导致非文档素材进入 `MobileDocumentStageView(initialMode: .diff)` 时先调用 `engine.compareDocumentVersions(...)`（可能报错或返回空文本），必须手动切到「卷帘」才能看到图。
3. **视频 / 社交 / 网页 / GitHub 等非文档版本栈入口缺失或被短路**：
   - **严重路由短路 Bug**：`ios/CharkleMobile/Views/AssetDetailView.swift:1313-1347` 中，`if asset.mediaKind == .video` 写在 `else if asset.mediaKind == .document || (isActivePage && documentMode == .diff && store.stackMembers(for: asset).count >= 2)` **之前**！因此 `.video` 版本栈即便在右上角菜单或检查器点了「对比版本差异」，`AssetStageContentView` 仍会被 `if asset.mediaKind == .video` 拦截，无法进入对比视图。
   - **悬浮版本条缺失**：`visualVersionStackBar(siblings:)`（`AssetDetailView.swift:1401-1406, 1442-1497`）只挂在最后的 `else` 分支（图片/设计稿/动图/3D/音频），`.video`、`socialPost`、`webPage`、`githubRepo` 均未展示该快速切换与「对比差异」入口。
4. **退出对比体验断裂**：
   - `MobileDocumentReaderAndDiffView.swift:197-202, 224-230, 366-403`：非文档模式下顶栏仍显示 `阅读 | 对比` 分段器，但点 `阅读` 会走文档的 `readerWorkspace`（而不是退出回到原媒体舞台 `ZoomableImageView` / `MobileLocalVideoStageView` 等）；且 iPad 按 `Esc`（`AssetDetailView.swift:1054-1061`）会直接关闭整个详情页而非优先退出对比模式。
5. **图像加载与透明图卷帘瑕疵**：
   - `MobileDocumentReaderAndDiffView.swift:2972-2984`：非 PDF 分支对所有类型无差别先调 `loadOriginalImage(for:)`（对 `.video`/`.webBookmark`/`.model3D` 会尝试把视频/网页存根当图片解码），且缺少 `.grid520` 最终兜底。
   - `MobileDocumentReaderAndDiffView.swift:2816-2829`：卷帘模式下直接把 `baseImage` 叠在 `targetImage` 上方并只遮罩 `baseImage`，未做双独立平面 `.compositingGroup()` + 棋盘格底纹，导致透明 PNG 在左半透明区域会透出右图 `targetImage`！

### 4.2 macOS 参考实现（`file:line`）

- **独立视觉版本对比舞台**：`Sources/CharkleApp/Views/QuickLookVisualVersionCompareView.swift:8-549`
  - `CompareMode`: `.sideBySide`（`"并排"`，默认）与 `.curtain`（`"卷帘"`）。
  - **顶栏（44pt）**：`← 返回单图` | `vBase ▾` `⇄` `vTarget ▾` | 弹性留白 | `并排 | 卷帘` 分段器。
  - **并排模式（`:318-388`）**：左右等宽双卡，中间 `0.5pt` 分隔线；每卡顶部显示 `vN 旧版/新版` + 像素尺寸 + 文件大小 + `MM/dd HH:mm`；图片区带透明棋盘格底纹与缺图回退卡。
  - **卷帘模式（`:392-548`）**：按 `targetImage ?? baseImage` 比例居中适配；左右两平面分别用 `curtainVersionPlane`（棋盘格/表面底 + 图片 + `.compositingGroup()`）再分别 `.mask(alignment: .leading)` 和 `.mask(alignment: .trailing)`，杜绝透明像素串层；左上/右上版本胶囊，拖动手柄支持 0.02–0.98 范围与双击复位 0.50。
  - **图片解析优先级（`:120-138`）**：仅对 `!isGitHubRepo && !isSocialPost && (mediaKind == .image || mediaKind == .designFile)` 优先加载原图，其余（`.video`, `.animatedImage`, `.model3D`, `.webBookmark`, 社交帖等）走 `preview1400` → `grid520` 封面图。
- **入口与退出契约**：`Sources/CharkleApp/Views/QuickLookOverlayView.swift:85-144, 531-555, 943-951, 1897`
  - `supportsVisualVersionCompare`: `asset.mediaKind != .document && activeVersionSiblings.count >= 2`（覆盖所有非文档有视觉预览/封面的版本栈；`.audio` 可选排除或允许展示封面）。
  - `Esc` 优先退出对比（`isVisualComparing -> visualComparePair = nil`），再按一次才关闭 Quick Look。

### 4.3 共享 Core API

- `AssetVersionStackMetadata.sortedVersions(_:)` / `resolvePrimaryAsset(in:)` / `strippingRedundantVersionPrefix(_:)`（`Sources/CharkleCore/Contracts/`）。
- `MobileAppStore.stackMembers(for:)` / `primaryVersionAsset(for:)`（`ios/CharkleMobile/Stores/MobileAppStore.swift`）。
- 视觉对比不依赖 `compareDocumentVersions`，纯复用 `MobileThumbnailCache`（`cachedOriginalImage` / `loadOriginalImage` / `loadImage(..., tier: .preview1400 / .grid520)`）。

### 4.4 iPhone vs iPad UI 方案

**核心架构建议**：新建独立的 `MobileVisualVersionCompareView`（可放在新文件 `ios/CharkleMobile/Views/MobileVisualVersionCompareView.swift` 或 `MobileDocumentReaderAndDiffView.swift` 底部），**不要把非文档视觉对比塞进文档 `MobileDocumentStageView`**：
- 路由解耦：在 `AssetDetailView.swift` 中将 `visualComparePair: (groupKey: UUID, baseID: UUID, targetID: UUID)?` 与文档的 `documentStageMode` 分离，并在 `AssetStageContentView` 的**最顶层分支**优先判断 `if isActivePage, isVisualComparing`（置于 `if asset.mediaKind == .video` 之前！），彻底解决视频/社交/网页版本栈被短路的问题。
- **适用类型判定**：
  - `supportsVisualVersionCompare(for asset:)`: `!asset.isTrashed && asset.mediaKind != .document && asset.mediaKind != .audio && store.stackMembers(for: asset).count >= 2`（覆盖 `.image`, `.designFile`, `.animatedImage`, `.video`, `.model3D`, `.webBookmark` 含社交/视频书签；纯无封面音频不强行做图像卷帘）。
- **模式集**：
  - 默认 `.sideBySide`（`"并排"`）+ `.curtain`（`"卷帘"`），可选保留 `.redCyan`（`"叠层"`，仅当对设计稿像素找茬有需求时作为第 3 项，推荐先与 macOS 保持一致为 `并排 | 卷帘` 2 项，视觉更干净）。
- **iPad（Regular 宽度）**：
  - 顶栏单行布局：`返回单图` + `vBase ▾` `⇄` `vTarget ▾` + `并排 | 卷帘` 分段器（与 macOS `QuickLookVisualVersionCompareView` 对齐）。
  - **并排模式**：左右 `HStack` 等分双卡，展示版本角标、像素尺寸、文件大小、时间戳与透明棋盘格。
  - **卷帘模式**：大画布居中双平面独立 `.compositingGroup()` + `.leading/.trailing` mask + `32pt` 触控手柄 + 双击复位 `0.50`；进入对比时通过 `onBlockPagingChanged(true)` 锁定外层横向翻页。
  - 硬件键盘 `Esc` 优先退出对比（`visualComparePair = nil`）。
- **iPhone（Compact 宽度）**：
  - 顶栏紧凑换行或两段式：第一行 `返回` + `并排 | 卷帘`，第二行 `vBase ▾ ⇄ vTarget ▾`（避免窄屏挤压截断版本号）。
  - **并排模式自适应**：竖屏（`height > width`）提供**上下分屏**（`VStack` 上旧下新，横屏自动切回左右 `HStack`），每张卡可充分利用手机整宽查看细节；保留简洁的 `vN 旧版` / `vN 新版` + 尺寸/大小头部（字体 `>= 12pt`，无 `·`）。
  - **卷帘模式**：全宽拖动手柄，`highPriorityGesture` 防止与外层 `ScrollView` 翻页冲突。
- **非文档入口补齐**：
  - 将 `visualVersionStackBar(siblings:)` 提升为 `AssetStageContentView` 通用顶部叠层（或统一包裹容器），对所有 `supportsVisualVersionCompare` 类型（含 `.video`、`socialPost`、`webPage`、`githubRepo`、`.image`、`.designFile`、`.animatedImage`、`.model3D`）均展示版本胶囊条与「对比差异」按钮；视频播放器顶部避让 `topBar` 留白不遮挡画面。
  - 同步确保 `AssetDetailView` 顶栏菜单（`:516`）、检查器 `InspectorVersionStackCard`（`:3572`）、瀑布流/紧凑视图右键菜单（`RootShellView.openAssetDiff`）打开非文档对比时直接填充 `visualComparePair`。

### 4.5 持久化与边界情况

- **持久化**：默认打开 `.sideBySide`（与 macOS 一致），无需持久化对比会话状态；退出预览或切换到不同版本组时自动清空 `visualComparePair`。
- **边界情况**：
  1. **对比期间在检查器拆分或删除版本**：监听 `siblings.map(\.id)`，成员数 `< 2` 时自动退出对比；当前 `baseID`/`targetID` 消失时自动回退到有效版本对。
  2. **不同宽高比的两版素材**：卷帘模式按 `targetImage ?? baseImage` 计算外框，单图均用 `.scaledToFit()` 居中对齐。
  3. **视频/网页书签无原图**：`loadBestImage` 严格按 `wantsOriginal` 仅对 `.image`/`.designFile`（非 GitHub/社交）调 `loadOriginalImage`，其余直接走 `preview1400` → `grid520`，避免解码失败。
  4. **单指水平滑动 vs 详情翻页**：非文档对比处于 `.curtain`（及 `.sideBySide` 若开启缩放）时必须同步回调 `onBlockPagingChanged(true)`，退出对比立即恢复 `false`。

---

## 5. 测试与验证策略

### 5.1 SwiftPM 单元测试与源码契约断言（`Tests/CharkleTests/`）

1. **扩展 `Tests/CharkleTests/VideoSpecInspectorTests.swift`**：
   - 新增 iOS 源码接线测试，校验 `ios/CharkleMobile/Views/AssetDetailView.swift` 与 `ios/CharkleMobile/Stores/MobileAppStore.swift` 包含：
     - `InspectorInfoSection.videoSpecs`、`VideoSpecFormatter.hasDisplayableSpecs`、`Label("未下载", systemImage: "icloud")`
     - `asset.isVideoBookmark ? "封面尺寸" : "尺寸"`
     - `hydrateVideoMetadataIfNeeded(for:`、`engine.fetchAsset(id:`、`!Task.isCancelled`、`videoMetadataHydrationAttemptedKeys`
2. **扩展 `Tests/CharkleTests/SidebarAndInspectorCustomizationTests.swift`**：
   - 新增 iOS/iPadOS 定制化与透明图源码契约测试：
     - `MobileAppStore.swift` 含 `inspectorInfoSectionOrder`、`inspectorPreviewHeight`（`104` / `440` 钳制）、`sidebarSectionOrder`、以及 `com.charkle.mobile.*` 持久化键与重置方法。
     - `AssetDetailView.swift` 含动态顺序遍历、`.onMove` 排序与 iPad 预览调高抓手。
     - `SidebarNavigationView.swift` 含 `store.sidebarSectionOrder` 遍历与分组重排入口。
     - `MobileThumbnailCache.swift` 快路径含 `!engine.needsLazyAlphaThumbnailUpgrade(for: assetID)`。
     - `MasonryGalleryView.swift`、`AssetDetailView.swift`、`MobileCompactIndexGalleryView.swift` 接入 `MobileAlphaBackdropView` / `MobileAlphaTransparencyStage`。
3. **扩展 `Tests/CharkleTests/VisualCompareAndCustomReorderTests.swift`**：
   - 新增 iOS 视觉版本对比源码契约测试：校验 `MobileVisualVersionCompareView` 含 `并排`、`卷帘`、`.compositingGroup()`、`.mask(alignment: .leading)` / `.mask(alignment: .trailing)`、`MobileAlphaBackdropView`、`supportsVisualVersionCompare`，且 `AssetDetailView.swift` 在 `.video` 分支之前进入视觉对比、`Esc` 优先退出对比。
4. **必跑既有红线测试 `MobileUIParityRegressionTests`**：
   - 确保新增的所有 iOS Swift 文件均通过零 `·`、零紫罗兰色、`>= 12pt` 字体与同心圆角网格扫描。

### 5.2 构建与验证命令

```bash
# 1. Core + 源码契约测试（使用独立 scratch-path，不污染默认 .build）
swift test --scratch-path /tmp/charkle-ios-parity-tests --filter "VideoSpecInspectorTests|SidebarAndInspectorCustomizationTests|VisualCompareAndCustomReorderTests|MobileUIParityRegressionTests"

# 2. iOS / iPadOS 模拟器编译门禁
xcodebuild -project ios/CharkleMobile.xcodeproj \
  -scheme CharkleMobile \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/charkle-ios-parity-dd \
  CODE_SIGNING_ALLOWED=NO build
```

---

## 6. 有序实施清单（含规模评估 S / M / L）

| 序号 | 任务项 | 涉及文件 | 规模 | 依赖 |
| :--- | :--- | :--- | :--- | :--- |
| 1 | **暗色安全棋盘格原语 + 修复缩略图惰性升级快路径**：实现 `MobileAlphaTransparencyStage` / `MobileAlphaBackdropView`，在 `MobileThumbnailCache.resolveAndDecodeThumbnail` 增加 `!engine.needsLazyAlphaThumbnailUpgrade` 门控 | `MobileThumbnailCache.swift`, `MobileTheme.swift`（或新 `MobileAlphaBackdrop.swift`） | **S** | 无 |
| 2 | **全端透明图底纹接入**：在 `MasonryAssetTile`、`MobileCompactIndexGalleryView`、`ZoomableImageView` / `ZoomablePhotoScrollView`、`FilmstripThumbCell` 接入棋盘格底纹 | `MasonryGalleryView.swift`, `MobileCompactIndexGalleryView.swift`, `AssetDetailView.swift` | **M** | #1 |
| 3 | **「视频规格」板块、封面尺寸与按需回填**：`MobileAppStore.hydrateVideoMetadataIfNeeded`、`MobileInspectorSpecRow` 可复制增强、`DetailInspectorPanel` 渲染 `.videoSpecs` 与修正「详细信息」封面尺寸/文档篇幅 | `MobileAppStore.swift`, `MobileControls.swift`, `AssetDetailView.swift` | **M** | 无 |
| 4 | **检查器板块重排与 iPad 预览调高**：`MobileAppStore` 持久化 `inspectorInfoSectionOrder` & `inspectorPreviewHeight`（104–440pt）；`DetailInspectorPanel` 动态顺序渲染 + `.onMove` 排序 Sheet + iPad 板块上下文菜单 + 预览图拖拽调高与双击重置 | `MobileAppStore.swift`, `MobileControls.swift`, `AssetDetailView.swift` | **L** | #1, #3 |
| 5 | **iPad 侧栏分组重排**：`MobileAppStore` 持久化 `sidebarSectionOrder`；`SidebarNavigationView` 拆分 `.exploration`（Pinterest）对齐 6 个 `SidebarSectionID`，支持 iPad 拖拽/右键菜单/排序 Sheet 与复位 | `MobileAppStore.swift`, `SidebarNavigationView.swift` | **M** | 无 |
| 6 | **非文档版本视觉并排/卷帘对比与入口补齐**：新建 `MobileVisualVersionCompareView`（并排 + 透明隔离卷帘 + 自适应竖/横屏），在 `AssetDetailView` 中将其与文档模式解耦并前置路由，补齐视频/社交/网页版本条入口与 `Esc` 优先退出 | 新 `MobileVisualVersionCompareView.swift`（加入 `project.pbxproj`）, `AssetDetailView.swift`, `MobileDocumentReaderAndDiffView.swift` | **L** | #1 |
| 7 | **补齐契约测试与双构建验证**：更新 `Tests/CharkleTests/*` 断言，跑通 `swift test` 与 `xcodebuild` 模拟器构建 | `VideoSpecInspectorTests.swift`, `SidebarAndInspectorCustomizationTests.swift`, `VisualCompareAndCustomReorderTests.swift` | **S** | #1–#6 |
