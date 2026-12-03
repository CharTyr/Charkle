# PRD: Android 数据安全与失败状态打磨（R1 / R2 / R4 接入）

> **目标平台**：Android（Kotlin + Jetpack Compose M3 Expressive + Rust `charkle-core` via UniFFI）
> **所属父任务**：[`.trellis/tasks/12-03-cross-platform-data-safety-failure-states/prd.md`](../12-03-cross-platform-data-safety-failure-states/prd.md)
> **兄弟设计（R4 Rust 核心契约）**：[`.trellis/tasks/12-03-windows-data-safety/design.md`](../12-03-windows-data-safety/design.md)（§3）
> **遵循规范**：[`.trellis/spec/android/index.md`](../../spec/android/index.md) / [`.trellis/spec/android/m3-expressive-design-system.md`](../../spec/android/m3-expressive-design-system.md) / [`.trellis/spec/cross-platform/index.md`](../../spec/cross-platform/index.md)

## 交接说明

- **认领人**：Android 开发者（独立交接任务，本文档 + `design.md` + `implement.md` + 父级 PRD 构成完整自包含交付依据，所有待决问题均已锁定）。
- **上下游依赖与合入顺序**：强依赖兄弟任务 [`12-03-windows-data-safety`](../12-03-windows-data-safety/design.md)（§3 在共享 crate `windows/crates/charkle-core` 落地 R4 回收站守卫与 `PermanentDeleteResult`）。**R1 与 R2 无上游阻塞可立即先行实现并合入；R4 接入须在 Windows 核心守卫合入后再合入**。
- **并行任务交集提示**：
  - 与 [`11-30-android-m3-native-ux-redesign`](../11-30-android-m3-native-ux-redesign/prd.md)：复用其 `CharkleM3Theme` / `M3Radii` / `M3Motion` / `M3SegmentedCardGroup` 与 4 栏底部导航结构，不回退视觉或导航架构，UI 文案严禁中点分隔符和紫罗兰色相。
  - 与 [`12-03-first-run-quickstart-remove-sample-seed`](../12-03-first-run-quickstart-remove-sample-seed/prd.md)：该任务负责移除 `CharkleAppStore.kt:802` 的 `seedSampleLibraryIfEmpty()`；本任务重构 `bootstrap()` 时将该调用保留为 `Ready` 态后的独立解耦语句，避免合并冲突。

---

## 1. Goal

落实现有父级 P0 数据安全要求中归属 Android 端的三项能力，确保用户在 Android 端做的修改要么真正落盘、要么明确告知未落盘并可重试，且绝不在素材库不可用时接受写入或误删非回收站素材：

1. **R1 情绪板保存失败不丢稿**：消除静默吞错与未落盘即清空草稿的路径，画布常驻 M3「未保存」状态与自动重试，任何离开路径均先尝试落盘并在失败时按 D2 阻断确认。
2. **R2 素材库打不开时不接受临时写入**：解除 `CharkleApplication` / `CharkleAppStore` 一次性初始化死锁，初始化失败时按 D1 展示阻断式 M3 恢复页并封堵所有前台、系统入口与后台写入。
3. **R4 接入 Rust 核心回收站守卫**：消费 Windows 子任务在共享 `windows/crates/charkle-core` 中落地的回收站校验删除接口，更新 `android/rust/charkle-android-ffi`、重新生成 UniFFI 绑定，并在 Android UI 中展示真实删除/跳过结果。

---

## 2. Requirements（含已核实源码锚点）

### R1 情绪板保存失败不丢稿（遵循决策 D2）

**现状问题（已核实）**：

