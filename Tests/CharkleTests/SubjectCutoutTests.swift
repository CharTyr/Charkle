import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CharkleCore

@Suite(.serialized)
struct SubjectCutoutTests {
    @Test(arguments: ["jpg", "png", "heic", "webp"])
    func supportsRasterImages(extension ext: String) {
        #expect(AssetRecord(title: "Raster", fileName: "raster.\(ext)").supportsSubjectCutout)
    }

    @Test(arguments: [
        AssetRecord(title: "Vector", fileName: "vector.SVG"),
        AssetRecord(title: "Icon", fileName: "icon.ico"),
        AssetRecord(title: "GIF", fileName: "frame.gif", mediaKind: .animatedImage),
        AssetRecord(title: "Video", fileName: "clip.mp4", mediaKind: .video),
        AssetRecord(title: "Document", fileName: "document.pdf", mediaKind: .document),
        AssetRecord(title: "Bookmark", fileName: "link.webloc", mediaKind: .webBookmark),
        AssetRecord(title: "Trash", fileName: "photo.jpg", isTrashed: true)
    ])
    func excludesUnsupportedAssets(asset: AssetRecord) {
        #expect(!asset.supportsSubjectCutout)
    }

    @Test func displayP3AndStraightAlphaSurvivePNGEncoding() async throws {
        let input = try Self.mug()
        let image = try await SubjectCutoutEngine.extract(from: input, mode: .standaloneFullCanvas)
        let decoded = try Self.decode(image.pngData)
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        #expect(decoded.image.colorSpace?.name == CGColorSpace.displayP3)
        #expect(MediaArtwork.hasTransparency(decoded.image))
        let originalPixels = try Self.rgba(try Self.decode(input).image, space: p3)
        let cutoutPixels = try Self.rgba(decoded.image, space: p3)
        #expect(cutoutPixels[3] == 0)

        // Compare identical image coordinates. Unpremultiplying the output restores the
        // input color even where Vision has assigned a fractional foreground alpha.
        var edgeColorErrors: [Double] = []
        for offset in stride(from: 0, to: cutoutPixels.count, by: 4) {
            let alpha = cutoutPixels[offset + 3]
            guard (64...191).contains(alpha), originalPixels[offset] >= 180,
                  originalPixels[offset + 1] < 100 else { continue }
            for channel in 0..<3 {
                let straight = Double(cutoutPixels[offset + channel]) * 255 / Double(alpha)
                edgeColorErrors.append(abs(straight - Double(originalPixels[offset + channel])))
            }
        }
        try #require(edgeColorErrors.count > 30)
        edgeColorErrors.sort()
        #expect(edgeColorErrors[edgeColorErrors.count * 9 / 10] < 8)
    }

