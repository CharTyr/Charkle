package com.charkle.android.ui.detail

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.CompareArrows
import androidx.compose.material.icons.rounded.ArrowDropDown
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import com.charkle.android.core.AssetDto
import com.charkle.android.core.isAlphaCapableMediaAsset
import com.charkle.android.core.sortedVersionStack
import com.charkle.android.designsystem.FluentButton
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.FluentButtonVariant
import com.charkle.android.designsystem.FluentIconButton
import com.charkle.android.designsystem.FluentSpinner
import com.charkle.android.designsystem.LocalCharkleFluentColors
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.fluentCardBorder
import com.charkle.android.designsystem.fluentCheckerboardBackground
import com.charkle.android.designsystem.rememberAssetPreviewFile
import com.charkle.android.store.CharkleAppStore
import kotlin.math.roundToInt

/**
 * Side-by-Side (`并排`) & Interactive Curtain Wipe (`卷帘`) visual version comparison for
 * multi-version images, animated images, and design files. Mirrors Windows `VisualVersionCompare.tsx`.
 */
@Composable
fun VisualVersionCompareStage(
    siblings: List<AssetDto>,
    initialBaseId: String,
    initialTargetId: String,
    store: CharkleAppStore,
    onExitCompare: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val ordered = remember(siblings) { sortedVersionStack(siblings) }

    var baseId by remember(initialBaseId, ordered) {
        mutableStateOf(
            ordered.firstOrNull { it.id.equals(initialBaseId, ignoreCase = true) }?.id
                ?: ordered.firstOrNull()?.id.orEmpty()
        )
    }
    var targetId by remember(initialTargetId, ordered) {
        mutableStateOf(
            ordered.firstOrNull { it.id.equals(initialTargetId, ignoreCase = true) }?.id
                ?: ordered.lastOrNull()?.id.orEmpty()
        )
    }
    var compareMode by remember { mutableStateOf("curtain") } // "sideBySide" | "curtain"
    var curtainRatio by remember { mutableFloatStateOf(0.5f) }

    val baseAsset = ordered.firstOrNull { it.id.equals(baseId, ignoreCase = true) } ?: ordered.firstOrNull()
    val targetAsset = ordered.firstOrNull { it.id.equals(targetId, ignoreCase = true) } ?: ordered.lastOrNull()
    if (baseAsset == null || targetAsset == null) {
        Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Text("暂无可对比版本", style = MaterialTheme.typography.bodyMedium, color = c.textSecondary)
        }
        return
    }

    val baseFile = rememberAssetPreviewFile(
        store = store,
        assetId = baseAsset.id,
        updatedAt = baseAsset.updatedAt,
        upgradeToOriginal = true
    )
    val targetFile = rememberAssetPreviewFile(
        store = store,
        assetId = targetAsset.id,
        updatedAt = targetAsset.updatedAt,
        upgradeToOriginal = true
    )

    val baseTag = baseAsset.richMetadata?.versionStack?.displayVersionTag ?: "v1"
    val targetTag = targetAsset.richMetadata?.versionStack?.displayVersionTag ?: "v2"
    val isAlpha = isAlphaCapableMediaAsset(baseAsset) || isAlphaCapableMediaAsset(targetAsset)
    val stageBg = if (c.isDark) Color(0xFF141518) else Color(0xFFF5F5F6)

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(stageBg)
            .statusBarsPadding()
            .navigationBarsPadding()
    ) {
        // Unified Compare Header
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(c.elevatedSurface)
                .padding(horizontal = 10.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            FluentButton(
                onClick = onExitCompare,
                variant = FluentButtonVariant.Subtle,
                size = FluentButtonSize.Sm
            ) {
                Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "返回单图", modifier = Modifier.size(16.dp))
                Text("返回", style = MaterialTheme.typography.labelMedium)
            }

            VersionDropdownPill(
                label = baseTag,
                siblings = ordered,
                selectedId = baseAsset.id,
                onSelect = { baseId = it }
            )

            FluentIconButton(
                icon = Icons.Rounded.SwapHoriz,
                contentDescription = "交换对比版本",
                onClick = {
                    val prevBase = baseId
                    baseId = targetId
                    targetId = prevBase
                },
                iconSize = 16.dp,
                buttonSize = 28.dp
            )

            VersionDropdownPill(
                label = targetTag,
                siblings = ordered,
                selectedId = targetAsset.id,
                onSelect = { targetId = it }
            )

            Spacer(Modifier.weight(1f))

            // Monochromatic Side-by-Side / Curtain Segmented Switch
            Row(
                modifier = Modifier
                    .clip(CircleShape)
                    .background(c.subtleSurface)
                    .border(0.75.dp, c.strokeDivider, CircleShape)
                    .padding(2.dp),
                horizontalArrangement = Arrangement.spacedBy(2.dp)
            ) {
                listOf("curtain" to "卷帘", "sideBySide" to "并排").forEach { (key, text) ->
                    val selected = compareMode == key
                    Box(
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(if (selected) c.elevatedSurface else Color.Transparent)
                            .clickable { compareMode = key }
                            .padding(horizontal = 10.dp, vertical = 5.dp)
                    ) {
                        Text(
                            text = text,
                            style = MaterialTheme.typography.labelSmall.copy(
                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal
                            ),
                            color = if (selected) c.textPrimary else c.textSecondary
                        )
                    }
                }
            }
        }

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(0.75.dp)
                .background(c.strokeDivider)
        )

        // Comparison Canvas
        if (compareMode == "sideBySide") {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f)
                    .padding(12.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                CompareImagePane(
                    badge = "$baseTag 旧版",
                    subtitle = baseAsset.title,
                    file = baseFile,
                    isAlpha = isAlpha,
                    modifier = Modifier.weight(1f).fillMaxHeight()
                )
                CompareImagePane(
                    badge = "$targetTag 新版",
                    subtitle = targetAsset.title,
                    file = targetFile,
                    isAlpha = isAlpha,
                    modifier = Modifier.weight(1f).fillMaxHeight()
                )
            }
        } else {
            BoxWithConstraints(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f)
                    .padding(12.dp)
                    .clip(M3Radii.LargeShape)
                    .background(c.elevatedSurface, M3Radii.LargeShape)
                    .fluentCardBorder(M3Radii.LargeShape)
                    .pointerInput(Unit) {
                        detectHorizontalDragGestures { change, _ ->
                            change.consume()
                            if (size.width > 0) {
                                curtainRatio = (change.position.x / size.width.toFloat()).coerceIn(0.04f, 0.96f)
                            }
                        }
                    }
            ) {
                val widthPx = with(LocalDensity.current) { maxWidth.toPx() }
                val dividerX = (widthPx * curtainRatio).roundToInt()

                if (baseFile == null || targetFile == null) {
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        FluentSpinner(size = 28.dp)
                    }
                } else {
                    // Underlying Target (Right side)
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .then(if (isAlpha) Modifier.fluentCheckerboardBackground(10.dp) else Modifier),
                        contentAlignment = Alignment.Center
                    ) {
                        AsyncImage(
                            model = targetFile,
                            contentDescription = targetAsset.title,
                            contentScale = ContentScale.Fit,
                            modifier = Modifier.fillMaxSize()
                        )
                    }

                    // Clipped Base (Left side)
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .drawWithContent {
                                clipRect(right = size.width * curtainRatio) {
                                    this@drawWithContent.drawContent()
                                }
                            }
                            .then(if (isAlpha) Modifier.fluentCheckerboardBackground(10.dp) else Modifier),
                        contentAlignment = Alignment.Center
                    ) {
                        AsyncImage(
                            model = baseFile,
                            contentDescription = baseAsset.title,
                            contentScale = ContentScale.Fit,
                            modifier = Modifier.fillMaxSize()
                        )
                    }

                    // Divider Hairline & Handle
                    Box(
                        modifier = Modifier
                            .offset { IntOffset(dividerX - 1, 0) }
                            .width(2.dp)
                            .fillMaxHeight()
                            .background(Color.White.copy(alpha = 0.92f))
                    )
                    Surface(
                        shape = CircleShape,
                        color = scheme.surfaceContainerHigh,
                        shadowElevation = 4.dp,
                        modifier = Modifier
                            .align(Alignment.CenterStart)
                            .offset { IntOffset((dividerX - 40).coerceAtLeast(0), 0) }
                            .size(34.dp)
                            .border(1.dp, scheme.outlineVariant, CircleShape)
                    ) {
                        Box(contentAlignment = Alignment.Center) {
                            Icon(
                                imageVector = Icons.AutoMirrored.Rounded.CompareArrows,
                                contentDescription = "拖动卷帘",
                                tint = scheme.onSurface,
                                modifier = Modifier.size(18.dp)
                            )
                        }
                    }

                    // Corner Labels
                    Surface(
                        shape = CircleShape,
                        color = Color.Black.copy(alpha = 0.64f),
                        modifier = Modifier
                            .align(Alignment.TopStart)
                            .padding(10.dp)
                    ) {
                        Text(
                            text = baseTag,
                            style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                            color = Color.White,
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                        )
                    }
                    Surface(
                        shape = CircleShape,
                        color = Color.Black.copy(alpha = 0.64f),
                        modifier = Modifier
                            .align(Alignment.TopEnd)
                            .padding(10.dp)
                    ) {
                        Text(
                            text = targetTag,
                            style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                            color = Color.White,
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun CompareImagePane(
    badge: String,
    subtitle: String,
    file: java.io.File?,
    isAlpha: Boolean,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    Column(
        modifier = modifier
            .clip(M3Radii.MediumShape)
            .background(c.elevatedSurface, M3Radii.MediumShape)
            .fluentCardBorder(M3Radii.MediumShape)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 10.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Surface(shape = CircleShape, color = c.subtleSurface) {
                Text(
                    text = badge,
                    style = MaterialTheme.typography.labelSmall.copy(fontFamily = FontFamily.Monospace),
                    color = c.textPrimary,
                    modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
                )
            }
            Text(
                text = subtitle,
                style = MaterialTheme.typography.labelSmall,
                color = c.textSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f)
                .then(if (isAlpha) Modifier.fluentCheckerboardBackground(10.dp) else Modifier),
            contentAlignment = Alignment.Center
        ) {
            if (file != null) {
                AsyncImage(
                    model = file,
                    contentDescription = subtitle,
                    contentScale = ContentScale.Fit,
                    modifier = Modifier.fillMaxSize().padding(6.dp)
                )
            } else {
                FluentSpinner(size = 22.dp)
            }
        }
    }
}

@Composable
internal fun VersionDropdownPill(
    label: String,
    siblings: List<AssetDto>,
    selectedId: String,
    onSelect: (String) -> Unit
) {
    val c = LocalCharkleFluentColors.current
    var expanded by remember { mutableStateOf(false) }

    Box {
        Row(
            modifier = Modifier
                .clip(CircleShape)
                .background(c.subtleSurface)
                .border(0.75.dp, c.strokeDivider, CircleShape)
                .clickable { expanded = true }
                .padding(start = 10.dp, end = 6.dp, top = 5.dp, bottom = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelMedium.copy(
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.SemiBold
                ),
                color = c.textPrimary
            )
            Icon(
                imageVector = Icons.Rounded.ArrowDropDown,
                contentDescription = "选择版本",
                tint = c.textSecondary,
                modifier = Modifier.size(16.dp)
            )
        }

        DropdownMenu(
            expanded = expanded,
            onDismissRequest = { expanded = false }
        ) {
            siblings.asReversed().forEach { sib ->
                val ver = sib.richMetadata?.versionStack?.displayVersionTag ?: "v1"
                val isPrimary = sib.richMetadata?.versionStack?.isPinnedPrimary == true
                DropdownMenuItem(
                    text = {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Text(
                                text = ver,
                                style = MaterialTheme.typography.labelMedium.copy(
                                    fontFamily = FontFamily.Monospace,
                                    fontWeight = if (sib.id.equals(selectedId, ignoreCase = true)) {
                                        FontWeight.Bold
                                    } else {
                                        FontWeight.Medium
                                    }
                                )
                            )
                            Text(
                                text = sib.title,
                                style = MaterialTheme.typography.bodySmall,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f, fill = false)
                            )
                            if (isPrimary) {
                                Text(
                                    text = "主版",
                                    style = MaterialTheme.typography.labelSmall,
                                    color = c.accent
                                )
                            }
                        }
                    },
                    onClick = {
                        expanded = false
                        onSelect(sib.id)
                    }
                )
            }
        }
    }
}
