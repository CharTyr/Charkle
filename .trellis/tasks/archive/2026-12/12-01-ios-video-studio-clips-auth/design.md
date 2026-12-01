# Design：iOS 视频工作台

详细现状与 file:line 见 `research/ios-video-studio-clips-auth.md`。

## 分层与归属

| 层 | 改动 | 执行者 |
|---|---|---|
| Core `Sources/CharkleCore/Media/VideoDownloadProber.swift` / `VideoPlatformResolver.swift` | `VideoQualityOption.isNativelyDownloadableAndPlayableOnIOS`；B 站 `fnval=1` 带 Cookie 渐进式多档探测与按 `qn` 下载；非 macOS 拒绝不兼容选项（显式错误，不静默降级）；YouTube/抖音/网页 iOS 收敛 | 委派（neon / gpt），我审 |
| iOS Store `MobileAppStore` | `clipThumbnailURL`、`videoAuthStatuses` 刷新/保存/退出、`probeBookmarkVideoDownloadOptions` 透传 | 我 |
| iOS 视图 | `MobileVideoClipStudioView`（新）、`MobileVideoPlatformLoginSheet`（新）、`MobileVideoDownloadSheet`（新）、`AssetDetailView` 接入、`MobileSettingsView` 账号区 | 我 |

## 契约

- 片段编辑：`VideoClipAnnotationInput(id: clip.id, …, removeThumbnail:)` → `upsertVideoClipAnnotation(assetID:input:thumbnailData:)`；缩略图只经 `clipThumbnailURL` 读本机文件，不入同步。
- 播放控制只经兄弟任务的 `MobileVideoPlaybackBridge`（`seek(to:autoPlay:)`、`playBoundedRange(_:loop:)`、`setLoopRange(_:)`、`captureCurrentFrame()`、`isSeekable`、`currentTimeSeconds`、`durationSeconds`）；本任务不直接持有 `AVPlayer`。
- 登录：`WKWebsiteDataStore.nonPersistent()` → `httpCookieStore.allCookies()` → `VideoAuthCookieCodec.filterCookies(_:for:)` → `engine.saveVideoPlatformSession(platform:cookies:)`。销毁顺序与 macOS `VideoPlatformLoginSheet.teardown()` 一致。
- 画质：`engine.probeBookmarkVideoDownloadOptions(assetID:)` → 过滤 `isNativelyDownloadableAndPlayableOnIOS` → `MobileAppStore.downloadAndBindBookmarkVideo(assetID:option:storagePolicy:)`（兄弟任务提供）。

## 关键取舍

- 时间轴放在播放器下方，不叠在系统进度条上，避免与 `AVPlayerViewController` 手势冲突；拖动期间经 `onBlockPagingChanged(true)` 锁翻页，`onEnded`/消失时必复位。
- 拖动中 `seek` 用 0.1s 容差节流，松手用零容差精确对齐。
- iOS 不做 HLS 离线（`.movpkg` 破坏 `originals/<UUID>.mp4` 跨端契约），不做 DASH 合流。
- 账号区直接内联在设置页（3 行），不另开二级页。

## 兼容与回滚

- Core 改动以 `#if !os(macOS)` 或纯函数过滤实现，macOS 探测/下载路径保持原样（以现有 macOS 测试锁定）。
- 新 iOS 文件必须登记 `project.pbxproj`（显式 `PBXFileReference` + `PBXBuildFile`）。
- 回滚：移除三个新视图与 Store 透传即可回到现状；Core 过滤函数无副作用。
