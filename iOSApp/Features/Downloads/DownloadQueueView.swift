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
                    if let current = queue.activeItems.first {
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

/// 下载队列展示调度器的真实顺序。切换筛选时清空选择，避免操作隐藏的任务。
struct DownloadQueueView: View {
    @EnvironmentObject private var intake: WenkuEPUBIntake
    @EnvironmentObject private var queue: DownloadQueue
    @State private var tab: Tab = .all
    @State private var kind: DownloadQueueTaskKind?
    @State private var editing = false
    @State private var selected = Set<String>()
    @State private var detail: DownloadQueueItem?
    @State private var confirmation: Confirmation?

    private enum Tab: String, CaseIterable {
        case all = "全部", running = "下载中", queued = "等待", pending = "待确认", failed = "失败", history = "记录"

        func includes(_ status: DownloadQueueStatus) -> Bool {
            switch self {
            case .all: return true
            case .running: return status == .running || status == .importing
            case .pending: return status == .pendingIntake
            case .queued: return status == .queued
            case .failed: return status.isFailed
            case .history: return status == .completed || status == .cancelled
            }
        }
    }

    private struct Confirmation: Identifiable {
        let id = UUID()
        let tasks: [DownloadQueueItem]
        let removing: Bool
    }

    private func matches(_ item: DownloadQueueItem) -> Bool {
        (kind == nil || item.kind == kind) && tab.includes(item.status)
    }

    private var visible: [DownloadQueueItem] { queue.items.filter(matches) }
    private var visibleIDs: Set<String> { Set(visible.map(\.id)) }

    var body: some View {
        VStack(spacing: 0) {
            tabs
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let kind {
                        Button { self.kind = nil } label: {
                            Label(kind.badgeTitle, systemImage: "xmark.circle.fill")
                        }
                    }
                    scheduling
                    if let notice = queue.recoveryNotice {
                        Label(notice, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
                    }
                    if visible.isEmpty {
                        Text(queue.items.isEmpty ? "暂无下载任务" : "当前筛选下没有任务")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 80)
                    } else {
                        groups
                        Text("重启后恢复未完成的任务，失败项需手动重试。移除记录不会删除书籍或已缓存的章节。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(16).frame(maxWidth: 700).frame(maxWidth: .infinity)
            }
            .id(tab)
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle(editing ? "已选 \(selected.count) 项" : "下载队列")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .compatTopBarLeading) {
                if editing { Button("完成") { editing = false; selected.removeAll() } }
                else { filterMenu }
            }
            ToolbarItem(placement: .compatTopBarTrailing) {
                if editing {
                    Button(selected == visibleIDs ? "全不选" : "全选") {
                        selected = selected == visibleIDs ? [] : visibleIDs
                    }.disabled(visible.isEmpty)
                } else {
                    Button("选择") { editing = true }.disabled(visible.isEmpty)
                }
            }
        }
        .safeAreaInset(edge: .bottom) { if editing { batchBar } }
        .onValueChange(of: kind) { _, _ in selected.removeAll() }
        .onValueChange(of: visibleIDs) { _, ids in selected.formIntersection(ids) }
        .compatSheet(item: $detail) { item in
            DownloadTaskPanel(original: item, queue: queue)
        }
        .alert(item: $confirmation) { prompt in
            let title = prompt.removing ? "移除记录" : "取消任务"
            return Alert(title: Text("\(title)（\(prompt.tasks.count) 项）？"),
                         message: Text(prompt.removing ? "不会删除书籍或缓存。移除后无法从这里重试。" : "已入库的书籍和已缓存的章节会保留。"),
                         primaryButton: .destructive(Text(title)) {
                // 二次确认期间，同一作品可能已经重新下载，不能误操作新任务。
                let ids = confirmedIDs(prompt)
                if prompt.removing { for id in ids { queue.remove(id: id) } }
                else { queue.cancel(ids: ids) }
                endSelection()
            }, secondaryButton: .cancel(Text("保留")))
        }
    }

    private func confirmedIDs(_ prompt: Confirmation) -> Set<String> {
        let dates = Dictionary(uniqueKeysWithValues: prompt.tasks.map { ($0.id, $0.enqueuedAt) })
        return Set(queue.items.filter { dates[$0.id] == $0.enqueuedAt && $0.status.isFinished == prompt.removing }.map(\.id))
    }

    private var filterMenu: some View {
        Menu {
            Picker("任务类型", selection: $kind) {
                Text("全部类型").tag(nil as DownloadQueueTaskKind?)
                ForEach([DownloadQueueTaskKind.webNovel, .wenkuVolume, .offlineChapters], id: \.self) { value in
                    Text(value.badgeTitle).tag(Optional(value))
                }
            }
        } label: {
            Image(systemName: kind == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }.accessibilityLabel("筛选任务类型")
    }

    private var tabs: some View {
        let failures = queue.failedItems.filter { kind == nil || $0.kind == kind }.count
        let count = queue.pendingIntakes.filter { kind == nil || $0.kind == kind }.count
        return HStack(spacing: 0) {
            ForEach(Tab.allCases, id: \.self) { value in
                Button {
                    tab = value
                    selected.removeAll()
                } label: {
                    Text(value.rawValue + (value == .pending && count > 0 ? " \(count)" : value == .failed && failures > 0 ? " \(failures)" : ""))
                        .lineLimit(1).minimumScaleFactor(0.72)
                        .font(.subheadline.weight(tab == value ? .semibold : .regular))
                        .foregroundStyle(tab == value ? NoveliaStyle.ink : NoveliaStyle.muted)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if tab == value { Capsule().fill(NoveliaStyle.brandGreen).frame(width: 24, height: 3) }
                        }.contentShape(Rectangle())
                }.accessibilityAddTraits(tab == value ? .isSelected : [])
            }
        }.padding(.horizontal, 8)
    }

    private var scheduling: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(queue.isPaused ? queue.bannerSummary : "下载中 \(queue.runningCount) · 等待 \(queue.queuedCount)")
                if queue.isPaused { Text("进行中的任务会继续完成").foregroundStyle(.secondary) }
            }.font(.footnote)
            Spacer()
            Button(queue.isPaused ? "恢复调度" : "暂停调度") { queue.setPaused(!queue.isPaused) }
                .font(.subheadline.weight(.medium)).frame(minHeight: 44)
        }
    }

    @ViewBuilder private var groups: some View {
        group("待确认入库", visible.filter { $0.status == .pendingIntake })
        group("正在入库", visible.filter { $0.status == .importing })
        group("正在下载", visible.filter { $0.status == .running })
        group("文件等待队列", queue.waiting(in: .file).filter(matches), limit: queue.maxConcurrentFiles)
        group("章节等待队列", queue.waiting(in: .offlineChapters).filter(matches), limit: queue.maxConcurrentOfflineChapters)
        group("下载失败", visible.filter { $0.status.isFailed }, retry: true)
        group("已完成", visible.filter { $0.status == .completed })
        group("已取消", visible.filter { $0.status == .cancelled })
    }

    @ViewBuilder private func group(_ title: String, _ rows: [DownloadQueueItem], limit: Int? = nil, retry: Bool = false) -> some View {
        if !rows.isEmpty {
            HStack {
                Text(title).font(.headline)
                Text("\(rows.count)").foregroundStyle(.secondary)
                Spacer()
                if let limit { Text("最多同时 \(limit) 项").font(.caption).foregroundStyle(.secondary) }
                if rows.first?.status == .pendingIntake && !editing {
                    Button(rows.count > 1 ? "批量处理" : "处理") { intake.show(queue) }.font(.subheadline)
                }
                if retry && !editing { Button("重试本组") { retryItems(rows) }.font(.subheadline) }
            }
            LazyVStack(spacing: 0) {
                ForEach(rows) { item in
                    if item.id != rows.first?.id { Divider() }
                    row(item)
                }
            }.padding(.horizontal, 12).background(NoveliaStyle.card, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func row(_ item: DownloadQueueItem) -> some View {
        let checked = selected.contains(item.id)
        let tint: Color = item.kind == .webNovel ? .accentColor : (item.kind == .wenkuVolume ? .orange : .blue)
        return HStack(spacing: 10) {
            Button {
                if editing {
                    if checked { selected.remove(item.id) } else { selected.insert(item.id) }
                } else if item.status == .pendingIntake { intake.show(queue, selected: item.id) }
                else { detail = item }
            } label: {
                HStack(spacing: 10) {
                    if editing { Image(systemName: checked ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.accentColor) }
                    Text(item.kind == .webNovel ? "书" : item.kind == .wenkuVolume ? "卷" : "章")
                        .font(.subheadline.bold()).foregroundStyle(tint).frame(width: 36, height: 44)
                        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel(item.kind.badgeTitle)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(subtitle(item)).font(.caption).lineLimit(2)
                            .foregroundStyle(item.status.isFailed ? NoveliaStyle.danger : NoveliaStyle.muted)
                        if item.status == .running, let fraction = item.fraction {
                            ProgressView(value: fraction)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.vertical, 12).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(checked ? .isSelected : [])
            if !editing {
                if item.status.isFailed && item.canRetry {
                    Button("重试") { _ = queue.retry(id: item.id) }.font(.subheadline).frame(minHeight: 44)
                } else {
                    Button { detail = item } label: {
                        Group {
                            if item.status == .running {
                                if let fraction = item.fraction { Text(fraction, format: .percent.precision(.fractionLength(0))).font(.caption.bold()) }
                                else { ProgressView() }
                            } else { Image(systemName: "ellipsis") }
                        }.frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("任务详情：\(item.title)")
                }
            }
        }
    }

    private func subtitle(_ item: DownloadQueueItem) -> String {
        if item.status == .pendingIntake || item.status == .importing { return item.detailText }
        if let rank = queue.rank(of: item) { return "第 \(rank) 位 · \(item.subtitle)" }
        if item.status.isFinished && !item.status.isFailed { return item.subtitle }
        return item.subtitle + " · " + item.detailText
    }

    private func endSelection() { selected.removeAll(); editing = false }

    private func retryItems(_ items: [DownloadQueueItem]) {
        queue.retry(ids: items.map(\.id))
        endSelection()
    }

    private var batchBar: some View {
        let rows = visible.filter { selected.contains($0.id) }
        let active = rows.filter { $0.status.isActive && !queue.isStopping($0.id) }
        let finished = rows.filter { $0.status.isFinished }
        let retryable = finished.filter(\.canRetry)
        return HStack {
            Button("取消任务 \(active.count)", role: .destructive) {
                confirmation = Confirmation(tasks: active, removing: false)
            }.disabled(active.isEmpty)
            Spacer()
            Button("重试 \(retryable.count)") { retryItems(retryable) }.disabled(retryable.isEmpty)
            Spacer()
            Button("移除记录 \(finished.count)") {
                confirmation = Confirmation(tasks: finished, removing: true)
            }.disabled(finished.isEmpty)
        }.font(.subheadline).padding().background(.regularMaterial)
    }
}

/// 详情保持订阅，避免面板打开后仍对已启动或已结束的任务显示旧操作。
private struct DownloadTaskPanel: View {
    let original: DownloadQueueItem
    @ObservedObject var queue: DownloadQueue
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false
    @State private var cancelling = false

    private var current: DownloadQueueItem? {
        queue.items.first { $0.id == original.id && $0.enqueuedAt == original.enqueuedAt }
    }

    @State private var contentHeight: CGFloat = 260

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let item = current {
                            Text(item.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                            Text(item.kind.badgeTitle + " · " + item.subtitle)
                                .font(.subheadline).foregroundStyle(.secondary)
                        } else { Text("任务已移除") }
                    }
                    Spacer(minLength: 0)
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2).symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.secondary).frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }.accessibilityLabel("关闭")
                }
                if let item = current {
                    if let rank = queue.rank(of: item) {
                        let total = queue.waiting(in: item.lane).count
                        Text("\(item.lane == .file ? "文件" : "章节")队列第 \(rank) 位，共 \(total) 项")
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if total > 1 {
                            VStack(spacing: 0) {
                                if rank > 1 {
                                    action("排到最前", icon: "arrow.up.to.line") { queue.move(item, by: nil) }
                                }
                                if rank > 2 {
                                    Divider().padding(.leading, 52)
                                    action("上移一位", icon: "arrow.up") { queue.move(item, by: -1) }
                                }
                                if rank < total {
                                    if rank > 1 { Divider().padding(.leading, 52) }
                                    action("下移一位", icon: "arrow.down") { queue.move(item, by: 1) }
                                }
                            }.background(NoveliaStyle.card, in: RoundedRectangle(cornerRadius: 14))
                        }
                    } else {
                        Text(item.detailText).font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if item.status.isFinished && item.canRetry {
                            action("重新排队", icon: "arrow.clockwise") { _ = queue.retry(id: item.id) }
                                .background(NoveliaStyle.card, in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                    Button(role: .destructive) {
                        cancelling = item.status.isActive
                        confirming = true
                    } label: {
                        Label(item.status.isActive ? "取消任务" : "移除记录",
                              systemImage: item.status.isActive ? "xmark.circle" : "trash")
                            .font(.body.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                            .contentShape(Rectangle())
                    }
                    .disabled(queue.isStopping(item.id))
                    .alert(cancelling ? "取消任务？" : "移除记录？", isPresented: $confirming) {
                        Button("确认", role: .destructive) {
                            guard let task = current, task.status.isActive == cancelling else { return }
                            if task.status.isActive { queue.cancel(id: task.id) } else { queue.remove(id: task.id) }
                            dismiss()
                        }
                        Button("保留", role: .cancel) {}
                    } message: { Text("已入库的书籍和已缓存的章节会保留。") }
                }
            }
            .padding(.horizontal, 18).padding(.top, 20).padding(.bottom, 12)
            // 测量滚动内容而非弹层本身，随实际按钮数量和字号收放，横屏仍能滚动。
            .background(GeometryReader { proxy in
                Color.clear.onValueChange(of: proxy.size.height, initial: true) { _, height in
                    if height > 0 { contentHeight = ceil(height) }
                }
            })
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .compatPresentationDetents(.height(contentHeight))
    }

    private func action(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button { perform(); dismiss() } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 24).foregroundStyle(NoveliaStyle.brandGreen)
                Text(title).foregroundStyle(NoveliaStyle.ink)
                Spacer()
            }
            .padding(.horizontal, 16).frame(minHeight: 50).contentShape(Rectangle())
        }.accessibilityLabel(title)
    }
}


