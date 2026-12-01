@file:OptIn(ExperimentalMaterial3Api::class, ExperimentalMaterial3ExpressiveApi::class)

package com.charkle.android.designsystem

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Explore
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.WarningAmber
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.FloatingActionButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.LinearWavyProgressIndicator
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.NavigationRailItemDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.WavyProgressIndicatorDefaults
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.charkle.android.store.AppToastTone

data class M3NavDestination(
    val id: String,
    val label: String,
    val duotoneIconName: String,
    val calmCount: Int = 0
)

/**
 * Compact, non-blocking vertical edge veil that softly separates floating bottom docks from
 * scrolling content underneath without cutting card edges abruptly behind pill shells.
 */
@Composable
fun m3BottomDockScrimBrush(
    baseColor: Color = MaterialTheme.colorScheme.background
): Brush {
    val isDark = LocalCharkleFluentColors.current.isDark
    return remember(baseColor, isDark) {
        Brush.verticalGradient(
            0.00f to Color.Transparent,
            0.30f to baseColor.copy(alpha = if (isDark) 0.56f else 0.52f),
            0.70f to baseColor.copy(alpha = if (isDark) 0.88f else 0.86f),
            1.00f to baseColor.copy(alpha = if (isDark) 0.96f else 0.95f)
        )
    }
}

/**
 * Layered Material 3 Expressive floating dock shell with:
 * - Soft directional studio elevation shadow
 * - Subtle top-lit tonal vertical surface sheen separating the dock cleanly from neutral canvases
 * - Crisp outer silhouette hairline + concentric inner top specular rim for tactile depth
 */
@Composable
fun M3FloatingDockSurface(
    modifier: Modifier = Modifier,
    shape: Shape = CircleShape,
    shadowElevation: Dp = 12.dp,
    content: @Composable BoxScope.() -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme

    val fillBrush = remember(
        c.isDark,
        scheme.surfaceContainerLowest,
        scheme.surfaceContainerLow,
        scheme.surfaceContainer,
        scheme.surfaceContainerHigh,
        scheme.surfaceContainerHighest
    ) {
        if (c.isDark) {
            Brush.verticalGradient(
                colors = listOf(
                    lerp(scheme.surfaceContainerHigh, scheme.surfaceContainerHighest, 0.55f).copy(alpha = 0.96f),
                    lerp(scheme.surfaceContainer, scheme.surfaceContainerLow, 0.42f).copy(alpha = 0.97f)
                )
            )
        } else {
            Brush.verticalGradient(
                colors = listOf(
                    scheme.surfaceContainerLowest.copy(alpha = 0.98f),
                    lerp(scheme.surfaceContainerLowest, scheme.surfaceContainer, 0.58f).copy(alpha = 0.96f)
                )
            )
        }
    }

    val outerRimBrush = remember(c.isDark, scheme.outlineVariant, scheme.outline) {
        if (c.isDark) {
            Brush.verticalGradient(
                colors = listOf(
                    Color.White.copy(alpha = 0.17f),
                    Color.White.copy(alpha = 0.05f)
                )
            )
        } else {
            Brush.verticalGradient(
                colors = listOf(
                    scheme.outlineVariant.copy(alpha = 0.65f),
                    scheme.outline.copy(alpha = 0.30f)
                )
            )
        }
    }

    val innerTopSheenBrush = remember(c.isDark) {
        if (c.isDark) {
            Brush.verticalGradient(
                0.0f to Color.White.copy(alpha = 0.11f),
                0.48f to Color.Transparent,
                1.0f to Color.Transparent
            )
        } else {
            Brush.verticalGradient(
                0.0f to Color.White.copy(alpha = 0.92f),
                0.52f to Color.Transparent,
                1.0f to Color.Transparent
            )
        }
    }

    val ambientShadow = if (c.isDark) Color.Black.copy(alpha = 0.60f) else Color(0xFF1A202C).copy(alpha = 0.24f)
    val spotShadow = if (c.isDark) Color.Black.copy(alpha = 0.74f) else Color(0xFF1A202C).copy(alpha = 0.30f)

    Box(
        modifier = modifier
            .shadow(
                elevation = shadowElevation,
                shape = shape,
                clip = false,
                ambientColor = ambientShadow,
                spotColor = spotShadow
            )
            .clip(shape)
            .background(fillBrush, shape)
            .border(0.75.dp, outerRimBrush, shape)
            .padding(0.75.dp)
            .border(0.75.dp, innerTopSheenBrush, shape),
        content = content
    )
}

