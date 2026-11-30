package com.charkle.android.ui.capture

import android.content.ClipboardManager
import android.content.Context
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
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
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircleOutline
import androidx.compose.material.icons.rounded.Clear
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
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
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentFilterChip
import com.charkle.android.designsystem.FluentIconButton
import com.charkle.android.designsystem.FluentProgressBar
import com.charkle.android.designsystem.FluentRadii
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.fluentCardBorder
import com.charkle.android.designsystem.parseHexColor
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState

/**
 * Windows Fluent 2 Quick Capture Sheet (`QuickCaptureModal.tsx` Android counterpart):
 * Crisp 8dp bordered source cards, 4dp accent-soft icon badges, Fluent link field & linear progress.
 */
@Composable
fun CaptureSheetContent(
    state: CharkleUiState,
    store: CharkleAppStore,
    onDone: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val context = LocalContext.current
    var targetFolderId by remember(state.activeFolderIdForCapture) {
        mutableStateOf(state.activeFolderIdForCapture)
    }
    var rawLink by remember { mutableStateOf("") }

    LaunchedEffect(state.folders) {
        val current = targetFolderId
        if (current != null && state.folders.none { it.id == current }) {
            targetFolderId = null
        }
    }

    val extractedLink = remember(rawLink) { SharedContentParser.extractLink(rawLink) }
    val hasLinkInputError = rawLink.isNotBlank() && extractedLink == null

    val photoPicker = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.PickMultipleVisualMedia(20)
    ) { uris ->
        if (uris.isNotEmpty()) {
            store.ingestContentUris(uris, targetFolderId = targetFolderId, onDone = onDone)
        }
    }

    val filePicker = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        if (uris.isNotEmpty()) {
            store.ingestContentUris(uris, targetFolderId = targetFolderId, onDone = onDone)
        }
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .navigationBarsPadding()
            .padding(horizontal = 18.dp)
            .padding(bottom = 26.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Text(
            text = "采集素材",
            style = MaterialTheme.typography.headlineSmall,
            color = c.textPrimary
        )

        if (state.isIngesting) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    text = "正在解析并导入素材…",
                    style = MaterialTheme.typography.labelMedium,
                    color = c.accent
                )
                FluentProgressBar(progress = 0.68f)
            }
        }

        // Destination folder strip (4dp Fluent chips)
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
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
                        selected = targetFolderId == null,
                        enabled = !state.isIngesting,
                        onClick = { targetFolderId = null }
                    )
                }
                items(state.folders, key = { it.id }) { folder ->
                    FluentFilterChip(
                        label = folder.name,
                        selected = targetFolderId == folder.id,
                        swatchColor = parseHexColor(folder.colorHex),
                        enabled = !state.isIngesting,
                        onClick = { targetFolderId = folder.id }
                    )
                }
            }
        }

        // Crisp 8dp Fluent Capture Source Cards
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            FluentCaptureCard(
                icon = Icons.Rounded.PhotoLibrary,
                title = "从相册导入",
                subtitle = "支持图片与视频多选",
                enabled = !state.isIngesting,
                modifier = Modifier.weight(1f),
                onClick = {
                    photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo))
                }
            )
            FluentCaptureCard(
                icon = Icons.Rounded.FolderOpen,
                title = "从文件导入",
                subtitle = "图片、PDF、设计稿",
                enabled = !state.isIngesting,
                modifier = Modifier.weight(1f),
                onClick = { filePicker.launch(arrayOf("*/*")) }
            )
        }

        FluentCaptureCard(
            icon = Icons.Rounded.ContentPaste,
            title = "一键收藏剪贴板",
            subtitle = "自动识别小红书 / X / 抖音 / 网页链接与分享文案",
            enabled = !state.isIngesting,
            modifier = Modifier.fillMaxWidth(),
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
                    return@FluentCaptureCard
                }
                val parsed = SharedContentParser.extractLink(text)
                if (parsed == null) {
                    rawLink = text
                    store.showToast("剪贴板内容中未识别到有效网页链接")
                } else {
                    rawLink = text
                    store.ingestWebUrl(
                        rawText = parsed.url,
                        targetFolderId = targetFolderId,
                        title = parsed.companionTitle,
                        notes = parsed.companionNotes,
                        onDone = onDone
                    )
                }
            }
        )

        FluentTextField(
            value = rawLink,
            onValueChange = { rawLink = it },
            enabled = !state.isIngesting,
            label = "网页或社媒分享链接",
            placeholder = "粘贴小红书、X、GitHub 或含链接的分享文案…",
            leadingContent = {
                Icon(Icons.Rounded.Link, contentDescription = null, tint = c.textSecondary, modifier = Modifier.size(16.dp))
            },
            trailingContent = if (rawLink.isNotEmpty() && !state.isIngesting) {
                {
                    FluentIconButton(
                        icon = Icons.Rounded.Clear,
                        contentDescription = "清空链接",
                        onClick = { rawLink = "" },
                        iconSize = 14.dp,
                        buttonSize = 22.dp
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
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(FluentRadii.CardShape)
                    .background(c.cardSolidSurface, FluentRadii.CardShape)
                    .fluentCardBorder(FluentRadii.CardShape)
                    .padding(horizontal = 12.dp, vertical = 10.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.CheckCircleOutline,
                    contentDescription = null,
                    tint = c.success,
                    modifier = Modifier.size(17.dp)
                )
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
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
                                text = extractedLink.platformLabel ?: "网页链接",
                                style = MaterialTheme.typography.labelSmall,
                                color = c.accent
                            )
                        }
                        Text(
                            text = extractedLink.host,
                            style = MaterialTheme.typography.labelMedium,
                            color = c.textPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    Text(
                        text = extractedLink.url,
                        style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                        color = c.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        }

        FluentButton(
            onClick = {
                val parsed = extractedLink ?: return@FluentButton
                store.ingestWebUrl(
                    rawText = parsed.url,
                    targetFolderId = targetFolderId,
                    title = parsed.companionTitle,
                    notes = parsed.companionNotes,
                    onDone = onDone
                )
            },
            enabled = extractedLink != null && !state.isIngesting,
            variant = FluentButtonVariant.Accent,
            size = FluentButtonSize.Md,
            modifier = Modifier.fillMaxWidth()
        ) {
            Text(
                text = if (state.isIngesting) "正在解析并收藏…" else "解析并收藏链接",
                style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold)
            )
        }

        Spacer(Modifier.height(2.dp))
    }
}

@Composable
private fun FluentCaptureCard(
    icon: ImageVector,
    title: String,
    subtitle: String,
    enabled: Boolean = true,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    Column(
        modifier = modifier
            .alpha(if (enabled) 1f else 0.5f)
            .clip(FluentRadii.CardShape)
            .background(c.cardSolidSurface, FluentRadii.CardShape)
            .fluentCardBorder(FluentRadii.CardShape)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(34.dp)
                .clip(FluentRadii.ControlShape)
                .background(c.accentSoft, FluentRadii.ControlShape)
        ) {
            Icon(
                imageVector = icon,
                contentDescription = title,
                tint = c.accent,
                modifier = Modifier.size(18.dp)
            )
        }
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleSmall,
                color = c.textPrimary
            )
            Text(
                text = subtitle,
                style = MaterialTheme.typography.bodySmall,
                color = c.textSecondary
            )
        }
    }
}
