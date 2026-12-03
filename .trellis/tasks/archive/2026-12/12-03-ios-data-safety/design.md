# Design：iOS 数据安全（R1 离开确认 · R2 阻断恢复页 · R3 分享按项保留重试 · R4 核心守卫接入）

## 1. 架构总览与模块边界

为了在 iOS 工程无 XCTest Target 的前提下保证核心状态机与策略可被 `swift test` 严格覆盖，同时遵守 `.trellis/spec/backend/index.md`（`CharkleCore` 零 SwiftUI / 零 macOS 独占 API）与 `.trellis/spec/ios/index.md`（新建 iOS `.swift` 显式登记 4 处 `project.pbxproj`、遵守 `MobileUIParityRegressionTests` 视觉契约），本设计将改动拆为**共享纯逻辑层**（`Sources/CharkleCore`）与**iOS 宿主表现层**（`ios/CharkleMobile`）：

| 模块 | 新增/修改文件 | 职责 | 可测方式 |
| :--- | :--- | :--- | :--- |
| R1 纯状态机 | `Sources/CharkleCore/Moodboard/MoodboardSaveGuard.swift`（新建） | 编辑版本计数（排除纯视口变更）、并发保存防覆盖、`3s → 6s → 12s → 30s` 退避重试计算、离开拦截决策 | `swift test` 单元测试 |
| R1 iOS 协调与 UI | `ios/CharkleMobile/Stores/MobileAppStore.swift`、`ios/CharkleMobile/Views/MoodboardStudioView.swift`、`ios/CharkleMobile/Views/RootShellView.swift`、`ios/CharkleMobile/App/CharkleMobileApp.swift` | 活跃情绪板草稿会话、常驻「未保存」指示、全路径先试存再阻断确认、后台 `beginBackgroundTask` 刷盘 | 源码契约测试 + 模拟器验证 |
| R2 错误归类 | `Sources/CharkleCore/Contracts/LibraryOpenFailure.swift`（新建） | 将 `MediaPipeline` / `LibraryDatabase` 启动异常归类为 C6 平实中文原因、无敏感信息的技术详情与剪贴板诊断文本 | `swift test` 单元测试 |
| R2 启动与恢复页 | `ios/CharkleMobile/App/CharkleMobileApp.swift`、`ios/CharkleMobile/Views/MobileLibraryRecoveryView.swift`（新建，须登记 pbxproj） | 移除 `:memory:` 与 `try!`；根级 `.ready(MobileAppStore)` / `.failed(LibraryOpenFailure)` 状态切换；D5/C6 恢复页（仅「重试」与「复制路径与错误信息」） | 源码契约测试 + 模拟器验证 |
| R3 重试策略与摘要 | `Sources/CharkleCore/Import/ShareCaptureRetryPolicy.swift`（新建） | 单项结果分类、最多 5 次自动重试决策（达上限原位保留、永久错误一次提示后丢弃）、批次汇总中文提示 | `swift test` 单元测试 |
| R3 队列、消费与顶栏条 | `ios/CharkleMobile/App/MobileLibraryContainer.swift`、`ios/CharkleMobile/Stores/MobileAppStore.swift`、`ios/CharkleMobile/Views/MasonryGalleryView.swift` | `PendingSharePayload` 向后兼容重试字段；按项原位保留/删除；Path B 失败落盘；并发防重入；画廊顶部常驻「N 项分享未能导入 · 重试 / 丢弃」 | `swift test` 编解码单测 + 源码断言 + 模拟器验证 |
| R4 守卫接入 | `ios/CharkleMobile/Stores/MobileAppStore.swift`（依赖 `12-03-macos-data-safety` 的 `CharkleCore` API） | 切换至 `permanentlyDeleteTrashedAssets(ids:) -> PermanentDeleteResult`；仅按 `deletedIDs` 清理选择与自定义排序并采用 C5 统一文案 | 核心单测 + 源码契约更新 + 模拟器验证 |

> **约束提醒**：`Sources/CharkleCore/` 中新建的文件仅导入 `Foundation`，严禁 `import SwiftUI` 或未 `#if canImport(AppKit)` 守卫的 AppKit API，以确保 macOS / iOS / CLI 三方编译零警告。

---

## 2. R1 设计：情绪板保存状态机与全离开路径阻断（D2 · C1–C3）

### 2.1 纯逻辑状态机：`MoodboardSaveGuardState`（`CharkleCore`）

解决原 `MoodboardStudioView.swift:878-917` 中 `hasPendingSave: Bool` 的结构性缺陷（并发编辑时旧保存完成误清脏标志；保存失败后缺少自动退避重试），并严格落实 **C1** 与 **C2**：

```swift
public struct MoodboardSaveGuardState: Sendable, Equatable {
    public enum SaveStatus: Sendable, Equatable {
        case clean
        case dirtyPending
        case saving(revision: UInt64)
        case failed(error: String, attempt: Int)
    }

    /// C1 统一退避序列：3s → 6s → 12s → 30s，30s 封顶持续重试
    public static let defaultBackoffIntervals: [Duration] = [
        .seconds(3),
        .seconds(6),
        .seconds(12),
        .seconds(30)
    ]

    public private(set) var editRevision: UInt64 = 0
    public private(set) var savedRevision: UInt64 = 0
    public private(set) var inFlightRevision: UInt64? = nil
    public private(set) var consecutiveFailures: Int = 0
    public private(set) var lastError: String? = nil

    public var hasUnsavedChanges: Bool { editRevision != savedRevision }
    public var status: SaveStatus { ... }

    public mutating func markEdited() -> UInt64
    public mutating func beginSave() -> UInt64?          // 若无可保存变更或已有同版本在途则返回 nil
    public mutating func completeSaveSuccess(for revision: UInt64) -> Bool // 返回是否需要立即续存更新版本
    public mutating func completeSaveFailure(
        for revision: UInt64,
        error: String,
        backoffIntervals: [Duration] = Self.defaultBackoffIntervals
    ) -> Duration // 返回本次应等待的退避间隔（始终持续重试，30s 封顶）
    public mutating func resetForLoadedBoard()
    public mutating func discardUnsavedChanges()
}
```

