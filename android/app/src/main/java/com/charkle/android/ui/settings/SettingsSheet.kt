package com.charkle.android.ui.settings

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.BrightnessAuto
import androidx.compose.material.icons.rounded.CloudDone
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.CloudSync
import androidx.compose.material.icons.rounded.DarkMode
import androidx.compose.material.icons.rounded.DeleteSweep
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.HighQuality
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.LightMode
import androidx.compose.material.icons.rounded.Palette
import androidx.compose.material.icons.rounded.ScreenRotation
import androidx.compose.material.icons.rounded.Storage
import androidx.compose.material.icons.rounded.Sync
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.charkle.android.core.LocalImportMode
import com.charkle.android.core.RenameFileWithTitlePreference
import com.charkle.android.core.activeLocationSummary
import com.charkle.android.core.enabledBackends
import com.charkle.android.core.formatRelativeCocoaTime
import com.charkle.android.core.hasOnlyUnauthenticatedGoogleBackends
import com.charkle.android.designsystem.CharkleAppearanceMode
import com.charkle.android.designsystem.FluentBrandMark
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentDialogShell
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentNavItemRow
import com.charkle.android.designsystem.FluentProgressBar
import com.charkle.android.designsystem.FluentSegmentOption
import com.charkle.android.designsystem.FluentSegmentedControl
import com.charkle.android.designsystem.FluentSettingsRow
import com.charkle.android.designsystem.FluentSubtitleTone
import com.charkle.android.designsystem.FluentToggleSwitch
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.M3SegmentedCardGroup
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import java.util.Locale
import kotlin.math.roundToInt

private const val BYTES_PER_GB = 1024L * 1024L * 1024L
private val CACHE_BUDGET_PRESETS_GB = listOf(1, 2, 4, 8)

private enum class SettingsTab(val id: String, val label: String) {
    General("general", "外观与显示"),
    Sync("sync", "云端与多后端同步"),
    Storage("storage", "存储与离线缓存"),
    About("about", "关于 Charkle")
}

/**
 * Full-Screen Native Android Material 3 Settings Hub:
 * - Phone (`< 600dp`): Full-screen hierarchical Android Settings page with `M3SegmentedCardGroup`
 *   (`20dp` outer / `4dp` inner segmented cards) and Predictive Back (`subpage -> root settings -> workspace`).
 * - Tablet / Foldable (`>= 600dp`): Full-height M3 Adaptive List-Detail 2-Pane layout (`248dp` left category pane + right detail pane).
 */
