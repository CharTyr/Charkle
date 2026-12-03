import Foundation

public enum CaptureInput: Hashable, Sendable {
    case fileURL(URL)
    case linkedFileURL(URL)
    case imageData(Data, suggestedName: String, sourceURL: String?)
    case webURL(URL, title: String?, notes: String?)
    case textSnippet(title: String, text: String, sourceURL: String?)
    case colorSwatch(hex: String, title: String?)
    case socialBookmark(SocialPostMetadata, coverImageData: Data? = nil, tags: [String] = [])
}

public enum ThumbnailTier: String, Codable, Hashable, Sendable {
    case grid520
    case preview1400
}

public struct CacheStats: Codable, Hashable, Sendable {
    public var thumbnailBytes: Int64
    public var originalCacheBytes: Int64
    public var pinnedOfflineBytes: Int64
    public var budgetBytes: Int64
    public var cachedOriginalCount: Int
    public var pinnedAssetCount: Int
    public var downloadedVideoBytes: Int64
    public var downloadedVideoCount: Int
    public var reclaimableVideoBytes: Int64
    public var reclaimableVideoCount: Int

    public init(
        thumbnailBytes: Int64 = 0,
        originalCacheBytes: Int64 = 0,
        pinnedOfflineBytes: Int64 = 0,
        budgetBytes: Int64 = 10 * 1024 * 1024 * 1024,
        cachedOriginalCount: Int = 0,
        pinnedAssetCount: Int = 0,
        downloadedVideoBytes: Int64 = 0,
        downloadedVideoCount: Int = 0,
        reclaimableVideoBytes: Int64 = 0,
        reclaimableVideoCount: Int = 0
    ) {
        self.thumbnailBytes = thumbnailBytes
        self.originalCacheBytes = originalCacheBytes
        self.pinnedOfflineBytes = pinnedOfflineBytes
        self.budgetBytes = budgetBytes
        self.cachedOriginalCount = cachedOriginalCount
        self.pinnedAssetCount = pinnedAssetCount
        self.downloadedVideoBytes = downloadedVideoBytes
        self.downloadedVideoCount = downloadedVideoCount
        self.reclaimableVideoBytes = reclaimableVideoBytes
        self.reclaimableVideoCount = reclaimableVideoCount
    }

    private enum CodingKeys: String, CodingKey {
        case thumbnailBytes, originalCacheBytes, pinnedOfflineBytes, budgetBytes
        case cachedOriginalCount, pinnedAssetCount
        case downloadedVideoBytes, downloadedVideoCount, reclaimableVideoBytes, reclaimableVideoCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        thumbnailBytes = try c.decodeIfPresent(Int64.self, forKey: .thumbnailBytes) ?? 0
        originalCacheBytes = try c.decodeIfPresent(Int64.self, forKey: .originalCacheBytes) ?? 0
        pinnedOfflineBytes = try c.decodeIfPresent(Int64.self, forKey: .pinnedOfflineBytes) ?? 0
        budgetBytes = try c.decodeIfPresent(Int64.self, forKey: .budgetBytes) ?? (10 * 1024 * 1024 * 1024)
        cachedOriginalCount = try c.decodeIfPresent(Int.self, forKey: .cachedOriginalCount) ?? 0
        pinnedAssetCount = try c.decodeIfPresent(Int.self, forKey: .pinnedAssetCount) ?? 0
        downloadedVideoBytes = try c.decodeIfPresent(Int64.self, forKey: .downloadedVideoBytes) ?? 0
        downloadedVideoCount = try c.decodeIfPresent(Int.self, forKey: .downloadedVideoCount) ?? 0
        reclaimableVideoBytes = try c.decodeIfPresent(Int64.self, forKey: .reclaimableVideoBytes) ?? 0
        reclaimableVideoCount = try c.decodeIfPresent(Int.self, forKey: .reclaimableVideoCount) ?? 0
    }
}

/// Storage lifecycle policy when binding a downloaded video onto a `webBookmark` asset.
public enum VideoBookmarkStoragePolicy: String, Codable, CaseIterable, Hashable, Sendable {
    /// Stored as reclaimable temporary video cache (`pinnedOffline = false`).
    case temporaryCache
    /// Explicitly pinned offline (`pinnedOffline = true`), excluded from automatic LRU reclamation.
    case pinOffline
}

