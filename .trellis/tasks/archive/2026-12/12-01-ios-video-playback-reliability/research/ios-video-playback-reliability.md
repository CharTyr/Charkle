# iOS / iPadOS 视频播放可靠性调研与对齐方案

> **关联任务**：`.trellis/tasks/12-01-ios-video-playback-reliability`  
> **目标平台**：`ios/CharkleMobile/`（共享 `Sources/CharkleCore/`）  
> **基线参照**：macOS `v1.6.0`（`Sources/CharkleApp/` + `Sources/CharkleCore/`）  
> **关联契约**：`.trellis/spec/cross-platform/index.md`（§6 第 6/8 项）、`.trellis/spec/backend/error-handling.md`（§3）、`.trellis/spec/frontend/index.md`、`.trellis/spec/macos/native-design-system.md`（§3.2 第 3 项）、`docs/PLATFORM_MATRIX.md`、`.trellis/tasks/11-28-macos-ios-web-video-studio-clips-auth-cache-parity/prd.md`

---

## 0. 全局现状与共享核心就绪度

`Sources/CharkleCore/` 已完整包含 macOS `v1.6.0` 落地的所有底层契约与引擎能力（`AssetRecord.hasAttachedVideoFile` / `hasLocalVideoOriginal` / `hasPlayableBoundVideo`、原位绑定 `attachVideoFileToBookmark`、缓存列举与释放 `listDownloadedVideoCache` / `releaseBookmarkLocalVideos` / `releaseAllDownloadedVideoCache`、`PlaybackLeases` 引用计数租赁、`CacheStats` 视频缓存扩展字段、`QuickLookPreviewPreferences` 8 类格式规则与 `autoPlayVideo = false`、`VideoPlatformResolver.embedHTML(for:autoPlay:)`、`VideoTechnicalMetadata` / `VideoSpecFormatter`），且均无未保护的 AppKit 依赖，iOS 端可直接复用，**无需修改 `/.charkle/` 线协议**。

当前 `ios/CharkleMobile/` 仍停留在 `v1.5.1` 的视频行为，存在 6 项核心能力缺口及若干 iOS 专属边界风险（包括 `RootShellView` 外链直跳误拦已绑定视频书签、`LazyHStack` 翻页生命周期与 `AVAudioSession` 抢占背景音乐、单页内自行释放导致被自身租约拦截、`MobileStreamingVideoPlayerView` 候选耗尽后静默黑屏/无重试、以及 `Info.plist` 缺少后台音频声明导致 PiP 中断）。

---

## 1. 逐项深度调研与落地方案

### 1.1 书签绑定本地视频优先播放（离线可用，在线流式兜底）

#### 当前 iOS 流程
- **舞台渲染分支过窄**：`ios/CharkleMobile/Views/AssetDetailView.swift:1313-1345` 仅在 `asset.mediaKind == .video` 时挂载 `MobileLocalVideoStageView`，其余 `webBookmark` 全部落入 `socialPostStage`（`AssetDetailView.swift:1503-1545`）或 `webPageStage`（`AssetDetailView.swift:1835-1882`），无条件渲染 `MobileStreamingVideoPlayerView`，完全忽略已原位绑定的本地视频文件（离线直接失败）。
- **原件拉取门控过窄**：`AssetDetailView.swift:1433-1437` 的 `.task` 仅在 `asset.mediaKind == .video` 时调用 `store.engine.originalURL(for: asset.id)`，不会为 `asset.hasPlayableBoundVideo` 解析本地或云端视频原件。
- **外链直跳误拦截风险**：`ios/CharkleMobile/Views/RootShellView.swift:756-760` 中 `openAsset` 判定 `asset.isExternalWebLink && !hasRichWebPreview` 时直接 `UIApplication.shared.open(url)`。而 `AssetRecord.isExternalWebLink`（`Sources/CharkleCore/Contracts/CoreModels.swift:1771-1773`）定义为 `mediaKind == .webBookmark && !isGitHubRepo && !isSocialPost && externalWebURL != nil`——若一条普通网页书签在桌面端绑定了视频并同步到 iOS，且 `webPage` 摘要/附件为空，点击将直接跳出到 Safari 而非进入内联播放器。同理 `ios/CharkleMobile/Views/MasonryGalleryView.swift:2745`、`ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift:915` 的上下文菜单标题及 `ios/CharkleMobile/Stores/MobileAppStore.swift:2261` 的 `copyAssetToPasteboard` 也仅判断 `isExternalWebLink`。
- **检查器视频规格缺失**：跨平台契约 `.trellis/spec/cross-platform/index.md` §6 第 8 项要求书签 `pixelWidth × pixelHeight` 标注为封面尺寸而非视频分辨率，且 `VideoSpecFormatter`（`Sources/CharkleCore/Contracts/VideoSpecFormatter.swift:7`）已就绪；当前 `DetailInspectorPanel`（`AssetDetailView.swift:3917-3919`）统一显示「尺寸」，尚未区分已绑定视频与 `richMetadata?.videoMetadata`。

#### macOS 参考实现
- **判定谓词**：`Sources/CharkleApp/Views/QuickLookOverlayView.swift:218-228` 定义 `isBoundBookmarkLocalVideo = asset.mediaKind == .webBookmark && asset.hasLocalVideoOriginal && originalURL != nil` 与 `isVideoBookmarkEligibleForDownload`。
- **加载与舞台优先级**：`QuickLookOverlayView.swift:865-868` 统一在 `.task(id: asset.id)` 中调用 `library.resolveOriginalURL(for: assetID)`；`QuickLookOverlayView.swift:954-963` 将 `isBoundBookmarkLocalVideo` 置于 `githubRepo` / `socialPost` / `webBookmarkDetailCard` 之前，优先渲染 `QuickLookVideoPlayerView(url: url, ...)`，并以 `"\(asset.id.uuidString):bound:\(url.path)"` 作为 `.id` 隔离本地/在线切换时的视图身份。

#### 复用的 Core API 签名
- `Sources/CharkleCore/Contracts/CoreModels.swift:1719-1733`：
  - `AssetRecord.hasAttachedVideoFile: Bool`（`video/*` MIME 或 `mp4/mov/m4v/webm/mkv/avi` 扩展名）
  - `AssetRecord.hasLocalVideoOriginal: Bool`（`isLocalOriginalCached && hasAttachedVideoFile`）
  - `AssetRecord.hasPlayableBoundVideo: Bool`（`mediaKind == .webBookmark && hasAttachedVideoFile && (isLocalOriginalCached || driveFileID != nil)`）
- `Sources/CharkleCore/Contracts/CoreServiceProtocols.swift:113, 115`：
  - `nonisolated func cachedOriginalURL(for asset: AssetRecord) -> URL?`（同步零等待快速命中本地文件）
  - `func originalURL(for assetID: UUID) async throws -> URL`（本地未缓存时自动按主/副云端后端下载原件并更新 `isLocalOriginalCached = true`）
- `Sources/CharkleCore/Contracts/VideoSpecFormatter.swift:7`：`VideoSpecFormatter`（与桌面端一致的视频规格格式化）。

#### 建议的 iOS 接入点与状态归属
- **状态归属**：
  - `MobileAppStore`：新增 `func resolveOriginalURL(for asset: AssetRecord) async throws -> URL`（优先同步命中 `engine.cachedOriginalURL(for:)`，未命中再 `await engine.originalURL(for: asset.id)`，成功后拉取最新 `engine.fetchAsset(id:)` 调用 `applyHydratedAsset` 以即时刷新 `hasLocalVideoOriginal` 和 `videoMetadata`）。
  - `AssetStageContentView`（`AssetDetailView.swift:1268`）：持有每页的本地原件解析状态枚举 `enum LocalVideoResolutionState { case idle, resolvingCloud, ready(URL), failed(String), fallbackToStream }`，避免将云端下载中、离线失败、已释放混同为 `localOriginalURL == nil`。
