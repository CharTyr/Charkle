import Foundation

public enum MediaKind: String, Codable, CaseIterable, Hashable, Sendable {
    case image
    case animatedImage
    case video
    case webBookmark
    case document
    case designFile
    case audio
    case model3D

    public var localizedLabel: String {
        switch self {
        case .image: "图片"
        case .animatedImage: "动图"
        case .video: "视频"
        case .webBookmark: "网页"
        case .document: "文档"
        case .designFile: "设计文件"
        case .audio: "音频"
        case .model3D: "3D 模型"
        }
    }

    public static func detect(fileExtension ext: String, mimeType: String? = nil) -> MediaKind {
        let lower = ext.lowercased()
        switch lower {
        case "gif", "apng":
            return .animatedImage
        case "jpg", "jpeg", "png", "heic", "heif", "webp", "tiff", "tif", "bmp", "avif", "jxl":
            return .image
        case "mp4", "mov", "m4v", "webm", "mkv", "avi":
            return .video
        case "pdf", "md", "markdown", "txt", "rtf",
             "doc", "docx", "docm", "wps", "et", "dps",
             "xlsx", "xls", "xlsm", "xlsb", "pptx", "ppt", "pptm", "pps", "ppsx",
             "odt", "ods", "odp", "epub", "ofd",
             "key", "pages", "numbers",
             "json", "yaml", "yml", "toml", "csv", "tsv", "log", "xml", "ini":
            return .document
        case "svg", "psd", "psb", "sketch", "fig", "ai", "eps", "xd", "afdesign", "afphoto":
            return .designFile
        case "mp3", "wav", "m4a", "aac", "flac", "ogg", "aiff", "aif", "opus", "caf", "alac", "wma", "m4b", "mid", "midi":
            return .audio
        case "usdz", "usda", "usdc", "obj", "stl", "scn", "dae", "gltf", "glb", "fbx", "ply", "3ds", "blend":
            return .model3D
        case "webloc", "url":
            return .webBookmark
        default:
            if let mime = mimeType?.lowercased() {
                if mime.hasPrefix("image/gif") { return .animatedImage }
                if mime.hasPrefix("image/svg") { return .designFile }
                if mime.hasPrefix("image/") { return .image }
                if mime.hasPrefix("video/") { return .video }
                if mime.hasPrefix("audio/") { return .audio }
                if mime.hasPrefix("model/") { return .model3D }
                if mime == "application/pdf"
                    || mime.hasPrefix("text/")
                    || mime.contains("officedocument")
                    || mime.contains("msword")
                    || mime.contains("ms-excel")
                    || mime.contains("ms-powerpoint")
                    || mime.contains("opendocument")
                    || mime == "application/epub+zip" {
                    return .document
                }
            }
            return .document
        }
    }
}

public enum SocialPlatform: Codable, CaseIterable, Hashable, Sendable {
    case x
    case threads
    case bluesky
    case xiaohongshu
    case pixiv
    case instagram
    case youtube
    case bilibili
    case douyin
    case unknown(String)

    public static let allCases: [SocialPlatform] = [
        .x, .threads, .bluesky, .xiaohongshu, .pixiv, .instagram, .youtube, .bilibili, .douyin
    ]

    public var rawValue: String {
        switch self {
        case .x: "x"
        case .threads: "threads"
        case .bluesky: "bluesky"
        case .xiaohongshu: "xiaohongshu"
        case .pixiv: "pixiv"
        case .instagram: "instagram"
        case .youtube: "youtube"
        case .bilibili: "bilibili"
        case .douyin: "douyin"
        case .unknown(let raw): raw
        }
    }

    public init?(rawValue: String) {
        switch rawValue {
        case "x": self = .x
        case "threads": self = .threads
        case "bluesky": self = .bluesky
        case "xiaohongshu": self = .xiaohongshu
        case "pixiv": self = .pixiv
        case "instagram": self = .instagram
        case "youtube": self = .youtube
        case "bilibili": self = .bilibili
        case "douyin": self = .douyin
        default: return nil
        }
    }

