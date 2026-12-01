package com.charkle.android.ui.detail.player

import com.charkle.android.core.VideoDashManifestDto
import com.charkle.android.core.VideoDashVideoTrackDto
import com.charkle.android.core.VideoDirectStreamDto
import com.charkle.android.core.VideoLockedQualityOptionDto
import java.util.Locale
import kotlin.math.roundToInt

enum class PlayerQualityKind {
    Auto,
    DashTrack,
    HlsTrack,
    DirectStream,
    Locked,
    LocalOriginal
}

data class PlayerQualityOption(
    val id: String,
    val label: String,
    val shortLabel: String,
    val kind: PlayerQualityKind,
    val height: Int? = null,
    val width: Int? = null,
    val fps: Int? = null,
    val codec: String? = null,
    val bitrate: Long? = null,
    val badge: String? = null,
    val requiresLogin: Boolean = false,
    val requiresVip: Boolean = false,
    val hlsGroupIndex: Int? = null,
    val hlsTrackIndex: Int? = null,
    val directStreamIndex: Int? = null,
    val dashTrackIds: List<String> = emptyList(),
    val bilibiliQn: Int? = null
)

data class HlsVariantDescriptor(
    val groupIndex: Int,
    val trackIndex: Int,
    val height: Int,
    val width: Int,
    val fps: Int?,
    val bitrate: Long?,
    val codec: String?
)

enum class FullscreenOrientationTarget {
    Landscape,
    Portrait
}

enum class SensorOrientationZone {
    Portrait,
    Landscape,
    Ambiguous
}

data class AutoRotateDecision(
    val nextFullscreen: Boolean,
    val nextManualOverride: Boolean?
)

private val BYTE_RANGE_REGEX = Regex("^\\d+-\\d+$")

internal fun isValidDashByteRange(raw: String): Boolean {
    val clean = raw.trim()
    if (!BYTE_RANGE_REGEX.matches(clean)) return false
    val dashIdx = clean.indexOf('-')
    val start = clean.substring(0, dashIdx).toLongOrNull() ?: return false
    val end = clean.substring(dashIdx + 1).toLongOrNull() ?: return false
    return end >= start
}

internal fun escapeXmlText(raw: String): String {
    if (raw.isEmpty()) return ""
    val sb = StringBuilder(raw.length + 16)
    for (ch in raw) {
        when (ch) {
            '&' -> sb.append("&amp;")
            '<' -> sb.append("&lt;")
            '>' -> sb.append("&gt;")
            '"' -> sb.append("&quot;")
            '\'' -> sb.append("&apos;")
            else -> sb.append(ch)
        }
    }
    return sb.toString()
}

internal fun formatIsoDurationMs(ms: Long): String {
    val safeMs = ms.coerceAtLeast(1000L)
    val seconds = safeMs / 1000.0
    return String.format(Locale.US, "PT%.3fS", seconds)
}

/**
 * Synthesizes a static MPEG-DASH `<MPD>` XML document from [VideoDashManifestDto] so AndroidX
 * Media3 `DashMediaSource` can perform native ABR playback, instant track-override quality
 * switching, and automatic `<BaseURL>` CDN mirror failover without downloading files to disk.
 */
