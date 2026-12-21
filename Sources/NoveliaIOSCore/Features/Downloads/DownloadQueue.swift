// SPDX-License-Identifier: GPL-3.0-only
import Combine
import Foundation

/// 下载队列并发通道：整本文件与离线章节分开限流，避免批量抓章阻塞或打爆书源接口。
enum DownloadQueueLane: String, Hashable, Sendable {
    case file
    case offlineChapters
}

/// 队列任务类型，用于界面分组标识与筛选。
enum DownloadQueueTaskKind: String, Hashable, Sendable {
    case webNovel
    case wenkuVolume
    case offlineChapters

    var badgeTitle: String {
        switch self {
        case .webNovel: "网络整本"
        case .wenkuVolume: "文库分卷"
        case .offlineChapters: "离线章节"
        }
    }
}

/// 队列任务生命周期状态。
enum DownloadQueueStatus: Equatable, Sendable {
    case queued
    case running
    case completed
    case failed(String)
    case cancelled

    var isActive: Bool {
        switch self {
        case .queued, .running: true
        case .completed, .failed, .cancelled: false
        }
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    var isFinished: Bool { !isActive }
}

/// 统一下载队列中的单条任务快照。
struct DownloadQueueItem: Identifiable, Equatable, Sendable {
    let id: String
    let kind: DownloadQueueTaskKind
    let lane: DownloadQueueLane
    let title: String
    let subtitle: String
    /// 需要账号隔离的任务（如离线章节缓存）记录所属账号作用域；整本公共书库下载为 nil。
    let accountScope: String?
    var status: DownloadQueueStatus
    var fraction: Double?
    var detailText: String
    var enqueuedAt: Date
    var updatedAt: Date
    var canRetry: Bool
}

/// Root 持有的会话内统一下载队列，协调网络小说整本、文库分卷与离线章节批量缓存的排队、限并发、取消与重试。
/// 不新建第二套持久化存储，不修改原有文件事务、入库确认与账号隔离契约。
@MainActor
final class DownloadQueue: ObservableObject {
    typealias ProgressReporter = @MainActor (Double?, String) -> Void
    typealias WorkClosure = @MainActor (@escaping ProgressReporter) async throws -> Void

    private struct JobSpec {
        let onQueued: (@MainActor () -> Void)?
        let onCancelWhileQueued: (@MainActor () -> Void)?
        let work: WorkClosure
    }

    @Published private(set) var items: [DownloadQueueItem] = []

    let maxConcurrentFiles: Int
    let maxConcurrentOfflineChapters: Int

    private var specs: [String: JobSpec] = [:]
    private var attempts: [String: UUID] = [:]
    private var runningTasks: [String: Task<Void, Never>] = [:]
    @Published private(set) var isPaused = false
    @Published private var pendingIDsByLane: [DownloadQueueLane: [String]] = [
        .file: [],
        .offlineChapters: []
    ]

    init(maxConcurrentFiles: Int = 2, maxConcurrentOfflineChapters: Int = 1) {
        self.maxConcurrentFiles = max(1, maxConcurrentFiles)
        self.maxConcurrentOfflineChapters = max(1, maxConcurrentOfflineChapters)
    }

    // 排名直接取调度器的顺序。筛选类型时也保留另一种文件占用的队位。
    func waiting(in lane: DownloadQueueLane) -> [DownloadQueueItem] {
        let byID = Dictionary(uniqueKeysWithValues: items.filter { $0.status == .queued && $0.lane == lane }.map { ($0.id, $0) })
        return pendingIDsByLane[lane, default: []].compactMap { byID[$0] }
    }

    func rank(of item: DownloadQueueItem) -> Int? {
        pendingIDsByLane[item.lane]?.firstIndex(of: item.id).map { $0 + 1 }
    }

    func move(_ item: DownloadQueueItem, by offset: Int?) {
        guard var ids = pendingIDsByLane[item.lane], let old = ids.firstIndex(of: item.id) else { return }
        let target = offset.map { old + $0 } ?? 0
        guard ids.indices.contains(target), target != old else { return }
        ids.remove(at: old)
        ids.insert(item.id, at: target)
        pendingIDsByLane[item.lane] = ids
    }

    // 预取只借用空闲时间，不生成可重试的手动任务记录。手动入队立即让出资源。
    private var prefetchTask: Task<Void, Never>?
    var permitsPrefetch: Bool { !isPaused && activeCount == 0 }