    /// Losslessly decodes any platform wire identifier, preserving unrecognized future platforms verbatim.
    public init(losslessRawValue raw: String) {
        if let known = Self(rawValue: raw) {
            self = known
        } else {
            self = .unknown(raw)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = Self(losslessRawValue: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// Horizontal 16:9 video platforms (YouTube / Bilibili).
    /// Kept separate from `prefersZeroDownloadVideoBookmark` so Douyin preserves 3:4 vertical cards & photo-notes.
    public var isVideoPlatform: Bool {
        self == .youtube || self == .bilibili
    }

    /// Platforms whose video bookmarks should store cover + metadata + streaming playback only (no eager MP4 download).
    public var prefersZeroDownloadVideoBookmark: Bool {
        self == .youtube || self == .bilibili || self == .douyin
    }

    /// Vertical 3:4 feed card platforms (`900x1440`, ratio `0.625`).
    public var isVerticalFeedPlatform: Bool {
        self == .xiaohongshu || self == .douyin
    }

    public var displayName: String {
        switch self {
        case .x: return "X"
        case .threads: return "Threads"
        case .bluesky: return "Bluesky"
        case .xiaohongshu: return "小红书"
        case .pixiv: return "Pixiv"
        case .instagram: return "Instagram"
        case .youtube: return "YouTube"
        case .bilibili: return "B站"
        case .douyin: return "抖音"
        case .unknown(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "社媒" : trimmed
        }
    }

    public var postNoun: String {
        switch self {
        case .x: "推文"
        case .xiaohongshu: "笔记"
        case .pixiv, .douyin: "作品"
        case .youtube, .bilibili: "视频"
        case .threads, .bluesky, .instagram, .unknown: "贴文"
        }
    }

    public var postTypeLabel: String {
        "\(displayName) \(postNoun)"
    }

    public var openActionLabel: String {
        switch self {
        case .x: "在 X 打开"
        case .threads: "在 Threads 打开"
        case .bluesky: "在 Bluesky 打开"
        case .xiaohongshu: "在小红书打开"
        case .pixiv: "在 Pixiv 打开"
        case .instagram: "在 Instagram 打开"
        case .youtube: "在 YouTube 打开"
        case .bilibili: "在 B 站打开"
        case .douyin: "在抖音打开"
        case .unknown: "打开原链接"
        }
    }
}

public struct GitHubRepoMetadata: Codable, Hashable, Sendable {
    public var owner: String
    public var repo: String
    public var fullName: String
    public var ownerAvatarURL: String?
    public var description: String?
    public var stars: Int
    public var forks: Int
    public var watchers: Int?
    public var language: String?
    public var licenseName: String?
    public var topics: [String]
    public var defaultBranch: String
    public var homepageURL: String?
    public var openGraphImageURL: String?
    public var readmeMarkdown: String?
    public var fetchedAt: Date

    public init(
        owner: String,
        repo: String,
        fullName: String? = nil,
        ownerAvatarURL: String? = nil,
        description: String? = nil,
        stars: Int = 0,
        forks: Int = 0,
        watchers: Int? = nil,
        language: String? = nil,
        licenseName: String? = nil,
        topics: [String] = [],
        defaultBranch: String = "main",
        homepageURL: String? = nil,
        openGraphImageURL: String? = nil,
        readmeMarkdown: String? = nil,
        fetchedAt: Date = Date()
    ) {
        self.owner = owner
        self.repo = repo
        self.fullName = fullName ?? "\(owner)/\(repo)"
        self.ownerAvatarURL = ownerAvatarURL
        self.description = description
        self.stars = stars
        self.forks = forks
        self.watchers = watchers
        self.language = language
        self.licenseName = licenseName
        self.topics = topics
        self.defaultBranch = defaultBranch
        self.homepageURL = homepageURL
        self.openGraphImageURL = openGraphImageURL ?? "https://opengraph.githubassets.com/1/\(owner)/\(repo)"
        self.readmeMarkdown = readmeMarkdown
        self.fetchedAt = fetchedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let owner = try c.decode(String.self, forKey: .owner)
        let repo = try c.decode(String.self, forKey: .repo)
        self.owner = owner
        self.repo = repo
        self.fullName = try c.decodeIfPresent(String.self, forKey: .fullName) ?? "\(owner)/\(repo)"
        self.ownerAvatarURL = try c.decodeIfPresent(String.self, forKey: .ownerAvatarURL)
        self.description = try c.decodeIfPresent(String.self, forKey: .description)
        self.stars = try c.decodeIfPresent(Int.self, forKey: .stars) ?? 0
        self.forks = try c.decodeIfPresent(Int.self, forKey: .forks) ?? 0
        self.watchers = try c.decodeIfPresent(Int.self, forKey: .watchers)
        self.language = try c.decodeIfPresent(String.self, forKey: .language)
        self.licenseName = try c.decodeIfPresent(String.self, forKey: .licenseName)
        self.topics = try c.decodeIfPresent([String].self, forKey: .topics) ?? []
        self.defaultBranch = try c.decodeIfPresent(String.self, forKey: .defaultBranch) ?? "main"
        self.homepageURL = try c.decodeIfPresent(String.self, forKey: .homepageURL)
        self.openGraphImageURL = try c.decodeIfPresent(String.self, forKey: .openGraphImageURL)
        self.readmeMarkdown = try c.decodeIfPresent(String.self, forKey: .readmeMarkdown)
        self.fetchedAt = try c.decodeIfPresent(Date.self, forKey: .fetchedAt) ?? Date()
    }
}

public struct SocialMediaAttachment: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case photo
        case video
        case gif

        public var localizedLabel: String {
            switch self {
            case .photo: "图片"
            case .video: "视频"
            case .gif: "动图"
            }
        }
    }

    public let id: String
    public let kind: Kind
    public let url: String
    public let thumbnailURL: String?

    public init(id: String? = nil, kind: Kind, url: String, thumbnailURL: String? = nil) {
        self.id = id ?? "\(kind.rawValue):\(url)"
        self.kind = kind
        self.url = url
        self.thumbnailURL = thumbnailURL
    }
}

public struct SocialPostMetadata: Codable, Hashable, Sendable {
    public var platform: SocialPlatform
    public var authorName: String
    public var authorHandle: String
    public var authorAvatarURL: String?
    public var publishedAtText: String?
    public var bodyText: String
    public var quotedAuthor: String?
    public var quotedText: String?
    public var articleTitle: String?
    public var mediaURLs: [String]
    public var mediaThumbnailURLs: [String]
    public var attachments: [SocialMediaAttachment]
    public var hasVideo: Bool
    public var videoURL: String?
    public var replyCount: Int?
    public var repostCount: Int?
    public var likeCount: Int?
    public var viewCount: Int?
    public var originalURL: String
    public var mediaFetchFailed: Bool
    /// Optional video platform metadata (YouTube / Bilibili) — parsed on default bookmark without downloading the video.
    public var videoDurationSeconds: Double?
    public var videoSummary: String?
    public var videoOutline: [String]
    public var videoID: String?
    public var videoCID: Int64?

    public init(
        platform: SocialPlatform,
        authorName: String,
        authorHandle: String,
        authorAvatarURL: String? = nil,
        publishedAtText: String? = nil,
        bodyText: String,
        quotedAuthor: String? = nil,
        quotedText: String? = nil,
        articleTitle: String? = nil,
        mediaURLs: [String] = [],
        mediaThumbnailURLs: [String] = [],
        attachments: [SocialMediaAttachment] = [],
        hasVideo: Bool = false,
        videoURL: String? = nil,
        replyCount: Int? = nil,
        repostCount: Int? = nil,
        likeCount: Int? = nil,
        viewCount: Int? = nil,
        originalURL: String,
        mediaFetchFailed: Bool = false,
        videoDurationSeconds: Double? = nil,
        videoSummary: String? = nil,
        videoOutline: [String] = [],
        videoID: String? = nil,
        videoCID: Int64? = nil
    ) {
        self.platform = platform
        self.authorName = authorName
        self.authorHandle = authorHandle
        self.authorAvatarURL = authorAvatarURL
        self.publishedAtText = publishedAtText
        self.bodyText = bodyText
        self.quotedAuthor = quotedAuthor
        self.quotedText = quotedText
        self.articleTitle = articleTitle
        self.mediaURLs = mediaURLs
        self.mediaThumbnailURLs = mediaThumbnailURLs
        self.attachments = attachments
        self.hasVideo = hasVideo
        self.videoURL = videoURL
        self.replyCount = replyCount
        self.repostCount = repostCount
        self.likeCount = likeCount
        self.viewCount = viewCount
        self.originalURL = originalURL
        self.mediaFetchFailed = mediaFetchFailed
        self.videoDurationSeconds = videoDurationSeconds
        self.videoSummary = videoSummary
        self.videoOutline = videoOutline
        self.videoID = videoID
        self.videoCID = videoCID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.platform = try c.decode(SocialPlatform.self, forKey: .platform)
        self.authorName = try c.decode(String.self, forKey: .authorName)
        self.authorHandle = try c.decode(String.self, forKey: .authorHandle)
        self.authorAvatarURL = try c.decodeIfPresent(String.self, forKey: .authorAvatarURL)
        self.publishedAtText = try c.decodeIfPresent(String.self, forKey: .publishedAtText)
        self.bodyText = try c.decode(String.self, forKey: .bodyText)
        self.quotedAuthor = try c.decodeIfPresent(String.self, forKey: .quotedAuthor)
        self.quotedText = try c.decodeIfPresent(String.self, forKey: .quotedText)
        self.articleTitle = try c.decodeIfPresent(String.self, forKey: .articleTitle)
        self.mediaURLs = try c.decodeIfPresent([String].self, forKey: .mediaURLs) ?? []
        self.mediaThumbnailURLs = try c.decodeIfPresent([String].self, forKey: .mediaThumbnailURLs) ?? []
        self.attachments = try c.decodeIfPresent([SocialMediaAttachment].self, forKey: .attachments) ?? []
        self.hasVideo = try c.decodeIfPresent(Bool.self, forKey: .hasVideo) ?? false
        self.videoURL = try c.decodeIfPresent(String.self, forKey: .videoURL)
        self.replyCount = try c.decodeIfPresent(Int.self, forKey: .replyCount)
        self.repostCount = try c.decodeIfPresent(Int.self, forKey: .repostCount)
        self.likeCount = try c.decodeIfPresent(Int.self, forKey: .likeCount)
        self.viewCount = try c.decodeIfPresent(Int.self, forKey: .viewCount)
        self.originalURL = try c.decode(String.self, forKey: .originalURL)
        self.mediaFetchFailed = try c.decodeIfPresent(Bool.self, forKey: .mediaFetchFailed) ?? false
        self.videoDurationSeconds = try c.decodeIfPresent(Double.self, forKey: .videoDurationSeconds)
        self.videoSummary = try c.decodeIfPresent(String.self, forKey: .videoSummary)
        self.videoOutline = try c.decodeIfPresent([String].self, forKey: .videoOutline) ?? []
        self.videoID = try c.decodeIfPresent(String.self, forKey: .videoID)
        self.videoCID = try c.decodeIfPresent(Int64.self, forKey: .videoCID)
    }

    /// True when this post uses the zero-download inline streaming video flow (YouTube, Bilibili, or Douyin videos).
    /// Douyin photo-notes (`hasVideo == false`) return `false` and use the multi-image gallery & extraction flow.
    public var isZeroDownloadVideoBookmark: Bool {
        platform.isVideoPlatform || (platform == .douyin && hasVideo)
    }

    /// Sanitized author display name (hides internal Douyin `sec_uid` tokens such as `MS4wLjAB...`).
    public var displayAuthorName: String {
        let trimmed = authorName.trimmingCharacters(in: .whitespacesAndNewlines)
        if platform == .douyin {
            if trimmed.isEmpty || trimmed.hasPrefix("MS4wLjAB") {
                return "抖音用户"
            }
            return trimmed
        }
        return trimmed.isEmpty ? platform.displayName : trimmed
    }

    /// Displayable handle subtitle (omits internal Xiaohongshu hex IDs, Douyin `sec_uid`/numeric UIDs, and redundant video IDs).
    public var displayHandleLine: String? {
        let trimmed = authorHandle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if platform == .xiaohongshu {
            let isInternalHex = trimmed.count == 24 && trimmed.allSatisfy(\.isHexDigit)
            if isInternalHex || trimmed.lowercased() == "xiaohongshu" || trimmed == authorName {
                return nil
            }
            return "小红书号 \(trimmed)"
        }
        if platform == .douyin {
            let lower = trimmed.lowercased()
            let isNumericUID = trimmed.count >= 12 && trimmed.allSatisfy { $0.isASCII && $0.isNumber }
            let isSecUID = trimmed.hasPrefix("MS4wLjAB")
            if isSecUID || isNumericUID || lower == "douyin" || trimmed == authorName || trimmed == displayAuthorName {
                return nil
            }
            return "抖音号 \(trimmed)"
        }
        if platform == .bilibili {
            if trimmed.lowercased() == "bilibili" || trimmed == authorName { return nil }
            return trimmed.hasPrefix("UP") ? trimmed : "UP 主 · \(trimmed)"
        }
        if platform == .youtube {
            if trimmed.lowercased() == "youtube" || trimmed == authorName { return nil }
            return trimmed.hasPrefix("@") ? trimmed : trimmed
        }
        if case .unknown = platform {
            if trimmed == authorName { return nil }
            return trimmed.hasPrefix("@") ? trimmed : "@\(trimmed)"
        }
        return "@\(trimmed)"
    }

    public var formattedVideoDuration: String? {
        guard let seconds = videoDurationSeconds, seconds.isFinite, seconds > 0 else { return nil }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    public var hasVideoSummaryContent: Bool {
        let hasText = !(videoSummary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return hasText || !videoOutline.isEmpty
    }

    /// Unified typed attachment list across both newly saved posts and legacy saved social posts.
    public var effectiveAttachments: [SocialMediaAttachment] {
        if !attachments.isEmpty { return attachments }
        var items: [SocialMediaAttachment] = []
        var seen = Set<String>()
        if let vURL = videoURL, !vURL.isEmpty, seen.insert(vURL).inserted {
            let thumb = mediaThumbnailURLs.first
            items.append(SocialMediaAttachment(kind: .video, url: vURL, thumbnailURL: thumb))
        }
        for (idx, urlStr) in mediaURLs.enumerated() where seen.insert(urlStr).inserted {
            let lower = urlStr.lowercased()
            let isVid = lower.contains(".mp4")
                || lower.contains(".m3u8")
                || lower.contains("/ext_tw_video/")
                || lower.contains("/amplify_video/")
                || lower.contains("video.twimg.com")
                || lower.contains("douyinvod.com")
                || lower.contains("/aweme/v1/play")
            let thumb = idx < mediaThumbnailURLs.count ? mediaThumbnailURLs[idx] : nil
            items.append(SocialMediaAttachment(kind: isVid ? .video : .photo, url: urlStr, thumbnailURL: thumb))
        }
        return items
    }
}

public struct PhotoExifMetadata: Codable, Hashable, Sendable {
    public var cameraMake: String?
    public var cameraModel: String?
    public var lensModel: String?
    public var capturedAt: String?
    public var exposureTime: String?
    public var fNumber: Double?
    public var iso: Int?
    public var focalLengthMM: Double?
    public var focalLength35mm: Int?
    public var exposureBiasEV: Double?
    public var meteringMode: String?
    public var flashFired: Bool?
    public var whiteBalance: String?
    public var colorProfile: String?
    public var bitDepth: Int?
    public var dpiWidth: Int?
    public var software: String?
    public var artist: String?
    public var copyright: String?
    public var latitude: Double?
    public var longitude: Double?
    public var altitudeMeters: Double?

    public init(
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        lensModel: String? = nil,
        capturedAt: String? = nil,
        exposureTime: String? = nil,
        fNumber: Double? = nil,
        iso: Int? = nil,
        focalLengthMM: Double? = nil,
        focalLength35mm: Int? = nil,
        exposureBiasEV: Double? = nil,
        meteringMode: String? = nil,
        flashFired: Bool? = nil,
        whiteBalance: String? = nil,
        colorProfile: String? = nil,
        bitDepth: Int? = nil,
        dpiWidth: Int? = nil,
        software: String? = nil,
        artist: String? = nil,
        copyright: String? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        altitudeMeters: Double? = nil
    ) {
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.lensModel = lensModel
        self.capturedAt = capturedAt
        self.exposureTime = exposureTime
        self.fNumber = fNumber
        self.iso = iso
        self.focalLengthMM = focalLengthMM
        self.focalLength35mm = focalLength35mm
        self.exposureBiasEV = exposureBiasEV
        self.meteringMode = meteringMode
        self.flashFired = flashFired
        self.whiteBalance = whiteBalance
        self.colorProfile = colorProfile
        self.bitDepth = bitDepth
        self.dpiWidth = dpiWidth
        self.software = software
        self.artist = artist
        self.copyright = copyright
        self.latitude = latitude
        self.longitude = longitude
        self.altitudeMeters = altitudeMeters
    }

    public var cameraDisplayName: String? {
        let make = cameraMake?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let model = cameraModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if make.isEmpty && model.isEmpty { return nil }
        if model.isEmpty { return make }
        if make.isEmpty { return model }
        if model.lowercased().hasPrefix(make.lowercased()) {
            return model
        }
        return "\(make) \(model)"
    }

    public var formattedAperture: String? {
        guard let fNumber, fNumber.isFinite, fNumber > 0, fNumber < 10_000 else { return nil }
        let rounded = (fNumber * 10).rounded() / 10
        if abs(rounded - rounded.rounded()) < 0.01 {
            return "f/\(Int(rounded.rounded()))"
        }
        return String(format: "f/%.1f", rounded)
    }

    public var formattedFocalLength: String? {
        guard let focalLengthMM, focalLengthMM.isFinite, focalLengthMM > 0, focalLengthMM < 1_000_000 else { return nil }
        let base: String
        if abs(focalLengthMM - focalLengthMM.rounded()) < 0.05 {
            base = "\(Int(focalLengthMM.rounded()))mm"
        } else {
            base = String(format: "%.1fmm", focalLengthMM)
        }
        if let eq = focalLength35mm, eq > 0, abs(Double(eq) - focalLengthMM) >= 1.5 {
            return "\(base)（等效 \(eq)mm）"
        }
        return base
    }

    public var exposureSummary: String? {
        var parts: [String] = []
        if let focal = focalLengthMM, focal.isFinite, focal > 0, focal < 1_000_000 {
            if abs(focal - focal.rounded()) < 0.05 {
                parts.append("\(Int(focal.rounded()))mm")
            } else {
                parts.append(String(format: "%.1fmm", focal))
            }
        }
        if let aperture = formattedAperture { parts.append(aperture) }
        if let exposureTime, !exposureTime.isEmpty { parts.append(exposureTime) }
        if let iso, iso > 0 { parts.append("ISO \(iso)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public var hasMeaningfulCameraExif: Bool {
        cameraDisplayName != nil || lensModel != nil || capturedAt != nil || exposureTime != nil
            || fNumber != nil || iso != nil || focalLengthMM != nil || latitude != nil
            || software != nil || artist != nil || copyright != nil
    }

    public var isEmpty: Bool {
        !hasMeaningfulCameraExif && colorProfile == nil && bitDepth == nil && dpiWidth == nil
    }
}

public struct AIGenerationMetadata: Codable, Hashable, Sendable {
    public var generator: String?
    public var prompt: String?
    public var negativePrompt: String?
    public var modelName: String?
    public var modelHash: String?
    public var sampler: String?
    public var scheduler: String?
    public var steps: Int?
    public var cfgScale: Double?
    public var seed: String?
    public var sizeText: String?
    public var clipSkip: Int?
    public var loras: [String]
    public var extraParameters: [String: String]
    public var rawParameters: String?

    public init(
        generator: String? = nil,
        prompt: String? = nil,
        negativePrompt: String? = nil,
        modelName: String? = nil,
        modelHash: String? = nil,
        sampler: String? = nil,
        scheduler: String? = nil,
        steps: Int? = nil,
        cfgScale: Double? = nil,
        seed: String? = nil,
        sizeText: String? = nil,
        clipSkip: Int? = nil,
        loras: [String] = [],
        extraParameters: [String: String] = [:],
        rawParameters: String? = nil
    ) {
        self.generator = generator
        self.prompt = prompt
        self.negativePrompt = negativePrompt
        self.modelName = modelName
        self.modelHash = modelHash
        self.sampler = sampler
        self.scheduler = scheduler
        self.steps = steps
        self.cfgScale = cfgScale
        self.seed = seed
        self.sizeText = sizeText
        self.clipSkip = clipSkip
        self.loras = loras
        self.extraParameters = extraParameters
        self.rawParameters = rawParameters
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.generator = try c.decodeIfPresent(String.self, forKey: .generator)
        self.prompt = try c.decodeIfPresent(String.self, forKey: .prompt)
        self.negativePrompt = try c.decodeIfPresent(String.self, forKey: .negativePrompt)
        self.modelName = try c.decodeIfPresent(String.self, forKey: .modelName)
        self.modelHash = try c.decodeIfPresent(String.self, forKey: .modelHash)
        self.sampler = try c.decodeIfPresent(String.self, forKey: .sampler)
        self.scheduler = try c.decodeIfPresent(String.self, forKey: .scheduler)
        self.steps = try c.decodeIfPresent(Int.self, forKey: .steps)
        self.cfgScale = try c.decodeIfPresent(Double.self, forKey: .cfgScale)
        self.seed = try c.decodeIfPresent(String.self, forKey: .seed)
        self.sizeText = try c.decodeIfPresent(String.self, forKey: .sizeText)
        self.clipSkip = try c.decodeIfPresent(Int.self, forKey: .clipSkip)
        self.loras = try c.decodeIfPresent([String].self, forKey: .loras) ?? []
        self.extraParameters = try c.decodeIfPresent([String: String].self, forKey: .extraParameters) ?? [:]
        self.rawParameters = try c.decodeIfPresent(String.self, forKey: .rawParameters)
    }

    public var isEmpty: Bool {
        let hasPrompt = !(prompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasNeg = !(negativePrompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasRaw = !(rawParameters?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return !hasPrompt && !hasNeg && modelName == nil && sampler == nil && steps == nil && seed == nil && !hasRaw
    }
}

private final class ImmutableMetadataBox<Value: Hashable & Sendable>: Hashable, Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }

    static func == (lhs: ImmutableMetadataBox<Value>, rhs: ImmutableMetadataBox<Value>) -> Bool {
        if lhs === rhs { return true }
        return lhs.value == rhs.value
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(value)
    }
}

public struct WebPageRichMetadata: Codable, Hashable, Sendable {
    public var siteName: String?
    public var authorName: String?
    public var publishedAtText: String?
    public var summary: String?
    public var attachments: [SocialMediaAttachment]
    public var hasVideo: Bool
    public var durationSeconds: Double?
    public var canonicalURL: String

    public init(
        siteName: String? = nil,
        authorName: String? = nil,
        publishedAtText: String? = nil,
        summary: String? = nil,
        attachments: [SocialMediaAttachment] = [],
        hasVideo: Bool = false,
        durationSeconds: Double? = nil,
        canonicalURL: String
    ) {
        self.siteName = siteName
        self.authorName = authorName
        self.publishedAtText = publishedAtText
        self.summary = summary
        self.attachments = attachments
        self.hasVideo = hasVideo
        self.durationSeconds = durationSeconds
        self.canonicalURL = canonicalURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.siteName = try c.decodeIfPresent(String.self, forKey: .siteName)
        self.authorName = try c.decodeIfPresent(String.self, forKey: .authorName)
        self.publishedAtText = try c.decodeIfPresent(String.self, forKey: .publishedAtText)
        self.summary = try c.decodeIfPresent(String.self, forKey: .summary)
        self.attachments = try c.decodeIfPresent([SocialMediaAttachment].self, forKey: .attachments) ?? []
        self.hasVideo = try c.decodeIfPresent(Bool.self, forKey: .hasVideo) ?? false
        self.durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        self.canonicalURL = try c.decodeIfPresent(String.self, forKey: .canonicalURL) ?? ""
    }

    public var hasRichSummary: Bool {
        !(summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}

/// Non-destructive time-range clip annotation attached to a local video or downloaded video bookmark.
/// Synced losslessly via `AssetRichMetadata.videoClipAnnotations` (`/.charkle/ops/*.jsonl`),
/// while optional keyframe thumbnails (`<= 480px` JPEG) stay strictly local under `ClipThumbnails/<ASSET_UUID>/<CLIP_UUID>.jpg`.
public struct VideoClipAnnotation: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var startSeconds: Double
    public var endSeconds: Double
    public var title: String?
    public var note: String
    public var colorHex: String?
    public var hasThumbnail: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        startSeconds: Double,
        endSeconds: Double,
        title: String? = nil,
        note: String = "",
        colorHex: String? = nil,
        hasThumbnail: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id.uppercased()
        self.startSeconds = max(0, startSeconds)
        self.endSeconds = max(self.startSeconds, endSeconds)
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        self.note = note
        self.colorHex = colorHex
        self.hasThumbnail = hasThumbnail
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, startSeconds, endSeconds, title, note, colorHex, hasThumbnail, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try c.decode(String.self, forKey: .id)
        id = UUID(uuidString: rawID)?.uuidString ?? rawID.uppercased()
        let rawStart = try c.decode(Double.self, forKey: .startSeconds)
        let rawEnd = try c.decode(Double.self, forKey: .endSeconds)
        startSeconds = rawStart.isFinite ? max(0, rawStart) : 0
        endSeconds = rawEnd.isFinite ? max(startSeconds, rawEnd) : startSeconds
        let decodedTitle = try c.decodeIfPresent(String.self, forKey: .title)?.trimmingCharacters(in: .whitespacesAndNewlines)
        title = (decodedTitle?.isEmpty == false) ? decodedTitle : nil
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex)
        hasThumbnail = try c.decodeIfPresent(Bool.self, forKey: .hasThumbnail) ?? false
        let now = Date()
        let created = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? now
        createdAt = created
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? created
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(startSeconds, forKey: .startSeconds)
        try c.encode(endSeconds, forKey: .endSeconds)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encode(note, forKey: .note)
        try c.encodeIfPresent(colorHex, forKey: .colorHex)
        try c.encode(hasThumbnail, forKey: .hasThumbnail)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    public var durationSeconds: Double {
        max(0, endSeconds - startSeconds)
    }

    /// Canonical ascending sort order: `(startSeconds, endSeconds, createdAt, id)`.
    public static func sortedCanonical(_ clips: [VideoClipAnnotation]) -> [VideoClipAnnotation] {
        clips.sorted { lhs, rhs in
            if lhs.startSeconds != rhs.startSeconds { return lhs.startSeconds < rhs.startSeconds }
            if lhs.endSeconds != rhs.endSeconds { return lhs.endSeconds < rhs.endSeconds }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id < rhs.id
        }
    }

    /// Validates and normalizes an optional `#RRGGBB` hex string; returns `nil` when empty/omitted.
    public static func normalizedColorHex(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let hexBody = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard hexBody.count == 6,
              hexBody.utf8.allSatisfy({
                  (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
              }) else {
            throw LibraryDatabaseError("片段颜色标签必须为 #RRGGBB 十六进制色值。")
        }
        return "#" + hexBody.uppercased()
    }

    /// Validates a `VideoClipAnnotationInput` and builds a canonical `VideoClipAnnotation`.
    /// Parses user-entered timestamps (`"01:23"`, `"1:02:03"`, `"00:12.5"`, or plain seconds `"75.5"`).
    public static func parseTimestamp(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains(":") {
            guard let secs = Double(trimmed), secs.isFinite, secs >= 0 else { return nil }
            return secs
        }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        if parts.count == 2 {
            guard let mins = Double(parts[0]), mins.isFinite, mins >= 0,
                  let secs = Double(parts[1]), secs.isFinite, secs >= 0, secs < 60 else {
                return nil
            }
            return mins * 60 + secs
        } else {
            guard let hours = Double(parts[0]), hours.isFinite, hours >= 0,
                  let mins = Double(parts[1]), mins.isFinite, mins >= 0, mins < 60,
                  let secs = Double(parts[2]), secs.isFinite, secs >= 0, secs < 60 else {
                return nil
            }
            return hours * 3600 + mins * 60 + secs
        }
    }

    /// Upper bound for video clip timestamps (7 days) preventing corrupted or absurd timecodes.
    public static let maxTimestampSeconds: Double = 7 * 86_400

    public static func validated(
        from input: VideoClipAnnotationInput,
        existing: VideoClipAnnotation? = nil,
        hasThumbnail: Bool,
        now: Date = Date()
    ) throws -> (clip: VideoClipAnnotation, uuid: UUID) {
        guard input.startSeconds.isFinite, input.endSeconds.isFinite,
              input.startSeconds >= 0, input.endSeconds >= input.startSeconds,
              input.endSeconds <= maxTimestampSeconds else {
            throw LibraryDatabaseError("片段起止时间无效（需满足 0 ≤ 开始时间 ≤ 结束时间 ≤ 7 天）。")
        }
        let trimmedTitle = input.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTitle = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        let trimmedNote = input.note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedTitle != nil || !trimmedNote.isEmpty else {
            throw LibraryDatabaseError("片段标题与备注不能同时为空。")
        }
        let normalizedColor = try normalizedColorHex(input.colorHex)

        let clipUUID: UUID
        if let rawID = input.id?.trimmingCharacters(in: .whitespacesAndNewlines), !rawID.isEmpty {
            guard let parsed = UUID(uuidString: rawID) else {
                throw LibraryDatabaseError("片段 ID 格式无效，必须为标准 UUID。")
            }
            clipUUID = parsed
        } else if let existing, let existingUUID = UUID(uuidString: existing.id) {
            clipUUID = existingUUID
        } else {
            clipUUID = UUID()
        }

        let clip = VideoClipAnnotation(
            id: clipUUID.uuidString,
            startSeconds: input.startSeconds,
            endSeconds: input.endSeconds,
            title: normalizedTitle,
            note: trimmedNote,
            colorHex: normalizedColor,
            hasThumbnail: hasThumbnail,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )
        return (clip, clipUUID)
    }

    /// Merges incoming clips onto `existing`, deduplicating by UUID or near-identical range+note,
    /// stripping `hasThumbnail` on imported copies so missing cross-asset local files are never requested.
    public static func merged(
        existing: [VideoClipAnnotation],
        incoming: [VideoClipAnnotation]
    ) -> [VideoClipAnnotation] {
        guard !incoming.isEmpty else { return sortedCanonical(existing) }
        var result = existing
        for candidate in incoming {
            let normNote = candidate.note.trimmingCharacters(in: .whitespacesAndNewlines)
            let normTitle = candidate.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isDup = result.contains { cur in
                if cur.id.caseInsensitiveCompare(candidate.id) == .orderedSame { return true }
                let nearRange = abs(cur.startSeconds - candidate.startSeconds) < 0.05
                    && abs(cur.endSeconds - candidate.endSeconds) < 0.05
                guard nearRange else { return false }
                let curNote = cur.note.trimmingCharacters(in: .whitespacesAndNewlines)
                let curTitle = cur.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return curNote == normNote && curTitle == normTitle
            }
            if !isDup {
                var copy = candidate
                copy.hasThumbnail = false
                result.append(copy)
            }
        }
        return sortedCanonical(result)
    }
}

/// Input payload for creating or updating a video clip annotation on an asset.
public struct VideoClipAnnotationInput: Codable, Hashable, Sendable {
    public var id: String?
    public var startSeconds: Double
    public var endSeconds: Double
    public var title: String?
    public var note: String
    public var colorHex: String?
    public var removeThumbnail: Bool

    public init(
        id: String? = nil,
        startSeconds: Double,
        endSeconds: Double,
        title: String? = nil,
        note: String = "",
        colorHex: String? = nil,
        removeThumbnail: Bool = false
    ) {
        self.id = id
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.title = title
        self.note = note
        self.colorHex = colorHex
        self.removeThumbnail = removeThumbnail
    }
}

public struct AssetRichMetadata: Codable, Hashable, Sendable {
    private final class Storage: Hashable, Sendable {
        static let empty = Storage(
            githubRepo: nil,
            socialPost: nil,
            webPage: nil,
            photoExif: nil,
            aiGeneration: nil,
            textExcerpt: nil,
            isMarkdown: false,
            model3DFormat: nil,
            versionStack: nil,
            document: nil,
            videoClipAnnotations: [],
            videoMetadata: nil,
            extraFields: [:]
        )

        let githubRepo: ImmutableMetadataBox<GitHubRepoMetadata>?
        let socialPost: ImmutableMetadataBox<SocialPostMetadata>?
        let webPage: ImmutableMetadataBox<WebPageRichMetadata>?
        let photoExif: ImmutableMetadataBox<PhotoExifMetadata>?
        let aiGeneration: ImmutableMetadataBox<AIGenerationMetadata>?
        let textExcerpt: String?
        let isMarkdown: Bool
        let model3DFormat: String?
        let versionStack: ImmutableMetadataBox<AssetVersionStackMetadata>?
        let document: ImmutableMetadataBox<DocumentRichMetadata>?
        let videoClipAnnotations: [VideoClipAnnotation]
        let videoMetadata: ImmutableMetadataBox<VideoTechnicalMetadata>?
        let extraFields: [String: JSONValue]

        init(
            githubRepo: ImmutableMetadataBox<GitHubRepoMetadata>?,
            socialPost: ImmutableMetadataBox<SocialPostMetadata>?,
            webPage: ImmutableMetadataBox<WebPageRichMetadata>?,
            photoExif: ImmutableMetadataBox<PhotoExifMetadata>?,
            aiGeneration: ImmutableMetadataBox<AIGenerationMetadata>?,
            textExcerpt: String?,
            isMarkdown: Bool,
            model3DFormat: String?,
            versionStack: ImmutableMetadataBox<AssetVersionStackMetadata>?,
            document: ImmutableMetadataBox<DocumentRichMetadata>?,
            videoClipAnnotations: [VideoClipAnnotation],
            videoMetadata: ImmutableMetadataBox<VideoTechnicalMetadata>?,
            extraFields: [String: JSONValue]
        ) {
            self.githubRepo = githubRepo
            self.socialPost = socialPost
            self.webPage = webPage
            self.photoExif = photoExif
            self.aiGeneration = aiGeneration
            self.textExcerpt = textExcerpt
            self.isMarkdown = isMarkdown
            self.model3DFormat = model3DFormat
            self.versionStack = versionStack
            self.document = document
            self.videoClipAnnotations = videoClipAnnotations
            self.videoMetadata = videoMetadata
            self.extraFields = extraFields
        }

        static func == (lhs: Storage, rhs: Storage) -> Bool {
            if lhs === rhs { return true }
            return lhs.isMarkdown == rhs.isMarkdown
                && lhs.textExcerpt == rhs.textExcerpt
                && lhs.model3DFormat == rhs.model3DFormat
                && lhs.githubRepo == rhs.githubRepo
                && lhs.socialPost == rhs.socialPost
                && lhs.webPage == rhs.webPage
                && lhs.photoExif == rhs.photoExif
                && lhs.aiGeneration == rhs.aiGeneration
                && lhs.versionStack == rhs.versionStack
                && lhs.document == rhs.document
                && lhs.videoClipAnnotations == rhs.videoClipAnnotations
                && lhs.videoMetadata == rhs.videoMetadata
                && lhs.extraFields == rhs.extraFields
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(githubRepo)
            hasher.combine(socialPost)
            hasher.combine(webPage)
            hasher.combine(photoExif)
            hasher.combine(aiGeneration)
            hasher.combine(textExcerpt)
            hasher.combine(isMarkdown)
            hasher.combine(model3DFormat)
            hasher.combine(versionStack)
            hasher.combine(document)
            hasher.combine(videoClipAnnotations)
            hasher.combine(videoMetadata)
            hasher.combine(extraFields)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case githubRepo
        case socialPost
        case webPage
        case photoExif
        case aiGeneration
        case textExcerpt
        case isMarkdown
        case model3DFormat
        case versionStack
        case document
        case videoClipAnnotations
        case videoMetadata
    }

    private struct MetadataCodingKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }

        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    private var storage: Storage

    public var githubRepo: GitHubRepoMetadata? {
        get { storage.githubRepo?.value }
        set {
            storage = Storage(
                githubRepo: newValue.map(ImmutableMetadataBox.init),
                socialPost: storage.socialPost,
                webPage: storage.webPage,
                photoExif: storage.photoExif,
                aiGeneration: storage.aiGeneration,
                textExcerpt: storage.textExcerpt,
                isMarkdown: storage.isMarkdown,
                model3DFormat: storage.model3DFormat,
                versionStack: storage.versionStack,
                document: storage.document,
                videoClipAnnotations: storage.videoClipAnnotations,
                videoMetadata: storage.videoMetadata,
                extraFields: storage.extraFields
            )
        }
    }

    public var socialPost: SocialPostMetadata? {
        get { storage.socialPost?.value }
        set {
            storage = Storage(
                githubRepo: storage.githubRepo,
                socialPost: newValue.map(ImmutableMetadataBox.init),
                webPage: storage.webPage,
                photoExif: storage.photoExif,
                aiGeneration: storage.aiGeneration,
                textExcerpt: storage.textExcerpt,
                isMarkdown: storage.isMarkdown,
                model3DFormat: storage.model3DFormat,
                versionStack: storage.versionStack,
                document: storage.document,
                videoClipAnnotations: storage.videoClipAnnotations,
                videoMetadata: storage.videoMetadata,
                extraFields: storage.extraFields
            )
        }
    }

    public var webPage: WebPageRichMetadata? {
        get { storage.webPage?.value }
        set {
            storage = Storage(
                githubRepo: storage.githubRepo,
                socialPost: storage.socialPost,
                webPage: newValue.map(ImmutableMetadataBox.init),
                photoExif: storage.photoExif,
                aiGeneration: storage.aiGeneration,
                textExcerpt: storage.textExcerpt,
                isMarkdown: storage.isMarkdown,
                model3DFormat: storage.model3DFormat,
                versionStack: storage.versionStack,
                document: storage.document,
                videoClipAnnotations: storage.videoClipAnnotations,
                videoMetadata: storage.videoMetadata,
                extraFields: storage.extraFields
            )
        }
    }

    public var photoExif: PhotoExifMetadata? {
        get { storage.photoExif?.value }
        set {
            storage = Storage(
                githubRepo: storage.githubRepo,
                socialPost: storage.socialPost,
                webPage: storage.webPage,
                photoExif: newValue.map(ImmutableMetadataBox.init),
                aiGeneration: storage.aiGeneration,
                textExcerpt: storage.textExcerpt,
                isMarkdown: storage.isMarkdown,
                model3DFormat: storage.model3DFormat,
                versionStack: storage.versionStack,
                document: storage.document,
                videoClipAnnotations: storage.videoClipAnnotations,
                videoMetadata: storage.videoMetadata,
                extraFields: storage.extraFields
            )
        }
    }

    public var aiGeneration: AIGenerationMetadata? {
        get { storage.aiGeneration?.value }
        set {
            storage = Storage(
                githubRepo: storage.githubRepo,
                socialPost: storage.socialPost,
                webPage: storage.webPage,
                photoExif: storage.photoExif,
                aiGeneration: newValue.map(ImmutableMetadataBox.init),
                textExcerpt: storage.textExcerpt,
                isMarkdown: storage.isMarkdown,
                model3DFormat: storage.model3DFormat,
                versionStack: storage.versionStack,
                document: storage.document,
                videoClipAnnotations: storage.videoClipAnnotations,
                videoMetadata: storage.videoMetadata,
                extraFields: storage.extraFields
            )
        }
    }

    public var textExcerpt: String? {
        get { storage.textExcerpt }
        set {
            storage = Storage(
                githubRepo: storage.githubRepo,
                socialPost: storage.socialPost,
                webPage: storage.webPage,
                photoExif: storage.photoExif,
                aiGeneration: storage.aiGeneration,
                textExcerpt: newValue,
                isMarkdown: storage.isMarkdown,
                model3DFormat: storage.model3DFormat,
                versionStack: storage.versionStack,
                document: storage.document,
                videoClipAnnotations: storage.videoClipAnnotations,
                videoMetadata: storage.videoMetadata,
                extraFields: storage.extraFields
            )
        }
    }

    public var isMarkdown: Bool {
        get { storage.isMarkdown }
        set {
            storage = Storage(
                githubRepo: storage.githubRepo,
                socialPost: storage.socialPost,
                webPage: storage.webPage,
                photoExif: storage.photoExif,
                aiGeneration: storage.aiGeneration,
                textExcerpt: storage.textExcerpt,
                isMarkdown: newValue,
                model3DFormat: storage.model3DFormat,
                versionStack: storage.versionStack,
                document: storage.document,
                videoClipAnnotations: storage.videoClipAnnotations,
                videoMetadata: storage.videoMetadata,
                extraFields: storage.extraFields
            )
        }
    }

    public var model3DFormat: String? {
        get { storage.model3DFormat }
        set {
            storage = Storage(
                githubRepo: storage.githubRepo,
                socialPost: storage.socialPost,
                webPage: storage.webPage,
                photoExif: storage.photoExif,
                aiGeneration: storage.aiGeneration,
                textExcerpt: storage.textExcerpt,
                isMarkdown: storage.isMarkdown,
                model3DFormat: newValue,
                versionStack: storage.versionStack,
                document: storage.document,
                videoClipAnnotations: storage.videoClipAnnotations,
                videoMetadata: storage.videoMetadata,
                extraFields: storage.extraFields
            )
        }
    }

    public var versionStack: AssetVersionStackMetadata? {
        get { storage.versionStack?.value }
        set {
            storage = Storage(
                githubRepo: storage.githubRepo,
                socialPost: storage.socialPost,
                webPage: storage.webPage,
                photoExif: storage.photoExif,
                aiGeneration: storage.aiGeneration,
                textExcerpt: storage.textExcerpt,
                isMarkdown: storage.isMarkdown,
                model3DFormat: storage.model3DFormat,
                versionStack: newValue.map(ImmutableMetadataBox.init),
                document: storage.document,
                videoClipAnnotations: storage.videoClipAnnotations,
                videoMetadata: storage.videoMetadata,
                extraFields: storage.extraFields
            )
        }
    }

    public var document: DocumentRichMetadata? {
        get { storage.document?.value }
        set {
            storage = Storage(
                githubRepo: storage.githubRepo,
                socialPost: storage.socialPost,
                webPage: storage.webPage,
                photoExif: storage.photoExif,
                aiGeneration: storage.aiGeneration,
                textExcerpt: storage.textExcerpt,
                isMarkdown: storage.isMarkdown,
                model3DFormat: storage.model3DFormat,
                versionStack: storage.versionStack,
                document: newValue.map(ImmutableMetadataBox.init),
                videoClipAnnotations: storage.videoClipAnnotations,
                videoMetadata: storage.videoMetadata,
                extraFields: storage.extraFields
            )
        }
    }

    public var videoClipAnnotations: [VideoClipAnnotation] {
        get { storage.videoClipAnnotations }
        set {
            storage = Storage(
                githubRepo: storage.githubRepo,
                socialPost: storage.socialPost,
                webPage: storage.webPage,
                photoExif: storage.photoExif,
                aiGeneration: storage.aiGeneration,
                textExcerpt: storage.textExcerpt,
                isMarkdown: storage.isMarkdown,
                model3DFormat: storage.model3DFormat,
                versionStack: storage.versionStack,
                document: storage.document,
                videoClipAnnotations: VideoClipAnnotation.sortedCanonical(newValue),
                videoMetadata: storage.videoMetadata,
                extraFields: storage.extraFields
            )
        }
    }

    public var videoMetadata: VideoTechnicalMetadata? {
        get { storage.videoMetadata?.value }
        set {
            storage = Storage(
                githubRepo: storage.githubRepo,
                socialPost: storage.socialPost,
                webPage: storage.webPage,
                photoExif: storage.photoExif,
                aiGeneration: storage.aiGeneration,
                textExcerpt: storage.textExcerpt,
                isMarkdown: storage.isMarkdown,
                model3DFormat: storage.model3DFormat,
                versionStack: storage.versionStack,
                document: storage.document,
                videoClipAnnotations: storage.videoClipAnnotations,
                videoMetadata: newValue.map(ImmutableMetadataBox.init),
                extraFields: storage.extraFields
            )
        }
    }

    /// Unrecognized sibling fields from the cross-platform wire payload.
    public var extraFields: [String: JSONValue] {
        get { storage.extraFields }
        set {
            storage = Storage(
                githubRepo: storage.githubRepo,
                socialPost: storage.socialPost,
                webPage: storage.webPage,
                photoExif: storage.photoExif,
                aiGeneration: storage.aiGeneration,
                textExcerpt: storage.textExcerpt,
                isMarkdown: storage.isMarkdown,
                model3DFormat: storage.model3DFormat,
                versionStack: storage.versionStack,
                document: storage.document,
                videoClipAnnotations: storage.videoClipAnnotations,
                videoMetadata: storage.videoMetadata,
                extraFields: newValue.filter { CodingKeys(rawValue: $0.key) == nil }
            )
        }
    }

    public init(
        githubRepo: GitHubRepoMetadata? = nil,
        socialPost: SocialPostMetadata? = nil,
        webPage: WebPageRichMetadata? = nil,
        photoExif: PhotoExifMetadata? = nil,
        aiGeneration: AIGenerationMetadata? = nil,
        textExcerpt: String? = nil,
        isMarkdown: Bool = false,
        model3DFormat: String? = nil,
        versionStack: AssetVersionStackMetadata? = nil,
        document: DocumentRichMetadata? = nil,
        videoClipAnnotations: [VideoClipAnnotation] = [],
        videoMetadata: VideoTechnicalMetadata? = nil,
        extraFields: [String: JSONValue] = [:]
    ) {
        let unknown = extraFields.filter { CodingKeys(rawValue: $0.key) == nil }
        let sortedClips = VideoClipAnnotation.sortedCanonical(videoClipAnnotations)
        if githubRepo == nil, socialPost == nil, webPage == nil, photoExif == nil, aiGeneration == nil,
           textExcerpt == nil, !isMarkdown, model3DFormat == nil, versionStack == nil, document == nil,
           sortedClips.isEmpty, videoMetadata == nil, unknown.isEmpty {
            self.storage = .empty
        } else {
            self.storage = Storage(
                githubRepo: githubRepo.map(ImmutableMetadataBox.init),
                socialPost: socialPost.map(ImmutableMetadataBox.init),
                webPage: webPage.map(ImmutableMetadataBox.init),
                photoExif: photoExif.map(ImmutableMetadataBox.init),
                aiGeneration: aiGeneration.map(ImmutableMetadataBox.init),
                textExcerpt: textExcerpt,
                isMarkdown: isMarkdown,
                model3DFormat: model3DFormat,
                versionStack: versionStack.map(ImmutableMetadataBox.init),
                document: document.map(ImmutableMetadataBox.init),
                videoClipAnnotations: sortedClips,
                videoMetadata: videoMetadata.map(ImmutableMetadataBox.init),
                extraFields: unknown
            )
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let githubRepo = try container.decodeIfPresent(GitHubRepoMetadata.self, forKey: .githubRepo)
        let socialPost = try container.decodeIfPresent(SocialPostMetadata.self, forKey: .socialPost)
        let webPage = try container.decodeIfPresent(WebPageRichMetadata.self, forKey: .webPage)
        let photoExif = try container.decodeIfPresent(PhotoExifMetadata.self, forKey: .photoExif)
        let aiGeneration = try container.decodeIfPresent(AIGenerationMetadata.self, forKey: .aiGeneration)
        let textExcerpt = try container.decodeIfPresent(String.self, forKey: .textExcerpt)
        let isMarkdown = try container.decodeIfPresent(Bool.self, forKey: .isMarkdown) ?? false
        let model3DFormat = try container.decodeIfPresent(String.self, forKey: .model3DFormat)
        let versionStack = try container.decodeIfPresent(AssetVersionStackMetadata.self, forKey: .versionStack)
        let document = try container.decodeIfPresent(DocumentRichMetadata.self, forKey: .document)
        let videoClipAnnotations = try container.decodeIfPresent([VideoClipAnnotation].self, forKey: .videoClipAnnotations) ?? []
        let videoMetadata = try container.decodeIfPresent(VideoTechnicalMetadata.self, forKey: .videoMetadata)
        let dynamic = try decoder.container(keyedBy: MetadataCodingKey.self)
        var extraFields: [String: JSONValue] = [:]
        for key in dynamic.allKeys where CodingKeys(rawValue: key.stringValue) == nil {
            extraFields[key.stringValue] = try dynamic.decode(JSONValue.self, forKey: key)
        }
        self.init(
            githubRepo: githubRepo,
            socialPost: socialPost,
            webPage: webPage,
            photoExif: photoExif,
            aiGeneration: aiGeneration,
            textExcerpt: textExcerpt,
            isMarkdown: isMarkdown,
            model3DFormat: model3DFormat,
            versionStack: versionStack,
            document: document,
            videoClipAnnotations: videoClipAnnotations,
            videoMetadata: videoMetadata,
            extraFields: extraFields
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(storage.githubRepo?.value, forKey: .githubRepo)
        try container.encodeIfPresent(storage.socialPost?.value, forKey: .socialPost)
        try container.encodeIfPresent(storage.webPage?.value, forKey: .webPage)
        try container.encodeIfPresent(storage.photoExif?.value, forKey: .photoExif)
        try container.encodeIfPresent(storage.aiGeneration?.value, forKey: .aiGeneration)
        try container.encodeIfPresent(storage.textExcerpt, forKey: .textExcerpt)
        try container.encode(storage.isMarkdown, forKey: .isMarkdown)
        try container.encodeIfPresent(storage.model3DFormat, forKey: .model3DFormat)
        try container.encodeIfPresent(storage.versionStack?.value, forKey: .versionStack)
        try container.encodeIfPresent(storage.document?.value, forKey: .document)
        try container.encodeIfPresent(storage.videoMetadata?.value, forKey: .videoMetadata)
        if !storage.videoClipAnnotations.isEmpty {
            try container.encode(storage.videoClipAnnotations, forKey: .videoClipAnnotations)
        }
        if !storage.extraFields.isEmpty {
            var dynamic = encoder.container(keyedBy: MetadataCodingKey.self)
            for (key, value) in storage.extraFields {
                try dynamic.encode(value, forKey: MetadataCodingKey(stringValue: key))
            }
        }
    }
}

public enum AspectShape: String, Codable, CaseIterable, Hashable, Sendable {
    case landscape
    case portrait
    case square
    case ultrawide

    public var localizedLabel: String {
        switch self {
        case .landscape: "横图"
        case .portrait: "竖图"
        case .square: "方图"
        case .ultrawide: "超宽"
        }
    }

    public static func classify(width: Int, height: Int) -> AspectShape {
        guard width > 0, height > 0 else { return .square }
        let ratio = Double(width) / Double(height)
        if ratio >= 2.0 { return .ultrawide }
        if ratio >= 1.15 { return .landscape }
        if ratio <= 0.87 { return .portrait }
        return .square
    }
}

/// Perceptually uniform CIELAB swatch paired with sRGB hex.
public struct LabColor: Codable, Hashable, Sendable {
    public var hex: String
    public var l: Double
    public var a: Double
    public var b: Double
    public var proportion: Double

    public init(hex: String, l: Double, a: Double, b: Double, proportion: Double = 1.0) {
        self.hex = hex
        self.l = l
        self.a = a
        self.b = b
        self.proportion = proportion
    }

    /// CIE76 Euclidean distance in CIELAB space (fast perceptual proximity).
    public func deltaE(to other: LabColor) -> Double {
        deltaESquared(to: other).squareRoot()
    }

    /// Squared CIE76 distance in CIELAB space (avoids `sqrt` in threshold comparisons).
    @inline(__always)
    func deltaESquared(to other: LabColor) -> Double {
        let dl = l - other.l
        let da = a - other.a
        let db = b - other.b
        return dl * dl + da * da + db * db
    }

    /// Construct a LabColor from an sRGB hex string such as "#3B82F6" or "3B82F6".
    public static func fromHex(_ hexString: String, proportion: Double = 1.0) -> LabColor {
        let trimmed = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        var value: UInt32 = 0
        var digits = 0
        var hexBytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0x23, 0, 0, 0, 0, 0, 0)
        var valid = true
        for byte in trimmed.utf8 {
            if byte == 0x23 {
                continue
            }
            let nibble: UInt32
            let upperByte: UInt8
            if byte >= 0x30 && byte <= 0x39 {
                nibble = UInt32(byte - 0x30)
                upperByte = byte
            } else if byte >= 0x41 && byte <= 0x46 {
                nibble = UInt32(byte - 0x37)
                upperByte = byte
            } else if byte >= 0x61 && byte <= 0x66 {
                nibble = UInt32(byte - 0x57)
                upperByte = byte - 32
            } else {
                valid = false
                break
            }
            if digits >= 6 {
                valid = false
                break
            }
            value = (value << 4) | nibble
            switch digits {
            case 0: hexBytes.1 = upperByte
            case 1: hexBytes.2 = upperByte
            case 2: hexBytes.3 = upperByte
            case 3: hexBytes.4 = upperByte
            case 4: hexBytes.5 = upperByte
            case 5: hexBytes.6 = upperByte
            default: break
            }
            digits += 1
        }
        guard valid && digits == 6 else {
            return LabColor(hex: "#808080", l: 53.59, a: 0, b: 0, proportion: proportion)
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        let (lVal, aVal, bVal) = Self.sRGBToLab(r: r, g: g, b: b)
        let formattedHex = withUnsafeBytes(of: hexBytes) { raw in
            String(decoding: raw, as: UTF8.self)
        }
        return LabColor(hex: formattedHex, l: lVal, a: aVal, b: bVal, proportion: proportion)
    }

    public static func sRGBToLab(r: Double, g: Double, b: Double) -> (Double, Double, Double) {
        func linearize(_ c: Double) -> Double {
            c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        let rl = linearize(r)
        let gl = linearize(g)
        let bl = linearize(b)

        let x = (rl * 0.4124564 + gl * 0.3575761 + bl * 0.1804375) / 0.95047
        let y = (rl * 0.2126729 + gl * 0.7151522 + bl * 0.0721750) / 1.00000
        let z = (rl * 0.0193339 + gl * 0.1191920 + bl * 0.9503041) / 1.08883

        func f(_ t: Double) -> Double {
            t > 0.008856 ? cbrt(t) : (7.787 * t + 16.0 / 116.0)
        }
        let fx = f(x)
        let fy = f(y)
        let fz = f(z)

        let lVal = (116.0 * fy) - 16.0
        let aVal = 500.0 * (fx - fy)
        let bVal = 200.0 * (fy - fz)
        return (lVal, aVal, bVal)
    }
}

public struct AssetRecord: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var title: String
    public var fileName: String
    public var folderID: UUID?
    public var driveFileID: String?
    public var contentHash: String
    public var mediaKind: MediaKind
    public var mimeType: String
    public var fileSizeBytes: Int64
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var durationSeconds: Double?
    public var waveformPeaks: [Float]
    public var sourceURL: String?
    public var sourceDomain: String?
    public var notes: String
    public var tags: [String]
    public var suggestedTags: [String]
    public var aiDescription: String?
    public var ocrText: String?
    public var dominantColors: [LabColor]
    public var rating: Int
    public var pinnedOffline: Bool
    public var isLocalOriginalCached: Bool
    /// Device-local external path when imported via Linked/Indexed mode (excluded from cloud sync wire ops).
    public var linkedOriginalPath: String?
    public var isTrashed: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var updatedHLC: Int64
    public var lastOpenedAt: Date?
    public var richMetadata: AssetRichMetadata?

    public var isLinkedOriginal: Bool {
        guard let linkedOriginalPath else { return false }
        return !linkedOriginalPath.isEmpty
    }

    public var supportsSubjectCutout: Bool {
        guard !isTrashed, mediaKind == .image else { return false }
        let ext = (fileName as NSString).pathExtension.lowercased()
        return ext != "svg" && ext != "ico" && ext != "gif" && ext != "apng"
    }

    public var aspectRatio: Double {
        guard pixelWidth > 0, pixelHeight > 0 else { return 1.0 }
        return Double(pixelWidth) / Double(pixelHeight)
    }

    public var aspectShape: AspectShape {
        AspectShape.classify(width: pixelWidth, height: pixelHeight)
    }

    public var isInInbox: Bool {
        folderID == nil && !isTrashed
    }

    public var recentActivityDate: Date {
        max(createdAt, lastOpenedAt ?? .distantPast)
    }

    public var isGitHubRepo: Bool {
        richMetadata?.githubRepo != nil
    }

    public var isSocialPost: Bool {
        richMetadata?.socialPost != nil
    }

    private static let videoFileExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "mkv", "avi"
    ]

    /// True when this asset's attached file is a video (`video/*` MIME or common video extension).
    public var hasAttachedVideoFile: Bool {
        if mimeType.lowercased().hasPrefix("video/") { return true }
        let ext = (fileName as NSString).pathExtension.lowercased()
        return Self.videoFileExtensions.contains(ext)
    }

    /// True when this asset currently has a locally cached video file on disk.
    public var hasLocalVideoOriginal: Bool {
        isLocalOriginalCached && hasAttachedVideoFile
    }

    /// True when a `webBookmark` asset has an in-place bound video file (cached locally or recoverable from cloud).
    public var hasPlayableBoundVideo: Bool {
        mediaKind == .webBookmark && hasAttachedVideoFile && (isLocalOriginalCached || driveFileID != nil)
    }

    /// Non-destructive video clip annotations attached to this asset.
    public var videoClipAnnotations: [VideoClipAnnotation] {
        richMetadata?.videoClipAnnotations ?? []
    }

    /// Unified list of extractable media attachments across social posts, YouTube/Bilibili videos,
    /// and universal rich webpages (embedded videos + high-res cover/article images).
    public var extractableLinkAttachments: [SocialMediaAttachment] {
        if let post = richMetadata?.socialPost {
            return post.effectiveAttachments
        }
        if let web = richMetadata?.webPage {
            return web.attachments
        }
        return []
    }

    public var hasExtractableLinkMedia: Bool {
        !extractableLinkAttachments.isEmpty
    }

    /// Validated `http`/`https` destination URL stored on a web bookmark asset.
    public var externalWebURL: URL? {
        guard let raw = sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host() != nil else {
            return nil
        }
        return url
    }

    /// Generic web link bookmark (any URL outside in-app GitHub repository / social post rich viewers).
    /// Opening such assets launches the user's default web browser directly.
    public var isExternalWebLink: Bool {
        mediaKind == .webBookmark && !isGitHubRepo && !isSocialPost && externalWebURL != nil
    }

    public var displayTypeLabel: String {
        if let post = richMetadata?.socialPost {
            return post.platform.postTypeLabel
        }
        if isGitHubRepo {
            return "GitHub 仓库"
        }
        return mediaKind.localizedLabel
    }

    public var isMarkdownDocument: Bool {
        if richMetadata?.isMarkdown == true { return true }
        let ext = (fileName as NSString).pathExtension.lowercased()
        return mediaKind == .document && (ext == "md" || ext == "markdown")
    }

    public var isPlainTextDocument: Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return mediaKind == .document && ["txt", "md", "markdown", "json", "yaml", "yml", "toml", "csv", "tsv", "log", "xml", "ini"].contains(ext)
    }

    public var versionStack: AssetVersionStackMetadata? {
        richMetadata?.versionStack
    }

    public var documentMetadata: DocumentRichMetadata? {
        richMetadata?.document
    }

    public var versionGroupID: UUID? {
        richMetadata?.versionStack?.groupID
    }

    public init(
        id: UUID = UUID(),
        title: String,
        fileName: String,
        folderID: UUID? = nil,
        driveFileID: String? = nil,
        contentHash: String = "",
        mediaKind: MediaKind = .image,
        mimeType: String = "image/jpeg",
        fileSizeBytes: Int64 = 0,
        pixelWidth: Int = 1200,
        pixelHeight: Int = 900,
        durationSeconds: Double? = nil,
        waveformPeaks: [Float] = [],
        sourceURL: String? = nil,
        sourceDomain: String? = nil,
        notes: String = "",
        tags: [String] = [],
        suggestedTags: [String] = [],
        aiDescription: String? = nil,
        ocrText: String? = nil,
        dominantColors: [LabColor] = [],
        rating: Int = 0,
        pinnedOffline: Bool = false,
        isLocalOriginalCached: Bool = false,
        linkedOriginalPath: String? = nil,
        isTrashed: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        updatedHLC: Int64 = 0,
        lastOpenedAt: Date? = nil,
        richMetadata: AssetRichMetadata? = nil
    ) {
        self.id = id
        self.title = title
        self.fileName = fileName
        self.folderID = folderID
        self.driveFileID = driveFileID
        self.contentHash = contentHash
        self.mediaKind = mediaKind
        self.mimeType = mimeType
        self.fileSizeBytes = fileSizeBytes
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.durationSeconds = durationSeconds
        self.waveformPeaks = waveformPeaks
        self.sourceURL = sourceURL
        self.sourceDomain = sourceDomain
        self.notes = notes
        self.tags = tags
        self.suggestedTags = suggestedTags
        self.aiDescription = aiDescription
        self.ocrText = ocrText
        self.dominantColors = dominantColors
        self.rating = rating
        self.pinnedOffline = pinnedOffline
        self.isLocalOriginalCached = isLocalOriginalCached
        self.linkedOriginalPath = linkedOriginalPath
        self.isTrashed = isTrashed
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.updatedHLC = updatedHLC
        self.lastOpenedAt = lastOpenedAt
        self.richMetadata = richMetadata
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.fileName = try c.decodeIfPresent(String.self, forKey: .fileName) ?? ""
        self.folderID = try c.decodeIfPresent(UUID.self, forKey: .folderID)
        self.driveFileID = try c.decodeIfPresent(String.self, forKey: .driveFileID)
        self.contentHash = try c.decodeIfPresent(String.self, forKey: .contentHash) ?? ""
        self.mediaKind = try c.decodeIfPresent(MediaKind.self, forKey: .mediaKind) ?? .image
        self.mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType) ?? "application/octet-stream"
        self.fileSizeBytes = try c.decodeIfPresent(Int64.self, forKey: .fileSizeBytes) ?? 0
        self.pixelWidth = try c.decodeIfPresent(Int.self, forKey: .pixelWidth) ?? 0
        self.pixelHeight = try c.decodeIfPresent(Int.self, forKey: .pixelHeight) ?? 0
        self.durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        self.waveformPeaks = try c.decodeIfPresent([Float].self, forKey: .waveformPeaks) ?? []
        self.sourceURL = try c.decodeIfPresent(String.self, forKey: .sourceURL)
        self.sourceDomain = try c.decodeIfPresent(String.self, forKey: .sourceDomain)
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.suggestedTags = try c.decodeIfPresent([String].self, forKey: .suggestedTags) ?? []
        self.aiDescription = try c.decodeIfPresent(String.self, forKey: .aiDescription)
        self.ocrText = try c.decodeIfPresent(String.self, forKey: .ocrText)
        self.dominantColors = try c.decodeIfPresent([LabColor].self, forKey: .dominantColors) ?? []
        self.rating = try c.decodeIfPresent(Int.self, forKey: .rating) ?? 0
        self.pinnedOffline = try c.decodeIfPresent(Bool.self, forKey: .pinnedOffline) ?? false
        self.isLocalOriginalCached = try c.decodeIfPresent(Bool.self, forKey: .isLocalOriginalCached) ?? false
        self.linkedOriginalPath = try c.decodeIfPresent(String.self, forKey: .linkedOriginalPath)
        self.isTrashed = try c.decodeIfPresent(Bool.self, forKey: .isTrashed) ?? false
        let now = Date()
        let created = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? now
        self.createdAt = created
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? created
        self.updatedHLC = try c.decodeIfPresent(Int64.self, forKey: .updatedHLC) ?? 0
        self.lastOpenedAt = try c.decodeIfPresent(Date.self, forKey: .lastOpenedAt)
        self.richMetadata = try c.decodeIfPresent(AssetRichMetadata.self, forKey: .richMetadata)
    }
}

public struct FolderRecord: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var parentID: UUID?
    public var driveFolderID: String?
    public var colorHex: String?
    public var customSymbol: String?
    public var sortOrder: Int
    public var assetCount: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        parentID: UUID? = nil,
        driveFolderID: String? = nil,
        colorHex: String? = nil,
        customSymbol: String? = nil,
        sortOrder: Int = 0,
        assetCount: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.parentID = parentID
        self.driveFolderID = driveFolderID
        self.colorHex = colorHex
        self.customSymbol = customSymbol
        self.sortOrder = sortOrder
        self.assetCount = assetCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.parentID = try c.decodeIfPresent(UUID.self, forKey: .parentID)
        self.driveFolderID = try c.decodeIfPresent(String.self, forKey: .driveFolderID)
        self.colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex)
        self.customSymbol = try c.decodeIfPresent(String.self, forKey: .customSymbol)
        self.sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
        self.assetCount = try c.decodeIfPresent(Int.self, forKey: .assetCount) ?? 0
        let now = Date()
        let created = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? now
        self.createdAt = created
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? created
    }
}

/// Cycle-safe, orphan-tolerant hierarchical tree node for `FolderRecord`,
/// shared across SwiftUI menus, AppKit `NSMenu`s, sidebar trees, and folder pickers.
public nonisolated struct FolderHierarchyNode: Hashable, Identifiable, Sendable {
    public let folder: FolderRecord
    public let depth: Int
    public let children: [FolderHierarchyNode]

    public var id: UUID { folder.id }
    public var hasChildren: Bool { !children.isEmpty }

    public init(folder: FolderRecord, depth: Int = 0, children: [FolderHierarchyNode] = []) {
        self.folder = folder
        self.depth = depth
        self.children = children
    }

    public static func sortedSiblings(_ items: [FolderRecord]) -> [FolderRecord] {
        items.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    public static func buildTree(from folders: [FolderRecord]) -> [FolderHierarchyNode] {
        let byParent = Dictionary(grouping: folders) { $0.parentID }
        let knownIDs = Set(folders.map(\.id))
        var visited = Set<UUID>()

        func makeNodes(for records: [FolderRecord], depth: Int) -> [FolderHierarchyNode] {
            var nodes: [FolderHierarchyNode] = []
            for folder in sortedSiblings(records) {
                guard visited.insert(folder.id).inserted else { continue }
                let childNodes = makeNodes(for: byParent[folder.id] ?? [], depth: depth + 1)
                nodes.append(FolderHierarchyNode(folder: folder, depth: depth, children: childNodes))
            }
            return nodes
        }

        let roots = folders.filter { folder in
            guard let pid = folder.parentID else { return true }
            return !knownIDs.contains(pid)
        }
        var forest = makeNodes(for: roots, depth: 0)

        let remaining = folders.filter { !visited.contains($0.id) }
        if !remaining.isEmpty {
            forest.append(contentsOf: makeNodes(for: remaining, depth: 0))
        }
        return forest
    }

    public static func flattened(from folders: [FolderRecord]) -> [FolderHierarchyNode] {
        func appendSubtree(_ nodes: [FolderHierarchyNode], into out: inout [FolderHierarchyNode]) {
            for node in nodes {
                out.append(node)
                appendSubtree(node.children, into: &out)
            }
        }
        var result: [FolderHierarchyNode] = []
        appendSubtree(buildTree(from: folders), into: &result)
        return result
    }

    public func contains(folderID: UUID?) -> Bool {
        guard let folderID else { return false }
        if folder.id == folderID { return true }
        return children.contains { $0.contains(folderID: folderID) }
    }
}

/// Ordered sections of the Single-Asset Inspector info tab, supporting persistent user drag-to-reorder.
public nonisolated enum InspectorInfoSection: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case previewIdentity
    case quickActions
    case colorsAndTags
    case notesAndOCR
    case aiGeneration
    case photoExif
    case videoSpecs
    case mediaSpecs
    case githubRepo
    case socialMediaExtract

    public var id: String { rawValue }

    public var defaultTitle: String {
        switch self {
        case .previewIdentity: "概览与标题"
        case .quickActions: "快捷操作"
        case .colorsAndTags: "色彩与标签"
        case .notesAndOCR: "备注与识别文本"
        case .aiGeneration: "AI 生图参数"
        case .photoExif: "拍摄参数"
        case .videoSpecs: "视频规格"
        case .mediaSpecs: "详细信息"
        case .githubRepo: "仓库信息"
        case .socialMediaExtract: "媒体提取"
        }
    }

    /// Conditional sections only appear when the selected asset carries matching metadata.
    public var isConditional: Bool {
        switch self {
        case .aiGeneration, .photoExif, .videoSpecs, .githubRepo, .socialMediaExtract:
            return true
        case .previewIdentity, .quickActions, .colorsAndTags, .notesAndOCR, .mediaSpecs:
            return false
        }
    }

    public static let defaultOrder: [InspectorInfoSection] = [
        .previewIdentity,
        .quickActions,
        .colorsAndTags,
        .notesAndOCR,
        .aiGeneration,
        .photoExif,
        .videoSpecs,
        .mediaSpecs,
        .githubRepo,
        .socialMediaExtract
    ]

    /// Sections collapsed by default to keep the Inspector focused and low-noise (`详细信息` folds until expanded).
    public static let defaultCollapsedSections: Set<InspectorInfoSection> = [
        .mediaSpecs
    ]

    /// Sections hidden by default (all visible until the user chooses to hide specific sections).
    public static let defaultHiddenSections: Set<InspectorInfoSection> = []

    /// Decodes a persisted raw section set safely, dropping unknown legacy/future identifiers.
    public static func normalizedSectionSet(from rawValues: [String]) -> Set<InspectorInfoSection> {
        var result = Set<InspectorInfoSection>()
        result.reserveCapacity(rawValues.count)
        for raw in rawValues {
            if let section = InspectorInfoSection(rawValue: raw) {
                result.insert(section)
            }
        }
        return result
    }
}

/// Ordered major sections of the left Sidebar, supporting persistent user drag-to-reorder
/// across both expanded and collapsed rail layouts.
public nonisolated enum SidebarSectionID: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case library
    case exploration
    case moodboards
    case smartFolders
    case folders
    case tags

    public var id: String { rawValue }

    public var defaultTitle: String {
        switch self {
        case .library: "素材库"
        case .exploration: "灵感发现"
        case .moodboards: "情绪板"
        case .smartFolders: "智能文件夹"
        case .folders: "文件夹"
        case .tags: "标签"
        }
    }

    public static let defaultOrder: [SidebarSectionID] = [
        .library,
        .exploration,
        .moodboards,
        .smartFolders,
        .folders,
        .tags
    ]

    public static func normalizedOrder(from rawValues: [String]) -> [SidebarSectionID] {
        var result: [SidebarSectionID] = []
        var seen = Set<SidebarSectionID>()
        for raw in rawValues {
            if let section = SidebarSectionID(rawValue: raw), seen.insert(section).inserted {
                result.append(section)
            }
        }
        for fallback in defaultOrder where seen.insert(fallback).inserted {
            result.append(fallback)
        }
        return result
    }

    public static func moving(
        _ dragged: SidebarSectionID,
        toTarget target: SidebarSectionID,
        in current: [SidebarSectionID]
    ) -> [SidebarSectionID] {
        let base = normalizedOrder(from: current.map(\.rawValue))
        guard dragged != target,
              let fromIdx = base.firstIndex(of: dragged),
              let toIdx = base.firstIndex(of: target) else {
            return base
        }
        var next = base
        let item = next.remove(at: fromIdx)
        next.insert(item, at: toIdx)
        return next
    }

    public static func stepping(
        _ section: SidebarSectionID,
        delta: Int,
        visible: [SidebarSectionID],
        in current: [SidebarSectionID]
    ) -> [SidebarSectionID] {
        guard delta != 0,
              let visibleIdx = visible.firstIndex(of: section) else {
            return normalizedOrder(from: current.map(\.rawValue))
        }
        let targetVisibleIdx = visibleIdx + (delta < 0 ? -1 : 1)
        guard visible.indices.contains(targetVisibleIdx) else {
            return normalizedOrder(from: current.map(\.rawValue))
        }
        return moving(section, toTarget: visible[targetVisibleIdx], in: current)
    }

    public static func movingToTop(
        _ section: SidebarSectionID,
        in current: [SidebarSectionID]
    ) -> [SidebarSectionID] {
        let base = normalizedOrder(from: current.map(\.rawValue))
        guard let idx = base.firstIndex(of: section), idx > 0 else { return base }
        var next = base
        let item = next.remove(at: idx)
        next.insert(item, at: 0)
        return next
    }

    public static func movingToBottom(
        _ section: SidebarSectionID,
        in current: [SidebarSectionID]
    ) -> [SidebarSectionID] {
        let base = normalizedOrder(from: current.map(\.rawValue))
        guard let idx = base.firstIndex(of: section), idx < base.count - 1 else { return base }
        var next = base
        let item = next.remove(at: idx)
        next.append(item)
        return next
    }
}

/// Platform-neutral MRU folder history powering `Ctrl+Tab` rapid bouncing between the two most recently opened folders.
public nonisolated struct RecentFolderHistory: Codable, Equatable, Sendable {
    public private(set) var folderIDs: [UUID]
    public let capacity: Int

    public init(folderIDs: [UUID] = [], capacity: Int = 16) {
        self.capacity = max(2, capacity)
        var seen = Set<UUID>()
        var unique: [UUID] = []
        for id in folderIDs where seen.insert(id).inserted {
            unique.append(id)
            if unique.count >= self.capacity { break }
        }
        self.folderIDs = unique
    }

    public mutating func recordVisit(_ folderID: UUID) {
        if folderIDs.first == folderID { return }
        var next = folderIDs.filter { $0 != folderID }
        next.insert(folderID, at: 0)
        if next.count > capacity {
            next = Array(next.prefix(capacity))
        }
        folderIDs = next
    }

    /// Resolves the target folder for `Ctrl+Tab`:
    /// - When currently inside `activeFolderID`, returns the other most recently opened valid folder.
    /// - When outside folders (`activeFolderID == nil`), returns the most recently opened valid folder.
    public func nextToggleTarget(activeFolderID: UUID?, validFolderIDs: Set<UUID>) -> UUID? {
        let validHistory = folderIDs.filter { validFolderIDs.contains($0) }
        if let activeFolderID {
            return validHistory.first(where: { $0 != activeFolderID })
        }
        return validHistory.first
    }
}

nonisolated extension InspectorInfoSection {

    /// Restores a persisted raw order while deduplicating and appending any newly introduced sections.
    public static func normalizedOrder(from rawValues: [String]) -> [InspectorInfoSection] {
        var result: [InspectorInfoSection] = []
        var seen = Set<InspectorInfoSection>()
        for raw in rawValues {
            if let section = InspectorInfoSection(rawValue: raw), seen.insert(section).inserted {
                result.append(section)
            }
        }
        for fallback in defaultOrder where seen.insert(fallback).inserted {
            result.append(fallback)
        }
        return result
    }

    public static func moving(
        _ dragged: InspectorInfoSection,
        toTarget target: InspectorInfoSection,
        in order: [InspectorInfoSection]
    ) -> [InspectorInfoSection] {
        var next = order
        guard dragged != target,
              let fromIdx = next.firstIndex(of: dragged),
              let toIdx = next.firstIndex(of: target) else {
            return order
        }
        let item = next.remove(at: fromIdx)
        next.insert(item, at: toIdx)
        return next
    }

    public static func movingToTop(
        _ section: InspectorInfoSection,
        in order: [InspectorInfoSection]
    ) -> [InspectorInfoSection] {
        var next = order
        guard let idx = next.firstIndex(of: section), idx != 0 else { return order }
        let item = next.remove(at: idx)
        next.insert(item, at: 0)
        return next
    }

    public static func movingToBottom(
        _ section: InspectorInfoSection,
        in order: [InspectorInfoSection]
    ) -> [InspectorInfoSection] {
        var next = order
        guard let idx = next.firstIndex(of: section), idx != next.count - 1 else { return order }
        let item = next.remove(at: idx)
        next.append(item)
        return next
    }

    /// Moves `section` up (`delta < 0`) or down (`delta > 0`) to swap past its nearest currently-visible neighbor,
    /// so hidden sections (e.g. EXIF on screenshots) never cause a no-op click.
    public static func stepping(
        _ section: InspectorInfoSection,
        delta: Int,
        visible: [InspectorInfoSection],
        in order: [InspectorInfoSection]
    ) -> [InspectorInfoSection] {
        guard delta != 0,
              let visIdx = visible.firstIndex(of: section) else { return order }
        let targetVisIdx = visIdx + (delta > 0 ? 1 : -1)
        guard visible.indices.contains(targetVisIdx) else { return order }
        return moving(section, toTarget: visible[targetVisIdx], in: order)
    }
}

public struct TagCount: Codable, Hashable, Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public let count: Int

    public init(name: String, count: Int) {
        self.name = name
        self.count = count
    }
}

public struct SmartFolderRule: Codable, Hashable, Sendable {
    public enum MatchMode: String, Codable, CaseIterable, Hashable, Sendable {
        case all
        case any

        public var localizedLabel: String {
            switch self {
            case .all: "满足全部条件"
            case .any: "满足任一条件"
            }
        }
    }

    public var matchMode: MatchMode
    public var tags: [String]
    public var descriptionQuery: String
    public var colorHexes: [String]
    public var colorTolerance: Double
    public var mediaKinds: [MediaKind]
    public var minRating: Int

    public init(
        matchMode: MatchMode = .all,
        tags: [String] = [],
        descriptionQuery: String = "",
        colorHexes: [String] = [],
        colorTolerance: Double = 24.0,
        mediaKinds: [MediaKind] = [],
        minRating: Int = 0
    ) {
        self.matchMode = matchMode
        self.tags = tags
        self.descriptionQuery = descriptionQuery
        self.colorHexes = colorHexes
        self.colorTolerance = colorTolerance
        self.mediaKinds = mediaKinds
        self.minRating = minRating
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.matchMode = try c.decodeIfPresent(MatchMode.self, forKey: .matchMode) ?? .all
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.descriptionQuery = try c.decodeIfPresent(String.self, forKey: .descriptionQuery) ?? ""
        self.colorHexes = try c.decodeIfPresent([String].self, forKey: .colorHexes) ?? []
        self.colorTolerance = try c.decodeIfPresent(Double.self, forKey: .colorTolerance) ?? 24.0
        self.mediaKinds = try c.decodeIfPresent([MediaKind].self, forKey: .mediaKinds) ?? []
        self.minRating = try c.decodeIfPresent(Int.self, forKey: .minRating) ?? 0
    }

    public var hasAnyCondition: Bool {
        !tags.isEmpty
            || !descriptionQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !colorHexes.isEmpty
            || !mediaKinds.isEmpty
            || minRating > 0
    }

    /// Evaluates whether a non-trashed asset satisfies this smart folder rule.
    public func matches(_ asset: AssetRecord) -> Bool {
        guard !asset.isTrashed else { return false }
        var hasCondition = false

        // 1. Zero-allocation O(1) checks first so `.all` short-circuits immediately.
        if minRating > 0 {
            hasCondition = true
            let passed = asset.rating >= minRating
            if matchMode == .all {
                if !passed { return false }
            } else if passed {
                return true
            }
        }

        if !mediaKinds.isEmpty {
            hasCondition = true
            let passed = asset.matchesMediaKindFilter(mediaKinds)
            if matchMode == .all {
                if !passed { return false }
            } else if passed {
                return true
            }
        }

        // 2. Tags check without allocating intermediate Sets or lowercased Arrays.
        if !tags.isEmpty {
            var activeTagCount = 0
            var allMatched = true
            var anyMatched = false
            for rawTag in tags {
                let cleanTag = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanTag.isEmpty else { continue }
                activeTagCount += 1
                let matched = !asset.tags.isEmpty && asset.tags.contains { candidate in
                    Self.trimmedCaseInsensitiveEquals(candidate, cleanTag)
                }
                if matched {
                    anyMatched = true
                    if matchMode == .any { break }
                } else {
                    allMatched = false
                    if matchMode == .all { break }
                }
            }
            if activeTagCount > 0 {
                hasCondition = true
                let passed = matchMode == .all ? allMatched : anyMatched
                if matchMode == .all {
                    if !passed { return false }
                } else if passed {
                    return true
                }
            }
        }

        // 3. Description / metadata text query without concatenating an 8-field haystack string.
        if !descriptionQuery.isEmpty {
            let trimmedQuery = descriptionQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedQuery.isEmpty {
                hasCondition = true
                let passed = Self.matchesDescriptionTokens(trimmedQuery, in: asset)
                if matchMode == .all {
                    if !passed { return false }
                } else if passed {
                    return true
                }
            }
        }

        // 4. CIELAB color proximity using squared Euclidean distance (skips `LabColor.fromHex` if asset has no colors).
        if !colorHexes.isEmpty {
            var hasActiveColor = false
            var matchedColor = false
            let tol = max(4.0, colorTolerance)
            let tolSq = tol * tol
            for rawHex in colorHexes {
                let cleanHex = rawHex.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanHex.isEmpty else { continue }
                hasActiveColor = true
                if asset.dominantColors.isEmpty { break }
                let target = LabColor.fromHex(cleanHex)
                if asset.dominantColors.contains(where: { $0.deltaESquared(to: target) <= tolSq }) {
                    matchedColor = true
                    break
                }
            }
            if hasActiveColor {
                hasCondition = true
                if matchMode == .all {
                    if !matchedColor { return false }
                } else if matchedColor {
                    return true
                }
            }
        }

        return matchMode == .all ? hasCondition : false
    }

    private static func trimmedCaseInsensitiveEquals(_ lhs: String, _ rhsTrimmed: String) -> Bool {
        let lhsTrimmed = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let lhsUTF8 = lhsTrimmed.utf8
        let rhsUTF8 = rhsTrimmed.utf8
        if lhsUTF8.count == rhsUTF8.count {
            var allASCII = true
            var eq = true
            var li = lhsUTF8.startIndex
            var ri = rhsUTF8.startIndex
            while li < lhsUTF8.endIndex {
                let lb = lhsUTF8[li]
                let rb = rhsUTF8[ri]
                if lb >= 0x80 || rb >= 0x80 {
                    allASCII = false
                    break
                }
                let lf = (lb >= 0x41 && lb <= 0x5A) ? (lb &+ 32) : lb
                let rf = (rb >= 0x41 && rb <= 0x5A) ? (rb &+ 32) : rb
                if lf != rf {
                    eq = false
                    break
                }
                li = lhsUTF8.index(after: li)
                ri = rhsUTF8.index(after: ri)
            }
            if allASCII { return eq }
        }
        return lhsTrimmed.lowercased() == rhsTrimmed.lowercased()
    }

    private static func fieldContainsCaseInsensitive(_ field: String?, token: Substring) -> Bool {
        guard let field, !field.isEmpty else { return false }
        return field.range(of: token, options: .caseInsensitive) != nil
    }

    private static func matchesDescriptionTokens(_ trimmedQuery: String, in asset: AssetRecord) -> Bool {
        let repo = asset.richMetadata?.githubRepo
        let post = asset.richMetadata?.socialPost
        let clips = asset.richMetadata?.videoClipAnnotations ?? []
        func assetContains(_ token: Substring) -> Bool {
            fieldContainsCaseInsensitive(asset.title, token: token)
                || fieldContainsCaseInsensitive(asset.notes, token: token)
                || fieldContainsCaseInsensitive(asset.aiDescription, token: token)
                || fieldContainsCaseInsensitive(asset.ocrText, token: token)
                || fieldContainsCaseInsensitive(repo?.fullName, token: token)
                || fieldContainsCaseInsensitive(repo?.description, token: token)
                || fieldContainsCaseInsensitive(post?.authorName, token: token)
                || fieldContainsCaseInsensitive(post?.bodyText, token: token)
                || clips.contains {
                    fieldContainsCaseInsensitive($0.title, token: token)
                        || fieldContainsCaseInsensitive($0.note, token: token)
                }
        }
        if !trimmedQuery.contains(where: \.isWhitespace) {
            return assetContains(trimmedQuery[...])
        }
        for token in trimmedQuery.split(whereSeparator: \.isWhitespace) {
            if !assetContains(token) { return false }
        }
        return true
    }
}

public struct SmartFolderRecord: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var colorHex: String?
    public var rule: SmartFolderRule
    public var sortOrder: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        colorHex: String? = nil,
        rule: SmartFolderRule = SmartFolderRule(),
        sortOrder: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.rule = rule
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex)
        self.rule = try c.decodeIfPresent(SmartFolderRule.self, forKey: .rule) ?? SmartFolderRule()
        self.sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
        let now = Date()
        let created = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? now
        self.createdAt = created
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? created
    }
}

