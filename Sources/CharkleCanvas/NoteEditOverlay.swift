import AppKit
import CharkleCore
import SwiftUI

/// Visual transform and elevation parameters for a note card transitioning between
/// its desk resting pose and the orthogonal screen-space editing surface.
public nonisolated struct NoteEditVisualState: Equatable, Sendable {
    public let scale: CGFloat
    public let rotationDegrees: Double
    public let offset: CGSize
    public let cardOpacity: Double
    public let accentRingOpacity: Double
    public let shadowRadius: CGFloat
    public let shadowY: CGFloat
    public let shadowOpacityLight: Double
    public let shadowOpacityDark: Double
}

/// Pure, testable geometry and transition solver for lifting a rotated or edge-clamped
/// sticky note into `NoteEditOverlay` (`140ms` ease-out) and settling it back (`110ms`).
public nonisolated struct NoteEditPresentationGeometry: Equatable, Sendable {
    public static let restingScale: CGFloat = 0.97
    public static let maxRestingOffsetDistance: CGFloat = 140
    public static let enterDurationMilliseconds: Int = 140
    public static let exitDurationMilliseconds: Int = 110

    public let cardSize: CGSize
    public let liftedCenter: CGPoint
    public let restingOffset: CGSize
    public let restingRotationDegrees: Double

    /// Normalizes any world angle into the shortest signed turn in `(-180, 180]`
    /// so straightening a note at `356°` turns `-4° → 0°` instead of spinning around.
    public static func shortestRotationDegrees(_ rawDegrees: Double) -> Double {
        guard rawDegrees.isFinite else { return 0 }
        var normalized = rawDegrees.truncatingRemainder(dividingBy: 360.0)
        if normalized > 180.0 {
            normalized -= 360.0
        } else if normalized <= -180.0 {
            normalized += 360.0
        }
        return abs(normalized) < 0.0001 ? 0 : normalized
    }

    public static func compute(
        nodeFrame: BoardRect,
        nodeRotationDegrees: Double,
        screenCenter: CGPoint,
        zoom: CGFloat,
        viewportSize: CGSize
    ) -> NoteEditPresentationGeometry {
        let safeZoom = max(0.05, zoom.isFinite ? zoom : 1.0)
        let maxW = max(210, viewportSize.width - 32)
        let maxH = max(148, viewportSize.height - 96)
        let screenW = max(210, min(maxW, CGFloat(nodeFrame.width) * safeZoom))
        let screenH = max(148, min(maxH, CGFloat(nodeFrame.height) * safeZoom))

        let minX = screenW * 0.5 + 16
        let maxX = max(minX, viewportSize.width - screenW * 0.5 - 16)
        let minY = screenH * 0.5 + 56
        let maxY = max(minY, viewportSize.height - screenH * 0.5 - 76)

        let clampedX = max(minX, min(maxX, screenCenter.x))
        let clampedY = max(minY, min(maxY, screenCenter.y))

        let rawDeltaX = screenCenter.x - clampedX
        let rawDeltaY = screenCenter.y - clampedY
        let clampedDeltaX = max(-maxRestingOffsetDistance, min(maxRestingOffsetDistance, rawDeltaX))
        let clampedDeltaY = max(-maxRestingOffsetDistance, min(maxRestingOffsetDistance, rawDeltaY))

        return NoteEditPresentationGeometry(
            cardSize: CGSize(width: screenW, height: screenH),
            liftedCenter: CGPoint(x: clampedX, y: clampedY),
            restingOffset: CGSize(width: clampedDeltaX, height: clampedDeltaY),
            restingRotationDegrees: shortestRotationDegrees(nodeRotationDegrees)
        )
    }

    public func visualState(
        isLifted: Bool,
        isDismissingEmpty: Bool,
        reduceMotion: Bool
    ) -> NoteEditVisualState {
        if reduceMotion {
            return NoteEditVisualState(
                scale: 1.0,
                rotationDegrees: 0,
                offset: .zero,
                cardOpacity: isDismissingEmpty ? 0.0 : (isLifted ? 1.0 : 0.88),
                accentRingOpacity: isLifted ? 1.0 : 0.0,
                shadowRadius: 18,
                shadowY: 8,
                shadowOpacityLight: 0.18,
                shadowOpacityDark: 0.36
            )
        }
        return NoteEditVisualState(
            scale: isLifted ? 1.0 : Self.restingScale,
            rotationDegrees: isLifted ? 0 : restingRotationDegrees,
            offset: isLifted ? .zero : restingOffset,
            cardOpacity: isDismissingEmpty ? 0.0 : 1.0,
            accentRingOpacity: isLifted ? 1.0 : 0.0,
            shadowRadius: isLifted ? 18 : 8,
            shadowY: isLifted ? 8 : 3,
            shadowOpacityLight: isLifted ? 0.18 : 0.08,
            shadowOpacityDark: isLifted ? 0.36 : 0.28
        )
    }
}