/// Summary row of a video bookmark holding a locally cached downloaded video file.
public struct DownloadedVideoCacheItem: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID { assetID }
    public var assetID: UUID
    public var title: String
    public var platformLabel: String
    public var fileName: String
    public var fileSizeBytes: Int64
    public var durationSeconds: Double?
    public var pinnedOffline: Bool
    public var clipCount: Int
    public var sourceURL: String?

    public init(
        assetID: UUID,
        title: String,
        platformLabel: String,
        fileName: String,
        fileSizeBytes: Int64,
        durationSeconds: Double? = nil,
        pinnedOffline: Bool,
        clipCount: Int,
        sourceURL: String? = nil
    ) {
        self.assetID = assetID
        self.title = title
        self.platformLabel = platformLabel
        self.fileName = fileName
        self.fileSizeBytes = fileSizeBytes
        self.durationSeconds = durationSeconds
        self.pinnedOffline = pinnedOffline
        self.clipCount = clipCount
        self.sourceURL = sourceURL
    }
}

/// Summary returned after releasing local downloaded video files back to lightweight zero-download bookmarks.
public struct ReleaseLocalVideoReport: Codable, Hashable, Sendable {
    public var releasedAssetIDs: [UUID]
    public var freedBytes: Int64
    public var skippedPinnedCount: Int
    public var skippedUnsupportedCount: Int
    public var skippedPlayingCount: Int
    public var cacheStats: CacheStats

    public var releasedCount: Int { releasedAssetIDs.count }

    public init(
        releasedAssetIDs: [UUID] = [],
        freedBytes: Int64 = 0,
        skippedPinnedCount: Int = 0,
        skippedUnsupportedCount: Int = 0,
        cacheStats: CacheStats = CacheStats(),
        skippedPlayingCount: Int = 0
    ) {
        self.releasedAssetIDs = releasedAssetIDs
        self.freedBytes = freedBytes
        self.skippedPinnedCount = skippedPinnedCount
        self.skippedUnsupportedCount = skippedUnsupportedCount
        self.skippedPlayingCount = skippedPlayingCount
        self.cacheStats = cacheStats
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        releasedAssetIDs = try values.decode([UUID].self, forKey: .releasedAssetIDs)
        freedBytes = try values.decode(Int64.self, forKey: .freedBytes)
        skippedPinnedCount = try values.decode(Int.self, forKey: .skippedPinnedCount)
        skippedUnsupportedCount = try values.decode(Int.self, forKey: .skippedUnsupportedCount)
        skippedPlayingCount = try values.decodeIfPresent(Int.self, forKey: .skippedPlayingCount) ?? 0
        cacheStats = try values.decode(CacheStats.self, forKey: .cacheStats)
    }

}

public enum QuickLookPreviewMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case fillLeft
    case cinema

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .fillLeft: "左侧放大"
        case .cinema: "影院模式"
        }
    }

    public var symbolName: String {
        switch self {
        case .fillLeft: "rectangle.split.2x1"
        case .cinema: "arrow.up.left.and.arrow.down.right"
        }
    }
}

public enum QuickLookFormatKey: String, CaseIterable, Codable, Sendable, Identifiable {
    case videoBookmark
    case localVideo
    case image
    case socialPost
    case webBookmark
    case document
    case audio
    case model3D

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .videoBookmark: "视频书签"
        case .localVideo: "本地视频"
        case .image: "图片与设计稿"
        case .socialPost: "社交帖子"
        case .webBookmark: "网页书签"
        case .document: "文档与 PDF"
        case .audio: "音频"
        case .model3D: "3D 模型"
        }
    }

    public static func classify(_ asset: AssetRecord) -> QuickLookFormatKey {
        if asset.mediaKind == .video {
            return .localVideo
        }
        if asset.hasPlayableBoundVideo {
            return .videoBookmark
        }
        if let post = asset.richMetadata?.socialPost {
            return post.isZeroDownloadVideoBookmark ? .videoBookmark : .socialPost
        }
        if asset.mediaKind == .webBookmark {
            if let web = asset.richMetadata?.webPage,
               web.hasVideo || web.attachments.contains(where: { $0.kind == .video }) {
                return .videoBookmark
            }
            if let url = asset.externalWebURL, VideoPlatformResolver.embedPlayer(for: url) != nil {
                return .videoBookmark
            }
            return .webBookmark
        }
        switch asset.mediaKind {
        case .image, .animatedImage, .designFile:
            return .image
        case .document:
            return .document
        case .audio:
            return .audio
        case .model3D:
            return .model3D
        case .video:
            return .localVideo
        case .webBookmark:
            return .webBookmark
        }
    }
}

