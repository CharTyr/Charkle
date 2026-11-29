# 跨端版本、功能对齐矩阵与协作待办（PLATFORM MATRIX）

> 本矩阵用于多人协作时的**进度对齐与需求交接**：清晰标注每个平台当前版本号、各项能力落地状态、共享核心影响面以及待认领的跨端对齐任务单。

---

## 1. 各平台与组件当前状态总览

| 平台 / 组件 | 代码目录 | 当前版本 | 底层技术栈 | 发布形态 |
| :--- | :--- | :--- | :--- | :--- |
| **macOS 原生端** | `Sources/` | **`v1.5.1`**（Build 13） | Swift 6.2 · SwiftUI + AppKit + Metal · `CharkleCore` | `Charkle-*-arm64.dmg` + 应用内自更新 |
| **iOS / iPadOS 原生端** | `ios/` | **`v1.5.1`**（Build 13） | Swift 6.2 · SwiftUI + UIKit · 共享 `CharkleCore` | Xcode / TestFlight / IPA |
| **Windows 原生端** | `windows/` | **`v1.5.1`** | Tauri v2 · Rust 1.85 (`charkle-core`) · React 19 Fluent 2 | `Charkle_*_x64-setup.exe`（NSIS）+ 应用内自更新 |
| **Android 原生端** | `android/` | **`v1.5.0-alpha01`**（已合入主干，持续迭代） | Kotlin · Jetpack Compose M3 Expressive · UniFFI 共享 `charkle-core` | Debug / Release APK（arm64-v8a / x86_64） |
| **Web / Cloudflare Workers** | `web/` | **`v1.0` + R4 / R2 演进** | TypeScript · Node.js `node:sqlite` + Hono + React 19 / Cloudflare DO + R2 | Docker 镜像 / Cloudflare Workers |
| **浏览器扩展** | `Resources/BrowserExtension/` | **`v1.4.0`** | Manifest V3（零构建 JS）+ macOS Safari `.appex` | 随桌面包内置 / Chromium 解压加载 |
| **Figma / FigJam 桥接** | `Resources/FigmaPlugin/` ≡ `web/figma-plugin/` | **`v1.0`** | Figma Plugin API (`dynamic-page`) | 随桌面与 Web 包内置 |
| **CLI & MCP Server** | `Sources/CharkleCLI/`、`windows/crates/charkle-cli/`、`web/packages/server/` | **Pure MCP v2（10 工具）** | JSON-RPC 2.0 双通道 `stdio` + Streamable HTTP `/api/v1/mcp` | `charkle-cli` / `charkle-cli.exe` / `npm run mcp` |

---

## 2. 全平台核心功能对齐矩阵

图例：`✅` 已合入 `main` | `🚧` 开发/对齐中 | `📋` 已出任务单待认领 | `—` 平台不适用