- **视图接入点**：
  1. `AssetDetailView.swift:1313`：将本地视频舞台判断扩展为 `let wantsLocalVideoStage = (asset.mediaKind == .video) || (asset.hasPlayableBoundVideo && !preferOnlineStreamFallback)`。对于社交/网页书签，**保留下方的帖文/网页卡片信息与操作区**（或全屏影院模式下仅展示纯视频舞台），在卡片顶部播放器槽位内优先挂载 `MobileLocalVideoStageView`（标识「本地缓存」/「离线保留」胶囊），而非直接丢弃社交摘要与章节信息；当 `localVideoState` 为 `.resolvingCloud` 时在封面图上叠加「正在从云端拉取原视频…」进度提示；当 `.failed` 时提供「重试下载」与「改用在线播放」（若存在 `hasInlineStreamVideo` / `hasStreamableVideo`）双按钮。
  2. `AssetDetailView.swift:1420-1438`：`.task` 的 `id` 需包含 `asset.hasPlayableBoundVideo` 与 `asset.contentHash`（防止原位下载绑定或释放缓存后 `localOriginalURL` 不刷新！）；对 `asset.mediaKind == .video || asset.hasPlayableBoundVideo` 先同步读 `store.engine.cachedOriginalURL(for: asset)` 避免封面闪烁，未命中再异步调用 `store.resolveOriginalURL(for: asset)`。
  3. `RootShellView.swift:756-760`：`hasRichWebPreview` 条件补入 `|| asset.hasPlayableBoundVideo`，确保已绑定视频的普通网页书签点击后进入 `AssetDetailView` 离线播放而非跳 Safari；同步更新 `MasonryGalleryView.swift:2745`、`MobileCompactIndexGalleryView.swift:915`（`asset.isExternalWebLink && !asset.hasPlayableBoundVideo`）。
  4. `DetailInspectorPanel`（`AssetDetailView.swift:3893-3940`）：若 `asset.richMetadata?.videoMetadata` 非空或属于纯在线视频书签，展示对齐 macOS 的 `视频规格` 分区（复用 `VideoSpecFormatter`），并将 `webBookmark` 的 `pixelWidth × pixelHeight` 标注为「封面尺寸」。

#### 边界场景
- **离线播放已缓存书签**：`hasLocalVideoOriginal == true` 时同步命中 `cachedOriginalURL`，零网络请求直接播放；不触发 `VideoPlatformResolver.resolvePlaybackPlan`。
- **跨端同步后的云端未下载绑定视频**：桌面端原位下载后同步到 iOS，`hasPlayableBoundVideo == true` 但 `isLocalOriginalCached == false`（`driveFileID != nil`）。在线时自动调用 `originalURL(for:)` 拉取后本地播放；离线时捕获网络错误，展示清晰中文提示 +「重试」+（若非纯离线环境可切换到）「在线流式播放」兜底。
- **原位绑定 / 释放后即时切换**：用户在 `AssetDetailView` 内点击下载绑定或释放缓存时，`asset.contentHash` 与 `asset.hasLocalVideoOriginal` 变更必须立刻触发舞台在 `MobileLocalVideoStageView` 与 `MobileStreamingVideoPlayerView` 之间无刷新切换，并复位 `preferOnlineStreamFallback = false`。

---

### 1.2 iOS 下载原位绑定、可回收临时缓存、单条/批量释放与设置管理

#### 当前 iOS 流程
- **社媒视频下载仍新建重复素材**：`ios/CharkleMobile/Stores/MobileAppStore.swift:1534-1545` 在 `post.isZeroDownloadVideoBookmark` 分支调用 `VideoPlatformResolver.downloadVideo(...)` 后直接 `engine.ingest([.fileURL(videoFile)], ...)` 并执行 `updateAssets` 拷贝标题/备注/标签，产生一条与原书签割裂的新 `.video` 素材。
- **网页视频下载同样新建重复素材**：`MobileAppStore.swift:1689-1696` 对 `webAsset.mediaKind == .webBookmark && attachment.kind == .video` 仍走 `engine.ingest([.fileURL(videoFile)], ...)`。
- **所有入口文案与状态未感知 `hasLocalVideoOriginal`**：
  - `AssetDetailView.swift:567-617`（顶栏 `...` 菜单）、`1632-1662`（社媒舞台主按钮）、`1922-1948` & `2000-2020`（网页舞台按钮）、`3582-3645`（检查器社媒区，且缺少网页视频状态/释放区）。
  - `MasonryGalleryView.swift:2960-2984`（卡片长按菜单仍为「保存视频为独立素材」/「保存网页视频为独立素材」）与 `2378-2444`（多选底部操作栏缺少批量「释放本地视频缓存」）。
  - `MobileAppStore.swift:1367-1379`（导入完成 Toast 动作按钮）。
- **设置页无视频缓存明细与释放入口**：`ios/CharkleMobile/Views/MobileSettingsView.swift:196-232` 仅展示 `thumbnailBytes`、`originalCacheBytes`、`pinnedOfflineBytes`、预算滑块与通用「清理可回收缓存」（`evictCacheNow`），未展示 `CacheStats` 新增的 4 个视频缓存字段，也没有 `downloadedVideoCacheItems` 列表或单条/批量释放入口。

#### macOS 参考实现
- **双路径原位绑定**：
  - 社媒视频：`Sources/CharkleApp/Stores/LibraryStore.swift:942-955` 在 `post.isZeroDownloadVideoBookmark` 时调用 `engine.attachVideoFileToBookmark(assetID: postAsset.id, fileURL: videoFile, storagePolicy: .temporaryCache)`。
  - 网页视频：`Sources/CharkleApp/Stores/LibraryStore.swift:1106-1119` 在 `webAsset.mediaKind == .webBookmark && attachment.kind == .video` 时同样调用 `engine.attachVideoFileToBookmark(..., storagePolicy: .temporaryCache)` 并刷新缩略图缓存。
- **Store 封装与释放回执**：
  - `Sources/CharkleApp/Stores/LibraryStore.swift:2334-2400`：`attachVideoFileToBookmark`、`listDownloadedVideoCache`、`releaseBookmarkLocalVideos`、`releaseAllDownloadedVideoCache`（释放后逐条 `fetchAsset` 更新内存缓存）。
  - `Sources/CharkleApp/Stores/SyncAndAIStore.swift:885, 901, 989-1045`：维护 `downloadedVideoCacheItems: [DownloadedVideoCacheItem]`，释放后刷新 `cacheStats` 与 `downloadedVideoCacheItems`，并精准处理 `report.skippedPlayingCount`（`skippedPlayingSuffix`：`"; \(n) 个正在播放的视频已跳过"` / `"\(n) 个视频正在播放，稍后再释放"`）。
- **检查器与 Quick Look 释放 UI**：`Sources/CharkleApp/Views/InspectorView.swift:1893-1918, 1998-2023` 与 `QuickLookOverlayView.swift:1572-1605` 展示「本地视频（临时缓存 / 离线保留）」与「释放缓存」按钮。
- **设置页视频缓存区**：`Sources/CharkleApp/Views/Settings/LibrarySettingsPane.swift:249-322` 展示「已下载视频缓存」摘要、「释放可回收视频」按钮，以及可展开的已下载视频列表（每条含体积、临时缓存/离线保留标签与单条「释放」按钮）。

#### 复用的 Core API 签名
- `Sources/CharkleCore/Contracts/CoreServiceProtocols.swift:75-85`：
  - `func attachVideoFileToBookmark(assetID: UUID, fileURL: URL, storagePolicy: VideoBookmarkStoragePolicy) async throws -> AssetRecord`
  - `func listDownloadedVideoCache() async throws -> [DownloadedVideoCacheItem]`
  - `func releaseBookmarkLocalVideos(assetIDs: [UUID], forcePinned: Bool) async throws -> ReleaseLocalVideoReport`
  - `func releaseAllDownloadedVideoCache(includePinned: Bool) async throws -> ReleaseLocalVideoReport`
