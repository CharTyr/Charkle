import CharkleCore
import SwiftUI
import UIKit

// MARK: - Clip Studio Model

/// Editing and playback state for a video's clip annotations, shared by the inline iPad studio, the iPhone
/// studio sheet, the inspector clip list and the keyboard shortcuts (I / O / L). Playback goes only through
/// `MobileVideoPlaybackBridge`; edits keep the clip's `id` so sync never duplicates a clip.
@Observable
@MainActor
final class MobileClipStudioModel {
    enum KeyframeAction: Hashable {
        case keep
        case refresh
        case remove
    }

    private(set) var assetID: UUID?
    var isEditing = false
    /// `nil` while composing a new clip; the original clip's `id` while editing.
    private(set) var editingClipID: String?
    private(set) var editingHadThumbnail = false
    var startSeconds: Double = 0
    var endSeconds: Double = 5
    var title = ""
    var note = ""
    var colorHex = MobileTheme.clipMarkerPalette[0]
    var keyframeAction: KeyframeAction = .refresh
    private(set) var isSaving = false
    /// Clip currently played as a bounded range or loop.
    private(set) var activeClipID: String?
    private(set) var loopingClipID: String?
    /// True while a timeline handle or range is being dragged (locks detail paging).
    var isScrubbing = false
    /// A studio text field has focus: single-key shortcuts (I / O / L / C) must not steal typing.
    var isTextInputFocused = false
    private(set) var thumbnails: [String: UIImage] = [:]
    @ObservationIgnored private var thumbnailTask: Task<Void, Never>?

    static let minimumSpan: Double = 0.1
    static let nudgeStep: Double = 0.5

    /// Drops all per-asset state when the detail page moves to another asset.
    func reset(for assetID: UUID, bridge: MobileVideoPlaybackBridge) {
        guard self.assetID != assetID else { return }
        self.assetID = assetID
        cancelEditing()
        activeClipID = nil
        loopingClipID = nil
        isScrubbing = false
        thumbnailTask?.cancel()
        thumbnails = [:]
        bridge.clearRangePlayback()
    }

