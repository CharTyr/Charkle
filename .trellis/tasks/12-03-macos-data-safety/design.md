# 技术设计：macOS 数据安全与 Swift 核心守卫

> 对应 PRD：[prd.md](./prd.md) · 父任务：[12-03-cross-platform-data-safety-failure-states](../12-03-cross-platform-data-safety-failure-states/prd.md)  
> 适用范围：`Sources/CharkleCore/`、`Sources/CharkleCanvas/`、`Sources/CharkleApp/`、`Tests/CharkleTests/`

---

## 1. 模块边界与职责划分

| 模块 | 本次职责 | 禁止跨越的边界 |
| :--- | :--- | :--- |
| **`CharkleCore`** | 1) 定义 `PermanentDeleteResult` 与 `permanentlyDeleteTrashedAssets(ids:)` 事务守卫；2) 暴露 `CharkleEngineFactory.defaultLibraryDirectory()` 单一路径真源；3) `LiveCharkleEngine` 与 `PlaceholderCharkleEngine` 同步实现 | 严禁引入 `SwiftUI` 或未做 `#if canImport(AppKit)` 防护的 macOS 专用 API，确保 `ios/` 编译与行为 100% 兼容 |
| **`CharkleCanvas`** | 1) `MoodboardCanvasView` 接收顶部右侧避让宽度（`trailingHeaderClearance`），避免常驻「未保存」胶囊遮挡 `BoardPaletteHeaderStrip`；2) 响应同步草稿提交信号，确保离开画布前便签/分组框文字不丢 | 不直接持有存储重试状态或弹 AppKit 退出框 |
| **`CharkleApp`** | 1) `CharkleRuntime` 拆分为 `.ready(CharkleLiveSession)` / `.recovery(LibraryStartupFailure)` 状态机，移除生产 `PlaceholderCharkleEngine` 回退；2) 新增阻断式 `LibraryRecoveryView`（C6 / D5）；3) `MoodboardStore` 基于修订号保稿、`3s → 6s → 12s → 30s`（30s 封顶）持续自动重试与前后台暂停/恢复（C1），纯视口变更静默（C2）；4) 统一「离开情绪板」先试存再阻断拦截器覆盖切板/导航/极简模式/关窗/退出/更新重启（C3 / D2）；5) `LibraryStore` 接入 R4 守卫并按 C5 统一文案报 Toast | 不修改 `ios/`、`windows/`、`android/`、`web/`；不改动 `seedSampleLibraryIfEmpty` |

---

## 2. R4-Core：Swift 核心彻底删除守卫设计

### 2.1 数据模型与协议签名

在 `Sources/CharkleCore/Contracts/CoreModels.swift` 新增：

```swift
/// Structured outcome of a user-facing guarded permanent-delete operation.
public nonisolated struct PermanentDeleteResult: Equatable, Hashable, Codable, Sendable {
    public let deletedIDs: [UUID]
    public let skippedNonTrashedIDs: [UUID]
    public let missingIDs: [UUID]

    public init(
        deletedIDs: [UUID] = [],
        skippedNonTrashedIDs: [UUID] = [],
        missingIDs: [UUID] = []
    ) {
        self.deletedIDs = deletedIDs
        self.skippedNonTrashedIDs = skippedNonTrashedIDs
        self.missingIDs = missingIDs
    }

    public var deletedCount: Int { deletedIDs.count }
    public var skippedNonTrashedCount: Int { skippedNonTrashedIDs.count }
    public var missingCount: Int { missingIDs.count }
    public var skippedCount: Int { skippedNonTrashedIDs.count + missingIDs.count }
}
```

在 `Sources/CharkleCore/Contracts/CoreServiceProtocols.swift` 更新 `CharkleEngineProtocol`：

```swift
// 新增主守卫入口（供 macOS & iOS 面向用户的彻底删除/清空废纸篓调用）
func permanentlyDeleteTrashedAssets(ids: [UUID]) async throws -> PermanentDeleteResult

// 保留既有签名以维持 iOS 过渡期源码兼容，但在核心层与协议扩展中均委托至守卫实现
func permanentlyDeleteAssets(ids: [UUID]) async throws
```

默认扩展（`CoreServiceProtocols.swift`）：

```swift
public extension CharkleEngineProtocol {
    func permanentlyDeleteAssets(ids: [UUID]) async throws {
        _ = try await permanentlyDeleteTrashedAssets(ids: ids)
    }
}
```

> **为何不使用 `@available(*, deprecated)`**：项目启用 `-Xswiftc -warnings-as-errors`，在 `ios/` 子任务切换完 `MobileAppStore.swift:2586` 之前加弃用标记会导致 iOS 工程编译告警失败。

### 2.2 `LiveCharkleEngine` 与 `PlaceholderCharkleEngine` 实现细节

#### `LiveCharkleEngine`（`Sources/CharkleCore/LiveCharkleEngine.swift`）
将原 `permanentlyDeleteAssets(ids:)`（`:2798-2871`）抽为私有核心函数：

```swift
private func performPermanentDelete(
    ids: [UUID],
    requireTrashed: Bool
) async throws -> PermanentDeleteResult
```

执行流程：
1. **有序去重**：`var seen = Set<UUID>(); let uniqueIDs = ids.filter { seen.insert($0).inserted }`；空数组直接返回空 `PermanentDeleteResult()`。
2. **前置 MD5 计算过滤**：预读 `database.assets(ids: uniqueIDs)`，当 `requireTrashed == true` 时仅对 `asset.isTrashed == true` 的缓存原件调用 `computeMD5DigestsOffActor`，避免对即将跳过的活跃素材做无谓磁盘哈希。
3. **SQLite 写事务内权威校验**（`database.transaction { store in ... }`）：
   - 逐条读取 `store.asset(id: id)`：
     - `nil` → 追加至 `missingIDs`；
     - `requireTrashed && !asset.isTrashed` → 追加至 `skippedNonTrashedIDs`，**严禁**写入任何 `deleted.drive.*` / `deleted.content.*` / `deleted.md5.*` / `local.delete.asset.*` 抑制键或 `store.record(.deleteAsset(...))`；
     - 通过校验 → 记录删除墓碑指纹并 `try store.record(.deleteAsset(id, driveID: mounted ? nil : asset.driveFileID))`，追加至 `deletedIDs`。
