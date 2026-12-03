# 素材库原文件名保留、默认应用打开、外部编辑同步与本地导入复制/移动（macOS + iOS）

## Goal

让存进素材库的文件保持用户认得的原文件名；能一键（以及双击文档/设计文件）用系统默认应用打开，外部编辑后自动刷新并同步，多端同时改动时不丢任何一方；把本地文件拖进或粘贴进素材库时，让用户自己决定复制还是移动（可在设置和首次引导里设默认）。macOS 与 iOS 在本任务完成，Windows / Android 拿到可以直接照做的同步文档和后续任务。

## Background

- 原文件统一存放在 `<库目录>/Originals/<UUID>.<小写扩展名>`（`Sources/CharkleCore/Media/MediaPipeline.swift:425` `originalPath(for:)`），原名只记录在 `AssetRecord.fileName`。因此以下入口都会露出 UUID 名：
  - 拖出到访达/其他 App：`LibraryStore.cachedPrimaryDragFileURL`（`Sources/CharkleApp/Stores/LibraryStore.swift:1502`）
  - 拷贝到剪贴板：`resolveURLs` → `resolveFinderFileURL`（同文件 :1396），没有可读镜像时回落到缓存原文件
  - 在访达中显示：`revealInFinder`（:1481），gdirect 挂载不可用时回落到 UUID 文件
  - 速览 HUD 的"默认应用打开"（`QuickLookOverlayView.swift:1732`）
- 本机实际库：2587 个 UUID 命名原文件、约 1.7 GB；同步模式为 Google Drive 直连 + gdirect。
- `Originals/` 布局全部封装在 `MediaPipeline`（`originalPath` / `cachedOriginal` / `installOriginal` / `removeFiles` / `originalEntries` / `OriginalDirectoryIndex`），同步、缓存回收、iOS 只通过 `cachedOriginal(for:)` 取路径；唯一的例外是 `CharkleDragIdentifiers.decodeInternalCacheAssetID`（`Sources/CharkleCanvas/CanvasSupport.swift:171`），它按 `Originals/<UUID>.<ext>` 路径识别"从 Charkle 拖出再拖回"的内部拖拽，防止重复导入。`MediaPipeline` 在 `CharkleCore`，iOS 共用。
- `AssetRecord.fileName` 会在视频挂载换文件（`LiveCharkleEngine.swift:3540`）和同步重命名（`DriveSyncEngine.swift:3008/3307/3388/3734`）时变化；用户改标题（`patch.title`）不改 `fileName`。
- "用默认应用打开"目前只在速览 HUD 和文档工作室里有；画廊右键菜单（瀑布流 / 紧凑视图 / 胶片条 / 环形画廊 / 情绪板节点）、检查器快捷操作、刘海货架只有"在访达中显示"。⌘O 未被占用。`engine.originalURL(for:)` 在原文件不在本地时会从云端拉取。
- 本地文件拖入入口：主画廊（`VirtualizedMasonryView` → `MainWindowView.handleExternalDrop`）、侧栏收件箱/文件夹（`SidebarView`）、紧凑视图、胶片条、情绪板画布（`MainWindowView.swift:3551`）、刘海货架（`NotchShelfController` / `NotchShelfView`）。全部最终调用 `LibraryStore.ingest`，目前一律复制。
- 应用内粘贴：`MainWindowView.pasteIntoCurrentGalleryFolder`（`:4228`）走 `ClipboardCollector.extractInputs` → `ingestAndDetectStackPrompt`；全局"收集剪贴板"快捷键走 `CharkleAppEntry.collectClipboard`。
- `engine.ingest` 全有或全无（`LiveCharkleEngine.ingestExpandedWork`，`toleratesItemErrors: false`）；导入后 `asset.contentHash` = 原文件字节的 SHA-256（`MediaPipeline.digests`）。拖入文件夹会递归展开（跳过隐藏文件、符号链接、包、`skippedDirectoryNames`）；`.pur` / `.eaglepack` / `.library` 会被解析展开，而不是原样存储。
- 同步一次的顺序：取最新云端清单 → 拉取合并（`reconcile`，`DriveSyncEngine.swift:329`）→ 推送本地变更（`uploadPhysical`，`:357`）。拉取写库用 `projectLocation: false`，推送只处理 `projectLocation != false` 的本地操作（`:3427`），因此本地改动与云端拉取可以区分。"本地内容变了就上传覆盖云端"（`:3479`）、"拉取时本地待上传内容优先"（`:2915`）、辅助后端镜像（`:729`）目前都只对网页书签生效。
- 版本堆叠是通用元数据（`AssetRichMetadata.versionStack`，任何素材类型，随同步到各端，Windows `charkle-core` 已支持），入栈逻辑在 `LiveCharkleEngine.manageVersionStack(.join)`（`LiveCharkleEngine+Documents.swift:221`）。
- iOS：从「文件」导入用 `.fileImporter`（`ios/CharkleMobile/Views/CaptureSheetView.swift:289`），iPad 拖入用 `.dropDestination(for: URL.self)`（`MasonryGalleryView.swift:2995`、`MobileCompactIndexGalleryView.swift:339/845`），分享原文件用 `ActivityShareSheet`（`AssetDetailView.swift:552`）；iOS 没有双击、就地编辑原文件的场景，也没有首次引导。
- 首次引导 `OnboardingView` 有 6 步（welcome / storage「素材库位置」/ capture / intelligence / workspace / ready）；App 偏好存在 `AppCoordinatorStore`（UserDefaults）。
- 已有给 Windows 的同步规格文档先例：`docs/WINDOWS_DOCUMENT_SYNC_SPEC.md`。

