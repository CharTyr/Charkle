# macOS 反向对齐 Windows 与打磨：数据安全、视频能力、交互细节

## Goal

`dev`（`c6e2eb9`）上 Windows 端在 `83fccc4` / `77ca01b` / `f20f238` 中落地了若干 macOS 尚未具备的数据安全与视频能力；macOS 自身也存在「操作失败仍提示成功」等打磨缺口。本任务让 macOS 在这些点上追平 Windows，并收口 macOS 打磨问题，使用户：不会因写入失败丢文件、不会被误报成功误导、能在「视频」筛选里看到视频书签、播放中的云端视频不会被清理，并获得更一致的交互与无障碍体验。

## Background

2026-12-01 只读源码审计（双向对齐 + macOS 打磨），其中 `DriveFiles.writeFile` 先删后移、视频筛选 SQL 只匹配 `a.kind`、版本操作与侧栏拖放忽略失败结果三项已人工抽查属实。基线：`swift build` 通过，`swift test` 382/382 通过。

分工：Core 轨（`Sources/CharkleCore`，iOS 共享）交由 `gpt-6.2-sol` 子代理实现；App 轨（`Sources/CharkleApp`、`Sources/CharkleCanvas`，涉及界面）由主线程实现。

## Requirements

### Core 轨

- **C1 原子写入不丢旧件**（High）：`Sources/CharkleCore/Sync/DriveFiles.swift:163` 在 `replaceItemAt` 失败后先删旧件再移新件，第二步失败即丢旧件。回退路径中任何一步失败都必须保留旧件（参考 `windows/crates/charkle-core/src/media/pipeline.rs:2218`）。
- **C2 播放中缓存租约**（High）：缓存淘汰（`Sources/CharkleCore/LiveCharkleEngine.swift:3236` `evict(keeping:)`，调用点含 `:3184`、`:5785`）不得淘汰正在播放的素材原件；对外提供获取/释放播放租约的 API（参考 `windows/crates/charkle-core/src/engine.rs:3851`、`windows/src-tauri/src/protocol.rs:433`）。
- **C3 「视频」筛选包含视频书签**（High）：`Sources/CharkleCore/Database/LibraryDatabase.swift:651` 选中视频类型时，同时匹配 `socialPost.hasVideo`、平台为 YouTube/B 站、`webPage.hasVideo` 的网页书签（对齐 `windows/crates/charkle-core/src/db/library_db.rs:1148`）。
- **C4 视频页识别兜底**（Medium）：`Sources/CharkleCore/Media/VideoPlatformResolver.swift:153/621`、`Sources/CharkleCore/Media/WebBookmark.swift:752` 补齐 B 站合集查询参数与 HTML 回退、YouTube 元数据全失败时的最小记录、番剧/Vimeo/Twitch 等页面抓取失败时的 URL 判定（对齐 `windows/crates/charkle-media/src/video_platform.rs:297/436/1152`）。

### App 轨

