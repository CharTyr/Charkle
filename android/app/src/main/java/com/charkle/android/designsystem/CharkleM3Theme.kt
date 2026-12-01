@file:OptIn(ExperimentalMaterial3ExpressiveApi::class)

package com.charkle.android.designsystem

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.os.Build
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.CornerBasedShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialExpressiveTheme
import androidx.compose.material3.MotionScheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat
import java.util.Locale

/**
 * Google Material 3 (M3 Expressive + M3 Adaptive) concentric shape system for Charkle Android.
 * Follows root `DESIGN.md §3.2` concentric corner formula (`inner = max(4, outer - padding)`).
 */
object M3Radii {
    val ExtraSmall = 8.dp
    val Small = 12.dp
    val Medium = 16.dp
    val Large = 20.dp
    val ExtraLarge = 28.dp

    val ExtraSmallShape: CornerBasedShape = RoundedCornerShape(ExtraSmall)
    val SmallShape: CornerBasedShape = RoundedCornerShape(Small)
    val MediumShape: CornerBasedShape = RoundedCornerShape(Medium)
    val LargeShape: CornerBasedShape = RoundedCornerShape(Large)
    val ExtraLargeShape: CornerBasedShape = RoundedCornerShape(ExtraLarge)
    val SheetTopShape: CornerBasedShape = RoundedCornerShape(topStart = ExtraLarge, topEnd = ExtraLarge)
    val PillShape: Shape = CircleShape

    /**
     * Android 16 / M3 Expressive segmented card group item shape:
     * Outer corners `20dp`, adjacent inner corners `4dp` separated by `2dp` vertical gap.
     */
    fun segmentedItemShape(
        index: Int,
        count: Int,
        outerRadius: Dp = Large,
        innerRadius: Dp = 4.dp
    ): RoundedCornerShape {
        if (count <= 1) return RoundedCornerShape(outerRadius)
        return when (index) {
            0 -> RoundedCornerShape(
                topStart = outerRadius,
                topEnd = outerRadius,
                bottomStart = innerRadius,
                bottomEnd = innerRadius
            )
            count - 1 -> RoundedCornerShape(
                topStart = innerRadius,
                topEnd = innerRadius,
                bottomStart = outerRadius,
                bottomEnd = outerRadius
            )
            else -> RoundedCornerShape(innerRadius)
        }
    }

    /**
     * M3 Expressive connected horizontal button group item shape:
     * Outer ends stay pill-rounded (`24dp`), inner corners rest at `6dp` and morph to `16dp` when active or pressed.
     */
    fun connectedButtonShape(
        index: Int,
        count: Int,
        activeOrPressed: Boolean,
        outerRadius: Dp = 24.dp
    ): RoundedCornerShape {
        if (count <= 1 || activeOrPressed) {
            return RoundedCornerShape(if (activeOrPressed && count > 1) 18.dp else outerRadius)
        }
        val inner = 6.dp
        return when (index) {
            0 -> RoundedCornerShape(
                topStart = outerRadius,
                bottomStart = outerRadius,
                topEnd = inner,
                bottomEnd = inner
            )
            count - 1 -> RoundedCornerShape(
                topStart = inner,
                bottomStart = inner,
                topEnd = outerRadius,
                bottomEnd = outerRadius
            )
            else -> RoundedCornerShape(inner)
        }
    }
}

/**
 * M3 Expressive physics-based spring tokens with automatic `reduceMotion` accessibility fallback (`DESIGN.md §6`).
 */
object M3Motion {
    fun <T> fastSpatial(reduceMotion: Boolean): FiniteAnimationSpec<T> =
        if (reduceMotion) snap() else spring(dampingRatio = 0.78f, stiffness = 620f)

    fun <T> defaultSpatial(reduceMotion: Boolean): FiniteAnimationSpec<T> =
        if (reduceMotion) snap() else spring(dampingRatio = 0.82f, stiffness = 420f)

    fun <T> slowSpatial(reduceMotion: Boolean): FiniteAnimationSpec<T> =
        if (reduceMotion) snap() else spring(dampingRatio = 0.86f, stiffness = 290f)

