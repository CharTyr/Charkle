import AppKit
import CharkleCanvas
import CharkleCore

public nonisolated struct SubjectCutoutBatchOutcome: Sendable, Equatable {
    public let mode: SubjectCutoutMode
    public let totalRequested: Int
    public let eligibleCount: Int
    public let skippedUnsupportedCount: Int
    public fileprivate(set) var succeededCount = 0
    public fileprivate(set) var noSubjectCount = 0
    public fileprivate(set) var sourceUnavailableCount = 0
    public fileprivate(set) var failedCount = 0
    public fileprivate(set) var cancelled = false
    public fileprivate(set) var createdAssets: [AssetRecord] = []
    public fileprivate(set) var latestVersionNumber: Int?
    public fileprivate(set) var keptPinnedPrimary = false
    public fileprivate(set) var firstError: String?

    fileprivate var completedCount: Int {
        succeededCount + noSubjectCount + sourceUnavailableCount + failedCount
    }

    public var toast: (message: String, tone: ToastTone) {
        if cancelled {
            let total = mode == .copyToPasteboard ? min(1, eligibleCount) : eligibleCount
            return ("已停止提取主体（已完成 \(completedCount)/\(total) 项）", .neutral)
        }
        if let firstError, completedCount == 0 {
            return (firstError, .warning)
        }
        if totalRequested == 1, succeededCount == 1 {
            switch mode {
            case .copyToPasteboard:
                return ("已拷贝透明主体", .success)
            case .standaloneTrimmed, .standaloneFullCanvas:
                if let created = createdAssets.first {
                    return ("已提取透明主体「\(created.title)」", .success)
                }
            case .newVersion:
                if let version = latestVersionNumber {
                    let message = keptPinnedPrimary
                        ? "已存为新版本 (v\(version))（主版本保持锁定）"
                        : "已将透明主体存为新版本 (v\(version))"
                    return (message, .success)
                }
            }
        }
        if totalRequested == 1, noSubjectCount == 1 {
            return ("未识别到清晰主体，未生成新素材", .warning)
        }
        let skipped = skippedUnsupportedCount > 0 ? "已跳过 \(skippedUnsupportedCount) 项非静态图片" : nil
        if succeededCount > 0, succeededCount == completedCount {
            let suffix = skipped.map { "（\($0)）" } ?? ""
            return ("已提取 \(succeededCount) 项透明主体\(suffix)", .success)
        }
        let details = [
            noSubjectCount > 0 ? "\(noSubjectCount) 项未识别到清晰主体" : nil,
            sourceUnavailableCount > 0 ? "\(sourceUnavailableCount) 项原文件不可用" : nil,
            failedCount > 0 ? "\(failedCount) 项提取失败" : nil,
            skipped
        ].compactMap { $0 }
        guard !details.isEmpty else { return ("没有可提取主体的静态图片", .warning) }
        let summary = (["已提取 \(succeededCount) 项透明主体"] + details).joined(separator: "；")
        return (summary, .warning)
    }
}

extension LibraryStore {
    public func cancelSubjectCutouts() {
        subjectCutoutTask?.cancel()
        subjectCutoutDownload?.cancel()
    }

    public func extractSubjectCutouts(ids: [UUID], mode: SubjectCutoutMode) async -> SubjectCutoutBatchOutcome {
        await extractSubjectCutouts(ids: ids, mode: mode, preferStackPrimary: true)
    }

