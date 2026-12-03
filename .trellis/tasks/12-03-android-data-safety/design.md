# Technical Design: Android 数据安全与失败状态打磨（R1 / R2 / R4 接入）

> **基线规范**：`.trellis/spec/android/index.md` / `.trellis/spec/android/m3-expressive-design-system.md` / `.trellis/spec/cross-platform/index.md`
> **父级决策与跨端契约**：[`../12-03-cross-platform-data-safety-failure-states/prd.md`](../12-03-cross-platform-data-safety-failure-states/prd.md)（D1 / D2 / D3 / D5；C1–C6）
> **R4 上游核心设计**：[`../12-03-windows-data-safety/design.md`](../12-03-windows-data-safety/design.md)（§3）
> **范围**：仅修改 `android/app/` 与 `android/rust/charkle-android-ffi/`（消费 `windows/crates/charkle-core` 提供的 R4 守卫 API，严禁修改 `windows/Cargo.toml` 成员列表）。

---

## 1. 总体分层与设计原则

将三项需求下沉为可脱离 Android Framework 进行纯 JVM 单元测试的状态机与协调器，再由 Compose M3 Expressive UI 与系统入口薄壳消费：

```text
┌───────────────────────────────────────────────────────────────────────────┐
│ UI / Android System Entry Layer                                           │
│  - AdaptiveRootShell: 顶层拦截 LibraryOpenState (Opening/Failed/Ready)     │
│  - LibraryRecoveryScreen (M3): 阻断式恢复页（原因 / 路径 / 重试 / 退出）     │
│  - MoodboardStudioScreen (M3): 常驻未保存胶囊 + 离开阻断确认 Dialog         │
│  - ShareReceiveActivity / QuickCaptureTile / GlanceWidget / SyncWorker    │
├───────────────────────────────────────────────────────────────────────────┤
│ Pure Kotlin State & Coordination Layer (100% JVM Unit Testable)           │
│  - MoodboardSaveCoordinator: 版本号追踪、失败保留草稿、退避自动重试、离开门禁 │
│  - LibraryEngineSession: 可重试打开引擎、事件流重绑、统一读写门禁状态机       │
│  - PermanentDeleteOutcome: 真实 deletedCount / skippedCount 格式化与校验    │
├───────────────────────────────────────────────────────────────────────────┤
│ FFI & Shared Core Layer                                                   │
│  - android/rust/charkle-android-ffi/src/lib.rs (UniFFI Record + Export)   │
│  - windows/crates/charkle-core (R4 回收站守卫，由 Windows 子任务落地)        │
└───────────────────────────────────────────────────────────────────────────┘
```

---

## 2. R1 设计：情绪板保存状态机与全离开路径守卫

### 2.1 接口改造：`CharkleAppStore.saveMoodboard`

当前 `CharkleAppStore.kt:1091-1095` 返回 `MoodboardDocumentDto?` 并吞掉异常。改为：

```kotlin
suspend fun saveMoodboard(document: MoodboardDocumentDto): Result<MoodboardDocumentDto> {
    if (!isLibraryReady()) {
        return Result.failure(IllegalStateException("本地素材库尚未打开，无法保存情绪板"))
    }
    return runCatching { repository.saveBoard(document) }
        .onSuccess { reloadLibrary(quiet = true) }
}
```

- 保持单一事实来源：所有调用方（防抖保存、自动重试、手动重试、导出前保存、离开前 flush）均通过 `Result` 精确区分成功与失败原因。
- 错误文案格式化工具 `formatMoodboardSaveError(throwable: Throwable): String` 将底层 `CharkleFfiError` / SQLite IO 错误整理为简洁中文摘要（如磁盘空间不足、只读/权限受限、数据库忙等），并保留可查看的技术细节。

### 2.2 纯 Kotlin 保存状态机：`MoodboardSaveCoordinator`

为避免 `MoodboardStudioScreen.kt` 内散落多个 `mutableStateOf` 与竞态（如防抖任务、`closeWithFlush`、`saveLatestForExport` 互相踩踏），抽离纯 Kotlin 可测试状态机（置于 `android/app/src/main/java/com/charkle/android/ui/moodboard/MoodboardSaveCoordinator.kt`）：

```kotlin
enum class MoodboardSaveStatus {
    Saved,
    DirtyPending,     // 已编辑，等待 280ms 防抖落盘
    Saving,           // 正在落盘
    SaveFailed        // 最近一次保存失败，内存草稿仍未落盘
}

data class MoodboardSaveUiState(
    val status: MoodboardSaveStatus = MoodboardSaveStatus.Saved,
    val lastErrorMessage: String? = null,
    val retryAttempt: Int = 0,
    val nextAutoRetryAtMs: Long? = null,
    val isFlushingForLeave: Boolean = false
) {
    val hasUnsavedChanges: Boolean
        get() = status != MoodboardSaveStatus.Saved
}
```

**核心不变量（防丢稿与防覆盖）**：

