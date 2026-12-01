package com.charkle.android.ui.detail.player

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ActivityInfo
import android.os.Build
import android.provider.Settings
import android.view.OrientationEventListener
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.displayCutoutPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.ScreenRotation
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.charkle.android.core.VideoClipAnnotationDto
import kotlinx.coroutines.delay

data class VideoChapterItem(
    val startSeconds: Double,
    val label: String,
    val timestampText: String
)

data class NativeFullscreenVideoPayload(
    val sessionKey: String,
    val title: String,
    val subtitleBadge: String?,
    val controller: CharkleVideoPlayerController,
    val fallbackWidth: Int,
    val fallbackHeight: Int,
    val chapters: List<VideoChapterItem> = emptyList(),
    val clips: List<VideoClipAnnotationDto> = emptyList(),
    val autoRotateEnabled: Boolean = true,
    val onToggleAutoRotate: (Boolean) -> Unit = {},
    val onCaptureCoverFrame: (() -> Unit)? = null,
    val isCapturingCover: Boolean = false,
    val canSwitchToEmbed: Boolean = false,
    val onSwitchToEmbed: (() -> Unit)? = null,
    val onOpenDownloadQualitySheet: (() -> Unit)? = null,
    val isLocalVideoBookmark: Boolean = false,
    val onRequestSignInPlatform: ((String) -> Unit)? = null,
    val signInPlatform: String? = null,
    val onPlayClip: ((VideoClipAnnotationDto, Boolean) -> Unit)? = null,
    val onDismissComplete: () -> Unit = {}
)

sealed interface FullscreenVideoSession {
    data class Native(val payload: NativeFullscreenVideoPayload) : FullscreenVideoSession
    data class WebCustomView(
        val title: String,
        val customView: View,
        val initialOrientation: FullscreenOrientationTarget,
        val onDismiss: () -> Unit
    ) : FullscreenVideoSession
}

@Stable
class FullscreenVideoHostController {
    var activeSession by mutableStateOf<FullscreenVideoSession?>(null)
        private set

    val isFullscreenActive: Boolean
        get() = activeSession != null

    fun isSessionActive(sessionKey: String): Boolean {
        val current = activeSession as? FullscreenVideoSession.Native ?: return false
        return current.payload.sessionKey == sessionKey
    }

    fun enterNativeFullscreen(payload: NativeFullscreenVideoPayload) {
        activeSession = FullscreenVideoSession.Native(payload)
    }

    fun updateNativePayload(payload: NativeFullscreenVideoPayload) {
        val current = activeSession as? FullscreenVideoSession.Native ?: return
        if (current.payload.sessionKey == payload.sessionKey) {
            activeSession = FullscreenVideoSession.Native(payload)
        }
    }

    fun enterWebFullscreen(
        title: String,
        customView: View,
        initialOrientation: FullscreenOrientationTarget,
        onDismiss: () -> Unit
    ) {
        activeSession = FullscreenVideoSession.WebCustomView(
            title = title,
            customView = customView,
            initialOrientation = initialOrientation,
            onDismiss = onDismiss
        )
    }

    fun exitFullscreen(notifyCaller: Boolean = true) {
        val prev = activeSession ?: return
        activeSession = null
        if (notifyCaller) {
            when (prev) {
                is FullscreenVideoSession.Native -> prev.payload.onDismissComplete()
                is FullscreenVideoSession.WebCustomView -> prev.onDismiss()
            }
        }
    }
}

val LocalFullscreenVideoHost = compositionLocalOf<FullscreenVideoHostController?> { null }

tailrec fun Context.findHostActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findHostActivity()
    else -> null
}

fun isSystemAutoRotateEnabled(context: Context): Boolean {
    return runCatching {
        Settings.System.getInt(context.contentResolver, Settings.System.ACCELEROMETER_ROTATION, 1) == 1
    }.getOrDefault(true)
}

/**
 * Listens to physical device orientation while a video stage is active and automatically enters or
 * exits landscape fullscreen when [enabled] is true and Android's system auto-rotate is enabled.
 */
