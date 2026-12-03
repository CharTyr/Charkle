# macOS 跟进 Windows cef5bd7：视频规格同步保真、本地规格提取与检查器规格卡

## Goal

Windows 在 `cef5bd7`（`dev` 2026-12-01）新增 `richMetadata.videoMetadata`（视频技术规格）并经 `/.charkle/ops/` 同步。macOS 当前解码时丢弃该字段，后续发布完整 `richMetadata` 时还会覆盖远端规格，造成跨端数据丢失。本任务先消除该数据丢失，再让 macOS 本地产出同构规格并在检查器展示，使两端看到一致的视频规格。

## Background

- Swift `RichMetadata`（`Sources/CharkleCore/Contracts/CoreModels.swift:1369` 起）只解码已知键，无 `videoMetadata`，也不保留未知键；Rust `AssetRichMetadata` 有 `video_metadata` 与 `#[serde(flatten)] extra_fields` 无损保留未知键（`windows/crates/charkle-types/src/models/core.rs:1395/1402`）。
- Windows 模型 `VideoTechnicalMetadata`（`core.rs:843`）：`containerFormat`、`mimeType`、`width`、`height`、`durationSeconds`、`fileSizeBytes`、`overallBitrateBps`、`videoCodec`、`videoProfile`、`videoBitrateBps`、`frameRate`、`bitDepth`、`colorSpace`、`audioCodec`、`audioBitrateBps`、`audioSampleRate`、`audioChannels`、`qualityLabel`，全部可选，含 `sanitize()` 规则（`core.rs:882`）。
- Windows 刷新合并：incoming 有 `videoMetadata` 即覆盖（`core.rs:1428`）；释放原片时清除（`windows/crates/charkle-core/src/media/pipeline.rs:2067`）；导入、绑定原片与旧库按需补录（`windows/crates/charkle-core/tests/integration/v151_video_streaming_cover_tests.rs:795`）。
- macOS 现有 AVFoundation 只提取旋转后尺寸、时长、封面帧（`Sources/CharkleCore/Media/MediaPipeline.swift:947`）；检查器仅素材级尺寸/大小/时长（`Sources/CharkleApp/Views/InspectorView.swift:1609`）。
- 同步契约见 `.trellis/spec/cross-platform/index.md:94`；Swift 字段合并见 `Sources/CharkleCore/Sync/SyncOperations.swift:124`。

分工：Core（V1、V2）交 `gpt-6.2-sol` 子代理，须在任务 `12-01-macos-reverse-parity-and-polish` 的 Core 轨完成后开始（同改 `LiveCharkleEngine` / `MediaPipeline`）；界面（V3）由主线程实现。

## Requirements

- **V1 同步保真（P0）**：Swift `RichMetadata` 新增 `videoMetadata: VideoTechnicalMetadata?`（字段、JSON 键名、`sanitize` 规则与 Rust 逐一对齐），并新增未知键无损保留（解码收集未识别键，编码原样写回），对齐 Rust `extra_fields`。刷新合并语义对齐 `merge_refreshed`：incoming 有规格才覆盖，用户编辑字段与未知键保留。
- **V2 本地规格提取（P1）**：用 AVFoundation（`AVAsset` / `AVAssetTrack` / format description）在导入、绑定原片、旧库按需补录时生成同构规格；释放原片时清除；采集失败不影响导入；书签封面尺寸不被视频尺寸覆盖。编码/容器等显示标签与 Windows（`windows/crates/charkle-media/src/video_metadata.rs:1213/1633/1897` 的命名，如 `H.264`、`HEVC`）一致。
- **V3 检查器视频规格卡（P1）**：主界面与 Quick Look 共用的检查器为视频素材显示规格卡（分辨率、时长、编码/profile、码率、帧率、位深、色彩空间、音频编码/码率/采样率/声道、画质标签），缺项不显示；纯在线书签标明「未下载」，并区分封面尺寸与视频尺寸。遵守 `.trellis/spec/macos/native-design-system.md` 检查器分区规范，可被检查器板块显隐/折叠定制管理。

## Acceptance Criteria

- [x] V1：含 `videoMetadata` 与未知键的 Windows 样例 payload 经 Swift 解码再编码后，二者逐字段保留；旧记录（无该字段）照常解码；`merge` 后用户字段不被覆盖（单元测试，样例取自 Windows 测试或按 Rust 序列化手写）。
- [x] V2：对测试用 MP4/MOV 样本（测试内生成）提取出非空规格且 `sanitize` 规则生效；采集失败时导入仍成功；释放原片后规格清除；按需补录对无规格的旧视频生效（单元测试）。
- [x] V3：选中有规格的视频时检查器显示规格卡且与 payload 一致；无规格时不显示空卡；在线书签显示「未下载」。
- [x] 全局：`swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build` 全部通过；iOS 共享 `CharkleCore` 仍可编译；`/.charkle/` 线协议仅新增可选字段，对旧客户端向后兼容；不改 `windows/`、`ios/`、`android/`、`web/`。

## Out of Scope

- 在线视频高清解析（B 站账号会话 DASH、YouTube 多档与 watch HTML、抖音多档、Vimeo/Dailymotion 原生候选）。
- 播放器画质切换、切档续播、快捷键扩展、登录后重解析。
- 仅 DASH 分离轨资源的零下载播放（AVFoundation 不支持 MPD，需兼容层或桥接）。
- 检查器按「当前播放流/附件」实时匹配规格（依赖上述在线解析）。
