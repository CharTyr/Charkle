# 实施计划：macOS 数据安全与 Swift 核心守卫

> 对应设计：[design.md](./design.md) · 对应 PRD：[prd.md](./prd.md)  
> 作用域：仅修改 `Sources/CharkleCore/`、`Sources/CharkleCanvas/`、`Sources/CharkleApp/`、`Tests/CharkleTests/`（不碰 `ios/`、`windows/`、`android/`、`web/`，不碰 `seedSampleLibraryIfEmpty`）。

---

## 执行清单（按依赖顺序）

### 阶段 1：R4 Swift 核心彻底删除守卫 & 素材库路径真源（`CharkleCore` + `LibraryStore`）

- [ ] **1.1 新增结果模型与统一路径方法**
  - `Sources/CharkleCore/Contracts/CoreModels.swift`：新增 `PermanentDeleteResult`（`deletedIDs`、`skippedNonTrashedIDs`、`missingIDs` 及计数便捷属性）。
  - `Sources/CharkleCore/Contracts/CoreServiceProtocols.swift`：
    - 在 `CharkleEngineProtocol` 新增 `permanentlyDeleteTrashedAssets(ids: [UUID]) async throws -> PermanentDeleteResult`；
    - 在 `CharkleEngineProtocol` 扩展中提供 `permanentlyDeleteAssets(ids:)` 默认委托实现；
    - 在 `CharkleEngineFactory` 新增 `defaultLibraryDirectory()` 与 `databaseFileURL(in:)`。
- [ ] **1.2 落地引擎事务守卫与去重内部豁免**
  - `Sources/CharkleCore/LiveCharkleEngine.swift`：
    - 抽离私有 `performPermanentDelete(ids: [UUID], requireTrashed: Bool) async throws -> PermanentDeleteResult`，在 `database.transaction` 内逐条校验 `asset.isTrashed`；
    - `permanentlyDeleteTrashedAssets(ids:)` 与 `permanentlyDeleteAssets(ids:)` 走 `requireTrashed: true`；
    - `resolveDuplicateGroups(_:disposal:mergeMetadata:)`（`:3318`）在 `.permanentlyDelete` 分支改为调用 `performPermanentDelete(ids: txOutcome.removedIDs, requireTrashed: false)`；
    - `LiveCharkleEngine.make(appSupportDirectory:startAutoSync:)`（`:6599`）复用 `CharkleEngineFactory.defaultLibraryDirectory()` 与 `databaseFileURL(in:)`。
  - `Sources/CharkleCore/Stubs/PlaceholderEngine.swift`：同步实现 `permanentlyDeleteTrashedAssets(ids:)` 与委托版 `permanentlyDeleteAssets(ids:)`。
- [ ] **1.3 macOS Store 与全部 5 处彻底删除 Toast 接入（C4 / C5）**
  - `Sources/CharkleApp/Stores/LibraryStore.swift`（`:2834-2852`）：`permanentlyDeleteAssets(_:)` 改调 `engine.permanentlyDeleteTrashedAssets(ids:)`，返回 `PermanentDeleteResult?`，仅驱逐 `result.deletedIDs`，新增统一 `permanentDeleteToast(for:fallbackError:)` 构造器，严格输出 C5 文案（「已彻底删除 N 项素材」/「已彻底删除 N 项素材，M 项已不在回收站，未删除」/ warning「所选素材已不在回收站，未删除」，其中 `M = result.skippedCount` 将 `missingIDs` 计入 M）。
  - 更新全部 5 处 UI 调用点按真实结果展示 Toast（并在 Quick Look / Inspector 仅确认删除目标后关闭预览）：
    - `Sources/CharkleApp/Views/MainWindowView.swift:608-609`
    - `Sources/CharkleApp/Views/InspectorView.swift:183-184`、`:1152-1153`
    - `Sources/CharkleApp/Views/QuickLookOverlayView.swift:1650-1651`
    - `Sources/CharkleApp/Notch/NotchShelfView.swift:788-789`

### 阶段 2：R2 素材库打不开 → 阻断式恢复页（`CharkleApp`）