- **单调修订号不变量**：
  - 每次**内容编辑**（增删/移动/缩放/旋转节点、便签、分组框、连线、墨迹、排版模式、标题/色板修改、撤销/重做）递增 `editRevision &+= 1`。
  - 开始落盘时快照 `(targetRevision = editRevision, document)`；落盘成功时仅推进 `savedRevision = max(savedRevision, targetRevision)`。若保存期间又发生了新编辑（`editRevision > savedRevision`），`hasUnsavedChanges` 保持 `true` 并立即触发下一轮保存。
- **C1 自动重试节奏**：
  - 退避序列严格为 **`3s → 6s → 12s → 30s`**（索引 `min(consecutiveFailures - 1, intervals.count - 1)`），到达 `30s` 后以 `30s` 封顶**持续重试**，不提前放弃。
  - 仅在画布活跃且 `scenePhase == .active` 时运行自动重试计时器；应用进入后台（`.background` / 离开前台）时暂停计时器；回到前台（`.active`）若仍 `hasUnsavedChanges` 则立即重试一次，若仍失败再从当前退避间隔继续。
  - 自动重试失败绝不重复弹 toast，仅更新 `lastError` 并刷新常驻「未保存」指示。用户点击「重试」时取消等待中的退避计时器并立即执行一次保存。
- **C2 视口不算内容**：
  - `MoodboardStudioView.swift:541-557` 的画布平移（`canvasPanGesture`）与双指缩放（`canvasPinchGesture`）以及适应视口（`fitCanvasToViewport`）均**严禁**调用 `markEdited()` 或 `scheduleSave()`。
  - 视口变化永远不递增 `editRevision`，永远不置位 `hasUnsavedChanges` / 「未保存」指示，也永远不阻断离开；若后续增加静默视口持久化且写盘失败，保持完全静默。

### 2.2 将活跃草稿会话提升至 `MobileAppStore`

为了同时拦住 `RootShellView` 的跨层跳转、iPad 侧栏切换、`⌃Tab` 快捷键、iPad 分屏尺寸类切换（`.regular` ⇄ `.compact`）以及 `CharkleMobileApp` 的 `scenePhase` 切换，在 `MobileAppStore` 上挂一个轻量的活跃画布协调状态（遵守 D2，不做跨板草稿池，始终只追踪当前打开的这一块画布）：

```swift
enum PendingMoodboardLeaveAction {
    case popCompactBoard                        // iPhone 导航返回情绪板列表
    case selectScope(MobileScope)               // iPad 侧栏切任意 scope（含切另一块情绪板）
    case openBoard(UUID)                        // 新建情绪板/搜索结果打开另一块板
    case revealAssetInLibrary(UUID, UUID)       // 画布节点「在素材库定位」
    case filterByTag(String)                    // 预览页点击标签跳出情绪板
    case openSettingsRoute(MobileSettingsRoute) // iPhone 深链跳设置页签
    case navigateCompactScope(MobileScope)      // iPhone 抽屉/搜索跳其他目录
}
```

- `MobileAppStore` 持有：
  - `activeMoodboardID: UUID?`
  - `activeMoodboardDraft: MoodboardDocument?`
  - `moodboardSaveGuard: MoodboardSaveGuardState`
  - `pendingMoodboardLeaveAction: PendingMoodboardLeaveAction?`
  - `isMoodboardLeaveConfirmPresented: Bool`
  - `isFlushingMoodboardLeave: Bool`（防止连点触发多次并发 flush）
- **Store 保存方法与防刷屏契约（C1）**：
  - 保留 `saveBoardDocument(_ document: MoodboardDocument, quiet: Bool = true) async -> MoodboardDocument?`（`MobileAppStore.swift:3245`）以兼容 `MobileLibraryOutcomesFilterSortTests.swift:109` 与 `addAssets(_:toBoard:)`。
  - 新增内部方法 `saveBoardDocumentDetailed(_ document: MoodboardDocument, showErrorToast: Bool) async -> Result<MoodboardDocument, Error>`：
    - 仅在首次防抖保存失败（从非 `.failed` 进入 `.failed`）或用户显式点击「重试」失败时可提示一次；所有后续自动重试均传 `showErrorToast: false`，绝不重复弹 toast，仅刷新常驻「未保存」状态与 `lastError`。