public enum SortOrder: String, Codable, CaseIterable, Hashable, Sendable {
    case newest
    case custom
    case oldest
    case nameAsc
    case ratingDesc
    case fileSizeDesc
    case relevance

    public var localizedLabel: String {
        switch self {
        case .newest: "最新添加"
        case .custom: "自定义"
        case .oldest: "最早添加"
        case .nameAsc: "名称 A→Z"
        case .ratingDesc: "评分最高"
        case .fileSizeDesc: "文件最大"
        case .relevance: "最相关"
        }
    }
}

public enum GalleryLayoutMode: String, Codable, CaseIterable, Hashable, Sendable {
    case verticalMasonry
    case horizontalJustified
    case galleryFilmstrip
    case ringGallery
    case compactList

    public var localizedLabel: String {
        switch self {
        case .verticalMasonry: "纵向瀑布流"
        case .horizontalJustified: "横向瀑布流"
        case .galleryFilmstrip: "画廊视图"
        case .ringGallery: "环形画廊"
        case .compactList: "紧凑视图"
        }
    }
}

public enum SidebarDestination: Hashable, Sendable {
    case allItems
    case inbox
    case pinterest
    case moodboardsHome
    case moodboard(UUID)
    case untagged
    case recent
    case trash
    case folder(UUID)
    case smartFolder(UUID)
    case tag(String)
}

