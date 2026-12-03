# Design：iOS 视频播放可靠性

详细现状与 file:line 见 `research/ios-video-playback-reliability.md`。

## 组件与归属

| 组件 | 位置 | 职责 | 执行者 |
|---|---|---|---|
| `VideoPlaybackRecovery`（新） | `Sources/CharkleCore/Media/` | `automaticRetryDelays`、`isRetryable(_:)`；macOS `QuickLookAVPlayerRepresentable` 改为调用它 | 我（小，含单测） |
| `MobileAppStore` 扩展 | iOS Store | 预览偏好持久化（`UserDefaults` JSON）、`resolveOriginalURL(for:)`、租约透传、视频缓存列表与释放、`downloadAndBindBookmarkVideo`、下载改原位绑定 | 我 |
| `MobileVideoPlaybackBridge`（新文件） | `ios/CharkleMobile/Views/` | 可观测播放控制桥接（取代 `MobileVideoFrameCaptureBridge`），`ownerID` 防旧视图误注销 | 我 |
| `MobileAudioSessionCoordinator`（新文件） | `ios/CharkleMobile/Stores/` | 音频会话引用计数，按真实播放激活，监听中断与路由变化 | 我 |
| `MobileVideoPlayerController`（重构） | `AssetDetailView.swift` 内 | 合并本地与直链控制器：单一 `AVPlayer` + `replaceCurrentItem` 重建（保 PiP）、恢复状态机、注册桥接 | 我 |
| 详情页状态机 | `AssetDetailView` | 租约、`quickLookModeOverride` / baseline、影院态 UI | 我 |
| 设置页 | `MobileSettingsView` | 「快速预览」分区 + 8 类格式二级页；视频缓存统计、批量释放、已下载视频二级页 | 我 |

## 关键流程

1. **舞台选择**：`wantsLocalVideo = mediaKind == .video || hasPlayableBoundVideo`；先同步 `engine.cachedOriginalURL(for:)`，未命中再异步 `resolveOriginalURL`；`.task(id:)` 含 `contentHash` 与 `hasLocalVideoOriginal`，绑定/释放后即时切换。状态枚举 `idle / resolvingCloud / ready(URL) / failed(String) / streamFallback`。
2. **租约**：顶层 `.task(id: currentAssetID)` → `swapPlaybackLease`（对 `.video` / `.audio` / `.webBookmark`，先于云端拉取）；返回后双检 `!Task.isCancelled && currentAssetID == id`；`.onDisappear` 兜底；页内释放走 `releaseCurrentVideoFromDetail()`：停播 → 交租约 → `releaseBookmarkLocalVideos(forcePinned: true)` → 刷新资产。PiP 经 `AVPlayerViewControllerDelegate` 额外持 `pipLeaseToken`。
3. **恢复状态机**（与 macOS 1:1）：`.status` KVO + `failedToPlayToEndTime` + 0.25s 周期观察（`lastKnownTime`）+ `timeControlStatus`（`wasPlaying`）；均以 `ObjectIdentifier(item)` 守卫；致命错误直接覆层；否则按 350/850ms 重建 item 并在 `.readyToPlay` 后零容差 `seek` 续播。
4. **默认暂停**：`shouldAutoPlay = store.autoPlayVideo && isActivePage`；就绪后不自动 `play()`，`AVPlayerViewController` 显示首帧与播放键；网页嵌入 `mediaTypesRequiringUserActionForPlayback = autoPlay ? [] : .all`。
5. **影院模式**：`resolvedMode = override ?? preferences.resolvedMode(for: QuickLookFormatKey.classify(asset))`；翻页时 `ruleDefault(new) == baseline` 才保留 override。iPad 影院 = 隐藏 320pt 检查器 + 舞台去边距；iPhone 影院 = 隐藏顶底栏与状态栏 + 角落常驻退出浮钮。

## 取舍

- 合并本地与直链控制器为一个实现，避免两套恢复逻辑分叉；保留 `AVPlayerItemVideoOutput` 截帧。
- 不加 `UIBackgroundModes: audio`：避免改变 App 后台行为；PiP 仅在前台场景保证租约正确。
- 偏好存 `UserDefaults`（与 macOS 相同，不跨设备同步）。

## 兼容与回滚

- Core 仅新增 `VideoPlaybackRecovery` 并让 macOS 复用（行为不变，以现有 Quick Look 源码断言与新单测锁定）。
- `/.charkle/` 线协议不变；原位绑定使用既有 Core API。
- 回滚粒度：下载路径、租约、恢复、影院模式各自独立提交，可单独回退。
