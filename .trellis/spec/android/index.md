# Charkle Android 架构与工程契约（Kotlin + Compose + Rust Core）

> **适用范围**：`android/`（Kotlin / Jetpack Compose UI 与 Android 平台适配层）及 `android/rust/charkle-android-ffi/`（面向 Android 的 UniFFI 桥接层）。  
> **前置必读**：[`DESIGN.md`](../../../DESIGN.md)、[`fluent2-design-system.md`](./fluent2-design-system.md)、[`cross-platform/index.md`](../cross-platform/index.md)。

---

## 1. 总体架构：原生 Compose UI（Windows 11 Fluent 2）+ 共享 Rust `charkle-core`

遵循与 iOS 端（共享 Swift `CharkleCore`）完全一致的**「统一核心 + 原生高性能壳层」**策略，Android 直接复用仓库中成熟且平台无关的 [`windows/crates/charkle-core`](../../../windows/crates/charkle-core/Cargo.toml)（内置 `rustls-tls` 与 `bundled` SQLite，零 Windows 系统依赖），UI 层全面采用与 Charkle Windows 端对齐的 **Windows 11 Fluent 2** 视觉与交互语言：

```text
┌─────────────────────────────────────────────────────────────────────────┐
│                    android/app  (Kotlin + Jetpack Compose)              │
│  ┌──────────────────────┐ ┌─────────────────────┐ ┌──────────────────┐  │
│  │ Windows 11 Fluent 2  │ │ Adaptive Shell      │ │ Android Native   │  │
│  │ CharkleFluentTheme   │ │ Phone Docked Bar /  │ │ ShareActivity /  │  │
│  │ FluentComponents     │ │ Tablet 3-Pane +     │ │ QS Tile / Glance │  │
│  │ Neutral + Soft Glow  │ │ 300dp Inspector     │ │ Media3 / Coil 3  │  │
│  └──────────┬───────────┘ └──────────┬──────────┘ └────────┬─────────┘  │
│             └────────────────────────┼─────────────────────┘            │
│                             CharkleAppStore (StateFlow)                 │
│                                      │                                  │
│                 UniFFI Generated Kotlin Bindings + Callbacks            │
│        (AndroidSecretVault / NativeOcr / WebSnapshot / WorkManager)     │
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
- 若因 Android 平台能力（如自定义 URI Scheme PKCE Google OAuth 或 SAF 目录桥接）需向 `charkle-core` 增加通用辅助方法，必须保持纯平台无关、附带单元测试，并确保 `charkle-core` 零编译警告。

---

## 2. 技术栈与目标版本

| 维度 | 选型 | 理由与约束 |
| :--- | :--- | :--- |
| **SDK / 语言** | `minSdk = 26` (Android 8.0+), `targetSdk = 36`, `compileSdk = 37`, Kotlin `2.3.x`, AGP `9.1.x` | 完整支持 `enableEdgeToEdge`、Adaptive Icons、Predictive Back 与现代 Android 权限模型 |
| **UI 框架与设计系统** | Jetpack Compose + 稳定版 `androidx.compose.material3:material3:1.5.0`（不依赖实验性 M3 Expressive API）+ 自建 `CharkleFluentTheme` 与 `FluentComponents` | 1:1 复刻 Windows Fluent 2 的 `4dp/8dp/10dp` 圆角、微斜面边框、WinUI 3 控件、平板三栏工作台与手机停靠底栏 |
| **动态色彩与氛围光** | 纯 Kotlin 移植 Windows `theme.ts` 算法（`deriveFluentAccentPalette` WCAG >= 4.5:1 校准、`deriveWorkspaceTintPalette` 低饱和度壁纸底色、`computeAmbientTintAlpha` 6%/10% 与 10%/14% 柔和微光） | 零第三方重色彩库依赖；画廊底面恒定保持纯中性，单图预览支持一键「原色校对」关闭全部微光 |
| **图片与媒体** | **Coil 3**（直连本地与同步缓存，支持静态图、SVG、GIF/WebP 动图）+ **AndroidX Media3 (ExoPlayer)** 视频/音频播放 + `PdfRenderer` PDF 预览 | 高帧率瀑布流与列表双视图流畅加载，严禁在滑动中主线程解码大图或执行 FFI/磁盘 IO |
| **Rust 跨编译** | **UniFFI 0.29** + `cargo-ndk` 编译 `arm64-v8a`（真机必选）与 `x86_64`（模拟器） | 自动生成类型安全、支持 `suspend` 协程的 Kotlin 异步接口与事件回调 |
| **平台能力桥接** | • `SecretVault` → Android Keystore 加密存储<br>• `GoogleOAuth` → AndroidX `CustomTabsIntent` + 自定义回调 Scheme PKCE (`S256`)<br>• 后台同步 → AndroidX `WorkManager` + Photo Picker + SAF (`ACTION_OPEN_DOCUMENT_TREE`) | 无缝接入 `charkle-core::traits`，遵循 Android 作用域存储规范 |

---

## 3. 工程目录结构

```text
android/
├── build.gradle.kts / settings.gradle.kts / gradle/libs.versions.toml
├── scripts/
│   ├── build-rust-android.sh          # cargo-ndk 编译 .so + uniffi-bindgen 生成 Kotlin 绑定
│   ├── verify-android.sh              # Rust 单测 + 跨编译 + Kotlin 单测 + Debug APK 编译检查
│   └── build-release-android.sh       # Release .so + R8 混淆与资源裁剪 APK
├── rust/
│   └── charkle-android-ffi/
│       ├── Cargo.toml                 # cdylib + rlib，依赖 ../../../windows/crates/charkle-core
│       └── src/
│           ├── lib.rs                 # UniFFI AndroidEngineHandle、事件流回调、SecretVault 桥接
│           ├── dto.rs                 # 面向 Kotlin 的稳定轻量记录/枚举 DTO
│           └── oauth.rs               # Android Custom Tabs PKCE 授权 URL 生成与回调换取 Token
└── app/
    └── src/
        ├── main/
        │   ├── AndroidManifest.xml    # MainActivity + ShareReceiveActivity + OAuthRedirect + QSTile + GlanceWidget
        │   ├── res/                   # Adaptive Icon、透明分享主题、中英文字符串资源
        │   └── java/com/charkle/android/
        │       ├── CharkleApplication.kt
        │       ├── MainActivity.kt
        │       ├── core/              # CharkleRepository、AndroidSecretVaultImpl、Models
        │       ├── store/             # CharkleAppStore (StateFlow、近期双目录快切、媒体路径无锁缓存)
        │       ├── designsystem/      # CharkleFluentTheme、FluentComponents、CharkleDuotoneIcon、
        │       │                      # MiniatureEmptyState、AssetMediaResolver
        │       ├── ui/
        │       │   ├── shell/         # AdaptiveRootShell (平板三栏工作台+状态栏 / 手机顶栏+停靠底栏+抽屉)
        │       │   ├── gallery/       # MasonryGalleryScreen (瀑布流/紧凑列表双视图 + 内联视觉筛选条 + 回收站条)
        │       │   ├── inbox/         # InboxTriageScreen (柔和微光分拣卡 + 一键归档条 + 网格双模)
        │       │   ├── detail/        # AssetDetailScreen (中性 Quick Look + 原色校对 + 300dp 检查器) + RichMediaViewers
        │       │   ├── search/        # QuickJumpDialog (0ms 命令面板) + SearchAndFilterSheetContent
        │       │   ├── sidebar/       # DirectoryDrawerSheet (完整导航树 + 68dp 折叠图标轨)
        │       │   ├── capture/       # CaptureSheet + ShareReceiveActivity + SharedContentParser
        │       │   ├── moodboard/     # MoodboardsScreen + MoodboardStudioScreen (自由/自动排版+墨水+导出)
        │       │   ├── pinterest/     # PinterestExploreScreen (2D 无限画布 + 托盘 + 按板批量导入)
        │       │   └── settings/      # SettingsSheet (平板双栏/手机分组) + MultiBackendSyncSheet
        │       └── system/            # QuickCaptureTileService + InspirationGlanceWidget + CharkleSyncWorker
        └── test/
            └── java/com/charkle/android/
                ├── CharkleCoreHardeningTest.kt
                ├── CharkleModelsTest.kt
                └── CharkleFluentThemeTest.kt
