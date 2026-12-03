# Android 首次使用轻量上手引导与移除示例内容

> 派发任务：由 Android 开发者领取实现。需求全集、统一文案与跨端验收见父任务 `12-03-first-run-quickstart-remove-sample-seed/prd.md`（下称"父 PRD"），本文件只写 Android 侧范围与锚点。移动端参考实现：iOS 子任务 `12-03-ios-first-run-quickstart`（完成后可对照）。

## Goal

Android 新用户首次打开不再看到预置示例内容；空库界面本身教会用户怎么把第一件素材放进来；之后只在关键时刻轻提示一次。不新增首启向导（父 PRD D5）。

## Requirements

### A1 停止写入示例内容（父 PRD R1）

- 移除启动时的示例种子调用：`android/app/src/main/java/com/charkle/android/store/CharkleAppStore.kt:802`。
- 移除仓库方法：`android/app/src/main/java/com/charkle/android/core/CharkleRepository.kt:98`。
- 移除 UniFFI 导出 `seed_sample_library_if_empty`：`android/rust/charkle-android-ffi/src/lib.rs:1287`，并重新生成 Kotlin 绑定 `android/app/src/main/java/uniffi/charkle_android_ffi/charkle_android_ffi.kt`。
- Rust 核心示例种子（`windows/crates/charkle-core`）与 Windows 共用，**删除顺序**见 Windows 子任务 `12-03-windows-first-run-quickstart` W1：两端都停止调用后再删，谁后合入谁负责删除。不修改 `windows/Cargo.toml` members（`AGENTS.md` Android 约束）。
- 已有库不做任何处理（父 PRD D3）。

### A2 空库上手卡片（父 PRD R2）

- 位置：`android/app/src/main/java/com/charkle/android/ui/gallery/MasonryGalleryScreen.kt:467`（`EmptyVignetteKind.EmptyLibrary` 分支）及 `android/app/src/main/java/com/charkle/android/designsystem/MiniatureEmptyState.kt`。
- 仅"全部素材"且库为空时显示；空文件夹、筛选无结果、回收站等保持原样。
- 入口：从相册添加、粘贴链接、同步桌面素材库（均可点击执行；已连接云端时显示同步状态），外加一句"在其他 App 里点分享 → 存到 Charkle"的说明。
- 遵循 `.trellis/spec/android/m3-expressive-design-system.md`。

### A3 一次性情境小提示（父 PRD R3）

- 移动端只设 H1：图库第一次出现素材时提示「长按素材可以整理、分享或加入情绪板」（长按入口见 `MasonryGalleryScreen.kt:601`）。用户已经长按过则不再提示。
- 规则同父 PRD R3：不遮挡、不抢焦点、可「知道了」、自动淡出也算看过、永不再出现。
- 老用户（启动时库非空）不显示（父 PRD D6）。

## Acceptance Criteria

- [ ] 父 PRD AC1–AC7 在 Android 上全部通过（AC8 不适用）。
- [ ] Gradle 构建与单元测试通过；FFI 绑定重新生成后无残留示例种子符号。
- [ ] 与 iOS 参考实现的文案、提示时机一致。

## Out of Scope

- 父 PRD Out of Scope 全部条目。
- 首启向导（Android 不新增）。
- Windows 侧改动。