1. **单调修订号（`editRevision: Long`）与 `savedRevision: Long`**：
   - 每次用户编辑（移动/缩放/旋转/增删节点、连线、墨水、排版切换、重命名等）调用 `markEdited(doc, immediate)`：`editRevision += 1`，`latestDraft = doc`，`status = DirtyPending`。
   - 发起保存时捕获快照 `(snapshotRev = editRevision, snapshotDoc = latestDraft)`，**不在保存前清空 `latestDraft` 或置 `Saved`**。
   - **串行化写入（`Mutex`）**：同一时间仅允许一个 `saveMoodboard` 在途，避免后发先至的旧保存覆盖新编辑。
   - 保存返回 `Result.success(saved)`：
     - `savedRevision = max(savedRevision, snapshotRev)`；
     - 仅当 `savedRevision >= editRevision` 时才将 `latestDraft = null`、`status = Saved`、`lastErrorMessage = null`、`retryAttempt = 0`；
     - 若保存期间又有新编辑（`editRevision > snapshotRev`），立即继续调度下一轮保存，且**不得**用旧 `saved` 回写覆盖当前内存 `document`。
   - 保存返回 `Result.failure(err)`：
     - `latestDraft` **保持原样绝不清空**；
     - `status = SaveFailed`、`lastErrorMessage = formatMoodboardSaveError(err)`、`retryAttempt += 1`；
     - **首次**从非失败态进入 `SaveFailed` 时触发一次错误提示（`AppToastTone.Error`），并立即激活画布顶栏常驻「未保存」胶囊；**后续自动重试失败严禁重复弹 toast**，仅静默刷新 `lastErrorMessage` 与常驻「未保存」状态（遵守 C1）；
     - 调度留在画布期间的**退避自动重试（遵守 C1）**：严格按 **`3s → 6s → 12s → 30s`** 退避、`30s` 封顶持续重试（使用可注入延迟器以便单测毫秒级验证）；
     - **前后台生命周期联动（遵守 C1 / C3）**：提供 `onAppBackgrounded()`（在 `ON_STOP` 暂停退避定时器，并执行一次 `NonCancellable` 静默 flush；失败保留 `latestDraft` 与 `SaveFailed`）与 `onAppForegrounded()`（在 `ON_START` 回到前台时，若仍处于 `SaveFailed` 立即触发一次重试并恢复退避节奏）；用户编辑新内容或点击手动「重试」时立即重置退避并执行保存。
2. **视口不算内容不变量（遵守 C2）**：
   - 已核实 `MoodboardStudioScreen.kt:336-338`、`:1015-1027` 中画布平移/缩放仅修改本地状态 `canvasOffsetX` / `canvasOffsetY` / `canvasZoom`，不触发落盘；改造后仍保持纯视口变化**不调用** `markEdited`、不推进 `editRevision`。
   - 若后续或导出/模式切换外存在仅更新视口（`viewportZoom` / `viewportCenter`）的保存调用，必须走静默路径，保存失败时**绝不置 `SaveFailed`、不显示「未保存」、不阻断离开**。（注：`MoodboardStudioScreen.kt:607-619` 由自动排版切换为自由画布时同时改写了 `mode` 与 `nodes`，属于实质内容修改，正常走 `markEdited`。）
3. **防止 `LaunchedEffect(boardId)` / 远端刷新覆盖未保存内存稿**：
   - 仅当当前 `boardId` 切换且已通过离开守卫确认后才加载新文档；
   - 同一 `boardId` 留在画布期间，`store.state.boards` 刷新或 `boardUpdated` 事件绝不覆盖 `MoodboardStudioScreen` 内存中的 `document`。
4. **导出前保存（`saveLatestForExport`）**：
   - 委托给 `coordinator.flushNow()`：若 `hasUnsavedChanges` 为 `true` 则串行执行落盘；
   - 失败时 **不清空** `latestDraft`，维持 `SaveFailed` 状态与常驻提示，并中止导出（明确提示「保存情绪板失败，暂无法导出，草稿已保留」）。

### 2.3 全离开路径清单与统一守卫

逐一核查并覆盖 Android 端所有离开当前情绪板的路径：

