import SwiftUI

/// 只通过已注入的正文服务取章；缓存按账号隔离，批次由阅读服务持有。
struct OfflineChapterManagementView: View {
    private let initialNovel: Novel?
    @State private var refreshedNovel: Novel?
    private var novel: Novel? { refreshedNovel ?? initialNovel }

    init(novel: Novel? = nil) { initialNovel = novel }

    @State private var reviewBook: Novel?
    @State private var confirmingAutomatic = false
    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var readerDeps: ReaderDependencies
    @EnvironmentObject private var auth: AccountAuthStore
    @EnvironmentObject private var batch: OfflineChapterBatch
    @EnvironmentObject private var downloadQueue: DownloadQueue

    @State private var entries: [OnlineChapterOfflineStore.Entry] = []
    @State private var automaticBytes = 0
    @State private var first = "1"
    @State private var last = "20"
    @State private var message: String?
    @State private var lastBatchHadFailures = false
    @State private var confirmingClearAll = false
    @State private var clearingAll = false
    @State private var confirmingDelete: String?
    @State private var expandsChapterList = false
    @State private var openedOfflineNovel: Novel?
    @FocusState private var focusedField: RangeField?

    private enum RangeField { case first, last }

    private var account: String { auth.offlineAccountScope }
    private var running: Bool {
        batch.isRunning || downloadQueue.activeItems.contains { $0.kind == .offlineChapters && $0.accountScope == account }
    }
    private func isBookQueuedOrRunning(_ bookID: String) -> Bool {
        let queueID = "offline:\(account):\(bookID)"
        return downloadQueue.activeItems.contains { $0.id == queueID }
            || (accountBatch?.isRunning == true && accountBatch?.bookID == bookID)
    }
    private var accountBatch: OfflineChapterBatch.Progress? {
        guard let progress = batch.progress, progress.account == account else { return nil }
        return progress
    }
    private var visibleBatch: OfflineChapterBatch.Progress? {
        guard let progress = accountBatch, novel == nil || novel?.id == progress.bookID else { return nil }
        return progress
    }
    private var accountLabel: String { auth.username ?? "未登录（本地缓存）" }
    private var groups: [String: [OnlineChapterOfflineStore.Entry]] { Dictionary(grouping: entries, by: \.bookID) }

    /// 按占用空间降序排列，方便用户优先清理占用最大的缓存书籍。
    private var sortedGroupIDs: [String] {
        groups.keys.sorted { lhs, rhs in
            let leftBytes = groups[lhs]?.reduce(0) { $0 + $1.bytes } ?? 0
            let rightBytes = groups[rhs]?.reduce(0) { $0 + $1.bytes } ?? 0
            if leftBytes != rightBytes { return leftBytes > rightBytes }
            return lhs < rhs
        }
    }

    private var totalBytes: Int {
        entries.reduce(0) { $0 + $1.bytes }
    }

