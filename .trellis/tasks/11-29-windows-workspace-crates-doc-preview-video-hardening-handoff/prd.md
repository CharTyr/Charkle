# Windows 端近期改动交接文档（工作区拆包与构建优化、文档文本预览、桌面壳层重构与视频工作台加固）

> **交接范围**：当前 `dev` 分支（基于 `b10c13b` 之上的 Windows 端本轮未提交改动，涵盖 120 个已追踪文件变更/重命名与 12 个新增文件）  
> **主要改动目录**：`windows/crates/{charkle-types,charkle-media,charkle-core,charkle-platform-win}`、`windows/src-tauri/`、`windows/ui/`、`windows/.cargo/`、`windows/scripts/`、`DESIGN.md`、`.trellis/spec/windows/fluent2-design-system.md`、`android/rust/charkle-android-ffi/Cargo.lock`  
> **适用对象**：后续接手 Windows 开发的成员、Android（UniFFI 复用 Rust Core）开发者、以及需要同步视频工作台安全/稳定性修复的 macOS / iOS / Web 开发者  
> **跨端协议与视觉权威**：[`DESIGN.md`](../../../DESIGN.md) · [`.trellis/spec/cross-platform/index.md`](../../spec/cross-platform/index.md) · [`.trellis/spec/windows/index.md`](../../spec/windows/index.md) · [`.trellis/spec/windows/fluent2-design-system.md`](../../spec/windows/fluent2-design-system.md)

---

## 1. 改动总览（五大核心主题）

本轮 Windows 端改动聚焦于**编译与架构治理、文档基础预览能力、桌面工作区 Fluent 2 布局重整、视频工作台安全与稳定性加固，以及 Quick Look / 检查器交互减噪**，**未引入 `/.charkle/` 线协议破坏性变更**，且保持了 `charkle-core` 对外公开路径 100% 源码向后兼容：

| 序号 | 主题模块 | 核心变化摘要 | 跨端 / 后续影响面 |
| :--- | :--- | :--- | :--- |
| **1** | **Rust Workspace 3-Crate 拆包、构建内存调优与 `windows` 0.62 升级** | 从 `charkle-core` 拆出 `charkle-types` 与 `charkle-media`（保留 `charkle-core` 完整 `pub use` 导出）；12 个集成测试合并为单目标 `tests/integration.rs`；新增 `.cargo/config.toml`、`tune-cargo-env.ps1`（自动选择 `lld-link`）、精简 Cargo features/debuginfo；升级 `windows`/`windows-core` `0.58 → 0.62` | **Android**（`Cargo.lock` 同步，源码无破坏）、**Windows** 后续开发与 CI/打包 |
| **2** | **多格式文档扩展与文本预览管线** | 扩展 `MediaKind::Document` 支持 Office/WPS/ODF/EPUB/OFD 等格式；新增纯 Rust 文档文本解析器 `charkle-media/src/document.rs` 与 Win32 `IFilter` 旧格式解析 `charkle-platform-win/src/document_filter.rs`；隔离文档的假像素分辨率、主色提取、视觉指纹与 AI 视觉管线 | **Windows** 文档版本栈任务单前置基础已落地；**Android** 可直接复用 `charkle-media::document` |
| **3** | **Fluent 2 工作区壳层重整与深青色暗黑工作区框架** | 搜索框迁入 40px 标题栏（`WorkspaceSearch`，`Ctrl+F` 聚焦）、设置按钮迁入标题栏、新增贯穿底边的 `WorkspaceStatusBar` 承载素材计数与云同步状态弹窗；深色模式外壳改为低饱和深青色以区分中性画布；侧栏新增「采集 / 导入」分裂按钮；画廊顶栏收敛为「视图 ▾」弹窗；卡片右上角合并为单徽章 | **Windows** 待办任务（悬停规范 / 右键与同步胶囊 / 紧凑视图）需按新 DOM 结构对接；`DESIGN.md` 已同步登记 |
| **4** | **视频工作台 / 鉴权 / 工具链 / 缓存安全与并发加固** | SSRF DNS 级公网校验（`PublicDnsResolver`）、子进程有界管道排空防 64KiB 死锁（`run_command_bounded`）、`yt-dlp` 参数注入与 MIME 白名单防护、Cookie 过期/域名/路径/启动清扫与 B 站三态验证、`clearExisting` 账号切换、大视频哈希卸载至 `spawn_blocking` 与防覆盖并发编辑、消除缓存 N+1 查询并修复缓存回收状态回传 | **macOS / iOS / Web / Android** 可对照同步安全与边界加固；与 `sync-reliability-handoff.md` 中视频工具与缓存约束一致 |
| **5** | **Quick Look、检查器与视频剪辑面板交互精简** | 统一 `TauriIpcError` 错误规范化；移除 Quick Look 重复边缘隐藏栏并精简影院底部 HUD；视频书签本地状态收拢为下拉菜单并修复连切视频防误卸载；检查器精简快捷操作为单行条 + `···` 菜单；片段面板空态收折、rAF 节流拖拽、元数据就绪后再 seek 与 `Escape` 先失焦 | **Windows** 交互回归与单测已更新覆盖 |