public struct FilterCriteria: Codable, Hashable, Sendable {
    public var searchQuery: String
    public var kinds: Set<MediaKind>
    public var selectedColorHex: String?
    public var colorTolerance: Double
    public var shape: AspectShape?
    public var minRating: Int
    public var tags: Set<String>
    public var folderID: UUID?
    public var includeSubfolders: Bool
    public var onlyInbox: Bool
    public var onlyUntagged: Bool
    public var onlyRecentDays: Int?
    public var onlyPinnedOffline: Bool
    public var includeTrashed: Bool
    public var onlyTrashed: Bool
    public var sortBy: SortOrder

    public init(
        searchQuery: String = "",
        kinds: Set<MediaKind> = [],
        selectedColorHex: String? = nil,
        colorTolerance: Double = 28.0,
        shape: AspectShape? = nil,
        minRating: Int = 0,
        tags: Set<String> = [],
        folderID: UUID? = nil,
        includeSubfolders: Bool = false,
        onlyInbox: Bool = false,
        onlyUntagged: Bool = false,
        onlyRecentDays: Int? = nil,
        onlyPinnedOffline: Bool = false,
        includeTrashed: Bool = false,
        onlyTrashed: Bool = false,
        sortBy: SortOrder = .newest
    ) {
        self.searchQuery = searchQuery
        self.kinds = kinds
        self.selectedColorHex = selectedColorHex
        self.colorTolerance = colorTolerance
        self.shape = shape
        self.minRating = minRating
        self.tags = tags
        self.folderID = folderID
        self.includeSubfolders = includeSubfolders
        self.onlyInbox = onlyInbox
        self.onlyUntagged = onlyUntagged
        self.onlyRecentDays = onlyRecentDays
        self.onlyPinnedOffline = onlyPinnedOffline
        self.includeTrashed = includeTrashed
        self.onlyTrashed = onlyTrashed
        self.sortBy = sortBy
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.searchQuery = try c.decodeIfPresent(String.self, forKey: .searchQuery) ?? ""
        self.kinds = try c.decodeIfPresent(Set<MediaKind>.self, forKey: .kinds) ?? []
        self.selectedColorHex = try c.decodeIfPresent(String.self, forKey: .selectedColorHex)
        self.colorTolerance = try c.decodeIfPresent(Double.self, forKey: .colorTolerance) ?? 28.0
        self.shape = try c.decodeIfPresent(AspectShape.self, forKey: .shape)
        self.minRating = try c.decodeIfPresent(Int.self, forKey: .minRating) ?? 0
        self.tags = try c.decodeIfPresent(Set<String>.self, forKey: .tags) ?? []
        self.folderID = try c.decodeIfPresent(UUID.self, forKey: .folderID)
        self.includeSubfolders = try c.decodeIfPresent(Bool.self, forKey: .includeSubfolders) ?? false
        self.onlyInbox = try c.decodeIfPresent(Bool.self, forKey: .onlyInbox) ?? false
        self.onlyUntagged = try c.decodeIfPresent(Bool.self, forKey: .onlyUntagged) ?? false
        self.onlyRecentDays = try c.decodeIfPresent(Int.self, forKey: .onlyRecentDays)
        self.onlyPinnedOffline = try c.decodeIfPresent(Bool.self, forKey: .onlyPinnedOffline) ?? false
        self.includeTrashed = try c.decodeIfPresent(Bool.self, forKey: .includeTrashed) ?? false
        self.onlyTrashed = try c.decodeIfPresent(Bool.self, forKey: .onlyTrashed) ?? false
        self.sortBy = try c.decodeIfPresent(SortOrder.self, forKey: .sortBy) ?? .newest
    }