4. **本地媒体文件与关联清理（C4）**：仅对事务内实际写入 `.deleteAsset` 的 `deletedIDs` 清理数据库记录/排序关联与本地文件——仅当 `!result.deletedIDs.isEmpty` 时调用 `try await database.removeDeletedMedia(using: media)`（且 `removeDeletedMedia` 在 `SyncOperations.swift:595-607` 本身只清理事务内登记了 `media.cleanup.<id>` 的素材，被跳过的活跃素材原件、缩略图、片段缩略图与连接描述符 100% 完好）。
5. **公开与内部路由**：
   - `public func permanentlyDeleteTrashedAssets(ids:)` → `try await performPermanentDelete(ids: ids, requireTrashed: true)`
   - `public func permanentlyDeleteAssets(ids:)` → `_ = try await permanentlyDeleteTrashedAssets(ids: ids)`
   - `resolveDuplicateGroups(..., disposal: .permanentlyDelete)`（`:3317-3318`）→ `_ = try await performPermanentDelete(ids: txOutcome.removedIDs, requireTrashed: false)`

#### `PlaceholderCharkleEngine`（`Sources/CharkleCore/Stubs/PlaceholderEngine.swift:255`）
同步实现 `permanentlyDeleteTrashedAssets(ids:)`，按同样语义区分 `deletedIDs`、`skippedNonTrashedIDs`、`missingIDs`，仅删除 `asset.isTrashed == true` 的内存条目；`permanentlyDeleteAssets(ids:)` 委托之。

### 2.3 macOS `LibraryStore` 与 5 处 UI Toast 接入

在 `Sources/CharkleApp/Stores/LibraryStore.swift:2834-2852`：

```swift
@discardableResult
public func permanentlyDeleteAssets(_ ids: [UUID]) async -> PermanentDeleteResult?
```

- 调用 `let result = try await engine.permanentlyDeleteTrashedAssets(ids: ids)`。
- 仅使用 `let deletedSet = Set(result.deletedIDs)` 驱逐 `allAssetsByID`、`thumbnailLoader`、`selectedAssetIDs`、`cutAssetIDs`、`copiedAssetIDs`（绝不错误驱逐被跳过的活跃素材）。
- 仅在 `!deletedSet.isEmpty` 或需要与数据库对齐时执行 `await refreshAll()`。
- 发生异常时记录 `lastError = error.localizedDescription` 并返回 `nil`。

提供统一 Toast 文案构造函数（`LibraryStore.permanentDeleteToast(for:fallbackError:)`），接入全部 5 处调用点（`MainWindowView.swift:608`、`InspectorView.swift:183`、`:1152`、`QuickLookOverlayView.swift:1650`、`NotchShelfView.swift:788`），严格遵循跨端契约 **C5**：

设 `N = result.deletedCount`，`M = result.skippedCount`（即 `result.skippedNonTrashedCount + result.missingCount`）：

| 结果 | Toast 文案（严格对齐 C5） | 图标 / Tone |
| :--- | :--- | :--- |
| 抛出异常（`result == nil`） | `彻底删除失败：\(error)` | `exclamationmark.triangle` / `.warning` |
| `N > 0 && M == 0`（全部成功） | `已彻底删除 \(N) 项素材` | `trash.slash` / `.neutral` |
| `N > 0 && M > 0`（部分跳过） | `已彻底删除 \(N) 项素材，\(M) 项已不在回收站，未删除` | `exclamationmark.triangle` / `.warning` |
| `N == 0 && M > 0`（全部跳过） | `所选素材已不在回收站，未删除` | `exclamationmark.triangle` / `.warning` |
| `N == 0 && M == 0`（空输入） | 不弹 Toast（返回 `nil`） | — |

> **为何将 `missingIDs` 计入 `M`**：在提交彻底删除的事务瞬间，无论是被移出回收站的活跃素材（`skippedNonTrashedIDs`）还是已被同步/并发操作移除的素材（`missingIDs`），二者均已不在回收站且未被本次操作删除。将 `missingIDs` 并入 `M`（`M = result.skippedCount`）与 C5 三态文案及 Rust 核心口径一致，避免暴露多余的内部状态文案；底层 `PermanentDeleteResult` 仍保留 `skippedNonTrashedIDs` 与 `missingIDs` 两个独立数组供测试、日志与调用方精确区分。

> **Quick Look / Inspector 关闭时机**：`QuickLookOverlayView.swift:1648` 与 `InspectorView.swift:178` / `:1147` 调整为在 `await library.permanentlyDeleteAssets(...)` 返回且 `result.deletedIDs.contains(qlID)` 时再关闭 Quick Look，避免删除失败或跳过时误关预览。

### 2.4 外部入口彻底删除审计结论

- **CLI / stdio MCP**（`Sources/CharkleCLI/CharkleCLI.swift:52-86`、`CharkleExternalAgentService.swift:458-478`、`:2350-2351`）：纯 MCP v2 仅暴露 10 个安全工具，无任何永久删除或删文件夹入口；`deduplicate_assets(action:"merge")` 硬编码 `.moveToTrash`（已有 `ExternalAgentMCPTests` 保障）。
- **浏览器扩展桥 / HTTP MCP**（`LocalExtensionBridgeServer.swift:262-383`）：仅提供健康探针、本地配对、鉴权状态、文件夹读取/创建、情绪板列表、已存来源查询、素材入库与 HTTP MCP 代理，无任何删除路由。

