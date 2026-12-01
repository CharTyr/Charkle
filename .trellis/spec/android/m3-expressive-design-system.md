# Charkle Android — Google Material 3 (M3 Expressive + M3 Adaptive) 设计与代码规范

> **适用范围**：`android/app/src/main/java/com/charkle/android/`（原生 Kotlin + Jetpack Compose 客户端，覆盖手机、折叠屏与 Android 平板）。  
> **上位基准**：根 [`DESIGN.md`](../../../DESIGN.md)、[`./index.md`](./index.md)、[`../cross-platform/index.md`](../cross-platform/index.md)。

---

## 1. Scope / Trigger

- **触发条件**：新增或修改 `android/app/` 下的主题（`designsystem/`）、自适应导航外壳（`ui/shell/`）、业务页面（`ui/gallery`、`ui/sidebar`、`ui/search`、`ui/inbox`、`ui/detail`、`ui/capture`、`ui/moodboard`、`ui/pinterest`、`ui/settings`）或桌面微件（`system/InspirationGlanceWidget.kt`）。
- **设计总纲（同魂不同壳）**：
  1. **90-95% 高纯度中性画布**：主画廊与情绪板画布锁死纯中性底色（Light `#F5F5F6` / Dark `#141518`），严禁将全屏染成糖果色洗；默认主强调色锁定工作室钴蓝（Light `#2A60E0` / Dark `#5B8DEF`），严禁紫罗兰色相（`270-330 deg`）。
  2. **原生 Android 操作逻辑优先**：遵循单手大拇指热区、全屏边缘预测式返回（Predictive Back）、长按震动进入上下文多选顶栏、单图未放大下拉缩放关闭、收件箱左右滑卡分拣、以及全屏分级设置路由，绝不照搬桌面窗口边框或底部状态栏。
  3. **禁用中点分隔符**：所有可见文案、副标题、统计摘要与本文档均禁止使用中点符号拼接，统一使用空格、`/` 或 `、`。

---

## 2. Signatures (Theme, Components & Navigation Contracts)

- **主题与色彩入口**（`designsystem/CharkleM3Theme.kt`）：
  - `@Composable fun CharkleM3Theme(appearanceMode: CharkleAppearanceMode, followSystemAccentOnControls: Boolean, useWallpaperWorkspaceTint: Boolean, content: @Composable () -> Unit)`
  - `fun sanitizeNonVioletSystemSeed(sourceHex: String?): String?`
  - `fun deriveFluentAccentPalette(sourceHex: String?, isDark: Boolean): FluentAccentPalette`（WCAG `>= 4.5:1` 对比度强制校准）
  - `fun computeAmbientTintAlpha(isDark: Boolean, variant: AmbientTintVariant, colorProofingEnabled: Boolean = false): Float`（Inspector `0.06f/0.10f`，QuickLook `0.10f/0.14f`，原色校对 `0f`）
- **M3 Expressive 与 Adaptive 核心原语**（`designsystem/M3ExpressiveComponents.kt`）：
  - `@Composable fun M3FloatingNavigationBar(...)`（手机端 `< 600dp` 底部悬浮 4 栏胶囊 + 伴生形变 `+` 采集 FAB，支持随滚动自动平滑隐藏/显现）
  - `@Composable fun M3AdaptiveNavigationRail(...)`（中屏 `600..839dp` 与大屏折叠态 `80dp` 侧边导航轨）
  - `@Composable fun M3ConnectedButtonGroup(actions: List<M3ConnectedAction>, ...)`（外端胶囊圆角 `24dp`、内侧相邻角 `6dp -> 18dp` 按压/选中弹簧形变）
  - `@Composable fun M3SegmentedCardGroup(...)`（Android 16 分段圆角列表卡片：外角 `20dp`、相邻内角 `4dp`、项间距 `2dp`）
  - `@Composable fun M3ExpressiveProgressBar(progress: Float?, ...)`（`LinearWavyProgressIndicator`，开启系统减弱动画时自动降级为直线进度条）
