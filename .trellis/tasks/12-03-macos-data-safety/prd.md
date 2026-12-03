# macOS 数据安全：情绪板保存、库打不开恢复页与彻底删除守卫

## Goal

落地父任务 [`12-03-cross-platform-data-safety-failure-states`](../12-03-cross-platform-data-safety-failure-states/prd.md) 中的 macOS 端 P0 数据安全要求与共享 Swift 核心守卫，确保：

1. **R1（情绪板保存不丢稿）**：情绪板保存失败后保留最新内存编辑、界面常驻「未保存」状态并自动重试，任意离开路径（切板、离开情绪板、进入极简模式、关窗、退出/重启更新）在仍有未保存编辑时先尝试落盘，仍失败则阻断并弹出「重试保存 / 放弃修改 / 留在此处」。
2. **R2（素材库打不开阻断恢复）**：真实素材库无法打开时彻底移除生产态 `PlaceholderCharkleEngine` 回退，展示阻断式恢复页，阻止刘海、扩展桥、HTTP MCP、全局快捷键、同步等一切写入；支持原地「重试」重建引擎与全量 store 进入正常主界面。
3. **R4-Core（Swift 核心彻底删除守卫）**：在 `CharkleCore`（macOS 与 iOS 共用）事务内校验 `isTrashed == true`，使面向用户的「彻底删除 / 清空废纸篓」只能删除仍在废纸篓中的素材并如实返回删除与跳过数量；去重 `.permanentlyDelete` 保持独立内部路径不受影响；macOS 彻底删除 Toast 按真实删除数汇报。

---

## 已锁定决策（继承父任务，不可变更）

- **D1（用户已决）**：素材库打不开时采用**阻断式恢复页**，不提供只读浏览，不保留内存临时库；页面展示失败原因、素材库位置及「重试」「打开所在位置」「退出」，重试成功后进入正常主界面。
- **D2（用户已决）**：情绪板保存失败后留在画布时常驻「未保存」并自动重试；仍有未保存内容时离开，**阻断确认**「重试保存 / 放弃修改 / 留在此处」。不做跨板后台草稿池。
- **D3（核心架构）**：R4 回收站校验落在 Swift 核心事务层，作为面向用户删除路径的统一守卫；去重永久删除走核心内部豁免路径。
- **D5（用户已决）**：桌面端（macOS / Windows）恢复页保持「重试 / 打开所在位置 / 退出」，不提供导出数据库备份（D4 / D6 仅适用于 iOS 系统分享入库，不涉及 macOS）。

---

## 跨端契约对照（C1–C6）

| 契约 | 跨端统一要求 | macOS 设计落点 |
| :--- | :--- | :--- |
| **C1** | 情绪板保存失败按 `3s → 6s → 12s → 30s` 退避，30s 封顶持续重试；应用隐藏/非活跃时暂停，回到前台立即重试一次；自动重试失败不重弹 Toast，仅刷新常驻「未保存」标记；用户点「重试」立即执行 | [`design.md`](./design.md) §4.1、§4.3 |
| **C2** | 仅视口变更（`persistViewportQuietly`，平移/缩放）保存失败静默处理，不触发「未保存」标记，也不阻断离开 | [`design.md`](./design.md) §4.1（状态转换不变量 #4） |
| **C3** | 离开情绪板时若有未保存内容，先同步尝试保存一次；成功直接放行，失败才弹 D2 确认 | [`design.md`](./design.md) §4.1、§4.2 |
| **C4** | 核心返回 `PermanentDeleteResult { deletedIDs, skippedNonTrashedIDs, missingIDs }`；仅清理实际删除项的磁盘文件、排序/状态关联与缓存 | [`design.md`](./design.md) §2.1、§2.2、§2.3 |
| **C5** | 彻底删除 Toast 统一文案：「已彻底删除 N 项素材」/「已彻底删除 N 项素材，M 项已不在回收站，未删除」/ warning「所选素材已不在回收站，未删除」（`missingIDs` 并入 M，详见 `design.md` §2.3） | [`design.md`](./design.md) §2.3 |
| **C6** | 恢复页标题「无法打开素材库」，正文平实中文原因，原始错误放入可展开「技术详情」，路径等宽字体只读展示；桌面端按钮保持「重试 / 打开所在位置 / 退出」（D5） | [`design.md`](./design.md) §3.5 |

---

## Requirements（附已核源代码锚点）

### R1：情绪板保存失败不丢稿

