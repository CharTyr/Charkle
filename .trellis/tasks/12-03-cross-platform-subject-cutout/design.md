# 跨端快速提取主体与去除背景（Apple 端架构与 10 条验收红线）

## 1. Apple 共享核心架构 (`Sources/CharkleCore`)
- `Sources/CharkleCore/Contracts/SubjectCutoutModels.swift`：`SubjectCutoutMode`（`standaloneTrimmed` / `standaloneFullCanvas` / `newVersion` / `copyToPasteboard`）、`SubjectCutoutOutput`、`SubjectCutoutError`。
- `Sources/CharkleCore/Intelligence/SubjectCutoutEngine.swift`：
  - 统一经由 `IntelligenceEngine.runVision`（`VisionConcurrencyGate`，macOS ≤ 3、iOS ≤ 2）排队，单图全程 `autoreleasepool`。
  - 通过 `CGImageSourceCreateThumbnailAtIndex` + `kCGImageSourceCreateThumbnailWithTransform: true` 硬件归正 EXIF 8 方向，同时限制最大边长（macOS `6144px`、iOS `4096px`）避免超大图 OOM。
  - 使用 `VNGenerateForegroundInstanceMaskRequest` + `generateScaledMaskForImage` + `CIFilter.blendWithMask` + 广色域 `CIContext`（`extendedLinearDisplayP3`, `outputPremultiplied: true`）输出保留原图 `Display P3`/`sRGB` 色彩空间的透明 PNG（禁止使用 `generateMaskedImage` 直出成片，避免强制降级 sRGB）。
  - 像素遮罩扫描验证有效前景占比 `>= 0.1%` 且透明背景占比 `>= 0.5%`，否则抛 `SubjectCutoutError.noSubjectDetected`；紧致模式扫描 `alpha >= 3/255` 最小包围盒（翻转 Y 轴至 CoreImage 坐标系）并外扩 `clamp(round(max(w, h) * 0.02), 4, 48)` px 安全留白。
- `Sources/CharkleCore/LiveCharkleEngine.swift` & `LiveCharkleEngine+Documents.swift`：
  - `extractSubjectCutout(assetID:mode:)`：本地原图优先、缺失时拉取经 SHA-256 校验的云端真实原图（禁用缩略图冒充）；外链原图绝对只读；单事务完成新版本入库与入栈（`pinAsPrimary: false`，并发提取自动获得递增版本号）。
- `Sources/CharkleCore/Media/MediaPipeline.swift` & `SmartDeduplicator.swift`：
  - 透明 PNG 主色提取改为从保留 Alpha 的原图取色（避开已铺白底的 `grid`）；智能去重阻止透明图与不透明原图被误归入 `.nearIdentical`。

## 2. macOS / iOS UI 入口与批处理交互
- **macOS (`Sources/CharkleCanvas` + `Sources/CharkleApp`)**：
  - 五模画廊右键菜单（`VirtualizedMasonryView`、`GalleryFilmstripView`、`GalleryRingView`、`CompactIndexGalleryView`）在 `加入情绪板 ▸` / `版本 ▸` 之后、`更多操作 ▸` 之前新增单行级联菜单 `提取主体 ▸`（SF Symbol `person.and.background.dotted`）：
    - `存为新素材`（`plus.square.on.square`）
    - `拷贝透明主体`（`doc.on.doc`，仅总选区为 1 项且支持提取时显示）
    - 分隔线
    - `存为新版本`（`square.stack.3d.up`）
    - `存为新素材（保留原画幅）`（`crop`）
  - 自动处理单选、多选与混合选区（如 8 张图片 + 2 个视频显示 `存为新素材（8 张图片）`），无有效静态图时隐藏菜单；顺手修正 `GalleryRingView` 右键菜单多选目标一致化。
  - 多选浮动玻璃条、Quick Look（底部控制栏与舞台右键菜单）及 `InspectorView` 快捷操作行同步接入。
  - `OriginalDownloadCenter` 新增 `.subjectCutout` 来源，批处理申请 `OriginalCacheLease` 防驱逐，流式送入 Vision 队列，批次收尾统一刷新 1 次避免瀑布流反复重排，支持中途取消且静置 CPU `< 1%`。
- **iOS / iPadOS (`ios/CharkleMobile`)**：
  - 在 `MasonryGalleryView`、`MobileCompactIndexGalleryView`、`AssetDetailView` 与多选浮坞提供对偶入口，进度与 Toast 同时覆盖 `RootShellView` 与 `DetailFeedbackOverlay`。

## 3. 10 条验收红线
1. Display P3 广色域与零黑边 Straight Alpha 保真（禁 `generateMaskedImage`）。
2. EXIF 8 方向旋转零错位且输出无非 `1` Orientation 标签。
3. 外链原图 100% 只读零触碰，同步 ops 零本地绝对路径泄露。
4. `存为新版本` 强制 100% 原画幅对齐卷帘对比，`pinAsPrimary: false` 保护锁定主版。
5. 生成透明旁路缩略图且透明前景主色不被白底 `#FFFFFF` 污染。
6. Swift 6.2 严格并发、经 `VisionConcurrencyGate` 限流、`-warnings-as-errors` 零告警。
7. 禁用缩略图冒充原件，批处理全程持 `OriginalCacheLease`，取消即释放。
8. macOS 五模画廊一致性、所有紧凑 `Menu` 带 `.menuIndicator(.hidden)` + `.fixedSize()`、SF Symbol 实测存在、零 `·` 中点、静息 CPU `< 1%`。
9. iOS 若新增 `.swift` 文件必须完成 `project.pbxproj` 4 处登记并通过模拟器编译，全屏详情页通过 `DetailFeedbackOverlay` 反馈。
10. Windows / Android 任务单禁用非商用 `RMBG-1.4/2.0`，锁定 MIT `BiRefNet_lite` / Apache-2.0 `isnet-general-use` 与仓库纯净度扫描全绿。
