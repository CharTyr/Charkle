# iOS / iPadOS TypeSafe (Jev) 闭集自动打标入口调研报告

> 对应任务：`.trellis/tasks/12-01-ios-jev-closed-set-tagging`  
> 目标范围：在 `ios/CharkleMobile/` 中提供与桌面端一致的 TypeSafe (System One / Jev) 闭集自动打标配置界面，以及单张与批量重打标入口（含真实引擎标签、实时进度与取消能力），完全复用共享 `Sources/CharkleCore` 的门控、阈值、两阶段漏斗与 HLC 同步契约。

---

## 0. 全局约束与规范红线

1. **跨端闭集自动打标硬契约（`.trellis/spec/cross-platform/index.md` §6 第 5 条，行 257-261）**：
   - `TypeSafeExperimentalConfig` 门控字段：`enabled`、`enableClosedSetTagging`（默认 `true`）、`autoApplyHighConfidenceTags`（默认 `false`）、`highConfidenceTagThreshold`（默认 `0.82`，Core 钳制 `0.60...0.98`）、`suggestedTagThreshold`（默认 `0.52`，Core 钳制 `0.30...highConfidenceTagThreshold`）。
   - **单请求多 `Noul` 零幻觉**：每张素材在 1 次 `POST /v1/systemone` multipart 请求中评估最多 `20` 个库内规范候选标签，上传 1 张 `320px` 长边 JPEG（满足 TypeSafe `>= 280px` 要求），输出严格与提交候选集求交，物理上零幻觉。
   - **两阶段本地漏斗与防孤立标签污染**：库内出现 `>= 12` 个复用标签（`count >= 2`）时自动排除孤立标签（`count == 1`，除非命中别名表），>20 个候选时通过视觉近邻 + 目录先验 + 全局词频收敛为 20 个候选。
   - **零冗余 VLM 跳过与 HLC 同步**：Jev 闭集打标开启且素材已有非空 `aiDescription` 时完全跳过慢速生成式 VLM（零额外 LLM Token 消耗，并发可提升至 `6`）；`autoApplyHighConfidenceTags` 晋升的正式标签通过标准 HLC op 写库并同步到多端。
2. **iOS 源码门禁（`Tests/CharkleTests/MobileUIParityRegressionTests.swift:35-95`）**：
   - `ios/CharkleMobile/` 非注释行严禁字面量 `·`、严禁 `Color.purple`/`Color.indigo`/旧暖纸或紫罗兰十六进制色、非纯图标正文 `>= 12pt`、圆角对齐 `[0, 1, 2, 3, 4, 6, 8, 10, 12, 14, 16, 18, 20, 24, 28, 32]`。

---

## 1. iOS 现状（`file:line`）

### 1.1 TypeSafe / Jev 配置现状

- **完全没有配置 UI 与 Store 状态**：
  - `ios/CharkleMobile/Views/MobileSettingsView.swift:4-6, 69-271`：`MobileSettingsRoute` 仅有 `.sync` 一项；设置页仅包含「云端同步 / 外观与画廊 / 存储与离线缓存 / 采集与快捷使用 / 关于」，没有任何 AI 智能或 TypeSafe (Jev) 配置入口。
  - `ios/CharkleMobile/Stores/MobileAppStore.swift` 中未声明 `typeSafeConfig`、`hasStoredTypeSafeKey`、`typeSafeModels`、`isTestingTypeSafe` 等状态，也未调用 `engine.typeSafeConfig()` / `engine.saveTypeSafeConfig(_:apiKey:)` / `engine.hasStoredTypeSafeKey()` / `engine.testTypeSafeConnection(...)`。
- **当前唯一间接消费点（仅语义搜索）**：
  - `ios/CharkleMobile/Stores/MobileAppStore.swift:1047-1068, 1139`：`scheduleUnifiedSemanticEnhancement` 与 `runSemanticSearch` 调用 `engine.semanticSearch(...)` 并读取 `report.usedTypeSafeJev`，但由于 iOS 端没有设置页可写入 Keychain 密钥与启用开关，用户无法在 iOS 上启用或验证 TypeSafe。

### 1.2 重打标现状与现有缺口

