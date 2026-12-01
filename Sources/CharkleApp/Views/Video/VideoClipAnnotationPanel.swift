import AppKit
import CharkleCore
import SwiftUI

/// Non-destructive Video Clip Annotation Studio docked inside Quick Look's video stage.
/// Features a 2-mode workflow (calm Browse Mode -> focused NLE Trimmer Mode):
/// - Direct-manipulation timeline with draggable left/right trim handles and slideable selection window
///   that live-scrubs video frames while dragging
/// - `I` / `O` keyboard shortcuts & editable `MM:SS` start/end inputs
/// - Bounded `<= 480px` keyframe capture (with option to clear keyframe on edit)
/// - Click-to-play bounded clip segment (auto-pauses at `endSeconds`) and A-B loop toggle
struct VideoClipAnnotationPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.charkleAccentSource) private var accentSource

    let asset: AssetRecord
    let library: LibraryStore
    let coordinator: AppCoordinatorStore
    let bridge: StreamingFrameCaptureBridge
    @Binding var isComposerExpanded: Bool
    var inPointTriggerToken: Int = 0
    var outPointTriggerToken: Int = 0

    @State private var editingClipID: String? = nil
    @State private var editingHadThumbnail: Bool = false
    @State private var removeExistingThumbnail: Bool = false
    @State private var draftStartSeconds: Double = 0
    @State private var draftEndSeconds: Double = 5
    @State private var draftStartText: String = "00:00"
    @State private var draftEndText: String = "00:05"
    @State private var draftTitle: String = ""
    @State private var draftNote: String = ""
    @State private var draftColorHex: String = "#2A60E0"
    @State private var isSaving: Bool = false
    @State private var activeLoopClipID: String? = nil
    @State private var clipThumbnailCache: [String: NSImage] = [:]
    @State private var dragBaseRange: (start: Double, end: Double)? = nil

    /// Curated studio palette (strictly outside 270°–330° violet/purple hues).
    private static let paletteHexes: [String] = [
        "#2A60E0", // Studio Cobalt
        "#0EA5E9", // Sky
        "#16A34A", // Pine Green
        "#D97706", // Amber
        "#DC2626", // Terracotta Red
        "#64748B", // Slate
    ]

    private var activeAccent: Color {
        CharkleTheme.accent(for: .dark, source: accentSource)
    }

    private var clips: [VideoClipAnnotation] {
        asset.videoClipAnnotations
    }

    private var totalDuration: Double {
        let candidates = [
            bridge.durationSeconds,
            asset.durationSeconds ?? 0,
            asset.richMetadata?.webPage?.durationSeconds ?? 0,
            Double(asset.richMetadata?.socialPost?.videoDurationSeconds ?? 0),
            clips.map(\.endSeconds).max() ?? 0,
            draftEndSeconds,
        ]
        return max(1.0, candidates.max() ?? 1.0)
    }

    private var minClipSpan: Double {
        totalDuration >= 3 ? 0.5 : max(0.1, (totalDuration * 0.1).rounded() / 10)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Top bar: interactive NLE timeline + quick in/out controls
            HStack(spacing: 8) {
                Button {
                    bridge.togglePlayPause()
                } label: {
                    Image(systemName: bridge.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
                .accessibilityLabel(bridge.isPlaying ? "暂停" : "播放")
                .buttonStyle(CharkleTactileButtonStyle())
                .disabled(!bridge.isSeekable)
                .charkleTooltip(bridge.isPlaying ? "暂停" : "播放", group: "clip-studio", edge: .top)

                Text("\(Self.formatTimestamp(bridge.currentTimeSeconds)) / \(Self.formatTimestamp(totalDuration))")
                    .font(CharkleTheme.text(.caption, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.84))
                    .fixedSize()

                timelineScrubberBar

                Button {
                    markInPoint()
                } label: {
                    Text("起点 I")
                        .font(CharkleTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.14), in: Capsule(style: .continuous))
                }
                .buttonStyle(CharkleTactileButtonStyle())
                .charkleTooltip("将当前时间设为片段起点", shortcut: "I", group: "clip-studio", edge: .top)

                Button {
                    markOutPoint()
                } label: {
                    Text("终点 O")
                        .font(CharkleTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.14), in: Capsule(style: .continuous))
                }
                .buttonStyle(CharkleTactileButtonStyle())
                .charkleTooltip("将当前时间设为片段终点", shortcut: "O", group: "clip-studio", edge: .top)

                Button {
                    if isComposerExpanded && editingClipID == nil {
                        isComposerExpanded = false
                    } else {
                        beginNewClipAtCurrentTime()
                    }
                } label: {
                    Label(isComposerExpanded ? "收起编辑" : "标记片段", systemImage: isComposerExpanded ? "chevron.down" : "plus")
                        .font(CharkleTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(activeAccent.opacity(0.88), in: Capsule(style: .continuous))
                }
                .buttonStyle(CharkleTactileButtonStyle())
            }

            if isComposerExpanded {
                clipComposerStrip
            }

            if !clips.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(clips) { clip in
                            clipCard(clip)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            Color.black.opacity(0.66),
            in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: CharkleTheme.hairlineWidth)
        )
        .task(id: "\(asset.id.uuidString)-\(clips.map(\.id).joined(separator: ","))") {
            await loadClipThumbnails()
        }
        .onChange(of: asset.id) { _, _ in
            editingClipID = nil
            editingHadThumbnail = false
            removeExistingThumbnail = false
            activeLoopClipID = nil
            bridge.setLoopRange(nil)
            clipThumbnailCache.removeAll()
        }
        .onChange(of: inPointTriggerToken) { _, newValue in
            guard newValue > 0 else { return }
            markInPoint()
        }
        .onChange(of: outPointTriggerToken) { _, newValue in
            guard newValue > 0 else { return }
            markOutPoint()
        }
    }

    private var timelineScrubberBar: some View {
        GeometryReader { geo in
            let w = max(60, geo.size.width)
            let progress = min(1.0, max(0.0, bridge.currentTimeSeconds / totalDuration))
            let sRatio = min(1.0, max(0.0, draftStartSeconds / totalDuration))
            let eRatio = min(1.0, max(sRatio, draftEndSeconds / totalDuration))
            let startX = CGFloat(sRatio) * w
            let endX = CGFloat(eRatio) * w
            let rangeW = max(12, endX - startX)
            let handleW: CGFloat = 10

            ZStack(alignment: .leading) {
                // Base scrubber track
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.14))
                    .frame(height: 8)
                    .contentShape(Rectangle().inset(by: -6))
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard bridge.isSeekable else { return }
                                let ratio = min(1.0, max(0.0, Double(value.location.x / w)))
                                bridge.seek(to: ratio * totalDuration)
                            }
                    )

                // Saved clip range markers
                ForEach(clips) { clip in
                    let csRatio = min(1.0, max(0.0, clip.startSeconds / totalDuration))
                    let ceRatio = min(1.0, max(csRatio, clip.endSeconds / totalDuration))
                    let barW = max(5, CGFloat(ceRatio - csRatio) * w)
                    let isLooping = activeLoopClipID == clip.id
                    Capsule(style: .continuous)
                        .fill(Color(charkleHex: clip.colorHex ?? "#2A60E0").opacity(isLooping ? 1.0 : 0.78))
                        .frame(width: barW, height: isLooping ? 10 : 8)
                        .offset(x: CGFloat(csRatio) * w)
                        .onTapGesture {
                            playClip(clip)
                        }
                }

                // Interactive NLE trim window + draggable left/right handles in Marking Mode
                if isComposerExpanded {
                    // Slideable middle selection window
                    RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous)
                        .fill(Color(charkleHex: draftColorHex).opacity(0.42))
                        .overlay(
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.92), lineWidth: 1.2)
                        )
                        .frame(width: rangeW, height: 14)
                        .offset(x: startX)
                        .gesture(
                            DragGesture(minimumDistance: 1)
                                .onChanged { value in
                                    let base = dragBaseRange ?? (draftStartSeconds, draftEndSeconds)
                                    if dragBaseRange == nil { dragBaseRange = base }
                                    let deltaSec = Double(value.translation.width / w) * totalDuration
                                    let span = max(0, base.end - base.start)
                                    let nextStart = min(max(0, base.start + deltaSec), max(0, totalDuration - span))
                                    let nextEnd = min(totalDuration, nextStart + span)
                                    applyDraftRange(start: nextStart, end: nextEnd, liveScrubTo: nextStart)
                                }
                                .onEnded { _ in
                                    dragBaseRange = nil
                                }
                        )

                    // Left trim handle (start)
                    RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous)
                        .fill(Color.white)
                        .frame(width: handleW, height: 18)
                        .overlay(
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous)
                                .fill(Color(charkleHex: draftColorHex))
                                .frame(width: 2.5, height: 10)
                        )
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .offset(x: max(0, min(w - handleW, startX - handleW * 0.5)))
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let base = dragBaseRange ?? (draftStartSeconds, draftEndSeconds)
                                    if dragBaseRange == nil { dragBaseRange = base }
                                    let deltaSec = Double(value.translation.width / w) * totalDuration
                                    let upperLimit = max(0, base.end - minClipSpan)
                                    let nextStart = min(max(0, base.start + deltaSec), upperLimit)
                                    applyDraftRange(start: nextStart, end: base.end, liveScrubTo: nextStart)
                                }
                                .onEnded { _ in
                                    dragBaseRange = nil
                                }
                        )

                    // Right trim handle (end)
                    RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous)
                        .fill(Color.white)
                        .frame(width: handleW, height: 18)
                        .overlay(
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous)
                                .fill(Color(charkleHex: draftColorHex))
                                .frame(width: 2.5, height: 10)
                        )
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .offset(x: max(0, min(w - handleW, endX - handleW * 0.5)))
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let base = dragBaseRange ?? (draftStartSeconds, draftEndSeconds)
                                    if dragBaseRange == nil { dragBaseRange = base }
                                    let deltaSec = Double(value.translation.width / w) * totalDuration
                                    let lowerLimit = min(totalDuration, base.start + minClipSpan)
                                    let nextEnd = min(totalDuration, max(lowerLimit, base.end + deltaSec))
                                    applyDraftRange(start: base.start, end: nextEnd, liveScrubTo: nextEnd)
                                }
                                .onEnded { _ in
                                    dragBaseRange = nil
                                }
                        )
                }

                // Playhead indicator
                Circle()
                    .fill(Color.white)
                    .frame(width: 10, height: 10)
                    .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                    .offset(x: max(0, min(w - 10, CGFloat(progress) * w - 5)))
                    .allowsHitTesting(false)
            }
            .frame(height: 22)
        }
        .frame(height: 22)
    }

    private var clipComposerStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    TextField("00:00", text: $draftStartText)
                        .textFieldStyle(.plain)
                        .font(CharkleTheme.text(.caption, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .frame(width: 48)
                        .multilineTextAlignment(.center)
                        .onSubmit { commitTimestampTextFields() }
                    Text("–")
                        .font(CharkleTheme.text(.caption, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                    TextField("00:05", text: $draftEndText)
                        .textFieldStyle(.plain)
                        .font(CharkleTheme.text(.caption, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .frame(width: 48)
                        .multilineTextAlignment(.center)
                        .onSubmit { commitTimestampTextFields() }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(charkleHex: draftColorHex).opacity(0.38), in: Capsule(style: .continuous))

                TextField("片段标题（如：运镜转场 / 角色登场）", text: $draftTitle)
                    .textFieldStyle(.plain)
                    .font(CharkleTheme.text(.body))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Color.white.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                    )

                HStack(spacing: 5) {
                    ForEach(Self.paletteHexes, id: \.self) { hex in
                        let selected = draftColorHex.caseInsensitiveCompare(hex) == .orderedSame
                        Button {
                            draftColorHex = hex
                        } label: {
                            Circle()
                                .fill(Color(charkleHex: hex))
                                .frame(width: 14, height: 14)
                                .overlay(
                                    Circle()
                                        .strokeBorder(selected ? Color.white : Color.clear, lineWidth: 2)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("备注（可选，支持全文与拼音检索）", text: $draftNote)
                    .textFieldStyle(.plain)
                    .font(CharkleTheme.text(.caption))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)
                    )

                if editingClipID != nil && editingHadThumbnail {
                    Button {
                        removeExistingThumbnail.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: removeExistingThumbnail ? "arrow.uturn.backward" : "xmark.circle")
                                .font(.system(size: 10.5, weight: .medium))
                            Text(removeExistingThumbnail ? "保留关键帧" : "移除关键帧")
                                .font(CharkleTheme.text(.caption, weight: .medium))
                        }
                        .foregroundStyle(removeExistingThumbnail ? Color.orange : .white.opacity(0.78))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.08), in: Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button("取消") {
                    editingClipID = nil
                    editingHadThumbnail = false
                    removeExistingThumbnail = false
                    isComposerExpanded = false
                }
                .buttonStyle(.plain)
                .font(CharkleTheme.text(.caption, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)

                Button {
                    Task { await saveDraftClip() }
                } label: {
                    HStack(spacing: 4) {
                        if isSaving {
                            ProgressView().controlSize(.mini).tint(.white)
                        }
                        Text(editingClipID == nil ? "保存片段" : "更新片段")
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(activeAccent, in: Capsule(style: .continuous))
                }
                .buttonStyle(CharkleTactileButtonStyle())
                .disabled(isSaving || (draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && draftNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .padding(10)
        .background(
            Color.white.opacity(0.06),
            in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.cardOuter, style: .continuous)
        )
    }

    private func clipCard(_ clip: VideoClipAnnotation) -> some View {
        let isLooping = activeLoopClipID == clip.id
        let clipColorHex = clip.colorHex ?? "#2A60E0"
        let cardShape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)

        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous)
                .fill(Color(charkleHex: clipColorHex))
                .frame(width: 3, height: 34)

            if let thumb = clipThumbnailCache[clip.id] {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 48, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.xs, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text("\(Self.formatTimestamp(clip.startSeconds))–\(Self.formatTimestamp(clip.endSeconds))")
                        .font(CharkleTheme.text(.caption, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.82))
                    if let title = clip.title, !title.isEmpty {
                        Text(title)
                            .font(CharkleTheme.text(.caption, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                }
                if !clip.note.isEmpty {
                    Text(clip.note)
                        .font(CharkleTheme.text(.caption))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: 180, alignment: .leading)

            HStack(spacing: 4) {
                Button {
                    toggleLoop(for: clip)
                } label: {
                    Image(systemName: "repeat")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(isLooping ? activeAccent : .white.opacity(0.75))
                        .frame(width: 22, height: 22)
                        .background(
                            isLooping ? Color.white.opacity(0.20) : Color.white.opacity(0.08),
                            in: Circle()
                        )
                }
                .accessibilityLabel(isLooping ? "取消区间循环" : "区间循环播放")
                .buttonStyle(.plain)
                .charkleTooltip(isLooping ? "取消区间循环" : "A-B 区间循环播放", group: "clip-card", edge: .top)

                Button {
                    beginEditing(clip)
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .accessibilityLabel("编辑片段")
                .buttonStyle(.plain)
                .charkleTooltip("编辑片段", group: "clip-card", edge: .top)

                Button {
                    Task { await deleteClip(clip) }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .accessibilityLabel("删除片段")
                .buttonStyle(.plain)
                .charkleTooltip("删除片段", group: "clip-card", edge: .top)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            isLooping ? Color.white.opacity(0.18) : Color.white.opacity(0.10),
            in: cardShape
        )
        .overlay(
            cardShape.strokeBorder(
                isLooping ? Color(charkleHex: clipColorHex) : Color.white.opacity(0.12),
                lineWidth: CharkleTheme.hairlineWidth
            )
        )
        .contentShape(cardShape)
        .onTapGesture {
            playClip(clip)
        }
    }

    // MARK: - Actions

    private func applyDraftRange(start: Double, end: Double, liveScrubTo scrubSec: Double? = nil) {
        let clampedStart = max(0, min(totalDuration, start))
        let clampedEnd = max(clampedStart, min(totalDuration, end))
        draftStartSeconds = clampedStart
        draftEndSeconds = clampedEnd
        draftStartText = Self.formatTimestamp(clampedStart)
        draftEndText = Self.formatTimestamp(clampedEnd)
        if let scrubSec, bridge.isSeekable {
            bridge.seek(to: scrubSec, autoPlay: false)
        }
    }

    private func commitTimestampTextFields() {
        let parsedStart = VideoClipAnnotation.parseTimestamp(draftStartText) ?? draftStartSeconds
        let parsedEnd = VideoClipAnnotation.parseTimestamp(draftEndText) ?? draftEndSeconds
        let start = max(0, min(totalDuration, parsedStart))
        let end = max(start, min(totalDuration, parsedEnd))
        applyDraftRange(start: start, end: end)
    }

    func markInPoint() {
        let now = max(0, bridge.currentTimeSeconds)
        let nextEnd = draftEndSeconds < now ? min(totalDuration, now + 5) : draftEndSeconds
        applyDraftRange(start: now, end: nextEnd)
        if !isComposerExpanded {
            isComposerExpanded = true
        }
    }

    func markOutPoint() {
        let now = max(0, bridge.currentTimeSeconds)
        let nextStart: Double
        if !isComposerExpanded {
            nextStart = max(0, now - 5)
            isComposerExpanded = true
        } else {
            nextStart = draftStartSeconds
        }
        applyDraftRange(start: nextStart, end: max(nextStart, now))
    }

    private func beginNewClipAtCurrentTime() {
        editingClipID = nil
        editingHadThumbnail = false
        removeExistingThumbnail = false
        let now = max(0, bridge.currentTimeSeconds)
        applyDraftRange(start: now, end: min(totalDuration, max(now, now + 5)))
        draftTitle = ""
        draftNote = ""
        isComposerExpanded = true
    }

    private func beginEditing(_ clip: VideoClipAnnotation) {
        editingClipID = clip.id
        editingHadThumbnail = clip.hasThumbnail
        removeExistingThumbnail = false
        applyDraftRange(start: clip.startSeconds, end: clip.endSeconds)
        draftTitle = clip.title ?? ""
        draftNote = clip.note
        draftColorHex = clip.colorHex ?? "#2A60E0"
        isComposerExpanded = true
    }

    private func playClip(_ clip: VideoClipAnnotation) {
        let upper = max(clip.startSeconds + 0.25, clip.endSeconds)
        let isLooping = activeLoopClipID == clip.id
        bridge.playBoundedRange(clip.startSeconds...upper, loop: isLooping)
    }

    private func toggleLoop(for clip: VideoClipAnnotation) {
        if activeLoopClipID == clip.id {
            activeLoopClipID = nil
            bridge.setLoopRange(nil)
        } else {
            activeLoopClipID = clip.id
            let upper = max(clip.startSeconds + 0.25, clip.endSeconds)
            bridge.setLoopRange(clip.startSeconds...upper)
        }
    }

    private func saveDraftClip() async {
        guard !isSaving else { return }
        commitTimestampTextFields()
        isSaving = true
        defer { isSaving = false }

        let captured = removeExistingThumbnail ? nil : await bridge.captureCurrentFrame()
        let input = VideoClipAnnotationInput(
            id: editingClipID,
            startSeconds: draftStartSeconds,
            endSeconds: max(draftStartSeconds, draftEndSeconds),
            title: draftTitle,
            note: draftNote,
            colorHex: draftColorHex,
            removeThumbnail: removeExistingThumbnail
        )
        if let updated = await library.upsertVideoClipAnnotation(
            assetID: asset.id,
            input: input,
            thumbnailData: captured?.jpegData
        ) {
            if removeExistingThumbnail, let oldID = editingClipID {
                clipThumbnailCache.removeValue(forKey: oldID)
            }
            editingClipID = nil
            editingHadThumbnail = false
            removeExistingThumbnail = false
            draftTitle = ""
            draftNote = ""
            isComposerExpanded = false
            await loadClipThumbnails(for: updated.videoClipAnnotations)
            coordinator.showToast("已保存视频片段标注", icon: "bookmark.fill", tone: .success)
        } else if let err = library.lastError {
            coordinator.showToast(err, icon: "exclamationmark.triangle", tone: .warning)
        }
    }

    private func deleteClip(_ clip: VideoClipAnnotation) async {
        if activeLoopClipID == clip.id {
            activeLoopClipID = nil
            bridge.setLoopRange(nil)
        }
        if editingClipID == clip.id {
            editingClipID = nil
            editingHadThumbnail = false
            removeExistingThumbnail = false
            isComposerExpanded = false
        }
        guard let clipUUID = UUID(uuidString: clip.id) else { return }
        if await library.deleteVideoClipAnnotation(assetID: asset.id, clipID: clipUUID) != nil {
            clipThumbnailCache.removeValue(forKey: clip.id)
            coordinator.showToast("已删除片段标注", icon: "trash")
        }
    }

    private func loadClipThumbnails(for targetClips: [VideoClipAnnotation]? = nil) async {
        let list = targetClips ?? clips
        for clip in list where clip.hasThumbnail {
            guard let clipUUID = UUID(uuidString: clip.id) else { continue }
            if let url = await library.clipThumbnailURL(assetID: asset.id, clipID: clipUUID),
               let img = NSImage(contentsOf: url) {
                clipThumbnailCache[clip.id] = img
            }
        }
    }

    static func formatTimestamp(_ seconds: Double) -> String {
        let safe = max(0, seconds.isFinite ? seconds : 0)
        let total = Int(safe.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}
