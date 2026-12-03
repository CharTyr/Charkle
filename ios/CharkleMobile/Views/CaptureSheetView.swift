import CharkleCore
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum MobileCaptureInitialFocus: Hashable, Sendable {
    case general
    case photos
    case link
}

/// Multi-source mobile capture hub: Photos multi-select, Camera, Files, 1-tap Clipboard,
/// and Web / Xiaohongshu / X / GitHub link or share copy ingestion.
struct CaptureSheetView: View {
    @Bindable var store: MobileAppStore
    var initialFocus: MobileCaptureInitialFocus = .general
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedFolderID: UUID?
    @State private var rawLinkText: String = ""
    @State private var notesText: String = ""
    @State private var tagsText: String = ""
    @State private var stagedTags: [String] = []
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var isPhotosPickerPresented = false
    @State private var isFileImporterPresented = false
    @State private var pendingFileImport: MobileLocalImportRequest?
    @State private var isCameraPresented = false
    @State private var autoExtractSocialMedia = false
    @State private var isFolderPickerPresented = false
    @State private var hasInitializedFolder = false
    @State private var hasAppliedInitialFocus = false
    @FocusState private var isLinkFieldFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollViewReader { scrollProxy in
                ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // 1. Target destination picker (top-level roots + hierarchical picker sheet)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("存入位置")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                            Spacer()
                            if !store.folderTree.isEmpty {
                                Button {
                                    MobileHaptics.light()
                                    isFolderPickerPresented = true
                                } label: {
                                    Label("按层级选择", systemImage: "list.bullet.indent")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(MobileTheme.accent(for: colorScheme))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                destinationPill(title: "收件箱", id: nil)
                                if let selectedFolderID,
                                   !store.folderTree.contains(where: { $0.folder.id == selectedFolderID }),
                                   let path = FolderHierarchyNode.breadcrumbPath(for: selectedFolderID, in: store.folderTree) {
                                    destinationPill(title: path, id: selectedFolderID)
                                }
                                ForEach(store.folderTree) { node in
                                    destinationPill(title: node.folder.name, id: node.folder.id)
                                }
                            }
                        }
                    }
                    .sheet(isPresented: $isFolderPickerPresented) {
                        NavigationStack {
                            HierarchicalFolderPickerSheet(
                                title: "选择存入文件夹",
                                folderTree: store.folderTree,
                                currentFolderID: selectedFolderID,
                                onPick: { folderID, _ in
                                    selectedFolderID = folderID
                                    isFolderPickerPresented = false
                                }
                            )
                        }
                        .presentationDetents([.medium, .large])
                    }

