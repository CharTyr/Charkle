# 连接（索引）式本地素材导入与仅云同步上传跨端规范（macOS → Windows / Rust Core）

> **参考实现**：macOS 与 `CharkleCore` 已在 `dev` 分支 `bd03982` 落地并通过全量 521 项测试。下文 Swift 行号以 `bd03982` 为准；Windows 代码锚点对应当前 `dev` 分支的 `windows/crates/`、`windows/src-tauri/` 与 `windows/ui/`。
>
> **前置规范**：本规范建立在 [可读原文件、外部编辑与本地导入跨端同步规范](ORIGINALS_AND_IMPORT_SYNC_SPEC.md) 与 [批量原文件导出、云端单次交付与下载活动跨端同步规范](BATCH_ORIGINAL_EXPORT_SYNC_SPEC.md) 之上，**不新增任何上云线协议字段**（`linkedOriginalPath` 严格隔离在本机，永不写入 `/.charkle/ops/*.jsonl`）。

---

## 1. 核心产品语义与四大不变量

在原有本地文件导入「每次询问 / 复制 / 移动」基础上，桌面端新增第 4 档**「连接」（`LocalImportMode::Link` / `"link"`）**——即不移动原件、不复制原件的原地索引式导入：

1. **导入期零复制、零移动**：
   - 以「连接」方式导入本地单文件或嵌套文件夹时，引擎直接从素材自身原本所在的源目录读取字节计算 SHA-256 / MD5、提取尺寸/色彩/EXIF/文档/视频技术元数据，并在 `<LibraryDataDir>/Thumbnails/` 生成缩略图。
   - **绝不**向 `<LibraryDataDir>/Originals/<UUID>/` 拷贝原文件，**绝不**写入临时原件副本，也**绝不**移动或回收用户源目录中的原文件。
2. **非云同步模式下原件只留在源目录**：
   - 未开启同步，或处于仅本地文件夹扫描模式（`DriveTransportMode::LocalOnly`，`!config.mode.is_cloud_backed()`）时，物理投影（`upload_physical` 与副后端镜像 `sync_secondary_backend`）**跳过**所有仅具连接原件的素材（`asset.is_linked_original() && !media.has_stored_original(&asset)`）。
   - 素材原件始终只保留在其自身原本存放的目录，不会向本地库同步目录额外复制一份原件。
3. **仅在云同步时携带原件上传**：
   - 当启用任意云同步后端（`config.mode.is_cloud_backed() == true`：Google Drive Direct / Mount、iCloud Drive、WebDAV）执行同步时，同步引擎自动将连接素材的原件字节直接从其源目录读取并上传至云端，绑定 `drive_file_id`（即使此前在未启用云同步或 `LocalOnly` 模式下已经排空过 `sync_ops` 队列，也能自动扫描补传所有未绑定云端文件 ID 的连接素材）。
   - 上传完成后，源端桌面设备依然**不在** `<LibraryDataDir>/Originals/` 落地冗余副本；其他同步设备（另一台 Windows / Mac / iOS / Android）按既有云端素材流程拉取元数据与缩略图，并在预览/导出时从云端按需下载原件。
4. **用户源目录文件零破坏红线**：
   - 连接原件属于用户自有目录资产，所有写/改/淘汰/删除路径（`install_original`、`rename_cached_original`、`remove_original_entry`、`remove_files`、`cache_stats_and_evict`、`permanently_delete_assets`）**只能**操作严格位于 `<LibraryDataDir>/Originals/` 内部的库管副本（`stored_original`），在任何情况下都严禁修改、重命名、移动到回收站或删除用户的外部源文件。

---

## 2. 共用 Rust Core 设计与改造规范（`charkle-types` + `charkle-core`）

> **Android UniFFI 兼容提醒**：`windows/crates/charkle-types` 与 `windows/crates/charkle-core` 同时被 `android/rust/charkle-android-ffi` 消费。扩展枚举（`LocalImportMode::Link`、`CaptureInput::LinkedFilePath`）与结构体字段（`AssetRecord::linked_original_path`）时，保持零 Win32/Tauri 硬依赖（Win32 文件 ID 解析通过 `#[cfg(windows)]` 条件编译隔离，非 Windows 平台走纯路径解析），并同步补齐 `charkle-android-ffi` 中可能存在的 `match` 分支（移动端 UI 不暴露 `Link` 选项）。