    public var hasActiveVisualFilters: Bool {
        !kinds.isEmpty
            || selectedColorHex != nil
            || shape != nil
            || minRating > 0
            || !tags.isEmpty
            || onlyPinnedOffline
    }

    public mutating func clearVisualFilters() {
        kinds.removeAll()
        selectedColorHex = nil
        shape = nil
        minRating = 0
        tags.removeAll()
        onlyPinnedOffline = false
    }

    /// Verifies whether a candidate stack primary asset may represent a Version Stack inside this filter's scope.
    /// Prevents cross-scope ghost cards (such as substituting a filed `folderID != nil` primary into an `onlyInbox` query).
    public func isCompatibleWithFoldedPrimary(
        _ candidate: AssetRecord,
        allowedFolderSubtreeIDs: Set<UUID>? = nil
    ) -> Bool {
        if onlyTrashed {
            guard candidate.isTrashed else { return false }
        } else if !includeTrashed {
            guard !candidate.isTrashed else { return false }
        }
        if onlyInbox {
            guard candidate.folderID == nil && !candidate.isTrashed else { return false }
        }
        if let folderID {
            if let allowedFolderSubtreeIDs {
                guard let fid = candidate.folderID, allowedFolderSubtreeIDs.contains(fid) else { return false }
            } else {
                guard candidate.folderID == folderID else { return false }
            }
        }
        if !kinds.isEmpty && !candidate.matchesMediaKindFilter(kinds) { return false }
        if onlyUntagged && candidate.tags.contains(where: { !$0.isEmpty }) {
            return false
        }
        if onlyPinnedOffline && !candidate.pinnedOffline {
            return false
        }
        return true
    }
}