- **主导航标签契约**（`store/CharkleAppStore.kt`）：
  - `enum class PrimaryTab { Library, Browse, Inbox, Moodboards }`（`素材库` / `目录` / `收件箱` / `情绪板`）

---

## 3. Contracts (Responsive Breakpoints & Gesture Logic)

| 屏幕宽度档位 | 导航结构 | 检查器与设置呈现 | 核心手势契约 |
| :--- | :--- | :--- | :--- |
| **Compact (`< 600dp`)** | 素材库顶栏左上角 Charkle 应用图标 + 右上角统一「视图与筛选」入口（含浏览范围快切与最近双目录回弹）+ 底部悬浮 `M3FloatingNavigationBar`（4 栏）+ 右侧 `+` 采集 FAB；**禁用左侧滑出抽屉** | 单图检查器采用两段式吸附（`PartiallyExpanded` / `Expanded`）`28dp` `ModalBottomSheet`；设置为全屏分级页面 | 侧滑边缘 100% 留给系统返回；画廊下滑隐藏底栏、上滑唤出；长按进入上下文多选顶栏 + 底部连接操作组 |
| **Medium (`600..839dp`)** | 左侧常驻 `80dp` `M3AdaptiveNavigationRail`（含顶部采集 FAB）+ 顶栏胶囊搜索触发器 | 右侧按需停靠 `320dp` 圆角 `AssetInspectorPanel` 辅助面板；设置自动切换为左 `248dp` 分类轨 + 右详情双栏 | 支持双指锚定缩放瀑布流列数（`2..7` 列）与收件箱卡片横向滑动归档 |
| **Expanded (`>= 840dp`)** | 左侧可折叠 `268dp` M3 常驻导航侧栏（收起时退化为 `80dp` `M3AdaptiveNavigationRail`） | 右侧常驻可开关 `320dp` `AssetInspectorPanel`；设置采用全屏双栏 List-Detail | 与桌面端保持目录树、面包屑与多选批处理能力 1:1 对齐，但去除桌面窗口框与底部状态条 |

### 页面级关键交互契约
1. **统一搜索与筛盘（`ui/search/SearchAndFilterSheet.kt`）**：
   - 顶栏 `🔍` 打开全屏原生 M3 Search View，同一输入框实时联动 `0ms` 快速跳转、全文/拼音/OCR 检索与本地画面语义检索；零输入态直接展示 10 枚工作室色板与快捷入口。
   - 画廊顶栏右上角 `Tune` 图标打开统一「视图与筛选」`ModalBottomSheet`，不弹软键盘即可一站式切换浏览范围（全部/最近/未打标签/回收站/文件夹与最近双目录回弹）、`瀑布流 / 紧凑列表`、列数密度、排序与色差/属性筛选。
2. **单图沉浸预览（`ui/detail/AssetDetailScreen.kt`）**：
   - 当 `scale <= 1.02f` 且单指纵向位移主导（`abs(dy) > abs(dx) * 1.25f`）时触发下拉缩放关闭，背景透明度随位移平滑衰减；超过 `115dp` 阈值释放即关闭，否则弹簧回位。
3. **收件箱聚焦分拣（`ui/inbox/InboxTriageScreen.kt`）**：
   - 卡片支持水平拖拽：右滑超过 `96dp` 归入智能推荐目录或最近访问目录（无目录时弹出目录选择面板），左滑超过 `-96dp` 跳至下一张。

---

## 4. Validation & Error Matrix