| 位置 | 现状缺陷 |
| :--- | :--- |
| `android/app/src/main/java/com/charkle/android/store/CharkleAppStore.kt:1091-1095` | `saveMoodboard(document)` 使用 `runCatching { repository.saveBoard(document) }.onSuccess { ... }.getOrNull()` 静默吞掉异常返回 `null`，不返回错误信息、无任何用户提示 |
| `android/app/src/main/java/com/charkle/android/ui/moodboard/MoodboardStudioScreen.kt:367-384` | `persistDocument` 在调用 `store.saveMoodboard(updated)` 后不检查成败，只要引用一致便无条件清空 `pendingUnsavedDoc = null`，导致失败修改被遗忘 |
| `android/app/src/main/java/com/charkle/android/ui/moodboard/MoodboardStudioScreen.kt:386-394` | `saveLatestForExport` 在调用 `store.saveMoodboard(toSave)` **之前**即执行 `pendingUnsavedDoc = null`，导出前保存失败也会永久丢失待保存状态 |
| `android/app/src/main/java/com/charkle/android/ui/moodboard/MoodboardStudioScreen.kt:396-418` | `closeWithFlush` 在保存前清空 `pendingUnsavedDoc = null`，且无论保存成败都会执行 `onClose()` 退出工作室 |
| `android/app/src/main/java/com/charkle/android/ui/moodboard/MoodboardStudioScreen.kt:420-435` | `revealWithFlush` 在保存前清空 `pendingUnsavedDoc = null`，保存失败后仍直接调用 `onRevealAssetInLibrary(assetId)` 离开画布 |
| `android/app/src/main/java/com/charkle/android/ui/moodboard/MoodboardStudioScreen.kt:438-450` | `DisposableEffect(boardId)` 的 `onDispose` 仅做 fire-and-forget 写入并清空 `pendingUnsavedDoc`，失败后既不阻断也无提示 |
| `android/app/src/main/java/com/charkle/android/ui/shell/AdaptiveRootShell.kt:333-338`, `:821`, `:1005`, `:1084`, `:1115` 与 `CharkleAppStore.kt:1007`, `:1020`, `:1024`, `:1063`, `:1131`, `:1379`, `:1398` | 外部触发关闭或切板（搜索跳转、Quick Jump、下载失败项定位、桌面微件深度链接 `requestOpenAssetFromIntent`）会直接覆盖或清空 `activeMoodboardId`，绕过情绪板内的未保存检查 |

**功能要求**：

1. **错误透传**：`CharkleAppStore.saveMoodboard` 改为返回 `Result<MoodboardDocumentDto>`（不再吞错返回 `null`），保留底层可读错误信息供 UI 展示。
2. **内存草稿保留与防覆盖**：保存失败时，最新编辑文档必须保留在内存中，不得清空待保存引用/版本号，也不得在刷新列表或 `boardUpdated` 事件回来时被数据库旧版本覆盖；并发连续编辑期间，仅当已落盘文档版本等于当前最新编辑版本时才清除未保存态。
3. **常驻状态与自动重试（遵循 C1）**：首次进入失败态时给出一次可见错误提示，并在画布顶栏持续展示 M3「未保存」状态标识（非一次性 toast），附带手动「重试」入口与退避自动重试：`3s → 6s → 12s → 30s` 封顶持续重试；应用进入后台（`ON_STOP`）时暂停定时器，回到前台立即重试一次；自动重试失败**不重复弹 toast**，仅刷新常驻「未保存」状态与错误说明；用户点击「重试」立即执行；重试成功后状态消失。
4. **视口不算内容（遵循 C2）**：仅改变视口（平移、缩放，`MoodboardStudioScreen.kt:336-338`、`:1015-1027`）不计入内容脏态，即使视口保存失败也保持静默，绝不触发「未保存」标记或阻断离开。
5. **全离开路径守卫（遵循 D2 / C3）**：覆盖全部离开路径（顶栏返回、系统返回 / Predictive Back、在素材库中定位、导出前保存、切换至其他情绪板、搜索/Quick Jump/下载失败项定位关闭、深度链接跳转、Activity `ON_STOP` 切后台）：
   - 离开前先同步尝试 flush 保存一次（C3）；成功则直接离开；
   - 若仍失败，**阻断离开**并弹出 M3 确认对话框，提供且仅提供三个明确选项：「重试保存」「放弃修改」「留在此处」；
   - 选「留在此处」保留全部内存编辑与未保存态；选「放弃修改」才丢弃并完成原定跳转/关闭；选「重试保存」再次尝试保存，成功即放行离开，失败则继续阻断。
   - 切后台（`ON_STOP`）时执行一次 `NonCancellable` 静默保存尝试；失败则保留内存草稿、暂停退避定时器，回到前台后立即重试一次并继续按 C1 退避（C3）。
   - 导出 PNG / `.charkleboard`（`MoodboardStudioScreen.kt:834-891`）前调用 `saveLatestForExport` 失败时，不得清空待保存态，且需明确提示保存失败并保留草稿。

