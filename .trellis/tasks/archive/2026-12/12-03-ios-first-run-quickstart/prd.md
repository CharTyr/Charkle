# iOS 首次使用轻量上手引导与移除示例库入口

> 需求全集、统一文案与跨端验收见父任务 `12-03-first-run-quickstart-remove-sample-seed/prd.md`（下称"父 PRD"）。本任务排在 macOS 子任务 `12-03-macos-first-run-quickstart` 之后，复用其在 `Sources/CharkleCore` 新增的 `QuickstartHints`；同时是移动端参考实现（Android 对照）。技术设计见 `design.md`，执行计划见 `implement.md`。

## Goal

iOS 新用户打开空库时，界面本身教会他怎么把第一件素材放进来；之后只在关键时刻轻提示一次。界面上不再有「载入示例库」，Swift 核心里的示例种子随之删除。不新增首启向导（父 PRD D5）。

## Requirements

### I1 移除示例库入口并删除 Swift 核心种子（父 PRD R1）

- 移除三处入口：`ios/CharkleMobile/Views/MasonryGalleryView.swift:2789`–`2792`（空状态次按钮）、`ios/CharkleMobile/Views/MobileSettingsView.swift:422`–`426`、`ios/CharkleMobile/Views/GoogleDriveSyncSettingsView.swift:231`–`235`；删除 `ios/CharkleMobile/Stores/MobileAppStore.swift:2230` `seedSampleLibrary()`。
- macOS 与 iOS 都不再调用后，删除 Swift 核心种子：`Sources/CharkleCore/Contracts/CoreServiceProtocols.swift:230`、`Sources/CharkleCore/LiveCharkleEngine.swift:6538`、`Sources/CharkleCore/Stubs/PlaceholderEngine.swift:500`、`Sources/CharkleCore/Media/SampleLibrarySeeder.swift`。
- 测试：删除专测种子的 `Tests/CharkleTests/MediaPipelineTests.swift:133` 一带的 `seedLibrary` 用例；`Tests/CharkleTests/MultiBackendAndAITests.swift:75` 依赖种子构造迁移测试数据（≥10 素材、≥4 文件夹、≥1 情绪板，含 `Typography` 文件夹），改用测试目标内的专用夹具，断言语义不变。
- 已有库不做任何处理（父 PRD D3）。

### I2 空库上手卡片（父 PRD R2）

- 改造 `ios/CharkleMobile/Views/MasonryGalleryView.swift:2775` 一带的空库空状态（`default` 分支，`.emptyLibrary`）：仅"全部素材"且整库为空时显示；空文件夹等其他分支不变。
- 保留现有标题「开始建立你的随身视觉库」，说明改为一句讲清"能收什么、收了有什么用"。
- 入口（均可点击执行）：
  1. 从相册添加 → 打开采集面板的相册选择（`ios/CharkleMobile/Views/CaptureSheetView.swift:86` `PhotosPicker`）。
  2. 粘贴链接 → 打开采集面板的链接输入（`CaptureSheetView.swift:142`）。
  3. 从其他 App 分享进来 → 一句说明「在其他 App 里点分享 → 存到 Charkle」，不是按钮。
  4. 同步桌面素材库 → 现有 `onOpenSyncSettings`；已连接云端时改为显示同步状态，不再引导配置。
- 遵循 `.trellis/spec/ios/index.md` 与 `DESIGN.md`，沿用 `MobileEmptyStateView` 与现有插画体系。

### I3 一次性情境小提示（父 PRD R3）

- 移动端只设一条：图库第一次出现素材时，提示「长按素材可以整理、分享或加入情绪板」。已经长按过素材的用户不再提示。
- 规则同父 PRD R3：屏幕底部、标签栏之上的小胶囊；不遮挡素材主体，不拦截滚动与点击；「知道了」关闭；约 8 秒自动淡出；消失即记为已看过。采集面板、Quick Look、设置等全屏界面打开时不显示。
- 资格（父 PRD D6）：iOS 没有首启向导标记，`isFreshUser = 首次判定时整库为空`；已有素材的老用户判为不显示。

### I4 动效（父 PRD R5）

卡片分层显现、首件素材衔接、提示胶囊进出遵循 `DESIGN.md` §6 与 iOS 现有动效写法；尊重 `accessibilityReduceMotion`。具体编排见 `design.md`。

## Acceptance Criteria

- [x] IOS-AC1（I1）：模拟器全新安装后，素材库、文件夹、情绪板均为空；设置页与空状态都没有「载入示例库」。
- [x] IOS-AC2（I1）：仓库中不再有 `seedSampleLibraryIfEmpty` / `SampleLibrarySeeder` 的产品代码引用；`swift test` 全部通过（迁移测试改用夹具后断言不变）。
- [x] IOS-AC3（I1、D3）：已有示例内容的旧库升级后数量不变。
- [x] IOS-AC4（I2）：空库显示上手卡片，相册、链接入口能直接进入对应采集；同步入口打开同步设置；第一件素材入库后卡片消失。
- [x] IOS-AC5（I3）：新用户看到长按提示一次；提示期间滚动、点按、长按照常；关闭或淡出后重启不再出现；老用户不出现。
- [x] IOS-AC7（I4）：卡片显现、首件素材衔接、提示胶囊进出平滑无跳变；开启「减弱动态效果」后只剩淡入淡出。
- [x] IOS-AC6：iOS 模拟器构建通过；新增 iOS 源文件已登记到 `ios/CharkleMobile.xcodeproj/project.pbxproj`；macOS 构建不受影响。

## Out of Scope

- 父 PRD Out of Scope 全部条目。
- 首启向导（iOS 不新增）。
- 分享扩展（`ios/CharkleShareExtension`）本身的改动。
