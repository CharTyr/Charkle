# iOS / iPadOS 视频工作台调研与设计方案：片段标注工作室、平台登录认证与原生画质选择

> **任务目录**：`.trellis/tasks/12-01-ios-video-studio-clips-auth`  
> **目标平台**：iOS 18+ / iPadOS 18+（`ios/CharkleMobile/`，直接共享 `Sources/CharkleCore`）  
> **前置对齐**：`.trellis/tasks/11-28-macos-ios-web-video-studio-clips-auth-cache-parity/prd.md`、`.trellis/spec/cross-platform/index.md`、`.trellis/spec/frontend/index.md`  
> **姐妹任务边界**：`.trellis/tasks/12-01-ios-video-playback-reliability`（见 §1 明确分工，严禁重复实现）

---

## 1. 范围边界与姐妹任务依赖关系

本任务聚焦 **视频工作台三大交互与能力模块**，与姐妹任务 `.trellis/tasks/12-01-ios-video-playback-reliability` 的边界和协作接口如下：

| 归属 | 负责范围 | 严禁越界项 |
| --- | --- | --- |
| **本任务 (`12-01-ios-video-studio-clips-auth`)** | 1. 视频片段标注全生命周期（编辑、跳转定位、区间播放与 A-B 循环、拖拽入出点与时间轴预览、关键帧截取/展示/清理）<br>2. 视频平台官方登录页 `WKWebView` + Keychain 共享凭据库接入 + 设置页账号管理<br>3. iOS 原生可下载可播放画质探测、画质选择器 UI 与选定画质下载 | 不重复实现：书签原位绑定后的播放优先路由、播放租约与释放回执、可回收视频缓存清理 UI、本地/流式播放失败重试恢复、默认暂停偏好与触屏影院模式 / 8 类格式规则 |
| **姐妹任务 (`12-01-ios-video-playback-reliability`)** | 书签绑定本地视频播放与离线支持、下载原位绑定 (`attachVideoFileToBookmark`) 与可回收缓存/释放、播放租约与释放回执、播放失败恢复重试、默认暂停 (`autoPlayVideo = false`)、触屏影院模式与 8 类格式预览规则 | — |

### 关键协作接口（必须在实现前对齐）

1. **统一播放器控制桥接（`MobileVideoPlaybackBridge`）**：
   - 本任务需将 `AssetDetailView.swift:2089` 的私有 `MobileVideoFrameCaptureBridge` 升级为可观测的 `@Observable @MainActor final class MobileVideoPlaybackBridge`（对外提供 `currentTimeSeconds`、`durationSeconds`、`isPlaying`、`isSeekable`、`seek(to:autoPlay:)`、`togglePlayPause()`、`playBoundedRange(_:loop:)`、`setLoopRange(_:)`、`captureCurrentFrame()`）。
   - **依赖点**：姐妹任务在改造 `MobileLocalVideoStageView` / `MobileStreamingVideoPlayerView`（含书签本地视频优先播放、失败重建 `AVPlayer` 与默认暂停）时，必须通过同一 `registerPlayer(_:ownerID:videoOutput:)` 挂载到该桥接器，确保失败重试重建播放器后自动恢复挂起的 `pendingSeek` 且不会泄露旧 `timeObserverToken`。
2. **下载原位绑定与缓存释放交接**：
   - 本任务的画质选择器 `MobileVideoDownloadSheet` 负责探测可选画质并产出 `(option: VideoQualityOption?, storagePolicy: VideoBookmarkStoragePolicy)`，最终统一调用 `MobileAppStore.downloadAndBindBookmarkVideo(assetID:option:storagePolicy:)`（底层即 `engine.downloadAndBindBookmarkVideo` → `attachVideoFileToBookmark`）。
   - 姐妹任务负责在下载触发前/后处理播放租约、已绑定本地视频状态胶囊与「释放缓存」按钮；若姐妹任务尚未合入，`MobileAppStore` 可直接暴露薄封装转发 `engine.downloadAndBindBookmarkVideo`，后续无冲突复用。
3. **影院模式与沉浸显隐联动**：
   - 本任务在视频舞台下方挂载的片段工作台条（`MobileVideoClipStudioView`）需遵循 `AssetDetailView` 的 `isChromeVisible`（及姐妹任务引入的触屏影院控制栏折叠态），避免在全屏沉浸观影时遮挡画面。

---

## 2. 现状盘点（iOS 现有代码 vs macOS 参考实现）

### 2.1 iOS 现状清单（`file:line`）

| 模块 | 文件与行号 | 当前能力与缺口 |
| --- | --- | --- |
| 详情页容器与布局 | `ios/CharkleMobile/Views/AssetDetailView.swift:59-266`、`305-348` | iPad (`horizontalSizeClass == .regular`) 右侧停靠 320pt `DetailInspectorPanel` (`242-265`)；iPhone 通过 `.sheet` (`.medium/.large`) 弹出检查器 (`305-348`)。横向翻页由 `ScrollView(.horizontal)` + `isMediaStageZoomed \|\| isDocumentInteractionBlockingPaging` 控制 `scrollDisabled` (`1004-1049`)。 |
| 外接键盘快捷键 | `ios/CharkleMobile/Views/AssetDetailView.swift:1052-1111` | 支持 `Esc`/`Space`/`←`/`→`/`⌘I`/`⌘R`/`⌘1~5`，**尚无** `I` / `O` 打点快捷键及片段面板切换键。 |
| 本地与流式视频播放舞台 | `ios/CharkleMobile/Views/AssetDetailView.swift:1313-1345`、`1503-1546`、`1835-1882`、`2088-2626` | 本地 `.video` 走 `MobileLocalVideoStageView` (`2093-2152`)；社媒/网页视频走 `MobileStreamingVideoPlayerView` (`2154-2398`，Tier 1 `MobileDirectStreamPlayerController` `2400-2543` + Tier 2 `MobileEmbedStreamWebView` `2545-2626`)。`MobileVideoFrameCaptureBridge` (`2089-2091`) **仅**包含单个 `captureCurrentFrame` 闭包且局限在子视图 `@State` 内，上层 `AssetDetailView` 与 `DetailInspectorPanel` 无法读取播放进度或驱动 seek/循环。 |
| 片段标注 UI（仅列表+新建+删除） | `ios/CharkleMobile/Views/AssetDetailView.swift:3169-3178`、`3578-3580`、`3990-4187` | `supportsVideoClips` (`3169`) 已判断视频/视频书签；`videoClipAnnotationsSection` (`3990-4159`) 仅支持：文本手填起止时间、标题、备注、6 色 `MobileTheme.clipMarkerPalette`、新建与删除 (`4135-4148`)。`saveClipDraft()` (`4171-4178`) 硬编码 `id: nil` 且未传 `thumbnailData`；**缺失**编辑已有片段、点击定位/区间播放、A-B 循环、可视化时间轴、拖拽入出点、关键帧抓取与缩略图展示。 |
| 片段 Store 封装 | `ios/CharkleMobile/Stores/MobileAppStore.swift:2062-2118` | 已封装 `upsertVideoClipAnnotation(assetID:input:thumbnailData:)` 与 `deleteVideoClipAnnotation(assetID:clipID:)`（含 `replaceCachedAsset` 与静默云同步），**缺失** `clipThumbnailURL(assetID:clipID:)` 透传。 |
| 平台登录与 Keychain | `ios/CharkleMobile/Views/MobileSettingsView.swift:4-271`、`ios/CharkleMobile/Stores/MobileAppStore.swift` | **完全未接入**：设置页仅有云同步、外观、缓存、采集提示、关于；`MobileAppStore` 未持有 `videoAuthStatuses`，无官方登录 Sheet 与退出登录操作。可复用参考：`ios/CharkleMobile/Views/PinterestLoginSheetMobile.swift:12-455`（已有 iOS `WKWebView` + 子弹窗栈 + `dismantleUIView` 完整范式）。 |
| 视频下载路径 | `ios/CharkleMobile/Stores/MobileAppStore.swift:1488-1663` (`1534-1544`)、`1666-1753` (`1689-1696`)、`ios/CharkleMobile/Views/AssetDetailView.swift:1633-1661`、`1923-1948`、`3588-3609` | 社媒/网页视频按钮仍显示「保存视频为独立素材」，直接调用 `VideoPlatformResolver.downloadVideo` / `downloadGenericWebVideo`（无画质探测、无清晰度选择、无登录 Cookie 注入），再调用 `engine.ingest([.fileURL(...)])` 新建副本。 |
| Xcode 工程与权限 | `ios/CharkleMobile.xcodeproj/project.pbxproj`、`ios/CharkleMobile/CharkleMobile.entitlements:1-10`、`ios/CharkleMobile/Info.plist:1-84` | **重要**：`project.pbxproj` 采用显式 `PBXBuildFile` + `PBXFileReference` 注册（非 Xcode 16 自动文件夹同步），新增任何 `.swift` 文件都必须同步更新 `project.pbxproj`。Entitlements 仅含 App Group (`group.com.charkle.mobile`)，应用内 Keychain 无需额外 entitlement 即可直接使用。 |

