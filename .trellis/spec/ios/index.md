# Charkle iOS / iPadOS 工程契约（SwiftUI + UIKit + 共享 `CharkleCore`）

> **适用范围**：`ios/CharkleMobile/`（App）与 `ios/CharkleShareExtension/`（分享扩展）。
> **前置必读**：[`ios/README.md`](../../../ios/README.md)、[`DESIGN.md`](../../../DESIGN.md)、[`backend/index.md`](../backend/index.md)（共享 `CharkleCore`）、[`cross-platform/index.md`](../cross-platform/index.md)。
> **基线**：iOS / iPadOS `v1.6.1`（Build 15），iOS 18+，Swift 6，`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`。

---

## 1. 工程与构建约定

### 1.1 新源文件必须显式登记到 `project.pbxproj`

`ios/CharkleMobile.xcodeproj` 不使用文件夹同步，新建的 `.swift` 文件不会自动参与编译。每个新文件要在 `project.pbxproj` 中补齐 4 处：

| 区段 | 内容 |
| :--- | :--- |
| `PBXBuildFile` | `<id> /* Name.swift in Sources */ = {isa = PBXBuildFile; fileRef = <ref> /* Name.swift */; };` |
| `PBXFileReference` | `<ref> /* Name.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Name.swift; sourceTree = "<group>"; };` |
| `PBXGroup` | 加入对应分组（`Stores` / `Views` / `DesignSystem`）的 `children` |
| `PBXSourcesBuildPhase` | 加入 `CharkleMobile` 目标的 `files` |

> **Warning**：路径含 `+`（如 `MobileAppStore+AITagging.swift`）时 `path` 必须加引号：`path = "MobileAppStore+AITagging.swift";`。不加引号会让整个工程无法打开。

源码契约测试用 `project.contains("/* Name.swift in Sources */")` 断言登记（见 `MobileLibraryOutcomesFilterSortTests`、`MobileJevClosedSetTaggingSourceTests`）。

### 1.2 Swift 6 与命名冲突

- 默认 `MainActor` 隔离：Store、View 和辅助类都在主线程上；`UIApplication.beginBackgroundTask` 的过期回调在主线程同步调用，可以直接调用 Store。
- Foundation 也定义了 `SortOrder`。同时 `import Foundation` 与 `CharkleCore` 的 iOS 文件一律写 `CharkleCore.SortOrder`。不要用全局 `sed` 替换（会把 `setSortOrder` 之类的标识符改坏），逐处精确替换。

### 1.3 版本号

升版时 6 处必须一致（`MobileVersionConsistencyTests` 守卫）：`project.pbxproj` 4 组配置的 `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`、`ios/CharkleMobile/Info.plist`、`ios/CharkleShareExtension/Info.plist`、`MobileSettingsView` 的 `?? "x.y.z"` / `?? "build"` 回退值、`ios/README.md` 标题。改 Plist 用文本精确替换，不要用 `PlistBuddy`（它会重排整个文件）。

### 1.4 iCloud 冲突副本

仓库位于 iCloud 同步目录。切分支或变基会大量重写文件，容易生成 `Name 2.swift` 副本并导致 Release 构建失败。构建前检查：

```bash
git ls-files --others --exclude-standard | grep ' 2\.'
```

合并远端提交时优先 `git merge`（只写入对方改动的文件），避免 `git rebase`（会先把本地文件回退再重放）。

---

## 2. Store 写操作回执契约

### 2.1 签名

```swift
struct AssetPatchOutcome {
    let updatedAssets: [AssetRecord]
    let requestedCount: Int
    let matchedRequestedIDs: [UUID]
    var matchedRequestedCount: Int { get }
    var missingCount: Int { get }          // 请求了但已不存在的数量
}

func patchAssets(_ patch: AssetBatchPatch, successMessage: ((AssetPatchOutcome) -> String)?,
                 actionTitle: String? = nil, undo: ((AssetPatchOutcome) -> Void)? = nil) async -> AssetPatchOutcome?
func addAssets(_ assetIDs: [UUID], toBoard boardID: UUID) async -> Bool
func setPrimaryVersion(assetID: UUID, showSuccessToast: Bool = true) async -> Bool
func permanentlyDelete(ids: [UUID]) async -> Bool
```

### 2.2 规则

