package com.charkle.android.designsystem

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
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
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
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
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Sync
import androidx.compose.material.icons.rounded.WarningAmber
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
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
import androidx.compose.ui.draw.drawWithContent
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
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.charkle.android.R
import com.charkle.android.store.AppToastTone

// =========================================================================
// Fluent 2 Elevation Strokes & Transparent Media Checkerboard Modifiers
// =========================================================================

/**
 * Windows 11 WinUI 3 signature 1dp perimeter border with directional bevel highlight:
 * - Light mode: subtle darker bottom edge (`strokeControlBevel`)
 * - Dark mode: subtle brighter top edge (`strokeControlBevel`)
 */
fun Modifier.fluentControlElevation(
    shape: Shape = FluentRadii.ControlShape,
    isPressed: Boolean = false
): Modifier = composed {
    val c = LocalCharkleFluentColors.current
    val baseStroke = c.strokeControl
    val bevelStroke = if (isPressed) c.strokeControl else c.strokeControlBevel
    val isDark = c.isDark
    this
        .border(1.dp, baseStroke, shape)
        .drawWithContent {
            drawContent()
            val strokePx = 1.dp.toPx()
            val inset = 3.dp.toPx().coerceAtMost(size.width * 0.25f)
            if (isDark) {
                drawLine(
                    color = bevelStroke,
                    start = Offset(inset, strokePx * 0.5f),
                    end = Offset(size.width - inset, strokePx * 0.5f),
                    strokeWidth = strokePx
                )
            } else {
                drawLine(
                    color = bevelStroke,
                    start = Offset(inset, size.height - strokePx * 0.5f),
                    end = Offset(size.width - inset, size.height - strokePx * 0.5f),
                    strokeWidth = strokePx
                )
            }
        }
}

fun Modifier.fluentAccentElevation(shape: Shape = FluentRadii.ControlShape): Modifier = composed {
    val c = LocalCharkleFluentColors.current
    this
        .border(1.dp, c.strokeAccentTop, shape)
        .drawWithContent {
            drawContent()
            val strokePx = 1.dp.toPx()
            val inset = 3.dp.toPx().coerceAtMost(size.width * 0.25f)
            drawLine(
                color = c.strokeAccentBevel,
                start = Offset(inset, size.height - strokePx * 0.5f),
                end = Offset(size.width - inset, size.height - strokePx * 0.5f),
                strokeWidth = strokePx
            )
        }
}

fun Modifier.fluentCardBorder(shape: Shape = FluentRadii.CardShape): Modifier = composed {
    val c = LocalCharkleFluentColors.current
    this.border(1.dp, c.strokeCard, shape)
}

