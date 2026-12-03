# 批量原文件导出、云端单次交付与下载活动跨端同步规范

> **参考实现**见 `dev` 的 `56316de`、`67564ef` 以及后续审查加固提交 **`82d85c2`**（原件缓存优先级与全后端 SHA-256 强校验、重入等待不漏交付、下载与交付双阶段状态分离、单次拖放幂等汇总提示）。Windows 与 Android 共用 Rust Core（`windows/crates/charkle-core`），系统拖放、剪贴板、分享面板与活动浮层由各端原生实现。
>
> **前置规范**：本规范建立在 [可读原文件、外部编辑与本地导入跨端同步规范](ORIGINALS_AND_IMPORT_SYNC_SPEC.md) 的 `Originals/<大写 UUID>/<可读原文件名>` 存储布局与主副后端原件校验规则之上，不新增或修改 `/.charkle/` 同步线协议字段。建议双端在落地可读原文件布局时一并实现或紧接实现本规范。

---

## 1. 共用核心规则：选择解析、防误发、缓存租约与并发下载

### 1.1 无数量上限、主版本去重与严禁缩略图冒充原件

1. **去掉数量上限**：画廊多选拖出、剪贴板文件拷贝/剪切、移动端多选批量分享必须完整导出用户选中的每一项，严禁截断（如早期 32 项上限）。开始拖动时严禁发起同步网络请求或执行逐项 SQLite 写入，选 1,000 项也必须立即进入系统拖放会话。参见 `Sources/CharkleCanvas/VirtualizedMasonryView.swift`、`Sources/CharkleCore/Media/OriginalExport.swift:4`。
2. **版本堆叠主版去重与选择顺序保持**：
   - 默认导出（`preferStackPrimary == true` / `exactVersion == false`）先将每个选中资产 ID 映射为其版本堆叠主版本（`AssetVersionStackMetadata.resolvePrimaryAsset` / `LiveCharkleEngine::resolve_primary_stack_asset`，优先 `isPinnedPrimary == true`，否则最高 `versionNumber`），再按**原选择顺序**对主版本 ID 去重，确保同一堆叠只导出一次且绝不误发未定稿历史版本。
   - 针对「历史版本」列表中某一具体版本行的显式拷贝/拖出/分享（`exactVersion == true`）保留该具体版本 ID，仍按顺序去重。参见 `Sources/CharkleCore/Media/OriginalExport.swift:4`、`Sources/CharkleApp/Stores/LibraryStore.swift:1551`。
3. **严禁用预览图或缩略图冒充原件（双端现有缺陷必改项）**：
   - 凡是拥有真实原件的素材（`image`、`animatedImage`、`video`、`audio`、`document`、`designFile`、`model3D` 以及已原位绑定本地/云端视频文件的 `webBookmark`），当本机尚未缓存原件或按需下载失败/超时时，拖出、剪贴板文件拷贝、系统分享与外部应用打开**绝不允许**回退到 `Preview1400` 或 `Grid520` 缩略图（`<UUID>.jpg`）。
   - 纯在线网页书签（`mediaKind == webBookmark` 且未绑定视频原件）沿用各端链接导出语义（分享 URL 文本或浏览器打开），不伪造图片原件。
   - **严禁未核验的同步目录同名文件抢占选中素材原件（`82d85c2` 必守规则）**：
     - 剪贴板拷贝与拖出解析本机原件时，**必须优先**使用选中素材自身的 `cached_original_path`（`Originals/<UUID>/` 缓存或已绑定的本机连接原件）；Windows 当前 `original_downloads.rs:1447` 与 `commands/native.rs:109` 已仅查 `cached_original_path`，后续任何入口若引入同步目录路径（如 `<localLibraryPath>/<Folder>/<fileName>`）作为回退候选，必须在后台核验该路径为常规文件且实时计算的 `SHA-256 == asset.content_hash`（`!asset.content_hash.is_empty()`）后才允许使用，严禁仅凭 `exists()` 把同步目录里同名但内容不同的文件拷入剪贴板。

### 1.2 内存缓存租约（`OriginalCacheLease`）与单事务批量触碰

