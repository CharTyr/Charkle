# 跨端版本、功能对齐矩阵与协作待办（PLATFORM MATRIX）

> 本矩阵用于多人协作时的**进度对齐与需求交接**：清晰标注每个平台当前版本号、各项能力落地状态、共享核心影响面以及待认领的跨端对齐任务单。

---

## 1. 各平台与组件当前状态总览

| 平台 / 组件 | 代码目录 | 当前版本 | 底层技术栈 | 发布形态 |
| :--- | :--- | :--- | :--- | :--- |
| **macOS 原生端** | `Sources/` | **`v1.6.1`**（Build 15） | Swift 6.2 · SwiftUI + AppKit + Metal · `CharkleCore` | `Charkle-*-arm64.dmg` + 应用内自更新 |
| **iOS / iPadOS 原生端** | `ios/` | **`v1.6.1`**（Build 15） | Swift 6.2 · SwiftUI + UIKit · 共享 `CharkleCore` | Xcode / TestFlight / IPA |
| **Windows 原生端** | `windows/` | **`v1.6.1`** | Tauri v2 · Rust 1.85 (`charkle-core`) · React 19 Fluent 2 | `Charkle_*_x64-setup.exe`（NSIS）+ 应用内自更新 |
| **Android 原生端** | `android/` | **`v1.6.1`**（versionCode 3） | Kotlin · Jetpack Compose M3 Expressive · UniFFI 共享 `charkle-core` | Debug / Release APK（arm64-v8a / x86_64） |
| **Web / Cloudflare Workers** | `web/` | **`v1.0` + R4 / R2 演进** | TypeScript · Node.js `node:sqlite` + Hono + React 19 / Cloudflare DO + R2 | Docker 镜像 / Cloudflare Workers |
| **浏览器扩展** | `Resources/BrowserExtension/` | **`v1.4.0`** | Manifest V3（零构建 JS）+ macOS Safari `.appex` | 随桌面包内置 / Chromium 解压加载 |
| **Figma / FigJam 桥接** | `Resources/FigmaPlugin/` ≡ `web/figma-plugin/` | **`v1.0`** | Figma Plugin API (`dynamic-page`) | 随桌面与 Web 包内置 |
| **CLI & MCP Server** | `Sources/CharkleCLI/`、`windows/crates/charkle-cli/`、`web/packages/server/` | **Pure MCP v2（10 工具）** | JSON-RPC 2.0 双通道 `stdio` + Streamable HTTP `/api/v1/mcp` | `charkle-cli` / `charkle-cli.exe` / `npm run mcp` |

---

## 2. 全平台核心功能对齐矩阵

图例：`✅` 已合入 `main` | `已实现（dev）` 实现已提交到 `dev` | `🚧` 开发/对齐中 | `📋` 已出任务单待认领 | `—` 平台不适用

