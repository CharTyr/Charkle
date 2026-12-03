# Implement：iOS 数据安全（R1 · R2 · R3 · R4 接入）

> **依赖说明**：D5 / D6 与跨端契约 C1–C6 已全部定稿，阶段 A–D（R1 / R2 / R3）可直接启动实施；阶段 E（Step 5，R4 接入）在兄弟任务 `12-03-macos-data-safety` 的 `PermanentDeleteResult` 与 `permanentlyDeleteTrashedAssets(ids:)` 合入 `Sources/CharkleCore` 后执行。

---

## 1. 实施顺序 Checklist

### 阶段 A：共享纯逻辑（`Sources/CharkleCore`，可在 macOS `swift test` 直接验证）

- [x] **Step 1 — R1/R2/R3 纯逻辑模块抽出**
  - 新建 `Sources/CharkleCore/Moodboard/MoodboardSaveGuard.swift`：`MoodboardSaveGuardState`（单调修订号、并发保存防覆盖、**C1** 退避序列 `3s → 6s → 12s → 30s` 封顶持续重试、**C2** 仅内容编辑推进修订号、离开拦截与放弃/重试转换）。
  - 新建 `Sources/CharkleCore/Contracts/LibraryOpenFailure.swift`：`LibraryOpenFailure` 与中文错误归类器（**C6** 标题固定「无法打开素材库」、平实中文原因、脱敏技术详情、**D5** `diagnosticCopyText()` 剪贴板格式化）。
  - 新建 `Sources/CharkleCore/Import/ShareCaptureRetryPolicy.swift`：`ShareIngestItemFailureKind`、`ShareRetryDisposition`（`.keepForAutoRetry` / `.stopAutoRetryKeepInPlace` / `.dropPermanent`）、精简版 `ShareCaptureRetryPolicy`（仅 `maxAutoAttempts = 5`，无 retention/quarantine 字段）、`ShareCaptureBatchReport`（**D6** 批次汇总提示）。
  - 核对：三个文件均仅 `import Foundation`，无 `SwiftUI`/未守卫 AppKit，Swift 6 `Sendable` 零警告。

### 阶段 B：R2 阻断式恢复页（独立可验证、可独立回滚）

- [x] **Step 2 — 去除 `try!` 与 `:memory:` 回退，落地 D5 / C6 恢复页**
  - 新建 `ios/CharkleMobile/Views/MobileLibraryRecoveryView.swift`：
    - 严格遵守 **C6**：标题「无法打开素材库」、平实中文原因、可展开的「技术详情」、等宽字体只读路径。
    - 严格遵守 **D5**：仅提供 **「重试」** 与 **「复制路径与错误信息」** 两个按钮，严禁添加「导出诊断备份」或任何「退出」按钮。
    - 遵守 `DESIGN.md` 与 `MobileUIParityRegressionTests`（无 `·`、无紫色、可读字号 ≥ 12pt、标准圆角网格）。
  - 在 `ios/CharkleMobile.xcodeproj/project.pbxproj` 完整登记 4 处区段（`PBXBuildFile`、`PBXFileReference`、`PBXGroup(Views)`、`PBXSourcesBuildPhase(CharkleMobile)`）。
  - 改造 `ios/CharkleMobile/App/CharkleMobileApp.swift`：引入 `MobileLibraryBootstrapper`（`.ready(MobileAppStore)` / `.failed(LibraryOpenFailure)`），删除 `:memory:`、`CharkleFallback` 与两处 `try!`；`.failed` 态阻断主界面挂载且拒绝执行 `onOpenURL` / `handleBecameActive` 写入。

### 阶段 C：R3 分享队列按项原位保留重试与画廊顶部常驻条（独立可验证、可独立回滚）