| 能力模块 | macOS (`main`) | iOS/iPadOS (`main`) | Windows (`main`) | Android (`alpha`) | Web / CF Workers |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **纯图虚拟化瀑布流 & 锚定双指/滚轮缩放** | ✅ | ✅ | ✅ | 🚧 | ✅ |
| **多画廊视图（瀑布流 / 等高 / 胶片 / 3D 环 / 紧凑索引）** | ✅（5 视图含 Metal 3D 环与紧凑索引） | ✅（瀑布流 + 预览胶片 + 紧凑索引） | ✅（4 视图含 3D 环；紧凑索引 📋） | 🚧（瀑布流 + 胶片条） | ✅（3 视图） |
| **文档版本历史（`历史版本`）、原生 Office/PDF 解析与多模态差异/双向合并** | ✅ | ✅ | 🚧（已落地多格式 Office/ODF/`IFilter` 文本预览与文档元信息隔离；版本栈/差异合并 📋） | 📋 | 📋 |
| **收件箱清理台（快捷键 / 逐张归档 / 推荐目录 / 版本栈原子性）** | ✅（`1–9` 闪电归档） | ✅（逐张归档 / 瀑布流双模） | ✅（`1–9` 闪电归档） | 🚧（手势归档 + 作品主色融合） | ✅ |
| **统一搜图（FTS5 + 拼音 + 离线 OCR + CIELAB 筛色 + 相似图）** | ✅（Apple Vision） | ✅（Apple Vision） | ✅（WinRT OCR + 本地指纹） | 🚧（ML Kit + Rust 指纹） | ✅（FTS5 + 颜色） |
| **Quick Look 全格式预览、左侧放大/影院模式与 8 类格式规则** | ✅（同步 300pt 检查器 + 影院隐藏栏） | ✅（原图缩放 + Office/差异预览） | ✅（同步 300px 检查器 + 影院隐藏栏） | 🚧（Zone B 作品主色 + 原色校对） | ✅（同步 300px 检查器） |
| **视频书签（YouTube / B站 / 抖音）与通用网页批量提取** | ✅ | ✅ | ✅ | 🚧（复用 Rust Core） | 📋 |
| **抖音社媒/视频同步（900×1440 竖卡）+ 未知平台无损容错** | ✅ | ✅ | ✅ | 🚧（复用 Rust Core） | 📋 |
| **视频书签零下载内联流式播放 + 设当前帧为封面** | ✅ | ✅ | ✅ | 📋 | 📋 |
| **视频工作台（原位绑定/可回收缓存、NLE 片段标注、高画质认证/工具链）** | ✅ | 📋（共享 `CharkleCore` 已就绪） | ✅ | 📋（复用 Rust Core） | 📋 |
| **统一悬停提示、手打标签实时联想与 Drive 零变更快速短路** | ✅ | ✅（Sync Core） | 📋 | 🚧 | 📋 |
| **TypeSafe Jev 零幻觉闭集自动打标（VLM 跳过加速）** | ✅ | ✅（Core 能力） | ✅ | 🚧（复用 Rust Core） | 📋 |
| **双模情绪板工作室（自动 ⇄ 自由、便签、分组、连线、手绘）** | ✅ | ✅ | ✅ | 🚧 | ✅ |
| **情绪板互通导出（高清 PNG / `.charkleboard` Figma / PureRef `.pur`）** | ✅（全部 3 种） | ✅（全部 3 种） | ✅（全部 3 种） | 🚧（复用 Rust Core） | ✅（PNG + `.charkleboard`） |
| **Pinterest 无限 2D 空间浏览器、托盘与按板批量导入** | ✅ | ✅ | ✅ | 🚧（复用 Rust Core） | — |
| **无 AI 全媒体智能去重（8 类媒体、保最高质量、无损合并）** | ✅ | ✅（Core 能力） | ✅ | 🚧（复用 Rust Core） | 📋 |
| **`.eaglepack` / `.library` 素材包无损导入** | ✅ | ✅（Core 能力） | ✅ | 🚧（复用 Rust Core） | 📋 |
| **多后端 `/.charkle/` 同步（GDrive / iCloud / WebDAV / Local + 片段 HLC 合并）** | ✅（含 `gdirect`） | ✅（含 iCloud 原生容器） | ✅（含 Win iCloud / `gdirect`） | 🚧（GDrive / WebDAV / SAF） | ✅（GDrive / WebDAV / R2） |
| **平台原生零摩擦采集** | ✅（3 档刘海浮窗 + 全局截图/剪贴板） | ✅（Share Extension + 相册/相机） | ✅（顶边抽屉 + OLE 拖出 + 全局截图） | 🚧（ShareActivity + 磁贴 + 微件） | ✅（浏览器扩展 / 拖拽） |
| **同机免密浏览器扩展桥接（7 平台社媒批量采集，含抖音 `v1.4.0`）** | ✅（Safari + Chromium） | — | ✅（Chromium / Edge） | — | ✅（REST Token 连接） |
| **Pure MCP v2（10 工具双通道 `stdio` + Streamable HTTP + `rollback_run`）** | ✅（`charkle-cli`） | — | ✅（`charkle-cli.exe`） | — | 🚧（见 Pure MCP v2 任务单） |

---

## 3. 共享核心与跨端耦合速查表

多人协作时，修改下表左列路径**必须**通知或验证右列所有受影响端：

| 修改路径 | 直接受影响端 | 必须遵守的兼容约束 |
| :--- | :--- | :--- |
| `Sources/CharkleCore/` | **macOS** + **iOS/iPadOS** | 平台条件编译 `#if os(macOS)` / `#if os(iOS)`、禁止 `import SwiftUI`、向后兼容 `Codable` |
| `windows/crates/charkle-{types,media,core}/` | **Windows** + **Android** | 零 Win32/Tauri 依赖、通过 `traits/mod.rs` 注入平台能力、保持 `charkle-core` 对 `charkle-types` / `charkle-media` 的 `pub use` 兼容导出与 Android UniFFI 编译畅通 |
| `/.charkle/` 线协议（`SyncOperations` / `swift_codec`） | **全部 5 端** | Cocoa Reference Epoch 秒数、大写 RFC-4122 UUID、未知字段/枚举值向后容错、不可删墓碑逻辑 |
| `Resources/BrowserExtension/` | **macOS Safari/Chromium** + **Windows** + **Web** | 保持 MV3 零构建、Safari 经典兼容（`build-safari-extension.sh`）、通过 `extension.test.mjs` |
| `Resources/FigmaPlugin/` | **macOS** + **Windows** + **iOS** + **Web** | 必须与 `web/figma-plugin/` 逐字节一致，且通过 `node scripts/test-figma-plugin.cjs` |
| `DESIGN.md` | **全部 5 端** | 视觉 Token、禁止紫罗兰 AI 渐变、中性画布底色、交互与文案底线 |