### 2.1 模型、枚举与线协议隐私隔离（`windows/crates/charkle-types/`）

1. **`CaptureInput::LinkedFilePath(PathBuf)`**（`windows/crates/charkle-types/src/models/media.rs:16`，对齐 `Sources/CharkleCore/Contracts/MediaModels.swift:12`）：
   - 在 `CaptureInput` 新增 `LinkedFilePath(PathBuf)` 变体，显式区分「复制入库 `FilePath(PathBuf)`」与「原地连接入库 `LinkedFilePath(PathBuf)`」。
2. **`AssetRecord::linked_original_path`**（`windows/crates/charkle-types/src/models/core.rs:1652`，对齐 `Sources/CharkleCore/Contracts/CoreModels.swift:1682`）：
   ```rust
   #[serde(default, skip_serializing_if = "Option::is_none")]
   pub linked_original_path: Option<String>,
   ```
   - 新增辅助方法：
     ```rust
     pub fn is_linked_original(&self) -> bool {
         self.linked_original_path
             .as_deref()
             .is_some_and(|p| !p.trim().is_empty())
     }
     ```
   - **关于 `is_local_original_cached` 的全局契约**：连接导入成功且源路径可读时，`is_local_original_cached` **必须设为 `true`**（与 macOS `MediaPipeline.swift:1112` 一致）。原因：`is_local_original_cached` 在全端表示「本机可直接读取原件而无需从云端下载」（控制本地 EXIF/视频技术元数据水合、画廊离线标识、`charkle-media://` 原件直读等）；区分「库内副本」与「外部连接原件」统一使用 `asset.is_linked_original()` 与 `media.has_stored_original(&asset)`。
3. **`LocalImportMode::Link`**（`windows/crates/charkle-types/src/models/core.rs:2581`，对齐 `LocalImportTransfer.swift:4`）：
   - 新增 `Link` 变体：
     - `parse_lossy("link") => Self::Link`
     - `raw_value() => "link"`
     - `localized_title() => "连接"`
4. **严禁本机路径上云（`windows/crates/charkle-types/src/models/sync.rs:1168` + `library_db.rs`）**：
   - 在 `AssetChanges` 排除字段列表（紧邻 `"isLocalOriginalCached"`）加入 **`"linkedOriginalPath"`**。
   - 在 `LibraryDatabase::save_asset_locally`（`windows/crates/charkle-core/src/db/library_db.rs`）中，与 `is_local_original_cached`、`drive_file_id` 一并保留本机已有的 `linked_original_path`，确保远端增量 HLC 合并或属性编辑永远不会抹掉本机的 `linked_original_path`，且生成的 `/.charkle/ops/*.jsonl` 绝对不含任何本机磁盘路径。

### 2.2 `stored_original` 与 `cached_original` 职责拆分及 NTFS 文件标识自愈（`pipeline.rs`）

参照 `Sources/CharkleCore/Media/MediaPipeline.swift:580-925`，在 `windows/crates/charkle-core/src/media/pipeline.rs` 做严格读写隔离：

1. **拆分两套查询入口**：
   - `pub fn stored_original(&self, asset: &AssetRecord) -> Option<PathBuf>` 与 `pub fn has_stored_original(&self, asset: &AssetRecord) -> bool`：**仅**在 `<DataDir>/Originals/<UUID>/`（及旧版平铺 `Originals/<UUID>.<ext>`）内部查找库管原件。
   - `pub fn cached_original(&self, asset: &AssetRecord) -> Option<PathBuf>`：优先返回 `self.stored_original(asset)`；为 `None` 时回退调用 `self.resolved_linked_original(asset)`。
   - 效果：全工程所有只读消费点（`protocol.rs:679`/`:818` 的 `charkle-media://` 流式原件服务、`commands/native.rs:109` 拖出、`original_downloads.rs:1447` 剪贴板拷贝、`commands/media.rs:164` 资源管理器定位、文档差异对比、智能联系表、云端上传）**零侵入自动支持连接原件**！