@Composable
fun VideoSensorAutoRotateEffect(
    enabled: Boolean,
    isActivePage: Boolean,
    isFullscreen: Boolean,
    isPortraitVideo: Boolean,
    manualOverrideFullscreen: Boolean?,
    onSensorAutoSwitch: (AutoRotateDecision) -> Unit
) {
    val context = LocalContext.current
    val latestEnabled by rememberUpdatedState(enabled)
    val latestIsActive by rememberUpdatedState(isActivePage)
    val latestIsFullscreen by rememberUpdatedState(isFullscreen)
    val latestIsPortrait by rememberUpdatedState(isPortraitVideo)
    val latestManualOverride by rememberUpdatedState(manualOverrideFullscreen)
    val latestOnSwitch by rememberUpdatedState(onSensorAutoSwitch)

    DisposableEffect(context, enabled, isActivePage) {
        if (!enabled || !isActivePage) {
            onDispose { }
        } else {
            var lastZone = SensorOrientationZone.Ambiguous
            var zoneStableSinceMs = 0L
            val listener = object : OrientationEventListener(context) {
                override fun onOrientationChanged(orientation: Int) {
                    if (!latestEnabled || !latestIsActive) return
                    if (!isSystemAutoRotateEnabled(context)) return
                    val zone = classifySensorOrientationAngle(orientation)
                    if (zone == SensorOrientationZone.Ambiguous) return
                    val now = android.os.SystemClock.elapsedRealtime()
                    if (zone != lastZone) {
                        lastZone = zone
                        zoneStableSinceMs = now
                        return
                    }
                    if (now - zoneStableSinceMs < 320L) return

                    val decision = evaluateAutoRotateSensorEvent(
                        zone = zone,
                        currentFullscreen = latestIsFullscreen,
                        manualOverrideFullscreen = latestManualOverride,
                        isPortraitVideo = latestIsPortrait
                    )
                    if (decision.nextFullscreen != latestIsFullscreen ||
                        decision.nextManualOverride != latestManualOverride
                    ) {
                        zoneStableSinceMs = now
                        latestOnSwitch(decision)
                    }
                }
            }
            if (listener.canDetectOrientation()) {
                listener.enable()
            }
            onDispose {
                listener.disable()
            }
        }
    }
}

/**
 * Root-level fullscreen video overlay rendered directly inside `AdaptiveRootShell`'s `Window`
 * (never a separate `Dialog`) so ExoPlayer transfers with 0ms frame drop, system bars hide cleanly,
 * display cutouts are respected, and orientation automatically adapts and restores on exit.
 */
