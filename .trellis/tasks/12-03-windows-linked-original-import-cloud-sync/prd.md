# PRD — Windows 连接（索引）式本地素材导入与仅云同步上传对齐

> **目标平台** Windows · **优先级** P1 · **基线** `dev`（对齐 macOS 提交 `bd03982`）
>
> **完整实施规范（含逐文件行号锚点与防坑清单）**：[连接（索引）式本地素材导入跨端规范](../../../docs/LINKED_ORIGINAL_IMPORT_SYNC_SPEC.md)
>
> **关联文档**：[可读原文件与本地导入规范 §5.1](../../../docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md) · [Windows 工程约束](../../spec/windows/index.md) · [Windows 设计规范](../../spec/windows/fluent2-design-system.md) · [共享线协议](../../spec/cross-platform/index.md)

## 1. 目标

在 Windows 桌面端与共用 Rust Core（`windows/crates/charkle-types` + `windows/crates/charkle-core`）完整对齐 macOS 的**连接（索引）式本地素材导入**（`LocalImportMode::Link` / `连接`）：

1. **零复制、零移动入库**：以「连接」模式导入本地单文件或嵌套文件夹时，直接读取源目录文件计算哈希、提取元数据并生成缩略图，绝不向 `<DataDir>/Originals/` 复制原件，也绝不移动或回收源目录中的原文件。
2. **非云同步模式下原件只留在源目录**：未开启同步或处于 `DriveTransportMode::LocalOnly`（本地文件夹扫描）时，物理投影跳过仅具连接原件的素材，确保原件只保留在其原本存放的目录。
3. **仅在云同步时携带原件**：启用云端同步后端（Google Drive Direct / Mount、iCloud Drive、WebDAV，`config.mode.is_cloud_backed() == true`）时，自动扫描未绑定云端文件 ID 的连接素材并直接从源目录读取原件上传（首次上传同步最新摘要），源端 Windows 仍不在 `Originals/` 落地冗余副本，且 `linkedOriginalPath` 严禁写入 `/.charkle/ops/*.jsonl`。

## 2. 需求矩阵

| 模块 | 验收范围 |
| :--- | :--- |
| **模型与线协议隔离（规范 §2.1）** | `CaptureInput::LinkedFilePath`、`AssetRecord::linked_original_path`（入库时保持 `is_local_original_cached = true`）、`LocalImportMode::Link`；在 `charkle-types/src/models/sync.rs:1168` 将 `"linkedOriginalPath"` 列入同步排除字段，并在 `save_asset_locally` 中保留本机连接路径；保持 `android/rust/charkle-android-ffi` 编译畅通。 |
| **读写边界与 NTFS 自愈（规范 §2.2）** | `pipeline.rs` 拆分 `stored_original`（仅限 `Originals/`，供写入/改名/淘汰/彻底删除使用）与 `cached_original`（回退解析 `<DataDir>/LinkedOriginals/<UUID>.json`）；Windows 下利用卷序列号 + 128-bit File ID（`OpenFileById`）实现同卷改名/移动自愈，剔除 `$Recycle.Bin` 路径，且 `save_linked_original` 不打 `recent_internal_writes` 戳。 |
| **候选筛选与云同步门控（规范 §2.3–§2.4）** | `linkable_sources` 允许只读文件与指向保护根外的符号链接，排除保护根及其祖先目录与 `.pur`/`.eaglepack`/`.library`；`upload_physical` 与 `sync_secondary_backend` 在 `!is_cloud_backed` 时跳过连接原件，在 `is_cloud_backed` 时补传未绑定连接原件（退出 `try_fast_path_no_op` 快速短路并在绑定时同步最新哈希）。 |
| **Win32 OLE、Tauri 与外改刷新（规范 §3.1–§3.2）** | OLE `IDropTarget` 键位映射 `Ctrl` 复制、`Shift` 移动、`Ctrl+Shift` 连接（严禁返回 `DROPEFFECT_MOVE`）；`reveal_in_explorer` 直达用户源目录原文件；外部打开或选中连接素材且窗口重新获焦（`WindowEvent::Focused(true)`）时静默复核，绝不常驻占用外部卷句柄阻塞 U 盘弹出。 |
| **Fluent 2 界面与快捷键（规范 §3.3）** | 设置面板与首次引导提供 `每次询问 / 复制 / 移动 / 连接` 四档（副标题用全角分号 `；`）；`LocalImportAskModal` 提供四按钮（只读源仅禁用「移动」而启用「连接」）及「记住我的选择」；新增 `Ctrl+Shift+Alt+V`「粘贴并连接」；检查器展示 `已连接` 状态且改标题不弹源目录改名框。 |

## 3. 验收门禁

- [ ] 通过 [连接导入跨端规范 §4](../../../docs/LINKED_ORIGINAL_IMPORT_SYNC_SPEC.md#4-必须通过的-windows-端验收测试清单) 全部 Rust 集成测试与前端 Vitest 用例。
- [ ] 零警告通过 `cargo fmt --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace`、`npm --prefix windows/ui run typecheck`、`npm --prefix windows/ui test` 及 `charkle-android-ffi` 编译验证。