2. **本机连接描述符与同卷移动/改名自愈（`<DataDir>/LinkedOriginals/<UPPERCASE_UUID>.json`）**：
   - 新增目录 `self.linked_originals = directory.join("LinkedOriginals")`。
   - 描述符结构 `LinkedOriginalDescriptor`：
     ```rust
     #[derive(Debug, Clone, Serialize, Deserialize)]
     #[serde(rename_all = "camelCase")]
     pub struct LinkedOriginalDescriptor {
         pub path: String,
         /// Windows NTFS/ReFS 卷序列号 + 128-bit File ID，用于源文件同卷改名或移动后的免扫描寻回
         #[serde(default, skip_serializing_if = "Option::is_none")]
         pub volume_serial: Option<u64>,
         #[serde(default, skip_serializing_if = "Option::is_none")]
         pub file_id_128: Option<[u8; 16]>,
         /// 盘符挂载根（如 `"D:\\"`），供 `OpenFileById` 打开卷句柄
         #[serde(default, skip_serializing_if = "Option::is_none")]
         pub volume_root: Option<String>,
     }
     ```
   - **解析顺序与 2 秒内存缓存**：
     1. 命中 2 秒 TTL 内存解析缓存且目标仍是常规文件且不在回收站 -> 直接返回。
     2. 检查 `descriptor.path`（若无描述符则回退 `asset.linked_original_path`）是否为可用常规文件 -> 命中则缓存并返回。
     3. `#[cfg(windows)]` 若原路径缺失（用户改名或移到了同盘其他文件夹），且记录了 `volume_root` + `file_id_128`，打开卷根句柄调用 Win32 `OpenFileById` + `GetFinalPathNameByHandleW(VOLUME_NAME_DOS)` 解析新路径（剥离 `\\?\` 前缀）；验证其 `volume_serial` 一致、为常规文件且**不在回收站**后，原子回写更新 `LinkedOriginals/<UUID>.json`，并在 `LiveCharkleEngine::original_path_or_download` 中静默回写更新 SQLite `AssetRecord.linked_original_path`（与 macOS APFS 书签自愈完全对等；FAT32/exFAT/SMB 网络盘不支持 `OpenFileById` 时平滑降级为纯路径查找，绝不报错）。
   - **回收站路径剔除（必做防坑）**：
     - 用户在资源管理器删除源文件后，文件在未清空前实际被移入同卷 `$Recycle.Bin\<SID>\$Rxxxx.ext`，此时 `OpenFileById` 依然能按 File ID 打开它！
     - `is_usable_linked_file(path)` **必须**检查路径任意组件（忽略大小写）不包含 `"$Recycle.Bin"`、`"RECYCLER"`、`".Trash"`、`".Trashes"`，一旦命中立即判定为原文件不可用（返回 `None`）。
   - **严禁打 `recent_internal_writes` 戳（必做防坑）**：
     - `save_linked_original` 只写 `<DataDir>/LinkedOriginals/<UUID>.json`，并未写用户的外部源文件，**严禁**调用 `recent_internal_writes.stamp(id)`；否则用户连接导入后 15 秒内在外部软件修改保存该文件会被 `refresh_original_after_external_edit` 误判为内部自写而忽略！
   - **路径规范化**：保存 `linked_original_path` 时剥离 `std::fs::canonicalize` 产生的 `\\?\`（`\\?\UNC\server\share` 还原为 `\\server\share`，普通盘符路径还原为 `D:\Folder\file.png`；仅当路径长度 `>= 256` 字符时保留扩展前缀），保证 UI 展示、外部程序 `ShellExecuteExW` 与 `explorer.exe /select` 100% 兼容。
3. **写/改/淘汰/删除路径严格限定 `stored_original`**：
   - `original_entries()` 与 `CacheStats`（`cached_original_count` / `originals_bytes`）：只统计 `Originals/` 目录下的库管文件，连接原件不计入临时缓存容量预算。
   - `cache_stats_and_evict_with_report`：只枚举和驱逐 `Originals/` 内部文件；增加 `is_inside_originals_dir(path)` 路径前缀守卫，任何不在 `Originals/` 下的路径直接拒绝删除。
   - `install_original` / `rename_cached_original`：仅替换/重命名 `stored_original`，绝不触碰外部连接文件。
   - `remove_files(id)`（资产彻底删除时调用）：仅清理 `Originals/<UUID>/`、缩略图、剪辑缩略图及 **`LinkedOriginals/<UUID>.json`** 描述符文件，**绝对不删除**外部源目录中的原文件。
   - `ensure_alpha_thumbnail_if_needed`（`pipeline.rs:314`）：通过 `self.cached_original(asset)` 读取，天然支持连接透明 PNG/SVG 的暗色底安全侧车生成。
4. **零复制连接入库与目录递归（`pipeline.rs` + `engine.rs`）**：
   - `MediaPipeline::ingest(CaptureInput::LinkedFilePath(source))`：直接对 `source` 计算哈希与渲染缩略图/文档摘要，不拷贝到 `Staging/` 或 `Originals/`，调用 `save_linked_original` 写入描述符，返回 `AssetRecord { is_local_original_cached: true, linked_original_path: Some(clean_path), .. }`。
   - `LiveCharkleEngine` 目录展开：当输入为 `CaptureInput::LinkedFilePath(dir)` 且 `dir` 为普通文件夹（非 `.pur` / `.eaglepack` / `.library`）时，在库内创建镜像 `FolderRecord` 层级，并将子文件递归展开为 `CaptureInput::LinkedFilePath(child)`。
   - `LiveCharkleEngine::original_path_or_download(asset_id)`：
     1. 先查 `media.cached_original(&asset)`（若连接文件路径发生了同卷移动自愈，回写 SQLite `linked_original_path` 并直接返回）。
     2. 若本机原路径不可用（如移动硬盘未插入）但 `asset.drive_file_id.is_some()`，回退走云端下载落盘到 `Originals/<UUID>/`。
     3. 若既未上云且原路径缺失，返回明确中文错误：`"连接的原文件不可用，请确认原存放目录或外置磁盘已就绪。"`

### 2.3 本地导入候选筛选（`local_import_transfer.rs`）

在 `windows/crates/charkle-core/src/import/local_import_transfer.rs`（对齐 `LocalImportTransfer.swift:41-95`）新增：

1. **`LocalImportTransfer::linkable_sources(paths: &[PathBuf], protected_roots: &[PathBuf]) -> Vec<PathBuf>`**：
   - 与 `movable_sources` 的**核心区别**：
     - **不要求源文件可写/可删除**（只读属性文件、只读共享盘/NAS 盘符、光盘镜像中的文件**允许**连接导入，`movable_sources` 则排除它们）；
     - **允许指向保护根外部合法目标的符号链接/目录联接点**（解析最终目标路径后校验不在 `protected_roots` 内且不包含任何 `protected_roots` 祖先目录）。
   - 同样**排除**：位于 `protected_roots` 内或包含 `protected_roots` 的祖先目录（如应用数据目录、临时目录、缓存目录、当前已配置的本地同步库目录 / iCloud 同步目录 / 挂载目录）、`.pur` 场景文件、`.eaglepack` / `.library` 素材包及特殊 package 目录（这些归档包在连接模式下自动回退为常规解压复制导入）。
2. **`LocalImportTransfer::resolve_mode` 扩展**：
   - 支持 `(preference, surface, override_mode, has_movable, has_linkable)`：
     - `Copy` -> `Some(Copy)`
     - `Move` -> `if has_movable { Some(Move) } else { Some(Copy) }`
     - `Link` -> `if has_linkable { Some(Link) } else { Some(Copy) }`
     - `Ask` -> `if surface == MainWindow && (has_movable || has_linkable) { None /* 弹窗询问 */ } else { Some(Copy) }`

### 2.4 同步引擎：仅云同步上传连接原件（`windows/crates/charkle-core/src/sync/engine.rs`）

参照 `Sources/CharkleCore/Sync/DriveSyncEngine.swift:402-415`、`:792-795`、`:1181-1184`、`:3670-3760`、`:3945-4085`：

1. **`LocalOnly` 跳过连接原件物理写出**：
   - 在主后端 `upload_physical`（`sync/engine.rs:3930`）与副后端 `sync_secondary_backend`（`sync/engine.rs:1179`）传入 `is_cloud_backed: config.mode.is_cloud_backed()`。
   - 遍历资产时若 `!is_cloud_backed && asset.is_linked_original() && !self.media.has_stored_original(&asset)`，直接 `continue` 跳过物理文件拷贝，确保 `LocalOnly` 扫描绝不把原件拷出源目录。
2. **`is_cloud_backed == true` 时补传历史未绑定连接素材（`unbound_cloud_linked_asset_ids`）**：
   - 用户可能先在未开启云同步或 `LocalOnly` 模式下连接导入了若干素材（`sync_ops` 已被排空），之后切换到 Google Drive / iCloud Drive / WebDAV。
   - 当 `config.mode.is_cloud_backed()` 为真时，查询所有存活且 `asset.is_linked_original()`、同时 `drive_file_id` 为空（或与当前云传输后端不兼容，如残留旧 `mounted-` / `icloud:` 前缀）且 `self.media.cached_original(&asset).is_some()` 的资产 UUID 集合，作为 `extra_asset_ids` 并入 `upload_physical` 的 `visited_assets`！
   - **Google Drive 快速短路门控（`try_fast_path_no_op`）**：若 `config.mode.is_cloud_backed()` 且 `!unbound_cloud_linked_asset_ids.is_empty()`，必须返回 `None` 退出零变更快速短路，进入完整上传流程。
3. **首次上传前同步最新文件摘要（防跨设备哈希不一致）**：
   - 若用户在连接导入后、首次开启云同步前直接在外部软件修改过源目录文件，`pending_uploads` 计算出的实时 `(sha256, bytes)` 会与入库时的旧 `asset.content_hash` 不同。
   - 在 `bind_uploaded_asset` 事务中，若 `current.content_hash == asset.content_hash`，一并将 `current.content_hash = uploaded_sha256`、`current.file_size_bytes = uploaded_bytes` 通过 `save_asset_locally(current, /* project_location = */ false)` 写回并生成 `projectLocation: false` 的增量 op 随本轮 `push_ops` 发布，确保其他设备按需下载原件时通过 SHA-256 校验！

---

## 3. Windows 原生层、Tauri IPC 与 React Fluent 2 交互映射

### 3.1 Win32 OLE 拖放修饰键与 `DROPEFFECT` 安全护栏（`charkle-platform-win`）

1. **OLE 键位映射（`windows/crates/charkle-platform-win/src/clipboard.rs` + `shelf_win.rs:2082`）**：
   - 对齐 Windows 资源管理器原生惯例：
     - `MK_CONTROL`（仅按 `Ctrl`）-> `Some(LocalImportMode::Copy)`
     - `MK_SHIFT`（仅按 `Shift`）-> `Some(LocalImportMode::Move)`
     - **`MK_CONTROL | MK_SHIFT`（同时按 `Ctrl + Shift`）-> `Some(LocalImportMode::Link)`**（同步更新 `shelf_win.rs:3784` 单测断言！）
     - 无修饰键（或仅 `MK_ALT`）-> `None`（跟随用户偏好设置）
2. **OLE `IDropTarget` 返回值护栏（严禁源端误删文件）**：
   - 在 `DragEnter` / `DragOver` / `Drop` 中：
     - 当修饰键解析为 `Link` 且源允许 `DROPEFFECT_LINK` 时，可将 `*pdwEffect` 设为 `DROPEFFECT_LINK`（向用户呈现 Windows 原生快捷方式/连接弯箭头光标反馈）；
     - 其余所有情况（**包括按住 `Shift` 触发 `Move` 时**）一律返回 `DROPEFFECT_COPY`，绝不返回 `DROPEFFECT_MOVE`，防止资源管理器在 Charkle 完成校验前自行删除源文件！

### 3.2 Tauri 命令与后台货架采集（`windows/src-tauri/src/`）

1. **检查导入候选与执行连接导入（`commands/native.rs:708` + `commands/assets.rs:62`）**：
   - 新增或扩展命令 `inspect_local_import_sources(paths: Vec<String>) -> { movable: Vec<String>, linkable: Vec<String> }`（在 `spawn_blocking` 中同时计算 `movable_sources` 与 `linkable_sources`，主线程零磁盘阻塞）。
   - 为 `ingest_files`（`commands/assets.rs:62`）增加可选参数 `import_mode: Option<LocalImportMode>`（默认 `None` 视为 `Copy`/`Move` 常规复制入库；当 `import_mode == Some(LocalImportMode::Link)` 时，将命中 `linkable_sources` 的路径映射为 `CaptureInput::LinkedFilePath`，其余如 `.pur`/`.eaglepack` 保持常规导入）。
2. **顶边货架与全局剪贴板后台入口（`desktop.rs:237` + `commands/native.rs:747`）**：
   - 当有效模式解析为 `LocalImportMode::Link`（用户默认偏好设为「连接」，或拖入顶边货架时按住 `Ctrl+Shift`，或触发粘贴并连接）时，后台采集直接以 `LinkedFilePath` 入库并展示连接导入回执文案；当偏好为 `Ask` 且无修饰键时，后台入口依旧静默回退为 `Copy` 不弹窗。
3. **资源管理器定位（`commands/media.rs:156` `reveal_in_explorer`）**：
   - 对连接素材（`asset.is_linked_original()`），优先检查 `engine.cached_original_path(&asset)` 指向的源目录原文件是否存在，直接通过 `spawn_explorer_select`（已内置 `strip_windows_verbatim_prefix`）在资源管理器中选中用户源目录中的真实原文件！
4. **外部编辑按需刷新（不阻塞移动硬盘安全弹出）**：
   - **严禁**对用户外部任意源目录挂载常驻 `ReadDirectoryChangesW` 目录句柄（在 Windows 上持有目录句柄会直接导致 U 盘 / 移动固态硬盘提示「该设备正在使用中」无法安全弹出！）。
   - 保持 `OriginalsEditWatcher` 仅监听 `<DataDir>/Originals/`；对于连接素材，在调用默认外部应用打开（`ShellExecuteExW`）时记录其 `asset_id`，并在主窗口收到焦点激活事件（`tauri::WindowEvent::Focused(true)`）时，对「曾外部打开过的连接素材 ID ∪ 当前选中的连接素材 ID」在后台线程静默调用 `engine.refresh_original_after_external_edit(id)`（文件未改动时单次 `metadata()` 比对大小与 mtime 即刻返回，零哈希开销；有改动则自动更新 `content_hash`、缩略图并触发前端刷新）。

### 3.3 React Fluent 2 界面、快捷键与精确文案（`windows/ui/src/`）

| 界面 / 交互点 | 代码位置 | 精确行为与统一中文文案（注意：禁用中圆点 `·`，分句统一用全角分号 `；`） |
| :--- | :--- | :--- |
| **类型与模式决策** | `windows/ui/src/types/domain.ts:3456`、`:3555` | `export type LocalImportMode = 'ask' \| 'copy' \| 'move' \| 'link';`，更新 `resolveLocalImportMode` 支持 `hasMovable` 与 `hasLinkable`。 |
| **设置面板（资源库 -> 导入与整理）** | `windows/ui/src/features/settings/SettingsPanesFoundation.tsx:1742` | 四段式 `SegmentedControl`：`每次询问` / `复制` / `移动` / `连接`。行副标题固定为：`移动：核对一致后把原文件移到回收站；连接：原文件保留在原处，仅云同步时上传`。 |
| **首次引导（Onboarding）** | `windows/ui/src/features/onboarding/OnboardingStudio.tsx` | 复用同一四档 `localImportMode` 分段控件与偏好持久化。 |
| **询问弹窗（`LocalImportAskModal`）** | `windows/ui/src/features/capture/LocalImportAskModal.tsx` | 标题：`要如何导入这 ${prompt.count} 项本地素材？`<br>正文：`移动会在导入并核对一致后把原文件移到回收站；连接会将原文件保留在原目录，仅在云同步时上传原件。`<br>底部按钮：`取消`、`复制`、`移动`（当 `movableCount === 0` 如只读盘时 `disabled`）、`连接`（当 `linkableCount === 0` 时 `disabled`），支持勾选 `记住我的选择`。 |
| **显式「粘贴并连接」命令与快捷键** | `windows/ui/src/App.tsx` + 右键/命令面板 | 保留现有 `粘贴并移动`（`Ctrl+Alt+V`），新增 **`粘贴并连接`**（快捷键 `Ctrl+Shift+Alt+V`，在文本输入或 IME 组字态下自动放行不劫持），覆盖全部画廊视图与情绪板画布。 |
| **连接导入完成 Toast 回执** | `windows/ui/src/stores/libraryStore.ts:2434` | 全部为连接导入：`已连接导入 <N> 项素材，原文件保留在原目录`<br>含自动回退复制项（如混入 `.pur`/`.eaglepack`）：`已连接导入 <A> 项素材，其余 <B> 项已复制入库` |
| **检查器状态与改标题保护** | `windows/ui/src/features/inspector/InspectorView.tsx:1762`、`:3221` | 1. 详情规格区对 `asset.linkedOriginalPath` 素材展示原文件状态：本机源路径可读显示 `已连接`；源路径不可读但 `driveFileID` 非空显示 `云端（原路径未就绪）`；无云端且源路径缺失显示 `原文件未找到`。<br>2. 第 `1762` 行 `commitSingleAssetTitle` 增加 `!targetAsset.linkedOriginalPath` 守卫：连接素材修改标题只更新卡片标题，**不弹出**「把文件也改名为…」提示，绝不重命名用户源目录中的原文件。 |

---

## 4. 必须通过的 Windows 端验收测试清单

对应 macOS 参照测试 `Tests/CharkleTests/LocalImportTransferTests.swift` 与 `Tests/CharkleTests/LinkedOriginalImportAndSyncTests.swift`：

### 4.1 Rust Core 集成测试（`windows/crates/charkle-core/tests/`）

- [ ] **`linked_import_indexes_files_and_nested_dirs_with_zero_copy`**：验证连接导入单文件与嵌套目录后，`<DataDir>/Originals/` 为空（`original_entries().is_empty()`、`cached_original_count == 0`），缩略图与文件夹层级正常生成，`asset.is_linked_original() == true` 且 `asset.is_local_original_cached == true`，外部源目录原文件完好无损。
- [ ] **`linked_import_filters_read_only_and_excludes_protected_and_packages`**：验证只读属性文件允许 `linkable_sources`（而 `movable_sources` 排除），保护根内部、包含保护根的祖先目录、`.pur`、`.eaglepack`、`.library` 自动排除并在 `Link` 模式下安全回退为复制导入。
- [ ] **`linked_file_relocation_heals_path_rejects_recycle_bin_and_survives_delete_and_evict`**：
  1. 在同一 NTFS 卷内移动并重命名外部源文件 -> 调用 `original_path_or_download` 通过 File ID 自愈路径并更新 SQLite `linked_original_path`；
  2. 将外部源文件移入模拟 `$Recycle.Bin` 目录 -> `cached_original` 返回 `None` 且拒绝读取回收站文件；
  3. 执行 `evict_cache_now` 与 `permanently_delete_assets` -> 用户外部源目录原文件字节 100% 完好保留，仅清理 `LinkedOriginals/<UUID>.json` 与缩略图。
- [ ] **`external_edit_refresh_updates_linked_hash_immediately_without_copying_to_originals`**：连接导入后立即（`< 1s`，验证未误打 15 秒 `recent_internal_writes` 戳）修改外部源文件并调用 `refresh_original_after_external_edit`，断言 `content_hash` 与缩略图更新且 `Originals/` 依旧为空。
- [ ] **`local_only_skips_linked_copy_while_cloud_sync_uploads_without_path_leak`**：
  1. 配置 `DriveTransportMode::LocalOnly` 执行 `sync_now()` -> 本地同步目录 `Inbox/` 无原件拷贝、`Originals/` 为空；
  2. 原地修改外部连接文件字节后，复用同一数据库切换到云同步后端（如 `InMemoryDriveTransport` + `DirectApiWithGDirect`）执行 `sync_now()` -> 验证原件成功上传并绑定 `drive_file_id`、源端 `Originals/` 仍为空、`/.charkle/ops/*.jsonl` **零** `"linkedOriginalPath"` 及外部路径字符串泄露，且第二台客户端同步后下载到的原件字节与最新修改完全一致。

### 4.2 Windows 原生层与前端测试（`charkle-platform-win` + `windows/ui`）

- [ ] **OLE 修饰键单测（`shelf_win.rs`）**：断言 `MK_CONTROL -> Copy`、`MK_SHIFT -> Move`、`MK_CONTROL | MK_SHIFT -> Link`、无修饰键 -> `None`，且 `IDropTarget` 绝不返回 `DROPEFFECT_MOVE`。
- [ ] **前端交互单测（`readable-originals-edit-sync-import.test.tsx` 扩展）**：验证设置页与首次引导四档切换持久化、`LocalImportAskModal` 四按钮（只读源仅禁用「移动」而启用「连接」）及「记住我的选择」、`Ctrl+Shift+Alt+V` 粘贴并连接、检查器 `已连接` 状态展示与改标题不弹改名框。
- [ ] **全量门禁**：通过 `cargo fmt --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace`、`npm --prefix windows/ui run typecheck`、`npm --prefix windows/ui test` 以及 `android/rust/charkle-android-ffi` 编译检查。