/// Screen-space unscaled, unrotated note editor mounted ONLY while a note is actively being edited.
/// Lifts and straightens rotated or edge-clamped notes with a crisp `140ms` ease-out handoff (`110ms` put-down),
/// keeps text crisp at 300%+ zoom, keeps the Chinese IME candidate window anchored precisely to the cursor,
/// protects Esc/Return during active IME composition (`hasMarkedText()`), and flushes synchronously on leave.
struct NoteEditOverlay: View {
    private enum Field: Hashable {
        case title
        case body
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let boardID: UUID
    let node: BoardNode
    let initialTitle: String
    let initialText: String
    let style: NoteStyle
    let fontSize: Double
    let isNewlyCreated: Bool
    let camera: FreeformCameraState
    let viewportSize: CGSize
    let onCommitDraft: (String?, String, NoteStyle, Double, Bool) -> Void
    let onFinishEditing: (_ finalTitle: String?, _ finalText: String, _ deleteIfEmpty: Bool) -> Void

    @State private var draftTitle: String
    @State private var draftText: String
    @State private var saveTask: Task<Void, Never>?
    @State private var enterTask: Task<Void, Never>?
    @State private var dismissTask: Task<Void, Never>?
    @State private var keyMonitor: Any?
    @State private var isPresented: Bool = false
    @State private var isDismissing: Bool = false
    @State private var isDismissingEmpty: Bool = false
    @State private var didFinish: Bool = false
    @FocusState private var focusedField: Field?

    init(
        boardID: UUID,
        node: BoardNode,
        initialTitle: String,
        initialText: String,
        style: NoteStyle,
        fontSize: Double,
        isNewlyCreated: Bool,
        camera: FreeformCameraState,
        viewportSize: CGSize,
        onCommitDraft: @escaping (String?, String, NoteStyle, Double, Bool) -> Void,
        onFinishEditing: @escaping (_ finalTitle: String?, _ finalText: String, _ deleteIfEmpty: Bool) -> Void
    ) {
        self.boardID = boardID
        self.node = node
        self.initialTitle = initialTitle
        self.initialText = initialText
        self.style = style
        self.fontSize = fontSize
        self.isNewlyCreated = isNewlyCreated
        self.camera = camera
        self.viewportSize = viewportSize
        self.onCommitDraft = onCommitDraft
        self.onFinishEditing = onFinishEditing
        _draftTitle = State(initialValue: initialTitle)
        _draftText = State(initialValue: initialText)
    }

    private func hasActiveIMEComposition() -> Bool {
        if let client = NSApp.keyWindow?.firstResponder as? NSTextInputClient {
            return client.hasMarkedText()
        }
        return false
    }

    private func normalizedTitle() -> String? {
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : draftTitle
    }

    private func shouldDeleteIfEmpty() -> Bool {
        let titleEmpty = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let bodyEmpty = draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return isNewlyCreated && titleEmpty && bodyEmpty
    }

