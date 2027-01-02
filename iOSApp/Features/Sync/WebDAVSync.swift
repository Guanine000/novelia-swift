import Foundation
import Network
import Security
import SwiftUI
import UIKit

/// WebDAV 同步的设置、任务与界面进度；由 `LocalAppServices` 持有唯一实例。
/// 手动同步由书库与设置页触发；自动同步由 App 集成层转交前后台、网络与本机改动事件，
/// 是否真正执行由 `WebDAVAutoSyncPolicy` 判断，两者共用同一执行路径，同一时间只跑一个同步。
@MainActor
final class WebDAVSyncStore: ObservableObject {
    @Published var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: SettingsKey.WebDAV.enabled)
            if !isEnabled { cancelAutomaticSync() }
        }
    }
    @Published var address: String {
        didSet {
            defaults.set(address, forKey: SettingsKey.WebDAV.address)
            updateETagWarning()
        }
    }
    @Published var username: String { didSet { defaults.set(username, forKey: SettingsKey.WebDAV.username) } }
    @Published var syncBooks: Bool { didSet { defaults.set(syncBooks, forKey: SettingsKey.WebDAV.syncBooks) } }
    @Published var syncTags: Bool { didSet { defaults.set(syncTags, forKey: SettingsKey.WebDAV.syncTags) } }
    @Published var syncBackgrounds: Bool { didSet { defaults.set(syncBackgrounds, forKey: SettingsKey.WebDAV.syncBackgrounds) } }
    @Published var syncFonts: Bool { didSet { defaults.set(syncFonts, forKey: SettingsKey.WebDAV.syncFonts) } }
    @Published var syncCharacters: Bool { didSet { defaults.set(syncCharacters, forKey: SettingsKey.WebDAV.syncCharacters) } }
    @Published var syncStatistics: Bool { didSet { defaults.set(syncStatistics, forKey: SettingsKey.WebDAV.syncStatistics) } }
    @Published var autoSyncEnabled: Bool {
        didSet {
            defaults.set(autoSyncEnabled, forKey: SettingsKey.WebDAV.autoSync)
            if autoSyncEnabled { requestAutomaticSync(.foreground) } else { cancelAutomaticSync() }
        }
    }
    @Published var password: String = ""
    @Published private(set) var isSyncing = false
    @Published private(set) var progressDetail = ""
    @Published private(set) var completedUnits = 0
    @Published private(set) var totalUnits = 1
    @Published var message: String?
    /// 旧版留下的服务器版本缺失记录，设置页提示新版会停止不可靠的内容同步。
    @Published private(set) var serverLacksETag = false

    private let local: any WebDAVSyncLocalState
    private let statistics: any ReadingStatisticsSyncing
    /// 云端书籍：同步只取回记录与封面，打开时由 `downloadCloudBook` 下载文件。
    let cloudBooks: CloudBookStore
    /// 正在按需下载的云端书籍（书库键）与进度。
    @Published private(set) var downloadingCloudBook: String?
    @Published private(set) var cloudDownloadProgress = 0.0

    private let defaults: UserDefaults
    private let passwordStore: WebDAVPasswordStore
    /// 内容同步与云端删除都会写清单，经此串行执行；按需下载不写清单，不经过这里。
    private let manifestGate = WebDAVManifestWriteGate()
    /// 最近的同步阶段，用于失败提示。
    private var stage = WebDAVSyncProgress().stage

    // MARK: 自动同步状态
    private var autoState: WebDAVAutoSyncState {
        didSet {
            guard autoState != oldValue, let data = try? JSONEncoder().encode(autoState) else { return }
            defaults.set(data, forKey: SettingsKey.WebDAV.autoSyncState)
        }
    }
    /// 书库由 RootView 持有，集成层启动自动同步时交给本 Store。
    private var webLibrary: (any SyncBookLibrary<DownloadedWebNovel>)?
    private var wenkuLibrary: (any SyncBookLibrary<LocalWenkuEPUB>)?
    private var isAppActive = true
    private var isNetworkAvailable = true
    private var isNetworkConstrained = false
    private var pathMonitor: NWPathMonitor?
    private var automaticTask: Task<Void, Never>?
    private var pendingLocalChange: Task<Void, Never>?
    /// 同步进行中又发生本机改动时，结束后再判断一次。
    private var recheckAfterSync = false
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    init(local: any WebDAVSyncLocalState, statistics: any ReadingStatisticsSyncing, cloudBooks: CloudBookStore,
         defaults: UserDefaults = .standard, passwordStore: WebDAVPasswordStore? = nil) {
        self.defaults = defaults
        self.passwordStore = passwordStore ?? .keychain
        self.local = local
        self.statistics = statistics
        self.cloudBooks = cloudBooks
        isEnabled = defaults.object(forKey: SettingsKey.WebDAV.enabled) as? Bool ?? false
        syncBooks = defaults.object(forKey: SettingsKey.WebDAV.syncBooks) as? Bool ?? true
        syncTags = defaults.object(forKey: SettingsKey.WebDAV.syncTags) as? Bool ?? true
        syncBackgrounds = defaults.bool(forKey: SettingsKey.WebDAV.syncBackgrounds)
        syncFonts = defaults.bool(forKey: SettingsKey.WebDAV.syncFonts)
        syncCharacters = defaults.object(forKey: SettingsKey.WebDAV.syncCharacters) as? Bool ?? true
        syncStatistics = defaults.bool(forKey: SettingsKey.WebDAV.syncStatistics)
        autoSyncEnabled = defaults.bool(forKey: SettingsKey.WebDAV.autoSync)
        autoState = defaults.data(forKey: SettingsKey.WebDAV.autoSyncState)
            .flatMap { try? JSONDecoder().decode(WebDAVAutoSyncState.self, from: $0) } ?? WebDAVAutoSyncState()
        address = defaults.string(forKey: SettingsKey.WebDAV.address) ?? ""
        username = defaults.string(forKey: SettingsKey.WebDAV.username) ?? ""
        password = self.passwordStore.password(for: address, username: username) ?? ""
        updateETagWarning()
    }

    // 恢复时暂停同步。只恢复地址不能把本机旧密码携带到另一台服务器。
    func stageBackupPassword(_ d: ServiceBackup.DAV) throws -> Data? {
        guard !isSyncing, downloadingCloudBook == nil else { throw ServiceBackupIssue.busy }
        let previous = passwordStore.load()
        try passwordStore.saveBound(d.password ?? "", address: d.address, username: d.username)
        return previous
    }

    func undoBackupPassword(_ previous: Data?) throws {
        do { try passwordStore.save(previous ?? Data()) } catch {
            isEnabled = false
            throw ServiceBackupIssue.rollback
        }
    }

    func commitBackupSettings(_ d: ServiceBackup.DAV) {
        isEnabled = false
        autoSyncEnabled = false
        password = d.password ?? ""
        address = d.address
        username = d.username
        syncBooks = d.books
        syncTags = d.tags
        syncBackgrounds = d.backgrounds
        syncFonts = d.fonts
        syncCharacters = d.characters
        syncStatistics = d.statistics
        autoState = WebDAVAutoSyncState()
        autoSyncEnabled = d.automatic
    }

    private var trimmedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func updateETagWarning() {
        let flagged = defaults.string(forKey: SettingsKey.WebDAV.manifestWithoutETag)
        serverLacksETag = flagged != nil && flagged == trimmedAddress
    }

    private func recordETagSupport(lacking: Bool) {
        if lacking { defaults.set(trimmedAddress, forKey: SettingsKey.WebDAV.manifestWithoutETag) }
        else { defaults.removeObject(forKey: SettingsKey.WebDAV.manifestWithoutETag) }
        updateETagWarning()
    }

    private var options: WebDAVSyncOptions {
        WebDAVSyncOptions(books: syncBooks, tags: syncTags, backgrounds: syncBackgrounds, fonts: syncFonts, characters: syncCharacters)
    }

    private var hasContentOptions: Bool { options.books || options.tags || options.backgrounds || options.fonts || options.characters }

    /// 立即同步：开启的清单内容，以及开启时的阅读时长。
    func sync(web: any SyncBookLibrary<DownloadedWebNovel>, wenku: any SyncBookLibrary<LocalWenkuEPUB>) async {
        guard isEnabled else {
            message = "WebDAV 同步已关闭，请先在“我的 → WebDAV 同步”中开启。"
            return
        }
        guard !isSyncing else { return }
        guard hasContentOptions || syncStatistics else {
            message = "请至少开启一项同步内容。"
            return
        }
        await run(web: web, wenku: wenku, content: hasContentOptions, statistics: syncStatistics, trigger: nil)
    }

    /// 阅读时长使用独立清单；该按钮只传输统计，不触发书籍/背景文件同步。
    func syncReadingStatistics() async {
        guard isEnabled, syncStatistics else {
            message = "请先开启 WebDAV 总开关和阅读时长同步。"
            return
        }
        guard !isSyncing else { return }
        await run(web: nil, wenku: nil, content: false, statistics: true, trigger: nil)
    }

    /// 执行一次同步。`trigger` 为 nil 表示手动同步；两者都记录自动同步状态。
    /// 清单内容失败时不再同步阅读时长；阅读时长失败（如服务器不支持 ETag）不影响已完成的内容同步，
    /// 两者分别记录失败与退避。
    private func run(web: (any SyncBookLibrary<DownloadedWebNovel>)?, wenku: (any SyncBookLibrary<LocalWenkuEPUB>)?,
                     content: Bool, statistics syncsStatistics: Bool, trigger: WebDAVAutoSyncTrigger?) async {
        let options = options
        let prefix = trigger == nil ? "" : "自动"
        let triggerLabel = trigger == nil ? "manual" : "auto"
        let startedAt = MonotonicInstant.now
        let syncLogger = ShareableLogger(category: "webdav")
        syncLogger.notice(AppDiagnosticMessage.webdavSyncStarted(trigger: triggerLabel, content: content, statistics: syncsStatistics))
        isSyncing = true
        message = nil
        show(WebDAVSyncProgress())
        defer {
            isSyncing = false
            finishAutomaticRun()
        }
        do {
            try await web?.prepareForSync()
            try await wenku?.prepareForSync()
        } catch {
            let nsError = error as NSError
            syncLogger.error(AppDiagnosticMessage.webdavSyncFailed(trigger: triggerLabel, stage: "prepare", domain: nsError.domain, code: nsError.code, elapsedMs: DiagnosticContext.milliseconds(since: startedAt)))
            message = "书库读取失败，本轮同步未开始。"
            return
        }
        // 目录缓存：自动同步跳过已确认的目录检查；手动同步先清空，重新完整检查一次。失败时清空。
        let folderCache = WebDAVFolderCache(defaults: defaults)
        if trigger == nil { folderCache.clear() }
        let client: WebDAVClient
        do {
            let account = username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !account.isEmpty, !account.contains(":"), !password.isEmpty else {
                throw WebDAVSyncError.missingCredentials
            }
            try passwordStore.saveBound(password, address: address, username: username)
            client = try WebDAVClient(address: address.trimmingCharacters(in: .whitespacesAndNewlines),
                                      username: account, password: password, folderCache: folderCache)
        } catch {
            let nsError = error as NSError
            syncLogger.error(AppDiagnosticMessage.webdavSyncFailed(trigger: triggerLabel, stage: "credentials", domain: nsError.domain, code: nsError.code, elapsedMs: DiagnosticContext.milliseconds(since: startedAt)))
            message = prefix + "同步失败：\(error.localizedDescription)"
            return
        }

        var summary = ""
        var totalImported = 0
        var totalRemoved = 0
        var totalRepaired = 0
        if content, let web, let wenku {
            autoState.content.lastAttempt = Date()
            let before = WebDAVAutoSyncPolicy.fingerprint(local: local, web: web, wenku: wenku, options: options)
            var diagnosticStage = "content"
            do {
                if manifestGate.isBusy { progressDetail = "正在等待云端删除完成…" }
                let result: WebDAVSyncRunResult
                if options.books || options.tags || options.backgrounds || options.fonts {
                    result = try await manifestGate.run {
                    try await WebDAVSyncEngine.runRetryingConcurrentChange {
                        // 手动同步核对服务器 blobs/ 并补传缺失文件；自动同步为节省请求不核对。
                        WebDAVSyncEngine(remote: client, local: local, web: web, wenku: wenku,
                                         options: options, defaults: defaults, cloud: cloudBooks,
                                         verifiesBlobs: trigger == nil) { [weak self] in self?.show($0) }
                    }
                }
                } else { result = .init(imported: 0, removedLocal: 0, lacksETag: false) }
                var missingPortraits = 0
                if options.characters, let characters = local.characterSync {
                    diagnosticStage = "characters"
                    stage = "同步人物卡与角色图片"
                    progressDetail = "正在同步人物资料与角色图片…"
                    missingPortraits = try await manifestGate.run {
                        let remote = try WebDAVClient(address: self.trimmedAddress, username: self.username.trimmingCharacters(in: .whitespacesAndNewlines), password: self.password, folderCache: folderCache, characterCards: true)
                        return try await CharacterWebDAVSync.run(remote: remote, local: characters, verifiesImages: trigger == nil)
                    }
                }
                if options.books, web.books.contains(where: { $0.novel.isRemote }) || !cloudBooks.webBooks.isEmpty || !local.webEPUBMaps.isEmpty || local.readingPositions.keys.contains(where: { $0.hasPrefix("webepub:") }) {
                    diagnosticStage = "webEPUBIdentity"
                    stage = "同步网络小说章节进度与书签"
                    try await manifestGate.run {
                        let identity = try WebDAVClient(address: self.trimmedAddress, username: self.username.trimmingCharacters(in: .whitespacesAndNewlines), password: self.password, folderCache: folderCache, webEPUBIdentity: true)
                        try await WebNovelEPUBIdentitySync.run(remote: identity, local: self.local)
                    }
                }
                let imported = result.imported
                totalImported = imported
                totalRemoved = result.removedLocal
                totalRepaired = result.repairedBlobs
                recordETagSupport(lacking: result.lacksETag)
                autoState.content.lastSuccess = Date()
                autoState.content.failures = 0
                autoState.content.syncedFingerprint = WebDAVAutoSyncPolicy.acknowledgedFingerprint(
                    before: before, after: WebDAVAutoSyncPolicy.fingerprint(local: local, web: web, wenku: wenku, options: options))
                let cloudCount = cloudBooks.webBooks.count + cloudBooks.wenkuBooks.count
                summary = (options.books ? "云端新增 \(imported) 本书；本机网络小说 \(web.books.count) 本、文库 \(wenku.books.count) 本，未下载 \(cloudCount) 本。" : "")
                    + (options.tags ? "已同步屏蔽标签。" : "") + (options.backgrounds ? "已同步阅读背景。" : "")
                    + (options.fonts ? "已同步导入字体。" : "")
                    + (options.characters ? "已同步人物卡与角色图片。" : "")
                    + (missingPortraits > 0 ? "有\(missingPortraits)张角色图片缺失，请在仍有图片的设备同步补传。" : "")
                    + (result.removedLocal > 0 ? "其他设备已从云端删除 \(result.removedLocal) 本书，本机副本已一并删除。" : "")
                    + (result.repairedBlobs > 0 ? "已补传 \(result.repairedBlobs) 个云端缺失的文件。" : "")
                    + Self.missingSummary(result)
            } catch {
                let elapsed = DiagnosticContext.milliseconds(since: startedAt)
                if isCancellation(error) {
                    syncLogger.notice(AppDiagnosticMessage.webdavSyncCancelled(trigger: triggerLabel, stage: diagnosticStage, elapsedMs: elapsed))
                    cancelled(prefix)
                } else {
                    let nsError = error as NSError
                    syncLogger.error(AppDiagnosticMessage.webdavSyncFailed(trigger: triggerLabel, stage: diagnosticStage, domain: nsError.domain, code: nsError.code, elapsedMs: elapsed))
                    folderCache.clear()
                    autoState.content.failures += 1
                    let code = (error as? URLError).map { "（网络错误 \($0.code.rawValue)）" } ?? ""
                    message = prefix + "同步失败（\(stage)）\(code)：\(error.localizedDescription)"
                }
                return
            }
        }

        if syncsStatistics {
            autoState.statistics.lastAttempt = Date()
            stage = "同步阅读时长"
            progressDetail = "正在合并多设备阅读统计…"
            if !content {
                completedUnits = 0
                totalUnits = 1
            }
            do {
                if !content {
                    try await client.verifyConnection()
                    try await client.prepareFolders()
                }
                // 手动同步不用缓存，重新读取全部设备文件。
                let saved = trigger == nil ? nil : loadStatisticsCache()
                let cache = saved?.server == client.serverKey ? saved! : ReadingStatisticsSyncCache(server: client.serverKey)
                let snapshot = statistics.syncSnapshot()
                let before = WebDAVAutoSyncPolicy.fingerprint(statistics: snapshot)
                let (merged, updatedCache) = try await ReadingStatisticsSynchronizer(remote: client)
                    .sync(snapshot, deviceID: statistics.syncDeviceID, cache: cache)
                statistics.applySynced(merged)
                saveStatisticsCache(updatedCache)
                autoState.statistics.lastSuccess = Date()
                autoState.statistics.failures = 0
                autoState.statistics.syncedFingerprint = WebDAVAutoSyncPolicy.acknowledgedFingerprint(
                    before: before, after: WebDAVAutoSyncPolicy.fingerprint(statistics: statistics.syncSnapshot()))
                completedUnits = totalUnits
                progressDetail = "同步完成"
                summary += content ? "已合并阅读时长。" : "已合并各设备阅读统计。"
            } catch {
                let elapsed = DiagnosticContext.milliseconds(since: startedAt)
                if isCancellation(error) {
                    syncLogger.notice(AppDiagnosticMessage.webdavSyncCancelled(trigger: triggerLabel, stage: "statistics", elapsedMs: elapsed))
                    cancelled(prefix)
                    return
                }
                let nsError = error as NSError
                syncLogger.error(AppDiagnosticMessage.webdavSyncFailed(trigger: triggerLabel, stage: "statistics", domain: nsError.domain, code: nsError.code, elapsedMs: elapsed))
                folderCache.clear()
                autoState.statistics.failures += 1
                let failure = "阅读时长同步失败：\(error.localizedDescription)"
                message = content ? prefix + "同步完成：" + summary + failure : prefix + failure
                return
            }
        }
        syncLogger.notice(AppDiagnosticMessage.webdavSyncCompleted(
            trigger: triggerLabel,
            content: content,
            statistics: syncsStatistics,
            imported: totalImported,
            removed: totalRemoved,
            repaired: totalRepaired,
            elapsedMs: DiagnosticContext.milliseconds(since: startedAt)
        ))
        message = content ? prefix + "同步完成：" + summary : prefix + "阅读时长同步完成，" + summary
    }

    private func loadStatisticsCache() -> ReadingStatisticsSyncCache? {
        defaults.data(forKey: SettingsKey.WebDAV.statisticsCache)
            .flatMap { try? JSONDecoder().decode(ReadingStatisticsSyncCache.self, from: $0) }
    }

    /// 只在统计已套用到本机后保存，保证缓存记下的设备版本都已合并进本机数据。
    private func saveStatisticsCache(_ cache: ReadingStatisticsSyncCache) {
        if let data = try? JSONEncoder().encode(cache) {
            defaults.set(data, forKey: SettingsKey.WebDAV.statisticsCache)
        }
    }

    // MARK: 云端书籍

    /// 从云端删除书籍（书库键）：移除书目与不再引用的文件并记下删除时间，其他设备之后不会再上传或恢复它们。
    /// 正在同步时等同步写完清单后再执行，避免同步写回旧清单使删除的书重新出现。返回实际从云端清单移除的书数。
    @discardableResult
    func deleteFromCloud(keys: Set<String>) async throws -> Int {
        let account = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEnabled, !account.isEmpty, !account.contains(":"), !password.isEmpty else {
            throw WebDAVSyncError.missingCredentials
        }
        let client = try WebDAVClient(address: address.trimmingCharacters(in: .whitespacesAndNewlines),
                                      username: account, password: password,
                                      folderCache: WebDAVFolderCache(defaults: defaults))
        let removed = try await manifestGate.run { try await WebDAVCloudBookDeleter.delete(keys, from: client) }
        cloudBooks.remove(keys: keys)
        return removed
    }

    /// 显式更新本机已有的网络小说 EPUB；不通过网站重新生成，保证两端使用同一文件哈希。
    func updateWebNovelEPUBFromCloud(_ book: DownloadedWebNovel,
                                    web: any SyncBookLibrary<DownloadedWebNovel>) async throws -> WebDAVEPUBUpdater.Result {
        guard !isSyncing, downloadingCloudBook == nil else { throw WebDAVEPUBUpdateError.busy }
        let account = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEnabled, syncBooks, !account.isEmpty, !account.contains(":"), !password.isEmpty else {
            throw WebDAVEPUBUpdateError.disabled
        }
        let client = try WebDAVClient(address: trimmedAddress, username: account, password: password)
        isSyncing = true
        show(WebDAVSyncProgress(stage: "从 WebDAV 更新 EPUB", detail: "正在读取云端版本…"))
        defer { isSyncing = false; finishAutomaticRun() }
        let result = try await manifestGate.run {
            let identity = try WebDAVClient(address: self.trimmedAddress, username: account, password: self.password, webEPUBIdentity: true)
            try await WebNovelEPUBIdentitySync.run(remote: identity, local: self.local)
            return try await WebDAVEPUBUpdater.run(book: book, remote: client, library: web, local: local) { detail in
                self.progressDetail = detail
            }
        }
        cloudBooks.remove(webID: book.id)
        completedUnits = totalUnits
        progressDetail = "云端 EPUB 与阅读状态已取回"
        return result
    }

    /// 下载云端书籍的全部文件并导入书库，成功后移除云端记录。与同步互不阻塞；同一时间只下载一本。
    func downloadCloudBook(key: String, web: any SyncBookLibrary<DownloadedWebNovel>,
                           wenku: any SyncBookLibrary<LocalWenkuEPUB>) async throws {
        guard downloadingCloudBook == nil else { return }
        let account = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEnabled, !account.isEmpty, !account.contains(":"), !password.isEmpty else {
            throw WebDAVSyncError.missingCredentials
        }
        downloadingCloudBook = key
        cloudDownloadProgress = 0
        defer { downloadingCloudBook = nil }
        let client = try WebDAVClient(address: address.trimmingCharacters(in: .whitespacesAndNewlines),
                                      username: account, password: password,
                                      folderCache: WebDAVFolderCache(defaults: defaults))
        let progress: (Int, Int) -> Void = { [weak self] done, total in
            self?.cloudDownloadProgress = Double(done) / Double(max(total, 1))
        }
        do {
            if let book = cloudBooks.webBooks.first(where: { $0.libraryKey == key }) {
                let files = try await WebDAVCloudBookDownloader.download(book.assets, from: client, onProgress: progress)
                defer { files.values.forEach { try? FileManager.default.removeItem(at: $0) } }
                try await web.restoreFromSync(book.record, files: files)
                cloudBooks.remove(webID: book.record.id)
            } else if let book = cloudBooks.wenkuBooks.first(where: { $0.libraryKey == key }) {
                // 封面缺失只是没有封面，书照常下载。
                let files = try await WebDAVCloudBookDownloader.download(
                    book.assets, from: client, optionalFilenames: Set([book.record.coverFilename].compactMap { $0 }),
                    onProgress: progress)
                defer { files.values.forEach { try? FileManager.default.removeItem(at: $0) } }
                try await wenku.restoreFromSync(book.record, files: files)
                cloudBooks.remove(wenkuID: book.record.id)
            } else {
                throw WebDAVSyncError.invalidAsset
            }
        } catch WebDAVSyncError.missingBlob {
            // 书库据此显示“云端文件缺失”，并提供从云端删除。
            cloudBooks.markMissingFile(key: key)
            throw WebDAVSyncError.missingBlob
        }
    }

    /// 缺失书籍列出书名（最多 3 本）；其他缺失文件（如字体、背景）只报数量。
    private static func missingSummary(_ result: WebDAVSyncRunResult) -> String {
        let titles = result.missingCloudBookTitles
        if !titles.isEmpty {
            let named = titles.prefix(3).map { "《\($0)》" }.joined()
            let more = titles.count > 3 ? "等 \(titles.count) 本书" : ""
            return "\(named)\(more)的云端文件缺失、本机也没有，已在书库中标记，可从云端删除，或在仍有它们的设备上手动同步。"
        }
        guard result.unrepairedBlobs > 0 else { return "" }
        return "云端仍缺少 \(result.unrepairedBlobs) 个文件，本机没有可补传的副本，请在仍有这些内容的设备上手动同步。"
    }

    private func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private func cancelled(_ prefix: String) {
        progressDetail = "已取消同步"
        message = prefix + "同步已取消。已完成的文件不会回滚；远端目录清单只在最后阶段写入。"
    }

    // MARK: 自动同步

    /// 由 App 集成层在根视图出现时调用一次；之后开始响应前后台、网络和本机改动。
    func startAutomaticSync(web: any SyncBookLibrary<DownloadedWebNovel>, wenku: any SyncBookLibrary<LocalWenkuEPUB>) {
        webLibrary = web
        wenkuLibrary = wenku
        if pathMonitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                let available = path.status == .satisfied
                let constrained = path.isConstrained
                Task { @MainActor in self?.networkDidChange(available: available, constrained: constrained) }
            }
            monitor.start(queue: DispatchQueue(label: "cc.novelia.webdav.network", qos: .utility))
            pathMonitor = monitor
        }
        requestAutomaticSync(.foreground)
    }

    func scenePhaseDidChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isAppActive = true
            requestAutomaticSync(.foreground)
        case .background:
            isAppActive = false
            pendingLocalChange?.cancel()
            pendingLocalChange = nil
            // 正在进行的同步也申请后台时间，让它尽量完成。
            if isSyncing { beginBackgroundTime() } else { requestAutomaticSync(.background) }
        default:
            break
        }
    }

    /// 本机书库或标签有变化：合并一段时间内的连续改动后再判断是否推送。
    func localStateDidChange() {
        guard autoSyncEnabled, isEnabled, isAppActive else { return }
        pendingLocalChange?.cancel()
        pendingLocalChange = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(WebDAVAutoSyncPolicy.localChangeDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.pendingLocalChange = nil
            self?.requestAutomaticSync(.localChange)
        }
    }

    /// 取消正在进行的自动同步和等待中的延迟推送；手动同步由发起的页面自行取消。
    func cancelAutomaticSync() {
        pendingLocalChange?.cancel()
        pendingLocalChange = nil
        automaticTask?.cancel()
        recheckAfterSync = false
    }

    private func networkDidChange(available: Bool, constrained: Bool) {
        let restored = available && !isNetworkAvailable
        isNetworkAvailable = available
        isNetworkConstrained = constrained
        if restored && isAppActive { requestAutomaticSync(.networkRestored) }
    }

    private func requestAutomaticSync(_ trigger: WebDAVAutoSyncTrigger) {
        guard autoSyncEnabled, isEnabled, let web = webLibrary, let wenku = wenkuLibrary else { return }
        guard !isSyncing else {
            if trigger == .localChange { recheckAfterSync = true }
            return
        }
        // 断网时等网络恢复；低数据模式下不自动传输。凭据不完整时静默跳过，手动同步会给出提示。
        guard isNetworkAvailable, !isNetworkConstrained, hasCredentials else { return }
        let content = hasContentOptions && WebDAVAutoSyncPolicy.shouldSync(
            trigger, part: autoState.content,
            fingerprint: WebDAVAutoSyncPolicy.fingerprint(local: local, web: web, wenku: wenku, options: options))
        // 本机改动事件只来自书库与标签，阅读时长由前后台切换与网络恢复带上。
        let statistics = syncStatistics && trigger != .localChange && WebDAVAutoSyncPolicy.shouldSync(
            trigger, part: autoState.statistics,
            fingerprint: WebDAVAutoSyncPolicy.fingerprint(statistics: self.statistics.syncSnapshot()))
        guard content || statistics else { return }
        if !isAppActive { beginBackgroundTime() }
        automaticTask = Task { [weak self] in
            await self?.run(web: web, wenku: wenku, content: content, statistics: statistics, trigger: trigger)
            self?.automaticTask = nil
        }
    }

    private var hasCredentials: Bool {
        let account = username.trimmingCharacters(in: .whitespacesAndNewlines)
        return !account.isEmpty && !account.contains(":") && !password.isEmpty
            && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func finishAutomaticRun() {
        endBackgroundTime()
        if recheckAfterSync && isAppActive {
            recheckAfterSync = false
            localStateDidChange()
        }
    }

    /// 进入背景后系统只给几十秒；到期时取消自动同步。清单在最后写入，中断不会留下不一致的清单，
    /// 未推送的改动仍反映在指纹上，下次回到前台会再同步。
    private func beginBackgroundTime() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "WebDAVSync") { [weak self] in
            MainActor.assumeIsolated {
                self?.automaticTask?.cancel()
                self?.endBackgroundTime()
            }
        }
    }

    private func endBackgroundTime() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func show(_ progress: WebDAVSyncProgress) {
        stage = progress.stage
        progressDetail = progress.detail
        completedUnits = progress.completedUnits
        totalUnits = progress.totalUnits
    }

}