public enum QuickLookFormatRule: String, CaseIterable, Codable, Sendable, Identifiable {
    case global
    case fillLeft
    case cinema

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .global: "跟随全局"
        case .fillLeft: "左侧放大"
        case .cinema: "影院模式"
        }
    }
}

public struct QuickLookPreviewPreferences: Equatable, Codable, Sendable {
    public var globalMode: QuickLookPreviewMode
    public var formatModes: [QuickLookFormatKey: QuickLookFormatRule]
    public var autoPlayVideo: Bool

    public init(
        globalMode: QuickLookPreviewMode = .fillLeft,
        formatModes: [QuickLookFormatKey: QuickLookFormatRule] = [:],
        autoPlayVideo: Bool = false
    ) {
        self.globalMode = globalMode
        self.formatModes = formatModes
        self.autoPlayVideo = autoPlayVideo
    }

    public func rule(for format: QuickLookFormatKey) -> QuickLookFormatRule {
        formatModes[format] ?? .global
    }

    public mutating func setRule(_ rule: QuickLookFormatRule, for format: QuickLookFormatKey) {
        if rule == .global {
            formatModes.removeValue(forKey: format)
        } else {
            formatModes[format] = rule
        }
    }

    public func resolvedMode(for asset: AssetRecord) -> QuickLookPreviewMode {
        switch rule(for: QuickLookFormatKey.classify(asset)) {
        case .global: globalMode
        case .fillLeft: .fillLeft
        case .cinema: .cinema
        }
    }
}

public enum CloudAIProviderKind: String, Codable, CaseIterable, Hashable, Sendable {
    case disabled
    case chatGPTSubscription
    case gemini
    case openAICompatible

    public var localizedLabel: String {
        switch self {
        case .disabled: "关闭（仅本机）"
        case .chatGPTSubscription: "ChatGPT 订阅账号"
        case .gemini: "Google Gemini"
        case .openAICompatible: "自定义兼容服务"
        }
    }
}

public enum ChatGPTConnectionStatus: String, Codable, Hashable, Sendable {
    case disconnected
    case connected
    case reauthRequired
}

public struct ChatGPTAccountSession: Codable, Hashable, Sendable {
    public var status: ChatGPTConnectionStatus
    public var sharingEnabled: Bool
    public var email: String?
    public var name: String?
    public var subject: String?
    public var lastUpdatedAt: Date?

    public init(
        status: ChatGPTConnectionStatus = .disconnected,
        sharingEnabled: Bool = false,
        email: String? = nil,
        name: String? = nil,
        subject: String? = nil,
        lastUpdatedAt: Date? = nil
    ) {
        self.status = status
        self.sharingEnabled = sharingEnabled
        self.email = email
        self.name = name
        self.subject = subject
        self.lastUpdatedAt = lastUpdatedAt
    }

    public var displayName: String {
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let email = email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
            return email
        }
        return "ChatGPT 账号"
    }
}

public struct ChatGPTModelInfo: Codable, Hashable, Identifiable, Sendable {
    public var id: String { slug }
    public let slug: String
    public let displayName: String

    public init(slug: String, displayName: String) {
        self.slug = slug
        self.displayName = displayName
    }
}

public enum CustomAIEndpointFormat: String, Codable, CaseIterable, Hashable, Sendable {
    case openAIChatCompletions
    case anthropicMessages
    case openAIResponses

    public var localizedLabel: String {
        switch self {
        case .openAIChatCompletions: "OpenAI 兼容 (Chat Completions)"
        case .anthropicMessages: "Anthropic Messages"
        case .openAIResponses: "OpenAI Responses"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .openAIChatCompletions, .openAIResponses: "https://api.openai.com"
        case .anthropicMessages: "https://api.anthropic.com"
        }
    }

    public var defaultChatModel: String {
        switch self {
        case .openAIChatCompletions, .openAIResponses: "gpt-4.1-mini"
        case .anthropicMessages: "claude-sonnet-4-5"
        }
    }

    public var defaultEmbeddingModel: String {
        switch self {
        case .openAIChatCompletions, .openAIResponses: "text-embedding-3-small"
        case .anthropicMessages: ""
        }
    }

    public var supportsEmbeddings: Bool {
        self != .anthropicMessages
    }
}

