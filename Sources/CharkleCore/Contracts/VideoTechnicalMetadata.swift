import Foundation

/// Optional technical specifications for a local video or a resolved video stream.
public struct VideoTechnicalMetadata: Codable, Hashable, Sendable {
    public var containerFormat: String?
    public var mimeType: String?
    public var width: Int?
    public var height: Int?
    public var durationSeconds: Double?
    public var fileSizeBytes: Int64?
    public var overallBitrateBps: Int64?
    public var videoCodec: String?
    public var videoProfile: String?
    public var videoBitrateBps: Int64?
    public var frameRate: Double?
    public var bitDepth: Int?
    public var colorSpace: String?
    public var audioCodec: String?
    public var audioBitrateBps: Int64?
    public var audioSampleRate: Int?
    public var audioChannels: Int?
    public var qualityLabel: String?

    public init(
        containerFormat: String? = nil,
        mimeType: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        durationSeconds: Double? = nil,
        fileSizeBytes: Int64? = nil,
        overallBitrateBps: Int64? = nil,
        videoCodec: String? = nil,
        videoProfile: String? = nil,
        videoBitrateBps: Int64? = nil,
        frameRate: Double? = nil,
        bitDepth: Int? = nil,
        colorSpace: String? = nil,
        audioCodec: String? = nil,
        audioBitrateBps: Int64? = nil,
        audioSampleRate: Int? = nil,
        audioChannels: Int? = nil,
        qualityLabel: String? = nil
    ) {
        self.containerFormat = containerFormat
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.durationSeconds = durationSeconds
        self.fileSizeBytes = fileSizeBytes
        self.overallBitrateBps = overallBitrateBps
        self.videoCodec = videoCodec
        self.videoProfile = videoProfile
        self.videoBitrateBps = videoBitrateBps
        self.frameRate = frameRate
        self.bitDepth = bitDepth
        self.colorSpace = colorSpace
        self.audioCodec = audioCodec
        self.audioBitrateBps = audioBitrateBps
        self.audioSampleRate = audioSampleRate
        self.audioChannels = audioChannels
        self.qualityLabel = qualityLabel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        containerFormat = try container.decodeIfPresent(String.self, forKey: .containerFormat)
        mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType)
        width = try? container.decodeIfPresent(Int.self, forKey: .width)
        height = try? container.decodeIfPresent(Int.self, forKey: .height)
        durationSeconds = try? container.decodeIfPresent(Double.self, forKey: .durationSeconds)
        fileSizeBytes = try? container.decodeIfPresent(Int64.self, forKey: .fileSizeBytes)
        overallBitrateBps = try? container.decodeIfPresent(Int64.self, forKey: .overallBitrateBps)
        videoCodec = try container.decodeIfPresent(String.self, forKey: .videoCodec)
        videoProfile = try container.decodeIfPresent(String.self, forKey: .videoProfile)
        videoBitrateBps = try? container.decodeIfPresent(Int64.self, forKey: .videoBitrateBps)
        frameRate = try? container.decodeIfPresent(Double.self, forKey: .frameRate)
        bitDepth = try? container.decodeIfPresent(Int.self, forKey: .bitDepth)
        colorSpace = try container.decodeIfPresent(String.self, forKey: .colorSpace)
        audioCodec = try container.decodeIfPresent(String.self, forKey: .audioCodec)
        audioBitrateBps = try? container.decodeIfPresent(Int64.self, forKey: .audioBitrateBps)
        audioSampleRate = try? container.decodeIfPresent(Int.self, forKey: .audioSampleRate)
        audioChannels = try? container.decodeIfPresent(Int.self, forKey: .audioChannels)
        qualityLabel = try container.decodeIfPresent(String.self, forKey: .qualityLabel)
    }

    public var isEmpty: Bool {
        containerFormat == nil
            && mimeType == nil
            && width == nil
            && height == nil
            && durationSeconds == nil
            && fileSizeBytes == nil
            && overallBitrateBps == nil
            && videoCodec == nil
            && videoProfile == nil
            && videoBitrateBps == nil
            && frameRate == nil
            && bitDepth == nil
            && colorSpace == nil
            && audioCodec == nil
            && audioBitrateBps == nil
            && audioSampleRate == nil
            && audioChannels == nil
            && qualityLabel == nil
    }

    /// Drops unusable values and derives overall bitrate from file size and duration when possible.
    public func sanitized() -> Self {
        var result = self
        for key in [\Self.containerFormat, \.mimeType, \.videoCodec, \.videoProfile, \.colorSpace, \.audioCodec, \.qualityLabel] {
            let trimmed = result[keyPath: key]?.trimmingCharacters(in: .whitespacesAndNewlines)
            result[keyPath: key] = trimmed.flatMap { $0.isEmpty ? nil : $0 }
        }
        result.width = width.flatMap { (1...Int(UInt32.max)).contains($0) ? $0 : nil }
        result.height = height.flatMap { (1...Int(UInt32.max)).contains($0) ? $0 : nil }
        result.durationSeconds = durationSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        result.fileSizeBytes = fileSizeBytes.flatMap { $0 > 0 ? $0 : nil }
        result.overallBitrateBps = overallBitrateBps.flatMap { $0 > 0 ? $0 : nil }
        result.videoBitrateBps = videoBitrateBps.flatMap { $0 > 0 ? $0 : nil }
        result.frameRate = frameRate.flatMap { $0 > 0 && $0 <= 1_000 ? $0 : nil }
        result.bitDepth = bitDepth.flatMap { (1...32).contains($0) ? $0 : nil }
        result.audioBitrateBps = audioBitrateBps.flatMap { $0 > 0 ? $0 : nil }
        result.audioSampleRate = audioSampleRate.flatMap { (1...Int(UInt32.max)).contains($0) ? $0 : nil }
        result.audioChannels = audioChannels.flatMap { (1...Int(UInt8.max)).contains($0) ? $0 : nil }
        if result.overallBitrateBps == nil, let bytes = result.fileSizeBytes,
           let duration = result.durationSeconds, duration > 0.2 {
            let bitrate = (Double(bytes) * 8 / duration).rounded()
            if bitrate.isFinite, bitrate >= 1_000 {
                result.overallBitrateBps = Int64(exactly: bitrate) ?? Int64.max
            }
        }
        return result
    }
}