/// 只处理用户已看到并勾选的卷。面板打开后才完成的卷默认不选，避免误批。
struct PendingVolumeSheet: View {
    @ObservedObject var queue: DownloadQueue
    let close: () -> Void
    @State private var selected: Set<String>
    @State private var confirmSkip = false

    init(queue: DownloadQueue, initial: String?, close: @escaping () -> Void) {
        self.queue = queue
        self.close = close
        _selected = State(initialValue: initial.map { [$0] } ?? Set(queue.pendingIntakes.map(\.id)))
    }

    private var ids: Set<String> { Set(queue.pendingIntakes.map(\.id)) }

    private func finish(_ decision: DownloadQueue.Decision?) {
        queue.deferIntakes()
        if let decision { queue.decide(selected.intersection(ids), decision) }
        close()
    }

    private func volume(_ row: DownloadQueueItem) -> some View {
        HStack(spacing: 12) {
            if ids.count > 1 {
                Image(systemName: selected.contains(row.id) ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(selected.contains(row.id) ? NoveliaStyle.brandGreen : NoveliaStyle.muted)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(row.title).font(.body.weight(.medium)).foregroundStyle(NoveliaStyle.ink)
                Text(row.detailText).font(.footnote).foregroundStyle(NoveliaStyle.muted)
            }
            Spacer(minLength: 0)
        }.padding().contentShape(Rectangle())
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    if ids.count == 1 {
                        Label("检测到 EPUB 结构问题", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(NoveliaStyle.muted)
                        Spacer()
                    } else {
                        Text("已选 \(selected.count) / \(ids.count) 卷")
                        Spacer()
                        Button(selected == ids ? "全不选" : "全选") { selected = selected == ids ? [] : ids }
                    }
                }.font(.subheadline).padding(.horizontal, 20).frame(minHeight: 44)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(queue.pendingIntakes) { row in
                            if ids.count == 1 {
                                volume(row)
                            } else {
                                Button {
                                    if !selected.insert(row.id).inserted { selected.remove(row.id) }
                                } label: { volume(row) }
                                .buttonStyle(.plain).accessibilityAddTraits(selected.contains(row.id) ? .isSelected : [])
                            }
                            if row.id != queue.pendingIntakes.last?.id { Divider().padding(.leading, 48) }
                        }
                    }.background(NoveliaStyle.card, in: RoundedRectangle(cornerRadius: 16)).padding(.horizontal)
                    if ids.count > 1 {
                        Text("未选择的分卷会保留在下载队列的「待确认」中。")
                            .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
                    }
                }
                Divider()
                VStack(spacing: 4) {
                    Button { finish(.repair) } label: {
                        Text("修复并标准化后入库").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 38)
                    }.buttonStyle(.borderedProminent)
                    HStack {
                        Button("按原样直接入库") { finish(.original) }.frame(maxWidth: .infinity, minHeight: 44)
                        Divider().frame(height: 18)
                        Button(ids.count == 1 ? "跳过此卷" : "跳过所选", role: .destructive) { confirmSkip = true }.frame(maxWidth: .infinity, minHeight: 44)
                    }
                }.disabled(selected.isEmpty).padding(.horizontal).padding(.top, 12)
            }
            .background(NoveliaStyle.paper.ignoresSafeArea())
            .navigationTitle("待确认入库").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("稍后处理") { finish(nil) } } }
            .alert("跳过所选的 \(selected.count) 卷？", isPresented: $confirmSkip) {
                Button("跳过并删除暂存文件", role: .destructive) { finish(.skip) }
                Button("取消", role: .cancel) {}
            }
            .onValueChange(of: ids) { _, current in
                if current.count == 1 { selected = current }
                else { selected.formIntersection(current) }
            }
        }.navigationViewStyle(.stack)
    }
}
