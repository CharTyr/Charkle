import AVFoundation
import CharkleCore
import Foundation
import Observation

/// Observable playback control shared by the detail stage's players and the clip / frame tools.
///
/// The active player registers itself (`registerPlayer` for `AVPlayer`, `register(ownerID:handler:)`
/// for snapshot-only web players). Calls made before a player is ready are queued and replayed once it
/// registers, so a clip tapped while the original is still loading still seeks correctly. Each player
/// passes its own `ownerID`; a stale view tearing down never unregisters the player that replaced it.
@Observable
@MainActor
final class MobileVideoPlaybackBridge {
    typealias CaptureHandler = @MainActor () async -> (jpegData: Data, timestampSeconds: Double?)?

    private(set) var currentTimeSeconds: Double = 0
    private(set) var durationSeconds: Double = 0
    private(set) var isPlaying: Bool = false
    private(set) var isSeekable: Bool = false
    private(set) var hasRegisteredPlayer: Bool = false
    private(set) var activeLoopRange: ClosedRange<Double>? = nil
    private(set) var activeBoundedEndSeconds: Double? = nil

    @ObservationIgnored private var ownerID: UUID?
    @ObservationIgnored private var handler: CaptureHandler?
    @ObservationIgnored private weak var observedPlayer: AVPlayer?
    @ObservationIgnored private var timeObserverToken: Any?
    @ObservationIgnored private var pendingSeek: (seconds: Double, autoPlay: Bool?)?

    /// Snapshot-only registration (web embeds): frame capture works, seeking does not.
    func register(ownerID: UUID, handler: @escaping CaptureHandler) {
        detachPlayerObserver()
        self.ownerID = ownerID
        self.handler = handler
        isSeekable = false
        hasRegisteredPlayer = true
    }

    func registerPlayer(_ player: AVPlayer, ownerID: UUID, videoOutput: AVPlayerItemVideoOutput?) {
        detachPlayerObserver()
        self.ownerID = ownerID
        observedPlayer = player
        isSeekable = true
        hasRegisteredPlayer = true
        handler = { [weak player, weak videoOutput] in
            guard let player,
                  let result = await VideoFrameCapture.captureCurrentFrameJPEG(from: player, videoOutput: videoOutput) else {
                return nil
            }
            return (result.jpegData, result.timestampSeconds)
        }

        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                self?.handleTick(time)
            }
        }

        if let pending = pendingSeek {
            pendingSeek = nil
            seek(to: pending.seconds, autoPlay: pending.autoPlay)
        }
    }

    /// Drops a seek queued for a player that never registered (called when the detail page changes).
    func cancelPendingCommands() {
        pendingSeek = nil
    }

    func unregister(ownerID: UUID) {
        guard self.ownerID == ownerID else { return }
        detachPlayerObserver()
        pendingSeek = nil
        self.ownerID = nil
        handler = nil
        currentTimeSeconds = 0
        durationSeconds = 0
        isPlaying = false
        isSeekable = false
        hasRegisteredPlayer = false
        activeLoopRange = nil
        activeBoundedEndSeconds = nil
    }

    // MARK: - Control

    func seek(to seconds: Double, autoPlay: Bool? = nil) {
        let clamped = max(0, seconds)
        guard let player = observedPlayer else {
            pendingSeek = (clamped, autoPlay)
            return
        }
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        let playerID = ObjectIdentifier(player)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in
                // Apply only to the player that asked: paging away mid-seek must not start the next video.
                guard finished, let self, let player = self.observedPlayer,
                      ObjectIdentifier(player) == playerID else { return }
                self.currentTimeSeconds = clamped
                if let autoPlay {
                    if autoPlay {
                        player.play()
                    } else {
                        player.pause()
                    }
                }
            }
        }
    }

    func togglePlayPause() {
        guard let player = observedPlayer else { return }
        if player.timeControlStatus == .playing {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
    }

    func pause() {
        observedPlayer?.pause()
        isPlaying = false
    }

    /// Loops `range` until cleared with `setLoopRange(nil)`.
    func setLoopRange(_ range: ClosedRange<Double>?) {
        activeBoundedEndSeconds = nil
        activeLoopRange = range
        if let range {
            seek(to: range.lowerBound, autoPlay: true)
        }
    }

    /// Plays `range` once (stopping at its end) or loops it.
    func playBoundedRange(_ range: ClosedRange<Double>, loop: Bool = false) {
        if loop {
            setLoopRange(range)
        } else {
            activeLoopRange = nil
            activeBoundedEndSeconds = range.upperBound
            seek(to: range.lowerBound, autoPlay: true)
        }
    }

    func clearRangePlayback() {
        activeLoopRange = nil
        activeBoundedEndSeconds = nil
    }

    func captureCurrentFrame() async -> (jpegData: Data, timestampSeconds: Double?)? {
        await handler?()
    }

    // MARK: - Private

    private func handleTick(_ time: CMTime) {
        guard let player = observedPlayer else { return }
        let secs = time.seconds.isFinite ? max(0, time.seconds) : 0
        if abs(currentTimeSeconds - secs) >= 0.04 {
            currentTimeSeconds = secs
        }
        if let item = player.currentItem {
            let dur = item.duration.seconds
            if dur.isFinite && dur > 0 && abs(durationSeconds - dur) >= 0.05 {
                durationSeconds = dur
            }
        }
        let playingNow = player.timeControlStatus == .playing
        if isPlaying != playingNow {
            isPlaying = playingNow
        }
        if let loop = activeLoopRange, playingNow, secs >= loop.upperBound - 0.05 {
            let target = CMTime(seconds: loop.lowerBound, preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        } else if let endCap = activeBoundedEndSeconds, playingNow, secs >= endCap - 0.05 {
            player.pause()
            isPlaying = false
            activeBoundedEndSeconds = nil
        }
    }

    private func detachPlayerObserver() {
        if let token = timeObserverToken, let player = observedPlayer {
            player.removeTimeObserver(token)
        }
        timeObserverToken = nil
        observedPlayer = nil
    }
}
