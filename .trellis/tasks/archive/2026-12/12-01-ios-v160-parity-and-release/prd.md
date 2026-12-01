# iOS 1.6.0 跟进 macOS（父任务）

## Goal

macOS `v1.6.0`（`b16db1e`，2026-12-01 已发布）领先 iOS/iPadOS 多项能力。本任务让 iOS 补齐 v1.5.1 以来 macOS 的用户可见能力与 v1.6.0 的可靠性修复，升版 iOS `1.6.0`（Build 14），并把未签名 IPA 非破坏性追加到同一个 `v1.6.0` GitHub Release。

用户决定（2026-12-01）：对账出的 16 项全部随 iOS 1.6.0 一起补齐，不拆到后续版本。

## 对账来源

只读对账（基线 `b16db1e`）结论：iOS 与 macOS 的差距见下表；已对齐且不需要改动的有：收件箱弱化计数、标签联想、抖音、紧凑索引、文档工作室、同步部分失败提示。托管 `yt-dlp` / FFmpeg、刘海托盘、指针悬停、Pure MCP v2 属桌面专属，不适用于 iOS。

## 子任务映射

| # | 需求 | 子任务 |
|---|---|---|
| 1 | 书签已绑定视频优先播放本地文件（离线可用）；iOS 下载原位绑定到书签，可回收临时缓存与单条/批量释放 | `12-01-ios-video-playback-reliability` |
| 2 | 播放租约：本地原件播放期间不被缓存清理；释放回执展示跳过的播放中数量 | `12-01-ios-video-playback-reliability` |
| 3 | 播放失败恢复：本地播放失败提示与重试，流式候选耗尽后可重新解析 | `12-01-ios-video-playback-reliability` |
| 4 | 视频默认暂停，与共享偏好 `autoPlayVideo` 一致 | `12-01-ios-video-playback-reliability` |
| 5 | 触屏影院模式与 8 类格式预览规则 | `12-01-ios-video-playback-reliability` |
| 6 | 片段标注编辑、定位、区间与循环播放、拖拽入出点、关键帧 | `12-01-ios-video-studio-clips-auth` |
| 7 | 平台登录（官方登录页 + Keychain 共享凭据库）与画质选择 | `12-01-ios-video-studio-clips-auth` |
| 8 | 移动、加入情绪板、合并后自动设主版按真实结果回执 | `12-01-ios-library-outcomes-filter-sort` |
| 9 | 「视频」筛选在内存折叠与收件箱路径也包含视频书签 | `12-01-ios-library-outcomes-filter-sort` |
| 10 | 「自定义」排序支持触屏拖拽重排（替代原先「隐藏无效选项」的方案） | `12-01-ios-library-outcomes-filter-sort` |
| 11 | 检查器「视频规格」板块、视频书签「封面尺寸」、选中按需回填 | `12-01-ios-inspector-preview-parity` |
| 12 | iPad 检查器板块重排、预览调高、侧栏分组重排 | `12-01-ios-inspector-preview-parity` |
| 13 | 旧透明图惰性升级与暗色棋盘底 | `12-01-ios-inspector-preview-parity` |
| 14 | 非文档版本视觉对比的左右并排模式与入口 | `12-01-ios-inspector-preview-parity` |
| 15 | 闭集自动打标配置与单张/批量重打标入口 | `12-01-ios-jev-closed-set-tagging` |
| 16 | iOS 升版 1.6.0（Build 14）、打未签名 IPA、追加到 `v1.6.0` Release、更新平台矩阵 | 本父任务 |

依赖顺序：子任务 1 先于子任务 2（片段区间播放复用新的本地播放器与租约）；其余子任务相互独立。

## 跨子任务约束

- `Sources/CharkleCore` 与 macOS 共享：任何 Core 改动必须保持 macOS 行为不变，`swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build` 全绿。
- `/.charkle/` 线协议不改；视频规格仍按 `.trellis/spec/cross-platform/index.md` §6.8 的现状同步。
- 文案与交互遵守 `DESIGN.md` 与既有 iOS 设计系统（`ios/CharkleMobile/DesignSystem/`），iPhone 与 iPad 分别验证布局。
- 不改 `windows/`、`android/`、`web/`。
- 仓库位于 iCloud 同步目录：构建前检查并清理 `* 2.*` 冲突副本，避免无谓的分支切换。

## Acceptance Criteria

- [ ] 5 个子任务全部完成各自验收标准并归档。
- [x] macOS：严格构建零警告、全量测试通过；iOS：模拟器构建与真机 Release（`CODE_SIGNING_ALLOWED=NO`）构建均成功。
- [x] iOS 版本统一为 1.6.0 / Build 14：Xcode 项目 4 组 `MARKETING_VERSION`/`CURRENT_PROJECT_VERSION`、App 与分享扩展 `Info.plist`、`MobileSettingsView` 回退值；`ios/README.md`、`docs/PLATFORM_MATRIX.md`、`docs/ARCHITECTURE.md` 同步；`docs/RELEASE_AND_COLLABORATION.md` 的 iOS 清单补全 Plist 与设置页。
- [x] `Charkle-iOS-1.6.0-unsigned.ipa` 内含 `Payload/Charkle.app/PlugIns/CharkleShareExtension.appex`，两者版本均为 1.6.0 / 14、arm64、未签名。
- [x] IPA 追加到 `v1.6.0` Release：不删除、不覆盖 macOS 资产与段落，只插入 iOS 段落（体积与 SHA-256）。（发布时 Windows 与 Android 已各自补上正式段落，均原样保留；iOS 段落插在 macOS 与 Windows 之间。）
- [x] 改动经只读审查，High/Medium 问题已修复。（①②④ 由 `gpt-6.2-sol` 审查；其 ChatGPT 额度用尽后，按用户 2026-12-01 的选择，③⑤ 与整体集成审查改由 `kimi-k31` 完成。）
- [x] 提交推送 `dev`，经 PR #23 合入 `main`（发版协作规范）。

## Out of Scope

- iOS App Store / TestFlight 签名分发。
- 视频规格独立 HLC 增量（跨端后续项，需 Rust 与 Swift 同步改动）。
- Windows、Android、Web 的任何改动。
