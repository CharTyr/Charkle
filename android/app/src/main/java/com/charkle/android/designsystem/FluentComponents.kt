@file:OptIn(ExperimentalMaterial3Api::class, ExperimentalMaterial3ExpressiveApi::class)

package com.charkle.android.designsystem

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.charkle.android.R
import com.charkle.android.store.AppToastTone

// =========================================================================
// Material 3 Surface Hairlines & Transparent Media Checkerboard Modifiers
// =========================================================================

fun Modifier.fluentControlElevation(
    shape: Shape = M3Radii.SmallShape,
    isPressed: Boolean = false
): Modifier = composed {
    val scheme = MaterialTheme.colorScheme
    this.border(
        width = if (isPressed) 1.dp else 0.75.dp,
        color = scheme.outlineVariant,
        shape = shape
    )
}

fun Modifier.fluentAccentElevation(shape: Shape = M3Radii.SmallShape): Modifier = this

fun Modifier.fluentCardBorder(shape: Shape = M3Radii.MediumShape): Modifier = composed {
    val scheme = MaterialTheme.colorScheme
    this.border(0.75.dp, scheme.outlineVariant, shape)
}

fun Modifier.fluentFlyoutBorder(shape: Shape = M3Radii.LargeShape): Modifier = composed {
    val scheme = MaterialTheme.colorScheme
    this.border(0.75.dp, scheme.outlineVariant, shape)
}

/**
 * Low-contrast studio checkerboard background for dark-safe alpha PNG/SVG/WebP previewing (`DESIGN.md §7.7`).
 */
fun Modifier.fluentCheckerboardBackground(cellSize: Dp = 8.dp): Modifier = composed {
    val c = LocalCharkleFluentColors.current
    val a = c.alphaStageA
    val b = c.alphaStageB
    this.drawBehind {
        drawRect(a)
        val step = cellSize.toPx().coerceAtLeast(4f)
        val cols = (size.width / step).toInt() + 1
        val rows = (size.height / step).toInt() + 1
        for (row in 0 until rows) {
            val startCol = if (row % 2 == 0) 1 else 0
            var col = startCol
            while (col < cols) {
                drawRect(
                    color = b,
                    topLeft = Offset(col * step, row * step),
                    size = Size(step, step)
                )
                col += 2
            }
        }
    }
}

// =========================================================================
// Material 3 Expressive Button Family (`DESIGN.md §7.1` 5 Semantic Variants)
// =========================================================================

enum class FluentButtonVariant {
    Accent,
    Standard,
    Subtle,
    Danger,
    Acrylic
}

enum class FluentButtonSize(val height: Dp, val horizontalPadding: Dp) {
    Xs(32.dp, 12.dp),
    Sm(38.dp, 16.dp),
    Md(44.dp, 20.dp),
    Icon(40.dp, 0.dp)
}