| # | 离开路径 | 源码位置 | 守卫方式 |
| :--- | :--- | :--- | :--- |
| 1 | 顶栏左上角返回按钮 | `MoodboardStudioScreen.kt:729-734` | 调用 `requestLeave(MoodboardLeaveAction.Close)` |
| 2 | 加载失败页「返回情绪板列表」 | `MoodboardStudioScreen.kt:691-698` | 加载失败无未保存草稿，直接 `onClose()` |
| 3 | 系统返回手势 / 物理返回键 / Predictive Back | `MoodboardStudioScreen.kt:452-466`、`AndroidManifest.xml:26` | `BackHandler` 在退出墨水/连线/选中态后调用 `requestLeave(MoodboardLeaveAction.Close)`；当确认弹窗已显示时，再次返回等同「留在此处」关闭弹窗 |
| 4 | 节点「在素材库中定位」 | `MoodboardStudioScreen.kt:1224-1226` | 调用 `requestLeave(MoodboardLeaveAction.RevealAsset(assetId))` |
| 5 | 画布打开单图预览（`onOpenAsset`） | `MoodboardStudioScreen.kt:984`, `:1051`, `:1221` | `AssetDetailScreen` 叠加在情绪板之上（`AdaptiveRootShell.kt:882`），情绪板不离开组合，不触发阻断；但若后续触发离开情绪板的跳转仍受下方外部守卫拦截 |
| 6 | 切换至另一块情绪板（搜索、Quick Jump、筛盘） | `AdaptiveRootShell.kt:821`, `:1084`, `:1115`、`CharkleAppStore.kt:1019-1021` | 通过 `CharkleAppStore` 注册的当前活动情绪板离开拦截器（`ActiveMoodboardLeaveGuard`）先路由至 `requestLeave(MoodboardLeaveAction.SwitchBoard(targetBoardId))` |
| 7 | 外部关闭情绪板（搜索跳转文件夹/标签、`closeFullScreenWorkspaces`、下载活动卡「在画廊中选中失败项」） | `AdaptiveRootShell.kt:333-338`, `:812`, `:816`, `:1005`, `:1076`, `:1080`、`CharkleAppStore.kt:1379`, `:1398` | 统一改为走 `store.requestLeaveMoodboardThen { ... }`，若当前画布有未保存编辑，先在画布侧 flush，失败则阻断原跳转并弹出 D2 确认框 |
| 8 | 外部深度链接（桌面微件 `ACTION_OPEN_ASSET`） | `MainActivity.kt:112`、`CharkleAppStore.kt:998-1013`（`:1007`） | 当 `activeMoodboardId != null` 且存在未保存编辑时，不直接清空 `activeMoodboardId = null`，而是通过 `requestLeaveMoodboardThen` 走 D2 确认流程 |
| 9 | 删除当前正在编辑的情绪板 | `CharkleAppStore.kt:1058-1070`（`:1063`） | 当前 UI 中无法在工作室全屏内直接触发列表删除；若外部/后续入口触发删除当前板，先清除拦截器再关闭，避免死锁 |
| 10 | Activity 切后台（`ON_STOP`）/ 回到前台（`ON_START`）/ 配置旋转 / 系统杀进程 | `MoodboardStudioScreen.kt:438-450`、`MainActivity.kt:35` | `MainActivity` 已声明 `configChanges="orientation|screenSize|screenLayout|smallestScreenSize|keyboardHidden"`，旋转不销毁组合。遵守 **C3 + C1**：`LifecycleEventEffect(Lifecycle.Event.ON_STOP)` 暂停自动重试定时器，若 `hasUnsavedChanges` 则立即执行一次 `NonCancellable` 静默保存尝试；成功清除未保存态，失败保留 `latestDraft` 在内存中；`LifecycleEventEffect(Lifecycle.Event.ON_START)` 回到前台时若仍处于 `SaveFailed` 立即重试一次并恢复退避定时；`onDispose` 仅在非主动放弃且仍有未保存草稿时保留最后一次兜底尝试；进程被系统强杀属于 Android 内存边界（D2 明确不做跨板草稿池） |

**离开确认交互协议（决策 D2）**：

```kotlin
sealed interface MoodboardLeaveAction {
    data object Close : MoodboardLeaveAction
    data class RevealAsset(val assetId: String) : MoodboardLeaveAction
    data class SwitchBoard(val targetBoardId: String) : MoodboardLeaveAction
    data class ExternalNavigation(val onProceed: () -> Unit) : MoodboardLeaveAction
}
```

1. 触发 `requestLeave(action)`：
   - 若 `!saveState.hasUnsavedChanges` -> 立即执行 `action`。
   - 若 `saveState.hasUnsavedChanges` -> 标记 `isFlushingForLeave = true`，暂停自动重试定时器，立即执行一次 `flushNow()`：
     - 成功 -> 立即执行 `action`。
     - 失败 -> `pendingLeaveAction = action`，展示阻断式 M3 确认对话框（`properties = DialogProperties(dismissOnBackPress = true, dismissOnClickOutside = false)`，点击返回键等同「留在此处」）。
2. 对话框按钮与文案（遵循 M3 Expressive 规范，禁用中点分隔符）：
   - 标题：`情绪板尚未保存`
   - 正文：`最新修改未能写入本地素材库（原因：${errorSummary}）。离开将丢失这些修改。`
   - 按钮（3 项齐备，与父级 D2 逐字对齐）：
     - 主强调按钮：**「重试保存」**（执行 `flushNow()`，成功即关闭对话框并执行 `pendingLeaveAction`，失败更新错误信息并保持对话框打开）
     - 次级文本/描边按钮：**「留在此处」**（关闭对话框、清空 `pendingLeaveAction`，保留全部内存编辑与顶栏常驻「未保存」标识，恢复退避自动重试）
     - 危险按钮（`error` 色）：**「放弃修改」**（调用 `coordinator.discardUnsaved()` 清空待保存标记，关闭对话框并执行 `pendingLeaveAction`）

### 2.4 M3 常驻「未保存」视觉设计（`MoodboardStudioScreen.kt:714-764`）

