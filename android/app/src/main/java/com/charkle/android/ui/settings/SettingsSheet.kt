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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.BrightnessAuto
import androidx.compose.material.icons.rounded.CloudDone
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.CloudSync
import androidx.compose.material.icons.rounded.DarkMode
import androidx.compose.material.icons.rounded.DeleteSweep
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.LightMode
import androidx.compose.material.icons.rounded.Palette
import androidx.compose.material.icons.rounded.Storage
import androidx.compose.material.icons.rounded.Sync
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.charkle.android.core.activeLocationSummary
import com.charkle.android.core.enabledBackends
import com.charkle.android.core.formatRelativeCocoaTime
import com.charkle.android.core.hasOnlyUnauthenticatedGoogleBackends
import com.charkle.android.designsystem.CharkleAppearanceMode
import com.charkle.android.designsystem.FluentBrandMark
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentCardDivider
import com.charkle.android.designsystem.FluentDialogShell
import com.charkle.android.designsystem.FluentHairlineDivider
import com.charkle.android.designsystem.FluentNavItemRow
import com.charkle.android.designsystem.FluentProgressBar
import com.charkle.android.designsystem.FluentRadii
import com.charkle.android.designsystem.FluentSectionCard
import com.charkle.android.designsystem.FluentSegmentOption
import com.charkle.android.designsystem.FluentSegmentedControl
import com.charkle.android.designsystem.FluentSettingsRow
import com.charkle.android.designsystem.FluentSubtitleTone
import com.charkle.android.designsystem.FluentToggleSwitch
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import java.util.Locale
import kotlin.math.roundToInt

private const val BYTES_PER_GB = 1024L * 1024L * 1024L
private val CACHE_BUDGET_PRESETS_GB = listOf(1, 2, 4, 8)

private enum class SettingsTab(val id: String, val label: String) {
    General("general", "外观与通用"),
    Sync("sync", "云端同步"),
    Storage("storage", "存储与缓存"),
    About("about", "关于")
}

