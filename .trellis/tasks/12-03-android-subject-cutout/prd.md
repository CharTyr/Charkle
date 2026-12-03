# Android 快速提取主体与去除背景 PRD

## 1. 背景与平台策略
- AOSP 15/16/17 没有公开系统级前景主体分割框架 API。
- Google Play Services 提供 **ML Kit Subject Segmentation（`com.google.android.gms:play-services-mlkit-subject-segmentation`）**，通过 GMS 动态模块按需下发模型（APK 增量仅 ~200KB、端侧推理 ~200ms），但无 GMS 机型（如部分中国大陆 ROM）无法拉取模块。
- 因此 Android 端采用**双轨优先降级策略**：
  1. **主轨（GMS 可用）**：使用 `ModuleInstallClient` 检测并按需拉取 `play-services-mlkit-subject-segmentation`；推理时开启 `enableForegroundConfidenceMask()` 获取逐像素 Float 置信度遮罩，在原图分辨率（上限 4096px）执行高精度双线性上采样与 Alpha 合成，避免低保真默认 Bitmap。
  2. **备轨（无 GMS 或模块拉取失败）**：提示用户按需下载开源商用许可模型 **`isnet-general-use` FP16（Apache-2.0，~44MB，严禁使用非商用 `RMBG-1.4`/`RMBG-2.0`）**，HTTPS + SHA-256 强校验后存放在 **`context.noBackupFilesDir/models/cutout/`**（严禁放 `filesDir` 撑爆系统云备份），由 `onnxruntime-android`（优先 NNAPI / XNNPACK）执行端侧推理。

## 2. 产物语义与 M3 交互入口
- 完全对齐跨端统一契约 `SubjectCutoutMode`：
  - `standaloneTrimmed`（默认，`存为新素材`，2% 安全留白 4...48px）
  - `copyToPasteboard`（单选，`拷贝透明主体` / 分享透明 PNG）
  - `newVersion`（`存为新版本`，100% 原画幅，`changeNote: "去除背景"`，`pinAsPrimary: false`）
  - `standaloneFullCanvas`（`存为新素材（保留原画幅）`）
- UI 入口（Kotlin + Jetpack Compose M3 Expressive）：
  - 画廊瀑布流与紧凑列表长按菜单 / 操作面板；
  - 多选底部 M3 连接批处理栏（混合选区自动统计有效静态图数量）；
  - 单图详情页 `Detail` 底部动作坞与更多菜单。
- 批处理遵循并发上限 2、按需拉取真实原图（禁用缩略图冒充原件）、无主体跳过汇总与一键取消。
