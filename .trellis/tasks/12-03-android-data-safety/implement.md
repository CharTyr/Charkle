# Implementation Plan: Android 数据安全与失败状态打磨（R1 / R2 / R4 接入）

> **前置条件与合入顺序**：
> 1. 所有产品决策（D1–D3、D5 与跨端统一契约 C1–C6）均已锁定在 `prd.md` §6–§7，可直接按本计划实施。
> 2. **合入顺序**：Phase 1（R2 引擎会话与恢复页）和 Phase 2（R1 情绪板保存与离开守卫）完全位于 `android/` 内部、无上游阻塞，可立即先行实现并合入；Phase 3（R4 FFI 接入与绑定重新生成）须在兄弟任务 `.trellis/tasks/12-03-windows-data-safety` 的 Rust 核心守卫合入 `windows/crates/charkle-core` 后再合入。

---

## 1. 分阶段执行清单

### Phase 1：R2 可重试引擎会话、阻断式 M3 恢复页与全入口写保护

- [ ] **Step 1.1：引入 `LibraryEngineSession` 与错误分类器**
  - 新增 `android/app/src/main/java/com/charkle/android/core/LibraryEngineSession.kt`：定义 `LibraryOpenState`（`Idle / Opening / Ready / Failed`）、`LibraryNotOpenException`、`LibraryEngineOpener<T>`、`LibraryEngineSession<T>`（`Mutex` 防并发重入、`forceRetry` 重新打开、成功后回调 `onOpened`）及中文错误归类函数 `classifyLibraryOpenError`。
- [ ] **Step 1.2：改造 `CharkleApplication` 与 `CharkleRepository`**
  - 修改 `android/app/src/main/java/com/charkle/android/CharkleApplication.kt:29-59`：用 `LibraryEngineSession<AndroidEngineHandle>` 替换一次性 `engineDeferred`，记录 `libraryRootPath = libraryRoot.absolutePath`，启动时异步触发初次 `ensureOpen(forceRetry = false)`。
  - 修改 `android/app/src/main/java/com/charkle/android/core/CharkleRepository.kt:33-85`：接收 `LibraryEngineSession`（保留 `constructor(engine: AndroidEngineHandle)` 兼容单测），暴露 `openState` / `libraryRootPath` / `isReady` / `ensureOpen(forceRetry)`，在 `onOpened` 中自动重新订阅 `AndroidEngineEventListener`。
- [ ] **Step 1.3：改造 `CharkleAppStore` 初始化与全写入门禁**
  - 修改 `android/app/src/main/java/com/charkle/android/store/CharkleAppStore.kt`：
    - 在 `CharkleUiState`（`:174-235`）新增 `libraryOpenState` 与 `libraryRootPath`，并订阅 `repository.openState`。
    - 重构 `bootstrap()`（`:794-826`）并新增 `retryBootstrap()`：移除锁死重试的 `bootstrapped.compareAndSet(false, true)`，改为 `bootstrapMutex` + 状态校验；仅在 `ensureOpen` 成功后才置 `isBootstrapped = true` 并执行后续加载；保持 `seedSampleLibraryIfEmpty()`（`:802`）为独立无耦合语句以兼容 `12-03-first-run-quickstart-remove-sample-seed`。
    - 在 `onAppResumed()`（`:1800`）、`syncQuietlyIfReady()`（`:3611`）、`syncNow()`（`:3637`）、`handleOAuthRedirectUri()`（`:1890`）、`ingestContentUris()`（`:2951`）、`ingestWebUrl()`（`:2606`）、`ingestTextNote()`（`:3139`）、`requestLocalFileImport()`（`:2667`）等入口增加 `isLibraryReady()` 写门禁。
- [ ] **Step 1.4：实现阻断式 M3 恢复页并挂载于 `AdaptiveRootShell` 最外层**
  - 新增 `android/app/src/main/java/com/charkle/android/ui/shell/LibraryRecoveryScreen.kt`：按 M3 Expressive、C6 与 D5 规范实现 `LibraryOpeningScreen` 与 `LibraryRecoveryScreen`：标题固定「无法打开素材库」、正文为平实中文原因、底层错误放入可展开「技术详情」、路径以等宽字体只读展示；底部仅提供三按钮「重试」「复制路径与错误信息」「退出」（`activity.finishAffinity()`），不提供其他位置入口或数据库备份导出。
  - 修改 `android/app/src/main/java/com/charkle/android/ui/shell/AdaptiveRootShell.kt:234-345`：在 `CharkleM3Theme` 最外层根据 `state.libraryOpenState` 分流，仅 `Ready` 分支渲染主工作区并挂载 `pendingOpenCapture` / `pendingOpenAssetId` 消费逻辑。
