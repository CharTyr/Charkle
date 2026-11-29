import AppKit
import CharkleCore
import SwiftUI

/// Non-destructive Video Clip Annotation Studio docked inside Quick Look's video stage.
/// Supports timeline range markers, `I` / `O` in/out capture, keyframe thumbnail extraction (`<= 480px`),
/// title/note/color tagging, click-to-seek, and A-B loop playback.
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
    @State private var draftStartSeconds: Double = 0
    @State private var draftEndSeconds: Double = 5
    @State private var draftTitle: String = ""
    @State private var draftNote: String = ""
    @State private var draftColorHex: String = "#3B82F6"
    @State private var isSaving: Bool = false
    @State private var activeLoopClipID: String? = nil
    @State private var clipThumbnailCache: [String: NSImage] = [:]

    /// Curated studio palette (strictly outside 270°–330° violet/purple hues).
    private static let paletteHexes: [String] = [
        "#3B82F6", // Cobalt
        "#0EA5E9", // Sky
        "#10B981", // Emerald
        "#F59E0B", // Amber
        "#EF4444", // Coral
        "#78716C", // Stone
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Top bar: interactive clip timeline + quick in/out controls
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
            Color.black.opacity(0.62),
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
            let w = max(40, geo.size.width)
            let progress = min(1.0, max(0.0, bridge.currentTimeSeconds / totalDuration))
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.14))
                    .frame(height: 8)

                // Saved clip range markers
                ForEach(clips) { clip in
                    let startRatio = min(1.0, max(0.0, clip.startSeconds / totalDuration))
                    let endRatio = min(1.0, max(startRatio, clip.endSeconds / totalDuration))
                    let barW = max(5, CGFloat(endRatio - startRatio) * w)
                    let isLooping = activeLoopClipID == clip.id
                    Capsule(style: .continuous)
                        .fill(Color(charkleHex: clip.colorHex ?? "#3B82F6").opacity(isLooping ? 1.0 : 0.78))
                        .frame(width: barW, height: isLooping ? 10 : 8)
                        .offset(x: CGFloat(startRatio) * w)
                        .onTapGesture {
                            seekToClip(clip)
                        }
                }

                // Active composer range highlight
                if isComposerExpanded {
                    let sRatio = min(1.0, max(0.0, draftStartSeconds / totalDuration))
                    let eRatio = min(1.0, max(sRatio, draftEndSeconds / totalDuration))
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white, lineWidth: 1.5)
                        .background(Capsule().fill(Color(charkleHex: draftColorHex).opacity(0.45)))
                        .frame(width: max(6, CGFloat(eRatio - sRatio) * w), height: 12)
                        .offset(x: CGFloat(sRatio) * w)
                }

                // Playhead handle
                Circle()
                    .fill(Color.white)
                    .frame(width: 10, height: 10)
                    .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                    .offset(x: max(0, min(w - 10, CGFloat(progress) * w - 5)))
            }
            .frame(height: 18)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard bridge.isSeekable else { return }
                        let ratio = min(1.0, max(0.0, Double(value.location.x / w)))
                        bridge.seek(to: ratio * totalDuration)
                    }
            )
        }
        .frame(height: 18)
    }

    private var clipComposerStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(Self.formatTimestamp(draftStartSeconds)) – \(Self.formatTimestamp(draftEndSeconds))")
                    .font(CharkleTheme.text(.caption, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.white)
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

                Button("取消") {
                    editingClipID = nil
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
        let clipColorHex = clip.colorHex ?? "#3B82F6"
        let cardShape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.chip, style: .continuous)

        return HStack(spacing: 8) {
            // Color bar + optional keyframe thumbnail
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
            seekToClip(clip)
        }
    }

    // MARK: - Actions (also callable via Quick Look keyboard I / O shortcuts)

    func markInPoint() {
        let now = max(0, bridge.currentTimeSeconds)
        draftStartSeconds = now
        if draftEndSeconds < now {
            draftEndSeconds = min(totalDuration, now + 5)
        }
        if !isComposerExpanded {
            isComposerExpanded = true
        }
    }

    func markOutPoint() {
        let now = max(0, bridge.currentTimeSeconds)
        if !isComposerExpanded {
            draftStartSeconds = max(0, now - 5)
            isComposerExpanded = true
        }
        draftEndSeconds = max(draftStartSeconds, now)
    }

    private func beginNewClipAtCurrentTime() {
        editingClipID = nil
        let now = max(0, bridge.currentTimeSeconds)
        draftStartSeconds = now
        draftEndSeconds = min(totalDuration, max(now, now + 5))
        draftTitle = ""
        draftNote = ""
        isComposerExpanded = true
    }

    private func beginEditing(_ clip: VideoClipAnnotation) {
        editingClipID = clip.id
        draftStartSeconds = clip.startSeconds
        draftEndSeconds = clip.endSeconds
        draftTitle = clip.title ?? ""
        draftNote = clip.note
        draftColorHex = clip.colorHex ?? "#3B82F6"
        isComposerExpanded = true
    }

    private func seekToClip(_ clip: VideoClipAnnotation) {
        bridge.seek(to: clip.startSeconds, autoPlay: true)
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
        isSaving = true
        defer { isSaving = false }

        let captured = await bridge.captureCurrentFrame()
        let input = VideoClipAnnotationInput(
            id: editingClipID,
            startSeconds: draftStartSeconds,
            endSeconds: max(draftStartSeconds, draftEndSeconds),
            title: draftTitle,
            note: draftNote,
            colorHex: draftColorHex
        )
        if let updated = await library.upsertVideoClipAnnotation(
            assetID: asset.id,
            input: input,
            thumbnailData: captured?.jpegData
        ) {
            editingClipID = nil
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
