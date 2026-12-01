# iOS 视频播放可靠性：书签绑定视频、播放租约、失败恢复、默认暂停与影院模式

## Goal

让 iOS/iPadOS 的视频播放达到 macOS v1.6.0 的可靠性与偏好一致性，并提供兄弟任务 `12-01-ios-video-studio-clips-auth` 依赖的播放控制桥接与原位绑定下载入口。父任务：`12-01-ios-v160-parity-and-release`。

## Requirements

### R1 书签绑定视频优先本地播放

1. `hasPlayableBoundVideo` 的书签优先播放本地或云端原件：
   - 本地已缓存时，同步命中、零网络播放（离线可用）。
   - 只在云端时，先显示「正在从云端拉取原视频」再播放。
   - 拉取失败时提供「重试」和「改用在线播放」。
2. 社交帖与网页书签保留原有的卡片信息和操作区，播放器槽位里放本地播放器。
3. 已绑定视频的普通网页书签，点击后进入详情页播放，不再直接跳转 Safari。画廊菜单文案同步修改。

### R2 原位绑定、可回收缓存与释放

1. 社交帖与网页视频下载改为绑定回原书签，不再生成独立素材：
   - 默认存为临时缓存，可选离线保留。
   - 非视频附件（图片、多图帖、GIF）仍提取为独立素材。
2. 提供释放入口，释放后回到在线书签：
   - 详情页（顶栏菜单、舞台、检查器）显示本地状态（临时缓存或离线保留、体积），可释放。
   - 画廊长按菜单和多选批量操作可释放。
3. 设置页「存储与离线缓存」：
   - 显示已下载视频数、可回收视频数。
   - 提供「释放可回收视频」。
   - 已下载视频二级页：逐条显示，可切换离线保留，可单条释放。
4. 释放回执与 macOS 一致，提示跳过的离线保留数和播放中数。
5. 「清理可回收缓存」完成后，刷新视频缓存状态。

### R3 播放租约

1. 详情页顶层持有当前页的租约：
   - 翻页时先释放旧租约，再申请新租约；申请返回后发现已翻走就立即归还。
   - 离开详情页时兜底释放。
2. 在详情页里释放当前视频时，先停播并交出本页租约，避免被自己挡住。其他入口（设置页、批量、自动回收）保留保护，提示「正在播放，稍后再释放」。
3. 画中画播放期间单独持有一枚租约，画中画结束时释放。

### R4 失败恢复

1. 本地播放器与 macOS 对齐：
   - 自动重试 2 次（间隔 350ms、850ms），不可恢复的 `AVError`（格式不支持、缺少解码器、受保护内容等）不重试。
   - 校验回调属于当前播放项，监听中途失败，断点续播。
   - 失败时显示原因，提供「重试」按钮。
2. 流式播放器：
   - 单个直链中途断流时，原位重建 1 次。
   - 所有候选都失败、又没有网页播放器时，显示提示，提供「重试」（重新解析播放地址）和「在原站打开」。
3. 网页嵌入播放器：加载失败或渲染进程被系统回收时，显示「重试」。
4. 不在当前页的视频立即暂停，并取消重试。

### R5 默认暂停与音频会话

1. 持久化共享偏好 `QuickLookPreviewPreferences`，默认 `autoPlayVideo = false`。本地、直链、网页嵌入三种播放器都遵守该偏好。
2. 只在真正开始播放时激活音频会话，所有播放结束后再归还：
   - 滑过视频页不打断后台音乐。
   - 耳机拔出时暂停。

### R6 触屏影院模式与 8 类格式规则

1. 预览模式（默认布局或影院模式）按全局设置和 8 类格式的单独规则决定。手动切换与 macOS 规则一致：
   - 手动切换只在会话内生效。
   - 下一个素材的默认模式与切换时相同才沿用。
   - 离开详情页即丢弃。
2. iPad：影院模式收起右侧检查器，舞台全幅显示；顶栏保留影院状态和「收起控制栏」。外接键盘 `C` 切换影院模式。
3. iPhone：影院模式为纯黑沉浸、隐藏顶底栏；顶部安全区始终保留半透明的「返回」和「退出影院」浮钮，避免被播放器吞掉点击后无法退出。
4. 设置页新增「快速预览」分区：
   - 默认预览模式。
   - 「打开视频时自动播放」开关。
   - 「按格式自定义预览模式」二级页：8 项，可一键恢复。

### R7 供兄弟任务使用的接口

1. `MobileVideoPlaybackBridge`，由详情页托管，可观测。提供：
   - 播放状态：`currentTimeSeconds`、`durationSeconds`、`isPlaying`、`isSeekable`。
   - 控制：`seek(to:autoPlay:)`、`togglePlayPause()`、`playBoundedRange(_:loop:)`、`setLoopRange(_:)`、`captureCurrentFrame()`。
   - 注册：`registerPlayer(_:ownerID:videoOutput:)`、`unregister(ownerID:)`。
   - 播放器还没准备好时，先把跳转暂存，就绪后再执行。
2. `MobileAppStore.downloadAndBindBookmarkVideo(assetID:option:storagePolicy:)`：薄封装，`option == nil` 时用默认画质。

## Acceptance Criteria

- [ ] 源码断言：
  - [ ] 舞台优先判断 `hasPlayableBoundVideo` 或 `hasLocalVideoOriginal`；`RootShellView` 不拦截这类书签。
  - [ ] 下载路径调用 `attachVideoFileToBookmark(`，不再把零下载视频书签走 `ingest([.fileURL(videoFile)])`。
  - [ ] 已实现 `swapPlaybackLease`，能处理 `skippedPlayingCount`。
  - [ ] 本地播放器不再传入 `onPlaybackFailed: {}`；不再无条件 `player.play()`。
  - [ ] `embedHTML(for:autoPlay:)` 透传偏好；设置页遍历 `QuickLookFormatKey.allCases`。
- [ ] Core 单元测试：
  - [ ] 可重试判定（`VideoPlaybackRecovery`）对 6 个致命错误码返回 false。
  - [ ] `QuickLookPreviewPreferences` 编解码往返，规则优先级正确。
  - [ ] 只在云端的绑定书签被分类为 `.videoBookmark`。
- [ ] macOS 改为复用 Core 的可重试判定后行为不变；严格构建与全量测试通过；iOS 模拟器构建成功。
- [ ] 新文件已登记到 pbxproj，并通过 iOS 设计规范扫描。

## Out of Scope

- iOS 后台音频模式（`UIBackgroundModes: audio`），以及退出 App 后继续画中画播放。
- 检查器「视频规格」板块（属于 `12-01-ios-inspector-preview-parity`）。
- 画质选择面板（属于 `12-01-ios-video-studio-clips-auth`）。