- [ ] **Step 1.5：封堵系统与后台入口**
  - 修改 `android/app/src/main/java/com/charkle/android/ui/capture/ShareReceiveActivity.kt:161-708`：监听 `state.libraryOpenState`，非 `Ready` 态禁用「存入素材库」并展示失败原因 +「重试打开」/「关闭」。
  - 核查 `android/app/src/main/java/com/charkle/android/system/QuickCaptureTileService.kt` 与 `MainActivity.kt:89-135`：确保未就绪时点击磁贴拉起 `MainActivity` 停留在恢复页，不弹出采集面板。
  - 修改 `android/app/src/main/java/com/charkle/android/system/InspirationGlanceWidget.kt:97-192`：先校验库打开态，失败时显示「素材库暂时无法打开 / 点按打开以重试」而非「暂无素材」。
  - 修改 `android/app/src/main/java/com/charkle/android/system/CharkleSyncWorker.kt:24-68`：在 `doWork()` 开头校验 `ensureOpen`，失败即返回 `Result.failure()`，并让 `shouldRetrySyncError` 识别 `LibraryNotOpenException` 返回 `false`。

### Phase 2：R1 情绪板保存状态机、常驻「未保存」与全离开路径阻断确认

- [ ] **Step 2.1：透传 `saveMoodboard` 错误结果与外部离开拦截器**
  - 修改 `android/app/src/main/java/com/charkle/android/store/CharkleAppStore.kt:1091-1095`：`saveMoodboard` 返回 `Result<MoodboardDocumentDto>`，不再静默 `.getOrNull()`。
  - 在 `CharkleAppStore` 中新增轻量离开守卫注册机制（`registerActiveMoodboardLeaveGuard` / `requestLeaveMoodboardThen`），统一接入 `openMoodboard`（`:1019`）、`requestOpenAssetFromIntent`（`:1007`）、`selectFailedAssetsInGallery`（`:1379`, `:1398`），防止外部导航绕过情绪板确认框直接清空 `activeMoodboardId`。
- [ ] **Step 2.2：实现纯 Kotlin `MoodboardSaveCoordinator`**
  - 新增 `android/app/src/main/java/com/charkle/android/ui/moodboard/MoodboardSaveCoordinator.kt`：实现 `editRevision / savedRevision` 单调追踪、`Mutex` 串行落盘、失败保留 `latestDraft`、严格按 C1 的退避自动重试（`3s → 6s → 12s → 30s` 封顶、后台暂停、回前台立即重试一次、自动重试失败不重复弹 toast）、C2 纯视口变化不标脏、`flushNow()`、`discardUnsaved()`、`onAppBackgrounded()` / `onAppForegrounded()` 及 `requestLeave(action)` 状态流转。
- [ ] **Step 2.3：改造 `MoodboardStudioScreen` 与 `AdaptiveRootShell` 离开路径**
  - 修改 `android/app/src/main/java/com/charkle/android/ui/moodboard/MoodboardStudioScreen.kt:336-338`, `:367-466`, `:714-764`, `:834-891`, `:1015-1027`, `:1224-1226`：
    - 用 `MoodboardSaveCoordinator` 替换原 `pendingUnsavedDoc` / `saveDebounceJob` / `closeWithFlush` / `revealWithFlush` / `saveLatestForExport`，保持纯视口平移/缩放不触发 `markEdited`（C2）。
    - 在顶栏右侧挂载常驻 M3「未保存」胶囊（含点击立即重试与加载态）；仅首次进入 `SaveFailed` 时弹出一次可见错误提示，后续自动重试失败不重复弹 toast（C1）。
    - 弹出 D2 阻断确认对话框（「重试保存」「放弃修改」「留在此处」），绑定 `BackHandler`、顶栏返回、`revealWithFlush` 与外部拦截回调。
    - 挂载 `LifecycleEventEffect(Lifecycle.Event.ON_STOP)` 触发一次 `NonCancellable` 静默保存尝试并暂停退避（失败保留内存草稿），挂载 `ON_START` 在回到前台时若仍为 `SaveFailed` 立即重试一次（C1 / C3）。
  - 修改 `android/app/src/main/java/com/charkle/android/ui/shell/AdaptiveRootShell.kt:333-338`, `:812-822`, `:1004-1007`, `:1076-1086`, `:1113-1116`：所有会关闭或切换当前情绪板的入口改走 `store.requestLeaveMoodboardThen { ... }`。