- **C3 离开门控与后台一次刷盘**：
  - 统一入口 `requestLeaveActiveMoodboard(_ action: PendingMoodboardLeaveAction)`：若 `!moodboardSaveGuard.hasUnsavedChanges` 直接执行 `action`；若有未保存修改，**先同步 `await` 尝试保存一次**（`flushActiveMoodboardNow()`），成功则直接执行 `action`（不弹窗），失败才缓存 `pendingMoodboardLeaveAction = action` 并拉起 D2 三按钮确认弹窗。
  - 退后台入口 `flushActiveMoodboardForBackground()`：暂停前台自动重试计时器；若 `hasUnsavedChanges`，申请 `UIApplication.shared.beginBackgroundTask(withName: "CharkleMoodboardFlush")` **尝试保存一次**，完成或 expiration handler 幂等调用 `endBackgroundTask`；若仍失败，完整保留 `activeMoodboardDraft` 与未保存态在内存中，等 `scenePhase == .active` 时立即自动重试一次。
- **兼容既有源码测试**：`MoodboardStudioView` 保留 `flushPendingSaveAsync() async -> Bool` 签名供 `appendAssetsToBoard`（`:1077`）和离开守卫复用，避免破坏 `MobileLibraryOutcomesFilterSortTests.swift:133`。

### 2.3 全离开路径清单与拦截矩阵

| # | 离开路径 | 入口锚点 | 拦截实现 |
| :--- | :--- | :--- | :--- |
| 1 | iPhone 导航返回按钮 & 左边缘侧滑返回 | `RootShellView.swift:476-492`、`MoodboardStudioView.swift:130-168` | `hasUnsavedChanges == true` 时动态设置 `.navigationBarBackButtonHidden(true)`（自动禁用侧滑返回）并在 `.topBarLeading` 显示自定义返回按钮，点击触发 `requestLeave(.popCompactBoard)`（C3 先试存一次，失败才弹窗）；已保存态保持系统原生返回与侧滑手势 |
| 2 | iPad 侧栏点击另一块情绪板或任意目录/视角 | `RootShellView.swift:257`、`SidebarNavigationView.swift:595,647,709,911,981,1050,1161,1199` | `onSelectScope` 统一改走 `RootShellView.requestScopeChange(_:)`，在修改 `store.scope` 之前先试存一次，失败阻断 |
| 3 | 新建情绪板后自动进入新板 | `RootShellView.swift:151-159, 766-776` | `openBoard(_:)` 先经守卫，先试存一次，失败不切换 |
| 4 | 画布选中节点「在素材库定位」 | `MoodboardStudioView.swift:643-645` → `RootShellView.swift:305, 489, 778-798` | `onRevealAssetInLibrary` 先经守卫，通过后才执行 `store.revealAssetInLibrary` |
| 5 | 画布双击进 `AssetDetailView` 后点标签跳转 | `RootShellView.swift:219-226` | 先关闭 `detailPresentation = nil`，再经守卫执行 `.filterByTag(tag)` |
| 6 | iPad 外接键盘 `⌃Tab` 切最近目录 | `RootShellView.swift:389-398` | 快捷键回调改为 `requestScopeChange(.folder(targetID))` |
| 7 | iPhone 深链跳设置 / 抽屉切目录 | `RootShellView.swift:134-138, 736-764` | `openSettings`（iPhone 切 `.settings` 时）与 `navigateToScope` 统一经过守卫 |
| 8 | 兜底防覆盖（`.task(id: boardID)` 与 `.onDisappear`） | `MoodboardStudioView.swift:169-183` | `.task(id: boardID)` 在 `flushPendingSaveAsync()` 返回 `false` 时中止切板、不清空撤销栈、不执行 `loadBoard()`；若当前 `activeMoodboardID == boardID && hasUnsavedChanges`（如 iPad 分屏尺寸类重建视图），直接恢复内存草稿而不被数据库旧数据覆盖；移除 `.onDisappear` 里的盲目清状态 |
| 9 | 应用退后台 / 回到前台（C1 · C3） | `CharkleMobileApp.swift:35-39` | 进入 `.background` 时暂停自动重试计时器并申请 `beginBackgroundTask` 尝试保存一次；若仍失败保留在内存；回到 `.active` 时若仍有未保存内容立即重试一次，失败后恢复 `3s → 6s → 12s → 30s` 退避 |

> **视口操作确认（C2）**：`MoodboardStudioView.swift:541-557` 的平移、缩放与视口适配不触发 `markEdited()`，上述 9 条路径在仅发生视口变化时均为 `hasUnsavedChanges == false`，零阻断直接放行。

### 2.4 常驻「未保存」UI 与阻断弹窗交互

- **常驻「未保存」指示**：放在 `MoodboardStudioView` 顶部导航栏 `.toolbar`（或画布顶部状态胶囊，紧邻主色板下方，确保横竖屏与 iPhone 窄屏均不遮挡标题或被省略号挤掉）：
  - `saving`（且曾失败或正在手动重试）：细微 spinner + `正在保存`
  - `failed`（持续常驻直到落盘成功）：柔和警示色紧凑胶囊，内含 `exclamationmark.triangle.fill` + `未保存` + `重试` 按钮（点按立即调用手动重试并取消退避等待；**注意**：严禁在 `ios/CharkleMobile/` 源码中使用中点 `·`，用 `HStack` 间距分隔以遵守 `MobileUIParityRegressionTests.swift:56`；字号 ≥ 12pt，圆角符合 4pt 网格）。
