# 技术设计 — Windows 连接（索引）式本地素材导入与仅云同步上传

完整技术架构、数据结构、逐文件行号锚点与防坑细则详见权威规范：
- [`docs/LINKED_ORIGINAL_IMPORT_SYNC_SPEC.md`](../../../docs/LINKED_ORIGINAL_IMPORT_SYNC_SPEC.md)

## 关键架构决策摘要

1. **`stored_original` vs `cached_original` 强隔离**：
   - 所有只读链路（`protocol.rs` 流式媒体、拖出、剪贴板拷贝、`reveal_in_explorer`、文档对比、云上传）统一走 `cached_original(&asset)`（库内无副本时回退解析连接路径）。
   - 所有破坏性/变更性链路（`install_original`、`rename_cached_original`、`cache_stats_and_evict`、`remove_files`）严格限定在 `Originals/` 目录内（`stored_original` + 目录前缀包含校验），从物理边界上杜绝误删用户源目录文件。
2. **NTFS/ReFS `FILE_ID_128` 同卷移位自愈 + `$Recycle.Bin` 拦截**：
   - 在 `<DataDir>/LinkedOriginals/<UPPERCASE_UUID>.json` 保存去除 `\\?\` 的规范化路径及可选 `(volume_root, volume_serial, file_id_128)`；原路径缺失时通过 `OpenFileById` + `GetFinalPathNameByHandleW` 寻回并回写 SQLite，同时强制拦截路径组件含 `$Recycle.Bin` / `RECYCLER` 的已回收文件。
3. **不阻塞外置盘安全弹出**：
   - 不对外部目录开启 `ReadDirectoryChangesW`；通过外部应用打开记录 + 主窗口 `Focused(true)` 按需触发 `refresh_original_after_external_edit`（且保存连接描述符时不打 `recent_internal_writes` 15 秒戳）。
4. **跨模式云同步补传与摘要一致性**：
   - `LocalOnly` 下跳过连接原件物理拷贝；`is_cloud_backed == true` 时额外扫描未绑定当前云后端的连接素材上传原件，并在 `bind_uploaded_asset` 中同步实时 `(sha256, bytes)`，保证其他设备下载原件时哈希校验一致。