@Composable
fun FluentButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    variant: FluentButtonVariant = FluentButtonVariant.Standard,
    size: FluentButtonSize = FluentButtonSize.Sm,
    enabled: Boolean = true,
    active: Boolean = false,
    pill: Boolean = true,
    content: @Composable RowScope.() -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val reduceMotion = LocalCharkleReduceMotion.current
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()
    val touchRipple = remember { ripple() }

    val cornerDp by animateDpAsState(
        targetValue = when {
            pressed -> 12.dp
            pill -> size.height / 2
            else -> 14.dp
        },
        animationSpec = M3Motion.fastSpatial(reduceMotion),
        label = "m3BtnCorner"
    )
    val shape = if (pill && !pressed) CircleShape else RoundedCornerShape(cornerDp.coerceAtLeast(0.dp))

    val pressScale by animateFloatAsState(
        targetValue = if (pressed && enabled && !reduceMotion) 0.97f else 1f,
        animationSpec = M3Motion.fastSpatial(reduceMotion),
        label = "m3BtnScale"
    )

    val bgColor = when {
        active && variant != FluentButtonVariant.Accent -> scheme.secondaryContainer
        variant == FluentButtonVariant.Accent -> scheme.primary
        variant == FluentButtonVariant.Standard -> scheme.surfaceContainerHigh
        variant == FluentButtonVariant.Subtle -> if (pressed) scheme.surfaceContainerHigh else Color.Transparent
        variant == FluentButtonVariant.Danger -> scheme.errorContainer
        variant == FluentButtonVariant.Acrylic -> c.acrylicSurface
        else -> scheme.surfaceContainerHigh
    }

    val fgColor = when {
        active && variant != FluentButtonVariant.Accent -> scheme.onSecondaryContainer
        variant == FluentButtonVariant.Accent -> scheme.onPrimary
        variant == FluentButtonVariant.Standard -> scheme.onSurface
        variant == FluentButtonVariant.Subtle -> if (active) scheme.primary else scheme.onSurfaceVariant
        variant == FluentButtonVariant.Danger -> scheme.onErrorContainer
        variant == FluentButtonVariant.Acrylic -> scheme.onSurface
        else -> scheme.onSurface
    }

    val borderMod = when {
        active && variant != FluentButtonVariant.Accent -> Modifier.border(1.dp, scheme.primary.copy(alpha = 0.4f), shape)
        variant == FluentButtonVariant.Acrylic -> Modifier.border(0.75.dp, scheme.outlineVariant, shape)
        else -> Modifier
    }

    val sizeMod = if (size == FluentButtonSize.Icon) {
        Modifier.size(size.height)
    } else {
        Modifier.defaultMinSize(minHeight = size.height)
    }

    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .graphicsLayer {
                scaleX = pressScale
                scaleY = pressScale
            }
            .alpha(if (enabled) 1f else 0.42f)
            .then(sizeMod)
            .clip(shape)
            .background(bgColor, shape)
            .then(borderMod)
            .clickable(
                enabled = enabled,
                interactionSource = interactionSource,
                indication = touchRipple,
                role = Role.Button,
                onClick = onClick
            )
            .padding(
                horizontal = size.horizontalPadding,
                vertical = if (size == FluentButtonSize.Icon) 0.dp else 6.dp
            )
    ) {
        CompositionLocalProvider(LocalContentColor provides fgColor) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
                content = content
            )
        }
    }
}

@Composable
fun FluentIconButton(
    icon: ImageVector,
    contentDescription: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    active: Boolean = false,
    enabled: Boolean = true,
    variant: FluentButtonVariant = FluentButtonVariant.Subtle,
    iconSize: Dp = 20.dp,
    buttonSize: Dp = 40.dp
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val reduceMotion = LocalCharkleReduceMotion.current
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()
    val touchRipple = remember { ripple() }

    val cornerDp by animateDpAsState(
        targetValue = if (pressed) 12.dp else (buttonSize / 2),
        animationSpec = M3Motion.fastSpatial(reduceMotion),
        label = "m3IconBtnCorner"
    )
    val shape = if (!pressed) CircleShape else RoundedCornerShape(cornerDp.coerceAtLeast(0.dp))

    val bg = when {
        active -> scheme.secondaryContainer
        variant == FluentButtonVariant.Standard -> scheme.surfaceContainerHigh
        variant == FluentButtonVariant.Acrylic -> c.acrylicSurface
        pressed -> scheme.surfaceContainerHigh
        else -> Color.Transparent
    }
    val fg = when {
        active -> scheme.onSecondaryContainer
        variant == FluentButtonVariant.Standard || variant == FluentButtonVariant.Acrylic -> scheme.onSurface
        else -> scheme.onSurfaceVariant
    }

    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .alpha(if (enabled) 1f else 0.42f)
            .size(buttonSize)
            .clip(shape)
            .background(bg, shape)
            .then(
                if (variant == FluentButtonVariant.Acrylic) {
                    Modifier.border(0.75.dp, scheme.outlineVariant, shape)
                } else {
                    Modifier
                }
            )
            .clickable(
                enabled = enabled,
                interactionSource = interactionSource,
                indication = touchRipple,
                role = Role.Button,
                onClick = onClick
            )
    ) {
        Icon(
            imageVector = icon,
            contentDescription = contentDescription,
            tint = fg,
            modifier = Modifier.size(iconSize)
        )
    }
}

