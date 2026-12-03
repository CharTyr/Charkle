package com.charkle.android.ui.detail

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.util.LruCache
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.automirrored.rounded.VolumeOff
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Forward10
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.GridOn
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Replay10
import androidx.compose.material.icons.rounded.ViewInAr
import androidx.compose.material.icons.rounded.ZoomIn
import androidx.compose.material.icons.rounded.ZoomOut
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import coil3.compose.AsyncImage
import com.charkle.android.ui.detail.player.CharkleInlineVideoPlayer
import com.charkle.android.ui.detail.player.CharklePlayerSource
import com.charkle.android.ui.detail.player.CharkleVideoPlayerController
import com.charkle.android.ui.detail.player.LocalFullscreenVideoHost
import com.charkle.android.ui.detail.player.NativeFullscreenVideoPayload
import com.charkle.android.core.AssetDto
import com.charkle.android.core.ExternalOpenResult
import com.charkle.android.core.Model3DMeshParser
import com.charkle.android.core.Parsed3DMesh
import com.charkle.android.core.documentFormatLabel
import com.charkle.android.core.formatFileSizeShort
import com.charkle.android.core.formatSocialDisplayHandle
import com.charkle.android.core.resolveMimeTypeForAsset
import com.charkle.android.store.AppToastTone
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentRadii
import com.charkle.android.designsystem.FluentSpinner
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.M3ExpressiveProgressBar
import com.charkle.android.designsystem.M3Motion
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.fluentCardBorder
import com.charkle.android.designsystem.parseHexColor
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Native Media3 ExoPlayer video stage powered by Charkle's custom Compose M3 player with fullscreen handoff.
 */
@Composable
fun VideoPlayerStage(
    file: File,
    isActivePage: Boolean = true,
    modifier: Modifier = Modifier
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val fullscreenHost = LocalFullscreenVideoHost.current
    val latestIsActivePage by rememberUpdatedState(isActivePage)

    val sessionKey = remember(file.absolutePath) { "rich-vid:${file.absolutePath}" }
    val isInFullscreen = fullscreenHost?.isSessionActive(sessionKey) == true

    val controller = remember(file.absolutePath) {
        CharkleVideoPlayerController(
            context = context,
            source = CharklePlayerSource.LocalFile(file),
            initialPlayWhenReady = isActivePage
        )
    }

    LaunchedEffect(controller, isActivePage) {
        controller.setActivePage(isActivePage)
    }

    DisposableEffect(lifecycleOwner, controller) {
        var resumeOnForeground = false
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_PAUSE -> {
                    if (controller.player.isPlaying || controller.player.playWhenReady) resumeOnForeground = true
                    controller.pause()
                }
                Lifecycle.Event.ON_STOP -> controller.pause()
                Lifecycle.Event.ON_RESUME -> {
                    if (resumeOnForeground && latestIsActivePage) controller.play()
                    resumeOnForeground = false
                }
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
            if (fullscreenHost?.isSessionActive(sessionKey) == true) {
                fullscreenHost.exitFullscreen(notifyCaller = false)
            }
            controller.release()
        }
    }

    CharkleInlineVideoPlayer(
        controller = controller,
        detachedToFullscreen = isInFullscreen,
        clips = emptyList(),
        autoRotateEnabled = true,
        onToggleAutoRotate = {},
        onEnterFullscreen = {
            fullscreenHost?.enterNativeFullscreen(
                NativeFullscreenVideoPayload(
                    sessionKey = sessionKey,
                    title = file.nameWithoutExtension.ifBlank { "视频播放" },
                    subtitleBadge = "本地视频",
                    controller = controller,
                    fallbackWidth = 16,
                    fallbackHeight = 9
                )
            )
        },
        modifier = modifier
            .fillMaxSize()
            .clip(FluentRadii.CardShape)
    )
}

/**
 * Material 3 Expressive Audio Player stage with `LinearWavyProgressIndicator` (`reduceMotion` safe)
 * and pill transport buttons.
 */
