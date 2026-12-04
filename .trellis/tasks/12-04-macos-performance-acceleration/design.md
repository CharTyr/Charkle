# 技术设计：macOS 全链路无损性能优化

## 1. 改动边界声明（Change Boundary）

- **现状与目标的最小行为差距**：功能输出 100% 不变，仅消除 20k–100k 素材库与 200+ 节点情绪板下的 `O(N²)`/`O(F×N)` 扫描、SQLite `CAST(payload AS TEXT)` 全表 JSON 解析、`assetCache` 4k 抖动悬崖、单资产更新全库重建、全盘目录重扫、缩略图全局失效风暴与主线程同步阻塞。
- **问题真实所在层**：
  1. `Sources/CharkleCore/Database/LibraryDatabase.swift` & `SQLiteConnection.swift`
  2. `Sources/CharkleCore/Intelligence/MoodboardCurator.swift` & `ColorExtractor.swift` & `VisualQueryIntelligence.swift`
  3. `Sources/CharkleCore/Media/MediaPipeline.swift` & `MediaPipeline+Cache.swift` & `SmartDeduplicator.swift`
  4. `Sources/CharkleCore/Sync/DriveSyncEngine.swift` & `SyncOperations.swift`
  5. `Sources/CharkleCore/LiveCharkleEngine.swift`
  6. `Sources/CharkleCanvas/ThumbnailImageLoader.swift` & `MoodboardCanvasView.swift` & `EditorialLayoutSolver.swift` & `RingGalleryMetalView.swift` & `HoverMediaPreview.swift` & `VirtualizedMasonryView.swift`
  7. `Sources/CharkleApp/Stores/LibraryStore.swift` & `MoodboardStore.swift` & `SyncAndAIStore.swift` & `AppCoordinatorStore.swift`
  8. `Sources/CharkleApp/Views/SidebarView.swift` & `InspectorView.swift` & `CompactIndexGalleryView.swift` & `GalleryFilmstripView.swift` & `Pinterest/PinterestInfiniteCanvasMac.swift` & `QuickLookOverlayView.swift` & `QuickLookRichViewers.swift` & `MainWindowView.swift`
- **等价性证明方式**：每项算法/索引优化均配对「朴素基线 vs 优化实现」精确输出比对测试（ID 顺序、分数、分组、版本栈代表、CRDT 线字节、缓存淘汰结果 100% 一致）。

---

## 2. 分层无损优化架构

### Layer A — `CharkleCore`（SQLite、缓存、同步、去重、智能检索与媒体管线）

1. **SQLite Schema 索引投影列 + 缓存防抖动（`LibraryDatabase.swift`）**
   - Schema 升级迁移（向后兼容旧库）：为 `assets` 新增并回填索引列：
     - `version_group_id TEXT`、`version_pinned INTEGER NOT NULL DEFAULT 0`、`version_number INTEGER NOT NULL DEFAULT 1`
     - `last_opened REAL`、`activity_time REAL NOT NULL DEFAULT 0`
     - `is_video_bookmark INTEGER NOT NULL DEFAULT 0`、`is_linked_original INTEGER NOT NULL DEFAULT 0`
   - 对应索引：`assets_version_group`（partial `WHERE version_group_id IS NOT NULL`）、`assets_activity_active`（partial `WHERE trashed = 0`）、`assets_inbox_group`（partial `WHERE folder_id IS NULL AND trashed = 0`）、`assets_linked_unbound`（partial `WHERE is_linked_original = 1 AND trashed = 0`）、`assets_video_bookmark`（partial `WHERE is_video_bookmark = 1 AND trashed = 0`）、`asset_vectors_model(embedding_model, asset_id)`。
   - 提升 SQLite 页缓存 `PRAGMA cache_size = -32000`（32 MB）与 `PRAGMA mmap_size = 134217728`（128 MB）。
   - `fetchRecentAssets(limit:)`：改用索引列（无 `CAST(payload AS TEXT)` 与 4× `json_extract`），当库中无版本栈或借助索引分批拉取 top-K，严格保持 `isPinnedPrimary DESC, versionNumber DESC, createdAt DESC, id DESC` 与 `activity DESC, id ASC` 语义一致。
   - `inboxCount()`：改用 `COUNT(DISTINCT COALESCE(version_group_id, id))` 走覆盖索引（零 JSON 解析）。
   - `versionStackedAssets()` & `assetsInVersionGroup(_:includeTrashed:)`：直接走 `version_group_id` 索引，替代全表 `CAST(payload AS TEXT)` 与 `applyBatchPatch` 内的 `O(M×N)` `assetsWithPayloadContaining` 循环。
   - `assetQuery` 视频筛选：改用 `is_video_bookmark = 1` 严格匹配 `AssetRecord.matchesMediaKindFilter(.video)`。
   - `fetchAssets` 防 `assetCache` 抖动：当 `limit == nil` 且结果规模可能大于 `assetCache.countLimit`（或单次未命中比例超过阈值）时，改走单次流式 `SELECT a.id, a.payload`（且不驱逐/污染小缓存或提高 `countLimit` 上限策略），避免 250 次未缓存 `IN (...)` 往返；`PRAGMA data_version` 跨连接失效与回滚清缓存保持原样。
   - 缓存 `fetchTagCounts()` 并在 `put`/`removeAsset`/事务回滚/外部写入时失效，使 `quickJump` 按键零全表 `JOIN GROUP BY`。
   - 新增轻量查询：`unboundCloudLinkedAssetIDs()`、`assets(ids:)` 批量查询、`rawEmbeddings(forHexPrefix:)`、`folderTopTags()`。