- **离开阻断弹窗（D2 · C3）**：仅在离开前同步保存一次失败后弹出；使用 SwiftUI `.alert("情绪板尚未保存", isPresented: $isMoodboardLeaveConfirmPresented)`（挂在 `RootShellView` 根部，确保 iPad 侧栏、键盘快捷键与 iPhone 导航返回均可稳定居中弹出且不会被点击空白误关）：
  - Message：`最新修改尚未保存到素材库（\(errorSummary)）。离开将丢失未保存的修改。`
  - 按钮 1：`重试保存` → 立即再次尝试保存，成功即执行挂起跳转，失败保留弹窗提示最新错误。
  - 按钮 2：`放弃修改`（`role: .destructive`）→ `discardUnsavedMoodboardDraft()` 后执行挂起跳转。
  - 按钮 3：`留在此处`（`role: .cancel`）→ 清空 `pendingMoodboardLeaveAction`，留在当前情绪板继续编辑与自动重试。

---

## 3. R2 设计：阻断式素材库恢复页与安全启动（D1 · D5 · C6）

### 3.1 启动状态机与去除 `try!`

重构 `ios/CharkleMobile/App/CharkleMobileApp.swift:5-42`：

```swift
@Observable
@MainActor
final class MobileLibraryBootstrapper {
    enum State {
        case ready(MobileAppStore)
        case failed(LibraryOpenFailure)
    }

    let libraryDirectory: URL
    private(set) var state: State
    private(set) var isRetrying: Bool = false
    var pendingBlockedOpenNotice: String? = nil

    init(libraryDirectory: URL = MobileLibraryContainer.rootDirectory()) {
        self.libraryDirectory = libraryDirectory
        self.state = Self.openInitialState(at: libraryDirectory)
    }

    private static func openInitialState(at directory: URL) -> State {
        do {
            let engine = try LiveCharkleEngine.make(appSupportDirectory: directory, startAutoSync: true)
            return .ready(MobileAppStore(engine: engine))
        } catch {
            return .failed(LibraryOpenFailure.classify(error: error, libraryDirectory: directory))
        }
    }

    func retry() async {
        guard !isRetrying else { return }
        isRetrying = true
        defer { isRetrying = false }
        let dir = libraryDirectory
        let result = await Task.detached(priority: .userInitiated) {
            Result { try LiveCharkleEngine.make(appSupportDirectory: dir, startAutoSync: true) }
        }.value
        switch result {
        case .success(let engine):
            pendingBlockedOpenNotice = nil
            state = .ready(MobileAppStore(engine: engine))
        case .failure(let error):
            MobileHaptics.error()
            state = .failed(LibraryOpenFailure.classify(error: error, libraryDirectory: dir))
        }
    }
}
```

- `CharkleMobileApp.body`：
  - `case .ready(let store):` 挂载 `RootShellView(store: store).id(ObjectIdentifier(store))` 并绑定 `.task { await store.bootstrap() }`、`.onOpenURL { ... }`、`.onChange(of: scenePhase) { ... }`。
  - `case .failed(let failure):` 挂载 `MobileLibraryRecoveryView(failure: failure, isRetrying: bootstrapper.isRetrying, blockedOpenNotice: bootstrapper.pendingBlockedOpenNotice, onRetry: { Task { await bootstrapper.retry() } })`。
  - 在 `.failed` 态收到 `.onOpenURL` 时：**严禁**调用 `store.handleIncomingURL`、**严禁**读取/清空 `UIPasteboard.general`、**严禁**删除任何 `PendingCaptures` 文件；仅更新 `pendingBlockedOpenNotice = "素材库尚未恢复，暂无法接收外部导入；恢复后可重新导入。"`。

### 3.2 错误归类：`LibraryOpenFailure`（`CharkleCore`）

在 `Sources/CharkleCore/Contracts/LibraryOpenFailure.swift` 定义跨端可复用的结构化错误说明（零 UI 耦合）：

- 字段：`title: String`（固定为 `无法打开素材库`，符合 **C6**）、`detail: String`（平实中文原因）、`technicalDetails: String`（脱敏后的底层错误摘要，放入可展开「技术详情」）、`libraryDirectory: URL`、`databaseURL: URL`、`storageKindLabel: String`、`failedAt: Date`。
- 诊断复制格式化方法：`diagnosticCopyText() -> String`，生成包含标题、中文原因、素材库目录路径、数据库文件路径、技术详情与时间的纯文本，供恢复页 **「复制路径与错误信息」** 按钮直接写入 `UIPasteboard.general`。
- 归类规则（按底层 `LibraryDatabaseError` / `NSError` 域与 SQLite 错误码/消息）：
  - Schema 版本高于当前 App（`requires a newer version of Charkle`）→ 「素材库由更新版本的 Charkle 创建，请升级应用后再打开。」
  - 只读 / 权限不足（`EACCES` / `EPERM` / `SQLITE_READONLY` / `readonly`）→ 「素材库目录或数据库文件没有写入权限。」
  - 磁盘空间不足（`ENOSPC` / `SQLITE_FULL` / `NSFileWriteOutOfSpaceError`）→ 「设备可用存储空间不足，无法打开素材库。」
  - 数据库损坏 / 非法格式（`SQLITE_CORRUPT` / `SQLITE_NOTADB` / `malformed`）→ 「素材库数据库文件可能已损坏，请检查设备备份或存储状态后再试。」
  - 锁冲突 / 忙（`SQLITE_BUSY` / `SQLITE_LOCKED`）→ 「素材库正被其他任务占用，请稍后重试。」
  - 其他 → 「无法打开本地素材库，请检查设备存储状态后重试。」
- 脱敏规则：不输出凭据、Token 或冗余堆栈。

### 3.3 扩展与外部写入隔离确认