/**
 * Windows 11 Fluent 2 Settings Hub (`SettingsOverlay.tsx` + `SettingsChrome.tsx` parity):
 * - Tablet / Foldable (`isExpandedWidth`): 2-column Fluent NavigationView (184dp left rail + right pane)
 * - Phone: Clean single-column FluentSectionCard list with MultiBackendSync subpage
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
    var activeTab by remember(initialTab) {
        mutableStateOf(
            SettingsTab.entries.firstOrNull { it.id == initialTab } ?: SettingsTab.General
        )
    }
    var showSyncSubpage by remember(initialTab) { mutableStateOf(initialTab == "sync") }
    var showEvictConfirm by remember { mutableStateOf(false) }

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
        val maxSheetHeight = (LocalConfiguration.current.screenHeightDp.dp * 0.76f)
            .coerceIn(380.dp, 640.dp)

        Column(modifier = Modifier.fillMaxWidth()) {
            // Top bar matching Windows SettingsOverlay header
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    FluentBrandMark(size = 20.dp)
                    Text(
                        text = "设置",
                        style = MaterialTheme.typography.titleMedium,
                        color = c.textPrimary
                    )
                }
                FluentButton(
                    onClick = onDone,
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Sm
                ) {
                    Text("完成", style = MaterialTheme.typography.labelLarge)
                }
            }
            FluentHairlineDivider()

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(maxSheetHeight)
            ) {
                // Left 184dp Fluent navigation rail
                Column(
                    modifier = Modifier
                        .width(184.dp)
                        .fillMaxHeight()
                        .background(c.railSurface)
                        .padding(horizontal = 10.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    FluentNavItemRow(
                        label = SettingsTab.General.label,
                        active = activeTab == SettingsTab.General,
                        vectorIcon = Icons.Rounded.Palette,
                        onClick = { activeTab = SettingsTab.General }
                    )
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

                Box(
                    modifier = Modifier
                        .width(1.dp)
                        .fillMaxHeight()
                        .background(c.strokeDivider)
                )

                // Right scrollable detail pane
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxHeight()
                        .background(c.canvasSurface)
                ) {
                    when (activeTab) {
                        SettingsTab.General -> {
                            Column(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .verticalScroll(rememberScrollState())
                                    .padding(horizontal = 20.dp, vertical = 16.dp),
                                verticalArrangement = Arrangement.spacedBy(16.dp)
                            ) {
                                AppearanceSection(state = state, store = store)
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
                                    .padding(horizontal = 20.dp, vertical = 16.dp),
                                verticalArrangement = Arrangement.spacedBy(16.dp)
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
                                    .padding(horizontal = 20.dp, vertical = 16.dp),
                                verticalArrangement = Arrangement.spacedBy(16.dp)
                            ) {
                                AboutSection(state = state)
                            }
                        }
                    }
                }
            }
        }
    } else {
        BackHandler(enabled = showSyncSubpage) {
            showSyncSubpage = false
        }

        if (showSyncSubpage) {
            MultiBackendSyncContent(
                state = state,
                store = store,
                onBack = { showSyncSubpage = false },
                embedded = false
            )
            return
        }

        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    FluentBrandMark(size = 20.dp)
                    Text(
                        text = "设置与多后端同步",
                        style = MaterialTheme.typography.titleMedium,
                        color = c.textPrimary
                    )
                }
                FluentButton(
                    onClick = onDone,
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Sm
                ) {
                    Text("完成", style = MaterialTheme.typography.labelLarge)
                }
            }

            // 1. Cloud Sync Entry Card
            FluentSectionCard(
                title = "云端同步",
                caption = "与 Mac / Windows / iOS 互通"
            ) {
                val syncSubtitle = when {
                    syncError != null -> "同步出现异常，点按查看详情"
                    awaitingGoogleSignIn -> "Google Drive 待登录，点按完成授权"
                    enabledBackends > 0 && state.syncStatus.pendingOpCount > 0 ->
                        "已启用 $enabledBackends 个后端 / 待同步 ${state.syncStatus.pendingOpCount} 项"
                    enabledBackends > 0 && lastSyncedLabel != null ->
                        "已启用 $enabledBackends 个后端 / 上次同步 $lastSyncedLabel"
                    enabledBackends > 0 ->
                        "已启用 $enabledBackends 个后端 / ${state.syncConfig.activeLocationSummary()}"
                    else ->
                        "点按配置 Google Drive / WebDAV / 本地同步目录"
                }

                FluentSettingsRow(
                    title = "管理多后端同步",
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
                            tint = c.textTertiary,
                            modifier = Modifier.size(18.dp)
                        )
                    }
                )

                FluentCardDivider()

                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Text(
                            text = when {
                                isSyncingNow ->
                                    state.syncStatus.currentDetail ?: "正在执行增量双向同步…"
                                enabledBackends == 0 ->
                                    "尚未启用同步后端，请先添加云盘或本地目录"
                                awaitingGoogleSignIn ->
                                    "尚未登录 Google 账号，点按右侧前往登录"
                                lastSyncedLabel != null ->
                                    state.syncStatus.currentDetail ?: "上次同步：$lastSyncedLabel / 可随时手动同步"
                                else ->
                                    state.syncStatus.currentDetail ?: "立即执行增量双向合并"
                            },
                            style = MaterialTheme.typography.bodySmall,
                            color = c.textSecondary,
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
                                modifier = Modifier.size(15.dp)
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

            // 2. Appearance & Neutral Surface Controls
            AppearanceSection(state = state, store = store)

            // 3. Local Storage & Offline Cache
            StorageSection(
                state = state,
                store = store,
                totalUsedBytes = totalUsedBytes,
                budgetGbRounded = budgetGbRounded,
                usageFraction = usageFraction,
                reclaimableBytes = reclaimableBytes,
                onRequestEvict = { showEvictConfirm = true }
            )

            // 4. About
            AboutSection(state = state)
        }
    }

    if (showEvictConfirm) {
        FluentDialogShell(
            title = "清理非置顶原图缓存？",
            onDismissRequest = { showEvictConfirm = false },
            dismissButton = {
                FluentButton(
                    onClick = { showEvictConfirm = false },
                    variant = FluentButtonVariant.Standard,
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
                color = c.textSecondary
            )
        }
    }
}

@Composable
private fun AppearanceSection(
    state: CharkleUiState,
    store: CharkleAppStore
) {
    val c = LocalCharkleFluentColors.current
    val modeIndex = when (state.appearanceMode) {
        CharkleAppearanceMode.System -> 0
        CharkleAppearanceMode.Light -> 1
        CharkleAppearanceMode.Dark -> 2
    }

    FluentSectionCard(
        title = "外观与色彩中立策略",
        caption = "Fluent 2"
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Text(
                text = "主题模式",
                style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                color = c.textPrimary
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

        FluentCardDivider()

        FluentSettingsRow(
            title = "柔和壁纸工作区底色",
            subtitle = "仅将桌面壁纸以极低饱和度渗入导航壳层，画廊底面始终保持中性色准",
            trailing = {
                FluentToggleSwitch(
                    checked = state.useWallpaperWorkspaceTint,
                    onCheckedChange = { store.setUseWallpaperWorkspaceTint(it) }
                )
            }
        )

        FluentCardDivider()

        FluentSettingsRow(
            title = "控件跟随系统强调色",
            subtitle = "自动校准至 WCAG 4.5:1 对比度，仅作用于按钮、开关与导航指示条",
            trailing = {
                FluentToggleSwitch(
                    checked = state.followSystemAccentOnControls,
                    onCheckedChange = { store.setFollowSystemAccent(it) }
                )
            }
        )

        FluentCardDivider()

        FluentSettingsRow(
            title = "单图预览默认开启原色校对",
            subtitle = "关闭作品主色柔和氛围光晕，以纯中性背景进行色彩校对",
            trailing = {
                FluentToggleSwitch(
                    checked = state.defaultColorProofing,
                    onCheckedChange = { store.setDefaultColorProofing(it) }
                )
            }
        )
    }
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
    val selectedBudgetIdx = CACHE_BUDGET_PRESETS_GB.indexOf(budgetGbRounded).coerceAtLeast(0)

    FluentSectionCard(title = "本地存储与离线缓存") {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "缩略图与原图缓存",
                        style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                        color = c.textPrimary
                    )
                    Text(
                        text = "已缓存原图 ${state.cacheStats.cachedOriginalCount} 项 / 离线置顶 ${state.cacheStats.pinnedAssetCount} 项",
                        style = MaterialTheme.typography.bodySmall,
                        color = c.textSecondary
                    )
                }
                Spacer(Modifier.width(8.dp))
                Text(
                    text = "${formatStorageBytes(totalUsedBytes)} / $budgetGbRounded GB",
                    style = MaterialTheme.typography.labelLarge,
                    color = c.accent
                )
            }

            FluentProgressBar(
                progress = usageFraction,
                color = if (usageFraction > 0.85f) c.warning else c.accent
            )

            Text(
                text = "缩略图 ${formatStorageBytes(state.cacheStats.thumbnailBytes)} / 原图缓存 ${formatStorageBytes(state.cacheStats.originalCacheBytes)} / 置顶保护 ${formatStorageBytes(state.cacheStats.pinnedOfflineBytes)}",
                style = MaterialTheme.typography.labelMedium,
                color = c.textTertiary
            )
        }

        FluentCardDivider()

        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = "离线缓存上限",
                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                    color = c.textPrimary
                )
                Text(
                    text = "超出时自动回收未置顶原图",
                    style = MaterialTheme.typography.labelMedium,
                    color = c.textTertiary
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

        FluentCardDivider()

        FluentSettingsRow(
            title = "清理非置顶原图缓存",
            subtitle = if (reclaimableBytes > 0L) {
                "预计可释放约 ${formatStorageBytes(reclaimableBytes)}，置顶素材与云端原图不受影响"
            } else {
                "当前无可回收的非置顶原图缓存"
            },
            icon = Icons.Rounded.DeleteSweep,
            iconTint = c.accent,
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
}

@Composable
private fun AboutSection(state: CharkleUiState) {
    val c = LocalCharkleFluentColors.current
    FluentSectionCard(title = "关于 Charkle Android") {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            FluentBrandMark(size = 28.dp)
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = "Charkle for Android",
                    style = MaterialTheme.typography.titleSmall,
                    color = c.textPrimary
                )
                Text(
                    text = "核心引擎 v${state.engineVersion} / 桌面端无损双向同步协议",
                    style = MaterialTheme.typography.bodySmall,
                    color = c.textSecondary
                )
                Text(
                    text = "采用 Windows 11 Fluent 2 色彩中立设计语言",
                    style = MaterialTheme.typography.labelMedium,
                    color = c.textTertiary
                )
            }
        }
    }
}

@Composable
internal fun FluentErrorBanner(
    message: String,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(FluentRadii.ControlShape)
            .background(c.dangerSoft, FluentRadii.ControlShape)
            .border(1.dp, c.danger.copy(alpha = 0.32f), FluentRadii.ControlShape)
            .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalAlignment = Alignment.Top,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Icon(
            imageVector = Icons.Rounded.ErrorOutline,
            contentDescription = null,
            tint = c.danger,
            modifier = Modifier
                .padding(top = 1.dp)
                .size(16.dp)
        )
        Text(
            text = message,
            style = MaterialTheme.typography.bodySmall,
            color = c.danger,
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