- **已存在单张菜单入口，但实现不完整且忽略 TypeSafe**：
  - 单张菜单入口分布在 3 处：
    1. 详情页右上角更多菜单：`ios/CharkleMobile/Views/AssetDetailView.swift:563-565`（`Button("AI 重新打标", systemImage: "sparkles") { Task { await store.retagAssets([currentAsset.id]) } }`）
    2. 瀑布流卡片右键菜单：`ios/CharkleMobile/Views/MasonryGalleryView.swift:2922-2926`
    3. 紧凑视图右键菜单：`ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift:1106-1109`
  - **关键缺口（`ios/CharkleMobile/Stores/MobileAppStore.swift:2535-2550`）**：
    ```swift
    func retagAssets(_ ids: [UUID]) async {
        ...
        _ = try await engine.analyzeAssetsLocally(ids: ids)
        let ai = await engine.aiConfig()
        if ai.provider != .disabled {
            _ = try? await engine.enrichAssetsWithCloudAI(ids: ids)
        }
        ...
    ```
    1. **未检查 TypeSafe 闭集打标门控**：仅判断 `ai.provider != .disabled`！即便用户配置并启用了 TypeSafe (Jev) 闭集打标，只要未配云端大模型（`ai.provider == .disabled`），`enrichAssetsWithCloudAI` 就**根本不会被调用**。
    2. **无并发、无进度、无引擎标识、无取消**：批量传入时在单次请求中串行运行，且使用 `try?` 吞掉全部网络/鉴权错误，直接提示「已完成 N 项素材重新打标」，造成假成功。
    3. **多选浮栏无批量打标入口**：`ios/CharkleMobile/Views/MasonryGalleryView.swift:2352-2455`（`multiSelectFloatingDock`）仅有「全选 / 提取 / 情绪板 / 移动 / 更多（合并版本、导出 `.pur`、删除）」，没有批量「AI 打标」按钮与进度/停止态。
    4. **检查器「标签」板块无快捷入口**：`ios/CharkleMobile/Views/AssetDetailView.swift:3686-3810` 已有完整的推荐标签展示与「全部采纳」交互，但缺少单张「AI 打标」按钮及进行中进度状态。

---

## 2. macOS 参考实现（`file:line`）

### 2.1 设置 Store 与 UI

- **`SyncAndAIStore`**（`Sources/CharkleApp/Stores/SyncAndAIStore.swift:17, 197-213, 824-860`）：
  - 持有 `typeSafeConfig: TypeSafeExperimentalConfig`、`hasStoredTypeSafeKey: Bool`、`typeSafeModels: [TypeSafeModelInfo]`、`isTestingTypeSafe: Bool`。
  - `saveTypeSafeConfig(_:apiKey:)` 保存后立即回读 `await engine.typeSafeConfig()` 与 `hasStoredTypeSafeKey()` 保证 UI 与钳制后的值一致。
  - `testTypeSafeConnection(config:apiKey:)` 拉取可用模型列表，回填 `typeSafeModels` 并展示状态反馈。
- **`AISettingsPane`**（`Sources/CharkleApp/Views/Settings/AISettingsPane.swift:255-317, 672-870`）：
  - 主设置卡片展示总开关 `enabled`、当前模型名与已启用能力数、密钥状态（已配置/未配置密钥）、「测试连接」与「配置…」入口。
  - 配置表单项：
    - `API 密钥`（`SecureField`，已配置时占位符 `"••••••••（留空不变）"`，未配置 `"apikey_…"`，附带外部获取链接）
    - `模型`（默认 `"jev-latest"`，连接测试返回模型列表后提供下拉选择）
    - 场景开关：`enableClosedSetTagging`（`"自动打标"`）及关联子项：
      - `autoApplyHighConfidenceTags`（`"高置信度自动应用"`）
      - `highConfidenceTagThreshold` 滑块（macOS UI 范围 `0.70...0.95`，步进 `0.02`，显示百分比；Core 层钳制 `0.60...0.98`）
      - （可选进阶）`suggestedTagThreshold` 滑块（范围 `0.30...highConfidenceTagThreshold`）
      - 其余在 iOS 上真实生效的场景开关（如 `enableSemanticSearch` `"语义搜索精排"`、`enableInboxSmartTriage` `"收件箱自动分类"`；桌面专属/暂未在 iOS 暴露的裁切/批注项可折叠至「更多视觉能力」或隐藏避免误导）
    - 折叠展开「自定义地址」：`baseURL`（默认 `"https://api.typesafe.ai"`）
    - 操作按钮：「测试连接」与「保存」

### 2.2 重打标调度、进度标签与取消

