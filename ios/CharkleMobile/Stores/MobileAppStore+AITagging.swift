import CharkleCore
import Foundation
import UIKit

/// Result of an AI tagging batch (macOS `RetagBatchOutcome` parity, plus "nothing new to add").
enum MobileRetagOutcome: Equatable {
    case aiDisabled
    case needsSeedTags
    case cancelled(completed: Int, total: Int)
    case finished(succeeded: Int, unchanged: Int, failed: Int, total: Int, firstError: String?)
}

/// TypeSafe Jev closed-set tagging: configuration (API key only in this device's Keychain) and batch
/// retagging with the same gating, progress and cancellation as macOS `LibraryStore.retagAssetsWithCloudAI`.
extension MobileAppStore {
    var isEnrichingTags: Bool {
        enrichTotalCount > 0 || !enrichingAssetIDs.isEmpty
    }

    /// Closed-set tagging is ready only when TypeSafe and closed-set tagging are on and a key is stored.
    var canUseJevClosedSet: Bool {
        typeSafeConfig.enabled && typeSafeConfig.enableClosedSetTagging && hasStoredTypeSafeKey
    }

    var aiTaggingSettingsSummary: String {
        if typeSafeConfig.enabled && !hasStoredTypeSafeKey {
            return "已开启，但还没有保存 API 密钥"
        }
        if typeSafeConfig.enabled {
            var summary = "闭集打标已开启（\(typeSafeConfig.model)）"
            if typeSafeConfig.enableClosedSetTagging && typeSafeConfig.autoApplyHighConfidenceTags {
                summary += "，自动应用 ≥\(Int((typeSafeConfig.highConfidenceTagThreshold * 100).rounded()))%"
            }
            return summary
        }
        return isCloudAIProviderEnabled ? "使用云端 AI 打标，TypeSafe 未启用" : "未启用，点击配置闭集自动打标"
    }

    // MARK: - Configuration

    func loadTypeSafeState() async {
        typeSafeConfig = await engine.typeSafeConfig()
        hasStoredTypeSafeKey = await engine.hasStoredTypeSafeKey()
        isCloudAIProviderEnabled = (await engine.aiConfig()).provider != .disabled
    }

    /// `apiKey == nil` keeps the stored key; only `clearTypeSafeKey()` passes an empty string.
    @discardableResult
    func saveTypeSafeConfig(_ config: TypeSafeExperimentalConfig, apiKey: String?) async -> Bool {
        do {
            try await engine.saveTypeSafeConfig(config, apiKey: apiKey)
            await loadTypeSafeState()
            MobileHaptics.success()
            showToast("已保存 AI 与自动打标设置", tone: .success)
            return true
        } catch {
            MobileHaptics.error()
            showToast("保存失败：\(error.localizedDescription)", tone: .error)
            return false
        }
    }

    @discardableResult
    func clearTypeSafeKey() async -> Bool {
        do {
            try await engine.saveTypeSafeConfig(typeSafeConfig, apiKey: "")
            await loadTypeSafeState()
            MobileHaptics.warning()
            showToast("已清除本机保存的 TypeSafe 密钥", tone: .info)
            return true
        } catch {
            MobileHaptics.error()
            showToast("清除失败：\(error.localizedDescription)", tone: .error)
            return false
        }
    }

