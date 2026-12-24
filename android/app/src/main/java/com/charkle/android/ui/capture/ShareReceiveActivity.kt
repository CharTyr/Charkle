@file:OptIn(ExperimentalMaterial3Api::class)

package com.charkle.android.ui.capture

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.provider.OpenableColumns
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.InsertDriveFile
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberBottomSheetState
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlin.coroutines.resume
import com.charkle.android.CharkleApplication
import com.charkle.android.core.LibraryOpenState
import com.charkle.android.ui.shell.LibraryRecoveryScreen
import com.charkle.android.core.extensionFromMimeFallback
import com.charkle.android.designsystem.CharkleM3Theme
import com.charkle.android.designsystem.FluentBrandMark
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentFilterChip
import com.charkle.android.designsystem.FluentRadii
import com.charkle.android.designsystem.FluentSheetDragHandle
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.M3Motion
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.fluentCardBorder
import com.charkle.android.designsystem.parseHexColor
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private data class SharedMediaEntry(
    val uri: Uri,
    val mimeType: String?,
    val displayName: String? = null
) {
    val extBadge: String
        get() {
            val fromName = displayName?.substringAfterLast('.', "")
                ?.takeIf { it.isNotBlank() && it.length <= 10 && displayName.contains('.') }
            val ext = fromName ?: extensionFromMimeFallback(mimeType) ?: ""
            return ext.uppercase().ifBlank { "FILE" }.take(6)
        }
    val isImage: Boolean get() = mimeType?.startsWith("image/", ignoreCase = true) == true
    val isVideo: Boolean get() = mimeType?.startsWith("video/", ignoreCase = true) == true
    val isAudio: Boolean get() = mimeType?.startsWith("audio/", ignoreCase = true) == true
    val isDocument: Boolean
        get() {
            val ext = extBadge.lowercase()
            return ext in setOf(
                "pdf", "doc", "docx", "docm", "odt", "rtf", "wps",
                "xls", "xlsx", "xlsm", "ods", "csv", "tsv",
                "ppt", "pptx", "pptm", "odp", "md", "markdown", "txt", "epub", "ofd"
            ) || mimeType?.startsWith("text/", ignoreCase = true) == true ||
                mimeType?.equals("application/pdf", ignoreCase = true) == true
        }
}

private data class ParsedSharePayload(
    val mediaItems: List<SharedMediaEntry>,
    val rawText: String,
    val subject: String?,
    val extractedLink: ExtractedShareLink?
) {
    val hasMedia: Boolean get() = mediaItems.isNotEmpty()
    val hasLink: Boolean get() = extractedLink != null
    val hasTextNote: Boolean get() = !hasMedia && !hasLink && rawText.isNotBlank()
    val canImport: Boolean get() = hasMedia || hasLink || hasTextNote
}

private sealed interface ShareOutcome {
    data object Idle : ShareOutcome
    data class Success(val message: String) : ShareOutcome
    data class Error(val message: String) : ShareOutcome
}

private sealed interface ShareFeedbackBanner {
    data object None : ShareFeedbackBanner
    data object Progress : ShareFeedbackBanner
    data class Success(val message: String) : ShareFeedbackBanner
    data class Error(val message: String) : ShareFeedbackBanner
}

/**
 * Translucent system Share Sheet receiver (`ACTION_SEND` / `ACTION_SEND_MULTIPLE`) in Windows 11 Fluent 2
 * style for zero-friction 1-tap saving from browsers, Photos, Files, and social apps straight into Charkle.
 */
class ShareReceiveActivity : ComponentActivity() {

    private var payloadState by mutableStateOf<ParsedSharePayload?>(null)
    private var payloadParseFailed by mutableStateOf(false)
    private var parseJob: Job? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        val app = application as CharkleApplication
        val store = app.store
        store.bootstrap()

        loadSharePayload(intent)

