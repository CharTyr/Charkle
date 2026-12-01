package com.charkle.android

import com.charkle.android.core.AssetDto
import com.charkle.android.core.AssetRefNodeDto
import com.charkle.android.core.AutoLayoutConfigDto
import com.charkle.android.core.BoardLayoutModeDto
import com.charkle.android.core.BoardNodeDto
import com.charkle.android.core.BoardNodeKindDto
import com.charkle.android.core.BoardRectDto
import com.charkle.android.core.DriveAccountInfoDto
import com.charkle.android.core.DriveSyncConfigDto
import com.charkle.android.core.EngineEventEnvelope
import com.charkle.android.core.MoodboardDocumentDto
import com.charkle.android.core.MoodboardSummaryDto
import com.charkle.android.core.PhotoExifDto
import com.charkle.android.core.SmartFolderDto
import com.charkle.android.core.SocialPostDto
import com.charkle.android.core.SyncReportDto
import com.charkle.android.core.SyncStatusDto
import com.charkle.android.core.TagCountDto
import com.charkle.android.core.VideoDownloadProbeResultDto
import com.charkle.android.core.VideoQualityOptionDto
import com.charkle.android.core.VideoStreamPlaybackPlanDto
import com.charkle.android.core.extractChapterStartSeconds
import com.charkle.android.core.formatCompactCount
import com.charkle.android.core.formatSocialDisplayHandle
import com.charkle.android.core.formatVideoDurationText
import com.charkle.android.core.formatVideoTimestamp
import com.charkle.android.core.hasPlayableBoundVideo
import com.charkle.android.core.isAllowedVideoEmbedUrl
import com.charkle.android.core.isVideoBookmarkAsset
import com.charkle.android.core.isVideoDetailAsset
import com.charkle.android.core.parseVideoTimestamp
import com.charkle.android.core.primaryVideoAttachment
import com.charkle.android.core.resolveDetailPagerAssets
import com.charkle.android.core.sanitizeClipColorHex
import com.charkle.android.core.AssetRichMetadataDto
import org.junit.Assert.assertNull
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.decodeFromJsonElement
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalSerializationApi::class)
class CharkleModelsTest {