/**
 * Google Material 3 Expressive Thumb-Zone Bottom Bar + Morphing Capture FAB (`< 600dp`):
 * - Floating pill navigation bar (`CircleShape`, `64dp` height) + companion `+` Primary Capture FAB (`56dp`)
 * - Smoothly slides down on gallery downward scroll to maximize full-bleed artwork space
 * - Zero left-edge drawer conflict with Android 10-16 system Back gesture
 */
@Composable
fun M3FloatingNavigationBar(
    destinations: List<M3NavDestination>,
    activeId: String,
    onSelect: (String) -> Unit,
    onReselectActive: (String) -> Unit,
    onClickCapture: () -> Unit,
    visible: Boolean = true,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val reduceMotion = LocalCharkleReduceMotion.current
    val haptics = LocalHapticFeedback.current
    val scrimBrush = m3BottomDockScrimBrush(scheme.background)

    AnimatedVisibility(
        visible = visible,
        enter = slideInVertically(
            animationSpec = M3Motion.defaultSpatial(reduceMotion),
            initialOffsetY = { it }
        ) + fadeIn(animationSpec = M3Motion.fastEffects(reduceMotion)),
        exit = slideOutVertically(
            animationSpec = M3Motion.fastEffects(reduceMotion),
            targetOffsetY = { it }
        ) + fadeOut(animationSpec = M3Motion.fastEffects(reduceMotion)),
        modifier = modifier
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .background(scrimBrush)
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .navigationBarsPadding()
                    .padding(start = 16.dp, end = 16.dp, top = 16.dp, bottom = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally)
            ) {
                // Left Expressive Layered Pill Navigation Capsule
                M3FloatingDockSurface(
                    shape = CircleShape,
                    shadowElevation = 10.dp,
                    modifier = Modifier
                        .weight(1f, fill = false)
                        .widthIn(max = 420.dp)
                        .height(62.dp)
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxHeight()
                            .padding(horizontal = 5.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        destinations.forEach { dest ->
                            val selected = dest.id == activeId
                            val pillBg by animateColorAsState(
                                targetValue = if (selected) scheme.secondaryContainer else Color.Transparent,
                                animationSpec = M3Motion.fastEffects(reduceMotion),
                                label = "m3NavPillBg"
                            )
                            val pillRim by animateColorAsState(
                                targetValue = if (selected) {
                                    scheme.primary.copy(alpha = if (c.isDark) 0.24f else 0.16f)
                                } else {
                                    Color.Transparent
                                },
                                animationSpec = M3Motion.fastEffects(reduceMotion),
                                label = "m3NavPillRim"
                            )
                            val labelColor by animateColorAsState(
                                targetValue = if (selected) scheme.onSecondaryContainer else scheme.onSurfaceVariant,
                                animationSpec = M3Motion.fastEffects(reduceMotion),
                                label = "m3NavLabel"
                            )

                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .weight(1f)
                                    .fillMaxHeight()
                                    .clip(CircleShape)
                                    .background(pillBg, CircleShape)
                                    .border(0.6.dp, pillRim, CircleShape)
                                    .semantics {
                                        this.selected = selected
                                        this.contentDescription = dest.label
                                    }
                                    .clickable(role = Role.Tab) {
                                        if (selected) {
                                            onReselectActive(dest.id)
                                        } else {
                                            onSelect(dest.id)
                                        }
                                    }
                                    .padding(horizontal = 4.dp)
                            ) {
                                Column(
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.spacedBy(2.dp)
                                ) {
                                    Box(contentAlignment = Alignment.TopEnd) {
                                        CharkleDuotoneIcon(
                                            name = dest.duotoneIconName,
                                            contentDescription = null,
                                            active = selected,
                                            modifier = Modifier.size(19.dp)
                                        )
                                        if (dest.calmCount > 0) {
                                            Box(
                                                modifier = Modifier
                                                    .padding(start = 16.dp)
                                                    .clip(CircleShape)
                                                    .background(
                                                        if (selected) scheme.primary else scheme.surfaceContainerHighest
                                                    )
                                                    .padding(horizontal = 4.dp, vertical = 0.5.dp)
                                            ) {
                                                Text(
                                                    text = if (dest.calmCount > 99) "99+" else dest.calmCount.toString(),
                                                    style = MaterialTheme.typography.labelSmall,
                                                    color = if (selected) scheme.onPrimary else scheme.onSurfaceVariant,
                                                    maxLines = 1
                                                )
                                            }
                                        }
                                    }
                                    Text(
                                        text = dest.label,
                                        style = MaterialTheme.typography.labelMedium.copy(
                                            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium
                                        ),
                                        color = labelColor,
                                        maxLines = 1,
                                        softWrap = false,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                            }
                        }
                    }
                }

                // Right Companion Morphing Primary Capture FAB (`+`)
                val fabInteraction = remember { MutableInteractionSource() }
                val fabPressed by fabInteraction.collectIsPressedAsState()
                val fabRadius by animateDpAsState(
                    targetValue = if (fabPressed) 28.dp else 18.dp,
                    animationSpec = M3Motion.fastSpatial(reduceMotion),
                    label = "m3FabRadius"
                )
                val fabScale by animateFloatAsState(
                    targetValue = if (fabPressed && !reduceMotion) 0.94f else 1f,
                    animationSpec = M3Motion.fastSpatial(reduceMotion),
                    label = "m3FabScale"
                )
                val fabShape = RoundedCornerShape(fabRadius.coerceAtLeast(0.dp))

                FloatingActionButton(
                    onClick = {
                        haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        onClickCapture()
                    },
                    interactionSource = fabInteraction,
                    shape = fabShape,
                    containerColor = scheme.primary,
                    contentColor = scheme.onPrimary,
                    elevation = FloatingActionButtonDefaults.elevation(
                        defaultElevation = 8.dp,
                        pressedElevation = 3.dp
                    ),
                    modifier = Modifier
                        .size(58.dp)
                        .graphicsLayer {
                            scaleX = fabScale
                            scaleY = fabScale
                        }
                        .border(
                            width = 0.75.dp,
                            brush = Brush.verticalGradient(
                                listOf(
                                    Color.White.copy(alpha = 0.24f),
                                    Color.Transparent
                                )
                            ),
                            shape = fabShape
                        )
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Add,
                        contentDescription = "导入与采集素材",
                        modifier = Modifier.size(26.dp)
                    )
                }
            }
        }
    }
}