fun buildStaticDashMpdXml(
    manifest: VideoDashManifestDto,
    allowAv1: Boolean = true
): String? {
    if (manifest.durationMs <= 0L) return null

    val validVideos = manifest.videoTracks.filter { track ->
        track.baseUrl.startsWith("https://", ignoreCase = true) &&
            isValidDashByteRange(track.initRange) &&
            isValidDashByteRange(track.indexRange) &&
            (allowAv1 || !isAv1Codec(track.codecs, track.codecLabel))
    }.ifEmpty {
        manifest.videoTracks.filter { track ->
            track.baseUrl.startsWith("https://", ignoreCase = true) &&
                isValidDashByteRange(track.initRange) &&
                isValidDashByteRange(track.indexRange)
        }
    }
    if (validVideos.isEmpty()) return null

    val validAudios = manifest.audioTracks.filter { track ->
        track.baseUrl.startsWith("https://", ignoreCase = true) &&
            isValidDashByteRange(track.initRange) &&
            isValidDashByteRange(track.indexRange)
    }

    val mediaDuration = formatIsoDurationMs(manifest.durationMs)
    val minBuffer = formatIsoDurationMs(manifest.minBufferTimeMs.coerceIn(1500L, 10_000L))

    val sb = StringBuilder(2048)
    sb.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n")
    sb.append("<MPD xmlns=\"urn:mpeg:dash:schema:mpd:2011\" ")
    sb.append("type=\"static\" ")
    sb.append("mediaPresentationDuration=\"").append(mediaDuration).append("\" ")
    sb.append("minBufferTime=\"").append(minBuffer).append("\" ")
    sb.append("profiles=\"urn:mpeg:dash:profile:isoff-on-demand:2011\">\n")
    sb.append("  <Period id=\"0\" start=\"PT0S\">\n")

    val videoGroups = validVideos.groupBy { it.mimeType.ifBlank { "video/mp4" } }
    var setId = 0
    for ((mimeType, tracks) in videoGroups) {
        sb.append("    <AdaptationSet id=\"").append(setId++).append("\" ")
        sb.append("contentType=\"video\" ")
        sb.append("mimeType=\"").append(escapeXmlText(mimeType)).append("\" ")
        sb.append("segmentAlignment=\"true\" subsegmentAlignment=\"true\">\n")
        for (t in tracks) {
            val bw = t.bandwidth.coerceAtLeast(200_000L)
            sb.append("      <Representation id=\"").append(escapeXmlText(t.id)).append("\" ")
            sb.append("mimeType=\"").append(escapeXmlText(mimeType)).append("\" ")
            sb.append("codecs=\"").append(escapeXmlText(t.codecs.ifBlank { "avc1.640028" })).append("\" ")
            sb.append("bandwidth=\"").append(bw).append("\" ")
            if (t.width != null && t.width > 0) {
                sb.append("width=\"").append(t.width).append("\" ")
            }
            if (t.height > 0) {
                sb.append("height=\"").append(t.height).append("\" ")
            }
            val fr = t.frameRate?.trim()?.takeIf { it.isNotEmpty() } ?: t.fps?.takeIf { it > 0 }?.toString()
            if (fr != null) {
                sb.append("frameRate=\"").append(escapeXmlText(fr)).append("\" ")
            }
            t.sar?.trim()?.takeIf { it.isNotEmpty() }?.let { sar ->
                sb.append("sar=\"").append(escapeXmlText(sar)).append("\" ")
            }
            sb.append(">\n")
            sb.append("        <BaseURL>").append(escapeXmlText(t.baseUrl)).append("</BaseURL>\n")
            for (backup in t.backupUrls) {
                if (backup.startsWith("https://", ignoreCase = true) && backup != t.baseUrl) {
                    sb.append("        <BaseURL>").append(escapeXmlText(backup)).append("</BaseURL>\n")
                }
            }
            sb.append("        <SegmentBase indexRange=\"").append(escapeXmlText(t.indexRange.trim())).append("\">\n")
            sb.append("          <Initialization range=\"").append(escapeXmlText(t.initRange.trim())).append("\"/>\n")
            sb.append("        </SegmentBase>\n")
            sb.append("      </Representation>\n")
        }
        sb.append("    </AdaptationSet>\n")
    }

    val audioGroups = validAudios.groupBy { it.mimeType.ifBlank { "audio/mp4" } }
    for ((mimeType, tracks) in audioGroups) {
        sb.append("    <AdaptationSet id=\"").append(setId++).append("\" ")
        sb.append("contentType=\"audio\" ")
        sb.append("mimeType=\"").append(escapeXmlText(mimeType)).append("\" ")
        sb.append("segmentAlignment=\"true\" subsegmentAlignment=\"true\">\n")
        for (a in tracks) {
            val bw = a.bandwidth.coerceAtLeast(64_000L)
            sb.append("      <Representation id=\"").append(escapeXmlText(a.id)).append("\" ")
            sb.append("mimeType=\"").append(escapeXmlText(mimeType)).append("\" ")
            sb.append("codecs=\"").append(escapeXmlText(a.codecs.ifBlank { "mp4a.40.2" })).append("\" ")
            sb.append("bandwidth=\"").append(bw).append("\">\n")
            sb.append("        <BaseURL>").append(escapeXmlText(a.baseUrl)).append("</BaseURL>\n")
            for (backup in a.backupUrls) {
                if (backup.startsWith("https://", ignoreCase = true) && backup != a.baseUrl) {
                    sb.append("        <BaseURL>").append(escapeXmlText(backup)).append("</BaseURL>\n")
                }
            }
            sb.append("        <SegmentBase indexRange=\"").append(escapeXmlText(a.indexRange.trim())).append("\">\n")
            sb.append("          <Initialization range=\"").append(escapeXmlText(a.initRange.trim())).append("\"/>\n")
            sb.append("        </SegmentBase>\n")
            sb.append("      </Representation>\n")
        }
        sb.append("    </AdaptationSet>\n")
    }

    sb.append("  </Period>\n")
    sb.append("</MPD>")
    return sb.toString()
}