- [x] **Step 3 — 队列向后兼容、按项重试与 D6 顶部常驻条**
  - 更新 `ios/CharkleMobile/App/MobileLibraryContainer.swift`：`PendingSharePayload` 增加向后兼容 `attemptCount` / `lastAttemptAt` / `lastError`；新增 `updatePendingCapture`、`deletePendingCapture`、`stageFailedDirectPayload`（不做隔离目录，不做定期清理；确保 `CharkleMobile` 与 `CharkleShareExtension` 两个 target 均编译通过）。
  - 改造 `ios/CharkleMobile/Stores/MobileAppStore.swift`（`:974-1145`）：
    - 增加 `isDrainingShareCaptures` 防重入守卫与 `exhaustedShareCaptureCount` 状态。
    - `ingestSingleSharePayload` 改返回结构化 `SingleShareIngestResult`，移除循环内覆盖式 `showToast`。
    - `drainPendingShareCaptures` 仅在 `.succeeded` 时删 JSON 与暂存文件；可重试失败原位更新元数据并保留原件，最多前台自动重试 5 次；满 5 次后停止自动重试但**原位保留**不删除；永久性错误（暂存文件丢失、无法解析载荷/坏 JSON）一次性提示后直接丢弃。
    - `drainPasteboardShareEnvelopeIfPresent` 与深链直传的可重试失败项经 `stageFailedDirectPayload` 落盘保留，再清剪贴板。
    - 新增 `retryExhaustedShareCaptures()`（将满次项 `attemptCount` 归零后立即重试）与 `discardExhaustedShareCaptures()`（删除满次项 JSON 与暂存原件）。
    - 统一通过 `ShareCaptureBatchReport.summaryToast()` 输出包含成功数与失败数的准确提示。
  - 更新 `ios/CharkleMobile/Views/MasonryGalleryView.swift`（`:1580-1600`）：
    - 当 `store.exhaustedShareCaptureCount > 0` 时在画廊顶部常驻显示 D6 横幅（视觉呈「N 项分享未能导入」+「重试」+「丢弃」，用 `HStack` 布局分隔而非字面 `·`，避免触发 `MobileUIParityRegressionTests.swift:56`）。
    - 点「重试」调用 `store.retryExhaustedShareCaptures()`；点「丢弃」先弹二次确认 `.alert`，确认后才调用 `store.discardExhaustedShareCaptures()`。

### 阶段 D：R1 情绪板离开确认与常驻未保存状态（独立可验证、可独立回滚）

- [x] **Step 4 — 活跃画布守卫、C1–C3 自动重试与全路径拦截**
  - 更新 `ios/CharkleMobile/Stores/MobileAppStore.swift`：挂载活跃情绪板草稿协调状态（`MoodboardSaveGuardState`、`activeMoodboardID`、`activeMoodboardDraft`、`pendingMoodboardLeaveAction`、`isMoodboardLeaveConfirmPresented`）、新增 `saveBoardDocumentDetailed(_:showErrorToast:)`（保留原 `saveBoardDocument(_:quiet:)` 签名兼容既有测试；自动重试传 `showErrorToast: false`）、离开统一先试存一次再弹窗（C3）及退后台 `beginBackgroundTask` 尝试一次刷盘方法（C3）。
  - 更新 `ios/CharkleMobile/Views/MoodboardStudioView.swift`：
    - 接入 `MoodboardSaveGuardState` 与 **C1** 自动退避重试任务（`3s → 6s → 12s → 30s` 封顶持续重试，后台暂停、回前台立即重试一次、自动重试失败不重复弹 toast）。
    - 保持 **C2**：平移/缩放手势（`:541-557`）与视口适配不触发 `markEdited()`，不置位「未保存」，不阻断离开。
    - 添加常驻「未保存」状态指示与点击立即「重试」入口（严禁使用字面 `·` 分隔符）。
    - 修复 `.task(id: boardID)`（`:169-180`）：`flushPendingSaveAsync()` 返回 `false` 时中止切板，不覆盖内存画布；分屏尺寸类重建时复用未保存草稿。
    - iPhone 有未保存编辑时动态 `.navigationBarBackButtonHidden(true)` + 自定义返回按钮接入离开守卫。
    - 移除 `.onDisappear`（`:181-183`）的盲目 fire-and-forget 清理。
  - 更新 `ios/CharkleMobile/Views/RootShellView.swift`：收口全部离开路径（iPad 侧栏 `onSelectScope`、新建情绪板 `openBoard`、节点 `onRevealAssetInLibrary`、预览页 `onFilterByTag`、iPad `⌃Tab` 快捷键、iPhone 导航返回/深链设置/抽屉跳转），每条路径均先尝试保存一次，失败才弹出统一的「重试保存 / 放弃修改 / 留在此处」`.alert`。
  - 更新 `ios/CharkleMobile/App/CharkleMobileApp.swift`：监听 `scenePhase`，进入 `.background` 时暂停自动重试计时器并触发 `beginBackgroundTask` 尝试保存一次；回到 `.active` 若仍有未保存草稿则立即重试一次。

### 阶段 E：R4 接入 Swift 核心守卫（依赖 `12-03-macos-data-safety` 合入 `CharkleCore`）