2. **智能推荐、相似图与颜色计算（`MoodboardCurator.swift` / `ColorExtractor.swift` / `VisualQueryIntelligence.swift` / `LiveCharkleEngine.swift`）**
   - `MoodboardCurator.suggestFolders`：评分循环内直接按 `folderID` 维护 top-3 得分，消除 `O(T×F×N)` 重复过滤，严格保留空理由过滤、均值、置信度、平局排序。
   - `LiveCharkleEngine.batchTriageInbox` 离线回退：改为批量调用 `curator.suggestFolders(for:)`（消除 24× 重复加载全库与向量）。
   - 并发隔离：将 `MoodboardCurator` 重计算逻辑标记 `@concurrent`，消除 Swift 6.2 `NonisolatedNonsendingByDefault` 下对 `LiveCharkleEngine` actor 的独占阻塞，并在大循环内合作检查 `Task.isCancelled`。
   - 向量与 `VNFeaturePrintObservation` 有界内存缓存：在 `LibraryDatabase` / `MoodboardCurator` 层按数据库版本（含回滚与跨连接 `data_version`）维护有界 LRU/版本化缓存（解档后的 featurePrint 与预 L2 归一化的 Float32 向量），配合 `Accelerate/vDSP`（`vDSP_dotpr`）加速余弦相似度；结果与原标量公式保持等价。
   - `LabColor.deltaE2000` 内联常量 `25^7 = 6_103_515_625.0`、三次乘法代 `pow(_, 7)`、`sqrt(a*a+b*b)` 代 `hypot`；减少 `VisualQueryIntelligence` 每资产临时数组分配。

3. **媒体管线、缓存账本与智能去重（`MediaPipeline.swift` / `MediaPipeline+Cache.swift` / `SmartDeduplicator.swift`）**
   - `MediaPipeline` 本地文件导入传 `moveSource: true` 消除 staging→Originals 双重全文件拷贝；单次流式读取仅在需要 MD5 时算 MD5。
   - `MediaPipeline+Cache.swift`：`evictBestEffort` 路径跳过无用的 `thumbnailBytes()` 全盘 `Thumbnails/` + `Previews/` 枚举，并在纯本地模式无视频书签时快速短路；同时维护可按目录 mtime/写操作失效的增量原件清单缓存，在淘汰事务内严格保留原有一切 pin / 待同步内容 / 租约 / 未刷新外部编辑 (`mayHoldUnrefreshedEdit`) 保护检查。
   - `SmartDeduplicator.swift`：
     - 视觉比对先做 2-cycle `pHash`/`dHash` 汉明距离剪枝再做 192 字节 `rgbMAD`（仅对 `minStd >= 3.5` 常规路径，完全保留纯色/低方差分支语义），且在 LSH 桶碰撞中先做快检再插入 `checkedPairs`（防千万级哈希集合爆内存）。
     - 音频去重预计算一次 64 点归一化包络与统计量，并按有效时长排序使用与原公式完全等价的滑动窗口剪枝（保留缺失/非有限/`<= 0.2s` 原兜底规则与完全一致的边排序/聚类结果）。
     - 指纹缓存由巨型整型数组 JSON 迁移为紧凑二进制编码（兼容读取旧 `dedup-fingerprints-v1.json` 并在写盘时平滑落盘，按单条失效避免整文件重写风暴）。