- **`LibraryStore.retagAssetsWithCloudAI(ids:)` & `cancelRetagging()`**（`Sources/CharkleApp/Stores/LibraryStore.swift:2712-2842`）：
  - 去重并过滤回收站素材。
  - 统一门控判定（行 2730-2736）：
    ```swift
    let aiConfig = await engine.aiConfig()
    let tsConfig = await engine.typeSafeConfig()
    let hasTSKey = await engine.hasStoredTypeSafeKey()
    let canUseJevClosedSet = tsConfig.enabled && tsConfig.enableClosedSetTagging && hasTSKey
    guard aiConfig.provider != .disabled || canUseJevClosedSet else {
        return .aiDisabled
    }
    ```
  - 实时引擎标签（行 2738-2747）：
    - `canUseJevClosedSet && needsAnyVLMDescription` → `"Jev 闭集 + 云端描述"`
    - `canUseJevClosedSet && !needsAnyVLMDescription` → `"Jev 闭集打标"`
    - 否则 → `"云端 AI 打标"`
  - 并发与取消（行 2749-2841）：
    - 取消旧 `retagTask`，分配 `activeRetagBatchID = UUID()` 防止旧批次 `defer` 清理掉新批次状态。
    - 滑动窗口 `withTaskGroup`，并发度 `min(canUseJevClosedSet ? 6 : 3, total)`，逐项调用 `engine.enrichAssetsWithCloudAI(ids: [assetID])`。
    - 每完成 1 项即从 `enrichingAssetIDs` 移除、递增 `enrichCompletedCount` 并就地更新内存资产；全部结束/取消后 `await refreshAll()` 并返回 `RetagBatchOutcome`（`.aiDisabled` / `.cancelled(completed:total:)` / `.finished(succeeded:failed:total:firstError:)`）。
- **UI 进度与停止入口**：
  - `Sources/CharkleApp/Views/InspectorView.swift:2520-2551, 3327-3360`：展示 `ProgressView` + `"{enrichEngineLabel} (completed/total)…"` + 红色 `"停止"` 按钮，以及完成后分类 Toast（成功 / 部分失败 / 失败 / 已停止 / 未开启引导）。
  - `Sources/CharkleApp/Views/MainWindowView.swift:3037-3068`：多选悬浮条直接切为进度计数 + 点击停止。

---

## 3. 共享 Core API 与底层契约

| API / 类型 | 位置 | 说明 |
| :--- | :--- | :--- |
| `TypeSafeExperimentalConfig` | `Sources/CharkleCore/Contracts/MediaModels.swift:475-573` | `Codable` 向后兼容解码；含 `enabled`, `baseURL`, `model`, `enableClosedSetTagging`, `autoApplyHighConfidenceTags`, `highConfidenceTagThreshold`, `suggestedTagThreshold` 及其他场景开关 |
| `TypeSafeModelInfo` | `Sources/CharkleCore/Contracts/MediaModels.swift:620` | `testTypeSafeConnection` 返回的可用模型信息 |
| `engine.typeSafeConfig()` | `Sources/CharkleCore/LiveCharkleEngine.swift:4342-4344` | 读取 SQLite `app_state["typeSafeConfig"]` |
| `engine.saveTypeSafeConfig(_:apiKey:)` | `Sources/CharkleCore/LiveCharkleEngine.swift:4346-4369` | 自动 trim/默认 `baseURL` & `model`、钳制全部阈值、写入/清空 Keychain（`apiKey == nil` 保持不变，`""` 删除密钥）、写库 `typeSafeConfig` |
| `engine.hasStoredTypeSafeKey()` | `Sources/CharkleCore/LiveCharkleEngine.swift:4371-4373` | 检查 Keychain 中是否存在 `ai.typesafe.systemone` |
| `engine.testTypeSafeConnection(config:apiKey:)` | `Sources/CharkleCore/LiveCharkleEngine.swift:4375-4390` | 优先使用草稿密钥，留空回退 Keychain，调用 `GET /v1/models`（超时 20s） |
| `engine.enrichAssetsWithCloudAI(ids:)` | `Sources/CharkleCore/LiveCharkleEngine.swift:3937-4130` | 自动加载 `aiConfig` + `typeSafeConfig` + Keychain 密钥，执行两阶段漏斗（最多 20 候选）+ `320px` JPEG + 单请求多 `Noul` 分类；按 `autoApplyHighConfidenceTags` 写入正式 `tags`（HLC sync op）或 `suggestedTags`；有 `aiDescription` 时跳过 VLM；冷启动 `< 3` 候选且 0 命中时才回退 VLM 开放标签 |
| `engine.aiConfig()` | `Sources/CharkleCore/Contracts/CoreServiceProtocols.swift` | 读取云端 VLM 配置，与 `typeSafeConfig` 组合决定最终门控与引擎标签 |

