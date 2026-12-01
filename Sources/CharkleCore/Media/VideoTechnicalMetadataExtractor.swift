#if canImport(AVFoundation)
import AVFoundation
import Foundation
import UniformTypeIdentifiers

public enum VideoTechnicalMetadataExtractor {
    /// Reads the primary video and audio tracks of a local file.
    @concurrent
    public static func extract(from url: URL) async -> VideoTechnicalMetadata? {
        guard url.isFileURL else { return nil }
        return await extract(from: AVURLAsset(url: url))
    }

    static func extract(from asset: AVURLAsset) async -> VideoTechnicalMetadata? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return nil }

        let url = asset.url
        let ext = url.pathExtension.lowercased()
        let (container, mimeType) = containerType(for: ext)
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        var metadata = VideoTechnicalMetadata(
            containerFormat: container,
            mimeType: mimeType,
            durationSeconds: try? await asset.load(.duration).seconds,
            fileSizeBytes: fileSize,
            videoBitrateBps: rounded(try? await track.load(.estimatedDataRate), as: Int64.self)
        )
        if let size = try? await track.load(.naturalSize) {
            let transform = (try? await track.load(.preferredTransform)) ?? .identity
            let bounds = CGRect(origin: .zero, size: size).applying(transform)
            metadata.width = rounded(bounds.width, as: Int.self)
            metadata.height = rounded(bounds.height, as: Int.self)
        }
        if let fps = try? await track.load(.nominalFrameRate) {
            metadata.frameRate = (Double(fps) * 100).rounded() / 100
        }
        if let format = try? await track.load(.formatDescriptions).first {
            applyVideoFormat(format, to: &metadata)
        }
        if let audio = try? await asset.loadTracks(withMediaType: .audio).first {
            metadata.audioBitrateBps = rounded(try? await audio.load(.estimatedDataRate), as: Int64.self)
            if let format = try? await audio.load(.formatDescriptions).first {
                metadata.audioCodec = audioCodec(fourCC(format.mediaSubType.rawValue))
                if let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee {
                    metadata.audioSampleRate = rounded(stream.mSampleRate, as: Int.self)
                    metadata.audioChannels = Int(stream.mChannelsPerFrame)
                }
            }
        }
        metadata = metadata.sanitized()
        if let width = metadata.width, let height = metadata.height {
            metadata.qualityLabel = qualityLabel(shortEdge: min(width, height), frameRate: metadata.frameRate)
        }
        return metadata.isEmpty ? nil : metadata
    }

    private static func rounded<T: BinaryFloatingPoint, I: FixedWidthInteger>(_ value: T?, as: I.Type) -> I? {
        value.flatMap { I(exactly: $0.rounded()) }
    }

    private static func containerType(for ext: String) -> (label: String?, mimeType: String?) {
        switch ext {
        case "mp4": ("MP4", "video/mp4")
        case "m4v": ("M4V", "video/mp4")
        case "mov": ("MOV", "video/quicktime")
        case "webm": ("WebM", "video/webm")
        case "mkv": ("MKV", "video/x-matroska")
        case "avi": ("AVI", "video/x-msvideo")
        case "flv": ("FLV", "video/x-flv")
        case "m3u8": ("HLS", "application/vnd.apple.mpegurl")
        case "ts", "m2ts": ("MPEG-TS", "video/mp2t")
        default: (nil, UTType(filenameExtension: ext)?.preferredMIMEType)
        }
    }

    private static func fourCC(_ value: UInt32) -> String {
        let bytes = withUnsafeBytes(of: value.bigEndian) { Array($0) }
        guard bytes.allSatisfy({ (32...126).contains($0) }) else { return "" }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func videoCodec(_ fourCC: String) -> String? {
        switch fourCC {
        case "avc1", "avc2", "avc3", "avc4": "H.264"
        case "hvc1", "hev1": "HEVC"
        case "dvh1", "dvhe": "Dolby Vision (HEVC)"
        case "av01": "AV1"
        case "vp09": "VP9"
        case "vp08": "VP8"
        case "mp4v", "xvid", "divx": "MPEG-4"
        case "mp2v": "MPEG-2"
        case "apch", "apcn", "apcs", "apco", "ap4h", "ap4x", "aprn", "aprh": "Apple ProRes"
        case "mjpa", "mjpb", "jpeg", "mjpg": "Motion JPEG"
        case "": nil
        default: fourCC.trimmingCharacters(in: .whitespaces).uppercased()
        }
    }

    private static func audioCodec(_ fourCC: String) -> String? {
        switch fourCC {
        case "mp4a", "aac ", "aach", "aacp", "aacl", "aace", "aacf", "aacg", "aacs", "aacz": "AAC"
        case "Opus", "opus": "Opus"
        case "fLaC", "flac": "FLAC"
        case "ac-3", "ac3 ": "AC-3"
        case "ec-3", "ec3 ": "E-AC-3"
        case "alac": "ALAC"
        case ".mp3", "mp3 ": "MP3"
        case "lpcm", "sowt", "twos", "in24", "in32", "fl32", "fl64": "PCM"
        case "": nil
        default: fourCC.trimmingCharacters(in: .whitespaces).uppercased()
        }
    }

    private static func applyVideoFormat(_ format: CMFormatDescription, to metadata: inout VideoTechnicalMetadata) {
        metadata.videoCodec = videoCodec(fourCC(format.mediaSubType.rawValue))
        let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
            as? [String: Data] ?? [:]

        // Decoder configuration records expose profile, level and precision before decoding any frames.
        if let avc = atoms["avcC"], avc.count >= 4 {
            let profileID = avc[avc.startIndex + 1]
            let level = Int(avc[avc.startIndex + 3])
            let profiles = [66: "Baseline", 77: "Main", 88: "Extended", 100: "High",
                            110: "High 10", 122: "High 4:2:2", 244: "High 4:4:4"]
            if let profile = profiles[Int(profileID)] {
                metadata.videoProfile = level > 0 ? "\(profile)@L\(level / 10).\(level % 10)" : profile
            }
            metadata.bitDepth = profileID == 110 ? 10 : 8
        } else if let hevc = atoms["hvcC"], hevc.count >= 18 {
            let profileID = Int(hevc[hevc.startIndex + 1] & 0x1f)
            let level = Int(hevc[hevc.startIndex + 12])
            let profiles = [1: "Main", 2: "Main 10", 3: "Main Still", 4: "Range Extensions"]
            if let profile = profiles[profileID] {
                metadata.videoProfile = level > 0 ? "\(profile)@L\(level / 30).\((level % 30) / 3)" : profile
            }
            let depth = 8 + Int(hevc[hevc.startIndex + 17] & 7)
            if [8, 10, 12].contains(depth) { metadata.bitDepth = depth }
        } else if let av1 = atoms["av1C"], av1.count >= 3 {
            let profileID = Int(av1[av1.startIndex + 1] >> 5)
            let flags = av1[av1.startIndex + 2]
            metadata.videoProfile = [0: "Main", 1: "High", 2: "Professional"][profileID] ?? "Profile \(profileID)"
            metadata.bitDepth = flags & 0x40 == 0 ? 8 : (flags & 0x20 == 0 ? 10 : 12)
        } else if let vp = atoms["vpcC"], vp.count >= 7 {
            let depth = Int(vp[vp.startIndex + 6] >> 4)
            if [8, 10, 12].contains(depth) { metadata.bitDepth = depth }
        }
        if let depth = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent)
            as? Int, (1...32).contains(depth) {
            metadata.bitDepth = depth
        }
        metadata.colorSpace = colorSpace(format)
    }

    private static func colorSpace(_ format: CMFormatDescription) -> String? {
        let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        if transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String { return "HDR10 (BT.2020)" }
        if transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String { return "HLG (BT.2020)" }

        let primaries = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String
        if let primaries, let color = colorPrimaries[primaries] { return color }

        let matrix = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String
        return matrix.flatMap { colorMatrices[$0] }
    }

    private static let colorPrimaries = [
        kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String: "BT.2020",
        kCMFormatDescriptionColorPrimaries_P3_D65 as String: "Display P3",
        kCMFormatDescriptionColorPrimaries_DCI_P3 as String: "Display P3",
        kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String: "BT.709",
        kCMFormatDescriptionColorPrimaries_SMPTE_C as String: "BT.601",
        kCMFormatDescriptionColorPrimaries_EBU_3213 as String: "BT.601"
    ]

    private static let colorMatrices = [
        kCMFormatDescriptionYCbCrMatrix_ITU_R_2020 as String: "BT.2020",
        kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2 as String: "BT.709",
        kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4 as String: "BT.601"
    ]

    static func qualityLabel(shortEdge: Int, frameRate: Double?) -> String {
        let highFrameRate = (frameRate ?? 0).rounded() >= 50 ? " 60帧" : ""
        return switch shortEdge {
        case 4_000...: "8K 超高清\(highFrameRate)"
        case 2_000...: "4K 超清\(highFrameRate)"
        case 1_350...: "2K 超清\(highFrameRate)"
        case 1_000...: "1080P 高清\(highFrameRate)"
        case 680...: "720P 高清\(highFrameRate)"
        case 450...: "480P 清晰"
        case 340...: "360P 流畅"
        default: "\(shortEdge)P 流畅"
        }
    }
}
#endif
