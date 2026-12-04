import CharkleCanvas
import CoreGraphics
import Foundation
import Testing

@Suite("macOS Hover Intent & Grouped Tooltip Standard Tests")
struct HoverTooltipStandardTests {

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // CharkleTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private func readSource(_ relativePath: String) throws -> String {
        let url = Self.repoRoot.appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func makeDescriptor(
        id: UUID = UUID(),
        text: String,
        shortcut: String? = nil,
        group: String? = nil,
        edge: CharkleTooltipEdge = .bottom,
        anchor: CGRect = CGRect(x: 200, y: 500, width: 32, height: 24)
    ) -> CharkleTooltipDescriptor {
        CharkleTooltipDescriptor(
            triggerID: id,
            text: text,
            shortcut: shortcut,
            group: group,
            edge: edge,
            anchorScreenRect: anchor
        )
    }

    // MARK: - 1. Canonical Timing Constants

    @Test("CharkleHoverTimings exposes locked three-tier timing ladder and pointer velocity constants")
    func canonicalTimingConstants() {
        // Tier 1: Label (Tooltip) — 500 / 0 / 400 / 140 / 60
        #expect(CharkleHoverTimings.labelOpenDelayMs == 500)
        #expect(CharkleHoverTimings.labelCloseDelayMs == 0)
        #expect(CharkleHoverTimings.labelWarmWindowMs == 400)
        #expect(CharkleHoverTimings.labelGroupGapToleranceMs == 90)
        #expect(abs(CharkleHoverTimings.labelFadeInSeconds - 0.14) < 1e-9)
        #expect(abs(CharkleHoverTimings.labelFadeOutSeconds - 0.06) < 1e-9)
        #expect(abs(CharkleHoverTimings.labelOpenDelaySeconds - 0.5) < 1e-9)
        #expect(abs(CharkleHoverTimings.labelWarmWindowSeconds - 0.4) < 1e-9)
        #expect(abs(CharkleHoverTimings.labelGroupGapToleranceSeconds - 0.09) < 1e-9)

        // Tier 2: Card (Hover Card / Submenu) — 700 / 300 / 60 / 200 / 120
        #expect(CharkleHoverTimings.cardOpenDelayMs == 700)
        #expect(CharkleHoverTimings.cardCloseGraceMs == 300)
        #expect(CharkleHoverTimings.cardSwapSlowRestMs == 60)
        #expect(abs(CharkleHoverTimings.cardFadeInSeconds - 0.20) < 1e-9)
        #expect(abs(CharkleHoverTimings.cardFadeOutSeconds - 0.12) < 1e-9)
        #expect(abs(CharkleHoverTimings.cardCrossFadeSeconds - 0.20) < 1e-9)
        #expect(CharkleHoverTimings.cardDropOffsetPt == 4.0)

        // Tier 3 (1A): Preview Panel (Notch Shelf empty-cursor) — 500 / 400
        #expect(CharkleHoverTimings.previewPanelOpenDelayMs == 500)
        #expect(CharkleHoverTimings.previewPanelLeaveGraceMs == 400)
        #expect(abs(CharkleHoverTimings.previewPanelOpenDelaySeconds - 0.5) < 1e-9)
        #expect(abs(CharkleHoverTimings.previewPanelLeaveGraceSeconds - 0.4) < 1e-9)

        // Tier 3 (2A): Preview Media (Video / GIF card) — 500 / 60 / 250 / 140
        #expect(CharkleHoverTimings.previewMediaOpenDelayMs == 500)
        #expect(CharkleHoverTimings.previewMediaWarmGraceMs == 300)
        #expect(CharkleHoverTimings.previewSwapSlowRestMs == 60)
        #expect(abs(CharkleHoverTimings.previewFadeInSeconds - 0.25) < 1e-9)
        #expect(abs(CharkleHoverTimings.previewFadeOutSeconds - 0.14) < 1e-9)
        #expect(CharkleHoverTimings.previewSlideOffsetPt == 8.0)
        #expect(abs(CharkleHoverTimings.previewMediaOpenDelaySeconds - 0.5) < 1e-9)
        #expect(abs(CharkleHoverTimings.previewMediaWarmGraceSeconds - 0.3) < 1e-9)
        #expect(abs(CharkleHoverTimings.previewSwapSlowRestSeconds - 0.06) < 1e-9)

        // Pointer Velocity Gate — 90ms window / 0.1 pt/ms threshold
        #expect(abs(CharkleHoverTimings.velocityWindowSeconds - 0.09) < 1e-9)
        #expect(abs(CharkleHoverTimings.fastSpeedThresholdPtPerMs - 0.1) < 1e-9)
    }

