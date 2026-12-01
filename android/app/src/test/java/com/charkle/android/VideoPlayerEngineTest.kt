package com.charkle.android

import com.charkle.android.core.VideoDashAudioTrackDto
import com.charkle.android.core.VideoDashManifestDto
import com.charkle.android.core.VideoDashVideoTrackDto
import com.charkle.android.core.VideoDirectStreamDto
import com.charkle.android.core.VideoLockedQualityOptionDto
import com.charkle.android.core.VideoStreamPlaybackPlanDto
import com.charkle.android.ui.detail.player.FullscreenOrientationTarget
import com.charkle.android.ui.detail.player.HlsVariantDescriptor
import com.charkle.android.ui.detail.player.PlayerQualityKind
import com.charkle.android.ui.detail.player.SensorOrientationZone
import com.charkle.android.ui.detail.player.buildDashQualityOptions
import com.charkle.android.ui.detail.player.buildDirectStreamQualityOptions
import com.charkle.android.ui.detail.player.buildHlsQualityOptions
import com.charkle.android.ui.detail.player.buildStaticDashMpdXml
import com.charkle.android.ui.detail.player.classifySensorOrientationAngle
import com.charkle.android.ui.detail.player.evaluateAutoRotateSensorEvent
import com.charkle.android.ui.detail.player.formatPlayerSpeedLabel
import com.charkle.android.ui.detail.player.formatPlayerTimeMs
import com.charkle.android.ui.detail.player.pickInitialQualityOption
import com.charkle.android.ui.detail.player.resolveFullscreenOrientationTarget
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class VideoPlayerEngineTest {

    private val json = Json { ignoreUnknownKeys = true }

    @Test
    fun buildStaticDashMpdXmlEscapesQueryUrlsAndGroupsMimeTypes() {
        val manifest = VideoDashManifestDto(
            durationMs = 125_400L,
            minBufferTimeMs = 1500L,
            httpHeaders = mapOf("Referer" to "https://www.bilibili.com/video/BV1xx411c7mD"),
            videoTracks = listOf(
                VideoDashVideoTrackDto(
                    id = "bili-v-80-avc",
                    label = "1080P 高清",
                    height = 1080,
                    width = 1920,
                    fps = 30,
                    bandwidth = 3_200_000L,
                    mimeType = "video/mp4",
                    codecs = "avc1.640028",
                    codecLabel = "H.264",
                    baseUrl = "https://cdn.example.com/v1080.m4s?e=123&sign=abc",
                    backupUrls = listOf("https://backup.example.com/v1080.m4s?e=123&sign=abc"),
                    initRange = "0-920",
                    indexRange = "921-2450",
                    bilibiliQn = 80
                ),
                VideoDashVideoTrackDto(
                    id = "yt-v-1080-vp9",
                    label = "1080P",
                    height = 1080,
                    width = 1920,
                    fps = 60,
                    bandwidth = 4_500_000L,
                    mimeType = "video/webm",
                    codecs = "vp9",
                    codecLabel = "VP9",
                    baseUrl = "https://cdn.example.com/v1080.webm?a=1&b=2",
                    initRange = "0-400",
                    indexRange = "401-1200"
                )
            ),
            audioTracks = listOf(
                VideoDashAudioTrackDto(
                    id = "bili-a-30280",
                    bandwidth = 192_000L,
                    mimeType = "audio/mp4",
                    codecs = "mp4a.40.2",
                    baseUrl = "https://cdn.example.com/a192.m4s?e=123&sign=xyz",
                    initRange = "0-850",
                    indexRange = "851-2100"
                )
            )
        )

        val xml = buildStaticDashMpdXml(manifest, allowAv1 = true)
        assertNotNull(xml)
        val doc = xml!!
        assertTrue(doc.contains("mediaPresentationDuration=\"PT125.400S\""))
        assertTrue(doc.contains("mimeType=\"video/mp4\""))
        assertTrue(doc.contains("mimeType=\"video/webm\""))
        assertTrue(doc.contains("mimeType=\"audio/mp4\""))
        assertTrue(doc.contains("https://cdn.example.com/v1080.m4s?e=123&amp;sign=abc"))
        assertTrue(doc.contains("https://backup.example.com/v1080.m4s?e=123&amp;sign=abc"))
        assertTrue(doc.contains("indexRange=\"921-2450\""))
        assertTrue(doc.contains("range=\"0-920\""))
    }

    @Test
    fun buildStaticDashMpdXmlReturnsNullWhenRangesInvalid() {
        val manifest = VideoDashManifestDto(
            durationMs = 60_000L,
            videoTracks = listOf(
                VideoDashVideoTrackDto(
                    id = "broken-track",
                    label = "720P",
                    height = 720,
                    baseUrl = "https://cdn.example.com/v720.m4s",
                    initRange = "",
                    indexRange = "invalid"
                )
            )
        )
        assertNull(buildStaticDashMpdXml(manifest))
    }

    @Test
    fun buildDashQualityOptionsDeduplicatesCodecsAndInterleavesLockedTiers() {
        val manifest = VideoDashManifestDto(
            durationMs = 90_000L,
            videoTracks = listOf(
                VideoDashVideoTrackDto(
                    id = "v-80-avc",
                    label = "1080P 高清",
                    height = 1080,
                    width = 1920,
                    fps = 30,
                    bandwidth = 3_000_000L,
                    codecs = "avc1.640028",
                    codecLabel = "H.264",
                    baseUrl = "https://cdn.example.com/1080-avc.m4s",
                    initRange = "0-100",
                    indexRange = "101-200",
                    bilibiliQn = 80
                ),
                VideoDashVideoTrackDto(
                    id = "v-80-hevc",
                    label = "1080P 高清",
                    height = 1080,
                    width = 1920,
                    fps = 30,
                    bandwidth = 2_400_000L,
                    codecs = "hev1.1.6.L150.90",
                    codecLabel = "HEVC",
                    baseUrl = "https://cdn.example.com/1080-hevc.m4s",
                    initRange = "0-100",
                    indexRange = "101-200",
                    bilibiliQn = 80
                ),
                VideoDashVideoTrackDto(
                    id = "v-64-avc",
                    label = "720P 高清",
                    height = 720,
                    width = 1280,
                    fps = 30,
                    bandwidth = 1_500_000L,
                    codecs = "avc1.64001F",
                    codecLabel = "H.264",
                    baseUrl = "https://cdn.example.com/720-avc.m4s",
                    initRange = "0-100",
                    indexRange = "101-200",
                    bilibiliQn = 64
                )
            )
        )
        val locked = listOf(
            VideoLockedQualityOptionDto(
                id = "bili:locked:120",
                label = "4K 超清",
                height = 2160,
                badge = "需大会员",
                requiresLogin = false,
                requiresVip = true,
                bilibiliQn = 120
            )
        )

        val options = buildDashQualityOptions(manifest, locked, includeAutoOption = true)
        assertEquals(4, options.size)
        assertEquals(PlayerQualityKind.Auto, options[0].kind)
        assertEquals(PlayerQualityKind.Locked, options[1].kind)
        assertEquals("4K 超清", options[1].label)
        assertEquals("dash:qn:80", options[2].id)
        assertEquals(listOf("v-80-avc", "v-80-hevc"), options[2].dashTrackIds)
        assertEquals("H.264", options[2].codec)
        assertEquals("dash:qn:64", options[3].id)

        // Initial selection honors preference and never selects locked tiers
        assertEquals("auto", pickInitialQualityOption(options, "auto")?.id)
        assertEquals("dash:qn:80", pickInitialQualityOption(options, "highest")?.id)
        assertEquals("dash:qn:64", pickInitialQualityOption(options, "720")?.id)
        assertEquals("dash:qn:80", pickInitialQualityOption(options, "1080")?.id)
    }

    @Test
    fun buildHlsAndDirectQualityOptionsSortDescendingWithoutMiddleDots() {
        val hls = buildHlsQualityOptions(
            variants = listOf(
                HlsVariantDescriptor(0, 0, 360, 640, 30, 500_000L, "H.264"),
                HlsVariantDescriptor(0, 1, 1080, 1920, 60, 5_000_000L, "H.264"),
                HlsVariantDescriptor(0, 2, 720, 1280, 30, 2_200_000L, "H.264")
            )
        )
        assertEquals(4, hls.size)
        assertEquals(PlayerQualityKind.Auto, hls[0].kind)
        assertEquals(1080, hls[1].height)
        assertEquals("1080P60", hls[1].shortLabel)
        assertEquals(720, hls[2].height)
        assertEquals(360, hls[3].height)
        assertTrue(hls.none { it.label.contains("·") || it.shortLabel.contains("·") })

        val direct = buildDirectStreamQualityOptions(
            streams = listOf(
                VideoDirectStreamDto(url = "https://cdn.example.com/480.mp4", height = 480, label = "480P 清晰"),
                VideoDirectStreamDto(url = "https://cdn.example.com/1080.mp4", height = 1080, label = "1080P 高清")
            )
        )
        assertEquals(2, direct.size)
        assertEquals(1080, direct[0].height)
        assertEquals(480, direct[1].height)
    }

    @Test
    fun orientationResolverAndSensorAutoRotateRespectPortraitAndManualOverride() {
        assertEquals(
            FullscreenOrientationTarget.Landscape,
            resolveFullscreenOrientationTarget(1920, 1080)
        )
        assertEquals(
            FullscreenOrientationTarget.Landscape,
            resolveFullscreenOrientationTarget(1080, 1080)
        )
        assertEquals(
            FullscreenOrientationTarget.Portrait,
            resolveFullscreenOrientationTarget(1080, 1920)
        )

        assertEquals(SensorOrientationZone.Portrait, classifySensorOrientationAngle(5))
        assertEquals(SensorOrientationZone.Portrait, classifySensorOrientationAngle(350))
        assertEquals(SensorOrientationZone.Landscape, classifySensorOrientationAngle(90))
        assertEquals(SensorOrientationZone.Landscape, classifySensorOrientationAngle(270))
        assertEquals(SensorOrientationZone.Ambiguous, classifySensorOrientationAngle(45))
        assertEquals(SensorOrientationZone.Ambiguous, classifySensorOrientationAngle(-1))

        // Rotating device sideways enters fullscreen on landscape video
        val enter = evaluateAutoRotateSensorEvent(
            zone = SensorOrientationZone.Landscape,
            currentFullscreen = false,
            manualOverrideFullscreen = null,
            isPortraitVideo = false
        )
        assertTrue(enter.nextFullscreen)
        assertNull(enter.nextManualOverride)

        // User manually exited fullscreen while still holding sideways: stay out of fullscreen
        val holdManualExit = evaluateAutoRotateSensorEvent(
            zone = SensorOrientationZone.Landscape,
            currentFullscreen = false,
            manualOverrideFullscreen = false,
            isPortraitVideo = false
        )
        assertFalse(holdManualExit.nextFullscreen)
        assertEquals(false, holdManualExit.nextManualOverride)

        // Once user turns phone upright, manual override clears cleanly
        val clearOverride = evaluateAutoRotateSensorEvent(
            zone = SensorOrientationZone.Portrait,
            currentFullscreen = false,
            manualOverrideFullscreen = false,
            isPortraitVideo = false
        )
        assertFalse(clearOverride.nextFullscreen)
        assertNull(clearOverride.nextManualOverride)

        // Vertical videos never auto-enter landscape fullscreen via sensor
        val verticalIgnored = evaluateAutoRotateSensorEvent(
            zone = SensorOrientationZone.Landscape,
            currentFullscreen = false,
            manualOverrideFullscreen = null,
            isPortraitVideo = true
        )
        assertFalse(verticalIgnored.nextFullscreen)
    }

    @Test
    fun playbackPlanDeserializesRustDashAndLockedQualitiesPayload() {
        val raw = """
            {
              "directStreams": [
                {
                  "url": "https://cdn.example.com/fallback.mp4",
                  "httpHeaders": { "Referer": "https://www.bilibili.com/video/BV1test" },
                  "isHls": false,
                  "id": "bili:durl:0",
                  "label": "标准直链 (720P)",
                  "height": 720,
                  "codec": "H.264"
                }
              ],
              "dashManifest": {
                "durationMs": 64000,
                "minBufferTimeMs": 1500,
                "httpHeaders": { "Referer": "https://www.bilibili.com/video/BV1test" },
                "videoTracks": [
                  {
                    "id": "bili-v-80-c7-0",
                    "label": "1080P 高清",
                    "height": 1080,
                    "width": 1920,
                    "fps": 30,
                    "bandwidth": 2800000,
                    "mimeType": "video/mp4",
                    "codecs": "avc1.640028",
                    "codecLabel": "H.264",
                    "baseUrl": "https://cdn.example.com/v.m4s",
                    "backupUrls": ["https://mirror.example.com/v.m4s"],
                    "initRange": "0-900",
                    "indexRange": "901-2400",
                    "bilibiliQn": 80
                  }
                ],
                "audioTracks": [
                  {
                    "id": "bili-a-30280-0",
                    "bandwidth": 192000,
                    "mimeType": "audio/mp4",
                    "codecs": "mp4a.40.2",
                    "baseUrl": "https://cdn.example.com/a.m4s",
                    "initRange": "0-800",
                    "indexRange": "801-1900"
                  }
                ]
              },
              "lockedQualities": [
                {
                  "id": "bili:locked:120",
                  "label": "4K 超清",
                  "height": 2160,
                  "badge": "需大会员",
                  "requiresLogin": false,
                  "requiresVip": true,
                  "bilibiliQn": 120
                }
              ],
              "platform": "bilibili",
              "watchUrl": "https://www.bilibili.com/video/BV1test"
            }
        """.trimIndent()

        val decoded = json.decodeFromString<VideoStreamPlaybackPlanDto>(raw)
        assertTrue(decoded.hasDashManifest)
        assertTrue(decoded.hasPlayableSource)
        assertEquals("bilibili", decoded.platform)
        assertEquals(1, decoded.dashManifest?.videoTracks?.size)
        assertEquals(1, decoded.dashManifest?.audioTracks?.size)
        assertEquals(1, decoded.lockedQualities.size)
        assertEquals("01:04", formatPlayerTimeMs(64_000L))
        assertEquals("倍速", formatPlayerSpeedLabel(1.0f))
        assertEquals("1.5x", formatPlayerSpeedLabel(1.5f))
    }
}