- `Sources/CharkleCore/Contracts/MediaModels.swift:17-154`：
  - `CacheStats`: `downloadedVideoBytes`, `downloadedVideoCount`, `reclaimableVideoBytes`, `reclaimableVideoCount`
  - `VideoBookmarkStoragePolicy`: `.temporaryCache`（`pinnedOffline = false`） / `.pinOffline`（`pinnedOffline = true`）
  - `DownloadedVideoCacheItem`: `assetID`, `title`, `platformLabel`, `fileName`, `fileSizeBytes`, `durationSeconds`, `pinnedOffline`, `clipCount`, `sourceURL`
  - `ReleaseLocalVideoReport`: `releasedAssetIDs`, `releasedCount`, `freedBytes`, `skippedPinnedCount`, `skippedUnsupportedCount`, `skippedPlayingCount`, `cacheStats`
- **注意平台差异**：`VideoPlatformResolver.downloadVideo` 与 `downloadGenericWebVideo`（`Sources/CharkleCore/Media/VideoPlatformResolver.swift:1609-1710`）在 iOS 端仅支持直链 MP4/MOV/M4V/WebM（`yt-dlp` 分支位于 `#if os(macOS)` 内），下载失败时已返回清晰中文提示，iOS 端透传 Toast 即可，无需引入桌面端工具链安装 UI。

#### 建议的 iOS 接入点与状态归属
- **`MobileAppStore`（状态与方法）**：
  - 新增 `@Observable` 状态：`var downloadedVideoCacheItems: [DownloadedVideoCacheItem] = []`、`var isManagingVideoCache: Bool = false`。
  - 修改 `extractMediaFromSocialPost`（`MobileAppStore.swift:1534`）：在 `post.isZeroDownloadVideoBookmark` 分支改调 `engine.attachVideoFileToBookmark(assetID: postAsset.id, fileURL: videoFile, storagePolicy: storagePolicy)`（默认 `.temporaryCache`，支持可选参数 `storagePolicy: VideoBookmarkStoragePolicy = .temporaryCache`）；成功调用 `applyHydratedAsset(bound)` + `thumbnails.invalidate(assetIDs: [bound.id])` + `refreshVideoCacheState()`，Toast 更新为「已原位缓存到本地（临时缓存）」或「已原位保存并离线保留」；**保留**非视频书签（普通图片/多图帖/GIF）的独立提取逻辑不变。
  - 修改 `extractMediaFromWebPageAsset`（`MobileAppStore.swift:1689`）：当 `webAsset.mediaKind == .webBookmark && attachment.kind == .video` 时改调 `engine.attachVideoFileToBookmark(assetID: webAsset.id, fileURL: videoFile, storagePolicy: storagePolicy)`，同样更新缓存并刷新 `downloadedVideoCacheItems`。
  - 修正 `extractAllMediaFromSocialPost`（`1859`）、`extractAllMediaFromLinkAsset`（`1782`）与 `extractMediaFromSelectedLinks`（`1821`）的完成文案：区分「原位绑定本地视频」与「提取为独立素材」。
  - 新增 `refreshVideoCacheState()`（在 `loadSyncAndStorageState()` 中并行拉取 `engine.cacheStats()` 与 `engine.listDownloadedVideoCache()`）。
  - 新增 `releaseBookmarkLocalVideos(assetIDs:forcePinned:)` 与 `releaseAllDownloadedVideoCache(includePinned:)`：成功后刷新 `cacheStats` + `downloadedVideoCacheItems`，逐条对 `report.releasedAssetIDs` 执行 `fetchAsset` -> `applyHydratedAsset`，并在 `hasConnectedCloudBackend` 时静默触发 `syncNow(quiet: true)`；按 `SyncAndAIStore.swift:1000-1039` 生成含 `skippedPlayingCount` 的 Toast 反馈。
- **UI 接入点**：
  - `AssetDetailView.swift`：
    - 顶栏 `...` 菜单、`socialPostStage` 主操作区、`webPageStage` 操作区、`DetailInspectorPanel` 社媒/网页区：按 `asset.hasLocalVideoOriginal` 分支——未下载时提供「下载到本地（临时缓存）」（及二级选项/长按或菜单项「下载并离线保留」），已下载时显示状态徽标（「临时缓存」/「离线保留」+ 文件体积）与「释放本地缓存」按钮（**注意先停播并释放当前页租约，见 §1.3**）。
    - 注意 `DetailInspectorPanel` 现有「离线置顶原图」Toggle（`AssetDetailView.swift:3550`）已写入 `pinnedOffline`，对已绑定视频书签可将其文案动态适配为「离线保留原视频」，开启即从可回收缓存转为 `pinnedOffline = true` 并刷新 `cacheStats` / `downloadedVideoCacheItems`。
  - `MasonryGalleryView.swift`：
    - 卡片右键菜单（`2960-2984`）：已下载视频书签展示「释放本地视频缓存」，未下载展示「下载视频到本地」。
    - 多选批处理栏（`2378-2444`）：当选中项包含 `hasLocalVideoOriginal && mediaKind == .webBookmark` 时，在 `Menu` 中增加「释放本地视频缓存（N 项）」（调用 `releaseBookmarkLocalVideos(assetIDs: ..., forcePinned: false)`，并处理 `skippedPinnedCount` / `skippedPlayingCount` 提示）。
  - `MobileSettingsView.swift`（`196-232`「存储与离线缓存」分区）：
    - 新增 `metricRow` 展示 `已下载视频缓存（\(downloadedVideoCount) 项）` 与 `可回收视频（\(reclaimableVideoCount) 项）`。
    - 新增「释放可回收视频」按钮（`disabled(store.isManagingVideoCache || store.cacheStats.reclaimableVideoCount == 0)`，调 `releaseAllDownloadedVideoCache(includePinned: false)`）。
    - 当 `!store.downloadedVideoCacheItems.isEmpty` 时新增 `NavigationLink(value: MobileSettingsRoute.downloadedVideos)`（或可折叠列表）进入「已下载视频管理」子页，逐条展示标题、平台、体积、片段数、`临时缓存 / 离线保留` 标签、支持切换离线保留与左滑/按钮单条「释放」（`forcePinned: true`）。

#### 边界场景
- **释放时保留全部元数据与片段标注**：`MediaPipeline.revertBookmarkVideoOriginalToStub` 保留封面、标签、备注、评分、`videoClipAnnotations`、`ClipThumbnails/` 并清空 `videoMetadata`，iOS 端无需手工清字段，但必须 `applyHydratedAsset(fresh)` 更新内存中的 `AssetRecord`（否则检查器仍显示旧 `fileSizeBytes` 与 `videoMetadata`）。
- **LRU 清理与 `evictCacheNow()`**：`LiveCharkleEngine.evictCacheNow()` 已通过 `MediaPipeline+Cache.swift:120-134` 自动回收未钉选的已下载书签视频；`MobileAppStore.evictCacheNow()`（`3251`）需同步调用 `refreshVideoCacheState()` 并对已回收资产刷新列表（或 `reloadAll()`），避免设置页列表和画廊状态滞后。

---

### 1.3 播放租约（`beginPlaybackLease` / `endPlaybackLease`）

#### 当前 iOS 流程
- 全 `ios/CharkleMobile/` **零调用** `beginPlaybackLease(for:)` / `endPlaybackLease(_:)`。
- 当 iOS 处于播放本地视频或已下载书签视频期间，若后台同步触发 `evictBestEffort`、用户在多窗口（iPad Split View）操作设置页点击「清理可回收缓存」/「释放可回收视频」，或系统触发 `setCacheBudgetBytes`，底层文件会被直接删除或替换回 `.md` 存根，导致正在播放的 `AVPlayer` 突然报解码/IO 失败。

