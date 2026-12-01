import Foundation

/// Display formatting for `VideoTechnicalMetadata`, kept character-for-character identical to the Windows
/// inspector helpers (`formatBitrateBps`, `formatFrameRate`, `formatAudioSpecSummary`,
/// `formatVideoResolutionTier`, `formatVideoAspectLabel`, `formatVideoCodecSummary`) so both platforms
/// render the same spec card for the same synced payload.
public enum VideoSpecFormatter {

    /// `"8.50 Mbps"`, `"12.3 Mbps"`, `"128 kbps"`; `nil` for missing / non-positive values.
    public static func bitrate(_ bps: Int64?) -> String? {
        guard let bps, bps > 0 else { return nil }
        if bps >= 1_000_000 {
            let mbps = Double(bps) / 1_000_000
            let digits = mbps >= 100 ? 0 : (mbps >= 10 ? 1 : 2)
            return "\(String(format: "%.\(digits)f", mbps)) Mbps"
        }
        let kbps = Int((Double(bps) / 1_000).rounded())
        return kbps > 0 ? "\(kbps) kbps" : nil
    }

    /// `"30 fps"`, `"23.98 fps"`, `"59.94 fps"`; `nil` outside `(0, 1000]`.
    public static func frameRate(_ fps: Double?) -> String? {
        guard let fps, fps.isFinite, fps > 0, fps <= 1000 else { return nil }
        let nearest = fps.rounded()
        if abs(fps - nearest) < 0.01 {
            return "\(Int(nearest)) fps"
        }
        return "\(trimmedDecimal(fps, maxFractionDigits: 2)) fps"
    }

    /// `"AAC · 128 kbps · 48 kHz · 立体声"`; `nil` when no audio field is present.
    public static func audioSummary(_ meta: VideoTechnicalMetadata?) -> String? {
        guard let meta else { return nil }
        var parts: [String] = []
        if let codec = meta.audioCodec?.trimmingCharacters(in: .whitespacesAndNewlines), !codec.isEmpty {
            parts.append(codec)
        }
        if let rate = bitrate(meta.audioBitrateBps) {
            parts.append(rate)
        }
        if let sampleRate = meta.audioSampleRate, sampleRate > 0 {
            let khz = Double(sampleRate) / 1_000
            parts.append("\(trimmedDecimal(khz, maxFractionDigits: 1)) kHz")
        }
        if let channels = meta.audioChannels, channels > 0 {
            switch channels {
            case 1: parts.append("单声道")
            case 2: parts.append("立体声")
            case 6: parts.append("5.1 声道")
            case 8: parts.append("7.1 声道")
            default: parts.append("\(channels) 声道")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Short-edge resolution tier (`8K`, `4K`, `2K`, `1080P`, `720P`, `480P`, `360P`, else `<short>P`).
    public static func resolutionTier(width: Int?, height: Int?) -> String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        let shortEdge = min(width, height)
        let longEdge = max(width, height)
        if shortEdge >= 4000 || longEdge >= 7200 { return "8K" }
        if shortEdge >= 2000 || longEdge >= 3600 { return "4K" }
        if shortEdge >= 1350 || longEdge >= 2400 { return "2K" }
        if shortEdge >= 1000 { return "1080P" }
        if shortEdge >= 680 { return "720P" }
        if shortEdge >= 450 { return "480P" }
        if shortEdge >= 320 { return "360P" }
        return "\(shortEdge)P"
    }

    /// Common ratio + orientation (`"16:9 横屏"`, `"9:16 竖屏"`, `"1:1 方形"`, or just the orientation).
    public static func aspectLabel(width: Int, height: Int) -> String {
        guard width > 0, height > 0 else { return "视频" }
        let ratio = Double(width) / Double(height)
        let knownRatios: [(Double, String)] = [
            (16.0 / 9.0, "16:9"),
            (9.0 / 16.0, "9:16"),
            (4.0 / 3.0, "4:3"),
            (3.0 / 4.0, "3:4"),
            (21.0 / 9.0, "21:9"),
            (1.0, "1:1"),
            (2.39, "2.39:1"),
            (2.35, "2.35:1"),
        ]
        let matched = knownRatios.first { abs(ratio - $0.0) / $0.0 <= 0.03 }?.1
        let orientation = ratio >= 2.0 ? "超宽屏" : (ratio > 1.08 ? "横屏" : (ratio < 0.92 ? "竖屏" : "方形"))
        return matched.map { "\($0) \(orientation)" } ?? orientation
    }

    /// `"1920 × 1080 (1080P · 16:9 横屏)"`, or `"1080P"` when only the height is known.
    public static func resolution(_ meta: VideoTechnicalMetadata?) -> String? {
        guard let meta else { return nil }
        if let width = meta.width, let height = meta.height, width > 0, height > 0 {
            let detail = [resolutionTier(width: width, height: height), aspectLabel(width: width, height: height)]
                .compactMap { $0 }
                .joined(separator: " · ")
            return detail.isEmpty ? "\(width) × \(height)" : "\(width) × \(height) (\(detail))"
        }
        if let height = meta.height, height > 0 {
            return "\(height)P"
        }
        return nil
    }

    /// `"HEVC (Main 10) · 10-bit"`; the profile is skipped when the codec label already contains it.
    public static func videoCodecSummary(_ meta: VideoTechnicalMetadata?) -> String? {
        guard let codec = meta?.videoCodec?.trimmingCharacters(in: .whitespacesAndNewlines), !codec.isEmpty else {
            return nil
        }
        var text = codec
        if let profile = meta?.videoProfile?.trimmingCharacters(in: .whitespacesAndNewlines), !profile.isEmpty,
           !text.lowercased().contains(profile.lowercased()) {
            text = "\(text) (\(profile))"
        }
        if let depth = meta?.bitDepth, depth >= 10 {
            text = "\(text) · \(depth)-bit"
        }
        return text
    }

    /// Overall bitrate is listed separately only when it exceeds the video stream bitrate by more than 5%.
    public static func showsSeparateOverallBitrate(_ meta: VideoTechnicalMetadata?) -> Bool {
        guard let video = meta?.videoBitrateBps, video > 0,
              let overall = meta?.overallBitrateBps, overall > 0 else { return false }
        return Double(overall) > Double(video) * 1.05
    }

    /// Trimmed free-text spec value (`qualityLabel`, `containerFormat`, `colorSpace`); `nil` when blank.
    public static func text(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// True when at least one inspector row would render for `meta`. Visibility MUST use this rather than
    /// `VideoTechnicalMetadata.isEmpty`, since e.g. a lone `bitDepth` or `videoProfile` has no row of its own
    /// (Windows only shows them inside the codec summary) and would otherwise produce an empty card.
    public static func hasDisplayableSpecs(_ meta: VideoTechnicalMetadata?) -> Bool {
        guard let meta else { return false }
        return text(meta.qualityLabel) != nil
            || resolution(meta) != nil
            || text(meta.containerFormat) != nil
            || videoCodecSummary(meta) != nil
            || bitrate(meta.videoBitrateBps) != nil
            || bitrate(meta.overallBitrateBps) != nil
            || frameRate(meta.frameRate) != nil
            || audioSummary(meta) != nil
            || text(meta.colorSpace) != nil
            || (meta.durationSeconds.map { $0.isFinite && $0 > 0 } ?? false)
    }

    /// Mirrors JavaScript `Number(x.toFixed(n))` stringification: rounds, then drops trailing zeros.
    static func trimmedDecimal(_ value: Double, maxFractionDigits: Int) -> String {
        var text = String(format: "%.\(maxFractionDigits)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }
}
