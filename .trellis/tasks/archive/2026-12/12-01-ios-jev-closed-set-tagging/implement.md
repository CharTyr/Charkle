# Implement：iOS 闭集自动打标入口

> 轻量 UI 接线任务，复用 Core 既有 `typeSafeConfig()` / `saveTypeSafeConfig(_:apiKey:)` / `hasStoredTypeSafeKey()` / `testTypeSafeConnection(...)` / `enrichAssetsWithCloudAI(ids:)`，不另写 design.md；契约见 prd 与 research §6。

## 步骤

1. **Store 配置**：`MobileAppStore` 增 `typeSafeConfig`、`hasStoredTypeSafeKey`、`typeSafeModels`、`isTestingTypeSafe` 与加载/保存/清除/测试方法；`bootstrap` 刷新。
2. **重打标引擎**：重构 `retagAssets(_:) -> MobileRetagOutcome`（门控、`withTaskGroup` 滑动窗口、进度三件套与 `enrichEngineLabel`、`activeRetagBatchID` 守卫、`cancelRetagging()`、`beginBackgroundTask` 保活、回收站过滤、错误透传）；更新 3 处现有入口的结果提示。
3. **设置页**：`MobileSettingsRoute.aiTagging` + 新文件 `MobileAITaggingSettingsView.swift`（登记 pbxproj）。
4. **入口 UI**：检查器「标签」板块按钮与进行中态；多选浮栏批量入口（iPad 独立按钮 / iPhone 菜单首项）；`RootShellView` 全局进度胶囊；未配置 Toast「去设置」。
5. **测试**：扩展 `TypeSafeVisualGroundingTests`（iOS 接线源码断言）。
6. **验证**：清理 iCloud `* 2.*` → macOS 严格构建 + 全量测试 → iOS 模拟器构建（`-derivedDataPath /tmp/charkle-ios-jev`）。

## 回滚点

- Store（1–2）与 UI（3–4）分组提交。
