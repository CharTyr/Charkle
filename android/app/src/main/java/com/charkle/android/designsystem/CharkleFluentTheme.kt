package com.charkle.android.designsystem

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.os.Build
import android.provider.Settings
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.SpringSpec
import androidx.compose.animation.core.TweenSpec
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.dynamicDarkColorScheme
import androidx.compose.material3.dynamicLightColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Windows 11 Fluent 2 geometry scale (4dp grid; eliminates oversized pill/cookie chrome).
 * Canonical authority: `DESIGN.md` & `.trellis/spec/windows/fluent2-design-system.md §4.5`.
 */
object FluentRadii {
    val Control = 4.dp
    val Search = 8.dp
    val Card = 8.dp
    val Overlay = 8.dp
    val Dialog = 10.dp
    val Pill = 999.dp

    val ControlShape = RoundedCornerShape(Control)
    val SearchShape = RoundedCornerShape(Search)
    val CardShape = RoundedCornerShape(Card)
    val OverlayShape = RoundedCornerShape(Overlay)
    val DialogShape = RoundedCornerShape(Dialog)
}

/**
 * Windows 11 Fluent 2 motion tokens (WinUI 3 fast-out decelerate curves, zero ease-in exits).
 */
object FluentMotion {
    val EaseOut = CubicBezierEasing(0f, 0f, 0f, 1f)
    val EaseInOut = CubicBezierEasing(0.77f, 0f, 0.175f, 1f)

    const val DurationFaster = 83
    const val DurationFast = 167
    const val DurationNormal = 250
    const val DurationExit = 135

    fun <T> fasterSpec(reduceMotion: Boolean): FiniteAnimationSpec<T> =
        if (reduceMotion) snap() else tween(durationMillis = DurationFaster, easing = EaseOut)

    fun <T> fastSpec(reduceMotion: Boolean): FiniteAnimationSpec<T> =
        if (reduceMotion) snap() else tween(durationMillis = DurationFast, easing = EaseOut)

    fun <T> normalSpec(reduceMotion: Boolean): FiniteAnimationSpec<T> =
        if (reduceMotion) snap() else tween(durationMillis = DurationNormal, easing = EaseOut)

    fun <T> exitSpec(reduceMotion: Boolean): FiniteAnimationSpec<T> =
        if (reduceMotion) snap() else tween(durationMillis = DurationExit, easing = EaseOut)

    fun <T> snappySpring(reduceMotion: Boolean): FiniteAnimationSpec<T> =
        if (reduceMotion) snap() else spring(stiffness = 480f, dampingRatio = 0.82f)

    fun floatTween(durationMs: Int = DurationFast): TweenSpec<Float> =
        tween(durationMillis = durationMs, easing = EaseOut)

    fun indicatorSpring(): SpringSpec<Float> =
        spring(stiffness = 480f, dampingRatio = 0.82f)
}

enum class CharkleAppearanceMode {
    System,
    Light,
    Dark
}

enum class AmbientTintVariant {
    Inspector,
    QuickLook
}

@Immutable
data class FluentAccentPalette(
    val accentHex: String,
    val hoverHex: String,
    val pressedHex: String,
    val accent: Color,
    val hover: Color,
    val pressed: Color,
    val soft: Color,
    val ring: Color,
    val text: Color
)

@Immutable
data class WorkspaceTintPalette(
    val sourceHex: String?,
    val rail: Color,
    val topBar: Color,
    val canvas: Color,
    val inspector: Color,
    val navSelected: Color,
    val search: Color,
    val searchHover: Color,
    val card: Color,
    val cardSolid: Color,
    val field: Color,
    val acrylicHeader: Color,
    val acrylicBar: Color
)