    @Test func exifRightRotatesPixelsAndClearsOrientationTag() async throws {
        let input = try Self.mug(orientation: .right)
        let raw = try Self.decode(input)
        #expect(raw.image.width == 300 && raw.image.height == 160)
        #expect(raw.orientation == 6)
        let output = try await SubjectCutoutEngine.extract(from: input, mode: .standaloneFullCanvas)
        let decoded = try Self.decode(output.pngData)
        #expect(output.pixelWidth == 160 && output.pixelHeight == 300)
        #expect(decoded.image.width == 160 && decoded.image.height == 300)
        #expect(decoded.orientation ?? 1 == 1)

        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let pixels = try Self.rgba(decoded.image, space: p3)
        let foreground = stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0 + 3] > 192 }
        try #require(!foreground.isEmpty)
        let upperLeft = foreground.count { byteIndex in
            let index = byteIndex / 4
            return index % 160 < 80 && index / 160 < 150
        }
        #expect(Double(upperLeft) / Double(foreground.count) > 0.8)
    }

    @Test(arguments: [0.5, 1.0])
    func solidImageLeavesLibraryUnchanged(gray: CGFloat) async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let context = try #require(MediaArtwork.context(width: 320, height: 240))
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        let solid = try #require(context.makeImage())
        let source = try await fixture.install(try #require(MediaArtwork.encode(solid, type: .png)), named: "solid.png")
        let before = try fixture.libraryPaths()
        let beforeOps = try await fixture.operationCount()
        await #expect(throws: SubjectCutoutError.noSubjectDetected) {
            try await fixture.engine.extractSubjectCutout(assetID: source.id, mode: .standaloneTrimmed)
        }
        #expect(try await fixture.engine.fetchAssets(matching: FilterCriteria()).map(\.id) == [source.id])
        #expect(try await fixture.operationCount() == beforeOps)
        #expect(try fixture.libraryPaths() == before)
    }

    @Test func unsupportedAndMissingOriginalNeverUseThumbnail() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        await #expect(throws: SubjectCutoutError.unsupportedAsset) {
            try await fixture.engine.extractSubjectCutout(assetID: UUID(), mode: .standaloneTrimmed)
        }
        let source = try await fixture.install(Self.mug())
        let original = try #require(fixture.media.cachedOriginal(for: source))
        try fixture.media.removeOriginalEntry(at: original)
        #expect(fixture.media.thumbnailURL(for: source.id, tier: .grid520) != nil)
        let before = try fixture.libraryPaths()
        await #expect {
            try await fixture.engine.extractSubjectCutout(assetID: source.id, mode: .standaloneTrimmed)
        } throws: { error in
            if case SubjectCutoutError.sourceUnavailable = error { return true }
            return false
        }
        #expect(try fixture.libraryPaths() == before)
    }

    @Test func standaloneTrimmedWritesDerivedFilesAndInheritsMetadata() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let folder = try await fixture.engine.createFolder(name: "References", parentID: nil)
        let source = try await fixture.install(Self.mug(), folderID: folder.id) { asset in
            asset.title = "Red Mug（主体）"
            asset.tags = ["ceramic", "props"]
            asset.rating = 4
            asset.notes = "Matte glaze"
            asset.sourceURL = "https://example.com/objects/mug"
            asset.sourceDomain = "example.com"
            asset.pinnedOffline = true
            asset.richMetadata = AssetRichMetadata(
                photoExif: PhotoExifMetadata(cameraMake: "Test Camera", latitude: 31, longitude: 121, altitudeMeters: 12),
                aiGeneration: AIGenerationMetadata(prompt: "A red ceramic mug")
            )
        }
        let output = try await fixture.engine.extractSubjectCutout(assetID: source.id, mode: .standaloneTrimmed)
        let created = try #require(output.createdAsset)
        #expect(created.id != source.id)
        #expect(created.title == "Red Mug（主体）" && created.fileName == "mug（主体）.png")
        #expect(created.folderID == folder.id)
        #expect(created.tags == source.tags && created.rating == source.rating && created.notes == source.notes)
        #expect(created.sourceURL == source.sourceURL && created.sourceDomain == source.sourceDomain)
        #expect(created.richMetadata?.aiGeneration == source.richMetadata?.aiGeneration)
        #expect(created.richMetadata?.photoExif == PhotoExifMetadata(cameraMake: "Test Camera"))
        #expect(created.linkedOriginalPath == nil && created.driveFileID == nil && !created.pinnedOffline)
        #expect(created.versionStack == nil && output.versionNumber == nil && output.pngData == nil)
        #expect(output.pixelWidth < source.pixelWidth && output.pixelHeight < source.pixelHeight)
        #expect(created.pixelWidth == output.pixelWidth && created.pixelHeight == output.pixelHeight)
        let primary = try #require(created.dominantColors.first)
        #expect(primary.hex.uppercased() != "#FFFFFF")
        let rgb = UInt32(primary.hex.dropFirst(), radix: 16) ?? 0
        #expect((rgb >> 16) > 150 && ((rgb >> 8) & 255) < 110)
        #expect(fixture.media.thumbnailURL(for: created.id, tier: .grid520)?.pathExtension == "jpg")
        #expect(fixture.media.alphaThumbnailURL(for: created.id, tier: .grid520)?.pathExtension == "png")
        let original = try #require(fixture.media.storedOriginal(for: created))
        #expect(original.deletingLastPathComponent().lastPathComponent == created.id.uuidString)
        #expect(original.lastPathComponent == created.fileName)
        let vector = try #require(try await fixture.database.vector(for: created.id))
        #expect(vector.featurePrint?.isEmpty == false)
        #expect(created.updatedHLC > source.updatedHLC)
        let ops = try await fixture.database.pendingOps(as: SyncOperation.self, limit: 50)
        #expect(ops.contains { _, op in
            if case .asset(let change) = op.change { return change.id == created.id && change.touchesContent }
            return false
        })
        #expect(try fixture.stagingContents().isEmpty)
    }

    @Test func fullCanvasKeepsDimensionsAndIsExcludedFromVisualDeduplication() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let source = try await fixture.install(Self.mug())
        let output = try await fixture.engine.extractSubjectCutout(assetID: source.id, mode: .standaloneFullCanvas)
        let created = try #require(output.createdAsset)
        #expect(created.pixelWidth == source.pixelWidth && created.pixelHeight == source.pixelHeight)
        #expect(try #require(created.dominantColors.first).hex.uppercased() != "#FFFFFF")
        let sidecar = try #require(fixture.media.alphaThumbnailURL(for: created.id, tier: .grid520))

        let report = try await fixture.engine.scanDuplicateImages(sensitivity: .relaxed)
        #expect(report.scannedAssetCount == 2)
        #expect(!report.groups.contains { $0.matchKind == .nearIdentical && Set($0.candidates.map(\.id)) == [source.id, created.id] })

        try FileManager.default.removeItem(at: sidecar)
        let legacyReport = try await fixture.engine.scanDuplicateImages(sensitivity: .relaxed)
        #expect(fixture.media.alphaThumbnailURL(for: created.id, tier: .grid520) != nil)
        #expect(legacyReport.groups.isEmpty)

        // Use the very same flattened fingerprint to make the transparency flag decisive.
        let grid = try #require(fixture.media.thumbnailURL(for: source.id, tier: .grid520))
        let fingerprint = try #require(SmartDeduplicator.computeFingerprint(from: grid))
        let original = SmartDeduplicator.IndexedMediaAsset(asset: source, fingerprint: fingerprint)
        let unmarked = SmartDeduplicator.IndexedMediaAsset(asset: created, fingerprint: fingerprint)
        let transparent = SmartDeduplicator.IndexedMediaAsset(asset: created, fingerprint: fingerprint, hasTransparency: true)
        #expect(SmartDeduplicator.clusterDuplicates(items: [original, unmarked], sensitivity: .strict,
                                                    boardReferencedAssetIDs: []).first?.matchKind == .nearIdentical)
        #expect(SmartDeduplicator.clusterDuplicates(items: [original, transparent], sensitivity: .strict,
                                                    boardReferencedAssetIDs: []).isEmpty)
    }

    @Test(arguments: [false, true])
    func pasteboardReturnsPNGWithoutWritingLibrary(remoteOnly: Bool) async throws {
        let transport = InMemoryDriveTransport()
        let fixture = try Fixture(transport: transport)
        defer { fixture.remove() }
        let png = try Self.mug()
        let remote = if remoteOnly {
            try await transport.uploadData(png, name: "mug.png", mimeType: "image/png", parentID: "root", existingFileID: nil).id
        } else {
            Optional<String>.none
        }
        if remoteOnly { try await fixture.engine.saveSyncConfig(BackendFixture.syncConfig()) }
        let source = try await fixture.install(png) {
            $0.driveFileID = remote
            $0.isLocalOriginalCached = !remoteOnly
        }
        if remoteOnly {
            let original = try #require(fixture.media.cachedOriginal(for: source))
            try fixture.media.removeOriginalEntry(at: original)
            #expect(fixture.media.cachedOriginal(for: source) == nil)
        }
        let before = try fixture.libraryPaths()
        let beforeOps = try await fixture.operationCount()
        let output = try await fixture.engine.extractSubjectCutout(assetID: source.id, mode: .copyToPasteboard)
        let decoded = try Self.decode(try #require(output.pngData))
        #expect(MediaArtwork.hasTransparency(decoded.image))
        #expect(decoded.image.width == output.pixelWidth && decoded.image.height == output.pixelHeight)
        #expect(output.createdAsset == nil && output.versionNumber == nil && !output.keptPinnedPrimary)
        #expect(try await fixture.engine.fetchAssets(matching: FilterCriteria()) == [source])
        #expect(try await fixture.operationCount() == beforeOps)
        #expect(try fixture.libraryPaths() == before)
    }

    @Test func linkedSourceStaysReadOnlyAndPinnedVersionRemainsPrimary() async throws {
        let transport = InMemoryDriveTransport()
        let fixture = try Fixture(transport: transport)
        defer { fixture.remove() }
        try await fixture.engine.saveSyncConfig(BackendFixture.syncConfig())
        let directory = fixture.root.appending(path: "ExternalCutoutOriginals")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let external = directory.appending(path: "red-mug.png")
        let bytes = try Self.mug()
        try bytes.write(to: external)
        let attributes = try FileManager.default.attributesOfItem(atPath: external.path)
        let source = try #require(try await fixture.engine.ingest([.linkedFileURL(external)], targetFolderID: nil, targetBoardID: nil).first)
        #expect(source.isLinkedOriginal)
        _ = try await fixture.engine.manageVersionStack(.create(assetIDs: [source.id], primaryAssetID: source.id))
        let pinned = try #require(try await fixture.engine.fetchAsset(id: source.id))
        #expect(pinned.versionStack?.isPinnedPrimary == true)

        let standalone = try await fixture.engine.extractSubjectCutout(assetID: source.id, mode: .standaloneTrimmed)
        let standaloneAsset = try #require(standalone.createdAsset)
        #expect(standaloneAsset.linkedOriginalPath == nil && standaloneAsset.versionStack == nil)
        #expect(try Data(contentsOf: external) == bytes)
        #expect(try FileManager.default.attributesOfItem(atPath: external.path)[.modificationDate] as? Date == attributes[.modificationDate] as? Date)

        let output = try await fixture.engine.extractSubjectCutout(assetID: source.id, mode: .newVersion)
        let version = try #require(output.createdAsset)
        #expect(version.pixelWidth == source.pixelWidth && version.pixelHeight == source.pixelHeight)
        #expect(version.versionGroupID == pinned.versionGroupID && version.versionStack?.parentAssetID == source.id)
        #expect(version.versionStack?.changeNote == "去除背景" && output.versionNumber == 2)
        #expect(version.linkedOriginalPath == nil && output.keptPinnedPrimary)
        let currentSource = try #require(try await fixture.engine.fetchAsset(id: source.id))
        #expect(AssetVersionStackMetadata.resolvePrimaryAsset(in: [currentSource, version])?.id == source.id)
        #expect(try Data(contentsOf: external) == bytes)
        #expect(try FileManager.default.attributesOfItem(atPath: external.path)[.modificationDate] as? Date == attributes[.modificationDate] as? Date)

        _ = try await fixture.engine.syncNow()
        let root = try await transport.findOrCreateFolder(named: "Charkle", parentID: "root")
        let metadata = try await transport.findOrCreateFolder(named: ".charkle", parentID: root.id)
        let opsDir = try await transport.findOrCreateFolder(named: "ops", parentID: metadata.id)
        let files = try await transport.listFiles(inFolderID: opsDir.id)
        try #require(!files.isEmpty)
        struct LogLine: Decodable { let operation: SyncOperation }
        var exportedAssets = Set<UUID>()
        for file in files {
            let data = try await transport.downloadData(fileID: file.id)
            let raw = String(decoding: data, as: UTF8.self)
            #expect(!raw.contains("linkedOriginalPath") && !raw.contains(directory.lastPathComponent))
            for line in raw.split(separator: "\n") {
                let op = try JSONDecoder().decode(LogLine.self, from: Data(line.utf8)).operation
                if case .asset(let change) = op.change {
                    exportedAssets.insert(change.id)
                    #expect(!change.fields.values.contains { String(decoding: $0, as: UTF8.self).contains(directory.lastPathComponent) })
                }
            }
        }
        #expect(exportedAssets.isSuperset(of: [source.id, standaloneAsset.id, version.id]))
    }

    @Test func simultaneousCutoutsAppendDistinctVersions() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let engine = fixture.engine
        let source = try await fixture.install(Self.mug())
        async let first = engine.extractSubjectCutout(assetID: source.id, mode: .newVersion)
        async let second = engine.extractSubjectCutout(assetID: source.id, mode: .newVersion)
        let outputs = try await [first, second]
        let currentSource = try #require(try await engine.fetchAsset(id: source.id))
        let group = try #require(currentSource.versionGroupID)
        #expect(Set(outputs.compactMap(\.versionNumber)) == [2, 3])
        #expect(outputs.allSatisfy { $0.createdAsset?.versionGroupID == group && !$0.keptPinnedPrimary })
        let members = try await engine.fetchAssets(matching: FilterCriteria())
        #expect(members.count == 3 && members.allSatisfy { $0.versionGroupID == group })
        #expect(try fixture.stagingContents().isEmpty)
    }

    private struct Fixture {
        let root: URL
        let database: LibraryDatabase
        let media: MediaPipeline
        let engine: LiveCharkleEngine

        init(transport: (any DriveTransport)? = nil) throws {
            root = try BackendFixture.directory()
            database = try LibraryDatabase()
            media = try MediaPipeline(directory: root.appending(path: "LibraryData"))
            engine = LiveCharkleEngine(database: database, media: media, transport: transport)
        }

        func install(
            _ data: Data, named name: String = "mug.png", folderID: UUID? = nil,
            update: (inout AssetRecord) -> Void = { _ in }
        ) async throws -> AssetRecord {
            var asset = try await media.ingest(.imageData(data, suggestedName: name, sourceURL: nil), folderID: folderID).asset
            update(&asset)
            let record = asset
            return try await database.transaction { try $0.saveAssetLocally(record) }
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }

        func libraryPaths() throws -> [String] {
            try FileManager.default.subpathsOfDirectory(atPath: media.directory.path).sorted()
        }

        func stagingContents() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: media.staging.path)
        }

        func operationCount() async throws -> Int {
            try await database.pendingOps(as: SyncOperation.self, limit: 100).count
        }
    }

    /// Draw an isolated, shaded ceramic mug against a white studio background.
    private static func mug(orientation: CGImagePropertyOrientation = .up) throws -> Data {
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let rotated = orientation == .right
        let context = try #require(CGContext(data: nil, width: rotated ? 300 : 500, height: rotated ? 160 : 400,
                                             bitsPerComponent: 8, bytesPerRow: 0, space: p3,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        if rotated {
            context.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 300, ty: 0))
        }
        func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
            CGColor(colorSpace: p3, components: [r, g, b, 1]) ?? CGColor(gray: 1, alpha: 1)
        }
        context.setFillColor(color(1, 1, 1))
        context.fill(CGRect(x: 0, y: 0, width: rotated ? 160 : 500, height: rotated ? 300 : 400))
        context.translateBy(x: rotated ? 13 : 142, y: rotated ? 169 : 111)
        let scale = rotated ? 0.39 : 1.0
        context.scaleBy(x: scale, y: scale)

        let handle = CGRect(x: 132, y: 58, width: 79, height: 98)
        context.setStrokeColor(color(0.75, 0.04, 0.10))
        context.setLineWidth(20)
        context.strokeEllipse(in: handle)
        context.setStrokeColor(color(0.94, 0.15, 0.17))
        context.setLineWidth(5)
        context.strokeEllipse(in: handle.insetBy(dx: 4, dy: 4))

        let silhouette = CGMutablePath()
        silhouette.move(to: CGPoint(x: 6, y: 168))
        silhouette.addLine(to: CGPoint(x: 19, y: 21))
        silhouette.addQuadCurve(to: CGPoint(x: 159, y: 21), control: CGPoint(x: 89, y: -11))
        silhouette.addLine(to: CGPoint(x: 172, y: 168))
        silhouette.closeSubpath()
        context.saveGState()
        context.addPath(silhouette)
        context.clip()
        let stops = [color(0.68, 0.04, 0.09), color(1, 0.12, 0.14), color(0.87, 0.03, 0.10)]
        let shading = try #require(CGGradient(colorsSpace: p3, colors: stops as CFArray, locations: [0, 0.35, 1]))
        context.drawLinearGradient(shading, start: CGPoint(x: 0, y: 80), end: CGPoint(x: 180, y: 80), options: [])
        context.restoreGState()
        context.setFillColor(color(0.98, 0.28, 0.28))
        context.fillEllipse(in: CGRect(x: 6, y: 146, width: 166, height: 48))
        context.setFillColor(color(0.62, 0.06, 0.10))
        context.fillEllipse(in: CGRect(x: 13, y: 153, width: 152, height: 33))
        context.setFillColor(color(0.82, 0.13, 0.15))
        context.fillEllipse(in: CGRect(x: 22, y: 153, width: 134, height: 20))

        let image = try #require(context.makeImage())
        if !rotated { return try #require(MediaArtwork.encode(image, type: .png)) }
        let data = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, [
            kCGImagePropertyOrientation: orientation.rawValue,
            kCGImageDestinationLossyCompressionQuality: 1
        ] as CFDictionary)
        try #require(CGImageDestinationFinalize(writer))
        return data as Data
    }

    private static func decode(_ data: Data) throws -> (image: CGImage, orientation: Int?) {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return (image, (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue)
    }

    private static func rgba(_ image: CGImage, space: CGColorSpace) throws -> [UInt8] {
        let stride = image.width * 4
        var bytes = [UInt8](repeating: 0, count: stride * image.height)
        try bytes.withUnsafeMutableBytes { raw in
            let context = try #require(CGContext(data: raw.baseAddress, width: image.width, height: image.height,
                                                 bitsPerComponent: 8, bytesPerRow: stride, space: space,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }
}
