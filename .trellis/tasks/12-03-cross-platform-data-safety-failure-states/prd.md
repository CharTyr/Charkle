# 跨端数据安全与失败状态打磨

## Goal

用户在 Charkle 里做的修改，要么真正落盘，要么明确告诉用户没有落盘。本轮（P0）只消除四端（macOS / iOS / Windows / Android）里"用户以为保存了、实际丢了"或"不该删的被删了"的路径。

来源：2026-12-03 四端打磨审查（4 个只读审查 + 主线程抽查，基于 `dev@f16d95f`）。Web 端暂不处理。

## 父任务职责

- 持有本轮 P0 需求全集（R1–R4）、子任务映射与跨端验收。
- 自身不承担实现；按端拆子任务，每个子任务独立规划、验收、归档。
- P1 / P2 问题记录在 Out of Scope，留作后续父任务的输入。

## Requirements

### R1 情绪板保存失败不丢稿

现状证据：

| 端 | 位置 | 问题 |
| :--- | :--- | :--- |
| macOS | `Sources/CharkleApp/Stores/MoodboardStore.swift:383`、`:452` | 保存前清空 `pendingSaveDocument`，失败只写 `lastError` 与日志；切板或重启后修改丢失 |
| Windows | `windows/ui/src/stores/moodboardStore.ts:360`、`:391`、`:615` | 保存失败只弹提示，待保存内容已出队；切板时用数据库内容替换内存画布 |
| Android | `android/app/src/main/java/com/charkle/android/ui/moodboard/MoodboardStudioScreen.kt:371`–`446`、`store/CharkleAppStore.kt:1091` | `saveMoodboard` 用 `runCatching.getOrNull()` 静默吞错，无任何提示；`persistDocument` 不论成败都清空 `pendingUnsavedDoc`；`closeWithFlush` 失败后仍关闭 |
| iOS | `ios/CharkleMobile/Views/MoodboardStudioView.swift:170`、`:182`、`:880`–`915` | **部分正确**：留在画布时失败会保留 `hasPendingSave` 并重试、有错误提示；但切板（`:170`）在 flush 失败后仍加载新板，离开（`:182`）是不等待结果的 fire-and-forget，两条离开路径同样丢稿 |

要求：

- 保存失败后，最新未保存内容必须保留在内存中，不得被数据库旧内容覆盖。
- 用户能持续看到"未保存"状态（不是一次性 toast），并能手动重试。
- 离开当前情绪板（切板、关闭工作室、退出应用）时如仍有未保存内容：先尝试保存；仍失败则阻断离开，弹出「重试保存 / 放弃修改 / 留在此处」确认（决策 D2）。

### R2 素材库打不开时不接受临时写入

现状证据：

| 端 | 位置 | 问题 |
| :--- | :--- | :--- |
| macOS | `Sources/CharkleApp/CharkleAppEntry.swift:63`–`72`、`Sources/CharkleApp/Views/MainWindowView.swift:615`、`Sources/CharkleCore/Stubs/PlaceholderEngine.swift:364` | 引擎创建失败后退回 `PlaceholderCharkleEngine`（纯内存）；一次性 alert 关闭后可照常导入、编辑，退出即丢 |
| iOS | `ios/CharkleMobile/App/CharkleMobileApp.swift:12`–`19` | `try?` 静默失败后退回 `:memory:` 数据库，无任何提示；回退路径本身还用 `try!` |
| Android | `android/app/src/main/java/com/charkle/android/store/CharkleAppStore.kt:794`–`806` | 初始化失败只弹一次带底层异常的 toast，随后显示空库，无重试入口 |
| Windows | `windows/src-tauri/src/lib.rs:217`–`221`、`:785` | `LibraryDatabase::open` 失败经 `setup` 返回错误，`expect` panic；Release 构建为 `windows_subsystem = "windows"`，用户看到的是应用无声闪退 |

要求：

- 四端都不得在真实素材库未打开时接受任何写入（采集、导入、编辑、情绪板、同步）。
- 采用阻断式恢复页（决策 D1）：不进入主界面，只显示失败原因、素材库位置，以及「重试」「打开所在位置」「退出」。重试成功后正常进入主界面。

### R3 iOS 系统分享入库失败不删原件

现状证据：`ios/CharkleMobile/Stores/MobileAppStore.swift:1010`–`1020`、`:1141`。`ingestSingleSharePayload` 异常时返回空数组，循环仍删除队列 JSON 和暂存文件；同批有成功项时，最终提示只报成功数。

Android 的 `ShareReceiveActivity` 直接读 content URI，不做暂存，不存在同类问题（已核实，无暂存/删除代码）。

