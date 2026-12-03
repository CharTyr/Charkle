# Android 快速提取主体与去除背景技术设计

## 1. 模块边界（严禁侵入 `windows/Cargo.toml`）
1. **Kotlin 端侧推理层 (`android/app/src/main/java/com/charkle/android/cutout/`)**：
   - `SubjectCutoutProvider` 接口与调度器（并发信号量上限 `2`，运行在 `Dispatchers.Default` / `Dispatchers.IO`，主线程零磁盘 IO 与位图解码）：
     - `MlKitSubjectCutoutProvider`：先通过 `GoogleApiAvailability` 与 `ModuleInstallClient` 检查/拉取 `SubjectSegmentation` 模块，开启 `.enableForegroundConfidenceMask()` 读取 Float 掩码并按原图 EXIF 归正分辨率合成透明 PNG。
     - `OnnxSubjectCutoutProvider`：无 GMS 或模块拉取失败时接管，将 Apache-2.0 `isnet-general-use` FP16 模型经 HTTPS + SHA-256 校验写入 `context.noBackupFilesDir/models/cutout/`，使用 `onnxruntime-android`（NNAPI / XNNPACK）输出浮点掩码并共用同一后处理管线（无主体阈值 `fg < 0.1% || bg < 0.5%`、2% 安全留白紧致裁切、PNG Straight Alpha 编码）。
2. **UniFFI 持久化入口 (`android/rust/charkle-android-ffi` -> `windows/crates/charkle-core`)**：
   - 新增平台无关持久化接口 `commit_subject_cutout_png(source_asset_id, png_path, mode)`，由 Kotlin 推理生成的临时 PNG 文件路径交由 Rust 核心完成：元数据继承（零硬编码标签）、透明旁路缩略图生成、透明前景主色提取、`upsertAsset` HLC 同步日志与 `.newVersion` 版本栈入栈（`pin_as_primary: false`），并立即清理临时文件。
3. **验证门禁**：
   - `android/scripts/verify-android.sh`（Rust FFI 检查 + Kotlin 单元测试 + Compose 编译）。
   - 覆盖真机 GMS 路径与无 GMS / 离线降级路径、EXIF 旋转照片、无主体纯色图、批量取消与 `noBackupFilesDir` 存储路径断言。