@Composable
fun SettingsSheetContent(
    state: CharkleUiState,
    store: CharkleAppStore,
    isExpandedWidth: Boolean = false,
    initialTab: String = "general",
    onDone: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    var activeTab by remember(initialTab) {
        mutableStateOf(
            SettingsTab.entries.firstOrNull { it.id == initialTab } ?: SettingsTab.General
        )
    }
    var showSyncSubpage by remember(initialTab) { mutableStateOf(initialTab == "sync") }
    var showEvictConfirm by remember { mutableStateOf(false) }

    BackHandler(onBack = onDone)

    val enabledBackendsList = state.syncConfig.enabledBackends()
    val enabledBackends = enabledBackendsList.size
    val awaitingGoogleSignIn = state.syncConfig.hasOnlyUnauthenticatedGoogleBackends(state.syncStatus)
    val isSyncReady = enabledBackends > 0 && !awaitingGoogleSignIn
    val isSyncingNow = state.isSyncing || state.syncStatus.isSyncing
    val lastSyncedLabel = formatRelativeCocoaTime(state.syncStatus.lastSyncedAt)
    val syncError = state.syncStatus.lastError
        ?: state.syncStatus.backendStatuses.firstOrNull { !it.lastError.isNullOrBlank() }?.lastError

    val totalUsedBytes = state.cacheStats.thumbnailBytes + state.cacheStats.originalCacheBytes
    val budgetBytes = state.cacheStats.budgetBytes.coerceAtLeast(BYTES_PER_GB)
    val budgetGbRounded = (budgetBytes.toDouble() / BYTES_PER_GB.toDouble()).roundToInt().coerceAtLeast(1)
    val usageFraction = (totalUsedBytes.toDouble() / budgetBytes.toDouble()).toFloat().coerceIn(0f, 1f)
    val reclaimableBytes = (state.cacheStats.originalCacheBytes - state.cacheStats.pinnedOfflineBytes)
        .coerceAtLeast(0L)

    if (isExpandedWidth) {
        // =============================================================
        // TABLET / FOLDABLE: Full-Screen M3 List-Detail Two-Pane Settings
        // =============================================================
        Column(
            modifier = Modifier
                .fillMaxSize()
                .background(scheme.background)
                .statusBarsPadding()
                .navigationBarsPadding()
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(60.dp)
                    .padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                IconButton(onClick = onDone) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                        contentDescription = "返回工作区",
                        tint = scheme.onSurface
                    )
                }
                Text(
                    text = "设置",
                    style = MaterialTheme.typography.headlineSmall,
                    color = scheme.onSurface,
                    modifier = Modifier.weight(1f)
                )
            }
            FluentHairlineDivider()

            Row(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
            ) {
                // Left 248dp M3 Category Pane
                Column(
                    modifier = Modifier
                        .width(248.dp)
                        .fillMaxHeight()
                        .background(scheme.surfaceContainerLow)
                        .padding(horizontal = 12.dp, vertical = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    FluentNavItemRow(
                        label = SettingsTab.Sync.label,
                        active = activeTab == SettingsTab.Sync,
                        vectorIcon = Icons.Rounded.CloudSync,
                        dotColor = when {
                            syncError != null -> c.danger
                            isSyncReady -> c.success
                            awaitingGoogleSignIn -> c.warning
                            else -> null
                        },
                        badgeText = if (enabledBackends > 0) enabledBackends.toString() else null,
                        onClick = { activeTab = SettingsTab.Sync }
                    )
                    FluentNavItemRow(
                        label = SettingsTab.General.label,
                        active = activeTab == SettingsTab.General,
                        vectorIcon = Icons.Rounded.Palette,
                        onClick = { activeTab = SettingsTab.General }
                    )
                    FluentNavItemRow(
                        label = SettingsTab.Storage.label,
                        active = activeTab == SettingsTab.Storage,
                        vectorIcon = Icons.Rounded.Storage,
                        onClick = { activeTab = SettingsTab.Storage }
                    )
                    FluentNavItemRow(
                        label = SettingsTab.About.label,
                        active = activeTab == SettingsTab.About,
                        vectorIcon = Icons.Rounded.Info,
                        onClick = { activeTab = SettingsTab.About }
                    )
                }

                // Right Detail Pane
                Surface(
                    shape = RoundedCornerShape(topStart = 24.dp),
                    color = scheme.background,
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxHeight()
                ) {
                    when (activeTab) {
                        SettingsTab.General -> {
                            Column(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .verticalScroll(rememberScrollState())
                                    .padding(horizontal = 24.dp, vertical = 20.dp),
                                verticalArrangement = Arrangement.spacedBy(20.dp)
                            ) {
                                AppearanceSection(state = state, store = store)
                                ImportAndFilesSection(state = state, store = store)
                                VideoPlaybackSection(state = state, store = store)
                            }
                        }

                        SettingsTab.Sync -> {
                            MultiBackendSyncContent(
                                state = state,
                                store = store,
                                onBack = { activeTab = SettingsTab.General },
                                embedded = true
                            )
                        }

                        SettingsTab.Storage -> {
                            Column(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .verticalScroll(rememberScrollState())
                                    .padding(horizontal = 24.dp, vertical = 20.dp),
                                verticalArrangement = Arrangement.spacedBy(20.dp)
                            ) {
                                StorageSection(
                                    state = state,
                                    store = store,
                                    totalUsedBytes = totalUsedBytes,
                                    budgetGbRounded = budgetGbRounded,
                                    usageFraction = usageFraction,
                                    reclaimableBytes = reclaimableBytes,
                                    onRequestEvict = { showEvictConfirm = true }
                                )
                            }
                        }

                        SettingsTab.About -> {
                            Column(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .verticalScroll(rememberScrollState())
                                    .padding(horizontal = 24.dp, vertical = 20.dp),
                                verticalArrangement = Arrangement.spacedBy(20.dp)
                            ) {
                                AboutSection(state = state)
                            }
                        }
                    }
                }
            }
        }
    } else {
        // =============================================================
        // PHONE (< 600dp): Full-Screen Hierarchical Android M3 Settings
        // =============================================================
        BackHandler(enabled = showSyncSubpage) {
            showSyncSubpage = false
        }

        if (showSyncSubpage) {
            MultiBackendSyncContent(
                state = state,
                store = store,
                onBack = {
                    if (initialTab == "sync") {
                        onDone()
                    } else {
                        showSyncSubpage = false
                    }
                },
                embedded = false
            )
            return
        }

        Column(
            modifier = Modifier
                .fillMaxSize()
                .background(scheme.background)
                .statusBarsPadding()
        ) {
            // Native Android Top App Bar
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(58.dp)
                    .padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                IconButton(onClick = onDone) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                        contentDescription = "返回",
                        tint = scheme.onSurface
                    )
                }
                Text(
                    text = "设置",
                    style = MaterialTheme.typography.headlineSmall,
                    color = scheme.onSurface,
                    modifier = Modifier.weight(1f)
                )
            }

            Column(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .navigationBarsPadding()
                    .padding(horizontal = 16.dp)
                    .padding(top = 6.dp, bottom = 32.dp),
                verticalArrangement = Arrangement.spacedBy(22.dp)
            ) {
                // 1. Cloud Sync Hero & Multi-Backend Entry Group
                val syncSubtitle = when {
                    syncError != null -> "同步出现异常，点击查看原因与重试"
                    awaitingGoogleSignIn -> "Google Drive 待授权登录，点击前往完成"
                    enabledBackends > 0 && state.syncStatus.pendingOpCount > 0 ->
                        "已启用 $enabledBackends 个后端 / 待同步 ${state.syncStatus.pendingOpCount} 项"
                    enabledBackends > 0 && lastSyncedLabel != null ->
                        "已启用 $enabledBackends 个后端 / 上次同步 $lastSyncedLabel"
                    enabledBackends > 0 ->
                        "已启用 $enabledBackends 个后端 / ${state.syncConfig.activeLocationSummary()}"
                    else ->
                        "配置 Google Drive / WebDAV / 本地目录实现跨端无损互通"
                }

                M3SegmentedCardGroup(
                    title = "云端与多后端同步",
                    items = listOf(
                        {
                            FluentSettingsRow(
                                title = "管理同步后端与账号",
                                subtitle = syncSubtitle,
                                subtitleTone = if (syncError != null) FluentSubtitleTone.Destructive else FluentSubtitleTone.Default,
                                icon = when {
                                    syncError != null -> Icons.Rounded.ErrorOutline
                                    isSyncReady -> Icons.Rounded.CloudDone
                                    else -> Icons.Rounded.CloudOff
                                },
                                iconTint = when {
                                    syncError != null -> c.danger
                                    isSyncReady -> c.success
                                    else -> c.warning
                                },
                                onClick = { showSyncSubpage = true },
                                trailing = {
                                    Icon(
                                        imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                                        contentDescription = null,
                                        tint = scheme.onSurfaceVariant,
                                        modifier = Modifier.size(20.dp)
                                    )
                                }
                            )
                        },
                        {
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 16.dp, vertical = 14.dp),
                                verticalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                                ) {
                                    Text(
                                        text = when {
                                            isSyncingNow ->
                                                state.syncStatus.currentDetail ?: "正在执行增量双向合并…"
                                            enabledBackends == 0 ->
                                                "当前为纯本机保存模式"
                                            awaitingGoogleSignIn ->
                                                "登录 Google 账号后即可开启自动同步"
                                            lastSyncedLabel != null ->
                                                state.syncStatus.currentDetail ?: "上次同步：$lastSyncedLabel"
                                            else ->
                                                state.syncStatus.currentDetail ?: "已连接同步后端"
                                        },
                                        style = MaterialTheme.typography.bodySmall,
                                        color = scheme.onSurfaceVariant,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis,
                                        modifier = Modifier.weight(1f)
                                    )
                                    FluentButton(
                                        onClick = {
                                            if (!isSyncReady) {
                                                showSyncSubpage = true
                                            } else {
                                                store.syncNow()
                                            }
                                        },
                                        enabled = !isSyncingNow,
                                        variant = if (!isSyncReady) FluentButtonVariant.Standard else FluentButtonVariant.Accent,
                                        size = FluentButtonSize.Sm
                                    ) {
                                        Icon(
                                            imageVector = Icons.Rounded.Sync,
                                            contentDescription = null,
                                            modifier = Modifier.size(16.dp)
                                        )
                                        Text(
                                            text = when {
                                                isSyncingNow -> "同步中"
                                                awaitingGoogleSignIn -> "去登录"
                                                enabledBackends == 0 -> "去配置"
                                                else -> "立即同步"
                                            },
                                            style = MaterialTheme.typography.labelLarge
                                        )
                                    }
                                }

                                if (!syncError.isNullOrBlank()) {
                                    FluentErrorBanner(message = syncError)
                                }

                                if (isSyncingNow) {
                                    FluentProgressBar(
                                        progress = (state.syncStatus.progressFraction ?: 0.5).toFloat()
                                    )
                                }
                            }
                        }
                    )
                )

                // 2. Appearance & Studio Neutrality Section
                AppearanceSection(state = state, store = store)

                // 2.2 Local Import & Original File Rename Preferences
                ImportAndFilesSection(state = state, store = store)

                // 2.5 Video Playback & Auto-Rotate Fullscreen Section
                VideoPlaybackSection(state = state, store = store)

                // 3. Storage & Offline Cache Section
                StorageSection(
                    state = state,
                    store = store,
                    totalUsedBytes = totalUsedBytes,
                    budgetGbRounded = budgetGbRounded,
                    usageFraction = usageFraction,
                    reclaimableBytes = reclaimableBytes,
                    onRequestEvict = { showEvictConfirm = true }
                )

                // 4. About Section
                AboutSection(state = state)
            }
        }
    }

    if (showEvictConfirm) {
        FluentDialogShell(
            title = "清理非置顶原图缓存？",
            onDismissRequest = { showEvictConfirm = false },
            dismissButton = {
                FluentButton(
                    onClick = { showEvictConfirm = false },
                    variant = FluentButtonVariant.Subtle,
                    size = FluentButtonSize.Sm
                ) {
                    Text("取消", style = MaterialTheme.typography.labelLarge)
                }
            },
            confirmButton = {
                FluentButton(
                    onClick = {
                        showEvictConfirm = false
                        store.evictCacheNow()
                    },
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Sm
                ) {
                    Text("立即清理", style = MaterialTheme.typography.labelLarge)
                }
            }
        ) {
            Text(
                text = if (reclaimableBytes > 0L) {
                    "将清理约 ${formatStorageBytes(reclaimableBytes)} 非置顶原图缓存；已离线置顶的素材、缩略图以及云端原图均会安全保留。"
                } else {
                    "将执行一次缓存回收整理；已离线置顶的素材、缩略图以及云端原图均会安全保留。"
                },
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
}

@Composable
private fun AppearanceSection(
    state: CharkleUiState,
    store: CharkleAppStore
) {
    val scheme = MaterialTheme.colorScheme
    val modeIndex = when (state.appearanceMode) {
        CharkleAppearanceMode.System -> 0
        CharkleAppearanceMode.Light -> 1
        CharkleAppearanceMode.Dark -> 2
    }

    M3SegmentedCardGroup(
        title = "外观与显示",
        caption = "Material 3 中性色准",
        items = listOf(
            {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Text(
                        text = "深浅色主题",
                        style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.Medium),
                        color = scheme.onSurface
                    )
                    FluentSegmentedControl(
                        options = listOf(
                            FluentSegmentOption("跟随系统", Icons.Rounded.BrightnessAuto),
                            FluentSegmentOption("浅色", Icons.Rounded.LightMode),
                            FluentSegmentOption("深色", Icons.Rounded.DarkMode)
                        ),
                        selectedIndex = modeIndex,
                        onSelect = { idx ->
                            val mode = when (idx) {
                                1 -> CharkleAppearanceMode.Light
                                2 -> CharkleAppearanceMode.Dark
                                else -> CharkleAppearanceMode.System
                            }
                            store.setAppearanceMode(mode)
                        },
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            },
            {
                FluentSettingsRow(
                    title = "控件跟随系统动态色",
                    subtitle = "自动校准至 WCAG 4.5:1 对比度，仅作用于按钮、开关与选中胶囊，画廊底面始终保持纯中性",
                    trailing = {
                        FluentToggleSwitch(
                            checked = state.followSystemAccentOnControls,
                            onCheckedChange = { store.setFollowSystemAccent(it) }
                        )
                    }
                )
            },
            {
                FluentSettingsRow(
                    title = "壁纸柔和导航壳层底色",
                    subtitle = "仅将系统壁纸主色以极低饱和度融入导航栏与侧栏，不污染作品画布",
                    trailing = {
                        FluentToggleSwitch(
                            checked = state.useWallpaperWorkspaceTint,
                            onCheckedChange = { store.setUseWallpaperWorkspaceTint(it) }
                        )
                    }
                )
            },
            {
                FluentSettingsRow(
                    title = "单图预览默认开启原色校对",
                    subtitle = "进入单图预览与收件箱时默认关闭环境氛围微光，提供严苛色准参照",
                    trailing = {
                        FluentToggleSwitch(
                            checked = state.defaultColorProofing,
                            onCheckedChange = { store.setDefaultColorProofing(it) }
                        )
                    }
                )
            }
        )
    )
}

@Composable
private fun ImportAndFilesSection(
    state: CharkleUiState,
    store: CharkleAppStore
) {
    val scheme = MaterialTheme.colorScheme
    val importModes = LocalImportMode.entries
    val selectedImportIdx = importModes.indexOf(state.localImportMode).coerceAtLeast(0)
    val renamePrefs = RenameFileWithTitlePreference.entries
    val selectedRenameIdx = renamePrefs.indexOf(state.renameFileWithTitle).coerceAtLeast(0)

    M3SegmentedCardGroup(
        title = "导入与文件",
        caption = "本地导入与可读原文件",
        items = listOf(
            {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        text = "本地文件导入方式",
                        style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.Medium),
                        color = scheme.onSurface
                    )
                    Text(
                        text = "移动：导入成功并核对一致后，把支持回收的原文件移到回收站",
                        style = MaterialTheme.typography.bodySmall,
                        color = scheme.onSurfaceVariant
                    )
                    FluentSegmentedControl(
                        options = importModes.map { FluentSegmentOption(it.label) },
                        selectedIndex = selectedImportIdx,
                        onSelect = { idx ->
                            importModes.getOrNull(idx)?.let(store::setLocalImportMode)
                        }
                    )
                }
            },
            {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        text = "改标题时同时重命名文件",
                        style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.Medium),
                        color = scheme.onSurface
                    )
                    Text(
                        text = "手动修改素材标题后，同步更新本地原文件及同步目录中的文件名",
                        style = MaterialTheme.typography.bodySmall,
                        color = scheme.onSurfaceVariant
                    )
                    FluentSegmentedControl(
                        options = renamePrefs.map { FluentSegmentOption(it.label) },
                        selectedIndex = selectedRenameIdx,
                        onSelect = { idx ->
                            renamePrefs.getOrNull(idx)?.let(store::setRenameFileWithTitle)
                        }
                    )
                }
            }
        )
    )
}