---

### R2 素材库打不开时不接受临时写入（遵循决策 D1）

**现状问题（已核实）**：

| 位置 | 现状缺陷 |
| :--- | :--- |
| `android/app/src/main/java/com/charkle/android/CharkleApplication.kt:29`, `:42-59` | `engineDeferred = appScope.async(Dispatchers.IO) { ... AndroidEngineHandle.openWithPlatformBridges(...) }` 是一次性 `Deferred`，打开失败后会永久缓存异常，无法重试重新打开 |
| `android/app/src/main/java/com/charkle/android/core/CharkleRepository.kt:33-78` | 仅持有不可变的 `engineDeferred`，且只在构造时 `init` 订阅一次 `AndroidEngineEventListener`，重试打开后无法自动重新建立事件流 |
| `android/app/src/main/java/com/charkle/android/store/CharkleAppStore.kt:625`, `:794-808` | `bootstrapped.compareAndSet(false, true)` 使 `bootstrap()` 不可重试；且在 `awaitReady()` 之前就置 `isBootstrapped = true`；失败后仅弹一次包含原始异常的 toast，随后渲染空主界面，允许用户继续尝试写入 |
| `android/app/src/main/java/com/charkle/android/store/CharkleAppStore.kt:1800-1811` | `onAppResumed()` 仅检查 `bootstrapped.get()`，打开失败后回到前台仍可能触发 `syncQuietlyIfReady` |
| `android/app/src/main/java/com/charkle/android/ui/shell/AdaptiveRootShell.kt:237-306` | 未区分引擎就绪/加载/打开失败状态，失败时仍展示主工作区，且会消费来自外部 Intent 的 `pendingOpenCapture` 与 `pendingOpenAssetId` |
| `android/app/src/main/java/com/charkle/android/ui/capture/ShareReceiveActivity.kt:161-164`, `:616-690` | 仅调用 `store.bootstrap()`，未校验库打开状态即允许用户点击「存入素材库」触发写入 |
| `android/app/src/main/java/com/charkle/android/system/QuickCaptureTileService.kt:47-67` | 通过 `ACTION_QUICK_CAPTURE` 拉起 `MainActivity` 并设置 `pendingOpenCapture`，未受库打开状态阻断 |
| `android/app/src/main/java/com/charkle/android/system/InspirationGlanceWidget.kt:97-147` | 直接访问 `app.repository.fetchAssets`，打开失败时 `runCatching.getOrNull()` 伪装成空库并显示「暂无素材，点按进入收藏」 |
| `android/app/src/main/java/com/charkle/android/system/CharkleSyncWorker.kt:46-68` | 周期后台同步直接调用 `syncConfig` / `syncScheduled`，本地库打不开时仍重复执行 `Result.retry()` |
| `android/app/src/main/java/com/charkle/android/OAuthRedirectActivity.kt:16-25` 与 `MainActivity.kt:116-119` | OAuth 回调透传给 `store.handleOAuthRedirectUri(uri)`，库未打开时缺少门禁 |

**功能要求**：

