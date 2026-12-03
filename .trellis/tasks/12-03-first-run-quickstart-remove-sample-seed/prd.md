# 首次启动轻量上手引导与移除内置示例内容（父任务）

## Goal

从没用过素材库的人第一次打开 Charkle 时，不会对着空界面不知所措：马上知道"素材怎么放进来"，并在用到时才知道"怎么预览、整理、跳转"。引导本身要轻：不弹教程、不加遮罩、不堆步骤，随时可忽略，用户开始用起来后自然消失。

同时，首次启动不再往用户素材库写入任何预置示例素材、示例文件夹和示例情绪板，避免它们混进用户自己的素材、被同步到云端、还要用户手动清理。

## 用户原始诉求

- 在 app 引导阶段介绍并指引用户快速上手，防止第一次用素材库的用户手足无措。
- 预设内置的素材、情绪板、文件夹都不要了，会影响用户。
- 引导不要做得有侵入性、繁杂，否则用户会抗拒。

## 父任务职责与任务映射

本任务持有需求全集、统一文案与跨端验收，自身不承担实现。

| 子任务 | 端 | 执行方 | 状态 |
| :--- | :--- | :--- | :--- |
| `12-03-macos-first-run-quickstart` | macOS | 本线程已实现并归档（`9abf9bd`，归档路径 `.trellis/tasks/archive/2026-12/12-03-macos-first-run-quickstart/`），作为桌面端参考实现 | completed |
| `12-03-ios-first-run-quickstart` | iOS / iPadOS | 本线程已实现并归档（`3b4f758` / `d3077b2`，归档路径 `.trellis/tasks/archive/2026-12/12-03-ios-first-run-quickstart/`），已完成 Swift 核心示例种子删除与移动端参考实现 | completed |
| `12-03-windows-first-run-quickstart` | Windows | 只提出需求与验收，已推送到 `origin/dev` 由 Windows 开发者领取；实现方式不干预 | open |
| `12-03-android-first-run-quickstart` | Android | 只提出需求与验收，已推送到 `origin/dev` 由 Android 开发者领取；实现方式不干预 | open |

Web 端当前暂缓，不建子任务。

## Key Decisions

- D1 引导形态：**空状态引导 + 一次性情境小提示**。不做弹窗式教程、遮罩聚光灯、分步导览、常驻清单。
- D2 平台范围：macOS / iOS / Windows / Android 四端都要做；我们只实现 macOS 与 iOS。Windows 与 Android 只提出需求与验收，具体实现由该端开发者决定。
- D7 动效：引导相关的所有过渡都要优雅（见 R5）。
- D3 已有素材库：**不动**。已发布版本（最新 `v1.6.0`）用户库里已写入的示例内容原样保留，不识别、不清理、不提供批量清除入口。
- D4 桌面端首启设置向导（macOS、Windows）：**精简为两屏**——只问存储（素材库位置 + 拖入本地文件时的存储方式），再介绍托盘（macOS 刘海托盘 / Windows 悬浮托盘）。AI、外观、录屏权限、全局快捷键、默认收纳目标移出向导，留在设置中不变。
- D5 移动端（iOS、Android）：不新增首启向导，只做空状态引导与一次性小提示（由 D1 推出，iOS / Android 当前本就没有向导）。
- D6 老用户：升级到新版本的老用户（已完成过旧向导，或库里已有素材）不显示一次性小提示，也不会再看到新向导。

## 已核实的现状（仓库证据）

### 示例内容写入点

| 端 | 触发方式 | 位置 |
| :--- | :--- | :--- |
| macOS | 每次启动 `bootstrap()` 自动调用，库为空就写入 | `Sources/CharkleApp/Stores/LibraryStore.swift:276` → `Sources/CharkleCore/LiveCharkleEngine.swift:6538`；示例图 `Sources/CharkleCore/Media/SampleLibrarySeeder.swift` |
| iOS | 不自动写入；空库空状态「载入示例库」按钮 + 设置页两处入口 | `ios/CharkleMobile/Views/MasonryGalleryView.swift:2791`、`ios/CharkleMobile/Views/MobileSettingsView.swift:424`、`ios/CharkleMobile/Views/GoogleDriveSyncSettingsView.swift:233` → `ios/CharkleMobile/Stores/MobileAppStore.swift:2230` |
| Windows | 每次 `bootstrap` 自动调用 | `windows/ui/src/stores/libraryStore.ts:1055` → `windows/src-tauri/src/commands/query.rs:63`（注册于 `windows/src-tauri/src/lib.rs:620`）→ `windows/crates/charkle-core/src/engine.rs:5497` → `windows/crates/charkle-core/src/media/pipeline.rs:3815` |
| Android | 每次 `bootstrap()` 自动调用 | `android/app/src/main/java/com/charkle/android/store/CharkleAppStore.kt:802` → `android/app/src/main/java/com/charkle/android/core/CharkleRepository.kt:98` → `android/rust/charkle-android-ffi/src/lib.rs`（UniFFI，调 Rust 核心） |