---

## 4. API 密钥、Keychain 存储与网络要求

### 4.1 Keychain 存储机制（iOS / iPadOS 实况核查）

- **实现位置**：`Sources/CharkleCore/Intelligence/KeychainStore.swift:4-81`、`Sources/CharkleCore/Intelligence/IntelligenceEngine.swift:66-71, 150-158`。
- **存储坐标**：`kSecClassGenericPassword`，`kSecAttrService = "com.charkle.app.secrets"`，`kSecAttrAccount = "ai.typesafe.systemone"`，`kSecAttrAccessible = kSecAttrAccessibleAfterFirstUnlock`，`accessGroup = nil`。
- **iOS 兼容性结论**：
  1. `KeychainStore` 已做好跨平台编译保护（`#if os(macOS) SecCopyErrorMessageString ... #else "Keychain error \(status)."`，行 73-77），在 iOS/iPadOS 18+ 上可直接读写，无需额外 Entitlements（`ios/CharkleMobile/CharkleMobile.entitlements` 仅有 App Group，主 App 私有 Keychain 默认可用）。
  2. **密钥仅保存在本机 Keychain，不通过 `/.charkle/` 同步，也不开启 iCloud Keychain 同步**（与 macOS/iOS 上 Google OAuth / WebDAV 凭据安全边界一致）；因此每台 iOS/iPadOS 设备需在设置页独立填入一次 API 密钥，UI 应明确注明「密钥仅加密存于本机钥匙串，不随云盘同步」。
  3. **Share Extension 无需访问此密钥**：分享扩展仅做快速入队/深度链接交接，不直接调 TypeSafe，因此无需配置 `keychain-access-groups`。
  4. **清除密钥能力**：`saveTypeSafeConfig(_:apiKey:)` 当 `apiKey == ""` 时删除 Keychain 条目，`apiKey == nil` 时保留旧密钥；UI 应提供「清除已保存密钥」按钮（带二次确认）而不要把空输入框直接当删除，防止修改开关时误删密钥。

### 4.2 网络与传输要求

- **HTTPS / ATS 策略**：
  - `TypeSafeSystemOneClient.init`（`Sources/CharkleCore/Intelligence/TypeSafeSystemOneClient.swift:193-208`）强制所有远程地址使用 `https://`（仅允许 `http://localhost`、`127.0.0.1`、`::1`）；`ios/CharkleMobile/Info.plist` 无 ATS 放宽，完全匹配默认 `https://api.typesafe.ai`。
  - **移动端注意**：真机上 `http://localhost` 无法指向局域网电脑代理；若用户使用自定义中转服务，文案需提示「自定义地址需使用 HTTPS」。
- **单次请求载荷与超时**：
  - 每次 `POST /v1/systemone` 上传 1 张 `320px` 长边 JPEG（约 15–35 KB）+ 最多 20 条精简 `Noul` 指令，请求头携带 `Authorization: Bearer <apiKey>` 与 `TypeSafe-Danger-Zone-Images: true`，超时 `45s`（模型测试 `GET /v1/models` 超时 `20s`）。
  - 在蜂窝网络下流量极省（每 100 张仅约 2–3 MB），但批量大队列仍需提供**可随时停止**的进度条与后台切换保护。
- **App 退后台与断网处理**：
  - 批量重打标进行中若用户切后台，`URLSession.shared` 正在传输的请求会在挂起后超时失败；建议：
    - 开始批量任务时向 `UIApplication.shared.beginBackgroundTask` 申请短时后台保活（收尾自动 `endBackgroundTask`），或在被系统终止前优雅 `cancelRetagging()`；
    - 断网/401/429 错误绝不静默吞掉，将首个可读错误透传至 `RetagBatchOutcome.finished(..., firstError:)` 并以 `.warning` / `.error` Toast 展示。

---

## 5. iPhone vs iPad UI 交互方案

### 5.1 设置入口：`MobileSettingsView` → `AI 智能与自动打标`