@Composable
fun AudioWavyPlayerStage(
    asset: AssetDto,
    file: File,
    isActivePage: Boolean = true,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current

    val player = remember(file.absolutePath) {
        ExoPlayer.Builder(context).build().apply {
            setMediaItem(MediaItem.fromUri(Uri.fromFile(file)))
            prepare()
        }
    }

    var isPlaying by remember(player) { mutableStateOf(false) }
    var isMuted by remember(player) { mutableStateOf(false) }
    var playbackError by remember(player) { mutableStateOf<String?>(null) }
    var positionMs by remember(player) { mutableLongStateOf(0L) }
    var durationMs by remember(player) {
        mutableLongStateOf(((asset.durationSeconds ?: 0.0) * 1000.0).toLong())
    }

    LaunchedEffect(player, isActivePage) {
        if (!isActivePage && player.isPlaying) player.pause()
    }

    DisposableEffect(lifecycleOwner, player) {
        val listener = object : Player.Listener {
            override fun onIsPlayingChanged(playing: Boolean) {
                isPlaying = playing
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                if (player.duration > 0L) durationMs = player.duration
                positionMs = player.currentPosition.coerceAtLeast(0L)
                isPlaying = player.isPlaying
                if (playbackState == Player.STATE_READY) playbackError = null
            }

            override fun onPlayerError(error: PlaybackException) {
                playbackError = error.localizedMessage ?: "音频解码失败，可使用外部播放器打开"
            }
        }
        player.addListener(listener)

        val lifecycleObserver = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_PAUSE || event == Lifecycle.Event.ON_STOP) {
                player.pause()
            }
        }
        lifecycleOwner.lifecycle.addObserver(lifecycleObserver)

        onDispose {
            lifecycleOwner.lifecycle.removeObserver(lifecycleObserver)
            player.removeListener(listener)
            player.release()
        }
    }

    LaunchedEffect(player, isPlaying) {
        if (player.duration > 0L) durationMs = player.duration
        positionMs = player.currentPosition.coerceAtLeast(0L)
        while (isPlaying) {
            positionMs = player.currentPosition.coerceAtLeast(0L)
            if (player.duration > 0L) durationMs = player.duration
            delay(180)
        }
    }

    val progress = if (durationMs > 0L) (positionMs.toFloat() / durationMs.toFloat()).coerceIn(0f, 1f) else 0f
    val peaks = remember(asset.id, asset.waveformPeaks) {
        if (asset.waveformPeaks.isNotEmpty()) {
            asset.waveformPeaks.take(72)
        } else {
            List(48) { idx ->
                val phase = (idx * 0.45f) + (asset.id.hashCode() and 7)
                (0.24f + 0.56f * kotlin.math.abs(sin(phase.toDouble())).toFloat()).coerceIn(0.14f, 0.92f)
            }
        }
    }
    val seekFraction: (Float) -> Unit = { frac ->
        val total = if (player.duration > 0L) player.duration else durationMs
        if (total > 0L) {
            val target = (total * frac.coerceIn(0f, 1f)).toLong()
            player.seekTo(target)
            positionMs = target
        }
    }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp)
            .clip(M3Radii.LargeShape)
            .background(c.elevatedSurface, M3Radii.LargeShape)
            .fluentCardBorder(M3Radii.LargeShape)
            .padding(22.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(88.dp)
                .clip(M3Radii.MediumShape)
                .background(c.accentSoft, M3Radii.MediumShape)
        ) {
            Icon(
                imageVector = Icons.Rounded.GraphicEq,
                contentDescription = null,
                tint = c.accent,
                modifier = Modifier.size(44.dp)
            )
        }

        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(
                text = asset.title,
                style = MaterialTheme.typography.titleMedium,
                color = c.textPrimary,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                textAlign = TextAlign.Center
            )
            Spacer(Modifier.height(2.dp))
            Text(
                text = listOfNotNull(
                    documentFormatLabel(asset).takeIf { it.isNotBlank() },
                    asset.fileSizeBytes.takeIf { it > 0L }?.let(::formatFileSizeShort)
                ).joinToString(" / ").ifBlank { asset.fileName },
                style = MaterialTheme.typography.bodySmall,
                color = c.textSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }

        if (playbackError != null) {
            Text(
                text = playbackError!!,
                style = MaterialTheme.typography.bodySmall,
                color = c.danger,
                textAlign = TextAlign.Center
            )
        }

        // Interactive scrubbable waveform canvas
        Column(
            modifier = Modifier.fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            val activeBarColor = c.accent
            val idleBarColor = c.textTertiary.copy(alpha = 0.36f)
            Canvas(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(64.dp)
                    .pointerInput(durationMs, peaks) {
                        detectTapGestures { tap ->
                            if (size.width > 0) seekFraction(tap.x / size.width.toFloat())
                        }
                    }
                    .pointerInput(durationMs, peaks) {
                        detectHorizontalDragGestures { change, _ ->
                            if (size.width > 0) {
                                seekFraction(change.position.x / size.width.toFloat())
                            }
                        }
                    }
            ) {
                val count = peaks.size.coerceAtLeast(1)
                val step = size.width / count.toFloat()
                val barW = (step * 0.62f).coerceIn(2.dp.toPx(), 6.dp.toPx())
                val centerY = size.height / 2f
                val maxHalf = (size.height * 0.44f).coerceAtLeast(4f)
                peaks.forEachIndexed { idx, rawPeak ->
                    val frac = idx.toFloat() / count.toFloat()
                    val h = (rawPeak.coerceIn(0.12f, 1f) * maxHalf * 2f).coerceAtLeast(4.dp.toPx())
                    val x = idx * step + (step - barW) / 2f
                    drawRoundRect(
                        color = if (frac <= progress) activeBarColor else idleBarColor,
                        topLeft = Offset(x, centerY - h / 2f),
                        size = Size(barW, h),
                        cornerRadius = CornerRadius(barW / 2f, barW / 2f)
                    )
                }
            }

            M3ExpressiveProgressBar(progress = progress)
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    formatTimeMs(positionMs),
                    style = MaterialTheme.typography.labelMedium.copy(fontFamily = FontFamily.Monospace),
                    color = c.textSecondary
                )
                Text(
                    formatTimeMs(durationMs),
                    style = MaterialTheme.typography.labelMedium.copy(fontFamily = FontFamily.Monospace),
                    color = c.textSecondary
                )
            }
        }

        Row(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            FluentButton(
                onClick = {
                    val target = (player.currentPosition - 10_000L).coerceAtLeast(0L)
                    player.seekTo(target)
                    positionMs = target
                },
                variant = FluentButtonVariant.Standard,
                size = FluentButtonSize.Sm
            ) {
                Icon(Icons.Rounded.Replay10, contentDescription = "后退10秒", modifier = Modifier.size(18.dp))
            }
            FluentButton(
                onClick = {
                    if (player.isPlaying) {
                        player.pause()
                    } else {
                        if (player.playbackState == Player.STATE_ENDED) player.seekTo(0L)
                        player.play()
                    }
                },
                variant = FluentButtonVariant.Accent,
                size = FluentButtonSize.Md,
                modifier = Modifier.width(102.dp)
            ) {
                Icon(
                    imageVector = if (isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                    contentDescription = if (isPlaying) "暂停" else "播放",
                    modifier = Modifier.size(20.dp)
                )
                Text(if (isPlaying) "暂停" else "播放", style = MaterialTheme.typography.labelLarge)
            }
            FluentButton(
                onClick = {
                    val maxPos = if (durationMs > 0L) durationMs else Long.MAX_VALUE
                    val target = (player.currentPosition + 10_000L).coerceAtMost(maxPos)
                    player.seekTo(target)
                    positionMs = target
                },
                variant = FluentButtonVariant.Standard,
                size = FluentButtonSize.Sm
            ) {
                Icon(Icons.Rounded.Forward10, contentDescription = "前进10秒", modifier = Modifier.size(18.dp))
            }
            FluentButton(
                onClick = {
                    isMuted = !isMuted
                    player.volume = if (isMuted) 0f else 1f
                },
                variant = FluentButtonVariant.Standard,
                size = FluentButtonSize.Sm
            ) {
                Icon(
                    imageVector = if (isMuted) Icons.AutoMirrored.Rounded.VolumeOff else Icons.AutoMirrored.Rounded.VolumeUp,
                    contentDescription = if (isMuted) "取消静音" else "静音",
                    modifier = Modifier.size(18.dp)
                )
            }
        }

        FluentButton(
            onClick = { openFileInExternalApp(context, file, resolveMimeTypeForAsset(asset)) },
            variant = FluentButtonVariant.Subtle,
            size = FluentButtonSize.Sm
        ) {
            Icon(Icons.AutoMirrored.Rounded.OpenInNew, contentDescription = null, modifier = Modifier.size(15.dp))
            Text("用其他应用打开", style = MaterialTheme.typography.labelMedium)
        }
    }
}