#### macOS 参考实现
- **Quick Look 租约**：`Sources/CharkleApp/Views/QuickLookOverlayView.swift:156-169` 定义 `swapPlaybackLease(for:)`：先释放旧 `playbackLeaseToken`，再对 `mediaKind == .video || mediaKind == .audio || mediaKind == .webBookmark` 获取新 token；获取后立即校验 `guard !Task.isCancelled, coordinator.quickLookAssetID == asset.id`，若已切换或关闭则立即 `endPlaybackLease(token)` 绝不泄漏。在 `.task(id: asset.id)`（`824`）调用，在 `.onDisappear`（`932-935`）兜底释放。
- **Filmstrip 租约**：`Sources/CharkleApp/Views/GalleryFilmstripView.swift:28-29, 1319-1324, 1355-1365` 采用闭包注入 `beginPlaybackLease` / `endPlaybackLease`，同样带取消态反释放保护。
- **Core 契约**：`.trellis/spec/backend/error-handling.md` §3；`Sources/CharkleCore/Media/MediaPipeline+Cache.swift:4-31` 中 `PlaybackLeases` 为进程内线程安全（`Mutex<[UUID: UUID]>`）按 token 引用计数表，`evict(keeping:)` 与 `releaseBookmarkLocalVideos` 均通过 `withUnleasedAsset(id)` 原子校验，已租赁资产在释放时记入 `ReleaseLocalVideoReport.skippedPlayingCount`。

#### 复用的 Core API 签名
- `Sources/CharkleCore/Contracts/CoreServiceProtocols.swift:116-117`：
  - `func beginPlaybackLease(for assetID: UUID) async -> UUID`
  - `func endPlaybackLease(_ token: UUID) async`

#### 建议的 iOS 接入点与状态归属
- **`MobileAppStore`**：新增透传辅助方法 `func beginPlaybackLease(for assetID: UUID) async -> UUID` 与 `func endPlaybackLease(_ token: UUID) async`（供视图层及 PiP 控制器调用，避免视图直接散落持有 `engine` 细节）。
- **`AssetDetailView`（单一权威持有者）**：
  - 在 `AssetDetailView` 顶层持有 `@State private var playbackLeaseToken: UUID?` 与 `@State private var playbackLeaseAssetID: UUID?`（**不要**放在 `AssetStageContentView` 中，因为 `ScrollView(.horizontal)` + `LazyHStack` 会同时挂载相邻页，容易出现旧页 `onDisappear` 与新页 `onAppear` 竞态）。
  - 在 `.task(id: currentAssetID)` 中第一行调用 `await swapPlaybackLease(for: currentAsset)`：
    1. 释放旧 token（如有）。
    2. 仅对 `asset.mediaKind == .video || asset.mediaKind == .audio || asset.mediaKind == .webBookmark` 获取新 token（涵盖书签原位下载绑定前后的连续保护，且在 `originalURL(for:)` 从云端下载原件前即持租，防止边下边被 LRU 回收）。
    3. `await` 返回后严格检查 `guard !Task.isCancelled, currentAssetID == asset.id`，否则立刻 `await store.endPlaybackLease(token)`。
  - 在 `.onDisappear` 中无条件兜底释放 `playbackLeaseToken`（使用 `Task { await store.endPlaybackLease(token) }`）。
- **页内主动释放本地视频的租约协调（关键修复点）**：
  - 由于 `AssetDetailView` 对当前页持有租约，若用户在 `AssetDetailView` 内部（顶栏/舞台/检查器）主动点击当前素材的「释放本地缓存」，**必须先暂停并卸载当前本地播放器、主动调用 `await releaseActivePlaybackLease(for: asset.id)` 交出本页租约**，再调用 `store.releaseBookmarkLocalVideos(assetIDs: [id], forcePinned: true)`；否则 `LiveCharkleEngine.releaseBookmarkLocalVideos` 会因本页租约命中 `withUnleasedAsset` 而返回 `skippedPlayingCount == 1` 导致按钮点不动！
  - 反之，若用户在 `MobileSettingsView`（例如 iPad 多窗口 Split View 另一侧）或全局批量清理时触发释放，而另一视图或 PiP 仍在播放该视频，则**保留**租约不动，由 Core 原子跳过并返回 `skippedPlayingCount`，前端 Toast 明确提示「N 个视频正在播放，稍后再释放」。

#### 边界场景
- **快速左右翻页**：`.task(id: currentAssetID)` 会自动取消上一页的 `swapPlaybackLease` 任务；配合返回后的 `!Task.isCancelled && currentAssetID == asset.id` 双检，确保快速滑过 20 个视频零租约泄漏。
- **PiP 画中画跨界面播放**：当用户开启 PiP 后关闭 `AssetDetailView`，`AVPlayer` 仍由系统 PiP 托管继续读取磁盘文件。需为 PiP 单独持有一枚 `pipLeaseToken`（因 `PlaybackLeases` 按 token 引用计数，与详情页租约互不干扰），在 `AVPlayerViewControllerDelegate.playerViewControllerWillStartPictureInPicture` 获取、在 `didStopPictureInPicture` 释放。

---

### 1.4 本地与流式播放器失败恢复与重试

#### 当前 iOS 流程
- **本地播放器静默吞错**：`ios/CharkleMobile/Views/AssetDetailView.swift:2106-2111` 的 `MobileLocalVideoStageView` 复用 `MobileDirectStreamPlayerController` 并传入空闭包 `onPlaybackFailed: {}`。一旦 `asset.load(.isPlayable)` 返回 `false` 或 `AVPlayerItem.status == .failed`，视图停留在永久黑屏，无自动重试，也无错误提示与重试按钮。
- **缺失中途中断监听与状态保持**：`MobileDirectStreamPlayerController.Coordinator`（`AssetDetailView.swift:2406-2499`）未监听 `AVPlayerItem.failedToPlayToEndTimeNotification`；未记录 `lastKnownTime` 和用户真实播放意图 `wasPlaying`；未做 `ObjectIdentifier(item)` 校验防止旧 item 延迟回调污染新 item；未区分不可恢复的 `AVError.Code`（如格式不支持、解码器缺失）。
- **流式播放器候选耗尽无恢复路径**：
  - `MobileStreamingVideoPlayerView.handleDirectStreamFailure()`（`AssetDetailView.swift:2387-2397`）仅顺序递增 `directStreamIndex`，耗尽后设 `allDirectStreamsFailed = true` 并在有 `embedPlayer` 时切网页播放器。
  - **严重缺口**：当 `allDirectStreamsFailed == true` 且 `plan?.embedPlayer == nil`（常见于抖音直链 `x-expires` 过期、通用网页直链 MP4 403/断网）时，`plan?.hasPlayableSource` 依然为 `true`（因为 `directStreams` 数组非空），导致 `body`（`2202-2262`）只渲染静态 `coverSurface`，**无任何报错文案、无重新解析（re-resolve）按钮、无原站打开入口**！
  - 即使 `plan?.hasPlayableSource == false`（`2235-2262`），也只有「在 XX 打开」，缺少「重试」按钮重新触发 `resolvePlan()`。
  - `MobileEmbedStreamWebView`（`AssetDetailView.swift:2545-2626`）未设置 `WKNavigationDelegate`，遇到网页加载失败或 WebContent 进程被 iOS 内存回收（`webViewWebContentProcessDidTerminate`）时无法感知与重载。

