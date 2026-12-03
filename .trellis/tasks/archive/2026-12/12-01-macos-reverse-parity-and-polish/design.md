# Design：macOS 反向对齐 Windows 与打磨

## 边界

| 轨 | 目录 | 实现者 | 约束 |
| --- | --- | --- | --- |
| Core | `Sources/CharkleCore/`、`Tests/CharkleTests/` | `gpt-6.2-sol` 子代理 | iOS 共享：不得 `import SwiftUI`；macOS 专属 API 需 `#if os(macOS)`；`CharkleEngineProtocol` 变更同步 `Stubs/PlaceholderEngine.swift`；`Codable` 向后兼容 |
| App | `Sources/CharkleApp/`、`Sources/CharkleCanvas/` | 主线程 | 遵守 `AGENTS.md` §3 与 `.trellis/spec/macos/native-design-system.md` |

两轨唯一接口是 C2 的播放租约 API（Core 先落地，App 的 F2 再接入）。其余各项互相独立。

## Core 轨

### C1 `DriveFiles.writeFile` 安全回退

现状：`replaceItemAt` 失败 → `removeItem(destination)` → `moveItem(temporary → destination)`，第二步失败即丢旧件。

改为「旧件先改名备份，新件就位后再删备份」：

1. `replaceItemAt` 成功 → 结束（不变）。
2. 失败时：`moveItem(destination → <dir>/.charkle-backup-<UUID>)`；此步失败直接抛错，旧件原地未动。
3. `moveItem(temporary → destination)`；失败则 `moveItem(backup → destination)` 恢复旧件后再抛原错误。
4. 成功后 `try? removeItem(backup)`。

`defer` 仍负责清理临时文件。保留 rclone NFS 不支持 `RENAME_SWAP` 的兼容注释。审计中 `MediaPipeline.swift:438` 的原件安装已用 `replaceItemAt`，不在本项范围内，但实现时需排查同文件其他「先删后移」写法并一并修正。

### C2 播放租约

`CharkleEngineProtocol` 新增（带协议扩展默认实现，返回新 UUID / 空操作，保证 iOS 与其他 conformer 零改动编译）：

```swift
func beginPlaybackLease(for assetID: UUID) async -> UUID   // 返回租约 token
func endPlaybackLease(_ token: UUID) async
```

`LiveCharkleEngine`：内存表 `playbackLeases: [UUID /*token*/: UUID /*assetID*/]`。`evict(keeping:)` 在调用 `media.cache(...)` 前把 `keeping` 与 `Set(playbackLeases.values)` 取并集，使所有淘汰路径（导入、同步、更新、预算调整、手动清理）一并受保护。同一素材多 token 时，全部释放才解除保护。租约仅存内存，进程退出即失效，无需持久化。`PlaceholderCharkleEngine` 用默认实现即可，`Stubs/PlaceholderEngine.swift` 保持同步检查。

### C3 视频筛选 SQL

`LibraryDatabase` 的 `filters.kinds` 分支：当 `kinds` 含 `.video` 时，子句改为

```sql
(a.kind IN (…) OR (a.kind='webBookmark' AND (
   json_extract(CAST(a.payload AS TEXT), '$.richMetadata.socialPost.hasVideo') = 1
   OR lower(coalesce(json_extract(CAST(a.payload AS TEXT), '$.richMetadata.socialPost.platform'), '')) IN ('youtube','bilibili')
   OR json_extract(CAST(a.payload AS TEXT), '$.richMetadata.webPage.hasVideo') = 1)))
```

与 Rust 版逐字对齐。实现前须核对 Swift `AssetRecord` 的 JSON 编码键名（`richMetadata` / `socialPost` / `webPage` / `hasVideo` / `platform` 的实际 `CodingKeys`，以及平台枚举的 raw value），以实际编码为准。单类型时的 `a.kind=?` 快路径在含视频时同样替换。计数与侧栏统计若复用同一筛选构造，则自动生效。

### C4 视频页识别兜底

