package com.charkle.android

import androidx.compose.animation.core.AnimationVector1D
import androidx.compose.animation.core.VectorConverter
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.charkle.android.designsystem.AmbientTintVariant
import com.charkle.android.designsystem.CharklePaletteTokens
import com.charkle.android.designsystem.FluentButtonSize
import com.charkle.android.designsystem.M3Motion
import com.charkle.android.designsystem.M3Radii
import com.charkle.android.designsystem.buildFluentColors
import com.charkle.android.designsystem.buildM3ColorScheme
import com.charkle.android.designsystem.computeAmbientTintAlpha
import com.charkle.android.designsystem.deriveFluentAccentPalette
import com.charkle.android.designsystem.deriveWorkspaceTintPalette
import com.charkle.android.designsystem.parseHexRgbTriple
import com.charkle.android.designsystem.relativeLuminanceRgb
import com.charkle.android.designsystem.rgbToHsl
import com.charkle.android.designsystem.sanitizeNonVioletSystemSeed
import com.charkle.android.designsystem.wcagContrastRatio
import com.charkle.android.store.PrimaryTab
import com.charkle.android.store.recordRecentFolderVisit
import com.charkle.android.store.resolveRecentFolderBounceTarget
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CharkleFluentThemeTest {

    @Test
    fun deriveFluentAccentPaletteReturnsStudioCobaltDefaultsWhenNullOrInvalid() {
        val lightDefault = deriveFluentAccentPalette(null, isDark = false)
        assertEquals("#2A60E0", lightDefault.accentHex)

        val darkDefault = deriveFluentAccentPalette("not-a-color", isDark = true)
        assertEquals("#5B8DEF", darkDefault.accentHex)
    }

    @Test
    fun deriveFluentAccentPaletteCalibratesExtremeSeedsToWcagAA() {
        val lightSurfaceLum = relativeLuminanceRgb(0xF6, 0xF6, 0xF5)
        val darkSurfaceLum = relativeLuminanceRgb(0x24, 0x26, 0x2C)

        // Bright neon yellow on Light mode must darken until WCAG >= 4.5:1 against Light gallery
        val lightYellow = deriveFluentAccentPalette("#FFFF33", isDark = false)
        val lyRgb = parseHexRgbTriple(lightYellow.accentHex)!!
        val lyLum = relativeLuminanceRgb(lyRgb.first, lyRgb.second, lyRgb.third)
        assertTrue(
            "Expected Light calibrated accent >= 4.5 contrast, got ${wcagContrastRatio(lyLum, lightSurfaceLum)}",
            wcagContrastRatio(lyLum, lightSurfaceLum) >= 4.5
        )

        // Very dark navy on Dark mode must lighten until WCAG >= 4.5:1 against Dark elevated surface
        val darkNavy = deriveFluentAccentPalette("#0A1633", isDark = true)
        val dnRgb = parseHexRgbTriple(darkNavy.accentHex)!!
        val dnLum = relativeLuminanceRgb(dnRgb.first, dnRgb.second, dnRgb.third)
        assertTrue(
            "Expected Dark calibrated accent >= 4.5 contrast, got ${wcagContrastRatio(dnLum, darkSurfaceLum)}",
            wcagContrastRatio(dnLum, darkSurfaceLum) >= 4.5
        )
    }

    @Test
    fun deriveWorkspaceTintPaletteFallsBackToNeutralForMonochromeAndTintsSafelyForChromatic() {
        // Null and achromatic gray inputs stay strictly neutral
        assertNull(deriveWorkspaceTintPalette(null, isDark = false).sourceHex)
        assertNull(deriveWorkspaceTintPalette("#808080", isDark = false).sourceHex)
        assertNull(deriveWorkspaceTintPalette("#1E1E1E", isDark = true).sourceHex)

        // Chromatic wallpaper seed derives softly tinted Light & Dark workspace palettes
        val lightTint = deriveWorkspaceTintPalette("#2E86AB", isDark = false)
        assertEquals("#2E86AB", lightTint.sourceHex)
        assertTrue("Light canvas should remain bright", lightTint.canvas.red > 0.85f)

        val darkTint = deriveWorkspaceTintPalette("#2E86AB", isDark = true)
        assertEquals("#2E86AB", darkTint.sourceHex)
        assertTrue("Dark canvas should remain dark", darkTint.canvas.red < 0.25f)
    }

    @Test
    fun computeAmbientTintAlphaMatchesWindowsParityAndRespectsColorProofing() {
        assertEquals(0.06f, computeAmbientTintAlpha(isDark = false, variant = AmbientTintVariant.Inspector), 0.0001f)
        assertEquals(0.10f, computeAmbientTintAlpha(isDark = true, variant = AmbientTintVariant.Inspector), 0.0001f)
        assertEquals(0.10f, computeAmbientTintAlpha(isDark = false, variant = AmbientTintVariant.QuickLook), 0.0001f)
        assertEquals(0.14f, computeAmbientTintAlpha(isDark = true, variant = AmbientTintVariant.QuickLook), 0.0001f)

        assertEquals(
            0.0f,
            computeAmbientTintAlpha(isDark = false, variant = AmbientTintVariant.QuickLook, colorProofingEnabled = true),
            0.0001f
        )
        assertEquals(
            0.0f,
            computeAmbientTintAlpha(isDark = true, variant = AmbientTintVariant.Inspector, colorProofingEnabled = true),
            0.0001f
        )
    }

    @Test
    fun studioTokensContainZeroVioletChromeHues() {
        val hexes = buildList {
            add(deriveFluentAccentPalette(null, isDark = false).accentHex)
            add(deriveFluentAccentPalette(null, isDark = true).accentHex)
            addAll(CharklePaletteTokens.filterSwatches)
            addAll(CharklePaletteTokens.folderPalette)
        }
        hexes.forEach { hex ->
            val rgb = parseHexRgbTriple(hex)
            assertNotNull("Invalid token hex: $hex", rgb)
            val (h, s, _) = rgbToHsl(rgb!!.first, rgb.second, rgb.third)
            if (s >= 0.15) {
                assertTrue(
                    "Token $hex has forbidden violet hue ($h deg)",
                    h < 270.0 || h > 330.0
                )
            }
        }
    }

    @Test
    fun recentFolderHistoryTracksTwoMostRecentAndBouncesCleanly() {
        var history = emptyList<String>()
        history = recordRecentFolderVisit(history, "folder-a")
        assertEquals(listOf("folder-a"), history)

        history = recordRecentFolderVisit(history, "folder-b")
        assertEquals(listOf("folder-b", "folder-a"), history)

        // Visiting case-variant of folder-a moves it to head without duplicates
        history = recordRecentFolderVisit(history, "FOLDER-A")
        assertEquals(listOf("FOLDER-A", "folder-b"), history)

        val valid = setOf("folder-a", "folder-b", "folder-c")
        // Currently in folder-a -> bounces to folder-b
        assertEquals("folder-b", resolveRecentFolderBounceTarget(history, "folder-a", valid))
        // Currently in AllItems (null) -> bounces to most recent folder
        assertEquals("FOLDER-A", resolveRecentFolderBounceTarget(history, null, valid))
        // Currently in folder-b -> bounces back to folder-a
        assertEquals("FOLDER-A", resolveRecentFolderBounceTarget(history, "folder-b", valid))

        // Deleted folder is safely skipped
        val onlyA = setOf("folder-a")
        assertNull(resolveRecentFolderBounceTarget(history, "folder-a", onlyA))
        assertEquals("FOLDER-A", resolveRecentFolderBounceTarget(history, null, onlyA))
    }

    @Test
    fun m3SystemSeedSanitizerRejectsVioletAndPreservesSafeHues() {
        // Forbidden violet hues (270..330 deg) fall back cleanly to Studio Cobalt (null)
        assertNull(sanitizeNonVioletSystemSeed("#8A2BE2"))
        assertNull(sanitizeNonVioletSystemSeed("#B042FF"))
        assertNull(sanitizeNonVioletSystemSeed("#D946EF"))

        // Safe teal, cobalt, terracotta, and neutral seeds pass through intact
        assertEquals("#2A60E0", sanitizeNonVioletSystemSeed("#2A60E0"))
        assertEquals("#2E86AB", sanitizeNonVioletSystemSeed("#2E86AB"))
        assertEquals("#BA6B55", sanitizeNonVioletSystemSeed("#BA6B55"))
        assertEquals("#808080", sanitizeNonVioletSystemSeed("#808080"))
    }

    @Test
    fun m3ColorSchemeMaintainsPureStudioNeutralCanvasAndFourTabNavigation() {
        val lightColors = buildFluentColors(isDark = false)
        val lightScheme = buildM3ColorScheme(lightColors)
        assertEquals(Color(0xFFF5F5F6), lightScheme.background)
        assertEquals(Color(0xFFF5F5F6), lightScheme.surface)
        assertEquals(Color(0xFF2A60E0), lightScheme.primary)

        val darkColors = buildFluentColors(isDark = true)
        val darkScheme = buildM3ColorScheme(darkColors)
        assertEquals(Color(0xFF141518), darkScheme.background)
        assertEquals(Color(0xFF141518), darkScheme.surface)
        assertEquals(Color(0xFF5B8DEF), darkScheme.primary)

        // Thumb-zone 4-destination primary tabs eliminate left hamburger drawer gesture conflict
        assertEquals(
            listOf("library", "browse", "inbox", "moodboards"),
            PrimaryTab.entries.map { it.id }
        )

        // M3 Expressive segmented & connected shape helpers produce valid distinct shapes
        assertEquals(M3Radii.segmentedItemShape(0, 1), M3Radii.segmentedItemShape(0, 1))
        assertNotNull(M3Radii.segmentedItemShape(0, 3, outerRadius = 20.dp, innerRadius = 4.dp))
        assertNotNull(M3Radii.connectedButtonShape(1, 3, activeOrPressed = true))
    }

    @Test
    fun m3MotionNonNegativeDpTransitionsNeverOvershootBelowZero() {
        // Multi-select card inset return (5.dp -> 0.dp) uses fastEffects (critically damped, zero overshoot)
        // so Modifier.padding never receives a negative Dp value when cancelling long-press multi-select.
        val insetVectorized = M3Motion.fastEffects<Dp>(reduceMotion = false).vectorize(Dp.VectorConverter)
        val startInset = AnimationVector1D(5f)
        val endInset = AnimationVector1D(0f)
        val zeroVelocity = AnimationVector1D(0f)
        val insetDurationNs = insetVectorized.getDurationNanos(startInset, endInset, zeroVelocity)
        for (ms in 0..400 step 4) {
            val playTimeNs = (ms * 1_000_000L).coerceAtMost(insetDurationNs)
            val sampled = insetVectorized.getValueFromNanos(playTimeNs, startInset, endInset, zeroVelocity).value
            assertTrue(
                "Expected non-negative inset padding at ${ms}ms, got ${sampled}dp",
                sampled >= 0f
            )
        }

        // Pill FluentButton press corner morph (size.height / 2 -> 12.dp) stays strictly non-negative
        // across all button sizes so RoundedCornerShape never throws negative corner size errors.
        val cornerVectorized = M3Motion.fastSpatial<Dp>(reduceMotion = false).vectorize(Dp.VectorConverter)
        val targetCorner = AnimationVector1D(12f)
        FluentButtonSize.entries.forEach { size ->
            val startCorner = AnimationVector1D((size.height / 2).value)
            val cornerDurationNs = cornerVectorized.getDurationNanos(startCorner, targetCorner, zeroVelocity)
            for (ms in 0..400 step 4) {
                val playTimeNs = (ms * 1_000_000L).coerceAtMost(cornerDurationNs)
                val sampled = cornerVectorized.getValueFromNanos(playTimeNs, startCorner, targetCorner, zeroVelocity).value
                assertTrue(
                    "Expected non-negative pill corner for $size at ${ms}ms, got ${sampled}dp",
                    sampled >= 0f
                )
            }
        }
    }
}