- `ios/CharkleMobile.xcodeproj/project.pbxproj:272-312` 已确认全工程只有 `CharkleMobile` 与 `CharkleShareExtension`，无 Widget Extension 与 App Intents。
- `CharkleShareExtension` 仅向 `PendingCaptures` 写入待入库队列文件或通过深链/剪贴板唤醒主 App，绝不打开 `:memory:` 或回退数据库。
- 主 App 处于 `.failed` 态时不挂载 `MobileAppStore`，因而 `PendingCaptures` 文件、`shared-folders.json` 与 `UIPasteboard` 载荷全部保持原样；一旦用户点击「重试」成功，新建的 `MobileAppStore` 在 `bootstrap()` 中自动接管并排空队列。

### 3.4 `MobileLibraryRecoveryView`（新建，须登记 `project.pbxproj`）

严格遵守 **D5**、**C6**、`DESIGN.md` 与 `MobileUIParityRegressionTests`：
- **视觉规范**：
  - 纯中性工作室背景 `MobileTheme.galleryGround(for: colorScheme)`，中央单层卡片 `MobileTheme.surfaceElevated` + `16pt` 圆角 + `MobileTheme.hairline` 描边。
  - 无中点 `·`、无 `Color.purple`/`Color.indigo`、全部可读文字 ≥ `12pt`、圆角取 `8/12/16`。
- **内容与文案（C6）**：
  1. 警示图标（`exclamationmark.triangle.fill`）+ 标题固定 **「无法打开素材库」**。
  2. 正文：平实中文原因（`failure.detail`），若存在 `blockedOpenNotice` 以轻量次级提示展示。
  3. **素材库位置（只读等宽）**：显示存储位置标签（区分「共享容器」/「本机应用存储」），并将 `failure.databaseURL.path`（或目录路径）以 `.font(.system(size: 12, design: .monospaced))` 只读展示（支持 `.textSelection(.enabled)`，不可编辑）。
  4. **可展开的「技术详情」**：默认折叠，点击整行展开显示 `failure.technicalDetails`（等宽只读文本）。
- **操作按钮（严格遵守 D5，仅两项）**：
  1. 主按钮：**「重试」**（重试中展示 `ProgressView` 并 `.disabled(isRetrying)`）。
  2. 次按钮：**「复制路径与错误信息」**（点击将 `failure.diagnosticCopyText()` 写入 `UIPasteboard.general`，提供短时「已复制」状态反馈与轻量触觉反馈）。
  - **明确禁止**：不提供「导出诊断备份」/ `ActivityShareSheet`，不提供任何「退出」按钮（不调用 `exit`）。

---

## 4. R3 设计：系统分享按项清理、原位保留重试与画廊顶部接管条（D4 · D6）

### 4.1 队列数据模型向后兼容升级（`MobileLibraryContainer.swift`）

`PendingSharePayload`（`ios/CharkleMobile/App/MobileLibraryContainer.swift:283-327`）同时编入 `CharkleMobile` 与 `CharkleShareExtension`。为其新增可选/带默认值的重试元数据字段，并实现向后兼容 `init(from:)`（`decodeIfPresent` 默认值），保证旧版扩展或旧版队列 JSON 100% 可解码：

```swift
public var attemptCount: Int          // default 0；>= 5 即停止自动重试并进入顶部接管条
public var lastAttemptAt: Date?       // default nil
public var lastError: String?         // default nil
```

在 `MobileLibraryContainer` 仅新增必要的原位队列辅助方法（**不做隔离目录 `Failed/`，不做定期自动清理**）：
- `updatePendingCapture(_ payload: PendingSharePayload, at fileURL: URL) throws`（原子 `.atomic` 覆写原 JSON，不改文件名，不删暂存原件）。
- `deletePendingCapture(fileURL: URL, stagedFileName: String?)`（删除单条队列 JSON 与对应暂存原件；仅用于：入库成功、永久性错误一次提示后丢弃、以及用户确认「丢弃」）。
- `stageFailedDirectPayload(_ payload: PendingSharePayload, embeddedFileData: Data?) throws`（专用于 Path B：将深链或 `PasteboardShareEnvelope` 中可重试失败的条目及其二进制数据原子写入主 App 本地 `PendingCaptures/`，确保无 App Group 环境下失败项同样可原位保留并按次重试）。

### 4.2 纯逻辑策略：`ShareCaptureRetryPolicy`（`CharkleCore`）

按 **D6** 精简核心模型（移除 7 天保留期、14 天隔离期与隔离目录逻辑），在 `Sources/CharkleCore/Import/ShareCaptureRetryPolicy.swift` 定义纯逻辑与批处理结果模型：