两套核心（Swift：macOS + iOS；Rust：Windows + Android）写入内容同构：一组程序绘制的示例图（带标题、备注、标签、评分）、按示例分类建的文件夹，以及示例情绪板「光、纸与泥 · Light, Paper & Clay」。示例项没有专门标记，数据上与用户素材无区别。

### 现有引导与空状态

- macOS 首启自动全屏弹出 6 步设置向导（欢迎 → 存储 → 采集 → AI → 外观 → 完成）：`Sources/CharkleApp/Views/OnboardingView.swift`，触发 `Sources/CharkleApp/Views/MainWindowView.swift:641` → `Sources/CharkleApp/Stores/AppCoordinatorStore.swift:914`。存储页已含「素材库位置」与「拖入本地文件时」(`LocalImportModePicker`)。
- Windows 同构 6 步：`windows/ui/src/features/onboarding/OnboardingStudio.tsx`，触发 `windows/ui/src/App.tsx:537`。
- iOS、Android 没有首启引导。
- 空库空状态：macOS `Sources/CharkleApp/Views/MainWindowView.swift:2897` 只有插画 +「暂无素材」+「采集剪贴板」；iOS `ios/CharkleMobile/Views/MasonryGalleryView.swift:2775` 有说明、「立即采集 / 配置云同步」和「载入示例库」。
- 四端都没有现成的一次性提示机制。

## Requirements

### R1 不再预置示例内容

- 新装或空库启动时，四端都不往素材库写入示例素材、示例文件夹和示例情绪板。
- 面向用户的「载入示例库」之类入口全部移除。
- 核心层的示例种子实现在该核心的所有调用方停用后删除；依赖它的测试改用测试专用夹具，不让测试夹具进入产品代码。
- 已有库按 D3 不做任何处理。

### R2 空库上手卡片

当前视图是"全部素材"且素材库为空（不含筛选无结果、空文件夹、回收站等已有空状态）时，空状态本身就是上手卡片：

- 一句标题 + 一句说明，告诉用户这里能收什么、收了有什么用。
- 列出把素材放进来的方式，能执行的都直接可点，不只是文字说明。桌面端：拖入 / 选择文件、采集剪贴板、托盘（macOS 刘海托盘 / Windows 悬浮托盘）、浏览器扩展。移动端：从相册添加、粘贴链接、同步桌面素材库（可点），以及一句"在其他 App 里点分享 → 存到 Charkle"的说明。
- 一行常用操作提示（桌面端：预览、快速跳转、多选生成情绪板），快捷键显示用户当前实际设置，不写死。
- 库里出现第一件素材后卡片自然消失；之后清空素材库会再次出现（它就是空状态，不是一次性内容）。
- 文案语气与视觉遵循根目录 `DESIGN.md` 和各端设计系统，与现有空状态插画体系一致。

### R3 一次性情境小提示

- 每条提示只在用户第一次到达对应时刻时出现一次，同一时间最多一条。
- 位于界面边缘（如底部居中），不遮挡素材主体、不抢键盘焦点、不阻止任何操作、不加遮罩。
- 用户点「知道了」、执行了提示中的动作、或提示自动淡出后，都视为已看过，之后永不再出现。
- 按 D6，老用户不显示。
- 提示集（每端不超过 3 条）：

| ID | 出现时机 | 桌面端文案（快捷键取实际设置） | 移动端文案 |
| :--- | :--- | :--- | :--- |
| H1 | 桌面端：第一次选中一件素材；移动端：图库第一次出现素材时 | 按 空格 快速预览 | 长按素材可以整理、分享或加入情绪板 |
| H2 | 第一次有素材成功入库 | 右键素材可以移到文件夹、加标签 | （移动端不设） |
| H3 | 素材数第一次达到 20 件 | 按 ⌘J（Windows 为 Ctrl+J）快速跳转到任何文件夹、标签和情绪板 | （移动端不设） |

用户已经做过对应动作的（例如已经用过空格预览），对应提示不再出现。

### R4 桌面端首启向导精简（macOS、Windows）

- 首次启动仍自动出现，但只有两屏：
  1. 存储：顶部一行欢迎语 + 素材库位置（本地 / iCloud / Google Drive / WebDAV，按该端已支持的后端）+ 拖入本地文件时的存储方式（该端已有此设置时）。
  2. 托盘介绍：用一句话 + 示意说明托盘是什么、怎么用（鼠标移到屏幕顶部或按快捷键唤出，把东西拖进去即收纳）；提供「预览一下」与「启用」开关，不配置其他托盘细节。
- 末屏主按钮「开始使用」，关闭后直接落到素材库（空库即 R2 上手卡片）。原「完成」汇总页与欢迎页并入上述两屏。
- 每屏都可「跳过」，跳过即保持各项当前默认设置不变（不改变现有新装默认存储方式）。
- 从菜单与「设置 → 通用」重新运行引导的入口保留，打开的是精简后的向导。
- AI 服务、外观（图标 / 布局）、屏幕录制权限、全局快捷键、默认收纳目标从向导移出，设置页里的对应设置不变。

