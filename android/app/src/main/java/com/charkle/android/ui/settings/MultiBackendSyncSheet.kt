package com.charkle.android.ui.settings

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.browser.customtabs.CustomTabsClient
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.Login
import androidx.compose.material.icons.automirrored.rounded.Logout
import androidx.compose.material.icons.automirrored.rounded.MenuBook
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.AccountCircle
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.CheckCircleOutline
import androidx.compose.material.icons.rounded.CloudDone
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.Code
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.HowToReg
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Key
import androidx.compose.material.icons.rounded.Sync
import androidx.compose.material.icons.rounded.Verified
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import com.charkle.android.core.DriveAccountInfoDto
import com.charkle.android.core.SyncBackendProfileDto
import com.charkle.android.core.activeLocationSummary
import com.charkle.android.core.enabledBackends
import com.charkle.android.core.formatRelativeCocoaTime
import com.charkle.android.core.hasOnlyUnauthenticatedGoogleBackends
import com.charkle.android.core.isGoogleDriveBackendMode
import com.charkle.android.core.resolvedBackends
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentCardDivider
import com.charkle.android.designsystem.FluentDialogShell
import com.charkle.android.designsystem.FluentIconButton
import com.charkle.android.designsystem.FluentProgressBar
import com.charkle.android.designsystem.FluentRadii
import com.charkle.android.designsystem.FluentSectionCard
import com.charkle.android.designsystem.FluentSegmentOption
import com.charkle.android.designsystem.FluentSegmentedControl
import com.charkle.android.designsystem.FluentSettingsRow
import com.charkle.android.designsystem.FluentSpinner
import com.charkle.android.designsystem.FluentTextField
import com.charkle.android.designsystem.FluentToggleSwitch
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.fluentControlElevation
import com.charkle.android.store.AppToastTone
import com.charkle.android.store.CharkleAppStore
import com.charkle.android.store.CharkleUiState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.net.URI
import java.util.Locale
import java.util.UUID

private const val GOOGLE_CLOUD_OAUTH_TUTORIAL_URL =
    "https://github.com/mizorewww/gdirect/blob/main/docs/configuration/google-cloud.md"

private val SYNC_INTERVAL_PRESETS = listOf(
    0 to "手动",
    15 to "15分",
    30 to "30分",
    60 to "1小时"
)

/**
 * Full Multi-Backend Cloud Sync Hub (Windows 11 Fluent 2 Style):
 * - Simultaneous Google Drive (browser OAuth + Shared Folder), WebDAV, and Local/Syncthing backends
 * - Live progress, per-backend connection testing with inline results, and background scheduling
 */