```swift
public enum ShareIngestItemFailureKind: Sendable, Equatable {
    case retryable(reason: String)   // 网络解析失败、I/O 临时错误、engine.ingest 抛出异常或返回空
    case permanent(reason: String)   // 暂存文件已丢失、队列/载荷无法解析、空文本或无效链接
}

public enum ShareRetryDisposition: Sendable, Equatable {
    case keepForAutoRetry(nextAttemptCount: Int, reason: String)
    case stopAutoRetryKeepInPlace(nextAttemptCount: Int, reason: String)
    case dropPermanent(reason: String)
}

public struct ShareCaptureRetryPolicy: Sendable, Equatable {
    public let maxAutoAttempts: Int  // 默认 5（决策 D6）

    public init(maxAutoAttempts: Int = 5) {
        self.maxAutoAttempts = max(1, maxAutoAttempts)
    }

    public func shouldAutoRetry(attemptCount: Int) -> Bool {
        attemptCount < maxAutoAttempts
    }

    public func isExhausted(attemptCount: Int) -> Bool {
        attemptCount >= maxAutoAttempts
    }

    public func evaluateFailure(
        currentAttempts: Int,
        failure: ShareIngestItemFailureKind
    ) -> ShareRetryDisposition {
        switch failure {
        case .permanent(let reason):
            return .dropPermanent(reason: reason)
        case .retryable(let reason):
            let next = currentAttempts + 1
            if next < maxAutoAttempts {
                return .keepForAutoRetry(nextAttemptCount: next, reason: reason)
            } else {
                return .stopAutoRetryKeepInPlace(nextAttemptCount: next, reason: reason)
            }
        }
    }
}

public struct ShareCaptureBatchReport: Sendable, Equatable {
    public var importedAssetCount: Int = 0
    public var succeededItemCount: Int = 0
    public var retainedAutoRetryCount: Int = 0
    public var newlyExhaustedCount: Int = 0
    public var droppedPermanentCount: Int = 0
    public var firstErrorMessage: String? = nil

    public var totalFailedCount: Int {
        retainedAutoRetryCount + newlyExhaustedCount + droppedPermanentCount
    }

    public func summaryToast() -> (message: String, tone: ShareBatchToastTone)?
}
```

**批次汇总提示文案规则**：
- 全成功（`succeededItemCount > 0 && totalFailedCount == 0`）：
  `已接收来自系统分享的 \(importedAssetCount) 项素材`（`.success`）
- 部分成功 + 存在可重试/达上限失败（`succeededItemCount > 0 && totalFailedCount > 0`）：
  `已导入 \(importedAssetCount) 项分享，另有 \(totalFailedCount) 项未能导入`（`.warning`）
- 全失败且有可重试留存（`succeededItemCount == 0 && retainedAutoRetryCount > 0`）：
  `\(totalFailedCount) 项分享导入失败，已保留原件并将在下次打开时重试：\(firstError)`（`.error`）
- 全失败且仅含刚达 5 次上限项（`succeededItemCount == 0 && retainedAutoRetryCount == 0 && newlyExhaustedCount > 0`）：
  `\(newlyExhaustedCount) 项分享多次导入失败，已保留原件，可在画廊顶部重试或丢弃`（`.warning`）
- 仅含永久性不可恢复错误（`succeededItemCount == 0 && retainedAutoRetryCount == 0 && newlyExhaustedCount == 0 && droppedPermanentCount > 0`）：
  `\(droppedPermanentCount) 项分享内容已失效或无法解析，已移除：\(firstError)`（`.error`，一次性提示）

### 4.3 主 App 消费流程改造（`MobileAppStore.swift:974-1145`）

1. **并发防重入**：`MobileAppStore` 增加 `@ObservationIgnored private var isDrainingShareCaptures = false`；在 `drainPendingShareCaptures(includeExhausted: Bool = false)` 与 `drainPasteboardShareEnvelopeIfPresent()` 入口加守卫 `guard !isDrainingShareCaptures else { return }`，防止冷启动 `bootstrap()` + `onOpenURL` + `scenePhase == .active` 并发消费同一队列文件。
2. **单项执行 `ingestSingleSharePayload` 返回结构化结果**：
   ```swift
   private enum SingleShareIngestResult {
       case succeeded([AssetRecord])
       case failed(ShareIngestItemFailureKind)
   }
   ```
   - 移除 `:1142` 循环内的覆盖式 `showToast`，统一由批次末尾的 `ShareCaptureBatchReport.summaryToast()` 提示。
   - `.file` 缺少 `stagedFileName` 或磁盘原件与 `embeddedFiles` 均不存在 → `.failed(.permanent(reason: "暂存文件已丢失"))`。
   - `.webURL` 无法解析或 `.text` 为空 → `.failed(.permanent(reason: "分享内容为空或无法解析"))`。
   - `engine.ingest` 抛出异常 → `.failed(.retryable(reason: error.localizedDescription))`。
   - `engine.ingest` 返回空数组 → `.failed(.retryable(reason: "未生成可入库的素材记录"))`。
   - `engine.ingest` 成功生成了资产记录，后续补打标签（`:1133-1139`）失败：不回滚为队列失败（避免下次重复入库产生副本），按 `.succeeded(imported)` 清理队列并记录日志。
