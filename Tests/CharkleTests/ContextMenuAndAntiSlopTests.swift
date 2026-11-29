import Foundation
import Testing

@Suite("Unified macOS Context Menus & Anti-Slop Copy Regression Tests")
struct ContextMenuAndAntiSlopTests {

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // CharkleTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private func readSource(_ relativePath: String) throws -> String {
        let url = Self.repoRoot.appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test("All 4 macOS gallery views share unified context menu structure and retired legacy labels")
    func galleryContextMenusUnifiedContracts() throws {
        let galleryFiles = [
            "Sources/CharkleCanvas/VirtualizedMasonryView.swift",
            "Sources/CharkleApp/Views/CompactIndexGalleryView.swift",
            "Sources/CharkleApp/Views/GalleryFilmstripView.swift",
            "Sources/CharkleApp/Views/GalleryRingView.swift"
        ]

        let requiredLabels = ["快速预览", "移动到", "加入情绪板", "更多操作", "发送到 PureRef"]
        let retiredLabels = ["沉浸预览", "设为主版本（锁定对外发送）"]

        for path in galleryFiles {
            let source = try readSource(path)
            for label in requiredLabels {
                #expect(source.contains(label), "\(path) must contain unified context menu item \"\(label)\"")
            }
            for banned in retiredLabels {
                #expect(!source.contains(banned), "\(path) must not contain retired copy \"\(banned)\"")
            }
        }
    }

    @Test("Moodboard node and Sidebar context menus preserve compact submenu groupings and retire bloated labels")
    func moodboardAndSidebarContextMenusContracts() throws {
        let moodboardNodes = try readSource("Sources/CharkleCanvas/MoodboardNodeViews.swift")
        #expect(moodboardNodes.contains("变换"))
        #expect(moodboardNodes.contains("智能取景与标注"))
        #expect(!moodboardNodes.contains("以图找局部（按参考图裁切）"))

        let sidebar = try readSource("Sources/CharkleApp/Views/SidebarView.swift")
        #expect(sidebar.contains("外观与颜色"))
        #expect(sidebar.contains("离线与工具"))
        #expect(sidebar.contains("仅删除文件夹"))
        #expect(sidebar.contains("清空废纸篓…"))
        #expect(!sidebar.contains("设为当前活跃情绪板（刘海直投目标）"))
    }

    @Test("CharkleApp contains zero stale tab references, leaked build commands, or marketing/jargon copy")
    func charkleAppAntiSlopContracts() throws {
        let appRoot = Self.repoRoot.appendingPathComponent("Sources/CharkleApp")
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: appRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            Issue.record("Failed to enumerate Sources/CharkleApp")
            return
        }

        let forbiddenPatterns = [
            "设置 → 智能与搜索",
            "./scripts/build-app.sh release",
            "基础离线能力",
            "零幻觉闭集自动打标"
        ]

        var scannedFiles = 0
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            scannedFiles += 1
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            let relPath = fileURL.path.replacingOccurrences(of: Self.repoRoot.path + "/", with: "")
            for pattern in forbiddenPatterns {
                #expect(
                    !content.contains(pattern),
                    "\(relPath) must not contain forbidden stale/jargon string \"\(pattern)\""
                )
            }
        }
        #expect(scannedFiles > 20, "Expected to scan all CharkleApp Swift source files")
    }
}