- **路由扩展**：在 `ios/CharkleMobile/Views/MobileSettingsView.swift:4-6` 扩展 `MobileSettingsRoute`：
  ```swift
  enum MobileSettingsRoute: Hashable, Sendable {
      case sync
      case aiTagging
  }
  ```
- **一级入口行（位于「云端同步」与「外观与画廊」之间，或紧跟「云端同步」之后）**：
  - 标题 `"AI 与自动打标"`，图标 `sparkles`，副标题动态反映状态：
    - 已启用且有密钥：`"TypeSafe 闭集打标已开启（\(model)）"`（若开启自动应用可加 `"，自动应用 ≥\(pct)%"`）
    - 已启用但缺密钥：`"已开启但未填写 API 密钥"`（警示色）
    - 未启用：`"未启用，点击配置 TypeSafe 闭集打标"`
- **二级页面 `MobileAITaggingSettingsView`（原生 SwiftUI `Form`，iPhone 全页 Push / iPad 在 Settings Sheet 内 Push，两者一致且自动适配）**：
  1. **服务与连接分组**：
     - `Toggle("启用 TypeSafe 闭集打标", isOn: $draft.enabled)`
     - `SecureField(hasKey ? "已保存在本机钥匙串（留空不变）" : "粘贴 TypeSafe API 密钥…", text: $apiKeyDraft)`（配 `.textInputAutocapitalization(.never)` / `.autocorrectionDisabled()`，iPhone 键盘提交收起）
     - 模型输入 + 若已拉取 `typeSafeModels` 则提供原生 `Menu` 快速切换（默认 `jev-latest`）
     - 「测试连接」按钮（运行中显示 `ProgressView` + `"测试中…"`，成功显示绿色反馈 `"连接成功，发现 N 个模型"`，失败显示具体报错）
     - 折叠区「自定义服务地址」：`TextField("https://api.typesafe.ai", text: $draft.baseURL)`（键盘类型 `.URL`）
     - 若已存密钥：次级破坏性按钮「清除已保存密钥」（带 `confirmationDialog`）
     - Footer 明确说明密钥仅加密存于本机钥匙串、不随云盘同步，且远程自定义地址需 HTTPS。
  2. **闭集自动打标规则分组**（`draft.enabled` 开启时展开）：
     - `Toggle("启用闭集自动打标", isOn: $draft.enableClosedSetTagging)`（Footer 简述：仅从素材库已有规范标签中判定，不产生编造标签）
     - 当 `draft.enableClosedSetTagging` 开启时：
       - `Toggle("高置信度自动应用为正式标签", isOn: $draft.autoApplyHighConfidenceTags)`
       - 滑块「高置信度阈值」（`0.70...0.95`，步进 `0.02`，等宽百分比，仅当开启自动应用时显示，或常驻并标注「低于此值进入推荐标签」）
       - （可选折叠「高级阈值」）「推荐标签阈值」（`0.30...min(0.85, draft.highConfidenceTagThreshold)`，步进 `0.02`，改动高阈值时自动向下钳制）
     - 同步暴露在 iOS 上真实生效的 TypeSafe 能力开关：`Toggle("语义搜索精排", isOn: $draft.enableSemanticSearch)`（与 `MobileAppStore.swift:1047` 已接入的语义搜索直接联动）。
  3. **保存策略**：顶部导航栏右侧或表单底部提供「保存」按钮（或者开关自动即时保存、密钥/URL 变动显式点击「保存」——**推荐与 macOS `AISettingsPane` 一致：提供显式「保存」按钮 + 未保存密钥提示**，避免每次键入字符频繁写 Keychain）。

### 5.2 单张与批量重打标入口（iPhone vs iPad）

1. **单张入口（iPhone + iPad 一致）**：
   - 保留现有 3 个上下文/更多菜单入口：`AssetDetailView.swift:563`、`MasonryGalleryView.swift:2922`、`MobileCompactIndexGalleryView.swift:1106`。
   - **新增检查器直达入口**：在 `DetailInspectorPanel` 的「标签」板块（`AssetDetailView.swift:3686-3810`）增加紧凑操作条：
     - 空闲态：次级按钮 `Label("AI 闭集打标", systemImage: "sparkles")`（使用 `MobileButtonStyle(.standard, size: .xs, fullWidth: true)`；若 `store.isEnriching(assetID: asset.id)` 显示行内 `ProgressView` + `store.enrichEngineLabel` + 红色 `"停止"` 按钮）。
     - 若未配置 TypeSafe 与云端 AI：点击后提示 Toast `"请先在「设置 → AI 与自动打标」中开启并配置密钥"`，并附带 Toast Action `"去设置"` 一键跳转设置页！
   - 推荐标签回流：打标完成后若未开启自动应用，新生成的闭集推荐标签立即出现在 `AssetDetailView.swift:3758-3792` 的「推荐标签」区，支持点击单个 `+ 标签` 或「全部采纳」。