// =========================================================================
// Material 3 Pill Search Field
// =========================================================================

@Composable
fun FluentWorkspaceSearchBar(
    query: String,
    onQueryChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    placeholder: String = "搜索素材、标签或拼音…",
    onSubmit: (() -> Unit)? = null,
    onOpenQuickJump: (() -> Unit)? = null,
    quickJumpBadgeText: String = "快跳"
) {
    val scheme = MaterialTheme.colorScheme
    val interactionSource = remember { MutableInteractionSource() }
    val focused by interactionSource.collectIsFocusedAsState()

    val bg = if (focused) scheme.surfaceContainerLowest else scheme.surfaceContainerHigh
    val borderMod = if (focused) {
        Modifier.border(1.5.dp, scheme.primary, CircleShape)
    } else {
        Modifier.border(0.75.dp, scheme.outlineVariant, CircleShape)
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = modifier
            .height(42.dp)
            .clip(CircleShape)
            .background(bg, CircleShape)
            .then(borderMod)
            .padding(start = 14.dp, end = 8.dp)
    ) {
        Icon(
            imageVector = Icons.Rounded.Search,
            contentDescription = null,
            tint = if (focused) scheme.primary else scheme.onSurfaceVariant,
            modifier = Modifier.size(18.dp)
        )
        Box(
            modifier = Modifier.weight(1f),
            contentAlignment = Alignment.CenterStart
        ) {
            if (query.isEmpty()) {
                Text(
                    text = placeholder,
                    style = MaterialTheme.typography.bodyMedium,
                    color = scheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
            BasicTextField(
                value = query,
                onValueChange = onQueryChange,
                singleLine = true,
                interactionSource = interactionSource,
                textStyle = MaterialTheme.typography.bodyMedium.copy(color = scheme.onSurface),
                cursorBrush = SolidColor(scheme.primary),
                keyboardOptions = KeyboardOptions(
                    imeAction = androidx.compose.ui.text.input.ImeAction.Search
                ),
                keyboardActions = KeyboardActions(onSearch = { onSubmit?.invoke() }),
                modifier = Modifier.fillMaxWidth()
            )
        }
        if (query.isNotEmpty()) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(28.dp)
                    .clip(CircleShape)
                    .clickable(role = Role.Button) { onQueryChange("") }
            ) {
                Icon(
                    imageVector = Icons.Rounded.Close,
                    contentDescription = "清空搜索",
                    tint = scheme.onSurfaceVariant,
                    modifier = Modifier.size(16.dp)
                )
            }
        } else if (onOpenQuickJump != null) {
            Surface(
                onClick = onOpenQuickJump,
                shape = CircleShape,
                color = scheme.secondaryContainer
            ) {
                Text(
                    text = quickJumpBadgeText,
                    style = MaterialTheme.typography.labelMedium,
                    color = scheme.onSecondaryContainer,
                    maxLines = 1,
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp)
                )
            }
        }
    }
}

// =========================================================================
// Material 3 Filled / Outlined Studio Text Input (`14dp` concentric radius)
// =========================================================================