    private var formattedTotalSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file)
    }

    private var range: ClosedRange<Int>? {
        guard let novel, let a = Int(first), let b = Int(last), a >= 1, b >= a, b <= novel.chapters.count, b - a < 200 else { return nil }
        return (a - 1)...(b - 1)
    }

    private var rangeHint: String? {
        guard let novel else { return nil }
        guard let a = Int(first), let b = Int(last) else { return "请输入有效的起止章号" }
        if a < 1 || b > novel.chapters.count || b < a { return "范围需在 1–\(novel.chapters.count) 之间" }
        if b - a >= 200 { return "单次最多缓存 200 章" }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                storageOverviewCard

                downloadQueueEntryCard

                if let novel {
                    maintenanceButton(novel)
                        .padding(14).noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
                    batchDownloadCard(for: novel)
                }

                prefetchCard

                if let progress = visibleBatch, progress.isRunning {
                    downloadProgressCard(progress)
                }

                if let message {
                    statusBanner(message, warning: lastBatchHadFailures) { self.message = nil }
                } else if let result = visibleBatch, !result.isRunning {
                    statusBanner(result.summary, warning: result.failed > 0 || result.wasCancelled) {
                        batch.dismissResult()
                    }
                }

                if entries.isEmpty {
                    emptyStateCard
                } else {
                    cachedBooksSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 28)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .compatScrollDismissesKeyboardInteractively()
        .navigationTitle("离线章节")
        .navigationBarTitleDisplayMode(.inline)
        .compatNavigationDestination(item: $openedOfflineNovel) { cachedNovel in
            NovelDetailView(novel: cachedNovel)
        }
        .toolbar {
            ToolbarItem(placement: .compatTopBarTrailing) {
                if novel == nil {
                    Button("清除所有", role: .destructive) { confirmingClearAll = true }
                        .disabled(entries.isEmpty || clearingAll || running)
                }
            }
        }
        .alert("清除所有离线章节？", isPresented: $confirmingClearAll) {
            Button("取消", role: .cancel) {}
            Button("清除所有", role: .destructive) { clearAll() }
        } message: {
            Text("将清除当前账号所有书籍的离线章节缓存。已下载的 EPUB、阅读进度和书签会保留，之后可以重新缓存章节。")
        }
        .compatSheet(item: $reviewBook, onDismiss: { Task { await reload() } }) { book in
            OfflineCacheReview(book: book, owner: account, identity: auth.sessionIdentity) { fresh in
                if initialNovel?.id == fresh.id { refreshedNovel = fresh }
            }
        }
        .alert("仅清理自动缓存？", isPresented: $confirmingAutomatic) {
            Button("保留", role: .cancel) {}
            Button("清理自动缓存", role: .destructive) {
                let owner = account, id = novel?.id
                guard !running else { return }
                clearingAll = true
                Task {
                    defer { clearingAll = false }
                    do {
                        try await settings.offlineChapters.removeAutomatic(account: owner, bookID: id)
                    } catch {
                        guard owner == account else { return }
                        message = error.localizedDescription
                        lastBatchHadFailures = true
                    }
                    if owner == account { await reload() }
                }
            }
        } message: {
            Text(novel == nil ? "清理当前账号所有书籍的自动预缓存，保留手动缓存和普通阅读缓存。" : "仅清理本书的自动预缓存，保留手动缓存和普通阅读缓存。")
        }
        .task(id: account) {
            reviewBook = nil
            refreshedNovel = nil
            entries = []
            automaticBytes = 0
            if let novel, last == "20" { last = String(max(1, min(20, novel.chapters.count))) }
            message = nil
            await reload()
        }
        .onValueChange(of: visibleBatch?.isRunning) { _, isRunning in
            if isRunning == false { Task { await reload() } }
        }
        .confirmationDialog("清理本书离线章节？进度、书签和已下载文件会保留。", isPresented: Binding(get: { confirmingDelete != nil }, set: { if !$0 { confirmingDelete = nil } }), titleVisibility: .visible) {
            Button("清理缓存", role: .destructive) {
                let id = confirmingDelete
                confirmingDelete = nil
                guard let id, !isCaching(bookID: id) else { return }
                let owner = account
                Task {
                    do {
                        try await settings.offlineChapters.remove(account: owner, bookID: id)
                        await reload()
                    } catch {
                        guard owner == account else { return }
                        message = error.localizedDescription
                        lastBatchHadFailures = true
                    }
                }
            }
        }
    }

    // MARK: - 顶部存储概览卡片

    private var storageOverviewCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.brandGreen)
                    .frame(width: 36, height: 36)
                    .background(NoveliaStyle.brandGreen.opacity(0.13), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(novel?.title ?? "离线章节缓存")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(NoveliaStyle.ink)
                        .lineLimit(1)
                    Text("作用域：\(accountLabel)")
                        .font(NoveliaStyle.fontCaption)
                        .foregroundStyle(NoveliaStyle.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
            }
            .padding(16)

            Rectangle()
                .fill(NoveliaStyle.hairline)
                .frame(height: 0.75)
                .padding(.horizontal, 16)

            HStack(spacing: 0) {
                if let novel {
                    overviewMetric(value: "\(novel.chapters.count) 章", label: "全书章节")
                } else {
                    overviewMetric(value: "\(groups.count) 本", label: "缓存书籍")
                }
                overviewDivider
                overviewMetric(value: "\(entries.count) 章", label: "已缓存")
                overviewDivider
                overviewMetric(value: formattedTotalSize, label: "占用空间")
            }
            .padding(.vertical, 13)
            .padding(.horizontal, 8)

            if let novel, !novel.chapters.isEmpty {
                let ratio = min(1.0, Double(entries.count) / Double(novel.chapters.count))
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("本书离线覆盖率")
                            .font(NoveliaStyle.fontCaption)
                            .foregroundStyle(NoveliaStyle.muted)
                        Spacer()
                        Text("\(Int(round(ratio * 100)))%")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(NoveliaStyle.brandGreen)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(NoveliaStyle.hairline)
                            Capsule()
                                .fill(NoveliaStyle.brandGreen)
                                .frame(width: max(ratio > 0 ? 6 : 0, geo.size.width * ratio))
                        }
                    }
                    .frame(height: 5)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            }
        }
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    private func overviewMetric(value: String, label: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(NoveliaStyle.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(NoveliaStyle.fontCaption)
                .foregroundStyle(NoveliaStyle.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private var overviewDivider: some View {
        Rectangle()
            .fill(NoveliaStyle.hairline)
            .frame(width: 0.75, height: 24)
    }

    private func maintenanceButton(_ book: Novel) -> some View {
        Button {
            reviewBook = book
        } label: {
            HStack {
                Label("检查与补全", systemImage: "checkmark.circle")
                Spacer()
                Image(systemName: "chevron.right").font(.footnote)
            }.contentShape(Rectangle())
        }.disabled(isBookQueuedOrRunning(book.id) || clearingAll)
    }

    private var prefetchCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $settings.prefetch.enabled) {
                Label("智能预缓存", systemImage: "bolt.horizontal.circle").font(.headline)
            }.accessibilityIdentifier("prefetch-enabled")
            if settings.prefetch.enabled {
                Divider()
                Toggle("仅在 Wi-Fi 下预缓存", isOn: $settings.prefetch.wifiOnly)
                HStack {
                    Text("预缓存章节数")
                    Spacer()
                    Picker("预缓存章节数", selection: $settings.prefetch.count) {
                        ForEach([1, 3, 5, 10, 20], id: \.self) { Text("\($0) 章").tag($0) }
                    }.labelsHidden().pickerStyle(.menu)
                }
                HStack {
                    Text("自动缓存上限")
                    Spacer()
                    Picker("自动缓存上限", selection: $settings.prefetch.megabytes) {
                        ForEach([50, 100, 250, 500, 1000], id: \.self) { Text("\($0) MB").tag($0) }
                    }.labelsHidden().pickerStyle(.menu)
                }
                let used = ByteCountFormatter.string(fromByteCount: Int64(automaticBytes), countStyle: .file)
                Text("当前账号已自动缓存 \(used)。达到上限后停止，不删除已有章节。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("仅在前台阅读时运行。低电量模式、暂停调度或手动下载时暂停。")
                    .font(.footnote).foregroundStyle(.secondary)
                if !settings.prefetch.wifiOnly {
                    Text("允许使用蜂窝数据，可能产生流量费用。").font(.footnote).foregroundStyle(.orange)
                }
            } else {
                Text("提前缓存后续章节，网络不稳定时也能继续阅读。").font(.footnote).foregroundStyle(.secondary)
            }
            let bytes = entries.filter { $0.automatic == true }.reduce(0) { $0 + $1.bytes }
            if totalBytes > 0 {
                Divider()
                let auto = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                let kept = ByteCountFormatter.string(fromByteCount: Int64(totalBytes - bytes), countStyle: .file)
                Text((novel == nil ? "当前账号" : "本书") + " · 自动 \(auto) · 手动及阅读 \(kept)")
                    .font(.footnote).foregroundStyle(.secondary)
                if bytes > 0 {
                    Button("仅清理自动缓存", role: .destructive) { confirmingAutomatic = true }
                        .disabled(running || clearingAll)
                }
            }
        }.padding(14).noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    // MARK: - 下载队列入口卡片

    private var downloadQueueEntryCard: some View {
        NavigationLink {
            DownloadQueueView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.brandGreen)
                    .frame(width: 34, height: 34)
                    .background(NoveliaStyle.brandGreen.opacity(0.13), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("下载队列")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(NoveliaStyle.ink)
                    Text(downloadQueue.hasBannerItems ? downloadQueue.bannerSummary : "查看整本下载、文库分卷与离线章节排队进度")
                        .font(NoveliaStyle.fontCaption)
                        .foregroundStyle(NoveliaStyle.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if downloadQueue.activeCount > 0 {
                    Text("\(downloadQueue.activeCount)")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(NoveliaStyle.brandGreen, in: Capsule())
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.muted.opacity(0.5))
            }
            .padding(14)
            .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("offline-management-download-queue-link")
    }

    // MARK: - 批量缓存控制卡（单书模式）

    private func batchDownloadCard(for novel: Novel) -> some View {
        let totalChapters = novel.chapters.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("批量缓存章节")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.muted)
                Spacer()
                if let range {
                    Text("已选 \(range.count) 章")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(NoveliaStyle.brandGreen)
                }
            }
            .padding(.horizontal, 6)

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    rangeInputBox(title: "起章", text: $first, field: .first)
                    Text("至")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(NoveliaStyle.muted)
                    rangeInputBox(title: "末章", text: $last, field: .last)
                }

                if totalChapters > 0 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            presetChip(title: "前 20 章", start: 1, end: min(20, totalChapters))
                            if totalChapters > 20 {
                                presetChip(title: "前 50 章", start: 1, end: min(50, totalChapters))
                            }
                            if totalChapters > 50 {
                                presetChip(title: "前 100 章", start: 1, end: min(100, totalChapters))
                            }
                            if totalChapters > 50 {
                                presetChip(title: "最新 50 章", start: max(1, totalChapters - 49), end: totalChapters)
                            }
                            if totalChapters <= 200 {
                                presetChip(title: "全书（\(totalChapters)章）", start: 1, end: totalChapters)
                            }
                        }
                    }
                }

                if let rangeHint {
                    Label(rangeHint, systemImage: "exclamationmark.circle")
                        .font(NoveliaStyle.fontCaption)
                        .foregroundStyle(NoveliaStyle.warning)
                }

                let currentBookBusy = isBookQueuedOrRunning(novel.id)
                Button {
                    focusedField = nil
                    download()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: currentBookBusy ? "hourglass" : "arrow.down.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                        Text(currentBookBusy ? "本书已在下载队列中" : (running ? "加入下载队列" : "下载所选章节"))
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        (range == nil || currentBookBusy) ? NoveliaStyle.muted.opacity(0.35) : NoveliaStyle.brandGreen,
                        in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(range == nil || currentBookBusy)

                Text(running && visibleBatch == nil
                     ? "当前有其他书籍正在缓存，点击后将自动排入下载队列依次执行。"
                     : "每批最多 200 章。可离开本页继续缓存，在下载队列中随时查看进度。")
                    .font(NoveliaStyle.fontCaption)
                    .foregroundStyle(NoveliaStyle.muted)
            }
            .padding(16)
            .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
        }
    }

    private func rangeInputBox(title: String, text: Binding<String>, field: RangeField) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(NoveliaStyle.fontMicro)
                .foregroundStyle(NoveliaStyle.muted)
            TextField(title, text: text)
                .keyboardType(.numberPad)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(NoveliaStyle.ink)
                .focused($focusedField, equals: field)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NoveliaStyle.paper, in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous)
                .stroke(focusedField == field ? NoveliaStyle.brandGreen : NoveliaStyle.hairline, lineWidth: focusedField == field ? 1.5 : 0.75)
        )
    }

    private func presetChip(title: String, start: Int, end: Int) -> some View {
        let isActive = first == "\(start)" && last == "\(end)"
        return Button {
            NoveliaHaptics.selection()
            focusedField = nil
            first = "\(start)"
            last = "\(end)"
        } label: {
            Text(title)
                .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? NoveliaStyle.brandGreen : NoveliaStyle.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    isActive ? NoveliaStyle.brandGreen.opacity(0.13) : NoveliaStyle.paper,
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(isActive ? NoveliaStyle.brandGreen.opacity(0.45) : NoveliaStyle.hairline, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .disabled(running)
    }

    // MARK: - 下载进度与状态提示

    private func downloadProgressCard(_ progress: OfflineChapterBatch.Progress) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("正在缓存章节…", systemImage: "arrow.down.circle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.ink)
                Spacer()
                Text("\(progress.completed) / \(progress.total)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(NoveliaStyle.brandGreen)
            }
            if novel == nil {
                Text(progress.title)
                    .font(NoveliaStyle.fontBody)
            }
            ProgressView(value: Double(progress.completed), total: Double(progress.total))
                .tint(NoveliaStyle.brandGreen)
            HStack {
                Spacer()
                Button("取消剩余下载", role: .destructive) {
                    downloadQueue.cancel(id: "offline:\(progress.account):\(progress.bookID)")
                    batch.cancel()
                }
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(NoveliaStyle.danger.opacity(0.10), in: Capsule())
                    .buttonStyle(.plain)
                    .foregroundStyle(NoveliaStyle.danger)
            }
        }
        .padding(16)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    private func statusBanner(_ text: String, warning: Bool, dismiss: @escaping () -> Void) -> some View {
        let tint = warning ? NoveliaStyle.warning : NoveliaStyle.brandGreen
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(text)
                .font(NoveliaStyle.fontBody)
                .foregroundStyle(NoveliaStyle.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(NoveliaStyle.muted)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(14)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous)
                .stroke(tint.opacity(0.25), lineWidth: 0.75)
        )
    }

    // MARK: - 已缓存书籍列表与空状态

    private var cachedBooksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(novel == nil ? "已缓存书籍" : "已缓存内容")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.muted)
                Spacer()
                if novel == nil && sortedGroupIDs.count > 1 {
                    Text("按占用空间排序")
                        .font(NoveliaStyle.fontCaption)
                        .foregroundStyle(NoveliaStyle.muted.opacity(0.8))
                }
            }
            .padding(.horizontal, 6)

            ForEach(sortedGroupIDs, id: \.self) { id in
                let chapters = groups[id] ?? []
                cachedBookCard(id: id, chapters: chapters)
            }
        }
    }

    private func cachedBookCard(id: String, chapters: [OnlineChapterOfflineStore.Entry]) -> some View {
        let bytes = chapters.reduce(0) { $0 + $1.bytes }
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        let share = totalBytes > 0 ? min(1.0, Double(bytes) / Double(totalBytes)) : 0

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "book.closed.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.brandGreen)
                    .frame(width: 34, height: 34)
                    .background(NoveliaStyle.brandGreen.opacity(0.12), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(chapters.first?.bookTitle ?? "缓存书籍")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(NoveliaStyle.ink)
                        .lineLimit(2)
                    Text("\(chapters.count) 章 · \(sizeText)")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(NoveliaStyle.muted)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    if novel == nil {
                        Button("打开目录") {
                            let owner = account
                            Task {
                                if let cached = await settings.offlineChapters.cachedCatalog(bookID: id, account: owner) {
                                    openedOfflineNovel = cached
                                }
                            }
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(NoveliaStyle.brandGreen.opacity(0.12), in: Capsule())
                        .buttonStyle(.plain)
                        .foregroundStyle(NoveliaStyle.brandGreen)
                    }

                    Button("清理", role: .destructive) { confirmingDelete = id }
                        .disabled(isCaching(bookID: id))
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(NoveliaStyle.danger.opacity(0.10), in: Capsule())
                        .buttonStyle(.plain)
                        .foregroundStyle(NoveliaStyle.danger)
                        .accessibilityLabel("清理本书缓存")
                }
            }

            if novel == nil {
                Button {
                    let owner = account
                    Task {
                        let cached = await settings.offlineChapters.cachedCatalog(bookID: id, account: owner)
                        guard owner == account else { return }
                        if let cached { reviewBook = cached }
                        else { message = "没有可用目录，请先打开作品详情。"; lastBatchHadFailures = true }
                    }
                } label: {
                    Label("检查与补全", systemImage: "checkmark.circle")
                }.disabled(isBookQueuedOrRunning(id) || clearingAll)
            }

            if novel == nil && sortedGroupIDs.count > 1 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(NoveliaStyle.hairline)
                        Capsule()
                            .fill(NoveliaStyle.brandGreen.opacity(0.75))
                            .frame(width: max(share > 0 ? 6 : 0, geo.size.width * share))
                    }
                }
                .frame(height: 4)
            }

            if novel != nil && !chapters.isEmpty {
                Rectangle()
                    .fill(NoveliaStyle.hairline)
                    .frame(height: 0.75)

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        expandsChapterList.toggle()
                    }
                } label: {
                    HStack {
                        Text(expandsChapterList ? "收起已缓存章节" : "查看已缓存章节（\(chapters.count) 章）")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(NoveliaStyle.brandGreen)
                        Spacer()
                        Image(systemName: expandsChapterList ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(NoveliaStyle.brandGreen)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if expandsChapterList {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(chapters.enumerated()), id: \.element.id) { index, entry in
                            HStack(spacing: 8) {
                                Text(entry.chapter.title)
                                    .font(NoveliaStyle.fontBody)
                                    .foregroundStyle(NoveliaStyle.ink)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(entry.bytes), countStyle: .file))
                                    .font(NoveliaStyle.fontCaption)
                                    .monospacedDigit()
                                    .foregroundStyle(NoveliaStyle.muted)
                            }
                            .padding(.vertical, 8)
                            if index < chapters.count - 1 {
                                Rectangle()
                                    .fill(NoveliaStyle.hairline)
                                    .frame(height: 0.75)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    private var emptyStateCard: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(NoveliaStyle.brandGreen.opacity(0.12))
                    .frame(width: 56, height: 56)
                Image(systemName: "tray")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(NoveliaStyle.brandGreen)
            }
            .accessibilityHidden(true)

            Text("暂无离线章节")
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(NoveliaStyle.ink)

            Text("当前账号还没有离线章节。可在网络小说详情或阅读器顶部的书籍信息中缓存章节。")
                .font(NoveliaStyle.fontBody)
                .foregroundStyle(NoveliaStyle.muted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 16)
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    // MARK: - 操作逻辑

    private func isCaching(bookID: String) -> Bool {
        isBookQueuedOrRunning(bookID)
    }

    private func clearAll() {
        guard !clearingAll, !running else { return }
        let owner = account
        clearingAll = true
        Task {
            defer { clearingAll = false }
            do {
                try await settings.offlineChapters.remove(account: owner)
                guard owner == account else { return }
                await reload()
                lastBatchHadFailures = false
                message = "已清除当前账号的所有离线章节。"
            } catch {
                guard owner == account else { return }
                await reload()
                lastBatchHadFailures = true
                message = error.localizedDescription
            }
        }
    }

    private func reload() async {
        let owner = account
        do {
            let saved = try await settings.offlineChapters.entries(account: owner)
            guard owner == account, !Task.isCancelled else { return }
            automaticBytes = saved.reduce(0) { $0 + ($1.automatic == true ? $1.bytes : 0) }
            entries = saved.filter { novel == nil || $0.bookID == novel?.id }
        } catch {
            guard owner == account, !Task.isCancelled else { return }
            lastBatchHadFailures = true
            message = error.localizedDescription
        }
    }

    private func download() {
        guard let novel, let range else { return }
        let owner = account
        message = nil
        let identity = auth.sessionIdentity
        batch.start(book: novel, range: range, account: owner, cache: settings.offlineChapters,
                    service: readerDeps.content, queue: downloadQueue) { [auth] in
            auth.sessionIdentity == identity && auth.offlineAccountScope == owner
        }
    }
}

extension AccountAuthStore {
    var offlineAccountScope: String { username.map { "account:" + $0 } ?? "anonymous" }
}

/// 检查只请求目录，用户确认后才把选中的非连续章节交给原有下载队列。
private struct OfflineCacheReview: View {
    let book: Novel
    let owner: String
    let identity: AccountSessionIdentity?
    let onCatalog: (Novel) -> Void
    @EnvironmentObject private var auth: AccountAuthStore
    @EnvironmentObject private var settings: ReaderSettings
    @EnvironmentObject private var deps: ReaderDependencies
    @EnvironmentObject private var queue: DownloadQueue
    @EnvironmentObject private var batch: OfflineChapterBatch
    @Environment(\.dismiss) private var dismiss
    @State private var result: OnlineChapterOfflineStore.Check?
    @State private var catalog: Novel?
    @State private var notice: String?
    @State private var retry = 0
    @State private var choice: Choice?

    private struct Choice: Identifiable {
        let id = UUID()
        let title: String
        let indices: [Int]
        let update: Bool
    }

    private var signedInAsOwner: Bool { auth.sessionIdentity == identity && auth.offlineAccountScope == owner }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("检查与补全").font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
            }.padding()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(book.title).font(.title3.bold())
                    if let notice {
                        Text(notice).font(.footnote).foregroundStyle(.secondary)
                        Button("重新检查") { retry += 1 }
                    }
                    if let result, let catalog {
                        Text("目录共 \(catalog.chapters.count) 章 · 本地可读 \(catalog.chapters.count - result.fill.count) 章")
                            .font(.subheadline).foregroundStyle(.secondary)
                        VStack(spacing: 0) {
                            row("新增章节", "下载新增", result.added)
                            Divider()
                            row("缺失章节", "补齐缺失", result.missing)
                            Divider()
                            row("损坏章节", "修复损坏", result.damaged)
                            Divider()
                            row("有更新", "更新章节", result.updated, update: true)
                        }.padding(.horizontal, 14).noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
                        if !result.fill.isEmpty {
                            Button {
                                choice = Choice(title: "补全缓存", indices: result.fill, update: false)
                            } label: {
                                Text("补全缓存（\(min(200, result.fill.count)) 章）").frame(maxWidth: .infinity, minHeight: 36)
                            }.buttonStyle(.borderedProminent)
                        }
                        Text("补全只下载新增、缺失和损坏的章节，每次最多 200 章。已有正文仅在选择「更新章节」后替换。")
                            .font(.footnote).foregroundStyle(.secondary)
                        if result.unknown > 0 {
                            Text("有 \(result.unknown) 章缺少可比较的时间信息，无法判断是否更新。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } else if notice == nil {
                        ProgressView("正在核对目录和本地正文…").frame(maxWidth: .infinity).padding()
                    }
                }.padding().frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity)
            }
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .task(id: retry) { await inspect() }
        .onValueChange(of: auth.sessionIdentity) { _, _ in dismiss() }
        .alert(item: $choice) { selection in
            let count = min(selection.indices.count, 200)
            let hint = selection.indices.count > count ? "本次处理前 200 章，其余可在完成后重新检查。" : "按目录顺序处理，不改变阅读位置。"
            return Alert(title: Text("\(selection.title)（\(count) 章）？"), message: Text(hint),
                         primaryButton: .default(Text("加入队列")) { submit(selection) },
                         secondaryButton: .cancel(Text("取消")))
        }
    }

    private func row(_ name: String, _ action: String, _ indices: [Int], update: Bool = false) -> some View {
        HStack {
            Text(name)
            Text("\(indices.count) 章").foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            if !indices.isEmpty {
                Button(action) { choice = Choice(title: action, indices: indices, update: update) }
            }
        }.frame(minHeight: 52)
    }

    private func inspect() async {
        result = nil
        notice = nil
        guard signedInAsOwner, let provider = book.providerId, let id = book.novelId else {
            notice = "未找到对应的在线作品。"
            return
        }
        let cache = settings.offlineChapters
        var candidate = book
        var online = false
        do {
            let latest = try await deps.catalog.novel(providerId: provider, novelId: id)
            guard latest.id == book.id, latest.providerId == provider, latest.novelId == id,
                  !latest.chapters.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            candidate = latest
            online = true
        } catch {
            guard !Task.isCancelled, signedInAsOwner else { return }
            notice = "未能获取最新目录，以下只核对已有目录，可能缺少网站新增章节。"
        }
        do {
            let checked = try await cache.check(candidate, account: owner)
            guard !Task.isCancelled, signedInAsOwner else { return }
            if online {
                try await cache.saveCatalog(candidate, account: owner)
                guard !Task.isCancelled, signedInAsOwner else { return }
                onCatalog(candidate)
            }
            catalog = candidate
            result = checked
        } catch {
            if !Task.isCancelled { notice = "目录或缓存无法核对，请稍后重试。" }
        }
    }

    private func submit(_ selection: Choice) {
        guard let catalog, signedInAsOwner else { return }
        let indices = Array(selection.indices.prefix(200))
        batch.start(book: catalog, indices: indices, update: selection.update,
                    subtitle: "\(selection.title) · \(indices.count) 章", account: owner,
                    cache: settings.offlineChapters, service: deps.content, queue: queue) { [auth, owner, identity] in
            auth.offlineAccountScope == owner && auth.sessionIdentity == identity
        }
        dismiss()
    }
}
