# PRD — Windows 批量原文件导出、云端单次拖出与下载活动面板

> **目标平台** Windows · **优先级** P1 · **基线** `dev`
>
> [跨端批量导出规范](../../../docs/BATCH_ORIGINAL_EXPORT_SYNC_SPEC.md) · [可读原文件规范](../../../docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md) · [Windows 工程约束](../../spec/windows/index.md) · [Windows 设计规范](../../spec/windows/fluent2-design-system.md) · [共享线协议](../../spec/cross-platform/index.md)

## 1. 目标

对齐 macOS `56316de` 的批量原文件导出体验：画廊与顶边货架多选拖出、全入口 `Ctrl+C`/`Ctrl+X` 均无数量上限且严格按版本堆叠主版去重，彻底消除把 `Preview1400`/`Grid520` 缩略图冒充云端原件导出的缺陷；支持单次拖动将云端原件交付给资源管理器与仅支持 `CF_HDROP` 的桌面应用，并通过统一底部下载活动面板提供清晰的字节进度、速率、取消与失败重试能力。共用 Rust Core 改动同时支撑 Android。

## 2. 需求

| 项目 | 验收范围 |
| --- | --- |
| 共用 Rust Core（规范 §1） | 在 `windows/crates/charkle-core` 实现主版顺序去重（`exact_version` 可选）、有界并发 `OriginalExport::resolve`（默认并发 4）、不覆盖同名文件的排他落盘（`名称 2.ext`）、内存 `OriginalCacheLease` 防驱逐租约、单事务批量 `touch_originals`，以及 `original_path_or_download` 的多消费者单飞复用、按消费者独立取消与 `DirectApi`/`WebDAV` 100ms 节流单调字节进度（兼容 `200`/`206`）。保持零 Win32/Tauri 依赖。 |
| 单次拖出云端原件（§1.1、§3.1） | 移除 `windows/src-tauri/src/commands/native.rs` `start_outbound_drag` 的缩略图回退并补齐主版去重与 60 秒延展租约。全本机命中保留现有 `SHCreateShellItemArrayFromIDLists` 极速路径；含云端未缓存项时在拖动开始即启动后台预下载，并提供复合 OLE `IDataObject`：优先 `CFSTR_FILEDESCRIPTORW` + `CFSTR_FILECONTENTS`（`TYMED_ISTREAM`）+ `IDataObjectAsyncCapability` 让资源管理器在后台线程拉流并展示系统进度框，同时提供悬停零等待（`is_primary_mouse_down()` 为真时不阻塞）、松手后共享 45 秒截止时间并以安全 STA 消息泵等待完成的延迟 `CF_HDROP`。保持内部拖放去重与 `Alt+Tab` / 货架不抢焦点不变量。 |
| `Ctrl+C` / `Ctrl+X` 并发准备与回执（§1.2、§2.2） | 改造 `copy_assets_to_clipboard` 及剪切文件解析：本机原件走单事务批量 touch 快速路径，云端缺失项经下载协调器并发拉取；新请求取消旧请求，写剪贴板前校验请求代号与 `GetClipboardSequenceNumber()`；剪贴板占用期间持有 `OriginalCacheLease`；全部失败时保留原有剪贴板。统一画廊、紧凑视图、胶片条、环形视图、检查器、Jump Anywhere、情绪板与顶边货架的提示文案（`已拷贝 N 项素材到剪贴板` / 部分失败 / 全部失败）。 |
| 下载活动面板与诊断日志（§2.1、§2.3） | 在主窗口底部挂载 Fluent 2 下载活动卡片（自动避让底部多选批处理栏，遵循 `prefers-reduced-motion` 与 `solidFallback`），展示来源（`拖出到其他应用` / `拷贝到剪贴板` / `剪切到剪贴板`）、字节或项数进度、实时速率与纯中文剩余时长、并发文件进度、整行可展开 `下载明细`、`取消`，以及失败后的 `重试失败项` 与 `在画廊中选中失败项`；主窗口隐藏时联动 `TopEdgeDropShelf.tsx` 简短进度提示。输出 `OriginalDownload` 诊断日志。 |

## 3. 平台决策与待定项

- 建议与 [`12-01-windows-readable-originals-edit-sync-import-mode`](../12-01-windows-readable-originals-edit-sync-import-mode/prd.md) 协同或紧接落地，确保导出的本机文件路径与虚拟文件描述符均直接使用可读原文件名（`Originals/<UUID>/<storageFileName>`）。
- Win32 UI STA 线程在松手阶段等待延迟 `CF_HDROP` 时，必须使用受控消息泵（`MsgWaitForMultipleObjectsEx` 处理跨线程 COM/绘制/定时器消息，过滤新键鼠输入并设 `is_pumping` 重入守卫），验证等待期间 WebView2 活动面板帧率流畅且不会触发嵌套拖放。
- 验证资源管理器在取消虚拟文件复制与目标目录存在同名文件时的 `IStream::Read` 返回码映射（取消返回 `ERROR_CANCELLED`，下载失败返回 `STG_E_READFAULT`），确认不会残留 0 字节文件。

## 4. 验收清单

- [ ] 通过跨端规范 §5.1 的全部 Rust Core 集成测试，且 `android/rust/charkle-android-ffi` 编译不受影响。
- [ ] 通过跨端规范 §5.2 的 OLE 复合 `IDataObject`（悬停零阻塞、松手受控等待、45 秒共享超时、零缩略图回退）与剪贴板竞态/回执测试。
- [ ] Windows 真机验证 75+ 项含云端原件拖入资源管理器、拖入仅支持 `CF_HDROP` 的外部窗口、全选 `Ctrl+C` 粘贴到资源管理器，以及极简模式下从顶边货架拖出，核对导出文件 SHA-256 与 `content_hash` 一致。
- [ ] 跑通 `pwsh -NoProfile -ExecutionPolicy Bypass -File windows/scripts/verify-windows.ps1` 零警告全绿。

## 5. 范围外

Android UI、Apple/Web 改造，以及 `/.charkle/` 远端同步协议变更。