/**
 * Native Material 3 Adaptive `NavigationRail` for Medium/Compact-Tablet screens (`600..839dp`)
 * and collapsed Expanded sidebars.
 */
@Composable
fun M3AdaptiveNavigationRail(
    destinations: List<M3NavDestination>,
    activeId: String,
    onSelect: (String) -> Unit,
    onClickCapture: () -> Unit,
    onOpenPinterest: () -> Unit,
    onOpenSyncStatus: () -> Unit,
    onOpenSettings: () -> Unit,
    syncDotColor: Color,
    isSyncing: Boolean,
    headerAction: (@Composable () -> Unit)? = null,
    modifier: Modifier = Modifier
) {
    val scheme = MaterialTheme.colorScheme
    NavigationRail(
        containerColor = scheme.surfaceContainerLow,
        contentColor = scheme.onSurface,
        header = {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier.padding(top = 8.dp, bottom = 6.dp)
            ) {
                if (headerAction != null) {
                    headerAction()
                } else {
                    FluentBrandMark(size = 24.dp)
                }
                FloatingActionButton(
                    onClick = onClickCapture,
                    shape = M3Radii.MediumShape,
                    containerColor = scheme.primaryContainer,
                    contentColor = scheme.onPrimaryContainer,
                    elevation = FloatingActionButtonDefaults.elevation(defaultElevation = 1.dp),
                    modifier = Modifier.size(48.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Add,
                        contentDescription = "导入与采集素材",
                        modifier = Modifier.size(22.dp)
                    )
                }
            }
        },
        modifier = modifier
    ) {
        Spacer(Modifier.height(4.dp))
        destinations.forEach { dest ->
            val selected = dest.id == activeId
            NavigationRailItem(
                selected = selected,
                onClick = { onSelect(dest.id) },
                icon = {
                    if (dest.calmCount > 0) {
                        BadgedBox(
                            badge = {
                                Badge(
                                    containerColor = scheme.secondaryContainer,
                                    contentColor = scheme.onSecondaryContainer
                                ) {
                                    Text(
                                        text = if (dest.calmCount > 99) "99+" else dest.calmCount.toString(),
                                        style = MaterialTheme.typography.labelSmall
                                    )
                                }
                            }
                        ) {
                            CharkleDuotoneIcon(
                                name = dest.duotoneIconName,
                                contentDescription = dest.label,
                                active = selected,
                                modifier = Modifier.size(20.dp)
                            )
                        }
                    } else {
                        CharkleDuotoneIcon(
                            name = dest.duotoneIconName,
                            contentDescription = dest.label,
                            active = selected,
                            modifier = Modifier.size(20.dp)
                        )
                    }
                },
                label = {
                    Text(
                        text = dest.label,
                        style = MaterialTheme.typography.labelMedium,
                        maxLines = 1
                    )
                },
                colors = NavigationRailItemDefaults.colors(
                    selectedIconColor = scheme.onSecondaryContainer,
                    selectedTextColor = scheme.onSurface,
                    indicatorColor = scheme.secondaryContainer,
                    unselectedIconColor = scheme.onSurfaceVariant,
                    unselectedTextColor = scheme.onSurfaceVariant
                )
            )
        }

        Spacer(Modifier.weight(1f))

        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier.padding(bottom = 12.dp)
        ) {
            IconButton(onClick = onOpenPinterest) {
                Icon(
                    imageVector = Icons.Rounded.Explore,
                    contentDescription = "Pinterest 空间探索",
                    tint = scheme.onSurfaceVariant
                )
            }
            M3SyncStatusDotButton(
                dotColor = syncDotColor,
                isSyncing = isSyncing,
                onClick = onOpenSyncStatus
            )
            IconButton(onClick = onOpenSettings) {
                Icon(
                    imageVector = Icons.Rounded.Settings,
                    contentDescription = "设置",
                    tint = scheme.onSurfaceVariant
                )
            }
        }
    }
}