## Decisions

- D1 文件名修复方式：改存储布局为 `Originals/<UUID>/<原文件名>`，并迁移已有素材。
- D2 "移动"导入后的原文件：移到废纸篓（可恢复），且只在导入后的哈希与原文件一致时才处理。
- D3 截图、浏览器扩展、网址、分享、剪贴板里的图片/文本等采集方式保持复制、不弹窗；剪贴板里的本地文件（访达 ⌘C）粘贴时支持移动（D12）。
- D4 本地导入方式默认值：每次询问。
- D5 刘海货架跟随设置；设置为"每次询问"时货架按复制导入、不弹窗。
- D6 本地导入方式同时出现在设置和首次引导里。
- D7 双击"设计文件"和除 PDF 外的"文档"直接用默认应用打开，不做开关；PDF 双击仍预览；空格一律预览。
- D8 在默认应用里编辑原文件后，Charkle 自动刷新缩略图/元数据/哈希，并把新内容同步回云端。
- D9 拖放时支持修饰键：按住 ⌥ 复制、按住 ⌘ 移动（与访达一致），覆盖偏好且不弹窗。
- D10 本机编辑与云端改动冲突时，用现有版本堆叠把两份都保留下来，不覆盖任何一方。
- D11 macOS 和 iOS 在本任务完成；完成后写跨端同步文档，并为 Windows、Android 开后续任务。
- D12 粘贴访达拷贝的文件：⌘V 跟随偏好，⌘⌥V 直接移动；全局"收集剪贴板"快捷键跟随偏好、"每次询问"时按复制。
- D13 冲突时保存时间更新的那份做主版本，另一份标注"同步冲突"保留在版本堆叠里。
- D14 iOS 也提供复制/移动：作用于「文件」导入和 iPad 拖入，移动 = 移到「最近删除」。
- D15 改标题后提示是否同时重命名文件，确认后才改；提示里可选"以后都这样"（设置里可改回）。AI 打标、外部智能体改标题不提示、不改文件名。

## Requirements

### R1 原文件以原名存储

- 新导入、同步下载、替换原文件时，原文件写入 `Originals/<UUID>/<安全化后的 fileName>`。
- 文件名安全化：替换 `/`、`:`、控制字符；去掉开头的 `.`；单个文件名的 UTF-8 长度不超过 255 字节，截断时保留扩展名；为空时用 `Original.<ext>`。
- 读取兼容：新布局优先；旧的 `Originals/<UUID>.<ext>` 继续可读；`<UUID>/` 里的文件名与当前 `fileName` 不一致时（同步重命名后）仍能找到。
- 一次性迁移：升级后启动时在后台把旧布局原文件改名移动到新布局（同卷 rename，不复制数据），完成后写 DB 状态标记，之后不再执行；有条目失败时不写标记，下次启动继续迁剩下的。macOS 与 iOS 都触发。
- 缓存统计、缓存回收、删除素材都正确处理新布局，并且回收/删除后不留空的 `<UUID>/` 目录。
- "从 Charkle 拖出再拖回"的内部拖拽识别同时支持新旧两种路径。
- 结果：拖出、拷贝、在访达中显示、默认应用打开拿到的都是原文件名。

### R2 用系统默认应用打开（macOS）

- 瀑布流、紧凑视图、胶片条、环形画廊、情绪板节点的右键菜单，在"在访达中显示"旁增加"用默认应用打开"。右键对象在多选范围内时，作用于整个选中集合。
- 检查器快捷操作、刘海货架条目菜单增加同名入口。
- 菜单栏"文件"增加"用默认应用打开"（⌘O），作用于当前选中素材；没有选中时禁用。
- Version Stack 取主版本；原文件不在本地时先拉取，失败时提示，不打开缩略图。