| 输入或状态条件 | 预期行为 |
| :--- | :--- |
| 系统动态壁纸主色落入紫罗兰区间（`270..330 deg` 且饱和度 `>= 0.14`） | `sanitizeNonVioletSystemSeed` 返回 `null`，自动回退至工作室钴蓝（`#2A60E0` / `#5B8DEF`） |
| 开启「壁纸柔和导航壳层底色」（`useWallpaperWorkspaceTint = true`） | 仅导航栏/侧栏应用低饱和染色，`background` 与画廊画布恒定锁死 `#F5F5F6` / `#141518` |
| 开启系统无障碍「移除动画」（`ANIMATOR_DURATION_SCALE == 0f`） | `M3Motion` 自动回退至 `snap()` / 短淡入淡出，波浪进度条与多边形加载器自动切换为标准静态线性/环形指示器 |
| 单图预览在已放大（`scale > 1.02f`）或双指缩放中纵向滑动 | 执行画布平移与边界钳制，**严禁误触发**下拉关闭手势 |
| 打开检查器抽屉或设置子页时触发系统侧滑返回 | 最内层 `BackHandler` 优先消费：先收起检查器 / 返回根设置页，再返回主工作区 |

---

## 5. Good / Base / Bad Cases

- **Good**：手机端单手在底部切换 `素材库 / 目录 / 收件箱 / 情绪板`，从屏幕左边缘右滑顺畅触发系统返回，不在左边缘误拉出侧滑抽屉；单图预览单指下拉丝滑退回画廊。
- **Base**：纯黑白壁纸或 Android 11 及以下机型开启「跟随系统动态色」时，稳定回退至工作室钴蓝且对比度满足 WCAG AA（`>= 4.5:1`）。
- **Bad（严禁）**：在手机端主界面塞入桌面式三层嵌套边框与 `36dp` 底部状态栏；在主画廊铺设壁纸粉紫动态底色；或使用 `4dp` WinUI 斜面按钮与模态弹窗承载多级设置。

---

## 6. Tests Required

- `CharkleFluentThemeTest`：
  - 断言默认钴蓝强调色与极端亮黄/深蓝种子经校准后对比度 `>= 4.5:1`；
  - 断言 `sanitizeNonVioletSystemSeed` 拦截紫罗兰色相并放行安全色相；
  - 断言 `buildM3ColorScheme` 在浅/深色下锁定 `#F5F5F6` / `#141518` 画布底色，且 `PrimaryTab` 固定为 4 栏结构；
  - 断言 `computeAmbientTintAlpha` 在开启原色校对时精确归零。
- `CharkleCoreHardeningTest` & `CharkleModelsTest`：
  - 保持 Keystore 自愈、媒体路径缓存、Google OAuth Loopback/PKCE 回调状态机、多后端配置合并与 Glance 微件采样防 OOM 全部绿灯。

---

## 7. Wrong vs Correct

#### Wrong（照搬桌面窗口结构并阻断 Android 左滑返回）
```kotlin
// 错误：在手机端使用左侧 ModalNavigationDrawer 作为唯一目录入口，并用 10dp 边框包裹画布
ModalNavigationDrawer(drawerContent = { DirectoryDrawerContent(...) }) {
    Box(Modifier.border(1.dp, strokeCard, RoundedCornerShape(10.dp))) {
        MasonryGalleryScreen(...)
    }
}
```

#### Correct（边缘到边缘中性画布 + 大拇指悬浮导航 + 独立目录页）
```kotlin
// 正确：无边框全出血画布 + 滚动联动底部 M3 4 栏胶囊导航与采集 FAB + 顶栏应用图标与右上角统一「视图与筛选」入口
Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
    Column(Modifier.fillMaxSize()) {
        M3AdaptiveTopBar(state = state, onOpenFilterAndView = { showViewAndFilterSheet = true }, ...)
        MasonryGalleryScreen(
            onBottomBarVisibilityChange = { isPhoneBottomBarVisible = it },
            modifier = Modifier.weight(1f)
        )
    }
    M3FloatingNavigationBar(
        destinations = navDestinations, // 素材库 / 目录 / 收件箱 / 情绪板
        visible = isPhoneBottomBarVisible,
        onClickCapture = { showCaptureSheet = true },
        modifier = Modifier.align(Alignment.BottomCenter)
    )
}
```
