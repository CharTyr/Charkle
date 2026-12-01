import AVFoundation
import Foundation

/// Activates the shared `AVAudioSession` only while something is actually playing.
///
/// Players report real play / stop transitions (from `timeControlStatus`), so swiping past a paused video
/// never interrupts background music. When the last player stops, the session is handed back with
/// `.notifyOthersOnDeactivation` after a short grace period (avoids flapping while paging between two
/// playing videos). Unplugging headphones pauses every registered player.
@MainActor
final class MobileAudioSessionCoordinator {
    static let shared = MobileAudioSessionCoordinator()

    private var playingOwners: Set<UUID> = []
    private var webPlayerOwners: Set<UUID> = []
    private var pauseHandlers: [UUID: @MainActor () -> Void] = [:]
    private var isSessionActive = false
    private var didConfigureCategory = false
    private var deactivateTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { note in
            let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let rawReason,
                      AVAudioSession.RouteChangeReason(rawValue: rawReason) == .oldDeviceUnavailable else { return }
                MobileAudioSessionCoordinator.shared.pauseAll()
            }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { note in
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated {
                guard let rawType, AVAudioSession.InterruptionType(rawValue: rawType) == .began else { return }
                // The system deactivated us; never auto-resume when the interruption ends.
                MobileAudioSessionCoordinator.shared.isSessionActive = false
            }
        })
    }

    /// Sets the playback category without activating the session (does not interrupt other audio).
    func prepareForPlayback() {
        guard !didConfigureCategory else { return }
        didConfigureCategory = true
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    func registerPauseHandler(ownerID: UUID, _ handler: @escaping @MainActor () -> Void) {
        pauseHandlers[ownerID] = handler
    }

    /// Call on teardown: forgets the owner and releases the session if nothing else plays.
    func unregister(ownerID: UUID) {
        pauseHandlers.removeValue(forKey: ownerID)
        playerDidStop(ownerID: ownerID)
    }

    func playerDidStartPlaying(ownerID: UUID) {
        prepareForPlayback()
        playingOwners.insert(ownerID)
        deactivateTask?.cancel()
        deactivateTask = nil
        guard !isSessionActive else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            isSessionActive = true
        } catch {
            isSessionActive = false
        }
    }

    func playerDidStop(ownerID: UUID) {
        guard playingOwners.remove(ownerID) != nil else { return }
        scheduleDeactivationIfIdle()
    }

    /// Web players play inside WebKit where play / pause is not observable, so a mounted web player
    /// holds the session (without activating it) until it tears down.
    func webPlayerDidMount(ownerID: UUID) {
        webPlayerOwners.insert(ownerID)
        deactivateTask?.cancel()
        deactivateTask = nil
    }

    func webPlayerDidTearDown(ownerID: UUID) {
        guard webPlayerOwners.remove(ownerID) != nil else { return }
        scheduleDeactivationIfIdle(force: true)
    }

    private func pauseAll() {
        for handler in pauseHandlers.values {
            handler()
        }
    }

    /// `force` hands the session back even if we never activated it ourselves (WebKit may have).
    private func scheduleDeactivationIfIdle(force: Bool = false) {
        guard playingOwners.isEmpty, webPlayerOwners.isEmpty, isSessionActive || force else { return }
        deactivateTask?.cancel()
        deactivateTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled,
                  self.playingOwners.isEmpty, self.webPlayerOwners.isEmpty else { return }
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                self.isSessionActive = false
            } catch {
                // Still in use (for example WebKit media winding down); keep our state and try on the next stop.
            }
            self.deactivateTask = nil
        }
    }
}