| 能力模块 | macOS (`main`) | iOS/iPadOS (`main`) | Windows (`main`) | Android (`alpha`) | Web / CF Workers |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **纯图虚拟化瀑布流、锚定双指/滚轮缩放与画廊拖拽自定义排序** | ✅（含边缘自动滚动与胶片条重排） | ✅（触屏长按拖拽重排 + 边缘自动滚动） | ✅（含边缘自动滚动、卡片尺寸重置与全目的地胶片条重排） | 🚧 | ✅ |
| **多画廊视图（瀑布流 / 等高 / 胶片 / 3D 环 / 紧凑索引）** | ✅（5 视图含 Metal 3D 环与紧凑索引） | ✅（瀑布流 + 预览胶片 + 紧凑索引） | ✅（5 视图含 3D 环与紧凑索引，`Ctrl+5`，`5dfc475`） | 🚧（瀑布流 + 胶片条） | ✅（3 视图） |
| **文档版本历史（`历史版本`）、原生 Office/PDF 解析与多模态差异/双向合并** | ✅ | ✅ | ✅（`77ca01bc` 原生解析/FTS5/SimHash/多模态 Diff/方案 B 合并/文档工作室与视觉并排/卷帘对比 + `5dfc475` 第 5 视图 `compactList` 与历史版本弹层） | 📋 | 📋 |
| **收件箱清理台（快捷键 / 逐张归档 / 推荐目录 / 版本栈原子性）** | ✅（`1–9` 闪电归档） | ✅（逐张归档 / 瀑布流双模） | ✅（`1–9` 闪电归档） | 🚧（手势归档 + 作品主色融合） | ✅ |
| **统一搜图（FTS5 + 拼音 + 离线 OCR + CIELAB 筛色 + 相似图）** | ✅（Apple Vision） | ✅（Apple Vision） | ✅（WinRT OCR + 本地指纹） | 🚧（ML Kit + Rust 指纹） | ✅（FTS5 + 颜色） |
| **快速提取主体与去除背景（Subject Cutout）** | 已实现（dev，`537e376`，Apple Vision 四模式） | 已实现（dev，`537e376`） | 📋（暂跳过） | 📋 | — |
| **Quick Look 全格式预览、左侧放大/影院模式、8 类格式规则与视觉版本对比** | ✅（同步 300pt 检查器 + 影院隐藏栏 + 非文档并排/卷帘对比） | ✅（原图缩放 + Office/差异预览 + 触屏影院模式 + 8 类格式规则 + 非文档并排/卷帘对比） | ✅（同步 300px 检查器 + 影院隐藏栏 + 视觉版本并排/卷帘对比） | 🚧（Zone B 作品主色 + 原色校对） | ✅（同步 300px 检查器） |
| **视频书签（YouTube / B站 / 抖音）与通用网页批量提取** | ✅ | ✅ | ✅ | 🚧（复用 Rust Core） | 📋 |
| **抖音社媒/视频同步（900×1440 竖卡）+ 未知平台无损容错** | ✅ | ✅ | ✅ | 🚧（复用 Rust Core） | 📋 |
| **视频书签零下载内联流式播放 + 设当前帧为封面** | ✅ | ✅ | ✅ | 📋 | 📋 |
| **视频工作台（原位绑定/可回收缓存、NLE 片段标注、高画质认证/工具链）** | ✅ | ✅（本地优先播放与播放租约、片段标注与区间循环、平台登录与画质选择） | ✅ | 📋（复用 Rust Core） | 📋 |
| **统一悬停提示、手打标签实时联想与 Drive 零变更快速短路 / 静默自动同步** | ✅（刘海空指针 `500ms` + 同步多轮排空） | ✅（Sync Core） | ✅（Drive 零变更短路与后台静默同步随 `fcf2e81`/`77ca01bc`；统一悬停意图、拼音/多音字标签联想、右键精简与固定宽同步指示随 `5dfc475`） | 🚧 | 📋 |
| **侧栏/检查器定制（分组重排、板块显隐/默认折叠、预览调高、暗色透明图、低焦虑收件箱、标签复制、`⌃Tab`）** | ✅（全部齐备） | ✅（检查器定制与视频规格 + iPad 侧栏分组重排/预览调高 + 暗色透明图 + 标签复制 + 弱焦虑收件箱） | ✅（`f20f238` 暗色透明图、检查器折叠/预览调高与侧栏重排 + `5dfc475` 低焦虑收件箱计数、标签单击复制、折叠侧栏文件夹悬停预览、`Ctrl+Tab` 与检查器板块显隐） | 📋 | 📋 |
| **TypeSafe Jev 零幻觉闭集自动打标（VLM 跳过加速）** | ✅ | ✅（设置页 + 单张/批量打标） | ✅ | 🚧（复用 Rust Core） | 📋 |
| **双模情绪板工作室（自动 ⇄ 自由、便签、分组、连线、手绘）** | ✅ | ✅ | ✅ | 🚧 | ✅ |
| **情绪板 v2 升级（Tidy v2 整理、成组落位、全节点富剪贴板、屏幕空间便签与 140ms 动效、缩放 LOD / HUD 避让、选区感知检查器）** | 已实现（dev，`e6d19b9`–`cd6a985` / `30b4a8a`） | 📋 | 已实现（dev，含 80 步语义撤销与 AI 并发修订守卫） | 📋 | 📋 |
| **情绪板互通导出（高清 PNG / JPG / 矢量与透明底 PDF / `.charkleboard` Figma / PureRef `.pur`）** | 已实现（dev，PNG 支持透明底，PDF 与选区导出） | ✅（PNG / `.charkleboard` / `.pur`） | 已实现（dev，含透明底 PDF `/SMask`、1×/2×/3× 与选区导出） | 🚧（复用 Rust Core） | ✅（PNG + `.charkleboard`） |
| **Pinterest 无限 2D 空间浏览器、托盘与按板批量导入** | ✅ | ✅ | ✅ | 🚧（复用 Rust Core） | — |
| **无 AI 全媒体智能去重（8 类媒体、保最高质量、无损合并）** | ✅ | ✅（Core 能力） | ✅ | 🚧（复用 Rust Core） | 📋 |
| **`.eaglepack` / `.library` 素材包无损导入** | ✅ | ✅（Core 能力） | ✅ | 🚧（复用 Rust Core） | 📋 |
| **多后端 `/.charkle/` 同步（GDrive / iCloud / WebDAV / Local + 片段 HLC 合并）** | ✅（含 `gdirect`） | ✅（含 iCloud 原生容器） | ✅（含 Win iCloud / `gdirect`） | 🚧（GDrive / WebDAV / SAF） | ✅（GDrive / WebDAV / R2） |
| **可读原文件、旧布局迁移与缓存保护** | ✅（`v1.6.1`） | ✅（`v1.6.1`，共享 Core） | 已实现（dev，`3e26817` / `e244448` / `53b7f22`） | 已实现（dev，`c1add8e` / `e244448`） | — |
| **原件内容替换与同步冲突入历史版本** | ✅（`v1.6.1`） | ✅（`v1.6.1`，共享 Core） | 已实现（dev，`3e26817` / `e244448` / `53b7f22`） | 已实现（dev，`c1add8e` / `e244448`） | — |
| **原位外部编辑检测与自动刷新** | ✅（`v1.6.1`） | —（系统打开交接） | 已实现（dev，`3e26817` / `e244448` / `53b7f22`） | —（私有原件只读交接） | — |
| **系统打开原件、标题联动改名与本地导入复制/移动** | ✅（`v1.6.1`） | ✅（`v1.6.1`，系统打开方式与「文件」导入） | 已实现（dev，`3e26817`） | 已实现（dev，`c1add8e`） | — |
| **连接（索引）式本地素材导入与仅云同步携带原件** | ✅（`v1.6.1`，`c1ecdbf` 同步加固） | —（移动端沙盒不适用） | 已实现（dev，`e244448` / `53b7f22`） | —（移动端沙盒不适用） | — |
| **批量原文件导出（无上限拖出 / 剪贴板拷贝与批量分享 / 云端原件单次交付 / 下载活动面板）** | ✅（`v1.6.1`） | ✅（Core 租约与单飞进度） | 已实现（dev，`3e26817` / `e244448` / `53b7f22`） | 已实现（dev，`c1add8e` / `e244448`） | — |
| **核心层废纸篓永久删除守卫（R4：非废纸篓原子跳过 + 结构化回执 + 去重豁免）** | ✅（`v1.6.1`） | ✅（`v1.6.1`，接入 `PermanentDeleteResult` 与 C5 文案） | 已实现（dev，`e244448` / `53b7f22`） | 已实现（dev，`e244448` / `53b7f22`） | — |
| **素材库打开失败阻断恢复页与零写入隔离（R2：移除生产占位回退）** | ✅（`v1.6.1`，`c1ecdbf` WAL 只读探测） | ✅（`v1.6.1`，`MobileLibraryRecoveryView` D5/C6） | 已实现（dev，`e244448` / `53b7f22`） | 已实现（dev，`e244448` / `53b7f22`） | — |
| **情绪板保存失败保稿、退避自动重试与全路径离开拦截（R1）** | ✅（`v1.6.1`） | ✅（`v1.6.1`，全离开路径 C1–C3 / D2 + 后台刷盘 + R3 分享按项保留重试） | 已实现（dev，`e244448` / `53b7f22`） | 已实现（dev，`e244448` / `53b7f22` 基线三方合并） | — |
| **首次启动轻量上手引导与移除预置示例种子（两屏向导 / 空库上手卡片 / 一次性情境提示）** | ✅（`v1.6.1`） | ✅（`v1.6.1`，含移除 Swift Core 种子） | 已实现（dev，`e244448` / `53b7f22`） | 已实现（dev，`e244448`） | —（暂缓） |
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