@Composable
private fun VideoPlaybackSection(
    state: CharkleUiState,
    store: CharkleAppStore
) {
    val scheme = MaterialTheme.colorScheme
    val qualityModes = listOf("auto" to "自动优选", "highest" to "最高画质", "1080" to "1080P", "720" to "720P")
    val selectedQualityIdx = qualityModes.indexOfFirst { it.first == state.preferredVideoQualityMode }.coerceAtLeast(0)

    M3SegmentedCardGroup(
        title = "视频播放与横屏适配",
        caption = "原生播放器与清晰度",
        items = listOf(
            {
                FluentSettingsRow(
                    title = "横握手机自动切换全屏",
                    subtitle = "播放视频时横持设备自动进入横屏全屏，回正竖持自动退出，需开启系统自动旋转",
                    icon = Icons.Rounded.ScreenRotation,
                    trailing = {
                        FluentToggleSwitch(
                            checked = state.autoRotateVideoFullscreen,
                            onCheckedChange = { store.setAutoRotateVideoFullscreen(it) }
                        )
                    }
                )
            },
            {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.HighQuality,
                            contentDescription = null,
                            tint = scheme.primary,
                            modifier = Modifier.size(18.dp)
                        )
                        Text(
                            text = "在线播放首选清晰度",
                            style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.Medium),
                            color = scheme.onSurface
                        )
                    }
                    FluentSegmentedControl(
                        options = qualityModes.map { (_, label) -> FluentSegmentOption(label) },
                        selectedIndex = selectedQualityIdx,
                        onSelect = { idx ->
                            qualityModes.getOrNull(idx)?.first?.let { store.setPreferredVideoQualityMode(it) }
                        },
                        modifier = Modifier.fillMaxWidth()
                    )
                    Text(
                        text = "对 B 站、YouTube、Vimeo 等支持多档位流的平台生效；播放中可随时在播放器清晰度面板切换",
                        style = MaterialTheme.typography.bodySmall,
                        color = scheme.onSurfaceVariant
                    )
                }
            }
        )
    )
}