---

## 2. 分模块详细变更清单

### 2.1 Rust Workspace 拆包、构建性能调优与 `windows` 0.62 升级

1. **Workspace 3-Crate 分层（保持 `charkle-core` 对外 API 100% 源码兼容）**
   - **`windows/Cargo.toml`**：`members` 新增 `"crates/charkle-types"` 与 `"crates/charkle-media"`。
   - **`windows/crates/charkle-types/`**（新建 crate）：
     - 承载纯 OS 无关数据模型与基础层：`error.rs`、`layout/{mod,editorial}.rs`、`models/{mod,core,media,moodboard,sync,agent}.rs`、`net_safety.rs`、`search_text.rs`、`traits/mod.rs`、`wire/{mod,swift_codec}.rs`。
     - 新增 `release_helpers.rs`：提取共享的 `GitHubReleaseAssetDto`、`GitHubReleaseDto`、`default_charkle_bin_dir()`、`extract_sha256_from_sums_file()`、`extract_sha256_from_asset_digest()`，供 `charkle-media`（`video_tools`）与 `charkle-core`（`updater`、`sync/gdirect`）复用。
   - **`windows/crates/charkle-media/`**（新建 crate）：
     - 承载纯 OS 无关媒体编解码与解析器：`artwork.rs`、`audio.rs`、`color.rs`、`dedup.rs`、新建 `document.rs`、`douyin.rs`、`eaglepack.rs`、`metadata.rs`、`pureref.rs`、`resolvers.rs`、`video_auth.rs`、`video_platform.rs`、`video_tools.rs`、`visual_fingerprint.rs`、`xiaohongshu.rs`。
     - 新增直接依赖 `roxmltree = "0.20"`（用于安全解析 OOXML / ODF XML），同时将 `fast_image_resize`、`kamadak-exif`、`pulldown-cmark`、`resvg`、`scraper`、`symphonia`、`encoding_rs` 从 `charkle-core` 迁至 `charkle-media`。
   - **`windows/crates/charkle-core/`**：
     - 依赖 `charkle-types` 与 `charkle-media`，在 `src/lib.rs`、`src/db/mod.rs`、`src/media/mod.rs` 中完整 `pub use` 重导出所有迁移模块与符号。
     - 保留数据库、核心引擎、媒体流水线、多后端同步、AI/Jev、Pinterest、MCP/External Agent、更新器等状态层实现。
   - **`windows/crates/charkle-platform-win/`**：
     - 依赖从 `charkle-core` 解耦为直接依赖 `charkle-types` + `charkle-media`，减少增量编译传递面。
     - 升级 `windows` / `windows-core`：`0.58 → 0.62`，移除不再需要的 `"implement"` feature，新增 `"Win32_Storage_IndexServer"`（用于 `IFilter`）；同步适配 `capture.rs`、`clipboard.rs`、`drag_out.rs`、`mount.rs`、`ocr.rs`、`shelf_win.rs`、`shell_thumb.rs`、`vault.rs`、`windowing.rs` 中 `Option<HWND>` / `Option<HDC>` / `windows::core::BOOL` / `HMODULE::default()` 等 0.62 签名变化。