@Immutable
data class CharkleFluentColors(
    val isDark: Boolean,
    // Workspace Mica / Layer Surfaces
    val railSurface: Color,
    val topBarSurface: Color,
    val canvasSurface: Color,
    val inspectorSurface: Color,
    val elevatedSurface: Color,
    val cardSurface: Color,
    val cardSolidSurface: Color,
    val subtleSurface: Color,
    val fieldSurface: Color,
    // Control & Subtle Interaction Fills
    val controlFill: Color,
    val controlFillHover: Color,
    val controlFillPressed: Color,
    val controlFillInputActive: Color,
    val subtleHover: Color,
    val subtleActive: Color,
    val navSelected: Color,
    val searchFill: Color,
    // Fluent 2 1dp Elevation & Surface Strokes
    val strokeControl: Color,
    val strokeControlBevel: Color,
    val strokeCard: Color,
    val strokeFlyout: Color,
    val strokeDivider: Color,
    val strokeAccentTop: Color,
    val strokeAccentBevel: Color,
    val inputBottomRest: Color,
    val switchBorder: Color,
    val switchThumbOff: Color,
    // Transient Acrylic & Smoke Surfaces
    val acrylicSurface: Color,
    val acrylicHeaderSurface: Color,
    val acrylicBarSurface: Color,
    val acrylicDarkSurface: Color,
    val smokeScrim: Color,
    // Transparent Media Checkerboard Stage
    val alphaStageA: Color,
    val alphaStageB: Color,
    // Typography Ink Hierarchy
    val textPrimary: Color,
    val textSecondary: Color,
    val textTertiary: Color,
    // Accent & Semantic Roles
    val accent: Color,
    val accentHover: Color,
    val accentPressed: Color,
    val accentSoft: Color,
    val accentRing: Color,
    val accentText: Color,
    val accentHex: String,
    val success: Color,
    val successSoft: Color,
    val warning: Color,
    val warningSoft: Color,
    val danger: Color,
    val dangerSoft: Color
)

@Immutable
data class CharkleExtendedColors(
    val positive: Color,
    val warning: Color,
    val inkTertiary: Color,
    val isDark: Boolean
)

object CharklePaletteTokens {
    /** 10 calibrated low-saturation studio filter swatches (`DESIGN.md §2.4`). */
    val filterSwatches: List<String> = listOf(
        "#1E2024", "#5C6B73", "#3D5A80", "#4E7D96", "#6B8E76",
        "#D4A373", "#BA6B55", "#E5B243", "#C8B8A6", "#F0EEE9"
    )

    /** Folder color presets aligned with Windows `FOLDER_PRESET_COLORS` + studio palette. */
    val folderPalette: List<String> = listOf(
        "#2A60E0", "#2E86AB", "#28A656", "#D9A721",
        "#E68A1E", "#E04F44", "#BA6B55", "#7D838B"
    )
}

// =========================================================================
// Pure-Kotlin Color Math (1:1 Port of `windows/ui/src/design-system/theme.ts`)
// =========================================================================

fun parseHexColor(hex: String?): Color? {
    val rgb = parseHexRgbTriple(hex) ?: return null
    return Color(red = rgb.first, green = rgb.second, blue = rgb.third)
}

internal fun parseHexRgbTriple(hex: String?): Triple<Int, Int, Int>? {
    if (hex.isNullOrBlank()) return null
    val raw = hex.trim().removePrefix("#")
    val cleaned = if (raw.length == 3) {
        buildString(6) {
            for (ch in raw) {
                append(ch)
                append(ch)
            }
        }
    } else if (raw.length == 8) {
        raw.substring(2, 8)
    } else {
        raw
    }
    if (cleaned.length != 6) return null
    val value = cleaned.toIntOrNull(16) ?: return null
    return Triple((value shr 16) and 0xFF, (value shr 8) and 0xFF, value and 0xFF)
}

internal fun rgbToHexString(r: Int, g: Int, b: Int): String {
    val rc = r.coerceIn(0, 255)
    val gc = g.coerceIn(0, 255)
    val bc = b.coerceIn(0, 255)
    return String.format(Locale.ROOT, "#%02X%02X%02X", rc, gc, bc)
}

internal fun rgbToHsl(r: Int, g: Int, b: Int): Triple<Double, Double, Double> {
    val rn = r / 255.0
    val gn = g / 255.0
    val bn = b / 255.0
    val maxV = max(rn, max(gn, bn))
    val minV = min(rn, min(gn, bn))
    val d = maxV - minV
    val l = (maxV + minV) / 2.0
    var h = 0.0
    var s = 0.0
    if (d != 0.0) {
        s = d / (1.0 - abs(2.0 * l - 1.0))
        h = when (maxV) {
            rn -> ((gn - bn) / d) % 6.0
            gn -> (bn - rn) / d + 2.0
            else -> (rn - gn) / d + 4.0
        }
        h *= 60.0
        if (h < 0.0) h += 360.0
    }
    return Triple(h, s, l)
}

internal fun hslToRgb(h: Double, s: Double, l: Double): Triple<Int, Int, Int> {
    val cs = s.coerceIn(0.0, 1.0)
    val cl = l.coerceIn(0.0, 1.0)
    val c = (1.0 - abs(2.0 * cl - 1.0)) * cs
    val x = c * (1.0 - abs(((h / 60.0) % 2.0) - 1.0))
    val m = cl - c / 2.0
    val (r1, g1, b1) = when {
        h < 60.0 -> Triple(c, x, 0.0)
        h < 120.0 -> Triple(x, c, 0.0)
        h < 180.0 -> Triple(0.0, c, x)
        h < 240.0 -> Triple(0.0, x, c)
        h < 300.0 -> Triple(x, 0.0, c)
        else -> Triple(c, 0.0, x)
    }
    return Triple(
        ((r1 + m) * 255.0).roundToInt().coerceIn(0, 255),
        ((g1 + m) * 255.0).roundToInt().coerceIn(0, 255),
        ((b1 + m) * 255.0).roundToInt().coerceIn(0, 255)
    )
}