2. **批量入口（多选模式 `multiSelectFloatingDock`）**：
   - **`MasonryGalleryView.swift:2352-2455`**：
     - **iPad（`!isCompact` 宽底栏）**：在 `multiSelectFloatingDock` 直接放置独立按钮 `Label("AI 打标", systemImage: "sparkles")`（或进行中切为 `ProgressView + "\(store.enrichEngineLabel) \(completed)/\(total)"` + 红色 `"停止"` 按钮）。
     - **iPhone（`isCompact` 窄底栏）**：底栏空间有限（已有 全选 / 已选 / 情绪板 / 移动 / `…`），将 `"AI 闭集打标（N 项）"` 放在 `multiSelectFloatingDock` 的 `Menu` 顶部第一项（`selectedAssetIDs.isEmpty` 时禁用）；一旦开始批量打标，**自动退出多选遮挡并在底部 Toast 上方/或主画廊顶部浮现紧凑的全局打标进度条胶囊**（展示 `ProgressView` + `"Jev 闭集打标 3/12"` + 红色 `"停止"` 按钮），这样 iPhone 与 iPad 在批量打标期间都能继续浏览画廊并随时一键取消！
   - **`MobileCompactIndexGalleryView.swift`**：复用 `MasonryGalleryView` 托管的同一 `multiSelectFloatingDock`（或确认紧凑视图多选是否走同一浮栏），天然同步获得批量入口。

---

## 6. 持久化与状态管理设计

### 6.1 持久化位置（零新建存储文件）

- **配置 JSON**：沿用 Core `LibraryDatabase` `app_state["typeSafeConfig"]`（由 `engine.typeSafeConfig()` / `engine.saveTypeSafeConfig(_:apiKey:)` 读写）。
- **API 密钥**：沿用 Core `KeychainStore`（`service: "com.charkle.app.secrets"`, `account: "ai.typesafe.systemone"`）。
- **打标结果**：由 `engine.enrichAssetsWithCloudAI(ids:)` 事务内写入 `AssetRecord.tags`（启用 `autoApplyHighConfidenceTags` 时记录标准 HLC op 跨端同步）与 `AssetRecord.suggestedTags`。

### 6.2 `MobileAppStore` 新增状态与方法

在 `ios/CharkleMobile/Stores/MobileAppStore.swift` 新增：
- **配置状态**：
  - `var typeSafeConfig: TypeSafeExperimentalConfig = TypeSafeExperimentalConfig()`
  - `var hasStoredTypeSafeKey: Bool = false`
  - `var typeSafeModels: [TypeSafeModelInfo] = []`
  - `var isTestingTypeSafe: Bool = false`
  - 方法：`loadTypeSafeState() async`, `saveTypeSafeConfig(_ config: TypeSafeExperimentalConfig, apiKey: String?) async -> Bool`, `clearTypeSafeKey() async -> Bool`, `testTypeSafeConnection(config: TypeSafeExperimentalConfig, apiKey: String?) async -> Result<[TypeSafeModelInfo], Error>`
- **重打标进度与取消状态（对齐 macOS `LibraryStore`）**：
  - `enum MobileRetagOutcome: Sendable, Equatable`（`.aiDisabled`, `.cancelled(completed: Int, total: Int)`, `.finished(succeeded: Int, failed: Int, total: Int, firstError: String?)`）
  - `var enrichingAssetIDs: Set<UUID> = []`
  - `var enrichCompletedCount: Int = 0`
  - `var enrichTotalCount: Int = 0`
  - `var enrichEngineLabel: String = ""`
  - `var isEnrichingTags: Bool { enrichTotalCount > 0 || !enrichingAssetIDs.isEmpty }`
  - `@ObservationIgnored private var retagTask: Task<MobileRetagOutcome, Never>?`
  - `@ObservationIgnored private var activeRetagBatchID: UUID?`
  - 重构 `retagAssets(_ ids: [UUID], includeLocalAnalysis: Bool = false) async -> MobileRetagOutcome`（以及 `cancelRetagging()`）：
    - 门控与 macOS 100% 一致：`canUseJevClosedSet = tsConfig.enabled && tsConfig.enableClosedSetTagging && hasTSKey`；`guard aiConfig.provider != .disabled || canUseJevClosedSet else { return .aiDisabled }`。
    - 并发度：`let concurrency = min(canUseJevClosedSet ? 4 : 2, total)`（或 iPad `6` / iPhone `4`，兼顾低内存与高吞吐），使用 `withTaskGroup` 滑动窗口逐张调用 `engine.enrichAssetsWithCloudAI(ids: [assetID])`。
    - 每张完成即时通过 `applyHydratedAsset(item)` 刷新列表与检查器，全部结束后 `await reloadAll()` 刷新标签计数（`tagCounts`）并在有云端后端时触发静默同步 `syncNow(quiet: true)`。