---

## 3. R2：素材库打不开 → 阻断式恢复页与零写入隔离

### 3.1 路径单一真源（`CharkleCore`）

在 `Sources/CharkleCore/Contracts/CoreServiceProtocols.swift`（`CharkleEngineFactory`）与 `LiveCharkleEngine.make`（`LiveCharkleEngine.swift:6599-6604`）收口路径定义：

```swift
public enum CharkleEngineFactory {
    public static func defaultLibraryDirectory() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appending(path: "Library/Application Support", directoryHint: .isDirectory)
        return support.appending(path: "Charkle", directoryHint: .isDirectory)
    }

    public static func databaseFileURL(in directory: URL = defaultLibraryDirectory()) -> URL {
        directory.appending(path: "Library.sqlite3")
    }

    public static func makeDefault(appSupportDirectory: URL? = nil) throws -> any CharkleEngineProtocol {
        try LiveCharkleEngine.make(appSupportDirectory: appSupportDirectory)
    }
}
```

### 3.2 `CharkleRuntime` 互斥状态机设计（`Sources/CharkleApp/CharkleAppEntry.swift`）

将原先 `init()` 中无条件创建全部 Store 并回退 `PlaceholderCharkleEngine()` 的结构重构为互斥会话模型：

```swift
@MainActor
public final class CharkleLiveSession: Identifiable {
    public let id = UUID()
    public let engine: any CharkleEngineProtocol
    public let library: LibraryStore
    public let moodboards: MoodboardStore
    public let syncAndAI: SyncAndAIStore
    public let extensionBridge: ExtensionBridgeController
}

public struct LibraryStartupFailure: Equatable, Sendable {
    public let libraryDirectory: URL
    public let databaseFileURL: URL
    public let rawErrorMessage: String
    public let summary: String        // 面向用户的清晰中文归因
    public let failedAt: Date

    public static func from(error: any Error, libraryDirectory: URL) -> LibraryStartupFailure
}

public enum CharkleRuntimeState {
    case ready(CharkleLiveSession)
    case recovery(LibraryStartupFailure)
}
```

`CharkleRuntime` 核心契约：

```swift
@Observable
public final class CharkleRuntime {
    public static let shared = CharkleRuntime()

    public private(set) var state: CharkleRuntimeState
    public private(set) var isRetryingLibraryOpen: Bool = false
    public let coordinator: AppCoordinatorStore
    public let appUpdater: AppUpdateStore

    public var activeSession: CharkleLiveSession? { ... }
    public var recoveryFailure: LibraryStartupFailure? { ... }
    public var isReady: Bool { activeSession != nil }

    // 支持单测注入工厂闭包与自定义目录
    public init(
        libraryDirectory: URL = CharkleEngineFactory.defaultLibraryDirectory(),
        engineFactory: (@Sendable () throws -> any CharkleEngineProtocol)? = nil
    )

    @discardableResult
    public func retryOpenLibrary() async -> Bool
}
```

### 3.3 结构性零写入保障矩阵

在 `.recovery(failure)` 状态下：

| 后台服务 / 入口 | 阻断机制 |
| :--- | :--- |
| **`PlaceholderCharkleEngine`** | 从 `CharkleAppEntry.swift` 生产路径彻底移除，不再实例化 |
| **四大业务 Store** | `CharkleLiveSession` 为 `nil`；`LibraryStore` / `MoodboardStore` / `SyncAndAIStore` 不存在 |
| **`LocalExtensionBridgeServer` & HTTP MCP** | `ExtensionBridgeController` 不构造、不监听 `41937` 端口（扩展端收到连接拒绝，不会误报入库成功） |
| **`NotchShelfController`** | `startAppKitServicesIfNeeded()` 守卫 `guard let session = activeSession else { return }`，不创建刘海面板与屏幕传感器窗口 |
| **`GlobalHotkeyManager`** | 不注册任何全局快捷键（`⌥⇧A` / `⌥⇧V` / `⌥⇧S`） |
| **`OriginalsEditWatcher` & 云同步 / 外部刷新监听** | 不注册 `CharkleSyncNotifications`、`ExternalAgentNotifier`、`NSApplication.didBecomeActiveNotification` 同步回调，不启动 2.5s 启动扫描任务 |
| **启动极简模式 (`launchInMinimalCaptureMode`)** | `CharkleAppDelegate.applicationWillFinishLaunching` 仅在 `CharkleRuntime.shared.isReady` 时应用 `.accessory`；恢复态强制保持 `.regular` 以立刻弹出主窗口展示恢复页 |
| **`MenuBarExtra` & 菜单栏 `.commands`** | `CharkleMenuBarContentView` 在恢复态仅展示只读状态文案「素材库无法打开」、按钮「显示恢复窗口」与「退出 Charkle」；`.commands` 禁用所有采集/建板/导入/去重/设置/导航快捷键 |
| **独立 `charkle mcp`（stdio）** | `CharkleCLI.swift:58-81` 已自带失败即 `exit(1)` 保护，无需额外改动 |

### 3.4 原地重试（`retryOpenLibrary()`）数据流

```mermaid
flowchart LR
    A["启动 CharkleRuntime.init"] -->|"engineFactory() 成功"| B["state = .ready(session)"]
    A -->|"engineFactory() 抛错"| C["state = .recovery(failure)"]
    C -->|"渲染 LibraryRecoveryView"| D["用户排查后点击「重试」"]
    D --> E["isRetryingLibraryOpen = true\n后台线程调用 engineFactory()"]
    E -->|"仍失败"| F["刷新 state = .recovery(newFailure)\nisRetryingLibraryOpen = false"]
    E -->|"成功"| G["构建全新 CharkleLiveSession\nstate = .ready(session)\nstartAppKitServicesIfNeeded()"]
    G --> H["MainWindowSceneHost 挂载\nMainWindowView.id(session.id)\n执行 bootstrap / refreshBoards / loadAll"]
```