| 情况 | 行为 |
| :--- | :--- |
| 请求为空 | 提示「没有可操作的素材」，返回 `nil` / `false` |
| 全部目标已不存在 | 提示「素材已不存在，可能已在其他设备上删除」，刷新，返回 `nil` |
| 部分不存在 | 成功提示追加「（另有 N 项已不存在）」 |
| 引擎抛错 | 错误触感 + 错误提示，返回 `nil` / `false`，不弹成功 |
| 成功 | 成功提示与触感只在这里出现 |

视图层：
- 批量操作**成功后**才清空多选、关闭面板；失败保留选择方便重试。
- 撤销只撤销 `outcome.matchedRequestedIDs`（真正改动的项）。
- 提交期间禁用按钮：同步入口先 `guard !isInFlight else { return }`，置位后在 `Task` 里 `defer` 复位，控件 `.disabled(isInFlight)`。已落地：备注保存 `isSavingNotes`、收件箱归档 `isFilingAsset`、多选批量移入回收站 / 恢复 / 永久删除 `isBatchWriteInFlight`。

#### Wrong

```swift
store.isMultiSelectMode = false
store.selectedAssetIDs.removeAll()
Task { await store.patchAssets(AssetBatchPatch(assetIDs: ids, isTrashed: true), successToast: "已移入回收站") }
```

#### Correct

```swift
guard !isBatchWriteInFlight else { return }
isBatchWriteInFlight = true
Task {
    defer { isBatchWriteInFlight = false }
    let outcome = await store.patchAssets(AssetBatchPatch(assetIDs: ids, isTrashed: true),
                                          successMessage: { "已将 \($0.matchedRequestedCount) 项移入回收站" })
    if outcome != nil {
        store.isMultiSelectMode = false
        store.selectedAssetIDs.removeAll()
    }
}
```

---

## 3. 提示与进度的承载层

`AssetDetailView` 以 `fullScreenCover` 呈现，会盖住 `RootShellView` 的整个 `ZStack`。只在外壳里渲染的提示（以及「撤销」「去设置」按钮）在预览中看不见、点不到。

- 提示与 AI 打标进度是共享视图：`ShellToastBanner(store:toast:)`、`ShellRetagProgressCapsule(store:)`（`RootShellView.swift`）。
- 外壳在底部渲染它们（与版本栈提示条按 `floatingBaseBottomPadding` 叠放）；全屏预览由 `DetailCoverTransitionHost` 通过 `.overlay(alignment: .top) { DetailFeedbackOverlay(store: store) }` 在顶栏下方再渲染一份，避开底部胶片条与操作栏。
- 新增任何会在预览里触发的全局反馈，都要确认两个承载层都能显示。
- 设置深链：Store 只写 `requestedSettingsRoute = .aiTagging`；`RootShellView.onChange(of: store.requestedSettingsRoute)` 负责清空请求、先关闭预览（约 450 ms 后）再打开设置。iPad 用设置 sheet 的 `settingsSheetPath`，iPhone 切到设置页签的 `settingsPath`。

---

## 4. 自定义排序（`7dbcc18` 对齐）

### 4.1 存储与应用

- 本机 `UserDefaults`：`com.charkle.mobile.customAssetOrder.v1`（`[UUID].uuidString`）、`com.charkle.mobile.gallerySortOrder.v1`（`.newest` / `.relevance` 时移除键）。不同步到云端。
- 数据库对 `.custom` 返回最新优先，`applyCustomOrderIfNeeded` 在查询后于内存中套用；不在顺序里的项（新导入）排在最前。
- 所有排序菜单只调用 `setSortOrder(_:)`，禁止直接写 `criteria.sortBy`。
- 在文件夹或筛选视图内拖拽：基线取整个库（`allActiveRepresentatives`，折叠后、不含回收站）经 `CustomAssetOrderEngine.buildFullBaselineOrder` 生成，视图外的项相对顺序不变。

### 4.2 版本栈代表变化时的位置继承

| 事件 | 处理 |
| :--- | :--- |
| `setPrimaryVersion` 换主版本 | `replaceInCustomOrder(old, with: new)`：先移除 `new` 的旧位置；`old` 有位置时 `new` 接替；`old` 没有位置（在最前的未排序区）时 `new` 也留在最前 |
| 主版本被删除、移入回收站、在其他设备上改变 | `reloadAll` 中 `handOffCustomOrderSlots(from: allActiveRepresentatives, to: globalFolded)`：同一 `groupID` 的新代表插到旧代表位置之前，旧 ID 保留（从回收站恢复时回到原位） |
| 永久删除 | 调 `engine.permanentlyDeleteTrashedAssets(ids:)`；先 `await reloadAll()` 让位置交接完成，再 `removeFromCustomOrder(deletedSet)` 仅清理 `result.deletedIDs` 死 ID |