    // MARK: - 2. PointerVelocityMath

    @Test("PointerVelocityMath classifies fast sweeps (> 0.1 pt/ms) vs slow/resting (<= 0.1 pt/ms)")
    func pointerVelocityFastVsSlowClassification() {
        var math = PointerVelocityMath()

        // Fast sweep: 40pt over 50ms = 0.8 pt/ms (> 0.1 pt/ms)
        math.record(point: CGPoint(x: 0, y: 0), at: 10.000)
        math.record(point: CGPoint(x: 40, y: 0), at: 10.050)
        #expect(abs(math.speedPtPerMs(at: 10.050) - 0.8) < 1e-6)
        #expect(math.isFast(at: 10.050))
        #expect(!math.isSlowOrResting(at: 10.050))
        #expect(math.slowSince == nil)
        #expect(!math.hasRestedSlowly(forMs: 60, at: 10.050))

        // Reset and test exact threshold boundary: 5pt over 50ms = 0.1 pt/ms (<= 0.1 -> slow/resting)
        math.reset()
        #expect(math.samples.isEmpty)
        #expect(math.slowSince == nil)

        math.record(point: CGPoint(x: 10, y: 10), at: 20.000)
        math.record(point: CGPoint(x: 15, y: 10), at: 20.050)
        #expect(abs(math.speedPtPerMs(at: 20.050) - 0.1) < 1e-6)
        #expect(!math.isFast(at: 20.050))
        #expect(math.isSlowOrResting(at: 20.050))
        #expect(math.slowSince == 20.000)
    }

    @Test("PointerVelocityMath prunes samples outside 90ms window and confirms 60ms slow rest")
    func pointerVelocityWindowPruningAndSlowRest() {
        var math = PointerVelocityMath()

        // Fast burst at t = 1.000 -> 1.030 (30pt in 30ms = 1.0 pt/ms)
        math.record(point: CGPoint(x: 0, y: 0), at: 1.000)
        math.record(point: CGPoint(x: 30, y: 0), at: 1.030)
        #expect(math.isFast(at: 1.030))
        #expect(math.slowSince == nil)

        // Advance past the 90ms window (> 1.120s): earlier fast samples are pruned on record
        math.record(point: CGPoint(x: 31, y: 0), at: 1.130)
        #expect(math.samples.count == 1)
        #expect(math.isSlowOrResting(at: 1.130))
        #expect(math.slowSince == 1.130)

        // Small drift after 40ms (1pt / 40ms = 0.025 pt/ms): slow, but < 60ms rest
        math.record(point: CGPoint(x: 32, y: 0), at: 1.170)
        #expect(math.isSlowOrResting(at: 1.170))
        #expect(!math.hasRestedSlowly(forMs: 60, at: 1.170))

        // At +60ms from slowSince (1.190): slow-rest confirmed
        math.record(point: CGPoint(x: 32.5, y: 0), at: 1.190)
        #expect(math.isSlowOrResting(at: 1.190))
        #expect(math.hasRestedSlowly(forMs: 60, at: 1.190))

        // Stationary pointer after a fast sweep without new move events decays past 90ms window and satisfies 60ms rest
        var stationary = PointerVelocityMath()
        stationary.record(point: CGPoint(x: 0, y: 0), at: 5.000)
        stationary.record(point: CGPoint(x: 40, y: 0), at: 5.020)
        #expect(stationary.isFast(at: 5.020))
        #expect(!stationary.hasRestedSlowly(forMs: 60, at: 5.050))
        // After 100ms stationary (> 90ms window, >= 60ms elapsed since last sample)
        #expect(stationary.isSlowOrResting(at: 5.120))
        #expect(stationary.hasRestedSlowly(forMs: 60, at: 5.120))
    }

    // MARK: - 3. CharkleTooltipStateMachine

