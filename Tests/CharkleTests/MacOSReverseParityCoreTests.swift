import Foundation
import Testing
@testable import CharkleCore

@Suite("Core video parity and safe file replacement")
struct MacOSReverseParityCoreTests {
    @Test("Replace fallback keeps the old file on failure and cleans up after success", arguments: [false, true])
    func stagedFileReplacement(failInstallation: Bool) throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appending(path: "destination")
        let staged = directory.appending(path: ".charkle-write-test")
        try Data("old content".utf8).write(to: destination)
        try Data("new content".utf8).write(to: staged)

        func install() throws {
            try DriveFiles.installStagedFile(staged, at: destination, removeStaging: true, replace: { _, _, _ in
                throw CocoaError(.featureUnsupported)
            }, move: { from, to in
                if failInstallation && from == staged {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try DriveFiles.renameFile(from, to)
            })
        }

        if failInstallation {
            #expect(throws: CocoaError(.fileWriteNoPermission)) { try install() }
        } else {
            try install()
        }
        let expected = failInstallation ? "old content" : "new content"
        #expect(try Data(contentsOf: destination) == Data(expected.utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["destination"])
    }

    @Test("A replace that already moved the original away restores it before failing", arguments: [false, true])
    func replaceMovedOriginal(failInstallation: Bool) throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appending(path: "destination")
        let staged = directory.appending(path: ".charkle-write-test")
        try Data("old content".utf8).write(to: destination)
        try Data("new content".utf8).write(to: staged)

        func install() throws {
            try DriveFiles.installStagedFile(staged, at: destination, removeStaging: true, replace: { target, _, backupName in
                // Simulate Foundation moving the original aside and then failing.
                let movedOriginal = target.deletingLastPathComponent().appending(path: backupName)
                try DriveFiles.renameFile(target, movedOriginal)
                throw CocoaError(.fileWriteUnknown, userInfo: ["NSFileOriginalItemLocationKey": movedOriginal])
            }, move: { from, to in
                if failInstallation && from == staged {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try DriveFiles.renameFile(from, to)
            })
        }

        if failInstallation {
            #expect(throws: CocoaError(.fileWriteNoPermission)) { try install() }
        } else {
            try install()
        }
        let expected = failInstallation ? "old content" : "new content"
        #expect(try Data(contentsOf: destination) == Data(expected.utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["destination"])
    }

    @Test("Replacement staging and backup files are never treated as user files")
    func replacementArtifactsAreHidden() {
        #expect(DriveFiles.isReplacementArtifact(".charkle-backup-1234"))
        #expect(DriveFiles.isReplacementArtifact(".charkle-write-1234"))
        #expect(DriveFiles.isReplacementArtifact("..charkle-backup-1234"))
        #expect(!DriveFiles.isReplacementArtifact("charkle-backup-photo.jpg"))
        #expect(!DriveFiles.isReplacementArtifact("photo.jpg"))
    }

    @Test("A cached original survives eviction until every playback lease is released", arguments: [1, 2])
    func playbackLeases(leaseCount: Int) async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine: any CharkleEngineProtocol = try BackendFixture.makeEngine(directory, transport: InMemoryDriveTransport())
        try await engine.saveSyncConfig(BackendFixture.syncConfig())
        let assets = try await engine.ingest([
            .colorSwatch(hex: "#546F84", title: "Leased"),
            .colorSwatch(hex: "#C49750", title: "Unleased")
        ], targetFolderID: nil, targetBoardID: nil)
        let leasedAsset = assets[0]
        let unleasedAsset = assets[1]
        _ = try await engine.syncNow()
        let leasedURL = try await engine.originalURL(for: leasedAsset.id)
        let unleasedURL = try await engine.originalURL(for: unleasedAsset.id)
        var tokens: [UUID] = []
        for _ in 0..<leaseCount {
            tokens.append(await engine.beginPlaybackLease(for: leasedAsset.id))
        }
        #expect(Set(tokens).count == leaseCount)