    func runPrefetch(_ work: @escaping @Sendable () async -> Void) async {
        guard permitsPrefetch, !Task.isCancelled else { return }
        prefetchTask?.cancel()
        let task = Task(priority: .utility) { await work() }
        prefetchTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func setPaused(_ paused: Bool) {
        if paused { prefetchTask?.cancel() }
        isPaused = paused
        if !paused {
            pump(lane: .file)
            pump(lane: .offlineChapters)
        }
    }

    // 先撤出全部选中的等待项，再停止运行项，避免中途启动本应取消的任务。
    func cancel(ids: Set<String>) {
        let selected = items.filter { ids.contains($0.id) }
        for item in selected where item.status == .queued { cancel(id: item.id) }
        for item in selected where item.status == .running { cancel(id: item.id) }
    }

    func isStopping(_ id: String) -> Bool { runningTasks[id]?.isCancelled == true }

    var activeItems: [DownloadQueueItem] { items.filter { $0.status == .running } + waiting(in: .file) + waiting(in: .offlineChapters) }
    var failedItems: [DownloadQueueItem] { items.filter { $0.status.isFailed } }
    var completedItems: [DownloadQueueItem] { items.filter { $0.status == .completed || $0.status == .cancelled } }
    var runningCount: Int { items.filter { $0.status == .running }.count }
    var queuedCount: Int { items.filter { $0.status == .queued }.count }
    var activeCount: Int { runningCount + queuedCount }
    var failedCount: Int { failedItems.count }
    var hasBannerItems: Bool { isPaused || activeCount > 0 || failedCount > 0 }

    /// 供书架顶部轻量状态条展示的一句话摘要。
    var bannerSummary: String {
        if isPaused { return "调度已暂停 · 下载中 \(runningCount) · 等待 \(queuedCount)" }
        if runningCount > 0 && queuedCount > 0 {
            return "正在下载 \(runningCount) 项 · 排队 \(queuedCount) 项"
        }
        if runningCount > 0 {
            return "正在下载 \(runningCount) 项"
        }
        if queuedCount > 0 {
            return "排队等待 \(queuedCount) 项"
        }
        if failedCount > 0 {
            return "\(failedCount) 项下载失败，点击重试"
        }
        return "暂无下载任务"
    }

    /// 将任务加入队列；同一 ID 若正在排队或下载中则忽略重复入队并返回 false。
    @discardableResult
    func enqueue(
        id: String,
        kind: DownloadQueueTaskKind,
        lane: DownloadQueueLane,
        title: String,
        subtitle: String,
        accountScope: String? = nil,
        onQueued: (@MainActor () -> Void)? = nil,
        onCancelWhileQueued: (@MainActor () -> Void)? = nil,
        work: @escaping WorkClosure
    ) -> Bool {
        guard runningTasks[id] == nil else { return false }
        if let existing = items.first(where: { $0.id == id }), existing.status.isActive {
            return false
        }
        items.removeAll { $0.id == id }
        pendingIDsByLane[lane]?.removeAll { $0 == id }

        let now = Date()
        let item = DownloadQueueItem(
            id: id,
            kind: kind,
            lane: lane,
            title: title,
            subtitle: subtitle,
            accountScope: accountScope,
            status: .queued,
            fraction: nil,
            detailText: "排队中",
            enqueuedAt: now,
            updatedAt: now,
            canRetry: true
        )
        items.insert(item, at: 0)
        specs[id] = JobSpec(onQueued: onQueued, onCancelWhileQueued: onCancelWhileQueued, work: work)
        pendingIDsByLane[lane, default: []].append(id)
        prefetchTask?.cancel()
        onQueued?()
        pump(lane: lane)
        return true
    }

    /// 取消单个排队中或进行中的任务。
    func cancel(id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let lane = items[idx].lane
        switch items[idx].status {
        case .queued:
            pendingIDsByLane[lane]?.removeAll { $0 == id }
            items[idx].status = .cancelled
            items[idx].fraction = nil
            items[idx].detailText = "已取消"
            items[idx].updatedAt = Date()
            specs[id]?.onCancelWhileQueued?()
        case .running:
            // 等待旧任务退出文件事务并清理 Store 后再释放槽位，防止重试与旧任务交叉写入。
            runningTasks[id]?.cancel()
            items[idx].detailText = "正在取消…"
        case .completed, .failed, .cancelled:
            break
        }
    }

    /// 取消全部排队中和进行中的任务。
    func cancelAllActive() {
        cancel(ids: Set(activeItems.map(\.id)))
    }

    /// 切换账号时取消并移除非当前账号作用域的任务（如离线章节缓存），避免跨账号残留。
    func syncAccountScope(_ currentScope: String) {
        prefetchTask?.cancel()
        let mismatched = items.filter { item in
            guard let scope = item.accountScope else { return false }
            return scope != currentScope
        }
        for item in mismatched {
            if item.status.isActive {
                cancel(id: item.id)
            }
            specs[item.id] = nil
            items.removeAll { $0.id == item.id }
        }
    }

    /// 重新排队失败或已取消的任务。
    @discardableResult
    func retry(id: String) -> Bool {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              items[idx].canRetry,
              let spec = specs[id],
              !items[idx].status.isActive else { return false }
        let lane = items[idx].lane
        items[idx].status = .queued
        items[idx].fraction = nil
        items[idx].detailText = "排队中"
        items[idx].enqueuedAt = Date()
        items[idx].updatedAt = items[idx].enqueuedAt
        pendingIDsByLane[lane, default: []].removeAll { $0 == id }
        pendingIDsByLane[lane, default: []].append(id)
        prefetchTask?.cancel()
        spec.onQueued?()
        pump(lane: lane)
        return true
    }

    /// 批量重试保持调用方给出的可见顺序，只追加到对应队尾。
    func retry(ids: [String]) {
        for id in ids { _ = retry(id: id) }
    }

    /// 清理所有已完成、失败或已取消的历史条目（保留活跃任务）。
    func clearFinished() {
        let finishedIDs = Set(items.filter { $0.status.isFinished }.map(\.id))
        items.removeAll { finishedIDs.contains($0.id) }
        for id in finishedIDs {
            specs[id] = nil
        }
    }

    func remove(id: String) {
        guard let item = items.first(where: { $0.id == id }), item.status.isFinished else { return }
        items.removeAll { $0.id == id }
        specs[id] = nil
    }

    private func limit(for lane: DownloadQueueLane) -> Int {
        switch lane {
        case .file: maxConcurrentFiles
        case .offlineChapters: maxConcurrentOfflineChapters
        }
    }

    private func runningCount(in lane: DownloadQueueLane) -> Int {
        items.filter { $0.lane == lane && $0.status == .running }.count
    }

    private func pump(lane: DownloadQueueLane) {
        guard !isPaused else { return }
        let maxCount = limit(for: lane)
        while runningCount(in: lane) < maxCount {
            guard var pending = pendingIDsByLane[lane], !pending.isEmpty else { break }
            let nextID = pending.removeFirst()
            pendingIDsByLane[lane] = pending
            guard let idx = items.firstIndex(where: { $0.id == nextID }),
                  items[idx].status == .queued,
                  let spec = specs[nextID] else { continue }
            start(id: nextID, lane: lane, spec: spec)
        }
    }

    private func start(id: String, lane: DownloadQueueLane, spec: JobSpec) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].status = .running
        items[idx].detailText = "准备中…"
        items[idx].updatedAt = Date()

