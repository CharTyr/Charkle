# Charkle Android 架构与工程契约（Kotlin + Compose M3 + Rust Core）

> **适用范围**：`android/`（Kotlin / Jetpack Compose Material 3 UI 与 Android 平台适配层）及 `android/rust/charkle-android-ffi/`（面向 Android 的 UniFFI 桥接层）。  
> **前置必读**：[`DESIGN.md`](../../../DESIGN.md)、[`m3-expressive-design-system.md`](./m3-expressive-design-system.md)、[`cross-platform/index.md`](../cross-platform/index.md)。

---

## 1. 总体架构：原生 Compose UI（Material 3 Expressive + Adaptive）+ 共享 Rust `charkle-core`

遵循与 iOS 端（共享 Swift `CharkleCore`）完全一致的**「统一核心 + 原生高性能壳层」**策略，Android 直接复用仓库中成熟且平台无关的 [`windows/crates/charkle-core`](../../../windows/crates/charkle-core/Cargo.toml)（内置 `rustls-tls` 与 `bundled` SQLite，零桌面系统依赖），UI 层采用符合原生 Android 操作直觉的 **Google Material 3（M3 Expressive + M3 Adaptive）** 视觉与手势体系：

```text
┌─────────────────────────────────────────────────────────────────────────┐
│                    android/app  (Kotlin + Jetpack Compose)              │
│  ┌──────────────────────┐ ┌─────────────────────┐ ┌──────────────────┐  │
│  │ Material 3 Expressive│ │ M3 Adaptive Shell   │ │ Android Native   │  │
│  │ CharkleM3Theme       │ │ Phone 4-Tab Pill +  │ │ ShareActivity /  │  │
│  │ Connected & Segmented│ │ FAB / Tablet Rail & │ │ QS Tile / Glance │  │
│  │ Neutral Studio Stage │ │ 320dp Inspector     │ │ Media3 / Coil 3  │  │
│  └──────────┬───────────┘ └──────────┬──────────┘ └────────┬─────────┘  │
│             └────────────────────────┼─────────────────────┘            │
│                             CharkleAppStore (StateFlow)                 │
│                                      │                                  │
│                 UniFFI Generated Kotlin Bindings + Callbacks            │
│        (AndroidSecretVault / Loopback+PKCE OAuth / WorkManager)         │
├──────────────────────────────────────┼──────────────────────────────────┤
│      android/rust/charkle-android-ffi (cdylib -> libcharkle_android_ffi)│
│   Tokio multi-thread runtime / UniFFI exports / Event stream callback   │
├──────────────────────────────────────┼──────────────────────────────────┤
│         windows/crates/charkle-core (Shared Platform-Agnostic Core)     │
│  SQLite+FTS5+Pinyin / CIELAB / /.charkle/ HLC Sync / GDrive+WebDAV+SAF  │
│  6-Platform Social & Universal Parser / EXIF+AI Prompt / Moodboard /    │
│  Pinterest Infinite Spatial Layout & Import / Smart Dedup / Thumbnails  │
└─────────────────────────────────────────────────────────────────────────┘
```

### 1.1 工作区解耦红线（绝不破坏 Windows 构建）

- `android/rust/charkle-android-ffi/` 作为独立 Rust crate（通过相对路径 `charkle-core = { path = "../../../windows/crates/charkle-core" }` 引用），**不修改 `windows/Cargo.toml` 的 workspace 成员列表**，确保 Windows 端 `cargo check` / `cargo test` 零额外依赖负担。
- 若因 Android 平台能力需向 `charkle-core` 增加通用辅助方法，必须保持纯平台无关、附带单元测试，并确保 `charkle-core` 零编译警告。

---

## 2. 技术栈与目标版本

| 维度 | 选型 | 理由与约束 |
| :--- | :--- | :--- |
| **SDK / 语言** | `minSdk = 26` (Android 8.0+), `targetSdk = 36`, `compileSdk = 37`, Kotlin `2.3.x`, AGP `9.1.x` | 完整支持 `enableEdgeToEdge`、Adaptive Icons、Predictive Back 与现代 Android 权限模型 |
| **UI 框架与设计系统** | Jetpack Compose + `androidx.compose.material3:material3:1.5.0` (`MaterialExpressiveTheme` + `MotionScheme.expressive()`) + `material3-adaptive-navigation-suite` | 原生 M3 连接按钮组、分段圆角列表卡片、波浪进度条、大拇指悬浮底栏与平板自适应侧轨/双栏 |
| **动态色彩与色准护栏** | 纯 Kotlin WCAG `>= 4.5:1` 强调色校准 + 紫罗兰色相拦截（`sanitizeNonVioletSystemSeed`）+ 作品柔和氛围微光（`computeAmbientTintAlpha` 6%/10% 与 10%/14%） | 零第三方重色彩库依赖；画廊与情绪板底面恒定保持高纯度中性（`#F5F5F6` / `#141518`），单图支持一键「原色校对」 |
| **图片与媒体** | **Coil 3**（静态图、SVG、GIF/WebP 动图）+ **AndroidX Media3 (ExoPlayer)** 视频/音频播放 + `PdfRenderer` PDF 预览 | 高帧率瀑布流与紧凑列表双视图流畅加载，严禁在滑动中主线程执行 FFI 或磁盘 IO |
| **Rust 跨编译** | **UniFFI 0.29** + `cargo-ndk` 编译 `arm64-v8a` 与 `x86_64` | 自动生成类型安全、支持 `suspend` 协程的 Kotlin 异步接口与事件回调 |
| **平台能力桥接** | `SecretVault` -> Android Keystore 加密存储；`GoogleOAuth` -> Chrome Custom Tabs Loopback/PKCE (`S256`) + `GoogleOAuthKeepAliveService`；后台同步 -> `WorkManager` + Photo Picker + 相机速拍 + SAF | 无缝接入 `charkle-core::traits`，遵循 Android 作用域存储规范 |

