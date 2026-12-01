package com.charkle.android.core

import android.graphics.Bitmap
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Native Android media helpers powered directly by Android SDK (`MediaExtractor` / `MediaMuxer` /
 * `MediaMetadataRetriever`), enabling zero-FFmpeg lossless DASH MP4 remuxing and accurate keyframe
 * extraction on Android devices.
 */
object AndroidVideoMediaHelper {

    /**
     * Losslessly remuxes separate DASH video (`.m4s`/`.mp4`) and optional audio (`.m4s`/`.m4a`)
     * streams into a standard `.mp4` file without re-encoding.
     */
    fun muxDashTracksToMp4(
        videoFile: File,
        audioFile: File?,
        outputFile: File
    ): Boolean {
        if (!videoFile.isFile || videoFile.length() <= 0L) return false
        var videoExtractor: MediaExtractor? = null
        var audioExtractor: MediaExtractor? = null
        var muxer: MediaMuxer? = null
        var muxerStarted = false

        return try {
            outputFile.parentFile?.mkdirs()
            if (outputFile.exists()) outputFile.delete()

            videoExtractor = MediaExtractor().apply { setDataSource(videoFile.absolutePath) }
            val srcVideoTrack = selectFirstTrackByPrefix(videoExtractor, "video/")
            if (srcVideoTrack < 0) return false
            videoExtractor.selectTrack(srcVideoTrack)
            val videoFormat = videoExtractor.getTrackFormat(srcVideoTrack)

            var srcAudioTrack = -1
            var audioFormat: MediaFormat? = null
            if (audioFile != null && audioFile.isFile && audioFile.length() > 0L) {
                audioExtractor = MediaExtractor().apply { setDataSource(audioFile.absolutePath) }
                srcAudioTrack = selectFirstTrackByPrefix(audioExtractor, "audio/")
                if (srcAudioTrack >= 0) {
                    audioExtractor.selectTrack(srcAudioTrack)
                    audioFormat = audioExtractor.getTrackFormat(srcAudioTrack)
                }
            }

            muxer = MediaMuxer(outputFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            val dstVideoTrack = muxer.addTrack(videoFormat)
            val dstAudioTrack = if (audioFormat != null) muxer.addTrack(audioFormat) else -1
            muxer.start()
            muxerStarted = true

            val bufferSize = max(
                videoFormat.safeMaxInputSize(1024 * 1024),
                audioFormat?.safeMaxInputSize(256 * 1024) ?: (256 * 1024)
            ).coerceIn(256 * 1024, 8 * 1024 * 1024)
            val buffer = ByteBuffer.allocateDirect(bufferSize)

            copyExtractorSamples(videoExtractor, muxer, dstVideoTrack, buffer)
            if (audioExtractor != null && dstAudioTrack >= 0) {
                copyExtractorSamples(audioExtractor, muxer, dstAudioTrack, buffer)
            }

            muxer.stop()
            muxerStarted = false
            outputFile.isFile && outputFile.length() > 4096L
        } catch (_: Throwable) {
            runCatching { if (outputFile.exists()) outputFile.delete() }
            false
        } finally {
            runCatching { videoExtractor?.release() }
            runCatching { audioExtractor?.release() }
            if (muxer != null) {
                if (muxerStarted) {
                    runCatching { muxer.stop() }
                }
                runCatching { muxer.release() }
            }
        }
    }

    /**
     * Extracts a single video frame at [positionMs] from a local video file and encodes a bounded
     * JPEG (`<= maxSide` px) for cover updates (`<= 1600px`) or clip thumbnails (`<= 480px`).
     */
    fun extractLocalVideoFrameJpeg(
        videoFile: File,
        positionMs: Long,
        maxSide: Int = 1600,
        quality: Int = 90
    ): ByteArray? {
        if (!videoFile.isFile) return null
        val retriever = MediaMetadataRetriever()
        var frame: Bitmap? = null
        var scaled: Bitmap? = null
        return try {
            retriever.setDataSource(videoFile.absolutePath)
            val timeUs = (positionMs.coerceAtLeast(0L)) * 1000L
            frame = retriever.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST)
                ?: retriever.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: return null
            val longest = max(frame.width, frame.height)
            val outputBitmap = if (longest > maxSide && longest > 0) {
                val ratio = maxSide.toFloat() / longest.toFloat()
                val w = (frame.width * ratio).roundToInt().coerceAtLeast(1)
                val h = (frame.height * ratio).roundToInt().coerceAtLeast(1)
                scaled = Bitmap.createScaledBitmap(frame, w, h, true)
                scaled
            } else {
                frame
            }
            val out = ByteArrayOutputStream()
            val ok = outputBitmap.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(50, 96), out)
            if (ok && out.size() > 0) out.toByteArray() else null
        } catch (_: Throwable) {
            null
        } finally {
            if (scaled != null && scaled !== frame) {
                runCatching { scaled.recycle() }
            }
            runCatching { frame?.recycle() }
            runCatching { retriever.release() }
        }
    }

    /**
     * Extracts a single video frame at [positionMs] from a remote HTTP direct stream URL (with
     * custom `Referer` / `User-Agent` headers) for streaming "设当前帧为封面" fallback.
     */
    fun extractRemoteVideoFrameJpeg(
        streamUrl: String,
        headers: Map<String, String>,
        positionMs: Long,
        maxSide: Int = 1600,
        quality: Int = 90
    ): ByteArray? {
        if (streamUrl.isBlank()) return null
        val retriever = MediaMetadataRetriever()
        var frame: Bitmap? = null
        var scaled: Bitmap? = null
        return try {
            retriever.setDataSource(streamUrl, headers)
            val timeUs = (positionMs.coerceAtLeast(0L)) * 1000L
            frame = retriever.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: return null
            val longest = max(frame.width, frame.height)
            val outputBitmap = if (longest > maxSide && longest > 0) {
                val ratio = maxSide.toFloat() / longest.toFloat()
                val w = (frame.width * ratio).roundToInt().coerceAtLeast(1)
                val h = (frame.height * ratio).roundToInt().coerceAtLeast(1)
                scaled = Bitmap.createScaledBitmap(frame, w, h, true)
                scaled
            } else {
                frame
            }
            val out = ByteArrayOutputStream()
            val ok = outputBitmap.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(50, 96), out)
            if (ok && out.size() > 0) out.toByteArray() else null
        } catch (_: Throwable) {
            null
        } finally {
            if (scaled != null && scaled !== frame) {
                runCatching { scaled.recycle() }
            }
            runCatching { frame?.recycle() }
            runCatching { retriever.release() }
        }
    }

    /** Encodes an already-captured [Bitmap] into a bounded JPEG without mutating the source bitmap. */
    fun encodeBitmapToBoundedJpeg(
        source: Bitmap,
        maxSide: Int = 1600,
        quality: Int = 90
    ): ByteArray? {
        var scaled: Bitmap? = null
        return try {
            val longest = max(source.width, source.height)
            val target = if (longest > maxSide && longest > 0) {
                val ratio = maxSide.toFloat() / longest.toFloat()
                val w = (source.width * ratio).roundToInt().coerceAtLeast(1)
                val h = (source.height * ratio).roundToInt().coerceAtLeast(1)
                scaled = Bitmap.createScaledBitmap(source, w, h, true)
                scaled
            } else {
                source
            }
            val out = ByteArrayOutputStream()
            val ok = target.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(50, 96), out)
            if (ok && out.size() > 0) out.toByteArray() else null
        } catch (_: Throwable) {
            null
        } finally {
            if (scaled != null && scaled !== source) {
                runCatching { scaled.recycle() }
            }
        }
    }

    private fun selectFirstTrackByPrefix(extractor: MediaExtractor, mimePrefix: String): Int {
        for (i in 0 until extractor.trackCount) {
            val fmt = extractor.getTrackFormat(i)
            val mime = fmt.getString(MediaFormat.KEY_MIME)?.lowercase().orEmpty()
            if (mime.startsWith(mimePrefix)) {
                return i
            }
        }
        return -1
    }

    private fun MediaFormat.safeMaxInputSize(defaultBytes: Int): Int {
        return if (containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
            runCatching { getInteger(MediaFormat.KEY_MAX_INPUT_SIZE) }.getOrDefault(defaultBytes)
        } else {
            defaultBytes
        }
    }

    private fun copyExtractorSamples(
        extractor: MediaExtractor,
        muxer: MediaMuxer,
        muxerTrackIndex: Int,
        buffer: ByteBuffer
    ) {
        val info = MediaCodec.BufferInfo()
        var lastPtsUs = -1L
        while (true) {
            buffer.clear()
            val sampleSize = extractor.readSampleData(buffer, 0)
            if (sampleSize < 0) break
            val rawPts = extractor.sampleTime.coerceAtLeast(0L)
            // Enforce monotonic presentation timestamps for strict MediaMuxer compatibility.
            val safePts = if (lastPtsUs >= 0L && rawPts < lastPtsUs) lastPtsUs else rawPts
            lastPtsUs = safePts
            info.offset = 0
            info.size = sampleSize
            info.presentationTimeUs = safePts
            info.flags = mapExtractorFlagsToCodecFlags(extractor.sampleFlags)
            muxer.writeSampleData(muxerTrackIndex, buffer, info)
            extractor.advance()
        }
    }

    private fun mapExtractorFlagsToCodecFlags(sampleFlags: Int): Int {
        var codecFlags = 0
        if ((sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC) != 0) {
            codecFlags = codecFlags or MediaCodec.BUFFER_FLAG_KEY_FRAME
        }
        if ((sampleFlags and MediaExtractor.SAMPLE_FLAG_PARTIAL_FRAME) != 0) {
            codecFlags = codecFlags or MediaCodec.BUFFER_FLAG_PARTIAL_FRAME
        }
        return codecFlags
    }
}