@Composable
fun FluentTextField(
    value: String,
    onValueChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    placeholder: String = "",
    label: String? = null,
    isError: Boolean = false,
    supportingText: String? = null,
    singleLine: Boolean = true,
    maxLines: Int = if (singleLine) 1 else 4,
    enabled: Boolean = true,
    textStyle: TextStyle = MaterialTheme.typography.bodyMedium,
    keyboardOptions: KeyboardOptions = KeyboardOptions.Default,
    keyboardActions: KeyboardActions = KeyboardActions.Default,
    leadingContent: (@Composable () -> Unit)? = null,
    trailingContent: (@Composable () -> Unit)? = null
) {
    val scheme = MaterialTheme.colorScheme
    val interactionSource = remember { MutableInteractionSource() }
    val focused by interactionSource.collectIsFocusedAsState()

    val fieldShape = RoundedCornerShape(14.dp)
    val bg = if (focused) scheme.surfaceContainerLowest else scheme.surfaceContainer
    val borderColor = when {
        isError -> scheme.error
        focused -> scheme.primary
        else -> scheme.outlineVariant
    }
    val borderWidth = if (focused || isError) 1.5.dp else 0.75.dp

    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        if (!label.isNullOrBlank()) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.Medium),
                color = if (isError) scheme.error else scheme.onSurfaceVariant
            )
        }
        Row(
            verticalAlignment = if (singleLine) Alignment.CenterVertically else Alignment.Top,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier
                .fillMaxWidth()
                .defaultMinSize(minHeight = 44.dp)
                .alpha(if (enabled) 1f else 0.50f)
                .clip(fieldShape)
                .background(bg, fieldShape)
                .border(borderWidth, borderColor, fieldShape)
                .padding(
                    horizontal = 14.dp,
                    vertical = if (singleLine) 10.dp else 12.dp
                )
        ) {
            if (leadingContent != null) {
                Box(contentAlignment = Alignment.Center) { leadingContent() }
            }
            Box(
                modifier = Modifier.weight(1f),
                contentAlignment = if (singleLine) Alignment.CenterStart else Alignment.TopStart
            ) {
                if (value.isEmpty() && placeholder.isNotEmpty()) {
                    Text(
                        text = placeholder,
                        style = textStyle,
                        color = scheme.onSurfaceVariant.copy(alpha = 0.72f),
                        maxLines = if (singleLine) 1 else maxLines,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                BasicTextField(
                    value = value,
                    onValueChange = onValueChange,
                    enabled = enabled,
                    singleLine = singleLine,
                    maxLines = maxLines,
                    interactionSource = interactionSource,
                    textStyle = textStyle.copy(color = scheme.onSurface),
                    cursorBrush = SolidColor(scheme.primary),
                    keyboardOptions = keyboardOptions,
                    keyboardActions = keyboardActions,
                    modifier = Modifier.fillMaxWidth()
                )
            }
            if (trailingContent != null) {
                Box(contentAlignment = Alignment.Center) { trailingContent() }
            }
        }
        if (!supportingText.isNullOrBlank()) {
            Text(
                text = supportingText,
                style = MaterialTheme.typography.bodySmall,
                color = if (isError) scheme.error else scheme.onSurfaceVariant
            )
        }
    }
}

// =========================================================================
// Material 3 Expressive Pill Segmented Selector
// =========================================================================

data class FluentSegmentOption(
    val label: String,
    val icon: ImageVector? = null,
    val contentDescription: String = label
)

