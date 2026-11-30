package com.charkle.android.system

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.charkle.android.MainActivity
import com.charkle.android.R
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Short-lived `shortService` foreground service that keeps Charkle unfrozen while Chrome Custom Tabs
 * (or an external browser) is in the foreground completing Google OAuth loopback authorization.
 *
 * Without foreground-service elevation, Android 11–16 Cached Apps Freezer (`cgroup.freeze`) and
 * OEM background tombstones freeze the process within seconds after leaving foreground, stalling
 * the local `127.0.0.1` Tokio callback server and causing the browser to hang indefinitely after
 * tapping "Continue" on Google's consent screen.
 */
class GoogleOAuthKeepAliveService : Service() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val autoStopRunnable = Runnable {
        keepAliveActive.set(false)
        stopGracefully(null)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        runningInstance = this
        // Always satisfy startForegroundService() immediately to avoid ForegroundServiceDidNotStartInTimeException.
        val promoted = promoteToForeground()
        if (!promoted || !keepAliveActive.get() || intent?.action == ACTION_STOP) {
            stopGracefully(startId)
            return START_NOT_STICKY
        }
        mainHandler.removeCallbacks(autoStopRunnable)
        // Stop cleanly 15s before Android 14+ shortService's hard 3-minute ceiling.
        mainHandler.postDelayed(autoStopRunnable, AUTO_STOP_DELAY_MS)
        return START_NOT_STICKY
    }

    @Deprecated("Deprecated in Java")
    override fun onTimeout(startId: Int) {
        keepAliveActive.set(false)
        stopGracefully(startId)
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        keepAliveActive.set(false)
        stopGracefully(startId)
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(autoStopRunnable)
        if (runningInstance === this) {
            runningInstance = null
        }
        super.onDestroy()
    }

    private fun promoteToForeground(): Boolean {
        ensureNotificationChannel()
        val fgsType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE
        } else {
            0
        }
        return runCatching {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, buildNotification(), fgsType)
        }.isSuccess
    }

    private fun stopGracefully(startId: Int?) {
        mainHandler.removeCallbacks(autoStopRunnable)
        runCatching {
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        }
        if (startId != null) {
            stopSelf(startId)
        } else {
            stopSelf()
        }
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(NotificationManager::class.java) ?: return
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Google 登录会话",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "在浏览器完成 Google Drive 授权期间保持本地回调畅通"
            setShowBadge(false)
            setSound(null, null)
            enableVibration(false)
        }
        nm.createNotificationChannel(channel)
    }

    private fun buildNotification(): Notification {
        val returnIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val pendingIntent = PendingIntent.getActivity(
            this,
            0,
            returnIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_tile_capture)
            .setContentTitle("正在等待 Google 授权")
            .setContentText("在浏览器完成登录后将自动返回 Charkle")
            .setOngoing(true)
            .setSilent(true)
            .setOnlyAlertOnce(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setContentIntent(pendingIntent)
            .build()
    }

    companion object {
        private const val CHANNEL_ID = "charkle_google_oauth_keepalive"
        private const val NOTIFICATION_ID = 41082
        private const val ACTION_KEEP_ALIVE = "com.charkle.android.action.OAUTH_KEEP_ALIVE"
        private const val ACTION_STOP = "com.charkle.android.action.OAUTH_KEEP_ALIVE_STOP"
        private const val AUTO_STOP_DELAY_MS = 165_000L

        private val keepAliveActive = AtomicBoolean(false)

        @Volatile
        private var runningInstance: GoogleOAuthKeepAliveService? = null

        fun start(context: Context) {
            keepAliveActive.set(true)
            val appCtx = context.applicationContext ?: context
            val intent = Intent(appCtx, GoogleOAuthKeepAliveService::class.java).apply {
                action = ACTION_KEEP_ALIVE
            }
            runCatching {
                ContextCompat.startForegroundService(appCtx, intent)
            }
        }

        fun stop() {
            keepAliveActive.set(false)
            val instance = runningInstance ?: return
            instance.mainHandler.post {
                if (!keepAliveActive.get()) {
                    instance.stopGracefully(null)
                }
            }
        }
    }
}