fun Modifier.fluentFlyoutBorder(shape: Shape = FluentRadii.OverlayShape): Modifier = composed {
    val c = LocalCharkleFluentColors.current
    this.border(1.dp, c.strokeFlyout, shape)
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
// Fluent 2 Buttons (Exact 5-Variant Windows Family: Accent/Standard/Subtle/Danger/Acrylic)
// =========================================================================

enum class FluentButtonVariant {
    Accent,
    Standard,
    Subtle,
    Danger,
    Acrylic
}

enum class FluentButtonSize(val height: Dp, val horizontalPadding: Dp) {
    Xs(28.dp, 10.dp),
    Sm(34.dp, 12.dp),
    Md(38.dp, 14.dp),
    Icon(34.dp, 0.dp)
}

@Composable
fun FluentButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    variant: FluentButtonVariant = FluentButtonVariant.Standard,
    size: FluentButtonSize = FluentButtonSize.Sm,
    enabled: Boolean = true,
    active: Boolean = false,
    pill: Boolean = false,
    content: @Composable RowScope.() -> Unit
) {
    val c = LocalCharkleFluentColors.current
    val reduceMotion = LocalCharkleReduceMotion.current
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()
    val touchRipple = remember { ripple() }

    val shape = if (pill) CircleShape else FluentRadii.ControlShape
    val pressScale by animateFloatAsState(
        targetValue = if (pressed && enabled && !reduceMotion) 0.98f else 1f,
        animationSpec = FluentMotion.fasterSpec(reduceMotion),
        label = "fluentBtnScale"
    )

    val bgColor = when {
        active && variant != FluentButtonVariant.Accent -> c.accentSoft
        variant == FluentButtonVariant.Accent -> if (pressed) c.accentPressed else c.accent
        variant == FluentButtonVariant.Standard -> if (pressed) c.controlFillPressed else c.controlFill
        variant == FluentButtonVariant.Subtle -> if (pressed) c.subtleActive else Color.Transparent
        variant == FluentButtonVariant.Danger -> if (pressed) c.danger else c.dangerSoft
        variant == FluentButtonVariant.Acrylic -> c.acrylicSurface
        else -> c.controlFill
    }

    val fgColor = when {
        active && variant != FluentButtonVariant.Accent -> c.accent
        variant == FluentButtonVariant.Accent -> c.accentText
        variant == FluentButtonVariant.Standard -> c.textPrimary
        variant == FluentButtonVariant.Subtle -> if (active) c.accent else c.textSecondary
        variant == FluentButtonVariant.Danger -> if (pressed) Color.White else c.danger
        variant == FluentButtonVariant.Acrylic -> c.textPrimary
        else -> c.textPrimary
    }

    val borderMod = when {
        active && variant != FluentButtonVariant.Accent -> Modifier.border(1.dp, c.accentRing, shape)
        variant == FluentButtonVariant.Accent -> Modifier.fluentAccentElevation(shape)
        variant == FluentButtonVariant.Standard -> Modifier.fluentControlElevation(shape, isPressed = pressed)
        variant == FluentButtonVariant.Acrylic -> Modifier.fluentFlyoutBorder(shape)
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
            .alpha(if (enabled) 1f else 0.45f)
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
                vertical = if (size == FluentButtonSize.Icon) 0.dp else 4.dp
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
    iconSize: Dp = 18.dp,
    buttonSize: Dp = 34.dp
) {
    val c = LocalCharkleFluentColors.current
    val reduceMotion = LocalCharkleReduceMotion.current
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()
    val touchRipple = remember { ripple() }

    val shape = FluentRadii.ControlShape
    val bg = when {
        active -> c.subtleActive
        variant == FluentButtonVariant.Standard -> if (pressed) c.controlFillPressed else c.controlFill
        variant == FluentButtonVariant.Acrylic -> c.acrylicSurface
        pressed -> c.subtleActive
        else -> Color.Transparent
    }
    val fg = when {
        active -> c.accent
        variant == FluentButtonVariant.Standard || variant == FluentButtonVariant.Acrylic -> c.textPrimary
        else -> c.textSecondary
    }
    val pressScale by animateFloatAsState(
        targetValue = if (pressed && enabled && !reduceMotion) 0.96f else 1f,
        animationSpec = FluentMotion.fasterSpec(reduceMotion),
        label = "fluentIconBtnScale"
    )
    val borderMod = when {
        variant == FluentButtonVariant.Standard -> Modifier.fluentControlElevation(shape, isPressed = pressed)
        variant == FluentButtonVariant.Acrylic -> Modifier.fluentFlyoutBorder(shape)
        else -> Modifier
    }

    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .graphicsLayer {
                scaleX = pressScale
                scaleY = pressScale
            }
            .alpha(if (enabled) 1f else 0.45f)
            .size(buttonSize)
            .clip(shape)
            .background(bg, shape)
            .then(borderMod)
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
// Fluent 2 Workspace Search Bar (`WorkspaceSearch.tsx` 1:1 Android Port)
// =========================================================================

@Composable
fun FluentWorkspaceSearchBar(
    query: String,
    onQueryChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    placeholder: String = "搜索素材或内容…",
    onSubmit: (() -> Unit)? = null,
    onOpenQuickJump: (() -> Unit)? = null,
    quickJumpBadgeText: String = "跳转"
) {
    val c = LocalCharkleFluentColors.current
    val interactionSource = remember { MutableInteractionSource() }
    val focused by interactionSource.collectIsFocusedAsState()

    val bg = if (focused) c.controlFillInputActive else c.searchFill
    val borderColor = if (focused) c.accent else c.strokeControl

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        modifier = modifier
            .height(36.dp)
            .clip(FluentRadii.SearchShape)
            .background(bg, FluentRadii.SearchShape)
            .border(1.dp, borderColor, FluentRadii.SearchShape)
            .padding(start = 10.dp, end = 6.dp)
    ) {
        Icon(
            imageVector = Icons.Rounded.Search,
            contentDescription = null,
            tint = if (focused) c.accent else c.textSecondary,
            modifier = Modifier.size(16.dp)
        )
        Box(
            modifier = Modifier.weight(1f),
            contentAlignment = Alignment.CenterStart
        ) {
            if (query.isEmpty()) {
                Text(
                    text = placeholder,
                    style = MaterialTheme.typography.bodyMedium,
                    color = c.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
            BasicTextField(
                value = query,
                onValueChange = onQueryChange,
                singleLine = true,
                interactionSource = interactionSource,
                textStyle = MaterialTheme.typography.bodyMedium.copy(color = c.textPrimary),
                cursorBrush = SolidColor(c.accent),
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
                    .size(22.dp)
                    .clip(FluentRadii.ControlShape)
                    .clickable(role = Role.Button) { onQueryChange("") }
            ) {
                Icon(
                    imageVector = Icons.Rounded.Close,
                    contentDescription = "清空搜索",
                    tint = c.textSecondary,
                    modifier = Modifier.size(14.dp)
                )
            }
        } else if (onOpenQuickJump != null) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .clip(FluentRadii.ControlShape)
                    .background(c.subtleHover, FluentRadii.ControlShape)
                    .clickable(role = Role.Button, onClick = onOpenQuickJump)
                    .padding(horizontal = 7.dp, vertical = 3.dp)
            ) {
                Text(
                    text = quickJumpBadgeText,
                    style = MaterialTheme.typography.labelMedium,
                    color = c.textSecondary,
                    maxLines = 1
                )
            }
        }
    }
}

// =========================================================================
// Fluent 2 Text Input (`.win-input-elevation` with bottom focus accent bar)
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
    val c = LocalCharkleFluentColors.current
    val interactionSource = remember { MutableInteractionSource() }
    val focused by interactionSource.collectIsFocusedAsState()

    val bg = if (focused) c.controlFillInputActive else c.controlFill
    val bottomLineColor = when {
        isError -> c.danger
        focused -> c.accent
        else -> c.inputBottomRest
    }
    val bottomLineHeight = if (focused || isError) 2.dp else 1.dp

    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        if (!label.isNullOrBlank()) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelMedium,
                color = if (isError) c.danger else c.textSecondary
            )
        }
        Row(
            verticalAlignment = if (singleLine) Alignment.CenterVertically else Alignment.Top,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .defaultMinSize(minHeight = 38.dp)
                .alpha(if (enabled) 1f else 0.55f)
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
                .padding(
                    horizontal = 10.dp,
                    vertical = if (singleLine) 8.dp else 10.dp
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
                        color = c.textTertiary,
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
                    textStyle = textStyle.copy(color = c.textPrimary),
                    cursorBrush = SolidColor(c.accent),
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
                color = if (isError) c.danger else c.textSecondary
            )
        }
    }
}