### Phase 3：R4 接入 Rust 核心回收站守卫与 UniFFI 重新生成（须在 Windows 核心守卫合入后执行）

- [ ] **Step 3.1：确认 `charkle-core` 守卫 API 已合入**
  - 核对 `.trellis/tasks/12-03-windows-data-safety`（`design.md` §3）在 `windows/crates/charkle-types/src/models/core.rs` 与 `windows/crates/charkle-core/src/engine.rs:2701-2741` 中合入的 `PermanentDeleteResult { deleted_ids, deleted_count, skipped_non_trashed_ids, skipped_non_trashed_count, not_found_count }` 与 `engine.permanently_delete_assets(&ids) -> CoreResult<PermanentDeleteResult>`。
- [ ] **Step 3.2：更新 `charkle-android-ffi` 并补充 Rust FFI 单测**
  - 修改 `android/rust/charkle-android-ffi/src/lib.rs:601-608`：新增 `#[derive(Debug, Clone, uniffi::Record)] pub struct PermanentDeleteResultDto { pub deleted_count: u32, pub skipped_non_trashed_count: u32, pub not_found_count: u32, pub skipped_count: u32 }`（其中 `skipped_count = skipped_non_trashed_count + not_found_count`），更新 `permanently_delete_assets` 调用 `self.engine.permanently_delete_assets(&ids)?` 并映射返回该 DTO。
  - 在 `android/rust/charkle-android-ffi/src/lib.rs:4108+` 新增 R4 跳过非回收站项/不存在项计数校验及 R2 损坏数据库打开失败后可重开单测。
  - 确认未改动 `windows/Cargo.toml`。
- [ ] **Step 3.3：交叉编译 `.so` 并重新生成 UniFFI Kotlin 绑定**
  - 运行 `./android/scripts/build-rust-android.sh`（内部执行 `cargo ndk ... build --locked` 与 `cargo run --locked --bin uniffi-bindgen -- generate --library ... --language kotlin --no-format --out-dir android/app/src/main/java`）。
- [ ] **Step 3.4：更新 Kotlin Repository / Store / UI 真实删除计数与纵深防御**
  - 修改 `android/app/src/main/java/com/charkle/android/core/CharkleRepository.kt:363-365` 返回 `PermanentDeleteOutcome(deletedCount, skippedNonTrashedCount, notFoundCount, skippedCount)`。
  - 修改 `android/app/src/main/java/com/charkle/android/store/CharkleAppStore.kt:2562-2575` 使用 `formatPermanentDeleteToast(outcome)` 严格按 C5 文案播报：全部成功「已彻底删除 N 项素材」、部分跳过「已彻底删除 N 项素材，M 项已不在回收站，未删除」、全部跳过（`Warning`）「所选素材已不在回收站，未删除」。
  - 修改 `android/app/src/main/java/com/charkle/android/ui/shell/AdaptiveRootShell.kt:1364-1389` 与 `android/app/src/main/java/com/charkle/android/ui/gallery/MasonryGalleryScreen.kt:358-364`, `:775-799` 增加 `loadedAssetsScope == LibraryScope.Trash && !state.isLoading` 门禁与 `isTrashed` 过滤。

### Phase 4：Kotlin 单测与全量验证

- [ ] **Step 4.1：补充 Kotlin 单元测试**
  - 新增 `android/app/src/test/java/com/charkle/android/AndroidDataSafetyTest.kt`，覆盖 `MoodboardSaveCoordinator`（含 C1 `3s→6s→12s→30s` 退避与前后台暂停/恢复、C2 视口不标脏、C3 `ON_STOP` 静默尝试）、`LibraryEngineSession`、`shouldRetrySyncError`、`formatPermanentDeleteToast`（C5 三段精确文案）。
- [ ] **Step 4.2：运行全量验证与纯度审计**
  - 按下方第 2 节命令跑通 Rust FFI 单测、UniFFI 重生成、Kotlin 单元测试、Debug APK 构建与文案/仓库纯度检查。

---