@Composable
fun FluentSegmentedControl(
    options: List<FluentSegmentOption>,
    selectedIndex: Int,
    onSelect: (Int) -> Unit,
    modifier: Modifier = Modifier,
    height: Dp = 38.dp
) {
    val scheme = MaterialTheme.colorScheme
    val reduceMotion = LocalCharkleReduceMotion.current

    Row(
        modifier = modifier
            .height(height)
            .clip(CircleShape)
            .background(scheme.surfaceContainerHigh, CircleShape)
            .padding(3.dp),
        horizontalArrangement = Arrangement.spacedBy(3.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        options.forEachIndexed { idx, opt ->
            val isSelected = idx == selectedIndex
            val bg by animateColorAsState(
                targetValue = if (isSelected) scheme.secondaryContainer else Color.Transparent,
                animationSpec = M3Motion.fastEffects(reduceMotion),
                label = "m3SegBg"
            )
            val fg by animateColorAsState(
                targetValue = if (isSelected) scheme.onSecondaryContainer else scheme.onSurfaceVariant,
                animationSpec = M3Motion.fastEffects(reduceMotion),
                label = "m3SegFg"
            )
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight()
                    .clip(CircleShape)
                    .background(bg, CircleShape)
                    .semantics {
                        this.selected = isSelected
                        this.contentDescription = opt.contentDescription
                    }
                    .clickable(role = Role.Tab) { onSelect(idx) }
                    .padding(horizontal = 10.dp)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally)
                ) {
                    if (opt.icon != null) {
                        Icon(
                            imageVector = opt.icon,
                            contentDescription = null,
                            tint = if (isSelected) scheme.primary else fg,
                            modifier = Modifier.size(16.dp)
                        )
                    }
                    if (opt.label.isNotEmpty()) {
                        Text(
                            text = opt.label,
                            style = MaterialTheme.typography.labelMedium.copy(
                                fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium
                            ),
                            color = fg,
                            maxLines = 1,
                            softWrap = false,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            }
        }
    }
}

// =========================================================================
// Material 3 Filter Chip (Expressive Pill / Rounded 10dp)
// =========================================================================

@Composable
fun FluentFilterChip(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    leadingIcon: ImageVector? = null,
    swatchColor: Color? = null,
    enabled: Boolean = true
) {
    val scheme = MaterialTheme.colorScheme
    val reduceMotion = LocalCharkleReduceMotion.current

    val cornerDp by animateDpAsState(
        targetValue = if (selected) 18.dp else 10.dp,
        animationSpec = M3Motion.fastSpatial(reduceMotion),
        label = "m3ChipRadius"
    )
    val shape = RoundedCornerShape(cornerDp.coerceAtLeast(0.dp))
    val bg by animateColorAsState(
        targetValue = if (selected) scheme.secondaryContainer else scheme.surfaceContainerLow,
        animationSpec = M3Motion.fastEffects(reduceMotion),
        label = "m3ChipBg"
    )
    val fg by animateColorAsState(
        targetValue = if (selected) scheme.onSecondaryContainer else scheme.onSurface,
        animationSpec = M3Motion.fastEffects(reduceMotion),
        label = "m3ChipFg"
    )
    val borderColor = if (selected) scheme.primary.copy(alpha = 0.45f) else scheme.outlineVariant

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        modifier = modifier
            .alpha(if (enabled) 1f else 0.45f)
            .defaultMinSize(minHeight = 34.dp)
            .clip(shape)
            .background(bg, shape)
            .border(0.85.dp, borderColor, shape)
            .semantics { this.selected = selected }
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 6.dp)
    ) {
        if (swatchColor != null) {
            Box(
                modifier = Modifier
                    .size(13.dp)
                    .clip(CircleShape)
                    .background(swatchColor)
                    .border(0.75.dp, scheme.outlineVariant, CircleShape)
            )
        } else if (selected && leadingIcon == null) {
            Icon(
                imageVector = Icons.Rounded.Check,
                contentDescription = null,
                tint = scheme.primary,
                modifier = Modifier.size(15.dp)
            )
        } else if (leadingIcon != null) {
            Icon(
                imageVector = leadingIcon,
                contentDescription = null,
                tint = if (selected) scheme.primary else scheme.onSurfaceVariant,
                modifier = Modifier.size(15.dp)
            )
        }
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium.copy(
                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium
            ),
            color = fg,
            maxLines = 1,
            softWrap = false,
            overflow = TextOverflow.Ellipsis
        )
    }
}

// =========================================================================
// Native Material 3 Switch (with Checkmark Thumb Icon)
// =========================================================================

