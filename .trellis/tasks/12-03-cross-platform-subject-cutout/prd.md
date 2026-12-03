# 跨端快速提取主体与去除背景（Subject Cutout）需求与统一契约

## 1. 四端系统级能力调研与架构决策

| 平台 | 是否存在通用系统级 API | 优先策略与技术选型 |
| :--- | :--- | :--- |
| **macOS 15+** | **有**（Apple `Vision` 框架） | 直接调用 `VNGenerateForegroundInstanceMaskRequest` + `generateScaledMaskForImage` + `CIFilter.blendWithMask` + 广色域 `CIContext`，零包体增量，ANE/GPU 加速（共享 `Sources/CharkleCore`）。 |
| **iOS / iPadOS 18+** | **有**（Apple `Vision` 框架） | 与 macOS 100% 共用 `Sources/CharkleCore/Intelligence/SubjectCutoutEngine.swift`，单图上限 4096px、并发上限 2。 |
| **Windows 10/11** | **受限**（`Microsoft.Windows.AI.Imaging.ImageForegroundExtractor` 仅限 Copilot+ PC NPU 且强制 MSIX/Sparse Package + `systemAIModels`，无法覆盖当前 NSIS 非打包分发与绝大多数 PC） | 预留可选系统 AI 探测位；主力在 `windows/crates/charkle-media` 通过 Rust `ort`（ONNX Runtime + DirectML GPU / CPU 回退）按需托管下载开源商用模型（MIT `BiRefNet_lite` 或 Apache-2.0 `isnet-general-use`，HTTPS + SHA-256 强校验）。 |
| **Android (minSdk 26)** | **AOSP 无内置公开 API；GMS 具备准系统级动态模块** | 双轨策略：GMS 可用时优先调用 `play-services-mlkit-subject-segmentation`（配合 `ModuleInstallClient` 动态下发，~200KB 包体增量，启用 `enableForegroundConfidenceMask()` 原分辨率合成）；无 GMS 机型（如国行 ROM）或拉取失败时按需下载 Apache-2.0 `isnet-general-use` FP16 模型至 `noBackupFilesDir/models/cutout/` 并通过 `onnxruntime-android`（NNAPI / XNNPACK）端侧推理。 |

## 2. 跨端统一产物语义（方案 C 精炼版）

1. **适用素材谓词 (`supportsSubjectCutout`)**：
   - `!isTrashed && mediaKind == .image`，排除 `svg`、`ico`、动图（`animatedImage`）、视频、文档、网页书签、音频、3D 模型。
2. **四种模式 (`SubjectCutoutMode`)**：
   - `standaloneTrimmed`（默认，`存为新素材`）：紧致主体包围盒（`alpha >= 3/255`）+ 四周 `clamp(round(max(w, h) * 0.02), 4, 48)` px 安全留白，生成独立透明 PNG 素材，落入原素材相同 `folderID`。
   - `copyToPasteboard`（仅单选，`拷贝透明主体`）：紧致包围盒 + 2% 留白，零入库、零落盘，直接将透明 PNG 写入系统剪贴板。
   - `newVersion`（`存为新版本`）：强制保留 100% 原画幅（确保视觉版本卷帘对比 1:1 像素对齐），以 `changeNote: "去除背景"` 与 `pinAsPrimary: false` 叠入原素材版本栈（原栈存在 `isPinnedPrimary == true` 时绝不静默篡改对外发送主版本）。
   - `standaloneFullCanvas`（`存为新素材（保留原画幅）`）：保留 100% 原画幅，生成独立透明 PNG 素材。
3. **元数据继承与零破坏不变量**：
   - 标题：若源标题未以 `（主体）` 结尾则追加 `（主体）`；文件名为清洗后的 `<stem>（主体）.png`（禁用 `·` 中点）。
   - 继承 `folderID`、`tags`（禁止擅自硬编码追加 `"抠图"` 等标签）、`rating`、`sourceURL`、`sourceDomain`、`notes`、`richMetadata.aiGeneration` 与移除非 `1` Orientation 的 `richMetadata.photoExif`。
   - 清空 `driveFileID`、`pinnedOffline`、`linkedOriginalPath`（外链原文件绝对只读、零修改、零移动）。
   - 同步协议 `/.charkle/` 零新增字段与零枚举变更，五端无损互通。
   - 透明 PNG 主色提取必须忽略透明像素（`alpha < 40`），避免白底污染第一主色；智能去重 `SmartDeduplicator` 不将透明 PNG 与不透明原图误判为 `.nearIdentical`。
4. **商用模型红线（Windows / Android）**：
   - **严禁引入** `RMBG-1.4` / `RMBG-2.0` 等非商用许可（CC-BY-NC）模型权重。
   - 仅允许使用 **MIT（`BiRefNet_lite`）** 或 **Apache-2.0（`isnet-general-use`）** 许可的公开权重，下载链路强制 HTTPS + SHA-256 校验 + 临时文件原子替换。