2. **编译速度与链接内存峰值优化**
   - **集成测试单二进制合并**：将原 `windows/crates/charkle-core/tests/*.rs`（12 个测试文件）迁入 `tests/integration/*.rs`，由单一入口 `windows/crates/charkle-core/tests/integration.rs` 聚合挂载（同时修正 `wire_codec_tests.rs` 中的 `../fixtures/` 路径），避免 `cargo test` 并发链接 12 个数百 MB 的测试可执行文件。
   - **Cargo 并发与链接器脚本**：
     - 新增 `windows/.cargo/config.toml`：默认 `jobs = 2` 以控制 Win32 大绑定冷编译内存峰值（可在 `windows/README.md` 说明的方式下通过 `$env:CARGO_BUILD_JOBS` 或 `--jobs` 覆盖）。
     - 新增 `windows/scripts/tune-cargo-env.ps1`：提供 `Initialize-CharkleCargoBuildEnv`，在未显式设置链接器或 `RUSTFLAGS` 时自动从 `PATH` / VS `vswhere.exe` / `LLVM` 查找并启用 `lld-link.exe`；已接入 `verify-windows.ps1` 与 `build-release-nsis.ps1`。
   - **Release 打包去重编译**：`windows/scripts/build-release-nsis.ps1` 第一步改为 `cargo build --release --workspace --bin charkle-cli`，确保全 workspace feature 统一，避免随后 `tauri build` 再次重编共享依赖。
   - **依赖特性与调试信息裁剪**：
     - `windows/Cargo.toml`：`fast_image_resize` 精简为 `only_u8x4`；`image` 关闭默认特性并仅启 `bmp/gif/ico/jpeg/png/rayon/tiff/webp`；`symphonia` 显式列出所需音频编解码；`tokio` 用显式 9 个特性替代 `full`。
     - 新增 `[profile.dev] debug = "line-tables-only"`、`[profile.dev.package."*"] debug = 0`、`[profile.release] strip = "debuginfo"`。
     - `windows/src-tauri/Cargo.toml`：`crate-type` 从 `["staticlib", "cdylib", "rlib"]` 精简为 `["rlib"]`。
     - `windows/ui/vite.config.ts`：Vitest 限制 `maxWorkers: 4, minWorkers: 1`；`windows/ui/package.json` 修正 `"tauri": "cd .. && tauri"`。

---

### 2.2 多格式文档支持与文本预览管线

1. **格式识别与 MIME 映射扩展**
   - `windows/crates/charkle-types/src/models/core.rs`：
     - `MediaKind::detect` 的 `Document` 分支新增：`doc`、`docm`、`xls`、`xlsx`、`xlsm`、`xlsb`、`ppt`、`pptm`、`pps`、`ppsx`、`wps`、`et`、`dps`、`odt`、`ods`、`odp`、`numbers`、`epub`、`ofd`、`tsv`、`log`、`xml`、`ini`。
     - `AssetRecord::is_plain_text_document()` 新增 `tsv`、`log`、`xml`、`ini`，并**移出 `rtf`**（避免把 RTF 控制字当作纯文本直接渲染，改由 Windows `IFilter` 提取正文）。
   - `windows/crates/charkle-core/src/media/pipeline.rs`：`MediaPipeline::mime_type` 补齐上述 Office / OpenDocument / RTF / EPUB / TSV / XML / INI / LOG MIME 映射。