@Composable
fun FluentToggleSwitch(
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true
) {
    val scheme = MaterialTheme.colorScheme
    Switch(
        checked = checked,
        onCheckedChange = onCheckedChange,
        enabled = enabled,
        thumbContent = if (checked) {
            {
                Icon(
                    imageVector = Icons.Rounded.Check,
                    contentDescription = null,
                    modifier = Modifier.size(SwitchDefaults.IconSize)
                )
            }
        } else {
            null
        },
        colors = SwitchDefaults.colors(
            checkedThumbColor = scheme.onPrimary,
            checkedTrackColor = scheme.primary,
            checkedIconColor = scheme.primary,
            uncheckedThumbColor = scheme.outline,
            uncheckedTrackColor = scheme.surfaceContainerHighest,
            uncheckedBorderColor = scheme.outline
        ),
        modifier = modifier
    )
}

// =========================================================================
// Material 3 Navigation / Directory Item Row (Pill Active Indicator)
// =========================================================================

@Composable
fun FluentNavItemRow(
    label: String,
    active: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    duotoneIconName: String? = null,
    vectorIcon: ImageVector? = null,
    customFolderHex: String? = null,
    badgeText: String? = null,
    dotColor: Color? = null,
    isPinnedOffline: Boolean = false,
    indentDp: Dp = 0.dp,
    leadingExpander: (@Composable () -> Unit)? = null,
    trailingAction: (@Composable () -> Unit)? = null
) {
    val scheme = MaterialTheme.colorScheme
    val reduceMotion = LocalCharkleReduceMotion.current
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()

    val bg by animateColorAsState(
        targetValue = when {
            active -> scheme.secondaryContainer
            pressed -> scheme.surfaceContainerHigh
            else -> Color.Transparent
        },
        animationSpec = M3Motion.fastEffects(reduceMotion),
        label = "m3NavRowBg"
    )

    Box(
        modifier = modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 46.dp)
            .clip(CircleShape)
            .background(bg, CircleShape)
            .semantics { this.selected = active }
            .clickable(
                interactionSource = interactionSource,
                indication = ripple(),
                role = Role.Tab,
                onClick = onClick
            )
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 14.dp + indentDp, end = 12.dp, top = 8.dp, bottom = 8.dp)
        ) {
            if (leadingExpander != null) {
                leadingExpander()
            }
            if (duotoneIconName != null) {
                CharkleDuotoneIcon(
                    name = duotoneIconName,
                    contentDescription = null,
                    active = active,
                    customHex = customFolderHex,
                    modifier = Modifier.size(19.dp)
                )
            } else if (vectorIcon != null) {
                Icon(
                    imageVector = vectorIcon,
                    contentDescription = null,
                    tint = if (active) scheme.primary else scheme.onSurfaceVariant,
                    modifier = Modifier.size(19.dp)
                )
            }
            Text(
                text = label,
                style = MaterialTheme.typography.bodyMedium.copy(
                    fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal
                ),
                color = if (active) scheme.onSecondaryContainer else scheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            if (dotColor != null) {
                Box(
                    modifier = Modifier
                        .size(8.dp)
                        .clip(CircleShape)
                        .background(dotColor)
                )
            }
            if (isPinnedOffline) {
                Icon(
                    imageVector = Icons.Rounded.PushPin,
                    contentDescription = "已离线置顶",
                    tint = scheme.onSurfaceVariant,
                    modifier = Modifier.size(14.dp)
                )
            }
            if (!badgeText.isNullOrBlank()) {
                Text(
                    text = badgeText,
                    style = MaterialTheme.typography.labelMedium,
                    color = if (active) scheme.onSecondaryContainer else scheme.onSurfaceVariant,
                    maxLines = 1
                )
            }
            if (trailingAction != null) {
                trailingAction()
            }
        }
    }
}

// =========================================================================
// Material 3 Section Card (`20dp` Concentric Container) & Dividers
// =========================================================================

@Composable
fun FluentSectionCard(
    title: String? = null,
    caption: String? = null,
    action: (@Composable () -> Unit)? = null,
    modifier: Modifier = Modifier,
    content: @Composable ColumnScope.() -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val cardSurface = if (c.isDark) scheme.surfaceContainer else scheme.surfaceContainerLowest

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
        Surface(
            shape = M3Radii.LargeShape,
            color = cardSurface,
            contentColor = scheme.onSurface,
            modifier = Modifier
                .fillMaxWidth()
                .border(0.75.dp, scheme.outlineVariant, M3Radii.LargeShape)
        ) {
            Column(
                modifier = Modifier.fillMaxWidth(),
                content = content
            )
        }
    }
}