### R5 动效优雅

引导是用户对 Charkle 的第一印象，动效要克制、连贯、有物理真实感，遵循根目录 `DESIGN.md` §6：

- 属于"罕见 / 仪式感"场景，可以有克制的惊喜（280–680ms），但只触发一次、不循环、不抢戏；退场短于入场且用强 ease-out；只动位移、缩放（起始 ≥0.92）和透明度；全程可打断。
- 必须照顾到的时刻：
  1. 向导两屏之间的切换，以及向导结束、主界面显现的衔接（不能硬切或闪白）。
  2. 空库上手卡片出现时内容有层次地显现；入口有悬停 / 按压反馈；拖入文件悬停在卡片上时有清晰的"可以放下"状态。
  3. 第一件素材入库时，上手卡片退场与素材出现自然衔接，不出现空白闪烁或布局跳动。
  4. 小提示胶囊进出轻柔，不弹跳、不晃动。
  5. 托盘介绍屏的示意动画在停留该屏时轻柔循环演示（离开该屏或关闭向导立即停止任务，不占主界面空闲 CPU），开启减弱动态效果时显示静态完成态。
- 开启系统"减弱动态效果"时，去掉位移、缩放和弹簧，保留约 150ms 的淡入淡出，状态变化仍清晰。

## Acceptance Criteria（跨端）

- [ ] AC1（R1）：每端全新安装首次启动后，素材库、文件夹列表、情绪板列表均为空；重启多次后仍为空。
- [ ] AC2（R1）：任一端界面上都找不到「载入示例库」之类入口。
- [ ] AC3（R1、D3）：用已写入示例内容的旧库升级启动，示例内容原样保留，数量不变，没有任何清理提示。
- [ ] AC4（R2）：空库"全部素材"视图显示上手卡片；卡片上每个入口点击后都能真正开始一次采集或打开对应设置；第一件素材入库后卡片消失。
- [ ] AC5（R2）：筛选无结果、空文件夹、空回收站仍显示各自原有空状态，不被上手卡片替代。
- [ ] AC6（R3）：新用户按 H1–H3 时机各看到对应提示一次；点「知道了」、执行动作或自动淡出后重启应用不再出现；提示存在期间所有操作（选择、滚动、快捷键）照常可用。
- [ ] AC7（R3、D6）：老用户升级后不出现任何一次性提示，也不会再次弹出向导。
- [ ] AC8（R4）：macOS、Windows 首次启动的向导只有存储与托盘介绍两屏；不出现 AI、外观、权限、快捷键配置；在向导里改的存储位置与存储方式真实生效；每屏可跳过。
- [ ] AC9（R5）：上述 5 个动效时刻在各端都自然流畅；开启减弱动态效果后无位移 / 缩放 / 弹簧残留；离开托盘介绍屏或进入主界面后无持续动画。
- [ ] AC10：各端子任务自身验收全部通过，父任务做一次跨端文案与行为一致性复核。

### 跨端落地与一致性复核记录（2026-12-03）

- **macOS + iOS / iPadOS + Swift 核心（已完成并归档）**：
  - 提交：`9abf9bd`（macOS 两屏向导 + 空库上手卡片 + H1–H3 情境胶囊）、`3b4f758`（移除 iOS 示例入口与 `CharkleCore` 示例种子，测试迁至 `SampleLibraryFixture`）、`d3077b2`（iOS 空库上手卡片 + 相册/链接采集焦点直达 + 长按一次性小提示）。
  - 跨端一致性复核通过：双端共享 `Sources/CharkleCore/Onboarding/QuickstartHints.swift`（`charkle.quickstart.eligibility` 单次锁定、老用户永久免打扰、`charkle.quickstart.seenHints` 做过即看过），空库判定统一采用含回收站在内的整库计数 `libraryAssetCount == 0`，动效统一经 `CharkleMotion.accessible` / `MobileMotion.accessible` 降级且空闲零轮询。
- **Windows + Android + Rust 核心（待对应端认领落地）**：
  - `12-03-windows-first-run-quickstart` 与 `12-03-android-first-run-quickstart` 已补齐参考实现指引，待两端落地并协同移除 `windows/crates/charkle-core` 示例种子后，勾选上方跨端 AC1–AC10 并归档本父任务。

## Out of Scope

- Web 端（当前暂缓）。
- 已有素材库里示例内容的识别、清理或批量清除入口（D3）。
- Windows 浏览器开发模式 mock 传输层里的示例数据（`windows/ui/src/api/transport.ts`，非 Tauri 运行时才生效，不进入用户素材库；测试依赖它）。
- 提示的重置开关、上手进度统计、视频教程、帮助中心。
- 设置页里 AI、外观、采集等设置项本身的改动。