- [ ] **2.1 重构 `CharkleRuntime` 为互斥状态机**
  - `Sources/CharkleApp/CharkleAppEntry.swift`：
    - 抽出 `CharkleLiveSession`、`LibraryStartupFailure`、`CharkleRuntimeState`（`.ready` / `.recovery`）；
    - 移除 `PlaceholderCharkleEngine()` 生产回退（`:71`）；支持可注入 `libraryDirectory` 与 `engineFactory`；
    - 实现 `retryOpenLibrary() async -> Bool`，成功后重建全套 `CharkleLiveSession` 并触发 `startAppKitServicesIfNeeded()`；
    - `startAppKitServicesIfNeeded()`、所有采集/同步/极简模式/导入入口严格守卫 `guard let session = activeSession else { return }`；
    - `CharkleAppDelegate.applicationWillFinishLaunching`（`:918-922`）在 `!CharkleRuntime.shared.isReady` 时禁止切换 `.accessory`，确保显示恢复窗口；
    - `MainWindowSceneHost` 根据 `runtime.state` 互斥渲染 `LibraryRecoveryView` 或 `MainWindowView.id(session.id)`；
    - `CharkleMenuBarContentView` 与 `.commands` 在恢复态禁用/隐藏全部写入与工作区命令。
  - `Sources/CharkleApp/Views/Settings/ExtensionsSettingsPane.swift:22`、`ExternalAgentsSettingsPane.swift:28`：适配 `activeSession?.extensionBridge` 或显式传参。
  - `Sources/CharkleApp/Stores/AppCoordinatorStore.swift:141` 与 `Sources/CharkleApp/Views/MainWindowView.swift:615-632`：移除旧 `engineStartupError` 与可关闭初始化失败 alert。
- [ ] **2.2 新增 `LibraryRecoveryView.swift`（C6 / D5）**
  - 新建 `Sources/CharkleApp/Views/LibraryRecoveryView.swift`：全出血中性画布 + 顶部 `CharkleWindowDragArea()`（避让交通灯）+ `CharkleWindowChromeBridge()` + 单层居中恢复卡片（标题「无法打开素材库」+ 平实中文原因归因 + 默认折叠的可展开「技术详情」区［使用 `CharkleDisclosureGroup` / 全行可点击，展示原始错误］+ 等宽字体只读素材库路径 + 桌面端三按钮「重试 / 打开所在位置 / 退出」）；支持 Light/Dark、Reduce Transparency、Reduce Motion。

### 阶段 3：R1 情绪板保存保稿、自动重试与全路径离开拦截（`CharkleApp` + `CharkleCanvas`）

- [ ] **3.1 `MoodboardStore` 修订号保稿与退避自动重试（C1 / C2 / C3）**
  - `Sources/CharkleApp/Stores/MoodboardStore.swift`：
    - 引入 `MoodboardSaveState`、`documentEditRevision` / `lastPersistedRevision`、串行 `inFlightSaveTask`、`3s → 6s → 12s → 30s`（30s 封顶持续重试，支持构造注入测试退避）`autoRetryTask`，以及 `NSApplication.didResignActiveNotification` / `didHideNotification` 暂停重试与 `didBecomeActiveNotification` 回到前台立即重试一次；自动重试失败不重弹 Toast，仅刷新常驻「未保存」标记；
    - 改造 `commitMutation` / `undo` / `redo` / `scheduleSave` / `flushPendingSave() -> Bool` / `retrySaveNow() -> Bool`（立即执行）/ `discardUnsavedChanges()`；
    - 调整 `persistViewportQuietly(center:zoom:)`（`:391-410`）：`:401` 改为守卫 `!hasUnsavedChanges`，纯视口保存失败保持静默，绝不置位「未保存」也不阻断离开（C2）；
    - 加固 `reloadActiveBoardIfNeeded(id:)` 在 `hasUnsavedChanges` 时绝不覆盖内存 `activeBoard`；
    - 加固 `openBoard(id:)` / `createBlankBoard` / `createBoardFromSelection` / `confirmProposal` 在保存失败时拒绝切板；`deleteBoard(id:)` 清理目标板脏状态；
    - 保留 `triggerImmediateSaveFlush(waitForCompletion:)` 供终止兜底并维持 `AuditFixShellTests:90`。