    fun <T> fastEffects(reduceMotion: Boolean): FiniteAnimationSpec<T> =
        if (reduceMotion) snap() else spring(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = 1200f)

    fun <T> defaultEffects(reduceMotion: Boolean): FiniteAnimationSpec<T> =
        if (reduceMotion) tween(durationMillis = 120) else spring(dampingRatio = Spring.DampingRatioNoBouncy, stiffness = 680f)
}

val CharkleM3Shapes = Shapes(
    extraSmall = M3Radii.ExtraSmallShape,
    small = M3Radii.SmallShape,
    medium = M3Radii.MediumShape,
    large = M3Radii.LargeShape,
    extraLarge = M3Radii.ExtraLargeShape
)

/**
 * Native Android Material 3 Typography (`DESIGN.md §4.1`):
 * Enforces `>= 12sp` readable floor and `tnum` tabular numerals on counts, dimensions, and badges.
 */
val CharkleM3Typography = Typography(
    displaySmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Bold,
        fontSize = 30.sp,
        lineHeight = 36.sp,
        letterSpacing = (-0.5).sp,
        fontFeatureSettings = "tnum"
    ),
    headlineMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 24.sp,
        lineHeight = 30.sp,
        letterSpacing = (-0.3).sp
    ),
    headlineSmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 20.sp,
        lineHeight = 26.sp,
        letterSpacing = (-0.2).sp
    ),
    titleLarge = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 18.sp,
        lineHeight = 24.sp
    ),
    titleMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 16.sp,
        lineHeight = 22.sp
    ),
    titleSmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 14.sp,
        lineHeight = 20.sp
    ),
    bodyLarge = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 15.sp,
        lineHeight = 22.sp
    ),
    bodyMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 14.sp,
        lineHeight = 20.sp
    ),
    bodySmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 12.sp,
        lineHeight = 17.sp
    ),
    labelLarge = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Medium,
        fontSize = 13.5.sp,
        lineHeight = 18.sp,
        fontFeatureSettings = "tnum"
    ),
    labelMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Medium,
        fontSize = 12.sp,
        lineHeight = 16.sp,
        fontFeatureSettings = "tnum"
    ),
    labelSmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Medium,
        fontSize = 12.sp,
        lineHeight = 16.sp,
        fontFeatureSettings = "tnum"
    )
)

/**
 * Sanitizes system dynamic seed colors so UI chrome never drifts into forbidden violet hues (`OKLCH / HSL 270-330 deg`).
 * Falls back cleanly to Studio Cobalt (`null` -> `#2A60E0` / `#5B8DEF`) when a wallpaper seed lands in violet.
 */
fun sanitizeNonVioletSystemSeed(sourceHex: String?): String? {
    val rgb = parseHexRgbTriple(sourceHex) ?: return null
    val (h, s, _) = rgbToHsl(rgb.first, rgb.second, rgb.third)
    if (s >= 0.14 && h in 270.0..330.0) {
        return null
    }
    return sourceHex
}