    var canSave: Bool {
        !isSaving
            && endSeconds - startSeconds >= Self.minimumSpan
            && (!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    // MARK: Draft

    func beginNewClip(at time: Double, duration: Double) {
        editingClipID = nil
        editingHadThumbnail = false
        let upper = duration > 0 ? duration : time + 5
        startSeconds = max(0, min(time, max(0, upper - Self.minimumSpan)))
        endSeconds = min(upper, startSeconds + 5)
        if endSeconds - startSeconds < Self.minimumSpan {
            endSeconds = startSeconds + Self.minimumSpan
        }
        title = ""
        note = ""
        colorHex = MobileTheme.clipMarkerPalette[0]
        keyframeAction = .refresh
        isEditing = true
    }

    func beginEditing(_ clip: VideoClipAnnotation) {
        editingClipID = clip.id
        editingHadThumbnail = clip.hasThumbnail
        startSeconds = clip.startSeconds
        endSeconds = clip.endSeconds
        title = clip.title ?? ""
        note = clip.note
        colorHex = clip.colorHex ?? MobileTheme.clipMarkerPalette[0]
        keyframeAction = clip.hasThumbnail ? .keep : .refresh
        isEditing = true
    }

    func cancelEditing() {
        isEditing = false
        editingClipID = nil
        editingHadThumbnail = false
        isScrubbing = false
    }

    func setStart(_ seconds: Double, duration: Double) {
        let upper = duration > 0 ? duration : .greatestFiniteMagnitude
        startSeconds = max(0, min(seconds, upper))
        if endSeconds - startSeconds < Self.minimumSpan {
            endSeconds = min(upper, startSeconds + max(Self.minimumSpan, 1))
        }
    }

    func setEnd(_ seconds: Double, duration: Double) {
        let upper = duration > 0 ? duration : .greatestFiniteMagnitude
        endSeconds = max(Self.minimumSpan, min(seconds, upper))
        if endSeconds - startSeconds < Self.minimumSpan {
            startSeconds = max(0, endSeconds - max(Self.minimumSpan, 1))
        }
    }

    /// Keyboard `I`: start a draft if none, then set its start to the playhead.
    func markStart(bridge: MobileVideoPlaybackBridge) {
        if !isEditing {
            beginNewClip(at: bridge.currentTimeSeconds, duration: bridge.durationSeconds)
        } else {
            setStart(bridge.currentTimeSeconds, duration: bridge.durationSeconds)
        }
        MobileHaptics.light()
    }

    /// Keyboard `O`: start a draft if none, then set its end to the playhead.
    func markEnd(bridge: MobileVideoPlaybackBridge) {
        if !isEditing {
            beginNewClip(at: max(0, bridge.currentTimeSeconds - 5), duration: bridge.durationSeconds)
        }
        setEnd(bridge.currentTimeSeconds, duration: bridge.durationSeconds)
        MobileHaptics.light()
    }

    // MARK: Playback

    func play(_ clip: VideoClipAnnotation, bridge: MobileVideoPlaybackBridge) {
        activeClipID = clip.id
        loopingClipID = nil
        bridge.playBoundedRange(clip.startSeconds...max(clip.startSeconds + Self.minimumSpan, clip.endSeconds), loop: false)
    }

    func toggleLoop(_ clip: VideoClipAnnotation, bridge: MobileVideoPlaybackBridge) {
        if loopingClipID == clip.id {
            loopingClipID = nil
            bridge.setLoopRange(nil)
            return
        }
        activeClipID = clip.id
        loopingClipID = clip.id
        bridge.playBoundedRange(clip.startSeconds...max(clip.startSeconds + Self.minimumSpan, clip.endSeconds), loop: true)
    }

    /// Keyboard `L`: loop the draft range while editing, otherwise the active clip.
    func toggleLoopForShortcut(clips: [VideoClipAnnotation], bridge: MobileVideoPlaybackBridge) {
        if isEditing {
            if bridge.activeLoopRange != nil {
                bridge.setLoopRange(nil)
            } else {
                bridge.setLoopRange(startSeconds...max(startSeconds + Self.minimumSpan, endSeconds))
            }
            return
        }
        if let id = activeClipID ?? clips.first?.id, let clip = clips.first(where: { $0.id == id }) {
            toggleLoop(clip, bridge: bridge)
        }
    }

    func previewDraftRange(bridge: MobileVideoPlaybackBridge) {
        bridge.playBoundedRange(startSeconds...max(startSeconds + Self.minimumSpan, endSeconds), loop: false)
    }

    // MARK: Persistence

    func save(store: MobileAppStore, bridge: MobileVideoPlaybackBridge) async {
        guard let assetID, canSave else { return }
        isSaving = true
        defer { isSaving = false }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = VideoClipAnnotationInput(
            id: editingClipID,
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            title: trimmedTitle.isEmpty ? nil : trimmedTitle,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            colorHex: colorHex,
            removeThumbnail: keyframeAction == .remove
        )
        let thumbnailData: Data? = keyframeAction == .refresh ? await bridge.captureCurrentFrame()?.jpegData : nil
        guard await store.upsertVideoClipAnnotation(assetID: assetID, input: input, thumbnailData: thumbnailData) != nil else {
            return
        }
        if let id = editingClipID {
            thumbnails.removeValue(forKey: id)
        }
        cancelEditing()
        if let asset = store.liveAsset(id: assetID) {
            loadThumbnails(for: asset, store: store, force: true)
        }
    }

    func delete(_ clip: VideoClipAnnotation, store: MobileAppStore, bridge: MobileVideoPlaybackBridge) async {
        guard let assetID, let clipUUID = UUID(uuidString: clip.id) else { return }
        if loopingClipID == clip.id || activeClipID == clip.id {
            bridge.clearRangePlayback()
            loopingClipID = nil
            activeClipID = nil
        }
        if editingClipID == clip.id {
            cancelEditing()
        }
        _ = await store.deleteVideoClipAnnotation(assetID: assetID, clipID: clipUUID)
        thumbnails.removeValue(forKey: clip.id)
    }

    /// Loads local keyframes off the main thread; synced clips without one on this device stay blank.
    func loadThumbnails(for asset: AssetRecord, store: MobileAppStore, force: Bool = false) {
        let pending = asset.videoClipAnnotations.filter { $0.hasThumbnail && (force || thumbnails[$0.id] == nil) }
        guard !pending.isEmpty else { return }
        thumbnailTask?.cancel()
        let assetID = asset.id
        thumbnailTask = Task { [weak self] in
            for clip in pending {
                guard !Task.isCancelled, let clipUUID = UUID(uuidString: clip.id),
                      let url = await store.clipThumbnailURL(assetID: assetID, clipID: clipUUID) else { continue }
                let image = await Task.detached(priority: .utility) { UIImage(contentsOfFile: url.path) }.value
                guard let self, !Task.isCancelled, self.assetID == assetID, let image else { continue }
                self.thumbnails[clip.id] = image
            }
        }
    }

    static func format(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let whole = Int(clamped)
        let tenths = Int(((clamped - Double(whole)) * 10).rounded(.down))
        let hours = whole / 3600
        let minutes = (whole % 3600) / 60
        let secs = whole % 60
        let base = hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
        return tenths > 0 ? "\(base).\(tenths)" : base
    }
}

extension AssetRecord {
    /// Videos, bookmarks with a bound or streamable video, and anything already carrying clips.
    var supportsVideoClipStudio: Bool {
        if mediaKind == .video || hasAttachedVideoFile { return true }
        if let post = richMetadata?.socialPost, post.isZeroDownloadVideoBookmark || post.hasVideo { return true }
        if let web = richMetadata?.webPage, web.hasVideo { return true }
        return !videoClipAnnotations.isEmpty
    }
}

// MARK: - Clip Studio Panel

/// Clip workbench under the video: transport, timeline (clips, playhead, draft range with handles),
/// clip cards (tap to play the range, loop, edit, delete) and the inline editor.
struct MobileVideoClipStudioView: View {
    enum Layout {
        /// iPad: inline under the stage, editor inline.
        case inline
        /// iPhone: inside a half-height sheet so the video above stays visible.
        case sheet
    }

    @Bindable var store: MobileAppStore
    let asset: AssetRecord
    @Bindable var model: MobileClipStudioModel
    let bridge: MobileVideoPlaybackBridge
    var layout: Layout = .inline
    var onClose: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mobileAccentSource) private var accentSource

    private var clips: [VideoClipAnnotation] {
        VideoClipAnnotation.sortedCanonical(asset.videoClipAnnotations)
    }

    private var accent: Color {
        MobileTheme.accent(for: colorScheme, source: accentSource)
    }

    /// Timeline and range playback need a seekable native player (not the web embed fallback).
    private var canScrub: Bool {
        bridge.isSeekable && bridge.durationSeconds > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            transportRow

            if canScrub {
                MobileClipTimeline(
                    clips: clips,
                    duration: bridge.durationSeconds,
                    currentTime: bridge.currentTimeSeconds,
                    model: model,
                    accent: accent,
                    onSeek: { seconds, precise in
                        bridge.seek(to: seconds, autoPlay: nil)
                        if precise { MobileHaptics.light() }
                    },
                    onSelectClip: { clip in model.play(clip, bridge: bridge) }
                )
            } else if bridge.hasRegisteredPlayer {
                Label("网页播放器不支持时间轴与区间播放，可手动输入起止时间并截取快照", systemImage: "info.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.isEditing {
                MobileClipEditorForm(
                    store: store,
                    model: model,
                    bridge: bridge,
                    canScrub: canScrub
                )
            } else if !clips.isEmpty {
                clipStrip
            } else {
                Text("还没有片段。播放到想要的位置，点「标记片段」或按 I / O 设起点与终点。")
                    .font(.system(size: 12))
                    .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(layout == .inline ? 12 : 16)
        .background {
            if layout == .inline {
                RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                    .fill(MobileTheme.surfaceElevated(for: colorScheme))
                    .overlay(
                        RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                            .strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: MobileTheme.hairlineWidth)
                    )
            }
        }
        .task(id: "\(asset.id.uuidString)-\(asset.videoClipAnnotations.count)") {
            model.loadThumbnails(for: asset, store: store)
        }
    }

    private var transportRow: some View {
        HStack(spacing: 10) {
            Button {
                MobileHaptics.light()
                bridge.togglePlayPause()
            } label: {
                Image(systemName: bridge.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(MobileTheme.surfaceSubtle(for: colorScheme), in: Circle())
            }
            .buttonStyle(MobileTactileButtonStyle())
            .disabled(!bridge.isSeekable)
            .accessibilityLabel(bridge.isPlaying ? "暂停" : "播放")

            Text("\(MobileClipStudioModel.format(bridge.currentTimeSeconds)) / \(MobileClipStudioModel.format(bridge.durationSeconds))")
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                .lineLimit(1)

            Spacer(minLength: 6)

            if !model.isEditing {
                Button {
                    MobileHaptics.light()
                    model.beginNewClip(at: bridge.currentTimeSeconds, duration: bridge.durationSeconds)
                } label: {
                    Label("标记片段", systemImage: "plus")
                        .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(MobileButtonStyle(.accent, size: .sm))
            }

            if let onClose {
                Button {
                    onClose()
                } label: {
                    Image(systemName: layout == .inline ? "chevron.down" : "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(layout == .inline ? "收起片段工作台" : "关闭")
            }
        }
    }

    private var clipStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                ForEach(clips) { clip in
                    MobileClipCard(
                        clip: clip,
                        thumbnail: model.thumbnails[clip.id],
                        isActive: model.activeClipID == clip.id,
                        isLooping: model.loopingClipID == clip.id,
                        canPlayRange: canScrub,
                        onPlay: { model.play(clip, bridge: bridge) },
                        onToggleLoop: { model.toggleLoop(clip, bridge: bridge) },
                        onEdit: { model.beginEditing(clip) },
                        onDelete: { Task { await model.delete(clip, store: store, bridge: bridge) } }
                    )
                }
            }
            .padding(.vertical, 2)
        }
        .frame(height: 96)
    }
}

// MARK: - Timeline

/// 32 pt track with clip ranges, the playhead and (while editing) the draft range: 44 pt handles for in /
/// out points, drag the range body to move it. Dragging seeks for a live frame preview and locks paging.
struct MobileClipTimeline: View {
    let clips: [VideoClipAnnotation]
    let duration: Double
    let currentTime: Double
    @Bindable var model: MobileClipStudioModel
    let accent: Color
    let onSeek: (Double, Bool) -> Void
    let onSelectClip: (VideoClipAnnotation) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var dragOrigin: (start: Double, end: Double)?

    private let trackHeight: CGFloat = 32
    private let handleHitWidth: CGFloat = 44

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let scale = duration > 0 ? width / CGFloat(duration) : 0
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(MobileTheme.surfaceSubtle(for: colorScheme))
                    .frame(height: trackHeight)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                model.isScrubbing = true
                                onSeek(seconds(at: value.location.x, width: width), false)
                            }
                            .onEnded { value in
                                onSeek(seconds(at: value.location.x, width: width), true)
                                model.isScrubbing = false
                            }
                    )

                ForEach(clips) { clip in
                    let x = CGFloat(clip.startSeconds) * scale
                    let w = max(3, CGFloat(clip.endSeconds - clip.startSeconds) * scale)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill((clip.colorHex.map { Color(charkleHex: $0) } ?? accent).opacity(model.isEditing ? 0.35 : 0.75))
                        .frame(width: w, height: 10)
                        .offset(x: x)
                        .onTapGesture { onSelectClip(clip) }
                        .accessibilityLabel("片段 \(MobileClipStudioModel.format(clip.startSeconds)) 到 \(MobileClipStudioModel.format(clip.endSeconds))")
                }

                if model.isEditing {
                    draftRange(width: width, scale: scale)
                }

                Rectangle()
                    .fill(Color.primary)
                    .frame(width: 2, height: trackHeight + 8)
                    .offset(x: min(width - 2, max(0, CGFloat(currentTime) * scale - 1)))
                    .allowsHitTesting(false)
            }
            .frame(height: trackHeight + 12)
        }
        .frame(height: trackHeight + 12)
        .onDisappear {
            model.isScrubbing = false
        }
    }

    private func seconds(at x: CGFloat, width: CGFloat) -> Double {
        guard duration > 0 else { return 0 }
        return max(0, min(duration, Double(x / width) * duration))
    }

    @ViewBuilder
    private func draftRange(width: CGFloat, scale: CGFloat) -> some View {
        let startX = CGFloat(model.startSeconds) * scale
        let endX = CGFloat(model.endSeconds) * scale
        let color = Color(charkleHex: model.colorHex)

        // Range body: drag to move the whole selection.
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(color.opacity(0.28))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(color, lineWidth: 1.5)
            )
            .frame(width: max(4, endX - startX), height: trackHeight)
            .offset(x: startX)
            .highPriorityGesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        model.isScrubbing = true
                        let origin = dragOrigin ?? (model.startSeconds, model.endSeconds)
                        if dragOrigin == nil { dragOrigin = origin }
                        let span = origin.end - origin.start
                        let delta = scale > 0 ? Double(value.translation.width / scale) : 0
                        let start = max(0, min(duration - span, origin.start + delta))
                        model.startSeconds = start
                        model.endSeconds = start + span
                        onSeek(start, false)
                    }
                    .onEnded { _ in
                        dragOrigin = nil
                        onSeek(model.startSeconds, true)
                        model.isScrubbing = false
                    }
            )
            .accessibilityLabel("片段选区")

        handle(atX: startX, isStart: true, color: color, scale: scale)
        handle(atX: endX, isStart: false, color: color, scale: scale)
    }

    private func handle(atX x: CGFloat, isStart: Bool, color: Color, scale: CGFloat) -> some View {
        ZStack {
            Color.clear
                .frame(width: handleHitWidth, height: max(44, trackHeight + 12))
                .contentShape(Rectangle())
            Capsule()
                .fill(color)
                .frame(width: 12, height: trackHeight - 4)
                .overlay(
                    Rectangle()
                        .fill(Color.white.opacity(0.9))
                        .frame(width: 2, height: trackHeight - 14)
                )
                .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
        }
        .offset(x: x - handleHitWidth / 2)
        .highPriorityGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    model.isScrubbing = true
                    let base = isStart ? model.startSeconds : model.endSeconds
                    let origin = dragOrigin ?? (base, base)
                    if dragOrigin == nil { dragOrigin = origin }
                    let delta = scale > 0 ? Double(value.translation.width / scale) : 0
                    let target = max(0, min(duration, origin.start + delta))
                    if isStart {
                        model.startSeconds = min(target, model.endSeconds - MobileClipStudioModel.minimumSpan)
                        onSeek(model.startSeconds, false)
                    } else {
                        model.endSeconds = max(target, model.startSeconds + MobileClipStudioModel.minimumSpan)
                        onSeek(model.endSeconds, false)
                    }
                }
                .onEnded { _ in
                    dragOrigin = nil
                    onSeek(isStart ? model.startSeconds : model.endSeconds, true)
                    model.isScrubbing = false
                }
        )
        .accessibilityElement()
        .accessibilityLabel(isStart ? "起点" : "终点")
        .accessibilityValue(MobileClipStudioModel.format(isStart ? model.startSeconds : model.endSeconds))
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? MobileClipStudioModel.nudgeStep : -MobileClipStudioModel.nudgeStep
            if isStart {
                model.setStart(model.startSeconds + step, duration: duration)
            } else {
                model.setEnd(model.endSeconds + step, duration: duration)
            }
        }
    }
}