    private val wireJson = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        explicitNulls = false
        isLenient = true
        coerceInputValues = true
    }

    @Test
    fun moodboardWireFormatMatchesSwiftAndRustKeyedEnums() {
        val doc = MoodboardDocumentDto(
            id = "11111111-2222-3333-4444-555555555555",
            title = "光影情绪板",
            mode = BoardLayoutModeDto.autoEditorial(AutoLayoutConfigDto(columns = 2, spacing = 14.0, style = "magazine")),
            nodes = listOf(
                BoardNodeDto(
                    id = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                    kind = BoardNodeKindDto(assetRef = AssetRefNodeDto(assetId = "99999999-8888-7777-6666-555555555555")),
                    frame = BoardRectDto(10.0, 20.0, 240.0, 300.0)
                )
            )
        )
        val encoded = wireJson.encodeToString(doc)
        assertTrue(encoded.contains("\"autoEditorial\":{\"_0\":"))
        assertFalse("freeform null key must be omitted", encoded.contains("\"freeform\""))
        assertTrue(encoded.contains("\"assetRef\":{\"assetID\":\"99999999-8888-7777-6666-555555555555\""))
        assertFalse("null sibling enum variants must be omitted", encoded.contains("\"note\""))

        val decoded = wireJson.decodeFromString<MoodboardDocumentDto>(encoded)
        assertEquals("光影情绪板", decoded.title)
        assertTrue(decoded.mode.isAutoEditorial)
        assertEquals("magazine", decoded.mode.editorialConfig?.style)
        assertEquals(1, decoded.nodes.size)
        assertEquals("99999999-8888-7777-6666-555555555555", decoded.nodes[0].referencedAssetId)
    }

    @Test
    fun moodboardSummaryDecodesRustFields() {
        val raw = """
            {
              "id": "11111111-2222-3333-4444-555555555555",
              "title": "陶土釉面",
              "subtitle": "",
              "mode": {"freeform": {}},
              "itemCount": 6,
              "previewAssetIDs": ["AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"],
              "paletteHexes": ["#D4A373", "#BA6B55"],
              "pinnedOffline": true,
              "updatedAt": 780000000.0
            }
        """.trimIndent()
        val summary = wireJson.decodeFromString<MoodboardSummaryDto>(raw)
        assertEquals(6, summary.itemCount)
        assertEquals(listOf("#D4A373", "#BA6B55"), summary.paletteHexes)
        assertTrue(summary.pinnedOffline)
        assertFalse(summary.mode.isAutoEditorial)
    }

    @Test
    fun tagCountDecodesRustNameField() {
        val raw = """[{"name":"建筑光影","count":14},{"name":"minimal","count":3}]"""
        val tags = wireJson.decodeFromString<List<TagCountDto>>(raw)
        assertEquals(2, tags.size)
        assertEquals("建筑光影", tags[0].tag)
        assertEquals(14, tags[0].count)
        assertEquals("minimal", tags[1].tag)
    }

    @Test
    fun photoExifDecodesRustWireFieldNames() {
        val raw = """
            {
              "cameraMake": "Leica",
              "cameraModel": "Q3",
              "lensModel": "Summilux 28mm",
              "capturedAt": "2026-05-01T10:00:00Z",
              "exposureTime": "1/500s",
              "fNumber": 1.7,
              "iso": 200,
              "focalLengthMM": 28.0,
              "focalLength35mm": 28,
              "colorProfile": "Display P3"
            }
        """.trimIndent()
        val exif = wireJson.decodeFromString<PhotoExifDto>(raw)
        assertTrue(exif.hasMeaningfulCameraInfo)
        assertEquals("Leica", exif.cameraMake)
        assertEquals("1/500s", exif.exposureTime)
        assertEquals(1.7, exif.apertureFNumber ?: 0.0, 0.001)
        assertEquals(200, exif.isoSpeed)
        assertEquals(28.0, exif.focalLengthMm ?: 0.0, 0.001)
        assertEquals("Display P3", exif.colorSpace)
    }

    @Test
    fun socialPostDecodesBodyTextAndVideoPlatformLabels() {
        val rawPost = """
            {
              "platform": "bilibili",
              "authorName": "视觉研究",
              "authorHandle": "visual_lab",
              "bodyText": "色彩构成的黄金法则",
              "likeCount": 5000000000,
              "originalURL": "https://www.bilibili.com/video/BV1xx"
            }
        """.trimIndent()
        val post = wireJson.decodeFromString<SocialPostDto>(rawPost)
        assertEquals("色彩构成的黄金法则", post.text)
        assertEquals(5_000_000_000L, post.likeCount)
        assertEquals("https://www.bilibili.com/video/BV1xx", post.originalUrl)

        val rawAsset = """
            {
              "id": "11111111-2222-3333-4444-555555555555",
              "title": "色彩教程",
              "richMetadata": { "socialPost": $rawPost }
            }
        """.trimIndent()
        val asset = wireJson.decodeFromString<AssetDto>(rawAsset)
        assertEquals("B站 视频", asset.displayTypeLabel)
    }

    @Test
    fun syncReportAndStatusMatchRustWireContract() {
        val rawReport = """
            {
              "uploadedOps": 4,
              "downloadedOps": 9,
              "discoveredRemoteAssets": 3,
              "updatedBoards": 1,
              "reconciledRenames": 2,
              "downloadedThumbnails": 6,
              "durationSeconds": 1.42
            }
        """.trimIndent()
        val report = wireJson.decodeFromString<SyncReportDto>(rawReport)
        assertEquals(9, report.pulledOps)
        assertEquals(4, report.pushedOps)
        assertEquals(3, report.discoveredRemoteAssets)
        assertEquals(6, report.downloadedThumbnails)

        val idleStatus = wireJson.decodeFromString<SyncStatusDto>("""{"phase":"idle","pendingOpCount":0}""")
        assertFalse(idleStatus.isSyncing)

        val uploadingStatus = wireJson.decodeFromString<SyncStatusDto>(
            """{"phase":{"uploading":{"completed":2,"total":5}},"pendingOpCount":3,"account":{"email":"a@b.com","displayName":null,"source":"Google Drive"}}"""
        )
        assertTrue(uploadingStatus.isSyncing)
        assertEquals("", uploadingStatus.account?.displayName)

        val backendSyncingStatus = wireJson.decodeFromString<SyncStatusDto>(
            """{"phase":"idle","backendStatuses":[{"backendID":"11111111-2222-3333-4444-555555555555","phase":"merging"}]}"""
        )
        assertTrue(backendSyncingStatus.isSyncing)

        val errorStatus = wireJson.decodeFromString<SyncStatusDto>("""{"phase":{"error":"timeout"}}""")
        assertFalse(errorStatus.isSyncing)
    }

    @Test
    fun driveSyncConfigRoundTripPreservesDesktopFields() {
        val raw = """
            {
              "mode": "directAPIWithGDirect",
              "rootFolderName": "CharkleStudio",
              "sharedFolderURLOrID": "folder_abc123",
              "useGDirectIPAcceleration": false,
              "iCloudFolderName": "CharkleICloud",
              "iCloudCustomFolderPath": "/tmp/custom",
              "backends": [
                {
                  "id": "11111111-2222-3333-4444-555555555555",
                  "name": "Studio Drive",
                  "mode": "directAPIWithGDirect",
                  "isEnabled": true,
                  "isPrimary": true,
                  "sharedFolderURLOrID": "folder_abc123",
                  "iCloudContainerIdentifier": "iCloud.com.example"
                }
              ],
              "autoSyncIntervalSeconds": 900,
              "syncThumbnails": true,
              "syncEmbeddings": false
            }
        """.trimIndent()
        val decoded = wireJson.decodeFromString<DriveSyncConfigDto>(raw)
        val reencoded = wireJson.encodeToString(decoded)
        val roundTripped = wireJson.decodeFromString<DriveSyncConfigDto>(reencoded)
        assertEquals("folder_abc123", roundTripped.sharedFolderUrlOrId)
        assertEquals("CharkleICloud", roundTripped.icloudFolderName)
        assertEquals("/tmp/custom", roundTripped.icloudCustomFolderPath)
        assertFalse(roundTripped.useGDirectIpAcceleration)
        assertEquals("iCloud.com.example", roundTripped.backends[0].icloudContainerIdentifier)

        val nullDisplayAccount = wireJson.decodeFromString<DriveAccountInfoDto>(
            """{"email":"demo@example.com","displayName":null,"source":"WebDAV"}"""
        )
        assertEquals("", nullDisplayAccount.displayName)
        assertEquals("demo@example.com", nullDisplayAccount.email)
    }

    @Test
    fun smartFolderAndEngineEventEnvelopesDecodeCleanly() {
        val sfRaw = """
            {
              "id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
              "name": "高分暖色插画",
              "colorHex": "#D4A373",
              "sortOrder": 2,
              "rule": {
                "matchMode": "any",
                "tags": ["插画", "配色"],
                "descriptionQuery": "光影",
                "colorHexes": ["#D4A373"],
                "colorTolerance": 22.0,
                "mediaKinds": ["image", "designFile"],
                "minRating": 4
              }
            }
        """.trimIndent()
        val sf = wireJson.decodeFromString<SmartFolderDto>(sfRaw)
        assertEquals("高分暖色插画", sf.name)
        assertEquals(2, sf.sortOrder)
        assertEquals("any", sf.rule.matchMode)
        assertEquals(listOf("插画", "配色"), sf.rule.tags)
        assertEquals(4, sf.rule.minRating)

        val eventRaw = """{"type":"syncProgressiveThumbnails","payload":["11111111-2222-3333-4444-555555555555"]}"""
        val env = wireJson.decodeFromString<EngineEventEnvelope>(eventRaw)
        assertEquals("syncProgressiveThumbnails", env.type)
        assertNotNull(env.payload)
        val ids = wireJson.decodeFromJsonElement<List<String>>(env.payload!!)
        assertEquals(listOf("11111111-2222-3333-4444-555555555555"), ids)
    }

    @Test
    fun videoBookmarkPredicatesMetadataAndClipsDecodeCleanly() {
        val raw = """
            {
              "id": "12345678-1234-1234-1234-1234567890AB",
              "title": "DECO*27 - ダミーロマンス feat. 初音ミク",
              "fileName": "video-stub.md",
              "mediaKind": "webBookmark",
              "mimeType": "text/markdown",
              "pixelWidth": 1280,
              "pixelHeight": 720,
              "durationSeconds": 195.0,
              "sourceURL": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
              "isLocalOriginalCached": false,
              "richMetadata": {
                "socialPost": {
                  "platform": "youtube",
                  "authorName": "DECO*27",
                  "authorHandle": "DECO*27",
                  "bodyText": "Music & Lyrics: DECO*27\nArrangement: Rockwell",
                  "videoSummary": "快节奏电子摇滚 MV",
                  "videoOutline": ["00:00 Intro", "01:12 Chorus", "02:45 Outro"],
                  "videoDurationSeconds": 195.0,
                  "hasVideo": true,
                  "viewCount": 1250000,
                  "likeCount": 89000,
                  "originalURL": "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
                },
                "videoClipAnnotations": [
                  {
                    "id": "clip-1",
                    "startSeconds": 12.0,
                    "endSeconds": 26.5,
                    "title": "主歌转场",
                    "note": "色彩反差极强",
                    "colorHex": "#2A60E0",
                    "hasThumbnail": true
                  }
                ]
              }
            }
        """.trimIndent()

        val asset = wireJson.decodeFromString<AssetDto>(raw)
        assertTrue(isVideoBookmarkAsset(asset))
        assertFalse(hasPlayableBoundVideo(asset))
        val attachment = primaryVideoAttachment(asset)
        assertNotNull(attachment)
        assertEquals("https://www.youtube.com/watch?v=dQw4w9WgXcQ", attachment!!.url)
        assertEquals("03:15", formatVideoDurationText(asset.durationSeconds))
        assertEquals("125.0 万", formatCompactCount(asset.richMetadata?.socialPost?.viewCount))
        assertNull(formatSocialDisplayHandle(asset.richMetadata!!.socialPost!!))
        assertEquals(1, asset.richMetadata.videoClipAnnotations.size)
        assertEquals("主歌转场", asset.richMetadata.videoClipAnnotations.first().title)

        val downloadedAsset = asset.copy(
            fileName = "dummy-romance.mp4",
            mimeType = "video/mp4",
            isLocalOriginalCached = true
        )
        assertTrue(isVideoBookmarkAsset(downloadedAsset))
        assertTrue(hasPlayableBoundVideo(downloadedAsset))
    }

    @Test
    fun socialHandleSanitizationTimestampsAndEmbedAllowlistWork() {
        assertNull(
            formatSocialDisplayHandle(
                SocialPostDto(platform = "youtube", authorName = "Channel", authorHandle = "UC1234567890abcdefghij")
            )
        )
        assertEquals(
            "@deco27_official",
            formatSocialDisplayHandle(
                SocialPostDto(platform = "youtube", authorName = "DECO*27", authorHandle = "@deco27_official")
            )
        )
        assertNull(
            formatSocialDisplayHandle(
                SocialPostDto(platform = "xiaohongshu", authorName = "画师", authorHandle = "5f2e9c1b000000000100abcd")
            )
        )
        assertEquals("01:25", formatVideoTimestamp(85.2))
        assertEquals("1:01:05", formatVideoTimestamp(3665.0))
        assertEquals(85.0, parseVideoTimestamp("01:25")!!, 0.001)
        assertEquals(3665.0, parseVideoTimestamp("1:01:05")!!, 0.001)
        assertNull(parseVideoTimestamp("1:99"))
        assertEquals(72.0, extractChapterStartSeconds("01:12 - 高潮副歌")!!, 0.001)
        assertEquals(45.0, extractChapterStartSeconds("• 00:45 开场运镜")!!, 0.001)
        assertNull(extractChapterStartSeconds("无时间戳说明文字"))
        assertEquals("#2A60E0", sanitizeClipColorHex("invalid"))
        assertEquals("#D97706", sanitizeClipColorHex("#d97706"))

        assertTrue(isAllowedVideoEmbedUrl("https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ"))
        assertTrue(isAllowedVideoEmbedUrl("https://player.bilibili.com/player.html?bvid=BV1xx411c7mD"))
        assertFalse(isAllowedVideoEmbedUrl("http://www.youtube.com/embed/dQw4w9WgXcQ"))
        assertFalse(isAllowedVideoEmbedUrl("https://127.0.0.1/embed/test"))
        assertFalse(isAllowedVideoEmbedUrl("javascript:alert(1)"))
    }

    @Test
    fun androidNativeVideoQualityEligibilityHandlesProgressiveDashAndLocks() {
        val progressive = VideoQualityOptionDto(id = "p720", label = "720P", height = 720, isProgressive = true)
        val biliDash = VideoQualityOptionDto(
            id = "bili:80",
            label = "1080P",
            height = 1080,
            codec = "H.264",
            requiresFfmpeg = true,
            requiresYtDlp = false,
            isProgressive = false
        )
        val biliLocked = biliDash.copy(requiresLogin = true)
        val ytH264Adaptive = VideoQualityOptionDto(
            id = "ytdlp:height:1080",
            label = "1080P",
            height = 1080,
            codec = "H.264",
            requiresFfmpeg = true,
            requiresYtDlp = true,
            isProgressive = false
        )
        val ytVp9Adaptive = ytH264Adaptive.copy(codec = "VP9")

        assertTrue(progressive.canDownloadNativelyOnAndroid("youtube"))
        assertTrue(biliDash.canDownloadNativelyOnAndroid("bilibili"))
        assertFalse(biliLocked.canDownloadNativelyOnAndroid("bilibili"))
        assertTrue(ytH264Adaptive.canDownloadNativelyOnAndroid("youtube"))
        assertFalse(ytVp9Adaptive.canDownloadNativelyOnAndroid("youtube"))

        val plan = wireJson.decodeFromString<VideoStreamPlaybackPlanDto>(
            """
            {
              "directStreams": [{"url":"https://cdn.example.com/v.mp4","httpHeaders":{"Referer":"https://www.bilibili.com"},"isHls":false}],
              "embedPlayer": {"url":"https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ","referer":"https://charkle.app","embedHtml":"<html></html>"},
              "watchUrl": "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
            }
            """.trimIndent()
        )
        assertTrue(plan.hasPlayableSource)
        assertEquals(1, plan.directStreams.size)

        val probe = wireJson.decodeFromString<VideoDownloadProbeResultDto>(
            """{"platform":"youtube","platformLabel":"YouTube","title":"Test","options":[{"id":"native:height:720","label":"720P","height":720,"isProgressive":true}]}"""
        )
        assertEquals("youtube", probe.platform)
        assertEquals(1, probe.options.size)
    }

    @Test
    fun detailPagerIsolatesVideosAndAllowsImageSwipingWithoutVideoDeadEnds() {
        val img1 = AssetDto(id = "img-1", title = "插画 1", mediaKind = "image", mimeType = "image/png")
        val gif1 = AssetDto(id = "gif-1", title = "动图 1", mediaKind = "animatedImage", mimeType = "image/gif")
        val localVideo = AssetDto(id = "vid-local", title = "本地录屏", mediaKind = "video", mimeType = "video/mp4")
        val biliVideo = AssetDto(
            id = "vid-bili",
            title = "B站视频",
            mediaKind = "webBookmark",
            mimeType = "text/markdown",
            sourceUrl = "https://www.bilibili.com/video/BV1xx411c7mD",
            richMetadata = AssetRichMetadataDto(
                socialPost = SocialPostDto(platform = "bilibili", originalUrl = "https://www.bilibili.com/video/BV1xx411c7mD")
            )
        )
        val douyinPhotoPost = AssetDto(
            id = "dy-photo",
            title = "抖音图文",
            mediaKind = "webBookmark",
            mimeType = "text/markdown",
            richMetadata = AssetRichMetadataDto(
                socialPost = SocialPostDto(platform = "douyin", hasVideo = false)
            )
        )
        val img2 = AssetDto(id = "img-2", title = "插画 2", mediaKind = "image", mimeType = "image/jpeg")

        assertFalse(isVideoDetailAsset(img1))
        assertFalse(isVideoDetailAsset(gif1))
        assertFalse(isVideoDetailAsset(douyinPhotoPost))
        assertTrue(isVideoDetailAsset(localVideo))
        assertTrue(isVideoDetailAsset(biliVideo))

        val mixedGallery = listOf(img1, localVideo, gif1, biliVideo, douyinPhotoPost, img2)

        // Opening any video isolates the playback stage to that single video (no swipe switching or filmstrip)
        val biliScoped = resolveDetailPagerAssets(mixedGallery, "VID-BILI")
        assertEquals(listOf("vid-bili"), biliScoped.map { it.id })

        val localScoped = resolveDetailPagerAssets(mixedGallery, "vid-local")
        assertEquals(listOf("vid-local"), localScoped.map { it.id })

        // Opening an image skips all videos so horizontal swipe switches smoothly among non-video items
        val imageScoped = resolveDetailPagerAssets(mixedGallery, "img-1")
        assertEquals(listOf("img-1", "gif-1", "dy-photo", "img-2"), imageScoped.map { it.id })

        // Fallback initial asset (e.g., folded historical sibling or external jump) respects video isolation
        val externalVideo = AssetDto(id = "vid-ext", title = "外部视频", mediaKind = "video", mimeType = "video/mp4")
        val extVideoScoped = resolveDetailPagerAssets(mixedGallery, "vid-ext", fallbackInitialAsset = externalVideo)
        assertEquals(listOf("vid-ext"), extVideoScoped.map { it.id })

        val externalImage = AssetDto(id = "img-ext", title = "外部图片", mediaKind = "image", mimeType = "image/png")
        val extImgScoped = resolveDetailPagerAssets(mixedGallery, "img-ext", fallbackInitialAsset = externalImage)
        assertEquals(listOf("img-ext", "img-1", "gif-1", "dy-photo", "img-2"), extImgScoped.map { it.id })
    }
}