- [ ] **3.2 草稿同步提交与画布常驻「未保存」指示**
  - `Sources/CharkleCanvas/MoodboardNodeViews.swift`（`:683`、`:909`）与 `Sources/CharkleApp/Views/InspectorView.swift`（`:3103`）：监听 `willCheckMoodboardUnsavedChangesNotification` 在离开检查前同步提交便签/分组框/标题备注草稿。
  - `Sources/CharkleCanvas/MoodboardCanvasView.swift`（`:257-270`）：支持额外右侧顶栏避让，防止常驻「未保存」胶囊与 `BoardPaletteHeaderStrip` 重叠。
  - `Sources/CharkleApp/Views/MainWindowView.swift`（`:3728-3756`）与 `InspectorView.swift`（`:2715`）：接入常驻「未保存 + 重试」玻璃胶囊（自动重试失败不重弹 Toast 仅原地刷新胶囊、悬停显示错误详情、点「重试」立即执行、重试中显示紧凑进度、成功后消失）及检查器轻量 Hairline 失败提示。
- [ ] **3.3 全路径离开阻断拦截与 D2 三按钮确认弹窗**
  - `Sources/CharkleApp/Stores/AppCoordinatorStore.swift` & `CharkleAppEntry.swift`：实现 `PendingMoodboardLeavePrompt` 与 `guardLeavingActiveMoodboardIfNeeded(onProceed:onStay:)`。
  - 接线全部 5 类离开路径：
    1. 切板 / 建新板（`MainWindowView`、`MoodboardGeneratorSheet`、`CharkleAppEntry` `⇧⌘N` 与 PureRef Toast）；
    2. 离开情绪板目的地（`navigate(to:)`、`onSearchByColorHex`、`revealAssetInLibrary`、`InspectorView`/`QuickLook` 搜色与点标签、`JumpAnywhere`、`⌃Tab`、下载活动跳转、导入包自动跳目录）；
    3. 极简刘海模式（`CharkleRuntime.enterMinimalCaptureMode()`）；
    4. 关闭主窗口（在 `CharkleWindowChromeBridge` / 独立 `MainWindowCloseGuardDelegate` 实现链式代理转发 + `windowShouldClose(_:)`）；
    5. 退出应用与更新重启（`CharkleAppDelegate.applicationShouldTerminate(_:)` 返回 `.terminateLater`；菜单栏「退出 Charkle」去掉前置 `markTerminating()`；`AppUpdateSheetView` / `AdvancedAboutSettingsPane` 安装重启前先过离开门控）。
  - 在 `MainWindowView` 挂载 D2 阻断确认（标题「当前情绪板有未保存的修改」，三按钮「重试保存 / 放弃修改 / 留在此处」，含无窗口时的 `NSAlert` 兜底）。

### 阶段 4：测试补充与既有测试适配（`Tests/CharkleTests/`）

- [ ] **4.1 适配既有 9 处直接调用 `permanentlyDeleteAssets` 的核心测试（补前置 `isTrashed = true`）**
  - `Tests/CharkleTests/AuditSyncAndImportRegressionTests.swift:233`
  - `Tests/CharkleTests/DriveSyncTests.swift:314`、`:398`
  - `Tests/CharkleTests/LinkedOriginalImportAndSyncTests.swift:106`
  - `Tests/CharkleTests/MultiBackendAndAITests.swift:241`
  - `Tests/CharkleTests/MultiBackendAndICloudTests.swift:140`、`:210`
  - `Tests/CharkleTests/PerformanceAndNotchTests.swift:543`
  - `Tests/CharkleTests/SwarmCoreAuditTests.swift:461`
- [ ] **4.2 新增 `Tests/CharkleTests/MacOSDataSafetyTests.swift`**
  - 覆盖 R4 核心守卫（单活跃、混合批次、遗留签名、去重 `.permanentlyDelete` 回归、`PlaceholderCharkleEngine`、`LibraryStore` 真实计数与 C5 Toast 文案含 `missingIDs` 计入 M）；
  - 覆盖 R1 `MoodboardStore`（可控失败 Fake Engine：失败保稿、`reloadActiveBoardIfNeeded` 防覆盖、并发编辑不丢、`3s → 6s → 12s → 30s` 30s 封顶持续自动重试、隐藏/失活暂停与回到前台立即重试一次、手动「重试」立即执行、C2 `persistViewportQuietly` 失败不置「未保存」不阻断离开、C3 离开前先试存再阻断切板、`discardUnsavedChanges` 后放行）；
  - 覆盖 R2 `CharkleRuntime`（失败进入 `.recovery` 零写入隔离、只读/损坏库文件报错归类、`retryOpenLibrary()` 重建引擎进入 `.ready`）。

