# Implement：macOS 反向对齐 Windows 与打磨

## 顺序

1. **Core 轨（`gpt-6.2-sol` 子代理，单个 `delegate_task`，shared checkout）**：C1 → C2 → C3 → C4，每项附单元测试（新增到 `Tests/CharkleTests/`，建议新文件 `MacReverseParityCoreTests.swift`）。子代理只改 `Sources/CharkleCore/` 与 `Tests/CharkleTests/`，不提交。
2. **App 轨（主线程，与 Core 并行）**：先做不依赖 C2 的 F1、F3、F4、F5、F6、F7、F8、F9；Core 回报 C2 API 落地后再做 F2。
3. **收口**：全量校验 → 子代理独立复核（`gpt-6.2-sol`，review 角色，只读）→ 修复复核发现 → 规格更新（F4 例外写入 `native-design-system.md`；视需要补 `backend` 规格）→ 提交。

## 检查清单

- [ ] C1 `DriveFiles.writeFile` 备份-就位-恢复回退 + 测试（含两步都失败的场景）
- [ ] C2 `CharkleEngineProtocol` 租约 API（默认实现）+ `LiveCharkleEngine` 淘汰并集 + 测试
- [ ] C3 视频筛选 SQL（先核对 Swift JSON 键名）+ 测试
- [ ] C4 视频页识别兜底 + 测试（注入失败 fetcher）
- [ ] F1 版本操作 13 处 + 拖放 2 类失败反馈
- [ ] F2 播放恢复（自动 2 次 + 手动重试）+ 租约接入
- [ ] F3 32 个图标按钮 `.accessibilityLabel`
- [ ] F4 override + baseline 延续逻辑
- [ ] F5 面包屑 Tier 0
- [ ] F6 Pinterest 4 处减少动态效果
- [ ] F7 主版本状态行 + 两处用词
- [ ] F8 删除当前文件夹先切目的地
- [ ] F9 探测序号保护

## 校验命令

```bash
# 项目门禁（CONTRIBUTING.md）
swift build --build-tests -Xswiftc -warnings-as-errors && swift test --skip-build

# iOS 共享 Core 编译（Core 轨完成后，尽力而为；无签名）
xcodebuild -project ios/CharkleMobile.xcodeproj -scheme CharkleMobile \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/charkle-ios-dd \
  CODE_SIGNING_ALLOWED=NO build

# 范围守卫：不应出现 windows/ ios/ android/ web/ 改动
git status --short -- windows ios android web
```

App 轨手测项（需要时用 `swift build` 产物启动应用自查）：F2 错误态、F4 延续、F5 宽窄窗口、F8 无闪空。

## 风险与回滚点

- C3 会改变「视频」筛选结果：测试须覆盖未选视频时行为不变。
- F2 涉及播放器状态机：自动重试须在切换素材时取消，避免旧任务作用于新素材。
- F1 改 `manageVersionStack` 返回类型会触及全部调用点：编译器会列出遗漏。
- 两轨并行共用 checkout：Core 子代理只碰 `Sources/CharkleCore/` 与 `Tests/`，主线程只碰 `Sources/CharkleApp/` 与 `Sources/CharkleCanvas/`；`swift build` 期间避免同时构建（`.build` 锁）——子代理构建时主线程暂不构建，反之亦然。
- 每个需求 ID 改动独立，可单独 `git checkout -- <file>` 回滚。

## 启动前

- [ ] `implement.jsonl` / `check.jsonl` 已填入规格条目
- [ ] 用户批准最终规划摘要后运行 `python3 ./.trellis/scripts/task.py start`
