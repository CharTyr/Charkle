import AppKit
import CharkleCore
import SwiftUI
import UniformTypeIdentifiers

extension MoodboardCanvasView {
    // MARK: - Shared Node Renderer

    @ViewBuilder
    func renderNodeBody(node: BoardNode, isAutoMode: Bool, groupChildCounts: [UUID: Int]) -> some View {
        let isSelected = selectedNodeIDs.contains(node.id)
        let lod = camera.lodTier
        let targetIDs = effectiveNodeIDs(including: node.id)
        switch node.kind {
        case .assetRef(let assetID, _, _, _):
            BoardAssetNodeView(
                node: node,
                asset: assetsByID[assetID],
                loader: loader,
                isSelected: isSelected,
                isSwapTarget: swappingNodeID == node.id,
                isHoverSuspended: isAnyLocalModalPresented,
                lodTier: lod,
                hoverState: hoverState,
                heroNamespace: heroNamespace,
                onTriggerSwap: { callbacks.onSelectSwapTarget(swappingNodeID == node.id ? nil : node.id) },
                onOpenQuickLook: {
                    if let asset = assetsByID[assetID] {
                        callbacks.onOpenQuickLook(asset)
                    }
                },
                onDoubleClick: {
                    guard activeTool == .select, !isSpaceKeyPanning,
                          let asset = assetsByID[assetID] else { return }
                    callbacks.onDoubleClickAsset(asset)
                },
                onRevealInLibrary: {
                    callbacks.onRevealInLibrary(assetID)
                },
                onRevealInFinder: {
                    callbacks.onRevealInFinder(assetID)
                },
                onOpenWithDefaultApp: {
                    callbacks.onOpenWithDefaultApp(effectiveAssetIDs(including: node.id, fallbackAssetID: assetID))
                },
                onCopy: {
                    _ = copySelectedNodes(ids: targetIDs)
                },
                onCut: {
                    cutBoardNodes(targetIDs)
                },
                onPaste: {
                    pasteIntoBoard(at: lastContextMenuWorldPoint ?? defaultPasteLocation(), importMode: nil)
                },
                onDuplicate: {
                    _ = duplicateSelection(ids: targetIDs)
                },
                onGroupSelection: {
                    _ = groupSelection(ids: targetIDs)
                },
                onMoveLayer: { move in
                    _ = moveSelectionLayer(move, ids: targetIDs)
                },
                onRotateBy: { delta in rotateNodes(targetIDs, by: delta) },
                onResetRotation: { resetRotation(for: targetIDs) },
                onFlipHorizontal: { flipNodes(targetIDs, horizontal: true) },
                onFlipVertical: { flipNodes(targetIDs, horizontal: false) },
                onSmartFocusSubject: {
                    callbacks.onSmartFocusNode(node.id, assetID, nil)
                },
                onSemanticCropPrompt: {
                    semanticCropQuery = ""
                    semanticCropTarget = (nodeID: node.id, assetID: assetID)
                },
                onVisualMatchCrop: {
                    visualMatchTarget = (nodeID: node.id, assetID: assetID)
                },
                onCleanContentCrop: {
                    callbacks.onCleanCropNode(node.id, assetID)
                },
                onPinpointAnnotate: {
                    pinpointTargetQuery = ""
                    pinpointNoteDraft = ""
                    pinpointAnnotateTarget = (nodeID: node.id, assetID: assetID)
                },
                onResetCrop: {
                    resetNodeCrop(nodeID: node.id)
                },
                onToggleLock: { toggleLock(nodeID: node.id) },
                onDelete: { removeNode(id: node.id) }
            )
        case .note(let title, let text, let style, let fontSize):
            let expectedBoardID = document.id
            BoardNoteNodeView(
                node: node,
                title: title,
                text: text,
                style: style,
                fontSize: fontSize,
                isSelected: isSelected,
                isBeingEdited: editingNoteID == node.id,
                isHoverSuspended: isAnyLocalModalPresented,
                lodTier: lod,
                hoverState: hoverState,
                onBeginEditing: {
                    selectedNodeIDs = [node.id]
                    selectedConnectorID = nil
                    editingNoteID = node.id
                    isNewlyCreatedEditingNote = false
                },
                onUpdateStyle: { newStyle, newFontSize in
                    updateNote(
                        boardID: expectedBoardID,
                        nodeID: node.id,
                        title: title,
                        text: text,
                        style: newStyle,
                        fontSize: newFontSize,
                        actionName: "更改便签样式"
                    )
                },
                onCopy: { _ = copySelectedNodes(ids: targetIDs) },
                onCut: { cutBoardNodes(targetIDs) },
                onDuplicate: { _ = duplicateSelection(ids: targetIDs) },
                onMoveLayer: { move in _ = moveSelectionLayer(move, ids: targetIDs) },
                onToggleLock: { toggleLock(nodeID: node.id) },
                onDelete: { removeNode(id: node.id) }
            )
        case .groupFrame(let title, let tint):
            let enclosedCount = groupChildCounts[node.id] ?? 0
            let expectedBoardID = document.id
            BoardGroupFrameView(
                title: title,
                tint: tint,
                itemCount: enclosedCount,
                isLocked: node.isLocked,
                isSelected: isSelected,
                isHoverSuspended: isAnyLocalModalPresented,
                lodTier: lod,
                hoverState: hoverState,
                onUpdate: { newTitle, newTint in
                    updateGroupFrame(boardID: expectedBoardID, nodeID: node.id, title: newTitle, tint: newTint)
                },
                onReflowInside: {
                    reflowGroupFrameNow(nodeID: node.id)
                },
                onCopy: { _ = copySelectedNodes(ids: targetIDs) },
                onDuplicate: { _ = duplicateSelection(ids: targetIDs) },
                onMoveLayer: { move in _ = moveSelectionLayer(move, ids: targetIDs) },
                onToggleLock: { toggleLock(nodeID: node.id) },
                onUngroup: { _ = ungroupSelection(ids: [node.id]) }
            )
        case .paletteStrip(let colors, let autoSync):
            BoardPaletteStripNodeView(
                nodeWidth: node.frame.width,
                colors: autoSync && !document.extractedPalette.isEmpty ? document.extractedPalette : colors,
                autoSync: autoSync,
                isLocked: node.isLocked,
                isSelected: isSelected,
                lodTier: lod,
                onCopyHex: callbacks.onCopyColorHex,
                onSearchColor: callbacks.onSearchByColorHex,
                onToggleAutoSync: { togglePaletteAutoSync(nodeID: node.id) },
                onCopy: { _ = copySelectedNodes(ids: targetIDs) },
                onDuplicate: { _ = duplicateSelection(ids: targetIDs) },
                onMoveLayer: { move in _ = moveSelectionLayer(move, ids: targetIDs) },
                onToggleLock: { toggleLock(nodeID: node.id) },
                onDelete: { removeNode(id: node.id) }
            )
        }
    }

