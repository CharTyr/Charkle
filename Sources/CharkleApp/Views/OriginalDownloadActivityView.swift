import SwiftUI

struct OriginalDownloadActivityView: View {
    let center: OriginalDownloadCenter
    let onSelect: ([UUID]) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: Set<UUID> = []

    var body: some View {
        VStack(spacing: 8) {
            ForEach(center.batches) { batch in
                if batch.isActive {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        card(batch, now: context.date)
                    }
                } else {
                    card(batch, now: .now)
                }
            }
        }
        .frame(maxWidth: 440)
        .animation(
            CharkleMotion.accessible(CharkleMotion.enterSm, reduced: reduceMotion),
            value: center.batches.map(\.id)
        )
    }

    private func card(_ batch: OriginalDownloadCenter.Batch, now: Date) -> some View {
        let hasBytes = batch.items.contains { $0.receivedByteProgress }
        let total = batch.items.reduce(Int64(0)) { $0 + $1.totalBytes }
        let transferred = batch.items.reduce(Int64(0)) { $0 + $1.bytes }
        let useBytes = hasBytes && batch.items.allSatisfy { $0.totalBytes > 0 }
        let completed = "\(batch.completed)/\(batch.items.count) 项"
        let separator = batch.source == .subjectCutout ? "；" : " · "
        let summary = if useBytes {
            "\(completed)\(separator)\(formatBytes(transferred)) / \(formatBytes(total))"
        } else if hasBytes {
            "\(completed)\(separator)已下载 \(formatBytes(transferred))"
        } else {
            completed
        }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(batch.source.rawValue, systemImage: "arrow.down.circle")
                    .font(CharkleTheme.text(.body, weight: .semibold))
                Spacer()
                if batch.hasPendingDownloads {
                    Button("取消") { center.cancel(batch.id) }
                        .buttonStyle(CharkleButtonStyle(.subtle, size: .xs))
                } else if !batch.isActive {
                    Button {
                        center.dismiss(batch.id)
                        expanded.remove(batch.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(CharkleButtonStyle(.subtle, size: .icon, iconDimension: 24))
                    .accessibilityLabel("关闭下载活动")
                }
            }

            ProgressView(value: useBytes ? Double(min(transferred, total)) : Double(batch.completed),
                         total: useBytes ? Double(total) : Double(batch.items.count))
                .accessibilityLabel("原文件下载进度")
            HStack {
                Text(summary)
                Spacer()
                if batch.awaitingDelivery, !batch.hasPendingDownloads {
                    Text("正在交付原文件…")
                } else if batch.hasPendingDownloads, hasBytes, transferred > 0 {
                    let rate = Double(transferred) / max(1, now.timeIntervalSince(batch.startedAt))
                    if useBytes, total > transferred {
                        let remainingSeconds = Double(total - transferred) / rate
                        Text("\(formatBytes(Int64(rate)))/s，约 \(Self.formatDuration(remainingSeconds))")
                    } else {
                        Text("\(formatBytes(Int64(rate)))/s")
                    }
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            ForEach(batch.activeItems) { item in
                HStack(spacing: 10) {
                    Text(item.file.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if item.receivedByteProgress, item.totalBytes > 0 {
                        ProgressView(value: Double(min(item.bytes, item.totalBytes)), total: Double(item.totalBytes))
                            .frame(width: 82)
                    } else {
                        ProgressView().controlSize(.mini)
                        if let start = item.startedAt {
                            Text(Self.formatDuration(now.timeIntervalSince(start)))
                        }
                    }
                }
                .font(.caption)
            }

            if !batch.failedItems.isEmpty {
                detailRows(batch.failedItems)
                HStack(spacing: 8) {
                    if batch.failedItems.contains(where: \.canRetryDownload) {
                        Button("重试失败项") {
                            expanded.remove(batch.id)
                            center.retry(batch.id)
                        }
                        .buttonStyle(CharkleButtonStyle(.accent, size: .xs))
                        .disabled(batch.isActive)
                    }
                    Button("在画廊中选中失败项") { onSelect(batch.failedItems.map(\.id)) }
                        .buttonStyle(CharkleButtonStyle(.standard, size: .xs))
                }
            }

            CharkleDisclosureGroup(isExpanded: Binding(
                get: { expanded.contains(batch.id) },
                set: { if $0 { expanded.insert(batch.id) } else { expanded.remove(batch.id) } }
            )) {
                detailRows(batch.items)
            } label: {
                Text("下载明细")
            }
            .font(.caption)
        }
        .padding(12)
        .charkleLiquidGlass(.regular, in: RoundedRectangle(
            cornerRadius: CharkleTheme.Radius.popoverOuter, style: .continuous
        ))
        .transition(CharkleMotion.originTransition(anchor: .bottom, scale: 0.98, reduced: reduceMotion))
    }

    private func detailRows(_ items: [OriginalDownloadCenter.Item]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(items) { item in
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.file.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(status(of: item)).foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    .font(.caption)
                }
            }
        }
        .frame(maxHeight: CGFloat(min(items.count, 6) * 23))
    }

    private func status(of item: OriginalDownloadCenter.Item) -> String {
        switch item.delivery {
        case .writeFailed(let reason): return "写入失败（\(reason)）"
        case .savedWithDifferentName(let reason): return reason
        case .timedOut: return "交付超时"
        case .cancelled: return "已取消"
        case .delivered: return "已交付"
        case .failed, nil: break
        }
        return switch item.status {
        case .waiting: "等待"
        case .downloading: "下载中"
        case .completed: "已下载"
        case .failed(let reason): "失败（\(reason)）"
        case .cancelled: "已取消"
        }
    }

    /// Formats elapsed or remaining durations in Chinese independent of the system locale.
    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds.rounded(.down) : 0))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            if minutes > 0 { return "\(hours) 小时 \(minutes) 分" }
            if secs > 0 { return "\(hours) 小时 \(secs) 秒" }
            return "\(hours) 小时"
        }
        if minutes > 0 {
            if secs > 0 { return "\(minutes) 分 \(secs) 秒" }
            return "\(minutes) 分"
        }
        return "\(secs) 秒"
    }

    private func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
