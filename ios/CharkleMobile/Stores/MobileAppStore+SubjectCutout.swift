import CharkleCore
import Foundation
import UIKit
import UniformTypeIdentifiers

nonisolated struct SubjectCutoutBatchOutcome: Sendable {
    var succeededCount = 0
    var skippedCount = 0
    var missingCount = 0
    var noSubjectCount = 0
    var unavailableCount = 0
    var failedCount = 0
    var wasCancelled = false
    var newPrimaryAsset: AssetRecord?
    var savedRequestIDs: Set<UUID> = []
}

private nonisolated enum SubjectCutoutItemResult: Sendable {
    case extracted(SubjectCutoutOutput)
    case skipped, noSubject, unavailable, failed, cancelled

    static func extract(
        using engine: any CharkleEngineProtocol,
        id: UUID,
        mode: SubjectCutoutMode
    ) async -> Self {
        do {
            try Task.checkCancellation()
            return .extracted(try await engine.extractSubjectCutout(assetID: id, mode: mode))
        } catch is CancellationError where Task.isCancelled {
            return .cancelled
        } catch SubjectCutoutError.unsupportedAsset {
            return .skipped
        } catch SubjectCutoutError.noSubjectDetected {
            return .noSubject
        } catch SubjectCutoutError.sourceUnavailable {
            return .unavailable
        } catch {
            return .failed
        }
    }
}

extension MobileAppStore {
    func cancelSubjectCutouts() {
        guard canCancelSubjectCutouts else { return }
        canCancelSubjectCutouts = false
        subjectCutoutTask?.cancel()
    }