- [x] **Step 5 — 切换 `MobileAppStore.permanentlyDelete(ids:)` 到 `permanentlyDeleteTrashedAssets(ids:)`**
  - 更新 `ios/CharkleMobile/Stores/MobileAppStore.swift:2569-2605`：
    - 移除预检 `fetchAsset` 循环，改调 `engine.permanentlyDeleteTrashedAssets(ids: uniqueIDs)` 并接收 `PermanentDeleteResult { deletedIDs, skippedNonTrashedIDs, missingIDs }`。
    - **C4**：仅按 `result.deletedIDs` 清理 `selectedAssetIDs` / `selectedAssetID`，并保持先 `await reloadAll()` 再 `removeFromCustomOrder(Set(result.deletedIDs))`。
    - **C5**：严格使用统一提示文案：
      - 全删：`已彻底删除 \(result.deletedCount) 项素材`
      - 部分跳过：`已彻底删除 \(result.deletedCount) 项素材，\(result.skippedNonTrashedCount) 项已不在回收站，未删除`
      - 全跳过（`.warning`）：`所选素材已不在回收站，未删除`
    - 真实删除数为 0 返回 `false`。
  - 同步更新 `Tests/CharkleTests/MobileLibraryOutcomesFilterSortTests.swift:175` 的顺序清理源码断言（仍严格断言 `await reloadAll()` 在 `removeFromCustomOrder` 之前）。

### 阶段 F：自动化测试与模拟器全链路验证

- [x] **Step 6 — 新增单测与 iOS 源码契约测试**
  - 新建 `Tests/CharkleTests/MobileDataSafetyTests.swift`：
    - `MoodboardSaveGuardState` 全状态流转、并发编辑防覆盖、`3s → 6s → 12s → 30s`（封顶持续重试）退避序列与 C2 视口不脏化单测。
    - `LibraryOpenFailure` 各类错误归类、C6 标题「无法打开素材库」、D5 `diagnosticCopyText()` 与无敏感信息泄漏单测。
    - `ShareCaptureRetryPolicy`（5 次自动重试上限、满次 `.stopAutoRetryKeepInPlace`、永久错误 `.dropPermanent`、无 TTL/隔离）/`ShareCaptureBatchReport` / `PendingSharePayload` 向后兼容解码单测。
    - iOS 源码契约断言：`CharkleMobileApp.swift` 无 `try!` / `:memory:` / `CharkleFallback`；`MobileLibraryRecoveryView.swift` 含 C6 文案且仅含「重试」「复制路径与错误信息」（无导出备份、无 `exit(`）；`project.pbxproj` 已登记新文件；R1 全离开路径与三按钮文案存在；R3 仅成功/永久错/确认丢弃才删队列文件且含 D6 顶部常驻条与丢弃确认；R4 调用 `permanentlyDeleteTrashedAssets` 并含 C5 文案。
- [x] **Step 7 — 自动化门禁与模拟器手工验证**
  - 执行下方全部验证命令与模拟器脚本，确认全部 AC 满足。

---

## 2. 验证命令

```bash
# 1. 检查仓库 iCloud 冲突副本（必须为空）
git ls-files --others --exclude-standard | grep ' 2\.'

# 2. macOS / Core 严格零警告构建与全量单测（含新增 MobileDataSafetyTests、MobileUIParityRegressionTests、MobileLibraryOutcomesFilterSortTests）
swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build

# 3. 针对性快速复跑 iOS 相关测试集
swift test --skip-build --filter "MobileDataSafetyTests|MobileLibraryOutcomesFilterSortTests|MobileUIParityRegressionTests|MobileVersionConsistencyTests"

# 4. iOS Simulator 构建（来自 .trellis/spec/ios/index.md §8，含 CharkleMobile 与 CharkleShareExtension）
xcodebuild -project ios/CharkleMobile.xcodeproj -scheme CharkleMobile \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/charkle-ios-sim \
  CODE_SIGNING_ALLOWED=NO build
```

---

## 3. iOS Simulator 手工验证脚本（覆盖 AC1 / AC1b / AC3 / AC4 / AC5 / AC6）

> 在已启动的 iPhone 与 iPad 模拟器上安装上述构建产物（`xcrun simctl install booted /tmp/charkle-ios-sim/Build/Products/Debug-iphonesimulator/CharkleMobile.app`），然后通过以下命令获取容器路径：
> ```bash
> DATA_DIR=$(xcrun simctl get_app_container booted com.charkle.mobile data)
> GROUP_DIR=$(xcrun simctl get_app_container booted com.charkle.mobile group.com.charkle.mobile 2>/dev/null || true)
> LIB_DIR="${GROUP_DIR:-$DATA_DIR/Library/Application Support}/Charkle"
> echo "LIB_DIR=$LIB_DIR"
> ```

