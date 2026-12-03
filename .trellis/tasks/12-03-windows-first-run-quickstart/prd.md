# Windows 首次启动轻量上手引导与移除示例内容

> 派发任务：本任务只提出需求与验收标准，**具体实现方式由 Windows 开发者自行决定**。需求全集、统一文案与跨端验收见父任务 `12-03-first-run-quickstart-remove-sample-seed/prd.md`（下称"父 PRD"）。macOS 参考实现已完成并合入 `dev`（提交 `9abf9bd`，归档记录见 `.trellis/tasks/archive/2026-12/12-03-macos-first-run-quickstart/`；源码参照：`Sources/CharkleCore/Onboarding/QuickstartHints.swift`、`Sources/CharkleApp/Views/OnboardingView.swift`、`Sources/CharkleApp/Views/QuickstartEmptyLibraryView.swift`、`Sources/CharkleApp/Views/QuickstartHintCapsule.swift`）。

## Goal

Windows 新用户首次启动不再看到预置示例内容；首启向导只剩两屏（素材库 + 悬浮托盘介绍）；空的素材库界面本身教会用户怎么放入第一件素材；之后只在关键时刻轻提示一次；整个过程的动效克制、优雅。

## Requirements

- W1 不预置示例内容（父 PRD R1）：新装或空库启动时不写入示例素材、示例文件夹、示例情绪板；界面上没有载入示例内容的入口；已有库里的示例内容原样保留（父 PRD D3）。
- W2 首启向导精简为两屏（父 PRD R4）：
  1. 素材库：欢迎语 + 素材库位置 + 拖入本地文件时的存储方式；
  2. 悬浮托盘介绍：是什么、怎么唤出（显示当前快捷键）、拖进去即收纳，可预览、可开关。
  末屏「开始使用」，每屏可跳过；AI、外观、快捷键、默认收纳目标不再出现在向导里，设置页不变；重新运行引导打开的是精简向导。
- W3 空库上手卡片（父 PRD R2）："全部素材"且整库为空时显示；入口为拖入 / 选择文件、采集剪贴板、悬浮托盘、浏览器扩展，均可直接执行；一行常用操作（空格预览 · Ctrl+J 快速跳转 · 多选生成情绪板，快捷键取实际设置）；有素材后消失；其他空状态不变。
- W4 一次性情境小提示（父 PRD R3）：桌面端 H1–H3，规则、文案与老用户不显示（父 PRD D6）均同父 PRD。
- W5 动效（父 PRD R5）：向导切换、空库卡片出现与退场、首件素材入库衔接、提示胶囊进出都要优雅克制，遵循根目录 `DESIGN.md` §6；开启减弱动态效果时降级为短淡入淡出。

## 现状参考（仅供定位，不限定实现）

- 示例内容在每次启动 `bootstrap` 时写入（`windows/ui/src/stores/libraryStore.ts`），实现位于 Windows 与 Android 共用的 Rust 核心 `windows/crates/charkle-core`。改动共享核心时须兼顾 Android（见 `AGENTS.md` 共享核心兼容约束；Android 侧同步派发了 `12-03-android-first-run-quickstart`）。
- 首启向导：`windows/ui/src/features/onboarding/OnboardingStudio.tsx`（现为 6 步）。
- 空库空状态：`windows/ui/src/features/gallery/GalleryView.tsx`。
- 现有部分单元测试使用浏览器 mock 传输层的示例数据。

## Acceptance Criteria

- [ ] 父 PRD AC1–AC8 在 Windows 上全部通过。
- [ ] 父 PRD R5 动效要求在 Windows 上满足，并通过 `DESIGN.md` 的视觉与动效门禁。
- [ ] 与 macOS 参照的文案、提示时机一致（快捷键按 Windows 习惯显示）。
- [ ] Windows 现有构建与测试通过。

## Out of Scope

- 父 PRD Out of Scope 全部条目。
