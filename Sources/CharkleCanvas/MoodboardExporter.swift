import AppKit
import CharkleCore
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

public nonisolated enum MoodboardExportFormat: String, CaseIterable, Sendable {
    case png
    case jpeg
    case pdf

    public var fileExtension: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        case .pdf: "pdf"
        }
    }

    public var displayName: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPG"
        case .pdf: "PDF"
        }
    }
}

public nonisolated enum MoodboardExportBackground: String, CaseIterable, Sendable {
    case matchAppearance
    case light
    case dark
    case transparent

    public var displayName: String {
        switch self {
        case .matchAppearance: "跟随外观"
        case .light: "浅色画桌"
        case .dark: "深色画桌"
        case .transparent: "透明背景"
        }
    }
}

public nonisolated struct MoodboardExportOptions: Equatable, Sendable {
    public var scale: CGFloat
    public var includeAnnotations: Bool
    public var includePaletteStrip: Bool
    public var darkAppearance: Bool
    public var padding: CGFloat
    public var background: MoodboardExportBackground
    public var exportSelectionOnly: Bool

    public init(
        scale: CGFloat = 2.0,
        includeAnnotations: Bool = true,
        includePaletteStrip: Bool = true,
        darkAppearance: Bool = false,
        padding: CGFloat = 40,
        background: MoodboardExportBackground = .matchAppearance,
        exportSelectionOnly: Bool = false
    ) {
        self.scale = scale
        self.includeAnnotations = includeAnnotations
        self.includePaletteStrip = includePaletteStrip
        self.darkAppearance = darkAppearance
        self.padding = padding
        self.background = background
        self.exportSelectionOnly = exportSelectionOnly
    }

    public var resolvedDarkAppearance: Bool {
        switch background {
        case .dark: true
        case .light: false
        case .matchAppearance, .transparent: darkAppearance
        }
    }

    public func usesTransparentBackground(for format: MoodboardExportFormat) -> Bool {
        format == .png && background == .transparent
    }
}

public nonisolated struct MoodboardExportLayout: Sendable {
    public let resolvedFrames: [UUID: BoardRect]
    public let minX: Double
    public let minY: Double
    public let contentScale: CGFloat
    public let headerHeight: CGFloat
    public let padding: CGFloat
    public let canvasWidth: CGFloat
    public let canvasHeight: CGFloat
    public let requestedScale: CGFloat
    public let rasterScale: CGFloat
    /// True end-to-end content pixel scale (`contentScale * rasterScale`), accurately reflecting
    /// both 4800pt logical-canvas clamping and 36M/16384px raster budget caps.
    public let effectiveScale: CGFloat
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let includesHeaderPalette: Bool

    public var wasDownscaled: Bool {
        effectiveScale < requestedScale - 0.05
    }
}

public nonisolated struct MoodboardExportResult: Sendable {
    public let data: Data
    public let format: MoodboardExportFormat
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let requestedScale: CGFloat
    public let effectiveScale: CGFloat
    public let wasDownscaled: Bool
}

/// High-DPI CoreGraphics exporter rendering a `MoodboardDocument` (or selected subset)
/// to PNG, JPG, or vector + JPEG/alpha-preserving PDF on disk or onto `NSPasteboard`.
/// Heavy CoreGraphics drawing & encoding runs off-main-thread via `Task.detached`.
public enum MoodboardExporter {
    public nonisolated static let maxBitmapSide: CGFloat = 16_384
    public nonisolated static let maxBitmapPixels: CGFloat = 36_000_000
    public nonisolated static let maxCanvasLogicalSide: CGFloat = 4_800
    public nonisolated static let pdfJPEGQuality: CGFloat = 0.88
    public nonisolated static let pdfImageMaxPixelSide: CGFloat = 1_800

