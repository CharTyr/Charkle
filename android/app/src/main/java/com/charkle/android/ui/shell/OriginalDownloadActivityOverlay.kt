@file:OptIn(ExperimentalMaterial3ExpressiveApi::class)

package com.charkle.android.ui.shell

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ArrowCircleDown
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.charkle.android.core.OriginalDownloadBatch
import com.charkle.android.core.OriginalDownloadItem
import com.charkle.android.core.OriginalDownloadItemStatus
import com.charkle.android.core.formatChineseDuration
import com.charkle.android.core.formatDownloadBatchSummary
import com.charkle.android.core.formatDownloadRateAndEta
import com.charkle.android.core.middleEllipsizeFileName
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.M3ExpressiveProgressBar
import com.charkle.android.designsystem.M3FloatingDockSurface
import com.charkle.android.designsystem.M3Motion
import kotlinx.coroutines.delay

/**
 * Material 3 Expressive floating bottom download activity overlay (`maxWidth = 440.dp`).
 *
 * Displays active and failed cloud-original download batches with:
 * - Origin label (`分享到其他应用` / `用其他应用打开` / `拖出到其他应用`)
 * - Byte-level or item-count progress bar (Wavy M3 Expressive indicator degrading cleanly on reduced motion)
 * - Tabular-numeral summary (zero middle dots) + live speed & pure-Chinese ETA
 * - Active downloading file list with per-item progress or elapsed Chinese duration
 * - Full-row expandable `下载明细` with fixed status copy (`等待` / `下载中` / `完成` / `失败（原因）` / `已取消`)
 * - `取消` while active, or `重试失败项` / `在画廊中选中失败项` + close button (`关闭下载活动`) when failed
 */
@Composable
fun OriginalDownloadActivityOverlay(
    batches: List<OriginalDownloadBatch>,
    onCancelBatch: (String) -> Unit,
    onDismissBatch: (String) -> Unit,
    onRetryFailed: (String) -> Unit,
    onSelectFailedInGallery: (List<String>) -> Unit,
    modifier: Modifier = Modifier,
) {
    val reduceMotion = LocalCharkleReduceMotion.current
    val hasActiveBatch = batches.any { it.isActive }
    var nowMs by remember { mutableLongStateOf(System.currentTimeMillis()) }

    LaunchedEffect(hasActiveBatch) {
        if (!hasActiveBatch) return@LaunchedEffect
        while (true) {
            nowMs = System.currentTimeMillis()
            delay(1_000L)
        }
    }

    val expandedByBatchId = remember { mutableStateMapOf<String, Boolean>() }

    AnimatedVisibility(
        visible = batches.isNotEmpty(),
        enter = slideInVertically(M3Motion.defaultSpatial(reduceMotion)) { it / 2 } +
            fadeIn(M3Motion.fastEffects(reduceMotion)),
        exit = slideOutVertically(M3Motion.fastEffects(reduceMotion)) { it / 2 } +
            fadeOut(M3Motion.fastEffects(reduceMotion)),
        modifier = modifier.widthIn(max = 440.dp),
    ) {
        Column(
            modifier = Modifier.fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            batches.forEach { batch ->
                val isExpanded = expandedByBatchId[batch.id] == true
                OriginalDownloadBatchCard(
                    batch = batch,
                    nowMs = nowMs,
                    detailsExpanded = isExpanded,
                    onToggleDetails = { expandedByBatchId[batch.id] = !isExpanded },
                    onCancel = { onCancelBatch(batch.id) },
                    onDismiss = {
                        expandedByBatchId.remove(batch.id)
                        onDismissBatch(batch.id)
                    },
                    onRetryFailed = {
                        expandedByBatchId.remove(batch.id)
                        onRetryFailed(batch.id)
                    },
                    onSelectFailed = {
                        onSelectFailedInGallery(batch.failedItems.map { it.id })
                    },
                )
            }
        }
    }
}