    @Test("Sweeping across triggers before 500ms opens nothing; resting 500ms opens label")
    func tooltipColdOpenAndSweepPrevention() {
        var sm = CharkleTooltipStateMachine()
        let itemA = makeDescriptor(text: "瀑布流", shortcut: "1", group: "topbar-view-modes")
        let itemB = makeDescriptor(text: "等高网格", shortcut: "2", group: "topbar-view-modes")

        // Enter A -> schedules 500ms cold open, nothing visible yet
        let enterA = sm.pointerEntered(itemA, at: 10.0)
        #expect(enterA == .scheduleOpen(triggerID: itemA.triggerID, delayMs: 500, hideCurrent: false))
        #expect(sm.visibleItem == nil)
        #expect(sm.pendingItem == itemA)

        // Sweep to B at +200ms before A fires -> restarts single 500ms clock for B
        let enterB = sm.pointerEntered(itemB, at: 10.2)
        #expect(enterB == .scheduleOpen(triggerID: itemB.triggerID, delayMs: 500, hideCurrent: false))
        #expect(sm.visibleItem == nil)
        #expect(sm.pendingItem == itemB)

        // Stale timer callback for A must be ignored
        #expect(sm.openTimerFired(for: itemA.triggerID, at: 10.5) == .none)
        #expect(sm.visibleItem == nil)

        // Leaving B before its 500ms elapses cancels pending without ever showing
        let exitB = sm.pointerExited(triggerID: itemB.triggerID, at: 10.6)
        #expect(exitB == .cancelPending)
        #expect(sm.visibleItem == nil)
        #expect(sm.pendingItem == nil)

        // Re-enter B and rest full 500ms -> opens label
        #expect(sm.pointerEntered(itemB, at: 11.0) == .scheduleOpen(triggerID: itemB.triggerID, delayMs: 500, hideCurrent: false))
        let fired = sm.openTimerFired(for: itemB.triggerID, at: 11.5)
        #expect(fired == .show(item: itemB, animated: true))
        #expect(sm.visibleItem == itemB)
        #expect(sm.pendingItem == nil)
    }

    @Test("Moving to neighbour in same group switches in place at 0ms without closing")
    func tooltipInGroupSiblingZeroMsSwap() {
        var sm = CharkleTooltipStateMachine()
        let itemA = makeDescriptor(text: "在访达中显示", group: "inspector-quick-actions", edge: .top)
        let itemB = makeDescriptor(text: "拷贝", shortcut: "⌘C", group: "inspector-quick-actions", edge: .top)
        let itemOther = makeDescriptor(text: "搜索", group: "topbar-search", edge: .bottom)

        // Open A after 500ms dwell
        _ = sm.pointerEntered(itemA, at: 1.0)
        #expect(sm.openTimerFired(for: itemA.triggerID, at: 1.5) == .show(item: itemA, animated: true))

        // Glide to sibling B in same group -> instant 0ms in-place morph, stays open
        let morph = sm.pointerEntered(itemB, at: 1.6)
        #expect(morph == .morphInPlace(item: itemB))
        #expect(sm.visibleItem == itemB)
        #expect(sm.pendingItem == nil)

        // Late exit event from A after B already entered must not close B
        #expect(sm.pointerExited(triggerID: itemA.triggerID, at: 1.61) == .none)
        #expect(sm.visibleItem == itemB)

        // Moving to a different group hides current and resets to 500ms cold delay
        let crossGroup = sm.pointerEntered(itemOther, at: 1.7)
        #expect(crossGroup == .scheduleOpen(triggerID: itemOther.triggerID, delayMs: 500, hideCurrent: true))
        #expect(sm.visibleItem == nil)
        #expect(sm.pendingItem == itemOther)
    }