### 2.2 macOS 参考实现清单（`file:line`）

| 模块 | 文件与行号 | 可直接对标/复用的核心设计 |
| --- | --- | --- |
| NLE 片段标注面板 | `Sources/CharkleApp/Views/Video/VideoClipAnnotationPanel.swift:12-707` | 两态流（浏览态 → 剪辑打点态）、可拖拽选区平移 (`231-254`)、左右入出点手柄拖拽实时 `seek(to:, autoPlay: false)` (`256-306`)、`I`/`O` 快捷设点 (`573-592`)、双向 `MM:SS` 文本同步 (`326-345`、`565-571`)、编辑态「移除关键帧」开关 (`392-408`)、卡片点击区间播放与 A-B 循环切换 (`449-549`、`616-631`)、本地关键帧缩略图加载 (`688-697`)。 |
| 播放器控制桥接 | `Sources/CharkleApp/Views/QuickLookRichViewers.swift:830-986` | `StreamingFrameCaptureBridge`：0.2s 周期 `addPeriodicTimeObserver`（`0.04s` 抖动阈值减少无效刷新）、`pendingSeek` 挂起队列 (`905-908`、`934-937`)、`activeLoopRange` 到点回跳 (`890-894`)、`activeBoundedEndSeconds` 区间到点自动暂停 (`895-901`)、`unregister(ownerID:)` 防止旧视图卸载清掉新播放器。 |
| Quick Look 与 Inspector 联动 | `Sources/CharkleApp/Views/QuickLookOverlayView.swift:53, 66, 710-724, 800-818`、`Sources/CharkleApp/Views/InspectorView.swift:2056-2131` | 舞台底部悬浮 `VideoClipAnnotationPanel`；检查器「视频片段」列表点击直接发 `seek` 请求定位播放；点击下载弹 `VideoDownloadModal`。 |
| 平台登录 Sheet | `Sources/CharkleApp/Views/Video/VideoPlatformLoginSheet.swift:10-292` | `WKWebsiteDataStore.nonPersistent()` 隔离会话 (`264`)、`WKHTTPCookieStore.getAllCookies` 读取含 `HttpOnly` 的 Cookie (`179-188`)、`VideoAuthCookieCodec.filterCookies` 域名白名单过滤 (`160`)、`teardown()` 停播+清空代理+载入空 HTML 实现空载 0% CPU (`190-199`、`284-291`)。 |
| 设置页账号管理 | `Sources/CharkleApp/Views/Settings/LibrarySettingsPane.swift:325-411`、`Sources/CharkleApp/Stores/SyncAndAIStore.swift:37, 898-945` | 遍历 `VideoAuthPlatform.allCases` 展示登录态/昵称/大会员徽标 + 「登录…/重新登录…」「退出」按钮（注意：`358-394` 的工具链安装区为 macOS 专属，iOS 严禁展示）。 |
| 画质选择弹窗 | `Sources/CharkleApp/Views/Video/VideoDownloadModal.swift:9-510` | 单调递增 `probeGeneration` 防慢请求覆盖 (`25`、`459-485`)、账号状态条内联跳转登录并在保存后自动重探测 (`261-268`)、画质行禁用态与原因说明 (`73-86`)、临时缓存 vs 离线保留切换 (`196-212`)。 |

---

## 3. 共享 Core API 签名与跨平台契约

以下 `Sources/CharkleCore` API 已全平台编译就绪，iOS 可直接调用：

### 3.1 数据模型与线协议（`Sources/CharkleCore/Contracts/CoreModels.swift:792-1023`）

```swift
public struct VideoClipAnnotation: Codable, Hashable, Identifiable, Sendable {
    public var id: String                 // 大写 RFC-4122 UUID
    public var startSeconds: Double       // 0 <= start <= end <= 7*86400
    public var endSeconds: Double
    public var title: String?             // 剪枝非空，否则省略
    public var note: String               // 与 title 不可同时为空
    public var colorHex: String?          // 归一化大写 #RRGGBB
    public var hasThumbnail: Bool         // 仅表示本机是否有关键帧缩略图
    public var createdAt: Date            // Cocoa Reference Epoch 浮点秒
    public var updatedAt: Date

    public static func sortedCanonical(_ clips: [VideoClipAnnotation]) -> [VideoClipAnnotation]
    public static func parseTimestamp(_ raw: String) -> Double?
    public static func validated(
        from input: VideoClipAnnotationInput,
        existing: VideoClipAnnotation? = nil,
        hasThumbnail: Bool,
        now: Date = Date()
    ) throws -> (clip: VideoClipAnnotation, uuid: UUID)
}

public struct VideoClipAnnotationInput: Codable, Hashable, Sendable {
    public var id: String?                // nil=新建，非 nil=编辑已有片段
    public var startSeconds: Double
    public var endSeconds: Double
    public var title: String?
    public var note: String
    public var colorHex: String?
    public var removeThumbnail: Bool      // true 时删除本地关键帧并置 hasThumbnail = false
}
```

