@file:OptIn(ExperimentalMaterial3Api::class)

package com.charkle.android.ui.detail

import android.annotation.SuppressLint
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Login
import androidx.compose.material.icons.automirrored.rounded.Logout
import androidx.compose.material.icons.rounded.AccountCircle
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.CloudDownload
import androidx.compose.material.icons.rounded.Download
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Storage
import androidx.compose.material.icons.rounded.VerifiedUser
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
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
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.charkle.android.core.AssetDto
import com.charkle.android.core.SocialMediaAttachmentDto
import com.charkle.android.core.VideoDownloadProbeResultDto
import com.charkle.android.core.VideoQualityOptionDto
import com.charkle.android.core.formatVideoDurationText
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentSegmentOption
import com.charkle.android.designsystem.FluentSegmentedControl
import com.charkle.android.designsystem.FluentSheetDragHandle
import com.charkle.android.designsystem.FluentSpinner
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.M3ExpressiveProgressBar
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.store.AppToastTone
import com.charkle.android.store.CharkleAppStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.Locale

private const val MOBILE_CHROME_UA =
    "Mozilla/5.0 (Linux; Android 15; Pixel 9 Pro) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

/**
 * Material 3 Expressive Video Resolution & Storage Policy Download Sheet, matching Windows
 * `VideoDownloadModal`:
 * - Probes real resolutions, account status, and codecs via Rust core (`probeVideoDownloadOptions`).
 * - Supports native Android progressive MP4 downloads and zero-FFmpeg `MediaMuxer` DASH remuxing.
 * - Provides in-app WebView cookie login ONLY for Bilibili and Douyin (Google/YouTube WebView login
 *   is strictly prohibited on Android).
 * - Lets users choose between `临时缓存` (`pinOffline = false`) and `常驻离线` (`pinOffline = true`).
 */
