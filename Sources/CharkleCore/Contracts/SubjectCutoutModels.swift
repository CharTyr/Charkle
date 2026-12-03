import Foundation

public enum SubjectCutoutMode: String, Codable, Hashable, Sendable {
    case standaloneTrimmed
    case standaloneFullCanvas
    case newVersion
    case copyToPasteboard

    var trimsCanvas: Bool {
        self == .standaloneTrimmed || self == .copyToPasteboard
    }
}

public struct SubjectCutoutOutput: Hashable, Sendable {
    public let sourceAssetID: UUID
    public let createdAsset: AssetRecord?
    public let pngData: Data?
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let versionNumber: Int?
    public let keptPinnedPrimary: Bool

    public init(
        sourceAssetID: UUID,
        createdAsset: AssetRecord?,
        pngData: Data?,
        pixelWidth: Int,
        pixelHeight: Int,
        versionNumber: Int?,
        keptPinnedPrimary: Bool
    ) {
        self.sourceAssetID = sourceAssetID
        self.createdAsset = createdAsset
        self.pngData = pngData
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.versionNumber = versionNumber
        self.keptPinnedPrimary = keptPinnedPrimary
    }
}

public enum SubjectCutoutError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedAsset
    case noSubjectDetected
    case sourceUnavailable(String)
    case processingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedAsset:
            "这种素材不支持提取主体。"
        case .noSubjectDetected:
            "这张图片里没有找到可单独提取的主体。"
        case .sourceUnavailable(let message), .processingFailed(let message):
            message
        }
    }
}