- `ExtensionsSettingsPane.swift:22` 与 `ExternalAgentsSettingsPane.swift:28` 改为通过环境或显式 `extensionBridge` 参数读取（不再隐式假设 `CharkleRuntime.shared` 必有非空 `extensionBridge`）。
- 删除 `MainWindowView.swift:615-632` 的旧一次性弹窗及 `AppCoordinatorStore.engineStartupError`（`:141`）。

### 3.5 阻断式恢复页 UI 与文案（`Sources/CharkleApp/Views/LibraryRecoveryView.swift`）

严格遵循 `.trellis/spec/macos/native-design-system.md` 与 `AGENTS.md` 全出血规则：
- **布局与材质**：
  - 最外层容器使用 `CharkleTheme.galleryGround(for: colorScheme)` + `.ignoresSafeArea(.all)`；顶部放置 `CharkleWindowDragArea()`（高 `36pt`，左侧预留 `88pt` 避让 macOS 交通灯），并保留 `CharkleWindowChromeBridge()`。
  - 中央单层沉静卡片（`maxWidth: 480pt`，`CharkleTheme.surfaceElevated`，连续圆角 `Radius.settingsOuter` `14pt`，单一 `0.5pt` `CharkleTheme.hairline` 描边，无卡片套卡片、无玻璃叠实色、无紫罗兰/霓虹）。
- **信息与文案（严格遵循 C6 与 D5，平实克制中文）**：
  - 图标：`exclamationmark.triangle.fill`（`CharkleTheme.warning(for: colorScheme)`）
  - 标题（`22pt / .semibold`）：`无法打开素材库`
  - 正文说明（`13pt`，次要墨色）：`Charkle 未能读取或写入素材库文件。为避免新增内容丢失，已暂停进入主界面。`
  - 失败原因块（`CharkleTheme.surfaceSubtle`，`Radius.chip` `8pt`）：
    - 平实中文归因（如检测到只读/权限拒绝 → `素材库目录或数据库文件没有写入权限，请检查文件权限或磁盘是否只读。`；损坏/非数据库 → `素材库数据库文件可能已损坏或正在被其他进程占用。`；schema 版本更高 → `此素材库由更新版本的 Charkle 创建，请升级应用后再打开。`；默认兜底 → `素材库初始化失败，请检查文件状态后重试。`）
    - 可展开「技术详情」（默认折叠，遵循 `AGENTS.md` 使用 `CharkleDisclosureGroup` 或全行可点击自定义折叠头，禁用裸 SwiftUI `DisclosureGroup`）：展开后以 `11.5pt .monospaced` 只读可选中文本展示 `failure.rawErrorMessage`（附轻量复制按钮，确保不含敏感凭据）。
  - 素材库位置行：标签 `素材库位置`，路径以等宽字体（`.monospaced`）只读展示（可选中，右侧附轻量「复制路径」图标按钮）。
  - 底部操作行（严格对应 D1 / D5 桌面端三按钮，不提供导出数据库备份，统一 `CharkleButtonStyle`）：
    1. `重试`（`.accent`，`.keyboardShortcut(.defaultAction)`；重试中显示 `ProgressView().controlSize(.small)` 并禁用重复点击）
    2. `打开所在位置`（`.standard`；优先 `NSWorkspace.shared.activateFileViewerSelecting([failure.databaseFileURL])`，若数据库文件不存在则打开 `failure.libraryDirectory`，若目录也不存在则回退打开其已存在的父目录）
    3. `退出`（`.subtle`；调用 `NSApplication.shared.terminate(nil)`）
- **无障碍与性能**：Light/Dark 对比度 `>= 4.5:1`，支持 Reduce Transparency 与 Reduce Motion，静息态 `0Hz` 零轮询定时器。

---

## 4. R1：情绪板保存保稿、自动重试与全路径离开拦截

### 4.1 `MoodboardStore` 修订号保稿状态机

在 `Sources/CharkleApp/Stores/MoodboardStore.swift` 新增状态枚举与核心字段：

```swift
public enum MoodboardSaveState: Equatable, Sendable {
    case saved
    case pendingDebounce
    case saving
    case failed(message: String, retryAttempt: Int, nextRetryAt: Date?)
}
```

内部追踪字段：
- `public private(set) var saveState: MoodboardSaveState = .saved`
- `@ObservationIgnored private var documentEditRevision: UInt64 = 0`
- `@ObservationIgnored private var lastPersistedRevision: UInt64 = 0`
- `@ObservationIgnored private var inFlightSaveTask: Task<Bool, Never>?`
- `@ObservationIgnored private var autoRetryTask: Task<Void, Never>?`
- `@ObservationIgnored private var retryAttemptCount: Int = 0`
- `@ObservationIgnored private var retryBackoffSchedule: [Duration]`（严格遵循 **C1**：默认 `[.seconds(3), .seconds(6), .seconds(12), .seconds(30)]`，以 `30s` 封顶持续重试：`delay = retryBackoffSchedule[min(retryAttemptCount - 1, retryBackoffSchedule.count - 1)]`；可在 `init` 中注入更短时长以便快速单测）
- `@ObservationIgnored private var isAppActiveForAutoRetry: () -> Bool`（默认 `{ NSApp == nil ? true : (NSApp.isActive && !NSApp.isHidden) }`，支持单测注入模拟隐藏/失活与激活）
- `@ObservationIgnored private var appLifecycleObservers: [NSObjectProtocol] = []`（监听 `NSApplication.didResignActiveNotification` / `didHideNotification` 暂停自动重试，监听 `NSApplication.didBecomeActiveNotification` / `didUnhideNotification` 回到前台时立即重试一次）

对外只读属性与核心方法：

