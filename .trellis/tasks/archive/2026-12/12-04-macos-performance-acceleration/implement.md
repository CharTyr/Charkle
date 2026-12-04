# 实施顺序与验证计划

## Phase 0：建立 2k / 20k 规模基准与等价性测试基线
- 新增 `Tests/CharkleTests/PerformanceScaleBenchmarksTests.swift`（覆盖 DB 索引查询/recent/inbox/versionStack、`MoodboardCurator` 相似图与目录建议、`SmartDeduplicator` 视觉+音频、`MediaPipeline` 缓存统计/淘汰、`EditorialLayoutSolver` 组框重排、`ThumbnailImageLoader` 定向失效、`LibraryStore` 增量派生、`CompactIndex` / `Pinterest` 空间查询）。
- 先在未改业务代码前运行并记录基线耗时（ms）。

## Phase 1：CharkleCore 数据层、缓存账本与同步热路径
- `LibraryDatabase.swift`：Schema v5 索引投影列、`fetchRecentAssets`、`inboxCount`、`versionStackedAssets`、`assetsInVersionGroup`、`is_video_bookmark`、`unboundCloudLinkedAssetIDs`、`rawEmbeddings(forHexPrefix:)`、cached `fetchTagCounts`、`fetchAssets` 4k 抖动规避、`PRAGMA cache_size/mmap_size`。
- `DriveSyncEngine.swift` & `SyncOperations.swift`：快路径轻投影、`reconcile` 按 ID 批量加载、`writeEmbeddings` 按前缀读 raw BLOB、副后端 `takenNamesByParent` 预建、修复 `saveAssetLocally` 双重 `put` 与 `deviceID`/迁移状态缓存。
- `MediaPipeline.swift` & `MediaPipeline+Cache.swift`：`moveSource: true` 消除双拷贝、`evictBestEffort` 跳过无用 `thumbnailBytes()` 与本地无视频书签快速短路、可失效原件索引加速缓存统计。

## Phase 2：CharkleCore 智能检索、去重与并发
- `MoodboardCurator.swift` & `LiveCharkleEngine.swift`：`suggestFolders` 单遍按 `folderID` 聚合、`batchTriageInbox` 改批量调用、`@concurrent` 脱离引擎 actor、`Task.isCancelled` 合作取消、按 DB 版本失效的向量/特征内存缓存 + `Accelerate/vDSP` 相似度计算。
- `ColorExtractor.swift` & `VisualQueryIntelligence.swift`：`deltaE2000` 数学常量与乘法优化、减少临时数组分配。
- `SmartDeduplicator.swift`：`pHash`/`dHash` 剪枝前置、LSH `checkedPairs` 前置过滤、音频 64 点包络预归一化 + 等价时长滑动窗口、紧凑二进制指纹缓存（兼容旧 JSON）。

## Phase 3：CharkleCanvas 渲染、缩略图与情绪板
- `ThumbnailImageLoader.swift`：全局清空世代 vs 单资产失效版本、资产级 SwiftUI 修订订阅、冷解码非阻塞路径与异步低优 alpha 探测。
- `MoodboardCanvasView.swift` & `EditorialLayoutSolver.swift`：文档版本拓扑缓存 + 空间桶分组计数、拖动吸附有序索引、组框重排零字典求解 + `O(N)` 提交、视口裁剪非活跃选中手柄、向量包围盒缓存。
- `RingGalleryMetalView.swift` & `VirtualizedMasonryView.swift` & `HoverMediaPreview.swift` & `CanvasSupport.swift`：PSO 按设备缓存、prefetch 去重、Masonry `resolveSessionZoomAnchor` `O(K)`、`pasteboard.types` 前置、Hover 长 GIF 预解码流水线。

## Phase 4：CharkleApp 启动、Store 与高频视图
- `SidebarView.swift`、`InspectorView.swift`、`QuickLookOverlayView.swift`、`QuickLookRichViewers.swift`。
- `LibraryStore.swift`、`MoodboardStore.swift`、`SyncAndAIStore.swift`、`AppCoordinatorStore.swift`。
- `CompactIndexGalleryView.swift`、`GalleryFilmstripView.swift`、`PinterestInfiniteCanvasMac.swift`。

## Phase 5：全量验证与前后实测对比
- 运行 `swift build --build-tests -Xswiftc -warnings-as-errors`。
- 运行 `swift test --skip-build`（全部 558+ 测试 + 新增大规模基准与等价性测试）。
- 运行 `node scripts/test-figma-plugin.cjs` 与仓库纯净度自检。
- 输出优化前 vs 优化后真实毫秒数据对比表，并更新 Trellis 任务记录。
