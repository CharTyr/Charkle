package com.charkle.android.system

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.await
import com.charkle.android.CharkleApplication
import com.charkle.android.core.LibraryNotOpenException
import com.charkle.android.core.DriveSyncConfigDto
import com.charkle.android.core.enabledBackends
import com.charkle.android.core.hasOnlyUnauthenticatedGoogleBackends
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import java.util.concurrent.TimeUnit

internal fun hasActiveSyncTarget(config: DriveSyncConfigDto): Boolean =
    config.enabledBackends().isNotEmpty()

internal fun shouldRetrySyncError(error: Throwable, runAttemptCount: Int): Boolean {
    if (error is LibraryNotOpenException || runAttemptCount >= 3) return false
    val msg = error.message.orEmpty().lowercase()
    val isPermanent = msg.contains("not configured") ||
        msg.contains("未配置") ||
        msg.contains("缺少") ||
        msg.contains("authentication") ||
        msg.contains("unauthorized") ||
        msg.contains("授权") ||
        msg.contains("invalid argument") ||
        msg.contains("纯本地保存模式")
    return !isPermanent
}

/**
 * Periodic background incremental sync worker respecting connected network and battery health.
 */
class CharkleSyncWorker(
    appContext: Context,
    params: WorkerParameters
) : CoroutineWorker(appContext, params) {

    override suspend fun doWork(): Result {
        val app = applicationContext as? CharkleApplication ?: return Result.success()
        return try {
            if (app.repository.ensureOpen().isFailure) return Result.failure()
            val config = app.repository.syncConfig()
            if (config.autoSyncIntervalSeconds <= 0 || !hasActiveSyncTarget(config)) return Result.success()
            val status = app.repository.syncStatus()
            if (config.hasOnlyUnauthenticatedGoogleBackends(status)) return Result.success()

            currentCoroutineContext().ensureActive()
            val report = app.repository.syncScheduled()
            if (report.pulledOps > 0 || report.discoveredRemoteAssets > 0 ||
                report.downloadedThumbnails > 0 || report.updatedBoards > 0
            ) {
                currentCoroutineContext().ensureActive()
                InspirationGlanceWidget.updateAllWidgets(applicationContext)
            }
            Result.success()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            if (shouldRetrySyncError(error, runAttemptCount)) Result.retry() else Result.failure()
        }
    }

    companion object {
        private const val WORK_NAME = "charkle_periodic_sync"

        suspend fun schedule(
            context: Context,
            intervalMinutes: Long,
            replaceExisting: Boolean = true
        ) {
            val wm = WorkManager.getInstance(context)
            if (intervalMinutes <= 0L) {
                wm.cancelUniqueWork(WORK_NAME).await()
                return
            }
            val safeMinutes = intervalMinutes.coerceAtLeast(15L)
            val constraints = Constraints.Builder()
                .setRequiredNetworkType(NetworkType.CONNECTED)
                .setRequiresBatteryNotLow(true)
                .build()
            val request = PeriodicWorkRequestBuilder<CharkleSyncWorker>(safeMinutes, TimeUnit.MINUTES)
                .setConstraints(constraints)
                .build()
            wm.enqueueUniquePeriodicWork(
                WORK_NAME,
                if (replaceExisting) ExistingPeriodicWorkPolicy.UPDATE else ExistingPeriodicWorkPolicy.KEEP,
                request
            ).await()
        }
    }
}