```

---

## 4. 与 Windows / 桌面端核心体验对齐矩阵

| 模块 | Windows Fluent 2 桌面端能力 | Android Fluent 2 实现映射 |
| :--- | :--- | :--- |
| **导航与工作区外壳** | 顶部 `48dp` 栏（面包屑 + 内联搜索 + 工具）+ 可折叠左侧导航轨 + 圆角抬起画布 + 300dp 右检查器 + 底部状态栏 | 平板/折叠屏 1:1 三栏工作台 + `FluentWorkspaceStatusBar`；手机端顶部内联搜索工作区栏 + 左滑出同构抽屉 + 贴底 `FluentPhoneBottomBar` |
| **画廊与视图切换** | 瀑布流 / 紧凑列表双视图、列数密度调节、内联可展开视觉筛选条、子文件夹快捷带、回收站一键恢复与清空、多选操作条 | `MasonryGalleryScreen` 完整实现双视图、`FluentInlineVisualFilterBar`、子目录快捷芯片、回收站工具条与 Acrylic 多选操作条 |
| **目录与快速回弹** | 静谧中性数字计数（收件箱无红点）、最近两个文件夹一键来回切换、多级树折叠与颜色管理 | `DirectoryDrawerSheet` + `recordRecentFolderVisit` / `resolveRecentFolderBounceTarget` + `FluentDialogShell` 目录管理 |
| **搜索与快速跳转** | `Ctrl+J` 0ms 快速跳转面板 + 色板/HEX/容差/格式/比例/评分综合筛选 | `QuickJumpDialog` 命令面板 + `SearchAndFilterSheetContent` 10 色工作室色板与 CIELAB 容差滑块 |
| **收件箱清理** | 逐张聚焦归档 + 网格模式快捷目录归档条 + 智能目录推荐 | `InboxTriageScreen` 柔和微光舞台 + 一键原色校对 + 推荐目录快捷归档与网格 `InboxTriageBar` |
| **单图预览与检视器** | 中性背景 + 10%/14% 柔和微光、原色校对开关、4dp 胶片缩略条、300dp 检查器（6%/10% 顶栏微光、点击复制标签/独立移除、内联补全、默认折叠详细信息） | `AssetDetailScreen` + `AssetInspectorPanel` + `RichMediaViewers`（视频/音频/PDF/文本/GitHub/社媒） |
| **设置与多后端同步** | 左侧导航分栏设置（外观、云端同步、存储缓存、关于）+ Google Drive / WebDAV / 本地目录并行同步 | 平板双栏设置 + 手机分组卡片；支持壁纸柔和工作区底色、系统强调色校准、原色校对默认值、缓存上限 `1/2/4/8 GB` 与多后端实时测试 |
| **情绪板与探索空间** | 自由画布/自动排版、色板复制、便签/分组/连线/墨水、PNG & `.charkleboard` 导出；Pinterest 2D 无限空间与托盘导入 | `MoodboardsScreen` / `MoodboardStudioScreen` / `PinterestExploreScreen` 全部统一为 Fluent 2 Acrylic 浮层工具条与 `4dp/8dp` 控件 |

---

## 5. UniFFI 桥接与线程安全契约

1. **单 Tokio 运行时常驻**：`charkle-android-ffi` 内部维护全局共享的 `tokio::runtime::Runtime`，所有 IO / 同步 / 抓取 / 解析方法均以 UniFFI `async fn` 暴露给 Kotlin `suspend` 函数，绝不阻塞 Android 主线程。
2. **增量事件推送**：通过 UniFFI `callback_interface` (`EngineEventListener`) 将 `LiveCharkleEngine::subscribe_events()` 广播的 `SyncStatus`、`SyncProgressiveMetadata`、`SyncProgressiveThumbnails`、`LibraryChanged`、`AssetEnriched`、`BoardUpdated` 实时桥接到 Kotlin `MutableSharedFlow`，驱动 UI 渐进刷新。
3. **主线程零磁盘 IO**：`CharkleAppStore` 内部通过无锁 `MediaPathCache` 在 `Dispatchers.IO` 预热缩略图与原图路径，Compose 渲染与列表滑动期间严禁同步调用 `File.exists()` 或 FFI 阻塞方法。
4. **Google OAuth Android 回调契约**：支持导入 Google Cloud Console 的 `client_secret.json` 或直接粘贴 Client ID，使用 RFC 8252 PKCE (`S256`) 通过 Chrome Custom Tabs 完成授权并写入 `AndroidSecretVault`（Android Keystore 加密），严禁使用嵌入式 WebView 登录 Google 账号。
