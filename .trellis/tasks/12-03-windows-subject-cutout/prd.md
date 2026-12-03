# Windows 快速提取主体与去除背景 PRD

## 1. 背景与约束
- Windows App SDK `Microsoft.Windows.AI.Imaging.ImageForegroundExtractor` / `ImageObjectExtractor` 要求 Windows 11 Copilot+ PC（NPU）且强制 MSIX / Sparse Package 身份与 `systemAIModels` 受限能力，无法覆盖 Charkle 当前 NSIS 非打包分发与绝大多数无 NPU 的 Windows 10/11 PC。
- 因此 Windows 端采取：**可选系统 AI 探测位（trait 预留） + 主力端侧 ONNX Runtime（`ort`，DirectML GPU 自动加速并回退多线程 CPU）+ 按需托管下载商用合规模型**。

## 2. 功能需求
1. **模型按需托管下载与合规要求**：
   - 复用 `windows/crates/charkle-media/src/video_tools.rs` 的安全下载范式，按需下载至 `%LOCALAPPDATA%\Charkle\models\cutout\`。
   - **仅允许商用许可模型**：主推 `BiRefNet_lite`（MIT，FP16 ONNX ~88MB）或轻量备选 `isnet-general-use`（Apache-2.0，FP16 ~44MB）。**严禁使用 `RMBG-1.4` / `RMBG-2.0`（CC-BY-NC 非商用许可）**。
   - 下载强制 HTTPS + 预设 SHA-256 摘要强校验 + 临时文件原子替换 + 字节级进度与取消；首次点击「提取主体」若本地未安装模型，展示简洁内联确认并自动下载后无缝继续任务。
2. **四种输出模式（与 Apple 端 1:1 对偶）**：
   - `standaloneTrimmed`（`存为新素材`，默认）：前景 `alpha >= 3/255` 紧致包围盒 + `clamp(round(max(w, h) * 0.02), 4, 48)` px 安全留白，保存独立透明 PNG。
   - `copyToPasteboard`（仅单选，`拷贝透明主体`）：零入库、零落盘，通过 Win32 剪贴板写入含 Alpha 的 `PNG` + `CF_DIBV5` 格式。
   - `newVersion`（`存为新版本`）：强制 100% 原画幅，以 `changeNote: "去除背景"`、`pinAsPrimary: false` 叠入源版本栈（已锁定主版保持不动）。
   - `standaloneFullCanvas`（`存为新素材（保留原画幅）`）：100% 原画幅独立透明 PNG。
3. **入口与批处理闭环**：
   - 五模画廊右键菜单（`GalleryAssetContextMenu.tsx`）：新增一级级联子菜单 `提取主体 ▸`（单选/多选/混合选区自动统计有效静态图数量，不含静态图时隐藏）。
   - 多选浮动操作栏（`BatchActionPill.tsx`）、Quick Look 舞台菜单与 `InspectorView` 快捷操作行同步接入。
   - 本地未缓存原图必须先拉取经 SHA-256 校验的真实原图（严禁缩略图冒充原件）并持有缓存租约；支持批量进度显示、中途取消、无主体跳过汇总与 `< 1%` 静息 CPU。

## 3. 验收标准
- EXIF 8 方向照片抠图正向输出、无 90° 错位，输出 PNG 无非 `1` Orientation 标签。
- 外链原图（`linked_original_path`）100% 只读零改写，新 PNG 写入库管目录且 `linked_original_path == None`。
- 透明 PNG 主色提取忽略透明背景像素；智能去重 `dedup.rs` 不将透明 PNG 与不透明原图误合为近重复组。
- `pwsh -NoProfile -ExecutionPolicy Bypass -File windows/scripts/verify-windows.ps1` 全绿零警告。
