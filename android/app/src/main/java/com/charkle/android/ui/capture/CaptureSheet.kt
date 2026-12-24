package com.charkle.android.ui.capture

import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircleOutline
import androidx.compose.material.icons.rounded.Clear
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material.icons.rounded.PhotoCamera
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentFilterChip
import com.charkle.android.designsystem.FluentIconButton
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.LocalCharkleReduceMotion
import com.charkle.android.designsystem.M3Motion
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.parseHexColor
import com.charkle.android.store.AppToastTone
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import java.io.File

/**
 * Native Android Material 3 Quick Capture Sheet:
 * - Target folder pill strip (`收件箱` or active/selected folder)
 * - 2x2 Expressive Bento Capture Grid (Photo Picker, System Camera, SAF Document Picker, Smart Clipboard)
 * - 6-Platform Social & Universal Web Link parser card with wavy progress indicator
 */
@Composable
fun CaptureSheetContent(
    state: CharkleUiState,
    store: CharkleAppStore,
    pasteOnOpen: Boolean = false,
    onPasteConsumed: () -> Unit = {},
    onDone: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val reduceMotion = LocalCharkleReduceMotion.current
    val context = LocalContext.current
    val importPlayback = rememberImportProgressPlayback(
        ingestProgress = state.ingestProgress,
        onPlaybackCompleted = { onDone() }
    )
    val isBusyImporting = state.isIngesting || importPlayback.isActive
    var targetFolderId by remember(state.activeFolderIdForCapture) {
        mutableStateOf(state.activeFolderIdForCapture)
    }
    var rawLink by remember { mutableStateOf("") }
    var noteComposerOpen by remember { mutableStateOf(false) }
    var noteTitle by remember { mutableStateOf("") }
    var noteBody by remember { mutableStateOf("") }
    var pendingCameraUri by remember { mutableStateOf<Uri?>(null) }

    LaunchedEffect(state.folders) {
        val current = targetFolderId
        if (current != null && state.folders.none { it.id == current }) {
            targetFolderId = null
        }
    }

    LaunchedEffect(pasteOnOpen) {
        if (pasteOnOpen) {
            val clipboard = context.getSystemService(ClipboardManager::class.java)?.primaryClip
            rawLink = clipboard?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text?.toString()?.trim().orEmpty()
            if (rawLink.isEmpty()) store.showToast("剪贴板暂无链接，请在下方输入")
            onPasteConsumed()
        }
    }

    val extractedLink = remember(rawLink) { SharedContentParser.extractLink(rawLink) }
    val hasLinkInputError = rawLink.isNotBlank() && extractedLink == null

    val photoPicker = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.PickMultipleVisualMedia(20)
    ) { uris ->
        if (uris.isNotEmpty()) {
            importPlayback.start(
                initialLabel = if (uris.size > 1) "正在读取 ${uris.size} 项素材…" else "正在读取素材…",
                midwayLabel = "正在解析并写入素材库…"
            )
            store.ingestContentUris(
                uris = uris,
                targetFolderId = targetFolderId,
                onError = { importPlayback.markBackendFailed() },
                onDone = { importPlayback.markBackendSucceeded("", completedLabel = "导入完成") }
            )
        }
    }

    val cameraLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.TakePicture()
    ) { saved ->
        val uri = pendingCameraUri
        pendingCameraUri = null
        if (saved && uri != null) {
            importPlayback.start(
                initialLabel = "正在读取拍摄照片…",
                midwayLabel = "正在写入素材库…"
            )
            store.ingestContentUris(
                uris = listOf(uri),
                targetFolderId = targetFolderId,
                onError = { importPlayback.markBackendFailed() },
                onDone = { importPlayback.markBackendSucceeded("", completedLabel = "导入完成") }
            )
        }
    }

    val filePicker = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        if (uris.isNotEmpty()) {
            store.requestLocalFileImport(
                uris = uris,
                targetFolderId = targetFolderId,
                onStartImport = {
                    importPlayback.start(
                        initialLabel = if (uris.size > 1) "正在读取 ${uris.size} 项文件…" else "正在读取文件…",
                        midwayLabel = "正在解析并写入素材库…"
                    )
                },
                onError = { importPlayback.markBackendFailed() },
                onDone = { importPlayback.markBackendSucceeded("", completedLabel = "导入完成") }
            )
        }
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .animateContentSize(animationSpec = M3Motion.defaultSpatial(reduceMotion))
            .verticalScroll(rememberScrollState())
            .navigationBarsPadding()
            .padding(horizontal = 20.dp)
            .padding(bottom = 28.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Text(
            text = "采集与导入",
            style = MaterialTheme.typography.headlineSmall,
            color = scheme.onSurface
        )

        AnimatedVisibility(
            visible = importPlayback.isActive,
            enter = fadeIn(M3Motion.fastEffects(reduceMotion)) +
                expandVertically(
                    animationSpec = M3Motion.defaultSpatial(reduceMotion),
                    expandFrom = Alignment.Top
                ),
            exit = fadeOut(M3Motion.fastEffects(reduceMotion)) +
                shrinkVertically(
                    animationSpec = M3Motion.fastEffects(reduceMotion),
                    shrinkTowards = Alignment.Top
                )
        ) {
            M3ImportProgressCard(playback = importPlayback)
        }

        // Destination Folder Strip
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(
                text = "保存位置",
                style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                color = scheme.onSurfaceVariant
            )
            LazyRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                contentPadding = PaddingValues(vertical = 2.dp)
            ) {
                item {
                    FluentFilterChip(
                        label = "收件箱",
                        selected = targetFolderId == null,
                        enabled = !isBusyImporting,
                        onClick = { targetFolderId = null }
                    )
                }
                items(state.folders, key = { it.id }) { folder ->
                    FluentFilterChip(
                        label = folder.name,
                        selected = targetFolderId == folder.id,
                        swatchColor = parseHexColor(folder.colorHex),
                        enabled = !isBusyImporting,
                        onClick = { targetFolderId = folder.id }
                    )
                }
            }
        }

        // 2x2 Expressive Capture Grid
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                M3CaptureTile(
                    icon = Icons.Rounded.PhotoLibrary,
                    title = "相册多选",
                    subtitle = "图片与视频",
                    enabled = !isBusyImporting,
                    modifier = Modifier.weight(1f),
                    onClick = {
                        photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo))
                    }
                )
                M3CaptureTile(
                    icon = Icons.Rounded.PhotoCamera,
                    title = "相机速拍",
                    subtitle = "拍摄实体参考",
                    enabled = !isBusyImporting,
                    modifier = Modifier.weight(1f),
                    onClick = {
                        runCatching {
                            val photoFile = File(context.cacheDir, "capture_${System.currentTimeMillis()}.jpg")
                            val uri = FileProvider.getUriForFile(
                                context,
                                "${context.packageName}.fileprovider",
                                photoFile
                            )
                            pendingCameraUri = uri
                            cameraLauncher.launch(uri)
                        }.onFailure {
                            store.showToast("无法启动系统相机", tone = AppToastTone.Warning)
                        }
                    }
                )
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                M3CaptureTile(
                    icon = Icons.Rounded.FolderOpen,
                    title = "系统文件",
                    subtitle = "文档、Office、3D、素材包等",
                    enabled = !isBusyImporting,
                    modifier = Modifier.weight(1f),
                    onClick = { filePicker.launch(arrayOf("*/*")) }
                )
                M3CaptureTile(
                    icon = Icons.Rounded.ContentPaste,
                    title = "剪贴板链接",
                    subtitle = "一键识别分享口令",
                    enabled = !isBusyImporting,
                    modifier = Modifier.weight(1f),
                    onClick = {
                        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                        val clip = cm?.primaryClip
                        val text = if (clip != null && clip.itemCount > 0) {
                            clip.getItemAt(0)?.coerceToText(context)?.toString()?.trim()
                        } else {
                            null
                        }
                        if (text.isNullOrBlank()) {
                            store.showToast("剪贴板暂无内容")
                            return@M3CaptureTile
                        }
                        val parsed = SharedContentParser.extractLink(text)
                        if (parsed == null) {
                            rawLink = text
                            store.showToast("剪贴板内容中未识别到有效网页链接")
                        } else {
                            rawLink = text
                            importPlayback.start(
                                initialLabel = "正在连接并解析链接…",
                                midwayLabel = "正在写入素材库…"
                            )
                            store.ingestWebUrl(
                                rawText = parsed.url,
                                targetFolderId = targetFolderId,
                                title = parsed.companionTitle,
                                notes = parsed.companionNotes,
                                onError = { importPlayback.markBackendFailed() },
                                onDone = { importPlayback.markBackendSucceeded("", completedLabel = "收藏完成") }
                            )
                        }
                    }
                )
            }
        }

        FluentTextField(
            value = rawLink,
            onValueChange = { rawLink = it },
            enabled = !isBusyImporting,
            label = "网页或社媒分享链接",
            placeholder = "粘贴小红书、X、抖音、GitHub 或任意网页链接…",
            leadingContent = {
                Icon(Icons.Rounded.Link, contentDescription = null, tint = scheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
            },
            trailingContent = if (rawLink.isNotEmpty() && !isBusyImporting) {
                {
                    FluentIconButton(
                        icon = Icons.Rounded.Clear,
                        contentDescription = "清空链接",
                        onClick = { rawLink = "" },
                        iconSize = 16.dp,
                        buttonSize = 28.dp
                    )
                }
            } else {
                null
            },
            isError = hasLinkInputError,
            supportingText = if (hasLinkInputError) "未检测到有效链接，请包含 http://、https:// 或 www. 网址" else null,
            singleLine = false,
            maxLines = 4
        )

        if (extractedLink != null) {
            Surface(
                shape = M3Radii.MediumShape,
                color = scheme.surfaceContainer,
                modifier = Modifier
                    .fillMaxWidth()
                    .border(0.75.dp, scheme.outlineVariant, M3Radii.MediumShape)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.CheckCircleOutline,
                        contentDescription = null,
                        tint = c.success,
                        modifier = Modifier.size(19.dp)
                    )
                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Surface(
                                shape = CircleShape,
                                color = scheme.secondaryContainer
                            ) {
                                Text(
                                    text = extractedLink.platformLabel ?: "网页链接",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = scheme.onSecondaryContainer,
                                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp)
                                )
                            }
                            Text(
                                text = extractedLink.host,
                                style = MaterialTheme.typography.labelMedium,
                                color = scheme.onSurface,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        Text(
                            text = extractedLink.url,
                            style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                            color = scheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            }
        }

        FluentButton(
            onClick = {
                val parsed = extractedLink ?: return@FluentButton
                importPlayback.start(
                    initialLabel = "正在连接并解析链接…",
                    midwayLabel = "正在写入素材库…"
                )
                store.ingestWebUrl(
                    rawText = parsed.url,
                    targetFolderId = targetFolderId,
                    title = parsed.companionTitle,
                    notes = parsed.companionNotes,
                    onError = { importPlayback.markBackendFailed() },
                    onDone = { importPlayback.markBackendSucceeded("", completedLabel = "收藏完成") }
                )
            },
            enabled = extractedLink != null && !isBusyImporting,
            variant = FluentButtonVariant.Accent,
            size = FluentButtonSize.Md,
            modifier = Modifier.fillMaxWidth()
        ) {
            Text(
                text = if (isBusyImporting) "正在解析并收藏…" else "解析并收藏链接",
                style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold)
            )
        }

        // Quick Markdown document note composer
        Surface(
            onClick = { noteComposerOpen = !noteComposerOpen },
            shape = M3Radii.MediumShape,
            color = if (c.isDark) scheme.surfaceContainer else scheme.surfaceContainerLowest,
            modifier = Modifier
                .fillMaxWidth()
                .border(0.75.dp, scheme.outlineVariant, M3Radii.MediumShape)
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 11.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.Description,
                    contentDescription = null,
                    tint = scheme.primary,
                    modifier = Modifier.size(18.dp)
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "新建 Markdown 文档笔记",
                        style = MaterialTheme.typography.titleSmall,
                        color = scheme.onSurface
                    )
                    Text(
                        text = "直接记录文案、会议纪要或参考说明",
                        style = MaterialTheme.typography.bodySmall,
                        color = scheme.onSurfaceVariant
                    )
                }
                Text(
                    text = if (noteComposerOpen) "收起" else "展开",
                    style = MaterialTheme.typography.labelMedium,
                    color = scheme.primary
                )
            }
        }

        if (noteComposerOpen) {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                FluentTextField(
                    value = noteTitle,
                    onValueChange = { noteTitle = it },
                    enabled = !isBusyImporting,
                    label = "文档标题（可选）",
                    placeholder = "例如：项目方案初稿",
                    singleLine = true
                )
                FluentTextField(
                    value = noteBody,
                    onValueChange = { noteBody = it },
                    enabled = !isBusyImporting,
                    label = "正文内容（支持 Markdown）",
                    placeholder = "输入正文、要点或粘贴文本…",
                    singleLine = false,
                    maxLines = 6
                )
                FluentButton(
                    onClick = {
                        importPlayback.start(
                            initialLabel = "正在保存文本笔记…",
                            midwayLabel = "正在写入素材库…"
                        )
                        store.ingestTextNote(
                            text = noteBody,
                            title = noteTitle.ifBlank { null },
                            targetFolderId = targetFolderId,
                            onError = { importPlayback.markBackendFailed() },
                            onDone = { importPlayback.markBackendSucceeded("", completedLabel = "保存完成") }
                        )
                    },
                    enabled = noteBody.isNotBlank() && !isBusyImporting,
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Md,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        text = if (isBusyImporting) "正在保存…" else "保存为文档",
                        style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold)
                    )
                }
            }
        }

        Spacer(Modifier.height(2.dp))
    }
}

@Composable
private fun M3CaptureTile(
    icon: ImageVector,
    title: String,
    subtitle: String,
    enabled: Boolean = true,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val tileBg = if (c.isDark) scheme.surfaceContainer else scheme.surfaceContainerLowest

    Surface(
        onClick = onClick,
        enabled = enabled,
        shape = M3Radii.LargeShape,
        color = tileBg,
        modifier = modifier
            .alpha(if (enabled) 1f else 0.5f)
            .border(0.75.dp, scheme.outlineVariant, M3Radii.LargeShape)
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(40.dp)
                    .clip(CircleShape)
                    .background(scheme.primaryContainer)
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = title,
                    tint = scheme.onPrimaryContainer,
                    modifier = Modifier.size(20.dp)
                )
            }
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = title,
                    style = MaterialTheme.typography.titleSmall,
                    color = scheme.onSurface,
                    maxLines = 1
                )
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = scheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}