@Composable
fun MultiBackendSyncContent(
    state: CharkleUiState,
    store: CharkleAppStore,
    onBack: () -> Unit,
    embedded: Boolean = false
) {
    val context = LocalContext.current
    val c = LocalCharkleFluentColors.current

    var editingProfile by remember { mutableStateOf<SyncBackendProfileDto?>(null) }
    var isCreatingNew by remember { mutableStateOf(false) }
    var showGoogleOAuthSetupDialog by remember { mutableStateOf(false) }
    var oauthModalAutoSignIn by remember { mutableStateOf(true) }
    var oauthModalForceAccountPicker by remember { mutableStateOf(false) }
    var showGoogleSignOutConfirm by remember { mutableStateOf(false) }

    fun launchGoogleSignIn(forceAccountPicker: Boolean) {
        store.beginGoogleOAuthFlow(forceAccountPicker = forceAccountPicker) { authUrl ->
            launchSafeCustomTab(context, authUrl)
        }
    }

    fun triggerGoogleSignIn(forceAccountPicker: Boolean = false) {
        if (state.hasGoogleOAuthClient) {
            launchGoogleSignIn(forceAccountPicker = forceAccountPicker)
        } else {
            oauthModalAutoSignIn = true
            oauthModalForceAccountPicker = forceAccountPicker
            showGoogleOAuthSetupDialog = true
        }
    }

    val jsonImporter = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) {
            val shouldAutoSignIn = oauthModalAutoSignIn
            val forcePicker = oauthModalForceAccountPicker
            store.importGoogleOAuthClientJson(uri) {
                showGoogleOAuthSetupDialog = false
                if (shouldAutoSignIn) {
                    launchGoogleSignIn(forceAccountPicker = forcePicker)
                }
            }
        }
    }

    val backends = remember(state.syncConfig) { state.syncConfig.resolvedBackends() }
    val enabledBackends = remember(state.syncConfig) { state.syncConfig.enabledBackends() }
    val enabledCount = enabledBackends.size
    val primaryGoogleBackend = remember(backends) {
        backends.firstOrNull { isGoogleDriveBackendMode(it.mode) && it.isPrimary }
            ?: backends.firstOrNull { isGoogleDriveBackendMode(it.mode) }
    }
    val hasGoogleBackend = primaryGoogleBackend != null

    val currentGoogleRootFolder = primaryGoogleBackend?.rootFolderName ?: state.syncConfig.rootFolderName
    val currentGoogleSharedFolder = primaryGoogleBackend?.sharedFolderUrlOrId ?: state.syncConfig.sharedFolderUrlOrId

    val googleAccount = remember(state.syncStatus) {
        state.syncStatus.signedInGoogleAccount()
    }
    val awaitingGoogleSignIn = remember(state.syncConfig, state.syncStatus) {
        state.syncConfig.hasOnlyUnauthenticatedGoogleBackends(state.syncStatus)
    }
    val isSyncingNow = state.isSyncing || state.syncStatus.isSyncing
    val lastSyncedLabel = remember(state.syncStatus.lastSyncedAt) {
        formatRelativeCocoaTime(state.syncStatus.lastSyncedAt)
    }
    val activeLocationSummary = remember(state.syncConfig) {
        state.syncConfig.activeLocationSummary()
    }

    val topLevelError = state.syncStatus.lastError

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .then(if (!embedded) Modifier.statusBarsPadding().navigationBarsPadding() else Modifier)
            .verticalScroll(rememberScrollState())
            .padding(horizontal = if (embedded) 24.dp else 16.dp)
            .padding(top = if (embedded) 20.dp else 8.dp, bottom = 32.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            if (!embedded) {
                FluentIconButton(
                    icon = Icons.AutoMirrored.Rounded.ArrowBack,
                    contentDescription = "返回设置",
                    onClick = onBack,
                    variant = FluentButtonVariant.Subtle
                )
            }
            Text(
                text = "多后端双向同步",
                style = MaterialTheme.typography.titleMedium,
                color = c.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            FluentButton(
                onClick = {
                    if (awaitingGoogleSignIn) {
                        triggerGoogleSignIn(forceAccountPicker = false)
                    } else {
                        store.syncNow()
                    }
                },
                enabled = !isSyncingNow && enabledCount > 0,
                variant = FluentButtonVariant.Accent,
                size = FluentButtonSize.Sm
            ) {
                if (isSyncingNow) {
                    FluentSpinner(size = 14.dp, strokeWidth = 2.dp, color = c.accentText)
                } else {
                    Icon(Icons.Rounded.Sync, contentDescription = null, modifier = Modifier.size(15.dp))
                }
                Text(
                    text = when {
                        isSyncingNow -> "同步中"
                        awaitingGoogleSignIn -> "登录并同步"
                        else -> "立即同步"
                    },
                    style = MaterialTheme.typography.labelLarge
                )
            }
        }

        // 1. Live Sync Status Card
        FluentSectionCard(title = "连接状态") {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Icon(
                        imageVector = when {
                            isSyncingNow -> Icons.Rounded.Sync
                            !topLevelError.isNullOrBlank() -> Icons.Rounded.ErrorOutline
                            enabledCount > 0 && !awaitingGoogleSignIn -> Icons.Rounded.CloudDone
                            else -> Icons.Rounded.CloudOff
                        },
                        contentDescription = null,
                        tint = when {
                            isSyncingNow -> c.accent
                            !topLevelError.isNullOrBlank() -> c.danger
                            enabledCount > 0 && !awaitingGoogleSignIn -> c.success
                            else -> c.warning
                        },
                        modifier = Modifier.size(20.dp)
                    )
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = when {
                                isSyncingNow -> {
                                    val pct = state.syncStatus.progressFraction?.let { " ${(it * 100).toInt()}%" }.orEmpty()
                                    "正在双向同步$pct"
                                }
                                !topLevelError.isNullOrBlank() -> "同步出现异常"
                                enabledCount == 0 -> "纯本地离线运行"
                                awaitingGoogleSignIn -> "等待登录 Google 账号"
                                state.syncStatus.pendingOpCount > 0 ->
                                    "已启用 $enabledCount 个同步后端 / 待同步 ${state.syncStatus.pendingOpCount} 项"
                                lastSyncedLabel != null ->
                                    "已启用 $enabledCount 个同步后端 / 已同步"
                                else ->
                                    "已启用 $enabledCount 个同步后端 / 已就绪"
                            },
                            style = MaterialTheme.typography.titleSmall,
                            color = c.textPrimary
                        )
                        Text(
                            text = when {
                                isSyncingNow ->
                                    state.syncStatus.currentDetail ?: "正在与 $activeLocationSummary 同步…"
                                enabledCount == 0 ->
                                    "与 Mac / Windows / iOS 共用同一套 /.charkle/ 无损双向同步协议"
                                awaitingGoogleSignIn ->
                                    "完成下方 Google Drive 登录即可自动开启云端双向同步"
                                !state.syncStatus.currentDetail.isNullOrBlank() ->
                                    state.syncStatus.currentDetail
                                lastSyncedLabel != null ->
                                    "上次同步：$lastSyncedLabel / 目标：$activeLocationSummary"
                                else ->
                                    "目标：$activeLocationSummary / 与 Mac / Windows / iOS 共用 /.charkle/ 协议"
                            },
                            style = MaterialTheme.typography.bodySmall,
                            color = c.textSecondary
                        )
                    }
                }

                if (!topLevelError.isNullOrBlank()) {
                    FluentErrorBanner(message = topLevelError)
                }

                if (isSyncingNow) {
                    FluentProgressBar(
                        progress = (state.syncStatus.progressFraction ?: 0.45).toFloat()
                    )
                }
            }
        }

        // 2. Simultaneous Backends List
        FluentSectionCard(
            title = "已配置的同步后端",
            caption = "支持同时启用多个"
        ) {
            if (backends.isEmpty()) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 14.dp)
                ) {
                    Text(
                        text = "尚未添加同步后端，可点按下方添加 Google Drive、WebDAV 或本地同步目录。",
                        style = MaterialTheme.typography.bodySmall,
                        color = c.textSecondary
                    )
                }
            } else {
                backends.forEachIndexed { idx, profile ->
                    val backendStatus = state.syncStatus.backendStatuses.firstOrNull {
                        it.backendId.equals(profile.id, ignoreCase = true)
                    }
                    val backendErr = backendStatus?.lastError?.takeIf { it.isNotBlank() }
                    val backendAcc = backendStatus?.account
                        ?: if (isGoogleDriveBackendMode(profile.mode)) googleAccount else null
                    val backendSyncing = backendStatus?.isSyncing == true
                    val backendLastSynced = formatRelativeCocoaTime(backendStatus?.lastSyncedAt)

                    if (idx > 0) {
                        FluentCardDivider()
                    }

                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable(role = Role.Button) {
                                isCreatingNew = false
                                editingProfile = profile
                            }
                            .padding(horizontal = 14.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        Icon(
                            imageVector = when (profile.mode) {
                                "webDAV" -> Icons.Rounded.Dns
                                "localOnly" -> Icons.Rounded.Folder
                                else -> Icons.Rounded.CloudDone
                            },
                            contentDescription = null,
                            tint = when {
                                backendErr != null -> c.danger
                                profile.isEnabled && (!isGoogleDriveBackendMode(profile.mode) || backendAcc != null) -> c.accent
                                else -> c.textTertiary
                            },
                            modifier = Modifier.size(19.dp)
                        )
                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(2.dp)
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                Text(
                                    text = profile.name.ifBlank { backendModeLabel(profile.mode) },
                                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                                    color = c.textPrimary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.weight(1f, fill = false)
                                )
                                if (profile.isPrimary) {
                                    Text(
                                        text = "主后端",
                                        style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.Medium),
                                        color = c.accent,
                                        modifier = Modifier
                                            .clip(CircleShape)
                                            .background(c.accentSoft, CircleShape)
                                            .padding(horizontal = 6.dp, vertical = 1.dp)
                                    )
                                }
                            }
                            Text(
                                text = when (profile.mode) {
                                    "webDAV" -> profile.webdavServerUrl.ifBlank { "点按填写 WebDAV 地址" }
                                    "localOnly" -> profile.localLibraryPath.ifBlank { "点按填写本地或 Syncthing 目录" }
                                    else -> if (profile.sharedFolderUrlOrId.isNotBlank()) {
                                        "共享目录协作"
                                    } else {
                                        "根目录：${profile.rootFolderName}"
                                    }
                                },
                                style = MaterialTheme.typography.bodySmall,
                                color = c.textSecondary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                            when {
                                backendErr != null -> {
                                    Text(
                                        text = backendErr,
                                        style = MaterialTheme.typography.labelMedium,
                                        color = c.danger,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                                backendSyncing -> {
                                    Text(
                                        text = backendStatus.currentDetail ?: "正在同步…",
                                        style = MaterialTheme.typography.labelMedium,
                                        color = c.accent,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                                !profile.isEnabled -> {
                                    Text(
                                        text = "已暂停同步",
                                        style = MaterialTheme.typography.labelMedium,
                                        color = c.textTertiary,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                                backendAcc != null && (backendAcc.email.isNotBlank() || backendAcc.displayName.isNotBlank()) -> {
                                    val syncedSuffix = backendLastSynced?.let { " / 上次同步 $it" }.orEmpty()
                                    Text(
                                        text = "已连接：${backendAcc.email.ifBlank { backendAcc.displayName }}$syncedSuffix",
                                        style = MaterialTheme.typography.labelMedium,
                                        color = c.success,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                                isGoogleDriveBackendMode(profile.mode) -> {
                                    Text(
                                        text = "未登录 Google 账号",
                                        style = MaterialTheme.typography.labelMedium,
                                        color = c.warning,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                                backendLastSynced != null -> {
                                    Text(
                                        text = "上次同步：$backendLastSynced",
                                        style = MaterialTheme.typography.labelMedium,
                                        color = c.success,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                            }
                        }
                        FluentToggleSwitch(
                            checked = profile.isEnabled,
                            onCheckedChange = { enabled ->
                                store.upsertSyncBackend(profile.copy(isEnabled = enabled))
                            }
                        )
                    }
                }
            }
        }

        // Fluent 3-column add-backend tiles
        AddBackendFluentRow(
            onAddGoogleDrive = {
                isCreatingNew = true
                editingProfile = SyncBackendProfileDto(
                    id = UUID.randomUUID().toString().uppercase(),
                    name = "Google Drive",
                    mode = "directAPIWithGDirect",
                    isEnabled = true,
                    isPrimary = backends.isEmpty()
                )
            },
            onAddWebDav = {
                isCreatingNew = true
                editingProfile = SyncBackendProfileDto(
                    id = UUID.randomUUID().toString().uppercase(),
                    name = "WebDAV 云盘",
                    mode = "webDAV",
                    isEnabled = true,
                    isPrimary = backends.isEmpty()
                )
            },
            onAddLocal = {
                isCreatingNew = true
                editingProfile = SyncBackendProfileDto(
                    id = UUID.randomUUID().toString().uppercase(),
                    name = "本地同步目录",
                    mode = "localOnly",
                    isEnabled = true,
                    isPrimary = backends.isEmpty()
                )
            }
        )

        // 3. Google Drive Account & Shared Collaboration (Windows Fluent 2 1:1 parity)
        if (hasGoogleBackend || googleAccount != null) {
            GoogleDriveAccountSection(
                googleAccount = googleAccount,
                hasGoogleOAuthClient = state.hasGoogleOAuthClient,
                hasGoogleOAuthClientSecret = state.hasGoogleOAuthClientSecret,
                googleOAuthClientIdHint = state.googleOAuthClientIdHint,
                isSigningInGoogle = state.isSigningInGoogle,
                googleOAuthStatusMessage = state.googleOAuthStatusMessage,
                activeGoogleAuthUrl = state.activeGoogleAuthUrl,
                googleOAuthAwaitingFallback = state.googleOAuthAwaitingFallback,
                currentRootFolder = currentGoogleRootFolder,
                currentSharedFolder = currentGoogleSharedFolder,
                onOpenCredentialsModal = { autoSignIn ->
                    oauthModalAutoSignIn = autoSignIn
                    oauthModalForceAccountPicker = false
                    showGoogleOAuthSetupDialog = true
                },
                onTriggerSignIn = { forcePicker ->
                    triggerGoogleSignIn(forceAccountPicker = forcePicker)
                },
                onOpenInSystemBrowser = { authUrl ->
                    val err = launchExternalBrowser(context, authUrl)
                    if (err != null) {
                        store.showToast(err, tone = AppToastTone.Error)
                    }
                },
                onSubmitManualCallback = { rawInput, onCleared ->
                    store.submitManualGoogleOAuthCallback(rawInput, onSubmitted = onCleared)
                },
                onCancelSignIn = { store.cancelGoogleOAuthFlow() },
                onRequestSignOut = { showGoogleSignOutConfirm = true },
                onSaveRootFolder = { nextRoot ->
                    store.updatePrimaryGoogleDriveSettings(rootFolderName = nextRoot)
                }
            )
        }

        if (hasGoogleBackend) {
            GoogleSharedCollaborationSection(
                currentSharedFolder = currentGoogleSharedFolder,
                onSaveSharedFolder = { nextShared ->
                    store.updatePrimaryGoogleDriveSettings(sharedFolderUrlOrId = nextShared)
                }
            )
        }

        // 4. Background Sync & Bandwidth Options
        FluentSectionCard(title = "后台自动同步与流量策略") {
            val currentSec = state.syncConfig.autoSyncIntervalSeconds
            val matchedIndex = SYNC_INTERVAL_PRESETS.indexOfFirst { (mins, _) -> mins * 60 == currentSec }

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Text(
                    text = "后台增量同步周期",
                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                    color = c.textPrimary
                )
                FluentSegmentedControl(
                    options = SYNC_INTERVAL_PRESETS.map { (_, label) -> FluentSegmentOption(label) },
                    selectedIndex = matchedIndex,
                    onSelect = { idx ->
                        val mins = SYNC_INTERVAL_PRESETS.getOrNull(idx)?.first ?: 0
                        store.updateBackgroundSyncIntervalMinutes(mins.toLong())
                    },
                    modifier = Modifier.fillMaxWidth()
                )
                if (matchedIndex < 0 && currentSec > 0) {
                    val currentMin = (currentSec / 60).coerceAtLeast(1)
                    Text(
                        text = "当前来自跨端同步配置（每 $currentMin 分钟）；Android 后台定时任务最小间隔为 15 分钟，可在上方重选。",
                        style = MaterialTheme.typography.labelMedium,
                        color = c.textTertiary
                    )
                }
            }

            FluentCardDivider()

            FluentSettingsRow(
                title = "优先同步缩略图",
                subtitle = "新设备几秒内先浏览全库，原图按需加载",
                trailing = {
                    FluentToggleSwitch(
                        checked = state.syncConfig.syncThumbnails,
                        onCheckedChange = { store.updateSyncFlags(syncThumbnails = it) }
                    )
                }
            )

            FluentCardDivider()

            FluentSettingsRow(
                title = "同步视觉特征向量",
                subtitle = "跨设备共享以图搜图与相似推荐索引",
                trailing = {
                    FluentToggleSwitch(
                        checked = state.syncConfig.syncEmbeddings,
                        onCheckedChange = { store.updateSyncFlags(syncEmbeddings = it) }
                    )
                }
            )
        }
    }

    // Backend Editor Dialog
    editingProfile?.let { initial ->
        BackendEditorDialog(
            initial = initial,
            isNew = isCreatingNew,
            store = store,
            onDismiss = { editingProfile = null },
            onSaved = { updated ->
                val createdNewGoogle = isCreatingNew &&
                    (updated.mode == "directAPIWithGDirect" || updated.mode == "gdirectMount")
                editingProfile = null
                if (createdNewGoogle && googleAccount == null && !state.hasGoogleOAuthClient) {
                    oauthModalAutoSignIn = true
                    oauthModalForceAccountPicker = false
                    showGoogleOAuthSetupDialog = true
                }
            },
            onDelete = {
                store.removeSyncBackend(initial.id)
                editingProfile = null
            }
        )
    }

    if (showGoogleOAuthSetupDialog) {
        GoogleOAuthSetupDialog(
            autoSignInAfterSave = oauthModalAutoSignIn,
            hasExistingClient = state.hasGoogleOAuthClient,
            hasExistingClientSecret = state.hasGoogleOAuthClientSecret,
            existingClientIdHint = state.googleOAuthClientIdHint,
            busy = state.isSigningInGoogle,
            onDismiss = { showGoogleOAuthSetupDialog = false },
            onOpenTutorial = {
                val err = launchSafeCustomTab(context, GOOGLE_CLOUD_OAUTH_TUTORIAL_URL)
                if (err != null) {
                    store.showToast(err)
                }
            },
            onImportJson = {
                jsonImporter.launch(arrayOf("application/json", "text/plain", "*/*"))
            },
            onSaveManual = { clientId, clientSecret ->
                val shouldAutoSignIn = oauthModalAutoSignIn
                val forcePicker = oauthModalForceAccountPicker
                store.saveGoogleOAuthClient(
                    clientId = clientId,
                    clientSecret = clientSecret
                ) {
                    showGoogleOAuthSetupDialog = false
                    if (shouldAutoSignIn) {
                        launchGoogleSignIn(forceAccountPicker = forcePicker)
                    }
                }
            }
        )
    }

    if (showGoogleSignOutConfirm) {
        FluentDialogShell(
            title = "退出 Google 账号？",
            onDismissRequest = { showGoogleSignOutConfirm = false },
            dismissButton = {
                FluentButton(
                    onClick = { showGoogleSignOutConfirm = false },
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Sm
                ) {
                    Text("取消", style = MaterialTheme.typography.labelLarge)
                }
            },
            confirmButton = {
                FluentButton(
                    onClick = {
                        showGoogleSignOutConfirm = false
                        store.signOutGoogle()
                    },
                    variant = FluentButtonVariant.Danger,
                    size = FluentButtonSize.Sm
                ) {
                    Text("退出账号", style = MaterialTheme.typography.labelLarge)
                }
            }
        ) {
            Text(
                text = "退出后将暂停 Google Drive 云端同步，本地已缓存素材不会被删除。",
                style = MaterialTheme.typography.bodyMedium,
                color = c.textSecondary
            )
        }
    }
}

@Composable
private fun GoogleDriveAccountSection(
    googleAccount: DriveAccountInfoDto?,
    hasGoogleOAuthClient: Boolean,
    hasGoogleOAuthClientSecret: Boolean,
    googleOAuthClientIdHint: String?,
    isSigningInGoogle: Boolean,
    googleOAuthStatusMessage: String?,
    activeGoogleAuthUrl: String?,
    googleOAuthAwaitingFallback: Boolean,
    currentRootFolder: String,
    currentSharedFolder: String,
    onOpenCredentialsModal: (autoSignIn: Boolean) -> Unit,
    onTriggerSignIn: (forceAccountPicker: Boolean) -> Unit,
    onOpenInSystemBrowser: (String) -> Unit,
    onSubmitManualCallback: (rawInput: String, onCleared: () -> Unit) -> Unit,
    onCancelSignIn: () -> Unit,
    onRequestSignOut: () -> Unit,
    onSaveRootFolder: (String) -> Unit
) {
    val c = LocalCharkleFluentColors.current
    var rootFolderDraft by remember(currentRootFolder) { mutableStateOf(currentRootFolder) }
    var manualFallbackExpanded by remember(isSigningInGoogle) { mutableStateOf(false) }
    var showManualPasteField by remember(isSigningInGoogle) { mutableStateOf(false) }
    var manualCallbackDraft by remember(isSigningInGoogle) { mutableStateOf("") }
    val resolvedSharedId = remember(currentSharedFolder) { resolveGoogleSharedFolderId(currentSharedFolder) }
    val normalizedCurrentRoot = currentRootFolder.trim().ifBlank { "Charkle" }
    val normalizedDraftRoot = rootFolderDraft.trim().ifBlank { "Charkle" }
    val isRootDirty = normalizedDraftRoot != normalizedCurrentRoot

    FluentSectionCard(title = "Google Drive 账号") {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(38.dp)
                        .clip(CircleShape)
                        .background(c.subtleSurface, CircleShape)
                ) {
                    Icon(
                        imageVector = if (googleAccount != null) Icons.Rounded.HowToReg else Icons.Rounded.AccountCircle,
                        contentDescription = null,
                        tint = if (googleAccount != null) c.success else c.textSecondary,
                        modifier = Modifier.size(21.dp)
                    )
                }

                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Text(
                            text = googleAccount?.displayName?.ifBlank { googleAccount.email }
                                ?: "未登录 Google 账号",
                            style = MaterialTheme.typography.titleSmall,
                            color = c.textPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false)
                        )
                        if (googleAccount != null) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp),
                                modifier = Modifier
                                    .clip(CircleShape)
                                    .background(c.success.copy(alpha = 0.14f), CircleShape)
                                    .padding(horizontal = 7.dp, vertical = 2.dp)
                            ) {
                                Box(
                                    modifier = Modifier
                                        .size(6.dp)
                                        .clip(CircleShape)
                                        .background(c.success)
                                )
                                Text(
                                    text = "已直连",
                                    style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.Medium),
                                    color = c.success,
                                    maxLines = 1
                                )
                            }
                        }
                    }

                    val subtitleText = when {
                        googleAccount != null && googleAccount.displayName.isNotBlank() -> googleAccount.email
                        googleAccount != null -> "Google Drive 云端直连"
                        !hasGoogleOAuthClient -> "首次登录需配置一次 Google 桌面端凭据，完成后自动开启直连同步"
                        !hasGoogleOAuthClientSecret -> {
                            val idPart = googleOAuthClientIdHint?.let { "（$it）" }.orEmpty()
                            "已保存 Client ID$idPart，使用桌面端凭据建议补充 Client Secret 或重新导入 client_secret.json"
                        }
                        else -> {
                            val idPart = googleOAuthClientIdHint?.let { "（$it）" }.orEmpty()
                            "已就绪桌面端凭据$idPart，登录 Google 账号后素材与情绪板将自动直连同步"
                        }
                    }
                    Text(
                        text = subtitleText,
                        style = MaterialTheme.typography.bodySmall,
                        color = if (googleAccount == null && hasGoogleOAuthClient && !hasGoogleOAuthClientSecret) {
                            c.warning
                        } else {
                            c.textSecondary
                        },
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }

            // Action buttons (aligned with Windows: 切换账号 / 退出 when signed in; 管理凭据… / 使用 Google 登录 or 配置凭据并登录 when signed out)
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (googleAccount != null) {
                    FluentButton(
                        enabled = !isSigningInGoogle,
                        onClick = { onTriggerSignIn(true) },
                        variant = FluentButtonVariant.Standard,
                        size = FluentButtonSize.Sm,
                        modifier = Modifier.weight(1f)
                    ) {
                        Text("切换账号", style = MaterialTheme.typography.labelLarge, maxLines = 1)
                    }
                    FluentButton(
                        enabled = !isSigningInGoogle,
                        onClick = { onOpenCredentialsModal(false) },
                        variant = FluentButtonVariant.Standard,
                        size = FluentButtonSize.Sm
                    ) {
                        Text("管理凭据…", style = MaterialTheme.typography.labelLarge, maxLines = 1)
                    }
                    FluentButton(
                        enabled = !isSigningInGoogle,
                        onClick = onRequestSignOut,
                        variant = FluentButtonVariant.Danger,
                        size = FluentButtonSize.Sm
                    ) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Rounded.Logout,
                            contentDescription = null,
                            modifier = Modifier.size(14.dp)
                        )
                        Text("退出", style = MaterialTheme.typography.labelLarge, maxLines = 1)
                    }
                } else {
                    if (hasGoogleOAuthClient) {
                        FluentButton(
                            enabled = !isSigningInGoogle,
                            onClick = { onOpenCredentialsModal(false) },
                            variant = FluentButtonVariant.Standard,
                            size = FluentButtonSize.Sm
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Key,
                                contentDescription = null,
                                modifier = Modifier.size(14.dp)
                            )
                            Text("管理凭据…", style = MaterialTheme.typography.labelLarge, maxLines = 1)
                        }
                    }
                    FluentButton(
                        enabled = !isSigningInGoogle,
                        onClick = {
                            if (hasGoogleOAuthClient) {
                                onTriggerSignIn(false)
                            } else {
                                onOpenCredentialsModal(true)
                            }
                        },
                        variant = FluentButtonVariant.Accent,
                        size = FluentButtonSize.Sm,
                        modifier = Modifier.weight(1f)
                    ) {
                        if (isSigningInGoogle) {
                            FluentSpinner(size = 14.dp, strokeWidth = 2.dp, color = c.accentText)
                            Text("等待授权…", style = MaterialTheme.typography.labelLarge, maxLines = 1)
                        } else {
                            Icon(
                                imageVector = if (hasGoogleOAuthClient) Icons.AutoMirrored.Rounded.Login else Icons.Rounded.Key,
                                contentDescription = null,
                                modifier = Modifier.size(15.dp)
                            )
                            Text(
                                text = if (hasGoogleOAuthClient) "使用 Google 登录" else "配置凭据并登录",
                                style = MaterialTheme.typography.labelLarge,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }

            if (isSigningInGoogle) {
                val showRecoveryPanel =
                    !activeGoogleAuthUrl.isNullOrBlank() && (googleOAuthAwaitingFallback || manualFallbackExpanded)
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(FluentRadii.ControlShape)
                        .background(c.accentSoft, FluentRadii.ControlShape)
                        .border(1.dp, c.accentRing, FluentRadii.ControlShape)
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        FluentSpinner(size = 14.dp, strokeWidth = 2.dp)
                        Text(
                            text = googleOAuthStatusMessage
                                ?: "正在等待浏览器完成 Google 授权，授权后将自动返回 Charkle…",
                            style = MaterialTheme.typography.bodySmall,
                            color = c.textPrimary,
                            modifier = Modifier.weight(1f)
                        )
                        if (!activeGoogleAuthUrl.isNullOrBlank() && !showRecoveryPanel) {
                            FluentButton(
                                onClick = { manualFallbackExpanded = true },
                                variant = FluentButtonVariant.Subtle,
                                size = FluentButtonSize.Xs
                            ) {
                                Text("未跳回？", style = MaterialTheme.typography.labelMedium)
                            }
                        }
                        FluentButton(
                            onClick = onCancelSignIn,
                            variant = FluentButtonVariant.Standard,
                            size = FluentButtonSize.Xs
                        ) {
                            Text("取消", style = MaterialTheme.typography.labelMedium)
                        }
                    }

                    if (showRecoveryPanel) {
                        val authUrl = activeGoogleAuthUrl.orEmpty()
                        Text(
                            text = "若代理/VPN 拦截了本机 127.0.0.1 回调或浏览器停在加载页，可改用系统浏览器登录，或直接粘贴浏览器跳转后的地址栏链接完成授权。",
                            style = MaterialTheme.typography.labelMedium,
                            color = c.textSecondary
                        )
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            FluentButton(
                                onClick = { onOpenInSystemBrowser(authUrl) },
                                variant = FluentButtonVariant.Standard,
                                size = FluentButtonSize.Xs,
                                modifier = Modifier.weight(1f)
                            ) {
                                Icon(
                                    imageVector = Icons.AutoMirrored.Rounded.OpenInNew,
                                    contentDescription = null,
                                    modifier = Modifier.size(13.dp)
                                )
                                Text(
                                    text = "系统浏览器打开",
                                    style = MaterialTheme.typography.labelMedium,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            FluentButton(
                                onClick = { showManualPasteField = !showManualPasteField },
                                variant = if (showManualPasteField) FluentButtonVariant.Accent else FluentButtonVariant.Standard,
                                size = FluentButtonSize.Xs,
                                modifier = Modifier.weight(1f)
                            ) {
                                Text(
                                    text = if (showManualPasteField) "收起手动粘贴" else "粘贴回调链接",
                                    style = MaterialTheme.typography.labelMedium,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                        }

                        if (showManualPasteField) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                FluentTextField(
                                    value = manualCallbackDraft,
                                    onValueChange = { manualCallbackDraft = it },
                                    placeholder = "粘贴 http://127.0.0.1:…/oauth2callback?code=…",
                                    singleLine = true,
                                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                                    keyboardActions = KeyboardActions(
                                        onDone = {
                                            if (manualCallbackDraft.trim().isNotEmpty()) {
                                                onSubmitManualCallback(manualCallbackDraft) {
                                                    manualCallbackDraft = ""
                                                    showManualPasteField = false
                                                }
                                            }
                                        }
                                    ),
                                    modifier = Modifier.weight(1f)
                                )
                                FluentButton(
                                    enabled = manualCallbackDraft.trim().isNotEmpty(),
                                    onClick = {
                                        onSubmitManualCallback(manualCallbackDraft) {
                                            manualCallbackDraft = ""
                                            showManualPasteField = false
                                        }
                                    },
                                    variant = FluentButtonVariant.Accent,
                                    size = FluentButtonSize.Sm
                                ) {
                                    Text("提交", style = MaterialTheme.typography.labelMedium)
                                }
                            }
                        }
                    }
                }
            }

            // Storage Quota Bar (matching Windows Screenshot 1: "Google Drive 云端空间  7.0 GB / 5.0 TB")
            val usedBytes = googleAccount?.storageUsedBytes
            val limitBytes = googleAccount?.storageLimitBytes
            if (usedBytes != null && limitBytes != null && limitBytes > 0L) {
                val fraction = (usedBytes.toDouble() / limitBytes.toDouble()).toFloat().coerceIn(0f, 1f)
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = "Google Drive 云端空间",
                            style = MaterialTheme.typography.bodySmall,
                            color = c.textSecondary
                        )
                        Text(
                            text = "${formatDriveQuotaBytes(usedBytes)} / ${formatDriveQuotaBytes(limitBytes)}",
                            style = MaterialTheme.typography.labelMedium,
                            color = c.textSecondary
                        )
                    }
                    FluentProgressBar(progress = fraction)
                }
            }
        }

        FluentCardDivider()

        // Cloud Save Path Row (matching Windows Screenshot 1: "云端保存路径")
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = "云端保存路径",
                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                    color = c.textPrimary
                )
                Text(
                    text = if (resolvedSharedId != null) {
                        "当前已绑定下方共享协作目录，清除后将恢复使用此路径"
                    } else {
                        "支持单级目录（Charkle）或多级路径（Design/Charkle）"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = c.textSecondary
                )
            }
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                FluentTextField(
                    value = rootFolderDraft,
                    onValueChange = { rootFolderDraft = it },
                    placeholder = "Charkle",
                    enabled = resolvedSharedId == null,
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions(
                        onDone = {
                            if (isRootDirty && resolvedSharedId == null) {
                                onSaveRootFolder(normalizedDraftRoot)
                            }
                        }
                    ),
                    modifier = Modifier.weight(1f)
                )
                if (isRootDirty && resolvedSharedId == null) {
                    FluentButton(
                        onClick = { onSaveRootFolder(normalizedDraftRoot) },
                        variant = FluentButtonVariant.Accent,
                        size = FluentButtonSize.Sm
                    ) {
                        Text("保存", style = MaterialTheme.typography.labelLarge)
                    }
                }
            }
        }
    }
}