    @discardableResult
    func extractSubjectCutouts(ids: [UUID], mode: SubjectCutoutMode) async -> SubjectCutoutBatchOutcome {
        guard subjectCutoutTask == nil, !Task.isCancelled else { return SubjectCutoutBatchOutcome() }
        let requestedIDs = CustomAssetOrderEngine.normalize(ids)
        guard !requestedIDs.isEmpty else {
            showToast("没有可操作的素材", tone: .warning)
            return SubjectCutoutBatchOutcome()
        }

        cutoutAssetIDs = Set(requestedIDs)
        canCancelSubjectCutouts = true
        let task = Task { await runSubjectCutouts(ids: requestedIDs, mode: mode) }
        subjectCutoutTask = task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func runSubjectCutouts(ids: [UUID], mode: SubjectCutoutMode) async -> SubjectCutoutBatchOutcome {
        let progressDelay = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.showsSubjectCutoutProgress = true
        }
        defer {
            progressDelay.cancel()
            cutoutAssetIDs.removeAll()
            cutoutCompletedCount = 0
            cutoutTotalCount = 0
            showsSubjectCutoutProgress = false
            canCancelSubjectCutouts = false
            subjectCutoutTask = nil
        }

        var outcome = SubjectCutoutBatchOutcome()
        // Index visible records once so resolving a large multi-selection stays linear.
        let visibleByID = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })
        var seen = Set<UUID>()
        var eligibleIDs: [UUID] = []
        var requestsBySource: [UUID: [UUID]] = [:]
        for id in ids {
            guard !Task.isCancelled else { break }
            let record: AssetRecord?
            if let visible = visibleByID[id] {
                record = visible
            } else {
                do {
                    record = try await engine.fetchAsset(id: id)
                } catch is CancellationError where Task.isCancelled {
                    break
                } catch {
                    outcome.failedCount += 1
                    continue
                }
            }
            guard let record else {
                outcome.missingCount += 1
                continue
            }
            let target = record.isTrashed ? record : primaryVersionAsset(for: record)
            let isFirstRequest = seen.insert(target.id).inserted
            if target.supportsSubjectCutout {
                requestsBySource[target.id, default: []].append(id)
                if isFirstRequest { eligibleIDs.append(target.id) }
            } else if isFirstRequest {
                outcome.skippedCount += 1
            }
        }

        let requestedCount = seen.count + outcome.missingCount + outcome.failedCount
        if mode == .copyToPasteboard && requestedCount > 1 && !Task.isCancelled {
            showToast("每次只能拷贝一项透明主体", tone: .warning)
            return outcome
        }

        cutoutTotalCount = eligibleIDs.count
        if requestedCount > 1 && !eligibleIDs.isEmpty {
            progressDelay.cancel()
            showsSubjectCutoutProgress = true
        }
        var saved: [SubjectCutoutOutput] = []
        if !eligibleIDs.isEmpty && !Task.isCancelled {
            cutoutAssetIDs = Set(eligibleIDs)
            let engine = self.engine
            let lease = mode == .copyToPasteboard ? nil : engine.leaseOriginals(for: cutoutAssetIDs)
            defer { withExtendedLifetime(lease) {} }
            await withTaskGroup(of: SubjectCutoutItemResult.self) { group in
                var pending = eligibleIDs.makeIterator()
                for _ in 0..<min(2, eligibleIDs.count) {
                    guard let id = pending.next() else { break }
                    _ = group.addTaskUnlessCancelled {
                        await SubjectCutoutItemResult.extract(using: engine, id: id, mode: mode)
                    }
                }

                for await result in group {
                    switch result {
                    case .extracted(let output):
                        if mode == .copyToPasteboard, let data = output.pngData {
                            // Cancellation must never replace a newer clipboard item.
                            guard !Task.isCancelled else { continue }
                            UIPasteboard.general.setData(data, forPasteboardType: UTType.png.identifier)
                            outcome.succeededCount += 1
                        } else if output.createdAsset != nil && mode != .copyToPasteboard {
                            saved.append(output)
                            outcome.succeededCount += 1
                            outcome.savedRequestIDs.formUnion(requestsBySource[output.sourceAssetID] ?? [])
                        } else {
                            outcome.failedCount += 1
                        }
                    case .skipped: outcome.skippedCount += 1
                    case .noSubject: outcome.noSubjectCount += 1
                    case .unavailable: outcome.unavailableCount += 1
                    case .failed: outcome.failedCount += 1
                    case .cancelled: continue
                    }
                    cutoutCompletedCount += 1
                    if let id = pending.next() {
                        _ = group.addTaskUnlessCancelled {
                            await SubjectCutoutItemResult.extract(using: engine, id: id, mode: mode)
                        }
                    }
                }
            }
        }

        canCancelSubjectCutouts = false
        outcome.wasCancelled = Task.isCancelled
        if !saved.isEmpty {
            if mode == .standaloneTrimmed || mode == .standaloneFullCanvas {
                insertSubjectCutoutsInCustomOrder(saved)
            }
            // Already committed results must become visible even when the batch task is cancelled.
            await Task { await reloadAll() }.value
        }
        if !outcome.wasCancelled, mode == .newVersion, requestedCount == 1,
           let output = saved.first, !output.keptPinnedPrimary {
            outcome.newPrimaryAsset = output.createdAsset
        }

        presentSubjectCutoutOutcome(outcome, mode: mode, requestedCount: requestedCount, saved: saved.first)
        return outcome
    }

    private func insertSubjectCutoutsInCustomOrder(_ outputs: [SubjectCutoutOutput]) {
        guard criteria.sortBy == .custom else { return }
        let newIDBySource = Dictionary(uniqueKeysWithValues: outputs.compactMap { output in
            output.createdAsset.map { (output.sourceAssetID, $0.id) }
        })
        let ranked = Set(customAssetOrder)
        let unranked = allActiveRepresentatives.map(\.id).filter { !ranked.contains($0) }
        let order = (unranked + customAssetOrder).flatMap { id in
            if let newID = newIDBySource[id] { [id, newID] } else { [id] }
        }
        guard order.count > unranked.count + customAssetOrder.count else { return }
        customAssetOrder = order
        persistCustomAssetOrder(order)
    }

    private func presentSubjectCutoutOutcome(
        _ outcome: SubjectCutoutBatchOutcome,
        mode: SubjectCutoutMode,
        requestedCount: Int,
        saved: SubjectCutoutOutput?
    ) {
        if outcome.wasCancelled {
            showToast("已停止提取主体（已完成 \(cutoutCompletedCount)/\(cutoutTotalCount) 项）")
            return
        }

        let skipped = outcome.skippedCount > 0 ? "（已跳过 \(outcome.skippedCount) 项非静态图片）" : ""
        let issueCount = outcome.noSubjectCount + outcome.unavailableCount + outcome.failedCount + outcome.missingCount
        if outcome.succeededCount > 0 && issueCount == 0 {
            MobileHaptics.success()
            let message: String
            if mode == .copyToPasteboard {
                message = "已拷贝透明主体"
            } else if requestedCount == 1, mode == .newVersion {
                let version = saved?.versionNumber.map { " (v\($0))" } ?? ""
                message = saved?.keptPinnedPrimary == true
                    ? "已存为新版本\(version)（主版本保持锁定）"
                    : "已将透明主体存为新版本\(version)"
            } else if requestedCount == 1, let asset = saved?.createdAsset {
                message = "已提取透明主体「\(asset.title)」"
            } else {
                message = "已提取 \(outcome.succeededCount) 项透明主体" + skipped
            }
            showToast(message, tone: .success)
            return
        }

        MobileHaptics.warning()
        let message: String
        if issueCount == 0 {
            message = "没有可提取主体的静态图片" + skipped
        } else if requestedCount == 1 && outcome.noSubjectCount == 1 {
            message = "未识别到清晰主体，未生成新素材"
        } else if requestedCount == 1 && outcome.unavailableCount == 1 {
            message = "原文件不可用，请确认文件位置或同步连接后重试"
        } else if requestedCount == 1 && outcome.missingCount == 1 {
            message = "素材已不存在，可能已在其他设备上删除"
        } else if requestedCount == 1 && outcome.failedCount == 1 {
            message = "提取主体失败，请重试"
        } else {
            var parts = ["已提取 \(outcome.succeededCount) 项透明主体"]
            if outcome.noSubjectCount > 0 { parts.append("\(outcome.noSubjectCount) 项未识别到主体") }
            if outcome.unavailableCount > 0 { parts.append("\(outcome.unavailableCount) 项原文件不可用") }
            if outcome.failedCount > 0 { parts.append("\(outcome.failedCount) 项失败") }
            if outcome.missingCount > 0 { parts.append("\(outcome.missingCount) 项已不存在") }
            message = parts.joined(separator: "，") + skipped
        }
        showToast(message, tone: .warning, lineLimit: requestedCount > 1 ? nil : 2)
    }
}