2. **纯 Rust 现代文档解析 + Win32 `IFilter` 旧格式兼容**
   - **`windows/crates/charkle-media/src/document.rs`**（新增，`DOCUMENT_PREVIEW_BYTES = 512 KiB`、`MAX_PACKAGE_BYTES = 256 MiB`、`MAX_XML_BYTES = 16 MiB`）：
     - `DocumentTextFormat::{Plain, Word, Spreadsheet, Presentation, OpenDocument, WindowsFilter}`。
     - 纯文本解码支持 BOM 探测、`UTF-8` 失败回退 `GB18030`，并拒绝含非法控制字符的二进制文件。
     - `roxmltree` 严格禁用 DTD（`allow_dtd: false`）并设置 `nodes_limit: 500_000` 防 XML 炸弹；按 `workbook.xml` / `presentation.xml` 与 `_rels/*.rels` 真实顺序提取 `.xlsx`/`.xlsm`（含 `sharedStrings.xml`）工作表与 `.pptx`/`.pptm`/`.ppsx` 幻灯片，支持 `.docx`/`.docm` 与 `.odt`/`.ods`/`.odp` 段落提取。
   - **`windows/crates/charkle-platform-win/src/document_filter.rs`**（新增，仅 `cfg(target_os = "windows")`）：
     - `read_legacy_document(path, limit)` 在独立 STA COM 套件内通过 `LoadIFilter` + `IFilter::{Init, GetChunk, GetText}` 读取 `.doc` / `.xls` / `.xlsb` / `.ppt` / `.pps` / `.rtf` / `.wps` / `.et` / `.dps` 的文本内容，并带 `ComApartment` RAII 释放保护。
   - **`windows/src-tauri/src/commands/media.rs`**：
     - `read_asset_text_content` 改为 `async` 命令，先按 `DocumentTextFormat::for_asset` 判定，再调用 `engine.original_path_or_download(uuid).await` 按需确保原件落盘，并在 `spawn_blocking` 中执行解析（Windows `WindowsFilter` 自动剥离 `\\?\` verbatim 前缀）。

3. **文档元信息、AI 与前端展示洁净度**
   - `MediaPipeline`（`pipeline.rs`）：文档导入强制 `pixel_width = 0, pixel_height = 0`（不把生成的封面图尺寸写成文档分辨率），跳过 `ColorExtractor` 主色提取。
   - `LiveCharkleEngine`（`engine.rs`）：对 `MediaKind::Document` 跳过 Jev 闭集打标、跳过 VLM 缩略图上传、跳过 `LocalVisualDescriptor` 视觉相似度描述符计算。
   - UI（`types/domain.ts`、`DocumentMarkdownViewer.tsx`、`InspectorView.tsx`、`QuickLookOverlay.tsx`、`GalleryFilmstripView.tsx`）：
     - 新增辅助函数 `isPdfDocument`、`documentFormatLabel`、`hasAssetPixelDimensions`。
     - 文档在 Quick Look / 胶片条 / 检查器中隐藏虚假分辨率与非 `.swatch` 调色板，展示格式徽章（如 `DOCX 文档`）、`"文档文本"` / `"文件信息"` 标题，无法提取文本的二进制文档提供直接用系统默认程序打开的降级操作。
   - 新增 Rust 回归测试（`tests/integration/media_pipeline_tests.rs`）与前端单测（`gallery-and-navigation.test.tsx`）。

---

### 2.3 Windows 桌面工作区壳层与 Fluent 2 布局重整

已同步更新设计宪章 [`DESIGN.md`](../../../DESIGN.md) 与平台规范 [`.trellis/spec/windows/fluent2-design-system.md`](../../spec/windows/fluent2-design-system.md)：

1. **深色模式低饱和深青外壳 vs. 纯中性素材画布（`tokens.css`）**
   - 新增语义变量：`--win-workspace-rail`、`--win-workspace-top`、`--win-workspace-mica-rail`、`--win-workspace-mica-top`、`--win-workspace-nav-selected`、`--win-workspace-search`。
   - Dark Mode 下侧栏/底栏实色 `#102322`、顶栏实色 `#142C2B`、Mica 开启时叠加 `90%` 不透明度校准层、选中行与搜索框底面 `#274441`；素材画布 `--bg-gallery` 保持纯中性 `#141517`。Light Mode 全壳维持中性 `#F3F3F3`；`prefers-reduced-transparency: reduce` 与 `solidFallback` 完整降级为对应实色。

2. **三区网格框架 + 独立底部状态栏（`App.tsx`、新增 `WorkspaceStatusBar.tsx`）**
   - 根容器改为 CSS Grid：`grid-cols-[auto_auto_minmax(0,1fr)] grid-rows-[minmax(0,1fr)_auto]`。
   - 新增贯穿底边的 40px `WorkspaceStatusBar`（`windows/ui/src/features/chrome/WorkspaceStatusBar.tsx`）：左侧展示画廊素材总数或当前已选项数，右侧承载原位于侧栏底部的**云同步状态按钮与 Popover**（支持查看同步阶段/进度条/错误详情/待传队列、一键「立即同步」与跳转存储设置）。

3. **标题栏统一搜索框与设置入口（`Titlebar.tsx`、新增 `WorkspaceSearch.tsx`）**
   - 新增 `windows/ui/src/features/chrome/WorkspaceSearch.tsx` 置于 40px 标题栏左侧区域（文件夹面包屑 / 情绪板上下文右侧）：胶囊圆角、`Ctrl+F` 全局聚焦（即使左侧导航已折叠也可直接聚焦）、120ms 防抖搜索、情绪板视图输入自动切至全部素材库、空态右侧保留 `Ctrl+J` 命令面板快捷胶囊。
   - 将「设置中心」齿轮按钮（`Ctrl+,`）从侧栏底部迁至标题栏右侧工具组；移除标题栏上的主题切换按钮（改由 `Ctrl+J` 命令面板 `"切换浅色 / 深色外观"` 及设置页控制）。
   - `coordinatorStore.ts`：`sidebarSearchFocusNonce` / `requestSidebarSearchFocus` 统一更名为 `searchFocusNonce` / `requestSearchFocus`（兼容保留别名请以当前源码为准，调用方已全量切换）。