1. **可重试的引擎生命周期**：改造 `CharkleApplication` 与 `CharkleRepository` 的引擎持有方式，支持在打开失败后真正重新调用 `AndroidEngineHandle.openWithPlatformBridges(...)`，成功打开后重新订阅 `AndroidEngineEventListener`；同时维护明确的库打开状态机（`Opening` / `Ready` / `Failed(reason, libraryPath, detail)`）。
2. **阻断式 M3 恢复页（遵循 D1 / D5 / C6）**：当素材库无法打开时，`AdaptiveRootShell` 必须拦截在最外层（不渲染主工作区、不弹采集/详情/同步等任何业务弹窗），展示原生 M3 阻断式恢复页，严格遵守 C6 文案规范与 D5 按钮集合：
   - 标题：`无法打开素材库`；
   - 正文：平实中文失败原因（不含底层异常堆栈）；底层错误放入可展开的「技术详情」；
   - 素材库位置：以等宽字体只读展示 `File(filesDir, "Charkle").absolutePath`；
   - 操作按钮（仅此三项）：「重试」「复制路径与错误信息」「退出」（`activity.finishAffinity()` 退回桌面）；不提供其他位置打开动作，也不提供导出数据库备份；
   - 重试期间显示加载态并防止并发重复打开；问题排除后点「重试」成功即正常进入主界面并完成首屏加载。
3. **封堵全部非主界面写入入口**：
   - `CharkleAppStore` 暴露显式守卫（仅 `LibraryOpenState.Ready` 允许触发写入与同步），`onAppResumed()` / `syncQuietlyIfReady()` / `syncNow()` / `handleOAuthRedirectUri()` / 采集与编辑方法在非 `Ready` 态直接拒绝写入。
   - `ShareReceiveActivity`：若库未就绪，等待打开或直接展示「本地素材库无法打开，暂不可存入」提示，禁用「存入素材库」并提供「重试」与「关闭」。
   - `QuickCaptureTileService`：点击拉起 `MainActivity` 时，若库未就绪，`AdaptiveRootShell` 仍只展示恢复页，不消费或延迟/忽略采集弹窗，绝不进入采集写入流。
   - `InspirationGlanceWidget`：库打不开时不写入任何状态，也不伪装为「暂无素材」，改为展示不可用提示（「素材库暂时无法打开，点按查看」），点击后进入 `MainActivity` 恢复页。
   - `CharkleSyncWorker`：执行前检查库打开状态；若库无法打开，立即中止本次同步，严禁尝试任何同步写入或无意义重试循环。
4. **兼容独立任务 `12-03-first-run-quickstart-remove-sample-seed`**：`CharkleAppStore.kt:802` 的 `repository.seedSampleLibraryIfEmpty()` 归属独立任务移除；本任务重构 `bootstrap()` 时保持引擎打开状态机与示例种子调用解耦，不新增对示例种子的依赖，也不越权改动该任务范围。

---

### R4 「彻底删除」接入 Rust 核心回收站守卫（遵循决策 D3）

**现状问题（已核实）**：

| 位置 | 现状缺陷 |
| :--- | :--- |
| `windows/crates/charkle-core/src/db/library_db.rs:3533-3553` 与 `windows/crates/charkle-core/src/engine.rs:2701-2741` | Rust 核心层 `permanently_delete_assets` 未校验 `is_trashed == true`，直接删除任意传入 ID 且返回 `CoreResult<()>`（由兄弟任务 `12-03-windows-data-safety` 负责改造） |
| `android/rust/charkle-android-ffi/src/lib.rs:601-608` | `permanently_delete_assets(&self, asset_ids: Vec<String>) -> Result<(), CharkleFfiError>` 无返回计数 |
| `android/app/src/main/java/com/charkle/android/core/CharkleRepository.kt:363-365` | `permanentlyDeleteAssets(assetIds: List<String>)` 返回 `Unit` |
| `android/app/src/main/java/com/charkle/android/store/CharkleAppStore.kt:2562-2575` | 无论实际删除多少项，均按传入列表长度 `assetIds.size` 播报 `"已彻底删除 ${assetIds.size} 项素材"` |
| `android/app/src/main/java/com/charkle/android/ui/shell/AdaptiveRootShell.kt:1364-1389`（`:1380`）与 `MasonryGalleryScreen.kt:358-364`, `:775-799`（`:792`） | 多选彻底删除与回收站横幅「清空」均调用 `store.permanentlyDeleteAssets(...)`，需基于核心返回的真实删除/跳过数呈现反馈，同时在 UI 入口加纵深防御（仅在 `LibraryScope.Trash` 且数据与当前视图一致时允许提交） |