        setContent {
            val state by store.state.collectAsStateWithLifecycle()
            val loadingPayload = payloadState == null && !payloadParseFailed
            val payload = payloadState ?: ParsedSharePayload(emptyList(), "", null, null)
            val coroutineScope = rememberCoroutineScope()

            var selectedFolderId by remember { mutableStateOf<String?>(null) }
            // 0 = media when both media & link exist; 1 = link
            var importChoice by remember(payload) {
                mutableIntStateOf(if (payload.hasMedia) 0 else 1)
            }
            var outcome by remember(payload) { mutableStateOf<ShareOutcome>(ShareOutcome.Idle) }

            // Guard against stale folder selection if library reloads
            LaunchedEffect(state.folders) {
                val cur = selectedFolderId
                if (cur != null && state.folders.none { it.id == cur }) {
                    selectedFolderId = null
                }
            }

            CharkleM3Theme(
                appearanceMode = state.appearanceMode,
                followSystemAccentOnControls = state.followSystemAccentOnControls,
                useWallpaperWorkspaceTint = state.useWallpaperWorkspaceTint
            ) {
                if (state.libraryOpenState != LibraryOpenState.Ready || !state.isBootstrapped) {
                    LibraryRecoveryScreen(state.libraryOpenState, store::retryBootstrap, { finish() }, receivingShare = true)
                    return@CharkleM3Theme
                }
                val c = LocalCharkleFluentColors.current
                val reduceMotion = LocalCharkleReduceMotion.current
                val importPlayback = rememberImportProgressPlayback(
                    ingestProgress = state.ingestProgress,
                    onPlaybackCompleted = { successMessage ->
                        outcome = ShareOutcome.Success(successMessage)
                    },
                    resetKey = payload
                )
                val isBusyImporting = state.isIngesting || importPlayback.isActive
                val latestBusyImporting by rememberUpdatedState(isBusyImporting)

                val sheetState = rememberBottomSheetState(
                    initialValue = SheetValue.Hidden,
                    enabledValues = setOf(SheetValue.Hidden, SheetValue.Expanded),
                    confirmValueChange = { target ->
                        !(target == SheetValue.Hidden && latestBusyImporting)
                    }
                )

                fun closeGracefully() {
                    coroutineScope.launch {
                        runCatching { sheetState.hide() }
                        finish()
                    }
                }

                // Auto-dismiss smoothly after showing brief confirmation banner
                LaunchedEffect(outcome) {
                    if (outcome is ShareOutcome.Success) {
                        delay(650)
                        closeGracefully()
                    }
                }

                val targetFolderName = remember(selectedFolderId, state.folders) {
                    if (selectedFolderId == null) {
                        "收件箱"
                    } else {
                        state.folders.firstOrNull { it.id == selectedFolderId }?.name ?: "目标文件夹"
                    }
                }

                val importMediaSelected = payload.hasMedia && (!payload.hasLink || importChoice == 0)

                ModalBottomSheet(
                    sheetState = sheetState,
                    onDismissRequest = {
                        if (!latestBusyImporting) finish()
                    },
                    shape = M3Radii.SheetTopShape,
                    containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
                    scrimColor = c.smokeScrim,
                    dragHandle = { FluentSheetDragHandle() }
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .animateContentSize(animationSpec = M3Motion.defaultSpatial(reduceMotion))
                            .navigationBarsPadding()
                            .padding(horizontal = 16.dp)
                            .padding(bottom = 22.dp),
                        verticalArrangement = Arrangement.spacedBy(14.dp)
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            FluentBrandMark(size = 18.dp)
                            Text(
                                text = "收藏到 Charkle",
                                style = MaterialTheme.typography.titleMedium,
                                color = c.textPrimary
                            )
                        }

                        if (loadingPayload) {
                            Text(
                                text = "正在读取分享内容…",
                                style = MaterialTheme.typography.bodySmall,
                                color = c.textSecondary
                            )
                        }

                        // Media preview strip + summary
                        if (payload.hasMedia && importMediaSelected) {
                            Text(
                                text = buildMediaSummary(payload.mediaItems),
                                style = MaterialTheme.typography.bodySmall,
                                color = c.textSecondary
                            )
                            val previewItems = payload.mediaItems.take(6)
                            val overflow = (payload.mediaItems.size - previewItems.size).coerceAtLeast(0)
                            LazyRow(
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                contentPadding = PaddingValues(vertical = 2.dp)
                            ) {
                                items(previewItems, key = { it.uri.toString() }) { entry ->
                                    Box(
                                        modifier = Modifier
                                            .size(64.dp)
                                            .clip(FluentRadii.CardShape)
                                            .background(c.cardSolidSurface, FluentRadii.CardShape)
                                            .fluentCardBorder(FluentRadii.CardShape),
                                        contentAlignment = Alignment.Center
                                    ) {
                                        if (entry.isImage || entry.isVideo) {
                                            AsyncImage(
                                                model = entry.uri,
                                                contentDescription = null,
                                                contentScale = ContentScale.Crop,
                                                modifier = Modifier.fillMaxSize()
                                            )
                                        } else {
                                            Column(
                                                horizontalAlignment = Alignment.CenterHorizontally,
                                                verticalArrangement = Arrangement.spacedBy(3.dp),
                                                modifier = Modifier.padding(4.dp)
                                            ) {
                                                Icon(
                                                    imageVector = Icons.AutoMirrored.Rounded.InsertDriveFile,
                                                    contentDescription = null,
                                                    tint = c.accent,
                                                    modifier = Modifier.size(20.dp)
                                                )
                                                Text(
                                                    text = entry.extBadge,
                                                    style = MaterialTheme.typography.labelSmall,
                                                    color = c.textPrimary,
                                                    maxLines = 1
                                                )
                                            }
                                        }
                                        if (entry.isVideo) {
                                            Box(
                                                modifier = Modifier
                                                    .size(24.dp)
                                                    .clip(CircleShape)
                                                    .background(Color.Black.copy(alpha = 0.62f)),
                                                contentAlignment = Alignment.Center
                                            ) {
                                                Icon(
                                                    imageVector = Icons.Rounded.PlayArrow,
                                                    contentDescription = "视频",
                                                    tint = Color.White,
                                                    modifier = Modifier.size(15.dp)
                                                )
                                            }
                                        }
                                    }
                                }
                                if (overflow > 0) {
                                    item {
                                        Box(
                                            modifier = Modifier
                                                .size(64.dp)
                                                .clip(FluentRadii.CardShape)
                                                .background(c.subtleSurface, FluentRadii.CardShape)
                                                .fluentCardBorder(FluentRadii.CardShape),
                                            contentAlignment = Alignment.Center
                                        ) {
                                            Text(
                                                text = "+$overflow",
                                                style = MaterialTheme.typography.titleSmall,
                                                color = c.textPrimary
                                            )
                                        }
                                    }
                                }
                            }
                        } else if (payload.extractedLink != null) {
                            val link = payload.extractedLink
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(FluentRadii.CardShape)
                                    .background(c.cardSolidSurface, FluentRadii.CardShape)
                                    .fluentCardBorder(FluentRadii.CardShape)
                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.Link,
                                    contentDescription = null,
                                    tint = c.accent,
                                    modifier = Modifier.size(19.dp)
                                )
                                Column(
                                    modifier = Modifier.weight(1f),
                                    verticalArrangement = Arrangement.spacedBy(3.dp)
                                ) {
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                                    ) {
                                        Box(
                                            modifier = Modifier
                                                .clip(FluentRadii.ControlShape)
                                                .background(c.accentSoft, FluentRadii.ControlShape)
                                                .padding(horizontal = 6.dp, vertical = 2.dp)
                                        ) {
                                            Text(
                                                text = link.platformLabel ?: "网页链接",
                                                style = MaterialTheme.typography.labelMedium,
                                                color = c.accent
                                            )
                                        }
                                        Text(
                                            text = link.host,
                                            style = MaterialTheme.typography.labelMedium,
                                            color = c.textPrimary,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis
                                        )
                                    }
                                    Text(
                                        text = link.url,
                                        style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                                        color = c.textSecondary,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                            }
                        } else if (payload.hasTextNote) {
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(FluentRadii.CardShape)
                                    .background(c.cardSolidSurface, FluentRadii.CardShape)
                                    .fluentCardBorder(FluentRadii.CardShape)
                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Text(
                                    text = payload.subject ?: "存为 Markdown 文本笔记",
                                    style = MaterialTheme.typography.labelLarge,
                                    color = c.textPrimary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Text(
                                    text = payload.rawText,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = c.textSecondary,
                                    maxLines = 4,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                        } else {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(FluentRadii.ControlShape)
                                    .background(c.dangerSoft, FluentRadii.ControlShape)
                                    .border(1.dp, c.danger.copy(alpha = 0.32f), FluentRadii.ControlShape)
                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.ErrorOutline,
                                    contentDescription = null,
                                    tint = c.danger,
                                    modifier = Modifier.size(17.dp)
                                )
                                Text(
                                    text = if (payloadParseFailed) {
                                        "无法读取分享内容，请从原应用重新分享"
                                    } else {
                                        "未检测到可导入的文件、文本或网页链接"
                                    },
                                    style = MaterialTheme.typography.bodySmall,
                                    color = c.danger
                                )
                            }
                        }

                        // When a share payload contains BOTH media and a URL, allow switching cleanly
                        if (payload.hasMedia && payload.hasLink) {
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                FluentFilterChip(
                                    label = "导入媒体 (${payload.mediaItems.size})",
                                    selected = importChoice == 0,
                                    enabled = !isBusyImporting,
                                    onClick = { importChoice = 0 }
                                )
                                FluentFilterChip(
                                    label = "仅收藏链接",
                                    selected = importChoice == 1,
                                    enabled = !isBusyImporting,
                                    onClick = { importChoice = 1 }
                                )
                            }
                        }