@Composable
fun VideoDownloadBottomSheet(
    asset: AssetDto,
    attachment: SocialMediaAttachmentDto,
    store: CharkleAppStore,
    onDismiss: () -> Unit,
    onDownloaded: (AssetDto) -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val coroutineScope = rememberCoroutineScope()
    val sheetState = rememberBottomSheetState(
        initialValue = SheetValue.Hidden,
        enabledValues = setOf(SheetValue.Hidden, SheetValue.Expanded)
    )

    var probe by remember(asset.id, attachment.url) { mutableStateOf<VideoDownloadProbeResultDto?>(null) }
    var probing by remember(asset.id, attachment.url) { mutableStateOf(true) }
    var probeError by remember(asset.id, attachment.url) { mutableStateOf<String?>(null) }
    var selectedOptionId by remember(asset.id, attachment.url) { mutableStateOf<String?>(null) }
    var pinOffline by remember(asset.id, attachment.url) { mutableStateOf(asset.pinnedOffline) }
    var downloading by remember(asset.id, attachment.url) { mutableStateOf(false) }
    var downloadError by remember(asset.id, attachment.url) { mutableStateOf<String?>(null) }
    var authBusy by remember { mutableStateOf(false) }
    var loginDialogPlatform by remember { mutableStateOf<String?>(null) }
    var probeVersion by remember(asset.id, attachment.url) { mutableIntStateOf(0) }

    fun pickBestOptionId(result: VideoDownloadProbeResultDto, currentSelection: String?): String? {
        val options = result.options
        if (options.isEmpty()) return null
        val platform = result.platform
        if (!currentSelection.isNullOrBlank()) {
            val existing = options.firstOrNull { it.id == currentSelection }
            if (existing != null && existing.canDownloadNativelyOnAndroid(platform)) {
                return existing.id
            }
        }
        val recommended = result.recommendedOptionId?.let { recId ->
            options.firstOrNull { it.id == recId && it.canDownloadNativelyOnAndroid(platform) }
        }
        if (recommended != null) return recommended.id
        return options.firstOrNull { it.canDownloadNativelyOnAndroid(platform) }?.id
            ?: result.recommendedOptionId
            ?: options.first().id
    }

    LaunchedEffect(asset.id, attachment.url, probeVersion) {
        probing = true
        probeError = null
        try {
            val result = store.probeVideoDownloadOptions(asset.id, attachment.url)
            probe = result
            selectedOptionId = pickBestOptionId(result, selectedOptionId)
        } catch (ce: CancellationException) {
            throw ce
        } catch (err: Throwable) {
            probeError = err.message?.takeIf { it.isNotBlank() } ?: "清晰度探测失败，请检查网络连接"
        } finally {
            probing = false
        }
    }

    val activePlatform = probe?.platform ?: asset.richMetadata?.socialPost?.platform?.lowercase()
    val platformBadgeColor = when (activePlatform?.lowercase()) {
        "youtube" -> Color(0xFFFF0033)
        "bilibili" -> Color(0xFFFB7299)
        "douyin" -> Color(0xFF161823)
        else -> scheme.primary
    }
    val platformLabel = probe?.platformLabel?.takeIf { it.isNotBlank() } ?: when (activePlatform?.lowercase()) {
        "youtube" -> "YouTube"
        "bilibili" -> "Bilibili"
        "douyin" -> "抖音"
        else -> "网页视频"
    }
    val selectedOption = remember(probe, selectedOptionId) {
        probe?.options?.firstOrNull { it.id == selectedOptionId }
            ?: probe?.options?.firstOrNull()
    }
    val canDownloadSelected = selectedOption?.canDownloadNativelyOnAndroid(activePlatform) == true
    val supportsInAppCookieLogin = activePlatform.equals("bilibili", ignoreCase = true) ||
        activePlatform.equals("douyin", ignoreCase = true)

    ModalBottomSheet(
        sheetState = sheetState,
        onDismissRequest = { if (!downloading) onDismiss() },
        shape = M3Radii.SheetTopShape,
        containerColor = if (c.isDark) scheme.surfaceContainerLow else scheme.surfaceContainerLowest,
        dragHandle = { FluentSheetDragHandle() }
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 18.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            // 1. Header
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(40.dp)
                        .clip(M3Radii.MediumShape)
                        .background(scheme.primaryContainer)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.CloudDownload,
                        contentDescription = null,
                        tint = scheme.onPrimaryContainer,
                        modifier = Modifier.size(21.dp)
                    )
                }

                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(3.dp)
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text(
                            text = "选择下载清晰度",
                            style = MaterialTheme.typography.titleMedium,
                            color = scheme.onSurface
                        )
                        Surface(
                            shape = CircleShape,
                            color = platformBadgeColor.copy(alpha = if (c.isDark) 0.24f else 0.14f)
                        ) {
                            Text(
                                text = platformLabel,
                                style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.SemiBold),
                                color = if (activePlatform.equals("douyin", ignoreCase = true) && c.isDark) {
                                    scheme.onSurface
                                } else {
                                    platformBadgeColor
                                },
                                modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp)
                            )
                        }
                    }

                    val durationText = formatVideoDurationText(
                        probe?.durationSeconds ?: asset.durationSeconds
                    )
                    val subtitle = listOfNotNull(
                        (probe?.title?.takeIf { it.isNotBlank() } ?: asset.title).takeIf { it.isNotBlank() },
                        durationText
                    ).joinToString("  ")
                    Text(
                        text = subtitle,
                        style = MaterialTheme.typography.bodySmall,
                        color = scheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }

                IconButton(
                    onClick = { probeVersion += 1 },
                    enabled = !probing && !downloading
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Refresh,
                        contentDescription = "重新探测清晰度",
                        tint = scheme.onSurfaceVariant
                    )
                }
            }

            // 2. Platform Account & Android Capability Guidance Card
            if (supportsInAppCookieLogin && activePlatform != null) {
                val account = probe?.account
                val isSignedIn = account?.signedIn == true
                Surface(
                    shape = M3Radii.MediumShape,
                    color = if (isSignedIn) {
                        c.success.copy(alpha = if (c.isDark) 0.14f else 0.08f)
                    } else {
                        scheme.surfaceContainerHigh
                    },
                    modifier = Modifier
                        .fillMaxWidth()
                        .border(
                            width = 0.5.dp,
                            color = if (isSignedIn) c.success.copy(alpha = 0.35f) else scheme.outlineVariant,
                            shape = M3Radii.MediumShape
                        )
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Icon(
                                imageVector = if (isSignedIn) Icons.Rounded.VerifiedUser else Icons.Rounded.AccountCircle,
                                contentDescription = null,
                                tint = if (isSignedIn) c.success else scheme.primary,
                                modifier = Modifier.size(18.dp)
                            )
                            Column(modifier = Modifier.weight(1f)) {
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                                ) {
                                    Text(
                                        text = if (isSignedIn) {
                                            account.displayName?.takeIf { it.isNotBlank() }
                                                ?: "已登录 $platformLabel"
                                        } else {
                                            "未登录 $platformLabel 账号"
                                        },
                                        style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
                                        color = scheme.onSurface,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                    if (isSignedIn && account.isVip) {
                                        Surface(
                                            shape = CircleShape,
                                            color = Color(0xFFD97706).copy(alpha = 0.16f)
                                        ) {
                                            Text(
                                                text = account.vipLabel?.takeIf { it.isNotBlank() } ?: "大会员",
                                                style = MaterialTheme.typography.labelSmall,
                                                color = Color(0xFFD97706),
                                                modifier = Modifier.padding(horizontal = 6.dp, vertical = 1.dp)
                                            )
                                        }
                                    }
                                }
                                val guidance = probe?.loginGuidance ?: if (!isSignedIn) {
                                    if (activePlatform.equals("bilibili", ignoreCase = true)) {
                                        "登录 B 站账号可解锁 1080P 高清，大会员支持 1080P60 与 4K 超清"
                                    } else {
                                        "登录抖音账号可获取更稳定的高清直链"
                                    }
                                } else {
                                    "会话凭据已通过系统 Keystore 加密保存，仅用于本地下载"
                                }
                                Text(
                                    text = guidance,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = scheme.onSurfaceVariant
                                )
                            }
                        }

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.End,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            if (isSignedIn) {
                                FluentButton(
                                    onClick = {
                                        if (authBusy) return@FluentButton
                                        authBusy = true
                                        coroutineScope.launch {
                                            runCatching { store.signOutVideoPlatform(activePlatform) }
                                                .onSuccess {
                                                    store.showToast("已退出 $platformLabel 账号", tone = AppToastTone.Info)
                                                    probeVersion += 1
                                                }
                                                .onFailure {
                                                    store.showToast("退出失败：${it.message}", tone = AppToastTone.Error)
                                                }
                                            authBusy = false
                                        }
                                    },
                                    enabled = !authBusy && !downloading,
                                    variant = FluentButtonVariant.Subtle,
                                    size = FluentButtonSize.Xs
                                ) {
                                    Icon(Icons.AutoMirrored.Rounded.Logout, contentDescription = null, modifier = Modifier.size(14.dp))
                                    Text("退出登录", style = MaterialTheme.typography.labelMedium)
                                }
                            } else {
                                FluentButton(
                                    onClick = { loginDialogPlatform = activePlatform },
                                    enabled = !authBusy && !downloading,
                                    variant = FluentButtonVariant.Accent,
                                    size = FluentButtonSize.Xs
                                ) {
                                    Icon(Icons.AutoMirrored.Rounded.Login, contentDescription = null, modifier = Modifier.size(14.dp))
                                    Text("前往登录 $platformLabel", style = MaterialTheme.typography.labelMedium)
                                }
                            }
                        }
                    }
                }
            } else if (activePlatform.equals("youtube", ignoreCase = true)) {
                Surface(
                    shape = M3Radii.MediumShape,
                    color = scheme.surfaceContainerHigh,
                    modifier = Modifier
                        .fillMaxWidth()
                        .border(0.5.dp, scheme.outlineVariant, M3Radii.MediumShape)
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(12.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.Top
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Info,
                            contentDescription = null,
                            tint = scheme.primary,
                            modifier = Modifier
                                .padding(top = 1.dp)
                                .size(17.dp)
                        )
                        Text(
                            text = "手机端支持直接下载免组件 MP4 及 H.264 / HEVC 自适应高清流并本地无损合流；若视频仅提供 VP9/AV1 4K 或受账号限制，可在桌面端下载后自动云同步到手机。",
                            style = MaterialTheme.typography.bodySmall,
                            color = scheme.onSurfaceVariant
                        )
                    }
                }
            }

            // 3. Resolution Options List
            when {
                probing -> {
                    Surface(
                        shape = M3Radii.MediumShape,
                        color = scheme.surfaceContainer,
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 16.dp, vertical = 22.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterHorizontally)
                        ) {
                            FluentSpinner(size = 20.dp, strokeWidth = 2.dp)
                            Text(
                                text = "正在探测可用清晰度与文件体积…",
                                style = MaterialTheme.typography.bodyMedium,
                                color = scheme.onSurfaceVariant
                            )
                        }
                    }
                }
                probeError != null -> {
                    Surface(
                        shape = M3Radii.MediumShape,
                        color = scheme.errorContainer.copy(alpha = 0.55f),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.ErrorOutline,
                                    contentDescription = null,
                                    tint = scheme.error,
                                    modifier = Modifier.size(18.dp)
                                )
                                Text(
                                    text = probeError ?: "清晰度探测失败",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = scheme.onErrorContainer
                                )
                            }
                            FluentButton(
                                onClick = { probeVersion += 1 },
                                variant = FluentButtonVariant.Standard,
                                size = FluentButtonSize.Xs
                            ) {
                                Icon(Icons.Rounded.Refresh, contentDescription = null, modifier = Modifier.size(14.dp))
                                Text("重试探测", style = MaterialTheme.typography.labelMedium)
                            }
                        }
                    }
                }
                else -> {
                    val options = probe?.options.orEmpty()
                    if (options.isEmpty()) {
                        Text(
                            text = "暂未探测到可下载清晰度，请点击右上角刷新重试。",
                            style = MaterialTheme.typography.bodySmall,
                            color = scheme.onSurfaceVariant
                        )
                    } else {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text(
                                text = "可选规格（共 ${options.size} 项）",
                                style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                                color = scheme.onSurfaceVariant
                            )
                            options.forEach { option ->
                                val isSelected = selectedOption?.id == option.id
                                VideoQualityOptionRow(
                                    option = option,
                                    platform = activePlatform,
                                    selected = isSelected,
                                    enabled = !downloading,
                                    onClick = {
                                        selectedOptionId = option.id
                                        downloadError = null
                                    }
                                )
                            }
                        }
                    }
                }
            }

            // 4. Storage Policy Segmented Selector
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    text = "本地存储策略",
                    style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                    color = scheme.onSurfaceVariant
                )
                FluentSegmentedControl(
                    options = listOf(
                        FluentSegmentOption(label = "临时缓存（可随时释放）", icon = Icons.Rounded.Storage),
                        FluentSegmentOption(label = "常驻离线（免自动清理）", icon = Icons.Rounded.PushPin)
                    ),
                    selectedIndex = if (pinOffline) 1 else 0,
                    onSelect = { idx -> if (!downloading) pinOffline = idx == 1 },
                    modifier = Modifier.fillMaxWidth()
                )
            }

            // 5. Download Progress / Error Feedback
            if (downloading) {
                Surface(
                    shape = M3Radii.MediumShape,
                    color = scheme.primaryContainer.copy(alpha = 0.45f),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text(
                            text = if (selectedOption?.isProgressive == false) {
                                "正在下载并本地无损合流 ${selectedOption.label}，请稍候…"
                            } else {
                                "正在下载 ${selectedOption?.label ?: "视频"} 并写入素材库…"
                            },
                            style = MaterialTheme.typography.labelMedium,
                            color = scheme.onSurface
                        )
                        M3ExpressiveProgressBar(progress = null)
                    }
                }
            }

            if (!downloadError.isNullOrBlank()) {
                Surface(
                    shape = M3Radii.MediumShape,
                    color = scheme.errorContainer.copy(alpha = 0.65f),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(12.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.Top
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.ErrorOutline,
                            contentDescription = null,
                            tint = scheme.error,
                            modifier = Modifier.size(18.dp)
                        )
                        Text(
                            text = downloadError.orEmpty(),
                            style = MaterialTheme.typography.bodySmall,
                            color = scheme.onErrorContainer
                        )
                    }
                }
            }

            // 6. Action Buttons
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                FluentButton(
                    onClick = onDismiss,
                    enabled = !downloading,
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Md,
                    modifier = Modifier.weight(0.9f)
                ) {
                    Text("取消", style = MaterialTheme.typography.labelLarge)
                }

                val needsLoginAction = selectedOption?.requiresLogin == true && supportsInAppCookieLogin
                val needsVipLock = selectedOption?.requiresVip == true
                val primaryEnabled = !probing && !downloading && selectedOption != null &&
                    (needsLoginAction || canDownloadSelected)

                val primaryLabel = when {
                    downloading -> "下载处理中…"
                    selectedOption == null -> "暂无可下载规格"
                    needsLoginAction -> "登录 $platformLabel 解锁"
                    needsVipLock -> "需平台大会员权限"
                    !canDownloadSelected -> "需桌面端组件下载"
                    else -> "开始下载 ${selectedOption.label}"
                }

                FluentButton(
                    onClick = {
                        val opt = selectedOption ?: return@FluentButton
                        if (needsLoginAction && activePlatform != null) {
                            loginDialogPlatform = activePlatform
                            return@FluentButton
                        }
                        if (!canDownloadSelected) return@FluentButton
                        downloading = true
                        downloadError = null
                        coroutineScope.launch {
                            try {
                                val updated = store.downloadBookmarkVideo(
                                    asset = asset,
                                    attachment = attachment,
                                    selectedOption = opt,
                                    pinOffline = pinOffline
                                )
                                downloading = false
                                onDownloaded(updated)
                                onDismiss()
                            } catch (ce: CancellationException) {
                                downloading = false
                                throw ce
                            } catch (err: Throwable) {
                                downloading = false
                                downloadError = err.message?.takeIf { it.isNotBlank() }
                                    ?: "视频下载失败，请尝试切换其他清晰度或检查网络"
                            }
                        }
                    },
                    enabled = primaryEnabled,
                    variant = FluentButtonVariant.Accent,
                    size = FluentButtonSize.Md,
                    modifier = Modifier.weight(1.5f)
                ) {
                    Icon(
                        imageVector = if (needsLoginAction) Icons.AutoMirrored.Rounded.Login else Icons.Rounded.Download,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp)
                    )
                    Text(
                        text = primaryLabel,
                        style = MaterialTheme.typography.labelLarge,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        }
    }

    val dialogPlatform = loginDialogPlatform
    if (dialogPlatform != null &&
        (dialogPlatform.equals("bilibili", ignoreCase = true) ||
            dialogPlatform.equals("douyin", ignoreCase = true))
    ) {
        VideoPlatformCookieLoginDialog(
            platform = dialogPlatform.lowercase(),
            store = store,
            onDismiss = { loginDialogPlatform = null },
            onSignedIn = { status ->
                loginDialogPlatform = null
                val name = status.displayName?.takeIf { it.isNotBlank() } ?: platformLabel
                store.showToast("已登录 $name，正在刷新高清清晰度", tone = AppToastTone.Success)
                probeVersion += 1
            }
        )
    }
}

