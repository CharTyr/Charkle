# iOS 数据安全：情绪板离开确认、库打不开恢复页、分享入库失败保留原件与彻底删除守卫接入

## Goal

消除 Charkle iOS / iPadOS 端四类高风险数据安全与静默丢稿路径，确保用户的每一次编辑、分享与删除要么真实落盘、要么明确告知未落盘并保留现场。

- **父任务**：[`12-03-cross-platform-data-safety-failure-states`](../12-03-cross-platform-data-safety-failure-states/prd.md)（需求权威、用户决策 D1–D6 与跨端统一契约 C1–C6 来源）。
- **协同依赖**：依赖兄弟任务 [`12-03-macos-data-safety`](../12-03-macos-data-safety/design.md) 在共享 `Sources/CharkleCore` 中落地的 R4 面向用户彻底删除回收站守卫 API（`permanentlyDeleteTrashedAssets(ids:) -> PermanentDeleteResult`）。

---

## Requirements

### R1 情绪板离开路径防丢稿与常驻「未保存」状态（D2 · C1–C3）

**现状代码锚点（已核实）**：
- `ios/CharkleMobile/Views/MoodboardStudioView.swift:42-43`、`:878-917`：在画布停留时失败会保留 `hasPendingSave = true`，但存在三处缺口：
  1. `scheduleSave()`（`:878-891`）失败后没有自动退避重试，也没有常驻「未保存」界面指示与手动重试入口；且防抖闭包提前捕获旧 `current` 快照，并发编辑期间容易被较早返回的保存结果误清 `hasPendingSave`。
  2. `.task(id: boardID)`（`:169-180`）调用 `await flushPendingSaveAsync()` 但丢弃返回值，保存失败后仍清空 `undoStack`/`redoStack` 并 `await loadBoard()` 用数据库旧内容覆盖画布。
  3. `.onDisappear`（`:181-183`）调用 fire-and-forget 的 `flushPendingSave()`，视图销毁时无法阻断离开，未落盘编辑直接丢失。
- 视口手势基线：`ios/CharkleMobile/Views/MoodboardStudioView.swift:541-557`（平移与双指缩放仅修改本地视图状态，不触发内容保存）。
- `ios/CharkleMobile/Stores/MobileAppStore.swift:3245-3266`：`saveBoardDocument(_:quiet:)` 失败只弹一次性 toast 并返回 `nil`，未返回结构化错误供常驻状态与阻断弹窗展示。
- 全部离开入口（已核实）：
  - iPhone 导航返回与边缘侧滑返回：`ios/CharkleMobile/Views/RootShellView.swift:476-492`（`NavigationStack(path: $moodboardPath)`）。
  - iPad 侧栏切板或切任意视图：`ios/CharkleMobile/Views/RootShellView.swift:257`、`ios/CharkleMobile/Views/SidebarNavigationView.swift:595, 647, 709, 911, 981, 1050, 1161, 1199`。
  - 新建情绪板后自动跳转：`ios/CharkleMobile/Views/RootShellView.swift:151-159`、`:766-776`。
  - 画布节点点击「在素材库定位」：`ios/CharkleMobile/Views/MoodboardStudioView.swift:643-645` → `ios/CharkleMobile/Views/RootShellView.swift:305, 489, 778-798` → `ios/CharkleMobile/Stores/MobileAppStore.swift:3063-3083`。
  - 从画布双击打开预览后点击标签跳转：`ios/CharkleMobile/Views/RootShellView.swift:219-226`。
  - iPad 外接键盘 `⌃Tab` 切最近文件夹：`ios/CharkleMobile/Views/RootShellView.swift:389-398`。
  - iPhone 深链跳设置 / 抽屉切目录：`ios/CharkleMobile/Views/RootShellView.swift:134-138`、`:736-764`。
  - 应用退后台 / 非活跃：`ios/CharkleMobile/App/CharkleMobileApp.swift:35-39`（当前仅响应 `.active`，未在退后台时申请后台任务刷盘）。