public struct AIProviderConfig: Codable, Hashable, Sendable {
    public var provider: CloudAIProviderKind
    public var customEndpointFormat: CustomAIEndpointFormat
    public var baseURL: String
    public var chatModel: String
    public var embeddingModel: String
    public var autoAnalyzeOnImport: Bool
    public var sendThumbnailsToCloud: Bool

    public init(
        provider: CloudAIProviderKind = .disabled,
        customEndpointFormat: CustomAIEndpointFormat = .openAIChatCompletions,
        baseURL: String = "https://generativelanguage.googleapis.com",
        chatModel: String = "gemini-2.5-flash",
        embeddingModel: String = "gemini-embedding-001",
        autoAnalyzeOnImport: Bool = false,
        sendThumbnailsToCloud: Bool = true
    ) {
        self.provider = provider
        self.customEndpointFormat = customEndpointFormat
        self.baseURL = baseURL
        self.chatModel = chatModel
        self.embeddingModel = embeddingModel
        self.autoAnalyzeOnImport = autoAnalyzeOnImport
        self.sendThumbnailsToCloud = sendThumbnailsToCloud
    }

    private enum CodingKeys: String, CodingKey {
        case provider, customEndpointFormat, baseURL, chatModel, embeddingModel, autoAnalyzeOnImport, sendThumbnailsToCloud
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decodeIfPresent(CloudAIProviderKind.self, forKey: .provider) ?? .disabled
        customEndpointFormat = try c.decodeIfPresent(CustomAIEndpointFormat.self, forKey: .customEndpointFormat) ?? .openAIChatCompletions
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? "https://generativelanguage.googleapis.com"
        chatModel = try c.decodeIfPresent(String.self, forKey: .chatModel) ?? "gemini-2.5-flash"
        embeddingModel = try c.decodeIfPresent(String.self, forKey: .embeddingModel) ?? "gemini-embedding-001"
        autoAnalyzeOnImport = try c.decodeIfPresent(Bool.self, forKey: .autoAnalyzeOnImport) ?? false
        sendThumbnailsToCloud = try c.decodeIfPresent(Bool.self, forKey: .sendThumbnailsToCloud) ?? true
    }
}

public struct LocalAnalysisResult: Codable, Hashable, Sendable {
    public var dominantColors: [LabColor]
    public var ocrText: String?
    public var featurePrintData: Data?

    public init(
        dominantColors: [LabColor] = [],
        ocrText: String? = nil,
        featurePrintData: Data? = nil
    ) {
        self.dominantColors = dominantColors
        self.ocrText = ocrText
        self.featurePrintData = featurePrintData
    }
}

public struct CloudEnrichmentResult: Codable, Hashable, Sendable {
    public var description: String?
    public var suggestedTags: [String]
    public var embedding: [Float]?

    public init(
        description: String? = nil,
        suggestedTags: [String] = [],
        embedding: [Float]? = nil
    ) {
        self.description = description
        self.suggestedTags = suggestedTags
        self.embedding = embedding
    }
}

// MARK: - Experimental TypeSafe System One (Jev) Visual Grounding & Decision Sidecar