@Composable
private fun VideoQualityOptionRow(
    option: VideoQualityOptionDto,
    platform: String?,
    selected: Boolean,
    enabled: Boolean,
    onClick: () -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val nativelySupported = option.canDownloadNativelyOnAndroid(platform)

    val badgePair: Pair<String, Color>? = when {
        option.requiresLogin -> "需登录" to c.warning
        option.requiresVip -> "需大会员" to Color(0xFFD97706)
        option.isProgressive -> "免组件直下" to c.success
        nativelySupported -> "手机端合流" to scheme.primary
        else -> "需桌面端组件" to scheme.onSurfaceVariant
    }

    val metaText = listOfNotNull(
        option.codec?.takeIf { it.isNotBlank() },
        option.fps?.takeIf { it >= 48 }?.let { "${it}fps" },
        option.fileSizeBytes?.takeIf { it > 0L }?.let { "约 ${formatVideoSizeBytes(it)}" }
    ).joinToString("  ")

    Surface(
        shape = M3Radii.MediumShape,
        color = when {
            selected -> scheme.primaryContainer.copy(alpha = if (c.isDark) 0.42f else 0.55f)
            else -> if (c.isDark) scheme.surfaceContainer else scheme.surfaceContainerLowest
        },
        modifier = Modifier
            .fillMaxWidth()
            .alpha(if (nativelySupported || option.requiresLogin) 1f else 0.68f)
            .border(
                width = if (selected) 1.5.dp else 0.5.dp,
                color = if (selected) scheme.primary else scheme.outlineVariant,
                shape = M3Radii.MediumShape
            )
            .clip(M3Radii.MediumShape)
            .clickable(enabled = enabled, onClick = onClick)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 11.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(20.dp)
                    .clip(CircleShape)
                    .background(if (selected) scheme.primary else Color.Transparent)
                    .border(
                        width = if (selected) 0.dp else 1.5.dp,
                        color = if (selected) Color.Transparent else scheme.outline,
                        shape = CircleShape
                    )
            ) {
                if (selected) {
                    Icon(
                        imageVector = Icons.Rounded.Check,
                        contentDescription = null,
                        tint = scheme.onPrimary,
                        modifier = Modifier.size(13.dp)
                    )
                }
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
                        text = option.label,
                        style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                        color = scheme.onSurface,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    if (option.requiresLogin || option.requiresVip) {
                        Icon(
                            imageVector = Icons.Rounded.Lock,
                            contentDescription = null,
                            tint = c.warning,
                            modifier = Modifier.size(13.dp)
                        )
                    }
                }
                if (metaText.isNotBlank()) {
                    Text(
                        text = metaText,
                        style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                        color = scheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }

            if (badgePair != null) {
                Surface(
                    shape = CircleShape,
                    color = badgePair.second.copy(alpha = if (c.isDark) 0.22f else 0.13f)
                ) {
                    Text(
                        text = badgePair.first,
                        style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.Medium),
                        color = badgePair.second,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp)
                    )
                }
            }
        }
    }
}