**要求**：
1. 情绪板保存失败后，内存中最新画布内容持续保留，绝不被旧数据库记录覆盖，也不会被较旧保存任务的完成结果误标为已保存。
2. **自动重试与静默反馈（C1）**：保存失败后按 `3s → 6s → 12s → 30s` 退避，30s 封顶持续重试；应用进入后台时暂停自动重试计时器，回到前台（`.active`）立即重试一次；自动重试失败不重复弹 toast，仅刷新常驻「未保存」标记。用户点击画布常驻「未保存」/「重试」入口时立即执行保存。
3. **视口不算内容（C2）**：仅改变画布视口（平移、缩放）绝不置位「未保存」标记，也不阻断离开；即使未来扩展视口持久化且失败，也保持静默。
4. **离开先尝试一次再确认（D2 · C3）**：通过上述任一应用内路径离开当前情绪板且存在未保存编辑时，先同步尝试保存一次；成功则直接离开，仍失败才阻断离开并弹出原生确认弹窗，提供 **「重试保存」「放弃修改」「留在此处」** 三个选项：
   - 选「重试保存」：立即再次尝试保存，成功后自动完成原定跳转，仍失败则继续阻断。
   - 选「放弃修改」：清空未保存标记后执行原定跳转。
   - 选「留在此处」：取消跳转，完整保留当前画布编辑。
5. **后台保稿（C3）**：应用进入后台时通过 `UIApplication.beginBackgroundTask` 尝试保存一次；若仍失败，保留未保存内容在内存中并暂停计时器，回到前台（`.active`）后立即重试一次。

---

### R2 素材库打不开时的阻断式恢复页（D1 · D5 · C6）

**现状代码锚点（已核实）**：
- `ios/CharkleMobile/App/CharkleMobileApp.swift:9-22`：`LiveCharkleEngine.make(appSupportDirectory: rootDir, startAutoSync: true)` 被 `try?` 静默吞错；失败后退回 `:memory:` 数据库与 `tmp/CharkleFallback` 媒体目录，且回退路径包含两处 `try!`（`:17`、`:18`）；主界面仍正常挂载并接受导入、编辑与同步。
- `ios/CharkleMobile/App/MobileLibraryContainer.swift:88-101`：`rootDirectory()` 决定真实素材库目录（App Group `group.com.charkle.mobile/Charkle` 或应用沙盒 `Application Support/Charkle`）。
- 扩展与外部入口核查（已核实）：`ios/CharkleMobile.xcodeproj/project.pbxproj:272-312` 仅包含 `CharkleMobile` 与 `CharkleShareExtension` 两个目标，当前工程无 Widget Extension 或 App Intents。`CharkleShareExtension`（`ios/CharkleShareExtension/ShareViewController.swift:202-398`）不直接打开 SQLite，仅写入 App Group `PendingCaptures` 或通过深链/剪贴板移交主 App。

**要求**：
1. 彻底移除 `CharkleMobileApp.swift` 中的 `:memory:` 回退、`CharkleFallback` 临时目录及全部 `try!`。
2. `LiveCharkleEngine.make` 失败时，根视图进入阻断式恢复页（D1），不创建 `MobileAppStore`，不挂载 `RootShellView`，不执行 `bootstrap()`、`handleBecameActive()` 或 `handleIncomingURL()` 的入库写入，确保素材库不可用时绝不接受任何临时写入，也不误删/误消费 `PendingCaptures` 队列与 `UIPasteboard` 分享载荷。
3. **恢复页文案与操作（D5 · C6）**：
   - 标题固定为 **「无法打开素材库」**；
   - 正文为平实中文原因；
   - 底层错误放入可展开的 **「技术详情」**（默认折叠）；
   - 素材库路径以等宽字体只读展示；
   - 仅提供 **「重试」** 与 **「复制路径与错误信息」** 两个操作按钮，**不提供**「导出诊断备份」和任何「退出」按钮。