**功能要求**：

1. **FFI 桥接接入（遵循 C4 与 Windows 设计 §3）**：消费 `windows/crates/charkle-core` 定稿的受守卫接口 `engine.permanently_delete_assets(&ids) -> CoreResult<PermanentDeleteResult>`（返回 `PermanentDeleteResult { deleted_ids, deleted_count, skipped_non_trashed_ids, skipped_non_trashed_count, not_found_count }`），在 `android/rust/charkle-android-ffi/src/lib.rs` 映射为 UniFFI Record `PermanentDeleteResultDto`（透传 `deleted_count`、`skipped_non_trashed_count`、`not_found_count` 及聚合字段 `skipped_count = skipped_non_trashed_count + not_found_count`），严禁修改 `windows/Cargo.toml` 的 workspace 成员列表。
2. **重新生成 UniFFI Kotlin 绑定**：通过 `android/scripts/build-rust-android.sh` 重新编译 `.so` 与 `android/app/src/main/java/uniffi/**` 绑定。
3. **Store 与 UI 真实结果反馈（遵循 C5）**：`CharkleRepository.permanentlyDeleteAssets` 返回结构化 `PermanentDeleteOutcome`；`CharkleAppStore.permanentlyDeleteAssets` 严格按 C5 文案播报提示：
   - 全部成功：「已彻底删除 N 项素材」
   - 部分跳过：「已彻底删除 N 项素材，M 项已不在回收站，未删除」
   - 全部跳过（`AppToastTone.Warning`）：「所选素材已不在回收站，未删除」
   同时在 `MasonryGalleryScreen.kt:775-799` 与 `AdaptiveRootShell.kt:1364-1389` 补充视图一致性与 `isTrashed` 过滤纵深防御。

---

## 3. Acceptance Criteria（映射到父任务 AC ID）

| 子任务 AC | 对应父任务 AC | 验收标准 |
| :--- | :--- | :--- |
| A-AC1 | AC1（R1） | 注入一次情绪板保存失败后，画布保留最新编辑且不被旧版覆盖；画布顶栏持续显示 M3「未保存」状态；退避自动重试按 `3s → 6s → 12s → 30s` 封顶执行、后台暂停、回前台立即重试一次且自动重试失败不重复弹 toast；手动或自动重试成功后状态消失，重启应用后内容为最新编辑；纯视口平移/缩放不触发「未保存」或离开确认。 |
| A-AC2 | AC1b（R1） | 保存持续失败时，从任一离开路径（顶栏返回、系统返回 / Predictive Back、在素材库中定位、切至其他情绪板、搜索/Quick Jump/下载失败项定位跳转、深度链接切走）离开画布，均先尝试保存并在失败后阻断离开，弹出「重试保存 / 放弃修改 / 留在此处」对话框；选「留在此处」不丢任何编辑，选「放弃修改」才丢弃并完成离开；`ON_STOP` 切后台时执行一次 `NonCancellable` 静默保存，失败保留内存草稿并在回前台继续重试。 |
| A-AC3 | AC2（R1） | Android 情绪板首次保存失败时有明确可见的错误提示与常驻未保存状态（不再静默返回 `null`）。 |
| A-AC4 | AC3（R2） | 当本地素材库无法打开（如 `Library.sqlite3` 损坏、目录只读或被占用导致打开失败）时，Android 显示阻断式 M3 恢复页（标题「无法打开素材库」、平实中文原因、可展开「技术详情」、等宽只读路径，按钮仅为「重试」「复制路径与错误信息」「退出」），不渲染主工作区，不静默回退空库；「退出」调用 `activity.finishAffinity()`；问题排除后点击「重试」可真正重新打开引擎并进入正常主界面。同时验证 `ShareReceiveActivity`、`QuickCaptureTileService`、`InspirationGlanceWidget`、`CharkleSyncWorker` 在库未打开时均不能写入。 |
| A-AC5 | AC6（R4） | `android/rust/charkle-android-ffi` 新增单测验证：对未在回收站的素材调用 FFI `permanently_delete_assets`，素材保留且返回真实 `deleted_count = 0`、`skipped_non_trashed_count = 1`、`skipped_count = 1`；对已在回收站的素材可正常彻底删除；Kotlin 层单测验证 Store 严格按 C5 文案基于真实计数播报，不再使用 `assetIds.size`。 |
| A-AC6 | AC8（回归） | 跑通 `cargo test --manifest-path android/rust/charkle-android-ffi/Cargo.toml` 与 `(cd android && ./gradlew :app:testDebugUnitTest --no-configuration-cache)` 全绿，且变更后经 `./android/scripts/verify-android.sh`（含重新生成 UniFFI 绑定与 Debug APK 打包）通过。 |

