# macOS 技术设计

## 边界

| 层 | 改动 | 说明 |
| :--- | :--- | :--- |
| `Sources/CharkleCore` | 新增 `Onboarding/QuickstartHints.swift`（仅 Foundation） | 提示 ID、资格判定、已看过记录；iOS 复用。遵守 `CharkleCore` 不引入 SwiftUI / 未加守卫 AppKit 的约束 |
| `Sources/CharkleCore` | 不删种子 | `seedSampleLibraryIfEmpty` 等保留到 iOS 子任务 |
| `Sources/CharkleApp/Stores` | `LibraryStore.bootstrap()` 去掉种子调用；新增 `QuickstartHintStore`（`@Observable @MainActor`） | 管理当前显示的提示与排队 |
| `Sources/CharkleApp/Views` | 精简 `OnboardingView`；新增 `QuickstartEmptyLibraryView`、`QuickstartHintCapsule`；`MainWindowView` 接线 | |
| `Sources/CharkleApp/CharkleAppEntry.swift` | 新增通用文件选择面板入口；DEBUG 专用启动参数 | |

不改数据库结构、同步协议、`.charkle` 线格式。

## 一次性提示（`QuickstartHints`）

```swift
public enum QuickstartHintID: String, CaseIterable, Sendable {
    case previewWithSpace = "h1.previewWithSpace"     // 桌面 H1
    case organizeWithContextMenu = "h2.contextMenu"   // 桌面 H2
    case jumpAnywhere = "h3.jumpAnywhere"             // 桌面 H3
    case longPressActions = "m1.longPress"            // 移动端 H1（iOS 子任务使用）
}

public struct QuickstartHintLedger {
    // UserDefaults 键：
    //   charkle.quickstart.eligibility  -> "eligible" | "ineligible"（只写一次）
    //   charkle.quickstart.seenHints    -> [String]
    public init(defaults: UserDefaults = .standard)
    public var eligibility: Eligibility?            // nil = 尚未判定
    public mutating func resolveEligibilityIfNeeded(isFreshUser: Bool)
    public func shouldOffer(_ id: QuickstartHintID) -> Bool   // eligible && !seen
    public mutating func markSeen(_ id: QuickstartHintID)
}
```

### 资格判定（父 PRD D6）

- 时机：`MainWindowView` 启动 task 中，`library.bootstrap()` / 刷新完成后、`presentOnboardingIfFirstLaunch()` 之前（`Sources/CharkleApp/Views/MainWindowView.swift:641` 一带）。
- `isFreshUser = !coordinator.hasCompletedOnboarding && 素材库为空`。
- 只在 `eligibility == nil` 时写入一次，之后永不改变：升级老用户（已完成引导）首次运行新版本即被判为 `ineligible`。
- "素材库为空"指整库素材数为 0，不受当前筛选影响；实现时确认 `LibraryStore` 中可用的整库计数（如 `allAssetsByID`），必要时新增只读的 `libraryAssetCount`。

### 触发与"做过即看过"

| 提示 | 触发 | 做过即看过 |
| :--- | :--- | :--- |
| H1 | `selectedAssetIDs` 从空变为非空 | 打开 Quick Look |
| H2 | 整库素材数从 0 变为 ≥1（任一入口成功入库） | 打开过素材右键菜单（`VirtualizedMasonryView` 菜单构建处通知） |
| H3 | 整库素材数首次 ≥ 20 | 打开快速跳转（`isJumpAnywherePresented` 置真） |

`QuickstartHintStore`：

- `activeHint: QuickstartHintID?`，`pending: [QuickstartHintID]`；同一时间一条，当前条消失 ~1.5 秒后再显示下一条。
- `offer(_:)` 先查 `ledger.shouldOffer`；`dismiss(_:reason:)` 一律 `markSeen`。
- 遇到向导、设置、Quick Look、快速跳转、情绪板工作室等覆盖层打开时暂停显示（沿用 `coordinator.isModalOverlayPresented` 一类现有判断）。

### 提示胶囊视图

- 放在 `MainWindowView` 主 `ZStack` 底部居中；位于多选浮动操作条之上方、与 toast 区域错开。
- 只有胶囊本身可点击（外围 `allowsHitTesting(false)`）；不参与键盘焦点，不进入 responder 链，因此空格、方向键仍由 `WindowKeyEventBridge` 处理。
- 「知道了」按钮 + 约 8 秒自动淡出；进出动画用 `CharkleMotion.accessible(...)` 并尊重减弱动态效果。
- 快捷键文本取 `GlobalHotkeyManager.displayString(...)` 或菜单当前绑定，不写死。

## 空库上手卡片

- 新文件 `Sources/CharkleApp/Views/QuickstartEmptyLibraryView.swift`，由 `emptyLibraryView`（`MainWindowView.swift:2897`）在"全部素材 + 无筛选 + 整库为空"时选用，其余分支不变。
- 入口：
  - 选择文件：在 `CharkleAppEntry` 运行时新增 `presentFileImportPanel(targetFolderID:)`（`NSOpenPanel`，图片 / 视频 / 文档 / 文件夹，多选），选中后走与主图库拖入相同的导入调用，从而遵守「拖入本地文件时」设置。实现前先定位主图库拖放导入的现有调用并复用，不新写导入逻辑。
  - 拖放：确认空状态区域是否已在主图库拖放目标内；若不在，为卡片加同一拖放处理。
  - 剪贴板：`onCollectClipboard`。托盘：与向导相同的 `onToggleNotchPreview` 闭包。扩展：`coordinator` 打开 `CharkleSettingsTab.extensions`。
- 视觉：`CharkleEmptyStateVignette(.emptyLibrary)` + 四个入口用现有卡片/按钮组件，宽度自适应窄窗口（窄于约 620pt 时两列）。

## 向导精简

- `OnboardingView.Step` 改为 `.storage`、`.notchShelf` 两项；步骤指示与 `navigate`/`goNext` 按新枚举调整。
- `.storage` 复用现有存储页（`selectStorageMode` 即时保存逻辑不变）并加欢迎语头部；`LocalImportModePicker` 保留。
- `.notchShelf` 由现有采集页裁剪而来：保留「预览一下」与「启用刘海托盘」开关，删去录屏权限、悬停自动展开、默认收纳目标、快捷键列表。
- 删除欢迎页、AI 页（含 `QuickAIPreset` 与 `applyAIPreset`）、外观页、完成页及只被它们使用的私有辅助函数；删除前逐个确认无其他引用。
- 末屏「开始使用」调用现有 `onFinish`（即 `completeOnboarding`）。

## 验证辅助（仅 DEBUG）

- 不得在开发机上移动或清空真实素材库与 UserDefaults 来模拟新用户。
- 在 `CharkleAppEntry.swift:63` 一带创建引擎处，DEBUG 构建读取启动参数 `-CharkleAppSupportDirectory <path>`，传给 `LiveCharkleEngine.make(appSupportDirectory:)`；配合 UserDefaults 参数域（如 `-charkle.hasCompletedOnboarding NO`、`-charkle.quickstart.eligibility ""`）模拟新 / 老用户。Release 构建不读取该参数。

## 兼容与回滚

- 新增 UserDefaults 键无迁移需求；回滚即还原提交，遗留键无害。
- 老用户：`hasCompletedOnboarding` 为真 → 不弹向导、资格判为 `ineligible`，界面除空库卡片外无变化（老用户库非空，看不到卡片）。
- iOS 仍可调用 Swift 核心种子 API，iOS 编译不受影响。