public struct TypeSafeExperimentalConfig: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var baseURL: String
    public var model: String
    /// Boxes with confidence below this threshold are automatically padded outward to avoid clipping edges.
    public var minConfidence: Double
    /// Fraction of image width/height padded on each side when confidence is below `minConfidence`.
    public var lowConfidencePadding: Double
    /// Companion `Noul` threshold below which a target is treated as absent from the image.
    public var minPresenceProbability: Double
    /// Scenario 1: Semantic & subject-focus non-destructive crop on Moodboard cards.
    public var enableMoodboardFocusCrop: Bool
    /// Scenario 2: Automatic chrome/margin noise detection and clean-content crop.
    public var enableAutoCleanCrop: Bool
    /// Scenario 3a: Subject-aware CIELAB palette extraction.
    public var enableSubjectPalette: Bool
    /// Scenario 3b: Pinpoint callout annotations anchored to detected object boxes.
    public var enablePinpointAnnotations: Bool
    /// Phase 2: Visual + Hybrid semantic search across the library.
    public var enableSemanticSearch: Bool
    /// Phase 2: Closed-set Choice + Companion Noul inbox folder triage.
    public var enableInboxSmartTriage: Bool
    /// Phase 2: Multi-dimensional Score visual reranking in Moodboard curator & candidate pool.
    public var enableCuratorVisualRerank: Bool
    /// Phase 3: Zero-hallucination closed-set auto-tagging via parallel Noul fan-out over existing library tags.
    public var enableClosedSetTagging: Bool
    /// When enabled, closed-set tag matches meeting `highConfidenceTagThreshold` are promoted directly into formal `tags`.
    public var autoApplyHighConfidenceTags: Bool
    /// Minimum calibrated Noul probability (`0.60...0.98`) to treat a closed-set tag as high-confidence.
    public var highConfidenceTagThreshold: Double
    /// Minimum calibrated Noul probability (`0.30...0.85`) to include a closed-set tag in `suggestedTags`.
    public var suggestedTagThreshold: Double

    public init(
        enabled: Bool = false,
        baseURL: String = "https://api.typesafe.ai",
        model: String = "jev-latest",
        minConfidence: Double = 0.60,
        lowConfidencePadding: Double = 0.05,
        minPresenceProbability: Double = 0.45,
        enableMoodboardFocusCrop: Bool = true,
        enableAutoCleanCrop: Bool = true,
        enableSubjectPalette: Bool = true,
        enablePinpointAnnotations: Bool = true,
        enableSemanticSearch: Bool = true,
        enableInboxSmartTriage: Bool = true,
        enableCuratorVisualRerank: Bool = true,
        enableClosedSetTagging: Bool = true,
        autoApplyHighConfidenceTags: Bool = false,
        highConfidenceTagThreshold: Double = 0.82,
        suggestedTagThreshold: Double = 0.52
    ) {
        self.enabled = enabled
        self.baseURL = baseURL
        self.model = model
        self.minConfidence = minConfidence
        self.lowConfidencePadding = lowConfidencePadding
        self.minPresenceProbability = minPresenceProbability
        self.enableMoodboardFocusCrop = enableMoodboardFocusCrop
        self.enableAutoCleanCrop = enableAutoCleanCrop
        self.enableSubjectPalette = enableSubjectPalette
        self.enablePinpointAnnotations = enablePinpointAnnotations
        self.enableSemanticSearch = enableSemanticSearch
        self.enableInboxSmartTriage = enableInboxSmartTriage
        self.enableCuratorVisualRerank = enableCuratorVisualRerank
        self.enableClosedSetTagging = enableClosedSetTagging
        self.autoApplyHighConfidenceTags = autoApplyHighConfidenceTags
        self.highConfidenceTagThreshold = highConfidenceTagThreshold
        self.suggestedTagThreshold = suggestedTagThreshold
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, baseURL, model, minConfidence, lowConfidencePadding, minPresenceProbability
        case enableMoodboardFocusCrop, enableAutoCleanCrop, enableSubjectPalette, enablePinpointAnnotations
        case enableSemanticSearch, enableInboxSmartTriage, enableCuratorVisualRerank
        case enableClosedSetTagging, autoApplyHighConfidenceTags, highConfidenceTagThreshold, suggestedTagThreshold
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? "https://api.typesafe.ai"
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? "jev-latest"
        minConfidence = try c.decodeIfPresent(Double.self, forKey: .minConfidence) ?? 0.60
        lowConfidencePadding = try c.decodeIfPresent(Double.self, forKey: .lowConfidencePadding) ?? 0.05
        minPresenceProbability = try c.decodeIfPresent(Double.self, forKey: .minPresenceProbability) ?? 0.45
        enableMoodboardFocusCrop = try c.decodeIfPresent(Bool.self, forKey: .enableMoodboardFocusCrop) ?? true
        enableAutoCleanCrop = try c.decodeIfPresent(Bool.self, forKey: .enableAutoCleanCrop) ?? true
        enableSubjectPalette = try c.decodeIfPresent(Bool.self, forKey: .enableSubjectPalette) ?? true
        enablePinpointAnnotations = try c.decodeIfPresent(Bool.self, forKey: .enablePinpointAnnotations) ?? true
        enableSemanticSearch = try c.decodeIfPresent(Bool.self, forKey: .enableSemanticSearch) ?? true
        enableInboxSmartTriage = try c.decodeIfPresent(Bool.self, forKey: .enableInboxSmartTriage) ?? true
        enableCuratorVisualRerank = try c.decodeIfPresent(Bool.self, forKey: .enableCuratorVisualRerank) ?? true
        enableClosedSetTagging = try c.decodeIfPresent(Bool.self, forKey: .enableClosedSetTagging) ?? true
        autoApplyHighConfidenceTags = try c.decodeIfPresent(Bool.self, forKey: .autoApplyHighConfidenceTags) ?? false
        highConfidenceTagThreshold = try c.decodeIfPresent(Double.self, forKey: .highConfidenceTagThreshold) ?? 0.82
        suggestedTagThreshold = try c.decodeIfPresent(Double.self, forKey: .suggestedTagThreshold) ?? 0.52
    }
}

