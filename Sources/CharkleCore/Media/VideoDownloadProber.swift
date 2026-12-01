import AVFoundation
import CryptoKit
import Foundation

private let nativeVideoContainers: Set<String> = ["mp4", "mov", "m4v"]

private func hasUnsupportedIOSVideoCodec(_ descriptor: String) -> Bool {
    let descriptor = descriptor.lowercased()
    return ["vp8", "vp08", "vp9", "vp09", "av1", "av01"].contains { descriptor.contains($0) }
}

public nonisolated struct VideoQualityOption: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var detail: String
    public var height: Int
    public var fps: Int?
    public var codec: String?
    public var container: String
    public var estimatedBytes: Int64?
    public var formatSelector: String?
    public var bilibiliQN: Int?
    public var requiresLogin: Bool
    public var requiresVIP: Bool
    public var requiresYtDlp: Bool
    public var requiresFFmpeg: Bool
    public var isAudioVideoMuxed: Bool
    public var directVideoURL: String?
    public var directAudioURL: String?
    var directVideoUserAgent: String?

    public init(
        id: String,
        label: String,
        detail: String = "",
        height: Int,
        fps: Int? = nil,
        codec: String? = nil,
        container: String = "mp4",
        estimatedBytes: Int64? = nil,
        formatSelector: String? = nil,
        bilibiliQN: Int? = nil,
        requiresLogin: Bool = false,
        requiresVIP: Bool = false,
        requiresYtDlp: Bool = false,
        requiresFFmpeg: Bool = false,
        isAudioVideoMuxed: Bool = true,
        directVideoURL: String? = nil,
        directAudioURL: String? = nil
    ) {
        self.id = id
        self.label = label
        self.detail = detail
        self.height = height
        self.fps = fps
        self.codec = codec
        self.container = container
        self.estimatedBytes = estimatedBytes
        self.formatSelector = formatSelector
        self.bilibiliQN = bilibiliQN
        self.requiresLogin = requiresLogin
        self.requiresVIP = requiresVIP
        self.requiresYtDlp = requiresYtDlp
        self.requiresFFmpeg = requiresFFmpeg
        self.isAudioVideoMuxed = isAudioVideoMuxed
        self.directVideoURL = directVideoURL
        self.directAudioURL = directAudioURL
    }
}

public extension VideoQualityOption {
    /// Whether iOS can download and play this progressive format without external tools.
    var isNativelyDownloadableAndPlayableOnIOS: Bool {
        guard !requiresYtDlp, !requiresFFmpeg, isAudioVideoMuxed else { return false }
        let container = container.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard container.isEmpty || nativeVideoContainers.contains(container),
              !hasUnsupportedIOSVideoCodec(codec ?? "") else { return false }
        return directVideoURL?.lowercased().contains(".m3u8") != true
    }
}

public nonisolated struct VideoDownloadProbeResult: Codable, Hashable, Sendable {
    public var platform: VideoAuthPlatform?
    public var platformLabel: String
    public var watchURL: String
    public var title: String
    public var durationSeconds: Double?
    public var accountStatus: VideoPlatformAccountStatus?
    public var toolchain: VideoDownloadToolchainStatus
    public var options: [VideoQualityOption]
    public var recommendedOptionID: String?
    public var note: String?

    public init(
        platform: VideoAuthPlatform? = nil,
        platformLabel: String,
        watchURL: String,
        title: String,
        durationSeconds: Double? = nil,
        accountStatus: VideoPlatformAccountStatus? = nil,
        toolchain: VideoDownloadToolchainStatus,
        options: [VideoQualityOption],
        recommendedOptionID: String? = nil,
        note: String? = nil
    ) {
        self.platform = platform
        self.platformLabel = platformLabel
        self.watchURL = watchURL
        self.title = title
        self.durationSeconds = durationSeconds
        self.accountStatus = accountStatus
        self.toolchain = toolchain
        self.options = options
        self.recommendedOptionID = recommendedOptionID
        self.note = note
    }
}

