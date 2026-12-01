@testable import CharkleCore
import Foundation
import Testing

@Suite("Video spec inspector card: Windows-identical formatting & section contract")
struct VideoSpecInspectorTests {

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // CharkleTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    @Test("Bitrate, frame rate and audio summaries match the Windows inspector helpers")
    func formatterParityWithWindows() {
        #expect(VideoSpecFormatter.bitrate(nil) == nil)
        #expect(VideoSpecFormatter.bitrate(0) == nil)
        #expect(VideoSpecFormatter.bitrate(400) == nil)
        #expect(VideoSpecFormatter.bitrate(128_000) == "128 kbps")
        #expect(VideoSpecFormatter.bitrate(8_500_000) == "8.50 Mbps")
        #expect(VideoSpecFormatter.bitrate(12_340_000) == "12.3 Mbps")
        #expect(VideoSpecFormatter.bitrate(150_000_000) == "150 Mbps")

        #expect(VideoSpecFormatter.frameRate(30) == "30 fps")
        #expect(VideoSpecFormatter.frameRate(29.999) == "30 fps")
        #expect(VideoSpecFormatter.frameRate(23.976) == "23.98 fps")
        #expect(VideoSpecFormatter.frameRate(59.9) == "59.9 fps")
        #expect(VideoSpecFormatter.frameRate(0) == nil)
        #expect(VideoSpecFormatter.frameRate(2_000) == nil)

        let audio = VideoTechnicalMetadata(audioCodec: "AAC", audioBitrateBps: 128_000, audioSampleRate: 44_100, audioChannels: 2)
        #expect(VideoSpecFormatter.audioSummary(audio) == "AAC · 128 kbps · 44.1 kHz · 立体声")
        #expect(VideoSpecFormatter.audioSummary(VideoTechnicalMetadata(audioSampleRate: 48_000, audioChannels: 6)) == "48 kHz · 5.1 声道")
        #expect(VideoSpecFormatter.audioSummary(VideoTechnicalMetadata(audioChannels: 3)) == "3 声道")
        #expect(VideoSpecFormatter.audioSummary(VideoTechnicalMetadata(videoCodec: "H.264")) == nil)
    }

    @Test("Resolution, codec and overall-bitrate rows follow the Windows rules")
    func resolutionAndCodecRows() {
        let landscape = VideoTechnicalMetadata(width: 1920, height: 1080)
        #expect(VideoSpecFormatter.resolution(landscape) == "1920 × 1080 (1080P · 16:9 横屏)")
        #expect(VideoSpecFormatter.resolution(VideoTechnicalMetadata(width: 1080, height: 1920)) == "1080 × 1920 (1080P · 9:16 竖屏)")
        #expect(VideoSpecFormatter.resolution(VideoTechnicalMetadata(width: 3840, height: 1600)) == "3840 × 1600 (4K · 21:9 超宽屏)")
        #expect(VideoSpecFormatter.resolution(VideoTechnicalMetadata(height: 720)) == "720P")
        #expect(VideoSpecFormatter.resolution(VideoTechnicalMetadata()) == nil)
        #expect(VideoSpecFormatter.resolutionTier(width: 640, height: 300) == "300P")

        let hevc = VideoTechnicalMetadata(videoCodec: "HEVC", videoProfile: "Main 10", bitDepth: 10)
        #expect(VideoSpecFormatter.videoCodecSummary(hevc) == "HEVC (Main 10) · 10-bit")
        let avc = VideoTechnicalMetadata(videoCodec: "H.264 High", videoProfile: "High", bitDepth: 8)
        #expect(VideoSpecFormatter.videoCodecSummary(avc) == "H.264 High")
        #expect(VideoSpecFormatter.videoCodecSummary(VideoTechnicalMetadata(videoProfile: "High")) == nil)

        #expect(VideoSpecFormatter.showsSeparateOverallBitrate(VideoTechnicalMetadata(overallBitrateBps: 6_000_000, videoBitrateBps: 5_000_000)))
        #expect(!VideoSpecFormatter.showsSeparateOverallBitrate(VideoTechnicalMetadata(overallBitrateBps: 5_100_000, videoBitrateBps: 5_000_000)))
        #expect(!VideoSpecFormatter.showsSeparateOverallBitrate(VideoTechnicalMetadata(overallBitrateBps: 6_000_000)))
    }

    @Test("Card visibility follows renderable rows, not VideoTechnicalMetadata.isEmpty")
    func displayableSpecsGateTheCard() {
        #expect(!VideoSpecFormatter.hasDisplayableSpecs(nil))
        #expect(!VideoSpecFormatter.hasDisplayableSpecs(VideoTechnicalMetadata()))
        #expect(!VideoSpecFormatter.hasDisplayableSpecs(VideoTechnicalMetadata(videoProfile: "Main 10", bitDepth: 10)))
        #expect(!VideoSpecFormatter.hasDisplayableSpecs(VideoTechnicalMetadata(qualityLabel: "  ")))
        #expect(!VideoSpecFormatter.hasDisplayableSpecs(VideoTechnicalMetadata(fileSizeBytes: 1_024)))
        #expect(VideoSpecFormatter.hasDisplayableSpecs(VideoTechnicalMetadata(videoCodec: "HEVC")))
        #expect(VideoSpecFormatter.hasDisplayableSpecs(VideoTechnicalMetadata(durationSeconds: 12)))
        #expect(VideoSpecFormatter.hasDisplayableSpecs(VideoTechnicalMetadata(audioChannels: 2)))
        #expect(VideoSpecFormatter.text("  MP4 ") == "MP4")
    }