internal fun buildM3ColorScheme(c: CharkleFluentColors): ColorScheme {
    val accentRgb = parseHexRgbTriple(c.accentHex) ?: Triple(0x2A, 0x60, 0xE0)
    val (h, s, _) = rgbToHsl(accentRgb.first, accentRgb.second, accentRgb.third)

    return if (!c.isDark) {
        val primaryContainerRgb = hslToRgb(h, s.coerceAtMost(0.75), 0.91)
        val onPrimaryContainerRgb = hslToRgb(h, s.coerceAtMost(0.82), 0.18)
        val secondaryContainerRgb = hslToRgb(h, (s * 0.38).coerceAtMost(0.32), 0.90)
        val onSecondaryContainerRgb = hslToRgb(h, (s * 0.45).coerceAtMost(0.40), 0.16)
        lightColorScheme(
            primary = c.accent,
            onPrimary = c.accentText,
            primaryContainer = Color(primaryContainerRgb.first, primaryContainerRgb.second, primaryContainerRgb.third),
            onPrimaryContainer = Color(onPrimaryContainerRgb.first, onPrimaryContainerRgb.second, onPrimaryContainerRgb.third),
            secondary = Color(0xFF4A5873),
            onSecondary = Color.White,
            secondaryContainer = Color(secondaryContainerRgb.first, secondaryContainerRgb.second, secondaryContainerRgb.third),
            onSecondaryContainer = Color(onSecondaryContainerRgb.first, onSecondaryContainerRgb.second, onSecondaryContainerRgb.third),
            tertiary = Color(0xFF4E7D96),
            onTertiary = Color.White,
            tertiaryContainer = Color(0xFFD8ECF7),
            onTertiaryContainer = Color(0xFF103346),
            background = c.canvasSurface,
            onBackground = c.textPrimary,
            surface = c.canvasSurface,
            onSurface = c.textPrimary,
            surfaceVariant = c.subtleSurface,
            onSurfaceVariant = c.textSecondary,
            surfaceContainerLowest = Color(0xFFFFFFFF),
            surfaceContainerLow = c.railSurface,
            surfaceContainer = Color(0xFFECECEF),
            surfaceContainerHigh = Color(0xFFE4E5E9),
            surfaceContainerHighest = Color(0xFFDCDDE2),
            outline = c.textTertiary,
            outlineVariant = c.strokeDivider,
            error = c.danger,
            onError = Color.White,
            errorContainer = Color(0xFFFCE8E6),
            onErrorContainer = Color(0xFF690005),
            inverseSurface = Color(0xFF222429),
            inverseOnSurface = Color(0xFFF4F5F7),
            inversePrimary = Color(0xFF8BB0FF)
        )
    } else {
        val primaryContainerRgb = hslToRgb(h, s.coerceAtMost(0.68), 0.24)
        val onPrimaryContainerRgb = hslToRgb(h, s.coerceAtMost(0.85), 0.88)
        val secondaryContainerRgb = hslToRgb(h, (s * 0.36).coerceAtMost(0.30), 0.22)
        val onSecondaryContainerRgb = hslToRgb(h, (s * 0.40).coerceAtMost(0.42), 0.88)
        darkColorScheme(
            primary = c.accent,
            onPrimary = c.accentText,
            primaryContainer = Color(primaryContainerRgb.first, primaryContainerRgb.second, primaryContainerRgb.third),
            onPrimaryContainer = Color(onPrimaryContainerRgb.first, onPrimaryContainerRgb.second, onPrimaryContainerRgb.third),
            secondary = Color(0xFFA6B6D4),
            onSecondary = Color(0xFF182438),
            secondaryContainer = Color(secondaryContainerRgb.first, secondaryContainerRgb.second, secondaryContainerRgb.third),
            onSecondaryContainer = Color(onSecondaryContainerRgb.first, onSecondaryContainerRgb.second, onSecondaryContainerRgb.third),
            tertiary = Color(0xFF86B8D2),
            onTertiary = Color(0xFF0E2E3F),
            tertiaryContainer = Color(0xFF1E4357),
            onTertiaryContainer = Color(0xFFD2ECF9),
            background = c.canvasSurface,
            onBackground = c.textPrimary,
            surface = c.canvasSurface,
            onSurface = c.textPrimary,
            surfaceVariant = c.subtleSurface,
            onSurfaceVariant = c.textSecondary,
            surfaceContainerLowest = Color(0xFF0E0F12),
            surfaceContainerLow = c.railSurface,
            surfaceContainer = Color(0xFF1C1E23),
            surfaceContainerHigh = Color(0xFF25272E),
            surfaceContainerHighest = Color(0xFF2F323B),
            outline = c.textTertiary,
            outlineVariant = c.strokeDivider,
            error = c.danger,
            onError = Color(0xFF490006),
            errorContainer = Color(0xFF5C1916),
            onErrorContainer = Color(0xFFFFDAD6),
            inverseSurface = Color(0xFFF2F3F5),
            inverseOnSurface = Color(0xFF18191C),
            inversePrimary = Color(0xFF2A60E0)
        )
    }
}