---

## 验证命令

```bash
# 1. 严格零警告编译（含全部测试目标）
swift build --build-tests -Xswiftc -warnings-as-errors

# 2. 定向运行本任务新增与直接相关测试套件
swift test --skip-build --filter "MacOSDataSafetyTests|SmartDeduplicatorTests|AuditFixShellTests|AuditFixMoodboardTests|DriveSyncTests|LinkedOriginalImportAndSyncTests"

# 3. 全量 Swift 测试套件（验证 AC8 与 9 处同步测试适配无回归）
swift test --skip-build

# 4. 伴生插件回归（遵循后端/跨端质量门禁）
node scripts/test-figma-plugin.cjs

# 5. 检查是否出现 iCloud 冲突重复文件（* 2.swift 等）
git ls-files --others --exclude-standard | grep ' 2\.' || echo "clean: no duplicate files"
```

---

## 高风险文件与避坑提示

| 文件 | 风险点 | 防护要点 |
| :--- | :--- | :--- |
| `Sources/CharkleApp/CharkleAppEntry.swift` | 涉及应用启动、`NSApplicationDelegate`、`.terminateLater` 与 macOS 15 `AppGraph` 子图陷阱 | 严禁在 `init()` 中同步触碰 `NSHostingView` / `NSPanel` / `NSApp`；`applicationShouldTerminate` 返回 `.terminateLater` 的每条分支（含无主窗兜底）都必须保证精确调用一次 `reply(toApplicationShouldTerminate:)`；保留 `moodboards.triggerImmediateSaveFlush()` 以通过 `AuditFixShellTests:90` |
| `Sources/CharkleApp/DesignSystem/CharkleTheme.swift` | `CharkleWindowChromeBridge` 挂接 `NSWindowDelegate` 拦截关闭 | 必须保留并转发 SwiftUI 原生 `window.delegate` 回调，禁止覆盖丢失系统窗口事件；`windowShouldClose` 需用一次性 bypass 标志防止 programmatic `window.close()` 递归死循环 |
| `Sources/CharkleApp/Views/MainWindowView.swift` | 5,700 行巨型文件，存在多处直接赋值 `coordinator.selectedDestination` 的旁路 | 逐一核对 PRD 中列出的全部 10+ 处直改点，全部收敛到 `guardLeavingActiveMoodboardIfNeeded`；不破坏 `AuditFixShellTests:55` 等源码断言 |
| `Sources/CharkleApp/Stores/MoodboardStore.swift` | 并发编辑与串行保存交错竞态；Swift 6 `@Observable` 观测隔离 | 用 `@ObservationIgnored` 存放 `Task` 与 `NSObjectProtocol`，并在 `isolated deinit` 全部取消/反注册；绝不在保存成功前推进 `lastPersistedRevision` |
| `Sources/CharkleCore/LiveCharkleEngine.swift` | 与 iOS 共享核心；`removeDeletedMedia` 文件清理 | 校验必须落在 `database.transaction` 内部；不可引入 AppKit-only 类型；确保被跳过素材不写入 `deleted.drive.*` / `deleted.content.*` / `media.cleanup.*` |

---

## 回滚检查点

1. **检查点 1（完成阶段 1 后）**：单独运行 `swift build --build-tests -Xswiftc -warnings-as-errors` 与 `DriveSyncTests` / `SmartDeduplicatorTests`，确认 Swift Core R4 守卫独立绿灯。
2. **检查点 2（完成阶段 2 后）**：单独验证恢复态启动与重试切换，确认零写入隔离且正常启动无回归。
3. **检查点 3（完成阶段 3 + 4 后）**：跑完全量验证命令（含 `git ls-files` 重复文件检查与纯净度审查）。
4. 若需回滚，本任务未变更 SQLite 表结构与云同步协议，按阶段回退对应 Swift 文件即可无损复原。