4. 用户排除问题后点击「重试」，重新调用 `LiveCharkleEngine.make` 并重建全新的 `MobileAppStore`；成功后自动切入 `RootShellView` 并正常触发 `bootstrap()`（包含排空此前暂存的分享队列）。

---

### R3 系统分享入库失败不删原件、按次重试与画廊顶部接管条（D4 · D6）

**现状代码锚点（已核实）**：
- 扩展写入侧：`ios/CharkleShareExtension/ShareViewController.swift:202-261`（Path A：App Group `PendingCaptures` 写入暂存文件与 `capture-<UUID>.json`）及 `:263-398`（Path B：无 App Group 时通过 `charkle-mobile://import?payload=` 或 `UIPasteboard.general` `PasteboardShareEnvelope` 移交）。
- 队列容器：`ios/CharkleMobile/App/MobileLibraryContainer.swift:154-176`、`:283-327`（主 App 与 Share Extension 共编）。
- 主 App 消费侧：`ios/CharkleMobile/Stores/MobileAppStore.swift:974-989`（`drainPasteboardShareEnvelopeIfPresent` 在入库前立即清空剪贴板）、`:991-1033`（`drainPendingShareCaptures` 在 `:1018-1021` 不论成败一律删除队列 JSON 与暂存文件，且 `:999` 对解码失败直接静默删除，`:1028` 仅报成功数）、`:1035-1064`（`ingestSharePayloads` 同样仅报成功数且不持久化 Path B 失败项）、`:1066-1145`（`ingestSingleSharePayload` 在 `:1130` 和 `:1141-1144` 失败时仅返回 `[]` 且在循环内覆盖式弹 toast）。
- 画廊顶部横幅槽位：`ios/CharkleMobile/Views/MasonryGalleryView.swift:1580-1600`（浮动顶栏下方、与 `GalleryReorderModeBanner` 同级）。

**要求**：
1. 拆分单条分享入库结果（成功 / 可重试失败 / 永久性错误），**仅确认入库成功的项**才删除对应 `capture-<UUID>.json` 与暂存原件。
2. **可重试失败与 5 次自动重试上限（D6）**：可重试失败项完整原位保留队列记录与暂存原件（Path B 失败项同样落盘至主 App 本地 `PendingCaptures/`，避免剪贴板清空后永久丢失），每次应用回到前台（`.active`）自动重试一次，最多自动重试 **5 次**，并加并发防重入保护防止同批重复入库。
3. **达上限原位保留与画廊顶部常驻条（D6）**：达到 5 次仍失败后，停止前台自动重试，但**原位保留**队列文件与暂存原件（不做隔离目录，也不做定期自动清理），在画廊顶部常驻显示 **「N 项分享未能导入 · 重试 / 丢弃」**：
   - 点 **「重试」**：将该批已停止自动重试项的尝试次数归零并立即重新入库；
   - 点 **「丢弃」**：弹出二次确认，用户确认后才删除对应队列记录与暂存原件。
4. **永久性错误（D6）**：仅针对永久性不可恢复错误（暂存文件已丢失、队列 JSON 或分享载荷无法解析、空文本/无效链接），给出一次性提示后直接丢弃队列记录，不无限滞留。
5. 批次结束后输出一条准确汇总提示，如实报告成功数与失败数。

---

### R4 接入 Swift 核心彻底删除回收站守卫（D3 · C4 · C5）

**现状代码锚点（已核实）**：
- `ios/CharkleMobile/Stores/MobileAppStore.swift:2569-2605`：`permanentlyDelete(ids:)` 先逐条 `engine.fetchAsset(id:)` 过滤存在项（不校验 `isTrashed` 且存在 TOCTOU 窗口），随后调用无返回值的 `try await engine.permanentlyDeleteAssets(ids: existingIDs)`（`:2586`），并按 `existingIDs.count` 弹成功提示（`:2600`）与清理自定义顺序（`:2598`）。
- 视图调用点（共 4 处）：
  - `ios/CharkleMobile/Views/MasonryGalleryView.swift:1815`（回收站多选批量删除）
  - `ios/CharkleMobile/Views/MasonryGalleryView.swift:1836`（回收站单卡菜单删除）
  - `ios/CharkleMobile/Views/AssetDetailView.swift:571`（详情页删除，返回 `true` 才 `dismiss()`）
  - `ios/CharkleMobile/Views/FilterBarView.swift:1134`（搜索卡片菜单删除）