/// Multi-source high-resolution video format prober and option-aware downloader
/// (Bilibili DASH/progressive with Keychain cookies & VIP/login tiers, YouTube InnerTube + `yt-dlp -J`,
/// Douyin & generic web video) with RAII ephemeral cookies and FFmpeg lossless muxing.
public nonisolated enum VideoDownloadProber {
    private static let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"

    private static let probeSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 20
        return URLSession(configuration: cfg, delegate: SafeVideoRedirectDelegate.shared, delegateQueue: nil)
    }()

    private static let transferSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 600
        return URLSession(configuration: cfg, delegate: SafeVideoRedirectDelegate.shared, delegateQueue: nil)
    }()

    /// Validates Bilibili BV identifiers (`BV` + 10 ASCII alphanumerics) before embedding in URLs.
    public static func isValidBilibiliVideoID(_ raw: String) -> Bool {
        VideoPlatformURLParser.extractBVID(from: raw) != nil
    }

    /// Rejects shell/argument injection in `yt-dlp` format IDs.
    public static func isSafeYtDlpFormatID(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64, !trimmed.hasPrefix("-") else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x2D || v == 0x5F || v == 0x2E
        }
    }

    /// Validates `yt-dlp -f` format selector expressions against argument injection and control characters.
    public static func isSafeYtDlpFormatSelector(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 256, !trimmed.hasPrefix("-") else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            guard v >= 0x21 && v <= 0x7E else { return false } // printable non-whitespace ASCII only
            switch scalar {
            case ";", "|", "&", "`", "$", "(", ")", "{", "}", "\\", "\"", "'":
                return false
            default:
                return true
            }
        }
    }

    /// Rejects upstream HTML/JSON/text error pages disguised as 200 OK video streams.
    public static func isAllowedVideoStreamContentType(_ contentType: String?) -> Bool {
        guard let raw = contentType?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return true
        }
        let mime = raw.split(separator: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if mime.isEmpty { return true }
        if mime.hasPrefix("video/")
            || mime.hasPrefix("audio/")
            || mime == "application/octet-stream"
            || mime == "binary/octet-stream"
            || mime == "application/mp4"
            || mime == "application/x-mpegurl"
            || mime == "application/vnd.apple.mpegurl" {
            return true
        }
        return false
    }

    /// Classifies video quality using the short edge (`min(width, height)`) when both dimensions exist
    /// so vertical portrait videos (`1080×1920`) resolve as `1080p` instead of `2160p`.
    public static func resolutionShortEdgeBucket(
        width: Int?,
        height: Int,
        standardBuckets: [Int] = [4320, 2160, 1440, 1080, 720, 480, 360, 240]
    ) -> Int {
        let shortEdge: Int = {
            if let width, width > 0, height > 0 {
                return min(width, height)
            }
            return height
        }()
        return standardBuckets.min(by: { abs($0 - shortEdge) < abs($1 - shortEdge) }) ?? shortEdge
    }

    /// Pure Bilibili quality tier parser (directly unit-testable without network calls).
    /// Marks `qn >= 80` `requiresLogin` for guests, `qn >= 112` `requiresVIP` when unentitled,
    /// prefers H.264 (`codecid == 7`) over HEVC/AV1 at equal resolution, and flags DASH streams `requiresFFmpeg = true`.
    public static func buildBilibiliQualityOptions(
        playurlData: [String: Any],
        isSignedIn: Bool,
        isVIP: Bool,
        durationSeconds: Double?
    ) -> [VideoQualityOption] {
        var options: [VideoQualityOption] = []
        let dash = playurlData["dash"] as? [String: Any]
        let dashVideos = dash?["video"] as? [[String: Any]] ?? []
        let dashAudios = dash?["audio"] as? [[String: Any]] ?? []

        let bestAudio = dashAudios.max { lhs, rhs in
            ((lhs["bandwidth"] as? Int64) ?? Int64(lhs["bandwidth"] as? Int ?? 0))
                < ((rhs["bandwidth"] as? Int64) ?? Int64(rhs["bandwidth"] as? Int ?? 0))
        }
        let bestAudioURL = (bestAudio?["baseUrl"] as? String) ?? (bestAudio?["base_url"] as? String)
        let bestAudioBW = (bestAudio?["bandwidth"] as? Int64) ?? Int64(bestAudio?["bandwidth"] as? Int ?? 0)

        // Group DASH streams by `id` (qn) and prefer H.264 (codecid 7) over HEVC (12) and AV1 (13) at equal qn.
        var bestByQN: [Int: [String: Any]] = [:]
        for stream in dashVideos {
            guard let qn = stream["id"] as? Int else { continue }
            if let existing = bestByQN[qn] {
                if bilibiliCodecPriority(stream) > bilibiliCodecPriority(existing) {
                    bestByQN[qn] = stream
                }
            } else {
                bestByQN[qn] = stream
            }
        }

        let acceptQualities = playurlData["accept_quality"] as? [Int] ?? Array(bestByQN.keys).sorted(by: >)
        let acceptDescs = playurlData["accept_description"] as? [String] ?? []
        var descByQN: [Int: String] = [:]
        for (idx, qn) in acceptQualities.enumerated() where idx < acceptDescs.count {
            descByQN[qn] = acceptDescs[idx]
        }

        var seenQNs = Set<Int>()
        for qn in acceptQualities.sorted(by: >) {
            guard seenQNs.insert(qn).inserted else { continue }
            let stream = bestByQN[qn]
            let height = (stream?["height"] as? Int) ?? bilibiliFallbackHeight(forQN: qn)
            let label = descByQN[qn] ?? bilibiliFallbackLabel(forQN: qn)
            let codecCode = stream?["codecid"] as? Int
            let codecName: String? = switch codecCode {
            case 7: "H.264"
            case 12: "HEVC"
            case 13: "AV1"
            default: nil
            }
            let fps: Int? = {
                if let fpsStr = stream?["frameRate"] as? String ?? stream?["frame_rate"] as? String {
                    let parts = fpsStr.split(separator: "/")
                    if parts.count == 2, let num = Double(parts[0]), let den = Double(parts[1]), den > 0 {
                        return Int((num / den).rounded())
                    }
                    if let val = Double(fpsStr) { return Int(val.rounded()) }
                }
                return nil
            }()
            let videoBW = (stream?["bandwidth"] as? Int64) ?? Int64(stream?["bandwidth"] as? Int ?? 0)
            let estimatedBytes: Int64? = {
                guard let dur = durationSeconds, dur > 0, (videoBW + bestAudioBW) > 0 else { return nil }
                return Int64(Double(videoBW + bestAudioBW) * dur / 8.0)
            }()
            let videoURL = (stream?["baseUrl"] as? String) ?? (stream?["base_url"] as? String)
            let hasDASH = videoURL != nil && bestAudioURL != nil
            let requiresLogin = qn >= 80 && !isSignedIn
            let requiresVIP = qn >= 112 && !isVIP
            let detailParts = [codecName, fps.map { "\($0)fps" }, hasDASH ? "DASH" : nil].compactMap { $0 }

            options.append(VideoQualityOption(
                id: "bili-qn-\(qn)",
                label: label,
                detail: detailParts.joined(separator: " / "),
                height: height,
                fps: fps,
                codec: codecName,
                container: "mp4",
                estimatedBytes: estimatedBytes,
                formatSelector: nil,
                bilibiliQN: qn,
                requiresLogin: requiresLogin,
                requiresVIP: requiresVIP,
                requiresYtDlp: false,
                requiresFFmpeg: hasDASH || qn >= 80,
                isAudioVideoMuxed: !hasDASH,
                directVideoURL: videoURL,
                directAudioURL: hasDASH ? bestAudioURL : nil
            ))
        }

        // Progressive fallback (`durl`) if DASH was unavailable
        if options.isEmpty,
           let durl = playurlData["durl"] as? [[String: Any]],
           let first = durl.first,
           let url = first["url"] as? String {
            let qn = (playurlData["quality"] as? Int) ?? 64
            let size = (first["size"] as? Int64) ?? Int64(first["size"] as? Int ?? 0)
            options.append(VideoQualityOption(
                id: "bili-durl-\(qn)",
                label: bilibiliFallbackLabel(forQN: qn),
                detail: "MP4 直链",
                height: bilibiliFallbackHeight(forQN: qn),
                codec: "H.264",
                container: "mp4",
                estimatedBytes: size > 0 ? size : nil,
                bilibiliQN: qn,
                requiresLogin: false,
                requiresVIP: false,
                requiresYtDlp: false,
                requiresFFmpeg: false,
                isAudioVideoMuxed: true,
                directVideoURL: url
            ))
        }

        return options
    }

    private static func bilibiliCodecPriority(_ stream: [String: Any]) -> Int {
        switch stream["codecid"] as? Int {
        case 7: 300 // H.264 preferred for broad macOS/iOS hardware decode
        case 12: 200 // HEVC
        case 13: 100 // AV1
        default: 50
        }
    }

    private static func bilibiliFallbackHeight(forQN qn: Int) -> Int {
        switch qn {
        case 127: 4320
        case 120: 2160
        case 116, 112, 80: 1080
        case 64: 720
        case 32: 480
        default: 360
        }
    }

    private static func bilibiliFallbackLabel(forQN qn: Int) -> String {
        switch qn {
        case 127: "8K 超高清"
        case 120: "4K 超清"
        case 116: "1080P60 高帧率"
        case 112: "1080P+ 高码率"
        case 80: "1080P 高清"
        case 64: "720P 高清"
        case 32: "480P 清晰"
        default: "360P 流畅"
        }
    }

    /// Pure YouTube format bucketizer (deduplicates `2160/1440/1080/720/480/360`, sums video+audio size,
    /// flags adaptive streams `requiresYtDlp` + `requiresFFmpeg`).
    public static func buildYouTubeQualityOptions(
        ytDlpFormats: [[String: Any]],
        progressiveFallbackHeights: [(height: Int, url: String, bytes: Int64?)] = []
    ) -> [VideoQualityOption] {
        let standardBuckets = [4320, 2160, 1440, 1080, 720, 480, 360, 240]
        let bestAudio = ytDlpFormats
            .filter { f in
                let vcodec = (f["vcodec"] as? String)?.lowercased() ?? "none"
                let acodec = (f["acodec"] as? String)?.lowercased()
                return vcodec == "none" && acodec != nil && acodec != "none"
            }
            .max { lhs, rhs in
                ((lhs["abr"] as? Double) ?? 0) < ((rhs["abr"] as? Double) ?? 0)
            }
        let bestAudioBytes: Int64 = {
            if let sz = bestAudio?["filesize"] as? Int64 { return sz }
            if let sz = bestAudio?["filesize"] as? Int { return Int64(sz) }
            if let sz = bestAudio?["filesize_approx"] as? Int64 { return sz }
            if let sz = bestAudio?["filesize_approx"] as? Int { return Int64(sz) }
            return 0
        }()

        var bestByBucket: [Int: (option: VideoQualityOption, score: Int)] = [:]
        for f in ytDlpFormats {
            let vcodec = (f["vcodec"] as? String) ?? "none"
            guard vcodec.lowercased() != "none" else { continue }
            let rawHeight = (f["height"] as? Int) ?? 0
            let rawWidth = f["width"] as? Int
            let effectiveShortEdge = (rawWidth != nil && rawWidth! > 0 && rawHeight > 0) ? min(rawWidth!, rawHeight) : rawHeight
            guard effectiveShortEdge >= 240 else { continue }
            let bucket = resolutionShortEdgeBucket(width: rawWidth, height: rawHeight, standardBuckets: standardBuckets)
            // Treat explicit `"none"` as video-only; missing/null `acodec` on non-DASH progressive MP4 streams
            // with an audio bitrate or no explicit `"none"` is handled conservatively.
            let rawAcodec = f["acodec"] as? String
            let muxed: Bool = {
                if let rawAcodec {
                    return rawAcodec.lowercased() != "none"
                }
                return ((f["abr"] as? Double) ?? 0) > 0
            }()
            let fps = (f["fps"] as? Double).map { Int($0.rounded()) } ?? (f["fps"] as? Int)
            let vBytes: Int64 = {
                if let sz = f["filesize"] as? Int64 { return sz }
                if let sz = f["filesize"] as? Int { return Int64(sz) }
                if let sz = f["filesize_approx"] as? Int64 { return sz }
                if let sz = f["filesize_approx"] as? Int { return Int64(sz) }
                return 0
            }()
            let totalBytes: Int64? = {
                let sum = muxed ? vBytes : (vBytes > 0 ? vBytes + bestAudioBytes : 0)
                return sum > 0 ? sum : nil
            }()
            let ext = (f["ext"] as? String)?.lowercased() ?? "mp4"
            let isH264 = vcodec.lowercased().hasPrefix("avc")
            let codecLabel = isH264 ? "H.264" : (vcodec.lowercased().hasPrefix("vp9") ? "VP9" : (vcodec.lowercased().hasPrefix("av01") ? "AV1" : vcodec))
            let score = (isH264 ? 300 : 150) + (ext == "mp4" ? 50 : 0) + (fps ?? 30)
            let selector = muxed
                ? "best[height<=\(bucket)][ext=mp4]/best[height<=\(bucket)]"
                : "bestvideo[height<=\(bucket)][vcodec^=avc]+bestaudio[ext=m4a]/bestvideo[height<=\(bucket)]+bestaudio/best[height<=\(bucket)]"
            let label = youtubeQualityLabel(bucket)
            let detail = [codecLabel, fps.map { "\($0)fps" }, muxed ? "音视频合并" : "自适应高清"].compactMap { $0 }.joined(separator: " / ")

            let opt = VideoQualityOption(
                id: "yt-\(bucket)p",
                label: label,
                detail: detail,
                height: bucket,
                fps: fps,
                codec: codecLabel,
                container: "mp4",
                estimatedBytes: totalBytes,
                formatSelector: selector,
                requiresLogin: false,
                requiresVIP: false,
                requiresYtDlp: true,
                requiresFFmpeg: !muxed,
                isAudioVideoMuxed: muxed
            )
            if bestByBucket[bucket] == nil || score > bestByBucket[bucket]!.score {
                bestByBucket[bucket] = (opt, score)
            }
        }

        for fallback in progressiveFallbackHeights {
            let bucket = standardBuckets.min(by: { abs($0 - fallback.height) < abs($1 - fallback.height) }) ?? fallback.height
            if bestByBucket[bucket] == nil {
                bestByBucket[bucket] = (
                    VideoQualityOption(
                        id: "yt-prog-\(bucket)p",
                        label: "\(bucket)p",
                        detail: "MP4 直链",
                        height: bucket,
                        codec: "H.264",
                        container: "mp4",
                        estimatedBytes: fallback.bytes,
                        requiresYtDlp: false,
                        requiresFFmpeg: false,
                        isAudioVideoMuxed: true,
                        directVideoURL: fallback.url
                    ),
                    10
                )
            }
        }

        return bestByBucket.values
            .map(\.option)
            .sorted { $0.height > $1.height }
    }

    /// Pure YouTube InnerTube `streamingData` parser (works without `yt-dlp` on both macOS & iOS).
    /// Deduplicates `2160/1440/1080/720/480/360` buckets, sums video + best audio stream sizes,
    /// preserves direct progressive MP4 URLs, and flags adaptive video-only streams as needing `yt-dlp` + `FFmpeg`.
    public static func buildYouTubeInnerTubeQualityOptions(
        playerResponse: [String: Any]
    ) -> [VideoQualityOption] {
        buildYouTubeInnerTubeQualityOptions(playerResponse: playerResponse, nativeOnly: false)
    }

    static func buildYouTubeInnerTubeQualityOptions(
        playerResponse: [String: Any],
        nativeOnly: Bool,
        userAgent: String? = nil
    ) -> [VideoQualityOption] {
        guard let streaming = playerResponse["streamingData"] as? [String: Any] else { return [] }
        let progressive = streaming["formats"] as? [[String: Any]] ?? []
        let adaptive = streaming["adaptiveFormats"] as? [[String: Any]] ?? []
        let durationSeconds: Double? = {
            if let details = playerResponse["videoDetails"] as? [String: Any] {
                if let str = details["lengthSeconds"] as? String, let d = Double(str), d > 0 { return d }
                if let n = details["lengthSeconds"] as? Double, n > 0 { return n }
                if let n = details["lengthSeconds"] as? Int, n > 0 { return Double(n) }
            }
            return nil
        }()

        func parseContentLength(_ item: [String: Any]) -> Int64 {
            if let s = item["contentLength"] as? String, let v = Int64(s), v > 0 { return v }
            if let v = item["contentLength"] as? Int64, v > 0 { return v }
            if let v = item["contentLength"] as? Int, v > 0 { return Int64(v) }
            if let dur = durationSeconds, dur > 0 {
                let bps = (item["averageBitrate"] as? Int64)
                    ?? Int64(item["averageBitrate"] as? Int ?? 0)
                let fallbackBps = bps > 0 ? bps : ((item["bitrate"] as? Int64) ?? Int64(item["bitrate"] as? Int ?? 0))
                if fallbackBps > 0 {
                    return Int64((Double(fallbackBps) * dur) / 8.0)
                }
            }
            return 0
        }

        let bestAudioBytes: Int64 = adaptive
            .filter { (($0["mimeType"] as? String)?.lowercased().hasPrefix("audio/") ?? false) }
            .map(parseContentLength)
            .max() ?? 0

        let standardBuckets = [4320, 2160, 1440, 1080, 720, 480, 360, 240]
        var bestByBucket: [Int: (option: VideoQualityOption, score: Int)] = [:]

        func ingest(_ item: [String: Any], muxed: Bool) {
            let mime = (item["mimeType"] as? String)?.lowercased() ?? ""
            guard mime.hasPrefix("video/") else { return }
            let rawHeight = (item["height"] as? Int) ?? 0
            let rawWidth = item["width"] as? Int
            let effectiveShortEdge = (rawWidth != nil && rawWidth! > 0 && rawHeight > 0) ? min(rawWidth!, rawHeight) : rawHeight
            guard effectiveShortEdge >= 240 else { return }
            let bucket = resolutionShortEdgeBucket(width: rawWidth, height: rawHeight, standardBuckets: standardBuckets)
            let fps = item["fps"] as? Int
            let isH264 = mime.contains("avc1")
            let isMP4 = mime.contains("video/mp4")
            let codecLabel: String = isH264
                ? "H.264"
                : (mime.contains("vp9") ? "VP9" : (mime.contains("av01") ? "AV1" : "MP4"))
            let vBytes = parseContentLength(item)
            let totalBytes: Int64? = {
                let sum = muxed ? vBytes : (vBytes > 0 ? vBytes + bestAudioBytes : 0)
                return sum > 0 ? sum : nil
            }()
            let directURL = muxed && isMP4 ? (item["url"] as? String) : nil
            if nativeOnly {
                guard let directURL, let url = URL(string: directURL),
                      VideoNetworkSafety.isAllowedPublicURL(url),
                      !hasUnsupportedIOSVideoCodec(mime),
                      !directURL.lowercased().contains(".m3u8") else { return }
            }
            let score = (muxed && directURL != nil ? 120 : 0)
                + (isH264 ? 300 : 150)
                + (isMP4 ? 50 : 0)
                + (fps ?? 30)
            let selector = muxed
                ? "best[height<=\(bucket)][ext=mp4]/best[height<=\(bucket)]"
                : "bestvideo[height<=\(bucket)][vcodec^=avc]+bestaudio[ext=m4a]/bestvideo[height<=\(bucket)]+bestaudio/best[height<=\(bucket)]"
            let label = youtubeQualityLabel(bucket)
            let detail = [codecLabel, fps.map { "\($0)fps" }, directURL != nil ? "直连 MP4" : (muxed ? "音视频合并" : "自适应高清")].compactMap { $0 }.joined(separator: " / ")

            var opt = VideoQualityOption(
                id: muxed ? "yt-it-prog-\(bucket)p" : "yt-it-\(bucket)p",
                label: label,
                detail: detail,
                height: bucket,
                fps: fps,
                codec: codecLabel,
                container: "mp4",
                estimatedBytes: totalBytes,
                formatSelector: directURL == nil ? selector : nil,
                requiresLogin: false,
                requiresVIP: false,
                requiresYtDlp: directURL == nil,
                requiresFFmpeg: !muxed,
                isAudioVideoMuxed: muxed,
                directVideoURL: directURL
            )
            if nativeOnly { opt.directVideoUserAgent = userAgent }
            if bestByBucket[bucket] == nil || score > bestByBucket[bucket]!.score {
                bestByBucket[bucket] = (opt, score)
            }
        }

        for item in progressive { ingest(item, muxed: true) }
        if !nativeOnly {
            for item in adaptive { ingest(item, muxed: false) }
        }

        return bestByBucket.values
            .map(\.option)
            .sorted { $0.height > $1.height }
    }

    private static func youtubeQualityLabel(_ height: Int) -> String {
        switch height {
        case 4320: "8K (4320p)"
        case 2160: "4K (2160p)"
        case 1440: "2K (1440p)"
        default: "\(height)p"
        }
    }

    static func buildBilibiliProgressiveOption(playurlResponse: Data, requestedQN: Int) -> VideoQualityOption? {
        guard let root = try? JSONSerialization.jsonObject(with: playurlResponse) as? [String: Any],
              (root["code"] as? Int) == 0,
              let data = root["data"] as? [String: Any],
              (data["quality"] as? Int) == requestedQN,
              let segments = data["durl"] as? [[String: Any]], segments.count == 1,
              let segment = segments.first else { return nil }

        let format = (data["format"] as? String)?.lowercased()
        if let format, !format.contains("mp4") { return nil }
        let urls = [segment["url"] as? String].compactMap { $0 } + (segment["backup_url"] as? [String] ?? [])
        let url = urls.lazy.compactMap { raw -> URL? in
            let secure = raw.hasPrefix("http://") ? "https://" + raw.dropFirst(7) : raw
            guard let url = URL(string: secure), url.scheme == "https",
                  VideoNetworkSafety.isAllowedPublicURL(url),
                  !secure.lowercased().contains(".m3u8"),
                  url.pathExtension.lowercased() == "mp4" || (url.pathExtension.isEmpty && format != nil)
            else { return nil }
            return url
        }.first
        guard let url else { return nil }

        let codec: String? = switch data["video_codecid"] as? Int {
        case 7: "H.264"
        case 12: "HEVC"
        case 13: "AV1"
        default: nil
        }
        let size = segment["size"] as? Int64 ?? 0
        let option = VideoQualityOption(
            id: "bili-durl-\(requestedQN)", label: bilibiliFallbackLabel(forQN: requestedQN),
            detail: "MP4 直链", height: bilibiliFallbackHeight(forQN: requestedQN), codec: codec,
            estimatedBytes: size > 0 ? size : nil, bilibiliQN: requestedQN, directVideoURL: url.absoluteString
        )
        return option.isNativelyDownloadableAndPlayableOnIOS ? option : nil
    }

    static func bilibiliProgressiveRequest(
        url: URL, bvid: String, cookieHeader: (String) -> String?
    ) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpShouldHandleCookies = false
        request.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/video/\(bvid)", forHTTPHeaderField: "Referer")
        if url.scheme == "https", let host = url.host()?.lowercased(),
           (host == "bilibili.com" || host.hasSuffix(".bilibili.com")),
           let cookie = cookieHeader(host) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        return request
    }

    private static func fetchBilibiliProgressiveOption(
        bvid: String, cid: Int64, qn: Int, isSignedIn: Bool,
        wbiKeys: (imgKey: String, subKey: String)?,
        cookieHeader: (String) -> String?, fetch: (URLRequest) async throws -> Data
    ) async throws -> VideoQualityOption? {
        guard isValidBilibiliVideoID(bvid), cid > 0 else { return nil }
        // The Web player can deliver 1080P to signed-in users. Try HTML5 as well when it cannot.
        for html5 in isSignedIn && qn == 80 ? [false, true] : [true] {
            try Task.checkCancellation()
            var params = ["bvid": bvid, "cid": "\(cid)", "qn": "\(qn)", "fnval": "1", "high_quality": "1"]
            if html5 { params["platform"] = "html5" }
            let endpoint = wbiKeys == nil ? "playurl" : "wbi/playurl"
            var components = URLComponents(string: "https://api.bilibili.com/x/player/\(endpoint)")
            if let wbiKeys {
                components?.queryItems = VideoPlatformResolver.signBilibiliWBI(
                    params: params, imgKey: wbiKeys.imgKey, subKey: wbiKeys.subKey
                )
            } else {
                components?.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
            }
            guard let url = components?.url else { continue }
            let request = bilibiliProgressiveRequest(url: url, bvid: bvid, cookieHeader: cookieHeader)
            if let response = try? await fetch(request),
               let option = buildBilibiliProgressiveOption(playurlResponse: response, requestedQN: qn) {
                return option
            }
        }
        try Task.checkCancellation()
        return nil
    }

    static func probeBilibiliProgressiveOptions(
        bvid: String, cid: Int64, isSignedIn: Bool,
        wbiKeys: (imgKey: String, subKey: String)?,
        cookieHeader: (String) -> String?, fetch: (URLRequest) async throws -> Data
    ) async -> [VideoQualityOption] {
        var options: [VideoQualityOption] = []
        if !isSignedIn {
            options.append(VideoQualityOption(
                id: "bili-durl-80", label: bilibiliFallbackLabel(forQN: 80), detail: "登录后重新探测",
                height: 1080, bilibiliQN: 80, requiresLogin: true
            ))
        }
        for qn in isSignedIn ? [80, 64, 32, 16] : [64, 32, 16] {
            if Task.isCancelled { break }
            if let option = try? await fetchBilibiliProgressiveOption(
                bvid: bvid, cid: cid, qn: qn, isSignedIn: isSignedIn, wbiKeys: wbiKeys,
                cookieHeader: cookieHeader, fetch: fetch
            ) {
                options.append(option)
            }
        }
        return options
    }

    // MARK: - Live Probing

    #if !os(macOS)
    private static func resolveBilibiliProgressiveVideo(
        asset: AssetRecord, watchURL: String
    ) async -> (bvid: String, cid: Int64)? {
        let post = asset.richMetadata?.socialPost
        // The metadata resolver records the canonical video URL for the part that supplied the CID.
        return await VideoPlatformResolver.resolveBilibiliProgressiveIDs(
            bvid: post?.videoID, cid: post?.videoCID, storedWatchURL: post?.videoURL, watchURL: watchURL
        )
    }

    private static func fetchProbeData(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await probeSession.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw VideoPlatformDownloadError.streamUnavailable("视频平台暂未返回可用的下载信息。")
        }
        return data
    }

    private static func probeNativeWebVideo(
        asset: AssetRecord, platform: VideoAuthPlatform?, watchURL: String, title: String,
        duration: Double?, accountStatus: VideoPlatformAccountStatus?, toolchain: VideoDownloadToolchainStatus,
        authStore: VideoAuthVaultStore
    ) async -> VideoDownloadProbeResult {
        let metadata = asset.richMetadata
        var urls = (metadata?.webPage?.attachments ?? []).filter { $0.kind == .video }.map(\.url)
        if let post = metadata?.socialPost {
            if platform == .douyin, post.platform == .douyin {
                let plan = await VideoPlatformResolver.resolvePlaybackPlan(for: post)
                urls += plan.directStreams.filter { !$0.isHLS }.map { $0.url.absoluteString }
            } else {
                urls += post.effectiveAttachments.filter { $0.kind == .video }.map(\.url)
                if let videoURL = post.videoURL { urls.append(videoURL) }
            }
        }
        urls.append(watchURL)

        let referer = platform == .douyin ? DouyinURLParser.referer : watchURL
        let option = await probeNativeWebCandidates(urls, platform: platform, referer: referer) { platform, url in
            authStore.cookieHeader(for: platform, requestURL: url)
        }
        return VideoDownloadProbeResult(
            platform: platform, platformLabel: platform == .douyin ? "抖音" : (asset.sourceDomain ?? "网页视频"),
            watchURL: watchURL, title: title, durationSeconds: duration, accountStatus: accountStatus,
            toolchain: toolchain, options: option.map { [$0] } ?? [], recommendedOptionID: option?.id,
            note: option == nil ? "该视频暂未提供可直接下载的 MP4、MOV 或 M4V，可在 Mac 下载后同步到此设备。" : nil
        )
    }
    #endif

    private static let nativeProbeByteCount = 64

    static func probeNativeWebCandidates(
        _ candidates: [String], platform: VideoAuthPlatform?, referer: String,
        cookieHeader: (VideoAuthPlatform, URL) -> String? = { _, _ in nil },
        validateURL: (URL) -> Bool = VideoNetworkSafety.validatePublicURL,
        fetchPrefix: (URLRequest) async throws -> (Data, HTTPURLResponse?) = fetchNativeWebPrefix
    ) async -> VideoQualityOption? {
        var seen = Set<URL>()
        for raw in candidates {
            if Task.isCancelled { return nil }
            guard let url = URL(string: raw), isNativeWebCandidate(url, platform: platform),
                  seen.insert(url).inserted, validateURL(url) else { continue }

            var request = nativeVideoRequest(url: url, platform: platform, referer: referer, cookieHeader: cookieHeader)
            request.timeoutInterval = 8
            request.setValue("bytes=0-\(nativeProbeByteCount - 1)", forHTTPHeaderField: "Range")
            guard let (prefix, http) = try? await fetchPrefix(request),
                  !Task.isCancelled, let http, let resolvedURL = http.url,
                  VideoNetworkSafety.isAllowedPublicURL(resolvedURL),
                  isNativeWebCandidate(resolvedURL, platform: platform),
                  isNativeVideoMIME(http),
                  prefix.count >= 16,
                  prefix.prefix(4).reduce(0, { ($0 << 8) | Int($1) }) >= 16,
                  let container = DouyinURLParser.sniffMediaExtension(from: prefix),
                  nativeVideoContainers.contains(container) else { continue }

            let estimatedBytes: Int64?
            let probeLength = Int64(nativeProbeByteCount)
            switch http.statusCode {
            case 200:
                estimatedBytes = nativeExpectedContentLength(http)
                guard estimatedBytes.map({ min($0, probeLength) == Int64(prefix.count) }) != false else { continue }
            case 206:
                guard let range = http.value(forHTTPHeaderField: "Content-Range")?.lowercased(),
                      let match = range.wholeMatch(of: /bytes 0-([0-9]+)\/([0-9]+|\*)/),
                      let end = Int64(match.1), Int64(prefix.count) == min(end, probeLength - 1) + 1 else { continue }
                estimatedBytes = Int64(match.2)
                guard estimatedBytes.map({ $0 > end }) != false else { continue }
            default:
                continue
            }
            let ext = container == "mp4" && resolvedURL.pathExtension.lowercased() == "m4v" ? "m4v" : container
            return VideoQualityOption(
                id: "web-direct", label: "原画质", detail: "\(ext.uppercased()) 直链", height: 0,
                container: ext, estimatedBytes: estimatedBytes, directVideoURL: url.absoluteString
            )
        }
        return nil
    }

    private static func isNativeWebCandidate(_ url: URL, platform: VideoAuthPlatform?) -> Bool {
        let ext = url.pathExtension.lowercased()
        let lower = url.absoluteString.lowercased()
        guard !lower.contains(".m3u8"), ext.isEmpty || nativeVideoContainers.contains(ext) else { return false }
        if platform == .douyin {
            return !lower.contains("playwm") && !DouyinURLParser.isStreamURLExpired(url) && DouyinURLParser.parse(url) == nil
        }
        return true
    }

    private static func fetchNativeWebPrefix(_ request: URLRequest) async throws -> (Data, HTTPURLResponse?) {
        let (bytes, response) = try await probeSession.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, [200, 206].contains(http.statusCode),
              isNativeVideoMIME(http) else { return (Data(), nil) }
        var prefix = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            prefix.append(byte)
            if prefix.count == nativeProbeByteCount { break }
        }
        return (prefix, http)
    }

    public static func probeDownloadOptions(
        for asset: AssetRecord,
        authStore: VideoAuthVaultStore = VideoAuthVaultStore(),
        managedBinDir: URL = VideoToolchainManager.defaultManagedBinDirectory(),
        stagingDir: URL = FileManager.default.temporaryDirectory
    ) async -> VideoDownloadProbeResult {
        let toolchain = VideoToolchainManager.probeToolchain(managedBinDir: managedBinDir)
        let watchURLStr = asset.richMetadata?.socialPost?.originalURL
            ?? asset.sourceURL
            ?? asset.richMetadata?.webPage?.canonicalURL
            ?? ""
        let parsedURL = URL(string: watchURLStr)
        let platform: VideoAuthPlatform? = {
            if let sp = asset.richMetadata?.socialPost?.platform {
                return VideoAuthPlatform.from(socialPlatform: sp)
            }
            return parsedURL.flatMap(VideoAuthPlatform.detect(from:))
        }()
        let accountStatus = platform.map { authStore.status(for: $0) }
        let title = asset.richMetadata?.socialPost?.articleTitle
            ?? (asset.title.isEmpty ? asset.fileName : asset.title)
        let duration = asset.durationSeconds ?? asset.richMetadata?.socialPost?.videoDurationSeconds

        switch platform {
        case .bilibili:
            return await probeBilibili(
                asset: asset,
                watchURLStr: watchURLStr,
                title: title,
                duration: duration,
                accountStatus: accountStatus,
                toolchain: toolchain,
                authStore: authStore
            )
        case .youtube:
            return await probeYouTube(
                watchURLStr: watchURLStr,
                title: title,
                duration: duration,
                accountStatus: accountStatus,
                toolchain: toolchain,
                authStore: authStore,
                managedBinDir: managedBinDir,
                stagingDir: stagingDir
            )
        case .douyin:
            #if os(macOS)
            let opt = VideoQualityOption(
                id: "douyin-best",
                label: "原画质（最佳）",
                detail: toolchain.ytDlpInstalled ? "直链 / yt-dlp" : "直链下载",
                height: 1080,
                container: "mp4",
                formatSelector: "best[ext=mp4]/best",
                requiresYtDlp: false,
                requiresFFmpeg: false,
                isAudioVideoMuxed: true
            )
            return VideoDownloadProbeResult(
                platform: .douyin,
                platformLabel: "抖音",
                watchURL: watchURLStr,
                title: title,
                durationSeconds: duration,
                accountStatus: accountStatus,
                toolchain: toolchain,
                options: [opt],
                recommendedOptionID: opt.id
            )
            #else
            return await probeNativeWebVideo(
                asset: asset, platform: .douyin, watchURL: watchURLStr, title: title,
                duration: duration, accountStatus: accountStatus, toolchain: toolchain, authStore: authStore
            )
            #endif
        case nil:
            #if os(macOS)
            let opt = VideoQualityOption(
                id: "generic-best",
                label: "最佳画质",
                detail: toolchain.ytDlpInstalled ? "自动解析 (yt-dlp)" : "直链下载",
                height: 1080,
                container: "mp4",
                formatSelector: "bestvideo+bestaudio/best",
                requiresYtDlp: false,
                requiresFFmpeg: false,
                isAudioVideoMuxed: true
            )
            return VideoDownloadProbeResult(
                platform: nil,
                platformLabel: asset.sourceDomain ?? "网页视频",
                watchURL: watchURLStr,
                title: title,
                durationSeconds: duration,
                accountStatus: nil,
                toolchain: toolchain,
                options: [opt],
                recommendedOptionID: opt.id
            )
            #else
            return await probeNativeWebVideo(
                asset: asset, platform: nil, watchURL: watchURLStr, title: title,
                duration: duration, accountStatus: nil, toolchain: toolchain, authStore: authStore
            )
            #endif
        }
    }

    private static func probeBilibili(
        asset: AssetRecord,
        watchURLStr: String,
        title: String,
        duration: Double?,
        accountStatus: VideoPlatformAccountStatus?,
        toolchain: VideoDownloadToolchainStatus,
        authStore: VideoAuthVaultStore
    ) async -> VideoDownloadProbeResult {
        #if os(macOS)
        var bvid = asset.richMetadata?.socialPost?.videoID
        var cid = asset.richMetadata?.socialPost?.videoCID
        var part: Int?
        if let url = URL(string: watchURLStr),
           case .bilibili(let parsedBV, _, _, let parsedPage, _) = VideoPlatformURLParser.parse(url) {
            part = parsedPage
            if bvid == nil { bvid = parsedBV }
        }

        let cookieHeader = authStore.cookieHeader(for: .bilibili, host: "api.bilibili.com")
        let isSignedIn = accountStatus?.signedIn == true
        let isVIP = accountStatus?.isVIP == true

        // Resolve CID if missing
        if let bv = bvid, isValidBilibiliVideoID(bv), (cid == nil || cid == 0),
           let viewURL = URL(string: "https://api.bilibili.com/x/web-interface/view?bvid=\(bv)") {
            var req = URLRequest(url: viewURL, timeoutInterval: 10)
            req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
            req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
            if let cookieHeader { req.setValue(cookieHeader, forHTTPHeaderField: "Cookie") }
            if let (data, _) = try? await probeSession.data(for: req),
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let dataObj = root["data"] as? [String: Any] {
                // `?p=N` must resolve that part's CID from `pages`; never fall back to part 1's top-level cid.
                cid = VideoPlatformResolver.bilibiliCID(in: dataObj, part: part)
            }
        }

        var options: [VideoQualityOption] = []
        if let bv = bvid, isValidBilibiliVideoID(bv), let resolvedCID = cid, resolvedCID > 0,
           let playURL = URL(string: "https://api.bilibili.com/x/player/playurl?bvid=\(bv)&cid=\(resolvedCID)&qn=127&fnval=4048&fourk=1") {
            var req = URLRequest(url: playURL, timeoutInterval: 10)
            req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
            req.setValue("https://www.bilibili.com/video/\(bv)", forHTTPHeaderField: "Referer")
            if let cookieHeader { req.setValue(cookieHeader, forHTTPHeaderField: "Cookie") }
            if let (data, resp) = try? await probeSession.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               (root["code"] as? Int) == 0,
               let dataObj = root["data"] as? [String: Any] {
                options = buildBilibiliQualityOptions(
                    playurlData: dataObj,
                    isSignedIn: isSignedIn,
                    isVIP: isVIP,
                    durationSeconds: duration
                )
            }
        }

        if options.isEmpty {
            options = [
                VideoQualityOption(
                    id: "bili-auto",
                    label: isSignedIn ? "1080P 高清（自动）" : "720P 清晰（游客）",
                    detail: "自动选择可用流",
                    height: isSignedIn ? 1080 : 720,
                    container: "mp4",
                    bilibiliQN: isSignedIn ? 80 : 64,
                    requiresLogin: false,
                    requiresVIP: false,
                    requiresYtDlp: false,
                    requiresFFmpeg: false,
                    isAudioVideoMuxed: true
                )
            ]
        }

        let recommended = options.first(where: { !$0.requiresLogin && !$0.requiresVIP && (!$0.requiresFFmpeg || toolchain.ffmpegInstalled) })?.id
            ?? options.first?.id
        let note: String? = !isSignedIn
            ? "未登录 B 站账号，1080P 及以上清晰度需登录后解锁。"
            : (!toolchain.ffmpegInstalled ? "高清 DASH 流合并需要 FFmpeg，可一键安装或使用 Homebrew 安装。" : nil)

        return VideoDownloadProbeResult(
            platform: .bilibili,
            platformLabel: "Bilibili",
            watchURL: watchURLStr,
            title: title,
            durationSeconds: duration,
            accountStatus: accountStatus,
            toolchain: toolchain,
            options: options,
            recommendedOptionID: recommended,
            note: note
        )
        #else
        let isSignedIn = accountStatus?.signedIn == true
        let options: [VideoQualityOption]
        if let video = await resolveBilibiliProgressiveVideo(asset: asset, watchURL: watchURLStr) {
            let wbiKeys = await VideoPlatformResolver.bilibiliWBIKeys()
            options = await probeBilibiliProgressiveOptions(
                bvid: video.bvid, cid: video.cid, isSignedIn: isSignedIn, wbiKeys: wbiKeys,
                cookieHeader: { authStore.cookieHeader(for: .bilibili, host: $0) },
                fetch: fetchProbeData
            )
        } else {
            options = []
        }
        let recommended = options.first(where: { !$0.requiresLogin })
        let note: String? = if recommended == nil {
            "该 B 站视频暂未提供可直接下载的 MP4，可在 Mac 下载后同步到此设备。"
        } else if !isSignedIn {
            "登录 B 站账号后可重新探测 1080P 高清画质。"
        } else {
            nil
        }
        return VideoDownloadProbeResult(
            platform: .bilibili, platformLabel: "Bilibili", watchURL: watchURLStr, title: title,
            durationSeconds: duration, accountStatus: accountStatus, toolchain: toolchain,
            options: options, recommendedOptionID: recommended?.id, note: note
        )
        #endif
    }

    private static func probeYouTube(
        watchURLStr: String,
        title: String,
        duration: Double?,
        accountStatus: VideoPlatformAccountStatus?,
        toolchain: VideoDownloadToolchainStatus,
        authStore: VideoAuthVaultStore,
        managedBinDir: URL,
        stagingDir: URL
    ) async -> VideoDownloadProbeResult {
        var options: [VideoQualityOption] = []

        #if os(macOS)
        if let ytDlpPath = toolchain.ytDlpPath, !watchURLStr.isEmpty {
            let ephemeralCookies = try? authStore.makeEphemeralCookieFile(for: .youtube, in: stagingDir)
            defer { ephemeralCookies?.cleanup() }
            if let rawData = await probeFormatsViaYtDlp(
                ytDlpPath: ytDlpPath,
                pageURL: watchURLStr,
                cookieFileURL: ephemeralCookies?.url,
                managedBinDir: managedBinDir
            ),
               let root = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any],
               let formats = root["formats"] as? [[String: Any]] {
                options = buildYouTubeQualityOptions(ytDlpFormats: formats)
            }
        }
        #endif

        if options.isEmpty,
           let parsedURL = URL(string: watchURLStr),
           case .youtube(let videoID, _) = VideoPlatformURLParser.parse(parsedURL) {
            #if os(macOS)
            if let innerTube = await VideoPlatformResolver.fetchYouTubeInnerTubePlayerPayload(videoID: videoID) {
                options = buildYouTubeInnerTubeQualityOptions(playerResponse: innerTube)
            }
            #else
            options = await VideoPlatformResolver.fetchNativeYouTubeQualityOptions(videoID: videoID)
            #endif
        }

        #if os(macOS)
        if options.isEmpty {
            options = [
                VideoQualityOption(
                    id: "yt-1080p",
                    label: "1080p",
                    detail: "高清（需 yt-dlp + FFmpeg）",
                    height: 1080,
                    codec: "H.264",
                    container: "mp4",
                    formatSelector: "bestvideo[height<=1080][vcodec^=avc]+bestaudio[ext=m4a]/bestvideo[height<=1080]+bestaudio/best[height<=1080]",
                    requiresYtDlp: true,
                    requiresFFmpeg: true,
                    isAudioVideoMuxed: false
                ),
                VideoQualityOption(
                    id: "yt-720p",
                    label: "720p",
                    detail: "标准画质（需 yt-dlp）",
                    height: 720,
                    codec: "H.264",
                    container: "mp4",
                    formatSelector: "best[height<=720][ext=mp4]/best[height<=720]",
                    requiresYtDlp: true,
                    requiresFFmpeg: false,
                    isAudioVideoMuxed: true
                )
            ]
        }

        let recommended = options.first(where: { (!$0.requiresYtDlp || toolchain.ytDlpInstalled) && (!$0.requiresFFmpeg || toolchain.ffmpegInstalled) })?.id
            ?? options.first?.id
        let note: String? = !toolchain.readyForHighRes
            ? "1080p / 4K 自适应高清流需要 yt-dlp 与 FFmpeg 工具链。"
            : nil
        #else
        let recommended = options.first?.id
        let note = options.isEmpty
            ? "该 YouTube 视频暂未提供可直接下载的 MP4，可在 Mac 下载后同步到此设备。"
            : nil
        #endif

        return VideoDownloadProbeResult(
            platform: .youtube,
            platformLabel: "YouTube",
            watchURL: watchURLStr,
            title: title,
            durationSeconds: duration,
            accountStatus: accountStatus,
            toolchain: toolchain,
            options: options,
            recommendedOptionID: recommended,
            note: note
        )
    }

    // MARK: - Option-Aware Download

    public static func downloadVideo(
        for asset: AssetRecord,
        option: VideoQualityOption?,
        to directory: URL,
        authStore: VideoAuthVaultStore = VideoAuthVaultStore(),
        managedBinDir: URL = VideoToolchainManager.defaultManagedBinDirectory(),
        stagingDir: URL = FileManager.default.temporaryDirectory
    ) async throws -> URL {
        let baseName = asset.richMetadata?.socialPost?.articleTitle ?? (asset.title.isEmpty ? "video" : asset.title)
        let watchURLStr = asset.richMetadata?.socialPost?.originalURL
            ?? asset.sourceURL
            ?? asset.richMetadata?.webPage?.canonicalURL
            ?? ""
        let platform: VideoAuthPlatform? = {
            if let sp = asset.richMetadata?.socialPost?.platform {
                return VideoAuthPlatform.from(socialPlatform: sp)
            }
            return URL(string: watchURLStr).flatMap(VideoAuthPlatform.detect(from:))
        }()

        // Fail explicitly rather than silently downgrading an explicit high-res choice to 360P/480P when toolchain is absent.
        #if os(macOS)
        if let option, option.height >= 1080 {
            if option.requiresYtDlp && VideoToolchainManager.findYtDlpBinary(managedBinDir: managedBinDir) == nil {
                throw VideoPlatformDownloadError.downloadFailed("下载 \(option.label) 需要 yt-dlp，请先在「设置 → 视频下载工具」完成安装。")
            }
            if option.requiresFFmpeg && VideoToolchainManager.findFFmpegBinary(managedBinDir: managedBinDir) == nil {
                throw VideoPlatformDownloadError.downloadFailed("下载并合并 \(option.label) 需要 FFmpeg，请先在「设置 → 视频下载工具」完成安装。")
            }
        }
        #else
        if let option {
            return try await downloadNativeOption(
                option, for: asset, platform: platform, watchURL: watchURLStr, to: directory, authStore: authStore
            )
        }
        #endif

        // 1. Bilibili DASH direct download + FFmpeg lossless mux
        #if os(macOS)
        if platform == .bilibili,
           let option,
           let vURLStr = option.directVideoURL, let vURL = URL(string: vURLStr),
           let ffmpegURL = VideoToolchainManager.findFFmpegBinary(managedBinDir: managedBinDir) {
            let cookieHeader = authStore.cookieHeader(for: .bilibili, host: vURL.host() ?? "bilivideo.com")
            let referer = watchURLStr.isEmpty ? "https://www.bilibili.com/" : watchURLStr
            if let aURLStr = option.directAudioURL, let aURL = URL(string: aURLStr) {
                let vTmp = directory.appending(path: "dash-v-\(UUID().uuidString).m4s")
                let aTmp = directory.appending(path: "dash-a-\(UUID().uuidString).m4s")
                defer {
                    try? FileManager.default.removeItem(at: vTmp)
                    try? FileManager.default.removeItem(at: aTmp)
                }
                async let vTask: Void = downloadBinary(from: vURL, to: vTmp, referer: referer, cookie: cookieHeader)
                async let aTask: Void = downloadBinary(from: aURL, to: aTmp, referer: referer, cookie: cookieHeader)
                try await vTask
                try await aTask

                let outURL = directory.appending(path: "muxed-\(UUID().uuidString).mp4")
                try await runFFmpegMux(ffmpegURL: ffmpegURL, videoPath: vTmp, audioPath: aTmp, outputPath: outURL)
                if FileManager.default.fileExists(atPath: outURL.path) {
                    return outURL
                }
            } else if !option.isAudioVideoMuxed {
                // Video-only Bilibili DASH track (silent video with no audio stream) -> remux cleanly to MP4
                let vTmp = directory.appending(path: "dash-v-\(UUID().uuidString).m4s")
                defer { try? FileManager.default.removeItem(at: vTmp) }
                try await downloadBinary(from: vURL, to: vTmp, referer: referer, cookie: cookieHeader)
                let outURL = directory.appending(path: "remuxed-\(UUID().uuidString).mp4")
                try await runFFmpegRemuxVideoOnly(ffmpegURL: ffmpegURL, videoPath: vTmp, outputPath: outURL)
                if FileManager.default.fileExists(atPath: outURL.path) {
                    return outURL
                }
            }
        }

        // 2. Managed / PATH `yt-dlp` with selected formatSelector + RAII ephemeral cookies + FFmpeg
        if let ytDlpURL = VideoToolchainManager.findYtDlpBinary(managedBinDir: managedBinDir),
           !watchURLStr.isEmpty,
           (option?.requiresYtDlp == true || option?.formatSelector != nil) {
            let ephemeralCookies = try? platform.flatMap { try authStore.makeEphemeralCookieFile(for: $0, in: stagingDir) }
            defer { ephemeralCookies?.cleanup() }
            if let file = try await downloadViaManagedYtDlp(
                ytDlpURL: ytDlpURL,
                ffmpegURL: VideoToolchainManager.findFFmpegBinary(managedBinDir: managedBinDir),
                jsRuntime: VideoToolchainManager.findJSRuntime(managedBinDir: managedBinDir),
                pageURL: watchURLStr,
                formatSelector: option?.formatSelector,
                cookieFileURL: ephemeralCookies?.url,
                to: directory
            ) {
                return file
            }
        }
        #endif

        #if os(macOS)
        // 3. Direct muxed stream URL on the chosen option
        if let directStr = option?.directVideoURL,
           let directURL = URL(string: directStr),
           option?.directAudioURL == nil {
            let referer = watchURLStr.isEmpty ? "https://www.bilibili.com/" : watchURLStr
            let cookie = platform.flatMap { authStore.cookieHeader(for: $0, host: directURL.host() ?? "") }
            let outURL = directory.appending(path: "direct-\(UUID().uuidString).mp4")
            try await downloadBinary(from: directURL, to: outURL, referer: referer, cookie: cookie)
            return outURL
        }
        #endif

        // 4. Native platform fallback via existing VideoPlatformResolver
        if let post = asset.richMetadata?.socialPost {
            return try await VideoPlatformResolver.downloadVideo(for: post, to: directory, baseName: baseName)
        }
        let directWebVideoURL = asset.richMetadata?.webPage?.attachments
            .first(where: { $0.kind == .video })
            .flatMap { URL(string: $0.url) }
        return try await VideoPlatformResolver.downloadGenericWebVideo(
            pageURL: watchURLStr,
            directStreamURL: directWebVideoURL,
            to: directory,
            baseName: baseName
        )
    }

    #if !os(macOS)
    private static func downloadNativeOption(
        _ option: VideoQualityOption, for asset: AssetRecord, platform: VideoAuthPlatform?, watchURL: String,
        to directory: URL, authStore: VideoAuthVaultStore
    ) async throws -> URL {
        guard option.isNativelyDownloadableAndPlayableOnIOS else {
            throw VideoPlatformDownloadError.downloadFailed("此画质无法在此设备直接下载，请选择支持的画质，或在 Mac 下载后同步。")
        }
        let isSignedIn = platform.map { authStore.status(for: $0).signedIn } ?? false
        if option.requiresLogin, !isSignedIn {
            throw VideoPlatformDownloadError.downloadFailed("请先登录视频平台账号，再重新探测可下载画质。")
        }

        var selected = option
        var referer = platform == .douyin ? DouyinURLParser.referer : watchURL
        if platform == .bilibili {
            guard let qn = option.bilibiliQN,
                  let video = await resolveBilibiliProgressiveVideo(asset: asset, watchURL: watchURL) else {
                try Task.checkCancellation()
                throw VideoPlatformDownloadError.metadataUnavailable("无法确认所选 B 站画质或视频分 P，请重新探测。")
            }
            let wbiKeys = await VideoPlatformResolver.bilibiliWBIKeys()
            guard let fresh = try await fetchBilibiliProgressiveOption(
                bvid: video.bvid, cid: video.cid, qn: qn, isSignedIn: isSignedIn, wbiKeys: wbiKeys,
                cookieHeader: { authStore.cookieHeader(for: .bilibili, host: $0) }, fetch: fetchProbeData
            ) else {
                throw VideoPlatformDownloadError.streamUnavailable("B 站暂未提供所选画质的 MP4，请重新探测可下载画质。")
            }
            selected = fresh
            referer = "https://www.bilibili.com/video/\(video.bvid)"
        }
        guard let rawURL = selected.directVideoURL, let url = URL(string: rawURL) else {
            throw VideoPlatformDownloadError.streamUnavailable("所选画质缺少可直接下载的视频链接，请重新探测。")
        }

        let ext = selected.container.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let container = nativeVideoContainers.contains(ext) ? ext : "mp4"
        let outURL = directory.appending(path: "direct-\(UUID().uuidString).\(container)")
        let request = nativeVideoRequest(
            url: url, platform: platform, referer: referer, userAgent: selected.directVideoUserAgent
        ) { platform, url in
            authStore.cookieHeader(for: platform, requestURL: url)
        }
        try await downloadNativeFile(request, to: outURL)
        return outURL
    }
    #endif

    static func nativeVideoRequest(
        url: URL, platform: VideoAuthPlatform?, referer: String, userAgent: String? = nil,
        cookieHeader: (VideoAuthPlatform, URL) -> String?
    ) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        request.setValue(userAgent ?? browserUA, forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let platform, platform != .bilibili, let url = request.url,
           let cookie = cookieHeader(platform, url), !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        return request
    }

    static func downloadNativeFile(
        _ request: URLRequest, to destination: URL,
        fetch: (URLRequest) async throws -> (URL, URLResponse) = { try await transferSession.download(for: $0) }
    ) async throws {
        try Task.checkCancellation()
        guard let url = request.url, VideoNetworkSafety.validatePublicURL(url) else {
            throw VideoPlatformDownloadError.downloadFailed("已拦截非公网或无效的视频流地址。")
        }

        let transfer: (URL, URLResponse)
        do {
            transfer = try await fetch(request)
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw VideoPlatformDownloadError.downloadFailed("视频传输失败，请检查网络连接后重试。")
        }
        let (temporaryURL, response) = transfer
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw VideoPlatformDownloadError.downloadFailed("视频服务器返回了无效响应。")
        }
        if [403, 410].contains(http.statusCode) {
            throw VideoPlatformDownloadError.downloadFailed("视频链接可能已过期，请重新探测后重试。")
        }
        if http.statusCode == 206 || http.value(forHTTPHeaderField: "Content-Range") != nil {
            throw VideoPlatformDownloadError.downloadFailed("服务器只返回了部分视频内容，请重新探测后重试。")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw VideoPlatformDownloadError.downloadFailed("视频服务器暂时无法提供下载，请重新探测后重试。")
        }
        // Empty or truncated bodies are reported first: a 204 carries no content type at all.
        // Read the size from the file system: URL resource values are cached per URL and can be stale.
        let byteCount = (try? FileManager.default.attributesOfItem(atPath: temporaryURL.path)[.size] as? NSNumber)?.intValue
        let expectedLength = nativeExpectedContentLength(http)
        guard http.statusCode != 204, http.statusCode != 205, let byteCount, byteCount > 0,
              expectedLength.map({ $0 == Int64(byteCount) }) != false else {
            throw VideoPlatformDownloadError.downloadFailed("服务器返回的视频为空或下载不完整，请重新探测后重试。")
        }
        guard isNativeVideoMIME(http), http.url?.absoluteString.lowercased().contains(".m3u8") != true else {
            throw VideoPlatformDownloadError.downloadFailed("远端未返回可直接播放的 MP4、MOV 或 M4V 文件。")
        }

        // Give AVFoundation the expected container extension while the file is still temporary.
        let validationURL = temporaryURL.deletingLastPathComponent()
            .appending(path: UUID().uuidString).appendingPathExtension(destination.pathExtension)
        defer { try? FileManager.default.removeItem(at: validationURL) }
        try FileManager.default.moveItem(at: temporaryURL, to: validationURL)
        let asset = AVURLAsset(url: validationURL)
        let isPlayable: Bool
        do {
            let playable = try await asset.load(.isPlayable)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            isPlayable = playable && !videoTracks.isEmpty
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw CancellationError() }
            throw VideoPlatformDownloadError.downloadFailed("下载的文件无法播放或没有视频轨道，请重新探测后重试。")
        }
        try Task.checkCancellation()
        guard isPlayable else {
            throw VideoPlatformDownloadError.downloadFailed("下载的文件无法播放或没有视频轨道，请重新探测后重试。")
        }
        try DriveFiles.installDownloadedFile(validationURL, at: destination)
    }

    private static func nativeExpectedContentLength(_ response: HTTPURLResponse) -> Int64? {
        if let header = response.value(forHTTPHeaderField: "Content-Length"), let length = Int64(header), length >= 0 {
            return length
        }
        return response.expectedContentLength > 0 ? response.expectedContentLength : nil
    }

    private static func isNativeVideoMIME(_ response: HTTPURLResponse) -> Bool {
        // A missing or generic binary MIME type still requires byte-level validation.
        let progressiveMIMEs: Set<String> = [
            "video/mp4", "application/mp4", "video/quicktime", "video/x-m4v",
            "application/octet-stream", "binary/octet-stream"
        ]
        return response.mimeType.map { progressiveMIMEs.contains($0.lowercased()) } ?? true
    }

    #if os(macOS)
    private static func downloadBinary(from url: URL, to dest: URL, referer: String, cookie: String?) async throws {
        guard VideoNetworkSafety.validatePublicURL(url) else {
            throw VideoPlatformDownloadError.downloadFailed("已拦截非公网或无效的视频流地址。")
        }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        if let cookie, !cookie.isEmpty {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        let (tmpURL, resp) = try await transferSession.download(for: req)
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw VideoPlatformDownloadError.downloadFailed("远端流服务器返回非 200 状态。")
        }
        guard isAllowedVideoStreamContentType(http.value(forHTTPHeaderField: "Content-Type")) else {
            throw VideoPlatformDownloadError.downloadFailed("远端返回了非视频内容（可能是防盗链或错误页），已中止保存。")
        }
        try DriveFiles.installDownloadedFile(tmpURL, at: dest)
    }

    private static func runFFmpegMux(ffmpegURL: URL, videoPath: URL, audioPath: URL, outputPath: URL) async throws {
        let result = try await runProcess(ffmpegURL, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-i", videoPath.path, "-i", audioPath.path,
            "-c", "copy", "-movflags", "+faststart", outputPath.path
        ], captureErrors: true)
        guard result.status == 0 else {
            throw VideoPlatformDownloadError.downloadFailed(result.outputText.isEmpty ? "FFmpeg 合并失败" : result.outputText)
        }
    }

    private static func runFFmpegRemuxVideoOnly(ffmpegURL: URL, videoPath: URL, outputPath: URL) async throws {
        let result = try await runProcess(ffmpegURL, arguments: [
            "-y", "-hide_banner", "-loglevel", "error",
            "-i", videoPath.path,
            "-c", "copy", "-movflags", "+faststart", outputPath.path
        ], captureErrors: true)
        guard result.status == 0 else {
            throw VideoPlatformDownloadError.downloadFailed(result.outputText.isEmpty ? "FFmpeg 封装无音轨视频失败" : result.outputText)
        }
    }

    private static func probeFormatsViaYtDlp(
        ytDlpPath: String,
        pageURL: String,
        cookieFileURL: URL?,
        managedBinDir: URL
    ) async -> Data? {
        guard let parsed = URL(string: pageURL), VideoNetworkSafety.isAllowedPublicURL(parsed) else {
            return nil
        }
        var args = ["-J", "--no-playlist", "--no-warnings"]
        if let js = VideoToolchainManager.findJSRuntime(managedBinDir: managedBinDir) {
            args += ["--js-runtimes", "\(js.kind):\(js.url.path)"]
        }
        if let cookieFileURL { args += ["--cookies", cookieFileURL.path] }
        args += ["--", pageURL]
        guard let result = try? await runProcess(
            URL(fileURLWithPath: ytDlpPath), arguments: args, timeout: .seconds(15)
        ), result.status == 0 else {
            return nil
        }
        return result.output
    }

    private static func downloadViaManagedYtDlp(
        ytDlpURL: URL,
        ffmpegURL: URL?,
        jsRuntime: (kind: String, url: URL)?,
        pageURL: String,
        formatSelector: String?,
        cookieFileURL: URL?,
        to directory: URL
    ) async throws -> URL? {
        guard let parsed = URL(string: pageURL), VideoNetworkSafety.isAllowedPublicURL(parsed) else {
            throw VideoPlatformDownloadError.downloadFailed("已拦截非公网或无效的视频页面链接。")
        }
        let stem = "charkle-dl-\(UUID().uuidString)"
        let outTemplate = directory.appending(path: "\(stem).%(ext)s").path
        var args = ["--no-playlist", "--no-warnings", "--merge-output-format", "mp4", "-o", outTemplate]
        if let selector = formatSelector, !selector.isEmpty {
            guard isSafeYtDlpFormatSelector(selector) else {
                throw VideoPlatformDownloadError.downloadFailed("视频格式选择器包含不安全字符，已拒绝执行。")
            }
            args += ["-f", selector]
        }
        if let ffmpegURL { args += ["--ffmpeg-location", ffmpegURL.deletingLastPathComponent().path] }
        if let jsRuntime { args += ["--js-runtimes", "\(jsRuntime.kind):\(jsRuntime.url.path)"] }
        if let cookieFileURL { args += ["--cookies", cookieFileURL.path] }
        args += ["--", pageURL]
        let result = try await runProcess(ytDlpURL, arguments: args, captureErrors: true)
        guard result.status == 0 else {
            if !result.outputText.isEmpty { throw VideoPlatformDownloadError.downloadFailed(result.outputText) }
            return nil
        }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return files.first { $0.lastPathComponent.hasPrefix(stem) && !$0.pathExtension.lowercased().hasPrefix("part") }
    }

    private struct ProcessResult {
        let status: Int32
        let output: Data

        var outputText: String { String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    @concurrent
    private static func runProcess(
        _ executable: URL, arguments: [String], captureErrors: Bool = false, timeout: Duration? = nil
    ) async throws -> ProcessResult {
        let url = FileManager.default.temporaryDirectory.appending(path: "charkle-video-\(UUID().uuidString).log")
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try FileHandle(forUpdating: url)
        defer { try? output.close() }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        // A seekable file lets the child finish even when its output exceeds a pipe buffer.
        process.standardOutput = captureErrors ? FileHandle.nullDevice : output
        process.standardError = captureErrors ? output : FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        defer {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }
        let deadline = timeout.map { ContinuousClock.now.advanced(by: $0) }
        while process.isRunning {
            if let deadline, ContinuousClock.now >= deadline { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        if captureErrors {
            let length = try output.seekToEnd()
            try output.seek(toOffset: length > 64 * 1024 ? length - 64 * 1024 : 0)
        } else {
            try output.seek(toOffset: 0)
        }
        let data = try output.readToEnd() ?? Data()
        return ProcessResult(status: process.terminationStatus, output: data)
    }
    #endif
}