private fun srgbChannelToLinear(c: Int): Double {
    val s = c / 255.0
    return if (s <= 0.04045) s / 12.92 else ((s + 0.055) / 1.055).pow(2.4)
}

/** WCAG 2.1 relative luminance (0.0 .. 1.0). */
fun relativeLuminanceRgb(r: Int, g: Int, b: Int): Double =
    0.2126 * srgbChannelToLinear(r) +
        0.7152 * srgbChannelToLinear(g) +
        0.0722 * srgbChannelToLinear(b)

/** WCAG 2.1 contrast ratio between two relative luminances (1.0 .. 21.0). */
fun wcagContrastRatio(l1: Double, l2: Double): Double {
    val hi = max(l1, l2)
    val lo = min(l1, l2)
    return (hi + 0.05) / (lo + 0.05)
}

private val LightGalleryLuminance = relativeLuminanceRgb(0xF6, 0xF6, 0xF5)
private val DarkSurfaceLuminance = relativeLuminanceRgb(0x24, 0x26, 0x2C)
private val DarkInkLuminance = relativeLuminanceRgb(0x11, 0x12, 0x14)
private const val WhiteLuminance = 1.0

private val StudioLightAccent = FluentAccentPalette(
    accentHex = "#2A60E0",
    hoverHex = "#2151C7",
    pressedHex = "#1A42A8",
    accent = Color(0xFF2A60E0),
    hover = Color(0xFF2151C7),
    pressed = Color(0xFF1A42A8),
    soft = Color(0x1C2A60E0),
    ring = Color(0x592A60E0),
    text = Color(0xFFFFFFFF)
)

private val StudioDarkAccent = FluentAccentPalette(
    accentHex = "#5B8DEF",
    hoverHex = "#74A0F7",
    pressedHex = "#4A7CE0",
    accent = Color(0xFF5B8DEF),
    hover = Color(0xFF74A0F7),
    pressed = Color(0xFF4A7CE0),
    soft = Color(0x2B5B8DEF),
    ring = Color(0x705B8DEF),
    text = Color(0xFF0D1117)
)

/**
 * Derives a WCAG >= 4.5:1 calibrated Windows Fluent 2 accent palette from an arbitrary
 * system accent hex (or falls back cleanly to Studio Cobalt `#2A60E0` / `#5B8DEF`).
 */
fun deriveFluentAccentPalette(sourceHex: String?, isDark: Boolean): FluentAccentPalette {
    val rgb = parseHexRgbTriple(sourceHex) ?: return if (isDark) StudioDarkAccent else StudioLightAccent
    val (h, s, initialL) = rgbToHsl(rgb.first, rgb.second, rgb.third)
    var l = initialL

    if (!isDark) {
        var cur = hslToRgb(h, s, l)
        var lum = relativeLuminanceRgb(cur.first, cur.second, cur.third)
        for (i in 0 until 40) {
            val vsSurface = wcagContrastRatio(lum, LightGalleryLuminance)
            val vsWhite = wcagContrastRatio(lum, WhiteLuminance)
            if (vsSurface >= 4.5 && vsWhite >= 4.5) break
            l = max(0.12, l - 0.02)
            cur = hslToRgb(h, s, l)
            lum = relativeLuminanceRgb(cur.first, cur.second, cur.third)
        }
        val hov = hslToRgb(h, s, max(0.08, l - 0.055))
        val prs = hslToRgb(h, s, max(0.05, l - 0.11))
        val whiteContrast = wcagContrastRatio(lum, WhiteLuminance)
        val darkContrast = wcagContrastRatio(lum, DarkInkLuminance)
        return FluentAccentPalette(
            accentHex = rgbToHexString(cur.first, cur.second, cur.third),
            hoverHex = rgbToHexString(hov.first, hov.second, hov.third),
            pressedHex = rgbToHexString(prs.first, prs.second, prs.third),
            accent = Color(cur.first, cur.second, cur.third),
            hover = Color(hov.first, hov.second, hov.third),
            pressed = Color(prs.first, prs.second, prs.third),
            soft = Color(cur.first, cur.second, cur.third, (0.11f * 255).roundToInt()),
            ring = Color(cur.first, cur.second, cur.third, (0.35f * 255).roundToInt()),
            text = if (whiteContrast >= darkContrast) Color(0xFFFFFFFF) else Color(0xFF111214)
        )
    }

    if (l > 0.78) l = 0.76
    val effectiveS = min(0.92, max(s, if (s > 0.08) 0.55 else s))
    var cur = hslToRgb(h, effectiveS, l)
    var lum = relativeLuminanceRgb(cur.first, cur.second, cur.third)
    for (i in 0 until 40) {
        if (wcagContrastRatio(lum, DarkSurfaceLuminance) >= 4.5) break
        l = min(0.84, l + 0.02)
        cur = hslToRgb(h, effectiveS, l)
        lum = relativeLuminanceRgb(cur.first, cur.second, cur.third)
    }
    val hov = hslToRgb(h, effectiveS, min(0.90, l + 0.055))
    val prs = hslToRgb(h, effectiveS, max(0.28, l - 0.06))
    val whiteContrast = wcagContrastRatio(lum, WhiteLuminance)
    val darkContrast = wcagContrastRatio(lum, DarkInkLuminance)
    return FluentAccentPalette(
        accentHex = rgbToHexString(cur.first, cur.second, cur.third),
        hoverHex = rgbToHexString(hov.first, hov.second, hov.third),
        pressedHex = rgbToHexString(prs.first, prs.second, prs.third),
        accent = Color(cur.first, cur.second, cur.third),
        hover = Color(hov.first, hov.second, hov.third),
        pressed = Color(prs.first, prs.second, prs.third),
        soft = Color(cur.first, cur.second, cur.third, (0.17f * 255).roundToInt()),
        ring = Color(cur.first, cur.second, cur.third, (0.44f * 255).roundToInt()),
        text = if (darkContrast >= whiteContrast) Color(0xFF111214) else Color(0xFFFFFFFF)
    )
}