/// 同步凭据的访问边界；生产沿用既有 Keychain 服务，隔离组装可提供内存读写。
@MainActor
struct WebDAVPasswordStore {
    let load: () -> Data?
    let save: (Data) throws -> Void

    // Keychain 与 defaults 无法原子提交。新值绑定服务器和账号，强退后旧地址不能读到新密码。
    // 0xff 不可能是旧 UTF-8 密码的开头，旧条目在下次保存时自然升级。
    private struct Bound: Codable {
        let address, username, password: String
    }

    func saveBound(_ password: String, address: String, username: String) throws {
        let record = Bound(address: address, username: username, password: password)
        try save(Data([0xff]) + JSONEncoder().encode(record))
    }

    func password(for address: String, username: String) -> String? {
        guard let data = load() else { return nil }
        guard data.first == 0xff else { return String(data: data, encoding: .utf8) }
        guard let record = try? JSONDecoder().decode(Bound.self, from: data.dropFirst()),
              record.address == address, record.username == username else { return nil }
        return record.password
    }

    private static let keychainService = "cc.novelia.ios.port.webdav"
    static let keychain = WebDAVPasswordStore(load: { readPassword() }, save: { try savePassword($0) })

    private static func savePassword(_ value: Data) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: keychainService,
                                    kSecAttrAccount as String: "password"]
        let updated = SecItemUpdate(query as CFDictionary,
                                    [kSecValueData as String: value] as CFDictionary)
        if updated == errSecSuccess {
#if targetEnvironment(macCatalyst)
            MacCatalystLocalKeychainFallback.delete(service: keychainService, account: "password")
#endif
            return
        }
        if updated != errSecItemNotFound {
#if targetEnvironment(macCatalyst)
            if (updated == errSecMissingEntitlement || updated == errSecNotAvailable),
               MacCatalystLocalKeychainFallback.save(value, service: keychainService, account: "password") {
                return
            }
#endif
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(updated))
        }
        var attributes = query
        attributes[kSecValueData as String] = value
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let result = SecItemAdd(attributes as CFDictionary, nil)
        if result == errSecSuccess {
#if targetEnvironment(macCatalyst)
            MacCatalystLocalKeychainFallback.delete(service: keychainService, account: "password")
#endif
            return
        }
