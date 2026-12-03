# Android 首次使用轻量上手引导与移除示例内容

> 派发任务：本任务只提出需求与验收标准，**具体实现方式由 Android 开发者自行决定**。需求全集、统一文案与跨端验收见父任务 `12-03-first-run-quickstart-remove-sample-seed/prd.md`（下称"父 PRD"）。iOS 移动端参考实现已完成并合入 `dev`（提交 `3b4f758` / `d3077b2`，归档记录见 `.trellis/tasks/archive/2026-12/12-03-ios-first-run-quickstart/`；源码参照：`Sources/CharkleCore/Onboarding/QuickstartHints.swift`、`ios/CharkleMobile/Stores/MobileQuickstartHintStore.swift`、`ios/CharkleMobile/Views/MobileQuickstartViews.swift`、`ios/CharkleMobile/Views/CaptureSheetView.swift`）。

## Goal

Android 新用户首次打开不再看到预置示例内容；空的素材库界面本身教会用户怎么放入第一件素材；之后只在关键时刻轻提示一次；动效克制、优雅。不新增首启向导（父 PRD D5）。

## Requirements

- A1 不预置示例内容（父 PRD R1）：新装或空库启动时不写入示例素材、示例文件夹、示例情绪板；界面上没有载入示例内容的入口；已有库里的示例内容原样保留（父 PRD D3）。
- A2 空库上手卡片（父 PRD R2）："全部素材"且整库为空时显示；入口为从相册添加、粘贴链接、同步桌面素材库（均可直接执行；已连接云端时显示同步状态），外加一句"在其他 App 里点分享 → 存到 Charkle"的说明；有素材后消失；其他空状态不变。
- A3 一次性情境小提示（父 PRD R3）：只设移动端 H1——图库第一次出现素材时提示「长按素材可以整理、分享或加入情绪板」；已长按过则不提示；规则与老用户不显示（父 PRD D6）同父 PRD。
- A4 动效（父 PRD R5）：空库卡片出现与退场、首件素材入库衔接、提示胶囊进出都要优雅克制，遵循根目录 `DESIGN.md` §6 与 Android M3 Expressive 规范；开启减弱动画时降级为短淡入淡出。

## 现状参考（仅供定位，不限定实现）

- 示例内容在每次启动 `bootstrap()` 时写入（`android/app/src/main/java/com/charkle/android/store/CharkleAppStore.kt`），经 `android/rust/charkle-android-ffi` 调用 Windows 与 Android 共用的 Rust 核心 `windows/crates/charkle-core`。改动共享核心时须兼顾 Windows（见 `AGENTS.md`；Windows 侧同步派发了 `12-03-windows-first-run-quickstart`）。
- 空库空状态：`android/app/src/main/java/com/charkle/android/ui/gallery/MasonryGalleryScreen.kt`。

## Acceptance Criteria

- [ ] 父 PRD AC1–AC7 在 Android 上全部通过（AC8 不适用）。
- [ ] 父 PRD R5 动效要求在 Android 上满足，并通过 `DESIGN.md` 的视觉与动效门禁。
- [ ] 与 iOS 参照的文案、提示时机一致。
- [ ] Android 现有构建与测试通过。

## Out of Scope

- 父 PRD Out of Scope 全部条目。
- 首启向导（Android 不新增）。
