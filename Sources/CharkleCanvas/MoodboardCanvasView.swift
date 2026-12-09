import AppKit
import CharkleCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Moodboard Interactive Tool Mode

public enum MoodboardTool: String, CaseIterable, Sendable {
    case select
    case pan
    case connector
    case pen
    case eraser

    public var label: String {
        switch self {
        case .select: "选择"
        case .pan: "抓手"
        case .connector: "连线"
        case .pen: "手绘"
        case .eraser: "橡皮"
        }
    }

    public var shortcutHint: String {
        switch self {
        case .select: "V"
        case .pan: "H"
        case .connector: "C"
        case .pen: "P"
        case .eraser: "E"
        }
    }
}

public struct MoodboardCanvasCallbacks {
    public var onCommitDocument: (MoodboardDocument) -> Void
    public var onCommitAction: ((MoodboardDocument, String?, String?) -> Void)?
    public var onCancelEmptyNodeCreation: ((MoodboardDocument, String) -> Void)?
    public var onPersistViewport: (BoardPoint, Double) -> Void
    public var onUndo: () -> Void
    public var onRedo: () -> Void
    public var onSelectionChanged: (Set<UUID>) -> Void
    public var onShowNotice: (String, String?) -> Void
    public var onBoardContentChanged: () -> Void
    public var onSelectSwapTarget: (UUID?) -> Void
    public var onOpenQuickLook: (AssetRecord) -> Void
    public var onDoubleClickAsset: (AssetRecord) -> Void
    public var onRevealInLibrary: (UUID) -> Void
    public var onRevealInFinder: (UUID) -> Void
    public var onOpenWithDefaultApp: ([UUID]) -> Void
    public var onCopyAssets: ([UUID]) -> Void
    public var onCopyAssetsWithFragment: (([UUID], Data?) -> Void)?
    public var onCutAssets: ([UUID]) -> Void
    public var onCutAssetsWithFragment: (([UUID], Data?) -> Void)?
    public var onPasteIntoBoard: (BoardPoint?, LocalImportMode?) -> Void
    public var onDropExternalInputs: ([CaptureInput], BoardPoint?, NSEvent.ModifierFlags) -> Void
    public var onDropLibraryAssetIDs: ([UUID], BoardPoint?) -> Void
    public var onCopyColorHex: (String) -> Void
    public var onSearchByColorHex: (String) -> Void
    public var onCopyExportedImage: (MoodboardExportOptions) -> Void
    public var onSaveExportedImage: (MoodboardExportFormat, MoodboardExportOptions) -> Void
    public var onExportFigmaBundle: (MoodboardExportOptions) -> Void
    public var onExportPureRef: () -> Void
    public var onOpenInPureRef: () -> Void
    public var onOpenFigmaPluginGuide: () -> Void
    public var onSmartFocusNode: (UUID, UUID, String?) -> Void
    public var onVisualMatchCropNode: (UUID, UUID, UUID) -> Void
    public var onCleanCropNode: (UUID, UUID) -> Void
    public var onPinpointAnnotateNode: (UUID, UUID, String, String) -> Void