    @Test("Leaving group hides at 0ms and holds 400ms warm window before resetting to 500ms")
    func tooltipGroupWarmWindow() {
        var sm = CharkleTooltipStateMachine()
        let itemA = makeDescriptor(text: "剪切", shortcut: "⌘X", group: "inspector-quick-actions", edge: .top)
        let itemB = makeDescriptor(text: "移至废纸篓", shortcut: "⌫", group: "inspector-quick-actions", edge: .top)

        // Open A
        _ = sm.pointerEntered(itemA, at: 10.0)
        _ = sm.openTimerFired(for: itemA.triggerID, at: 10.5)
        #expect(sm.visibleItem == itemA)

        // Leave A at t = 11.0 -> hides immediately (0ms close delay) and arms 400ms warm window
        let hideEffect = sm.pointerExited(triggerID: itemA.triggerID, at: 11.0)
        #expect(hideEffect == .hide(animated: true))
        #expect(sm.visibleItem == nil)
        #expect(sm.warmGroupID == "inspector-quick-actions")
        #expect(sm.warmUntil != nil)
        if let warmUntil = sm.warmUntil {
            #expect(abs(warmUntil - 11.4) < 1e-9)
        }

        // Brief gap crossing within 90ms tolerance morphs seamlessly in place
        let gapMorph = sm.pointerEntered(itemB, at: 11.05)
        #expect(gapMorph == .morphInPlace(item: itemB))
        #expect(sm.visibleItem == itemB)

        // Leave B at t = 12.0, then re-enter within 400ms (after 90ms gap, at t = 12.25) -> 0ms instant show
        #expect(sm.pointerExited(triggerID: itemB.triggerID, at: 12.0) == .hide(animated: true))
        let warmShow = sm.pointerEntered(itemA, at: 12.25)
        #expect(warmShow == .show(item: itemA, animated: true))
        #expect(sm.visibleItem == itemA)

        // Leave A at t = 13.0, then re-enter AFTER 400ms (at t = 13.45) -> cold 500ms wait again
        #expect(sm.pointerExited(triggerID: itemA.triggerID, at: 13.0) == .hide(animated: true))
        let coldAgain = sm.pointerEntered(itemB, at: 13.45)
        #expect(coldAgain == .scheduleOpen(triggerID: itemB.triggerID, delayMs: 500, hideCurrent: false))
        #expect(sm.visibleItem == nil)
    }

    @Test("Pressing trigger hides immediately and suppresses re-open until pointer leaves that trigger")
    func tooltipPressSuppressionUntilLeave() {
        var sm = CharkleTooltipStateMachine()
        let itemA = makeDescriptor(text: "拷贝", shortcut: "⌘C", group: "inspector-quick-actions")

        // Open A
        _ = sm.pointerEntered(itemA, at: 2.0)
        _ = sm.openTimerFired(for: itemA.triggerID, at: 2.5)
        #expect(sm.visibleItem == itemA)

        // Press hides immediately without fade delay and suppresses A
        let pressEffect = sm.pointerPressed(triggerID: itemA.triggerID, at: 2.6)
        #expect(pressEffect == .hide(animated: false))
        #expect(sm.visibleItem == nil)
        #expect(sm.suppressedTriggerID == itemA.triggerID)
        #expect(sm.warmGroupID == nil)

        // Duplicate hover/re-enter on the same trigger while still pressed/suppressed does nothing
        #expect(sm.pointerEntered(itemA, at: 2.7) == .none)
        #expect(sm.visibleItem == nil)
        #expect(sm.pendingItem == nil)

        // Leaving the pressed trigger clears suppression
        #expect(sm.pointerExited(triggerID: itemA.triggerID, at: 2.8) == .none)
        #expect(sm.suppressedTriggerID == nil)

        // Re-entering after leaving schedules normal 500ms cold open
        #expect(sm.pointerEntered(itemA, at: 2.9) == .scheduleOpen(triggerID: itemA.triggerID, delayMs: 500, hideCurrent: false))
    }

    @Test("Keyboard focus opens immediately at 0ms and Escape / dismiss hides immediately")
    func tooltipKeyboardFocusAndEscapeDismiss() {
        var sm = CharkleTooltipStateMachine()
        let itemA = makeDescriptor(text: "缩小", shortcut: "-", group: "quicklook-hud", edge: .top)
        let itemB = makeDescriptor(text: "放大", shortcut: "+", group: "quicklook-hud", edge: .top)

        // Keyboard focus opens immediately (0ms)
        let focusA = sm.keyboardFocused(itemA, at: 5.0)
        #expect(focusA == .show(item: itemA, animated: true))
        #expect(sm.visibleItem == itemA)
        #expect(sm.isShownForKeyboardFocus)

        // Moving keyboard focus to sibling in same group morphs in place at 0ms
        let focusB = sm.keyboardFocused(itemB, at: 5.1)
        #expect(focusB == .morphInPlace(item: itemB))
        #expect(sm.visibleItem == itemB)
        #expect(sm.isShownForKeyboardFocus)

        // Escape hides immediately
        let esc = sm.escapePressed(at: 5.2)
        #expect(esc == .hide(animated: false))
        #expect(sm.visibleItem == nil)
        #expect(!sm.isShownForKeyboardFocus)

        // Keyboard unfocus hides when shown for keyboard focus
        _ = sm.keyboardFocused(itemA, at: 5.3)
        #expect(sm.keyboardUnfocused(triggerID: itemA.triggerID, at: 5.4) == .hide(animated: true))
        #expect(sm.visibleItem == nil)
    }