对照 `windows/crates/charkle-media/src/video_platform.rs` 的 `:297`（B 站合集/分 P 查询参数与 HTML 回退）、`:436`（YouTube 元数据全失败时的最小记录）、`:1152`（番剧、Vimeo、Twitch 等 URL 判定），补齐 `VideoPlatformResolver.swift` 与 `WebBookmark.swift`。网络失败时仍返回「可识别为视频书签」的最小结果（标题可回退为 URL / 平台名），不抛错中断导入。测试用 URL 样例 + 注入失败的 fetcher，不访问真实网络。

## App 轨

### F1 失败反馈

- `LibraryStore.manageVersionStack` 改为失败返回 `nil`（`[AssetRecord]?`），`setPrimaryVersion` / `unstackVersion` 等透传。13 个调用点：`guard let` 失败时 `coordinator.showToast(…, tone: .error)`（文案取 `lastError` 或固定「操作失败，请重试」），成功才显示原成功提示。
- 侧栏拖入文件夹：使用 `moveAssets` 的 `Bool` 结果分支提示。
- `MoodboardStore.addAssetsToSpecificBoard` 改为返回 `Bool`：读取失败、保存失败（去掉 `try?`，记录错误）均返回 `false`；调用点据此分支提示。
- 同轮排查同类模式（`_ = await library.…` 后紧跟成功提示）并一并修正。

### F2 播放恢复与租约

- 播放器观察 `AVPlayerItem.status == .failed` 与 `AVPlayerItemFailedToPlayToEndTime`。错误分类：网络/文件暂不可用（`NSURLErrorDomain`、`AVFoundationErrorDomain` 的 I/O 类错误）视为短暂错误 → 自动重试 2 次（350ms / 850ms），重建 `AVPlayerItem`（必要时重新 `resolveOriginalURL`），seek 到出错前 `currentTime` 并恢复播放状态；进入 `playing` 后重置计数。
- 耗尽或致命错误 → 播放区显示错误态 +「重试」按钮，手动重试同样恢复位置。
- 租约：Quick Look 解析出原件 URL 且素材为视频/音频时 `beginPlaybackLease`，在 `task(id: asset.id)` 切换与 `onDisappear` 时 `endPlaybackLease`。`LibraryStore` 提供薄封装。
- 在线流（已有换源/嵌入回退）保持不变。

### F4 检查器手动显隐延续

`quickLookInspectorOverride: Bool?` 旁新增 `quickLookOverrideBaseline: Bool?`，记录做出手动选择时规则解析出的默认值（`resolvedQuickLookMode == .fillLeft`）。`task(id: asset.id)` 中不再无条件清空：若新素材的规则默认值 == baseline，则保留 override，否则清空 override 与 baseline。两者为视图状态，关闭 Quick Look 即自然丢弃。未启用格式规则/影院模式时维持写 `coordinator.isInspectorVisible` 的 1:1 同步路径不变。同步更新 `native-design-system.md` §3 的 1:1 同步说明，补充此例外。

### F5 面包屑

在 `ViewThatFits` 最前插入新 Tier 0：所有祖先逐个 `parentFolderCrumbButton(_, maxWidth: nil)` + `breadcrumbChevron`，再接当前文件夹。仅在 `crumbs.count > 2` 时有意义（≤2 时现有 Tier 1 已是完整路径）。修正原 Tier 1 注释。

### F6 / F7 / F8 / F9

- F6：4 个入口的 `withAnimation(…)` 改为 `CharkleMotion.accessible(…, reduced: reduceMotion)`，与全库模式一致。
- F7：三视图菜单在「已是主版本」时改为不可交互的状态行（如带 `checkmark` 的「当前主版本」），而非灰色命令；统一两处用词。
- F8：删除当前所在文件夹时先切目的地到「全部素材」再执行删除与刷新（调整 `LibraryStore` 删除流程或侧栏回调顺序，保证不出现空画廊中间帧）。
- F9：`VideoDownloadModal` 增加单调递增 `probeGeneration`，发起时自增并捕获，回包时不等于当前值即丢弃。

## 兼容与回滚

- 无持久化格式变更：C3 只改查询；C2 租约仅存内存；`/.charkle/` 线协议不变。
- 每项改动彼此独立，可按需求 ID 单独回滚。最高风险点为 C3（筛选结果变化）和 F2（播放器状态机），各自有测试或手测项兜底。