- **HLC 增量同步契约**（`Sources/CharkleCore/Sync/SyncOperations.swift:33-39, 325-348` & `.trellis/spec/cross-platform/index.md` §1.5）：
  - `AssetChanges.videoClipAnnotations` 携带 `CollectionChanges<VideoClipAnnotation>`（`updated` + `removed` 墓碑），按每条片段独立 HLC 时钟 `videoClipAnnotations:<CLIP_ID>` 合并，同时保留 `fields["richMetadata"]` 兼容旧端；编辑时必须传入原 `clip.id`（大写 UUID）以复用同键时钟并保留 `createdAt`。
  - **关键帧缩略图本地隔离**（`Sources/CharkleCore/Media/MediaPipeline.swift:305-344`）：存放在 `<MediaRoot>/ClipThumbnails/<ASSET_UUID>/<CLIP_UUID>.jpg`，写入时自动等比缩放到最长边 `<= 480px` JPEG，**永不** Base64 内联到 `AssetRecord` 或 `/.charkle/ops/*.jsonl`；跨端同步来的片段若本机无该文件，`clipThumbnailURL` 返回 `nil`（UI 静默回退无缩略图卡片，不报错）。

### 3.2 引擎协议签名（`Sources/CharkleCore/Contracts/CoreServiceProtocols.swift:68-102`、`LiveCharkleEngine.swift:3408-3478, 3680-3773`）

```swift
// 片段标注
func upsertVideoClipAnnotation(assetID: UUID, input: VideoClipAnnotationInput, thumbnailData: Data?) async throws -> AssetRecord
func deleteVideoClipAnnotation(assetID: UUID, clipID: UUID) async throws -> AssetRecord
func clipThumbnailURL(assetID: UUID, clipID: UUID) async -> URL?

// 平台登录与 Keychain 凭据库
func videoAuthStatuses() async -> [VideoPlatformAccountStatus]
func saveVideoPlatformSession(platform: VideoAuthPlatform, cookies: [VideoCookieEntry]) async throws -> VideoPlatformAccountStatus
func signOutVideoPlatform(_ platform: VideoAuthPlatform) async throws -> VideoPlatformAccountStatus

// 画质探测与选项下载（原位绑定）
func probeBookmarkVideoDownloadOptions(assetID: UUID) async throws -> VideoDownloadProbeResult
func downloadAndBindBookmarkVideo(assetID: UUID, option: VideoQualityOption?, storagePolicy: VideoBookmarkStoragePolicy) async throws -> AssetRecord
```

### 3.3 平台认证与网络安全组件（`Sources/CharkleCore/Media/VideoAuthVaultStore.swift`）

- `KeychainStore`（`Sources/CharkleCore/Intelligence/KeychainStore.swift:4-81`）：使用 `kSecClassGenericPassword`、`service = "com.charkle.app.secrets"`、`kSecAttrAccessibleAfterFirstUnlock`；仅 `SecCopyErrorMessageString` 处有 `#if os(macOS)` (`73-77`)，iOS 原生可用。
- `VideoAuthVaultStore`（`543-711`）：统一槽位 `video.auth.session.{bilibili,youtube,douyin}.v1`；保存 B 站会话时自动调用三态 `verifyBilibiliSession`（区分明确未登录 `-101` 与离线/网络抖动，离线不会抹除有效 Cookie）。
- `VideoAuthCookieCodec`（`413-540`）：`sanitizeToken` 剥离全部控制字符（`0x00...0x1F`、`0x7F`、`.control`）；`filterCookies(_:for:)` 严格按 `platform.cookieDomains` 过滤；`hasAuthenticatedCookies` 校验关键会话凭证（B 站 `SESSDATA`、YouTube `__Secure-3PSID`/`SAPISID`/`SID` 等、抖音 `sessionid`/`sid_guard`/`uid_tt` 等）。
- `VideoNetworkSafety` & `SafeVideoRedirectDelegate`（`8-175`）：全平台 SSRF IP/DNS 拦截、禁止 HTTPS→HTTP 降级、跨 Host 重定向自动剥离 `Cookie`/`Authorization`。

### 3.4 `#if os(macOS)` 专属边界清单（iOS 不可用）

| 文件 | `#if os(macOS)` 区域 | iOS 行为与对策 |
| --- | --- | --- |
| `Sources/CharkleCore/Media/VideoToolchainManager.swift` | `250-275` (`findBinary`), `297-318` (`probeToolchain`), `332-360` (`runVersionProbe`), `370-611` (`installToolchain` + 进程工具) | iOS 上 `probeToolchain()` 恒返回全 `false`；iOS 设置页与下载弹窗**绝不**展示 yt-dlp/FFmpeg 安装入口。 |
| `Sources/CharkleCore/Media/VideoDownloadProber.swift` | `772-787` (YouTube `yt-dlp -J`), `868-877` (macOS 工具链报错), `880-935` (B站 DASH FFmpeg 混流 + `yt-dlp` 下载), `984-1111` (`runFFmpegMux` / `runProcess`) | iOS 无法派生子进程执行外部二进制；需在 Core 中补齐 iOS 渐进式流探测、能力过滤与明确错误拦截（见 §4.3 关键发现）。 |
| `Sources/CharkleCore/Media/VideoPlatformResolver.swift` | `1200`, `1589`, `1645`, `1694`, `1764`, `1892`, `1961` (`yt-dlp` 回退路径) | iOS 走原生 HTTP Range/Progressive MP4 与官方 Embed；`downloadStreamFile` 跨平台可用。 |
| `Sources/CharkleCore/Media/VideoAuthVaultStore.swift` | `EphemeralCookieFile` (`338-410`) 虽全平台编译，但仅用于外部进程 `--cookies` | iOS **全程不落盘任何 Cookie 文件**，仅通过 `authStore.cookieHeader(for:host:)` 在内存中构造受保护请求头。 |

---

## 4. 三大能力详细技术方案与 iPhone / iPad UI 设计

> **iOS 设计系统红线**（由 `Tests/CharkleTests/MobileUIParityRegressionTests.swift:35-95` 强制校验）：
> - `ios/CharkleMobile/**/*.swift` 中**零 `·` 中圆点分隔符**（改用空格、`/` 或 `–`）；
> - **零紫色/靛蓝色系**（禁用 `Color.purple`/`Color.indigo` 及违禁色值，片段色板复用 `MobileTheme.clipMarkerPalette`）；
> - 所有可读文字字号 **`>= 12pt`**（纯图标 `Image(systemName:)` 除外）；
> - 所有圆角对齐同心网格 `[0, 1, 2, 3, 4, 6, 8, 10, 12, 14, 16, 18, 20, 24, 28, 32]`。

### 4.1 视频片段标注工作室（编辑、定位、区间/循环播放、拖拽入出点与关键帧）

