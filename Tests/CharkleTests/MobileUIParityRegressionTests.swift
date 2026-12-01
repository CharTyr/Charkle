import Foundation
import Testing

@Suite("iOS / iPadOS Desktop-Parity UI Polish Regression Tests")
struct MobileUIParityRegressionTests {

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

    private func allMobileSwiftFiles() throws -> [URL] {
        let root = Self.repoRoot.appendingPathComponent("ios/CharkleMobile", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var files: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            files.append(url)
        }
        return files.sorted { $0.path < $1.path }
    }

    @Test("iOS/iPadOS enforces zero middle-dot separators, zero violet/warm-paper hues, and >=12pt readable text floor")
    func mobileTypographyPaletteAndCopyHygiene() throws {
        let files = try allMobileSwiftFiles()
        #expect(files.count >= 25, "Expected all CharkleMobile Swift files to be scanned")

        let bannedLegacyHexes = [
            "#F7F6F3", "#FAFAF8", "#F3F2EE", "#EEEDE8",
            "#6366F1", "#7C3AED", "#8B5CF6", "#A855F7", "#9333EA", "#5856D6", "#AF52DE"
        ]
        let sizeRegex = try NSRegularExpression(pattern: #"size:\s*(\d+(?:\.\d+)?)"#)
        let radiusRegex = try NSRegularExpression(pattern: #"cornerRadius:\s*(\d+)"#)
        let allowedGridRadii: Set<Int> = [0, 1, 2, 3, 4, 6, 8, 10, 12, 14, 16, 18, 20, 24, 28, 32]

        for url in files {
            let rel = url.path.replacingOccurrences(of: Self.repoRoot.path + "/", with: "")
            let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: .newlines)

            for (index, rawLine) in lines.enumerated() {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") { continue }

                #expect(!rawLine.contains("·"), "\(rel):\(index + 1) must not use middle-dot '·' separator")
                #expect(!rawLine.contains("Color.purple") && !rawLine.contains("Color.indigo"),
                        "\(rel):\(index + 1) must not use violet/indigo hues")
                for badHex in bannedLegacyHexes {
                    #expect(!rawLine.localizedCaseInsensitiveContains(badHex),
                            "\(rel):\(index + 1) must not use banned/legacy hex \(badHex)")
                }

                // Readable UI text floor >= 12pt (matching desktop CharkleTextStyle)
                if rawLine.contains(".font(.system(size:") {
                    let windowStart = max(0, index - 3)
                    let window = lines[windowStart...index].joined(separator: "\n")
                    let isIconOnly = window.contains("Image(systemName:")
                        && !window.contains("Text(")
                        && !window.contains("Label(")
                    if !isIconOnly {
                        let nsRange = NSRange(rawLine.startIndex..<rawLine.endIndex, in: rawLine)
                        for match in sizeRegex.matches(in: rawLine, range: nsRange) {
                            if let range = Range(match.range(at: 1), in: rawLine),
                               let val = Double(rawLine[range]) {
                                #expect(val >= 12.0, "\(rel):\(index + 1) readable text font \(val)pt must be >= 12pt")
                            }
                        }
                    }
                }

                // Concentric 4pt radius grid outside miniature Canvas artwork
                if !rel.hasSuffix("MobileEmptyStateView.swift") {
                    let nsRange = NSRange(rawLine.startIndex..<rawLine.endIndex, in: rawLine)
                    for match in radiusRegex.matches(in: rawLine, range: nsRange) {
                        if let range = Range(match.range(at: 1), in: rawLine),
                           let r = Int(rawLine[range]) {
                            #expect(allowedGridRadii.contains(r),
                                    "\(rel):\(index + 1) cornerRadius \(r) must snap to concentric grid")
                        }
                    }
                }
            }
        }
    }

    @Test("iOS/iPadOS gallery context menus match unified desktop labels and retire bloated legacy copy")
    func mobileGalleryContextMenuParity() throws {
        let galleryFiles = [
            "ios/CharkleMobile/Views/MasonryGalleryView.swift",
            "ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift"
        ]
        let requiredLabels = ["快速预览", "移动到", "加入情绪板", "更多操作", "移至回收站"]
        let retiredLabels = ["分享主版本（防误发）", "对比版本差异与合成", "打开预览"]

        for path in galleryFiles {
            let src = try readSource(path)
            for label in requiredLabels {
                #expect(src.contains(label), "\(path) must contain unified context menu item \"\(label)\"")
            }
            for retired in retiredLabels {
                #expect(!src.contains(retired), "\(path) must not contain retired copy \"\(retired)\"")
            }
        }

        let sidebar = try readSource("ios/CharkleMobile/Views/SidebarNavigationView.swift")
        #expect(sidebar.contains("仅删除文件夹"))
    }

    @Test("iOS/iPadOS wires hairline de-carded Inspector, TagAutocomplete, VideoClipAnnotations, and dual accent source")
    func mobileDesignSystemAndFeatureParity() throws {
        let theme = try readSource("ios/CharkleMobile/DesignSystem/MobileTheme.swift")
        let controls = try readSource("ios/CharkleMobile/DesignSystem/MobileControls.swift")
        let tagField = try readSource("ios/CharkleMobile/DesignSystem/MobileTagAutocompleteField.swift")
        let detail = try readSource("ios/CharkleMobile/Views/AssetDetailView.swift")
        let capture = try readSource("ios/CharkleMobile/Views/CaptureSheetView.swift")
        let settings = try readSource("ios/CharkleMobile/Views/MobileSettingsView.swift")
        let app = try readSource("ios/CharkleMobile/App/CharkleMobileApp.swift")
        let store = try readSource("ios/CharkleMobile/Stores/MobileAppStore.swift")
        let designDoc = try readSource("DESIGN.md")

        // Design system primitives & dual accent
        #expect(theme.contains("enum MobileAccentSource"))
        #expect(theme.contains("enum MobileTextStyle"))
        #expect(theme.contains("static let hairlineWidth: CGFloat = 0.5"))
        #expect(controls.contains("struct MobileButtonStyle"))
        #expect(controls.contains("struct MobileInspectorSection"))
        #expect(controls.contains("struct MobileMenuTriggerLabel"))
        #expect(app.contains(".environment(\\.mobileAccentSource, store.accentSource)"))
        #expect(settings.contains("ForEach(MobileAccentSource.allCases)"))

        // De-carded Inspector (no legacy inspectorCard shell) + TagAutocomplete + VideoClipAnnotations
        #expect(!detail.contains("private func inspectorCard"))
        #expect(detail.contains("MobileInspectorSection("))
        #expect(detail.contains("MobileTagAutocompleteField("))
        #expect(detail.contains("videoClipAnnotationsSection"))
        #expect(detail.contains("MobileTheme.ambientTint("))
        #expect(capture.contains("MobileTagAutocompleteField("))
        #expect(tagField.contains("TagAutocomplete.suggest("))
        #expect(store.contains("func upsertVideoClipAnnotation("))
        #expect(store.contains("func deleteVideoClipAnnotation("))
        #expect(store.contains("func recordManualTagUsage("))

        // Root DESIGN.md stays synchronized with five-platform & >=12pt contracts
        #expect(designDoc.contains("iOS / iPadOS 原生"))
        #expect(designDoc.contains("4 阶 ≥12pt 工作室字阶"))
        #expect(designDoc.contains("手动打标拼音联想"))
        #expect(designDoc.contains("videoClipAnnotations"))
    }

    @Test("iOS bottom search bar uses direct submit/dismiss action without redundant scope popover and animates keyboard dismissal smoothly")
    func mobileSearchBarDirectActionAndSmoothKeyboardDismissContracts() throws {
        let tabBar = try readSource("ios/CharkleMobile/Views/LiquidGlassMorphingTabBar.swift")
        let rootShell = try readSource("ios/CharkleMobile/Views/RootShellView.swift")
        let theme = try readSource("ios/CharkleMobile/DesignSystem/MobileTheme.swift")
        let filterBar = try readSource("ios/CharkleMobile/Views/FilterBarView.swift")

        // 1. No redundant scope popover menu on bottom search bar; direct submit / keyboard-dismiss button instead
        #expect(!tabBar.contains("searchScopePopoverMenu"))
        #expect(!tabBar.contains("isScopeMenuOpen"))
        #expect(tabBar.contains("keyboard.chevron.compact.down"))
        #expect(tabBar.contains("store.submitSearch()"))

        // 2. Smooth UIKit-synchronized keyboard tracking + tab-stack keyboard safe-area isolation
        #expect(theme.contains("final class MobileKeyboardObserver"))
        #expect(theme.contains("keyboardWillChangeFrameNotification"))
        #expect(theme.contains("keyboardWillHideNotification"))
        #expect(theme.contains("static func dismissFromScroll()"))
        #expect(rootShell.contains("struct CompactKeyboardFloatingDock"))
        #expect(rootShell.contains("keyboardObserver.bottomOverlap"))
        #expect(rootShell.contains(".ignoresSafeArea(.keyboard, edges: .bottom)"))

        // 3. VisualSearchTabView caches distributed masonry columns and tracks width-only geometry
        #expect(filterBar.contains("class VisualSearchColumnsCache"))
        #expect(filterBar.contains(".onGeometryChange(for: CGFloat.self)"))

        // 4. Apple Music-style scroll-minimized Liquid Glass dock:
        //    - Escapes scroll-geometry disablesAnimations transaction via explicit animated Transaction
        //    - Minimizes on downward scroll AND expands smoothly on upward scroll, top return, or tap
        //    - Keeps persistent single-identity Capsule glass surfaces for continuous spring morphing
        let gallery = try readSource("ios/CharkleMobile/Views/MasonryGalleryView.swift")
        let inbox = try readSource("ios/CharkleMobile/Views/InboxTriageView.swift")
        let moodboards = try readSource("ios/CharkleMobile/Views/MoodboardsListView.swift")
        let compactIndex = try readSource("ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift")
        let settings = try readSource("ios/CharkleMobile/Views/MobileSettingsView.swift")
        #expect(theme.contains("final class MobileDockMinimizeController"))
        #expect(theme.contains("func minimizeFromScroll()"))
        #expect(theme.contains("func expandFromScroll()"))
        #expect(theme.contains("private var stateGeneration: UInt64 = 0"))
        #expect(theme.contains("private var pendingMinimizedTarget: Bool = false"))
        #expect(theme.contains("tx.disablesAnimations = true"))
        #expect(theme.contains("tx.disablesAnimations = false"))
        #expect(theme.contains("withTransaction(tx)"))
        #expect(theme.contains("struct DockScrollSample"))
        #expect(theme.contains("func charkleMinimizeDockOnScroll("))
        #expect(tabBar.contains("func morphingPrimaryTabCapsule("))
        #expect(tabBar.contains("func morphingRightCompanionCapsule("))
        #expect(tabBar.contains("func morphingExpandedSearchCapsule("))
        #expect(tabBar.contains("if !isMinimized {\n                        detachedSettingsCircle"))
        #expect(tabBar.contains("isMinimized && !reduceMotion"))
        #expect(tabBar.contains("minimizedLeftCornerCircle"))
        #expect(tabBar.contains("minimizedRightSearchCircle"))
        #expect(tabBar.contains("dockMinimizeController.expand()"))
        #expect(rootShell.contains("savedLibraryScopeBeforeSearch"))
        #expect(rootShell.contains(".environment(\\.mobileDockMinimizeController, dockMinimizeController)"))
        #expect(filterBar.contains("Text(\"全库素材\")"))
        #expect(gallery.contains(".charkleMinimizeDockOnScroll("))
        #expect(compactIndex.contains(".charkleMinimizeDockOnScroll("))
        #expect(inbox.contains(".charkleMinimizeDockOnScroll()"))
        #expect(moodboards.contains(".charkleMinimizeDockOnScroll()"))
        #expect(filterBar.contains(".charkleMinimizeDockOnScroll()"))
        #expect(settings.contains(".charkleMinimizeDockOnScroll("))
    }

    @Test("iOS video studio: clip editing via the playback bridge, Keychain-only sign-in and native quality picker")
    func mobileVideoStudioContracts() throws {
        let studio = try readSource("ios/CharkleMobile/Views/MobileVideoClipStudioView.swift")
        let detail = try readSource("ios/CharkleMobile/Views/AssetDetailView.swift")
        let login = try readSource("ios/CharkleMobile/Views/MobileVideoPlatformLoginSheet.swift")
        let settings = try readSource("ios/CharkleMobile/Views/MobileSettingsView.swift")
        let download = try readSource("ios/CharkleMobile/Views/MobileVideoDownloadSheet.swift")
        let studioStore = try readSource("ios/CharkleMobile/Stores/MobileAppStore+VideoStudio.swift")
        let project = try readSource("ios/CharkleMobile.xcodeproj/project.pbxproj")

        // Clip studio: edits keep the clip id, range / loop playback through the bridge, keyframe tri-state.
        #expect(studio.contains("private(set) var editingClipID: String?"))
        #expect(studio.contains("id: editingClipID,"))
        #expect(studio.contains("removeThumbnail: keyframeAction == .remove"))
        #expect(studio.contains("bridge.playBoundedRange("))
        #expect(studio.contains("bridge.setLoopRange("))
        #expect(studio.contains("await bridge.captureCurrentFrame()"))
        #expect(studio.contains("private let handleHitWidth: CGFloat = 44"))
        #expect(studio.contains("static let nudgeStep: Double = 0.5"))
        #expect(studio.contains("网页播放器不支持时间轴与区间播放"))
        #expect(studioStore.contains("engine.clipThumbnailURL(assetID: assetID, clipID: clipID)"))
        #expect(!detail.contains("private func saveClipDraft()"))
        // Scrubbing locks paging; iPad keys I / O / L; iPhone half-height studio sheet keeps the video visible.
        #expect(detail.contains("isCurrentAssetZoomed || isVisualComparing || clipStudio.isScrubbing"))
        #expect(detail.contains(".keyboardShortcut(\"i\", modifiers: [])"))
        #expect(detail.contains(".keyboardShortcut(\"o\", modifiers: [])"))
        #expect(detail.contains(".keyboardShortcut(\"l\", modifiers: [])"))
        #expect(detail.contains(".presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.5)))"))
        #expect(detail.contains("case .edit(let clip):"))

        // Sign-in: non-persistent store, allowlisted cookies, popup stack, deterministic teardown, no files.
        #expect(login.contains("config.websiteDataStore = .nonPersistent()"))
        #expect(login.contains("VideoAuthCookieCodec.filterCookies(mapped, for: platform)"))
        #expect(login.contains("createWebViewWith configuration: WKWebViewConfiguration"))
        #expect(login.contains("func webViewDidClose(_ webView: WKWebView)"))
        #expect(login.contains("webView.loadHTMLString(\"\", baseURL: nil)"))
        #expect(login.contains("pauseAllMediaPlayback"))
        #expect(!login.contains("WKWebsiteDataStore.default()"))
        #expect(!login.contains("EphemeralCookieFile"))
        #expect(settings.contains("ForEach(VideoAuthPlatform.allCases)"))
        #expect(settings.contains("store.signOutVideoPlatform(platform)"))
        #expect(settings.contains("MobileVideoPlatformLoginSheet(store: store, platform: platform)"))
        for desktopOnly in ["VideoToolchainManager", "installVideoToolchain", "yt-dlp", "FFmpeg"] {
            #expect(!settings.contains(desktopOnly), "iOS settings must not expose \(desktopOnly)")
            #expect(!download.contains(desktopOnly), "iOS download sheet must not expose \(desktopOnly)")
        }

        // Quality picker: probe generation, iOS capability filter, in-place bound download.
        #expect(download.contains("probeGeneration += 1"))
        #expect(download.contains("guard generation == probeGeneration else { return }"))
        #expect(download.contains(".filter(\\.isNativelyDownloadableAndPlayableOnIOS)"))
        #expect(download.contains("store.probeBookmarkVideoDownloadOptions(assetID: asset.id)"))
        #expect(download.contains("store.downloadAndBindBookmarkVideo("))
        #expect(download.contains("VideoBookmarkStoragePolicy.pinOffline"))
        #expect(detail.contains("MobileVideoDownloadSheet(store: store, asset: target)"))

        for file in ["MobileVideoClipStudioView.swift", "MobileVideoPlatformLoginSheet.swift",
                     "MobileVideoDownloadSheet.swift", "MobileAppStore+VideoStudio.swift"] {
            #expect(project.contains("/* \(file) in Sources */"), "\(file) must be registered in the iOS target")
        }
    }
}
