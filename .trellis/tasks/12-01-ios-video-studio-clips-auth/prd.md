# iOS 视频工作台：片段标注编辑与区间播放、平台登录与画质选择

## Goal

iOS/iPadOS 补齐 macOS 视频工作台的三块能力：片段标注的完整编辑与区间播放、视频平台官方登录（Keychain 共享凭据库）、按 iOS 原生可下载可播放能力提供的画质选择。父任务：`12-01-ios-v160-parity-and-release`。

## 依赖

- 依赖兄弟任务 `12-01-ios-video-playback-reliability` 先交付：
  - `MobileVideoPlaybackBridge`：统一播放器控制桥接，提供进度、`seek`、区间与循环播放、截帧。
  - 下载原位绑定入口 `MobileAppStore.downloadAndBindBookmarkVideo`。
- 本任务不改动播放器的租约、失败恢复、默认暂停或影院模式。

## Requirements

### R1 片段标注

1. 已有片段可编辑起止时间、标题、备注和色标。编辑保留原片段 `id`，跨端同步时不产生重复片段。
2. 点击片段跳到起点并播放该区间，到终点自动暂停。可切换 A-B 循环。
3. 提供可视化时间轴：
   - 入点、出点手柄可拖动，触控热区不小于 44pt；拖动选区可整体平移。
   - 拖动时实时预览画面，并锁定详情页的横向翻页。
   - 提供「设起点」「设终点」按钮和 ±0.5s 微调。
4. 关键帧缩略图：
   - 新建时截取当前帧；编辑时可选择保留、更新为当前帧或移除。
   - 本机没有缩略图的同步片段静默显示为无缩略图。
5. iPad：视频舞台下方是内联片段工作台，检查器片段列表与之双向联动；外接键盘支持 `I` 设起点、`O` 设终点、`L` 切换循环。
6. iPhone：底栏放「片段（N）」入口；编辑用半屏 Sheet，编辑时上半屏仍可看到画面。
7. 只能用网页嵌入播放器播放时，时间轴和区间播放不可用并给出提示，但仍可手动输入时间、截取快照。

### R2 平台登录

1. B 站、YouTube、抖音使用官方登录页：
   - 使用非持久化的 `WKWebView`，支持 OAuth、2FA 等弹出窗口。
   - 只保存域名白名单内的 Cookie，写入 Keychain。
   - 关闭后销毁 WebView，空闲时 CPU 为 0%。
2. 设置页新增「视频平台账号」，展示每个平台的登录状态、昵称和大会员状态，可登录、重新登录、退出。
3. 不展示 macOS 专属的 `yt-dlp` / FFmpeg 工具链入口；任何 Cookie 都不写入文件。

### R3 画质选择

1. 下载前探测画质，只列出 iOS 能原生下载并播放的单文件 MP4、MOV 或 M4V（不含 DASH、HLS、WebM 或依赖外部工具链的选项）。
2. B 站：游客与已登录用户都走渐进式 `durl` 多档位，请求带上 Keychain 中的 Cookie；需要登录才能解锁的档位显示锁定提示。
3. YouTube：只提供 InnerTube 的渐进式格式，没有时说明原因，不再生成「需要 yt-dlp」的假选项。抖音和普通网页：只提供有效的可播直链。
4. 下载面板：
   - 显示当前平台的登录状态条，可一键登录，登录后自动重新探测。
   - 可选「临时缓存（自动回收）」或「离线保留」。
   - 用递增的探测序号丢弃过期的探测结果。

## Acceptance Criteria

- [ ] Core 单元测试：
  - [ ] `isNativelyDownloadableAndPlayableOnIOS` 判定矩阵。
  - [ ] B 站渐进式多档位探测（游客与已登录），请求带 Cookie。
  - [ ] YouTube 只保留渐进式格式，不生成假选项。
  - [ ] 片段编辑保留 `id` 与 `createdAt`；`removeThumbnail` 删除本地关键帧。
- [ ] iOS 源码断言（`MobileUIParityRegressionTests`）：
  - [ ] 桥接接口、`editingClipID`、`removeThumbnail`、翻页锁定。
  - [ ] 登录页使用 `.nonPersistent()` 和 `filterCookies`，且不出现 `WKWebsiteDataStore.default()`、`EphemeralCookieFile`。
  - [ ] 设置页不出现工具链入口。
  - [ ] 下载面板使用 `probeGeneration` 和 iOS 能力过滤。
  - [ ] 新文件已登记到 `project.pbxproj`。
- [ ] 新增文件通过 iOS 设计规范扫描：不用 `·`、不用紫色或靛蓝、可读文字不小于 12pt、圆角符合网格。
- [ ] macOS 严格构建与全量测试通过；iOS 模拟器构建成功。
- [ ] macOS 下载与工具链行为不变。

## Out of Scope

- iOS 端 DASH 合流、HLS 离线（`.movpkg`）、AV1 或 1080P 以上分离流。
- 绕过平台验证码或风控，伪造签名参数。
