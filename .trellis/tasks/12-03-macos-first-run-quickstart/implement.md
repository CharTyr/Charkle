# macOS 执行计划

## 前置

- [ ] 读 `.trellis/spec/frontend/index.md`、`.trellis/spec/macos/native-design-system.md`、根目录 `DESIGN.md`、`AGENTS.md` §3。
- [ ] 构建前检查 `Sources/`、`Tests/` 下没有 iCloud 生成的 `* 2.swift` 重复文件。

## 步骤

1. [ ] M1：`LibraryStore.bootstrap()` 去掉 `seedSampleLibraryIfEmpty()`；确认情绪板首页在零情绪板时空状态正常。
   - 回滚点：单独提交。
2. [ ] 核心：新增 `Sources/CharkleCore/Onboarding/QuickstartHints.swift`（ID、`QuickstartHintLedger`、资格判定）；新增 `Tests/CharkleTests/QuickstartHintLedgerTests.swift`，覆盖：资格只写一次、老用户判为 ineligible、`markSeen` 后不再 offer、不同 ID 互不影响（使用独立 `UserDefaults(suiteName:)`）。
3. [ ] DEBUG 启动参数 `-CharkleAppSupportDirectory`（见 `design.md` 验证辅助）。
4. [ ] M2：精简 `OnboardingView` 为存储 + 刘海托盘两屏；删除无引用的旧步骤代码；Esc 跳过与重新运行入口回归。
5. [ ] M3：`QuickstartEmptyLibraryView` + `presentFileImportPanel` + 拖放；`emptyLibraryView` 条件分流。
6. [ ] M4：`QuickstartHintStore` + `QuickstartHintCapsule`；接线选择变化、整库计数、Quick Look、右键菜单、快速跳转、覆盖层暂停。
7. [ ] 文案与视觉走查：对照父 PRD R2/R3 文案；浅色 / 深色；窄窗口；减弱动态效果。

## 验证命令

```bash
git ls-files --others --exclude-standard | grep ' 2\.'          # iCloud 副本，必须为空
swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build
swift test --skip-build --filter QuickstartHintLedgerTests
# CharkleCore 新增文件后确认 iOS 仍可编译
xcodebuild -project ios/CharkleMobile.xcodeproj -scheme CharkleMobile \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/charkle-ios-sim \
  CODE_SIGNING_ALLOWED=NO build
./scripts/build-app.sh
```

手动验证（DEBUG，临时目录，不碰真实素材库）：

- 新用户：`-CharkleAppSupportDirectory <临时目录> -charkle.hasCompletedOnboarding NO -charkle.quickstart.eligibility ""` 启动，走 MAC-AC1、AC3、AC5、AC7。
- 老用户：同一临时目录先导入几件素材后，以 `-charkle.hasCompletedOnboarding YES -charkle.quickstart.eligibility ""` 启动，走 MAC-AC4、AC8。
- 旧库保留：用旧版本在临时目录生成带示例内容的库，再用新版本打开，走 MAC-AC2。

## 审查关口

- [ ] `trellis-check` 全量检查（spec 合规、构建、测试）。
- [ ] 父 PRD AC1–AC8 在 macOS 上逐条打勾，结果写回本任务。
- [ ] 完成后通知 iOS 子任务可开始（Swift 核心种子删除在 iOS 子任务）。
