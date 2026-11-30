# Charkle Android — Windows 11 Fluent 2 设计系统规范

> **设计定位**：以 Windows 11 Fluent 2 的克制建筑秩序、微斜面 1dp 边框、高纯度中性工作区与零视觉噪音交互为基准，在 Kotlin + Jetpack Compose 上 1:1 复刻 Charkle Windows 端的空间结构与细节手感，同时适配 Android 手机、折叠屏与平板的触控 ergonomics。  
> **对齐基线**：根 [`DESIGN.md`](../../../DESIGN.md)、Windows 端 [`.trellis/spec/windows/fluent2-design-system.md`](../windows/fluent2-design-system.md) 与 Android 架构契约 [`./index.md`](./index.md)。

---

## 1. 核心原则与禁区

1. **中性工作区优先，作品永远是唯一主角**：
   - 默认画廊底面始终为纯中性表面（Light `#F6F6F5` / `#F3F3F3`，Dark `#1B1C20` / `#141517`），绝不铺设全屏饱和色洗或糖果粉彩色卡片。
   - **禁止** Material 3 Expressive 的夸张造型与动效：`MaterialExpressiveTheme`、`MotionScheme.expressive()`、`MaterialShapes`（饼干/三叶草/锯齿多边形）、`LinearWavyProgressIndicator`、`LoadingIndicator`、`material-kolor` 全屏变色洗、大圆角胶囊底栏与分段大圆角堆叠卡片均已彻底移除。
   - **禁止紫罗兰系 UI 装饰色**：默认强调色与所有色板严禁落入 `OKLCH H 270°–330°`。
2. **克制的动态取色与柔和氛围光晕**：
   - **默认强调色**：工作室钴蓝（Light `#2A60E0` / Dark `#5B8DEF`），可选在设置中开启「控件跟随系统强调色」，系统取色经纯 Kotlin `deriveFluentAccentPalette` 强制校准至 WCAG AA `>= 4.5:1` 文本对比度。
   - **柔和壁纸工作区底色**（对应 Windows Mica Alt 壁纸渗色）：可在设置中开启，由 `deriveWorkspaceTintPalette` 施加极低饱和度（Light 约 4.5% / Dark 约 8%）渗色于壳层与侧栏，并内置单色/无彩色壁纸自动回落保护；画廊核心网格区仍严格保持色彩中立。
   - **作品主色柔和氛围光晕**（`computeAmbientTintAlpha`）：仅限两处极低不透明度环境光，绝不染色任何控件与文字：
     - **检查器顶栏渐变（Inspector）**：Light `6%` / Dark `10%`
     - **单图快速预览 / 收件箱径向微光（QuickLook）**：Light `10%` / Dark `14%`
     - 开启「原色校对（Color-Proofing）」后立即强制归零（`0%`），确保绝对色彩校准。
3. **无中点分隔排版规范**：
   - UI 元数据、状态栏、面包屑与提示语严禁使用中点（`·`）作为分隔符；统一使用清晰间距、斜杠（`/`）或中文顿号（`、`）。

---

## 2. 色彩与表面阶梯（`CharkleFluentTheme.kt`）

| 语义层级 | Light 模式 | Dark 模式 | 用途说明 |
| :--- | :--- | :--- | :--- |
| `railSurface` | `#F3F3F3` | `#141517` | 窗口壳层、顶部工具栏、侧边栏、手机停靠底栏、底部状态栏 |
| `canvasSurface` | `#F6F6F5` | `#1B1C20` | 瀑布流画布、情绪板列表、收件箱主舞台（圆角抬起容器） |
| `cardSolidSurface` | `#FFFFFF` | `#232428` | 设置卡片、检查器卡片、媒体卡片与情绪板卡片 |
| `elevatedSurface` | `#FFFFFF` | `#2A2B30` | 弹出菜单、WinUI ContentDialog 弹窗与快速跳转面板 |
| `acrylicSurface` / `acrylicBarSurface` | `#E8F8F8F7` / `#F2F6F6F5` | `#E025262B` / `#EB1C1D22` | Quick Look HUD、悬浮多选操作条、InfoBar 提示条、画布工具坞 |
| `controlFill` / `controlFillPressed` | `#B3FFFFFF` / `#80FFFFFF` | `#0FFFFFFF` / `#08FFFFFF` | 标准按钮、筛选芯片、输入框静息/按下态填充 |
| `strokeControl` / `strokeControlBevel` | `#0F000000` / `#29000000` | `#12FFFFFF` / `#1CFFFFFF` | WinUI 3 标志性 1dp 轮廓与方向性微斜面（亮色底缘略深 / 暗色顶缘微亮） |
| `strokeDivider` | `#0F000000` | `#12FFFFFF` | 1dp 极细发丝分隔线 |
| `accent` / `accentText` | `#2A60E0` / `#FFFFFF` | `#5B8DEF` / `#0B1220` | 导航激活指示条、主操作按钮、开关与焦点底线 |
| `success` / `warning` / `danger` | `#0F7B0F` / `#9D5D00` / `#C42B1C` | `#6CCB5F` / `#FCE100` / `#FF99A4` | 同步状态点、告警提示、危险确认操作 |

---

## 3. 几何圆角、排版与动效契约