#### Wrong

```swift
removeFromCustomOrder(Set(result.deletedIDs))   // 先删 ID：存活版本找不到位置，跳到最前
await reloadAll()
```

#### Correct

```swift
await reloadAll()                                // 交接位置
removeFromCustomOrder(deletedSet)                // 仅清理真实删除项
```

### 4.3 拖拽手势

`GalleryReorderBridge` 在画廊自身的 `UIScrollView` 上挂 0.16 s 长按（`allowableMovement = 10`，与滚动手势并行识别）。抬起卡片期间暂停滚动，靠近边缘按 60 Hz 自动滚动（`RunLoop.main.add(timer, forMode: .common)`）；结束、取消、换滚动视图或禁用时必须恢复 `isScrollEnabled` 并停止计时器。拖拽排序进行时，拖入导入、右键菜单和捏合缩放都要让路。

---

## 5. AI 闭集打标批次生命周期

### 5.1 签名

```swift
enum MobileRetagOutcome: Equatable {
    case aiDisabled, needsSeedTags
    case cancelled(completed: Int, total: Int)
    case finished(succeeded: Int, unchanged: Int, failed: Int, total: Int, firstError: String?)
}
@discardableResult
func retagAssets(_ ids: [UUID], onStarted: (() -> Void)? = nil) async -> MobileRetagOutcome
func cancelRetagging()
func saveTypeSafeConfig(_ config: TypeSafeExperimentalConfig, apiKey: String?) async -> Bool  // nil 保留已存密钥
func clearTypeSafeKey() async -> Bool                                                        // 传 "" 删除
```

### 5.2 规则

| 条件 | 结果 |
| :--- | :--- |
| 去重后无目标或全在回收站 | 提示，`.finished(total: 0)`，不调用 `onStarted` |
| 未开启云端视觉且不满足 `typeSafeConfig.enabled && enableClosedSetTagging && hasStoredTypeSafeKey` | `.aiDisabled`，提示带「去设置」深链 |
| 只走闭集且素材库没有标签 | `.needsSeedTags` |
| 通过校验 | 创建批次 `batchID`、写 `retagTask`，然后才调用 `onStarted`（多选在这里退出） |
| 并发 | 每项一个请求，闭集 4 路、云端 2 路（`min(useJev ? 4 : 2, total)`） |
| 每项结果 | 立即 `applyHydratedAsset`；只有 `tags ∪ suggestedTags` 与运行前快照不同才算 `succeeded`，否则 `unchanged` |
| 点「停止」 | `cancelRetagging()` 取消任务、立刻清空进度并提示「已停止」；之后到达的已保存结果照常应用，但不再计数或提示 |
| 新批次替换旧批次 | 旧批次的计数与结果提示被 `activeRetagBatchID == batchID` 拦下 |
| 后台时间耗尽 | `RetagBackgroundTaskToken` 的过期回调先停止批次，再在回调内 `endBackgroundTask`；正常结束时 `end()` 幂等，不会结束两次 |

- 结果只由当前批次在任务内提示（`if activeRetagBatchID == batchID { presentRetagOutcome(outcome) }`），调用方不要再提示一次。
- 批次进行中，其他「AI 重新打标」入口 `.disabled(store.isEnrichingTags)`，避免静默替换正在运行的批次。
- 密钥只存本机钥匙串，不同步；设置页留空保存 = 保留，清除需要确认；只有 `clearTypeSafeKey()` 返回 `true` 才重置连接状态。自定义服务地址除 `localhost` / `127.0.0.1` / `::1` 外必须是 HTTPS。推荐阈值不得高于高置信度阈值（滑杆范围 0.70–0.95，步长 0.02）。

---

## 6. 视频播放与本地缓存