@Composable
fun FluentCardDivider(
    modifier: Modifier = Modifier,
    horizontalInset: Dp = 16.dp
) {
    val scheme = MaterialTheme.colorScheme
    HorizontalDivider(
        modifier = modifier.padding(horizontal = horizontalInset),
        thickness = 0.75.dp,
        color = scheme.outlineVariant
    )
}

@Composable
fun FluentHairlineDivider(modifier: Modifier = Modifier) {
    val scheme = MaterialTheme.colorScheme
    HorizontalDivider(
        modifier = modifier,
        thickness = 0.75.dp,
        color = scheme.outlineVariant
    )
}

enum class FluentSubtitleTone {
    Default,
    Positive,
    Warning,
    Destructive
}

@Composable
fun FluentSettingsRow(
    title: String,
    modifier: Modifier = Modifier,
    subtitle: String? = null,
    subtitleTone: FluentSubtitleTone = FluentSubtitleTone.Default,
    icon: ImageVector? = null,
    iconTint: Color? = null,
    onClick: (() -> Unit)? = null,
    trailing: (@Composable () -> Unit)? = null
) {
    val c = LocalCharkleFluentColors.current
    val scheme = MaterialTheme.colorScheme
    val subColor = when (subtitleTone) {
        FluentSubtitleTone.Positive -> c.success
        FluentSubtitleTone.Warning -> c.warning
        FluentSubtitleTone.Destructive -> scheme.error
        FluentSubtitleTone.Default -> scheme.onSurfaceVariant
    }
    val clickMod = if (onClick != null) {
        Modifier.clickable(role = Role.Button, onClick = onClick)
    } else {
        Modifier
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
        modifier = modifier
            .fillMaxWidth()
            .then(clickMod)
            .padding(horizontal = 16.dp, vertical = 14.dp)
    ) {
        if (icon != null) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(36.dp)
                    .clip(CircleShape)
                    .background(scheme.surfaceContainerHigh)
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = null,
                    tint = iconTint ?: scheme.primary,
                    modifier = Modifier.size(19.dp)
                )
            }
        }
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.Medium),
                color = scheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            if (!subtitle.isNullOrBlank()) {
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = subColor,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
        trailing?.invoke()
    }
}

@Composable
fun FluentDisclosureHeader(
    title: String,
    expanded: Boolean,
    onToggle: () -> Unit,
    modifier: Modifier = Modifier,
    countText: String? = null,
    trailing: (@Composable () -> Unit)? = null
) {
    val scheme = MaterialTheme.colorScheme
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = modifier
            .fillMaxWidth()
            .clip(M3Radii.MediumShape)
            .clickable(role = Role.Button, onClick = onToggle)
            .padding(horizontal = 10.dp, vertical = 10.dp)
    ) {
        Icon(
            imageVector = if (expanded) Icons.Rounded.KeyboardArrowDown else Icons.AutoMirrored.Rounded.KeyboardArrowRight,
            contentDescription = if (expanded) "收起" else "展开",
            tint = scheme.onSurfaceVariant,
            modifier = Modifier.size(18.dp)
        )
        Text(
            text = title,
            style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
            color = scheme.onSurfaceVariant,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f)
        )
        if (!countText.isNullOrBlank()) {
            Text(
                text = countText,
                style = MaterialTheme.typography.labelMedium,
                color = scheme.onSurfaceVariant
            )
        }
        trailing?.invoke()
    }
}

// =========================================================================
// Legacy Compatibility Bridges (Delegated to M3 Expressive Primitives)
// =========================================================================

typealias FluentNavDestination = M3NavDestination