- **严格收紧的 Fluent 2 圆角体系（`FluentRadii`）**：
  - 按钮 / 输入框 / 筛选芯片 / 导航行 / 色块：`4dp`（`ControlShape`）
  - 内联搜索框：`8dp`（`SearchShape`）
  - 卡片 / 媒体缩略图 / 分组卡片 / 抬起画布左上角：`8dp`（`CardShape`）
  - 浮层 HUD / 提示条 / 工具坞：`8dp`（`OverlayShape`）
  - 弹窗 / Quick Jump 命令面板：`10dp`（`DialogShape`）
  - 底部模态抽屉顶角：`12dp`
- **字体排印（`CharkleFluentTypography`）**：
  - 使用系统无衬线字体，标题紧凑克制（`headlineSmall = 18sp`、`titleMedium = 16sp`、`bodyMedium = 14sp`、`labelMedium = 12sp`）。
  - 所有计数、尺寸、像素分辨率与缓存数值统一启用 `fontFeatureSettings = "tnum"` 等宽数字排版。
- **克制加速曲线（`FluentMotion`）**：
  - 统一采用 WinUI 3 快速减速曲线 `CubicBezierEasing(0f, 0f, 0f, 1f)`：微交互 `83ms`、常规切换 `167ms`、展开过渡 `250ms`、退场 `135ms`；无弹簧回弹过冲，并响应系统 `reduceMotion` 自动归零时长。

---

## 4. 自适应导航壳层（`AdaptiveRootShell.kt`）

### 4.1 手机端（`< 600dp`）
1. **顶部工作区栏**：左侧抽屉切换按钮（`FluentIconButton`）+ 中央内联 `8dp` `FluentWorkspaceSearchBar`（含 0ms 快速跳转入口）+ 右侧快速采集与设置入口。
2. **圆角画布舞台**：居中承载画廊 / 收件箱 / 情绪板内容，上方由 1dp 发丝线与壳层分离。
3. **底部停靠 Fluent 导航栏（`FluentPhoneBottomBar`）**：
   - 取消旧版悬浮胶囊岛与 112dp 底部留白；采用贴底 `railSurface` + 1dp 顶部分隔线。
   - 激活项底部显示标志性 `18dp × 3dp` 强调色指示条；收件箱仅显示克制中性等宽数字计数，禁止高饱和角标。
   - 右侧集成紧凑同步状态点按钮，点按打开同步诊断浮层。
4. **左侧滑出抽屉（`ModalNavigationDrawer`）**：直接复用 Windows 分组导航结构（主导航、最近访问两目录快速回弹、智能文件夹、层级文件夹树、热门标签与底部同步摘要）。

### 4.2 平板 / 折叠屏端（`>= 600dp`）
1:1 复刻 Windows 11 三栏桌面工作台：
1. **顶部 `48dp` 紧凑工作区栏**：侧栏折叠按钮 + 范围面包屑 + 内联 `FluentWorkspaceSearchBar` + 采集 / 检查器开关 / 设置按钮。
2. **三栏主区域**：
   - **左栏**：可折叠 Fluent `NavigationView`（展开 `248dp` / 收起 `68dp` 图标轨），激活行左侧带 `3dp × 16dp` 垂直强调色指示条。
   - **中栏**：左上角 `8dp` 圆角抬起画布（`canvasSurface` + `1dp` 轮廓），提供瀑布流 / 紧凑列表切换、内联展开式视觉筛选条与多选悬浮 Acrylic 操作条。
   - **右栏**：可收放 `300dp` 停靠式检查器（`AssetInspectorPanel`），顶部 6%/10% 柔和主色渐变、点击复制标签文本与独立 `×` 删除、内联标签补全、默认折叠的 `详细信息`（EXIF 与 AI 生成参数）及 `相似素材` 标签页。
3. **底部 `36dp` 全宽状态栏（`FluentWorkspaceStatusBar`）**：左侧显示等宽数字素材总数或当前已选数量，右侧显示实时同步状态点与摘要。

---

## 5. 核心组件映射（`FluentComponents.kt`）

| Windows 端组件 | Android Compose 对等实现 | 关键视觉特征 |
| :--- | :--- | :--- |
| `Button.tsx` (5 变体) | `FluentButton` (`Accent/Standard/Subtle/Danger/Acrylic`) | `4dp` 圆角、`fluentControlElevation` 微斜面边框、`0.98f` 按压缩放 |
| `WorkspaceSearch.tsx` | `FluentWorkspaceSearchBar` | `36dp` 高、`8dp` 圆角、焦点 `accent` 边框、内置清空与跳转入口 |
| `SegmentedControl.tsx` | `FluentSegmentedControl` | `4dp` 凹槽轨道 + 抬起 `cardSolidSurface` 选中滑块 |
| WinUI `ToggleSwitch` | `FluentToggleSwitch` | `40dp × 20dp`，关闭空心描边、开启强调色填充、按压水平拉伸拇指 |
| `SidebarView.tsx` NavRow | `FluentNavItemRow` | `38dp` 高、左侧 `3dp × 16dp` 垂直激活条、静谧中性计数 |
| `SettingsChrome.tsx` | `FluentSectionCard` + `FluentSettingsRow` + `FluentCardDivider` | `8dp` 统一卡片 + 1dp 内缩发丝分隔线；平板自动切分 184dp 左轨双栏设置 |
| `ModalShell.tsx` | `FluentDialogShell` | `10dp` ContentDialog 弹窗、底部带 `railSurface` 按钮区 |
| `ToastHost.tsx` | `FluentInfoBarToast` | `8dp` Acrylic 浮层通知条，支持 Info / Success / Warning / Error 语义色与撤销按钮 |
