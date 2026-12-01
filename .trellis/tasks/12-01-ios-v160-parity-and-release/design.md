# Design：iOS 1.6.0 跟进（父任务）

## 执行顺序

```
① 视频播放可靠性 ──► ② 视频工作台
③ 素材库回执/筛选/排序      （独立）
④ 检查器与预览              （独立）
⑤ 闭集自动打标入口          （独立）
⑥ 集成审查 → 升版 → IPA → Release
```

- ① 先做：它重写详情页播放器与 `MobileVideoPlaybackBridge`、`downloadAndBindBookmarkVideo`，② 依赖这两者；④ 的视觉对比路由与 ① 都改 `AssetStageContentView`，放在 ① 之后做以减少冲突。
- 推荐顺序：① → ④ → ② → ③ → ⑤ → ⑥。每个子任务完成即在 `dev` 上本地提交（不推送），全部完成后统一审查、升版、推送与发版。

## 分工

- iOS 界面与 Store：主线程实现（用户 2026-12-01 确认）。
- Core 改动（① 的 `VideoPlaybackRecovery`、② 的 `VideoDownloadProber` iOS 能力与 B 站渐进式）：较小的由主线程完成；② 的 Core 探测改造委派 `gpt-6.2-sol`，失败则用 Antigravity `gemini-4-neon`（用户 2026-12-01 指定的回退）。
- 只读审查：每个子任务 implement.md 中的审查门，委派同上。

## 共享热点文件与冲突控制

| 文件 | 涉及子任务 |
|---|---|
| `ios/CharkleMobile/Views/AssetDetailView.swift`（4.4k 行） | ①②③④⑤ |
| `ios/CharkleMobile/Stores/MobileAppStore.swift`（3.3k 行） | ①②③④⑤ |
| `ios/CharkleMobile/Views/MobileSettingsView.swift` | ①②⑤ |
| `ios/CharkleMobile/Views/MasonryGalleryView.swift` | ①③④⑤ |
| `ios/CharkleMobile.xcodeproj/project.pbxproj` | ①②④⑤（新文件登记） |

- 子任务串行实现（同一工作区，不开并行 worktree），避免热点文件冲突。
- 新增视图尽量放独立文件，减少 `AssetDetailView` 继续膨胀。

## 发版（⑥）

1. 只读集成审查（全部子任务 diff），修 High/Medium。
2. iOS 升版 1.6.0 / Build 14（pbxproj 4 组、两份 Info.plist、`MobileSettingsView` 回退值）；文档同步（`ios/README.md`、`docs/PLATFORM_MATRIX.md` 含 iOS 行与第 2 节矩阵的状态修正、`docs/ARCHITECTURE.md`、`docs/RELEASE_AND_COLLABORATION.md` iOS 清单）。
3. 全量验证：macOS 严格构建 + 全量测试、扩展/Figma、iOS 模拟器构建、隐私扫描；构建前清理 iCloud `* 2.*`。
4. 提交 → 推送 `dev` → PR 合入 `main` → `dev` 快进对齐（不切换分支：用 `git fetch` + `git branch -f`/`git push`，避免 iCloud 副本）。
5. 真机 Release 构建：`xcodebuild -project ios/CharkleMobile.xcodeproj -scheme CharkleMobile -configuration Release -destination 'generic/platform=iOS' -derivedDataPath /tmp/charkle-ios-release CODE_SIGNING_ALLOWED=NO build`；打包 `Payload/Charkle.app` → `dist/Charkle-iOS-1.6.0-unsigned.ipa`；核对 App/扩展版本、arm64、无签名。
6. `gh release upload v1.6.0 dist/Charkle-iOS-1.6.0-unsigned.ipa`（不带 `--clobber`，首次上传）；拉取线上正文，只在 macOS 段与 Windows 占位段之间插入 iOS 段（体积 / SHA-256），`gh release edit --notes-file`；`gh release view` 核对资产。

## 风险

- 范围大（16 项，多处 L 级）；热点文件集中。对策：串行、每子任务独立验证与提交、审查门。
- iCloud 冲突副本：每次构建前检查。
- 委派通道不稳定：已有回退模型。