1. **验证 AC3 / AC4（R2 阻断式恢复页 · D5 · C6）**：
   - 杀掉 App：`xcrun simctl terminate booted com.charkle.mobile`。
   - 备份并制造损坏/只读数据库：
     ```bash
     cp "$LIB_DIR/Library.sqlite3" /tmp/charkle-db-backup.sqlite3
     printf 'not-a-sqlite-db' > "$LIB_DIR/Library.sqlite3"
     ```
   - 启动 App：`xcrun simctl launch booted com.charkle.mobile`。
   - **核验**：直接进入阻断式恢复页（无主界面闪现、无崩溃），标题为「无法打开素材库」，正文为平实中文原因，路径以等宽字体只读展示，「技术详情」默认折叠且可展开；操作区**仅有**「重试」与「复制路径与错误信息」（无导出备份、无退出按钮）；点「复制路径与错误信息」确认剪贴板包含路径与错误摘要；同时向 `"$LIB_DIR/PendingCaptures/"` 放入一条测试 JSON，确认恢复页不消费/不删该文件；尝试用 `xcrun simctl openurl booted "charkle-mobile://import?source=queue"` 确认仍停在恢复页且不写入。
   - 恢复数据库：`mv /tmp/charkle-db-backup.sqlite3 "$LIB_DIR/Library.sqlite3"`，在恢复页点 **「重试」**。
   - **核验**：成功进入 `RootShellView`，原有素材完整，且刚才放入的 `PendingCaptures` 测试项被正常入库。

2. **验证 AC1 / AC1b（R1 情绪板保存失败与离开阻断 · C1–C3）**：
   - 在 iPhone 与 iPad 模拟器中打开一块已有情绪板（另准备第二块情绪板用于切板测试）。
   - 将数据库文件及 WAL/SHM 临时设为只读注入写失败：
     ```bash
     chmod 444 "$LIB_DIR/Library.sqlite3"*
     ```
   - 先仅平移/缩放画布（**核验 C2**）：确认不出现「未保存」标记，离开无任何阻断。
   - 再在画布新增便签或拖动节点。
   - **核验 AC1 / C1**：画布保留最新位置/便签；顶部持续显示「未保存」常驻状态；静置观察按 `3s → 6s → 12s → 30s` 自动重试且**不重复弹 toast**。
   - **核验 AC1b / C3（逐条测试离开路径）**：
     - iPhone：点左上角返回按钮 + 尝试左边缘右滑返回（确认侧滑被拦截）+ 选中图片点「在素材库定位」+ 双击图片在详情点标签。
     - iPad：点侧栏另一块情绪板 + 点侧栏「全部素材」+ 侧栏 `+` 新建情绪板 + 按 `⌃Tab` + 点「在素材库定位」。
     - 每次离开均先尝试保存一次，因失败而弹出 **「重试保存 / 放弃修改 / 留在此处」**；选「留在此处」确认编辑未丢且留在当前板。
   - 恢复写权限：`chmod 644 "$LIB_DIR/Library.sqlite3"*`。
   - 场景 1（在弹窗内点「重试保存」）：确认保存成功并自动完成原定跳转，重启 App 后修改已落盘。
   - 场景 2（再次 `chmod 444` 制造失败并修改，选「放弃修改」）：确认离开当前板且再进入时为旧版本。
   - 场景 3（再次 `chmod 444` 制造失败并修改，退回主屏幕切后台触发 `beginBackgroundTask` 尝试一次 → `chmod 644` → 切回前台）：确认回到前台立即自动重试一次成功，「未保存」消失，重启后已落盘。

3. **验证 AC5（R3 分享队列按项保留、5 次上限与顶部常驻条 · D6）**：
   - 切到后台，向 `"$LIB_DIR/PendingCaptures/"` 写入 3 条测试记录：
     - 项 1：有效图片文件 + 合法 `capture-ok.json`。
     - 项 2：合法 `.file` 记录指向存在的暂存文件但通过无效远端 URL/可控错误模拟可重试失败的 `capture-retry.json`。
     - 项 3：缺少暂存原件或损坏 JSON 的 `capture-perm.json`（永久性错误）。
   - 切回前台唤醒 App。
   - **核验**：项 1 成功入库且 JSON 与暂存文件已删除；项 3 提示一次后直接丢弃；项 2 的 `capture-retry.json`（含 `attemptCount = 1` 与 `lastError`）及其暂存原件仍原位保留在 `PendingCaptures/`；底部提示如实报成功数与失败数。
   - 反复切后台→回前台直至项 2 达 `attemptCount == 5`（或预置 `attemptCount = 4` 切回前台 1 次）：
     - **核验**：停止自动重试，文件**仍原位保留**（无 `Failed/` 目录），画廊顶部常驻显示「1 项分享未能导入」+「重试」+「丢弃」；再次切后台→回前台不再自动重试该项，顶部条保持可见。
     - 修复项 2 后点顶部条 **「重试」**：核验计数归零、立即导入成功、原件清理且顶部条消失。
     - 再造一条满 5 次项，点顶部条 **「丢弃」**：核验先弹出二次确认，选「取消」文件仍在，选「丢弃」后 JSON 与暂存原件删除且顶部条消失。