                        // Live progress / outcome feedback banners with smooth 0% -> 100% wavy playback
                        val feedbackBanner = when {
                            importPlayback.isActive -> ShareFeedbackBanner.Progress
                            outcome is ShareOutcome.Success -> ShareFeedbackBanner.Success((outcome as ShareOutcome.Success).message)
                            outcome is ShareOutcome.Error -> ShareFeedbackBanner.Error((outcome as ShareOutcome.Error).message)
                            else -> ShareFeedbackBanner.None
                        }
                        AnimatedContent(
                            targetState = feedbackBanner,
                            transitionSpec = {
                                (fadeIn(M3Motion.fastEffects(reduceMotion)) +
                                    expandVertically(
                                        animationSpec = M3Motion.defaultSpatial(reduceMotion),
                                        expandFrom = Alignment.Top
                                    )) togetherWith (fadeOut(M3Motion.fastEffects(reduceMotion)) +
                                    shrinkVertically(
                                        animationSpec = M3Motion.fastEffects(reduceMotion),
                                        shrinkTowards = Alignment.Top
                                    ))
                            },
                            contentKey = { it::class },
                            label = "shareFeedbackBanner"
                        ) { banner ->
                            when (banner) {
                                ShareFeedbackBanner.None -> Unit

                                ShareFeedbackBanner.Progress -> {
                                    M3ImportProgressCard(playback = importPlayback)
                                }

                                is ShareFeedbackBanner.Success -> {
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .clip(FluentRadii.ControlShape)
                                            .background(c.accentSoft, FluentRadii.ControlShape)
                                            .border(1.dp, c.accentRing, FluentRadii.ControlShape)
                                            .padding(horizontal = 12.dp, vertical = 10.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                                    ) {
                                        Icon(
                                            imageVector = Icons.Rounded.CheckCircle,
                                            contentDescription = null,
                                            tint = c.success,
                                            modifier = Modifier.size(18.dp)
                                        )
                                        Text(
                                            text = banner.message,
                                            style = MaterialTheme.typography.bodyMedium,
                                            color = c.textPrimary
                                        )
                                    }
                                }

                                is ShareFeedbackBanner.Error -> {
                                    Row(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .clip(FluentRadii.ControlShape)
                                            .background(c.dangerSoft, FluentRadii.ControlShape)
                                            .border(1.dp, c.danger.copy(alpha = 0.32f), FluentRadii.ControlShape)
                                            .padding(horizontal = 12.dp, vertical = 10.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                                    ) {
                                        Icon(
                                            imageVector = Icons.Rounded.ErrorOutline,
                                            contentDescription = null,
                                            tint = c.danger,
                                            modifier = Modifier.size(17.dp)
                                        )
                                        Text(
                                            text = banner.message,
                                            style = MaterialTheme.typography.bodySmall,
                                            color = c.danger
                                        )
                                    }
                                }
                            }
                        }

                        // Target folder picker
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text(
                                text = "存入位置",
                                style = MaterialTheme.typography.labelMedium,
                                color = c.textSecondary
                            )
                            LazyRow(
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                contentPadding = PaddingValues(vertical = 2.dp)
                            ) {
                                item {
                                    FluentFilterChip(
                                        label = "收件箱",
                                        selected = selectedFolderId == null,
                                        enabled = !isBusyImporting,
                                        onClick = { selectedFolderId = null }
                                    )
                                }
                                items(state.folders, key = { it.id }) { folder ->
                                    FluentFilterChip(
                                        label = folder.name,
                                        selected = selectedFolderId == folder.id,
                                        swatchColor = parseHexColor(folder.colorHex),
                                        enabled = !isBusyImporting,
                                        onClick = { selectedFolderId = folder.id }
                                    )
                                }
                            }
                        }

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            FluentButton(
                                enabled = !isBusyImporting && outcome !is ShareOutcome.Success,
                                onClick = { closeGracefully() },
                                variant = FluentButtonVariant.Standard,
                                size = FluentButtonSize.Md,
                                modifier = Modifier.weight(1f)
                            ) {
                                Text("取消", style = MaterialTheme.typography.labelLarge)
                            }
                            FluentButton(
                                enabled = !isBusyImporting && outcome !is ShareOutcome.Success && payload.canImport,
                                variant = FluentButtonVariant.Accent,
                                size = FluentButtonSize.Md,
                                onClick = {
                                    outcome = ShareOutcome.Idle
                                    val destName = targetFolderName
                                    if (importMediaSelected) {
                                        val uris = payload.mediaItems.map { it.uri }
                                        importPlayback.start(
                                            initialLabel = if (uris.size > 1) {
                                                "正在读取 ${uris.size} 项文件…"
                                            } else {
                                                "正在读取文件…"
                                            },
                                            midwayLabel = "正在解析并写入素材库…"
                                        )
                                        store.ingestContentUris(
                                            uris = uris,
                                            targetFolderId = selectedFolderId,
                                            onError = { errMsg ->
                                                importPlayback.markBackendFailed()
                                                outcome = ShareOutcome.Error(errMsg)
                                            },
                                            onDone = {
                                                importPlayback.markBackendSucceeded(
                                                    successPayload = "已存入「$destName」",
                                                    completedLabel = "导入完成"
                                                )
                                            }
                                        )
                                    } else if (payload.extractedLink != null) {
                                        val link = payload.extractedLink
                                        importPlayback.start(
                                            initialLabel = "正在连接并解析链接…",
                                            midwayLabel = "正在写入素材库…"
                                        )
                                        store.ingestWebUrl(
                                            rawText = link.url,
                                            targetFolderId = selectedFolderId,
                                            title = link.companionTitle,
                                            notes = link.companionNotes,
                                            onError = { errMsg ->
                                                importPlayback.markBackendFailed()
                                                outcome = ShareOutcome.Error(errMsg)
                                            },
                                            onDone = {
                                                importPlayback.markBackendSucceeded(
                                                    successPayload = "已收藏到「$destName」",
                                                    completedLabel = "收藏完成"
                                                )
                                            }
                                        )
                                    } else if (payload.hasTextNote) {
                                        importPlayback.start(
                                            initialLabel = "正在保存文本笔记…",
                                            midwayLabel = "正在写入素材库…"
                                        )
                                        store.ingestTextNote(
                                            text = payload.rawText,
                                            title = payload.subject,
                                            targetFolderId = selectedFolderId,
                                            onError = { errMsg ->
                                                importPlayback.markBackendFailed()
                                                outcome = ShareOutcome.Error(errMsg)
                                            },
                                            onDone = {
                                                importPlayback.markBackendSucceeded(
                                                    successPayload = "已保存文本笔记到「$destName」",
                                                    completedLabel = "保存完成"
                                                )
                                            }
                                        )
                                    }
                                },
                                modifier = Modifier.weight(2f)
                            ) {
                                Text(
                                    text = when {
                                        isBusyImporting -> "正在存入…"
                                        outcome is ShareOutcome.Success -> "已存入"
                                        outcome is ShareOutcome.Error -> "重试存入"
                                        else -> "存入素材库"
                                    },
                                    style = MaterialTheme.typography.labelLarge
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        loadSharePayload(intent)
    }

    private fun loadSharePayload(intent: Intent?) {
        parseJob?.cancel()
        payloadState = null
        payloadParseFailed = false
        parseJob = lifecycleScope.launch {
            try {
                payloadState = parseIncomingIntent(intent)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                payloadParseFailed = true
            }
        }
    }

    private suspend fun parseIncomingIntent(intent: Intent?): ParsedSharePayload = withContext(Dispatchers.IO) {
        val uris = extractSharedUris(intent)
        val mediaItems = uris.map { uri ->
            ensureActive()
            val resolvedMime = runCatching { contentResolver.getType(uri) }.getOrNull()
                ?: intent?.type?.takeUnless { it == "*/*" }
            val resolvedName = querySharedDisplayName(uri)
            SharedMediaEntry(uri = uri, mimeType = resolvedMime, displayName = resolvedName)
        }

        val extraText = intent?.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.trim().orEmpty()
        val clipText = if (extraText.isEmpty()) {
            val clip = intent?.clipData
            if (clip != null && clip.itemCount > 0) {
                clip.getItemAt(0)?.text?.toString()?.trim().orEmpty()
            } else {
                ""
            }
        } else {
            ""
        }
        val rawText = extraText.ifEmpty { clipText }
        val subject = intent?.getStringExtra(Intent.EXTRA_SUBJECT)?.trim()?.takeIf { it.isNotEmpty() }
        val extractedLink = SharedContentParser.extractLink(rawText = rawText, subject = subject)

        ParsedSharePayload(
            mediaItems = mediaItems,
            rawText = rawText,
            subject = subject,
            extractedLink = extractedLink
        )
    }

    private suspend fun querySharedDisplayName(uri: Uri): String? = suspendCancellableCoroutine { continuation ->
        val signal = CancellationSignal()
        continuation.invokeOnCancellation { signal.cancel() }
        if (!continuation.isActive) return@suspendCancellableCoroutine
        val name = try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null, signal)
                ?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
        } catch (_: Exception) {
            null
        }
        continuation.resume(name)
    }

    @Suppress("DEPRECATION")
    private fun extractSharedUris(intent: Intent?): List<Uri> {
        if (intent == null) return emptyList()
        val unique = LinkedHashSet<Uri>()

        when (intent.action) {
            Intent.ACTION_SEND -> {
                val single = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
                if (single != null) unique.add(single)
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                val multiple = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
                } else {
                    intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
                }
                unique.addAll(multiple)
            }
        }

        // Fallback & complement: many Android apps deliver shared media URIs via ClipData
        val clip = intent.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i)?.uri?.let { unique.add(it) }
            }
        }

        // Last-resort single content/file URI on intent.data
        if (unique.isEmpty()) {
            intent.data?.takeIf { it.scheme == "content" || it.scheme == "file" }?.let { unique.add(it) }
        }

        return unique.toList()
    }

    private fun buildMediaSummary(items: List<SharedMediaEntry>): String {
        val imageCount = items.count { it.isImage }
        val videoCount = items.count { it.isVideo }
        val docCount = items.count { !it.isImage && !it.isVideo && it.isDocument }
        val audioCount = items.count { !it.isImage && !it.isVideo && !it.isDocument && it.isAudio }
        val otherCount = (items.size - imageCount - videoCount - docCount - audioCount).coerceAtLeast(0)
        val parts = buildList {
            if (imageCount > 0) add("$imageCount 张图片")
            if (videoCount > 0) add("$videoCount 个视频")
            if (docCount > 0) add("$docCount 份文档")
            if (audioCount > 0) add("$audioCount 个音频")
            if (otherCount > 0) add("$otherCount 个文件")
        }
        return if (parts.isEmpty()) {
            "已接收 ${items.size} 个文件"
        } else {
            "已接收 ${parts.joinToString("、")}"
        }
    }
}
