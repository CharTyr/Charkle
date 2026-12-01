# Implement：视频规格同步保真与本地提取

## 前置

- 等待任务 `12-01-macos-reverse-parity-and-polish` 的 Core 轨（C1–C4）子代理完成并通过校验（同改 `LiveCharkleEngine` / `MediaPipeline`，避免并发冲突）。

## 顺序

1. **Core（`gpt-6.2-sol` 子代理，shared checkout，私有 `--scratch-path`）**：V1 模型 + 未知键保留 + 合并 + 往返测试 → V2 提取器 + 接入点 + 测试。只改 `Sources/CharkleCore/`、`Tests/CharkleTests/`。
2. **界面（主线程）**：V1 模型落地后做 V3 检查器规格卡。
3. **收口**：全量校验 → `gpt-6.2-sol` 只读复核 → 修复 → 规格更新（`.trellis/spec/cross-platform/index.md` 记录 `videoMetadata` 与 Apple 端未知键保留契约）→ 提交。

## 检查清单

- [ ] V1 `VideoTechnicalMetadata` + `sanitized()`，与 Rust 逐字段对齐
- [ ] V1 `RichMetadata.extraFields` 未知键保留 + `isEmpty` 判定更新
- [ ] V1 刷新合并语义 + 同步往返测试（含 Windows 样例 payload）
- [ ] V2 AVFoundation 提取器 + 编码标签表对齐 Windows
- [ ] V2 导入/绑定/释放/懒补录接入 + 测试（测试内生成 MP4/MOV 样本）
- [ ] V3 检查器「视频规格」板块 + 定制持久化兼容 + 在线书签「未下载」

## 校验命令

```bash
swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build
xcodebuild -project ios/CharkleMobile.xcodeproj -scheme CharkleMobile \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/charkle-ios-dd \
  CODE_SIGNING_ALLOWED=NO build
git status --short -- windows ios android web   # 应为空
```

## 风险与回滚点

- `extraFields` 编码顺序/重复键：往返测试锁定。
- 懒补录会生成同步操作：确保只在规格为空时触发一次，避免反复写入。
- 检查器板块枚举新增成员：已保存的板块顺序偏好需向后兼容追加。
