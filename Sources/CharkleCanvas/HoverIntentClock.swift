import CoreGraphics
import Foundation

/// Single source of truth for Charkle's macOS hover-intent timings, motion curves, and pointer velocity gates.
///
/// Mirrors the cross-platform three-tier timing ladder:
/// - **Label (Tooltip)**: `500ms` cold open · `0ms` close · `400ms` group warm window · `140ms` in / `60ms` out.
/// - **Card (Hover Card / Submenu)**: `700ms` open · `300ms` close grace · `60ms` slow-rest swap · `200ms` in / `120ms` out.
/// - **Preview (Notch Shelf / Hover Media)**: `900ms` Notch empty-cursor dwell / `400ms` leave grace · `500ms` video/GIF dwell / `60ms` sibling slow-rest swap · `250ms` in / `140ms` out.
public nonisolated enum CharkleHoverTimings: Sendable {
    // MARK: - Label (Tooltip)

    public static let labelOpenDelayMs: Int = 500
    public static let labelCloseDelayMs: Int = 0
    public static let labelWarmWindowMs: Int = 400
    public static let labelGroupGapToleranceMs: Int = 90
    public static let labelFadeInSeconds: Double = 0.14
    public static let labelFadeOutSeconds: Double = 0.06

    public static var labelOpenDelaySeconds: TimeInterval { Double(labelOpenDelayMs) / 1000.0 }
    public static var labelWarmWindowSeconds: TimeInterval { Double(labelWarmWindowMs) / 1000.0 }
    public static var labelGroupGapToleranceSeconds: TimeInterval { Double(labelGroupGapToleranceMs) / 1000.0 }

    // MARK: - Card (Hover Card / Cascading Submenu)

    public static let cardOpenDelayMs: Int = 700
    public static let cardCloseGraceMs: Int = 300
    public static let cardSwapSlowRestMs: Int = 60
    public static let cardFadeInSeconds: Double = 0.20
    public static let cardFadeOutSeconds: Double = 0.12
    public static let cardCrossFadeSeconds: Double = 0.20
    public static let cardDropOffsetPt: CGFloat = 4.0

    // MARK: - Preview (Notch Shelf Empty-Cursor Hover & Video/GIF Card Preview)

    /// Empty-cursor hover dwell before opening the MacBook Notch Shelf (drag-to-edge stays instant).
    public static let previewPanelOpenDelayMs: Int = 900
    /// Leave grace before auto-collapsing an unpinned, non-drag Notch Shelf.
    public static let previewPanelLeaveGraceMs: Int = 400
    /// Initial dwell before starting muted hover video/GIF playback on gallery cards.
    public static let previewMediaOpenDelayMs: Int = 500
    /// Warm window after leaving an active video/GIF preview during which an adjacent video/GIF swaps after `previewSwapSlowRestMs`.
    public static let previewMediaWarmGraceMs: Int = 300
    /// Minimum slow-rest duration (`<= 0.1 pt/ms`) before swapping an already-active preview onto a neighbour card.
    public static let previewSwapSlowRestMs: Int = 60
    public static let previewFadeInSeconds: Double = 0.25
    public static let previewFadeOutSeconds: Double = 0.14
    public static let previewSlideOffsetPt: CGFloat = 8.0

    public static var previewPanelOpenDelaySeconds: TimeInterval { Double(previewPanelOpenDelayMs) / 1000.0 }
    public static var previewPanelLeaveGraceSeconds: TimeInterval { Double(previewPanelLeaveGraceMs) / 1000.0 }
    public static var previewMediaOpenDelaySeconds: TimeInterval { Double(previewMediaOpenDelayMs) / 1000.0 }
    public static var previewMediaWarmGraceSeconds: TimeInterval { Double(previewMediaWarmGraceMs) / 1000.0 }
    public static var previewSwapSlowRestSeconds: TimeInterval { Double(previewSwapSlowRestMs) / 1000.0 }

    // MARK: - Pointer Velocity Gate

    /// Rolling window for pointer speed sampling (`90ms`).
    public static let velocityWindowSeconds: TimeInterval = 0.09
    /// Speed threshold separating fast sweeps (`> 0.1 pt/ms`, i.e. `> 10 pt` per `100 ms`) from deliberate rest.
    public static let fastSpeedThresholdPtPerMs: Double = 0.1
}

/// Single timestamped pointer sample in screen or view points.
public nonisolated struct PointerVelocitySample: Sendable, Equatable {
    public let point: CGPoint
    public let timestamp: TimeInterval

    public init(point: CGPoint, timestamp: TimeInterval) {
        self.point = point
        self.timestamp = timestamp
    }
}

