# Linux 平台层接入共享 Workspace 指引（方案 A）

本文件记录如何将 `linux/crates/charkle-platform-linux` 与 `windows/` 下的共享桌面核心（`charkle-core`、`charkle-media`、`charkle-types`、`windows/src-tauri`、`windows/ui`）完成编排，避免直接破坏现有 Windows 构建。

## 1. 在 `windows/Cargo.toml` 中注册 Linux 平台 crate

将 `../linux/crates/charkle-platform-linux` 加入 `[workspace].members`：

```toml
[workspace]
members = [
  "crates/charkle-types",
  "crates/charkle-core",
  "crates/charkle-media",
  "crates/charkle-cli",
  "crates/charkle-platform-win",
  "../linux/crates/charkle-platform-linux",
  "src-tauri",
]
```

## 2. 在 `windows/src-tauri/Cargo.toml` 中使用条件依赖

```toml
[target.'cfg(target_os = "windows")'.dependencies]
charkle-platform-win = { path = "../crates/charkle-platform-win" }

[target.'cfg(target_os = "linux")'.dependencies]
charkle-platform-linux = { path = "../../linux/crates/charkle-platform-linux" }
```

## 3. 在 `windows/src-tauri/src/` 中隔离平台分支

* 将 `original_media_win.rs` 标记为 `#[cfg(target_os = "windows")]`，并在同级新增 `#[cfg(target_os = "linux")] mod original_media_linux;` 委托给 `charkle_platform_linux::originals_watcher`。
* 在 `desktop.rs` 与 `commands/native.rs` 中，通过 `#[cfg(target_os = "windows")]` / `#[cfg(target_os = "linux")]` 路由至对应平台实现：
  * 回收站 -> `charkle_platform_linux::recycle`
  * 文件管理器定位/打开 -> `charkle_platform_linux::shell_open`
  * 密钥安全存储 -> `charkle_platform_linux::vault`
  * 剪贴板 -> `charkle_platform_linux::clipboard`
  * 截屏 -> `charkle_platform_linux::capture`
  * 休眠唤醒监听 -> `charkle_platform_linux::wake`
  * 悬浮架（Shelf）与窗口策略 -> `charkle_platform_linux::shelf_linux` / `windowing`
  * 本地 OCR / 缩略图 / 外拖 / 挂载检测 -> 对应模块

## 4. 在 `tauri.conf.json` 中启用 Linux `.deb` 打包配置

在 `bundle.linux.deb` 下配置依赖与自定义文件：

```json
{
  "bundle": {
    "linux": {
      "deb": {
        "depends": [
          "libwebkit2gtk-4.1-0",
          "libgtk-3-0",
          "libayatana-appindicator3-1 | libappindicator3-1",
          "xdg-utils"
        ],
        "desktopTemplate": "../../linux/packaging/charkle.desktop",
        "postInstallScript": "../../linux/packaging/postinst",
        "postRemoveScript": "../../linux/packaging/postrm",
        "files": {
          "/usr/bin/charkle-launcher": "../../linux/packaging/charkle-launcher.sh"
        }
      }
    }
  }
}
```

## 5. 启用 ARM64 `.deb` 自动构建 CI

将 `linux/ci/linux-arm64-deb.yml` 复制到 `.github/workflows/linux-arm64-deb.yml` 即可在 `ubuntu-22.04-arm` Runner 上原生构建 ARM64 `.deb`。