### R2b 双击文档 / 设计文件直接用默认应用打开（macOS）

- 现状：所有卡片双击都进速览。双击入口：瀑布流 `VirtualizedMasonryView.swift:4508`、紧凑视图 `CompactIndexGalleryView.swift:527`（`onDoubleClickCard`）、胶片条 `GalleryFilmstripView.swift:548`、环形画廊 `GalleryRingView.swift:174`、检查器相似素材 `InspectorView.swift:373`、情绪板节点 `MoodboardCanvasView.swift:864`。瀑布流里双击、回车、空格、右键"速览"共用同一个 `onOpenQuickLook` 回调。
- 类型来自 `MediaKind.detect`（`CoreModels.swift:26`）：`.document` = pdf / md / txt / rtf / Office / WPS / iWork / epub / ofd / json / yaml / csv / xml 等；`.designFile` = svg / psd / psb / sketch / fig / ai / eps / xd / afdesign / afphoto。
- 规则（D7）：`.designFile` 全部 + `.document` 中除 PDF 以外的全部，双击直接走 R2 的"用默认应用打开"；PDF 双击仍进预览；不做设置项。
- 只改双击：空格、回车、右键"速览"仍进预览；图片 / 动图 / 视频 / 音频 / 网页书签 / 3D 双击行为不变。
- 双击 Version Stack 卡片打开主版本；在紧凑视图里双击某个具体版本行，打开那个版本。
- 原文件拿不到（离线且仅在云端）时提示原因，并退回到速览，保证双击总有反馈。

### R3 本地导入：复制 / 移动（macOS）

- 偏好"本地文件导入方式"：每次询问（默认）/ 复制 / 移动，本机持久化，重启后保持。
- 入口：设置 → 素材库 → "导入与整理"；首次引导"素材库位置"一步。
- 适用范围：主窗口所有拖入入口（主画廊、侧栏、紧凑视图、胶片条、情绪板画布）；刘海货架按 D5。
- 修饰键（D9）：放下时按住 ⌥ = 复制、按住 ⌘ = 移动，覆盖偏好且不弹窗；刘海货架同样生效。
- 粘贴（D12）：主窗口 ⌘V 粘贴访达拷贝的文件时，和拖入一样按偏好处理（"每次询问"会弹窗）；⌘⌥V 直接移动、不弹窗；全局"收集剪贴板"快捷键视同刘海货架。剪贴板里不是本地文件的内容（图片数据、网址、文本）照旧复制导入。Charkle 内部"拷贝/剪切素材"的粘贴逻辑不变。
- 只有"可移动的本地文件"才参与询问/移动：普通文件或文件夹；不在临时目录、缓存目录、Charkle 数据目录、任何同步镜像根目录内；所在目录可写；不是 `.pur` / 素材包。内容里没有可移动文件时（浏览器图片、文件承诺、临时文件等）直接按复制导入，不弹窗。
- "每次询问"时在主窗口弹出询问：复制 / 移动 / 取消，附"记住我的选择"；勾选后写回偏好。选取消则不导入。
- 移动：导入成功后，在后台逐个计算原文件 SHA-256，与本次导入素材的 `contentHash` 比对，一致才移到废纸篓。文件夹：里面所有可见文件都核对通过时整个文件夹移到废纸篓，否则只移走核对通过的文件，文件夹保留。导入失败时不动任何原文件。
- 结果提示：移动了多少项；没移动的给出数量（未通过核对 / 无权限），原文件保留在原处。

### R4 外部编辑后自动刷新、同步与冲突