// =========================================================================
// Fluent 2 Segmented Control (`SegmentedControl.tsx` 4dp track + elevated thumb)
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
    height: Dp = 34.dp
) {
    val c = LocalCharkleFluentColors.current
    val reduceMotion = LocalCharkleReduceMotion.current

    Row(
        modifier = modifier
            .height(height)
            .clip(FluentRadii.ControlShape)
            .background(c.subtleSurface, FluentRadii.ControlShape)
            .border(1.dp, c.strokeControl, FluentRadii.ControlShape)
            .padding(2.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        options.forEachIndexed { idx, opt ->
            val isSelected = idx == selectedIndex
            val bg by animateColorAsState(
                targetValue = if (isSelected) c.cardSolidSurface else Color.Transparent,
                animationSpec = FluentMotion.fastSpec(reduceMotion),
                label = "segBg"
            )
            val fg by animateColorAsState(
                targetValue = if (isSelected) c.textPrimary else c.textSecondary,
                animationSpec = FluentMotion.fastSpec(reduceMotion),
                label = "segFg"
            )
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight()
                    .clip(FluentRadii.ControlShape)
                    .background(bg, FluentRadii.ControlShape)
                    .then(
                        if (isSelected) Modifier.fluentControlElevation(FluentRadii.ControlShape) else Modifier
                    )
                    .semantics {
                        this.selected = isSelected
                        this.contentDescription = opt.contentDescription
                    }
                    .clickable(role = Role.Tab) { onSelect(idx) }
                    .padding(horizontal = 6.dp)
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally)
                ) {
                    if (opt.icon != null) {
                        Icon(
                            imageVector = opt.icon,
                            contentDescription = null,
                            tint = if (isSelected) c.accent else fg,
                            modifier = Modifier.size(15.dp)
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
// Fluent 2 Filter Chip (4dp crisp radius, zero M3 pill/cookie morphing)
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
    val c = LocalCharkleFluentColors.current
    val reduceMotion = LocalCharkleReduceMotion.current

    val bg by animateColorAsState(
        targetValue = if (selected) c.accentSoft else c.controlFill,
        animationSpec = FluentMotion.fasterSpec(reduceMotion),
        label = "chipBg"
    )
    val fg by animateColorAsState(
        targetValue = if (selected) c.accent else c.textPrimary,
        animationSpec = FluentMotion.fasterSpec(reduceMotion),
        label = "chipFg"
    )
    val borderColor = if (selected) c.accentRing else c.strokeControl

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        modifier = modifier
            .alpha(if (enabled) 1f else 0.45f)
            .defaultMinSize(minHeight = 30.dp)
            .clip(FluentRadii.ControlShape)
            .background(bg, FluentRadii.ControlShape)
            .border(1.dp, borderColor, FluentRadii.ControlShape)
            .semantics { this.selected = selected }
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 5.dp)
    ) {
        if (swatchColor != null) {
            Box(
                modifier = Modifier
                    .size(11.dp)
                    .clip(RoundedCornerShape(3.dp))
                    .background(swatchColor)
                    .border(0.75.dp, c.strokeFlyout, RoundedCornerShape(3.dp))
            )
        } else if (leadingIcon != null) {
            Icon(
                imageVector = leadingIcon,
                contentDescription = null,
                tint = if (selected) c.accent else c.textSecondary,
                modifier = Modifier.size(14.dp)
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
// WinUI 3 ToggleSwitch (40x20dp outlined off / accent filled on + thumb stretch)
// =========================================================================

@Composable
fun FluentToggleSwitch(
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true
) {
    val c = LocalCharkleFluentColors.current
    val reduceMotion = LocalCharkleReduceMotion.current
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()

    val trackColor by animateColorAsState(
        targetValue = if (checked) c.accent else Color.Transparent,
        animationSpec = FluentMotion.fasterSpec(reduceMotion),
        label = "switchTrack"
    )
    val borderColor by animateColorAsState(
        targetValue = if (checked) c.accent else c.switchBorder,
        animationSpec = FluentMotion.fasterSpec(reduceMotion),
        label = "switchBorder"
    )
    val thumbColor by animateColorAsState(
        targetValue = if (checked) c.accentText else c.switchThumbOff,
        animationSpec = FluentMotion.fasterSpec(reduceMotion),
        label = "switchThumb"
    )
    val thumbWidth by animateDpAsState(
        targetValue = if (pressed && enabled) 15.dp else 12.dp,
        animationSpec = FluentMotion.fasterSpec(reduceMotion),
        label = "switchThumbWidth"
    )
    val thumbOffset by animateDpAsState(
        targetValue = if (checked) (40.dp - 4.dp - thumbWidth) else 4.dp,
        animationSpec = FluentMotion.fastSpec(reduceMotion),
        label = "switchThumbOffset"
    )

    Box(
        contentAlignment = Alignment.CenterStart,
        modifier = modifier
            .alpha(if (enabled) 1f else 0.45f)
            .size(width = 40.dp, height = 20.dp)
            .clip(CircleShape)
            .background(trackColor, CircleShape)
            .border(1.dp, borderColor, CircleShape)
            .clickable(
                enabled = enabled,
                interactionSource = interactionSource,
                indication = null,
                role = Role.Switch,
                onClick = { onCheckedChange(!checked) }
            )
    ) {
        Box(
            modifier = Modifier
                .offset(x = thumbOffset)
                .size(width = thumbWidth, height = 12.dp)
                .clip(CircleShape)
                .background(thumbColor, CircleShape)
        )
    }
}

// =========================================================================
// Fluent 2 Navigation Row (`SidebarView.tsx` NavRow with 3dp x 16dp accent bar)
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
    val c = LocalCharkleFluentColors.current
    val reduceMotion = LocalCharkleReduceMotion.current
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()

    val bg by animateColorAsState(
        targetValue = when {
            active -> c.navSelected
            pressed -> c.subtleActive
            else -> Color.Transparent
        },
        animationSpec = FluentMotion.fasterSpec(reduceMotion),
        label = "navRowBg"
    )

    Box(
        modifier = modifier
            .fillMaxWidth()
            .height(38.dp)
            .clip(FluentRadii.ControlShape)
            .background(bg, FluentRadii.ControlShape)
            .semantics { this.selected = active }
            .clickable(
                interactionSource = interactionSource,
                indication = ripple(),
                role = Role.Tab,
                onClick = onClick
            )
    ) {
        if (active) {
            Box(
                modifier = Modifier
                    .align(Alignment.CenterStart)
                    .size(width = 3.dp, height = 16.dp)
                    .clip(CircleShape)
                    .background(c.accent)
            )
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxSize()
                .padding(start = 10.dp + indentDp, end = 8.dp)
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
                    modifier = Modifier.size(17.dp)
                )
            } else if (vectorIcon != null) {
                Icon(
                    imageVector = vectorIcon,
                    contentDescription = null,
                    tint = if (active) c.accent else c.textSecondary,
                    modifier = Modifier.size(17.dp)
                )
            }
            Text(
                text = label,
                style = MaterialTheme.typography.bodyMedium.copy(
                    fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal
                ),
                color = c.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            if (dotColor != null) {
                Box(
                    modifier = Modifier
                        .size(7.dp)
                        .clip(CircleShape)
                        .background(dotColor)
                )
            }
            if (isPinnedOffline) {
                Icon(
                    imageVector = Icons.Rounded.PushPin,
                    contentDescription = "已离线置顶",
                    tint = c.textTertiary,
                    modifier = Modifier.size(13.dp)
                )
            }
            if (!badgeText.isNullOrBlank()) {
                Text(
                    text = badgeText,
                    style = MaterialTheme.typography.labelMedium,
                    color = c.textTertiary,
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
// Fluent 2 Settings Section Card & Hairline Dividers (`SettingsChrome.tsx`)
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
    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        if (!title.isNullOrBlank() || action != null) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 2.dp),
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
                            style = MaterialTheme.typography.titleSmall,
                            color = c.textPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    if (!caption.isNullOrBlank()) {
                        Text(
                            text = caption,
                            style = MaterialTheme.typography.bodySmall,
                            color = c.textTertiary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
                if (action != null) {
                    action()
                }
            }
        }
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(FluentRadii.CardShape)
                .background(c.cardSolidSurface, FluentRadii.CardShape)
                .fluentCardBorder(FluentRadii.CardShape),
            content = content
        )
    }
}

@Composable
fun FluentCardDivider(
    modifier: Modifier = Modifier,
    horizontalInset: Dp = 14.dp
) {
    val c = LocalCharkleFluentColors.current
    Box(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = horizontalInset)
            .height(1.dp)
            .background(c.strokeDivider)
    )
}

@Composable
fun FluentHairlineDivider(modifier: Modifier = Modifier) {
    val c = LocalCharkleFluentColors.current
    Box(
        modifier = modifier
            .fillMaxWidth()
            .height(1.dp)
            .background(c.strokeDivider)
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
    val subColor = when (subtitleTone) {
        FluentSubtitleTone.Positive -> c.success
        FluentSubtitleTone.Warning -> c.warning
        FluentSubtitleTone.Destructive -> c.danger
        FluentSubtitleTone.Default -> c.textSecondary
    }
    val clickMod = if (onClick != null) {
        Modifier.clickable(role = Role.Button, onClick = onClick)
    } else {
        Modifier
    }

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = modifier
            .fillMaxWidth()
            .then(clickMod)
            .padding(horizontal = 14.dp, vertical = 12.dp)
    ) {
        if (icon != null) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = iconTint ?: c.textSecondary,
                modifier = Modifier.size(19.dp)
            )
        }
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
                color = c.textPrimary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            if (!subtitle.isNullOrBlank()) {
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = subColor,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
        if (trailing != null) {
            trailing()
        }
    }
}

/**
 * Full-row clickable Fluent disclosure header (`CharkleDisclosureGroup` parity).
 */
@Composable
fun FluentDisclosureHeader(
    title: String,
    expanded: Boolean,
    onToggle: () -> Unit,
    modifier: Modifier = Modifier,
    countText: String? = null,
    trailing: (@Composable () -> Unit)? = null
) {
    val c = LocalCharkleFluentColors.current
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        modifier = modifier
            .fillMaxWidth()
            .clip(FluentRadii.ControlShape)
            .clickable(role = Role.Button, onClick = onToggle)
            .padding(horizontal = 6.dp, vertical = 6.dp)
    ) {
        Icon(
            imageVector = if (expanded) Icons.Rounded.KeyboardArrowDown else Icons.AutoMirrored.Rounded.KeyboardArrowRight,
            contentDescription = if (expanded) "收起" else "展开",
            tint = c.textTertiary,
            modifier = Modifier.size(16.dp)
        )
        Text(
            text = title,
            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
            color = c.textSecondary,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f)
        )
        if (!countText.isNullOrBlank()) {
            Text(
                text = countText,
                style = MaterialTheme.typography.labelMedium,
                color = c.textTertiary
            )
        }
        if (trailing != null) {
            trailing()
        }
    }
}

// =========================================================================
// Fluent 2 Phone Bottom Nav Bar & Tablet Workspace Status Bar
// =========================================================================

data class FluentNavDestination(
    val id: String,
    val label: String,
    val duotoneIconName: String,
    val calmCount: Int = 0
)

/**
 * Sleek Phone Fluent 2 docked navigation bar (replaces M3 floating dual-island pill):
 * - Calm `railSurface` with 1dp top hairline divider
 * - Signature 18dp x 3dp rounded accent indicator bar on the active item
 * - Quiet neutral tabular numeral for Inbox count (zero loud accent badges per `DESIGN.md §7.7`)
 * - Compact right sync-status indicator button opening the Fluent Sync Status sheet
 */
@Composable
fun FluentPhoneBottomBar(
    destinations: List<FluentNavDestination>,
    activeId: String,
    onSelect: (String) -> Unit,
    onReselectLibrary: () -> Unit,
    syncDotColor: Color,
    isSyncing: Boolean,
    onOpenSyncStatus: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val reduceMotion = LocalCharkleReduceMotion.current

    Column(
        modifier = modifier
            .fillMaxWidth()
            .background(c.railSurface)
    ) {
        FluentHairlineDivider()
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .height(54.dp)
                .padding(horizontal = 8.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            destinations.forEach { dest ->
                val selected = dest.id == activeId
                val bg by animateColorAsState(
                    targetValue = if (selected) c.navSelected else Color.Transparent,
                    animationSpec = FluentMotion.fasterSpec(reduceMotion),
                    label = "phoneNavBg"
                )
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxHeight()
                        .clip(FluentRadii.ControlShape)
                        .background(bg, FluentRadii.ControlShape)
                        .semantics { this.selected = selected }
                        .clickable(role = Role.Tab) {
                            if (selected && dest.id == "library") {
                                onReselectLibrary()
                            } else {
                                onSelect(dest.id)
                            }
                        }
                ) {
                    if (selected) {
                        Box(
                            modifier = Modifier
                                .align(Alignment.BottomCenter)
                                .padding(bottom = 2.dp)
                                .size(width = 18.dp, height = 3.dp)
                                .clip(CircleShape)
                                .background(c.accent)
                        )
                    }
                    Row(
                        modifier = Modifier
                            .align(Alignment.Center)
                            .padding(horizontal = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp)
                    ) {
                        CharkleDuotoneIcon(
                            name = dest.duotoneIconName,
                            contentDescription = null,
                            active = selected,
                            modifier = Modifier.size(17.dp)
                        )
                        Text(
                            text = dest.label,
                            style = MaterialTheme.typography.labelLarge.copy(
                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal
                            ),
                            color = if (selected) c.textPrimary else c.textSecondary,
                            maxLines = 1,
                            softWrap = false,
                            overflow = TextOverflow.Ellipsis
                        )
                        if (dest.calmCount > 0) {
                            Text(
                                text = if (dest.calmCount > 99) "99+" else dest.calmCount.toString(),
                                style = MaterialTheme.typography.labelMedium,
                                color = c.textTertiary,
                                maxLines = 1,
                                softWrap = false
                            )
                        }
                    }
                }
            }

            // Compact sync status trigger matching Windows WorkspaceStatusBar
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(width = 40.dp, height = 40.dp)
                    .clip(FluentRadii.ControlShape)
                    .clickable(role = Role.Button, onClick = onOpenSyncStatus)
            ) {
                if (isSyncing) {
                    FluentSpinningSyncIcon(tint = c.accent)
                } else {
                    Box(
                        modifier = Modifier
                            .size(8.dp)
                            .clip(CircleShape)
                            .background(syncDotColor)
                    )
                }
            }
        }
    }
}