4. **侧栏、画廊头、卡片徽章与命令面板收敛**
   - **`SidebarView.tsx` & `FolderTree.tsx`**：
     - 侧栏顶部改为显式 `"+ 采集 / 导入"` 分裂按钮（主按钮打开快速采集，下拉箭头展开导入本地文件、导入外部素材包、剪贴板导入、新建文件夹、新建智能文件夹、快速生成情绪板）。
     - 移除侧栏内搜索框与底部同步/设置栏；「素材库」工具收拢进 `···` 菜单；Pinterest 空间与情绪板合并为「探索与情绪板」分组；智能文件夹区块仅在存在规则后显示；文件夹右键菜单新增 `"导入外部素材包至此…"`。
   - **`TopFilterCapsule.tsx` & `GalleryView.tsx`**：
     - 移除 `TopFilterCapsule` 中的重复素材计数与「快速生成情绪板」按钮，将 4 模式布局切换器与卡片密度滑块收拢进紧凑的 **`"视图 ▾"` Popover**（`data-testid="gallery-view-menu-btn"`）。
     - 移除 `GalleryView` 中与标题栏重复的文件夹面包屑，子栏（`folder-subfolders-bar`）仅保留可点击子文件夹大卡片与 `"新建子文件夹"` 按钮。
   - **`AssetCard.tsx`**：右上角徽章合并为**最多 1 枚紧凑徽章**，通过圆点区分常驻离线（绿点 `#34D399`）、按需缓存本地视频（蓝点 `#60A5FA`）与仅在线视频书签（空心环），完整状态放在 Tooltip。
   - **`JumpAnywhereModal.tsx`**：新增 `"导入外部素材包…"`（`Ctrl+Shift+I`）与 `"切换浅色 / 深色外观"` 快捷命令，图标切换为 Fluent `Board` / `DocumentCopy` / `FolderOpen` / `WeatherMoon`。

---

### 2.4 视频工作台、鉴权、工具链与缓存安全稳定性加固

1. **网络安全与 SSRF 纵深防护**
   - `charkle-types/src/net_safety.rs`：新增 `PublicDnsResolver`（DNS 解析层 5s 超时 + 拦截回环/私网/链路本地/云元数据 IP 及 `.local`/`.localhost`/`.internal`/`.home.arpa`）、`same_origin_no_downgrade_redirect_policy` 与 `read_bounded_json`。
   - `charkle-media/src/video_platform.rs`、`video_auth.rs`、`video_tools.rs` 全部 HTTP 客户端接入 `public_dns_resolver()`，并对带 Cookie 的请求实行手动重定向校验，**严禁将 B 站 `SESSDATA` 转发至第三方 PCDN/媒体主机或降级至明文 HTTP**。

2. **外部视频子进程与下载路径加固（`charkle-media/src/video_platform.rs`、`video_tools.rs`）**
   - 新增 `run_command_bounded` + `drain_pipe_bounded`：并发排空 stdout/stderr 并限制最大字节数，彻底消除 `yt-dlp` 大 JSON 输出触发 Windows 64 KiB OS 管道死锁；超时时显式 `child.kill().await; child.wait().await;` 后再释放 RAII Cookie 文件，避免 Windows 文件锁导致临时 Cookie 无法删除。
   - 输入校验加固：`is_valid_bilibili_video_id`、`is_safe_yt_dlp_format_id`、`is_safe_yt_dlp_format_selector` 防止参数/格式选择器注入；`sanitized_file_name` 拦截 Windows 保留文件名（如 `CON`/`NUL`）与前导 `-`；`is_allowed_video_stream_content_type` 拦截上游返回 HTML 错误页伪装媒体流并规范化 `webm`/`mov`。
   - 画质与格式兼容修复：按短边分桶（`2160`/`1440`/`1080`/`720`/`480`/`360`）以准确识别 `1080×1920` 竖屏视频；正确区分 `yt-dlp` JSON 中 `acodec: "none"` 与 `null`/缺省；支持无音轨 B 站视频 `.m4s` 直接封装；当用户明确选择 `1080P+` 但缺少工具链时拒绝静默降级为 `360P/480P`；注入 `deno`/`node` JS 运行时（`apply_yt_dlp_js_runtime`）。
   - `video_tools.rs` & `src-tauri/src/commands/video.rs`：工具安装采用异步 `tokio::fs` + `spawn_blocking` 执行 PE 头校验与原子替换，并在 `AppState` 新增 `video_tools_install_lock: Arc<tokio::sync::Mutex<()>>` 串行化并发安装请求。