- 共享核心当前签名：`Sources/CharkleCore/Contracts/CoreServiceProtocols.swift:53`、`Sources/CharkleCore/LiveCharkleEngine.swift:2798`（未校验 `isTrashed`）、`:3318`（去重永久删除路径，按 D3 保持无守卫）。

**要求**：
1. 切换 `MobileAppStore.permanentlyDelete(ids:)` 改调 `12-03-macos-data-safety` 在 `CharkleCore` 中提供的 `permanentlyDeleteTrashedAssets(ids:) -> PermanentDeleteResult`（包含 `deletedIDs`、`skippedNonTrashedIDs`、`missingIDs`；旧 `permanentlyDeleteAssets(ids:)` 同步委托至守卫）。
2. **仅清理真实删除项（C4）**：仅将 `result.deletedIDs` 移出 `selectedAssetIDs` / `selectedAssetID` 与自定义排序表（仍须严格遵守 `.trellis/spec/ios/index.md` §4.2：先 `await reloadAll()` 完成版本栈顺位交接，再 `removeFromCustomOrder`）。
3. **统一提示文案（C5）**：
   - 全部成功：`已彻底删除 N 项素材`
   - 部分跳过：`已彻底删除 N 项素材，M 项已不在回收站，未删除`
   - 全部跳过（warning）：`所选素材已不在回收站，未删除`
   - 真实删除数为 0 时返回 `false`（不退出多选、不关闭详情页）。

---

## 跨端契约对照