---

## 4. 当前活跃任务单清单（`.trellis/tasks/`）

以下任务单位于仓库 `.trellis/tasks/`，新成员可直接按需认领或查看历史交接背景：

### 当前待推进 / 进行中重点任务
| 任务目录 | 目标平台 | 状态 | 核心内容 |
| :--- | :--- | :--- | :--- |
| [`11-30-windows-sidebar-inspector-calm-inbox-parity`](../.trellis/tasks/11-30-windows-sidebar-inspector-calm-inbox-parity/prd.md) | Windows | **待落地（`f20f238` 已落地检查器分类自定义与默认折叠「属性与参数」，余 4 项待收口）** | 收件箱弱焦虑中性计数（移除高饱和气泡与蓝点）、点击标签文字即复制、左侧边栏收起态悬停文件夹即时弹出目录名浮层（`160ms`/`110ms`）与 `Ctrl+Tab` 最近双文件夹来回跳转 |
| [`11-29-windows-hover-tooltip-standard`](../.trellis/tasks/11-29-windows-hover-tooltip-standard/prd.md) | Windows | **待落地（macOS 已合入 `main`）** | 统一悬停与提示标准（Label `500/0/400/140/60`、Card `700/300`、边缘浮窗空指针 `500/400`、画廊视频/GIF 悬停预览 `500/60/250/140` + 速度门控）、检查器 4 图标快捷行、无嵌套槽分段器与 0 原生 `title=` |
| [`11-29-windows-context-menu-tag-autocomplete-sync-fastpath`](../.trellis/tasks/11-29-windows-context-menu-tag-autocomplete-sync-fastpath/prd.md) | Windows | **部分落地（Drive 零变更短路已随 `fcf2e81` 合入 `main`，UI/标签联想/右键精简待落地）** | 全画廊/情绪板/侧栏右键菜单精简与去冗余文案、底部状态栏固定宽同步指示、手动打标中英/拼音/首字母/逗号多标签实时联想、后台静默巡检 + 统一冷却时钟与间隔设置 |
| [`11-29-windows-workspace-crates-doc-preview-video-hardening-handoff`](../.trellis/tasks/11-29-windows-workspace-crates-doc-preview-video-hardening-handoff/prd.md) | Windows / Android / macOS & iOS | **已合入 `main`（PR #13，`3d52c09`；macOS/iOS 核心加固同步落地，Web 待跟进）** | Rust Workspace 3-Crate 拆包（`charkle-types` / `charkle-media` / `charkle-core`）+ 单集成测试二进制 + Cargo/lld-link 调优 + `windows` 0.62 升级；Office/ODF/GB18030/`IFilter` 文档文本预览与元信息隔离；Fluent 2 标题栏搜索 + 底部状态栏 + 深青暗色壳层重整；视频工作台 SSRF/管道死锁/Cookie/缓存并发加固与 Quick Look/检查器精简 |
| [`11-28-macos-ios-web-video-studio-clips-auth-cache-parity`](../.trellis/tasks/11-28-macos-ios-web-video-studio-clips-auth-cache-parity/prd.md) | macOS / iOS / Web / Android | **macOS 与 Windows 已完整合入 `main`（iOS UI / Web / Android 与[同步可靠性补充交接](../.trellis/tasks/11-28-macos-ios-web-video-studio-clips-auth-cache-parity/sync-reliability-handoff.md)待对齐）** | 视频书签原位合并与可回收临时缓存（含网页视频原位绑定）、非破坏性 NLE 视频片段打点（`videoClipAnnotations` + 区间回放 + 增量 HLC 合并）、B站（`qn=127`）/YouTube（`yt-dlp` + InnerTube）/抖音高清选择与 Vault 加密登录、托管 `yt-dlp`/`FFmpeg` 工具链、Quick Look 统一影院隐藏栏与按格式预览规则 |
| [`11-27-macos-ios-web-douyin-sync-parity`](../.trellis/tasks/11-27-macos-ios-web-douyin-sync-parity/prd.md) | macOS / iOS / Web | **macOS / iOS / Safari 扩展已合入 `main`（Web 待对齐）** | `SocialPlatform.douyin` + `unknown(String)` 无损同步容错、`prefersZeroDownloadVideoBookmark`、`DouyinPostResolver`、900×1440 竖卡与 Safari 扩展脚本打包对齐 |
| [`11-28-windows-document-stack-diff-and-compact-view-parity`](../.trellis/tasks/11-28-windows-document-stack-diff-and-compact-view-parity/prd.md) | Windows | **待落地（macOS / iOS 已合入 `main`）** | 文档版本历史（`历史版本`）、原生 OOXML/PDF/GB18030 解析与多模态差异对比、Scheme B 双向合并、第 5 画廊模式「紧凑视图（`compactList`）」与纯中性灰工作室色板同步 |
| [`11-27-windows-shelf-presentation-modes-and-core-hardening`](../.trellis/tasks/11-27-windows-shelf-presentation-modes-and-core-hardening/prd.md) | Windows | **Part 2 已合入 `main`，Part 1 待落地** | 边缘浮窗「托盘展开形态」三档设置（始终完整 / 拖放极简 / 默认仅收集）+ 流式视频本地自定义封面优先与空帧提示修复（Part 2 Rust Core 加固已随 PR #7 合入 `main`） |
| [`11-27-android-m3-expressive-app`](../.trellis/tasks/11-27-android-m3-expressive-app/prd.md) | Android | **主干已落地，持续完善** | Phase 0–3：UniFFI 桥接 `charkle-core` + Material 3 Expressive 原生 UI + 对齐 iOS v1.5 能力 + Android 原生分享/磁贴/Glance 微件 |
| [`11-27-windows-web-pure-mcp-v2-parity`](../.trellis/tasks/11-27-windows-web-pure-mcp-v2-parity/prd.md) | Web（macOS & Windows 已合入 `main`） | **Web 侧待对齐** | Pure MCP v2（10 工具、Streamable HTTP `/api/v1/mcp`、Scoped Tokens、`rollback_run`）；macOS 与 Windows 均已合入 `main` |
| [`11-28-windows-web-jev-closed-set-tagging`](../.trellis/tasks/11-28-windows-web-jev-closed-set-tagging/prd.md) | Web（macOS & Windows 已合入 `main`） | **Web 侧待对齐** | TypeSafe Jev 零幻觉闭集自动打标、Phase 1 开关门控与 VLM 跳过加速；macOS 与 Windows 均已合入 `main` |
| [`11-23-web-design-motion-polish`](../.trellis/tasks/11-23-web-design-motion-polish/prd.md) | Web | **部分完成/待收口** | Web 端 `DESIGN.md` 交互细节、动效与桌面端体验持续对齐 |
| [`11-24-web-windows-xhs-and-bookmark-sync-extension`](../.trellis/tasks/11-24-web-windows-xhs-and-bookmark-sync-extension/prd.md) | Web | **Web 侧待对齐** | Web 端小红书解析与扩展同步对齐（Windows 侧已在 `v1.1.0–v1.3.0` 完成） |

