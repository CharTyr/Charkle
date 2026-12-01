# Implement：iOS 视频工作台

前置：兄弟任务 `12-01-ios-video-playback-reliability` 的 `MobileVideoPlaybackBridge` 与 `downloadAndBindBookmarkVideo` 已合入工作区。

## 步骤

1. **Core（委派）**：`isNativelyDownloadableAndPlayableOnIOS`、B 站渐进式带 Cookie 探测与下载、YouTube/抖音/网页 iOS 收敛、非 macOS 显式拒绝不兼容选项；补 `VideoStudioClipsAuthCacheTests` 用例。验证：`swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build`。
2. **Store**：`MobileAppStore` 增 `clipThumbnailURL`、`videoAuthStatuses` 三件套、探测透传；`bootstrap` 并行刷新账号状态。
3. **片段工作室**：新建 `MobileVideoClipStudioView.swift`（时间轴、手柄、平移、设起点/终点、微调、区间/循环、关键帧三态），登记 pbxproj；`AssetDetailView` 接入（iPad 内联、iPhone 底栏入口 + 半屏编辑），`DetailInspectorPanel` 片段列表联动；外接键盘 `I`/`O`/`L`。
4. **平台登录**：新建 `MobileVideoPlatformLoginSheet.swift`，登记 pbxproj；`MobileSettingsView` 增「视频平台账号」区。
5. **画质面板**：新建 `MobileVideoDownloadSheet.swift`，登记 pbxproj；替换社媒/网页视频的下载入口。
6. **回归断言**：`MobileUIParityRegressionTests` 增本任务源码契约与 pbxproj 登记检查。
7. **验证**：macOS 严格构建 + 全量测试；iOS 模拟器构建（`-derivedDataPath /tmp/charkle-ios-studio`）；构建前清理 iCloud `* 2.*` 副本。

## 审查门

- 第 1 步 Core 改动完成后先审（只读委派），再接 UI。
- 全部完成后由父任务统一做跨子任务只读审查。

## 回滚点

- 每步可独立回退；第 1 步与 UI 解耦（纯函数 + 平台条件编译）。
