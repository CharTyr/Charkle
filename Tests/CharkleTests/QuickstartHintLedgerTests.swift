import AppKit
@testable import CharkleApp
import CharkleCore
import Foundation
import Testing

@Suite("Quickstart Hints, Ledger & First-Run Contracts")
struct QuickstartHintLedgerTests {
    private static func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "com.charkle.tests.quickstart.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    @MainActor
    private static func waitUntil(
        timeout: Duration = .seconds(10),
        minPolls: Int = 15,
        condition: () -> Bool
    ) async {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var polls = 0
        while !condition(), (polls < minPolls || clock.now < deadline) {
            polls += 1
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - Core QuickstartHintLedger Tests

    @Test("Ledger eligibility starts nil and refuses all offers until resolved")
    func unresolvedLedgerRefusesOffers() {
        let (defaults, suite) = Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let ledger = QuickstartHintLedger(defaults: defaults)
        #expect(ledger.eligibility == nil)
        for hint in QuickstartHintID.allCases {
            #expect(!ledger.shouldOffer(hint))
        }
    }

    @Test("Ledger resolves eligibility once for fresh user and persists across instances")
    func eligibilityResolvesOnceForFreshUser() {
        let (defaults, suite) = Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var ledger = QuickstartHintLedger(defaults: defaults)
        ledger.resolveEligibilityIfNeeded(isFreshUser: true)
        #expect(ledger.eligibility == .eligible)
        #expect(defaults.string(forKey: QuickstartHintLedger.eligibilityDefaultsKey) == "eligible")

        // Subsequent resolve call with opposite flag must be a no-op
        ledger.resolveEligibilityIfNeeded(isFreshUser: false)
        #expect(ledger.eligibility == .eligible)

        // Fresh ledger reading the same suite sees persisted `.eligible`
        let reloaded = QuickstartHintLedger(defaults: defaults)
        #expect(reloaded.eligibility == .eligible)
        #expect(reloaded.shouldOffer(.previewWithSpace))
        #expect(reloaded.shouldOffer(.organizeWithContextMenu))
        #expect(reloaded.shouldOffer(.jumpAnywhere))
    }

    @Test("Ledger marks existing user permanently ineligible")
    func existingUserMarkedIneligibleOnce() {
        let (defaults, suite) = Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var ledger = QuickstartHintLedger(defaults: defaults)
        ledger.resolveEligibilityIfNeeded(isFreshUser: false)
        #expect(ledger.eligibility == .ineligible)

        // Subsequent call with true cannot flip ineligible back to eligible
        ledger.resolveEligibilityIfNeeded(isFreshUser: true)
        #expect(ledger.eligibility == .ineligible)

        let reloaded = QuickstartHintLedger(defaults: defaults)
        #expect(reloaded.eligibility == .ineligible)
        for hint in QuickstartHintID.allCases {
            #expect(!reloaded.shouldOffer(hint))
        }
    }

    @Test("Ledger treats empty-string eligibility value as unset for DEBUG launch-arg overrides")
    func emptyStringEligibilityTreatedAsUnset() {
        let (defaults, suite) = Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("", forKey: QuickstartHintLedger.eligibilityDefaultsKey)
        var ledger = QuickstartHintLedger(defaults: defaults)
        #expect(ledger.eligibility == nil)

        ledger.resolveEligibilityIfNeeded(isFreshUser: true)
        #expect(ledger.eligibility == .eligible)
        #expect(ledger.shouldOffer(.previewWithSpace))
    }

    @Test("markSeen permanently suppresses only the marked hint ID and persists")
    func markSeenIsolatesPerHintID() {
        let (defaults, suite) = Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var ledger = QuickstartHintLedger(defaults: defaults)
        ledger.resolveEligibilityIfNeeded(isFreshUser: true)

        ledger.markSeen(.previewWithSpace)
        ledger.markSeen(.previewWithSpace) // idempotent

        #expect(!ledger.shouldOffer(.previewWithSpace))
        #expect(ledger.shouldOffer(.organizeWithContextMenu))
        #expect(ledger.shouldOffer(.jumpAnywhere))
        #expect(ledger.shouldOffer(.longPressActions))

        let reloaded = QuickstartHintLedger(defaults: defaults)
        #expect(!reloaded.shouldOffer(.previewWithSpace))
        #expect(reloaded.shouldOffer(.organizeWithContextMenu))
        #expect(reloaded.shouldOffer(.jumpAnywhere))

        let storedRaw = defaults.stringArray(forKey: QuickstartHintLedger.seenHintsDefaultsKey) ?? []
        #expect(storedRaw == [QuickstartHintID.previewWithSpace.rawValue])
    }

    // MARK: - QuickstartHintStore Behavior Tests

    @Test("QuickstartHintStore queues hints one at a time, honors pre-completed actions, and pauses on overlays")
    @MainActor
    func hintStoreQueuePauseAndActionHooks() async throws {
        let (defaults, suite) = Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = QuickstartHintStore(
            defaults: defaults,
            autoDismissDuration: .seconds(30),
            interHintGapDuration: .milliseconds(25)
        )
        store.resolveEligibilityIfNeeded(hasCompletedOnboarding: false, libraryAssetCount: 0)
        #expect(store.eligibility == .eligible)

        // Pre-complete H3 before count hits 20 -> should never show H3
        store.recordActionCompleted(.jumpAnywhere)
        #expect(!store.shouldOffer(.jumpAnywhere))

        // First asset arrives -> H2 shows immediately
        store.handleLibraryAssetCountChanged(1)
        #expect(store.activeHint == .organizeWithContextMenu)

        // Selecting an asset while H2 is visible queues H1 without replacing H2
        store.handleSelectionChanged(selectedCount: 1)
        #expect(store.activeHint == .organizeWithContextMenu)

        // Overlay opens -> hides active hint without marking H2 seen
        store.setOverlayPaused(true)
        #expect(store.activeHint == nil)
        #expect(store.shouldOffer(.organizeWithContextMenu))

        // Overlay closes -> H2 resumes after gap
        store.setOverlayPaused(false)
        await Self.waitUntil { store.activeHint == .organizeWithContextMenu }
        #expect(store.activeHint == .organizeWithContextMenu)

        // Dismiss H2 -> marks H2 seen and advances to queued H1
        store.dismiss(.organizeWithContextMenu, reason: .acknowledged)
        #expect(store.activeHint == nil)
        #expect(!store.shouldOffer(.organizeWithContextMenu))

        await Self.waitUntil { store.activeHint == .previewWithSpace }
        #expect(store.activeHint == .previewWithSpace)

        // Performing Quick Look dismisses H1 and marks it seen
        store.recordActionCompleted(.previewWithSpace)
        #expect(store.activeHint == nil)
        #expect(!store.shouldOffer(.previewWithSpace))

        // Reaching 20 assets does not trigger H3 since user already used Jump Anywhere
        store.handleLibraryAssetCountChanged(20)
        try await Task.sleep(for: .milliseconds(80))
        #expect(store.activeHint == nil)
    }

    @Test("QuickstartHintStore auto-dismiss marks hint permanently seen")
    @MainActor
    func hintStoreAutoDismissMarksSeen() async throws {
        let (defaults, suite) = Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = QuickstartHintStore(
            defaults: defaults,
            autoDismissDuration: .milliseconds(35),
            interHintGapDuration: .milliseconds(15)
        )
        store.resolveEligibilityIfNeeded(hasCompletedOnboarding: false, libraryAssetCount: 0)
        store.handleSelectionChanged(selectedCount: 1)
        #expect(store.activeHint == .previewWithSpace)

        await Self.waitUntil { store.activeHint == nil && !store.shouldOffer(.previewWithSpace) }
        #expect(store.activeHint == nil)
        #expect(!store.shouldOffer(.previewWithSpace))
    }

    @Test("QuickstartHintStore marks existing users with completed onboarding or non-empty library ineligible")
    @MainActor
    func hintStoreExistingUsersNeverReceiveHints() {
        let (defaults1, suite1) = Self.makeIsolatedDefaults()
        defer { defaults1.removePersistentDomain(forName: suite1) }

        let storeCompleted = QuickstartHintStore(defaults: defaults1)
        storeCompleted.resolveEligibilityIfNeeded(hasCompletedOnboarding: true, libraryAssetCount: 0)
        #expect(storeCompleted.eligibility == .ineligible)
        storeCompleted.handleSelectionChanged(selectedCount: 1)
        #expect(storeCompleted.activeHint == nil)

        let (defaults2, suite2) = Self.makeIsolatedDefaults()
        defer { defaults2.removePersistentDomain(forName: suite2) }

        let storeNonEmpty = QuickstartHintStore(defaults: defaults2)
        storeNonEmpty.resolveEligibilityIfNeeded(hasCompletedOnboarding: false, libraryAssetCount: 5)
        #expect(storeNonEmpty.eligibility == .ineligible)
        storeNonEmpty.handleSelectionChanged(selectedCount: 1)
        storeNonEmpty.handleLibraryAssetCountChanged(20)
        #expect(storeNonEmpty.activeHint == nil)
    }

    // MARK: - M1 Fresh Bootstrap & DEBUG Argument Tests

    @Test("LibraryStore.bootstrap on an empty app support directory leaves assets, folders, and moodboards empty")
    @MainActor
    func freshBootstrapSeedsNothing() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("charkle-fresh-bootstrap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = try CharkleEngineFactory.makeDefault(appSupportDirectory: tempDir)
        let library = LibraryStore(engine: engine)
        let moodboards = MoodboardStore(engine: engine)

        await library.bootstrap()
        await moodboards.refreshBoards()

        #expect(library.libraryAssetCount == 0)
        #expect(library.assets.isEmpty)
        #expect(library.folders.isEmpty)
        #expect(moodboards.boards.isEmpty)

        // Second bootstrap (simulating restart) remains empty
        let library2 = LibraryStore(engine: engine)
        let moodboards2 = MoodboardStore(engine: engine)
        await library2.bootstrap()
        await moodboards2.refreshBoards()

        #expect(library2.libraryAssetCount == 0)
        #expect(library2.folders.isEmpty)
        #expect(moodboards2.boards.isEmpty)
    }

    #if DEBUG
    @Test("DEBUG -CharkleAppSupportDirectory launch argument parser handles valid, missing, and empty values")
    @MainActor
    func debugAppSupportDirectoryArgumentParsing() {
        let parsed = CharkleRuntime.debugAppSupportDirectory(
            from: ["Charkle", "-CharkleAppSupportDirectory", "/tmp/charkle-sandbox"]
        )
        #expect(parsed?.path == "/tmp/charkle-sandbox")

        #expect(CharkleRuntime.debugAppSupportDirectory(from: ["Charkle"]) == nil)
        #expect(CharkleRuntime.debugAppSupportDirectory(from: ["Charkle", "-CharkleAppSupportDirectory"]) == nil)
        #expect(CharkleRuntime.debugAppSupportDirectory(from: ["Charkle", "-CharkleAppSupportDirectory", "   "]) == nil)
    }
    #endif

    @Test("MainWindowView.isAssetContextMenu distinguishes asset menus from empty-canvas and toolbar menus")
    @MainActor
    func assetContextMenuDetection() {
        let assetMenu = NSMenu()
        assetMenu.addItem(NSMenuItem(title: "快速预览", action: nil, keyEquivalent: ""))
        assetMenu.addItem(NSMenuItem(title: "移动到", action: nil, keyEquivalent: ""))
        #expect(MainWindowView.isAssetContextMenu(assetMenu))

        let webAssetMenu = NSMenu()
        webAssetMenu.addItem(NSMenuItem(title: "在浏览器中打开", action: nil, keyEquivalent: ""))
        webAssetMenu.addItem(NSMenuItem(title: "移至废纸篓", action: nil, keyEquivalent: ""))
        #expect(MainWindowView.isAssetContextMenu(webAssetMenu))

        let canvasEmptyMenu = NSMenu()
        canvasEmptyMenu.addItem(NSMenuItem(title: "粘贴", action: nil, keyEquivalent: ""))
        #expect(!MainWindowView.isAssetContextMenu(canvasEmptyMenu))

        let sortMenu = NSMenu()
        sortMenu.addItem(NSMenuItem(title: "按添加时间", action: nil, keyEquivalent: ""))
        sortMenu.addItem(NSMenuItem(title: "按名称", action: nil, keyEquivalent: ""))
        #expect(!MainWindowView.isAssetContextMenu(sortMenu))
    }

    @Test("OnboardingView is slimmed to two screens with step-scoped looping notch demo and Reduce Motion fallback")
    func onboardingSlimmingContracts() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let onboarding = try String(
            contentsOf: root.appendingPathComponent("Sources/CharkleApp/Views/OnboardingView.swift"),
            encoding: .utf8
        )
        #expect(onboarding.contains("case storage = 0"))
        #expect(onboarding.contains("case notchShelf = 1"))
        #expect(!onboarding.contains("case intelligence"))
        #expect(!onboarding.contains("case workspace"))
        #expect(!onboarding.contains("case welcome"))
        #expect(!onboarding.contains("case ready"))
        #expect(!onboarding.contains("QuickAIPreset"))
        #expect(onboarding.contains("while !Task.isCancelled && currentStep == .notchShelf"))
        #expect(onboarding.contains("if reduceMotion"))
        #expect(onboarding.contains("LocalImportModePicker"))
        #expect(onboarding.contains("预览一下"))
        #expect(onboarding.contains("开始使用"))
    }

    @Test("All SF Symbols used in macOS quickstart views exist on macOS and default KeychainStore is isolated under test harness")
    func quickstartSFSymbolsAndKeychainTestIsolation() throws {
        let symbols = [
            "plus.rectangle.on.folder",
            "doc.on.clipboard",
            "safari",
            "arrow.down.doc",
            "arrow.down.doc.fill",
            "eye",
            "folder",
            "command",
            "hand.tap",
            "checkmark",
            "xmark",
            "chevron.left",
            "arrow.right",
            "icloud",
            "checkmark.circle.fill",
            "exclamationmark.triangle.fill",
            "photo",
            "forward.end.fill"
        ]
        for symbol in symbols {
            #expect(
                NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil,
                "SF Symbol '\(symbol)' must exist on macOS"
            )
        }

        #expect(KeychainStore.defaultService != "com.charkle.app.secrets")
        let defaultStore = KeychainStore()
        let key = "quickstart-test-\(UUID().uuidString)"
        defer { try? defaultStore.delete(key) }
        #expect(!defaultStore.exists(key))
        try defaultStore.save(Data("ok".utf8), for: key)
        #expect(defaultStore.exists(key))
        #expect(try defaultStore.read(key) == Data("ok".utf8))
        try defaultStore.delete(key)
        #expect(!defaultStore.exists(key))
    }