public nonisolated struct ClosedSetTagOption: Hashable, Sendable {
    public let name: String
    public let aliases: [String]
    public let contextHints: [String]

    public init(name: String, aliases: [String] = [], contextHints: [String] = []) {
        self.name = name
        self.aliases = aliases
        self.contextHints = contextHints
    }
}

public nonisolated struct ClosedSetTagMatch: Codable, Hashable, Sendable {
    public let tag: String
    public let probability: Double

    public init(tag: String, probability: Double) {
        self.tag = tag
        self.probability = probability
    }
}

public nonisolated struct ClosedSetTaggingResult: Codable, Hashable, Sendable {
    public let confirmedTags: [ClosedSetTagMatch]
    public let suggestedTags: [ClosedSetTagMatch]
    public let evaluatedTagCount: Int
    public let model: String?

    public init(
        confirmedTags: [ClosedSetTagMatch],
        suggestedTags: [ClosedSetTagMatch],
        evaluatedTagCount: Int,
        model: String? = nil
    ) {
        self.confirmedTags = confirmedTags
        self.suggestedTags = suggestedTags
        self.evaluatedTagCount = evaluatedTagCount
        self.model = model
    }

    public var allMatchedTagNames: [String] {
        (confirmedTags + suggestedTags).map(\.tag)
    }
}

public struct TypeSafeModelInfo: Codable, Hashable, Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public let description: String
    public let releaseDate: String

    public init(name: String, description: String = "", releaseDate: String = "") {
        self.name = name
        self.description = description
        self.releaseDate = releaseDate
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case description
        case releaseDate = "release_date"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        releaseDate = try c.decodeIfPresent(String.self, forKey: .releaseDate) ?? ""
    }
}

public enum VisualRegionSource: String, Codable, Hashable, Sendable {
    case typeSafeJev
    case appleVisionSaliency

    public var localizedLabel: String {
        switch self {
        case .typeSafeJev: "TypeSafe Jev Box"
        case .appleVisionSaliency: "本机 Vision 主体识别"
        }
    }
}

public struct VisualRegionResult: Codable, Hashable, Sendable {
    public var crop: NormalizedCropRect
    public var rawBox: NormalizedCropRect
    public var presenceProbability: Double
    public var confidence: Double?
    public var didApplyPadding: Bool
    public var found: Bool
    public var source: VisualRegionSource
    public var model: String?
    public var summary: String

    public init(
        crop: NormalizedCropRect,
        rawBox: NormalizedCropRect,
        presenceProbability: Double,
        confidence: Double?,
        didApplyPadding: Bool,
        found: Bool,
        source: VisualRegionSource,
        model: String? = nil,
        summary: String = ""
    ) {
        self.crop = crop
        self.rawBox = rawBox
        self.presenceProbability = presenceProbability
        self.confidence = confidence
        self.didApplyPadding = didApplyPadding
        self.found = found
        self.source = source
        self.model = model
        self.summary = summary
    }
}

public struct CleanBoundsResult: Codable, Hashable, Sendable {
    public var hasNoise: Bool
    public var noiseProbability: Double
    public var recommendedCrop: NormalizedCropRect?
    public var confidence: Double?
    public var didApplyPadding: Bool
    public var source: VisualRegionSource
    public var model: String?
    public var summary: String

    public init(
        hasNoise: Bool,
        noiseProbability: Double,
        recommendedCrop: NormalizedCropRect?,
        confidence: Double?,
        didApplyPadding: Bool,
        source: VisualRegionSource,
        model: String? = nil,
        summary: String = ""
    ) {
        self.hasNoise = hasNoise
        self.noiseProbability = noiseProbability
        self.recommendedCrop = recommendedCrop
        self.confidence = confidence
        self.didApplyPadding = didApplyPadding
        self.source = source
        self.model = model
        self.summary = summary
    }
}