#### macOS 参考实现
- **`QuickLookVideoPlayerView` & `QuickLookAVPlayerRepresentable.Coordinator`**（`Sources/CharkleApp/Views/QuickLookOverlayView.swift:2095-2380`）：
  - **自动退避延迟**：`static let automaticRetryDelays: [Duration] = [.milliseconds(350), .milliseconds(850)]`（最多自动重试 2 次）。
  - **不可重试错误分类**：`nonisolated static func isRetryable(_ error: NSError?) -> Bool`（`2335-2351`），当 `error.domain == AVFoundationErrorDomain` 且错误码属于 `.fileFormatNotRecognized` / `.fileFailedToParse` / `.decoderNotFound` / `.contentIsProtected` / `.contentIsNotAuthorized` / `.incompatibleAsset` 时立即判定不可重试，直接展示错误覆层。
  - **Item 身份防串台**：`let itemID = ObjectIdentifier(item)` 校验同时守卫 `\.status` KVO（`2225-2226`）、`failedToPlayToEndTimeNotification`（`2238-2239`）与 `seek` 完成回调（`2297`）。
  - **进度与播放意图追踪**：`0.25s` 周期时间观察器记录 `lastKnownTime` 并在 `.playing` 时归零 `automaticRetryCount`；独立 `timeControlStatus` KVO 记录 `wasPlaying`（在 `item.status == .failed`、`retryTask != nil`、`pendingResume != nil` 时忽略 AVFoundation 隐式暂停）。
  - **断点续播重建**：`rebuildItem(resumeAt:play:)` 写入 `pendingResume`，在 `.readyToPlay` 后以 `.zero` 容差精确 `seek`，完成后仅在 `!wasSuspended && resume.play` 时恢复 `player.play()`。
  - **统一错误覆层**：`Color.black.opacity(0.72)` 遮罩 + `exclamationmark.triangle` + 「视频暂时无法播放」+ `failureMessage` + 「重试」按钮（递增 `manualRetryToken` 触发 `retryManually()`）。

#### 建议的 iOS 接入点与状态归属
- **可复用纯逻辑抽取（可选，便于单元测试）**：将 `isRetryable(_ error: NSError?) -> Bool` 与 `automaticRetryDelays: [Duration]`（`[.milliseconds(350), .milliseconds(850)]`）提炼到 `CharkleCore`（例如 `Sources/CharkleCore/Media/VideoPlaybackRecovery.swift`）或保留在 iOS 侧并与 macOS 保持 1:1 语义一致。提炼到 `CharkleCore` 可让 macOS 与 iOS 共享同一份 `AVError` 白名单并用 Core 单测直接覆盖。
- **本地播放器（`MobileLocalVideoStageView` + `MobileLocalVideoPlayerController`）**：
  - 将本地视频控制器从纯流式控制器拆分或扩展为完整支持 macOS `QuickLookAVPlayerRepresentable.Coordinator` 恢复状态机的 `AVPlayerViewController` 封装：
    - 保留 `AVPlayerItemVideoOutput` 帧捕获桥接（重建 item 时无缝重新注册）。
    - 引入 `automaticRetryDelays = [.milliseconds(350), .milliseconds(850)]`、致命 `AVError.Code` 判定、`ObjectIdentifier(item)` 守卫、`failedToPlayToEndTimeNotification`、`0.25s` 进度追踪 + `timeControlStatus` 意图追踪、`manualRetryToken`。
    - 在 `MobileLocalVideoStageView` 叠加统一错误覆层（文字 `>= 12pt`，遵循 `MobileUIParityRegressionTests` 规范）：展示错误原因与「重试」按钮；若当前是已绑定书签视频且存在在线来源，额外提供「改用在线播放」按钮。
- **流式播放器（`MobileStreamingVideoPlayerView` + `MobileDirectStreamPlayerController` + `MobileEmbedStreamWebView`）**：
  1. `MobileDirectStreamPlayerController.Coordinator` 补齐 `ObjectIdentifier(item)` 校验、`failedToPlayToEndTimeNotification` 监听与 `lastKnownTime` 记录；对单个直链的中途瞬时断流允许最多 1 次 `350ms` 原位重建恢复（非致命错误），若仍失败再回调 `onPlaybackFailed` 切下一个候选流。
  2. `MobileStreamingVideoPlayerView` 新增 `@State private var resolveAttempt: Int = 0`（纳入 `.task(id: "\(playbackKey):\(isActivePage):\(resolveAttempt)")`）与 `var isStreamingExhausted: Bool { allDirectStreamsFailed && plan?.embedPlayer == nil }`。
  3. 当 `isStreamingExhausted || plan?.hasPlayableSource == false` 时，在 `coverSurface` 上展示统一恢复覆层：提示「视频连接已失效，请重新获取播放地址」（耗尽态）或「暂无法直接流式播放此视频」（无源态），提供主按钮「重试」（重置状态并递增 `resolveAttempt` 重新执行 `resolvePlan()` 以刷新抖音/B 站签名链接）及次按钮 `openActionLabel`（外部浏览器打开）。
  4. `MobileEmbedStreamWebView.Coordinator` 实现 `WKNavigationDelegate`（`didFail`、`didFailProvisionalNavigation`、`webViewWebContentProcessDidTerminate`），通过 `onEmbedFailed` 回调展示「网页播放器加载失败」+「重试」按钮（递增 `embedReloadToken` 重载）。

#### 边界场景
- **翻页暂停与恢复**：非活跃页（`isActivePage == false`）必须立即 `retryTask?.cancel()`，绝不在后台页偷偷重试或弹出音频；切回活跃页若此前已处于错误态，保留错误覆层供用户点击「重试」。
- **PiP 期间的重建**：若系统处于 PiP 状态时发生临时中断，保持同一 `AVPlayer` 实例（调用 `player.replaceCurrentItem(with: newItem)` 而非替换 `controller.player`）可避免 PiP 窗口被系统强行关闭——这正好与 macOS `QuickLookAVPlayerRepresentable` 复用单一 `AVPlayer` 的设计一致！

---

### 1.5 默认暂停播放（`autoPlayVideo = false`）

#### 当前 iOS 流程
- **直链与本地播放器强制自动播放**：`ios/CharkleMobile/Views/AssetDetailView.swift:2474-2476` 中 `MobileDirectStreamPlayerController.Coordinator.attach` 写死：
  ```swift
  if self.isActive {
      player.play()
  }
  ```
  导致翻页到任意本地视频或流式视频书签立即出声播放。
- **内嵌网页播放器未透传 `autoPlay`**：`AssetDetailView.swift:2564` 写死 `config.mediaTypesRequiringUserActionForPlayback = []`；`AssetDetailView.swift:2623` 调用 `VideoPlatformResolver.embedHTML(for: embed)` 未传入偏好值。
- **未接入共享偏好模型**：`MobileAppStore` 尚未持久化 `QuickLookPreviewPreferences`，`MobileSettingsView` 无「打开视频时自动播放」开关。

#### macOS 参考实现
- **Core 默认值**：`Sources/CharkleCore/Contracts/MediaModels.swift:255-268` 中 `QuickLookPreviewPreferences.autoPlayVideo` 默认 `false`；`Sources/CharkleCore/Media/VideoPlatformResolver.swift:1323-1348` 中 `embedHTML(for:autoPlay:)` 默认 `autoPlay = false`（输出 `autoplay=0` 且从 `iframe allow` 移除 `autoplay;`）。
- **Store 持久化**：`Sources/CharkleApp/Stores/AppCoordinatorStore.swift:418-430, 573-577` 将 `QuickLookPreviewPreferences` 以 JSON 存入 `UserDefaults.standard`，暴露 `autoPlayVideo` 计算属性。
- **播放器接线**：
  - `QuickLookOverlayView.swift:957, 1020, 1042, 1233` 透传 `autoPlay: coordinator.autoPlayVideo`。
  - `QuickLookRichViewers.swift:1408-1410`（`if self.shouldAutoPlay && !self.wasSuspended { player.play() }`）、`1501`（`config.mediaTypesRequiringUserActionForPlayback = autoPlay ? [] : .all`）、`1572`（`VideoPlatformResolver.embedHTML(for: embed, autoPlay: autoPlay)`）。
  - `GeneralSettingsPane.swift:185-195` 提供「打开视频时自动播放」开关（副标题「关闭后打开本地视频与视频书签默认暂停在首帧」）。