        await engine.setCacheBudgetBytes(0)
        #expect(FileManager.default.fileExists(atPath: leasedURL.path))
        #expect(!FileManager.default.fileExists(atPath: unleasedURL.path))
        for (index, token) in tokens.enumerated() {
            await engine.endPlaybackLease(token)
            _ = try await engine.evictCacheNow()
            #expect(FileManager.default.fileExists(atPath: leasedURL.path) == (index < tokens.count - 1))
        }
        #expect(try await engine.fetchAsset(id: leasedAsset.id)?.isLocalOriginalCached == false)
    }

    @Test("Video filters match precisely the video bookmark metadata encoded in SQLite")
    func videoKindIncludesBookmarks() async throws {
        let database = try LibraryDatabase()
        let url = "https://example.com/item"
        func socialBookmark(platform: SocialPlatform, hasVideo: Bool = false) -> AssetRecord {
            let post = SocialPostMetadata(
                platform: platform, authorName: "", authorHandle: "", bodyText: "", hasVideo: hasVideo, originalURL: url
            )
            return AssetRecord(
                title: platform.rawValue, fileName: "post.webloc", mediaKind: .webBookmark,
                richMetadata: AssetRichMetadata(socialPost: post)
            )
        }

        let socialVideo = socialBookmark(platform: .x, hasVideo: true)
        let youtube = socialBookmark(platform: .unknown("YouTube"))
        let bilibili = socialBookmark(platform: .bilibili)
        let socialPhoto = socialBookmark(platform: .instagram)
        let webVideo = AssetRecord(title: "Web video", fileName: "video.webloc", mediaKind: .webBookmark,
                                   richMetadata: AssetRichMetadata(webPage: .init(hasVideo: true, canonicalURL: url)))
        let webPhoto = AssetRecord(title: "Web photo", fileName: "photo.webloc", mediaKind: .webBookmark,
                                   richMetadata: AssetRichMetadata(webPage: .init(canonicalURL: url)))
        let oldBookmark = AssetRecord(title: "Link", fileName: "link.webloc", mediaKind: .webBookmark)
        let video = AssetRecord(title: "Local video", fileName: "local.mp4", mediaKind: .video)
        let image = AssetRecord(title: "Still", fileName: "still.jpg", mediaKind: .image,
                                richMetadata: AssetRichMetadata(webPage: .init(hasVideo: true, canonicalURL: url)))
        let videos = [socialVideo, youtube, bilibili, webVideo, video]
        let bookmarks = [socialVideo, youtube, bilibili, socialPhoto, webVideo, webPhoto, oldBookmark]
        try await database.upsertAssets(bookmarks + [video, image])

        func matches(_ kinds: Set<MediaKind>) async throws -> Set<UUID> {
            Set(try await database.fetchAssets(matching: FilterCriteria(kinds: kinds)).map(\.id))
        }
        #expect(try await matches([.video]) == Set(videos.map(\.id)))
        #expect(try await matches([.video, .image]) == Set((videos + [image]).map(\.id)))
        #expect(try await matches([.webBookmark]) == Set(bookmarks.map(\.id)))
        #expect(try await matches([.image, .webBookmark]) == Set((bookmarks + [image]).map(\.id)))
        #expect(try await matches([.image]) == [image.id])
    }

    @Test("Bilibili collection and embed query IDs preserve the selected part", arguments: [
        "https://www.bilibili.com/list/42?BVID=BV1234567890&P=3",
        "https://www.bilibili.com/medialist/play/42?avid=av123&p=3",
        "https://player.bilibili.com/player.html?aid=123&p=3",
        "https://b23.tv/BV1234567890?p=3",
    ])
    func bilibiliQueryIdentifiers(urlString: String) throws {
        let url = try #require(URL(string: urlString))
        let reference = try #require(VideoPlatformURLParser.parse(url))
        let id = urlString.contains("BV1234567890") ? "BV1234567890" : "av123"
        #expect(reference.platform == .bilibili)
        #expect(reference.canonicalURL.absoluteString == "https://www.bilibili.com/video/\(id)?p=3")
        #expect(reference.dedupKey == "bili:\(id):p3")
    }

    @Test("YouTube and Bilibili keep a video bookmark when every metadata request fails", arguments: [
        "https://youtu.be/Video_ID123",
        "https://www.bilibili.com/list/42?bvid=BV1234567890&p=3",
        "https://b23.tv/offline-link",
    ])
    func videoMetadataUnavailable(urlString: String) async throws {
        let url = try #require(URL(string: urlString))
        let reference = try #require(VideoPlatformURLParser.parse(url))
        let session = videoFixtureSession()
        defer { session.invalidateAndCancel() }
        let resolved = try #require(await VideoPlatformResolver.resolve(reference, session: session))
        #expect(resolved.isMinimalVideoFallback)
        #expect(resolved.metadata.platform == reference.platform)
        #expect(resolved.metadata.hasVideo)
        #expect(resolved.metadata.videoURL == reference.canonicalURL.absoluteString)
        #expect(resolved.metadata.attachments.map(\.kind) == [.video])
        #expect(resolved.primaryMediaDownloadURL == nil)
        #expect(!resolved.shortTitle.isEmpty)
        if reference.platform == .youtube {
            #expect(resolved.metadata.videoID == "Video_ID123")
            #expect(resolved.primaryThumbnailURL?.path == "/vi/Video_ID123/hqdefault.jpg")
        }
    }

    @Test("Bilibili API failure falls back to initial-state JSON and HTML meta tags")
    func bilibiliHTMLFallback() async throws {
        let session = videoFixtureSession()
        defer { session.invalidateAndCancel() }
        let structuredURL = try #require(URL(string: "https://www.bilibili.com/video/BV0123456789?p=2"))
        let structuredReference = try #require(VideoPlatformURLParser.parse(structuredURL))
        let structured = try #require(await VideoPlatformResolver.resolve(structuredReference, session: session))
        #expect(!structured.isMinimalVideoFallback)
        #expect(structured.metadata.articleTitle == "Structured video")
        #expect(structured.metadata.videoCID == 22)
        #expect(structured.metadata.videoDurationSeconds == 42)
        #expect(structured.metadata.videoURL == structuredURL.absoluteString)

        let metaURL = try #require(URL(string: "https://www.bilibili.com/video/av123"))
        let metaReference = try #require(VideoPlatformURLParser.parse(metaURL))
        let meta = try #require(await VideoPlatformResolver.resolve(metaReference, session: session))
        #expect(!meta.isMinimalVideoFallback)
        #expect(meta.metadata.articleTitle == "Meta video")
        #expect(meta.metadata.authorName == "Creator")
        #expect(meta.metadata.videoID == "av123")
        #expect(meta.metadata.videoCID == nil)
        #expect(meta.primaryThumbnailURL?.absoluteString == "https://i0.hdslb.com/cover.jpg")
    }

    @Test("Known watch URLs retain video attachments if fetching the page fails", arguments: [
        "https://www.bilibili.com/bangumi/play/ep123", "https://www.bilibili.com/cheese/play/ss456",
        "https://vimeo.com/123456789", "https://player.vimeo.com/video/123456789",
        "https://www.twitch.tv/videos/24682468", "https://clips.twitch.tv/ClipToken",
        "https://dai.ly/x123", "https://www.nicovideo.jp/watch/sm123", "https://www.acfun.cn/v/ac123",
        "https://v.qq.com/x/cover/123", "https://www.iqiyi.com/v_123.html", "https://v.youku.com/v_show/id_123.html",
        "https://www.tiktok.com/@user/video/123",
    ])
    func webpageMetadataUnavailable(urlString: String) async throws {
        let url = try #require(URL(string: urlString))
        let bookmark = await WebBookmark.fetch(url) { _ in .unreachable }
        #expect(bookmark.isVideoPage)
        #expect(bookmark.attachments.map(\.kind) == [.video])
        #expect(bookmark.attachments.first?.url == urlString)
        #expect(bookmark.finalURL == url)
        #expect(bookmark.title?.isEmpty == false)
        #expect(WebBookmark.parseHTML("<html></html>", baseURL: url).isVideoPage)
    }

    @Test("Ordinary pages remain ordinary bookmarks when fetching fails", arguments: [
        "https://vimeo.com/about", "https://www.twitch.tv/channel", "https://vimeo.com.example.org/123456",
        "https://vimeo.com/channels/123456", "https://clips.twitch.tv/about", "https://www.twitch.tv/directory",
    ])
    func ordinaryWebpageMetadataUnavailable(urlString: String) async throws {
        let url = try #require(URL(string: urlString))
        let bookmark = await WebBookmark.fetch(url) { _ in .unreachable }
        #expect(!bookmark.isVideoPage)
        #expect(bookmark.attachments.isEmpty)
    }

    @Test("Bilibili ?p=N resolves that part's CID and never falls back to part 1")
    func bilibiliPartCID() {
        let info: [String: Any] = [
            "cid": 11,
            "pages": [["page": 1, "cid": 11], ["page": 2, "cid": 22], ["page": 3, "cid": 33]],
        ]
        #expect(VideoPlatformResolver.bilibiliCID(in: info, part: nil) == 11)
        #expect(VideoPlatformResolver.bilibiliCID(in: info, part: 1) == 11)
        #expect(VideoPlatformResolver.bilibiliCID(in: info, part: 3) == 33)
        #expect(VideoPlatformResolver.bilibiliCID(in: info, part: 9) == nil)
        #expect(VideoPlatformResolver.bilibiliCID(in: ["cid": 11], part: 2) == nil)
    }

    @Test("Bilibili HTML fallback only accepts a page that describes the requested video")
    func bilibiliHTMLIdentityCheck() throws {
        func page(canonical: String) -> String {
            """
            <html><head>
            <link rel="canonical" href="\(canonical)">
            <meta property="og:type" content="video">
            <meta property="og:title" content="Target video_哔哩哔哩_bilibili">
            <meta itemprop="image" content="https://i0.hdslb.com/cover.jpg">
            </head></html>
            """
        }
        let base = try #require(URL(string: "https://www.bilibili.com/video/BV1234567890"))
        let matching = page(canonical: "https://www.bilibili.com/video/BV1234567890/")
        let interstitial = page(canonical: "https://www.bilibili.com/video/BV0000000000/")
        let accepted = VideoPlatformResolver.verifiedBilibiliHTMLData(
            matching, parsed: WebBookmark.parseHTML(matching, baseURL: base), bvid: "BV1234567890", aid: nil
        )
        #expect(accepted?["title"] as? String == "Target video")
        let rejected = VideoPlatformResolver.verifiedBilibiliHTMLData(
            interstitial, parsed: WebBookmark.parseHTML(interstitial, baseURL: base), bvid: "BV1234567890", aid: nil
        )
        #expect(rejected == nil)
    }

    @Test("An offline refresh fails without degrading the existing bookmark title or poster")
    func offlineRefreshKeepsMetadata() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try BackendFixture.makeEngine(directory)
        let bookmark = AssetRecord(
            title: "Curated title", fileName: "link.webloc", mediaKind: .webBookmark,
            sourceURL: "https://vimeo.com/123456789"
        )
        try await engine.database.upsertAssets([bookmark])
        await #expect(throws: (any Error).self) {
            _ = try await engine.refreshRichAsset(
                id: bookmark.id,
                resolveSocial: { _ in nil },
                fetchWeb: { url in
                    var failed = WebBookmark(title: "vimeo.com", finalURL: url)
                    failed.metadataFetchFailed = true
                    return failed
                }
            )
        }
        let stored = try #require(try await engine.fetchAsset(id: bookmark.id))
        #expect(stored.title == "Curated title")
        #expect(stored.richMetadata == bookmark.richMetadata)
        #expect(stored.pixelWidth == bookmark.pixelWidth && stored.pixelHeight == bookmark.pixelHeight)
    }

    @Test("Smart folders and in-memory filters share the SQL video-bookmark predicate")
    func videoPredicateParity() {
        let url = "https://example.com/item"
        let videoBookmark = AssetRecord(
            title: "Clip", fileName: "clip.webloc", mediaKind: .webBookmark,
            richMetadata: AssetRichMetadata(webPage: .init(hasVideo: true, canonicalURL: url))
        )
        let plainBookmark = AssetRecord(title: "Link", fileName: "link.webloc", mediaKind: .webBookmark)
        let image = AssetRecord(title: "Still", fileName: "still.jpg", mediaKind: .image)
        #expect(videoBookmark.isVideoBookmark && !plainBookmark.isVideoBookmark)
        #expect(videoBookmark.matchesMediaKindFilter([MediaKind.video]))
        #expect(!plainBookmark.matchesMediaKindFilter([MediaKind.video]))
        #expect(plainBookmark.matchesMediaKindFilter([MediaKind.webBookmark]))
        #expect(!image.matchesMediaKindFilter([MediaKind.video]))
        let rule = SmartFolderRule(mediaKinds: [.video])
        #expect(rule.matches(videoBookmark))
        #expect(!rule.matches(plainBookmark))
    }

    @Test("Version operations on an asset removed by sync throw instead of reporting success")
    func versionOperationsOnMissingAssetThrow() async throws {
        let directory = try BackendFixture.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try BackendFixture.makeEngine(directory)
        let missing = UUID()
        await #expect(throws: (any Error).self) {
            _ = try await engine.manageVersionStack(.setPrimary(assetID: missing))
        }
        await #expect(throws: (any Error).self) {
            _ = try await engine.manageVersionStack(.unstack(assetID: missing))
        }
    }

    private func videoFixtureSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VideoMetadataFixtureHTTP.self]
        return URLSession(configuration: configuration)
    }
}

private final class VideoMetadataFixtureHTTP: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let body: String
        switch (url.host(), url.path) {
        case ("www.bilibili.com", "/video/BV0123456789"):
            body = """
                <script>window.__INITIAL_STATE__ = {"videoData":{"title":"Structured video","bvid":"BV0123456789",
                "cid":11,"duration":120,"desc":"Text with a closing brace } inside",
                "pages":[{"page":1,"cid":11,"duration":78},{"page":2,"cid":22,"duration":42}]}};</script>
                """
        case ("www.bilibili.com", "/video/av123"):
            body = """
                <link rel="canonical" href="https://www.bilibili.com/video/av123/">
                <meta property="og:type" content="video">
                <meta itemprop="name" content="Meta video_哔哩哔哩_bilibili">
                <meta itemprop="author" content="Creator">
                <meta itemprop="image" content="//i0.hdslb.com/cover.jpg">
                """
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        guard let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/html; charset=utf-8"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