3. **视频平台登录态与 Cookie 生命周期加固（`video_auth.rs`、`src-tauri/src/video_auth_bridge.rs`）**
   - 强化 Cookie 过滤：剔除全部控制字符（`!c.is_control()`）；`has_authenticated_cookies` 校验过期时间戳；`VideoAuthVaultStore::save_session` 落盘前清理已过期 Cookie；`build_http_cookie_header` 严格区分 host-only 与通配子域（`include_subdomains` / 前导 `.`）且限制仅发送根路径 Cookie。
   - 临时 Cookie 文件在 Unix 下设为 `0o600`，并新增 `sweep_stale_ephemeral_cookie_files` 于 `MediaPipeline::new` 启动时清零并删除崩溃残留的 `charkle-ck-*.txt`。
   - 新增三态校验枚举 `BilibiliSessionVerifyOutcome::{Authenticated, Unauthenticated, NetworkError}`：仅在服务端明确返回未登录 / `-101` 时自动清理过期 Vault 凭据并广播 `video-auth:changed`，瞬时断网不误删有效会话。
   - `video_auth_open_login` 新增 `clear_existing: Option<bool>` 参数，支持已登录普通账号一键清空会话切换大会员/其他账号；WebView2 COM Cookie 读取/清除加入 `CoTaskMemPwstr` RAII 与 `catch_unwind` 防护，离屏清 Cookie 改为返回 `bool` 确认并带重试退避。

4. **原位绑定、缓存回收与片段标注并发/边界修复（`library_db.rs`、`engine.rs`、`pipeline.rs`、`commands/media.rs`）**
   - `LibraryDatabase` 新增 `active_video_bookmarks()` / `active_video_bookmark_ids()` 单次 SQL 查询，消除缓存统计与回收阶段的 N+1 查库。
   - `MediaPipeline::cache_stats_and_evict_with_report` 返回 `(CacheStats, reverted_bookmark_ids, evicted_other_count)` 且保留真实的 `persisted_budget`（即便传入 `budget_override: Some(0)` 立即释放）；`LiveCharkleEngine::{set_cache_budget_bytes, evict_cache_now}` 同步清理副后端绑定（`cleanup_secondary_remote_bindings_for_asset`）、失效去重指纹并发送 `LibraryChanged`。
   - `attach_video_file_to_bookmark_with_options` 将多 GB SHA-256 计算与原件拷贝卸载至 `spawn_blocking`，落库前重新拉取最新 DB 行避免覆盖下载期间并发写入的标签/笔记/片段标注；多视频帖仅将首个主视频附件（`primary_video_idx`）原位绑定到书签，其余次视频提取为独立素材避免互相覆盖。
   - 片段标注（`upsert_video_clip_annotation`）：限制时间戳上界为 7 天（`MAX_CLIP_TIMESTAMP_SECONDS`），要求 `title` 与 `note` 至少一项非空（Rust、UI、MockTransport 三处一致），去重合并片段时同步比较 `title`。
   - Tauri `cache_stats`、`set_cache_budget_bytes`、`evict_cache_now` 改为 `async` + `spawn_blocking`，避免阻塞 WebView2 UI 线程。

---

### 2.5 前端 IPC、Quick Look、检查器与视频面板精简修复

- **`windows/ui/src/api/transport.ts`**：新增 `TauriIpcError` 与 `normalizeIpcError`，统一包装 `invoke`，保证 Rust 返回的 `{ code, message }` 对象在前端 `catch` 中恒为标准 `Error` 实例。
- **`windows/ui/src/stores/{libraryStore,syncAIStore,coordinatorStore}.ts`**：
  - 释放书签本地视频缓存前仅精准卸载目标书签关联的 `<video>` 元素（不再误卸载独立本地视频）；若后端实际未释放任何项则自增 `mediaRevision` 恢复视图；缓存释放后自动刷新列表与下载缓存统计。
  - `extractLinkMediaAttachment` 替换已有本地视频前先卸载旧 `<video>`，完成后递增 `mediaRevision`。