#### 建议的 iOS 接入点与状态归属
- **`MobileAppStore`**：新增 `var quickLookPreferences: QuickLookPreviewPreferences`（`UserDefaults` key：`com.charkle.mobile.quickLookPreviewPreferences`，JSON 编解码，默认 `QuickLookPreviewPreferences()`，即 `autoPlayVideo == false`）与便捷属性 `var autoPlayVideo: Bool`。
- **`AssetDetailView.swift`**：
  - 将 `autoPlay: Bool = false` 逐层透传：`AssetStageContentView` -> `MobileLocalVideoStageView` & `MobileStreamingVideoPlayerView` -> `MobileDirectStreamPlayerController` & `MobileEmbedStreamWebView`。
  - `MobileDirectStreamPlayerController` 仅在 `self.isActive && self.shouldAutoPlay` 时调用 `player.play()`；默认暂停在首帧（确保 `AVPlayerItem` 就绪后显示第一帧画面而非黑屏，必要时在 `.readyToPlay` 且 `!shouldAutoPlay` 时保持 `rate == 0` 由 `AVPlayerViewController` 呈现首帧与中心播放键）。
  - `MobileEmbedStreamWebView`：
    - `config.mediaTypesRequiringUserActionForPlayback = autoPlay ? [] : .all`
    - `VideoPlatformResolver.embedHTML(for: embed, autoPlay: autoPlay)`
    - 记录 `coordinator.loadedAutoPlay`，当 `autoPlay` 变更时决定是否重载（注意仅在未播放或切换偏好时生效，避免用户已手动点播后因父视图刷新被打断）。
- **iOS `AVAudioSession` 延迟激活（关键体验优化）**：
  - 现有 `AssetDetailView.swift:2433-2434, 2573-2574` 在 `attach` / `makeUIView` 就立刻 `AVAudioSession.sharedInstance().setActive(true)`。当 `autoPlayVideo == false` 时，用户只是滑过一个视频页，就会把后台正在听的 Apple Music / 播客直接打断！
  - 应改为引入轻量 `@MainActor final class MobileAudioSessionCoordinator`（引用计数激活）：仅在 `AVPlayer.timeControlStatus == .playing`（或用户明确开始播放 / `autoPlay == true`）时调用 `setCategory(.playback, mode: .moviePlayback)` + `setActive(true)`；在所有活跃播放者（含 PiP）均停止/卸载后，才调用 `setActive(false, options: .notifyOthersOnDeactivation)` 恢复其他应用音频。

---

### 1.6 触屏影院模式与 8 类格式快速预览规则（iPhone vs iPad 差异化设计）

#### 当前 iOS 流程
- **仅存在简陋的点击显隐 Chrome**：`AssetDetailView.swift:97` 有 `@State private var isChromeVisible: Bool = true`，仅在 `ZoomableImageView.onSingleTap`（`1032-1039`）里切换；视频、社交帖子、网页、文档舞台**根本无法进入或退出沉浸模式**。
- **iPad 检查器显隐硬编码**：`AssetDetailView.swift:145` 将 `_isInspectorVisible = State(initialValue: true)` 写死，不读取全局或 8 类格式规则，也没有会话级 baseline 覆盖策略。
- **无影院模式视觉与退出兜底**：`isChromeVisible == false` 时整个 `topBar` 和 `photosBottomBar` 完全消失；对于 `AVPlayerViewController`（单击被原生播控拦截）或 `ScrollView` 社交卡片，如果默认进入影院模式，用户将找不到任何返回键或退出影院按钮！
- **设置页缺失**：`MobileSettingsView.swift` 无「快速预览」分区，无全局默认布局与 8 类格式覆盖配置。

#### macOS 参考实现与共享 Core 模型
- **Core 共享模型**（`Sources/CharkleCore/Contracts/MediaModels.swift:156-289`）：
  - `QuickLookPreviewMode`：`.fillLeft`（`"左侧放大"`）/ `.cinema`（`"影院模式"`）
  - `QuickLookFormatKey`（8 类全枚举 + 分类器 `QuickLookFormatKey.classify(_ asset: AssetRecord)`）：
    1. `.videoBookmark`（「视频书签」，优先识别 `asset.hasPlayableBoundVideo`、零下载视频书签、含视频网页书签）
    2. `.localVideo`（「本地视频」）
    3. `.image`（「图片与设计稿」，含 `.image`/`.animatedImage`/`.designFile`）
    4. `.socialPost`（「社交帖子」）
    5. `.webBookmark`（「网页书签」）
    6. `.document`（「文档与 PDF」）
    7. `.audio`（「音频」）
    8. `.model3D`（「3D 模型」）
  - `QuickLookFormatRule`：`.global`（`"跟随全局"`）/ `.fillLeft`（`"左侧放大"`）/ `.cinema`（`"影院模式"`）
  - `QuickLookPreviewPreferences`：`globalMode = .fillLeft`、`formatModes: [QuickLookFormatKey: QuickLookFormatRule] = [:]`、`autoPlayVideo = false`、`rule(for:)`、`setRule(_:for:)`、`resolvedMode(for:)`。
- **macOS 状态机与基线继承**（`Sources/CharkleApp/Views/QuickLookOverlayView.swift:150-204, 832-838`；规范 `.trellis/spec/macos/native-design-system.md` §3.2 第 3 项）：
  - `hasExplicitQuickLookModePref`：当前格式有非 `.global` 规则，或 `globalMode == .cinema`。
  - `ruleDefaultShowsInspector = (resolvedMode == .fillLeft)`。
  - 手动切换写入 `quickLookInspectorOverride` 并记录 `quickLookOverrideBaseline = ruleDefaultShowsInspector`；翻页时仅当新素材的 `ruleDefaultShowsInspector == quickLookOverrideBaseline` 且仍处于规则驱动下才沿用手动选择，否则清除 override 恢复新素材的格式规则；退出详情页即丢弃会话 override。
  - 影院模式视觉（`QuickLookOverlayView.swift:481-606, 961, 1046`）：加深暗幕、显示「影院模式」状态与可选「收起控制栏」（`eye.slash`）、媒体舞台移除最大宽高限制全幅铺满。
- **macOS 设置 UI**（`Sources/CharkleApp/Views/Settings/GeneralSettingsPane.swift:164-240`）：默认预览布局分段器 + 自动播放开关 + 折叠的 8 类格式逐项覆盖器。

#### 建议的 iOS / iPadOS 触屏等价方案（明确区分 iPad vs iPhone）

| 维度 | iPad（`horizontalSizeClass == .regular`） | iPhone / iPad 紧凑分屏（`horizontalSizeClass == .compact`） |
| :--- | :--- | :--- |
| **`.fillLeft`（左侧放大 / 标准预览）** | 左侧全尺寸舞台 + 右侧 `320pt` 常驻检查器（`showsInspectorPane == true`）+ 顶/底控制栏与胶片条可见 | 正常画廊底色 + 顶栏 / 胶片条 / 底部三段浮条可见；检查器按需由底栏 `info.circle` 以 `.sheet` 弹出 |
| **`.cinema`（影院模式）** | 收起右侧 `320pt` 检查器（`showsInspectorPane == false`），纯黑沉浸底面，视频/媒体舞台去除 `12pt` 边距与 `680pt` 宽限铺满视口；顶栏保留轻量影院状态与「收起控制栏（`eye.slash`）」按钮，收起后仅留角落极简半透明退出/展开胶囊 | 纯黑沉浸底面，隐藏系统状态栏、完整顶栏、胶片条与底部三段条，视频/媒体舞台全幅铺满（横屏友好）；为防止 `AVPlayerViewController` / `ScrollView` 吞掉单击导致无法退出，**在顶部安全区角落保留极简半透明悬浮双键**（返回 `<` + 退出影院 `arrow.down.right.and.arrow.up.left`，或单击非视频舞台切换显隐） |
| **触屏切换入口** | 顶栏或底栏「影院模式 / 详情栏」图标按钮（复用 `sidebar.right` / `arrow.up.left.and.arrow.down.right`）+ 外接键盘快捷键 `C` 与 `⌥⌘I` | 顶栏右侧（`...` 左侧）或底栏中心胶囊内新增触屏「影院模式」切换键（`arrow.up.left.and.arrow.down.right`），图片单点也可在标准/影院间切换 |
| **8 类格式规则与翻页行为** | 1:1 复刻 macOS `quickLookInspectorOverride` + `quickLookOverrideBaseline`：按格式自动切入 `.fillLeft` 或 `.cinema`，手动切换在同默认规则素材间保持，跨到不同规则格式（如图片 -> 视频书签）自动按新规则切换 | 复用同一 `quickLookModeOverride: QuickLookPreviewMode?` + `quickLookOverrideBaseline: QuickLookPreviewMode?` 状态机：若用户给「视频书签 / 本地视频」设为 `.cinema`，滑到视频自动进入全幅纯黑影院态；滑回「图片 / 文档」自动恢复标准顶/底栏 |
| **检查器显隐同步** | 未命中显式规则时保留 iPad 端默认 `isInspectorVisible` 偏好（可持久化至 `MobileAppStore.isPadDetailInspectorVisible`）；命中规则时由规则接管且不污染默认偏好 | 仅当外部调用方传入 `openInspectorImmediately: true` 时强制打开紧凑检查器 Sheet（优先于 `.cinema` 规则） |

