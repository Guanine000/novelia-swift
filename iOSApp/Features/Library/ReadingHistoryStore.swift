import Combine
import Foundation

/// Root 持有的云端历史/续读状态，依赖历史服务与账号接口；本地阅读位置另行保存。
/// 分页与续读结果必须匹配当前账号和请求代次，保留退出后的清理行为。
@MainActor
final class ReadingHistoryStore: ObservableObject {
    @Published private(set) var items: [NoveliaCloudReadingHistoryItem] = []
    /// 当前账号作用域下的本机实际阅读记录，仅在阅读器真正展示/加载章节时写入。
    @Published private(set) var localRecords: [WebNovelLocalReadRecord] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var canLoadMore = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var isPaused = false

    private let api: any ReadingHistoryService
    private let session: any AccountSessionProviding
    private let defaults: UserDefaults
    private var activeSession: AccountSessionIdentity?
    private var activeLocalScope = "anonymous"
    private var loadedAccount: String?
    private var refreshGeneration = RequestGeneration()
    private var nextPage = 0
    // 暂停只阻止上报，清空和删除还会使列表读取失效。两者不能共用一次刷新代次。
    // 多个章节上报可以同时有效，仅在清空、删除或暂停等操作后统一失效。
    private var recordGeneration = 0
    private var pauseGeneration = 0
    private var pauseKnown = false
    private var changingPause = false

    init(api: any ReadingHistoryService, session: any AccountSessionProviding, defaults: UserDefaults = .standard) {
        self.api = api
        self.session = session
        self.defaults = defaults
        self.localRecords = cachedLocalRecords(for: "anonymous")
    }

    // 切换账号时也可能没有打开历史页。会话代次区分退出后重新登录的同名账号。
    func syncAccount(_ account: String?) {
        let identity = account.flatMap { session.identity(for: $0) }
        let scope = Self.localScope(for: identity?.account)
        let sessionChanged = activeSession != identity
        let scopeChanged = activeLocalScope != scope
        guard sessionChanged || scopeChanged else { return }
        activeSession = identity
        activeLocalScope = scope
        loadedAccount = nil
        recordGeneration += 1
        pauseGeneration += 1
        pauseKnown = false
        changingPause = false
        isPaused = false
        invalidateReads()
        items = identity.map { cachedItems(for: $0.account) } ?? []
        localRecords = cachedLocalRecords(for: scope)
        canLoadMore = false
        nextPage = 0
    }

    /// 书架按需刷新：同账号已成功加载时直接复用，避免切换分页重复请求。
    func refreshIfNeeded(account: String?) async {
        guard let account, !account.isEmpty else {
            syncAccount(nil)
            return
        }
        syncAccount(account)
        if loadedAccount == account, errorMessage == nil {
            return
        }
        await refresh(account: account)
    }

    private func invalidateReads() {
        refreshGeneration.invalidate()
        isLoading = false
        isLoadingMore = false
        errorMessage = nil
    }