    public init(
        onCommitDocument: @escaping (MoodboardDocument) -> Void = { _ in },
        onCommitAction: ((MoodboardDocument, String?, String?) -> Void)? = nil,
        onCancelEmptyNodeCreation: ((MoodboardDocument, String) -> Void)? = nil,
        onPersistViewport: @escaping (BoardPoint, Double) -> Void = { _, _ in },
        onUndo: @escaping () -> Void = {},
        onRedo: @escaping () -> Void = {},
        onSelectionChanged: @escaping (Set<UUID>) -> Void = { _ in },
        onShowNotice: @escaping (String, String?) -> Void = { _, _ in },
        onBoardContentChanged: @escaping () -> Void = {},
        onSelectSwapTarget: @escaping (UUID?) -> Void = { _ in },
        onOpenQuickLook: @escaping (AssetRecord) -> Void = { _ in },
        onDoubleClickAsset: ((AssetRecord) -> Void)? = nil,
        onRevealInLibrary: @escaping (UUID) -> Void = { _ in },
        onRevealInFinder: @escaping (UUID) -> Void = { _ in },
        onOpenWithDefaultApp: @escaping ([UUID]) -> Void = { _ in },
        onCopyAssets: @escaping ([UUID]) -> Void = { _ in },
        onCopyAssetsWithFragment: (([UUID], Data?) -> Void)? = nil,
        onCutAssets: @escaping ([UUID]) -> Void = { _ in },
        onCutAssetsWithFragment: (([UUID], Data?) -> Void)? = nil,
        onPasteIntoBoard: @escaping (BoardPoint?, LocalImportMode?) -> Void = { _, _ in },
        onDropExternalInputs: @escaping ([CaptureInput], BoardPoint?, NSEvent.ModifierFlags) -> Void = { _, _, _ in },
        onDropLibraryAssetIDs: @escaping ([UUID], BoardPoint?) -> Void = { _, _ in },
        onCopyColorHex: @escaping (String) -> Void = { _ in },
        onSearchByColorHex: @escaping (String) -> Void = { _ in },
        onCopyExportedImage: @escaping (MoodboardExportOptions) -> Void = { _ in },
        onSaveExportedImage: @escaping (MoodboardExportFormat, MoodboardExportOptions) -> Void = { _, _ in },
        onExportFigmaBundle: @escaping (MoodboardExportOptions) -> Void = { _ in },
        onExportPureRef: @escaping () -> Void = {},
        onOpenInPureRef: @escaping () -> Void = {},
        onOpenFigmaPluginGuide: @escaping () -> Void = {},
        onSmartFocusNode: @escaping (UUID, UUID, String?) -> Void = { _, _, _ in },
        onVisualMatchCropNode: @escaping (UUID, UUID, UUID) -> Void = { _, _, _ in },
        onCleanCropNode: @escaping (UUID, UUID) -> Void = { _, _ in },
        onPinpointAnnotateNode: @escaping (UUID, UUID, String, String) -> Void = { _, _, _, _ in }
    ) {
        self.onCommitDocument = onCommitDocument
        self.onCommitAction = onCommitAction
        self.onCancelEmptyNodeCreation = onCancelEmptyNodeCreation
        self.onPersistViewport = onPersistViewport
        self.onUndo = onUndo
        self.onRedo = onRedo
        self.onSelectionChanged = onSelectionChanged
        self.onShowNotice = onShowNotice
        self.onBoardContentChanged = onBoardContentChanged
        self.onSelectSwapTarget = onSelectSwapTarget
        self.onOpenQuickLook = onOpenQuickLook
        self.onDoubleClickAsset = onDoubleClickAsset ?? onOpenQuickLook
        self.onRevealInLibrary = onRevealInLibrary
        self.onRevealInFinder = onRevealInFinder
        self.onOpenWithDefaultApp = onOpenWithDefaultApp
        self.onCopyAssets = onCopyAssets
        self.onCopyAssetsWithFragment = onCopyAssetsWithFragment
        self.onCutAssets = onCutAssets
        self.onCutAssetsWithFragment = onCutAssetsWithFragment
        self.onPasteIntoBoard = onPasteIntoBoard
        self.onDropExternalInputs = onDropExternalInputs
        self.onDropLibraryAssetIDs = onDropLibraryAssetIDs
        self.onCopyColorHex = onCopyColorHex
        self.onSearchByColorHex = onSearchByColorHex
        self.onCopyExportedImage = onCopyExportedImage
        self.onSaveExportedImage = onSaveExportedImage
        self.onExportFigmaBundle = onExportFigmaBundle
        self.onExportPureRef = onExportPureRef
        self.onOpenInPureRef = onOpenInPureRef
        self.onOpenFigmaPluginGuide = onOpenFigmaPluginGuide
        self.onSmartFocusNode = onSmartFocusNode
        self.onVisualMatchCropNode = onVisualMatchCropNode
        self.onCleanCropNode = onCleanCropNode
        self.onPinpointAnnotateNode = onPinpointAnnotateNode
    }
}

// MARK: - Dual-Mode Moodboard Studio Canvas

public struct MoodboardCanvasView: View {
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    public let document: MoodboardDocument
    public let assetsByID: [UUID: AssetRecord]
    public let loader: ThumbnailImageLoader
    public let swappingNodeID: UUID?
    public let canUndo: Bool
    public let canRedo: Bool
    public let isOverlayPresented: Bool
    public let showsSaveStatusBanner: Bool
    public let pasteAndMoveRequest: (id: UUID, pasteboardChangeCount: Int, mode: LocalImportMode)?
    public let insertedSelectionRequest: (id: UUID, nodeIDs: Set<UUID>)?
    public let heroNamespace: Namespace.ID
    public let callbacks: MoodboardCanvasCallbacks

    // Canvas viewport & tool state
    @State var viewportSize: CGSize = CGSize(width: 1080, height: 760)
    @State var activeTool: MoodboardTool = .select
    @State var selectedNodeIDs: Set<UUID> = []
    @State var selectedConnectorID: UUID?
    @State var isDropTargeted: Bool = false

    // Isolated @Observable camera, hover, and live-gesture models so 60-120Hz trackpad pan/zoom,
    // dragging, resizing, rotating, ink drawing, and marquee selection NEVER invalidate
    // MoodboardCanvasView.body or unrelated toolbars / node trees!
    @State var camera = FreeformCameraState()
    @State var hoverState = FreeformHoverState()
    @State var interaction = FreeformInteractionState()
    @State var liveDocRef = LiveMoodboardDocumentRef()
    @State var panStartCenter: CGPoint?
    @State var isSpaceKeyPanning: Bool = false