@Composable
fun FullscreenVideoHostOverlay(
    host: FullscreenVideoHostController,
    modifier: Modifier = Modifier
) {
    val session = host.activeSession ?: return
    val context = LocalContext.current
    val activity = remember(context) { context.findHostActivity() }

    val initialTarget = remember(session) {
        when (session) {
            is FullscreenVideoSession.Native -> resolveFullscreenOrientationTarget(
                videoWidth = session.payload.controller.videoWidth,
                videoHeight = session.payload.controller.videoHeight,
                fallbackWidth = session.payload.fallbackWidth,
                fallbackHeight = session.payload.fallbackHeight
            )
            is FullscreenVideoSession.WebCustomView -> session.initialOrientation
        }
    }
    var orientationTarget by remember(session) { mutableStateOf(initialTarget) }

    // Apply immersive system bars, display cutout mode, keep-screen-on, and screen orientation
    DisposableEffect(activity, session) {
        val window = activity?.window
        val prevCutoutMode = if (window != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes.layoutInDisplayCutoutMode
        } else {
            0
        }

        if (window != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val lp = window.attributes
                lp.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                window.attributes = lp
            }
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            WindowCompat.getInsetsController(window, window.decorView).apply {
                systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                hide(WindowInsetsCompat.Type.systemBars())
            }
        }

        onDispose {
            if (window != null) {
                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                val lp = window.attributes
                lp.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    lp.layoutInDisplayCutoutMode = prevCutoutMode
                }
                window.attributes = lp
                WindowCompat.getInsetsController(window, window.decorView)
                    .show(WindowInsetsCompat.Type.systemBars())
            }
            activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
    }

    LaunchedEffect(activity, orientationTarget) {
        activity ?: return@LaunchedEffect
        activity.requestedOrientation = when (orientationTarget) {
            FullscreenOrientationTarget.Landscape -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            FullscreenOrientationTarget.Portrait -> ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        }
    }

    BackHandler(enabled = true) {
        host.exitFullscreen(notifyCaller = true)
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(Color.Black)
    ) {
        when (session) {
            is FullscreenVideoSession.Native -> {
                CharkleFullscreenVideoPlayer(
                    payload = session.payload,
                    orientationTarget = orientationTarget,
                    onToggleOrientation = {
                        orientationTarget = if (orientationTarget == FullscreenOrientationTarget.Landscape) {
                            FullscreenOrientationTarget.Portrait
                        } else {
                            FullscreenOrientationTarget.Landscape
                        }
                    },
                    onExitFullscreen = { host.exitFullscreen(notifyCaller = true) },
                    modifier = Modifier.fillMaxSize()
                )
            }

            is FullscreenVideoSession.WebCustomView -> {
                WebViewFullscreenOverlay(
                    title = session.title,
                    customView = session.customView,
                    orientationTarget = orientationTarget,
                    onToggleOrientation = {
                        orientationTarget = if (orientationTarget == FullscreenOrientationTarget.Landscape) {
                            FullscreenOrientationTarget.Portrait
                        } else {
                            FullscreenOrientationTarget.Landscape
                        }
                    },
                    onExit = { host.exitFullscreen(notifyCaller = true) }
                )
            }
        }
    }
}

@Composable
private fun WebViewFullscreenOverlay(
    title: String,
    customView: View,
    orientationTarget: FullscreenOrientationTarget,
    onToggleOrientation: () -> Unit,
    onExit: () -> Unit
) {
    var chromeVisible by remember { mutableStateOf(true) }

    LaunchedEffect(chromeVisible) {
        if (chromeVisible) {
            delay(4000)
            chromeVisible = false
        }
    }

    Box(modifier = Modifier.fillMaxSize()) {
        AndroidView(
            factory = { ctx ->
                FrameLayout(ctx).apply {
                    (customView.parent as? ViewGroup)?.removeView(customView)
                    addView(
                        customView,
                        FrameLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.MATCH_PARENT
                        )
                    )
                }
            },
            onRelease = { container ->
                container.removeAllViews()
            },
            modifier = Modifier.fillMaxSize()
        )

        // Subtle edge tap strip to reveal exit & rotate buttons without blocking the iframe controls
        Box(
            modifier = Modifier
                .align(Alignment.TopStart)
                .displayCutoutPadding()
                .padding(12.dp)
                .size(width = 56.dp, height = 40.dp)
                .clickable { chromeVisible = !chromeVisible }
        )

        AnimatedVisibility(
            visible = chromeVisible,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier
                .align(Alignment.TopStart)
                .displayCutoutPadding()
                .padding(12.dp)
        ) {
            Surface(
                shape = CircleShape,
                color = Color(0xBB0D0F14),
                modifier = Modifier.border(0.5.dp, Color.White.copy(alpha = 0.2f), CircleShape)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.padding(end = 10.dp)
                ) {
                    IconButton(onClick = onExit, modifier = Modifier.size(38.dp)) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                            contentDescription = "退出全屏",
                            tint = Color.White,
                            modifier = Modifier.size(20.dp)
                        )
                    }
                    Text(
                        text = title.ifBlank { "网页全屏播放" },
                        style = MaterialTheme.typography.labelLarge,
                        color = Color.White,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(end = 8.dp)
                    )
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .size(32.dp)
                            .clip(CircleShape)
                            .background(Color.White.copy(alpha = 0.12f))
                            .clickable(onClick = onToggleOrientation)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.ScreenRotation,
                            contentDescription = if (orientationTarget == FullscreenOrientationTarget.Landscape) "切为竖屏" else "切为横屏",
                            tint = Color.White,
                            modifier = Modifier.size(16.dp)
                        )
                    }
                }
            }
        }
    }
}