@Composable
private fun GoogleSharedCollaborationSection(
    currentSharedFolder: String,
    onSaveSharedFolder: (String) -> Unit
) {
    val c = LocalCharkleFluentColors.current
    var sharedDraft by remember(currentSharedFolder) { mutableStateOf(currentSharedFolder) }
    val trimmedDraft = sharedDraft.trim()
    val resolvedId = remember(trimmedDraft) { resolveGoogleSharedFolderId(trimmedDraft) }
    val isDirty = trimmedDraft != currentSharedFolder.trim()
    val isValidOrBlank = trimmedDraft.isEmpty() || resolvedId != null

    FluentSectionCard(title = "团队共享协作（可选）") {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = "共享协作目录",
                    style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                    color = c.textPrimary
                )
                Text(
                    text = when {
                        resolvedId != null -> "已启用协作模式（目录 ID：${resolvedId.take(12)}…）"
                        trimmedDraft.isNotEmpty() -> "链接或 ID 格式无效，请检查是否包含 /folders/…"
                        else -> "粘贴 Google Drive「与我共享」目录链接或 ID，多人可共同整理与浏览"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = when {
                        resolvedId != null -> c.success
                        trimmedDraft.isNotEmpty() -> c.warning
                        else -> c.textSecondary
                    }
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                FluentTextField(
                    value = sharedDraft,
                    onValueChange = { sharedDraft = it },
                    placeholder = "https://drive.google.com/drive/folders/… 或目录 ID",
                    isError = trimmedDraft.isNotEmpty() && resolvedId == null,
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions(
                        onDone = {
                            if (isDirty && isValidOrBlank) {
                                onSaveSharedFolder(trimmedDraft)
                            }
                        }
                    ),
                    modifier = Modifier.weight(1f)
                )
                if (isDirty && isValidOrBlank) {
                    FluentButton(
                        onClick = { onSaveSharedFolder(trimmedDraft) },
                        variant = FluentButtonVariant.Accent,
                        size = FluentButtonSize.Sm
                    ) {
                        Text("保存", style = MaterialTheme.typography.labelLarge)
                    }
                } else if (trimmedDraft.isNotEmpty()) {
                    FluentButton(
                        onClick = {
                            sharedDraft = ""
                            onSaveSharedFolder("")
                        },
                        variant = FluentButtonVariant.Standard,
                        size = FluentButtonSize.Sm
                    ) {
                        Text("清除", style = MaterialTheme.typography.labelLarge)
                    }
                }
            }
        }
    }
}

