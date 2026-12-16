// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 书架顶部轻量下载状态条：仅在存在进行中、排队中或失败任务时显示，点击直达下载队列面板。
struct DownloadQueueBanner: View {
    @ObservedObject var queue: DownloadQueue
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                if queue.runningCount > 0 {
                    ProgressView()
                        .controlSize(.small)
                        .tint(NoveliaStyle.brandGreen)
                } else if queue.failedCount > 0 {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(NoveliaStyle.warning)
                } else {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(NoveliaStyle.brandGreen)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(queue.bannerSummary)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(NoveliaStyle.ink)
                        .lineLimit(1)
                    if let current = queue.activeItems.first(where: { $0.status == .running }) ?? queue.activeItems.first {
                        Text("\(current.title) · \(current.detailText)")
                            .font(NoveliaStyle.fontCaption)
                            .foregroundStyle(NoveliaStyle.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                Text("查看队列")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.brandGreen)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(NoveliaStyle.muted.opacity(0.6))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("下载队列：\(queue.bannerSummary)")
        .accessibilityIdentifier("download-queue-banner")
    }
}

/// 统一下载队列面板：集中展示网络小说整本、文库分卷与离线章节缓存的排队、进度、取消与重试。
struct DownloadQueueView: View {
    @EnvironmentObject private var queue: DownloadQueue
    @State private var confirmsCancelAll = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if queue.items.isEmpty {
                    emptyState
                } else {
                    summaryCard
                    if !queue.activeItems.isEmpty {
                        sectionHeader("进行中与排队", count: queue.activeItems.count)
                        ForEach(queue.activeItems) { item in
                            queueRow(item)
                        }
                    }
                    if !queue.failedItems.isEmpty {
                        sectionHeader("下载失败", count: queue.failedItems.count)
                        ForEach(queue.failedItems) { item in
                            queueRow(item)
                        }
                    }
                    if !queue.completedItems.isEmpty {
                        sectionHeader("已完成与已取消", count: queue.completedItems.count)
                        ForEach(queue.completedItems) { item in
                            queueRow(item)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 28)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle("下载队列")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .compatTopBarTrailing) {
                if !queue.items.isEmpty {
                    Menu {
                        if queue.activeCount > 0 {
                            Button(role: .destructive) { confirmsCancelAll = true } label: {
                                Label("全部取消（\(queue.activeCount)）", systemImage: "stop.circle")
                            }
                        }
                        if !queue.completedItems.isEmpty || !queue.failedItems.isEmpty {
                            Button { queue.clearFinished() } label: {
                                Label("清空已结束记录", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("下载队列操作")
                }
            }
        }
        .alert("取消全部进行中与排队任务？", isPresented: $confirmsCancelAll) {
            Button("全部取消", role: .destructive) { queue.cancelAllActive() }
            Button("保留", role: .cancel) {}
        } message: {
            Text("已下载完成入库的书籍与已缓存的章节会保留，尚未完成的任务将停止。")
        }
    }

    private var summaryCard: some View {
        HStack(spacing: 0) {
            summaryMetric(value: "\(queue.runningCount)", label: "下载中", tint: NoveliaStyle.brandGreen)
            summaryDivider
            summaryMetric(value: "\(queue.queuedCount)", label: "排队中", tint: NoveliaStyle.ink)
            summaryDivider
            summaryMetric(value: "\(queue.failedCount)", label: "失败", tint: queue.failedCount > 0 ? NoveliaStyle.danger : NoveliaStyle.muted)
            summaryDivider
            summaryMetric(value: "\(queue.completedItems.filter { $0.status == .completed }.count)", label: "已完成", tint: NoveliaStyle.muted)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    private func summaryMetric(value: String, label: String, tint: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
            Text(label)
                .font(NoveliaStyle.fontCaption)
                .foregroundStyle(NoveliaStyle.muted)
        }
        .frame(maxWidth: .infinity)
    }

    private var summaryDivider: some View {
        Rectangle()
            .fill(NoveliaStyle.hairline)
            .frame(width: 0.75, height: 24)
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(NoveliaStyle.muted)
            Spacer()
            Text("\(count) 项")
                .font(NoveliaStyle.fontCaption)
                .monospacedDigit()
                .foregroundStyle(NoveliaStyle.muted.opacity(0.85))
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    private func queueRow(_ item: DownloadQueueItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.kind.badgeTitle)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(kindTint(item.kind))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(kindTint(item.kind).opacity(0.12), in: Capsule())
                        Text(item.subtitle)
                            .font(NoveliaStyle.fontCaption)
                            .foregroundStyle(NoveliaStyle.muted)
                            .lineLimit(1)
                    }
                    Text(item.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(NoveliaStyle.ink)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                actionButton(for: item)
            }

            if item.status == .running {
                if let fraction = item.fraction {
                    ProgressView(value: fraction)
                        .tint(NoveliaStyle.brandGreen)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .tint(NoveliaStyle.brandGreen)
                }
            }

            Text(item.detailText)
                .font(NoveliaStyle.fontCaption)
                .foregroundStyle(statusTextColor(item.status))
                .lineLimit(2)
        }
        .padding(13)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusMedium)
        .contextMenu {
            if item.status.isActive {
                Button(role: .destructive) { queue.cancel(id: item.id) } label: {
                    Label("取消任务", systemImage: "xmark.circle")
                }
            } else {
                if item.canRetry {
                    Button { _ = queue.retry(id: item.id) } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                    }
                }
                Button(role: .destructive) { queue.remove(id: item.id) } label: {
                    Label("移除记录", systemImage: "trash")
                }
            }
        }
    }

    @ViewBuilder
    private func actionButton(for item: DownloadQueueItem) -> some View {
        switch item.status {
        case .queued, .running:
            Button {
                queue.cancel(id: item.id)
            } label: {
                Text("取消")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.danger)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(NoveliaStyle.danger.opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消下载：\(item.title)")
        case .failed, .cancelled:
            if item.canRetry {
                Button {
                    _ = queue.retry(id: item.id)
                } label: {
                    Text("重试")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NoveliaStyle.brandGreen)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(NoveliaStyle.brandGreen.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重试下载：\(item.title)")
            }
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(NoveliaStyle.brandGreen)
                .accessibilityLabel("已完成")
        }
    }

    private func kindTint(_ kind: DownloadQueueTaskKind) -> Color {
        switch kind {
        case .webNovel: NoveliaStyle.brandGreen
        case .wenkuVolume: Color(red: 0.25, green: 0.48, blue: 0.72)
        case .offlineChapters: Color(red: 0.56, green: 0.39, blue: 0.66)
        }
    }

    private func statusTextColor(_ status: DownloadQueueStatus) -> Color {
        switch status {
        case .failed: NoveliaStyle.danger
        case .completed: NoveliaStyle.brandGreen
        case .queued, .running, .cancelled: NoveliaStyle.muted
        }
    }

    private var emptyState: some View {
        CompatUnavailable {
            Label("暂无下载任务", systemImage: "arrow.down.circle")
        } description: {
            Text("下载网络小说整本、文库分卷或批量缓存离线章节时，会在此统一排队并显示实时进度。")
        }
        .padding(.vertical, 36)
    }
}
