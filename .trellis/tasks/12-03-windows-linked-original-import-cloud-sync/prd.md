# PRD — Windows 连接（索引）式本地素材导入与仅云同步上传对齐

> **目标平台** Windows · **优先级** P1 · **基线** `dev`（对齐 macOS 提交 `bd03982`）
>
> [跨端实现规范 §5.1](../../../docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md) · [Windows 工程约束](../../spec/windows/index.md) · [Windows 设计规范](../../spec/windows/fluent2-design-system.md) · [共享线协议](../../spec/cross-platform/index.md)

## 1. 目标

在 Windows 桌面端与 `windows/crates/charkle-core` 对齐 macOS 的连接（索引）式本地素材导入（`LocalImportMode::Link` / `连接`）：
1. 本地连接导入单文件或目录时不移动、不复制源文件到 `Originals/`，直接读取源目录字节计算哈希、提取元数据并生成缩略图。
2. 非云同步模式（如 `LocalOnly` 本地文件夹扫描）下不将连接原件拷贝出源目录，素材原件仅保留在其自身原本存放的目录。
3. 启用云同步后端（Google Drive / iCloud Drive / WebDAV，`is_cloud_backed == true`）时，自动从源路径读取原件上传至云端并绑定 `drive_file_id`（同步最新摘要），且 `linked_original_path` 严格排除在 `/.charkle/ops/*.jsonl` 同步流水之外。

## 2. 验收清单

- [ ] `charkle-core` 拆分 `stored_original`（严格限定于 `Originals/`，供写入/改名/淘汰/删除操作）与 `cached_original`（回退解析连接源路径，剔除回收站路径），保证缓存淘汰与彻底删除永不破坏用户源目录文件；保持 `android/rust/charkle-android-ffi` 编译与行为兼容。
- [ ] `LocalImportMode` 支持 `ask | copy | move | link`；OLE 拖放键位对齐 `Ctrl` 复制、`Shift` 移动、`Ctrl+Shift` 连接；支持主窗口「粘贴并连接」命令；询问弹窗对只读卷仅禁用「移动」而允许「连接」。
- [ ] 资源管理器定位优先打开用户源目录原文件；检查器「原文件」展示 `已连接` / `云端（原路径未就绪）` / `原文件未找到`，改标题不触发源目录改名弹窗；窗口回前台时按需复核已外开或选中的连接原件。
- [ ] 通过 Rust 单元/集成测试与前端 Vitest 门禁，验证 `LocalOnly` 零外拷、云同步携带原件与 `ops/*.jsonl` 零本机路径泄露。