#### A. 播放器桥接升级（`MobileVideoPlaybackBridge`）
- 将 `MobileVideoFrameCaptureBridge` 提升至 `AssetDetailView` 级别（按当前活跃 `assetID` 管理），透传给：
  - `MobileLocalVideoStageView`（本地 `.video` 与姐妹任务负责的已绑定书签本地视频）
  - `MobileStreamingVideoPlayerView` → `MobileDirectStreamPlayerController`（原生 `AVPlayer` 流式）与 `MobileEmbedStreamWebView`（网页嵌入降级）
  - `DetailInspectorPanel`（检查器点击片段跳转/循环）
  - `MobileVideoClipStudioView`（舞台内 NLE 打点时间轴）
- 内部行为对齐 macOS `StreamingFrameCaptureBridge`（`QuickLookRichViewers.swift:830-986`）：
  - `registerPlayer(_:ownerID:videoOutput:)` 挂载 `0.2s` 周期 `addPeriodicTimeObserver`（`0.04s` 阈值节流防过度重绘），维护 `currentTimeSeconds`、`durationSeconds`、`isPlaying`、`isSeekable`。
  - `playBoundedRange(start...end, loop:)`: 非循环时设 `activeBoundedEndSeconds = end`（到 `end - 0.05s` 自动 `pause()`）；循环时设 `activeLoopRange = start...end`（到 `upperBound - 0.05s` 精确 `seek(to: lowerBound, toleranceBefore: .zero, toleranceAfter: .zero)`）。
  - `pendingSeek` 队列：当用户从检查器点击片段而播放器尚未就绪时暂存，播放器 `registerPlayer` 完成后立即消费。
  - `registerEmbedSnapshot(ownerID:handler:)`：Tier 2 `WKWebView` 嵌入态置 `isSeekable = false`，仍支持 `takeSnapshot` 截取关键帧。

#### B. 交互与 iPhone / iPad 适配设计
- **触控 NLE 时间轴（`MobileClipTimelineScrubber`）**：
  - 独立轨道条置于播放器视图**下方**（不叠在 `AVPlayerViewController` 底部系统进度条上，避免手势打架），轨道高 `32pt`，左右入出点手柄热区扩至 `44×44pt`（视觉手柄 `12×28pt` 胶囊 + 中心竖线）满足 iOS HIG 触控尺寸。
  - **翻页手势互斥**：拖拽入点、出点、选区平移或进度条时，立即回调 `onBlockPagingChanged(true)`（复用 `AssetDetailView.swift:1019` 的 `isDocumentInteractionBlockingPaging` 机制），松手归位 `false`，防止横向拖拽误触发 `AssetDetailView` 翻页！
  - 拖拽入/出点时调用 `bridge.seek(to: targetSec, autoPlay: false)` 实时预览对应视频帧（建议 `80ms` 节流或使用 `seek(to:toleranceBefore:CMTime(seconds: 0.1,...))` 拖拽中、松手时 `.zero` 精确对齐，兼顾流式视频顺滑度与低带宽），并附带 `MobileHaptics.selection()` 触感反馈。
  - 提供独立触控按钮：**「设起点」**（将当前时间设为入点）、**「设终点」**（将当前时间设为出点）、**「±0.5s 微调」**（解决小屏手指遮挡问题）。
- **iPad (`horizontalSizeClass == .regular`) 布局**：
  - 视频舞台下方默认可展开固定宽度（`maxWidth: 760`）的紧凑 `MobileVideoClipStudioView`（含播放/暂停、时间码、NLE 时间轴、设起点/设终点、「标记片段」胶囊与横向滚动片段卡片条），通过底栏「片段 N」胶囊显隐（有片段时默认展开，点击可收起）。
  - 外接键盘快捷键（`AssetDetailView.swift:1052`）：在 `!isInspectorTextFocused && !isClipComposerFocused` 条件下增加 `I`（设起点）、`O`（设终点）、`L`（切换当前选中片段循环）。
  - 右侧 320pt `DetailInspectorPanel` 中的 `videoClipAnnotationsSection` 升级为双向联动列表：显示关键帧缩略图（`56×36pt`）、点击整行跳转区间播放、行尾操作按钮（循环 / 编辑 / 删除），编辑时可直接在内联编辑器或联动展开舞台 NLE 编辑器。
- **iPhone (`horizontalSizeClass == .compact`) 布局**：
  - 为避免小屏挤压视频画幅，底栏增加「片段（N）」入口胶囊；未展开时舞台保持纯净，点击「片段」在视频正下方滑出紧凑 NLE 时间轴 + 横向片段卡片条（单行极简布局：播放钮 + 时间码 + 设起点/终点 + 新建）。
  - 点击「新建」或已有卡片的「编辑」时，弹出轻量半屏 `.sheet`（`.presentationDetents([.medium, .large])` 搭配 `.presentationBackgroundInteraction(.enabled(upThrough: .medium))`），让用户**上半屏继续看到实时帧预览与时间轴微调，下半屏编辑起止时间、标题、备注、色标与关键帧操作**（保留/重新截取当前帧/移除关键帧）。
  - 在 `DetailInspectorPanel`（iPhone 信息抽屉）点击某条片段时：自动收起信息抽屉 (`isCompactInspectorPresented = false`) 并调用 `playbackBridge.playBoundedRange(start...end, loop: false)` 立即回舞台播放该片段。
- **关键帧缩略图管理**：
  - 在 `MobileAppStore` 新增 `func clipThumbnailURL(assetID: UUID, clipID: UUID) async -> URL?`。
  - 创建片段或编辑态点击「截取当前帧」时调用 `bridge.captureCurrentFrame()` 获取 JPEG `Data` 传入 `upsertVideoClipAnnotation(..., thumbnailData:)`；编辑态若 `clip.hasThumbnail == true`，提供「保留关键帧 / 更新为当前帧 / 移除关键帧（`removeThumbnail: true`）」三态控制。
  - 加载缩略图在后台 `Task.detached` 解码 `UIImage(contentsOfFile:)` 并以 `[String: UIImage]` 缓存在当前资产作用域（切换 `asset.id` 时释放，防内存膨胀）。

---

### 4.2 平台登录 + Keychain 共享凭据库（Bilibili / YouTube / 抖音）