    @Test("视频规格 is a conditional section placed before 详细信息 and appended to legacy saved orders")
    func videoSpecsSectionContract() {
        #expect(InspectorInfoSection.videoSpecs.defaultTitle == "视频规格")
        #expect(InspectorInfoSection.videoSpecs.isConditional)
        let order = InspectorInfoSection.defaultOrder
        let specsIndex = order.firstIndex(of: .videoSpecs)
        let mediaIndex = order.firstIndex(of: .mediaSpecs)
        #expect(specsIndex != nil && mediaIndex != nil && specsIndex! < mediaIndex!)
        #expect(!InspectorInfoSection.defaultCollapsedSections.contains(.videoSpecs))

        let legacyOrder = InspectorInfoSection.defaultOrder.filter { $0 != .videoSpecs }.map(\.rawValue)
        let restored = InspectorInfoSection.normalizedOrder(from: legacyOrder)
        #expect(restored.count == InspectorInfoSection.defaultOrder.count)
        #expect(restored.last == .videoSpecs)
    }

    @Test("Inspector renders the card only from videoMetadata, hydrates lazily and flags online-only bookmarks")
    func inspectorWiring() throws {
        let inspector = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("Sources/CharkleApp/Views/InspectorView.swift"),
            encoding: .utf8
        )
        let store = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("Sources/CharkleApp/Stores/LibraryStore.swift"),
            encoding: .utf8
        )
        #expect(inspector.contains("case .videoSpecs:"))
        #expect(inspector.contains("sectionExpandedBinding(for: .videoSpecs)"))
        #expect(inspector.contains("VideoSpecFormatter.hasDisplayableSpecs(asset.richMetadata?.videoMetadata)"))
        #expect(inspector.contains("Label(\"未下载\", systemImage: \"icloud\")"))
        #expect(inspector.contains("asset.isVideoBookmark ? \"封面尺寸\" : \"尺寸\""))
        #expect(inspector.contains("await library.hydrateVideoMetadataIfNeeded(for: asset.id)"))
        #expect(store.contains("public func hydrateVideoMetadataIfNeeded(for assetID: UUID) async"))
        #expect(store.contains("try? await engine.fetchAsset(id: assetID)"))
        #expect(store.contains("guard !Task.isCancelled else { return }"))
        #expect(store.contains("videoMetadataHydrationAttemptedKeys.insert(attemptKey)"))
    }

    @Test("iOS inspector renders 视频规格 like macOS, labels bookmark covers and hydrates specs on demand")
    func iosVideoSpecsSectionContract() throws {
        func read(_ path: String) throws -> String {
            try String(contentsOf: Self.repoRoot.appendingPathComponent(path), encoding: .utf8)
        }
        let detail = try read("ios/CharkleMobile/Views/AssetDetailView.swift")
        let layout = try read("ios/CharkleMobile/Stores/MobileAppStore+InspectorLayout.swift")
        let controls = try read("ios/CharkleMobile/DesignSystem/MobileControls.swift")

        #expect(detail.contains("private func videoSpecsSection(showsTopDivider: Bool)"))
        #expect(detail.contains("VideoSpecFormatter.hasDisplayableSpecs(asset.richMetadata?.videoMetadata) || isOnlineOnlyVideoBookmark"))
        #expect(detail.contains("asset.isVideoBookmark && !asset.hasAttachedVideoFile"))
        #expect(detail.contains("Label(\"未下载\", systemImage: \"icloud\")"))
        #expect(detail.contains("原片未下载，下载后可查看编码、码率等完整规格。"))
        for label in ["画质", "视频分辨率", "视频格式", "视频编码", "视频码率", "总码率", "帧率", "音频", "色彩空间"] {
            #expect(detail.contains("label: \"\(label)\""), "missing 视频规格 row \(label)")
        }
        #expect(detail.contains("label: asset.isVideoBookmark ? \"封面尺寸\" : \"尺寸\""))
        #expect(detail.contains("copyValue: pixelCopyValue"))
        #expect(controls.contains("var copyValue: String? = nil"))

        // On-demand hydration: keyed on id + contentHash, probe survives paging, selection task re-keys.
        #expect(layout.contains("func hydrateVideoMetadataIfNeeded(for assetID: UUID) async"))
        #expect(layout.contains("let attemptKey = \"\\(assetID.uuidString)|\\(asset.contentHash)\""))
        #expect(layout.contains("if let running = videoMetadataHydrationTasks[assetID] {"))
        #expect(layout.contains("engine.fetchAsset(id: assetID)"))
        #expect(detail.contains("await store.hydrateVideoMetadataIfNeeded(for: currentAssetID)"))
        #expect(detail.contains("|\\(currentAsset.contentHash)|\\(currentAsset.isLocalOriginalCached)"))
    }
}