#### 已核实问题锚点
- **保存前清空待存状态且失败丢稿**：
  - `Sources/CharkleApp/Stores/MoodboardStore.swift:67-91`（`consumePendingDocumentForSave()` 在 `:74` 将 `pendingSaveDocument = nil` 后才写入）
  - `Sources/CharkleApp/Stores/MoodboardStore.swift:96-106`（`flushPendingSave()` 无返回值，失败仅写 `lastError` 与日志）
  - `Sources/CharkleApp/Stores/MoodboardStore.swift:353-387`（`commitMutation`）、`:391-410`（`persistViewportQuietly` 纯视口保存，需维持 C2 静默语义）、`:412-440`（`undo`/`redo`）、`:442-463`（`scheduleSave` 在 `:452` 先置空 `pendingSaveDocument` 再 `try await engine.saveBoard`，失败仅写 `lastError`）
  - `Sources/CharkleApp/Stores/MoodboardStore.swift:194-210`（`reloadActiveBoardIfNeeded` 依赖 `:201` 判断 `pendingSaveDocument == nil`，保存失败后一旦收到同步或外部刷新通知，`:207` 会用数据库旧版直接覆盖内存中的未保存画布）
- **全部「离开情绪板」路径（需统一拦截）**：
  1. **切板 / 建新板覆盖当前板**：
     - `Sources/CharkleApp/Stores/MoodboardStore.swift:154-192`（`openBoard`）、`:213-234`（`createBlankBoard`）、`:237-269`（`createBoardFromSelection`）、`:856-889`（`confirmProposal`）
     - `Sources/CharkleApp/Views/MainWindowView.swift:681-686`（`.onChange(of: coordinator.selectedDestination)` 在目的地已变更后才调 `openBoard`）、`:3301-3303` / `:3331-3333` / `:3401-3403`（情绪板总览建板/开板）、`:4596-4600`（PureRef 导入 Toast「打开情绪板」）
     - `Sources/CharkleApp/Views/MoodboardGeneratorSheet.swift:914-919`（生成器确认建板并切板）
     - `Sources/CharkleApp/CharkleAppEntry.swift:850-854`（PureRef 面板导入 Toast「打开情绪板」）、`:1141-1148`（`⇧⌘N` 菜单「新建空白情绪板」）
  2. **离开情绪板目的地（切回画廊 / 文件夹 / 标签 / 收件箱 / 废纸篓 / 总览 / Pinterest）**：
     - `Sources/CharkleApp/Views/MainWindowView.swift:186-188` → `:3764-3790`（`navigate(to:)`）、`:3630-3637`（情绪板色板条 `onSearchByColorHex` 直改 `selectedDestination`）、`:3529-3531` → `:3809-3879`（`revealAssetInLibrary` 直改 `selectedDestination`）、`:272-279` / `:398-405`（检查器与 Quick Look `onFilterByColor`）、`:487-498`（下载活动面板跳转 `.allItems`）、`:3792-3804`（`⌃Tab` 最近文件夹）、`:5001-5037`（`⌘J` 随处跳转）
     - `Sources/CharkleApp/Views/InspectorView.swift:1445-1452`（Quick Look 检查器点击标签跳转 `.tag(...)`）
     - `Sources/CharkleApp/CharkleAppEntry.swift:771` / `:859`（导入素材包 / PureRef 自动切到目标文件夹）
     - *例外*：`Sources/CharkleApp/Views/SidebarView.swift:290-303` 删除当前正在编辑的情绪板属于用户显式确认删除整板，不弹未保存拦截，直接清理该板脏状态。
  3. **进入极简刘海模式（销毁 `activeBoard` 并关闭主窗）**：
     - `Sources/CharkleApp/CharkleAppEntry.swift:211-253`（`enterMinimalCaptureMode` / `applyMinimalCaptureMode`）→ `MoodboardStore.swift:139-152`（`enterMinimalCaptureMode` fire-and-forget 后立刻 `activeBoard = nil`）
  4. **关闭主窗口（红灯 / `⌘W`）**：
     - `Sources/CharkleApp/CharkleAppEntry.swift:190-209` 仅监听已发生的 `NSWindow.willCloseNotification`，缺少 `NSWindowDelegate.windowShouldClose(_:)` 关闭前拦截。
  5. **退出应用 / 应用内更新重启**：
     - `Sources/CharkleApp/CharkleAppEntry.swift:917-946`（`CharkleAppDelegate` 仅有 `applicationWillTerminate`，缺少 `applicationShouldTerminate(_:)`）
     - `Sources/CharkleApp/CharkleAppEntry.swift:1069-1072`（菜单栏「退出 Charkle」在 `terminate(nil)` 前先调了 `markTerminating()`）
     - `Sources/CharkleApp/Stores/AppUpdateStore.swift:356-367`、`Sources/CharkleApp/Views/Settings/AdvancedAboutSettingsPane.swift:425-429`、`Sources/CharkleApp/CharkleAppEntry.swift:981`（安装更新并重启前先执行了 `markTerminating()` 并拉起独立更新脚本）
  6. **失焦未提交的文本草稿**：
     - `Sources/CharkleCanvas/MoodboardNodeViews.swift:683-685`（便签）、`:909`（分组框标题）及 `Sources/CharkleApp/Views/InspectorView.swift:3103-3105`（画板标题/备注）需在离开检查前先同步提交编辑中文本。