#### A. iOS 官方登录流（`MobileVideoPlatformLoginSheet`）
- **组件实现**：新建 `ios/CharkleMobile/Views/MobileVideoPlatformLoginSheet.swift`（需注册到 `project.pbxproj`），采用 `UIViewRepresentable` 封装 `WKWebView`，结构融合 macOS `VideoPlatformLoginSheet` 与 iOS `PinterestLoginSheetMobile` 最佳实践：
  1. **非持久化隔离存储**：强制 `config.websiteDataStore = .nonPersistent()`，避免退出登录后 WebKit 磁盘残留明文 Cookie 数据库，所有凭据仅由 `KeychainStore` 加密存储。
  2. **真子弹窗栈支持**：完整实现 `createWebViewWith configuration:`（必须原样传入 WebKit 给的 `configuration` 保留 `window.opener` 与 `postMessage`）与 `webViewDidClose(_:)`，覆盖 Google/YouTube OAuth 弹窗、2FA、通行密钥及抖音验证弹层；顶部在有子弹窗时展示「正在第三方验证窗口（host）+ 返回登录页」提示条。
  3. **自适应 User-Agent 与页面模式**：
     - Bilibili / 抖音在 iPhone 上默认使用 iOS Mobile Safari UA（自动进入适合手机触控与短信/密码登录的官方页面），并在右上角菜单提供「切换桌面版页面」（方便 iPad 或扫码登录）；
     - YouTube（`accounts.google.com`）确保 UA 含标准 `Safari/604.1` 标识（防止 Google 触发 `403 disallowed_useragent` 拦截），绝不绕过任何 CAPTCHA 或风控验证。
  4. **捕获、校验与保存**：
     - 用户在官方页面完成登录后，点击顶栏主操作按钮 **「完成并保存」**（同时支持 `WKHTTPCookieStoreObserver` 检测到认证 Cookie 出现时弹出温和非阻塞引导条「已检测到登录态，点击右上角保存凭据」，不强行关闭以防仍在二次验证中）。
     - 从当前非持久化 `webView.configuration.websiteDataStore.httpCookieStore.allCookies()` 读取全部 Cookie（含 `HttpOnly`），映射为 `[VideoCookieEntry]` 后调用 `VideoAuthCookieCodec.filterCookies(mapped, for: platform)` 仅保留白名单域名，再经 `store.saveVideoPlatformSession(platform:cookies:)` 写入 Keychain（B 站会同步调用三态 `verifyBilibiliSession` 校验并补齐昵称、头像与大会员状态）。
  5. **确定性零能耗销毁**：
     - 在取消、保存成功与 `dismantleUIView` 中统一执行：移除 `WKHTTPCookieStoreObserver`、关闭全部子弹窗、`pauseAllMediaPlayback`、`closeAllMediaPresentations`、`stopLoading()`、置空 `navigationDelegate`/`uiDelegate`、`loadHTMLString("", baseURL: nil)` 并从父视图移除，确保关闭后空载 CPU 严格 `0%`。

#### B. 设置页账号管理与入口联动
- **Store 扩展（`MobileAppStore.swift`）**：
  - 新增 `@Observable` 状态：`var videoAuthStatuses: [VideoPlatformAccountStatus]`、`var isUpdatingVideoAuth: Bool = false`。
  - 新增方法：`refreshVideoAuthStatuses()`、`saveVideoPlatformSession(platform:cookies:) async -> VideoPlatformAccountStatus?`、`signOutVideoPlatform(_:) async -> VideoPlatformAccountStatus?`。
  - 在 `bootstrap()` / `loadSyncAndStorageState()` 中并行刷新 `videoAuthStatuses`。
- **设置页（`MobileSettingsView.swift`）**：
  - 在「存储与离线缓存」之后新增 **「视频平台账号」** 分区（可独立二级页 `MobileSettingsRoute.videoAccounts` 或直接内联 Section，3 行体量小建议直接内联 Section，iPhone/iPad 一目了然）：
    - 展示 `Bilibili`、`YouTube`、`抖音` 三行：登录状态圆点、昵称/大会员徽标、Cookie 更新时间；
    - 未登录显示「登录」按钮（弹出 `MobileVideoPlatformLoginSheet`）；已登录显示「重新登录」与「退出」（带确认对话或立即清除 Keychain 条目 + Toast 提示）。
    - Footer 说明：「凭据仅加密保存在本机钥匙串，不随云盘同步；登录 Bilibili 可解锁更高清原位下载，不会绕过任何平台验证。」
  - **绝不展示** macOS 专属的 `yt-dlp` / `FFmpeg` 工具链区。
- **下载弹窗内联入口**：`MobileVideoDownloadSheet` 顶部同样展示当前视频对应平台的登录状态条，允许一键唤起 `MobileVideoPlatformLoginSheet`，保存成功后自动重新探测画质。

---

### 4.3 iOS 下载画质选择（平台原生可下载+可播放能力矩阵与探测改造）

#### A. iOS 原生能力实测与代码审计结论

对 `VideoDownloadProber.swift`、`VideoPlatformResolver.swift` 与 `AVPlayer` 能力逐平台核查后，得出以下**关键事实与现存代码缺口**：

| 平台 | 当前 `VideoDownloadProber` 探测输出 | iOS 原生可下载 + `AVPlayer` 可播放事实 | 现存代码缺口（必须修复） |
| --- | --- | --- | --- |
| **Bilibili** | `probeBilibili` (`VideoDownloadProber.swift:702`) 固定请求 `fnval=4048`（DASH），所有 `qn` 均被标为 `requiresFFmpeg = true`、`isAudioVideoMuxed = false` 且 `directAudioURL != nil`。 | **原生支持渐进式单文件 MP4 (`durl`, `fnval=1`)**：<br>• **游客**：通常可下载 `qn=64` (720P) / `qn=32` (480P) H.264+AAC MP4。<br>• **已登录 (`SESSDATA`)**：可解锁 `qn=80` (1080P) 渐进式 MP4（部分视频支持，不可用时回落 `qn=64`）。<br>• **1080P+ / 1080P60 / 4K / 8K (`qn>=112`)**：B 站仅提供 DASH 分离 `.m4s` 流，iOS 无 FFmpeg 无法无损合并（也不支持旧机型 AV1）。 | 1. `probeBilibili` 未区分平台，导致 iOS 拿到全是 `requiresFFmpeg=true` 的选项。<br>2. `VideoPlatformResolver.fetchBilibiliProgressiveStreamURLs` (`1779-1833`) **未注入** Keychain `Cookie`，登录 B 站后仍只能拿游客画质！<br>3. `VideoDownloadProber.downloadVideo` (`880-946`) 在非 macOS 上遇到 `directAudioURL != nil` 会直接跳过选项、静默回退到无 Cookie 默认流。 |
| **YouTube** | `probeYouTube` (`760-843`) 跳过 macOS `yt-dlp -J`，走原生 InnerTube (`buildYouTubeInnerTubeQualityOptions`, `460-556`)；若失败则合成硬编码 `yt-1080p`/`yt-720p`（均标 `requiresYtDlp = true`）。 | **仅支持 InnerTube `streamingData.formats` 中的渐进式 MP4**（通常为 `720p` itag 22 或 `360p` itag 18，H.264+AAC，`directVideoURL != nil`、`isAudioVideoMuxed = true`）。<br>• **`adaptiveFormats` (1080p/2K/4K)**：音视频分离且常需签名解密，iOS 无法下载合并。<br>• **HLS (`hlsManifestUrl`, `.m3u8`)**：**仅适合在线流式播放**，不可作为跨端离线原件下载（`URLSession` 仅下文本清单；`AVAssetDownloadURLSession` 产出沙盒锁定的 `.movpkg` 目录包，破坏 `originals/<UUID>.mp4` 跨端同步契约）。 | 1. 需过滤掉所有 `requiresYtDlp \|\| requiresFFmpeg \|\| !isAudioVideoMuxed` 选项，且在 iOS 上**禁止**注入合成的 `requiresYtDlp=true` 假选项。<br>2. `VideoDownloadProber.downloadBinary` (`968`) 使用桌面 Safari UA，而 InnerTube `formats` 直链可能校验签发时的客户端 UA（如 `ios`/`android` profile UA），需在 `VideoQualityOption` 或下载阶段保留匹配 UA / 回落 `VideoPlatformResolver.downloadYouTubeVideo`。 |
| **抖音 (Douyin)** | `probeDownloadOptions` (`614-636`) 返回单个 `"douyin-best"` (`原画质（最佳）`)，不探测实际直链有效性。 | **支持直链渐进式 MP4**（`!isHLS`、`!playwm`、`Referer: https://www.douyin.com/`，`application/octet-stream` 经 `ftyp` 嗅探保存为 `.mp4`）。多码率流（若有 `bit_rate`）可按分辨率/码率展示；若直链 `x-expires` 已过期且刷新失败，iOS 无法走 `yt-dlp` 兜底。 | 1. iOS 探测时应检查 `post.effectiveAttachments` / `post.videoURL` 是否存在未过期直链（必要时调用 `DouyinPostResolver.resolve` 刷新），不可用时给出明确禁用提示而非点下载后报错。<br>2. 若用户已登录抖音，可在刷新请求中附带白名单 Cookie（仍严格遵守不伪造 `a_bogus`/`X-Bogus` 原则）。 |
| **通用网页视频** | `probeDownloadOptions` (`637-659`) 无条件返回 `"generic-best"`。 | **仅支持直接 MP4 / MOV / M4V** 附件 URL。**WebM (VP8/VP9/Opus)**、**MKV/AVI** 无法在 iOS `AVPlayer` 原生播放；**HLS `.m3u8`** 与 iframe 嵌入页无法直接单文件下载。 | 探测时检查 `webPage.attachments` 是否含非 HLS 且容器为 `mp4`/`mov`/`m4v` 的直链；若无，返回空可选列表并提示「该网页视频仅支持在线播放或 Mac 端保存」。 |