    /// Preloads all referenced board asset thumbnails concurrently (bounded to 6 parallel decodes)
    /// into `loader` so off-screen or freshly opened cards export with crisp pixels without serial stalls.
    public static func preloadImages(
        for document: MoodboardDocument,
        loader: ThumbnailImageLoader
    ) async {
        var uniqueIDs: [UUID] = []
        var seen = Set<UUID>()
        for id in document.referencedAssetIDs where seen.insert(id).inserted {
            if loader.cachedCGImage(for: id, tier: .preview1400) == nil {
                uniqueIDs.append(id)
            }
        }
        guard !uniqueIDs.isEmpty else { return }

        let maxConcurrent = 6
        await withTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            let initialBatch = min(maxConcurrent, uniqueIDs.count)
            while nextIndex < initialBatch {
                let assetID = uniqueIDs[nextIndex]
                nextIndex += 1
                group.addTask {
                    await Self.preloadSingleAsset(assetID, loader: loader)
                }
            }
            for await _ in group {
                if nextIndex < uniqueIDs.count {
                    let assetID = uniqueIDs[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await Self.preloadSingleAsset(assetID, loader: loader)
                    }
                }
            }
        }
    }

    private static func preloadSingleAsset(_ assetID: UUID, loader: ThumbnailImageLoader) async {
        let preview = await loader.loadCGImage(for: assetID, tier: .preview1400)
        if preview == nil && loader.cachedCGImage(for: assetID, tier: .grid520) == nil {
            _ = await loader.loadCGImage(for: assetID, tier: .grid520)
        }
    }

    /// Snapshots cached `CGImage` references on `@MainActor` so off-main-thread rendering touches zero actor-isolated stores.
    private static func snapshotResolvedImages(
        for document: MoodboardDocument,
        loader: ThumbnailImageLoader,
        resolveImage: ((UUID) -> CGImage?)?
    ) -> [UUID: CGImage] {
        var result: [UUID: CGImage] = [:]
        var seen = Set<UUID>()
        for assetID in document.referencedAssetIDs where seen.insert(assetID).inserted {
            if let direct = resolveImage?(assetID) {
                result[assetID] = direct
            } else if let cachedCG = loader.cachedCGImage(for: assetID, tier: .preview1400)
                ?? loader.cachedCGImage(for: assetID, tier: .grid520) {
                result[assetID] = cachedCG
            } else if let nsImg = loader.cachedOriginalImage(for: assetID),
                      let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                result[assetID] = cg
            }
        }
        return result
    }

    /// Computes canonical export bounds (nodes + ink strokes + connector curves/labels), deduplicated header
    /// palette height, and safe bitmap dimensions bounded by both `16384px` per side and `36M` total pixels.
    public nonisolated static func computeLayout(
        document: MoodboardDocument,
        assetsByID: [UUID: AssetRecord],
        containerWidth: Double = 1120,
        options: MoodboardExportOptions = MoodboardExportOptions()
    ) -> MoodboardExportLayout {
        let resolvedFrames: [UUID: BoardRect]
        switch document.mode {
        case .autoEditorial(let cfg):
            resolvedFrames = EditorialLayoutSolver.solve(
                nodes: document.nodes,
                config: cfg,
                containerWidth: containerWidth,
                assetsByID: assetsByID
            ).frames
        case .freeform:
            resolvedFrames = Dictionary(uniqueKeysWithValues: document.nodes.map { ($0.id, $0.frame) })
        }

        let nodesByID = Dictionary(uniqueKeysWithValues: document.nodes.map { ($0.id, $0) })

        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude

        @inline(__always)
        func includePoint(_ x: Double, _ y: Double, padX: Double = 0, padY: Double = 0) {
            guard x.isFinite, y.isFinite else { return }
            minX = min(minX, x - padX)
            minY = min(minY, y - padY)
            maxX = max(maxX, x + padX)
            maxY = max(maxY, y + padY)
        }

        for node in document.nodes {
            guard let rect = resolvedFrames[node.id],
                  rect.x.isFinite, rect.y.isFinite,
                  rect.width.isFinite, rect.height.isFinite,
                  rect.width > 0, rect.height > 0 else { continue }
            let rot = node.rotationDegrees.isFinite ? node.rotationDegrees : 0
            if abs(rot) > 0.1 {
                let center = CGPoint(x: rect.midX, y: rect.midY)
                let corners = [
                    CGPoint(x: rect.minX, y: rect.minY),
                    CGPoint(x: rect.maxX, y: rect.minY),
                    CGPoint(x: rect.minX, y: rect.maxY),
                    CGPoint(x: rect.maxX, y: rect.maxY)
                ]
                for corner in corners {
                    let rotated = ConnectorGeometry.rotatedPoint(corner, around: center, degrees: rot)
                    includePoint(Double(rotated.x), Double(rotated.y))
                }
            } else {
                includePoint(rect.minX, rect.minY)
                includePoint(rect.maxX, rect.maxY)
            }
        }
        if options.includeAnnotations {
            for stroke in document.inkStrokes {
                let lw = stroke.lineWidth.isFinite ? max(1, stroke.lineWidth) : 3.0
                for pt in stroke.points {
                    includePoint(pt.x, pt.y, padX: lw, padY: lw)
                }
            }
            for conn in document.connectors {
                guard let fromRect = resolvedFrames[conn.fromNodeID],
                      let toRect = resolvedFrames[conn.toNodeID] else { continue }
                let fromNode = nodesByID[conn.fromNodeID]
                let toNode = nodesByID[conn.toNodeID]
                let (s, e, c1, c2) = ConnectorGeometry.resolvePathPoints(
                    fromRect: fromRect.cgRect,
                    fromAnchor: conn.fromAnchor,
                    fromNormalizedPoint: conn.fromNormalizedPoint,
                    fromRotationDegrees: fromNode?.rotationDegrees ?? 0,
                    fromFlipHorizontal: fromNode?.flipHorizontal ?? false,
                    fromFlipVertical: fromNode?.flipVertical ?? false,
                    toRect: toRect.cgRect,
                    toAnchor: conn.toAnchor,
                    toNormalizedPoint: conn.toNormalizedPoint,
                    toRotationDegrees: toNode?.rotationDegrees ?? 0,
                    toFlipHorizontal: toNode?.flipHorizontal ?? false,
                    toFlipVertical: toNode?.flipVertical ?? false,
                    style: conn.style
                )
                includePoint(Double(s.x), Double(s.y), padX: 14, padY: 14)
                includePoint(Double(e.x), Double(e.y), padX: 14, padY: 14)
                if conn.style == .curved {
                    // Sample curve points at t = 0.25, 0.5, 0.75 so bowing curves never clip
                    for t in [CGFloat(0.25), 0.5, 0.75] {
                        let mt = 1 - t
                        let bx = mt*mt*mt*s.x + 3*mt*mt*t*c1.x + 3*mt*t*t*c2.x + t*t*t*e.x
                        let by = mt*mt*mt*s.y + 3*mt*mt*t*c1.y + 3*mt*t*t*c2.y + t*t*t*e.y
                        includePoint(Double(bx), Double(by), padX: 12, padY: 12)
                    }
                }
                if let label = conn.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                    let mid = ConnectorGeometry.midpoint(start: s, end: e, c1: c1, c2: c2, style: conn.style)
                    let estHalfW = max(36.0, Double(label.count) * 7.0 + 16.0)
                    includePoint(Double(mid.x), Double(mid.y), padX: estHalfW, padY: 18)
                }
            }
        }

        if !minX.isFinite || !minY.isFinite || !maxX.isFinite || !maxY.isFinite || maxX <= minX || maxY <= minY {
            minX = 0
            minY = 0
            maxX = 960
            maxY = 640
        }

        // Skip redundant top header palette strip when the canvas already contains an on-canvas palette strip node
        let hasCanvasPaletteStrip = document.nodes.contains { node in
            if case .paletteStrip = node.kind { return true }
            return false
        }
        let includesHeaderPalette = options.includePaletteStrip
            && !document.extractedPalette.isEmpty
            && !hasCanvasPaletteStrip
        let headerHeight: CGFloat = includesHeaderPalette ? 72 : 44
        let pad = options.padding.isFinite ? max(16, min(160, options.padding)) : 40
        let rawContentW = max(1, CGFloat(maxX - minX))
        let rawContentH = max(1, CGFloat(maxY - minY))

        let maxAvailableContentW = max(200, maxCanvasLogicalSide - pad * 2)
        let maxAvailableContentH = max(200, maxCanvasLogicalSide - pad * 2 - headerHeight)
        let contentScale = min(1.0, min(maxAvailableContentW / rawContentW, maxAvailableContentH / rawContentH))
        let scaledContentW = rawContentW * contentScale
        let scaledContentH = rawContentH * contentScale

        let canvasW = max(640, min(maxCanvasLogicalSide, ceil(scaledContentW + pad * 2)))
        let canvasH = max(420, min(maxCanvasLogicalSide, ceil(scaledContentH + pad * 2 + headerHeight)))

        let requestedScale = options.scale.isFinite ? max(1.0, min(3.0, options.scale)) : 2.0
        let maxScaleBySide = min(maxBitmapSide / max(1, canvasW), maxBitmapSide / max(1, canvasH))
        let maxScaleByBudget = sqrt(maxBitmapPixels / max(1, canvasW * canvasH))
        let rasterScale = max(0.25, min(requestedScale, min(maxScaleBySide, maxScaleByBudget)))
        let effectiveScale = rasterScale * contentScale
        let pixelW = max(1, min(Int(maxBitmapSide), Int((canvasW * rasterScale).rounded())))
        let pixelH = max(1, min(Int(maxBitmapSide), Int((canvasH * rasterScale).rounded())))

        return MoodboardExportLayout(
            resolvedFrames: resolvedFrames,
            minX: minX,
            minY: minY,
            contentScale: contentScale,
            headerHeight: headerHeight,
            padding: pad,
            canvasWidth: canvasW,
            canvasHeight: canvasH,
            requestedScale: requestedScale,
            rasterScale: rasterScale,
            effectiveScale: effectiveScale,
            pixelWidth: pixelW,
            pixelHeight: pixelH,
            includesHeaderPalette: includesHeaderPalette
        )
    }

    public static func renderImage(
        document: MoodboardDocument,
        assetsByID: [UUID: AssetRecord],
        loader: ThumbnailImageLoader,
        containerWidth: Double = 1120,
        options: MoodboardExportOptions = MoodboardExportOptions(),
        resolveImage: ((UUID) -> CGImage?)? = nil
    ) -> NSImage? {
        let resolvedImages = snapshotResolvedImages(for: document, loader: loader, resolveImage: resolveImage)
        guard let (rep, _) = renderBitmapRepOffMain(
            document: document,
            assetsByID: assetsByID,
            resolvedImages: resolvedImages,
            format: .png,
            containerWidth: containerWidth,
            options: options
        ) else {
            return nil
        }
        let finalImage = NSImage(size: rep.size)
        finalImage.addRepresentation(rep)
        return finalImage
    }

    public static func renderImageAsync(
        document: MoodboardDocument,
        assetsByID: [UUID: AssetRecord],
        loader: ThumbnailImageLoader,
        containerWidth: Double = 1120,
        options: MoodboardExportOptions = MoodboardExportOptions(),
        resolveImage: ((UUID) -> CGImage?)? = nil
    ) async -> NSImage? {
        await preloadImages(for: document, loader: loader)
        let resolvedImages = snapshotResolvedImages(for: document, loader: loader, resolveImage: resolveImage)
        return await Task.detached(priority: .userInitiated) {
            guard let (rep, _) = Self.renderBitmapRepOffMain(
                document: document,
                assetsByID: assetsByID,
                resolvedImages: resolvedImages,
                format: .png,
                containerWidth: containerWidth,
                options: options
            ) else {
                return nil
            }
            let finalImage = NSImage(size: rep.size)
            finalImage.addRepresentation(rep)
            return finalImage
        }.value
    }

    /// Renders a vector + JPEG/alpha-preserving PDF directly via CoreGraphics `CGContext(consumer:mediaBox:)`.
    public static func renderPDFData(
        document: MoodboardDocument,
        assetsByID: [UUID: AssetRecord],
        loader: ThumbnailImageLoader,
        containerWidth: Double = 1120,
        options: MoodboardExportOptions = MoodboardExportOptions(),
        resolveImage: ((UUID) -> CGImage?)? = nil
    ) -> MoodboardExportResult? {
        let resolvedImages = snapshotResolvedImages(for: document, loader: loader, resolveImage: resolveImage)
        return renderPDFDataOffMain(
            document: document,
            assetsByID: assetsByID,
            resolvedImages: resolvedImages,
            containerWidth: containerWidth,
            options: options
        )
    }

    /// Unified off-main-thread export pipeline supporting PNG, JPG, PDF, optional selection subset,
    /// and truthful scale metadata.
    public static func exportDataAsync(
        document: MoodboardDocument,
        selectedNodeIDs: Set<UUID> = [],
        assetsByID: [UUID: AssetRecord],
        loader: ThumbnailImageLoader,
        format: MoodboardExportFormat,
        containerWidth: Double = 1120,
        options: MoodboardExportOptions = MoodboardExportOptions(),
        resolveImage: ((UUID) -> CGImage?)? = nil
    ) async -> MoodboardExportResult? {
        let targetDocument: MoodboardDocument = if options.exportSelectionOnly && !selectedNodeIDs.isEmpty {
            BoardCommands.exportSubset(document, ids: selectedNodeIDs)
        } else {
            document
        }
        await preloadImages(for: targetDocument, loader: loader)
        let resolvedImages = snapshotResolvedImages(for: targetDocument, loader: loader, resolveImage: resolveImage)
        return await Task.detached(priority: .userInitiated) {
            Self.renderDataOffMain(
                document: targetDocument,
                assetsByID: assetsByID,
                resolvedImages: resolvedImages,
                format: format,
                containerWidth: containerWidth,
                options: options
            )
        }.value
    }

    public static func renderData(
        document: MoodboardDocument,
        assetsByID: [UUID: AssetRecord],
        loader: ThumbnailImageLoader,
        format: MoodboardExportFormat,
        containerWidth: Double = 1120,
        options: MoodboardExportOptions = MoodboardExportOptions(),
        resolveImage: ((UUID) -> CGImage?)? = nil
    ) -> MoodboardExportResult? {
        let resolvedImages = snapshotResolvedImages(for: document, loader: loader, resolveImage: resolveImage)
        return renderDataOffMain(
            document: document,
            assetsByID: assetsByID,
            resolvedImages: resolvedImages,
            format: format,
            containerWidth: containerWidth,
            options: options
        )
    }

    // MARK: - Nonisolated Off-Main-Thread Rendering Core

    public nonisolated static func renderDataOffMain(
        document: MoodboardDocument,
        assetsByID: [UUID: AssetRecord],
        resolvedImages: [UUID: CGImage],
        format: MoodboardExportFormat,
        containerWidth: Double = 1120,
        options: MoodboardExportOptions = MoodboardExportOptions()
    ) -> MoodboardExportResult? {
        if format == .pdf {
            return renderPDFDataOffMain(
                document: document,
                assetsByID: assetsByID,
                resolvedImages: resolvedImages,
                containerWidth: containerWidth,
                options: options
            )
        }
        guard let (rep, layout) = renderBitmapRepOffMain(
            document: document,
            assetsByID: assetsByID,
            resolvedImages: resolvedImages,
            format: format,
            containerWidth: containerWidth,
            options: options
        ) else {
            return nil
        }
        let encoded: Data? = switch format {
        case .png:
            rep.representation(using: .png, properties: [:])
        case .jpeg:
            rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92])
        case .pdf:
            nil
        }
        guard let encoded else { return nil }
        return MoodboardExportResult(
            data: encoded,
            format: format,
            pixelWidth: layout.pixelWidth,
            pixelHeight: layout.pixelHeight,
            requestedScale: layout.requestedScale,
            effectiveScale: layout.effectiveScale,
            wasDownscaled: layout.wasDownscaled
        )
    }

    private nonisolated static func renderPDFDataOffMain(
        document: MoodboardDocument,
        assetsByID: [UUID: AssetRecord],
        resolvedImages: [UUID: CGImage],
        containerWidth: Double = 1120,
        options: MoodboardExportOptions = MoodboardExportOptions()
    ) -> MoodboardExportResult? {
        let layout = computeLayout(
            document: document,
            assetsByID: assetsByID,
            containerWidth: containerWidth,
            options: options
        )
        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData) else { return nil }
        var mediaBox = CGRect(x: 0, y: 0, width: layout.canvasWidth, height: layout.canvasHeight)
        let info: [CFString: Any] = [
            kCGPDFContextTitle: document.title,
            kCGPDFContextCreator: "Charkle"
        ]
        guard let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, info as CFDictionary) else {
            return nil
        }

        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        ctx.translateBy(x: 0, y: layout.canvasHeight)
        ctx.scaleBy(x: 1, y: -1)
        let flippedNsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.current = flippedNsCtx

        drawBoard(
            in: ctx,
            document: document,
            layout: layout,
            format: .pdf,
            assetsByID: assetsByID,
            resolvedImages: resolvedImages,
            options: options,
            embedImagesAsJPEG: true
        )

        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()

        let outData = pdfData as Data
        guard !outData.isEmpty else { return nil }
        return MoodboardExportResult(
            data: outData,
            format: .pdf,
            pixelWidth: Int(layout.canvasWidth.rounded()),
            pixelHeight: Int(layout.canvasHeight.rounded()),
            requestedScale: 1.0,
            effectiveScale: 1.0,
            wasDownscaled: false
        )
    }

    private nonisolated static func renderBitmapRepOffMain(
        document: MoodboardDocument,
        assetsByID: [UUID: AssetRecord],
        resolvedImages: [UUID: CGImage],
        format: MoodboardExportFormat,
        containerWidth: Double = 1120,
        options: MoodboardExportOptions = MoodboardExportOptions()
    ) -> (NSBitmapImageRep, MoodboardExportLayout)? {
        let layout = computeLayout(
            document: document,
            assetsByID: assetsByID,
            containerWidth: containerWidth,
            options: options
        )

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: layout.pixelWidth,
            pixelsHigh: layout.pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = NSSize(width: layout.canvasWidth, height: layout.canvasHeight)

        NSGraphicsContext.saveGraphicsState()
        guard let baseNsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        let ctx = baseNsCtx.cgContext
        ctx.translateBy(x: 0, y: layout.canvasHeight)
        ctx.scaleBy(x: 1, y: -1)
        let flippedNsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.current = flippedNsCtx
        defer {
            _ = baseNsCtx
            NSGraphicsContext.restoreGraphicsState()
        }

        drawBoard(
            in: ctx,
            document: document,
            layout: layout,
            format: format,
            assetsByID: assetsByID,
            resolvedImages: resolvedImages,
            options: options,
            embedImagesAsJPEG: false
        )
        return (rep, layout)
    }

    /// Unified CoreGraphics board drawing core shared by PNG, JPG, and PDF exporters.
    private nonisolated static func drawBoard(
        in ctx: CGContext,
        document: MoodboardDocument,
        layout: MoodboardExportLayout,
        format: MoodboardExportFormat,
        assetsByID: [UUID: AssetRecord],
        resolvedImages: [UUID: CGImage],
        options: MoodboardExportOptions,
        embedImagesAsJPEG: Bool
    ) {
        let dark = options.resolvedDarkAppearance
        let isTransparent = options.usesTransparentBackground(for: format)

        if !isTransparent {
            let bgColor = dark ? hexNSColor("#141518") : hexNSColor("#F5F5F6")
            ctx.setFillColor(bgColor.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: layout.canvasWidth, height: layout.canvasHeight))
        }

        let inkPrimary = dark ? NSColor.white.withAlphaComponent(0.92) : NSColor.black.withAlphaComponent(0.86)
        let inkSecondary = dark ? NSColor.white.withAlphaComponent(0.55) : NSColor.black.withAlphaComponent(0.50)

        drawHeader(
            ctx: ctx,
            document: document,
            canvasWidth: layout.canvasWidth,
            padding: layout.padding,
            includePalette: layout.includesHeaderPalette,
            inkPrimary: inkPrimary,
            inkSecondary: inkSecondary
        )

        ctx.saveGState()
        ctx.translateBy(x: layout.padding, y: layout.padding + layout.headerHeight)
        if layout.contentScale < 0.9999 {
            ctx.scaleBy(x: layout.contentScale, y: layout.contentScale)
        }
        ctx.translateBy(x: -CGFloat(layout.minX), y: -CGFloat(layout.minY))

        let orderedNodes = document.nodes.sorted { lhs, rhs in
            let lGroup = if case .groupFrame = lhs.kind { true } else { false }
            let rGroup = if case .groupFrame = rhs.kind { true } else { false }
            if lGroup != rGroup { return lGroup }
            if lhs.zIndex != rhs.zIndex { return lhs.zIndex < rhs.zIndex }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let nodesByID = Dictionary(uniqueKeysWithValues: document.nodes.map { ($0.id, $0) })

        for node in orderedNodes {
            guard let baseRect = layout.resolvedFrames[node.id],
                  baseRect.x.isFinite, baseRect.y.isFinite,
                  baseRect.width.isFinite, baseRect.height.isFinite,
                  baseRect.width > 0, baseRect.height > 0 else { continue }
            let drawRect = CGRect(
                x: CGFloat(baseRect.x),
                y: CGFloat(baseRect.y),
                width: CGFloat(baseRect.width),
                height: CGFloat(baseRect.height)
            )
            drawNode(
                ctx: ctx,
                node: node,
                rect: drawRect,
                extractedPalette: document.extractedPalette,
                assetsByID: assetsByID,
                resolvedImages: resolvedImages,
                darkAppearance: dark,
                embedImagesAsJPEG: embedImagesAsJPEG
            )
        }

        if options.includeAnnotations {
            for connector in document.connectors {
                guard let fromRect = layout.resolvedFrames[connector.fromNodeID],
                      let toRect = layout.resolvedFrames[connector.toNodeID] else { continue }
                let fromNode = nodesByID[connector.fromNodeID]
                let toNode = nodesByID[connector.toNodeID]
                drawConnector(
                    ctx: ctx,
                    connector: connector,
                    fromRect: fromRect.cgRect,
                    fromNode: fromNode,
                    toRect: toRect.cgRect,
                    toNode: toNode,
                    darkAppearance: dark
                )
            }

            for stroke in document.inkStrokes where stroke.points.count >= 2 {
                drawInkStroke(ctx: ctx, stroke: stroke, offsetX: 0, offsetY: 0)
            }
        }

        ctx.restoreGState()
    }

    @discardableResult
    public static func copyToPasteboard(
        document: MoodboardDocument,
        assetsByID: [UUID: AssetRecord],
        loader: ThumbnailImageLoader,
        containerWidth: Double = 1120,
        options: MoodboardExportOptions = MoodboardExportOptions(),
        resolveImage: ((UUID) -> CGImage?)? = nil
    ) -> Bool {
        let resolvedImages = snapshotResolvedImages(for: document, loader: loader, resolveImage: resolveImage)
        guard let (rep, _) = renderBitmapRepOffMain(
            document: document,
            assetsByID: assetsByID,
            resolvedImages: resolvedImages,
            format: .png,
            containerWidth: containerWidth,
            options: options
        ),
              let png = rep.representation(using: .png, properties: [:]) else {
            return false
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(png, forType: .png)
        if rep.pixelsWide * rep.pixelsHigh <= 4_000_000, let tiff = rep.tiffRepresentation {
            pb.setData(tiff, forType: .tiff)
        }
        return true
    }

    public static func copyToPasteboardAsync(
        document: MoodboardDocument,
        selectedNodeIDs: Set<UUID> = [],
        assetsByID: [UUID: AssetRecord],
        loader: ThumbnailImageLoader,
        containerWidth: Double = 1120,
        options: MoodboardExportOptions = MoodboardExportOptions(),
        resolveImage: ((UUID) -> CGImage?)? = nil
    ) async -> MoodboardExportResult? {
        guard let result = await exportDataAsync(
            document: document,
            selectedNodeIDs: selectedNodeIDs,
            assetsByID: assetsByID,
            loader: loader,
            format: .png,
            containerWidth: containerWidth,
            options: options,
            resolveImage: resolveImage
        ) else {
            return nil
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(result.data, forType: .png)
        return result
    }

    @discardableResult
    public static func exportToFile(
        document: MoodboardDocument,
        assetsByID: [UUID: AssetRecord],
        loader: ThumbnailImageLoader,
        url: URL,
        format: MoodboardExportFormat,
        containerWidth: Double = 1120,
        options: MoodboardExportOptions = MoodboardExportOptions(),
        resolveImage: ((UUID) -> CGImage?)? = nil
    ) throws -> MoodboardExportResult {
        guard let result = renderData(
            document: document,
            assetsByID: assetsByID,
            loader: loader,
            format: format,
            containerWidth: containerWidth,
            options: options,
            resolveImage: resolveImage
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try result.data.write(to: url, options: .atomic)
        return result
    }

    // MARK: - CoreGraphics Drawing Primitives (All Nonisolated)

    private nonisolated static func drawHeader(
        ctx: CGContext,
        document: MoodboardDocument,
        canvasWidth: CGFloat,
        padding: CGFloat,
        includePalette: Bool,
        inkPrimary: NSColor,
        inkSecondary: NSColor
    ) {
        var paletteReserveW: CGFloat = 0
        if includePalette, !document.extractedPalette.isEmpty {
            let swatches = Array(document.extractedPalette.prefix(7))
            let swatchW: CGFloat = 28
            let swatchH: CGFloat = 20
            let gap: CGFloat = 6
            let totalW = CGFloat(swatches.count) * swatchW + CGFloat(max(0, swatches.count - 1)) * gap
            paletteReserveW = totalW + 16
            var x = canvasWidth - padding - totalW
            let y = padding * 0.65 + 4
            for color in swatches {
                let r = CGRect(x: x, y: y, width: swatchW, height: swatchH)
                let path = CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil)
                ctx.addPath(path)
                ctx.setFillColor(hexNSColor(color.hex).cgColor)
                ctx.fillPath()
                x += swatchW + gap
            }
        }

        let maxTitleW = max(120, canvasWidth - padding * 2 - paletteReserveW)
        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineBreakMode = .byTruncatingTail
        let titleAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 20, weight: .semibold),
            .foregroundColor: inkPrimary,
            .paragraphStyle: titleParagraph
        ]
        NSString(string: document.title).draw(
            in: CGRect(x: padding, y: padding * 0.65, width: maxTitleW, height: 26),
            withAttributes: titleAttr
        )

        if !document.subtitle.isEmpty {
            let subAttr: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .regular),
                .foregroundColor: inkSecondary,
                .paragraphStyle: titleParagraph
            ]
            NSString(string: document.subtitle).draw(
                in: CGRect(x: padding, y: padding * 0.65 + 26, width: maxTitleW, height: 18),
                withAttributes: subAttr
            )
        }
    }

    /// Prepares an image for PDF embedding:
    /// - Transparent images (PNGs, subject cutouts) keep their alpha channel intact (downscaled to ≤1800px if needed)
    ///   so PDF embeds a clean SMask instead of turning transparent areas black.
    /// - Opaque images are JPEG-encoded (`0.88` quality, max `1800px` long side) so PDF streams stay compact.
    private nonisolated static func pdfPreparedCGImage(from source: CGImage, darkAppearance: Bool) -> CGImage {
        let alpha = source.alphaInfo
        let hasAlphaChannel = (alpha != .none && alpha != .noneSkipFirst && alpha != .noneSkipLast)
        let maxSide = max(CGFloat(source.width), CGFloat(source.height))

        if hasAlphaChannel {
            // Preserve true transparency via alpha-capable CGImage (downscaling only if oversized)
            guard maxSide > pdfImageMaxPixelSide else { return source }
            let scale = pdfImageMaxPixelSide / maxSide
            let w = max(1, Int((CGFloat(source.width) * scale).rounded()))
            let h = max(1, Int((CGFloat(source.height) * scale).rounded()))
            if let alphaCtx = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                alphaCtx.interpolationQuality = .high
                alphaCtx.clear(CGRect(x: 0, y: 0, width: w, height: h))
                alphaCtx.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
                return alphaCtx.makeImage() ?? source
            }
            return source
        }

        // Opaque image: resize onto board ground if > 1800px, then JPEG-encode for compact DCTDecode PDF stream
        let targetImage: CGImage
        if maxSide > pdfImageMaxPixelSide {
            let scale = pdfImageMaxPixelSide / maxSide
            let w = max(1, Int((CGFloat(source.width) * scale).rounded()))
            let h = max(1, Int((CGFloat(source.height) * scale).rounded()))
            if let resizedCtx = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) {
                resizedCtx.interpolationQuality = .high
                let bg = darkAppearance ? hexNSColor("#141518") : hexNSColor("#F5F5F6")
                resizedCtx.setFillColor(bg.cgColor)
                resizedCtx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                resizedCtx.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
                targetImage = resizedCtx.makeImage() ?? source
            } else {
                targetImage = source
            }
        } else {
            targetImage = source
        }

        let jpegData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            jpegData as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return targetImage
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: pdfJPEGQuality
        ]
        CGImageDestinationAddImage(dest, targetImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest),
              let provider = CGDataProvider(data: jpegData as CFData),
              let jpegImage = CGImage(
                jpegDataProviderSource: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return targetImage
        }
        return jpegImage
    }

    private nonisolated static func drawNode(
        ctx: CGContext,
        node: BoardNode,
        rect: CGRect,
        extractedPalette: [LabColor],
        assetsByID: [UUID: AssetRecord],
        resolvedImages: [UUID: CGImage],
        darkAppearance: Bool,
        embedImagesAsJPEG: Bool
    ) {
        ctx.saveGState()
        let rot = node.rotationDegrees.isFinite ? node.rotationDegrees : 0
        if abs(rot) > 0.1 {
            ctx.translateBy(x: rect.midX, y: rect.midY)
            ctx.rotate(by: CGFloat(rot * .pi / 180.0))
            ctx.translateBy(x: -rect.midX, y: -rect.midY)
        }

        switch node.kind {
        case .assetRef(let assetID, _, _, _):
            let clipPath = CGPath(roundedRect: rect, cornerWidth: 12, cornerHeight: 12, transform: nil)
            ctx.addPath(clipPath)
            ctx.clip()

            if let baseCG = resolvedImages[assetID] {
                let croppedCG: CGImage = {
                    guard case .assetRef(_, let crop?, _, _) = node.kind,
                          crop != .full, crop.width > 0.04, crop.height > 0.04 else {
                        return baseCG
                    }
                    let clamped = crop.clamped()
                    let pixelRect = CGRect(
                        x: (clamped.x * Double(baseCG.width)).rounded(.down),
                        y: (clamped.y * Double(baseCG.height)).rounded(.down),
                        width: max(4, (clamped.width * Double(baseCG.width)).rounded()),
                        height: max(4, (clamped.height * Double(baseCG.height)).rounded())
                    ).intersection(CGRect(x: 0, y: 0, width: baseCG.width, height: baseCG.height))
                    if pixelRect.width >= 4, pixelRect.height >= 4, let cropped = baseCG.cropping(to: pixelRect) {
                        return cropped
                    }
                    return baseCG
                }()
                let cgImg = embedImagesAsJPEG
                    ? pdfPreparedCGImage(from: croppedCG, darkAppearance: darkAppearance)
                    : croppedCG

                let imgAspect = CGFloat(cgImg.width) / max(1, CGFloat(cgImg.height))
                let boxAspect = rect.width / max(1, rect.height)
                var drawR = rect
                if imgAspect > boxAspect {
                    let scaledW = rect.height * imgAspect
                    drawR = CGRect(x: rect.midX - scaledW * 0.5, y: rect.minY, width: scaledW, height: rect.height)
                } else {
                    let scaledH = rect.width / imgAspect
                    drawR = CGRect(x: rect.minX, y: rect.midY - scaledH * 0.5, width: rect.width, height: scaledH)
                }
                ctx.saveGState()
                ctx.translateBy(x: rect.midX, y: rect.midY)
                ctx.scaleBy(
                    x: node.flipHorizontal ? -1 : 1,
                    y: node.flipVertical ? -1 : 1
                )
                ctx.translateBy(x: -rect.midX, y: -rect.midY)
                ctx.translateBy(x: drawR.minX, y: drawR.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: drawR.width, height: drawR.height))
                ctx.restoreGState()
            } else {
                let asset = assetsByID[assetID]
                let hex = asset?.dominantColors.first?.hex ?? (darkAppearance ? "#2B2F36" : "#DCE0E6")
                ctx.setFillColor(hexNSColor(hex).cgColor)
                ctx.fill(rect)
                if let title = asset?.title {
                    let attr: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                        .foregroundColor: isLightHex(hex) ? NSColor.black.withAlphaComponent(0.72) : NSColor.white.withAlphaComponent(0.86)
                    ]
                    NSString(string: title).draw(in: rect.insetBy(dx: 12, dy: 12), withAttributes: attr)
                }
            }

        case .note(let title, let text, let style, let fontSize):
            let (bg, fg) = noteColors(for: style)
            let path = CGPath(roundedRect: rect, cornerWidth: 12, cornerHeight: 12, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(bg.cgColor)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(fg.withAlphaComponent(0.14).cgColor)
            ctx.setLineWidth(1)
            ctx.strokePath()

            let safeFontSize = fontSize.isFinite ? max(12, min(48, fontSize)) : 14
            let innerW = max(12, rect.width - 28)
            var textY = rect.minY + 14
            if let title, !title.isEmpty {
                let titleAttr: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: CGFloat(max(13, safeFontSize + 1)), weight: .semibold),
                    .foregroundColor: fg
                ]
                NSString(string: title).draw(in: CGRect(x: rect.minX + 14, y: textY, width: innerW, height: 24), withAttributes: titleAttr)
                textY += 24
            }
            let bodyAttr: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: CGFloat(safeFontSize), weight: .regular),
                .foregroundColor: fg.withAlphaComponent(0.88)
            ]
            NSString(string: text).draw(in: CGRect(x: rect.minX + 14, y: textY, width: innerW, height: max(20, rect.maxY - textY - 12)), withAttributes: bodyAttr)

        case .groupFrame(let title, let tint):
            let tintColor = groupTintNSColor(tint)
            let path = CGPath(roundedRect: rect, cornerWidth: 12, cornerHeight: 12, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(tintColor.withAlphaComponent(darkAppearance ? 0.08 : 0.045).cgColor)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(tintColor.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1.25)
            ctx.strokePath()

            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let attr: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: darkAppearance ? NSColor.white.withAlphaComponent(0.88) : NSColor.black.withAlphaComponent(0.78),
                .paragraphStyle: paragraph
            ]
            NSString(string: title).draw(
                in: CGRect(x: rect.minX + 14, y: rect.minY + 10, width: max(24, rect.width - 28), height: 20),
                withAttributes: attr
            )

        case .paletteStrip(let colors, let autoSync):
            let path = CGPath(roundedRect: rect, cornerWidth: 12, cornerHeight: 12, transform: nil)
            ctx.addPath(path)
            ctx.clip()
            let activeColors = (autoSync && !extractedPalette.isEmpty) ? extractedPalette : colors
            let list = activeColors.isEmpty ? [LabColor.fromHex("#808080")] : activeColors
            let segW = rect.width / CGFloat(list.count)
            for (idx, color) in list.enumerated() {
                let r = CGRect(x: rect.minX + CGFloat(idx) * segW, y: rect.minY, width: segW + 0.5, height: rect.height)
                ctx.setFillColor(hexNSColor(color.hex).cgColor)
                ctx.fill(r)
                if segW >= 66 {
                    let attr: [NSAttributedString.Key: Any] = [
                        .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
                        .foregroundColor: isLightHex(color.hex) ? NSColor.black.withAlphaComponent(0.78) : NSColor.white.withAlphaComponent(0.88)
                    ]
                    NSString(string: color.hex.uppercased()).draw(
                        in: CGRect(x: r.minX + 8, y: r.maxY - 24, width: max(12, segW - 12), height: 18),
                        withAttributes: attr
                    )
                }
            }
        }

        ctx.restoreGState()
    }

    private nonisolated static func drawConnector(
        ctx: CGContext,
        connector: BoardConnector,
        fromRect: CGRect,
        fromNode: BoardNode?,
        toRect: CGRect,
        toNode: BoardNode?,
        darkAppearance: Bool
    ) {
        let (start, end, c1, c2) = ConnectorGeometry.resolvePathPoints(
            fromRect: fromRect,
            fromAnchor: connector.fromAnchor,
            fromNormalizedPoint: connector.fromNormalizedPoint,
            fromRotationDegrees: fromNode?.rotationDegrees ?? 0,
            fromFlipHorizontal: fromNode?.flipHorizontal ?? false,
            fromFlipVertical: fromNode?.flipVertical ?? false,
            toRect: toRect,
            toAnchor: connector.toAnchor,
            toNormalizedPoint: connector.toNormalizedPoint,
            toRotationDegrees: toNode?.rotationDegrees ?? 0,
            toFlipHorizontal: toNode?.flipHorizontal ?? false,
            toFlipVertical: toNode?.flipVertical ?? false,
            style: connector.style
        )
        ctx.saveGState()
        let strokeColor = hexNSColor(connector.colorHex)
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(2.0)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if connector.dashed {
            ctx.setLineDash(phase: 0, lengths: [6, 5])
        }

        ctx.beginPath()
        ctx.move(to: start)
        switch connector.style {
        case .curved:
            ctx.addCurve(to: end, control1: c1, control2: c2)
        case .elbow:
            let midX = (start.x + end.x) * 0.5
            ctx.addLine(to: CGPoint(x: midX, y: start.y))
            ctx.addLine(to: CGPoint(x: midX, y: end.y))
            ctx.addLine(to: end)
        case .straight:
            ctx.addLine(to: end)
        }
        ctx.strokePath()

        ctx.setLineDash(phase: 0, lengths: [])
        let tangentSource: CGPoint = switch connector.style {
        case .curved: c2
        case .elbow: CGPoint(x: (start.x + end.x) * 0.5, y: end.y)
        case .straight: start
        }
        let angle = atan2(end.y - tangentSource.y, end.x - tangentSource.x)
        let arrowLen: CGFloat = 10
        let spread: CGFloat = .pi / 6.5
        let p1 = CGPoint(x: end.x - arrowLen * cos(angle - spread), y: end.y - arrowLen * sin(angle - spread))
        let p2 = CGPoint(x: end.x - arrowLen * cos(angle + spread), y: end.y - arrowLen * sin(angle + spread))
        ctx.beginPath()
        ctx.move(to: p1)
        ctx.addLine(to: end)
        ctx.addLine(to: p2)
        ctx.strokePath()

        if connector.toNormalizedPoint != nil {
            let halo = CGRect(x: end.x - 8, y: end.y - 8, width: 16, height: 16)
            ctx.setFillColor(strokeColor.withAlphaComponent(0.20).cgColor)
            ctx.fillEllipse(in: halo)
            let dot = CGRect(x: end.x - 3.5, y: end.y - 3.5, width: 7, height: 7)
            ctx.setFillColor(strokeColor.cgColor)
            ctx.fillEllipse(in: dot)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.92).cgColor)
            ctx.setLineWidth(1.4)
            ctx.strokeEllipse(in: dot)
        }

        if let rawLabel = connector.label?.trimmingCharacters(in: .whitespacesAndNewlines), !rawLabel.isEmpty {
            let mid = ConnectorGeometry.midpoint(start: start, end: end, c1: c1, c2: c2, style: connector.style)
            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: darkAppearance ? NSColor.white.withAlphaComponent(0.92) : NSColor.black.withAlphaComponent(0.86)
            ]
            let nsLabel = NSString(string: rawLabel)
            let textSize = nsLabel.size(withAttributes: labelAttrs)
            let pillW = ceil(textSize.width) + 16
            let pillH = ceil(textSize.height) + 6
            let pillRect = CGRect(x: mid.x - pillW * 0.5, y: mid.y - pillH * 0.5, width: pillW, height: pillH)
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH * 0.5, cornerHeight: pillH * 0.5, transform: nil)
            let pillBg = darkAppearance ? hexNSColor("#23262C") : hexNSColor("#FFFFFF")
            ctx.addPath(pillPath)
            ctx.setFillColor(pillBg.cgColor)
            ctx.fillPath()
            ctx.addPath(pillPath)
            ctx.setStrokeColor(strokeColor.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(0.9)
            ctx.strokePath()
            nsLabel.draw(
                at: NSPoint(x: pillRect.minX + 8, y: pillRect.minY + 3),
                withAttributes: labelAttrs
            )
        }
        ctx.restoreGState()
    }

    private nonisolated static func drawInkStroke(ctx: CGContext, stroke: InkStroke, offsetX: CGFloat, offsetY: CGFloat) {
        let pts: [CGPoint] = stroke.points.compactMap { pt in
            guard pt.x.isFinite, pt.y.isFinite else { return nil }
            return CGPoint(x: CGFloat(pt.x) + offsetX, y: CGFloat(pt.y) + offsetY)
        }
        guard pts.count >= 2 else { return }
        let safeOpacity = stroke.opacity.isFinite ? max(0.05, min(1.0, stroke.opacity)) : 0.92
        let safeWidth = stroke.lineWidth.isFinite ? max(0.5, min(64, stroke.lineWidth)) : 3.0
        ctx.saveGState()
        ctx.setStrokeColor(hexNSColor(stroke.colorHex).withAlphaComponent(CGFloat(safeOpacity)).cgColor)
        ctx.setLineWidth(CGFloat(safeWidth))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.beginPath()
        ctx.move(to: pts[0])
        if pts.count == 2 {
            ctx.addLine(to: pts[1])
        } else {
            for i in 1..<(pts.count - 1) {
                let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) * 0.5, y: (pts[i].y + pts[i + 1].y) * 0.5)
                ctx.addQuadCurve(to: mid, control: pts[i])
            }
            if let last = pts.last {
                ctx.addLine(to: last)
            }
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private nonisolated static func hexRGB(_ hex: String) -> (CGFloat, CGFloat, CGFloat) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return (r, g, b)
    }

    private nonisolated static func hexNSColor(_ hex: String) -> NSColor {
        let (r, g, b) = hexRGB(hex)
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    private nonisolated static func isLightHex(_ hex: String) -> Bool {
        let (r, g, b) = hexRGB(hex)
        return (0.299 * r + 0.587 * g + 0.114 * b) > 0.62
    }

    private nonisolated static func noteColors(for style: NoteStyle) -> (NSColor, NSColor) {
        switch style {
        case .paper: (hexNSColor("#FFFFFF"), hexNSColor("#1D1F23"))
        case .ink: (hexNSColor("#1D1F24"), hexNSColor("#F1F2F4"))
        case .warm: (hexNSColor("#F7F0E4"), hexNSColor("#392F22"))
        case .sage: (hexNSColor("#E8F0EA"), hexNSColor("#203227"))
        case .slate: (hexNSColor("#E9EEF3"), hexNSColor("#1F2B36"))
        }
    }

    private nonisolated static func groupTintNSColor(_ tint: GroupTint) -> NSColor {
        switch tint {
        case .neutral: hexNSColor("#7D838B")
        case .sand: hexNSColor("#B5956B")
        case .sage: hexNSColor("#6B8E76")
        case .slate: hexNSColor("#627A94")
        case .terracotta: hexNSColor("#BA6B55")
        case .ocean: hexNSColor("#4D7E97")
        }
    }
}