- 位置：画布顶栏右侧（`MoreVert` 菜单按钮左侧），使用 M3 `Surface` 胶囊（`CircleShape`），仅在 `SaveFailed` 或 `Saving`（重连中）时常驻展示，不依赖会消失的 toast：
  - `SaveFailed`：容器色 `MaterialTheme.colorScheme.errorContainer`，前景色 `onErrorContainer`，图标 `Icons.Rounded.CloudOff` / `Icons.Rounded.ErrorOutline`，文案 `未保存`（中等及以上宽度可显示 `未保存 重试`），整枚胶囊可点击触发「立即重试保存」并支持长按/展开查看失败详情。
  - 正在重试中：容器色 `surfaceContainerHigh`，前置 `14.dp` 环形加载指示器（兼容 `LocalCharkleReduceMotion`），文案 `正在重试`。
  - 重试成功回 `Saved`：胶囊平滑收起，弹出一次简短成功反馈「情绪板已保存」（仅在刚从 `SaveFailed` 恢复时提示，避免常规防抖保存刷屏）。

---

## 3. R2 设计：可重试引擎会话、阻断式 M3 恢复页与全入口写保护

### 3.1 根因修复：可重试的 `LibraryEngineSession`

当前失败无法重试有两层死锁：
1. `CharkleApplication.kt:45-54` 的 `engineDeferred` 永久缓存第一次异常。
2. `CharkleAppStore.kt:795` 的 `bootstrapped.compareAndSet(false, true)` 永久拒绝二次调用。

**重构方案**：在 `android/app/src/main/java/com/charkle/android/core/LibraryEngineSession.kt` 引入可重试、并发安全的引擎会话协调器（纯 Kotlin 协程 + `Mutex`，便于单测注入 fake opener）：

```kotlin
sealed interface LibraryOpenState {
    data object Idle : LibraryOpenState
    data object Opening : LibraryOpenState
    data object Ready : LibraryOpenState
    data class Failed(
        val reason: String,
        val technicalDetail: String?,
        val libraryPath: String,
        val attemptCount: Int
    ) : LibraryOpenState
}

fun interface LibraryEngineOpener<T> {
    suspend fun open(libraryPath: String): T
}
```

- `LibraryEngineSession<T>`（生产环境 `T = AndroidEngineHandle`）内部维护：
  - `private val openMutex = Mutex()`
  - `private var openedEngine: T? = null`
  - `private val _openState = MutableStateFlow<LibraryOpenState>(LibraryOpenState.Idle)`
  - `val openState: StateFlow<LibraryOpenState>`
  - `val isReady: Boolean get() = _openState.value is LibraryOpenState.Ready`
- `suspend fun ensureOpen(forceRetry: Boolean = false): Result<T>`：
  - 已打开（`openedEngine != null`）直接返回 `Result.success(engine)`。
  - 在 `openMutex.withLock` 内 double-check：若已打开直接返回；若上次已失败且 `!forceRetry`，直接返回上次失败的 `Result.failure`（避免后台组件/微件在失败态下反复撞库）。
  - 当初次启动或 `forceRetry == true` 时：置 `_openState.value = LibraryOpenState.Opening`，在 `Dispatchers.IO` 执行 `opener.open(libraryPath)`：
    - 成功：缓存 `openedEngine`，调用 `onOpened(engine)`（重新注册 `AndroidEngineEventListener`！），置 `_openState.value = LibraryOpenState.Ready`，返回 `Result.success(engine)`。
    - 失败：捕获 `Throwable`（保留 `CancellationException` 透传），通过 `classifyLibraryOpenError(throwable)` 生成用户可读中文原因 + 原始技术详情，置 `_openState.value = LibraryOpenState.Failed(...)`，返回 `Result.failure(throwable)`。
- `CharkleRepository` 改造：
  - 保留原有辅助构造器 `constructor(engine: AndroidEngineHandle)` 兼容既有单测；
  - 主构造器改为接收 `LibraryEngineSession<AndroidEngineHandle>`，通过 `session.openState` 暴露库打开状态，在 `onOpened` 回调中绑定 `AndroidEngineEventListener`（保证**重试成功打开后事件流依然畅通**）。
  - `awaitEngine()` 调用 `session.requireOpenOrThrow()`（已就绪返回句柄，未就绪或失败抛出 `LibraryNotOpenException`），彻底杜绝非 `Ready` 态误写。

### 3.2 `CharkleAppStore.bootstrap()` 与 `retryBootstrap()` 状态流转

改造 `CharkleAppStore.kt:174-235` 与 `:794-826`：

1. 在 `CharkleUiState` 中新增：
   ```kotlin
   val libraryOpenState: LibraryOpenState = LibraryOpenState.Opening,
   val libraryRootPath: String = ""
   ```
   将 `CharkleRepository.openState` 实时镜像到 `CharkleUiState.libraryOpenState`。