private class PdfDocumentSession(
    private val pfd: ParcelFileDescriptor,
    private val renderer: PdfRenderer
) {
    val pageCount: Int = renderer.pageCount

    private val mutex = Mutex()
    @Volatile
    private var closed = false

    private val bitmapCache = object : LruCache<Int, Bitmap>(24 * 1024) {
        override fun sizeOf(key: Int, value: Bitmap): Int = (value.byteCount / 1024).coerceAtLeast(1)
    }

    fun getCachedPage(pageIndex: Int): Bitmap? {
        if (closed) return null
        return synchronized(bitmapCache) { bitmapCache.get(pageIndex) }
    }

    suspend fun renderPage(pageIndex: Int): Bitmap? = withContext(Dispatchers.IO) {
        if (closed || pageIndex !in 0 until pageCount) return@withContext null
        getCachedPage(pageIndex)?.let { return@withContext it }

        mutex.withLock {
            if (closed) return@withContext null
            getCachedPage(pageIndex)?.let { return@withContext it }
            ensureActive()

            var uncommitted: Bitmap? = null
            try {
                renderer.openPage(pageIndex).use { page ->
                    val rawW = page.width.coerceAtLeast(1).toFloat()
                    val rawH = page.height.coerceAtLeast(1).toFloat()
                    val scale = min(MAX_PAGE_WIDTH_PX / rawW, MAX_PAGE_HEIGHT_PX / rawH).coerceAtMost(3f)
                    val targetW = (rawW * scale).roundToInt().coerceIn(1, MAX_PAGE_WIDTH_PX)
                    val targetH = (rawH * scale).roundToInt().coerceIn(1, MAX_PAGE_HEIGHT_PX)

                    val bmp = Bitmap.createBitmap(targetW, targetH, Bitmap.Config.ARGB_8888)
                    uncommitted = bmp
                    bmp.eraseColor(android.graphics.Color.WHITE)
                    page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    ensureActive()

                    synchronized(bitmapCache) {
                        if (!closed) {
                            bitmapCache.put(pageIndex, bmp)
                            uncommitted = null
                        }
                    }
                    if (uncommitted != null) {
                        bmp.recycle()
                        null
                    } else {
                        bmp
                    }
                }
            } catch (_: Throwable) {
                uncommitted?.recycle()
                null
            }
        }
    }

    fun closeAsyncSafe() {
        closed = true
        synchronized(bitmapCache) { bitmapCache.evictAll() }
        if (mutex.tryLock()) {
            try {
                runCatching { renderer.close() }
                runCatching { pfd.close() }
            } finally {
                mutex.unlock()
            }
        } else {
            Thread {
                kotlinx.coroutines.runBlocking {
                    mutex.withLock {
                        runCatching { renderer.close() }
                        runCatching { pfd.close() }
                    }
                }
            }.start()
        }
    }

    companion object {
        private const val MAX_PAGE_WIDTH_PX = 1080
        private const val MAX_PAGE_HEIGHT_PX = 2160

        fun open(file: File): PdfDocumentSession? {
            var pfd: ParcelFileDescriptor? = null
            var renderer: PdfRenderer? = null
            return try {
                pfd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
                renderer = PdfRenderer(pfd)
                PdfDocumentSession(pfd, renderer)
            } catch (_: Throwable) {
                runCatching { renderer?.close() }
                runCatching { pfd?.close() }
                null
            }
        }
    }
}

