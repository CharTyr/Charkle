import CharkleCore
import SwiftUI
import UIKit

/// Calm, low-contrast neutral checkerboard behind alpha-transparent images (macOS `AlphaTransparencyStage`
/// parity). Dark artwork on a transparent PNG stays legible on the dark gallery ground and the black stage.
/// Only images that really carry an alpha channel get the pattern; opaque PNGs and JPEGs never do.
enum MobileAlphaTransparencyStage {
    nonisolated static func supportsAlphaBackdrop(for asset: AssetRecord) -> Bool {
        guard !asset.fileName.lowercased().hasSuffix(".swatch") else { return false }
        guard asset.mediaKind == .image || asset.mediaKind == .animatedImage || asset.mediaKind == .designFile else {
            return false
        }
        return MediaPipeline.mayHaveAlphaExtension(fileName: asset.fileName)
    }

    nonisolated static func cgImageHasAlphaChannel(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            return true
        }
    }

    nonisolated static func shouldUseAlphaBackdrop(for asset: AssetRecord, uiImage: UIImage?) -> Bool {
        guard supportsAlphaBackdrop(for: asset), let cgImage = uiImage?.cgImage else { return false }
        return cgImageHasAlphaChannel(cgImage)
    }

    /// GPU-tiled pattern (7 pt cells): dark `#1D1F24` / `#25282E`, light `#F2F3F5` / `#E6E8EC`.
    static func uiPatternColor(isDark: Bool) -> UIColor {
        isDark ? darkPattern : lightPattern
    }

    private static let darkPattern = makePatternColor(
        cellA: UIColor(red: 0.114, green: 0.122, blue: 0.141, alpha: 1),
        cellB: UIColor(red: 0.145, green: 0.157, blue: 0.180, alpha: 1)
    )

    private static let lightPattern = makePatternColor(
        cellA: UIColor(red: 0.949, green: 0.953, blue: 0.961, alpha: 1),
        cellB: UIColor(red: 0.902, green: 0.910, blue: 0.925, alpha: 1)
    )

    private static func makePatternColor(cellA: UIColor, cellB: UIColor) -> UIColor {
        let cell: CGFloat = 7
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: cell * 2, height: cell * 2))
        let tile = renderer.image { context in
            cellA.setFill()
            context.fill(CGRect(x: 0, y: 0, width: cell * 2, height: cell * 2))
            cellB.setFill()
            context.fill(CGRect(x: 0, y: 0, width: cell, height: cell))
            context.fill(CGRect(x: cell, y: cell, width: cell, height: cell))
        }
        return UIColor(patternImage: tile)
    }
}

/// SwiftUI checkerboard fill. Place it under an image laid out at the image's own frame so the
/// pattern covers only the image pixels, never the surrounding letterbox.
struct MobileAlphaBackdropView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Color(uiColor: MobileAlphaTransparencyStage.uiPatternColor(isDark: colorScheme == .dark))
    }
}

extension View {
    /// Puts the checkerboard behind this (image) view when `enabled`, clipped to the view's own frame.
    @ViewBuilder
    func mobileAlphaBackdrop(_ enabled: Bool) -> some View {
        if enabled {
            background(MobileAlphaBackdropView())
        } else {
            self
        }
    }
}
