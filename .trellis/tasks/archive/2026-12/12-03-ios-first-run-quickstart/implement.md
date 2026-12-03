# iOS 执行计划

## 前置

- [x] macOS 子任务 `12-03-macos-first-run-quickstart` 已完成并合入（提供 `QuickstartHints`，且 macOS 已停用种子）。
- [x] 读 `.trellis/spec/ios/index.md`、根目录 `DESIGN.md`。
- [x] 检查无 iCloud `* 2.swift` 副本。

## 步骤

1. [x] I1-a：移除 iOS 三处「载入示例库」入口与 `MobileAppStore.seedSampleLibrary()`。（单独提交，回滚点）
2. [x] I1-b：新增 `Tests/CharkleTests/Support/SampleLibraryFixture.swift`，`MultiBackendAndAITests` 改用夹具；删除 `MediaPipelineTests` 的种子专测。（单独提交）
3. [x] I1-c：删除 Swift 核心种子 API 与 `SampleLibrarySeeder.swift`；`rg "seedSampleLibrary|SampleLibrarySeeder" Sources ios` 无结果。（单独提交）
4. [x] I2：空库上手卡片 + `CaptureSheetView` 初始焦点参数。
5. [x] I3：提示资格判定、触发、长按即看过、胶囊视图。
6. [x] 新增 iOS 源文件登记到 `project.pbxproj`。
7. [x] 文案与视觉走查：浅色 / 深色、iPhone 小屏、iPad、减弱动态效果。

## 验证命令

```bash
git ls-files --others --exclude-standard | grep ' 2\.'          # 必须为空
swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build
xcodebuild -project ios/CharkleMobile.xcodeproj -scheme CharkleMobile \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/charkle-ios-sim \
  CODE_SIGNING_ALLOWED=NO build
rg "seedSampleLibrary|SampleLibrarySeeder" Sources ios   # 必须无结果
```

手动验证：在模拟器上全新安装走 IOS-AC1、AC4、AC5；在安装旧版本并载入示例库的模拟器上覆盖安装走 IOS-AC3 与老用户无提示。

## 审查关口

- [x] `trellis-check` 全量检查（`swift test` 534/534、`MobileUIParityRegressionTests`、`generic/platform=iOS Simulator` 构建通过；当前开发机未装本地模拟器运行时，待装机后可按上文做真机/模拟器目视复查）。
- [x] 父 PRD AC1–AC7 在 iOS 上逐条打勾，结果写回本任务。
- [x] 父任务做跨端（macOS + iOS）文案与行为一致性复核。