private val NeutralLightWorkspace = WorkspaceTintPalette(
    sourceHex = null,
    rail = Color(0xFFF3F3F3),
    topBar = Color(0xFFF5F5F5),
    canvas = Color(0xFFF6F6F5),
    inspector = Color(0xFFF3F3F1),
    navSelected = Color(0x0F000000),
    search = Color(0xB8FFFFFF),
    searchHover = Color(0xD6F9F9F9),
    card = Color(0xFFFFFFFF),
    cardSolid = Color(0xFFFFFFFF),
    field = Color(0xFFFFFFFF),
    acrylicHeader = Color(0xD9F6F6F5),
    acrylicBar = Color(0xCCF8F8F7)
)

private val NeutralDarkWorkspace = WorkspaceTintPalette(
    sourceHex = null,
    rail = Color(0xFF1B1C20),
    topBar = Color(0xFF202227),
    canvas = Color(0xFF141517),
    inspector = Color(0xFF181A1E),
    navSelected = Color(0x17FFFFFF),
    search = Color(0x12FFFFFF),
    searchHover = Color(0x1CFFFFFF),
    card = Color(0xFF22242A),
    cardSolid = Color(0xFF24262C),
    field = Color(0xFF1F2127),
    acrylicHeader = Color(0xD9141517),
    acrylicBar = Color(0xCC1C1E23)
)

/**
 * Derives a unified low-saturation Mica-style workspace tint palette from an Android wallpaper/system
 * seed color, mirroring Windows `deriveWorkspaceTintPalette()`. Achromatic or null inputs fall back
 * cleanly to pure neutral studio surfaces.
 */
