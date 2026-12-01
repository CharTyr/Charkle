@file:androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)

package com.charkle.android.ui.detail.player

import android.content.Context
import android.net.Uri
import android.os.Build
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.dash.DashMediaSource
import androidx.media3.exoplayer.dash.manifest.DashManifestParser
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.MergingMediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import com.charkle.android.core.VideoDashManifestDto
import com.charkle.android.core.VideoDashVideoTrackDto
import com.charkle.android.core.VideoDirectStreamDto
import com.charkle.android.core.VideoStreamPlaybackPlanDto
import java.io.File
import java.util.Locale

private const val DEFAULT_PLAYER_UA =
    "Mozilla/5.0 (Linux; Android 15; Pixel 9 Pro) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

enum class VideoContentScaleMode(val label: String) {
    Fit("适应画面"),
    Crop("铺满裁剪"),
    Fill("拉伸填满")
}

enum class NativeStreamEngineMode {
    LocalFile,
    DashMpd,
    DashMerged,
    DirectHls,
    DirectProgressive
}

sealed interface CharklePlayerSource {
    data class LocalFile(val file: File) : CharklePlayerSource
    data class OnlinePlan(val plan: VideoStreamPlaybackPlanDto) : CharklePlayerSource
}

data class ActiveCaptureSource(
    val localFile: File? = null,
    val streamUrl: String? = null,
    val httpHeaders: Map<String, String> = emptyMap()
)

val PLAYBACK_SPEED_PRESETS = listOf(0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f)

/**
 * Unified Media3 ExoPlayer controller powering both inline detail cards and immersive fullscreen
 * playback across all Charkle video formats:
 * - Local files (`file://`)
 * - Multi-resolution MPEG-DASH (`DashMediaSource` from in-memory `<MPD>` + `MergingMediaSource` fallback)
 * - Adaptive HLS (`.m3u8` via `HlsMediaSource` with live `Tracks` quality switching)
 * - Multi-variant progressive HTTP streams (`ProgressiveMediaSource`)
 */