4. **同步引擎与本地写入（`DriveSyncEngine.swift` / `SyncOperations.swift`）**
   - `DriveSyncEngine`：`tryFastPathNoOp` 使用 SQL 轻量 `unboundCloudLinkedAssetIDs()` 替代全库解码；`reconcile` 仅按变更 ID 批量加载受影响素材；`writeEmbeddings` 仅查询脏 2-hex 前缀的原始 `embedding` BLOB（不再加载全库 `vectors()`）；副后端预建 `takenNamesByParent` 消除 `O(N²)`。
   - `SyncOperations.saveAssetLocally`：消除 `isLocalOriginalCached` 与 `linkedOriginalPath` 差异触发的必然第二次 `put()`；缓存 `deviceID` 与 `projectionMigrated` 状态，减少单资产写入 SQLite 往返。

---

### Layer B — `CharkleCanvas`（缩略图、情绪板、Masonry、Ring、Hover）

1. **缩略图加载器定向失效与冷路径合并（`ThumbnailImageLoader.swift`）**
   - 拆分全局清空世代 `fullClearGeneration` 与单资产失效版本 `assetInvalidationVersions`（带超限兜底递增 `fullClearGeneration`）。
   - `loadBox` / `loadOriginalImage` 仅在匹配资产版本或全局清空变化时丢弃在途结果，彻底修复单资产同步失效丢弃所有在途可见解码的问题。
   - `AssetThumbnailSurface` 与 `CroppedImageCacheKey` 改订阅目标资产级修订，避免 1 张图更新唤醒情绪板上 200+ 缩略图并清空所有裁剪缓存。
   - 冷解码优先直接返回已有缩略图（避免阻塞 6 路解码槽做同步 `Originals/` 遍历与 20 MB 原图 alpha 扫描），并将必要的 alpha 探测合并/延后到低优先级后台任务再定向失效对应 ID。

2. **情绪板大画板加速（`MoodboardCanvasView.swift` / `EditorialLayoutSolver.swift`）**
   - 缓存按文档版本驱动的 `sortedNodes`、`nodesByID` 与 `groupChildCounts`（利用空间桶预筛选候选，再跑原精确旋转包含判断，保持多重归属与锁定语义）。
   - 节点拖动吸附在拖动开始时构建按 X/Y 排序的候选边缘/中心数组，拖动过程二分查找 6pt 阈值窗口并零堆数组分配，严格保留平局顺序、Command 绕过与排除规则。
   - `EditorialLayoutSolver.reflowNodesInsideGroupFrame`：缓存子节点排序与宽高比、16 轮候选评分零字典分配（仅对胜出方案构造 `[UUID: BoardRect]`），提交时 `O(N)` 单遍映射替代 `O(N×C)` `firstIndex`。
   - `FreeformSelectionHandlesLayer` 与节点裁剪：视口裁剪离屏非活跃选中手柄（始终保留正在拖拽/缩放/旋转的活跃手势宿主），消除 `Cmd+A` 挂出上千 `NSView`/手柄并在 120Hz 平移缩放下全量重算的雪崩。
   - 向量层缓存墨迹包围盒与连接线保守包围盒，视口裁剪跳过离屏路径重建。