    @Test("CharkleTooltipLayout flips edges near display bounds and clamps inside visible screen")
    func tooltipLayoutFlipAndClamp() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 835)
        let full = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let pill = CGSize(width: 120, height: 26)

        // Near bottom edge preferring .bottom -> flips to .top
        let bottomAnchor = CGRect(x: 600, y: 44, width: 32, height: 24)
        let flippedUp = CharkleTooltipLayout.place(
            anchorRect: bottomAnchor,
            pillSize: pill,
            preferredEdge: .bottom,
            visibleScreenFrame: visible,
            fullScreenFrame: full
        )
        #expect(flippedUp.resolvedEdge == .top)
        #expect(flippedUp.pillFrame.minY >= bottomAnchor.maxY)

        // Near right edge -> horizontally clamped within visibleScreenFrame minus 8pt inset
        let rightAnchor = CGRect(x: 1410, y: 400, width: 24, height: 24)
        let clampedRight = CharkleTooltipLayout.place(
            anchorRect: rightAnchor,
            pillSize: pill,
            preferredEdge: .bottom,
            visibleScreenFrame: visible,
            fullScreenFrame: full
        )
        #expect(clampedRight.pillFrame.maxX <= visible.maxX - 8.0 + 1e-6)
        #expect(clampedRight.pillFrame.minX >= visible.minX + 8.0 - 1e-6)
    }

    // MARK: - 4. HoverMediaPreviewGateMath (2A)

    @Test("HoverMediaPreviewGateMath enforces 500ms cold dwell, 60ms warm neighbour swap, fast-sweep suppression, and Reduce Motion")
    func hoverMediaPreviewGateMathRules() {
        // Cold dwell: 500ms required
        let coldAtStart = HoverMediaPreviewGateMath.remainingDwellSeconds(
            enteredAt: 10.0,
            lastFastMotionAt: nil,
            isPointerCurrentlyFast: false,
            isWarmSwap: false,
            reduceMotion: false,
            at: 10.0
        )
        #expect(coldAtStart != nil)
        if let coldAtStart {
            #expect(abs(coldAtStart - 0.5) < 1e-6)
        }

        let coldMidway = HoverMediaPreviewGateMath.remainingDwellSeconds(
            enteredAt: 10.0,
            lastFastMotionAt: nil,
            isPointerCurrentlyFast: false,
            isWarmSwap: false,
            reduceMotion: false,
            at: 10.35
        )
        #expect(coldMidway != nil)
        if let coldMidway {
            #expect(abs(coldMidway - 0.15) < 1e-6)
        }

        let coldReady = HoverMediaPreviewGateMath.remainingDwellSeconds(
            enteredAt: 10.0,
            lastFastMotionAt: nil,
            isPointerCurrentlyFast: false,
            isWarmSwap: false,
            reduceMotion: false,
            at: 10.50
        )
        #expect(coldReady == nil)

        // Warm swap eligibility: true while revealed or within 300ms after leave; false past 300ms
        #expect(HoverMediaPreviewGateMath.isWarmSwapEligible(isCurrentlyRevealed: true, lastRevealedEndTime: nil, at: 20.0))
        #expect(HoverMediaPreviewGateMath.isWarmSwapEligible(isCurrentlyRevealed: false, lastRevealedEndTime: 20.0, at: 20.25))
        #expect(!HoverMediaPreviewGateMath.isWarmSwapEligible(isCurrentlyRevealed: false, lastRevealedEndTime: 20.0, at: 20.35))

        // Warm neighbour slow-rest swap: 60ms required
        let warmEarly = HoverMediaPreviewGateMath.remainingDwellSeconds(
            enteredAt: 20.1,
            lastFastMotionAt: nil,
            isPointerCurrentlyFast: false,
            isWarmSwap: true,
            reduceMotion: false,
            at: 20.13
        )
        #expect(warmEarly != nil)
        if let warmEarly {
            #expect(abs(warmEarly - 0.03) < 1e-6)
        }

        let warmReady = HoverMediaPreviewGateMath.remainingDwellSeconds(
            enteredAt: 20.1,
            lastFastMotionAt: nil,
            isPointerCurrentlyFast: false,
            isWarmSwap: true,
            reduceMotion: false,
            at: 20.16
        )
        #expect(warmReady == nil)

        // Fast sweep ignored: never ready while fast, and dwell restarts from lastFastMotionAt
        let duringFast = HoverMediaPreviewGateMath.remainingDwellSeconds(
            enteredAt: 30.0,
            lastFastMotionAt: 30.8,
            isPointerCurrentlyFast: true,
            isWarmSwap: true,
            reduceMotion: false,
            at: 30.8
        )
        #expect(duringFast != nil && (duringFast ?? 0) >= 0.06)

        let rightAfterFastCold = HoverMediaPreviewGateMath.remainingDwellSeconds(
            enteredAt: 30.0,
            lastFastMotionAt: 30.4,
            isPointerCurrentlyFast: false,
            isWarmSwap: false,
            reduceMotion: false,
            at: 30.6
        )
        #expect(rightAfterFastCold != nil)
        if let rightAfterFastCold {
            #expect(abs(rightAfterFastCold - 0.3) < 1e-6)
        }

        // Reduce Motion suppresses auto-play completely (.infinity)
        let reduced = HoverMediaPreviewGateMath.remainingDwellSeconds(
            enteredAt: 40.0,
            lastFastMotionAt: nil,
            isPointerCurrentlyFast: false,
            isWarmSwap: true,
            reduceMotion: true,
            at: 50.0
        )
        #expect(reduced == .infinity)
    }

    // MARK: - 5. Source-Level macOS UI Contracts

    @Test("Inspector quick-action row uses 4 equal icon-only buttons in shared tooltip group without squeezed text labels")
    func inspectorQuickActionsIconOnlyContract() throws {
        let inspector = try readSource("Sources/CharkleApp/Views/InspectorView.swift")

        guard let rowStart = inspector.range(of: "let row2ContainerShape ="),
              let rowEnd = inspector.range(of: "row2ContainerShape.strokeBorder(", range: rowStart.upperBound..<inspector.endIndex) else {
            Issue.record("Expected quick-action row bounded by row2ContainerShape in InspectorView.swift")
            return
        }
        let quickActionRow = String(inspector[rowStart.lowerBound..<rowEnd.upperBound])

        #expect(quickActionRow.contains("group: \"inspector-quick-actions\""))
        #expect(quickActionRow.contains("Image(systemName: \"folder\")"))
        #expect(quickActionRow.contains("Image(systemName: \"doc.on.doc\")"))
        #expect(quickActionRow.contains("Image(systemName: \"scissors\")"))
        #expect(quickActionRow.contains("Image(systemName: \"trash\")"))
        #expect(quickActionRow.contains("InspectorQuickActionButtonStyle(isDestructive: false)"))
        #expect(quickActionRow.contains("InspectorQuickActionButtonStyle(isDestructive: true)"))
        #expect(quickActionRow.contains(".charkleTooltip(\"在访达中显示\", group: \"inspector-quick-actions\", edge: .top)"))
        #expect(quickActionRow.contains(".charkleTooltip(\"拷贝\", shortcut: \"⌘C\", group: \"inspector-quick-actions\", edge: .top)"))
        #expect(quickActionRow.contains(".charkleTooltip(\"剪切\", shortcut: \"⌘X\", group: \"inspector-quick-actions\", edge: .top)"))
        #expect(quickActionRow.contains(".charkleTooltip(\"移至废纸篓\", shortcut: \"⌫\", group: \"inspector-quick-actions\", edge: .top)"))

        // Must never regress to squeezed SwiftUI Label("访达"/"拷贝"/"剪切"/"删除", ...) inside the 4-button row
        // (distinct from .accessibilityLabel("拷贝") / .accessibilityLabel("剪切"))
        let squeezedLabelRegex = try NSRegularExpression(pattern: #"(?<![A-Za-z])Label\("(?:访达|拷贝|剪切|删除)""#)
        let fullRange = NSRange(quickActionRow.startIndex..., in: quickActionRow)
        #expect(
            squeezedLabelRegex.firstMatch(in: quickActionRow, range: fullRange) == nil,
            "Inspector quick-action row must remain icon-only without squeezed text Labels"
        )
    }

    @Test("MainWindowView top-bar viewSortDensityIsland uses trackless segmented control inside Liquid Glass with shared tooltip group")
    func mainWindowTracklessSegmentedControlContract() throws {
        let mainWindow = try readSource("Sources/CharkleApp/Views/MainWindowView.swift")

        guard let islandStart = mainWindow.range(of: "private func viewSortDensityIsland(") else {
            Issue.record("Expected viewSortDensityIsland in MainWindowView.swift")
            return
        }
        let islandWindow = String(mainWindow[islandStart.lowerBound...].prefix(3500))
        #expect(islandWindow.contains("showsTrack: false"))
        #expect(islandWindow.contains("tooltipGroup: \"topbar-view-modes\""))
        #expect(islandWindow.contains("tooltipEdge: .bottom"))
    }

    @Test("Zero bare .help( calls remain across migrated macOS views and controls")
    func zeroBareSwiftUIHelpModifiersRemaining() throws {
        let checkedFiles = [
            "Sources/CharkleApp/DesignSystem/CharkleControls.swift",
            "Sources/CharkleApp/Views/InspectorView.swift",
            "Sources/CharkleApp/Views/MainWindowView.swift",
            "Sources/CharkleApp/Views/MoodboardGeneratorSheet.swift",
            "Sources/CharkleApp/Views/SidebarView.swift",
            "Sources/CharkleApp/Views/QuickLookOverlayView.swift",
            "Sources/CharkleCanvas/MoodboardCanvasView.swift",
            "Sources/CharkleCanvas/MoodboardCanvasView+Selection.swift",
            "Sources/CharkleCanvas/MoodboardCanvasView+Gestures.swift",
            "Sources/CharkleCanvas/MoodboardCanvasView+Chrome.swift",
            "Sources/CharkleCanvas/MoodboardCanvasView+Mutations.swift",
            "Sources/CharkleCanvas/FreeformInputBridge.swift",
            "Sources/CharkleCanvas/FreeformStage.swift",
            "Sources/CharkleCanvas/MoodboardHUDLayout.swift",
            "Sources/CharkleCanvas/MoodboardNodeViews.swift",
            "Sources/CharkleCanvas/NoteEditOverlay.swift"
        ]

        for path in checkedFiles {
            let source = try readSource(path)
            #expect(!source.contains(".help("), "\(path) must use .charkleTooltip(...) with zero bare .help( remaining")
        }
    }

    @Test("NotchShelfController references canonical CharkleHoverTimings 500ms open dwell and 400ms leave grace")
    func notchShelfControllerTimingsContract() throws {
        let notch = try readSource("Sources/CharkleApp/Notch/NotchShelfController.swift")

        #expect(notch.contains("PointerVelocityTracker()"))
        #expect(notch.contains("CharkleHoverTimings.previewPanelOpenDelaySeconds"))
        #expect(notch.contains("CharkleHoverTimings.previewPanelLeaveGraceSeconds"))
    }

    @Test("FloatingSyncStatusPill uses constant fixed-width icon/ring indicator so sync status never resizes top bar")
    func floatingSyncStatusPillFixedWidthContract() throws {
        let mainWindow = try readSource("Sources/CharkleApp/Views/MainWindowView.swift")

        guard let pillStart = mainWindow.range(of: "private struct FloatingSyncStatusPill: View {"),
              let pillEnd = mainWindow.range(of: "private var syncDotColor: Color {", range: pillStart.upperBound..<mainWindow.endIndex) else {
            Issue.record("Expected FloatingSyncStatusPill body in MainWindowView.swift")
            return
        }
        let pillBody = String(mainWindow[pillStart.lowerBound..<pillEnd.lowerBound])

        #expect(pillBody.contains("syncIndicatorGlyph"))
        #expect(pillBody.contains(".frame(width: 26, height: 24)"))
        #expect(pillBody.contains(".charkleTooltip(syncPillLabel, group: \"topbar-actions\", edge: .bottom)"))
        #expect(!pillBody.contains("Text(syncPillLabel)"), "FloatingSyncStatusPill must never render variable-width inline text inside the top toolbar")
    }
}