        let attempt = UUID()
        attempts[id] = attempt
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                if Task.isCancelled { spec.onCancelWhileQueued?(); throw CancellationError() }
                try await spec.work { [weak self] fraction, detail in
                    guard let self, self.attempts[id] == attempt, !self.isStopping(id),
                          let currentIdx = self.items.firstIndex(where: { $0.id == id }),
                          self.items[currentIdx].status == .running else { return }
                    self.items[currentIdx].fraction = fraction.map { min(1, max(0, $0)) }
                    self.items[currentIdx].detailText = detail
                    self.items[currentIdx].updatedAt = Date()
                }
                self.finish(id: id, lane: lane, result: .completed)
            } catch is CancellationError {
                self.finish(id: id, lane: lane, result: .cancelled)
            } catch {
                self.finish(id: id, lane: lane, result: Task.isCancelled ? .cancelled : .failed(error.localizedDescription))
            }
        }
        runningTasks[id] = task
    }

    private func finish(id: String, lane: DownloadQueueLane, result: DownloadQueueStatus) {
        attempts[id] = nil
        runningTasks[id] = nil
        if let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].status = result
            switch result {
            case .completed:
                items[idx].fraction = 1
                items[idx].detailText = "已完成"
                items[idx].canRetry = false
                specs[id] = nil
            case .failed(let message):
                items[idx].detailText = message
                items[idx].canRetry = specs[id] != nil
            case .cancelled:
                items[idx].fraction = nil
                items[idx].detailText = "已取消"
                items[idx].canRetry = specs[id] != nil
            case .queued, .running:
                break
            }
            items[idx].updatedAt = Date()
        }
        pump(lane: lane)
    }
}

extension NovelFileTransferProgress {
    /// 用于统一下载队列的中文进度摘要。
    var queueDetailLabel: String {
        switch self {
        case .queued:
            return "排队中"
        case .waiting:
            return "等待书源响应…"
        case .retrying:
            return "等待重试…"
        case .receiving(let bytes, let total):
            let current = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            if let total, let fraction {
                let totalText = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
                return "下载中 \(Int((fraction * 100).rounded()))% · \(current) / \(totalText)"
            }
            return "下载中 · 已接收 \(current)"
        case .preparing:
            return "正在检查并入库…"
        }
    }
}