1. **导出期防驱逐租约（`OriginalCacheLease`）**：
   - 批量下载或准备大体积原件时，后下载完成的项触发 `cache_stats_and_evict` 可能在用户松手、粘贴或完成系统分享前把同一批次早先就绪的原件按容量上限驱逐掉（Rust Core 现有的 `recently_active_original_ids` 仅面向流式播放短窗口，不足以覆盖长耗时大批量导出与留驻剪贴板）。
   - 在 `windows/crates/charkle-core` 新增与 `PlaybackLeases` / `OriginalCacheLease` 等价的引用计数/令牌租约集合（参见 `Sources/CharkleCore/Media/MediaPipeline+Cache.swift:5`、`:15`，`Sources/CharkleCore/LiveCharkleEngine.swift:3459`）：
     - 在查询缓存路径之前先对本批次全部目标资产 ID（含本机已缓存与待下载项）申请租约。
     - `cache_stats_and_evict_with_report` 的候选筛选与逐文件删除前均原子检查活跃租约集合，被租约持有的原件一律跳过驱逐。
   - **各场景租约生命周期**：
     - **桌面拖出**：拖动开始前申请，拖动会话结束后延迟 **60 秒**释放（覆盖接收方在松手后异步读取文件流或拷贝文件的时间窗口）。
     - **桌面剪贴板拷贝/剪切（`Ctrl+C` / `Ctrl+X`）**：准备开始时申请；写入系统剪贴板后持续持有，直到检测到系统剪贴板序列号变化（Windows `GetClipboardSequenceNumber()`，复用 `clipboard.rs` 的 `AddClipboardFormatListener` 或每 5 秒轮询）或下一次拷贝覆盖时释放；若准备被取消或全部失败则立即释放。参见 `Sources/CharkleApp/Stores/LibraryStore.swift:1800`。
     - **Android 分享与外部打开**：准备开始时申请；调用 `startActivity(Intent.createChooser(...))` 后保留 **5 分钟**（或至下一次分享覆盖/进程退出），确保外部接收应用在后台异步读取 `FileProvider` `content://` 流期间原件不被清理。
2. **单事务批量触碰（`touch_originals_batch`）**：
   - 在 `LibraryDatabase`（`windows/crates/charkle-core/src/db/library_db.rs:2225`）新增单事务批量更新 `original_cache` 访问时间的方法（对应 `LiveCharkleEngine.touchCachedOriginals(_:)`，`Sources/CharkleCore/LiveCharkleEngine.swift:3463`）。
   - 剪贴板拷贝/剪切与批量分享对已命中的本机原件只执行**一次**批量事务写入，不再逐项串行写库；开始拖动时**零数据库写入**（完全靠内存 `OriginalCacheLease` 保护）。

### 1.3 按资产去重的多消费者下载、有界并发与字节进度

1. **Core 层按资产单飞复用与按消费者取消**：
   - 将 `LiveCharkleEngine::original_path_or_download`（`windows/crates/charkle-core/src/engine.rs:4072`）从单纯的互斥锁升级为多消费者共享传输表（对应 `DriveSyncEngine.OriginalTransfer`，`Sources/CharkleCore/Sync/DriveSyncEngine.swift:87`、`:1033`）：
     - 同一资产被多个批次同时请求时（例如拖出预下载进行中，接收方又发起流读取或用户按了 `Ctrl+C`），复用同一个底层下载任务，每名调用者登记独立的 `consumer_id`。
     - 新加入的消费者立即重放最近一次已收到的 `(received_bytes, expected_bytes)` 样本，后续进度样本严格单调递增并以约 **100 ms** 节流广播（参见 `Sources/CharkleCore/Sync/OriginalDownloadProgress.swift:22`、`Tests/CharkleTests/AuditSyncAndImportRegressionTests.swift:79`）。
     - 取消某一批次/消费者时仅移除其自身的 `consumer_id`；**仅当最后一个活跃消费者也撤回时**才取消底层网络请求。若旧底层任务正在响应取消收尾时又有新消费者到达，等待旧任务退出后立即拉起新传输，绝不把旧取消错误传染给新消费者（参见 `Sources/CharkleApp/Services/OriginalDownloadCenter.swift:276`、`DriveSyncEngine.swift:1038`）。
2. **传输层字节级进度上报**：
   - 在不破坏 `DriveTransport` 现有调用方的前提下（可用 `tokio::task_local!` 进度回调或可选带进度参数默认转发），为 `DirectApiTransport::download_file`（`windows/crates/charkle-core/src/sync/direct_api.rs:478`）与 `WebDavTransport::download_file`（`windows/crates/charkle-core/src/sync/webdav.rs`）在 `resp.chunk().await` 循环中上报累计字节数与 `expected` 总字节数。
   - 支持断点/Range 响应换算：`200 OK` 取 `min(bytes, total)`，`206 Partial Content` 取 `offset + min(bytes, total - offset)`（`OriginalDownloadProgress.swift:9`）。本地目录、挂载盘或无法低成本取得字节进度的后端自动回退为按项进度。
   - 下载落盘与校验必须对**主后端与副后端统一执行 SHA-256 强核验**（`82d85c2` 必改项，对应 `Sources/CharkleCore/Sync/DriveSyncEngine.swift:1099-1135`）：
     - **Windows / Android 共用 `charkle-core` 现存缺陷**：`windows/crates/charkle-core/src/sync/engine.rs:2128-2136`（`download_original_with_override`）目前仅在 `remote_file_id_override.is_some()`（副后端）时核对了 `actual_hash != asset.content_hash`，`library_db.rs:3019-3030`（`install_downloaded_original_tx`）仅在存在本地待推内容 op 时核对哈希，导致主后端远端文件在下次同步前被外部替换后，按需下载会直接安装并向 `Ctrl+C`/拖出交付与 `AssetRecord.content_hash` 不一致的文件。
     - **修复契约**：在 `download_file` 完成后、进入 SQLite 写事务前计算一次暂存文件的 `downloaded_hash`；在 `install_downloaded_original_tx` 事务内重新读取最新 `current`，若存在本地待推内容 op 且已有本机缓存则保留本机缓存，否则（无论主后端还是副后端）强制校验 `current.content_hash.is_empty() || downloaded_hash == current.content_hash`；不匹配时拒绝调用 `install_original` 保持缓存不动，并返回错误 `"原文件内容与素材记录不一致，请同步素材库后重试。"`（使多后端循环可继续尝试下一可用后端，或如实计入导出失败）。
