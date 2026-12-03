@file:OptIn(ExperimentalMaterial3Api::class)

package com.charkle.android.ui.detail

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.CallSplit
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Compare
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.charkle.android.core.AssetDto
import com.charkle.android.core.VersionStackCandidateDto
import com.charkle.android.core.cleanVersionEditorName
import com.charkle.android.core.cleanVersionTimelineNote
import com.charkle.android.core.formatVersionShortTimestamp
import com.charkle.android.core.resolveMimeTypeForAsset
import com.charkle.android.core.resolvePrimaryVersionAsset
import com.charkle.android.core.sortedVersionStack
import com.charkle.android.core.totalDiffChangedBlocks
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentSheetDragHandle
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.fluentCardBorder
import com.charkle.android.store.AppToastTone
import com.charkle.android.store.CharkleAppStore
import kotlinx.coroutines.launch
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

/**
 * Shared Version History Section matching Windows `VersionHistorySection.tsx` 1:1.
 * Embedded inside `AssetInspectorPanel` (Phone bottom sheet + Tablet `320dp` pane) and
 * reused inside `VersionTimelineBottomSheet` from Compact View `vN/M ▾` badge.
 */
@Composable
fun VersionHistorySection(
    asset: AssetDto,
    store: CharkleAppStore,
    onSelectVersion: (AssetDto) -> Unit,
    onComparePair: (baseId: String, targetId: String) -> Unit,
    onShareVersion: ((AssetDto) -> Unit)? = null,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val context = LocalContext.current
    val coroutineScope = rememberCoroutineScope()
    val uiState by store.state.collectAsState()

    val siblings = remember(asset, uiState.versionStacksByGroupId) {
        store.getVersionStackSiblings(asset)
    }
    val hasStack = siblings.size > 1
    val primaryAsset = remember(siblings) { resolvePrimaryVersionAsset(siblings) ?: asset }
    val newestFirst = remember(siblings) { siblings.asReversed() }

    var candidate by remember(asset.id, hasStack) { mutableStateOf<VersionStackCandidateDto?>(null) }
    var candidateDismissed by remember(asset.id) { mutableStateOf(false) }
    var showLinkPicker by remember { mutableStateOf(false) }
    var editingMetaForId by remember(asset.id) { mutableStateOf<String?>(null) }
    var editorDraft by remember { mutableStateOf("") }
    var noteDraft by remember { mutableStateOf("") }

    LaunchedEffect(asset.id, hasStack) {
        if (!hasStack && !asset.isTrashed) {
            candidate = store.detectVersionStackCandidate(asset.id)
        } else {
            candidate = null
        }
    }

    val importNewVersionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        if (uris.isNotEmpty()) {
            store.importNewVersionForAsset(
                targetAssetId = asset.id,
                uris = uris,
                pinAsPrimary = true,
                onDone = { created ->
                    if (created != null) onSelectVersion(created)
                }
            )
        }
    }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .clip(M3Radii.MediumShape)
            .background(if (c.isDark) scheme.surfaceContainer else scheme.surfaceContainerLow, M3Radii.MediumShape)
            .border(0.75.dp, scheme.outlineVariant, M3Radii.MediumShape)
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        // Section Header
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.History,
                    contentDescription = null,
                    tint = scheme.onSurfaceVariant,
                    modifier = Modifier.size(16.dp)
                )
                Text(
                    text = "历史版本",
                    style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                    color = scheme.onSurface
                )
                if (hasStack) {
                    Surface(shape = CircleShape, color = scheme.surfaceContainerHigh) {
                        Text(
                            text = "${siblings.size} 版",
                            style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                            color = scheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
                        )
                    }
                }
            }

            if (hasStack) {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    val activeIsPrimary = asset.id.equals(primaryAsset.id, ignoreCase = true)
                    if (!activeIsPrimary) {
                        FluentButton(
                            onClick = { store.setPrimaryVersion(asset.id) },
                            variant = FluentButtonVariant.Subtle,
                            size = FluentButtonSize.Sm
                        ) {
                            Text("设为主版", style = MaterialTheme.typography.labelSmall)
                        }
                    }
                    FluentButton(
                        onClick = {
                            val idx = siblings.indexOfFirst { it.id.equals(asset.id, ignoreCase = true) }
                            val pair = if (idx > 0) {
                                siblings[idx - 1].id to asset.id
                            } else if (siblings.size >= 2) {
                                siblings[siblings.size - 2].id to siblings.last().id
                            } else {
                                null
                            }
                            if (pair != null) onComparePair(pair.first, pair.second)
                        },
                        variant = FluentButtonVariant.Standard,
                        size = FluentButtonSize.Sm
                    ) {
                        Icon(Icons.Rounded.Compare, contentDescription = null, modifier = Modifier.size(14.dp))
                        Text("对比差异", style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
        }

        // Smart Version Stack Candidate Banner
        val activeCandidate = candidate?.takeIf { !candidateDismissed && !hasStack }
        if (activeCandidate != null) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(M3Radii.SmallShape)
                    .background(c.accentSoft)
                    .border(0.75.dp, c.accentRing, M3Radii.SmallShape)
                    .padding(10.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Text(
                    text = "归入《${activeCandidate.targetTitle}》历史版本？",
                    style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                    color = c.textPrimary,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FluentButton(
                        onClick = {
                            candidateDismissed = true
                            store.joinVersionStack(
                                assetId = asset.id,
                                targetAssetOrGroupId = if (activeCandidate.existingStackExists) {
                                    activeCandidate.targetGroupId
                                } else {
                                    activeCandidate.targetAssetId
                                },
                                editorName = activeCandidate.suggestedEditorName,
                                versionLabel = activeCandidate.suggestedVersionLabel,
                                pinAsPrimary = true
                            )
                        },
                        variant = FluentButtonVariant.Accent,
                        size = FluentButtonSize.Sm
                    ) {
                        Text("归入 v${activeCandidate.nextVersionNumber}", style = MaterialTheme.typography.labelSmall)
                    }
                    FluentButton(
                        onClick = { candidateDismissed = true },
                        variant = FluentButtonVariant.Subtle,
                        size = FluentButtonSize.Sm
                    ) {
                        Text("忽略", style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
        }

        // Vertical Hairline Timeline Spine (Newest -> Oldest)
        if (hasStack) {
            Column(modifier = Modifier.fillMaxWidth()) {
                newestFirst.forEachIndexed { listIdx, item ->
                    val meta = item.richMetadata?.versionStack
                    val verTag = meta?.displayVersionTag ?: "v${siblings.size - listIdx}"
                    val isPrimary = item.id.equals(primaryAsset.id, ignoreCase = true)
                    val isCurrent = item.id.equals(asset.id, ignoreCase = true)
                    val isFirst = listIdx == 0
                    val isLast = listIdx == newestFirst.lastIndex

                    val cleanNote = cleanVersionTimelineNote(meta?.changeNote, meta?.versionLabel)
                    val cleanEditor = cleanVersionEditorName(meta?.editorName, cleanNote)
                    val timestamp = formatVersionShortTimestamp(item.createdAt)
                    val diffSummary = item.richMetadata?.document?.diffSummary
                    val deltaCount = totalDiffChangedBlocks(diffSummary)
                    val olderSibling = newestFirst.getOrNull(listIdx + 1)

                    var menuExpanded by remember(item.id) { mutableStateOf(false) }

                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(IntrinsicSize.Min)
                            .clip(M3Radii.SmallShape)
                            .background(
                                if (isCurrent) scheme.surfaceContainerHigh.copy(alpha = 0.72f)
                                else Color.Transparent
                            )
                            .clickable { onSelectVersion(item) }
                            .padding(horizontal = 6.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.Top
                    ) {
                        // Left Timeline Spine & Node Dot
                        Column(
                            modifier = Modifier
                                .width(20.dp)
                                .fillMaxHeight(),
                            horizontalAlignment = Alignment.CenterHorizontally
                        ) {
                            Box(
                                modifier = Modifier
                                    .width(1.dp)
                                    .height(7.dp)
                                    .background(if (isFirst) Color.Transparent else scheme.outlineVariant)
                            )
                            Box(
                                modifier = Modifier
                                    .size(9.dp)
                                    .clip(CircleShape)
                                    .background(if (isPrimary) scheme.primary else Color.Transparent)
                                    .border(
                                        width = if (isPrimary) 0.dp else 1.5.dp,
                                        color = if (isCurrent) scheme.onSurface else scheme.onSurfaceVariant,
                                        shape = CircleShape
                                    )
                            )
                            Box(
                                modifier = Modifier
                                    .width(1.dp)
                                    .weight(1f)
                                    .background(if (isLast) Color.Transparent else scheme.outlineVariant)
                            )
                        }

                        Spacer(Modifier.width(6.dp))

                        // Right Content
                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(3.dp)
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                Text(
                                    text = verTag,
                                    style = MaterialTheme.typography.labelMedium.copy(
                                        fontFamily = FontFamily.Monospace,
                                        fontWeight = FontWeight.SemiBold
                                    ),
                                    color = if (isPrimary) scheme.primary else scheme.onSurface
                                )
                                if (isPrimary) {
                                    Surface(shape = CircleShape, color = c.accentSoft) {
                                        Text(
                                            text = "主版",
                                            style = MaterialTheme.typography.labelSmall,
                                            color = c.accent,
                                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.dp)
                                        )
                                    }
                                }
                                if (deltaCount > 0 && olderSibling != null) {
                                    Surface(
                                        onClick = { onComparePair(olderSibling.id, item.id) },
                                        shape = CircleShape,
                                        color = scheme.surfaceContainerHighest
                                    ) {
                                        Text(
                                            text = "Δ $deltaCount",
                                            style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                            color = scheme.onSurfaceVariant,
                                            modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.dp)
                                        )
                                    }
                                }
                                Spacer(Modifier.weight(1f))
                                Text(
                                    text = timestamp,
                                    style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                                    color = scheme.onSurfaceVariant
                                )
                            }

                            if (!cleanNote.isNullOrBlank() || !cleanEditor.isNullOrBlank()) {
                                val detailLine = listOfNotNull(cleanEditor, cleanNote).joinToString("  ")
                                Text(
                                    text = detailLine,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = scheme.onSurfaceVariant,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                        }

                        // Compact Pin + Overflow Menu
                        if (!isPrimary) {
                            IconButton(
                                onClick = { store.setPrimaryVersion(item.id) },
                                modifier = Modifier.size(28.dp)
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.PushPin,
                                    contentDescription = "设为主版本",
                                    tint = scheme.onSurfaceVariant,
                                    modifier = Modifier.size(15.dp)
                                )
                            }
                        }

                        Box {
                            IconButton(
                                onClick = { menuExpanded = true },
                                modifier = Modifier.size(28.dp)
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.MoreVert,
                                    contentDescription = "版本操作",
                                    tint = scheme.onSurfaceVariant,
                                    modifier = Modifier.size(16.dp)
                                )
                            }
                            DropdownMenu(
                                expanded = menuExpanded,
                                onDismissRequest = { menuExpanded = false }
                            ) {
                                DropdownMenuItem(
                                    text = { Text("查看 $verTag") },
                                    onClick = {
                                        menuExpanded = false
                                        onSelectVersion(item)
                                    }
                                )
                                if (!isCurrent) {
                                    DropdownMenuItem(
                                        text = { Text("与当前版对比差异") },
                                        leadingIcon = { Icon(Icons.Rounded.Compare, null, Modifier.size(16.dp)) },
                                        onClick = {
                                            menuExpanded = false
                                            val itemVer = item.richMetadata?.versionStack?.versionNumber ?: 0
                                            val curVer = asset.richMetadata?.versionStack?.versionNumber ?: 0
                                            if (itemVer <= curVer) {
                                                onComparePair(item.id, asset.id)
                                            } else {
                                                onComparePair(asset.id, item.id)
                                            }
                                        }
                                    )
                                }
                                if (!isPrimary) {
                                    DropdownMenuItem(
                                        text = { Text("设为主版本") },
                                        leadingIcon = { Icon(Icons.Rounded.PushPin, null, Modifier.size(16.dp)) },
                                        onClick = {
                                            menuExpanded = false
                                            store.setPrimaryVersion(item.id)
                                        }
                                    )
                                }
                                DropdownMenuItem(
                                    text = { Text("编辑修改人与备注") },
                                    leadingIcon = { Icon(Icons.Rounded.Edit, null, Modifier.size(16.dp)) },
                                    onClick = {
                                        menuExpanded = false
                                        editingMetaForId = item.id
                                        editorDraft = meta?.editorName.orEmpty()
                                        noteDraft = meta?.changeNote.orEmpty()
                                    }
                                )
                                if (onShareVersion != null) {
                                    DropdownMenuItem(
                                        text = { Text("分享此版文件") },
                                        leadingIcon = { Icon(Icons.Rounded.Share, null, Modifier.size(16.dp)) },
                                        onClick = {
                                            menuExpanded = false
                                            onShareVersion(item)
                                        }
                                    )
                                }
                                DropdownMenuItem(
                                    text = { Text("用其他应用打开") },
                                    leadingIcon = { Icon(Icons.AutoMirrored.Rounded.OpenInNew, null, Modifier.size(16.dp)) },
                                    onClick = {
                                        menuExpanded = false
                                        coroutineScope.launch {
                                            openAssetInExternalApp(
                                                context = context,
                                                store = store,
                                                asset = item
                                            )
                                        }
                                    }
                                )
                                DropdownMenuItem(
                                    text = { Text("拆分为独立素材", color = c.danger) },
                                    leadingIcon = {
                                        Icon(
                                            Icons.AutoMirrored.Rounded.CallSplit,
                                            null,
                                            tint = c.danger,
                                            modifier = Modifier.size(16.dp)
                                        )
                                    },
                                    onClick = {
                                        menuExpanded = false
                                        store.unstackVersion(item.id)
                                    }
                                )
                            }
                        }
                    }
                }
            }
        } else {
            Text(
                text = "当前仅 1 个版本，可导入新版本或关联库内同源文档建立版本栈。",
                style = MaterialTheme.typography.bodySmall,
                color = scheme.onSurfaceVariant
            )
        }

        // Inline Editor for Version Metadata
        val editTargetId = editingMetaForId
        if (editTargetId != null) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(M3Radii.SmallShape)
                    .background(scheme.surfaceContainerLowest)
                    .border(0.75.dp, scheme.outlineVariant, M3Radii.SmallShape)
                    .padding(10.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                FluentTextField(
                    value = editorDraft,
                    onValueChange = { editorDraft = it },
                    label = "修改人（可选）",
                    placeholder = "例如：张明",
                    singleLine = true
                )
                FluentTextField(
                    value = noteDraft,
                    onValueChange = { noteDraft = it },
                    label = "版本备注（可选）",
                    placeholder = "说明本版改动重点…",
                    singleLine = true
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End)
                ) {
                    FluentButton(
                        onClick = { editingMetaForId = null },
                        variant = FluentButtonVariant.Subtle,
                        size = FluentButtonSize.Sm
                    ) {
                        Text("取消", style = MaterialTheme.typography.labelSmall)
                    }
                    FluentButton(
                        onClick = {
                            store.updateVersionMetadata(
                                assetId = editTargetId,
                                editorName = editorDraft,
                                changeNote = noteDraft
                            )
                            editingMetaForId = null
                        },
                        variant = FluentButtonVariant.Accent,
                        size = FluentButtonSize.Sm
                    ) {
                        Text("保存", style = MaterialTheme.typography.labelSmall)
                    }
                }
            }
        }

        // Bottom Actions: Import New Version + Link Existing Asset
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            FluentButton(
                onClick = { importNewVersionLauncher.launch(arrayOf("*/*")) },
                variant = FluentButtonVariant.Standard,
                size = FluentButtonSize.Sm,
                modifier = Modifier.weight(1f)
            ) {
                Icon(Icons.Rounded.Add, contentDescription = null, modifier = Modifier.size(15.dp))
                Text("导入新版本", style = MaterialTheme.typography.labelSmall)
            }
            FluentButton(
                onClick = { showLinkPicker = true },
                variant = FluentButtonVariant.Standard,
                size = FluentButtonSize.Sm,
                modifier = Modifier.weight(1f)
            ) {
                Icon(Icons.Rounded.Link, contentDescription = null, modifier = Modifier.size(15.dp))
                Text("关联库内文件", style = MaterialTheme.typography.labelSmall)
            }
        }
    }

    if (showLinkPicker) {
        LinkExistingVersionSheet(
            anchorAsset = asset,
            store = store,
            onDismiss = { showLinkPicker = false },
            onPickAsset = { picked ->
                showLinkPicker = false
                val targetGroup = asset.richMetadata?.versionStack?.groupId ?: asset.id
                store.joinVersionStack(
                    assetId = picked.id,
                    targetAssetOrGroupId = targetGroup,
                    pinAsPrimary = true,
                    adoptTargetFolder = true
                )
            }
        )
    }
}

