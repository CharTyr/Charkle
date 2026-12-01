import AVFoundation
import Foundation
import Testing
@testable import CharkleCore

@Suite("Video technical metadata parity")
struct VideoTechnicalMetadataTests {
    private let windowsJSON = Data(#"{"futureNull":null,"futureVideo":{"color":{"valid":true},"samples":[9007199254740993,1.25,"x",null],"unsigned":18446744073709551615},"isMarkdown":false,"videoMetadata":{"audioBitrateBps":128000,"audioChannels":2,"audioCodec":"AAC","audioSampleRate":48000,"bitDepth":10,"colorSpace":"HDR10 (BT.2020)","containerFormat":"MP4","durationSeconds":4.25,"fileSizeBytes":425000,"frameRate":29.97,"height":1920,"mimeType":"video/mp4","overallBitrateBps":800000,"qualityLabel":"1080P 高清","videoBitrateBps":652000,"videoCodec":"HEVC","videoProfile":"Main 10@L4.0","width":1080}}"#.utf8)

    @Test func windowsPayloadRoundTripsThroughSwiftAndSyncFields() throws {
        let decoded = try JSONDecoder().decode(AssetRichMetadata.self, from: windowsJSON)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        #expect(try encoder.encode(decoded) == windowsJSON)
        #expect(decoded.videoMetadata?.videoProfile == "Main 10@L4.0")
        #expect(decoded.extraFields["futureNull"] == .null)
        guard case .object(let fields) = decoded.extraFields["futureVideo"] else {
            Issue.record("Missing nested future fields")
            return
        }
        #expect(fields["samples"] == .array([.integer(9_007_199_254_740_993), .double(1.25), .string("x"), .null]))
        #expect(fields["unsigned"] == .unsignedInteger(UInt64.max))

        let original = AssetRecord(title: "Clip", fileName: "clip.mp4", mediaKind: .video)
        var changed = original
        changed.richMetadata = decoded
        let stamp = SyncStamp(time: 1, device: "windows")
        let incoming = try JSONDecoder().decode(SyncOperation.self, from: encoder.encode(
            SyncOperation(stamp: stamp, change: .asset(AssetChanges(changed, diff: original)))
        ))
        guard case .asset(let changes) = incoming.change else {
            Issue.record("Missing asset changes")
            return
        }
        var clocks = SyncClocks()
        let merged = try SyncFields.merge(changes.fields, into: original, excluding: AssetChanges.excluded,
                                         stamp: stamp, clocks: &clocks)
        #expect(merged.richMetadata == decoded)
        #expect(try encoder.encode(merged.richMetadata) == windowsJSON)
    }

    @Test func legacyAndUnknownOnlyPayloads() throws {
        let old = try JSONDecoder().decode(AssetRichMetadata.self, from: Data(#"{"textExcerpt":"legacy"}"#.utf8))
        #expect(old.textExcerpt == "legacy")
        #expect(old.videoMetadata == nil)
        #expect(old.extraFields.isEmpty)
        var future = try JSONDecoder().decode(AssetRichMetadata.self, from: Data(#"{"unknown":[false,{}]}"#.utf8))
        #expect(future.extraFields == ["unknown": .array([.bool(false), .object([:])])])
        future.videoMetadata = VideoTechnicalMetadata(width: 720)
        future.textExcerpt = "edited"
        future.extraFields["videoMetadata"] = .null
        #expect(future.extraFields["videoMetadata"] == nil)
        #expect(future.videoMetadata?.width == 720)
        #expect(future.extraFields["unknown"] != nil)
    }

    @Test func originalRefreshPreservesUserAndUnknownFields() throws {
        let group = UUID()
        var current = try JSONDecoder().decode(AssetRichMetadata.self, from: windowsJSON)
        current.versionStack = AssetVersionStackMetadata(groupID: group)
        current.videoClipAnnotations = [VideoClipAnnotation(startSeconds: 1, endSeconds: 2, title: "Keep")]
        let missing = DriveSyncEngine.mergeRefreshedRichMetadata(incoming: AssetRichMetadata(), into: current)
        #expect(missing == current)
        let replacement = VideoTechnicalMetadata(videoCodec: "H.264")
        let refreshed = DriveSyncEngine.mergeRefreshedRichMetadata(
            incoming: AssetRichMetadata(videoMetadata: replacement), into: current
        )
        #expect(refreshed.videoMetadata == replacement)
        #expect(refreshed.versionStack?.groupID == group)
        #expect(refreshed.videoClipAnnotations == current.videoClipAnnotations)
        #expect(refreshed.extraFields == current.extraFields)
    }

    @Test func sanitizesInvalidValuesAndDerivesBitrate() throws {
        let cleaned = VideoTechnicalMetadata(
            containerFormat: "  MP4 ", mimeType: "\n", width: -1, height: Int(UInt32.max) + 1,
            durationSeconds: 2.5, fileSizeBytes: 1_000, overallBitrateBps: -1, videoCodec: " HEVC\n",
            videoProfile: " ", videoBitrateBps: 0, frameRate: .infinity, bitDepth: 33,
            colorSpace: " BT.709", audioCodec: "\t", audioBitrateBps: 0, audioSampleRate: -8,
            audioChannels: 256, qualityLabel: " "
        ).sanitized()
        #expect(cleaned == VideoTechnicalMetadata(
            containerFormat: "MP4", durationSeconds: 2.5, fileSizeBytes: 1_000,
            overallBitrateBps: 3_200, videoCodec: "HEVC", colorSpace: "BT.709"
        ))
        #expect(VideoTechnicalMetadata(width: 0, durationSeconds: .nan, bitDepth: 0).sanitized().isEmpty)
        #expect(VideoTechnicalMetadata(durationSeconds: 0.2, fileSizeBytes: 1000).sanitized().overallBitrateBps == nil)
        #expect(VideoTechnicalMetadata(durationSeconds: 1, fileSizeBytes: 100).sanitized().overallBitrateBps == nil)
        let oversized = Data(#"{"fileSizeBytes":18446744073709551615,"width":4294967296,"audioChannels":288,"videoCodec":"HEVC"}"#.utf8)
        let decoded = try JSONDecoder().decode(VideoTechnicalMetadata.self, from: oversized).sanitized()
        #expect(decoded == VideoTechnicalMetadata(videoCodec: "HEVC"))
    }

    @Test(arguments: ["mp4", "mov"])
    func avFoundationReadsRotatedMovie(fileExtension: String) async throws {
        let root = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try await writeVideo(in: root, fileExtension: fileExtension)
        let metadata = try #require(await VideoTechnicalMetadataExtractor.extract(from: file))
        #expect(metadata.containerFormat == fileExtension.uppercased())
        #expect(metadata.mimeType == (fileExtension == "mp4" ? "video/mp4" : "video/quicktime"))
        #expect(metadata.width == 64)
        #expect(metadata.height == 96)
        #expect(metadata.durationSeconds.map { abs($0 - 0.5) < 0.05 } == true)
        #expect(metadata.fileSizeBytes == (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init))
        #expect(metadata.overallBitrateBps.map { $0 > 0 } == true)
        #expect(metadata.videoBitrateBps.map { $0 > 0 } == true)
        #expect(metadata.videoCodec == "H.264")
        #expect(metadata.videoProfile?.hasPrefix("Main@L") == true)
        #expect(metadata.bitDepth == 8)
        #expect(metadata.colorSpace == "BT.709")
        #expect(metadata.frameRate == 24)
        #expect(metadata.audioCodec == "AAC")
        #expect(metadata.audioChannels == 2)
        #expect(metadata.audioSampleRate == 48_000)
        #expect(metadata.audioBitrateBps.map { $0 > 0 } == true)
        #expect(metadata.qualityLabel == "64P 流畅")
        #expect(VideoTechnicalMetadataExtractor.qualityLabel(shortEdge: 1000, frameRate: 59.94) == "1080P 高清 60帧")
    }

    @Test func ingestRecordsMetadataAndAllowsUnreadableVideo() async throws {
        let root = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try BackendFixture.makeEngine(root)
        let good = try await writeVideo(in: root)
        let bad = root.appending(path: "damaged.mp4")
        try Data("invalid MP4".utf8).write(to: bad)
        #expect(await VideoTechnicalMetadataExtractor.extract(from: bad) == nil)
        let assets = try await engine.ingest([.fileURL(good), .fileURL(bad)], targetFolderID: nil, targetBoardID: nil)
        #expect(assets.count == 2)
        let imported = try #require(assets.first { $0.fileName == good.lastPathComponent })
        #expect(imported.richMetadata?.videoMetadata?.videoCodec == "H.264")
        #expect(imported.pixelWidth == 64)
        #expect(imported.pixelHeight == 96)
        let unreadable = try #require(assets.first { $0.fileName == bad.lastPathComponent })
        #expect(unreadable.mediaKind == .video)
        #expect(unreadable.richMetadata?.videoMetadata == nil)
        #expect(engine.cachedOriginalURL(for: unreadable) != nil)
    }

    @Test func bindAndReleasePreserveBookmarkCoverAndUnknownFields() async throws {
        let root = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try BackendFixture.makeEngine(root)
        let bookmark = AssetRecord(
            title: "Bookmark", fileName: "clip.url", mediaKind: .webBookmark, mimeType: "text/uri-list",
            sourceURL: "https://example.com/clip", notes: "My notes",
            richMetadata: AssetRichMetadata(extraFields: ["future": .string("keep")])
        )
        try await engine.database.transaction { _ = try $0.saveAssetLocally(bookmark) }
        let cover = try await engine.updateAssetCoverImage(id: bookmark.id, imageData: BackendFixture.artwork("#123455"))
        let video = try await writeVideo(in: root)
        let bound = try await engine.attachVideoFileToBookmark(assetID: bookmark.id, fileURL: video)
        #expect(bound.richMetadata?.videoMetadata?.width == 64)
        #expect(bound.richMetadata?.videoMetadata?.height == 96)
        #expect(bound.pixelWidth == cover.pixelWidth)
        #expect(bound.pixelHeight == cover.pixelHeight)
        #expect(bound.richMetadata?.extraFields["future"] == .string("keep"))
        let report = try await engine.releaseBookmarkLocalVideos(assetIDs: [bookmark.id])
        #expect(report.releasedAssetIDs == [bookmark.id])
        let released = try #require(try await engine.fetchAsset(id: bookmark.id))
        #expect(released.richMetadata?.videoMetadata == nil)
        #expect(released.richMetadata?.extraFields["future"] == .string("keep"))
        #expect(released.notes == "My notes")
        #expect(released.pixelWidth == cover.pixelWidth)
        #expect(released.pixelHeight == cover.pixelHeight)
    }

    @Test func rebindingAnUnreadableOriginalClearsStaleSpecifications() async throws {
        let root = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try BackendFixture.makeEngine(root)
        let bookmark = AssetRecord(
            title: "Bookmark", fileName: "clip.url", mediaKind: .webBookmark, mimeType: "text/uri-list",
            sourceURL: "https://example.com/clip"
        )
        try await engine.database.transaction { _ = try $0.saveAssetLocally(bookmark) }
        let good = try await writeVideo(in: root)
        let bound = try await engine.attachVideoFileToBookmark(assetID: bookmark.id, fileURL: good)
        #expect(bound.richMetadata?.videoMetadata?.videoCodec == "H.264")

        let damaged = root.appending(path: "damaged.mp4")
        try Data("not a movie".utf8).write(to: damaged)
        let rebound = try await engine.attachVideoFileToBookmark(assetID: bookmark.id, fileURL: damaged)
        #expect(rebound.contentHash != bound.contentHash)
        #expect(rebound.richMetadata?.videoMetadata == nil)
    }

    @Test func originalURLReturnsWithoutPersistingASpecProbe() async throws {
        let root = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try BackendFixture.makeEngine(root)
        let video = try await writeVideo(in: root)
        let legacy = AssetRecord(
            title: "Legacy", fileName: "original.mp4", mediaKind: .video, mimeType: "video/mp4",
            isLocalOriginalCached: true
        )
        let media = await engine.media
        _ = try media.installOriginal(video, for: legacy)
        try await engine.database.transaction { try $0.put(legacy) }

        _ = try await engine.originalURL(for: legacy.id)
        #expect(try await engine.database.asset(id: legacy.id)?.richMetadata?.videoMetadata == nil)
        #expect(try await engine.fetchAsset(id: legacy.id)?.richMetadata?.videoMetadata?.videoCodec == "H.264")
    }

    @Test func localBackfillWritesOneOperationAndPreservesExistingSpecifications() async throws {
        let root = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try BackendFixture.makeEngine(root)
        let video = try await writeVideo(in: root)
        let old = AssetRecord(
            title: "Legacy", fileName: "original.mp4", mediaKind: .video, mimeType: "video/mp4",
            isLocalOriginalCached: true, richMetadata: AssetRichMetadata(extraFields: ["future": .bool(true)])
        )
        let known = AssetRecord(
            title: "Known", fileName: "known.mp4", mediaKind: .video, mimeType: "video/mp4",
            isLocalOriginalCached: true, richMetadata: AssetRichMetadata(videoMetadata: VideoTechnicalMetadata(videoCodec: "HEVC"))
        )
        let media = await engine.media
        for asset in [old, known] { _ = try media.installOriginal(video, for: asset) }
        try await engine.database.transaction { store in
            try store.put(old)
            try store.put(known)
        }

        async let selected = engine.fetchAsset(id: old.id)
        async let opened: Void = engine.markAssetOpened(id: old.id)
        _ = try await (selected, opened)
        let filled = try #require(try await engine.database.asset(id: old.id))
        #expect(filled.richMetadata?.videoMetadata?.videoCodec == "H.264")
        #expect(filled.richMetadata?.extraFields["future"] == .bool(true))
        #expect(try await engine.fetchAsset(id: known.id)?.richMetadata?.videoMetadata?.videoCodec == "HEVC")
        _ = try await engine.fetchAsset(id: old.id)
        let ops = try await engine.database.pendingOps(as: SyncOperation.self, limit: 10)
        let operation = try #require(ops.first?.1)
        #expect(ops.count == 1)
        #expect(operation.projectLocation == false)
        guard case .asset(let delta) = operation.change else {
            Issue.record("Expected an asset sync operation")
            return
        }
        #expect(Set(delta.fields.keys) == ["richMetadata"])
    }

    private func writeVideo(in root: URL, fileExtension: String = "mp4") async throws -> URL {
        let url = root.appending(path: "fixture.\(fileExtension)")
        let writer = try AVAssetWriter(outputURL: url, fileType: fileExtension == "mp4" ? .mp4 : .mov)
        let width = 96
        let height = 64
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ])
        input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ])
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 2,
            AVSampleRateKey: 48_000,
            AVEncoderBitRateKey: 96_000
        ])
        try #require(writer.canAdd(input))
        writer.add(input)
        try #require(writer.canAdd(audio))
        writer.add(audio)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let pool = try #require(adaptor.pixelBufferPool)
        var buffer: CVPixelBuffer?
        try #require(CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess)
        let frame = try #require(buffer)
        CVPixelBufferLockBaseAddress(frame, [])
        if let address = CVPixelBufferGetBaseAddress(frame) {
            memset(address, 0x80, CVPixelBufferGetBytesPerRow(frame) * height)
        }
        CVPixelBufferUnlockBaseAddress(frame, [])

        for index in 0..<12 {
            for _ in 0..<100 where !input.isReadyForMoreMediaData || !audio.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(input.isReadyForMoreMediaData && audio.isReadyForMoreMediaData)
            let time = CMTime(value: Int64(index), timescale: 24)
            try #require(adaptor.append(frame, withPresentationTime: time))
            try #require(audio.append(silentAudio(at: time)))
        }
        input.markAsFinished()
        audio.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 12, timescale: 24))
        await writer.finishWriting()
        try #require(writer.status == .completed)
        return url
    }

    private func silentAudio(at timestamp: CMTime) throws -> CMSampleBuffer {
        var frameSize = 4
        let sampleCount = 2_000
        let byteCount = sampleCount * frameSize
        var format = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(frameSize), mFramesPerPacket: 1, mBytesPerFrame: UInt32(frameSize),
            mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0
        )
        var formatDescription: CMAudioFormatDescription?
        try #require(CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &format, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &formatDescription
        ) == noErr)
        var data: CMBlockBuffer?
        try #require(CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: byteCount,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &data
        ) == noErr)
        let block = try #require(data)
        try #require(CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount) == noErr)
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 48_000), presentationTimeStamp: timestamp, decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        try #require(CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: formatDescription,
            sampleCount: sampleCount, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &frameSize, sampleBufferOut: &sample
        ) == noErr)
        return try #require(sample)
    }
}
