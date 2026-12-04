import AppKit
import CharkleCore
import SwiftUI

/// Screen-space unscaled, unrotated note editor mounted ONLY while a note is actively being edited.
/// Keeps text crisp at 300%+ zoom, keeps the Chinese IME candidate window anchored precisely to the cursor,
/// protects Esc/Return during active IME composition (`hasMarkedText()`), and flushes synchronously on leave.
struct NoteEditOverlay: View {
    private enum Field: Hashable {
        case title
        case body
    }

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
    @State private var keyMonitor: Any?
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

    private func scheduleDebouncedPersist() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            guard !hasActiveIMEComposition() else { return }
            onCommitDraft(normalizedTitle(), draftText, style, fontSize, false)
        }
    }

    private func finishAndClose() {
        guard !didFinish else { return }
        didFinish = true
        saveTask?.cancel()
        saveTask = nil
        teardownKeyMonitor()
        NSApp.keyWindow?.makeFirstResponder(nil)
        let titleEmpty = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let bodyEmpty = draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let deleteIfEmpty = isNewlyCreated && titleEmpty && bodyEmpty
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
        let screenW = max(210, min(viewportSize.width - 32, CGFloat(node.frame.width) * zoom))
        let screenH = max(148, min(viewportSize.height - 96, CGFloat(node.frame.height) * zoom))
        let clampedCenterX = max(screenW * 0.5 + 16, min(viewportSize.width - screenW * 0.5 - 16, screenCenter.x))
        let clampedCenterY = max(screenH * 0.5 + 56, min(viewportSize.height - screenH * 0.5 - 76, screenCenter.y))
        let scaledTitleFont = max(13, min(36, CGFloat(max(13, fontSize)) * zoom))
        let scaledBodyFont = max(12, min(32, CGFloat(max(12, fontSize)) * zoom))
        let shape = RoundedRectangle(cornerRadius: CanvasSurface.Radius.cardOuter, style: .continuous)

        ZStack {
            // Transparent backdrop catching clicks outside the note to commit & exit cleanly
            Color.black.opacity(0.001)
                .ignoresSafeArea()
                .onTapGesture {
                    finishAndClose()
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
                        finishAndClose()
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
            .frame(width: screenW, height: screenH, alignment: .topLeading)
            .background(palette.background, in: shape)
            .overlay(
                shape.strokeBorder(Color.accentColor, lineWidth: 2)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 18, y: 8)
            .position(x: clampedCenterX, y: clampedCenterY)
        }
        .onAppear {
            focusedField = .body
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                // Only intercept keys while this editor actually holds focus in the key window (never hijack Settings/modals)
                guard focusedField != nil,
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
                    finishAndClose()
                    return nil
                }
                // Cmd+Return: commit and finish editing cleanly
                if (event.keyCode == 36 || event.keyCode == 76) && mods == [.command] {
                    if hasActiveIMEComposition() {
                        return event
                    }
                    finishAndClose()
                    return nil
                }
                return event
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: MoodboardCanvasNotifications.willCheckUnsavedChanges)) { _ in
            guard !didFinish else { return }
            saveTask?.cancel()
            saveTask = nil
            let titleEmpty = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let bodyEmpty = draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if isNewlyCreated && titleEmpty && bodyEmpty {
                finishAndClose()
            } else {
                onCommitDraft(normalizedTitle(), draftText, style, fontSize, true)
            }
        }
        .onDisappear {
            finishAndClose()
        }
    }
}