2. 拆分为 `bootstrap()`（首次启动调用）与 `retryBootstrap()`（恢复页「重试」按钮调用）：
   - 移除把初始化锁死的 `bootstrapped.compareAndSet(false, true)`；改用 `bootstrapMutex` / `bootstrapJob` 防止并发重入，并仅在 `LibraryOpenState.Ready` 后才置 `isBootstrapped = true`。
   - 初始化成功进入 `Ready` 后，依次执行：读取 `engineVersion` ->（兼容区间：保留现有 `seedSampleLibraryIfEmpty()` 调用点以便 `12-03-first-run-quickstart-remove-sample-seed` 无冲突移除）-> `drainPendingContentConflicts()` -> `reloadLibrary(quiet = false)` -> `loadSyncAndStorage()` -> 后台可读原件迁移 -> `reconcileBackgroundSyncSchedule()` -> `syncQuietlyIfReady()`。
   - 初始化失败时：
     - **不置 `isBootstrapped = true`**；
     - 置 `isLoading = false`；
     - `libraryOpenState` 为 `LibraryOpenState.Failed(...)`；
     - **不再**用原始异常 toast 敷衍后放行主界面。
3. **Store 级写门禁**：
   - `onAppResumed()`（`:1800`）：改为检查 `isLibraryReady()`（而非 `bootstrapped.get()`），未就绪直接 return。
   - `syncQuietlyIfReady()`（`:3611`）、`syncNow()`（`:3637`）、`handleOAuthRedirectUri()`（`:1890`）、`ingestContentUris()`（`:2951`）、`ingestWebUrl()`（`:2606`）、`ingestTextNote()`（`:3139`）、`requestLocalFileImport()`（`:2667`）、`saveMoodboard()`（`:1091`）等写入入口在开头检查 `isLibraryReady()`，未就绪时立即拒写并回调可读错误。

### 3.3 阻断式 M3 恢复页设计（`LibraryRecoveryScreen.kt`）

在 `AdaptiveRootShell.kt:340` 的 `CharkleM3Theme { ... }` **最外层**立即分流：

```kotlin
when (val openState = state.libraryOpenState) {
    LibraryOpenState.Idle,
    LibraryOpenState.Opening -> {
        LibraryOpeningScreen() // 纯中性画布 + M3 进度指示器，不渲染主工作区，不消费 pendingOpenCapture/Asset
    }
    is LibraryOpenState.Failed -> {
        LibraryRecoveryScreen(
            state = openState,
            onRetry = { store.retryBootstrap() },
            onCopyPathAndError = { ... }, // D5：复制路径与错误信息到剪贴板
            onExit = { hostActivity?.finishAffinity() } // D5：finishAffinity() 退回桌面
        )
    }
    LibraryOpenState.Ready -> {
        // 原有 AdaptiveRootShell 主工作区 + LaunchedEffect 消费 pendingOpenCapture / pendingOpenAssetId
    }
}
```

**视觉与 M3 / C6 / D5 规范约束**：
- 背景锁定高纯度中性底色 `MaterialTheme.colorScheme.background`（Light `#F5F5F6` / Dark `#141518`），无桌面边框，适配手机与平板居中卡片（`widthIn(max = 460.dp)` + 纵向可滚动防小屏/大字号裁切），严禁中点分隔符与紫罗兰色相。
- 内容结构（严格对齐 **C6**）：
  1. 语义图标容器（`errorContainer` 圆角徽标 + `Icons.Rounded.Storage` / `Icons.Rounded.ErrorOutline`）。
  2. 标题：**`无法打开素材库`**（C6 固定标题）。
  3. 正文（平实中文原因，不含底层异常堆栈）：展示由 `classifyLibraryOpenError` 生成的平实中文失败原因（如数据库文件损坏、存储只读/权限受限、磁盘空间不足等）与保护说明（`在素材库恢复前已暂停所有浏览与写入操作，避免数据丢失。`）。
  4. M3 分段信息卡片（`M3SegmentedCardGroup` / `surfaceContainerLow`）：
     - **素材库位置**：以等宽字体（`FontFamily.Monospace`）只读展示 `openState.libraryPath`（`File(filesDir, "Charkle").absolutePath`）。
     - **技术详情**（可展开折叠区块）：默认收起，标题「技术详情」，展开后以等宽字体展示底层 `technicalDetail` 原始错误摘要。
  5. 底部动作区（严格按 **D5**，仅此三项，不提供其他打开位置操作或数据库备份导出）：
     - 主强调按钮：**「重试」**（点击调用 `store.retryBootstrap()`，重试中禁用并显示 M3 加载指示）。
     - 次级按钮：**「复制路径与错误信息」**（一键复制素材库路径、平实原因、技术详情与应用版本至系统剪贴板，并给出简短已复制反馈）。
     - 文本/描边按钮：**「退出」**（调用 `findHostActivity()?.finishAffinity()` 关闭全部任务 Activity 退回桌面，不强杀进程，依赖可重试引擎状态机在下次打开时自动重试）。
- `pendingOpenCapture` / `pendingOpenAssetId` 的 `LaunchedEffect`（`AdaptiveRootShell.kt:278-306`）仅在 `LibraryOpenState.Ready` 分支内挂载，确保库未打开时来自磁贴/微件/外部 Intent 的动作绝不会穿透到主界面或采集面板。