    private func scheduleDebouncedPersist() {
        guard !isDismissing && !didFinish else { return }
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            guard !isDismissing && !didFinish else { return }
            guard !hasActiveIMEComposition() else { return }
            onCommitDraft(normalizedTitle(), draftText, style, fontSize, false)
        }
    }

    /// Graceful interactive close: commits text immediately (preventing data loss or flicker on handoff),
    /// releases keyboard/hit-testing immediately so the canvas stays responsive, and glides the paper card
    /// back into its resting angle & position over `110ms` before unmounting.
    private func beginAnimatedDismiss() {
        guard !didFinish && !isDismissing else { return }
        isDismissing = true
        enterTask?.cancel()
        enterTask = nil
        saveTask?.cancel()
        saveTask = nil
        teardownKeyMonitor()
        NSApp.keyWindow?.makeFirstResponder(nil)

        let deleteIfEmpty = shouldDeleteIfEmpty()
        isDismissingEmpty = deleteIfEmpty
        if !deleteIfEmpty {
            onCommitDraft(normalizedTitle(), draftText, style, fontSize, true)
        }

        if reduceMotion {
            finishImmediately(deleteIfEmptyOverride: deleteIfEmpty)
            return
        }

        withAnimation(CanvasMotion.noteLiftExit) {
            isPresented = false
        }
        dismissTask?.cancel()
        dismissTask = Task {
            try? await Task.sleep(for: .milliseconds(NoteEditPresentationGeometry.exitDurationMilliseconds))
            guard !Task.isCancelled else { return }
            finishImmediately(deleteIfEmptyOverride: deleteIfEmpty)
        }
    }

    /// Synchronous idempotent teardown used for forced exits (board switch, tool switch, export flush,
    /// `onDisappear`, or completion of the `110ms` put-down animation).
    private func finishImmediately(deleteIfEmptyOverride: Bool? = nil) {
        guard !didFinish else { return }
        didFinish = true
        isDismissing = true
        enterTask?.cancel()
        enterTask = nil
        saveTask?.cancel()
        saveTask = nil
        dismissTask?.cancel()
        dismissTask = nil
        teardownKeyMonitor()
        NSApp.keyWindow?.makeFirstResponder(nil)
        let deleteIfEmpty = deleteIfEmptyOverride ?? shouldDeleteIfEmpty()
        onFinishEditing(normalizedTitle(), draftText, deleteIfEmpty)
    }