---

## 4. 依赖与并行协作边界

### 4.1 对 Windows 子任务的强依赖（R4）

- 兄弟任务：[`.trellis/tasks/12-03-windows-data-safety/design.md`](../12-03-windows-data-safety/design.md)（§3 已定稿 Rust 核心守卫契约）。
- **依赖内容**：R4 的 Rust 核心守卫位于共享 crate `windows/crates/charkle-core`（由 Windows 子任务实现：`PermanentDeleteResult { deleted_ids, deleted_count, skipped_non_trashed_ids, skipped_non_trashed_count, not_found_count }` 与受守卫的 `engine.permanently_delete_assets(&ids) -> CoreResult<PermanentDeleteResult>`；去重路径走私有 `permanently_delete_assets_for_dedup`）。
- **合入顺序（强约束）**：
  - **R1 与 R2** 完全位于 `android/` 内部，**无上游阻塞**，可立即先行实现、验证并合入。
  - **R4 接入**须在 **`12-03-windows-data-safety` 的 Rust 核心守卫合入后**再合入（详见 `design.md` §4 的精确映射契约）。

### 4.2 与其他并行任务的协调

- **与 `.trellis/tasks/11-30-android-m3-native-ux-redesign/`**：避免视觉与导航体系回退。所有新增恢复页、未保存状态胶囊与离开确认弹窗均复用 `CharkleM3Theme` / `M3Radii` / `M3Motion` / `MaterialTheme.colorScheme`，严禁中点分隔符和紫罗兰色相，不改动 4 栏底部导航结构。
- **与 `.trellis/tasks/12-03-first-run-quickstart-remove-sample-seed/`**：该任务负责移除 `CharkleAppStore.kt:802` 的 `seedSampleLibraryIfEmpty()`。本任务重构 `bootstrap()` 时仅将 `seedSampleLibraryIfEmpty()` 保留在 `Ready` 态之后的独立可选步骤中，保证零合并冲突。

---

## 5. Out of Scope

- macOS / iOS / Windows / Web 端代码修改（`windows/crates/charkle-core` 内的 R4 核心改造归属 `12-03-windows-data-safety`，本任务仅消费其导出 API）。
- R3（iOS 系统分享暂存队列，父级 PRD 已确认 Android `ShareReceiveActivity` 直接读 content URI 不删原件，不涉及）。
- 情绪板跨板后台草稿池或离线本地草稿文件持久化（决策 D2 明确不做）。
- 恢复页的数据库备份导出或其他文件管理器打开入口（决策 D5 明确不做）。
- 移除 `seedSampleLibraryIfEmpty` 与首次启动上手引导（归属 `12-03-first-run-quickstart-remove-sample-seed`）。
- 父任务 Out of Scope 中列出的 P1 / P2 事项（画廊读取失败空状态伪装、Predictive Back 手势预览动画改造、折叠屏铰链适配等）。

---

## 6. 已定决策

以下决策已由父级 PRD（D1–D3、D5 与跨端统一契约 C1–C6）最终拍板，本任务无未决开放问题：