### 3.4 四大非主界面入口的防写入护栏

| 入口 | 源码位置 | 改造设计 |
| :--- | :--- | :--- |
| **`ShareReceiveActivity`** | `ui/capture/ShareReceiveActivity.kt:157-708` | 订阅 `store.state.libraryOpenState`。若处于 `Opening`，底部 Sheet 显示「正在打开本地素材库…」并禁用「存入素材库」；若处于 `Failed`，展示醒目 M3 错误卡片（含失败原因与素材库路径），彻底禁用「存入素材库」按钮，替换为「重试打开」与「关闭」。仅在 `Ready` 时允许执行导入。 |
| **`QuickCaptureTileService`** | `system/QuickCaptureTileService.kt:47-67` | 磁贴本身不直接写库，仅启动 `MainActivity(ACTION_QUICK_CAPTURE)`。在 `MainActivity` / `AdaptiveRootShell` 中，当 `libraryOpenState != Ready` 时不挂载 `CaptureSheet`；`requestOpenCaptureFromIntent()` 在 `Failed` 态下不会打开采集页，用户看到的是阻断式恢复页（重试成功后再决定是否消费或清除过期 Intent 标记，避免失败态静默卡在采集页）。 |
| **`InspirationGlanceWidget`** | `system/InspirationGlanceWidget.kt:97-192` | `provideGlance` 先检查 `app.repository.tryOpenForReadOnlyCheck()` / `app.repository.openState.value`（不触发重试循环、不写入任何数据）。若库打开失败，渲染明确的「素材库暂时无法打开 / 点按打开以重试」状态（不再伪装成「暂无素材，点按进入收藏」），点击打开 `MainActivity` 进入恢复页；`MainActivity` 在非 `Ready` 态下拦截 `ACTION_OPEN_ASSET`。 |
| **`CharkleSyncWorker`** | `system/CharkleSyncWorker.kt:46-68` | `doWork()` 开头先尝试 `app.repository.ensureOpen(forceRetry = false)`（若进程刚被 WorkManager 冷启动则允许初次打开尝试一次；若打开失败，记录失败态并立即返回 `Result.failure()`，严禁进入 `syncConfig` / `syncScheduled`）。同时更新 `shouldRetrySyncError` 将 `LibraryNotOpenException` / 数据库打开失败归为不可重试错误。 |

---

## 4. R4 设计：接入 Rust 核心回收站守卫与真实删除计数

### 4.1 已定稿的 Rust Core 契约（来源：`12-03-windows-data-safety/design.md` §3 & C4）

> **合入顺序红线**：R4 共享核心守卫由兄弟任务 [`12-03-windows-data-safety`](../12-03-windows-data-safety/design.md)（§3）在 `windows/crates/charkle-types` 与 `windows/crates/charkle-core` 中实现。**必须先合入 Windows 核心守卫，再合入 Android 本节 FFI 接入**（Android R1 / R2 无此依赖，可先行合入）。

`windows/crates/charkle-types/src/models/core.rs`（由 `charkle-core` 重导出）与 `windows/crates/charkle-core/src/engine.rs:2701-2741` 的精确契约：

```rust
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PermanentDeleteResult {
    #[serde(default, with = "crate::wire::swift_codec::upper_uuid_vec")]
    pub deleted_ids: Vec<Uuid>,
    pub deleted_count: usize,
    #[serde(default, with = "crate::wire::swift_codec::upper_uuid_vec")]
    pub skipped_non_trashed_ids: Vec<Uuid>,
    pub skipped_non_trashed_count: usize,
    pub not_found_count: usize,
}

// LiveCharkleEngine 公开的受守卫用户路径（内部固定 PermanentDeleteScope::TrashedOnly）
pub fn permanently_delete_assets(&self, ids: &[Uuid]) -> CoreResult<PermanentDeleteResult>
```

核心语义保障（由 Windows 子任务落地，Android 直接继承）：
- 在 `BEGIN IMMEDIATE` 事务（`windows/crates/charkle-core/src/db/library_db.rs:3533-3632`）内逐条核验 `asset.is_trashed`；
- 仅 `is_trashed == true` 的记录写入防复活标记、`SyncOperationChange::DeleteAsset` 墓碑并计入 `deleted_ids` / `deleted_count`；
- `is_trashed == false` 的记录原样保留，计入 `skipped_non_trashed_ids` / `skipped_non_trashed_count`；不存在的 ID 计入 `not_found_count`；
- 磁盘文件清理（`engine.rs:2733-2739`）仅针对 `result.deleted_ids` 执行，且仅在 `!deleted_set.is_empty()` 时发射 `EngineEvent::LibraryChanged`；
- 智能去重永久删除走私有 `permanently_delete_assets_for_dedup`（`PermanentDeleteScope::AllowNonTrashedForDeduplication`），不向 FFI 暴露。

### 4.2 Android FFI 桥接改造（`android/rust/charkle-android-ffi/src/lib.rs`）