/**
 * Windows 11 `WorkspaceStatusBar.tsx` 1:1 counterpart for Tablet / Foldable & Drawer Footer:
 * Left tabular asset/selection count + Right live sync status button.
 */
@Composable
fun FluentWorkspaceStatusBar(
    countText: String?,
    syncSummary: String,
    dotColor: Color,
    isSyncing: Boolean,
    isError: Boolean,
    onClickSync: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    Column(
        modifier = modifier
            .fillMaxWidth()
            .background(c.railSurface)
    ) {
        FluentHairlineDivider()
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .height(36.dp)
                .padding(horizontal = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text(
                text = countText.orEmpty(),
                style = MaterialTheme.typography.labelMedium,
                color = c.textSecondary,
                maxLines = 1
            )
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(7.dp),
                modifier = Modifier
                    .clip(FluentRadii.ControlShape)
                    .clickable(role = Role.Button, onClick = onClickSync)
                    .padding(horizontal = 8.dp, vertical = 4.dp)
            ) {
                if (isSyncing) {
                    FluentSpinningSyncIcon(tint = c.accent)
                } else {
                    Box(
                        modifier = Modifier
                            .size(7.dp)
                            .clip(CircleShape)
                            .background(dotColor)
                    )
                }
                Text(
                    text = syncSummary,
                    style = MaterialTheme.typography.labelMedium,
                    color = if (isError) c.danger else c.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }
    }
}

@Composable
private fun FluentSpinningSyncIcon(tint: Color, size: Dp = 15.dp) {
    val reduceMotion = LocalCharkleReduceMotion.current
    val angle = if (reduceMotion) {
        0f
    } else {
        val transition = rememberInfiniteTransition(label = "fluentSyncSpin")
        val animated by transition.animateFloat(
            initialValue = 0f,
            targetValue = 360f,
            animationSpec = infiniteRepeatable(
                animation = tween(durationMillis = 1000, easing = LinearEasing),
                repeatMode = RepeatMode.Restart
            ),
            label = "syncAngle"
        )
        animated
    }
    Icon(
        imageVector = Icons.Rounded.Sync,
        contentDescription = "正在同步",
        tint = tint,
        modifier = Modifier
            .size(size)
            .graphicsLayer { rotationZ = angle }
    )
}

// =========================================================================
// Fluent 2 InfoBar Toast (`ToastHost.tsx` 8dp Acrylic card)
// =========================================================================

@Composable
fun FluentInfoBarToast(
    message: String,
    tone: AppToastTone = AppToastTone.Info,
    actionLabel: String? = null,
    onAction: (() -> Unit)? = null,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = LocalCharkleFluentColors.current
    val (icon, iconTint) = when (tone) {
        AppToastTone.Success -> Icons.Rounded.CheckCircle to c.success
        AppToastTone.Warning -> Icons.Rounded.WarningAmber to c.warning
        AppToastTone.Error -> Icons.Rounded.ErrorOutline to c.danger
        AppToastTone.Info -> Icons.Rounded.Info to c.accent
    }

    Surface(
        shape = FluentRadii.OverlayShape,
        color = c.acrylicSurface,
        contentColor = c.textPrimary,
        shadowElevation = 6.dp,
        modifier = modifier
            .widthIn(max = 420.dp)
            .fluentFlyoutBorder(FluentRadii.OverlayShape)
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.padding(start = 12.dp, end = 8.dp, top = 9.dp, bottom = 9.dp)
        ) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = iconTint,
                modifier = Modifier.size(17.dp)
            )
            Text(
                text = message,
                style = MaterialTheme.typography.bodyMedium,
                color = c.textPrimary,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false)
            )
            if (!actionLabel.isNullOrBlank() && onAction != null) {
                FluentButton(
                    onClick = {
                        onAction()
                        onDismiss()
                    },
                    variant = FluentButtonVariant.Standard,
                    size = FluentButtonSize.Xs
                ) {
                    Text(actionLabel, style = MaterialTheme.typography.labelMedium)
                }
            }
            FluentIconButton(
                icon = Icons.Rounded.Close,
                contentDescription = "关闭提示",
                onClick = onDismiss,
                iconSize = 14.dp,
                buttonSize = 26.dp
            )
        }
    }
}