    // MARK: - Floating Liquid Glass Bottom Tool Dock (Width-Negotiated via MoodboardHUDLayout)

    @ViewBuilder
    func adaptiveBottomDockAndZoomRow(layout: MoodboardHUDLayout) -> some View {
        let isCompactDock = layout.dockStyle == .compact
        let isCompactZoom = layout.zoomPillStyle == .compact
        let zoomPill = FreeformZoomControlsPill(
            camera: camera,
            reduceMotion: reduceMotion,
            compact: isCompactZoom,
            showDotGrid: showDotGrid,
            hasSelection: !selectedNodeIDs.isEmpty,
            onZoomStep: { factor in
                applyZoom(factor: factor, anchorScreenPoint: CGPoint(x: viewportSize.width * 0.5, y: viewportSize.height * 0.5))
                persistCameraViewport()
            },
            onSetZoomPreset: { preset in
                setZoomPreset(preset)
            },
            onFitBoard: {
                fitBoardToScreen()
            },
            onFitSelection: {
                fitSelectionToScreen()
            },
            onToggleDotGrid: {
                showDotGrid.toggle()
            }
        )

        CanvasGlassContainer(spacing: isCompactDock ? 6 : 10) {
            if layout.stackZoomAboveDock {
                VStack(spacing: MoodboardHUDMetrics.interSlotGap) {
                    HStack {
                        Spacer(minLength: 0)
                        zoomPill
                    }
                    let dockView = floatingToolDock(
                        compact: true,
                        showExportLabel: false,
                        includeInlineOptions: false
                    )
                    if layout.dockNeedsHorizontalScroll {
                        ScrollView(.horizontal, showsIndicators: false) {
                            dockView.padding(.horizontal, 2)
                        }
                        .frame(maxWidth: max(220, viewportSize.width - MoodboardHUDMetrics.horizontalMargin * 2))
                    } else {
                        dockView
                    }
                }
                .frame(maxWidth: .infinity)
            } else if layout.centerDockHorizontally {
                ZStack {
                    floatingToolDock(
                        compact: isCompactDock,
                        showExportLabel: layout.showsExportLabel,
                        includeInlineOptions: layout.inlineToolOptions
                    )
                    HStack {
                        Spacer(minLength: 0)
                        zoomPill
                    }
                }
                .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: MoodboardHUDMetrics.interSlotGap) {
                    Spacer(minLength: 0)
                    floatingToolDock(
                        compact: isCompactDock,
                        showExportLabel: layout.showsExportLabel,
                        includeInlineOptions: layout.inlineToolOptions
                    )
                    Spacer(minLength: MoodboardHUDMetrics.interSlotGap)
                    zoomPill
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    var floatingContextualToolOptionsBar: some View {
        HStack(spacing: 6) {
            if activeTool == .pen {
                penToolOptionsContent
            } else if activeTool == .connector {
                connectorToolOptionsContent
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .canvasLiquidGlass(in: Capsule(style: .continuous))
    }

    @ViewBuilder
    var penToolOptionsContent: some View {
        HStack(spacing: 3) {
            ForEach(Self.calmInkSwatches, id: \.hex) { swatch in
                Button {
                    inkColorHex = swatch.hex
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color(charkleHex: swatch.hex))
                            .frame(width: 12, height: 12)
                            .overlay(
                                Circle().strokeBorder(
                                    inkColorHex == swatch.hex ? Color.accentColor : Color.white.opacity(0.45),
                                    lineWidth: inkColorHex == swatch.hex ? 1.8 : CanvasSurface.hairlineWidth
                                )
                            )
                    }
                    .frame(width: 18, height: 18)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(swatch.name)
                .charkleTooltip(swatch.name, group: "moodboard-dock", edge: .top)
            }
            Picker("", selection: $inkWidth) {
                Text("细").tag(2.0)
                Text("中").tag(3.5)
                Text("粗").tag(6.5)
            }
            .pickerStyle(.segmented)
            .frame(width: 76)
        }
    }

    @ViewBuilder
    var connectorToolOptionsContent: some View {
        HStack(spacing: 6) {
            Picker("", selection: $connectorStyle) {
                Text("曲线").tag(ConnectorStyle.curved)
                Text("折线").tag(ConnectorStyle.elbow)
                Text("直线").tag(ConnectorStyle.straight)
            }
            .pickerStyle(.segmented)
            .frame(width: 114)

            Button {
                connectorDashed.toggle()
            } label: {
                Text("虚线")
                    .font(CanvasSurface.text(.caption, weight: .medium))
                    .foregroundStyle(connectorDashed ? Color.accentColor : .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        connectorDashed ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: CanvasSurface.Radius.sm, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .charkleTooltip("虚线", group: "moodboard-dock", edge: .top)
        }
    }

    func floatingToolDock(
        compact: Bool,
        showExportLabel: Bool,
        includeInlineOptions: Bool
    ) -> some View {
        let itemSpacing: CGFloat = compact ? 3 : 5
        let toolSide: CGFloat = compact ? 26 : 30
        let actionSide: CGFloat = compact ? 25 : 28
        let iconSize: CGFloat = compact ? 12 : 13
        let dockPadding: CGFloat = compact ? 6 : 8
        let dockRadius: CGFloat = compact ? CanvasSurface.Radius.popoverOuter : CanvasSurface.Radius.dockOuter
        let dockItemRadius = CanvasSurface.Radius.concentricInner(outer: dockRadius, padding: dockPadding)

        return HStack(spacing: itemSpacing) {
                // Freeform Tool Buttons
                ForEach(MoodboardTool.allCases, id: \.self) { tool in
                    let active = activeTool == tool
                    Button {
                        withAnimation(CanvasMotion.accessible(CanvasMotion.settleStrong, reduced: reduceMotion)) {
                            activeTool = tool
                        }
                    } label: {
                        Image(systemName: toolIcon(tool))
                            .font(.system(size: iconSize, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Color.accentColor : .primary.opacity(0.84))
                            .frame(width: toolSide, height: toolSide)
                            .background(
                                active ? Color.accentColor.opacity(0.14) : Color.clear,
                                in: RoundedRectangle(cornerRadius: dockItemRadius, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tool.label)
                    .charkleTooltip(tool.label, shortcut: tool.shortcutHint, group: "moodboard-dock", edge: .top)
                }

                // Contextual Ink Pen swatch & width controls (inline on wide displays)
                if includeInlineOptions && activeTool == .pen {
                    dockDivider
                    penToolOptionsContent
                }

                // Contextual Connector style toggle (inline on wide displays)
                if includeInlineOptions && activeTool == .connector {
                    dockDivider
                    connectorToolOptionsContent
                }

                dockDivider

                // Insert Nodes (Note / Group Frame / Palette Strip)
                dockIconButton(systemName: "note.text.badge.plus", help: "新建便签", side: actionSide, iconSize: iconSize, cornerRadius: dockItemRadius) {
                    addNoteNode()
                }
                dockIconButton(systemName: "rectangle.dashed", help: "新建分组框", side: actionSide, iconSize: iconSize, cornerRadius: dockItemRadius) {
                    addGroupFrameNode()
                }
                dockIconButton(systemName: "paintpalette", help: "新建色卡条", side: actionSide, iconSize: iconSize, cornerRadius: dockItemRadius) {
                    addPaletteStripNode()
                }

                dockIconButton(systemName: "sparkles.rectangle.stack", help: "整理排版", side: actionSide, iconSize: iconSize, cornerRadius: dockItemRadius) {
                    tidyFreeformNodes()
                }

                dockDivider

                // Undo / Redo
                dockIconButton(systemName: "arrow.uturn.backward", help: "撤销", shortcut: "⌘Z", disabled: !canUndo, side: actionSide, iconSize: iconSize, cornerRadius: dockItemRadius) {
                    callbacks.onUndo()
                }
                dockIconButton(systemName: "arrow.uturn.forward", help: "重做", shortcut: "⇧⌘Z", disabled: !canRedo, side: actionSide, iconSize: iconSize, cornerRadius: dockItemRadius) {
                    callbacks.onRedo()
                }

                dockDivider

                // Unified Export Popover (PNG / JPG / PDF / Figma / PureRef)
                Button {
                    if selectedNodeIDs.isEmpty {
                        exportSelectionOnly = false
                    }
                    isExportPopoverPresented.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                        if showExportLabel {
                            Text("导出")
                                .font(CanvasSurface.text(.caption, weight: .semibold))
                        }
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, showExportLabel ? 10 : 7)
                    .padding(.vertical, compact ? 5 : 6)
                    .background(
                        isExportPopoverPresented ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: dockItemRadius, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("导出情绪板")
                .charkleTooltip("导出与交付", group: "moodboard-dock", edge: .top)
                .popover(isPresented: $isExportPopoverPresented, arrowEdge: .top) {
                    canvasExportPopover
                }
            }
            .padding(dockPadding)
            .canvasLiquidGlass(in: RoundedRectangle(cornerRadius: dockRadius, style: .continuous))
    }

    var canvasExportPopover: some View {
        let hasSelection = !selectedNodeIDs.isEmpty
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("导出情绪板")
                    .font(CanvasSurface.text(.body, weight: .semibold))
                Spacer()
                Text(exportFormat == .pdf ? "矢量排版" : "\(Int(exportScale))× 清晰度")
                    .font(CanvasSurface.text(.caption, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("格式")
                        .font(CanvasSurface.text(.caption))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $exportFormat) {
                        ForEach(MoodboardExportFormat.allCases, id: \.self) { fmt in
                            Text(fmt.displayName).tag(fmt)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 176)
                }

                if exportFormat != .pdf {
                    HStack {
                        Text("清晰度")
                            .font(CanvasSurface.text(.caption))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $exportScale) {
                            Text("1×").tag(CGFloat(1.0))
                            Text("2×").tag(CGFloat(2.0))
                            Text("3×").tag(CGFloat(3.0))
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 176)
                    }
                }

                HStack {
                    Text("背景")
                        .font(CanvasSurface.text(.caption))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $exportBackground) {
                        Text("跟随外观").tag(MoodboardExportBackground.matchAppearance)
                        Text("浅色").tag(MoodboardExportBackground.light)
                        Text("深色").tag(MoodboardExportBackground.dark)
                        if exportFormat == .png {
                            Text("透明").tag(MoodboardExportBackground.transparent)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(width: 120, alignment: .trailing)
                }
                .onChange(of: exportFormat) { _, nextFormat in
                    if nextFormat != .png && exportBackground == .transparent {
                        exportBackground = .matchAppearance
                    }
                }

                if hasSelection {
                    Toggle("仅导出所选元素（\(selectedNodeIDs.count) 项）", isOn: $exportSelectionOnly)
                        .font(CanvasSurface.text(.caption))
                        .toggleStyle(.checkbox)
                }
                Toggle("包含批注与连线", isOn: $exportIncludeAnnotations)
                    .font(CanvasSurface.text(.caption))
                    .toggleStyle(.checkbox)
                Toggle("包含顶部色卡", isOn: $exportIncludePalette)
                    .font(CanvasSurface.text(.caption))
                    .toggleStyle(.checkbox)
            }

            HStack(spacing: 8) {
                Button {
                    let opts = currentExportOptions
                    isExportPopoverPresented = false
                    callbacks.onCopyExportedImage(opts)
                } label: {
                    Label("复制图像", systemImage: "doc.on.clipboard")
                        .font(CanvasSurface.text(.caption, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: CanvasSurface.Radius.chip, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    let opts = currentExportOptions
                    let fmt = exportFormat
                    isExportPopoverPresented = false
                    callbacks.onSaveExportedImage(fmt, opts)
                } label: {
                    Label("保存 \(exportFormat.displayName)…", systemImage: "arrow.down.doc")
                        .font(CanvasSurface.text(.caption, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: CanvasSurface.Radius.chip, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text("跨软件交付")
                    .font(CanvasSurface.text(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 2)

                exportBridgeRow(title: "导出到 Figma / FigJam…", icon: "square.stack.3d.up") {
                    let opts = currentExportOptions
                    isExportPopoverPresented = false
                    callbacks.onExportFigmaBundle(opts)
                }
                exportBridgeRow(title: "在 PureRef 中打开", icon: "arrow.up.forward.app") {
                    isExportPopoverPresented = false
                    callbacks.onOpenInPureRef()
                }
                exportBridgeRow(title: "导出为 .pur 场景…", icon: "square.grid.2x2") {
                    isExportPopoverPresented = false
                    callbacks.onExportPureRef()
                }
                exportBridgeRow(title: "Figma 插件指南…", icon: "puzzlepiece.extension") {
                    isExportPopoverPresented = false
                    callbacks.onOpenFigmaPluginGuide()
                }
            }
        }
        .padding(14)
        .frame(width: 276)
    }

    private func exportBridgeRow(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(title)
                    .font(CanvasSurface.text(.caption, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    func dockIconButton(
        systemName: String,
        help: String,
        shortcut: String? = nil,
        disabled: Bool = false,
        side: CGFloat = 28,
        iconSize: CGFloat = 13,
        cornerRadius: CGFloat = CanvasSurface.Radius.popoverInner,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.4) : Color.primary.opacity(0.84))
                .frame(width: side, height: side)
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(help)
        .charkleTooltip(help, shortcut: shortcut, group: "moodboard-dock", edge: .top)
    }

    var dockDivider: some View {
        Rectangle()
            .fill(CanvasSurface.hairline(for: colorScheme))
            .frame(width: CanvasSurface.hairlineWidth, height: 18)
    }

    /// Quiet studio Miniature UI Vignette empty state (`DESIGN.md §5.2`) — calm paper silhouette + quick start actions.
    var emptyBoardPlaceholder: some View {
        let cardFill = CanvasSurface.elevated(for: colorScheme)
        let cardStroke = CanvasSurface.hairline(for: colorScheme)
        let toneA = colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06)
        let toneB = colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.035)

        return VStack(spacing: 16) {
            ZStack {
                // Layered miniature studio table composition (160×120)
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(cardFill)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(cardStroke, lineWidth: CanvasSurface.hairlineWidth))
                    .frame(width: 74, height: 88)
                    .overlay(
                        VStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(toneA)
                                .frame(height: 54)
                            HStack(spacing: 4) {
                                Circle().fill(Color.accentColor.opacity(0.55)).frame(width: 7, height: 7)
                                Capsule().fill(toneA).frame(height: 5)
                            }
                        }
                        .padding(7)
                    )
                    .rotationEffect(.degrees(-5))
                    .offset(x: -36, y: 4)
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.06), radius: 6, y: 3)

                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(cardFill)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(cardStroke, lineWidth: CanvasSurface.hairlineWidth))
                    .frame(width: 82, height: 64)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(toneB)
                            .padding(7)
                    )
                    .rotationEffect(.degrees(4))
                    .offset(x: 34, y: -14)
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.06), radius: 6, y: 3)

                // Warm note swatch chip
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(NoteStylePalette.colors(for: .warm).background.opacity(colorScheme == .dark ? 0.88 : 1.0))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(NoteStylePalette.colors(for: .warm).border, lineWidth: CanvasSurface.hairlineWidth))
                    .frame(width: 58, height: 42)
                    .overlay(
                        VStack(alignment: .leading, spacing: 4) {
                            Capsule().fill(Color(charkleHex: "#392F22").opacity(0.32)).frame(width: 28, height: 3)
                            Capsule().fill(Color(charkleHex: "#392F22").opacity(0.18)).frame(width: 38, height: 3)
                            Capsule().fill(Color(charkleHex: "#392F22").opacity(0.14)).frame(width: 22, height: 3)
                        }
                        .padding(8),
                        alignment: .topLeading
                    )
                    .rotationEffect(.degrees(2))
                    .offset(x: 24, y: 32)
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.24 : 0.07), radius: 5, y: 2)
            }
            .frame(width: 160, height: 120)
            .allowsHitTesting(false)

            VStack(spacing: 5) {
                Text("拖入几张触动你的画面，或按 ⌘V 直接粘贴")
                    .font(CanvasSurface.text(.body, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.76))
                Text("支持从素材库拖放、粘贴截图，或先写下一张灵感便签")
                    .font(CanvasSurface.text(.caption))
                    .foregroundStyle(.secondary.opacity(0.85))
            }
            .multilineTextAlignment(.center)
            .allowsHitTesting(false)

            HStack(spacing: 8) {
                Button {
                    pasteIntoBoard(at: BoardPoint(camera.center), importMode: nil)
                } label: {
                    Label("粘贴剪贴板", systemImage: "doc.on.clipboard")
                        .font(CanvasSurface.text(.caption, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.86))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(cardFill, in: Capsule(style: .continuous))
                        .overlay(Capsule(style: .continuous).strokeBorder(cardStroke, lineWidth: CanvasSurface.hairlineWidth))
                }
                .buttonStyle(.plain)

                Button {
                    addNoteNode(at: BoardPoint(camera.center))
                } label: {
                    Label("新建便签", systemImage: "note.text.badge.plus")
                        .font(CanvasSurface.text(.caption, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.86))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(cardFill, in: Capsule(style: .continuous))
                        .overlay(Capsule(style: .continuous).strokeBorder(cardStroke, lineWidth: CanvasSurface.hairlineWidth))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(24)
        .fixedSize()
    }
}