- **`windows/ui/src/features/quicklook/{QuickLookOverlay,SocialPostViewer,QuickLookStreamingVideoView,VideoClipAnnotationPanel}.tsx`**：
  - `QuickLookOverlay`：移除重复的右侧边缘隐藏栏（统一由顶栏按钮 / `Ctrl+I` 切换 Fill-Left ⇄ Cinema，关闭再重开时重置单次会话覆写）；影院模式底部 HUD 精简为高密核心动作（五星评分 + 加入情绪板 + `···` 菜单）；空格/方向键保护 `<video>`、`<audio>`、`[role="slider"]`、`[data-clip-editor-open="true"]` 与 `[role="alertdialog"][aria-modal="true"]`。
  - `SocialPostViewer` & `QuickLookStreamingVideoView`：视频书签头部压缩为单行；本地视频状态（`常驻离线` / `本地缓存`）与置顶/重新选择画质/定位/释放空间统一收拢为下拉菜单；`<video key={src}>` + 安全 teardown 防止连续切换两个已下载视频书签时清空 `src`；新增 `fallbackCoverSrc`（本地自定义封面优先、失败回退远端封面）；截帧释放临时 Canvas 内存并修正 embed URL `autoplay` 参数去重。
  - `VideoClipAnnotationPanel`：无片段且未展开编辑器时自动收折时间轴与引导文案；拖拽拉手改为 `requestAnimationFrame` 节流；跨面板跳转若未就绪则监听 `loadedmetadata`，未下载本地视频则弹 Toast 提示；校验 `sanitizeClipColorHex`；`Escape` 优先失焦输入框再关闭编辑器；异步保存/删除防切换素材串写。
- **`windows/ui/src/features/inspector/InspectorView.tsx`**：
  - 在 Quick Look 内嵌托管时省略重复缩略图预览卡片（标题改为 `"标题与评分"`）；6 点拖拽手柄改为悬停显现。
  - 快捷操作区重构为两行：第 1 行显式文件夹选择器，第 2 行单行操作条 `[加入情绪板] [拷贝] [定位] [打开来源] [···]`（更多操作含刷新/释放空间/移至回收站）。
  - 媒体信息中的「本地存储」改为可点击下拉菜单（`始终保留离线` / `按需缓存` / `释放本地空间`），色卡条改用统一 `<Tooltip>`。
- **`windows/ui/src/features/video/{VideoDownloadModal,VideoDownloadSettingsSection}.tsx` & `SettingsPanesFoundation.tsx` & `design-system/{ModalShell,Menu,SegmentedControl,ErrorBoundary}.tsx`**：
  - `VideoDownloadModal` 加入探测序号竞态保护（`probeSeqRef`）、`clearExisting` 切换账号流程与等待刷新状态；设置页缓存列表支持多行独立释放加载态（`Set<string>`）与释放含常驻项前的行内二次确认。
  - `ModalShell` 新增 `closeOnEscape`；`DropdownMenu` 浮层层级提至 `z-[170]`；`SegmentedControl` 支持 `disabled`；`ErrorBoundary` 浮层模式使用 `role="alertdialog" aria-modal="true"`。

---

## 3. 与现有待办任务单及跨端协作的衔接说明（接手必读）

> [!IMPORTANT]
> 本轮改动**调整了多个既有 UI 结构与 Rust Crate 路径**，后续认领以下任务单或跨端同步时，请务必以本轮改动后的最新代码为准：

1. **Android 端（`android/rust/charkle-android-ffi`）**：
   - `windows/Cargo.toml` 新增了 `crates/charkle-types` 与 `crates/charkle-media`，`android/rust/charkle-android-ffi/Cargo.lock` 已同步更新。
   - 由于 `charkle-core` 保持了全部模块的 `pub use` 重导出，Android FFI Rust 源码无需改动；后续在 Android 侧跑 `cargo check` / `./android/scripts/verify-android.sh` 时注意保留新的 `Cargo.lock` 依赖图，并可直接复用 `charkle_core::media::document` 做离线文档文本预览。
2. **macOS / iOS / Web 端（视频工作台对齐参考）**：
   - 建议对照核查本次 Windows 侧落地的视频安全与边界加固点：`PublicDnsResolver` DNS 层防 SSRF、有界管道排空防大 JSON 死锁、第三方 CDN 不透传 `SESSDATA`、`yt-dlp` 格式 ID/选择器白名单、竖屏短边分桶与 `acodec: null` 处理、B 站三态验证避免断网误清凭据、`clearExisting` 账号切换，以及 `title` 或 `note` 至少一项非空的片段校验。
   - **macOS / iOS 跟进状态（已落地）**：已核验 `fcf2e81` 同步可靠项（H1–H4、Drive 零变更短路、MCP 代理头与 Figma 非有限值防护）在 `Sources/CharkleCore` / `Sources/CharkleCanvas` 中已完整具备，并将 `f42f258` 新增加固全部同步落地到 `Sources/CharkleCore`（`VideoNetworkSafety` DNS 公网校验与 `SafeVideoRedirectDelegate` 跨主机剥离 Cookie/禁 HTTPS 降级、`VideoAuthCookieCodec` 全控制字符/过期/host-only/路径过滤与 `MediaPipeline.init` 启动清扫残留 Cookie、`BilibiliSessionVerifyOutcome` 三态验证、`VideoDownloadProber` `yt-dlp` 参数白名单/MIME 校验/竖屏短边分桶/无音轨 `.m4s` 封装/拒绝高清静默降级、`VideoClipAnnotation` 7 天时间戳上界与 `MediaKind.detect`/`isPlainTextDocument`/`MediaPipeline.mimeType` 文档格式对齐；macOS `VideoPlatformLoginSheet` 已使用 `.nonPersistent()` 隔离数据存储天然支持无残留切换账号）。Web 端待后续跟进。
