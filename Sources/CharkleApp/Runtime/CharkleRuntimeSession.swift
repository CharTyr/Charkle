import AppKit
import CharkleCore
import Foundation
import SwiftUI

/// Active, live production workspace session constructed strictly after the real SQLite
/// library database and media pipeline open successfully.
public final class CharkleLiveSession: Identifiable {
    public let id = UUID()
    public let engine: any CharkleEngineProtocol
    public let library: LibraryStore
    public let moodboards: MoodboardStore
    public let syncAndAI: SyncAndAIStore
    public let quickstartHints: QuickstartHintStore
    public let extensionBridge: ExtensionBridgeController
    public let leaveGuard: MoodboardLeaveGuard

    public init(
        engine: any CharkleEngineProtocol,
        coordinator: AppCoordinatorStore,
        useIsolatedTestServices: Bool = false
    ) {
        self.engine = engine
        let libraryStore = LibraryStore(engine: engine, coordinator: coordinator)
        let moodboardStore = MoodboardStore(engine: engine, observeAppLifecycle: !useIsolatedTestServices)
        let syncStore = SyncAndAIStore(engine: engine)
        self.library = libraryStore
        self.moodboards = moodboardStore
        self.syncAndAI = syncStore
        let guarder = MoodboardLeaveGuard(coordinator: coordinator, moodboards: moodboardStore)
        self.leaveGuard = guarder
        coordinator.moodboardLeaveGuard = guarder
        let bridgeDefaults: UserDefaults = useIsolatedTestServices
            ? (UserDefaults(suiteName: "com.charkle.tests.bridge.\(UUID().uuidString)") ?? .standard)
            : .standard
        self.quickstartHints = QuickstartHintStore(defaults: bridgeDefaults)
        let bridgeKeychain: KeychainStore = useIsolatedTestServices
            ? KeychainStore(service: "com.charkle.tests.bridge.\(UUID().uuidString)")
            : KeychainStore()
        let bridge = ExtensionBridgeController(
            engine: engine,
            keychain: bridgeKeychain,
            defaults: bridgeDefaults,
            initialToken: useIsolatedTestServices ? "test-isolated-bridge-token-00000000" : nil
        ) { createdCount, targetBoardID, isMCPMutation in
            await libraryStore.refreshAll()
            if targetBoardID != nil || isMCPMutation {
                await moodboardStore.refreshBoards()
            }
            if createdCount > 0 {
                coordinator.showToast(
                    "浏览器扩展已导入 \(createdCount) 项素材",
                    icon: "safari",
                    tone: .success
                )
            }
        }
        self.extensionBridge = bridge
        syncStore.onExternalAgentConfigChanged = { [weak bridge] cfg in
            bridge?.applyHTTPMCPConfig(cfg)
        }
    }
}

/// Structured startup failure displayed by `LibraryRecoveryView` when the real library cannot open.
public nonisolated struct LibraryStartupFailure: Equatable, Sendable {
    public let libraryDirectory: URL
    public let databaseFileURL: URL
    public let rawErrorMessage: String
    public let summary: String
    public let failedAt: Date

    public init(
        libraryDirectory: URL,
        databaseFileURL: URL,
        rawErrorMessage: String,
        summary: String,
        failedAt: Date = Date()
    ) {
        self.libraryDirectory = libraryDirectory
        self.databaseFileURL = databaseFileURL
        self.rawErrorMessage = rawErrorMessage
        self.summary = summary
        self.failedAt = failedAt
    }

    public static func from(error: any Error, libraryDirectory: URL) -> LibraryStartupFailure {
        let dbURL = CharkleEngineFactory.databaseFileURL(in: libraryDirectory)
        let raw = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveRaw = raw.isEmpty ? String(describing: error) : raw
        return LibraryStartupFailure(
            libraryDirectory: libraryDirectory,
            databaseFileURL: dbURL,
            rawErrorMessage: effectiveRaw,
            summary: classifySummary(rawMessage: effectiveRaw, error: error),
            failedAt: Date()
        )
    }

    /// Maps low-level SQLite / FileManager startup failures into plain, actionable Chinese copy (C6).
    public static func classifySummary(rawMessage: String, error: (any Error)? = nil) -> String {
        let lower = rawMessage.lowercased()
        let nsError = error.map { $0 as NSError }

        if lower.contains("requires a newer version") || lower.contains("library schema") {
            return "此素材库由更新版本的 Charkle 创建，请升级应用后再打开。"
        }

        let isPOSIXPermission = nsError?.domain == NSPOSIXErrorDomain
            && (nsError?.code == Int(EACCES) || nsError?.code == Int(EPERM) || nsError?.code == Int(EROFS))
        let isCocoaPermission = nsError?.domain == NSCocoaErrorDomain
            && (nsError?.code == NSFileWriteNoPermissionError
                || nsError?.code == NSFileReadNoPermissionError
                || nsError?.code == NSFileWriteVolumeReadOnlyError)
        if isPOSIXPermission
            || isCocoaPermission
            || lower.contains("readonly")
            || lower.contains("read-only")
            || lower.contains("permission")
            || lower.contains("operation not permitted")
            || lower.contains("access denied")
            || lower.contains("unable to open database file") {
            return "素材库目录或数据库文件没有写入权限，请检查文件权限或磁盘是否只读。"
        }

        if lower.contains("not a database")
            || lower.contains("malformed")
            || lower.contains("corrupt")
            || lower.contains("database is locked")
            || lower.contains("busy")
            || lower.contains("disk i/o error")
            || lower.contains("ioerr") {
            return "素材库数据库文件可能已损坏或正在被其他进程占用。"
        }

        let isDiskFull = (nsError?.domain == NSCocoaErrorDomain && nsError?.code == NSFileWriteOutOfSpaceError)
            || (nsError?.domain == NSPOSIXErrorDomain && nsError?.code == Int(ENOSPC))
        if isDiskFull || lower.contains("disk full") || lower.contains("no space left") {
            return "磁盘空间不足，无法打开素材库数据库，请释放空间后重试。"
        }

        return "素材库初始化失败，请检查文件状态后重试。"
    }
}

/// Mutually exclusive runtime state: either a live session backed by a real database,
/// or a zero-write blocking recovery state.
public enum CharkleRuntimeState {
    case ready(CharkleLiveSession)
    case recovery(LibraryStartupFailure)
}

public enum LibraryRecoveryActions {
    /// Opens Finder highlighting `Library.sqlite3` if present, otherwise opens the library directory
    /// or its nearest existing ancestor directory.
    public static func revealLibraryLocation(for failure: LibraryStartupFailure) {
        let fm = FileManager.default
        if fm.fileExists(atPath: failure.databaseFileURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([failure.databaseFileURL])
            return
        }
        if fm.fileExists(atPath: failure.libraryDirectory.path) {
            NSWorkspace.shared.open(failure.libraryDirectory)
            return
        }
        var cursor = failure.libraryDirectory.deletingLastPathComponent()
        while cursor.path != "/" && !fm.fileExists(atPath: cursor.path) {
            cursor = cursor.deletingLastPathComponent()
        }
        NSWorkspace.shared.open(cursor)
    }
}

extension EnvironmentValues {
    @Entry public var charkleExtensionBridge: ExtensionBridgeController? = nil
}