@Stable
class CharkleVideoPlayerController(
    context: Context,
    private val source: CharklePlayerSource,
    private val preferredQualityMode: String = "auto",
    private val initialPlayWhenReady: Boolean = true,
    private val onAllNativeSourcesFailed: () -> Unit = {}
) {
    private val appContext = context.applicationContext
    private val allowAv1: Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q

    val player: ExoPlayer = ExoPlayer.Builder(appContext)
        .setTrackSelector(DefaultTrackSelector(appContext))
        .build()

    // Observable playback state
    var isPlaying by mutableStateOf(false)
        private set
    var isMuted by mutableStateOf(false)
        private set
    var isBuffering by mutableStateOf(true)
        private set
    var isEnded by mutableStateOf(false)
        private set
    var hasRenderedFirstFrame by mutableStateOf(false)
        private set
    var positionMs by mutableLongStateOf(0L)
        private set
    var durationMs by mutableLongStateOf(0L)
        private set
    var bufferedPositionMs by mutableLongStateOf(0L)
        private set
    var videoWidth by mutableIntStateOf(0)
        private set
    var videoHeight by mutableIntStateOf(0)
        private set
    var playbackSpeed by mutableFloatStateOf(1.0f)
        private set
    var isTempSpeedBoosting by mutableStateOf(false)
        private set
    var contentScaleMode by mutableStateOf(VideoContentScaleMode.Fit)
        private set
    var activeEngineMode by mutableStateOf(NativeStreamEngineMode.LocalFile)
        private set
    var qualityOptions by mutableStateOf<List<PlayerQualityOption>>(emptyList())
        private set
    var selectedQualityId by mutableStateOf("auto")
        private set
    var activeRenderedHeight by mutableIntStateOf(0)
        private set
    var activeRenderedFps by mutableIntStateOf(0)
        private set
    var activeRenderedCodec by mutableStateOf<String?>(null)
        private set
    var isSwitchingQuality by mutableStateOf(false)
        private set
    var errorMessage by mutableStateOf<String?>(null)
        private set

    // Internal fallback tracking
    private var released = false
    private var speedBeforeTempBoost = 1.0f
    private var dashManifest: VideoDashManifestDto? = null
    private var directHlsStreams: List<VideoDirectStreamDto> = emptyList()
    private var directProgressiveStreams: List<VideoDirectStreamDto> = emptyList()
    private var activeHlsIndex = 0
    private var activeProgressiveIndex = 0
    private var activeDashMergedTrackId: String? = null
    private var activeDashMergedVideoMirrorIdx = 0
    private var activeDashMergedAudioMirrorIdx = 0
    private var initialQualityAppliedForTracks = false
    private var pendingTrackSelectionAfterPrepare: PlayerQualityOption? = null

    val selectedQualityOption: PlayerQualityOption?
        get() = qualityOptions.firstOrNull { it.id == selectedQualityId }
            ?: qualityOptions.firstOrNull { it.kind != PlayerQualityKind.Locked }

    val activeQualityShortBadge: String
        get() {
            val selected = selectedQualityOption
            if (activeEngineMode == NativeStreamEngineMode.LocalFile) {
                val h = activeRenderedHeight.takeIf { it > 0 } ?: videoHeight.takeIf { it > 0 }
                return if (h != null) "本地 ${shortResolutionLabel(h, activeRenderedFps.takeIf { it > 0 })}" else "本地原片"
            }
            if (selected == null) {
                val h = activeRenderedHeight.takeIf { it > 0 } ?: videoHeight.takeIf { it > 0 }
                return if (h != null) shortResolutionLabel(h, activeRenderedFps.takeIf { it > 0 }) else "清晰度"
            }
            if (selected.kind == PlayerQualityKind.Auto) {
                val h = activeRenderedHeight.takeIf { it > 0 } ?: videoHeight.takeIf { it > 0 }
                return if (h != null) "自动 ${shortResolutionLabel(h)}" else "自动"
            }
            return selected.shortLabel
        }

    val activeSourceTechBadge: String
        get() = when (activeEngineMode) {
            NativeStreamEngineMode.LocalFile -> "本地原片"
            NativeStreamEngineMode.DashMpd, NativeStreamEngineMode.DashMerged -> "高清流"
            NativeStreamEngineMode.DirectHls -> "HLS 自适应"
            NativeStreamEngineMode.DirectProgressive -> "在线直链"
        }

    val activeResolutionDetail: String?
        get() {
            val h = activeRenderedHeight.takeIf { it > 0 } ?: videoHeight.takeIf { it > 0 }
            val fps = activeRenderedFps.takeIf { it >= 48 }
            val codec = activeRenderedCodec ?: selectedQualityOption?.codec
            val parts = buildList {
                if (h != null) add(shortResolutionLabel(h, fps))
                if (codec != null) add(codec)
            }
            return parts.takeIf { it.isNotEmpty() }?.joinToString(" ")
        }

    private val listener = object : Player.Listener {
        override fun onIsPlayingChanged(playing: Boolean) {
            isPlaying = playing
            syncProgressNow()
        }

        override fun onPlaybackStateChanged(playbackState: Int) {
            isBuffering = playbackState == Player.STATE_BUFFERING
            isEnded = playbackState == Player.STATE_ENDED
            if (playbackState == Player.STATE_READY) {
                isSwitchingQuality = false
                errorMessage = null
            }
            syncProgressNow()
        }

        override fun onRenderedFirstFrame() {
            hasRenderedFirstFrame = true
            isSwitchingQuality = false
        }

        override fun onVideoSizeChanged(size: VideoSize) {
            if (size.width > 0 && size.height > 0) {
                videoWidth = size.width
                videoHeight = size.height
            }
        }

        override fun onTracksChanged(tracks: Tracks) {
            updateActiveTrackTelemetry(tracks)
            if (activeEngineMode == NativeStreamEngineMode.DirectHls) {
                refreshHlsQualityOptionsFromTracks(tracks)
            }
            val pending = pendingTrackSelectionAfterPrepare
            if (pending != null) {
                if (applyTrackOverride(pending)) {
                    pendingTrackSelectionAfterPrepare = null
                }
            } else if (!initialQualityAppliedForTracks &&
                (activeEngineMode == NativeStreamEngineMode.DashMpd || activeEngineMode == NativeStreamEngineMode.DirectHls)
            ) {
                val chosen = pickInitialQualityOption(qualityOptions, preferredQualityMode)
                if (chosen != null) {
                    initialQualityAppliedForTracks = true
                    selectedQualityId = chosen.id
                    applyTrackOverride(chosen)
                }
            }
        }

        override fun onPlayerError(error: PlaybackException) {
            handlePlaybackError(error)
        }
    }

    init {
        player.addListener(listener)
        initializePlayback()
    }

    private fun initializePlayback() {
        when (source) {
            is CharklePlayerSource.LocalFile -> {
                activeEngineMode = NativeStreamEngineMode.LocalFile
                qualityOptions = listOf(
                    PlayerQualityOption(
                        id = "local:original",
                        label = "本地原画",
                        shortLabel = "本地原片",
                        kind = PlayerQualityKind.LocalOriginal,
                        badge = "离线文件"
                    )
                )
                selectedQualityId = "local:original"
                player.setMediaItem(MediaItem.fromUri(Uri.fromFile(source.file)))
                player.prepare()
                player.playWhenReady = initialPlayWhenReady
            }

            is CharklePlayerSource.OnlinePlan -> {
                val plan = source.plan
                dashManifest = plan.dashManifest?.takeIf { it.videoTracks.isNotEmpty() }
                directHlsStreams = plan.directStreams.filter { it.isHls && it.url.isNotBlank() }
                directProgressiveStreams = plan.directStreams.filter { !it.isHls && it.url.isNotBlank() }

                val manifest = dashManifest
                if (manifest != null && tryStartDashMpd(manifest, plan.lockedQualities, resumePosMs = 0L, play = initialPlayWhenReady)) {
                    return
                }
                if (manifest != null && tryStartDashMerged(manifest, plan.lockedQualities, preferredTrackId = null, resumePosMs = 0L, play = initialPlayWhenReady)) {
                    return
                }
                if (tryStartHls(plan.lockedQualities, resumePosMs = 0L, play = initialPlayWhenReady)) {
                    return
                }
                if (tryStartProgressive(plan.lockedQualities, preferredIndex = null, resumePosMs = 0L, play = initialPlayWhenReady)) {
                    return
                }
                errorMessage = "当前视频流不可用"
                onAllNativeSourcesFailed()
            }
        }
    }

    private fun buildHttpDataSourceFactory(headers: Map<String, String>): DefaultHttpDataSource.Factory {
        val uaEntry = headers.entries.firstOrNull { it.key.equals("user-agent", ignoreCase = true) }
        val filtered = headers.filterKeys {
            !it.equals("user-agent", ignoreCase = true) && !it.equals("cookie", ignoreCase = true)
        }
        return DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(25_000)
            .setUserAgent(uaEntry?.value?.takeIf { it.isNotBlank() } ?: DEFAULT_PLAYER_UA)
            .apply {
                if (filtered.isNotEmpty()) {
                    setDefaultRequestProperties(filtered)
                }
            }
    }

    private fun tryStartDashMpd(
        manifest: VideoDashManifestDto,
        lockedQualities: List<com.charkle.android.core.VideoLockedQualityOptionDto>,
        resumePosMs: Long,
        play: Boolean
    ): Boolean {
        val xml = buildStaticDashMpdXml(manifest, allowAv1 = allowAv1) ?: return false
        val parsed = runCatching {
            DashManifestParser().parse(
                Uri.parse("https://charkle.local/manifest.mpd"),
                xml.byteInputStream(Charsets.UTF_8)
            )
        }.getOrNull() ?: return false

        val options = buildDashQualityOptions(
            manifest = manifest,
            lockedQualities = lockedQualities,
            includeAutoOption = true,
            allowAv1 = allowAv1
        )
        if (options.none { it.kind != PlayerQualityKind.Locked }) return false

        val initial = pickInitialQualityOption(options, preferredQualityMode)
            ?: options.firstOrNull { it.kind != PlayerQualityKind.Locked }
            ?: return false

        activeEngineMode = NativeStreamEngineMode.DashMpd
        qualityOptions = options
        selectedQualityId = initial.id
        initialQualityAppliedForTracks = true
        pendingTrackSelectionAfterPrepare = initial

        val httpFactory = buildHttpDataSourceFactory(manifest.httpHeaders)
        val dashSource = DashMediaSource.Factory(httpFactory).createMediaSource(parsed)
        clearVideoTrackOverrides()
        player.setMediaSource(dashSource)
        player.prepare()
        if (resumePosMs > 0L) player.seekTo(resumePosMs)
        player.playWhenReady = play
        return true
    }

    private fun tryStartDashMerged(
        manifest: VideoDashManifestDto,
        lockedQualities: List<com.charkle.android.core.VideoLockedQualityOptionDto>,
        preferredTrackId: String?,
        resumePosMs: Long,
        play: Boolean
    ): Boolean {
        val options = buildDashQualityOptions(
            manifest = manifest,
            lockedQualities = lockedQualities,
            includeAutoOption = false,
            allowAv1 = allowAv1
        )
        val targetOption = if (preferredTrackId != null) {
            options.firstOrNull { it.id == preferredTrackId || preferredTrackId in it.dashTrackIds }
        } else {
            pickInitialQualityOption(options, preferredQualityMode)
        } ?: options.firstOrNull { it.kind != PlayerQualityKind.Locked } ?: return false

        val videoTrack = pickBestDashVideoTrackForOption(manifest, targetOption) ?: return false
        val videoUrls = buildList {
            if (videoTrack.baseUrl.isNotBlank()) add(videoTrack.baseUrl)
            addAll(videoTrack.backupUrls.filter { it.isNotBlank() && it != videoTrack.baseUrl })
        }
        val videoUrl = videoUrls.getOrNull(activeDashMergedVideoMirrorIdx) ?: return false

        val audioTrack = manifest.audioTracks.firstOrNull { it.baseUrl.isNotBlank() }
        val audioUrls = if (audioTrack != null) {
            buildList {
                add(audioTrack.baseUrl)
                addAll(audioTrack.backupUrls.filter { it.isNotBlank() && it != audioTrack.baseUrl })
            }
        } else {
            emptyList()
        }
        val audioUrl = audioUrls.getOrNull(activeDashMergedAudioMirrorIdx)

        val httpFactory = buildHttpDataSourceFactory(manifest.httpHeaders)
        val progFactory = ProgressiveMediaSource.Factory(httpFactory)
        val videoSource: MediaSource = progFactory.createMediaSource(MediaItem.fromUri(Uri.parse(videoUrl)))
        val mergedSource: MediaSource = if (audioUrl != null) {
            val audioSource = progFactory.createMediaSource(MediaItem.fromUri(Uri.parse(audioUrl)))
            MergingMediaSource(true, videoSource, audioSource)
        } else {
            videoSource
        }

        activeEngineMode = NativeStreamEngineMode.DashMerged
        qualityOptions = options
        selectedQualityId = targetOption.id
        activeDashMergedTrackId = videoTrack.id
        pendingTrackSelectionAfterPrepare = null
        clearVideoTrackOverrides()
        player.setMediaSource(mergedSource)
        player.prepare()
        if (resumePosMs > 0L) player.seekTo(resumePosMs)
        player.playWhenReady = play
        return true
    }

    private fun tryStartHls(
        lockedQualities: List<com.charkle.android.core.VideoLockedQualityOptionDto>,
        resumePosMs: Long,
        play: Boolean
    ): Boolean {
        val stream = directHlsStreams.getOrNull(activeHlsIndex) ?: return false
        activeEngineMode = NativeStreamEngineMode.DirectHls
        initialQualityAppliedForTracks = false
        pendingTrackSelectionAfterPrepare = null
        qualityOptions = buildList {
            add(
                PlayerQualityOption(
                    id = "auto",
                    label = "自动",
                    shortLabel = "自动",
                    kind = PlayerQualityKind.Auto,
                    badge = "自适应"
                )
            )
            lockedQualities.forEach { lq ->
                add(
                    PlayerQualityOption(
                        id = lq.id.ifBlank { "locked:${lq.height}" },
                        label = lq.label,
                        shortLabel = shortResolutionLabel(lq.height, lq.fps, lq.label),
                        kind = PlayerQualityKind.Locked,
                        height = lq.height,
                        fps = lq.fps,
                        badge = lq.badge,
                        requiresLogin = lq.requiresLogin,
                        requiresVip = lq.requiresVip,
                        bilibiliQn = lq.bilibiliQn
                    )
                )
            }
        }
        selectedQualityId = "auto"

        val httpFactory = buildHttpDataSourceFactory(stream.httpHeaders)
        val hlsSource = HlsMediaSource.Factory(httpFactory)
            .setAllowChunklessPreparation(true)
            .createMediaSource(MediaItem.fromUri(Uri.parse(stream.url)))
        clearVideoTrackOverrides()
        player.setMediaSource(hlsSource)
        player.prepare()
        if (resumePosMs > 0L) player.seekTo(resumePosMs)
        player.playWhenReady = play
        return true
    }

    private fun tryStartProgressive(
        lockedQualities: List<com.charkle.android.core.VideoLockedQualityOptionDto>,
        preferredIndex: Int?,
        resumePosMs: Long,
        play: Boolean
    ): Boolean {
        if (directProgressiveStreams.isEmpty()) return false
        val options = buildDirectStreamQualityOptions(directProgressiveStreams, lockedQualities)
        val chosen = if (preferredIndex != null) {
            options.firstOrNull { it.directStreamIndex == preferredIndex }
        } else {
            pickInitialQualityOption(options, preferredQualityMode)
        } ?: options.firstOrNull { it.kind == PlayerQualityKind.DirectStream } ?: return false

        val idx = chosen.directStreamIndex ?: 0
        val stream = directProgressiveStreams.getOrNull(idx) ?: return false
        activeEngineMode = NativeStreamEngineMode.DirectProgressive
        activeProgressiveIndex = idx
        qualityOptions = options
        selectedQualityId = chosen.id
        pendingTrackSelectionAfterPrepare = null

        val httpFactory = buildHttpDataSourceFactory(stream.httpHeaders)
        val mediaSource = ProgressiveMediaSource.Factory(httpFactory)
            .createMediaSource(MediaItem.fromUri(Uri.parse(stream.url)))
        clearVideoTrackOverrides()
        player.setMediaSource(mediaSource)
        player.prepare()
        if (resumePosMs > 0L) player.seekTo(resumePosMs)
        player.playWhenReady = play
        return true
    }

    private fun pickBestDashVideoTrackForOption(
        manifest: VideoDashManifestDto,
        option: PlayerQualityOption
    ): VideoDashVideoTrackDto? {
        val matching = if (option.dashTrackIds.isNotEmpty()) {
            val idSet = option.dashTrackIds.toSet()
            manifest.videoTracks.filter { it.id in idSet }
        } else {
            manifest.videoTracks
        }
        val pool = matching.ifEmpty { manifest.videoTracks }
        return pool.firstOrNull { allowAv1 || !it.codecs.startsWith("av01", ignoreCase = true) }
            ?: pool.firstOrNull()
    }

    private fun handlePlaybackError(error: PlaybackException) {
        if (released) return
        val resumePos = player.currentPosition.coerceAtLeast(0L)
        val shouldPlay = player.playWhenReady || isPlaying
        val plan = (source as? CharklePlayerSource.OnlinePlan)?.plan

        when (activeEngineMode) {
            NativeStreamEngineMode.LocalFile -> {
                errorMessage = "本地视频解码异常，请检查文件或重新下载"
                onAllNativeSourcesFailed()
            }

            NativeStreamEngineMode.DashMpd -> {
                val manifest = dashManifest
                if (manifest != null) {
                    activeDashMergedVideoMirrorIdx = 0
                    activeDashMergedAudioMirrorIdx = 0
                    if (tryStartDashMerged(
                            manifest = manifest,
                            lockedQualities = plan?.lockedQualities.orEmpty(),
                            preferredTrackId = selectedQualityId.takeIf { it != "auto" },
                            resumePosMs = resumePos,
                            play = shouldPlay
                        )
                    ) {
                        return
                    }
                }
                tryFallbackAfterDash(plan, resumePos, shouldPlay)
            }

            NativeStreamEngineMode.DashMerged -> {
                val manifest = dashManifest
                val currentTrack = manifest?.videoTracks?.firstOrNull { it.id == activeDashMergedTrackId }
                val nextVideoMirror = activeDashMergedVideoMirrorIdx + 1
                if (manifest != null && currentTrack != null && nextVideoMirror <= currentTrack.backupUrls.size) {
                    activeDashMergedVideoMirrorIdx = nextVideoMirror
                    if (tryStartDashMerged(
                            manifest = manifest,
                            lockedQualities = plan?.lockedQualities.orEmpty(),
                            preferredTrackId = currentTrack.id,
                            resumePosMs = resumePos,
                            play = shouldPlay
                        )
                    ) {
                        return
                    }
                }
                tryFallbackAfterDash(plan, resumePos, shouldPlay)
            }

            NativeStreamEngineMode.DirectHls -> {
                activeHlsIndex += 1
                if (tryStartHls(plan?.lockedQualities.orEmpty(), resumePos, shouldPlay)) {
                    return
                }
                activeProgressiveIndex = 0
                if (tryStartProgressive(plan?.lockedQualities.orEmpty(), preferredIndex = 0, resumePosMs = resumePos, play = shouldPlay)) {
                    return
                }
                errorMessage = error.errorCodeName
                onAllNativeSourcesFailed()
            }

            NativeStreamEngineMode.DirectProgressive -> {
                val nextIdx = activeProgressiveIndex + 1
                if (nextIdx < directProgressiveStreams.size &&
                    tryStartProgressive(plan?.lockedQualities.orEmpty(), preferredIndex = nextIdx, resumePosMs = resumePos, play = shouldPlay)
                ) {
                    return
                }
                errorMessage = error.errorCodeName
                onAllNativeSourcesFailed()
            }
        }
    }

    private fun tryFallbackAfterDash(
        plan: VideoStreamPlaybackPlanDto?,
        resumePos: Long,
        shouldPlay: Boolean
    ) {
        activeHlsIndex = 0
        if (tryStartHls(plan?.lockedQualities.orEmpty(), resumePos, shouldPlay)) {
            return
        }
        activeProgressiveIndex = 0
        if (tryStartProgressive(plan?.lockedQualities.orEmpty(), preferredIndex = 0, resumePosMs = resumePos, play = shouldPlay)) {
            return
        }
        errorMessage = "在线高清流连接失败"
        onAllNativeSourcesFailed()
    }

    private fun updateActiveTrackTelemetry(tracks: Tracks) {
        for (group in tracks.groups) {
            if (group.type != C.TRACK_TYPE_VIDEO) continue
            for (i in 0 until group.length) {
                if (group.isTrackSelected(i)) {
                    val fmt = group.getTrackFormat(i)
                    if (fmt.height > 0) activeRenderedHeight = fmt.height
                    if (fmt.frameRate > 0f) activeRenderedFps = kotlin.math.round(fmt.frameRate).toInt()
                    activeRenderedCodec = normalizeCodecShort(fmt.codecs ?: fmt.sampleMimeType)
                    return
                }
            }
        }
    }

    private fun refreshHlsQualityOptionsFromTracks(tracks: Tracks) {
        val variants = mutableListOf<HlsVariantDescriptor>()
        tracks.groups.forEachIndexed { gIdx, group ->
            if (group.type != C.TRACK_TYPE_VIDEO) return@forEachIndexed
            for (tIdx in 0 until group.length) {
                if (!group.isTrackSupported(tIdx)) continue
                val fmt = group.getTrackFormat(tIdx)
                if (fmt.height <= 0) continue
                variants.add(
                    HlsVariantDescriptor(
                        groupIndex = gIdx,
                        trackIndex = tIdx,
                        height = fmt.height,
                        width = fmt.width.coerceAtLeast(0),
                        fps = fmt.frameRate.takeIf { it > 0f }?.let { kotlin.math.round(it).toInt() },
                        bitrate = fmt.bitrate.takeIf { it > 0 }?.toLong(),
                        codec = normalizeCodecShort(fmt.codecs ?: fmt.sampleMimeType)
                    )
                )
            }
        }
        if (variants.isEmpty()) return
        val locked = (source as? CharklePlayerSource.OnlinePlan)?.plan?.lockedQualities.orEmpty()
        qualityOptions = buildHlsQualityOptions(variants, locked)
    }

    private fun clearVideoTrackOverrides() {
        player.trackSelectionParameters = player.trackSelectionParameters
            .buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
            .clearVideoSizeConstraints()
            .build()
    }

    private fun applyTrackOverride(option: PlayerQualityOption): Boolean {
        if (option.kind == PlayerQualityKind.Auto) {
            clearVideoTrackOverrides()
            return true
        }
        val tracks = player.currentTracks
        if (tracks.groups.isEmpty()) return false

        when (option.kind) {
            PlayerQualityKind.DashTrack -> {
                val targetIds = option.dashTrackIds.toSet()
                val builder = player.trackSelectionParameters
                    .buildUpon()
                    .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                    .clearVideoSizeConstraints()

                var applied = false
                for (group in tracks.groups) {
                    if (group.type != C.TRACK_TYPE_VIDEO) continue
                    val matched = mutableListOf<Int>()
                    for (i in 0 until group.length) {
                        if (!group.isTrackSupported(i)) continue
                        val fmt = group.getTrackFormat(i)
                        if (fmt.id != null && fmt.id in targetIds) {
                            matched.add(i)
                        }
                    }
                    if (matched.isNotEmpty()) {
                        builder.addOverride(TrackSelectionOverride(group.mediaTrackGroup, matched))
                        applied = true
                        break
                    }
                }
                if (!applied && option.height != null) {
                    for (group in tracks.groups) {
                        if (group.type != C.TRACK_TYPE_VIDEO) continue
                        val matched = (0 until group.length).filter { i ->
                            group.isTrackSupported(i) &&
                                canonicalHeightBucket(group.getTrackFormat(i).height) == canonicalHeightBucket(option.height)
                        }
                        if (matched.isNotEmpty()) {
                            builder.addOverride(TrackSelectionOverride(group.mediaTrackGroup, matched))
                            applied = true
                            break
                        }
                    }
                }
                if (applied) {
                    player.trackSelectionParameters = builder.build()
                }
                return applied
            }

            PlayerQualityKind.HlsTrack -> {
                val gIdx = option.hlsGroupIndex ?: return false
                val tIdx = option.hlsTrackIndex ?: return false
                val group = tracks.groups.getOrNull(gIdx) ?: return false
                if (group.type != C.TRACK_TYPE_VIDEO || tIdx !in 0 until group.length) return false
                player.trackSelectionParameters = player.trackSelectionParameters
                    .buildUpon()
                    .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                    .clearVideoSizeConstraints()
                    .setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, listOf(tIdx)))
                    .build()
                return true
            }

            else -> return true
        }
    }

    /**
     * Switches playback quality live on the existing `ExoPlayer` instance without closing the player
     * or losing playhead position.
     */
    fun selectQuality(option: PlayerQualityOption) {
        if (released || option.kind == PlayerQualityKind.Locked || option.kind == PlayerQualityKind.LocalOriginal) {
            return
        }
        if (option.id == selectedQualityId && !isSwitchingQuality) return
        selectedQualityId = option.id
        isSwitchingQuality = true

        when (activeEngineMode) {
            NativeStreamEngineMode.DashMpd, NativeStreamEngineMode.DirectHls -> {
                if (applyTrackOverride(option)) {
                    isSwitchingQuality = false
                } else {
                    pendingTrackSelectionAfterPrepare = option
                }
            }

            NativeStreamEngineMode.DashMerged -> {
                val manifest = dashManifest ?: return
                val plan = (source as? CharklePlayerSource.OnlinePlan)?.plan
                val pos = player.currentPosition.coerceAtLeast(0L)
                val shouldPlay = player.playWhenReady || isPlaying
                activeDashMergedVideoMirrorIdx = 0
                activeDashMergedAudioMirrorIdx = 0
                tryStartDashMerged(
                    manifest = manifest,
                    lockedQualities = plan?.lockedQualities.orEmpty(),
                    preferredTrackId = option.id,
                    resumePosMs = pos,
                    play = shouldPlay
                )
            }

            NativeStreamEngineMode.DirectProgressive -> {
                val idx = option.directStreamIndex ?: return
                val plan = (source as? CharklePlayerSource.OnlinePlan)?.plan
                val pos = player.currentPosition.coerceAtLeast(0L)
                val shouldPlay = player.playWhenReady || isPlaying
                tryStartProgressive(
                    lockedQualities = plan?.lockedQualities.orEmpty(),
                    preferredIndex = idx,
                    resumePosMs = pos,
                    play = shouldPlay
                )
            }

            NativeStreamEngineMode.LocalFile -> {
                isSwitchingQuality = false
            }
        }
    }

    fun togglePlayPause() {
        if (released) return
        if (player.isPlaying) {
            player.pause()
        } else {
            if (player.playbackState == Player.STATE_ENDED) {
                player.seekTo(0L)
            }
            player.play()
        }
    }

    fun play() {
        if (released) return
        if (player.playbackState == Player.STATE_ENDED) {
            player.seekTo(0L)
        }
        player.play()
    }

    fun pause() {
        if (released) return
        player.pause()
    }

    fun toggleMute() {
        updateMuted(!isMuted)
    }

    fun updateMuted(muted: Boolean) {
        if (released) return
        isMuted = muted
        player.volume = if (muted) 0f else 1f
    }

    fun setActivePage(active: Boolean) {
        if (released) return
        if (active) {
            if (!isEnded) {
                player.playWhenReady = true
            }
        } else {
            player.pause()
            player.playWhenReady = false
        }
    }

    fun seekTo(targetMs: Long) {
        if (released) return
        val maxDur = if (durationMs > 0L) durationMs else Long.MAX_VALUE
        val clamped = targetMs.coerceIn(0L, maxDur)
        player.seekTo(clamped)
        positionMs = clamped
    }

    fun seekBy(deltaMs: Long) {
        val base = player.currentPosition.coerceAtLeast(0L)
        seekTo(base + deltaMs)
    }

    fun setSpeed(speed: Float) {
        if (released) return
        val clamped = speed.coerceIn(0.25f, 3.0f)
        playbackSpeed = clamped
        isTempSpeedBoosting = false
        player.playbackParameters = PlaybackParameters(clamped)
    }

    fun startTempSpeedBoost() {
        if (released || isTempSpeedBoosting || !player.isPlaying) return
        speedBeforeTempBoost = playbackSpeed
        isTempSpeedBoosting = true
        player.playbackParameters = PlaybackParameters(2.0f)
    }

    fun endTempSpeedBoost() {
        if (released || !isTempSpeedBoosting) return
        isTempSpeedBoosting = false
        player.playbackParameters = PlaybackParameters(speedBeforeTempBoost)
    }

    fun cycleContentScaleMode() {
        contentScaleMode = when (contentScaleMode) {
            VideoContentScaleMode.Fit -> VideoContentScaleMode.Crop
            VideoContentScaleMode.Crop -> VideoContentScaleMode.Fill
            VideoContentScaleMode.Fill -> VideoContentScaleMode.Fit
        }
    }

    fun setContentScale(mode: VideoContentScaleMode) {
        contentScaleMode = mode
    }

    fun syncProgressNow() {
        if (released) return
        val dur = player.duration
        if (dur > 0L && dur != C.TIME_UNSET) {
            durationMs = dur
        }
        positionMs = player.currentPosition.coerceAtLeast(0L)
        bufferedPositionMs = player.bufferedPosition.coerceAtLeast(positionMs)
    }

    fun activeCaptureSource(): ActiveCaptureSource {
        return when (source) {
            is CharklePlayerSource.LocalFile -> ActiveCaptureSource(localFile = source.file)
            is CharklePlayerSource.OnlinePlan -> {
                when (activeEngineMode) {
                    NativeStreamEngineMode.DashMpd, NativeStreamEngineMode.DashMerged -> {
                        val manifest = dashManifest
                        val track = selectedQualityOption?.let { opt ->
                            manifest?.let { pickBestDashVideoTrackForOption(it, opt) }
                        } ?: manifest?.videoTracks?.firstOrNull()
                        ActiveCaptureSource(
                            streamUrl = track?.baseUrl,
                            httpHeaders = manifest?.httpHeaders.orEmpty()
                        )
                    }
                    NativeStreamEngineMode.DirectProgressive -> {
                        val stream = directProgressiveStreams.getOrNull(activeProgressiveIndex)
                        ActiveCaptureSource(
                            streamUrl = stream?.url,
                            httpHeaders = stream?.httpHeaders.orEmpty()
                        )
                    }
                    NativeStreamEngineMode.DirectHls -> {
                        val stream = directHlsStreams.getOrNull(activeHlsIndex)
                        ActiveCaptureSource(
                            streamUrl = stream?.url,
                            httpHeaders = stream?.httpHeaders.orEmpty()
                        )
                    }
                    NativeStreamEngineMode.LocalFile -> ActiveCaptureSource()
                }
            }
        }
    }

    fun release() {
        if (released) return
        released = true
        player.removeListener(listener)
        player.release()
    }
}

fun formatPlayerSpeedLabel(speed: Float): String {
    return if (speed == 1.0f) {
        "倍速"
    } else if (speed == 2.0f) {
        "2.0x"
    } else {
        val text = String.format(Locale.US, "%.2fx", speed).replace(".00x", ".0x")
        if (text.endsWith("0x") && !text.endsWith(".0x")) text.dropLast(2) + "x" else text
    }
}