@Composable
fun PdfDocumentStage(
    file: File,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val context = LocalContext.current
    var session by remember(file.absolutePath) { mutableStateOf<PdfDocumentSession?>(null) }
    var loadFailed by remember(file.absolutePath) { mutableStateOf(false) }
    var zoomScale by remember(file.absolutePath) { mutableFloatStateOf(1f) }

    LaunchedEffect(file.absolutePath) {
        loadFailed = false
        val opened = withContext(Dispatchers.IO) { PdfDocumentSession.open(file) }
        if (opened == null || opened.pageCount <= 0) {
            opened?.closeAsyncSafe()
            loadFailed = true
        } else {
            session = opened
        }
    }

    DisposableEffect(session) {
        val current = session
        onDispose { current?.closeAsyncSafe() }
    }

    val activeSession = session
    when {
        loadFailed -> {
            Column(
                modifier = modifier
                    .fillMaxSize()
                    .padding(24.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.ErrorOutline,
                    contentDescription = null,
                    tint = c.textSecondary,
                    modifier = Modifier.size(32.dp)
                )
                Spacer(Modifier.height(10.dp))
                Text("无法预览此 PDF 文档", style = MaterialTheme.typography.titleSmall, color = c.textPrimary)
                Text("文件可能已损坏或受密码保护。", style = MaterialTheme.typography.bodySmall, color = c.textSecondary)
                Spacer(Modifier.height(14.dp))
                FluentButton(
                    onClick = { openFileInExternalApp(context, file, "application/pdf") },
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Sm
                ) {
                    Icon(Icons.AutoMirrored.Rounded.OpenInNew, contentDescription = null, modifier = Modifier.size(15.dp))
                    Text("用其他应用打开", style = MaterialTheme.typography.labelMedium)
                }
            }
        }
        activeSession == null -> {
            Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                FluentSpinner(size = 28.dp)
            }
        }
        else -> {
            Box(modifier = modifier.fillMaxSize()) {
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = 10.dp, bottom = 56.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    items(
                        count = activeSession.pageCount,
                        key = { idx -> "${file.absolutePath}:$idx" }
                    ) { idx ->
                        PdfPageCard(
                            session = activeSession,
                            pageIndex = idx,
                            totalPages = activeSession.pageCount,
                            zoomScale = zoomScale
                        )
                    }
                }

                // Compact floating zoom bar
                Surface(
                    shape = CircleShape,
                    color = c.elevatedSurface.copy(alpha = 0.94f),
                    shadowElevation = 3.dp,
                    modifier = Modifier
                        .align(Alignment.BottomEnd)
                        .padding(12.dp)
                        .border(0.75.dp, c.strokeDivider, CircleShape)
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(2.dp),
                        modifier = Modifier.padding(horizontal = 6.dp, vertical = 4.dp)
                    ) {
                        FluentButton(
                            onClick = { zoomScale = (zoomScale - 0.25f).coerceAtLeast(1f) },
                            enabled = zoomScale > 1.01f,
                            variant = FluentButtonVariant.Subtle,
                            size = FluentButtonSize.Sm
                        ) {
                            Icon(Icons.Rounded.ZoomOut, contentDescription = "缩小", modifier = Modifier.size(16.dp))
                        }
                        Text(
                            text = "${(zoomScale * 100).roundToInt()}%",
                            style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                            color = c.textPrimary,
                            modifier = Modifier.padding(horizontal = 4.dp)
                        )
                        FluentButton(
                            onClick = { zoomScale = (zoomScale + 0.25f).coerceAtMost(2.5f) },
                            enabled = zoomScale < 2.49f,
                            variant = FluentButtonVariant.Subtle,
                            size = FluentButtonSize.Sm
                        ) {
                            Icon(Icons.Rounded.ZoomIn, contentDescription = "放大", modifier = Modifier.size(16.dp))
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PdfPageCard(
    session: PdfDocumentSession,
    pageIndex: Int,
    totalPages: Int,
    zoomScale: Float = 1f
) {
    val c = LocalCharkleFluentColors.current
    val cached = remember(session, pageIndex) { session.getCachedPage(pageIndex) }
    val bitmap by produceState(initialValue = cached, key1 = session, key2 = pageIndex) {
        if (value == null) value = session.renderPage(pageIndex)
    }

    val bmp = bitmap
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .clip(FluentRadii.CardShape)
            .background(Color.White)
            .fluentCardBorder(FluentRadii.CardShape)
    ) {
        if (bmp != null) {
            val imageBitmap = remember(bmp) { bmp.asImageBitmap() }
            Image(
                bitmap = imageBitmap,
                contentDescription = "PDF 第 ${pageIndex + 1} 页",
                contentScale = ContentScale.FillWidth,
                modifier = Modifier
                    .fillMaxWidth()
                    .graphicsLayer {
                        scaleX = zoomScale
                        scaleY = zoomScale
                    }
            )
        } else {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .aspectRatio(0.707f)
                    .background(c.subtleSurface),
                contentAlignment = Alignment.Center
            ) {
                FluentSpinner(size = 24.dp)
            }
        }

        if (totalPages > 1) {
            Surface(
                shape = FluentRadii.ControlShape,
                color = c.acrylicDarkSurface,
                contentColor = Color.White,
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(10.dp)
            ) {
                Text(
                    text = "${pageIndex + 1} / $totalPages",
                    style = MaterialTheme.typography.labelSmall,
                    modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
                )
            }
        }
    }
}

internal data class ExternalOpenPlan(
    val file: File,
    val displayName: String,
    val mimeType: String,
    val readOnlyGrant: Boolean = true,
)

internal fun interface ExternalOpenDispatcher {
    fun open(plan: ExternalOpenPlan): ExternalOpenResult
}

internal fun buildExternalOpenPlan(asset: AssetDto, originalFile: File): ExternalOpenPlan {
    val mime = resolveMimeTypeForAsset(asset, originalFile.name)
    return ExternalOpenPlan(
        file = originalFile,
        displayName = originalFile.name.ifBlank { asset.fileName },
        mimeType = mime.ifBlank { "*/*" },
        readOnlyGrant = true,
    )
}

internal suspend fun openAssetOriginalExternally(
    asset: AssetDto,
    resolveOriginal: suspend (String) -> Result<File>,
    dispatcher: ExternalOpenDispatcher,
): ExternalOpenResult {
    if (asset.mediaKind == "webBookmark" && !com.charkle.android.core.hasPlayableBoundVideo(asset)) {
        return ExternalOpenResult.OriginalUnavailable("网页书签不支持作为本地文件打开")
    }
    val resolved = resolveOriginal(asset.id).getOrElse { err ->
        if (err is kotlinx.coroutines.CancellationException) throw err
        return ExternalOpenResult.OriginalUnavailable(err.message)
    }
    if (!com.charkle.android.core.isVerifiedOriginalFile(resolved)) {
        return ExternalOpenResult.OriginalUnavailable("原文件不可读取")
    }
    val plan = buildExternalOpenPlan(asset, resolved)
    return dispatcher.open(plan)
}

/** Opens a local original file in an external Android app via read-only FileProvider `ACTION_VIEW`. */
fun openFileInExternalAppWithResult(
    context: Context,
    file: File,
    mimeType: String,
): ExternalOpenResult {
    if (!file.isFile || !file.canRead()) {
        return ExternalOpenResult.OriginalUnavailable("原文件不可读取")
    }
    return try {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        val resolvedMime = mimeType.ifBlank { "*/*" }
        val viewIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, resolvedMime)
            clipData = ClipData.newRawUri(file.name, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        val pm = context.packageManager
        val handlers = pm.queryIntentActivities(viewIntent, PackageManager.MATCH_DEFAULT_ONLY)
        if (handlers.isEmpty() && resolvedMime != "*/*") {
            val wildcardIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "*/*")
                clipData = ClipData.newRawUri(file.name, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (pm.queryIntentActivities(wildcardIntent, PackageManager.MATCH_DEFAULT_ONLY).isEmpty()) {
                return ExternalOpenResult.NoHandler
            }
            val chooser = Intent.createChooser(wildcardIntent, "用其他应用打开").apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startActivity(chooser)
            return ExternalOpenResult.Opened
        }
        if (handlers.isEmpty()) {
            return ExternalOpenResult.NoHandler
        }
        val chooser = Intent.createChooser(viewIntent, "用其他应用打开").apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(chooser)
        ExternalOpenResult.Opened
    } catch (_: ActivityNotFoundException) {
        ExternalOpenResult.NoHandler
    } catch (error: Throwable) {
        ExternalOpenResult.Failed(error.message)
    }
}

/** Opens a local file in an external Android app via FileProvider `ACTION_VIEW`. */
fun openFileInExternalApp(context: Context, file: File, mimeType: String): Boolean =
    openFileInExternalAppWithResult(context, file, mimeType) is ExternalOpenResult.Opened

/** Resolves (or downloads on demand) the actual original file and opens it externally with clean feedback. */
suspend fun openAssetInExternalApp(
    context: Context,
    store: CharkleAppStore,
    asset: AssetDto,
    onPreparingChanged: (Boolean) -> Unit = {},
): ExternalOpenResult {
    onPreparingChanged(true)
    val result = try {
        openAssetOriginalExternally(
            asset = asset,
            resolveOriginal = { id ->
                store.resolveActualOriginalForExternalOpen(id, assetHint = asset)
            },
            dispatcher = ExternalOpenDispatcher { plan ->
                openFileInExternalAppWithResult(context, plan.file, plan.mimeType)
            },
        )
    } catch (_: kotlinx.coroutines.CancellationException) {
        return ExternalOpenResult.OriginalUnavailable("已取消")
    } finally {
        onPreparingChanged(false)
    }
    when (result) {
        ExternalOpenResult.Opened -> Unit
        ExternalOpenResult.NoHandler -> {
            store.showToast("没有可用于打开此文件的应用", tone = AppToastTone.Warning)
        }
        is ExternalOpenResult.OriginalUnavailable -> {
            store.showToast(
                com.charkle.android.core.OriginalShareContract.EXTERNAL_OPEN_UNAVAILABLE_MESSAGE,
                tone = AppToastTone.Warning,
            )
        }
        is ExternalOpenResult.Failed -> {
            val suffix = result.detail?.takeIf { it.isNotBlank() }?.let { "：$it" }.orEmpty()
            store.showToast("无法打开原文件$suffix", tone = AppToastTone.Warning)
        }
    }
    return result
}

/** Renders a single PDF page bitmap on IO threads for PDF visual diff (Red-Cyan overlay / Curtain). */
suspend fun renderPdfPageBitmap(file: File, pageIndex: Int, maxWidthPx: Int = 1080): Bitmap? =
    withContext(Dispatchers.IO) {
        if (!file.isFile || file.length() <= 0L) return@withContext null
        var pfd: ParcelFileDescriptor? = null
        var renderer: PdfRenderer? = null
        try {
            pfd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
            renderer = PdfRenderer(pfd)
            if (pageIndex !in 0 until renderer.pageCount) return@withContext null
            renderer.openPage(pageIndex).use { page ->
                val rawW = page.width.coerceAtLeast(1).toFloat()
                val rawH = page.height.coerceAtLeast(1).toFloat()
                val scale = (maxWidthPx / rawW).coerceIn(0.25f, 3f)
                val targetW = (rawW * scale).roundToInt().coerceIn(1, maxWidthPx)
                val targetH = (rawH * scale).roundToInt().coerceIn(1, maxWidthPx * 2)
                val bmp = Bitmap.createBitmap(targetW, targetH, Bitmap.Config.ARGB_8888)
                bmp.eraseColor(android.graphics.Color.WHITE)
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

suspend fun getPdfPageCount(file: File): Int = withContext(Dispatchers.IO) {
    if (!file.isFile || file.length() <= 0L) return@withContext 0
    var pfd: ParcelFileDescriptor? = null
    var renderer: PdfRenderer? = null
    try {
        pfd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        renderer = PdfRenderer(pfd)
        renderer.pageCount
    } catch (_: Throwable) {
        0
    } finally {
        runCatching { renderer?.close() }
        runCatching { pfd?.close() }
    }
}

/**
 * Tactile Swatch detail viewer for `.swatch` color cards.
 */
@Composable
fun SwatchDetailStage(
    asset: AssetDto,
    onFilterByColor: (String) -> Unit,
    onCopiedHex: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val context = LocalContext.current
    val hex = (asset.dominantColors.firstOrNull()?.hex
        ?: Regex("#[0-9A-Fa-f]{6}").find(asset.title)?.value
        ?: "#2A60E0").uppercase(Locale.ROOT)
    val swatchColor = parseHexColor(hex) ?: c.accent
    val r = (swatchColor.red * 255f).roundToInt()
    val g = (swatchColor.green * 255f).roundToInt()
    val b = (swatchColor.blue * 255f).roundToInt()

    Column(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 24.dp)
            .clip(M3Radii.LargeShape)
            .background(c.elevatedSurface, M3Radii.LargeShape)
            .fluentCardBorder(M3Radii.LargeShape)
            .padding(18.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(220.dp)
                .clip(M3Radii.MediumShape)
                .background(swatchColor)
                .border(0.75.dp, c.strokeDivider, M3Radii.MediumShape)
        )
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(
                text = hex,
                style = MaterialTheme.typography.headlineSmall.copy(
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.SemiBold
                ),
                color = c.textPrimary
            )
            Text(
                text = asset.title,
                style = MaterialTheme.typography.bodyMedium,
                color = c.textSecondary,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )
            Text(
                text = "RGB($r, $g, $b)",
                style = MaterialTheme.typography.labelMedium.copy(fontFamily = FontFamily.Monospace),
                color = c.textTertiary
            )
        }
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            FluentButton(
                onClick = {
                    val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                    cm?.setPrimaryClip(ClipData.newPlainText("Charkle Swatch", hex))
                    onCopiedHex(hex)
                },
                variant = FluentButtonVariant.Accent,
                size = FluentButtonSize.Md,
                modifier = Modifier.weight(1f)
            ) {
                Icon(Icons.Rounded.ContentCopy, contentDescription = null, modifier = Modifier.size(16.dp))
                Text("复制色值", style = MaterialTheme.typography.labelLarge)
            }
            FluentButton(
                onClick = { onFilterByColor(hex) },
                variant = FluentButtonVariant.Standard,
                size = FluentButtonSize.Md,
                modifier = Modifier.weight(1f)
            ) {
                Text("按此色筛选", style = MaterialTheme.typography.labelLarge)
            }
        }
    }
}

/**
 * Interactive offline 3D Orbit Viewer for `.obj`, `.stl`, and `.glb` meshes using Compose Canvas
 * with drag-to-orbit, zoom controls, wireframe toggle, and graceful external-app fallback for `.usdz`/`.fbx`/`.blend`.
 */
@Composable
fun Model3DDetailStage(
    asset: AssetDto,
    file: File?,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val context = LocalContext.current
    val formatBadge = (asset.richMetadata?.model3DFormat ?: documentFormatLabel(asset))
        .uppercase(Locale.ROOT)
        .ifBlank { "3D" }

    var loading by remember(file?.absolutePath) { mutableStateOf(true) }
    var parsedMesh by remember(file?.absolutePath) { mutableStateOf<Parsed3DMesh?>(null) }
    var yaw by remember(file?.absolutePath) { mutableFloatStateOf(0.55f) }
    var pitch by remember(file?.absolutePath) { mutableFloatStateOf(0.32f) }
    var zoom by remember(file?.absolutePath) { mutableFloatStateOf(1f) }
    var showWireframe by remember(file?.absolutePath) { mutableStateOf(false) }

    LaunchedEffect(file?.absolutePath, formatBadge) {
        loading = true
        parsedMesh = if (file != null) {
            withContext(Dispatchers.IO) { Model3DMeshParser.parseFile(file, formatBadge) }
        } else {
            null
        }
        loading = false
    }

    val mesh = parsedMesh
    if (loading) {
        Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                FluentSpinner(size = 28.dp)
                Text("正在解析 3D 模型…", style = MaterialTheme.typography.bodySmall, color = c.textSecondary)
            }
        }
        return
    }

    if (mesh == null) {
        Column(
            modifier = modifier
                .fillMaxWidth()
                .padding(horizontal = 24.dp)
                .clip(M3Radii.LargeShape)
                .background(c.elevatedSurface, M3Radii.LargeShape)
                .fluentCardBorder(M3Radii.LargeShape)
                .padding(24.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(72.dp)
                    .clip(M3Radii.MediumShape)
                    .background(c.accentSoft, M3Radii.MediumShape)
            ) {
                Icon(Icons.Rounded.ViewInAr, contentDescription = null, tint = c.accent, modifier = Modifier.size(36.dp))
            }
            Text(
                text = "3D $formatBadge 模型",
                style = MaterialTheme.typography.titleMedium,
                color = c.textPrimary
            )
            Text(
                text = asset.title,
                style = MaterialTheme.typography.bodyMedium,
                color = c.textSecondary,
                textAlign = TextAlign.Center,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )
            Text(
                text = "当前格式暂不支持内置网格预览，可使用外部 3D 工具查看原文件。",
                style = MaterialTheme.typography.bodySmall,
                color = c.textTertiary,
                textAlign = TextAlign.Center
            )
            if (file != null) {
                FluentButton(
                    onClick = { openFileInExternalApp(context, file, resolveMimeTypeForAsset(asset)) },
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Md
                ) {
                    Icon(Icons.AutoMirrored.Rounded.OpenInNew, contentDescription = null, modifier = Modifier.size(16.dp))
                    Text("用其他应用打开", style = MaterialTheme.typography.labelLarge)
                }
            }
        }
        return
    }

    val isDark = c.isDark
    val baseFillTint = if (isDark) Color(0xFFB8C2D1) else Color(0xFF8A95A6)
    val wireColor = if (isDark) Color.White.copy(alpha = 0.24f) else Color(0xFF1F2329).copy(alpha = 0.22f)
    val stageBg = if (isDark) Color(0xFF17191E) else Color(0xFFECEEF2)

    Column(
        modifier = modifier
            .fillMaxSize()
            .padding(horizontal = 12.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f)
                .clip(M3Radii.LargeShape)
                .background(stageBg, M3Radii.LargeShape)
                .fluentCardBorder(M3Radii.LargeShape)
                .pointerInput(mesh) {
                    detectDragGestures { change, dragAmount ->
                        change.consume()
                        yaw += dragAmount.x * 0.0085f
                        pitch = (pitch + dragAmount.y * 0.0085f).coerceIn(-1.45f, 1.45f)
                    }
                }
        ) {
            Canvas(modifier = Modifier.fillMaxSize()) {
                val cx = size.width * 0.5f
                val cy = size.height * 0.5f
                val scale = min(size.width, size.height) * 0.38f * zoom

                val cosY = cos(yaw.toDouble()).toFloat()
                val sinY = sin(yaw.toDouble()).toFloat()
                val cosP = cos(pitch.toDouble()).toFloat()
                val sinP = sin(pitch.toDouble()).toFloat()

                val vCount = mesh.vertexCount
                val px = FloatArray(vCount)
                val py = FloatArray(vCount)
                val pz = FloatArray(vCount)
                val verts = mesh.vertices
                for (i in 0 until vCount) {
                    val x0 = verts[i * 3]
                    val y0 = verts[i * 3 + 1]
                    val z0 = verts[i * 3 + 2]
                    val x1 = x0 * cosY + z0 * sinY
                    val z1 = -x0 * sinY + z0 * cosY
                    val y2 = y0 * cosP - z1 * sinP
                    val z2 = y0 * sinP + z1 * cosP
                    val persp = 3.6f / (3.6f - z2).coerceAtLeast(0.6f)
                    px[i] = cx + x1 * scale * persp
                    py[i] = cy - y2 * scale * persp
                    pz[i] = z2
                }

                val triCount = mesh.triangleCount
                val idxArr = mesh.indices
                val order = IntArray(triCount) { it }
                val depths = FloatArray(triCount) { t ->
                    val a = idxArr[t * 3]
                    val b = idxArr[t * 3 + 1]
                    val d = idxArr[t * 3 + 2]
                    (pz[a] + pz[b] + pz[d]) / 3f
                }
                val sortedOrder = order.sortedBy { depths[it] }

                val path = Path()
                for (t in sortedOrder) {
                    val a = idxArr[t * 3]
                    val b = idxArr[t * 3 + 1]
                    val d = idxArr[t * 3 + 2]
                    val ax = px[a]; val ay = py[a]
                    val bx = px[b]; val by = py[b]
                    val dx = px[d]; val dy = py[d]

                    val ux = bx - ax; val uy = by - ay; val uz = pz[b] - pz[a]
                    val vx = dx - ax; val vy = dy - ay; val vz = pz[d] - pz[a]
                    val nx = uy * vz - uz * vy
                    val ny = uz * vx - ux * vz
                    val nz = ux * vy - uy * vx
                    val nLen = sqrt(nx * nx + ny * ny + nz * nz).coerceAtLeast(1e-4f)
                    val ndl = kotlin.math.abs((nx * 0.35f + ny * -0.45f + nz * 0.82f) / nLen).coerceIn(0f, 1f)
                    val shade = 0.28f + 0.68f * ndl

                    path.reset()
                    path.moveTo(ax, ay)
                    path.lineTo(bx, by)
                    path.lineTo(dx, dy)
                    path.close()

                    drawPath(
                        path = path,
                        color = Color(
                            red = (baseFillTint.red * shade).coerceIn(0f, 1f),
                            green = (baseFillTint.green * shade).coerceIn(0f, 1f),
                            blue = (baseFillTint.blue * shade).coerceIn(0f, 1f),
                            alpha = 1f
                        )
                    )
                    if (showWireframe) {
                        drawPath(path = path, color = wireColor, style = Stroke(width = 1f))
                    }
                }
            }

            // Top-left format + triangle count badge
            Surface(
                shape = CircleShape,
                color = c.elevatedSurface.copy(alpha = 0.90f),
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .padding(12.dp)
                    .border(0.75.dp, c.strokeDivider, CircleShape)
            ) {
                Text(
                    text = "3D $formatBadge / ${mesh.originalTriangleCount} 面",
                    style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                    color = c.textPrimary,
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp)
                )
            }

            // Bottom-center drag hint
            Text(
                text = "拖动旋转模型",
                style = MaterialTheme.typography.labelSmall,
                color = c.textTertiary,
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .padding(bottom = 10.dp)
            )
        }

        // Control strip
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically
        ) {
            FluentButton(
                onClick = { zoom = (zoom - 0.2f).coerceAtLeast(0.5f) },
                variant = FluentButtonVariant.Standard,
                size = FluentButtonSize.Sm
            ) {
                Icon(Icons.Rounded.ZoomOut, contentDescription = "缩小", modifier = Modifier.size(16.dp))
            }
            FluentButton(
                onClick = { zoom = (zoom + 0.2f).coerceAtMost(2.4f) },
                variant = FluentButtonVariant.Standard,
                size = FluentButtonSize.Sm
            ) {
                Icon(Icons.Rounded.ZoomIn, contentDescription = "放大", modifier = Modifier.size(16.dp))
            }
            FluentButton(
                onClick = { showWireframe = !showWireframe },
                variant = if (showWireframe) FluentButtonVariant.Accent else FluentButtonVariant.Standard,
                size = FluentButtonSize.Sm
            ) {
                Icon(Icons.Rounded.GridOn, contentDescription = "线框", modifier = Modifier.size(16.dp))
                Text("线框", style = MaterialTheme.typography.labelMedium)
            }
            FluentButton(
                onClick = { yaw = 0.55f; pitch = 0.32f; zoom = 1f },
                variant = FluentButtonVariant.Standard,
                size = FluentButtonSize.Sm
            ) {
                Icon(Icons.Rounded.Refresh, contentDescription = "重置视角", modifier = Modifier.size(16.dp))
                Text("重置", style = MaterialTheme.typography.labelMedium)
            }
            if (file != null) {
                FluentButton(
                    onClick = { openFileInExternalApp(context, file, resolveMimeTypeForAsset(asset)) },
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Sm
                ) {
                    Icon(Icons.AutoMirrored.Rounded.OpenInNew, contentDescription = null, modifier = Modifier.size(15.dp))
                }
            }
        }
    }
}