public extension AssetRecord {
    /// The readable, filesystem-safe name used when storing and exporting this original.
    package var originalStorageFileName: String {
        MediaPipeline.storageFileName(for: fileName)
    }

    var prefersExternalOpenOnDoubleClick: Bool {
        mediaKind == .designFile || (mediaKind == .document && (fileName as NSString).pathExtension.lowercased() != "pdf")
    }

    func originalFileName(forTitle title: String) -> String {
        let ext = (fileName as NSString).pathExtension
        return MediaPipeline.storageFileName(for: ext.isEmpty ? title : "\(title).\(ext)")
    }

    /// Matches the video bookmark conditions used by the library's SQL media-kind filter.
    var isVideoBookmark: Bool {
        guard mediaKind == .webBookmark else { return false }
        let post = richMetadata?.socialPost
        let platform = post?.platform.rawValue.lowercased()
        return post?.hasVideo == true || platform == "youtube" || platform == "bilibili"
            || richMetadata?.webPage?.hasVideo == true
    }

    func matchesMediaKindFilter<C: Collection>(_ kinds: C) -> Bool where C.Element == MediaKind {
        kinds.contains(mediaKind) || (kinds.contains(.video) && isVideoBookmark)
    }

    /// Collapses non-trashed assets sharing `richMetadata.versionStack.groupID` into a single representative,
    /// substituting `cachedPrimaryByGroupID[gid]` ONLY when compatible with `criteria` (falling back to
    /// `AssetVersionStackMetadata.resolvePrimaryAsset(in: inListGroupMembers)` otherwise).
    static func foldVersionStacks(
        _ list: [AssetRecord],
        onlyTrashed: Bool = false,
        criteria: FilterCriteria? = nil,
        cachedPrimaryByGroupID: [UUID: AssetRecord] = [:],
        allowedFolderSubtreeIDs: Set<UUID>? = nil,
        additionalCompatibilityPredicate: ((AssetRecord) -> Bool)? = nil
    ) -> [AssetRecord] {
        guard !onlyTrashed, !list.isEmpty else { return list }
        var localGroups: [UUID: [AssetRecord]]? = nil
        var seenGroups = Set<UUID>()
        var result: [AssetRecord] = []
        result.reserveCapacity(list.count)

        for asset in list {
            if asset.isTrashed {
                result.append(asset)
                continue
            }
            guard let gid = asset.richMetadata?.versionStack?.groupID else {
                result.append(asset)
                continue
            }
            guard seenGroups.insert(gid).inserted else {
                continue
            }
            if let cachedPrimary = cachedPrimaryByGroupID[gid],
               !cachedPrimary.isTrashed,
               (criteria?.isCompatibleWithFoldedPrimary(cachedPrimary, allowedFolderSubtreeIDs: allowedFolderSubtreeIDs) ?? true),
               (additionalCompatibilityPredicate?(cachedPrimary) ?? true) {
                result.append(cachedPrimary)
            } else {
                if localGroups == nil {
                    var built: [UUID: [AssetRecord]] = [:]
                    for item in list where !item.isTrashed {
                        if let g = item.richMetadata?.versionStack?.groupID {
                            built[g, default: []].append(item)
                        }
                    }
                    localGroups = built
                }
                let primary = localGroups?[gid].flatMap { AssetVersionStackMetadata.resolvePrimaryAsset(in: $0) } ?? asset
                result.append(primary)
            }
        }
        return result
    }
}

