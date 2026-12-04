# iOS 全链路无损性能优化（技术设计）

## 1. 架构分层与无损等价设计

### Layer 1：状态与缓存层（`ios/CharkleMobile/Stores/`）

#### 1.1 `MobileAppStore.swift`
1. **单次读取 + 内存派生（`reloadAll()`）**
   - 现状：`reloadAll()` 并发执行 `fetchAssets(onlyInbox: true)` + `fetchAssets(includeSubfolders: true, includeTrashed: true)` + `engine.cacheStats()`，再同步执行 `engine.inboxCount()` 与 `await reloadAssets()`（第 3 次全库 SQLite 查询）。
   - 优化：
     - 仅保留一次 `fetchAssets(matching: FilterCriteria(includeSubfolders: true, includeTrashed: true))`。
     - `allActive = allFetched.filter { !$0.isTrashed }`，`rawInbox = allActive.filter { $0.folderID == nil }`（与 SQLite `onlyInbox: true` 的 `createdAt DESC` 顺序完全一致）。
     - `inboxCount = inboxAssets.count`（已核实 `LibraryDatabase.inboxCount()` SQL 为 `SELECT COUNT(DISTINCT COALESCE(version_group_id, id)) FROM assets WHERE folder_id IS NULL AND trashed=0`，与折叠后 `inboxAssets.count` 数学等价）。
     - 当 `effectiveCriteria()` 无 `searchQuery` 且无 `selectedColorHex` 时，直接通过 `deriveScopedAssetsInMemory(from: allFetched, scope: scope, criteria: query)` 在内存中完成筛选与排序，跳过第 3 次 SQLite 往返与反序列化；否则（文本/语义/色彩检索）仍走 `await reloadAssets()` 保留 FTS5、语义增强和 Lab ΔE 精确查询。
     - 从 `reloadAll()` 移除 `engine.cacheStats()`（全盘遍历 `Originals/`、`Thumbnails/`、`Previews/`）；改为在 `loadSyncAndStorageState()`（设置页/同步页打开时）以及 `updateCacheBudget`/`evictCacheNow`/`refreshVideoCacheState` 时按需刷新；`patchAssets` 变更 `pinnedOffline` 时改为非阻塞后台刷新 `cacheStats`。
     - 变更守卫：仅当 `folders`/`smartFolders`/`boards`/`tagCounts`/`libraryAssetCount`/`inboxCount` 发生实际变化时赋值；仅当 `folders` 实际变化或首次加载时触发 `publishSharedFoldersSnapshot()` 写 App Group 快照。
   - **并发设置状态加载**：`loadSyncAndStorageState()` 内 8 个独立 `engine` 查询通过 `async let` 并行拉取。

2. **O(1) 索引与增量维护**
   - `rebuildFolderCaches()` 同步构建 `cachedFolderByID: [UUID: FolderRecord]` 和 `cachedSubtreeIDsByFolderID: [UUID: Set<UUID>]`，使 `folder(byID:)`、`currentScopeTitle`、`folderSubtreeIDSet(rootID:)`、`revealAssetInLibrary` 均为 O(1)。
   - 新增 `@ObservationIgnored` O(1) 索引：`cachedLiveAssetByID`、`cachedPrimaryByGroupID`、`cachedVisibleAssetIndexByID`、`cachedInboxAssetIndexByID`、`cachedUnfoldedAssetIndexByID`、`cachedUnfoldedInboxIndexByID`、`cachedActiveRepIndexByID`。
   - `liveAsset(id:)` 降为直接查 `cachedLiveAssetByID[id]`（O(1)），消除 5 段线性遍历。
   - `applyHydratedAsset(_:)` 判断 `isTrashed`、`folderID`、`richMetadata?.versionStack` 及当前排序键是否变化；若未变化（如 AI 打标、EXIF/视频规格回填、标题备注编辑），直接按索引原地 O(1) 更新各数组与字典，不触发 `recomputeFoldedLists()` 全库重折叠！若关键字段变化则回退 `recomputeFoldedLists()` 保持 100% 行为一致。
   - `applyUnfoldedAssets` 避免对 `scope != .trash` 重复构造无用的 `Self.foldVersionStacks(raw)` 折叠结果，并复用增量维护的 `cachedPrimaryByGroupID`（保留 `resolvedFolded = AssetRecord.foldVersionStacks(` 契约调用）。
   - 为 `filteredInboxAssets` 增加基于 `(inboxMutationVersion, criteria, customOrderVersion)` 的非追踪缓存（保留 `var filteredInboxAssets: [AssetRecord]` 与 `!asset.matchesMediaKindFilter(filter.kinds)` 契约签名）。
   - 维护单调版本号 `inboxMutationVersion`、`customOrderVersion`（配合已有 `assetsMutationVersion`）供各视图 O(1) 缓存命中。