private fun isAv1Codec(codecs: String?, codecLabel: String?): Boolean {
    val c = codecs?.lowercase(Locale.ROOT).orEmpty()
    val l = codecLabel?.lowercase(Locale.ROOT).orEmpty()
    return c.startsWith("av01") || l == "av1"
}

private fun codecPreferenceRank(codecLabel: String?, codecs: String?): Int {
    val label = codecLabel?.uppercase(Locale.ROOT).orEmpty()
    val raw = codecs?.lowercase(Locale.ROOT).orEmpty()
    return when {
        label == "H.264" || raw.startsWith("avc1") -> 4
        label == "HEVC" || raw.startsWith("hvc1") || raw.startsWith("hev1") -> 3
        label == "VP9" || raw.startsWith("vp9") || raw.startsWith("vp09") -> 2
        label == "AV1" || raw.startsWith("av01") -> 1
        else -> 0
    }
}

fun shortResolutionLabel(height: Int?, fps: Int? = null, fallback: String = "标清"): String {
    val h = height ?: return fallback
    val base = when {
        h >= 4000 -> "8K"
        h >= 2000 -> "4K"
        h >= 1350 -> "2K"
        h >= 1000 -> "1080P"
        h >= 680 -> "720P"
        h >= 450 -> "480P"
        h >= 340 -> "360P"
        h > 0 -> "${h}P"
        else -> fallback
    }
    return if (fps != null && fps >= 50 && h >= 720) "${base}${fps}" else base
}

fun fullResolutionLabel(height: Int?, fps: Int? = null, fallback: String = "高清"): String {
    val h = height ?: return fallback
    val base = when {
        h >= 4000 -> "8K 超高清"
        h >= 2000 -> "4K 超清"
        h >= 1350 -> "2K 超清"
        h >= 1000 -> "1080P 高清"
        h >= 680 -> "720P 高清"
        h >= 450 -> "480P 清晰"
        h >= 340 -> "360P 流畅"
        h > 0 -> "${h}P"
        else -> fallback
    }
    return if (fps != null && fps >= 50 && h >= 720) "$base ${fps}帧" else base
}

/**
 * Groups raw DASH video tracks into clean deduplicated resolution tiers (highest first),
 * prepends an `自动` adaptive option when >= 2 tiers exist, and interleaves locked tiers
 * (login / VIP) in descending quality order so users can unlock them right from the picker.
 */