public enum FolderAssignment: Codable, Hashable, Sendable {
    case unchanged
    case inbox
    case folder(UUID)
}

public struct AssetBatchPatch: Codable, Hashable, Sendable {
    public var assetIDs: [UUID]
    public var title: String?
    public var notes: String?
    public var sourceURL: String?
    public var rating: Int?
    public var addTags: [String]
    public var removeTags: [String]
    public var acceptSuggestedTags: Bool
    public var dismissSuggestedTags: [String]
    public var folderAssignment: FolderAssignment
    public var pinnedOffline: Bool?
    public var isTrashed: Bool?
    public var propagateToVersionStack: Bool

    public init(
        assetIDs: [UUID],
        title: String? = nil,
        notes: String? = nil,
        sourceURL: String? = nil,
        rating: Int? = nil,
        addTags: [String] = [],
        removeTags: [String] = [],
        acceptSuggestedTags: Bool = false,
        dismissSuggestedTags: [String] = [],
        folderAssignment: FolderAssignment = .unchanged,
        pinnedOffline: Bool? = nil,
        isTrashed: Bool? = nil,
        propagateToVersionStack: Bool = true
    ) {
        self.assetIDs = assetIDs
        self.title = title
        self.notes = notes
        self.sourceURL = sourceURL
        self.rating = rating
        self.addTags = addTags
        self.removeTags = removeTags
        self.acceptSuggestedTags = acceptSuggestedTags
        self.dismissSuggestedTags = dismissSuggestedTags
        self.folderAssignment = folderAssignment
        self.pinnedOffline = pinnedOffline
        self.isTrashed = isTrashed
        self.propagateToVersionStack = propagateToVersionStack
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        assetIDs = try c.decode([UUID].self, forKey: .assetIDs)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        sourceURL = try c.decodeIfPresent(String.self, forKey: .sourceURL)
        rating = try c.decodeIfPresent(Int.self, forKey: .rating)
        addTags = try c.decodeIfPresent([String].self, forKey: .addTags) ?? []
        removeTags = try c.decodeIfPresent([String].self, forKey: .removeTags) ?? []
        acceptSuggestedTags = try c.decodeIfPresent(Bool.self, forKey: .acceptSuggestedTags) ?? false
        dismissSuggestedTags = try c.decodeIfPresent([String].self, forKey: .dismissSuggestedTags) ?? []
        folderAssignment = try c.decodeIfPresent(FolderAssignment.self, forKey: .folderAssignment) ?? .unchanged
        pinnedOffline = try c.decodeIfPresent(Bool.self, forKey: .pinnedOffline)
        isTrashed = try c.decodeIfPresent(Bool.self, forKey: .isTrashed)
        propagateToVersionStack = try c.decodeIfPresent(Bool.self, forKey: .propagateToVersionStack) ?? true
    }
}

