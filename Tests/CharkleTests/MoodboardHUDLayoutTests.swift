@testable import CharkleCanvas
@testable import CharkleCore
import CoreGraphics
import Foundation
import Testing

@Suite("Moodboard HUD Layout & Zoom LOD")
struct MoodboardHUDLayoutTests {
    @Test("MoodboardHUDLayout never overlaps slots and stays inside margins across 320...2560pt")
    func layoutCollisionFreedomExhaustive() {
        let toolOptionsList: [MoodboardHUDToolOptions?] = [nil, .pen, .connector]
        let selectionList: [MoodboardHUDSelectionKind?] = [nil, .multi, .image, .note, .group, .palette, .connector]
        let paletteCounts = [0, 3, 7, 12]

        for showsUnsaved in [false, true] {
            for toolOptions in toolOptionsList {
                for selection in selectionList {
                    for paletteCount in paletteCounts {
                        var previousPaletteCount = 0
                        var previousInline = false

                        for widthInt in stride(from: 320, through: 2560, by: 10) {
                            let width = CGFloat(widthInt)
                            let layout = MoodboardHUDLayout.solve(MoodboardHUDInput(
                                viewportWidth: width,
                                showsUnsavedBanner: showsUnsaved,
                                toolOptions: toolOptions,
                                selection: selection,
                                paletteCount: paletteCount
                            ))

                            // 1. Mutual exclusion between floating tool options and selection bar
                            #expect(!(layout.showsFloatingToolOptionsBar && layout.showsSelectionBar))

                            // 2. Monotonic degradation as viewport widens
                            #expect(layout.visiblePaletteCount >= previousPaletteCount)
                            previousPaletteCount = layout.visiblePaletteCount
                            if previousInline {
                                #expect(layout.inlineToolOptions)
                            }
                            if layout.inlineToolOptions {
                                previousInline = true
                            }

                            // 3. Every slot interval stays inside [margin, width - margin]
                            let margin = MoodboardHUDMetrics.horizontalMargin
                            for (_, range) in layout.intervals {
                                #expect(range.lowerBound >= margin - 0.5)
                                #expect(range.upperBound <= width - margin + 0.5)
                                #expect(range.upperBound >= range.lowerBound)
                            }

                            // 4. Slots sharing the same row maintain >= interSlotGap separation
                            for row in layout.rows where row.count >= 2 {
                                let sorted = row.compactMap { layout.intervals[$0] }
                                    .sorted { $0.lowerBound < $1.lowerBound }
                                for idx in 0..<(sorted.count - 1) {
                                    let gap = sorted[idx + 1].lowerBound - sorted[idx].upperBound
                                    #expect(gap >= MoodboardHUDMetrics.interSlotGap - 0.5)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @Test("Narrow viewport cleanly stacks zoom pill above compact dock and hides palette overflow")
    func narrowViewportDegradation() {
        let layout = MoodboardHUDLayout.solve(MoodboardHUDInput(
            viewportWidth: 360,
            showsUnsavedBanner: true,
            toolOptions: .pen,
            selection: .multi,
            paletteCount: 7
        ))

        #expect(layout.stackZoomAboveDock)
        #expect(layout.dockStyle == .compact)
        #expect(layout.zoomPillStyle == .compact)
        #expect(!layout.inlineToolOptions)
        #expect(layout.showsFloatingToolOptionsBar)
        #expect(!layout.showsSelectionBar)
        #expect(layout.visiblePaletteCount == 0)
    }

    @Test("Wide viewport centers regular dock with inline tool options and full palette")
    func wideViewportLayout() {
        let layout = MoodboardHUDLayout.solve(MoodboardHUDInput(
            viewportWidth: 1600,
            showsUnsavedBanner: false,
            toolOptions: .pen,
            selection: nil,
            paletteCount: 7
        ))

        #expect(!layout.stackZoomAboveDock)
        #expect(layout.centerDockHorizontally)
        #expect(layout.dockStyle == .regular)
        #expect(layout.zoomPillStyle == .regular)
        #expect(layout.inlineToolOptions)
        #expect(!layout.showsFloatingToolOptionsBar)
        #expect(layout.visiblePaletteCount == 7)
    }

    @Test("FreeformCameraState enforces 5%-800% zoom bounds and hysteresis LOD transitions")
    @MainActor
    func cameraZoomBoundsAndLODHysteresis() {
        let camera = FreeformCameraState()

        // Bounds check
        camera.setZoom(0.01)
        #expect(abs(camera.zoom - 0.05) < 0.0001)
        camera.setZoom(20.0)
        #expect(abs(camera.zoom - 8.0) < 0.0001)

        // Start at normal
        camera.setZoom(1.0)
        #expect(camera.lodTier == .normal)

        // Enter far below 0.35
        camera.setZoom(0.34)
        #expect(camera.lodTier == .far)
        // Hysteresis keeps far until >= 0.40
        camera.setZoom(0.38)
        #expect(camera.lodTier == .far)
        camera.setZoom(0.41)
        #expect(camera.lodTier == .normal)

        // Enter near at >= 1.8
        camera.setZoom(1.85)
        #expect(camera.lodTier == .near)
        // Hysteresis keeps near until <= 1.6
        camera.setZoom(1.65)
        #expect(camera.lodTier == .near)
        camera.setZoom(1.55)
        #expect(camera.lodTier == .normal)

        // Low-zoom bucket culling remains conservative (never shrinks visible rect at 0.08x)
        camera.set(center: CGPoint(x: 2500, y: 1200), zoom: 0.08)
        let exactVisible = camera.visibleWorldRect(viewportSize: CGSize(width: 1200, height: 800), overscan: 0)
        let bucketVisible = camera.bucketedVisibleWorldRect(viewportSize: CGSize(width: 1200, height: 800), overscan: 600)
        #expect(bucketVisible.contains(exactVisible))
    }

    @Test("Connector contextual bar automatically switches to compact layout below 532pt viewport width")
    func connectorContextualBarCompactBreakpoint() {
        let narrow = MoodboardHUDLayout.solve(MoodboardHUDInput(
            viewportWidth: 480,
            selection: .connector
        ))
        #expect(narrow.showsSelectionBar)
        #expect(narrow.showsCompactConnectorBar)

        let wide = MoodboardHUDLayout.solve(MoodboardHUDInput(
            viewportWidth: 960,
            selection: .connector
        ))
        #expect(wide.showsSelectionBar)
        #expect(!wide.showsCompactConnectorBar)
    }

    @Test("NoteEditPresentationGeometry normalizes shortest straighten turn, clamps edge glide, and honors reduceMotion")
    func noteEditLiftAndStraightenGeometry() {
        // Shortest rotation angle in (-180, 180] prevents full-revolution spin
        #expect(abs(NoteEditPresentationGeometry.shortestRotationDegrees(-4) - (-4)) < 0.0001)
        #expect(abs(NoteEditPresentationGeometry.shortestRotationDegrees(356) - (-4)) < 0.0001)
        #expect(abs(NoteEditPresentationGeometry.shortestRotationDegrees(-355) - 5) < 0.0001)
        #expect(abs(NoteEditPresentationGeometry.shortestRotationDegrees(180) - 180) < 0.0001)
        #expect(abs(NoteEditPresentationGeometry.shortestRotationDegrees(-180) - 180) < 0.0001)
        #expect(NoteEditPresentationGeometry.shortestRotationDegrees(.nan) == 0)

        // Note near the left/top viewport edge clamps inward and preserves restingOffset back to desk spot
        let edgeGeometry = NoteEditPresentationGeometry.compute(
            nodeFrame: BoardRect(x: 0, y: 0, width: 260, height: 180),
            nodeRotationDegrees: 356,
            screenCenter: CGPoint(x: 90, y: 100),
            zoom: 1.0,
            viewportSize: CGSize(width: 1200, height: 800)
        )
        #expect(edgeGeometry.cardSize == CGSize(width: 260, height: 180))
        // minX = 130 + 16 = 146; minY = 90 + 56 = 146
        #expect(abs(edgeGeometry.liftedCenter.x - 146) < 0.001)
        #expect(abs(edgeGeometry.liftedCenter.y - 146) < 0.001)
        #expect(abs(edgeGeometry.restingOffset.width - (-56)) < 0.001)
        #expect(abs(edgeGeometry.restingOffset.height - (-46)) < 0.001)
        #expect(abs(edgeGeometry.restingRotationDegrees - (-4)) < 0.001)

        // Resting vs lifted visual state
        let resting = edgeGeometry.visualState(isLifted: false, isDismissingEmpty: false, reduceMotion: false)
        #expect(abs(resting.scale - 0.97) < 0.0001)
        #expect(abs(resting.rotationDegrees - (-4)) < 0.0001)
        #expect(resting.offset == edgeGeometry.restingOffset)
        #expect(resting.shadowRadius == 8)
        #expect(resting.accentRingOpacity == 0)
        #expect(resting.cardOpacity == 1.0)

        let lifted = edgeGeometry.visualState(isLifted: true, isDismissingEmpty: false, reduceMotion: false)
        #expect(lifted.scale == 1.0)
        #expect(lifted.rotationDegrees == 0)
        #expect(lifted.offset == .zero)
        #expect(lifted.shadowRadius == 18)
        #expect(lifted.accentRingOpacity == 1.0)

        // Empty newly-created cancel fades cleanly to 0 opacity
        let emptyDismiss = edgeGeometry.visualState(isLifted: false, isDismissingEmpty: true, reduceMotion: false)
        #expect(emptyDismiss.cardOpacity == 0.0)

        // Reduce Motion removes all spatial travel, rotation, and scale transitions
        let reducedResting = edgeGeometry.visualState(isLifted: false, isDismissingEmpty: false, reduceMotion: true)
        #expect(reducedResting.scale == 1.0)
        #expect(reducedResting.rotationDegrees == 0)
        #expect(reducedResting.offset == .zero)

        // Far off-screen note clamps resting offset travel to ±140pt so it never flies across the window
        let farGeometry = NoteEditPresentationGeometry.compute(
            nodeFrame: BoardRect(x: 0, y: 0, width: 260, height: 180),
            nodeRotationDegrees: 0,
            screenCenter: CGPoint(x: -500, y: 1600),
            zoom: 1.0,
            viewportSize: CGSize(width: 1200, height: 800)
        )
        #expect(abs(farGeometry.restingOffset.width - (-140)) < 0.001)
        #expect(abs(farGeometry.restingOffset.height - 140) < 0.001)
    }
}
