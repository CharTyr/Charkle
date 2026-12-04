import AppKit
@testable import CharkleApp
@testable import CharkleCanvas
@testable import CharkleCore
import CoreGraphics
import Foundation
import PDFKit
import Testing

@Suite("Moodboard Unified Export, PDF & Shell Craft Contracts")
struct MoodboardExportAndShellTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func readSource(_ relativePath: String) throws -> String {
        try String(contentsOf: Self.repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    private func makeSolidCGImage(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage? {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Add subtle gradient bars so JPEG encoding exercises realistic DCT data
        ctx.setFillColor(CGColor(red: 1 - r * 0.5, green: 1 - g * 0.5, blue: 1 - b * 0.5, alpha: 0.45))
        ctx.fill(CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
        return ctx.makeImage()
    }

    @Test("PDF export renders valid multi-element board with 30 images under 25 MB")
    @MainActor
    func pdfExport30ImagesUnderBudget() throws {
        var nodes: [BoardNode] = []
        var assets: [UUID: AssetRecord] = [:]
        var images: [UUID: CGImage] = [:]
        for i in 0..<30 {
            let assetID = UUID()
            let col = i % 6
            let row = i / 6
            let asset = AssetRecord(
                id: assetID,
                title: "Photo \(i)",
                fileName: "photo_\(i).jpg",
                mediaKind: .image,
                pixelWidth: 1200,
                pixelHeight: 900
            )
            assets[assetID] = asset
            if let img = makeSolidCGImage(
                width: 1200,
                height: 900,
                r: CGFloat((i * 37) % 255) / 255.0,
                g: CGFloat((i * 73) % 255) / 255.0,
                b: CGFloat((i * 113) % 255) / 255.0
            ) {
                images[assetID] = img
            }
            nodes.append(BoardNode(
                kind: .assetRef(assetID: assetID, crop: nil, weight: 1, autoplayLoop: false),
                frame: BoardRect(x: Double(col) * 320, y: Double(row) * 240, width: 280, height: 210),
                zIndex: i
            ))
        }
        nodes.append(BoardNode(
            kind: .note(title: "光影方向", text: "自然窗光与温暖哑光纸面", style: .warm, fontSize: 14),
            frame: BoardRect(x: 0, y: 1260, width: 260, height: 140),
            zIndex: 40
        ))

        let doc = MoodboardDocument(
            title: "30 图视觉情绪板",
            subtitle: "导出压测",
            mode: .freeform,
            nodes: nodes,
            extractedPalette: [LabColor.fromHex("#C8B8A6"), LabColor.fromHex("#253237")]
        )
        let loader = ThumbnailImageLoader(engine: PlaceholderCharkleEngine())

        let result = try #require(MoodboardExporter.renderPDFData(
            document: doc,
            assetsByID: assets,
            loader: loader,
            options: MoodboardExportOptions(scale: 2.0, includeAnnotations: true, includePaletteStrip: true),
            resolveImage: { images[$0] }
        ))

        #expect(result.format == .pdf)
        // Valid PDF header & parses cleanly with PDFKit
        #expect(String(data: result.data.prefix(5), encoding: .ascii) == "%PDF-")
        let pdfDoc = try #require(PDFDocument(data: result.data))
        #expect(pdfDoc.pageCount == 1)
        // Must stay well below 25 MB budget (JPEG embedded streams)
        #expect(result.data.count <= 25 * 1024 * 1024)
    }

    @Test("PNG transparent background preserves alpha while header palette deduplicates when on-canvas paletteStrip exists")
    @MainActor
    func transparentPNGAndDeduplicatedPalette() throws {
        let paletteNode = BoardNode(
            kind: .paletteStrip(colors: [LabColor.fromHex("#2A60E0"), LabColor.fromHex("#F5F5F6")], autoSyncWithBoard: true),
            frame: BoardRect(x: 100, y: 100, width: 420, height: 84),
            zIndex: 1
        )
        let doc = MoodboardDocument(
            title: "透明导出测试",
            mode: .freeform,
            nodes: [paletteNode],
            extractedPalette: [LabColor.fromHex("#2A60E0"), LabColor.fromHex("#F5F5F6")]
        )
        let loader = ThumbnailImageLoader(engine: PlaceholderCharkleEngine())
        let opts = MoodboardExportOptions(
            scale: 1.0,
            includeAnnotations: true,
            includePaletteStrip: true,
            darkAppearance: false,
            background: .transparent
        )

        let layout = MoodboardExporter.computeLayout(document: doc, assetsByID: [:], options: opts)
        #expect(!layout.includesHeaderPalette)
        #expect(layout.headerHeight == 44)

        let pngResult = try #require(MoodboardExporter.renderData(
            document: doc,
            assetsByID: [:],
            loader: loader,
            format: .png,
            options: opts
        ))
        let rep = try #require(NSBitmapImageRep(data: pngResult.data))
        // Corner pixel (0, 0) outside nodes must remain transparent (alpha == 0)
        let cornerColor = try #require(rep.colorAt(x: 0, y: 0))
        #expect(cornerColor.alphaComponent < 0.05)
    }

    @Test("Selection-only export isolates selected nodes and large boards report honest downscale metadata")
    @MainActor
    func selectionSubsetAndDownscaleMetadata() async throws {
        let n1 = BoardNode(
            kind: .note(title: "选中便签", text: "只导出这一张", style: .paper, fontSize: 14),
            frame: BoardRect(x: 0, y: 0, width: 220, height: 140),
            zIndex: 1
        )
        let n2 = BoardNode(
            kind: .note(title: "未选便签", text: "远在天边", style: .warm, fontSize: 14),
            frame: BoardRect(x: 4200, y: 3800, width: 300, height: 200),
            zIndex: 2
        )
        let doc = MoodboardDocument(title: "巨幅画板", mode: .freeform, nodes: [n1, n2])
        let loader = ThumbnailImageLoader(engine: PlaceholderCharkleEngine())

        // Whole board at 3x exceeds 36M pixel cap -> must clamp and set wasDownscaled = true
        let wholeLayout = MoodboardExporter.computeLayout(
            document: doc,
            assetsByID: [:],
            options: MoodboardExportOptions(scale: 3.0)
        )
        #expect(wholeLayout.wasDownscaled)
        #expect(wholeLayout.pixelWidth <= Int(MoodboardExporter.maxBitmapSide))
        #expect(wholeLayout.pixelHeight <= Int(MoodboardExporter.maxBitmapSide))
        #expect(wholeLayout.pixelWidth * wholeLayout.pixelHeight <= Int(MoodboardExporter.maxBitmapPixels) + 100_000)

        // Selection-only export of n1 stays compact and full requested 2x scale
        let subsetResult = try #require(await MoodboardExporter.exportDataAsync(
            document: doc,
            selectedNodeIDs: [n1.id],
            assetsByID: [:],
            loader: loader,
            format: .png,
            options: MoodboardExportOptions(scale: 2.0, exportSelectionOnly: true)
        ))
        #expect(!subsetResult.wasDownscaled)
        #expect(subsetResult.pixelWidth < wholeLayout.pixelWidth)
    }

    @Test("Shell polish contracts: Moodboards Home hides right inspector, Generator has single accent CTA & zero bare .help(")
    func shellPolishContracts() throws {
        let mainWindow = try readSource("Sources/CharkleApp/Views/MainWindowView.swift")
        #expect(mainWindow.contains("coordinator.selectedDestination != .moodboardsHome"))
        #expect(mainWindow.contains("duration: 6.5"))
        #expect(mainWindow.contains("moodboardCardPreviewCollage"))

        let inspector = try readSource("Sources/CharkleApp/Views/InspectorView.swift")
        #expect(inspector.contains("moodboardSelectionCard(for: board)"))
        #expect(inspector.contains("moodboardLoadingInspectorPlaceholder"))

        let generator = try readSource("Sources/CharkleApp/Views/MoodboardGeneratorSheet.swift")
        #expect(!generator.contains(".help("))
        #expect(!generator.contains("Color.green"))
        #expect(!generator.contains("Color.orange"))
        #expect(generator.contains("resolvedSeedPickerAssets()"))
        #expect(generator.contains("重新补位"))
    }

    @Test("PDF export preserves transparent cutout alpha instead of turning transparent pixels black")
    @MainActor
    func pdfExportPreservesAlphaNoBlackBoxes() throws {
        // Create a 200x200 image with alpha=0 outer border and opaque red center square
        guard let ctx = CGContext(
            data: nil,
            width: 200,
            height: 200,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to allocate alpha context")
            return
        }
        ctx.clear(CGRect(x: 0, y: 0, width: 200, height: 200))
        ctx.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1.0))
        ctx.fill(CGRect(x: 70, y: 70, width: 60, height: 60))
        let cutoutCG = try #require(ctx.makeImage())

        let assetID = UUID()
        let asset = AssetRecord(id: assetID, title: "Cutout", fileName: "cutout.png", mediaKind: .image, pixelWidth: 200, pixelHeight: 200)
        let node = BoardNode(
            kind: .assetRef(assetID: assetID, crop: nil, weight: 1, autoplayLoop: false),
            frame: BoardRect(x: 100, y: 100, width: 200, height: 200),
            zIndex: 1
        )
        let doc = MoodboardDocument(title: "透明抠图 PDF", mode: .freeform, nodes: [node])
        let loader = ThumbnailImageLoader(engine: PlaceholderCharkleEngine())
        let opts = MoodboardExportOptions(scale: 1.0, includeAnnotations: false, includePaletteStrip: false, darkAppearance: false, background: .light)

        let pdfResult = try #require(MoodboardExporter.renderPDFData(
            document: doc,
            assetsByID: [assetID: asset],
            loader: loader,
            options: opts,
            resolveImage: { $0 == assetID ? cutoutCG : nil }
        ))
        let pdfDoc = try #require(PDFDocument(data: pdfResult.data))
        let page = try #require(pdfDoc.page(at: 0))
        let mediaBounds = page.bounds(for: .mediaBox)
        let thumb = page.thumbnail(of: mediaBounds.size, for: .mediaBox)
        let tiffData = try #require(thumb.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: tiffData))

        // Sample the top-left corner inside the image node rect (where alpha == 0 on the PNG):
        // in PDF light mode (#F5F5F6), it must blend to light gray (> 0.85), NEVER black (< 0.2)!
        let layout = MoodboardExporter.computeLayout(document: doc, assetsByID: [assetID: asset], options: opts)
        let sampleX = Int((layout.padding + 12).rounded())
        let sampleY = Int((layout.padding + layout.headerHeight + 12).rounded())
        let sampled = try #require(rep.colorAt(x: sampleX, y: sampleY)?.usingColorSpace(.deviceRGB))
        #expect(sampled.redComponent > 0.85)
        #expect(sampled.greenComponent > 0.85)
        #expect(sampled.blueComponent > 0.85)
    }

    @Test("MoodboardStore cancels empty note creation without ghost Undo and skips refinement overwrite on concurrent edit")
    @MainActor
    func storeCancelEmptyNoteAndRefinementRevisionGuard() async throws {
        let engine = PlaceholderCharkleEngine()
        let store = MoodboardStore(engine: engine)
        let blank = try #require(await store.createBlankBoard(title: "并发保护测试"))
        _ = await store.openBoard(id: blank.id)

        // 1. Create empty note then cancel it -> Undo stack stays clean
        var withNote = try #require(store.activeBoard)
        let note = BoardNode(kind: .note(title: "", text: "", style: .warm, fontSize: 14), frame: BoardRect(x: 100, y: 100, width: 240, height: 160), zIndex: 1)
        withNote.nodes.append(note)
        store.commitMutation(withNote, actionName: "新建便签")
        #expect(store.canUndo)

        let cleaned = BoardCommands.delete(withNote, ids: [note.id])
        store.cancelEmptyNodeCreation(cleaned, expectedActionName: "新建便签")
        #expect(store.activeBoard?.nodes.isEmpty == true)
        #expect(!store.canUndo)

        // 2. Concurrent canvas edit while AI refinement is in flight prevents silent overwrite
        let result = await store.refineActiveBoard(instruction: "重排") { req, _ in
            // Simulate user editing canvas while AI request is in flight
            await MainActor.run {
                if var live = store.activeBoard {
                    live.nodes.append(BoardNode(
                        kind: .note(title: "用户新便签", text: "不要覆盖我", style: .paper, fontSize: 14),
                        frame: BoardRect(x: 20, y: 20, width: 200, height: 120),
                        zIndex: 5
                    ))
                    store.commitMutation(live, actionName: "用户编辑")
                }
            }
            var aiDoc = req.existingBoard ?? blank
            aiDoc.nodes = [BoardNode(kind: .note(title: "AI 覆盖", text: "stale", style: .ink, fontSize: 14), frame: BoardRect(x: 0, y: 0, width: 180, height: 100), zIndex: 1)]
            return MoodboardProposal(
                draftDocument: aiDoc,
                primaryMatches: [],
                candidatePool: [],
                extractedPalette: [],
                usedCloudAI: false,
                curatedSummary: "stale"
            )
        }
        #expect(result == nil)
        #expect(store.lastError?.contains("跳过覆盖") == true)
        #expect(store.activeBoard?.nodes.count == 1)
        if case .note(let title, _, _, _) = store.activeBoard?.nodes.first?.kind {
            #expect(title == "用户新便签")
        } else {
            Issue.record("Expected user's concurrent note to survive intact")
        }
    }
}