### 当前待推进 / 进行中重点任务（共 24 项）
| 任务目录 | 目标平台 | 状态 | 核心内容 |
| :--- | :--- | :--- | :--- |
| [`12-03-windows-subject-cutout`](../.trellis/tasks/12-03-windows-subject-cutout/prd.md) | Windows | **暂跳过（待后续按需启用）** | Windows 端快速提取主体与去除背景（ONNX Runtime DirectML + `BiRefNet_lite` / `isnet-general-use` 四模式输出） |
| [`12-03-windows-first-run-quickstart`](../.trellis/tasks/12-03-windows-first-run-quickstart/prd.md) | Windows / Rust Core | **已随 `e244448` / `53b7f22` 合入 `dev`（待 Windows 真机验收归档）** | 停止预置示例内容（移除 `charkle-core` 种子）、首启向导收拢为两屏、空库上手卡片与 H1–H3 一次性情境小提示 |
| [`12-03-android-first-run-quickstart`](../.trellis/tasks/12-03-android-first-run-quickstart/prd.md) | Android / Rust Core | **已随 `e244448` 合入 `dev`（待 Android 真机验收归档）** | 停止预置示例内容（移除 `charkle-core` 种子）、空库上手卡片（相册/链接/云同步/系统分享说明）与首次入库长按一次性小提示 |
| [`12-03-cross-platform-data-safety-failure-states`](../.trellis/tasks/12-03-cross-platform-data-safety-failure-states/prd.md) | 全原生端（父任务） | **四端代码均已合入 `dev`（macOS + iOS 含 `c1ecdbf` WAL 只读加固，Windows + Android 随 `e244448` / `53b7f22` 落地；待 Win/Android 真机验收收口）** | P0 数据安全与故障态统一契约（C1–C6 / D1–D6）：R4 废纸篓永久删除守卫、R2 阻断式恢复页与零写入隔离、R3 iOS 分享失败保留重试、R1 情绪板保稿/退避自动重试/离开拦截 |
| [`12-03-windows-data-safety`](../.trellis/tasks/12-03-windows-data-safety/prd.md) | Windows / Rust Core | **已随 `e244448` / `53b7f22` 合入 `dev`（待 Windows 真机验收归档）** | Rust Core 废纸篓永久删除守卫与前端回收站竞态过滤、Tauri 零回退阻断恢复页与 WAL 零改盘拒开、情绪板保稿/退避自动重试与离开拦截 |
| [`12-03-android-data-safety`](../.trellis/tasks/12-03-android-data-safety/prd.md) | Android | **已随 `e244448` / `53b7f22` 合入 `dev`（待重生 UniFFI 绑定与 Android 真机验收归档）** | 接入 Rust Core R4 守卫、M3 阻断式恢复页与零写入隔离、情绪板基线三方合并保稿与离开拦截、SAF 原地备份交换 |
| [`12-03-windows-batch-export-delivery-and-hash-fixes`](../.trellis/tasks/12-03-windows-batch-export-delivery-and-hash-fixes/prd.md) | Windows / Rust Core | **已随 `e244448` / `53b7f22` 合入 `dev`（待 Windows 真机验收归档）** | 同步 macOS `82d85c2` 审查修复：主后端按需下载强校验 `content_hash`、STA 重入 `GetData(CF_HDROP)` 深度计数、虚拟流截止时间与失败批次租约释放、双阶段交付面板与单次幂等汇总 |
| [`12-03-windows-linked-original-import-cloud-sync`](../.trellis/tasks/12-03-windows-linked-original-import-cloud-sync/prd.md) | Windows | **已随 `e244448` / `53b7f22` 合入 `dev`（Apple 同源同步安全随 `c1ecdbf` 同步加固；待 Windows 真机验收归档）** | 连接（索引）式本地素材导入：不移动、不复制源文件，NTFS `OpenFileById` 移位自愈回写 SQLite，`LocalOnly` 零外拷、仅云同步快照上传与墓碑/切账号安全（见 [`LINKED_ORIGINAL_IMPORT_SYNC_SPEC.md`](LINKED_ORIGINAL_IMPORT_SYNC_SPEC.md)） |
| [`12-01-windows-batch-export-drag-copy-originals`](../.trellis/tasks/12-01-windows-batch-export-drag-copy-originals/prd.md) | Windows | **已随 `3e26817` 落地（待负责人验收归档）** | 无上限原件拖出与 `Ctrl+C` 并发准备、OLE 虚拟文件 + 悬停零阻塞延迟 `CF_HDROP` 云端单次交付、缓存租约与 Fluent 2 下载活动面板 |
| [`12-01-android-batch-export-share-and-download-activity`](../.trellis/tasks/12-01-android-batch-export-share-and-download-activity/prd.md) | Android | **规划待认领** | 移除分享/外开缩略图回退、画廊多选无上限批量原件分享（`ClipData` 读授权 + 5 分钟缓存租约）与 M3 下载活动浮层 |
| [`12-01-windows-readable-originals-edit-sync-import-mode`](../.trellis/tasks/12-01-windows-readable-originals-edit-sync-import-mode/prd.md) | Windows | **已随 `3e26817` / `e244448` / `53b7f22` 落地（待 Windows 真机验收归档）** | 可读原件、外改监听、冲突版本、系统打开、联动改名与回收导入 |
| [`12-01-android-readable-originals-edit-sync-import-mode`](../.trellis/tasks/12-01-android-readable-originals-edit-sync-import-mode/prd.md) | Android | **已随 `c1add8e` / `e244448` 落地（待 Android 真机验收归档）** | 复用 Rust Core，提供详情打开、联动改名及按权限和来源能力回收导入 |
| [`11-30-windows-sidebar-inspector-calm-inbox-parity`](../.trellis/tasks/11-30-windows-sidebar-inspector-calm-inbox-parity/prd.md) | Windows | **已随 `5dfc475` 落地（低焦虑收件箱计数、标签单击复制、折叠文件夹悬停预览、`Ctrl+Tab`；待负责人验收归档）** | 收件箱弱焦虑中性计数（移除高饱和气泡与蓝点）、点击标签文字即复制、左侧边栏收起态悬停文件夹即时弹出目录名浮层（`160ms`/`110ms`）与 `Ctrl+Tab` 最近双文件夹来回跳转 |
| [`11-29-windows-hover-tooltip-standard`](../.trellis/tasks/11-29-windows-hover-tooltip-standard/prd.md) | Windows | **已随 `5dfc475` 落地（`hoverIntent.ts` 统一悬停意图与速度门控、`HoverCard` 700/300ms、非原生 Tooltip；待负责人验收归档）** | 统一悬停与提示标准（Label `500/0/400/140/60`、Card `700/300`、边缘浮窗空指针 `500/400`、画廊视频/GIF 悬停预览 `500/60/250/140` + 速度门控）、检查器快捷行与 0 原生 `title=` |
| [`11-29-windows-context-menu-tag-autocomplete-sync-fastpath`](../.trellis/tasks/11-29-windows-context-menu-tag-autocomplete-sync-fastpath/prd.md) | Windows | **已全部落地（§2.4 随 `fcf2e81`/`77ca01bc`；§2.1–2.3 右键菜单精简、固定宽同步指示与拼音标签联想随 `5dfc475`；待负责人验收归档）** | 全画廊/情绪板/侧栏右键菜单精简与去冗余文案、底部状态栏固定宽同步指示、手动打标中英/拼音/首字母/逗号多标签实时联想 |
| [`11-28-windows-document-stack-diff-and-compact-view-parity`](../.trellis/tasks/11-28-windows-document-stack-diff-and-compact-view-parity/prd.md) | Windows | **已全部落地（`77ca01bc` 文档引擎与工作室 UI + `5dfc475` `compactList` 画廊视图；待负责人验收归档）** | 第 5 画廊模式「紧凑视图（`GalleryCompactView.tsx`，单列/双列 + 垂直版本时间轴弹层 + `Ctrl+J -> Ctrl+C` 主版拷贝）」 |
| [`11-27-windows-shelf-presentation-modes-and-core-hardening`](../.trellis/tasks/11-27-windows-shelf-presentation-modes-and-core-hardening/prd.md) | Windows | **已全部落地（Part 2 与流式封面先行合入；Part 1 三档托盘展开形态随 `5dfc475`；待负责人验收归档）** | 边缘浮窗「托盘展开形态」三档设置（始终完整 / 拖放极简 / 默认仅收集） |
| [`11-28-macos-ios-web-video-studio-clips-auth-cache-parity`](../.trellis/tasks/11-28-macos-ios-web-video-studio-clips-auth-cache-parity/prd.md) | Web / Android | **macOS、Windows 与 iOS（`v1.6.0`）已合入 `main`（Web / Android 待对齐）** | 视频书签原位合并与可回收临时缓存、非破坏性 NLE 视频片段打点（`videoClipAnnotations` + 区间回放 + 增量 HLC 合并）、B站/YouTube/抖音高清认证与工具链、Quick Look 影院模式 |
| [`11-27-macos-ios-web-douyin-sync-parity`](../.trellis/tasks/11-27-macos-ios-web-douyin-sync-parity/prd.md) | Web | **macOS / iOS / Windows / Safari 扩展已合入 `main`（Web 待对齐）** | `SocialPlatform.douyin` + `unknown(String)` 无损同步容错、`prefersZeroDownloadVideoBookmark`、`DouyinPostResolver` 与 900×1440 竖卡 |
| [`11-27-android-m3-expressive-app`](../.trellis/tasks/11-27-android-m3-expressive-app/prd.md) | Android | **主干已落地，持续完善** | Phase 0–3：UniFFI 桥接 `charkle-core` + Material 3 Expressive 原生 UI + 对齐 iOS v1.5 能力 + Android 原生分享/磁贴/Glance 微件 |
| [`11-27-windows-web-pure-mcp-v2-parity`](../.trellis/tasks/11-27-windows-web-pure-mcp-v2-parity/prd.md) | Web | **macOS & Windows 已合入 `main`（Web 待对齐）** | Pure MCP v2（10 工具、Streamable HTTP `/api/v1/mcp`、Scoped Tokens、`rollback_run`） |
| [`11-28-windows-web-jev-closed-set-tagging`](../.trellis/tasks/11-28-windows-web-jev-closed-set-tagging/prd.md) | Web | **macOS & Windows 已合入 `main`（Web 待对齐）** | TypeSafe Jev 零幻觉闭集自动打标、Phase 1 开关门控与 VLM 跳过加速 |
| [`11-23-web-design-motion-polish`](../.trellis/tasks/11-23-web-design-motion-polish/prd.md) | Web | **部分完成/待收口** | Web 端 `DESIGN.md` 交互细节、动效与桌面端体验持续对齐 |
| [`11-24-web-windows-xhs-and-bookmark-sync-extension`](../.trellis/tasks/11-24-web-windows-xhs-and-bookmark-sync-extension/prd.md) | Web | **Web 侧待对齐** | Web 端小红书解析与扩展同步对齐（Windows 侧已在 `v1.1.0–v1.3.0` 完成） |