@Composable
private fun StorageSection(
    state: CharkleUiState,
    store: CharkleAppStore,
    totalUsedBytes: Long,
    budgetGbRounded: Int,
    usageFraction: Float,
    reclaimableBytes: Long,
    onRequestEvict: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val selectedBudgetIdx = CACHE_BUDGET_PRESETS_GB.indexOf(budgetGbRounded).coerceAtLeast(0)

    M3SegmentedCardGroup(
        title = "存储与离线缓存",
        items = listOf(
            {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = "本地缓存占用",
                                style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.Medium),
                                color = scheme.onSurface
                            )
                            Text(
                                text = "已缓存原图 ${state.cacheStats.cachedOriginalCount} 项 / 离线置顶 ${state.cacheStats.pinnedAssetCount} 项",
                                style = MaterialTheme.typography.bodySmall,
                                color = scheme.onSurfaceVariant
                            )
                        }
                        Spacer(Modifier.width(8.dp))
                        Text(
                            text = "${formatStorageBytes(totalUsedBytes)} / $budgetGbRounded GB",
                            style = MaterialTheme.typography.labelLarge,
                            color = scheme.primary
                        )
                    }

                    FluentProgressBar(
                        progress = usageFraction,
                        color = if (usageFraction > 0.85f) c.warning else scheme.primary
                    )

                    Text(
                        text = "缩略图 ${formatStorageBytes(state.cacheStats.thumbnailBytes)} / 原图缓存 ${formatStorageBytes(state.cacheStats.originalCacheBytes)} / 置顶保护 ${formatStorageBytes(state.cacheStats.pinnedOfflineBytes)}",
                        style = MaterialTheme.typography.labelMedium,
                        color = scheme.onSurfaceVariant
                    )
                }
            },
            {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = "离线缓存上限",
                            style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.Medium),
                            color = scheme.onSurface
                        )
                        Text(
                            text = "超出时自动回收未置顶原图",
                            style = MaterialTheme.typography.labelMedium,
                            color = scheme.onSurfaceVariant
                        )
                    }
                    FluentSegmentedControl(
                        options = CACHE_BUDGET_PRESETS_GB.map { gb -> FluentSegmentOption("$gb GB") },
                        selectedIndex = selectedBudgetIdx,
                        onSelect = { idx ->
                            val gb = CACHE_BUDGET_PRESETS_GB.getOrElse(idx) { 2 }
                            store.setCacheBudgetGb(gb.toDouble())
                        },
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            },
            {
                FluentSettingsRow(
                    title = "清理非置顶原图缓存",
                    subtitle = if (reclaimableBytes > 0L) {
                        "预计可释放约 ${formatStorageBytes(reclaimableBytes)}，置顶素材与云端原图不受影响"
                    } else {
                        "当前无可回收的非置顶原图缓存"
                    },
                    icon = Icons.Rounded.DeleteSweep,
                    iconTint = scheme.primary,
                    onClick = onRequestEvict,
                    trailing = {
                        FluentButton(
                            onClick = onRequestEvict,
                            variant = FluentButtonVariant.Standard,
                            size = FluentButtonSize.Xs
                        ) {
                            Text("清理", style = MaterialTheme.typography.labelMedium)
                        }
                    }
                )
            }
        )
    )
}

