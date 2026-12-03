# 可读原文件、外部编辑与本地导入跨端同步规范

> **参考实现**见 `dev` 的 `7d65a03`、`7a9e174`、`6914644`、`a461f37`、`fa43308`、`32adee3`。下文行号以 `32adee3` 为准。Windows 与 Android 共用 Rust Core，系统文件权限、回收和打开行为由各端实现。
>
> **同步编码**沿用 [跨端线协议](../.trellis/spec/cross-platform/index.md#1-lossless-charkle-bidirectional-sync-wire-contract) 与 [版本堆叠线协议](WINDOWS_DOCUMENT_SYNC_SPEC.md#11-canonical-wire-json-payloads-on-assetrecordrichmetadata)。本规范补充原文件投影、冲突和本地文件生命周期。

## 1. 同步线协议与文件投影

### 1.1 内容变更、拉取与待推保护

- `/.charkle/` 沿用现有 `SyncOperation` 及 asset HLC delta。增量含 `fields.contentHash` 就是内容变更，含 `fileName` 或 `folderID` 就是位置变更，两者可同时存在。SHA-256 为小写十六进制，UUID 用大写 RFC 4122，资产及操作日期沿用现有 Cocoa Reference Epoch 编码。用户本机刷新保存 `projectLocation: true`，远端文件拉取和远端绑定回写保存 `projectLocation: false`。缺省的 `projectLocation` 按可投影处理。参见 `Sources/CharkleCore/Sync/SyncOperations.swift:49`、`Sources/CharkleCore/Database/LibraryDatabase.swift:1004`。
- 待推内容集合从 SQLite `sync_ops` 取可投影、`change.asset._0.fields.contentHash` 存在的资产 ID。主后端实体比对用该后端已投影的序列游标（未采用延迟裁剪时用 `0`）；拉取操作分片时检查整个本地待推队列。批量应用远端 HLC 操作前快照命中的本地记录，按 HLC 应用远端操作与用户字段，若其哈希覆盖了待推本地哈希，在同一事务恢复并重新盖章本地 `contentHash`、`fileSizeBytes`、`mimeType`、`mediaKind`、尺寸、时长、波形、主色及 §3 的技术元数据合并。设备拉取游标与该批次一起提交。参见 `Sources/CharkleCore/Sync/DriveSyncEngine.swift:1458`。
- 实体拉取遇到已绑定且有待推内容的资产时，保留本机内容和位置，按 §1.2 判断是否捕获远端副本。网络下载与入库之间也可能出现本机编辑。普通拉取落库在事务中复查已绑定记录，若待推内容的哈希与拉取哈希不同，抛出 `本机原文件在同步期间有新改动。请重试同步。`。普通拉取从事务内最新记录合并技术字段；本次下载期间变动过的标题、文件名和目录优先保留。参见 `Sources/CharkleCore/Sync/DriveSyncEngine.swift:2972`、`:3450`。
- 按需下载也要复查待推状态。若本机仍有原件，直接返回该文件；缺失时只有下载的 SHA-256 等于当前 `contentHash` 才允许安装，否则返回 `待同步的原文件不可用或内容已变化。恢复原文件后请重试同步。`。用副后端绑定下载时也核验所选副本与记录一致，不匹配返回 `副后端原件内容与素材记录不一致。`。参见 `Sources/CharkleCore/Sync/DriveSyncEngine.swift:1008`、`:3567`。

### 1.2 冲突判定和持久化

1. 同一远端文件已绑定到本地资产，同时该资产有待投影的本地内容操作，且远端内容比对判定有变化。已绑定的 `.webBookmark` 保留本机待推优先行为，跳过冲突副本。零字节未完成媒体沿用原有延后规则。参见 `Sources/CharkleCore/Sync/DriveSyncEngine.swift:2968`、`:3060`、`:3283`。
2. 有上次远端库存条目时，前后条目完全相同即未变；两侧都有 MD5 时以 MD5 是否不同为准；其余情况若两侧都有大小且不同则为变化，否则仅在名称与 parents 相同、mtime 不同时认作内容变化。没有上次条目时，仅在非原生云文档且远端大小与资产大小都为正数、两者不等时认作变化。已捕获快照也用同一比较器排重。仅改名或挪位置且字节未变时走位置协调。没有本地待推位置操作且远端库存确认名称/父目录变化时，更新记录的文件名和目录，标题原先等于文件 stem 时随文件名调整；保留自定义标题。远端改名拉取只写记录，已缓存的旧路径由 §2 回退。
3. 先下载远端到 staging 并计算 SHA-256。若与调度时的本机记录哈希相同就跳过副本。否则创建新 UUID，以远端文件名和去扩展名标题生成新资产、渲染预览。云端原生文档按现有 PDF 导出规则取文件名与 MIME。`createdAt` 取远端 mtime（缺失则当前时间）。入库时复核原资产仍绑定该远端 ID，取原资产当时的 `folderID`，安装副本并保存 `projectLocation: true`，初始 `driveFileID = nil`。原记录保有原绑定和本机字节，副本独立上传。参见 `Sources/CharkleCore/Sync/DriveSyncEngine.swift:3331`、`:3382`、`:3521`。
4. 同一 SQLite 事务追加 `sync.pendingConflictStacks`，并在 `<backend scope>.capturedConflicts` 以远端 ID 记录远端快照，防止中断后重复捕获。库存和冲突快照清理由下一次成功的库存提交原子完成。下载远端冲突版本失败时保留旧库存和本地操作、阻断本轮实体推送，错误为 `无法保留「<文件名>」的云端冲突版本。请重试同步。`。参见 `Sources/CharkleCore/Sync/DriveSyncEngine.swift:329`、`:3217`、`:3240`、`:3542`。

`SyncContentConflict` 是库内待办，也是 `SyncReport.contentConflicts` 的元素。操作分片中继续用正常资产与版本堆叠字段。库内记录示例（`remoteModifiedAt` 可省，日期是 Cocoa Epoch 秒数）见 `Sources/CharkleCore/Contracts/SyncModels.swift:688`。

```json
[
  {
    "existingID": "1F4C8D20-3A19-4E77-8B55-9012ABCDEF34",
    "conflictID": "7B9A2E14-6C41-4F8B-9A12-3D5E7F9012AB",
    "localModifiedAt": 817825200,
    "remoteModifiedAt": 817825500
  }
]
```

### 1.3 版本堆叠、主版本与上传顺序

- 建库启动时在版本堆叠修复后、启动自动同步前排空；每次 `driveSync.sync` 返回或抛错后也尝试排空。每库串行合并调度。副本加入原资产已有的 group，或以原资产作为目标新建 group，`adoptTargetFolder: false`。双方已同组则跳过 join，避免重试改动版本号。用现有 `setPrimary` 固定主版，再用 `updateMeta` 编辑另一份的 `changeNote`。双方存在但操作失败则留待重试；任意一方已不存在则移除待办；已处理待办按 `conflictID` 原子移除。参见 `Sources/CharkleCore/LiveCharkleEngine.swift:712`、`:6245`、`:6544`。
- 本机时间取缓存文件 mtime，取不到时用原记录 `updatedAt`。远端时间严格晚于本机时选副本为主版，平局或远端时间未知时选原本机资产为主版。时间格式固定为 `yyyy-MM-dd HH:mm`，`en_US_POSIX` locale，使用当前时区。只在非主版写入如下文案。

| 非主版 | `changeNote` |
| --- | --- |
| 本机原资产 | `同步冲突 · 本机于 <时间> 保存` |
| 远端副本，时间已知 | `同步冲突 · 另一台设备于 <时间> 保存` |
| 远端副本，时间未知 | `同步冲突 · 另一台设备保存（时间未知）` |

- 成功排空发送库刷新和冲突通知，用户提示为 `发现同步冲突，已把两个版本都保留在「历史版本」里`。堆叠用既有 `richMetadata.versionStack` 随资产操作同步。参见 `Sources/CharkleCore/LiveCharkleEngine.swift:750`、`Sources/CharkleApp/CharkleAppEntry.swift:421`、`ios/CharkleMobile/Stores/MobileAppStore.swift:290`。
- 主后端一轮的顺序为拉取操作 → 快照本轮待推操作 → 比较库存并先持久化冲突副本 → 替换原绑定的远端字节及投影快照中的其他文件 → 发布可发的操作 → 排空待办。副本的可投影操作是在快照之后新产生的，**随下一轮推送**（可以是同一次用户触发的后续排空轮次）以新文件投影，之后发布其操作与堆叠更新。原资产保留自身 ID，路径型后端则保存替换或移动操作返回的远端 ID。可投影操作必须先经过实体投影阶段才可向后推进；上传的操作分片发布后才确认游标。参见 `Sources/CharkleCore/Sync/DriveSyncEngine.swift:296`、`:318`、`:364`、`:395`。
- **库存竞态**。当前传输层的替换是无条件写入。从库存读出到上传之间到达的另一台设备编辑可能被覆盖，即使前面的冲突捕获正确。副后端的远端哈希验证与替换之间也存在读写间隔。参见 `Sources/CharkleCore/Sync/DriveSyncEngine.swift:3655`、`:774`。

### 1.4 实体替换和云端名称碰撞

- 主后端对**所有媒体种类**应用同一替换条件。可投影内容操作 + 已绑定库存文件 + 当前缓存原件 SHA-256 与记录相等，才以现有 `existingFileID` 替换原件。缺文件、无法核验或字节再次改变时跳过该资产的内容替换，独立的改名/移动仍可执行，其他资产可继续同步。较新的字节等待刷新生成新操作；跳过的旧操作可随该轮确认。参见 `Sources/CharkleCore/Sync/DriveSyncEngine.swift:3587`、`:3636`、`:3909`。
- 副后端按自己的游标与映射处理所有媒体种类。无本地原件或内容操作与现有字节哈希不符则跳过；若映射已有相同哈希则无需上传。远端文件实际哈希等于本机时更新映射，等于映射的旧哈希时原位替换，二者皆不等时保留远端文件、匹配或上传另一份并更新副后端映射。主后端 `driveFileID` 保持独立。参见 `Sources/CharkleCore/Sync/DriveSyncEngine.swift:668`、`:739`。
- 主后端普通 rename/move 对目标父目录按小写名称占位。按 UUID 顺序为并行作业预留名称，把本地同资产目录的其他名称也计入占用，允许唯一的原远端条目保留自己的名称或仅修改大小写。替换并改名/挪目录的分支先在旧位置上传字节，再移动同一远端对象，此处的占用集来自目标远端目录并排除本次上传对象。参见 `Sources/CharkleCore/Sync/DriveSyncEngine.swift:3697`、`:3909`。
- `nextAvailableFileName` 依次选择 `stem.ext`、`stem-<uuid8>.ext`、`stem-<uuid8>-2.ext`、`…-9999.ext`，耗尽时用随机 UUID 前八位。后缀放在原扩展名前，UUID 的前八位用小写，无扩展名时省点。加后缀时按字符截短 stem，使结果尽量满足 255 UTF-8 字节（原扩展名本身超长时函数仍照取）。普通移动成功后，在没有并发本地改名时写回实际名称并改名本地已缓存文件；本地改名失败时保留远端新绑定及原本地文件名并返回错误。替换分支只回写名称/绑定，旧本地路径仍由 §2 的回退解析。参见 `Sources/CharkleCore/Sync/DriveSyncEngine.swift:3933`、`:4094`。

## 2. 本地原文件布局与缓存

### 2.1 路径和名称规则

```text
<库数据目录>/Originals/<大写 UUID>/<storageFileName(asset.fileName)>
<库数据目录>/Originals/<大写 UUID>[.<旧扩展名>]
```

- `storageFileName(for:)` 把 `/`、`:`、反斜线及控制字符逐个换成 `-`，去掉两端空白与换行。最后一个点位于首字符之后，且其后为 1–16 字节 ASCII 字母数字时，保留该点和原大小写扩展名；其余情况整个清理后的名称是 stem。去掉 stem 开头连续的点及空白，给可用扩展名预留空间，按完整字符（Swift grapheme cluster）将整名限制为 255 UTF-8 字节。stem 为空或首字符即超出预算时回退到 `Original`，再加有效扩展名。例如 `..样稿:方案.PSD` → `样稿-方案.PSD`，`..PDF` → `Original.PDF`。路径净化与实际文件系统额外限制分开处理，Windows 映射见 §6。参见 `Sources/CharkleCore/Media/MediaPipeline.swift:455`。
- 旧扩展名从记录的扩展名小写后仅保留 ASCII 字母数字，最多 16 个；无扩展名直接用平铺 UUID。新导入、下载与替换通过同一安装入口。安装后清理被替代的旧原件，目录和写入操作受互斥保护。安装遇到目标位置的已保护副本时报文件已存在。识别应用内拖出再拖回时兼容两种布局。参见 `Sources/CharkleCore/Media/MediaPipeline.swift:520`、`:615`、`Sources/CharkleCanvas/CanvasSupport.swift:171`。

### 2.2 候选、回退与迁移

1. 读原件依次尝试新布局精确名（常规文件、父目录是实际目录、名称未被标为保留）、旧布局精确名（常规文件）、UUID 索引回退。索引优先 UUID 目录；在其中取未被标为保留的常规直接子文件，按候选过滤后取唯一文件，多个时按 `(mtime, 文件名)` 取最大值，未知 mtime 视为极早；仍无结果则回退索引里同 stem 的平铺文件。读取本身保持只读。该顺序允许原名暂时与 DB 不同，也意味着精确名缺失时偶尔会选中未标记的另存为文件。参见 `Sources/CharkleCore/Media/MediaPipeline.swift:41`、`:527`、`:541`、`:571`。
2. `isOriginalCandidate(name:)` 拒绝空名、点前缀、`~$` 前缀、`~` 后缀、忽略大小写的 `.tmp` / `.swp` 后缀，以及后缀匹配 `\.sb-[0-9a-fA-F]{8}-[a-zA-Z0-9]{6}$` 的安全保存临时文件。候选过滤用于扫描回退、监听和清理，已知精确文件名直接判断常规文件及保留标记。缓存统计按现存平铺文件及每个 UUID 目录解析出的一个原件计数，多候选时批量查 DB 精确名。在迁移过渡期平铺和新布局可同时计入。参见 `Sources/CharkleCore/Media/MediaPipeline.swift:479`、`:1681`。
3. 后台迁移读取含已入库废纸篓记录的 `(id, fileName)`，优先旧精确路径，次选快照中同 UUID 的平铺文件。用同卷移动，保留已有的可解析精确新原件并移除相应旧文件；若目标是受保护的副本则记失败。无扩展名的平铺 UUID 先改名为 `<UUID>.readable-originals-legacy`，这样中断后仍可读且可重试。无失败且未取消才置库内 `migration.readableOriginalsV1 = true`。迁移不改资产记录、哈希或同步队列。参见 `Sources/CharkleCore/Media/MediaPipeline.swift:651`、`:691`、`Sources/CharkleCore/LiveCharkleEngine.swift:787`、`Sources/CharkleApp/Stores/LibraryStore.swift:270`、`ios/CharkleMobile/Stores/MobileAppStore.swift:903`。

### 2.3 驱逐与删除

- 驱逐只清选中的原件。移除前把目录中其余候选名称转小写，原子合并入 `.charkle-preserved-siblings`（UTF-8 JSON 字符串数组），后续解析连精确匹配也排除这些名称。清单存在但无法读/解码时，跳过该目录里的原件解析。无候选兄弟时清理非候选杂项，并只用非递归方式移除空目录，保留嵌套或并发生成的条目。参见 `Sources/CharkleCore/Media/MediaPipeline.swift:547`、`:707`、`:789`。
- 实体删除时清掉平铺原件及 UUID 目录里的精确原件；其他候选（包括保留清单上的另存为副本）在 macOS 送废纸篓，失败时保留该文件及剩余条目。iOS 容器内同名逻辑使用本地删除。随后清理只含杂项的目录和派生缓存。参见 `Sources/CharkleCore/Media/MediaPipeline.swift:734`、`:764`。
- 缓存超预算时按最近访问时间和 UUID 排序，只驱逐可从已启用且可恢复的主云后端获取的已绑定原件，或可退回在线播放的书签视频。离线固定、调用者 `keeping`、在用播放租约及待推内容均优先保护；无可用同步目标的本地图书库只将已绑定项目的待推操作用于保护，因此未绑定的书签视频仍可回退。清除前事务复核待推队列、记录、保护状态和原件路径。属性读取失败、记录大小为正数且当前大小不等、或 mtime 迟于 `original_cache` 最后触碰超过 2 秒，都视为可能存在未刷新编辑，跳过驱逐。参见 `Sources/CharkleCore/Media/MediaPipeline+Cache.swift:52`、`:88`、`:142`、`Sources/CharkleCore/LiveCharkleEngine.swift:3563`。

## 3. 外部编辑检测与刷新

1. macOS 在迁移结束后监听 `Originals/`，用 1 秒 FSEvents 延迟接收文件级事件。只把解析后根目录下的 `<UUID>/<候选文件名>` 映射到资产 ID，忽略平铺项、目录、嵌套项与杂项。每次事件把该 ID 的安静期延长到 2 秒后，同一资产串行，最多两个资产并行。事件只触发重解析当前原件；精确名仍存在时，另存为事件不会把兄弟文件登记为素材。参见 `Sources/CharkleApp/Services/OriginalsEditWatcher.swift:27`、`:107`、`:158`、`Sources/CharkleCore/Media/MediaPipeline.swift:488`。
2. 内部安装、迁移、重命名、移除等写入给资产盖单调时钟戳，刷新入口和提交前均跳过 15 秒内有内部写入的资产。忽略缺记录、已入库废纸篓、所有网页书签和无缓存原件的资产。先用直接 stat 读取大小与 mtime；仅当 `(路径, 大小, mtime, 记录 contentHash)` 与**本进程已验证的同一资产状态**相同才跳过哈希。首次事件及重启重放会核验 SHA-256；哈希计算前后大小/mtime 必须一致，读取的字节数必须吻合。哈希相同只记验证状态，哈希变化时才刷新。参见 `Sources/CharkleCore/Media/MediaPipeline.swift:149`、`:600`、`:626`、`Sources/CharkleCore/LiveCharkleEngine.swift:810`、`:830`。
3. 在 staging 渲染缩略图、预览与透明 sidecar，提取尺寸、时长、波形、主色及技术数据，文档更新解析缓存/全文索引，可提取相似度向量。现有 grid 缩略图存在且渲染失败（如只写了半个文件）时保留旧数据库状态、缩略图与队列，等下一事件；当前无 grid 缩略图时，文件状态仍稳定即可同步新哈希/字节数，保留现有渲染数据。分析关闭 OCR，取消异常继续上抛。参见 `Sources/CharkleCore/LiveCharkleEngine.swift:846`、`:2614`。
4. 提交时重读最新资产，确认原哈希、路径、大小、mtime 和内部写入状态均仍有效。显式更新 `contentHash`、`fileSizeBytes`、`mimeType`、`pixelWidth`、`pixelHeight`、`durationSeconds`、`waveformPeaks`、`dominantColors`；技术元数据按存在值合并 `photoExif`、`aiGeneration`、`textExcerpt`、`isMarkdown`（只置 true）、`model3DFormat`、`videoMetadata`、`document`（继承旧 `diffSummary`），成功解析文档时可清掉旧 `textExcerpt`。保留 `title`、`fileName`、`folderID`、`mediaKind`、备注、标签、评分、来源、OCR、离线固定、废纸篓、历史版本、视频片段标注及未知元数据字段。保存正常可投影 delta（`updatedAt` 随正常保存更新），触碰 `original_cache`，仅按配置投影缩略图与同步向量。提交失败时恢复先前缩略图；成功后更新验证状态并通知界面。参见 `Sources/CharkleCore/LiveCharkleEngine.swift:887`、`Sources/CharkleCore/Sync/DriveSyncEngine.swift:3430`、`Sources/CharkleCore/Media/MediaPipeline.swift:820`。
5. 事件游标是本机偏好中的十进制字符串，键为 `originalsWatcher.lastEventID.<已解析根路径 UTF-8 的小写 SHA-256>`。仅接受 `0 < previousID <= currentEventID`，首次起始点用当前 ID 建立检查点。运行时记录收到的最大 ID（忽略 HistoryDone 与 SinceNow 哨兵）；只在当前待处理及执行队列都清空后持久化，重启可重放未处理批次，失败的刷新也会结束该队列项。ID 回绕时清旧游标。历史断档/`MustScanSubDirs` 跳过该事件的路径，不做全库扫描。参见 `Sources/CharkleApp/Services/OriginalsEditWatcher.swift:34`、`:76`、`:158`、`:205`。

## 4. 系统打开、双击与改名

### 4.1 打开原件

- macOS `用默认应用打开` 接收明确的资产 ID。普通卡片与多选解析为堆叠主版并去重；针对某个版本行的入口用该版 ID。解析缓存原件，缺失时按启用后端顺序下载（先主后端，再尝试有映射且哈希匹配的副后端），再调用 `NSWorkspace.shared.open`。有失败项提示 `无法打开：原文件不可用`。入口包括画廊菜单、检查器、画布、货架和菜单命令 ⌘O；文件打开始终使用原件。参见 `Sources/CharkleApp/Stores/LibraryStore.swift:1527`、`Sources/CharkleApp/CharkleAppEntry.swift:1123`、`Sources/CharkleCore/LiveCharkleEngine.swift:3477`。
- `prefersExternalOpenOnDoubleClick` 为 `.designFile || (.document && lowercasedExtension != "pdf")`，没有独立设置。命中且系统打开成功时停止，未命中或打开失败时继续速览。PDF 保持速览，空格、回车、显式速览保持原入口。堆叠卡片用主版，紧凑视图具体版本行用该版。参见 `Sources/CharkleCore/Contracts/CoreModels.swift:2775`、`Sources/CharkleApp/Stores/LibraryStore.swift:1543`。
- iOS 详情提供 `用其他应用打开`，解析期间显示 `正在准备原文件…`，以可读原件 URL 交给 `UIDocumentInteractionController.presentOpenInMenu`。移动端触屏详情与缩放手势保持平台原有语义。参见 `ios/CharkleMobile/Views/AssetDetailView.swift:735`、`:1716`、`:1779`。

### 4.2 用户改标题后重命名文件

- 仅在用户提交单项标题且成功后判断是否提示。先保存非空、去首尾空白且实际改变的标题，再读当前标题及文件名。对网页书签和计算结果已等于 `fileName` 的记录跳过。自动生成、同步、外部接口或批量标题更新走原来的 title patch 路径。目标文件名为 `storageFileName(title + "." + 原扩展名)`，无扩展名时直接净化标题；保留当前扩展名大小写，标题输入中的同扩展名文本也保留。堆叠操作仅影响当前编辑的版本。参见 `Sources/CharkleCore/Contracts/CoreModels.swift:2779`、`Sources/CharkleApp/Views/InspectorView.swift:3408`、`ios/CharkleMobile/Views/AssetDetailView.swift:1725`。
- 独立的本机偏好 `renameFileWithTitle = ask | always`，默认 `ask`。设置名 `改标题时同时重命名文件`，选项 `每次询问`、`总是`。提示为 `把文件也改名为「<文件名>」？`，按钮 `重命名文件`、`保持原文件名`。macOS 标题旁弹层的 `以后都这样` 仅在确认时保存；iOS 第三项为 `总是重命名`。提交改名时复核标题仍对应这次编辑。参见 `Sources/CharkleApp/Views/InspectorView.swift:997`、`Sources/CharkleApp/Stores/AppCoordinatorStore.swift:464`、`ios/CharkleMobile/Views/AssetDetailView.swift:1748`、`ios/CharkleMobile/Stores/MobileAppStore.swift:2535`。
- `renameOriginalFile(assetID:toTitle:)` 用最新记录计算 `fileName`。在事务中保存位置 delta，同卷改名缓存原件，目标有别的本地文件则让文件改名失败并回滚文件名事务，已保存的标题仍有效。云端独有资产只改记录，随后按需下载使用该名。失败提示 `无法重命名文件：<错误>`。下一次主后端推送按 §1.4 原位改名和解决冲突。纯文件名变更不会单独触发副后端镜像原件更新。参见 `Sources/CharkleCore/LiveCharkleEngine.swift:3526`、`Sources/CharkleCore/Media/MediaPipeline.swift:600`、`Sources/CharkleCore/Sync/DriveSyncEngine.swift:739`。

## 5. 本地文件导入

### 5.1 入口、偏好与精确文案

| 项目 | macOS | iOS |
| --- | --- | --- |
| 本机持久化 | `charkle.localImportMode` | `com.charkle.mobile.localImportMode` |
| 值和缺省 | `ask`（`每次询问`，未知值同缺省）、`copy`（`复制`）、`move`（`移动`） | 同 macOS |
| 前台 | 主画廊、侧栏、紧凑视图、胶片条和画布外部文件拖放，普通粘贴 | 「文件」选取与 iPad 文件拖放，含堆叠目标 |
| 后台和其他采集 | 货架、全局剪贴板采集跟随偏好，`ask` 当 `copy`。网址、文本、图像数据、文件承诺暂存等走复制 | 分享、照片、相机等走既有复制采集 |
| 设置 | `导入与整理` → `本地文件导入方式`，副标题 `移动：导入成功后原文件移到废纸篓`，首次引导 `拖入本地文件时` 共用同一偏好 | `本地文件导入方式`，说明 `移动：导入成功后，原文件移到「最近删除」` |

- macOS `ask` 仅在主窗口且有可移动来源时问 `要复制还是移动这 <N> 项？`（N 是可移动根项数）。说明为 `移动会在导入成功并核对一致后，把原文件移到废纸篓。`，按钮 `复制`、`移动`、`取消`，复选项 `记住我的选择`。取消终止导入，记忆仅随复制/移动确认写回。iOS 对所请求的文件 URL 去重计数（剔除场景文件），将安全范围访问保持到导入和移动后处理完成，对撤销权限等情况在入库后判定；说明为 `移动会在导入成功并核对一致后，把原文件移到「最近删除」。`，三个同名按钮，无记忆项。参见 `Sources/CharkleApp/Services/LocalFileImportCoordinator.swift:24`、`ios/CharkleMobile/Stores/MobileAppStore.swift:77`、`:2752`、`ios/CharkleMobile/Views/CaptureSheetView.swift:445`。
- macOS 在 drop 当下采样 `⌥` → copy、`⌘` → move，两者同按或皆未按则按偏好。Shift、Control、Caps Lock 等不参与此判断。主窗口 ⌘V 外部文件跟随偏好，⌘⌥V `粘贴并移动` 优先指定 move；可移动来源为空时仍复制。处理编辑器、IME、模态和按键重复；内部剪切仍移动库内记录，内部复制保留既有复制路径。全局剪贴板收集对内部来源强制复制。参见 `Sources/CharkleApp/Services/LocalFileImportCoordinator.swift:13`、`Sources/CharkleApp/Views/MainWindowView.swift:3962`、`:4242`、`Sources/CharkleApp/CharkleAppEntry.swift:610`、`:1176`。

### 5.2 可移动来源与完成条件

1. 仅收集实际可删的本地常规文件、非 package 的目录，排除自身为符号链接的路径、识别到的场景及素材包。规范化路径、解析符号链接、Unicode NFC 后按卷的大小写规则去重，以完整路径段检查保护根。保护根之内的项目和包含保护根的祖先目录都排除。macOS 根集合包括数据目录、用户缓存、系统和应用临时目录、所有配置中的本地库目录、挂载根、自定义及实际同步容器目录。iOS 包括应用 home、临时和缓存目录、库数据根和共享 App Group 容器。参见 `Sources/CharkleCore/Import/LocalImportTransfer.swift:22`、`:107`、`Sources/CharkleApp/Stores/LibraryStore.swift:2028`、`ios/CharkleMobile/Stores/MobileAppStore.swift:2884`。
2. 先导入并取得实际返回的已创建记录。只有计划为 move 且有创建记录时才启动后处理。以本批次记录的 `contentHash` 集合作核验依据，只回收匹配的来源；来源不按文件名配对。每项用类型、卷、文件 ID、大小、mtime 建快照，读哈希前后核对快照；变更、不可读、不匹配计入 `unverified`。调用系统可恢复的回收操作，异常计 `failed`，保留原件。参见 `Sources/CharkleCore/Import/LocalImportTransfer.swift:46`、`:119`、`:141`。
3. 目录递归最多 16 层（根 depth 为 0，depth ≥ 16 标记未核对）。只对常规文件忽略 `.DS_Store`、`._*`、`Icon\r`（尾部为 CR）、`.localized`。其他隐藏项、链接、package、特殊素材格式、属性或枚举失败、跳过目录名 `.git`、`.svn`、`.hg`、`node_modules`、`__MACOSX`、`.Trash`、`.build`、`DerivedData` 都阻止整目录回收。至少有一个可验证文件，所有子文件都核对且复扫的文件表、目录快照仍相等时，整目录回收并计 1 项。否则只回收快照仍一致的已验证文件，目录留在原处。空/仅杂项目录计未核对，整目录回收提交失败计失败一次。参见 `Sources/CharkleCore/Import/LocalImportTransfer.swift:63`、`:147`、`Sources/CharkleCore/LiveCharkleEngine.swift:1926`。
4. 结果先显示 `已把 <moved> 项原文件移到废纸篓`；计数为正数时用全角 `；` 追加 `<unverified> 项与导入内容不一致，已保留原文件` 和 `<failed> 项无法移到废纸篓，已保留原文件`，有任一未移动计数则使用警示样式。iOS 两处用 `「最近删除」`，失败数额外计入用户请求但没通过可移动筛选的去重文件 URL 项。iPad 堆叠拖入以实际创建记录核验，即使归入版本堆叠部分失败也会报告两类结果。参见 `Sources/CharkleApp/Services/LocalFileImportCoordinator.swift:82`、`ios/CharkleMobile/Stores/MobileAppStore.swift:2831`、`:2868`。

### 5.1 macOS 连接（索引）式本地导入与仅云同步上传

1. **零复制、零移动索引**：在 macOS 上，`LocalImportMode` 额外提供 `.link`（`连接`）。候选筛选 `LocalImportTransfer.linkableSources` 收集保护根与特殊归档包以外的常规文件和普通目录（允许只读卷上的文件，不要求 `isDeletableFile`；允许解析到保护根外的符号链接）。入库时走 `CaptureInput.linkedFileURL(URL)`，直接从源路径读取字节计算哈希、提取元数据并生成缩略图，**不**向 `<LibraryDataDir>/Originals/` 复制原件，也**不**移动或删除源目录原文件。
2. **本机书签与隐私隔离**：连接原件的路径保存在 `AssetRecord.linkedOriginalPath`（列入 `SyncOperations` 的 `AssetChanges.excluded`，严禁进入 `/.charkle/ops/*.jsonl` 同步流水），并在 `<LibraryDataDir>/LinkedOriginals/<UUID>.json` 保存标准化路径与 APFS 最小书签（配合短期内存缓存避免高频解析，且自动剔除已进入 `.Trash` / `.Trashes` 的文件）。同卷移动或改名后通过书签自动寻回并回写自愈路径。
3. **`storedOriginal` 与 `cachedOriginal` 边界**：`MediaPipeline.storedOriginal` 严格限定在 `Originals/` 目录内，所有写/改/删/淘汰操作（`installOriginal`、`renameCachedOriginal`、`removeOriginalEntry`、`removeFiles`、`evict`）仅作用于 `storedOriginal`，保证彻底删除素材或清理缓存时用户源目录原文件完好无损；`cachedOriginal` 在无库内副本时回退解析连接源路径，使快速预览、复制导出、外部打开、「在访达中显示」与云同步无缝读取原件。
4. **仅云同步携带原件**：在非云端模式（`!DriveTransportMode.isCloudBacked`，如 `localOnly` 本地文件夹扫描）下，物理投影跳过仅具连接原件的素材，确保原件只留在用户源目录；当启用云端同步后端（`isCloudBacked == true`：Google Drive Direct / Mount、iCloud Drive、WebDAV）时，同步引擎自动扫描未绑定云端文件 ID 的连接素材并直接从源路径上传原件（上传时核对并同步最新文件摘要），源端 macOS 仍不向 `Originals/` 落地冗余副本。
5. **修饰键与按需外改刷新**：macOS 拖拽释放支持 `⌥` 复制、`⌘` 移动、`⌘⌥` 连接，主窗口提供 `⌃⌥⌘V`「粘贴并连接」；`ask` 询问弹窗同时展示 `复制 / 移动 / 连接 / 取消`（只读源仅禁用「移动」）。不对外部任意目录建立常驻 `FSEventStream`（避免阻塞外置盘推出），而是在外部打开或选中连接素材且应用回到前台时静默执行 `refreshOriginalAfterExternalEdit`。

## 6. Windows 与 Android 实现映射

| 能力 | Windows | Android |
| --- | --- | --- |
| 原件与本机状态 | 延用 `windows/src-tauri/src/lib.rs:53` 选定的数据目录及 `Library.sqlite3`。改 `windows/crates/charkle-core/src/media/pipeline.rs:317` 的 `original_path`、`cached_original`、`install_original` 及其扫描、驱逐和删除调用点。 | 原件在 `filesDir/Charkle/Originals/`，由 `CharkleApplication.kt:41`、`android/rust/charkle-android-ffi/src/lib.rs:410` 打开同一 Rust Core 库。URI 及临时下载用 Kotlin 边界处理。 |
| 同步与冲突 | 在 `windows/crates/charkle-core/src/sync/engine.rs` 的 `sync_with_options`、`pull_ops`、`reconcile`、`upload_physical`、`sync_secondary_backend` 落实 §1；库启动/同步入口在 `windows/crates/charkle-core/src/engine.rs` 排空。 | 共用 Rust 实现；通过 `android/rust/charkle-android-ffi/src/lib.rs` 和 `CharkleRepository.kt:434` 把同步结果传给 `CharkleAppStore.kt:2789`，已排空时刷新详情与历史版本并提示。 |
| 外改监听 | 在 `windows/crates/charkle-platform-win` 接入 `ReadDirectoryChangesW`（子树、文件名/大小/最后写入事件）或 `FileSystemWatcher`。把路径事件交给 Rust Core 复核。在库启动后监听、关闭或切库时停掉；离线重放另接支持持久游标的文件系统日志（如 NTFS USN Journal），因目录监听本身无重放历史。断档、日志换代和不支持日志的文件系统须保留保守降级。 | 外部打开给 app 私有原件发短期只读 URI。外部应用通常另存副本，既不能可靠地原位写入该文件，也没有覆盖任意提供方的保存事件；适用范围是共享 Core 的内容同步和用户导入的新版本。 |
| 系统打开和改名 | 通过 `windows/crates/charkle-core/src/engine.rs:4072` 取实际原件路径，`windows/src-tauri/src/commands/native.rs` 调用 Shell `ShellExecuteExW`（`open`）。统一 `GalleryAssetContextMenu.tsx`、`AssetCard.tsx`、`CompactIndexGalleryView.tsx`、`GalleryFilmstripView.tsx`、`GalleryRingView.tsx`、`InspectorView.tsx`、`MoodboardStudioView.tsx`、`TopEdgeDropShelf.tsx` 的菜单、双击和标题提交。 | 扩展 `AssetDetailScreen.kt:801` 的现有外部打开入口并接标题联动，复用 `CharkleAppStore.kt:968` 的原件解析、`RichMediaViewers.kt:801` 的 `openFileInExternalApp`（`Intent.ACTION_VIEW`， MIME + `FileProvider` 的 `content://` + 临时读授权）。沿用 `MasonryGalleryScreen.kt` 的单击详情，触屏双击缩放保留现有手势。app 私有缓存按 §4 本地移动；执行 SAF 后端文件改名时用 `DocumentsContract.renameDocument`、检查 `FLAG_SUPPORTS_RENAME`，用返回 URI 和重新查询的名称更新本机绑定。 |
| 本地导入入口 | `windows/src-tauri/src/commands/assets.rs:37` → `windows/crates/charkle-core/src/engine.rs:1217`；统一 `windows/ui/src/App.tsx:318` 的文件 drop、侧栏/画布、`QuickCaptureModal.tsx:138`、`windows/src-tauri/src/desktop.rs:755` 的货架、原生剪贴板 `CF_HDROP` 和 `App.tsx:1220` 的粘贴。保留内部剪切、浏览器和截屏采集分流。 | `CaptureSheet.kt:158` 的 `OpenMultipleDocuments` → `CharkleAppStore.kt:2122` 的 `ingestContentUris` → `CharkleRepository.kt:356` 的 `ingestLocalFiles`。携原始 URI 与授权完成后处理。在用户选取文件、支持的拖放入口收集意图。`ShareReceiveActivity.kt`、照片和相机沿用复制采集。 |
| 安全回收 | 复用原生层，使用 `IFileOperation` 显式 `FOFX_RECYCLEONDELETE`（撤销记录可用 `FOF_ALLOWUNDO`），或 `SHFileOperationW` + `FO_DELETE` + `FOF_ALLOWUNDO` 且传完整路径。核对实际完成、取消和回收能力，失败保留；禁用永久删除回退。另存为兄弟也走可恢复回收。 | 对 API 30+ 可定位到具体 MediaStore 行的 URI 用 `MediaStore.createTrashRequest(resolver, uris, true)`，收到 `RESULT_OK` 才计成功。SAF `DocumentsContract.deleteDocument` 受 `FLAG_SUPPORTS_DELETE` 及授权限制且该标志仅意味着支持删除；只有明确支持可恢复回收的提供方才可用于 move。提供方另有显式回收能力时可接该能力；通用永久删除或撤销授权时保留源并提示。 |
| 本机设置与游标 | `localImportMode` 与 `renameFileWithTitle` 放本机应用偏好；首次引导与设置共享该值。监听游标按库根和卷/日志身份存本机状态，待处理队列清空再推进。 | 两项偏好放 `CharkleAppStore.kt:516` 对应的 `charkle_ui_prefs`；SAF 能力及 URI 留在本机。仅按操作需要持有 URI 授权，临时 staging 路径与原始 URI 独立。 |

Android 表中的 Kotlin 文件位于 `android/app/src/main/java/com/charkle/android/`，Windows UI 文件位于 `windows/ui/src/`。两端的 `migration.readableOriginalsV1`、`sync.pendingConflictStacks`、后端库存/捕获快照、待推队列和缓存触碰记录存各库的 SQLite；`.charkle-preserved-siblings` 随本机 UUID 目录。传给远端的仍是资产字段及操作，系统路径、监听游标和导入偏好留在本机。

### 6.1 Windows 文件系统和修饰键

- 本机磁盘组件在 §2 的基础上处理 Win32 文件名约束（`< > " | ? *`、尾随点/空格、DOS 保留设备名、大小写等价及长路径）。定义稳定、可逆查找的映射并按实际落盘名比较本地冲突；这些附加磁盘规则只作用于本机路径。显式标题改名和同步仍使用 §4 和 §1 的逻辑名称。
- 外部文件 drop 采用 Ctrl 指定复制、Shift 指定移动，释放时读取 OLE 键状态。Ctrl+Shift 按已有链接约定处理；Alt 常用于链接或应用菜单，不用作移动键。无单独复制/移动意图时跟随偏好。移动导入由目标在核验成功后执行回收；OLE 返回值需要防止来源提前删除文件。主窗口 `Ctrl+V` 跟随偏好，提供明确的 `粘贴并移动` 命令，快捷键候选 `Ctrl+Alt+V` 需确认与现有快捷键、AltGr 和 IME 的兼容。参见 [OLE 拖放键状态](https://learn.microsoft.com/en-us/windows/win32/api/oleidl/nf-oleidl-idroptarget-dragenter)、[Shell 打开](https://learn.microsoft.com/en-us/windows/win32/api/shellapi/nf-shellapi-shellexecuteexw)、[文件变化通知](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-readdirectorychangesw)、[可回收操作标志](https://learn.microsoft.com/en-us/windows/win32/api/shobjidl_core/nf-shobjidl_core-ifileoperation-setoperationflags)、[旧 Shell 回收接口](https://learn.microsoft.com/en-us/windows/win32/api/shellapi/nf-shellapi-shfileoperationw)。

### 6.2 Android 来源能力

- 导入前按来源类型与 URI 授权记录候选，导入后通过原始 URI 重读并校验稳定性和 SHA-256；仅重读暂存副本无法证实来源仍相同。目录只在 provider 能完整枚举、核对、回收时允许整树移动。用户取消系统回收提示、能力未知或权限失效时报告为保留源。Android 侧使用系统实际提供的回收称谓。参见 [DocumentsContract](https://developer.android.com/reference/android/provider/DocumentsContract.html)、[MediaStore](https://developer.android.com/reference/android/provider/MediaStore)、[FileProvider](https://developer.android.com/reference/androidx/core/content/FileProvider)。
- 对私有原件继续使用共享 Core 的文件名映射。SAF 重命名只用于已授权的文档或用户选定的同步根路径；返回新 ID/URI 时更新本机映射，保留资产 UUID。移动导入的 URI 与库内资产是不同对象，标题变更仅重命名库内原件或其同步投影。

## 7. 必须通过的移植测试

以下用例名对应 `Tests/CharkleTests/<suite>.swift`。两端共享用例进入 Rust 测试；系统交互分别覆盖 Windows 原生层/前端测试和 Android Kotlin/设备测试。Apple 参照用例及下列显式边界均应进入验收。

### 7.1 Windows 与 Android 共用 Core

- [ ] `ReadableOriginalsLayoutTests.storageNames`、`ignoredCandidates`、`importsWithReadableName`。断言非法字符、前导点、有效扩展名大小写、超长 Unicode、空名回退；过滤编辑器杂项；导入路径为 UUID 目录下可读名，记录和字节正确。
- [ ] `readsBothLayouts`、`resolvesRenamedOriginal`、`cacheStatsUseExactStorageName`。断言旧布局读取无副作用、新精确名优先于更新的兄弟文件；验证旧精确名优先于目录猜测、最新 mtime 和同 mtime 文件名排序。
- [ ] `migrationRetriesPartialFailure`、`migratesExtensionlessAndPrefersNew`、`replacesAndRemovesOriginals`、`evictionRemovesOriginalDirectory`。断言含废纸篓记录、同卷字节不变、失败重试标记、无扩展名中断回退、两种布局共存、新件优先、替换移除旧件和杂项清扫。模拟受保护目标和缓存目录无候选兄弟。
- [ ] `OriginalOpenAndRenameTests.renameLocalOriginal`、`renameCloudOnlyOriginal`、`renameBoundaries`、`renameCollisionDoesNotOverwrite`。断言标题和文件名是独立提交，改名只提交位置 delta；缓存字节与哈希不变，无本地缓存不创建文件；书签与普通 title patch 保持文件名，重名保住两个文件。
- [ ] `RenameSyncTests.mountedRenameAndCollision`、`inMemoryRename`。断言同 ID 改名、纯移动遇同名文件不覆写、并行移动同一目标父目录名称唯一、长文件名后缀仍可安装、实际名称和 URL 回写。把替换且改名分支也纳入测试。
- [ ] `DriveSyncTests.pendingContentReplacesOriginal`、`secondaryContentReplacement`。断言非书签内容保护与发布、原绑定新字节、主副后端各自绑定、无回传循环；补测多种媒体、按需下载不覆盖待推原件、远端文件未修改及远端 HLC 更新的用户字段仍合并。
- [ ] `concurrentContentVersions`、`conflictRecoveryAtLaunch`。断言本地和远端各自较新时均保留可读取的字节、原 ID 和副本新 ID；本地队列/驱逐保护、重启排空、主版、精确非主版说明、第二轮上传以及其他设备收到同组记录。补测同时间、远端时间未知、同哈希跳过、书签不生成副本、已分组重试不重编号。
- [ ] `missingPendingContent`、`changedAgainPendingContent`、`SyncFastPathAndCooldownTests.conflictDownloadRetry`。断言缺文件/字节已变的内容替换跳过，其他资产继续；冲突下载失败保留旧远端字节和待推项，重试恢复并只创建一份副本。补测库存提交前中断及待办部分排空后重启。
- [ ] `ExternalEditRefreshTests.evictionKeepsUnrefreshedEdit`、`evictionKeepsSavedCopy`、`deletionTrashesSavedCopy`、`failedTrashKeepsSavedCopy`、`evictsJunkOnlyDirectory`。断言原件实际变动时保护缓存，另存为兄弟保留但驱逐后不重新解析，显式实体删除调用适用平台的兄弟回收方式，失败保留；杂项目录可清理。验证离线固定、在用租约、待推内容和未绑定冲突资产。

### 7.2 Windows 原生层与交互

- [ ] `ExternalEditRefreshTests.refreshesEditedImage`、`ignoresRecentInternalWrites`、`memoizesVerifiedState`、`mergesAfterConcurrentUserEdits`、`keepsPreviousStateOnRenderFailure`、`recordsHashForPreviewlessFormat`、`ignoresUnrefreshableAssets`、`mapsWatcherPaths`。断言修改后图像/派生数据与待推操作刷新、15 秒排除、已核验状态才快跳、并发用户字段保留、存在旧图时半写保存不提交、无旧图仍同步哈希、已删/书签/缺文件跳过，只监听直接候选路径。验证 2 秒去抖、支持日志的卷在重启后重放、日志断档降级。
- [ ] `OriginalOpenAndRenameTests.doubleClickRouting`。测试设计文件和非 PDF 文档外开，PDF/图像仍速览，空格/回车/显式速览由原事件处理。验证关联程序不存在的回退、云端原件下载、堆叠主版/具体行、多选去重、检查器和货架菜单。
- [ ] `LocalImportTransferTests.filtersMovableSources`、`movesOnlyMatchingFiles`、`movesVerifiedFolderOnceIgnoringSystemFiles`、`movesOnlyVerifiedFilesInPartialFolder`、`reportsTrashFailureAndLeavesFileInPlace`。覆盖保护根内及祖先、临时文件、reparse point/符号链接、快照变化、无权限、整目录与部分、杂项例外、失败回执和真实可恢复回收。
- [ ] `preferenceDefaultsAndPersists`、`mapsOnlyOptionAndCommand`、`backgroundAskCopiesAndOverridesWin`、`routesNotchAndClipboardThroughBackgroundSurface`。移植断言到 Windows 键位与后台入口，分别测试 Ctrl/Shift、组合键、显式粘贴移动、问询取消与记忆、后台默认复制、内部剪切及文本/IME 响应。真机覆盖原生文件 drop 与无可回收能力的卷。

### 7.3 Android 权限、提供方与交互

- [ ] 移植 `LocalImportTransferTests` 的候选/核验、整目录/部分目录、回收失败、默认与偏好持久化、后台复制断言到 SAF/MediaStore。测试只读及撤销权限、URI 授权结束、重新读取字节不符、空入库结果、系统回收取消、提供方只有 delete 能力、成功结果和保留源的计数。真实提供方至少验证支持回收的一种和只读或不支持回收的一种。
- [ ] 移植 `OriginalOpenAndRenameTests` 的打开和标题提交断言到详情菜单。核验可读名、MIME、临时读授权、按需下载失败提示，应用无处理者时能返回详情；点击与缩放手势保持。校验 SAF 返回新 URI 或调整名称时的库映射；标题取消只保持原文件名。
- [ ] 在 Android/Windows 与 Swift 端双向同步同一测试库，验证内容替换、恢复后的堆叠、时钟顺序及改名后文件身份。Android 走共享同步 Core 并在 UI 显示冲突堆叠结果，设备用例验证只读外开另存的副本可由用户主动导入为版本。


### 7.4 移植时以实现为准的计划差异

| 计划位置 | Swift 实际行为 |
| --- | --- |
| PRD R1、R4 与 design §1、§5 的布局清理及另存为 | 已知精确名优先，旧精确路径先于目录猜测。驱逐只移除被解析成原件的文件，记录并保留其他候选；macOS 实体删除时把候选兄弟送入废纸篓。精确路径缺失且兄弟未标记时，仍可能落入最新候选回退。 |
| PRD R4 与 design §5 的 mtime 快筛、失败重试 | 快筛仅信任本进程已验证的文件状态；缺少旧 grid 图时，渲染失败仍可提交稳定字节的哈希与大小。事件回放断档跳过，进程重启会重放尚未确认的事件批次。 |
| design §5 的冲突副本上传 | 当前轮的投影输入在冲突副本写入前已取快照，原远端文件可在本轮替换，副本随下一轮投影。库存竞态与失败处理见 §1。 |
| PRD R3、R5 与 design §3、§6 的移动筛选与回执 | 排除包含保护根的祖先目录。整目录回收需至少一个匹配文件并复扫快照。iOS 询问按请求 URL 计数，回执分核验失败与无法回收两类；来源筛选失败也计入无法回收。 |
| design §8 的缓存路径恢复 | 文件名与缓存路径暂不一致时能回退读取。一次迁移只处理平铺旧布局，已完成的迁移不会再执行。 |