                    // 2. Quick capture sources grid
                    VStack(alignment: .leading, spacing: 10) {
                        Text("快速采集")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))

                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            Button {
                                isPhotosPickerPresented = true
                            } label: {
                                CaptureSourceTileView(
                                    icon: "photo.on.rectangle.angled",
                                    title: "从相册导入",
                                    subtitle: "支持图片与视频多选"
                                )
                            }
                            .buttonStyle(MobileTactileButtonStyle())

                            Button {
                                Task {
                                    if await store.captureFromPasteboard(targetFolderID: selectedFolderID) {
                                        dismiss()
                                    }
                                }
                            } label: {
                                CaptureSourceTileView(
                                    icon: "doc.on.clipboard",
                                    title: "收藏剪贴板",
                                    subtitle: "自动识别图片或链接"
                                )
                            }
                            .buttonStyle(MobileTactileButtonStyle())

                            Button {
                                isFileImporterPresented = true
                            } label: {
                                CaptureSourceTileView(
                                    icon: "folder.badge.plus",
                                    title: "从「文件」导入",
                                    subtitle: "Word、Excel、PDF、图片、设计稿"
                                )
                            }
                            .buttonStyle(MobileTactileButtonStyle())

                            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                                Button {
                                    isCameraPresented = true
                                } label: {
                                    CaptureSourceTileView(
                                        icon: "camera",
                                        title: "拍照采集",
                                        subtitle: "随手拍下实物与色彩灵感"
                                    )
                                }
                                .buttonStyle(MobileTactileButtonStyle())
                            }
                        }
                    }

                    // 3. Link / Xiaohongshu / X / GitHub capture
                    VStack(alignment: .leading, spacing: 10) {
                        Text("粘贴链接或分享口令")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))

                        TextField(
                            "支持 B站、YouTube、小红书、X、GitHub 或任意网页链接…",
                            text: $rawLinkText,
                            axis: .vertical
                        )
                        .focused($isLinkFieldFocused)
                        .lineLimit(3...5)
                        .font(.system(size: 14))
                        .padding(12)
                        .background(
                            MobileTheme.surfaceElevated(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                                .strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: MobileTheme.hairlineWidth)
                        )

                        VStack(alignment: .leading, spacing: 8) {
                            if !stagedTags.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(stagedTags, id: \.self) { tag in
                                            HStack(spacing: 4) {
                                                Text("#\(tag)")
                                                    .font(MobileTheme.text(.caption, weight: .medium))
                                                Button {
                                                    stagedTags.removeAll { $0 == tag }
                                                } label: {
                                                    Image(systemName: "xmark")
                                                        .font(MobileTheme.text(.caption, weight: .semibold))
                                                        .foregroundStyle(MobileTheme.tertiaryInk(for: colorScheme))
                                                }
                                                .buttonStyle(.plain)
                                                .accessibilityLabel("移除标签 \(tag)")
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(MobileTheme.surfaceSubtle(for: colorScheme), in: Capsule())
                                        }
                                    }
                                }
                            }

                            MobileTagAutocompleteField(
                                placeholder: "添加标签（可选，支持拼音联想）…",
                                text: $tagsText,
                                libraryTags: store.tagCounts,
                                recentTagNames: store.recentManualTagNames,
                                tagUsageFrequency: store.tagUsageFrequency,
                                excludedTags: stagedTags,
                                onCommitTags: { committed in
                                    appendStagedTags(committed)
                                    store.recordManualTagUsage(committed)
                                }
                            )
                        }

                        TextField("备注（可选）", text: $notesText)
                            .font(MobileTheme.text(.body))
                            .padding(12)
                            .background(
                                MobileTheme.surfaceElevated(for: colorScheme),
                                in: RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                                    .strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: MobileTheme.hairlineWidth)
                            )

                        Toggle(isOn: $autoExtractSocialMedia) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("社媒链接自动拆出独立素材")
                                    .font(MobileTheme.text(.body, weight: .medium))
                                Text("将帖子内的图片与视频同步存为独立素材并保留来源")
                                    .font(MobileTheme.text(.caption))
                                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                            }
                        }
                        .tint(MobileTheme.accent(for: colorScheme, source: store.accentSource))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            MobileTheme.surfaceElevated(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                                .strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: MobileTheme.hairlineWidth)
                        )

                        Button {
                            Task {
                                let ok = await store.captureURLOrShareText(
                                    rawLinkText,
                                    notes: notesText,
                                    tags: parsedTags,
                                    targetFolderID: selectedFolderID,
                                    autoExtractSocialMedia: autoExtractSocialMedia
                                )
                                if ok { dismiss() }
                            }
                        } label: {
                            HStack {
                                if store.isIngesting {
                                    ProgressView()
                                        .tint(.white)
                                } else {
                                    Image(systemName: "plus.circle.fill")
                                }
                                Text(store.isIngesting ? "正在采集与解析…" : "收藏链接 / 文本")
                                    .font(.system(size: 14.5, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(
                                MobileTheme.accentButtonFill(for: colorScheme),
                                in: RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                            )
                        }
                        .buttonStyle(MobileTactileButtonStyle())
                        .disabled(rawLinkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.isIngesting)
                    }
                    .id("capture-link-section")
                }
                .padding(16)
                }
                .charkleDismissKeyboardOnScroll()
                .background(MobileTheme.galleryGround(for: colorScheme))
                .navigationTitle("采集素材")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                }
                .onAppear {
                    guard !hasInitializedFolder else { return }
                    hasInitializedFolder = true
                    selectedFolderID = store.activeFolderIDForCapture
                }
                .task {
                    guard !hasAppliedInitialFocus else { return }
                    hasAppliedInitialFocus = true
                    switch initialFocus {
                    case .general:
                        break
                    case .photos:
                        try? await Task.sleep(for: .milliseconds(120))
                        guard !Task.isCancelled else { return }
                        isPhotosPickerPresented = true
                    case .link:
                        try? await Task.sleep(for: .milliseconds(140))
                        guard !Task.isCancelled else { return }
                        withAnimation(MobileMotion.settleStrong) {
                            scrollProxy.scrollTo("capture-link-section", anchor: .top)
                        }
                        isLinkFieldFocused = true
                    }
                }
                .photosPicker(
                    isPresented: $isPhotosPickerPresented,
                    selection: $photoItems,
                    maxSelectionCount: 20,
                    matching: .any(of: [.images, .videos])
                )
                .onChange(of: photoItems) { _, items in
                guard !items.isEmpty else { return }
                Task { await importSelectedPhotos(items) }
            }
            .fileImporter(
                isPresented: $isFileImporterPresented,
                allowedContentTypes: [.image, .movie, .pdf, .plainText, .audio, .usdz, .data],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    importFiles(urls)
                case .failure(let error):
                    store.showToast("选择文件失败：\(error.localizedDescription)", tone: .error)
                }
            }
            .mobileLocalImportConfirmation($pendingFileImport)
            .fullScreenCover(isPresented: $isCameraPresented) {
                CameraCaptureView { image in
                    isCameraPresented = false
                    guard let image, let data = image.jpegData(compressionQuality: 0.92) else { return }
                    let name = "相机拍摄-\(Int(Date().timeIntervalSince1970)).jpg"
                    Task {
                        _ = await store.ingestInputs(
                            [.imageData(data, suggestedName: name, sourceURL: nil)],
                            targetFolderID: selectedFolderID,
                            tags: parsedTags
                        )
                        dismiss()
                    }
                }
                .ignoresSafeArea()
                }
            }
        }
    }

    private var parsedTags: [String] {
        let combined = (stagedTags + [tagsText])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        return TagAutocomplete.commitTags(
            selecting: nil,
            rawInput: combined,
            libraryTags: store.tagCounts
        )
    }

    private func appendStagedTags(_ tags: [String]) {
        let combined = (stagedTags + tags).joined(separator: ", ")
        stagedTags = TagAutocomplete.commitTags(
            selecting: nil,
            rawInput: combined,
            libraryTags: store.tagCounts
        )
    }

    private func destinationPill(title: String, id: UUID?) -> some View {
        let selected = selectedFolderID == id
        return Button {
            selectedFolderID = id
        } label: {
            Text(title)
                .font(MobileTheme.text(.body, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? .white : .primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    selected
                        ? MobileTheme.accentButtonFill(for: colorScheme, source: store.accentSource)
                        : MobileTheme.surfaceElevated(for: colorScheme),
                    in: Capsule()
                )
                .overlay(Capsule().strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: selected ? 0 : MobileTheme.hairlineWidth))
        }
        .buttonStyle(.plain)
    }

    private func importSelectedPhotos(_ items: [PhotosPickerItem]) async {
        var inputs: [CaptureInput] = []
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "CharklePhotoImports-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        var movieTempURLs: [URL] = []
        defer {
            try? FileManager.default.removeItem(at: tempDir)
            for movieURL in movieTempURLs {
                try? FileManager.default.removeItem(at: movieURL)
            }
        }

        for (index, item) in items.enumerated() {
            let isVideo = item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) })
            if isVideo {
                if let movie = try? await item.loadTransferable(type: TransferredMovieFile.self) {
                    movieTempURLs.append(movie.url)
                    inputs.append(.fileURL(movie.url))
                    continue
                }
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "mov"
                    let fileURL = tempDir.appending(path: "video-\(index + 1).\(ext)")
                    if (try? data.write(to: fileURL, options: .atomic)) != nil {
                        inputs.append(.fileURL(fileURL))
                    }
                }
            } else if let data = try? await item.loadTransferable(type: Data.self) {
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let name = "相册素材-\(Int(Date().timeIntervalSince1970))-\(index + 1).\(ext)"
                inputs.append(.imageData(data, suggestedName: name, sourceURL: nil))
            }
        }
        photoItems = []
        guard !inputs.isEmpty else {
            store.showToast("未能读取所选相册项目", tone: .warning)
            return
        }
        _ = await store.ingestInputs(inputs, targetFolderID: selectedFolderID, tags: parsedTags)
        dismiss()
    }

    private func importFiles(_ urls: [URL]) {
        let folderID = selectedFolderID
        let tags = parsedTags
        store.requestLocalImport(urls) { request in
            pendingFileImport = request
        } importFiles: { [store, dismiss] urls, mode in
            if await Self.ingestFiles(urls, mode: mode, folderID: folderID, tags: tags, store: store) {
                dismiss()
            }
        }
    }

    private static func ingestFiles(
        _ urls: [URL], mode: LocalImportMode, folderID: UUID?, tags: [String], store: MobileAppStore
    ) async -> Bool {
        let pureRefURLs = urls.filter { PureRefCodec.isPureRefFileURL($0) }
        let regularURLs = urls.filter { !PureRefCodec.isPureRefFileURL($0) }
        var didImportAny = false

        if !pureRefURLs.isEmpty {
            let results = await store.importPureRefScenes(urls: pureRefURLs, targetFolderID: folderID)
            didImportAny = didImportAny || !results.isEmpty
        }
        if !regularURLs.isEmpty {
            let inputs = regularURLs.map { CaptureInput.fileURL($0) }
            let imported = await store.ingestInputs(inputs, targetFolderID: folderID, tags: tags)
            if let move = await store.moveImportedFiles(regularURLs, mode: mode, created: imported) {
                store.showToast(move.message, tone: move.tone, lineLimit: nil)
            }
            didImportAny = didImportAny || !imported.isEmpty
        }
        return didImportAny
    }
}