```swift
public var hasUnsavedChanges: Bool {
    activeBoard != nil && documentEditRevision > lastPersistedRevision
}

public var unsavedBoardID: UUID? {
    hasUnsavedChanges ? activeBoard?.id : nil
}

public var saveFailureMessage: String? {
    if case .failed(let message, _, _) = saveState { return message }
    return nil
}

/// 立即尝试落盘最新 `activeBoard`（串行化防乱序并发；若当前已有写盘任务在途，等待其结束后若修订号仍有增量则再写一轮）。
/// 仅当 `engine.saveBoard` 成功且落盘版本追上最新 `documentEditRevision` 时返回 `true`。
@discardableResult
@MainActor
public func flushPendingSave() async -> Bool

/// 用户点击画布常驻条「重试」或弹窗「重试保存」时调用（等同重置退避并立即 `flushPendingSave()`）。
@discardableResult
@MainActor
public func retrySaveNow() async -> Bool

/// 用户在离开确认中显式选择「放弃修改」时调用：取消防抖与重试任务，清除脏标记（不写盘）。
@MainActor
public func discardUnsavedChanges()
```

#### 状态转换不变量（消灭丢稿与旧版覆盖）
1. **编辑提交（`commitMutation` / `undo` / `redo` / 活跃板 `updateBoardHeader`）**：
   - `documentEditRevision &+= 1`，`activeBoard = stamped`；
   - 取消已有 `autoRetryTask`，重置 `retryAttemptCount = 0`；
   - 若不在保存中则置 `saveState = .pendingDebounce`，调度 `220ms` 防抖调用 `performSerializedSave()`。
2. **串行落盘（`performSerializedSave()`）**：
   - 若 `inFlightSaveTask != nil`，直接等待当前任务完成；醒来后再检查 `documentEditRevision > lastPersistedRevision`，有新编辑则继续下一轮循环，保证并发编辑既不乱序也不丢最新修订。
   - **绝不在调用 `engine.saveBoard(snapshot)` 前清除脏标记！** 仅记录快照版本号 `let snapshotRevision = documentEditRevision` 并把 `latestViewportOverride` 合并进 `snapshot`。
   - 调用 `let saved = try await engine.saveBoard(snapshot)`：
     - **成功**：校验 `activeBoard?.id == snapshot.id` 后推进 `lastPersistedRevision = max(lastPersistedRevision, snapshotRevision)`；调用 `syncSavedBoardSummaryIfNeeded(for: saved)`；若 `documentEditRevision == lastPersistedRevision`，将 `saveState = .saved`、`lastError = nil`、`retryAttemptCount = 0`；若保存期间又有新编辑，立即进入下一轮保存。
     - **失败**：**保留 `activeBoard` 为最新内存内容，`lastPersistedRevision` 保持不变**（`hasUnsavedChanges` 维持 `true`），设置 `lastError = error.localizedDescription`，递增 `retryAttemptCount`，更新 `saveState = .failed(message: error.localizedDescription, retryAttempt: retryAttemptCount, nextRetryAt: nextDate)`：
       - **C1 退避与前后台暂停/恢复**：按 `3s → 6s → 12s → 30s` 退避，**30s 封顶持续重试**（不设最大次数上限）；当应用处于隐藏或非活跃状态（`!isAppActiveForAutoRetry()`，以及收到 `didResignActive` / `didHide` 通知）时立即取消 `autoRetryTask`、置 `nextRetryAt = nil` 暂停自动重试（保留 `.failed` 与未保存数据）；当应用回到前台（`didBecomeActive`）且 `hasUnsavedChanges && inFlightSaveTask == nil` 时**立即重试一次**，若仍失败再按当前退避间隔继续调度。
       - **不重弹 Toast**：自动重试失败绝不弹出或重复弹出瞬时 Toast，仅更新 `saveState` 刷新常驻「未保存」标记；用户点击「重试」时取消 `autoRetryTask`、重置退避并立即执行 `flushPendingSave()`。
3. **防止外部刷新覆盖内存草稿**：
   - `reloadActiveBoardIfNeeded(id:)`（`MoodboardStore.swift:194-210`）入口检查 `guard activeBoard?.id == id, !hasUnsavedChanges else { return }`，且在 `await engine.fetchBoard(id: id)` 返回后再次检查 `guard activeBoard?.id == id, !hasUnsavedChanges else { return }`，彻底杜绝同步或外部 MCP 通知用旧数据库内容覆盖未保存编辑。
4. **纯镜头平移/缩放边界（C2：`persistViewportQuietly`，`MoodboardStore.swift:391-410`）**：
   - 仅更新 `latestViewportOverride` 并静默尝试写盘；将 `:401` 守卫改为 `guard !self.hasUnsavedChanges else { return }`（当存在未保存内容编辑时跳过独立镜头写盘，由主保存顺带合并最新视口）。
   - **绝不**递增 `documentEditRevision`，**绝不**将 `saveState` 置为 `.failed` 或显示「未保存」标记，也**绝不**阻断任何离开路径；纯视口保存失败保持静默（仅写日志）。
5. **换板方法防御性守卫**：
   - `openBoard(id:)` 返回 `@discardableResult public func openBoard(id: UUID) async -> Bool`；若当前存在不同板或同板的 `hasUnsavedChanges`，先 `guard await flushPendingSave() else { return false }`，失败时**绝不**替换 `activeBoard`。
   - `createBlankBoard`、`createBoardFromSelection`、`confirmProposal` 同理，若 `hasUnsavedChanges` 且 `await flushPendingSave()` 失败则直接返回 `nil`，保留当前未保存画布。
   - `deleteBoard(id:)` 若删除的正是 `activeBoard?.id`，先 `discardUnsavedChanges()` 再删除，避免误拦。
   - `triggerImmediateSaveFlush(waitForCompletion:)` 保留签名供 `markTerminating()` 作为兜底与 `AuditFixShellTests:90` 兼容，仅在 `hasUnsavedChanges || hasDirtyViewport` 时执行写盘。