---

## 7. 边界情况与防护

1. **冷启动空标签库（`< 3` 个候选标签）**：
   - Core 在 `LiveCharkleEngine.swift:3980` 当库内可用候选标签为空时跳过 Jev，且若无 VLM 配置则单张 `enrichAssetsWithCloudAI` 返回 `[]`。
   - iOS 端需给出明确引导文案（例如当 `canUseJevClosedSet && aiConfig.provider == .disabled && tagCounts.isEmpty` 时提示 `"素材库暂无已有标签，请先手动为少量素材添加常用标签后再启用闭集打标"`），避免用户误以为故障。
2. **仅剩孤立标签（`count == 1`）的漏斗过滤**：
   - 当库内已有 `>= 12` 个复用标签时，Core 会自动忽略 `count == 1` 的孤立标签；若当前素材已经打齐了全部候选标签，Core 返回空变更属于正常命中（不算报错，应在结果统计或文案上区分「无新标签需补充」与真实网络错误）。
3. **重复点击批量打标 / 并发重入**：
   - 启动新批次前先取消旧 `retagTask`，并通过 `activeRetagBatchID` 守卫 `defer` 清理，避免竞态把新批次的 `enrichTotalCount` 清零。
4. **回收站素材与已删除素材**：
   - 发起打标前过滤 `isTrashed == true` 的资产；单张在详情页或上下文菜单中对回收站素材隐藏「AI 重新打标」。
5. **非图像类素材（纯文档 / 音频 / 无封面链接）**：
   - `LiveCharkleEngine.loadVisualGroundingPayload` 无图时以 `imageData: nil` 仅凭标题/备注评估；但如缺少缩略图且标题空泛，可能返回 0 命中，UI 不应崩溃。
6. **密钥留空保存 vs 清除密钥**：
   - 修改开关或阈值后保存时，若 `apiKeyDraft.trimmingCharacters(...).isEmpty`，必须传 `apiKey: nil` 保留 Keychain 既有密钥；只有用户显式点击「清除密钥」才传 `apiKey: ""`。
7. **阈值联动钳制**：
   - 当用户调低 `highConfidenceTagThreshold` 使其小于 `suggestedTagThreshold` 时，UI 端同步向下收紧 `suggestedTagThreshold`（与 Core `LiveCharkleEngine.swift:4356-4358` 保持一致）。
8. **iOS 后台切换与电源/内存**：
   - 使用 `UIApplication.shared.beginBackgroundTask(withName: "charkle.retag")` 保护正在执行的短批次；若系统回调过期处理器，主动调用 `cancelRetagging()` 并保留已完成项的已落库标签。

---

## 8. 测试与验证策略

### 8.1 SwiftPM 单元测试与源码契约测试（`Tests/CharkleTests/`）

1. **复用与扩展 `Tests/CharkleTests/TypeSafeVisualGroundingTests.swift`**：
   - 现有测试已完整验证 Core 层 `TypeSafeExperimentalConfig` 默认值/解码/钳制、`classifyClosedSetTags` 零幻觉、两阶段漏斗、`autoApplyHighConfidenceTags` 晋升与 VLM 跳过（第 840-920 行）。
   - 新增 iOS 接线契约测试，源码读取断言以下内容：
     - `ios/CharkleMobile/Stores/MobileAppStore.swift`：包含 `typeSafeConfig`、`hasStoredTypeSafeKey`、`saveTypeSafeConfig(`、`testTypeSafeConnection(`、`canUseJevClosedSet`、`enrichEngineLabel`、`cancelRetagging()`、`Jev 闭集打标`、`enrichAssetsWithCloudAI(ids: [assetID])`。
     - `ios/CharkleMobile/Views/MobileSettingsView.swift` & `MobileAITaggingSettingsView.swift`：包含 `MobileSettingsRoute.aiTagging`、`enableClosedSetTagging`、`autoApplyHighConfidenceTags`、`highConfidenceTagThreshold`、`testTypeSafeConnection`、`SecureField`。
     - `ios/CharkleMobile/Views/MasonryGalleryView.swift` & `AssetDetailView.swift`：包含多选批量重打标入口、检查器内单张重打标入口及 `cancelRetagging()` 停止按钮。