extension View {
    func mobileLocalImportConfirmation(_ pending: Binding<MobileLocalImportRequest?>) -> some View {
        confirmationDialog(
            "要复制还是移动这 \(pending.wrappedValue?.fileCount ?? 0) 项？",
            isPresented: Binding(
                get: { pending.wrappedValue != nil },
                set: { if !$0 { pending.wrappedValue = nil } }
            ),
            titleVisibility: .visible,
            presenting: pending.wrappedValue
        ) { request in
            Button("复制") { Task { await request.run(.copy) } }
            Button("移动") { Task { await request.run(.move) } }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("移动会在导入成功并核对一致后，把原文件移到「最近删除」。")
        }
    }
}

/// Streams picked videos directly via `FileRepresentation` instead of buffering the entire video into RAM.
private nonisolated struct TransferredMovieFile: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let copyURL = FileManager.default.temporaryDirectory
                .appending(path: "CharklePickedVideo-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: copyURL)
            return Self(url: copyURL)
        }
    }
}

private struct CaptureSourceTileView: View {
    let icon: String
    let title: String
    let subtitle: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(MobileTheme.accent(for: colorScheme))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(MobileTheme.secondaryInk(for: colorScheme))
                    .lineLimit(1)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            MobileTheme.surfaceElevated(for: colorScheme),
            in: RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MobileTheme.Radius.cardOuter, style: .continuous)
                .strokeBorder(MobileTheme.hairline(for: colorScheme), lineWidth: MobileTheme.hairlineWidth)
        )
    }
}

private struct CameraCaptureView: UIViewControllerRepresentable {
    let onFinish: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onFinish: (UIImage?) -> Void

        init(onFinish: @escaping (UIImage?) -> Void) {
            self.onFinish = onFinish
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onFinish(nil)
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            let image = (info[.editedImage] ?? info[.originalImage]) as? UIImage
            onFinish(image)
        }
    }
}