    @Test("iOS quickstart views are registered in pbxproj and sample library seeding is completely retired from Sources and ios")
    func iosQuickstartAndSampleSeederRetirementContracts() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let pbxproj = try String(
            contentsOf: root.appendingPathComponent("ios/CharkleMobile.xcodeproj/project.pbxproj"),
            encoding: .utf8
        )
        #expect(pbxproj.contains("/* MobileQuickstartHintStore.swift in Sources */"))
        #expect(pbxproj.contains("/* MobileQuickstartViews.swift in Sources */"))

        let quickstartViews = try String(
            contentsOf: root.appendingPathComponent("ios/CharkleMobile/Views/MobileQuickstartViews.swift"),
            encoding: .utf8
        )
        #expect(quickstartViews.contains("开始建立你的随身视觉库"))
        #expect(quickstartViews.contains("从相册添加"))
        #expect(quickstartViews.contains("粘贴链接"))
        #expect(quickstartViews.contains("同步桌面素材库"))
        #expect(quickstartViews.contains("在其他 App 里点分享 → 存到 Charkle"))
        #expect(quickstartViews.contains("长按素材可以整理、分享或加入情绪板"))

        let captureSheet = try String(
            contentsOf: root.appendingPathComponent("ios/CharkleMobile/Views/CaptureSheetView.swift"),
            encoding: .utf8
        )
        #expect(captureSheet.contains("enum MobileCaptureInitialFocus"))

        // Verify SampleLibrarySeeder.swift is removed and zero production files reference sample seeding
        #expect(!FileManager.default.fileExists(
            atPath: root.appendingPathComponent("Sources/CharkleCore/Media/SampleLibrarySeeder.swift").path
        ))

        let scanRoots = [
            root.appendingPathComponent("Sources", isDirectory: true),
            root.appendingPathComponent("ios/CharkleMobile", isDirectory: true),
            root.appendingPathComponent("ios/CharkleShareExtension", isDirectory: true)
        ]
        let retiredTokens = ["seedSampleLibrary", "SampleLibrarySeeder", "载入示例库", "载入精选示例素材库"]
        for dir in scanRoots {
            guard let enumerator = FileManager.default.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
                let text = try String(contentsOf: fileURL, encoding: .utf8)
                for token in retiredTokens {
                    #expect(!text.contains(token), "\(fileURL.lastPathComponent) must not contain '\(token)'")
                }
            }
        }
    }
}