public struct SubjectPaletteResult: Codable, Hashable, Sendable {
    public var colors: [LabColor]
    public var subjectRegion: VisualRegionResult
    public var updatedAsset: AssetRecord

    public init(
        colors: [LabColor],
        subjectRegion: VisualRegionResult,
        updatedAsset: AssetRecord
    ) {
        self.colors = colors
        self.subjectRegion = subjectRegion
        self.updatedAsset = updatedAsset
    }
}

// MARK: - Phase 2: Hybrid Semantic Search & Inbox Smart Triage

public struct SemanticSearchHit: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID { asset.id }
    public var asset: AssetRecord
    /// Combined calibrated relevance in `[0, 1]`.
    public var score: Double
    public var confidence: Double?
    public var reason: String
    public var sourceLabel: String

    public init(
        asset: AssetRecord,
        score: Double,
        confidence: Double? = nil,
        reason: String = "",
        sourceLabel: String = "混合语义"
    ) {
        self.asset = asset
        self.score = score
        self.confidence = confidence
        self.reason = reason
        self.sourceLabel = sourceLabel
    }
}

public struct SemanticSearchReport: Codable, Hashable, Sendable {
    public var query: String
    public var hits: [SemanticSearchHit]
    public var usedTypeSafeJev: Bool
    public var usedCloudEmbedding: Bool
    public var evaluatedVisualCount: Int
    public var summary: String

    public init(
        query: String,
        hits: [SemanticSearchHit],
        usedTypeSafeJev: Bool = false,
        usedCloudEmbedding: Bool = false,
        evaluatedVisualCount: Int = 0,
        summary: String = ""
    ) {
        self.query = query
        self.hits = hits
        self.usedTypeSafeJev = usedTypeSafeJev
        self.usedCloudEmbedding = usedCloudEmbedding
        self.evaluatedVisualCount = evaluatedVisualCount
        self.summary = summary
    }

    /// Losslessly fuses instant literal FTS/filter matches with hybrid semantic search hits.
    /// - When cloud visual reranking (Jev) or semantic embeddings contributed, semantic relevance
    ///   leads while preserving every literal match afterward so exact filenames/tags are never dropped.
    /// - When only local multi-signal matching ran, literal matches keep their current sort order at
    ///   the top (avoiding visual reshuffling while typing) and additional bilingual/visual-mood hits append seamlessly.
    public func mergedAssets(withLiteral literalAssets: [AssetRecord]) -> [AssetRecord] {
        Self.mergeUnifiedAssets(
            literal: literalAssets,
            semantic: hits.map(\.asset),
            prioritizeSemantic: usedTypeSafeJev || usedCloudEmbedding
        )
    }

    public static func mergeUnifiedAssets(
        literal literalAssets: [AssetRecord],
        semantic semanticAssets: [AssetRecord],
        prioritizeSemantic: Bool
    ) -> [AssetRecord] {
        guard !semanticAssets.isEmpty else { return literalAssets }
        guard !literalAssets.isEmpty else { return semanticAssets }

        let primary = prioritizeSemantic ? semanticAssets : literalAssets
        let secondary = prioritizeSemantic ? literalAssets : semanticAssets

        var merged: [AssetRecord] = []
        merged.reserveCapacity(primary.count + secondary.count)
        var seen = Set<UUID>()
        seen.reserveCapacity(primary.count + secondary.count)

        for asset in primary where seen.insert(asset.id).inserted {
            merged.append(asset)
        }
        for asset in secondary where seen.insert(asset.id).inserted {
            merged.append(asset)
        }
        return merged
    }
}

public struct InboxTriageRecommendation: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID { assetID }
    public var assetID: UUID
    public var assetTitle: String
    public var recommendedFolderID: UUID?
    public var recommendedFolderName: String?
    public var confidence: Double
    public var fitProbability: Double
    public var reason: String
    public var source: VisualRegionSource

    public init(
        assetID: UUID,
        assetTitle: String,
        recommendedFolderID: UUID?,
        recommendedFolderName: String?,
        confidence: Double,
        fitProbability: Double,
        reason: String,
        source: VisualRegionSource
    ) {
        self.assetID = assetID
        self.assetTitle = assetTitle
        self.recommendedFolderID = recommendedFolderID
        self.recommendedFolderName = recommendedFolderName
        self.confidence = confidence
        self.fitProbability = fitProbability
        self.reason = reason
        self.source = source
    }
}