    private func teardownKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    var body: some View {
        let palette = NoteStylePalette.colors(for: style)
        let zoom = camera.zoom
        let screenCenter = camera.worldToScreen(CGPoint(x: node.frame.midX, y: node.frame.midY), viewportSize: viewportSize)
        let geometry = NoteEditPresentationGeometry.compute(
            nodeFrame: node.frame,
            nodeRotationDegrees: node.rotationDegrees,
            screenCenter: screenCenter,
            zoom: zoom,
            viewportSize: viewportSize
        )
        let visual = geometry.visualState(
            isLifted: isPresented,
            isDismissingEmpty: isDismissingEmpty,
            reduceMotion: reduceMotion
        )
        let scaledTitleFont = max(13, min(36, CGFloat(max(13, fontSize)) * zoom))
        let scaledBodyFont = max(12, min(32, CGFloat(max(12, fontSize)) * zoom))
        let shape = RoundedRectangle(cornerRadius: CanvasSurface.Radius.cardOuter, style: .continuous)

        ZStack {
            // Transparent backdrop catching clicks outside the note to commit & exit cleanly
            Color.black.opacity(0.001)
                .ignoresSafeArea()
                .onTapGesture {
                    beginAnimatedDismiss()
                }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    ZStack(alignment: .leading) {
                        if draftTitle.isEmpty {
                            Text("标题")
                                .font(.system(size: scaledTitleFont, weight: .semibold))
                                .foregroundStyle(palette.foreground.opacity(0.36))
                                .allowsHitTesting(false)
                        }
                        TextField("", text: $draftTitle)
                            .textFieldStyle(.plain)
                            .focused($focusedField, equals: .title)
                            .font(.system(size: scaledTitleFont, weight: .semibold))
                            .foregroundStyle(palette.foreground)
                            .onSubmit {
                                focusedField = .body
                            }
                            .onChange(of: draftTitle) { _, _ in
                                scheduleDebouncedPersist()
                            }
                    }

                    Button {
                        beginAnimatedDismiss()
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.foreground.opacity(0.75))
                            .frame(width: 24, height: 24)
                            .background(palette.foreground.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("完成编辑")
                    .charkleTooltip("完成编辑", shortcut: "Esc", group: "moodboard-note-edit", edge: .top)
                }

                Divider()
                    .overlay(palette.foreground.opacity(0.12))

                ZStack(alignment: .topLeading) {
                    if draftText.isEmpty {
                        Text("记下一句感觉…")
                            .font(.system(size: scaledBodyFont))
                            .foregroundStyle(palette.foreground.opacity(0.38))
                            .padding(.top, 2)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $draftText)
                        .focused($focusedField, equals: .body)
                        .font(.system(size: scaledBodyFont))
                        .foregroundStyle(palette.foreground.opacity(0.92))
                        .scrollContentBackground(.hidden)
                        .scrollIndicators(.automatic)
                        .background(Color.clear)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .onChange(of: draftText) { _, _ in
                            scheduleDebouncedPersist()
                        }
                }
            }
            .padding(max(12, min(20, 12 * zoom)))
            .frame(width: geometry.cardSize.width, height: geometry.cardSize.height, alignment: .topLeading)
            .background(palette.background, in: shape)
            .overlay(
                shape.strokeBorder(palette.border, lineWidth: CanvasSurface.hairlineWidth)
            )
            .overlay(
                shape.strokeBorder(Color.accentColor.opacity(visual.accentRingOpacity), lineWidth: 2)
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? visual.shadowOpacityDark : visual.shadowOpacityLight),
                radius: visual.shadowRadius,
                y: visual.shadowY
            )
            .scaleEffect(visual.scale)
            .rotationEffect(.degrees(visual.rotationDegrees))
            .offset(visual.offset)
            .opacity(visual.cardOpacity)
            .position(x: geometry.liftedCenter.x, y: geometry.liftedCenter.y)
        }
        .allowsHitTesting(!isDismissing)
        .onAppear {
            focusedField = .body
            enterTask?.cancel()
            enterTask = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled, !didFinish, !isDismissing else { return }
                withAnimation(CanvasMotion.accessible(CanvasMotion.noteLiftEnter, reduced: reduceMotion)) {
                    isPresented = true
                }
            }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                // Only intercept keys while this editor actually holds focus in the key window (never hijack Settings/modals)
                guard !isDismissing,
                      focusedField != nil,
                      event.window === NSApp.keyWindow,
                      NSApp.keyWindow?.attachedSheet == nil,
                      NSApp.modalWindow == nil else {
                    return event
                }
                let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
                // Escape: if IME is actively composing marked text, let AppKit cancel IME composition ONLY!
                if event.keyCode == 53 && mods.isEmpty {
                    if hasActiveIMEComposition() {
                        return event
                    }
                    beginAnimatedDismiss()
                    return nil
                }
                // Cmd+Return: commit and finish editing cleanly
                if (event.keyCode == 36 || event.keyCode == 76) && mods == [.command] {
                    if hasActiveIMEComposition() {
                        return event
                    }
                    beginAnimatedDismiss()
                    return nil
                }
                return event
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: MoodboardCanvasNotifications.willCheckUnsavedChanges)) { _ in
            guard !didFinish else { return }
            saveTask?.cancel()
            saveTask = nil
            if isDismissing || shouldDeleteIfEmpty() {
                finishImmediately()
            } else {
                onCommitDraft(normalizedTitle(), draftText, style, fontSize, true)
            }
        }
        .onDisappear {
            finishImmediately()
        }
    }
}