@Composable
fun FluentInfoBarToast(
    message: String,
    tone: AppToastTone = AppToastTone.Info,
    actionLabel: String? = null,
    onAction: (() -> Unit)? = null,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier
) {
    M3ExpressiveSnackbar(
        message = message,
        tone = tone,
        actionLabel = actionLabel,
        onAction = onAction,
        onDismiss = onDismiss,
        modifier = modifier
    )
}

/**
 * Material 3 Dialog (`28dp` ExtraLarge shape, clean M3 button row without desktop gray footer).
 */
@Composable
fun FluentDialogShell(
    title: String,
    onDismissRequest: () -> Unit,
    modifier: Modifier = Modifier,
    subtitle: String? = null,
    dismissButton: (@Composable () -> Unit)? = null,
    confirmButton: (@Composable () -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit
) {
    val scheme = MaterialTheme.colorScheme
    Dialog(
        onDismissRequest = onDismissRequest,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Surface(
            shape = M3Radii.ExtraLargeShape,
            color = scheme.surfaceContainerHigh,
            contentColor = scheme.onSurface,
            tonalElevation = 6.dp,
            shadowElevation = 10.dp,
            modifier = modifier
                .fillMaxWidth(0.92f)
                .widthIn(max = 460.dp)
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 24.dp, vertical = 22.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp)
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(
                        text = title,
                        style = MaterialTheme.typography.headlineSmall,
                        color = scheme.onSurface
                    )
                    if (!subtitle.isNullOrBlank()) {
                        Text(
                            text = subtitle,
                            style = MaterialTheme.typography.bodyMedium,
                            color = scheme.onSurfaceVariant
                        )
                    }
                }
                content()
                if (dismissButton != null || confirmButton != null) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(top = 4.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        dismissButton?.invoke()
                        confirmButton?.invoke()
                    }
                }
            }
        }
    }
}

@Composable
fun FluentProgressBar(
    progress: Float,
    modifier: Modifier = Modifier,
    color: Color = MaterialTheme.colorScheme.primary,
    trackColor: Color = MaterialTheme.colorScheme.surfaceContainerHighest
) {
    M3ExpressiveProgressBar(
        progress = progress,
        modifier = modifier,
        color = color,
        trackColor = trackColor
    )
}

@Composable
fun FluentSpinner(
    modifier: Modifier = Modifier,
    size: Dp = 28.dp,
    strokeWidth: Dp = 2.5.dp,
    color: Color = MaterialTheme.colorScheme.primary
) {
    val reduceMotion = LocalCharkleReduceMotion.current
    if (reduceMotion) {
        CircularProgressIndicator(
            modifier = modifier.size(size),
            strokeWidth = strokeWidth,
            color = color,
            trackColor = MaterialTheme.colorScheme.surfaceContainerHighest
        )
    } else {
        LoadingIndicator(
            modifier = modifier.size(size),
            color = color
        )
    }
}

@Composable
fun FluentSheetDragHandle(modifier: Modifier = Modifier) {
    val scheme = MaterialTheme.colorScheme
    Box(
        modifier = modifier
            .fillMaxWidth()
            .padding(top = 12.dp, bottom = 8.dp),
        contentAlignment = Alignment.Center
    ) {
        Box(
            modifier = Modifier
                .size(width = 32.dp, height = 4.dp)
                .clip(CircleShape)
                .background(scheme.onSurfaceVariant.copy(alpha = 0.4f))
        )
    }
}

@Composable
fun FluentBrandMark(
    modifier: Modifier = Modifier,
    size: Dp = 22.dp,
    contentDescription: String? = null
) {
    val isDark = LocalCharkleFluentColors.current.isDark
    val iconRes = if (isDark) {
        R.drawable.ic_charkle_brand_dark
    } else {
        R.drawable.ic_charkle_brand_light
    }
    Image(
        painter = painterResource(id = iconRes),
        contentDescription = contentDescription,
        contentScale = ContentScale.Fit,
        modifier = modifier.size(size)
    )
}