/**
 * M3 Expressive Connected Action Group:
 * Outer pill corners (`24dp`) + morphing inner `6dp -> 18dp` corners on press/active selection.
 */
data class M3ConnectedAction(
    val id: String,
    val label: String? = null,
    val icon: ImageVector? = null,
    val contentDescription: String,
    val active: Boolean = false,
    val destructive: Boolean = false,
    val enabled: Boolean = true,
    val onClick: () -> Unit
)

@Composable
fun M3ConnectedButtonGroup(
    actions: List<M3ConnectedAction>,
    modifier: Modifier = Modifier,
    itemHeight: Dp = 44.dp
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val reduceMotion = LocalCharkleReduceMotion.current

    Row(
        modifier = modifier,
        horizontalArrangement = Arrangement.spacedBy(3.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        actions.forEachIndexed { index, item ->
            val interaction = remember { MutableInteractionSource() }
            val pressed by interaction.collectIsPressedAsState()
            val shape = M3Radii.connectedButtonShape(
                index = index,
                count = actions.size,
                activeOrPressed = item.active || pressed
            )
            val pressScale by animateFloatAsState(
                targetValue = if (pressed && item.enabled && !reduceMotion) 0.96f else 1f,
                animationSpec = M3Motion.fastSpatial(reduceMotion),
                label = "connectedScale"
            )
            val neutralBg = if (c.isDark) {
                scheme.surfaceContainerHighest.copy(alpha = 0.78f)
            } else {
                lerp(scheme.surfaceContainer, scheme.secondaryContainer, 0.26f)
            }
            val bg by animateColorAsState(
                targetValue = when {
                    item.destructive -> scheme.errorContainer.copy(alpha = if (c.isDark) 0.90f else 0.86f)
                    item.active -> scheme.primary
                    else -> neutralBg
                },
                animationSpec = M3Motion.fastEffects(reduceMotion),
                label = "connectedBg"
            )
            val fg by animateColorAsState(
                targetValue = when {
                    item.destructive -> scheme.onErrorContainer
                    item.active -> scheme.onPrimary
                    else -> scheme.onSurface
                },
                animationSpec = M3Motion.fastEffects(reduceMotion),
                label = "connectedFg"
            )

            val elevatedShadowMod = if (item.active && item.enabled) {
                Modifier.shadow(
                    elevation = if (pressed) 1.dp else 4.dp,
                    shape = shape,
                    clip = false,
                    ambientColor = scheme.primary.copy(alpha = if (c.isDark) 0.42f else 0.28f),
                    spotColor = scheme.primary.copy(alpha = if (c.isDark) 0.56f else 0.42f)
                )
            } else {
                Modifier
            }
            val topSheenMod = if (item.active) {
                Modifier.background(
                    brush = Brush.verticalGradient(
                        listOf(
                            Color.White.copy(alpha = if (c.isDark) 0.14f else 0.20f),
                            Color.Transparent
                        )
                    ),
                    shape = shape
                )
            } else {
                Modifier
            }
            val rimMod = when {
                item.active -> Modifier.border(
                    width = 0.6.dp,
                    brush = Brush.verticalGradient(
                        listOf(
                            Color.White.copy(alpha = if (c.isDark) 0.24f else 0.34f),
                            Color.Transparent
                        )
                    ),
                    shape = shape
                )
                item.destructive -> Modifier.border(
                    width = 0.5.dp,
                    color = scheme.error.copy(alpha = if (c.isDark) 0.28f else 0.18f),
                    shape = shape
                )
                else -> Modifier.border(
                    width = 0.5.dp,
                    color = scheme.outlineVariant.copy(alpha = if (c.isDark) 0.46f else 0.72f),
                    shape = shape
                )
            }

            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .graphicsLayer {
                        scaleX = pressScale
                        scaleY = pressScale
                    }
                    .alpha(if (item.enabled) 1f else 0.42f)
                    .height(itemHeight)
                    .defaultMinSize(minWidth = if (item.label.isNullOrBlank()) 46.dp else 56.dp)
                    .then(elevatedShadowMod)
                    .clip(shape)
                    .background(bg, shape)
                    .then(topSheenMod)
                    .then(rimMod)
                    .semantics {
                        this.contentDescription = item.contentDescription
                        this.selected = item.active
                    }
                    .clickable(
                        enabled = item.enabled,
                        interactionSource = interaction,
                        indication = ripple(),
                        role = Role.Button,
                        onClick = item.onClick
                    )
                    .padding(horizontal = if (item.label.isNullOrBlank()) 12.dp else 14.dp)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    if (item.icon != null) {
                        Icon(
                            imageVector = item.icon,
                            contentDescription = null,
                            tint = fg,
                            modifier = Modifier.size(19.dp)
                        )
                    }
                    if (!item.label.isNullOrBlank()) {
                        Text(
                            text = item.label,
                            style = MaterialTheme.typography.labelLarge.copy(
                                fontWeight = if (item.active) FontWeight.SemiBold else FontWeight.Medium
                            ),
                            color = fg,
                            maxLines = 1,
                            softWrap = false
                        )
                    }
                }
            }
        }
    }
}