fun buildDashQualityOptions(
    manifest: VideoDashManifestDto,
    lockedQualities: List<VideoLockedQualityOptionDto> = emptyList(),
    includeAutoOption: Boolean = true,
    allowAv1: Boolean = true
): List<PlayerQualityOption> {
    val usableTracks = manifest.videoTracks.filter { track ->
        track.baseUrl.startsWith("https://", ignoreCase = true) &&
            (allowAv1 || !isAv1Codec(track.codecs, track.codecLabel))
    }.ifEmpty {
        manifest.videoTracks.filter { it.baseUrl.startsWith("https://", ignoreCase = true) }
    }
    if (usableTracks.isEmpty() && lockedQualities.isEmpty()) return emptyList()

    // Group by bilibiliQn if present, otherwise by (height, fps >= 50)
    data class TierKey(val qn: Int?, val height: Int, val highFps: Boolean)

    val grouped = linkedMapOf<TierKey, MutableList<VideoDashVideoTrackDto>>()
    for (track in usableTracks) {
        val key = TierKey(
            qn = track.bilibiliQn,
            height = track.height,
            highFps = (track.fps ?: 0) >= 50
        )
        grouped.getOrPut(key) { mutableListOf() }.add(track)
    }

    val unlockedItems = grouped.entries.map { (key, tracks) ->
        val primary = tracks.maxWith(
            compareBy<VideoDashVideoTrackDto>(
                { codecPreferenceRank(it.codecLabel, it.codecs) },
                { it.bandwidth }
            )
        )
        val tierId = key.qn?.let { "dash:qn:$it" }
            ?: "dash:h:${key.height}:${if (key.highFps) 60 else 30}"
        val label = primary.label.takeIf { it.isNotBlank() }
            ?: fullResolutionLabel(primary.height, primary.fps)
        val shortLabel = when (primary.bilibiliQn) {
            127 -> "8K"
            126 -> "杜比"
            125 -> "HDR"
            120 -> "4K"
            116 -> "1080P60"
            112 -> "1080P+"
            else -> shortResolutionLabel(primary.height, primary.fps, label)
        }
        PlayerQualityOption(
            id = tierId,
            label = label,
            shortLabel = shortLabel,
            kind = PlayerQualityKind.DashTrack,
            height = primary.height,
            width = primary.width,
            fps = primary.fps,
            codec = primary.codecLabel ?: normalizeCodecShort(primary.codecs),
            bitrate = primary.bandwidth.takeIf { it > 0L },
            badge = primary.badge,
            dashTrackIds = tracks.map { it.id },
            bilibiliQn = primary.bilibiliQn
        )
    }

    val lockedItems = lockedQualities.map { lq ->
        PlayerQualityOption(
            id = lq.id.ifBlank { "locked:${lq.bilibiliQn ?: lq.height}" },
            label = lq.label.ifBlank { fullResolutionLabel(lq.height, lq.fps) },
            shortLabel = shortResolutionLabel(lq.height, lq.fps, lq.label),
            kind = PlayerQualityKind.Locked,
            height = lq.height,
            fps = lq.fps,
            badge = lq.badge ?: when {
                lq.requiresLogin -> "需登录"
                lq.requiresVip -> "需大会员"
                else -> null
            },
            requiresLogin = lq.requiresLogin,
            requiresVip = lq.requiresVip,
            bilibiliQn = lq.bilibiliQn
        )
    }

    val combined = (unlockedItems + lockedItems).sortedWith(
        compareByDescending<PlayerQualityOption> { it.bilibiliQn ?: 0 }
            .thenByDescending { it.height ?: 0 }
            .thenByDescending { it.fps ?: 0 }
            .thenBy { if (it.kind == PlayerQualityKind.Locked) 1 else 0 }
    )

    return buildList {
        if (includeAutoOption && unlockedItems.size >= 2) {
            add(
                PlayerQualityOption(
                    id = "auto",
                    label = "自动",
                    shortLabel = "自动",
                    kind = PlayerQualityKind.Auto,
                    badge = "智能码率"
                )
            )
        }
        addAll(combined)
    }
}

/**
 * Builds quality options from live HLS `Tracks` reported by ExoPlayer (`自动` + each distinct tier).
 */
fun buildHlsQualityOptions(
    variants: List<HlsVariantDescriptor>,
    lockedQualities: List<VideoLockedQualityOptionDto> = emptyList()
): List<PlayerQualityOption> {
    if (variants.isEmpty()) return emptyList()

    data class HlsKey(val height: Int, val highFps: Boolean)
    val bestByTier = linkedMapOf<HlsKey, HlsVariantDescriptor>()
    for (v in variants) {
        if (v.height <= 0) continue
        val key = HlsKey(canonicalHeightBucket(v.height), (v.fps ?: 0) >= 50)
        val existing = bestByTier[key]
        if (existing == null || (v.bitrate ?: 0L) > (existing.bitrate ?: 0L)) {
            bestByTier[key] = v
        }
    }

    val unlocked = bestByTier.entries
        .sortedWith(
            compareByDescending<Map.Entry<HlsKey, HlsVariantDescriptor>> { it.key.height }
                .thenByDescending { it.key.highFps }
        )
        .map { (key, v) ->
            PlayerQualityOption(
                id = "hls:${v.groupIndex}:${v.trackIndex}",
                label = fullResolutionLabel(key.height, v.fps),
                shortLabel = shortResolutionLabel(key.height, v.fps),
                kind = PlayerQualityKind.HlsTrack,
                height = key.height,
                width = v.width.takeIf { it > 0 },
                fps = v.fps,
                codec = v.codec,
                bitrate = v.bitrate,
                hlsGroupIndex = v.groupIndex,
                hlsTrackIndex = v.trackIndex
            )
        }

    val locked = lockedQualities.map { lq ->
        PlayerQualityOption(
            id = lq.id.ifBlank { "locked:${lq.height}" },
            label = lq.label.ifBlank { fullResolutionLabel(lq.height, lq.fps) },
            shortLabel = shortResolutionLabel(lq.height, lq.fps, lq.label),
            kind = PlayerQualityKind.Locked,
            height = lq.height,
            fps = lq.fps,
            badge = lq.badge ?: if (lq.requiresLogin) "需登录" else if (lq.requiresVip) "需大会员" else null,
            requiresLogin = lq.requiresLogin,
            requiresVip = lq.requiresVip,
            bilibiliQn = lq.bilibiliQn
        )
    }

    return buildList {
        if (unlocked.isNotEmpty()) {
            add(
                PlayerQualityOption(
                    id = "auto",
                    label = "自动",
                    shortLabel = "自动",
                    kind = PlayerQualityKind.Auto,
                    badge = "自适应"
                )
            )
        }
        addAll((unlocked + locked).sortedByDescending { it.height ?: 0 })
    }
}

