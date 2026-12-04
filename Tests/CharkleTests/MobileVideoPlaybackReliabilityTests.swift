import AVFoundation
import Foundation
import Testing
@testable import CharkleCore

@Suite("iOS video playback reliability: local-first, leases, recovery, default pause, cinema")
struct MobileVideoPlaybackReliabilityTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func readSource(_ relativePath: String) throws -> String {
        try String(contentsOf: Self.repoRoot.appending(path: relativePath), encoding: .utf8)
    }

    private func slice(_ source: String, from start: String, to end: String) -> String {
        guard let lower = source.range(of: start) else { return "" }
        guard let upper = source.range(of: end, range: lower.upperBound..<source.endIndex) else {
            return String(source[lower.lowerBound...])
        }
        return String(source[lower.lowerBound..<upper.lowerBound])
    }
    // MARK: - Core

    @Test("Shared recovery policy refuses the six fatal AVError codes and retries everything else")
    func recoveryPolicyClassifiesFatalErrors() {
        #expect(VideoPlaybackRecovery.automaticRetryDelays == [.milliseconds(350), .milliseconds(850)])
        let fatal: [AVError.Code] = [
            .fileFormatNotRecognized,
            .fileFailedToParse,
            .decoderNotFound,
            .contentIsProtected,
            .contentIsNotAuthorized,
            .incompatibleAsset
        ]
        #expect(VideoPlaybackRecovery.fatalAVErrorCodes == Set(fatal))
        for code in fatal {
            let error = NSError(domain: AVFoundationErrorDomain, code: code.rawValue)
            #expect(VideoPlaybackRecovery.isRetryable(error) == false)
        }
        #expect(VideoPlaybackRecovery.isRetryable(nil))
        #expect(VideoPlaybackRecovery.isRetryable(NSError(domain: AVFoundationErrorDomain, code: AVError.Code.unknown.rawValue)))
        #expect(VideoPlaybackRecovery.isRetryable(NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)))
        // Same numeric code in a different domain is not an AVFoundation decode failure.
        #expect(VideoPlaybackRecovery.isRetryable(NSError(domain: NSCocoaErrorDomain, code: AVError.Code.decoderNotFound.rawValue)))
    }

    @Test("Preview preferences survive a JSON round trip and per-format rules beat the global mode")
    func previewPreferencesRoundTripAndPriority() throws {
        var prefs = QuickLookPreviewPreferences()
        prefs.globalMode = .cinema
        prefs.autoPlayVideo = true
        prefs.setRule(.fillLeft, for: .image)
        prefs.setRule(.cinema, for: .document)
        prefs.setRule(.global, for: .audio)

        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(QuickLookPreviewPreferences.self, from: data)
        #expect(decoded == prefs)
        #expect(decoded.formatModes.count == 2)
        #expect(decoded.rule(for: .audio) == .global)

        let image = AssetRecord(title: "Pic", fileName: "pic.png", mediaKind: .image, mimeType: "image/png")
        let doc = AssetRecord(title: "Doc", fileName: "spec.pdf", mediaKind: .document, mimeType: "application/pdf")
        let audio = AssetRecord(title: "Song", fileName: "song.m4a", mediaKind: .audio, mimeType: "audio/mp4")
        #expect(decoded.resolvedMode(for: image) == .fillLeft)
        #expect(decoded.resolvedMode(for: doc) == .cinema)
        #expect(decoded.resolvedMode(for: audio) == .cinema)

        var reset = decoded
        for key in QuickLookFormatKey.allCases { reset.setRule(.global, for: key) }
        #expect(reset.formatModes.isEmpty)
        #expect(reset.resolvedMode(for: image) == .cinema)
    }

    @Test("A bound bookmark video that only lives in the cloud is still a playable video bookmark")
    func cloudOnlyBoundBookmarkClassifiesAsVideoBookmark() {
        let cloudOnly = AssetRecord(
            title: "Synced clip",
            fileName: "clip.mp4",
            driveFileID: "remote-file",
            mediaKind: .webBookmark,
            mimeType: "video/mp4",
            isLocalOriginalCached: false
        )
        #expect(cloudOnly.hasAttachedVideoFile)
        #expect(cloudOnly.hasPlayableBoundVideo)
        #expect(cloudOnly.hasLocalVideoOriginal == false)
        #expect(QuickLookFormatKey.classify(cloudOnly) == .videoBookmark)

        var cached = cloudOnly
        cached.isLocalOriginalCached = true
        #expect(cached.hasLocalVideoOriginal)
        #expect(QuickLookFormatKey.classify(cached) == .videoBookmark)

        let stub = AssetRecord(title: "Link", fileName: "link.webloc", mediaKind: .webBookmark)
        #expect(stub.hasPlayableBoundVideo == false)
    }

    // MARK: - iOS Source Contracts

    @Test("Bound bookmark videos play from the local / cloud original first and never bounce to Safari")
    func boundVideoPlaysLocallyFirst() throws {
        let detail = try readSource("ios/CharkleMobile/Views/AssetDetailView.swift")
        let store = try readSource("ios/CharkleMobile/Stores/MobileAppStore+VideoPlayback.swift")
        let shell = try readSource("ios/CharkleMobile/Views/RootShellView.swift")
        let masonry = try readSource("ios/CharkleMobile/Views/MasonryGalleryView.swift")
        let compact = try readSource("ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift")

        #expect(detail.contains("asset.hasPlayableBoundVideo && !prefersOnlinePlayback"))
        #expect(detail.contains("store.cachedOriginalURL(for: asset)"))
        #expect(detail.contains("store.resolveOriginalURL(for: asset)"))
        #expect(detail.contains("正在从云端拉取原视频"))
        #expect(detail.contains("改用在线播放"))
        #expect(detail.contains("asset.hasLocalVideoOriginal)-\\(asset.hasPlayableBoundVideo)"))
        // The bound player slot precedes the streaming player inside the post and web cards.
        let socialStage = slice(detail, from: "private func socialPostStage", to: "private func webPageStage")
        let bound = try #require(socialStage.range(of: "if usesBoundLocalVideo"))
        let stream = try #require(socialStage.range(of: "MobileStreamingVideoPlayerView("))
        #expect(bound.lowerBound < stream.lowerBound)
        #expect(detail.contains("} else if asset.hasPlayableBoundVideo {"))

        #expect(store.contains("var mobileOpensExternallyOnTap: Bool"))
        #expect(store.contains("&& !hasPlayableBoundVideo"))
        #expect(shell.contains("asset.mobileOpensExternallyOnTap"))
        #expect(!shell.contains("asset.isExternalWebLink, !hasRichWebPreview"))
        #expect(masonry.contains("asset.mobileOpensExternallyOnTap ? \"在浏览器中打开\""))
        #expect(compact.contains("primaryAsset.mobileOpensExternallyOnTap ? \"在浏览器中打开\""))
    }

    @Test("Downloads bind back onto the bookmark and every release path reports skipped playing videos")
    func downloadsBindInPlaceAndReleaseIsAudited() throws {
        let store = try readSource("ios/CharkleMobile/Stores/MobileAppStore.swift")
        let ext = try readSource("ios/CharkleMobile/Stores/MobileAppStore+VideoPlayback.swift")
        let masonry = try readSource("ios/CharkleMobile/Views/MasonryGalleryView.swift")
        let compact = try readSource("ios/CharkleMobile/Views/MobileCompactIndexGalleryView.swift")
        let settings = try readSource("ios/CharkleMobile/Views/MobileSettingsView.swift")

        let socialVideo = slice(store, from: "let videoFile = try await VideoPlatformResolver.downloadVideo(", to: "} else if attachment.kind == .video || attachment.kind == .gif {")
        #expect(socialVideo.contains("bindVideoFileToBookmark("))
        #expect(!socialVideo.contains("engine.ingest("))
        #expect(store.contains("if bindVideoToBookmark && webAsset.mediaKind == .webBookmark && attachment.kind == .video {"))
        #expect(ext.contains("engine.attachVideoFileToBookmark("))
        #expect(ext.contains("func downloadAndBindBookmarkVideo("))
        #expect(ext.contains("engine.downloadAndBindBookmarkVideo("))
        #expect(ext.contains("engine.releaseBookmarkLocalVideos("))
        #expect(ext.contains("engine.releaseAllDownloadedVideoCache("))
        #expect(ext.contains("engine.listDownloadedVideoCache()"))
        #expect(ext.contains("report.skippedPlayingCount"))
        #expect(ext.contains("个视频正在播放，稍后再释放"))
        // Offline-pinned items that were intentionally kept are named in the receipt too.
        #expect(ext.contains("个离线保留项未改动"))
        #expect(ext.contains("report.skippedPinnedCount > 0"))
        // Hydrated records also refresh the global representatives used by custom order.
        #expect(store.contains("if let idx = activeRepIndex(for: updated.id), allActiveRepresentatives.indices.contains(idx) {\n            allActiveRepresentatives[idx] = updated"))
        #expect(store.contains("await refreshVideoCacheState()"))

        #expect(masonry.contains("struct MobileBookmarkVideoCacheMenuItems"))
        #expect(masonry.contains("释放本地视频缓存（"))
        #expect(compact.contains("MobileBookmarkVideoCacheMenuItems("))
        #expect(settings.contains("store.cacheStats.downloadedVideoCount"))
        #expect(settings.contains("store.cacheStats.reclaimableVideoCount"))
        #expect(settings.contains("释放可回收视频"))
        #expect(settings.contains("struct MobileDownloadedVideosView"))
        #expect(settings.contains("forcePinned: true"))
    }

    @Test("The detail page owns one playback lease, swaps it per page and steps aside for its own release")
    func playbackLeasesAreSwappedAndReleased() throws {
        let detail = try readSource("ios/CharkleMobile/Views/AssetDetailView.swift")
        #expect(detail.contains("private func swapPlaybackLease(for assetID: UUID) async"))
        #expect(detail.contains("await store.beginPlaybackLease(for: assetID)"))
        #expect(detail.contains("generation == playbackLeaseGeneration,"))
        #expect(detail.contains("isDetailOnScreen,"))
        // Closing the detail invalidates in-flight requests so a late lease is returned, not kept.
        let exit = slice(detail, from: "private func endPlaybackLeaseOnExit()", to: "private func releaseCurrentVideoFromDetail()")
        #expect(exit.contains("playbackLeaseGeneration += 1"))
        #expect(detail.contains("endPlaybackLeaseOnExit()"))
        #expect(detail.contains("[.video, .audio, .webBookmark].contains(target.mediaKind)"))

        let release = slice(detail, from: "private func releaseCurrentVideoFromDetail()", to: "// MARK: - iOS Photos-Style 3-Part Bottom Bar")
        let endLease = try #require(release.range(of: "await store.endPlaybackLease(token)"))
        let releaseCall = try #require(release.range(of: "await store.releaseBookmarkLocalVideos(assetIDs: [id], forcePinned: true)"))
        #expect(endLease.lowerBound < releaseCall.lowerBound)
        #expect(release.contains("playbackBridge.pause()"))

        // Picture in Picture holds its own lease until it stops.
        #expect(detail.contains("func playerViewControllerWillStartPictureInPicture"))
        #expect(detail.contains("func playerViewControllerDidStopPictureInPicture"))
        #expect(detail.contains("MobilePictureInPictureKeeper"))
        #expect(detail.contains("failedToStartPictureInPictureWithError"))
    }

    @Test("Players recover in place like macOS, default to paused and only claim audio while playing")
    func playersRecoverAndDefaultToPaused() throws {
        let detail = try readSource("ios/CharkleMobile/Views/AssetDetailView.swift")
        let audio = try readSource("ios/CharkleMobile/Stores/MobileAudioSessionCoordinator.swift")
        let bridge = try readSource("ios/CharkleMobile/Views/MobileVideoPlaybackBridge.swift")
        let macQuickLook = try readSource("Sources/CharkleApp/Views/QuickLookOverlayView.swift")
        let infoPlist = try readSource("ios/CharkleMobile/Info.plist")

        #expect(!detail.contains("onPlaybackFailed: {}"))
        #expect(!detail.contains("if self.isActive {\n                    player.play()"))
        #expect(detail.contains("if autoPlay && isActive {"))
        #expect(detail.contains("AVPlayerItem.failedToPlayToEndTimeNotification"))
        #expect(detail.contains("ObjectIdentifier(current) == itemID"))
        #expect(detail.contains("VideoPlaybackRecovery.isRetryable("))
        #expect(detail.contains("VideoPlaybackRecovery.automaticRetryDelays[automaticRetryCount]"))
        #expect(detail.contains("player.replaceCurrentItem(with: item)"))
        #expect(detail.contains("视频暂时无法播放"))
        #expect(detail.contains("resolveAttempt += 1"))
        #expect(detail.contains("视频连接已失效"))
        #expect(detail.contains("func webViewWebContentProcessDidTerminate"))
        #expect(detail.contains("VideoPlatformResolver.embedHTML(for: embed, autoPlay: autoPlay)"))
        #expect(detail.contains("config.mediaTypesRequiringUserActionForPlayback = autoPlay ? [] : .all"))
        #expect(detail.contains("autoPlay: store.autoPlayVideo"))
        #expect(!detail.contains("setActive(true)"))

        #expect(audio.contains("func playerDidStartPlaying(ownerID: UUID)"))
        #expect(audio.contains(".notifyOthersOnDeactivation"))
        #expect(audio.contains(".oldDeviceUnavailable"))
        #expect(audio.contains("func webPlayerDidMount(ownerID: UUID)"))
        #expect(detail.contains("ObjectIdentifier(current) == playerID"))
        #expect(detail.contains("guard handledFailureItemID != itemID else { return }"))
        #expect(detail.contains("guard activeDirectStream?.url == failedURL else { return }"))
        #expect(bridge.contains("guard finished, let self, let player = self.observedPlayer"))
        #expect(bridge.contains("func cancelPendingCommands()"))
        #expect(!infoPlist.contains("UIBackgroundModes"))

        for api in ["func seek(to seconds: Double, autoPlay: Bool? = nil)", "func togglePlayPause()",
                    "func playBoundedRange(_ range: ClosedRange<Double>, loop: Bool = false)",
                    "func setLoopRange(_ range: ClosedRange<Double>?)", "func captureCurrentFrame()",
                    "func registerPlayer(_ player: AVPlayer, ownerID: UUID, videoOutput: AVPlayerItemVideoOutput?)",
                    "func unregister(ownerID: UUID)", "pendingSeek"] {
            #expect(bridge.contains(api), "MobileVideoPlaybackBridge must expose \(api)")
        }

        #expect(macQuickLook.contains("VideoPlaybackRecovery.isRetryable("))
        #expect(!macQuickLook.contains("let fatalCodes: Set<AVError.Code>"))
    }

    @Test("Cinema mode follows the 8 format rules with a session override and an always-reachable exit")
    func cinemaModeAndQuickLookSettings() throws {
        let detail = try readSource("ios/CharkleMobile/Views/AssetDetailView.swift")
        let settings = try readSource("ios/CharkleMobile/Views/MobileSettingsView.swift")
        let ext = try readSource("ios/CharkleMobile/Stores/MobileAppStore+VideoPlayback.swift")
        let store = try readSource("ios/CharkleMobile/Stores/MobileAppStore.swift")
        let project = try readSource("ios/CharkleMobile.xcodeproj/project.pbxproj")

        #expect(detail.contains("quickLookModeOverride"))
        #expect(detail.contains("if let baseline = quickLookOverrideBaseline, ruleQuickLookMode != baseline {"))
        #expect(detail.contains(".keyboardShortcut(\"c\", modifiers: [])"))
        #expect(detail.contains("private var floatingEscapeBar: some View"))
        #expect(detail.contains("退出影院模式"))
        #expect(detail.contains("收起控制栏"))
        #expect(detail.contains("isChromeVisible && !(isCompactLayout && isCinemaMode)"))

        #expect(settings.contains("QuickLookFormatKey.allCases"))
        #expect(settings.contains("打开视频时自动播放"))
        #expect(settings.contains("全部恢复跟随默认"))
        #expect(ext.contains("quickLookPreferences.resolvedMode(for: asset)"))
        #expect(store.contains("quickLookPreferencesDefaultsKey"))

        for file in ["MobileVideoPlaybackBridge.swift", "MobileAudioSessionCoordinator.swift", "MobileAppStore+VideoPlayback.swift"] {
            #expect(project.contains("/* \(file) in Sources */"), "\(file) must be registered in the iOS target")
        }
    }
}