@Composable
private fun OriginalDownloadBatchCard(
    batch: OriginalDownloadBatch,
    nowMs: Long,
    detailsExpanded: Boolean,
    onToggleDetails: () -> Unit,
    onCancel: () -> Unit,
    onDismiss: () -> Unit,
    onRetryFailed: () -> Unit,
    onSelectFailed: () -> Unit,
) {
    val scheme = MaterialTheme.colorScheme
    val reduceMotion = LocalCharkleReduceMotion.current
    val hasFailures = batch.failedItems.isNotEmpty()
    val summaryText = remember(batch) { formatDownloadBatchSummary(batch) }
    val rateAndEta = remember(batch, nowMs) { formatDownloadRateAndEta(batch, nowMs) }
    val chevronRotation by animateFloatAsState(
        targetValue = if (detailsExpanded) 180f else 0f,
        animationSpec = M3Motion.fastEffects(reduceMotion),
        label = "downloadDetailsChevron",
    )

    M3FloatingDockSurface(
        shape = RoundedCornerShape(22.dp),
        shadowElevation = 10.dp,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            // 1. Header Row: Source label + Cancel or Dismiss
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(
                    imageVector = if (hasFailures && !batch.isActive) {
                        Icons.Rounded.ErrorOutline
                    } else {
                        Icons.Rounded.ArrowCircleDown
                    },
                    contentDescription = null,
                    tint = when {
                        hasFailures && !batch.isActive -> scheme.error
                        batch.isActive -> scheme.primary
                        else -> scheme.onSurfaceVariant
                    },
                    modifier = Modifier.size(19.dp),
                )
                Text(
                    text = batch.source.label,
                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                    color = scheme.onSurface,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (batch.isActive) {
                    FluentButton(
                        onClick = onCancel,
                        variant = FluentButtonVariant.Subtle,
                        size = FluentButtonSize.Sm,
                    ) {
                        Text("取消", style = MaterialTheme.typography.labelMedium)
                    }
                } else {
                    IconButton(
                        onClick = onDismiss,
                        modifier = Modifier.size(30.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Close,
                            contentDescription = "关闭下载活动",
                            tint = scheme.onSurfaceVariant,
                            modifier = Modifier.size(17.dp),
                        )
                    }
                }
            }

            // 2. Progress Indicator
            M3ExpressiveProgressBar(
                progress = batch.progressFraction,
                color = if (hasFailures && !batch.isActive) scheme.error else scheme.primary,
                modifier = Modifier
                    .fillMaxWidth()
                    .semantics { contentDescription = "原文件下载进度" },
            )

            // 3. Summary & Live Speed / Pure-Chinese ETA (tabular numerals)
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = summaryText,
                    style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                    color = scheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (!rateAndEta.isNullOrBlank()) {
                    Text(
                        text = rateAndEta,
                        style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                        color = scheme.onSurfaceVariant,
                        maxLines = 1,
                        softWrap = false,
                    )
                }
            }

            // 4. Concurrent Active Items
            if (batch.activeItems.isNotEmpty()) {
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    batch.activeItems.forEach { item ->
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp),
                        ) {
                            Text(
                                text = middleEllipsizeFileName(item.file.name),
                                style = MaterialTheme.typography.bodySmall,
                                color = scheme.onSurface,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f),
                            )
                            if (item.receivedByteProgress && item.totalBytes > 0L) {
                                val fraction = (item.bytes.toFloat() / item.totalBytes.toFloat())
                                    .coerceIn(0f, 1f)
                                LinearProgressIndicator(
                                    progress = { fraction },
                                    color = scheme.primary,
                                    trackColor = scheme.surfaceContainerHighest,
                                    modifier = Modifier
                                        .width(82.dp)
                                        .height(4.dp)
                                        .clip(RoundedCornerShape(999.dp)),
                                )
                            } else {
                                CircularProgressIndicator(
                                    strokeWidth = 2.dp,
                                    color = scheme.primary,
                                    modifier = Modifier.size(13.dp),
                                )
                                val startedAt = item.startedAtMs
                                if (startedAt != null) {
                                    Text(
                                        text = formatChineseDuration((nowMs - startedAt) / 1000.0),
                                        style = MaterialTheme.typography.labelSmall.copy(
                                            fontFeatureSettings = "tnum",
                                        ),
                                        color = scheme.onSurfaceVariant,
                                        maxLines = 1,
                                    )
                                }
                            }
                        }
                    }
                }
            }

            // 5. Failed Items Summary & Action Buttons
            if (hasFailures) {
                DownloadItemDetailList(
                    items = batch.failedItems,
                    maxVisibleRows = 4,
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    FluentButton(
                        onClick = onRetryFailed,
                        variant = FluentButtonVariant.Accent,
                        size = FluentButtonSize.Sm,
                        enabled = !batch.isActive,
                    ) {
                        Text("重试失败项", style = MaterialTheme.typography.labelMedium)
                    }
                    FluentButton(
                        onClick = onSelectFailed,
                        variant = FluentButtonVariant.Standard,
                        size = FluentButtonSize.Sm,
                    ) {
                        Text("在画廊中选中失败项", style = MaterialTheme.typography.labelMedium)
                    }
                }
            }

            // 6. Full-Row Expandable `下载明细`
            Column(modifier = Modifier.fillMaxWidth()) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .clickable(role = Role.Button, onClick = onToggleDetails)
                        .padding(horizontal = 4.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Icon(
                        imageVector = Icons.Rounded.ExpandMore,
                        contentDescription = null,
                        tint = scheme.onSurfaceVariant,
                        modifier = Modifier
                            .size(16.dp)
                            .rotate(chevronRotation),
                    )
                    Text(
                        text = "下载明细",
                        style = MaterialTheme.typography.labelMedium,
                        color = scheme.onSurfaceVariant,
                    )
                    Spacer(Modifier.weight(1f))
                    Text(
                        text = "${batch.items.size} 项",
                        style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                        color = scheme.onSurfaceVariant,
                    )
                }

                AnimatedVisibility(
                    visible = detailsExpanded,
                    enter = expandVertically(M3Motion.fastSpatial(reduceMotion)) +
                        fadeIn(M3Motion.fastEffects(reduceMotion)),
                    exit = shrinkVertically(M3Motion.fastEffects(reduceMotion)) +
                        fadeOut(M3Motion.fastEffects(reduceMotion)),
                ) {
                    DownloadItemDetailList(
                        items = batch.items,
                        maxVisibleRows = 6,
                        modifier = Modifier.padding(top = 4.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun DownloadItemDetailList(
    items: List<OriginalDownloadItem>,
    maxVisibleRows: Int,
    modifier: Modifier = Modifier,
) {
    val scheme = MaterialTheme.colorScheme
    val maxHeightDp = (items.size.coerceAtMost(maxVisibleRows).coerceAtLeast(1) * 24).dp
    Column(
        modifier = modifier
            .fillMaxWidth()
            .heightIn(max = maxHeightDp)
            .verticalScroll(rememberScrollState()),
        verticalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        items.forEach { item ->
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = middleEllipsizeFileName(item.file.name, maxChars = 28),
                    style = MaterialTheme.typography.bodySmall,
                    color = scheme.onSurface,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    text = item.status.displayLabel,
                    style = MaterialTheme.typography.labelSmall,
                    color = if (item.status is OriginalDownloadItemStatus.Failed) {
                        scheme.error
                    } else {
                        scheme.onSurfaceVariant
                    },
                    textAlign = TextAlign.End,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}
