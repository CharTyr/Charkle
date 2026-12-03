# macOS 首次启动轻量上手引导与移除示例内容

> 需求全集、统一文案与跨端验收见父任务 `12-03-first-run-quickstart-remove-sample-seed/prd.md`（下称"父 PRD"）。本任务是四端参考实现，先于 iOS 子任务落地。技术设计见 `design.md`，执行计划见 `implement.md`。

## Goal

macOS 新用户首次启动：先看到两屏的精简向导（存储 + 刘海托盘介绍），然后落到一个会教人放入第一件素材的空库界面；之后只在关键时刻轻提示一次。素材库里不再出现任何预置示例内容。

## Requirements

### M1 停止写入示例内容（父 PRD R1）

- `Sources/CharkleApp/Stores/LibraryStore.swift:276` 的 `bootstrap()` 不再调用 `seedSampleLibraryIfEmpty()`。
- Swift 核心的种子实现（`Sources/CharkleCore/LiveCharkleEngine.swift:6538`、`Sources/CharkleCore/Media/SampleLibrarySeeder.swift`、协议 `Sources/CharkleCore/Contracts/CoreServiceProtocols.swift:230`、`Sources/CharkleCore/Stubs/PlaceholderEngine.swift:500`）在本任务**保留**，因为 iOS 仍在调用；由 iOS 子任务在移除 iOS 入口后统一删除。
- 首启后 `MainWindowView.swift:641` 一带的 `activeMoodboardID = moodboards.boards.first?.id` 在没有情绪板时为 `nil`，情绪板首页须正常显示其空状态。
- 已有库不做任何处理（父 PRD D3）。

### M2 首启向导精简为两屏（父 PRD R4）

- `Sources/CharkleApp/Views/OnboardingView.swift` 的步骤从 6 步（欢迎、存储、采集、AI、外观、完成）收为 2 屏：
  1. 存储：顶部欢迎语（品牌标识 + 「欢迎使用 Charkle」一行）+ 素材库位置（本地 / iCloud Drive / Google Drive / WebDAV，沿用现有存储页内容与保存逻辑）+ 「拖入本地文件时」(`LocalImportModePicker`)。
  2. 刘海托盘：一句话说明 + 示意（鼠标移到屏幕顶部或按当前托盘快捷键唤出，把文件、图片、链接拖进去即收纳）；「预览一下」按钮（沿用现有 `onToggleNotchPreview`）；「启用刘海托盘」开关。
- 末屏主按钮「开始使用」；每屏「跳过」；Esc 跳过行为与提示文案保持（`MainWindowView.swift:3910`）。
- 移出向导：AI 预设与服务配置、图标与图库布局、屏幕录制权限、全局快捷键展示、悬停自动展开、默认收纳目标；设置页对应项不变。
- 重新运行入口（`Sources/CharkleApp/CharkleAppEntry.swift:1053`、`:1128`，`Sources/CharkleApp/Views/Settings/GeneralSettingsPane.swift:242`）保留，打开精简向导。
- 遵循 `AGENTS.md` 全屏覆盖层安全区与红绿灯留白约束。

### M3 空库上手卡片（父 PRD R2）

- 改造 `Sources/CharkleApp/Views/MainWindowView.swift:2897` `emptyLibraryView` 的 `.emptyLibrary` 分支：仅当当前目的地是"全部素材"、无筛选、且素材库确实没有任何素材时显示上手卡片；其他目的地（文件夹、收件箱、标签、智能文件夹、回收站、筛选无结果）保持原有空状态。
- 卡片内容：
  - 标题「把第一张灵感放进来」；说明「图片、视频、网页、文档都能收进来，之后随时找到、拿来用。」
  - 四个可点入口：
    1. 拖进来或选择文件 → 打开通用文件选择面板，选中文件走与拖入相同的导入路径（遵循当前「拖入本地文件时」设置）；整张卡片同时是拖放目标。
    2. 收进剪贴板内容（显示当前快捷键，默认 ⌥⇧V）→ 现有 `onCollectClipboard`。
    3. 刘海托盘（显示当前快捷键，默认 ⌥⇧S）→ 预览托盘。
    4. 浏览器扩展 → 打开「设置 → 扩展」(`CharkleSettingsTab.extensions`)。
  - 底部一行：「空格 预览 · ⌘J 快速跳转 · 多选后可生成情绪板」，快捷键取当前实际设置。