/**
 * Full-screen in-app cookie sign-in dialog strictly scoped to `bilibili` and `douyin`.
 * Google / YouTube login via embedded WebView is explicitly forbidden on Android.
 */
@SuppressLint("SetJavaScriptEnabled")
@Composable
internal fun VideoPlatformCookieLoginDialog(
    platform: String,
    store: CharkleAppStore,
    onDismiss: () -> Unit,
    onSignedIn: (com.charkle.android.core.VideoPlatformAccountStatusDto) -> Unit
) {
    if (platform != "bilibili" && platform != "douyin") return

    val scheme = MaterialTheme.colorScheme
    val coroutineScope = rememberCoroutineScope()
    val platformTitle = if (platform == "bilibili") "登录 Bilibili" else "登录抖音"
    val startUrl = if (platform == "bilibili") {
        "https://passport.bilibili.com/login"
    } else {
        "https://www.douyin.com/"
    }

    var progress by remember { mutableIntStateOf(0) }
    var currentUrl by remember { mutableStateOf(startUrl) }
    var verifying by remember { mutableStateOf(false) }
    var statusHint by remember { mutableStateOf("完成登录后将自动校验并加密保存会话") }
    var webViewRef by remember { mutableStateOf<WebView?>(null) }
    var destroyed by remember { mutableStateOf(false) }
    var completed by remember { mutableStateOf(false) }

    val latestOnSignedIn by rememberUpdatedState(onSignedIn)

    fun readPlatformCookieHeader(extraUrl: String? = null): String = runCatching {
        val cm = CookieManager.getInstance()
        cm.flush()
        val urls = buildList {
            if (!extraUrl.isNullOrBlank() && extraUrl.startsWith("https://", ignoreCase = true)) {
                add(extraUrl)
            }
            if (platform == "bilibili") {
                add("https://www.bilibili.com/")
                add("https://m.bilibili.com/")
                add("https://api.bilibili.com/")
                add("https://passport.bilibili.com/")
            } else {
                add("https://www.douyin.com/")
                add("https://m.douyin.com/")
                add("https://www.iesdouyin.com/")
            }
        }.distinct()

        val merged = LinkedHashMap<String, String>()
        for (url in urls) {
            val raw = cm.getCookie(url).orEmpty()
            if (raw.isBlank()) continue
            raw.split(';').forEach { segment ->
                val idx = segment.indexOf('=')
                if (idx <= 0) return@forEach
                val k = segment.substring(0, idx).trim()
                val v = segment.substring(idx + 1).trim()
                if (k.isNotEmpty() && v.isNotEmpty()) {
                    merged[k] = v
                }
            }
        }
        merged.entries.joinToString("; ") { "${it.key}=${it.value}" }
    }.getOrDefault("")

    fun hasAuthCookieHint(header: String): Boolean {
        return if (platform == "bilibili") {
            header.contains("SESSDATA=", ignoreCase = false)
        } else {
            header.contains("sessionid=", ignoreCase = true) ||
                header.contains("passport_csrf_token=", ignoreCase = true)
        }
    }

    fun verifyAndSaveCookies(extraUrl: String?, manual: Boolean) {
        if (verifying || completed) return
        val header = readPlatformCookieHeader(extraUrl)
        if (header.isBlank() || (!manual && !hasAuthCookieHint(header))) {
            if (manual) {
                statusHint = "尚未检测到登录凭据，请先在页面中完成登录"
            }
            return
        }
        verifying = true
        statusHint = "正在校验账号会话并加密保存…"
        coroutineScope.launch {
            try {
                val status = withContext(Dispatchers.IO) {
                    store.saveVideoPlatformCookies(platform, header)
                }
                if (status.signedIn) {
                    completed = true
                    latestOnSignedIn(status)
                } else if (manual) {
                    statusHint = "尚未检测到有效登录状态，请确认已完成登录后重试"
                }
            } catch (err: Throwable) {
                if (manual) {
                    statusHint = err.message?.takeIf { it.isNotBlank() } ?: "校验登录状态失败，请稍后重试"
                }
            } finally {
                verifying = false
            }
        }
    }

    DisposableEffect(Unit) {
        onDispose {
            val view = webViewRef
            if (view != null && !destroyed) {
                destroyed = true
                tearDownCookieWebView(view)
                webViewRef = null
            }
        }
    }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(
            usePlatformDefaultWidth = false,
            decorFitsSystemWindows = false
        )
    ) {
        Surface(
            color = scheme.background,
            modifier = Modifier.fillMaxSize()
        ) {
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .statusBarsPadding()
                    .navigationBarsPadding()
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 8.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    IconButton(onClick = onDismiss) {
                        Icon(
                            imageVector = Icons.Rounded.Close,
                            contentDescription = "关闭登录窗口",
                            tint = scheme.onSurface
                        )
                    }
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = platformTitle,
                            style = MaterialTheme.typography.titleSmall,
                            color = scheme.onSurface,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        Text(
                            text = statusHint,
                            style = MaterialTheme.typography.labelSmall,
                            color = scheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    FluentButton(
                        onClick = { verifyAndSaveCookies(currentUrl, manual = true) },
                        enabled = !verifying,
                        variant = FluentButtonVariant.Accent,
                        size = FluentButtonSize.Xs
                    ) {
                        Text(if (verifying) "校验中…" else "完成登录", style = MaterialTheme.typography.labelMedium)
                    }
                }

                if (progress in 1..99 || verifying) {
                    M3ExpressiveProgressBar(
                        progress = if (verifying) null else progress / 100f
                    )
                }

                AndroidView(
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f),
                    factory = { ctx ->
                        WebView(ctx).apply {
                            val cm = CookieManager.getInstance()
                            cm.setAcceptCookie(true)
                            cm.setAcceptThirdPartyCookies(this, true)
                            settings.javaScriptEnabled = true
                            settings.domStorageEnabled = true
                            settings.userAgentString = MOBILE_CHROME_UA
                            webChromeClient = object : WebChromeClient() {
                                override fun onProgressChanged(view: WebView?, newProgress: Int) {
                                    super.onProgressChanged(view, newProgress)
                                    progress = newProgress
                                }
                            }
                            webViewClient = object : WebViewClient() {
                                override fun onPageFinished(view: WebView?, url: String?) {
                                    super.onPageFinished(view, url)
                                    if (!url.isNullOrBlank()) currentUrl = url
                                    runCatching { CookieManager.getInstance().flush() }
                                    verifyAndSaveCookies(url, manual = false)
                                }
                            }
                            webViewRef = this
                            loadUrl(startUrl)
                        }
                    },
                    onRelease = { view ->
                        if (!destroyed) {
                            destroyed = true
                            tearDownCookieWebView(view)
                            webViewRef = null
                        }
                    }
                )
            }
        }
    }
}

private fun tearDownCookieWebView(view: WebView) {
    runCatching {
        view.stopLoading()
        view.onPause()
        view.loadUrl("about:blank")
        view.clearHistory()
        view.removeAllViews()
        (view.parent as? ViewGroup)?.removeView(view)
        view.destroy()
    }
}

internal fun formatVideoSizeBytes(bytes: Long): String {
    if (bytes < 1024L) return "$bytes B"
    val kb = bytes / 1024.0
    if (kb < 1024.0) return String.format(Locale.US, "%.1f KB", kb)
    val mb = kb / 1024.0
    if (mb < 1024.0) return String.format(Locale.US, "%.1f MB", mb)
    return String.format(Locale.US, "%.2f GB", mb / 1024.0)
}