/// Structured outcome of a user-facing guarded permanent-delete operation.
public struct PermanentDeleteResult: Equatable, Hashable, Codable, Sendable {
    public let deletedIDs: [UUID]
    public let skippedNonTrashedIDs: [UUID]
    public let missingIDs: [UUID]

    public init(
        deletedIDs: [UUID] = [],
        skippedNonTrashedIDs: [UUID] = [],
        missingIDs: [UUID] = []
    ) {
        self.deletedIDs = deletedIDs
        self.skippedNonTrashedIDs = skippedNonTrashedIDs
        self.missingIDs = missingIDs
    }

    public var deletedCount: Int { deletedIDs.count }
    public var skippedNonTrashedCount: Int { skippedNonTrashedIDs.count }
    public var missingCount: Int { missingIDs.count }
    public var skippedCount: Int { skippedNonTrashedIDs.count + missingIDs.count }
}

public enum QuickJumpKind: String, Codable, Hashable, Sendable {
    case folder
    case moodboard
    case tag
    case asset
}

public struct QuickJumpMatch: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let kind: QuickJumpKind
    public let title: String
    public let subtitle: String
    public let targetUUID: UUID?
    public let tagName: String?
    public let score: Double

    public init(
        id: String,
        kind: QuickJumpKind,
        title: String,
        subtitle: String,
        targetUUID: UUID? = nil,
        tagName: String? = nil,
        score: Double
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.targetUUID = targetUUID
        self.tagName = tagName
        self.score = score
    }
}

public struct ScoredAsset: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID { asset.id }
    public let asset: AssetRecord
    public let score: Double
    public let matchReasons: [String]

    public init(asset: AssetRecord, score: Double, matchReasons: [String] = []) {
        self.asset = asset
        self.score = score
        self.matchReasons = matchReasons
    }
}

public struct FolderSuggestion: Codable, Hashable, Sendable {
    public let folderID: UUID
    public let folderName: String
    public let confidence: Double
    public let reason: String

    public init(folderID: UUID, folderName: String, confidence: Double, reason: String) {
        self.folderID = folderID
        self.folderName = folderName
        self.confidence = confidence
        self.reason = reason
    }
}