- 监听 `Originals/` 下的文件变化（App 运行期间实时；App 未运行期间的改动在下次启动时补上），同一素材的连续写入合并处理（保存完成后几秒内）。（macOS）
- 判定：重新计算 SHA-256，与库里的 `contentHash` 不同才算编辑。Charkle 自己写入的原文件（导入、同步下载、迁移）不算。
- 刷新：重新生成缩略图/预览，更新尺寸、时长、文件大小、哈希、主色、相似度特征；文档类同时更新全文搜索内容。界面上的卡片、检查器、速览即时显示新缩略图。
- 只认原文件本身：编辑器在同一文件夹里生成的锁文件、临时文件（`~$*`、`.~lock*`、`.sb-*`、隐藏文件等）和"另存为"出来的新文件都不会被当成原文件，也不会被导入。
- 刷新失败（文件还没写完、格式解析失败）时保留旧缩略图，不改哈希，下次变化再试。
- 同步（Core，macOS 与 iOS 共用）：把"本地内容变了就上传替换云端文件、上传完成前不被云端旧版本覆盖"从网页书签扩展到所有素材类型（含辅助后端镜像）。
- 冲突（D10、D13）：拉取时发现某素材本机有未上传的内容改动、而云端文件在上次同步后也被改过，则把云端那份下载成一个新素材，和本机这份放进同一个版本堆叠；保存时间（本机为原文件修改时间，云端为远端文件修改时间）更新的那份设为主版本；另一份的版本说明写"同步冲突 · 另一台设备于 <时间> 保存"或"同步冲突 · 本机于 <时间> 保存"。随后本机编辑照常覆盖原云端文件，云端那份作为新文件上传，两份都不丢。网页书签保持"本机待上传优先"，不产生冲突版本。

### R4b 改标题时可同时重命名文件

- 现状：标题编辑只改 `title`（macOS `InspectorView.commitSingleAssetTitle`，`Sources/CharkleApp/Views/InspectorView.swift:3367`；iOS `AssetDetailView.saveTitle`，`ios/CharkleMobile/Views/AssetDetailView.swift:5905`、`:4630`），`fileName` 不变。同步已把 `fileName` 变化视为位置改动（`SyncOperations.swift:49` `touchesLocation`），推送时会对云端文件改名（`DriveSyncEngine.swift:3486`）。
- 用户手动改完标题、且由新标题得到的文件名与当前不同时，提示"把文件也改名为「<新名>.<扩展名>」？"：重命名文件 / 保持原文件名，附"以后都这样"。macOS 用锚定在标题旁的轻量确认（`CharklePopconfirm`），iOS 用系统确认菜单。
- 偏好"改标题时同时重命名文件"：每次询问（默认）/ 总是；在设置里可改；本机独立保存。
- 新文件名 = 新标题按 R1 规则安全化 + 原扩展名；本地 `<UUID>/` 里的文件原子改名；原文件只在云端时只改 `fileName`，下次下载即用新名；下一次同步把云端文件改成新名，云端同目录重名时按现有规则自动加后缀。
- 不提示、不改文件名的情况：AI 打标、外部智能体、批量操作改标题；网页书签；新文件名与当前相同。
- 版本堆叠里只改被编辑的那一个版本。

### R5 iOS

- 共用 Core 自动获得：原名存储布局、内容改动上传规则、冲突入版本堆叠。
- 启动时触发旧布局迁移（与 macOS 同一个引擎方法）。
- 素材详情增加"用其他应用打开"：以原文件名把原文件交给系统的打开方式面板；原文件不在本地时先下载。
- 素材详情改标题后同样提示重命名文件（R4b），设置里有同名偏好。
- 本地文件导入方式（D14）：设置里新增与 macOS 相同的三档偏好（本机独立保存）；作用于从「文件」导入和 iPad 从「文件」拖入。"每次询问"用系统确认菜单（复制 / 移动 / 取消）。移动 = 导入成功并核对哈希后，把原文件移到「最近删除」；来源不支持（第三方网盘等）或没有权限时保留原文件并提示。

### R6 跨端同步文档与后续任务

- 新增 `docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md`（参照 `docs/WINDOWS_DOCUMENT_SYNC_SPEC.md` 的写法），给 Windows / Android 照做：
  - 本地原文件按原名存放的布局、文件名安全化与迁移；
  - 内容改动上传与"待上传优先"规则；
  - 冲突入版本堆叠：判定条件、主版本规则、版本说明格式、上传顺序；
  - 外部编辑检测：候选文件过滤、自身写入排除；
  - 双击打开规则；
  - 改标题时重命名文件（提示规则、文件名安全化、云端改名与重名处理）；
  - 本地导入复制/移动：可移动判定、哈希核对、回收站、修饰键、粘贴；
  - 各平台对应的系统能力（Windows 回收站 / 关联程序打开 / 文件监听；Android SAF / Intent 打开）；
  - 必须通过的测试清单。
- `.trellis/spec/cross-platform/index.md` 增加一节摘要契约并链接到该文档。
- 为 Windows、Android 各建一个 Trellis 后续任务（planning 状态），PRD 指向该文档。

## Acceptance Criteria

