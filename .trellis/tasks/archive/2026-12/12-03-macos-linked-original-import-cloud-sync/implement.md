# 实施计划：macOS 连接（索引）式本地导入与云同步

## 执行步骤

1. **Core 层模型、零复制入库与云同步门控**
   - [x] `MediaModels.swift` / `CoreModels.swift` / `SyncOperations.swift`：新增 `.linkedFileURL(URL)`、`AssetRecord.linkedOriginalPath`（排除出同步流水 delta）。
   - [x] `LocalImportTransfer.swift`：新增 `LocalImportMode.link`（macOS 限定暴露）、`linkableSources` 与 `applyingImportMode`。
   - [x] `MediaPipeline.swift` / `MediaPipeline+Cache.swift` / `LiveCharkleEngine.swift` / `PlaceholderEngine.swift`：拆分 `storedOriginal` 与 `cachedOriginal`，实现 `<LibraryDataDir>/LinkedOriginals/<UUID>.json` APFS 书签描述符、零复制 `ingest`、目录递归连接导入与路径自愈。
   - [x] `DriveSyncEngine.swift`：`localOnly` 跳过连接原件外拷，`isCloudBacked` 云同步自动扫描上传未绑定云端 ID 的连接原件并同步最新文件摘要。
2. **macOS 导入协调器、全入口接线与快捷键**
   - [x] 更新 `LocalFileImportCoordinator`（`Plan.inputs`、`⌘⌥` 修饰键、四按钮询问弹窗、连接导入完成 Toast）。
   - [x] 更新 `CharkleAppEntry`、`NotchShelfController`、`NotchShelfView`、`SidebarView`、`MainWindowView`、`MoodboardCanvasView` 全部导入与粘贴入口，统一传入 `plan.inputs` 并支持 `⌃⌥⌘V`「粘贴并连接」。
   - [x] 更新 `LibrarySettingsPane` 副标题说明与 `OnboardingView` 复用检查。
3. **访达定位、检查器展示与前台外改刷新**
   - [x] `LibraryStore`：`resolveFinderFileURL` 优先定位连接源路径；外部打开或选中连接原件后监听应用回前台刷新哈希与缩略图。
   - [x] `InspectorView`：「原文件」状态区分 `已连接` / `云端（原路径未就绪）` / `原文件未找到`，连接素材改标题不触发源目录改名弹窗。
4. **测试覆盖、严格构建与规范文档更新**
   - [x] 更新 `Tests/CharkleTests/LocalImportTransferTests.swift` 并新增 `Tests/CharkleTests/LinkedOriginalImportAndSyncTests.swift`，覆盖连接导入零复制、书签移位自愈、废纸篓/彻底删除保护、`localOnly` 不拷贝原件、`isCloudBacked` 云同步上传携带原件及流水无路径泄露。
   - [x] 执行 `swift build --build-tests -Xswiftc -warnings-as-errors`、`swift test --skip-build`、`node scripts/test-figma-plugin.cjs` 与仓库纯净度检查。
   - [x] 同步更新 `docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md`、`.trellis/spec/backend/index.md` 与 `.trellis/spec/frontend/index.md`。

## 验证命令

```bash
swift build --build-tests -Xswiftc -warnings-as-errors
swift test --skip-build
node scripts/test-figma-plugin.cjs
```

## 回滚策略

- 所有数据库与模型改动均为向后兼容可选列/可选字段（`linkedOriginalPath` 默认为 `nil`）与独立目录（`LinkedOriginals/`），回滚单次提交即可无损恢复至仅「复制 / 移动」行为。
