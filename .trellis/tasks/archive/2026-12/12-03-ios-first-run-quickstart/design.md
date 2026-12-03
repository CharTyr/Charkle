# iOS 技术设计

## 边界

| 层 | 改动 |
| :--- | :--- |
| `Sources/CharkleCore` | 删除种子 API 与 `SampleLibrarySeeder.swift`；复用 macOS 子任务新增的 `Onboarding/QuickstartHints.swift`（`QuickstartHintID.longPressActions`） |
| `Tests/CharkleTests` | 删除种子专测；新增测试专用夹具替代迁移测试中的种子调用 |
| `ios/CharkleMobile/Stores` | 删除 `seedSampleLibrary()`；新增提示状态（可并入 `MobileAppStore` 或独立 `@Observable` 小 store） |
| `ios/CharkleMobile/Views` | 空状态改造、移除两处设置入口、新增提示胶囊视图 |

不改数据库结构与同步协议。

## 删除顺序

1. 先移除 iOS 三处入口与 `MobileAppStore.seedSampleLibrary()`。
2. 确认 macOS 子任务已合入（`LibraryStore.bootstrap()` 不再调用种子）。
3. 删除协议方法、`LiveCharkleEngine` 实现、`PlaceholderEngine` 桩、`SampleLibrarySeeder.swift`；`rg "seedSampleLibrary|SampleLibrarySeeder"` 在 `Sources/`、`ios/` 中应无结果。
4. 迁移测试。

## 测试夹具

- 新文件 `Tests/CharkleTests/Support/SampleLibraryFixture.swift`（`@testable import CharkleCore`）。
- 优先用引擎公开 API 构造：创建文件夹（含 `Typography` 等 ≥4 个）、导入 ≥10 张程序生成的小 PNG（可沿用原 `SampleLibrarySeeder.renderPNG` 的绘制代码迁入夹具，或更简单的纯色图）、创建 ≥1 个情绪板。
- `MultiBackendAndAITests.swift:75` 改调夹具；后续断言（`migratedAssets >= 10`、`migratedFolders >= 4`、`migratedBoards >= 1`、`Typography` 目录存在）保持不变。
- 夹具只存在于测试目标，产品代码不可见。

## 空库上手卡片

- 在 `MasonryGalleryView.swift:2775` 一带 `default` 分支，按"全部素材 + 整库为空"选用新卡片；条件判断需用整库计数而非当前过滤结果。
- 相册 / 链接入口：给 `CaptureSheetView` 增加可选的初始焦点参数（相册 / 链接），从卡片打开时直接定位；不改采集面板其余行为。
- 已连接云端（`store.hasConnectedCloudBackend`）时同步入口显示为状态文字。

## 一次性提示

- 资格：首次判定时 `isFreshUser = 整库为空`；时机为 `MobileAppStore` 首次加载完成后。复用 `QuickstartHintLedger`（同一 UserDefaults 键，iOS 与 macOS 各自设备本地存储，不同步）。
- 触发：整库素材数从 0 变为 ≥1 且图库可见时 offer `longPressActions`。
- 做过即看过：卡片长按菜单出现时 `markSeen`（`MasonryGalleryView` 长按菜单处）。
- 视图：底部、标签栏之上的胶囊；`allowsHitTesting` 仅限胶囊；全屏界面（采集面板、Quick Look、设置、情绪板工作室）呈现时隐藏；尊重减弱动态效果。

## 兼容与回滚

- 删除核心 API 是破坏性改动，但所有调用方（macOS、iOS）都在本仓库并由本任务链收口；Windows / Android 用 Rust 核心，不受影响。
- 回滚：按"入口移除 / 核心删除 / 夹具迁移 / UI"分提交，可逐个还原。

## 动效编排（I4 / 父 PRD R5）

只用 `ios/CharkleMobile/DesignSystem/MobileTheme.swift` 中 `MobileMotion` 已有 Token，全部经 `MobileMotion.accessible(_:reduced:)` 包裹。

| 时刻 | 动效 | 减弱动态效果 |
| :--- | :--- | :--- |
| 上手卡片分层显现（启动后首次出现、库变空时） | 插画 → 标题与说明 → 入口逐个（间隔 40ms）；每层 `opacity 0→1` + `offset y 10→0`，`settleStrong`；切换 Tab / 文件夹回来时不重播 | 同时淡入 |
| 入口按压 | 沿用现有按压样式（`hoverPress`，缩放 0.97） | 去掉缩放 |
| 第一件素材入库 | 卡片 `opacity→0` + 缩放 0.97（`exitSm`），瀑布流 `opacity 0→1`（`enterMd`，延迟约 80ms），无布局跳动 | 交叉淡入淡出 |
| 提示胶囊 | 入场 `opacity` + `offset y 10→0`（`enterSm`）；退场 `exitSm`；轻扫可关闭，跟手后以 `gestureSpring` 收回 | 仅淡入淡出 |

与 macOS 参考实现的节奏保持一致；走查按 `DESIGN.md` §8 门禁。