- **设置页接入（`MobileSettingsView.swift`）**：
  - 在「外观与画廊」与「存储与离线缓存」之间新增 `Section("快速预览")`：
    1. `Picker("默认预览模式", ...)`：绑定 `store.quickLookPreferences.globalMode`（选项沿用 `QuickLookPreviewMode.allCases`，可在 footer 说明「iPad 上「左侧放大」会展开右侧信息栏，「影院模式」隐藏侧栏并全幅展示；iPhone 上「影院模式」会收起顶底栏进入纯黑沉浸预览」）。
    2. `Toggle("打开视频时自动播放", ...)`：绑定 `store.autoPlayVideo`（默认关闭）。
    3. `NavigationLink(value: MobileSettingsRoute.quickLookFormatRules)`（标题「按格式自定义预览模式」，右侧展示已自定义数量摘要如「默认」或「已自定义 2 项」），二级页以原生 `Form` 列出全部 8 项 `QuickLookFormatKey.allCases`，每项使用 `Picker` 菜单（`跟随全局` / `左侧放大` / `影院模式`），底部提供「全部恢复跟随全局」按钮。

---

## 2. 横切边界场景总表

| 场景 | 关键风险 | 设计对策 |
| :--- | :--- | :--- |
| **翻页（`LazyHStack` Pager）** | 相邻页保活不触发 `dismantle`；快速翻页造成租约泄漏或后台页出声 | 租约由 `AssetDetailView` 顶层 `swapPlaybackLease` 统一管理；`isActivePage == false` 立即 `pause()` + `retryTask?.cancel()` + 释放音频会话计数；`WKWebView` 调 `pauseAllMediaPlayback` + JS pause |
| **画中画（PiP）** | `ios/CharkleMobile/Info.plist` 当前未声明 `UIBackgroundModes: [audio]`；退页释放租约会删掉 PiP 正在读的缓存文件 | 若启用后台 PiP 需在 `Info.plist` 增加 `UIBackgroundModes` -> `audio`；通过 `AVPlayerViewControllerDelegate` 追踪 `isPiPActive`，PiP 期间独立持有一枚 `pipLeaseToken` 并保持单一 `AVPlayer` 实例与音频会话活跃，直至 `didStopPictureInPicture` 释放 |
| **音频会话（`AVAudioSession`）** | 默认暂停打开视频时若立即 `setActive(true)` 会掐断用户正在听的音乐；多页切换 `teardown` 的 `setActive(false)` 可能误杀下一页音频 | 引入 `@MainActor MobileAudioSessionCoordinator` 引用计数；仅在真正开始播放（`timeControlStatus == .playing` 或 `autoPlay == true`）时激活 `.playback/.moviePlayback`；监听 `interruptionNotification` 与 `routeChangeNotification`（拔耳机暂停） |
| **完全离线** | 已绑定视频被错误走在线流；云端未下载原件挂死转圈 | `hasLocalVideoOriginal` 优先走同步 `cachedOriginalURL` 零网络播放；云端拉取失败展示离线提示 +「重试」；在线流式失败展示明确提示 +「重试」 |
| **播放中释放缓存** | 页内点击「释放本地缓存」被自身租约拦截返回 `skippedPlayingCount == 1`；设置页/多窗口释放误删播放中文件 | 页内主动释放当前项：先停播卸载本地 `AVPlayer` 并交出本页租约，再调 `releaseBookmarkLocalVideos`；其他入口（设置页/批量/LRU）保持租约保护，用 `report.skippedPlayingCount` 明确提示「正在播放，稍后再释放」 |
| **云端未下载绑定视频** | 桌面端下载并同步后，iOS 上 `hasPlayableBoundVideo == true` 但 `isLocalOriginalCached == false` | 进入舞台显示封面 +「正在从云端拉取原视频…」，先获租约再调 `engine.originalURL(for:)`；拉取成功刷新内存 `AssetRecord` 转入本地播；拉取失败提供「重试」与「改用在线播放」兜底 |
| **UI 规范门禁** | `MobileUIParityRegressionTests` 强制扫描 `ios/CharkleMobile/**/*.swift` | 严禁非注释行出现中点 `·`；严禁紫罗兰/靛蓝及旧暖纸色；可读文本字号 `>= 12pt`；圆角对齐 `{0,1,2,3,4,6,8,10,12,14,16,18,20,24,28,32}` |

---

## 3. 测试与验证策略

### 3.1 源码契约回归测试（`Tests/CharkleTests/`）
在 `Tests/CharkleTests/MobileUIParityRegressionTests.swift` 新增独立测试或新建 `Tests/CharkleTests/MobileVideoPlaybackReliabilityTests.swift`，采用现有的 `readSource(...)` 模式断言以下不可回退契约：
1. **绑定视频优先与外链防误拦**：
   - `AssetDetailView.swift` 引用 `hasPlayableBoundVideo`、`hasLocalVideoOriginal`、`cachedOriginalURL`，且优先分支早于 `socialPostStage` / `webPageStage` 的流式播放器。
   - `RootShellView.swift` 的外链直跳排除 `hasPlayableBoundVideo`。
2. **原位绑定、释放与设置页缓存明细**：
   - `MobileAppStore.swift` 在社媒与网页视频下载路径调用 `engine.attachVideoFileToBookmark(`（不再对零下载视频书签走 `engine.ingest([.fileURL(videoFile)]`），并实现 `releaseBookmarkLocalVideos`、`releaseAllDownloadedVideoCache`、`listDownloadedVideoCache` 且处理 `skippedPlayingCount`。
   - `MobileSettingsView.swift` 展示 `downloadedVideoCount` / `reclaimableVideoCount` 并提供「释放可回收视频」与单条释放入口。
3. **播放租约**：
   - `AssetDetailView.swift` 实现 `swapPlaybackLease`，调用 `beginPlaybackLease` 与 `endPlaybackLease`，并在 `.onDisappear` 兜底释放；页内释放当前视频前先释放活跃租约。
4. **失败恢复与重试**：
   - `AssetDetailView.swift` 中本地播放器**不再**传入 `onPlaybackFailed: {}`，包含 `350` / `850` 退避重试、`AVPlayerItem.failedToPlayToEndTimeNotification`、致命 `AVError.Code` 分类、`ObjectIdentifier` 校验与「重试」覆层；流式播放器在 `allDirectStreamsFailed` 耗尽后支持重新调用 `resolvePlan()` 重试。
5. **默认暂停与 8 类格式影院模式**：
   - `MobileAppStore.swift` 持久化 `QuickLookPreviewPreferences`（默认 `autoPlayVideo == false`）；`AssetDetailView.swift` 不再无条件 `if self.isActive { player.play() }`，向 `VideoPlatformResolver.embedHTML(for: embed, autoPlay:` 透传偏好并按 `autoPlay ? [] : .all` 配置 `WKWebView`；`MobileSettingsView.swift` 遍历 `QuickLookFormatKey.allCases` 并提供「打开视频时自动播放」开关。