#### 1.2 `MobileThumbnailCache.swift`
- **零字符串分配键**：定义 `final class MobileThumbnailCacheKey: NSObject`，直接哈希/比较 `assetID: UUID` 与 `tier: ThumbnailTier`，替代每帧 `"\(assetID.uuidString):\(tier.rawValue)" as NSString`。
- **单资产级 `@Observable` 通知隔离**：
  - 新增 `@Observable fileprivate final class AssetRevisionToken { var version: Int = 0 }`（`fileprivate` 满足 Swift 6 `@Observable` 宏约束）与有界缓存（上限 2,048 条，超限时安全淘汰并结合 `fullClearGeneration`）。
  - 提供 `func observableRevision(for assetID: UUID) -> Int` 读取 `fullClearGeneration &+ token.version`；单资产失效只递增对应 `token.version`，全量清空只递增 `fullClearGeneration`。
  - 保留既有 `revision` 属性向后兼容，并完整保留 `if !engine.needsLazyAlphaThumbnailUpgrade(for: assetID),` 与 `dropFlattenedThumbnailsIfAlphaUpgradePending(assetID: asset.id)` 契约代码。

---

### Layer 2：120Hz 画布与画廊视图（`ios/CharkleMobile/Views/`）

#### 2.1 `PinterestInfiniteCanvasMobile.swift`
- **512px 二维空间哈希网格**：按布局版本构建 `cellMap: [Int64: [Int]]`（cellSize = 512pt），配合 `queryGeneration: UInt64` + `seenGeneration: [UInt64]` 数组，在 `syncVisibleTiles()` 中仅查询与 `expandedWorld` 相交的桶并按原索引升序保证叠放顺序 100% 一致。
- **回收池上限**：`recycledTiles` 超过 64 个时直接释放，避免缩小时常驻上百个空 `UIView`。
- **`PinterestSpatialTileUIView` 展示态去重**：缓存 `lastInTray`/`lastFastPickMode`/`lastDimmed` 与静态 `UIImage.SymbolConfiguration`，120Hz 平移与惯性帧中状态未变时零 SF Symbol 重建与零 CALayer 颜色写操作。

#### 2.2 `MoodboardStudioView.swift`
- **单 `Path` 点阵背景**：将约 1,500–2,000 次 `context.fill(Path(ellipseIn:))` 合并为单个 `Path` + 单次 `context.fill(dotsPath, with: .color(dotColor))`。
- **文档衍生缓存 + 视口裁剪**：用轻量 `@MainActor final class MoodboardRenderCache` 缓存排序后的 `(groupNodes, foregroundNodes, nodeByID)` 与 Auto Editorial 求解结果（使用 16 字节 `UUID.uuid` 元组比较替代 `uuidString` 分配）。
- **视口裁剪**：结合当前 `viewportSize`、`canvasOffset`、`canvasScale` 计算扩展可见世界矩形（加 320pt 缓冲），仅挂载视口内节点，且**强制始终保留 `selectedNodeID` 与 `activeDraggingNodeID`**，保障拖拽、编辑、选择 100% 行为无损。
- **连线与墨迹裁剪**：`Canvas` 复用缓存 `nodeByID` 并跳过端点/包围盒完全在扩展视口外的连线与笔迹。
- **严守 R1 / C2 契约**：`canvasPanGesture`、`canvasMagnifyGesture`、`fitCanvasToViewport` 绝不调用 `scheduleSave` 或 `markActiveMoodboardEdited`。

#### 2.3 `MasonryGalleryView.swift`
- `VirtualizedMasonrySnapshot` 构建时同步写入 `indexByID: [UUID: Int]`（零额外遍历）。
- `updateReorder` 与 `applyRangeSelection` 改用 `snapshot.indexByID` O(1) 定位，彻底消除 120Hz 拖拽排序/横划多选时的 `displayedAssets.map(\.id)` 全量复制与线性扫描。
- `GalleryCardView` 的 `.task(id:)` 切换至 `store.thumbnails.observableRevision(for: asset.id)`。

#### 2.4 `MobileCompactIndexGalleryView.swift`
- 新增 `@MainActor final class CompactIndexPartitionCache`：按 `(assetsMutationVersion, displayedAssets 指针/首尾/数量, quickCategory, bentoColumns)` 单趟计算并缓存 `docCount`、`mediaCount`、`filteredItems`、`indexByID` 与 `bentoRows`。
- 主列表改为 `ForEach(items)` + `indexByID[item.id]`，消除每次 `body` 求值时的 5 次全量 `.filter` 与 `Array(items.enumerated())` 全量复制。
- `handleReorder` 使用 `indexByID` O(1) 查找替代 `items.map(\.id)` + 双线性扫描。
- `CompactIndexRow` `.task(id:)` 切换至 `store.thumbnails.observableRevision(for: primaryAsset.id)`。

---

### Layer 3：详情页、侧边栏与设置页联动

- `AssetDetailView`（`FilmstripThumbCell`、`AssetStageContentView`、`resizableInspectorPreview`）、`MoodboardsListView`、`MobileVisualVersionCompareView` 切换至按资产隔离的 `observableRevision(for:)`。
- `RootShellView` 使用 `store.folder(byID:)` O(1) 查找替代 `store.folders.first(where:)`。
- `GoogleDriveSyncSettingsView` 在 `.onAppear` 时触发 `Task { await store.loadSyncAndStorageState() }`，与延迟 `cacheStats()` 闭环配合。
- 所有改动严格遵守 `MobileUIParityRegressionTests` 规范（零 `·`、零 purple/indigo、正文字号 ≥ 12pt、合法圆角阶梯、使用 `CharkleCore.SortOrder`）。