@Composable
fun RichEditorialCardStage(
    asset: AssetDto,
    coverFile: File?,
    onOpenSourceUrl: (String) -> Unit,
    isChromeVisible: Boolean = true,
    hasFilmstrip: Boolean = false,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val reduceMotion = LocalCharkleReduceMotion.current
    val rich = asset.richMetadata
    val topPadding by animateDpAsState(
        targetValue = if (isChromeVisible) 76.dp else 14.dp,
        animationSpec = M3Motion.fastSpatial(reduceMotion),
        label = "editorialTopPad"
    )
    val bottomPadding by animateDpAsState(
        targetValue = if (isChromeVisible) {
            if (hasFilmstrip) 186.dp else 138.dp
        } else {
            24.dp
        },
        animationSpec = M3Motion.fastSpatial(reduceMotion),
        label = "editorialBottomPad"
    )
    val validCover = coverFile?.takeIf { it.isFile && it.length() > 0L }

    Column(
        modifier = modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(top = topPadding.coerceAtLeast(0.dp), bottom = bottomPadding.coerceAtLeast(0.dp))
            .padding(horizontal = 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        if (validCover != null) {
            AsyncImage(
                model = validCover,
                contentDescription = asset.title,
                contentScale = ContentScale.Crop,
                modifier = Modifier
                    .fillMaxWidth()
                    .aspectRatio(asset.aspectRatio.coerceIn(0.6f, 1.85f))
                    .clip(M3Radii.LargeShape)
                    .fluentCardBorder(M3Radii.LargeShape)
            )
        }

        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(M3Radii.LargeShape)
                .background(c.elevatedSurface, M3Radii.LargeShape)
                .fluentCardBorder(M3Radii.LargeShape)
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text(
                text = asset.displayTypeLabel,
                style = MaterialTheme.typography.labelMedium,
                color = c.accent
            )
            SelectionContainer {
                Text(
                    text = asset.title,
                    style = MaterialTheme.typography.titleMedium,
                    color = c.textPrimary
                )
            }

            rich?.socialPost?.let { post ->
                val authorLine = listOfNotNull(
                    post.authorName?.takeIf { it.isNotBlank() },
                    formatSocialDisplayHandle(post)
                ).joinToString("  ")
                if (authorLine.isNotBlank()) {
                    Text(authorLine, style = MaterialTheme.typography.labelMedium, color = c.textSecondary)
                }
                post.text?.takeIf { it.isNotBlank() }?.let { body ->
                    SelectionContainer {
                        Text(body, style = MaterialTheme.typography.bodyMedium, color = c.textPrimary)
                    }
                }
            }

            rich?.webPage?.let { page ->
                page.siteName?.takeIf { it.isNotBlank() }?.let { site ->
                    Text(site, style = MaterialTheme.typography.labelMedium, color = c.textSecondary)
                }
                page.summary?.takeIf { it.isNotBlank() }?.let { summary ->
                    SelectionContainer {
                        Text(summary, style = MaterialTheme.typography.bodyMedium, color = c.textPrimary)
                    }
                }
            }

            rich?.githubRepo?.let { repo ->
                if (repo.fullName.isNotBlank()) {
                    Text(
                        text = repo.fullName,
                        style = MaterialTheme.typography.labelLarge.copy(fontFamily = FontFamily.Monospace),
                        color = c.textPrimary
                    )
                }
                repo.description?.takeIf { it.isNotBlank() }?.let { desc ->
                    SelectionContainer {
                        Text(desc, style = MaterialTheme.typography.bodyMedium, color = c.textPrimary)
                    }
                }
                val meta = listOfNotNull(
                    repo.language,
                    repo.stars?.let { "★ $it" }
                ).joinToString("  ")
                if (meta.isNotBlank()) {
                    Text(meta, style = MaterialTheme.typography.labelMedium, color = c.textSecondary)
                }
            }

            rich?.textExcerpt?.takeIf { it.isNotBlank() }?.let { excerpt ->
                SelectionContainer {
                    Text(excerpt, style = MaterialTheme.typography.bodyMedium, color = c.textPrimary)
                }
            }

            asset.sourceUrl?.takeIf { it.isNotBlank() }?.let { url ->
                Spacer(Modifier.height(4.dp))
                FluentButton(
                    onClick = { onOpenSourceUrl(url) },
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Sm
                ) {
                    Icon(Icons.AutoMirrored.Rounded.OpenInNew, contentDescription = null, modifier = Modifier.size(15.dp))
                    Text("在浏览器中打开原链接", style = MaterialTheme.typography.labelLarge)
                }
            }
        }
    }
}

private fun formatTimeMs(ms: Long): String {
    val totalSec = (ms / 1000L).coerceAtLeast(0L)
    val min = totalSec / 60L
    val sec = totalSec % 60L
    return String.format(Locale.US, "%d:%02d", min, sec)
}