/**
 * Windows 11 `GoogleOAuthSetupModal` 1:1 Android counterpart:
 * - Tutorial link for 3-minute Google Cloud Desktop OAuth setup
 * - Import `client_secret.json` button
 * - Manual `Client ID` + `Client Secret` paste fields
 * - Save & proceed directly to Google loopback OAuth login
 */
@Composable
private fun GoogleOAuthSetupDialog(
    autoSignInAfterSave: Boolean,
    hasExistingClient: Boolean,
    hasExistingClientSecret: Boolean,
    existingClientIdHint: String?,
    busy: Boolean,
    onDismiss: () -> Unit,
    onOpenTutorial: () -> Unit,
    onImportJson: () -> Unit,
    onSaveManual: (clientId: String, clientSecret: String?) -> Unit
) {
    val c = LocalCharkleFluentColors.current
    var clientId by remember { mutableStateOf("") }
    var clientSecret by remember { mutableStateOf("") }
    var clientIdError by remember { mutableStateOf<String?>(null) }

    fun submitManual() {
        val trimmedId = clientId.trim()
        val validationErr = validateGoogleClientId(trimmedId)
        if (validationErr != null) {
            clientIdError = validationErr
            return
        }
        onSaveManual(trimmedId, clientSecret.trim().ifEmpty { null })
    }

    FluentDialogShell(
        title = "配置 Google Drive 登录凭据",
        subtitle = "Charkle 直连你自己的 Google Drive，仅首次需要配置一次桌面端凭据，密钥安全保存于 Android Keystore。",
        onDismissRequest = { if (!busy) onDismiss() },
        dismissButton = {
            FluentButton(
                onClick = onDismiss,
                enabled = !busy,
                variant = FluentButtonVariant.Standard,
                size = FluentButtonSize.Sm
            ) {
                Text("取消", style = MaterialTheme.typography.labelLarge)
            }
        },
        confirmButton = {
            FluentButton(
                onClick = ::submitManual,
                enabled = clientId.trim().isNotEmpty() && !busy,
                variant = FluentButtonVariant.Accent,
                size = FluentButtonSize.Sm
            ) {
                if (busy) {
                    FluentSpinner(size = 14.dp, strokeWidth = 2.dp, color = c.accentText)
                }
                Text(
                    text = if (autoSignInAfterSave) "保存并前往 Google 登录" else "保存凭据",
                    style = MaterialTheme.typography.labelLarge,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            // Top subtle card: 3-minute guide link + import client_secret.json
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(FluentRadii.CardShape)
                    .background(c.subtleSurface, FluentRadii.CardShape)
                    .border(1.dp, c.strokeCard, FluentRadii.CardShape)
                    .padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier
                        .clip(FluentRadii.ControlShape)
                        .clickable(role = Role.Button, onClick = onOpenTutorial)
                        .padding(vertical = 2.dp)
                ) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.MenuBook,
                        contentDescription = null,
                        tint = c.accent,
                        modifier = Modifier.size(15.dp)
                    )
                    Text(
                        text = "查看 Google Cloud 桌面端凭据 3 分钟图文教程",
                        style = MaterialTheme.typography.bodySmall.copy(fontWeight = FontWeight.Medium),
                        color = c.accent,
                        modifier = Modifier.weight(1f, fill = false)
                    )
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.OpenInNew,
                        contentDescription = null,
                        tint = c.accent,
                        modifier = Modifier.size(13.dp)
                    )
                }

                FluentButton(
                    onClick = onImportJson,
                    enabled = !busy,
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Sm
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Code,
                        contentDescription = null,
                        modifier = Modifier.size(15.dp)
                    )
                    Text("导入 client_secret.json…", style = MaterialTheme.typography.labelLarge)
                }
            }

            if (hasExistingClient) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Icon(
                        imageVector = if (hasExistingClientSecret) Icons.Rounded.Verified else Icons.Rounded.Info,
                        contentDescription = null,
                        tint = if (hasExistingClientSecret) c.success else c.warning,
                        modifier = Modifier.size(14.dp)
                    )
                    Text(
                        text = if (hasExistingClientSecret) {
                            "当前已配置桌面端凭据（${existingClientIdHint.orEmpty()}），重新导入或保存将覆盖更新"
                        } else {
                            "当前仅保存了 Client ID（${existingClientIdHint.orEmpty()}），建议补充 Client Secret 或重新导入 JSON"
                        },
                        style = MaterialTheme.typography.labelMedium,
                        color = if (hasExistingClientSecret) c.textSecondary else c.warning
                    )
                }
            }

            // Manual paste section (Client ID + Client Secret)
            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Text(
                    text = "或手动粘贴创建的桌面端凭据",
                    style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.Medium),
                    color = c.textSecondary
                )

                FluentTextField(
                    value = clientId,
                    onValueChange = {
                        clientId = it
                        clientIdError = null
                    },
                    label = "Client ID",
                    placeholder = "例如：1234567890-xxxx.apps.googleusercontent.com",
                    isError = clientIdError != null,
                    supportingText = clientIdError,
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )

                FluentPasswordField(
                    value = clientSecret,
                    onValueChange = { clientSecret = it },
                    label = "Client Secret",
                    placeholder = "例如：GOCSPX-xxxxxxxx",
                    modifier = Modifier.fillMaxWidth()
                )

                Text(
                    text = "可直接复用 Windows / macOS 端的同一份桌面端凭据，通过本机环回授权并自动返回 Charkle。",
                    style = MaterialTheme.typography.labelMedium,
                    color = c.textTertiary
                )
            }
        }
    }
}