### 4.2 统一离开拦截器（覆盖全部 5 类离开路径）

在 `AppCoordinatorStore` 中新增待确认状态，并由 `CharkleRuntime`（或协调器钩子）统一执行离开门控：

```swift
public struct PendingMoodboardLeavePrompt: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let boardTitle: String
    public let errorMessage: String
    public var isRetrying: Bool
}
```

在 `AppCoordinatorStore` 新增通知与统一入口：
- `public static let willCheckMoodboardUnsavedChangesNotification = Notification.Name("com.charkle.willCheckMoodboardUnsavedChanges")`
  - `BoardNoteNodeView`、`BoardGroupFrameView`、`InspectorView`（`moodboardRightRail`）订阅此通知，在检查脏状态前同步调用各自的 `flushDraftIfDirty()` / `flushTitleIfDirty()` / `commitBoardHeader(_:)`，并同步执行 `NSApp?.keyWindow?.makeFirstResponder(nil)`，保证正在键入但尚未失焦的字符全部进入 `MoodboardStore`。
- 统一守卫方法（挂在 `CharkleRuntime` 并注入给 `MainWindowView` / `InspectorView` / `MoodboardGeneratorSheet`）：

```swift
@MainActor
public func guardLeavingActiveMoodboardIfNeeded(
    onProceed: @escaping @MainActor () -> Void,
    onStay: (@MainActor () -> Void)? = nil
)
```

执行流程：
1. 同步广播 `willCheckMoodboardUnsavedChangesNotification` 并提交当前文本编辑器草稿。
2. 若 `!moodboards.hasUnsavedChanges` → 同步直接执行 `onProceed()`（`0ms` 零开销、无闪烁）。
3. 若 `moodboards.hasUnsavedChanges` → 进入异步门控（加 `isCheckingMoodboardLeave` 防重入）：
   - 先执行 `let saved = await moodboards.flushPendingSave()`；
   - 若 `saved == true` → 直接执行 `onProceed()`；
   - 若 `saved == false` → 保持原目的地/原窗口不变，写入 `coordinator.pendingMoodboardLeavePrompt` 并持有 `(onProceed, onStay)` 续体，弹出阻断确认：
     - **「重试保存」**：`isRetrying = true` → 调用 `await moodboards.retrySaveNow()`；若成功则清空弹窗并调用 `onProceed()`；若仍失败则更新 `errorMessage` 并重新保持弹窗呈现。
     - **「放弃修改」**：调用 `moodboards.discardUnsavedChanges()`，清空弹窗并调用 `onProceed()`。
     - **「留在此处」**：清空弹窗并调用 `onStay?()`，画布内容与常驻「未保存」提示完全保留。

#### 5 类离开路径全量接线清单

| 离开路径 | 拦截位置 | `onProceed` 行为 | `onStay` 行为 |
| :--- | :--- | :--- | :--- |
| **1. 切板 / 建新板** | `MainWindowView.navigate(to:)`、`openMoodboard`、总览建板、`MoodboardGeneratorSheet` 确认建板、`⇧⌘N`、PureRef Toast「打开情绪板」 | 切换 `selectedDestination` / 执行 `createBlankBoard` / `confirmProposal` | 留在原情绪板 |
| **2. 离开情绪板目的地** | `SidebarView`、`revealAssetInLibrary`、`onSearchByColorHex`、`InspectorView` / `QuickLook` 搜色与点标签、`JumpAnywhere`、`⌃Tab`、下载活动跳转、导入包自动跳目录 | 执行目标目的地切换与 `library.applyDestination` | 留在原情绪板 |
| **3. 进入极简刘海模式** | `CharkleRuntime.enterMinimalCaptureMode()`（菜单栏、`⌥⇧M`、工具栏按钮） | 执行 `applyMinimalCaptureMode` | 取消切换，保持主窗口 |
| **4. 关闭主窗口（红灯 / `⌘W`）** | `CharkleWindowChromeBridge` 挂载 `MainWindowCloseGuardDelegate`（`NSWindowDelegate.windowShouldClose(_:)`；保留原 delegate 转发） | 置 `allowNextCloseWithoutPrompt = true` 后调用 `window.close()`（随后可正常触发 `enterMinimalModeOnWindowClose`） | 窗口保持打开 |
| **5. 退出应用 / 更新重启** | 1) `CharkleAppDelegate.applicationShouldTerminate(_:)`：有未保存修改时唤起主窗并返回 `.terminateLater`；2) 菜单栏「退出 Charkle」移除前置 `markTerminating()` 改为直接 `NSApp.terminate(nil)`；3) `AppUpdateStore` 安装重启按钮先过 `guardLeavingActiveMoodboardIfNeeded` 再启动更新脚本 | 退出：`sender.reply(toApplicationShouldTerminate: true)`；更新重启：继续 `installAndRelaunch` | 退出：`sender.reply(toApplicationShouldTerminate: false)`；更新重启：中止安装保持运行 |

> **窗口关闭与多场景边界**：若 `applicationShouldTerminate` 返回 `.terminateLater` 时主窗被最小化或隐藏，先调用 `activateMainWindow()` 展示主窗与弹窗；若极端情况下无可见主窗（理论上不应发生，因为 `hasUnsavedChanges` 仅在主窗持有 `activeBoard` 时为真），使用原生 `NSAlert` 兜底三按钮确认，绝不让 `.terminateLater` 死锁挂起。

### 4.3 画布常驻「未保存」UI 与阻断确认弹窗规格

