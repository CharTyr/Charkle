# Windows 首次启动轻量上手引导与移除示例内容

> 派发任务：由 Windows 开发者领取实现。需求全集、统一文案与跨端验收见父任务 `12-03-first-run-quickstart-remove-sample-seed/prd.md`（下称"父 PRD"），本文件只写 Windows 侧范围与锚点。参考实现：macOS 子任务 `12-03-macos-first-run-quickstart`（完成后可对照其行为与文案）。

## Goal

Windows 新用户首次启动不再看到预置示例内容；首启向导只剩两屏（存储 + 悬浮托盘介绍）；空库界面本身教会用户怎么把第一件素材放进来；之后只在关键时刻轻提示一次。

## Requirements

### W1 停止写入示例内容（父 PRD R1）

- 移除 `bootstrap` 中的示例种子调用：`windows/ui/src/stores/libraryStore.ts:1055`。
- 移除 Tauri 命令 `seed_sample_library_if_empty`：`windows/src-tauri/src/commands/query.rs:63`，注册处 `windows/src-tauri/src/lib.rs:620`。
- 传输层：`windows/ui/src/api/transport.ts:372`（接口）与 `:986`（Tauri 实现）移除；浏览器开发模式 mock（`:3076` 及 mock 示例数据）属测试夹具，可保留或迁为测试专用 helper，但不得被产品代码调用。现有测试依赖它：`windows/ui/src/__tests__/prelaunch-polish.test.tsx:289`、`:672`，`windows/ui/src/__tests__/round7-removal-and-glass.test.tsx:225`。
- Rust 核心 `SampleLibrarySeeder`（`windows/crates/charkle-core/src/media/pipeline.rs:3815`，导出 `windows/crates/charkle-core/src/media/mod.rs:61`、`windows/crates/charkle-core/src/engine.rs:42`、`:5497`）由 Windows 与 Android 共用。**删除顺序**：Windows 停止调用后，须等 Android 子任务 `12-03-android-first-run-quickstart` 也移除 FFI 导出（`android/rust/charkle-android-ffi/src/lib.rs:1287`）后，再删除 Rust 核心实现；依赖它的集成测试 `windows/crates/charkle-core/tests/integration/media_pipeline_tests.rs` 改用测试专用夹具。两端谁后合入谁负责删除。
- 已有库不做任何处理（父 PRD D3）。

### W2 首启向导精简为两屏（父 PRD R4）

- 位置：`windows/ui/src/features/onboarding/OnboardingStudio.tsx`（现有 6 步定义在 `:53`–`:58`），首启触发 `windows/ui/src/App.tsx:537`。
- 第 1 屏「素材库」：顶部欢迎语 + 素材库位置（Windows 已支持的后端）+ 拖入本地文件时的存储方式（已有 `LocalImportMode`，见 `OnboardingStudio.tsx:366`、`:1404`）。
- 第 2 屏「悬浮托盘」：一句话 + 示意说明托盘是什么、怎么唤出（当前快捷键，默认 `Alt+Shift+S`）、把东西拖进去即收纳；提供「预览一下」与「启用」开关；不配置默认收纳目标等细节。
- 末屏主按钮「开始使用」，落到素材库。每屏可「跳过」，跳过保持默认。
- AI、外观、全局快捷键、默认收纳目标从向导移出，设置页不变。重新运行引导的入口保留并打开精简向导。

### W3 空库上手卡片（父 PRD R2）

- 位置：`windows/ui/src/features/gallery/GalleryView.tsx:334`（`emptyLibrary` 分支）及 `windows/ui/src/design-system/EmptyStateVignettes.tsx`。
- 仅"全部素材"且库为空时显示；空文件夹、筛选无结果、回收站、收件箱清空等保持原样。
- 入口（均可点击执行）：拖入 / 选择文件、采集剪贴板、悬浮托盘（预览）、浏览器扩展（打开设置中的扩展页）。
- 一行常用操作：空格预览 · Ctrl+J 快速跳转（`windows/ui/src/App.tsx:941`）· 多选生成情绪板；快捷键读取当前实际设置。

### W4 一次性情境小提示（父 PRD R3）

- 实现 H1–H3（桌面端文案，跳转快捷键为 Ctrl+J），规则同父 PRD R3。
- 已看过状态持久化在本机（与 `onboardingDone` 同类存储，见 `windows/ui/src/stores/coordinatorStore.ts:425`）。
- 老用户（升级前 `onboardingDone` 已为真，或启动时库非空）不显示（父 PRD D6）。

## Acceptance Criteria

- [ ] 父 PRD AC1–AC8 在 Windows 上全部通过。
- [ ] `windows/ui` 单元测试、`windows/crates/charkle-core` 测试、Tauri 构建通过；不再有产品代码调用示例种子。
- [ ] 与 macOS 参考实现的文案、提示时机一致（快捷键按 Windows 习惯显示）。

## Out of Scope

- 父 PRD Out of Scope 全部条目。
- Android 侧改动（由 Android 子任务负责）。