@Composable
private fun AddBackendFluentRow(
    onAddGoogleDrive: () -> Unit,
    onAddWebDav: () -> Unit,
    onAddLocal: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val entries = listOf(
        Triple(Icons.Rounded.Add, "Google Drive", onAddGoogleDrive),
        Triple(Icons.Rounded.Dns, "WebDAV", onAddWebDav),
        Triple(Icons.Rounded.Folder, "本地目录", onAddLocal)
    )
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        entries.forEach { (icon, label, action) ->
            Column(
                modifier = Modifier
                    .weight(1f)
                    .height(58.dp)
                    .clip(FluentRadii.CardShape)
                    .background(c.controlFill, FluentRadii.CardShape)
                    .fluentControlElevation(FluentRadii.CardShape)
                    .clickable(role = Role.Button, onClick = action)
                    .padding(horizontal = 6.dp, vertical = 6.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.Center
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = "添加 $label",
                    tint = c.accent,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    text = label,
                    style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.Medium),
                    color = c.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

private data class LocalDirCheck(
    val exists: Boolean,
    val isDirectory: Boolean,
    val canWrite: Boolean
)

@Composable
private fun BackendEditorDialog(
    initial: SyncBackendProfileDto,
    isNew: Boolean,
    store: CharkleAppStore,
    onDismiss: () -> Unit,
    onSaved: (SyncBackendProfileDto) -> Unit,
    onDelete: () -> Unit
) {
    val context = LocalContext.current
    val c = LocalCharkleFluentColors.current
    val coroutineScope = rememberCoroutineScope()

    var name by remember(initial.id) { mutableStateOf(initial.name) }
    var rootFolder by remember(initial.id) { mutableStateOf(initial.rootFolderName) }
    var sharedUrl by remember(initial.id) { mutableStateOf(initial.sharedFolderUrlOrId) }
    var webdavUrl by remember(initial.id) { mutableStateOf(initial.webdavServerUrl) }
    var webdavUser by remember(initial.id) { mutableStateOf(initial.webdavUsername) }
    var webdavPwd by remember(initial.id) { mutableStateOf("") }
    var webdavPath by remember(initial.id) { mutableStateOf(initial.webdavRemotePath) }
    var localPath by remember(initial.id) { mutableStateOf(initial.localLibraryPath) }

    var hasSavedPassword by remember(initial.id) { mutableStateOf(false) }
    var checkedSavedPassword by remember(initial.id) { mutableStateOf(isNew || initial.mode != "webDAV") }
    var localDirCheck by remember(initial.id) { mutableStateOf<LocalDirCheck?>(null) }

    var isTesting by remember(initial.id) { mutableStateOf(false) }
    var isSaving by remember(initial.id) { mutableStateOf(false) }
    var saveError by remember(initial.id) { mutableStateOf<String?>(null) }
    var testSuccessMessage by remember(initial.id) { mutableStateOf<String?>(null) }
    var testErrorMessage by remember(initial.id) { mutableStateOf<String?>(null) }
    var confirmDelete by remember(initial.id) { mutableStateOf(false) }

    LaunchedEffect(initial.id, initial.mode, isNew) {
        if (!isNew && initial.mode == "webDAV") {
            hasSavedPassword = store.hasBackendWebDavPassword(initial.id)
            checkedSavedPassword = true
        }
    }

    LaunchedEffect(localPath, initial.mode) {
        if (initial.mode == "localOnly") {
            val trimmed = localPath.trim()
            if (trimmed.isEmpty() || trimmed.startsWith("content://")) {
                localDirCheck = null
            } else {
                localDirCheck = withContext(Dispatchers.IO) {
                    val f = File(trimmed)
                    LocalDirCheck(
                        exists = f.exists(),
                        isDirectory = f.isDirectory,
                        canWrite = f.exists() && f.canWrite()
                    )
                }
            }
        }
    }

    val directoryPicker = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocumentTree()
    ) { treeUri ->
        if (treeUri != null) {
            coroutineScope.launch {
                try {
                    withContext(Dispatchers.IO) {
                        com.charkle.android.core.persistSyncTreePermission(context.contentResolver, treeUri)
                        com.charkle.android.core.AndroidDocumentTreeBridgeImpl(context).root(treeUri.toString())
                    }
                    localPath = treeUri.toString()
                    testSuccessMessage = null
                    testErrorMessage = null
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (error: Exception) {
                    testErrorMessage = "无法使用所选目录：${error.message}"
                }
            }
        }
    }

    val webdavUrlValidation = remember(webdavUrl, initial.mode) {
        if (initial.mode == "webDAV") validateWebDavUrl(webdavUrl) else null
    }
    val localPathError = remember(localPath, initial.mode) {
        if (initial.mode == "localOnly" && localPath.isBlank()) "请填写或选择本地同步目录路径" else null
    }
    val isFormValid = when (initial.mode) {
        "webDAV" -> webdavUrlValidation?.error == null
        "localOnly" -> localPath.isNotBlank()
        else -> rootFolder.isNotBlank() || sharedUrl.isNotBlank()
    }

    fun normalizedRemotePath(raw: String): String {
        val clean = raw.trim()
        if (clean.isEmpty()) return "/Charkle"
        return if (clean.startsWith("/")) clean else "/$clean"
    }

    fun currentDraft(): SyncBackendProfileDto = initial.copy(
        name = name.trim().ifBlank { backendModeLabel(initial.mode) },
        rootFolderName = rootFolder.trim().ifBlank { "Charkle" },
        sharedFolderUrlOrId = sharedUrl.trim(),
        webdavServerUrl = webdavUrl.trim(),
        webdavUsername = webdavUser.trim(),
        webdavRemotePath = normalizedRemotePath(webdavPath),
        localLibraryPath = localPath.trim()
    )

    fun clearTestBanner() {
        testSuccessMessage = null
        testErrorMessage = null
    }

    FluentDialogShell(
        title = if (isNew) "添加${backendModeLabel(initial.mode)}" else "编辑同步后端",
        onDismissRequest = { if (!isSaving) onDismiss() },
        dismissButton = {
            FluentButton(
                onClick = onDismiss,
                enabled = !isSaving,
                variant = FluentButtonVariant.Standard,
                size = FluentButtonSize.Sm
            ) {
                Text("取消", style = MaterialTheme.typography.labelLarge)
            }
        },
        confirmButton = {
            FluentButton(
                enabled = isFormValid && !isTesting && !isSaving,
                onClick = {
                    val err = localPathError ?: webdavUrlValidation?.error
                    if (err != null) {
                        testErrorMessage = err
                    } else {
                        val draft = currentDraft()
                        isSaving = true
                        saveError = null
                        store.upsertSyncBackend(draft, webdavPwd.takeIf { it.isNotBlank() }) { error ->
                            isSaving = false
                            saveError = error
                            if (error == null) onSaved(draft)
                        }
                    }
                },
                variant = FluentButtonVariant.Accent,
                size = FluentButtonSize.Sm
            ) {
                Text(if (isSaving) "正在保存…" else "保存", style = MaterialTheme.typography.labelLarge)
            }
        }
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            FluentTextField(
                value = name,
                onValueChange = { name = it },
                label = "显示名称",
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )

            when (initial.mode) {
                "webDAV" -> {
                    val urlError = webdavUrlValidation?.error
                    val urlWarning = webdavUrlValidation?.warning
                    FluentTextField(
                        value = webdavUrl,
                        onValueChange = {
                            webdavUrl = it
                            clearTestBanner()
                        },
                        label = "WebDAV 服务器地址",
                        placeholder = "https://dav.example.com/dav/",
                        isError = webdavUrl.isNotBlank() && urlError != null,
                        supportingText = when {
                            webdavUrl.isNotBlank() && urlError != null -> urlError
                            urlWarning != null -> urlWarning
                            else -> null
                        },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    FluentTextField(
                        value = webdavUser,
                        onValueChange = {
                            webdavUser = it
                            clearTestBanner()
                        },
                        label = "用户名",
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    FluentPasswordField(
                        value = webdavPwd,
                        onValueChange = {
                            webdavPwd = it
                            clearTestBanner()
                        },
                        label = if (hasSavedPassword) "应用密码（留空沿用已保存密码）" else "应用密码（加密保存）",
                        placeholder = if (hasSavedPassword) "已加密保存" else "输入 WebDAV 应用密码",
                        modifier = Modifier.fillMaxWidth()
                    )
                    if (checkedSavedPassword) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Icon(
                                imageVector = if (hasSavedPassword) Icons.Rounded.Verified else Icons.Rounded.Info,
                                contentDescription = null,
                                tint = if (hasSavedPassword) c.success else c.textTertiary,
                                modifier = Modifier.size(14.dp)
                            )
                            Text(
                                text = if (hasSavedPassword) {
                                    "已加密保存应用密码，输入新密码可覆盖更新"
                                } else {
                                    "尚未保存应用密码，请填写后保存或测试连接"
                                },
                                style = MaterialTheme.typography.labelMedium,
                                color = if (hasSavedPassword) c.success else c.textSecondary
                            )
                        }
                    }
                    FluentTextField(
                        value = webdavPath,
                        onValueChange = {
                            webdavPath = it
                            clearTestBanner()
                        },
                        label = "远端目录路径",
                        placeholder = "/Charkle",
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                }

                "localOnly" -> {
                    val check = localDirCheck
                    val localHint = when {
                        localPath.isBlank() -> "可点按下方按钮选择目录或使用应用专属同步目录"
                        localPath.startsWith("content://") -> "使用系统目录授权"
                        check == null -> null
                        check.exists && !check.isDirectory -> "该路径不是文件夹，请重新指定"
                        check.exists && check.canWrite -> "目录存在且可读写"
                        check.exists && !check.canWrite -> "目录存在但当前无写入权限，建议改用应用同步目录或检查权限"
                        else -> "目录尚未创建，同步或测试时将尝试自动创建"
                    }
                    FluentTextField(
                        value = localPath,
                        onValueChange = {
                            localPath = it
                            clearTestBanner()
                        },
                        label = "本地 / Syncthing 同步目录路径",
                        placeholder = "/storage/emulated/0/Charkle",
                        isError = localPath.isNotBlank() && check?.let { it.exists && !it.isDirectory } == true,
                        supportingText = localHint,
                        singleLine = true,
                        textStyle = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                        modifier = Modifier.fillMaxWidth()
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        FluentButton(
                            onClick = { directoryPicker.launch(null) },
                            variant = FluentButtonVariant.Standard,
                            size = FluentButtonSize.Sm,
                            modifier = Modifier.weight(1f)
                        ) {
                            Icon(Icons.Rounded.FolderOpen, contentDescription = null, modifier = Modifier.size(15.dp))
                            Text("选择目录", style = MaterialTheme.typography.labelMedium, maxLines = 1)
                        }
                        FluentButton(
                            onClick = {
                                val appDir = context.getExternalFilesDir("CharkleSync")
                                    ?: File(context.filesDir, "CharkleSync")
                                localPath = appDir.absolutePath
                                clearTestBanner()
                            },
                            variant = FluentButtonVariant.Standard,
                            size = FluentButtonSize.Sm,
                            modifier = Modifier.weight(1f)
                        ) {
                            Text("应用目录", style = MaterialTheme.typography.labelMedium, maxLines = 1)
                        }
                    }
                }

                else -> {
                    FluentTextField(
                        value = rootFolder,
                        onValueChange = {
                            rootFolder = it
                            clearTestBanner()
                        },
                        label = "云端根目录名称",
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    FluentTextField(
                        value = sharedUrl,
                        onValueChange = {
                            sharedUrl = it
                            clearTestBanner()
                        },
                        label = "共享文件夹链接或 ID（可选）",
                        placeholder = "留空则同步至我的云端硬盘",
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            }

            saveError?.let { FluentErrorBanner(message = it) }

            // Inline test connection result banner
            if (testSuccessMessage != null) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(FluentRadii.ControlShape)
                        .background(c.accentSoft, FluentRadii.ControlShape)
                        .border(1.dp, c.accentRing, FluentRadii.ControlShape)
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.CheckCircleOutline,
                        contentDescription = null,
                        tint = c.success,
                        modifier = Modifier.size(16.dp)
                    )
                    Text(
                        text = testSuccessMessage.orEmpty(),
                        style = MaterialTheme.typography.bodySmall,
                        color = c.textPrimary
                    )
                }
            } else if (testErrorMessage != null) {
                FluentErrorBanner(message = testErrorMessage.orEmpty())
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                FluentButton(
                    enabled = !isSaving && !isTesting && isFormValid,
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Sm,
                    onClick = {
                        val draft = currentDraft()
                        val pwd = webdavPwd.takeIf { it.isNotBlank() }
                        isTesting = true
                        testSuccessMessage = null
                        testErrorMessage = null
                        coroutineScope.launch {
                            runCatching {
                                store.repository.testBackendConnection(draft, pwd)
                            }.onSuccess { info ->
                                val label = info.displayName.ifBlank { info.email.ifBlank { info.source } }
                                testSuccessMessage = "连接成功：$label"
                            }.onFailure { err ->
                                testErrorMessage = "连接失败：${err.message ?: "请检查地址与凭据"}"
                            }
                            isTesting = false
                        }
                    }
                ) {
                    if (isTesting) {
                        FluentSpinner(size = 14.dp, strokeWidth = 2.dp)
                        Text("测试中…", style = MaterialTheme.typography.labelMedium)
                    } else {
                        Text("测试连接", style = MaterialTheme.typography.labelMedium)
                    }
                }

                if (!isNew) {
                    if (confirmDelete) {
                        FluentButton(
                            onClick = onDelete,
                            enabled = !isSaving,
                            variant = FluentButtonVariant.Danger,
                            size = FluentButtonSize.Sm
                        ) {
                            Text("确认移除", style = MaterialTheme.typography.labelMedium)
                        }
                    } else {
                        FluentButton(
                            onClick = { confirmDelete = true },
                            enabled = !isSaving,
                            variant = FluentButtonVariant.Subtle,
                            size = FluentButtonSize.Sm
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.DeleteOutline,
                                contentDescription = null,
                                tint = c.danger,
                                modifier = Modifier.size(15.dp)
                            )
                            Text("移除", style = MaterialTheme.typography.labelMedium, color = c.danger)
                        }
                    }
                }
            }
        }
    }
}

/**
 * WinUI 3 PasswordBox equivalent: 4dp Fluent input with bottom focus bar + reveal toggle.
 */
@Composable
private fun FluentPasswordField(
    value: String,
    onValueChange: (String) -> Unit,
    label: String,
    placeholder: String,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    var showPassword by remember { mutableStateOf(false) }
    val interactionSource = remember { MutableInteractionSource() }
    val focused by interactionSource.collectIsFocusedAsState()

    val bg = if (focused) c.controlFillInputActive else c.controlFill
    val bottomLineColor = if (focused) c.accent else c.inputBottomRest
    val bottomLineHeight = if (focused) 2.dp else 1.dp

    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            color = c.textSecondary
        )
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .fillMaxWidth()
                .defaultMinSize(minHeight = 38.dp)
                .clip(FluentRadii.ControlShape)
                .background(bg, FluentRadii.ControlShape)
                .border(1.dp, c.strokeControl, FluentRadii.ControlShape)
                .drawWithContent {
                    drawContent()
                    val hPx = bottomLineHeight.toPx()
                    drawRect(
                        color = bottomLineColor,
                        topLeft = Offset(0f, size.height - hPx),
                        size = Size(size.width, hPx)
                    )
                }
                .padding(start = 10.dp, end = 4.dp, top = 4.dp, bottom = 4.dp)
        ) {
            Box(
                modifier = Modifier.weight(1f),
                contentAlignment = Alignment.CenterStart
            ) {
                if (value.isEmpty() && placeholder.isNotEmpty()) {
                    Text(
                        text = placeholder,
                        style = MaterialTheme.typography.bodyMedium,
                        color = c.textTertiary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                BasicTextField(
                    value = value,
                    onValueChange = onValueChange,
                    singleLine = true,
                    interactionSource = interactionSource,
                    textStyle = MaterialTheme.typography.bodyMedium.copy(color = c.textPrimary),
                    cursorBrush = SolidColor(c.accent),
                    visualTransformation = if (showPassword) VisualTransformation.None else PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                    modifier = Modifier.fillMaxWidth()
                )
            }
            FluentIconButton(
                icon = if (showPassword) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility,
                contentDescription = if (showPassword) "隐藏密码" else "显示密码",
                onClick = { showPassword = !showPassword },
                iconSize = 16.dp,
                buttonSize = 28.dp
            )
        }
    }
}

private data class UrlValidationResult(
    val error: String? = null,
    val warning: String? = null
)

private fun validateWebDavUrl(raw: String): UrlValidationResult {
    val trimmed = raw.trim()
    if (trimmed.isEmpty()) return UrlValidationResult(error = "请输入 WebDAV 服务器地址")
    if (trimmed.any { it.isWhitespace() }) return UrlValidationResult(error = "地址不能包含空格")
    val lower = trimmed.lowercase()
    if (!lower.startsWith("https://") && !lower.startsWith("http://")) {
        return UrlValidationResult(error = "请以 https:// 或 http:// 开头")
    }
    val parsed = runCatching { URI(trimmed) }.getOrNull()
        ?: return UrlValidationResult(error = "地址格式无效，请检查拼写")
    val host = parsed.host?.lowercase()
    if (host.isNullOrBlank()) {
        return UrlValidationResult(error = "缺少有效的服务器域名或 IP")
    }
    val isLocalHost = host == "localhost" ||
        host.startsWith("127.") ||
        host.startsWith("192.168.") ||
        host.startsWith("10.") ||
        host.endsWith(".local")
    val warning = if (lower.startsWith("http://") && !isLocalHost) {
        "当前为非加密 HTTP 连接，公网环境建议改用 HTTPS"
    } else {
        null
    }
    return UrlValidationResult(error = null, warning = warning)
}

internal fun validateGoogleClientId(trimmed: String): String? {
    if (trimmed.isEmpty()) return "请输入 OAuth Client ID"
    if (trimmed.any { it.isWhitespace() }) return "Client ID 不能包含空格或换行"
    if (!trimmed.endsWith(".apps.googleusercontent.com", ignoreCase = true)) {
        return "格式通常以 .apps.googleusercontent.com 结尾，请核对后重试"
    }
    if (trimmed.length < 30) return "Client ID 长度异常，请粘贴完整字符串"
    return null
}

private val SHARED_FOLDER_URL_REGEX = Regex("/folders/([a-zA-Z0-9_-]{10,})")
private val SHARED_FOLDER_ID_PARAM_REGEX = Regex("[?&]id=([a-zA-Z0-9_-]{10,})")
private val SHARED_FOLDER_RAW_ID_REGEX = Regex("^[a-zA-Z0-9_-]{15,}$")

internal fun resolveGoogleSharedFolderId(raw: String?): String? {
    val trimmed = raw?.trim().orEmpty()
    if (trimmed.isEmpty()) return null
    SHARED_FOLDER_URL_REGEX.find(trimmed)?.groupValues?.getOrNull(1)?.let { return it }
    SHARED_FOLDER_ID_PARAM_REGEX.find(trimmed)?.groupValues?.getOrNull(1)?.let { return it }
    if (SHARED_FOLDER_RAW_ID_REGEX.matches(trimmed)) return trimmed
    return null
}

internal fun formatDriveQuotaBytes(bytes: Long): String {
    if (bytes <= 0L) return "0 B"
    val units = arrayOf("B", "KB", "MB", "GB", "TB")
    var value = bytes.toDouble()
    var idx = 0
    while (value >= 1024.0 && idx < units.lastIndex) {
        value /= 1024.0
        idx += 1
    }
    return if (idx == 0) {
        "${bytes} B"
    } else {
        String.format(Locale.US, "%.1f %s", value, units[idx])
    }
}

private fun backendModeLabel(mode: String): String = when (mode) {
    "webDAV" -> "WebDAV 云盘"
    "localOnly" -> "本地目录"
    else -> "Google Drive"
}

private val PREFERRED_CUSTOM_TABS_PACKAGES = listOf(
    "com.android.chrome",
    "com.chrome.beta",
    "com.chrome.dev",
    "com.microsoft.emmx",
    "com.brave.browser",
    "org.mozilla.firefox"
)

private fun launchSafeCustomTab(context: Context, url: String): String? {
    val uri = runCatching { url.toUri() }.getOrNull()
        ?: return "无效的授权链接"
    val customTabResult = runCatching {
        val customTabsIntent = CustomTabsIntent.Builder()
            .setShowTitle(true)
            .setShareState(CustomTabsIntent.SHARE_STATE_ON)
            .build()
        val preferredPkg = runCatching {
            CustomTabsClient.getPackageName(context, PREFERRED_CUSTOM_TABS_PACKAGES, false)
        }.getOrNull()
        if (!preferredPkg.isNullOrBlank()) {
            customTabsIntent.intent.setPackage(preferredPkg)
        }
        if (context !is Activity) {
            customTabsIntent.intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        customTabsIntent.launchUrl(context, uri)
    }
    if (customTabResult.isSuccess) return null

    return launchExternalBrowser(context, url)
}

private fun launchExternalBrowser(context: Context, url: String): String? {
    val uri = runCatching { url.toUri() }.getOrNull()
        ?: return "无效的授权链接"
    val fallbackResult = runCatching {
        val viewIntent = Intent(Intent.ACTION_VIEW, uri).apply {
            addCategory(Intent.CATEGORY_BROWSABLE)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(viewIntent)
    }
    if (fallbackResult.isSuccess) return null

    return if (fallbackResult.exceptionOrNull() is ActivityNotFoundException) {
        "未检测到可用浏览器，无法打开 Google 授权页面"
    } else {
        "无法打开授权页面：${fallbackResult.exceptionOrNull()?.message.orEmpty()}"
    }
}