fun deriveWorkspaceTintPalette(sourceHex: String?, isDark: Boolean): WorkspaceTintPalette {
    val rgb = parseHexRgbTriple(sourceHex)
        ?: return if (isDark) NeutralDarkWorkspace else NeutralLightWorkspace
    val normalized = rgbToHexString(rgb.first, rgb.second, rgb.third)
    val (h, s, _) = rgbToHsl(rgb.first, rgb.second, rgb.third)
    if (s < 0.05) {
        return if (isDark) NeutralDarkWorkspace else NeutralLightWorkspace
    }

    val chromaFactor = min(1.0, (s - 0.05) / 0.25)
    val hueDamp = if (h in 38.0..78.0) 0.82 else 1.0

    if (!isDark) {
        val sRail = (0.12 + 0.14 * min(1.0, s)) * chromaFactor * hueDamp
        val railRgb = hslToRgb(h, sRail, 0.925)
        val topRgb = hslToRgb(h, sRail, 0.94)
        val canvasRgb = hslToRgb(h, sRail * 0.85, 0.955)
        val inspectorRgb = hslToRgb(h, sRail * 0.92, 0.935)
        val navTintRgb = hslToRgb(h, min(0.45, sRail * 1.6), 0.36)
        return WorkspaceTintPalette(
            sourceHex = normalized,
            rail = Color(railRgb.first, railRgb.second, railRgb.third),
            topBar = Color(topRgb.first, topRgb.second, topRgb.third),
            canvas = Color(canvasRgb.first, canvasRgb.second, canvasRgb.third),
            inspector = Color(inspectorRgb.first, inspectorRgb.second, inspectorRgb.third),
            navSelected = Color(navTintRgb.first, navTintRgb.second, navTintRgb.third, (0.14f * 255).roundToInt()),
            search = Color(0xB8FFFFFF),
            searchHover = Color(0xD6FFFFFF),
            card = Color(0xEBFFFFFF),
            cardSolid = Color(0xFFFFFFFF),
            field = Color(0xFFFFFFFF),
            acrylicHeader = Color(canvasRgb.first, canvasRgb.second, canvasRgb.third, (0.86f * 255).roundToInt()),
            acrylicBar = Color(topRgb.first, topRgb.second, topRgb.third, (0.84f * 255).roundToInt())
        )
    }

    val sRail = (0.20 + 0.16 * min(1.0, s)) * chromaFactor * hueDamp
    val sCanvas = sRail * 0.92
    val sInspector = sRail * 0.96
    val sControl = sRail * 0.80

    val railRgb = hslToRgb(h, sRail, 0.105)
    val topRgb = hslToRgb(h, sRail, 0.125)
    val canvasRgb = hslToRgb(h, sCanvas, 0.115)
    val inspectorRgb = hslToRgb(h, sInspector, 0.108)
    val navSelectedRgb = hslToRgb(h, sControl, 0.215)
    val searchRgb = hslToRgb(h, sControl, 0.21)
    val searchHoverRgb = hslToRgb(h, sControl, 0.25)
    val cardRgb = hslToRgb(h, sControl * 0.78, 0.19)
    val fieldRgb = hslToRgb(h, sControl * 0.72, 0.155)

    return WorkspaceTintPalette(
        sourceHex = normalized,
        rail = Color(railRgb.first, railRgb.second, railRgb.third),
        topBar = Color(topRgb.first, topRgb.second, topRgb.third),
        canvas = Color(canvasRgb.first, canvasRgb.second, canvasRgb.third),
        inspector = Color(inspectorRgb.first, inspectorRgb.second, inspectorRgb.third),
        navSelected = Color(navSelectedRgb.first, navSelectedRgb.second, navSelectedRgb.third),
        search = Color(searchRgb.first, searchRgb.second, searchRgb.third),
        searchHover = Color(searchHoverRgb.first, searchHoverRgb.second, searchHoverRgb.third),
        card = Color(cardRgb.first, cardRgb.second, cardRgb.third),
        cardSolid = Color(cardRgb.first, cardRgb.second, cardRgb.third),
        field = Color(fieldRgb.first, fieldRgb.second, fieldRgb.third),
        acrylicHeader = Color(canvasRgb.first, canvasRgb.second, canvasRgb.third, (0.86f * 255).roundToInt()),
        acrylicBar = Color(topRgb.first, topRgb.second, topRgb.third, (0.84f * 255).roundToInt())
    )
}