2. **必跑既有红线测试 `Tests/CharkleTests/MobileUIParityRegressionTests.swift`**：
   - 校验新增 `MobileAITaggingSettingsView.swift` 与修改后的设置/画廊/检查器文件 100% 满足零 `·`、零紫罗兰色、`>= 12pt` 字阶与同心圆角约束。

### 8.2 构建与验证命令

```bash
# 1. 运行 TypeSafe 闭集核心 + iOS 源码契约 + 移动端规范红线测试
swift test --scratch-path /tmp/charkle-ios-jev-tests --filter "TypeSafeVisualGroundingTests|MobileUIParityRegressionTests"

# 2. iOS / iPadOS 模拟器完整编译检查
xcodebuild -project ios/CharkleMobile.xcodeproj \
  -scheme CharkleMobile \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/charkle-ios-jev-dd \
  CODE_SIGNING_ALLOWED=NO build
```

---

## 9. 有序实施清单（含规模评估 S / M / L）

| 序号 | 任务项 | 涉及文件 | 规模 | 依赖 |
| :--- | :--- | :--- | :--- | :--- |
| 1 | **`MobileAppStore` TypeSafe 配置与密钥管理**：加载/保存/清空 Keychain 密钥与连接测试（`typeSafeConfig`, `hasStoredTypeSafeKey`, `typeSafeModels`, `isTestingTypeSafe`），并在 `bootstrap()` / `loadSyncAndStorageState()` 中刷新 | `ios/CharkleMobile/Stores/MobileAppStore.swift` | **S** | 无 |
| 2 | **`MobileAppStore` 闭集重打标引擎升级**：重构 `retagAssets(_:)` 为与 macOS `LibraryStore.retagAssetsWithCloudAI` 对齐的门控（`ai.provider != .disabled || canUseJevClosedSet`）、并发 `TaskGroup`、实时 `enrichEngineLabel` / `enrichCompletedCount` / `enrichTotalCount`、`cancelRetagging()`、`UIApplication` 后台保活及 `MobileRetagOutcome` 错误透传 | `ios/CharkleMobile/Stores/MobileAppStore.swift` | **M** | #1 |
| 3 | **iOS/iPadOS 设置页入口与配置表单**：扩展 `MobileSettingsRoute.aiTagging`，新增 `MobileAITaggingSettingsView`（启用总开关、Keychain 密钥输入/清除、模型选择、连接测试、闭集打标/高置信度自动应用/阈值滑块、语义搜索精排、自定义 HTTPS 地址）并注册到 `CharkleMobile.xcodeproj` | `ios/CharkleMobile/Views/MobileSettingsView.swift`, 新 `ios/CharkleMobile/Views/MobileAITaggingSettingsView.swift`, `ios/CharkleMobile.xcodeproj/project.pbxproj` | **M** | #1 |
| 4 | **单张/批量打标 UI 与可取消进度条**：在 `DetailInspectorPanel` 标签板块新增单张重打标按钮与进行中状态；在 `MasonryGalleryView.multiSelectFloatingDock` 新增批量「AI 打标」入口；在 `RootShellView`（或 `MasonryGalleryView`）新增全局可取消悬浮进度条；未配置时 Toast 带「去设置」直达动作 | `ios/CharkleMobile/Views/AssetDetailView.swift`, `ios/CharkleMobile/Views/MasonryGalleryView.swift`, `ios/CharkleMobile/Views/RootShellView.swift` | **M** | #2, #3 |
| 5 | **契约测试与双构建验证**：在 `TypeSafeVisualGroundingTests.swift` 补充 iOS 接线断言，跑通 `swift test` 与 `xcodebuild` iOS 模拟器构建 | `Tests/CharkleTests/TypeSafeVisualGroundingTests.swift` | **S** | #1–#4 |
