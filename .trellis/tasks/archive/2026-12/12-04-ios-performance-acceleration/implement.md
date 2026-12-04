# iOS 全链路无损性能优化（实施清单）

## 阶段 1：可复现基准与等价性测试骨架
- [x] 创建 `Tests/CharkleTests/PerformanceMobileBenchmarksTests.swift`，覆盖以下核心热路径的 BEFORE/AFTER 对比基准与等价性校验：
  1. `MobileAppStore` 3 次 SQLite 读取 + 同步 `cacheStats()` vs 单次读取 + 内存派生（1,500+ 素材，含文件夹子树、收件箱、版本栈、回收站）
  2. `liveAsset(id:)` 5 段线性扫描 vs O(1) 哈希索引（10,000 素材 × 1,000 次查询）
  3. `applyHydratedAsset` 全量重折叠 vs O(1) 非分组原地更新（5,000 素材 × 200 次连续 AI 打标回填）
  4. `folderSubtreeIDSet` 逐候选重建 vs O(1) 预计算子树（200 文件夹 × 5,000 候选）
  5. `PinterestInfiniteCanvasMobile` 12,000 张卡片视口查询：全量扫描 vs 512px 空间哈希网格 + 叠放顺序等价断言
  6. `MoodboardStudioView` 400 节点视口裁剪与排序缓存 + Auto Editorial 布局缓存等价验证
  7. `MobileCompactIndexGalleryView` 5,000 条素材 5× `.filter` + `Array(enumerated())` + Bento 切行 vs 单趟缓存分区
  8. `MobileThumbnailCache` `MobileThumbnailCacheKey` 零字符串分配与单资产 revision 隔离源码契约验证

## 阶段 2：Layer 1 — Store 与缩略图缓存
- [x] 优化 `ios/CharkleMobile/Stores/MobileThumbnailCache.swift`（`MobileThumbnailCacheKey` + `AssetRevisionToken` + `observableRevision(for:)`，保持 alpha upgrade 契约）
- [x] 优化 `ios/CharkleMobile/Stores/MobileAppStore.swift` 与 `MobileAppStore+CustomOrder.swift`（单次读取 + 内存派生、`cacheStats` 懒加载、`loadSyncAndStorageState` 并发化、O(1) 索引体系、`applyHydratedAsset` O(1) 快路径、`filteredInboxAssets` 缓存、变更守卫）

## 阶段 3：Layer 2 — 120Hz 画布与画廊
- [x] 优化 `ios/CharkleMobile/Views/PinterestInfiniteCanvasMobile.swift`（512px 空间网格 + 回收池上限 64 + tile 展示态去重）
- [x] 优化 `ios/CharkleMobile/Views/MoodboardStudioView.swift`（单 `Path` 点阵、排序/布局缓存、视口裁剪、连线与墨迹裁剪，保持 R1/C2 契约）
- [x] 优化 `ios/CharkleMobile/Views/MasonryGalleryView.swift`（`indexByID` O(1) 排序/横划多选 + 单资产缩略图 revision）
- [x] 优化 `ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift`（单趟缓存分区 + `ForEach(items)` + O(1) 重排 + 单资产缩略图 revision）

## 阶段 4：Layer 3 — 详情页、侧边栏与设置页联动
- [x] 更新 `AssetDetailView.swift`、`MoodboardsListView.swift`、`MobileVisualVersionCompareView.swift` 接入 `observableRevision(for:)`
- [x] 更新 `RootShellView.swift` 使用 `store.folder(byID:)`
- [x] 更新 `GoogleDriveSyncSettingsView.swift` 打开时按需刷新 `loadSyncAndStorageState()`

## 阶段 5：全量验证与闭环
- [x] 冲突副本扫描（空）
- [x] `swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build` 全绿
- [x] `xcodebuild -project ios/CharkleMobile.xcodeproj -scheme CharkleMobile -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/charkle-ios-sim CODE_SIGNING_ALLOWED=NO build` 零错误且改动文件零警告
- [x] 运行 `PerformanceMobileBenchmarksTests` 记录真实实测倍率
- [x] 仓库纯度检查 + 更新 Trellis 任务状态为 `completed` + 本地提交（不 `git push`）