@Composable
private fun AboutSection(state: CharkleUiState) {
    val scheme = MaterialTheme.colorScheme
    M3SegmentedCardGroup(
        title = "关于",
        items = listOf {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(14.dp)
            ) {
                FluentBrandMark(size = 32.dp)
                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(
                        text = "Charkle for Android",
                        style = MaterialTheme.typography.titleSmall,
                        color = scheme.onSurface
                    )
                    Text(
                        text = "核心引擎 v${state.engineVersion} / 跨平台无损双向同步协议",
                        style = MaterialTheme.typography.bodySmall,
                        color = scheme.onSurfaceVariant
                    )
                    Text(
                        text = "Google Material 3 自适应交互与高纯度中性色准设计",
                        style = MaterialTheme.typography.labelMedium,
                        color = scheme.onSurfaceVariant
                    )
                }
            }
        }
    )
}

@Composable
internal fun FluentErrorBanner(
    message: String,
    modifier: Modifier = Modifier
) {
    val scheme = MaterialTheme.colorScheme
    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(M3Radii.MediumShape)
            .background(scheme.errorContainer, M3Radii.MediumShape)
            .border(0.75.dp, scheme.error.copy(alpha = 0.35f), M3Radii.MediumShape)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Icon(
            imageVector = Icons.Rounded.ErrorOutline,
            contentDescription = null,
            tint = scheme.onErrorContainer,
            modifier = Modifier
                .padding(top = 1.dp)
                .size(16.dp)
        )
        Text(
            text = message,
            style = MaterialTheme.typography.bodySmall,
            color = scheme.onErrorContainer,
            maxLines = 4,
            overflow = TextOverflow.Ellipsis
        )
    }
}

private fun formatStorageBytes(bytes: Long): String {
    if (bytes <= 0L) return "0 B"
    if (bytes < 1024L) return "$bytes B"
    val kb = bytes / 1024.0
    if (kb < 1024.0) return String.format(Locale.US, "%.1f KB", kb)
    val mb = kb / 1024.0
    if (mb < 1024.0) return String.format(Locale.US, "%.1f MB", mb)
    return String.format(Locale.US, "%.2f GB", mb / 1024.0)
}