| 契约 / 决策 | 跨端要求摘要 | `design.md` 实现位置 |
| :--- | :--- | :--- |
| **C1** 自动重试节奏 | `3s → 6s → 12s → 30s` 封顶持续重试；后台暂停、回前台立即重试一次；自动重试失败不重复弹 toast；手动「重试」立即执行 | [`design.md` §2.1](./design.md#21-纯逻辑状态机moodboardsaveguardstatecharklecore)、[§2.2](./design.md#22-将活跃草稿会话提升至-mobileappstore)、[§2.4](./design.md#24-常驻未保存ui-与阻断弹窗交互) |
| **C2** 视口不算内容 | 仅平移/缩放视口不标「未保存」、不阻断离开、静默处理 | [`design.md` §2.1](./design.md#21-纯逻辑状态机moodboardsaveguardstatecharklecore)（视口不递增 `editRevision`）、[§2.3](./design.md#23-全离开路径清单与拦截矩阵) |
| **C3** 离开先试一次 & 后台刷盘 | 离开先同步尝试一次，失败才弹 D2 确认；进后台用 `beginBackgroundTask` 尝试一次，失败留内存待回前台重试 | [`design.md` §2.2](./design.md#22-将活跃草稿会话提升至-mobileappstore)、[§2.3 #1–#9](./design.md#23-全离开路径清单与拦截矩阵)、[§2.4](./design.md#24-常驻未保存ui-与阻断弹窗交互) |
| **C4** 彻底删除结果 | 接入 `permanentlyDeleteTrashedAssets(ids:) -> PermanentDeleteResult { deletedIDs, skippedNonTrashedIDs, missingIDs }`，仅按 `deletedIDs` 清理选择与排序 | [`design.md` §5.1](./design.md#51-对齐-12-03-macos-data-safety-的精确核心契约)、[§5.2](./design.md#52-mobileappstorepermanentlydeleteids-改造mobileappstoreswift2569-2605) |
| **C5** 彻底删除提示文案 | 全删「已彻底删除 N 项素材」、部分跳过「已彻底删除 N 项素材，M 项已不在回收站，未删除」、全跳过「所选素材已不在回收站，未删除」（warning） | [`design.md` §5.2](./design.md#52-mobileappstorepermanentlydeleteids-改造mobileappstoreswift2569-2605) |
| **C6** 恢复页文案 | 标题「无法打开素材库」、平实中文原因、底层错误放入可展开「技术详情」、路径等宽字体只读展示 | [`design.md` §3.2](./design.md#32-错误归类libraryopenfailurecharklecore)、[§3.4](./design.md#34-mobilelibraryrecoveryview新建须登记-projectpbxproj) |
| **D5** iOS 恢复页操作 | 仅提供「重试」与「复制路径与错误信息」，无导出备份与退出按钮 | [`design.md` §3.4](./design.md#34-mobilelibraryrecoveryview新建须登记-projectpbxproj) |
| **D6** iOS 分享失败保留与顶栏条 | 每次回前台自动重试最多 5 次；满次停止自动重试但原位保留（无隔离/无自动清理）；画廊顶部常驻「N 项分享未能导入 · 重试 / 丢弃」（重试清零计数、丢弃先确认）；永久错误一次提示后丢弃 | [`design.md` §4.1](./design.md#41-队列数据模型向后兼容升级mobilelibrarycontainerswift)、[§4.2](./design.md#42-纯逻辑策略sharecaptureretrypolicycharklecore)、[§4.3](./design.md#43-主-app-消费流程改造mobileappstoreswift974-1145)、[§4.4](./design.md#44-画廊顶部常驻条n-项分享未能导入--重试--丢弃) |

---

## Acceptance Criteria（映射父任务 AC）

- [x] **AC1（映射父任务 AC1 / R1 / C1–C2）**：在 iOS/iPadOS 情绪板画布注入保存失败后，画布保留最新编辑不被旧库覆盖；顶部持续显示「未保存」状态且按 `3s → 6s → 12s → 30s`（30s 封顶）自动重试且不重复弹 toast；手动重试或自动重试成功后状态消失，重启后内容为最新编辑；仅平移/缩放视口不触发「未保存」或离开阻断。
- [x] **AC1b（映射父任务 AC1b / R1 / D2 / C3）**：保存持续失败时，从任一离开路径（iPhone 返回按钮/侧滑、iPad 侧栏切板或切目录、新建情绪板跳转、节点「在素材库定位」、预览页点标签、`⌃Tab` 快捷键、深链跳设置）离开都会先尝试保存一次，仍失败则阻断并弹出「重试保存 / 放弃修改 / 留在此处」；选「留在此处」不丢编辑，选「重试保存」成功后继续原定跳转，选「放弃修改」才丢弃并离开；退后台时通过 `beginBackgroundTask` 尝试保存一次并暂停自动重试计时器，未落盘则返回前台继续保留「未保存」并立即重试一次。
- [x] **AC3（映射父任务 AC3 / R2 / D1 / D5 / C6）**：将模拟器素材库数据库置为只读或损坏后冷启动，显示阻断式恢复页，不进入 `RootShellView`，不接受临时写入也不消费分享队列；页面严格呈现标题「无法打开素材库」、平实中文原因、可展开「技术详情」、等宽字体只读路径，且仅提供「重试」与「复制路径与错误信息」（无导出备份、无退出按钮）；恢复数据库后点击「重试」可重建 `MobileAppStore` 并正常进入主界面。
- [x] **AC4（映射父任务 AC4 / R2）**：`ios/CharkleMobile/App/CharkleMobileApp.swift` 中不再存在 `try!`、`:memory:` 或 `CharkleFallback` 回退路径（有源码回归断言覆盖）。
- [x] **AC5（映射父任务 AC5 / R3 / D4 / D6）**：模拟系统分享批次中 1 项成功、1 项可重试失败，成功项入库并清理队列/原件，失败项的队列 JSON 与暂存文件原位保留（Path B 失败项同步落盘保留），提示同时给出成功数与失败数；排除故障后回前台自动重试成功并清理；连续失败满 5 次后停止自动重试但文件仍原位保留（无隔离目录、无自动删除），画廊顶部常驻「N 项分享未能导入 · 重试 / 丢弃」，点「重试」清零计数并重新尝试，点「丢弃」经确认后删除；永久性错误（暂存文件丢失、无法解析载荷）提示一次后直接丢弃。
- [x] **AC6（映射父任务 AC6 / R4 / C4 / C5）**：接入兄弟任务提供的 `permanentlyDeleteTrashedAssets(ids:) -> PermanentDeleteResult` 后，对非回收站素材调用 `MobileAppStore.permanentlyDelete(ids:)` 不会删除素材、返回 `false` 并弹 warning 提示「所选素材已不在回收站，未删除」；混合批次仅删回收站项，仅清理 `deletedIDs` 的选择态与自定义排序槽位，toast 严格按 C5 文案报真实删除数与跳过数；核心侧既有去重永久删除单测保持通过。
- [x] **AC8（映射父任务 AC8 / 回归验证）**：
  - 提取至 `CharkleCore` 的纯逻辑单测与新增 iOS 源码契约测试在 `swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build` 下全量通过（含 `MobileUIParityRegressionTests`、`MobileLibraryOutcomesFilterSortTests`）。
  - 所有新建 iOS `.swift` 文件已完整登记至 `ios/CharkleMobile.xcodeproj/project.pbxproj` 四处区段，iOS Simulator 构建通过。
  - 按 `implement.md` 中的模拟器手工验证脚本走通 R1–R4。

---

## Dependency on Sibling Task (`12-03-macos-data-safety`)

- `12-03-macos-data-safety/design.md` 已定稿 Swift 核心 `CharkleCore` 的 R4 守卫 API 契约：
  - `Sources/CharkleCore/Contracts/CoreModels.swift` 新增 `PermanentDeleteResult { deletedIDs: [UUID], skippedNonTrashedIDs: [UUID], missingIDs: [UUID] }`（含计算属性 `deletedCount`、`skippedNonTrashedCount`、`missingCount`、`skippedCount`）。
  - `Sources/CharkleCore/Contracts/CoreServiceProtocols.swift` 新增 `func permanentlyDeleteTrashedAssets(ids: [UUID]) async throws -> PermanentDeleteResult`；既有 `permanentlyDeleteAssets(ids:)` 保留签名并委托至守卫实现。
  - `LiveCharkleEngine` 在单次 `database.transaction` 内校验 `asset.isTrashed == true` 并仅清理真实删除项的本地媒体；去重处置 `.permanentlyDelete`（`LiveCharkleEngine.swift:3318`）走内部 `requireTrashed: false` 路径，不受影响。
- 本任务的 R1、R2、R3 均无须等待 `12-03-macos-data-safety` 即可先行开发；R4 接入与最终联调在其核心 API 合入 `Sources/CharkleCore` 后完成。

---

## Out of Scope

- 空库自动写入示例素材的移除（由独立任务 [`12-03-first-run-quickstart-remove-sample-seed`](../12-03-first-run-quickstart-remove-sample-seed/prd.md) 负责）。
- 跨情绪板的持久化草稿池（决策 D2 明确不做）。
- 恢复页数据库备份导出与主动退出按钮（决策 D5 明确不做）；分享失败隔离目录与定期自动清理（决策 D6 明确不做）。
- macOS / Windows / Android / Web 四端实现，以及 `Sources/CharkleCore` 中 R4 守卫本体的数据库事务修改（由 `12-03-macos-data-safety` 负责）。
- 父任务中列出的 P1/P2 项（画廊读取失败空态、iOS Pinterest 返回范围、收件箱缩略图冒充原件、大库主线程布局、底栏动态字号等）。
- 为 `CharkleMobile.xcodeproj` 新建独立的 iOS XCTest Target（本轮沿用现有模式：纯逻辑入 `CharkleCore` + `Tests/CharkleTests` 单测/源码契约测试 + 模拟器手工验证脚本）。
