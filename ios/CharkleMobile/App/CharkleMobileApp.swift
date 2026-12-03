import CharkleCore
import Observation
import SwiftUI

/// Root startup coordinator enforcing strict zero-write isolation when the local library cannot open (R2 / D1 / D5).
@Observable
@MainActor
final class MobileLibraryBootstrapper {
    enum State {
        case ready(MobileAppStore)
        case failed(LibraryOpenFailure)
    }

    let libraryDirectory: URL
    let storageKindLabel: String
    private(set) var state: State
    private(set) var isRetrying: Bool = false
    var pendingBlockedOpenNotice: String? = nil

    init(libraryDirectory: URL = MobileLibraryContainer.rootDirectory()) {
        self.libraryDirectory = libraryDirectory
        self.storageKindLabel = MobileLibraryContainer.isAppGroupAvailable ? "共享容器" : "本机应用存储"
        self.state = Self.openInitialState(at: libraryDirectory, storageKindLabel: self.storageKindLabel)
    }

    private static func openInitialState(at directory: URL, storageKindLabel: String) -> State {
        do {
            let engine = try LiveCharkleEngine.make(appSupportDirectory: directory, startAutoSync: true)
            return .ready(MobileAppStore(engine: engine))
        } catch {
            return .failed(
                LibraryOpenFailure.classify(
                    error: error,
                    libraryDirectory: directory,
                    storageKindLabel: storageKindLabel
                )
            )
        }
    }

    func recordBlockedOpenURL() {
        pendingBlockedOpenNotice = "素材库尚未恢复，暂无法接收外部导入；恢复后可重新导入。"
    }

    func retry() async {
        guard !isRetrying else { return }
        isRetrying = true
        defer { isRetrying = false }

        let dir = libraryDirectory
        let result = await Self.openEngineOffMain(at: dir)
        switch result {
        case .success(let engine):
            pendingBlockedOpenNotice = nil
            state = .ready(MobileAppStore(engine: engine))
        case .failure(let error):
            MobileHaptics.error()
            state = .failed(
                LibraryOpenFailure.classify(
                    error: error,
                    libraryDirectory: dir,
                    storageKindLabel: storageKindLabel
                )
            )
        }
    }

    @concurrent
    private static func openEngineOffMain(at directory: URL) async -> Result<LiveCharkleEngine, any Error> {
        do {
            let engine = try LiveCharkleEngine.make(appSupportDirectory: directory, startAutoSync: true)
            return .success(engine)
        } catch {
            return .failure(error)
        }
    }
}

@main
struct CharkleMobileApp: App {
    @State private var bootstrapper = MobileLibraryBootstrapper()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            switch bootstrapper.state {
            case .ready(let store):
                RootShellView(store: store)
                    .id(ObjectIdentifier(store))
                    .environment(\.mobileAccentSource, store.accentSource)
                    .tint(store.accentSource == .studio ? Color("AccentColor") : nil)
                    .task {
                        await store.bootstrap()
                    }
                    .onOpenURL { url in
                        Task { await store.handleIncomingURL(url) }
                    }
                    .onChange(of: scenePhase) { _, newPhase in
                        switch newPhase {
                        case .active:
                            Task { await store.handleBecameActive() }
                        case .inactive:
                            store.pauseMoodboardAutoRetry()
                        case .background:
                            store.handleEnteredBackground()
                        @unknown default:
                            break
                        }
                    }

            case .failed(let failure):
                MobileLibraryRecoveryView(
                    failure: failure,
                    isRetrying: bootstrapper.isRetrying,
                    blockedOpenNotice: bootstrapper.pendingBlockedOpenNotice,
                    onRetry: {
                        Task { await bootstrapper.retry() }
                    }
                )
                .onOpenURL { _ in
                    bootstrapper.recordBlockedOpenURL()
                }
            }
        }
    }
}