    // Screen-space note editing & context menu world anchor
    @State var editingNoteID: UUID?
    @State var isNewlyCreatedEditingNote: Bool = false
    @State var lastContextMenuWorldPoint: BoardPoint?
    @AppStorage("charkle.moodboard.showDotGrid") var showDotGrid: Bool = true

    // Connector style & inline contextual editor draft
    @State var connectorStyle: ConnectorStyle = .curved
    @State var connectorDashed: Bool = false
    @State var connectorLabelDraftInline: String = ""
    @FocusState var isConnectorLabelFocused: Bool

    // Freehand Ink Pen & Unified Export Popover options
    @State var inkColorHex: String = "#D95D48"
    @State var inkWidth: Double = 3.5
    @State var isExportPopoverPresented: Bool = false
    @State var exportFormat: MoodboardExportFormat = .png
    @State var exportScale: CGFloat = 2.0
    @State var exportBackground: MoodboardExportBackground = .matchAppearance
    @State var exportSelectionOnly: Bool = false
    @State var exportIncludeAnnotations: Bool = true
    @State var exportIncludePalette: Bool = true

    // Experimental TypeSafe Box sheets (semantic crop, visual-match crop & pinpoint annotation)
    @State var semanticCropTarget: (nodeID: UUID, assetID: UUID)?
    @State var semanticCropQuery: String = ""
    @State var visualMatchTarget: (nodeID: UUID, assetID: UUID)?
    @State var pinpointAnnotateTarget: (nodeID: UUID, assetID: UUID)?
    @State var pinpointTargetQuery: String = ""
    @State var pinpointNoteDraft: String = ""

    static let calmInkSwatches: [(name: String, hex: String)] = [
        ("陶红", "#D95D48"),
        ("墨炭", "#2C3038"),
        ("钴蓝", "#3D6A99"),
        ("青苔", "#4D7C5F"),
        ("赭黄", "#C7933B"),
        ("粉白", "#EFECE6")
    ]

    static let connectorColorSwatches: [(name: String, hex: String)] = [
        ("雾灰", "#5C6672"),
        ("墨炭", "#2C3038"),
        ("钴蓝", "#2A60E0"),
        ("苔绿", "#4D7C5F"),
        ("陶红", "#BA6B55"),
        ("赭黄", "#C7933B")
    ]

    public init(
        document: MoodboardDocument,
        assetsByID: [UUID: AssetRecord],
        loader: ThumbnailImageLoader,
        swappingNodeID: UUID?,
        canUndo: Bool,
        canRedo: Bool,
        isOverlayPresented: Bool = false,
        showsSaveStatusBanner: Bool = false,
        pasteAndMoveRequest: (id: UUID, pasteboardChangeCount: Int, mode: LocalImportMode)? = nil,
        insertedSelectionRequest: (id: UUID, nodeIDs: Set<UUID>)? = nil,
        heroNamespace: Namespace.ID,
        callbacks: MoodboardCanvasCallbacks
    ) {
        self.document = document
        self.assetsByID = assetsByID
        self.loader = loader
        self.swappingNodeID = swappingNodeID
        self.canUndo = canUndo
        self.canRedo = canRedo
        self.isOverlayPresented = isOverlayPresented
        self.showsSaveStatusBanner = showsSaveStatusBanner
        self.pasteAndMoveRequest = pasteAndMoveRequest
        self.insertedSelectionRequest = insertedSelectionRequest
        self.heroNamespace = heroNamespace
        self.callbacks = callbacks
    }

    var showTopPaletteStrip: Bool {
        switch document.mode {
        case .autoEditorial(let cfg): cfg.showPaletteStrip
        case .freeform: true
        }
    }

    var activeHUDToolOptions: MoodboardHUDToolOptions? {
        switch activeTool {
        case .pen: return .pen
        case .connector: return selectedConnectorID == nil ? .connector : nil
        default: return nil
        }
    }

    var activeHUDSelectionKind: MoodboardHUDSelectionKind? {
        guard editingNoteID == nil else { return nil }
        if selectedConnectorID != nil && (activeTool == .select || activeTool == .connector) {
            return .connector
        }
        guard activeTool == .select, !selectedNodeIDs.isEmpty else { return nil }
        if selectedNodeIDs.count >= 2 { return .multi }
        guard let onlyID = selectedNodeIDs.first,
              let node = document.nodes.first(where: { $0.id == onlyID }) else { return nil }
        switch node.kind {
        case .assetRef: return .image
        case .note: return .note
        case .groupFrame: return .group
        case .paletteStrip: return .palette
        }
    }

