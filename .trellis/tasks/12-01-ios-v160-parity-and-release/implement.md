# Implement：iOS 1.6.0 跟进（父任务）

## 顺序

1. `task.py start` 子任务 ① `12-01-ios-video-playback-reliability` → 按其 implement.md 完成、验证、本地提交、归档。
2. ④ `12-01-ios-inspector-preview-parity` → 同上。
3. ② `12-01-ios-video-studio-clips-auth` → 同上。
4. ③ `12-01-ios-library-outcomes-filter-sort` → 同上。
5. ⑤ `12-01-ios-jev-closed-set-tagging` → 同上。
6. 父任务收尾（见 design.md「发版」1–6）。

## 每个子任务的完成定义

- implement.md 全部步骤完成；验收标准勾选；macOS 严格构建 + 全量测试、iOS 模拟器构建通过；审查门问题已修；本地提交（不推送）。

## 验证命令

```bash
# iCloud 冲突副本检查（构建前）
git ls-files --others --exclude-standard | grep ' 2\.'
# macOS
swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build
# iOS 模拟器
xcodebuild -project ios/CharkleMobile.xcodeproj -scheme CharkleMobile -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/charkle-ios-sim CODE_SIGNING_ALLOWED=NO build
# iOS 真机 Release（发版）
xcodebuild -project ios/CharkleMobile.xcodeproj -scheme CharkleMobile -configuration Release -destination 'generic/platform=iOS' -derivedDataPath /tmp/charkle-ios-release CODE_SIGNING_ALLOWED=NO build
```

## 回滚点

- 每个子任务一组本地提交，可按组 `git revert`。
- 发版前任何一步失败都不推送；Release 只追加资产与段落，不改 macOS 部分。