要求：

- 只有确认入库成功的分享项才清理暂存文件与队列记录。
- 失败项保留，下次回到前台时可重试；提示中如实给出成功数与失败数。

### R4 「彻底删除」只作用于已在回收站的素材

现状证据：

- Windows 竞态：`windows/ui/src/stores/libraryStore.ts:1090`（切视图时不清空旧 `assets`）+ `windows/ui/src/features/gallery/GalleryView.tsx:532`（「清空回收站…」用当前 `assets` 生成名单）。切进回收站、新查询返回前点击，会把上一视图的正常素材交给彻底删除。
- Rust 引擎在删除事务后按**入参全集**清理磁盘文件（`windows/crates/charkle-core/src/engine.rs:2733`），加守卫后必须改为只清理实际删除项，否则被跳过的正常素材原件仍会被删。
- 两个核心都不校验回收站状态：Rust `windows/crates/charkle-core/src/db/library_db.rs:3546`（Windows + Android 共用）、Swift `Sources/CharkleCore/LiveCharkleEngine.swift:2798`（macOS + iOS 共用）。
- 产品意图已由各端 UI 确定：「彻底删除」只在素材已在回收站时出现（macOS `VirtualizedMasonryView.swift:5055`、`:5308`，`GalleryRingView.swift:532`；Android `AdaptiveRootShell.kt:1727` 位于回收站操作栏；Windows 删除确认文案均为"无法从回收站恢复"）。
- 唯一合法的"直接彻底删除未进回收站素材"路径是去重的 `permanentlyDelete` 处置模式：Swift `LiveCharkleEngine.swift:3318`、Rust `engine.rs:3032`。

要求：

- 面向用户的「彻底删除 / 清空回收站」在核心层只删除提交时仍处于回收站的素材；非回收站 ID 被跳过并计入结果。
- 去重的永久删除路径保持现有行为。
- Windows 回收站操作栏在结果与当前视图一致前不可用。

## Acceptance Criteria

- [ ] AC1（R1）：在四端注入一次保存失败后，画布内容保持为最新编辑；界面持续显示未保存状态；手动或自动重试成功后状态消失，重启后内容为最新编辑。
- [ ] AC1b（R1）：保存持续失败时切板、关闭工作室或退出应用，都会弹出「重试保存 / 放弃修改 / 留在此处」；选「留在此处」不丢任何编辑，选「放弃修改」才丢弃。
- [ ] AC2（R1）：Android 保存失败时有可见提示（当前完全无提示）。
- [ ] AC3（R2）：四端在素材库无法打开时（如数据库文件只读或损坏），显示阻断式恢复页，不出现主界面，也不会无声闪退；页面给出原因与素材库位置，「重试」在问题排除后能进入正常主界面。
- [x] AC4（R2）：iOS 回退路径不再包含 `try!`。
- [x] AC5（R3）：iOS 分享入库时模拟一项失败，该项暂存文件与队列记录保留，下次前台时重试；提示给出成功与失败数量。
- [ ] AC6（R4）：Swift 与 Rust 核心各有测试：对未在回收站的素材调用面向用户的彻底删除，素材保留且结果报告被跳过数量；去重永久删除的既有测试保持通过。（Swift 核心已完成）
- [ ] AC7（R4）：Windows 从普通文件夹切到回收站后立即点「清空回收站…」，不会把上一视图的素材列入名单。
- [ ] AC8：各端既有测试套件通过（macOS `swift test`、Windows `cargo test` + UI 测试、Android 单测）。

## 子任务映射

| 子任务 | 负责需求 | 备注 |
| :--- | :--- | :--- |
| [`12-03-macos-data-safety`](../archive/2026-12/12-03-macos-data-safety/prd.md) | R1、R2、R4（Swift 核心守卫） | **已完成合入 `dev`**（`b7759df`–`bda7f0c`，已归档）；Swift 核心改动同时作用于 iOS |
| [`12-03-ios-data-safety`](../archive/2026-12/12-03-ios-data-safety/prd.md) | R1（离开路径）、R2、R3，R4 接入 | **已完成合入 `dev`**（`01c3a58`–`04bab60`，已归档） |
| [`12-03-windows-data-safety`](../12-03-windows-data-safety/prd.md) | R1、R2、R4（Rust 核心守卫 + UI 竞态） | 交接任务（`open`，待 Windows 负责人认领）；Rust 核心改动同时作用于 Android |
| [`12-03-android-data-safety`](../12-03-android-data-safety/prd.md) | R1、R2，R4 接入 | 交接任务（`open`，待 Android 负责人认领）；R4 接入须在 Windows 子任务的 Rust 核心守卫合入后进行 |

