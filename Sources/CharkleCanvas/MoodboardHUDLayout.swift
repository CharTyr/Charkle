import CoreGraphics
import Foundation

/// Fixed layout width constants shared between `MoodboardHUDLayout` and SwiftUI chrome views
/// so unit tests over `320...2560pt` strictly guarantee zero runtime overlap.
public nonisolated enum MoodboardHUDMetrics {
    public static let horizontalMargin: CGFloat = 12
    public static let interSlotGap: CGFloat = 8

    // Bottom tool dock widths (measured fixed budgets)
    public static let dockWideWidth: CGFloat = 468
    public static let dockWideCompactExportWidth: CGFloat = 434
    public static let dockCompactWidth: CGFloat = 392
    public static let dockInlinePenExtraWidth: CGFloat = 198
    public static let dockInlineConnectorExtraWidth: CGFloat = 180

    // Zoom controls pill widths
    public static let zoomPillFullWidth: CGFloat = 152
    public static let zoomPillCompactWidth: CGFloat = 132

    // Contextual selection bar budgets
    public static let selectionBarDefaultWidth: CGFloat = 360
    public static let connectorBarFullWidth: CGFloat = 508
    public static let connectorBarCompactWidth: CGFloat = 316

    // Top palette header strip budgets
    public static let paletteLabelWidth: CGFloat = 78
    public static let paletteChipWidth: CGFloat = 88
    public static let paletteStripBasePadding: CGFloat = 24
    public static let topTrailingBaseClearance: CGFloat = 124
    public static let topTrailingUnsavedClearance: CGFloat = 276
}

public nonisolated enum MoodboardHUDToolOptions: Equatable, Sendable {
    case pen
    case connector
}

public nonisolated enum MoodboardHUDSelectionKind: Equatable, Sendable {
    case multi
    case image
    case note
    case group
    case palette
    case connector
}

public nonisolated enum MoodboardHUDDockStyle: Equatable, Sendable {
    case regular
    case compact
}

public nonisolated enum MoodboardHUDZoomStyle: Equatable, Sendable {
    case regular
    case compact
}

public nonisolated enum MoodboardHUDSlot: Hashable, Sendable {
    case dock
    case zoomPill
    case toolOptionsBar
    case selectionBar
}

public nonisolated struct MoodboardHUDInput: Equatable, Sendable {
    public var viewportWidth: CGFloat
    public var showsUnsavedBanner: Bool
    public var toolOptions: MoodboardHUDToolOptions?
    public var selection: MoodboardHUDSelectionKind?
    public var paletteCount: Int

    public init(
        viewportWidth: CGFloat,
        showsUnsavedBanner: Bool = false,
        toolOptions: MoodboardHUDToolOptions? = nil,
        selection: MoodboardHUDSelectionKind? = nil,
        paletteCount: Int = 0
    ) {
        self.viewportWidth = viewportWidth
        self.showsUnsavedBanner = showsUnsavedBanner
        self.toolOptions = toolOptions
        self.selection = selection
        self.paletteCount = max(0, paletteCount)
    }
}