#### B. Core 探测与下载层改造方案（`Sources/CharkleCore/Media/`）

1. **新增纯函数能力判定（`VideoQualityOption` 扩展，100% 可单元测试）**：
   ```swift
   public extension VideoQualityOption {
       /// iOS / iPadOS 原生可下载且 AVPlayer 可直接播放（单文件渐进式 MP4/MOV/M4V，非 HLS，无外部工具链依赖）
       var isNativelyDownloadableAndPlayableOnIOS: Bool { ... }
   }
   ```
   规则：`!requiresYtDlp && !requiresFFmpeg && isAudioVideoMuxed`、容器属于 `["mp4", "mov", "m4v"]`、编解码器（若已知）非 `VP8`/`VP9`、且 `directVideoURL`（若存在）不含 `.m3u8`。
2. **Bilibili 渐进式 `durl` 多档位探测与带 Cookie 下载**：
   - 在 `VideoDownloadProber.probeBilibili` 中增加渐进式探测路径（`#if !os(macOS)` 启用，或在无 FFmpeg 环境下同步提供）：
     - 使用 `wbi/playurl`（附带 `authStore.cookieHeader(for: .bilibili, host: "api.bilibili.com")` 与 WBI 签名）以 `fnval=1&platform=html5&high_quality=1`（已登录时尝试 Web `fnval=1` + `qn=80/64/32`）探测实际可下发的渐进式 `durl` 档位。
     - 为已验证可获取 `durl` 的档位生成 `VideoQualityOption(requiresFFmpeg: false, isAudioVideoMuxed: true, directVideoURL: ...)`；若用户未登录，仍可附带一条锁定提示项（如 `1080P 高清`, `requiresLogin: true, requiresFFmpeg: false`）引导登录解锁。
   - 在 `VideoDownloadProber.downloadVideo` 中：
     - **显式拒绝不兼容选项**（`#if !os(macOS)`）：若调用方传入 `requiresYtDlp || requiresFFmpeg || !isAudioVideoMuxed`，直接抛出明确错误，严禁静默降级到低画质。
     - 对 Bilibili 选定 `bilibiliQN` 的渐进式选项，若探测阶段未缓存 `directVideoURL` 或链接临期，按选定 `qn` 携带 `Cookie` 重新请求 `wbi/playurl(fnval=1, qn=selectedQN)` 后下载 `durl` MP4。
3. **YouTube / Douyin / 通用网页 iOS 探测收敛**：
   - YouTube：若 InnerTube 仅返回自适应流或为空，在 `#if !os(macOS)` 下不生成伪 `requiresYtDlp=true` 选项，并在 `probeResult.note` 中清晰说明「该 YouTube 视频暂未提供可直接下载的渐进式 MP4，可在 Mac 端下载高画质后同步到 iOS 离线观看」。
   - Douyin / 通用网页：仅返回已校验为非 HLS 且 iOS `AVPlayer` 可播容器的选项，保留 `estimatedBytes`（如已知）。

#### C. iPhone / iPad 画质选择 UI（`MobileVideoDownloadSheet`）
- 新建 `ios/CharkleMobile/Views/MobileVideoDownloadSheet.swift`（注册进 `project.pbxproj`）：
  - **容器形态**：iPhone 使用 `NavigationStack` Sheet（`.presentationDetents([.medium, .large])`）；iPad 使用标准表单 Sheet（`idealWidth: 520`）。
  - **分区结构**：
    1. 顶部资产标题 + 刷新探测按钮（携带单调 `probeGeneration` 防旧响应覆盖）。
    2. **平台账号条**（当识别为 B 站 / YouTube / 抖音时）：展示当前登录状态、昵称/大会员徽标与「登录解锁 / 重新登录」按钮；内联弹出 `MobileVideoPlatformLoginSheet`，保存后自动重探测。
    3. **可用画质列表**：仅展示过滤后的 iOS 原生可下载可播放画质（以及需登录解锁的 B 站渐进式高画质锁定行）；每行显示分辨率标签、编解码器/直链说明、预估体积；默认选中最高可下载画质。若探测到更高画质仅支持 Mac 端 DASH/yt-dlp，在列表底部以静默脚注明示，不出现无效禁用按钮堆砌。
    4. **本地保留方式分段器**：`临时缓存（自动回收）` / `离线保留（不自动清理）`，映射 `VideoBookmarkStoragePolicy.temporaryCache` / `.pinOffline`。
    5. **主按钮**：「下载并绑定到本地」（下载中展示进度指示并禁用重复提交；成功后更新缓存资产、触发同步、关闭弹窗并提示 Toast）。

---

## 5. 安全约束与隐私红线

1. **零明文 Cookie 落盘**：
   - `MobileVideoPlatformLoginSheet` 强制使用 `WKWebsiteDataStore.nonPersistent()`，禁止向 `WKWebsiteDataStore.default()` 写入视频平台登录态；
   - 凭据仅经 `VideoAuthVaultStore` → `KeychainStore`（`kSecAttrAccessibleAfterFirstUnlock`）持久化；退出登录立即调用 `SecItemDelete`。
   - iOS 端**永不**调用 `makeEphemeralCookieFile` 生成磁盘 Netscape Cookie 文件；启动时仍可防御性调用 `EphemeralCookieFile.sweepStaleFiles(in:)` 保持与 Core 契约一致。