3. **Windows 既有待办任务单的增量对齐点**：
   - **[`11-28-windows-document-stack-diff-and-compact-view-parity`](../11-28-windows-document-stack-diff-and-compact-view-parity/prd.md)**：
     - **已提前落地的基础**：`MediaKind::Document` 扩展、`charkle-media/src/document.rs`（OOXML/ODF/UTF-8+GB18030 解析）、`charkle-platform-win/src/document_filter.rs`（Win32 `IFilter` 旧格式解析）、文档假分辨率/主色/AI 视觉隔离、`DocumentMarkdownViewer` 多格式文本预览。
     - **尚未落地（仍归该任务单）**：`AssetRichMetadata.{versionStack, document}` 线协议与 `swift_codec` 同步、`document_content_cache` SQLite 缓存表与 FTS5 文档全文检索、版本栈检测/SimHash 匹配、多模态 Diff 与 Scheme B 双向合并、第 5 画廊视图 `compactList`、`docx-preview` 原版版式预览及主版本 `CF_HDROP` 拷贝。注意新代码路径已移至 `charkle-types/src/models/core.rs` 与 `charkle-media/src/document.rs`。
   - **[`11-29-windows-hover-tooltip-standard`](../11-29-windows-hover-tooltip-standard/prd.md)**：
     - 落地时请注意 UI 结构已变：`TopFilterCapsule.tsx` 的 4 模式 `SegmentedControl` 与密度滑块已移入「视图 ▾」`Popover`；`InspectorView.tsx` 的快捷操作区已重构为单行图标操作条 + `···` 菜单；新增了 `WorkspaceSearch.tsx` 与 `WorkspaceStatusBar.tsx` 需同步纳入无原生 `title=` 清理范围。
   - **[`11-29-windows-context-menu-tag-autocomplete-sync-fastpath`](../11-29-windows-context-menu-tag-autocomplete-sync-fastpath/prd.md)**：
     - 落地时请注意同步状态入口已从顶栏/侧栏迁至底部 `WorkspaceStatusBar.tsx`（固定宽状态防抖动可直接在该状态栏实现）；`SidebarView.tsx` 与 `FolderTree.tsx` 菜单结构已精简合并。
   - **[`11-27-windows-shelf-presentation-modes-and-core-hardening`](../11-27-windows-shelf-presentation-modes-and-core-hardening/prd.md)**：
     - 流式视频本地自定义封面优先 + 远端封面回退已在 `SocialPostViewer.tsx` 与 `QuickLookStreamingVideoView.tsx` 落地；边缘浮窗「托盘展开形态」三档设置仍待实现。

---

## 4. 接手验证与提交检查清单

在将本轮工作区改动正式提交至 `dev`（或打包 Windows Release）前，请在 Windows x64 机器上执行完整门禁（详见 [`windows/AGENTS.md`](../../../windows/AGENTS.md) 与 [`docs/RELEASE_AND_COLLABORATION.md`](../../../docs/RELEASE_AND_COLLABORATION.md)）：

- [ ] **Windows 全量验证**：`pwsh -NoProfile -ExecutionPolicy Bypass -File windows/scripts/verify-windows.ps1`（覆盖 Rust `cargo fmt --all -- --check`、`cargo clippy --workspace --all-targets -- -D warnings`、`cargo test --workspace`、前端 `tsc --noEmit`、`vitest run`、`vite build`）
- [ ] **Android FFI 兼容校验**：`cd android/rust/charkle-android-ffi && cargo check`（确认 `charkle-types` + `charkle-media` 拆包后无断链）
- [ ] **伴生插件回归**（如涉及）：`node --test Resources/BrowserExtension/tests/extension.test.mjs`、`node scripts/test-figma-plugin.cjs`
- [ ] **打包与实机验收**（发版窗口）：`pwsh -File windows/scripts/build-release-nsis.ps1`，核对 `charkle-cli` 统一构建不触发二次全量重编、深色深青外壳与中性画布对比、Office/IFilter 文档预览、以及视频登录切换/高画质探测/缓存释放全链路。
