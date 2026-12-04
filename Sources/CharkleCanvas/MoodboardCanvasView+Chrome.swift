import AppKit
import CharkleCore
import SwiftUI
import UniformTypeIdentifiers

extension MoodboardCanvasView {
    // MARK: - Shared Node Renderer

    @ViewBuilder
    func renderNodeBody(node: BoardNode, isAutoMode: Bool, groupChildCounts: [UUID: Int]) -> some View {
        let isSelected = selectedNodeIDs.contains(node.id)
        switch node.kind {
        case .assetRef(let assetID, _, _, _):
            BoardAssetNodeView(
                node: node,
                asset: assetsByID[assetID],
                loader: loader,
                isSelected: isSelected,
                isSwapTarget: swappingNodeID == node.id,
                isAutoEditorial: isAutoMode,
                isHoverSuspended: isAnyLocalModalPresented,
                heroNamespace: heroNamespace,
                onToggleHero: { toggleHeroWeight(nodeID: node.id) },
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
                    callbacks.onCopyAssets(effectiveAssetIDs(including: node.id, fallbackAssetID: assetID))
                },
                onCut: {
                    cutBoardNodes(effectiveNodeIDs(including: node.id))
                },
                onPaste: {
                    callbacks.onPasteIntoBoard(defaultPasteLocation(), nil)
                },
                onRotateBy: { delta in rotateNodes([node.id], by: delta) },
                onResetRotation: { resetRotation(for: [node.id]) },
                onFlipHorizontal: { flipNodes([node.id], horizontal: true) },
                onFlipVertical: { flipNodes([node.id], horizontal: false) },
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
                isHoverSuspended: isAnyLocalModalPresented,
                onUpdate: { newTitle, newText, newStyle, newFontSize in
                    updateNote(boardID: expectedBoardID, nodeID: node.id, title: newTitle, text: newText, style: newStyle, fontSize: newFontSize)
                },
                onDelete: { removeNode(id: node.id) }
            )
        case .groupFrame(let title, let tint):
            let enclosedCount = groupChildCounts[node.id] ?? 0
            let expectedBoardID = document.id
            BoardGroupFrameView(
                title: title,
                tint: tint,
                itemCount: enclosedCount,
                isSelected: isSelected,
                isHoverSuspended: isAnyLocalModalPresented,
                onUpdate: { newTitle, newTint in
                    updateGroupFrame(boardID: expectedBoardID, nodeID: node.id, title: newTitle, tint: newTint)
                },
                onReflowInside: {
                    reflowGroupFrameNow(nodeID: node.id)
                },
                onDelete: { removeNode(id: node.id) }
            )
        case .paletteStrip(let colors, let autoSync):
            BoardPaletteStripNodeView(
                colors: autoSync && !document.extractedPalette.isEmpty ? document.extractedPalette : colors,
                autoSync: autoSync,
                isSelected: isSelected,
                onCopyHex: callbacks.onCopyColorHex,
                onSearchColor: callbacks.onSearchByColorHex,
                onToggleAutoSync: { togglePaletteAutoSync(nodeID: node.id) },
                onDelete: { removeNode(id: node.id) }
            )
        }
    }

    // MARK: - Floating Liquid Glass Bottom Tool Dock (Responsive Adaptive Tiers)

    var dockLayoutTier: MoodboardDockLayoutTier {
        MoodboardDockLayoutTier.resolve(forWidth: viewportSize.width)
    }

    var shouldInlineToolOptions: Bool {
        dockLayoutTier == .wide && viewportSize.width >= 960
    }

    @ViewBuilder
    var adaptiveBottomDockAndZoomRow: some View {
        let tier = dockLayoutTier
        let zoomPill = FreeformZoomControlsPill(
            camera: camera,
            reduceMotion: reduceMotion,
            compact: tier != .wide,
            onZoomStep: { factor in
                applyZoom(factor: factor, anchorScreenPoint: CGPoint(x: viewportSize.width * 0.5, y: viewportSize.height * 0.5))
                persistCameraViewport()
            },
            onResetZoom: {
                withAnimation(CanvasMotion.accessible(CanvasMotion.uiSpring, reduced: reduceMotion)) {
                    camera.setZoom(1.0)
                }
                persistCameraViewport()
            },
            onFitBoard: {
                fitBoardToScreen()
            }
        )

        switch tier {
        case .wide:
            ZStack {
                floatingToolDock(
                    compact: false,
                    showExportLabel: true,
                    includeInlineOptions: shouldInlineToolOptions
                )
                HStack {
                    Spacer(minLength: 0)
                    zoomPill
                }
            }
            .frame(maxWidth: .infinity)

        case .medium:
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                floatingToolDock(
                    compact: viewportSize.width < 680,
                    showExportLabel: viewportSize.width >= 700,
                    includeInlineOptions: false
                )
                Spacer(minLength: 6)
                zoomPill
            }
            .frame(maxWidth: .infinity)

        case .compact:
            VStack(spacing: 8) {
                HStack {
                    Spacer(minLength: 0)
                    zoomPill
                }
                let dockView = floatingToolDock(
                    compact: true,
                    showExportLabel: false,
                    includeInlineOptions: false
                )
                if viewportSize.width < 430 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        dockView
                            .padding(.horizontal, 2)
                    }
                    .frame(maxWidth: max(220, viewportSize.width - 28))
                } else {
                    dockView
                }
            }
            .frame(maxWidth: .infinity)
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
        HStack(spacing: 4) {
            ForEach(Self.calmInkSwatches, id: \.hex) { swatch in
                Button {
                    inkColorHex = swatch.hex
                } label: {
                    Circle()
                        .fill(Color(charkleHex: swatch.hex))
                        .frame(width: 14, height: 14)
                        .overlay(
                            Circle().strokeBorder(
                                inkColorHex == swatch.hex ? Color.accentColor : Color.white.opacity(0.45),
                                lineWidth: inkColorHex == swatch.hex ? 2 : CanvasSurface.hairlineWidth
                            )
                        )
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
            .frame(width: 84)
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
            .frame(width: 120)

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
        let itemSpacing: CGFloat = compact ? 4 : 8
        let toolSide: CGFloat = compact ? 26 : 30
        let actionSide: CGFloat = compact ? 25 : 28
        let iconSize: CGFloat = compact ? 12 : 13
        let dockPadding: CGFloat = compact ? 6 : 8
        let dockRadius: CGFloat = compact ? CanvasSurface.Radius.popoverOuter : CanvasSurface.Radius.dockOuter
        let dockItemRadius = CanvasSurface.Radius.concentricInner(outer: dockRadius, padding: dockPadding)

        return CanvasGlassContainer(spacing: compact ? 6 : 10) {
            HStack(spacing: itemSpacing) {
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

                // Export / Figma Bridge
                Menu {
                    Button {
                        callbacks.onExportFigmaBundle(currentExportOptions)
                    } label: {
                        Label("导出到 Figma / FigJam…", systemImage: "square.stack.3d.up")
                    }
                    Button {
                        callbacks.onOpenFigmaPluginGuide()
                    } label: {
                        Label("Figma 插件…", systemImage: "puzzlepiece.extension")
                    }
                    Divider()
                    Button {
                        callbacks.onOpenInPureRef()
                    } label: {
                        Label("在 PureRef 中打开", systemImage: "arrow.up.forward.app")
                    }
                    Button {
                        callbacks.onExportPureRef()
                    } label: {
                        Label("导出为 .pur…", systemImage: "square.grid.2x2")
                    }
                    Divider()
                    Button("复制 2× 高清图") {
                        let opts = currentExportOptions
                        Task {
                            await MoodboardExporter.preloadImages(for: document, loader: loader)
                            callbacks.onCopyExportedImage(opts)
                        }
                    }
                    Button("导出 PNG…") {
                        let opts = currentExportOptions
                        Task {
                            await MoodboardExporter.preloadImages(for: document, loader: loader)
                            callbacks.onSaveExportedImage(.png, opts)
                        }
                    }
                    Button("导出 JPG…") {
                        let opts = currentExportOptions
                        Task {
                            await MoodboardExporter.preloadImages(for: document, loader: loader)
                            callbacks.onSaveExportedImage(.jpeg, opts)
                        }
                    }
                    Divider()
                    Toggle("包含批注与连线", isOn: $exportIncludeAnnotations)
                    Toggle("包含色卡", isOn: $exportIncludePalette)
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
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: dockItemRadius, style: .continuous))
                }
                .menuStyle(.button)
                .buttonStyle(CanvasMenuTriggerButtonStyle())
                .menuIndicator(.hidden)
                .fixedSize()
                .charkleTooltip("导出", group: "moodboard-dock", edge: .top)
            }
            .padding(dockPadding)
            .canvasLiquidGlass(in: RoundedRectangle(cornerRadius: dockRadius, style: .continuous))
        }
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
            .frame(width: 1, height: 18)
    }

    var emptyBoardPlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.3.group.bubble")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.secondary.opacity(0.6))
            Text("拖入图片开始排版")
                .font(CanvasSurface.text(.body, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(32)
    }

    var connectorLabelEditorPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("连线样式")
                .font(CanvasSurface.text(.caption, weight: .semibold))
            TextField("标签文字", text: $connectorLabelDraft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
            Picker("线型", selection: $connectorStyleDraft) {
                Text("曲线").tag(ConnectorStyle.curved)
                Text("折线").tag(ConnectorStyle.elbow)
                Text("直线").tag(ConnectorStyle.straight)
            }
            .pickerStyle(.segmented)
            Toggle("虚线", isOn: $connectorDashedDraft)
                .font(CanvasSurface.text(.caption))
            HStack {
                Button("删除连线", role: .destructive) {
                    if let id = editingConnectorLabelID {
                        var nextDoc = document
                        nextDoc.connectors.removeAll { $0.id == id }
                        if selectedConnectorID == id { selectedConnectorID = nil }
                        callbacks.onCommitDocument(nextDoc)
                    }
                    editingConnectorLabelID = nil
                }
                Spacer()
                Button("保存") {
                    if let id = editingConnectorLabelID,
                       let idx = document.connectors.firstIndex(where: { $0.id == id }) {
                        var nextDoc = document
                        let trimmed = connectorLabelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        nextDoc.connectors[idx].label = trimmed.isEmpty ? nil : trimmed
                        nextDoc.connectors[idx].style = connectorStyleDraft
                        nextDoc.connectors[idx].dashed = connectorDashedDraft
                        nextDoc.connectors[idx].updatedAt = Date()
                        callbacks.onCommitDocument(nextDoc)
                    }
                    editingConnectorLabelID = nil
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
    }
}
