# Charkle for Linux (ARM64 / aarch64)

基于 **方案 A（共享桌面核心 + 独立 Linux 平台与打包层）** 构建，与 `windows/` 共用 Rust 核心引擎（`charkle-types`、`charkle-core`、`charkle-media`、`charkle-cli`）及前端 UI（`windows/ui`），在 `linux/` 目录下承载 Linux 专属平台适配层、桌面集成脚本与 `.deb` 打包配置。

## 目标发行版与信创系统兼容性矩阵

由于 Tauri v2 在 Linux 端强依赖 `libwebkit2gtk-4.1.so.0`，且二进制向下兼容性受编译机 `glibc` 版本约束，本项目统一以 **Ubuntu 22.04 ARM64 (`glibc 2.35`)** 作为 CI 构建基线：

| 目标系统 | 架构 | 支持状态 | 说明 |
| :--- | :--- | :--- | :--- |
| **Ubuntu 22.04 LTS / 24.04 LTS+** | `arm64` | 原生支持 | 官方源内置 `libwebkit2gtk-4.1-0`，`.deb` 直接安装 |
| **Debian 12 (Bookworm) / 13+** | `arm64` | 原生支持 | 官方源内置 `libwebkit2gtk-4.1-0`，`.deb` 直接安装 |
| **Arch Linux ARM** | `aarch64` | 原生支持 | 安装 `webkit2gtk-4.1` 后使用打包脚本或解包安装 |
| **银河麒麟桌面 V11+ (Kylin V11+)** | `arm64` | 原生支持 | 满足 `glibc >= 2.35` 与 `webkit2gtk-4.1`，兼容 UKUI 桌面 |
| **银河麒麟桌面 V10 SP1 / 统信 UOS V20** | `arm64` | 受限（老底座） | 系统底座为 `glibc 2.31` / `2.28` 且仅含 `webkit2gtk-4.0`，无法直接运行 Tauri v2 原生 `.deb`；需通过容器化运行时、Web 版或独立兼容运行时方案处理 |

## 目录结构

```text
linux/
├── README.md                          # 本文档
├── INTEGRATION.md                     # 将 Linux 平台层接入共享桌面 workspace 的指引
├── ci/
│   └── linux-arm64-deb.yml            # GitHub Actions 模板（复制到 .github/workflows/ 启用）
├── crates/
│   └── charkle-platform-linux/        # Linux 平台适配 crate（对标 charkle-platform-win）
├── packaging/
│   ├── charkle-launcher.sh            # ARM64/信创启动包装脚本（GPU/DMABUF 降级与协议转发）
│   ├── charkle.desktop                # FreeDesktop 桌面入口与 charkle:// 协议注册
│   ├── postinst                       # .deb 安装后钩子（刷新 desktop/mime/icon 缓存）
│   └── postrm                         # .deb 卸载后钩子
└── scripts/
    └── verify-linux.sh                # 本地 / CI 一键检查脚本
```

## ARM64 图形渲染与信创桌面适配

部分 ARM64 设备（如飞腾/鲲鹏集成显卡、虚拟化 GPU、树莓派/RK3588 等）在 WebKit2GTK 4.1 启用 DMA-BUF 硬件合成时可能出现白屏或花屏。`charkle-launcher.sh` 默认检测环境并在已知受限环境下自动注入 `WEBKIT_DISABLE_DMABUF_RENDERER=1`（亦可通过 `CHARKLE_FORCE_DMABUF=1` 手动覆写）。