### 已归档历史任务单（`.trellis/tasks/archive/2026-11/`）
以下已完成或已被后续规格取代的历史交接单均已归档至 `.trellis/tasks/archive/2026-11/`，保留作历史实现参考：
- `11-23-web-windows-mcp-cli-v2-parity`（已由 Pure MCP v2 `11-27-windows-web-pure-mcp-v2-parity` 完整取代）
- `11-24-windows-macos-round5-parity-and-pitfalls` & `11-24-windows-macos-round6-xhs-extension-ring-parity`（Windows，已合入 `v1.1.0–v1.2.0`）
- `11-25-windows-macos-v122-cli-mcp-shelf-parity`（Windows，已合入 `v1.2.2`）
- `11-25-windows-eaglepack-library-importer` & `11-25-windows-v130-social-collector-and-smart-dedup`（Windows，已合入 `v1.3.0`）
- `11-26-windows-v140-multibackend-icloud-and-sync-deletion-parity`（Windows，已合入 `v1.4.0`）
- `11-27-windows-v141-pinterest-spatial-tray-and-board-import`（Windows，已合入 `v1.4.1`）
- `11-27-windows-v150-unified-search-pureref-video-bookmarks-and-universal-parser`（Windows，已合入 `v1.5.0`）
- `11-27-windows-v151-video-streaming-playback-and-frame-cover`（Windows，已合入 `v1.5.1`，`c620085`）
- `11-27-windows-douyin-favorites-sync`（Windows + BrowserExtension `v1.4.0`，已随 PR #4 合入 `main`）
- `11-28-macos-document-stack-diff-and-compact-view`（macOS + iOS/iPadOS + `CharkleCore`，已随 PR #6 合入 `main`）
- `11-29-windows-workspace-crates-doc-preview-video-hardening-handoff`（Windows 3-Crate/文档/视频加固与 Apple 核心同步均已随 PR #13 / PR #14 合入 `main`）

