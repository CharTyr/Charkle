# Design：视频规格同步保真与本地提取

## V1 模型与未知键保留（`Sources/CharkleCore/Contracts/CoreModels.swift`）

- 新增 `public struct VideoTechnicalMetadata: Codable, Hashable, Sendable`，18 个可选字段，Swift 属性名即 camelCase JSON 键（与 Rust `rename_all = "camelCase"` 一致）；数值类型：宽高/采样率 `Int`，字节与码率 `Int64`，时长/帧率 `Double`，位深/声道 `Int`（解码时容忍越界并在 `sanitized()` 中置空）。提供 `sanitized()` 与 `isEmpty`，规则逐条照搬 `core.rs:882`（含 bytes+duration 推导总码率）。
- `RichMetadata` 走现有 `Storage` / `ImmutableMetadataBox` 模式新增 `videoMetadata`，并新增 `extraFields: [String: JSONValue]`：解码时用动态 `CodingKey` 容器遍历全部键，未在 `CodingKeys` 中的键存入 `extraFields`；编码时先写已知键再写回 `extraFields`。若 `CharkleCore` 已有通用 JSON 值类型则复用，否则新增最小 `JSONValue`（null/bool/number/string/array/object，number 保持整数与浮点区分以免 `1` 变成 `1.0`）。
- `isEmpty` 判定（`storage = .empty` 分支）须把 `videoMetadata` 与 `extraFields` 纳入，避免有内容时被判空丢弃。
- 刷新合并：找到 Swift 对应 `merge_refreshed` 的位置（原片刷新覆盖技术字段的路径），加入「incoming 有 `videoMetadata` 才覆盖」，并保证 `extraFields` 与用户编辑字段保留。
- `SyncOperations.swift:124` 字段合并：确认 `richMetadata` 作为整体 JSON 片段传递时，新字段与未知键随之往返；补往返测试。

## V2 AVFoundation 提取（`Sources/CharkleCore/Media/`）

- 新增 `VideoTechnicalMetadataExtractor`（`#if canImport(AVFoundation)`，iOS 亦可用）：
  - 容器/MIME：由 UTType 与扩展名推断；文件大小取文件属性。
  - 视频轨：`naturalSize` 应用 `preferredTransform` 得到显示宽高；`nominalFrameRate`；`estimatedDataRate`；`formatDescriptions` 的 `mediaSubType` → 编码标签（`avc1`→`H.264`、`hvc1/hev1`→`HEVC`、`ap4h/apcn/...`→ProRes 等，与 Windows 标签表对齐）；profile、位深、色彩空间（`kCMFormatDescriptionExtension_ColorPrimaries` / `TransferFunction`，映射到 Windows 使用的表示）。
  - 音频轨：编码（`aac `→`AAC` 等）、采样率、声道（`AudioStreamBasicDescription`）、码率。
  - 画质标签：按短边推导（如 `2160p`/`1080p`/`720p`），规则与 Windows 一致。
  - 最后调用 `sanitized()`；整体失败返回 `nil`，不抛错。
- 接入点：导入管线中现有视频 AVFoundation 分析处（`MediaPipeline.swift:947` 附近）、绑定原片路径、释放原片路径（清除）、懒补录（选中/打开无规格的本地视频时由引擎补录并持久化，生成正常同步操作）。网页书签不写视频尺寸到封面尺寸字段。

## V3 检查器规格卡（`Sources/CharkleApp/Views/InspectorView.swift`）

- 新增 `InspectorInfoSection` 成员（如 `.videoSpecs`，标题「视频规格」），纳入现有板块排序/显隐/折叠定制与持久化（新成员默认可见；对已有用户偏好做向后兼容的追加）。
- 行：分辨率 + 画质标签、时长、容器、视频编码（+profile、位深、色彩空间）、帧率、码率（视频/总）、音频（编码、采样率、声道、码率）；缺项省略，全缺则不渲染。格式化复用现有字节/时长格式化工具，码率显示 `Mbps/kbps`。
- 在线书签（无本地原件）：显示「未下载」徽标，尺寸行标明为封面尺寸。
- 仅读取 `asset.richMetadata?.videoMetadata`，不在视图中做 I/O。

## 兼容与回滚

- 线协议仅新增可选字段；旧 macOS/iOS 客户端照旧忽略。新客户端保留未知键后，未来字段也不会再被丢弃。
- 风险：`extraFields` 若实现不当会改变已知字段编码（例如重复键）；以「已知键优先、未知键写回」并用往返测试锁定。回滚：去掉新字段与 `extraFields` 即回到原行为（但会重新暴露丢失问题）。