macOS 与 iOS 子任务由本线程实现，iOS 的 R4 接入依赖 macOS 子任务先合入 Swift 核心守卫。Windows 与 Android 子任务写成可独立认领的交接任务，推送到 GitHub。

## Out of Scope（本轮不做，后续父任务输入）

- Web 端全部问题（用户 2026-12-03 决定暂不处理）。
- P1 失败伪装成空/成功：画廊读取失败显示空库或旧结果（四端）；彻底删除/恢复/重新提取色板/Figma 导出按请求数报成功（macOS）；同步异常仍显示已连接/已同步（macOS、Windows）；Windows 英文网络错误直出；⌘J 过期结果（macOS）；iOS Pinterest 返回后范围错误。空库自动写入示例（macOS、Windows、Android）由独立任务 [`12-03-first-run-quickstart-remove-sample-seed`](../12-03-first-run-quickstart-remove-sample-seed/prd.md) 负责。
- P2：无障碍（macOS 瀑布流 VoiceOver、Windows 高对比度与 Quick Look 焦点、iOS 底栏动态字号、Android 色块朗读）；大库主线程布局（macOS、iOS）；Windows 情绪板拖动整板重渲染与 ⌘J 同步 IPC；iOS 收件箱目标错误与缩略图冒充原件；Android Predictive Back 与折叠屏铰链；CI、任务状态漂移与超大文件拆分。

## Key Decisions

- D1（2026-12-03，用户）：素材库打不开时采用**阻断式恢复页**，不提供只读浏览，也不保留内存临时库。
- D2（2026-12-03，用户）：情绪板保存失败后留在画布时常驻「未保存」并自动重试；仍有未保存内容时离开，**阻断确认**「重试保存 / 放弃修改 / 留在此处」。不做跨板的后台草稿池。
- D3（证据推导）：R4 的回收站校验放在两个核心层，作为面向用户删除路径的统一守卫；去重永久删除走独立路径，不受影响。
- D4（证据推导 + 用户确认）：R3 失败分享项保留到下次回到前台重试，提示给出成功与失败数量。
- D5（2026-12-03，用户）：**移动端恢复页**（iOS / Android）提供「重试」「复制路径与错误信息」；Android 另有「退出」（`finishAffinity()` 回到桌面）；iOS 不放「退出」。不提供导出数据库备份。桌面端（macOS / Windows）保持「重试 / 打开所在位置 / 退出」。
- D6（2026-12-03，用户）：**iOS 分享失败项**每次回到前台自动重试，最多 5 次；之后停止自动重试但**不删除**，画廊顶部常驻横幅「N 项分享未能导入」，附「重试」「丢弃」两个按钮，由用户决定（界面不使用中点分隔，遵循 `DESIGN.md`）。仅永久性错误（暂存文件已丢失、内容无法解析）提示一次后直接丢弃。不做隔离目录，也不做定期自动清理。

## 跨端统一契约（四个子任务必须一致）

- C1 自动重试节奏：情绪板保存失败后按 `3s → 6s → 12s → 30s` 退避，30s 封顶持续重试；窗口隐藏 / 应用进入后台时暂停，回到前台立即重试一次；自动重试失败不重复弹 toast，只刷新常驻「未保存」标记。用户点「重试」立即执行。
- C2 视口不算内容：只改变视口（平移、缩放）的保存失败，不触发「未保存」标记和离开确认，保持静默。
- C3 离开前先尝试一次：离开时若有未保存内容，先同步尝试保存一次；成功则直接离开，失败才弹 D2 确认。移动端进入后台时同样先尝试一次（iOS `beginBackgroundTask`，Android `ON_STOP` + `NonCancellable`），失败保留在内存等回到前台继续重试。
- C4 彻底删除结果：两个核心都返回「已删除 / 跳过（不在回收站）/ 不存在」三类结果。Swift 为 `PermanentDeleteResult { deletedIDs, skippedNonTrashedIDs, missingIDs }`，Rust 为 `PermanentDeleteResult { deleted_ids, deleted_count, skipped_non_trashed_ids, skipped_non_trashed_count, not_found_count }`。只清理实际删除项的磁盘文件、自定义排序和缓存。
- C5 彻底删除提示文案：全部成功「已彻底删除 N 项素材」；部分跳过「已彻底删除 N 项素材，M 项已不在回收站，未删除」；全部跳过（warning）「所选素材已不在回收站，未删除」。
- C6 恢复页文案：标题「无法打开素材库」；正文为平实中文原因；底层错误放入可展开的「技术详情」；路径以等宽字体只读展示。