3. **有界并发解析与不覆盖导出拷贝**：
   - 剪贴板与批量分享解析采用 `parallelism = 4` 的滑动窗口并发（`OriginalExport.resolve`，`Sources/CharkleCore/Media/OriginalExport.swift:16`）：仅在空出槽位时启动下一项下载，最终按原选择顺序输出成功列表与 `failed` 计数；批次一旦取消立即中止排队并返回空结果。
   - 任何需要由 Charkle 直接向外部目标目录落盘的路径（参见 `OriginalExport.copy` / `destination`，`OriginalExport.swift:54`）：先在目标同卷临时路径写完原件，再以排他重命名/创建（不覆盖已有文件）发布到目标文件名；若目标已存在同名文件，依次递增为 `名称 2.ext`、`名称 3.ext`（按字符边界截断 stem 以满足文件名长度上限），**严禁覆盖目标目录已有文件**。

---

## 2. 下载可观测性、精确交互文案与诊断日志

### 2.1 应用内下载活动面板（`OriginalDownloadCenter` + 底部浮层）

所有触发云端原件拉取的导出入口统一接入同一个应用级下载协调器（参照 `Sources/CharkleApp/Services/OriginalDownloadCenter.swift` 与 `Sources/CharkleApp/Views/OriginalDownloadActivityView.swift`）：

| 维度 | 统一契约与精确文案 |
| :--- | :--- |
| **来源标签（`Source`）** | 桌面端：`拖出到其他应用`、`拷贝到剪贴板`、`剪切到剪贴板`。Android：`分享到其他应用`、`用其他应用打开`（及跨窗拖出时的 `拖出到其他应用`）。 |
| **浮层位置与避让** | 底部浮层卡片（最大宽度 `440px` / `440dp`），下载进行中常驻不自动消失；当底部多选批处理栏可见时自动向上避让，绝不遮挡「已选 N 项」工具栏或底部导航胶囊。 |
| **总进度与速率估算** | 若已有字节进度且批次内所有项 `totalBytes > 0`（优先响应头 `expected`，回退 `asset.fileSizeBytes`），进度条按字节计算并显示 `<已完成>/<总数> 项 · <已传> / <总量>`；若部分项未知总大小但已有字节进度，显示 `<已完成>/<总数> 项 · 已下载 <已传>`；无字节进度时按项数计算并显示 `<已完成>/<总数> 项`。有字节进度时右侧等宽数字显示实时速率与纯中文预计剩余时间：`<速率>/s，约 <时长>`（时长格式固定为 `X 小时 Y 分` / `X 分 Y 秒` / `X 秒`，不随系统英文 Locale 变成 `1m 5s`）。 |
| **并发活跃项、交付阶段与明细（`82d85c2` 更新）** | 列出当前正在下载的文件名（中间省略截断）及单项进度条（或小型加载指示器 + 已用中文时长）。拖出批次需区分**下载阶段**（`hasPendingDownloads`）与**交付阶段**（`awaitingDelivery`）：当所有原件已下载完成但拖放流传输/`CF_HDROP` 交付尚未收口时，批次保持活跃不提前移除，右侧状态显示 `正在交付原文件…`（此时隐藏 `取消` 与关闭按钮）。提供整行可点击展开的 `下载明细`，每项优先展示交付结果：`写入失败（<原因>）`、`目标位置已有同名文件，已另存为「<文件名>」`、`交付超时`、`已取消`、`已交付`；尚未产生交付结果时展示下载状态：`等待`、`下载中`、`已下载`、`失败（<原因>）`、`已取消`。 |
| **取消、完成与失败留存（`82d85c2` 更新）** | 仅当 `hasPendingDownloads == true` 时右上角提供 `取消` 按钮；`!isActive` 时显示关闭按钮（无障碍标签 `关闭下载活动`）。全部成功且无交付异常时（非 `awaitingDelivery`）自动收起批次卡片：若存在实际完成交付项（`delivered > 0`）提示 `已导出 <N> 项原文件`，否则（如纯预下载/重试成功）在 `showsSuccessSummary` 时提示 `已下载 <N> 项原文件`。凡有**下载失败、交付超时、写入失败或同名改名**的条目均视为异常项保留卡片：`重试失败项` 按钮仅在存在可重试项（下载 `failed` 或交付 `timedOut`）时显示，点击后仅重下可重试项并保留纯写入失败记录供核查；`在画廊中选中失败项` 选中全部异常项。 |
| **后台最小化/边缘货架回执** | 当主窗口隐藏（如桌面端极简模式从顶边货架拖出/拷贝）时，货架状态条以 `>= 1s` 节流显示：`正在准备原文件 <已完成>/<总数>…`，下载完等待交付时显示 `正在交付原文件…`，结束时按实情显示 `已导出 <N> 项原文件` / `已下载 <N> 项原文件`、`<A> 项原文件下载失败；<B> 项原文件交付需处理`、`已取消原文件交付` 或 `已取消原文件下载`。 |