    func extractSubjectCutouts(
        ids: [UUID], mode: SubjectCutoutMode, preferStackPrimary: Bool
    ) async -> SubjectCutoutBatchOutcome {
        var seen = Set<UUID>()
        let resolved = preferStackPrimary ? deduplicatedPrimaryAssetIDs(for: ids) : ids.filter { seen.insert($0).inserted }
        let eligible = resolved.compactMap { allAssetsByID[$0] }.filter(\.supportsSubjectCutout)
        let initial = SubjectCutoutBatchOutcome(
            mode: mode, totalRequested: ids.count, eligibleCount: eligible.count,
            skippedUnsupportedCount: resolved.count - eligible.count
        )
        guard !eligible.isEmpty else { return initial }
        guard subjectCutoutTask == nil else {
            var busy = initial
            busy.firstError = "正在提取主体，请等待当前任务完成"
            return busy
        }

        let targets = mode == .copyToPasteboard ? Array(eligible.prefix(1)) : eligible
        cutoutTotalCount = targets.count
        cutoutCompletedCount = 0
        cutoutAssetIDs = Set(targets.map(\.id))
        let lease = mode == .copyToPasteboard ? nil : engine.leaseOriginals(for: cutoutAssetIDs)
        let task = Task {
            defer { withExtendedLifetime(lease) {} }
            return await runSubjectCutouts(targets, initial: initial)
        }
        subjectCutoutTask = task
        defer {
            subjectCutoutTask = nil
            subjectCutoutDownload = nil
            cutoutAssetIDs.removeAll()
            cutoutCompletedCount = 0
            cutoutTotalCount = 0
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func runSubjectCutouts(
        _ targets: [AssetRecord], initial: SubjectCutoutBatchOutcome
    ) async -> SubjectCutoutBatchOutcome {
        var outcome = initial
        if initial.mode == .copyToPasteboard, let asset = targets.first {
            do {
                try Task.checkCancellation()
                let result = try await engine.extractSubjectCutout(assetID: asset.id, mode: .copyToPasteboard)
                try Task.checkCancellation()
                let item = NSPasteboardItem()
                guard let pngData = result.pngData, item.setData(pngData, forType: .png) else {
                    throw SubjectCutoutError.processingFailed("无法准备透明主体图像")
                }
                cutoutPasteboard.clearContents()
                guard cutoutPasteboard.writeObjects([item]) else {
                    throw SubjectCutoutError.processingFailed("无法写入剪贴板")
                }
                outcome.succeededCount = 1
            } catch is CancellationError {
                outcome.cancelled = true
            } catch {
                if !Task.isCancelled { outcome.record(error) }
            }
        } else {
            let (cached, missing) = await Self.checkSubjectCutoutOriginals(targets, engine: engine)
            if !Task.isCancelled {
                let files = missing.map { OriginalDownloadCenter.File(id: $0.id, asset: $0) }
                let request = files.isEmpty ? nil : originalDownloads.start(files, source: .subjectCutout)
                subjectCutoutDownload = request
                let outputs = await processSubjectCutouts(cached: cached, request: request, outcome: &outcome)
                let orderedOutputs = targets.compactMap { outputs[$0.id] }
                outcome.createdAssets = orderedOutputs.compactMap(\.createdAsset)
                if !orderedOutputs.isEmpty {
                    if initial.mode != .newVersion { placeSubjectCutoutsAfterSources(orderedOutputs) }
                    await Task { await refreshAll() }.value
                }
            }
        }
        outcome.cancelled = outcome.cancelled || Task.isCancelled
        return outcome
    }

    @concurrent
    private static func checkSubjectCutoutOriginals(
        _ targets: [AssetRecord], engine: any CharkleEngineProtocol
    ) async -> (cached: [UUID], missing: [AssetRecord]) {
        var cached: [UUID] = []
        var missing: [AssetRecord] = []
        for asset in targets {
            guard !Task.isCancelled else { break }
            if engine.cachedOriginalURL(for: asset) != nil {
                cached.append(asset.id)
            } else {
                missing.append(asset)
            }
        }
        return (cached, missing)
    }

    private nonisolated enum CutoutEvent: Sendable {
        case ready(UUID)
        case unavailable(String)
        case extracted(Result<SubjectCutoutOutput, Error>)
    }

    private func processSubjectCutouts(
        cached: [UUID], request: OriginalDownloadCenter.Request?, outcome: inout SubjectCutoutBatchOutcome
    ) async -> [UUID: SubjectCutoutOutput] {
        let engine = self.engine
        let mode = outcome.mode
        return await withTaskCancellationHandler {
            await withTaskGroup(of: CutoutEvent.self) { group in
                var pendingCached = cached[...]
                var downloaded = ArraySlice<UUID>()
                var extracting = 0
                var outputs: [UUID: SubjectCutoutOutput] = [:]
                for (id, ticket) in request?.tickets ?? [:] {
                    group.addTask {
                        do {
                            _ = try await ticket.value()
                            return .ready(id)
                        } catch {
                            return .unavailable(error.localizedDescription)
                        }
                    }
                }
                while true {
                    while !Task.isCancelled, extracting < 3,
                          let id = downloaded.popFirst() ?? pendingCached.popFirst() {
                        extracting += 1
                        group.addTask {
                            do {
                                try Task.checkCancellation()
                                return .extracted(.success(try await engine.extractSubjectCutout(assetID: id, mode: mode)))
                            } catch {
                                return .extracted(.failure(error))
                            }
                        }
                    }
                    guard let event = await group.next() else { break }
                    switch event {
                    case .ready(let id):
                        downloaded.append(id)
                    case .unavailable(let message):
                        if !Task.isCancelled { outcome.record(SubjectCutoutError.sourceUnavailable(message)) }
                    case .extracted(let result):
                        extracting -= 1
                        switch result {
                        case .success(let output):
                            // A commit can finish just before cancellation reaches the child task.
                            outputs[output.sourceAssetID] = output
                            outcome.succeededCount += 1
                            if let version = output.versionNumber {
                                outcome.latestVersionNumber = max(outcome.latestVersionNumber ?? version, version)
                            }
                            outcome.keptPinnedPrimary = outcome.keptPinnedPrimary || output.keptPinnedPrimary
                        case .failure(let error):
                            if !(error is CancellationError) || !Task.isCancelled { outcome.record(error) }
                        }
                    }
                    cutoutCompletedCount = outcome.completedCount
                }
                return outputs
            }
        } onCancel: {
            request?.cancel()
        }
    }
}

private extension SubjectCutoutBatchOutcome {
    mutating func record(_ error: Error) {
        if firstError == nil { firstError = error.localizedDescription }
        switch error as? SubjectCutoutError {
        case .noSubjectDetected: noSubjectCount += 1
        case .sourceUnavailable: sourceUnavailableCount += 1
        default: failedCount += 1
        }
    }
}

extension AppCoordinatorStore {
    @discardableResult
    func extractSubjectCutouts(
        _ ids: [UUID], mode: SubjectCutoutMode, library: LibraryStore, previewing previewID: UUID? = nil,
        onPreviewAdvanced: @escaping () -> Void = {}
    ) -> Task<Void, Never> {
        Task {
            let outcome = await library.extractSubjectCutouts(ids: ids, mode: mode, preferStackPrimary: previewID == nil)
            let toast = outcome.toast
            showToast(toast.message, icon: SubjectCutoutMenu.symbol, tone: toast.tone)

            guard mode == .newVersion, !outcome.keptPinnedPrimary, let previewID, quickLookAssetID == previewID,
                  let created = outcome.createdAssets.first else { return }
            var playlist = quickLookPlaylist
            if let index = playlist.firstIndex(of: previewID) {
                playlist[index] = created.id
            } else {
                playlist.append(created.id)
            }
            onPreviewAdvanced()
            openQuickLook(assetID: created.id, playlist: playlist)
            if library.selectedAssetIDs == [previewID] { library.selectedAssetIDs = [created.id] }
            if focusedStageAssetID == previewID { focusedStageAssetID = created.id }
        }
    }
}