@Composable
private fun LinkExistingVersionSheet(
    anchorAsset: AssetDto,
    store: CharkleAppStore,
    onDismiss: () -> Unit,
    onPickAsset: (AssetDto) -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    var query by remember { mutableStateOf("") }

    var candidates by remember { mutableStateOf<List<AssetDto>>(emptyList()) }
    var isLoading by remember { mutableStateOf(true) }
    var loadFailed by remember { mutableStateOf(false) }
    var retryCount by remember { mutableIntStateOf(0) }
    LaunchedEffect(anchorAsset.id, anchorAsset.richMetadata?.versionStack?.groupId, query, retryCount) {
        isLoading = true
        loadFailed = false
        if (query.isNotBlank()) delay(180)
        try {
            candidates = store.repository.fetchVersionLinkCandidates(anchorAsset.id, query)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            loadFailed = true
        }
        isLoading = false
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        shape = M3Radii.SheetTopShape,
        containerColor = scheme.surfaceContainerLow,
        scrimColor = c.smokeScrim,
        dragHandle = { FluentSheetDragHandle() }
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Text(
                text = "关联库内文件为历史版本",
                style = MaterialTheme.typography.titleMedium,
                color = scheme.onSurface
            )
            FluentTextField(
                value = query,
                onValueChange = { query = it },
                placeholder = "搜索标题或文件名…",
                leadingContent = {
                    Icon(Icons.Rounded.Search, contentDescription = null, tint = scheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
                },
                singleLine = true
            )
            if (isLoading || loadFailed || candidates.isEmpty()) {
                Text(
                    text = when {
                        isLoading -> "正在查找素材…"
                        loadFailed -> "无法加载素材"
                        else -> "没有可关联的同类型素材"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = scheme.onSurfaceVariant,
                    modifier = Modifier.padding(vertical = 16.dp)
                )
                if (loadFailed) {
                    FluentButton(
                        onClick = { retryCount++ },
                        variant = FluentButtonVariant.Standard,
                        size = FluentButtonSize.Sm
                    ) {
                        Text("重试")
                    }
                }
            } else {
                LazyColumn(
                    modifier = Modifier.fillMaxWidth().heightIn(max = 360.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    items(candidates, key = { it.id }) { item ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(M3Radii.SmallShape)
                                .background(scheme.surfaceContainerLowest)
                                .border(0.5.dp, scheme.outlineVariant, M3Radii.SmallShape)
                                .clickable { onPickAsset(item) }
                                .padding(horizontal = 12.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(
                                    text = item.title,
                                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                                    color = scheme.onSurface,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Text(
                                    text = "${item.fileName}  ${formatVersionShortTimestamp(item.createdAt)}",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = scheme.onSurfaceVariant,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            Text(
                                text = "关联",
                                style = MaterialTheme.typography.labelMedium,
                                color = scheme.primary
                            )
                        }
                    }
                }
            }
        }
    }
}

/**
 * Standalone Vertical Version Timeline Bottom Sheet triggered from Compact View's `vN/M ▾` pill.
 */
@Composable
fun VersionTimelineBottomSheet(
    asset: AssetDto,
    store: CharkleAppStore,
    onDismiss: () -> Unit,
    onOpenVersion: (AssetDto) -> Unit,
    onComparePair: (baseId: String, targetId: String) -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        shape = M3Radii.SheetTopShape,
        containerColor = scheme.surfaceContainerLow,
        scrimColor = c.smokeScrim,
        dragHandle = { FluentSheetDragHandle() }
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Text(
                text = asset.title,
                style = MaterialTheme.typography.titleMedium,
                color = scheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            VersionHistorySection(
                asset = asset,
                store = store,
                onSelectVersion = { picked ->
                    onDismiss()
                    onOpenVersion(picked)
                },
                onComparePair = { baseId, targetId ->
                    onDismiss()
                    onComparePair(baseId, targetId)
                }
            )
        }
    }
}