#if targetEnvironment(macCatalyst)
        if (result == errSecMissingEntitlement || result == errSecNotAvailable),
           MacCatalystLocalKeychainFallback.save(value, service: keychainService, account: "password") {
            return
        }
#endif
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(result))
    }

    private static func readPassword() -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: keychainService,
                                    kSecAttrAccount as String: "password",
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data {
            return data
        }
#if targetEnvironment(macCatalyst)
        return MacCatalystLocalKeychainFallback.read(service: keychainService, account: "password")

#else
        return nil
#endif
    }
}

struct WebDAVSyncView: View {
    @EnvironmentObject private var syncStore: WebDAVSyncStore
    @EnvironmentObject private var webDownloads: WebNovelDownloadStore
    @EnvironmentObject private var wenkuDownloads: WenkuLocalLibraryStore

    var body: some View {
        Form {
            Section {
                Toggle("启用 WebDAV 同步", isOn: $syncStore.isEnabled)
            } footer: {
                Text("关闭后，书库中的同步操作会停止；已保存的服务器地址和凭据会保留。")
            }
            Section {
                Toggle("自动同步", isOn: $syncStore.autoSyncEnabled)
                    .disabled(!syncStore.isEnabled)
                // 自动同步依赖 iOS 给的前后台时间，不保证每次都完成，提醒用户以手动同步为主。
                Label {
                    Text("此功能不够可靠，建议多手动同步")
                        .font(.subheadline.weight(.semibold))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .foregroundStyle(NoveliaStyle.warning)
                .listRowBackground(NoveliaStyle.warning.opacity(0.12))
                .accessibilityLabel("提醒：自动同步不够可靠，建议多手动同步")
            } footer: {
                Text("默认关闭。开启后，回到前台时如距上次同步超过 10 分钟会自动同步；书籍、进度、系列或标签有改动时，在离开 App 或改动停止约 1 分钟后推送。断网时等待网络恢复，低数据模式下暂停，失败后逐步延长重试间隔。阅读背景和字体随回到前台的同步带上；开启阅读时长同步时，离开 App 会推送新的阅读时长，回到前台时取回其他设备的时长。")
            }
            Section {
                Toggle("书籍同步", isOn: $syncStore.syncBooks)
                Toggle("标签同步", isOn: $syncStore.syncTags)
                Toggle("阅读背景同步", isOn: $syncStore.syncBackgrounds)
                Toggle("导入字体同步", isOn: $syncStore.syncFonts)
                Toggle("人物卡与角色图片同步", isOn: $syncStore.syncCharacters)
            } header: {
                Text("同步内容")
            } footer: {
                Text("书籍同步上传本机书籍，并取回其他设备的书籍记录、EPUB 封面、阅读进度和书库系列，其他设备的书在打开时才下载；标签同步包含屏蔽与解除屏蔽记录。背景包含浅深色颜色及竖横屏图片；字体同步仅包含导入的字体文件，请确认字体许可允许同步。可独立开启，关闭的内容会保留在云端，不参与本次同步。")
            }
            .disabled(syncStore.isSyncing)
            Section {
                Toggle("阅读时长同步", isOn: $syncStore.syncStatistics)
                Button {
                    Task { await syncStore.syncReadingStatistics() }
                } label: {
                    Label("同步阅读时长", systemImage: "clock.arrow.circlepath")
                }
                .disabled(syncStore.isSyncing || !syncStore.isEnabled || !syncStore.syncStatistics)
            } header: {
                Text("阅读时长")
            } footer: {
                Text("默认关闭。使用下方服务器设置合并各设备的每日与逐书时长；开启后“立即同步”和自动同步都会包含阅读时长，重复同步不会重复累计。每台设备只写自己的统计文件，可在“阅读统计”中按设备查看。关闭记录也可同步已有统计。")
            }
            .disabled(syncStore.isSyncing)
            Section {
                TextField("https://example.com/dav/", text: $syncStore.address)
                    .textInputAutocapitalization(.never)
                    .compatAutocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("用户名", text: $syncStore.username)
                    .textInputAutocapitalization(.never)
                    .compatAutocorrectionDisabled()
                SecureField("密码或应用密码", text: $syncStore.password)
                if syncStore.serverLacksETag {
                    Label {
                        Text("此服务器此前未返回清单 ETag。新版会尝试查询可靠版本；无法确认时停止内容同步，请检查 WebDAV 服务兼容性。")
                            .font(.footnote)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .foregroundStyle(NoveliaStyle.warning)
                }
            } header: {
                Text("服务器")
            }
            Section {
                Button {
                    Task { await syncStore.sync(web: webDownloads, wenku: wenkuDownloads) }
                } label: {
                    if syncStore.isSyncing { ProgressView("正在同步…") }
                    else { Label("立即同步", systemImage: "arrow.triangle.2.circlepath") }
                }
                .disabled(syncStore.isSyncing || !syncStore.isEnabled)
                if syncStore.isSyncing {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: Double(syncStore.completedUnits),
                                     total: Double(syncStore.totalUnits))
                            .tint(.accentColor)
                        Text(syncStore.progressDetail)
                            .font(.footnote)
                            .lineLimit(2)
                        Text("\(syncStore.completedUnits) / \(syncStore.totalUnits) · \(Int(Double(syncStore.completedUnits) / Double(syncStore.totalUnits) * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let message = syncStore.message { Text(message).font(.footnote) }
            } footer: {
                Text("使用 HTTPS WebDAV。下载文件、阅读位置和屏蔽标签保存在服务器的 NoveliaSync/v1 文件夹；冲突时按每本书的下载或导入时间保留较新版本。标签按每个标签最后修改时间合并，解除屏蔽也会同步。其他设备的书显示为“未下载”，打开时再下载；本地删除不会删除云端副本，之后会显示为未下载。请使用可信服务器：同步内容未端到端加密。用户名保存在本机设置，密码保存在钥匙串。")
            }
        }
        .navigationTitle("WebDAV 同步")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct WebDAVSyncProgressPanel: View {
    @EnvironmentObject private var syncStore: WebDAVSyncStore
    @Environment(\.dismiss) private var dismiss
    let onCancel: () -> Void
    let onSyncAgain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("WebDAV 同步", systemImage: "arrow.triangle.2.circlepath")
                    .font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
                    .font(.subheadline)
            }
            if syncStore.isSyncing {
                ProgressView(value: Double(syncStore.completedUnits), total: Double(max(syncStore.totalUnits, 1)))
                    .tint(NoveliaStyle.brandGreen)
                Text(syncStore.progressDetail)
                    .font(.subheadline)
                    .lineLimit(2)
                Text("\(syncStore.completedUnits) / \(syncStore.totalUnits) · \(Int(Double(syncStore.completedUnits) / Double(max(syncStore.totalUnits, 1)) * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(NoveliaStyle.muted)
                Button(role: .destructive, action: onCancel) {
                    Label("取消同步", systemImage: "xmark.circle")
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                Text(syncStore.message ?? syncStore.progressDetail)
                    .font(.subheadline)
                    .foregroundStyle(NoveliaStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: onSyncAgain) {
                    Label("再次同步", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
                .tint(NoveliaStyle.brandGreen)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .environmentObject(syncStore)
    }
}
