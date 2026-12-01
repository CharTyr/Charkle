import AVFoundation
import Foundation

/// Shared recovery policy for local / downloaded video players on macOS and iOS.
///
/// Transient failures (network hiccups, a cache file briefly unavailable, a decoder reset) are retried
/// automatically from the last known position; media that can never decode is surfaced immediately so
/// the stage shows「重试」instead of spinning through pointless reloads.
public enum VideoPlaybackRecovery {
    /// Delays before automatic retry #1 and #2. After these the player shows a manual「重试」state.
    public static let automaticRetryDelays: [Duration] = [.milliseconds(350), .milliseconds(850)]

    /// `AVError` codes that a reload can never fix.
    public static let fatalAVErrorCodes: Set<AVError.Code> = [
        .fileFormatNotRecognized,
        .fileFailedToParse,
        .decoderNotFound,
        .contentIsProtected,
        .contentIsNotAuthorized,
        .incompatibleAsset
    ]

    /// Unsupported / undecodable media never heals by reloading, so those errors are not retryable.
    /// A missing error (status flipped to `.failed` without detail) is treated as transient.
    public static func isRetryable(_ error: NSError?) -> Bool {
        guard let error else { return true }
        if error.domain == AVFoundationErrorDomain,
           let code = AVError.Code(rawValue: error.code),
           fatalAVErrorCodes.contains(code) {
            return false
        }
        return true
    }
}
