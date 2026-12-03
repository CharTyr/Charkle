# Windows 快速提取主体与去除背景技术设计

## 1. 分层架构
1. **`windows/crates/charkle-types`**：
   - 新增 `SubjectCutoutMode`、`SubjectCutoutOutput`、`SubjectCutoutError` 与 `AssetRecord::supports_subject_cutout()`（排除 trashed、非 `MediaKind::Image`、`svg`、`ico`）。
2. **`windows/crates/charkle-media`**（平台无关，供 Windows 与未来 Android FFI 复用）：
   - 新增 `src/cutout.rs`：图像 EXIF 方向烘焙解码（上限 6144px）、模型输入归一化、双线性浮点遮罩上采样、无主体/全满判定（`fg < 0.1% || bg < 0.5%`）、紧致包围盒 + 2% 光学留白裁切、Straight Alpha PNG 编码与 `CutoutModelManager`（HTTPS + SHA-256 校验 + 原子落盘）。
   - 修复 `color.rs` 在存在透明通道时忽略 `alpha < 40` 像素；在 `dedup.rs` 增加透明/不透明防误合守卫。
3. **`windows/crates/charkle-platform-win`**：
   - 新增 `src/cutout.rs`：定义可选系统 AI 探测 trait（未来如引入 Sparse Package 可探 `ImageForegroundExtractor`）；补强 `clipboard.rs` 支持同时写入 `RegisterClipboardFormatW("PNG")` 与 `CF_DIBV5` 保留透明通道。
4. **`windows/crates/charkle-core` & `windows/src-tauri`**：
   - `CharkleEngine::extract_subject_cutout(asset_id, mode)`：校验原图可用、按需拉取云端原件、外链只读隔离、继承元数据（不塞硬编码标签）、事务写入数据库 + `upsertAsset` HLC op、`.newVersion` 复用版本栈逻辑（`pin_as_primary: false`）。
   - Tauri IPC 注册 `extract_subject_cutout`、`cutout_model_status`、`download_cutout_model` 与进度事件（严禁在 JSON IPC 中传输 Base64 图片字节）。
5. **`windows/ui`**：
   - `GalleryAssetContextMenu.tsx`、`BatchActionPill.tsx`、`QuickLookOverlay.tsx`、`InspectorView.tsx` 接入 `提取主体` 级联菜单与可取消批量进度条（Fluent 2 `@fluentui/react-icons`，禁用 `·` 中点）。