2. **Header 注入与重定向防泄漏**：
   - 所有 Cookie 经 `VideoAuthCookieCodec.sanitizeToken` 剔除 `\r/\n/\t/\0` 及全部控制字符，并经 `filterCookies` 严格限定在 `platform.cookieDomains` 白名单内。
   - 所有探测、验证与下载请求统一使用 `SafeVideoRedirectDelegate.shared`（禁止私网/回环/元数据 SSRF、禁止 HTTPS 降级、跨 Host 重定向强制剥离 `Cookie` 与 `Authorization`，防止 `SESSDATA` 泄露至第三方 PCDN）。
3. **绝不绕过人机验证与风控**：
   - 登录页仅承载官方 URL，完整交由用户手动完成密码/短信/扫码/2FA/Passkey；禁止注入脚本自动过验证，禁止伪造抖音 `a_bogus` / `X-Bogus` / `msToken`。
4. **本地关键帧缩略图路径安全**：
   - 严格通过 `UUID(uuidString:)` 校验 `assetID` 与 `clipID`，复用 `MediaPipeline.clipThumbnailPath` 防止路径穿越；缩略图严格限制 `<= 480px` JPEG 且永不写入同步日志。
5. **零后台轮询与空载功耗**：
   - 登录 Sheet 关闭即销毁 `WKWebView` 与 `WKHTTPCookieStoreObserver`；播放桥接器在非活跃页/离开详情页时立即移除 `timeObserverToken` 并停止 `AVPlayer`，空载保持 `0%` CPU。

---

## 6. 边界场景与容错策略

1. **翻页与拖拽冲突**：拖拽片段入/出点手柄或时间轴时必须锁死 `AssetDetailView` 水平翻页 (`isDocumentInteractionBlockingPaging = true`)，手势取消 (`onEnded` / 视图消失) 时保证复位，避免页面永久卡死无法滑动。
2. **快速翻页与异步竞态**：
   - 切换 `asset.id` 时立即清除 `activeLoopRange` / `activeBoundedEndSeconds`、取消在途缩略图解码任务、重置编辑器草稿与 `editingClipID`；
   - `MobileVideoPlaybackBridge.unregister(ownerID:)` 必须校验 `ownerID`，避免旧页 `dismantleUIViewController` 误清已切入新页的播放器句柄。
   - `MobileVideoDownloadSheet` 维持单调递增 `probeGeneration`，登录后重新探测时丢弃过期响应。
3. **跨端同步来的片段缺少本机缩略图**：macOS/Windows 创建并带 `hasThumbnail = true` 的片段同步到 iOS 时，本机 `<MediaRoot>/ClipThumbnails/...` 不存在；UI 需以 `clipThumbnailCache[clip.id] != nil` 决定是否渲染缩略图位，不可显示破图或反复触发磁盘 I/O；编辑时仅当本机存在缩略图或 `hasThumbnail == true` 才显示「移除关键帧」。
4. **Embed WebView 降级态**：当视频只能通过 Tier 2 `MobileEmbedStreamWebView` 播放时，`bridge.isSeekable == false`，时间轴拖拽与区间/循环播放自动置灰并显示轻提示，仍允许手动输入 `MM:SS` 创建/编辑片段并借助 `webView.takeSnapshot` 抓取关键帧。
5. **超短/超长视频与非法时间码**：时长 `< 3s` 时 `minClipSpan` 动态收窄（对齐 macOS `max(0.1, ...)`）；输入超 7 天或 `end < start` 或标题与备注均空时前端即时提示，底层继续由 `VideoClipAnnotation.validated` 兜底。
6. **Bilibili 多分 P (`?p=N`) 与过期流**：分 P 视频必须复用 `VideoPlatformResolver.bilibiliCID(in:part:)` 解析对应分 P 的 `cid`；B 站/抖音直链过期导致下载返回 403/410 时提示重新探测或重试，不残留半截临时文件。
7. **YouTube / Google OAuth 弹窗中断与 B 站离线校验**：Google 登录弹窗关闭后保留非持久化会话直至用户点击「完成并保存」；B 站网络抖动导致 `verifyBilibiliSession` 返回 `.networkError` 时保留已捕获 Cookie 不误报失败（与 `LiveCharkleEngine.swift:3702-3709` 一致）。
8. **编辑冲突与 HLC 同步**：编辑片段必须透传原 `clip.id`，避免误传 `nil` 产生重复片段或破坏跨端墓碑合并；切页/进入后台时提示未保存草稿或保持草稿不丢。

---

## 7. 测试与验证策略

### 7.1 Core 单元测试（`Tests/CharkleTests/VideoStudioClipsAuthCacheTests.swift` 新增用例）
使用 SwiftPM 独立暂存目录运行（禁止污染默认 `.build`）：
```bash
swift test --scratch-path /tmp/charkle-research-b --filter VideoStudioClipsAuthCacheTests
```
需补齐的核心单测：
1. `VideoQualityOption.isNativelyDownloadableAndPlayableOnIOS` 真值矩阵测试：覆盖 progressive MP4/MOV/M4V（通过）、DASH `requiresFFmpeg=true`（拒绝）、`requiresYtDlp=true`（拒绝）、WebM/VP9（拒绝）、HLS `.m3u8`（拒绝）。
2. Bilibili 渐进式 `durl` 探测与多 `qn` 选项构建测试（游客 `qn=64/32` vs 已登录 `qn=80/64/32` 附带 `Cookie`，以及未登录锁定项标记）。
3. YouTube InnerTube 过滤测试：验证混合 `formats` + `adaptiveFormats` 响应中仅渐进式 MP4 被判定为 iOS 可下载，空结果不产生伪 `requiresYtDlp` 选项。
4. `upsertVideoClipAnnotation` 编辑态（传入原 `id` 保留 `createdAt`、更新 `updatedAt`、`removeThumbnail: true` 删除本地 JPG 文件并置 `hasThumbnail = false`）与 HLC `CollectionChanges` 往返。