- 书签已绑定的视频先播本地 / 云端原件（`cachedOriginalURL` → `resolveOriginalURL`），流式只作后备；默认暂停，跟随共享偏好 `autoPlayVideo`。
- 详情页只持有一个播放租约：`beginPlaybackLease(for:) -> UUID` / `endPlaybackLease(_:)`，翻页时交换；释放当前视频前先停播并归还租约，否则 Core 会按「正在播放」跳过。
- 释放回执用 `ReleaseLocalVideoReport`：成功提示追加跳过的正在播放数（`skippedPlayingCount`）与离线保留数（`skippedPinnedCount`）。
- 释放或清理后用 `rehydrateAssets(_:)` 回填，`applyHydratedAsset` 同步更新未折叠列表、`stackMembersByGroupID` 与 `allActiveRepresentatives`。

> **Warning（Core）**：`URL.resourceValues(forKeys:)` 会按 URL 值缓存结果，同一 URL 在文件写入后可能读到旧大小。下载校验文件大小用 `FileManager.default.attributesOfItem(atPath:)[.size]`，并在判断 MIME 之前先检查空文件。

---

## 7. 设计规范自动扫描（`MobileUIParityRegressionTests`）

新增或修改 iOS 视图时须满足：
- 不使用中点 `·` 作分隔符；不使用 `Color.purple` / `Color.indigo`。
- `.font(.system(size:))` 可读文字 ≥ 12 pt；小图标优先用语义字号（如 `.caption2.weight(.bold)`）。
- `cornerRadius:` 只能取 `0, 1, 2, 3, 4, 6, 8, 10, 12, 14, 16, 18, 20, 24, 28, 32`。

---

## 8. 验证命令

```bash
git ls-files --others --exclude-standard | grep ' 2\.'          # iCloud 副本
swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build
xcodebuild -project ios/CharkleMobile.xcodeproj -scheme CharkleMobile \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/charkle-ios-sim \
  CODE_SIGNING_ALLOWED=NO build
# 发版：未签名真机 Release，打包 Payload/Charkle.app 为 IPA
xcodebuild -project ios/CharkleMobile.xcodeproj -scheme CharkleMobile -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath /tmp/charkle-ios-release \
  CODE_SIGNING_ALLOWED=NO build
```

iOS 源码契约测试：`MobileVideoPlaybackReliabilityTests`、`VideoSpecInspectorTests`、`SidebarAndInspectorCustomizationTests`、`VisualCompareAndCustomReorderTests`、`VideoStudioClipsAuthCacheTests`、`MobileLibraryOutcomesFilterSortTests`、`MobileJevClosedSetTaggingSourceTests`、`MobileVersionConsistencyTests`、`MobileUIParityRegressionTests`、`QuickstartHintLedgerTests`、`MobileDataSafetyTests`。

---

## 9. 原文件打开与本地导入