    func testTypeSafeConnection(config: TypeSafeExperimentalConfig, apiKey: String?) async -> Result<[TypeSafeModelInfo], Error> {
        isTestingTypeSafe = true
        defer { isTestingTypeSafe = false }
        do {
            let models = try await engine.testTypeSafeConnection(config: config, apiKey: apiKey)
            typeSafeModels = models
            return .success(models)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Retagging

    /// Tags assets with the configured engine. Gating matches macOS: a cloud vision provider, or TypeSafe +
    /// closed-set tagging + a stored key. Each asset is a separate request (4 at a time for Jev closed-set,
    /// 2 for cloud vision); the library updates as each finishes; a new batch cancels the previous one.
    /// `onStarted` runs only when the request passed validation and the batch is running.
    @discardableResult
    func retagAssets(_ ids: [UUID], onStarted: (() -> Void)? = nil) async -> MobileRetagOutcome {
        var seen = Set<UUID>()
        let targets = ids.filter { id in
            guard seen.insert(id).inserted else { return false }
            return liveAsset(id: id)?.isTrashed != true
        }
        guard !targets.isEmpty else {
            showToast("没有可打标的素材（回收站中的素材不会打标）", tone: .warning)
            return .finished(succeeded: 0, unchanged: 0, failed: 0, total: 0, firstError: nil)
        }

        await loadTypeSafeState()
        let useJev = canUseJevClosedSet
        guard isCloudAIProviderEnabled || useJev else {
            presentRetagOutcome(.aiDisabled)
            return .aiDisabled
        }
        // Closed-set tagging only picks from tags the library already has.
        if useJev && !isCloudAIProviderEnabled && tagCounts.isEmpty {
            presentRetagOutcome(.needsSeedTags)
            return .needsSeedTags
        }

        let needsDescription = isCloudAIProviderEnabled && targets.contains { id in
            (liveAsset(id: id)?.aiDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
        }
        let engineLabel = useJev ? (needsDescription ? "Jev 闭集 + 云端描述" : "Jev 闭集打标") : "云端 AI 打标"

        retagTask?.cancel()
        let batchID = UUID()
        activeRetagBatchID = batchID
        let engine = self.engine
        let task = Task<MobileRetagOutcome, Never> { @MainActor in
            let total = targets.count
            enrichingAssetIDs = Set(targets)
            enrichCompletedCount = 0
            enrichTotalCount = total
            enrichEngineLabel = engineLabel
            // Short background time so a batch in flight can finish; on expiry the batch stops and keeps
            // what was already tagged.
            var backgroundTaskID = UIBackgroundTaskIdentifier.invalid
            backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "charkle.retag") {
                MainActor.assumeIsolated {
                    if self.activeRetagBatchID == batchID {
                        self.cancelRetagging()
                    }
                }
            }
            defer {
                if backgroundTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(backgroundTaskID)
                }
                if activeRetagBatchID == batchID {
                    enrichingAssetIDs.removeAll()
                    enrichCompletedCount = 0
                    enrichTotalCount = 0
                    enrichEngineLabel = ""
                    retagTask = nil
                    activeRetagBatchID = nil
                }
            }

            let concurrency = min(useJev ? 4 : 2, total)
            var succeeded = 0
            var unchanged = 0
            var failed = 0
            var firstError: String?

            await withTaskGroup(of: (UUID, Result<[AssetRecord], Error>).self) { group in
                var nextIndex = 0
                func enqueueNext() {
                    guard !Task.isCancelled, nextIndex < total else { return }
                    let assetID = targets[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        do {
                            return (assetID, .success(try await engine.enrichAssetsWithCloudAI(ids: [assetID])))
                        } catch {
                            return (assetID, .failure(error))
                        }
                    }
                }
                for _ in 0..<concurrency {
                    enqueueNext()
                }
                while let (assetID, result) = await group.next() {
                    if activeRetagBatchID == batchID {
                        enrichingAssetIDs.remove(assetID)
                        enrichCompletedCount += 1
                    }
                    switch result {
                    case .success(let updated):
                        if updated.isEmpty {
                            // Nothing new to add is not a failure (all matching tags already present).
                            unchanged += 1
                        } else {
                            succeeded += 1
                            for item in updated {
                                applyHydratedAsset(item)
                            }
                        }
                    case .failure(let error):
                        if !(error is CancellationError) {
                            failed += 1
                            if firstError == nil {
                                firstError = error.localizedDescription
                            }
                        }
                    }
                    enqueueNext()
                }
            }

            tagCounts = (try? await engine.fetchTagCounts()) ?? tagCounts
            if succeeded > 0 && hasConnectedCloudBackend {
                Task { await self.syncNow(quiet: true) }
            }
            if Task.isCancelled {
                return .cancelled(completed: succeeded + unchanged, total: total)
            }
            return .finished(succeeded: succeeded, unchanged: unchanged, failed: failed, total: total, firstError: firstError)
        }
        retagTask = task
        onStarted?()
        let outcome = await task.value
        presentRetagOutcome(outcome)
        return outcome
    }

    func cancelRetagging() {
        retagTask?.cancel()
    }

    func presentRetagOutcome(_ outcome: MobileRetagOutcome) {
        switch outcome {
        case .aiDisabled:
            MobileHaptics.warning()
            showToast("请先在「设置 → AI 与自动打标」中开启并配置密钥", tone: .warning, actionTitle: "去设置") { [weak self] in
                self?.requestedSettingsRoute = .aiTagging
            }
        case .needsSeedTags:
            MobileHaptics.warning()
            showToast("素材库还没有可用的标签，请先手动为几张素材打上常用标签，闭集打标会从中挑选", tone: .warning)
        case .cancelled(let completed, let total):
            showToast("已停止 AI 打标（已完成 \(completed)/\(total)）", tone: .info)
        case .finished(let succeeded, let unchanged, let failed, let total, let firstError):
            guard total > 0 else { return }
            if failed == 0 && succeeded == 0 {
                showToast("没有可补充的新标签", tone: .info)
            } else if failed == 0 {
                MobileHaptics.success()
                let tail = unchanged > 0 ? "，\(unchanged) 项无新标签" : ""
                showToast("已为 \(succeeded) 项素材补充标签\(tail)", tone: .success)
            } else if succeeded == 0 && unchanged == 0 {
                MobileHaptics.error()
                showToast("AI 打标失败：\(firstError ?? "请检查网络或密钥")", tone: .error)
            } else {
                MobileHaptics.warning()
                showToast("已完成 \(succeeded + unchanged) 项，\(failed) 项失败：\(firstError ?? "请稍后重试")", tone: .warning)
            }
        }
    }
}