### 2.2 剪贴板拷贝、拖出与系统分享回执文案

1. **桌面端剪贴板拷贝（`Ctrl+C` / `⌘C`，统一全应用所有入口）**：
   - 画廊、紧凑视图、胶片条、环形视图、检查器、Jump Anywhere、情绪板、顶边货架统一走同一带回执封装（禁止各组件各自硬编码成功文案）。
   - 新的 `Ctrl+C` 或 `Ctrl+X` 立即取消上一次尚未完成的准备任务；提交剪贴板前核对请求代号（generation）与准备启动时的系统剪贴板序列号，防止慢速旧任务覆盖用户之后新复制的内容。
   - 精确提示文案（参见 `Sources/CharkleApp/Stores/LibraryStore.swift:1568`）：
     - 全部成功：`已拷贝 <N> 项素材到剪贴板`
     - 部分失败（警示样式）：`已拷贝 <N> 项素材到剪贴板；<M> 项原文件下载失败，未拷贝`
     - 全部失败（警示样式，**保持系统原有剪贴板内容不被清空**）：`原文件下载失败，没有拷贝任何素材`
     - 被取消或被新请求取代：静默退出，不弹错误提示。
2. **桌面端拖出异常与单次幂等汇总提示（`dragIncompleteToast`，`82d85c2` 更新）**：
   - **严禁因 2 秒定时器把同一次拖放拆成多次弹窗（Windows `original_downloads.rs:1148-1286` 必改项）**：
     - 协调器必须跟踪活跃交付计数 `pending_deliveries`（正在执行 `IStream` 读取/拷贝或 `CF_HDROP` 等待的项）与单次幂等锁 `finished: bool`，**同一次拖放全生命周期最多只汇总触发一次**（同时调用 `finish_delivery(batch_id, outcomes)` 更新活动面板）。
     - 收口时机（仅在 `drag_ended == true && !finished && pending_deliveries == 0` 时评估）：
       1. 若应用内落点（`dropped_in_app`）：直接标记 `finished = true` 收口，不弹外部失败提示。
       2. 若所有云端项均已产生终态 `outcome`（`outcomes.len() == tickets.len()`）：立即单次收口。
       3. 若目标**未接受**拖放（如 `DoDragDrop` 返回 `DROPEFFECT_NONE` 或无任何项被请求且空闲）：在 `drag_ended` 后 **2 秒**静默窗口到期且仍无请求/活跃交付时关闭请求窗口并单次收口。
       4. 若目标**已接受**拖放（如资源管理器异步 `IDataObjectAsyncCapability` 正在后台逐个拉取 `CFSTR_FILECONTENTS` `IStream`）：**不得**在 2 秒时提前截断播报！必须在每个 `LazyOriginalStream` 开始读取/打开时递增活跃交付、读至 EOF/`Drop`/出错时递减并记录结果，直至全部条目产生 `outcome`（或共享 **45 秒**请求窗口到期）后一次性汇总播报。
   - 多项原因按以下固定顺序以全角分号 `；` 连接（参见 `Sources/CharkleApp/Stores/LibraryStore.swift:1615`、`Sources/CharkleCanvas/MasonryDragExport.swift:466`）：
     - 下载失败：`<N> 项原文件下载失败，未导出`（警示）
     - **目标写入/流传输失败（与下载失败严格区分）**：`<N> 项原文件无法写入目标位置`（警示；例如原件已成功下载至本地缓存，但 `LazyOriginalStream` 本地读取或 `IStream::CopyTo` 写入目标 `dest.Write` 返回错误）
     - 松手等待文件地址超时：`<N> 项原文件还在下载，下载完成后再拖一次即可`（警示）
     - 承诺落盘遇同名另存：`目标位置已有同名文件，已另存为「<实际文件名>」`（警示）
     - 目标完全未请求云端流或延迟文件地址：`<N> 项原文件正在下载，下载完成后再拖一次即可` / `<N> 项原文件已下载，再拖一次即可` / `<A> 项原文件正在下载，<B> 项已下载，下载完成后再拖一次即可`（中性提示）。