### 已完成合入 `main`、保留作参考归档的历史交接单
以下任务单对应能力均已合入 `main`（可作为代码实现参考，后续可按需用 `task.py archive` 归档）：
- `11-24-windows-macos-round5-parity-and-pitfalls` & `11-24-windows-macos-round6-xhs-extension-ring-parity`（Windows，已合入 `v1.1.0–v1.2.0`）
- `11-25-windows-macos-v122-cli-mcp-shelf-parity`（Windows，已合入 `v1.2.2`）
- `11-25-windows-eaglepack-library-importer` & `11-25-windows-v130-social-collector-and-smart-dedup`（Windows，已合入 `v1.3.0`）
- `11-26-windows-v140-multibackend-icloud-and-sync-deletion-parity`（Windows，已合入 `v1.4.0`）
- `11-27-windows-v141-pinterest-spatial-tray-and-board-import`（Windows，已合入 `v1.4.1`）
- `11-27-windows-v150-unified-search-pureref-video-bookmarks-and-universal-parser`（Windows，已合入 `v1.5.0`）
- `11-27-windows-v151-video-streaming-playback-and-frame-cover`（Windows，已合入 `v1.5.1`，`c620085`）
- `11-27-windows-douyin-favorites-sync`（Windows + BrowserExtension `v1.4.0`，已随 PR #4 合入 `main`）
- `11-28-macos-document-stack-diff-and-compact-view`（macOS + iOS/iPadOS + `CharkleCore`，已随 PR #6 合入 `main`）