4. **验证 AC6（R4 彻底删除回收站守卫 · C4 · C5）**：
   - 在回收站选中 1 项素材彻底删除：核验提示 **「已彻底删除 1 项素材」**，自定义排序无残余死 ID。
   - （通过同步/单测模拟）对含非回收站素材的 ID 集合调用 `permanentlyDelete(ids:)`：
     - 部分跳过：核验仅删回收站项，仅清理真实删除项的自定义排序，提示 **「已彻底删除 N 项素材，M 项已不在回收站，未删除」**。
     - 全部跳过：核验非回收站素材完好，warning 提示 **「所选素材已不在回收站，未删除」**，返回 `false`（详情页不关闭、多选态不清空）。

---

## 4. 高风险文件与注意事项

| 文件 | 风险点 | 防护措施 |
| :--- | :--- | :--- |
| `ios/CharkleMobile.xcodeproj/project.pbxproj` | 手改 PBX 段易遗漏 4 处之一，或路径含 `+` 未加引号导致工程打不开 | 逐段核对 UUID 唯一性，构建 Simulator 目标并用 `MobileDataSafetyTests` 断言登记 |
| `ios/CharkleMobile/App/MobileLibraryContainer.swift` | 同时编入 `CharkleMobile` 与 `CharkleShareExtension` 两个 target，不可引用主 App 独有类型 | 保持 `Foundation`-only、向后兼容 `Codable`，`xcodebuild` 验证双 target 编过 |
| `ios/CharkleMobile/Views/RootShellView.swift` | 兼管 iPad SplitView 与 iPhone 隐藏式底栏/导航栈，离开拦截若顺序错易造成状态与视图失步 | 所有离开动作先不改 `scope`/`moodboardPath`/`compactTab`，先尝试保存一次，仅在成功或用户选「放弃修改」后统一派发 |
| `ios/CharkleMobile/Stores/MobileAppStore.swift` | 3900+ 行核心 Store；`MobileLibraryOutcomesFilterSortTests` 对多行源码字符串有精确断言 | 保留 `saveBoardDocument(_:quiet:)` 签名，谨慎同步 `:175` 顺序断言，保持 `reloadAll()` 先于 `removeFromCustomOrder` |
| `ios/CharkleMobile/Views/MasonryGalleryView.swift` & `MoodboardStudioView.swift` | 既有画布与画廊交互复杂，新增 UI 易误触 `MobileUIParityRegressionTests.swift:56`（如字面 `·` 或 <12pt 字号） | 所有横幅/胶囊均用 `HStack` 间距而非字面 `·`，改动后必跑 `MobileUIParityRegressionTests` |

---

## 5. 回滚点

4 项子需求彼此解耦，建议按阶段分 5 个独立本地提交（不自动 push），任一阶段均可按 commit 独立回滚：
1. **Commit 1（Core 纯逻辑）**：Step 1（3 个纯逻辑文件 + 对应纯逻辑单测）。
2. **Commit 2（R2 恢复页）**：Step 2（`MobileLibraryRecoveryView.swift` + `pbxproj` + `CharkleMobileApp.swift`）。
3. **Commit 3（R3 分享队列与画廊顶部条）**：Step 3（`MobileLibraryContainer.swift` + `MobileAppStore.swift` 分享队列段 + `MasonryGalleryView.swift` 顶部常驻条）。
4. **Commit 4（R1 情绪板离开守卫）**：Step 4（`MobileAppStore.swift` 情绪板会话 + `MoodboardStudioView.swift` + `RootShellView.swift` + `CharkleMobileApp.swift` 退后台刷盘）。
5. **Commit 5（R4 守卫接入与全量契约测试）**：Step 5–6（依赖 `12-03-macos-data-safety` 核心守卫到位后接入）。