### 7.2 iOS 源码断言回归测试（`Tests/CharkleTests/MobileUIParityRegressionTests.swift` 新增测试）
沿用 `MobileUIParityRegressionTests` 的 `readSource("ios/CharkleMobile/...")` 静态契约扫描模式：
1. **既有全仓规范自动覆盖新增文件**：确认新增的 `MobileVideoClipStudioView.swift`、`MobileVideoPlatformLoginSheet.swift`、`MobileVideoDownloadSheet.swift` 全部通过 `mobileTypographyPaletteAndCopyHygiene`（零 `·`、零紫/靛色、可读字号 `>= 12pt`、圆角对齐网格）。
2. **视频工作台源码契约断言**：
   - `AssetDetailView.swift` / `MobileVideoClipStudioView.swift` 含 `MobileVideoPlaybackBridge`、`playBoundedRange`、`setLoopRange`、`editingClipID`（不再硬编码 `id: nil`）、`removeThumbnail`、`clipThumbnailURL`、手势翻页锁定 `onBlockPagingChanged`。
   - `MobileVideoPlatformLoginSheet.swift` 含 `.nonPersistent()`、`httpCookieStore`、`VideoAuthCookieCodec.filterCookies`、`createWebViewWith`、`webViewDidClose`、`dismantleUIView` + `pauseAllMediaPlayback` + `loadHTMLString("", baseURL: nil)`，且**不含** `WKWebsiteDataStore.default()` 与 `EphemeralCookieFile`。
   - `MobileSettingsView.swift` 含 `VideoAuthPlatform.allCases`、`signOutVideoPlatform`、`MobileVideoPlatformLoginSheet`，且**不含** `VideoToolchainManager` / `installVideoToolchain` / `yt-dlp`。
   - `MobileVideoDownloadSheet.swift` 含 `probeGeneration`、`isNativelyDownloadableAndPlayableOnIOS`、`probeBookmarkVideoDownloadOptions`、`downloadAndBindBookmarkVideo`、`VideoBookmarkStoragePolicy`，且**不含** `installVideoToolchain`。
   - `ios/CharkleMobile.xcodeproj/project.pbxproj` 校验新增 `.swift` 文件均已同时登记 `PBXFileReference` 与 `PBXBuildFile`。

### 7.3 iOS 模拟器编译验证
```bash
xcodebuild \
  -project ios/CharkleMobile.xcodeproj \
  -scheme CharkleMobile \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/charkle-ios-sim-build \
  CODE_SIGNING_ALLOWED=NO \
  build
```
以及真机/模拟器手动冒烟清单：
- iPhone（竖屏+横屏）与 iPad（分屏+外接键盘）验证：拖拽入出点不误翻页、松手精确定位、编辑已有片段保留原 UUID、区间播放到点自动暂停、A-B 循环、截取与移除关键帧、重启后关键帧保留且云同步不增膨胀。
- Bilibili 官页登录 → Keychain 保存 → 设置页显示昵称/大会员 → 下载弹窗解锁 1080P 渐进式 MP4 并下载 → 退出登录清空凭据。
- YouTube / 抖音 / 通用网页视频探测：仅呈现原生可播画质，对仅支持 DASH/HLS/WebM 的视频给出清晰引导提示。

---

## 8. 分阶段实现清单（按依赖排序）

| 阶段 | 任务项 | 涉及文件 | 预估规模 | 依赖 |
| --- | --- | --- | --- | --- |
| **Phase 1：Core iOS 能力补齐** | 1.1 在 `VideoDownloadProber.swift` 新增 `VideoQualityOption.isNativelyDownloadableAndPlayableOnIOS`、iOS B 站 `wbi/playurl(fnval=1)` 带 Cookie 渐进式探测与下载、YouTube/Douyin/通用网页 iOS 过滤与非 macOS 显式错误拦截 | `Sources/CharkleCore/Media/VideoDownloadProber.swift`、`Sources/CharkleCore/Media/VideoPlatformResolver.swift` | **M** | 无 |
| **Phase 1** | 1.2 补齐 Core 单测（iOS 能力矩阵、B 站带 Cookie 渐进式解析、YouTube InnerTube 过滤、片段编辑与删关键帧） | `Tests/CharkleTests/VideoStudioClipsAuthCacheTests.swift` | **S** | 1.1 |
| **Phase 2：Store 接入与播放器桥接** | 2.1 扩展 `MobileAppStore`：暴露 `clipThumbnailURL`、`videoAuthStatuses`、`refreshVideoAuthStatuses`、`saveVideoPlatformSession`、`signOutVideoPlatform`、`probeBookmarkVideoDownloadOptions`、`downloadAndBindBookmarkVideo` | `ios/CharkleMobile/Stores/MobileAppStore.swift` | **S** | 1.1 |
| **Phase 2** | 2.2 升级 `MobileVideoFrameCaptureBridge` → `@Observable MobileVideoPlaybackBridge`，在 `AssetDetailView` 统一托管并贯通本地/流式/嵌入播放器与 `DetailInspectorPanel`（与姐妹任务对齐注册接口） | `ios/CharkleMobile/Views/AssetDetailView.swift` | **M** | 与 `12-01-ios-video-playback-reliability` 对齐接口 |
| **Phase 3：视频片段标注工作室** | 3.1 新建 `MobileVideoClipStudioView.swift`（NLE 时间轴、44pt 触控拖拽入出点与选区平移、实时帧预览、翻页互斥、设起点/终点、区间播放与 A-B 循环、iPhone 半屏编辑器 Sheet + iPad 内联工作台、关键帧截取/展示/移除） | `ios/CharkleMobile/Views/MobileVideoClipStudioView.swift`、`ios/CharkleMobile.xcodeproj/project.pbxproj` | **L** | 2.1, 2.2 |
| **Phase 3** | 3.2 升级 `AssetDetailView.swift`：接入 `MobileVideoClipStudioView`、iPad 外接键盘 `I`/`O`/`L` 快捷键、升级 `DetailInspectorPanel` 片段区支持缩略图/点击跳转/循环/编辑/删除 | `ios/CharkleMobile/Views/AssetDetailView.swift` | **M** | 3.1 |
| **Phase 4：平台登录与账号管理** | 4.1 新建 `MobileVideoPlatformLoginSheet.swift`（非持久化 `WKWebView` + 子弹窗栈 + 白名单 Cookie 捕获 + 确定性零能耗销毁） | `ios/CharkleMobile/Views/MobileVideoPlatformLoginSheet.swift`、`ios/CharkleMobile.xcodeproj/project.pbxproj` | **M** | 2.1 |
| **Phase 4** | 4.2 在 `MobileSettingsView.swift` 新增「视频平台账号」管理区（列表、状态/大会员显示、登录/重登、退出确认） | `ios/CharkleMobile/Views/MobileSettingsView.swift` | **S** | 4.1 |
| **Phase 5：iOS 画质选择下载弹窗** | 5.1 新建 `MobileVideoDownloadSheet.swift`（`probeGeneration` 防竞态、平台登录条、原生可下载可播放画质列表、临时缓存/离线保留切换、原位绑定下载），替换 `AssetDetailView` 中社媒/网页视频原下载按钮入口 | `ios/CharkleMobile/Views/MobileVideoDownloadSheet.swift`、`ios/CharkleMobile/Views/AssetDetailView.swift`、`ios/CharkleMobile.xcodeproj/project.pbxproj` | **M** | 1.1, 2.1, 4.1 |
| **Phase 6：回归断言与构建验证** | 6.1 在 `MobileUIParityRegressionTests.swift` 补齐源码契约与 `project.pbxproj` 校验；执行 `swift test`（`/tmp` scratch）与 `xcodebuild` iOS Simulator 编译验收 | `Tests/CharkleTests/MobileUIParityRegressionTests.swift` | **S** | Phase 1–5 |