1. 新增 UniFFI Record（零 JSON 编解码开销、类型安全，清晰映射 C4 三类计数与聚合跳过数）：
   ```rust
   #[derive(Debug, Clone, uniffi::Record)]
   pub struct PermanentDeleteResultDto {
       pub deleted_count: u32,
       pub skipped_non_trashed_count: u32,
       pub not_found_count: u32,
       /// 聚合跳过计数 = skipped_non_trashed_count + not_found_count
       pub skipped_count: u32,
   }
   ```
2. 改造 `AndroidEngineHandle::permanently_delete_assets`（`lib.rs:601-608`）：
   ```rust
   pub fn permanently_delete_assets(
       &self,
       asset_ids: Vec<String>,
   ) -> Result<PermanentDeleteResultDto, CharkleFfiError> {
       let ids: Vec<Uuid> = asset_ids
           .iter()
           .map(|s| parse_uuid(s))
           .collect::<Result<_, _>>()?;
       let result = self.engine.permanently_delete_assets(&ids)?;
       let skipped_count = result.skipped_non_trashed_count + result.not_found_count;
       Ok(PermanentDeleteResultDto {
           deleted_count: result.deleted_count as u32,
           skipped_non_trashed_count: result.skipped_non_trashed_count as u32,
           not_found_count: result.not_found_count as u32,
           skipped_count: skipped_count as u32,
       })
   }
   ```
3. **工作区红线**：只修改 `android/rust/charkle-android-ffi/src/lib.rs`，严禁修改 `windows/Cargo.toml` 的 workspace 成员列表。
4. 通过 `./android/scripts/build-rust-android.sh` 重新编译 `arm64-v8a` / `x86_64` 的 `libcharkle_android_ffi.so` 并重新生成 `android/app/src/main/java/uniffi/charkle_android_ffi/charkle_android_ffi.kt`。

### 4.3 Kotlin Repository / Store / UI 接入

1. **`CharkleRepository.kt:363-365`**：
   ```kotlin
   data class PermanentDeleteOutcome(
       val deletedCount: Int,
       val skippedNonTrashedCount: Int = 0,
       val notFoundCount: Int = 0,
       val skippedCount: Int = skippedNonTrashedCount + notFoundCount
   )

   suspend fun permanentlyDeleteAssets(assetIds: List<String>): PermanentDeleteOutcome =
       withContext(Dispatchers.IO) {
           val res = awaitEngine().permanentlyDeleteAssets(assetIds)
           PermanentDeleteOutcome(
               deletedCount = res.deletedCount.toInt(),
               skippedNonTrashedCount = res.skippedNonTrashedCount.toInt(),
               notFoundCount = res.notFoundCount.toInt(),
               skippedCount = res.skippedCount.toInt()
           )
       }
   ```
2. **`CharkleAppStore.kt:2562-2575`**：
   - 增加 `isLibraryReady()` 守卫；
   - 成功返回 `PermanentDeleteOutcome` 后：
     - 清除多选态；
     - 仅在 `deletedCount > 0 || skippedCount > 0` 时调用 `reloadLibrary(quiet = true)`（即使全跳过也刷新以同步已被恢复的回收站视图）；
     - 使用纯函数 `formatPermanentDeleteToast(outcome: PermanentDeleteOutcome)` 严格按 **C5** 生成 Toast 文案与 tone，**严禁**再使用 `assetIds.size`：
       - `deletedCount > 0 && skippedCount == 0` → `已彻底删除 ${deletedCount} 项素材`（`AppToastTone.Success`）
       - `deletedCount > 0 && skippedCount > 0` → `已彻底删除 ${deletedCount} 项素材，${skippedCount} 项已不在回收站，未删除`（`AppToastTone.Warning`）
       - `deletedCount == 0 && skippedCount > 0` → `所选素材已不在回收站，未删除`（`AppToastTone.Warning`）
3. **UI 入口纵深防御**：
   - `AdaptiveRootShell.kt:1364-1389`（`:1380`）：批量彻底删除仅在 `state.scope == LibraryScope.Trash` 且选中资产中过滤出 `isTrashed` 的 ID；若过滤后为空则关闭弹窗并刷新回收站。
   - `MasonryGalleryScreen.kt:358-364` 与 `:775-799`（`:792`）：回收站横幅「清空」按钮在 `state.isLoading || state.loadedAssetsScope != LibraryScope.Trash` 时置灰不可点；确认时传入 `state.assets.filter { it.isTrashed }.map { it.id }`。

---

## 5. 测试设计

### 5.1 Kotlin 单元测试（`android/app/src/test/java/com/charkle/android/`）

现有配置（`android/app/build.gradle.kts:120`）为纯 JVM JUnit 4 + `kotlinx.coroutines.runBlocking`，运行速度快且零模拟器依赖。新增 `AndroidDataSafetyTest.kt`（并保持全部 10 个既有测试文件绿灯），覆盖：