/**
 * Builds quality options from progressive direct streams (e.g. Vimeo, X, Douyin, YouTube progressive).
 */
fun buildDirectStreamQualityOptions(
    streams: List<VideoDirectStreamDto>,
    lockedQualities: List<VideoLockedQualityOptionDto> = emptyList()
): List<PlayerQualityOption> {
    val unlocked = streams.mapIndexedNotNull { idx, stream ->
        if (stream.url.isBlank()) return@mapIndexedNotNull null
        val h = stream.height?.takeIf { it > 0 }
        val label = stream.label?.takeIf { it.isNotBlank() }
            ?: if (stream.isHls) "自适应流 (HLS)" else fullResolutionLabel(h, stream.fps, "高清直链")
        val shortLabel = when {
            h != null -> shortResolutionLabel(h, stream.fps)
            stream.isHls -> "自适应"
            else -> "高清"
        }
        PlayerQualityOption(
            id = stream.id?.takeIf { it.isNotBlank() } ?: "direct:$idx",
            label = label,
            shortLabel = shortLabel,
            kind = PlayerQualityKind.DirectStream,
            height = h,
            width = stream.width?.takeIf { it > 0 },
            fps = stream.fps?.takeIf { it > 0 },
            codec = stream.codec,
            bitrate = stream.bitrate?.takeIf { it > 0L },
            badge = stream.badge,
            directStreamIndex = idx
        )
    }

    val locked = lockedQualities.map { lq ->
        PlayerQualityOption(
            id = lq.id.ifBlank { "locked:${lq.bilibiliQn ?: lq.height}" },
            label = lq.label.ifBlank { fullResolutionLabel(lq.height, lq.fps) },
            shortLabel = shortResolutionLabel(lq.height, lq.fps, lq.label),
            kind = PlayerQualityKind.Locked,
            height = lq.height,
            fps = lq.fps,
            badge = lq.badge ?: if (lq.requiresLogin) "需登录" else if (lq.requiresVip) "需大会员" else null,
            requiresLogin = lq.requiresLogin,
            requiresVip = lq.requiresVip,
            bilibiliQn = lq.bilibiliQn
        )
    }

    return (unlocked + locked).sortedWith(
        compareByDescending<PlayerQualityOption> { it.height ?: 0 }
            .thenByDescending { it.fps ?: 0 }
            .thenBy { if (it.kind == PlayerQualityKind.Locked) 1 else 0 }
    )
}

/**
 * Picks the initial quality option according to user preference (`auto` / `highest` / `1080` / `720`).
 */
fun pickInitialQualityOption(
    options: List<PlayerQualityOption>,
    preferredMode: String
): PlayerQualityOption? {
    val playable = options.filter { it.kind != PlayerQualityKind.Locked }
    if (playable.isEmpty()) return null
    val cleanMode = preferredMode.trim().lowercase(Locale.ROOT)
    if (cleanMode == "auto") {
        return playable.firstOrNull { it.kind == PlayerQualityKind.Auto }
            ?: playable.firstOrNull { (it.height ?: 0) in 720..1080 }
            ?: playable.first()
    }
    val nonAuto = playable.filter { it.kind != PlayerQualityKind.Auto }
    if (nonAuto.isEmpty()) return playable.first()
    if (cleanMode == "highest") {
        return nonAuto.maxWithOrNull(
            compareBy<PlayerQualityOption>({ it.height ?: 0 }, { it.fps ?: 0 }, { it.bitrate ?: 0L })
        ) ?: nonAuto.first()
    }
    val targetHeight = cleanMode.toIntOrNull()
    if (targetHeight != null) {
        val exactOrBelow = nonAuto
            .filter { (it.height ?: 0) in 1..targetHeight }
            .maxWithOrNull(compareBy<PlayerQualityOption>({ it.height ?: 0 }, { it.fps ?: 0 }))
        if (exactOrBelow != null) return exactOrBelow
        val closest = nonAuto.minByOrNull { kotlin.math.abs((it.height ?: 720) - targetHeight) }
        if (closest != null) return closest
    }
    return playable.first()
}

