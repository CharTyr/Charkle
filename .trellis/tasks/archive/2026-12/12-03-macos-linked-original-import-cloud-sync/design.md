# 技术设计：macOS 连接（索引）式本地导入与云同步

## 1. 核心数据与存储边界（`CharkleCore`）

### 1.1 模型与协议隔离
- **`CaptureInput.linkedFileURL(URL)`**：显式表达零复制连接导入意图；目录拖入在 `LiveCharkleEngine.expandInputsWithDirectories` 中递归展开为子级 `.linkedFileURL` 并保留文件夹层级（`.pur` / `.eaglepack` / `.library` 归档包保持解压复制导入）。
- **`AssetRecord.linkedOriginalPath: String?`**：记录本机连接源路径并提供 `isLinkedOriginal` 计算属性。
  - 在 `SyncOperations.swift` 的 `AssetChanges.excluded` 中加入 `"linkedOriginalPath"`，保证连接路径永不进入 `SyncOperation` JSONL 流水，且远端 HLC 合并与 `saveAssetLocally` 均保留本机已有的 `linkedOriginalPath`。
- **`<LibraryDataDir>/LinkedOriginals/<UUID>.json`（`LinkedOriginalDescriptor`）**：
  - 保存标准化路径与 APFS `bookmarkData(options: [.minimalBookmark])`，配合 2 秒 TTL 内存解析缓存避免 UI 高频触发书签解析系统调用。
  - `isUsableLinkedFile` 使用 `stat()` 校验常规文件并剔除 `.Trash` / `.Trashes` 路径，防止被用户丢进废纸篓的原件仍被书签命中。

### 1.2 `storedOriginal` 与 `cachedOriginal` 职责拆分
- **`MediaPipeline.storedOriginal(for:)` / `hasStoredOriginal(for:)`**：严格限定在 `<LibraryDataDir>/Originals/<UUID>/` 内部。所有写/改/删路径（`installOriginal`、`renameCachedOriginal`、`removeOriginalEntry`、`removeFiles`、`evict`、`CacheStats`）仅操作 `storedOriginal`，从根源杜绝误删、误改或淘汰用户源目录中的原文件。
- **`MediaPipeline.cachedOriginal(for:)`**：优先返回 `storedOriginal(for:)`，若不存在则回退解析 `resolvedLinkedOriginal(for:)`。上游 50+ 个只读消费点（快速预览、拖拽导出、剪贴板复制、默认应用打开、文档解析、云端上传）零侵入自动获得连接原件读取能力。
- **`LiveCharkleEngine.originalURL(for:)`**：若连接原件被移动，通过书签解析后自动回写更新 SQLite `linkedOriginalPath`；若外置盘离线但已上云（`driveFileID != nil`），自动回退云端下载缓存；若未上云且源文件缺失，抛出清晰中文提示。

## 2. 同步引擎云端门控（`DriveSyncEngine`）

- **`DriveTransportMode.isCloudBacked` 门控**：
  - 在 `uploadPhysical` 与 `syncSecondaryBackend` 中传入 `isCloudBacked: config.mode.isCloudBacked`。
  - 当 `isCloudBacked == false`（即 `.localOnly` 本地文件夹扫描模式）且素材仅具连接原件（`asset.isLinkedOriginal && !media.hasStoredOriginal(for: asset)`）时，跳过物理原件写出，确保原件只留在用户源目录。
- **跨模式切换补传（`unboundCloudLinkedAssetIDs`）**：
  - 用户可能先在纯本地状态导入连接素材（或跑过 `.localOnly` 同步排空了 `sync_ops`），随后再开启 iCloud / Google Drive / WebDAV 云同步。
  - `DriveSyncEngine` 在 `config.mode.isCloudBacked == true` 时扫描 `linkedOriginalPath != nil` 且 `driveFileID` 未绑定当前云后端的存活素材，并入 `uploadPhysical(..., extraAssetIDs:)`，直接从连接源路径读取字节上传至云端，不在本机 `Originals/` 落地副本。

## 3. macOS 交互、访达定位与外改刷新（`CharkleApp` & `CharkleCanvas`）

- **`LocalImportMode` 与 `LocalFileImportCoordinator`**：
  - macOS 下 `LocalImportMode.allCases` 为 `[.ask, .copy, .move, .link]`（iOS 保持 `[.ask, .copy, .move]`）。
  - `LocalImportTransfer.linkableSources` 允许保护目录与归档包以外的常规文件和普通文件夹（含只读卷上的文件，不要求 `isDeletableFile`）。
  - 修饰键映射：`⌥` -> `.copy`，`⌘` -> `.move`，`⌘⌥` -> `.link`。
  - 新增菜单项与工作区快捷键 `⌃⌥⌘V`（「粘贴并连接」），覆盖瀑布流、胶片条、3D 环形画廊与情绪板画布。
  - `.ask` 主窗口弹窗提供 `复制` / `移动`（`!movable.isEmpty` 时可用）/ `连接`（`!linkable.isEmpty` 时可用）/ `取消` 与「记住我的选择」。
- **访达定位与检查器**：
  - `LibraryStore.resolveFinderFileURL` 对连接素材优先返回 `engine.cachedOriginalURL(for:)`（直接定位用户源目录中的原文件）。
  - `InspectorView`「原文件」行对连接素材显示 `已连接`（若源目录离线且已上云显示 `云端`，完全缺失显示 `原文件未找到`）；连接素材默认不弹出「把文件也改名为…」重命名提示，避免误导用户以为会改动源目录文件名。
- **按需外改刷新**：
  - `LibraryStore` 记录通过 `openWithDefaultApp` 打开的连接素材 ID，在 `NSApplication.didBecomeActiveNotification` 回到前台时静默触发 `engine.refreshOriginalAfterExternalEdit(assetID:)`，无需常驻监听外部卷即可同步外部编辑后的缩略图与哈希。