    func refresh(account: String?) async {
        guard let account, !account.isEmpty else { syncAccount(nil); return }
        guard let identity = session.identity(for: account) else { return }
        syncAccount(account)
        invalidateReads()
        let generation = refreshGeneration.begin()
        let pauseVersion = pauseGeneration
        let mayUpdatePause = !changingPause
        isLoading = true
        defer {
            if refreshGeneration.isCurrent(generation) { isLoading = false }
        }

        do {
            let api = try service(for: account)
            async let fetchedItems = api.cloudReadingHistory(page: 0)
            async let paused: Bool? = try? await api.readingHistoryPaused()
            let fetched = try await fetchedItems
            let historyPaused = await paused
            guard refreshGeneration.isCurrent(generation), session.matchesSession(identity) else { return }
            if mayUpdatePause, pauseVersion == pauseGeneration {
                if let historyPaused { applyPause(historyPaused) }
                else { pauseKnown = false }
            }
            items = deduplicated(fetched)
            nextPage = 1
            canLoadMore = fetched.count == 20
            loadedAccount = account
            saveCache(items, for: account)
        } catch {
            guard refreshGeneration.isCurrent(generation), session.matchesSession(identity) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func loadMore(account: String?, retry: Bool = false) async {
        guard let account, let identity = session.identity(for: account), activeSession == identity, canLoadMore, !isLoading, !isLoadingMore else { return }
        guard errorMessage == nil || retry else { return }
        let generation = refreshGeneration.begin()
        let page = nextPage
        isLoadingMore = true
        errorMessage = nil
        defer {
            if refreshGeneration.isCurrent(generation) { isLoadingMore = false }
        }

        do {
            let fetched = try await service(for: account).cloudReadingHistory(page: page)
            guard refreshGeneration.isCurrent(generation), session.matchesSession(identity) else { return }
            isLoadingMore = false
            items = deduplicated(items + fetched)
            nextPage += 1
            canLoadMore = fetched.count == 20
            saveCache(items, for: account)
        } catch {
            guard refreshGeneration.isCurrent(generation), session.matchesSession(identity) else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func applyPause(_ paused: Bool) {
        if paused { recordGeneration += 1 }
        pauseKnown = true
        isPaused = paused
    }

    func setPaused(_ paused: Bool, account: String) async throws {
        let api = try service(for: account)
        syncAccount(account)
        guard let identity = activeSession, !changingPause else { return }
        changingPause = true
        pauseGeneration += 1
        let version = pauseGeneration
        defer { if version == pauseGeneration { changingPause = false } }
        try await api.setReadingHistoryPaused(paused)
        guard version == pauseGeneration, session.matchesSession(identity) else { return }
        applyPause(paused)
        errorMessage = nil
    }

    func clear(account: String) async throws {
        let api = try service(for: account)
        syncAccount(account)
        guard let identity = activeSession else { return }
        try await api.clearReadingHistory()
        guard activeSession == identity, session.matchesSession(identity) else { return }
        invalidateReads()
        recordGeneration += 1
        items = []
        canLoadMore = false
        nextPage = 0
        saveCache([], for: account)
        let scope = Self.localScope(for: account)
        saveLocalRecords([], for: scope)
        if activeLocalScope == scope { localRecords = [] }
    }

    func delete(_ item: NoveliaCloudReadingHistoryItem, account: String) async throws {
        guard let providerId = item.novel.providerId, let novelId = item.novel.novelId else {
            throw NoveliaReadingHistoryError.unsupportedNovel
        }
        let api = try service(for: account)
        syncAccount(account)
        guard let identity = activeSession else { return }
        try await api.deleteReadingHistory(providerId: providerId, novelId: novelId)
        guard activeSession == identity, session.matchesSession(identity) else { return }
        invalidateReads()
        recordGeneration += 1
        items.removeAll { $0.id == item.id }
        saveCache(items, for: account)
        deleteLocalRecord(novelID: item.novel.id, accountScope: Self.localScope(for: account))
    }

    /// 仅在阅读器真正展示/加载章节时调用，按账号作用域保存最近实际阅读位置，绝不串号。
    func recordLocalRead(
        novel: Novel,
        chapterID: String,
        chapterIndex: Int,
        chapterTitle: String?,
        accountScope: String,
        readAt: Date = Date()
    ) {
        guard !novel.id.isEmpty, !chapterID.isEmpty, chapterIndex >= 0 else { return }
        let record = WebNovelLocalReadRecord(
            novel: WebNovelBookshelfLogic.compactNovel(novel),
            chapterID: chapterID,
            chapterIndex: chapterIndex,
            chapterTitle: chapterTitle?.isEmpty == true ? nil : chapterTitle,
            readAt: readAt
        )
        var existing = accountScope == activeLocalScope ? localRecords : cachedLocalRecords(for: accountScope)
        existing.removeAll { $0.novel.id == record.novel.id }
        existing.insert(record, at: 0)
        if existing.count > 200 {
            existing = Array(existing.prefix(200))
        }
        saveLocalRecords(existing, for: accountScope)
        if accountScope == activeLocalScope {
            localRecords = existing
        }
    }

    func deleteLocalRecord(novelID: String, accountScope: String) {
        var existing = accountScope == activeLocalScope ? localRecords : cachedLocalRecords(for: accountScope)
        existing.removeAll { $0.novel.id == novelID }
        saveLocalRecords(existing, for: accountScope)
        if accountScope == activeLocalScope {
            localRecords = existing
        }
    }

    func recordRead(novel: Novel, chapterId: String, account: String?) async {
        guard let account, !account.isEmpty,
              let providerId = novel.providerId, let novelId = novel.novelId,
              !chapterId.isEmpty else { return }

        guard let identity = session.identity(for: account) else { return }
        syncAccount(account)
        guard !changingPause, !pauseKnown || !isPaused else { return }
        let generation = recordGeneration
        let version = pauseGeneration
        do {
            // 直接进入阅读器时可能还没拉取过历史。未确认允许记录时不发送章节，也不排队补发。
            if !pauseKnown {
                let paused = try await api.readingHistoryPaused()
                guard generation == recordGeneration, version == pauseGeneration,
                      session.matchesSession(identity), !changingPause else { return }
                if !pauseKnown { applyPause(paused) }
            }
            guard !isPaused, !Task.isCancelled else { return }
            try await service(for: account).updateWebReadingHistory(
                providerId: providerId,
                novelId: novelId,
                chapterId: chapterId
            )
            guard generation == recordGeneration, session.matchesSession(identity), !isPaused else { return }
            invalidateReads()
            let item = NoveliaCloudReadingHistoryItem(
                novel: novel,
                lastReadAt: Int64(Date().timeIntervalSince1970)
            )
            items = deduplicated([item] + items)
            saveCache(items, for: account)
        } catch {
            guard generation == recordGeneration, session.matchesSession(identity) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func continuation(for item: NoveliaCloudReadingHistoryItem, account: String) async throws -> CloudReadingContinuation {
        guard let providerId = item.novel.providerId, let novelId = item.novel.novelId else {
            throw NoveliaReadingHistoryError.unsupportedNovel
        }
        guard let identity = session.identity(for: account) else { throw NoveliaReadingHistoryError.loginRequired }
        let detail = try await service(for: account).novelForContinuation(providerId: providerId, novelId: novelId)
        guard session.matchesSession(identity) else { throw CancellationError() }
        guard !detail.novel.chapters.isEmpty else { throw NoveliaReadingHistoryError.noChapters }
        let chapterIndex = detail.lastReadChapterID.flatMap { chapterID in
            detail.novel.chapters.firstIndex { $0.id == chapterID }
        }
        return CloudReadingContinuation(
            novel: detail.novel,
            chapterIndex: chapterIndex ?? 0,
            didResolveCloudPosition: chapterIndex != nil
        )
    }

    private func service(for account: String) throws -> any ReadingHistoryService {
        guard session.matchesAccount(account) else {
            throw NoveliaReadingHistoryError.loginRequired
        }
        return api
    }

    private static func localScope(for account: String?) -> String {
        guard let account, !account.isEmpty else { return "anonymous" }
        return "account:" + account
    }

    private func cacheKey(for account: String) -> String { "cloudReadingHistory.v1.\(account)" }
    private func localReadCacheKey(for scope: String) -> String { "localWebReadHistory.v1.\(scope)" }

    private func cachedItems(for account: String) -> [NoveliaCloudReadingHistoryItem] {
        guard let data = defaults.data(forKey: cacheKey(for: account)),
              let saved = try? JSONDecoder().decode([NoveliaCloudReadingHistoryItem].self, from: data) else { return [] }
        return saved
    }

    private func saveCache(_ items: [NoveliaCloudReadingHistoryItem], for account: String) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        defaults.set(data, forKey: cacheKey(for: account))
    }

    private func cachedLocalRecords(for scope: String) -> [WebNovelLocalReadRecord] {
        guard let data = defaults.data(forKey: localReadCacheKey(for: scope)),
              let saved = try? JSONDecoder().decode([WebNovelLocalReadRecord].self, from: data) else { return [] }
        return saved
    }

    private func saveLocalRecords(_ records: [WebNovelLocalReadRecord], for scope: String) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: localReadCacheKey(for: scope))
    }

    private func deduplicated(_ items: [NoveliaCloudReadingHistoryItem]) -> [NoveliaCloudReadingHistoryItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }

    private static func username(from token: String) -> String? {
        let segments = token.split(separator: ".")
        guard segments.count == 3 else { return nil }
        var payload = String(segments[1]).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = payload.count % 4
        if remainder != 0 { payload += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: payload),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let subject = object["sub"] as? String,
              let expiration = object["exp"] as? NSNumber,
              expiration.doubleValue > Date().timeIntervalSince1970 else { return nil }
        return subject
    }
}

struct CloudReadingContinuation: Identifiable, Hashable {
    let novel: Novel
    let chapterIndex: Int
    let didResolveCloudPosition: Bool
    var id: String { novel.id }
}

private enum NoveliaReadingHistoryError: LocalizedError {
    case loginRequired
    case unsupportedNovel
    case noChapters

    var errorDescription: String? {
        switch self {
        case .loginRequired: "请重新登录 Novelia 账号后再获取网页阅读历史。"
        case .unsupportedNovel: "无法识别这条阅读记录对应的网页作品。"
        case .noChapters: "网页端没有返回这部作品的章节目录，暂时无法继续阅读。"
        }
    }
}