- [ ] 新拖入 `设计稿 v3.psd`：`Originals/<UUID>/设计稿 v3.psd` 存在；拖到访达得到 `设计稿 v3.psd`；"在访达中显示"选中同名文件；拷贝粘贴到访达得到同名文件。
- [ ] 升级后首次启动，旧的 `<UUID>.<ext>` 全部迁到 `<UUID>/<fileName>`；缩略图、速览、视频播放、同步上传、缓存统计正常；再次启动不再迁移。
- [ ] `fileName` 含 `/`、`:`、开头的 `.`、超长中文时，落盘名合法且保留扩展名（单元测试）。
- [ ] 删除素材 / 缓存回收后，对应 `<UUID>/` 目录被清理（单元测试）。
- [ ] 把素材从 Charkle 拖出后再拖回（新布局路径），识别为内部拖拽，不重复导入（单元测试）。
- [ ] 所有列出的右键菜单、检查器、刘海货架都有"用默认应用打开"；⌘O 打开选中素材；打开的文件名为原名。
- [ ] 在瀑布流、紧凑视图、胶片条、环形画廊、检查器相似素材、情绪板节点上双击 psd / docx / md / svg，直接在默认应用打开原名文件，不出现速览；双击 pdf / jpg / mp4 仍进速览；对任何素材按空格都进速览（判定函数有单元测试）。
- [ ] 用默认应用打开一张 psd / docx，改完保存：几秒内卡片缩略图、检查器尺寸/大小更新，库里哈希等于新文件哈希；下一次同步后云端文件是新内容，且不会被云端旧版本拉回覆盖。
- [ ] Charkle 关闭期间修改原文件，下次启动后自动刷新。
- [ ] 导入、同步下载、布局迁移写入的原文件不会触发"外部编辑"刷新或重复上传（单元测试覆盖判定逻辑）。
- [ ] Office 打开文档期间生成的 `~$` 锁文件不会被识别成原文件（单元测试）。
- [ ] 冲突：模拟"本机待上传改动 + 云端文件已变"，同步后出现含两个版本的版本堆叠，修改时间较新的是主版本，另一份带"同步冲突"说明；下一轮同步后云端同时有两份文件，内容分别对应（同步单元测试，假传输层）。
- [ ] macOS 检查器 / iOS 素材详情把"设计稿 v3"改成"首页终稿"：出现重命名提示；确认后本地文件变为 `<UUID>/首页终稿.psd`、拖出得到新名、下一次同步后云端文件改名；选"保持原文件名"则文件名不变；勾选"以后都这样"后下次直接改名；AI 打标改标题不提示、不改名（单元测试覆盖引擎改名与同步改名）。
- [ ] 设置和首次引导都能选 每次询问 / 复制 / 移动，两处同步，默认"每次询问"，重启后保持。
- [ ] "每次询问"下从访达拖入主窗口弹出询问；勾选"记住我的选择"后偏好改变，下次不再询问；选"取消"不导入。
- [ ] 拖入时按住 ⌥ 一定复制、按住 ⌘ 一定移动，都不弹窗（主窗口与刘海货架）。
- [ ] 选"移动"后原文件进入废纸篓且可"放回原处"，素材库中的副本完好；文件夹中有未导入文件时文件夹保留。
- [ ] 访达 ⌘C 文件后在 Charkle 里 ⌘V 按偏好处理；⌘⌥V 移动且原文件进废纸篓；粘贴截图/网址/文本不受影响；Charkle 内部剪切粘贴行为不变。
- [ ] 刘海货架与全局"收集剪贴板"在"每次询问"下按复制导入不弹窗；偏好为"移动"时也移动。
- [ ] 从浏览器拖图片、截图、浏览器扩展采集都不弹窗，不动源文件。
- [ ] 来自 Charkle 数据目录、同步镜像目录、临时目录的文件永远不会被移动（单元测试覆盖判定函数）。
- [ ] iOS：升级后旧文件迁移完成；素材详情"用其他应用打开"给出原文件名；设置里能选导入方式；从「文件」导入在"移动"下原文件进入「最近删除」，不支持的来源保留原文件并提示。
- [ ] `docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md` 与跨端规范小节就绪；Windows、Android 后续任务已创建并引用该文档。
- [ ] `swift build --build-tests -Xswiftc -warnings-as-errors`、`swift test --skip-build` 与 iOS 模拟器构建（`.trellis/spec/ios/index.md:218`）通过。

## Out of Scope

- Windows / Android 端的实现（本任务只交付同步文档和后续任务）；Web 端。
- iOS 的双击规则、外部编辑监听、粘贴移动（iOS 没有这些场景）。
- "本地文件导入方式"偏好跨设备同步（各设备独立保存）。
- 拉取清单之后、推送之前这几秒内云端又被改动的极端竞态（沿用现有同步行为，文档中注明）。