#### 功能要求
- 以单调修订号追踪未落盘内容状态，保存失败时保留最新内存 `activeBoard`，禁止 `reloadActiveBoardIfNeeded` 等刷新覆盖内存草稿。
- 仅视口变更（`persistViewportQuietly`、平移/缩放）不计入内容修订，其保存失败保持静默，不置位「未保存」也不阻断离开（C2）。
- 保存失败留在画布时：在情绪板舞台顶部常驻展示「未保存」状态与「重试」入口，按 `3s → 6s → 12s → 30s`（30s 封顶）持续自动重试；应用隐藏或非活跃时暂停，回到前台立即重试一次；自动重试失败不重复弹 Toast，只刷新常驻「未保存」标记；用户点击「重试」立即执行，重试成功后状态立即清除（C1）。
- 任意离开路径发现 `hasUnsavedChanges == true` 时：先尝试立即落盘一次；成功则静默放行，失败则保持在当前画布并弹出阻断确认「重试保存 / 放弃修改 / 留在此处」（C3 / D2）。

---

### R2：素材库打不开 → 阻断式恢复页

#### 已核实问题锚点
- **生产回退到内存占位引擎**：
  - `Sources/CharkleApp/CharkleAppEntry.swift:63-72`（`CharkleEngineFactory.makeDefault()` 失败后回退 `PlaceholderCharkleEngine()`）
  - `Sources/CharkleApp/Views/MainWindowView.swift:615-632`（一次性可关闭 alert，关掉后可继续导入与编辑，退出全丢）
  - `Sources/CharkleApp/Stores/AppCoordinatorStore.swift:141`（`engineStartupError: String?`）
- **恢复态下的旁路写入风险**：
  - `Sources/CharkleApp/CharkleAppEntry.swift:142-170`（无条件启动 `NotchShelfController`、`GlobalHotkeyManager`、外部 Agent 分布式刷新监听、云同步监听与 `:465-470` 启动 2.5s 自动同步、`extensionBridge.startIfEnabled()` `:152`）
  - `Sources/CharkleApp/CharkleAppEntry.swift:918-922`（勾选「启动进入极简刘海模式」时会设置 `.accessory` 隐藏主窗，若库打不开将导致用户看不到恢复页）
  - `Sources/CharkleApp/CharkleAppEntry.swift:994-1075`（`MenuBarExtra` 菜单）与 `:1111-1346`（应用菜单命令）均暴露写入入口。
- **数据目录路径核验**：
  - `Sources/CharkleCore/LiveCharkleEngine.swift:6599-6604` 真实素材库目录为 `~/Library/Application Support/Charkle`，数据库为 `Library.sqlite3`。
  - `Sources/CharkleCore/Intelligence/ExternalAgentPolicy.swift:304-308`（`ExternalAgentConfigStore.defaultDirectory()`）目前巧合指向同一路径，但语义耦合于外部 Agent 配置且不支持注入路径，需改为调用 `CharkleCore` 统一的 `CharkleEngineFactory.defaultLibraryDirectory()`；打开目录时优先用访达定位 `Library.sqlite3`（若文件不存在则打开目录本身或已存在的父目录）。
- **`PlaceholderCharkleEngine` 保留边界**：
  - 经检索，生产代码仅 `CharkleAppEntry.swift:71` 一处引用；`Tests/CharkleTests/` 中 14+ 处单测用其构造 `ThumbnailImageLoader`。保留 `Sources/CharkleCore/Stubs/PlaceholderEngine.swift` 供预览与测试使用，严禁作为生产回退。
