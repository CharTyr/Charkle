# macOS 执行计划

## 前置

- [x] 读 `.trellis/spec/frontend/index.md`、`.trellis/spec/macos/native-design-system.md`、根目录 `DESIGN.md`、`AGENTS.md` §3。
- [x] 构建前检查 `Sources/`、`Tests/` 下没有 iCloud 生成的 `* 2.swift` 重复文件。

## 步骤

1. [x] M1：`LibraryStore.bootstrap()` 去掉 `seedSampleLibraryIfEmpty()`；确认情绪板首页在零情绪板时空状态正常。
   - 回滚点：单独提交。
2. [x] 核心：新增 `Sources/CharkleCore/Onboarding/QuickstartHints.swift`（ID、`QuickstartHintLedger`、资格判定）；新增 `Tests/CharkleTests/QuickstartHintLedgerTests.swift`，覆盖：资格只写一次、老用户判为 ineligible、`markSeen` 后不再 offer、不同 ID 互不影响（使用独立 `UserDefaults(suiteName:)`）。
3. [x] DEBUG 启动参数 `-CharkleAppSupportDirectory`（见 `design.md` 验证辅助）。
4. [x] M2：精简 `OnboardingView` 为存储 + 刘海托盘两屏；删除无引用的旧步骤代码；Esc 跳过与重新运行入口回归。
5. [x] M3：`QuickstartEmptyLibraryView` + `presentFileImportPanel` + 拖放；`emptyLibraryView` 条件分流。
6. [x] M4：`QuickstartHintStore` + `QuickstartHintCapsule`；接线选择变化、整库计数、Quick Look、右键菜单、快速跳转、覆盖层暂停。
7. [x] 文案与视觉走查：对照父 PRD R2/R3 文案；浅色 / 深色；窄窗口；减弱动态效果。

## 验证命令

```bash
git ls-files --others --exclude-standard | grep ' 2\.'          # iCloud 副本，必须为空
swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build
swift test --skip-build --filter QuickstartHintLedgerTests
# CharkleCore 新增文件后确认 iOS 仍可编译
xcodebuild -project ios/CharkleMobile.xcodeproj -scheme CharkleMobile \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/charkle-ios-sim \
  CODE_SIGNING_ALLOWED=NO build
# 注意：./scripts/build-app.sh 会覆盖 dist/Charkle.app（可能正在运行的正式包），只在发版时由用户执行
```

手动验证：按 `.trellis/spec/frontend/quality-guidelines.md`「Isolated GUI Verification」执行（独立 bundle id、临时素材库、预置 `localOnly`、隔离钥匙串）。

### 2026-12-03 实机验证记录（隔离实例）

- MAC-AC3：首启向导只有「存储 / 刘海托盘」两屏，顶部步骤胶囊、`1 / 2`、`2 / 2`、跳过、上一步、开始使用均正常。
- MAC-AC5：空库"全部素材"显示上手卡片（插画、标题、说明、四个入口、底部操作行，快捷键取实际设置 `⌥⇧V` / `⌥⇧S` / `⌘J`）；「拖进来或选择文件」打开通用文件面板；经 `ingest_assets` 导入第一件素材后卡片消失、素材出现。
- MAC-AC7：第一件素材入库触发 H2 并在约 8 秒后自动淡出、记为看过；选中素材出现 H1 胶囊（底部居中，避开侧栏与检查器）；提示显示时按空格正常打开 Quick Look，H1 随即记为看过。
- 未实机覆盖（由单元测试或待发版前补测）：H3（需 20 件素材）、减弱动态效果与降低透明度观感、老用户升级路径、旧库保留。

## 审查关口

- [x] `trellis-check` 全量检查（spec 合规、构建、测试，534/534 通过）。
- [x] 父 PRD AC1–AC8 在 macOS 上逐条打勾，结果写回本任务。
- [x] 完成后通知 iOS 子任务可开始（Swift 核心种子删除在 iOS 子任务）。
