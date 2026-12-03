# Implement：iOS 视频播放可靠性

## 步骤

1. **Core**：新增 `Sources/CharkleCore/Media/VideoPlaybackRecovery.swift`（`automaticRetryDelays`、`isRetryable`）；macOS `QuickLookOverlayView` 改为调用；单测覆盖 6 个致命码与普通错误、`QuickLookPreviewPreferences` 往返与优先级、云端绑定书签分类。验证 macOS 严格构建 + 全量测试。
2. **Store 基础**：`MobileAppStore` 增预览偏好持久化与 `autoPlayVideo`、`resolveOriginalURL(for:)`、`beginPlaybackLease`/`endPlaybackLease`、`downloadedVideoCacheItems` + `refreshVideoCacheState()`、`releaseBookmarkLocalVideos`/`releaseAllDownloadedVideoCache`（含 `skippedPlayingCount` 文案，与 macOS `SyncAndAIStore` 一致）、`downloadAndBindBookmarkVideo`；`evictCacheNow` 后刷新视频缓存。
3. **下载原位绑定**：`extractMediaFromSocialPost` / `extractMediaFromWebPageAsset` 视频书签改 `attachVideoFileToBookmark`；更新相关完成文案；画廊长按菜单与多选批量释放入口（`MasonryGalleryView`、`MobileCompactIndexGalleryView`）。
4. **桥接与音频会话**：新建 `MobileVideoPlaybackBridge.swift`、`MobileAudioSessionCoordinator.swift`，登记 pbxproj。
5. **播放器重构与恢复**：合并本地/直链控制器，接入桥接、音频会话、默认暂停、恢复状态机与「重试」覆层；流式耗尽重解析；网页嵌入 `WKNavigationDelegate` 恢复。
6. **舞台与租约**：`AssetStageContentView` 绑定视频优先与云端拉取状态；`AssetDetailView` 顶层 `swapPlaybackLease` + 页内释放协调 + PiP 租约；`RootShellView` 与画廊菜单的外链判断排除 `hasPlayableBoundVideo`；检查器社交/网页区显示本地状态与释放按钮。
7. **影院模式与设置**：详情页 override/baseline 状态机与 iPad/iPhone 影院 UI、键盘 `C`；`MobileSettingsView`「快速预览」分区、8 类格式二级页、视频缓存统计与已下载视频二级页。
8. **回归断言**：新增 `Tests/CharkleTests/MobileVideoPlaybackReliabilityTests.swift`（源码契约）。
9. **验证**：清理 iCloud `* 2.*` 副本 → macOS 严格构建 + 全量测试 → iOS 模拟器构建（`-derivedDataPath /tmp/charkle-ios-playback`）。

## 审查门

- 第 5–6 步完成后做一次只读委派审查（租约泄漏、音频会话、翻页竞态、恢复状态机）。

## 回滚点

- 第 1、3、5、6、7 步分别成组提交前可独立回退。