- **独立 CLI / MCP 进程核验**：
  - `Sources/CharkleCLI/CharkleCLI.swift:58-81` 已在 `LiveCharkleEngine.make` 失败时直接报错 `exit(1)`，不存在内存回退。

#### 功能要求
- `CharkleRuntime` 拆分为互斥态（`.ready(CharkleLiveSession)` vs `.recovery(LibraryStartupFailure)`）：恢复态下不构造也不启动任何业务 Store、刘海面板、扩展桥 / HTTP MCP、全局快捷键、文件监听与云同步任务，确保结构性零写入。
- 恢复态下强制 `.regular` 激活策略展示主窗口阻断式恢复页（C6 / D5）：标题「无法打开素材库」、平实中文原因、原始错误放入可展开的「技术详情」、素材库路径以等宽字体只读展示，以及桌面端三按钮「重试 / 打开所在位置 / 退出」；菜单栏与全局命令禁用所有库/采集/同步/设置入口。
- 点击「重试」重新执行引擎初始化：仍失败则刷新错误原因留在恢复页；成功后原地重建 `CharkleLiveSession`（新引擎与全部 Store）、启动 AppKit 服务并无缝切换进入正常主界面完成 bootstrap。

---

### R4-Core：Swift 核心「彻底删除」守卫（macOS + iOS 共用）

#### 已核实问题锚点与入口分类
- **核心缺失校验**：
  - `Sources/CharkleCore/Contracts/CoreServiceProtocols.swift:53`（`permanentlyDeleteAssets(ids:) async throws`）
  - `Sources/CharkleCore/LiveCharkleEngine.swift:2798-2871`（`:2833` 读取素材后直接写入删除墓碑并 `record(.deleteAsset(...))`，未检查 `asset.isTrashed`）
  - `Sources/CharkleCore/Stubs/PlaceholderEngine.swift:255-257`（同样未检查 `isTrashed`）
- **macOS 面向用户调用点（5 处 UI → `LibraryStore`）**：
  - `Sources/CharkleApp/Stores/LibraryStore.swift:2834-2852`（`:2837` 调引擎，无条件从内存移除全部请求 ID 且返回 `Void`）
  - `Sources/CharkleApp/Views/MainWindowView.swift:608-609`、`InspectorView.swift:183-184`、`:1152-1153`、`QuickLookOverlayView.swift:1650-1651`、`NotchShelfView.swift:788-789`（均按请求数 `ids.count` 或固定文案报删除成功 Toast）
- **合法豁免路径（保留现有行为）**：
  - `Sources/CharkleCore/LiveCharkleEngine.swift:3317-3318`（`resolveDuplicateGroups(_:disposal: .permanentlyDelete, mergeMetadata:)` 直接永久清理未进废纸篓的重复副本）
- **iOS 面向用户调用点（跨端参考，由 iOS 子任务接入）**：
  - `ios/CharkleMobile/Stores/MobileAppStore.swift:2570-2605`（`:2586`）
- **MCP / CLI 与浏览器扩展桥审查结论**：
  - `Sources/CharkleCore/Intelligence/CharkleExternalAgentService.swift:458-478`、`:2350-2351`（纯 MCP v2 共 10 工具，仅软删 `trashed: true` 与 `.moveToTrash`，**无永久删除入口**）
  - `Sources/CharkleCore/Services/LocalExtensionBridgeServer.swift:262-383`（仅健康检查、配对、文件夹读写、素材导入与 HTTP MCP 转发，**无删除路由**）
  - `Sources/CharkleCLI/CharkleCLI.swift:52-86`（仅 `mcp`/`doctor`/`help`/`version`，**无删除命令**）

#### 功能要求
- 新增结构化返回值 `PermanentDeleteResult` 与协议方法 `permanentlyDeleteTrashedAssets(ids: [UUID]) async throws -> PermanentDeleteResult`；在 SQLite 写事务内逐条复核 `asset.isTrashed == true`，仅删除仍在废纸篓中的素材并清理其本地文件，非废纸篓与已不存在 ID 分别计入 `skippedNonTrashedIDs` 与 `missingIDs`。
- 既有协议方法 `permanentlyDeleteAssets(ids:)` 同步收口委托至 `permanentlyDeleteTrashedAssets(ids:)`，保证公开协议层无未校验后门；`PlaceholderCharkleEngine` 与 `LiveCharkleEngine` 保持协议与行为同步。
- `LiveCharkleEngine.resolveDuplicateGroups(..., disposal: .permanentlyDelete)` 调用私有内部删除实现，保持对未进废纸篓重复副本的永久清理能力。
- `LibraryStore.permanentlyDeleteAssets(_:)` 改用 `permanentlyDeleteTrashedAssets(ids:)`，仅驱逐真实被删 ID 的本地缓存，并让 macOS 全部 5 处 UI Toast 严格使用 C5 统一文案（「已彻底删除 N 项素材」/「已彻底删除 N 项素材，M 项已不在回收站，未删除」/ warning「所选素材已不在回收站，未删除」），将 `missingIDs` 计入 M。

