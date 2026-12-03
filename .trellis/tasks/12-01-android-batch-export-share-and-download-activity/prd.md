# PRD — Android 批量原文件分享、严格原件解析与下载活动面板

> **目标平台** Android · **优先级** P1 · **基线** `dev`
>
> [跨端批量导出规范](../../../docs/BATCH_ORIGINAL_EXPORT_SYNC_SPEC.md) · [可读原文件规范](../../../docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md) · [Android 工程约束](../../spec/android/index.md) · [Android 设计规范](../../spec/android/m3-expressive-design-system.md) · [共享线协议](../../spec/cross-platform/index.md)

## 1. 目标

对齐 macOS `56316de` 的原文件批量导出与可观测下载体验：修复 Android 在云端原件下载失败时回退为缩略图发出的缺陷，补齐画廊多选无上限批量分享（主版顺序去重、并发拉取云端原件、可读文件名与 `ClipData` 临时读授权），并提供 Material 3 Expressive 底部下载活动卡片展示实时字节进度、速率、取消、失败重试与画廊定位。

## 2. 需求

| 项目 | 验收范围 |
| --- | --- |
| 复用 Rust Core 与 UniFFI 桥接（规范 §1、§4） | 复用 `charkle-core` 的主版顺序去重、`OriginalExport::resolve`、`OriginalCacheLease`、单事务批量 `touch_originals` 及多消费者单飞下载进度与取消接口，在 `android/rust/charkle-android-ffi/src/lib.rs` 以非阻塞异步/事件接口暴露给 Kotlin（严禁修改 `windows/Cargo.toml` 成员列表）。 |
| 修复严格原件解析（§1.1、§4） | 拆分 `CharkleAppStore.kt:968` 的 `resolveOriginalFile`，提供严格只返回经核验真实原件的 `resolveStrictOriginalFile`（移除第 984 行 `mediaPathCache.originalOrThumbPath` 缩略图回退），将详情分享（`AssetDetailScreen.kt:374`）、用其他应用打开（`:808`）、文档工作室（`DocumentVersionStudio.kt:344`）与历史版本行（`VersionHistorySection.kt:492`）全部切至严格原件解析。保留应用内纯视觉展示的缩略图兜底。 |
| 画廊多选批量分享与权限传递（§1.2、§2.2、§4） | 在 `AdaptiveRootShell.kt` 的 `M3MultiSelectConnectedToolbar`（手机/平板悬浮底栏）与 `M3MultiSelectSupportingPane`（平板右侧多选面板）新增无数量上限的 `分享` 动作，与详情单项分享共用管线：主版顺序去重 → 申请并保持 5 分钟 `OriginalCacheLease` → 已缓存项单事务批量 touch → 缺失云端项 4 并发下载 → 通过 `FileProvider`（`Originals/<UUID>/<storageFileName>`）生成保留真实原文件名的 `content://` URI。单项发 `ACTION_SEND`，多项发 `ACTION_SEND_MULTIPLE` + 含全部 URI 的 `ClipData` + `FLAG_GRANT_READ_URI_PERMISSION`。按 §2.2 精确展示部分失败与全部失败警示文案。 |
| M3 下载活动浮层与分屏拖出保护（§2.1、§2.3、§4） | 在主壳层与详情页底部挂载 M3 Expressive 下载活动卡片（最大宽度 `440.dp`，自动避让多选浮动坞、底部 4 栏胶囊与系统导航栏），支持来源（`分享到其他应用` / `用其他应用打开`）、字节或项数进度、速率与纯中文预计剩余时长、并发文件名、整行可展开 `下载明细`、`取消`，以及失败后的 `重试失败项` 与 `在画廊中选中失败项`。平板/折叠屏支持跨窗口拖出时，严禁为云端未缓存项塞入缩略图 URI。 |

## 3. 平台决策与待定项

- 与 [`12-01-android-readable-originals-edit-sync-import-mode`](../12-01-android-readable-originals-edit-sync-import-mode/prd.md) 协同推进：一旦 Rust Core 切换至 `Originals/<UUID>/<storageFileName>`，`res/xml/file_paths.xml` 现有的 `charkle_library`（`Charkle/`）路径即可直接向外部应用暴露可读原文件名，无需额外拷贝重命名副本。
- 核查配置旋转、切后台与返回前台期间下载协调器状态（置于 `CharkleAppStore` 作用域）与 5 分钟 `OriginalCacheLease` 定时释放的稳定性。
- 多选同时包含纯在线网页书签（无绑定视频文件）与实体文件素材时：全为纯在线书签则合并分享换行分隔标题+链接文本；含实体文件素材时导出全部就绪原件并按 §2.2 报告失败项。

## 4. 验收清单

- [ ] 通过跨端规范 §5.1 的共享 Rust Core 测试与 §5.3 的严格原件解析（断网零缩略图回退）、多选批量分享、`ClipData` 授权及活动面板状态单测。
- [ ] 真机/模拟器验证选中含云端原件的多项素材点击「分享」，底部活动卡片实时显示字节进度、速率与中文剩余时间且不遮挡多选底栏，接收应用拿到的文件名与 SHA-256 与库内原件一致。
- [ ] 验证取消下载、`重试失败项`、`在画廊中选中失败项` 以及「用其他应用打开」云端原件的完整闭环。
- [ ] 跑通 `./android/scripts/verify-android.sh`（Rust FFI 单测、UniFFI 绑定、`:app:assembleDebug`、`:app:testDebugUnitTest`）全绿。

## 5. 范围外

Windows UI、Apple/Web 改造，以及 `/.charkle/` 远端同步协议变更。