/**
 * Chooses whether entering fullscreen should rotate to landscape or keep portrait fill.
 * Vertical videos (e.g. 9:16 shorts/reels) stay portrait fullscreen by default; landscape and
 * near-square videos rotate automatically to sensor landscape.
 */
fun resolveFullscreenOrientationTarget(
    videoWidth: Int,
    videoHeight: Int,
    fallbackWidth: Int = 16,
    fallbackHeight: Int = 9
): FullscreenOrientationTarget {
    val w = if (videoWidth > 0 && videoHeight > 0) videoWidth else fallbackWidth
    val h = if (videoWidth > 0 && videoHeight > 0) videoHeight else fallbackHeight
    if (w <= 0 || h <= 0) return FullscreenOrientationTarget.Landscape
    val ratio = w.toFloat() / h.toFloat()
    return if (ratio < 0.88f) {
        FullscreenOrientationTarget.Portrait
    } else {
        FullscreenOrientationTarget.Landscape
    }
}

/**
 * Classifies an Android `OrientationEventListener` angle (`0..359`, or `-1` when flat) with
 * generous hysteresis dead-zones to avoid jittery orientation flipping.
 */
fun classifySensorOrientationAngle(angleDegrees: Int): SensorOrientationZone {
    if (angleDegrees < 0) return SensorOrientationZone.Ambiguous
    val norm = ((angleDegrees % 360) + 360) % 360
    return when {
        norm <= 25 || norm >= 335 -> SensorOrientationZone.Portrait
        norm in 65..115 || norm in 245..295 -> SensorOrientationZone.Landscape
        else -> SensorOrientationZone.Ambiguous
    }
}

/**
 * Evaluates whether physical device rotation should enter or exit fullscreen while respecting a
 * user's manual toggle override until the physical device aligns with that manual choice.
 */
fun evaluateAutoRotateSensorEvent(
    zone: SensorOrientationZone,
    currentFullscreen: Boolean,
    manualOverrideFullscreen: Boolean?,
    isPortraitVideo: Boolean
): AutoRotateDecision {
    if (isPortraitVideo || zone == SensorOrientationZone.Ambiguous) {
        return AutoRotateDecision(currentFullscreen, manualOverrideFullscreen)
    }
    val desiredBySensor = zone == SensorOrientationZone.Landscape
    if (manualOverrideFullscreen != null) {
        return if (desiredBySensor == manualOverrideFullscreen) {
            // Device physically reached the manually chosen state; release override cleanly.
            AutoRotateDecision(currentFullscreen, null)
        } else {
            // Keep respecting manual button action until user rotates back.
            AutoRotateDecision(currentFullscreen, manualOverrideFullscreen)
        }
    }
    return AutoRotateDecision(desiredBySensor, null)
}

internal fun canonicalHeightBucket(rawHeight: Int): Int = when {
    rawHeight >= 4000 -> 4320
    rawHeight >= 2000 -> 2160
    rawHeight >= 1350 -> 1440
    rawHeight >= 1000 -> 1080
    rawHeight >= 680 -> 720
    rawHeight >= 450 -> 480
    rawHeight >= 340 -> 360
    else -> rawHeight
}

internal fun normalizeCodecShort(codecs: String?): String? {
    val c = codecs?.lowercase(Locale.ROOT)?.trim() ?: return null
    return when {
        c.startsWith("avc1") || c.contains("h264") -> "H.264"
        c.startsWith("hvc1") || c.startsWith("hev1") || c.contains("hevc") -> "HEVC"
        c.startsWith("vp9") || c.startsWith("vp09") -> "VP9"
        c.startsWith("av01") || c.contains("av1") -> "AV1"
        else -> null
    }
}

fun formatBitrateCompact(bitrateBps: Long?): String? {
    if (bitrateBps == null || bitrateBps <= 0L) return null
    return if (bitrateBps >= 1_000_000L) {
        val mbps = bitrateBps / 1_000_000.0
        String.format(Locale.US, "%.1f Mbps", mbps)
    } else {
        val kbps = (bitrateBps / 1000.0).roundToInt().coerceAtLeast(1)
        "$kbps kbps"
    }
}