---

## Acceptance Criteria（映射至父任务 AC）

- [ ] **AC1（R1）**：通过可注入失败的 fake 引擎或单测验证保存失败后，`MoodboardStore.activeBoard` 保持最新编辑，不被 `reloadActiveBoardIfNeeded` 覆盖；画布常驻显示「未保存」状态与「重试」按钮，按 `3s → 6s → 12s → 30s`（30s 封顶）持续自动重试，应用隐藏/非活跃时暂停、回到前台立即重试一次，自动重试失败不重弹 Toast；手动或自动重试成功后「未保存」消失且落盘内容为最新编辑；纯视口变更（`persistViewportQuietly`）失败不置位「未保存」也不阻断离开。
- [ ] **AC1b（R1）**：保存持续失败时触发切板、离开情绪板目的地、进入极简模式、关闭主窗口（`⌘W`/红灯）、退出应用（`⌘Q`/菜单栏退出/更新重启），均先尝试保存一次，仍失败后阻断并弹出「重试保存 / 放弃修改 / 留在此处」；选「留在此处」保留全部未保存编辑且留在原画布，选「放弃修改」才丢弃并继续目标操作，选「重试保存」成功后继续目标操作。
- [ ] **AC3（R2）**：当 `Library.sqlite3` 损坏、目录只读或引擎初始化抛错时，macOS 不进入主界面、不回退 `PlaceholderCharkleEngine`、不启动刘海/扩展桥/HTTP MCP/全局快捷键/自动同步，也不因「极简模式启动」隐身，而是展示阻断式恢复页（标题「无法打开素材库」、平实中文原因、可展开「技术详情」、等宽字体只读路径及「重试 / 打开所在位置 / 退出」）；问题排除后点「重试」可重建引擎与 Store 正常进入主界面。
- [ ] **AC6（R4）**：`Tests/CharkleTests` 新增核心守卫测试：对未进废纸篓的素材（及混合批次）调用面向用户彻底删除时，活跃素材完好保留（含磁盘文件与同步记录），`PermanentDeleteResult` 如实返回 `deletedIDs`、`skippedNonTrashedIDs` 与 `missingIDs`；`resolveDuplicateGroups(..., disposal: .permanentlyDelete)` 回归测试通过且能正常清理未进废纸篓副本；macOS `LibraryStore` 仅驱逐实际删除项且全部 5 处 Toast 严格符合 C5 文案。
- [ ] **AC8（工程质量）**：`swift build --build-tests -Xswiftc -warnings-as-errors` 零警告通过，`swift test --skip-build` 全量通过（含新增用例与既有套件，无 iCloud 重复 `* 2.swift` 文件）。

---

## 跨子任务依赖说明

- **下游依赖**：iOS 子任务 [`12-03-ios-data-safety`](../12-03-ios-data-safety/prd.md) 消费本任务在 `Sources/CharkleCore` 中新增的 `PermanentDeleteResult` 与 `CharkleEngineProtocol.permanentlyDeleteTrashedAssets(ids:)`。
- 本任务**不修改 `ios/` 目录下的任何文件**；由于保留了 `permanentlyDeleteAssets(ids:)`（内部委托给守卫实现），`ios/CharkleMobile/Stores/MobileAppStore.swift:2586` 在 iOS 子任务启动前保持零编译错误且即时获得事务级回收站保护。

---

## Out of Scope

- iOS / Windows / Android / Web 端界面与业务代码改动（分属对应子任务或已暂缓）。
- 首次启动移除内置示例种子与轻引导（归属独立任务 `../12-03-first-run-quickstart-remove-sample-seed/`，本任务不改动 `seedSampleLibraryIfEmpty`）。
- 跨情绪板的后台草稿池（D2 明确不做）。
- 父任务 Out of Scope 中列出的其他 P1/P2 问题（如画廊读取失败空态、其他批量操作的真实成功数报告、同步状态提示、无障碍与性能优化等）。