3. **Android 分享与外部打开回执文案**：
   - 单项/多项分享全部就绪：直接拉起系统分享面板（`Intent.createChooser`），无需额外成功 Toast。
   - 多项分享部分失败（警示样式）：提示 `已准备 <N> 项原文件；<M> 项原文件下载失败，未分享`，同时将已就绪的 `<N>` 项交给系统分享面板，并在底部活动卡片保留失败项供重试或选中。
   - 分享全部失败（警示样式）：不拉起分享面板，提示 `原文件下载失败，没有分享任何素材`。
   - 外部应用打开失败（警示样式）：沿用 [可读原文件规范 §4.1](ORIGINALS_AND_IMPORT_SYNC_SPEC.md#41-打开原件) 的 `无法打开：原文件不可用`。

### 2.3 诊断日志

统一使用 `OriginalDownload` 日志分类（Rust `tracing` target `"OriginalDownload"`，macOS `Logger` category `"OriginalDownload"`）记录每项下载的开始、完成（字节数、耗时、后端类型）、失败原因、取消与拖放等待超时；遵循仓库隐私红线，不在可外发的公开遥测或崩溃摘要中裸露个人绝对路径。

---

## 3. Windows 平台实现映射（Win32 OLE + Tauri v2 + React 19）

| 模块 | 代码锚点与改造映射 |
| :--- | :--- |
| **共享核心导出与下载进度** | 在 `windows/crates/charkle-core` 新增 `OriginalExport`（主版顺序去重、有界并发 `resolve`、不覆盖同卷落盘）、`OriginalCacheLease`、批量 `touch_originals` 以及 `original_path_or_download` 的多消费者进度订阅与按消费者取消。保持零 Win32/Tauri 依赖，确保 Android UniFFI 共用。 |
| **应用级下载协调器与 IPC** | 在 `windows/src-tauri/src/` 维护 `OriginalDownloadCenter`，通过 Tauri 事件（约 `100ms` 节流）向主窗口与顶边货架广播批次快照，暴露取消批次与重试失败项命令；主窗口 `windows/ui/src/` 在底部挂载 Fluent 2 风格下载活动卡片（遵守 `prefers-reduced-motion` 与 `solidFallback` 降级），隐藏主窗口时联动 `TopEdgeDropShelf.tsx` 状态条。 |
| **单次拖出云端原件（OLE 虚拟文件 + 延迟 `CF_HDROP`）** | 改造 `windows/src-tauri/src/commands/native.rs:44`（`start_outbound_drag`）与 `windows/crates/charkle-platform-win/src/drag_out.rs`：删除 `Preview1400`/`Grid520` 缩略图回退，按主版顺序去重并立即申请 60 秒延展租约与后台预下载；全本机命中走现有极速 `SHCreateShellItemArrayFromIDLists` 路径，含云端未缓存项走下方 §3.1 复合 `IDataObject`。核查 `PointerDragContext.tsx`、`CompactIndexGalleryView.tsx`、`GalleryFilmstripView.tsx`、`GalleryRingView.tsx` 与 `TopEdgeDropShelf.tsx`，确保所有画廊视图与货架均传入完整多选 ID 列表且保留内部拖放去重（不在应用内落点误触发外部文件重复导入）。 |
| **剪贴板并发准备与序列号租约** | 改造 `windows/src-tauri/src/commands/native.rs:379`（`copy_assets_to_clipboard`）及剪切准备路径：本机命中走批量 `touch_originals` 快速路径，缺失项走 `OriginalDownloadCenter`（并发 4），支持新请求取消旧请求、写入前校验 `GetClipboardSequenceNumber()`、全部失败保留旧剪贴板，返回 `{ copied, failed, cancelled }` 并在 `windows/ui/src/` 统一渲染 §2.2 文案。单项图片继续同时写入 `CF_HDROP` 与 `CF_DIB`/PNG 位图。 |

### 3.1 Win32 OLE 复合 `IDataObject` 与悬停/松手死锁防护（关键工程约束）

macOS 实测证明：系统文件管理器在**鼠标尚未松开的悬停阶段**就会主动探针读取文件地址，若此时同步等待网络下载会直接卡死主线程；同时接收方分「支持虚拟文件流」与「只读本地文件路径（`CF_HDROP`）」两类。Windows 端含云端项的拖出必须在单次 `DoDragDrop` 中同时覆盖这两类接收方：

1. **全本机缓存快速路径**：所有导出项均已在本地磁盘时，继续使用现有的 `ILCreateFromPathW` + `SHCreateShellItemArrayFromIDLists` + `BindToHandler(BHID_DataObject)` 与 `IDragSourceHelper` 浮动缩略图（`drag_out.rs:492-546`），保持 `< 5ms` 启动与 `Alt+Tab` / `Win+Tab` 切窗拖放零回归。
2. **含云端项的复合 `IDataObject`（资源管理器走异步虚拟文件流）**：
   - 在 `IEnumFORMATETC` 中将 `CFSTR_FILEDESCRIPTORW` + `CFSTR_FILECONTENTS` 排在 `CF_HDROP` **之前**，声明 `CFSTR_PREFERREDDROPEFFECT` = `DROPEFFECT_COPY`，并实现 **`IDataObjectAsyncCapability`（`IAsyncOperation`）**（`GetAsyncMode` 返回 `VARIANT_TRUE`）。
   - `FILEGROUPDESCRIPTORW` 包含本次导出的**全部**条目（本机已缓存项 + 云端项，按选择顺序排列），每项填写经 Win32 本机文件名规则净化的可读文件名（平坦文件名，禁止含路径分隔符或 `..`）、`FD_UNICODE | FD_ATTRIBUTES | FD_PROGRESSUI`（已知 `file_size_bytes > 0` 时一并填写 `FD_FILESIZE` 与 64 位大小，让 Windows 资源管理器原生显示总字节进度条、速度与取消按钮）。
   - 资源管理器松手后通过 `IDataObjectAsyncCapability::StartOperation` 在**后台工作线程**按 `lindex` 请求 `CFSTR_FILECONTENTS`（`TYMED_ISTREAM`），`DoDragDrop` 立即返回、绝不阻塞 Charkle UI 线程：
     - 本机已缓存或预下载已完成的条目直接打开只读文件流返回。
     - 仍在下载的条目在后台 `IStream::Read` 中等待对应的 `OriginalDownloadTicket` 核验落盘完成后流式返回字节；若用户在资源管理器进度框或 Charkle 活动面板点击取消，返回 `HRESULT::from_win32(ERROR_CANCELLED)`（下载失败返回 `STG_E_READFAULT`），严禁产出 0 字节残缺文件或缩略图。
3. **仅支持 `CF_HDROP` 的桌面应用兼容（悬停零等待 + 松手受控消息泵等待）**：
   - `QueryGetData(CF_HDROP)` 返回 `S_OK`，使仅识别 `CF_HDROP` 的应用在悬停时显示可放下光标。
   - **悬停阶段严禁等待**：当 `GetData(CF_HDROP)` 被调用且物理主键仍处于按下状态（复用 `drag_out.rs:193` 的 `is_primary_mouse_down()`，基于 `GetAsyncKeyState` 与 `SM_SWAPBUTTON`）时，若仍有云端项未完成下载，**立即返回而不阻塞等待**（仅当此时全部条目恰好已全部下完才直接返回 `CF_HDROP`），彻底杜绝悬停经过窗口时卡死光标。
   - **松手阶段共享 45 秒截止时间与可重入 STA 安全消息泵（`82d85c2` 更新，Windows `drag_out.rs:264-270` 必改项）**：鼠标松开后（`!is_primary_mouse_down()`，即真实 `IDropTarget::Drop`）若目标请求 `GetData(CF_HDROP)`：
     - 同一次拖动共享单一 **45 秒**截止时间（从首次松手等待起算）。
     - **允许同一拖放会话内的 `GetData(CF_HDROP)` 重入泵消息，禁止返回 `E_PENDING` 漏交付**：Windows 当前 `drag_out.rs:265` 用布尔 `is_pumping` 把 STA 消息派发期间重入的第二次 `GetData(CF_HDROP)` 直接拒绝为 `Err(HdropResolveError::ReentrantPump)` -> `E_PENDING`，会导致重入请求直接失败漏交付且外层耗尽等待窗口。必须将 `is_pumping: AtomicBool` 改为 **`pump_depth: AtomicUsize` 深度计数**：重入的 `GetData(CF_HDROP)` 递增 `pump_depth`，共享同一个 `shared_deadline` 继续调用 `pump_slice` 直至批次就绪或截止时间到达（仅用 `pump_depth > 0` 阻止在等待期间开启**新的** `DoDragDrop` 拖放会话）。
     - 若调用发生在 Win32 UI STA 线程，严禁裸调阻塞锁卡死界面刷新与 COM 回调；以 `<= 50ms` 时间片调用 `MsgWaitForMultipleObjectsEx`（处理跨线程 `SendMessage`/COM 调度、`WM_PAINT` 与 `WM_TIMER` 以保持 WebView2 下载活动面板实时刷新，同时过滤掉新的鼠标点击与键盘输入消息），直至本批次下载完成或到达 45 秒上限。
     - 全部就绪则构建真实原件路径的 `CF_HDROP` 交付；若超时或失败，绝不塞入缩略图（将各项结果记录为 `Delivered` / `TimedOut` / `Failed` / `Cancelled` 并通知 `OriginalDownloadCenter` 更新明细，汇总提示按 §2.2 单次发出）。

---

## 4. Android 平台实现映射（Kotlin + Compose M3 + UniFFI）

| 模块 | 代码锚点与改造映射 |
| :--- | :--- |
| **UniFFI 桥接（`android/rust/charkle-android-ffi/src/lib.rs`）** | 暴露共享 Rust Core 的原件缓存租约（申请/释放令牌）、批量 `touch_originals`、主版顺序去重，以及带 `consumer_id` 取消和单调字节进度回调（或通过 `subscribe_events` 推送节流后的 `OriginalDownloadProgress` 事件）的按需原件下载接口，严禁阻塞 Kotlin 主线程。 |
| **修复严格原件解析（`CharkleAppStore.kt:968`）** | 新增严格原件解析入口 `resolveStrictOriginalFile(assetId)`（或拆分现有 `resolveOriginalFile`）：仅返回经核验的本机原件或通过下载协调器拉取成功后的真实原件，**彻底移除第 984 行对 `mediaPathCache.originalOrThumbPath(assetId)` 的缩略图回退**。将 `AssetDetailScreen.kt:374`（分享）、`:808`（用其他应用打开）、`DocumentVersionStudio.kt:344` 与 `VersionHistorySection.kt:492` 全部切到严格原件解析。 |
| **画廊多选批量分享与单项分享统一** | 在 `AdaptiveRootShell.kt:1445`（`M3MultiSelectConnectedToolbar`）与 `:1545`（平板 `M3MultiSelectSupportingPane`）非回收站态新增 `分享` 按钮（无数量上限），与 `AssetDetailScreen.kt:364` 共用统一的批量分享管线：主版顺序去重 → 申请 5 分钟 `OriginalCacheLease` → 本机命中项单事务批量 touch → 缺失云端项经下载协调器 4 并发拉取 → 构建 `FileProvider` URI 列表拉起系统分享面板。 |
| **FileProvider 可读文件名与多文件权限传递** | 复用 `android/app/src/main/res/xml/file_paths.xml` 已声明的 `<files-path name="charkle_library" path="Charkle/" />`，指向可读原件布局 `Originals/<UUID>/<storageFileName>`，使接收方通过 `OpenableColumns.DISPLAY_NAME` 读到真实原文件名与扩展名。1 个文件发 `Intent.ACTION_SEND`，`>= 2` 个文件发 `Intent.ACTION_SEND_MULTIPLE`（`putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)`），**同时构造包含全部 URI 的 `ClipData`** 并附带 `Intent.FLAG_GRANT_READ_URI_PERMISSION`（确保 Android 10–16 系统 Chooser 将临时读授权完整传递给所有条目），同构媒体设具体主类（如 `image/*`），混排设 `*/*`。纯在线书签单项发 `text/plain` 链接；全选纯在线书签多项合并发换行分隔链接；含真实原件素材时导出原件文件并按 §2.2 提示失败计数。 |
| **M3 下载活动浮层与分屏拖出** | 在 `AdaptiveRootShell.kt` 与 `AssetDetailScreen.kt` 挂载 Material 3 Expressive 底部下载活动卡片（最大宽度 `440.dp`，自动避让多选浮动坞、底部 4 栏胶囊与系统手势栏），完整支持 §2.1 的字节/项数进度、速率与中文剩余时长、可展开 `下载明细`、`取消`、`重试失败项` 与 `在画廊中选中失败项`。平板/折叠屏支持跨窗口 `startDragAndDrop` 时，严禁把未缓存云端项填充为缩略图 URI。 |

---

## 5. 必须通过的移植测试清单

以下测试对应 macOS 参照实现 `Tests/CharkleTests/OriginalExportTests.swift`、`OriginalDownloadCenterTests.swift`、`DirectAPITransportTests.swift` 与 `AuditSyncAndImportRegressionTests.swift`。

### 5.1 Windows 与 Android 共用 Rust Core（`windows/crates/charkle-core/tests/`）

- [ ] **`deduplicates_primaries_in_selection_order_without_cap`**：验证 100+ 选中项（含多版本堆叠、已固定主版 `isPinnedPrimary` 与重复项）保持选择顺序去重且无 32 项截断；`exact_version = true` 时保留指定历史版本。
- [ ] **`concurrent_resolution_keeps_order_bounds_parallelism_and_cancels`**：验证 `parallelism = 4` 下并发峰值不超过 4、返回结果严格保持输入顺序、单项失败准确计入 `failed`、取消后立即停止后续调度并丢弃半成品结果。
- [ ] **`non_overwriting_export_copy_uses_numbered_siblings`**：验证并发导出到已有同名文件的目录时原文件字节完好无损，新文件生成 `名称 2.ext`、`名称 3.ext`，超长 UTF-8 文件名按字符边界安全截断。
- [ ] **`original_cache_lease_protects_batch_from_eviction`**：验证缓存上限极小时，持有 `OriginalCacheLease` 的导出资产在 `cache_stats_and_evict`（含后续大文件下载触发的自动清理）中不被驱逐，释放租约后恢复正常 LRU 驱逐；验证 `touch_originals` 单事务批量更新时间。
- [ ] **`multiplexed_original_transfer_shares_progress_and_isolates_consumer_cancel`**：验证两个消费者同时请求同一云端资产时底层只发起 1 次传输，后加入者立即收到历史最新字节进度且后续进度单调递增；取消消费者 A 不中断消费者 B；取消最后一个消费者立即中止底层下载；Range `206` 与 `200` 均准确上报累计字节与总大小。
- [ ] **`primary_and_secondary_on_demand_download_rejects_hash_mismatch`（`82d85c2` 新增）**：清理本机缓存后，在下次同步前篡改/替换**主后端**远端同 ID 文件字节，断言 `original_path_or_download` 拒绝安装哈希不匹配的暂存文件、保持 `Originals/` 未污染并返回不一致错误（`Ctrl+C` 与云端拖出均计入失败，绝不交付旧记录以外的错版字节）。

### 5.2 Windows 原生层与桌面交互（`charkle-platform-win` + `windows/ui`）

- [ ] **OLE 复合 `IDataObject` 与重入/双阶段交付测试（含 `82d85c2` 回归）**：
  1. 验证含云端项时 `IEnumFORMATETC` 将 `CFSTR_FILEDESCRIPTORW`/`CFSTR_FILECONTENTS` 排在 `CF_HDROP` 之前且启用 `IDataObjectAsyncCapability`；
  2. 验证**悬停后立即松手**（`is_primary_mouse_down() == true` 返回 `HoverPending` 后紧接 `is_primary_mouse_down() == false`）第一次放下读取即正常交付真实原件路径；
  3. 验证**主线程 STA 重入请求**（第一个 `GetData(CF_HDROP)` 正在 `pump_slice` 期间重入发起第二个 `GetData(CF_HDROP)`）在共享截止时间内继续推进并在原件就绪后双双成功返回路径，不返回 `E_PENDING` 也不空耗整个超时窗口；
  4. 验证原件下载成功但流传输/写入失败记为 `WriteFailed`（面板保留卡片并显示 `写入失败（…）`，Toast 报 `N 项原文件无法写入目标位置` 而非 `原文件下载失败`），`CF_HDROP` 超时在面板明细显示 `交付超时` 且支持点 `重试失败项`；
  5. 验证同一批拖动中两项相隔 `> 2s` 先后结束/失败时，全程**只弹一次**合并后的汇总 Toast（替换旧的两段式分批断言）。
- [ ] **剪贴板并发准备与竞态测试**：验证连续两次 `Ctrl+C`（第一次慢、第二次快）最终剪贴板严格保留第二次结果；外部应用在准备期间改写剪贴板时不覆盖外部剪贴板；全部下载失败时旧剪贴板保持不变；全部成功/部分失败/全部失败提示文案与 §2.2 逐字一致。
- [ ] **Windows 真机端到端验收**：
  1. 画廊全选 75+ 项混合素材（含至少 2 项仅在云端的原件）一次拖入资源管理器空文件夹：全部原件完整落盘、SHA-256 与 `content_hash` 一致、资源管理器显示原生复制/下载进度、Charkle 底部活动面板实时刷新且不遮挡多选栏。
  2. 将仅在云端的素材拖入只接受 `CF_HDROP` 的测试窗口或第三方应用：悬停经过窗口时光标与界面零卡顿，松手等待下载完成后一次拖动直接收到原件。
  3. 全选 75+ 项混合素材按 `Ctrl+C` 再到资源管理器 `Ctrl+V`：全部原件完整粘贴；验证顶边货架在极简模式下的拖出与进度提示；跑通 `pwsh -NoProfile -ExecutionPolicy Bypass -File windows/scripts/verify-windows.ps1`。

### 5.3 Android 权限、分享与交互（`charkle-android-ffi` + `android/app`）

- [ ] **严格原件解析与零缩略图回退单测**：模拟云端下载失败或断网，断言 `resolveStrictOriginalFile` 返回失败，详情分享、多选批量分享与「用其他应用打开」均**不会**把 `grid520`/`preview1400` 缩略图传入 `FileProvider` 或 `Intent`，并弹出准确警示文案。
- [ ] **多选批量分享与活动面板状态测试**：验证 50+ 项多选（含版本堆叠与云端项）去重、4 并发拉取、`ACTION_SEND`（单项）与 `ACTION_SEND_MULTIPLE` + `ClipData`（多项）构造、5 分钟缓存租约持有、取消批次、`重试失败项` 与 `在画廊中选中失败项` 联动。
- [ ] **Android 真机/模拟器端到端验收**：验证云端原件在详情与画廊多选下点击「分享」，底部 M3 活动面板实时展示字节进度、速率与中文剩余时间且不遮挡底部多选坞，分享到系统文件应用或聊天应用后收到的文件名与 SHA-256 与原件完全一致；跑通 `./android/scripts/verify-android.sh`。
