# Charkle for iPadOS & iOS (`v1.6.1`)

Universal native SwiftUI + UIKit client for **iPadOS 18+** and **iOS 18+**, directly sharing [`Sources/CharkleCore`](../Sources/CharkleCore) and the lossless `/.charkle/` multi-backend bidirectional sync protocol with Charkle for macOS, Windows, Android, and Web.

> **开发必读**：[文档总索引](../docs/README.md) · [协作指南](../CONTRIBUTING.md) · [Apple Core 后端规范](../.trellis/spec/backend/index.md) · [跨端协议](../.trellis/spec/cross-platform/index.md)

---

## Capabilities (`main`)

- **Universal Adaptive Shell & Pure Neutral Studio Palette**：
  - **iPad**：`NavigationSplitView` 侧栏（素材库、收件箱、最近、未标记、回收站、多级折叠文件夹、智能文件夹、标签云、同步状态）+ 全出血可回缩顶栏 + 多列纯图瀑布流 / **紧凑索引视图（`compactList`）** + 320pt 停靠检查器 + 外接键盘快捷键（`⌘N`、`⌘R`、`⇧⌘V`）。
  - **iPhone**：原生 Liquid Glass 变形悬浮底栏（`LiquidGlassMorphingTabBar`，支持横向滑动切页、下滑连续收缩为左右角落双圆钮、上滑/点击恢复、单步提交/平滑收起键盘，以及默认全库搜图与返回原目录还原）+ 上滑目录抽屉 + 沉浸全屏预览与层级目录选择器（`HierarchicalFolderPicker`）。
- **Multi-Source Capture & Share Extension**：
  - 系统分享扩展 **`CharkleShareExtension`**：从小红书、抖音、X、Safari、相册与文件 App 一键保存到收件箱或任意同步文件夹。
  - 应用内采集：相册多选（图/视频）、相机速拍、文件导入、一键剪贴板、小红书/抖音/X/YouTube/B站/通用网页链接解析与批量提取。
  - **空库轻量上手引导**：首次打开零预置示例污染，「全部素材」空库直接呈现可点上手卡片（直达相册选择、链接聚焦输入、云同步配置与系统分享指引），并在首次入库素材时提供一次性长按轻提示胶囊（做过即看过、老用户免打扰）。
- **Browse, Document Studio & Video Preview**：
  - 全文 + 中文拼音 + 离线 OCR 检索、10 枚 `DESIGN.md` 标定色板 + 色轮 + 容差筛选、格式/比例/评分排序、Apple Vision 本机相似素材搜索。
  - **文档版本历史与差异工作室**：支持 `历史版本` 堆叠（含收件箱原子性）、真排版 Office/PDF 阅读、纸感多模态差异对比、高风险数字/日期雷达与 Scheme B 双向合并。
  - 原生 `UIScrollView` 缩放协同预览、长图全宽滚动、EXIF / AI 绘图提示词查看、**抖音 900×1440 竖卡与未知平台无损容错**、视频书签零下载内联流式播放与本地/流式视频「设当前帧为封面」。
  - **视频工作台（`v1.6.0`）**：书签已绑定的本地视频优先播放（离线可用）、播放租约防止播放中被缓存清理、失败重试与重新解析、默认暂停；触屏影院模式与 8 类格式预览规则；片段标注编辑与区间/循环播放；平台官方登录（凭据只存本机钥匙串）与画质选择下载。
  - **检查器与对比**：「视频规格」板块与视频书签封面尺寸、iPad 检查器板块重排与预览调高、侧栏分组重排、暗色安全的透明图棋盘底，以及非文档版本的左右并排 / 卷帘对比。
- **Library Organization**：
  - 移动、加入情绪板、合并与设主版按真实结果回执；「视频」筛选包含视频书签版本；「自定义」排序支持长按拖拽重排（边缘自动滚动，可撤销）。
  - **AI 闭集自动打标**：「设置 → AI 与自动打标」配置 TypeSafe（密钥只存本机钥匙串），检查器单张与多选批量打标，全局进度与随时停止。
- **Moodboard Studio & Pinterest Spatial Explorer**：
  - 完整情绪板工作室（读写 `/.charkle/boards/<UUID>.json`，自由画布与自动排版切换、便签/分组/色卡/连线/手绘笔迹、导出高清 PNG / `.charkleboard` / PureRef `.pur`）。
  - **Pinterest 无限 2D 空间浏览器**（双指锚定连续缩放、托盘、WebView 登录桥接与按 Board 批量建文件夹导入）。
- **Multi-Backend Bidirectional Sync**：
  - 支持 **Google Drive**（RFC 8252 `ASWebAuthenticationSession` + PKCE `S256` + 共享目录协作 + 零变更快速短路）、**iCloud Drive**（原生容器）、**WebDAV** 与 **本地目录**多后端并存，渐进式缩略图优先加载、删除墓碑防复活、片段标注无损同步契约、LRU 原图缓存上限与离线置顶。

---

## Quick Start in Xcode

1. Open `ios/CharkleMobile.xcodeproj` in Xcode 16+.
2. In **Signing & Capabilities** for both **`CharkleMobile`** and **`CharkleShareExtension`**, select your Apple Development Team (and update the bundle identifier prefix / App Group `group.com.charkle.mobile` when deploying to a personal physical device).
3. Select an iPad or iPhone simulator/device and press **Run (`⌘R`)**.

### Related Core Tests

```bash
swift test --filter MobileOAuthTests
swift test --filter MultiBackendAndICloudTests
swift test --filter QuickstartHintLedgerTests
```

---

## Setting Up Google Drive Sign-In on iOS / iPadOS

Google OAuth on iOS/iPadOS requires an **iOS OAuth Client ID** (PKCE with no client secret):

1. Open **Google Cloud Console → APIs & Services → Credentials → Create Credentials → OAuth client ID**.
2. Choose **iOS** as the application type and enter your app's Bundle Identifier (default `com.charkle.mobile`).
3. Download the `.plist` (or copy the generated `<prefix>.apps.googleusercontent.com` Client ID).
4. In the app, open **同步 → Google 账号与授权凭据**, import the `.plist` / `.json` file or paste the Client ID, then tap **使用 Google 账号登录**.

> Tip: For zero-config local builds, you may place your local `GoogleOAuthClient-iOS.plist` (gitignored, never commit) into `ios/CharkleMobile/` and include it in the app target's Copy Bundle Resources phase.