3. **Path A（`drainPendingShareCaptures(includeExhausted:)`）**：
   - 自动前台触发时 `includeExhausted == false`：扫描 `PendingCaptures/` 下所有 `capture-*.json`：
     - **文件读取 I/O 失败**（`Data(contentsOf:)` 抛错）→ 原位不动，不删除，计入 `retainedAutoRetryCount` 留待下次。
     - **JSON 无法解码**（永久性载荷损坏）→ 调用 `deletePendingCapture` 删除该坏 JSON，计入 `droppedPermanentCount`（发一次性提示后丢弃）。
     - **`policy.isExhausted(attemptCount: payload.attemptCount)`（即 `>= 5`）**：当 `includeExhausted == false` 时跳过自动重试，**原位保留**不删除，仅计入 `exhaustedShareCaptureCount` 驱动画廊顶部常驻条。
     - **其余项**：执行 `ingestSingleSharePayload`：
       - `.succeeded` → 调用 `deletePendingCapture(fileURL:stagedFileName:)` 清理 JSON 与暂存原件。
       - `.failed(kind)` → 经 `policy.evaluateFailure(currentAttempts: payload.attemptCount, failure: kind)` 路由：
         - `.keepForAutoRetry(next, reason)` → 原地原子更新 `attemptCount = next`、`lastAttemptAt = now`、`lastError = reason`，**保留暂存原件**，计入 `retainedAutoRetryCount`。
         - `.stopAutoRetryKeepInPlace(next, reason)` → 原地原子更新 `attemptCount = next`、`lastAttemptAt = now`、`lastError = reason`，**原位保留 JSON 与暂存原件**（不移动、不删除），计入 `newlyExhaustedCount`。
         - `.dropPermanent(reason)` → 调用 `deletePendingCapture(fileURL:stagedFileName:)` 立即丢弃，计入 `droppedPermanentCount`。
   - 批次结束刷新 `exhaustedShareCaptureCount`（扫描磁盘上 `attemptCount >= 5` 的现存条目数，保证重启 App 后顶部常驻条仍准确可见）。
4. **Path B（`drainPasteboardShareEnvelopeIfPresent` & `decodeDeepLinkImportPayloads`）**：
   - 剪贴板读取后先进入受保护批处理，逐项尝试入库；若某项返回 `.failed(.retryable)`，使用 `attemptCount = 1` 与 `lastError` 立即调用 `MobileLibraryContainer.stageFailedDirectPayload(updatedPayload, embeddedFileData: embeddedFiles[name])` 原位写入主 App 本地 `PendingCaptures/`，随后再清空剪贴板；永久性错误项不落盘，计入 `droppedPermanentCount` 发一次性提示；统一复用 `ShareCaptureBatchReport.summaryToast()`。
5. **分享扩展侧核实（`ShareViewController.swift`）**：
   - Path A（`:202-261`）已逐项复制原件后再原子写 `capture-*.json`，主 App 只扫描 `capture-*.json`，因此扩展侧不需要改动写入协议，仅需确保 `PendingSharePayload` 新字段带默认参数、不破坏扩展编译。

### 4.4 画廊顶部常驻条「N 项分享未能导入 · 重试 / 丢弃」（D6）

- **Store 驱动状态与操作（`MobileAppStore`）**：
  - `var exhaustedShareCaptureCount: Int = 0`（在 `bootstrap()` 及每次 drain / 重试 / 丢弃后由 `refreshExhaustedShareCaptureCount()` 同步）。
  - `var isRetryingExhaustedShareCaptures: Bool = false`
  - `func retryExhaustedShareCaptures() async`：扫描 `PendingCaptures/` 中 `attemptCount >= 5` 的条目，将其 `attemptCount` 重置为 `0`、`lastError = nil` 并原子写回原 JSON，随后立即调用 `drainPendingShareCaptures()` 重新尝试入库（若再次失败将重新计数并按批次汇总提示，顶部条同步刷新）。
  - `func discardExhaustedShareCaptures() async`：在用户二次确认后调用，逐条删除 `attemptCount >= 5` 的队列 JSON 及对应暂存原件，刷新 `exhaustedShareCaptureCount` 并给出轻提示「已丢弃 N 项未能导入的分享」。
- **画廊顶部 UI 挂点（`ios/CharkleMobile/Views/MasonryGalleryView.swift:1580-1600`）**：
  - 仅当 `store.exhaustedShareCaptureCount > 0` 时，在 `MasonryGalleryView` 顶部（浮动顶栏下方，与 `GalleryReorderModeBanner` `:1591-1599` 同级；当 `isReorderModeActive` 时两者以 `VStack(spacing: 8)` 纵向排布避免重叠）常驻展示该横幅，iPhone 与 iPad 画廊均可见。
  - **实现细节与视觉回归契约**：
    - 语义与文案严格对应 D6「N 项分享未能导入 · 重试 / 丢弃」：左侧警示图标 `exclamationmark.triangle.fill` + `Text("\(store.exhaustedShareCaptureCount) 项分享未能导入")`，右侧紧接 **「重试」** 按钮与 **「丢弃」** 按钮（按钮间以紧凑视觉分隔与间距排布；**严禁**在 `ios/CharkleMobile/` 源码中使用字面中点字符 `·`，确保通过 `MobileUIParityRegressionTests.swift:56`；可读字号 ≥ 12pt，圆角符合 4pt 网格，无紫/靛色）。
    - 点击 **「丢弃」** 不直接删除，先弹出二次确认 `.alert("丢弃未能导入的分享？", isPresented: $isDiscardExhaustedSharesAlertPresented)`：
      - Message：`将永久删除这 \(store.exhaustedShareCaptureCount) 项未能导入的分享记录和暂存文件，操作不可撤销。`
      - 按钮 1：`丢弃`（`role: .destructive`）→ 调用 `await store.discardExhaustedShareCaptures()`
      - 按钮 2：`取消`（`role: .cancel`）

---

## 5. R4 设计：接入 Swift 核心彻底删除回收站守卫（D3 · C4 · C5）

### 5.1 对齐 `12-03-macos-data-safety` 的精确核心契约

严格采用兄弟任务 [`12-03-macos-data-safety/design.md`](../12-03-macos-data-safety/design.md) 已定稿的 `CharkleCore` 契约：