- 「文件」选择器和 iPad 拖放（含历史版本目标）统一走 [`MobileAppStore.requestLocalImport`](../../../ios/CharkleMobile/Stores/MobileAppStore.swift#L2752)。[`MobileLocalImportRequest`](../../../ios/CharkleMobile/Stores/MobileAppStore.swift#L76) 在接收 URL 时开启可取得的安全范围访问，经过复制／移动确认与异步入库，保留到 `moveImportedFiles` 完成后再释放。取消时释放请求。暂存文件可用于入库，移动核验及回收使用原始 URL。
- [`moveImportedFiles`](../../../ios/CharkleMobile/Stores/MobileAppStore.swift#L2868) 以实际创建记录核验来源，再通过 Core 送入「最近删除」。提供方拒绝回收、撤销权限，或拖放只交付受保护的临时副本时，保留来源并计入 `无法移到「最近删除」`；与入库内容不一致单独计数。详见 [本地导入规范](../../../docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md#52-可移动来源与完成条件)。
- [`AssetDetailView.openOriginalInOtherApp`](../../../ios/CharkleMobile/Views/AssetDetailView.swift#L1712) 解析当前详情版本的可读原文件 URL，必要时按需下载。解析返回时确认详情仍显示同一项，再通过 `OriginalOpenInMenu` 持有 `UIDocumentInteractionController`，调用 `presentOpenInMenu` 并在菜单结束时清理。
- 新增 Swift 文件遵循 [§1.1 的工程登记约定](#11-新源文件必须显式登记到-projectpbxproj)。

---

## 10. 首次使用轻量引导与零示例种子

- **零预置示例内容**：iOS 与 `CharkleCore` 已彻底移除 `seedSampleLibrary` / `SampleLibrarySeeder`，严禁在产品代码中重新引入示例素材或示例情绪板种子；存储迁移等集成测试统一使用 `Tests/CharkleTests/Support/SampleLibraryFixture.swift`。
- **空库上手卡片（`MobileQuickstartEmptyView`）**：仅在 `scope == .allItems && !hasActiveFilters && libraryAssetCount == 0`（含回收站在内的整库计数为 0）时替代默认空状态；「从相册添加」与「粘贴链接」通过 `MobileCaptureInitialFocus`（`.photos` / `.link`）直达对应采集动作。
- **一次性长按轻提示（`MobileQuickstartHintStore` + `MobileQuickstartHintCapsule`）**：复用 `CharkleCore` 的 `QuickstartHintLedger`，首次加载完成时按 `isFreshUser = (libraryAssetCount == 0)` 锁定一次资格（老用户永久不弹）；整库素材数首次 `0 -> >= 1` 时提示 `QuickstartHintID.longPressActions`，并由 `QuickstartLongPressObserverBridge` 在画廊 `UIScrollView` 上非阻塞监听一次卡片长按后自动解绑。

---

## 11. 数据安全与失败态守卫（R1–R4 · C1–C6 · D1–D6）

- **R1 情绪板保存守卫与全路径离开拦截（`MoodboardSaveGuardState`）**：
  - `MobileAppStore` 持有单活板草稿会话（`activeMoodboardID`、`activeMoodboardDraft`、`moodboardSaveGuard`），保存失败按 `3s -> 6s -> 12s -> 30s`（30s 封顶）持续自动重试且不重复弹错误 toast，后台暂停、回前台立即重试一次，进入 `.background` 通过 `UIApplication.beginBackgroundTask(withName: "CharkleMoodboardFlush")` 尝试刷盘一次。
  - 纯视口平移/缩放/适配（`canvasPanGesture`、`canvasPinchGesture`、`fitCanvasToViewport`）绝不调用 `scheduleSave()` 或 `markActiveMoodboardEdited`（C2）。
  - 所有离开入口（iPhone 自定义返回与禁用侧滑、iPad 侧栏切页、新建/切换情绪板、节点「在素材库定位」、详情点标签、iPad `⌃Tab`、iPhone 深链设页与抽屉切换）均经 `requestLeaveActiveMoodboard` 先尝试保存一次，仍失败才弹出 D2 三按钮 `.alert("情绪板尚未保存")`（`重试保存` / `放弃修改` / `留在此处`）。
- **R2 阻断式恢复页与零写入隔离（`MobileLibraryBootstrapper` + `MobileLibraryRecoveryView`）**：
  - `CharkleMobileApp.swift` 彻底移除 `:memory:`、`CharkleFallback` 与 `try!`；打开失败进入 `.failed(LibraryOpenFailure)` 阻断态，不挂载 `RootShellView`，不运行 `bootstrap()` / `handleBecameActive()` / `onOpenURL` 写入或消费 `PendingCaptures` 与剪贴板。
  - 恢复页遵守 C6/D5：固定标题「无法打开素材库」、平实中文原因、等宽只读路径、可折叠「技术详情」，仅提供「重试」与「复制路径与错误信息」两个按钮（无备份导出、无退出按钮）。
- **R3 系统分享按项原位保留与 5 次重试（`ShareCaptureRetryPolicy` + `MobileLibraryContainer`）**：
  - `PendingSharePayload` 向后兼容新增 `attemptCount` / `lastAttemptAt` / `lastError`；`isDrainingShareCaptures` 防并发重入；仅确认 `.succeeded`、永久性错误（一次提示后）或用户确认丢弃才删队列 JSON 与暂存原件；Path B 可重试失败项先落盘至本机 `PendingCaptures/` 再清空剪贴板。
  - 连续失败满 5 次停止自动重试并原位保留（无隔离目录、无 TTL 自动清理），画廊顶部常驻「N 项分享未能导入」+「重试」+「丢弃」（丢弃前二次确认）。
- **R4 彻底删除回收站守卫（C4 / C5）**：
  - `MobileAppStore.permanentlyDelete(ids:)` 直接调用 `engine.permanentlyDeleteTrashedAssets(ids: uniqueIDs)`，仅对 `Set(result.deletedIDs)` 清理选择态与自定义排序（`await reloadAll()` 严格先于 `removeFromCustomOrder(deletedSet)`），零删除返回 `false`；提示文案严格遵守 C5（全删 / 部分跳过含 `skippedCount` / 全跳过 warning）。
