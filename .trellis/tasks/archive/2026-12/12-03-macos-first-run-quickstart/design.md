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

- 不得在开发机上移动或清空真实素材库、UserDefaults、钥匙串条目来模拟新用户。
- DEBUG 构建读取启动参数 `-CharkleAppSupportDirectory <path>`（`CharkleRuntime.debugAppSupportDirectory`），传给 `CharkleEngineFactory.makeDefault(appSupportDirectory:)`；同一参数让 `KeychainStore.defaultService` 改用 `com.charkle.app.secrets.debug-isolated`，避免签名不同的调试二进制弹出钥匙串授权、或在 `save` 的 `errSecAuthFailed` 分支里删除并替换已安装应用的凭据。Release 构建两者都不生效。
- 完整的隔离实机验证流程（独立 bundle id、预置 `localOnly` 存储、用 `charkle mcp --library-dir` 导入素材、清理）见 `.trellis/spec/frontend/quality-guidelines.md`「Isolated GUI Verification」。

## 兼容与回滚

- 新增 UserDefaults 键无迁移需求；回滚即还原提交，遗留键无害。
- 老用户：`hasCompletedOnboarding` 为真 → 不弹向导、资格判为 `ineligible`，界面除空库卡片外无变化（老用户库非空，看不到卡片）。
- iOS 仍可调用 Swift 核心种子 API，iOS 编译不受影响。

## 动效编排（M5 / 父 PRD R5）

只用 `CharkleMotion` 已有 Token，全部经 `CharkleMotion.accessible(_:reduced:)` 包裹；不新增贝塞尔值，不用 `TimelineView` 常驻动画，只动 `opacity` / `offset` / `scaleEffect`。

| 时刻 | 入场 | 退场 / 衔接 | 减弱动态效果 |
| :--- | :--- | :--- | :--- |
| 向导两屏切换 | 新屏自前进方向 24pt 位移 + 淡入，`onboardingStepSlide`（280ms）；步骤胶囊沿用 `matchedGeometryEffect` | 旧屏反向 24pt + 淡出，`exitMd`（170ms）；后退方向镜像 | 仅交叉淡入淡出 `reducedMotionFade` |
| 向导结束 → 主界面 | — | 向导覆盖层淡出 + 缩放至 0.98，`enterLg`（280ms）；上手卡片在约 120ms 后开始分层显现，读作"向导让位、卡片接手" | 覆盖层直接淡出 |
| 上手卡片分层显现 | 插画 → 标题与说明 → 四个入口（每个间隔 40ms）→ 底部操作行；每层 `opacity 0→1` + `offset y 8→0`，`settleStrong`（220ms）；总时长 ≤ 520ms | — | 全部同时淡入，无位移、无间隔 |
| 侧栏切回"全部素材" | 属高频切页：不做分层显现，直接显示（或 `hoverPress` 级 120ms 淡入） | — | 同左 |
| 入口悬停 / 按压 | 悬停背景与描边微亮，`hoverPress`（120ms）；按压沿用 `CharkleTactileButtonStyle`（0.97） | — | 保留颜色变化，去掉缩放 |
| 拖放接收态 | 卡片描边转强调色 + 背景淡强调色，内容 `scaleEffect 1→1.01`，`settleStrong` | 离开时 `exitSm`（130ms）复原 | 只保留颜色变化 |
| 第一件素材入库 | 图库容器 `opacity 0→1`，`enterMd`（240ms），延迟约 80ms | 卡片 `opacity→0` + 缩放 0.97，`exitMd`（170ms）；只对容器做透明度，不让 SwiftUI 动画驱动 `VirtualizedMasonryView` 布局（遵守 `AGENTS.md` 零闪烁约束） | 直接交叉淡入淡出 |
| 提示胶囊 | `opacity 0→1` + `offset y 8→0` + 缩放 0.96→1，`enterSm`（180ms） | `opacity→0` + `offset y 4`，`exitSm`（130ms）；自动淡出同此 | 仅淡入淡出 |
| 托盘介绍示意 | 进入该屏后播放一次：一张小卡片沿弧线移向顶部刘海轮廓，刘海以 `notchMorphSpring` 展开接住再收回，总长 ≤ 1.2s，然后静止；重新进入该屏会重播 | — | 显示静态示意图，不播放 |

走查时按 `DESIGN.md` §8 视觉与动效门禁逐项核对（含"减弱动态效果"与"降低透明度"）。