### 已归档历史任务单（`.trellis/tasks/archive/2026-12/`）
- `12-01-macos-reverse-parity-and-polish` & `12-01-macos-video-metadata-parity`（macOS，已随 PR #22 合入 `v1.6.0`）
- `12-01-ios-v160-parity-and-release` 及 5 个子任务（视频播放可靠性、视频工作台、素材库回执与自定义排序、检查器与预览、闭集打标；iOS，已随 PR #23 合入 `v1.6.0`）
- `12-01-macos-library-readable-originals-and-import-mode`、`12-01-macos-batch-export-drag-copy-originals` & `12-03-macos-linked-original-import-cloud-sync`（macOS + `CharkleCore`，已合入 `dev`）
- `12-03-macos-first-run-quickstart` & `12-03-ios-first-run-quickstart`（macOS 两屏精简引导 + 空库上手卡片 + H1–H3 轻提示、iOS 空库上手卡片 + 长按轻提示、以及 `CharkleCore` 内置示例种子移除，已随 `9abf9bd` / `3b4f758` / `d3077b2` 合入 `dev`）
- `12-03-macos-data-safety` & `12-03-ios-data-safety`（Swift Core `PermanentDeleteResult` 回收站守卫与 C5 文案、macOS / iOS 阻断式恢复页与零写入隔离、情绪板 C1–C3 保稿自动重试与全路径离开拦截、以及 iOS 分享失败 5 次原位保留重试与画廊顶部接管条，已随 `b7759df`–`bda7f0c` 与 `01c3a58`–`04bab60` 合入 `dev`）