6. **自动继承现有卫生门禁**：`MobileUIParityRegressionTests.mobileTypographyPaletteAndCopyHygiene()` 自动校验零 `·`、零禁色、`>= 12pt` 字阶与同心圆角。

### 3.2 `CharkleCore` 单元测试
- 复用并补充 `Tests/CharkleTests/VideoStudioClipsAuthCacheTests.swift` 与 `Tests/CharkleTests/MacOSReverseParityCoreTests.swift`：
  - 若将 `isRetryable(_ error: NSError?)` 抽入 `CharkleCore`，补充 6 个致命 `AVError.Code` 返回 `false`、网络/通用错误返回 `true` 的单测。
  - 验证云端仅存远端的绑定视频书签（`mediaKind == .webBookmark`, `hasAttachedVideoFile == true`, `isLocalOriginalCached == false`, `driveFileID != nil`）满足 `hasPlayableBoundVideo == true && hasLocalVideoOriginal == false` 且 `QuickLookFormatKey.classify` 返回 `.videoBookmark`。
  - 验证 `QuickLookPreviewPreferences` JSON 编解码往返与 `resolvedMode(for:)` 对 8 类格式的覆盖优先级。
- 运行命令（使用独立 scratch 目录，避免污染仓库默认 `.build`）：
  ```bash
  swift test --scratch-path /tmp/charkle-core-tests --filter "MobileUIParityRegressionTests|MobileVideoPlaybackReliabilityTests|VideoStudioClipsAuthCacheTests|MacOSReverseParityCoreTests"
  ```

### 3.3 iOS 模拟器编译验证
```bash
xcodebuild -project ios/CharkleMobile.xcodeproj \
  -scheme CharkleMobile \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/charkle-ios-build \
  CODE_SIGNING_ALLOWED=NO build
```

### 3.4 真机 / 模拟器手工核查点
- 飞行模式下打开已绑定本地视频的 B 站/YouTube/抖音/网页书签，验证零网络离线播放与帧截图设封面。
- 后台播放音乐时滑动经过本地/流式视频书签，验证默认暂停在首帧且不打断背景音乐；点击播放后正常出声。
- 在详情页内点「释放本地缓存」验证立刻切回在线播放器且无「正在播放已跳过」误报；在 iPad 分屏或 PiP 播放时从设置页点「释放可回收视频」验证触发 `skippedPlayingCount` 保护提示。
- 断网 / 过期链接触发本地及流式播放器错误态，验证自动重试与手动「重试」恢复。
- 分别在 iPhone（Compact）与 iPad（Regular）验证 8 类格式规则（如 `videoBookmark = .cinema`、`image = .fillLeft`）翻页自动切换与触屏退出影院。

---

## 4. 有序实施清单（含规模评估）

| 顺序 | 实施项 | 涉及文件 | 规模 | 依赖 |
| :---: | :--- | :--- | :---: | :---: |
| **1** | **Store 基础设施层**：在 `MobileAppStore` 接入 `QuickLookPreviewPreferences`（UserDefaults JSON 持久化、`autoPlayVideo`、`resolvedQuickLookMode`）、`beginPlaybackLease` / `endPlaybackLease` 透传、`resolveOriginalURL`（带 `applyHydratedAsset`）、`downloadedVideoCacheItems`、`releaseBookmarkLocalVideos` / `releaseAllDownloadedVideoCache`（含 `skippedPlayingCount` Toast），以及共享 `VideoPlaybackRecovery` 致命错误判定（可选放 Core） | `ios/CharkleMobile/Stores/MobileAppStore.swift`、（可选）`Sources/CharkleCore/Media/VideoPlaybackRecovery.swift` | **M** | 无 |
| **2** | **下载原位绑定切换**：将 `extractMediaFromSocialPost` 与 `extractMediaFromWebPageAsset` 的视频书签下载改为 `engine.attachVideoFileToBookmark(..., storagePolicy:)`（默认 `.temporaryCache`，支持 `.pinOffline`），同步更新 `extractAllMediaFromSocialPost` / `extractAllMediaFromLinkAsset` / `extractMediaFromSelectedLinks`、导库 Toast 与画廊右键/多选批处理释放入口 | `ios/CharkleMobile/Stores/MobileAppStore.swift`、`ios/CharkleMobile/Views/MasonryGalleryView.swift`、`ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift` | **M** | #1 |
| **3** | **播放租约 + 书签绑定本地视频优先播放 + 外链防误拦**：在 `AssetDetailView` 顶层实现 `swapPlaybackLease` 与 `.onDisappear` 释放（含页内释放前交出租约协调）；扩展 `AssetStageContentView` 以 `hasPlayableBoundVideo` 优先播放本地/云端原件并保留在线流兜底；修复 `RootShellView.openAsset` 不拦截 `hasPlayableBoundVideo`；检查器补齐本地缓存状态/释放按钮与 `VideoSpecFormatter` 视频规格 | `ios/CharkleMobile/Views/AssetDetailView.swift`、`ios/CharkleMobile/Views/RootShellView.swift` | **L** | #1, #2 |
| **4** | **默认暂停播放 + `MobileAudioSessionCoordinator` + PiP 租约**：将 `autoPlayVideo`（默认 `false`）透传至本地播放器、直链播放器与 `MobileEmbedStreamWebView`（`mediaTypesRequiringUserActionForPlayback` + `embedHTML(for:autoPlay:)`）；改为按需延迟激活 `AVAudioSession`；接入 `AVPlayerViewControllerDelegate` 保护 PiP 租约与音频会话（并按需评估 `Info.plist` 后台音频声明） | `ios/CharkleMobile/Views/AssetDetailView.swift`、（按需）`ios/CharkleMobile/Info.plist` | **M** | #1, #3 |
| **5** | **本地与流式播放器失败恢复重试**：按 macOS `QuickLookAVPlayerRepresentable` 落地本地播放器自动重试（`350ms`/`850ms`）、致命 `AVError` 过滤、`ObjectIdentifier` 身份校验、`failedToPlayToEndTimeNotification`、断点续播与「重试」覆层；为 `MobileStreamingVideoPlayerView` 补齐直链重试、耗尽态错误覆层 + `resolvePlan()` 重新解析、以及 `MobileEmbedStreamWebView` 导航/进程终止恢复 | `ios/CharkleMobile/Views/AssetDetailView.swift` | **L** | #3, #4 |
| **6** | **触屏影院模式与 8 类格式预览规则 + 设置页管理**：在 `AssetDetailView` 落地 iPad（侧栏收起 + 全幅舞台 + `C`/`⌥⌘I`）与 iPhone（纯黑沉浸 + 安全退出浮钮）统一的 `quickLookModeOverride` / `quickLookOverrideBaseline` 状态机；在 `MobileSettingsView` 新增「快速预览」分区（全局模式、自动播放开关、8 类格式覆盖二级页）与「已下载视频缓存」统计/批量释放/逐条管理二级页 | `ios/CharkleMobile/Views/AssetDetailView.swift`、`ios/CharkleMobile/Views/MobileSettingsView.swift` | **L** | #1, #2, #3 |
| **7** | **自动化测试与构建验证**：编写 `MobileVideoPlaybackReliabilityTests`（或扩展 `MobileUIParityRegressionTests`）与 Core 补充单测；运行 `swift test`（独立 `--scratch-path`）与 `xcodebuild` iOS Simulator 编译确认 0 错误 0 警告 | `Tests/CharkleTests/MobileVideoPlaybackReliabilityTests.swift`（或 `MobileUIParityRegressionTests.swift`）、`Tests/CharkleTests/VideoStudioClipsAuthCacheTests.swift` | **S** | #1–#6 |