fun buildFluentColors(
    isDark: Boolean,
    accentPalette: FluentAccentPalette = if (isDark) StudioDarkAccent else StudioLightAccent,
    workspacePalette: WorkspaceTintPalette = if (isDark) NeutralDarkWorkspace else NeutralLightWorkspace
): CharkleFluentColors {
    return if (!isDark) {
        CharkleFluentColors(
            isDark = false,
            railSurface = workspacePalette.rail,
            topBarSurface = workspacePalette.topBar,
            canvasSurface = workspacePalette.canvas,
            inspectorSurface = workspacePalette.inspector,
            elevatedSurface = Color(0xFFFFFFFF),
            cardSurface = workspacePalette.card,
            cardSolidSurface = workspacePalette.cardSolid,
            subtleSurface = Color(0xFFEDEDE9),
            fieldSurface = workspacePalette.field,
            controlFill = Color(0xB8FFFFFF),
            controlFillHover = Color(0x8AF9F9F9),
            controlFillPressed = Color(0x52F9F9F9),
            controlFillInputActive = Color(0xFFFFFFFF),
            subtleHover = Color(0x0A000000),
            subtleActive = Color(0x0F000000),
            navSelected = workspacePalette.navSelected,
            searchFill = workspacePalette.search,
            strokeControl = Color(0x0F000000),
            strokeControlBevel = Color(0x29000000),
            strokeCard = Color(0x0F000000),
            strokeFlyout = Color(0x14000000),
            strokeDivider = Color(0x0F000000),
            strokeAccentTop = Color(0x1FFFFFFF),
            strokeAccentBevel = Color(0x59000000),
            inputBottomRest = Color(0x70000000),
            switchBorder = Color(0x8A000000),
            switchThumbOff = Color(0x9E000000),
            acrylicSurface = Color(0xE8FCFCFC),
            acrylicHeaderSurface = workspacePalette.acrylicHeader,
            acrylicBarSurface = workspacePalette.acrylicBar,
            acrylicDarkSurface = Color(0xE818191D),
            smokeScrim = Color(0x3D000000),
            alphaStageA = Color(0xFFF4F5F7),
            alphaStageB = Color(0xFFE9EBEF),
            textPrimary = Color(0xFF1B1B1B),
            textSecondary = Color(0xFF5E6168),
            textTertiary = Color(0xFF7D828C),
            accent = accentPalette.accent,
            accentHover = accentPalette.hover,
            accentPressed = accentPalette.pressed,
            accentSoft = accentPalette.soft,
            accentRing = accentPalette.ring,
            accentText = accentPalette.text,
            accentHex = accentPalette.accentHex,
            success = Color(0xFF249A4B),
            successSoft = Color(0x1F249A4B),
            warning = Color(0xFFC98212),
            warningSoft = Color(0x21C98212),
            danger = Color(0xFFC42B1C),
            dangerSoft = Color(0x1CC42B1C)
        )
    } else {
        CharkleFluentColors(
            isDark = true,
            railSurface = workspacePalette.rail,
            topBarSurface = workspacePalette.topBar,
            canvasSurface = workspacePalette.canvas,
            inspectorSurface = workspacePalette.inspector,
            elevatedSurface = Color(0xFF24262C),
            cardSurface = workspacePalette.card,
            cardSolidSurface = workspacePalette.cardSolid,
            subtleSurface = Color(0xFF2A2C33),
            fieldSurface = workspacePalette.field,
            controlFill = Color(0x0FFFFFFF),
            controlFillHover = Color(0x17FFFFFF),
            controlFillPressed = Color(0x0AFFFFFF),
            controlFillInputActive = Color(0xD91E2026),
            subtleHover = Color(0x0FFFFFFF),
            subtleActive = Color(0x17FFFFFF),
            navSelected = workspacePalette.navSelected,
            searchFill = workspacePalette.search,
            strokeControl = Color(0x12FFFFFF),
            strokeControlBevel = Color(0x1AFFFFFF),
            strokeCard = Color(0x13FFFFFF),
            strokeFlyout = Color(0x1CFFFFFF),
            strokeDivider = Color(0x14FFFFFF),
            strokeAccentTop = Color(0x24FFFFFF),
            strokeAccentBevel = Color(0x40000000),
            inputBottomRest = Color(0x8AFFFFFF),
            switchBorder = Color(0x8AFFFFFF),
            switchThumbOff = Color(0xC7FFFFFF),
            acrylicSurface = Color(0xEB24262C),
            acrylicHeaderSurface = workspacePalette.acrylicHeader,
            acrylicBarSurface = workspacePalette.acrylicBar,
            acrylicDarkSurface = Color(0xEB18191D),
            smokeScrim = Color(0x7A000000),
            alphaStageA = Color(0xFF1F2229),
            alphaStageB = Color(0xFF272B34),
            textPrimary = Color(0xFFF5F6F8),
            textSecondary = Color(0xC2FFFFFF),
            textTertiary = Color(0x7AFFFFFF),
            accent = accentPalette.accent,
            accentHover = accentPalette.hover,
            accentPressed = accentPalette.pressed,
            accentSoft = accentPalette.soft,
            accentRing = accentPalette.ring,
            accentText = accentPalette.text,
            accentHex = accentPalette.accentHex,
            success = Color(0xFF34C769),
            successSoft = Color(0x2934C769),
            warning = Color(0xFFF2B23E),
            warningSoft = Color(0x29F2B23E),
            danger = Color(0xFFF2584D),
            dangerSoft = Color(0x29F2584D)
        )
    }
}