    var hudLayout: MoodboardHUDLayout {
        MoodboardHUDLayout.solve(MoodboardHUDInput(
            viewportWidth: viewportSize.width,
            showsUnsavedBanner: showsSaveStatusBanner,
            toolOptions: activeHUDToolOptions,
            selection: activeHUDSelectionKind,
            paletteCount: showTopPaletteStrip ? document.extractedPalette.count : 0
        ))
    }

    public var body: some View {
        buildCanvasRoot()
    }

    func buildCanvasRoot() -> some View {
        liveDocRef.update(document)
        let layout = hudLayout
        // Use an infinitely flexible Color.clear base so fixed-size inner canvas stages
        // can NEVER inflate the root HStack height or clip the bottom of the app window.
        return Color.clear
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .onGeometryChange(for: CGSize.self) { proxy in
                CGSize(width: floor(max(1, proxy.size.width)), height: floor(max(1, proxy.size.height)))
            } action: { _, newSize in
                if newSize.width > 40, newSize.height > 40,
                   (abs(newSize.width - viewportSize.width) >= 1 || abs(newSize.height - viewportSize.height) >= 1) {
                    viewportSize = newSize
                }
            }
            .overlay {
                ZStack {
                    CanvasSurface.ground(for: colorScheme)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            clearCanvasSelection()
                        }

                    freeformInfiniteStage
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .contentShape(Rectangle())
                        .onHover { hovering in
                            if !hovering {
                                hoverState.clearAll()
                            }
                        }
                        .allowsHitTesting(!isAnyLocalModalPresented)

                    if document.nodes.isEmpty && document.inkStrokes.isEmpty {
                        emptyBoardPlaceholder
                    }

                    // Screen-space unscaled, unrotated Note Editor Overlay (crisp at 300%+ zoom, IME anchored)
                    if let editID = editingNoteID,
                       let editingNode = document.nodes.first(where: { $0.id == editID }),
                       case .note(let noteTitle, let noteText, let noteStyle, let noteFontSize) = editingNode.kind {
                        NoteEditOverlay(
                            boardID: document.id,
                            node: editingNode,
                            initialTitle: noteTitle ?? "",
                            initialText: noteText,
                            style: noteStyle,
                            fontSize: noteFontSize,
                            isNewlyCreated: isNewlyCreatedEditingNote,
                            camera: camera,
                            viewportSize: viewportSize,
                            onCommitDraft: { nextTitle, nextText, nextStyle, nextFont, _ in
                                updateNote(
                                    boardID: document.id,
                                    nodeID: editingNode.id,
                                    title: nextTitle,
                                    text: nextText,
                                    style: nextStyle,
                                    fontSize: nextFont
                                )
                            },
                            onFinishEditing: { finalTitle, finalText, deleteIfEmpty in
                                finishNoteEditing(
                                    nodeID: editingNode.id,
                                    finalTitle: finalTitle,
                                    finalText: finalText,
                                    style: noteStyle,
                                    fontSize: noteFontSize,
                                    deleteIfEmpty: deleteIfEmpty
                                )
                            }
                        )
                        .id(editingNode.id)
                    }

                    // Top floating Board Palette Strip (width-negotiated via MoodboardHUDLayout, aligned at 10pt)
                    VStack {
                        if layout.visiblePaletteCount > 0 {
                            BoardPaletteHeaderStrip(
                                colors: document.extractedPalette,
                                maxVisibleCount: layout.visiblePaletteCount,
                                onCopyHex: callbacks.onCopyColorHex,
                                onSearchColor: callbacks.onSearchByColorHex
                            )
                            .padding(.top, 10)
                            .padding(.leading, MoodboardHUDMetrics.horizontalMargin)
                            .padding(.trailing, layout.topTrailingClearance)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                        }
                        Spacer(minLength: 0)
                    }

                    // Unified Width-Negotiated Bottom HUD (Contextual Bar / Tool Options + Tool Dock + Zoom Controls)
                    VStack(spacing: MoodboardHUDMetrics.interSlotGap) {
                        Spacer(minLength: 0)

                        if layout.showsSelectionBar {
                            FreeformHUDInteractionHider(interaction: interaction, hoverState: hoverState) {
                                contextualSelectionHUD(compactConnectorBar: layout.showsCompactConnectorBar)
                            }
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .opacity
                                        .combined(with: .scale(scale: 0.96, anchor: .bottom))
                                        .combined(with: .offset(y: 4))
                            )
                        } else if layout.showsFloatingToolOptionsBar {
                            floatingContextualToolOptionsBar
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
                        }

                        adaptiveBottomDockAndZoomRow(layout: layout)
                    }
                    .padding(.horizontal, MoodboardHUDMetrics.horizontalMargin)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .animation(CanvasMotion.accessible(CanvasMotion.settleStrong, reduced: reduceMotion), value: activeHUDSelectionKind)
                    .animation(CanvasMotion.accessible(CanvasMotion.settleStrong, reduced: reduceMotion), value: activeTool)

                    // External drop highlight border
                    CanvasDropRingOverlay(isTargeted: isDropTargeted, padding: 10, fillOpacity: 0.04)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .contentShape(Rectangle())
            }
            .onAppear {
                liveDocRef.update(document)
                hoverState.setSuspended(isAnyLocalModalPresented)
                syncCameraFromDocument()
                ensureFreeformModeIfLegacy()
                prefetchBoardThumbnails()
            }
            .onDisappear {
                if let oldConnID = selectedConnectorID {
                    commitConnectorInlineLabel(for: oldConnID, clearFocus: false)
                }
                callbacks.onSelectionChanged([])
            }
            .onChange(of: isAnyLocalModalPresented) { _, suspended in
                hoverState.setSuspended(suspended)
            }
            .onChange(of: document.id) { _, _ in
                liveDocRef.update(document)
                selectedNodeIDs.removeAll()
                selectedConnectorID = nil
                editingNoteID = nil
                isNewlyCreatedEditingNote = false
                isExportPopoverPresented = false
                lastContextMenuWorldPoint = nil
                connectorLabelDraftInline = ""
                activeTool = .select
                interaction.resetAll()
                syncCameraFromDocument()
                ensureFreeformModeIfLegacy()
                prefetchBoardThumbnails()
            }
            .onChange(of: selectedConnectorID) { oldID, nextID in
                if let oldID, oldID != nextID {
                    commitConnectorInlineLabel(for: oldID, clearFocus: false)
                }
                if let nextID, let conn = document.connectors.first(where: { $0.id == nextID }) {
                    connectorLabelDraftInline = conn.label ?? ""
                } else {
                    connectorLabelDraftInline = ""
                }
            }
            .onChange(of: isConnectorLabelFocused) { wasFocused, nowFocused in
                if wasFocused && !nowFocused, let connID = selectedConnectorID {
                    commitConnectorInlineLabel(for: connID, clearFocus: false)
                }
            }
            .onChange(of: activeTool) { _, nextTool in
                if interaction.isActivelyInteracting {
                    interaction.resetAll()
                }
                if nextTool != .select, editingNoteID != nil {
                    NotificationCenter.default.post(name: MoodboardCanvasNotifications.willCheckUnsavedChanges, object: nil)
                    editingNoteID = nil
                    isNewlyCreatedEditingNote = false
                    NSApp.keyWindow?.makeFirstResponder(nil)
                }
            }
            .onChange(of: isSpaceKeyPanning) { _, active in
                if active && interaction.isActivelyInteracting {
                    interaction.resetAll()
                }
            }
            .onChange(of: document.mode.isAutoEditorial) { _, isAuto in
                if isAuto {
                    ensureFreeformModeIfLegacy()
                }
            }
            .onDrop(of: [CharkleDragIdentifiers.internalDragUTType, .fileURL, .url, .image, .plainText], isTargeted: $isDropTargeted) { providers, location in
                handleCanvasDrop(providers: providers, screenLocation: location)
            }
            .onChange(of: selectedNodeIDs) { _, ids in
                callbacks.onSelectionChanged(ids)
            }
            .onChange(of: insertedSelectionRequest?.id) {
                guard let req = insertedSelectionRequest, !req.nodeIDs.isEmpty else { return }
                let valid = req.nodeIDs.filter { id in document.nodes.contains { $0.id == id } }
                if !valid.isEmpty {
                    selectedNodeIDs = valid
                    selectedConnectorID = nil
                }
            }
            .onChange(of: pasteAndMoveRequest?.id) {
                guard let pasteAndMoveRequest, pasteAndMoveRequest.pasteboardChangeCount == NSPasteboard.general.changeCount,
                      !isAnyLocalModalPresented, !isEditingTextInWindow else { return }
                pasteIntoBoard(at: defaultPasteLocation(), importMode: pasteAndMoveRequest.mode)
            }
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.escape) {
                guard !isAnyLocalModalPresented, !isEditingTextInWindow else { return .ignored }
                return handleEscapeKey() ? .handled : .ignored
            }
            .onKeyPress(.delete) {
                guard !isAnyLocalModalPresented, !isEditingTextInWindow else { return .ignored }
                deleteCurrentSelection()
                return .handled
            }
            .onKeyPress(.deleteForward) {
                guard !isAnyLocalModalPresented, !isEditingTextInWindow else { return .ignored }
                deleteCurrentSelection()
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "acxvdglhper[]+-=012ACXVDGLHPER")) { press in
                guard !isAnyLocalModalPresented, !isEditingTextInWindow else { return .ignored }
                let lower = press.characters.lowercased()
                let mods = press.modifiers.intersection([.command, .option, .control, .shift])
                if mods == [.command] {
                    switch lower {
                    case "a":
                        selectedNodeIDs = Set(document.nodes.map(\.id))
                        selectedConnectorID = nil
                        return .handled
                    case "c":
                        return copySelectedNodes() ? .handled : .ignored
                    case "x":
                        guard !selectedNodeIDs.isEmpty else { return .ignored }
                        cutBoardNodes(selectedNodeIDs)
                        return .handled
                    case "v":
                        pasteIntoBoard(at: defaultPasteLocation(), importMode: nil)
                        return .handled
                    case "d":
                        return duplicateSelection() ? .handled : .ignored
                    case "g":
                        return groupSelection() ? .handled : .ignored
                    case "l":
                        return toggleLockSelection() ? .handled : .ignored
                    case "]":
                        return moveSelectionLayer(.forward) ? .handled : .ignored
                    case "[":
                        return moveSelectionLayer(.backward) ? .handled : .ignored
                    case "=", "+":
                        applyZoom(factor: 1.25, anchorScreenPoint: CGPoint(x: viewportSize.width * 0.5, y: viewportSize.height * 0.5))
                        persistCameraViewport()
                        return .handled
                    case "-":
                        applyZoom(factor: 0.80, anchorScreenPoint: CGPoint(x: viewportSize.width * 0.5, y: viewportSize.height * 0.5))
                        persistCameraViewport()
                        return .handled
                    case "0":
                        setZoomPreset(1.0)
                        return .handled
                    default:
                        return .ignored
                    }
                }
                if mods == [.shift] {
                    if lower == "1" {
                        fitBoardToScreen()
                        return .handled
                    }
                    if lower == "2" {
                        fitSelectionToScreen()
                        return .handled
                    }
                }
                if mods == [.command, .shift], lower == "g" {
                    return ungroupSelection() ? .handled : .ignored
                }
                if mods == [.command, .option] {
                    if lower == "]" { return moveSelectionLayer(.front) ? .handled : .ignored }
                    if lower == "[" { return moveSelectionLayer(.back) ? .handled : .ignored }
                }
                // Transform shortcuts work whenever unlocked nodes are selected
                if !selectedUnlockedNodes.isEmpty {
                    if lower == "r" && mods.isEmpty {
                        rotateSelectedNodes(by: 90)
                        return .handled
                    }
                    if lower == "r" && mods == [.shift] {
                        rotateSelectedNodes(by: -90)
                        return .handled
                    }
                    if lower == "h" && mods == [.shift] {
                        flipSelectedNodes(horizontal: true)
                        return .handled
                    }
                    if lower == "v" && mods == [.shift] {
                        flipSelectedNodes(horizontal: false)
                        return .handled
                    }
                }
                guard mods.isEmpty else { return .ignored }
                switch lower {
                case "v": activeTool = .select; return .handled
                case "h": activeTool = .pan; return .handled
                case "c": activeTool = .connector; return .handled
                case "p": activeTool = .pen; return .handled
                case "e": activeTool = .eraser; return .handled
                default: return .ignored
                }
            }
        .sheet(isPresented: Binding(
            get: { semanticCropTarget != nil },
            set: { if !$0 { semanticCropTarget = nil } }
        )) {
            semanticCropSheet
        }
        .sheet(isPresented: Binding(
            get: { visualMatchTarget != nil },
            set: { if !$0 { visualMatchTarget = nil } }
        )) {
            visualMatchPickerSheet
        }
        .sheet(isPresented: Binding(
            get: { pinpointAnnotateTarget != nil },
            set: { if !$0 { pinpointAnnotateTarget = nil } }
        )) {
            pinpointAnnotateSheet
        }
    }

    // MARK: - Freeform Infinite Canvas Mode (GPU-Transformed 120fps Stage)

    var isAnyLocalModalPresented: Bool {
        isOverlayPresented
            || isExportPopoverPresented
            || semanticCropTarget != nil
            || visualMatchTarget != nil
            || pinpointAnnotateTarget != nil
    }

    var freeformInfiniteStage: some View {
        let sortedNodes = document.nodes.sorted { lhs, rhs in
            let lGroup = if case .groupFrame = lhs.kind { true } else { false }
            let rGroup = if case .groupFrame = rhs.kind { true } else { false }
            if lGroup != rGroup { return lGroup }
            if lhs.zIndex != rhs.zIndex { return lhs.zIndex < rhs.zIndex }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let nodesByID = Dictionary(uniqueKeysWithValues: document.nodes.map { ($0.id, $0) })
        let groupChildCounts = computeGroupChildCounts(nodes: sortedNodes)
        let allowNodeHitTesting = !isAnyLocalModalPresented && activeTool != .pen && activeTool != .eraser && activeTool != .pan && !isSpaceKeyPanning
        let selectedNodesList = sortedNodes.filter { selectedNodeIDs.contains($0.id) }

        return ZStack {
            // 1. Phase-locked architectural dot grid (respects dot-grid toggle & fades quietly at overview zoom)
            FreeformDotGridLayer(camera: camera, viewportSize: viewportSize, isVisible: showDotGrid)

            // 2. Native macOS trackpad scroll-pan, Option/Cmd zoom, Middle-mouse drag pan, Hold-Space pan & focus-safe shortcuts
            FreeformInputBridge(
                isSuspended: isAnyLocalModalPresented,
                activeTool: activeTool,
                onPanDelta: { dx, dy in
                    hoverState.markPanningActivity()
                    camera.panBy(screenDX: dx, screenDY: dy)
                },
                onPanEnded: {
                    persistCameraViewport()
                },
                onZoomDelta: { factor, cursorInView in
                    hoverState.markPanningActivity()
                    camera.applyZoom(factor: factor, anchorScreenPoint: cursorInView, viewportSize: viewportSize)
                },
                onSpacePanStateChanged: { active in
                    isSpaceKeyPanning = active
                },
                onSpaceQuickTap: {
                    _ = openQuickLookForSelectedNode()
                },
                onRightClickAt: { screenPt in
                    lastContextMenuWorldPoint = BoardPoint(screenToWorld(screenPt))
                },
                onKeyCommand: { event in
                    handleWindowKeyCommand(event)
                }
            )
            .allowsHitTesting(false)

            // 3. Interactive background canvas surface: click empty area to deselect/select connector, or drag for pan/marquee/pen/eraser
            Color.clear
                .contentShape(Rectangle())
                .gesture(canvasBackgroundGesture)
                .contextMenu {
                    // Evaluate `camera.center` ONLY inside button actions so `body` NEVER subscribes to 120Hz camera ticks!
                    Button {
                        let spawnPoint = lastContextMenuWorldPoint ?? BoardPoint(camera.center)
                        pasteIntoBoard(at: spawnPoint, importMode: nil)
                    } label: {
                        Label("粘贴到此位置", systemImage: "doc.on.clipboard")
                    }
                    Divider()
                    Button {
                        let spawnPoint = lastContextMenuWorldPoint ?? BoardPoint(camera.center)
                        addNoteNode(at: spawnPoint)
                    } label: {
                        Label("新建便签", systemImage: "note.text.badge.plus")
                    }
                    Button {
                        let spawnPoint = lastContextMenuWorldPoint ?? BoardPoint(camera.center)
                        addGroupFrameNode(at: spawnPoint)
                    } label: {
                        Label("新建分组框", systemImage: "rectangle.dashed")
                    }
                    Button {
                        let spawnPoint = lastContextMenuWorldPoint ?? BoardPoint(camera.center)
                        addPaletteStripNode(at: spawnPoint)
                    } label: {
                        Label("新建色卡条", systemImage: "paintpalette")
                    }
                    Divider()
                    Button {
                        fitBoardToScreen()
                    } label: {
                        Label("适合全部内容", systemImage: "arrow.up.left.and.down.right.magnifyingglass")
                    }
                    Button {
                        selectedNodeIDs = Set(document.nodes.map(\.id))
                        selectedConnectorID = nil
                    } label: {
                        Label("全选画布元素", systemImage: "selection.pin.in.out")
                    }
                    .disabled(document.nodes.isEmpty)
                }

            // 4. Single GPU-transformed world layer: panning/zooming updates ONLY one scaleEffect+offset transform
            //    without re-evaluating FreeformWorldNodesLayer or diffing any BoardAssetNodeView / BoardNoteNodeView!
            FreeformCameraViewport(camera: camera, viewportSize: viewportSize) {
                FreeformWorldNodesLayer(
                    camera: camera,
                    interaction: interaction,
                    viewportSize: viewportSize,
                    sortedNodes: sortedNodes,
                    selectedNodeIDs: selectedNodeIDs,
                    allowNodeHitTesting: allowNodeHitTesting,
                    onHoverChanged: { nodeID, hovering in
                        guard !isAnyLocalModalPresented else {
                            hoverState.clearAll()
                            return
                        }
                        hoverState.setNodeHovered(nodeID, hovering: hovering)
                    },
                    nodeBuilder: { node in
                        renderNodeBody(node: node, isAutoMode: false, groupChildCounts: groupChildCounts)
                            .simultaneousGesture(
                                TapGesture(count: 1).onEnded {
                                    if activeTool == .select && !isSpaceKeyPanning {
                                        // Release any lingering text field responder when selecting a canvas node
                                        NSApp.keyWindow?.makeFirstResponder(nil)
                                        if let editID = editingNoteID, editID != node.id {
                                            editingNoteID = nil
                                            isNewlyCreatedEditingNote = false
                                        }
                                        let mods = NSEvent.modifierFlags
                                        if mods.contains(.command) || mods.contains(.shift) {
                                            if selectedNodeIDs.contains(node.id) {
                                                selectedNodeIDs.remove(node.id)
                                            } else {
                                                selectedNodeIDs.insert(node.id)
                                            }
                                        } else {
                                            selectedNodeIDs = [node.id]
                                        }
                                        selectedConnectorID = nil
                                    }
                                }
                            )
                            .gesture(nodeDragGesture(for: node))
                    }
                )
            }

            // 5. Vector overlay (snap guides, connectors, ink strokes) — completely isolated from MoodboardCanvasView.body
            FreeformVectorOverlay(
                camera: camera,
                interaction: interaction,
                viewportSize: viewportSize,
                nodesByID: nodesByID,
                selectedNodeIDs: selectedNodeIDs,
                connectors: document.connectors,
                inkStrokes: document.inkStrokes,
                inkColorHex: inkColorHex,
                inkWidth: inkWidth,
                pendingConnectorStyle: connectorStyle,
                pendingConnectorDashed: connectorDashed,
                selectedConnectorID: selectedConnectorID
            )

            // 6. Screen-space constant-size resize / rotation / connector port handles
            //    (culled in connector mode; only observes camera when handles are visible)
            FreeformSelectionHandlesLayer(
                camera: camera,
                hoverState: hoverState,
                interaction: interaction,
                viewportSize: viewportSize,
                sortedNodes: sortedNodes,
                selectedNodeIDs: selectedNodeIDs,
                editingNoteID: editingNoteID,
                activeTool: activeTool,
                isSpaceKeyPanning: isSpaceKeyPanning
            ) { node, worldRect, screenCenter, screenW, screenH, currentRotation, isSelected, isHovered in
                let isActiveConnectorSource = (interaction.pendingConnectorSource?.nodeID == node.id)
                ZStack {
                    if (activeTool == .connector || isHovered || isSelected || isActiveConnectorSource) && activeTool != .pen && activeTool != .eraser && !isSpaceKeyPanning && editingNoteID != node.id {
                        connectorPortsOverlay(
                            node: node,
                            worldRect: worldRect,
                            width: screenW,
                            height: screenH,
                            currentRotation: currentRotation,
                            sortedNodes: sortedNodes
                        )
                    }
                    if isSelected && !node.isLocked && activeTool == .select && !isSpaceKeyPanning && editingNoteID != node.id {
                        resizeHandlesOverlay(node: node, width: screenW, height: screenH, currentRotation: currentRotation)
                        rotationHandleOverlay(node: node, screenCenter: screenCenter, height: screenH, currentRotation: currentRotation)
                    }
                }
            }

            // 6b. Multi-select unified bounding box & proportional similarity scaling handles
            if selectedNodesList.count >= 2 && activeTool == .select && !isSpaceKeyPanning && editingNoteID == nil {
                FreeformMultiSelectionBoxOverlay(
                    camera: camera,
                    interaction: interaction,
                    viewportSize: viewportSize,
                    selectedNodes: selectedNodesList,
                    selectedNodeIDs: selectedNodeIDs,
                    allNodes: document.nodes,
                    onCommitGroupScale: { factor, anchor in
                        commitGroupScale(factor: factor, anchor: anchor)
                    }
                )
            }

            // 7. Interactive connector midpoint labels (only instantiated when connectors exist)
            if !document.connectors.isEmpty {
                FreeformConnectorLabelsLayer(
                    camera: camera,
                    interaction: interaction,
                    viewportSize: viewportSize,
                    nodesByID: nodesByID,
                    selectedNodeIDs: selectedNodeIDs,
                    connectors: document.connectors,
                    selectedConnectorID: selectedConnectorID,
                    activeTool: activeTool,
                    onSelectConnector: { connector in
                        selectedConnectorID = connector.id
                        selectedNodeIDs.removeAll()
                        connectorLabelDraftInline = connector.label ?? ""
                    }
                )
            }

            // 8. Isolated Freeform rubber-band marquee overlay + candidate outlines
            FreeformMarqueeOverlay(
                camera: camera,
                interaction: interaction,
                viewportSize: viewportSize,
                nodesByID: nodesByID
            )
        }
        .coordinateSpace(name: "charkle-freeform-stage")
        .clipped()
        .contentShape(Rectangle())
    }
}

/// Isolated 0ms visibility wrapper so hiding the contextual HUD during 120Hz drags/pans
/// never invalidates `MoodboardCanvasView.body`.
private struct FreeformHUDInteractionHider<Content: View>: View {
    let interaction: FreeformInteractionState
    let hoverState: FreeformHoverState
    @ViewBuilder let content: () -> Content

    var body: some View {
        let hide = interaction.isActivelyInteracting || hoverState.isActivelyPanning
        content()
            .opacity(hide ? 0 : 1)
            .allowsHitTesting(!hide)
    }
}