---

## 3. 核心功能与原生交互矩阵

| 模块 | 核心能力与原生 Android 交互设计 |
| :--- | :--- |
| **自适应主外壳 (`ui/shell/`)** | 手机端全出血中性画布 + 素材库顶栏左上角 Charkle 应用图标与右上角统一「视图与筛选」入口（含浏览范围快切与最近双目录切换）+ 滚动联动隐藏的底部 4 栏胶囊（`素材库 / 目录 / 收件箱 / 情绪板`）与 `+` 采集 FAB（零左滑抽屉冲突）；平板中屏 `80dp` `NavigationRail`、大屏可折叠 `268dp` 侧栏 + 右侧 `320dp` 检查器面板 |
| **画廊与多选 (`ui/gallery/`)** | `12dp` 纯图虚拟化瀑布流（双指锚定缩放 `1..5` / `2..7` 列）与紧凑列表双视图、下拉刷新同步、子范围/子目录快捷胶囊、回收站恢复/清空横幅；长按震动切换原生多选上下文顶栏（全选/取消）与底部 M3 连接批处理栏（移动、加标签、恢复、删除） |
| **目录浏览中心 (`ui/sidebar/`)** | 独立 `目录` 页承载 2x2 快速范围 Bento 网格、最近双目录一键切换、Pinterest 无限空间探索卡片、分段圆角多级文件夹树（新建/子目录/重命名/8 色标/删除）、智能文件夹与热门标签云 |
| **统一搜索与筛盘 (`ui/search/`)** | 全屏原生 M3 Search View（整合 `0ms` 快速跳转、全文/拼音/OCR 检索、本地画面语义检索与 10 色工作室色板/`#HEX`/色差滑块）+ 画廊右上角统一「视图与筛选」BottomSheet（整合浏览范围快切、布局、排序与视觉筛选） |
| **单图预览与检查器 (`ui/detail/`)** | 单指未放大纵向拖拽缩放关闭、Predictive Back、浮动 M3 胶囊顶栏与底部连接动作坞、一键原色校对、富媒体预览（视频/波浪音频/PDF/文本/GitHub/社媒）及两段式吸附 `28dp` M3 检查器（`素材信息` 与 `相似素材`） |
| **收件箱分拣 (`ui/inbox/`)** | 聚焦模式支持卡片**右滑归档至推荐/最近目录、左滑跳过下一张**手势与底部连接操作组；网格模式支持顶部快捷目录归档芯片带 |
| **全屏设置与同步 (`ui/settings/`)** | 全屏原生分级设置页（平板自动切换左列表右详情双栏），采用 M3 分段圆角卡片承载 Google Drive Loopback/PKCE 授权、WebDAV 连接测试、本地/SAF 同步目录、缓存上限（`1/2/4/8 GB`）与非置顶原图清理 |
| **情绪板、探索与系统入口** | `MoodboardsScreen`（`20dp` 拼贴卡 + 右下角扩展 FAB）、`MoodboardStudioScreen`（自由/自动排版、便签/分组/连线/墨水、PNG 与 `.charkleboard` 导出）、`PinterestExploreScreen`（2D 无限画布与托盘导入）、2x2 采集面板（相册/相机/文件/剪贴板/链接）、`ShareReceiveActivity`、快捷设置磁贴与 Glance 桌面微件 |

---

## 4. UniFFI 桥接与线程安全契约

1. **单 Tokio 运行时常驻**：`charkle-android-ffi` 内部维护全局共享 `tokio::runtime::Runtime`，所有 IO / 同步 / 抓取 / 解析方法均以 UniFFI `async fn` 暴露给 Kotlin `suspend` 函数，绝不阻塞 Android 主线程。
2. **增量事件推送**：通过 UniFFI `callback_interface` (`EngineEventListener`) 实时桥接 `SyncStatus`、`SyncProgressiveMetadata`、`SyncProgressiveThumbnails`、`LibraryChanged`、`AssetEnriched`、`BoardUpdated` 到 Kotlin 流驱动 UI 渐进刷新。
3. **主线程零磁盘 IO**：`CharkleAppStore` 通过无锁 `MediaPathCache` 在 `Dispatchers.IO` 批量预热缩略图与原图路径，列表滚动期间严禁同步调用 `File.exists()` 或 FFI 阻塞方法。
4. **Google OAuth Android 回调契约**：支持导入 `client_secret.json` 或粘贴 Client ID，使用 Loopback / PKCE (`S256`) 通过 Chrome Custom Tabs 完成授权（配 `GoogleOAuthKeepAliveService` 保活与手动回调兜底）并加密写入 Android Keystore，严禁使用嵌入式 WebView 登录 Google 账号。