private fun toMaterialColorScheme(c: CharkleFluentColors): ColorScheme {
    return if (!c.isDark) {
        lightColorScheme(
            primary = c.accent,
            onPrimary = c.accentText,
            primaryContainer = Color(0xFFE4ECFC),
            onPrimaryContainer = c.accent,
            secondary = Color(0xFF4E5D78),
            onSecondary = Color.White,
            secondaryContainer = Color(0xFFE9ECEF),
            onSecondaryContainer = c.textPrimary,
            tertiary = Color(0xFF4E7D96),
            onTertiary = Color.White,
            background = c.canvasSurface,
            onBackground = c.textPrimary,
            surface = c.canvasSurface,
            onSurface = c.textPrimary,
            surfaceVariant = c.subtleSurface,
            onSurfaceVariant = c.textSecondary,
            surfaceContainerLowest = c.elevatedSurface,
            surfaceContainerLow = c.railSurface,
            surfaceContainer = c.subtleSurface,
            surfaceContainerHigh = Color(0xFFE6E6E3),
            surfaceContainerHighest = Color(0xFFDDDDDA),
            outline = c.textTertiary,
            outlineVariant = c.strokeCard,
            error = c.danger,
            onError = Color.White,
            errorContainer = Color(0xFFFCE8E6),
            onErrorContainer = c.danger,
            inverseSurface = Color(0xFF202227),
            inverseOnSurface = Color(0xFFF5F6F8),
            inversePrimary = Color(0xFF74A0F7)
        )
    } else {
        darkColorScheme(
            primary = c.accent,
            onPrimary = c.accentText,
            primaryContainer = Color(0xFF223457),
            onPrimaryContainer = Color(0xFFDCE7FF),
            secondary = Color(0xFF9FB0CC),
            onSecondary = Color(0xFF1A2538),
            secondaryContainer = Color(0xFF282B33),
            onSecondaryContainer = c.textPrimary,
            tertiary = Color(0xFF84B6D0),
            onTertiary = Color(0xFF0F2D3E),
            background = c.canvasSurface,
            onBackground = c.textPrimary,
            surface = c.canvasSurface,
            onSurface = c.textPrimary,
            surfaceVariant = c.subtleSurface,
            onSurfaceVariant = c.textSecondary,
            surfaceContainerLowest = Color(0xFF101114),
            surfaceContainerLow = c.railSurface,
            surfaceContainer = c.elevatedSurface,
            surfaceContainerHigh = c.subtleSurface,
            surfaceContainerHighest = Color(0xFF32353E),
            outline = c.textTertiary,
            outlineVariant = c.strokeCard,
            error = c.danger,
            onError = Color(0xFF420603),
            errorContainer = Color(0xFF441B19),
            onErrorContainer = Color(0xFFFFDAD6),
            inverseSurface = Color(0xFFF5F6F8),
            inverseOnSurface = Color(0xFF1B1B1B),
            inversePrimary = Color(0xFF2A60E0)
        )
    }
}

val DefaultFluentLightColors: CharkleFluentColors = buildFluentColors(isDark = false)
val DefaultFluentDarkColors: CharkleFluentColors = buildFluentColors(isDark = true)

val LocalCharkleFluentColors = staticCompositionLocalOf { DefaultFluentLightColors }
val LocalCharkleExtendedColors = staticCompositionLocalOf {
    CharkleExtendedColors(
        positive = DefaultFluentLightColors.success,
        warning = DefaultFluentLightColors.warning,
        inkTertiary = DefaultFluentLightColors.textTertiary,
        isDark = false
    )
}
val LocalCharkleReduceMotion = staticCompositionLocalOf { false }

/**
 * Computes the subtle ambient tint alpha strictly conforming to Windows `theme.ts` & `DESIGN.md §2.3`:
 * - Inspector top gradient: 6% Light / 10% Dark
 * - Quick Look radial glow: 10% Light / 14% Dark
 * - Color-Proofing mode: 0% (pure neutral)
 */
fun computeAmbientTintAlpha(
    isDark: Boolean,
    variant: AmbientTintVariant,
    colorProofingEnabled: Boolean = false
): Float {
    if (colorProofingEnabled) return 0f
    return when (variant) {
        AmbientTintVariant.QuickLook -> if (isDark) 0.14f else 0.10f
        AmbientTintVariant.Inspector -> if (isDark) 0.10f else 0.06f
    }
}

/**
 * Calm Windows-style low-opacity ambient tint brush (strictly reserved for Inspector top gradient
 * and Quick Look / Triage subtle backdrop glow; never washes the full screen).
 */
@Composable
fun rememberFluentAmbientTintBrush(
    dominantHex: String?,
    isDark: Boolean,
    variant: AmbientTintVariant,
    colorProofingEnabled: Boolean = false
): Brush {
    val alpha = computeAmbientTintAlpha(isDark, variant, colorProofingEnabled)
    val baseColor = remember(dominantHex) { parseHexColor(dominantHex) }
    return remember(baseColor, alpha, variant) {
        if (baseColor == null || alpha <= 0f) {
            Brush.verticalGradient(listOf(Color.Transparent, Color.Transparent))
        } else {
            val tinted = baseColor.copy(alpha = alpha)
            when (variant) {
                AmbientTintVariant.Inspector -> Brush.verticalGradient(
                    colors = listOf(tinted, Color.Transparent)
                )
                AmbientTintVariant.QuickLook -> Brush.radialGradient(
                    colorStops = arrayOf(
                        0.0f to tinted,
                        0.72f to Color.Transparent
                    ),
                    center = Offset.Unspecified
                )
            }
        }
    }
}