1. **画布常驻状态胶囊（`MainWindowView.swift:3728-3756` `moodboardStudioStage` 顶部右侧）**：
   - 与现有 `画板面板 / 收起面板` 胶囊并排置于同一 `HStack(spacing: 8)`（同享 `CharkleGlassContainer`）：
     - `saveState == .saved` 或普通 220ms `.pendingDebounce`：不显示，保持画布纯粹中性。
     - `saveState == .failed(message, _, _)`：常驻显示紧凑玻璃胶囊（`height: 34`，连续胶囊形），**自动重试失败不弹也不重弹瞬时 Toast，只原地刷新该胶囊**：
       - 左侧警告图标 `exclamationmark.triangle.fill`（`CharkleTheme.warning`）+ 文案 `未保存`（`12pt / .semibold`）；
       - 中间 `0.5pt` 竖向 hairline 分隔；
       - 右侧可点击按钮 `重试`（`12pt / .medium`，点击立即调用 `moodboards.retrySaveNow()`）；
       - 悬停 Tooltip 显示具体失败原因（`保存失败：\(message)`）。
     - 失败后正在自动/手动重试（`saveState == .saving` 且之前曾失败）：胶囊原地切换为 `ProgressView().controlSize(.mini)` + `正在保存…`，防止反复闪现/消失。
   - 同步向 `MoodboardCanvasView` 传入 `showsSaveStatusBanner: Bool`，使其 `BoardPaletteHeaderStrip`（`MoodboardCanvasView.swift:266`）在窄屏下自动增加右侧避让，避免重叠。
   - `InspectorView.swift:2715`（`moodboardRightRail` 标题/备注下方）：若 `moodboards.saveFailureMessage != nil`，补充一行轻量无套壳 Hairline 提示（警告图标 + 失败原因 + `重试保存` 文本按钮）。
2. **离开阻断确认弹窗（严格遵循 D2 文案）**：
   - 标题：`当前情绪板有未保存的修改`
   - 正文：`「\(boardTitle)」尚未保存到素材库（\(errorMessage)）。现在离开可能会丢失未保存的修改。`
   - 三个操作按钮（原生 macOS 对话框/模态弹窗，支持键盘操作）：
     1. `重试保存`（主操作 `.accent` / `.defaultAction`）
     2. `放弃修改`（危险操作 `.destructive`）
     3. `留在此处`（取消操作 `.cancel`，`Esc` 触发）

---

## 5. 兼容性与回归风险清单

1. **iOS 共享核心兼容**：`Sources/CharkleCore` 新增 `PermanentDeleteResult`、`permanentlyDeleteTrashedAssets(ids:)` 与 `CharkleEngineFactory.defaultLibraryDirectory()` 均为跨平台纯 Foundation / Swift 6 `Sendable` API，零 AppKit 依赖；`ios/` 无需任何修改即可编译，且原有 `MobileAppStore.permanentlyDelete` 立刻获得核心回收站守卫。
2. **既有 9 处核心测试适配**：因 `permanentlyDeleteAssets(ids:)` 收口委托至 `permanentlyDeleteTrashedAssets(ids:)`，既有 9 处直接对活跃素材调用 `permanentlyDeleteAssets` 的同步/连接原件测试需补一行软删前置（`updateAssets(AssetBatchPatch(assetIDs: [...], isTrashed: true))` 或在 `db.upsertAssets` 前置 `isTrashed = true`），详见 `implement.md`。
3. **既有源码契约测试**：
   - `Tests/CharkleTests/AuditFixShellTests.swift:90` 断言 `CharkleAppEntry.swift` 包含 `moodboards.triggerImmediateSaveFlush()` → 在 `markTerminating()` 中保留该兜底调用。
   - `Tests/CharkleTests/AuditFixShellTests.swift:55` 断言 `MainWindowView` 胶片删除走确认态 → 继续走 `pendingPermanentDeleteIDs` 弹窗。
   - `Tests/CharkleTests/PerformanceUIStoresTests.swift:104-105` 断言 `MoodboardStore` 保留 `if fetched != boards` 与 `candidateRefreshTask?.cancel()` → 保持不变。
4. **`NSWindowDelegate` 链式转发**：SwiftUI `WindowGroup` 内部可能已为 `NSWindow` 挂接系统 delegate，关闭拦截器必须保存弱引用原 `delegate` 并转发除 `windowShouldClose(_:)` 外的全部代理方法（或使用组合代理），严禁直接覆盖丢弃 SwiftUI 原生窗口生命周期回调。

---

## 6. 测试策略（Swift Testing，`Tests/CharkleTests/`）

`Package.swift:81-89` 中 `CharkleTests` 已直接依赖 `CharkleCore`、`CharkleCanvas`、`CharkleApp`，可编写真实运行时单元测试（非纯源码 grep）：

新增测试文件建议：`Tests/CharkleTests/MacOSDataSafetyTests.swift`（`@Suite("macOS Data Safety (R1 / R2 / R4)")`）

1. **R4 Swift 核心守卫测试（`LiveCharkleEngine` + `PlaceholderCharkleEngine`）**：
   - 对未进废纸篓的活跃素材调用 `permanentlyDeleteTrashedAssets(ids:)`：验证 `deletedIDs == []`、`skippedNonTrashedIDs == [active.id]`、`missingIDs == []`，数据库记录、本地缩略图与原件文件均完好，未写入 `deleted.content.*` 抑制指纹。
   - 混合批次（1 项已入废纸篓 + 1 项活跃 + 1 项不存在 UUID）：验证仅删除已入废纸篓项，结果三组 ID 精确匹配，活跃项磁盘文件未受 `removeDeletedMedia` 影响。
   - `permanentlyDeleteAssets(ids:)` 遗留签名同样拦截未入废纸篓素材。
   - 去重 `.permanentlyDelete` 回归：构造重复图片组，调用 `resolveDuplicateGroups([plan], disposal: .permanentlyDelete, mergeMetadata: true)`，验证**未进废纸篓的重复副本被正常永久删除**且主版本保留合并后的标签/情绪板引用。
   - `PlaceholderCharkleEngine.permanentlyDeleteTrashedAssets(ids:)` 行为一致。
   - `LibraryStore.permanentlyDeleteAssets(_:)`：验证仅从 `allAssetsByID` / `selectedAssetIDs` 驱逐实际删除项，返回真实 `PermanentDeleteResult`，且 Toast 格式化函数严格匹配 C5 全部文案（含 `missingIDs` 并入 `M` 的部分跳过与全部跳过分支）。