/**
 * Root Google Material 3 Expressive theme for Charkle Android:
 * - High-purity studio neutral canvas (`#F5F5F6` Light / `#141518` Dark) keeping artwork color-accurate
 * - Studio Cobalt default accent (`#2A60E0` / `#5B8DEF`) + optional WCAG-calibrated Android 12+ system dynamic accent
 * - Official `MaterialExpressiveTheme` + `MotionScheme.expressive()` physics springs
 */
@Composable
fun CharkleM3Theme(
    appearanceMode: CharkleAppearanceMode = CharkleAppearanceMode.System,
    followSystemAccentOnControls: Boolean = false,
    useWallpaperWorkspaceTint: Boolean = false,
    content: @Composable () -> Unit
) {
    val context = LocalContext.current
    val reduceMotion = rememberReduceMotionEnabled()
    val darkTheme = when (appearanceMode) {
        CharkleAppearanceMode.System -> isSystemInDarkTheme()
        CharkleAppearanceMode.Light -> false
        CharkleAppearanceMode.Dark -> true
    }

    val studioColors = remember(darkTheme, followSystemAccentOnControls, useWallpaperWorkspaceTint, context) {
        val rawSystemHex: String? = if (
            (followSystemAccentOnControls || useWallpaperWorkspaceTint) &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
        ) {
            runCatching {
                val sys = if (darkTheme) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
                val argb = sys.primary.toArgb()
                String.format(Locale.ROOT, "#%06X", argb and 0xFFFFFF)
            }.getOrNull()
        } else {
            null
        }
        val safeSystemHex = sanitizeNonVioletSystemSeed(rawSystemHex)

        val accentPalette = deriveFluentAccentPalette(
            sourceHex = if (followSystemAccentOnControls) safeSystemHex else null,
            isDark = darkTheme
        )
        val workspacePalette = deriveWorkspaceTintPalette(
            sourceHex = if (useWallpaperWorkspaceTint) safeSystemHex else null,
            isDark = darkTheme
        )
        // Preserve pure neutral gallery canvas (`#F5F5F6` / `#141518`) even when shell tint is enabled (`DESIGN.md §1.1`).
        val pureCanvas = if (darkTheme) Color(0xFF141518) else Color(0xFFF5F5F6)
        buildFluentColors(
            isDark = darkTheme,
            accentPalette = accentPalette,
            workspacePalette = workspacePalette.copy(canvas = pureCanvas)
        )
    }

    val m3Scheme = remember(studioColors) { buildM3ColorScheme(studioColors) }
    val extended = remember(studioColors) {
        CharkleExtendedColors(
            positive = studioColors.success,
            warning = studioColors.warning,
            inkTertiary = studioColors.textTertiary,
            isDark = studioColors.isDark
        )
    }

    val view = LocalView.current
    if (!view.isInEditMode) {
        SideEffect {
            val window = view.context.findActivityInternal()?.window ?: return@SideEffect
            WindowCompat.getInsetsController(window, view).apply {
                isAppearanceLightStatusBars = !darkTheme
                isAppearanceLightNavigationBars = !darkTheme
            }
        }
    }

    CompositionLocalProvider(
        LocalCharkleFluentColors provides studioColors,
        LocalCharkleExtendedColors provides extended,
        LocalCharkleReduceMotion provides reduceMotion,
        LocalContentColor provides studioColors.textPrimary
    ) {
        MaterialExpressiveTheme(
            colorScheme = m3Scheme,
            motionScheme = MotionScheme.expressive(),
            shapes = CharkleM3Shapes,
            typography = CharkleM3Typography,
            content = content
        )
    }
}

@Composable
fun rememberM3AmbientTintBrush(
    dominantHex: String?,
    isDark: Boolean,
    variant: AmbientTintVariant,
    colorProofingEnabled: Boolean = false
): Brush = rememberFluentAmbientTintBrush(
    dominantHex = dominantHex,
    isDark = isDark,
    variant = variant,
    colorProofingEnabled = colorProofingEnabled
)

private tailrec fun Context.findActivityInternal(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivityInternal()
    else -> null
}
