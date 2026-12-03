import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Foundation
import ImageIO
import Vision

nonisolated enum SubjectCutoutEngine {
    struct Image: Sendable {
        let pngData: Data
        let pixelWidth: Int
        let pixelHeight: Int
    }

    #if os(iOS)
    private static let maxImageSide = 4_096
    #else
    private static let maxImageSide = 6_144
    #endif

    private static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
        .outputPremultiplied: true,
        .cacheIntermediates: false
    ])

    static func extract(from url: URL, mode: SubjectCutoutMode) async throws -> Image {
        try await IntelligenceEngine.runVision {
            try autoreleasepool {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                    throw SubjectCutoutError.sourceUnavailable("无法读取原图，请确认文件仍然可用。")
                }
                return try extract(from: source, mode: mode)
            }
        }
    }

    static func extract(from data: Data, mode: SubjectCutoutMode) async throws -> Image {
        try await IntelligenceEngine.runVision {
            try autoreleasepool {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                    throw SubjectCutoutError.sourceUnavailable("无法读取原图，请确认文件仍然可用。")
                }
                return try extract(from: source, mode: mode)
            }
        }
    }

    private static func extract(from source: CGImageSource, mode: SubjectCutoutMode) throws -> Image {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let rawHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              rawWidth > 0, rawHeight > 0,
              let orientedCG = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: min(maxImageSide, max(rawWidth, rawHeight))
              ] as CFDictionary) else {
            throw SubjectCutoutError.sourceUnavailable("无法打开原图，请确认文件可以正常预览。")
        }

        let handler = VNImageRequestHandler(cgImage: orientedCG, orientation: .up, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        let maskBuffer: CVPixelBuffer
        do {
            try handler.perform([request])
            guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
                throw SubjectCutoutError.noSubjectDetected
            }
            maskBuffer = try observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
        } catch let error as SubjectCutoutError {
            throw error
        } catch {
            throw SubjectCutoutError.processingFailed("无法识别图片主体，请重试。")
        }

        let tightBounds = try subjectBounds(in: maskBuffer)
        let input = CIImage(cgImage: orientedCG)
        let extent = input.extent
        var mask = CIImage(cvPixelBuffer: maskBuffer, options: [.colorSpace: NSNull()])
        let scaleX = extent.width / mask.extent.width
        let scaleY = extent.height / mask.extent.height
        let fitMask = CGAffineTransform(
            a: scaleX, b: 0, c: 0, d: scaleY,
            tx: extent.minX - mask.extent.minX * scaleX,
            ty: extent.minY - mask.extent.minY * scaleY
        )
        if mask.extent != extent {
            mask = mask.transformed(by: fitMask)
        }
        var crop = extent
        if mode.trimsCanvas {
            let bounds = tightBounds.applying(fitMask).integral
            let padding = CGFloat(min(48, max(4, Int((max(bounds.width, bounds.height) * 0.02).rounded()))))
            crop = bounds.insetBy(dx: -padding, dy: -padding).intersection(extent)
        }

        let filter = CIFilter.blendWithMask()
        filter.inputImage = input
        filter.backgroundImage = CIImage.empty().cropped(to: extent)
        filter.maskImage = mask
        let outputColorSpace: CGColorSpace
        if let sourceColorSpace = orientedCG.colorSpace, sourceColorSpace.model == .rgb, sourceColorSpace.supportsOutput {
            outputColorSpace = sourceColorSpace
        } else {
            outputColorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        }
        guard !crop.isEmpty, let blended = filter.outputImage,
              let rendered = context.createCGImage(blended, from: crop, format: .RGBA8, colorSpace: outputColorSpace),
              let png = MediaArtwork.encode(rendered, type: .png) else {
            throw SubjectCutoutError.processingFailed("无法生成透明图片，请重试。")
        }
        return Image(pngData: png, pixelWidth: rendered.width, pixelHeight: rendered.height)
    }

    private static func subjectBounds(in mask: CVPixelBuffer) throws -> CGRect {
        let unreadableMask = SubjectCutoutError.processingFailed("无法分离图片主体，请重试。")
        guard CVPixelBufferLockBaseAddress(mask, .readOnly) == kCVReturnSuccess else { throw unreadableMask }
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { throw unreadableMask }
        let width = CVPixelBufferGetWidth(mask)
        let height = CVPixelBufferGetHeight(mask)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(mask)
        switch CVPixelBufferGetPixelFormatType(mask) {
        case kCVPixelFormatType_OneComponent32Float:
            return try scanMask(base, width: width, height: height, bytesPerRow: bytesPerRow) { (value: Float) in value }
        case kCVPixelFormatType_OneComponent8:
            return try scanMask(base, width: width, height: height, bytesPerRow: bytesPerRow) { (value: UInt8) in
                Float(value) / 255
            }
        default:
            throw unreadableMask
        }
    }

    private static func scanMask<Sample>(
        _ base: UnsafeRawPointer,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        alpha: (Sample) -> Float
    ) throws -> CGRect {
        var foregroundCount = 0
        var backgroundCount = 0
        var minX = width, maxX = -1, minRow = height, maxRow = -1
        for rowIndex in 0..<height {
            let row = base.advanced(by: rowIndex * bytesPerRow).assumingMemoryBound(to: Sample.self)
            for x in 0..<width {
                let value = alpha(row[x])
                if value >= 0.05 { foregroundCount += 1 }
                if value < 0.95 { backgroundCount += 1 }
                if value >= 3.0 / 255.0 {
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minRow = min(minRow, rowIndex)
                    maxRow = max(maxRow, rowIndex)
                }
            }
        }

        let total = Double(width * height)
        guard total > 0, Double(foregroundCount) / total >= 0.001, Double(backgroundCount) / total >= 0.005 else {
            throw SubjectCutoutError.noSubjectDetected
        }
        // Pixel buffers start at the top. Core Image starts at the bottom.
        return CGRect(x: minX, y: height - 1 - maxRow, width: maxX - minX + 1, height: maxRow - minRow + 1)
    }
}