1. **恢复页动作与退出行为（D5）**：Android 恢复页仅提供 **「重试」「复制路径与错误信息」「退出」** 三个动作，不提供其他打开所在位置入口，也不提供导出数据库备份；其中 **「退出」** 执行 `activity.finishAffinity()` 退回桌面（不强杀进程，依赖可重试引擎状态机在下次打开时自动重试）。
2. **恢复页文案规范（C6）**：标题固定为 **「无法打开素材库」**；正文为平实中文原因；底层错误放入可展开的 **「技术详情」**；路径以等宽字体只读展示。
3. **彻底删除跳过项 Toast 文案（C5）**：严格执行跨端统一文案：
   - 全部成功：`已彻底删除 N 项素材`
   - 部分跳过：`已彻底删除 N 项素材，M 项已不在回收站，未删除`
   - 全部跳过（`AppToastTone.Warning`）：`所选素材已不在回收站，未删除`
4. **情绪板切后台 `ON_STOP` 策略（C3）**：`ON_STOP` 时执行一次 `NonCancellable` 静默保存尝试；成功则清除未保存态，失败则将最新草稿保留在内存中并暂停后台退避定时器，待回到前台时立即重试一次并继续退避重试（C1 + C3）。
5. **情绪板自动重试与视口规则（C1 / C2）**：自动重试退避严格为 **`3s → 6s → 12s → 30s`**（30s 封顶），后台暂停、回前台立即重试一次、自动重试失败不重复弹 toast；纯视口平移/缩放变化不置「未保存」也不阻断离开。
6. **R4 共享核心契约与合入顺序（D3 / C4）**：消费 Windows 子任务定稿的 `engine.permanently_delete_assets(&ids) -> CoreResult<PermanentDeleteResult>`（`{ deleted_ids, deleted_count, skipped_non_trashed_ids, skipped_non_trashed_count, not_found_count }`），在 FFI 层映射 `skipped_count = skipped_non_trashed_count + not_found_count`；**Windows 核心守卫先合入，Android R4 接入随后合入**。

---

## 7. 跨端契约对照

| 契约 / 决策 | 跨端要求摘要 | `design.md` 实现位置 |
| :--- | :--- | :--- |
| **C1** | 情绪板自动重试 `3s → 6s → 12s → 30s` 封顶；后台暂停、回前台立即重试一次；自动重试失败不重复弹 toast；手动「重试」立即执行 | `design.md` §2.2（`MoodboardSaveCoordinator` 退避序列、前后台暂停/恢复钩子与静默刷新）、§2.4（顶栏常驻胶囊） |
| **C2** | 仅改变视口（平移、缩放）的保存失败不触发「未保存」或离开确认，保持静默 | `design.md` §2.2「视口不算内容不变量」（锚点 `MoodboardStudioScreen.kt:336-338`、`:1015-1027`） |
| **C3** | 离开前先同步尝试保存一次，失败才弹 D2 确认；Android `ON_STOP` 执行一次 `NonCancellable` 静默保存，失败保留内存草稿待回前台重试 | `design.md` §2.3（`requestLeave` 协议 + 全离开路径表 #1–#10 的 `ON_STOP` 生命周期处理） |
| **C4** | Rust 返回 `PermanentDeleteResult { deleted_ids, deleted_count, skipped_non_trashed_ids, skipped_non_trashed_count, not_found_count }`，仅清理实际删除项 | `design.md` §4.1（引用 Windows §3 核心契约与合入顺序）、§4.2（`PermanentDeleteResultDto` 映射） |
| **C5** | 彻底删除三段统一提示文案（全部成功 / 部分跳过 / 全部跳过 warning） | `design.md` §4.3（`formatPermanentDeleteToast` 精确文案与 `AppToastTone`） |
| **C6** | 恢复页标题「无法打开素材库」、平实中文原因、可展开「技术详情」、等宽只读路径 | `design.md` §3.3（`LibraryRecoveryScreen` 视觉与文案结构） |
| **D5** | Android 恢复页仅提供「重试」「复制路径与错误信息」「退出」（`activity.finishAffinity()`），无其他位置操作或数据库导出 | `design.md` §3.3（`LibraryRecoveryScreen` 底部三按钮与剪贴板/退出行为） |