/// Pure, deterministic width-negotiated layout output for Moodboard floating HUD chrome.
/// Guarantees zero collisions across `320...2560pt` viewports, monotonic degradation,
/// and strict mutual exclusion between contextual tool options and selection bar.
public nonisolated struct MoodboardHUDLayout: Equatable, Sendable {
    public var dockStyle: MoodboardHUDDockStyle
    public var showsExportLabel: Bool
    public var inlineToolOptions: Bool
    public var centerDockHorizontally: Bool
    public var stackZoomAboveDock: Bool
    public var dockNeedsHorizontalScroll: Bool
    public var zoomPillStyle: MoodboardHUDZoomStyle
    public var visiblePaletteCount: Int
    public var topTrailingClearance: CGFloat
    public var showsFloatingToolOptionsBar: Bool
    public var showsSelectionBar: Bool
    public var showsCompactConnectorBar: Bool
    public var rows: [[MoodboardHUDSlot]]
    public var intervals: [MoodboardHUDSlot: ClosedRange<CGFloat>]

    public static func solve(_ input: MoodboardHUDInput) -> MoodboardHUDLayout {
        let width = max(320, input.viewportWidth.isFinite ? input.viewportWidth : 1080)
        let margin = MoodboardHUDMetrics.horizontalMargin
        let gap = MoodboardHUDMetrics.interSlotGap
        let usable = max(0, width - margin * 2)

        // Contextual tool options (pen/connector) and selection bar are mutually exclusive:
        // active drawing/connector options win over selection bar when tool is pen/connector.
        let activeToolOptions = input.toolOptions
        let effectiveSelection: MoodboardHUDSelectionKind? = activeToolOptions == nil ? input.selection : nil

        // 1. Top palette strip negotiation (monotonic with viewportWidth)
        let topTrailing = input.showsUnsavedBanner
            ? MoodboardHUDMetrics.topTrailingUnsavedClearance
            : MoodboardHUDMetrics.topTrailingBaseClearance
        let paletteAvailable = max(0, width - margin - topTrailing - 16)
        let maxPaletteCap = min(input.paletteCount, 7)
        let visiblePaletteCount: Int
        if maxPaletteCap == 0 {
            visiblePaletteCount = 0
        } else {
            let overhead = MoodboardHUDMetrics.paletteStripBasePadding + MoodboardHUDMetrics.paletteLabelWidth
            let fitting = Int(floor(max(0, paletteAvailable - overhead) / MoodboardHUDMetrics.paletteChipWidth))
            visiblePaletteCount = max(0, min(maxPaletteCap, fitting))
        }

        // 2. Bottom dock & zoom pill negotiation (never overlapping!)
        let inlineExtra: CGFloat = switch activeToolOptions {
        case .pen: MoodboardHUDMetrics.dockInlinePenExtraWidth
        case .connector: MoodboardHUDMetrics.dockInlineConnectorExtraWidth
        case nil: 0
        }

        let dockStyle: MoodboardHUDDockStyle
        let showsExportLabel: Bool
        let inlineToolOptions: Bool
        let zoomStyle: MoodboardHUDZoomStyle
        let centerDock: Bool
        let stackZoom: Bool
        let dockW: CGFloat
        let zoomW: CGFloat

        // Try centered regular dock + inline options + regular zoom pill
        let wideInlineDockW = MoodboardHUDMetrics.dockWideWidth + inlineExtra
        let centeredWideInlineNeeded = wideInlineDockW * 0.5 + gap + MoodboardHUDMetrics.zoomPillFullWidth
        let halfUsable = usable * 0.5

        if activeToolOptions != nil && centeredWideInlineNeeded <= halfUsable {
            dockStyle = .regular
            showsExportLabel = true
            inlineToolOptions = true
            zoomStyle = .regular
            centerDock = true
            stackZoom = false
            dockW = wideInlineDockW
            zoomW = MoodboardHUDMetrics.zoomPillFullWidth
        } else if activeToolOptions != nil && (wideInlineDockW + gap + MoodboardHUDMetrics.zoomPillFullWidth <= usable) {
            // Left-shifted single row still fits inline options cleanly without touching zoom pill
            dockStyle = .regular
            showsExportLabel = true
            inlineToolOptions = true
            zoomStyle = .regular
            centerDock = false
            stackZoom = false
            dockW = wideInlineDockW
            zoomW = MoodboardHUDMetrics.zoomPillFullWidth
        } else if (MoodboardHUDMetrics.dockWideWidth * 0.5 + gap + MoodboardHUDMetrics.zoomPillFullWidth) <= halfUsable {
            // Centered regular dock + regular zoom pill (tool options float cleanly above)
            dockStyle = .regular
            showsExportLabel = true
            inlineToolOptions = false
            zoomStyle = .regular
            centerDock = true
            stackZoom = false
            dockW = MoodboardHUDMetrics.dockWideWidth
            zoomW = MoodboardHUDMetrics.zoomPillFullWidth
        } else if (MoodboardHUDMetrics.dockWideWidth + gap + MoodboardHUDMetrics.zoomPillFullWidth) <= usable {
            dockStyle = .regular
            showsExportLabel = true
            inlineToolOptions = false
            zoomStyle = .regular
            centerDock = false
            stackZoom = false
            dockW = MoodboardHUDMetrics.dockWideWidth
            zoomW = MoodboardHUDMetrics.zoomPillFullWidth
        } else if (MoodboardHUDMetrics.dockWideCompactExportWidth + gap + MoodboardHUDMetrics.zoomPillCompactWidth) <= usable {
            dockStyle = .regular
            showsExportLabel = false
            inlineToolOptions = false
            zoomStyle = .compact
            centerDock = false
            stackZoom = false
            dockW = MoodboardHUDMetrics.dockWideCompactExportWidth
            zoomW = MoodboardHUDMetrics.zoomPillCompactWidth
        } else if (MoodboardHUDMetrics.dockCompactWidth + gap + MoodboardHUDMetrics.zoomPillCompactWidth) <= usable {
            dockStyle = .compact
            showsExportLabel = false
            inlineToolOptions = false
            zoomStyle = .compact
            centerDock = false
            stackZoom = false
            dockW = MoodboardHUDMetrics.dockCompactWidth
            zoomW = MoodboardHUDMetrics.zoomPillCompactWidth
        } else {
            dockStyle = .compact
            showsExportLabel = false
            inlineToolOptions = false
            zoomStyle = .compact
            centerDock = true
            stackZoom = true
            dockW = min(usable, MoodboardHUDMetrics.dockCompactWidth)
            zoomW = min(usable, MoodboardHUDMetrics.zoomPillCompactWidth)
        }

        let dockNeedsScroll = stackZoom && MoodboardHUDMetrics.dockCompactWidth > usable
        let showsFloatingToolOptionsBar = (activeToolOptions != nil) && !inlineToolOptions
        let showsSelectionBar = effectiveSelection != nil

        // 3. Build explicit row topology & horizontal intervals for collision-freedom proof
        var rows: [[MoodboardHUDSlot]] = []
        var intervals: [MoodboardHUDSlot: ClosedRange<CGFloat>] = [:]

        if stackZoom {
            let dockStart = max(margin, (width - dockW) * 0.5)
            intervals[.dock] = dockStart...(dockStart + dockW)
            let zoomEnd = width - margin
            intervals[.zoomPill] = (zoomEnd - zoomW)...zoomEnd
            rows.append([.dock])
            rows.append([.zoomPill])
        } else {
            let zoomEnd = width - margin
            let zoomStart = zoomEnd - zoomW
            intervals[.zoomPill] = zoomStart...zoomEnd
            let dockStart: CGFloat
            if centerDock {
                dockStart = (width - dockW) * 0.5
            } else {
                // Center within remaining space left of zoom pill, clamped to margin
                let availLeft = zoomStart - gap - margin
                dockStart = margin + max(0, (availLeft - dockW) * 0.5)
            }
            intervals[.dock] = dockStart...(dockStart + dockW)
            rows.append([.dock, .zoomPill])
        }

        var showsCompactConnectorBar = false
        if showsFloatingToolOptionsBar {
            let barW = min(usable, activeToolOptions == .pen ? 280 : 210)
            let start = max(margin, (width - barW) * 0.5)
            intervals[.toolOptionsBar] = start...(start + barW)
            rows.append([.toolOptionsBar])
        } else if showsSelectionBar {
            let targetW: CGFloat
            if effectiveSelection == .connector {
                showsCompactConnectorBar = usable < MoodboardHUDMetrics.connectorBarFullWidth
                targetW = showsCompactConnectorBar
                    ? MoodboardHUDMetrics.connectorBarCompactWidth
                    : MoodboardHUDMetrics.connectorBarFullWidth
            } else {
                targetW = MoodboardHUDMetrics.selectionBarDefaultWidth
            }
            let barW = min(usable, targetW)
            let start = max(margin, (width - barW) * 0.5)
            intervals[.selectionBar] = start...(start + barW)
            rows.append([.selectionBar])
        }

        return MoodboardHUDLayout(
            dockStyle: dockStyle,
            showsExportLabel: showsExportLabel,
            inlineToolOptions: inlineToolOptions,
            centerDockHorizontally: centerDock,
            stackZoomAboveDock: stackZoom,
            dockNeedsHorizontalScroll: dockNeedsScroll,
            zoomPillStyle: zoomStyle,
            visiblePaletteCount: visiblePaletteCount,
            topTrailingClearance: topTrailing,
            showsFloatingToolOptionsBar: showsFloatingToolOptionsBar,
            showsSelectionBar: showsSelectionBar,
            showsCompactConnectorBar: showsCompactConnectorBar,
            rows: rows,
            intervals: intervals
        )
    }
}