- **F1 失败不再误报成功**（High）：「设为主版本」8 处、「拆分为独立素材」5 处调用忽略结果（`Sources/CharkleApp/Stores/LibraryStore.swift:3201/3259/3271`、`Views/MainWindowView.swift:802`、`Views/InspectorView.swift:3639`、`Views/QuickLookDocumentStudioView.swift:542` 等）；侧栏拖入文件夹忽略 `moveAssets` 结果（`MainWindowView.swift:161`、`LibraryStore.swift:2244`）；拖入情绪板时读取失败直接返回、保存失败被 `try?` 吞掉（`Stores/MoodboardStore.swift:644`）。失败时提示失败，成功时才提示成功。
- **F2 Quick Look 视频播放失败原位恢复**（Medium）：本地/云端原件播放器（`Views/QuickLookOverlayView.swift:2051`、`Views/QuickLookRichViewers.swift:1325`）补失败观察：短暂性错误自动原位重试 2 次（350ms / 850ms），保留进度与播放状态；重试耗尽或致命错误时显示带「重试」按钮的错误状态，手动重试从出错前位置继续（对齐 `windows/ui/src/features/quicklook/videoPlaybackRecovery.ts`）。播放素材原件期间持有 C2 租约。
- **F3 无障碍标签**（Medium）：32 个纯图标按钮补控件名称（如 `QuickLookOverlayView.swift:1981/2335`、`InspectorView.swift:980`、`Views/Video/VideoClipAnnotationPanel.swift:516`；只有 `charkleTooltip` 的 9 个同样需要，见 `Sources/CharkleCanvas/CharkleTooltip.swift:1310`）。
- **F4 Quick Look 检查器手动显隐延续**（Medium）：启用按格式预览规则或全局影院模式时，手动显隐写入 `quickLookInspectorOverride`，但每切换素材即被重置（`QuickLookOverlayView.swift:151`、`:805`）。**已决定**：在同一次 Quick Look 会话内，若下一项按规则解析出的默认显示方式与做出手动选择时相同，则沿用手动选择；规则给出不同显示方式时按规则；关闭 Quick Look 后恢复规则。
- **F5 面包屑最宽档显示完整路径**（Medium）：`MainWindowView.swift:1437` 的 Tier 1 注释为「完整路径」，实际仍把直接父级以上收进 `…`。空间足够时逐级展开全部可点击祖先；放不下时沿用现有三档降级（`AGENTS.md` 分层面包屑约束）。
- **F6 Pinterest 原图展开/关闭遵守「减少动态效果」**（Medium）：`Views/Pinterest/PinterestExploreWorkspaceView.swift:1177/1241` 等 4 个入口。
- **F7 用词与状态呈现**（Low）：已是主版本时不再显示灰色「设为主版本」命令，改为状态呈现（`Views/GalleryFilmstripView.swift:1047`、`Views/GalleryRingView.swift:606`、`Sources/CharkleCanvas/VirtualizedMasonryView.swift:5110`）；「设为主版」统一为「设为主版本」（`InspectorView.swift:3428`，全库 18:1）；「Pinterest 灵感空间」统一为「Pinterest 空间」（`PinterestExploreWorkspaceView.swift:950`，全库 3:1）。
- **F8 删除当前文件夹不闪空**（Low）：macOS 先刷新再由侧栏切回「全部素材」，中间出现空画廊（`LibraryStore.swift:1337`、`Views/SidebarView.swift:1922`）；改为先切换目的地再刷新（参考 `windows/ui/src/stores/libraryStore.ts:1450`）。
- **F9 视频下载探测防旧回包覆盖**（Low）：`Views/Video/VideoDownloadModal.swift:455` 缺请求序号保护，旧探测结果可覆盖新结果（参考 `windows/ui/src/features/video/VideoDownloadModal.tsx:189`）。

## Acceptance Criteria

- [ ] C1：模拟 `replaceItemAt` 失败且后续移动失败时，目标路径仍保留旧文件内容；回退成功时目标为新内容且无残留临时/备份文件（单元测试）。
- [ ] C2：持有播放租约的素材在淘汰中被保留，释放后可被淘汰；同一素材多个租约时全部释放才解除保护（单元测试）。协议新增方法有默认实现，`PlaceholderCharkleEngine` 与 iOS 无需改动即可编译。
- [ ] C3：选中「视频」筛选时，含视频的社媒/网页书签与 YouTube/B 站书签出现在结果中，非视频书签不出现；未选视频类型时行为不变（单元测试）。
- [ ] C4：对审计列出的 URL 样例，网络元数据失败时仍识别为视频书签并生成最小记录（单元测试，不依赖真实网络）。
- [ ] F1：13 处版本操作与 2 类拖放在失败时显示失败提示、不显示成功提示；成功路径提示不变。
- [ ] F2：短暂性错误自动恢复且进度不丢；耗尽后出现「重试」，点击后从出错前位置继续；切换素材或关闭 Quick Look 时释放租约。
- [ ] F3：审计列出的 32 个纯图标按钮均有 `.accessibilityLabel`。
- [ ] F4：按已决定的延续规则工作；未启用格式规则/影院模式时仍与主工作区 1:1 同步；`.trellis/spec/macos/native-design-system.md` 补充该例外说明。
- [ ] F5：宽窗口下深层文件夹显示完整可点击路径；窄窗口仍按现有分档降级。
- [ ] F6：开启「减少动态效果」后 Pinterest 原图展开/关闭无过渡动画。
- [ ] F7：三处主版本菜单与两处用词按上述统一。
- [ ] F8：删除当前所在文件夹后直接显示「全部素材」，无空画廊中间帧。
- [ ] F9：重复/快速发起探测时，界面只显示最后一次请求的结果。
- [ ] 全局：`swift build` 无新增警告，`swift test` 全部通过且新增测试覆盖 C1–C4；iOS 共享 `CharkleCore` 仍可编译；不触碰 `windows/`、`ios/`、`android/`、`web/`。

## Out of Scope

- Windows 端缺口（已有 5 个 Windows 任务单跟进）。
- iOS UI 层改动（Core 改动自动惠及 iOS，但不改 `ios/`）。
- 新功能另开任务：逐卡调尺寸与单张/全部重置、暗色文档/设计海报卡、设置内开机启动、复制诊断信息。
- TUN / Fake-IP 代理下视频请求 DNS 安全检查误拦（需实际代理环境复现，另开任务）。