3. **Ring / Masonry / Hover 精确优化**
   - `RingGalleryMetalView`：按 `MTLDevice.registryID` 缓存已编译 `MTLRenderPipelineState` 消除切入 Ring 时的同步 MSL 重编译卡顿；`prefetchAroundCurrentOffset` 按 `lastPrefetchedCenterVirtual` 去重；fragment shader 用乘法替代 `pow(_, 4.0)`。
   - `VirtualizedMasonryView`：`resolveSessionZoomAnchor` 改遍历可见项检查 `selectedAssetIDs.contains`（`O(K)` 替代 `O(S)`）；缓存紧凑几何元数据并在 `⌘A`/键盘操作时避免全量复制 `AssetRecord`；`CanvasSupport.isInternalDrag` 先判 `pasteboard.types`。
   - `HoverMediaPreview`：长 GIF/WebP 启用增量缓存/下一帧预解码流水线并加 `autoreleasepool`，避免 `O(F²)` 逐帧重解。

---

### Layer C — `CharkleApp`（启动、Store、侧栏、检查器、列表与画布）

1. **`SidebarView.swift`**：废纸篓右键菜单（折叠与展开两处）由 `library.allAssetsByID.values.contains(where: \.isTrashed)` 改为 `library.trashedAssetCount > 0`，彻底消除每次渲染的全库扫描与对 `allAssetsByID` 的错误观察耦合。
2. **`InspectorView.swift` & `QuickLookOverlayView.swift`**：
   - 隐藏态（`!isActive`）短路重主体计算；Quick Look 影院模式传递 `isActive: showsInspectorPane`。
   - `refreshInspectorContext` 加短防抖（例如 120ms）与取消保护，避免方向键连按排队十几个相似图/目录建议风暴；保持 `.similar` 徽标与信息面板行为不变。
   - 情绪板右侧快速添加列表提前截断至显示上限（停止扫描全库），避免每次输入/拖节点扫描 10 万项。
   - `QuickLookRichViewers`：`EmbedStreamWebPlayerViewMac.updateNSView` 按 `webView` 身份去重避免重复写 `@Observable`；Markdown 规范化移入现有 `@concurrent` 读文件任务。
3. **`LibraryStore.swift` & `MoodboardStore.swift` & `SyncAndAIStore.swift` & `AppCoordinatorStore.swift`**：
   - `LibraryStore`：`cachedRecentActivityAssets` 保持有界上限（如 256 项，覆盖 Notch Shelf 与快速添加全部需求）并 O(1) 头部更新 `markAssetOpened`；`refreshAll` 数据无变化时跳过重复 `rebuildAssetDerivedCaches()`；补齐单资产更新（封面/视频片段/缓存释放）的 `suppressDerivedAssetRebuild` / `isUpdatingAssetsInPlace` 标记；`expandedStackAndTargetIDs` 复用 `cachedStackSiblingsByGroupID`；`refreshAssets` 在 `allAssetsByID` 已热且可内存派生时优先直接内存派生避免重复回查 SQLite。
   - `MoodboardStore.refreshCandidates`：空画板改用 `engine.fetchRecentAssets(limit: 24)`（替代拉取全库再 `.prefix(24)`），并批量化资产查找。
   - `SyncAndAIStore.loadAll()`：首屏启动不阻塞等待全盘 `cacheStats()` 与 3 次 `gdirect` 子进程探测（延迟至后台低优先级或打开设置页按需刷新）。
   - `AppCoordinatorStore`：为 `quickLookPlaylist` 维护 `O(1)` 索引定位，消除 10 万项下每次方向键 `firstIndex` 线性扫描。
4. **`CompactIndexGalleryView.swift` & `GalleryFilmstripView.swift` & `PinterestInfiniteCanvasMac.swift`**：
   - `CompactIndexGalleryView`：按 `(assetsRevision, quickScope, columns)` 缓存计数、过滤结果、行数组与 `id -> index` 映射；方向键定位改 `O(1)`；将高频滚动几何记录移出 `@State` 消除滚动重绘反馈循环。
   - `GalleryFilmstripView`：`ForEach` 直接遍历 `assets` 并用 `O(1)` 索引映射替代每帧 `Array(assets.enumerated())` 全量拷贝；方向键/点选定位改 `O(1)`。
   - `PinterestInfiniteCanvasMac`：按布局版本维护二维空间网格索引，视口同步仅遍历相交网格桶并按原序精确相交，保留 overscan、叠放顺序与复用行为，并给 `recycledTiles` 增加合理上限。