// =========================================================================
// WinUI 3 ContentDialog Shell (`ModalShell.tsx`, 10dp radius + tinted footer)
// =========================================================================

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
    val c = LocalCharkleFluentColors.current
    Dialog(
        onDismissRequest = onDismissRequest,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Surface(
            shape = FluentRadii.DialogShape,
            color = c.elevatedSurface,
            contentColor = c.textPrimary,
            shadowElevation = 14.dp,
            modifier = modifier
                .fillMaxWidth(0.92f)
                .widthIn(max = 460.dp)
                .fluentFlyoutBorder(FluentRadii.DialogShape)
        ) {
            Column(modifier = Modifier.fillMaxWidth()) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 20.dp, vertical = 18.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(
                            text = title,
                            style = MaterialTheme.typography.headlineSmall,
                            color = c.textPrimary
                        )
                        if (!subtitle.isNullOrBlank()) {
                            Text(
                                text = subtitle,
                                style = MaterialTheme.typography.bodySmall,
                                color = c.textSecondary
                            )
                        }
                    }
                    content()
                }
                if (dismissButton != null || confirmButton != null) {
                    FluentHairlineDivider()
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .background(c.railSurface)
                            .padding(horizontal = 20.dp, vertical = 12.dp),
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

// =========================================================================
// Crisp Fluent 2 Progress, Spinner, Sheet Drag Handle & Brand Mark
// =========================================================================

@Composable
fun FluentProgressBar(
    progress: Float,
    modifier: Modifier = Modifier,
    color: Color = LocalCharkleFluentColors.current.accent,
    trackColor: Color = LocalCharkleFluentColors.current.subtleSurface
) {
    val clamped = progress.coerceIn(0f, 1f)
    Box(
        modifier = modifier
            .fillMaxWidth()
            .height(3.dp)
            .clip(CircleShape)
            .background(trackColor)
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth(clamped.coerceAtLeast(0.04f))
                .fillMaxHeight()
                .clip(CircleShape)
                .background(color)
        )
    }
}

@Composable
fun FluentSpinner(
    modifier: Modifier = Modifier,
    size: Dp = 24.dp,
    strokeWidth: Dp = 2.dp,
    color: Color = LocalCharkleFluentColors.current.accent
) {
    val c = LocalCharkleFluentColors.current
    CircularProgressIndicator(
        modifier = modifier.size(size),
        strokeWidth = strokeWidth,
        color = color,
        trackColor = c.subtleSurface
    )
}

@Composable
fun FluentSheetDragHandle(modifier: Modifier = Modifier) {
    val c = LocalCharkleFluentColors.current
    Box(
        modifier = modifier
            .fillMaxWidth()
            .padding(top = 8.dp, bottom = 6.dp),
        contentAlignment = Alignment.Center
    ) {
        Box(
            modifier = Modifier
                .size(width = 32.dp, height = 3.dp)
                .clip(CircleShape)
                .background(c.textTertiary.copy(alpha = 0.45f))
        )
    }
}

/**
 * Charkle brand emblem matching Windows `CharkleBrandMark` (`Charkle-Light` / `Charkle-Dark`).
 */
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