1. **R1 `MoodboardSaveCoordinator` 测试**：
   - 正常防抖编辑 -> 落盘后 `status == Saved`，`hasUnsavedChanges == false`。
   - 注入一次保存失败 -> `latestDraft` 保留为最新文档、`status == SaveFailed`、`lastErrorMessage != null`、仅首次失败触发一次错误 Toast；退避序列严格验证 **`3s → 6s → 12s → 30s`（30s 封顶）**，自动重试再次失败不重复弹 Toast，成功后回到 `Saved`（C1）。
   - 前后台切换（C1 / C3）：`onAppBackgrounded()`（`ON_STOP`）触发一次 `NonCancellable` 静默保存并暂停退避定时器；若仍失败则保留 `latestDraft`；`onAppForegrounded()`（`ON_START`）回到前台立即重试一次。
   - 视口变化不标脏（C2）：纯视口平移/缩放或静默视口保存失败不推进 `editRevision`、不置 `SaveFailed`、不阻断 `requestLeave`。
   - 连续快速编辑与慢保存竞态 -> 第一次保存成功回来时，若期间产生第二次编辑（`editRevision > snapshotRev`），状态不误清为 `Saved` 且自动继续保存最新版。
   - `flushForExport()` 失败 -> 不清空 `latestDraft`，维持 `SaveFailed`。
   - `requestLeave(action)` 路径矩阵（`Close` / `RevealAsset` / `SwitchBoard` / `ExternalNavigation`）：
     - 先尝试 flush；成功则直接执行 `action` 不弹窗；
     - 失败则阻断（不执行 `action`）并产生 `pendingLeaveAction`；
     - 选「留在此处」清空 `pendingLeaveAction`、保留草稿与 `SaveFailed`；
     - 选「重试保存」再次失败仍阻断，成功后执行 `action`；
     - 选「放弃修改」清空草稿并执行 `action`。
2. **R2 `LibraryEngineSession` & 写门禁测试**：
   - 初次打开抛出异常 -> `openState` 进入 `Failed(reason, libraryPath, attemptCount = 1)`；非强制 `ensureOpen(forceRetry = false)` 不重复撞库直接返回失败。
   - 排除故障后调用 `ensureOpen(forceRetry = true)` -> 重新调用 opener 成功 -> `openState == Ready` 且触发 `onOpened`（验证事件监听重绑）。
   - 并发多次 `ensureOpen(forceRetry = true)` 经 `Mutex` 串行/合并，不重复打开双实例。
   - `CharkleSyncWorker` 的 `shouldRetrySyncError` 对 `LibraryNotOpenException` 返回 `false`（禁止后台死循环重试）。
3. **R4 `PermanentDeleteOutcome` 格式化测试（C5）**：
   - 全部成功（`deletedCount = 3, skippedCount = 0`）→ `已彻底删除 3 项素材`（`Success`）；
   - 部分跳过（`deletedCount = 2, skippedCount = 1`）→ `已彻底删除 2 项素材，1 项已不在回收站，未删除`（`Warning`）；
   - 全部跳过（`deletedCount = 0, skippedCount = 2`）→ `所选素材已不在回收站，未删除`（`Warning`）；
   - 验证不依赖请求数组长度 `assetIds.size`。

### 5.2 Rust FFI 单元测试（`android/rust/charkle-android-ffi/src/lib.rs`）

在 `#[cfg(test)] mod tests`（`:4108` 起）新增用例：
- `permanently_delete_assets_skips_non_trashed_and_reports_counts`：
  - 创建两个素材 A（未进回收站）与 B（先通过 `update_assets_json` 置 `isTrashed: true`），再附带一个不存在的 UUID C；
  - 调用 `handle.permanently_delete_assets(vec![A, B, C])`；
  - 断言返回 `deleted_count == 1`、`skipped_non_trashed_count == 1`、`not_found_count == 1`、`skipped_count == 2`；
  - 断言 A 仍可通过 `fetch_asset_json` 读回且原件/缩略图仍在，B 已被彻底删除。
- `open_with_platform_bridges_reports_error_on_corrupted_db_and_succeeds_after_fix`：
  - 在临时目录写入损坏的非 SQLite 字节到 `Library.sqlite3`，验证 `open_with_platform_bridges` 返回 `Err(CharkleFfiError::Core { .. })` 而不 panic；
  - 移除损坏文件后再次调用 `open_with_platform_bridges` 返回 `Ok(_)`，验证 Rust 侧支持同进程二次打开重试。

---

## 6. 与并行任务兼容说明

- **`.trellis/tasks/11-30-android-m3-native-ux-redesign/`**：本设计严格沿用其 M3 Expressive 组件与色板（`CharkleM3Theme`、`M3Radii`、`M3Motion`、`M3SegmentedCardGroup`、`FluentDialogShell` / M3 `AlertDialog`），不修改 `PrimaryTab` 与手机/平板导航结构。
- **`.trellis/tasks/12-03-first-run-quickstart-remove-sample-seed/`**：`CharkleAppStore.bootstrap()` 中 `seedSampleLibraryIfEmpty()` 仅作为 `Ready` 后的独立语句保留，不与 `LibraryOpenState` 耦合。