```swift
// Sources/CharkleCore/Contracts/CoreModels.swift
public nonisolated struct PermanentDeleteResult: Equatable, Hashable, Codable, Sendable {
    public let deletedIDs: [UUID]
    public let skippedNonTrashedIDs: [UUID]
    public let missingIDs: [UUID]

    public var deletedCount: Int { deletedIDs.count }
    public var skippedNonTrashedCount: Int { skippedNonTrashedIDs.count }
    public var missingCount: Int { missingIDs.count }
    public var skippedCount: Int { skippedNonTrashedIDs.count + missingIDs.count }
}

// Sources/CharkleCore/Contracts/CoreServiceProtocols.swift
func permanentlyDeleteTrashedAssets(ids: [UUID]) async throws -> PermanentDeleteResult
// 旧签名 func permanentlyDeleteAssets(ids: [UUID]) async throws 保留并委托至守卫实现
```

去重路径 `resolveDuplicateGroups(..., disposal: .permanentlyDelete)`（`LiveCharkleEngine.swift:3318`）在核心层走内部 `performPermanentDelete(ids:requireTrashed: false)`，不受此守卫影响。

### 5.2 `MobileAppStore.permanentlyDelete(ids:)` 改造（`MobileAppStore.swift:2569-2605`）

1. 去除原有 `:2576-2584` 逐条 `engine.fetchAsset(id:)` 的竞态预检循环，对入参有序去重后直接调用 `let result = try await engine.permanentlyDeleteTrashedAssets(ids: uniqueIDs)`（由数据库写事务原子校验 `asset.isTrashed == true` 并仅清理真实删除项的磁盘文件）。
2. 错误处理：`catch` 分支执行 `MobileHaptics.error()` + `showToast("彻底删除失败：\(error.localizedDescription)", tone: .error)` + `return false`。
3. **零删除分支（`result.deletedIDs.isEmpty`）**：
   - 若 `result.skippedNonTrashedCount > 0`：严格使用 **C5** 文案 `showToast("所选素材已不在回收站，未删除", tone: .warning)`。
   - 若 `result.skippedNonTrashedCount == 0 && result.missingCount > 0`：`showToast("素材已不存在，未删除", tone: .warning)`。
   - 执行 `await reloadAll()` 并返回 `false`（因此 `MasonryGalleryView.swift:1815` 保留多选态、`AssetDetailView.swift:571` 不错误关闭详情页）。
4. **真实删除分支（`!result.deletedIDs.isEmpty`）**：
   - `let deletedSet = Set(result.deletedIDs)`（**C4**：严禁清理 `skippedNonTrashedIDs` 的选择与排序）。
   - `selectedAssetIDs.subtract(deletedSet)`；仅当 `selectedAssetID` 在 `deletedSet` 中才置 `nil`。
   - **严格保序**：先 `await reloadAll()`（完成版本栈主版本槽位交接），再 `removeFromCustomOrder(deletedSet)`（同步更新 `Tests/CharkleTests/MobileLibraryOutcomesFilterSortTests.swift:175` 的源码断言）。
   - **严格使用 C5 提示文案**：
     - `result.skippedNonTrashedCount == 0`：`MobileHaptics.warning()` + `showToast("已彻底删除 \(result.deletedCount) 项素材", tone: .success)`
     - `result.skippedNonTrashedCount > 0`：`MobileHaptics.warning()` + `showToast("已彻底删除 \(result.deletedCount) 项素材，\(result.skippedNonTrashedCount) 项已不在回收站，未删除", tone: .warning)`
   - 若已连云端后端则后台 `syncNow(quiet: true)`，返回 `true`。
5. **视图调用点复核**：`MasonryGalleryView.swift:1815, 1836`、`AssetDetailView.swift:571`、`FilterBarView.swift:1134` 均已复用 `store.permanentlyDelete(ids:)`，无需改动交互入口，自动享受核心守卫、真实清理与 C5 文案。

---

## 6. 取舍与风险控制

- **为什么将情绪板活跃草稿协调挂到 `MobileAppStore` 而非留在 `MoodboardStudioView.@State`**：iPad 侧栏、`⌃Tab` 快捷键、预览页标签跳转与 `CharkleMobileApp.scenePhase` 都在 `MoodboardStudioView` 之外；由 Store 统一持有单板草稿守卫，可以在视图切换前先试存再拦截，同时避免 iPad 分屏尺寸类切换导致的 `@State` 重建丢稿，且严格遵守 D2（单活板，不做跨板草稿池）。
- **为什么离开阻断优先选 `.alert` 而非 `.confirmationDialog`**：iPad 上 `confirmationDialog` 会渲染为锚定弹窗，从键盘快捷键或侧栏触发时缺少清晰锚点，且点击外部空白区域易隐式取消；`.alert` 居中强阻断，三按钮语义清晰，iPhone 与 iPad 体验一致。
- **为什么 R2 重试采用重建全新 `MobileAppStore` 实例 + `.id(ObjectIdentifier(store))`**：彻底避免失败态残留任何半初始化缓存、观察者或旧引擎引用。
- **既有契约测试保护**：实施时需同步关注 `MobileLibraryOutcomesFilterSortTests.swift`（`:109`, `:133`, `:175`）与 `MobileUIParityRegressionTests.swift:56`（严禁源码中出现字面 `·`、禁止紫/靛色、可读字号 ≥ 12pt、圆角网格），尤其是 R1 常驻「未保存」胶囊与 R3 画廊顶部常驻条必须用 `HStack` 布局分隔而非字面 `·`。
