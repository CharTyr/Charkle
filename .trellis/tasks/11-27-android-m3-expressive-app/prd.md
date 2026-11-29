# Charkle Android（Material 3 Expressive）分期实施蓝图

- **决策锁定（2026-11-27）**：
  1. **架构**：方案 A — 原生 Kotlin + Jetpack Compose（Material 3 1.5.0 Expressive）+ 复用 `windows/crates/charkle-core`（UniFFI）。
  2. **范围**：全量对齐 `ios/CharkleMobile` v1.5.0，并补齐 Android 原生采集红利（`ShareReceiveActivity`、通知栏磁贴、Glance 桌面微件、折叠屏/平板自适应）。
  3. **视觉策略**：双区色彩 — 主画廊/情绪板/目录绝对中性克制（`#F6F6F5` / `#141517` + 钴蓝默认强调色），单图沉浸预览与收件箱聚焦台按作品主色实时驱动 M3 Expressive 动态主题（附一键原色校对）。
- **规范锚点**：
  - [`.trellis/spec/android/m3-expressive-design-system.md`](../../spec/android/m3-expressive-design-system.md)
  - [`.trellis/spec/android/index.md`](../../spec/android/index.md)

---

## Phase 0：工具链、Rust UniFFI 桥接与 M3 Expressive 地基

- **目标**：打通「Rust `charkle-core` → `libcharkle_android.so` → Kotlin Compose App → 真机/模拟器运行」全链路，验证视觉体系原语。
- **交付物**：
  1. 本地开发环境就绪（JDK 17+、Android SDK Platform 36 + Build-Tools + NDK、`rustup` + `aarch64-linux-android` / `x86_64-linux-android` + `cargo-ndk`）。
  2. 新建 `android/rust/charkle-android-ffi/`：桥接 `LiveCharkleEngine` 打开库、读取概览/素材/文件夹、触发同步、事件监听回调、Android Keystore `SecretVault` 回调接口；编写 Rust 集成测试验证 `/.charkle/` 读写与 Windows/macOS 一致。
  3. 新建 `android/` Gradle (Kotlin DSL + Version Catalog) 工程，接入 Compose BOM + `material3:1.5.0` + `material3-adaptive` + `MaterialKolor` + Coil 3 + Media3。
  4. 落地 `designsystem/` 核心原语：`CharkleExpressiveTheme`（Zone A）、`ArtworkDynamicExpressiveTheme`（Zone B）、`ExpressiveFloatingNavBar`、`ConnectedButtonGroup`、`SegmentedListGroup`、`MiniatureEmptyState`、以及 48 枚双色 SVG 转 `VectorDrawable`。
- **验收标准**：`./android/scripts/verify-android.sh` 一键编译 Rust `.so` + 生成 UniFFI Kotlin 绑定 + 编译安装 Debug APK，在模拟器/真机上流畅展示 Design System Playground 与真实加载的本地样本库。

---

## Phase 1：核心日常闭环（画廊 + 作品主色 Quick Look + 收件箱 + 采集分享 + 云同步）

- **目标**：达到「装上真机每天顺手用」的完整核心闭环。
- **交付物**：
  1. **自适应主外壳（Phone / Foldable / Tablet）**：手机端悬浮胶囊底栏 + 伴生搜索/采集形变 FAB；目录与筛选分段圆角抽屉（2 列快选 + 可折叠文件夹树 + 智能文件夹 + 标签云）。
  2. **高密度纯图瀑布流**：确定性虚拟化布局、锚定双指捏合缩放（`1..5` / `2..7` 列）、滑动多选与批量操作连接工具条、长按菜单、下拉刷新同步。
  3. **作品主色沉浸预览（Quick Look）**：`SharedTransitionLayout` 共享元素缩放 + Predictive Back；无遮挡垂直布局 + 胶片条 + 旋转/镜像 + 评分 + 视频/GIF/波浪音频/PDF/网页/小红书/X/GitHub 富预览 + **一键原色校对模式** + 检查器 BottomSheet（EXIF / AI Prompt / 色板 / 标签 / 备注 / 目录 / 离线置顶）。
  4. **收件箱双模清理**：`逐张归档`（作品主色动态融合 + 自动推荐目录 + 手势/一键归档/跳过/回收）⇄ `瀑布流` 切换。
  5. **多源采集与系统分享接收**：相册多选、相机、SAF 文件、剪贴板、链接/社媒图集解析 + 独立透明底窗 `ShareReceiveActivity`（从任意 App 一键分享入库选目录）。
  6. **多后端双向同步与设置中心**：Google Drive（Custom Tabs PKCE OAuth + 共享目录）、WebDAV、本地/SAF 同步目录；同步进度 `LinearWavyProgressIndicator`；LRU 缓存上限与离线管理；外观设置（暗色/浅色/跟随系统、控件可选跟随壁纸取色、原色校对默认项）。
- **验收标准**：与 macOS / Windows 接入同一 Google Drive 或 WebDAV 素材库双向同步无损收敛；小红书/X/相册通过 Android 系统分享入库并实时同步回桌面端。

---

## Phase 2：深度搜图、视觉相似、离线 OCR 与大屏生产力

- **目标**：补全专业视觉检索与平板/折叠屏完整桌面级体验。
- **交付物**：
  1. **底部变形 4 模搜索与筛盘**：全文/CJK/拼音/ML Kit 离线 OCR 检索；10 枚标定色块 + 自定义色轮 + `#RRGGBB` 输入 + CIELAB 容差滑块（`极近/相近/宽泛`）；格式/纵横比/评分/排序筛选；Quick Jump 快速跳转。
  2. **相似素材检索**：单图检查器 `相似素材` Tab，复用 `charkle-core` 视觉描述子与色板相似度计算。
  3. **平板与折叠屏完整双栏/三栏**：`NavigationSuiteScaffold` + 常驻侧栏 + 320dp 同步检查器 + 外接键盘快捷键（`Ctrl+N/F/J`、`Space`、`1..9` 收件箱快归档）。
  4. **后台增量同步**：`WorkManager` 按电量/网络条件周期静默同步。

---

## Phase 3：情绪板工作室、Pinterest 无限空间与 Android 原生特色

- **目标**：100% 追平 iOS v1.5.0 创作与灵感探索能力，并超越平台原生体验上限。
- **交付物**：
  1. **情绪板列表与工作室**：1:1 读写 `/.charkle/boards/<UUID>.json`；自由画布（平移缩放、节点拖移/四角缩放/旋转/镜像/锁定/层级）与自动排版（均衡/杂志/紧凑）切换；5 套便签、6 色分组框、板内色卡带、连线、触控/手写笔墨水；「在素材库中定位」高亮脉冲与返回 Toast；高清 PNG、PureRef `.pur`、`.charkleboard` 导出分享。
  2. **Pinterest 无限空间探索**：复用 `charkle-core::pinterest`；120Hz 全向 2D 无限画布（锚定双指连续缩放）；快选模式、购物车式「托盘」、Pin 详情与相似 Pin 浮层、WebView 登录与按 Board 批量导入。
  3. **Android 专属原生红利**：下拉通知栏 Quick Settings Tile（一键收剪贴板/速拍）+ Jetpack Glance M3 Expressive 桌面灵感微件。