- 沿用 `CharkleEmptyStateVignette(.emptyLibrary)` 插画与 `CharkleTheme` / `CharkleButtonStyle`，遵循 `DESIGN.md` 与 `.trellis/spec/macos/native-design-system.md`。

### M4 一次性情境小提示（父 PRD R3）

- 实现 H1（第一次选中素材：「按 空格 快速预览」）、H2（第一次有素材成功入库：「右键素材可以移到文件夹、加标签」）、H3（素材数第一次达到 20：「按 ⌘J 快速跳转到任何文件夹、标签和情绪板」）。
- 已经做过对应动作即视为看过：打开过 Quick Look → H1；用过素材右键菜单 → H2；打开过快速跳转 → H3。
- 显示规则：同时最多一条；底部居中的小胶囊，避开多选浮动操作条与 toast；不抢焦点、不拦截键盘（空格仍能触发 Quick Look）；「知道了」关闭；约 8 秒自动淡出；任何方式消失后都记为已看过。向导、设置、Quick Look 等全屏覆盖层打开时不显示。
- 老用户不显示（父 PRD D6，判定见 `design.md`）。

### M5 动效（父 PRD R5）

只使用 `Sources/CharkleApp/DesignSystem/CharkleMotion.swift` 已有 Token，所有动画经 `CharkleMotion.accessible(_:reduced:)` 降级。具体编排见 `design.md`「动效编排」。

## Acceptance Criteria

- [ ] MAC-AC1（M1）：删除应用支持目录后首次启动，全部素材、文件夹、情绪板均为空；连续重启仍为空；情绪板首页显示正常空状态。
- [ ] MAC-AC2（M1、D3）：用带示例内容的旧库启动新版本，示例内容数量不变，无清理提示。
- [ ] MAC-AC3（M2）：首次启动向导只有存储、刘海托盘两屏；在第 1 屏切换存储位置与拖入方式后真实生效（设置页可见同样值）；「预览一下」能弹出托盘；「跳过」与 Esc 均可直接进入主界面。
- [ ] MAC-AC4（M2）：从菜单与「设置 → 通用」重新运行引导，打开的是精简向导；已完成引导的老用户升级后不会自动弹出向导。
- [ ] MAC-AC5（M3）：空库"全部素材"显示上手卡片，四个入口各自完成一次真实采集或打开对应界面；拖文件到卡片上能导入；第一件素材入库后卡片消失；清空素材库（含清空回收站）后卡片再次出现。
- [ ] MAC-AC6（M3）：空文件夹、收件箱、标签、筛选无结果、回收站仍显示原空状态。
- [ ] MAC-AC7（M4）：新用户在对应时机各看到 H1–H3 一次；提示显示期间按空格仍打开 Quick Look、方向键与多选照常；关闭或淡出后重启不再出现；已提前做过对应动作的不再提示。
- [ ] MAC-AC8（M4、D6）：老用户升级后不出现任何提示。
- [ ] MAC-AC10（M5）：向导切换、向导结束衔接、卡片分层显现、拖放接收态、首件素材衔接、提示胶囊进出均平滑无跳变；开启「减弱动态效果」后只剩淡入淡出；托盘示意动画播完后静止（空闲 CPU 无持续占用）。
- [ ] MAC-AC9：`swift build`、`swift test` 通过（示例种子相关测试保持原样，直到 iOS 子任务迁移），Release 构建前检查无 iCloud 重复文件。

## Out of Scope

- 父 PRD Out of Scope 全部条目。
- Swift 核心示例种子删除与测试夹具迁移（iOS 子任务负责）。
- iOS、Windows、Android 侧改动。
