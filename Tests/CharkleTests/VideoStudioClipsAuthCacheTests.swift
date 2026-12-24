import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CharkleCore

@Suite("Video Studio: Clip Annotations, In-Place Bookmark Video Cache, Auth & Toolchain Parity")
struct VideoStudioClipsAuthCacheTests {

    // MARK: - Helpers

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTestJPEGData(width: Int, height: Int, r: CGFloat = 0.2, g: CGFloat = 0.5, b: CGFloat = 0.8) throws -> Data {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = ctx.makeImage()!
        return try #require(MediaArtwork.encode(img, type: .jpeg))
    }

    private func makeFakeMP4File(in dir: URL, name: String = "sample.mp4", bytes: Int = 32_768) throws -> URL {
        let url = dir.appending(path: name)
        var payload = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x6D, 0x70, 0x34, 0x32])
        if bytes > payload.count {
            payload.append(Data(repeating: 0x42, count: bytes - payload.count))
        }
        try payload.write(to: url, options: .atomic)
        return url
    }

    private func makeSampleVideoBookmark(id: UUID = UUID(), title: String = "光影镜头研究") -> AssetRecord {
        let post = SocialPostMetadata(
            platform: .bilibili,
            authorName: "CharkleLab",
            authorHandle: "charkle_lab",
            bodyText: "镜头拆解",
            mediaThumbnailURLs: ["https://i0.hdslb.com/bfs/archive/sample.jpg"],
            originalURL: "https://www.bilibili.com/video/BV1xx411c7mD",
            videoDurationSeconds: 120,
            videoID: "BV1xx411c7mD",
            videoCID: 123456
        )
        return AssetRecord(
            id: id,
            title: title,
            fileName: "\(title).md",
            mediaKind: .webBookmark,
            mimeType: "text/markdown",
            fileSizeBytes: 512,
            pixelWidth: 1920,
            pixelHeight: 1080,
            durationSeconds: 120,
            sourceURL: "https://www.bilibili.com/video/BV1xx411c7mD",
            sourceDomain: "bilibili.com",
            notes: "片头光影参考",
            tags: ["分镜", "光影"],
            richMetadata: AssetRichMetadata(socialPost: post)
        )
    }

    // MARK: - AC-1: Wire Contract, Validation, FTS5/Pinyin, Smart Folder, Dedup Merge & Bounded ClipThumbnails

    @Test("Editing an existing clip preserves its identity and removes its local keyframe")
    func clipEditPreservesIdentityAndRemovesThumbnail() async throws {
        let root = try makeTempDir(prefix: "charkle-clip-edit")
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try BackendFixture.makeEngine(root)
        let video = try makeFakeMP4File(in: root)
        let imported = try await engine.ingest([.fileURL(video)], targetFolderID: nil, targetBoardID: nil)
        let asset = try #require(imported.first)

        let created = try await engine.upsertVideoClipAnnotation(
            assetID: asset.id,
            input: VideoClipAnnotationInput(startSeconds: 1, endSeconds: 3, title: "原始片段"),
            thumbnailData: makeTestJPEGData(width: 160, height: 90)
        )
        let original = try #require(created.videoClipAnnotations.first)
        let clipID = try #require(UUID(uuidString: original.id))
        let thumbnail = try #require(await engine.clipThumbnailURL(assetID: asset.id, clipID: clipID))
        #expect(FileManager.default.fileExists(atPath: thumbnail.path))

        let edited = try await engine.upsertVideoClipAnnotation(
            assetID: asset.id,
            input: VideoClipAnnotationInput(
                id: original.id, startSeconds: 2, endSeconds: 5, title: "编辑片段", removeThumbnail: true
            )
        )
        #expect(edited.videoClipAnnotations.count == 1)
        let updated = try #require(edited.videoClipAnnotations.first)
        #expect(updated.id == original.id)
        #expect(updated.createdAt == original.createdAt)
        #expect(updated.updatedAt > original.updatedAt)
        #expect(updated.startSeconds == 2 && updated.endSeconds == 5)
        #expect(updated.title == "编辑片段")
        #expect(!updated.hasThumbnail)
        #expect(await engine.clipThumbnailURL(assetID: asset.id, clipID: clipID) == nil)
        #expect(!FileManager.default.fileExists(atPath: thumbnail.path))
        #expect(try await engine.fetchAsset(id: asset.id)?.videoClipAnnotations == [updated])
    }

    @Test("AssetRichMetadata preserves 8-byte CoW stride, omits empty videoClipAnnotations on wire, and canonicalizes round-trip JSON")
    func wireContractAndCoWStride() throws {
        #expect(MemoryLayout<AssetRichMetadata>.stride == 8)

        let emptyMeta = AssetRichMetadata()
        let emptyData = try JSONEncoder().encode(emptyMeta)
        let emptyJSON = try #require(String(data: emptyData, encoding: .utf8))
        #expect(!emptyJSON.contains("videoClipAnnotations"))

        let id1 = UUID()
        let id2 = UUID()
        let t0 = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let cLate = VideoClipAnnotation(
            id: id2.uuidString.lowercased(),
            startSeconds: 42.5,
            endSeconds: 55.0,
            title: "高潮转场",
            note: "逆光轮廓",
            colorHex: "#10B981",
            hasThumbnail: true,
            createdAt: t0.addingTimeInterval(10),
            updatedAt: t0.addingTimeInterval(10)
        )
        let cEarly = VideoClipAnnotation(
            id: id1.uuidString.lowercased(),
            startSeconds: 5.0,
            endSeconds: 12.0,
            title: "开场推镜",
            note: "冷暖对比",
            colorHex: "#3B82F6",
            hasThumbnail: false,
            createdAt: t0,
            updatedAt: t0
        )

        var meta = AssetRichMetadata()
        meta.videoClipAnnotations = VideoClipAnnotation.sortedCanonical([cLate, cEarly])
        let encoded = try JSONEncoder().encode(meta)
        let jsonStr = try #require(String(data: encoded, encoding: .utf8))
        #expect(jsonStr.contains("\"videoClipAnnotations\""))
        #expect(jsonStr.contains(id1.uuidString.uppercased()))
        #expect(jsonStr.contains(id2.uuidString.uppercased()))

        let decoded = try JSONDecoder().decode(AssetRichMetadata.self, from: encoded)
        #expect(decoded.videoClipAnnotations.count == 2)
        #expect(decoded.videoClipAnnotations[0].id == id1.uuidString.uppercased())
        #expect(decoded.videoClipAnnotations[1].id == id2.uuidString.uppercased())
        #expect(abs(decoded.videoClipAnnotations[0].createdAt.timeIntervalSinceReferenceDate - t0.timeIntervalSinceReferenceDate) < 0.001)
    }

    @Test("VideoClipAnnotation validation rejects malformed bounds, empty text, and invalid colors while normalizing valid hex")
    func clipAnnotationValidation() throws {
        #expect(throws: Error.self) {
            _ = try VideoClipAnnotation.validated(
                from: VideoClipAnnotationInput(startSeconds: -1, endSeconds: 5, title: "Bad"),
                hasThumbnail: false
            )
        }
        #expect(throws: Error.self) {
            _ = try VideoClipAnnotation.validated(
                from: VideoClipAnnotationInput(startSeconds: 10, endSeconds: 5, title: "Bad"),
                hasThumbnail: false
            )
        }
        #expect(throws: Error.self) {
            _ = try VideoClipAnnotation.validated(
                from: VideoClipAnnotationInput(startSeconds: 1, endSeconds: 5, title: "   ", note: "  "),
                hasThumbnail: false
            )
        }
        #expect(throws: Error.self) {
            _ = try VideoClipAnnotation.validated(
                from: VideoClipAnnotationInput(startSeconds: 1, endSeconds: 5, title: "BadColor", colorHex: "red"),
                hasThumbnail: false
            )
        }

        let (valid, uuid) = try VideoClipAnnotation.validated(
            from: VideoClipAnnotationInput(
                startSeconds: 3.5,
                endSeconds: 9.25,
                title: "  运镜特写  ",
                note: "  柔光  ",
                colorHex: "#0ea5e9"
            ),
            hasThumbnail: true
        )
        #expect(valid.id == uuid.uuidString.uppercased())
        #expect(valid.title == "运镜特写")
        #expect(valid.note == "柔光")
        #expect(valid.colorHex == "#0EA5E9")
        #expect(valid.hasThumbnail == true)
    }

    @Test("Clip annotations support CRUD, <=480px ClipThumbnails cleanup, FTS5+Pinyin search, SmartFolder match, and dedup merge")
    func clipAnnotationsEndToEndEngine() async throws {
        let root = try makeTempDir(prefix: "charkle-clips-e2e")
        defer { try? FileManager.default.removeItem(at: root) }

        let engine = try BackendFixture.makeEngine(root)
        let videoFile = try makeFakeMP4File(in: root, name: "clip-studio.mp4", bytes: 24_576)
        let imported = try await engine.ingest([.fileURL(videoFile)], targetFolderID: nil, targetBoardID: nil)
        let asset = try #require(imported.first)
        #expect(asset.mediaKind == .video)

        // Upsert clip with oversized 900x600 thumbnail -> must be bounded to <= 480px
        let oversizedThumb = try makeTestJPEGData(width: 900, height: 600, r: 0.9, g: 0.4, b: 0.1)
        let afterUpsert = try await engine.upsertVideoClipAnnotation(
            assetID: asset.id,
            input: VideoClipAnnotationInput(
                startSeconds: 12.0,
                endSeconds: 24.5,
                title: "赛博霓虹转场",
                note: "快速推拉镜头",
                colorHex: "#3B82F6"
            ),
            thumbnailData: oversizedThumb
        )
        #expect(afterUpsert.videoClipAnnotations.count == 1)
        let clip = try #require(afterUpsert.videoClipAnnotations.first)
        let clipUUID = try #require(UUID(uuidString: clip.id))
        #expect(clip.hasThumbnail == true)

        // Verify ClipThumbnails/<ASSET_UUID>/<CLIP_UUID>.jpg exists and is <= 480px
        let thumbURL = try #require(await engine.clipThumbnailURL(assetID: asset.id, clipID: clipUUID))
        #expect(thumbURL.path.contains("ClipThumbnails/\(asset.id.uuidString)/\(clipUUID.uuidString).jpg"))
        let src = try #require(CGImageSourceCreateWithURL(thumbURL as CFURL, nil))
        let cgThumb = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(max(cgThumb.width, cgThumb.height) <= 480)

        // Verify SQLite FTS5 Chinese + Pinyin search matches clip title & note
        let zhHits = try await engine.fetchAssets(matching: FilterCriteria(searchQuery: "霓虹转场"))
        #expect(zhHits.contains(where: { $0.id == asset.id }))
        let pinyinHits = try await engine.fetchAssets(matching: FilterCriteria(searchQuery: "saibonihong"))
        #expect(pinyinHits.contains(where: { $0.id == asset.id }))

        // Verify SmartFolderRule.descriptionQuery matches clip annotations
        let sfRule = SmartFolderRule(descriptionQuery: "推拉镜头")
        #expect(sfRule.matches(afterUpsert))

        // Verify VideoClipAnnotation.merged clears hasThumbnail on incoming copies
        let merged = VideoClipAnnotation.merged(existing: [], incoming: afterUpsert.videoClipAnnotations)
        #expect(merged.count == 1)
        #expect(merged[0].title == "赛博霓虹转场")
        #expect(merged[0].hasThumbnail == false)

        // Delete clip -> thumbnail file removed cleanly
        let afterDelete = try await engine.deleteVideoClipAnnotation(assetID: asset.id, clipID: clipUUID)
        #expect(afterDelete.videoClipAnnotations.isEmpty)
        #expect(await engine.clipThumbnailURL(assetID: asset.id, clipID: clipUUID) == nil)

        // Re-add clip then permanently delete asset -> ClipThumbnails directory cleaned up
        let reAdded = try await engine.upsertVideoClipAnnotation(
            assetID: asset.id,
            input: VideoClipAnnotationInput(startSeconds: 1, endSeconds: 4, title: "清理校验"),
            thumbnailData: oversizedThumb
        )
        let reAddedID = try #require(reAdded.videoClipAnnotations.first?.id)
        let reAddedUUID = try #require(UUID(uuidString: reAddedID))
        #expect(await engine.clipThumbnailURL(assetID: asset.id, clipID: reAddedUUID) != nil)

        _ = try await engine.updateAssets(AssetBatchPatch(assetIDs: [asset.id], isTrashed: true))
        try await engine.permanentlyDeleteAssets(ids: [asset.id])
        #expect(await engine.clipThumbnailURL(assetID: asset.id, clipID: reAddedUUID) == nil)
    }

    // MARK: - AC-2: In-Place Bookmark Video Binding, Extended CacheStats, Release to Stub & LRU Eviction

    @Test("In-place bookmark binding preserves metadata/clips, updates CacheStats, releases back to stub, and obeys pinned LRU protection")
    func inPlaceBookmarkBindingCacheAndEviction() async throws {
        let root = try makeTempDir(prefix: "charkle-vcache-e2e")
        defer { try? FileManager.default.removeItem(at: root) }

        let engine = try BackendFixture.makeEngine(root)
        let folder = try await engine.createFolder(name: "视频参考", parentID: nil)

        // Seed two zero-download video bookmarks directly via database + stub files
        var bmTemp = makeSampleVideoBookmark(title: "临时缓存书签")
        bmTemp.folderID = folder.id
        var bmPinned = makeSampleVideoBookmark(title: "离线保留书签")
        bmPinned.folderID = folder.id

        let coverJPEG = try makeTestJPEGData(width: 640, height: 360, r: 0.15, g: 0.35, b: 0.7)
        let savedTemp = bmTemp
        let savedPinned = bmPinned
        try await engine.database.transaction { store in
            _ = try store.saveAssetLocally(savedTemp)
            _ = try store.saveAssetLocally(savedPinned)
        }
        _ = try await engine.updateAssetCoverImage(id: savedTemp.id, imageData: coverJPEG)
        _ = try await engine.updateAssetCoverImage(id: savedPinned.id, imageData: coverJPEG)
        _ = try await engine.upsertVideoClipAnnotation(
            assetID: bmTemp.id,
            input: VideoClipAnnotationInput(startSeconds: 2, endSeconds: 8, title: "保留片段", note: "释放缓存不能丢失")
        )

        // Attach videos in-place with temporaryCache vs pinOffline policies
        let video1 = try makeFakeMP4File(in: root, name: "temp.mp4", bytes: 65_536)
        let video2 = try makeFakeMP4File(in: root, name: "pinned.mp4", bytes: 65_536)

        let boundTemp = try await engine.attachVideoFileToBookmark(
            assetID: bmTemp.id,
            fileURL: video1,
            storagePolicy: .temporaryCache
        )
        #expect(boundTemp.id == bmTemp.id)
        #expect(boundTemp.mediaKind == .webBookmark)
        #expect(boundTemp.folderID == folder.id)
        #expect(Set(boundTemp.tags) == Set(["分镜", "光影"]))
        #expect(boundTemp.notes == "片头光影参考")
        #expect(boundTemp.videoClipAnnotations.count == 1)
        #expect(boundTemp.hasAttachedVideoFile == true)
        #expect(boundTemp.pinnedOffline == false)

        let boundPinned = try await engine.attachVideoFileToBookmark(
            assetID: bmPinned.id,
            fileURL: video2,
            storagePolicy: .pinOffline
        )
        #expect(boundPinned.hasAttachedVideoFile == true)
        #expect(boundPinned.pinnedOffline == true)

        // Extended CacheStats & listDownloadedVideoCache
        let stats = await engine.cacheStats()
        #expect(stats.downloadedVideoCount == 2)
        #expect(stats.downloadedVideoBytes >= 131_072)
        #expect(stats.reclaimableVideoCount == 1)
        #expect(stats.reclaimableVideoBytes >= 65_536)

        let cacheItems = try await engine.listDownloadedVideoCache()
        #expect(cacheItems.count == 2)

        // Releasing all without includePinned releases ONLY the temporary bookmark and keeps the pinned one
        let releaseReport = try await engine.releaseAllDownloadedVideoCache(includePinned: false)
        #expect(releaseReport.releasedAssetIDs == [bmTemp.id])
        #expect(releaseReport.releasedCount == 1)
        #expect(releaseReport.skippedPinnedCount == 1)
        #expect(releaseReport.freedBytes > 60_000)

        let reverted = try #require(try await engine.fetchAsset(id: bmTemp.id))
        #expect(reverted.mediaKind == .webBookmark)
        #expect(reverted.hasAttachedVideoFile == false)
        #expect(reverted.fileName.hasSuffix(".md"))
        #expect(Set(reverted.tags) == Set(["分镜", "光影"]))
        #expect(reverted.videoClipAnnotations.count == 1)
        #expect(engine.cachedThumbnailURL(for: bmTemp.id, tier: .grid520) != nil)

        // Re-bind bmTemp and verify LRU eviction evicts bmTemp while protecting bmPinned even in localOnly mode
        let video3 = try makeFakeMP4File(in: root, name: "temp2.mp4", bytes: 65_536)
        _ = try await engine.attachVideoFileToBookmark(assetID: bmTemp.id, fileURL: video3, storagePolicy: .temporaryCache)
        let lease = await engine.beginPlaybackLease(for: bmTemp.id)
        await engine.setCacheBudgetBytes(1_024)
        #expect(try await engine.fetchAsset(id: bmTemp.id)?.hasAttachedVideoFile == true)
        // A manual release must also skip the item that is currently playing and report it.
        let manualWhilePlaying = try await engine.releaseBookmarkLocalVideos(assetIDs: [bmTemp.id])
        #expect(manualWhilePlaying.releasedAssetIDs.isEmpty)
        #expect(manualWhilePlaying.skippedPlayingCount == 1)
        #expect(try await engine.fetchAsset(id: bmTemp.id)?.hasAttachedVideoFile == true)
        await engine.endPlaybackLease(lease)
        let afterEvict = try await engine.evictCacheNow()
        #expect(afterEvict.reclaimableVideoCount == 0)
        #expect(afterEvict.downloadedVideoCount == 1)

        let evictedAsset = try #require(try await engine.fetchAsset(id: bmTemp.id))
        let survivingPinned = try #require(try await engine.fetchAsset(id: bmPinned.id))
        #expect(evictedAsset.hasAttachedVideoFile == false)
        #expect(survivingPinned.hasAttachedVideoFile == true)
    }

    // MARK: - AC-3: Auth Cookie Sanitization, Domain Filtering & RAII EphemeralCookieFile

    @Test("VideoAuthCookieCodec sanitizes injection characters, enforces domain allowlist, and EphemeralCookieFile zeroes + unlinks")
    func videoAuthCookiesAndEphemeralRAII() throws {
        #expect(VideoAuthPlatform.bilibili.vaultKey == "video.auth.session.bilibili.v1")
        #expect(VideoAuthPlatform.youtube.vaultKey == "video.auth.session.youtube.v1")
        #expect(VideoAuthPlatform.douyin.vaultKey == "video.auth.session.douyin.v1")

        #expect(VideoAuthCookieCodec.sanitizeToken("abc\r\nX-Injected:\t1\0") == "abcX-Injected:1")

        let mixed = [
            VideoCookieEntry(domain: ".bilibili.com", name: "SESSDATA", value: "tok123\r\n"),
            VideoCookieEntry(domain: ".evil.example.com", name: "SESSDATA", value: "spoofed"),
            VideoCookieEntry(domain: ".bilibili.com", expires: 1, name: "EXPIRED", value: "old")
        ]
        let filtered = VideoAuthCookieCodec.filterCookies(mixed, for: .bilibili)
        #expect(filtered.count == 2)
        #expect(filtered.allSatisfy { !$0.domain.contains("evil") })
        #expect(VideoAuthCookieCodec.hasAuthenticatedCookies(for: .bilibili, cookies: filtered))

        let header = VideoAuthCookieCodec.buildHTTPCookieHeader(cookies: filtered, host: "api.bilibili.com", nowUnix: 100)
        #expect(header == "SESSDATA=tok123")

        // Verify RAII EphemeralCookieFile creates 0600 file and unlinks on cleanup()
        let dir = try makeTempDir(prefix: "charkle-ck-raii")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ephemeral = try EphemeralCookieFile(cookies: filtered, in: dir)
        let path = ephemeral.url.path
        #expect(FileManager.default.fileExists(atPath: path))
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let content = try String(contentsOf: ephemeral.url, encoding: .utf8)
        #expect(content.contains("# Netscape HTTP Cookie File"))
        #expect(content.contains("SESSDATA\ttok123"))

        ephemeral.cleanup()
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    // MARK: - AC-4: Toolchain Security Guards & Bilibili / YouTube Quality Probing

    @Test("VideoToolchainManager enforces HTTPS, SHA-256 verification, Mach-O/script magic, release asset selection, and Zip-Slip guard")
    func toolchainSecurityGuards() throws {
        // HTTPS enforcement
        #expect(VideoToolchainManager.isHTTPSURL("https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos"))
        #expect(!VideoToolchainManager.isHTTPSURL("http://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos"))
        #expect(!VideoToolchainManager.isHTTPSURL("file:///tmp/yt-dlp"))

        // SHA-256 extraction & verification
        let sample = Data("charkle-tool-payload".utf8)
        let expectedHash = SHA256.hash(data: sample).map { String(format: "%02x", $0) }.joined()
        #expect(VideoToolchainManager.extractSHA256FromDigest("sha256:\(expectedHash.uppercased())") == expectedHash)
        let sumsText = "\(expectedHash)  yt-dlp_macos\n0000000000000000000000000000000000000000000000000000000000000000  other.bin\n"
        #expect(VideoToolchainManager.extractSHA256(fromSumsText: sumsText, assetName: "yt-dlp_macos") == expectedHash)
        #expect(VideoToolchainManager.verifySHA256(data: sample, expectedHex: expectedHash))
        #expect(!VideoToolchainManager.verifySHA256(data: sample, expectedHex: String(repeating: "0", count: 64)))

        // Mach-O / script magic check rejects HTML error payloads
        let machO64 = Data([0xCF, 0xFA, 0xED, 0xFE, 0x00, 0x00, 0x00, 0x00])
        let shebang = Data("#!/usr/bin/env python3\n".utf8)
        let htmlError = Data("<html><body>404 Not Found</body></html>".utf8)
        #expect(VideoToolchainManager.isValidMacOSExecutableHeader(machO64))
        #expect(VideoToolchainManager.isValidMacOSExecutableHeader(shebang))
        #expect(!VideoToolchainManager.isValidMacOSExecutableHeader(htmlError))

        // Zip-Slip guard
        #expect(VideoToolchainManager.isSafeArchiveEntryPath("ffmpeg"))
        #expect(VideoToolchainManager.isSafeArchiveEntryPath("bin/ffmpeg"))
        #expect(!VideoToolchainManager.isSafeArchiveEntryPath("../escape"))
        #expect(!VideoToolchainManager.isSafeArchiveEntryPath("/etc/passwd"))

        // Release asset selector chooses yt-dlp_macos
        let chosen = VideoToolchainManager.selectMacOSYtDlpAsset(from: [
            GitHubToolReleaseAsset(name: "yt-dlp.exe", browserDownloadURL: "https://github.com/yt-dlp/yt-dlp/releases/download/1/yt-dlp.exe"),
            GitHubToolReleaseAsset(name: "yt-dlp_macos", browserDownloadURL: "https://github.com/yt-dlp/yt-dlp/releases/download/1/yt-dlp_macos")
        ])
        #expect(chosen?.name == "yt-dlp_macos")
    }

    @Test("VideoDownloadProber parses Bilibili qn/login/VIP/H.264/DASH tiers and YouTube height buckets deterministically")
    func multiSourceQualityProbing() {
        let biliPayload: [String: Any] = [
            "accept_quality": [120, 112, 80, 64],
            "accept_description": ["4K 超清", "1080P+ 高码率", "1080P 高清", "720P 清晰"],
            "dash": [
                "video": [
                    ["id": 80, "height": 1080, "codecid": 12, "bandwidth": 2_000_000, "baseUrl": "https://cdn.example/hevc.m4s"],
                    ["id": 80, "height": 1080, "codecid": 7, "bandwidth": 2_200_000, "baseUrl": "https://cdn.example/avc.m4s"],
                    ["id": 64, "height": 720, "codecid": 7, "bandwidth": 1_200_000, "baseUrl": "https://cdn.example/720.m4s"]
                ],
                "audio": [
                    ["id": 30280, "bandwidth": 192_000, "baseUrl": "https://cdn.example/audio.m4s"]
                ]
            ]
        ]

        // Guest: 1080P requiresLogin, 4K & 1080P+ requireVIP, H.264 preferred over HEVC for qn=80
        let guestOpts = VideoDownloadProber.buildBilibiliQualityOptions(
            playurlData: biliPayload,
            isSignedIn: false,
            isVIP: false,
            durationSeconds: 100
        )
        let qn80 = guestOpts.first(where: { $0.bilibiliQN == 80 })
        #expect(qn80?.requiresLogin == true)
        #expect(qn80?.requiresFFmpeg == true)
        #expect(qn80?.codec == "H.264")
        let qn120 = guestOpts.first(where: { $0.bilibiliQN == 120 })
        #expect(qn120?.requiresVIP == true)
        let qn64 = guestOpts.first(where: { $0.bilibiliQN == 64 })
        #expect(qn64?.requiresLogin == false)

        // YouTube height bucket deduplication & ordering
        let ytFormats: [[String: Any]] = [
            ["format_id": "313", "height": 2160, "vcodec": "vp9", "acodec": "none", "ext": "webm", "fps": 60, "filesize": 50_000_000],
            ["format_id": "137", "height": 1080, "vcodec": "avc1.640028", "acodec": "none", "ext": "mp4", "fps": 30, "filesize": 18_000_000],
            ["format_id": "248", "height": 1080, "vcodec": "vp9", "acodec": "none", "ext": "webm", "fps": 30, "filesize": 15_000_000],
            ["format_id": "22", "height": 720, "vcodec": "avc1.64001F", "acodec": "mp4a.40.2", "ext": "mp4", "fps": 30, "filesize": 8_000_000]
        ]
        let ytOpts = VideoDownloadProber.buildYouTubeQualityOptions(ytDlpFormats: ytFormats)
        #expect(ytOpts.map(\.height) == [2160, 1080, 720])
        #expect(ytOpts[0].requiresYtDlp == true && ytOpts[0].requiresFFmpeg == true)
        #expect(ytOpts[1].codec == "H.264")
        #expect(ytOpts[2].isAudioVideoMuxed == true)
    }

    // MARK: - AC-5 & AC-6: Quick Look Modes, 8-Format Rules, Default-Paused Video & WebView Teardown

    @Test("QuickLookPreviewPreferences defaults to fillLeft + paused video, classifies all 8 formats, and resolves per-format overrides")
    func quickLookPreviewPreferencesAndDefaultPaused() throws {
        var prefs = QuickLookPreviewPreferences()
        #expect(prefs.globalMode == .fillLeft)
        #expect(prefs.autoPlayVideo == false)
        #expect(QuickLookFormatKey.allCases.count == 8)

        let videoBm = makeSampleVideoBookmark()
        let localVid = AssetRecord(title: "Demo", fileName: "demo.mp4", mediaKind: .video, mimeType: "video/mp4")
        let img = AssetRecord(title: "Pic", fileName: "pic.png", mediaKind: .image, mimeType: "image/png")
        let doc = AssetRecord(title: "Doc", fileName: "spec.pdf", mediaKind: .document, mimeType: "application/pdf")

        #expect(QuickLookFormatKey.classify(videoBm) == .videoBookmark)
        #expect(QuickLookFormatKey.classify(localVid) == .localVideo)
        #expect(QuickLookFormatKey.classify(img) == .image)
        #expect(QuickLookFormatKey.classify(doc) == .document)

        #expect(prefs.resolvedMode(for: videoBm) == .fillLeft)
        prefs.setRule(.cinema, for: .videoBookmark)
        #expect(prefs.resolvedMode(for: videoBm) == .cinema)
        #expect(prefs.resolvedMode(for: img) == .fillLeft)

        prefs.globalMode = .cinema
        prefs.setRule(.fillLeft, for: .document)
        #expect(prefs.resolvedMode(for: img) == .cinema)
        #expect(prefs.resolvedMode(for: doc) == .fillLeft)

        // Embedded HTML defaults to autoplay=0 when autoPlay == false
        let ytEmbed = try #require(VideoPlatformResolver.embedPlayer(for: URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!))
        let pausedHTML = VideoPlatformResolver.embedHTML(for: ytEmbed, autoPlay: false).html
        let playingHTML = VideoPlatformResolver.embedHTML(for: ytEmbed, autoPlay: true).html
        #expect(pausedHTML.contains("autoplay=0"))
        #expect(!pausedHTML.contains("allow=\"accelerometer; autoplay;"))
        #expect(playingHTML.contains("autoplay=1"))
    }

    @Test("VideoPlatformLoginSheet tears down WKWebView cleanly and Quick Look players default to paused")
    func structuralPlaybackAndWebViewTeardownContracts() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let loginSource = try String(
            contentsOf: repoRoot.appending(path: "Sources/CharkleApp/Views/Video/VideoPlatformLoginSheet.swift"),
            encoding: .utf8
        )
        #expect(loginSource.contains("stopLoading()"))
        #expect(loginSource.contains("loadHTMLString(\"\", baseURL: nil)"))
        #expect(loginSource.contains("navigationDelegate = nil"))
        #expect(loginSource.contains("nonPersistent()"))

        let qlSource = try String(
            contentsOf: repoRoot.appending(path: "Sources/CharkleApp/Views/QuickLookOverlayView.swift"),
            encoding: .utf8
        )
        #expect(qlSource.contains("var autoPlay: Bool = false"))

        let filmstripSource = try String(
            contentsOf: repoRoot.appending(path: "Sources/CharkleApp/Views/GalleryFilmstripView.swift"),
            encoding: .utf8
        )
        #expect(filmstripSource.contains("autoPlayVideo: Bool = false"))
    }

    @Test("SyncFields.diff and SyncFields.merge round-trip videoClipAnnotations losslessly with Cocoa epoch and uppercase UUID")
    func syncFieldsDiffAndMergeRoundTrip() throws {
        let base = makeSampleVideoBookmark()
        var annotated = base
        let clipID = UUID()
        let created = Date(timeIntervalSinceReferenceDate: 786_000_000.0)
        var rich = annotated.richMetadata ?? AssetRichMetadata()
        rich.videoClipAnnotations = [
            VideoClipAnnotation(
                id: clipID.uuidString.lowercased(),
                startSeconds: 12.0,
                endSeconds: 26.0,
                title: "运镜转场",
                note: "霓虹打光参考",
                colorHex: "#2A60E0",
                hasThumbnail: true,
                createdAt: created,
                updatedAt: created
            )
        ]
        annotated.richMetadata = rich

        let delta = try SyncFields.diff(annotated, base, excluding: AssetChanges.excluded)
        let richBytes = try #require(delta["richMetadata"])
        let richJSON = try #require(String(data: richBytes, encoding: .utf8))
        #expect(richJSON.contains("\"videoClipAnnotations\""))
        #expect(richJSON.contains(clipID.uuidString.uppercased()))
        #expect(richJSON.contains("786000000"))

        var clocks = SyncClocks()
        let merged = try SyncFields.merge(
            delta,
            into: base,
            excluding: AssetChanges.excluded,
            stamp: SyncStamp(time: 1000, device: "win-device"),
            clocks: &clocks
        )
        #expect(merged.videoClipAnnotations.count == 1)
        let restored = try #require(merged.videoClipAnnotations.first)
        #expect(restored.id == clipID.uuidString.uppercased())
        #expect(restored.startSeconds == 12.0)
        #expect(restored.endSeconds == 26.0)
        #expect(restored.title == "运镜转场")
        #expect(restored.note == "霓虹打光参考")
        #expect(restored.colorHex == "#2A60E0")
        #expect(abs(restored.createdAt.timeIntervalSinceReferenceDate - 786_000_000.0) < 0.001)
    }

    @Test("LiveCharkleEngine.resolveDuplicateGroups merges videoClipAnnotations losslessly onto keeper with hasThumbnail cleared")
    func endToEndDedupMergesClipAnnotations() async throws {
        let root = try makeTempDir(prefix: "charkle-dedup-clips")
        defer { try? FileManager.default.removeItem(at: root) }

        let engine = try BackendFixture.makeEngine(root)
        let v1 = try makeFakeMP4File(in: root, name: "keeper.mp4", bytes: 20_000)
        let v2 = try makeFakeMP4File(in: root, name: "dup.mp4", bytes: 18_000)
        let imported = try await engine.ingest([.fileURL(v1), .fileURL(v2)], targetFolderID: nil, targetBoardID: nil)
        #expect(imported.count == 2)
        let keeper = imported[0]
        let dup = imported[1]
        let thumb = try makeTestJPEGData(width: 640, height: 360)

        _ = try await engine.upsertVideoClipAnnotation(
            assetID: keeper.id,
            input: VideoClipAnnotationInput(startSeconds: 2, endSeconds: 6, title: "原片片段"),
            thumbnailData: thumb
        )
        _ = try await engine.upsertVideoClipAnnotation(
            assetID: dup.id,
            input: VideoClipAnnotationInput(startSeconds: 10, endSeconds: 18, title: "副本独有片段", note: "保留此镜头"),
            thumbnailData: thumb
        )

        let plan = DeduplicationResolutionPlan(
            keepAssetID: keeper.id,
            removeAssetIDs: [dup.id]
        )
        let result = try await engine.resolveDuplicateGroups([plan], disposal: .moveToTrash, mergeMetadata: true)
        #expect(result.resolvedGroupCount == 1)
        #expect(result.removedAssetCount == 1)

        let updatedKeeper = try #require(try await engine.fetchAsset(id: keeper.id))
        #expect(updatedKeeper.videoClipAnnotations.count == 2)
        let ownClip = updatedKeeper.videoClipAnnotations.first(where: { $0.title == "原片片段" })
        let copiedClip = updatedKeeper.videoClipAnnotations.first(where: { $0.title == "副本独有片段" })
        #expect(ownClip?.hasThumbnail == true)
        #expect(copiedClip?.hasThumbnail == false)
        #expect(copiedClip?.note == "保留此镜头")
    }

    @Test("Two devices merge independent clips and keep one remote original as a bookmark is downloaded and released")
    func bookmarkAndClipSync() async throws {
        let root = try makeTempDir(prefix: "charkle-bookmark-sync")
        defer { try? FileManager.default.removeItem(at: root) }
        let drive = InMemoryDriveTransport()
        let media = try MediaPipeline(directory: root.appending(path: "first"))
        let first = LiveCharkleEngine(database: try LibraryDatabase(), media: media, transport: drive)
        let second = try BackendFixture.makeEngine(root.appending(path: "second"), transport: drive)
        var config = BackendFixture.syncConfig()
        config.syncThumbnails = false
        try await first.saveSyncConfig(config)
        try await second.saveSyncConfig(config)
        let bookmark = makeSampleVideoBookmark(title: "Bookmark")
        let stub = root.appending(path: "Bookmark.md")
        try Data("original bookmark stub".utf8).write(to: stub)
        var record = bookmark
        let digest = try MediaPipeline.digests(stub)
        record.contentHash = digest.sha256
        record.fileSizeBytes = digest.bytes
        _ = try media.installOriginal(stub, for: record)
        let initial = record
        try await first.database.transaction { _ = try $0.saveAssetLocally(initial) }
        _ = try await first.syncNow()
        _ = try await second.syncNow()
        let initialID = try #require(try await first.fetchAsset(id: record.id)?.driveFileID)

        let clipA = try await first.upsertVideoClipAnnotation(
            assetID: record.id, input: VideoClipAnnotationInput(startSeconds: 1, endSeconds: 3, title: "First")
        )
        _ = try await second.upsertVideoClipAnnotation(
            assetID: record.id, input: VideoClipAnnotationInput(startSeconds: 3, endSeconds: 5, title: "Second")
        )
        _ = try await first.syncNow()
        _ = try await second.syncNow()
        _ = try await first.syncNow()
        #expect(try await first.fetchAsset(id: record.id)?.videoClipAnnotations.map(\.title) == ["First", "Second"])
        let firstClipID = try #require(clipA.videoClipAnnotations.first.flatMap { UUID(uuidString: $0.id) })
        _ = try await second.deleteVideoClipAnnotation(assetID: record.id, clipID: firstClipID)

        let video = try makeFakeMP4File(in: root, name: "attached.mp4")
        _ = try await first.attachVideoFileToBookmark(assetID: record.id, fileURL: video)
        _ = try await first.syncNow()
        _ = try await second.syncNow()
        _ = try await first.syncNow()
        #expect(try await first.fetchAsset(id: record.id)?.videoClipAnnotations.map(\.title) == ["Second"])
        #expect(try await second.fetchAsset(id: record.id)?.mediaKind == .webBookmark)

        _ = try await first.releaseBookmarkLocalVideos(assetIDs: [record.id])
        _ = try await first.syncNow()
        _ = try await second.syncNow()
        let finalID = try #require(try await first.fetchAsset(id: record.id)?.driveFileID)
        let library = try await drive.findOrCreateFolder(named: "Charkle", parentID: DriveFiles.rootID)
        let inbox = try await drive.findOrCreateFolder(named: "Inbox", parentID: library.id)
        let originals = try await drive.listFiles(inFolderID: inbox.id)
        #expect(originals.map(\.id) == [finalID])
        #expect(!initialID.isEmpty)
        #expect(originals.first?.name.hasSuffix(".md") == true)
        let assets = try await second.fetchAssets(matching: FilterCriteria())
        #expect(assets.map(\.id) == [record.id])
        #expect(assets.first?.mediaKind == .webBookmark)
        #expect(assets.first?.hasAttachedVideoFile == false)
    }

    #if os(macOS)
    @Test("Format probing reads a child process response larger than a pipe buffer")
    func largeFormatProbeResponse() async throws {
        let root = try makeTempDir(prefix: "charkle-probe-output")
        defer { try? FileManager.default.removeItem(at: root) }
        let tool = root.appending(path: "yt-dlp")
        let payload = root.appending(path: "payload.json")
        try JSONSerialization.data(withJSONObject: [
            "formats": [["height": 360, "ext": "mp4", "vcodec": "avc1", "acodec": "mp4a"]],
            "padding": String(repeating: "x", count: 200_000)
        ]).write(to: payload)
        let script = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          printf '2026.11.01\n'
        else
          /bin/cat "$(dirname "$0")/payload.json"
        fi
        """
        try Data(script.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let asset = AssetRecord(title: "YouTube", fileName: "video.url", mediaKind: .webBookmark,
                                sourceURL: "https://www.youtube.com/")
        let options = await VideoDownloadProber.probeDownloadOptions(for: asset, managedBinDir: root, stagingDir: root)
        #expect(options.options.map(\.height) == [360])
    }
    #endif

    @Test("iOS native quality compatibility checks the container, codecs, stream and tool requirements")
    func nativeIOSQualityCompatibility() {
        let compatible = VideoQualityOption(id: "native", label: "720p", height: 720)
        for container in ["mp4", "MOV", "m4v", ""] {
            var option = compatible
            option.container = container
            option.codec = "H.264"
            #expect(option.isNativelyDownloadableAndPlayableOnIOS)
        }
        #expect(compatible.isNativelyDownloadableAndPlayableOnIOS)
        for codec in ["VP8", "vp08.00", "VP9", "vp09.00", "AV1", "av01.0.04M.08"] {
            var option = compatible
            option.codec = codec
            #expect(!option.isNativelyDownloadableAndPlayableOnIOS)
        }
        let incompatible: [WritableKeyPath<VideoQualityOption, Bool>] = [\.requiresYtDlp, \.requiresFFmpeg]
        for flag in incompatible {
            var option = compatible
            option[keyPath: flag] = true
            #expect(!option.isNativelyDownloadableAndPlayableOnIOS)
        }
        var option = compatible
        option.container = "webm"
        #expect(!option.isNativelyDownloadableAndPlayableOnIOS)
        option = compatible
        option.isAudioVideoMuxed = false
        #expect(!option.isNativelyDownloadableAndPlayableOnIOS)
        option = compatible
        option.directVideoURL = "https://cdn.example/video.M3U8?token=fixture"
        #expect(!option.isNativelyDownloadableAndPlayableOnIOS)
    }

    @Test("Bilibili progressive probing lists delivered qualities and limits cookies to Bilibili hosts")
    func bilibiliProgressiveGuestAndSignedIn() async throws {
        let bvid = "BV1xx411c7mD"
        let cookieFixture = "SESSDATA=fixture"
        let partCID = try #require(VideoPlatformResolver.bilibiliCID(
            in: ["cid": 111, "pages": [["page": 2, "cid": 222]]], part: 2
        ))

        for signedIn in [false, true] {
            let options = await VideoDownloadProber.probeBilibiliProgressiveOptions(
                bvid: bvid, cid: partCID, isSignedIn: signedIn,
                wbiKeys: (imgKey: String(repeating: "a", count: 32), subKey: String(repeating: "b", count: 32)),
                cookieHeader: { host in host == "api.bilibili.com" && signedIn ? cookieFixture : nil }
            ) { request in
                let url = try #require(request.url)
                #expect(url.host() == "api.bilibili.com")
                #expect(url.path == "/x/player/wbi/playurl")
                let correctCookie = request.value(forHTTPHeaderField: "Cookie") == (signedIn ? cookieFixture : nil)
                #expect(correctCookie)
                #expect(!request.httpShouldHandleCookies)
                let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                #expect(query.first { $0.name == "fnval" }?.value == "1")
                #expect(query.first { $0.name == "cid" }?.value == "222")
                #expect(query.first { $0.name == "w_rid" }?.value != nil)
                let qn = try #require(query.first { $0.name == "qn" }?.value.flatMap { Int($0) })
                if !signedIn { #expect(qn != 80) }
                // The response advertises 16 but actually sends 32. Keep only exactly delivered choices.
                let deliveredQN = qn == 16 ? 32 : qn
                return Data("""
                    {"code":0,"data":{"quality":\(deliveredQN),"accept_quality":[80,64,32,16],"format":"mp4",
                    "video_codecid":7,"durl":[{"url":"https://cdn.example/\(deliveredQN).mp4","size":4242}]}}
                    """.utf8)
            }
            #expect(options.map(\.bilibiliQN) == [80, 64, 32])
            #expect(options.allSatisfy { $0.isNativelyDownloadableAndPlayableOnIOS })
            #expect(options.first?.requiresLogin == !signedIn)
            #expect(options.first?.directVideoURL == (signedIn ? "https://cdn.example/80.mp4" : nil))
            #expect(options.dropFirst().allSatisfy { $0.directVideoURL != nil && $0.estimatedBytes == 4242 })
        }

        for raw in ["https://cdn.example/playurl", "https://bilibili.com.example/playurl", "http://api.bilibili.com/playurl"] {
            let url = try #require(URL(string: raw))
            let request = VideoDownloadProber.bilibiliProgressiveRequest(url: url, bvid: bvid) { _ in
                Issue.record("Must not read the cookie header for this URL")
                return cookieFixture
            }
            let hasCookie = request.value(forHTTPHeaderField: "Cookie") != nil
            #expect(!hasCookie)
        }

        let multipart = Data("""
            {"code":0,"data":{"quality":64,"format":"mp4","durl":[
            {"url":"https://cdn.example/1.mp4"},{"url":"https://cdn.example/2.mp4"}]}}
            """.utf8)
        #expect(VideoDownloadProber.buildBilibiliProgressiveOption(playurlResponse: multipart, requestedQN: 64) == nil)
    }

    @Test("Bilibili progressive resolution refreshes the CID when the part or video changes")
    func nativeBilibiliProgressivePartResolution() async throws {
        let bvid = "BV1xx411c7mD"
        let otherBVID = "BV0123456789"
        let storedWatchURL = "https://www.bilibili.com/video/\(bvid)?p=2"
        let session = nativeVideoFixtureSession()
        defer { session.invalidateAndCancel() }
        let cases: [(String, String, Int64)] = [
            (storedWatchURL, bvid, 999),
            ("https://www.bilibili.com/video/\(bvid)?p=1", bvid, 111),
            ("https://www.bilibili.com/video/\(bvid)", bvid, 111),
            ("https://www.bilibili.com/video/\(otherBVID)?p=1", otherBVID, 333),
            ("https://b23.tv/fixture?p=1", bvid, 111),
            ("https://b23.tv/fixture", bvid, 999)
        ]
        for (watchURL, expectedBVID, expectedCID) in cases {
            let resolved = try #require(await VideoPlatformResolver.resolveBilibiliProgressiveIDs(
                bvid: bvid, cid: 999, storedWatchURL: storedWatchURL, watchURL: watchURL,
                session: session, validateURL: VideoNetworkSafety.isAllowedPublicURL
            ))
            #expect(resolved.bvid == expectedBVID)
            #expect(resolved.cid == expectedCID)
        }
        let blocked = await VideoPlatformResolver.resolveBilibiliProgressiveIDs(
            bvid: bvid, cid: 999, storedWatchURL: storedWatchURL, watchURL: "https://b23.tv/fixture",
            session: session, validateURL: { $0.host() != "b23.tv" }
        )
        #expect(blocked == nil)
    }

    @Test("Native media requests attach stored credentials only to matching HTTPS URLs")
    func nativeVideoCookieURLScope() throws {
        let cookies = [
            VideoCookieEntry(domain: "www.douyin.com", includeSubdomains: false, path: "/media",
                             name: "secure_fixture", value: "synthetic-value"),
            VideoCookieEntry(domain: ".douyin.com", path: "/media", secure: false,
                             name: "regular_fixture", value: "synthetic-value"),
            VideoCookieEntry(domain: "third-party.example", name: "unrelated_fixture", value: "synthetic-value")
        ]
        let cases: [(String, Bool, Set<String>)] = [
            ("https://www.douyin.com/media/video", true, ["secure_fixture", "regular_fixture"]),
            ("https://v.douyin.com/media/video", true, ["regular_fixture"]),
            ("https://www.douyin.com/media-other/video", true, []),
            ("http://www.douyin.com/media/video", false, []),
            ("https://www.douyin.com.third-party.example/media/video", false, []),
            ("https://third-party.example/media/video", false, [])
        ]
        for (raw, shouldReadVault, expectedNames) in cases {
            let url = try #require(URL(string: raw))
            var didReadVault = false
            let request = VideoDownloadProber.nativeVideoRequest(url: url, platform: .douyin, referer: "") { platform, url in
                VideoAuthVaultStore.cookieHeader(for: platform, requestURL: url) {
                    didReadVault = true
                    return cookies
                }
            }
            let names = request.value(forHTTPHeaderField: "Cookie")?.split(separator: ";").compactMap {
                $0.split(separator: "=", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces)
            } ?? []
            #expect(!request.httpShouldHandleCookies)
            #expect(didReadVault == shouldReadVault)
            #expect(Set(names) == expectedNames)
        }
    }

    @Test("Native direct-link probing skips 404s and redirected pages before selecting an extensionless MP4")
    func nativeDirectLinkProbeChecksResponseAndSignature() async throws {
        let baseURL = "https://cdn.example"
        let candidates = ["/dead.mp4", "/redirect.mp4", "/disguised.mp4", "/play", "/later.mp4"].map { baseURL + $0 }
        var checkedPaths: [String] = []
        let option = await VideoDownloadProber.probeNativeWebCandidates(
            candidates, platform: .douyin, referer: DouyinURLParser.referer,
            validateURL: VideoNetworkSafety.isAllowedPublicURL
        ) { request in
            let url = try #require(request.url)
            checkedPaths.append(url.path)
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-63")
            let mp4Prefix = Data([0, 0, 0, 20]) + Data("ftypmp42".utf8) + Data([0, 0, 0, 0]) + Data("isom".utf8)
            let responseURL = url.path == "/redirect.mp4" ? url.deletingLastPathComponent().appending(path: "login") : url
            let (status, mime, prefix): (Int, String, Data) = switch url.path {
            case "/dead.mp4": (404, "video/mp4", mp4Prefix)
            case "/redirect.mp4": (200, "text/html", Data("<html>Login required</html>".utf8))
            case "/disguised.mp4": (200, "video/mp4", Data("<html>Access denied</html>".utf8))
            default: (206, "application/octet-stream", mp4Prefix)
            }
            let response = HTTPURLResponse(url: responseURL, statusCode: status, httpVersion: nil, headerFields: [
                "Content-Type": mime, "Content-Range": "bytes 0-19/1000"
            ])
            return (prefix, response)
        }
        #expect(checkedPaths == ["/dead.mp4", "/redirect.mp4", "/disguised.mp4", "/play"])
        #expect(option?.container == "mp4")
        #expect(option?.estimatedBytes == 1000)
        #expect(option?.directVideoURL == baseURL + "/play")
    }

    @Test("Native download rejects empty, incomplete and non-video responses before installing")
    func nativeDownloadRejectsInvalidFiles() async throws {
        let root = try makeTempDir(prefix: "charkle-native-download")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try #require(URL(string: "https://8.8.8.8/video"))
        let destination = root.appending(path: "offline.mp4")
        let temporary = root.appending(path: "session.tmp")
        let html = Data("<html>Access denied</html>".utf8)
        let cases: [(Int, [String: String], Data, String)] = [
            (204, [:], Data(), "视频为空或下载不完整"),
            (200, ["Content-Type": "video/mp4", "Content-Length": "1000"], html, "视频为空或下载不完整"),
            (200, ["Content-Type": "application/octet-stream"], html, "无法播放或没有视频轨道"),
            (206, ["Content-Type": "video/mp4", "Content-Range": "bytes 0-24/1000"], html, "部分视频内容"),
            (403, [:], Data(), "视频链接可能已过期"),
            (410, [:], Data(), "视频链接可能已过期")
        ]
        for (status, headers, body, message) in cases {
            try body.write(to: temporary)
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
            do {
                try await VideoDownloadProber.downloadNativeFile(URLRequest(url: url), to: destination) { _ in
                    (temporary, response)
                }
                Issue.record("Expected native download validation to fail for HTTP \(status)")
            } catch let error as VideoPlatformDownloadError {
                #expect(error.localizedDescription.contains(message), "HTTP \(status): \(error.localizedDescription)")
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }

    @Test("Native download installs a playable MP4 and preserves cancellation on transfer errors")
    func nativeDownloadAcceptsPlayableFile() async throws {
        let root = try makeTempDir(prefix: "charkle-native-playable")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try #require(URL(string: "https://8.8.8.8/video"))
        let request = URLRequest(url: url)
        let destination = root.appending(path: "offline.mp4")
        await #expect(throws: CancellationError.self) {
            try await VideoDownloadProber.downloadNativeFile(request, to: destination) { _ in
                throw URLError(.cancelled, userInfo: [NSURLErrorFailingURLErrorKey: url])
            }
        }
        do {
            try await VideoDownloadProber.downloadNativeFile(request, to: destination) { _ in
                throw URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: url])
            }
            Issue.record("Expected timeout to be reported as a download failure")
        } catch let error as VideoPlatformDownloadError {
            #expect(error.localizedDescription.contains("请检查网络连接后重试"))
            #expect(!error.localizedDescription.contains(url.absoluteString))
        }

        let source = root.appending(path: "fixture.mp4")
        let writer = try AVAssetWriter(outputURL: source, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 32, AVVideoHeightKey: 32
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 32, kCVPixelBufferHeightKey as String: 32
        ])
        try #require(writer.canAdd(input))
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let pool = try #require(adaptor.pixelBufferPool)
        var buffer: CVPixelBuffer?
        try #require(CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess)
        try #require(input.isReadyForMoreMediaData)
        try #require(adaptor.append(try #require(buffer), withPresentationTime: .zero))
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 24))
        await writer.finishWriting()
        try #require(writer.status == .completed)

        let data = try Data(contentsOf: source)
        let temporary = root.appending(path: "session.tmp")
        try FileManager.default.moveItem(at: source, to: temporary)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
            "Content-Type": "video/mp4", "Content-Length": "\(data.count)"
        ]))
        try await VideoDownloadProber.downloadNativeFile(request, to: destination) { _ in (temporary, response) }
        #expect(try Data(contentsOf: destination) == data)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["offline.mp4"])
    }

    @Test("Native YouTube probing skips cipher-only clients and keeps the issuing client's user agent")
    func nativeYouTubeProbeUsesMatchingUserAgent() async throws {
        let session = nativeVideoFixtureSession()
        defer { session.invalidateAndCancel() }
        let options = await VideoPlatformResolver.fetchNativeYouTubeQualityOptions(videoID: "fixture1234", session: session)
        let option = try #require(options.first)
        #expect(options.map(\.height) == [360])
        let directURL = try #require(option.directVideoURL.flatMap { URL(string: $0) })
        let userAgent = try #require(option.directVideoUserAgent)
        #expect(userAgent.contains("com.google.android.youtube"))
        let request = VideoDownloadProber.nativeVideoRequest(
            url: directURL, platform: .youtube, referer: "", userAgent: userAgent, cookieHeader: { _, _ in nil }
        )
        #expect(request.value(forHTTPHeaderField: "User-Agent") == userAgent)
    }

    private func nativeVideoFixtureSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NativeVideoFixtureHTTP.self]
        return URLSession(configuration: configuration)
    }

    @Test("YouTube native probing keeps only real progressive MP4 options")
    func youtubeNativeProgressiveOptionsOnly() {
        let playable: [String: Any] = [
            "height": 720, "mimeType": "video/mp4; codecs=\"avc1.64001F, mp4a.40.2\"",
            "url": "https://cdn.example/playback"
        ]
        let unsupported: [[String: Any]] = [
            ["height": 720, "fps": 240, "mimeType": "video/mp4; codecs=\"av01.0.04M.08\"", "url": "https://cdn.example/av1.mp4"],
            ["height": 480, "mimeType": "video/webm", "url": "https://cdn.example/video.webm"],
            ["height": 360, "mimeType": "video/mp4", "signatureCipher": "fixture"],
            ["height": 240, "mimeType": "video/mp4", "url": "https://cdn.example/stream.m3u8"]
        ]
        let adaptive = [["height": 1080, "mimeType": "video/mp4", "url": "https://cdn.example/adaptive.mp4"]] as [[String: Any]]
        let options = VideoDownloadProber.buildYouTubeInnerTubeQualityOptions(
            playerResponse: ["streamingData": ["formats": unsupported + [playable], "adaptiveFormats": adaptive]],
            nativeOnly: true
        )
        #expect(options.map(\.height) == [720])
        #expect(options.first?.directVideoURL == "https://cdn.example/playback")
        #expect(options.first?.isNativelyDownloadableAndPlayableOnIOS == true)
        #expect(VideoDownloadProber.buildYouTubeInnerTubeQualityOptions(
            playerResponse: ["streamingData": ["formats": unsupported, "adaptiveFormats": adaptive]],
            nativeOnly: true
        ).isEmpty)
        #expect(VideoDownloadProber.buildYouTubeInnerTubeQualityOptions(playerResponse: [:], nativeOnly: true).isEmpty)
    }

    @Test("YouTube keeps 4320p and requires yt-dlp for a progressive entry without a direct URL")
    func youtubeQualityWithoutDirectURL() {
        let sample: [String: Any] = ["streamingData": [
            "formats": [["height": 720, "mimeType": "video/mp4", "signatureCipher": "fixture"]],
            "adaptiveFormats": [["height": 4320, "mimeType": "video/webm"]]
        ]]
        let options = VideoDownloadProber.buildYouTubeInnerTubeQualityOptions(playerResponse: sample)
        #expect(options.map(\.height) == [4320, 720])
        #expect(options.first?.formatSelector?.contains("4320") == true)
        #expect(options.last?.directVideoURL == nil)
        #expect(options.last?.requiresYtDlp == true)
        #expect(options.last?.requiresFFmpeg == false)
    }

    @Test("YouTube InnerTube quality parser deduplicates buckets with video+audio size summing and parseTimestamp handles formats")
    func innerTubeQualityProbingAndTimestampParsing() {
        let payload: [String: Any] = [
            "videoDetails": ["lengthSeconds": "100"],
            "streamingData": [
                "formats": [
                    ["height": 720, "fps": 30, "mimeType": "video/mp4; codecs=\"avc1.64001F, mp4a.40.2\"", "contentLength": "9000000", "url": "https://cdn.example/720.mp4"]
                ],
                "adaptiveFormats": [
                    ["height": 2160, "fps": 60, "mimeType": "video/webm; codecs=\"vp9\"", "contentLength": "40000000"],
                    ["height": 1080, "fps": 30, "mimeType": "video/mp4; codecs=\"avc1.640028\"", "contentLength": "18000000"],
                    ["mimeType": "audio/mp4; codecs=\"mp4a.40.2\"", "contentLength": "2000000"]
                ]
            ]
        ]

        let opts = VideoDownloadProber.buildYouTubeInnerTubeQualityOptions(playerResponse: payload)
        #expect(opts.map(\.height) == [2160, 1080, 720])
        #expect(opts[0].estimatedBytes == 42_000_000)
        #expect(opts[0].requiresYtDlp == true && opts[0].requiresFFmpeg == true)
        #expect(opts[1].codec == "H.264" && opts[1].estimatedBytes == 20_000_000)
        #expect(opts[2].isAudioVideoMuxed == true && opts[2].directVideoURL == "https://cdn.example/720.mp4")

        #expect(VideoClipAnnotation.parseTimestamp("01:25") == 85.0)
        #expect(VideoClipAnnotation.parseTimestamp("1:02:03") == 3723.0)
        #expect(VideoClipAnnotation.parseTimestamp("00:12.5") == 12.5)
        #expect(VideoClipAnnotation.parseTimestamp("42") == 42.0)
        #expect(VideoClipAnnotation.parseTimestamp("bad") == nil)
        #expect(VideoClipAnnotation.parseTimestamp("01:75") == nil)
    }

    // MARK: - AC-6: Windows f42f258 Security, Cookie, Portrait Bucketing & Document Parity Hardening

    @Test("VideoNetworkSafety blocks SSRF targets, HTTPS downgrades, and strips Cookie/Auth on cross-host redirects")
    func videoNetworkSafetyAndRedirectGuards() throws {
        // SSRF IP & hostname guards
        #expect(!VideoNetworkSafety.isPublicIPAddress("127.0.0.1"))
        #expect(!VideoNetworkSafety.isPublicIPAddress("10.0.0.8"))
        #expect(!VideoNetworkSafety.isPublicIPAddress("172.16.4.1"))
        #expect(!VideoNetworkSafety.isPublicIPAddress("192.168.1.20"))
        #expect(!VideoNetworkSafety.isPublicIPAddress("169.254.169.254"))
        #expect(!VideoNetworkSafety.isPublicIPAddress("100.64.0.1"))
        #expect(!VideoNetworkSafety.isPublicIPAddress("::1"))
        #expect(!VideoNetworkSafety.isPublicIPAddress("fe80::1"))
        #expect(!VideoNetworkSafety.isPublicIPAddress("fc00::1"))
        #expect(VideoNetworkSafety.isPublicIPAddress("1.1.1.1"))
        #expect(VideoNetworkSafety.isPublicIPAddress("2606:4700:4700::1111"))

        #expect(!VideoNetworkSafety.isAllowedPublicURL(URL(string: "http://127.0.0.1:8080/video.mp4")!))
        #expect(!VideoNetworkSafety.isAllowedPublicURL(URL(string: "http://169.254.169.254/latest/meta-data")!))
        #expect(!VideoNetworkSafety.isAllowedPublicURL(URL(string: "https://router.local/video.mp4")!))
        #expect(!VideoNetworkSafety.isAllowedPublicURL(URL(string: "file:///etc/passwd")!))
        #expect(VideoNetworkSafety.isAllowedPublicURL(URL(string: "https://api.bilibili.com/x/web-interface/nav")!))

        // Redirect policy: blocks HTTPS -> HTTP downgrade & strips Cookie across hosts
        var origReq = URLRequest(url: URL(string: "https://api.bilibili.com/x/player/playurl")!)
        origReq.setValue("SESSDATA=secret", forHTTPHeaderField: "Cookie")
        origReq.setValue("Bearer token", forHTTPHeaderField: "Authorization")

        let downgrade = URLRequest(url: URL(string: "http://api.bilibili.com/x/player/playurl")!)
        #expect(VideoNetworkSafety.sanitizedRedirectRequest(originalRequest: origReq, proposedRequest: downgrade, validateDNS: false) == nil)

        var crossHost = URLRequest(url: URL(string: "https://upos-sz-mirror.bilivideo.com/stream.m4s")!)
        crossHost.setValue("SESSDATA=secret", forHTTPHeaderField: "Cookie")
        crossHost.setValue("Bearer token", forHTTPHeaderField: "Authorization")
        let sanitizedCross = try #require(
            VideoNetworkSafety.sanitizedRedirectRequest(originalRequest: origReq, proposedRequest: crossHost, validateDNS: false)
        )
        #expect(sanitizedCross.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(sanitizedCross.value(forHTTPHeaderField: "Authorization") == nil)

        var sameOrigin = URLRequest(url: URL(string: "https://api.bilibili.com/x/player/wbi/playurl")!)
        sameOrigin.setValue("SESSDATA=secret", forHTTPHeaderField: "Cookie")
        let sanitizedSame = try #require(
            VideoNetworkSafety.sanitizedRedirectRequest(originalRequest: origReq, proposedRequest: sameOrigin, validateDNS: false)
        )
        #expect(sanitizedSame.value(forHTTPHeaderField: "Cookie") == "SESSDATA=secret")
    }

    @Test("Cookie hardening, startup sweep, Bilibili tri-state verify, yt-dlp guards, portrait bucketing, 7-day clip cap & doc parity")
    func videoAuthProberClipAndDocumentHardening() throws {
        // Control chars, expired check, host-only vs subdomain, path matching
        #expect(VideoAuthCookieCodec.sanitizeToken("abc\u{0007}\u{001B}\u{007F}def") == "abcdef")
        let hostOnly = VideoCookieEntry(domain: "www.bilibili.com", includeSubdomains: false, path: "/", name: "SESSDATA", value: "v1")
        let restrictedPath = VideoCookieEntry(domain: ".bilibili.com", includeSubdomains: true, path: "/admin", name: "ADMIN", value: "v2")
        let expiredAuth = VideoCookieEntry(domain: ".bilibili.com", includeSubdomains: true, path: "/", expires: 50, name: "SESSDATA", value: "old")

        #expect(!VideoAuthCookieCodec.hasAuthenticatedCookies(for: .bilibili, cookies: [expiredAuth], nowUnix: 100))
        #expect(VideoAuthCookieCodec.buildHTTPCookieHeader(cookies: [hostOnly, restrictedPath], host: "api.bilibili.com", requestPath: "/", nowUnix: 100) == nil)
        #expect(VideoAuthCookieCodec.buildHTTPCookieHeader(cookies: [hostOnly], host: "www.bilibili.com", requestPath: "/", nowUnix: 100) == "SESSDATA=v1")
        #expect(VideoAuthCookieCodec.buildHTTPCookieHeader(cookies: [restrictedPath], host: "api.bilibili.com", requestPath: "/admin/panel", nowUnix: 100) == "ADMIN=v2")

        // Startup stale cookie sweep
        let tempDir = try makeTempDir(prefix: "charkle-ck-sweep")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let stale1 = tempDir.appending(path: ".charkle-ck-stale.txt")
        let stale2 = tempDir.appending(path: "charkle-ck-win.txt")
        let keep = tempDir.appending(path: "keep.txt")
        try Data("secret".utf8).write(to: stale1)
        try Data("secret".utf8).write(to: stale2)
        try Data("keep".utf8).write(to: keep)
        #expect(EphemeralCookieFile.sweepStaleFiles(in: tempDir) == 2)
        #expect(!FileManager.default.fileExists(atPath: stale1.path))
        #expect(!FileManager.default.fileExists(atPath: stale2.path))
        #expect(FileManager.default.fileExists(atPath: keep.path))

        // Bilibili tri-state verification
        let okData = Data(#"{"code":0,"data":{"isLogin":true,"uname":"Creator","vipStatus":1,"vip_label":{"text":"年度大会员"}}}"#.utf8)
        let loggedOutData = Data(#"{"code":-101,"message":"账号未登录"}"#.utf8)
        let badGatewayData = Data("<html>502 Bad Gateway</html>".utf8)
        #expect(VideoAuthVaultStore.parseBilibiliNavVerifyPayload(okData) == .authenticated(displayName: "Creator", avatarURL: nil, isVIP: true, vipLabel: "年度大会员"))
        #expect(VideoAuthVaultStore.parseBilibiliNavVerifyPayload(loggedOutData) == .unauthenticated(code: -101))
        if case .networkError = VideoAuthVaultStore.parseBilibiliNavVerifyPayload(badGatewayData) {
            // expected
        } else {
            Issue.record("Expected .networkError for non-JSON error payload")
        }

        // yt-dlp selector & MIME guards
        #expect(VideoDownloadProber.isValidBilibiliVideoID("BV1xx411c7mD"))
        #expect(!VideoDownloadProber.isValidBilibiliVideoID("BV1xx;rm -rf /"))
        #expect(VideoDownloadProber.isSafeYtDlpFormatID("137"))
        #expect(!VideoDownloadProber.isSafeYtDlpFormatID("--exec=id"))
        #expect(VideoDownloadProber.isSafeYtDlpFormatSelector("bestvideo[height<=1080]+bestaudio/best[height<=1080]"))
        #expect(!VideoDownloadProber.isSafeYtDlpFormatSelector("-o /tmp/pwn"))
        #expect(!VideoDownloadProber.isSafeYtDlpFormatSelector("best; rm -rf /"))
        #expect(VideoDownloadProber.isAllowedVideoStreamContentType("video/mp4"))
        #expect(VideoDownloadProber.isAllowedVideoStreamContentType("application/octet-stream"))
        #expect(!VideoDownloadProber.isAllowedVideoStreamContentType("text/html; charset=utf-8"))

        // Portrait short-edge bucketing (1080x1920 vertical Short resolves to 1080p, not 2160p)
        let portraitOptions = VideoDownloadProber.buildYouTubeQualityOptions(ytDlpFormats: [
            ["width": 1080, "height": 1920, "vcodec": "avc1.640028", "acodec": "none", "fps": 30, "ext": "mp4"],
            ["vcodec": "none", "acodec": "mp4a.40.2", "abr": 128.0, "filesize": 1_000_000]
        ])
        #expect(portraitOptions.map(\.height) == [1080])

        // Video clip 7-day timestamp upper bound
        #expect(throws: Error.self) {
            _ = try VideoClipAnnotation.validated(
                from: VideoClipAnnotationInput(startSeconds: 0, endSeconds: VideoClipAnnotation.maxTimestampSeconds + 1, title: "Too long"),
                hasThumbnail: false
            )
        }

        // Extended document MediaKind, plain-text exclusion of RTF, and MIME parity
        for ext in ["docm", "xlsm", "xlsb", "pptm", "pps", "ppsx", "tsv", "log", "xml", "ini"] {
            #expect(MediaKind.detect(fileExtension: ext) == .document, "Expected .\(ext) to map to .document")
        }
        let rtfAsset = AssetRecord(title: "Notes", fileName: "notes.rtf", mediaKind: .document, mimeType: "application/rtf")
        let xmlAsset = AssetRecord(title: "Manifest", fileName: "manifest.xml", mediaKind: .document, mimeType: "application/xml")
        let tsvAsset = AssetRecord(title: "Table", fileName: "table.tsv", mediaKind: .document, mimeType: "text/tab-separated-values")
        #expect(!rtfAsset.isPlainTextDocument, "RTF contains control words and must not render as raw plain text")
        #expect(xmlAsset.isPlainTextDocument)
        #expect(tsvAsset.isPlainTextDocument)
        #expect(MediaPipeline.mimeType(fileName: "deck.ppsx") == "application/vnd.openxmlformats-officedocument.presentationml.slideshow")
    }
}

private final class NativeVideoFixtureHTTP: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let host = url.host() else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        var responseURL = url
        let body: String
        switch (host, url.path) {
        case ("b23.tv", "/fixture"):
            if let expanded = URL(string: "https://www.bilibili.com/video/BV1xx411c7mD?p=2") {
                responseURL = expanded
            }
            body = "{}"
        case ("api.bilibili.com", "/x/web-interface/view"):
            let bvid = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "bvid" }?.value ?? ""
            let cid = bvid == "BV1xx411c7mD" ? 111 : 333
            body = """
                {"code":0,"data":{"bvid":"\(bvid)","cid":\(cid),"pages":[{"page":1,"cid":\(cid)},{"page":2,"cid":222}]}}
                """
        case ("www.youtube.com", "/youtubei/v1/player"):
            let userAgent = request.value(forHTTPHeaderField: "User-Agent") ?? ""
            let link = userAgent.contains("com.google.android.youtube")
                ? #""url":"https://cdn.example/playback""# : #""signatureCipher":"fixture""#
            body = """
                {"streamingData":{"formats":[{"height":360,"mimeType":"video/mp4",\(link)}]}}
                """
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        guard let response = HTTPURLResponse(url: responseURL, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
