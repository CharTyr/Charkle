# 设计要点

## 拖出（`Sources/CharkleCanvas/VirtualizedMasonryView.swift` `startCardDragSession`）

- 先把选中 ID 按主版本去重（主版本映射由 App 层提供，例如新增回调 `onResolveDragPrimaryID` 或让 `onResolveDragFileURL` 的调用方先给出去重后的列表；CharkleCanvas 不能 import CharkleApp）。
- 每个外部项二选一：
  - 本机有原文件：`NSPasteboardItem`，写 `.fileURL`（沿用现状）。
  - 本机没有原文件：`NSFilePromiseProvider`（或其子类），`fileType` 由原文件扩展名推出，`fileNameForType` 返回库内原文件名，`operationQueue(for:)` 返回有并发上限的后台 `OperationQueue`（不能是默认的主队列）。`writePromiseTo` 中调用 App 层提供的异步回调下载原文件，再复制到目标 URL；目标已存在时写到不冲突的名字。
- 第 0 项继续携带内部 ID（`internalPasteboardType` + `.string`）。如果第 0 项是承诺，用 `NSFilePromiseProvider` 子类重写 `writableTypes(for:)` / `pasteboardPropertyList(forType:)` 加上这两种类型；需要确认访达优先接收承诺而不是 `.string`（否则会生成文本剪辑）。如果确认不了，就让第 0 项只承载 ID，并确保它在访达里不会落地成文本剪辑。
- `onResolveDragFileURL` 的两个调用方（`MainWindowView`、`NotchShelfController`）不再退回缩略图，只返回本机原文件；`LibraryStore.cachedPrimaryDragFileURL` 的缩略图回退只给仍需要它的单项 SwiftUI 路径用，或拆成两个方法。
- 承诺下载失败要计数，在本次拖动全部承诺完成后通过回调交给 App 层汇总提示一次。
- 兼容不支持文件承诺的应用：
  - 拖动开始后立即启动有并发上限的预下载，与承诺写入共用同一个按资产去重的下载任务，同一项不下载两次。
  - 云端项再声明一个延迟提供的 `.fileURL`（`NSPasteboardItemDataProvider`，或在 `NSFilePromiseProvider` 子类里按需提供）。被索取时：已下好就立即返回本机原文件地址；没下好就等待预下载完成，设超时上限（建议 30 秒左右），超时返回空，不给缩略图。
  - 等待不能死锁：下载链路（engine actor → MediaPipeline / 传输层）不能需要 MainActor，等待方式要说明清楚。如果必须在主线程阻塞，要有上限，并在报告中说明。
  - 先确认访达在「文件承诺 + 延迟文件地址」都存在时选哪一种。如果访达会改去取文件地址而卡住等待，就要调整结构，例如只在没有承诺接收能力的场景提供文件地址，或改变类型声明的顺序，并说明理由；无法确认时交给父线程做界面实测。
  - 超时或失败的项汇总提示一次（见 prd R2）。预下载不随拖动结束而取消，原文件下到本机后再拖一次就能直接拿到文件地址。
- 不能破坏 `appkit-bridge-guidelines.md` Scenario 2（`nonisolated isFlipped`）和 Scenario 3（内部拖动去重导入）；可以考虑把拖动数据的构建抽成纯函数，方便单元测试。

## 下载可观测（prd R4）

- App 层新增 `@Observable` 的下载协调器（例如 `OriginalDownloadCenter`，放在 `Sources/CharkleApp/Services/`）：
  - 按资产去重维护任务：`[UUID: Task<URL, Error>]`，加上每项状态（`waiting` / `downloading(bytes, total?)` / `done` / `failed(message)` / `cancelled` / `timedOut`）。
  - 每批次记录来源、项列表、开始时间和取消句柄。
  - 拖出预下载、承诺写入、延迟文件地址等待、⌘C / ⌘X 准备都通过它下载。