2. **R1 `MoodboardStore` 保存失败保稿与重试测试（可控失败 Fake Engine）**：
   - 构造包装 `PlaceholderCharkleEngine` 的 `FailingMoodboardTestEngine`（可切换 `saveBoard` 失败/成功与记录调用次数）：
   - **保稿与常驻失败态**：编辑画布触发防抖保存失败 → 验证 `activeBoard` 保持最新节点、`hasUnsavedChanges == true`、`saveState` 为 `.failed`。
   - **防旧版覆盖**：保存失败后调用 `reloadActiveBoardIfNeeded(id:)` → 验证数据库旧版本**不覆盖**内存中的最新 `activeBoard`。
   - **并发编辑不丢稿**：在保存挂起期间继续提交第二次编辑 → 首次保存成功后 `hasUnsavedChanges` 仍为 `true` 并触发第二次落盘，最终落盘内容为最新版本。
   - **C1 退避、持续重试、前后台暂停/恢复与手动重试**：验证默认退避序列为 `[.seconds(3), .seconds(6), .seconds(12), .seconds(30)]` 且超过 4 次后保持 30s 封顶持续重试；注入短测试退避验证自动重试成功后 `saveState == .saved`、`hasUnsavedChanges == false`；模拟应用隐藏/失活后自动重试暂停、回到前台立即触发一次重试；验证 `retrySaveNow()` 立即执行并恢复。
   - **C2 纯视口变更静默**：`saveBoard` 失败时调用 `persistViewportQuietly(center:zoom:)` → 验证 `hasUnsavedChanges == false`、`saveState == .saved`，且不阻断 `openBoard` / 离开检查。
   - **C3 切板先试存再阻断与放弃修改**：持续失败时调用 `openBoard(id: otherID)` / `createBlankBoard()` → 验证先尝试保存一次，失败后返回 `false`/`nil` 且 `activeBoard` 仍为原板未丢稿；调用 `discardUnsavedChanges()` 后再 `openBoard(id: otherID)` 成功切板。
3. **R2 `CharkleRuntime` 恢复态零写入与重试重建测试**：
   - 使用注入抛错的 `engineFactory` 构造 `CharkleRuntime`：验证 `state` 为 `.recovery`、`activeSession == nil`、`isReady == false`；调用 `startAppKitServicesIfNeeded()` 保持无副作用、不创建任何 Store 或桥接服务。
   - 切换 `engineFactory` 返回真实临时目录 `LiveCharkleEngine` 并调用 `await runtime.retryOpenLibrary()`：验证返回 `true`、`state` 变为 `.ready(session)`、可正常读取与写入新素材库。
   - 使用真实只读/损坏 `Library.sqlite3` 临时目录验证 `CharkleEngineFactory.makeDefault(appSupportDirectory:)` 抛错并被 `LibraryStartupFailure.from(error:libraryDirectory:)` 准确归类。

---

## 7. 回滚策略

- **数据层零破坏**：R4 仅在删除前增加校验、不改 SQLite schema 与同步 wire 格式；R1/R2 均为纯客户端运行态与 UI 改动，不产生不可逆磁盘迁移。
- **按段回滚**：实施按「R4 Core → R2 Recovery → R1 Moodboard → Tests」分段落地；任意阶段均可独立回退对应文件，不影响用户现有 `Library.sqlite3` 与 `/.charkle/` 云同步数据。

---

## 8. 实施记录与细微偏差（`feat/macos-data-safety`）

代码与测试已按阶段落地并提交（`b7759df` R4、`9ef82d4` R2+R1、`83a8f97` Tests；`swift build --build-tests -Xswiftc -warnings-as-errors` 0 警告，`swift test --skip-build --no-parallel` 535/535 通过）。实际实现相对本设计稿存在以下 3 处低风险工程微调（产品行为零变更）：

1. **恢复页字号对齐设计系统 4 级阶梯**：`LibraryRecoveryView.swift` 标题与等宽技术详情使用 `CharkleTheme.text(.title, weight: .semibold)`（`20pt`）与 `CharkleTheme.text(.caption, design: .monospaced)`（`12pt`），替代初稿中的原始 `22pt / 11.5pt`，以满足 `SwarmMacOSAuditTests` 的最小 `12pt` 与禁止裸 `.font(.system(size:))` 门禁。
2. **文件模块化拆分与独立关窗桥接**：为最小化与并发任务 `12-03-macos-first-run-quickstart` 在共享文件上的合并冲突，运行时会话（`Runtime/CharkleRuntimeSession.swift`）、离开拦截与链式关窗代理（`Runtime/MoodboardLeaveGuard.swift`，通过独立 `MainWindowCloseGuardBridge` 挂接而非修改 `CharkleTheme.swift` 内的 `CharkleWindowChromeBridge`）、C5 Toast 格式化（`Stores/LibraryStore+PermanentDeleteToast.swift`）、画布通知（`CharkleCanvas/MoodboardCanvasNotifications.swift`）及未保存 UI 组件（`Views/MoodboardUnsavedGuardViews.swift`）均独立成文件。
3. **测试隔离与既有源码断言适配**：为避免未签名 `swift test` 进程触发 macOS Keychain ACL 弹窗挂起，`ExtensionBridgeController.init` 新增带默认值的 `keychain` / `defaults` / `initialToken` 参数，`CharkleLiveSession` 与 `CharkleRuntime` 新增默认 `false` 的 `useIsolatedTestServices` 参数；因 `CharkleAppEntry.swift` 重构移除了 `self.syncAndAI` 直接持有，同步更新 `SyncFastPathAndCooldownTests.swift:387` 的字面量断言。