@Composable
fun rememberReduceMotionEnabled(): Boolean {
    val context = LocalContext.current
    return remember(context) {
        runCatching {
            Settings.Global.getFloat(
                context.contentResolver,
                Settings.Global.ANIMATOR_DURATION_SCALE,
                1f
            ) == 0f
        }.getOrDefault(false)
    }
}

/**
 * Windows 11 Fluent 2 Typography scale (`DESIGN.md §4.1` & `fluent2-design-system.md §4.5`):
 * Readable >= 12sp floor for all user-facing prose/metadata, tabular numerals on counts & metrics.
 */
val CharkleFluentTypography = Typography(
    displaySmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 26.sp,
        lineHeight = 32.sp,
        letterSpacing = (-0.4).sp,
        fontFeatureSettings = "tnum"
    ),
    headlineMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 22.sp,
        lineHeight = 28.sp,
        letterSpacing = (-0.25).sp
    ),
    headlineSmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 18.sp,
        lineHeight = 24.sp,
        letterSpacing = (-0.15).sp
    ),
    titleMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 15.sp,
        lineHeight = 21.sp
    ),
    titleSmall = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.SemiBold,
        fontSize = 13.5.sp,
        lineHeight = 19.sp
    ),
    bodyMedium = TextStyle(
        fontFamily = FontFamily.SansSerif,
        fontWeight = FontWeight.Normal,
        fontSize = 13.5.sp,
        lineHeight = 19.sp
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
        fontSize = 13.sp,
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

val CharkleFluentShapes = Shapes(
    extraSmall = FluentRadii.ControlShape,
    small = FluentRadii.ControlShape,
    medium = FluentRadii.CardShape,
    large = FluentRadii.OverlayShape,
    extraLarge = FluentRadii.DialogShape
)

/**
 * Root Windows 11 Fluent 2 theme for Charkle Android:
 * - High-purity neutral studio surfaces (`#F3F3F3`/`#F6F6F5` Light, `#1B1C20`/`#141517` Dark)
 * - Optional low-saturation wallpaper-sampled workspace tinting (matching Windows Mica Alt tint)
 * - Studio Cobalt default accent (`#2A60E0`/`#5B8DEF`) + optional WCAG-calibrated system accent
 * - Crisp 4/8/10dp Fluent geometry and fast-out decelerate motion
 */
@Composable
fun CharkleFluentTheme(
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

    val fluentColors = remember(darkTheme, followSystemAccentOnControls, useWallpaperWorkspaceTint, context) {
        val systemSeedHex: String? = if (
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

        val accentPalette = deriveFluentAccentPalette(
            sourceHex = if (followSystemAccentOnControls) systemSeedHex else null,
            isDark = darkTheme
        )
        val workspacePalette = deriveWorkspaceTintPalette(
            sourceHex = if (useWallpaperWorkspaceTint) systemSeedHex else null,
            isDark = darkTheme
        )
        buildFluentColors(
            isDark = darkTheme,
            accentPalette = accentPalette,
            workspacePalette = workspacePalette
        )
    }

    val materialScheme = remember(fluentColors) { toMaterialColorScheme(fluentColors) }
    val extended = remember(fluentColors) {
        CharkleExtendedColors(
            positive = fluentColors.success,
            warning = fluentColors.warning,
            inkTertiary = fluentColors.textTertiary,
            isDark = fluentColors.isDark
        )
    }

    val view = LocalView.current
    if (!view.isInEditMode) {
        SideEffect {
            val window = view.context.findActivity()?.window ?: return@SideEffect
            WindowCompat.getInsetsController(window, view).apply {
                isAppearanceLightStatusBars = !darkTheme
                isAppearanceLightNavigationBars = !darkTheme
            }
        }
    }

    CompositionLocalProvider(
        LocalCharkleFluentColors provides fluentColors,
        LocalCharkleExtendedColors provides extended,
        LocalCharkleReduceMotion provides reduceMotion,
        LocalContentColor provides fluentColors.textPrimary
    ) {
        MaterialTheme(
            colorScheme = materialScheme,
            typography = CharkleFluentTypography,
            shapes = CharkleFluentShapes,
            content = content
        )
    }
}

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}