- 并发上限、保持顺序、失败计数、取消这些纯逻辑放进可测试的类型里（见上一节）；协调器只负责状态发布和 UI 接线。
- 字节进度：在 Core 加 `@TaskLocal` 进度回调，例如 `OriginalDownloadProgress.$reporter`。
  - DirectAPI、WebDAV 的 URLSession 下载，用任务的 `progress` 或下载 delegate 上报字节。
  - iCloud 能低成本取得就上报，否则不报。
  - 协调器用 `withValue` 包住 `engine.originalURL(for:)`。
  - 上报要节流，例如每项最多每 100ms 一次，在主线程合并发布。
- 活动面板：放在主窗口现有 toast 栈附近，样式遵循 `.trellis/spec/macos/native-design-system.md` 的浮层规范和动效令牌，提供可展开明细、取消、重试失败项、选中失败项。主窗口不可见时，复用 `NotchShelfController.flashConfirmation` 等现有接口给出简短进度与汇总。
- 访达进度：承诺写入时创建 `Progress(totalUnitCount:)`，设置 `fileURL`、`kind = .file`、`fileOperationKind = .downloading`，然后 `publish()`。用 `cancellationHandler` 联动协调器取消，写完后 `unpublish()`。
- 日志：`Logger(subsystem: "com.charkle.app", category: "OriginalDownload")`，Core 里用 `com.charkle.core`，文件名使用 `.private`。

## ⌘C（`Sources/CharkleApp/Stores/LibraryStore.swift`）

- `copyAssetsToPasteboard` 返回结果结构（拷贝数、失败数、是否被取消），调用方统一用它生成提示文字。
- 解析流程：
  1. 用 `engine.cachedOriginalURL` 同步走快速路径。iCloud、本地、GDirect 模式下保留 `resolveFinderFileURL` 指向同步文件夹副本的现有逻辑。
  2. 本机已有原文件的项一次性批量 touch，避免被缓存清理掉（需要时在 Core 加批量方法，并同步给 `PlaceholderEngine` 和协议）。
  3. 剩下的项用 `withTaskGroup` 限制并发（约 4 个）调用 `engine.originalURL(for:)`，每完成一项回调一次进度，结果保持原顺序。
- 用代号（generation）或保存当前 Task 实现取消：新的复制或剪切开始时取消旧任务；写剪贴板前检查代号。
- 进度提示需要原地更新：在 `AppCoordinatorStore` 加最小的 `updateToast(_ id:, message:)`，或者用同一个提示条先 show、完成后 dismiss。只在确实需要下载时才显示进度。
- 可测试性：把「并发解析、保持顺序、计数失败、响应取消」抽成可注入下载函数的纯函数或小类型（放在 CharkleCore 或 CharkleCanvas 里，便于在 CharkleTests 中测试），App 层只负责接线。

## 实际实现（2026-12-01，经界面实测确认）

- 本节取代上文关于延迟 `.fileURL` 的设计。
- **只在云端的项**：`MasonryOriginalFilePromise` 直接继承 `NSFilePromiseProvider`，并直接作为拖动项的写入对象。
  - 早先的版本把它包在自定义 `NSPasteboardWriting` 里，结果访达只读取元数据，从不要求写入。
  - 拖动开始后，在 `session.draggingPasteboard` 上给每个云端条目挂 `NSPasteboardItemDataProvider` 来提供 `.fileURL`。
- **悬停与松手的处理**：
  - 鼠标按着时（悬停或验证拖动），立即返回空，并重新挂上数据提供方。
  - 松手后，由同一次拖动共享的 `MasonryDragFileURLWaiter` 等待，截止时间为 45 秒。
  - 等待期间以 `.modalPanel` 模式分片运行主 run loop，活动面板因此持续刷新。
- **实测结果**：
  - 访达走文件承诺，拿到原文件。
  - 目标已有同名文件时，另存为「名称 2」，已有文件不覆盖。
  - 只接受文件地址的测试窗口：松手后等了 5 秒下载，一次拖动就拿到原文件。网速慢时到 45 秒超时，返回空并提示，不会交付缩略图。
  - 75 项混合拖出成功。⌘C 75 项（其中 2 项在云端）粘贴成功。
- **下载协调器**：`OriginalDownloadCenter` 统一负责拖出预下载以及 ⌘C、⌘X 的准备工作。活动面板会避开底部的多选工具栏。
