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
    case pendingIntake
    case importing
    case completed
    case failed(String)
    case cancelled

    var isActive: Bool {
        switch self {
        case .queued, .running, .pendingIntake, .importing: true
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
    /// 可恢复的任务绑定入队时的账号；未指定作用域的临时内存任务可为 nil。
    let accountScope: String?
    var status: DownloadQueueStatus
    var fraction: Double?
    var detailText: String
    var enqueuedAt: Date
    var updatedAt: Date
    var canRetry: Bool
}

/// 仅保存可重建请求的参数。服务、凭据、页面回调和临时文件均不跨进程复用。
enum DownloadRequestSnapshot: Codable {
    case web(Novel, WebNovelDownloadMode, NovelTranslationSource?, WebNovelFileDownload?)
    case update(DownloadedWebNovel, WebNovelDownloadMode?, NovelTranslationSource?)
    case chapters(Novel, [Int], Bool, String)
    case volume(Volume)

    struct Volume: Codable {
        let parentID, parentTitle, volumeID, filename, title: String
        let mode, translator, packaging: String
        let translators, authors: [String]
    }
}

/// Root 持有的统一下载队列。只在调度状态变化时原子保存，进度事件不触发磁盘写入。
@MainActor
final class DownloadQueue: ObservableObject {
    typealias ProgressReporter = @MainActor (Double?, String) -> Void
    typealias WorkClosure = @MainActor (@escaping ProgressReporter) async throws -> Void

    private struct Record: Codable {
        let id: String
        let request: Data
        let failure: String?
        let intake: Intake?
    }

    // 快照仅存相对文件标识，避免容器路径变化，也不接受来自书源的路径。
    private struct Intake: Codable {
        let token: UUID
        let summary: String
        var deferred: Bool
    }

    enum Decision { case repair, original, skip }
    private var staged: [String: Intake] = [:]
    private var decisions: [String: CheckedContinuation<Decision, Never>] = [:]
    private var approved: [(String, Decision)] = []
    private var importingID: String?
    private var intakeFolder: URL? { snapshotURL?.appendingPathExtension("intake") }
    private func file(_ ticket: Intake) -> URL? {
        intakeFolder?.appendingPathComponent(ticket.token.uuidString + ".epub")
    }

    var pendingIntakes: [DownloadQueueItem] { items.filter { $0.status == .pendingIntake } }
    func deferred(_ id: String) -> Bool { staged[id]?.deferred == true }
    func stagedSummary(_ id: String) -> String? { staged[id]?.summary }

    // 恢复时沿用原有入库事务。硬链接让移动或回滚不会提前删除暂存原件。
    func restoreFile(id: String, to destination: URL) throws -> Bool {
        guard let ticket = staged[id], let source = file(ticket) else { return false }
        try preserve(source, at: destination)
        return true
    }

    private func preserve(_ source: URL, at destination: URL) throws {
        do { try FileManager.default.linkItem(at: source, to: destination) }
        catch {
            // 个别存储环境不支持硬链接时保留独立副本，不降级为未经确认的入库。
            try FileManager.default.copyItem(at: source, to: destination)
        }
    }

    func requestIntake(id: String, source: URL, summary: String) async throws -> Decision {
        try Task.checkCancellation()
        guard decisions[id] == nil, let index = items.firstIndex(where: { $0.id == id && $0.kind == .wenkuVolume }),
              let folder = intakeFolder, specs[id]?.request != nil, owner != nil else {
            throw CocoaError(.fileWriteUnknown)
        }
        if staged[id] == nil {
            let ticket = Intake(token: UUID(), summary: summary, deferred: !pendingIntakes.isEmpty && pendingIntakes.allSatisfy { deferred($0.id) })
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let target = file(ticket) else { throw CocoaError(.fileWriteUnknown) }
            try preserve(source, at: target)
            staged[id] = ticket
        }
        items[index].status = .pendingIntake
        items[index].detailText = summary
        items[index].fraction = nil
        save()
        pump(lane: .file)
        // 任务仍归队列持有，取消、切换账号和用户选择均通过同一个出口恢复。
        return await withCheckedContinuation { decisions[id] = $0 }
    }

    func deferIntakes() {
        for item in pendingIntakes { staged[item.id]?.deferred = true }
        save()
    }

    func decide(_ ids: Set<String>, _ decision: Decision) {
        for index in items.indices where items[index].status == .pendingIntake {
            let id = items[index].id
            guard ids.contains(id), decisions[id] != nil else { continue }
            items[index].status = .importing
            items[index].detailText = "等待入库"
            approved.append((id, decision))
        }
        importNext()
    }

    // 大批 EPUB 同时解压会抬高内存峰值。入库串行，独立于文件传输名额。
    private func importNext() {
        while importingID == nil, !approved.isEmpty {
            let (id, choice) = approved.removeFirst()
            guard let waiter = decisions.removeValue(forKey: id) else { continue }
            importingID = id
            if let index = items.firstIndex(where: { $0.id == id }) { items[index].detailText = "正在入库" }
            waiter.resume(returning: choice)
        }
    }

    private struct Snapshot: Codable {
        let version: Int
        let scope: String
        let paused: Bool
        let records: [Record]
    }

    private let snapshotURL: URL?
    private var owner: String?
    private var restoring: Record?
    @Published private(set) var recoveryNotice: String?

    // 启动时先重建所有闭包，再统一启动两个通道，防止暂停项或失败项提前执行。
    func restore(scope: String, rebuild: (DownloadRequestSnapshot) -> Void) {
        guard owner == nil else { return }
        owner = scope
        // 暂时无法读取快照时保留文件，避免误删尚可恢复的分卷。
        var canClean = true
        defer {
            if canClean, let folder = intakeFolder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                let keep = Set(staged.values.compactMap { file($0)?.lastPathComponent })
                for url in files where !keep.contains(url.lastPathComponent) { try? FileManager.default.removeItem(at: url) }
            }
        }
        guard let url = snapshotURL, FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let decoder = PropertyListDecoder()
            let saved = try decoder.decode(Snapshot.self, from: Data(contentsOf: url))
            guard saved.version == 1, saved.scope == scope else {
                try FileManager.default.removeItem(at: url)
                return
            }
            isPaused = saved.paused
            var seen = Set<String>()
            var skipped = 0
            for record in saved.records {
                guard seen.insert(record.id).inserted,
                      let request = try? decoder.decode(DownloadRequestSnapshot.self, from: record.request) else {
                    skipped += 1
                    continue
                }
                restoring = record
                rebuild(request)
                restoring = nil
                if specs[record.id] == nil { skipped += 1 }
            }
            if skipped > 0 { recoveryNotice = "有 \(skipped) 项无法恢复，请从作品页重新下载。" }
            setPaused(saved.paused)
        } catch {
            canClean = false
            recoveryNotice = "无法读取上次的下载队列，请重新添加任务。"
        }
    }

    private func save() {
        guard restoring == nil, let url = snapshotURL, let owner else { return }
        do {
            // 在途任务回到同通道队首，后续等待项按用户调整后的真实队位保存。
            let records = (activeItems + failedItems.reversed()).compactMap { item -> Record? in
                guard !isStopping(item.id), let request = specs[item.id]?.request else { return nil }
                let failure: String?
                if case .failed(let message) = item.status {
                    // 服务报错可能包含签名链接、请求头等信息，不把这些内容带到下次启动。
                    let unsafe = message.range(of: #"(?i)https?://|token|cookie|authorization|bearer|password|api[-_]?key"#, options: .regularExpression) != nil
                    failure = unsafe ? "上次下载失败，请重试" : String(message.prefix(300))
                } else { failure = nil }
                return Record(id: item.id, request: request, failure: failure, intake: staged[item.id])
            }
            let snapshot = Snapshot(version: 1, scope: owner, paused: isPaused, records: records)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PropertyListEncoder().encode(snapshot).write(to: url, options: .atomic)
        } catch {
            recoveryNotice = "无法保存下载队列，重启后可能无法恢复。"
        }
    }

    private struct JobSpec {
        let request: Data?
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

    init(maxConcurrentFiles: Int = 2, maxConcurrentOfflineChapters: Int = 1, snapshotURL: URL? = nil) {
        self.snapshotURL = snapshotURL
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
        save()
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
        defer { save() }
        if !paused {
            pump(lane: .file)
            pump(lane: .offlineChapters)
        }
    }

    // 先撤出全部选中的等待项，再停止运行项，避免中途启动本应取消的任务。
    func cancel(ids: Set<String>) {
        let selected = items.filter { ids.contains($0.id) }
        for item in selected where item.status == .queued { cancel(id: item.id) }
        for item in selected where item.status.isActive && item.status != .queued { cancel(id: item.id) }
    }

    func isStopping(_ id: String) -> Bool { runningTasks[id]?.isCancelled == true }

    var activeItems: [DownloadQueueItem] { items.filter { $0.status == .running || $0.status == .importing || $0.status == .pendingIntake } + waiting(in: .file) + waiting(in: .offlineChapters) }
    var failedItems: [DownloadQueueItem] { items.filter { $0.status.isFailed } }
    var completedItems: [DownloadQueueItem] { items.filter { $0.status == .completed || $0.status == .cancelled } }
    var runningCount: Int { items.filter { $0.status == .running }.count }
    var queuedCount: Int { items.filter { $0.status == .queued }.count }
    var activeCount: Int { activeItems.count }
    var failedCount: Int { failedItems.count }
    var hasBannerItems: Bool { isPaused || activeCount > 0 || failedCount > 0 }

    /// 供书架顶部轻量状态条展示的一句话摘要。
    var bannerSummary: String {
        if !pendingIntakes.isEmpty { return "待确认入库 \(pendingIntakes.count) 项 · 下载中 \(runningCount) 项" }
        if items.contains(where: { $0.status == .importing }) { return "正在处理入库" }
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
        request: DownloadRequestSnapshot? = nil,
        onQueued: (@MainActor () -> Void)? = nil,
        onCancelWhileQueued: (@MainActor () -> Void)? = nil,
        work: @escaping WorkClosure
    ) -> Bool {
        if let restoring, restoring.id != id { return false }
        if let owner, let accountScope, owner != accountScope { return false }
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
            accountScope: accountScope ?? (request == nil ? nil : owner),
            status: .queued,
            fraction: nil,
            detailText: "排队中",
            enqueuedAt: now,
            updatedAt: now,
            canRetry: true
        )
        items.insert(item, at: 0)
        var encoded = restoring?.request
        if encoded == nil, snapshotURL != nil, let request {
            do { encoded = try PropertyListEncoder().encode(request) }
            catch { recoveryNotice = "部分下载任务无法保存，请在退出前完成下载。" }
        }
        specs[id] = JobSpec(request: encoded, onQueued: onQueued, onCancelWhileQueued: onCancelWhileQueued, work: work)
        if let ticket = restoring?.intake, kind == .wenkuVolume, let source = file(ticket),
           FileManager.default.fileExists(atPath: source.path), let spec = specs[id] {
            // 已经在本地的文件不需要重新调度网络请求，暂停期间也允许处理。
            staged[id] = ticket
            onQueued?()
            start(id: id, lane: lane, spec: spec)
            items[0].status = .importing
            items[0].detailText = "正在恢复待确认文件"
            return true
        }
        if let failure = restoring?.failure {
            items[0].status = .failed(failure)
            items[0].detailText = failure
            return true
        }
        pendingIDsByLane[lane, default: []].append(id)
        prefetchTask?.cancel()
        defer { save() }
        onQueued?()
        pump(lane: lane)
        return true
    }

    /// 取消单个排队中或进行中的任务。
    func cancel(id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let lane = items[idx].lane
        defer { save() }
        switch items[idx].status {
        case .queued:
            pendingIDsByLane[lane]?.removeAll { $0 == id }
            items[idx].status = .cancelled
            items[idx].fraction = nil
            items[idx].detailText = "已取消"
            items[idx].updatedAt = Date()
            specs[id]?.onCancelWhileQueued?()
        case .running, .pendingIntake, .importing:
            approved.removeAll { $0.0 == id }
            decisions.removeValue(forKey: id)?.resume(returning: .skip)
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

    /// 切换账号时取消并移除非当前账号的任务，避免用新会话重放旧请求。
    func syncAccountScope(_ currentScope: String) {
        prefetchTask?.cancel()
        let changed = owner != nil && owner != currentScope
        defer {
            if changed {
                owner = currentScope
                isPaused = false
                recoveryNotice = nil
                save()
            }
        }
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
        defer { save() }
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
        defer { save() }
        let finishedIDs = Set(items.filter { $0.status.isFinished }.map(\.id))
        items.removeAll { finishedIDs.contains($0.id) }
        for id in finishedIDs {
            specs[id] = nil
        }
    }

    func remove(id: String) {
        guard let item = items.first(where: { $0.id == id }), item.status.isFinished else { return }
        defer { save() }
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
        guard !isPaused, restoring == nil else { return }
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
        defer { save() }
        attempts[id] = nil
        runningTasks[id] = nil
        if let ticket = staged.removeValue(forKey: id), let url = file(ticket) {
            try? FileManager.default.removeItem(at: url)
        }
        if importingID == id { importingID = nil; importNext() }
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
            case .queued, .running, .pendingIntake, .importing:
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