// MARK: - Clip Card

struct MobileClipCard: View {
    let clip: VideoClipAnnotation
    let thumbnail: UIImage?
    let isActive: Bool
    let isLooping: Bool
    let canPlayRange: Bool
    let onPlay: () -> Void
    let onToggleLoop: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var tint: Color {
        clip.colorHex.map { Color(charkleHex: $0) } ?? MobileTheme.accent(for: colorScheme)
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onPlay) {
                HStack(spacing: 8) {
                    ZStack {
                        MobileTheme.surfaceSubtle(for: colorScheme)
                        if let thumbnail {
                            Image(uiImage: thumbnail)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Image(systemName: "film")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                        }
                    }
                    .frame(width: 64, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(MobileClipStudioModel.format(clip.startSeconds)) – \(MobileClipStudioModel.format(clip.endSeconds))")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(tint)
                        Text(clip.title?.isEmpty == false ? clip.title! : clip.note)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                    }
                    .frame(width: 120, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canPlayRange)
            .accessibilityLabel("播放片段 \(clip.title ?? clip.note)")

            VStack(spacing: 4) {
                Button(action: onToggleLoop) {
                    Image(systemName: "repeat")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isLooping ? .white : MobileTheme.secondaryInk(for: colorScheme))
                        .frame(width: 30, height: 26)
                        .background(isLooping ? tint : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!canPlayRange)
                .accessibilityLabel(isLooping ? "停止循环" : "循环播放")

                Menu {
                    Button("编辑片段", systemImage: "pencil", action: onEdit)
                    Button("删除片段", systemImage: "trash", role: .destructive, action: onDelete)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                        .frame(width: 30, height: 26)
                }
                .accessibilityLabel("更多片段操作")
            }
        }
        .padding(8)
        .background(
            (isActive ? tint.opacity(0.14) : MobileTheme.surfaceSubtle(for: colorScheme)),
            in: RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MobileTheme.Radius.chip, style: .continuous)
                .strokeBorder(isActive ? tint : Color.clear, lineWidth: 1)
        )
    }
}