/// Pure, deterministic pointer velocity estimator over a rolling `90ms` window (`pt/ms`).
///
/// Designed as a `nonisolated` value type so unit tests can verify fast sweeps, slow rest,
/// window pruning, and `60ms` slow-rest handoffs without wall-clock sleeps.
public nonisolated struct PointerVelocityMath: Sendable, Equatable {
    public let windowSeconds: TimeInterval
    public let fastThresholdPtPerMs: Double

    public private(set) var samples: [PointerVelocitySample] = []
    public private(set) var slowSince: TimeInterval?

    public init(
        windowSeconds: TimeInterval = CharkleHoverTimings.velocityWindowSeconds,
        fastThresholdPtPerMs: Double = CharkleHoverTimings.fastSpeedThresholdPtPerMs
    ) {
        self.windowSeconds = max(0.01, windowSeconds)
        self.fastThresholdPtPerMs = max(0.001, fastThresholdPtPerMs)
    }

    /// Records a pointer coordinate at `timestamp`, prunes samples older than `windowSeconds`,
    /// and updates `slowSince` whenever speed crosses `fastThresholdPtPerMs`.
    public mutating func record(point: CGPoint, at timestamp: TimeInterval) {
        guard point.x.isFinite, point.y.isFinite, timestamp.isFinite else { return }

        if let last = samples.last, timestamp < last.timestamp {
            reset()
        }

        samples.append(PointerVelocitySample(point: point, timestamp: timestamp))
        pruneSamples(olderThan: timestamp - windowSeconds)

        let speed = speedPtPerMs(at: timestamp)
        if speed > fastThresholdPtPerMs {
            slowSince = nil
        } else if slowSince == nil {
            slowSince = timestamp
        }
    }

    /// Computes pointer speed in `pt/ms` across samples inside `[timestamp - windowSeconds, timestamp]`.
    public func speedPtPerMs(at timestamp: TimeInterval) -> Double {
        guard timestamp.isFinite, samples.count >= 2 else { return 0 }
        let cutoff = timestamp - windowSeconds - 1e-9

        var firstIndex: Int?
        var lastIndex: Int?
        for idx in samples.indices {
            let t = samples[idx].timestamp
            if t >= cutoff && t <= timestamp + 1e-9 {
                if firstIndex == nil { firstIndex = idx }
                lastIndex = idx
            }
        }
        guard let start = firstIndex, let end = lastIndex, end > start else {
            return 0
        }

        var totalDistance: Double = 0
        for idx in (start + 1)...end {
            let prev = samples[idx - 1].point
            let curr = samples[idx].point
            totalDistance += hypot(Double(curr.x - prev.x), Double(curr.y - prev.y))
        }

        let spanSeconds = max(
            timestamp - samples[start].timestamp,
            samples[end].timestamp - samples[start].timestamp
        )
        let dtMs = spanSeconds * 1000.0
        guard dtMs > 0.001 else { return 0 }
        return totalDistance / dtMs
    }

    /// Returns `true` when the pointer is sweeping faster than `fastThresholdPtPerMs` (`> 0.1 pt/ms`).
    public func isFast(at timestamp: TimeInterval) -> Bool {
        speedPtPerMs(at: timestamp) > fastThresholdPtPerMs
    }

    /// Returns `true` when the pointer is moving slowly or resting (`<= 0.1 pt/ms`).
    public func isSlowOrResting(at timestamp: TimeInterval) -> Bool {
        !isFast(at: timestamp)
    }

    /// Returns `true` when the pointer is currently slow/resting AND has remained slow or stationary
    /// for at least `forMs` milliseconds (default `60ms`).
    public func hasRestedSlowly(
        forMs: Int = CharkleHoverTimings.cardSwapSlowRestMs,
        at timestamp: TimeInterval
    ) -> Bool {
        guard timestamp.isFinite, isSlowOrResting(at: timestamp) else { return false }
        let requiredSeconds = Double(max(0, forMs)) / 1000.0
        if let slowSince {
            return (timestamp - slowSince) >= requiredSeconds - 1e-9
        }
        if let last = samples.last {
            // Pointer stopped emitting move events after a fast gesture; stationary elapsed time
            // since the last recorded sample counts once rolling speed has decayed below threshold.
            return (timestamp - last.timestamp) >= requiredSeconds - 1e-9
        }
        return false
    }

    /// Clears all recorded samples and slow-rest tracking state.
    public mutating func reset() {
        samples.removeAll(keepingCapacity: true)
        slowSince = nil
    }

    private mutating func pruneSamples(olderThan cutoff: TimeInterval) {
        guard !samples.isEmpty else { return }
        let threshold = cutoff - 1e-9
        var keepFrom = 0
        while keepFrom < samples.count && samples[keepFrom].timestamp < threshold {
            keepFrom += 1
        }
        if keepFrom > 0 {
            samples.removeFirst(keepFrom)
        }
        // Defensive cap against abnormally dense high-frequency input devices
        if samples.count > 64 {
            samples.removeFirst(samples.count - 64)
        }
    }
}

/// Main-actor stateful pointer velocity tracker backed by monotonic `systemUptime`.
///
/// Shares the exact `90ms` window and `0.1 pt/ms` fast-sweep threshold defined in `CharkleHoverTimings`
/// across hover tooltips, hover media previews, and Notch Shelf empty-cursor triggers.
@MainActor
public final class PointerVelocityTracker {
    private var math: PointerVelocityMath

    public init(
        windowSeconds: TimeInterval = CharkleHoverTimings.velocityWindowSeconds,
        fastThresholdPtPerMs: Double = CharkleHoverTimings.fastSpeedThresholdPtPerMs
    ) {
        self.math = PointerVelocityMath(
            windowSeconds: windowSeconds,
            fastThresholdPtPerMs: fastThresholdPtPerMs
        )
    }

    public var slowSince: TimeInterval? {
        math.slowSince
    }

    public var sampleCount: Int {
        math.samples.count
    }

    public func record(_ point: CGPoint, at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        math.record(point: point, at: timestamp)
    }

    public func speedPtPerMs(at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double {
        math.speedPtPerMs(at: timestamp)
    }

    public func isFast(at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        math.isFast(at: timestamp)
    }

    public func isSlowOrResting(at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        math.isSlowOrResting(at: timestamp)
    }

    public func hasRestedSlowly(
        forMs: Int = CharkleHoverTimings.cardSwapSlowRestMs,
        at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        math.hasRestedSlowly(forMs: forMs, at: timestamp)
    }

    public func reset() {
        math.reset()
    }
}