## 2. 验证命令（来源于 `android/README.md` 与 `android/scripts/`）

所有命令从仓库根目录执行：

```bash
# 1. Rust FFI crate 单元测试（工作区独立，不触碰 windows/Cargo.toml）
cargo test --manifest-path android/rust/charkle-android-ffi/Cargo.toml

# 2. 交叉编译 Rust .so 并重新生成 UniFFI Kotlin 绑定（修改 FFI 签名后必跑）
#    默认构建 android/gradle/native-abis.txt 中的全部 ABI（arm64-v8a / x86_64）；
#    本地单架构调试可设 CHARKLE_ANDROID_ABIS=arm64-v8a，且 Gradle 需使用相同环境变量。
./android/scripts/build-rust-android.sh

# 3. 仅跑 Kotlin JVM 单元测试（快速迭代 R1 / R2 纯 Kotlin 逻辑）
(cd android && ./gradlew :app:testDebugUnitTest --no-configuration-cache)

# 4. Android 完整开发验证门禁（Rust 单测 + .so 与 UniFFI 绑定 + Debug APK + Kotlin 单测）
./android/scripts/verify-android.sh

# 5. 纯度审计（零中点分隔符、零个人绝对路径、确认未误改 windows/Cargo.toml）
grep -rn $'\xc2\xb7' android/app/src/main/java/com/charkle/android/ui/shell/LibraryRecoveryScreen.kt android/app/src/main/java/com/charkle/android/ui/moodboard/MoodboardStudioScreen.kt android/app/src/main/java/com/charkle/android/ui/moodboard/MoodboardSaveCoordinator.kt 2>/dev/null || true
git diff --stat windows/Cargo.toml
```

---

## 3. 高风险文件与回滚点

### 高风险文件

| 文件 | 风险说明 | 防护措施 |
| :--- | :--- | :--- |
| `android/app/src/main/java/com/charkle/android/store/CharkleAppStore.kt`（3973 行） | 集中持有全部主状态、同步、OAuth、导入与多选逻辑；与 `11-30-android-m3-native-ux-redesign`、`12-03-first-run-quickstart-remove-sample-seed` 有交集 | 增量小范围改动，不改既有 `CharkleCoreHardeningTest` 依赖的顶层纯函数签名；将新状态机抽离至独立文件 `LibraryEngineSession.kt` 与 `MoodboardSaveCoordinator.kt` |
| `android/app/src/main/java/com/charkle/android/ui/moodboard/MoodboardStudioScreen.kt`（2929 行） | 手势密集（拖拽/缩放/墨水/连线）且包含 PNG / `.charkleboard` 导出流程 | 仅替换持久化与离开编排层，不改画布手势识别与渲染几何 |
| `android/app/src/main/java/com/charkle/android/ui/shell/AdaptiveRootShell.kt`（2060 行） | 承载手机/平板双形态壳层、多套 `BackHandler` 与全屏浮层叠放次序 | 恢复页分流放在 `CharkleM3Theme` 最外层，避免局部条件漏掉底部导航、下载浮层或弹窗 |
| `android/rust/charkle-android-ffi/src/lib.rs`（5226 行）与生成产物 `android/app/src/main/java/uniffi/**` | 修改 FFI 返回类型必须同步重新生成 UniFFI 绑定与 `.so`，否则运行时会因接口哈希/ABI 不匹配触发 `UniffiContractVersionException` 或崩溃 | 任何 `lib.rs` 导出签名修改后必须立刻运行 `./android/scripts/build-rust-android.sh` 并通过 `./android/scripts/verify-android.sh` |

### 建议回滚点（本地分段验证节点）

1. **检查点 1（R2 完成）**：`LibraryEngineSession` + `LibraryRecoveryScreen` + 4 个系统入口写保护完成，跑通 `:app:testDebugUnitTest`（此时尚未改动 Rust FFI 签名，无 `.so` / UniFFI 绑定变动，回滚面最小）。
2. **检查点 2（R1 完成）**：`MoodboardSaveCoordinator` + `MoodboardStudioScreen` + `AdaptiveRootShell` 离开守卫完成，跑通 `:app:testDebugUnitTest` 与手工验证全部离开路径。
3. **检查点 3（R4 接入完成）**：Windows 子任务核心守卫合入后，更新 `charkle-android-ffi`、重生成 UniFFI 绑定、更新 Kotlin 调用点并跑通 `./android/scripts/verify-android.sh`。
