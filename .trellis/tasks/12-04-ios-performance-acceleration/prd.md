# iOS 全链路无损性能优化（PRD）

## 1. 背景与目标

在 macOS 端完成全链路无损性能优化（Core SQLite v5 / Sync / MediaPipeline / Curator / SmartDeduplicator + Canvas + App，commit `fbf1b08`）之后，iOS / iPadOS 端已经自动继承了共享 `CharkleCore` 的底层加速，但在 `ios/CharkleMobile/` 自身的状态管理、缩略图缓存观察粒度、120Hz 画布与画廊渲染路径上仍存在多处高倍放大瓶颈。

本任务目标：在 **100% 保持功能、UI、数据安全（R1–R4）、全部契约测试与设计规范零回归** 的前提下，对 iOS / iPadOS 全链路进行系统性无损提速，并以可复现的微基准与契约测试量化前后收益。

## 2. 范围边界

- **纳入范围**：
  - `ios/CharkleMobile/Stores/`（`MobileAppStore.swift`、`MobileAppStore+CustomOrder.swift`、`MobileThumbnailCache.swift`）
  - `ios/CharkleMobile/Views/`（`PinterestInfiniteCanvasMobile.swift`、`MoodboardStudioView.swift`、`MasonryGalleryView.swift`、`MobileCompactIndexGalleryView.swift`、`AssetDetailView.swift`、`MoodboardsListView.swift`、`MobileVisualVersionCompareView.swift`、`GoogleDriveSyncSettingsView.swift`、`RootShellView.swift`）
  - `Tests/CharkleTests/PerformanceMobileBenchmarksTests.swift`（可复现的 iOS 端热路径基准、等价性验证与源码契约测试）
  - `.trellis/tasks/12-04-ios-performance-acceleration/`
- **严格排除**：
  - 不改动 `windows/`、`android/`、`web/`、`Sources/CharkleApp/`、`Sources/CharkleCanvas/`、`Resources/BrowserExtension/`。
  - 不向 `ios/CharkleMobile/` 新增 `.swift` 文件（保持 `project.pbxproj` 零漂移）。
  - 不执行自动 `git push`。

## 3. 核心验收标准

1. **Store 重载、查找与局部刷新（Layer 1）**：
   - `reloadAll()` 在无文本/色彩筛选时将 3 次全库/收件箱/当前作用域 SQLite 查询 + 1 次同步全盘 `cacheStats()` 目录遍历收敛为 **单次全库读取 + 内存派生收件箱与当前作用域**，并将 `cacheStats()` 延迟至设置页按需加载；同时为 `folders`/`smartFolders`/`boards`/`tagCounts`/`libraryAssetCount`/`inboxCount` 加变更守卫，避免无效 SwiftUI 刷新与重复 App Group 写盘。
   - `loadSyncAndStorageState()` 由串行 8 步 `await` 改为并发 `async let`。
   - `liveAsset(id:)`、`folder(byID:)`、`folderSubtreeIDSet(rootID:)`、`applyHydratedAsset(_:)`（非分组字段变更快路径）、`replaceCachedAsset(_:)`、`patchAssets` 均降为 **O(1)** 索引访问；消除 `applyUnfoldedAssets` 重复折叠与全量重建 `cachedPrimaryByGroupID`；为 `filteredInboxAssets` 增加版本键缓存。
   - `MobileThumbnailCache` 引入零 `String` 分配的 `MobileThumbnailCacheKey` 与单资产级 `@Observable` revision token（`observableRevision(for:)`），避免单张缩略图失效广播唤醒整屏卡片。
2. **120Hz 画布与画廊渲染（Layer 2）**：
   - `PinterestInfiniteCanvasMobile` 引入 512px 二维空间哈希网格与代际去重、限制回收池上限（64）、缓存角标展示态与静态 SF Symbol 配置，消除 120Hz 惯性平移中的 O(N) 全量扫描与逐帧图标重建。
   - `MoodboardStudioView` 将点阵背景 1,500–2,000 次独立 `context.fill` 合并为单 `Path` 单次填充；缓存节点排序与 `nodeByID` 并做视口裁剪（始终保留选中与拖拽中节点）；缓存 Auto Editorial 布局并使用 16 字节 UUID 比较；连线与墨迹 `Canvas` 复用 `nodeByID` 并裁剪视口外图元。
   - `MasonryGalleryView` 在 `VirtualizedMasonrySnapshot` 增加 `indexByID` 映射，消除拖拽排序与横划多选时的 `O(N)` 数组复制和双线性查找。
   - `MobileCompactIndexGalleryView` 缓存单趟分类统计、筛选结果、`indexByID` 与 Bento 行切片，消除每帧 5 次 `.filter` 与 `Array(items.enumerated())` 全量复制。
3. **详情页、设置页与联动一致性（Layer 3）**：
   - `AssetDetailView`、`MoodboardsListView`、`MobileVisualVersionCompareView`、`GalleryCardView`、`CompactIndexRow`、`MoodboardNodeTile` 全面接入按资产隔离的 `observableRevision(for:)`。
   - `GoogleDriveSyncSettingsView` 打开时主动刷新存储/同步状态，确保延迟 `cacheStats()` 后设置页读数始终实时准确。
4. **验证门禁**：
   - 无 iCloud 冲突副本（`git ls-files --others --exclude-standard | grep ' 2\.'` 为空）。
   - `swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build` 全量通过（含所有 iOS 契约测试、数据安全 R1–R4 测试与新增 `PerformanceMobileBenchmarksTests`）。
   - `xcodebuild -project ios/CharkleMobile.xcodeproj -scheme CharkleMobile -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/charkle-ios-sim CODE_SIGNING_ALLOWED=NO build` 零错误通过，且改动文件零警告。
   - 仓库纯度检查 0 违规，所有优化具备真实前后基准对比。
