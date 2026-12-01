package com.charkle.android.core

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.pdf.PdfRenderer
import android.media.MediaMetadataRetriever
import android.os.Build
import android.os.ParcelFileDescriptor
import uniffi.charkle_android_ffi.AndroidThumbnailBridge
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Locale
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Native Android `ShellThumbnailProvider` implementation wired into `charkle-core`'s `MediaPipeline`:
 * - `.pdf` -> `PdfRenderer` authentic page-1 bitmap on pure-white sheet
 * - `.mp4/.mov/.m4v/.webm/.mkv/.avi` -> `MediaMetadataRetriever` keyframe thumbnail
 * - `.heic/.heif/.avif/.webp/.bmp` -> Android `ImageDecoder` / `BitmapFactory` fallback
 */
class AndroidThumbnailBridgeImpl : AndroidThumbnailBridge {

    override fun generateThumbnailPng(filePath: String, maxSide: UInt): ByteArray? {
        val file = File(filePath)
        if (!file.isFile || file.length() <= 0L) return null
        val targetMax = maxSide.toInt().coerceIn(128, 1600)
        val ext = file.extension.lowercase(Locale.ROOT)

        val bitmap: Bitmap = when (ext) {
            "pdf" -> renderPdfFirstPage(file, targetMax)
            "mp4", "mov", "m4v", "webm", "mkv", "avi", "3gp" -> extractVideoFrame(file, targetMax)
            "heic", "heif", "avif", "webp", "bmp", "ico", "jpg", "jpeg", "png", "gif" ->
                decodeImageBitmap(file, targetMax)
            else -> null
        } ?: return null

        return try {
            val out = ByteArrayOutputStream(32 * 1024)
            if (bitmap.compress(Bitmap.CompressFormat.PNG, 92, out)) {
                out.toByteArray().takeIf { it.isNotEmpty() }
            } else {
                null
            }
        } catch (_: Throwable) {
            null
        } finally {
            if (!bitmap.isRecycled) {
                runCatching { bitmap.recycle() }
            }
        }
    }

    private fun renderPdfFirstPage(file: File, maxSide: Int): Bitmap? {
        var pfd: ParcelFileDescriptor? = null
        var renderer: PdfRenderer? = null
        return try {
            pfd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
            renderer = PdfRenderer(pfd)
            if (renderer.pageCount <= 0) return null
            renderer.openPage(0).use { page ->
                val rawW = page.width.coerceAtLeast(1).toFloat()
                val rawH = page.height.coerceAtLeast(1).toFloat()
                val scale = min(maxSide / rawW, maxSide / rawH).coerceIn(0.1f, 3.0f)
                val w = (rawW * scale).roundToInt().coerceIn(1, maxSide)
                val h = (rawH * scale).roundToInt().coerceIn(1, maxSide)
                val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                bmp.eraseColor(Color.WHITE)
                page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                bmp
            }
        } catch (_: Throwable) {
            null
        } finally {
            runCatching { renderer?.close() }
            runCatching { pfd?.close() }
        }
    }

    private fun extractVideoFrame(file: File, maxSide: Int): Bitmap? {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(file.absolutePath)
            val frame = retriever.getFrameAtTime(1_000_000L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: retriever.getFrameAtTime(0L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: return null
            scaleDownIfNeeded(frame, maxSide)
        } catch (_: Throwable) {
            null
        } finally {
            runCatching { retriever.release() }
        }
    }

    private fun decodeImageBitmap(file: File, maxSide: Int): Bitmap? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val source = ImageDecoder.createSource(file)
                val decoded = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    val w = info.size.width.coerceAtLeast(1)
                    val h = info.size.height.coerceAtLeast(1)
                    val longest = maxOf(w, h)
                    if (longest > maxSide) {
                        val ratio = maxSide.toFloat() / longest.toFloat()
                        decoder.setTargetSize(
                            (w * ratio).roundToInt().coerceAtLeast(1),
                            (h * ratio).roundToInt().coerceAtLeast(1)
                        )
                    }
                }
                scaleDownIfNeeded(decoded, maxSide)
            } else {
                val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(file.absolutePath, opts)
                val longest = maxOf(opts.outWidth, opts.outHeight)
                if (longest <= 0) return null
                var sample = 1
                while (longest / sample > maxSide * 2) sample *= 2
                val decodeOpts = BitmapFactory.Options().apply {
                    inSampleSize = sample
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                }
                val raw = BitmapFactory.decodeFile(file.absolutePath, decodeOpts) ?: return null
                scaleDownIfNeeded(raw, maxSide)
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun scaleDownIfNeeded(src: Bitmap, maxSide: Int): Bitmap {
        val w = src.width.coerceAtLeast(1)
        val h = src.height.coerceAtLeast(1)
        val longest = maxOf(w, h)
        if (longest <= maxSide) return src
        val ratio = maxSide.toFloat() / longest.toFloat()
        val targetW = (w * ratio).roundToInt().coerceAtLeast(1)
        val targetH = (h * ratio).roundToInt().coerceAtLeast(1)
        val scaled = Bitmap.createScaledBitmap(src, targetW, targetH, true)
        if (scaled !== src) {
            runCatching { src.recycle() }
        }
        return scaled
    }
}
