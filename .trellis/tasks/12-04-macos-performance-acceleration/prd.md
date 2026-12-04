# macOS 全链路无损性能优化（Core + Canvas + App）

## 1. 目标与非目标

### 目标
在不影响任何现有功能、数据语义、`/.charkle/` 跨端同步线协议与交互体验的前提下，系统性消除 macOS 端（共享 `Sources/CharkleCore` + `Sources/CharkleCanvas` + `Sources/CharkleApp`）在大规模素材库（2k → 20k → 100k）、大情绪板（200+ 节点）、批量导入、相似图/目录建议、智能去重、云同步与高频视图交互中的算法退化、重复全库扫描、冗余 I/O 与主线程阻塞，并以可复现的前后实测基准与全量等价性回归测试验证收益。

### 明确不做（范围边界）
- 不修改 Windows（`windows/`）、Android（`android/`）、Web（`web/`）、iOS 壳层（`ios/`）或浏览器扩展代码（仅通过共享 `Sources/CharkleCore` 自然惠及 iOS 核心，保持 `#if os(macOS)` 边界与零 SwiftUI 依赖）。
- 不牺牲视觉画质、检索召回（例如不用丢召回的近似 ANN 替换 `MoodboardCurator` 混合评分与多样性重排）、版本栈主版本防误发保护、同步 CRDT 线协议兼容性或数据安全守卫（R1/R2/R4）。
- 不做拍脑袋微优化或仅改 UI 节流掩盖慢计算。

---

## 2. 核心验收标准（Acceptance Criteria）

1. **可复现规模基准（Phase 0 → Final）**：
   - 新增独立大规模基准与等价性测试套件（覆盖 2k / 20k 规模的 DB 查询、最近素材/收件箱计数、相似图 & 目录建议、音频与视觉去重、缓存统计/淘汰、情绪板大画板拓扑/吸附/组框重排、缩略图定向失效、Compact Index / Filmstrip / Pinterest 索引与 `LibraryStore` 增量派生缓存）。
   - 记录优化前（Baseline）与优化后（After）真实毫秒级实测对比，关键热点实现 10×～100×+ 量级提升且输出与基线 100% 字节/语义等价。
2. **零功能与体验回归**：
   - `swift build --build-tests -Xswiftc -warnings-as-errors` 零警告通过。
   - `swift test --skip-build` 全部测试（包含全部现有性能契约测试 `PerformanceCoreTests`、`PerformanceCanvasTests`、`PerformanceUIStoresTests`、`PerformanceAndNotchTests` 及数据安全/同步/画布/文档/视频回归测试）100% 通过。
   - `node scripts/test-figma-plugin.cjs` 通过。
3. **契约与纯度守卫**：
   - 严格保留 `/.charkle/` 同步线格式（大写 UUID、Cocoa Epoch、HLC 冲突合并、`AssetChanges.excluded`）、`LibraryDatabase` 的 `PRAGMA data_version` 跨连接缓存失效与回滚清缓存语义、Swift 6.2 `NonisolatedNonsendingByDefault` 并发安全、以及 `PerformanceUIStoresTests` 全部源码与行为契约。
   - 保持仓库纯净（无硬编码个人路径、无外品/作者提及、无敏感信息）。