// MARK: - Editor

/// In / out points (playhead buttons, ±0.5 s, typed time codes), title, note, color and keyframe choice.
struct MobileClipEditorForm: View {
    @Bindable var store: MobileAppStore
    @Bindable var model: MobileClipStudioModel
    let bridge: MobileVideoPlaybackBridge
    let canScrub: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var startText = ""
    @State private var endText = ""
    @FocusState private var focusedTimeField: TimeField?

    private enum TimeField {
        case start
        case end
        case title
        case note
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                timeColumn(title: "起点", text: $startText, field: .start, isStart: true)
                timeColumn(title: "终点", text: $endText, field: .end, isStart: false)
            }

            TextField("片段标题（如：运镜转场）", text: $model.title)
                .focused($focusedTimeField, equals: .title)
                .font(.system(size: 14, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(MobileTheme.inspectorFieldSurface(for: colorScheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            TextField("备注或镜头笔记", text: $model.note, axis: .vertical)
                .focused($focusedTimeField, equals: .note)
                .font(.system(size: 13))
                .lineLimit(2...4)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(MobileTheme.inspectorFieldSurface(for: colorScheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack(spacing: 8) {
                ForEach(MobileTheme.clipMarkerPalette, id: \.self) { hex in
                    Button {
                        model.colorHex = hex
                    } label: {
                        Circle()
                            .fill(Color(charkleHex: hex))
                            .frame(width: 22, height: 22)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(model.colorHex == hex ? 0.8 : 0), lineWidth: 2))
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("色标 \(hex)")
                }
            }

            Picker("关键帧", selection: $model.keyframeAction) {
                if model.editingClipID != nil && model.editingHadThumbnail {
                    Text("保留关键帧").tag(MobileClipStudioModel.KeyframeAction.keep)
                    Text("更新为当前帧").tag(MobileClipStudioModel.KeyframeAction.refresh)
                    Text("移除").tag(MobileClipStudioModel.KeyframeAction.remove)
                } else {
                    Text("截取当前帧").tag(MobileClipStudioModel.KeyframeAction.refresh)
                    Text("不截取").tag(MobileClipStudioModel.KeyframeAction.keep)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 8) {
                Button("取消") {
                    model.cancelEditing()
                }
                .buttonStyle(MobileButtonStyle(.standard, size: .sm))

                if canScrub {
                    Button {
                        model.previewDraftRange(bridge: bridge)
                    } label: {
                        Label("预览", systemImage: "play")
                    }
                    .buttonStyle(MobileButtonStyle(.standard, size: .sm))
                }

                Spacer(minLength: 4)

                Button {
                    Task { await model.save(store: store, bridge: bridge) }
                } label: {
                    HStack(spacing: 6) {
                        if model.isSaving {
                            ProgressView().controlSize(.mini).tint(.white)
                        }
                        Text(model.editingClipID == nil ? "保存片段" : "更新片段")
                    }
                }
                .buttonStyle(MobileButtonStyle(.accent, size: .sm))
                .disabled(!model.canSave)
            }
            if model.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && model.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("标题与备注至少填写一项")
                    .font(.system(size: 12))
                    .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
            }
        }
        .onAppear { syncTexts() }
        .onChange(of: model.startSeconds) { _, _ in if focusedTimeField != .start { syncTexts() } }
        .onChange(of: model.endSeconds) { _, _ in if focusedTimeField != .end { syncTexts() } }
        .onChange(of: focusedTimeField) { old, new in
            model.isTextInputFocused = new != nil
            if old == .start || old == .end { commitTexts() }
        }
        .onDisappear { model.isTextInputFocused = false }
    }

    private func timeColumn(title: String, text: Binding<String>, field: TimeField, isStart: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                TextField("0:00", text: text)
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .keyboardType(.numbersAndPunctuation)
                    .focused($focusedTimeField, equals: field)
                    .onSubmit { commitTexts() }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(MobileTheme.inspectorFieldSurface(for: colorScheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            HStack(spacing: 6) {
                Button {
                    if isStart {
                        model.setStart(bridge.currentTimeSeconds, duration: bridge.durationSeconds)
                    } else {
                        model.setEnd(bridge.currentTimeSeconds, duration: bridge.durationSeconds)
                    }
                    MobileHaptics.light()
                } label: {
                    Text(isStart ? "设起点" : "设终点")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(MobileButtonStyle(.standard, size: .xs))
                .disabled(!canScrub)

                nudgeButton(symbol: "minus", isStart: isStart, delta: -MobileClipStudioModel.nudgeStep)
                nudgeButton(symbol: "plus", isStart: isStart, delta: MobileClipStudioModel.nudgeStep)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func nudgeButton(symbol: String, isStart: Bool, delta: Double) -> some View {
        Button {
            if isStart {
                model.setStart(model.startSeconds + delta, duration: bridge.durationSeconds)
                if canScrub { bridge.seek(to: model.startSeconds, autoPlay: nil) }
            } else {
                model.setEnd(model.endSeconds + delta, duration: bridge.durationSeconds)
                if canScrub { bridge.seek(to: model.endSeconds, autoPlay: nil) }
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .frame(width: 32, height: 28)
                .background(MobileTheme.surfaceSubtle(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(isStart ? "起点" : "终点")\(delta > 0 ? "后移" : "前移") 0.5 秒")
    }

    private func syncTexts() {
        startText = MobileClipStudioModel.format(model.startSeconds)
        endText = MobileClipStudioModel.format(model.endSeconds)
    }

    private func commitTexts() {
        let duration = bridge.durationSeconds
        if let start = VideoClipAnnotation.parseTimestamp(startText) {
            model.setStart(start, duration: duration)
        }
        if let end = VideoClipAnnotation.parseTimestamp(endText) {
            model.setEnd(end, duration: duration)
        }
        syncTexts()
    }
}