/**
 * M3 Expressive Segmented Card Column (`20dp` outer corners, `4dp` inner corners, `2dp` vertical gap).
 */
@Composable
fun M3SegmentedCardGroup(
    title: String? = null,
    caption: String? = null,
    action: (@Composable () -> Unit)? = null,
    modifier: Modifier = Modifier,
    items: List<@Composable () -> Unit>
) {
    val scheme = MaterialTheme.colorScheme
    val c = LocalCharkleFluentColors.current

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        if (!title.isNullOrBlank() || action != null) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.weight(1f)
                ) {
                    if (!title.isNullOrBlank()) {
                        Text(
                            text = title,
                            style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
                            color = scheme.primary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    if (!caption.isNullOrBlank()) {
                        Text(
                            text = caption,
                            style = MaterialTheme.typography.bodySmall,
                            color = scheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
                action?.invoke()
            }
        }

        Column(
            modifier = Modifier.fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            val itemSurface = if (c.isDark) scheme.surfaceContainer else scheme.surfaceContainerLowest
            items.forEachIndexed { index, itemContent ->
                val itemShape = M3Radii.segmentedItemShape(index = index, count = items.size)
                Surface(
                    shape = itemShape,
                    color = itemSurface,
                    contentColor = scheme.onSurface,
                    modifier = Modifier
                        .fillMaxWidth()
                        .border(0.5.dp, scheme.outlineVariant, itemShape)
                ) {
                    itemContent()
                }
            }
        }
    }
}

@Composable
fun M3SyncStatusDotButton(
    dotColor: Color,
    isSyncing: Boolean,
    onClick: () -> Unit,
    summaryLabel: String? = null,
    modifier: Modifier = Modifier
) {
    val scheme = MaterialTheme.colorScheme
    val reduceMotion = LocalCharkleReduceMotion.current

    Surface(
        onClick = onClick,
        shape = CircleShape,
        color = scheme.surfaceContainerHigh,
        modifier = modifier.height(34.dp)
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier.padding(
                horizontal = if (summaryLabel.isNullOrBlank()) 10.dp else 12.dp
            )
        ) {
            if (isSyncing) {
                if (reduceMotion) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(14.dp),
                        strokeWidth = 2.dp,
                        color = scheme.primary
                    )
                } else {
                    LoadingIndicator(
                        modifier = Modifier.size(16.dp),
                        color = scheme.primary
                    )
                }
            } else {
                Box(
                    modifier = Modifier
                        .size(8.dp)
                        .clip(CircleShape)
                        .background(dotColor)
                )
            }
            if (!summaryLabel.isNullOrBlank()) {
                Text(
                    text = summaryLabel,
                    style = MaterialTheme.typography.labelMedium,
                    color = scheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

/**
 * M3 Expressive Wavy Progress Indicator with automatic `reduceMotion` linear fallback.
 */
@Composable
fun M3ExpressiveProgressBar(
    progress: Float?,
    modifier: Modifier = Modifier,
    color: Color = MaterialTheme.colorScheme.primary,
    trackColor: Color = MaterialTheme.colorScheme.surfaceContainerHighest,
    amplitude: (progress: Float) -> Float = WavyProgressIndicatorDefaults.indicatorAmplitude,
    wavelength: Dp = WavyProgressIndicatorDefaults.LinearDeterminateWavelength,
    waveSpeed: Dp = wavelength
) {
    val reduceMotion = LocalCharkleReduceMotion.current
    if (progress != null) {
        val clamped = progress.coerceIn(0f, 1f)
        M3ExpressiveProgressBar(
            progress = { clamped },
            modifier = modifier,
            color = color,
            trackColor = trackColor,
            amplitude = amplitude,
            wavelength = wavelength,
            waveSpeed = waveSpeed
        )
    } else {
        if (reduceMotion) {
            LinearProgressIndicator(
                modifier = modifier.fillMaxWidth(),
                color = color,
                trackColor = trackColor
            )
        } else {
            LinearWavyProgressIndicator(
                modifier = modifier.fillMaxWidth(),
                color = color,
                trackColor = trackColor,
                wavelength = wavelength,
                waveSpeed = waveSpeed
            )
        }
    }
}

/**
 * Lambda-driven determinate M3 Expressive Wavy Progress Indicator for smooth 60fps playback
 * without forcing parent recomposition on every frame.
 */
@Composable
fun M3ExpressiveProgressBar(
    progress: () -> Float,
    modifier: Modifier = Modifier,
    color: Color = MaterialTheme.colorScheme.primary,
    trackColor: Color = MaterialTheme.colorScheme.surfaceContainerHighest,
    amplitude: (progress: Float) -> Float = WavyProgressIndicatorDefaults.indicatorAmplitude,
    wavelength: Dp = WavyProgressIndicatorDefaults.LinearDeterminateWavelength,
    waveSpeed: Dp = wavelength
) {
    val reduceMotion = LocalCharkleReduceMotion.current
    if (reduceMotion) {
        LinearProgressIndicator(
            progress = { progress().coerceIn(0f, 1f) },
            modifier = modifier.fillMaxWidth(),
            color = color,
            trackColor = trackColor
        )
    } else {
        LinearWavyProgressIndicator(
            progress = { progress().coerceIn(0f, 1f) },
            modifier = modifier.fillMaxWidth(),
            color = color,
            trackColor = trackColor,
            amplitude = amplitude,
            wavelength = wavelength,
            waveSpeed = waveSpeed
        )
    }
}

/**
 * M3 Expressive Floating Pill Snackbar Banner (supports Undo / Action & semantic status icon).
 */
@Composable
fun M3ExpressiveSnackbar(
    message: String,
    tone: AppToastTone = AppToastTone.Info,
    actionLabel: String? = null,
    onAction: (() -> Unit)? = null,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val (icon, iconTint) = when (tone) {
        AppToastTone.Success -> Icons.Rounded.CheckCircle to c.success
        AppToastTone.Warning -> Icons.Rounded.WarningAmber to c.warning
        AppToastTone.Error -> Icons.Rounded.ErrorOutline to c.danger
        AppToastTone.Info -> Icons.Rounded.Info to scheme.inversePrimary
    }

    Surface(
        shape = M3Radii.LargeShape,
        color = scheme.inverseSurface,
        contentColor = scheme.inverseOnSurface,
        shadowElevation = 8.dp,
        modifier = modifier.widthIn(min = 240.dp, max = 460.dp)
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.padding(start = 16.dp, end = 8.dp, top = 8.dp, bottom = 8.dp)
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = iconTint,
                modifier = Modifier.size(20.dp)
            )
            Text(
                text = message,
                style = MaterialTheme.typography.bodyMedium,
                color = scheme.inverseOnSurface,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false)
            )
            if (!actionLabel.isNullOrBlank() && onAction != null) {
                TextButton(
                    onClick = {
                        onAction()
                        onDismiss()
                    }
                ) {
                    Text(
                        text = actionLabel,
                        style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
                        color = scheme.inversePrimary
                    )
                }
            }
            IconButton(
                onClick = onDismiss,
                modifier = Modifier.size(32.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.Close,
                    contentDescription = "关闭提示",
                    tint = scheme.inverseOnSurface.copy(alpha = 0.72f),
                    modifier = Modifier.size(16.dp)
                )
            }
        }
    }
}
